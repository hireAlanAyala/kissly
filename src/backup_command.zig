//! `tiger-web backup --data=<folder> <file>`: the site's database, as it is
//! at one moment, in one new file; while a server runs on it, or not.
//!
//! The copy is SQLite's own (`framework/database_copy.zig`). It is made
//! under another name (`name_suffix`), read through, synced, and only then
//! given `<file>`, never in the place of a file that is there: a name of a
//! backup is never on a part of one. With it goes how many workers had not
//! finished, by name: that is in the server's log and not in the database,
//! and whoever restores the copy has to know it (`restore_command.zig`).

const std = @import("std");
const command_error = @import("command_error.zig");
const posix = std.posix;

const App = @import("app.zig");
const data_folder = @import("data_folder.zig");
const database_copy = @import("framework/database_copy.zig");
const disk = @import("framework/disk.zig");
const migrations = @import("framework/migrations.zig");
const wal_suffix = @import("framework/wal.zig").file_suffix;
const c = @import("framework/sqlite.zig").c;

/// The unfinished backup's name is the backup's with this added. What a
/// killed one leaves, the next to the same file takes and begins again.
pub const name_suffix = ".unfinished";

pub const Error = error{ Refused, OutOfMemory } || std.io.AnyWriter.Error;

/// Write the database of the folder `data` to `file`, and say on `out`
/// what is in it, or on `errors` why there is none.
pub fn backup(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
    file: []const u8,
) Error!void {
    if (data_folder.backup_refused(arena, errors, data) catch true) return error.Refused;
    if (try file_refused(arena, errors, data, file)) return error.Refused;
    const db = try data_folder.database_path(arena, data);
    const path = try arena.dupeZ(u8, file);
    const unfinished = try std.mem.concatWithSentinel(arena, u8, &.{ file, name_suffix }, 0);

    var failure: database_copy.Failure = .{};
    const made = backup_make(arena, errors, db, unfinished, path, &failure) catch |err| {
        switch (err) {
            error.CopyFailed => {
                try failure_write(errors, &failure);
                return error.Refused;
            },
            else => |other| return other,
        }
    };
    try out.print("{s}: a backup of {s}, {d} MB, read through and synced\n", .{
        file, db, made.size / disk.mb + 1,
    });
    if (made.workers) |*workers| {
        try out.print("{}", .{workers});
        try out.writeAll(if (workers.total() == 0)
            "\n"
        else
            ". A restore says them, and runs none\n");
    } else {
        try out.writeAll("Which workers had not finished is not known: the site's log could not " ++
            "be read\n");
    }
}

const Made = struct { size: u64, workers: ?database_copy.Workers };

fn backup_make(
    arena: std.mem.Allocator,
    errors: std.io.AnyWriter,
    db: [:0]const u8,
    unfinished: [:0]const u8,
    path: [:0]const u8,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!Made {
    const source = try database_copy.source_open(db, failure);
    defer _ = c.sqlite3_close(source);

    const size = database_copy.size_of(source) orelse {
        return failure.set(db, "could not be read", std.mem.span(c.sqlite3_errmsg(source)));
    };
    const folder = std.fs.path.dirname(path) orelse ".";
    // On the site's own disk its room is left to the site.
    const kept: u64 = if (disk_same(folder, db)) disk.free_min else 0;
    if (try room_refused(errors, folder, size, kept, "nothing was made")) return error.Refused;
    const target = try database_copy.Unfinished.begin(unfinished, failure);
    // Last, after SQLite has closed the file.
    defer target.close();
    errdefer target.abandon();

    try database_copy.copy(source, db, &target, failure);
    const workers = try copy_check(arena, errors, db, unfinished, failure);
    if (workers) |*found| try database_copy.workers_write(&target, found, failure);
    try target.finish(path, failure);
    return .{ .size = size, .workers = workers };
}

/// Read the copy through, and what its site's log says of its workers.
fn copy_check(
    arena: std.mem.Allocator,
    errors: std.io.AnyWriter,
    db: []const u8,
    copy: [:0]const u8,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!?database_copy.Workers {
    var words: [256]u8 = undefined;
    if (try database_copy.damage_find_at(copy, &words, failure)) |said| {
        const folder = std.fs.path.dirname(db) orelse ".";
        try command_error.write(errors, .database_damaged, "{s} is damaged, so no backup was " ++
            "made of it\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: {s}\n" ++
            "  = why: part of the file is not what SQLite wrote: the disk changed it, or a " ++
            "program wrote over it\n" ++
            "  = help: {}\n", .{ db, said, migrations.Restore{ .folder = folder } });
        return error.Refused;
    }
    var storage = App.Storage.open_existing(copy) catch {
        return failure.set(copy, "could not be opened", "it was written a moment ago");
    };
    defer storage.deinit();

    if (!storage.log_table_exists()) {
        try command_error.write(errors, .database_not_created, "{s} was not made by " ++
            "`tiger-web create`\n" ++
            "  = saved: nothing was made\n" ++
            "  = help: correct --data: the folder the server was started on\n", .{
            db,
        });
        return error.Refused;
    }
    return workers_beside(arena, &storage, db);
}

/// The workers that had not finished in the database `storage`, a copy of
/// `db`, by the log beside `db`. Null when that does not say.
pub fn workers_beside(
    arena: std.mem.Allocator,
    storage: *App.Storage,
    db: []const u8,
) error{OutOfMemory}!?database_copy.Workers {
    const found = storage.log_identity_read() catch return null;
    const identity = found orelse return null;
    // The marker is at the last worker's entry: at the beginning, none was
    // ever dispatched, and there may be no log yet.
    if (identity.marker_op == 0) return .{ .kinds = &.{} };
    const log_path = try std.mem.concatWithSentinel(arena, u8, &.{ db, wal_suffix }, 0);
    const pending = try App.Wal.PendingIndex.create(arena);
    App.Wal.pending_read(log_path, pending, .{
        .lineage = identity.lineage,
        .marker_op = identity.marker_op,
        .marker_checksum = identity.marker_checksum,
    }) catch return null;
    return try database_copy.Workers.of_pending(arena, pending);
}

fn file_refused(
    arena: std.mem.Allocator,
    w: std.io.AnyWriter,
    data: []const u8,
    file: []const u8,
) Error!bool {
    const cwd = std.fs.cwd();
    const folder = std.fs.path.dirname(file) orelse ".";
    if (file.len == 0 or file[file.len - 1] == '/' or folder_is(file)) {
        try command_error.write(w, .backup_is_folder, "'{s}' is a folder, and a backup is " ++
            "one file\n" ++
            "  = saved: nothing was made\n" ++
            "  = help: name the file: `tiger-web backup --data={s} {s}/shop.db`\n", .{
            file, data, if (file.len == 0) "." else std.mem.trimRight(u8, file, "/"),
        });
        return true;
    }
    if (posix.fstatat(posix.AT.FDCWD, file, posix.AT.SYMLINK_NOFOLLOW)) |_| {
        try command_error.write(w, .backup_exists, "{s} is there already, and a backup is " ++
            "never written over a file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: take another name, with the day in it\n", .{file});
        return true;
    } else |_| {}
    if (!folder_is(folder)) {
        try command_error.write(w, .folder_missing, "the folder {s} is not there\n" ++
            "  = saved: nothing was made\n" ++
            "  = why: a backup makes no folder: a disk that is not mounted looks like this " ++
            "too\n" ++
            "  = help: mount it, or make the folder\n", .{folder});
        return true;
    }
    // Those names are the server's own there.
    const name = std.fs.path.basename(file);
    if (!std.mem.startsWith(u8, name, data_folder.database_name)) return false;
    const there = cwd.realpathAlloc(arena, folder) catch return false;
    const site = cwd.realpathAlloc(arena, data) catch return false;
    if (!std.mem.eql(u8, there, site)) return false;
    try command_error.write(w, .backup_among_data, "{s} would be among the site's own " ++
        "files\n" ++
        "  = saved: nothing was made\n" ++
        "  = why: names there that begin with " ++ data_folder.database_name ++ " are the " ++
        "server's, and a restore moves them aside\n" ++
        "  = help: name a file in another folder, best on another disk\n", .{
        file,
    });
    return true;
}

fn folder_is(path: []const u8) bool {
    const stat = posix.fstatat(posix.AT.FDCWD, path, 0) catch return false;
    return posix.S.ISDIR(stat.mode);
}

fn disk_same(a: []const u8, b: []const u8) bool {
    const stat_a = posix.fstatat(posix.AT.FDCWD, a, 0) catch return true;
    const stat_b = posix.fstatat(posix.AT.FDCWD, b, 0) catch return true;
    return stat_a.dev == stat_b.dev;
}

/// Whether `size` bytes do not fit in `folder` with `kept` left free.
pub fn room_refused(
    w: std.io.AnyWriter,
    folder: []const u8,
    size: u64,
    kept: u64,
    comptime outcome: []const u8,
) !bool {
    const free = disk.free_bytes_at(folder) orelse return false;
    if (free >= size +| kept) return false;
    const needed = (size +| kept) / disk.mb + 1;
    const title = "the disk of {s} has no room for a copy of the database: {d} MB are needed, " ++
        "and {d} MB are free\n";
    const said = "  = saved: " ++ outcome ++ "\n";
    const help = "  = help: make room on it (`df -h` shows what is free), or take another disk\n";
    if (kept == 0) {
        try command_error.write(w, .disk_full, title ++ said ++ help, .{
            folder, needed, free / disk.mb,
        });
    } else {
        try command_error.write(w, .disk_full, title ++ said ++
            "  = why: {d} MB of it stay free, for the site to go on\n" ++ help, .{
            folder, needed, free / disk.mb, kept / disk.mb,
        });
    }
    return true;
}

fn failure_write(w: std.io.AnyWriter, failure: *const database_copy.Failure) !void {
    try command_error.write(w, .backup_failed, "no backup was made\n" ++
        "  = saved: the site is as it was, and nothing is left of the backup\n" ++
        "  = cause: {}\n" ++
        "  = help: if the disk is full, make room on it (`df -h` shows what is free), then give " ++
        "the command again\n", .{failure});
}
