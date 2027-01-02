//! Tests of the application's own SQL for lines (`packages/compiler/src`), run
//! on its own schema: what is made of the same with other lines is refused,
//! and the pages of a file, joined, are the file.
//! Its statements are taken from its source, so none is written here again.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const c = @import("dte/sqlite.zig").c;
const compile = @import("compile");
const files_test = @import("compile_files_test.zig");
const parts = @import("compile_parts_testing.zig");

const limits = compile.limits;
const lines = compile.lines;

/// The application's files whose statements are run here.
const make_part = @embedFile("make_part_source");
const get_output = @embedFile("get_output_source");

/// How much a page holds here: no sample's file is as long as a whole one. No
/// row is longer.
const page_bytes = limits.line_bytes_max;
const build_id = "0123456789abcdef0123456789abcdef";

const Statements = struct {
    lines: [:0]const u8,
    made: [:0]const u8,
    build: [:0]const u8,
    page: [:0]const u8,

    fn of(arena: std.mem.Allocator) !Statements {
        const page = try std.mem.replaceOwned(
            u8,
            arena,
            try sql_between(arena, get_output, "PageRow,\n", "\n            .{"),
            std.fmt.comptimePrint("bytes <= {d}", .{limits.output_part_bytes}),
            std.fmt.comptimePrint("bytes <= {d}", .{page_bytes}),
        );
        return .{
            .lines = try sql_between(arena, make_part, "const lines_insert =\n", ";\n"),
            .made = try sql_between(arena, make_part, "const made_insert =\n", ";\n"),
            .build = try sql_between(arena, make_part, "const build_lines_insert =\n", ";\n"),
            .page = try arena.dupeZ(u8, page),
        };
    }
};

/// The one statement between two texts of a source file: its literals, joined.
fn sql_between(
    arena: std.mem.Allocator,
    source: []const u8,
    begin: []const u8,
    end: []const u8,
) ![:0]const u8 {
    assert(std.mem.count(u8, source, begin) == 1);
    const from = std.mem.indexOf(u8, source, begin).? + begin.len;
    const to = std.mem.indexOfPos(u8, source, from, end).?;
    var sql = std.ArrayList(u8).init(arena);
    var rows = std.mem.splitScalar(u8, source[from..to], '\n');
    while (rows.next()) |row| {
        const first = std.mem.indexOfScalar(u8, row, '"').?;
        const last = std.mem.lastIndexOfScalar(u8, row, '"').?;
        const literal = row[first .. last + 1];
        try sql.appendSlice(try std.zig.string_literal.parseAlloc(arena, literal));
    }
    assert(sql.items.len > 0);
    return sql.toOwnedSliceSentinel(0);
}

const Value = union(enum) { text: []const u8, number: i64 };

const Database = struct {
    db: *c.sqlite3,

    /// With the application's tables, and one build that is not sealed.
    fn open(arena: std.mem.Allocator) !Database {
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
        const database: Database = .{ .db = db.? };
        const schema = try arena.dupeZ(u8, @embedFile("compiler_schema"));
        const code = c.sqlite3_exec(db, schema.ptr, null, null, null);
        try testing.expectEqual(c.SQLITE_OK, code);
        try testing.expectEqual(1, try database.run(
            "INSERT INTO builds (id, made_by, zig, started, files) VALUES (?1, 1, 2, 0, 0)",
            &.{.{ .text = build_id }},
        ));
        return database;
    }

    fn close(database: *const Database) void {
        assert(c.sqlite3_close(database.db) == c.SQLITE_OK);
    }

    fn prepare(
        database: *const Database,
        sql: [:0]const u8,
        values: []const Value,
    ) !*c.sqlite3_stmt {
        var statement: ?*c.sqlite3_stmt = null;
        const code = c.sqlite3_prepare_v2(database.db, sql.ptr, -1, &statement, null);
        errdefer std.debug.print("{s}\n", .{c.sqlite3_errmsg(database.db)});
        try testing.expectEqual(c.SQLITE_OK, code);
        assert(c.sqlite3_bind_parameter_count(statement) == values.len);
        for (values, 1..) |value, index| {
            const bound = switch (value) {
                .text => |text| c.sqlite3_bind_text_transient(
                    statement,
                    @intCast(index),
                    text.ptr,
                    @intCast(text.len),
                ),
                .number => |number| c.sqlite3_bind_int64(statement, @intCast(index), number),
            };
            try testing.expectEqual(c.SQLITE_OK, bound);
        }
        return statement.?;
    }

    /// How many rows it wrote.
    fn run(database: *const Database, sql: [:0]const u8, values: []const Value) !u32 {
        const statement = try database.prepare(sql, values);
        defer _ = c.sqlite3_finalize(statement);

        switch (c.sqlite3_step(statement)) {
            c.SQLITE_DONE => return @intCast(c.sqlite3_changes(database.db)),
            c.SQLITE_CONSTRAINT => return error.Refused,
            else => return error.StatementFailed,
        }
    }

    fn count(database: *const Database, sql: [:0]const u8) !i64 {
        const statement = try database.prepare(sql, &.{});
        defer _ = c.sqlite3_finalize(statement);

        try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(statement));
        return c.sqlite3_column_int64(statement, 0);
    }

    /// What `make_part` writes, as it writes it.
    fn write(
        database: *const Database,
        sql: *const Statements,
        written: *const lines.Written,
    ) !void {
        for (written.lines) |list| _ = try database.run(sql.lines, &.{.{ .text = list }});
        for (written.made) |list| _ = try database.run(sql.made, &.{.{ .text = list }});
        const written_rows = try database.run(
            sql.build,
            &.{ .{ .text = build_id }, .{ .text = written.build.? } },
        );
        try testing.expectEqual(written.count, written_rows);
    }
};

fn actions_of(arena: std.mem.Allocator, sample: files_test.Sample) !parts.Whole {
    const whole = try files_test.Whole.of(arena, sample);
    return (try parts.whole_make(arena, &try whole.given(arena))).made;
}

// Rule 10. Lines that are found are not made again, so an input that `MadeOf`
// left out would give a build the lines of another. Whoever makes two of one
// name is refused by the key, whatever the prefetch said.
test "compile lines: made of the same with other lines is refused by the database" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const sql = try Statements.of(arena);
    const made = try actions_of(arena, files_test.samples[0]);
    const one = &made.actions[1];
    const other = &made.actions[2];
    try testing.expect(!std.mem.eql(u8, &one.lines.hash, &other.lines.hash));

    const database = try Database.open(arena);
    defer database.close();

    var first = lines.Writes.init(arena);
    try testing.expect(try first.add(one.number, one.made_of, &one.lines));
    try database.write(&sql, &try first.end());

    // Another build of the same inputs, whose lines are not the ones there.
    var second = lines.Writes.init(arena);
    try testing.expect(try second.add(other.number, one.made_of, &other.lines));
    try testing.expectError(error.Refused, database.write(&sql, &try second.end()));

    // The first's are as they were.
    try testing.expectEqual(1, try database.count("SELECT count(*) FROM made"));
    try testing.expectEqual(1, try database.count(
        "SELECT count(*) FROM made JOIN build_lines ON build_lines.lines_hash = " ++
            "made.lines_hash AND build_lines.number = made.action",
    ));
}

// Zig sorts the rows where the files are checked, and SQLite where they are
// given out. Were the two orders apart, a file would be given in an order that
// nobody checked.
test "compile lines: the pages of a file, joined, are the file" {
    var pages: u32 = 0;
    for (files_test.samples) |sample| {
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        pages += try file_pages(arena, (try actions_of(arena, sample)).all);
    }
    // Some file has more than one, or nothing is said of where a page ends.
    try testing.expect(pages > files_test.samples.len * 2);

    // No sample has a text too long for one row, nor places that two ways of
    // comparing letters would put apart.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const rows = [_]lines.Row{
        .{ .section = .handlers, .key = "", .piece = 0, .text = "1" },
        .{ .section = .handlers, .key = "B", .piece = 0, .text = "2" },
        .{ .section = .handlers, .key = "B", .piece = 1, .text = "3" },
        .{ .section = .handlers, .key = "B\x01", .piece = 0, .text = "4" },
        .{ .section = .handlers, .key = "a", .piece = 0, .text = "5" },
        .{ .section = .handlers, .key = "\u{e9}", .piece = 0, .text = "6" },
        .{ .section = .project_end, .key = "", .piece = 0, .text = "7" },
        .{ .section = .manifest_end, .key = "", .piece = 0, .text = "8" },
    };
    var all: [rows.len]lines.Lines = undefined;
    for (&rows, &all) |*row, *one| one.* = .{
        .rows = row[0..1],
        .hash = limits.hash_of(row.text),
    };
    try testing.expectEqual(2, try file_pages(arena_state.allocator(), &all));
}

/// Writes both files into a database, the last rows first, as no order is the
/// one they came in, and joins their pages. How many there are.
fn file_pages(arena: std.mem.Allocator, all: []const lines.Lines) !u32 {
    const sql = try Statements.of(arena);
    const database = try Database.open(arena);
    defer database.close();

    for (0..all.len) |back| {
        const at = all.len - 1 - back;
        var writes = lines.Writes.init(arena);
        // Which action they are of is in no page.
        const made_of = try std.fmt.allocPrint(arena, "{d}", .{at});
        try testing.expect(try writes.add(@intCast(at), made_of, &all[at]));
        try database.write(&sql, &try writes.end());
    }
    try testing.expectEqual(1, try database.run("UPDATE builds SET sealed = 1", &.{}));

    const texts = try lines.texts_join(arena, all);
    return try pages_check(arena, &database, sql.page, "project", texts.project) +
        try pages_check(arena, &database, sql.page, "manifest", texts.manifest);
}

/// How many pages it has.
fn pages_check(
    arena: std.mem.Allocator,
    database: *const Database,
    sql: [:0]const u8,
    name: []const u8,
    text: []const u8,
) !u32 {
    var joined = std.ArrayList(u8).init(arena);
    var from: i64 = 0;
    for (0..1000) |page| {
        const statement = try database.prepare(
            sql,
            &.{ .{ .text = build_id }, .{ .text = name }, .{ .number = from } },
        );
        defer _ = c.sqlite3_finalize(statement);

        try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(statement));
        const size: usize = @intCast(c.sqlite3_column_bytes(statement, 0));
        const rows = c.sqlite3_column_int64(statement, 1);
        if (rows == 0) {
            try testing.expectEqualStrings(text, joined.items);
            return @intCast(page);
        }
        try testing.expect(size <= page_bytes);
        try joined.appendSlice(c.sqlite3_column_text(statement, 0)[0..size]);
        from += rows;
    }
    return error.PagesWithoutEnd;
}
