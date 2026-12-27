//! What stops a start before the server has opened anything, in words for
//! the person at the terminal: a port that is taken, and a database whose
//! folder is not there or that cannot be written. Each is an ordinary
//! mistake of a first start or a first deploy, and the system's own name
//! for it (`AddressInUse`, `FileNotFound` of a log nobody named) says
//! neither what is wrong nor what to do.

const std = @import("std");
const assert = std.debug.assert;

const disk = @import("framework/disk.zig");
const migrations = @import("framework/migrations.zig");

/// Why the server cannot listen on `port`. False when the error is not
/// one that is known here, and nothing was written.
pub fn port_write(writer: anytype, err: anyerror, port: u16) !bool {
    switch (err) {
        error.AddressInUse => try writer.print(
            "error: port {d} is already in use\n" ++
                "  = why: another program listens on it, most often another `tiger-web`: " ++
                "`ss -ltnp 'sport = :{d}'` names it\n" ++
                "  = help: stop that one, or take another port: --port={d}\n",
            .{ port, port, if (port == std.math.maxInt(u16)) port - 1 else port + 1 },
        ),
        error.AccessDenied => try writer.print(
            "error: this user may not listen on port {d}\n" ++
                "  = why: the ports below 1024 are the system's\n" ++
                "  = help: take one above, as --port=3000, and let the proxy in front " ++
                "listen on {d}\n",
            .{ port, port },
        ),
        else => return false,
    }
    return true;
}

/// Whether the database at `path` cannot be one, by its place: said on
/// `writer`. A file that is not there yet is made by the start.
pub fn database_refused(writer: anytype, path: []const u8) !bool {
    assert(path.len > 0);
    const folder = std.fs.path.dirname(path) orelse ".";
    const cwd = std.fs.cwd();
    if (cwd.statFile(path)) |stat| {
        if (stat.kind == .directory) {
            try writer.print("error: --db={s} is a folder, not a database\n" ++
                "  = help: name the file in it: --db={s}/app.db\n", .{
                path, std.mem.trimRight(u8, path, "/"),
            });
            return true;
        }
        cwd.access(path, .{ .mode = .read_write }) catch |err| switch (err) {
            error.PermissionDenied, error.ReadOnlyFileSystem => {
                try writer.print("error: the database {s} may not be written by this user\n" ++
                    "  = why: the server saves to it, and every write would fail\n" ++
                    "  = help: `ls -l {s}` says whose it is; run the server as that user, or " ++
                    "give it the file\n", .{ path, path });
                return true;
            },
            else => {},
        };
    } else |_| {}
    cwd.access(folder, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            try writer.print("error: the folder of the database, {s}, is not there\n" ++
                "  = help: mkdir -p {s}\n", .{ folder, folder });
            return true;
        },
        else => return false,
    };
    // The log, the failure record and SQLite's own files are made beside
    // the database.
    cwd.access(folder, .{ .mode = .read_write }) catch |err| switch (err) {
        error.PermissionDenied, error.ReadOnlyFileSystem => {
            try writer.print("error: the folder of the database, {s}, may not be written by " ++
                "this user\n" ++
                "  = why: the server keeps its log beside the database\n" ++
                "  = help: `ls -ld {s}` says whose it is; run the server as that user, or " ++
                "give it the folder\n", .{ folder, folder });
            return true;
        },
        else => {},
    };
    return room_refused(writer, path, disk.free_bytes_at(folder));
}

/// Under `disk.free_min` a start is refused before SQLite is opened: it
/// would fail on the full disk in the middle of its work, and says of a
/// file it cannot make that the database cannot be read. Doing what that
/// text said lost saves. `free` is null when the system does not say.
fn room_refused(writer: anytype, path: []const u8, free: ?u64) !bool {
    if ((free orelse return false) >= disk.free_min) return false;
    try writer.print("error: the disk of {s} is almost full: {d} MB are free\n" ++
        "  = why: a server starts with {d} MB free or more, so that it does not fail in the " ++
        "middle of a save. Nothing is wrong with the database\n" ++
        "  = help: " ++ migrations.room_help ++ " Nothing was changed\n", .{
        path, free.? / disk.mb, disk.free_min / disk.mb,
    });
    return true;
}

test "start refusal: a disk with less than the room a server needs" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try std.testing.expect(!try room_refused(text.writer(), "app.db", null));
    try std.testing.expect(!try room_refused(text.writer(), "app.db", disk.free_min));
    try std.testing.expectEqualStrings("", text.items);
    try std.testing.expect(try room_refused(text.writer(), "app.db", disk.free_min - 1));
    try std.testing.expectEqualStrings(
        "error: the disk of app.db is almost full: 63 MB are free\n" ++
            "  = why: a server starts with 64 MB free or more, so that it does not fail in the " ++
            "middle of a save. Nothing is wrong with the database\n" ++
            "  = help: make room on that disk, then start again. Delete no file whose name " ++
            "begins with the database's: saved rows are in them. Nothing was changed\n",
        text.items,
    );
}

test "start refusal: a port that is taken names itself, what holds it, and another" {
    var text = std.ArrayList(u8).init(std.testing.allocator);
    defer text.deinit();

    try std.testing.expect(try port_write(text.writer(), error.AddressInUse, 3000));
    try std.testing.expectEqualStrings(
        "error: port 3000 is already in use\n" ++
            "  = why: another program listens on it, most often another `tiger-web`: " ++
            "`ss -ltnp 'sport = :3000'` names it\n" ++
            "  = help: stop that one, or take another port: --port=3001\n",
        text.items,
    );
    text.clearRetainingCapacity();
    try std.testing.expect(try port_write(text.writer(), error.AddressInUse, 65_535));
    try std.testing.expect(std.mem.indexOf(u8, text.items, "--port=65534\n") != null);
    text.clearRetainingCapacity();
    try std.testing.expect(!try port_write(text.writer(), error.SystemResources, 3000));
    try std.testing.expectEqual(@as(usize, 0), text.items.len);
}

test "start refusal: a database whose folder is not there, that is a folder, or is read only" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const directory = try tmp.dir.realpathAlloc(arena, ".");
    var text = std.ArrayList(u8).init(arena);
    const none = try std.fmt.allocPrint(arena, "{s}/data/app.db", .{directory});
    try std.testing.expect(try database_refused(text.writer(), none));
    const help = try std.fmt.allocPrint(arena, "\n  = help: mkdir -p {s}/data\n", .{directory});
    try std.testing.expect(std.mem.endsWith(u8, text.items, help));

    // Its folder made, it is made by the start.
    try tmp.dir.makeDir("data");
    text.clearRetainingCapacity();
    try std.testing.expect(!try database_refused(text.writer(), none));
    try std.testing.expect(!try database_refused(text.writer(), "app-not-there.db"));
    try std.testing.expectEqualStrings("", text.items);

    const folder = try std.fmt.allocPrint(arena, "{s}/data/", .{directory});
    try std.testing.expect(try database_refused(text.writer(), folder));
    try std.testing.expect(std.mem.indexOf(u8, text.items, "/data/app.db\n") != null);

    // Root writes whatever the mode says.
    if (std.os.linux.geteuid() == 0) return;
    const file = try tmp.dir.createFile("data/app.db", .{ .mode = 0o444 });
    file.close();
    text.clearRetainingCapacity();
    try std.testing.expect(try database_refused(text.writer(), none));
    try std.testing.expect(std.mem.indexOf(u8, text.items, "may not be written") != null);
}
