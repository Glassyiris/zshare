const std = @import("std");
const types = @import("types.zig");
const Writer = std.Io.Writer;

pub fn attrChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "!#$&+-.^_`|~", c) != null;
}

pub fn escape(out: *Writer, value: []const u8) Writer.Error!void {
    var start: usize = 0;
    for (value, 0..) |c, i| {
        const entity = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => continue,
        };
        try out.writeAll(value[start..i]);
        try out.writeAll(entity);
        start = i + 1;
    }
    try out.writeAll(value[start..]);
}

pub fn fileUrl(out: *Writer, origin: []const u8, prefix: []const u8, encoded: []const u8) Writer.Error!void {
    try escape(out, origin);
    try escape(out, prefix);
    try escape(out, encoded);
}

pub fn actionLink(
    out: *Writer,
    prefix: []const u8,
    encoded: []const u8,
    query: []const u8,
    label_html: []const u8,
    current: bool,
    class_name: []const u8,
) Writer.Error!void {
    try out.print("<a class=\"{s}\" href=\"", .{class_name});
    try fileUrl(out, "", prefix, encoded);
    try out.print("{s}\"{s}>{s}</a>", .{ query, if (current) " aria-current=\"page\"" else "", label_html });
}

pub fn breadcrumbs(
    out: *Writer,
    prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    encoded: []const u8,
    inline_mode: bool,
) Writer.Error!void {
    try out.print("<nav class=\"breadcrumbs{s}\" aria-label=\"Path\"><ol><li>", .{if (inline_mode) " breadcrumbs-inline" else ""});
    if (relative.len == 0) {
        try out.writeAll("<span aria-current=\"page\">");
        try escape(out, name);
        try out.writeAll("</span></li>");
    } else {
        try out.writeAll("<a href=\"");
        try escape(out, prefix);
        try out.writeAll("\">");
        try escape(out, name);
        try out.writeAll("</a></li>");

        var names = std.mem.splitScalar(u8, relative, '/');
        var encoded_parts = std.mem.splitScalar(u8, encoded, '/');
        var end: usize = 0;
        while (names.next()) |part| {
            end += encoded_parts.next().?.len;
            if (end == encoded.len) {
                try out.writeAll("<li><span aria-current=\"page\">");
                try escape(out, part);
                try out.writeAll("</span></li>");
            } else {
                try out.writeAll("<li><a href=\"");
                try fileUrl(out, "", prefix, encoded[0..end]);
                try out.writeAll("\">");
                try escape(out, part);
                try out.writeAll("</a></li>");
                end += 1;
            }
        }
    }
    try out.writeAll("</ol></nav>");
}

/// Crisp inline SVG icons (zero external requests, 100% CSP compliant).
pub const icons = struct {
    pub const brand = "<img class=\"brand-mark\" src=\"" ++ types.asset_prefix ++ "icon.svg\" width=\"20\" height=\"20\" alt=\"\">";
    pub const sidebar = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"><rect x=\"2.5\" y=\"3.5\" width=\"15\" height=\"13\" rx=\"2\"/><path d=\"M7.5 3.5v13\"/></svg>";
    pub const wide = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M7 6 3 10l4 4M13 6l4 4-4 4\"/></svg>";
    pub const present = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2.5\" y=\"3.5\" width=\"15\" height=\"10\" rx=\"1.5\"/><path d=\"M10 13.5v3M7 16.5h6\"/></svg>";
    pub const comment = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M4 5.5A2.5 2.5 0 0 1 6.5 3h7A2.5 2.5 0 0 1 16 5.5v5A2.5 2.5 0 0 1 13.5 13H9l-3.5 3v-3H6.5A2.5 2.5 0 0 1 4 10.5v-5Z\"/></svg>";
    pub const edit = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.8 3.6a1.8 1.8 0 0 1 2.6 2.6L7.4 15.2l-3.6.9.9-3.6 9.1-8.9Z\"/><path d=\"M12 5.4 14.6 8\"/></svg>";
    pub const history = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3.5 10a6.5 6.5 0 1 0 1.9-4.6L3.5 7.3\"/><path d=\"M3.5 3.8v3.5h3.5\"/><path d=\"M10 6.5V10l2.4 1.5\"/></svg>";
    pub const download = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M10 3.5v9M6.5 9.5 10 13l3.5-3.5M3.5 15.5h13\"/></svg>";
    pub const link = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8.5 11.5a3.5 3.5 0 0 0 5 0l2-2a3.5 3.5 0 0 0-5-5l-1 1\"/><path d=\"M11.5 8.5a3.5 3.5 0 0 0-5 0l-2 2a3.5 3.5 0 0 0 5 5l1-1\"/></svg>";
    pub const copy = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"7\" y=\"7\" width=\"9.5\" height=\"9.5\" rx=\"1.5\"/><path d=\"M4.5 13H4a1.5 1.5 0 0 1-1.5-1.5V4A1.5 1.5 0 0 1 4 2.5h7.5A1.5 1.5 0 0 1 13 4v.5\"/></svg>";
    pub const theme = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"><circle cx=\"10\" cy=\"10\" r=\"3.2\"/><path d=\"M10 2.5v1.8M10 15.7v1.8M2.5 10h1.8M15.7 10h1.8M4.7 4.7l1.3 1.3M14 14l1.3 1.3M15.3 4.7 14 6M6 14l-1.3 1.3\"/></svg>";
    pub const search = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"15\" height=\"15\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"><circle cx=\"9\" cy=\"9\" r=\"5.5\"/><path d=\"m13.5 13.5 3.5 3.5\"/></svg>";
    pub const folder = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 5.5A1.5 1.5 0 0 1 4 4h3.6l1.7 2H16a1.5 1.5 0 0 1 1.5 1.5v7A1.5 1.5 0 0 1 16 16H4a1.5 1.5 0 0 1-1.5-1.5v-9Z\"/></svg>";
    pub const doc = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M5 3h6.5L15 6.5V16a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1Z\"/><path d=\"M11.5 3v3.5H15M7 10h6M7 13h4\"/></svg>";
    pub const code = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"m7 6.5-3.5 3.5L7 13.5M13 6.5l3.5 3.5-3.5 3.5M11 4.5l-2 11\"/></svg>";
    pub const globe = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"10\" cy=\"10\" r=\"7\"/><path d=\"M3 10h14M10 3a11 11 0 0 1 0 14M10 3a11 11 0 0 0 0 14\"/></svg>";
    pub const image = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"3\" y=\"4\" width=\"14\" height=\"12\" rx=\"1.5\"/><circle cx=\"7.5\" cy=\"8\" r=\"1.2\"/><path d=\"m3.5 14 4-4 3 3 2.5-2.5 3.5 3.5\"/></svg>";
    pub const table = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"3\" y=\"4\" width=\"14\" height=\"12\" rx=\"1.5\"/><path d=\"M3 8.5h14M8.2 8.5V16\"/></svg>";
    pub const file = "<svg class=\"ic\" viewBox=\"0 0 20 20\" width=\"16\" height=\"16\" aria-hidden=\"true\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M5 3h6.5L15 6.5V16a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1Z\"/><path d=\"M11.5 3v3.5H15\"/></svg>";
};
