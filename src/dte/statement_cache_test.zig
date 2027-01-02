//! What must hold of the statements the storage keeps
//! (`statement_cache.zig`), through the storage's own calls: how a run
//! ends, who loses a place and to whom, what is kept with a statement,
//! what is not kept, and that a kept statement answers as one prepared
//! does. Random SQL against a storage that keeps none:
//! `row_format_fuzz.zig`.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const authorizer = @import("authorizer.zig");
const proto = @import("protocol.zig");
const marks = @import("marks.zig");
const statement_cache = @import("statement_cache.zig");
const c = @import("sqlite.zig").c;

const Storage = @import("storage.zig").SqliteStorage;
const Statement = statement_cache.Statement;

/// As many statements as one group holds.
const ways = 16;

fn storage_open(script: [*:0]const u8) !Storage {
    var storage = try Storage.init(":memory:", null);
    storage.script_execute(script);
    storage.changes_check();
    return storage;
}

/// The kept statement of the text, or null; not run.
fn kept(storage: *Storage, sql: []const u8, by: authorizer.By) ?Statement {
    const statement = storage.statements.begin(sql, by) orelse return null;
    defer storage.statements.end(statement);

    return statement.*;
}

fn kept_count(storage: *Storage) u32 {
    var count: u32 = 0;
    for (0..statement_cache.statements_max) |index| {
        if (storage.statements.kept.counts.get(index) > 0) count += 1;
    }
    return count;
}

/// Every statement of the connection's, the framework's own among them.
fn statements_open(storage: *Storage) u32 {
    var count: u32 = 0;
    var next = c.sqlite3_next_stmt(storage.db, null);
    while (next) |stmt| : (next = c.sqlite3_next_stmt(storage.db, stmt)) count += 1;
    return count;
}

/// No statement is mid-run, and none kept has a parameter bound: read
/// back with the parameters in the place of its placeholders, one that
/// was cleared says NULL for each.
fn ended_expect(storage: *Storage) !void {
    try testing.expect(storage.statements.running == null);
    for (&storage.statements.kept.values, 0..) |*statement, index| {
        if (storage.statements.kept.counts.get(index) == 0) continue;
        try testing.expectEqual(@as(c_int, 0), c.sqlite3_stmt_busy(statement.stmt));
        const expanded = c.sqlite3_expanded_sql(statement.stmt);
        defer c.sqlite3_free(expanded);

        try testing.expect(std.mem.indexOf(u8, std.mem.span(expanded), "secret") == null);
    }
}

fn integer(storage: *Storage, sql: []const u8) i64 {
    var out: [256]u8 = undefined;
    const rows = storage.query_raw(sql, "", 0, .query, &out).?;
    const header = proto.read_row_set_header(rows, 0).?;
    const count = proto.read_row_count(rows, header.pos).?;
    assert(count.count == 1);
    return proto.read_value(rows, count.pos).?.value.integer;
}

/// Texts of one group: `SELECT <number>`, numbered from `from`.
fn texts_of_group(comptime count: u32, group: u64, buffer: *[count][32]u8) [count][]const u8 {
    var texts: [count][]const u8 = undefined;
    var found: u32 = 0;
    var number: u32 = 1_000_000;
    while (found < count) : (number += 1) {
        assert(number < 1_100_000);
        const text = std.fmt.bufPrint(&buffer[found], "SELECT {d}", .{number}) catch unreachable;
        if (group_of(text) != group) continue;
        texts[found] = text;
        found += 1;
    }
    return texts;
}

fn group_of(text: []const u8) u64 {
    const groups = statement_cache.statements_max / ways;
    return @import("stdx").fastrange(std.hash.Wyhash.hash(0, text), groups);
}

test "statement cache: a write is kept, and the texts of one group all stay" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    const write = "INSERT INTO a VALUES (?1)";
    const param = [_]u8{0x01} ++ [_]u8{7} ++ [_]u8{0} ** 7;
    try testing.expect(storage.execute_raw(write, &param, 1));
    const first = kept(&storage, write, .handler).?.stmt;
    try testing.expect(storage.execute_raw(write, &param, 1));
    try testing.expectEqual(first, kept(&storage, write, .handler).?.stmt);
    try testing.expectEqual(@as(i64, 2), integer(&storage, "SELECT count(*) FROM a"));

    // A group's sixteen, run in turn: each is found after all ran.
    var buffer: [ways][32]u8 = undefined;
    const texts = texts_of_group(ways, (group_of(write) + 1) % 16, &buffer);
    var stmts: [ways]*c.sqlite3_stmt = undefined;
    for (texts, &stmts) |text, *stmt| {
        _ = integer(&storage, text);
        stmt.* = kept(&storage, text, .handler).?.stmt;
    }
    for (0..3) |_| {
        for (texts, stmts) |text, stmt| {
            _ = integer(&storage, text);
            try testing.expectEqual(stmt, kept(&storage, text, .handler).?.stmt);
        }
    }
}

test "statement cache: texts made at run time take places of their own group only" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    // Four groups, each with four texts of its own.
    var buffers: [4][4][32]u8 = undefined;
    var texts: [4][4][]const u8 = undefined;
    for (&texts, &buffers, 0..) |*group, *buffer, number| {
        group.* = texts_of_group(4, number * 5, buffer);
        for (group) |text| _ = integer(&storage, text);
    }
    const others = statements_open(&storage) - kept_count(&storage);

    // The first group is given a hundred more. One of them is finalized
    // for each that takes its place: none is lost, and none is left open.
    var made_buffer: [104][32]u8 = undefined;
    for (texts_of_group(104, 0, &made_buffer), 0..) |text, number| {
        const value = integer(&storage, text);
        try testing.expectEqual(1_000_000 + parse_number(text), value);
        const group_count = @min(ways, @max(4, number + 1));
        try testing.expectEqual(12 + group_count, kept_count(&storage));
        try testing.expectEqual(others + 12 + group_count, statements_open(&storage));
        // One run in between keeps its place through all of them, and is
        // not prepared again.
        const misses = storage.statements.kept.metrics.misses;
        _ = integer(&storage, texts[0][0]);
        try testing.expectEqual(misses, storage.statements.kept.metrics.misses);
    }
    for (texts[1..]) |group| {
        for (group) |text| try testing.expect(kept(&storage, text, .handler) != null);
    }
}

fn parse_number(text: []const u8) i64 {
    const digits = text["SELECT ".len..];
    return (std.fmt.parseInt(i64, digits, 10) catch unreachable) - 1_000_000;
}

test "statement cache: a run is ended however it goes" {
    var storage = try storage_open(
        \\CREATE TABLE a (x TEXT PRIMARY KEY, n INTEGER CHECK (n < 10));
        \\INSERT INTO a VALUES ('one', 1), ('two', 2);
    );
    defer storage.deinit();

    var params: [64]u8 = undefined;
    var end = proto.write_value(&params, 0, .{ .text = "secret" }).?;
    const text = params[0..end];
    end = proto.write_value(&params, end, .{ .integer = 50 }).?;
    const both = params[0..end];

    var out: [1024]u8 = undefined;
    for (0..3) |_| {
        // Reads: done; stopped at its row; at a second; no room for the
        // rows; refused; an error in a step; too few parameters, after
        // the first was bound.
        const none = "SELECT x FROM a WHERE x = ?1";
        try testing.expect(storage.query_raw(none, text, 1, .query, &out) != null);
        const several = "SELECT x FROM a WHERE x != ?1";
        try testing.expect(storage.query_raw(several, text, 1, .query, &out) == null);
        try testing.expect(storage.raw_fault == .several_rows);
        const list = "SELECT x, ?1 FROM a";
        try testing.expect(storage.query_raw(list, text, 1, .query_all, out[0..24]) == null);
        const clock = "SELECT datetime('now'), ?1";
        try testing.expect(storage.query_raw(clock, text, 1, .query, &out) == null);
        try testing.expectEqual(authorizer.SideEffect.clock, storage.raw_refused.?);
        const fails = "SELECT abs(-9223372036854775807 - n), ?1 FROM a";
        try testing.expect(storage.query_raw(fails, text, 1, .query_all, &out) == null);
        const cut = "SELECT x FROM a WHERE x = ?1 AND n = ?2";
        try testing.expect(storage.query_raw(cut, text, 2, .query, &out) == null);
        try ended_expect(&storage);

        // Writes: done; a constraint; a row returned; the clock; rows
        // expected that did not come; one that rolls back.
        var view = Storage.WriteView.init(&storage);
        storage.begin();
        try testing.expect(view.execute_raw("DELETE FROM a WHERE x = ?1", text, 1, 0));
        try testing.expect(!view.execute_raw("INSERT INTO a VALUES (?1, ?2)", both, 2, null));
        const returning = "UPDATE a SET n = 3 WHERE x != ?1 RETURNING x";
        try testing.expect(!view.execute_raw(returning, text, 1, null));
        const stamped = "UPDATE a SET x = ?1 || datetime('now')";
        try testing.expect(!view.execute_raw(stamped, text, 1, null));
        try testing.expect(!view.execute_raw("UPDATE a SET n = 2 WHERE x = ?1", text, 1, 1));
        try ended_expect(&storage);
        const rolls_back = "INSERT OR ROLLBACK INTO a VALUES (?1, ?2)";
        try testing.expect(!view.execute_raw(rolls_back, both, 2, null));
        try testing.expect(!storage.in_transaction());
        storage.rollback();
        try ended_expect(&storage);
    }
    // Every one of them was kept, and found again.
    try testing.expectEqual(@as(u32, 12), kept_count(&storage));
    try testing.expectEqual(@as(u64, 12), storage.statements.kept.metrics.misses);
    try testing.expectEqual(@as(i64, 3), integer(&storage, "SELECT sum(n) FROM a"));
}

test "statement cache: a write that failed holds no lock, and a busy one is run again" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const directory = try tmp.dir.realpath(".", &path_buf);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&file_buf, "{s}/busy.db", .{directory});

    var storage = try Storage.init(path, null);
    defer storage.deinit();

    storage.script_execute("CREATE TABLE a (x INTEGER UNIQUE); INSERT INTO a VALUES (1);");
    assert(c.sqlite3_busy_timeout(storage.db, 1) == c.SQLITE_OK);
    var other: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path, &other));
    defer _ = c.sqlite3_close(other.?);

    const write = "INSERT INTO a VALUES (2)";
    const expect_other = struct {
        fn run(db: ?*c.sqlite3, sql: [*:0]const u8) !void {
            try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, sql, null, null, null));
        }
    }.run;
    for (0..2) |_| {
        // Another connection holds the write lock: busy.
        try expect_other(other, "BEGIN IMMEDIATE;");
        storage.begin();
        try testing.expect(!storage.execute_raw(write, "", 0));
        try testing.expect(!storage.execute_raw(write, "", 0));
        storage.rollback();
        try ended_expect(&storage);
        try expect_other(other, "COMMIT;");

        // Free: the same statement writes. Then one a constraint stops,
        // after which the other connection may write.
        storage.begin();
        try testing.expect(storage.execute_raw(write, "", 0));
        try testing.expect(!storage.execute_raw(write, "", 0));
        storage.rollback();
        try expect_other(other, "UPDATE a SET x = 1;");
    }
    try testing.expectEqual(@as(u32, 1), kept_count(&storage));
}

test "statement cache: what is not kept" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    const open_before = statements_open(&storage);
    var out: [4096]u8 = undefined;
    for (0..2) |_| {
        // Refused, not SQL, and no statement.
        try testing.expect(storage.query_raw("SELECT random()", "", 0, .query, &out) == null);
        try testing.expect(storage.query_raw("SELECT FROM", "", 0, .query, &out) == null);
        try testing.expect(storage.query_raw(" \n", "", 0, .query, &out) == null);
        try testing.expect(!storage.execute_raw("DROP TABLE a", "", 0));
        try testing.expect(!storage.execute_raw("INSERT INTO b VALUES (1)", "", 0));
        // SQLite keeps the first statement's text alone.
        try testing.expectEqual(@as(i64, 3), integer(&storage, "SELECT 3; -- three"));
        try testing.expectEqual(@as(u32, 0), kept_count(&storage));
        try testing.expectEqual(open_before, statements_open(&storage));
    }
    // White space after the semicolon, as a template literal has it, is
    // no second statement: kept, and found with or without it.
    const literal = "\n  SELECT 4;\n  ";
    try testing.expectEqual(@as(i64, 4), integer(&storage, literal));
    try testing.expectEqual(@as(i64, 4), integer(&storage, literal));
    try testing.expectEqual(@as(i64, 4), integer(&storage, "\n  SELECT 4;"));
    try testing.expectEqual(@as(u32, 1), kept_count(&storage));
    try testing.expectEqual(@as(u64, 2), storage.statements.kept.metrics.hits);
}

test "a text of two statements is refused, and neither runs" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER); INSERT INTO a VALUES (1);");
    defer storage.deinit();

    var out: [256]u8 = undefined;
    const more = [_][]const u8{
        "; DELETE FROM a",   ";DELETE FROM a;",            ";; DELETE FROM a",
        "; -- a\nSELECT 2;", "; /* a */ SELECT 2",         "; /**/ -- a\n ; 2",
        "; not SQL at all",  "; /* one */ /* two */ ; \"", ";\x00",
    };
    for (more) |rest| {
        var text: [64]u8 = undefined;
        const read = try std.fmt.bufPrint(&text, "SELECT x FROM a{s}", .{rest});
        try testing.expect(storage.query_raw(read, "", 0, .query, &out) == null);
        try testing.expect(storage.query_raw_worker(read, "", 0, .query, &out) == null);
        try testing.expectStringStartsWith(storage.raw_error(), "one call is one statement");
        const write = try std.fmt.bufPrint(&text, "UPDATE a SET x = 2{s}", .{rest});
        try testing.expect(!storage.execute_raw(write, "", 0));
        try testing.expectStringStartsWith(storage.raw_error(), "one call is one statement");
        try testing.expectEqual(@as(i64, 1), integer(&storage, "SELECT x FROM a"));
    }
    // What is no statement may follow.
    const none = [_][]const u8{
        "", ";", " ; ;; ", "; -- a", "; --", "; /* a */ ;", "; /* ends with the text", "; /*/",
    };
    for (none) |rest| {
        var text: [64]u8 = undefined;
        const read = try std.fmt.bufPrint(&text, "SELECT x FROM a{s}", .{rest});
        try testing.expectEqual(@as(i64, 1), integer(&storage, read));
    }
}

test "statement cache: a statement over the size is run and not kept" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    // The largest found of a text that says each thing once is kept.
    var buffer: [proto.sql_max]u8 = undefined;
    var wide = std.ArrayListUnmanaged(u8).initBuffer(&buffer);
    wide.appendSliceAssumeCapacity("INSERT INTO a VALUES (1)");
    while (wide.items.len + 4 <= buffer.len) wide.appendSliceAssumeCapacity(",(1)");
    try testing.expect(storage.execute_raw(wide.items, "", 0));
    const wide_stmt = kept(&storage, wide.items, .handler).?.stmt;
    const wide_size = statement_size(wide_stmt);
    try testing.expect(wide_size > statement_cache.statement_size_max / 4);

    // Each table reads the one before it twice.
    wide.clearRetainingCapacity();
    const writer = wide.fixedWriter();
    try writer.writeAll("WITH t0 AS (SELECT x FROM a)");
    for (1..10) |number| {
        const format = ", t{d} AS (SELECT * FROM t{d} UNION ALL SELECT * FROM t{d})";
        try writer.print(format, .{ number, number - 1, number - 1 });
    }
    try writer.writeAll(" SELECT count(*) FROM t9");
    const rows = integer(&storage, "SELECT count(*) FROM a");
    const open_before = statements_open(&storage);
    for (0..2) |_| {
        try testing.expectEqual(rows * 512, integer(&storage, wide.items));
        try testing.expect(kept(&storage, wide.items, .handler) == null);
        try testing.expectEqual(open_before, statements_open(&storage));
    }
}

fn statement_size(stmt: *c.sqlite3_stmt) c_int {
    return c.sqlite3_stmt_status(stmt, c.SQLITE_STMTSTATUS_MEMUSED, 0);
}

test "statement cache: a worker's statement is not a handler's of the same text" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    var out: [256]u8 = undefined;
    // Refused when it is prepared: only the worker's is ever kept.
    const random = "SELECT random()";
    for (0..2) |_| {
        try testing.expect(storage.query_raw_worker(random, "", 0, .query, &out) != null);
        const mark = marks.check("prepare_raw: refused");
        try testing.expect(storage.query_raw(random, "", 0, .query, &out) == null);
        try mark.expect_hit();
        try testing.expectEqual(authorizer.SideEffect.randomness, storage.raw_refused.?);
    }
    try testing.expect(kept(&storage, random, .handler) == null);
    try testing.expect(kept(&storage, random, .worker) != null);

    // Each its own, and each found.
    const plain = "SELECT count(*) FROM a";
    try testing.expect(storage.query_raw_worker(plain, "", 0, .query, &out) != null);
    try testing.expect(storage.query_raw(plain, "", 0, .query, &out) != null);
    const of_worker = kept(&storage, plain, .worker).?;
    const of_handler = kept(&storage, plain, .handler).?;
    try testing.expect(of_worker.stmt != of_handler.stmt);
    try testing.expectEqual(authorizer.By.worker, of_worker.by);
}

test "statement cache: a refusal holds on a kept statement" {
    var storage = try storage_open(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE stamped (id INTEGER, at TEXT DEFAULT CURRENT_TIMESTAMP);
        \\CREATE TABLE things (id INTEGER);
    );
    defer storage.deinit();

    storage.log_identity_create(7);
    var out: [256]u8 = undefined;
    // Asked for when it runs, whatever is bound: refused, told, refused.
    const at = "SELECT datetime(?1)";
    for ([_][]const u8{ "now", "2026-12-26", "now" }) |value| {
        var params: [32]u8 = undefined;
        const given = params[0..proto.write_value(&params, 0, .{ .text = value }).?];
        const refused = std.mem.eql(u8, value, "now");
        const rows = storage.query_raw(at, given, 1, .query, &out);
        try testing.expectEqual(refused, rows == null);
        try testing.expectEqual(refused, storage.raw_refused != null);
    }
    storage.begin();
    for (0..3) |_| {
        const defaulted = "INSERT INTO stamped (id) VALUES (1)";
        try testing.expect(!storage.execute_raw(defaulted, "", 0));
    }
    storage.rollback();
    try testing.expectEqual(@as(u32, 2), kept_count(&storage));

    // One that was allowed when it was prepared, until someone with the
    // file gave its table a trigger that reaches the framework's own:
    // SQLite asks the authorizer again.
    const write = "INSERT INTO things VALUES (1)";
    try testing.expect(storage.execute_raw(write, "", 0));
    try testing.expect(kept(&storage, write, .handler) != null);
    storage.script_execute_framework("CREATE TRIGGER reach AFTER INSERT ON things " ++
        "BEGIN UPDATE framework_log SET marker_op = 99; END;");
    storage.begin();
    try testing.expect(!storage.execute_raw(write, "", 0));
    try testing.expect(!storage.execute_raw(write, "", 0));
    storage.rollback();
    try testing.expectEqual(@as(u64, 0), (try storage.log_identity_read()).?.marker_op);
}

test "statement cache: the tables are kept with the statement" {
    var storage = try storage_open(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE b (x INTEGER);
        \\CREATE TABLE audit (x INTEGER);
        \\CREATE TRIGGER audited AFTER INSERT ON a BEGIN INSERT INTO audit VALUES (new.x); END;
    );
    defer storage.deinit();

    const write = "INSERT INTO a SELECT count(*) FROM b";
    const read = "SELECT count(*) FROM a, b";
    var out: [256]u8 = undefined;
    for (0..3) |_| {
        storage.begin();
        _ = storage.tables_read_take();
        const counter = storage.commits.counter;
        try testing.expect(storage.execute_raw(write, "", 0));
        storage.commit();
        const a = storage.table_names.bit("a");
        const b = storage.table_names.bit("b");
        const audit = storage.table_names.bit("audit");
        try testing.expectEqual(b, storage.tables_read_take() & b);
        for ([_]u64{ a, audit }) |table| {
            try testing.expectEqual(counter + 1, storage.commits.written_at[@ctz(table)]);
        }
        try testing.expect(storage.commits.written_at[@ctz(b)] <= counter);

        try testing.expect(storage.query_raw(read, "", 0, .query, &out) != null);
        try testing.expectEqual(a | b, storage.tables_read_take());
    }
    try testing.expectEqual(@as(u32, 2), kept_count(&storage));

    // A trigger made since: the kept write is prepared again in its
    // step, and what it writes now is marked with its commit, at that
    // run and at the next, which does not ask the authorizer.
    storage.script_execute("CREATE TRIGGER more AFTER INSERT ON a " ++
        "BEGIN UPDATE b SET x = 1; END;");
    for (0..2) |_| {
        storage.begin();
        const counter = storage.commits.counter;
        try testing.expect(storage.execute_raw(write, "", 0));
        storage.commit();
        const b = storage.table_names.bit("b");
        try testing.expectEqual(counter + 1, storage.commits.written_at[@ctz(b)]);
    }
}

test "statement cache: a kept SELECT * has the columns its table has now" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER); INSERT INTO a VALUES (1);");
    defer storage.deinit();

    const sql = "SELECT * FROM a";
    var out: [256]u8 = undefined;
    const Change = struct { script: [*:0]const u8, columns: []const []const u8 };
    const changes = [_]Change{
        .{ .script = "SELECT 1;", .columns = &.{"x"} },
        .{ .script = "ALTER TABLE a ADD COLUMN y DEFAULT 2;", .columns = &.{ "x", "y" } },
        .{ .script = "ALTER TABLE a RENAME COLUMN x TO z;", .columns = &.{ "z", "y" } },
        .{ .script = "ALTER TABLE a DROP COLUMN z;", .columns = &.{"y"} },
    };
    for (changes) |change| {
        storage.script_execute(change.script);
        const rows = storage.query_raw(sql, "", 0, .query, &out).?;
        const header = proto.read_row_set_header(rows, 0).?;
        try testing.expectEqual(change.columns.len, header.count);
        for (change.columns, header.columns[0..header.count]) |name, column| {
            try testing.expectEqualStrings(name, column.name);
        }
    }
    // BEGIN reads, and has no column: it is not run.
    try testing.expect(storage.query_raw("BEGIN", "", 0, .query, &out) == null);
    try testing.expect(!storage.in_transaction());
}

test "statement cache: a write's rows count a kept write's own rows" {
    var storage = try storage_open(
        "CREATE TABLE a (x INTEGER PRIMARY KEY, n INTEGER); INSERT INTO a VALUES (1, 0), (2, 0);",
    );
    defer storage.deinit();

    const update = "UPDATE a SET n = n + 1 WHERE x <= ?1";
    // As many rows as the parameter, two at the most; and between them
    // writes that fail or change none, whose count is not the next one's.
    for ([_]u8{ 1, 0, 2, 5, 1 }) |up_to| {
        const param = [_]u8{ 0x01, up_to } ++ [_]u8{0} ** 7;
        const rows: u32 = @min(up_to, 2);
        var view = Storage.WriteView.init(&storage);
        storage.begin();
        try testing.expect(view.execute_raw(update, &param, 1, rows));
        try testing.expect(!view.execute_raw("INSERT INTO a VALUES (1, 1)", "", 0, 1));
        try testing.expect(!view.execute_raw(update, &param, 1, rows + 1));
        storage.rollback();
    }
    try testing.expectEqual(@as(u32, 2), kept_count(&storage));
}

test "statement cache: closing finalizes every statement kept" {
    // `deinit` asserts that the connection closed, which SQLite refuses
    // while a statement is open.
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    var buffer: [32]u8 = undefined;
    for (0..600) |number| {
        _ = integer(&storage, try std.fmt.bufPrint(&buffer, "SELECT {d}", .{number}));
    }
    try testing.expectEqual(@as(u32, statement_cache.statements_max), kept_count(&storage));
    storage.deinit();
}

/// One row's one value for the parameters, or null when it is refused.
fn value_given(
    storage: *Storage,
    sql: []const u8,
    given: []const proto.Value,
    out: []u8,
) ?proto.Value {
    var params: [256]u8 = undefined;
    var end: usize = 0;
    for (given) |value| end = proto.write_value(&params, end, value).?;
    const rows = storage.query_raw(sql, params[0..end], @intCast(given.len), .query, out) orelse
        return null;
    const header = proto.read_row_set_header(rows, 0).?;
    const count = proto.read_row_count(rows, header.pos).?;
    assert(count.count == 1);
    return proto.read_value(rows, count.pos).?.value;
}

fn expanded_expect(storage: *Storage, sql: []const u8, expected: []const u8) !void {
    const expanded = c.sqlite3_expanded_sql(kept(storage, sql, .handler).?.stmt);
    defer c.sqlite3_free(expanded);

    try testing.expectEqualStrings(expected, std.mem.span(expanded));
}

test "statement cache: every value is cleared after a run" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER);");
    defer storage.deinit();

    const sql = "SELECT count(*) FROM a WHERE x IN (?1, ?2, ?3, ?4, ?5)";
    var out: [256]u8 = undefined;
    _ = value_given(&storage, sql, &.{
        .{ .text = "secret" }, .{ .integer = 7 }, .{ .blob = "secret" }, .{ .float = 0.5 }, .null,
    }, &out).?;
    const after = "SELECT count(*) FROM a WHERE x IN (NULL, NULL, NULL, NULL, NULL)";
    try expanded_expect(&storage, sql, after);

    // The last parameter there can be is cleared as the first is.
    const many = "SELECT ?1 || ?255";
    var params: [1024]u8 = undefined;
    var end = proto.write_value(&params, 0, .{ .text = "secret" }).?;
    for (0..253) |_| end = proto.write_value(&params, end, .null).?;
    end = proto.write_value(&params, end, .{ .text = "secret" }).?;
    try testing.expect(storage.query_raw(many, params[0..end], 255, .query, &out) != null);
    try expanded_expect(&storage, many, "SELECT NULL || NULL");
}

test "statement cache: no run sees a value of the run before it" {
    var storage = try storage_open("CREATE TABLE a (x INTEGER, y INTEGER);");
    defer storage.deinit();

    var out: [256]u8 = undefined;
    const sql = "SELECT coalesce(?1, 'none') || ' ' || coalesce(?2, 'none')";
    const Run = struct { given: []const proto.Value, expected: ?[]const u8 };
    for ([_]Run{
        .{ .given = &.{ .{ .integer = 41 }, .{ .integer = 42 } }, .expected = "41 42" },
        // Fewer than it has, or more: refused, never run with the 42.
        .{ .given = &.{.{ .integer = 1 }}, .expected = null },
        .{ .given = &.{}, .expected = null },
        .{ .given = &.{ .{ .integer = 1 }, .null, .null }, .expected = null },
        // NULL is given, as any value is.
        .{ .given = &.{ .{ .integer = 1 }, .null }, .expected = "1 none" },
        .{ .given = &.{ .null, .{ .text = "a" } }, .expected = "none a" },
        .{ .given = &.{ .null, .null }, .expected = "none none" },
    }) |run| {
        const value = value_given(&storage, sql, run.given, &out);
        if (run.expected) |expected| {
            try testing.expectEqualStrings(expected, value.?.text);
        } else {
            try testing.expect(value == null);
            try testing.expect(std.mem.indexOf(u8, storage.raw_error(), "placeholders") != null);
        }
    }

    // The bytes say two and hold one: refused after the first was bound.
    var params: [32]u8 = undefined;
    const end = proto.write_value(&params, 0, .{ .integer = 9 }).?;
    try testing.expect(storage.query_raw(sql, params[0..end], 2, .query, &out) == null);
    const nulls = value_given(&storage, sql, &.{ .null, .null }, &out).?;
    try testing.expectEqualStrings("none none", nulls.text);

    // A placeholder left out of the SQL's numbers is a parameter too.
    const gap = "SELECT coalesce(?3, 'none')";
    try testing.expect(value_given(&storage, gap, &.{.{ .integer = 5 }}, &out) == null);
    const three: []const proto.Value = &.{ .null, .null, .{ .integer = 5 } };
    try testing.expectEqual(@as(i64, 5), value_given(&storage, gap, three, &out).?.integer);

    // And a write: with one value too few, nothing is written.
    const write = "INSERT INTO a VALUES (?1, ?2)";
    var two = proto.write_value(&params, 0, .{ .integer = 1 }).?;
    const one = two;
    two = proto.write_value(&params, two, .{ .integer = 2 }).?;
    try testing.expect(storage.execute_raw(write, params[0..two], 2));
    try testing.expect(!storage.execute_raw(write, params[0..one], 1));
    try testing.expectEqual(@as(i64, 1), integer(&storage, "SELECT count(*) FROM a"));
}

/// How often SQLite prepared the kept statement again by itself.
fn prepared_again(storage: *Storage, sql: []const u8) c_int {
    const stmt = kept(storage, sql, .handler).?.stmt;
    return c.sqlite3_stmt_status(stmt, c.SQLITE_STMTSTATUS_REPREPARE, 0);
}

// Counts, not times: what another version of SQLite, or a change to how a
// run ends, would make slow in silence. A plan that reads a value is made
// again when that value changes, and a run ends with its values cleared:
// such a statement is prepared again at every run. SQLite 3.53 reads a
// `LIMIT`. 3.54 and 3.55 read a number compared with `=` too, and a page
// that asked for a flag answered a fifth fewer requests: the counts of 0
// say that a version does not (docs/plans/todo.md, "A newer SQLite").
test "statement cache: a flag compared with = is not prepared again at each run" {
    var storage = try storage_open(
        \\CREATE TABLE a (id INTEGER PRIMARY KEY, flag INTEGER, b INTEGER, name TEXT);
        \\CREATE TABLE b (id INTEGER PRIMARY KEY, flag INTEGER);
        \\INSERT INTO a VALUES (1, 1, 1, 'x'), (2, 0, 1, 'x');
        \\INSERT INTO b VALUES (1, 1);
    );
    defer storage.deinit();

    const Case = struct {
        sql: []const u8,
        /// Given in turn, a hundred runs.
        turns: []const []const proto.Value,
        expected: c_int,
    };
    const zero: []const proto.Value = &.{.{ .integer = 0 }};
    const one: []const proto.Value = &.{.{ .integer = 1 }};
    const two: []const proto.Value = &.{.{ .integer = 2 }};
    const one_text: []const proto.Value = &.{ .{ .integer = 1 }, .{ .text = "x" } };
    const flag = "FROM a WHERE flag = ?1 ORDER BY id";
    for ([_]Case{
        .{ .sql = "SELECT id " ++ flag, .turns = &.{one}, .expected = 0 },
        .{ .sql = "SELECT b " ++ flag, .turns = &.{ one, zero }, .expected = 0 },
        .{ .sql = "SELECT flag " ++ flag, .turns = &.{two}, .expected = 0 },
        .{ .sql = "SELECT a.id " ++ flag, .turns = &.{ one, two }, .expected = 0 },
        .{
            .sql = "SELECT a.id FROM a JOIN b ON b.id = a.b WHERE b.flag = ?1",
            .turns = &.{one},
            .expected = 0,
        },
        .{
            .sql = "SELECT id FROM a WHERE flag = ?1 AND name = ?2 ORDER BY id",
            .turns = &.{one_text},
            .expected = 0,
        },
        // A build refuses these in a list (`LIMIT` is a written number).
        .{ .sql = "SELECT id FROM a ORDER BY id LIMIT ?1", .turns = &.{one}, .expected = 100 },
        .{ .sql = "SELECT b FROM a ORDER BY id LIMIT ?1", .turns = &.{two}, .expected = 100 },
    }) |case| {
        for (0..100) |run| {
            const given = case.turns[run % case.turns.len];
            var params: [64]u8 = undefined;
            var end: usize = 0;
            for (given) |value| end = proto.write_value(&params, end, value).?;
            var out: [256]u8 = undefined;
            const count: u8 = @intCast(given.len);
            const rows = storage.query_raw(case.sql, params[0..end], count, .query_all, &out);
            try testing.expect(rows != null);
        }
        errdefer std.debug.print("{s}\n", .{case.sql});
        try testing.expectEqual(case.expected, prepared_again(&storage, case.sql));
    }
}
