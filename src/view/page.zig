const std = @import("std");
const types = @import("types.zig");
const html = @import("html.zig");
const directory = @import("directory.zig");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const icons = html.icons;

pub const PageFlags = struct {
    is_dir: bool,
    renders_markdown: bool,
    renders_readme: bool,
    renders_csv: bool,
    renders_source: bool,
    renders_diff: bool,
    renders_image: bool,
    fullscreen: bool,
    editable_text: bool,
    highlights_code: bool,
    language: ?[]const u8,

    pub fn bodyClass(self: PageFlags) []const u8 {
        if (self.is_dir) return "dir-view";
        if (self.fullscreen) return "file-view html-view";
        if (self.renders_diff) return "file-view diff-view";
        if (self.renders_markdown) return "file-view md-view";
        if (self.renders_csv) return "file-view csv-view";
        if (self.renders_source) return "file-view code-view";
        if (self.renders_image) return "file-view image-view";
        return "file-view notice-view";
    }
};

pub fn writeHead(out: *Writer, filename: []const u8, flags: PageFlags) !void {
    try out.writeAll("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>");
    if (flags.renders_diff) try out.writeAll("Diff · ");
    try html.escape(out, filename);
    try out.writeAll(" · zshare</title>");
    try out.writeAll("<link rel=\"icon\" type=\"image/svg+xml\" href=\"" ++ types.asset_prefix ++ "icon.svg\">");
    try out.writeAll("<script src=\"" ++ types.asset_prefix ++ "theme.js\"></script>");
    try out.writeAll("<link rel=\"stylesheet\" href=\"" ++ types.asset_prefix ++ "view.css\">");
    if (flags.renders_markdown or flags.renders_readme) {
        try out.writeAll("<link rel=\"stylesheet\" href=\"" ++ types.asset_prefix ++ "katex.css\">");
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "marked.js\"></script>");
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "purify.js\"></script>");
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "katex.js\"></script>");
    }
    if (flags.highlights_code) {
        try out.writeAll("<link id=\"hljs-light\" rel=\"stylesheet\" href=\"" ++ types.asset_prefix ++ "highlight.css\" media=\"(prefers-color-scheme: light)\">");
        try out.writeAll("<link id=\"hljs-dark\" rel=\"stylesheet\" href=\"" ++ types.asset_prefix ++ "highlight-dark.css\" media=\"(prefers-color-scheme: dark)\">");
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "highlight.js\"></script>");
        if (flags.renders_markdown or flags.renders_readme or std.mem.eql(u8, flags.language orelse "", "zig")) {
            try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "highlight-zig.js\"></script>");
        }
        if (flags.renders_markdown or flags.renders_readme or std.mem.eql(u8, flags.language orelse "", "dockerfile")) {
            try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "highlight-dockerfile.js\"></script>");
        }
    }
    try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "view.js\"></script>");
    if (flags.editable_text) {
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "editor.js\"></script>");
    }
    if (flags.renders_diff) {
        try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "diff.js\"></script>");
    }
    try out.writeAll("<script defer src=\"" ++ types.asset_prefix ++ "comments.js\"></script></head>");
}

pub fn writeHtmlChrome(
    out: *Writer,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    url_prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    encoded: []const u8,
    filename: []const u8,
    info: types.FileType,
    mode: types.Mode,
    meta: types.ShareMeta,
) !void {
    try out.writeAll("<div class=\"html-dock\">");
    try out.writeAll("<button type=\"button\" class=\"html-pill\" popovertarget=\"file-sidebar\" aria-label=\"Files and actions\" title=\"Files and actions ([)\">");
    try out.writeAll(icons.sidebar);
    try out.writeAll("<span class=\"html-pill-name\">");
    try html.escape(out, filename);
    try out.writeAll("</span></button>");
    try writeSidebarPopover(out, gpa, io, root, url_prefix, name, relative, encoded, filename, info, mode, meta);
    try out.writeAll("</div><div class=\"html-comments-dock\">");
    try out.writeAll("<button type=\"button\" id=\"comments-toggle\" class=\"html-pill html-pill-comments\" aria-pressed=\"false\" title=\"Comments (m)\">" ++ icons.comment ++ "<span>Comments</span><span id=\"comments-badge\" class=\"badge-count\" hidden>0</span></button>");
    try out.writeAll("</div><main class=\"html-stage\">");
}

pub fn writeTopbar(
    out: *Writer,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    url_prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    encoded: []const u8,
    filename: []const u8,
    info: types.FileType,
    mode: types.Mode,
    meta: types.ShareMeta,
    flags: PageFlags,
) !void {
    try out.writeAll("<header class=\"topbar\"><div class=\"topbar-left\">");
    if (!flags.is_dir) {
        try out.writeAll("<button type=\"button\" class=\"icon-btn\" popovertarget=\"file-sidebar\" aria-label=\"Files and navigation\" title=\"Files ([)\">" ++ icons.sidebar ++ "</button>");
    }
    try out.writeAll("<a class=\"brand\" href=\"/\" title=\"New share\">" ++ icons.brand ++ "<span>zshare</span></a>");
    try out.writeAll("<span class=\"topbar-sep\" aria-hidden=\"true\">/</span>");
    try html.breadcrumbs(out, url_prefix, name, relative, encoded, true);
    try out.writeAll("</div><div class=\"topbar-right\">");

    if (!flags.is_dir and info.hasSourceView()) {
        try out.writeAll("<div class=\"segmented\" role=\"group\" aria-label=\"View mode\">");
        try html.actionLink(out, url_prefix, encoded, "", "Preview", mode == .preview, "seg-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=source", "Source", mode == .source, "seg-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=diff", "Diff", mode == .diff, "seg-btn");
        try out.writeAll("</div>");
    } else if (!flags.is_dir and info.text()) {
        try out.writeAll("<div class=\"segmented\" role=\"group\" aria-label=\"View mode\">");
        try html.actionLink(out, url_prefix, encoded, "", "Code", mode == .preview, "seg-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=diff", "Diff", mode == .diff, "seg-btn");
        try out.writeAll("</div>");
    }
    if (flags.renders_markdown) {
        try out.writeAll("<button type=\"button\" id=\"wide-toggle\" class=\"tool-btn hide-sm\" title=\"Toggle reading width (w)\" aria-pressed=\"false\">" ++ icons.wide ++ "<span>Wide</span></button>");
        try out.writeAll("<button type=\"button\" id=\"size-toggle\" class=\"tool-btn hide-sm\" title=\"Cycle reading font size\">Aa</button>");
        try out.writeAll("<button type=\"button\" id=\"zen-toggle\" class=\"tool-btn hide-sm\" title=\"Presentation mode (f)\" aria-pressed=\"false\">" ++ icons.present ++ "<span>Present</span></button>");
    } else if (flags.renders_source or flags.renders_csv or flags.renders_diff) {
        try out.writeAll("<button type=\"button\" id=\"wide-toggle\" class=\"tool-btn hide-sm\" title=\"Toggle wide canvas\">" ++ icons.wide ++ "</button>");
    }
    if (flags.editable_text) {
        try out.writeAll("<button type=\"button\" id=\"edit-toggle\" class=\"tool-btn\" title=\"Edit file (e)\">" ++ icons.edit ++ "<span class=\"hide-sm\">Edit</span></button>");
        try out.writeAll("<button type=\"button\" id=\"history-toggle\" class=\"tool-btn hide-sm\" title=\"Revision history\">" ++ icons.history ++ "<span>History</span></button>");
    }
    try out.writeAll("<button type=\"button\" id=\"comments-toggle\" class=\"tool-btn\" aria-pressed=\"false\" title=\"Comments (m)\">" ++ icons.comment ++ "<span class=\"hide-sm\">Comments</span><span id=\"comments-badge\" class=\"badge-count\" hidden>0</span></button>");
    if (!flags.is_dir) {
        try html.actionLink(out, url_prefix, encoded, "?download=1", icons.download ++ "<span class=\"hide-sm\">Download</span>", false, "tool-btn");
    }
    try out.writeAll("<button type=\"button\" id=\"copy\" class=\"tool-btn primary-soft\" title=\"Copy share link (c)\">" ++ icons.link ++ "<span class=\"hide-sm\">Copy link</span></button>");
    try out.writeAll("<button type=\"button\" id=\"theme-toggle\" class=\"icon-btn\" aria-label=\"Toggle theme\" title=\"Switch theme (t)\">" ++ icons.theme ++ "</button>");
    try out.writeAll("<button type=\"button\" id=\"shortcuts-btn\" class=\"icon-btn hide-sm\" aria-label=\"Keyboard shortcuts\" title=\"Shortcuts (?)\">?</button>");
    try out.writeAll("</div></header>");
    if (!flags.is_dir) {
        try writeSidebarPopover(out, gpa, io, root, url_prefix, name, relative, encoded, filename, info, mode, meta);
    }
    if (flags.editable_text) {
        try out.writeAll(
            \\<div id="edit-bar" class="edit-bar" hidden role="region" aria-label="Document editing controls">
            \\<div class="edit-bar-left">
            \\<span id="edit-bar-title" class="edit-bar-title">Editing</span>
            \\<span id="edit-dirty-dot" class="dirty-dot" hidden title="Unsaved changes">Unsaved</span>
            \\<span id="edit-policy-pill" class="lang-pill" hidden>Owner-only</span>
            \\<div id="edit-mode-slot" class="segmented" role="tablist" aria-label="Editor view mode"></div>
            \\<span id="edit-metrics" class="meta-item hide-sm"></span>
            \\</div>
            \\<div class="edit-bar-right">
            \\<input type="text" id="edit-summary" class="name-input edit-summary-input" maxlength="160" placeholder="Change summary (optional)…">
            \\<button type="button" id="edit-cancel" class="tool-btn">Cancel</button>
            \\<button type="button" id="edit-save" class="btn-primary">Save</button>
            \\</div></div>
        );
    }
    if (flags.editable_text or flags.renders_diff) {
        try out.writeAll(
            \\<div id="unlock-bar" class="unlock-bar" hidden role="region" aria-label="Unlock owner edits">
            \\<div class="unlock-bar-inner">
            \\<span class="unlock-bar-msg"><strong>Owner-only share</strong> · Enter edit token to unlock editing in this browser</span>
            \\<form id="unlock-form" class="unlock-inline-form">
            \\<input type="password" id="unlock-token-input" class="name-input" placeholder="Paste edit token…" autocomplete="off" required>
            \\<button type="submit" class="btn-primary">Unlock</button>
            \\<button type="button" id="unlock-close" class="icon-btn" aria-label="Dismiss">&times;</button>
            \\</form></div></div>
        );
    }
    try out.writeAll("<main class=\"stage\">");
    if (flags.editable_text) {
        try out.writeAll("<div id=\"edit-context-banner\" class=\"edit-context-banner\" hidden></div>");
    }
}

pub fn writeNoticeCard(
    out: *Writer,
    url_prefix: []const u8,
    encoded: []const u8,
    title: []const u8,
    size: u64,
    detail: []const u8,
    action_label: []const u8,
) !void {
    try out.writeAll("<section class=\"paper-card notice-card\"><div class=\"notice-icon\">" ++ icons.file ++ "</div><h1>");
    try html.escape(out, title);
    try out.print("</h1><p class=\"notice-sub\">{f} · {s}</p>", .{ types.HumanSize{ .bytes = size }, detail });
    try out.writeAll("<a class=\"btn-primary\" href=\"");
    try html.fileUrl(out, "", url_prefix, encoded);
    try out.print("?download=1\">{s}<span>{s}</span></a></section>", .{ icons.download, action_label });
}

pub fn writeImageBody(
    out: *Writer,
    site: types.Site,
    url_prefix: []const u8,
    encoded: []const u8,
    filename: []const u8,
    size: u64,
) !void {
    try out.writeAll("<section class=\"image-workbench\"><div class=\"image-toolbar\"><span class=\"image-title\">");
    try html.escape(out, filename);
    try out.print("</span><span class=\"meta-dot\" aria-hidden=\"true\">·</span><span id=\"img-dims\" class=\"muted\">Loading…</span><span class=\"meta-dot\" aria-hidden=\"true\">·</span><span class=\"muted\">{f}</span>", .{types.HumanSize{ .bytes = size }});
    try out.writeAll(
        \\<div class="image-controls">
        \\<button type="button" id="img-bg-btn" class="tool-btn" title="Switch canvas backdrop">Backdrop</button>
        \\<button type="button" id="img-zoom-btn" class="tool-btn" title="Toggle fit / 100% zoom">100%</button>
        \\</div></div><div id="image-stage" class="image-stage" data-bg="checker" data-zoom="fit"><img class="image-preview" alt="
    );
    try html.escape(out, filename);
    try out.writeAll("\" src=\"");
    try html.fileUrl(out, site.content_base, url_prefix, encoded);
    try out.writeAll("\"></div></section>");
}

pub fn writeMarkdownBody(
    out: *Writer,
    site: types.Site,
    url_prefix: []const u8,
    name: []const u8,
    encoded: []const u8,
    size: u64,
    meta: types.ShareMeta,
    bytes: []const u8,
) !void {
    try out.writeAll("<div class=\"md-layout\"><div class=\"paper-sheet\"><div class=\"doc-meta\"><span class=\"meta-chip\">");
    try html.escape(out, name);
    try out.writeAll("</span><span class=\"meta-item\">");
    try html.escape(out, meta.date);
    try out.print("</span><span class=\"meta-item\">{f}</span><span class=\"meta-item\" id=\"reading-time\" hidden></span>", .{types.HumanSize{ .bytes = size }});
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll("</div><div id=\"toc-mobile-slot\"></div><article id=\"markdown\" data-raw-url=\"");
    try html.fileUrl(out, site.content_base, url_prefix, encoded);
    try out.writeAll("\" data-share-prefix=\"");
    try html.escape(out, url_prefix);
    try out.writeAll("\"><noscript>Enable JavaScript for the sanitized Markdown preview, or choose Source.</noscript></article><textarea hidden id=\"markdown-input\">");
    try html.escape(out, bytes);
    try out.writeAll(
        \\</textarea></div>
        \\<aside class="right-rail" id="right-rail" aria-label="Outline and comments">
        \\<div class="rail-tabs" id="rail-tabs" role="tablist">
        \\<button type="button" id="tab-outline" class="rail-tab is-active" role="tab" aria-selected="true">Outline</button>
        \\<button type="button" id="tab-comments" class="rail-tab" role="tab" aria-selected="false">Comments <span id="rail-comments-badge" class="badge-count" hidden>0</span></button>
        \\</div>
        \\<div id="outline-pane" class="rail-pane"><p class="toc-title">On this page</p><nav id="toc-list"></nav><p id="toc-empty" class="rail-empty" hidden>No headings in this document.</p></div>
        \\<div id="comments-pane" class="rail-pane" hidden></div>
        \\</aside></div>
    );
}

pub fn writeCsvBody(
    out: *Writer,
    filename: []const u8,
    mime: []const u8,
    size: u64,
    meta: types.ShareMeta,
    bytes: []const u8,
) !void {
    const is_tsv = std.mem.eql(u8, mime, "text/tab-separated-values");
    const badge = if (is_tsv) "TSV" else "CSV";
    const delim = if (is_tsv) "tab" else "comma";

    try out.writeAll("<section class=\"csv-shell\"><div class=\"csv-bar\"><div class=\"csv-bar-meta\"><span class=\"code-filename\">");
    try html.escape(out, filename);
    try out.print("</span><span class=\"lang-pill\">{s}</span><span class=\"meta-item\" id=\"csv-stats\"></span><span class=\"meta-item\">{f}</span>", .{ badge, types.HumanSize{ .bytes = size } });
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll(
        \\</div><div class="csv-bar-actions">
        \\<label class="csv-search"><span class="visually-hidden">Filter rows</span>
    ++ icons.search ++
        \\<input type="search" id="csv-filter" placeholder="Filter rows… (/)" autocomplete="off"></label>
        \\<button type="button" id="csv-wrap" class="tool-btn" aria-pressed="false" title="Toggle cell wrap">Wrap</button>
        \\<button type="button" id="csv-copy" class="tool-btn primary-soft" title="Copy visible rows as TSV">
    ++ icons.copy ++
        \\<span>Copy</span></button></div></div>
    );
    try out.print("<div id=\"csv-stage\" class=\"csv-stage\" data-delim=\"{s}\"><noscript><p class=\"notice-inline\">Enable JavaScript for interactive table preview, or choose Source.</p></noscript></div>", .{delim});
    try out.writeAll("<div id=\"csv-foot\" class=\"csv-foot\" hidden></div><textarea hidden id=\"csv-input\">");
    try html.escape(out, bytes);
    try out.writeAll("</textarea></section>");
}

pub fn writeCodeBody(
    out: *Writer,
    filename: []const u8,
    language: ?[]const u8,
    size: u64,
    meta: types.ShareMeta,
    bytes: []const u8,
) !void {
    try out.writeAll("<div class=\"code-layout\"><section class=\"code-shell\"><div class=\"code-bar\"><div class=\"code-bar-meta\"><span class=\"code-filename\">");
    try html.escape(out, filename);
    try out.writeAll("</span>");
    if (language) |lang| try out.print("<span class=\"lang-pill\">{s}</span>", .{lang});
    try out.print("<span class=\"meta-item\" id=\"line-count\"></span><span class=\"meta-item\">{f}</span>", .{types.HumanSize{ .bytes = size }});
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll("</div><div class=\"code-bar-actions\">");
    try out.writeAll("<button type=\"button\" id=\"wrap-source\" class=\"tool-btn\" aria-pressed=\"false\" title=\"Toggle line wrap (w)\">Wrap</button>");
    try out.writeAll("<button type=\"button\" id=\"copy-source\" class=\"tool-btn primary-soft\" title=\"Copy source code\">" ++ icons.copy ++ "<span>Copy code</span></button>");
    try out.writeAll("</div></div><pre class=\"source\"><code");
    if (language) |lang| try out.print(" class=\"language-{s}\"", .{lang});
    try out.writeAll(">");
    try html.escape(out, bytes);
    try out.writeAll(
        \\</code></pre>
        \\<div id="code-float-bar" class="code-float-bar" hidden>
        \\<button type="button" id="line-comment-btn" class="btn-add">+ Comment</button>
        \\<button type="button" id="line-link-pill" class="btn-link"></button>
        \\</div></section>
        \\<aside class="right-rail code-rail is-empty-rail" id="right-rail" aria-label="Comments"><div id="comments-pane" class="rail-pane"></div></aside></div>
    );
}

pub fn writeDiffBody(
    out: *Writer,
    filename: []const u8,
    language: ?[]const u8,
    size: u64,
    meta: types.ShareMeta,
    bytes: []const u8,
) !void {
    try out.writeAll("<section class=\"diff-shell\"><div class=\"diff-bar\"><div class=\"diff-bar-left\"><span class=\"code-filename\">");
    try html.escape(out, filename);
    try out.writeAll("</span>");
    if (language) |lang| try out.print("<span class=\"lang-pill\">{s}</span>", .{lang});
    try out.print("<span class=\"meta-item hide-sm\">{f}</span>", .{types.HumanSize{ .bytes = size }});
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll(
        \\</div><div class="diff-bar-right">
        \\<div class="diff-stats" id="diff-stats" aria-live="polite"></div>
        \\<div class="segmented" role="group" aria-label="Diff layout">
        \\<button type="button" id="diff-layout-split" class="seg-btn" aria-pressed="true">Split</button>
        \\<button type="button" id="diff-layout-unified" class="seg-btn" aria-pressed="false">Unified</button>
        \\</div>
        \\<button type="button" id="diff-context-btn" class="tool-btn" aria-pressed="false" title="Show full file or changed hunks only">Full file</button>
        \\<button type="button" id="diff-wrap-btn" class="tool-btn" aria-pressed="false" title="Toggle line wrap (w)">Wrap</button>
        \\<button type="button" id="diff-restore-btn" class="tool-btn primary-soft" hidden title="Restore left revision">Restore</button>
        \\</div></div>
        \\<div class="diff-compare-bar">
        \\<label class="diff-select-field"><span>From</span><span class="select-wrap"><select id="diff-from" class="diff-select" aria-label="Base revision"></select><svg class="select-chevron" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="m4 6 4 4 4-4"/></svg></span></label>
        \\<button type="button" id="diff-swap" class="icon-btn diff-swap-btn" title="Swap revisions" aria-label="Swap revisions">&#8644;</button>
        \\<label class="diff-select-field"><span>To</span><span class="select-wrap"><select id="diff-to" class="diff-select" aria-label="Target revision"></select><svg class="select-chevron" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="m4 6 4 4 4-4"/></svg></span></label>
        \\<span id="diff-policy-note" class="meta-item diff-policy-note"></span>
        \\</div>
        \\<div id="diff-meta-strip" class="diff-meta-strip" hidden></div>
        \\<div id="diff-paste-box" class="diff-paste-box" hidden>
        \\<div class="diff-paste-head"><span>Paste text to compare against this document</span><button type="button" id="diff-paste-clear" class="mini-btn">Clear</button></div>
        \\<textarea id="diff-paste-input" class="diff-paste-input" spellcheck="false" placeholder="Paste modified or original content here to see a live side-by-side diff…"></textarea>
        \\</div>
        \\<div id="diff-stage" class="diff-stage"><p class="rail-empty">Loading revisions…</p></div>
        \\<textarea hidden id="diff-current-input">
    );
    try html.escape(out, bytes);
    try out.writeAll("</textarea></section>");
}

pub fn writeFooterOverlays(out: *Writer, flags: PageFlags) !void {
    try out.writeAll("<aside id=\"comments-drawer\" class=\"comments-drawer\" hidden aria-label=\"Comments\">");
    try out.writeAll("<div class=\"comments-drawer-head\"><div class=\"comments-drawer-title\">" ++ icons.comment ++ "<span>Comments</span></div><div class=\"comments-drawer-controls\">");
    if (flags.fullscreen) {
        try out.writeAll("<button type=\"button\" id=\"comments-peek-btn\" class=\"tool-btn\" aria-pressed=\"true\" title=\"Toggle translucent hover mode\">Translucent</button>");
    }
    try out.writeAll("<button type=\"button\" id=\"comments-drawer-close\" class=\"icon-btn\" aria-label=\"Close comments\" title=\"Close (Esc)\">&times;</button></div></div>");
    try out.writeAll("<div id=\"comments-drawer-body\" class=\"comments-drawer-body\"></div></aside>");

    if (flags.renders_markdown or flags.renders_readme or flags.renders_source) {
        try out.writeAll(
            \\<button type="button" id="margin-add-btn" class="margin-add-btn" hidden title="Add comment on selection (m)">
        ++ icons.comment ++
            \\<span id="margin-add-label">Add comment</span></button>
        );
    }
    if (flags.renders_markdown or flags.renders_readme) {
        try out.writeAll(
            \\<div id="selection-bubble" class="sel-bubble" hidden role="toolbar" aria-label="Selection actions">
            \\<button type="button" id="sel-comment-btn" class="btn-comment">
        ++ icons.comment ++
            \\<span>Comment</span></button>
            \\<button type="button" id="sel-quote-btn" class="btn-quote">Copy quote</button></div>
            \\<dialog id="image-lightbox" class="lightbox" aria-label="Image preview">
            \\<div class="lightbox-frame"><button type="button" id="lightbox-close" class="icon-btn lightbox-close" aria-label="Close">&times;</button>
            \\<img id="lightbox-img" alt=""><p id="lightbox-caption"></p></div></dialog>
        );
    }
    if (flags.renders_markdown) {
        try out.writeAll(
            \\<div id="zen-dock" class="zen-dock" hidden aria-label="Presentation controls">
            \\<button type="button" id="zen-size-dec" class="tool-btn" title="Smaller text">A-</button>
            \\<button type="button" id="zen-size-inc" class="tool-btn" title="Larger text">A+</button>
            \\<button type="button" id="zen-wide" class="tool-btn" title="Toggle width (w)">Wide</button>
            \\<button type="button" id="zen-exit" class="tool-btn primary-soft" title="Exit presentation (Esc)">Exit</button>
            \\</div>
        );
    }
    if (flags.editable_text) {
        try out.writeAll(
            \\<aside id="history-drawer" class="comments-drawer history-drawer" hidden aria-label="Revision history">
            \\<div class="comments-drawer-head"><div class="comments-drawer-title">
        ++ icons.history ++
            \\<span>Revision history</span></div>
            \\<div class="comments-drawer-controls">
            \\<button type="button" id="history-close" class="icon-btn" aria-label="Close history" title="Close (Esc)">&times;</button>
            \\</div></div>
            \\<div id="history-body" class="comments-drawer-body history-body"></div>
            \\</aside>
        );
    }
    try out.writeAll(
        \\<dialog id="shortcuts-dialog" class="modal" aria-label="Keyboard shortcuts">
        \\<div class="modal-head"><h2>Keyboard shortcuts</h2><button type="button" id="shortcuts-close" class="icon-btn" aria-label="Close">&times;</button></div>
        \\<dl class="shortcuts-list">
        \\<div><dt><kbd>[</kbd> / <kbd>b</kbd></dt><dd>Toggle files sidebar</dd></div>
        \\<div><dt><kbd>e</kbd></dt><dd>Edit document (text files)</dd></div>
        \\<div><dt><kbd>m</kbd></dt><dd>Toggle comments panel</dd></div>
        \\<div><dt><kbd>t</kbd></dt><dd>Switch light / dark theme</dd></div>
        \\<div><dt><kbd>w</kbd></dt><dd>Toggle wide reading or line wrap</dd></div>
        \\<div><dt><kbd>f</kbd></dt><dd>Toggle presentation mode (Markdown)</dd></div>
        \\<div><dt><kbd>c</kbd></dt><dd>Copy current share link</dd></div>
        \\<div><dt><kbd>/</kbd></dt><dd>Filter files or CSV rows</dd></div>
        \\<div><dt><kbd>Shift</kbd> + Click</dt><dd>Select line range in code view</dd></div>
        \\<div><dt><kbd>Esc</kbd></dt><dd>Close panel, dialog, or exit presentation</dd></div>
        \\</dl></dialog>
        \\<div id="toast" class="toast" role="status" aria-live="polite"></div>
        \\</body></html>
    );
}

fn writeSidebarPopover(
    out: *Writer,
    gpa: Allocator,
    io: Io,
    root: Io.Dir,
    url_prefix: []const u8,
    name: []const u8,
    relative: []const u8,
    encoded: []const u8,
    filename: []const u8,
    info: types.FileType,
    mode: types.Mode,
    meta: types.ShareMeta,
) !void {
    try out.writeAll(
        \\<aside id="file-sidebar" popover aria-label="Files and actions">
        \\<div class="drawer-heading"><a class="brand" href="/">
    ++ icons.brand ++
        \\<span>zshare</span></a>
        \\<button type="button" class="icon-btn" popovertarget="file-sidebar" popovertargetaction="hide" aria-label="Close sidebar" title="Close (Esc)">&times;</button></div>
    );
    try html.breadcrumbs(out, url_prefix, name, relative, encoded, false);
    try out.writeAll("<div class=\"drawer-meta\"><span class=\"meta-item\">");
    try html.escape(out, meta.date);
    try out.writeAll("</span>");
    if (meta.expires_at) |exp| {
        try out.print("<span class=\"meta-expiry\" data-expires-at=\"{d}\"></span>", .{exp});
    }
    try out.writeAll("</div><nav class=\"drawer-actions\" aria-label=\"File actions\">");
    if (info.hasSourceView()) {
        try html.actionLink(out, url_prefix, encoded, "", "Preview", mode == .preview, "drawer-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=source", "Source", mode == .source, "drawer-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=diff", "Diff", mode == .diff, "drawer-btn");
    } else if (info.text()) {
        try html.actionLink(out, url_prefix, encoded, "", "Code", mode == .preview, "drawer-btn");
        try html.actionLink(out, url_prefix, encoded, "?view=diff", "Diff", mode == .diff, "drawer-btn");
    }
    try html.actionLink(out, url_prefix, encoded, "?download=1", "Download", false, "drawer-btn");
    try out.writeAll("<button type=\"button\" class=\"drawer-btn\" data-copy-link>Copy link</button>");
    try out.writeAll("<button type=\"button\" class=\"drawer-btn\" data-toggle-theme>Theme</button>");
    try out.writeAll("<a class=\"drawer-btn\" href=\"/\">New share</a></nav>");
    try out.writeAll("<div class=\"drawer-section-title\">Files in folder</div><nav class=\"drawer-files\" aria-label=\"Files in this directory\">");
    try directory.renderList(out, gpa, io, root, url_prefix, std.fs.path.dirnamePosix(relative) orelse "", std.fs.path.dirnamePosix(encoded) orelse "", filename, true);
    try out.writeAll("</nav></aside>");
}
