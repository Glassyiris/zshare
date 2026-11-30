const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_depth = 32;
pub const max_relative = 1023;

pub fn segmentValid(segment: []const u8) bool {
    if (segment.len == 0 or segment.len > 255 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return false;
    if (!std.unicode.utf8ValidateSlice(segment)) return false;
    for (segment) |ch| switch (ch) {
        0...31, 127, '/', '\\', ':' => return false,
        else => {},
    };
    return true;
}

pub fn relativeValid(path: []const u8) bool {
    if (path.len > max_relative) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    var depth: usize = 0;
    while (parts.next()) |part| {
        depth += 1;
        if (depth > max_depth or !segmentValid(part)) return false;
    }
    return true;
}

pub fn dateValid(date: []const u8) bool {
    if (date.len != 10) return false;
    for (date, 0..) |ch, i| {
        const expected = if (i == 4 or i == 7) ch == '-' else std.ascii.isDigit(ch);
        if (!expected) return false;
    }
    return true;
}

pub fn uuidValid(uuid: []const u8) bool {
    if (uuid.len != 36) return false;
    for (uuid, 0..) |ch, i| switch (i) {
        8, 13, 18, 23 => if (ch != '-') return false,
        else => if (!std.ascii.isDigit(ch) and (ch < 'a' or ch > 'f')) return false,
    };
    return true;
}

fn isUnreserved(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or switch (ch) {
        '-', '_', '.', '~', '/' => true,
        else => false,
    };
}

pub fn encode(gpa: Allocator, raw: []const u8) ![]const u8 {
    var extra: usize = 0;
    for (raw) |ch| {
        if (!isUnreserved(ch)) extra += 2;
    }
    if (extra == 0) return raw;

    const hex = "0123456789ABCDEF";
    const encoded = try gpa.alloc(u8, raw.len + extra);
    var pos: usize = 0;
    for (raw) |ch| {
        if (isUnreserved(ch)) {
            encoded[pos] = ch;
            pos += 1;
        } else {
            encoded[pos..][0..3].* = .{ '%', hex[ch >> 4], hex[ch & 0x0f] };
            pos += 3;
        }
    }
    return encoded;
}

/// Decodes a URL path component exactly once; escaped separators never create new path segments.
pub fn decode(gpa: Allocator, encoded: []const u8) ![]const u8 {
    return percentDecode(gpa, encoded, false);
}

/// Decodes a query value; permits `/` (validated downstream by `relativeValid`), rejects NUL and `\`.
pub fn decodeQuery(gpa: Allocator, encoded: []const u8) ![]const u8 {
    return percentDecode(gpa, encoded, true);
}

fn percentDecode(gpa: Allocator, encoded: []const u8, allow_slash: bool) ![]const u8 {
    const first = std.mem.findScalar(u8, encoded, '%') orelse return encoded;
    const raw = try gpa.alloc(u8, encoded.len);
    errdefer gpa.free(raw);
    @memcpy(raw[0..first], encoded[0..first]);

    var src = first;
    var dest = first;
    while (src < encoded.len) : (dest += 1) {
        const ch = encoded[src];
        src += 1;
        if (ch != '%') {
            raw[dest] = ch;
            continue;
        }
        if (encoded.len - src < 2) return error.InvalidPath;
        const high = std.fmt.charToDigit(encoded[src], 16) catch return error.InvalidPath;
        const low = std.fmt.charToDigit(encoded[src + 1], 16) catch return error.InvalidPath;
        const decoded: u8 = high * 16 + low;
        if (decoded == 0 or decoded == '\\' or (!allow_slash and decoded == '/')) return error.InvalidPath;
        raw[dest] = decoded;
        src += 2;
    }
    return raw[0..dest];
}

test "share path stays scoped after URL decoding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();

    try std.testing.expectError(error.InvalidPath, decode(gpa, "docs%2Findex.html"));
    try std.testing.expectEqualStrings("docs/index.html", try decodeQuery(gpa, "docs%2Findex.html"));
    try std.testing.expect(!relativeValid(try decode(gpa, "docs/%2e%2e/index.html")));

    const path = "巡检 #1/100% ready.md";
    const encoded = try encode(gpa, path);
    try std.testing.expectEqualStrings("%E5%B7%A1%E6%A3%80%20%231/100%25%20ready.md", encoded);
    try std.testing.expectEqualStrings(path, try decode(gpa, encoded));
}
