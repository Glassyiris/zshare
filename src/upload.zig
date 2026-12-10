const std = @import("std");
const paths = @import("paths.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Dir = Io.Dir;
const File = Io.File;
const Reader = Io.Reader;
const Writer = Io.Writer;
const flate = std.compress.flate;

pub const Kind = enum { file, zip, tar, tar_gz };
pub const max_wire: u64 = 128 * 1024 * 1024;
const max_expanded: u64 = 512 * 1024 * 1024;
const max_entries = 10_000;
const block_size = 32 * 1024;

// Standard POSIX mode constants for ZIP external attributes (no libc headers needed).
const posix_ifmt: u32 = 0o170000;
const posix_ifdir: u32 = 0o040000;
const posix_ifreg: u32 = 0o100000;

pub const Stats = struct {
    files: usize,
    /// Caller owns this allocation when present.
    only_path: ?[]const u8,
};

pub fn kindFromPath(path: []const u8) Kind {
    if (std.ascii.endsWithIgnoreCase(path, ".tar.gz") or std.ascii.endsWithIgnoreCase(path, ".tgz")) return .tar_gz;
    if (std.ascii.endsWithIgnoreCase(path, ".tar")) return .tar;
    if (std.ascii.endsWithIgnoreCase(path, ".zip")) return .zip;
    return .file;
}

/// The output directory is new and private; the caller discards it on error.
/// `input` is the HTTP body reader, not the unframed connection reader.
pub fn importBody(
    gpa: Allocator,
    io: Io,
    staging: Dir,
    dest: Dir,
    kind: Kind,
    filename: ?[]const u8,
    input: *Reader,
    length: ?u64,
) !Stats {
    if (length) |n| if (n > max_wire) return error.LimitExceeded;
    var wire_buffer: [block_size]u8 = undefined;
    var wire: Wire = .{
        .input = input,
        .length = length,
        .reader = .{ .buffer = &wire_buffer, .seek = 0, .end = 0, .vtable = &.{ .stream = Wire.stream } },
    };
    if (kind == .file) {
        const name = filename orelse return error.InvalidPath;
        if (!paths.segmentValid(name)) return error.InvalidPath;
        const file = try createOutput(dest, io, name);
        defer file.close(io);
        try wire.copy(io, file);
        return .{ .files = 1, .only_path = try gpa.dupe(u8, name) };
    }

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var tree: Tree = .{ .allocator = arena.allocator(), .io = io, .dest = dest };

    switch (kind) {
        .file => unreachable,
        .zip => try importZip(gpa, io, staging, &tree, &wire),
        .tar => try importTar(&tree, &wire.reader, &wire, null),
        .tar_gz => {
            const window = try gpa.alloc(u8, flate.max_window_len);
            defer gpa.free(window);
            var gzip = flate.Decompress.init(&wire.reader, .gzip, window);
            try importTar(&tree, &gzip.reader, &wire, &gzip);
        },
    }
    return .{
        .files = tree.files,
        .only_path = if (tree.files == 1) try gpa.dupe(u8, tree.first_path) else null,
    };
}

/// Pure-Zig seekable ZIP extractor with strict central-directory, local-header,
/// Unix file-type, CRC-32, compressed-size, and expanded-budget validation.
fn importZip(gpa: Allocator, io: Io, staging: Dir, tree: *Tree, wire: *Wire) !void {
    const spool_name = "upload.zip";
    const file = try staging.createFile(io, spool_name, .{ .read = true, .exclusive = true });
    defer file.close(io);
    try staging.deleteFile(io, spool_name);
    try wire.copy(io, file);
    const size = wire.bytes;

    var cd_buf: [4096]u8 = undefined;
    var reader = file.reader(io, &cd_buf);
    var entries = std.zip.Iterator.init(&reader) catch return error.InvalidArchive;
    if (entries.cd_record_count > max_entries) return error.LimitExceeded;
    if (entries.cd_zip_offset > size or entries.cd_size > size - entries.cd_zip_offset) return error.InvalidArchive;

    const flate_window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(flate_window);

    var total: u64 = 0;
    while (entries.cd_record_index < entries.cd_record_count) {
        const header_offset = entries.cd_zip_offset + entries.cd_record_offset;
        const cd_end = entries.cd_zip_offset + entries.cd_size;
        if (header_offset > cd_end or @sizeOf(std.zip.CentralDirectoryFileHeader) > cd_end - header_offset) return error.InvalidArchive;
        reader.seekTo(header_offset) catch return error.InvalidArchive;
        const header = reader.interface.peek(@sizeOf(std.zip.CentralDirectoryFileHeader)) catch return error.InvalidArchive;
        const filename_len = std.mem.readInt(u16, header[28..30], .little);
        const extra_len = std.mem.readInt(u16, header[30..32], .little);
        const comment_len = std.mem.readInt(u16, header[32..34], .little);
        const record_len = @as(u64, @sizeOf(std.zip.CentralDirectoryFileHeader)) + filename_len + extra_len + comment_len;
        if (record_len > cd_end - header_offset or record_len > std.math.maxInt(u16)) return error.InvalidArchive;
        const external = std.mem.readInt(u32, header[38..42], .little);
        const file_type = if (header[5] == 3 or header[5] == 19) (external >> 16) & posix_ifmt else 0;

        const entry = (entries.next() catch |err| return switch (err) {
            error.ZipEncryptionUnsupported => error.UnsupportedEntry,
            else => error.InvalidArchive,
        }) orelse return error.InvalidArchive;

        if (entry.uncompressed_size > max_expanded - total) return error.LimitExceeded;
        total += entry.uncompressed_size;
        if (entry.file_offset >= entries.cd_zip_offset) return error.InvalidArchive;
        if (file_type != 0 and file_type != posix_ifdir and file_type != posix_ifreg) return error.UnsupportedEntry;
        switch (entry.compression_method) {
            .store, .deflate => {},
            else => return error.UnsupportedEntry,
        }
        if (entry.filename_len == 0 or entry.filename_len > paths.max_relative + 3) return error.InvalidPath;

        const filename_offset = entry.header_zip_offset + @sizeOf(std.zip.CentralDirectoryFileHeader);
        reader.seekTo(filename_offset) catch return error.InvalidArchive;
        const central_name = reader.interface.take(entry.filename_len) catch return error.InvalidArchive;
        const is_dir = file_type == posix_ifdir or std.mem.endsWith(u8, central_name, "/");
        const path = try archivePath(central_name, is_dir);

        // Verify local header agrees with central directory before extracting.
        var local: [@sizeOf(std.zip.LocalFileHeader) + paths.max_relative + 3]u8 = undefined;
        const prefix = local[0 .. @sizeOf(std.zip.LocalFileHeader) + entry.filename_len];
        if (prefix.len > entries.cd_zip_offset - entry.file_offset) return error.InvalidArchive;
        if (try file.readPositionalAll(io, prefix, entry.file_offset) != prefix.len or
            !std.mem.eql(u8, prefix[0..4], &std.zip.local_file_header_sig) or
            std.mem.readInt(u16, prefix[26..28], .little) != entry.filename_len or
            !std.mem.eql(u8, prefix[@sizeOf(std.zip.LocalFileHeader)..], central_name)) return error.InvalidArchive;
        const local_extra_len = std.mem.readInt(u16, prefix[28..30], .little);
        const data_offset = entry.file_offset + prefix.len + local_extra_len;
        if (data_offset > entries.cd_zip_offset or entry.compressed_size > entries.cd_zip_offset - data_offset) return error.InvalidArchive;
        if (std.mem.readInt(u16, prefix[8..10], .little) != @backingInt(entry.compression_method)) return error.InvalidArchive;
        if (is_dir and entry.uncompressed_size != 0) return error.UnsupportedEntry;
        if (entry.compression_method == .store and entry.compressed_size != entry.uncompressed_size) return error.InvalidArchive;

        tree.headers += 1;
        if (tree.headers > max_entries) return error.LimitExceeded;

        if (path.len == 0) {
            if (tree.root_seen) return error.DuplicateEntry;
            tree.root_seen = true;
            try tree.checkCount();
            continue;
        }
        const stable_path = try tree.allocator.dupe(u8, path);
        try tree.addPath(stable_path, is_dir);
        if (is_dir) continue;

        const out_file = try createOutput(tree.dest, io, path);
        defer out_file.close(io);
        try extractZipPayload(io, file, data_offset, entry, out_file, flate_window);
        tree.bytes += entry.uncompressed_size;
        tree.files += 1;
        if (tree.files == 1) tree.first_path = stable_path;
    }

    if (entries.cd_record_offset != entries.cd_size) return error.InvalidArchive;
    const end = entries.cd_zip_offset + entries.cd_size;
    reader.seekTo(end) catch return error.InvalidArchive;
    const signature = reader.interface.peek(4) catch return error.InvalidArchive;
    const zip64 = std.mem.eql(u8, signature, &std.zip.end_record64_sig);
    if (!zip64 and !std.mem.eql(u8, signature, &std.zip.end_record_sig)) return error.InvalidArchive;
    if (entries.cd_record_count == 0 and (end != 0 or (zip64 and size < 98))) return error.InvalidArchive;
}

const PositionalSliceReader = struct {
    io: Io,
    file: File,
    offset: u64,
    remaining: u64,
    reader: Reader,

    fn stream(r: *Reader, w: *Writer, limit: Io.Limit) Reader.StreamError!usize {
        const self: *PositionalSliceReader = @alignCast(@fieldParentPtr("reader", r));
        if (self.remaining == 0) return error.EndOfStream;
        var scratch: [8192]u8 = undefined;
        const max_n: usize = @intCast(@min(@as(u64, scratch.len), self.remaining));
        const want = limit.min(.limited(max_n)).toInt() orelse max_n;
        if (want == 0) return 0;
        const n = self.file.readPositionalAll(self.io, scratch[0..want], self.offset) catch return error.ReadFailed;
        if (n == 0) return error.EndOfStream;
        self.offset += n;
        self.remaining -= n;
        try w.writeAll(scratch[0..n]);
        return n;
    }
};

fn extractZipPayload(
    io: Io,
    zip_file: File,
    data_offset: u64,
    entry: std.zip.Iterator.Entry,
    dest_file: File,
    flate_window: []u8,
) !void {
    var src_buf: [8192]u8 = undefined;
    var src: PositionalSliceReader = .{
        .io = io,
        .file = zip_file,
        .offset = data_offset,
        .remaining = entry.compressed_size,
        .reader = .{ .buffer = &src_buf, .seek = 0, .end = 0, .vtable = &.{ .stream = PositionalSliceReader.stream } },
    };

    var out_buf: [block_size]u8 = undefined;
    var file_writer = dest_file.writer(io, &out_buf);
    var crc = std.hash.Crc32.init();

    var decomp_storage: flate.Decompress = undefined;
    const payload_reader: *Reader = switch (entry.compression_method) {
        .store => &src.reader,
        .deflate => blk: {
            decomp_storage = flate.Decompress.init(&src.reader, .raw, flate_window);
            break :blk &decomp_storage.reader;
        },
        else => return error.UnsupportedEntry,
    };

    var remaining = entry.uncompressed_size;
    var chunk_buf: [8192]u8 = undefined;
    while (remaining > 0) {
        const want: usize = @intCast(@min(remaining, @as(u64, chunk_buf.len)));
        const n = payload_reader.readSliceShort(chunk_buf[0..want]) catch return error.InvalidArchive;
        if (n == 0) return error.InvalidArchive;
        crc.update(chunk_buf[0..n]);
        try file_writer.interface.writeAll(chunk_buf[0..n]);
        remaining -= n;
    }
    // Reject Zip Bombs that emit more bytes than declared in uncompressed_size.
    var probe: [1]u8 = undefined;
    const extra = payload_reader.readSliceShort(&probe) catch return error.InvalidArchive;
    if (extra != 0) return error.InvalidArchive;

    try file_writer.interface.flush();
    if (crc.final() != entry.crc32) return error.InvalidArchive;
}

/// EOF is only returned after verifying the HTTP framing, even at the byte cap.
const Wire = struct {
    input: *Reader,
    length: ?u64,
    reader: Reader,
    bytes: u64 = 0,
    err: ?error{ LimitExceeded, IncompleteBody } = null,

    fn stream(r: *Reader, w: *Writer, limit: Io.Limit) Reader.StreamError!usize {
        const self: *Wire = @alignCast(@fieldParentPtr("reader", r));
        const left = (self.length orelse max_wire) - self.bytes;
        if (left == 0) {
            var probe: [1]u8 = undefined;
            const n = self.input.readSliceShort(&probe) catch return self.fail(error.IncompleteBody);
            if (n != 0) return self.fail(if (self.length == null) error.LimitExceeded else error.IncompleteBody);
            return error.EndOfStream;
        }
        const n = self.input.stream(w, limit.min(.limited64(left))) catch |err| switch (err) {
            error.WriteFailed => return error.WriteFailed,
            error.ReadFailed => return self.fail(error.IncompleteBody),
            error.EndOfStream => if (self.length != null) return self.fail(error.IncompleteBody) else return error.EndOfStream,
        };
        self.bytes += n;
        return n;
    }

    fn fail(self: *Wire, err: error{ LimitExceeded, IncompleteBody }) error{ReadFailed} {
        self.err = err;
        return error.ReadFailed;
    }

    fn copy(self: *Wire, io: Io, file: File) !void {
        var buffer: [block_size]u8 = undefined;
        var file_writer = file.writer(io, &buffer);
        _ = self.reader.streamRemaining(&file_writer.interface) catch |err| switch (err) {
            error.ReadFailed => return self.err orelse error.IncompleteBody,
            error.WriteFailed => return err,
        };
        try file_writer.interface.flush();
    }
};

/// Wraps the TAR byte stream to enforce decompression budgets and compute gzip CRC-32.
const TarStream = struct {
    source: *Reader,
    reader: Reader,
    bytes: u64 = 0,
    err: ?error{ ReadFailed, LimitExceeded } = null,
    crc: ?std.hash.Crc32,

    fn stream(r: *Reader, w: *Writer, limit: Io.Limit) Reader.StreamError!usize {
        const self: *TarStream = @alignCast(@fieldParentPtr("reader", r));
        const budget = max_expanded + max_wire - self.bytes;
        if (budget == 0) {
            self.err = error.LimitExceeded;
            return error.ReadFailed;
        }
        var scratch: [8192]u8 = undefined;
        const max_n: usize = @intCast(@min(@as(u64, scratch.len), budget));
        const want = limit.min(.limited(max_n)).toInt() orelse max_n;
        if (want == 0) return 0;
        const n = self.source.readSliceShort(scratch[0..want]) catch {
            self.err = error.ReadFailed;
            return error.ReadFailed;
        };
        if (n == 0) return error.EndOfStream;
        self.bytes += n;
        if (self.crc) |*crc| crc.update(scratch[0..n]);
        try w.writeAll(scratch[0..n]);
        return n;
    }
};

fn importTar(tree: *Tree, source: *Reader, wire: *Wire, gzip: ?*flate.Decompress) !void {
    var tar_buf: [8192]u8 = undefined;
    var tar_stream: TarStream = .{
        .source = source,
        .reader = .{ .buffer = &tar_buf, .seek = 0, .end = 0, .vtable = &.{ .stream = TarStream.stream } },
        .crc = if (gzip == null) null else .init(),
    };
    extractTarStream(tree, &tar_stream) catch |err| {
        if (wire.err) |cause| return cause;
        if (tar_stream.err) |cause| return switch (cause) {
            error.LimitExceeded => error.LimitExceeded,
            error.ReadFailed => error.InvalidArchive,
        };
        return switch (err) {
            error.TarUnsupportedHeader => error.UnsupportedEntry,
            error.LimitExceeded,
            error.InvalidArchive,
            error.InvalidPath,
            error.UnsupportedEntry,
            error.DuplicateEntry,
            error.OutOfMemory,
            => err,
            else => error.InvalidArchive,
        };
    };

    if (gzip) |decoder| {
        const footer = decoder.container_metadata.gzip;
        if (footer.count != tar_stream.bytes or footer.crc != tar_stream.crc.?.final()) return error.InvalidArchive;
        // Require a single gzip member with no trailing HTTP body bytes.
        _ = wire.reader.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => return,
            error.ReadFailed => return wire.err orelse error.IncompleteBody,
        };
        return error.InvalidArchive;
    }
}

fn extractTarStream(tree: *Tree, tar_stream: *TarStream) !void {
    var name_buf: [paths.max_relative + 4]u8 = undefined;
    var link_buf: [paths.max_relative + 4]u8 = undefined;
    var it = std.tar.Iterator.init(&tar_stream.reader, .{
        .file_name_buffer = &name_buf,
        .link_name_buffer = &link_buf,
    });

    var out_buf: [block_size]u8 = undefined;
    while (try it.next()) |entry| {
        tree.headers += 1;
        if (tree.headers > max_entries) return error.LimitExceeded;
        if (entry.kind == .sym_link) return error.UnsupportedEntry;
        const is_dir = entry.kind == .directory;
        if (entry.size > max_expanded - tree.bytes) return error.LimitExceeded;
        if (is_dir and entry.size != 0) return error.UnsupportedEntry;

        const path = try archivePath(entry.name, is_dir);
        if (path.len == 0) {
            if (tree.root_seen) return error.DuplicateEntry;
            tree.root_seen = true;
            try tree.checkCount();
            continue;
        }
        const stable_path = try tree.allocator.dupe(u8, path);
        try tree.addPath(stable_path, is_dir);
        if (is_dir) continue;

        const out_file = try createOutput(tree.dest, tree.io, path);
        defer out_file.close(tree.io);
        var file_writer = out_file.writer(tree.io, &out_buf);
        try it.streamRemaining(entry, &file_writer.interface);
        try file_writer.interface.flush();
        tree.bytes += entry.size;
        tree.files += 1;
        if (tree.files == 1) tree.first_path = stable_path;
    }

    // Consume any remaining zero padding after the end-of-archive zero block.
    var pad_buf: [4096]u8 = undefined;
    while (true) {
        const n = try tar_stream.reader.readSliceShort(&pad_buf);
        if (n == 0) break;
        try checkPadding(pad_buf[0..n]);
    }
    if (tar_stream.bytes % 512 != 0) return error.InvalidArchive;
}

fn checkPadding(bytes: []const u8) !void {
    if (std.mem.indexOfNone(u8, bytes, &.{0}) != null) return error.InvalidArchive;
}

const Tree = struct {
    const Node = enum { implicit_dir, directory, file };

    allocator: Allocator,
    io: Io,
    dest: Dir,
    seen: std.StringHashMapUnmanaged(Node) = .empty,
    root_seen: bool = false,
    bytes: u64 = 0,
    headers: usize = 0,
    files: usize = 0,
    first_path: []const u8 = undefined,

    fn checkCount(self: *const Tree) !void {
        if (self.seen.count() + @intFromBool(self.root_seen) > max_entries) return error.LimitExceeded;
    }

    fn addPath(self: *Tree, path: []const u8, dir: bool) !void {
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, path, start, '/')) |end| {
            try self.addNode(path[0..end], .implicit_dir);
            start = end + 1;
        }
        try self.addNode(path, if (dir) .directory else .file);
    }

    fn addNode(self: *Tree, path: []const u8, kind: Node) !void {
        const slot = try self.seen.getOrPut(self.allocator, path);
        if (slot.found_existing) {
            switch (kind) {
                .implicit_dir => if (slot.value_ptr.* != .file) return,
                .directory => if (slot.value_ptr.* == .implicit_dir) {
                    slot.value_ptr.* = .directory;
                    return;
                },
                .file => {},
            }
            return error.DuplicateEntry;
        }
        try self.checkCount();
        slot.value_ptr.* = kind;
        if (kind != .file) self.dest.createDir(self.io, path, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => return error.DuplicateEntry,
            error.BadPathName, error.NameTooLong => return error.InvalidPath,
            else => return err,
        };
    }
};

fn archivePath(raw: []const u8, dir: bool) ![]const u8 {
    if (raw.len == 0 or raw[0] == '/') return error.InvalidPath;
    var path = raw;
    while (std.mem.startsWith(u8, path, "./")) path = path[2..];
    if (dir and (path.len == 0 or std.mem.eql(u8, path, "."))) return "";
    if (dir and std.mem.endsWith(u8, path, "/")) path = path[0 .. path.len - 1];
    if (!paths.relativeValid(path)) return error.InvalidPath;
    return path;
}

fn createOutput(dest: Dir, io: Io, path: []const u8) !File {
    return dest.createFile(io, path, .{ .exclusive = true }) catch |err| switch (err) {
        error.PathAlreadyExists => error.DuplicateEntry,
        error.BadPathName, error.NameTooLong => error.InvalidPath,
        else => err,
    };
}

const BoundedOutWriter = struct {
    out: *Writer,
    bytes: u64 = 0,
    err: ?error{ WriteFailed, LimitExceeded } = null,
    writer: Writer,

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const self: *BoundedOutWriter = @alignCast(@fieldParentPtr("writer", w));
        var written: usize = 0;
        if (w.end > 0) {
            const buf = w.buffered();
            try self.writeSlice(buf);
            w.end = 0;
        }
        for (data[0 .. data.len - 1]) |slice| {
            try self.writeSlice(slice);
            written += slice.len;
        }
        const pattern = data[data.len - 1];
        for (0..splat) |_| {
            try self.writeSlice(pattern);
            written += pattern.len;
        }
        return written;
    }

    fn writeSlice(self: *BoundedOutWriter, slice: []const u8) Writer.Error!void {
        if (slice.len == 0) return;
        if (slice.len > max_wire - self.bytes) {
            self.err = error.LimitExceeded;
            return error.WriteFailed;
        }
        self.out.writeAll(slice) catch {
            self.err = error.WriteFailed;
            return error.WriteFailed;
        };
        self.bytes += slice.len;
    }
};

/// Pure-Zig TAR packer using `std.tar.Writer` (zero C dependencies).
pub fn pack(gpa: Allocator, io: Io, root: Dir, out: *Writer) !void {
    var out_buf: [block_size]u8 = undefined;
    var bounded: BoundedOutWriter = .{
        .out = out,
        .writer = .{ .buffer = &out_buf, .end = 0, .vtable = &.{ .drain = BoundedOutWriter.drain } },
    };
    packTar(gpa, io, root, &bounded.writer) catch |err| return bounded.err orelse err;
    bounded.writer.flush() catch |err| return bounded.err orelse err;
}

fn packTar(gpa: Allocator, io: Io, root: Dir, out: *Writer) !void {
    var tar: std.tar.Writer = .{ .underlying_writer = out };

    const Frame = struct { iter: Dir.Iterator, path_len: usize };
    const frames = try gpa.alloc(Frame, paths.max_depth + 1);
    defer gpa.free(frames);
    frames[0] = .{ .iter = root.iterate(), .path_len = 0 };
    var depth: usize = 0;
    defer while (depth != 0) : (depth -= 1) frames[depth].iter.reader.dir.close(io);

    var path: [paths.max_relative + 1]u8 = undefined;
    var file_buf: [block_size]u8 = undefined;
    var size: u64 = 0;
    var count: usize = 0;
    while (true) {
        const frame = &frames[depth];
        const parent = frame.iter.reader.dir;
        const entry = (try frame.iter.next(io)) orelse {
            if (depth == 0) break;
            parent.close(io);
            depth -= 1;
            continue;
        };
        if (depth == paths.max_depth or count == max_entries) return error.LimitExceeded;
        count += 1;
        if (!paths.segmentValid(entry.name)) return error.InvalidPath;
        const start = frame.path_len + @intFromBool(depth != 0);
        const end = start + entry.name.len;
        if (end > paths.max_relative) return error.InvalidPath;
        if (depth != 0) path[start - 1] = '/';
        @memcpy(path[start..end], entry.name);
        path[end] = 0;
        const name = path[start..end :0];
        const rel_path = path[0..end];
        const kind = if (entry.kind == .unknown)
            (try parent.statFile(io, name, .{ .follow_symlinks = false })).kind
        else
            entry.kind;

        switch (kind) {
            .directory => {
                const child = try parent.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
                depth += 1;
                frames[depth] = .{ .iter = child.iterateAssumeFirstIteration(), .path_len = end };
                try tar.writeDir(rel_path, .{ .mode = 0o755 });
            },
            .file => {
                // O_NONBLOCK avoids hanging if a regular file becomes a FIFO.
                const fd = try std.posix.openatZ(parent.handle, name.ptr, .{
                    .NOFOLLOW = true,
                    .NOCTTY = true,
                    .NONBLOCK = true,
                    .CLOEXEC = true,
                }, 0);
                const file: File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
                defer file.close(io);
                const stat = try file.stat(io);
                if (stat.kind != .file or stat.nlink != 1) return error.UnsupportedEntry;
                if (stat.size > max_wire - size) return error.LimitExceeded;
                size += stat.size;
                var file_reader = file.reader(io, &file_buf);
                tar.writeFileStream(rel_path, stat.size, &file_reader.interface, .{ .mode = 0o644 }) catch |err| switch (err) {
                    error.EndOfStream => return error.FileChanged,
                    else => return err,
                };
                if ((try file.stat(io)).size != stat.size) return error.FileChanged;
            },
            else => return error.UnsupportedEntry,
        }
    }
    try tar.finishPedantically();
}

test "raw upload preserves bytes received over a socket" {
    const io = std.testing.io;
    const addr = try Io.net.IpAddress.parseLiteral("127.0.0.1:0");
    var listener = try addr.listen(io, .{});
    defer listener.deinit(io);
    const client = try listener.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer client.close(io);
    const server = try listener.accept(io);
    defer server.close(io);

    const payload = "uploaded bytes\x00\xff";
    var writer = client.writer(io, &.{});
    try writer.interface.writeAll(payload);
    try client.shutdown(io, .send);
    var buffer: [256]u8 = undefined;
    var reader = server.reader(io, &buffer);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const allocator = std.testing.allocator;
    const result = try importBody(allocator, io, tmp.dir, tmp.dir, .file, "report.bin", &reader.interface, payload.len);
    defer if (result.only_path) |name| allocator.free(name);
    const bytes = try tmp.dir.readFileAlloc(io, "report.bin", allocator, .limited(payload.len + 1));
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings(payload, bytes);
}

test "pure-Zig tar pack and importBody roundtrip preserves directory tree" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var src = std.testing.tmpDir(.{ .iterate = true });
    defer src.cleanup();
    try src.dir.createDirPath(io, "nested/empty");
    try src.dir.writeFile(io, .{ .sub_path = "README.md", .data = "# Pure Zig\n" });
    try src.dir.writeFile(io, .{ .sub_path = "nested/hello.txt", .data = "world" });

    var packed_tar: Writer.Allocating = .init(gpa);
    defer packed_tar.deinit();
    try pack(gpa, io, src.dir, &packed_tar.writer);

    var dst = std.testing.tmpDir(.{ .iterate = true });
    defer dst.cleanup();
    var stage = std.testing.tmpDir(.{ .iterate = true });
    defer stage.cleanup();

    var tar_reader = Reader.fixed(packed_tar.written());
    const stats = try importBody(gpa, io, stage.dir, dst.dir, .tar, null, &tar_reader, packed_tar.written().len);
    defer if (stats.only_path) |p| gpa.free(p);
    try std.testing.expectEqual(@as(usize, 2), stats.files);
    const readme = try dst.dir.readFileAlloc(io, "README.md", gpa, .limited(64));
    defer gpa.free(readme);
    try std.testing.expectEqualStrings("# Pure Zig\n", readme);
    const nested = try dst.dir.readFileAlloc(io, "nested/hello.txt", gpa, .limited(64));
    defer gpa.free(nested);
    try std.testing.expectEqualStrings("world", nested);
    try std.testing.expectEqual(.directory, (try dst.dir.statFile(io, "nested/empty", .{})).kind);
}

test "pure-Zig tar import rejects symlinks and path traversal" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var bad_tar: Writer.Allocating = .init(gpa);
    defer bad_tar.deinit();
    var tw: std.tar.Writer = .{ .underlying_writer = &bad_tar.writer };
    try tw.writeLink("evil", "/etc/passwd", .{});
    try tw.finishPedantically();

    var dst = std.testing.tmpDir(.{ .iterate = true });
    defer dst.cleanup();
    var stage = std.testing.tmpDir(.{ .iterate = true });
    defer stage.cleanup();

    var r = Reader.fixed(bad_tar.written());
    try std.testing.expectError(error.UnsupportedEntry, importBody(gpa, io, stage.dir, dst.dir, .tar, null, &r, bad_tar.written().len));

    // Also verify real path traversal ("../escape") is rejected.
    var trav_tar: Writer.Allocating = .init(gpa);
    defer trav_tar.deinit();
    var tw2: std.tar.Writer = .{ .underlying_writer = &trav_tar.writer };
    try tw2.writeFileBytes("../escape.txt", "pwned", .{});
    try tw2.finishPedantically();

    var r2 = Reader.fixed(trav_tar.written());
    try std.testing.expectError(error.InvalidPath, importBody(gpa, io, stage.dir, dst.dir, .tar, null, &r2, trav_tar.written().len));
}

fn makeStoreZip(gpa: Allocator, name: []const u8, payload: []const u8, host_os: u8, external_attr: u32) ![]u8 {
    var out: Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    const crc = std.hash.Crc32.hash(payload);

    // Local file header
    try w.writeAll("PK\x03\x04");
    try w.writeInt(u16, 20, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little); // Store
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u32, crc, .little);
    try w.writeInt(u32, @intCast(payload.len), .little);
    try w.writeInt(u32, @intCast(payload.len), .little);
    try w.writeInt(u16, @intCast(name.len), .little);
    try w.writeInt(u16, 0, .little);
    try w.writeAll(name);
    try w.writeAll(payload);

    const cd_offset: u32 = @intCast(out.written().len);
    // Central directory header
    try w.writeAll("PK\x01\x02");
    try w.writeByte(20);
    try w.writeByte(host_os);
    try w.writeInt(u16, 20, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u32, crc, .little);
    try w.writeInt(u32, @intCast(payload.len), .little);
    try w.writeInt(u32, @intCast(payload.len), .little);
    try w.writeInt(u16, @intCast(name.len), .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u32, external_attr, .little);
    try w.writeInt(u32, 0, .little);
    try w.writeAll(name);

    const cd_size: u32 = @intCast(out.written().len - cd_offset);
    // EOCD
    try w.writeAll("PK\x05\x06");
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u32, cd_size, .little);
    try w.writeInt(u32, cd_offset, .little);
    try w.writeInt(u16, 0, .little);
    return out.toOwnedSlice();
}

test "pure-Zig zip import extracts valid entries and rejects zip-slip and Darwin symlinks" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var stage = std.testing.tmpDir(.{ .iterate = true });
    defer stage.cleanup();

    // Valid Store ZIP
    {
        var dst = std.testing.tmpDir(.{ .iterate = true });
        defer dst.cleanup();
        const good = try makeStoreZip(gpa, "dir/hello.txt", "hello zip!", 3, 0o100644 << 16);
        defer gpa.free(good);
        var r = Reader.fixed(good);
        const stats = try importBody(gpa, io, stage.dir, dst.dir, .zip, null, &r, good.len);
        defer if (stats.only_path) |p| gpa.free(p);
        try std.testing.expectEqual(@as(usize, 1), stats.files);
        var buf: [32]u8 = undefined;
        try std.testing.expectEqualStrings("hello zip!", try dst.dir.readFile(io, "dir/hello.txt", &buf));
    }

    // Zip-slip traversal
    {
        var dst = std.testing.tmpDir(.{ .iterate = true });
        defer dst.cleanup();
        const slip = try makeStoreZip(gpa, "../evil.txt", "boom", 3, 0o100644 << 16);
        defer gpa.free(slip);
        var r = Reader.fixed(slip);
        try std.testing.expectError(error.InvalidPath, importBody(gpa, io, stage.dir, dst.dir, .zip, null, &r, slip.len));
    }

    // macOS/Darwin (OS=19) symlink rejected
    {
        var dst = std.testing.tmpDir(.{ .iterate = true });
        defer dst.cleanup();
        const link = try makeStoreZip(gpa, "link", "/etc/passwd", 19, 0o120777 << 16);
        defer gpa.free(link);
        var r = Reader.fixed(link);
        try std.testing.expectError(error.UnsupportedEntry, importBody(gpa, io, stage.dir, dst.dir, .zip, null, &r, link.len));
    }
}
