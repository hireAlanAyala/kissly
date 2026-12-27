//! `tiger-web schema --data=<folder> reset`: delete a development database,
//! so that `dev` or `create` makes a new one from `schema.sql`.
//!
//! The one command on a database's tables. Bringing them to the
//! project's migrations is `start`'s, and only its
//! (`framework/migrations.zig`).
//!
//! What goes, in this order: the entries of the write-ahead log, the
//! database, SQLite's own two files beside it. The log is cut to nothing
//! and not deleted, because its lock is what keeps servers off
//! (`framework/database_lock.zig`): a server that waited for it would
//! come to hold a file no later server can find. Stopped after any of
//! the steps, what is left is a database a server starts on (it warns
//! that the log lost its entries), or none; SQLite drops a -wal beside a
//! database that is not there.
//!
//! What stays: the failure record and logs a start set aside. They are
//! evidence of what went wrong, and do not say what a database holds.
//!
//! What is refused: a file that is not a database, and one that is not
//! there. The name is typed by hand and what is deleted does not come
//! back, so it is read before anything beside it is made or cut.

const std = @import("std");
const assert = std.debug.assert;

const data_folder = @import("data_folder.zig");
const database_lock = @import("framework/database_lock.zig");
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
    // Before the lock: taking it makes the log.
    try database_file_check(errors, db);

    const wal_path = try std.fmt.allocPrintZ(arena, "{s}" ++ wal_suffix, .{db});
    const lock = database_lock.acquire(wal_path) catch |err| {
        switch (err) {
            error.DatabaseInUse => try in_use_write(errors, db),
            error.LogUnopenable => try errors.print("error: {s} cannot be opened or locked\n", .{
                wal_path,
            }),
        }
        return error.Refused;
    };
    defer std.posix.close(lock);

    std.posix.ftruncate(lock, 0) catch |err| {
        try errors.print("error: {s} could not be cut: {}. Nothing was deleted\n", .{
            wal_path,
            err,
        });
        return error.Refused;
    };
    for ([_][]const u8{ "", "-wal", "-shm" }) |suffix| {
        const path = try std.mem.concat(arena, u8, &.{ db, suffix });
        std.fs.cwd().deleteFile(path) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => {
                try errors.print("error: {s} could not be deleted: {}\n", .{ path, err });
                return error.Refused;
            },
        };
        try out.print("deleted {s}\n", .{path});
    }
    try out.print("{s} is empty. `tiger-web create {s}` makes a new database, and so does " ++
        "`tiger-web dev`: one that waits, when a file of the project is saved. " ++
        "The failure record ({s}.failures) and logs set aside are kept\n", .{
        wal_path, data_folder.folder_name(data), db,
    });
}

/// Refuse a file that is not a database, and one that is not there. An
/// empty file is a database: SQLite makes one so, and writes its header
/// with the first table.
fn database_file_check(errors: std.io.AnyWriter, db: []const u8) Error!void {
    const file = std.fs.cwd().openFile(db, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            try errors.print(
                "error: there is no database {s}, so nothing was deleted\n" ++
                    "  = help: give the folder the server was started on (`.` for dev's): " ++
                    "`tiger-web schema --data=<folder> reset`\n",
                .{db},
            );
            return error.Refused;
        },
        else => {
            try errors.print("error: {s} cannot be read ({s}), so it was not deleted\n", .{
                db,
                @errorName(err),
            });
            return error.Refused;
        },
    };
    defer file.close();

    // A folder opens and does not read: no header, as a text has none.
    var header: [sqlite_header.len]u8 = undefined;
    const header_len: ?usize = file.readAll(&header) catch null;
    if (header_len) |len| {
        assert(len <= header.len);
        if (len == 0) return;
        if (std.mem.eql(u8, header[0..len], sqlite_header)) return;
    }
    try errors.print(
        "error: {s} is not a database, so it was not deleted\n" ++
            "  = why: a reset deletes the file it is given, and this one does not begin as " ++
            "an SQLite database does\n" ++
            "  = help: give the folder the server was started on (`.` for dev's): " ++
            "`tiger-web schema --data=<folder> reset`\n",
        .{db},
    );
    return error.Refused;
}

/// Why a start, or a reset, is refused while a server runs.
pub fn in_use_write(w: anytype, db: []const u8) !void {
    try w.print(
        "error: {s} is in use by another server\n" ++
            "  = why: two servers would write one database and one log\n" ++
            "  = help: stop the other one first. Nothing was changed\n",
        .{db},
    );
}

test "schema reset: refused while a server holds the lock, then deletes and keeps the log's file" {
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
    const inode = (try tmp.dir.statFile("tiger_web.db.wal")).inode;

    var said = std.ArrayList(u8).init(arena);
    const wal_path = try arena.dupeZ(u8, try std.mem.concat(arena, u8, &.{ db, wal_suffix }));
    const server = try database_lock.acquire(wal_path);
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
    std.posix.close(server);

    refused.clearRetainingCapacity();
    try reset(arena, said.writer().any(), refused.writer().any(), dir);
    try std.testing.expectEqualStrings("", refused.items);
    for (files[0..3]) |name| {
        try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(name));
    }
    const log_after = try tmp.dir.statFile("tiger_web.db.wal");
    try std.testing.expectEqual(@as(u64, 0), log_after.size);
    try std.testing.expectEqual(inode, log_after.inode);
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

test "schema reset: an empty file is a database that has no table yet" {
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
