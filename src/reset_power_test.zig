//! The machine loses its power while development data is deleted, or made:
//! `tiger-web reset` (`reset_command.zig`) and what `dev` and `create` make
//! afterwards (`create_command.zig`). The real commands are run on real
//! files, and each state that a cut after each of their steps can leave
//! (`framework/testing/power_cut.zig`) is put on the disk and looked at.
//!
//! What must hold of a reset, after every one:
//!
//! - The database is there and whole. It says `development`, and then
//!   nothing of it was deleted; or `resetting`, and then nothing starts on
//!   it or takes its place. `reset` given again ends it.
//! - Or the database is gone, and so is every file that could be taken for
//!   one of it, or for one of the next.
//!
//! And when a command has ended, no cut takes back what it said.

const std = @import("std");
const testing = std.testing;

const PRNG = @import("stdx").PRNG;

const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");
const data_mark = @import("framework/data_mark.zig");
const database_copy = @import("framework/database_copy.zig");
const paths = @import("framework/testing/paths.zig");
const power_cut = @import("framework/testing/power_cut.zig");
const reset_command = @import("reset_command.zig");
const c = @import("framework/sqlite.zig").c;

const name = data_folder.database_name;
const packs = name ++ ".packs";

/// Files of the data, beside the database, SQLite's two apart: all go.
const files_ours = [_][]const u8{
    name ++ ".wal",
    packs ++ "/unfinished-1",
    packs ++ "/unfinished-2",
};
const file_kept = name ++ ".failures";
const file_not_ours = packs ++ "/notes.txt";
const rows_count = 40;

const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    /// Where the command runs.
    data: []const u8,
    /// Where each state is put. In the machine's temporary directory, which
    /// most have in memory: the commands run on each sync ten times.
    cut: []const u8,
    cut_buffer: [paths.path_max]u8 = undefined,
    prng: PRNG,
    recorder: power_cut.Recorder = undefined,
    /// The states of each kind that were met.
    met: std.EnumArray(enum { development, resetting, site, gone }, u32) = .initFill(0),

    fn init(env: *Env) !void {
        env.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .data = undefined,
            .cut = undefined,
            .prng = PRNG.from_seed_testing(),
        };
        const root = try env.tmp.dir.realpathAlloc(env.arena(), ".");
        env.data = try std.fs.path.join(env.arena(), &.{ root, "data" });
        env.cut = paths.temporary(&env.cut_buffer, "reset_power", "");
        try env.tmp.dir.makeDir("data");
    }

    fn deinit(env: *Env) void {
        std.fs.cwd().deleteTree(env.cut) catch {};
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn arena(env: *Env) std.mem.Allocator {
        return env.arena_state.allocator();
    }

    /// The data of a `dev` that was killed: rows in SQLite's -wal still.
    fn fill(env: *Env) !void {
        const nowhere = std.io.null_writer.any();
        try create_command.create_development(env.arena(), nowhere, env.data);
        const db = try open(env.arena(), env.data);
        var off: c_int = 0;
        const keep = c.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE;
        _ = c.sqlite3_db_config(db, keep, @as(c_int, 1), &off);
        try run(db, "CREATE TABLE probe (n INTEGER, text TEXT); WITH RECURSIVE counted(n) AS " ++
            "(SELECT 1 UNION ALL SELECT n + 1 FROM counted WHERE n < 40) " ++
            "INSERT INTO probe SELECT n, hex(zeroblob(200)) FROM counted;");
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_close(db));
        try env.file_write(env.data, packs, null);
        for (files_ours ++ [_][]const u8{file_kept}) |path| {
            try env.file_write(env.data, path, path);
        }
        const saved = try env.tmp.dir.statFile("data/" ++ name ++ "-wal");
        try testing.expect(saved.size > 0);
    }

    fn file_write(env: *Env, folder: []const u8, path: []const u8, content: ?[]const u8) !void {
        const full = try std.fs.path.join(env.arena(), &.{ folder, path });
        const text = content orelse return std.fs.cwd().makeDir(full);
        try std.fs.cwd().writeFile(.{ .sub_path = full, .data = text });
    }

    fn state_write(env: *Env, state: power_cut.State) !void {
        try std.fs.cwd().deleteTree(env.cut);
        try std.fs.cwd().makeDir(env.cut);
        for (state) |entry| try env.file_write(env.cut, entry.path, entry.content);
    }

    fn there(env: *Env, path: []const u8) !bool {
        const full = try std.fs.path.join(env.arena(), &.{ env.cut, path });
        std.fs.cwd().access(full, .{}) catch return false;
        return true;
    }

    /// Whose the database is that a cut left, which has to be whole.
    fn mark_whole(env: *Env, rows: bool) !data_mark.Found {
        const path = try data_folder.database_path(env.arena(), env.cut);
        var failure: database_copy.Failure = .{};
        const db = try database_copy.source_open(path, &failure);
        defer _ = c.sqlite3_close(db);

        try testing.expectEqualStrings("ok", try value(env.arena(), db, "PRAGMA integrity_check;"));
        if (rows) {
            const count = try value(env.arena(), db, "SELECT count(*) FROM probe;");
            try testing.expectEqual(rows_count, try std.fmt.parseInt(u32, count, 10));
        }
        return data_mark.read(db);
    }

    fn nothing_left(env: *Env) !void {
        for (files_ours ++ [_][]const u8{ name, name ++ "-wal", name ++ "-shm" }) |path| {
            errdefer std.debug.print("still there: {s}\n", .{path});
            try testing.expect(!try env.there(path));
        }
        try testing.expect(try env.there(file_kept));
    }

    fn reset_again(env: *Env) !void {
        const nowhere = std.io.null_writer.any();
        try reset_command.reset(env.arena(), nowhere, nowhere, env.cut);
        try env.nothing_left();
    }

    /// After a cut in a reset.
    fn reset_check(env: *Env, state: power_cut.State) !void {
        try env.state_write(state);
        const nowhere = std.io.null_writer.any();
        const kept_not_ours = try env.there(file_not_ours);
        if (try env.there(name)) {
            switch (try env.mark_whole(true)) {
                // A server starts on it, so it is as it was.
                .development => {
                    env.met.getPtr(.development).* += 1;
                    for (files_ours) |path| try testing.expect(try env.there(path));
                },
                .resetting => {
                    env.met.getPtr(.resetting).* += 1;
                    // `dev` makes none in its place, and a start refuses it.
                    try create_command.create_development(env.arena(), nowhere, env.cut);
                    try testing.expectEqual(.resetting, try env.mark_whole(true));
                },
                else => return error.TestUnexpectedResult,
            }
            try env.reset_again();
        } else {
            env.met.getPtr(.gone).* += 1;
            try env.nothing_left();
            try create_command.create_development(env.arena(), nowhere, env.cut);
            try testing.expectEqual(.development, try env.mark_whole(false));
        }
        try testing.expectEqual(kept_not_ours, try env.there(file_not_ours));
    }

    /// After a cut while a database was made beside what is left of another.
    fn create_check(env: *Env, state: power_cut.State) !void {
        try env.state_write(state);
        const nowhere = std.io.null_writer.any();
        if (!try env.there(name)) {
            env.met.getPtr(.gone).* += 1;
            // Most are like one another: the unfinished file, half written.
            if (!env.prng.chance(PRNG.ratio(1, 10))) return;
            try create_command.create_development(env.arena(), nowhere, env.cut);
            try testing.expectEqual(.development, try env.mark_whole(false));
            return;
        }
        // The new one is by itself: SQLite would take the rows of an old
        // -wal into it, and a start would read an old log.
        for ([_][]const u8{ "-wal", ".wal" }) |suffix| {
            const path = try std.mem.concat(env.arena(), u8, &.{ name, suffix });
            errdefer std.debug.print("an old one beside the new database: {s}\n", .{path});
            try testing.expect(!try env.there(path));
        }
        switch (try env.mark_whole(false)) {
            .development => env.met.getPtr(.development).* += 1,
            .site => env.met.getPtr(.site).* += 1,
            else => return error.TestUnexpectedResult,
        }
    }
};

fn open(arena: std.mem.Allocator, folder: []const u8) !*c.sqlite3 {
    const path = try data_folder.database_path(arena, folder);
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path, &db));
    return db.?;
}

fn run(db: *c.sqlite3, sql: [*:0]const u8) !void {
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, sql, null, null, null));
}

/// The one value of the one row.
fn value(arena: std.mem.Allocator, db: *c.sqlite3, sql: [*:0]const u8) ![]const u8 {
    var stmt: ?*c.sqlite3_stmt = null;
    errdefer std.debug.print("{s}\n", .{c.sqlite3_errmsg(db)});
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(db, sql, -1, &stmt, null));
    defer _ = c.sqlite3_finalize(stmt);

    try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(stmt));
    return arena.dupe(u8, std.mem.span(c.sqlite3_column_text(stmt, 0)));
}

test "power cut: a reset leaves a whole database that says what it is, or none of it" {
    const Case = enum {
        /// A `dev` that was killed.
        killed,
        /// The folder of packed files stays, for a file of somebody else's.
        packs_kept,
        /// Another program has the database open, so that SQLite does not
        /// clear its -wal away when the reset closes it.
        reader,
        /// A reset that was stopped before.
        again,
    };
    for (std.enums.values(Case)) |case| {
        errdefer std.debug.print("case: {s}\n", .{@tagName(case)});
        var env: Env = undefined;
        try env.init();
        defer env.deinit();

        try env.fill();
        switch (case) {
            .killed, .reader => {},
            .packs_kept => try env.file_write(env.data, file_not_ours, "mine"),
            .again => {
                const db = try open(env.arena(), env.data);
                defer _ = c.sqlite3_close(db);

                try testing.expectEqual(null, data_mark.write(db, .resetting));
            },
        }
        const reader = if (case == .reader) try open(env.arena(), env.data) else null;
        defer _ = c.sqlite3_close(reader);

        if (reader) |db| _ = try value(env.arena(), db, "SELECT count(*) FROM probe;");
        const nowhere = std.io.null_writer.any();
        try env.recorder.begin(env.arena(), env.data, .sync_folder);
        const result = reset_command.reset(env.arena(), nowhere, nowhere, env.data);
        env.recorder.end();
        try result;
        // What the person was told is so, and stays so.
        try testing.expect(env.recorder.settled());
        const count = try power_cut.cuts(&env.recorder, &env.prng, &env, Env.reset_check);
        // Each kind was met, or this proves nothing.
        try testing.expect(count > 20);
        try testing.expectEqual(case != .again, env.met.get(.development) > 0);
        try testing.expect(env.met.get(.resetting) > 5);
        try testing.expect(env.met.get(.gone) > 0);
    }
}

test "power cut: a new database is whole, and beside nothing of the one before it" {
    for ([_]data_mark.Mark{ .development, .site }) |mark| {
        errdefer std.debug.print("case: {s}\n", .{@tagName(mark)});
        var env: Env = undefined;
        try env.init();
        defer env.deinit();

        const nowhere = std.io.null_writer.any();
        if (mark == .development) {
            // Somebody deleted the database alone.
            try env.fill();
            try env.tmp.dir.deleteFile("data/" ++ name);
        }
        try env.recorder.begin(env.arena(), env.data, .alone);
        const result = switch (mark) {
            .development => create_command.create_development(env.arena(), nowhere, env.data),
            .site => create_command.create(env.arena(), nowhere, nowhere, env.data),
            .resetting => unreachable,
        };
        env.recorder.end();
        try result;
        try testing.expect(env.recorder.settled());
        const count = try power_cut.cuts(&env.recorder, &env.prng, &env, Env.create_check);
        try testing.expect(count > 20);
        try testing.expect(env.met.get(.gone) > 0);
        try testing.expect(env.met.get(if (mark == .site) .site else .development) > 0);
    }
}
