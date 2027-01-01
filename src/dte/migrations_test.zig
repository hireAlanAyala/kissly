//! Tests of `migrations.zig`: a database on disk, opened, checked and
//! migrated as `server_run` does it (`main.zig`), by the functions the
//! server calls, with a schema of the test's own.
//!
//! Every refusal is held to its words and to what it says of the files:
//! "nothing was changed" is the bytes of the database and of SQLite's
//! -wal, before and after.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const authorizer = @import("authorizer.zig");
const migrations = @import("migrations.zig");
const sqlite = @import("sqlite.zig");
const c = sqlite.c;

/// No schema of its own: the test gives one to the functions below.
const Storage = @import("storage.zig").SqliteStorageType(null);

const Schema = migrations.Schema;
const Migration = migrations.Migration;

/// 2026-12-24T10:12:03Z.
const now_ms = 1_798_107_123_000;

const items_1 = "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL);\n";
const items_2 = "ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;\n";
const items_after_2 = "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, " ++
    "weight INTEGER NOT NULL DEFAULT 0);\n";

const File = struct { []const u8, []const u8 };

const one = [_]File{.{ "0001_initial.sql", items_1 }};
const two = one ++ [_]File{.{ "0002_add_weight.sql", items_2 }};

/// A database on disk for one test, and the server's start on it.
const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    path: [:0]const u8,
    /// What the last start said while it changed the database.
    said: std.ArrayListUnmanaged(u8) = .empty,

    fn init(env: *Env) !void {
        env.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .path = undefined,
        };
        const dir = try env.tmp.dir.realpathAlloc(env.arena(), ".");
        env.path = try std.fmt.allocPrintZ(env.arena(), "{s}/app.db", .{dir});
    }

    fn deinit(env: *Env) void {
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn arena(env: *Env) std.mem.Allocator {
        return env.arena_state.allocator();
    }

    fn schema(env: *Env, sql: []const u8, files: []const File) !Schema {
        const list = try env.arena().alloc(Migration, files.len);
        for (files, list, 1..) |file, *migration, number| migration.* = .{
            .number = @intCast(number),
            .name = file[0],
            .sql = file[1],
            .digest = migrations.digest_of(file[1]),
        };
        return .{ .sql = sql, .digest = migrations.digest_of(sql), .migrations = list };
    }

    /// Start as a server does. Null when it would serve; else what it
    /// says as it refuses.
    fn start(env: *Env, wanted: *const Schema) !?[]const u8 {
        env.said = .empty;
        var storage = try Storage.open(env.path);
        defer storage.deinit();

        // Not a second of waiting per test of a lock.
        _ = c.sqlite3_busy_timeout(storage.db, 10);
        if (migrations.check(storage.db, wanted)) |refusal| return try env.text(&refusal, wanted);
        if (migrations.settings_set(storage.db)) |refusal| return try env.text(&refusal, wanted);
        const report: migrations.Report = .{
            .writer = env.said.writer(env.arena()).any(),
            .db_path = "app.db",
            .now_ms = now_ms,
        };
        if (migrations.migrate(storage.db, wanted, &report)) |refusal| {
            return try env.text(&refusal, wanted);
        }
        storage.ready();
        return null;
    }

    fn text(env: *Env, refusal: *const migrations.Refusal, wanted: *const Schema) ![]const u8 {
        var out = std.ArrayList(u8).init(env.arena());
        try migrations.refusal_write(out.writer(), refusal, wanted, "app.db");
        return out.items;
    }

    fn serves(env: *Env, wanted: *const Schema) !void {
        const refusal = try env.start(wanted) orelse return;
        std.debug.print("refused:\n{s}", .{refusal});
        return error.TestUnexpectedResult;
    }

    /// The start is refused with exactly these words, and the files are
    /// as they were.
    fn refuses_unchanged(env: *Env, wanted: *const Schema, words: []const u8) !void {
        const before = try env.bytes();
        const refusal = try env.start(wanted) orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(words, refusal);
        try testing.expect(std.mem.indexOf(u8, refusal, "\n  = saved: nothing was " ++
            "changed\n") != null);
        const after = try env.bytes();
        for (before, after) |a, b| try testing.expect(std.mem.eql(u8, a, b));
    }

    /// The database and SQLite's -wal; an absent file holds nothing.
    fn bytes(env: *Env) ![2][]const u8 {
        var result: [2][]const u8 = undefined;
        for ([_][]const u8{ "app.db", "app.db-wal" }, &result) |name, *content| {
            content.* = env.tmp.dir.readFileAlloc(env.arena(), name, 1 << 24) catch |err|
                switch (err) {
                    error.FileNotFound => "",
                    else => return err,
                };
        }
        return result;
    }

    /// What the sqlite3 tool does: a connection of its own, foreign keys
    /// unchecked.
    fn tool(env: *Env, sql: [:0]const u8) !void {
        const db = try env.tool_open();
        defer _ = c.sqlite3_close(db);

        if (c.sqlite3_exec(db, sql, null, null, null) == c.SQLITE_OK) return;
        std.debug.print("{s}\n", .{sqlite.error_message(db)});
        return error.TestUnexpectedResult;
    }

    /// `tool`, by a process that was killed after it: what it committed
    /// is in SQLite's -wal.
    fn tool_killed(env: *Env, sql: [:0]const u8) !void {
        const db = try env.tool_open();
        defer _ = c.sqlite3_close(db);

        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_db_config(
            db,
            c.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
            @as(c_int, 1),
            @as(?*c_int, null),
        ));
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, sql, null, null, null));
    }

    fn tool_open(env: *Env) !*c.sqlite3 {
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(env.path, &db));
        return db.?;
    }

    /// The first column of every row, one after the other with `|`.
    fn query(env: *Env, sql: [:0]const u8) ![]const u8 {
        const db = try env.tool_open();
        defer _ = c.sqlite3_close(db);

        var stmt: ?*c.sqlite3_stmt = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(db, sql, -1, &stmt, null));
        defer _ = c.sqlite3_finalize(stmt);

        var out = std.ArrayList(u8).init(env.arena());
        while (c.sqlite3_step(stmt) == c.SQLITE_ROW) {
            if (out.items.len > 0) try out.append('|');
            const cell: ?[*:0]const u8 = c.sqlite3_column_text(stmt, 0);
            try out.appendSlice(if (cell) |value| std.mem.span(value) else "NULL");
        }
        return out.items;
    }

    fn expect(env: *Env, wanted: []const u8, sql: [:0]const u8) !void {
        try testing.expectEqualStrings(wanted, try env.query(sql));
    }
};

const restore_words = "put your last backup in its place: `kissly restore --as=<site|trial> " ++
    "--data=. " ++
    "<your " ++
    "backup>` (`site` when this database is the site from now on, `trial` for a copy to look " ++
    "at). It keeps what is there now, in a folder beside it";
const reset_words =
    " If it is development data, whose every row can be lost: `kissly reset`";

test "migrations: a new database is made from schema.sql, with every migration recorded" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const schema = try env.schema(items_after_2, &two);
    try env.serves(&schema);
    try testing.expectEqualStrings(
        "app.db: new database, made from schema.sql (migrations 1 to 2)\n",
        env.said.items,
    );
    try env.expect(
        "1 0001_initial.sql 1798107123000|2 0002_add_weight.sql 1798107123000",
        "SELECT number || ' ' || name || ' ' || recorded_at_ms FROM framework_migrations;",
    );
    // The digest is the one `sha256sum` prints of the file.
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(items_2, &digest, .{});
    try env.expect(
        &std.fmt.bytesToHex(digest, .lower),
        "SELECT lower(hex(digest)) FROM framework_migrations WHERE number = 2;",
    );
    // The next start has nothing to do, and says nothing.
    try env.serves(&schema);
    try testing.expectEqualStrings("", env.said.items);
}

test "migrations: a database that is behind gets what is missing, one after the other" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_1, &one));
    try env.tool("INSERT INTO items VALUES (1, 'a');");
    const three = two ++ [_]File{.{ "0003_fill.sql", "UPDATE items SET weight = 7;\n" }};
    try env.serves(&try env.schema(items_after_2, &three));
    var lines = std.mem.splitScalar(u8, env.said.items, '\n');
    try testing.expectEqualStrings(
        "app.db: applying migration 2 (0002_add_weight.sql)",
        lines.next().?,
    );
    try testing.expect(std.mem.startsWith(u8, lines.next().?, "app.db: migration 2 applied in "));
    try testing.expectEqualStrings("app.db: applying migration 3 (0003_fill.sql)", lines.next().?);
    try env.expect("7", "SELECT weight FROM items;");
    try env.expect("1|2|3", "SELECT number FROM framework_migrations;");
}

test "migrations: a project without tables leaves a database without them, and no record" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&Schema.empty);
    try env.expect("0", "SELECT count(*) FROM sqlite_master WHERE name = 'framework_migrations';");
    // Its first migration finds a new database.
    try env.serves(&try env.schema(items_1, &one));
    try env.expect("1", "SELECT number FROM framework_migrations;");
}

test "migrations: refused, a database newer than the server" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_after_2, &two));
    const rest = ", and runs only on the schema it was built with\n" ++
        "  = help: start the build that has migration 2, or a newer one. To run this one, " ++
        restore_words ++ ". The backup must be from before migration 2." ++ reset_words ++ "\n";
    const head = "error[database_newer]: app.db is newer than this server\n" ++
        "  --> migration 2 (0002_add_weight.sql), applied 2026-12-24T10:12:03Z\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: this server was built with ";
    try env.refuses_unchanged(&try env.schema(items_1, &one), head ++ "migrations 1 to 1" ++ rest);
}

test "migrations: refused, a migration changed after it was applied" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_after_2, &two));
    const grams = items_2 ++ "-- grams\n";
    const words = try std.fmt.allocPrint(
        env.arena(),
        "error[migration_changed]: migration 2 has changed since it was applied to app.db\n" ++
            "  --> 0002_add_weight.sql, applied 2026-12-24T10:12:03Z: SHA-256 {x:0>8}..., this " ++
            "server's is {x:0>8}...\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a migration runs once, so what was changed in the file never reached this " ++
            "database\n" ++
            "  = help: put the file back as it was and write the change as a new migration, " ++
            "then build." ++ reset_words ++ "\n",
        .{ migrations.digest_of(items_2) >> 224, migrations.digest_of(grams) >> 224 },
    );
    try env.refuses_unchanged(
        &try env.schema(items_after_2, &(one ++ [_]File{.{ "0002_add_weight.sql", grams }})),
        words,
    );
}

test "migrations: refused, another migration under the number; not for a new name alone" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_after_2, &two));
    const color = "ALTER TABLE items ADD COLUMN color TEXT;\n";
    try env.refuses_unchanged(
        &try env.schema(items_after_2, &(one ++ [_]File{.{ "0002_add_color.sql", color }})),
        "error[migration_replaced]: migration 2 of app.db is not this server's migration 2\n" ++
            "  --> applied: 0002_add_weight.sql; this server's: 0002_add_color.sql\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: two branches gave two migrations one number, or a file was replaced\n" ++
            "  = help: keep 0002_add_weight.sql as 2, give 0002_add_color.sql the next free " ++
            "number, then build." ++ reset_words ++ "\n",
    );
    try env.serves(&try env.schema(
        items_after_2,
        &(one ++ [_]File{.{ "0002_weight.sql", items_2 }}),
    ));
}

test "migrations: refused, a migration the rows do not allow, rolled back whole" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_1, &one));
    try env.tool("INSERT INTO items VALUES (1, 'a'), (2, 'a');");
    const files = two ++ [_]File{.{
        "0003_names.sql",
        "UPDATE items SET weight = 9;\n\n-- One of each.\nCREATE UNIQUE INDEX names ON " ++
            "items (name);\n",
    }};
    const schema = try env.schema(items_after_2, &files);
    const words = "error[migration_failed]: migration 3 failed on app.db\n" ++
        "  --> migrations/0003_names.sql:4\n" ++
        "  = saved: nothing of migration 3: it was rolled back whole, and the database is as " ++
        "migration 2 left it\n" ++
        "  = cause: UNIQUE constraint failed: items.name\n" ++
        "  = why: a row the database holds breaks a constraint the migration adds\n" ++
        "  = help: correct the rows with the sqlite3 tool, or in the migration above that line, " ++
        "then start again\n";
    try testing.expectEqualStrings(words, (try env.start(&schema)).?);
    // The one before it stays, and is not applied again.
    try env.expect("1|2", "SELECT number FROM framework_migrations;");
    try env.expect("0|0", "SELECT weight FROM items;");
    try testing.expectEqualStrings(words, (try env.start(&schema)).?);

    try env.tool("UPDATE items SET name = 'b' WHERE id = 2;");
    try env.serves(&schema);
    try env.expect("9|9", "SELECT weight FROM items;");
}

test "migrations: refused, schema.sql that fails on a new database, which stays new" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const sql = items_1 ++ "INSERT INTO items VALUES (1, NULL);\n";
    const refusal = (try env.start(&try env.schema(sql, &.{.{ "0001_initial.sql", sql }}))).?;
    try testing.expect(std.mem.startsWith(u8, refusal, "error[migration_failed]: schema.sql " ++
        "failed on app.db\n" ++
        "  --> schema.sql:2\n" ++
        "  = saved: nothing: it was rolled back whole, and app.db has no tables yet\n" ++
        "  = cause: NOT NULL constraint failed: items.name\n"));
    try env.expect("0", "SELECT count(*) FROM sqlite_master;");
    try env.serves(&try env.schema(items_1, &one));
}

test "migrations: refused, a migration whose failed statement ended the transaction itself" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_1, &one));
    try env.tool("INSERT INTO items VALUES (1, 'a');");
    const files = two ++ [_]File{.{
        "0003_again.sql",
        "UPDATE items SET name = 'b';\nINSERT OR ROLLBACK INTO items (id, name) VALUES (1, 'c');\n",
    }};
    const schema = try env.schema(items_after_2, &files);
    const refusal = (try env.start(&schema)).?;
    try testing.expect(std.mem.startsWith(u8, refusal, "error[migration_failed]: migration 3 " ++
        "failed on app.db\n" ++
        "  --> migrations/0003_again.sql:2\n" ++
        "  = saved: nothing of migration 3: it was rolled back whole, and the database is as " ++
        "migration 2 left it\n" ++
        "  = cause: UNIQUE constraint failed: items.id\n"));
    try env.expect("a", "SELECT name FROM items;");
    try env.expect("1|2", "SELECT number FROM framework_migrations;");
}

test "migrations: refused, with what a killed process left in -wal still there" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_after_2, &two));
    try env.tool_killed("INSERT INTO items (name) VALUES ('a');");
    const before = try env.bytes();
    try testing.expect(before[1].len > 0);

    const older = try env.schema(items_1, &one);
    const refusal = (try env.start(&older)).?;
    try env.refuses_unchanged(&older, refusal);
    const after = try env.bytes();
    for (before, after) |a, b| try testing.expect(std.mem.eql(u8, a, b));
    try env.expect("a", "SELECT name FROM items;");
}

test "migrations: refused, a full disk, which says how much room a rebuild needs" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_1, &one));
    const grow = "INSERT INTO items SELECT value, hex(zeroblob(2000)) FROM " ++
        "json_each('[" ++ "1," ** 199 ++ "1]') WHERE false;\n" ++
        "INSERT INTO items WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n " ++
        "WHERE i < 400) SELECT i, hex(zeroblob(2000)) FROM n;\n";
    const schema = try env.schema(items_1, &(one ++ [_]File{.{ "0002_grow.sql", grow }}));

    var storage = try Storage.open(env.path);
    defer storage.deinit();

    try testing.expectEqual(null, storage.settings_begin());
    // A database that may not grow past this is a disk that is full.
    const code = c.sqlite3_exec(storage.db, "PRAGMA max_page_count = 40;", null, null, null);
    try testing.expectEqual(c.SQLITE_OK, code);
    const refusal = migrations.migrate(storage.db, &schema, &.{}).?;
    try testing.expectEqualStrings(
        "error[migration_failed]: migration 2 failed on app.db\n" ++
            "  --> migrations/0002_grow.sql:2\n" ++
            "  = saved: nothing of migration 2: it was rolled back whole, and the database is " ++
            "as migration 1 left it\n" ++
            "  = cause: database or disk is full\n" ++
            "  = why: the disk is full: a table made again is there twice until the migration " ++
            "ends\n" ++
            "  = help: make room for about twice the size of the table, then start again. " ++
            "Delete no file whose name begins with the database's: saved rows are in them\n",
        try env.text(&refusal, &schema),
    );
    try env.expect("0", "SELECT count(*) FROM items;");
}

const family_1 = items_1 ++
    "CREATE TABLE lines (item INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE);\n";
const family = [_]File{.{ "0001_initial.sql", family_1 }};

test "migrations: refused, rows whose foreign key names no row, at a start and in a migration" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const schema = try env.schema(family_1, &family);
    try env.serves(&schema);
    try env.tool("INSERT INTO items VALUES (1, 'a'); INSERT INTO lines VALUES (1);");
    try env.serves(&schema);
    // The sqlite3 tool checks no foreign key.
    try env.tool("INSERT INTO lines VALUES (7), (8), (9), (1), (10);");
    const why = "  = why: a REFERENCES is checked on every write, and a start checks the rows " ++
        "that are there\n" ++
        "  = help: delete or correct them with the sqlite3 tool, or in the migration, then " ++
        "start again. Nothing repairs a row by itself\n";
    try env.refuses_unchanged(&schema, "error[foreign_keys_broken]: app.db has rows whose " ++
        "foreign keys name no row\n" ++
        "  --> lines: 4 rows name no row of items. First: rowid 2, 3, 4\n" ++
        "  = saved: nothing was changed\n" ++ why);

    // A pending migration may be the one that corrects them.
    const cleans = "DELETE FROM lines WHERE item NOT IN (SELECT id FROM items);\n";
    try env.serves(&try env.schema(
        family_1,
        &(family ++ [_]File{.{ "0002_clean.sql", cleans }}),
    ));
    try env.expect("2", "SELECT count(*) FROM lines;");

    // One that makes them is rolled back.
    const breaks = family ++ [_]File{
        .{ "0002_clean.sql", cleans },
        .{ "0003_break.sql", "DELETE FROM items;\n" },
    };
    try testing.expectEqualStrings(
        "error[foreign_keys_broken]: app.db has rows whose foreign keys name no row\n" ++
            "  --> lines: 2 rows name no row of items. First: rowid 1, 5\n" ++
            "  = saved: nothing of migration 3: it was rolled back whole, and the database is " ++
            "as migration 2 left it\n" ++ why,
        (try env.start(&try env.schema(family_1, &breaks))).?,
    );
    try env.expect("1", "SELECT count(*) FROM items;");
}

test "migrations: refused, tables without a record" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const words = "error[database_unrecorded]: app.db has tables and no record of migrations\n" ++
        "  --> `items`{s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: this server did not make them, so it cannot tell what they are\n" ++
        "  = help: if this is the wrong folder, correct --data. A new site is made in a folder " ++
        "of its own: `kissly create --data=<folder>`\n";
    try env.tool(items_1);
    const schema = try env.schema(items_1, &one);
    try env.refuses_unchanged(&schema, try std.fmt.allocPrint(env.arena(), words, .{""}));
    // An index is of a table, a view is no less someone's than a table.
    try env.tool("CREATE INDEX by_name ON items (name); CREATE VIEW v AS SELECT 1;");
    const more = try std.fmt.allocPrint(env.arena(), words, .{" and 2 more"});
    try env.refuses_unchanged(&schema, more);
    try env.refuses_unchanged(&Schema.empty, more);
}

const locked_title = "error[database_locked]: app.db is locked by another program\n";
const locked_rest = "  = why: something other than a server holds it: the sqlite3 tool with a " ++
    "transaction open, " ++
    "or a backup being made\n" ++
    "  = help: end it, then start again\n";

test "migrations: refused, a database another program has locked" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    // Locked for reading too: a database that has no -wal yet.
    const holder = try env.tool_open();
    defer _ = c.sqlite3_close(holder);

    const hold = "PRAGMA journal_mode=DELETE; CREATE TABLE t (x); BEGIN EXCLUSIVE;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(holder, hold, null, null, null));
    try env.refuses_unchanged(
        &try env.schema(items_1, &one),
        locked_title ++ "  = saved: nothing was changed\n" ++ locked_rest,
    );
    try testing.expectEqual(
        c.SQLITE_OK,
        c.sqlite3_exec(holder, "ROLLBACK; DROP TABLE t;", null, null, null),
    );

    // In WAL mode a reader goes on, so it is met at the first write.
    try env.serves(&try env.schema(items_1, &one));
    const writer = "BEGIN IMMEDIATE;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(holder, writer, null, null, null));
    try testing.expectEqualStrings(
        locked_title ++ "  = saved: nothing of migration 2: it was rolled back whole, and the " ++
            "database is as migration 1 left it\n" ++ locked_rest,
        (try env.start(&try env.schema(items_after_2, &two))).?,
    );
}

test "settings: refused, a database that cannot have SQLite's write-ahead log" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const schema = try env.schema(items_1, &one);
    // SQLite with no shared memory between programs, as on a network
    // file system.
    const shared_none = c.sqlite3_vfs_find("unix-none");
    try testing.expect(shared_none != null);
    // The one a server's connection is opened on is made by the first.
    var first: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, authorizer.open(":memory:", &first, .create));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_close(first));
    const server = c.sqlite3_vfs_find(authorizer.vfs_name);
    const usual = server.*;
    defer server.* = usual;

    server.*.pAppData = shared_none.*.pAppData;

    try env.tool("PRAGMA user_version = 7;");
    try env.refuses_unchanged(&schema, "error[database_setting]: app.db does not take the " ++
        "setting journal_mode = WAL\n" ++
        "  --> journal_mode stayed delete\n" ++
        "  = saved: nothing was changed\n" ++ journal_words);
}

const journal_words = "  = why: in any other mode a program that reads the database stops the " ++
    "server's writes, and a machine that loses power can leave the file damaged\n" ++
    "  = help: SQLite's write-ahead log does not work on a network file system. Take the " ++
    "database to a folder on a disk of this machine: `kissly backup --data=<folder> " ++
    "shop.db`, then `kissly restore --as=<site|trial> --data=<new folder> shop.db`\n";

test "settings: refused, a database the server may not write" {
    // Root may write to any file.
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const schema = try env.schema(items_1, &one);
    try env.tool("PRAGMA user_version = 7;");
    try std.posix.fchmodat(env.tmp.dir.fd, "app.db", 0o444, 0);
    try env.refuses_unchanged(&schema, "error[database_not_writable]: this user may not write " ++
        "app.db\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: attempt to write a readonly database\n" ++
        "  = why: the server saves to it, and to files it makes beside it\n" ++
        "  = help: `ls -la .` says whose they are: run the server as that user. If the disk is " ++
        "read-only, `findmnt -T app.db` says so\n");
}

test "settings: refused, a database another program reads in another mode" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const reader = try env.tool_open();
    defer _ = c.sqlite3_close(reader);

    const read = "CREATE TABLE t (x); DROP TABLE t; BEGIN; SELECT count(*) FROM sqlite_master;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(reader, read, null, null, null));
    try env.refuses_unchanged(
        &try env.schema(items_1, &one),
        locked_title ++ "  = saved: nothing was changed\n" ++ locked_rest,
    );
}

test "settings: one SQLite answers otherwise for is refused by its name" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    var storage = try Storage.open(env.path);
    defer storage.deinit();

    // Each set wrong by hand, as nothing but a different SQLite would
    // leave them, is set right by a start.
    const wrong = "PRAGMA synchronous=OFF; PRAGMA foreign_keys=OFF; " ++
        "PRAGMA ignore_check_constraints=ON;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(storage.db, wrong, null, null, null));
    try testing.expectEqual(null, storage.settings_begin());
    migrations.settings_assert(storage.db);

    // The words of the others.
    const schema = try env.schema(items_1, &one);
    const refusal: migrations.Refusal = .{ .reason = .{ .setting = .{
        .setting = &migrations.settings[1],
        .kept = migrations.Message.init("0"),
        .message = migrations.Message.init(""),
    } } };
    try testing.expectEqualStrings(
        "error[database_setting]: app.db does not take the setting foreign_keys = ON\n" ++
            "  --> foreign_keys stayed 0\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: without it a REFERENCES in schema.sql refuses nothing\n" ++
            "  = help: this server was built with an SQLite that cannot do it: build it with " ++
            "the one the framework carries, then start again\n",
        try env.text(&refusal, &schema),
    );
    // A full disk is not a setting's fault, and has its own words.
    const full: migrations.Refusal = .{ .reason = .{ .disk = .{
        .fault = .disk_full,
        .message = migrations.Message.init("database or disk is full"),
    } } };
    try testing.expectEqualStrings(
        "error[disk_full]: the disk of app.db is full\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: database or disk is full\n" ++
            "  = why: nothing is wrong with the database: every row that was saved is there\n" ++
            "  = help: make room on that disk (`df -h` shows what is free), then start again. " ++
            "Delete no file whose name begins with the database's: saved rows are in them\n",
        try env.text(&full, &schema),
    );
}

test "migrations: refused, a record that is not what the server writes" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const schema = try env.schema(items_after_2, &two);
    try env.serves(&schema);
    const words = "error[database_unrecorded]: app.db's record of migrations cannot be read\n" ++
        "  --> the table framework_migrations\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: {s}\n" ++
        "  = why: the table is the server's own, and it did not write it so: it cannot tell " ++
        "what was applied\n" ++
        "  = help: " ++ restore_words ++ "\n";
    const damages = [_]struct { [:0]const u8, []const u8 }{
        .{
            "UPDATE framework_migrations SET name = 'x' WHERE number = 2;",
            "row 2 does not hold what the server writes",
        },
        .{
            "UPDATE framework_migrations SET name = '0002_add_weight.sql' WHERE number = 2; " ++
                "DELETE FROM framework_migrations WHERE number = 1;",
            "migration 1 is absent and migration 2 is there",
        },
        // Empty is damaged, never "no record".
        .{ "DELETE FROM framework_migrations;", "the table is there and has no row" },
        .{
            "ALTER TABLE framework_migrations RENAME COLUMN digest TO hash;",
            "no such column: digest",
        },
    };
    for (damages) |damage| {
        try env.tool(damage[0]);
        const wanted = try std.fmt.allocPrint(env.arena(), words, .{damage[1]});
        try env.refuses_unchanged(&schema, wanted);
    }
}

test "migrations: refused, tables that something else changed" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const more = items_1 ++ "CREATE INDEX by_name ON items (name);\nCREATE TABLE tags (t TEXT);\n";
    const schema = try env.schema(more, &.{.{ "0001_initial.sql", more }});
    try env.serves(&schema);
    // SQLite's own, and the framework's, are not the project's.
    try env.tool("ANALYZE; CREATE TABLE framework_other (x);");
    try env.serves(&schema);
    try env.tool("ALTER TABLE items ADD COLUMN weight INTEGER; DROP INDEX by_name; " ++
        "CREATE VIEW seen AS SELECT 1;");
    try env.refuses_unchanged(
        &schema,
        "error[tables_changed]: the tables of app.db are not as migration 1 left them\n" ++
            "  --> index `by_name` is gone; table `items` was changed; view `seen` was added\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: something other than a migration changed them, and the server and its " ++
            "next migration were written for the tables as they were\n" ++
            "  = help: undo it with the sqlite3 tool (the table framework_schema has each as it " ++
            "was), and write the change as a migration\n",
    );
}

test "migrations: refused, a file that is no database" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.tmp.dir.writeFile(.{ .sub_path = "app.db", .data = "not a database, " ** 64 });
    try env.refuses_unchanged(
        &try env.schema(items_1, &one),
        "error[not_a_database]: app.db is not a database\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: file is not a database\n" ++
            "  = why: the file does not begin as an SQLite database does: another file is in " ++
            "its place, or its beginning was written over\n" ++
            "  = help: if this is the wrong folder, correct --data. If it is the right one, " ++
            restore_words ++ "\n",
    );
}

test "migrations: what a script may not hold, and what it may" {
    const Case = struct { sql: []const u8, refused: ?migrations.ScriptFailure.Reason };
    const cases = [_]Case{
        .{ .sql = "BEGIN;", .refused = .denied },
        .{ .sql = "COMMIT;", .refused = .denied },
        .{ .sql = "END;", .refused = .denied },
        .{ .sql = "ROLLBACK;", .refused = .denied },
        .{ .sql = "SAVEPOINT s;", .refused = .denied },
        .{ .sql = "RELEASE s;", .refused = .denied },
        .{ .sql = "ATTACH ':memory:' AS other;", .refused = .denied },
        .{ .sql = "DETACH main;", .refused = .denied },
        .{ .sql = "PRAGMA foreign_keys = ON;", .refused = .denied },
        .{ .sql = "PRAGMA writable_schema = ON;", .refused = .denied },
        .{ .sql = "PRAGMA journal_mode = DELETE;", .refused = .denied },
        .{ .sql = "PRAGMA user_version;", .refused = .denied },
        .{ .sql = "PRAGMA QUICK_CHECK(\"framework_log\");", .refused = .denied },
        .{ .sql = "CREATE TEMP TABLE t (x);", .refused = .denied },
        .{ .sql = "CREATE TEMP VIEW t AS SELECT 1;", .refused = .denied },
        .{ .sql = "CREATE TABLE Framework_mine (x);", .refused = .denied },
        .{ .sql = "DROP TABLE framework_log;", .refused = .denied },
        .{ .sql = "INSERT INTO framework_log VALUES (1);", .refused = .denied },
        .{ .sql = "SELECT * FROM framework_log;", .refused = .denied },
        .{ .sql = "ALTER TABLE items RENAME TO framework_mine;", .refused = .reserved_name },
        .{ .sql = "VACUUM;", .refused = .statement },
        .{ .sql = "INSERT OR ROLLBACK INTO items VALUES (1, NULL);", .refused = .constraint },
        .{ .sql = "SELEC 1;", .refused = .statement },
        .{ .sql = "SELECT 1;\x00", .refused = .statement },
        .{ .sql = "PRAGMA quick_check;", .refused = null },
        .{ .sql = "CREATE INDEX i ON items (id || ''); REINDEX i;", .refused = null },
        // SQLite runs quick_check itself for these two.
        .{ .sql = "ALTER TABLE items ADD COLUMN n INTEGER CHECK (n > 0);", .refused = null },
        .{ .sql = "ALTER TABLE exact ADD COLUMN n INTEGER NOT NULL DEFAULT 0;", .refused = null },
        .{ .sql = "ALTER TABLE items RENAME TO things;", .refused = null },
        .{ .sql = "DROP TABLE items;", .refused = null },
        .{ .sql = "SELECT 1; -- after", .refused = null },
    };
    for (cases) |case| {
        for ([_]migrations.Purpose{ .start, .build }) |purpose| {
            const db = try script_database();
            defer _ = c.sqlite3_close(db);

            const reason = migrations.script_apply(db, case.sql, purpose);
            errdefer std.debug.print("{s}\n", .{case.sql});
            try testing.expectEqual(case.refused == null, reason == null);
            if (case.refused) |wanted| try testing.expectEqual(wanted, reason.?.failed.reason);
        }
    }
}

fn script_database() !*c.sqlite3 {
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
    const made = items_1 ++ "INSERT INTO items VALUES (5, 'a');" ++
        "CREATE TABLE exact (id INTEGER PRIMARY KEY) STRICT; INSERT INTO exact VALUES (1);" ++
        "CREATE TABLE framework_log (id INTEGER); BEGIN;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, made, null, null, null));
    return db.?;
}

test "migrations: the build refuses a column SQLite adds only to an empty table" {
    const refused = [_][]const u8{
        "n INTEGER NOT NULL",
        "n TEXT DEFAULT CURRENT_TIMESTAMP",
        "n TEXT DEFAULT CURRENT_DATE",
        "n TEXT DEFAULT CURRENT_TIME",
        "n INTEGER DEFAULT (1 + 1)",
        "n INTEGER GENERATED ALWAYS AS (id * 2) STORED",
        "n INTEGER REFERENCES items (id) DEFAULT 1",
        "n INTEGER NOT NULL DEFAULT 1 REFERENCES items (id)",
    };
    const allowed = [_][]const u8{
        "n INTEGER",
        "n INTEGER NOT NULL DEFAULT 0",
        "n INTEGER GENERATED ALWAYS AS (id * 2) VIRTUAL",
        "n INTEGER REFERENCES items (id)",
        "n INTEGER REFERENCES items (id) DEFAULT NULL",
    };
    inline for (.{ refused, allowed }, .{ true, false }) |columns, is_refused| {
        for (columns) |column| {
            var buffer: [256]u8 = undefined;
            const sql = try std.fmt.bufPrint(&buffer, "ALTER TABLE t ADD COLUMN {s};", .{column});
            errdefer std.debug.print("{s}\n", .{sql});

            // On an empty table, SQLite runs every one of them.
            const db = try script_database();
            defer _ = c.sqlite3_close(db);

            const make = "CREATE TABLE t (id INTEGER PRIMARY KEY);";
            try testing.expectEqual(null, migrations.script_apply(db, make, .build));
            const reason = migrations.script_apply(db, sql, .build);
            try testing.expectEqual(is_refused, reason != null);
            if (reason) |said| {
                try testing.expectEqual(.needs_empty_table, said.failed.reason);
                try testing.expect(said.failed.message.len > 0);
            }
        }
    }
}

const rebuild = "CREATE TABLE items_new (id INTEGER PRIMARY KEY, name TEXT NOT NULL " ++
    "CHECK (name != ''));\n" ++
    "INSERT INTO items_new SELECT id, name FROM items;\n" ++
    "DROP TABLE items;\n" ++
    "ALTER TABLE items_new RENAME TO items;\n";

test "migrations: a parent table is made again and its children are kept" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(family_1, &family));
    try env.tool("INSERT INTO items VALUES (1, 'a'); INSERT INTO lines VALUES (1);");
    const files = family ++ [_]File{.{ "0002_names.sql", rebuild }};
    try env.serves(&try env.schema(family_1, &files));
    // Were foreign keys checked, the DROP would have deleted it.
    try env.expect("1", "SELECT item FROM lines;");
    try env.expect(
        "1",
        "SELECT sql LIKE '%REFERENCES items (id)%' FROM sqlite_master WHERE name = 'lines';",
    );
}

test "migrations: a table a view reads is made again only with the view dropped first" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const view = "CREATE VIEW names AS SELECT name FROM items;\n";
    const first = [_]File{.{ "0001_initial.sql", items_1 ++ view }};
    try env.serves(&try env.schema(items_1 ++ view, &first));
    const refusal = (try env.start(&try env.schema(
        items_1 ++ view,
        &(first ++ [_]File{.{ "0002_names.sql", rebuild }}),
    ))).?;
    for ([_][]const u8{
        "\n  --> migrations/0002_names.sql:4\n",
        "\n  = cause: error in view names: no such table: main.items\n",
    }) |line| try testing.expect(std.mem.indexOf(u8, refusal, line) != null);
    const dropped = "DROP VIEW names;\n" ++ rebuild ++ view;
    try env.serves(&try env.schema(
        items_1 ++ view,
        &(first ++ [_]File{.{ "0002_names.sql", dropped }}),
    ));
}

const Steps = struct {
    var db: ?*c.sqlite3 = null;
    var recorded_synchronous: i64 = -1;
    var committed_wal_size: i64 = -1;
    var checkpointed_wal_size: i64 = -1;
    var dir: std.fs.Dir = undefined;

    fn seen(step: migrations.Stop) void {
        switch (step) {
            .recorded => recorded_synchronous = integer("PRAGMA synchronous;"),
            .committed => committed_wal_size = wal_size(),
            .checkpointed => checkpointed_wal_size = wal_size(),
            else => {},
        }
    }

    fn integer(sql: [:0]const u8) i64 {
        var stmt: ?*c.sqlite3_stmt = null;
        assert(c.sqlite3_prepare_v2(db.?, sql, -1, &stmt, null) == c.SQLITE_OK);
        defer _ = c.sqlite3_finalize(stmt);

        assert(c.sqlite3_step(stmt) == c.SQLITE_ROW);
        return c.sqlite3_column_int64(stmt, 0);
    }

    fn wal_size() i64 {
        return @intCast((dir.statFile("app.db-wal") catch unreachable).size);
    }
};

test "migrations: committed to the disk, and SQLite's -wal given back after each" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.serves(&try env.schema(items_1, &one));
    var storage = try Storage.open(env.path);
    defer storage.deinit();

    try testing.expectEqual(null, storage.settings_begin());
    Steps.db = storage.db;
    Steps.dir = env.tmp.dir;
    migrations.test_stop = Steps.seen;
    defer migrations.test_stop = null;

    const schema = try env.schema(items_after_2, &two);
    try testing.expectEqual(null, migrations.migrate(storage.db, &schema, &.{}));
    const full = 2;
    const normal = 1;
    try testing.expectEqual(full, Steps.recorded_synchronous);
    try testing.expect(Steps.committed_wal_size > 0);
    try testing.expectEqual(0, Steps.checkpointed_wal_size);
    try testing.expectEqual(normal, Steps.integer("PRAGMA synchronous;"));
}

test "migrations: names, numbers, digests" {
    const valid = [_][]const u8{
        "0001_a.sql",
        "0123_add_weight_2.sql",
        "0002_" ++ "a" ** 64 ++ ".sql",
    };
    const invalid = [_][]const u8{
        "",            "0001.sql",   "0001_.sql",      "1_a.sql",    "00001_a.sql",
        "0001_A.sql",  "0001-a.sql", "0001_a b.sql",   "0001_a",     "0001_a.SQL",
        "0001_a.sql~", "000a_a.sql", "0001_a.sql.bak", "a001_a.sql", "0002_" ++ "a" ** 65 ++ ".sql",
    };
    for (valid) |name| try testing.expect(migrations.name_valid(name));
    for (invalid) |name| try testing.expect(!migrations.name_valid(name));
    try testing.expectEqual(@as(u16, 123), migrations.name_number("0123_add_weight_2.sql"));

    var edited = comptime migrations.test_schema(items_1);
    try testing.expectEqual(null, migrations.digests_verify(&edited));
    edited.sql = items_1 ++ " ";
    try testing.expectEqualStrings("schema.sql", migrations.digests_verify(&edited).?);
    edited = comptime migrations.test_schema(items_1);
    var list = [_]Migration{edited.migrations[0]};
    list[0].sql = items_2;
    edited.migrations = &list;
    try testing.expectEqualStrings("0001_initial.sql", migrations.digests_verify(&edited).?);
}
