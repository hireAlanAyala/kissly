//! Every list a handler reads has its longest length written in its SQL
//! (owner, 2026-12-13, `docs/plans/syntax-audit.md`, "3. Prefetch"): a
//! sidecar's `db.queryAll`, in a [prefetch] and in a [worker], ends with
//! a `LIMIT` whose value is a whole number, or the build refuses it.
//!
//! The rule has no exceptions, so that it is one sentence: a list that
//! is short today for another reason (the ids given in a `json_each`, a
//! `GROUP BY` of five states, rows a handler has always written few of)
//! says how short in the same way, and the `LIMIT` is then that promise.
//! A count is one row: `db.query`.
//!
//! The `LIMIT` read is the statement's own, outside every bracket: one
//! of a subquery bounds what the subquery gives. Of `LIMIT 20, 50`,
//! SQLite's other way to write an offset, the second is the length. The
//! offset may be anything.
//!
//! The `query_all` of Zig and Rust beside the server is read by its own
//! reader, and held to the same (`annotation_native_sql.zig`). Zig that
//! runs in the server is not read: its SQL is its project's constants, and
//! `storage.zig` asks at compile time that the word is in them.

const std = @import("std");
const assert = std.debug.assert;

const annotation_native_sql = @import("annotation_native_sql.zig");
const annotation_row_as_list = @import("annotation_row_as_list.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const Span = diagnostic.Span;

/// The length a list's SQL gives it.
pub const Limit = union(enum) {
    /// A number, as written.
    fixed,
    /// No `LIMIT` of the statement's own.
    missing,
    /// What stands where the number is to be, in the SQL. Empty, at the
    /// end of `LIMIT`, when nothing does: SQLite refuses that.
    computed: Span,
};

/// Each `db.queryAll` of a [prefetch] or a [worker], held to the rule. A
/// call whose SQL is refused for something else is passed over.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    files: []const scanner.CodeRecord,
) error{OutOfMemory}!void {
    for (annotations) |ann| {
        if (ann.phase != .prefetch and ann.phase != .worker) continue;
        // Every annotation's file is one an adapter reads.
        const adapter = scanner.find_adapter(ann.file) orelse unreachable;
        if (adapter.runtime != .sidecar) continue;
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        const content = files[ann.file_index].code;
        const prefix = adapter.comment_prefix;
        var calls = sql_calls.CallIterator.init(content, function.body, prefix);
        while (calls.next()) |call| {
            if (!std.mem.eql(u8, call.name.text(content), "db.queryAll")) continue;
            call_check(diagnostics, ann, content, prefix, call);
        }
    }
    try annotation_native_sql.check(arena, diagnostics, annotations, files);
    // The other half of the choice between one row and a list.
    annotation_row_as_list.check(diagnostics, annotations, files);
}

fn call_check(
    diagnostics: *diagnostic.List,
    ann: Annotation,
    content: []const u8,
    line_comment: []const u8,
    call: sql_calls.Call,
) void {
    var buffer: [sql_calls.text_max]u8 = undefined;
    const literal = sql_calls.argument_sql(content, call.argument, line_comment, &buffer) catch
        return;
    if (sql_calls.statement_refused(ann.phase, literal.text) != null) return;
    switch (limit_read(literal.text)) {
        .fixed => {},
        .missing => diagnostics.add(diagnostic.make(
            .query_all_without_limit,
            ann.file_index,
            call.name,
            .{ .annotation = ann.span },
        )),
        .computed => |part| {
            const span = place_in_file(content, literal.span, part);
            diagnostics.add(diagnostic.make(.query_all_limit_not_number, ann.file_index, span, .{
                .annotation = ann.span,
            }));
        },
    }
}

/// The part of the file that wrote the bytes `part` of the literal's
/// value.
fn place_in_file(content: []const u8, literal: Span, part: Span) Span {
    var buffer: [sql_calls.text_max]u8 = undefined;
    var offsets: [sql_calls.text_max]u32 = undefined;
    const read = sql_calls.part_decode(
        content,
        literal.start + 1,
        literal.end,
        content[literal.start],
        &buffer,
        &offsets,
    ) catch unreachable; // It was read just before.
    assert(!read.substitution);
    assert(part.start < part.end);
    assert(part.end <= read.len);
    const end: u32 = if (part.end < read.len) offsets[part.end] else @intCast(read.stop);
    return .{ .start = offsets[part.start], .end = end };
}

/// The `LIMIT` of the statement `sql` itself: at most one, since SQLite
/// takes one, after everything else.
pub fn limit_read(sql: []const u8) Limit {
    var tokens: sql_calls.SqlTokens = .{ .sql = sql };
    var limit_word = false;
    while (tokens.next()) |token| {
        if (token.kind == .open and !tokens.close_skip()) return .missing;
        if (token.kind == .semicolon) return .missing;
        if (!token.word_is(sql, "LIMIT")) continue;
        limit_word = true;
        break;
    }
    if (!limit_word) return .missing;

    const limit_end: u32 = @intCast(tokens.pos);
    var value: Span = .{ .start = limit_end, .end = limit_end };
    while (tokens.next()) |token| {
        if (token.kind == .semicolon or token.word_is(sql, "OFFSET")) break;
        if (token.kind == .comma) {
            value = .{ .start = limit_end, .end = limit_end };
            continue;
        }
        if (value.start == value.end) value.start = @intCast(token.start);
        value.end = @intCast(token.end);
        // What is in brackets is one part of the value: a comma in it
        // is not SQLite's `LIMIT offset, length`.
        if (token.kind == .open) {
            _ = tokens.close_skip();
            value.end = @intCast(tokens.pos);
        }
    }
    // Nothing after `LIMIT`: SQLite says so in its own words.
    if (value.start == value.end) return .fixed;
    return if (number_whole(value.text(sql))) .fixed else .{ .computed = value };
}

/// A number SQLite takes for a `LIMIT`, written in digits.
fn number_whole(text: []const u8) bool {
    assert(text.len > 0);
    for (text) |char| if (!std.ascii.isDigit(char)) return false;
    _ = std.fmt.parseInt(i64, text, 10) catch return false;
    return true;
}

test "limit: the statement's own, a number" {
    const fixed = [_][]const u8{
        "SELECT id FROM items LIMIT 50",
        "select id from items limit 50;",
        "SELECT id FROM items ORDER BY id LIMIT 50 -- a page",
        "SELECT id FROM items LIMIT/* a page */50",
        "SELECT id FROM items LIMIT 50 OFFSET ?1",
        "SELECT id FROM items LIMIT ?1, 50",
        "SELECT id FROM items LIMIT max(?1, 0), 50",
        "SELECT id FROM a UNION ALL SELECT id FROM b LIMIT 50",
        "WITH some AS (SELECT id FROM items) SELECT id FROM some LIMIT 50",
        "SELECT id FROM items WHERE id IN (SELECT value FROM json_each(?1)) LIMIT 100",
    };
    for (fixed) |sql| {
        errdefer std.debug.print("{s}\n", .{sql});
        try std.testing.expect(limit_read(sql) == .fixed);
    }
}

test "limit: none of the statement's own" {
    const missing = [_][]const u8{
        "SELECT id FROM items",
        "SELECT COUNT(*) AS n FROM items",
        "SELECT state, COUNT(*) AS n FROM items GROUP BY state",
        "SELECT id FROM items WHERE id IN (SELECT id FROM new LIMIT 50)",
        "WITH some AS (SELECT id FROM items LIMIT 50) SELECT id FROM some",
        "SELECT id FROM items WHERE name = 'LIMIT 50'",
        "SELECT id AS \"LIMIT\" FROM items",
        "SELECT id FROM items -- LIMIT 50",
        "SELECT id FROM items /* LIMIT 50 */",
        "SELECT id AS limits FROM items",
    };
    for (missing) |sql| {
        errdefer std.debug.print("{s}\n", .{sql});
        try std.testing.expect(limit_read(sql) == .missing);
    }
}

test "limit: not a number, and which part" {
    const computed = [_]struct { sql: []const u8, part: []const u8 }{
        .{ .sql = "SELECT id FROM items LIMIT ?1", .part = "?1" },
        .{ .sql = "SELECT id FROM items LIMIT ?1 OFFSET 50", .part = "?1" },
        .{ .sql = "SELECT id FROM items LIMIT 50, ?1;", .part = "?1" },
        .{ .sql = "SELECT id FROM items LIMIT min(?1, 50)", .part = "min(?1, 50)" },
        .{ .sql = "SELECT id FROM items LIMIT -1", .part = "-1" },
        .{ .sql = "SELECT id FROM items LIMIT 5 * 10", .part = "5 * 10" },
        .{ .sql = "SELECT id FROM items LIMIT 1e9", .part = "1e9" },
        .{
            .sql = "SELECT id FROM items LIMIT 9223372036854775808",
            .part = "9223372036854775808",
        },
        .{
            .sql = "SELECT id FROM items LIMIT (SELECT n FROM sizes)",
            .part = "(SELECT n FROM sizes)",
        },
    };
    for (computed) |case| {
        errdefer std.debug.print("{s}\n", .{case.sql});
        const limit = limit_read(case.sql);
        try std.testing.expect(limit == .computed);
        try std.testing.expectEqualStrings(case.part, limit.computed.text(case.sql));
    }
}

const TestRefusal = struct { kind: diagnostic.Kind, at: []const u8 };

/// `content` scanned, and each refusal of its lists: its kind, and the
/// text of the place it points at.
fn test_check(path: []const u8, content: []const u8, expected: []const TestRefusal) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: diagnostic.List = .{};
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, content, "//", path, &annotations);
    try std.testing.expectEqual(@as(u32, 0), diagnostics.errors_total);
    try check(arena, &diagnostics, annotations.items, &.{.{ .path = path, .code = content }});
    try std.testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors_slice()) |refusal, *said| {
        try std.testing.expectEqual(refusal.kind, said.kind);
        try std.testing.expectEqualStrings(refusal.at, said.span.text(content));
    }
}

test "limit: a list without one is refused in a prefetch, a cron's and a worker" {
    try test_check("src/t.ts",
        \\// [prefetch] .get_order
        \\export function prefetch(ctx, db) {
        \\  return {
        \\    order: db.query("SELECT id FROM orders WHERE id = ?1", [ctx.id]),
        \\    lines: db.queryAll("SELECT id FROM lines", []),
        \\    paged: db.queryAll(`SELECT id
        \\      FROM lines LIMIT \x3f1 OFFSET 5`, [50]),
        \\    first: db.queryAll("SELECT id FROM lines LIMIT 50", []),
        \\  };
        \\}
        \\// [cron] .purge
        \\// every 1m
        \\// [prefetch] .purge
        \\export function prefetch_purge(ctx, db) {
        \\  return { old: db.queryAll('SELECT id FROM codes WHERE at < ?1', [ctx.now]) };
        \\}
        \\// [worker] .send
        \\// timeout 5s
        \\// failed .send_failed
        \\export async function send(ctx, db) {
        \\  const all = await db.queryAll("SELECT id FROM lines LIMIT 10 * 5", []);
        \\  const few = await db.queryAll("SELECT id FROM lines LIMIT 5", []);
        \\}
        \\
    , &.{
        .{ .kind = .query_all_without_limit, .at = "db.queryAll" },
        .{ .kind = .query_all_limit_not_number, .at = "\\x3f1" },
        .{ .kind = .query_all_without_limit, .at = "db.queryAll" },
        .{ .kind = .query_all_limit_not_number, .at = "10 * 5" },
    });
}

test "limit: said of nothing that is refused for something else, nor of a Zig handler" {
    try test_check("src/t.ts",
        \\// [prefetch] .get_order
        \\export function prefetch(ctx, db) {
        \\  return { a: db.queryAll(sql, []), b: db.queryAll("DELETE FROM lines", []) };
        \\}
        \\
    , &.{});
    try test_check("handlers/t.zig",
        \\// [prefetch] .get_order
        \\pub fn prefetch(db: anytype, msg: *const t.Message) ?Prefetch {
        \\    return .{ .lines = db.query_all(t.Line, 50, "SELECT id FROM lines", .{}) };
        \\}
        \\
    , &.{});
}
