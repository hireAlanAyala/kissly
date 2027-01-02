//! A database copied whole into one new file: by `kissly backup`, by
//! `kissly restore`, and by a server that lost its files
//! (`src/rescue.zig`).
//!
//! The copy is SQLite's own (`sqlite3_backup_step`), in one step: one
//! moment of the database, the rows still in its -wal with the others,
//! while a server goes on saving beside it. Measured under saves without
//! pause: 864 MB in 0.43 s, no save refused and none slower.
//!
//! The file has another name until it is whole (`begin`, `finish`), so
//! no file with a copy's name is a part of one.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;
const stdx = @import("stdx");

const database_lock = @import("database_lock.zig");
const migrations = @import("migrations.zig");
const sqlite = @import("sqlite.zig");
const storage_packs = @import("storage_packs.zig");
const c = sqlite.c;

/// The workers that had not finished in the database at the moment of the
/// copy, by name: in the copies made here and in no other database. A
/// restore says them, and takes the table out
/// (`src/restore_command.zig`). Needed until a dispatch is a row of the
/// database itself (`docs/plans/workers-places-and-lost-work.md`).
pub const unfinished_table = "framework_unfinished";

/// Why there is no copy, as a person is told: which file, what of it, and
/// the words of SQLite or the system.
pub const Failure = struct {
    path_buffer: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    what: []const u8 = "",
    said_buffer: [256]u8 = undefined,
    said_len: usize = 0,

    pub fn set(
        failure: *Failure,
        path: []const u8,
        what: []const u8,
        words: []const u8,
    ) error{CopyFailed} {
        failure.path_len = @min(path.len, failure.path_buffer.len);
        stdx.copy_disjoint(
            .exact,
            u8,
            failure.path_buffer[0..failure.path_len],
            path[0..failure.path_len],
        );
        failure.what = what;
        failure.said_len = @min(words.len, failure.said_buffer.len);
        stdx.copy_disjoint(
            .exact,
            u8,
            failure.said_buffer[0..failure.said_len],
            words[0..failure.said_len],
        );
        return error.CopyFailed;
    }

    pub fn path_slice(failure: *const Failure) []const u8 {
        return failure.path_buffer[0..failure.path_len];
    }

    pub fn said(failure: *const Failure) []const u8 {
        return failure.said_buffer[0..failure.said_len];
    }

    /// `<file> <what>: <SQLite's or the system's words>`.
    pub fn format(failure: *const Failure, comptime _: []const u8, _: anytype, w: anytype) !void {
        try w.print("{s} {s}: {s}", .{ failure.path_slice(), failure.what, failure.said() });
    }
};

/// A copy in the making: the unfinished file, empty, locked, its owner's
/// alone. The lock keeps another program that would make the same file
/// out, and says to a start that this one is at work.
pub const Unfinished = struct {
    path: [:0]const u8,
    fd: posix.fd_t,

    pub fn begin(path: [:0]const u8, failure: *Failure) error{CopyFailed}!Unfinished {
        const fd = database_lock.acquire(path, .create) catch |err| {
            return failure.set(path, "could not be made", switch (err) {
                error.DatabaseInUse => "another program is writing it",
                error.DatabaseLinked => "it has another name too, a hard link",
                error.DatabaseUnopenable => "the warning above says why",
            });
        };
        errdefer posix.close(fd);

        // What one that was killed left.
        posix.ftruncate(fd, 0) catch |err| {
            return failure.set(path, "could not be cut", @errorName(err));
        };
        posix.fchmod(fd, 0o600) catch |err| {
            return failure.set(path, "could not be made its owner's alone", @errorName(err));
        };
        journals_delete(path);
        return .{ .path = path, .fd = fd };
    }

    /// Empty again, for another try, in the same file: false when its name
    /// is gone or another file's, and it has to be made again.
    pub fn begin_again(unfinished: *const Unfinished) bool {
        const held = posix.fstat(unfinished.fd) catch return false;
        const named = posix.fstatatZ(posix.AT.FDCWD, unfinished.path, 0) catch return false;
        if (held.ino != named.ino or held.dev != named.dev) return false;
        posix.ftruncate(unfinished.fd, 0) catch return false;
        journals_delete(unfinished.path);
        return true;
    }

    /// Nothing came of this try: its bytes go, and the name stays, which
    /// says that one was at work.
    pub fn cut(unfinished: *const Unfinished) void {
        posix.ftruncate(unfinished.fd, 0) catch {};
    }

    /// On the disk, under its own name `path`, and never in the place of a
    /// file that is there.
    pub fn finish(
        unfinished: *const Unfinished,
        path: [:0]const u8,
        failure: *Failure,
    ) error{CopyFailed}!void {
        sync(unfinished.fd) catch |err| {
            return failure.set(unfinished.path, "could not be synced", @errorName(err));
        };
        rename_new(unfinished.path, path) catch |err| {
            return failure.set(path, "could not be named", @errorName(err));
        };
        const folder = std.fs.path.dirname(path) orelse ".";
        folder_sync(folder) catch |err| {
            return failure.set(folder, "could not be synced", @errorName(err));
        };
    }

    /// On the disk, under the name `path`, in the place of the file that
    /// is there: for a copy that another copy of the same kind waits
    /// under, and that nobody opens while it waits.
    pub fn finish_over(
        unfinished: *const Unfinished,
        path: [:0]const u8,
        failure: *Failure,
    ) error{CopyFailed}!void {
        sync(unfinished.fd) catch |err| {
            return failure.set(unfinished.path, "could not be synced", @errorName(err));
        };
        posix.renameZ(unfinished.path, path) catch |err| {
            return failure.set(path, "could not be named", @errorName(err));
        };
        const folder = std.fs.path.dirname(path) orelse ".";
        folder_sync(folder) catch |err| {
            return failure.set(folder, "could not be synced", @errorName(err));
        };
    }

    /// Nothing came of it: the file and its bytes go.
    pub fn abandon(unfinished: *const Unfinished) void {
        std.fs.cwd().deleteFile(unfinished.path) catch {};
        journals_delete(unfinished.path);
    }

    pub fn close(unfinished: *const Unfinished) void {
        posix.close(unfinished.fd);
    }

    /// What SQLite keeps beside a database it writes. All rows are in the
    /// file itself by then (`copy`).
    fn journals_delete(path: []const u8) void {
        for ([_][]const u8{ "-wal", "-shm", "-journal" }) |suffix| {
            var buffer: [std.fs.max_path_bytes]u8 = undefined;
            const name = std.fmt.bufPrint(&buffer, "{s}{s}", .{ path, suffix }) catch continue;
            std.fs.cwd().deleteFile(name) catch {};
        }
    }
};

/// Open a database that is only read. Beside a server too: SQLite's locks
/// let a reader in. A -wal beside it is read with it, and left as it is.
pub fn source_open(path: [:0]const u8, failure: *Failure) error{CopyFailed}!*c.sqlite3 {
    var opened: ?*c.sqlite3 = null;
    const flags = c.SQLITE_OPEN_READONLY;
    const code = c.sqlite3_open_v2(path, &opened, flags, null);
    if (code != c.SQLITE_OK) {
        defer _ = c.sqlite3_close(opened);

        return failure.set(path, "could not be opened", if (opened) |db|
            sqlite.error_message(db)
        else
            "out of memory");
    }
    const db = opened.?;
    const config_code = c.sqlite3_db_config(
        db,
        c.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
        @as(c_int, 1),
        @as(?*c_int, null),
    );
    assert(config_code == c.SQLITE_OK);
    // Another program may be opening it, or taking a lock for a moment.
    const timeout_code = c.sqlite3_busy_timeout(db, 5_000);
    assert(timeout_code == c.SQLITE_OK);
    return db;
}

/// What a copy that waits for the database's name says it is
/// (`storage_packs.put_back`): the site, a trial, or nothing, as one that
/// a build before the word made, and one that cannot be read. Nothing is
/// written beside the file and no lock is taken: it is whole and nobody
/// writes it while it waits, and a start asks too, which may not write
/// there.
pub fn put_back_as_read(
    arena: std.mem.Allocator,
    path: []const u8,
) error{OutOfMemory}!?storage_packs.RestoredAs {
    var uri = std.ArrayListUnmanaged(u8).empty;
    try uri.appendSlice(arena, "file:");
    for (path) |byte| switch (byte) {
        // What a name of SQLite's ends at, or reads as two digits.
        '%', '?', '#' => try uri.writer(arena).print("%{X:0>2}", .{byte}),
        else => try uri.append(arena, byte),
    };
    try uri.appendSlice(arena, "?immutable=1\x00");
    var opened: ?*c.sqlite3 = null;
    const flags = c.SQLITE_OPEN_READONLY | c.SQLITE_OPEN_URI;
    const code = c.sqlite3_open_v2(@ptrCast(uri.items.ptr), &opened, flags, null);
    defer _ = c.sqlite3_close(opened);

    if (code != c.SQLITE_OK) return null;
    var stmt: ?*c.sqlite3_stmt = null;
    // No such table, or no such column in it.
    const sql = storage_packs.restored_read_sql;
    if (c.sqlite3_prepare_v2(opened, sql, -1, &stmt, null) != c.SQLITE_OK) return null;
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return null;
    const word = c.sqlite3_column_text(stmt, 1) orelse return null;
    return std.meta.stringToEnum(storage_packs.RestoredAs, std.mem.span(word));
}

/// Write the whole of `source`, as it is at one moment, into the
/// unfinished file: one file, with nothing beside it.
pub fn copy(
    source: *c.sqlite3,
    source_path: []const u8,
    target: *const Unfinished,
    failure: *Failure,
) error{CopyFailed}!void {
    const db = try target_open(target.path, failure);
    defer _ = c.sqlite3_close(db);

    // It is synced once, when it is whole (`finish`), and one that is not
    // is thrown away.
    try run(db, target.path, "PRAGMA synchronous=OFF; PRAGMA journal_mode=OFF;", failure);
    const backup = c.sqlite3_backup_init(db, "main", source, "main") orelse {
        return failure.set(target.path, "could not be written", sqlite.error_message(db));
    };
    const pages_all = -1;
    const step_code = c.sqlite3_backup_step(backup, pages_all);
    const finish_code = c.sqlite3_backup_finish(backup);
    if (step_code != c.SQLITE_DONE or finish_code != c.SQLITE_OK) {
        // Which of the two files it was, SQLite says by where the error
        // is: one of the source's is on the source too.
        const source_failed = c.sqlite3_errcode(source) & 0xff == step_code & 0xff;
        const said = std.mem.span(c.sqlite3_errstr(step_code));
        if (source_failed) return failure.set(source_path, "could not be read", said);
        return failure.set(target.path, "could not be written", said);
    }
    // The source's header says that rows are in a -wal: one that is read
    // from a disk that cannot be written has none.
    try run(db, target.path, "PRAGMA journal_mode=DELETE;", failure);
}

/// The bytes of a database, rows still in its -wal with them. Null when
/// SQLite does not say.
pub fn size_of(db: *c.sqlite3) ?u64 {
    const pages = number_read(db, "PRAGMA page_count;") orelse return null;
    const page_size = number_read(db, "PRAGMA page_size;") orelse return null;
    return pages *| page_size;
}

fn number_read(db: *c.sqlite3, sql: [*:0]const u8) ?u64 {
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return null;
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return null;
    return std.math.cast(u64, c.sqlite3_column_int64(stmt, 0));
}

fn target_open(path: [:0]const u8, failure: *Failure) error{CopyFailed}!*c.sqlite3 {
    var opened: ?*c.sqlite3 = null;
    const code = c.sqlite3_open_v2(path, &opened, c.SQLITE_OPEN_READWRITE, null);
    if (code == c.SQLITE_OK) {
        migrations.secure_delete_set(opened.?);
        return opened.?;
    }
    defer _ = c.sqlite3_close(opened);

    return failure.set(path, "could not be opened", std.mem.span(c.sqlite3_errstr(code)));
}

fn run(
    db: *c.sqlite3,
    path: []const u8,
    sql: [*:0]const u8,
    failure: *Failure,
) error{CopyFailed}!void {
    if (c.sqlite3_exec(db, sql, null, null, null) == c.SQLITE_OK) return;
    return failure.set(path, "could not be written", sqlite.error_message(db));
}

/// Workers that had not finished, by name.
pub const Workers = struct {
    pub const Kind = struct { name: []const u8, count: u32 };

    kinds: []const Kind,

    pub fn total(workers: *const Workers) u32 {
        var count: u32 = 0;
        for (workers.kinds) |kind| count += kind.count;
        return count;
    }

    /// `3 workers had not finished: charge_card 2, send_receipt 1`.
    pub fn format(workers: *const Workers, comptime _: []const u8, _: anytype, w: anytype) !void {
        const count = workers.total();
        if (count == 0) return w.writeAll("every worker had finished");
        try w.print("{d} worker{s} had not finished: ", .{ count, if (count == 1) "" else "s" });
        for (workers.kinds, 0..) |kind, index| {
            if (index > 0) try w.writeAll(", ");
            // Read from a file somebody gave us.
            for (kind.name) |byte| try w.writeByte(if (std.ascii.isPrint(byte)) byte else '?');
            try w.print(" {d}", .{kind.count});
        }
    }

    /// The unresolved dispatches of a server's index (`PendingIndex`).
    pub fn of_pending(arena: std.mem.Allocator, pending: anytype) error{OutOfMemory}!Workers {
        var kinds = std.ArrayListUnmanaged(Kind).empty;
        for (pending.entries[0..pending.len]) |*dispatch| {
            const name = dispatch.name_slice();
            for (kinds.items) |*kind| {
                if (!std.mem.eql(u8, kind.name, name)) continue;
                kind.count += 1;
                break;
            } else try kinds.append(arena, .{ .name = name, .count = 1 });
        }
        return .{ .kinds = kinds.items };
    }
};

/// Put `workers` into the unfinished copy.
pub fn workers_write(
    target: *const Unfinished,
    workers: *const Workers,
    failure: *Failure,
) error{CopyFailed}!void {
    const db = try target_open(target.path, failure);
    defer _ = c.sqlite3_close(db);

    try run(db, target.path, "PRAGMA synchronous=OFF; PRAGMA journal_mode=MEMORY; BEGIN;" ++
        "DROP TABLE IF EXISTS " ++ unfinished_table ++ ";" ++
        "CREATE TABLE " ++ unfinished_table ++
        " (worker TEXT NOT NULL, count INTEGER NOT NULL);", failure);
    var stmt: ?*c.sqlite3_stmt = null;
    const code = c.sqlite3_prepare_v2(db, "INSERT INTO " ++ unfinished_table ++
        " VALUES (?1, ?2);", -1, &stmt, null);
    if (code != c.SQLITE_OK) {
        return failure.set(target.path, "could not be written", sqlite.error_message(db));
    }
    defer _ = c.sqlite3_finalize(stmt);

    for (workers.kinds) |kind| {
        const length: c_int = @intCast(kind.name.len);
        const name_code = c.sqlite3_bind_text(stmt, 1, kind.name.ptr, length, null);
        assert(name_code == c.SQLITE_OK);
        const count_code = c.sqlite3_bind_int64(stmt, 2, kind.count);
        assert(count_code == c.SQLITE_OK);
        if (c.sqlite3_step(stmt) != c.SQLITE_DONE) {
            return failure.set(target.path, "could not be written", sqlite.error_message(db));
        }
        _ = c.sqlite3_reset(stmt);
    }
    try run(db, target.path, "COMMIT;", failure);
}

/// The kinds a restore names. What it bounds: the lines on a person's
/// screen, from a file somebody gave us. Our own files hold at most as
/// many as a project has workers.
const kinds_max = 64;

/// What a copy says of its workers; null when it does not say: SQLite made
/// it (`.backup`), or the log it was made beside could not be read.
pub fn workers_read(arena: std.mem.Allocator, db: *c.sqlite3) error{OutOfMemory}!?Workers {
    var stmt: ?*c.sqlite3_stmt = null;
    const sql = "SELECT worker, count FROM " ++ unfinished_table ++ " ORDER BY count DESC, worker;";
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return null;
    defer _ = c.sqlite3_finalize(stmt);

    var kinds = std.ArrayListUnmanaged(Workers.Kind).empty;
    while (kinds.items.len < kinds_max) {
        const code = c.sqlite3_step(stmt);
        if (code == c.SQLITE_DONE) break;
        if (code != c.SQLITE_ROW) return null;
        const count = std.math.cast(u32, c.sqlite3_column_int64(stmt, 1)) orelse return null;
        const text = c.sqlite3_column_text(stmt, 0) orelse return null;
        const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        try kinds.append(arena, .{ .name = try arena.dupe(u8, text[0..size]), .count = count });
    }
    return .{ .kinds = kinds.items };
}

/// The same of a copy in the making, whose table goes: it is of the
/// moment the copy was made, and not of a site.
pub fn workers_take(
    arena: std.mem.Allocator,
    target: *const Unfinished,
    failure: *Failure,
) error{ CopyFailed, OutOfMemory }!?Workers {
    const db = try target_open(target.path, failure);
    defer _ = c.sqlite3_close(db);

    const workers = try workers_read(arena, db);
    try run(db, target.path, "DROP TABLE IF EXISTS " ++ unfinished_table ++ ";", failure);
    return workers;
}

/// Whether every page and every index of a database is as SQLite wrote
/// it: null, or its first words on what is not. Reads all of it: 864 MB
/// in 1.3 s from memory.
pub fn damage_find_at(
    path: [:0]const u8,
    words: *[256]u8,
    failure: *Failure,
) error{CopyFailed}!?[]const u8 {
    const db = try source_open(path, failure);
    defer _ = c.sqlite3_close(db);

    return damage_find(db, words);
}

fn damage_find(db: *c.sqlite3, words: *[256]u8) ?[]const u8 {
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, "PRAGMA integrity_check(1);", -1, &stmt, null) != c.SQLITE_OK) {
        return text_cut(sqlite.error_message(db), words);
    }
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return text_cut(sqlite.error_message(db), words);
    const text: [*:0]const u8 = c.sqlite3_column_text(stmt, 0) orelse "no answer";
    const said = std.mem.span(text);
    if (std.mem.eql(u8, said, "ok")) return null;
    return text_cut(said, words);
}

/// `text`, on one line, cut to its room.
fn text_cut(text: []const u8, words: *[256]u8) []const u8 {
    const len = @min(text.len, words.len);
    for (words[0..len], text[0..len]) |*word, byte| word.* = if (byte == '\n') ' ' else byte;
    return words[0..len];
}

/// Rename, and never in the place of a file that is there. A file system
/// without that call (renameat2(2): EINVAL) is asked first: the lock on
/// the unfinished file keeps any other maker of it out in between.
pub fn rename_new(from: [:0]const u8, to: [:0]const u8) !void {
    if (builtin.os.tag == .linux) {
        const cwd = posix.AT.FDCWD;
        const no_replace = 1;
        const rc = std.os.linux.renameat2(cwd, from, cwd, to, no_replace);
        switch (std.os.linux.E.init(rc)) {
            .SUCCESS => return,
            .EXIST => return error.PathAlreadyExists,
            .NOENT => return error.FileNotFound,
            .INVAL, .NOSYS => {},
            else => |errno| return stdx.unexpected_errno("renameat2", errno),
        }
    }
    if (std.fs.cwd().access(to, .{})) |_| return error.PathAlreadyExists else |_| {}
    return posix.renameZ(from, to);
}

/// So that the names in it survive the machine losing power.
pub fn folder_sync(folder: []const u8) !void {
    const fd = try posix.open(folder, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    defer posix.close(fd);

    try sync(fd);
}

/// Test only: told of each file and folder that was synced
/// (`testing/power_cut.zig`).
pub var test_synced: if (sqlite.test_hooks) ?*const fn (posix.fd_t) void else void =
    if (sqlite.test_hooks) null else {};

/// What was written to `fd`, or the names in it when it is a folder, is
/// on the disk when this returns.
pub fn sync(fd: posix.fd_t) !void {
    try posix.fsync(fd);
    if (!sqlite.test_hooks) return;
    if (test_synced) |hook| hook(fd);
}

/// A time as a part of a file's name: `20261227-120503-041`, of UTC, to
/// the millisecond, so that names sort as they were made.
pub fn time_name(milliseconds: i64, buffer: *[19]u8) []const u8 {
    assert(milliseconds >= 0);
    const seconds: std.time.epoch.EpochSeconds = .{
        .secs = @intCast(@divFloor(milliseconds, std.time.ms_per_s)),
    };
    const day = seconds.getEpochDay().calculateYearDay();
    const month = day.calculateMonthDay();
    const time = seconds.getDaySeconds();
    return std.fmt.bufPrint(buffer, "{d:0>4}{d:0>2}{d:0>2}-{d:0>2}{d:0>2}{d:0>2}-{d:0>3}", .{
        day.year,
        month.month.numeric(),
        month.day_index + 1,
        time.getHoursIntoDay(),
        time.getMinutesIntoHour(),
        time.getSecondsIntoMinute(),
        @as(u64, @intCast(@mod(milliseconds, std.time.ms_per_s))),
    }) catch unreachable;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "database copy: a new name is never put in the place of a file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &buffer);
    var from_buffer: [std.fs.max_path_bytes]u8 = undefined;
    var to_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const from = try std.fmt.bufPrintZ(&from_buffer, "{s}/from", .{dir});
    const to = try std.fmt.bufPrintZ(&to_buffer, "{s}/to", .{dir});
    try tmp.dir.writeFile(.{ .sub_path = "from", .data = "new" });
    try tmp.dir.writeFile(.{ .sub_path = "to", .data = "rows" });
    try testing.expectError(error.PathAlreadyExists, rename_new(from, to));
    var read: [8]u8 = undefined;
    try testing.expectEqualStrings("rows", try tmp.dir.readFile("to", &read));
    try tmp.dir.deleteFile("to");
    try rename_new(from, to);
    try testing.expectEqualStrings("new", try tmp.dir.readFile("to", &read));
    try testing.expectError(error.FileNotFound, rename_new(from, to));
}

test "database copy: a time as a name" {
    var buffer: [19]u8 = undefined;
    try testing.expectEqualStrings("19700101-000000-000", time_name(0, &buffer));
    try testing.expectEqualStrings("20261227-120503-041", time_name(1798373103041, &buffer));
}

test "database copy: rows of the -wal are in it, it is one file, and it says its workers" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    const from = try std.fmt.allocPrintZ(arena, "{s}/from.db", .{dir});
    const part = try std.fmt.allocPrintZ(arena, "{s}/to.db.unfinished", .{dir});
    const to = try std.fmt.allocPrintZ(arena, "{s}/to.db", .{dir});
    var failure: Failure = .{};
    var server: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(from, &server));
    defer _ = c.sqlite3_close(server);

    try run(server.?, from, "PRAGMA journal_mode=WAL; CREATE TABLE t (n); " ++
        "INSERT INTO t VALUES (7);", &failure);
    // What one that was killed left is not in it.
    try tmp.dir.writeFile(.{ .sub_path = "to.db.unfinished", .data = "x" ** 9000 });
    try tmp.dir.writeFile(.{ .sub_path = "to.db.unfinished-journal", .data = "x" });

    const target = try Unfinished.begin(part, &failure);
    defer target.close();

    const source = try source_open(from, &failure);
    try copy(source, from, &target, &failure);
    _ = c.sqlite3_close(source);
    const kinds = [_]Workers.Kind{
        .{ .name = "send\n", .count = 1 }, .{ .name = "charge", .count = 2 },
    };
    try workers_write(&target, &.{ .kinds = &kinds }, &failure);
    try target.finish(to, &failure);

    var dir_iterable = try tmp.dir.openDir(".", .{ .iterate = true });
    defer dir_iterable.close();

    var iterator = dir_iterable.iterate();
    while (try iterator.next()) |entry| {
        errdefer std.debug.print("{s}\n", .{entry.name});
        const of_the_copy = std.mem.startsWith(u8, entry.name, "to.db");
        try testing.expectEqual(of_the_copy, std.mem.eql(u8, entry.name, "to.db"));
    }
    try testing.expectEqual(@as(u32, 0o600), (try tmp.dir.statFile("to.db")).mode & 0o777);

    const copied = try source_open(to, &failure);
    defer _ = c.sqlite3_close(copied);

    var words: [256]u8 = undefined;
    try testing.expectEqual(null, damage_find(copied, &words));
    var text = std.ArrayList(u8).init(arena);
    const workers = (try workers_read(arena, copied)).?;
    try text.writer().print("{}", .{&workers});
    try testing.expectEqualStrings("3 workers had not finished: charge 2, send? 1", text.items);
    // SQLite's own copy says nothing of them.
    const plain = try source_open(from, &failure);
    defer _ = c.sqlite3_close(plain);

    try testing.expectEqual(null, try workers_read(arena, plain));
}
