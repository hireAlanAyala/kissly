//! Tests of `migrations.migrate_kept`: a new database made as it was
//! after one migration, rows of before put in, and the later migrations
//! applied to them. The file of rows is a person's to edit: what it may
//! hold, what it may not, and that a file refused leaves no row.

const std = @import("std");
const testing = std.testing;

const migrations = @import("migrations.zig");
const sqlite = @import("sqlite.zig");
const stdx = @import("stdx");
const c = sqlite.c;

const Storage = @import("storage.zig").SqliteStorageType(null);

const bookings_1 =
    \\CREATE TABLE people (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE);
    \\CREATE TABLE bookings (
    \\  id TEXT PRIMARY KEY CHECK (length(id) = 3),
    \\  person INTEGER NOT NULL REFERENCES people(id),
    \\  paid_cents INTEGER NOT NULL CHECK (paid_cents >= 0),
    \\  made_at INTEGER NOT NULL DEFAULT (unixepoch()),
    \\  note TEXT
    \\);
    \\CREATE TABLE seen (booking TEXT NOT NULL, times INTEGER NOT NULL);
    \\CREATE TABLE draws (id INTEGER PRIMARY KEY, drawn INTEGER NOT NULL DEFAULT (random()));
    \\CREATE TABLE tagged (id INTEGER PRIMARY KEY, tags TEXT NOT NULL DEFAULT (lower('NONE')));
    \\CREATE TRIGGER booking_seen AFTER INSERT ON bookings BEGIN
    \\  INSERT INTO seen VALUES (new.id, 1);
    \\END;
    \\
;
const bookings_2 = "ALTER TABLE bookings ADD COLUMN terms INTEGER NOT NULL DEFAULT 1;\n";
const bookings_3 = "CREATE UNIQUE INDEX bookings_paid ON bookings (paid_cents);\n";

const schema: migrations.Schema = schema: {
    @setEvalBranchQuota(1_000_000);
    const files = [_]migrations.Migration{
        .{ .number = 1, .name = "0001_initial.sql", .sql = bookings_1, .digest = 0 },
        .{ .number = 2, .name = "0002_terms.sql", .sql = bookings_2, .digest = 0 },
        .{ .number = 3, .name = "0003_one_price.sql", .sql = bookings_3, .digest = 0 },
    };
    var list = files;
    for (&list) |*migration| migration.digest = migrations.digest_of(migration.sql);
    const final = list;
    // Not read here: a database with kept rows is made by its migrations.
    const sql = bookings_1 ++ bookings_2 ++ bookings_3;
    break :schema .{ .sql = sql, .digest = migrations.digest_of(sql), .migrations = &final };
};

const ann = "INSERT INTO people (rowid, id, email) VALUES (1, 1, 'ann@example.com');\n";
const january = ann ++
    "INSERT INTO bookings (rowid, id, person, paid_cents, made_at, note) VALUES " ++
    "(1, 'b01', 1, 8000, 1772323200000, NULL);\n";

fn open() !Storage {
    var storage = try Storage.open(":memory:");
    errdefer storage.deinit();

    try testing.expect(migrations.settings_set(storage.db) == null);
    return storage;
}

fn load(storage: *Storage, number: u16, sql: []const u8) ?migrations.KeptRefusal {
    return migrations.migrate_kept(storage.db, &schema, &.{}, &.{ .number = number, .sql = sql });
}

/// The first column of every row, one after the other with `|`.
fn query(storage: *Storage, buffer: []u8, sql: [:0]const u8) ![]const u8 {
    var stmt: ?*c.sqlite3_stmt = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(storage.db, sql, -1, &stmt, null));
    defer _ = c.sqlite3_finalize(stmt);

    var out = std.io.fixedBufferStream(buffer);
    var first = true;
    while (c.sqlite3_step(stmt) == c.SQLITE_ROW) : (first = false) {
        if (!first) try out.writer().writeByte('|');
        const cell: ?[*:0]const u8 = c.sqlite3_column_text(stmt, 0);
        try out.writer().writeAll(if (cell) |value| std.mem.span(value) else "NULL");
    }
    return out.getWritten();
}

fn expect(storage: *Storage, wanted: []const u8, sql: [:0]const u8) !void {
    var buffer: [1024]u8 = undefined;
    try testing.expectEqualStrings(wanted, try query(storage, &buffer, sql));
}

test "kept rows: rows of a migration meet every later one, and the database is the server's" {
    var storage = try open();
    defer storage.deinit();

    try testing.expect(load(&storage, 1, january) == null);
    // Migration 2 ran on Ann's row: its default is hers.
    try expect(&storage, "b01", "SELECT id FROM bookings WHERE terms = 1 AND rowid = 1;");
    try expect(&storage, "3", "SELECT count(*) FROM framework_migrations;");
    // No trigger ran: the file holds what the triggers of its day wrote.
    try expect(&storage, "0", "SELECT count(*) FROM seen;");
    // What a start reads of it: nothing is missing, nothing was changed.
    try testing.expect(migrations.check(storage.db, &schema) == null);
    try testing.expect(migrations.migrate(storage.db, &schema, &.{}) == null);
    storage.ready();
    // And the triggers run again for the server.
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(storage.db, null, null));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(storage.db, "INSERT INTO bookings " ++
        "(id, person, paid_cents) VALUES ('b02', 1, 1);", null, null, null));
    try expect(&storage, "b02", "SELECT booking FROM seen;");
}

test "kept rows: of the newest migration, and of one in the middle" {
    for ([_]u16{ 2, 3 }) |number| {
        var storage = try open();
        defer storage.deinit();

        const rows = ann ++ "INSERT INTO bookings (id, person, paid_cents, made_at, terms) " ++
            "VALUES ('b01', 1, 8000, 5, 2), ('b02', 1, 9000, 6, 1);\n";
        try testing.expect(load(&storage, number, rows) == null);
        try expect(&storage, "b01|b02", "SELECT id FROM bookings ORDER BY id;");
        try expect(&storage, "3", "SELECT count(*) FROM framework_migrations;");
    }
}

test "kept rows: every value SQLite can hold may be written" {
    var storage = try open();
    defer storage.deinit();

    const rows = "-- Kept in January.\n" ++ ann ++
        "/* Two rows of one statement. */ INSERT INTO seen VALUES ('a''b', -3), " ++
        "(X'00ff', 1e3);\n" ++
        "INSERT INTO seen (rowid, booking, times) VALUES (9, CAST(X'0741' AS TEXT), 2.5);\n" ++
        "insert into bookings values ('b01', 1, 0, 9223372036854775807, NULL)\n";
    try testing.expect(load(&storage, 1, rows) == null);
    try expect(&storage, "-3|1000|2.5", "SELECT times FROM seen ORDER BY rowid;");
    try expect(&storage, "text|blob|text", "SELECT typeof(booking) FROM seen ORDER BY rowid;");
    try expect(&storage, "9223372036854775807", "SELECT made_at FROM bookings;");
}

test "kept rows: a default that gives one value each time may be left to SQLite" {
    var storage = try open();
    defer storage.deinit();

    // Its function is the table's and not the file's, whatever a string,
    // a comment or the next statement holds.
    const rows = ann ++ "INSERT INTO tagged (id) VALUES (1);\n" ++
        "INSERT INTO tagged (id) VALUES (2 /* lower( */);\n" ++
        "INSERT INTO tagged VALUES (3, 'it''s lower()');\n";
    try testing.expect(load(&storage, 1, rows) == null);
    try expect(&storage, "none|none|it's lower()", "SELECT tags FROM tagged ORDER BY id;");
}

test "kept rows: only INSERTs of written values, each other statement refused by its line" {
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "UPDATE people SET email = 'x';", "not an INSERT" },
        .{ "DELETE FROM people;", "not an INSERT" },
        .{ "CREATE TABLE more (id INTEGER);", "not an INSERT" },
        .{ "DROP TABLE seen;", "not an INSERT" },
        .{ "ALTER TABLE seen ADD COLUMN more INTEGER;", "not an INSERT" },
        .{ "PRAGMA foreign_keys = ON;", "not an INSERT" },
        .{ "COMMIT;", "not an INSERT" },
        .{ "ATTACH 'other.db' AS other;", "not an INSERT" },
        .{ "SELECT 1;", "not an INSERT" },
        .{ "VALUES (1);", "not an INSERT" },
        .{ "REPLACE INTO people SELECT id + 1, email FROM people;", "reads `people." },
        .{ "INSERT INTO seen SELECT id, 1 FROM bookings;", "reads `bookings.id`" },
        .{ "INSERT INTO seen VALUES ((SELECT max(id) FROM bookings), 1);", "calls `max`" },
        .{ "INSERT INTO seen VALUES ('b01', random());", "calls `random`" },
        .{ "INSERT INTO seen VALUES ('b01', unixepoch());", "calls `unixepoch`" },
        .{ "INSERT INTO seen VALUES (datetime('now'), 1);", "calls `datetime`" },
        .{ "INSERT INTO seen VALUES (CURRENT_TIMESTAMP, 1);", "calls `current_timestamp`" },
        .{ "INSERT INTO tagged VALUES (1, lower('NONE'));", "calls `lower`" },
        .{ "INSERT INTO tagged VALUES (1, 'a''b' || \"Lower\"('NONE'));", "calls `lower`" },
        .{ "INSERT INTO seen VALUES ('{}'->'a', 1);", "calls `->`" },
        .{ "INSERT INTO seen VALUES ('a' LIKE 'b', 1);", "calls `like`" },
        .{ "INSERT INTO seen VALUES (?, 1);", "has a parameter" },
        .{ "INSERT INTO seen VALUES ($booking, 1);", "has a parameter" },
        .{ "INSERT INTO seen VALUES ('b01', 1) RETURNING times;", "reads `seen.times`" },
        .{
            "INSERT INTO people VALUES (1, 'a') ON CONFLICT DO UPDATE SET email = 'b';",
            "not an INSERT",
        },
        .{
            "INSERT INTO framework_migrations VALUES (9, 'a', X'00', 0);",
            "writes a table of the framework's own",
        },
        .{ "INSERT INTO sqlite_master VALUES (1, 2, 3, 4, 5);", "" },
        // The clock, through a default: the column is written out.
        .{
            "INSERT INTO bookings (id, person, paid_cents) VALUES ('b09', 1, 1);",
            "leaves out a column whose default is the current time",
        },
        .{
            "INSERT INTO draws (id) VALUES (1);",
            "leaves out a column whose default is random",
        },
        .{ "INSERT INTO seen VALUES ('b01' 1);", "near \"1\": syntax error" },
        .{ "INSERT INTO seen VALUES ('b01', 1); \x00", "the file holds a zero byte" },
        .{ "an old booking", "near \"an\": syntax error" },
    };
    for (cases) |case| {
        errdefer std.debug.print("case: {s}\n", .{case[0]});
        var storage = try open();
        defer storage.deinit();

        var text: [512]u8 = undefined;
        const rows = try std.fmt.bufPrint(&text, "{s}-- The next.\n{s}\n{s}", .{
            ann, case[0], "INSERT INTO seen VALUES ('last', 1);\n",
        });
        const refusal = load(&storage, 1, rows) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(.rows, refusal.stage);
        const failure = refusal.refusal.reason.failed;
        errdefer std.debug.print("said: {s}\n", .{failure.message.slice()});
        try testing.expect(std.mem.indexOf(u8, failure.message.slice(), case[1]) != null);
        try testing.expectEqual(@as(u32, 3), failure.line);
        try testing.expect(failure.offset >= ann.len + "-- The next.\n".len);
        try testing.expect(failure.offset < rows.len);
        // Refused whole: the statement before it is not kept either, and
        // the database is as migration 1 left it.
        try expect(&storage, "0", "SELECT count(*) FROM people;");
        try expect(&storage, "1", "SELECT count(*) FROM framework_migrations;");
        try testing.expect(c.sqlite3_get_autocommit(storage.db) != 0);
    }
}

test "kept rows: the tables of that day hold their rows to that day's rules" {
    const cases = [_]struct { u16, []const u8, []const u8 }{
        .{ 1, "INSERT INTO bookings VALUES ('b01', 1, -1, 5, NULL);", "CHECK constraint failed" },
        .{ 1, "INSERT INTO bookings VALUES ('long', 1, 1, 5, NULL);", "CHECK constraint failed" },
        .{ 1, "INSERT INTO bookings VALUES ('b01', 1, NULL, 5, NULL);", "NOT NULL constraint" },
        .{ 1, "INSERT INTO people VALUES (2, 'ann@example.com');", "UNIQUE constraint failed" },
        .{ 1, "INSERT INTO people VALUES (1, 'bob@example.com');", "UNIQUE constraint failed" },
        // A column of a later migration: these rows are of the first.
        .{
            1,
            "INSERT INTO bookings (id, person, paid_cents, made_at, terms) " ++
                "VALUES ('b01', 1, 1, 5, 2);",
            "has no column named terms",
        },
        .{ 1, "INSERT INTO rooms VALUES (1);", "no such table: rooms" },
        // And the day's index, when the rows are of the day it came.
        .{
            3,
            "INSERT INTO bookings VALUES ('b01', 1, 1, 5, NULL, 1), ('b02', 1, 1, 5, NULL, 1);",
            "UNIQUE constraint failed: bookings.paid_cents",
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("case: {s}\n", .{case[1]});
        var storage = try open();
        defer storage.deinit();

        var text: [512]u8 = undefined;
        const rows = try std.fmt.bufPrint(&text, "{s}{s}\n", .{ ann, case[1] });
        const refusal = load(&storage, case[0], rows) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(.rows, refusal.stage);
        const failure = refusal.refusal.reason.failed;
        errdefer std.debug.print("said: {s}\n", .{failure.message.slice()});
        try testing.expect(std.mem.indexOf(u8, failure.message.slice(), case[2]) != null);
        try testing.expectEqual(@as(u32, 2), failure.line);
        try testing.expectEqual(ann.len, failure.offset);
        try expect(&storage, "0", "SELECT count(*) FROM people;");
    }
}

test "kept rows: a row may come before the one it belongs to, and one of none is refused" {
    const booking = "INSERT INTO bookings VALUES ('b01', 1, 1, 5, NULL);\n";
    {
        var storage = try open();
        defer storage.deinit();

        try testing.expect(load(&storage, 1, booking ++ ann) == null);
    }
    var storage = try open();
    defer storage.deinit();

    const refusal = load(&storage, 1, booking) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(.rows, refusal.stage);
    const violations = refusal.refusal.reason.foreign_keys;
    try testing.expectEqual(@as(u32, 1), violations.groups_count);
    try testing.expectEqualStrings("bookings", violations.groups[0].table.slice());
    try testing.expectEqualStrings("people", violations.groups[0].parent.slice());
    try expect(&storage, "0", "SELECT count(*) FROM bookings;");
}

test "kept rows: a later migration that fails on them is said, with its number" {
    var storage = try open();
    defer storage.deinit();

    // Two bookings of one price, which the third migration's index refuses.
    const rows = ann ++ "INSERT INTO bookings VALUES ('b01', 1, 8000, 5, NULL), " ++
        "('b02', 1, 8000, 6, NULL);\n";
    const refusal = load(&storage, 1, rows) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(.after, refusal.stage);
    try testing.expectEqual(@as(?u16, 3), refusal.refusal.applying);
    const failure = refusal.refusal.reason.failed;
    try testing.expectEqual(.constraint, failure.reason);
    try testing.expectEqual(@as(u32, 1), failure.line);
    try testing.expectEqualStrings(
        "UNIQUE constraint failed: bookings.paid_cents",
        failure.message.slice(),
    );
    // As a start leaves it: the second migration is applied, the rows are there.
    try expect(&storage, "1|1", "SELECT terms FROM bookings;");
    try expect(&storage, "2", "SELECT count(*) FROM framework_migrations;");
}

test "kept rows: any bytes are refused or kept whole, and the same bytes give the same rows" {
    var prng = stdx.PRNG.from_seed(0x6b657074);
    const right = january ++ "INSERT INTO seen VALUES ('b01', 2), ('b01', 3);\n";
    var kept: u32 = 0;
    var refused: u32 = 0;
    for (0..400) |_| {
        var text: [right.len + 8]u8 = undefined;
        var size = right.len;
        stdx.copy_disjoint(.inexact, u8, &text, right);
        // A byte changed, removed or added, a few times.
        for (0..prng.int_inclusive(u32, 3)) |_| {
            const at = prng.int_inclusive(usize, size - 1);
            switch (prng.int_inclusive(u8, 2)) {
                0 => text[at] = prng.int(u8),
                1 => {
                    stdx.copy_left(.exact, u8, text[at .. size - 1], text[at + 1 .. size]);
                    size -= 1;
                },
                else => {
                    stdx.copy_right(.exact, u8, text[at + 1 .. size + 1], text[at..size]);
                    text[at] = prng.int(u8);
                    size += 1;
                },
            }
        }
        var rows: [2][1024]u8 = undefined;
        var found: [2][]const u8 = undefined;
        for (&rows, &found) |*buffer, *result| {
            var storage = try open();
            defer storage.deinit();

            if (load(&storage, 1, text[0..size])) |refusal| {
                // The index of migration 3 may be what a changed price meets.
                try testing.expect(refusal.stage != .before);
                if (refusal.stage == .rows) {
                    try expect(&storage, "0", "SELECT count(*) FROM people;");
                    try expect(&storage, "0", "SELECT count(*) FROM seen;");
                }
                result.* = "refused";
            } else {
                result.* = try query(&storage, buffer, "SELECT quote(id) || quote(person) || " ++
                    "quote(paid_cents) || quote(made_at) || quote(note) || terms FROM bookings " ++
                    "UNION ALL SELECT quote(booking) || quote(times) FROM seen " ++
                    "UNION ALL SELECT quote(email) || id FROM people;");
            }
        }
        try testing.expectEqualStrings(found[0], found[1]);
        if (std.mem.eql(u8, found[0], "refused")) refused += 1 else kept += 1;
    }
    try testing.expect(kept > 20);
    try testing.expect(refused > 20);
}
