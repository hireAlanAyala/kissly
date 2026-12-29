//! `tiger-web create --data=<folder>`: make a site's database, once. `start`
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
//! from here is its lineage, in the table `tiger_web_log`; that it is a
//! site's, and not `dev`'s, its mark (`framework/data_mark.zig`).

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

const App = @import("app.zig");
const data_folder = @import("data_folder.zig");
const database_copy = @import("framework/database_copy.zig");
const database_lock = @import("framework/database_lock.zig");
const migrations = @import("framework/migrations.zig");
const Mark = @import("framework/data_mark.zig").Mark;
const start_command = @import("start_command.zig");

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
    try database_make(arena, errors, db, .site, null);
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
    start_command.after_write(out, folder, .new, App.uses_pack, App.uses_pack_delete) catch {};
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
    // A restore that was stopped, which the same checks say.
    if (try data_folder.unsettled_find(arena, data) != null) return;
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
    // Gone before there is a new one: SQLite takes the rows of any -wal
    // of that name into it.
    try folder_sync(errors, folder);
    try database_make(arena, errors, db, .development, errors);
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
    mark: Mark,
    report_writer: ?std.io.AnyWriter,
) Error!void {
    assert(std.mem.endsWith(u8, db, data_folder.database_name));
    const path = try std.mem.concatWithSentinel(arena, u8, &.{ db, name_suffix }, 0);
    const lock = database_lock.acquire(path, .create) catch |err| {
        switch (err) {
            error.DatabaseInUse => command_error.write(errors, .create_running, "another " ++
                "`create` is at work on {s}\n" ++
                "  = help: wait for it to end\n", .{db}) catch {},
            // A name that is not a database's yet, so nobody's rows.
            error.DatabaseLinked => command_error.write(errors, .database_linked, "{s} is a " ++
                "hard link, and what is made in it would be made in another file too\n" ++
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
    try database_fill(errors, path, db, mark, &report);
    // The last connection's close moved every row into the file.
    const wal_path = try std.mem.concat(arena, u8, &.{ path, "-wal" });
    if (std.fs.cwd().access(wal_path, .{})) |_| {
        return refuse(errors, wal_path, "was not taken into the database", error.Unexpected);
    } else |_| {}
    database_copy.sync(lock) catch |err| return refuse(errors, path, "could not be synced", err);
    database_copy.rename_new(path, db) catch |err| switch (err) {
        error.PathAlreadyExists => {
            const folder = std.fs.path.dirname(db) orelse ".";
            data_folder.database_there_write(errors, folder) catch {};
            return error.Refused;
        },
        else => return refuse(errors, db, "could not be named", err),
    };
    try folder_sync(errors, std.fs.path.dirname(db) orelse ".");
}

/// The tables, by the steps a start takes (`server_run`), the lineage, and
/// whose data it is: in the file before it has its name, so that no
/// database of ours is ever without its mark.
fn database_fill(
    errors: std.io.AnyWriter,
    path: [:0]const u8,
    db: []const u8,
    mark: Mark,
    report: *const migrations.Report,
) Error!void {
    var storage = App.Storage.open(path) catch |err| {
        return refuse(errors, db, "could not be made", err);
    };
    defer storage.deinit();

    if (storage.settings_begin()) |refusal| return refused_write(errors, &refusal, db);
    storage.log_identity_create(lineage_new());
    if (storage.mark_write(mark)) |refusal| return refused_write(errors, &refusal, db);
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
    command_error.write(errors, .create_failed, "{s} {s}\n" ++
        "  = saved: no site was made\n" ++
        "  = cause: {s}\n" ++
        "  = help: if the disk is full, make room on it (`df -h` shows what is free); if your " ++
        "user may not write there, `ls -ld` says whose the folder is. Then give the command " ++
        "again\n", .{ path, what, @errorName(err) }) catch {};
    return error.Refused;
}

/// The lineage of a new database: random, so that no two share one.
pub fn lineage_new() u128 {
    while (true) {
        const lineage = std.crypto.random.int(u128);
        if (lineage != 0) return lineage;
    }
}

/// So that the names in it survive the machine losing power.
fn folder_sync(errors: std.io.AnyWriter, folder: []const u8) Error!void {
    database_copy.folder_sync(folder) catch |err| {
        return refuse(errors, folder, "could not be synced", err);
    };
}
