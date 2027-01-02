//! The client build on a page written in Rust (`client_literals_rust.zig`):
//! the finder, both passes of the compiler and the copy that runs, for one
//! file and for a project of several. Working, not official.

const std = @import("std");
const testing = std.testing;

const client_build = @import("client_build.zig");
const client_closure = @import("client_closure.zig");
const diagnostic = @import("build_diagnostic.zig");
const literals = @import("client_literals.zig");

const Kind = diagnostic.Kind;

const path = "src/page.rs";

fn page_build(
    arena: std.mem.Allocator,
    list: *diagnostic.List,
    source: []const u8,
) !client_build.Output {
    return client_build.build(arena, list, .{
        .files = &.{.{ .path = path, .content = source }},
        .sources = &.{0},
        .operations = &.{},
        .renders = &.{},
        .development = true,
    });
}

/// The copy of a page the build accepts.
fn accepted(arena: std.mem.Allocator, source: []const u8) ![]const u8 {
    var list: diagnostic.List = .{};
    const output = try page_build(arena, &list, source);
    if (list.errors_total > 0) {
        std.debug.print("refused with {s}:\n{s}\n", .{
            @tagName(list.errors_slice()[0].kind),
            source,
        });
        return error.TestPageRefused;
    }
    return output.copies[0];
}

/// `source` is refused once, with `kind`, and the error underlines `at`.
fn refused(source: []const u8, kind: Kind, at: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    var list: diagnostic.List = .{};
    _ = try page_build(arena.allocator(), &list, source);
    errdefer std.debug.print("of:\n{s}\n", .{source});
    try testing.expectEqual(@as(u32, 1), list.errors_total);
    const found = list.errors_slice()[0];
    try testing.expectEqual(kind, found.kind);
    try testing.expectEqualStrings(at, source[found.span.start..found.span.end]);
}

fn untouched(source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    try testing.expectEqualStrings(source, try accepted(arena.allocator(), source));
}

fn read(arena: std.mem.Allocator, source: []const u8) !literals.Literals {
    return literals.read(arena, source, .rust);
}

/// A render that writes what `html!` is given.
fn page(comptime parts: []const u8) []const u8 {
    return "pub fn render(ctx: &RenderCtx, page: &mut Page) {\n" ++
        "    page.html(html![" ++ parts ++ "]);\n}\n";
}

fn has(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) != null) return;
    std.debug.print("no `{s}` in:\n{s}\n", .{ part, text });
    return error.TestPartMissing;
}

const signal = "<script type='kissly'>sig n = 1;</script>";

test "client_rust: a page with a script, a binding and a handler is compiled" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source = page(
        \\
        \\        r#"<script type="kissly">
        \\          sig n = 1;
        \\          function up() { n++; }
        \\        </script>"#,
        \\        "<b onclick=\"up()\" title='", ctx.title, "'>{{n}}</b>",
        \\        "<p>", ctx.data.n, "</p>",
        \\
    );
    const copy = try accepted(arena.allocator(), source);
    try testing.expect(std.mem.indexOf(u8, copy, "function") == null);
    try testing.expect(std.mem.indexOf(u8, copy, "{{n}}") == null);
    try has(copy, "data-k-h-click=\\\"0\\\" title='\", ctx.title, \"'><!--k:0-->1<!--/k--></b>\",");
    // The code stays on its lines, so the Rust compiler's errors are at
    // the developer's.
    const count = std.mem.count(u8, source, "\n");
    try testing.expectEqual(count, std.mem.count(u8, copy, "\n"));
    for ([_][]const u8{ "ctx.title", "ctx.data.n", "]);" }) |code| {
        try testing.expectEqual(line_of(source, code), line_of(copy, code));
    }
}

fn line_of(text: []const u8, part: []const u8) usize {
    const at = std.mem.indexOf(u8, text, part) orelse return 0;
    return std.mem.count(u8, text[0..at], "\n") + 1;
}

test "client_rust: a value put in a page is held to the rules of place" {
    const Case = struct { []const u8, Kind };
    inline for (.{
        Case{ "\"<p title=\", v, \">x</p>\"", .client_hole_unquoted },
        Case{ "\"<p \", v, \">x</p>\"", .client_hole_in_tag },
        Case{ "\"<p><!-- \", v, \" --></p>\"", .client_hole_in_comment },
        Case{ "\"<script>go(\", v, \")</script>\"", .client_hole_in_plain_script },
        Case{ "\"<script src='\", v, \"'></script>\"", .client_hole_in_script_attribute },
        Case{ "\"<iframe srcdoc='\", v, \"'></iframe>\"", .client_srcdoc },
        Case{ "\"" ++ signal ++ "<b onclick='n = \", v, \"'>x</b>\"", .client_hole_in_handler },
        Case{ "\"" ++ signal ++ "<b>{{n + \", v, \"}}</b>\"", .client_hole_in_binding },
        Case{
            "\"" ++ signal ++ "<b title='{{n}} \", v, \"'>x</b>\"",
            .client_hole_beside_binding,
        },
        Case{
            "\"<script type='kissly'>sig n = 1; n = \", v, \";</script>\"",
            .client_hole_in_script,
        },
    }) |case| {
        const parts, const kind = case;
        try refused(page(parts), kind, "v");
    }
    // Text and a quoted value: a visitor's text may go there.
    try untouched(page("\"<p title='\", v, \"'>\", v, \"</p>\", w, v"));
}

test "client_rust: an error is at its byte, in a raw string and past an escape" {
    try refused(page("r#\"<p>{{absent}}</p>\"#"), .client_binding_reads_no_signal, "{{absent}}");
    try refused(
        page("\"\\u{e9}\\n\\\"\\x41<p>{{absent}}</p>\""),
        .client_binding_reads_no_signal,
        "{{absent}}",
    );
    // A line joined to the next by a backslash.
    try refused(
        page("\"<p>\\\n        \\\n      {{absent}}</p>\""),
        .client_binding_reads_no_signal,
        "{{absent}}",
    );
    // A line break the string's own escape makes, in a string of the script.
    try refused(
        page("\"<script type='kissly'>sig n = 1; function f() { n = 'a\\nb'; }</script>\""),
        .client_string_cut,
        "\\n",
    );
    try refused("const A: &str = \"<p>\\q</p>\";\n", .client_literals_unreadable, "\\");
}

test "client_rust: what the build writes across strings is split between them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    // The script is taken out of three strings, one of them raw.
    const source = page(
        \\"<p>a</p><script type='kissly'>",
        \\  r"sig n = 1;",
        \\  "</script><b>{{", "n", "}}</b>"
    );
    const copy = try accepted(arena.allocator(), source);
    try testing.expect(std.mem.indexOf(u8, copy, "sig n") == null);
    try testing.expect(std.mem.indexOf(u8, copy, "}}") == null);
    try has(copy, "<b>");
    const count = std.mem.count(u8, source, "\n");
    try testing.expectEqual(count, std.mem.count(u8, copy, "\n"));
}

test "client_rust: what the build writes never ends the string it is in" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    // A raw string has no escape for its own end.
    const none = page("r\"" ++ signal ++ "<b onclick='n = 2' title='{{n}}'>{{n}}</b>\"");
    try has(try accepted(arena.allocator(), none), "<b data-k-h-click='0' title='1'");
    const one = page("r#\"<script type='kissly'>sig c = \"\\u0023f\";</script><b>{{c}}</b>\"#");
    try has(try accepted(arena.allocator(), one), "&#35;f<!--/k--></b>\"#");
}

/// A page whose signal `a` has the first value `value`.
fn first(comptime value: []const u8) []const u8 {
    return page("\"<script type='kissly'>sig a = \", " ++ value ++ ", \";</script>{{a}}\"");
}

test "client_rust: a signal's first value is encoded by the build" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    inline for (.{ "ctx.data.name", "names[0].clone()", "if b { 1 } else { 2 }" }) |value| {
        const copy = try accepted(arena.allocator(), first(value));
        try has(copy, "::kissly::__sdk_glue::signal_value(&(" ++ value ++ "), \"a\")");
    }
    // No signal holds it, or the build cannot tell what stands there.
    for ([_][]const u8{ "None", "html![\"x\"]", "vec![1]", "[1, 2]" }) |value| {
        const source = try std.fmt.allocPrint(
            arena.allocator(),
            "const A: X = html![\"<script type='kissly'>sig a = \", {s}, \";</script>\"];\n",
            .{value},
        );
        var list: diagnostic.List = .{};
        _ = try page_build(arena.allocator(), &list, source);
        try testing.expect(list.errors_total > 0);
    }
    try refused(first("v, w"), .client_sig_value_unfollowed, "v, w");
    try refused(
        "fn a() -> String { format!(\"<script type='kissly'>sig a = {};</script>\", v) }\n",
        .client_sig_value_unfollowed,
        "{}",
    );
}

test "client_rust: a page in another's value begins where the value stands" {
    try untouched(page("\"<p \", if b { html![\"hidden\"] } else { html![] }, \">x</p>\""));
    try refused(
        page("\"<p \", if b { html![\"hidden\"] } else { words }, \">x</p>\""),
        .client_hole_in_tag,
        "if b { html![\"hidden\"] } else { words }",
    );
    try untouched(page("\"<ul>\", html![\"<li>\", v, \"</li>\"], \"</ul>\""));
    try refused(
        page("\"<ul>\", html![\"<li title=\", v, \">x</li>\"], \"</ul>\""),
        .client_hole_unquoted,
        "v",
    );
}

test "client_rust: a format is read as the text it writes" {
    try refused(
        "fn a() -> String { format!(\"<p title={}>x</p>\", v) }\n",
        .client_hole_unquoted,
        "{}",
    );
    try refused(
        "fn a() { write!(out, \"<p title={v:>3}>x</p>\").unwrap() }\n",
        .client_hole_unquoted,
        "{v:>3}",
    );
    try refused(
        "fn a() -> String { format!(\"<p>{{n}}</p>{}\", v) }\n",
        .client_print_name_left,
        "{{n}}",
    );
    try untouched("fn a() -> String { format!(\"<p title='{}'>{v}</p>\", v) }\n");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const copy = try accepted(
        arena.allocator(),
        "fn a() -> String { format!(\"" ++ signal ++ "<b>{{{{n}}}}</b>{}\", v) }\n",
    );
    try has(copy, "<b><!--k:0-->1<!--/k--></b>{}");
}

test "client_rust: a string that is no page's is left alone" {
    // Compared, looked for, printed to a log, SQL, bytes, an attribute's,
    // a test's.
    for ([_][]const u8{
        "fn a() -> bool { sign == \"<\" || \"a <\" != sign }\n",
        "fn a() -> bool { match sign { \"<\" | \"b <\" => true, _ => false } }\n",
        "fn a() -> bool { sign.contains(\"<\") }\n",
        "fn a() { println!(\"{} <\", 1); assert!(b, \"<\"); }\n",
        "fn prefetch(db: &mut PrefetchDb) { db.query(\"SELECT a<b FROM t\", params![]); }\n",
        "fn prefetch(x: &mut PrefetchDb) { x.query(\"SELECT a<b FROM t\", params![]); }\n",
        "const A: &[u8] = b\"<\"; const B: &CStr = c\"<\";\n",
        "#[doc = \"<\"]\nfn a() {}\n",
        "#[cfg(test)]\nmod tests {\n    const A: &str = \"<\";\n}\n",
        "fn a() -> char { '<' }\n",
    }) |source| try untouched(source);
    try refused("const A: &str = \"<\";\n", .client_text_lt_starts_tag, "<");
}

test "client_rust: a file that does not parse, and one nested too deep" {
    try refused("fn a() { b(1]; }\n", .client_file_not_parsed, "]");
    try refused("fn a() { b(1);\n", .client_file_not_parsed, "{");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const count = literals.nesting_max + 2;
    const source = try std.mem.concat(arena.allocator(), u8, &.{
        "fn a() -> Html { ", "html![\"<p>\", " ** count, "1", ", \"</p>\"]" ** count, " }\n",
    });
    const deep = try read(arena.allocator(), source);
    try testing.expectEqual(.nesting, deep.failure.?.reason);
}

test "client_rust: a module is compiled as a page when a page's file names it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const shared = "pub fn shared() -> Html { html![\"" ++ signal ++ "<b>{{n}}</b>\"] }\n";
    const none = comptime page("\"<p>x</p>\"");
    // By its path, by a `use`, and not at all.
    for ([_]struct { []const u8, bool }{
        .{ comptime page("view::shared()"), true },
        .{ "use crate::view::{shared, other};\n" ++ none, true },
        .{ "#[cfg(test)]\nmod tests {\n    use crate::view;\n}\n" ++ none, false },
    }) |case| {
        const source, const reached = case;
        const closed = try project_build(arena.allocator(), &.{
            .{ .path = path, .content = source },
            .{ .path = "src/view.rs", .content = shared },
        });
        try testing.expectEqual(@as(usize, if (reached) 2 else 1), closed.output.copies.len);
        if (reached) try has(closed.output.copies[1], "<b><!--k:0-->1<!--/k--></b>");
    }
}

fn project_build(
    arena: std.mem.Allocator,
    on_disk: []const diagnostic.File,
) !client_build.Closed {
    var list: diagnostic.List = .{};
    var files = std.ArrayList(diagnostic.File).init(arena);
    try files.appendSlice(on_disk);
    var test_tree: client_closure.TestTree = .{ .files = on_disk };
    const closed = try client_build.build_closed(
        arena,
        &list,
        &files,
        // A page of an action, and a file of the crate with none.
        &.{ .{ .file = 0, .page = true }, .{ .file = 1, .page = false } },
        test_tree.tree(),
        .{ .operations = &.{}, .renders = &.{}, .development = true },
        std.io.null_writer,
    );
    for (list.errors_slice()) |*found| {
        try diagnostic.diagnostic_write(std.io.getStdErr().writer(), files.items, found);
    }
    try testing.expectEqual(0, list.errors_total);
    return closed;
}

/// The kinds a Rust file cannot come to: what they refuse is a template's
/// tag function, the SDK's `value`, an escape the language drops, an
/// import's path, the loader's configuration, or a Zig string no print is
/// seen to take.
fn another_language(kind: Kind) bool {
    const name = @tagName(kind);
    if (std.mem.startsWith(u8, name, "client_import_")) return true;
    return switch (kind) {
        .client_tagged_template,
        .client_value_outside_sig,
        .client_sig_value_call,
        .client_backslash,
        .client_placeholder_not_printed,
        .client_tsconfig_paths,
        => true,
        else => false,
    };
}

test "client_rust: no word of a Rust page's errors is another language's" {
    for (std.enums.values(Kind)) |kind| {
        const name = @tagName(kind);
        const client = std.mem.startsWith(u8, name, "client_") or
            std.mem.startsWith(u8, name, "asset_");
        if (!client or another_language(kind)) continue;
        const text = diagnostic.text_in(.rust, kind);
        for ([_][]const u8{ text.title, text.label, text.why, text.help }) |words| {
            for ([_][]const u8{
                "${",       "TypeScript",       "npx",  "value(...)", "allocPrint",
                "backtick", "template literal", "===",  "`js`",       "{s}",
                "JSX",      "handlers import",  ".ts`", "{ url",      ".zig",
                "std.fmt",  " print ",
            }) |foreign| {
                if (std.mem.indexOf(u8, words, foreign) == null) continue;
                std.debug.print("{s} says `{s}`: {s}\n", .{ name, foreign, words });
                return error.TestForeignWords;
            }
        }
    }
}
