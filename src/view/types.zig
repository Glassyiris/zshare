const std = @import("std");
const Writer = std.Io.Writer;

pub const asset_prefix = "/_zshare/";
pub const text_limit: u64 = 2 * 1024 * 1024;

pub const Site = struct {
    main_origin: []const u8,
    content_base: []const u8,
};

pub const Mode = enum { preview, source, diff, download };

pub const ShareMeta = struct {
    date: []const u8,
    expires_at: ?i64 = null,
    edit_policy: []const u8 = "open",
};

pub const PreviewKind = enum { none, code, markdown, html, image, csv };

pub const FileType = struct {
    mime: []const u8 = "application/octet-stream",
    preview: PreviewKind = .none,
    language: ?[]const u8 = null,

    pub fn text(self: FileType) bool {
        return self.preview == .code or self.preview == .markdown or self.preview == .html or self.preview == .csv;
    }

    pub fn hasSourceView(self: FileType) bool {
        return self.preview == .markdown or self.preview == .html or self.preview == .csv;
    }
};

pub const HumanSize = struct {
    bytes: u64,

    pub fn format(self: HumanSize, w: *Writer) Writer.Error!void {
        const units = [_][]const u8{ "B", "KiB", "MiB", "GiB" };
        if (self.bytes < 1024) return w.print("{d} B", .{self.bytes});

        var value: f64 = @floatFromInt(self.bytes);
        var idx: usize = 0;
        while (value >= 1024.0 and idx + 1 < units.len) : (idx += 1) {
            value /= 1024.0;
        }
        if (value >= 100.0) return w.print("{d:.0} {s}", .{ value, units[idx] });
        return w.print("{d:.1} {s}", .{ value, units[idx] });
    }
};

const file_types = [_]struct { []const u8, FileType }{
    .{ ".md .markdown .mdown .mkd", .{ .mime = "text/markdown", .preview = .markdown, .language = "markdown" } },
    .{ ".html .htm", .{ .mime = "text/html", .preview = .html, .language = "xml" } },
    .{ ".csv", .{ .mime = "text/csv", .preview = .csv } },
    .{ ".tsv", .{ .mime = "text/tab-separated-values", .preview = .csv } },
    .{ ".txt .text .log", .{ .mime = "text/plain", .preview = .code } },
    .{ ".css", .{ .mime = "text/css", .preview = .code, .language = "css" } },
    .{ ".js .mjs .cjs", .{ .mime = "text/javascript", .preview = .code, .language = "javascript" } },
    .{ ".json .map", .{ .mime = "application/json", .preview = .code, .language = "json" } },
    .{ ".xml .xhtml", .{ .mime = "application/xml", .preview = .code, .language = "xml" } },
    .{ ".yaml .yml", .{ .mime = "application/yaml", .preview = .code, .language = "yaml" } },
    .{ ".toml .ini", .{ .mime = "text/plain", .preview = .code, .language = "ini" } },
    .{ ".zig .zon", .{ .mime = "text/plain", .preview = .code, .language = "zig" } },
    .{ ".ts .tsx", .{ .mime = "text/plain", .preview = .code, .language = "typescript" } },
    .{ ".jsx", .{ .mime = "text/plain", .preview = .code, .language = "javascript" } },
    .{ ".py", .{ .mime = "text/plain", .preview = .code, .language = "python" } },
    .{ ".sh .bash .zsh", .{ .mime = "text/plain", .preview = .code, .language = "bash" } },
    .{ ".c .h", .{ .mime = "text/plain", .preview = .code, .language = "c" } },
    .{ ".cpp .hpp .cc .cxx .hh", .{ .mime = "text/plain", .preview = .code, .language = "cpp" } },
    .{ ".go", .{ .mime = "text/plain", .preview = .code, .language = "go" } },
    .{ ".rs", .{ .mime = "text/plain", .preview = .code, .language = "rust" } },
    .{ ".rb", .{ .mime = "text/plain", .preview = .code, .language = "ruby" } },
    .{ ".java", .{ .mime = "text/plain", .preview = .code, .language = "java" } },
    .{ ".kt .kts", .{ .mime = "text/plain", .preview = .code, .language = "kotlin" } },
    .{ ".cs", .{ .mime = "text/plain", .preview = .code, .language = "csharp" } },
    .{ ".lua", .{ .mime = "text/plain", .preview = .code, .language = "lua" } },
    .{ ".php", .{ .mime = "text/plain", .preview = .code, .language = "php" } },
    .{ ".diff .patch", .{ .mime = "text/plain", .preview = .code, .language = "diff" } },
    .{ ".sql", .{ .mime = "text/plain", .preview = .code, .language = "sql" } },
    .{ ".png", .{ .mime = "image/png", .preview = .image } },
    .{ ".jpg .jpeg .jfif", .{ .mime = "image/jpeg", .preview = .image } },
    .{ ".gif", .{ .mime = "image/gif", .preview = .image } },
    .{ ".svg", .{ .mime = "image/svg+xml", .preview = .image } },
    .{ ".webp", .{ .mime = "image/webp", .preview = .image } },
    .{ ".avif", .{ .mime = "image/avif", .preview = .image } },
    .{ ".ico", .{ .mime = "image/vnd.microsoft.icon", .preview = .image } },
    .{ ".bmp", .{ .mime = "image/bmp", .preview = .image } },
    .{ ".woff", .{ .mime = "font/woff" } },
    .{ ".woff2", .{ .mime = "font/woff2" } },
    .{ ".ttf", .{ .mime = "font/ttf" } },
    .{ ".otf", .{ .mime = "font/otf" } },
    .{ ".mp4", .{ .mime = "video/mp4" } },
    .{ ".webm", .{ .mime = "video/webm" } },
    .{ ".ogv", .{ .mime = "video/ogg" } },
    .{ ".ogg .oga .opus", .{ .mime = "audio/ogg" } },
    .{ ".mp3", .{ .mime = "audio/mpeg" } },
    .{ ".wav", .{ .mime = "audio/wav" } },
    .{ ".flac", .{ .mime = "audio/flac" } },
    .{ ".vtt", .{ .mime = "text/vtt" } },
    .{ ".wasm", .{ .mime = "application/wasm" } },
};

pub fn typeFor(filename: []const u8) FileType {
    for ([_][]const u8{ "Dockerfile", "Containerfile" }) |name| {
        if (std.ascii.eqlIgnoreCase(filename, name)) return .{ .mime = "text/plain", .preview = .code, .language = "dockerfile" };
    }
    if (std.ascii.eqlIgnoreCase(filename, "Makefile")) return .{ .mime = "text/plain", .preview = .code, .language = "makefile" };
    const ext = std.fs.path.extension(filename);
    if (ext.len == 0) return .{};
    for (file_types) |entry| {
        var names = std.mem.splitScalar(u8, entry[0], ' ');
        while (names.next()) |name| {
            if (std.ascii.eqlIgnoreCase(ext, name)) return entry[1];
        }
    }
    return .{};
}

test "HumanSize formats byte ranges cleanly" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("0 B", try std.fmt.bufPrint(&buf, "{f}", .{HumanSize{ .bytes = 0 }}));
    try std.testing.expectEqualStrings("512 B", try std.fmt.bufPrint(&buf, "{f}", .{HumanSize{ .bytes = 512 }}));
    try std.testing.expectEqualStrings("1.5 KiB", try std.fmt.bufPrint(&buf, "{f}", .{HumanSize{ .bytes = 1536 }}));
    try std.testing.expectEqualStrings("256 KiB", try std.fmt.bufPrint(&buf, "{f}", .{HumanSize{ .bytes = 256 * 1024 }}));
    try std.testing.expectEqualStrings("2.0 MiB", try std.fmt.bufPrint(&buf, "{f}", .{HumanSize{ .bytes = 2 * 1024 * 1024 }}));
}

test "typeFor classifies CSV, TSV, Markdown, and Zig files" {
    try std.testing.expectEqual(PreviewKind.csv, typeFor("metrics.csv").preview);
    try std.testing.expectEqual(PreviewKind.csv, typeFor("data.TSV").preview);
    try std.testing.expectEqual(PreviewKind.markdown, typeFor("README.md").preview);
    try std.testing.expectEqualStrings("zig", typeFor("build.zig").language.?);
    try std.testing.expectEqualStrings("dockerfile", typeFor("Dockerfile").language.?);
}
