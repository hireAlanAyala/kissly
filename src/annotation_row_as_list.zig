//! A `db.query` read as a list: `ctx.prefetched.items.map(...)` where
//! `items` is one row, or null. Every call of it throws, whatever the
//! database holds: a value of a row is text, a number, bytes or null, so
//! none is a function (`packages/ts/src/rows.ts` refuses the name, and
//! null has none). The build says so before a page is asked for.
//!
//! Only the one form that is sure is refused, the whole chain written at
//! the call. Nothing is said of a row kept in a name or given to a
//! helper, and nothing at all of a function that does more with `ctx` or
//! `ctx.prefetched` than read a name of it: it may have put a list
//! there. The SDK's words at run time name the cure too.

const std = @import("std");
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
        while (calls.next()) |call| {
            const row = for (prefetch.prefetch_keys) |key| {
                if (std.mem.eql(u8, key.key, call.key)) break key.mode == .query;
            } else false;
            if (!row) continue;
            diagnostics.add(diagnostic.make(
                .query_used_as_list,
                ann.file_index,
                Span.of(content, call.method),
                .{
                    .annotation = ann.span,
                    .name = call.key,
                    .related = .{ .file = prefetch.file_index, .span = prefetch.span },
                },
            ));
        }
    }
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

    const Call = struct { key: []const u8, method: []const u8 };

    /// Whether the body does nothing with `ctx` but read a name of it,
    /// and with `ctx.prefetched` too, setting neither.
    fn only_reads(calls: *Calls) bool {
        const body = calls.tokens.body;
        while (calls.tokens.next()) |token| {
            if (token.member) continue;
            if (!std.mem.eql(u8, body[token.start..token.end], "ctx")) continue;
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
            const method = member_after(body, end_of(body, key)) orelse continue;
            if (!list_methods.has(method)) continue;
            const end = end_of(body, method);
            if (end == body.len or body[end] != '(') continue;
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
fn test_body(comptime body: []const u8, expected: []const []const u8) !void {
    const content = "// [prefetch] .a\nexport function prefetch(ctx, db) { return {}; }\n" ++
        "// [render] .a\nexport function render(ctx: RenderContext, page: Page) {\n" ++ body ++
        "\n}\n";
    errdefer std.debug.print("{s}\n", .{body});
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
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
