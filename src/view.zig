const std = @import("std");
const paths = @import("paths.zig");
const protocol = @import("protocol.zig");
const edits = @import("edits.zig");
const types = @import("view/types.zig");
const html = @import("view/html.zig");
const directory = @import("view/directory.zig");
const page = @import("view/page.zig");

const Io = std.Io;
const Writer = Io.Writer;
const Request = std.http.Server.Request;
const Header = std.http.Header;
const Allocator = std.mem.Allocator;

pub const Site = types.Site;
pub const Mode = types.Mode;
pub const ShareMeta = types.ShareMeta;

const private_headers = [_]Header{
    .{ .name = "cache-control", .value = "no-store" },
    .{ .name = "referrer-policy", .value = "no-referrer" },
    .{ .name = "x-content-type-options", .value = "nosniff" },
};
const html_mime: Header = .{ .name = "content-type", .value = "text/html; charset=utf-8" };
const text_mime: Header = .{ .name = "content-type", .value = "text/plain; charset=utf-8" };
const no_execution: Header = .{
    .name = "content-security-policy",
    .value = "default-src 'none'; sandbox; frame-ancestors 'none'",
};

fn private(comptime n: usize, extra: [n]Header) [private_headers.len + n]Header {
    var headers: [private_headers.len + n]Header = undefined;
    @memcpy(headers[0..private_headers.len], &private_headers);
    @memcpy(headers[private_headers.len..], &extra);
    return headers;
}

const assets = .{
    .{ "theme.js", "text/javascript; charset=utf-8", @embedFile("theme_js") },
    .{ "view.css", "text/css; charset=utf-8", @embedFile("view_css") },
    .{ "view.js", "text/javascript; charset=utf-8", @embedFile("view_js") },
    .{ "editor.js", "text/javascript; charset=utf-8", @embedFile("editor_js") },
    .{ "diff.js", "text/javascript; charset=utf-8", @embedFile("diff_js") },
    .{ "comments.js", "text/javascript; charset=utf-8", @embedFile("comments_js") },
    .{ "paste.js", "text/javascript; charset=utf-8", @embedFile("paste_js") },
    .{ "marked.js", "text/javascript; charset=utf-8", @embedFile("marked_js") },
    .{ "purify.js", "text/javascript; charset=utf-8", @embedFile("purify_js") },
    .{ "mermaid.js", "text/javascript; charset=utf-8", @embedFile("mermaid_js") },
    .{ "katex.js", "text/javascript; charset=utf-8", @embedFile("katex_js") },
    .{ "katex.css", "text/css; charset=utf-8", @embedFile("katex_css") },
    .{ "fonts/KaTeX_AMS-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_AMS-Regular.woff2") },
    .{ "fonts/KaTeX_Caligraphic-Bold.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Caligraphic-Bold.woff2") },
    .{ "fonts/KaTeX_Caligraphic-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Caligraphic-Regular.woff2") },
    .{ "fonts/KaTeX_Fraktur-Bold.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Fraktur-Bold.woff2") },
    .{ "fonts/KaTeX_Fraktur-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Fraktur-Regular.woff2") },
    .{ "fonts/KaTeX_Main-Bold.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Main-Bold.woff2") },
    .{ "fonts/KaTeX_Main-BoldItalic.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Main-BoldItalic.woff2") },
    .{ "fonts/KaTeX_Main-Italic.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Main-Italic.woff2") },
    .{ "fonts/KaTeX_Main-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Main-Regular.woff2") },
    .{ "fonts/KaTeX_Math-BoldItalic.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Math-BoldItalic.woff2") },
    .{ "fonts/KaTeX_Math-Italic.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Math-Italic.woff2") },
    .{ "fonts/KaTeX_SansSerif-Bold.woff2", "font/woff2", @embedFile("katex_font_KaTeX_SansSerif-Bold.woff2") },
    .{ "fonts/KaTeX_SansSerif-Italic.woff2", "font/woff2", @embedFile("katex_font_KaTeX_SansSerif-Italic.woff2") },
    .{ "fonts/KaTeX_SansSerif-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_SansSerif-Regular.woff2") },
    .{ "fonts/KaTeX_Script-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Script-Regular.woff2") },
    .{ "fonts/KaTeX_Size1-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Size1-Regular.woff2") },
    .{ "fonts/KaTeX_Size2-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Size2-Regular.woff2") },
    .{ "fonts/KaTeX_Size3-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Size3-Regular.woff2") },
    .{ "fonts/KaTeX_Size4-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Size4-Regular.woff2") },
    .{ "fonts/KaTeX_Typewriter-Regular.woff2", "font/woff2", @embedFile("katex_font_KaTeX_Typewriter-Regular.woff2") },
    .{ "highlight.js", "text/javascript; charset=utf-8", @embedFile("highlight_js") },
    .{ "highlight.css", "text/css; charset=utf-8", @embedFile("highlight_css") },
    .{ "highlight-dark.css", "text/css; charset=utf-8", @embedFile("highlight_dark_css") },
    .{ "highlight-dockerfile.js", "text/javascript; charset=utf-8", @embedFile("highlight_dockerfile_js") },
    .{ "highlight-zig.js", "text/javascript; charset=utf-8", @embedFile("highlight_zig_js") },
    .{ "icon.svg", "image/svg+xml", @embedFile("icon_svg") },
};

fn inlineScriptSha256(comptime doc: []const u8) [44]u8 {
    @setEvalBranchQuota(200_000);
    const open_tag = "<script>";
    const close_tag = "</script>";
    const start = (std.mem.indexOf(u8, doc, open_tag) orelse @compileError("missing inline <script>")) + open_tag.len;
    const end = std.mem.indexOfPos(u8, doc, start, close_tag) orelse @compileError("missing closing </script>");
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(doc[start..end], &digest, .{});
    var encoded: [44]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&encoded, &digest);
    return encoded;
}

const preview_frame_hash = inlineScriptSha256(@embedFile("preview_frame_html"));
const mermaid_frame_hash = inlineScriptSha256(@embedFile("mermaid_frame_html"));

pub fn asset(req: *Request, gpa: Allocator, target: []const u8, main_origin: []const u8) !bool {
    const path = std.mem.sliceTo(target, '?');
    if (std.mem.eql(u8, path, types.asset_prefix ++ "preview-frame.html")) {
        if (try reading(req)) {
            const csp = try std.fmt.allocPrint(
                gpa,
                "sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors {s}; script-src 'sha256-{s}'; style-src 'unsafe-inline'; img-src data:; font-src data:",
                .{ main_origin, &preview_frame_hash },
            );
            defer gpa.free(csp);
            try req.respond(@embedFile("preview_frame_html"), .{
                .keep_alive = false,
                .extra_headers = &.{
                    html_mime,
                    .{ .name = "x-content-type-options", .value = "nosniff" },
                    .{ .name = "content-security-policy", .value = csp },
                },
            });
        }
        return true;
    }
    if (std.mem.eql(u8, path, types.asset_prefix ++ "mermaid-frame.html")) {
        if (try reading(req)) {
            const csp = try std.fmt.allocPrint(
                gpa,
                "sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors {s}; script-src {s}{s}mermaid.js 'sha256-{s}'; style-src 'unsafe-inline'; img-src data:; font-src data:",
                .{ main_origin, main_origin, types.asset_prefix, &mermaid_frame_hash },
            );
            defer gpa.free(csp);
            try req.respond(@embedFile("mermaid_frame_html"), .{
                .keep_alive = false,
                .extra_headers = &.{
                    html_mime,
                    .{ .name = "x-content-type-options", .value = "nosniff" },
                    .{ .name = "content-security-policy", .value = csp },
                },
            });
        }
        return true;
    }
    inline for (assets) |entry| {
        if (std.mem.eql(u8, path, types.asset_prefix ++ entry[0])) {
            if (try reading(req)) {
                try req.respond(entry[2], .{
                    .keep_alive = false,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = entry[1] },
                        .{ .name = "x-content-type-options", .value = "nosniff" },
                        no_execution,
                    },
                });
            }
            return true;
        }
    }
    return false;
}

pub fn home(req: *Request, gpa: Allocator, main_origin: []const u8) !void {
    const csp = try std.fmt.allocPrint(
        gpa,
        "default-src 'none'; script-src {s}{s}; style-src {s}{s}; img-src {s}{s}; connect-src {s}; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        .{ main_origin, types.asset_prefix, main_origin, types.asset_prefix, main_origin, types.asset_prefix, main_origin },
    );
    defer gpa.free(csp);
    return req.respond(@embedFile("paste_html"), .{
        .keep_alive = false,
        .extra_headers = &private(2, .{
            html_mime,
            .{ .name = "content-security-policy", .value = csp },
        }),
    });
}

pub fn show(
    req: *Request,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    site: Site,
    url_prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    mode: Mode,
    meta: ShareMeta,
) !void {
    if (!try reading(req)) return;
    var opened_file: ?Io.File = null;
    defer if (opened_file) |f| f.close(io);

    const stat: Io.File.Stat = if (relative.len == 0)
        try root.stat(io)
    else blk: {
        const f = root.openFile(io, relative, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.IsDir => break :blk try root.statFile(io, relative, .{ .follow_symlinks = false }),
            else => return err,
        };
        opened_file = f;
        break :blk try f.stat(io);
    };
    const is_dir = stat.kind == .directory;
    if (!is_dir and stat.kind != .file) return error.FileNotFound;
    if (is_dir and mode != .preview) {
        return req.respond("This is a directory, not a file.\n", .{
            .status = .bad_request,
            .keep_alive = false,
            .extra_headers = &private(2, .{ text_mime, no_execution }),
        });
    }

    const filename = if (relative.len == 0) name else std.fs.path.basenamePosix(relative);
    if (mode == .download) {
        var disposition: Writer.Allocating = .init(gpa);
        defer disposition.deinit();
        try disposition.writer.writeAll("attachment; filename*=UTF-8''");
        try std.Uri.Component.percentEncode(&disposition.writer, filename, html.attrChar);
        return sendOpenedFile(req, io, opened_file.?, stat.size, &private(3, .{
            .{ .name = "content-type", .value = "application/octet-stream" },
            .{ .name = "content-disposition", .value = disposition.written() },
            no_execution,
        }));
    }

    // Allow connect-src solely to main_origin for same-origin comments API; sandboxed HTML iframes remain opaque-origin.
    const csp = try std.fmt.allocPrint(
        gpa,
        "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; connect-src {s}; script-src {s}{s}; style-src {s}{s}; font-src {s}{s}; img-src {s}{s} {s}{s} data:; frame-src {s}{s} {s}{s}preview-frame.html {s}{s}mermaid-frame.html",
        .{ site.main_origin, site.main_origin, types.asset_prefix, site.main_origin, types.asset_prefix, site.main_origin, types.asset_prefix, site.main_origin, types.asset_prefix, site.content_base, url_prefix, site.content_base, url_prefix, site.main_origin, types.asset_prefix, site.main_origin, types.asset_prefix },
    );
    defer gpa.free(csp);
    const headers = private(2, .{ html_mime, .{ .name = "content-security-policy", .value = csp } });
    if (req.head.method == .HEAD) {
        return req.respond("", .{ .keep_alive = false, .extra_headers = &headers, .transfer_encoding = .chunked });
    }

    const encoded = try paths.encode(gpa, relative);
    defer if (encoded.ptr != relative.ptr) gpa.free(encoded);
    const info = types.typeFor(filename);
    const readme = if (is_dir) directory.findReadme(io, root, relative) else null;

    const renders_markdown = !is_dir and mode == .preview and info.preview == .markdown and stat.size <= types.text_limit;
    const renders_readme = is_dir and readme != null;
    const renders_csv = !is_dir and mode == .preview and info.preview == .csv and stat.size <= types.text_limit;
    const renders_diff = !is_dir and mode == .diff and info.text() and stat.size <= types.text_limit;
    const renders_source = !is_dir and info.text() and !renders_markdown and !renders_csv and !renders_diff and (mode == .source or info.preview == .code) and stat.size <= types.text_limit;
    var actual_size = stat.size;
    var text_too_large = stat.size > types.text_limit;
    const text_bytes: ?[]u8 = if (!is_dir and (renders_markdown or renders_csv or renders_source or renders_diff)) blk: {
        var reader = opened_file.?.reader(io, &.{});
        const bytes = reader.interface.allocRemaining(gpa, .limited(types.text_limit)) catch |err| switch (err) {
            error.StreamTooLong => {
                text_too_large = true;
                break :blk null;
            },
            else => return err,
        };
        actual_size = bytes.len;
        if (!std.unicode.utf8ValidateSlice(bytes)) {
            gpa.free(bytes);
            break :blk null;
        }
        break :blk bytes;
    } else null;
    defer if (text_bytes) |b| gpa.free(b);

    const editable_text = text_bytes != null and !renders_diff;
    const flags: page.PageFlags = .{
        .is_dir = is_dir,
        .renders_markdown = renders_markdown,
        .renders_readme = renders_readme,
        .renders_csv = renders_csv,
        .renders_source = renders_source,
        .renders_diff = renders_diff,
        .renders_image = !is_dir and mode == .preview and info.preview == .image,
        .fullscreen = !is_dir and mode == .preview and info.preview == .html,
        .editable_text = editable_text,
        .highlights_code = renders_markdown or renders_readme or (renders_source and info.language != null and stat.size <= 256 * 1024),
        .language = info.language,
    };

    // Align comment namespace: inline README.md on a directory page shares the exact same file key as standalone README.md.
    const comment_file = if (renders_readme) blk: {
        const rm = readme.?;
        break :blk if (relative.len == 0) rm.name else try std.fmt.allocPrint(gpa, "{s}/{s}", .{ relative, rm.name });
    } else relative;
    defer if (renders_readme and relative.len != 0) gpa.free(comment_file);

    const share_api = try std.fmt.allocPrint(gpa, "{s}{s}", .{ protocol.endpoint, url_prefix[0 .. url_prefix.len - 1] });
    defer gpa.free(share_api);
    const comment_api = try std.fmt.allocPrint(gpa, "{s}/comments", .{share_api});
    defer gpa.free(comment_api);

    var rev_buf: [16]u8 = undefined;
    const file_rev: ?[]const u8 = if (text_bytes) |b| blk: {
        rev_buf = edits.computeRev(b);
        break :blk &rev_buf;
    } else null;

    var doc: Writer.Allocating = .init(gpa);
    defer doc.deinit();
    const out = &doc.writer;

    try page.writeHead(out, filename, flags);
    try out.print("<body class=\"{s}\" data-kind=\"{t}\" data-comment-api=\"", .{ flags.bodyClass(), info.preview });
    try html.escape(out, comment_api);
    try out.writeAll("\" data-comment-file=\"");
    try html.escape(out, comment_file);
    try out.writeAll("\" data-edit-api=\"");
    try html.escape(out, share_api);
    try out.writeAll("\" data-edit-policy=\"");
    try html.escape(out, meta.edit_policy);
    if (file_rev) |rev| {
        try out.print("\" data-file-rev=\"{s}", .{rev});
    }
    try out.writeAll("\">");

    if (flags.fullscreen) {
        try page.writeHtmlChrome(out, gpa, io, root, url_prefix, name, relative, encoded, filename, info, mode, meta);
    } else {
        try page.writeTopbar(out, gpa, io, root, url_prefix, name, relative, encoded, filename, info, mode, meta, flags);
    }

    if (flags.is_dir) {
        try directory.renderPage(out, gpa, io, root, site, url_prefix, name, relative, encoded, meta, readme);
    } else if (info.preview == .none) {
        try page.writeNoticeCard(out, url_prefix, encoded, filename, stat.size, "Binary or unsupported format for inline preview.", "Download original file");
    } else if (flags.fullscreen) {
        try out.writeAll("<iframe sandbox=\"allow-scripts\" referrerpolicy=\"no-referrer\" title=\"");
        try html.escape(out, filename);
        try out.writeAll("\" src=\"");
        try html.fileUrl(out, site.content_base, url_prefix, encoded);
        try out.writeAll("\"></iframe>");
    } else if (flags.renders_image) {
        try page.writeImageBody(out, site, url_prefix, encoded, filename, stat.size);
    } else if (!info.text()) {
        try out.writeAll("<section class=\"paper-card notice-card\"><p>This file has no text source. Use Preview or Download.</p></section>");
    } else if (text_too_large) {
        try page.writeNoticeCard(out, url_prefix, encoded, "File too large for inline preview", actual_size, "Exceeds the 2 MiB inline preview limit.", "Download full file");
    } else if (text_bytes) |bytes| {
        if (flags.renders_diff) {
            try page.writeDiffBody(out, filename, info.language, actual_size, meta, bytes);
        } else if (flags.renders_markdown) {
            try page.writeMarkdownBody(out, site, url_prefix, name, encoded, actual_size, meta, bytes);
        } else if (flags.renders_csv) {
            try page.writeCsvBody(out, filename, info.mime, actual_size, meta, bytes);
        } else {
            try page.writeCodeBody(out, filename, info.language, actual_size, meta, bytes);
        }
    } else {
        try out.writeAll("<section class=\"paper-card notice-card\"><p>This file is not valid UTF-8. Download it to view the original bytes.</p></section>");
    }

    try out.writeAll("</main>");
    try page.writeFooterOverlays(out, flags);
    try req.respond(doc.written(), .{ .keep_alive = false, .extra_headers = &headers });
}

pub fn content(req: *Request, gpa: Allocator, io: Io, root: Io.Dir, site: Site, url_prefix: []const u8, relative: []const u8) !void {
    if (!try reading(req)) return;
    if (relative.len == 0) return error.FileNotFound;
    const file = try root.openFile(io, relative, .{ .follow_symlinks = false, .allow_directory = false });
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.FileNotFound;

    const csp = try std.fmt.allocPrint(
        gpa,
        "sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors {[main]s}; script-src {[raw]s}{[prefix]s} 'unsafe-inline'; style-src {[raw]s}{[prefix]s} 'unsafe-inline'; img-src {[raw]s}{[prefix]s} data:; font-src {[raw]s}{[prefix]s} data:; media-src {[raw]s}{[prefix]s}; connect-src {[raw]s}{[prefix]s}",
        .{ .main = site.main_origin, .raw = site.content_base, .prefix = url_prefix },
    );
    defer gpa.free(csp);
    const filename = std.fs.path.basenamePosix(relative);
    return sendOpenedFile(req, io, file, stat.size, &private(3, .{
        .{ .name = "content-type", .value = types.typeFor(filename).mime },
        .{ .name = "content-security-policy", .value = csp },
        .{ .name = "access-control-allow-origin", .value = "*" },
    }));
}

fn reading(req: *Request) !bool {
    return switch (req.head.method) {
        .GET, .HEAD => true,
        else => {
            try req.respond("Only GET and HEAD are allowed.\n", .{
                .status = .method_not_allowed,
                .keep_alive = false,
                .extra_headers = &private(3, .{ text_mime, no_execution, .{ .name = "allow", .value = "GET, HEAD" } }),
            });
            return false;
        },
    };
}

fn sendOpenedFile(req: *Request, io: Io, file: Io.File, size: u64, headers: []const Header) !void {
    var buffer: [32 * 1024]u8 = undefined;
    var response = try req.respondStreaming(&buffer, .{
        .content_length = size,
        .respond_options = .{ .keep_alive = false, .extra_headers = headers },
    });
    if (response.isEliding()) return response.flush();

    var reader = file.reader(io, &.{});
    var left = size;
    while (left != 0) {
        const chunk: usize = @intCast(@min(left, std.math.maxInt(usize)));
        if (try response.writer.sendFileAll(&reader, .limited(chunk)) != chunk) return error.EndOfStream;
        left -= chunk;
    }
    try response.end();
}

test {
    _ = types;
    _ = html;
    _ = directory;
    _ = page;
}

test "comptime sandbox inline script SHA-256 hashes are valid base64" {
    try std.testing.expectEqual(@as(usize, 44), preview_frame_hash.len);
    try std.testing.expectEqual(@as(usize, 44), mermaid_frame_hash.len);
    try std.testing.expect(!std.mem.eql(u8, &preview_frame_hash, &mermaid_frame_hash));
}
