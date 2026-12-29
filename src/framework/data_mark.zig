//! What a database says of itself: that it is a development's, there to
//! be thrown away, or a site's. One row in a table of the framework's
//! own, `tiger_web_data`, written when the database is made and read by
//! the one command that deletes one (`tiger-web reset`).
//!
//! In the database and not beside it: a file beside it is left behind by
//! whoever copies or moves the database, and a folder's name says only
//! what somebody meant. A database made before there was a mark has no
//! such table, and is taken for a site's.
//!
//! A mark goes one way: a site's never becomes a development's. A
//! development's becomes a site's when a server without `--development`
//! starts on it (`Storage.mark_site`), and in a copy that `restore` puts
//! in place.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");

const migrations = @import("migrations.zig");
const c = @import("sqlite.zig").c;

pub const Mark = enum {
    /// `tiger-web dev` or `start --development` made it.
    development,
    /// People's data: nothing of ours deletes it.
    site,
    /// A development's, that a reset has begun to delete: the files beside
    /// it may be gone already, so no server starts on it, and a reset
    /// given again ends what was begun.
    resetting,
};

/// What is there to read. The last two are taken for a site's.
pub const Found = enum {
    development,
    site,
    resetting,
    /// There is no table: the database was made before there was one, or by
    /// another program.
    none,
    /// The table is not as we write it, or SQLite could not read it.
    unreadable,
};

const exists_sql = "SELECT type FROM sqlite_master WHERE name = 'tiger_web_data';";
const read_sql = "SELECT id, made_as FROM tiger_web_data;";
const create_sql = "CREATE TABLE IF NOT EXISTS tiger_web_data (" ++
    "id INTEGER PRIMARY KEY CHECK (id = 1), made_as TEXT NOT NULL);";

/// Reads only. Anyone who can open the file can change the row, so it is
/// checked and not asserted.
pub fn read(db: *c.sqlite3) Found {
    var type_buffer: [16]u8 = undefined;
    switch (row_read(db, exists_sql, 0, &type_buffer)) {
        .none => return .none,
        .unreadable => return .unreadable,
        .text => |text| if (!std.mem.eql(u8, text, "table")) return .unreadable,
    }
    var mark_buffer: [16]u8 = undefined;
    const text = switch (row_read(db, read_sql, 1, &mark_buffer)) {
        // The table with no row is not as we leave it.
        .none, .unreadable => return .unreadable,
        .text => |text| text,
    };
    const mark = std.meta.stringToEnum(Mark, text) orelse return .unreadable;
    return switch (mark) {
        .development => .development,
        .site => .site,
        .resetting => .resetting,
    };
}

/// Write the mark, in a transaction of its own. Null when it is on the
/// disk; else why not, and then nothing of it is there.
pub fn write(db: *c.sqlite3, mark: Mark) ?migrations.Refusal {
    assert(c.sqlite3_get_autocommit(db) != 0);
    const sql = switch (mark) {
        inline else => |known| "BEGIN IMMEDIATE;" ++ create_sql ++
            "INSERT OR REPLACE INTO tiger_web_data (id, made_as) VALUES (1, '" ++
            @tagName(known) ++ "');" ++ "COMMIT;",
    };
    if (c.sqlite3_exec(db, sql, null, null, null) == c.SQLITE_OK) {
        assert(c.sqlite3_get_autocommit(db) != 0);
        return null;
    }
    // Before the next statement, which writes over the connection's error.
    const refusal: migrations.Refusal = .{ .reason = migrations.fault_reason(db) };
    if (c.sqlite3_get_autocommit(db) == 0) {
        _ = c.sqlite3_exec(db, "ROLLBACK;", null, null, null);
    }
    return refusal;
}

const Row = union(enum) { none, unreadable, text: []const u8 };

/// The text of one column of the only row; `unreadable` when there are
/// more, or it is no text of ours.
fn row_read(db: *c.sqlite3, sql: [*:0]const u8, column: c_int, buffer: *[16]u8) Row {
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return .unreadable;
    defer _ = c.sqlite3_finalize(stmt);

    switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {},
        c.SQLITE_DONE => return .none,
        else => return .unreadable,
    }
    if (c.sqlite3_column_type(stmt, column) != c.SQLITE_TEXT) return .unreadable;
    const size: usize = @intCast(c.sqlite3_column_bytes(stmt, column));
    if (size > buffer.len) return .unreadable;
    const bytes = c.sqlite3_column_text(stmt, column);
    stdx.copy_disjoint(.exact, u8, buffer[0..size], bytes[0..size]);
    if (c.sqlite3_step(stmt) != c.SQLITE_DONE) return .unreadable;
    return .{ .text = buffer[0..size] };
}

const testing = std.testing;

fn test_open() !*c.sqlite3 {
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
    return db.?;
}

test "data mark: what is written is read, and the last one written stands" {
    const db = try test_open();
    defer _ = c.sqlite3_close(db);

    try testing.expectEqual(.none, read(db));
    for ([_]Mark{ .development, .resetting, .site }) |mark| {
        try testing.expectEqual(null, write(db, mark));
        try testing.expectEqualStrings(@tagName(mark), @tagName(read(db)));
    }
}

test "data mark: a table that is not as we write it is not read" {
    const cases = [_][*:0]const u8{
        "CREATE TABLE tiger_web_data (id INTEGER, made_as TEXT);",
        "CREATE TABLE tiger_web_data (id INTEGER, other TEXT);",
        "CREATE VIEW tiger_web_data AS SELECT 1 AS id, 'development' AS made_as;",
        "CREATE TABLE tiger_web_data (id INTEGER, made_as TEXT); " ++
            "INSERT INTO tiger_web_data VALUES (1, 'development'), (2, 'site');",
        "CREATE TABLE tiger_web_data (id INTEGER, made_as TEXT); " ++
            "INSERT INTO tiger_web_data VALUES (1, 'Development');",
        "CREATE TABLE tiger_web_data (id INTEGER, made_as TEXT); " ++
            "INSERT INTO tiger_web_data VALUES (1, 'development and more');",
        "CREATE TABLE tiger_web_data (id INTEGER, made_as BLOB); " ++
            "INSERT INTO tiger_web_data VALUES (1, x'646576656c6f706d656e74');",
    };
    for (cases) |sql| {
        const db = try test_open();
        defer _ = c.sqlite3_close(db);

        errdefer std.debug.print("{s}\n", .{sql});
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, sql, null, null, null));
        try testing.expectEqual(.unreadable, read(db));
    }
}

test "data mark: one that is not written leaves the one before it, and says why" {
    const db = try test_open();
    defer _ = c.sqlite3_close(db);

    try testing.expectEqual(null, write(db, .development));
    const read_only = "PRAGMA query_only=ON;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, read_only, null, null, null));
    const refusal = write(db, .site).?;
    try testing.expect(refusal.reason == .disk);
    try testing.expect(refusal.reason.disk.message.slice().len > 0);
    try testing.expectEqual(.development, read(db));
}
