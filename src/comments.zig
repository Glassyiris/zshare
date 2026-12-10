const std = @import("std");
const builtin = @import("builtin");
const paths = @import("paths.zig");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

const log = std.log.scoped(.comments);

/// Colon is forbidden in user share names (`paths.segmentValid`), preventing collisions.
pub const log_filename = ".comments:v1.jsonl";

pub const max_body_wire: usize = 16 * 1024;
pub const max_log_bytes: u64 = 512 * 1024;
pub const max_events: usize = 1000;
pub const max_threads: usize = 200;
pub const max_replies_per_thread: usize = 100;
pub const max_author_bytes: usize = 64;
pub const max_comment_bytes: usize = 4096;
pub const max_suggestion_bytes: usize = 8 * 1024;
pub const max_exact_bytes: usize = 512;
pub const max_context_bytes: usize = 96;
pub const max_line_number: u32 = 1_000_000;

pub const AnchorKind = enum { file, text, lines };

const Op = enum { thread, reply, resolve, delete, apply };

pub const Anchor = struct {
    kind: AnchorKind,
    start: ?u32 = null,
    end: ?u32 = null,
    line_start: ?u32 = null,
    line_end: ?u32 = null,
    exact: ?[]const u8 = null,
    prefix: ?[]const u8 = null,
    suffix: ?[]const u8 = null,
};

pub const CreateThreadInput = struct {
    file: []const u8 = "",
    anchor: Anchor,
    author: []const u8,
    body: []const u8 = "",
    suggestion: ?[]const u8 = null,
};

pub const CreateReplyInput = struct {
    author: []const u8,
    body: []const u8 = "",
    suggestion: ?[]const u8 = null,
};

pub const ResolveInput = struct {
    resolved: bool,
    author: []const u8 = "",
};

const Event = struct {
    seq: u64,
    op: Op,
    id: ?[]const u8 = null,
    thread_id: ?[]const u8 = null,
    comment_id: ?[]const u8 = null,
    file: ?[]const u8 = null,
    anchor: ?Anchor = null,
    author: ?[]const u8 = null,
    owner_hash: ?[]const u8 = null,
    body: ?[]const u8 = null,
    suggestion: ?[]const u8 = null,
    resolved: ?bool = null,
    after_line: ?u32 = null,
    line_delta: ?i32 = null,
    ts: i64,
};

const StoredReply = struct {
    id: []const u8,
    author: []const u8,
    owner_hash: ?[]const u8,
    body: []const u8,
    suggestion: ?[]const u8 = null,
    ts: i64,
    deleted: bool = false,
};

const StoredThread = struct {
    id: []const u8,
    root_comment_id: []const u8,
    file: []const u8,
    anchor: Anchor,
    author: []const u8,
    owner_hash: ?[]const u8,
    body: []const u8,
    suggestion: ?[]const u8 = null,
    ts: i64,
    resolved: bool = false,
    resolved_by: ?[]const u8 = null,
    applied: bool = false,
    applied_by: ?[]const u8 = null,
    deleted: bool = false,
    replies: std.ArrayList(StoredReply) = .empty,
};

pub const ReplyView = struct {
    id: []const u8,
    author: []const u8,
    body: []const u8,
    suggestion: ?[]const u8 = null,
    ts: i64,
    is_mine: bool,
};

pub const ThreadView = struct {
    id: []const u8,
    comment_id: []const u8,
    file: []const u8,
    anchor: Anchor,
    author: []const u8,
    body: []const u8,
    suggestion: ?[]const u8 = null,
    ts: i64,
    resolved: bool,
    resolved_by: ?[]const u8 = null,
    applied: bool = false,
    applied_by: ?[]const u8 = null,
    is_mine: bool,
    replies: []const ReplyView,
};

pub const ThreadSnapshot = struct {
    id: []const u8,
    file: []const u8,
    anchor: Anchor,
    body: []const u8,
    suggestion: ?[]const u8,
    resolved: bool,
    applied: bool,
};

pub const ListResponse = struct {
    seq: u64,
    threads: []const ThreadView,
};

const Store = struct {
    seq: u64 = 0,
    events: usize = 0,
    bytes: u64 = 0,
    threads: std.ArrayList(StoredThread) = .empty,

    fn findThread(self: *Store, tid: []const u8) ?*StoredThread {
        for (self.threads.items) |*t| {
            if (!t.deleted and std.mem.eql(u8, t.id, tid)) return t;
        }
        return null;
    }
};

fn activeCount(items: anytype) usize {
    var count: usize = 0;
    for (items) |item| {
        if (!item.deleted) count += 1;
    }
    return count;
}

pub fn shardIndex(uuid: []const u8, n: usize) usize {
    var h: u32 = 2166136261;
    for (uuid) |c| {
        h ^= c;
        h *%= 16777619;
    }
    return @intCast(h % n);
}

pub fn hashSecret(secret: ?[]const u8) ?[32]u8 {
    const raw = secret orelse return null;
    const trimmed = std.mem.trim(u8, raw, " \t");
    if (trimmed.len < 16 or trimmed.len > 128) return null;
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(trimmed, &digest, .{});
    return std.fmt.bytesToHex(digest[0..16], .lower);
}

fn secretMatches(owner_hash: ?[]const u8, caller_hash: ?[32]u8) bool {
    const stored = owner_hash orelse return false;
    const caller = caller_hash orelse return false;
    if (stored.len != caller.len) return false;
    return std.crypto.timing_safe.eql([32]u8, stored[0..32].*, caller);
}

fn validAuthor(value: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_author_bytes) return null;
    if (!std.unicode.utf8ValidateSlice(trimmed)) return null;
    for (trimmed) |c| {
        if (c < 32 or c == 127) return null;
    }
    return trimmed;
}

fn validBody(value: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_comment_bytes) return null;
    if (!std.unicode.utf8ValidateSlice(trimmed)) return null;
    for (trimmed) |c| {
        if ((c < 32 and c != '\n' and c != '\t') or c == 127) return null;
    }
    return trimmed;
}

fn validSuggestion(value: ?[]const u8) error{InvalidInput}!?[]const u8 {
    const v = value orelse return null;
    if (v.len > max_suggestion_bytes or !std.unicode.utf8ValidateSlice(v)) return error.InvalidInput;
    for (v) |c| {
        if ((c < 32 and c != '\n' and c != '\r' and c != '\t') or c == 127) return error.InvalidInput;
    }
    return v;
}

fn validSnippet(value: ?[]const u8, limit: usize) error{InvalidAnchor}!?[]const u8 {
    const v = value orelse return null;
    if (v.len == 0) return null;
    if (v.len > limit or !std.unicode.utf8ValidateSlice(v)) return error.InvalidAnchor;
    return v;
}

fn validateAnchor(a: Anchor) error{InvalidAnchor}!Anchor {
    return switch (a.kind) {
        .file => .{ .kind = .file },
        .text => blk: {
            const s = a.start orelse return error.InvalidAnchor;
            const e = a.end orelse return error.InvalidAnchor;
            if (e <= s or e - s > 20_000) return error.InvalidAnchor;
            const exact = (try validSnippet(a.exact, max_exact_bytes)) orelse return error.InvalidAnchor;
            break :blk .{
                .kind = .text,
                .start = s,
                .end = e,
                .exact = exact,
                .prefix = try validSnippet(a.prefix, max_context_bytes),
                .suffix = try validSnippet(a.suffix, max_context_bytes),
            };
        },
        .lines => blk: {
            const s = a.line_start orelse return error.InvalidAnchor;
            const e = a.line_end orelse return error.InvalidAnchor;
            if (s == 0 or e < s or e > max_line_number or e - s > 10_000) return error.InvalidAnchor;
            break :blk .{
                .kind = .lines,
                .line_start = s,
                .line_end = e,
                .exact = try validSnippet(a.exact, max_exact_bytes),
            };
        },
    };
}

pub fn idValid(id: []const u8) bool {
    if (id.len < 4 or id.len > 32) return false;
    for (id) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
    }
    return true;
}

fn makeId(io: Io, prefix: u8) ![14]u8 {
    var raw: [6]u8 = undefined;
    try io.randomSecure(&raw);
    const hex = std.fmt.bytesToHex(raw, .lower);
    var out: [14]u8 = undefined;
    out[0] = prefix;
    out[1] = '_';
    @memcpy(out[2..14], &hex);
    return out;
}

fn load(gpa: Allocator, io: Io, id_dir: Dir) !Store {
    var store: Store = .{};
    const file = id_dir.openFile(io, log_filename, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return store,
        else => return err,
    };
    defer file.close(io);

    const st = try file.stat(io);
    store.bytes = st.size;
    if (st.size == 0) return store;

    const cap = @min(st.size, max_log_bytes + 64 * 1024);
    var reader = file.reader(io, &.{});
    const content = try reader.interface.readAlloc(gpa, @intCast(cap));

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const is_last = lines.rest().len == 0;
        const event = std.json.parseFromSliceLeaky(Event, gpa, line, .{ .ignore_unknown_fields = true }) catch |err| {
            if (!builtin.is_test) {
                log.warn("ignoring {s} event line: {s}", .{ if (is_last) "truncated tail" else "malformed", @errorName(err) });
            }
            if (is_last) break;
            continue;
        };
        store.events += 1;
        store.seq = @max(store.seq, event.seq);
        try applyEvent(gpa, &store, event);
    }
    return store;
}

fn applyEvent(gpa: Allocator, store: *Store, ev: Event) !void {
    switch (ev.op) {
        .thread => {
            const tid = ev.id orelse return;
            const author = ev.author orelse return;
            const body = ev.body orelse return;
            try store.threads.append(gpa, .{
                .id = tid,
                .root_comment_id = ev.comment_id orelse tid,
                .file = ev.file orelse "",
                .anchor = ev.anchor orelse Anchor{ .kind = .file },
                .author = author,
                .owner_hash = ev.owner_hash,
                .body = body,
                .suggestion = ev.suggestion,
                .ts = ev.ts,
            });
        },
        .reply => {
            const tid = ev.thread_id orelse return;
            const rid = ev.id orelse return;
            const author = ev.author orelse return;
            const body = ev.body orelse return;
            if (store.findThread(tid)) |t| {
                try t.replies.append(gpa, .{
                    .id = rid,
                    .author = author,
                    .owner_hash = ev.owner_hash,
                    .body = body,
                    .suggestion = ev.suggestion,
                    .ts = ev.ts,
                });
            }
        },
        .resolve => {
            const tid = ev.thread_id orelse return;
            if (store.findThread(tid)) |t| {
                t.resolved = ev.resolved orelse true;
                t.resolved_by = if (t.resolved) ev.author else null;
            }
        },
        .delete => {
            const tid = ev.thread_id orelse return;
            const cid = ev.comment_id orelse return;
            if (store.findThread(tid)) |t| {
                if (std.mem.eql(u8, t.root_comment_id, cid)) {
                    t.deleted = true;
                } else {
                    for (t.replies.items) |*r| {
                        if (std.mem.eql(u8, r.id, cid)) {
                            r.deleted = true;
                            break;
                        }
                    }
                }
            }
        },
        .apply => {
            const tid = ev.thread_id orelse return;
            if (store.findThread(tid)) |t| {
                t.applied = true;
                t.applied_by = ev.author;
                if (ev.resolved orelse true) {
                    t.resolved = true;
                    t.resolved_by = ev.author;
                }
            }
            const delta = ev.line_delta orelse 0;
            const after = ev.after_line orelse 0;
            const target_file = ev.file orelse "";
            if (delta != 0 and after != 0) {
                for (store.threads.items) |*other| {
                    if (other.deleted or std.mem.eql(u8, other.id, tid)) continue;
                    if (!std.mem.eql(u8, other.file, target_file)) continue;
                    if (other.anchor.kind != .lines) continue;
                    const ls = other.anchor.line_start orelse continue;
                    const le = other.anchor.line_end orelse continue;
                    const max_u32: i64 = std.math.maxInt(u32);
                    if (ls > after) {
                        const ns: i64 = std.math.clamp(@as(i64, ls) + delta, @as(i64, 1), max_u32);
                        const ne: i64 = std.math.clamp(@as(i64, le) + delta, ns, max_u32);
                        other.anchor.line_start = @intCast(ns);
                        other.anchor.line_end = @intCast(ne);
                    } else if (le > after) {
                        const ne: i64 = std.math.clamp(@as(i64, le) + delta, @as(i64, ls), max_u32);
                        other.anchor.line_end = @intCast(ne);
                    }
                }
            }
        },
    }
}

fn appendEvent(gpa: Allocator, io: Io, id_dir: Dir, ev: Event) !void {
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try std.json.Stringify.value(ev, .{ .emit_null_optional_fields = false }, &out.writer);
    try out.writer.writeByte('\n');
    const line = out.written();

    const file = try id_dir.createFile(io, log_filename, .{
        .read = true,
        .truncate = false,
        .permissions = .fromMode(0o600),
    });
    defer file.close(io);

    const st = try file.stat(io);
    if (st.size + line.len > max_log_bytes) {
        log.warn("log byte ceiling reached ({d} bytes)", .{st.size});
        return error.LimitExceeded;
    }
    try file.writePositionalAll(io, line, st.size);
}

fn toThreadView(gpa: Allocator, t: StoredThread, caller_hash: ?[32]u8) !ThreadView {
    var replies: std.ArrayList(ReplyView) = .empty;
    for (t.replies.items) |r| {
        if (r.deleted) continue;
        try replies.append(gpa, .{
            .id = r.id,
            .author = r.author,
            .body = r.body,
            .suggestion = r.suggestion,
            .ts = r.ts,
            .is_mine = secretMatches(r.owner_hash, caller_hash),
        });
    }
    return .{
        .id = t.id,
        .comment_id = t.root_comment_id,
        .file = t.file,
        .anchor = t.anchor,
        .author = t.author,
        .body = t.body,
        .suggestion = t.suggestion,
        .ts = t.ts,
        .resolved = t.resolved,
        .resolved_by = t.resolved_by,
        .applied = t.applied,
        .applied_by = t.applied_by,
        .is_mine = secretMatches(t.owner_hash, caller_hash),
        .replies = replies.items,
    };
}

/// Returns `null` when `since_seq` matches the current log sequence (caller responds 204).
pub fn listJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    file_filter: ?[]const u8,
    since_seq: ?u64,
    caller_secret: ?[]const u8,
) !?[]const u8 {
    if (file_filter) |f| {
        if (f.len != 0 and !paths.relativeValid(f)) return error.InvalidFile;
    }
    const store = try load(gpa, io, id_dir);
    if (since_seq) |since| {
        if (since == store.seq) return null;
    }

    const caller_hash = hashSecret(caller_secret);
    var views: std.ArrayList(ThreadView) = .empty;
    for (store.threads.items) |t| {
        if (t.deleted) continue;
        if (file_filter) |f| {
            if (!std.mem.eql(u8, t.file, f)) continue;
        }
        try views.append(gpa, try toThreadView(gpa, t, caller_hash));
    }
    return try std.json.Stringify.valueAlloc(gpa, ListResponse{
        .seq = store.seq,
        .threads = views.items,
    }, .{ .emit_null_optional_fields = false });
}

pub fn createThreadJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    root: Dir,
    caller_secret: ?[]const u8,
    now_ms: i64,
    input: CreateThreadInput,
) ![]const u8 {
    const author = validAuthor(input.author) orelse return error.InvalidInput;
    const suggestion = try validSuggestion(input.suggestion);
    const body = validBody(input.body) orelse (if (suggestion != null) "Suggested edit" else return error.InvalidInput);
    const anchor = try validateAnchor(input.anchor);
    if (input.file.len != 0) {
        if (!paths.relativeValid(input.file)) return error.InvalidFile;
        const st = root.statFile(io, input.file, .{ .follow_symlinks = false }) catch return error.InvalidFile;
        if (st.kind != .file) return error.InvalidFile;
    }

    const store = try load(gpa, io, id_dir);
    const active_threads = activeCount(store.threads.items);
    if (store.events >= max_events or active_threads >= max_threads) {
        log.warn("thread/event limit reached ({d} events, {d} threads)", .{ store.events, active_threads });
        return error.LimitExceeded;
    }

    const tid_buf = try makeId(io, 't');
    const cid_buf = try makeId(io, 'c');
    const tid = try gpa.dupe(u8, &tid_buf);
    const cid = try gpa.dupe(u8, &cid_buf);
    const caller_hash = hashSecret(caller_secret);
    const owner_slice: ?[]const u8 = if (caller_hash) |*h| h[0..] else null;
    const next_seq = store.seq + 1;

    try appendEvent(gpa, io, id_dir, .{
        .seq = next_seq,
        .op = .thread,
        .id = tid,
        .comment_id = cid,
        .file = input.file,
        .anchor = anchor,
        .author = author,
        .owner_hash = owner_slice,
        .body = body,
        .suggestion = suggestion,
        .ts = now_ms,
    });

    const view: ThreadView = .{
        .id = tid,
        .comment_id = cid,
        .file = input.file,
        .anchor = anchor,
        .author = author,
        .body = body,
        .suggestion = suggestion,
        .ts = now_ms,
        .resolved = false,
        .is_mine = caller_hash != null,
        .replies = &.{},
    };
    return try std.json.Stringify.valueAlloc(gpa, .{ .seq = next_seq, .thread = view }, .{ .emit_null_optional_fields = false });
}

pub fn addReplyJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    caller_secret: ?[]const u8,
    now_ms: i64,
    thread_id: []const u8,
    input: CreateReplyInput,
) ![]const u8 {
    if (!idValid(thread_id)) return error.InvalidInput;
    const author = validAuthor(input.author) orelse return error.InvalidInput;
    const suggestion = try validSuggestion(input.suggestion);
    const body = validBody(input.body) orelse (if (suggestion != null) "Suggested edit" else return error.InvalidInput);

    var store = try load(gpa, io, id_dir);
    if (store.events >= max_events) {
        log.warn("event limit reached ({d})", .{store.events});
        return error.LimitExceeded;
    }
    const thread = store.findThread(thread_id) orelse return error.NotFound;
    if (activeCount(thread.replies.items) >= max_replies_per_thread) return error.LimitExceeded;

    const rid_buf = try makeId(io, 'r');
    const rid = try gpa.dupe(u8, &rid_buf);
    const caller_hash = hashSecret(caller_secret);
    const owner_slice: ?[]const u8 = if (caller_hash) |*h| h[0..] else null;
    const next_seq = store.seq + 1;

    try appendEvent(gpa, io, id_dir, .{
        .seq = next_seq,
        .op = .reply,
        .id = rid,
        .thread_id = thread_id,
        .author = author,
        .owner_hash = owner_slice,
        .body = body,
        .suggestion = suggestion,
        .ts = now_ms,
    });

    const view: ReplyView = .{
        .id = rid,
        .author = author,
        .body = body,
        .suggestion = suggestion,
        .ts = now_ms,
        .is_mine = caller_hash != null,
    };
    return try std.json.Stringify.valueAlloc(gpa, .{ .seq = next_seq, .reply = view }, .{ .emit_null_optional_fields = false });
}

pub fn getThread(gpa: Allocator, io: Io, id_dir: Dir, thread_id: []const u8) !ThreadSnapshot {
    if (!idValid(thread_id)) return error.InvalidInput;
    var store = try load(gpa, io, id_dir);
    const t = store.findThread(thread_id) orelse return error.NotFound;
    return .{
        .id = t.id,
        .file = t.file,
        .anchor = t.anchor,
        .body = t.body,
        .suggestion = t.suggestion,
        .resolved = t.resolved,
        .applied = t.applied,
    };
}

pub fn recordApplied(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    thread_id: []const u8,
    file: []const u8,
    after_line: ?u32,
    line_delta: i32,
    author: []const u8,
    resolve: bool,
    now_ms: i64,
) !u64 {
    if (!idValid(thread_id)) return error.InvalidInput;
    var store = try load(gpa, io, id_dir);
    if (store.events >= max_events) return error.LimitExceeded;
    _ = store.findThread(thread_id) orelse return error.NotFound;
    const next_seq = store.seq + 1;
    try appendEvent(gpa, io, id_dir, .{
        .seq = next_seq,
        .op = .apply,
        .thread_id = thread_id,
        .file = file,
        .author = validAuthor(author) orelse "Anonymous",
        .resolved = resolve,
        .after_line = after_line,
        .line_delta = if (line_delta != 0) line_delta else null,
        .ts = now_ms,
    });
    return next_seq;
}

pub fn setResolvedJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    now_ms: i64,
    thread_id: []const u8,
    input: ResolveInput,
) ![]const u8 {
    if (!idValid(thread_id)) return error.InvalidInput;
    const author: ?[]const u8 = if (input.author.len == 0)
        null
    else
        (validAuthor(input.author) orelse return error.InvalidInput);

    var store = try load(gpa, io, id_dir);
    if (store.events >= max_events) return error.LimitExceeded;
    _ = store.findThread(thread_id) orelse return error.NotFound;
    const next_seq = store.seq + 1;

    try appendEvent(gpa, io, id_dir, .{
        .seq = next_seq,
        .op = .resolve,
        .thread_id = thread_id,
        .resolved = input.resolved,
        .author = author,
        .ts = now_ms,
    });

    return try std.json.Stringify.valueAlloc(gpa, .{
        .seq = next_seq,
        .resolved = input.resolved,
        .resolved_by = if (input.resolved) author else null,
    }, .{ .emit_null_optional_fields = false });
}

pub fn deleteCommentJson(
    gpa: Allocator,
    io: Io,
    id_dir: Dir,
    caller_secret: ?[]const u8,
    now_ms: i64,
    thread_id: []const u8,
    comment_id: []const u8,
) ![]const u8 {
    if (!idValid(thread_id) or !idValid(comment_id)) return error.InvalidInput;
    const caller_hash = hashSecret(caller_secret) orelse return error.Forbidden;

    var store = try load(gpa, io, id_dir);
    const thread = store.findThread(thread_id) orelse return error.NotFound;

    const owner_hash = findOwnerHash(thread, comment_id) orelse return error.NotFound;
    if (!secretMatches(owner_hash, caller_hash)) return error.Forbidden;

    const next_seq = store.seq + 1;
    try appendEvent(gpa, io, id_dir, .{
        .seq = next_seq,
        .op = .delete,
        .thread_id = thread_id,
        .comment_id = comment_id,
        .ts = now_ms,
    });

    return try std.json.Stringify.valueAlloc(gpa, .{ .seq = next_seq, .deleted = true }, .{});
}

fn findOwnerHash(thread: *const StoredThread, comment_id: []const u8) ??[]const u8 {
    if (std.mem.eql(u8, thread.root_comment_id, comment_id)) return thread.owner_hash;
    for (thread.replies.items) |r| {
        if (!r.deleted and std.mem.eql(u8, r.id, comment_id)) return r.owner_hash;
    }
    return null;
}

test "comments lifecycle, secret hash auth, since=204, and truncated tail recovery" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "share");
    const root = try tmp.dir.openDir(io, "share", .{});
    defer root.close(io);
    try root.writeFile(io, .{ .sub_path = "README.md", .data = "# Hello\n" });

    const alice_secret = "alice-secret-token-1234567890abcdef";
    const bob_secret = "bob-secret-token-fedcba0987654321";

    // Invalid file path rejected.
    try std.testing.expectError(error.InvalidFile, createThreadJson(gpa, io, tmp.dir, root, alice_secret, 1000, .{
        .file = "../etc/passwd",
        .anchor = .{ .kind = .file },
        .author = "Alice",
        .body = "nope",
    }));
    try std.testing.expectError(error.InvalidFile, createThreadJson(gpa, io, tmp.dir, root, alice_secret, 1000, .{
        .file = "missing.md",
        .anchor = .{ .kind = .file },
        .author = "Alice",
        .body = "nope",
    }));

    // Create text-range thread as Alice.
    const created_raw = try createThreadJson(gpa, io, tmp.dir, root, alice_secret, 1000, .{
        .file = "README.md",
        .anchor = .{ .kind = .text, .start = 0, .end = 5, .exact = "Hello", .prefix = "", .suffix = "" },
        .author = "Alice",
        .body = "Looks good!",
    });
    const CreatedParsed = struct { seq: u64, thread: ThreadView };
    const created = try std.json.parseFromSliceLeaky(CreatedParsed, gpa, created_raw, .{});
    try std.testing.expectEqual(@as(u64, 1), created.seq);
    try std.testing.expect(created.thread.is_mine);

    // Reply as Bob.
    const reply_raw = try addReplyJson(gpa, io, tmp.dir, bob_secret, 2000, created.thread.id, .{
        .author = "Bob",
        .body = "Agreed!",
    });
    const ReplyParsed = struct { seq: u64, reply: ReplyView };
    const reply = try std.json.parseFromSliceLeaky(ReplyParsed, gpa, reply_raw, .{});
    try std.testing.expectEqual(@as(u64, 2), reply.seq);

    // List with matching since returns null (204).
    try std.testing.expectEqual(@as(?[]const u8, null), try listJson(gpa, io, tmp.dir, "README.md", 2, alice_secret));

    // List for Alice: never leaks owner_hash or secret; is_mine true on thread, false on Bob's reply.
    const list_alice = (try listJson(gpa, io, tmp.dir, "README.md", null, alice_secret)).?;
    try std.testing.expect(std.mem.indexOf(u8, list_alice, alice_secret) == null);
    try std.testing.expect(std.mem.indexOf(u8, list_alice, "owner_hash") == null);
    const parsed_list = try std.json.parseFromSliceLeaky(ListResponse, gpa, list_alice, .{});
    try std.testing.expectEqual(@as(usize, 1), parsed_list.threads.len);
    try std.testing.expect(parsed_list.threads[0].is_mine);
    try std.testing.expect(!parsed_list.threads[0].replies[0].is_mine);

    // Bob cannot delete Alice's thread (403).
    try std.testing.expectError(error.Forbidden, deleteCommentJson(gpa, io, tmp.dir, bob_secret, 3000, created.thread.id, created.thread.comment_id));

    // Bob CAN delete his own reply.
    _ = try deleteCommentJson(gpa, io, tmp.dir, bob_secret, 3100, created.thread.id, reply.reply.id);

    // Resolve thread.
    _ = try setResolvedJson(gpa, io, tmp.dir, 4000, created.thread.id, .{ .resolved = true, .author = "Alice" });

    // Append a simulated truncated crash tail line and verify replay survives.
    {
        const log_file = try tmp.dir.openFile(io, log_filename, .{ .mode = .read_write });
        defer log_file.close(io);
        const st = try log_file.stat(io);
        try log_file.writePositionalAll(io, "{\"seq\":99,\"op\":\"reply\",\"broken", st.size);
    }
    const after_crash = (try listJson(gpa, io, tmp.dir, "README.md", null, alice_secret)).?;
    const after_parsed = try std.json.parseFromSliceLeaky(ListResponse, gpa, after_crash, .{});
    try std.testing.expectEqual(@as(usize, 1), after_parsed.threads.len);
    try std.testing.expect(after_parsed.threads[0].resolved);
    try std.testing.expectEqual(@as(usize, 0), after_parsed.threads[0].replies.len);
}

test "line anchor bounds, safe u32 shift clamping, spanning shift, and since=0 204" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "files", .fromMode(0o700));
    var files_dir = try tmp.dir.openDir(io, "files", .{ .follow_symlinks = false });
    defer files_dir.close(io);
    try files_dir.writeFile(io, .{ .sub_path = "a.zig", .data = "l1\nl2\nl3\nl4\nl5\n" });

    // Empty store with since=0 returns null (204 No Content).
    try std.testing.expect((try listJson(gpa, io, tmp.dir, "a.zig", 0, null)) == null);

    // Reject u32-max line anchors at ingestion.
    try std.testing.expectError(error.InvalidAnchor, createThreadJson(gpa, io, tmp.dir, files_dir, null, 1000, .{
        .file = "a.zig",
        .author = "Evil",
        .body = "overflow attempt",
        .anchor = .{ .kind = .lines, .line_start = std.math.maxInt(u32), .line_end = std.math.maxInt(u32) },
    }));

    // Verify applyEvent clamps legacy out-of-range u32 shifts without panicking and shifts spanning anchors.
    var store: Store = .{};
    try applyEvent(gpa, &store, .{
        .seq = 1,
        .op = .thread,
        .id = "t_1",
        .file = "a.zig",
        .author = "A",
        .body = "base",
        .anchor = .{ .kind = .lines, .line_start = 2, .line_end = 2 },
        .ts = 1,
    });
    try applyEvent(gpa, &store, .{
        .seq = 2,
        .op = .thread,
        .id = "t_span",
        .file = "a.zig",
        .author = "B",
        .body = "spans line 2",
        .anchor = .{ .kind = .lines, .line_start = 1, .line_end = 5 },
        .ts = 2,
    });
    try applyEvent(gpa, &store, .{
        .seq = 3,
        .op = .thread,
        .id = "t_max",
        .file = "a.zig",
        .author = "C",
        .body = "legacy max",
        .anchor = .{ .kind = .lines, .line_start = std.math.maxInt(u32), .line_end = std.math.maxInt(u32) },
        .ts = 3,
    });
    try applyEvent(gpa, &store, .{
        .seq = 4,
        .op = .apply,
        .thread_id = "t_1",
        .file = "a.zig",
        .author = "A",
        .resolved = true,
        .after_line = 2,
        .line_delta = 3,
        .ts = 4,
    });
    try std.testing.expectEqual(@as(?u32, 1), store.findThread("t_span").?.anchor.line_start);
    try std.testing.expectEqual(@as(?u32, 8), store.findThread("t_span").?.anchor.line_end);
    try std.testing.expectEqual(@as(?u32, std.math.maxInt(u32)), store.findThread("t_max").?.anchor.line_start);
}
