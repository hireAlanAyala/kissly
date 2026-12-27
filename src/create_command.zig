//! `tiger-web create <folder>`: make a site's database, once. `start`
//! never makes one, so that a deleted database, a disk that was not
//! mounted and a path typed wrong are each a refusal, and not a new,
//! empty site. TigerBeetle has the same two steps, `format` and `start`.
//!
//! The database is made whole under another name (`name_suffix`), closed,
//! synced, and only then given its own, never in the place of a file that
//! is there. So the name is never on a database that is half made: a
//! `create` that was killed left no database, and the next one begins
//! again. Two at once are kept apart by a lock on the unfinished file.
//!
//! No log is made with it: a log is of the server's work, and its first
//! start begins one (`framework/wal.zig`). What says that a database came
//! from here is its lineage, in the table `tiger_web_log`.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;
const stdx = @import("stdx");

const App = @import("app.zig");
const data_folder = @import("data_folder.zig");
const database_lock = @import("framework/database_lock.zig");
const migrations = @import("framework/migrations.zig");

/// The unfinished database's name is the database's with this added.
const name_suffix = ".creating";

const Error = error{ Refused, OutOfMemory };

/// Make the database of the folder `data`, and the folder when its parent
/// is there. Why not is said on `errors`.
pub fn create(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
) Error!void {
    if (data_folder.create_refused(arena, errors, data) catch true) return error.Refused;
    const folder = data_folder.folder_name(data);
    const made = try folder_make(errors, folder);
    // Empty still, when it was made here and nothing came of it.
    errdefer if (made) std.fs.cwd().deleteDir(folder) catch {};

    const db = try data_folder.database_path(arena, data);
    try database_make(arena, errors, db, null);
    if (made) try folder_sync(errors, std.fs.path.dirname(folder) orelse ".");
    const count = App.schema.migrations.len;
    if (count > 0) {
        out.print("{s}: a new database, made from schema.sql (migrations 1 to {d})\n", .{
            db, count,
        }) catch {};
    } else {
        // A project without tables: it has no schema.sql.
        out.print("{s}: a new database, with no tables of the project's\n", .{db}) catch {};
    }
    out.print("To run the site on it: tiger-web start --data={s}\n", .{folder}) catch {};
}

/// The database of `tiger-web dev`, which is there to be thrown away: when
/// it is gone, what is left of it goes too, and a new one is made. Said on
/// `errors`, as a start says a migration it applies.
pub fn create_development(
    arena: std.mem.Allocator,
    errors: std.io.AnyWriter,
    data: []const u8,
) Error!void {
    const cwd = std.fs.cwd();
    const db = try data_folder.database_path(arena, data);
    // One that is there is the start's own checks' to refuse, an empty
    // one too.
    if (cwd.access(db, .{})) |_| return else |err| switch (err) {
        error.FileNotFound => {},
        else => return,
    }
    const folder = data_folder.folder_name(data);
    cwd.makePath(folder) catch |err| {
        return refuse(errors, folder, "could not be made", err);
    };
    const wal = @import("framework/wal.zig");
    for ([_][]const u8{ "-wal", "-shm", wal.file_suffix }) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        cwd.deleteFile(path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return refuse(errors, path, "could not be deleted", err),
        };
    }
    try database_make(arena, errors, db, errors);
}

/// True when it was made.
fn folder_make(errors: std.io.AnyWriter, folder: []const u8) Error!bool {
    posix.mkdir(folder, 0o700) catch |err| switch (err) {
        error.PathAlreadyExists => return false,
        else => return refuse(errors, folder, "could not be made", err),
    };
    return true;
}

fn database_make(
    arena: std.mem.Allocator,
    errors: std.io.AnyWriter,
    db: [:0]const u8,
    report_writer: ?std.io.AnyWriter,
) Error!void {
    assert(std.mem.endsWith(u8, db, data_folder.database_name));
    const path = try std.mem.concatWithSentinel(arena, u8, &.{ db, name_suffix }, 0);
    const lock = database_lock.acquire(path, .create) catch |err| {
        switch (err) {
            error.DatabaseInUse => errors.print("error: another `create` is at work on {s}\n" ++
                "  = help: wait for it to end\n", .{db}) catch {},
            // A name that is not a database's yet, so nobody's rows.
            error.DatabaseLinked => errors.print("error: {s} is a hard link, and what is " ++
                "made in it would be made in another file too\n" ++
                "  = help: take another folder\n", .{path}) catch {},
            error.DatabaseUnopenable => {}, // Said by `acquire`.
        }
        return error.Refused;
    };
    // Held until the database has its name; SQLite has no connection to
    // the file by then, whose locks the close would drop.
    defer posix.close(lock);

    // What a `create` that was killed left.
    posix.ftruncate(lock, 0) catch |err| return refuse(errors, path, "could not be cut", err);
    for ([_][]const u8{ "-wal", "-shm" }) |suffix| {
        std.fs.cwd().deleteFile(try std.mem.concat(arena, u8, &.{ path, suffix })) catch {};
    }
    // From here a failure leaves nothing with the unfinished name.
    errdefer std.fs.cwd().deleteFile(path) catch {};

    const report: migrations.Report = .{
        .writer = report_writer,
        .db_path = db,
        .now_ms = std.time.milliTimestamp(),
    };
    try database_fill(errors, path, db, &report);
    // The last connection's close moved every row into the file.
    const wal_path = try std.mem.concat(arena, u8, &.{ path, "-wal" });
    if (std.fs.cwd().access(wal_path, .{})) |_| {
        return refuse(errors, wal_path, "was not taken into the database", error.Unexpected);
    } else |_| {}
    posix.fsync(lock) catch |err| return refuse(errors, path, "could not be synced", err);
    rename_new(path, db) catch |err| switch (err) {
        error.PathAlreadyExists => {
            const folder = std.fs.path.dirname(db) orelse ".";
            data_folder.database_there_write(errors, folder) catch {};
            return error.Refused;
        },
        else => return refuse(errors, db, "could not be named", err),
    };
    try folder_sync(errors, std.fs.path.dirname(db) orelse ".");
}

/// The tables, by the steps a start takes (`server_run`), and the lineage.
fn database_fill(
    errors: std.io.AnyWriter,
    path: [:0]const u8,
    db: []const u8,
    report: *const migrations.Report,
) Error!void {
    var storage = App.Storage.open(path) catch |err| {
        return refuse(errors, db, "could not be made", err);
    };
    defer storage.deinit();

    if (storage.settings_begin()) |refusal| return refused_write(errors, &refusal, db);
    storage.log_identity_create(lineage_new());
    if (storage.migrate(report)) |refusal| return refused_write(errors, &refusal, db);
    storage.ready();
}

fn refused_write(
    errors: std.io.AnyWriter,
    refusal: *const migrations.Refusal,
    db: []const u8,
) error{Refused} {
    migrations.refusal_write(errors, refusal, &App.schema, db) catch {};
    return error.Refused;
}

fn refuse(
    errors: std.io.AnyWriter,
    path: []const u8,
    what: []const u8,
    err: anyerror,
) error{Refused} {
    errors.print("error: {s} {s}: {s}\n", .{ path, what, @errorName(err) }) catch {};
    return error.Refused;
}

/// The lineage of a new database: random, so that no two share one.
fn lineage_new() u128 {
    while (true) {
        const lineage = std.crypto.random.int(u128);
        if (lineage != 0) return lineage;
    }
}

/// Rename, and never in the place of a file that is there. A file system
/// without that call (renameat2(2): EINVAL) is asked first: the lock on
/// the unfinished file keeps any other `create` out in between.
fn rename_new(from: [:0]const u8, to: [:0]const u8) !void {
    if (builtin.os.tag == .linux) {
        const cwd = posix.AT.FDCWD;
        const no_replace = 1;
        const rc = std.os.linux.renameat2(cwd, from, cwd, to, no_replace);
        switch (std.os.linux.E.init(rc)) {
            .SUCCESS => return,
            .EXIST => return error.PathAlreadyExists,
            .INVAL, .NOSYS => {},
            else => |errno| return stdx.unexpected_errno("renameat2", errno),
        }
    }
    if (std.fs.cwd().access(to, .{})) |_| return error.PathAlreadyExists else |_| {}
    return posix.renameZ(from, to);
}

/// So that the names in it survive the machine losing power.
fn folder_sync(errors: std.io.AnyWriter, folder: []const u8) Error!void {
    const fd = posix.open(folder, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch |err| {
        return refuse(errors, folder, "could not be opened", err);
    };
    defer posix.close(fd);

    posix.fsync(fd) catch |err| return refuse(errors, folder, "could not be synced", err);
}

test "create: a new name is never put in the place of a file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &buffer);
    var from_buffer: [std.fs.max_path_bytes]u8 = undefined;
    var to_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const from = try std.fmt.bufPrintZ(&from_buffer, "{s}/from", .{dir});
    const to = try std.fmt.bufPrintZ(&to_buffer, "{s}/to", .{dir});
    try tmp.dir.writeFile(.{ .sub_path = "from", .data = "new" });
    try tmp.dir.writeFile(.{ .sub_path = "to", .data = "rows" });
    try std.testing.expectError(error.PathAlreadyExists, rename_new(from, to));
    var read: [8]u8 = undefined;
    try std.testing.expectEqualStrings("rows", try tmp.dir.readFile("to", &read));
    try tmp.dir.deleteFile("to");
    try rename_new(from, to);
    try std.testing.expectEqualStrings("new", try tmp.dir.readFile("to", &read));
}
