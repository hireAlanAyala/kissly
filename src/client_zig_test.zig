//! The client build on a page written in Zig (`client_literals_zig.zig`):
//! the finder, both passes of the compiler and the copy that runs, for
//! one file. Working, not official: no project's build reads one yet.

const std = @import("std");
const testing = std.testing;

const client_build = @import("client_build.zig");
const diagnostic = @import("build_diagnostic.zig");
const literals = @import("client_literals.zig");

const Kind = diagnostic.Kind;

const path = "src/page.zig";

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
        // The engine's address is then the same for one page written in
        // two ways: where each piece stands is in a file of its own.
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

fn read(arena: std.mem.Allocator, source: []const u8) !literals.Literals {
    return literals.read(arena, source, .zig);
}

/// A render that prints `markup`, given one value.
fn printed(comptime markup: []const u8) []const u8 {
    return printed_with(markup, ".{ctx.value}");
}

fn printed_with(comptime markup: []const u8, comptime values: []const u8) []const u8 {
    return "pub fn render(ctx: Context, page: *t.Page) !void {\n" ++
        "    try page.html(try std.fmt.allocPrint(ctx.arena, \"" ++ markup ++ "\", " ++
        values ++ "), .{});\n}\n";
}

/// A render whose markup is a plain string.
fn plain(comptime markup: []const u8) []const u8 {
    return "pub fn render(_: Context, page: *t.Page) !void {\n" ++
        "    try page.html(\"" ++ markup ++ "\", .{});\n}\n";
}

const signal = "<script type='kissly'>sig n = 1;</script>";

test "client_zig: a value a print puts in a page is held to the rules of place" {
    try refused(printed("<p title={s}>x</p>"), .client_hole_unquoted, "{s}");
    try refused(printed("<p {s}>x</p>"), .client_hole_in_tag, "{s}");
    try refused(printed("<p><!-- {s} --></p>"), .client_hole_in_comment, "{s}");
    try refused(printed("<p>x</p><script>go({s})</script>"), .client_hole_in_plain_script, "{s}");
    try refused(printed("<script src='{s}'></script>"), .client_hole_in_script_attribute, "{s}");
    try refused(printed("<iframe srcdoc='{s}'></iframe>"), .client_srcdoc, "{s}");
    try refused(printed(signal ++ "<b onclick='n = {d}'>x</b>"), .client_hole_in_handler, "{d}");
    try refused(printed(signal ++ "<b>{{{{n + {d}}}}}</b>"), .client_hole_in_binding, "{d}");
    try refused(
        printed(signal ++ "<b title='{{{{n}}}} {s}'>x</b>"),
        .client_hole_beside_binding,
        "{s}",
    );
    // Text and a quoted value: a visitor's text may go there.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    for ([_][]const u8{
        printed("<p title='{s}'>x</p>"), printed("<p>{s}</p>"), printed("<p>{x:0>2}</p>"),
    }) |source| {
        try testing.expectEqualStrings(source, try accepted(arena.allocator(), source));
    }
}

test "client_zig: every placeholder of every print is a hole" {
    const placeholders = [_][]const u8{
        "{s}", "{d}", "{}", "{any}", "{x:0>2}", "{d:.2}", "{0s}", "{[name]s}", "{?d}", "{:>8}",
    };
    inline for (placeholders) |placeholder| {
        const source = comptime printed("<p title=" ++ placeholder ++ ">x</p>");
        try refused(source, .client_hole_unquoted, placeholder);
    }
    const calls = [_][]const u8{
        "const a = std.fmt.bufPrint(&buffer, \"<p title={s}>x</p>\", .{b});\n",
        "const a = std.fmt.bufPrintZ(&buffer, \"<p title={s}>x</p>\", .{b});\n",
        "const a = std.fmt.allocPrint(arena, \"<p title={s}>x</p>\", .{b});\n",
        "const a = std.fmt.allocPrintZ(arena, \"<p title={s}>x</p>\", .{b});\n",
        "const a = std.fmt.comptimePrint(\"<p title={s}>x</p>\", .{b});\n",
        "const a = std.fmt.format(writer, \"<p title={s}>x</p>\", .{b});\n",
        "const a = out.writer().print(\"<p title={s}>x</p>\", .{b});\n",
        "const a = bufPrint(&buffer, \"<p title={s}>x</p>\", .{b});\n",
    };
    for (calls) |source| try refused(source, .client_hole_unquoted, "{s}");
}

test "client_zig: the format is followed to its print" {
    // A `const` of the file, before or after it, and of a block; a sum.
    try refused(
        "const row = \"<p title={s}>x</p>\";\nconst a = w.print(row, .{b});\n",
        .client_hole_unquoted,
        "{s}",
    );
    try refused(
        "const a = w.print(row, .{b});\nconst row = \"<p title={s}>x</p>\";\n",
        .client_hole_unquoted,
        "{s}",
    );
    try refused(
        "const a = w.print(\"<div>\" ++ (row ++ \"</div>\"), .{b});\n" ++
            "const row = \"<p title={s}>x</p>\";\n",
        .client_hole_unquoted,
        "{s}",
    );
    // The `const` of the print's own block, not another block's.
    try refused("fn one() void {\n    const row = \"<p>x</p>\";\n    use(row);\n}\n" ++
        "fn two() void {\n    const row = \"<p title={d}>x</p>\";\n" ++
        "    w.print(row, .{b});\n}\n", .client_hole_unquoted, "{d}");
    // A name that is its own value, and one that doubles without end.
    for ([_][]const u8{ "const a = b ++ b;\nconst b = a ++ a;\n", "const a = a;\n" }) |endless| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();

        const source = try std.mem.concat(arena.allocator(), u8, &.{
            endless, "const c = w.print(a, .{1});\n",
        });
        _ = try accepted(arena.allocator(), source);
    }
    // One that is not followed: given by a function, or kept in a `var`.
    try refused(
        "var row: []const u8 = \"<p title='{s}'>x</p>\";\nconst a = w.print(row, .{b});\n",
        .client_placeholder_not_printed,
        "{s}",
    );
}

test "client_zig: a string printed into another begins where its placeholder is" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const chosen = printed_with("<p {s}>x</p>", ".{if (ctx.shown) \"\" else \"hidden\"}");
    try testing.expectEqualStrings(chosen, try accepted(arena.allocator(), chosen));
    // One side is a name: what it holds the build does not see.
    try refused(
        printed_with("<p {s}>x</p>", ".{if (ctx.shown) \"\" else ctx.words}"),
        .client_hole_in_tag,
        "{s}",
    );
    try refused(
        printed_with("<p>{s}</p>", ".{if (ctx.shown) \"<b>\" else \"<b title='\"}"),
        .client_nested_literal_changes_context,
        "<b title='",
    );
    const inner = printed_with(
        "<ul>{s}</ul>",
        ".{try std.fmt.allocPrint(ctx.arena, \"<li title={s}>x</li>\", .{ctx.b})}",
    );
    try refused(inner, .client_hole_unquoted, "{s}");
    // A format kept below its print is read before what is printed in it.
    const late = "const a = w.print(row, .{\"hidden\"});\nconst row = \"<p title='{s}'>x</p>\";\n";
    try testing.expectEqualStrings(late, try accepted(arena.allocator(), late));
}

test "client_zig: a binding in a print has each brace twice, and is one in a plain string" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const in_print = try accepted(arena.allocator(), printed(signal ++ "<b>{{{{n}}}}</b>{s}"));
    try testing.expect(std.mem.indexOf(u8, in_print, "<b><!--k:0-->1<!--/k--></b>{s}") != null);
    const in_plain = try accepted(arena.allocator(), plain(signal ++ "<b>{{n}}</b>"));
    try testing.expect(std.mem.indexOf(u8, in_plain, "<b><!--k:0-->1<!--/k--></b>") != null);
    // The script's own braces are written twice, and are gone from the copy.
    const code = "<script type='kissly'>sig n = 1; function up() {{ n++; }}</script>";
    const script = try accepted(arena.allocator(), printed(code ++ "<b onclick='up()'>{s}</b>"));
    try testing.expect(std.mem.indexOf(u8, script, "function") == null);
    try testing.expect(std.mem.indexOf(u8, script, "<b data-k-h-click='0'>{s}</b>") != null);
    // An error that ends on such a brace underlines both of its bytes.
    try refused(
        printed("<p>{{{{absent}}}}</p>{s}"),
        .client_binding_reads_no_signal,
        "{{{{absent}}}}",
    );
}

test "client_zig: a name a print leaves in the page's text is refused" {
    const kind: Kind = .client_print_name_left;
    // Declared or not, in text, a quoted value or a textarea.
    try refused(printed(signal ++ "<p>{{n}}</p>{s}"), kind, "{{n}}");
    try refused(printed("<p>{{absent}}</p>{s}"), kind, "{{absent}}");
    try refused(printed("<p title='{{ n }}'>{s}</p>"), kind, "{{ n }}");
    try refused(printed("<textarea>{{n}}</textarea>{s}"), kind, "{{n}}");
    try refused(printed("<p>{{!open}}</p>{s}"), kind, "{{!open}}");
    try refused(printed("<p>{{n + 1}}</p>{s}"), kind, "{{n + 1}}");
    // Two braces of a script are no `{{ }}` that ends past it.
    try refused(
        printed("<script type='application/json'>{{{{</script>{{n}}<i>}}}}</i>{s}"),
        kind,
        "{{n}}",
    );
    // Not where it is code, data, or a value in braces of the page's own.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    for ([_][]const u8{
        printed("<style>p {{color}}</style>{s}"),
        printed("<script type='application/json'>{{}}</script>{s}"),
        printed("<p data-a='{{open: 1}}'>{s}</p>"),
        printed("<p data-a='{{}}'>{s}</p>"),
        printed("<p>{{{s}}}</p>"),
        printed("<p>{{1}}</p>{s}"),
        printed("<!-- {{n}} --><p>{s}</p>"),
    }) |source| {
        try testing.expectEqualStrings(source, try accepted(arena.allocator(), source));
    }
    const handler = printed(signal ++ "<b onclick='if (n) {{ n = 0 }}'>{s}</b>");
    _ = try accepted(arena.allocator(), handler);
}

test "client_zig: a print's braces in markup no print takes are refused" {
    const kind: Kind = .client_placeholder_not_printed;
    try refused(plain("<p>{s}</p>"), kind, "{s}");
    try refused(plain("<p>{}</p>"), kind, "{}");
    try refused(plain("<p title='{d:0>2}'>x</p>"), kind, "{d:0>2}");
    try refused(plain("<p>{[name]s}</p>"), kind, "{[name]s}");
    try refused(plain("<p>{?s}</p>"), kind, "{?s}");
    try refused(plain("<style>p {s}</style>"), kind, "{s}");
    try refused(plain(signal ++ "<p>{{{{n}}}}</p>"), kind, "{{{{");
    try refused(plain("<script type='kissly'>sig a = {d};</script>"), kind, "{d}");
    // Braces that are the page's own.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    for ([_][]const u8{
        plain("<style>body { color: red } a {} b {color:red}</style><p>x</p>"),
        plain("<script type='application/json'>{\\\"a\\\":{}}</script><p>x</p>"),
        plain("<input pattern='[0-9]{3}'>"),
        plain("<p>{name} { } {sd} {s d} {:} {s:x}</p>"),
        // Not markup: a text for something else than a page.
        "const usage = \"give it {s}\";\n",
    }) |source| {
        try testing.expectEqualStrings(source, try accepted(arena.allocator(), source));
    }
    const code = "<script type='kissly'>sig n = 1; function f() { let {d} = g(); }" ++
        "function g() {}</script><b onclick='f({d})'>x</b>";
    var list: diagnostic.List = .{};
    _ = try page_build(arena.allocator(), &list, plain(code));
    for (list.errors_slice()) |found| try testing.expect(found.kind != kind);
}

test "client_zig: a script the browser runs is no print's either" {
    const source = plain("<script>function f({s}) { return {s} }</script><p>x</p>");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    try testing.expectEqualStrings(source, try accepted(arena.allocator(), source));
}

fn first(comptime placeholder: []const u8, comptime values: []const u8) []const u8 {
    return printed_with(
        "<script type='kissly'>\\nsig a = " ++ placeholder ++ ";\\n</script><p>{{{{a}}}}</p>",
        values,
    );
}

test "client_zig: a server value in a signals script is refused, a first value too" {
    inline for ([_][]const u8{ "{s}", "{d}", "{}" }) |placeholder| {
        const source = comptime first(placeholder, ".{ctx.a}");
        try refused(source, .client_sig_encoder_required, placeholder);
    }
}

const Argument = literals.Argument;

/// What is known of the values of the literal that begins with `begins`,
/// at its hole `index`.
fn arguments_of(
    arena: std.mem.Allocator,
    source: []const u8,
    begins: []const u8,
    index: usize,
) ![]const Argument {
    const found = try read(arena, source);
    try testing.expectEqual(null, found.failure);
    for (found.items) |literal| {
        if (std.mem.startsWith(u8, literal.text, begins)) return literal.holes[index].arguments;
    }
    return error.TestLiteralNotFound;
}

test "client_zig: which value each placeholder takes" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    // By counting, whatever other placeholders are between.
    const several = printed_with("<h1>{s}</h1>{d}{x:0>2}<i>{}</i>", ".{ ctx.h, a(1, 2), c, (d) }");
    for ([_][]const u8{ "ctx.h", "a(1, 2)", "", "(d)" }, 0..) |value, index| {
        const given = try arguments_of(arena, several, "<h1>", index);
        try testing.expectEqual(@as(usize, 1), given.len);
        if (value.len == 0) {
            try testing.expect(given[0] == .placeholder);
            continue;
        }
        const span = given[0].expression.span;
        try testing.expectEqualStrings(value, several[span.start..span.end]);
        try testing.expect(!given[0].expression.refused);
    }
    // Counted over every part of a sum, and one for each print of a `const`.
    const twice = "const s = \"<p>{d}</p>\";\n" ++
        "const x = w.print(\"{s}\" ++ s, .{ 1, 2 });\nconst y = w.print(s, .{two()});\n";
    const both = try arguments_of(arena, twice, "<p>", 0);
    try testing.expectEqual(@as(usize, 2), both.len);
    for (both, [_][]const u8{ "2", "two()" }) |given, value| {
        const span = given.expression.span;
        try testing.expectEqualStrings(value, twice[span.start..span.end]);
    }
}

test "client_zig: a value the build does not follow, and one no signal holds" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_][]const u8{
        first("{d}", "values"),
        first("{d}", "Values{1}"),
        first("{d}", ".{}"),
        first("{d}", ".{ .a = 1 }"),
        // A part of the text that is not in the file may take values too.
        "const a = w.print(top.head ++ \"<script type='kissly'>sig a = {d};</script>\", .{b});\n",
    }) |source| {
        const given = try arguments_of(arena, source, "<script", 0);
        try testing.expect(given[0] == .call);
    }
    for ([_][]const u8{
        first("{0d}", ".{ctx.a}"),
        first("{[a]d}", ".{ .a = ctx.a }"),
        first("{d:.2}", ".{ctx.a}"),
        first("{d:.[b]}", ".{ .a = ctx.a, .b = 1 }"),
        first("{x}", ".{ctx.a}"),
        // One anywhere in the print is enough: the count is not known.
        printed_with("<script type='kissly'>sig a = {d};</script><p>{0d}</p>", ".{ctx.a}"),
    }) |source| {
        const given = try arguments_of(arena, source, "<script", 0);
        try testing.expect(given[0] == .placeholder);
    }
    for ([_][]const u8{
        "null", "undefined", "(.open)", ".{ 1, 2 }", "error.Bad", "Point{ .x = 1 }",
    }) |value| {
        const source = try std.mem.concat(arena, u8, &.{
            "const a = w.print(\"<p>{s}</p>\", .{", value, "});\n",
        });
        const given = try arguments_of(arena, source, "<p>", 0);
        try testing.expect(given[0].expression.refused);
        const span = given[0].expression.span;
        try testing.expectEqualStrings(value, source[span.start..span.end]);
    }
}

test "client_zig: a value stands nowhere else in a script" {
    const code = "<script type='kissly'>sig a = 1; ";
    try refused(printed(code ++ "a = {d};</script>"), .client_hole_in_script, "{d}");
    try refused(printed(code ++ "let b = {d};</script>"), .client_hole_in_script, "{d}");
    try refused(
        printed("<script type='kissly'>sig a = '{s}';</script>"),
        .client_sig_not_a_value,
        "'{s}'",
    );
    try refused(
        printed("<script type='kissly'>sig a = {d} + 1;</script>"),
        .client_sig_not_a_value,
        "{d} + 1",
    );
}

test "client_zig: a page in lines keeps every line where it was" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source =
        \\const page =
        \\    \\<script type="kissly">
        \\    \\  sig n = 1;
        \\    \\  function digits() { return /\d/.test("1"); }
        \\    \\</script>
        \\    \\<p>{{
        \\    \\  n
        \\    \\}}</p>
        \\    \\<button onclick="
        \\    \\  n++;
        \\    \\">x</button>
        \\;
        \\const after = 1;
        \\
    ;
    var list: diagnostic.List = .{};
    const output = try page_build(arena.allocator(), &list, source);
    try testing.expectEqual(@as(u32, 0), list.errors_total);
    const copy = output.copies[0];
    var lines_source = std.mem.splitScalar(u8, source, '\n');
    var lines_copy = std.mem.splitScalar(u8, copy, '\n');
    while (lines_source.next()) |line| {
        const copied = lines_copy.next().?;
        for ([_][]const u8{ "const page", ";", "const after" }) |begins| {
            if (!std.mem.startsWith(u8, line, begins)) continue;
            try testing.expectEqualStrings(line, copied);
        }
        const written = std.mem.trimLeft(u8, copied, " ");
        if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "\\\\")) {
            try testing.expect(std.mem.startsWith(u8, written, "\\\\"));
        }
    }
    try testing.expectEqual(null, lines_copy.next());
    // It is Zig still, and the browser is given the code as written.
    const again = try read(arena.allocator(), copy);
    try testing.expectEqual(null, again.failure);
    try testing.expect(std.mem.indexOf(u8, output.table, "/\\d/.test(\"1\")") != null);
}

test "client_zig: a string's escapes are read, and an error is where they are written" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source = "const a = \"\\x3cb title=\\\"\\u{e9}\\\"\\n\\tx\\\\\";\r\n" ++
        "const b =\n    \\\\c\r\n" ++
        "    \\\\d\r\n;\n";
    const found = (try read(arena.allocator(), source)).items;
    try testing.expectEqualStrings("<b title=\"\u{e9}\"\n\tx\\", found[0].text);
    try testing.expectEqual(found[0].text.len, found[0].offsets.len);
    try testing.expectEqualStrings("\\x3c", source[found[0].offsets[0]..found[0].offsets[1]]);
    try testing.expectEqual(source[found[0].end_offset], '"');
    try testing.expectEqualStrings("c\nd", found[1].text);
    try testing.expectEqual('\r', source[found[1].end_offset]);
    try refused(printed("\\x3cp title={s}\\x3ex</p>"), .client_hole_unquoted, "{s}");
}

test "client_zig: what is no page: SQL, what is compared, a log, an import" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source =
        \\const other = @import("client_html.zig");
        \\pub fn render(ctx: Context, page: *t.Page) !void {
        \\    _ = std.mem.eql(u8, ctx.sign, "<");
        \\    _ = std.mem.splitScalar(u8, ctx.sign, "<");
        \\    log.info("<{s}>", .{ctx.sign});
        \\    try page.run("go(url)", .{ .url = ctx.url });
        \\    try page.run(code, .{});
        \\    try page.run("stop()");
        \\    try page.sig(.{ .count = 1, .@"a b" = 2 });
        \\    try page.html("<p>x</p>", .{ .append = "#list" });
        \\    try page.remove("#row");
        \\}
        \\const code = "again()";
        \\pub fn handle(_: Context, base: *t.Storage) !void {
        \\    try base.execute("DELETE FROM a WHERE b < ? AND c = '<'", .{"<"});
        \\}
        \\
    ;
    const found = try read(arena.allocator(), source);
    try testing.expectEqual(null, found.failure);
    try testing.expectEqualStrings("client_html.zig", found.imports[0].text.?);
    try testing.expectEqual(@as(usize, 4), found.calls.len);
    try testing.expectEqualStrings("url", found.calls[0].object.keys[0].name);
    try testing.expectEqualStrings("again()", found.items[found.calls[1].literal.?].text);
    try testing.expectEqual(@as(usize, 0), found.calls[1].object.keys.len);
    try testing.expectEqual(literals.Object.none, found.calls[2].object);
    try testing.expect(found.calls[3].object.keys[0].bare);
    try testing.expect(!found.calls[3].object.keys[1].bare);
    try testing.expectEqual(@as(usize, 2), found.selectors.len);
    try testing.expectEqualStrings("#list", found.selectors[0].text);
    try testing.expectEqualStrings("#row", found.selectors[1].text);
    for (found.items) |literal| {
        if (std.mem.indexOfScalar(u8, literal.text, '<') == null) continue;
        const page = std.mem.eql(u8, literal.text, "<p>x</p>");
        try testing.expectEqual(!page, literal.sql or literal.lone);
    }
    _ = try accepted(arena.allocator(), source);
    try refused("const a = give(\"<\");\n", .client_text_lt_starts_tag, "<");
}

test "client_zig: a file that does not parse, and one nested too deep" {
    try refused("const a = \"<p>x</p>\"\nconst b = 1;\n", .client_file_not_parsed, "\"");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const escape = try read(arena.allocator(), "const a = \"\\q\";\n");
    try testing.expect(escape.failure != null);
    var source: std.ArrayListUnmanaged(u8) = .{};
    const writer = source.writer(arena.allocator());
    try writer.writeAll("const a = ");
    for (0..literals.nesting_max + 2) |_| try writer.writeAll("w.print(\"<p>{s}</p>\", .{");
    try writer.writeAll("1");
    for (0..literals.nesting_max + 2) |_| try writer.writeAll("})");
    try writer.writeAll(";\n");
    const deep = try read(arena.allocator(), source.items);
    try testing.expectEqual(.nesting, deep.failure.?.reason);
}

/// The kinds a Zig file cannot come to: what they refuse is a template's
/// tag function, the SDK's `value`, an escape the language drops, a value
/// a render returns, or an import, which this build does not follow in Zig.
fn typescript_only(kind: Kind) bool {
    return switch (kind) {
        .client_tagged_template,
        .client_value_outside_sig,
        .client_backslash,
        .client_import_leaves_project,
        .client_import_alias,
        .client_import_not_found,
        .client_import_no_grammar,
        .client_import_not_literal,
        .client_tsconfig_paths,
        => true,
        else => false,
    };
}

test "client_zig: no word of a Zig page's errors is TypeScript's" {
    for (std.enums.values(Kind)) |kind| {
        const name = @tagName(kind);
        const page = std.mem.startsWith(u8, name, "client_") or
            std.mem.startsWith(u8, name, "asset_");
        if (!page or typescript_only(kind)) continue;
        const text = diagnostic.text_of_zig(kind);
        for ([_][]const u8{ text.title, text.label, text.why, text.help }) |words| {
            for ([_][]const u8{
                "${",       "TypeScript",       "npx",  "value(...)",
                "backtick", "template literal", "===",  "`js`",
                "JSX",      "handlers import",  ".ts`", "{ url",
            }) |foreign| {
                if (std.mem.indexOf(u8, words, foreign) == null) continue;
                std.debug.print("{s} says `{s}`: {s}\n", .{ name, foreign, words });
                return error.TestForeignWords;
            }
        }
    }
}

test "client_zig: an error in a Zig page is said in Zig's words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source = printed("<p title={s}>x</p><b title={{{{n}}}}>x</b>");
    var list: diagnostic.List = .{};
    _ = try page_build(arena.allocator(), &list, source);
    var said: std.ArrayListUnmanaged(u8) = .{};
    const files = [_]diagnostic.File{.{ .path = path, .content = source }};
    const writer = said.writer(arena.allocator());
    try diagnostic.diagnostic_write(writer, &files, &list.errors_slice()[0]);
    try testing.expect(std.mem.indexOf(u8, said.items, "quote the value: `name=\"{s}\"`") != null);

    const bound = printed(signal ++ "<b title={{{{n}}}}>{s}</b>");
    var bound_list: diagnostic.List = .{};
    _ = try page_build(arena.allocator(), &bound_list, bound);
    said.clearRetainingCapacity();
    const bound_files = [_]diagnostic.File{.{ .path = path, .content = bound }};
    try diagnostic.diagnostic_write(writer, &bound_files, &bound_list.errors_slice()[0]);
    try testing.expect(std.mem.indexOf(u8, said.items, "every brace of these is written twice") !=
        null);
}

// =====================================================================
// The copies, run
// =====================================================================

/// One page, put together from plain strings.
const page_plain =
    \\const std = @import("std");
    \\
    \\pub fn render(writer: anytype, title: []const u8) !void {
    \\    try writer.writeAll(
    \\        \\<html><head><style>p { margin: 0 }</style></head><body>
    \\        \\<script type="kissly">
    \\        \\  sig n = 1;
    \\        \\  function up() { if (n < 9) { n++; } }
    \\        \\</script>
    \\        \\<h1>
    \\    );
    \\    try writer.writeAll(title);
    \\    try writer.writeAll(
    \\        \\</h1>
    \\        \\<button onclick="up()" title="{{'n' + n}}">{{n}}</button>
    \\        \\</body></html>
    \\    );
    \\}
    \\
;

/// The same page from one print.
const page_print =
    \\const std = @import("std");
    \\
    \\const foot =
    \\    \\</h1>
    \\    \\<button onclick="up()" title="{{{{'n' + n}}}}">{{{{n}}}}</button>
    \\    \\</body></html>
    \\;
    \\
    \\pub fn render(writer: anytype, title: []const u8) !void {
    \\    try writer.print(
    \\        \\<html><head><style>p {{ margin: 0 }}</style></head><body>
    \\        \\<script type="kissly">
    \\        \\  sig n = 1;
    \\        \\  function up() {{ if (n < 9) {{ n++; }} }}
    \\        \\</script>
    \\        \\<h1>{s}
    \\    ++ foot, .{title});
    \\}
    \\
;

const program =
    \\const std = @import("std");
    \\
    \\pub fn main() !void {
    \\    var buffers: [2][4096]u8 = undefined;
    \\    var plain = std.io.fixedBufferStream(&buffers[0]);
    \\    try @import("plain").render(plain.writer(), "A {b} title");
    \\    var print = std.io.fixedBufferStream(&buffers[1]);
    \\    try @import("print").render(print.writer(), "A {b} title");
    \\    if (!std.mem.eql(u8, plain.getWritten(), print.getWritten())) {
    \\        std.debug.print("{s}\n{s}\n", .{ plain.getWritten(), print.getWritten() });
    \\        return error.PagesDiffer;
    \\    }
    \\    const stdout = std.io.getStdOut().writer();
    \\    try stdout.writeAll(print.getWritten());
    \\}
    \\
;

test "client_zig: a page from plain strings and the same page from a print are the same bytes" {
    const zig_exe = std.process.getEnvVarOwned(testing.allocator, "ZIG_EXE") catch
        return error.SkipZigTest;
    defer testing.allocator.free(zig_exe);

    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var list: diagnostic.List = .{};
    const from_plain = try page_build(arena, &list, page_plain);
    const from_print = try page_build(arena, &list, page_print);
    try testing.expectEqual(@as(u32, 0), list.errors_total);
    try testing.expectEqualStrings(from_plain.table, from_print.table);
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();

    for ([_][]const u8{
        "plain.zig", "print.zig", "main.zig",
    }, [_][]const u8{
        from_plain.copies[0],
        from_print.copies[0],
        program,
    }) |name, data| try directory.dir.writeFile(.{ .sub_path = name, .data = data });
    const root = try directory.dir.realpathAlloc(arena, ".");
    const result = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{
            zig_exe,
            "run",
            "--dep",
            "plain",
            "--dep",
            "print",
            try std.fmt.allocPrint(arena, "-Mroot={s}/main.zig", .{root}),
            try std.fmt.allocPrint(arena, "-Mplain={s}/plain.zig", .{root}),
            try std.fmt.allocPrint(arena, "-Mprint={s}/print.zig", .{root}),
        },
        .max_output_bytes = 1 << 20,
    });
    errdefer std.debug.print("{s}\n", .{result.stderr});
    try testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    // The page is there, with what only the build writes.
    try testing.expect(std.mem.indexOf(u8, result.stdout, "<h1>A {b} title</h1>") != null);
    try testing.expect(std.mem.indexOf(u8, result.stdout, "data-k-h-click=\"0\"") != null);
    try testing.expect(std.mem.indexOf(u8, result.stdout, "<style>p { margin: 0 }</style>") !=
        null);
}
