const std = @import("std");
const builtin = @import("builtin");
const paths = @import("paths.zig");
const comments = @import("comments.zig");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

const log = std.log.scoped(.edits);

/// Internal metadata names contain ':' which `paths.segmentValid` rejects for user shares.
pub const policy_filename = ".policy:v1.json";
pub const revisions_dir_name = ".revisions:v1";
const revisions_index_name = "index.jsonl";

pub const max_text_bytes: usize = 2 * 1024 * 1024;
pub const max_edit_wire: usize = max_text_bytes + 32 * 1024;
pub const max_revisions: usize = 10;
pub const max_revisions_total_bytes: u64 = 4 * 1024 * 1024;
pub const max_summary_bytes: usize = 160;
pub const max_author_bytes: usize = 64;

pub const EditPolicy = enum {
    open,
    owner,

    pub fn parse(raw: []const u8) error{InvalidPolicy}!EditPolicy {
        const trimmed = std.mem.trim(u8, raw, " \t");
        if (trimmed.len == 0 or std.ascii.eqlIgnoreCase(trimmed, "open")) return .open;
        if (std.ascii.eqlIgnoreCase(trimmed, "owner") or std.ascii.eqlIgnoreCase(trimmed, "owner-only")) return .owner;
        return error.InvalidPolicy;
    }

    pub fn label(self: EditPolicy) []const u8 {
        return switch (self) {
            .open => "open",
            .owner => "owner",
        };
    }
};

pub const PolicyRecord = struct {
    policy: EditPolicy = .open,
    owner_hash: ?[]const u8 = null,
};

pub const RevisionEntry = struct {
    id: []const u8,
    file: []const u8,
    rev: []const u8,
    next_rev: []const u8,
    author: []const u8,
    summary: []const u8,
    size: u64,
    ts: i64,
};

pub const ReplaceResult = struct {
    old_rev: [16]u8,
    new_rev: [16]u8,
    size: u64,
    revision_id: ?[]const u8,
    ts: i64,
};

pub const AnchorReplaceResult = struct {
    new_content: []u8,
    line_delta: i32,
    after_line: ?u32,
};

pub fn computeRev(bytes: []const u8) [16]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest[0..8], .lower);
}

pub fn generateToken(io: Io) ![48]u8 {
    var raw: [24]u8 = undefined;
    try io.randomSecure(&raw);
    return std.fmt.bytesToHex(raw, .lower);
}

pub fn hashToken(token: ?[]const u8) ?[32]u8 {
    return comments.hashSecret(token);
}

pub fn savePolicy(gpa: Allocator, io: Io, id_dir: Dir, policy: EditPolicy, owner_hash: ?[]const u8) !void {
    const record: PolicyRecord = .{ .policy = policy, .owner_hash = owner_hash };
    const json = try std.json.Stringify.valueAlloc(gpa, record, .{ .emit_null_optional_fields = false });
    defer gpa.free(json);

    const file = try id_dir.createFile(io, policy_filename, .{
        .truncate = true,
        .permissions = .fromMode(0o600),
    });
    defer file.close(io);
    try file.writeStreamingAll(io, json);
}

pub fn loadPolicy(gpa: Allocator, io: Io, id_dir: Dir) !PolicyRecord {
    const file = id_dir.openFile(io, policy_filename, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    defer file.close(io);
    var reader = file.reader(io, &.{});
    const bytes = try reader.interface.allocRemaining(gpa, .limited(4096));
    defer gpa.free(bytes);
    const parsed = try std.json.parseFromSliceLeaky(PolicyRecord, gpa, bytes, .{ .ignore_unknown_fields = true });
    return .{
        .policy = parsed.policy,
        .owner_hash = if (parsed.owner_hash) |h| try gpa.dupe(u8, h) else null,
    };
}

pub fn canEdit(policy: PolicyRecord, edit_token: ?[]const u8, client_secret: ?[]const u8) bool {
    if (policy.policy == .open) return true;
    const stored = policy.owner_hash orelse return false;
    if (stored.len != 32) return false;
    for ([_]?[]const u8{ edit_token, client_secret }) |candidate| {
        if (hashToken(candidate)) |h| {
            if (std.crypto.timing_safe.eql([32]u8, stored[0..32].*, h)) return true;
        }
    }
    return false;
}

pub fn cleanAuthor(raw: ?[]const u8) []const u8 {
    const v = raw orelse return "Anonymous";
    const trimmed = std.mem.trim(u8, v, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_author_bytes or !std.unicode.utf8ValidateSlice(trimmed)) return "Anonymous";
    for (trimmed) |c| {
        if (c < 32 or c == 127) return "Anonymous";
    }
    return trimmed;
}

pub fn cleanSummary(raw: ?[]const u8, fallback: []const u8) []const u8 {
    const v = raw orelse return fallback;
    const trimmed = std.mem.trim(u8, v, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_summary_bytes or !std.unicode.utf8ValidateSlice(trimmed)) return fallback;
    for (trimmed) |c| {
        if (c < 32 or c == 127) return fallback;
    }
    return trimmed;
}

pub fn revIdValid(id: []const u8) bool {
    if (id.len < 3 or id.len > 24 or !std.mem.startsWith(u8, id, "r_")) return false;
    for (id[2..]) |c| {
        if (!std.ascii.isAlphanumeric(c)) return false;
    }
    return true;
}

/// Atomically writes `new_bytes` over `relative` inside `root` after checking `base_rev`,
/// snapshotting the previous file contents into `.revisions:v1/` inside `id_dir`.
pub fn replaceTextFile(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    root: Dir,
    relative: []const u8,
    new_bytes: []const u8,
    base_rev: ?[]const u8,
    author: []const u8,
    summary: []const u8,
    now_ms: i64,
) !ReplaceResult {
    if (relative.len == 0 or !paths.relativeValid(relative)) return error.InvalidFile;
    if (new_bytes.len > max_text_bytes) return error.LimitExceeded;
    if (!std.unicode.utf8ValidateSlice(new_bytes)) return error.InvalidUtf8;

    const old_bytes = try readTextFile(gpa, io, root, relative);
    defer gpa.free(old_bytes);

    const old_rev = computeRev(old_bytes);
    if (base_rev) |expected| {
        const trimmed = std.mem.trim(u8, expected, " \t");
        if (trimmed.len != 0 and !std.ascii.eqlIgnoreCase(trimmed, &old_rev)) {
            return error.Conflict;
        }
    }

    const new_rev = computeRev(new_bytes);
    if (std.mem.eql(u8, &old_rev, &new_rev) and std.mem.eql(u8, old_bytes, new_bytes)) {
        return .{
            .old_rev = old_rev,
            .new_rev = new_rev,
            .size = new_bytes.len,
            .revision_id = null,
            .ts = now_ms,
        };
    }

    const rev_id = try saveRevisionSnapshot(gpa, io, id_dir, relative, old_bytes, &old_rev, &new_rev, author, summary, now_ms);
    try writeFileAtomic(gpa, io, root, relative, new_bytes);

    return .{
        .old_rev = old_rev,
        .new_rev = new_rev,
        .size = new_bytes.len,
        .revision_id = rev_id,
        .ts = now_ms,
    };
}

pub fn readTextFile(gpa: Allocator, io: Io, root: Dir, relative: []const u8) ![]u8 {
    if (relative.len == 0 or !paths.relativeValid(relative)) return error.InvalidFile;
    const file = root.openFile(io, relative, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return error.FileNotFound,
        error.IsDir => return error.InvalidFile,
        else => return err,
    };
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.InvalidFile;
    if (stat.size > max_text_bytes) return error.LimitExceeded;

    var reader = file.reader(io, &.{});
    const bytes = reader.interface.allocRemaining(gpa, .limited(max_text_bytes)) catch |err| switch (err) {
        error.StreamTooLong => return error.LimitExceeded,
        else => return err,
    };
    errdefer gpa.free(bytes);
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
    return bytes;
}

fn writeFileAtomic(gpa: Allocator, io: Io, root: Dir, relative: []const u8, bytes: []const u8) !void {
    const parent_rel = std.fs.path.dirnamePosix(relative);
    const basename = std.fs.path.basenamePosix(relative);
    var parent_dir = if (parent_rel) |p|
        try root.openDir(io, p, .{ .follow_symlinks = false })
    else
        root;
    defer if (parent_rel != null) parent_dir.close(io);

    var rand: [6]u8 = undefined;
    try io.randomSecure(&rand);
    const hex = std.fmt.bytesToHex(rand, .lower);
    const tmp_name = try std.fmt.allocPrint(gpa, ".edit:{s}.tmp", .{&hex});
    defer gpa.free(tmp_name);

    {
        const tmp = try parent_dir.createFile(io, tmp_name, .{
            .truncate = true,
            .permissions = .fromMode(0o600),
        });
        errdefer parent_dir.deleteFile(io, tmp_name) catch {};
        defer tmp.close(io);
        try tmp.writeStreamingAll(io, bytes);
    }
    errdefer parent_dir.deleteFile(io, tmp_name) catch {};
    try parent_dir.rename(tmp_name, parent_dir, basename, io);
}

fn openRevisionsDir(io: Io, id_dir: Dir, create: bool) !?Dir {
    if (create) {
        id_dir.createDir(io, revisions_dir_name, .fromMode(0o700)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }
    return id_dir.openDir(io, revisions_dir_name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
}

fn loadRevisionsIndex(gpa: Allocator, io: Io, rev_dir: Dir) !std.ArrayList(RevisionEntry) {
    var list: std.ArrayList(RevisionEntry) = .empty;
    const file = rev_dir.openFile(io, revisions_index_name, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return list,
        else => return err,
    };
    defer file.close(io);

    var reader = file.reader(io, &.{});
    const content = try reader.interface.allocRemaining(gpa, .limited(256 * 1024));
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const entry = std.json.parseFromSliceLeaky(RevisionEntry, gpa, line, .{ .ignore_unknown_fields = true }) catch |err| {
            if (!builtin.is_test) log.warn("ignoring malformed revision entry: {s}", .{@errorName(err)});
            continue;
        };
        try list.append(gpa, entry);
    }
    return list;
}

fn writeRevisionsIndex(gpa: Allocator, io: Io, rev_dir: Dir, entries: []const RevisionEntry) !void {
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    for (entries) |entry| {
        try std.json.Stringify.value(entry, .{}, &out.writer);
        try out.writer.writeByte('\n');
    }
    var rand: [4]u8 = undefined;
    try io.randomSecure(&rand);
    const hex = std.fmt.bytesToHex(rand, .lower);
    const tmp_name = try std.fmt.allocPrint(gpa, ".idx:{s}.tmp", .{&hex});
    defer gpa.free(tmp_name);
    {
        const f = try rev_dir.createFile(io, tmp_name, .{ .truncate = true, .permissions = .fromMode(0o600) });
        errdefer rev_dir.deleteFile(io, tmp_name) catch {};
        defer f.close(io);
        try f.writeStreamingAll(io, out.written());
    }
    errdefer rev_dir.deleteFile(io, tmp_name) catch {};
    try rev_dir.rename(tmp_name, rev_dir, revisions_index_name, io);
}

pub fn saveRevisionSnapshot(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    relative: []const u8,
    old_bytes: []const u8,
    old_rev: []const u8,
    next_rev: []const u8,
    author: []const u8,
    summary: []const u8,
    now_ms: i64,
) ![]const u8 {
    var rev_dir = (try openRevisionsDir(io, id_dir, true)).?;
    defer rev_dir.close(io);

    var entries = try loadRevisionsIndex(gpa, io, rev_dir);
    var next_num: u64 = 1;
    for (entries.items) |e| {
        if (std.mem.startsWith(u8, e.id, "r_")) {
            const n = std.fmt.parseInt(u64, e.id[2..], 10) catch continue;
            if (n >= next_num) next_num = n + 1;
        }
    }

    const rev_id = try std.fmt.allocPrint(gpa, "r_{d}", .{next_num});
    const bin_name = try std.fmt.allocPrint(gpa, "{s}.bin", .{rev_id});
    defer gpa.free(bin_name);

    {
        const f = try rev_dir.createFile(io, bin_name, .{ .truncate = true, .permissions = .fromMode(0o600) });
        defer f.close(io);
        try f.writeStreamingAll(io, old_bytes);
    }

    try entries.append(gpa, .{
        .id = rev_id,
        .file = relative,
        .rev = try gpa.dupe(u8, old_rev),
        .next_rev = try gpa.dupe(u8, next_rev),
        .author = author,
        .summary = summary,
        .size = old_bytes.len,
        .ts = now_ms,
    });

    // Enforce revision count and total byte budgets by pruning oldest snapshots.
    var total_bytes: u64 = 0;
    for (entries.items) |e| total_bytes += e.size;
    var drop: usize = 0;
    while (entries.items.len - drop > 1 and
        (entries.items.len - drop > max_revisions or total_bytes > max_revisions_total_bytes))
    {
        const victim = entries.items[drop];
        total_bytes -|= victim.size;
        const victim_bin = try std.fmt.allocPrint(gpa, "{s}.bin", .{victim.id});
        defer gpa.free(victim_bin);
        rev_dir.deleteFile(io, victim_bin) catch {};
        drop += 1;
    }

    try writeRevisionsIndex(gpa, io, rev_dir, entries.items[drop..]);
    return rev_id;
}

pub fn listRevisionsJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    file_filter: ?[]const u8,
    current_rev: ?[]const u8,
    policy: EditPolicy,
    can_edit: bool,
) ![]u8 {
    var filtered: std.ArrayList(RevisionEntry) = .empty;
    if (try openRevisionsDir(io, id_dir, false)) |rev_dir_const| {
        var rev_dir = rev_dir_const;
        defer rev_dir.close(io);
        const entries = try loadRevisionsIndex(gpa, io, rev_dir);
        // Newest first.
        var i: usize = entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = entries.items[i];
            if (file_filter) |f| {
                if (f.len != 0 and !std.mem.eql(u8, e.file, f)) continue;
            }
            try filtered.append(gpa, e);
        }
    }

    const Response = struct {
        policy: []const u8,
        can_edit: bool,
        current_rev: ?[]const u8,
        revisions: []const RevisionEntry,
    };
    return std.json.Stringify.valueAlloc(gpa, Response{
        .policy = policy.label(),
        .can_edit = can_edit,
        .current_rev = current_rev,
        .revisions = filtered.items,
    }, .{});
}

pub const LoadedRevision = struct {
    entry: RevisionEntry,
    content: []u8,
};

pub fn loadRevisionContent(gpa: Allocator, io: Io, id_dir: Dir, rev_id: []const u8) !LoadedRevision {
    if (!revIdValid(rev_id)) return error.NotFound;
    var rev_dir = (try openRevisionsDir(io, id_dir, false)) orelse return error.NotFound;
    defer rev_dir.close(io);

    const entries = try loadRevisionsIndex(gpa, io, rev_dir);
    var matched: ?RevisionEntry = null;
    for (entries.items) |e| {
        if (std.mem.eql(u8, e.id, rev_id)) {
            matched = e;
            break;
        }
    }
    const entry = matched orelse return error.NotFound;

    const bin_name = try std.fmt.allocPrint(gpa, "{s}.bin", .{rev_id});
    defer gpa.free(bin_name);
    const f = rev_dir.openFile(io, bin_name, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return error.NotFound,
        else => return err,
    };
    defer f.close(io);
    var reader = f.reader(io, &.{});
    const content = try reader.interface.allocRemaining(gpa, .limited(max_text_bytes));
    return .{ .entry = entry, .content = content };
}

/// Applies a comment/suggestion replacement against `original` using the thread's anchor.
/// - `lines` anchor: exact 1-based line range replacement with drift guard and line delta calculation.
/// - `text` anchor: unique context (`prefix + exact + suffix`) or globally unique `exact` replacement;
///   returns `error.AmbiguousAnchor` if not uniquely locatable so the UI can open the inline editor.
pub fn applyAnchorReplacement(
    gpa: Allocator,
    original: []const u8,
    anchor: comments.Anchor,
    replacement: []const u8,
) !AnchorReplaceResult {
    if (!std.unicode.utf8ValidateSlice(replacement)) return error.InvalidUtf8;

    return switch (anchor.kind) {
        .lines => applyLinesReplacement(gpa, original, anchor, replacement),
        .text => applyTextReplacement(gpa, original, anchor, replacement),
        .file => error.AmbiguousAnchor,
    };
}

fn isLineRangeLabel(s: []const u8) bool {
    if (s.len < 2 or s[0] != 'L') return false;
    var i: usize = 1;
    const start_digits = i;
    while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {}
    if (i == start_digits) return false;
    if (i == s.len) return true;
    if (i + 2 >= s.len or s[i] != '-' or s[i + 1] != 'L') return false;
    i += 2;
    const end_digits = i;
    while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {}
    return i > end_digits and i == s.len;
}

fn applyLinesReplacement(
    gpa: Allocator,
    original: []const u8,
    anchor: comments.Anchor,
    replacement: []const u8,
) !AnchorReplaceResult {
    const start_1 = anchor.line_start orelse return error.InvalidAnchor;
    const end_1 = anchor.line_end orelse return error.InvalidAnchor;
    if (start_1 == 0 or end_1 < start_1) return error.InvalidAnchor;

    const uses_crlf = std.mem.indexOf(u8, original, "\r\n") != null;
    const eol: []const u8 = if (uses_crlf) "\r\n" else "\n";
    const trailing_newline = original.len > 0 and original[original.len - 1] == '\n';

    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(gpa);

    var cursor: usize = 0;
    while (cursor < original.len) {
        if (std.mem.indexOfScalarPos(u8, original, cursor, '\n')) |nl| {
            const line_end = if (nl > cursor and original[nl - 1] == '\r') nl - 1 else nl;
            try lines.append(gpa, original[cursor..line_end]);
            cursor = nl + 1;
        } else {
            try lines.append(gpa, original[cursor..]);
            cursor = original.len;
        }
    }

    if (end_1 > lines.items.len) return error.AnchorDrift;

    // Guard against silent wrong-line edits if line_start no longer matches the recorded snippet.
    if (anchor.exact) |expected| {
        const trimmed_expected = std.mem.trim(u8, expected, " \t\r\n");
        if (trimmed_expected.len > 0 and !isLineRangeLabel(trimmed_expected)) {
            const actual_first = std.mem.trim(u8, lines.items[start_1 - 1], " \t\r\n");
            if (!std.mem.startsWith(u8, actual_first, trimmed_expected) and
                !std.mem.eql(u8, actual_first, trimmed_expected))
            {
                return error.AnchorDrift;
            }
        }
    }

    // Split replacement into normalized lines: empty string deletes lines,
    // while a single newline ("\n" or "\r\n") replaces with one blank line.
    var rep_lines: std.ArrayList([]const u8) = .empty;
    defer rep_lines.deinit(gpa);
    if (replacement.len > 0) {
        var rep_slice = replacement;
        if (std.mem.endsWith(u8, rep_slice, "\r\n")) {
            rep_slice = rep_slice[0 .. rep_slice.len - 2];
        } else if (std.mem.endsWith(u8, rep_slice, "\n")) {
            rep_slice = rep_slice[0 .. rep_slice.len - 1];
        }
        var r_it = std.mem.splitScalar(u8, rep_slice, '\n');
        while (r_it.next()) |rl| {
            const clean = if (rl.len > 0 and rl[rl.len - 1] == '\r') rl[0 .. rl.len - 1] else rl;
            try rep_lines.append(gpa, clean);
        }
    }

    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();

    const total_new_lines = (start_1 - 1) + rep_lines.items.len + (lines.items.len - end_1);
    var written: usize = 0;

    for (lines.items[0 .. start_1 - 1]) |l| {
        if (written > 0) try out.writer.writeAll(eol);
        try out.writer.writeAll(l);
        written += 1;
    }
    for (rep_lines.items) |l| {
        if (written > 0) try out.writer.writeAll(eol);
        try out.writer.writeAll(l);
        written += 1;
    }
    for (lines.items[end_1..]) |l| {
        if (written > 0) try out.writer.writeAll(eol);
        try out.writer.writeAll(l);
        written += 1;
    }
    if (trailing_newline and total_new_lines > 0) {
        try out.writer.writeAll(eol);
    }

    const old_span: i32 = @intCast(end_1 - start_1 + 1);
    const new_span: i32 = @intCast(rep_lines.items.len);
    const result_bytes = try out.toOwnedSlice();
    return .{
        .new_content = result_bytes,
        .line_delta = new_span - old_span,
        .after_line = end_1,
    };
}

fn findUnique(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return null;
    const first = std.mem.indexOf(u8, haystack, needle) orelse return null;
    if (std.mem.indexOfPos(u8, haystack, first + 1, needle) != null) return null;
    return first;
}

fn applyTextReplacement(
    gpa: Allocator,
    original: []const u8,
    anchor: comments.Anchor,
    replacement: []const u8,
) !AnchorReplaceResult {
    const exact = anchor.exact orelse return error.InvalidAnchor;
    if (exact.len == 0) return error.InvalidAnchor;

    var match_start: ?usize = null;

    // 1. Try full context (prefix + exact + suffix).
    const prefix = anchor.prefix orelse "";
    const suffix = anchor.suffix orelse "";
    if (prefix.len > 0 or suffix.len > 0) {
        const needle = try std.fmt.allocPrint(gpa, "{s}{s}{s}", .{ prefix, exact, suffix });
        defer gpa.free(needle);
        if (findUnique(original, needle)) |idx| {
            match_start = idx + prefix.len;
        }
    }

    // 2. Fallback: exact text must appear uniquely in the raw source.
    if (match_start == null) {
        match_start = findUnique(original, exact);
    }

    const start = match_start orelse return error.AmbiguousAnchor;
    const end = start + exact.len;

    const out = try gpa.alloc(u8, original.len - exact.len + replacement.len);
    @memcpy(out[0..start], original[0..start]);
    @memcpy(out[start .. start + replacement.len], replacement);
    @memcpy(out[start + replacement.len ..], original[end..]);

    return .{
        .new_content = out,
        .line_delta = 0,
        .after_line = null,
    };
}

test "applyLinesReplacement handles single, multi-line, CRLF, and drift" {
    const gpa = std.testing.allocator;
    const src = "line1\nline2\nline3\nline4\n";
    const res = try applyAnchorReplacement(gpa, src, .{
        .kind = .lines,
        .line_start = 2,
        .line_end = 3,
        .exact = "line2",
    }, "alpha\nbeta\ngamma");
    defer gpa.free(res.new_content);
    try std.testing.expectEqualStrings("line1\nalpha\nbeta\ngamma\nline4\n", res.new_content);
    try std.testing.expectEqual(@as(i32, 1), res.line_delta);
    try std.testing.expectEqual(@as(?u32, 3), res.after_line);

    // Drift detection when expected line 2 changed.
    try std.testing.expectError(error.AnchorDrift, applyAnchorReplacement(gpa, src, .{
        .kind = .lines,
        .line_start = 2,
        .line_end = 2,
        .exact = "something_else",
    }, "x"));

    // CRLF preservation.
    const crlf = "a\r\nb\r\nc\r\n";
    const res_crlf = try applyAnchorReplacement(gpa, crlf, .{
        .kind = .lines,
        .line_start = 2,
        .line_end = 2,
        .exact = "b",
    }, "B1\nB2");
    defer gpa.free(res_crlf.new_content);
    try std.testing.expectEqualStrings("a\r\nB1\r\nB2\r\nc\r\n", res_crlf.new_content);
}

test "applyTextReplacement uses context and rejects ambiguous duplicates" {
    const gpa = std.testing.allocator;
    const md = "First foo here.\nSecond foo there.\n";

    // Unique with context succeeds.
    const res = try applyAnchorReplacement(gpa, md, .{
        .kind = .text,
        .start = 22,
        .end = 25,
        .exact = "foo",
        .prefix = "Second ",
        .suffix = " there.",
    }, "bar");
    defer gpa.free(res.new_content);
    try std.testing.expectEqualStrings("First foo here.\nSecond bar there.\n", res.new_content);

    // Duplicate without context fails cleanly as AmbiguousAnchor.
    try std.testing.expectError(error.AmbiguousAnchor, applyAnchorReplacement(gpa, md, .{
        .kind = .text,
        .start = 6,
        .end = 9,
        .exact = "foo",
    }, "bar"));
}

test "policy enforcement and revision history round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "files", .fromMode(0o700));
    var files_dir = try tmp.dir.openDir(io, "files", .{ .follow_symlinks = false });
    defer files_dir.close(io);

    {
        const f = try files_dir.createFile(io, "doc.md", .{ .truncate = true, .permissions = .fromMode(0o600) });
        defer f.close(io);
        try f.writeStreamingAll(io, "hello v1\n");
    }

    const token = try generateToken(io);
    const owner_hash = hashToken(&token).?;
    try savePolicy(gpa, io, tmp.dir, .owner, &owner_hash);
    const loaded = try loadPolicy(gpa, io, tmp.dir);
    try std.testing.expectEqual(EditPolicy.owner, loaded.policy);
    try std.testing.expect(canEdit(loaded, &token, null));
    try std.testing.expect(!canEdit(loaded, "wrong-token-1234567890", null));

    const v1_rev = computeRev("hello v1\n");
    try std.testing.expectError(error.Conflict, replaceTextFile(gpa, io, tmp.dir, files_dir, "doc.md", "hello v2\n", "0000000000000000", "alice", "edit", 1000));

    const res = try replaceTextFile(gpa, io, tmp.dir, files_dir, "doc.md", "hello v2\n", &v1_rev, "alice", "manual edit", 2000);
    try std.testing.expect(res.revision_id != null);

    const rev_snap = try loadRevisionContent(gpa, io, tmp.dir, res.revision_id.?);
    try std.testing.expectEqualStrings("hello v1\n", rev_snap.content);

    const disk = try readTextFile(gpa, io, files_dir, "doc.md");
    try std.testing.expectEqualStrings("hello v2\n", disk);
}

test "corrupt policy fails closed, L-prefixed lines still drift-check, blank-line replacement, and revision pruning" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "files", .fromMode(0o700));
    var files_dir = try tmp.dir.openDir(io, "files", .{ .follow_symlinks = false });
    defer files_dir.close(io);

    // Corrupt .policy:v1.json MUST fail closed, never downgrade to .open.
    try tmp.dir.writeFile(io, .{ .sub_path = policy_filename, .data = "{corrupt" });
    try std.testing.expectError(error.SyntaxError, loadPolicy(gpa, io, tmp.dir));
    try tmp.dir.deleteFile(io, policy_filename);

    // Real lines starting with 'L' MUST enforce drift detection; placeholder "L2" / "L2-L3" skips.
    const doc = "alpha\nLet old = 1;\nomega\n";
    try std.testing.expectError(error.AnchorDrift, applyAnchorReplacement(gpa, doc, .{
        .kind = .lines,
        .line_start = 2,
        .line_end = 2,
        .exact = "Let different = 9;",
    }, "Let new = 2;"));

    const label_ok = try applyAnchorReplacement(gpa, doc, .{
        .kind = .lines,
        .line_start = 2,
        .line_end = 2,
        .exact = "L2",
    }, "\n");
    try std.testing.expectEqualStrings("alpha\n\nomega\n", label_ok.new_content);
    try std.testing.expectEqual(@as(i32, 0), label_ok.line_delta);

    // Revision pruning enforces max_revisions = 10.
    try files_dir.writeFile(io, .{ .sub_path = "doc.md", .data = "v0\n" });
    var cur_rev = computeRev("v0\n");
    for (1..13) |i| {
        const next_body = try std.fmt.allocPrint(gpa, "v{d}\n", .{i});
        const r = try replaceTextFile(gpa, io, tmp.dir, files_dir, "doc.md", next_body, &cur_rev, "alice", "iter", @intCast(i * 1000));
        cur_rev = r.new_rev;
    }
    var rev_dir = (try openRevisionsDir(io, tmp.dir, false)).?;
    defer rev_dir.close(io);
    const idx = try loadRevisionsIndex(gpa, io, rev_dir);
    try std.testing.expectEqual(max_revisions, idx.items.len);
}
