//! A start and the files of its database, with the harm done to a real
//! server: its disk filled, its files damaged, locked, replaced. A part
//! of the `integration_tests.zig` binary, in a file of its own.
//!
//! What every test holds: a save that was answered is there afterwards
//! (`Site.saved_check`), and a start that refuses leaves each file as it
//! found it (`Site.refused`).

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const testing = std.testing;

const failure_page = @import("framework/failure_page.zig");

const tiger_web: []const u8 = @import("test_options").tiger_web_exe;

const MiB = 1024 * 1024;

/// A disk of `size_mb`, which a test can fill: a tmpfs in a mount
/// namespace of a user's own, which needs no root. Its processes are the
/// ones entered into it (`prefix`); it ends when `holder` does.
const SmallDisk = struct {
    holder: std.process.Child,
    pid_text: []const u8,

    fn init(arena: std.mem.Allocator, folder: []const u8, size_mb: u32) !SmallDisk {
        const script = "mount -t tmpfs -o size=$1m none \"$0\" && echo ready && exec cat";
        var holder = std.process.Child.init(&.{
            "unshare", "-Urm",                                           "sh", "-c", script,
            folder,    try std.fmt.allocPrint(arena, "{d}", .{size_mb}),
        }, arena);
        holder.stdin_behavior = .Pipe;
        holder.stdout_behavior = .Pipe;
        holder.stderr_behavior = .Inherit;
        holder.spawn() catch return error.SkipZigTest;
        var ready: [6]u8 = undefined;
        if (try holder.stdout.?.readAll(&ready) != ready.len) {
            _ = try holder.wait();
            // The machine lets no user make a namespace, and `unshare`
            // has said so.
            return error.SkipZigTest;
        }
        assert(std.mem.eql(u8, &ready, "ready\n"));
        return .{
            .holder = holder,
            .pid_text = try std.fmt.allocPrint(arena, "{d}", .{holder.id}),
        };
    }

    fn deinit(disk: *SmallDisk) void {
        disk.holder.stdin.?.close();
        disk.holder.stdin = null;
        _ = disk.holder.wait() catch {};
    }

    /// Before a command's arguments, to run it where the disk is.
    fn prefix(disk: *const SmallDisk) [6][]const u8 {
        return .{ "nsenter", "-t", disk.pid_text, "-U", "-m", "--preserve-credentials" };
    }
};

/// A folder with a database, and the servers started on it.
const Site = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    folder: []const u8,
    env: std.process.EnvMap,
    disk: ?SmallDisk = null,
    server: ?std.process.Child = null,
    port: u16 = 0,
    saved_count: u32 = 0,

    fn init(site: *Site, disk_mb: ?u32) !void {
        site.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .folder = undefined,
            .env = undefined,
        };
        errdefer site.tmp.cleanup();
        errdefer site.arena_state.deinit();

        site.env = try std.process.getEnvMap(site.arena());
        // Without one a start warns, before anything else it says.
        try site.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");

        site.folder = try site.tmp.dir.realpathAlloc(site.arena(), ".");
        if (disk_mb) |size| site.disk = try SmallDisk.init(site.arena(), site.folder, size);
    }

    fn deinit(site: *Site) void {
        if (site.server != null) site.kill() catch {};
        if (site.disk) |*disk| disk.deinit();
        site.tmp.cleanup();
        site.arena_state.deinit();
    }

    fn arena(site: *Site) std.mem.Allocator {
        return site.arena_state.allocator();
    }

    /// The path of a file of the folder, as this process reaches it.
    fn path(site: *Site, name: []const u8) ![]const u8 {
        const disk = if (site.disk) |*disk| disk else {
            return std.fs.path.join(site.arena(), &.{ site.folder, name });
        };
        return std.fmt.allocPrint(site.arena(), "/proc/{s}/root{s}/{s}", .{
            disk.pid_text, site.folder, name,
        });
    }

    fn command(site: *Site, arguments: []const []const u8) ![]const []const u8 {
        var list = std.ArrayList([]const u8).init(site.arena());
        if (site.disk) |*disk| try list.appendSlice(&disk.prefix());
        try list.append(tiger_web);
        try list.appendSlice(arguments);
        return list.items;
    }

    fn start_command(site: *Site, more: []const []const u8) ![]const []const u8 {
        var list = std.ArrayList([]const u8).init(site.arena());
        const db = try std.fs.path.join(site.arena(), &.{ site.folder, "tiger_web.db" });
        try list.appendSlice(&.{
            "start", "--port=0", try std.fmt.allocPrint(site.arena(), "--db={s}", .{db}),
        });
        try list.appendSlice(more);
        return site.command(list.items);
    }

    /// Start, and serve.
    fn start(site: *Site, more: []const []const u8) !void {
        const said = try site.start_said(more) orelse return;
        std.debug.print("refused:\n{s}\n", .{said});
        return error.TestUnexpectedResult;
    }

    /// Start. Null when it serves; else what it says as it refuses.
    fn start_said(site: *Site, more: []const []const u8) !?[]const u8 {
        assert(site.server == null);
        var server = std.process.Child.init(try site.start_command(more), testing.allocator);
        server.env_map = &site.env;
        server.stdout_behavior = .Pipe;
        server.stderr_behavior = .Pipe;
        try server.spawn();

        var port: [6]u8 = undefined;
        const size = try server.stdout.?.read(&port);
        if (size > 0) {
            site.port = try std.fmt.parseInt(u16, std.mem.trim(u8, port[0..size], "\n"), 10);
            site.server = server;
            return null;
        }
        const said = try server.stderr.?.readToEndAlloc(site.arena(), MiB);
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, try server.wait());
        return said;
    }

    /// Killed, as a machine that stops: nothing is put in order. What it
    /// wrote to its standard error.
    fn kill_said(site: *Site) ![]const u8 {
        var server = site.server.?;
        site.server = null;
        try std.posix.kill(server.id, std.posix.SIG.KILL);
        const said = try server.stderr.?.readToEndAlloc(site.arena(), MiB);
        const term = try server.wait();
        try testing.expectEqual(std.process.Child.Term{ .Signal = std.posix.SIG.KILL }, term);
        return said;
    }

    fn kill(site: *Site) !void {
        _ = try site.kill_said();
    }

    /// A start that refuses: exactly `words`, no crash, and every file of
    /// the folder as it was.
    fn refused(site: *Site, more: []const []const u8, words: []const u8) !void {
        assert(site.server == null);
        const before = try site.files_read();
        const said = try site.start_said(more) orelse {
            std.debug.print("it serves, and had to refuse:\n{s}", .{words});
            return error.TestUnexpectedResult;
        };
        const expected = try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", site.folder);
        try testing.expectEqualStrings(expected, said);
        const after = try site.files_read();
        try testing.expectEqualStrings(before, after);
    }

    /// The name, size and hash of each file, a line each.
    fn files_read(site: *Site) ![]const u8 {
        var dir = try std.fs.cwd().openDir(try site.path("."), .{ .iterate = true });
        defer dir.close();

        var lines = std.ArrayList([]const u8).init(site.arena());
        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            // SQLite's index of its -wal is made again at each open.
            if (std.mem.endsWith(u8, entry.name, "-shm")) continue;
            if (std.mem.startsWith(u8, entry.name, "fill-")) continue;
            const content = dir.readFileAlloc(site.arena(), entry.name, 1024 * MiB) catch |err|
                switch (err) {
                    error.AccessDenied => "",
                    else => return err,
                };
            // SQLite makes an empty -wal when it opens a database.
            if (content.len == 0 and std.mem.endsWith(u8, entry.name, "-wal")) continue;
            try lines.append(try std.fmt.allocPrint(site.arena(), "{s} {d} {x}", .{
                entry.name, content.len, std.hash.Wyhash.hash(0, content),
            }));
        }
        std.mem.sort([]const u8, lines.items, {}, struct {
            fn less_than(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less_than);
        return std.mem.join(site.arena(), "\n", lines.items);
    }

    fn request(site: *Site, text: []const u8) ![]const u8 {
        const address = try std.net.Address.parseIp4("127.0.0.1", site.port);
        const stream = try std.net.tcpConnectToAddress(address);
        defer stream.close();

        try std.posix.setsockopt(
            stream.handle,
            std.posix.SOL.SOCKET,
            std.posix.SO.RCVTIMEO,
            std.mem.asBytes(&std.posix.timeval{ .sec = 20, .usec = 0 }),
        );
        try stream.writeAll(text);
        return stream.reader().readAllAlloc(site.arena(), MiB);
    }

    /// Save one product more. True when the server answered that it did.
    fn save(site: *Site) !bool {
        const number = site.saved_count + 1;
        const body = try std.fmt.allocPrint(site.arena(), "{{\"id\":\"{x:0>32}\"," ++
            "\"name\":\"saved-{d}\",\"price_cents\":100,\"inventory\":1}}", .{ number, number });
        const answer = try site.request(try std.fmt.allocPrint(site.arena(), "POST /products " ++
            "HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nContent-Length: {d}\r\n\r\n{s}", .{
            body.len, body,
        }));
        if (failure_page.outcome_of(answer) != null) return false;
        try testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200"));
        site.saved_count = number;
        return true;
    }

    fn save_many(site: *Site, count: u32) !void {
        for (0..count) |_| try testing.expect(try site.save());
    }

    /// Every save that was answered is there.
    fn saved_check(site: *Site) !void {
        assert(site.saved_count > 0);
        for (1..site.saved_count + 1) |number| {
            const answer = try site.request(try std.fmt.allocPrint(site.arena(), "GET " ++
                "/products/{x:0>32} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", .{
                number,
            }));
            const name = try std.fmt.allocPrint(site.arena(), "saved-{d}<", .{number});
            errdefer std.debug.print("save {d} is missing:\n{s}\n", .{ number, answer });
            try testing.expect(std.mem.indexOf(u8, answer, name) != null);
        }
    }

    /// Fill the disk until `free_mb` are left, and less than one more.
    fn fill(site: *Site, name: []const u8, free_mb: u64) !void {
        assert(site.disk != null);
        const file = try std.fs.cwd().createFile(try site.path(name), .{});
        defer file.close();

        const zeros = [_]u8{0} ** (64 * 1024);
        while (try site.free() >= (free_mb + 1) * MiB) try file.writeAll(&zeros);
    }

    fn free(site: *Site) !u64 {
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = &.{ "stat", "-f", "-c", "%a %S", try site.path(".") },
        });
        var fields = std.mem.tokenizeAny(u8, result.stdout, " \n");
        const blocks = try std.fmt.parseInt(u64, fields.next().?, 10);
        return blocks * try std.fmt.parseInt(u64, fields.next().?, 10);
    }
};

const files_words = "Delete no file whose name begins with the database's: saved rows are in them.";
const restore_words = "start on your last backup, in a folder of its own. Leave these files as " ++
    "they are: they may hold rows the backup does not. Nothing was changed\n";

test "data: a start on a disk that is almost full is refused, and every save is there after" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(400);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(20);
    try site.kill();
    // From nothing at all to a little under what a start needs.
    inline for (.{ 63, 30, 0 }) |free_mb| {
        try site.fill("fill-" ++ std.fmt.comptimePrint("{d}", .{free_mb}), free_mb);
        try site.refused(&.{}, "error: the disk of $DATA/tiger_web.db is almost full: " ++
            std.fmt.comptimePrint("{d}", .{free_mb}) ++ " MB are free\n" ++
            "  = why: a server starts with 64 MB free or more, so that it does not fail in " ++
            "the middle of a save. Nothing is wrong with the database\n" ++
            "  = help: make room on that disk, then start again. " ++ files_words ++
            " Nothing was changed\n");
    }
    try std.fs.cwd().deleteFile(try site.path("fill-63"));
    try site.start(&.{});
    try site.saved_check();
    try site.save_many(1);
}

test "data: a disk without room for the failure record is left its room, and the site runs" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    // Room for the record's 130 MB, and not for the 64 MB beside it.
    try site.init(180);
    defer site.deinit();

    const free_before = try site.free();
    try site.start(&.{});
    try testing.expect(free_before - try site.free() < 2 * MiB);
    try site.save_many(20);
    const said = try site.kill_said();
    errdefer std.debug.print("{s}\n", .{said});
    try testing.expect(std.mem.indexOf(u8, said, "no room for the failure record: it needs " ++
        "129 MB more, 64 MB have to stay free after it, and 17") != null);
    try testing.expect(std.mem.indexOf(u8, said, "The site runs without it: why a request " ++
        "failed is not kept. Make room and start again, or keep fewer with --failures=<n>: " ++
        "256 take 130 MB\n") != null);

    // What it names is what works.
    try site.start(&.{"--failures=32"});
    try site.saved_check();
    const said_fewer = try site.kill_said();
    try testing.expect(std.mem.indexOf(u8, said_fewer, "failure record: it needs") == null);
}

test "data: damaged, not a database and not writable are told apart, and nothing is changed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(20);
    try site.kill();
    // Once more, so that every row is in the database's own file.
    try site.start(&.{});
    try site.saved_check();
    try site.kill();
    const db = try site.path("tiger_web.db");
    const whole = try std.fs.cwd().readFileAlloc(site.arena(), db, 1024 * MiB);
    const db_wal = try site.path("tiger_web.db-wal");
    const wal = try std.fs.cwd().readFileAlloc(site.arena(), db_wal, 1024 * MiB);

    // The first page is whole and the rest is not: the header is read,
    // the schema's tables are not.
    try std.fs.cwd().deleteFile(db_wal);
    const damaged = try site.arena().dupe(u8, whole);
    if (damaged.len > 4096) @memset(damaged[4096..], 0xaa);
    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = damaged });
    try site.refused(&.{}, "error: $DATA/tiger_web.db is damaged\n" ++
        "  --> database disk image is malformed\n" ++
        "  = why: part of the file is not what SQLite wrote: the disk changed it, or a " ++
        "program wrote over it\n" ++
        "  = help: " ++ restore_words);

    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = "a page of text, " ** 512 });
    try site.refused(&.{}, "error: $DATA/tiger_web.db is not a database\n" ++
        "  --> file is not a database\n" ++
        "  = why: the file does not begin as an SQLite database does: another file is in its " ++
        "place, or its beginning was written over\n" ++
        "  = help: if this is the wrong file, correct --db. If it is the right one, " ++
        restore_words);

    // The right files again: every save is there.
    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = whole });
    try std.fs.cwd().writeFile(.{ .sub_path = db_wal, .data = wal });
    // Root may write to any file.
    if (std.os.linux.geteuid() != 0) {
        try std.posix.fchmodat(std.posix.AT.FDCWD, db, 0o444, 0);
        try site.refused(&.{}, "error: the database $DATA/tiger_web.db may not be written by " ++
            "this user\n" ++
            "  = why: the server saves to it, and every write would fail\n" ++
            "  = help: `ls -l $DATA/tiger_web.db` says whose it is; run the server as that " ++
            "user, or give it the file\n");
        try std.posix.fchmodat(std.posix.AT.FDCWD, db, 0o600, 0);
    }
    try site.start(&.{});
    try site.saved_check();
}

test "data: a database another program has locked is refused, and the program named" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(5);
    try site.kill();
    // SQLite's lock for a writer in the -shm (`WAL_WRITE_LOCK`, wal.c),
    // held by this process, as by the sqlite3 tool.
    const shm = try std.fs.cwd().openFile(
        try site.path("tiger_web.db-shm"),
        .{ .mode = .read_write },
    );
    defer shm.close();

    const lock = std.mem.zeroInit(std.posix.Flock, .{
        .type = std.posix.F.WRLCK,
        .whence = std.posix.SEEK.SET,
        .start = 120,
        .len = 1,
    });
    _ = try std.posix.fcntl(shm.handle, std.posix.F.SETLK, @intFromPtr(&lock));
    var name: [16]u8 = undefined;
    const comm = try std.fs.cwd().readFile("/proc/self/comm", &name);
    const words = try std.fmt.allocPrint(site.arena(), "error: $DATA/tiger_web.db is locked by " ++
        "another program: {s} (process {d})\n" ++
        "  = why: something other than a server holds it: the sqlite3 tool with a transaction " ++
        "open, or a backup being made\n" ++
        "  = help: end it, then start again. Nothing was changed\n", .{
        std.mem.trimRight(u8, comm, "\n"), std.os.linux.getpid(),
    });
    try site.refused(&.{}, words);
    const none = std.mem.zeroInit(std.posix.Flock, .{ .type = std.posix.F.UNLCK });
    _ = try std.posix.fcntl(shm.handle, std.posix.F.SETLK, @intFromPtr(&none));
    try site.start(&.{});
    try site.saved_check();
}
