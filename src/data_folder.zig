//! The folder a site's data is in, as `--data` names it: the names of the
//! files in it, and why a start, or a `create`, refuses it. All of it is
//! asked before SQLite is opened, and opens none of the files.
//!
//! The person names the place, and the framework names the files. Which
//! disk the data is on, and what is backed up, is a question a business
//! has; which files a database is made of is not one
//! (`docs/internal/decision-database.md`).
//!
//! Each refusal is a way saved rows were lost, or could be: a folder that
//! a deployment replaces, a disk that was not mounted, a file system that
//! is gone with the machine's memory or does not hold a lock. `kissly
//! dev` skips those of the place: its database is there to be thrown
//! away.

const std = @import("std");
const builtin = @import("builtin");
const start_error = @import("dte/start_error.zig");
const assert = std.debug.assert;
const stdx = @import("stdx");

const disk = @import("dte/disk.zig");
const migrations = @import("dte/migrations.zig");
const RestoredAs = @import("dte/storage_packs.zig").RestoredAs;
const database_copy = @import("dte/database_copy.zig");
const failures_suffix = @import("dte/failure_record.zig").file_suffix;
const log_suffix = @import("dte/wal.zig").file_suffix;

/// The database's file in the folder. Everything else in it that is the
/// server's has a name that begins with this one.
pub const database_name = "site.db";

/// The files of a trouble and of its cure. Each is there only until a
/// restore has ended, and a start refuses while one is (`unsettled_find`).
///
/// A server that lost its files writes what was saved to `rescuing`, which
/// has the name `rescued` and a time when it is whole; one whose database
/// was written over in place leaves `overwritten`, empty, since it has
/// nothing true to write (`rescue.zig`).
pub const rescuing_name = database_name ++ ".rescuing";
pub const rescued_prefix = database_name ++ ".rescued-";
pub const overwritten_name = database_name ++ ".overwritten";
/// A restore keeps in `restore_from`, for as long as it is at work, which
/// file it was given and where it puts what was there, copies to
/// `restoring`, and has the whole copy as `restored` until it has moved the
/// files that were there into the folder `replaced`
/// (`restore_command.zig`).
pub const restore_from_name = database_name ++ ".restore-from";
pub const restoring_name = database_name ++ ".restoring";
pub const restored_name = database_name ++ ".restored";
pub const replaced_prefix = database_name ++ ".replaced-";

/// The socket the processes a server starts for the handlers connect to,
/// when `--sidecar` names no other. In the folder, and its owner's alone
/// (`open_unix_listener`, io.zig): it was named by the port in the
/// machine's temporary folder, where another user could make the name
/// first, and could connect. Each server has its own, since one folder
/// has one server (`dte/database_lock.zig`); a killed server leaves it,
/// and the next start on the folder takes its place.
pub const sidecar_socket_name = database_name ++ ".sock";

/// The most bytes of a Unix socket's path: the kernel's address holds
/// 108, the last a zero (`sockaddr_un`, unix(7)).
pub const socket_path_max = 107;

comptime {
    const address_path_size = @typeInfo(std.meta.FieldType(std.posix.sockaddr.un, .path)).array.len;
    assert(socket_path_max == address_path_size - 1);
}

/// The longest name of a folder whose socket has a path: a start refuses
/// a longer one (`main.zig`, `validate_config_opts`), since the socket
/// can be nowhere else. What an excess gets: that refusal, before
/// anything is made. A path counted from where the server is started is
/// as good as a whole one, and shorter; the name goes when the processes
/// are handed the socket itself (`docs/plans/sidecar-core.md`, step 8).
pub const socket_folder_max = socket_path_max - "/".len - sidecar_socket_name.len;

pub const SocketPathBuffer = [socket_path_max]u8;

/// The socket of the folder `data`, as short as the folder was given.
/// Null: the folder's name is too long for a socket to be in it.
pub fn sidecar_socket_path(buffer: *SocketPathBuffer, data: []const u8) ?[]const u8 {
    assert(data.len > 0);
    const folder = folder_name(data);
    if (std.mem.eql(u8, folder, ".")) return sidecar_socket_name;
    if (folder.len > socket_folder_max) return null;
    const slash = if (folder[folder.len - 1] == '/') "" else "/";
    const path = std.fmt.bufPrint(buffer, "{s}{s}" ++ sidecar_socket_name, .{ folder, slash }) catch
        unreachable;
    assert(path.len <= socket_path_max);
    assert(std.mem.endsWith(u8, path, sidecar_socket_name));
    return path;
}

/// What a server and SQLite keep beside the database.
const suffixes = [_][]const u8{ "-wal", "-shm", log_suffix, failures_suffix };

/// The database of the folder `data`: a path as short as the one given,
/// since every message names it.
pub fn database_path(arena: std.mem.Allocator, data: []const u8) ![:0]const u8 {
    assert(data.len > 0);
    const folder = folder_name(data);
    if (std.mem.eql(u8, folder, ".")) return arena.dupeZ(u8, database_name);
    return std.fs.path.joinZ(arena, &.{ folder, database_name });
}

/// `data` without a slash at its end.
pub fn folder_name(data: []const u8) []const u8 {
    assert(data.len > 0);
    const trimmed = std.mem.trimRight(u8, data, "/");
    return if (trimmed.len == 0) "/" else trimmed;
}

/// Why `start` does not open the database of `data`, said on `w`. False:
/// it is there, and may be opened.
pub fn start_refused(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
    const folder = folder_name(data);
    if (try folder_refused(w, folder)) return true;
    if (try place_refused(arena, w, folder, .kept)) return true;
    if (try unsettled_refused(arena, w, data)) return true;
    const db = try database_path(arena, data);
    if (try database_missing(arena, w, folder, db)) return true;
    return start_refused_development(arena, w, data);
}

/// The same for `dev`, in any place.
pub fn start_refused_development(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
    const folder = folder_name(data);
    const db = try database_path(arena, data);
    if (try unsettled_refused(arena, w, data)) return true;
    if (try files_refused(arena, w, db)) return true;
    if (try unwritable_refused(w, folder, db)) return true;
    return room_refused(w, db, disk.free_bytes_at(folder));
}

/// Why `create` makes no database in `data`. False: it may, in a folder
/// that is there, or that `create` makes in one that is.
pub fn create_refused(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
    const place: Place = if (thrown_away()) .thrown_away else .kept;
    if (try folder_new_refused(arena, w, data, "create", place)) return true;
    const folder = folder_name(data);
    if (try unsettled_refused(arena, w, data)) return true;
    const db = try database_path(arena, data);
    if (kind_of(db)) |_| {
        try database_there_write(w, folder);
        return true;
    } else |_| {}
    if (try leftover_find(arena, db)) |left| {
        try leftover_write(w, folder, left);
        return true;
    }
    const there = folder_there(folder);
    if (try unwritable_refused(w, there, db)) return true;
    return room_refused(w, db, disk.free_bytes_at(there));
}

/// Why nothing is put back in `data`: false when a restore may move what is
/// there aside, whatever it is, and make the folder when it is not there.
/// The room is the restore's own question: it knows the file's size.
pub fn restore_refused(
    arena: std.mem.Allocator,
    w: anytype,
    data: []const u8,
    as: RestoredAs,
) !bool {
    // The site's own data is kept, whoever asks.
    const place: Place = if (as == .trial and thrown_away()) .thrown_away else .kept;
    if (try folder_new_refused(arena, w, data, "restore", place)) return true;
    const db = try database_path(arena, data);
    if (try files_foreign_refused(arena, w, db)) return true;
    return unwritable_refused(w, folder_there(folder_name(data)), db);
}

/// Why no backup is made of the database of `data`.
pub fn backup_refused(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
    const folder = folder_name(data);
    if (try folder_refused(w, folder)) return true;
    if (try unsettled_refused(arena, w, data)) return true;
    const db = try database_path(arena, data);
    // As another user, SQLite would make files beside it that are not the
    // server's to write.
    if (kind_of(db)) |_| return files_refused(arena, w, db) else |err| switch (err) {
        error.FileNotFound => {},
        else => return false,
    }
    if (try leftover_find(arena, db)) |left| {
        try leftover_write(w, folder, left);
        return true;
    }
    try start_error.write(w, .database_missing, "there is no database in {s}\n" ++
        "  = saved: nothing was made\n" ++
        "  = help: correct --data: the folder the server was started on\n", .{
        folder,
    });
    return true;
}

/// A reset of the development data was stopped (`reset_command.zig`): files
/// beside the database may be gone.
pub fn resetting_write(w: anytype, db: []const u8) !void {
    try start_error.write(w, .reset_stopped, "a reset of {s} was stopped before it was " ++
        "done\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: files that belong to the database may be deleted already\n" ++
        "  = help: `kissly reset`, in the project, ends it\n", .{db});
}

/// The folder itself, or the one it will be made in.
fn folder_there(folder: []const u8) []const u8 {
    if (kind_of(folder)) |_| return folder else |_| {}
    return std.fs.path.dirname(folder) orelse ".";
}

/// Why `command` puts no database in the folder `data`, for the folder's
/// own sake. False: it is there, or its parent is, and the place is good.
fn folder_new_refused(
    arena: std.mem.Allocator,
    w: anytype,
    data: []const u8,
    comptime command: []const u8,
    place: Place,
) !bool {
    const folder = folder_name(data);
    const parent = std.fs.path.dirname(folder) orelse ".";
    const made = if (kind_of(folder)) |_| true else |err| switch (err) {
        error.FileNotFound => false,
        else => true,
    };
    if (made) {
        if (try folder_refused(w, folder)) return true;
    } else if (kind_of(parent)) |_| {} else |_| {
        try start_error.write(w, .folder_missing, "the folder {s} is not there\n" ++
            "  = saved: nothing was made\n" ++
            "  = why: " ++ command ++ " makes one folder, the last of the path: a disk that " ++
            "is not mounted, or a name typed wrong, would be a new place that nobody looks " ++
            "in\n" ++
            "  = help: mount the disk, or correct the path. If it is right, `mkdir -p {s}` " ++
            "makes what leads to it\n", .{ parent, parent });
        return true;
    }
    // What the folder will be on is what its parent is on.
    return place_refused(arena, w, folder, place);
}

/// `create` was given a folder that has a database, or that another
/// `create` made one in meanwhile.
pub fn database_there_write(w: anytype, folder: []const u8) !void {
    try start_error.write(w, .database_exists, "{s} holds a database already\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: create makes a new one, once, and never in the place of another\n" ++
        "  = help: to run the site on it, give `start` this folder, with --data={s}. For " ++
        "another site, take another folder\n", .{ folder, folder });
}

fn kind_of(path: []const u8) !std.fs.File.Kind {
    return (try std.fs.cwd().statFile(path)).kind;
}

fn folder_refused(w: anytype, folder: []const u8) !bool {
    const kind = kind_of(folder) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => {
            try start_error.write(w, .folder_missing, "the folder {s} is not there\n" ++
                "  = saved: nothing was changed\n" ++
                missing_why ++ "  = help: mount the disk, or correct --data. For a new " ++
                "site, once: `kissly create --data={s}`\n", .{ folder, folder });
            return true;
        },
        else => {
            try start_error.write(w, .folder_closed, "the folder {s} cannot be looked into by " ++
                "this user: {s}\n" ++
                "  = saved: nothing was changed\n" ++
                "  = help: `ls -ld {s}` says whose it is: run the server as that user\n", .{
                folder, @errorName(err), folder,
            });
            return true;
        },
    };
    if (kind == .directory) return false;
    try start_error.write(w, .data_is_file, "{s} is a file, and --data names a folder\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a site's data is more than one file, and the server names them\n" ++
        "  = help: --data={s}, when its database is there as " ++ database_name ++
        "\n", .{ folder, std.fs.path.dirname(folder) orelse "." });
    return true;
}

const missing_why = "  = why: a start never makes a database: a disk that is not mounted, or a " ++
    "name typed wrong, would be a new, empty site\n";

fn database_missing(
    arena: std.mem.Allocator,
    w: anytype,
    folder: []const u8,
    db: []const u8,
) !bool {
    if (kind_of(db)) |_| return false else |err| switch (err) {
        error.FileNotFound => {},
        // Of a file that is there, `files_refused` says it.
        else => return false,
    }
    if (try leftover_find(arena, db)) |left| {
        try leftover_write(w, folder, left);
        return true;
    }
    try start_error.write(w, .database_missing, "there is no database in {s}\n" ++
        "  = saved: nothing was changed\n" ++
        missing_why ++ "  = help: if the site ran before, its database is in another place: " ++
        "mount its disk, or correct --data. For a new site, once: `kissly create " ++
        "--data={s}`\n", .{ folder, folder });
    return true;
}

/// A file of a database that is not there itself: it was deleted, or
/// moved. SQLite's -wal and the server's log may hold rows, and a new
/// database beside them would lose both.
fn leftover_find(arena: std.mem.Allocator, db: []const u8) !?[]const u8 {
    for ([_][]const u8{ "-wal", log_suffix }) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        const stat = std.fs.cwd().statFile(path) catch continue;
        if (stat.size > 0) return path;
    }
    return null;
}

fn leftover_write(w: anytype, folder: []const u8, left: []const u8) !void {
    try start_error.write(w, .database_gone, "the database of {s} is gone, and files of it are " ++
        "still there\n" ++
        "  --> {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: something deleted or moved " ++ database_name ++ " alone. Saved rows may be " ++
        "in what is left\n" ++
        "  = help: {}. For a new site, take another folder\n", .{
        folder, left, migrations.Restore{ .folder = folder },
    });
}

// ---------------------------------------------------------------------
// What a trouble left
// ---------------------------------------------------------------------

/// What is not settled in a folder: a start on it would leave saves out
/// that a person was told are saved, or run on a file nobody knows.
pub const Unsettled = union(enum) {
    /// A restore is at work now.
    restore_running,
    /// One was stopped: the file to give it again, and as what; null when
    /// it was stopped before it had written which.
    restore_stopped: struct { file: ?[]const u8, as: ?RestoredAs },
    /// What servers that lost their files wrote out, the newest last.
    rescued: []const []const u8,
    /// A server is writing out what was saved.
    rescue_running,
    /// It was stopped before the copy was whole.
    rescue_stopped,
    overwritten,
};

pub fn unsettled_find(arena: std.mem.Allocator, data: []const u8) !?Unsettled {
    const folder = folder_name(data);
    const restore_from = try file_path(arena, folder, restore_from_name);
    const restored = try file_path(arena, folder, restored_name);
    if (locked(restore_from)) return .restore_running;
    const note: ?RestoreNote, const note_there =
        if (std.fs.cwd().readFileAlloc(arena, restore_from, 2 * std.fs.max_path_bytes)) |text|
            .{ RestoreNote.read(text), true }
        else |err| switch (err) {
            error.FileNotFound => .{ null, false },
            else => .{ null, true },
        };
    if (kind_of(restored)) |_| {
        // What a copy that waits is, it says itself: the note may be of a
        // restore that was begun after it and stopped before its own copy
        // was there.
        const as = try database_copy.put_back_as_read(arena, restored);
        return .{ .restore_stopped = .{ .file = restored, .as = as } };
    } else |_| {}
    if (note_there) {
        const source = if (note) |found| found.source else null;
        const as: ?RestoredAs = if (note) |found| found.as else null;
        return .{ .restore_stopped = .{ .file = source, .as = as } };
    }
    const rescued = try rescued_find(arena, folder);
    if (rescued.len > 0) return .{ .rescued = rescued };
    if (try rescue_running(arena, folder)) return .rescue_running;
    const rescuing = try file_path(arena, folder, rescuing_name);
    if (kind_of(rescuing)) |_| return .rescue_stopped else |_| {}
    if (kind_of(try file_path(arena, folder, overwritten_name))) |_| return .overwritten else |_| {}
    return null;
}

/// A path as short as the folder was given.
pub fn file_path(arena: std.mem.Allocator, folder: []const u8, name: []const u8) ![:0]const u8 {
    assert(std.mem.startsWith(u8, name, database_name));
    if (std.mem.eql(u8, folder, ".")) return arena.dupeZ(u8, name);
    return std.fs.path.joinZ(arena, &.{ folder, name });
}

/// Another program has the lock on a file that it is making
/// (`dte/database_lock.zig`). Never asked of the database's file:
/// the close here would drop SQLite's locks in a server.
fn locked(path: []const u8) bool {
    assert(!std.mem.endsWith(u8, path, database_name));
    const fd = std.posix.open(path, .{ .CLOEXEC = true }, 0) catch return false;
    defer std.posix.close(fd);

    std.posix.flock(fd, std.posix.LOCK.SH | std.posix.LOCK.NB) catch |err| {
        return switch (err) {
            error.WouldBlock => true,
            else => false,
        };
    };
    return false;
}

/// A server is writing out what was saved in `folder`, now.
pub fn rescue_running(arena: std.mem.Allocator, folder: []const u8) !bool {
    return locked(try file_path(arena, folder, rescuing_name));
}

fn rescued_find(arena: std.mem.Allocator, folder: []const u8) ![]const []const u8 {
    var dir = std.fs.cwd().openDir(folder, .{ .iterate = true }) catch return &.{};
    defer dir.close();

    var names = std.ArrayListUnmanaged([]const u8).empty;
    var iterator = dir.iterate();
    while (iterator.next() catch null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, rescued_prefix)) continue;
        try names.append(arena, try file_path(arena, folder, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less_than(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less_than);
    return names.items;
}

/// What a restore says of itself while it is at work, a line each: the
/// folder it moves the files that were there into, and the file it was
/// given, by its whole path.
pub const RestoreNote = struct {
    replaced: []const u8,
    source: []const u8,
    /// What the command said the database is (`restore --as=`), so that
    /// the command that ends it can be said whole. Null in the note of a
    /// build that did not ask.
    as: ?RestoredAs,

    /// Null when it is not whole: read from a disk. The word is the first
    /// line, so that no beginning of a note is the whole note of a build
    /// that did not ask, which has the two other lines alone.
    pub fn read(text: []const u8) ?RestoreNote {
        var lines = std.mem.splitScalar(u8, text, '\n');
        const first = lines.next() orelse return null;
        const as = std.meta.stringToEnum(RestoredAs, first);
        const replaced = if (as == null) first else lines.next() orelse return null;
        const source = lines.next() orelse return null;
        // A text cut short has no end of its last line.
        if (lines.next() == null) return null;
        if (!std.mem.startsWith(u8, replaced, replaced_prefix)) return null;
        if (std.mem.indexOfScalar(u8, replaced, '/') != null) return null;
        if (!std.fs.path.isAbsolute(source)) return null;
        return .{ .replaced = replaced, .source = source, .as = as };
    }

    pub fn write(note: *const RestoreNote, w: anytype) !void {
        // Written by a restore, which was told.
        try w.print("{s}\n{s}\n{s}\n", .{ @tagName(note.as.?), note.replaced, note.source });
    }
};

/// Beside a command that puts a database back, where nothing says what
/// the database is. The command is written with `--as=<site|trial>`, which
/// a shell refuses when it is pasted as it is: a text that named one of
/// the two would choose for the operator, and only the operator knows.
pub const restore_as_or = " (`site` when this database is the site from now on, `trial` for a " ++
    "copy to look at)";

fn unsettled_refused(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
    const folder = folder_name(data);
    const unsettled = try unsettled_find(arena, data) orelse return false;
    try unsettled_write(w, folder, &unsettled);
    return true;
}

pub fn unsettled_write(w: anytype, folder: []const u8, unsettled: *const Unsettled) !void {
    switch (unsettled.*) {
        .restore_running => try start_error.write(w, .restore_running, "a restore is " ++
            "putting a backup into {s} now\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: wait for it to end\n", .{folder}),
        .restore_stopped => |stopped| {
            try start_error.write(w, .restore_stopped, "a restore into {s} was stopped " ++
                "before it was done\n" ++
                "  = saved: nothing is lost: what was there is kept\n" ++
                "  = why: a start now would run on files that are partly the old ones\n" ++
                "  = help: give it again, and it ends what it began: `kissly restore " ++
                "--as={s} --data={s} {s}`{s}\n", .{
                folder,
                if (stopped.as) |as| @tagName(as) else "<site|trial>",
                folder,
                stopped.file orelse "<your backup>",
                if (stopped.as == null) restore_as_or else "",
            });
        },
        .rescued => |files| {
            try start_error.write(w, .saves_elsewhere, "what was saved in {s} is in another " ++
                "file\n" ++
                "  --> {}\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: the database was deleted, moved or replaced while a server ran on " ++
                "it, and before it stopped the server wrote every save it had answered to that " ++
                "file\n" ++
                "  = help: put it in its place, then start again: `kissly restore " ++
                "--as=<site|trial> --data={s} {s}` (`site` when this database is the site from " ++
                "now on, `trial` for a copy to look at)\n", .{
                folder, Files{ .paths = files }, folder, files[files.len - 1],
            });
        },
        .rescue_running => try start_error.write(w, .rescue_running, "a server is still " ++
            "writing what was saved in {s} to another file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the database was deleted, moved or replaced while it ran\n" ++
            "  = help: wait for it to end, and do not kill it: it has the only copy. What " ++
            "it says then names the file\n", .{folder}),
        .rescue_stopped => {
            try start_error.write(w, .rescue_stopped, "a server lost the database of {s}, and " ++
                "was killed while it wrote what was saved to another file\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: the database was deleted, moved or replaced under it. The copy is not " ++
                "whole, so saves of the time since your last backup may be lost\n" ++
                "  = help: {}. If the database was only moved, that file, given to the same " ++
                "command, has the saves\n", .{ folder, migrations.Restore{ .folder = folder } });
        },
        .overwritten => {
            try start_error.write(w, .database_overwritten, "the database of {s} was written " ++
                "over while a server ran on it\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: another program put its bytes into " ++ database_name ++ ", or cut it " ++
                "or its -wal. What it holds now is not what was saved, and nobody has the rest\n" ++
                "  = help: {}\n", .{ folder, migrations.Restore{ .folder = folder } });
        },
    }
}

/// Files, a place each.
const Files = struct {
    paths: []const []const u8,

    pub fn format(files: Files, comptime _: []const u8, _: anytype, w: anytype) !void {
        for (files.paths, 0..) |path, index| {
            if (index > 0) try w.writeAll("\n  --> ");
            try w.writeAll(path);
        }
    }
};

// ---------------------------------------------------------------------
// The place
// ---------------------------------------------------------------------

/// Whether the data is a site's, or is deleted by the command that has it
/// made: then it may be where a stop of the machine or of the container
/// takes it, in memory or in the container's own files.
const Place = enum { kept, thrown_away };

/// `kissly benchmark` sets it for the `create` and the `restore
/// --as=trial` it runs (`server_command`, `benchmark_round.zig`): many
/// machines have their temporary folder in memory. Not a flag: a person
/// has no use for it, as `start` refuses the place all the same.
const thrown_away_variable = "FRAMEWORK_DATA_THROWN_AWAY";

fn thrown_away() bool {
    const value = std.posix.getenv(thrown_away_variable) orelse return false;
    return std.mem.eql(u8, value, "1");
}

fn place_refused(
    arena: std.mem.Allocator,
    w: anytype,
    folder: []const u8,
    place: Place,
) !bool {
    // The folder, or the one it will be made in.
    const there = if (kind_of(folder)) |_| folder else |_| std.fs.path.dirname(folder) orelse ".";
    const real = std.fs.cwd().realpathAlloc(arena, there) catch there;
    if (try project_find(arena, real)) |project| {
        try start_error.write(w, .data_in_project, "{s} is inside the project, {s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a deployment puts a new project in the place of the old one, and the " ++
            "data would go with it\n" ++
            "  = help: take a folder of its own, as /var/lib/shop{}\n", .{
            folder, project, Elsewhere{ .folder = folder },
        });
        return true;
    }
    if (file_system_of(there)) |system| {
        // A network's: SQLite's locks do not hold there for anybody.
        if (place == .kept or system.kind == .network) {
            try file_system_write(w, folder, system);
            return true;
        }
    }
    return folder_owner_refused(w, folder);
}

fn file_system_write(w: anytype, folder: []const u8, system: FileSystem) !void {
    const elsewhere: Elsewhere = .{ .folder = folder };
    switch (system.kind) {
        .memory => try start_error.write(w, .data_in_memory, "{s} is in memory ({s}), not on a " ++
            "disk\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: everything in it is gone when the machine or the container stops\n" ++
            "  = help: take a folder on a disk{}\n", .{ folder, system.name, elsewhere }),
        .network => try start_error.write(w, .data_on_network, "{s} is on a network or shared " ++
            "file system ({s})\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: SQLite's locks and shared memory do not hold there: a second server, " ++
            "or a break in the network, can damage the database\n" ++
            "  = help: take a folder on a disk of this machine{}\n", .{
            folder, system.name, elsewhere,
        }),
        .container => try start_error.write(w, .data_in_container, "{s} is in the container's " ++
            "own files ({s}), not on a volume\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: they are deleted with the container, and the next one starts without " ++
            "them\n" ++
            "  = help: mount a volume, and name it with --data: " ++
            "`docker run -v shop-data:/data`, then --data=/data{}\n", .{
            folder, system.name, elsewhere,
        }),
    }
}

/// The end of a place refused. With a database in it, whoever reads it
/// would move the files, and leave one of them: a backup is whole.
const Elsewhere = struct {
    folder: []const u8,

    pub fn format(elsewhere: Elsewhere, comptime _: []const u8, _: anytype, w: anytype) !void {
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const db = std.fmt.bufPrint(&path_buf, "{s}/" ++ database_name, .{
            elsewhere.folder,
        }) catch "";
        if (kind_of(db)) |_| {} else |_| return;
        try w.print(". The database that is here gets there in two steps: `kissly backup " ++
            "--data={s} shop.db`, then `kissly restore --as=<site|trial> --data=<new folder> " ++
            "shop.db`", .{
            elsewhere.folder,
        });
    }
};

/// A folder of another user that this one may not write in. One it may is
/// taken: a container platform gives a volume so, shared by its group.
/// The files in it have to be this user's (`owner_refused`).
fn folder_owner_refused(w: anytype, folder: []const u8) !bool {
    if (builtin.os.tag != .linux) return false;
    const stat = std.posix.fstatat(std.posix.AT.FDCWD, folder, 0) catch return false;
    const user = std.os.linux.geteuid();
    if (stat.uid == user) return false;
    std.fs.cwd().access(folder, .{ .mode = .read_write }) catch |err| switch (err) {
        error.PermissionDenied => {
            try start_error.write(w, .folder_other_user, "the folder {s} belongs to user " ++
                "{d}, and this one, {d}, may not write in it\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: the server makes files beside the database\n" ++
                "  = help: run the command as user {d}, or let this one write in the " ++
                "folder, by its group or as its owner: `chown {d} {s}`\n", .{
                folder, stat.uid, user, stat.uid, user, folder,
            });
            return true;
        },
        // Read-only, or not to be reached: the check of the files says it.
        else => return false,
    };
    return false;
}

/// The project a folder is inside of: the one this server was built in,
/// which it runs from, or the one the command was given in.
fn project_find(arena: std.mem.Allocator, folder: []const u8) !?[]const u8 {
    const built = "/framework/bin/server";
    if (std.fs.selfExePathAlloc(arena)) |program_path| {
        // A program whose file was replaced since it started, as a build or a deployment does,
        // is named "/path/to/server (deleted)" by Linux. The path before it is still the one.
        // As TigerBeetle's `self_exe_path` (`dte/multiversion.zig`) has it.
        const program = stdx.cut_suffix(program_path, " (deleted)") orelse program_path;
        if (std.mem.endsWith(u8, program, built)) {
            const project = program[0 .. program.len - built.len];
            if (path_inside(folder, project)) return project;
        }
    } else |_| {}
    if (kind_of("framework")) |kind| {
        if (kind != .directory) return null;
        const project = try std.fs.cwd().realpathAlloc(arena, ".");
        if (path_inside(folder, project)) return project;
    } else |_| {}
    return null;
}

fn path_inside(path: []const u8, folder: []const u8) bool {
    if (!std.mem.startsWith(u8, path, folder)) return false;
    return path.len == folder.len or path[folder.len] == '/';
}

const FileSystem = struct {
    magic: u32,
    name: []const u8,
    kind: enum { memory, network, container } = .network,
};

/// The file systems that are refused, by the number statfs(2) gives
/// (linux/magic.h, and each module's own). A list of what is known not to
/// hold a database, and not of what is: a disk's file system that is not
/// known here is taken.
const file_systems_refused = [_]FileSystem{
    .{ .magic = 0x01021994, .name = "tmpfs", .kind = .memory },
    .{ .magic = 0x858458f6, .name = "ramfs", .kind = .memory },
    // What a container writes and is on no volume of it. The root of a
    // system started from a stick is one too, and as short-lived.
    .{ .magic = 0x794c7630, .name = "overlayfs", .kind = .container },
    .{ .magic = 0x6969, .name = "NFS" },
    .{ .magic = 0x517b, .name = "SMB" },
    .{ .magic = 0xff534d42, .name = "SMB" },
    .{ .magic = 0xfe534d42, .name = "SMB" },
    // A folder of the machine a virtual machine runs on, as well.
    .{ .magic = 0x01021997, .name = "9p" },
    .{ .magic = 0x65735546, .name = "FUSE" },
    .{ .magic = 0x786f4256, .name = "a VirtualBox shared folder" },
    .{ .magic = 0x00c36400, .name = "Ceph" },
    .{ .magic = 0x5346414f, .name = "AFS" },
    .{ .magic = 0x6b414653, .name = "AFS" },
    .{ .magic = 0x73757245, .name = "Coda" },
    .{ .magic = 0x0bd00bd0, .name = "Lustre" },
    .{ .magic = 0x47504653, .name = "GPFS" },
    .{ .magic = 0x19830326, .name = "BeeGFS" },
    .{ .magic = 0x01161970, .name = "GFS2" },
    .{ .magic = 0x7461636f, .name = "OCFS2" },
};

/// The refused file system a folder is on, or null.
fn file_system_of(folder: []const u8) ?FileSystem {
    return file_system_refused(disk.file_system_at(folder) orelse return null);
}

fn file_system_refused(magic: u32) ?FileSystem {
    for (file_systems_refused) |system| {
        if (system.magic == magic) return system;
    }
    return null;
}

/// `path`, a file of the database in `folder`, is another user's.
fn owner_refused(w: anytype, path: []const u8, folder: []const u8) !bool {
    if (builtin.os.tag != .linux) return false;
    const stat = std.posix.fstatat(std.posix.AT.FDCWD, path, 0) catch return false;
    const user = std.os.linux.geteuid();
    if (stat.uid == user) return false;
    try start_error.write(w, .file_other_user, "{s} belongs to another user: {d}, and this " ++
        "one is {d}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: that user can change or take away what the server saves, and files this " ++
        "one makes there are not that user's to read\n" ++
        "  = help: run the command as user {d}, or give this one the database's files: " ++
        "`chown {d} {s}/" ++ database_name ++ "*`\n", .{
        path, stat.uid, user, stat.uid, user, folder,
    });
    return true;
}

// ---------------------------------------------------------------------
// The files
// ---------------------------------------------------------------------

fn files_refused(arena: std.mem.Allocator, w: anytype, db: []const u8) !bool {
    if (try files_foreign_refused(arena, w, db)) return true;
    const stat = std.posix.fstatat(std.posix.AT.FDCWD, db, 0) catch return false;
    // SQLite takes an empty file for a new database, and deletes the -wal
    // beside it, with the rows that are in it.
    if (stat.size == 0) {
        try start_error.write(w, .database_empty, "{s} is empty\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a database never is: something cut the file\n" ++
            "  = help: {}\n", .{
            db, migrations.Restore{ .folder = std.fs.path.dirname(db) orelse "." },
        });
        return true;
    }
    return false;
}

/// The database's name is a link's or a folder's, or a file of it is
/// another user's.
fn files_foreign_refused(arena: std.mem.Allocator, w: anytype, db: []const u8) !bool {
    const folder = std.fs.path.dirname(db) orelse ".";
    // Not there: `database_missing` said it, or `dev` makes it.
    const stat = std.posix.fstatat(
        std.posix.AT.FDCWD,
        db,
        std.posix.AT.SYMLINK_NOFOLLOW,
    ) catch return false;
    if (std.posix.S.ISLNK(stat.mode)) {
        try start_error.write(w, .database_link, "{s} is a link to another file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: SQLite keeps rows beside the file it leads to, and the server keeps " ++
            "its own beside the link: whoever moves one of them loses rows\n" ++
            "  = help: name the folder the database is in: --data=<folder>. A link to that " ++
            "folder is taken\n", .{db});
        return true;
    }
    if (!std.posix.S.ISREG(stat.mode)) {
        try start_error.write(w, .database_not_file, "{s} is not a file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: correct --data\n", .{db});
        return true;
    }
    if (try owner_refused(w, db, folder)) return true;
    for (suffixes) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        if (try owner_refused(w, path, folder)) return true;
    }
    return false;
}

fn unwritable_refused(w: anytype, folder: []const u8, db: []const u8) !bool {
    for ([_][]const u8{ db, folder }) |path| {
        std.fs.cwd().access(path, .{ .mode = .read_write }) catch |err| switch (err) {
            error.PermissionDenied, error.ReadOnlyFileSystem => {
                try start_error.write(w, .database_not_writable, "this user may not write {s}\n" ++
                    "  = saved: nothing was changed\n" ++
                    "  = why: the server saves to the database, and to files it makes beside " ++
                    "it\n" ++
                    "  = help: `ls -la {s}` says whose they are, and what may be done with " ++
                    "them. If the disk is read-only, `findmnt -T {s}` says so\n", .{
                    path, folder, folder,
                });
                return true;
            },
            else => {},
        };
    }
    return false;
}

/// Under `disk.free_min` a start is refused before SQLite is opened: it
/// would fail on the full disk in the middle of its work, and says of a
/// file it cannot make that the database cannot be read. Doing what that
/// text said lost saves. `free` is null when the system does not say.
fn room_refused(w: anytype, db: []const u8, free: ?u64) !bool {
    if ((free orelse return false) >= disk.free_min) return false;
    try start_error.write(w, .disk_full, "the disk of {s} is almost full: {d} MB are free\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a server starts with {d} MB free or more, so that it does not fail in the " ++
        "middle of a save. Nothing is wrong with the database\n" ++
        "  = help: " ++ migrations.room_help ++ "\n", .{
        db, free.? / disk.mb, disk.free_min / disk.mb,
    });
    return true;
}

/// Make each file of the database its owner's alone: one put there by a
/// tool has the mode the tool gave it. Asked of the path, with no
/// descriptor: closing one would drop SQLite's locks.
pub fn files_private(arena: std.mem.Allocator, db: []const u8) !void {
    for ([_][]const u8{""} ++ suffixes) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        const stat = std.posix.fstatat(std.posix.AT.FDCWD, path, 0) catch continue;
        if (stat.mode & 0o077 == 0) continue;
        std.posix.fchmodat(std.posix.AT.FDCWD, path, stat.mode & 0o700, 0) catch |err| {
            std.log.warn("{s}: other users may read it, and that could not be changed: {}", .{
                path, err,
            });
        };
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "sidecar_socket_path: in the folder, as short as it was given, or none" {
    var buffer: SocketPathBuffer = undefined;
    try testing.expectEqualStrings("site.db.sock", sidecar_socket_path(&buffer, ".").?);
    try testing.expectEqualStrings("site.db.sock", sidecar_socket_path(&buffer, "./").?);
    try testing.expectEqualStrings("data/site.db.sock", sidecar_socket_path(&buffer, "data").?);
    try testing.expectEqualStrings("data/site.db.sock", sidecar_socket_path(&buffer, "data//").?);
    try testing.expectEqualStrings("/site.db.sock", sidecar_socket_path(&buffer, "/").?);
    try testing.expectEqualStrings(
        "/var/lib/shop/site.db.sock",
        sidecar_socket_path(&buffer, "/var/lib/shop").?,
    );
    // The longest folder: its socket's path is the kernel's longest.
    const longest = "/" ++ "a" ** (socket_folder_max - 1);
    try testing.expectEqual(socket_path_max, sidecar_socket_path(&buffer, longest).?.len);
    try testing.expectEqual(null, sidecar_socket_path(&buffer, longest ++ "a"));
    // A slash at its end is not counted.
    try testing.expectEqual(socket_path_max, sidecar_socket_path(&buffer, longest ++ "/").?.len);
}

const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    root: []const u8 = "",
    said: std.ArrayListUnmanaged(u8) = .empty,

    fn init(env: *Env) !void {
        env.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
        };
        env.root = try env.tmp.dir.realpathAlloc(env.arena(), ".");
    }

    fn deinit(env: *Env) void {
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn arena(env: *Env) std.mem.Allocator {
        return env.arena_state.allocator();
    }

    fn path(env: *Env, name: []const u8) ![]const u8 {
        return std.fs.path.join(env.arena(), &.{ env.root, name });
    }

    /// `$` in `words` is the folder of the test.
    fn refuses(env: *Env, comptime asked: anytype, name: []const u8, words: []const u8) !void {
        env.said = .empty;
        const refused = try asked(env.arena(), env.said.writer(env.arena()), try env.path(name));
        const expected = try std.mem.replaceOwned(u8, env.arena(), words, "$", env.root);
        try testing.expectEqualStrings(expected, env.said.items);
        try testing.expect(refused);
    }

    fn accepts(env: *Env, comptime asked: anytype, name: []const u8) !void {
        env.said = .empty;
        const refused = try asked(env.arena(), env.said.writer(env.arena()), try env.path(name));
        try testing.expectEqualStrings("", env.said.items);
        try testing.expect(!refused);
    }
};

const never_words = "  = saved: nothing was changed\n" ++
    "  = why: a start never makes a database: a disk that is not mounted, or a " ++
    "name typed wrong, would be a new, empty site\n";

test "data folder: a start on what is not there names it, and how a new site is made" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.refuses(start_refused, "none/", "error[folder_missing]: the folder $/none is not " ++
        "there\n" ++ never_words ++ "  = help: mount the disk, or correct --data. For a new " ++
        "site, once: `kissly create --data=$/none`\n");
    try env.tmp.dir.makeDir("shop");
    try env.refuses(start_refused, "shop", "error[database_missing]: there is no database in " ++
        "$/shop\n" ++ never_words ++ "  = help: if the site ran before, its database is in " ++
        "another place: mount its disk, or correct --data. For a new site, once: `kissly " ++
        "create --data=$/shop`\n");
    try env.tmp.dir.writeFile(.{ .sub_path = "shop/app.db", .data = "x" });
    try env.refuses(start_refused, "shop/app.db", "error[data_is_file]: $/shop/app.db is a " ++
        "file, and --data names a folder\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a site's data is more than one file, and the server names them\n" ++
        "  = help: --data=$/shop, when its database is there as site.db\n");
}

test "data folder: files of a database that is gone are no place for a new one" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.tmp.dir.makeDir("shop");
    const left = [_][]const u8{ "-wal", ".wal" };
    inline for (left) |suffix| {
        // Empty is no loss.
        try env.tmp.dir.writeFile(.{ .sub_path = "shop/site.db" ++ suffix, .data = "" });
        try env.accepts(create_refused, "shop");
        try env.tmp.dir.writeFile(.{ .sub_path = "shop/site.db" ++ suffix, .data = "row" });
        const words = "error[database_gone]: the database of $/shop is gone, and files of it " ++
            "are still there\n" ++
            "  --> $/shop/site.db" ++ suffix ++ "\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: something deleted or moved site.db alone. Saved rows may be in what " ++
            "is left\n" ++
            "  = help: put your last backup in its place: `kissly restore --as=<site|trial> " ++
            "--data=$/shop " ++
            "<your backup>` (`site` when this database is the site from now on, `trial` for a " ++
            "copy to look at). It keeps what is there now, in a folder " ++
            "beside it. For a new site, " ++
            "take another folder\n";
        try env.refuses(start_refused, "shop", words);
        try env.refuses(create_refused, "shop", words);
        try env.tmp.dir.deleteFile("shop/site.db" ++ suffix);
    }
}

test "data folder: an empty database, a link to one, and one that may not be written" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.tmp.dir.makeDir("shop");
    try env.tmp.dir.writeFile(.{ .sub_path = "shop/site.db", .data = "" });
    try env.refuses(start_refused, "shop", "error[database_empty]: $/shop/site.db is " ++
        "empty\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a database never is: something cut the file\n" ++
        "  = help: put your last backup in its place: `kissly restore --as=<site|trial> " ++
        "--data=$/shop " ++
        "<your " ++
        "backup>` (`site` when this database is the site from now on, `trial` for a copy to " ++
        "look at). It keeps what is there now, in a folder beside it\n");

    try env.tmp.dir.writeFile(.{ .sub_path = "shop/site.db", .data = "pages" });
    try env.accepts(start_refused, "shop");
    // A link to the folder is the folder.
    try env.tmp.dir.symLink("shop", "current", .{ .is_directory = true });
    try env.accepts(start_refused, "current/");

    try env.tmp.dir.makeDir("linked");
    try env.tmp.dir.symLink("../shop/site.db", "linked/site.db", .{});
    try env.refuses(start_refused, "linked", "error[database_link]: $/linked/site.db is a " ++
        "link to another file\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: SQLite keeps rows beside the file it leads to, and the server keeps its own " ++
        "beside the link: whoever moves one of them loses rows\n" ++
        "  = help: name the folder the database is in: --data=<folder>. A link to that folder " ++
        "is taken\n");

    // Root writes whatever the mode says.
    if (std.os.linux.geteuid() == 0) return;
    try std.posix.fchmodat(env.tmp.dir.fd, "shop/site.db", 0o400, 0);
    try env.refuses(start_refused, "shop", "error[database_not_writable]: this user may not " ++
        "write $/shop/site.db\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the server saves to the database, and to files it makes beside it\n" ++
        "  = help: `ls -la $/shop` says whose they are, and what may be done with them. If the " ++
        "disk is read-only, `findmnt -T $/shop` says so\n");
}

test "data folder: create makes the last folder of a path, and never a second database" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.accepts(create_refused, "shop");
    try env.refuses(create_refused, "none/shop", "error[folder_missing]: the folder $/none is " ++
        "not there\n" ++
        "  = saved: nothing was made\n" ++
        "  = why: create makes one folder, the last of the path: a disk that is not mounted, or " ++
        "a name typed wrong, would be a new place that nobody looks in\n" ++
        "  = help: mount the disk, or correct the path. If it is right, `mkdir -p $/none` makes " ++
        "what leads to it\n");
    try env.tmp.dir.makeDir("shop");
    try env.accepts(create_refused, "shop");
    try env.tmp.dir.writeFile(.{ .sub_path = "shop/site.db", .data = "pages" });
    try env.refuses(create_refused, "shop/", "error[database_exists]: $/shop holds a database " ++
        "already\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: create makes a new one, once, and never in the place of another\n" ++
        "  = help: to run the site on it, give `start` this folder, with --data=$/shop. For " ++
        "another site, take another folder\n");
}

test "data folder: a path inside a project, and one beside it" {
    try testing.expect(path_inside("/srv/shop", "/srv/shop"));
    try testing.expect(path_inside("/srv/shop/data", "/srv/shop"));
    try testing.expect(!path_inside("/srv/shop-data", "/srv/shop"));
    try testing.expect(!path_inside("/srv", "/srv/shop"));
}

test "data folder: the file systems of memory and of the network, by their numbers" {
    try testing.expect(file_system_refused(0x01021994).?.kind == .memory);
    try testing.expectEqualStrings("NFS", file_system_refused(0x6969).?.name);
    try testing.expect(file_system_refused(0x794c7630).?.kind == .container);
    // ext4, xfs, btrfs, zfs, f2fs.
    for ([_]u32{ 0xef53, 0x58465342, 0x9123683e, 0x2fc12fc1, 0xf2f52010 }) |magic| {
        try testing.expectEqual(null, file_system_refused(magic));
    }
    if (builtin.os.tag != .linux) return;
    // Every Linux machine has one of these.
    try testing.expectEqual(@as(?u32, 0x9fa0), disk.file_system_at("/proc"));
}

test "data folder: what is not settled is refused by all three, and the first thing to do named" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try env.tmp.dir.makeDir("shop");
    const note = "site.db.replaced-1\n/backups/shop.db\n";
    // Each beside those before it: what has to be done first is said.
    const cases = [_]struct { name: []const u8, text: []const u8 = "", words: []const u8 }{
        .{ .name = overwritten_name, .words = "was written over while a server ran on it\n" },
        .{ .name = rescuing_name, .words = "was killed while it wrote what was saved" },
        .{ .name = rescued_prefix ++ "1", .words = "  --> $/shop/site.db.rescued-1\n  = " },
        .{
            .name = rescued_prefix ++ "2",
            .words = "`kissly restore --as=<site|trial> --data=$/shop $/shop/site.db.rescued-2` " ++
                "(`site` when this database is the site from now on, `trial` for a copy to look " ++
                "at)",
        },
        .{
            .name = restore_from_name,
            .text = note[0..20],
            .words = "`kissly restore --as=<site|trial> --data=$/shop <your backup>` (`site` " ++
                "when this database is the site from now on, `trial` for a copy to look at)",
        },
        .{
            .name = restore_from_name,
            .text = note,
            .words = "`kissly restore --as=<site|trial> --data=$/shop /backups/shop.db` (`site` " ++
                "when this database is the site from now on, `trial` for a copy to look at)",
        },
        // Of a restore that was told what the database is: said again.
        .{
            .name = restore_from_name,
            .text = "trial\n" ++ note,
            .words = "`kissly restore --as=trial --data=$/shop /backups/shop.db`\n",
        },
        // A copy that waits says itself what it is, whatever the note
        // says: this one says nothing, and either word ends it.
        .{
            .name = restored_name,
            .words = "`kissly restore --as=<site|trial> --data=$/shop $/shop/site.db.restored` " ++
                "(`site` when this database is the site from now on, `trial` for a copy to " ++
                "look at)\n",
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        const path = try std.fmt.allocPrint(env.arena(), "shop/{s}", .{case.name});
        try env.tmp.dir.writeFile(.{ .sub_path = path, .data = case.text });
        const words = try std.mem.replaceOwned(u8, env.arena(), case.words, "$", env.root);
        inline for (.{ start_refused_development, create_refused, backup_refused }) |asked| {
            env.said = .empty;
            const w = env.said.writer(env.arena());
            try testing.expect(try asked(env.arena(), w, try env.path("shop")));
            errdefer std.debug.print("{s}\n", .{env.said.items});
            try testing.expect(std.mem.indexOf(u8, env.said.items, words) != null);
        }
        // Whatever it is, a restore is the way out.
        const restore_site_refused = struct {
            fn refused(arena: std.mem.Allocator, w: anytype, data: []const u8) !bool {
                return restore_refused(arena, w, data, .site);
            }
        }.refused;
        try env.accepts(restore_site_refused, "shop");
    }
}

test "data folder: a restore's note is whole, or none" {
    // Of a build that did not ask what the database is, and of this one.
    const note_wordless = "site.db.replaced-1\n/backups/shop.db\n";
    const notes = [_]struct { text: []const u8, as: ?RestoredAs }{
        .{ .text = note_wordless, .as = null },
        .{ .text = "site\n" ++ note_wordless, .as = .site },
        .{ .text = "trial\n" ++ note_wordless, .as = .trial },
    };
    for (notes) |case| {
        const note = case.text;
        const read = RestoreNote.read(note).?;
        try testing.expectEqualStrings("site.db.replaced-1", read.replaced);
        try testing.expectEqualStrings("/backups/shop.db", read.source);
        try testing.expectEqual(case.as, read.as);
        for (0..note.len) |len| try testing.expectEqual(null, RestoreNote.read(note[0..len]));
        if (read.as == null) continue;
        var written: std.ArrayListUnmanaged(u8) = .empty;
        defer written.deinit(testing.allocator);

        try read.write(written.writer(testing.allocator));
        try testing.expectEqualStrings(note, written.items);
    }
    // No folder but one of its own, in the data folder.
    try testing.expectEqual(null, RestoreNote.read("site.db.replaced-/../..\n/a\n"));
    try testing.expectEqual(null, RestoreNote.read("shop\n/a\n"));
    try testing.expectEqual(null, RestoreNote.read("site.db.replaced-1\nshop.db\n"));
    // A word that is neither.
    try testing.expectEqual(null, RestoreNote.read("both\nsite.db.replaced-1\n/a\n"));
}

test "data folder: a disk with less than the room a server needs" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    try testing.expect(!try room_refused(text.writer(), "app.db", null));
    try testing.expect(!try room_refused(text.writer(), "app.db", disk.free_min));
    try testing.expectEqualStrings("", text.items);
    try testing.expect(try room_refused(text.writer(), "app.db", disk.free_min - 1));
    try testing.expectEqualStrings(
        "error[disk_full]: the disk of app.db is almost full: 63 MB are free\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a server starts with 64 MB free or more, so that it does not fail in the " ++
            "middle of a save. Nothing is wrong with the database\n" ++
            "  = help: make room on that disk (`df -h` shows what is free), then start again. " ++
            "Delete no file whose name begins with the database's: saved rows are in them\n",
        text.items,
    );
}

test "data folder: the paths of the files, and their mode" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    try testing.expectEqualStrings("site.db", try database_path(env.arena(), "."));
    try testing.expectEqualStrings("site.db", try database_path(env.arena(), "./"));
    const path = "/var/lib/shop/site.db";
    try testing.expectEqualStrings(path, try database_path(env.arena(), "/var/lib/shop/"));
    try testing.expectEqualStrings("/site.db", try database_path(env.arena(), "/"));

    const modes = [_]std.fs.File.Mode{ 0o644, 0o666, 0o600 };
    for (modes, [_][]const u8{ "", "-wal", ".wal" }) |mode, suffix| {
        const name = try std.mem.concat(env.arena(), u8, &.{ database_name, suffix });
        const file = try env.tmp.dir.createFile(name, .{});
        defer file.close();

        try file.chmod(mode);
    }
    try files_private(env.arena(), try env.path(database_name));
    for ([_][]const u8{ "", "-wal", ".wal" }) |suffix| {
        const name = try std.mem.concat(env.arena(), u8, &.{ database_name, suffix });
        const mode = (try env.tmp.dir.statFile(name)).mode & 0o777;
        try testing.expectEqual(@as(std.fs.File.Mode, 0o600), mode);
    }
}
