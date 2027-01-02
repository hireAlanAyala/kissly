//! `kissly restore --as=<site|trial> --data=<folder> <file>`: put a
//! database that was copied in the place of the site's.
//!
//! It deletes nothing that was there, and a start on what is half done is
//! refused (`data_folder.zig`, `unsettled_find`). Its steps, each on the
//! disk before the next:
//!
//! 1. The lock of the folder, held to the end: two restores into one
//!    folder never meet. The lock of the database that is there: no
//!    server runs on it. The note of this restore, `.restore-from`, which
//!    says to a start that one is at work.
//! 2. The file is copied to `.restoring`, read through, given another
//!    lineage, since the log of the site it was copied from is not its
//!    own, and told what it is (below).
//! 3. The copy gets the name `.restored`: from here on, giving the command
//!    again needs nothing else, and a copy has that name until it has the
//!    database's.
//! 4. What was there goes into one folder, `.replaced-<time>`, each file
//!    under the name it had: that folder can be restored from too.
//! 5. The note goes, and the copy gets the database's name.
//!
//! No worker that had not finished in the copy is run. It may have done
//! its work after the copy was made, and a card would be charged twice.
//! Which they were is said, for a person to look at.
//!
//! **Site or trial.** A copy names the files of the site it was made of,
//! and does not know whether that site runs still, on the same bucket.
//! Only the operator knows, so `--as` is always given, with no default,
//! and is written into the copy with the time (`storage_packs.put_back`)
//! in step 2: no database has the folder's name without it. The eraser
//! goes by it (`server_packs_erase.zig`, `waits`), and so does what a
//! start runs: a trial runs no cron and no worker but the ones the start
//! names (`start_runs.zig`).
//!
//! **A restore that was stopped** (step 3 was reached) is ended by the
//! command that names `.restored`. What that copy is, it says itself
//! (`database_copy.put_back_as_read`), and a start reads it there: the
//! note's word counts only while there is no copy. With the copy's word,
//! the command moves the files and is done. With the other word, or for a
//! copy that has none (a build that did not ask made it), it begins again
//! from that copy: a new one is made of it, told the word, and takes its
//! place in one rename. So the command a text gives works with either
//! word, and the word that was typed is the word the database has.

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

const App = @import("app.zig");
const start_runs = @import("start_runs.zig");
const backup_command = @import("backup_command.zig");
const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");
const database_copy = @import("dte/database_copy.zig");
const database_lock = @import("dte/database_lock.zig");
const disk = @import("dte/disk.zig");
const migrations = @import("dte/migrations.zig");
const pack_name = @import("dte/pack_name.zig");
const start_command = @import("start_command.zig");
const storage_packs = @import("dte/storage_packs.zig");
const c = @import("dte/sqlite.zig").c;
const RestoredAs = storage_packs.RestoredAs;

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
    as: RestoredAs,
    /// Set when the copy has the database's name: what fails after that
    /// has changed the folder.
    placed: *bool,

    /// The folder of what was there. Out of memory: the data's folder,
    /// which is there, so that who asks whether anything was moved is
    /// told that it may have been.
    fn replaced_path(work: *const Restore) []const u8 {
        return std.fs.path.join(work.arena, &.{ work.folder, work.replaced }) catch work.folder;
    }

    fn failed(work: *const Restore, failure: *const database_copy.Failure) Error {
        if (work.placed.*) {
            try command_error.write(work.errors, .restore_stopped, "the database is in its " ++
                "place, and the folder could not be synced after it\n" ++
                "  = saved: {s} is the backup now, and what was there is kept beside it\n" ++
                "  = cause: {}\n" ++
                "  = help: nothing is to be given again. If the machine loses power before " ++
                "the disk has the names, the next start says what to do\n", .{
                work.db, failure,
            });
        } else if (there(work.restored)) {
            // What the copy that waits is, it says itself.
            const begun = database_copy.put_back_as_read(work.arena, work.restored) catch null;
            try command_error.write(work.errors, .restore_stopped, "the restore stopped\n" ++
                "  = saved: nothing is lost: what was there is kept\n" ++
                "  = cause: {}\n" ++
                "  = help: when that is cured, end the one that waits: `kissly restore " ++
                "--as={s} --data={s} {s}`{s}\n", .{
                failure,
                if (begun) |as| @tagName(as) else "<site|trial>",
                work.folder,
                work.restored,
                if (begun == null) data_folder.restore_as_or else "",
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

/// What a copy was told, and what was found in it.
const Made = struct {
    /// The workers that had not finished in it; null when nothing says.
    workers: ?database_copy.Workers,
    put_back: storage_packs.PutBack,
    clock_ms: i64,
};

/// Put `file` in the place of the database of the folder `data`, and say
/// on `out` what was done, or on `errors` why nothing was.
pub fn restore(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
    file: []const u8,
    as: RestoredAs,
) Error!void {
    if (data_folder.restore_refused(arena, errors, data, as) catch true) return error.Refused;
    if (try file_refused(errors, data, file, as)) return error.Refused;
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

    const folder_lock = try folder_lock_acquire(errors, folder);
    defer posix.close(folder_lock);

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
    var placed = false;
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
        .as = as,
        .placed = &placed,
    };
    // Before `.restored` is there nothing was moved: the note, a stopped
    // restore's too, goes with this one. A folder of files that were
    // moved says that something was, whatever else is there.
    errdefer if (!placed and !there(work.restored) and !there(work.replaced_path())) {
        std.fs.cwd().deleteFile(work.restoring) catch {};
        std.fs.cwd().deleteFile(note_path) catch {};
    };

    const db_lock = try lock_acquire(&work);
    defer if (db_lock) |lock| posix.close(lock);

    try put_in_place(&work, out, note_lock);
    if (made) database_copy.folder_sync(std.fs.path.dirname(folder) orelse ".") catch {};
}

/// The lock of the folder, for as long as the restore works. The note is
/// not enough between two restores: it goes before the copy has the
/// database's name, and a second restore that began then took a new note,
/// and the first one's copy. A folder is never another file under the
/// same name, so its lock holds from the first step to the last.
fn folder_lock_acquire(errors: std.io.AnyWriter, folder: []const u8) Error!posix.fd_t {
    const cause = if (posix.open(folder, .{ .DIRECTORY = true, .CLOEXEC = true }, 0)) |fd| held: {
        if (posix.flock(fd, posix.LOCK.EX | posix.LOCK.NB)) |_| return fd else |err| {
            posix.close(fd);
            switch (err) {
                error.WouldBlock => {
                    try data_folder.unsettled_write(errors, folder, &.restore_running);
                    return error.Refused;
                },
                else => break :held @errorName(err),
            }
        }
    } else |err| @errorName(err);
    try command_error.write(errors, .folder_unmade, "the folder {s} could not be held for the " ++
        "restore\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: {s}\n" ++
        "  = why: a restore holds its folder while it works, so that two of them never " ++
        "meet in it\n" ++
        "  = help: name a folder on a disk of this machine, which your user may read\n", .{
        folder, cause,
    });
    return error.Refused;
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
    // The copy of a restore that was stopped, named to end it. With the
    // word it has, it is ended. With another, or none, it is begun again
    // from that copy.
    const same = file_same(work.file, work.restored);
    const waits_as = if (same)
        try database_copy.put_back_as_read(work.arena, work.restored)
    else
        null;
    const ending = same and work.as == waits_as;
    var made: ?Made = null;
    if (!ending) {
        made = copy_make(work, note_lock, same, &failure) catch |err| switch (err) {
            error.CopyFailed => return work.failed(&failure),
            else => |other| return other,
        };
    }
    const moved = files_move(work, &failure) catch |err| switch (err) {
        error.CopyFailed => return work.failed(&failure),
        error.OutOfMemory => return error.OutOfMemory,
    };
    assert(work.placed.*);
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
    // Whether a worker may have been given a file that no row names.
    var workers_unfinished = true;
    if (same) {
        // Said by the command that made the copy, and taken out of it.
        try out.writeAll("Workers that had not finished when the copy was made are not run\n");
    } else if (made.?.workers) |*found| {
        workers_unfinished = found.total() > 0;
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
    if (made) |*found| try before_said_write(out, work.as, found);
    try as_said_write(out, work.as, workers_unfinished);
    try start_command.after_write(
        out,
        work.folder,
        switch (work.as) {
            .site => .kept,
            .trial => .trial,
        },
        App.uses_pack(),
        App.uses_pack_delete(),
    );
}

/// What the copy was before, where that changes what this database does;
/// and a clock that is behind.
fn before_said_write(out: std.io.AnyWriter, as: RestoredAs, made: *const Made) Error!void {
    const put_back = &made.put_back;
    assert(put_back.at_ms >= made.clock_ms);
    if (put_back.at_ms > made.clock_ms) {
        try out.writeAll("This machine's clock is behind the newest file the backup names. " ++
            "The restore counts from that file's time, so that every file the backup names is " ++
            "older than it. Set the clock right before the start.\n");
    }
    const before = put_back.before orelse {
        assert(put_back.never == 0);
        return;
    };
    if (as == .trial) assert(put_back.never == 0);
    if (as == .trial or before.as == .site) return;
    try out.writeAll(if (before.as == null)
        "The backup is of a database that an older version had put back, which did not ask " ++
            "what it was: it was taken for a trial.\n"
    else
        "The backup is a trial's: of a database that was put back with --as=trial. If you " ++
            "meant the site's backup, this is not it: put that one back.\n");
    if (!App.uses_pack()) return;
    try out.print("What was deleted on it, of the files that were there before it was put " ++
        "back, stays deleted, and those files are never erased: the site it was a trial " ++
        "of showed them. {d} file(s).\n", .{put_back.never});
}

/// What the operator said the database is, and what follows from it. Of
/// a trial: that it runs no cron and no worker, each by name, and how a
/// start runs one (`start_runs.restore_said_write`).
fn as_said_write(out: std.io.AnyWriter, as: RestoredAs, workers_unfinished: bool) Error!void {
    switch (as) {
        .site => {
            try out.writeAll("This database is the site from now on (--as=site).\n");
            if (!App.uses_pack()) return;
            try out.writeAll("It erases the files that are deleted on the days of the " ++
                "start, from its first start. If it is a copy to look at, and the site it " ++
                "was made of runs on, do not start it: give the command again with " ++
                "--as=trial.\n");
            if (!workers_unfinished) return;
            try out.writeAll(if (App.uses_pack_delete())
                "A file that only a worker which had not finished was given is erased the " ++
                    "days of --pack-delete-days after the first start; with 0 days, at that " ++
                    "start.\n"
            else
                "A file that only a worker which had not finished was given is kept.\n");
        },
        .trial => {
            try out.writeAll("This database is a trial (--as=trial): a copy to look at.\n");
            if (App.uses_pack()) try out.writeAll("It never erases a file that the backup " ++
                "names, nor one that was added before now: what the site had when the " ++
                "backup was made is safe from it. Start it with a bucket of its own all the " ++
                "same (--pack), never the site's: what the trial adds goes into the bucket " ++
                "it is started with, and a file that the site adds after now is not safe " ++
                "from a trial in its bucket.\n");
            if (App.uses_pack_delete()) try out.writeAll("A file of before that is deleted on " ++
                "the trial is shown no more by it, and its bytes stay: the days of " ++
                "--pack-delete-days do not hold for those.\n");
            try start_runs.restore_said_write(out);
        },
    }
}

/// This machine's clock, and never zero: a time is what says that the
/// database was put back.
fn time_now_ms() i64 {
    return @max(1, std.time.milliTimestamp());
}

/// The file, whole and checked, under the name `.restored`. `again`: the
/// file is the copy of a stopped restore itself, which this one takes the
/// place of.
fn copy_make(
    work: *const Restore,
    note_lock: posix.fd_t,
    again: bool,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!Made {
    const arena = work.arena;
    const file = try arena.dupeZ(u8, work.file);
    const stopped = there(work.restored);
    if (again) assert(stopped);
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
    // While a copy waits, the note's word is nobody's: a start reads the
    // copy's own. So the note may say this restore's before its copy is
    // there, and a start in between still names what the copy is.
    try note_write(work, note_lock, failure);

    const target = try database_copy.Unfinished.begin(work.restoring, failure);
    defer target.close();
    errdefer target.abandon();

    try database_copy.copy(source, work.file, &target, failure);
    const made = try copy_settle(work, &target, failure);
    if (stopped) {
        // In the place of the copy that waits, in one rename: from the
        // third step on a folder is never without one. That copy is kept,
        // unless this one was made of it.
        if (!again) try file_keep_aside(work, data_folder.restored_name, failure);
        try target.finish_over(work.restored, failure);
    } else {
        try target.finish(work.restored, failure);
    }
    return made;
}

/// Read the copy through, refuse one a server of this build cannot use,
/// and make it a database of its own.
fn copy_settle(
    work: *const Restore,
    target: *const database_copy.Unfinished,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!Made {
    var words: [256]u8 = undefined;
    if (try database_copy.damage_find_at(target.path, &words, failure)) |said| {
        try damaged_write(work, said);
        return error.Refused;
    }
    const workers_said = try database_copy.workers_take(work.arena, target, failure);
    var storage = App.Storage.open_existing(work.restoring, App.schema()) catch {
        return failure.set(work.restoring, "could not be opened", "it was written a moment ago");
    };
    defer storage.deinit();

    // Written below, by a connection that no start has set.
    migrations.secure_delete_set(storage.db);
    if (!storage.log_table_exists()) {
        try command_error.write(work.errors, .backup_not_site, "{s} is not a database of a " ++
            "site: it was not made by `kissly create`\n" ++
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
    // The site it was made of may run still on the same bucket: what the
    // operator said this one is decides what it erases
    // (`server_packs_erase.zig`). Before the copy has any name but its
    // first.
    const clock_ms = time_now_ms();
    const put_back = storage_packs.put_back(&storage, clock_ms, work.as) orelse {
        return failure.set(work.restoring, "could not be written", "its rows about files");
    };
    return .{ .workers = workers, .put_back = put_back, .clock_ms = clock_ms };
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
    work.placed.* = true;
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
    return file_aside(work, name, .move, failure);
}

/// Another name, in the folder of what was there, for a file that stays
/// where it is until another takes its place.
fn file_keep_aside(
    work: *const Restore,
    name: []const u8,
    failure: *database_copy.Failure,
) error{ CopyFailed, OutOfMemory }!void {
    return file_aside(work, name, .link, failure);
}

/// The names tried for a file that goes aside, when its own is taken there.
/// What it bounds: the loop below. Why 100: a name is taken by a restore
/// that was stopped and begun again, or by a program that made a journal
/// beside a database half moved (`sqlite3`); each adds one.
const aside_names_max = 100;

fn file_aside(
    work: *const Restore,
    name: []const u8,
    how: enum { move, link },
    failure: *database_copy.Failure,
) error{ CopyFailed, OutOfMemory }!void {
    const replaced = try std.fs.path.join(work.arena, &.{ work.folder, work.replaced });
    posix.mkdir(replaced, 0o700) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return failure.set(replaced, "could not be made", @errorName(err)),
    };
    const from = try std.fs.path.joinZ(work.arena, &.{ work.folder, name });
    for (0..aside_names_max) |attempt| {
        // Its own name, or that with a number: nothing that is there is
        // written over, and nothing stops the restore for a name.
        const to = if (attempt == 0)
            try std.fs.path.joinZ(work.arena, &.{ replaced, name })
        else
            try std.fmt.allocPrintZ(work.arena, "{s}/{s}.{d}", .{ replaced, name, attempt + 1 });
        const result = switch (how) {
            .move => database_copy.rename_new(from, to),
            .link => posix.linkZ(from, to),
        };
        result catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return failure.set(from, "could not be moved aside", @errorName(err)),
        };
        return;
    }
    return failure.set(from, "could not be moved aside", "its name is taken a hundred times");
}

fn note_write(
    work: *const Restore,
    note_lock: posix.fd_t,
    failure: *database_copy.Failure,
) (Error || error{CopyFailed})!void {
    const note: data_folder.RestoreNote = .{
        .replaced = work.replaced,
        .source = std.fs.cwd().realpathAlloc(work.arena, work.file) catch work.file,
        .as = work.as,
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

/// `restore` with no `--as`: what each word means, and the command with
/// each. Nothing chooses for the operator, who alone knows which it is.
pub fn as_missing_write(w: std.io.AnyWriter, data: []const u8, file: []const u8) !void {
    if (App.uses_pack()) {
        try command_error.write(w, .restore_as_missing, "`restore` needs `--as=site` or " ++
            "`--as=trial`: only you know which this database is\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: put back as the site, it runs its crons and workers, and erases the " ++
            "files that are deleted. Put back as a trial, it runs no cron and no worker " ++
            "but the ones a start names, so it charges no card and sends no mail, and it " ++
            "never erases a file that the backup names\n" ++
            "  = help: when this database is the site from now on: `kissly restore --as=site " ++
            "--data={s} {s}`\n" ++
            "  = help: when it is a copy to look at, and the site runs on or may: `kissly " ++
            "restore --as=trial --data={s} {s}`, where --data is a folder of the trial's " ++
            "own\n", .{ data, file, data, file });
    } else {
        try command_error.write(w, .restore_as_missing, "`restore` needs `--as=site` or " ++
            "`--as=trial`: only you know which this database is\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: put back as the site, it runs its crons and workers. Put back as a " ++
            "trial, it runs no cron and no worker but the ones a start names, so it " ++
            "charges no card and sends no mail. The database keeps the word, and every " ++
            "start of a trial says that it is one\n" ++
            "  = help: when this database is the site from now on: `kissly restore --as=site " ++
            "--data={s} {s}`\n" ++
            "  = help: when it is a copy to look at, and the site runs on or may: `kissly " ++
            "restore --as=trial --data={s} {s}`, where --data is a folder of the trial's " ++
            "own\n", .{ data, file, data, file });
    }
}

fn file_refused(
    w: std.io.AnyWriter,
    data: []const u8,
    file: []const u8,
    as: RestoredAs,
) Error!bool {
    const stat = posix.fstatat(posix.AT.FDCWD, file, 0) catch |err| {
        const reason = switch (err) {
            error.AccessDenied => return file_forbidden(w, file),
            error.FileNotFound => "it is not there",
            else => @errorName(err),
        };
        try command_error.write(w, .backup_unread, "{s} cannot be restored from\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: {s}\n" ++
            "  = help: name the file `kissly backup` made\n", .{ file, reason });
        return true;
    };
    if (posix.S.ISDIR(stat.mode)) {
        try command_error.write(w, .backup_is_folder, "{s} is a folder, and a restore is " ++
            "from a file\n" ++
            "  = saved: nothing was changed\n" ++
            "  = help: name the database in it: `kissly restore --as={s} --data={s} {s}/" ++
            data_folder.database_name ++ "`\n", .{
            file, @tagName(as), data, std.mem.trimRight(u8, file, "/"),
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
        "  = help: name the file `kissly backup` made\n", .{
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
    const count = App.schema().migrations.len;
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
            "  = why: its table framework_migrations is not as a server wrote it, and a start " ++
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

    /// Nothing of a restore is left in the folder: no copy that waits,
    /// nothing of SQLite's beside the name it had, and no note.
    fn nothing_waits(env: *Env) !void {
        var dir = try std.fs.cwd().openDir(env.data, .{ .iterate = true });
        defer dir.close();

        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            errdefer std.debug.print("{s}\n", .{entry.name});
            try testing.expect(!std.mem.startsWith(u8, entry.name, data_folder.restored_name));
            try testing.expect(!std.mem.startsWith(u8, entry.name, data_folder.restoring_name));
            try testing.expect(!std.mem.eql(u8, entry.name, data_folder.restore_from_name));
        }
    }

    /// The restore's row of the database at `path`, read as a start
    /// reads it.
    fn restored(env: *Env, path: [:0]const u8) !storage_packs.Restored {
        _ = env;
        var failure: database_copy.Failure = .{};
        const raw = try database_copy.source_open(path, &failure);
        defer _ = c.sqlite3_close(raw);

        var stmt: ?*c.sqlite3_stmt = null;
        const sql = "SELECT at_ms, CASE WHEN put_back_as_at_ms = at_ms THEN put_back_as END, " ++
            "(SELECT count(*) FROM framework_pack_restored) FROM framework_pack_restored;";
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(raw, sql, -1, &stmt, null));
        defer _ = c.sqlite3_finalize(stmt);

        try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(stmt));
        try testing.expectEqual(1, c.sqlite3_column_int(stmt, 2));
        const word = c.sqlite3_column_text(stmt, 1) orelse {
            return .{ .at_ms = c.sqlite3_column_int64(stmt, 0), .as = null };
        };
        return .{
            .at_ms = c.sqlite3_column_int64(stmt, 0),
            .as = std.meta.stringToEnum(RestoredAs, std.mem.span(word)).?,
        };
    }

    fn lineage(env: *Env, path: [:0]const u8) !u128 {
        _ = env;
        var storage = try App.Storage.open_existing(path, App.schema());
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
    try env.tool("CREATE TABLE framework_pack_hours (hour, tag, looked); " ++
        "INSERT INTO framework_pack_hours VALUES (1, 2, 0);");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try env.expect_said("\n3 workers had not finished: charge_card 2, send_receipt 1 when the " ++
        "copy was made. None is run again: one may have done its work since, and a card would " ++
        "be charged twice. Look at what each was for\n");
    // A site of its own, whose tables are the project's and the server's.
    const db = try data_folder.database_path(env.arena(), env.data);
    try testing.expect(try env.lineage(db) != try env.lineage(env.file));
    var storage = try App.Storage.open_existing(db, App.schema());
    defer storage.deinit();

    try testing.expectEqual(null, storage.check());
    var failure: database_copy.Failure = .{};
    const raw = try database_copy.source_open(db, &failure);
    defer _ = c.sqlite3_close(raw);

    try testing.expectEqual(null, try database_copy.workers_read(env.arena(), raw));
    // The site it was made of may be there still, on the same bucket: its
    // files are not this one's to delete.
    var count: ?*c.sqlite3_stmt = null;
    const count_sql = "SELECT count(*) FROM framework_pack_hours;";
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(raw, count_sql, -1, &count, null));
    defer _ = c.sqlite3_finalize(count);

    try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(count));
    try testing.expectEqual(0, c.sqlite3_column_int(count, 0));
    // Nor are the files that the copy names its own alone: it knows when
    // it was put back, and as what.
    const restored = try env.restored(db);
    // This machine's clock, which may be set while the test runs.
    try testing.expect(@abs(restored.at_ms - std.time.milliTimestamp()) < std.time.ms_per_day);
    try testing.expectEqual(RestoredAs.site, restored.as.?);
    try env.expect_said("\nThis database is the site from now on (--as=site).\n");

    // SQLite's own copy, whose log is not beside it.
    env.said = .empty;
    try env.tool("DROP TABLE " ++ unfinished ++ ";");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try env.expect_said("\nevery worker had finished when the copy was made\n");
    env.said = .empty;
    try env.tool("UPDATE framework_log SET marker_op = 3;");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try env.expect_said("\nWhich workers had not finished when the copy was made is not known. " ++
        "None is run\n");
}

test "restore: the database is what the command said, whatever the backup said it was" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    const backup = try std.fs.path.joinZ(env.arena(), &.{ env.data, "..", "trial.db" });
    // A site's backup, as a trial.
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .trial);
    try testing.expectEqual(RestoredAs.trial, (try env.restored(db)).as.?);
    try env.expect_said("\nThis database is a trial (--as=trial): a copy to look at.\n");
    // What a trial does not run, by name.
    try env.expect_said("It runs no cron and no worker, so nothing it does reaches your " ++
        "payment or mail service:\n  crons (");
    if (App.uses_pack()) try env.expect_said("It never erases a file that the backup names");
    try testing.expect(std.mem.indexOf(u8, env.said.items, "the site from now on") == null);
    // Nor the site: its last line is no command for the site's port.
    try env.expect_said("\nTo look at the trial, in the project's folder, ");
    try env.expect_said(" start --address=127.0.0.1 --port=3001 --data=");
    try testing.expect(std.mem.indexOf(u8, env.said.items, "To run the site on it") == null);

    // The word goes where the database goes: a backup of a trial is one.
    try backup_command.backup(env.arena(), env.out(), env.out(), env.data, backup);
    try testing.expectEqual(RestoredAs.trial, (try env.restored(backup)).as.?);
    // And no further than the next restore: only the operator knows.
    env.said = .empty;
    try restore(env.arena(), env.out(), env.out(), env.data, backup, .site);
    try testing.expectEqual(RestoredAs.site, (try env.restored(db)).as.?);
    try env.expect_said("\nThis database is the site from now on (--as=site).\n");
    try testing.expect(std.mem.indexOf(u8, env.said.items, "This database is a trial") == null);
    // Whoever took the wrong file from the backups is told which it was.
    try env.expect_said("\nThe backup is a trial's: of a database that was put back with " ++
        "--as=trial. If you meant the site's backup, this is not it: put that one back.\n");
    env.said = .empty;
    try restore(env.arena(), env.out(), env.out(), env.data, backup, .trial);
    try testing.expect(std.mem.indexOf(u8, env.said.items, "The backup is a trial's") == null);
    try testing.expectEqual(RestoredAs.trial, (try env.restored(db)).as.?);
    // The backup is read and not written: it says what it said.
    try testing.expectEqual(RestoredAs.trial, (try env.restored(backup)).as.?);
}

test "restore: a backup of a build that did not ask is given the word all the same" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    // A site that was put back by that build, as its backup has it.
    try env.tool("CREATE TABLE framework_pack_restored (" ++
        "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0)); " ++
        "INSERT INTO framework_pack_restored (id, at_ms) VALUES (1, 5);");
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .trial);
    const db = try data_folder.database_path(env.arena(), env.data);
    const restored = try env.restored(db);
    try testing.expectEqual(RestoredAs.trial, restored.as.?);
    try testing.expect(restored.at_ms > 5);
}

test "restore: a restore by a build that did not ask leaves no word, whatever was there" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    const backup = try std.fs.path.joinZ(env.arena(), &.{ env.data, "..", "site.db" });
    try backup_command.backup(env.arena(), env.out(), env.out(), env.data, backup);
    try testing.expectEqual(RestoredAs.site, (try env.restored(backup)).as.?);
    // What that build's restore writes: the time, and nothing else.
    {
        var raw: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(backup, &raw));
        defer _ = c.sqlite3_close(raw);

        const older = "UPDATE framework_pack_restored SET at_ms = at_ms + 1;";
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, older, null, null, null));
    }
    try testing.expectEqual(null, (try env.restored(backup)).as);
    try testing.expectEqual(null, try database_copy.put_back_as_read(env.arena(), backup));
    // And this build's next restore says of it what it was taken for.
    env.said = .empty;
    try restore(env.arena(), env.out(), env.out(), env.data, backup, .site);
    try testing.expectEqual(RestoredAs.site, (try env.restored(db)).as.?);
    try env.expect_said("\nThe backup is of a database that an older version had put back, " ++
        "which did not ask what it was: it was taken for a trial.\n");
}

/// What a start reads of the database at `path`, and what it then runs
/// with no `--run` (`start_runs.zig`).
fn start_reads(path: [:0]const u8) !start_runs.Read {
    var storage = try App.Storage.open_existing(path, App.schema());
    defer storage.deinit();

    const restored = try storage_packs.restored_strict(&storage);
    return start_runs.read(null, start_runs.Word.of(restored));
}

/// `sql` run on the database at `path` by another program.
fn raw_exec(path: [:0]const u8, sql: [*:0]const u8) !void {
    var raw: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path, &raw));
    defer _ = c.sqlite3_close(raw);

    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, sql, null, null, null));
}

test "restore: what a start runs: all for a site, none for a trial or no word, or refused" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    // Never put back: no table, and with the table of a project that
    // keeps files, no row.
    try testing.expect(!(try start_reads(db)).runs.trial);
    try raw_exec(db, "CREATE TABLE framework_pack_restored (" ++
        "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0), " ++
        "put_back_as TEXT, put_back_as_at_ms INTEGER);");
    try testing.expect(!(try start_reads(db)).runs.trial);
    try raw_exec(db, "DROP TABLE framework_pack_restored;");

    // Put back as the site: everything. As a trial: nothing.
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try testing.expect(!(try start_reads(db)).runs.trial);
    try testing.expect(start_runs.read("x", .site).refused == .on_site);
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .trial);
    const trial = try start_reads(db);
    try testing.expect(trial.runs.trial);
    var operations = App.operations();
    while (operations.next()) |operation| {
        try testing.expect(!trial.runs.has(operation));
    }

    // A word whose time is not its restore's (a build that did not ask
    // put it back since): no word, and nothing runs.
    try raw_exec(db, "UPDATE framework_pack_restored SET put_back_as = 'site', " ++
        "put_back_as_at_ms = at_ms;");
    try testing.expect(!(try start_reads(db)).runs.trial);
    try raw_exec(db, "UPDATE framework_pack_restored SET at_ms = at_ms + 1;");
    try testing.expect((try start_reads(db)).runs.trial);

    // The table of a build before the word: a row, and no word.
    try raw_exec(db, "DROP TABLE framework_pack_restored; " ++
        "CREATE TABLE framework_pack_restored (" ++
        "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0)); " ++
        "INSERT INTO framework_pack_restored (id, at_ms) VALUES (1, 5);");
    try testing.expect((try start_reads(db)).runs.trial);
    // And with no row in it, never put back.
    try raw_exec(db, "DELETE FROM framework_pack_restored;");
    try testing.expect(!(try start_reads(db)).runs.trial);

    // A table that cannot be read: the start is refused, and nothing is
    // taken for a site. Its word's column is there and its time's is not;
    // or it is no table of this shape at all.
    try raw_exec(db, "DROP TABLE framework_pack_restored; " ++
        "CREATE TABLE framework_pack_restored (id INTEGER, put_back_as TEXT);");
    try testing.expectError(error.Unread, start_reads(db));
    try raw_exec(db, "DROP TABLE framework_pack_restored; " ++
        "CREATE TABLE framework_pack_restored (other TEXT);");
    try testing.expectError(error.Unread, start_reads(db));
    // A view of that name is read as the table would be: here, a trial.
    try raw_exec(db, "DROP TABLE framework_pack_restored; " ++
        "CREATE VIEW framework_pack_restored AS SELECT 1 AS id, 7 AS at_ms, " ++
        "'trial' AS put_back_as, 7 AS put_back_as_at_ms;");
    try testing.expect((try start_reads(db)).runs.trial);
}

test "restore: the copy of a stopped one is ended with its word, and begun again with another" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    const stopped = try data_folder.file_path(env.arena(), env.data, data_folder.restored_name);
    for ([_]RestoredAs{ .site, .trial }) |begun| {
        const other: RestoredAs = if (begun == .site) .trial else .site;
        // Stopped when the copy had its name `.restored`, and what was
        // there was moved aside: the database's name is free.
        try restore(env.arena(), env.out(), env.out(), env.data, env.file, begun);
        try std.fs.cwd().rename(db, stopped);
        const before = try env.restored(stopped);
        try testing.expectEqual(begun, before.as.?);
        // What a start reads, to name the command whole.
        try testing.expectEqual(begun, (try database_copy.put_back_as_read(
            env.arena(),
            stopped,
        )).?);

        // Its own word ends it, and nothing in the copy is written again.
        env.said = .empty;
        try restore(env.arena(), env.out(), env.out(), env.data, stopped, begun);
        try testing.expectEqual(before, try env.restored(db));
        try env.expect_said(switch (begun) {
            .site => "\nThis database is the site from now on (--as=site).\n",
            .trial => "\nThis database is a trial (--as=trial): a copy to look at.\n",
        });
        try env.nothing_waits();

        // The other word is the database's word: the copy is made again
        // of itself, and told.
        try std.fs.cwd().rename(db, stopped);
        env.said = .empty;
        try restore(env.arena(), env.out(), env.out(), env.data, stopped, other);
        try testing.expectEqual(other, (try env.restored(db)).as.?);
        try env.expect_said(switch (other) {
            .site => "\nThis database is the site from now on (--as=site).\n",
            .trial => "\nThis database is a trial (--as=trial): a copy to look at.\n",
        });
        try env.expect_said("\nWorkers that had not finished when the copy was made are not " ++
            "run\n");
        try env.nothing_waits();
    }

    // A copy that a build before the word left there says nothing: either
    // word ends it, as the start's text has it.
    for ([_]RestoredAs{ .site, .trial }) |as| {
        try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
        try std.fs.cwd().rename(db, stopped);
        {
            var raw: ?*c.sqlite3 = null;
            try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(stopped, &raw));
            defer _ = c.sqlite3_close(raw);

            const forget = "UPDATE framework_pack_restored SET put_back_as = NULL;";
            try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, forget, null, null, null));
        }
        try testing.expectEqual(null, try database_copy.put_back_as_read(env.arena(), stopped));
        try restore(env.arena(), env.out(), env.out(), env.data, stopped, as);
        try testing.expectEqual(as, (try env.restored(db)).as.?);
        try env.nothing_waits();
    }
}

test "restore: begun again from another backup, the copy that waited is kept beside" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    const stopped = try data_folder.file_path(env.arena(), env.data, data_folder.restored_name);
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try std.fs.cwd().rename(db, stopped);
    // Twice: the name it is kept under is taken the second time.
    for ([_]RestoredAs{ .trial, .site }) |as| {
        try restore(env.arena(), env.out(), env.out(), env.data, env.file, as);
        try testing.expectEqual(as, (try env.restored(db)).as.?);
        try env.nothing_waits();
        try std.fs.cwd().rename(db, stopped);
    }
    var kept: u32 = 0;
    var dir = try std.fs.cwd().openDir(env.data, .{ .iterate = true });
    defer dir.close();

    var walker = try dir.walk(testing.allocator);
    defer walker.deinit();

    while (try walker.next()) |entry| {
        if (std.mem.startsWith(u8, entry.basename, data_folder.restored_name)) kept += 1;
    }
    // The one that waits now, and the two it took the place of.
    try testing.expectEqual(3, kept);
}

test "restore: its time is the newest file's when this machine's clock is behind it" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    // A file that the site added a day after what this machine's clock
    // says now.
    const ahead_ms = std.time.milliTimestamp() + std.time.ms_per_day;
    const object: pack_name.Object = .{
        .kind = .private,
        .time_ms = ahead_ms,
        .random = 7,
        .size = 1,
        .extension = .pdf,
    };
    var key_buffer: [pack_name.key_size_max]u8 = undefined;
    const key = object.key_write(&key_buffer);
    try env.tool(try std.fmt.allocPrintZ(env.arena(), "CREATE TABLE IF NOT EXISTS " ++
        "framework_packs (file TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID; " ++
        "INSERT INTO framework_packs (file) VALUES ('{s}');", .{key}));
    for ([_]RestoredAs{ .trial, .site }) |as| {
        env.said = .empty;
        try restore(env.arena(), env.out(), env.out(), env.data, env.file, as);
        const db = try data_folder.database_path(env.arena(), env.data);
        try testing.expectEqual(ahead_ms, (try env.restored(db)).at_ms);
        try env.expect_said("\nThis machine's clock is behind the newest file the backup names.");
    }
    // A name that is not one of ours: nothing says how old its file is.
    try env.tool("INSERT INTO framework_packs (file) VALUES ('a.pdf');");
    env.said = .empty;
    const refused = restore(env.arena(), env.out(), env.out(), env.data, env.file, .trial);
    try testing.expectError(error.Refused, refused);
    try env.expect_said("could not be written: its rows about files\n");
}

test "restore: a second one into the folder is refused while the first holds it" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const db = try data_folder.database_path(env.arena(), env.data);
    const before = (try std.fs.cwd().statFile(db)).inode;
    // As another restore holds it from its first step to its last.
    const held = try posix.open(env.data, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try posix.flock(held, posix.LOCK.EX | posix.LOCK.NB);
    for ([_]RestoredAs{ .site, .trial }) |as| {
        env.said = .empty;
        const refused = restore(env.arena(), env.out(), env.out(), env.data, env.file, as);
        try testing.expectError(error.Refused, refused);
        try env.expect_said("error[restore_running]: a restore is putting a backup into ");
        // Nothing of its own is left, and the database is the one it was.
        try env.nothing_waits();
        try testing.expectEqual(before, (try std.fs.cwd().statFile(db)).inode);
    }
    posix.close(held);
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
    try testing.expect(before != (try std.fs.cwd().statFile(db)).inode);
}

test "restore: what fails after the copy has its name does not say that nothing was changed" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    var placed = false;
    const work: Restore = .{
        .arena = env.arena(),
        .errors = env.out(),
        .folder = env.data,
        .file = env.file,
        .db = try data_folder.database_path(env.arena(), env.data),
        .note_path = "",
        .restoring = "",
        .restored = try data_folder.file_path(env.arena(), env.data, data_folder.restored_name),
        .replaced = "",
        .as = .site,
        .placed = &placed,
    };
    var failure: database_copy.Failure = .{};
    failure.set(env.data, "could not be synced", "InputOutput") catch {};
    try testing.expectEqual(error.Refused, work.failed(&failure));
    try env.expect_said("\n  = saved: nothing was changed\n");
    // The last sync of the folder, after the rename.
    env.said = .empty;
    placed = true;
    try testing.expectEqual(error.Refused, work.failed(&failure));
    try env.expect_said("error[restore_stopped]: the database is in its place, and the folder " ++
        "could not be synced after it\n");
    try testing.expect(std.mem.indexOf(u8, env.said.items, "nothing was changed") == null);
    // A name that is taken where a file goes aside stops nothing, and
    // nothing there is written over: a journal that `sqlite3` made beside
    // a database half moved, or the copy of a restore begun a third time.
    placed = false;
    const aside: Restore = .{
        .arena = work.arena,
        .errors = work.errors,
        .folder = work.folder,
        .file = work.file,
        .db = work.db,
        .note_path = "",
        .restoring = "",
        .restored = work.restored,
        .replaced = "site.db.replaced-1",
        .as = .site,
        .placed = &placed,
    };
    var data = try std.fs.cwd().openDir(env.data, .{});
    defer data.close();

    for ([_][]const u8{ "first", "second", "third" }) |text| {
        try data.writeFile(.{ .sub_path = "site.db-wal", .data = text });
        try file_move_aside(&aside, "site.db-wal", &failure);
        try testing.expectError(error.FileNotFound, data.access("site.db-wal", .{}));
    }
    try data.writeFile(.{ .sub_path = "site.db.restored", .data = "kept" });
    try file_keep_aside(&aside, "site.db.restored", &failure);
    try file_keep_aside(&aside, "site.db.restored", &failure);
    var read: [8]u8 = undefined;
    inline for (.{
        .{ "site.db-wal", "first" },       .{ "site.db-wal.2", "second" },
        .{ "site.db-wal.3", "third" },     .{ "site.db.restored", "kept" },
        .{ "site.db.restored.2", "kept" },
    }) |pair| {
        const path = "site.db.replaced-1/" ++ pair[0];
        try testing.expectEqualStrings(pair[1], try data.readFile(path, &read));
    }
    try data.deleteFile("site.db.restored");
    try data.deleteTree("site.db.replaced-1");

    // A copy that waits says which word ends it.
    env.said = .empty;
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .trial);
    try std.fs.cwd().rename(work.db, work.restored);
    env.said = .empty;
    try testing.expectEqual(error.Refused, work.failed(&failure));
    try env.expect_said(try std.fmt.allocPrint(env.arena(), "  = help: when that is cured, end " ++
        "the one that waits: `kissly restore --as=trial --data={s} {s}`\n", .{
        env.data, work.restored,
    }));
}

test "restore: with no word, what each means is said, and the command with each" {
    const project_names = @import("project_names.zig");
    var said: std.ArrayListUnmanaged(u8) = .empty;
    defer said.deinit(testing.allocator);

    try as_missing_write(said.writer(testing.allocator).any(), "/var/lib/shop", "/b/shop.db");
    try testing.expectEqualStrings("error[restore_as_missing]: `restore` needs `--as=site` or " ++
        "`--as=trial`: only you know which this database is\n" ++
        "  = saved: nothing was changed\n" ++
        (if (project_names.compiled.uses_pack)
            "  = why: put back as the site, it runs its crons and workers, and erases the " ++
                "files that are deleted. Put back as a trial, it runs no cron and no worker " ++
                "but the ones a start names, so it charges no card and sends no mail, and it " ++
                "never erases a file that the backup names\n"
        else
            "  = why: put back as the site, it runs its crons and workers. Put back as a " ++
                "trial, it runs no cron and no worker but the ones a start names, so it " ++
                "charges no card and sends no mail. The database keeps the word, and every " ++
                "start of a trial says that it is one\n") ++
        "  = help: when this database is the site from now on: `kissly restore --as=site " ++
        "--data=/var/lib/shop /b/shop.db`\n" ++
        "  = help: when it is a copy to look at, and the site runs on or may: `kissly restore " ++
        "--as=trial --data=/var/lib/shop /b/shop.db`, where --data is a folder of the trial's " ++
        "own\n", said.items);
}

test "restore: a database of a newer build, of another program, of no migrations, and damaged" {
    const cases = [_]struct { sql: [*:0]const u8, words: []const u8 }{
        .{
            .sql = "INSERT INTO framework_migrations SELECT max(number) + 1, '9000_later.sql', " ++
                "zeroblob(32), 0 FROM framework_migrations;",
            .words = " (9000_later.sql), and the build has ",
        },
        .{
            .sql = "DROP TABLE framework_log;",
            .words = " is not a database of a site: it was not made by `kissly create`\n",
        },
        .{
            .sql = "UPDATE framework_migrations SET number = -1;",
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
        const refused = restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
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
    try restore(env.arena(), env.out(), env.out(), env.data, env.file, .site);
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
    try testing.expect(try file_refused(env.out(), env.data, env.file, .site));
    try env.expect_said(words);

    // The folder it is in is closed.
    const folder = try std.fs.path.joinZ(env.arena(), &.{ env.data, "home" });
    try posix.mkdir(folder, 0);
    defer posix.rmdir(folder) catch {};

    env.said = .empty;
    const inside = try std.fs.path.join(env.arena(), &.{ folder, "last.db" });
    try testing.expect(try file_refused(env.out(), env.data, inside, .trial));
    try env.expect_said("may not read ");
}
