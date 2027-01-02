//! What must hold of the reads the storage holds (`Storage.reads_hold`,
//! `docs/internal/decision-reads-hold.md`): when the hold begins, every
//! place that ends it, what a read sees meanwhile and after, what another
//! program can do beside it, and what a failure leaves. A database in a
//! file, and a second connection for the other program. The server's own
//! ends (the mutation turn, its wait): `sim_sidecar_concurrency.zig`.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const storage_packs = @import("storage_packs.zig");
const c = @import("sqlite.zig").c;

const Storage = @import("storage.zig").SqliteStorage;

const tables = "CREATE TABLE entry (id INTEGER PRIMARY KEY, body TEXT);" ++
    "INSERT INTO entry VALUES (1, 'a');";

const Row = struct { n: i64 };
const count_sql = "SELECT count(*) AS n FROM entry;";
const list_sql = "SELECT id AS n FROM entry ORDER BY id LIMIT 4;";

const Env = struct {
    tmp: testing.TmpDir,
    path_buffer: [std.fs.max_path_bytes]u8,
    path: [:0]const u8,
    storage: Storage,
    /// The other program.
    other: *c.sqlite3,

    fn init(env: *Env) !void {
        env.tmp = testing.tmpDir(.{});
        errdefer env.tmp.cleanup();
        var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const folder = try env.tmp.dir.realpath(".", &folder_buffer);
        env.path = try std.fmt.bufPrintZ(&env.path_buffer, "{s}/app.db", .{folder});
        env.storage = try Storage.init(env.path, null);
        errdefer env.storage.deinit();
        env.storage.script_execute(tables);
        env.storage.changes_check();
        var other: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(env.path, &other));
        env.other = other.?;
    }

    fn deinit(env: *Env) void {
        assert(c.sqlite3_close(env.other) == c.SQLITE_OK);
        env.storage.deinit();
        env.tmp.cleanup();
    }

    fn count(env: *Env) !i64 {
        return (env.storage.query(Row, count_sql, .{}) orelse return error.QueryFailed).n;
    }

    /// The other program saves a row.
    fn other_adds(env: *Env, id: u32) !void {
        var buffer: [128]u8 = undefined;
        const sql = try std.fmt.bufPrintZ(&buffer, "INSERT INTO entry VALUES ({d}, 'o');", .{id});
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(env.other, sql, null, null, null));
    }

    /// The other program moves the whole -wal into the database and cuts
    /// it, waiting for nobody: whether it could.
    fn other_checkpoints(env: *Env) !bool {
        var stmt: ?*c.sqlite3_stmt = null;
        const sql = "PRAGMA wal_checkpoint(TRUNCATE);";
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(env.other, sql, -1, &stmt, null));
        defer _ = c.sqlite3_finalize(stmt);

        try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(stmt));
        return c.sqlite3_column_int(stmt, 0) == 0;
    }

    fn wal_size(env: *Env) !u64 {
        const stat = try env.tmp.dir.statFile("app.db-wal");
        return stat.size;
    }

    /// Held, and by the statement; or neither.
    fn expect_held(env: *Env, held: bool) !void {
        const storage = &env.storage;
        try testing.expectEqual(held, storage.reads_held);
        try testing.expectEqual(held, c.sqlite3_stmt_busy(storage.reads_hold_stmt) != 0);
        const state: c_int = if (held) c.SQLITE_TXN_READ else c.SQLITE_TXN_NONE;
        if (!storage.in_transaction()) {
            try testing.expectEqual(state, c.sqlite3_txn_state(storage.db, null));
        }
    }
};

test "reads hold: begins at a query outside a transaction, never in one, and not before" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    try env.expect_held(false);
    // A handler's query of each kind, and a worker's.
    var buffer: [256]u8 = undefined;
    for (0..4) |kind| {
        switch (kind) {
            0 => try testing.expectEqual(@as(i64, 1), try env.count()),
            1 => try testing.expect(storage.query_all(Row, 4, list_sql, .{}) != null),
            2 => try testing.expect(
                storage.query_raw(count_sql, &.{}, 0, .query, &buffer) != null,
            ),
            3 => try testing.expect(
                storage.query_raw_worker(count_sql, &.{}, 0, .query_all, &buffer) != null,
            ),
            else => unreachable,
        }
        try env.expect_held(true);
        storage.reads_release();
        try env.expect_held(false);
        // Twice changes nothing.
        storage.reads_release();
        try env.expect_held(false);
    }

    // A transaction's reads are its own: they see its writes, and are
    // let go by its end.
    storage.begin();
    try testing.expect(storage.execute("INSERT INTO entry VALUES (2, 'b');", .{}));
    try testing.expectEqual(@as(i64, 2), try env.count());
    try env.expect_held(false);
    storage.commit();
    try env.expect_held(false);
    try testing.expectEqual(c.SQLITE_TXN_NONE, c.sqlite3_txn_state(storage.db, null));
    try testing.expectEqual(@as(i64, 2), try env.count());
    try env.expect_held(true);
}

test "reads hold: a database in memory is held and let go as one in a file" {
    var storage = try Storage.init(":memory:", null);
    defer storage.deinit();

    var buffer: [256]u8 = undefined;
    try testing.expect(storage.query_raw("SELECT 1 AS n;", &.{}, 0, .query, &buffer) != null);
    try testing.expect(storage.reads_held);
    storage.changes_check();
    try testing.expect(!storage.reads_held);
}

test "reads hold: every write, begin, checkpoint and tick outside a transaction lets go" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    const key: [32]u8 = @splat(1);
    // Once in a database's life, so before the rest and not among them.
    try testing.expect(try env.count() > 0);
    try env.expect_held(true);
    try env.other_adds(99);
    try testing.expectEqual(null, storage.packs_create(&key));
    try env.expect_held(false);
    _ = try storage.packs_begin();

    const Ender = enum {
        begin,
        execute,
        execute_raw,
        script,
        tick,
        lock_asked,
        pack_hour,
        pack_hours_forget,
        packs_erased,
        packs_sync,
        packs_put_back,
        packs_holds_end,
    };
    for (std.enums.values(Ender)) |ender| {
        errdefer std.debug.print("{s}\n", .{@tagName(ender)});
        try testing.expect(try env.count() > 0);
        try env.expect_held(true);
        // The state held is no longer the newest: a write begun from it
        // would be refused.
        try env.other_adds(100 + @as(u32, @intFromEnum(ender)));
        switch (ender) {
            .begin => {
                storage.begin();
                try env.expect_held(false);
                try testing.expect(storage.execute("UPDATE entry SET body = 'c';", .{}));
                storage.commit();
            },
            .execute => try testing.expect(storage.execute("UPDATE entry SET body = 'd';", .{})),
            .execute_raw => try testing.expect(
                storage.execute_raw("UPDATE entry SET body = 'e';", &.{}, 0),
            ),
            .script => storage.script_execute("UPDATE entry SET body = 'f';"),
            .tick => {
                const counter = storage.commits.counter;
                storage.changes_check();
                // The other program's save was seen.
                try testing.expect(storage.commits.counter != counter);
            },
            .lock_asked => try testing.expect(storage.write_lock_free()),
            .pack_hour => try testing.expect(storage.pack_hour_begin(10, 7)),
            .pack_hours_forget => try testing.expect(storage.pack_hours_forget()),
            .packs_erased => _ = storage_packs.erased(storage, "a"),
            .packs_sync => try testing.expect(storage_packs.sync(storage)),
            .packs_put_back => _ = storage_packs.put_back(storage, 1, .trial),
            // No dispatch holds a file: its write changes no row, and is
            // a write all the same.
            .packs_holds_end => _ = storage_packs.holds_end(storage, 1, 0, 1),
        }
        try env.expect_held(false);
    }
}

test "reads hold: the reads held are of one state, and the next see another program's save" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    try testing.expectEqual(@as(i64, 1), try env.count());
    try env.other_adds(2);
    // Of the state held: a total and a list read one after the other fit.
    try testing.expectEqual(@as(i64, 1), try env.count());
    storage.reads_release();
    try testing.expectEqual(@as(i64, 2), try env.count());

    // This connection's own save is in every state held after it.
    storage.begin();
    try testing.expect(storage.execute("INSERT INTO entry VALUES (3, 'c');", .{}));
    storage.commit();
    try testing.expectEqual(@as(i64, 3), try env.count());
}

test "reads hold: another program's checkpoint is kept back while held, and no longer" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    try testing.expect(try env.other_checkpoints());
    try testing.expectEqual(@as(i64, 1), try env.count());
    try env.other_adds(2);
    // The state held is older than the -wal's end.
    try testing.expect(!try env.other_checkpoints());
    try testing.expect(try env.wal_size() > 0);
    // As the server lets go before it waits (`Server.wait_next`).
    storage.reads_release();
    try testing.expect(try env.other_checkpoints());
    try testing.expectEqual(@as(u64, 0), try env.wal_size());
    try testing.expectEqual(@as(i64, 2), try env.count());
}

test "reads hold: the -wal does not grow under pages and saves without pause" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    // SQLite moves the -wal into the database after 1000 pages, and
    // begins it again when no reader is in it.
    const page_size = 4096;
    const wal_size_max = 2 * 1000 * (page_size + 24);
    const insert = "INSERT INTO entry (body) VALUES (printf('%.*c', 3000, 'x'));";
    var saves: u32 = 0;
    while (saves < 6000) : (saves += 1) {
        try testing.expect(try env.count() > 0);
        try testing.expect(storage.reads_held);
        storage.begin();
        try testing.expect(storage.execute(insert, .{}));
        try testing.expect(try env.count() > 0);
        storage.commit();
        try testing.expect(try env.wal_size() <= wal_size_max);
    }
    try testing.expectEqual(@as(i64, 6001), try env.count());
}

test "reads hold: a query that fails while held leaves the hold, and its release is whole" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    storage.script_execute("INSERT INTO entry VALUES (2, 'b');");
    try testing.expectEqual(@as(i64, 2), try env.count());
    var buffer: [256]u8 = undefined;
    const failing = [_][]const u8{
        // A second row where one is asked for: stopped at a row.
        "SELECT id FROM entry ORDER BY id;",
        // Fails in its step.
        "SELECT abs(-9223372036854775807 - id) FROM entry;",
        // Not SQL: fails before any step.
        "SELECT FROM;",
    };
    for (failing) |sql| {
        try testing.expect(storage.query_raw(sql, &.{}, 0, .query, &buffer) == null);
        try env.expect_held(true);
        try testing.expectEqual(@as(i64, 2), try env.count());
    }
    // `reads_release` asserts that no read transaction is left.
    storage.changes_check();
    try env.expect_held(false);
    try env.other_adds(3);
    try testing.expect(try env.other_checkpoints());
}

test "reads hold: one that cannot be taken leaves each query to read by itself" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const storage = &env.storage;
    // A statement in its place whose step fails, as SQLite fails one for
    // a lock or a fault of the disk.
    var failing: ?*c.sqlite3_stmt = null;
    const sql = "SELECT abs(-9223372036854775807 - 1);";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(storage.db, sql, -1, &failing, null));
    defer _ = c.sqlite3_finalize(failing);

    const hold = storage.reads_hold_stmt;
    storage.reads_hold_stmt = failing.?;
    defer storage.reads_hold_stmt = hold;

    // Each query answers, and each sees the newest: as before there was
    // a hold. Nothing is left held or half begun.
    try testing.expectEqual(@as(i64, 1), try env.count());
    try env.expect_held(false);
    try env.other_adds(2);
    try testing.expectEqual(@as(i64, 2), try env.count());
    try env.expect_held(false);
    storage.changes_check();
    try testing.expectEqual(@as(u32, 0), storage.data_version_unread);
    try testing.expect(try env.other_checkpoints());
}
