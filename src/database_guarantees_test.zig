//! Tests of promises about the database (`database_guarantees.zig`) that
//! no other file's subject is: SQLite and the storage over it, with no
//! server. Some say what is wrong today and where it is written down as
//! missing; each of those is turned round by the change that repairs it.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;
const testing = std.testing;

const migrations = @import("dte/migrations.zig");
const proto = @import("dte/protocol.zig");
const storage_module = @import("dte/storage.zig");
const c = @import("dte/sqlite.zig").c;

const Storage = storage_module.SqliteStorage;
const Value = proto.Value;

fn opened(path: [*:0]const u8, script: [*:0]const u8) !Storage {
    var storage = try Storage.init(path, null);
    storage.script_execute(script);
    return storage;
}

/// Values as a sidecar sends them.
const Params = struct {
    bytes: [8 * 1024]u8 = undefined,
    size: usize = 0,
    count: u8 = 0,

    fn init(values: []const Value) Params {
        var params: Params = .{};
        for (values) |value| {
            params.size = proto.write_value(&params.bytes, params.size, value).?;
            params.count += 1;
        }
        return params;
    }
};

/// One write as a sidecar's handle asks for it.
fn write(storage: *Storage, sql: []const u8, values: []const Value, rows: ?u32) bool {
    const params = Params.init(values);
    var view = Storage.WriteView.init(storage);
    return view.execute_raw(sql, params.bytes[0..params.size], params.count, rows);
}

/// Every value the query gives, row after row, as a sidecar's handler is
/// given them; false when the query failed.
fn expect_read(
    storage: *Storage,
    sql: []const u8,
    given: []const Value,
    expected: []const Value,
) !void {
    const params = Params.init(given);
    var buffer: [32 * 1024]u8 = undefined;
    const rows = storage.query_raw(
        sql,
        params.bytes[0..params.size],
        params.count,
        .query_all,
        &buffer,
    ) orelse return error.QueryFailed;
    const header = proto.read_row_set_header(rows, 0).?;
    const count = proto.read_row_count(rows, header.pos).?;
    try testing.expectEqual(expected.len, count.count * header.count);
    var position = count.pos;
    for (expected, 0..) |value, index| {
        errdefer std.debug.print("value {d} of {s}\n", .{ index, sql });
        const read = proto.read_value(rows, position).?;
        try testing.expectEqualDeep(value, read.value);
        position = read.pos;
    }
    try testing.expectEqual(rows.len, position);
}

fn integers(comptime values: []const i64) [values.len]Value {
    var out: [values.len]Value = undefined;
    for (&out, values) |*value, integer| value.* = .{ .integer = integer };
    return out;
}

fn texts(comptime values: []const []const u8) [values.len]Value {
    var out: [values.len]Value = undefined;
    for (&out, values) |*value, text| value.* = .{ .text = text };
    return out;
}

/// A database file of one test.
const File = struct {
    tmp: testing.TmpDir,
    buffer: [128]u8 = undefined,
    path: [:0]const u8 = undefined,

    fn init(file: *File) !void {
        file.* = .{ .tmp = testing.tmpDir(.{}) };
        file.path = try std.fmt.bufPrintZ(&file.buffer, ".zig-cache/tmp/{s}/app.db", .{
            file.tmp.sub_path,
        });
    }

    fn deinit(file: *File) void {
        file.tmp.cleanup();
    }
};

const entries = "CREATE TABLE entry (id INTEGER PRIMARY KEY, name TEXT NOT NULL);";

// =====================================================================
// 3 and 5. A save is whole, and stays
// =====================================================================

/// More than SQLite keeps in memory (2 MB): what the save has written is
/// in the database's files before it is finished.
const write_large = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n " ++
    "WHERE i < 4000) INSERT INTO entry SELECT i, hex(zeroblob(1000)) FROM n;";
const write_small = "INSERT INTO entry VALUES (5000, 'last');";

const Killed = enum { between_writes, after_commit };

/// A process that is killed, by itself, where `killed` says. Nothing of
/// it runs after that, as nothing of a killed server does.
fn process_killed(path: [:0]const u8, killed: Killed) !void {
    const child = try posix.fork();
    if (child == 0) {
        save_and_die(path, killed) catch {};
        posix.exit(1);
    }
    const ended = posix.waitpid(child, 0);
    try testing.expect(posix.W.IFSIGNALED(ended.status));
    try testing.expectEqual(@as(u32, posix.SIG.KILL), posix.W.TERMSIG(ended.status));
}

fn save_and_die(path: [:0]const u8, killed: Killed) !void {
    var storage = try Storage.init(path, null);
    storage.begin();
    if (!write(&storage, write_large, &.{}, 4000)) return error.WriteFailed;
    if (killed == .after_commit) {
        if (!write(&storage, write_small, &.{}, 1)) return error.WriteFailed;
        storage.commit();
    }
    try posix.kill(std.c.getpid(), posix.SIG.KILL);
}

fn expect_after_kill(killed: Killed, rows: i64) !void {
    var file: File = undefined;
    try file.init();
    defer file.deinit();

    var made = try opened(file.path, entries);
    made.deinit();
    try process_killed(file.path, killed);
    // The writes were on their way to the file.
    const log = try file.tmp.dir.statFile("app.db-wal");
    try testing.expect(log.size > 1024 * 1024);

    var storage = try Storage.init(file.path, null);
    defer storage.deinit();

    try expect_read(&storage, "SELECT count(*) AS n FROM entry", &.{}, &.{.{ .integer = rows }});
}

test "guarantees: a process killed between two writes of a save leaves neither" {
    try expect_after_kill(.between_writes, 0);
}

test "guarantees: a save that was committed is there when its process is killed" {
    try expect_after_kill(.after_commit, 4001);
}

// =====================================================================
// 7. The true cause
// =====================================================================

/// A write that did not run, and what kind of failure it was; a mistake
/// of the application's beside it is told as its own.
fn expect_write_fault(storage: *Storage, sql: []const u8, fault: proto.SqlFault) !void {
    storage.begin();
    try testing.expect(!write(storage, sql, &.{}, null));
    try testing.expectEqual(fault, storage.raw_fault);
    storage.rollback();
}

const write_null = "INSERT INTO entry VALUES (1, NULL);";

test "guarantees: a write the full disk refuses is the disk's, not the application's" {
    var storage = try opened(":memory:", entries);
    defer storage.deinit();

    // A database that may not grow past this is a disk that is full.
    storage.script_execute_framework("PRAGMA max_page_count = 40;");
    try expect_write_fault(&storage, write_large, .disk_full);
    const words = "database or disk is full, in write 1: " ++ write_large;
    try testing.expectEqualStrings(words, storage.write_failure());
    try expect_write_fault(&storage, write_null, .constraint);
}

test "guarantees: a damaged file is the database's fault, in a query and in a write" {
    var file: File = undefined;
    try file.init();
    defer file.deinit();

    var made = try opened(file.path, entries ++ write_large);
    made.deinit();
    {
        // Every page but the first, which holds the schema.
        const database = try file.tmp.dir.openFile("app.db", .{ .mode = .read_write });
        defer database.close();

        const page_size = 4096;
        const pages = @divExact(try database.getEndPos(), page_size);
        try testing.expect(pages > 100);
        const damage: [page_size]u8 = @splat(0xff);
        for (1..pages) |page| try database.pwriteAll(&damage, page * page_size);
    }
    var storage = try Storage.init(file.path, null);
    defer storage.deinit();

    const list = "SELECT id FROM entry ORDER BY id LIMIT 10";
    try testing.expectError(error.QueryFailed, expect_read(&storage, list, &.{}, &.{}));
    try testing.expectEqual(proto.SqlFault.database, storage.raw_fault);
    try testing.expectStringStartsWith(storage.raw_error(), "database disk image is malformed");
    try expect_write_fault(&storage, write_small, .database);
    // The same connection tells a mistake of the application's.
    try expect_write_fault(&storage, "INSERT INTO entries VALUES (1);", .sql);
}

// =====================================================================
// 8. One moment
// =====================================================================

test "guarantees: another program's save does not fall between two queries of one handler" {
    var file: File = undefined;
    try file.init();
    defer file.deinit();

    var storage = try opened(file.path, entries ++ "INSERT INTO entry VALUES (1, 'a');");
    defer storage.deinit();

    const count = "SELECT count(*) AS n FROM entry";
    try expect_read(&storage, count, &.{}, &integers(&.{1}));
    var other: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(file.path.ptr, &other));
    defer _ = c.sqlite3_close(other);

    const add = "INSERT INTO entry VALUES (2, 'b');";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(other, add, null, null, null));
    // The total said one, and the list has one: the two are of one
    // state of the database, held from the first to the tick
    // (`Storage.reads_hold`).
    const list = "SELECT id FROM entry ORDER BY id LIMIT 10";
    try expect_read(&storage, list, &.{}, &integers(&.{1}));
    // Beside it: the save is not kept from the handlers after the tick.
    storage.changes_check();
    try expect_read(&storage, list, &.{}, &integers(&.{ 1, 2 }));
    try expect_read(&storage, count, &.{}, &integers(&.{2}));
}

// =====================================================================
// 10 and 12. Reads
// =====================================================================

test "guarantees: a query that writes is refused by the server, in every form, a worker's too" {
    var storage = try opened(":memory:", entries ++ "INSERT INTO entry VALUES (1, 'a');");
    defer storage.deinit();

    const forms = [_][]const u8{
        "INSERT INTO entry VALUES (2, 'b')",
        "INSERT INTO entry VALUES (2, 'b') RETURNING id",
        "REPLACE INTO entry VALUES (1, 'b') RETURNING id",
        "WITH x AS (SELECT 2 AS id) INSERT INTO entry SELECT id, 'b' FROM x RETURNING id",
        "UPDATE entry SET name = 'b' RETURNING id",
        "DELETE FROM entry",
        "DELETE FROM entry WHERE id = 1 RETURNING id, name",
    };
    var out: [1024]u8 = undefined;
    for (forms) |sql| {
        errdefer std.debug.print("{s}\n", .{sql});
        for ([_]proto.QueryMode{ .query, .query_all }) |mode| {
            try testing.expectEqual(null, storage.query_raw(sql, &.{}, 0, mode, &out));
            try testing.expectEqual(null, storage.query_raw_worker(sql, &.{}, 0, mode, &out));
        }
        try expect_read(&storage, "SELECT id, name FROM entry", &.{}, &.{
            .{ .integer = 1 }, .{ .text = "a" },
        });
    }
}

test "guarantees: a Zig query for one row gives the first of two" {
    const two = "INSERT INTO entry VALUES (1, 'a'), (2, 'b');";
    var storage = try opened(":memory:", entries ++ two);
    defer storage.deinit();

    const Row = struct { id: i64 };
    const row = storage.query(Row, "SELECT id FROM entry ORDER BY id;", .{}).?;
    try testing.expectEqual(@as(i64, 1), row.id);
}

// =====================================================================
// 14, 15 and 16. The same answer each time, and on every machine
// =====================================================================

test "guarantees: total_changes and last_insert_rowid are answered to a handler" {
    var storage = try opened(":memory:", entries);
    defer storage.deinit();

    const sql = "SELECT total_changes() AS changes, last_insert_rowid() AS id";
    try expect_read(&storage, sql, &.{}, &integers(&.{ 0, 0 }));
    storage.begin();
    try testing.expect(write(&storage, "INSERT INTO entry VALUES (7, 'a');", &.{}, 1));
    storage.commit();
    // The same request, given another answer by what ran before it.
    try expect_read(&storage, sql, &.{}, &integers(&.{ 1, 7 }));
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn tzset() void;
extern "c" fn setlocale(category: c_int, locale: ?[*:0]const u8) ?[*:0]const u8;

test "guarantees: SQL may ask for the machine's time zone" {
    var storage = try opened(":memory:", entries);
    defer storage.deinit();

    defer {
        _ = unsetenv("TZ");
        tzset();
    }

    const sql = "SELECT datetime(?1, 'unixepoch', 'localtime') AS at";
    const zones = [_]struct { [*:0]const u8, []const u8 }{
        .{ "AAA-5", "1970-01-01 05:00:00" },
        .{ "BBB+3", "1969-12-31 21:00:00" },
    };
    for (zones) |zone| {
        try testing.expectEqual(@as(c_int, 0), setenv("TZ", zone[0], 1));
        tzset();
        try expect_read(&storage, sql, &integers(&.{0}), &.{.{ .text = zone[1] }});
    }
}

test "guarantees: case and order of text are the same in every language" {
    // The categories' numbers are the C library's own.
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const all = 6;
    defer assert(setlocale(all, "C") != null);

    // A machine has some of these, and one that it has not is no change.
    // Turkish has another capital of `i`, and Swedish sorts `ä` last.
    const languages = [_][*:0]const u8{ "C", "C.UTF-8", "tr_TR.UTF-8", "sv_SE.UTF-8" };
    for (languages) |language| {
        _ = setlocale(all, language);
        var storage = try opened(":memory:", entries ++
            "INSERT INTO entry VALUES (1, 'b'), (2, 'ä'), (3, 'B'), (4, 'a'), (5, 'z');");
        defer storage.deinit();

        const forms = "SELECT upper('iä') AS up, lower('IÄ') AS low, " ++
            "'I' LIKE 'i' AS i, 'Ä' LIKE 'ä' AS a, printf('%.1f', 0.5) AS half";
        try expect_read(&storage, forms, &.{}, &.{
            .{ .text = "Iä" }, .{ .text = "iÄ" }, .{ .integer = 1 }, .{ .integer = 0 },
            .{ .text = "0.5" },
        });
        const order = "SELECT name FROM entry ORDER BY name LIMIT 10";
        try expect_read(&storage, order, &.{}, &texts(&.{ "B", "a", "b", "z", "ä" }));
    }
}

test "guarantees: rows of mixed values sort in one order, text by its bytes" {
    var storage = try opened(":memory:", "CREATE TABLE mixed (value);");
    defer storage.deinit();

    // In order. The last two texts are the other way round in UTF-16.
    const sorted = [_]Value{
        .{ .null = {} },               .{ .float = -std.math.inf(f64) },
        .{ .integer = -2 },            .{ .float = -1.5 },
        .{ .integer = 0 },             .{ .float = 0.5 },
        .{ .integer = 10 },            .{ .integer = std.math.maxInt(i64) },
        .{ .float = 1e300 },           .{ .text = "" },
        .{ .text = "10" },             .{ .text = "9" },
        .{ .text = "Z" },              .{ .text = "a" },
        .{ .text = "a\x00b" },         .{ .text = "ab" },
        .{ .text = "\u{e9}" },         .{ .text = "\u{fffd}" },
        .{ .text = "\u{10000}" },      .{ .blob = "" },
        .{ .blob = &.{0} },            .{ .blob = &.{ 0, 1 } },
        .{ .blob = &.{ 0xff, 0xff } },
    };
    storage.begin();
    // Written in another order: 7 and 23 have no divisor in common.
    comptime assert(sorted.len == 23);
    for (0..sorted.len) |index| {
        const value = sorted[(index * 7 + 5) % sorted.len];
        try testing.expect(write(&storage, "INSERT INTO mixed VALUES (?1);", &.{value}, 1));
    }
    storage.commit();
    const up = "SELECT value FROM mixed ORDER BY value LIMIT 50";
    try expect_read(&storage, up, &.{}, &sorted);
    // An index gives the order that a sort does.
    storage.script_execute("CREATE INDEX mixed_value ON mixed (value);");
    try expect_read(&storage, up, &.{}, &sorted);
    // Compared as they are sorted: a text is never a number.
    const texts_after = "SELECT value FROM mixed WHERE value > ?1 AND value < 'Z' ORDER BY value";
    try expect_read(&storage, texts_after, &texts(&.{"10"}), &texts(&.{"9"}));
}

test "guarantees: a column with NOCASE sorts without case" {
    var storage = try opened(":memory:", "CREATE TABLE tag (name TEXT COLLATE NOCASE);" ++
        "INSERT INTO tag VALUES ('b'), ('C'), ('a');");
    defer storage.deinit();

    const sql = "SELECT name FROM tag ORDER BY name LIMIT 10";
    try expect_read(&storage, sql, &.{}, &texts(&.{ "a", "b", "C" }));
}

// =====================================================================
// 18 and 20. What is written is what is read
// =====================================================================

test "guarantees: every value read is the value written, at its extremes" {
    var storage = try opened(":memory:", "CREATE TABLE kept (id INTEGER PRIMARY KEY, value);");
    defer storage.deinit();

    const every_byte = comptime blk: {
        var bytes: [256]u8 = undefined;
        for (&bytes, 0..) |*byte, index| byte.* = index;
        break :blk bytes;
    };
    const values = [_]Value{
        .{ .integer = std.math.minInt(i64) },     .{ .integer = std.math.maxInt(i64) },
        .{ .integer = (1 << 53) + 1 },            .{ .integer = 0 },
        .{ .integer = -1 },                       .{ .float = 0.1 },
        .{ .float = -3.0 },                       .{ .float = std.math.floatMax(f64) },
        .{ .float = std.math.floatTrueMin(f64) }, .{ .float = std.math.inf(f64) },
        .{ .text = "" },                          .{ .text = "a\x00b" },
        .{ .text = "\x00" },                      .{ .text = "12" },
        .{ .text = " \r\n\t" },                   .{ .text = "\u{feff}e\u{301}\u{10ffff}" },
        .{ .blob = "" },                          .{ .blob = &every_byte },
        .{ .blob = "text" },                      .{ .null = {} },
    };
    storage.begin();
    for (values) |value| {
        const sql = "INSERT INTO kept (value) VALUES (?1);";
        try testing.expect(write(&storage, sql, &.{value}, 1));
    }
    storage.commit();
    try expect_read(&storage, "SELECT value FROM kept ORDER BY id LIMIT 50", &.{}, &values);
    // Each is found by itself, where equality is not told by `=` alone.
    for (values, 1..) |value, id| {
        const sql = "SELECT id FROM kept WHERE value IS ?1";
        try expect_read(&storage, sql, &.{value}, &.{.{ .integer = @intCast(id) }});
    }
}

test "guarantees: text that is not UTF-8 leaves the server as it is" {
    const script = entries ++ "INSERT INTO entry VALUES (1, CAST(x'61ff62' AS TEXT));";
    var storage = try opened(":memory:", script);
    defer storage.deinit();

    try expect_read(&storage, "SELECT name FROM entry", &.{}, &texts(&.{"a\xffb"}));
}

test "guarantees: a value made to look like SQL is stored as text, and runs nothing" {
    var storage = try opened(":memory:", entries ++ "INSERT INTO entry VALUES (1, 'secret');");
    defer storage.deinit();

    const hostile = [_][]const u8{
        "x'); DROP TABLE entry; --",
        "' OR '1'='1",
        "x' || (SELECT group_concat(name) FROM entry) || '",
        "\"; DELETE FROM entry; --",
        "?1",
        "\x00'; DELETE FROM entry; --",
    };
    storage.begin();
    for (hostile, 2..) |text, id| {
        try testing.expect(write(&storage, "INSERT INTO entry VALUES (?1, ?2);", &.{
            .{ .integer = @intCast(id) }, .{ .text = text },
        }, 1));
    }
    storage.commit();
    for (hostile, 2..) |text, id| {
        const sql = "SELECT id, name FROM entry WHERE name = ?1";
        try expect_read(&storage, sql, &.{.{ .text = text }}, &.{
            .{ .integer = @intCast(id) }, .{ .text = text },
        });
    }
    const all = "SELECT count(*) AS n FROM entry";
    try expect_read(&storage, all, &.{}, &.{.{ .integer = 1 + hostile.len }});
}

// =====================================================================
// 22, 23 and 24. Writes
// =====================================================================

test "guarantees: a write that sets the value a row has already counts the row" {
    const three = "INSERT INTO entry VALUES (1, 'a'), (2, 'a'), (3, 'b');";
    var storage = try opened(":memory:", entries ++ three);
    defer storage.deinit();

    storage.begin();
    const same = "UPDATE entry SET name = 'a' WHERE id = ?1;";
    try testing.expect(write(&storage, same, &integers(&.{1}), 1));
    try testing.expect(write(&storage, same, &integers(&.{9}), 0));
    try testing.expect(!write(&storage, same, &integers(&.{9}), 1));
    try testing.expect(write(&storage, "UPDATE entry SET name = 'a';", &.{}, 3));
    try testing.expect(write(&storage, "DELETE FROM entry WHERE name = 'a' AND id > 1;", &.{}, 2));
    storage.commit();
}

test "guarantees: ON CONFLICT REPLACE in the tables replaces a row, and one row is counted" {
    const script = "CREATE TABLE tag (id INTEGER PRIMARY KEY, " ++
        "name TEXT UNIQUE ON CONFLICT REPLACE, note TEXT);" ++
        "INSERT INTO tag VALUES (1, 'a', 'kept for years');";
    var storage = try opened(":memory:", script);
    defer storage.deinit();

    storage.begin();
    const sql = "INSERT INTO tag (id, name) VALUES (2, 'a');";
    try testing.expect(write(&storage, sql, &.{}, 1));
    storage.commit();
    try expect_read(&storage, "SELECT id, note FROM tag", &.{}, &.{
        .{ .integer = 2 }, .{ .null = {} },
    });
}

test "guarantees: a NOT NULL broken by a write is refused, and its column named" {
    var storage = try opened(":memory:", entries ++ "INSERT INTO entry VALUES (1, 'a');");
    defer storage.deinit();

    const forms = [_][]const u8{
        "INSERT INTO entry VALUES (2, ?1);",
        "INSERT INTO entry (id) SELECT 2 WHERE ?1 IS NULL;",
        "UPDATE entry SET name = ?1;",
    };
    storage.begin();
    for (forms) |sql| {
        try testing.expect(!write(&storage, sql, &.{.{ .null = {} }}, null));
        var words: [256]u8 = undefined;
        const said = "NOT NULL constraint failed: entry.name, in write 1: {s}";
        const expected = try std.fmt.bufPrint(&words, said, .{sql});
        try testing.expectEqualStrings(expected, storage.write_failure());
    }
    storage.commit();
    try expect_read(&storage, "SELECT name FROM entry", &.{}, &texts(&.{"a"}));
}

test "guarantees: a broken REFERENCES is refused with no name" {
    const script = entries ++ "CREATE TABLE line (entry INTEGER REFERENCES entry (id));";
    var storage = try opened(":memory:", script);
    defer storage.deinit();

    storage.begin();
    try testing.expect(!write(&storage, "INSERT INTO line VALUES (7);", &.{}, null));
    storage.rollback();
    try testing.expectEqualStrings(
        "FOREIGN KEY constraint failed, in write 1: INSERT INTO line VALUES (7);",
        storage.write_failure(),
    );
}

// =====================================================================
// 25 and 26. What a handler's statement may be
// =====================================================================

test "guarantees: no statement of a handler begins, ends or divides its save" {
    var storage = try opened(":memory:", entries);
    defer storage.deinit();

    const words = [_][]const u8{
        "BEGIN",                       "BEGIN IMMEDIATE", "COMMIT",
        "END TRANSACTION",             "ROLLBACK",        "SAVEPOINT half",
        "ROLLBACK TO half",            "RELEASE half",    "commit;",
        "/* a note */ COMMIT -- done", "",
    };
    var out: [1024]u8 = undefined;
    storage.begin();
    try testing.expect(write(&storage, "INSERT INTO entry VALUES (1, 'a');", &.{}, 1));
    for (words[0 .. words.len - 1]) |sql| {
        errdefer std.debug.print("{s}\n", .{sql});
        try testing.expect(!write(&storage, sql, &.{}, null));
        try testing.expectEqual(null, storage.query_raw(sql, &.{}, 0, .query_all, &out));
        try testing.expectEqual(null, storage.query_raw_worker(sql, &.{}, 0, .query, &out));
        try testing.expect(storage.in_transaction());
    }
    // Still one save: what undoes it undoes the write before the words.
    storage.rollback();
    try expect_read(&storage, "SELECT count(*) AS n FROM entry", &.{}, &integers(&.{0}));
    // Nor does one begin where none is open.
    for (words[0 .. words.len - 1]) |sql| {
        try testing.expectEqual(null, storage.query_raw(sql, &.{}, 0, .query_all, &out));
        try testing.expect(!storage.in_transaction());
    }
}

test "guarantees: a statement given too few or too many values is refused by the server" {
    var storage = try opened(":memory:", entries);
    defer storage.deinit();

    const insert = "INSERT INTO entry VALUES (?1, coalesce(?2, 'none'));";
    const select = "SELECT id FROM entry WHERE id = ?1 OR name = ?2";
    const given = [_]Value{ .{ .integer = 1 }, .{ .text = "a" }, .{ .text = "b" } };
    var out: [1024]u8 = undefined;
    storage.begin();
    for ([_]usize{ 0, 1, 3 }) |count| {
        errdefer std.debug.print("{d} values\n", .{count});
        try testing.expect(!write(&storage, insert, given[0..count], null));
        const params = Params.init(given[0..count]);
        const bytes = params.bytes[0..params.size];
        try testing.expectEqual(null, storage.query_raw(select, bytes, params.count, .query, &out));
    }
    try testing.expect(write(&storage, insert, given[0..2], 1));
    storage.commit();
    try expect_read(&storage, select, given[0..2], &integers(&.{1}));
}

// =====================================================================
// 29. A migration is whole
// =====================================================================

/// Where `commit_refuse` is set from: a step of the migration under way.
threadlocal var migrating: ?*c.sqlite3 = null;

fn commit_refuse_next(point: migrations.Stop) void {
    if (point != .recorded) return;
    _ = c.sqlite3_commit_hook(migrating.?, commit_refuse, null);
}

/// SQLite asks this before it finishes a COMMIT: not zero, and the
/// COMMIT returns an error. The first is refused, and any after it is
/// not: what is kept then is kept by the server's mistake.
fn commit_refuse(_: ?*anyopaque) callconv(.c) c_int {
    commits_asked += 1;
    return @intFromBool(commits_asked == 1);
}

threadlocal var commits_asked: u32 = 0;

test "guarantees: a migration whose COMMIT returns an error is refused, and nothing of it is kept" {
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
    defer _ = c.sqlite3_close(db);

    const schema = comptime migrations.test_schema(entries);
    migrating = db;
    commits_asked = 0;
    migrations.test_stop = commit_refuse_next;
    const refusal = migrations.migrate(db.?, &schema, &.{});
    migrations.test_stop = null;
    migrating = null;
    try testing.expect(refusal != null);
    try testing.expect(refusal.?.reason == .failed);
    try testing.expectEqual(@as(?u16, 1), refusal.?.applying);
    try testing.expect(c.sqlite3_get_autocommit(db) != 0);
    try testing.expect(migrations.state_read(db.?, &schema) == .new);

    // The next start, on a database that takes it.
    _ = c.sqlite3_commit_hook(db, null, null);
    try testing.expectEqual(null, migrations.migrate(db.?, &schema, &.{}));
    try testing.expect(migrations.state_read(db.?, &schema) == .applied);
}

// =====================================================================
// 33. The tables a statement writes
// =====================================================================

test "guarantees: a key that is changed or taken away writes the tables that name it" {
    var storage = try opened(":memory:", entries ++
        \\CREATE TABLE line (entry INTEGER REFERENCES entry (id) ON UPDATE CASCADE);
        \\CREATE TABLE note (entry INTEGER REFERENCES entry (id) ON DELETE SET NULL);
        \\CREATE TABLE mark (entry INTEGER DEFAULT 1 REFERENCES entry (id) ON DELETE SET DEFAULT);
        \\INSERT INTO entry VALUES (1, 'a'), (2, 'b'), (3, 'c');
        \\INSERT INTO line VALUES (2);
        \\INSERT INTO note VALUES (3);
        \\INSERT INTO mark VALUES (3);
    );
    defer storage.deinit();

    const names = &storage.table_names;
    storage.begin();
    try testing.expect(write(&storage, "UPDATE entry SET id = 20 WHERE id = 2;", &.{}, 1));
    storage.commit();
    try expect_read(&storage, "SELECT entry FROM line", &.{}, &integers(&.{20}));
    const updated = storage.commits.counter;
    try testing.expectEqual(updated, storage.commits.written_at[@ctz(names.bit("line"))]);

    storage.begin();
    try testing.expect(write(&storage, "DELETE FROM entry WHERE id = 3;", &.{}, 1));
    storage.commit();
    try expect_read(&storage, "SELECT entry FROM note", &.{}, &.{.{ .null = {} }});
    try expect_read(&storage, "SELECT entry FROM mark", &.{}, &integers(&.{1}));
    const deleted = storage.commits.counter;
    try testing.expect(deleted > updated);
    for ([_][]const u8{ "entry", "note", "mark" }) |name| {
        try testing.expectEqual(deleted, storage.commits.written_at[@ctz(names.bit(name))]);
    }
}

test "guarantees: a counter SQLite keeps moves with no write of its table" {
    const script = "CREATE TABLE tag (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT);" ++
        "INSERT INTO tag (name) VALUES ('a');";
    var storage = try opened(":memory:", script);
    defer storage.deinit();

    // What the script wrote is marked at the next tick.
    storage.changes_check();
    const sql = "SELECT seq FROM sqlite_sequence";
    _ = storage.tables_read_take();
    try expect_read(&storage, sql, &.{}, &integers(&.{1}));
    const read = storage.tables_read_take();
    try testing.expectEqual(storage.table_names.bit("sqlite_sequence"), read);
    const before = storage.commits.written_at[@ctz(read)];
    storage.begin();
    try testing.expect(write(&storage, "INSERT INTO tag (name) VALUES ('b');", &.{}, 1));
    storage.commit();
    try expect_read(&storage, sql, &.{}, &integers(&.{2}));
    try testing.expectEqual(before, storage.commits.written_at[@ctz(read)]);
}
