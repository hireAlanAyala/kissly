//! `tiger-web restore --data=<folder> <file>`: put a database that was
//! copied in the place of the site's.
//!
//! It deletes nothing that was there, and a start on what is half done is
//! refused (`data_folder.zig`, `unsettled_find`). Its steps, each on the
//! disk before the next:
//!
//! 1. The lock of the database that is there: no server runs on it. The
//!    note of this restore, `.restore-from`, which is its own lock.
//! 2. The file is copied to `.restoring`, read through, and given another
//!    lineage, since the log of the site it was copied from is not its own.
//! 3. The copy gets the name `.restored`: from here on, giving the command
//!    again needs nothing else.
//! 4. What was there goes into one folder, `.replaced-<time>`, each file
//!    under the name it had: that folder can be restored from too.
//! 5. The note goes, and the copy gets the database's name.
//!
//! No worker that had not finished in the copy is run. It may have done
//! its work after the copy was made, and a card would be charged twice.
//! Which they were is said, for a person to look at.
//!
//! The copy is told when it was put back (`storage_packs.restored_write`):
//! for a while it erases no file older than that, since the site it was
//! made of, or the database it replaces, may name it still
//! (`server_packs_erase.zig`).

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

const App = @import("app.zig");
const backup_command = @import("backup_command.zig");
const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");
const database_copy = @import("framework/database_copy.zig");
const database_lock = @import("framework/database_lock.zig");
const disk = @import("framework/disk.zig");
const migrations = @import("framework/migrations.zig");
const server_packs_erase = @import("framework/server_packs_erase.zig");
const start_command = @import("start_command.zig");
const storage_packs = @import("framework/storage_packs.zig");
const c = @import("framework/sqlite.zig").c;

pub const Error = error{ Refused, OutOfMemory } || std.io.AnyWriter.Error;

/// What stands for all it knows of one restore.
const Restore = struct {
    arena: std.mem.Allocator,
    errors: std.io.AnyWriter,
    /// `--data`, without a slash at its end.
    folder: []const u8,
    /// The file as it was given.
    file: []const u8,
    db: [:0]const u8,
    note_path: [:0]const u8,
    restoring: [:0]const u8,
    restored: [:0]const u8,
    /// The folder that what was there goes into, in `folder`.
    replaced: []const u8,

    fn failed(work: *const Restore, failure: *const database_copy.Failure) Error {
        if (there(work.restored)) {
            try command_error.write(work.errors, .restore_stopped, "the restore stopped\n" ++
                "  = saved: nothing is lost: what was there is kept\n" ++
                "  = cause: {}\n" ++
                "  = help: when that is cured, end it: `tiger-web restore --data={s} {s}`\n", .{
                failure, work.folder, work.restored,
            });
        } else {
            try command_error.write(work.errors, .restore_stopped, "the restore stopped\n" ++
                "  = saved: nothing was changed\n" ++
                "  = cause: {}\n" ++
                "  = help: if the disk is full, make room on it (`df -h` shows what is free), " ++
                "then give the command again\n", .{failure});
        }
        return error.Refused;
    }
};

/// Put `file` in the place of the database of the folder `data`, and say
/// on `out` what was done, or on `errors` why nothing was.
pub fn restore(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
    file: []const u8,
) Error!void {
    if (data_folder.restore_refused(arena, errors, data) catch true) return error.Refused;
    if (try file_refused(errors, data, file)) return error.Refused;
    const folder = data_folder.folder_name(data);
    const made = if (posix.mkdir(folder, 0o700)) |_| true else |err| switch (err) {
        error.PathAlreadyExists => false,
        else => {
            try command_error.write(errors, .folder_unmade, "the folder {s} could not be made\n" ++
                "  = saved: nothing was changed\n" ++
                "  = cause: {s}\n" ++
                "  = help: make the folder it goes in, or name one your user may write in\n", .{
                folder, @errorName(err),
            });
            return error.Refused;
        },
    };
    // Empty still, when nothing came of it.
    errdefer if (made) std.fs.cwd().deleteDir(folder) catch {};

    const note_path = try data_folder.file_path(arena, folder, data_folder.restore_from_name);
    const note_lock = database_lock.acquire(note_path, .create) catch |err| {
        switch (err) {
            error.DatabaseInUse => {
                try data_folder.unsettled_write(errors, folder, &.restore_running);
            },
            error.DatabaseLinked, error.DatabaseUnopenable => {
                try command_error.write(errors, .folder_unmade, "{s} could not be made\n" ++
                    "  = saved: nothing was changed\n" ++
                    "  = cause: the warning above says it\n" ++
                    "  = help: `ls -la` in its folder says whose the files are: give the " ++
                    "command as that user\n", .{
                    note_path,
                });
            },
        }
        return error.Refused;
    };
    defer posix.close(note_lock);

    // A restore that was stopped has said where the files go.
    var note_buffer: [2 * std.fs.max_path_bytes]u8 = undefined;
    const note_size = posix.pread(note_lock, &note_buffer, 0) catch 0;
    var time_buffer: [19]u8 = undefined;
    const time = database_copy.time_name(@max(0, std.time.milliTimestamp()), &time_buffer);
    const note_old = data_folder.RestoreNote.read(note_buffer[0..note_size]);
    const work: Restore = .{
        .arena = arena,
        .errors = errors,
        .folder = folder,
        .file = file,
        .db = try data_folder.database_path(arena, folder),
        .note_path = note_path,
        .restoring = try data_folder.file_path(arena, folder, data_folder.restoring_name),
        .restored = try data_folder.file_path(arena, folder, data_folder.restored_name),
        .replaced = if (note_old) |note| note.replaced else try std.mem.concat(
            arena,
            u8,
            &.{ data_folder.replaced_prefix, time },
        ),
    };
    // Before `.restored` is there nothing was moved: the note, a stopped
    // restore's too, goes with this one.
    errdefer if (!there(work.restored)) {
        std.fs.cwd().deleteFile(work.restoring) catch {};
        std.fs.cwd().deleteFile(note_path) catch {};
    };

    const db_lock = try lock_acquire(&work);
    defer if (db_lock) |lock| posix.close(lock);

    try put_in_place(&work, out, note_lock);
    if (made) database_copy.folder_sync(std.fs.path.dirname(folder) orelse ".") catch {};
}

/// The lock of the database that is there, so that no server runs on it
/// and none starts; null when there is none.
fn lock_acquire(work: *const Restore) Error!?posix.fd_t {
    if (try data_folder.rescue_running(work.arena, work.folder)) {
        try data_folder.unsettled_write(work.errors, work.folder, &.rescue_running);
        return error.Refused;
    }
    if (!there(work.db)) return null;
    return database_lock.acquire(work.db, .existing) catch |err| {
        try database_lock.refusal_write(work.errors, err, work.db);
        return error.Refused;
    };
}

fn put_in_place(work: *const Restore, out: std.io.AnyWriter, note_lock: posix.fd_t) Error!void {
    var failure: database_copy.Failure = .{};
    var workers: ?database_copy.Workers = null;
    const ending = file_same(work.file, work.restored);
    if (!ending) {
        workers = copy_make(work, note_lock, &failure) catch |err| switch (err) {
            error.CopyFailed => return work.failed(&failure),
            else => |other| return other,
        };
    }
    const moved = files_move(work, &failure) catch |err| switch (err) {
        error.CopyFailed => return work.failed(&failure),
        error.OutOfMemory => return error.OutOfMemory,
    };
    try out.print("{s}: put in its place from {s}\n", .{ work.db, work.file });
    if (moved) {
        const replaced = try std.fs.path.join(work.arena, &.{ work.folder, work.replaced });
        try out.print("What was there is kept, whole, in {s}\n", .{replaced});
        // Each restore leaves one, with the failure record in it at its
        // full size: four of them were half a gigabyte.
        if (folder_room(replaced)) |size| {
            try out.print("It takes {d} MB. When you are sure that you do not need it, " ++
                "delete that folder, whole\n", .{size / 1_000_000});
        }
    }
    if (ending) {
        try out.writeAll("Workers that had not finished when the copy was made are not run\n");
    } else if (workers) |*found| {
        try out.print("{}", .{found});
        try out.writeAll(if (found.total() == 0)
            " when the copy was made\n"
        else
            " when the copy was made. None is run again: one may have done its work since, and " ++
                "a card would be charged twice. Look at what each was for\n");
    } else {
        try out.writeAll("Which workers had not finished when the copy was made is not known. " ++
            "None is run\n");
    }
    if (App.uses_pack) try files_write(out);
    try start_command.after_write(out, work.folder, .kept, App.uses_pack, App.uses_pack_delete);
}

/// What the copy does not do to files for a while, and why: the two
/// mistakes it is for are said, since only the operator knows which of
/// them could be theirs.
fn files_write(out: std.io.AnyWriter) Error!void {
    const days = @divExact(server_packs_erase.restored_wait_ms, std.time.ms_per_day);
    try out.print("For {d} days from now this database erases no file that was added before " ++
        "now: neither one that is deleted, nor one that a worker which had not finished " ++
        "was given. After that they are erased when they are due.\n" ++
        "If this is a trial of a site that runs, start it with a bucket of its own " ++
        "(--pack), never the site's: after the {d} days, a file that the trial deletes is " ++
        "erased in the site's bucket too.\n", .{ days, days });
}

/// The file, whole and checked, under the name `.restored`. The workers
/// that had not finished in it; null when nothing says.
fn copy_make(
    work: *const Restore,
    note_lock: posix.fd_t,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!?database_copy.Workers {
    const arena = work.arena;
    const file = try arena.dupeZ(u8, work.file);
    const source = try database_copy.source_open(file, failure);
    // SQLite's last close of a file drops its locks on it, not the one
    // `lock_acquire` holds.
    defer _ = c.sqlite3_close(source);

    const size = database_copy.size_of(source) orelse {
        try damaged_write(work, std.mem.span(c.sqlite3_errmsg(source)));
        return error.Refused;
    };
    if (try backup_command.room_refused(
        work.errors,
        work.folder,
        size,
        disk.free_min,
        "nothing was changed",
    )) return error.Refused;
    try note_write(work, note_lock, failure);

    const target = try database_copy.Unfinished.begin(work.restoring, failure);
    defer target.close();
    errdefer target.abandon();

    try database_copy.copy(source, work.file, &target, failure);
    const workers = try copy_settle(work, &target, failure);
    if (there(work.restored)) try file_move_aside(work, data_folder.restored_name, failure);
    try target.finish(work.restored, failure);
    return workers;
}

/// Read the copy through, refuse one a server of this build cannot use,
/// and make it a database of its own.
fn copy_settle(
    work: *const Restore,
    target: *const database_copy.Unfinished,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!?database_copy.Workers {
    var words: [256]u8 = undefined;
    if (try database_copy.damage_find_at(target.path, &words, failure)) |said| {
        try damaged_write(work, said);
        return error.Refused;
    }
    const workers_said = try database_copy.workers_take(work.arena, target, failure);
    var storage = App.Storage.open_existing(work.restoring) catch {
        return failure.set(work.restoring, "could not be opened", "it was written a moment ago");
    };
    defer storage.deinit();

    if (!storage.log_table_exists()) {
        try command_error.write(work.errors, .backup_not_site, "{s} is not a database of a " ++
            "site: it was not made by `tiger-web create`\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: name the site's backup\n", .{work.file});
        return error.Refused;
    }
    if (storage.check()) |refusal| if (try build_refused(work, &refusal)) return error.Refused;
    const workers = workers_said orelse
        try backup_command.workers_beside(work.arena, &storage, work.file);
    if (!storage.log_identity_renew(create_command.lineage_new())) {
        return failure.set(work.restoring, "could not be written", "its row about the log");
    }
    // Whatever the copy said: what a person puts back is kept.
    if (storage.mark_write(.site)) |refusal| {
        const said = refusal.reason.disk.message.slice();
        return failure.set(work.restoring, "could not be written", said);
    }
    if (!storage.pack_hours_forget()) {
        return failure.set(work.restoring, "could not be written", "its rows about files");
    }
    // The site it was made of may run still on the same bucket, and what
    // is replaced here can be put back: for a while the copy erases no
    // file that either may name (`server_packs_erase.zig`).
    if (!storage_packs.restored_write(&storage, @max(1, std.time.milliTimestamp()))) {
        return failure.set(work.restoring, "could not be written", "its row about files");
    }
    return workers;
}

/// The bytes of the disk that the files of `path` take; null when it
/// cannot be read, and then nothing is said of it.
fn folder_room(path: []const u8) ?u64 {
    var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch return null;
    defer dir.close();

    var size: u64 = 0;
    var iterator = dir.iterate();
    while (iterator.next() catch return null) |entry| {
        const stat = posix.fstatat(dir.fd, entry.name, posix.AT.SYMLINK_NOFOLLOW) catch continue;
        const block_size = 512; // Of stat(2), whatever the file system's own is.
        size += @as(u64, @intCast(stat.blocks)) * block_size;
    }
    return size;
}

/// Everything of the site that is in the folder goes into one of its own,
/// and then the copy gets the database's name. False when there was
/// nothing.
fn files_move(
    work: *const Restore,
    failure: *database_copy.Failure,
) error{ CopyFailed, OutOfMemory }!bool {
    assert(there(work.restored));
    const names = try files_there(work, failure);
    for (names) |name| try file_move_aside(work, name, failure);
    const moved = there(try std.fs.path.joinZ(work.arena, &.{ work.folder, work.replaced }));
    if (moved) {
        const replaced = try std.fs.path.join(work.arena, &.{ work.folder, work.replaced });
        try folder_sync(replaced, failure);
    }
    // The files are in their new folder before the note that says so goes.
    try folder_sync(work.folder, failure);
    std.fs.cwd().deleteFile(work.note_path) catch |err| {
        return failure.set(work.note_path, "could not be deleted", @errorName(err));
    };
    try folder_sync(work.folder, failure);
    database_copy.rename_new(work.restored, work.db) catch |err| {
        return failure.set(work.db, "could not be named", @errorName(err));
    };
    try folder_sync(work.folder, failure);
    return moved;
}

/// The names in the folder that are the server's, but for this restore's
/// own and the folders of earlier ones. Read whole before any is moved.
fn files_there(
    work: *const Restore,
    failure: *database_copy.Failure,
) error{ CopyFailed, OutOfMemory }![]const []const u8 {
    var dir = std.fs.cwd().openDir(work.folder, .{ .iterate = true }) catch |err| {
        return failure.set(work.folder, "could not be read", @errorName(err));
    };
    defer dir.close();

    var names = std.ArrayListUnmanaged([]const u8).empty;
    var iterator = dir.iterate();
    while (iterator.next() catch |err| {
        return failure.set(work.folder, "could not be read", @errorName(err));
    }) |entry| {
        const name = entry.name;
        if (!std.mem.startsWith(u8, name, data_folder.database_name)) continue;
        if (std.mem.startsWith(u8, name, data_folder.replaced_prefix)) continue;
        if (std.mem.eql(u8, name, data_folder.restore_from_name)) continue;
        if (std.mem.eql(u8, name, data_folder.restored_name)) continue;
        try names.append(work.arena, try work.arena.dupe(u8, name));
    }
    return names.items;
}

fn file_move_aside(
    work: *const Restore,
    name: []const u8,
    failure: *database_copy.Failure,
) error{ CopyFailed, OutOfMemory }!void {
    const replaced = try std.fs.path.join(work.arena, &.{ work.folder, work.replaced });
    posix.mkdir(replaced, 0o700) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return failure.set(replaced, "could not be made", @errorName(err)),
    };
    const from = try std.fs.path.joinZ(work.arena, &.{ work.folder, name });
    const to = try std.fs.path.joinZ(work.arena, &.{ replaced, name });
    database_copy.rename_new(from, to) catch |err| {
        return failure.set(from, "could not be moved aside", @errorName(err));
    };
}

fn note_write(
    work: *const Restore,
    note_lock: posix.fd_t,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!void {
    const note: data_folder.RestoreNote = .{
        .replaced = work.replaced,
        .source = std.fs.cwd().realpathAlloc(work.arena, work.file) catch work.file,
    };
    var text = std.ArrayListUnmanaged(u8).empty;
    try note.write(text.writer(work.arena));
    note_put(note_lock, text.items) catch |err| {
        return failure.set(work.note_path, "could not be written", @errorName(err));
    };
    try folder_sync(work.folder, failure);
}

fn note_put(note_lock: posix.fd_t, text: []const u8) !void {
    try posix.ftruncate(note_lock, 0);
    const size = try posix.pwrite(note_lock, text, 0);
    if (size != text.len) return error.NoSpaceLeft;
    try posix.fsync(note_lock);
}

fn folder_sync(folder: []const u8, failure: *database_copy.Failure) error{CopyFailed}!void {
    database_copy.folder_sync(folder) catch |err| {
        return failure.set(folder, "could not be synced", @errorName(err));
    };
}

fn there(path: []const u8) bool {
    _ = posix.fstatat(posix.AT.FDCWD, path, posix.AT.SYMLINK_NOFOLLOW) catch return false;
    return true;
}

fn file_same(a: []const u8, b: []const u8) bool {
    const stat_a = posix.fstatat(posix.AT.FDCWD, a, 0) catch return false;
    const stat_b = posix.fstatat(posix.AT.FDCWD, b, 0) catch return false;
    return stat_a.ino == stat_b.ino and stat_a.dev == stat_b.dev;
}

// ---------------------------------------------------------------------
// Refusals
// ---------------------------------------------------------------------

fn file_refused(w: std.io.AnyWriter, data: []const u8, file: []const u8) Error!bool {
    const stat = posix.fstatat(posix.AT.FDCWD, file, 0) catch |err| {
        const reason = switch (err) {
            error.AccessDenied => return file_forbidden(w, file),
            error.FileNotFound => "it is not there",
            else => @errorName(err),
        };
        try command_error.write(w, .backup_unread, "{s} cannot be restored from\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: {s}\n" ++
            "  = help: name the file `tiger-web backup` made\n", .{ file, reason });
        return true;
    };
    if (posix.S.ISDIR(stat.mode)) {
        try command_error.write(w, .backup_is_folder, "{s} is a folder, and a restore is " ++
            "from a file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: name the database in it: `tiger-web restore --data={s} {s}/" ++
            data_folder.database_name ++ "`\n", .{
            file, data, std.mem.trimRight(u8, file, "/"),
        });
        return true;
    }
    const magic = "SQLite format 3\x00";
    var beginning: [magic.len]u8 = undefined;
    const size = beginning_read(file, &beginning) catch |err| {
        const reason = switch (err) {
            error.AccessDenied => return file_forbidden(w, file),
            else => @errorName(err),
        };
        try command_error.write(w, .backup_unread, "{s} cannot be read\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: {s}\n" ++
            "  = help: `ls -l {s}` says whether it is there, and whose it is\n", .{
            file, reason, file,
        });
        return true;
    };
    if (std.mem.eql(u8, beginning[0..size], magic)) return false;
    try command_error.write(w, .not_a_database, "{s} is not a database\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: {s}\n" ++
        "  = help: name the file `tiger-web backup` made\n", .{
        file, if (stat.size == 0)
            "it is empty"
        else
            "it does not begin as an SQLite database does. One that is packed is unpacked first",
    });
    return true;
}

/// It is there, or may be, and this user may not read it: most often a
/// backup copied to a new machine into somebody's home folder, and this
/// the site's user, whom the folder is closed to.
fn file_forbidden(w: std.io.AnyWriter, file: []const u8) !bool {
    try command_error.write(w, .backup_closed, "this user, number {d}, may not read {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the file, or a folder it is in, is closed to other users, as a home " ++
        "folder is\n" ++
        "  = help: put a copy where this user can read it, as its own. For the user shop: " ++
        "`sudo install -m 600 -o shop -g shop {s} /mnt/backups/`\n", .{
        std.os.linux.geteuid(), file, file,
    });
    return true;
}

fn beginning_read(file: []const u8, buffer: []u8) !usize {
    // Before any connection is opened: this close drops nobody's locks.
    const opened = try std.fs.cwd().openFile(file, .{});
    defer opened.close();

    return opened.preadAll(buffer, 0);
}

fn damaged_write(work: *const Restore, said: []const u8) !void {
    try command_error.write(work.errors, .database_damaged, "{s} is damaged, so it was not " ++
        "put in place\n" ++
        "  --> {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = help: take the backup before it\n", .{ work.file, said });
}

/// A database a server of this build would refuse for good. What a start
/// says with a cure in the project (a migration's file that was changed)
/// is left to the start.
fn build_refused(work: *const Restore, refusal: *const migrations.Refusal) !bool {
    const w = work.errors;
    const count = App.schema.migrations.len;
    switch (refusal.reason) {
        .newer => |*row| try command_error.write(w, .database_newer, "{s} is newer than " ++
            "this build: it has migration {d} ({s}), and the build has {d}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a start of this build on it would be refused\n" ++
            "  = help: give the command to the build that has migration {d}, or take a " ++
            "backup from before it\n", .{
            work.file, row.number, row.name.slice(), count, row.number,
        }),
        .unrecorded,
        .record_unreadable,
        => try command_error.write(w, .database_unrecorded, "{s} does not say which migrations " ++
            "it has\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: its table tiger_web_migrations is not as a server wrote it, and a start " ++
            "on it would be refused\n" ++
            "  = help: take another backup\n", .{work.file}),
        .disk => |*said| try damaged_write(work, said.message.slice()),
        .changed, .replaced, .schema_differs => return false,
        // Of a start that changes the database.
        .failed, .foreign_keys, .setting => unreachable,
    }
    return true;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// A site's database, and a backup of it that a test may change.
const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    data: []const u8,
    file: [:0]const u8,
    said: std.ArrayListUnmanaged(u8) = .empty,

    fn init(env: *Env) !void {
        env.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .data = undefined,
            .file = undefined,
        };
        const root = try env.tmp.dir.realpathAlloc(env.arena(), ".");
        env.data = try std.fs.path.join(env.arena(), &.{ root, "shop" });
        env.file = try std.fs.path.joinZ(env.arena(), &.{ root, "backup.db" });
        try create_command.create(env.arena(), env.out(), env.out(), env.data);
        try backup_command.backup(env.arena(), env.out(), env.out(), env.data, env.file);
        env.said = .empty;
    }

    fn deinit(env: *Env) void {
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn arena(env: *Env) std.mem.Allocator {
        return env.arena_state.allocator();
    }

    fn out(env: *Env) std.io.AnyWriter {
        const Writer = std.ArrayListUnmanaged(u8).Writer;
        const writer = env.arena_state.allocator().create(Writer) catch unreachable;
        writer.* = env.said.writer(env.arena_state.allocator());
        return writer.any();
    }

    fn tool(env: *Env, sql: [*:0]const u8) !void {
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(env.file, &db));
        defer _ = c.sqlite3_close(db);

        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, sql, null, null, null));
    }

    fn expect_said(env: *Env, words: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{env.said.items});
        try testing.expect(std.mem.indexOf(u8, env.said.items, words) != null);
    }

    fn lineage(env: *Env, path: [:0]const u8) !u128 {
        _ = env;
        var storage = try App.Storage.open_existing(path);
        defer storage.deinit();

        return (try storage.log_identity_read()).?.lineage;
    }
};

test "restore: the workers that had not finished are said by name, and the site has none" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const unfinished = database_copy.unfinished_table;
    try env.tool("INSERT INTO " ++ unfinished ++ " VALUES ('send_receipt', 1), " ++
        "('charge_card', 2);");
    // As an application that packs files has it (`Storage.packs_create`).
    try env.tool("CREATE TABLE tiger_web_pack_hours (hour, tag, looked); " ++
        "INSERT INTO tiger_web_pack_hours VALUES (1, 2, 0);");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file);
    try env.expect_said("\n3 workers had not finished: charge_card 2, send_receipt 1 when the " ++
        "copy was made. None is run again: one may have done its work since, and a card would " ++
        "be charged twice. Look at what each was for\n");
    // A site of its own, whose tables are the project's and the server's.
    const db = try data_folder.database_path(env.arena(), env.data);
    try testing.expect(try env.lineage(db) != try env.lineage(env.file));
    var storage = try App.Storage.open_existing(db);
    defer storage.deinit();

    try testing.expectEqual(null, storage.check());
    var failure: database_copy.Failure = .{};
    const raw = try database_copy.source_open(db, &failure);
    defer _ = c.sqlite3_close(raw);

    try testing.expectEqual(null, try database_copy.workers_read(env.arena(), raw));
    // The site it was made of may be there still, on the same bucket: its
    // files are not this one's to delete.
    var count: ?*c.sqlite3_stmt = null;
    const count_sql = "SELECT count(*) FROM tiger_web_pack_hours;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(raw, count_sql, -1, &count, null));
    defer _ = c.sqlite3_finalize(count);

    try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(count));
    try testing.expectEqual(0, c.sqlite3_column_int(count, 0));
    // Nor are the files that the copy names its own alone: it knows when
    // it was put back, and erases none of them for a while.
    var restored: ?*c.sqlite3_stmt = null;
    const restored_sql = "SELECT at_ms FROM tiger_web_pack_restored;";
    try testing.expectEqual(
        c.SQLITE_OK,
        c.sqlite3_prepare_v2(raw, restored_sql, -1, &restored, null),
    );
    defer _ = c.sqlite3_finalize(restored);

    try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(restored));
    const restored_ms = c.sqlite3_column_int64(restored, 0);
    // This machine's clock, which may be set while the test runs.
    try testing.expect(@abs(restored_ms - std.time.milliTimestamp()) < std.time.ms_per_day);
    try testing.expectEqual(c.SQLITE_DONE, c.sqlite3_step(restored));
    if (App.uses_pack) try env.expect_said("\nFor 7 days from now this database erases no " ++
        "file that was added before now: ");

    // SQLite's own copy, whose log is not beside it.
    env.said = .empty;
    try env.tool("DROP TABLE " ++ unfinished ++ ";");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file);
    try env.expect_said("\nevery worker had finished when the copy was made\n");
    env.said = .empty;
    try env.tool("UPDATE tiger_web_log SET marker_op = 3;");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file);
    try env.expect_said("\nWhich workers had not finished when the copy was made is not known. " ++
        "None is run\n");
}

test "restore: a database of a newer build, of another program, of no migrations, and damaged" {
    const cases = [_]struct { sql: [*:0]const u8, words: []const u8 }{
        .{
            .sql = "INSERT INTO tiger_web_migrations SELECT max(number) + 1, '9000_later.sql', " ++
                "zeroblob(32), 0 FROM tiger_web_migrations;",
            .words = " (9000_later.sql), and the build has ",
        },
        .{
            .sql = "DROP TABLE tiger_web_log;",
            .words = " is not a database of a site: it was not made by `tiger-web create`\n",
        },
        .{
            .sql = "UPDATE tiger_web_migrations SET number = -1;",
            .words = " does not say which migrations it has\n",
        },
        .{
            // A page of no table: only reading the whole file finds it.
            .sql = "CREATE TABLE extra (n); PRAGMA writable_schema=ON; " ++
                "DELETE FROM sqlite_master WHERE name = 'extra';",
            .words = " is damaged, so it was not put in place\n",
        },
    };
    for (cases) |case| {
        var env: Env = undefined;
        try env.init();
        defer env.deinit();

        try env.tool(case.sql);
        const refused = restore(env.arena(), env.out(), env.out(), env.data, env.file);
        try testing.expectError(error.Refused, refused);
        try env.expect_said(case.words);
        try testing.expect(std.mem.indexOf(
            u8,
            env.said.items,
            "\n  = saved: nothing was changed\n",
        ) != null);
        // Nothing of the restore's is left. SQLite makes the two others
        // beside a database that is read, as the backup did.
        var dir = try std.fs.cwd().openDir(env.data, .{ .iterate = true });
        defer dir.close();

        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            const suffix = entry.name[data_folder.database_name.len..];
            if (std.mem.eql(u8, suffix, "-wal") or std.mem.eql(u8, suffix, "-shm")) continue;
            try testing.expectEqualStrings("", suffix);
        }
    }
}

test "restore: a file this user may not read, and the room the replaced data takes" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    // The first restore replaces what `create` made.
    try restore(env.arena(), env.out(), env.out(), env.data, env.file);
    try env.expect_said("\nIt takes ");
    try env.expect_said(" MB. When you are sure that you do not need it, delete that folder, " ++
        "whole\n");

    // Whoever is root reads every file.
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;
    const help = "may not read {s}\n  = saved: nothing was changed\n  = why: the file, or a " ++
        "folder it is in, is closed to " ++
        "other users, as a home folder is\n  = help: put a copy where this user can read it, " ++
        "as its own. For the user shop: `sudo install -m 600 -o shop -g shop {s} " ++
        "/mnt/backups/`\n";
    const words = try std.fmt.allocPrint(env.arena(), help, .{ env.file, env.file });
    try posix.fchmodat(posix.AT.FDCWD, env.file, 0, 0);
    env.said = .empty;
    try testing.expect(try file_refused(env.out(), env.data, env.file));
    try env.expect_said(words);

    // The folder it is in is closed.
    const folder = try std.fs.path.joinZ(env.arena(), &.{ env.data, "home" });
    try posix.mkdir(folder, 0);
    defer posix.rmdir(folder) catch {};

    env.said = .empty;
    const inside = try std.fs.path.join(env.arena(), &.{ folder, "last.db" });
    try testing.expect(try file_refused(env.out(), env.data, inside));
    try env.expect_said("may not read ");
}
