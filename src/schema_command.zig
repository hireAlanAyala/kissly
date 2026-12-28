//! `tiger-web schema --data=<folder> reset`: delete a development database,
//! so that `dev` or `create` makes a new one from `schema.sql`.
//!
//! The one command on a database's tables. Bringing them to the
//! project's migrations is `start`'s, and only its
//! (`framework/migrations.zig`).
//!
//! What goes, in this order: what the database holds (it is cut to
//! nothing), the folder of packed files, the write-ahead log, SQLite's
//! own two files, the database.
//! Cut first, so that one stopped after any of the steps leaves no
//! database that half works: an empty one is refused by a start, and the
//! command can be given again.
//!
//! What stays: the failure record and logs a start set aside. They are
//! evidence of what went wrong, and do not say what a database holds.
//!
//! What is refused: a file that is not a database, and one that is not
//! there. The name is typed by hand and what is deleted does not come
//! back, so it is read before anything beside it is made or cut.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const data_folder = @import("data_folder.zig");
const database_lock = @import("framework/database_lock.zig");
const pack_start = @import("pack_start.zig");
const wal_suffix = @import("framework/wal.zig").file_suffix;

pub const Error = error{ Refused, OutOfMemory } || std.io.AnyWriter.Error;

/// What every SQLite database file begins with
/// (https://www.sqlite.org/fileformat.html, "Magic Header String").
pub const sqlite_header = "SQLite format 3\x00";
comptime {
    assert(sqlite_header.len == 16);
}

/// Reset the database of the folder `data`, and say on `out` what was
/// done, or on `errors` why nothing was.
pub fn reset(
    arena: std.mem.Allocator,
    out: std.io.AnyWriter,
    errors: std.io.AnyWriter,
    data: []const u8,
) Error!void {
    if (data.len == 0) {
        try errors.writeAll("error: --data is empty: name the folder the server was started on\n");
        return error.Refused;
    }
    const db = try data_folder.database_path(arena, data);
    if (std.posix.fstatat(std.posix.AT.FDCWD, db, std.posix.AT.SYMLINK_NOFOLLOW)) |stat| {
        if (std.posix.S.ISLNK(stat.mode)) {
            try errors.print("error: {s} is a link to another file, so nothing was deleted\n" ++
                folder_help, .{db});
            return error.Refused;
        }
        if (!std.posix.S.ISREG(stat.mode)) return not_database_write(errors, db);
    } else |err| switch (err) {
        error.FileNotFound => {
            try errors.print("error: there is no database {s}, so nothing was deleted\n" ++
                folder_help, .{db});
            return error.Refused;
        },
        else => {}, // Said by `acquire`.
    }
    // The lock a server holds. Nothing is made for it.
    const lock = database_lock.acquire(db, .existing) catch |err| {
        try database_lock.refusal_write(errors, err, db);
        return error.Refused;
    };
    defer std.posix.close(lock);

    // An empty file is a reset that was stopped.
    var header: [sqlite_header.len]u8 = undefined;
    const header_len = std.posix.pread(lock, &header, 0) catch |err| {
        try errors.print("error: {s} cannot be read: {}. Nothing was deleted\n", .{ db, err });
        return error.Refused;
    };
    if (header_len > 0 and !std.mem.eql(u8, header[0..header_len], sqlite_header)) {
        return not_database_write(errors, db);
    }
    std.posix.ftruncate(lock, 0) catch |err| {
        try errors.print("error: {s} could not be cut: {}. Nothing was deleted\n", .{ db, err });
        return error.Refused;
    };
    // The files people added in development. The key that signed their names
    // is in the database, so without it none of them has a name.
    const packs = try std.mem.concat(arena, u8, &.{ db, pack_start.folder_suffix });
    if (std.fs.cwd().statFile(packs)) |_| {
        std.fs.cwd().deleteTree(packs) catch |err| {
            try half_done_write(errors, data, db, packs, err);
            return error.Refused;
        };
        try out.print("deleted {s}\n", .{packs});
    } else |_| {} // There is none, or the database's own turn says why.
    for ([_][]const u8{ wal_suffix, "-wal", "-shm", "" }) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        std.fs.cwd().deleteFile(path) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => {
                try half_done_write(errors, data, db, path, err);
                return error.Refused;
            },
        };
        try out.print("deleted {s}\n", .{path});
    }
    try out.print("`tiger-web create {s}` makes a new database, and so does " ++
        "`tiger-web dev`: one that waits, when a file of the project is saved. " ++
        "The failure record ({s}.failures) and logs set aside are kept\n", .{
        data_folder.folder_name(data), db,
    });
}

/// A file that could not be deleted, once the database was cut to nothing:
/// said first, as "could not be deleted" alone reads as if the rows were
/// still there.
fn half_done_write(
    errors: std.io.AnyWriter,
    data: []const u8,
    db: []const u8,
    path: []const u8,
    err: anyerror,
) Error!void {
    assert(path.len > db.len or std.mem.eql(u8, path, db));
    try errors.print(
        "error: the database {s} is emptied, and one of its files could not be deleted\n" ++
            " --> {s}\n" ++
            "  = saved: nothing: every row of the database is gone\n" ++
            "  = cause: {s}\n" ++
            "  = help: make {s} a folder this user may delete files in, then end the reset: " ++
            "`tiger-web schema --data={s} reset`\n",
        .{ db, path, @errorName(err), data_folder.folder_name(data), data },
    );
}

const folder_help = "  = help: give the folder the server was started on (`.` for dev's): " ++
    "`tiger-web schema --data=<folder> reset`\n";

fn not_database_write(errors: std.io.AnyWriter, db: []const u8) Error {
    errors.print(
        "error: {s} is not a database, so it was not deleted\n" ++
            "  = why: a reset deletes the file it is given, and this one does not begin as " ++
            "an SQLite database does\n" ++ folder_help,
        .{db},
    ) catch |err| return err;
    return error.Refused;
}

test "schema reset: refused while a server holds the lock, then deletes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    const db = try std.fs.path.join(arena, &.{ dir, "tiger_web.db" });
    const kept = [_][]const u8{ "tiger_web.db.failures", "tiger_web.db.wal.aside-1" };
    const files = [_][]const u8{
        "tiger_web.db", "tiger_web.db-wal", "tiger_web.db-shm", "tiger_web.db.wal",
    };
    const database = sqlite_header ++ "the pages";
    for (files ++ kept) |name| try tmp.dir.writeFile(.{ .sub_path = name, .data = database });
    try tmp.dir.makeDir("tiger_web.db.packs");
    try tmp.dir.writeFile(.{ .sub_path = "tiger_web.db.packs/photo", .data = "a picture" });

    var said = std.ArrayList(u8).init(arena);
    const server = try database_lock.acquire(try arena.dupeZ(u8, db), .existing);
    var refused = std.ArrayList(u8).init(arena);
    try std.testing.expectError(
        error.Refused,
        reset(arena, said.writer().any(), refused.writer().any(), dir),
    );
    try std.testing.expectEqualStrings("", said.items);
    const in_use = "is in use by another server";
    try std.testing.expect(std.mem.indexOf(u8, refused.items, in_use) != null);
    for (files ++ kept) |name| {
        try std.testing.expectEqualStrings(database, try tmp.dir.readFileAlloc(arena, name, 64));
    }
    _ = try tmp.dir.statFile("tiger_web.db.packs/photo");
    std.posix.close(server);

    refused.clearRetainingCapacity();
    try reset(arena, said.writer().any(), refused.writer().any(), dir);
    try std.testing.expectEqualStrings("", refused.items);
    for (files ++ [_][]const u8{"tiger_web.db.packs"}) |name| {
        try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(name));
    }
    for (kept) |name| _ = try tmp.dir.statFile(name);
}

test "schema reset: a file that is no database, or is not there, is refused and nothing is made" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    // The last two begin as the header does: one stops short of its end,
    // and one differs in its last byte.
    const texts = [_][]const u8{ "{}\n", "SQLite format 3", "SQLite format 3\nand notes" };
    try tmp.dir.makeDir("data");
    var out = std.ArrayList(u8).init(arena);
    for (0..texts.len + 2) |index| {
        const data = if (index == texts.len + 1) "none" else "data";
        const name = "data/tiger_web.db";
        if (index < texts.len) {
            try tmp.dir.writeFile(.{ .sub_path = name, .data = texts[index] });
        } else if (index == texts.len) {
            try tmp.dir.deleteFile(name);
            try tmp.dir.makeDir(name);
        }
        var errors = std.ArrayList(u8).init(arena);
        const folder = try std.fs.path.join(arena, &.{ dir, data });
        try std.testing.expectError(
            error.Refused,
            reset(arena, out.writer().any(), errors.writer().any(), folder),
        );
        const said = if (index <= texts.len) "is not a database" else "there is no database";
        try std.testing.expect(std.mem.indexOf(u8, errors.items, said) != null);
        const help = "--data=<folder> reset";
        try std.testing.expect(std.mem.indexOf(u8, errors.items, help) != null);
        if (index < texts.len) {
            try std.testing.expectEqualStrings(
                texts[index],
                try tmp.dir.readFileAlloc(arena, name, 64),
            );
        }
    }
    try std.testing.expectEqualStrings("", out.items);
    // The folder in the database's place, and no log beside it.
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile("none"));
    var data_dir = try tmp.dir.openDir("data", .{ .iterate = true });
    defer data_dir.close();

    var entries = data_dir.iterate();
    var count: u32 = 0;
    while (try entries.next()) |_| count += 1;
    try std.testing.expectEqual(@as(u32, 1), count);
}

test "schema reset: a file that cannot be deleted, and the rows are gone already" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // Root may delete a file in any folder.
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    const database = sqlite_header ++ "the pages";
    try tmp.dir.writeFile(.{ .sub_path = "tiger_web.db", .data = database });
    try tmp.dir.writeFile(.{ .sub_path = "tiger_web.db.wal", .data = "the log" });
    try tmp.dir.chmod(0o500);
    var out = std.ArrayList(u8).init(arena);
    var errors = std.ArrayList(u8).init(arena);
    const refused = reset(arena, out.writer().any(), errors.writer().any(), dir);
    try tmp.dir.chmod(0o700);
    try std.testing.expectError(error.Refused, refused);
    try std.testing.expectEqualStrings("", out.items);

    // What is said of the rows is what the disk holds.
    const kept = try tmp.dir.readFileAlloc(arena, "tiger_web.db", 64);
    try std.testing.expectEqualStrings("", kept);
    const said = try std.fmt.allocPrint(arena, "error: the database {0s}/tiger_web.db is " ++
        "emptied, and one of its files could not be deleted\n" ++
        " --> {0s}/tiger_web.db.wal\n" ++
        "  = saved: nothing: every row of the database is gone\n" ++
        "  = cause: AccessDenied\n" ++
        "  = help: make {0s} a folder this user may delete files in, then end the reset: " ++
        "`tiger-web schema --data={0s} reset`\n", .{dir});
    try std.testing.expectEqualStrings(said, errors.items);

    // Given again, as it says, it ends.
    errors.clearRetainingCapacity();
    try reset(arena, out.writer().any(), errors.writer().any(), dir);
    try std.testing.expectEqualStrings("", errors.items);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile("tiger_web.db"));
}

test "schema reset: a link to a database is refused, and its file kept" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    try tmp.dir.writeFile(.{ .sub_path = "rows.db", .data = sqlite_header });
    try tmp.dir.symLink("rows.db", "tiger_web.db", .{});
    var out = std.ArrayList(u8).init(arena);
    var errors = std.ArrayList(u8).init(arena);
    try std.testing.expectError(
        error.Refused,
        reset(arena, out.writer().any(), errors.writer().any(), dir),
    );
    try std.testing.expect(std.mem.indexOf(u8, errors.items, "is a link to another file") != null);
    const kept = try tmp.dir.readFileAlloc(arena, "rows.db", 64);
    try std.testing.expectEqualStrings(sqlite_header, kept);
}

test "schema reset: an empty file is a reset that was stopped, and it ends" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    try tmp.dir.writeFile(.{ .sub_path = "tiger_web.db", .data = "" });
    var out = std.ArrayList(u8).init(arena);
    var errors = std.ArrayList(u8).init(arena);
    try reset(arena, out.writer().any(), errors.writer().any(), dir);
    try std.testing.expectEqualStrings("", errors.items);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile("tiger_web.db"));
}
