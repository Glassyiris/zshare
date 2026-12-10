const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Frontend assets live cleanly under web/ and are embedded at compile time.
    const web_assets = .{
        .{ "paste_html", "web/pages/paste.html" },
        .{ "preview_frame_html", "web/pages/preview-frame.html" },
        .{ "mermaid_frame_html", "web/pages/mermaid-frame.html" },
        .{ "view_css", "web/styles/view.css" },
        .{ "theme_js", "web/scripts/theme.js" },
        .{ "view_js", "web/scripts/view.js" },
        .{ "editor_js", "web/scripts/editor.js" },
        .{ "diff_js", "web/scripts/diff.js" },
        .{ "comments_js", "web/scripts/comments.js" },
        .{ "paste_js", "web/scripts/paste.js" },
        .{ "icon_svg", "web/icon.svg" },
    };
    inline for (web_assets) |item| {
        mod.addAnonymousImport(item[0], .{ .root_source_file = b.path(item[1]) });
    }

    const highlight = b.dependency("highlight", .{});
    const highlight_zig = b.dependency("highlight_zig", .{});
    const marked = b.dependency("marked", .{});
    const purify = b.dependency("purify", .{});
    const katex = b.dependency("katex", .{});
    const mermaid = b.dependency("mermaid", .{});
    mod.addAnonymousImport("highlight_js", .{ .root_source_file = highlight.path("highlight.min.js") });
    mod.addAnonymousImport("highlight_css", .{ .root_source_file = highlight.path("styles/github.min.css") });
    mod.addAnonymousImport("highlight_dark_css", .{ .root_source_file = highlight.path("styles/github-dark.min.css") });
    mod.addAnonymousImport("highlight_dockerfile_js", .{ .root_source_file = highlight.path("languages/dockerfile.min.js") });
    mod.addAnonymousImport("highlight_zig_js", .{ .root_source_file = highlight_zig.path("dist/zig.min.js") });
    mod.addAnonymousImport("marked_js", .{ .root_source_file = marked.path("marked.min.js") });
    mod.addAnonymousImport("purify_js", .{ .root_source_file = purify.path("dist/purify.min.js") });
    mod.addAnonymousImport("katex_js", .{ .root_source_file = katex.path("dist/katex.min.js") });
    mod.addAnonymousImport("katex_css", .{ .root_source_file = katex.path("dist/katex.min.css") });
    mod.addAnonymousImport("mermaid_js", .{ .root_source_file = mermaid.path("dist/mermaid.min.js") });
    const katex_fonts = .{
        "KaTeX_AMS-Regular.woff2",
        "KaTeX_Caligraphic-Bold.woff2",
        "KaTeX_Caligraphic-Regular.woff2",
        "KaTeX_Fraktur-Bold.woff2",
        "KaTeX_Fraktur-Regular.woff2",
        "KaTeX_Main-Bold.woff2",
        "KaTeX_Main-BoldItalic.woff2",
        "KaTeX_Main-Italic.woff2",
        "KaTeX_Main-Regular.woff2",
        "KaTeX_Math-BoldItalic.woff2",
        "KaTeX_Math-Italic.woff2",
        "KaTeX_SansSerif-Bold.woff2",
        "KaTeX_SansSerif-Italic.woff2",
        "KaTeX_SansSerif-Regular.woff2",
        "KaTeX_Script-Regular.woff2",
        "KaTeX_Size1-Regular.woff2",
        "KaTeX_Size2-Regular.woff2",
        "KaTeX_Size3-Regular.woff2",
        "KaTeX_Size4-Regular.woff2",
        "KaTeX_Typewriter-Regular.woff2",
    };
    inline for (katex_fonts) |font| {
        mod.addAnonymousImport("katex_font_" ++ font, .{ .root_source_file = katex.path("dist/fonts/" ++ font) });
    }

    const exe = b.addExecutable(.{ .name = "zshare", .root_module = mod });
    b.installArtifact(exe);
    const install = b.getInstallStep();
    install.dependOn(&b.addInstallFile(highlight.path("LICENSE"), "share/licenses/zshare/highlight.js.txt").step);
    install.dependOn(&b.addInstallFile(highlight_zig.path("LICENSE"), "share/licenses/zshare/highlightjs-zig.txt").step);
    install.dependOn(&b.addInstallFile(marked.path("LICENSE.md"), "share/licenses/zshare/marked.txt").step);
    install.dependOn(&b.addInstallFile(purify.path("LICENSE"), "share/licenses/zshare/DOMPurify.txt").step);
    install.dependOn(&b.addInstallFile(katex.path("LICENSE"), "share/licenses/zshare/katex.txt").step);
    install.dependOn(&b.addInstallFile(mermaid.path("LICENSE"), "share/licenses/zshare/mermaid.txt").step);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run zshare").dependOn(&run.step);

    const check_exe = b.addExecutable(.{ .name = "zshare-check", .root_module = mod });
    b.step("check", "Check compilation without installing").dependOn(&check_exe.step);

    const tests = b.addRunArtifact(b.addTest(.{ .root_module = mod }));
    b.step("test", "Run zshare tests").dependOn(&tests.step);
}
