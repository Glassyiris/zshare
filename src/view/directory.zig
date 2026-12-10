const std = @import("std");
const paths = @import("../paths.zig");
const types = @import("types.zig");
const html = @import("html.zig");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;

pub const ReadmeCandidate = struct {
    name: []const u8,
    size: u64,
};

pub fn findReadme(io: Io, root: Io.Dir, relative: []const u8) ?ReadmeCandidate {
    const dir = root.openDir(io, if (relative.len == 0) "." else relative, .{ .follow_symlinks = false }) catch return null;
    defer dir.close(io);
    for ([_][]const u8{ "README.md", "readme.md", "Readme.md" }) |candidate| {
        const st = dir.statFile(io, candidate, .{ .follow_symlinks = false }) catch continue;
        if (st.kind == .file and st.size <= types.text_limit) return .{ .name = candidate, .size = st.size };
    }
    return null;
}

const Entry = struct {
    name: []const u8,
    is_dir: bool,
    size: u64,
    preview: types.PreviewKind,

    fn lessThan(_: void, lhs: Entry, rhs: Entry) bool {
        if (lhs.is_dir != rhs.is_dir) return lhs.is_dir;
        return std.mem.lessThan(u8, lhs.name, rhs.name);
    }

    fn icon(self: Entry) []const u8 {
        if (self.is_dir) return html.icons.folder;
        return switch (self.preview) {
            .markdown => html.icons.doc,
            .html => html.icons.globe,
            .csv => html.icons.table,
            .code => html.icons.code,
            .image => html.icons.image,
            .none => html.icons.file,
        };
    }
};

pub fn renderPage(
    out: *Writer,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    site: types.Site,
    url_prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    encoded: []const u8,
    meta: types.ShareMeta,
    readme: ?ReadmeCandidate,
) !void {
    const heading = if (relative.len == 0) name else std.fs.path.basenamePosix(relative);
    try out.writeAll("<section class=\"dir-shell\"><div class=\"dir-hero\"><div class=\"dir-hero-main\"><h1>");
    try html.escape(out, heading);
    try out.writeAll("</h1><div class=\"dir-meta\"><span class=\"meta-item\">");
    try html.escape(out, meta.date);
    try out.writeAll("</span><span class=\"meta-item\" id=\"dir-count\"></span>");
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll("</div></div><label class=\"dir-search\"><span class=\"visually-hidden\">Filter files</span>" ++ html.icons.search ++ "<input type=\"search\" id=\"dir-filter\" placeholder=\"Filter files… (/)\" autocomplete=\"off\"></label></div>");

    try out.writeAll("<div class=\"dir-card\">");
    try renderList(out, gpa, io, root, url_prefix, relative, encoded, null, false);
    try out.writeAll("<p id=\"dir-empty-filter\" class=\"notice-inline\" hidden>No matching files in this directory.</p></div>");

    if (readme) |rm| {
        const rm_rel = if (relative.len == 0) rm.name else try std.fmt.allocPrint(gpa, "{s}/{s}", .{ relative, rm.name });
        defer if (relative.len != 0) gpa.free(rm_rel);
        const rm_encoded = try paths.encode(gpa, rm_rel);
        defer if (rm_encoded.ptr != rm_rel.ptr) gpa.free(rm_encoded);

        if (root.openFile(io, rm_rel, .{ .follow_symlinks = false, .allow_directory = false })) |file| {
            defer file.close(io);
            var reader = file.reader(io, &.{});
            if (reader.interface.allocRemaining(gpa, .limited(types.text_limit))) |bytes| {
                defer gpa.free(bytes);
                if (std.unicode.utf8ValidateSlice(bytes)) {
                    try out.writeAll("<section class=\"readme-card\"><div class=\"readme-head\"><span class=\"readme-label\">" ++ html.icons.doc ++ "<span>");
                    try html.escape(out, rm.name);
                    try out.writeAll("</span></span><a class=\"readme-open\" href=\"");
                    try html.fileUrl(out, "", url_prefix, rm_encoded);
                    try out.writeAll("\">Open standalone →</a></div><article id=\"markdown\" data-raw-url=\"");
                    try html.fileUrl(out, site.content_base, url_prefix, rm_encoded);
                    try out.writeAll("\" data-share-prefix=\"");
                    try html.escape(out, url_prefix);
                    try out.writeAll("\"><noscript>Enable JavaScript for the sanitized Markdown preview.</noscript></article><textarea hidden id=\"markdown-input\">");
                    try html.escape(out, bytes);
                    try out.writeAll("</textarea></section>");
                }
            } else |_| {}
        } else |_| {}
    }
    try out.writeAll("</section>");
}

pub fn renderList(
    out: *Writer,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    prefix: []const u8,
    relative: []const u8,
    encoded: []const u8,
    selected: ?[]const u8,
    compact: bool,
) !void {
    const dir = try root.openDir(io, if (relative.len == 0) "." else relative, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);

    var entries: std.ArrayList(Entry) = .empty;
    defer {
        for (entries.items) |entry| gpa.free(entry.name);
        entries.deinit(gpa);
    }

    var list = dir.iterateAssumeFirstIteration();
    var folder_count: usize = 0;
    var file_count: usize = 0;
    while (try list.next(io)) |entry| {
        if (!paths.segmentValid(entry.name)) continue;
        const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
        if (st.kind != .directory and st.kind != .file) continue;
        const is_d = st.kind == .directory;
        if (is_d) folder_count += 1 else file_count += 1;
        const copy = try gpa.dupe(u8, entry.name);
        errdefer gpa.free(copy);
        try entries.append(gpa, .{
            .name = copy,
            .is_dir = is_d,
            .size = if (is_d) 0 else st.size,
            .preview = if (is_d) .none else types.typeFor(entry.name).preview,
        });
    }

    if (entries.items.len == 0) return out.writeAll("<p class=\"notice-inline\">This directory is empty.</p>");
    std.mem.sortUnstable(Entry, entries.items, {}, Entry.lessThan);
    if (!compact) {
        try out.print("<ul id=\"dir-entries\" class=\"entries\" data-folders=\"{d}\" data-files=\"{d}\">", .{ folder_count, file_count });
    } else {
        try out.writeAll("<ul class=\"entries entries-compact\">");
    }

    for (entries.items) |entry| {
        const encoded_name = try paths.encode(gpa, entry.name);
        defer if (encoded_name.ptr != entry.name.ptr) gpa.free(encoded_name);
        try out.writeAll("<li data-entry-name=\"");
        try html.escape(out, entry.name);
        try out.writeAll("\"><a href=\"");
        try html.fileUrl(out, "", prefix, encoded);
        if (encoded.len != 0) try out.writeByte('/');
        try html.escape(out, encoded_name);
        const current = if (selected) |name| !entry.is_dir and std.mem.eql(u8, entry.name, name) else false;
        try out.writeAll(if (current) "\" aria-current=\"page\">" else "\">");
        try out.writeAll("<span class=\"entry-main\"><span class=\"entry-icon\">");
        try out.writeAll(entry.icon());
        try out.writeAll("</span><span class=\"entry-name\">");
        try html.escape(out, entry.name);
        if (entry.is_dir) try out.writeByte('/');
        try out.writeAll("</span></span>");
        if (!compact) {
            try out.writeAll("<span class=\"entry-meta\">");
            if (entry.is_dir) {
                try out.writeAll("Folder");
            } else {
                try out.print("{f}", .{types.HumanSize{ .bytes = entry.size }});
            }
            try out.writeAll("</span>");
        }
        try out.writeAll("</a></li>");
    }
    try out.writeAll("</ul>");
}
