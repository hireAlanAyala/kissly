//! One server per database, by whatever name it is reached: the lock a
//! server holds on the database's own file for as long as it runs, and
//! `kissly reset` while it deletes.
//!
//! Two servers on one database would each append to a log that names
//! every entry by its place, and a new one would change the tables under
//! an old one that still serves (`migrations.zig`). A lock is on a file
//! and not on its name: a link, a second mount and two containers on one
//! volume all reach the one file, and meet here. TigerBeetle holds its
//! data file the same way; the loop below is its (`open_data_file` in
//! `io/linux.zig`), with more attempts and a returned error where it
//! stops the process.
//!
//! SQLite's own locks on the file are fcntl(2)'s, which flock(2)'s do not
//! meet, so the `sqlite3` tool can read, and make a backup, beside a
//! server. But closing any descriptor of a file drops every fcntl lock
//! the process has on it. So the descriptor is opened before SQLite
//! opens the file, is closed only after SQLite has, and no other code of
//! a server opens the file (`tidy_database_opens` in `src/tidy.zig`).

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;

const disk = @import("disk.zig");
const start_error = @import("start_error.zig");

const log = std.log.scoped(.database_lock);

/// The tries for a lock another process holds, 50 ms apart. What it
/// bounds: the wait of a start beside a server that is running, two
/// seconds. Why there is one: io_uring keeps a killed process's
/// descriptors open until its last operations have ended, so `dev`, or
/// a supervisor, that starts the next server at once meets the lock of
/// one that is gone. Why 40: TigerBeetle's number for the same lock;
/// with 20 a start after a kill still failed daily in their crash
/// tests. What the last failure gets: `error.DatabaseInUse`, and the start is refused.
const attempts_max = 40;
const attempt_interval_ns = 50 * std.time.ns_per_ms;

pub const Error = error{ DatabaseInUse, DatabaseLinked, DatabaseUnopenable };

/// Whether the file is made when it is not there: by `create` alone.
pub const OpenFile = enum { create, existing };

/// Take the lock on the database at `path`. The descriptor holds it until
/// it is closed, which the kernel does when the process ends; it is closed
/// in a child that runs another program (a sidecar), which would keep the
/// lock after the server's death. Read and written: on a layered file
/// system a file opened to be read alone is another one than the file
/// that is written.
pub fn acquire(path: [:0]const u8, file: OpenFile) Error!posix.fd_t {
    return acquire_waiting(path, file, {}, struct {
        fn wait(_: void) void {
            std.time.sleep(attempt_interval_ns);
        }
    }.wait);
}

/// `acquire`, given what it does between two tries: a test counts the
/// waits, so that it does not depend on how fast the machine is.
fn acquire_waiting(
    path: [:0]const u8,
    file: OpenFile,
    context: anytype,
    comptime wait: fn (@TypeOf(context)) void,
) Error!posix.fd_t {
    assert(path.len > 0);
    var fd = try file_open(path, file);
    errdefer posix.close(fd);

    for (0..attempts_max) |attempt| {
        if (attempt > 0) {
            wait(context);
            // What was waited for may have put another file under the
            // name: a lock on the one that is gone keeps nobody out.
            const again = try file_open(path, file);
            posix.close(fd);
            fd = again;
        }
        // An advisory lock: it works only between processes that take it.
        posix.flock(fd, posix.LOCK.EX | posix.LOCK.NB) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => {
                log.warn("{s}: cannot be locked: {}", .{ path, err });
                return error.DatabaseUnopenable;
            },
        };
        const held = posix.fstat(fd) catch return error.DatabaseUnopenable;
        const named = posix.fstatatZ(posix.AT.FDCWD, path, 0) catch continue;
        if (held.ino != named.ino or held.dev != named.dev) continue;
        // Asked with the lock held: while a server runs, its other name
        // is refused as that server's.
        if (held.nlink > 1) return error.DatabaseLinked;
        return fd;
    }
    return error.DatabaseInUse;
}

fn file_open(path: [:0]const u8, file: OpenFile) error{DatabaseUnopenable}!posix.fd_t {
    return posix.open(
        path,
        .{ .ACCMODE = .RDWR, .CREAT = file == .create, .CLOEXEC = true },
        0o600,
    ) catch |err| {
        log.warn("{s}: cannot be opened: {}", .{ path, err });
        return error.DatabaseUnopenable;
    };
}

/// Why a start, or a reset, does not get the database `db`.
pub fn refusal_write(w: anytype, err: Error, db: []const u8) !void {
    switch (err) {
        error.DatabaseInUse => {
            const holder = server_find(db);
            try start_error.write(w, .database_in_use, "{s} is in use by another server{}\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: two servers would write one database and one log\n" ++
                "  = help: stop the other one first\n", .{
                db, disk.HolderSaid{
                    .holder = if (holder) |*found| found else null,
                    .named = false,
                },
            });
        },
        error.DatabaseLinked => try start_error.write(w, .database_linked, "{s} has another " ++
            "name too: a hard link\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: SQLite keeps saved rows in a file named after the name it was given, " ++
            "so a program that opens the other name does not see them, and can damage the " ++
            "database\n" ++
            "  = help: `find / -xdev -samefile {s}` says its names. When no program uses " ++
            "another one, take that name away with `unlink`: the file and its rows stay " ++
            "under this one\n", .{ db, db }),
        error.DatabaseUnopenable => {
            // Asked again, for the system's word: an error carries none.
            const cause = if (std.fs.cwd().access(db, .{ .mode = .read_write })) |_|
                "it can be, now: something else was at work on it"
            else |access_err|
                @errorName(access_err);
            try start_error.write(w, .database_unopened, "{s} could not be opened\n" ++
                "  = saved: nothing was changed\n" ++
                "  = cause: {s}\n" ++
                "  = help: `ls -la {s}` says whose the files are\n", .{
                db, cause, std.fs.path.dirname(db) orelse ".",
            });
        },
    }
}

/// The server that holds the lock. Null when the system does not say, as
/// of one in another container.
fn server_find(db: []const u8) ?disk.Holder {
    const stat = posix.fstatat(posix.AT.FDCWD, db, 0) catch return null;
    return disk.holder_find(&.{stat}, .server);
}

test "database lock: held until its descriptor is closed, and not inherited" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/site.db", .{dir});

    const first = try acquire(path, .create);
    // A lock belongs to the open file, not to the process: a second
    // descriptor stands for a second server.
    try std.testing.expectError(error.DatabaseInUse, acquire(path, .create));
    const flags = try posix.fcntl(first, posix.F.GETFD, 0);
    try std.testing.expect(flags & posix.FD_CLOEXEC != 0);

    posix.close(first);
    posix.close(try acquire(path, .create));

    // Only `create` makes the file.
    try tmp.dir.deleteFile("site.db");
    try std.testing.expectError(error.DatabaseUnopenable, acquire(path, .existing));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile("site.db"));
}

test "database lock: another name of the file is refused, with a server on it or not" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/site.db", .{dir});
    var other_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const other = try std.fmt.bufPrintZ(&other_buffer, "{s}/other.db", .{dir});
    const linked = try std.fmt.allocPrint(
        std.testing.allocator,
        "error[database_linked]: {s} has another name too: a hard link\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: SQLite keeps saved rows in a file named after the name it was given, so a " ++
            "program that opens the other name does not see them, and can damage the database\n" ++
            "  = help: `find / -xdev -samefile {s}` says its names. When no program uses " ++
            "another one, take that name away with `unlink`: the file and its rows stay under " ++
            "this one\n",
        .{ path, path },
    );
    defer std.testing.allocator.free(linked);

    const server = try acquire(path, .create);
    try posix.link(path, other);
    try std.testing.expectError(error.DatabaseInUse, acquire(other, .existing));
    posix.close(server);
    try std.testing.expectError(error.DatabaseLinked, acquire(path, .existing));
    try std.testing.expectError(error.DatabaseLinked, acquire(other, .existing));
    var said = std.ArrayList(u8).init(std.testing.allocator);
    defer said.deinit();

    try refusal_write(said.writer(), error.DatabaseLinked, path);
    try std.testing.expectEqualStrings(linked, said.items);
    // What it says to do is what works.
    try posix.unlink(other);
    posix.close(try acquire(path, .existing));
}

test "database lock: a start waits for the lock of a server that is ending" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buffer);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buffer, "{s}/site.db", .{dir});

    // The server that is ending lets go during the wait `ends_at`, or
    // does not.
    const Ending = struct {
        fd: posix.fd_t,
        ends_at: ?u32,
        waits: u32 = 0,

        fn wait(ending: *@This()) void {
            ending.waits += 1;
            if (ending.waits == ending.ends_at) posix.close(ending.fd);
        }
    };

    // The last wait is still in time.
    for ([_]u32{ 1, 3, attempts_max - 1 }) |ends_at| {
        var ending: Ending = .{ .fd = try acquire(path, .create), .ends_at = ends_at };
        posix.close(try acquire_waiting(path, .existing, &ending, Ending.wait));
        try std.testing.expectEqual(ends_at, ending.waits);
    }

    // One that does not end is waited for only so long.
    var running: Ending = .{ .fd = try acquire(path, .create), .ends_at = null };
    defer posix.close(running.fd);

    try std.testing.expectError(
        error.DatabaseInUse,
        acquire_waiting(path, .existing, &running, Ending.wait),
    );
    try std.testing.expectEqual(@as(u32, attempts_max - 1), running.waits);
}
