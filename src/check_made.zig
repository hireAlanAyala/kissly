//! The database a run of `kissly check` begins with, made once.
//!
//! Every test begins with a database of its own, and so does the replay
//! of its log for the audit, and each run of random requests. Made by
//! `schema.sql` each time, a test cost what the whole schema does: SQLite
//! reads its list of tables again for each table that is made, so twice
//! the tables were four times the work, for twice the tests. So the
//! database is made once, as a server's start makes it, and each run is
//! given a copy, page for page.
//!
//! What stays as it was:
//!
//! - A copy is what the migrations give: it is the database they made.
//!   The start that is given one checks it as it checks any database
//!   that is there, its record against the migrations of this program
//!   and its tables against the record (`migrations.check`).
//! - No run sees another's rows: a run is given a copy and never this
//!   one, which takes no write once it is made.
//! - No migration is missed: nothing here outlives the program, which
//!   holds the migrations it was compiled from.
//!
//! The record in a copy says the time of this one, and not of the test's
//! clock: a handler cannot read it (`migrations.name_reserved`).

const std = @import("std");
const assert = std.debug.assert;

const migrations = @import("dte/migrations.zig");
const sqlite = @import("dte/sqlite.zig");
const Storage = @import("dte/storage.zig").SqliteStorage;
const c = sqlite.c;

pub const Made = struct {
    /// In memory, and only read from here on. Its own connection: no
    /// storage has it, and no statement of a project's runs on it.
    db: *c.sqlite3,
    /// It holds the rows of a file of kept rows (`check_kept.zig`).
    kept: bool,

    /// Made by the migrations, with no row but theirs.
    pub fn init(schema: *const migrations.Schema) !Made {
        var opened = try Storage.open(":memory:", schema);
        errdefer opened.deinit();

        if (opened.check() != null) return error.DatabaseRefused;
        if (opened.settings_begin() != null) return error.DatabaseRefused;
        if (opened.migrate(&.{}) != null) return error.DatabaseRefused;
        return take(opened.db, false);
    }

    /// Take `db`, which is made: it is this one's to close. An error, and
    /// it still is the caller's.
    pub fn take(db: *c.sqlite3, kept: bool) error{DatabaseRefused}!Made {
        assert(c.sqlite3_get_autocommit(db) != 0);
        // A write from here on is an error of SQLite's.
        try run(db, "PRAGMA query_only=ON;");
        return .{ .db = db, .kept = kept };
    }

    pub fn deinit(made: *Made) void {
        const code = c.sqlite3_close(made.db);
        assert(code == c.SQLITE_OK);
        made.* = undefined;
    }

    /// Write it into `target`, a database that holds nothing yet: of a
    /// storage that is opened, before anything else is done with it.
    pub fn copy(made: *const Made, target: *c.sqlite3) error{DatabaseRefused}!void {
        assert(made.db != target);
        assert(c.sqlite3_get_autocommit(target) != 0);
        // Never over a run's own rows.
        assert(empty(target));
        // No sync: a copy cut short is a test's, and begun again. The
        // start sets its own after this (`migrations.settings_set`).
        try run(target, "PRAGMA synchronous=OFF;");
        const backup = c.sqlite3_backup_init(target, "main", made.db, "main") orelse {
            return error.DatabaseRefused;
        };
        const pages_all = -1;
        const step_code = c.sqlite3_backup_step(backup, pages_all);
        const finish_code = c.sqlite3_backup_finish(backup);
        if (step_code != c.SQLITE_DONE) return error.DatabaseRefused;
        if (finish_code != c.SQLITE_OK) return error.DatabaseRefused;
    }

    /// A storage of a copy in memory, ready: for what reads the tables,
    /// or writes to them as a run did.
    pub fn storage(made: *const Made, schema: *const migrations.Schema) !Storage {
        var opened = try Storage.open(":memory:", schema);
        errdefer opened.deinit();

        try made.copy(opened.db);
        if (opened.check() != null) return error.DatabaseRefused;
        if (opened.settings_begin() != null) return error.DatabaseRefused;
        opened.ready();
        return opened;
    }
};

fn run(db: *c.sqlite3, sql: [*:0]const u8) error{DatabaseRefused}!void {
    if (c.sqlite3_exec(db, sql, null, null, null) != c.SQLITE_OK) return error.DatabaseRefused;
}

fn empty(db: *c.sqlite3) bool {
    var stmt: ?*c.sqlite3_stmt = null;
    defer _ = c.sqlite3_finalize(stmt);

    const sql = "SELECT count(*) FROM sqlite_master;";
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return false;
    if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return false;
    return c.sqlite3_column_int64(stmt, 0) == 0;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_schema(comptime files: []const migrations.Migration) migrations.Schema {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var list = files[0..files.len].*;
        var sql: []const u8 = "";
        for (&list) |*migration| {
            migration.digest = migrations.digest_of(migration.sql);
            sql = sql ++ migration.sql;
        }
        const final = list;
        return .{ .sql = sql, .digest = migrations.digest_of(sql), .migrations = &final };
    }
}

const test_lamps =
    \\CREATE TABLE posts (id TEXT PRIMARY KEY);
    \\CREATE TABLE lamps (
    \\  id TEXT PRIMARY KEY,
    \\  post TEXT NOT NULL REFERENCES posts (id),
    \\  lit INTEGER NOT NULL CHECK (lit IN (0, 1))
    \\);
    \\CREATE INDEX lamps_by_post ON lamps (post);
    \\CREATE TRIGGER lamp_lit AFTER INSERT ON lamps BEGIN
    \\  UPDATE lamps SET lit = 1 WHERE id = new.id;
    \\END;
    \\INSERT INTO posts VALUES ('first');
    \\
;
const test_names = "ALTER TABLE lamps ADD COLUMN name TEXT;\n";

const test_migrations = test_schema(&.{
    .{ .number = 1, .name = "0001_lamps.sql", .sql = test_lamps, .digest = 0 },
    .{ .number = 2, .name = "0002_names.sql", .sql = test_names, .digest = 0 },
});

/// What `db` holds of a project's and the framework's: each object, and
/// the rows of the tables that the migrations wrote.
fn test_contents(arena: std.mem.Allocator, db: *c.sqlite3) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const queries = [_][*:0]const u8{
        "SELECT type || ' ' || name || ' ' || coalesce(sql, '') FROM sqlite_master ORDER BY 1;",
        "SELECT type || ' ' || name || ' ' || sql FROM framework_schema ORDER BY 1;",
        "SELECT number || ' ' || name || ' ' || hex(digest) || ' ' || recorded_at_ms " ++
            "FROM framework_migrations ORDER BY number;",
        "SELECT 'post ' || id FROM posts ORDER BY 1;",
        "SELECT 'lamp ' || id || ' ' || post || ' ' || lit || ' ' || ifnull(name, '-') " ++
            "FROM lamps ORDER BY 1;",
    };
    for (queries) |sql| {
        var stmt: ?*c.sqlite3_stmt = null;
        defer _ = c.sqlite3_finalize(stmt);

        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(db, sql, -1, &stmt, null));
        while (c.sqlite3_step(stmt) == c.SQLITE_ROW) {
            try text.appendSlice(arena, std.mem.span(c.sqlite3_column_text(stmt, 0)));
            try text.append(arena, '\n');
        }
    }
    return text.items;
}

test "check made: a copy is what the migrations give, in memory and in a file" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var made = try Made.init(&test_migrations);
    defer made.deinit();

    try testing.expect(!made.kept);
    // As a server makes it, with no copy between.
    var migrated = try Storage.init(":memory:", &test_migrations);
    defer migrated.deinit();

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(migrated.db, null, null));
    const wanted = try test_contents(arena, migrated.db);
    try testing.expect(std.mem.indexOf(u8, wanted, "post first\n") != null);
    try testing.expect(std.mem.indexOf(u8, wanted, "\n2 0002_names.sql ") != null);

    var in_memory = try made.storage(&test_migrations);
    defer in_memory.deinit();

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(in_memory.db, null, null));
    try testing.expectEqualStrings(wanted, try test_contents(arena, in_memory.db));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const folder = try tmp.dir.realpathAlloc(arena, ".");
    const path = try std.fs.path.joinZ(arena, &.{ folder, "site.db" });
    var in_file = try Storage.open(path, &test_migrations);
    defer in_file.deinit();

    try made.copy(in_file.db);
    // A start finds it its own, and has no migration to apply.
    try testing.expect(in_file.check() == null);
    try testing.expect(in_file.settings_begin() == null);
    try testing.expect(in_file.migrate(&.{}) == null);
    in_file.ready();
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(in_file.db, null, null));
    try testing.expectEqualStrings(wanted, try test_contents(arena, in_file.db));
}

test "check made: no run sees another's rows, and the one they are copied from takes none" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var made = try Made.init(&test_migrations);
    defer made.deinit();

    const made_before = try test_contents(arena, made.db);
    var first = try made.storage(&test_migrations);
    defer first.deinit();

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(first.db, null, null));
    const before = try test_contents(arena, first.db);
    const insert = "INSERT INTO lamps (id, post, lit) VALUES ('mine', 'first', 0);";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(first.db, insert, null, null, null));
    const written = try test_contents(arena, first.db);
    try testing.expect(std.mem.indexOf(u8, written, "lamp mine first 1 -\n") != null);

    var second = try made.storage(&test_migrations);
    defer second.deinit();

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_set_authorizer(second.db, null, null));
    try testing.expectEqualStrings(before, try test_contents(arena, second.db));
    // By accident either: SQLite refuses it.
    const code = c.sqlite3_exec(made.db, insert, null, null, null);
    try testing.expectEqual(c.SQLITE_READONLY, code);
    try testing.expectEqualStrings(made_before, try test_contents(arena, made.db));
}

test "check made: a copy of other migrations is refused by the start that is given it" {
    // The first migration edited, after the database was made.
    const edited = comptime test_schema(&.{
        .{ .number = 1, .name = "0001_lamps.sql", .sql = test_lamps ++ "-- \n", .digest = 0 },
        .{ .number = 2, .name = "0002_names.sql", .sql = test_names, .digest = 0 },
    });
    var made = try Made.init(&test_migrations);
    defer made.deinit();

    try testing.expectError(error.DatabaseRefused, made.storage(&edited));

    // One fewer, and the start applies the one that is missing.
    const before = comptime test_schema(&.{
        .{ .number = 1, .name = "0001_lamps.sql", .sql = test_lamps, .digest = 0 },
    });
    var made_before = try Made.init(&before);
    defer made_before.deinit();

    var behind = try Storage.open(":memory:", &test_migrations);
    defer behind.deinit();

    try made_before.copy(behind.db);
    try testing.expect(behind.check() == null);
    try testing.expect(behind.settings_begin() == null);
    try testing.expect(behind.migrate(&.{}) == null);
    behind.ready();
    const names = "SELECT name FROM lamps;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(behind.db, names, null, null, null));
}
