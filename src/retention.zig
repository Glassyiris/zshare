const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const paths = @import("paths.zig");
const comments = @import("comments.zig");

const log = std.log.scoped(.retention);

// A colon cannot appear in a user-provided name, including in existing shares.
pub const marker = ".expires:at";
const max_seconds = 365 * std.time.s_per_day;
const sweep_seconds = 5 * std.time.s_per_min;

pub fn parseSeconds(value: []const u8) error{InvalidExpiration}!u32 {
    if (value.len == 0) return error.InvalidExpiration;
    for (value) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidExpiration;
    const seconds = std.fmt.parseInt(u32, value, 10) catch return error.InvalidExpiration;
    if (seconds > max_seconds) return error.InvalidExpiration;
    return seconds;
}

/// The marker is inside the staged UUID directory, next to the user-named directory.
/// Absence means no expiry; the signed big-endian value is epoch milliseconds.
pub fn save(io: Io, dir: Dir, deadline_ms: i64) !void {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(i64, &bytes, deadline_ms, .big);
    try dir.writeFile(io, .{ .sub_path = marker, .data = &bytes, .flags = .{ .exclusive = true, .permissions = .fromMode(0o600) } });
}

pub fn deadline(io: Io, dir: Dir, marker_path: []const u8) !?i64 {
    const file = dir.openFile(io, marker_path, .{ .follow_symlinks = false, .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(io);
    var bytes: [9]u8 = undefined;
    if (try file.readPositionalAll(io, &bytes, 0) != 8) return error.InvalidExpirationRecord;
    const deadline_ms = std.mem.readInt(i64, bytes[0..8], .big);
    if (deadline_ms <= 0) return error.InvalidExpirationRecord;
    return deadline_ms;
}

pub fn expired(io: Io, dir: Dir, marker_path: []const u8, now_ms: i64) !bool {
    const deadline_ms = (try deadline(io, dir, marker_path)) orelse return false;
    return now_ms >= deadline_ms;
}

pub fn run(io: Io, data: Dir, retired: Dir, locks: ?[]Io.Mutex) Io.Cancelable!void {
    while (true) {
        sweep(io, data, retired, locks, Io.Clock.real.now(io).toMilliseconds()) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            log.warn("expiration sweep failed: {s}", .{@errorName(err)});
        };
        try Io.sleep(io, .fromSeconds(sweep_seconds), .awake);
    }
}

fn sweep(io: Io, data: Dir, retired: Dir, locks: ?[]Io.Mutex, now_ms: i64) !void {
    // ponytail: scan UUID directories every five minutes; index deadlines if stores get large.
    var days = data.iterate();
    while (try days.next(io)) |day_entry| {
        if (!paths.dateValid(day_entry.name)) continue;
        const day = data.openDir(io, day_entry.name, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => continue,
            else => return err,
        };
        defer day.close(io);
        var shares = day.iterate();
        while (try shares.next(io)) |entry| {
            if (!paths.uuidValid(entry.name) or (entry.kind != .directory and entry.kind != .unknown)) continue;
            var marker_buf: [36 + 1 + marker.len]u8 = undefined;
            const marker_path = std.fmt.bufPrint(&marker_buf, "{s}/{s}", .{ entry.name, marker }) catch unreachable;
            const is_expired = expired(io, day, marker_path, now_ms) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                log.warn("expiration record: {s}", .{@errorName(err)});
                continue;
            };
            if (!is_expired) continue;
            // Acquire the share's shard lock before detaching so concurrent mutations finish cleanly.
            const maybe_lock: ?*Io.Mutex = if (locks) |ls| &ls[comments.shardIndex(entry.name, ls.len)] else null;
            if (maybe_lock) |l| try l.lock(io);
            defer if (maybe_lock) |l| l.unlock(io);

            // Detach files and expiry metadata together before recursively deleting anything.
            var retired_buf: [10 + 1 + 36]u8 = undefined;
            const retired_name = std.fmt.bufPrint(&retired_buf, "{s}-{s}", .{ day_entry.name, entry.name }) catch unreachable;
            day.rename(entry.name, retired, retired_name, io) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                log.warn("retire expired share: {s}", .{@errorName(err)});
            };
        }
    }
    // Also finish a reclamation interrupted by a previous process exit.
    var trash = retired.iterate();
    while (try trash.next(io)) |entry| {
        if (entry.name.len != 47 or entry.name[10] != '-' or
            !paths.dateValid(entry.name[0..10]) or !paths.uuidValid(entry.name[11..])) continue;
        retired.deleteTree(io, entry.name) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            log.warn("remove expired share: {s}", .{@errorName(err)});
        };
    }
}

test "deadline survives reopening and cleanup removes only expired shares" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const day = "2026-01-01/";
    const old = day ++ "00000000-0000-4000-8000-000000000001";
    const live = day ++ "00000000-0000-4000-8000-000000000002";
    const legacy = day ++ "00000000-0000-4000-8000-000000000003";
    for ([_][]const u8{ old, live, legacy }) |name| try tmp.dir.createDirPath(io, name);
    const retired = try tmp.dir.createDirPathOpen(io, ".expired", .{ .open_options = .{ .iterate = true } });
    defer retired.close(io);
    for ([_][]const u8{ old, live }, [_]i64{ 1_000, 2_000 }) |name, deadline_ms| {
        const dir = try tmp.dir.openDir(io, name, .{});
        defer dir.close(io);
        try save(io, dir, deadline_ms);
        try dir.writeFile(io, .{ .sub_path = "content", .data = "sample" });
    }
    try std.testing.expectEqual(@as(?i64, 1_000), try deadline(io, tmp.dir, old ++ "/" ++ marker));
    try std.testing.expectEqual(@as(?i64, null), try deadline(io, tmp.dir, legacy ++ "/" ++ marker));
    try std.testing.expect(!try expired(io, tmp.dir, old ++ "/" ++ marker, 999));
    try std.testing.expect(try expired(io, tmp.dir, old ++ "/" ++ marker, 1000));
    try sweep(io, tmp.dir, retired, null, 1000);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, old, .{}));
    try std.testing.expectEqual(.directory, (try tmp.dir.statFile(io, live, .{})).kind);
    try std.testing.expectEqual(.directory, (try tmp.dir.statFile(io, legacy, .{})).kind);
    var trash = retired.iterate();
    try std.testing.expect((try trash.next(io)) == null);
}
