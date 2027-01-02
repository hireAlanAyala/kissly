//! The framework's own writes that say a refusal with
//! `Storage.own_write_failed`, each met by what can refuse it: another
//! program's lock, and a disk with no room (SQLite's own refusal, by a
//! database that may grow no further). After each the storage is as a
//! caller needs it: a transaction that was open is the caller's to roll
//! back, a write with none round it leaves nothing behind, and the next
//! transaction begins and saves. A database in a file, and a second
//! connection for the other program. The server's side, which makes the
//! write later: `sim_sidecar_packs.zig`.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const storage_file = @import("storage.zig");
const storage_packs = @import("storage_packs.zig");
const c = @import("sqlite.zig").c;

const Storage = storage_file.SqliteStorageType(null);

/// Longer than a row that fills a table (`Env.fill`): it does not fit in
/// what the last of those left free.
const file_kept = "kept" ++ "k" ** 60;
const file_held = "held" ++ "h" ** 60;
const held_op = 7;

const Write = enum {
    marker,
    revoke,
    claim,
    delete,
    hold,
    holds_end,
    /// With no transaction round it, as the server lets go what a
    /// dispatch held that its log no longer has (`holds_sweep`).
    holds_end_alone,

    fn alone(write: Write) bool {
        return write == .holds_end_alone;
    }

    /// The table whose page has no room when the write finds the disk
    /// full. Null: the write changes a row where it is and needs no
    /// page, so a database that cannot grow does not refuse it.
    fn table(write: Write) ?[]const u8 {
        return switch (write) {
            .marker => null,
            .revoke => "framework_revoked (user, before_ms) VALUES (x'{x:0>32}', 1)",
            .claim => "framework_packs (file) VALUES ('a{d:0>7}')",
            .hold => "framework_pack_holds (op, dispatch, file) VALUES (900, 0, 'a{d:0>7}')",
            .delete, .holds_end, .holds_end_alone => "framework_packs_deleted " ++
                "(file, at_ms, state) VALUES ('a{d:0>7}', 1, 2)",
        };
    }
};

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
        env.storage = try Storage.init(env.path);
        errdefer env.storage.deinit();
        const storage = &env.storage;
        const key: [32]u8 = @splat(1);
        try testing.expectEqual(null, storage.packs_create(&key));
        _ = try storage.packs_begin();
        storage.log_identity_create(1);
        // What `delete` and `holds_end` are about.
        storage.begin();
        try testing.expect(storage.pack_claim(file_kept));
        try testing.expect(storage_packs.hold(storage, file_held, held_op, 0));
        storage.commit();
        // The lock is not waited for: a second for each write otherwise.
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_busy_timeout(storage.db, 0));
        var other: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(env.path, &other));
        env.other = other.?;
    }

    fn deinit(env: *Env) void {
        assert(c.sqlite3_close(env.other) == c.SQLITE_OK);
        env.storage.deinit();
        env.tmp.cleanup();
    }

    fn other_runs(env: *Env, sql: [*:0]const u8) !void {
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(env.other, sql, null, null, null));
    }

    /// Whether SQLite took the write.
    fn run(env: *Env, write: Write) bool {
        const storage = &env.storage;
        return switch (write) {
            .marker => storage.log_marker_advance(storage.log_marker_op + 1, 1),
            .revoke => storage.revoke_write(77, 1_000, 0),
            .claim => storage.pack_claim("claimed" ++ "c" ** 60),
            .delete => storage_packs.delete(storage, file_kept, 1_000) != .refused,
            .hold => storage_packs.hold(storage, "other" ++ "o" ** 60, 8, 0),
            .holds_end,
            .holds_end_alone,
            => storage_packs.holds_end(storage, held_op, 0, 1_000) != .refused,
        };
    }

    /// The database grows no further, and the page of `table` has no
    /// room for a row: rows as small as they come, each after the last,
    /// until SQLite refuses one.
    fn fill(env: *Env, comptime table: []const u8) !void {
        const storage = &env.storage;
        storage.script_execute_framework("PRAGMA max_page_count = 1;");
        storage_file.framework_statement_begin();
        defer storage_file.framework_statement_end();

        for (1..100_000) |number| {
            var buffer: [256]u8 = undefined;
            const sql = try std.fmt.bufPrintZ(&buffer, "INSERT INTO " ++ table ++ ";", .{number});
            const code = c.sqlite3_exec(storage.db, sql, null, null, null);
            if (code == c.SQLITE_OK) continue;
            try testing.expectEqual(c.SQLITE_FULL, code);
            return;
        }
        return error.TableNeverFull;
    }

    /// The write, refused: what the storage is left with.
    fn refused(env: *Env, write: Write, words: []const u8) !void {
        const storage = &env.storage;
        if (!write.alone()) storage.begin();
        try testing.expect(!env.run(write));
        try testing.expect(std.mem.indexOf(u8, storage.write_failure(), words) != null);
        if (write.alone()) {
            // Nothing to roll back, and nothing that says there is.
            try testing.expect(!storage.in_transaction());
            try testing.expect(!storage.raw_rolled_back);
        } else {
            // SQLite may have ended it (a full disk): `rollback` knows.
            try testing.expectEqual(!storage.in_transaction(), storage.raw_rolled_back);
            storage.rollback();
        }
        try testing.expect(!storage.raw_rolled_back);
    }

    /// The same write, when what refused it is over: made and saved. For
    /// the one with no transaction, a save after it too: the `begin` that
    /// stopped the server.
    fn made(env: *Env, write: Write) !void {
        const storage = &env.storage;
        if (!write.alone()) storage.begin();
        try testing.expect(env.run(write));
        if (!write.alone()) storage.commit();
        storage.begin();
        try testing.expect(storage.pack_claim("after" ++ "a" ** 60));
        storage.commit();
    }
};

test "own writes: another program's lock at each: refused, nothing left, and made when it is free" {
    for (std.enums.values(Write)) |write| {
        errdefer std.debug.print("{s}\n", .{@tagName(write)});
        var env: Env = undefined;
        try env.init();
        defer env.deinit();

        try env.other_runs("BEGIN IMMEDIATE;");
        try env.refused(write, "database is locked");
        try env.other_runs("ROLLBACK;");
        try env.made(write);
        const ends = write == .holds_end or write == .holds_end_alone;
        try testing.expectEqual(!ends, storage_packs.held(&env.storage, file_held));
    }
}

test "own writes: no room at each: refused, nothing left, and made when there is room" {
    inline for (comptime std.enums.values(Write)) |write| {
        if (comptime write.table()) |table| {
            errdefer std.debug.print("{s}\n", .{@tagName(write)});
            var env: Env = undefined;
            try env.init();
            defer env.deinit();

            try env.fill(table);
            try env.refused(write, "database or disk is full");
            env.storage.script_execute_framework("PRAGMA max_page_count = 1000000;");
            try env.made(write);
        }
    }
}
