//! `tiger-web reset`: delete the project's development data, so that `dev`
//! makes a new database from `schema.sql`.
//!
//! The one command that deletes a database, and so the one that asks whose
//! it is. The folder is the project's own, as `.tigerweb` names it, which
//! may be a site's: a developer had it name one to look into a fault. So
//! the database itself is asked (`framework/data_mark.zig`). It deletes
//! what says that `dev`, or `start --development`, made it, and nothing
//! else: not a site's, not one that says nothing (made before there was a
//! mark, or by another program), and not one whose mark cannot be read.
//! There is no flag that has it do so.
//!
//! What goes, in this order: the packed files, the write-ahead log,
//! SQLite's own two files, and the database, last. Before the first of
//! them the database is marked as one that is being deleted. So a reset
//! that was stopped at any step leaves a database that still says what it
//! is: no server starts on it, and the command given again ends it. A file
//! that is empty says nothing, and a reset never leaves one. What is
//! deleted is synced before the database goes, so all of this holds too
//! when the machine loses its power (`reset_power_test.zig`).
//!
//! What stays: the failure record and logs a start set aside. They are
//! evidence of what went wrong, and do not say what a database holds. And
//! whatever is there that we did not make: each file is deleted by a name
//! we know, never a folder with what is in it.

const std = @import("std");
const builtin = @import("builtin");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

const data_folder = @import("data_folder.zig");
const data_mark = @import("framework/data_mark.zig");
const database_copy = @import("framework/database_copy.zig");
const database_lock = @import("framework/database_lock.zig");
const migrations = @import("framework/migrations.zig");
const pack_folder = @import("framework/pack_folder.zig");
const pack_start = @import("pack_start.zig");
const wal_suffix = @import("framework/wal.zig").file_suffix;
const c = @import("framework/sqlite.zig").c;

pub const Error = error{ Refused, OutOfMemory } || std.io.AnyWriter.Error;

/// What every SQLite database file begins with
/// (https://www.sqlite.org/fileformat.html, "Magic Header String").
pub const sqlite_header = "SQLite format 3\x00";
comptime {
    assert(sqlite_header.len == 16);
}

const Reset = struct {
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    /// The folder itself, whatever links led to it: every path that is
    /// said, and every file that is deleted, is under this one.
    folder: []const u8,
    db: [:0]const u8,
};

/// Delete the development data in the folder `data`, and say on `out` what
/// was deleted, or on `errors` why nothing was.
pub fn reset(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
) Error!void {
    assert(data.len > 0);
    const named = data_folder.folder_name(data);
    const folder = std.fs.cwd().realpathAlloc(arena, named) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => return absent_write(errors, named),
        else => {
            try command_error.write(errors, .folder_closed, "{s} cannot be looked into by this " ++
                "user\n" ++
                "  = saved: nothing was deleted\n" ++
                "  = cause: {s}\n" ++
                "  = help: `ls -ld {s}` says whose it is: give the command as that user\n", .{
                named, @errorName(err), named,
            });
            return error.Refused;
        },
    };
    const work: Reset = .{
        .arena = arena,
        .out = out,
        .errors = errors,
        .folder = folder,
        .db = try data_folder.database_path(arena, folder),
    };
    try file_check(&work);
    // The lock a server holds, until the last file is gone. Nothing is made
    // for it.
    const lock = database_lock.acquire(work.db, .existing) catch |err| {
        try database_lock.refusal_write(errors, err, work.db);
        return error.Refused;
    };
    defer posix.close(lock);

    try header_check(&work, lock);
    try mark_check(&work);
    try deletion_begin(&work);
    try files_delete(&work);
    try out.print("`tiger-web dev` makes a new database. The failure record " ++
        "({s}.failures) is kept\n", .{work.db});
}

/// The database's name is there, and is a file's own: not a link's, whose
/// file is somewhere else.
fn file_check(work: *const Reset) Error!void {
    const stat = posix.fstatat(posix.AT.FDCWD, work.db, posix.AT.SYMLINK_NOFOLLOW) catch |err| {
        switch (err) {
            error.FileNotFound => return absent_write(work.errors, work.folder),
            else => return, // Said by `acquire`.
        }
    };
    if (posix.S.ISLNK(stat.mode)) {
        try command_error.write(work.errors, .database_link, "{s} is a link to another " ++
            "file, so nothing was deleted\n" ++
            "  = help: delete the link yourself, if it is not wanted\n", .{work.db});
        return error.Refused;
    }
    if (!posix.S.ISREG(stat.mode)) return not_database_write(work);
}

fn header_check(work: *const Reset, lock: posix.fd_t) Error!void {
    var header: [sqlite_header.len]u8 = undefined;
    const header_len = posix.pread(lock, &header, 0) catch |err| {
        return kept_write(work, "cannot be read", @errorName(err));
    };
    // Something cut it, and rows may be in the files beside it. A reset
    // that was stopped is not this: it leaves the database whole.
    if (header_len == 0) return kept_write(work, "is empty", "a database never is");
    if (!std.mem.eql(u8, header[0..header_len], sqlite_header)) return not_database_write(work);
}

/// Whose data it is, as the database says.
fn mark_check(work: *const Reset) Error!void {
    var failure: database_copy.Failure = .{};
    const db = database_copy.source_open(work.db, &failure) catch {
        return kept_write(work, failure.what, failure.said());
    };
    // Before `deletion_begin` opens it, and with the lock still held.
    defer _ = c.sqlite3_close(db);

    switch (data_mark.read(db)) {
        .development, .resetting => return,
        .site => {
            try command_error.write(work.errors, .data_of_site, "{s} is a site's data, so " ++
                "nothing was deleted\n" ++
                "  --> {s}\n" ++
                "  = why: `create` or `restore` made it, or a server without --development " ++
                "ran on it, and reset deletes only what was made to be thrown away\n" ++
                by_hand_help, .{ work.folder, work.db, work.db });
            return error.Refused;
        },
        .none => {
            try command_error.write(work.errors, .data_unmarked, "{s} does not say that it is " ++
                "development data, so it is taken for a site's and nothing was deleted\n" ++
                "  = why: an earlier tiger-web made it, or another program did\n" ++
                by_hand_help, .{ work.db, work.db });
            return error.Refused;
        },
        .unreadable => {
            const said = std.mem.span(c.sqlite3_errmsg(db));
            const damaged = c.sqlite3_errcode(db) != c.SQLITE_OK and
                c.sqlite3_errcode(db) != c.SQLITE_DONE;
            return kept_write(
                work,
                "cannot be asked whose data it is",
                if (damaged) said else "its table tiger_web_data is not as the server writes it",
            );
        },
    }
}

/// From here on it is not a database a server starts on. In the file
/// itself and on the disk, so that SQLite's own two can go before it.
fn deletion_begin(work: *const Reset) Error!void {
    var opened: ?*c.sqlite3 = null;
    const code = c.sqlite3_open_v2(work.db, &opened, c.SQLITE_OPEN_READWRITE, null);
    defer _ = c.sqlite3_close(opened);

    if (code != c.SQLITE_OK) {
        return kept_write(work, "cannot be opened", std.mem.span(c.sqlite3_errstr(code)));
    }
    const db = opened.?;
    _ = c.sqlite3_busy_timeout(db, 1_000);
    // On the disk with the checkpoint below, which syncs both files: the
    // commit alone is not (`synchronous=NORMAL`).
    if (data_mark.write(db, .resetting)) |refusal| {
        try migrations.refusal_write(work.errors, &refusal, &migrations.Schema.empty, work.db);
        return error.Refused;
    }
    var frames_log: c_int = 0;
    var frames_moved: c_int = 0;
    const moved = c.sqlite3_wal_checkpoint_v2(
        db,
        null,
        c.SQLITE_CHECKPOINT_FULL,
        &frames_log,
        &frames_moved,
    );
    if (moved == c.SQLITE_OK) return;
    // Its rows are whole, and it is marked: said as a reset that stopped.
    return stopped_write(work, work.db, std.mem.span(c.sqlite3_errmsg(db)));
}

fn files_delete(work: *const Reset) Error!void {
    // The files people added in development. The key that signed their names
    // is in the database, so without it none of them has a name.
    try packs_delete(work);
    for ([_][]const u8{ wal_suffix, "-wal", "-shm" }) |suffix| {
        try file_delete(work, try std.mem.concat(work.arena, u8, &.{ work.db, suffix }));
    }
    // The database is the last to go on the disk too: without it, nothing
    // would say what the files beside it are.
    database_copy.folder_sync(work.folder) catch |err| {
        return stopped_write(work, work.folder, @errorName(err));
    };
    try file_delete(work, work.db);
    database_copy.folder_sync(work.folder) catch |err| {
        return stopped_write(work, work.folder, @errorName(err));
    };
}

fn file_delete(work: *const Reset, path: []const u8) Error!void {
    assert(std.mem.startsWith(u8, path, work.folder));
    std.fs.cwd().deleteFile(path) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return stopped_write(work, path, @errorName(err)),
    };
    try work.out.print("deleted {s}\n", .{path});
}

/// Every packed file, by its name, and then the folder, when nothing else
/// is in it. A link in the folder's place goes alone: what it leads to is
/// not in the data.
fn packs_delete(work: *const Reset) Error!void {
    const packs = try std.mem.concat(work.arena, u8, &.{ work.db, pack_start.folder_suffix });
    const stat = posix.fstatat(posix.AT.FDCWD, packs, posix.AT.SYMLINK_NOFOLLOW) catch |err| {
        switch (err) {
            error.FileNotFound => return,
            else => return stopped_write(work, packs, @errorName(err)),
        }
    };
    if (!posix.S.ISDIR(stat.mode)) return file_delete(work, packs);

    var others: u32 = 0;
    {
        var folder = std.fs.cwd().openDir(packs, .{
            .iterate = true,
            .no_follow = true,
        }) catch |err| return stopped_write(work, packs, @errorName(err));
        defer folder.close();

        // Read whole before the first is deleted.
        var names: std.ArrayListUnmanaged([]const u8) = .empty;
        var entries = folder.iterate();
        while (entries.next() catch |err| {
            return stopped_write(work, packs, @errorName(err));
        }) |entry| {
            if (pack_folder.name_ours(entry.name) and entry.kind != .directory) {
                try names.append(work.arena, try work.arena.dupe(u8, entry.name));
            } else {
                others += 1;
            }
        }
        for (names.items) |name| {
            try file_delete(work, try std.fs.path.join(work.arena, &.{ packs, name }));
        }
    }
    if (others > 0) {
        // It stays, so its own sync says that those files are gone.
        database_copy.folder_sync(packs) catch |err| {
            return stopped_write(work, packs, @errorName(err));
        };
        return work.out.print("kept {s}: {d} of the files in it are not the server's\n", .{
            packs, others,
        });
    }
    std.fs.cwd().deleteDir(packs) catch |err| return stopped_write(work, packs, @errorName(err));
    try work.out.print("deleted {s}\n", .{packs});
}

// ---------------------------------------------------------------------
// Refusals
// ---------------------------------------------------------------------

/// What a person does who wants it gone all the same. The files by their
/// name, and never the folder: a project's data is in the project's own
/// folder unless `.tigerweb` says another.
const by_hand_help = "  = help: if the project's development data is somewhere else, correct " ++
    "`data` in .tigerweb. If every row of this one can be lost, delete it by hand: {s}, and " ++
    "each " ++
    "file beside it whose name begins with that one\n";

fn kept_write(work: *const Reset, what: []const u8, cause: []const u8) Error {
    command_error.write(work.errors, .data_unsure, "{s} {s}, so it is taken for a site's and " ++
        "nothing was deleted\n" ++
        "  = cause: {s}\n" ++ by_hand_help, .{ work.db, what, cause, work.db }) catch |err| {
        return err;
    };
    return error.Refused;
}

fn not_database_write(work: *const Reset) Error {
    command_error.write(work.errors, .not_a_database, "{s} is not a database, so it was not " ++
        "deleted\n" ++
        "  = why: it does not begin as an SQLite database does\n" ++ by_hand_help, .{
        work.db, work.db,
    }) catch |err| return err;
    return error.Refused;
}

fn absent_write(errors: std.io.AnyWriter, folder: []const u8) Error {
    command_error.write(errors, .database_missing, "there is no database in {s}, so nothing " ++
        "was deleted\n" ++
        "  = help: `tiger-web dev` makes one, in the folder `data` in .tigerweb names\n", .{
        folder,
    }) catch |err| return err;
    return error.Refused;
}

fn stopped_write(work: *const Reset, path: []const u8, cause: []const u8) Error {
    command_error.write(work.errors, .reset_stopped, "the reset stopped: a file could not " ++
        "be deleted\n" ++
        "  --> {s}\n" ++
        "  = saved: not known: the database is there, and files beside it may be gone. No " ++
        "server starts on it\n" ++
        "  = cause: {s}\n" ++
        "  = help: when that is cured, `tiger-web reset` again ends it. `ls -la {s}` says " ++
        "whose the files are\n", .{ path, cause, work.folder }) catch |err| return err;
    return error.Refused;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const create_command = @import("create_command.zig");

/// The files of a folder's data, all of which go, in the order they do.
const test_files = [_][]const u8{ ".packs/unfinished-1", ".wal", "-wal", "-shm", "" };
/// What is not a reset's to delete.
const test_kept = [_][]const u8{ ".failures", ".wal.aside-1" };

const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    /// `data` in the folder of the test, which `create` or `dev` makes.
    data: []const u8,
    db: [:0]const u8,
    said: std.ArrayListUnmanaged(u8) = .empty,
    errors: std.ArrayListUnmanaged(u8) = .empty,

    fn init(env: *Env, made_by: enum { create, dev, nobody }) !void {
        env.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .data = undefined,
            .db = undefined,
        };
        const root = try env.tmp.dir.realpathAlloc(env.arena(), ".");
        env.data = try std.fs.path.join(env.arena(), &.{ root, "data" });
        env.db = try std.fs.path.joinZ(env.arena(), &.{ env.data, data_folder.database_name });
        const nowhere = std.io.null_writer.any();
        switch (made_by) {
            .create => try create_command.create(env.arena(), nowhere, nowhere, env.data),
            .dev => try create_command.create_development(env.arena(), nowhere, env.data),
            .nobody => try env.tmp.dir.makeDir("data"),
        }
    }

    fn deinit(env: *Env) void {
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn arena(env: *Env) std.mem.Allocator {
        return env.arena_state.allocator();
    }

    fn path(env: *Env, suffix: []const u8) ![]const u8 {
        return std.fmt.allocPrint(env.arena(), "data/{s}{s}", .{
            data_folder.database_name, suffix,
        });
    }

    /// The files a server leaves beside its database.
    fn fill(env: *Env) !void {
        try env.tmp.dir.makePath(try env.path(".packs"));
        for (test_files[0 .. test_files.len - 1] ++ test_kept) |suffix| {
            // SQLite reads its own two: none has a row in it.
            const text = if (suffix[0] == '-') "" else "text";
            try env.tmp.dir.writeFile(.{ .sub_path = try env.path(suffix), .data = text });
        }
    }

    fn there(env: *Env, suffix: []const u8) !bool {
        env.tmp.dir.access(try env.path(suffix), .{}) catch return false;
        return true;
    }

    fn run(env: *Env, data: []const u8) Error!void {
        env.said = .empty;
        env.errors = .empty;
        const out = env.said.writer(env.arena());
        const errors = env.errors.writer(env.arena());
        return reset(env.arena(), out.any(), errors.any(), data);
    }

    fn sql(env: *Env, text: [*:0]const u8) !void {
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(env.db, &db));
        defer _ = c.sqlite3_close(db);

        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, text, null, null, null));
    }

    fn mark(env: *Env) !data_mark.Found {
        var failure: database_copy.Failure = .{};
        const db = try database_copy.source_open(env.db, &failure);
        defer _ = c.sqlite3_close(db);

        return data_mark.read(db);
    }

    /// `$` in `words` is the data's folder. Every file is there still.
    fn refused(env: *Env, words: []const u8) !void {
        const before = try env.tmp.dir.readFileAlloc(env.arena(), try env.path(""), 1 << 20);
        try testing.expectError(error.Refused, env.run(env.data));
        const expected = try std.mem.replaceOwned(u8, env.arena(), words, "$", env.data);
        try testing.expectStringStartsWith(env.errors.items, expected);
        const by_hand = "delete it by hand: ";
        try testing.expect(std.mem.indexOf(u8, env.errors.items, by_hand) != null);
        try testing.expectEqualStrings("", env.said.items);
        const after = try env.tmp.dir.readFileAlloc(env.arena(), try env.path(""), 1 << 20);
        try testing.expectEqualStrings(before, after);
        for (test_files ++ test_kept) |suffix| try testing.expect(try env.there(suffix));
    }
};

test "reset: development data goes, each file by its whole path, and what is not ours stays" {
    var env: Env = undefined;
    try env.init(.dev);
    defer env.deinit();

    try env.fill();
    try env.tmp.dir.writeFile(.{ .sub_path = try env.path(".packs/notes.txt"), .data = "mine" });
    // The folder is named by a link: what is said is where the files were.
    try env.tmp.dir.symLink("data", "link", .{ .is_directory = true });
    const link = try std.fs.path.join(env.arena(), &.{ std.fs.path.dirname(env.data).?, "link/" });
    try env.run(link);
    try testing.expectEqualStrings("", env.errors.items);
    for (test_files) |suffix| {
        try testing.expect(!try env.there(suffix));
        // SQLite deletes its own two when it is the last to close them.
        if (suffix.len > 0 and suffix[0] == '-') continue;
        const line = try std.fmt.allocPrint(env.arena(), "deleted {s}{s}\n", .{ env.db, suffix });
        try testing.expect(std.mem.indexOf(u8, env.said.items, line) != null);
    }
    for (test_kept ++ [_][]const u8{".packs/notes.txt"}) |suffix| {
        try testing.expect(try env.there(suffix));
    }
    const kept = try std.fmt.allocPrint(env.arena(), "kept {s}.packs: 1 of the files in it are " ++
        "not the server's\n", .{env.db});
    try testing.expect(std.mem.indexOf(u8, env.said.items, kept) != null);

    // Again, with nothing there.
    try testing.expectError(error.Refused, env.run(env.data));
    try testing.expectStringStartsWith(env.errors.items, "error[database_missing]: there is " ++
        "no database in ");
}

test "reset: a site's data, one with no mark and one whose mark is not read are kept" {
    const cases = [_]struct { sql: ?[*:0]const u8, words: []const u8 }{
        .{ .sql = null, .words = "error[data_of_site]: $ is a site's data, so nothing was " ++
            "deleted\n" ++
            "  --> $/tiger_web.db\n" ++
            "  = why: `create` or `restore` made it, or a server without --development ran on " ++
            "it, and reset deletes only what was made to be thrown away\n" },
        .{
            .sql = "DROP TABLE tiger_web_data;",
            .words = "error[data_unmarked]: $/tiger_web.db does not say that it is development " ++
                "data, so it is taken for a site's and nothing was deleted\n",
        },
        .{
            .sql = "UPDATE tiger_web_data SET made_as = 'dev';",
            .words = "error[data_unsure]: $/tiger_web.db cannot be asked whose data it is, so " ++
                "it is taken for a site's and nothing was deleted\n" ++
                "  = cause: its table tiger_web_data is not as the server writes it\n",
        },
    };
    for (cases) |case| {
        var env: Env = undefined;
        try env.init(.create);
        defer env.deinit();

        if (case.sql) |sql| try env.sql(sql);
        try env.fill();
        try env.refused(case.words);
    }
}

test "reset: a development's database that is damaged is kept" {
    var env: Env = undefined;
    try env.init(.dev);
    defer env.deinit();

    const file = try env.tmp.dir.openFile(try env.path(""), .{ .mode = .read_write });
    // Past the header, on the page that lists the tables.
    try file.pwriteAll("\xff" ** 64, 100);
    file.close();
    try env.fill();
    try env.refused("error[data_unsure]: $/tiger_web.db cannot be asked whose data it is, so it " ++
        "is taken for a site's and nothing was deleted\n" ++
        "  = cause: database disk image is malformed\n");
}

test "reset: refused while a server holds the lock" {
    var env: Env = undefined;
    try env.init(.dev);
    defer env.deinit();

    try env.fill();
    const server = try database_lock.acquire(env.db, .existing);
    try testing.expectError(error.Refused, env.run(env.data));
    posix.close(server);
    const in_use = "is in use by another server";
    try testing.expect(std.mem.indexOf(u8, env.errors.items, in_use) != null);
    for (test_files ++ test_kept) |suffix| try testing.expect(try env.there(suffix));
    try testing.expectEqual(.development, try env.mark());
}

test "reset: no server can start from the first check to the last deletion" {
    var env: Env = undefined;
    try env.init(.dev);
    defer env.deinit();

    const nowhere = std.io.null_writer.any();
    const work: Reset = .{
        .arena = env.arena(),
        .out = nowhere,
        .errors = nowhere,
        .folder = env.data,
        .db = env.db,
    };
    const lock = try database_lock.acquire(env.db, .existing);
    // SQLite opens the file and closes it in the first two steps. A lock of
    // fcntl(2) would be gone with the first close of any descriptor of the
    // file; a start takes this one, flock(2)'s, which is its descriptor's.
    try mark_check(&work);
    try testing.expect(try locked(env.db));
    try deletion_begin(&work);
    try testing.expect(try locked(env.db));
    try testing.expectEqual(.resetting, try env.mark());
    try testing.expect(try locked(env.db));
    // Once it is closed one can: nothing else kept it out.
    posix.close(lock);
    try testing.expect(!try locked(env.db));
}

/// Whether a server that starts now would be kept out.
fn locked(path: [:0]const u8) !bool {
    const fd = try posix.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    defer posix.close(fd);

    posix.flock(fd, posix.LOCK.EX | posix.LOCK.NB) catch |err| switch (err) {
        error.WouldBlock => return true,
        else => return err,
    };
    return false;
}

test "reset: stopped after any of its steps, the database says so, and the next one ends it" {
    for (0..test_files.len) |deleted| {
        var env: Env = undefined;
        try env.init(.dev);
        defer env.deinit();

        const nowhere = std.io.null_writer.any();
        try deletion_begin(&.{
            .arena = env.arena(),
            .out = nowhere,
            .errors = nowhere,
            .folder = env.data,
            .db = env.db,
        });
        try env.fill();
        for (test_files[0..deleted]) |suffix| try env.tmp.dir.deleteFile(try env.path(suffix));
        try testing.expectEqual(.resetting, try env.mark());
        // `create` and `dev` make nothing in its place.
        const refused = create_command.create(env.arena(), nowhere, nowhere, env.data);
        try testing.expectError(error.Refused, refused);
        try create_command.create_development(env.arena(), nowhere, env.data);
        try testing.expectEqual(.resetting, try env.mark());

        try env.run(env.data);
        for (test_files) |suffix| try testing.expect(!try env.there(suffix));
        for (test_kept) |suffix| try testing.expect(try env.there(suffix));
    }
}

test "reset: a database that something emptied is no reset that was stopped" {
    var env: Env = undefined;
    try env.init(.create);
    defer env.deinit();

    try env.tmp.dir.writeFile(.{ .sub_path = try env.path(""), .data = "" });
    try env.fill();
    try env.refused("error[data_unsure]: $/tiger_web.db is empty, so it is taken for a site's " ++
        "and nothing was deleted\n");
}

test "reset: what is no database, a link to one and a folder in its place are kept" {
    var env: Env = undefined;
    try env.init(.nobody);
    defer env.deinit();

    // The last two begin as the header does: one stops short of its end,
    // and one differs in its last byte.
    for ([_][]const u8{ "{}\n", "SQLite format 3", "SQLite format 3\nand notes" }) |text| {
        try env.tmp.dir.writeFile(.{ .sub_path = try env.path(""), .data = text });
        try env.fill();
        try env.refused("error[not_a_database]: $/tiger_web.db is not a database, so it was not " ++
            "deleted\n");
    }
    try env.tmp.dir.deleteFile(try env.path(""));
    try env.tmp.dir.makeDir(try env.path(""));
    try testing.expectError(error.Refused, env.run(env.data));
    try testing.expect(std.mem.indexOf(u8, env.errors.items, "is not a database") != null);

    // A link to development data that is somebody else's.
    var other: Env = undefined;
    try other.init(.dev);
    defer other.deinit();

    try env.tmp.dir.deleteDir(try env.path(""));
    try env.tmp.dir.symLink(other.db, try env.path(""), .{});
    try testing.expectError(error.Refused, env.run(env.data));
    try testing.expect(std.mem.indexOf(u8, env.errors.items, "is a link to another file") != null);
    try testing.expectEqual(.development, try other.mark());
}

test "reset: a file that cannot be deleted stops it, and the next one ends it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // Root may delete a file in any folder.
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;

    var env: Env = undefined;
    try env.init(.dev);
    defer env.deinit();

    try env.fill();
    const packs = try env.path(".packs");
    try posix.fchmodat(env.tmp.dir.fd, packs, 0o500, 0);
    const stopped = env.run(env.data);
    try posix.fchmodat(env.tmp.dir.fd, packs, 0o700, 0);
    try testing.expectError(error.Refused, stopped);
    try testing.expectEqualStrings(try std.fmt.allocPrint(env.arena(), "error[reset_stopped]: " ++
        "the reset stopped: a file could not be deleted\n" ++
        "  --> {0s}.packs/unfinished-1\n" ++
        "  = saved: not known: the database is there, and files beside it may be gone. No " ++
        "server starts on it\n" ++
        "  = cause: AccessDenied\n" ++
        "  = help: when that is cured, `tiger-web reset` again ends it. `ls -la {1s}` says " ++
        "whose the files are\n", .{ env.db, env.data }), env.errors.items);
    try testing.expectEqual(.resetting, try env.mark());

    // The log, by a folder in its place: the database is there after it.
    try env.tmp.dir.deleteFile(try env.path(".wal"));
    try env.tmp.dir.makeDir(try env.path(".wal"));
    try testing.expectError(error.Refused, env.run(env.data));
    try testing.expectEqual(.resetting, try env.mark());
    try env.tmp.dir.deleteDir(try env.path(".wal"));
    try env.run(env.data);
    for (test_files) |suffix| try testing.expect(!try env.there(suffix));
}

test "reset: what `restore` put in place is a site's, whatever the backup said" {
    const backup_command = @import("backup_command.zig");
    const restore_command = @import("restore_command.zig");
    // `resetting` is what a backup made of a reset that was stopped says.
    for ([_]data_mark.Found{ .development, .resetting, .none }) |said| {
        var env: Env = undefined;
        try env.init(.dev);
        defer env.deinit();

        const nowhere = std.io.null_writer.any();
        switch (said) {
            .development => {},
            .resetting => try env.sql("UPDATE tiger_web_data SET made_as = 'resetting';"),
            .none => try env.sql("DROP TABLE tiger_web_data;"),
            .site, .unreadable => unreachable,
        }
        const file = try std.fs.path.join(env.arena(), &.{ env.data, "..", "backup.db" });
        try backup_command.backup(env.arena(), nowhere, nowhere, env.data, file);
        try restore_command.restore(env.arena(), nowhere, nowhere, env.data, file);
        try testing.expectEqual(.site, try env.mark());
        try testing.expectError(error.Refused, env.run(env.data));
        try testing.expectStringStartsWith(env.errors.items, "error[data_of_site]: ");
        try testing.expect(std.mem.indexOf(u8, env.errors.items, " is a site's data") != null);
        try testing.expect(try env.there(""));
    }
}
