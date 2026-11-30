const std = @import("std");
const Io = std.Io;

const paths = @import("paths.zig");
const protocol = @import("protocol.zig");
const server = @import("server.zig");
const upload = @import("upload.zig");

const log = std.log.scoped(.cli);

const usage =
    \\Usage:
    \\  zshare serve
    \\  zshare publish --name NAME [--entry RELATIVE_PATH] [--] PATH
    \\
    \\Set ZSHARE_URL; optionally set ZSHARE_CONTENT_URL to isolate shared files on another origin.
    \\For a private HTTPS CA, set ZSHARE_CA_FILE to its PEM certificate.
    \\
;

pub fn main(init: std.process.Init) void {
    run(init) catch |err| switch (err) {
        error.Usage => {
            std.debug.print("{s}", .{usage});
            std.process.exit(2);
        },
        error.UploadRejected => std.process.exit(1),
        else => {
            log.err("{s}", .{@errorName(err)});
            std.process.exit(1);
        },
    };
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len == 2 and (eq(args[1], "--help") or eq(args[1], "help"))) return print(init.io, usage);
    if (args.len < 2) return error.Usage;
    const env = init.environ_map;
    if (eq(args[1], "serve")) {
        if (args.len != 2) return error.Usage;
        return server.serve(init.io, arena, env);
    }
    if (eq(args[1], "publish")) return publish(init.io, arena, env, args[2..]);
    return error.Usage;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn print(io: Io, bytes: []const u8) !void {
    var stdout = Io.File.stdout().writerStreaming(io, &.{});
    try stdout.interface.writeAll(bytes);
}

fn publish(io: Io, gpa: std.mem.Allocator, env: *const std.process.Environ.Map, args: []const [:0]const u8) !void {
    var name: ?[]const u8 = null;
    var entry: ?[]const u8 = null;
    var input: ?[]const u8 = null;
    var options = true;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (options and eq(arg, "--")) {
            options = false;
        } else if (options and (eq(arg, "--name") or eq(arg, "--entry"))) {
            const dest = if (eq(arg, "--name")) &name else &entry;
            i += 1;
            if (dest.* != null or i == args.len) return error.Usage;
            dest.* = args[i];
        } else {
            if (input != null or (options and std.mem.startsWith(u8, arg, "-"))) return error.Usage;
            input = arg;
        }
    }
    const share_name = name orelse return error.Usage;
    const path = input orelse return error.Usage;
    if (!paths.segmentValid(share_name)) return error.InvalidShareName;
    if (entry) |relative| if (!paths.relativeValid(relative)) return error.InvalidEntryPath;
    const origin = try protocol.Origin.parse(gpa, env.get("ZSHARE_URL") orelse "http://localhost:8080");
    const uri = try std.Uri.parse(try std.fmt.allocPrint(gpa, "{s}{s}", .{ origin.url, protocol.endpoint }));
    const stat = try Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false });
    const kind: upload.Kind = switch (stat.kind) {
        .directory => .tar,
        .file => upload.kindFromPath(path),
        else => return error.UnsupportedEntry,
    };
    if (stat.kind == .file and stat.size > upload.max_wire) return error.LimitExceeded;

    var headers: [4]std.http.Header = undefined;
    var count: usize = 2;
    headers[0] = .{ .name = "expect", .value = "100-continue" };
    headers[1] = .{ .name = protocol.name_header, .value = try paths.encode(gpa, share_name) };
    if (entry) |value| {
        headers[count] = .{ .name = protocol.entry_header, .value = try paths.encode(gpa, value) };
        count += 1;
    }
    if (kind == .file) {
        const filename = std.fs.path.basename(path);
        if (!paths.segmentValid(filename)) return error.InvalidPath;
        headers[count] = .{ .name = protocol.filename_header, .value = try paths.encode(gpa, filename) };
        count += 1;
    }

    var client: std.http.Client = .{ .allocator = std.heap.page_allocator, .io = io };
    defer client.deinit();
    if (env.get("ZSHARE_CA_FILE")) |path_to_ca| {
        if (!eq(uri.scheme, "https")) return error.HttpsRequired;
        const now = Io.Clock.real.now(io);
        try client.ca_bundle.addCertsFromFilePath(client.allocator, io, now, .cwd(), path_to_ca);
        client.now = now;
    }
    var req = try client.request(.POST, uri, .{
        .keep_alive = false,
        .redirect_behavior = .unhandled,
        .handle_continue = false,
        .headers = .{
            .content_type = .{ .override = protocol.mime(kind) },
            .accept_encoding = .{ .override = "identity" },
        },
        .extra_headers = headers[0..count],
    });
    defer req.deinit();
    req.transfer_encoding = if (stat.kind == .directory) .{ .chunked = {} } else .{ .content_length = stat.size };
    var body_buffer: [32 * 1024]u8 = undefined;
    var body = try req.sendBody(&body_buffer);
    var response = try req.receiveHead(&.{});
    if (response.head.status != .@"continue") return rejected(&response, gpa);

    if (stat.kind == .directory) {
        const dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(io);
        try upload.pack(gpa, io, dir, &body.writer);
    } else {
        const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
        defer file.close(io);
        const opened = try file.stat(io);
        if (opened.kind != .file or opened.size != stat.size) return error.InputChanged;
        var buffer: [32 * 1024]u8 = undefined;
        var reader = file.reader(io, &buffer);
        try reader.interface.streamExact64(&body.writer, stat.size);
    }
    try body.end();
    try req.connection.?.flush();
    req.handle_continue = true;
    response = try req.receiveHead(&.{});
    if (response.head.status != .created) return rejected(&response, gpa);
    const bytes = try response.reader(&.{}).allocRemaining(gpa, .limited(16 * 1024));
    const result = try std.json.parseFromSliceLeaky(protocol.Share, gpa, bytes, .{});
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    try std.json.Stringify.value(result, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

fn rejected(response: *std.http.Client.Response, gpa: std.mem.Allocator) error{UploadRejected} {
    const status = response.head.status;
    const Parsed = struct { @"error": []const u8 };
    const reader = response.reader(&.{});
    if (reader.allocRemaining(gpa, .limited(4096))) |bytes| {
        if (std.json.parseFromSliceLeaky(Parsed, gpa, bytes, .{})) |result| {
            if (paths.segmentValid(result.@"error")) {
                log.err("HTTP {d}: {s}", .{ @backingInt(status), result.@"error" });
                return error.UploadRejected;
            }
        } else |_| {}
    } else |_| {}
    log.err("HTTP {d}: {s}", .{ @backingInt(status), status.phrase() orelse "Upload rejected" });
    return error.UploadRejected;
}

test {
    _ = paths;
    _ = upload;
    _ = @import("retention.zig");
    _ = @import("view.zig");
    _ = @import("comments.zig");
}
