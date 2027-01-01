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
const stdx = @import("stdx");
const testing = std.testing;

const failure_page = @import("dte/failure_page.zig");

pub const server_exe: []const u8 = @import("test_options").server_exe;

const MiB = 1024 * 1024;

/// A disk of `size_mb`, which a test can fill: a tmpfs in a mount
/// namespace of a user's own, which needs no root. Its processes are the
/// ones entered into it (`prefix`); it ends when `holder` does.
pub const SmallDisk = struct {
    holder: std.process.Child,
    pid_text: []const u8,

    pub fn init(arena: std.mem.Allocator, folder: []const u8, size_mb: u32) !SmallDisk {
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

    pub fn deinit(disk: *SmallDisk) void {
        disk.holder.stdin.?.close();
        disk.holder.stdin = null;
        _ = disk.holder.wait() catch {};
    }

    /// Before a command's arguments, to run it where the disk is.
    pub fn prefix(disk: *const SmallDisk) [6][]const u8 {
        return .{ "nsenter", "-t", disk.pid_text, "-U", "-m", "--preserve-credentials" };
    }
};

/// A folder with a database that `create` made, and the servers started
/// on it. On a `disk` the server is told it is a development's: that disk
/// is in memory, which `create` and `start` refuse.
pub const Site = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    folder: []const u8,
    env: std.process.EnvMap,
    disk: ?SmallDisk = null,
    server: ?std.process.Child = null,
    port: u16 = 0,
    /// The server is told that its database may be lost.
    development: bool = false,
    saved_count: u32 = 0,
    /// The project's folder the commands are run in, when the test needs
    /// one (`settings`).
    project: ?testing.TmpDir = null,

    /// Have the commands from here on run in a project whose `.framework`
    /// is `text`.
    pub fn settings(site: *Site, text: []const u8) !void {
        if (site.project == null) site.project = testing.tmpDir(.{});
        try site.project.?.dir.writeFile(.{ .sub_path = ".framework", .data = text });
    }

    pub fn init(site: *Site, disk_mb: ?u32) !void {
        try site.init_empty(disk_mb);
        errdefer site.deinit();

        if (disk_mb == null) _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
    }

    /// The folder alone.
    pub fn init_empty(site: *Site, disk_mb: ?u32) !void {
        site.* = .{
            .arena_state = std.heap.ArenaAllocator.init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .folder = undefined,
            .env = undefined,
        };
        errdefer site.tmp.cleanup();
        errdefer site.arena_state.deinit();

        site.env = try std.process.getEnvMap(site.arena());
        // Without one a start refuses, before it looks at anything else.
        try site.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");

        site.folder = try site.tmp.dir.realpathAlloc(site.arena(), ".");
        const size = disk_mb orelse return;
        site.disk = try SmallDisk.init(site.arena(), site.folder, size);
        site.development = true;
    }

    pub fn deinit(site: *Site) void {
        if (site.server != null) site.kill() catch {};
        if (site.disk) |*disk| disk.deinit();
        if (site.project) |*project| project.cleanup();
        site.tmp.cleanup();
        site.arena_state.deinit();
    }

    /// `--data` as every command is given it.
    pub fn data_flag(site: *Site) ![]const u8 {
        return std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder});
    }

    pub fn arena(site: *Site) std.mem.Allocator {
        return site.arena_state.allocator();
    }

    /// The path of a file of the folder, as this process reaches it.
    pub fn path(site: *Site, name: []const u8) ![]const u8 {
        const disk = if (site.disk) |*disk| disk else {
            return std.fs.path.join(site.arena(), &.{ site.folder, name });
        };
        return std.fmt.allocPrint(site.arena(), "/proc/{s}/root{s}/{s}", .{
            disk.pid_text, site.folder, name,
        });
    }

    pub fn command(site: *Site, arguments: []const []const u8) ![]const []const u8 {
        var list = std.ArrayList([]const u8).init(site.arena());
        if (site.disk) |*disk| try list.appendSlice(&disk.prefix());
        if (site.project) |project| {
            const folder = try project.dir.realpathAlloc(site.arena(), ".");
            try list.appendSlice(&.{ "env", "-C", folder });
        }
        try list.append(server_exe);
        try list.appendSlice(arguments);
        return list.items;
    }

    pub fn start_command(site: *Site, more: []const []const u8) ![]const []const u8 {
        var list = std.ArrayList([]const u8).init(site.arena());
        try list.appendSlice(&.{
            "start",
            "--address=127.0.0.1",
            "--port=0",
            try std.fmt.allocPrint(site.arena(), "--data={s}", .{site.folder}),
        });
        if (site.development) try list.append("--development");
        try list.appendSlice(more);
        return site.command(list.items);
    }

    /// A command that ends, with `code`. What it says, on both. One that
    /// serves where it had to refuse is ended, and its code is 124.
    pub fn expect_run(site: *Site, arguments: []const []const u8, code: u8) ![]const u8 {
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = try std.mem.concat(site.arena(), []const u8, &.{
                &.{ "timeout", "20" }, try site.command(arguments),
            }),
            .env_map = &site.env,
        });
        const said = try std.mem.concat(site.arena(), u8, &.{ result.stdout, result.stderr });
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expectEqual(std.process.Child.Term{ .Exited = code }, result.term);
        return said;
    }

    /// `expect_run` of a command that refuses, with the site's folder
    /// mounted at `mount` as well, for this command alone.
    pub fn expect_run_mounted(site: *Site, arguments: []const []const u8, mount: []const u8) ![]u8 {
        const script = "mount --bind \"$0\" \"$1\" && shift && exec timeout 20 \"$@\"";
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = try std.mem.concat(site.arena(), []const u8, &.{
                &.{ "unshare", "-Urm", "sh", "-c", script, site.folder, mount },
                try site.command(arguments),
            }),
            .env_map = &site.env,
        });
        if (std.mem.startsWith(u8, result.stderr, "unshare:")) return error.SkipZigTest;
        errdefer std.debug.print("{s}{s}\n", .{ result.stdout, result.stderr });
        try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        return result.stderr;
    }

    /// `expect_run` of a command that refuses with exactly `words`, and
    /// leaves the folder as it was.
    pub fn expect_refused(site: *Site, arguments: []const []const u8, words: []const u8) !void {
        const before = try site.files_read();
        const said = try site.expect_run(arguments, 1);
        const expected = try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", site.folder);
        try testing.expectEqualStrings(expected, said);
        try testing.expectEqualStrings(before, try site.files_read());
    }

    /// Start, and serve.
    pub fn start(site: *Site, more: []const []const u8) !void {
        const said = try site.start_said(more) orelse return;
        std.debug.print("refused:\n{s}\n", .{said});
        return error.TestUnexpectedResult;
    }

    /// Start. Null when it serves; else what it says as it refuses.
    pub fn start_said(site: *Site, more: []const []const u8) !?[]const u8 {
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
    pub fn kill_said(site: *Site) ![]const u8 {
        var server = site.server.?;
        site.server = null;
        try std.posix.kill(server.id, std.posix.SIG.KILL);
        const said = try server.stderr.?.readToEndAlloc(site.arena(), MiB);
        const term = try server.wait();
        try testing.expectEqual(std.process.Child.Term{ .Signal = std.posix.SIG.KILL }, term);
        return said;
    }

    /// What a server says next, on its standard error; 0 once it has
    /// ended. One that says nothing for 20 seconds is killed.
    pub fn said_read(server: *std.process.Child, buffer: []u8) !usize {
        assert(buffer.len > 0);
        var polled = [_]std.posix.pollfd{.{
            .fd = server.stderr.?.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        if (try std.posix.poll(&polled, 20 * std.time.ms_per_s) == 0) {
            try std.posix.kill(server.id, std.posix.SIG.KILL);
            return error.ServerRunsOn;
        }
        return server.stderr.?.read(buffer);
    }

    pub fn said_until_end(site: *Site, server: *std.process.Child) ![]const u8 {
        var said: [64 * 1024]u8 = undefined;
        var size: usize = 0;
        while (true) {
            const more = said_read(server, said[size..]) catch |err| {
                _ = try server.wait();
                std.debug.print("it did not end:\n{s}\n", .{said[0..size]});
                return err;
            };
            if (more == 0) return site.arena().dupe(u8, said[0..size]);
            size += more;
        }
    }

    /// The server ended by itself, with 1: what it wrote to its standard
    /// error, from the first line that is not its log's.
    pub fn ended(site: *Site) ![]const u8 {
        var server = site.server.?;
        site.server = null;
        const said = try site.said_until_end(&server);
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, try server.wait());
        for ([_][]const u8{ "warning: ", "error[" }) |word| {
            if (std.mem.startsWith(u8, said, word)) return said;
            const line = try std.mem.concat(site.arena(), u8, &.{ "\n", word });
            if (std.mem.indexOf(u8, said, line)) |begin| return said[begin + 1 ..];
        }
        return error.TestUnexpectedResult;
    }

    pub fn kill(site: *Site) !void {
        _ = try site.kill_said();
    }

    /// A start that refuses: exactly `words`, no crash, and every file of
    /// the folder as it was.
    pub fn refused(site: *Site, more: []const []const u8, words: []const u8) !void {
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
    pub fn files_read(site: *Site) ![]const u8 {
        var dir = try std.fs.cwd().openDir(try site.path("."), .{ .iterate = true });
        defer dir.close();

        var lines = std.ArrayList([]const u8).init(site.arena());
        var iterator = dir.iterate();
        while (try iterator.next()) |entry| {
            // SQLite's index of its -wal is made again at each open.
            if (std.mem.endsWith(u8, entry.name, "-shm")) continue;
            if (std.mem.startsWith(u8, entry.name, "fill-")) continue;
            if (entry.kind == .directory) continue;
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

    pub fn request(site: *Site, text: []const u8) ![]const u8 {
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
    pub fn save(site: *Site) !bool {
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

    pub fn save_many(site: *Site, count: u32) !void {
        for (0..count) |_| try testing.expect(try site.save());
    }

    /// Every save that was answered is there.
    pub fn saved_check(site: *Site) !void {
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
    pub fn fill(site: *Site, name: []const u8, free_mb: u64) !void {
        assert(site.disk != null);
        const file = try std.fs.cwd().createFile(try site.path(name), .{});
        defer file.close();

        const zeros = [_]u8{0} ** (64 * 1024);
        while (try site.free() >= (free_mb + 1) * MiB) try file.writeAll(&zeros);
    }

    pub fn free(site: *Site) !u64 {
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = &.{ "stat", "-f", "-c", "%a %S", try site.path(".") },
        });
        var fields = std.mem.tokenizeAny(u8, result.stdout, " \n");
        const blocks = try std.fmt.parseInt(u64, fields.next().?, 10);
        return blocks * try std.fmt.parseInt(u64, fields.next().?, 10);
    }
};

const files_words = "Delete no file whose name begins with the database's: saved rows are in them";
pub const backup_words = "put your last backup in its place: `kissly restore --as=<site|trial> " ++
    "--data=$DATA " ++
    "<your backup>` (`site` when this database is the site from now on, `trial` for a copy to " ++
    "look at). It keeps what is there now, in a folder beside it";
const restore_words = backup_words ++ "\n";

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
        try site.refused(&.{}, "error[disk_full]: the disk of $DATA/site.db is almost " ++
            "full: " ++ std.fmt.comptimePrint("{d}", .{free_mb}) ++ " MB are free\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a server starts with 64 MB free or more, so that it does not fail in the " ++
            "middle of a save. Nothing is wrong with the database\n" ++
            "  = help: make room on that disk (`df -h` shows what is free), then start again. " ++
            files_words ++ "\n");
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
        "failed is not kept. Make room and start again, or keep fewer, with failures_max in " ++
        ".framework: 256 take 130 MB\n") != null);

    // What it names is what works.
    try site.settings("failures_max = 32\n");
    try site.start(&.{});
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
    const db = try site.path("site.db");
    const whole = try std.fs.cwd().readFileAlloc(site.arena(), db, 1024 * MiB);
    const db_wal = try site.path("site.db-wal");
    const wal = try std.fs.cwd().readFileAlloc(site.arena(), db_wal, 1024 * MiB);

    // The first page is whole and the rest is not: the header is read,
    // the schema's tables are not.
    try std.fs.cwd().deleteFile(db_wal);
    const damaged = try site.arena().dupe(u8, whole);
    if (damaged.len > 4096) @memset(damaged[4096..], 0xaa);
    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = damaged });
    try site.refused(&.{}, "error[database_damaged]: $DATA/site.db is damaged\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: database disk image is malformed\n" ++
        "  = why: part of the file is not what SQLite wrote: the disk changed it, or a program " ++
        "wrote over it\n" ++
        "  = help: " ++ restore_words);

    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = "a page of text, " ** 512 });
    try site.refused(&.{}, "error[not_a_database]: $DATA/site.db is not a database\n" ++
        "  = saved: nothing was changed\n" ++
        "  = cause: file is not a database\n" ++
        "  = why: the file does not begin as an SQLite database does: another file is in its " ++
        "place, or its beginning was written over\n" ++
        "  = help: if this is the wrong folder, correct --data. If it is the right one, " ++
        restore_words);

    // The right files again: every save is there.
    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = whole });
    try std.fs.cwd().writeFile(.{ .sub_path = db_wal, .data = wal });
    // Root may write to any file.
    if (std.os.linux.geteuid() != 0) {
        try std.posix.fchmodat(std.posix.AT.FDCWD, db, 0o444, 0);
        try site.refused(&.{}, "error[database_not_writable]: this user may not write " ++
            "$DATA/site.db\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the server saves to the database, and to files it makes beside it\n" ++
            "  = help: `ls -la $DATA` says whose they are, and what may be done with them. If " ++
            "the disk is read-only, `findmnt -T $DATA` says so\n");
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
        try site.path("site.db-shm"),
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
    const words = try std.fmt.allocPrint(site.arena(), "error[database_locked]: " ++
        "$DATA/site.db is locked by another program: {s} (process {d})\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: something other than a server holds it: the sqlite3 tool with a transaction " ++
        "open, or a backup being made\n" ++
        "  = help: end it, then start again\n", .{
        std.mem.trimRight(u8, comm, "\n"), std.os.linux.getpid(),
    });
    try site.refused(&.{}, words);
    const none = std.mem.zeroInit(std.posix.Flock, .{ .type = std.posix.F.UNLCK });
    _ = try std.posix.fcntl(shm.handle, std.posix.F.SETLK, @intFromPtr(&none));
    try site.start(&.{});
    try site.saved_check();
}

const none_words = "  = saved: nothing was changed\n" ++
    "  = why: a start never makes a database: a disk that is not mounted, or a " ++
    "name typed wrong, would be a new, empty site\n";

test "create: once, and a start opens that database and makes none" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    // The folder is there and no database is: a disk that was not mounted.
    try site.refused(&.{}, "error[database_missing]: there is no database in $DATA\n" ++
        none_words ++ "  = help: if the site ran before, its database is in another place: " ++
        "mount its disk, or correct --data. For a new site, once: `kissly create " ++
        "--data=$DATA`\n");
    const root = site.folder;
    site.folder = try std.fs.path.join(site.arena(), &.{ root, "shop" });
    const said = try site.start_said(&.{}) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(try std.mem.replaceOwned(
        u8,
        site.arena(),
        "error[folder_missing]: the folder $DATA is not there\n" ++ none_words ++
            "  = help: mount the disk, or correct --data. For a new site, once: `kissly " ++
            "create --data=$DATA`\n",
        "$DATA",
        site.folder,
    ), said);
    // A folder in a folder that is not there is a name typed wrong.
    const deeper = try std.fs.path.join(site.arena(), &.{ site.folder, "data" });
    const deeper_flag = try std.fmt.allocPrint(site.arena(), "--data={s}", .{deeper});
    _ = try site.expect_run(&.{ "create", deeper_flag }, 1);
    try testing.expectError(error.FileNotFound, std.fs.cwd().access(site.folder, .{}));

    const made = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
    // The whole command, and the last thing said. The shop's handlers are
    // Zig, and need none after `--`; a TypeScript project's do, and what is
    // said there is run (`project_tests_start.zig`).
    const command = try std.fmt.allocPrint(site.arena(), "SECRET_KEY (once: " ++
        "`openssl rand -hex 16` makes one, to keep):\n" ++
        "  {s} start --address=127.0.0.1 --port=3000 --data={s}\n", .{ server_exe, site.folder });
    try testing.expect(std.mem.endsWith(u8, made, command));
    const folder_stat = try std.fs.cwd().statFile(site.folder);
    try testing.expectEqual(@as(u32, 0o700), folder_stat.mode & 0o777);
    // One file, whole: nothing is left of the making.
    const files = try site.files_read();
    try testing.expect(std.mem.startsWith(u8, files, "site.db "));
    try testing.expectEqual(@as(usize, 0), std.mem.count(u8, files, "\n"));

    try site.start(&.{});
    try site.save_many(20);
    try site.kill();
    const create = [_][]const u8{ "create", try site.data_flag() };
    try site.expect_refused(&create, "error[database_exists]: $DATA holds a database already\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: create makes a new one, once, and never in the place of another\n" ++
        "  = help: to run the site on it, give `start` this folder, with --data=$DATA. For " ++
        "another site, take another folder\n");
    try site.start(&.{});
    try site.saved_check();
}

test "start: a deleted database is not made again, and what is left of it is kept" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(20);
    try site.kill();
    const db = try site.path("site.db");
    const aside = try site.path("aside");
    const words = "error[database_gone]: the database of $DATA is gone, and files of it are " ++
        "still there\n" ++
        "  --> $DATA/site.db-wal\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: something deleted or moved site.db alone. Saved rows may be in what is " ++
        "left\n" ++
        "  = help: " ++ backup_words ++ ". For a new site, take another folder\n";
    try std.fs.cwd().rename(db, aside);
    try site.refused(&.{}, words);
    try site.expect_refused(&.{ "create", try site.data_flag() }, words);

    // Emptied: SQLite would take it for a new one, and delete its -wal.
    try std.fs.cwd().writeFile(.{ .sub_path = db, .data = "" });
    try site.refused(&.{}, "error[database_empty]: $DATA/site.db is empty\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a database never is: something cut the file\n" ++
        "  = help: " ++ restore_words);
    try std.fs.cwd().rename(aside, db);
    try site.start(&.{});
    try site.saved_check();
}

test "start: the files of a database are its user's alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const db = try site.path("site.db");
    const names = [_][]const u8{ "", "-wal", "-shm", ".wal", ".failures" };
    try testing.expectEqual(@as(u32, 0o600), (try std.fs.cwd().statFile(db)).mode & 0o777);
    // Those the server makes, and then those a tool put there for all to
    // read: a backup taken back with `cp`.
    for (0..2) |_| {
        try site.start(&.{});
        try testing.expect(try site.save());
        for (names) |name| {
            const file = try std.mem.concat(site.arena(), u8, &.{ db, name });
            errdefer std.debug.print("{s}\n", .{file});
            const mode = (try std.fs.cwd().statFile(file)).mode & 0o777;
            try testing.expectEqual(@as(u32, 0o600), mode);
        }
        try site.kill();
        for (names) |name| {
            const file = try std.mem.concat(site.arena(), u8, &.{ db, name });
            try std.posix.fchmodat(std.posix.AT.FDCWD, file, 0o644, 0);
        }
    }
}

test "create: killed at any moment it leaves no database or a whole one" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    var prng = stdx.PRNG.from_seed_testing();
    const root = site.folder;
    var whole: u32 = 0;
    for (0..40) |round| {
        site.folder = try std.fmt.allocPrint(site.arena(), "{s}/{d}", .{ root, round });
        var create = std.process.Child.init(
            try site.command(&.{ "create", try site.data_flag() }),
            site.arena(),
        );
        create.stdout_behavior = .Ignore;
        create.stderr_behavior = .Ignore;
        try create.spawn();
        std.time.sleep(prng.int_inclusive(u64, 60 * std.time.ns_per_ms));
        std.posix.kill(create.id, std.posix.SIG.KILL) catch {};
        _ = try create.wait();

        const db = try site.path("site.db");
        if (std.fs.cwd().access(db, .{})) |_| {
            whole += 1;
        } else |_| {
            const said = try site.start_said(&.{}) orelse return error.TestUnexpectedResult;
            try testing.expect(std.mem.indexOf(u8, said, "is not there") != null or
                std.mem.indexOf(u8, said, "there is no database in") != null);
            _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
        }
        site.saved_count = 0;
        try site.start(&.{});
        try site.save_many(1);
        try site.saved_check();
        try site.kill();
    }
    errdefer std.debug.print("{d} of 40 were made before the kill\n", .{whole});
    try testing.expect(whole < 40);
}

test "create: of many at once, one makes the database" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    var creates: [6]std.process.Child = undefined;
    for (&creates) |*create| {
        create.* = std.process.Child.init(
            try site.command(&.{ "create", try site.data_flag() }),
            site.arena(),
        );
        create.stdout_behavior = .Ignore;
        create.stderr_behavior = .Ignore;
        try create.spawn();
    }
    var made: u32 = 0;
    for (&creates) |*create| {
        const term = try create.wait();
        try testing.expect(term == .Exited);
        if (term.Exited == 0) made += 1 else try testing.expectEqual(@as(u8, 1), term.Exited);
    }
    try testing.expectEqual(@as(u32, 1), made);
    try site.start(&.{});
    try site.save_many(1);
    try site.saved_check();
}

test "start: a place where the data would be lost is refused, by create too" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    // A project, by the server it was built with, and by the folder the
    // command is given in.
    const root = site.folder;
    const bin = try site.path("project/framework/bin");
    try std.fs.cwd().makePath(bin);
    const server = try std.fs.path.join(site.arena(), &.{ bin, "server" });
    try std.fs.cwd().copyFile(server_exe, std.fs.cwd(), server, .{});
    const server_real = try std.fs.cwd().realpathAlloc(site.arena(), server_exe);
    const project = try site.path("project");
    const words = try std.fmt.allocPrint(site.arena(), "is inside the project, {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: a deployment puts a new project in the place of the old one, and the data " ++
        "would go with it\n" ++
        "  = help: take a folder of its own, as /var/lib/shop\n", .{
        project,
    });
    const cases = [_]struct { program: []const u8, cwd: []const u8 }{
        .{ .program = server, .cwd = root },
        .{ .program = server_real, .cwd = project },
    };
    const in_project = try std.fmt.allocPrint(site.arena(), "--data={s}", .{
        try site.path("project/data"),
    });
    for (cases) |case| {
        const result = try std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = &.{ case.program, "create", in_project },
            .cwd = case.cwd,
        });
        errdefer std.debug.print("{s}\n", .{result.stderr});
        try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        try testing.expect(std.mem.endsWith(u8, result.stderr, words));
    }

    // The same server, its file replaced after it was started and before it
    // asked for its own path: here deleted before it runs, which Linux says
    // the same way. The shell holds the file open, and becomes it.
    const script = "exec 9<\"$0\" && rm \"$0\" && exec /proc/self/fd/9 create \"$1\"";
    const replaced = try std.process.Child.run(.{
        .allocator = site.arena(),
        .argv = &.{ "sh", "-c", script, server, in_project },
        .cwd = root,
    });
    errdefer std.debug.print("{s}\n", .{replaced.stderr});
    try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, replaced.term);
    try testing.expect(std.mem.endsWith(u8, replaced.stderr, words));

    // Memory: `/tmp` of many machines, and `/dev/shm` of all.
    var memory: Site = undefined;
    try memory.init_empty(100);
    defer memory.deinit();

    const memory_words = "error[data_in_memory]: $DATA is in memory (tmpfs), not on a disk\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: everything in it is gone when the machine or the container stops\n" ++
        "  = help: take a folder on a disk\n";
    const data = try std.fmt.allocPrint(memory.arena(), "--data={s}", .{memory.folder});
    try memory.expect_refused(&.{ "create", data }, memory_words);
    // What a benchmark makes there, and deletes: its seed and its copies.
    // The site's data is refused all the same, and so is a start on it.
    const copy = try std.fmt.allocPrint(memory.arena(), "--data={s}/copy", .{memory.folder});
    const seed = try std.fmt.allocPrint(memory.arena(), "--data={s}/seed", .{memory.folder});
    const seed_backup = try memory.path("seed.backup");
    try memory.env.put("FRAMEWORK_DATA_THROWN_AWAY", "1");
    _ = try memory.expect_run(&.{ "create", seed }, 0);
    _ = try memory.expect_run(&.{ "backup", seed, seed_backup }, 0);
    _ = try memory.expect_run(&.{ "restore", "--as=trial", copy, seed_backup }, 0);
    for ([_][]const []const u8{
        &.{ "restore", "--as=site", copy, seed_backup },
        &.{ "start", "--address=127.0.0.1", "--port=0", copy },
    }) |arguments| {
        const said = try memory.expect_run(arguments, 1);
        try testing.expect(std.mem.indexOf(u8, said, "error[data_in_memory]: ") != null);
    }
    memory.env.remove("FRAMEWORK_DATA_THROWN_AWAY");
    const refused = try memory.expect_run(&.{ "restore", "--as=trial", copy, seed_backup }, 1);
    try testing.expect(std.mem.indexOf(u8, refused, "error[data_in_memory]: ") != null);
    try memory.expect_refused(&.{ "start", "--address=127.0.0.1", "--port=0", data }, memory_words);

    // With a database in it, nobody is sent to move the files by hand.
    try memory.start(&.{});
    try memory.save_many(1);
    try memory.kill();
    try memory.expect_refused(&.{ "start", "--address=127.0.0.1", "--port=0", data }, "error" ++
        "[data_in_memory]: $DATA is in memory (tmpfs), not on a disk\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: everything in it is gone when the machine or the container stops\n" ++
        "  = help: take a folder on a disk. The database that is here gets there in two " ++
        "steps: `kissly backup --data=$DATA shop.db`, then `kissly restore --as=<site|trial> " ++
        "--data=<new folder> shop.db`\n");
}

/// A command run by the root of a namespace whose other users are those
/// this machine gives to this user (`/etc/subuid`). Skipped without any.
fn run_namespaced(site: *Site, options: []const []const u8, script: []const u8) !struct {
    stdout: []const u8,
    stderr: []const u8,
} {
    const server = try std.fs.cwd().realpathAlloc(site.arena(), server_exe);
    const result = std.process.Child.run(.{
        .allocator = site.arena(),
        .argv = try std.mem.concat(site.arena(), []const u8, &.{
            &.{"unshare"}, options, &.{ "sh", "-c", script, server, site.folder },
        }),
        .env_map = &site.env,
    }) catch return error.SkipZigTest;
    if (std.mem.startsWith(u8, result.stderr, "unshare:")) return error.SkipZigTest;
    return .{ .stdout = result.stdout, .stderr = result.stderr };
}

test "start: another user's file is refused, and a folder only when it cannot be written" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    // User 2, in group 5 and not in it, and a folder of user 1 that group
    // 5 may write. A server that serves is stopped after a while: 124.
    const script =
        \\setpriv --reuid 2 --regid 2 --clear-groups true 2>/dev/null || { echo denied; exit; }
        \\cd / && mkdir "$1/shop" && chown 1:5 "$1/shop" && chmod 2770 "$1/shop"
        \\as() { timeout 3 setpriv --reuid 2 --regid 2 "$@"; echo "exit $?"; }
        \\as --groups 5 "$0" create --data="$1/shop" | grep exit
        \\as --groups 5 "$0" start --address=127.0.0.1 --port=0 --data="$1/shop" 2>&1 | grep exit
        \\as --clear-groups "$0" create --data="$1/shop"
        \\as --clear-groups "$0" start --address=127.0.0.1 --port=0 --data="$1/shop"
        \\chown 1 "$1/shop/site.db"
        \\as --groups 5 "$0" start --address=127.0.0.1 --port=0 --data="$1/shop"
        \\chown -R 0:0 "$1/shop"
    ;
    const result = try run_namespaced(&site, &.{ "--map-auto", "-r" }, script);
    // The machine makes the namespace and gives its root no power over
    // the other users (AppArmor, on Ubuntu 24.04).
    if (std.mem.eql(u8, result.stdout, "denied\n")) return error.SkipZigTest;
    errdefer std.debug.print("{s}{s}\n", .{ result.stdout, result.stderr });
    try testing.expectEqualStrings("exit 0\nexit 124\nexit 1\nexit 1\nexit 1\n", result.stdout);
    site.folder = try std.fs.path.join(site.arena(), &.{ site.folder, "shop" });
    const folder_words = "error[folder_other_user]: the folder $DATA belongs to user 1, and " ++
        "this one, 2, may not write in it\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the server makes files beside the database\n" ++
        "  = help: run the command as user 1, or let this one write in the folder, by its group " ++
        "or as its owner: `chown 2 $DATA`\n";
    const file_words = "error[file_other_user]: $DATA/site.db belongs to another user: 1, " ++
        "and this one is 2\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: that user can change or take away what the server saves, and files this one " ++
        "makes there are not that user's to read\n" ++
        "  = help: run the command as user 1, or give this one the database's files: `chown 2 " ++
        "$DATA/site.db*`\n";
    const words = folder_words ++
        folder_words ++
        file_words;
    const expected = try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", site.folder);
    try testing.expectEqualStrings(expected, result.stderr);
    try site.start(&.{});
    try site.save_many(1);
}

test "start: a container's own files are refused, and dev's database may be there" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    const script =
        \\cd "$1" && mkdir image written work root &&
        \\mount -t overlay o -o lowerdir=image,upperdir=written,workdir=work root || exit 9
        \\timeout 20 "$0" create --data="$1/root/shop"; echo "exit $?"
        \\export FRAMEWORK_DATA_THROWN_AWAY=1
        \\timeout 20 "$0" create --data="$1/root/seed" >/dev/null; echo "exit $?"
        \\timeout 20 "$0" start --address=127.0.0.1 --port=0 --data="$1/root"; echo "exit $?"
        \\timeout 3 "$0" start --development --port=0 --data="$1/root" 2>&1 | grep -cF "error["
        \\ls root
        \\chmod -R u+rwx work
    ;
    const result = try run_namespaced(&site, &.{"-Urm"}, script);
    errdefer std.debug.print("{s}{s}\n", .{ result.stdout, result.stderr });
    // A kernel that lets no user mount one.
    if (std.mem.startsWith(u8, result.stderr, "mount:")) return error.SkipZigTest;
    const words = "error[data_in_container]: $DATA is in the container's own files (overlayfs), " ++
        "not on a volume\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: they are deleted with the container, and the next one starts without them\n" ++
        "  = help: mount a volume, and name it with --data: `docker run -v shop-data:/data`, " ++
        "then --data=/data\n";
    const root = try std.fs.path.join(site.arena(), &.{ site.folder, "root" });
    const shop = try std.fs.path.join(site.arena(), &.{ root, "shop" });
    try testing.expectEqualStrings(try std.mem.concat(site.arena(), u8, &.{
        try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", shop),
        try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", root),
    }), result.stderr);
    // The port of the one that serves, killed by its time, and no error.
    try testing.expect(std.mem.startsWith(u8, result.stdout, "exit 1\nexit 0\nexit 1\n0\n"));
    try testing.expect(std.mem.indexOf(u8, result.stdout, "site.db\n") != null);
}

/// Whether the process has a lock of `kind` on the file, by /proc/locks.
/// One read can miss a lock that is held, when others end meanwhile
/// (`locks_reads_max`, dte/disk.zig): it is read again.
fn lock_held(arena: std.mem.Allocator, kind: []const u8, pid: i32, path: []const u8) !bool {
    const inode = (try std.fs.cwd().statFile(path)).inode;
    const holder = try std.fmt.allocPrint(arena, " {d} ", .{pid});
    const file = try std.fmt.allocPrint(arena, ":{d} ", .{inode});
    for (0..16) |_| {
        const locks = try std.fs.cwd().readFileAlloc(arena, "/proc/locks", MiB);
        var lines = std.mem.splitScalar(u8, locks, '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, kind) == null) continue;
            if (std.mem.indexOf(u8, line, holder) == null) continue;
            if (std.mem.indexOf(u8, line, file) != null) return true;
        }
    }
    return false;
}

test "start: one server on a database, by whatever name it is reached" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init_empty(null);
    defer site.deinit();

    const root = site.folder;
    site.folder = try std.fs.path.join(site.arena(), &.{ root, "shop" });
    _ = try site.expect_run(&.{ "create", try site.data_flag() }, 0);
    try site.start(&.{});
    try site.save_many(5);

    // A link to the folder, the same file by a hard link in another, and
    // the folder mounted at another place, as two containers have it.
    const link = try std.fs.path.join(site.arena(), &.{ root, "link" });
    const hard = try std.fs.path.join(site.arena(), &.{ root, "hard" });
    const mount = try std.fs.path.join(site.arena(), &.{ root, "mount" });
    const db = try site.path("site.db");
    const hard_db = try std.fs.path.join(site.arena(), &.{ hard, "site.db" });
    try std.posix.symlink(site.folder, link);
    try std.posix.mkdir(hard, 0o700);
    try std.posix.mkdir(mount, 0o700);
    try std.posix.link(db, hard_db);
    for ([_][]const u8{ site.folder, link, hard, mount }) |name| {
        const data = try std.fmt.allocPrint(site.arena(), "--data={s}", .{name});
        const start = [_][]const u8{ "start", "--address=127.0.0.1", "--port=0", data };
        const said = try site.expect_run_mounted(&start, mount);
        const words = try std.fmt.allocPrint(site.arena(), "error[database_in_use]: " ++
            "{s}/site.db is in use by another server, process {d}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: two servers would write one database and one log\n" ++
            "  = help: stop the other one first\n", .{
            name, site.server.?.id,
        });
        try testing.expectEqualStrings(words, said);
        // A reset says the folder itself, whatever link led to it.
        try site.settings(try std.fmt.allocPrint(site.arena(), "data = {s}\n", .{name}));
        const said_reset = try site.expect_run_mounted(&.{"reset"}, mount);
        const in_use = "/site.db is in use by another server, process ";
        try testing.expect(std.mem.indexOf(u8, said_reset, in_use) != null);
    }
    // SQLite's own locks are the server's still: nothing of it opened the
    // file and closed it, which would have dropped them.
    const pid = site.server.?.id;
    try testing.expect(try site.save());
    try testing.expect(try lock_held(site.arena(), "FLOCK", pid, db));
    try testing.expect(try lock_held(site.arena(), "POSIX", pid, db));
    try site.saved_check();
    try site.kill();

    // No server on it, and two names still.
    const said = try site.start_said(&.{}) orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.indexOf(u8, said, "has another name too: a hard link") != null);
    try std.posix.unlink(hard_db);
    try site.start(&.{});
    try site.saved_check();
}

test "start: no key, a key everybody can read and a short one are refused, but for dev's" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const why = "  = saved: nothing was changed\n" ++
        "  = why: the server signs with it who is signed in, so whoever knows it can " ++
        "sign in as anyone";
    const help = "  = help: `openssl rand -hex 16` makes one, of 32 bytes. Give it to the " ++
        "server as SECRET_KEY, in its environment, and keep it: with another key everyone is " ++
        "signed out";
    const Case = struct { key: ?[]const u8, words: []const u8 };
    const cases = [_]Case{
        .{
            .key = null,
            .words = "error[secret_key_missing]: the server has no secret key: SECRET_KEY is " ++
                "not set\n" ++ why ++ ", and without one it would use a key that is in our " ++
                "source\n" ++ help ++ ". To try the server on data to be thrown away, start it " ++
                "with --development, which needs none\n",
        },
        .{
            .key = "framework-dev-default-key-0!!!!!",
            .words = "error[secret_key_known]: SECRET_KEY is the key of `kissly dev`, which " ++
                "is no secret\n" ++ why ++ ", and this one is in our source\n" ++ help ++
                "\n",
        },
        .{
            .key = "too-short",
            .words = "error[secret_key_size]: SECRET_KEY has 9 bytes, and has to have 32\n" ++
                why ++ ", and a short one can be guessed\n" ++ help ++ "\n",
        },
    };
    for (cases) |case| {
        site.env.remove("SECRET_KEY");
        if (case.key) |key| try site.env.put("SECRET_KEY", key);
        try site.refused(&.{}, case.words);
    }
    // On data to be thrown away it starts, and says which it uses.
    site.env.remove("SECRET_KEY");
    try site.start(&.{"--development"});
    const said = try site.kill_said();
    try testing.expect(std.mem.startsWith(u8, said, "info(main): SECRET_KEY not set"));
}

test "trace: a server that cannot write in its folder says which, and why" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    // Mounted read-only, as systemd's ProtectSystem= does: it was said to
    // be "Unexpected".
    const script =
        \\cd "$1" && mkdir version && mount --bind version version || exit 9
        \\mount -o remount,bind,ro version || { echo denied; exit; }
        \\cd version && timeout 20 "$0" start --address=127.0.0.1 --port=0 \
        \\  --data="$1" --trace --trace-max=1mb \
        \\  2>"$1/log" >"$1/port"; echo "exit $?"; grep -A9 "^error" "$1/log"
        \\timeout 20 "$0" start --address=127.0.0.1 --port=0 --data="$1" >"$1/port" 2>"$1/log" & server=$!
        \\for i in $(seq 200); do [ -s "$1/port" ] && break; sleep 0.05; done
        \\timeout 10 "$0" trace --port="$(cat "$1/port")" --seconds=5 --file-max=1mb 2>&1; echo "exit $?"
        \\kill $server
    ;
    const result = try run_namespaced(&site, &.{"-Urm"}, script);
    errdefer std.debug.print("{s}{s}\n", .{ result.stdout, result.stderr });
    if (std.mem.eql(u8, result.stdout, "denied\n")) return error.SkipZigTest;
    const words = "error[trace_unmade]: the server could not make the trace's file in " ++
        "$DATA/version\n" ++
        "  = cause: Read-only file system (EROFS)\n" ++
        "  = why: the server writes it in the folder it was started in, and that folder can " ++
        "only be read by it\n" ++
        "  = help: let the server write there, and start it again. The disk may be mounted " ++
        "read-only (`findmnt -T $DATA/version`), or, under systemd, the service's file may say " ++
        "so (ReadWritePaths= lets it write in a folder)\n";
    const said = try std.mem.replaceOwned(u8, site.arena(), words, "$DATA", site.folder);
    const once = try std.mem.concat(site.arena(), u8, &.{ "exit 1\n", said });
    try testing.expect(std.mem.startsWith(u8, result.stdout, once));
    const asked = try std.mem.concat(site.arena(), u8, &.{ "...\n", said, "exit 1\n" });
    try testing.expect(std.mem.endsWith(u8, result.stdout, asked));
}
