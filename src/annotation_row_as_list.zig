//! A `db.query` read as a list: `ctx.prefetched.items.map(...)` where
//! `items` is one row, or null. Every call of it throws, whatever the
//! database holds: a value of a row is text, a number, bytes or null, so
//! none is a function (`packages/ts/src/rows.ts` refuses the name, and
//! null has none). The build says so before a page is asked for.
//!
//! Only what is sure is refused: the whole chain written at the call, or
//! a call on a name that `const` gives the row (`const { items } =
//! ctx.prefetched;`) and that is that row wherever the function says it
//! (`Taken`). Nothing is said of a row given to a helper, and nothing at
//! all of a function that does more with `ctx` or
//! `ctx.prefetched` than read a name of it: it may have put a list
//! there. The SDK's words at run time name the cure too.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;

const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const Span = diagnostic.Span;

/// What a list has and is called: a row's column may be named so too, but
/// is no function.
const list_methods = std.StaticStringMap(void).initComptime(.{
    .{"at"},     .{"concat"},  .{"entries"}, .{"every"},    .{"filter"},
    .{"find"},   .{"flatMap"}, .{"forEach"}, .{"join"},     .{"map"},
    .{"reduce"}, .{"slice"},   .{"some"},    .{"toSorted"},
});

/// Each [handle] and [render] of a sidecar's, against the queries of its
/// action's [prefetch].
pub fn check(
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    files: []const scanner.CodeRecord,
) void {
    for (annotations) |ann| {
        if (ann.phase != .execute and ann.phase != .render) continue;
        const adapter = scanner.find_adapter(ann.file) orelse unreachable;
        if (adapter.runtime != .sidecar) continue;
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        const prefetch = for (annotations) |other| {
            if (other.phase != .prefetch) continue;
            if (std.mem.eql(u8, other.operation, ann.operation)) break other;
        } else continue;
        const content = files[ann.file_index].code;
        if (!context_named(function.header.text(content))) continue;
        const body = function.body.text(content);
        var calls: Calls = .{ .tokens = tokens_of(body, adapter.comment_prefix) };
        if (!calls.only_reads()) continue;
        calls.tokens = tokens_of(body, adapter.comment_prefix);
        while (calls.next()) |call| refuse(diagnostics, content, &ann, &prefetch, call);

        var declarations = tokens_of(body, adapter.comment_prefix);
        while (declarations.next()) |token| {
            if (token.member or !std.mem.eql(u8, body[token.start..token.end], "const")) continue;
            const names = taken_names(body, token.end) orelse continue;
            for (names.const_slice()) |*taken| {
                if (!taken.only(tokens_of(body, adapter.comment_prefix))) continue;
                var tokens = tokens_of(body, adapter.comment_prefix);
                while (taken.call_next(&tokens)) |call| {
                    refuse(diagnostics, content, &ann, &prefetch, call);
                }
            }
        }
    }
}

fn refuse(
    diagnostics: *diagnostic.List,
    content: []const u8,
    ann: *const Annotation,
    prefetch: *const Annotation,
    call: Call,
) void {
    for (prefetch.prefetch_keys) |key| {
        if (!std.mem.eql(u8, key.key, call.key)) continue;
        if (key.mode != .query) return;
        break;
    } else return;
    const place = Span.of(content, call.method);
    diagnostics.add(diagnostic.make(.query_used_as_list, ann.file_index, place, .{
        .annotation = ann.span,
        .name = call.key,
        .related = .{ .file = prefetch.file_index, .span = prefetch.span },
    }));
}

/// A list's method called on what the prefetch returns under `key`: both
/// slices of the body.
const Call = struct { key: []const u8, method: []const u8 };

/// The most names one `const { ... } = ctx.prefetched` is read for: a
/// prefetch of more queries than these is passed over.
const taken_max = 16;
const TakenNames = stdx.BoundedArrayType(Taken, taken_max);

/// A name that `const` gives one of the prefetch's rows, by both names:
/// slices of the body.
const Taken = struct {
    name: []const u8,
    key: []const u8,

    /// Whether the name is the row wherever `tokens`' body says it: no
    /// parameter, property or second declaration is named so. Read from
    /// what stands around each: what is not known to be a use of the row
    /// is taken for something else.
    fn only(taken: *const Taken, body_tokens: body_checks.CodeTokenIterator) bool {
        var tokens = body_tokens;
        const body = tokens.body;
        const declared = end_of(body, taken.name);
        while (tokens.next()) |token| {
            if (token.end == declared or !taken.named(body, token)) continue;
            const before = std.mem.trimRight(u8, body[0..token.start], &std.ascii.whitespace);
            const after = std.mem.trimLeft(u8, body[token.end..], &std.ascii.whitespace);
            for ([_][]const u8{ "const", "let", "var", "function" }) |word| {
                if (std.mem.endsWith(u8, before, word)) return false;
            }
            if (std.mem.startsWith(u8, after, ")")) {
                const next = std.mem.trimLeft(u8, after[1..], &std.ascii.whitespace);
                if (std.mem.endsWith(u8, before, "if (")) continue;
                for ([_][]const u8{ "=>", "{", ":" }) |parameter| {
                    if (std.mem.startsWith(u8, next, parameter)) return false;
                }
                continue;
            }
            if (std.mem.startsWith(u8, after, "}")) {
                if (std.mem.endsWith(u8, before, "${")) continue;
                return false;
            }
            for ([_][]const u8{ ".", "?", "!", ";", "&&", "||", "==", "[", "]" }) |use| {
                if (std.mem.startsWith(u8, after, use)) break;
            } else return false;
        }
        return tokens.template_overflow == null;
    }

    /// The next `<name>.<method>(` of a list's method, or `<name>!.`, as
    /// TypeScript says that it is not null.
    fn call_next(taken: *const Taken, tokens: *body_checks.CodeTokenIterator) ?Call {
        const body = tokens.body;
        while (tokens.next()) |token| {
            if (!taken.named(body, token)) continue;
            const sure = token.end < body.len and body[token.end] == '!';
            const end = if (sure) token.end + 1 else token.end;
            const method = list_call(body, end) orelse continue;
            return .{ .key = taken.key, .method = method };
        }
        return null;
    }

    fn named(taken: *const Taken, body: []const u8, token: anytype) bool {
        return !token.member and std.mem.eql(u8, body[token.start..token.end], taken.name);
    }
};

/// What the `const` that ends at `start` takes from `ctx.prefetched`:
/// `const item = ctx.prefetched.item;`, `const { item, b: c } =
/// ctx.prefetched;`. Null for any other, and for one that is more: a
/// default, a cast, a name written over two lines.
fn taken_names(body: []const u8, start: usize) ?TakenNames {
    var names: TakenNames = .{};
    const line = std.mem.trimLeft(u8, body[start..], &std.ascii.whitespace);
    const equals = std.mem.indexOfScalar(u8, line, '=') orelse return null;
    const left = std.mem.trim(u8, line[0..equals], &std.ascii.whitespace);
    const from = std.mem.trimLeft(u8, line[equals + 1 ..], &std.ascii.whitespace);
    const source = "ctx.prefetched";
    if (left.len == 0 or !std.mem.startsWith(u8, from, source)) return null;
    const rest = from[source.len..];

    if (left[0] != '{') {
        if (!word_is(left)) return null;
        const key = member_after(rest, 0) orelse return null;
        if (!statement_ends(rest[end_of(rest, key)..])) return null;
        names.push(.{ .name = left, .key = key });
        return names;
    }
    if (left[left.len - 1] != '}' or !statement_ends(rest)) return null;
    var fields = std.mem.splitScalar(u8, left[1 .. left.len - 1], ',');
    while (fields.next()) |written| {
        const field = std.mem.trim(u8, written, &std.ascii.whitespace);
        if (field.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, field, ':');
        const key = std.mem.trim(u8, field[0 .. colon orelse field.len], &std.ascii.whitespace);
        const name = if (colon) |at| std.mem.trim(u8, field[at + 1 ..], " \t") else key;
        if (!word_is(key) or !word_is(name)) return null;
        if (names.full()) return null;
        names.push(.{ .name = name, .key = key });
    }
    return names;
}

fn word_is(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |char| if (!body_checks.is_identifier_char(char)) return false;
    return true;
}

/// Whether nothing more is said on the line: `;` or the line's end, with
/// no `.` on the next.
fn statement_ends(rest: []const u8) bool {
    const after = std.mem.trimLeft(u8, rest, " \t\r");
    if (after.len == 0 or after[0] == ';') return true;
    if (after[0] != '\n') return false;
    const next = std.mem.trimLeft(u8, after, &std.ascii.whitespace);
    return next.len == 0 or body_checks.is_identifier_char(next[0]) or next[0] == '/' or
        next[0] == '}';
}

/// The list's method called on what ends at `end`, if one is.
fn list_call(body: []const u8, end: usize) ?[]const u8 {
    const method = member_after(body, end) orelse return null;
    if (!list_methods.has(method)) return null;
    const after = end_of(body, method);
    return if (after < body.len and body[after] == '(') method else null;
}

fn tokens_of(body: []const u8, comment_prefix: []const u8) body_checks.CodeTokenIterator {
    return .{ .body = body, .line_comment = comment_prefix, .template_parts = true };
}

/// Whether a function's first parameter is `ctx`.
fn context_named(header: []const u8) bool {
    const open = std.mem.indexOfScalar(u8, header, '(') orelse return false;
    const first = std.mem.trimLeft(u8, header[open + 1 ..], &std.ascii.whitespace);
    if (!std.mem.startsWith(u8, first, "ctx")) return false;
    if (first.len == "ctx".len) return false;
    return switch (first["ctx".len]) {
        ':', ',', ')', ' ' => true,
        else => false,
    };
}

const Calls = struct {
    tokens: body_checks.CodeTokenIterator,

    /// Whether the body does nothing with `ctx` but read a name of it,
    /// and with `ctx.prefetched` too, setting neither. Its rows taken by
    /// name (`const { item } = ctx.prefetched;`) are read.
    fn only_reads(calls: *Calls) bool {
        const body = calls.tokens.body;
        var taken_to: usize = 0;
        while (calls.tokens.next()) |token| {
            if (token.member) continue;
            if (std.mem.eql(u8, body[token.start..token.end], "const")) {
                if (taken_names(body, token.end) != null) {
                    taken_to = std.mem.indexOfPos(u8, body, token.end, "ctx").?;
                }
            }
            if (!std.mem.eql(u8, body[token.start..token.end], "ctx")) continue;
            if (taken_to > 0 and token.start == taken_to) continue;
            const first = member_after(body, token.end) orelse return false;
            if (!std.mem.eql(u8, first, "prefetched")) continue;
            const key = member_after(body, end_of(body, first)) orelse return false;
            const after = std.mem.trimLeft(u8, body[end_of(body, key)..], &std.ascii.whitespace);
            if (std.mem.startsWith(u8, after, "=") and !std.mem.startsWith(u8, after, "==")) {
                return false;
            }
            for ([_][]const u8{ "??=", "||=", "&&=" }) |set| {
                if (std.mem.startsWith(u8, after, set)) return false;
            }
        }
        return calls.tokens.template_overflow == null;
    }

    /// The next `ctx.prefetched.<key>.<method>(` of a list's method.
    fn next(calls: *Calls) ?Call {
        const body = calls.tokens.body;
        while (calls.tokens.next()) |token| {
            if (token.member) continue;
            if (!std.mem.eql(u8, body[token.start..token.end], "ctx")) continue;
            const first = member_after(body, token.end) orelse continue;
            if (!std.mem.eql(u8, first, "prefetched")) continue;
            const key = member_after(body, end_of(body, first)) orelse continue;
            const method = list_call(body, end_of(body, key)) orelse continue;
            return .{ .key = key, .method = method };
        }
        return null;
    }
};

/// Where `part`, a slice of `body`, ends in it.
fn end_of(body: []const u8, part: []const u8) usize {
    const end = @intFromPtr(part.ptr) + part.len - @intFromPtr(body.ptr);
    assert(end <= body.len);
    return end;
}

/// The name read of what ends at `end`: `.name`, on the next line too.
/// Null for `?.name`, `["name"]` and anything else.
fn member_after(body: []const u8, end: usize) ?[]const u8 {
    var start = end;
    while (start < body.len and std.ascii.isWhitespace(body[start])) start += 1;
    if (start == body.len or body[start] != '.') return null;
    start += 1;
    var stop = start;
    while (stop < body.len and body_checks.is_identifier_char(body[stop])) stop += 1;
    return if (stop == start) null else body[start..stop];
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// A render's body scanned beside a prefetch of `item`, one row, and
/// `items`, a list: the text of each place refused.
fn test_body(body: []const u8, expected: []const []const u8) !void {
    errdefer std.debug.print("{s}\n", .{body});
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const content = try std.mem.concat(arena, u8, &.{
        "// [prefetch] .a\nexport function prefetch(ctx, db) { return {}; }\n" ++
            "// [render] .a\nexport function render(ctx: RenderContext, page: Page) {\n",
        body,
        "\n}\n",
    });
    const path = "src/a.ts";
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: diagnostic.List = .{};
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, content, "//", path, &annotations);
    try testing.expectEqual(0, diagnostics.errors_total);
    annotations.items[0].prefetch_keys = &.{
        .{ .key = "item", .mode = .query },
        .{ .key = "items", .mode = .query_all },
    };
    check(&diagnostics, annotations.items, &.{.{ .path = path, .code = content }});
    try testing.expectEqual(expected.len, diagnostics.errors_slice().len);
    for (expected, diagnostics.errors_slice()) |at, *said| {
        try testing.expectEqual(.query_used_as_list, said.kind);
        try testing.expectEqualStrings(at, said.span.text(content));
        try testing.expectEqualStrings("item", said.name.slice());
    }
}

test "row as list: a list's method of a db.query's row is refused, at the method" {
    try test_body("page.html(ctx.prefetched.item.map((i) => i.id).join(\"\"), {});", &.{"map"});
    try test_body("page.html(`<ul>${ctx.prefetched.item.map((i) => i.id)}</ul>`, {});", &.{"map"});
    try test_body("ctx.prefetched.item\n    .filter(Boolean);", &.{"filter"});
    try test_body(
        "if (ctx.status === \"ok\") ctx.prefetched.item.forEach(f);\nctx.prefetched.item.some(f);",
        &.{ "forEach", "some" },
    );
}

test "row as list: a row that a name was given is refused as the row is" {
    const taken = "const { item } = ctx.prefetched;\n";
    try test_body(taken ++ "page.html(item.map((i) => i.id).join(\"\"), {});", &.{"map"});
    try test_body(
        "const { items, item: one } = ctx.prefetched\nif (!one) return;\none.forEach(f);",
        &.{"forEach"},
    );
    try test_body(
        "const list = ctx.prefetched.item;\nif (list) { f(list); list!.map(f); }",
        &.{"map"},
    );
    try test_body(
        "const list = ctx.prefetched.item;\npage.html(`<ul>${list.map(row)}</ul>`, {});",
        &.{"map"},
    );
    for ([_][]const u8{
        // The list, a column, and what passes over null.
        "const { items } = ctx.prefetched; items.map(f);",
        "const { item } = ctx.prefetched; item.name.slice(0, 5); item?.map(f);",
        // Another of the name, or a name that may be another's.
        "const { item } = ctx.prefetched; ctx.prefetched.items.map((item) => item.map(f));",
        "const { item } = ctx.prefetched; rows.map((item, n) => item.map(f));",
        "const { item } = ctx.prefetched; rows.map(item => item.map(f));",
        "const { item } = ctx.prefetched; rows.map(({ item }) => item.map(f));",
        "const { item } = ctx.prefetched; for (const item of rows) item.map(f);",
        "const { item } = ctx.prefetched; function g(item) { item.map(f); }",
        // More than the row, or not sure to be it.
        "const { item = [] } = ctx.prefetched; item.map(f);",
        "const { item } = ctx.prefetched as any; item.map(f);",
        "const item = ctx.prefetched.item ?? []; item.map(f);",
        "const item = ctx.prefetched.item\n  .items; item.map(f);",
        "let item = ctx.prefetched.item; item = []; item.map(f);",
        "const all = ctx.prefetched; all.item.map(f);",
    }) |body| try test_body(body, &.{});
}

test "row as list: what may be right is let through" {
    // A list, a column of the row, and one with a list's name.
    try test_body("ctx.prefetched.items.map(f); f(ctx.prefetched.item.name);", &.{});
    try test_body("f(ctx.prefetched.item.map, ctx.prefetched.item.length);", &.{});
    try test_body("ctx.prefetched.item.name.slice(0, 5);", &.{});
    // Null is passed over, or asked for.
    try test_body("ctx.prefetched.item?.map(f);", &.{});
    // Another `ctx`, and one that was given a list.
    try test_body("each((ctx) => ctx.prefetched.item.map(f));", &.{});
    try test_body("ctx.prefetched.item = []; ctx.prefetched.item.map(f);", &.{});
    try test_body("ctx.prefetched.item ??= []; ctx.prefetched.item.map(f);", &.{});
    try test_body("const all = ctx.prefetched; all.item = []; ctx.prefetched.item.map(f);", &.{});
    try test_body("fill(ctx); ctx.prefetched.item.map(f);", &.{});
    // No code.
    try test_body("// ctx.prefetched.item.map(f)\nf(\"ctx.prefetched.item.map(f)\");", &.{});
}
