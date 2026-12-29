//! What a server does once its database's files are not the ones it holds
//! open any more (`dte/database_files.zig`): it answers nothing, and
//! writes the database out of the open files into a new one in the data
//! folder, before it ends and they are gone. The next start is refused
//! until a restore has put that file in its place (`data_folder.zig`,
//! `unsettled_find`).
//!
//! A server that cannot write it stays: it has the only copy. It says why,
//! and tries again until somebody makes room. TigerBeetle has no such
//! case: its data file is one, and a replica that loses it is healed by
//! the others.
//!
//! What still loses saves is said in `docs/internal/decision-database.md`,
//! "A server that lost its files".

const std = @import("std");
const start_error = @import("dte/start_error.zig");
const assert = std.debug.assert;
const posix = std.posix;

const data_folder = @import("data_folder.zig");
const database_copy = @import("dte/database_copy.zig");
const database_files = @import("dte/database_files.zig");
const disk = @import("dte/disk.zig");
const migrations = @import("dte/migrations.zig");
const c = @import("dte/sqlite.zig").c;

/// The wait between two tries. What it bounds: how often a disk without
/// room is asked, and how long a server waits once there is some. A try
/// that finds no room writes nothing.
const try_interval_ns = 2 * std.time.ns_per_s;
/// Why a try failed is said the first time, when it changes, and after
/// this many more: once a minute.
const tries_silent_max = 30;

pub const Options = struct {
    /// The server's connection: SQLite reads the open files with it,
    /// whatever became of their names.
    connection: *c.sqlite3,
    data: []const u8,
    /// Null for a database that is there to be thrown away
    /// (`--development`): no copy is made.
    workers: ?database_copy.Workers,
    trouble: database_files.Trouble,
    /// The signal that asks the server to end, 0 for none.
    signal: *const std.atomic.Value(u8),
};

/// Say what happened, and write out what was saved. Returns when the
/// server may end: with the copy on the disk, or when there is none to
/// make. The caller has closed every connection, the sidecars with them.
pub fn run(arena: std.mem.Allocator, w: std.io.AnyWriter, options: *const Options) void {
    const folder = data_folder.folder_name(options.data);
    const trouble = options.trouble;
    const file = lost_file(arena, folder, trouble.file) catch data_folder.database_name;
    // SQLite makes the -shm again from the -wal: a start is enough.
    const index_only = trouble.file == .shm and trouble.what == .smaller;
    if (options.workers == null or index_only) {
        start_error.write(w, .database_lost, "{s} {s} while the server ran on it, so the server " ++
            "stopped\n" ++
            "  = saved: {s}\n" ++
            "  = help: start it again\n", .{
            file,
            what_happened(trouble.what),
            if (index_only) "every save is in the other files" else "nothing is kept of " ++
                "development data",
        }) catch {};
        return;
    }
    if (trouble.what == .smaller) return overwritten_leave(arena, w, folder, file);
    w.print("warning: {s} {s} while the server ran on it. The server answers nothing more, and " ++
        "writes every save to a new file in {s}. Do not kill it: it has the only copy\n", .{
        file, what_happened(trouble.what), folder,
    }) catch {};
    const workers = &options.workers.?;
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = rescue_until_done(w, options, folder, &path_buffer);
    rescued_write(w, folder, file, trouble.what, path, workers) catch {};
}

/// Try until the copy is on the disk; its path. Not given up: that would
/// lose what this process holds, and it has no port and no processor time
/// meanwhile. Whoever wants it to end kills it, and the file it leaves
/// says so (`data_folder.zig`, `rescue_stopped`).
fn rescue_until_done(
    w: std.io.AnyWriter,
    options: *const Options,
    folder: []const u8,
    path_buffer: *[std.fs.max_path_bytes]u8,
) []const u8 {
    // It was the handlers' connection, whose SQL is held to rules
    // (`dte/authorizer.zig`). None of theirs runs any more.
    const code = c.sqlite3_set_authorizer(options.connection, null, null);
    assert(code == c.SQLITE_OK);
    var failure: database_copy.Failure = .{};
    var failure_said: database_copy.Failure = .{};
    // Kept, and with it its lock, from one try to the next.
    var target: ?database_copy.Unfinished = null;
    var rescuing_buffer: [std.fs.max_path_bytes]u8 = undefined;
    var tries_silent: u32 = tries_silent_max;
    var signal_answered = false;
    while (true) {
        if (rescue_try(
            options,
            folder,
            &target,
            &rescuing_buffer,
            path_buffer,
            &failure,
        )) |path| return path else |_| {}
        const asked = options.signal.load(.acquire) != 0 and !signal_answered;
        const changed = !std.mem.eql(u8, failure.path_slice(), failure_said.path_slice()) or
            !std.mem.eql(u8, failure.said(), failure_said.said());
        if (asked or changed or tries_silent >= tries_silent_max) {
            failed_write(w, folder, &failure, asked) catch {};
            failure_said = failure;
            tries_silent = 0;
        } else tries_silent += 1;
        if (asked) signal_answered = true;
        std.time.sleep(try_interval_ns);
    }
}

fn rescue_try(
    options: *const Options,
    folder: []const u8,
    target: *?database_copy.Unfinished,
    rescuing_buffer: *[std.fs.max_path_bytes]u8,
    path_buffer: *[std.fs.max_path_bytes]u8,
    failure: *database_copy.Failure,
) error{CopyFailed}![]const u8 {
    // It may have gone with the files, or be another one now.
    const folder_made = if (posix.mkdir(folder, 0o700)) |_| true else |err| switch (err) {
        error.PathAlreadyExists => false,
        else => return failure.set(folder, "could not be made", @errorName(err)),
    };
    if (target.*) |*kept| if (!kept.begin_again()) {
        kept.close();
        target.* = null;
    };
    if (target.* == null) {
        const path = std.fmt.bufPrintZ(rescuing_buffer, "{s}/" ++ data_folder.rescuing_name, .{
            folder,
        }) catch return failure.set(folder, "could not be written to", "its name is too long");
        target.* = try database_copy.Unfinished.begin(path, failure);
    }
    const unfinished = &target.*.?;
    errdefer unfinished.cut();

    try room_check(options.connection, folder, failure);
    try database_copy.copy(options.connection, "the open database", unfinished, failure);
    try database_copy.workers_write(unfinished, &options.workers.?, failure);
    var time_buffer: [19]u8 = undefined;
    const path = std.fmt.bufPrintZ(path_buffer, "{s}/" ++ data_folder.rescued_prefix ++ "{s}", .{
        folder, database_copy.time_name(@max(0, std.time.milliTimestamp()), &time_buffer),
    }) catch return failure.set(folder, "could not be written to", "its name is too long");
    try unfinished.finish(path, failure);
    if (folder_made) {
        const parent = std.fs.path.dirname(folder) orelse ".";
        database_copy.folder_sync(parent) catch |err| {
            return failure.set(parent, "could not be synced", @errorName(err));
        };
    }
    return path;
}

/// Asked first, so that a try without room does not fill the disk for the
/// other programs on it. The room that is kept free for this
/// (`disk.free_min`) is taken.
fn room_check(
    connection: *c.sqlite3,
    folder: []const u8,
    failure: *database_copy.Failure,
) error{CopyFailed}!void {
    const size = database_copy.size_of(connection) orelse return;
    const free = disk.free_bytes_at(folder) orelse return;
    if (free >= size) return;
    var buffer: [128]u8 = undefined;
    return failure.set(folder, "has no room", std.fmt.bufPrint(
        &buffer,
        "{d} MB are needed, and {d} MB are free",
        .{ size / disk.mb + 1, free / disk.mb },
    ) catch unreachable);
}

/// The database itself was cut or written over: nothing whole is left of
/// it. The next start must not run on what it is now.
fn overwritten_leave(
    arena: std.mem.Allocator,
    w: std.io.AnyWriter,
    folder: []const u8,
    file: []const u8,
) void {
    start_error.write(w, .database_lost, "{s} {s} while the server ran on it, so the server " ++
        "stopped\n" ++
        "  = saved: nobody has what was in it, so no copy was made\n" ++
        "  = why: another program put its bytes into the file, or cut it\n" ++
        "  = help: {}\n", .{
        file, what_happened(.smaller), migrations.Restore{ .folder = folder },
    }) catch {};
    overwritten_note(arena, folder) catch |err| {
        w.print("warning: {s}/" ++ data_folder.overwritten_name ++ " could not be made ({s}): " ++
            "it keeps a start from running on that file. Do not start the site on it\n", .{
            folder, @errorName(err),
        }) catch {};
    };
}

fn overwritten_note(arena: std.mem.Allocator, folder: []const u8) !void {
    const path = try data_folder.file_path(arena, folder, data_folder.overwritten_name);
    const file = try std.fs.cwd().createFile(path, .{ .mode = 0o600, .truncate = false });
    file.close();
    try database_copy.folder_sync(folder);
}

fn failed_write(
    w: std.io.AnyWriter,
    folder: []const u8,
    failure: *const database_copy.Failure,
    asked: bool,
) !void {
    try start_error.write(w, .rescue_failed, "what was saved could not be written to a new " ++
        "file\n" ++
        "  = saved: this server has the only copy of it, and the database is gone\n" ++
        "  = cause: {}\n" ++
        "  = why: {s}\n" ++
        "  = help: make {s} a folder it can write in, with room. It tries every {d} seconds, " ++
        "and ends when the copy is made\n", .{
        failure,
        if (asked)
            "it does not end now, as it was asked to: killing it (kill -9) loses the saves"
        else
            "killing it (kill -9) loses the saves",
        folder,
        @divExact(try_interval_ns, std.time.ns_per_s),
    });
}

fn rescued_write(
    w: std.io.AnyWriter,
    folder: []const u8,
    file: []const u8,
    what: database_files.Trouble.What,
    path: []const u8,
    workers: *const database_copy.Workers,
) !void {
    try start_error.write(w, .database_lost, "{s} {s} while the server ran on it, so the server " ++
        "stopped\n" ++
        "  --> {s}\n" ++
        "  = saved: every save it answered is in the file above ({})\n" ++
        "  = why: what it saved from then on would have been in no file\n" ++
        "  = help: put it in its place, then start again: `kissly restore --as=<site|trial> " ++
        "--data={s} " ++
        "{s}` (`site` when this database is the site from now on, `trial` for a copy to look " ++
        "at)\n", .{
        file, what_happened(what), path, workers, folder, path,
    });
}

fn what_happened(what: database_files.Trouble.What) []const u8 {
    return switch (what) {
        .gone => "was deleted or moved",
        .replaced => "was replaced by another file",
        .smaller => "was written over or cut",
    };
}

fn lost_file(
    arena: std.mem.Allocator,
    folder: []const u8,
    file: database_files.File,
) ![]const u8 {
    const db = try data_folder.database_path(arena, folder);
    return std.mem.concat(arena, u8, &.{ db, file.suffix() });
}

const testing = std.testing;

test "rescue: the workers that had not finished are in the copy and said, and its owner's alone" {
    const create_command = @import("create_command.zig");
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(arena, ".");
    const data = try std.fs.path.join(arena, &.{ root, "shop" });
    var said = std.ArrayListUnmanaged(u8).empty;
    const writer = said.writer(arena);
    try create_command.create(arena, writer.any(), writer.any(), data);
    var db: ?*c.sqlite3 = null;
    const db_path = try data_folder.database_path(arena, data);
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(db_path, &db));
    defer _ = c.sqlite3_close(db);

    said = .empty;
    const signal = std.atomic.Value(u8).init(0);
    run(arena, writer.any(), &.{
        .connection = db.?,
        .data = data,
        .workers = .{ .kinds = &.{.{ .name = "charge_card", .count = 2 }} },
        .trouble = .{ .file = .database, .what = .gone },
        .signal = &signal,
    });
    const words = "every save it answered is in the file above (2 workers had not finished: " ++
        "charge_card 2)\n";
    try testing.expect(std.ascii.indexOfIgnoreCase(said.items, words) != null);

    const begin = std.mem.indexOf(u8, said.items, "  --> ").? + "  --> ".len;
    const path = try arena.dupeZ(u8, std.mem.sliceTo(said.items[begin..], '\n'));
    var failure: database_copy.Failure = .{};
    const copy = try database_copy.source_open(path, &failure);
    defer _ = c.sqlite3_close(copy);

    const workers = (try database_copy.workers_read(arena, copy)).?;
    try testing.expectEqual(@as(u32, 2), workers.total());
    try testing.expectEqualStrings("charge_card", workers.kinds[0].name);
    const stat = try posix.fstatat(posix.AT.FDCWD, path, 0);
    try testing.expectEqual(@as(posix.mode_t, 0o600), stat.mode & 0o777);
}
