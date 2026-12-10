const std = @import("std");
const upload = @import("upload.zig");
const IpAddress = std.Io.net.IpAddress;
const Allocator = std.mem.Allocator;

pub const endpoint = "/api/v1/shares";
pub const name_header = "x-zshare-name";
pub const entry_header = "x-zshare-entry";
pub const filename_header = "x-zshare-filename";
pub const expires_header = "x-zshare-expires-in";
pub const client_secret_header = "x-zshare-client-secret";
pub const edit_policy_header = "x-zshare-edit-policy";
pub const edit_token_header = "x-zshare-edit-token";

pub const Share = struct {
    url: []const u8,
    entry_url: []const u8,
    edit_policy: ?[]const u8 = null,
    edit_token: ?[]const u8 = null,
};

pub fn mime(kind: upload.Kind) []const u8 {
    return switch (kind) {
        .file => "application/octet-stream",
        .zip => "application/zip",
        .tar => "application/x-tar",
        .tar_gz => "application/gzip",
    };
}

pub fn kindFromMime(value: []const u8) ?upload.Kind {
    inline for (std.enums.values(upload.Kind)) |kind| {
        if (std.ascii.eqlIgnoreCase(mime(kind), value)) return kind;
    }
    return null;
}

pub const Origin = struct {
    url: []const u8,
    authority: []const u8,
    host: []const u8,

    pub fn parse(gpa: Allocator, text: []const u8) !Origin {
        const raw = if (std.mem.endsWith(u8, text, "/")) text[0 .. text.len - 1] else text;
        const scheme, const authority = std.mem.cut(u8, raw, "://") orelse return error.InvalidOrigin;
        const https = std.mem.eql(u8, scheme, "https");
        if (!https and !std.mem.eql(u8, scheme, "http")) return error.InvalidOrigin;
        const host_end = if (std.mem.startsWith(u8, authority, "["))
            (std.mem.findScalar(u8, authority, ']') orelse return error.InvalidOrigin) + 1
        else
            std.mem.findScalar(u8, authority, ':') orelse authority.len;
        const raw_host = authority[0..host_end];
        const rest = authority[host_end..];
        const port = if (rest.len == 0) (if (https) @as(u16, 443) else 80) else blk: {
            if (rest[0] != ':' or rest.len == 1) return error.InvalidOrigin;
            for (rest[1..]) |c| if (!std.ascii.isDigit(c)) return error.InvalidOrigin;
            break :blk std.fmt.parseInt(u16, rest[1..], 10) catch return error.InvalidOrigin;
        };
        if (port == 0) return error.InvalidOrigin;
        const host = blk: {
            if (std.mem.startsWith(u8, raw_host, "[")) {
                const ip = IpAddress.parseIp6(raw_host[1 .. raw_host.len - 1], 0) catch return error.InvalidOrigin;
                const formatted = try std.fmt.allocPrint(gpa, "{f}", .{ip});
                break :blk formatted[0 .. formatted.len - ":0".len];
            }
            std.Io.net.HostName.validate(raw_host) catch return error.InvalidOrigin;
            if (std.mem.endsWith(u8, raw_host, ".")) return error.InvalidOrigin;
            break :blk try std.ascii.allocLowerString(gpa, raw_host);
        };
        if (!https and !std.mem.eql(u8, host, "localhost") and !std.mem.eql(u8, host, "127.0.0.1") and !std.mem.eql(u8, host, "[::1]")) {
            return error.HttpsRequired;
        }
        const canonical_authority = if ((https and port == 443) or (!https and port == 80))
            host
        else
            try std.fmt.allocPrint(gpa, "{s}:{d}", .{ host, port });
        return .{
            .url = try std.fmt.allocPrint(gpa, "{s}://{s}", .{ scheme, canonical_authority }),
            .authority = canonical_authority,
            .host = host,
        };
    }
};

test "Origin.parse enforces HTTPS for non-loopback hosts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();

    const local = try Origin.parse(gpa, "http://localhost:8080/");
    try std.testing.expectEqualStrings("http://localhost:8080", local.url);

    const https = try Origin.parse(gpa, "https://share.example.com:443");
    try std.testing.expectEqualStrings("https://share.example.com", https.url);

    try std.testing.expectError(error.HttpsRequired, Origin.parse(gpa, "http://share.example.com"));
}
