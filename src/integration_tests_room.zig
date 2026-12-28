//! A running server that cannot save for a while, with the harm done to a
//! real one: its disk filled, its database locked by another program, its
//! clock set. A part of the `integration_tests.zig` binary.
//!
//! What every test holds: the server does not end, it answers its pages,
//! it says once what is wrong, it saves again by itself, and every save it
//! answered is there afterwards (`Site.saved_check`).

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const testing = std.testing;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const Site = @import("integration_tests_data.zig").Site;
const failure_page = @import("framework/failure_page.zig");

/// What the server has said, read as it says it.
const Said = struct {
    site: *Site,
    text: [64 * 1024]u8 = undefined,
    size: usize = 0,

    /// Read until it has said `words`; one that says nothing for 20
    /// seconds, or ends, fails the test.
    fn wait(said: *Said, words: []const u8) !void {
        while (std.mem.indexOf(u8, said.text[0..said.size], words) == null) {
            errdefer std.debug.print("not said: {s}\nin:\n{s}\n", .{
                words, said.text[0..said.size],
            });
            const more = try Site.said_read(&said.site.server.?, said.text[said.size..]);
            if (more == 0) return error.ServerEnded;
            said.size += more;
        }
    }

    /// Read what is there to read, and keep none of it.
    fn forget(said: *Said) !void {
        const stderr = said.site.server.?.stderr.?;
        var polled = [_]std.posix.pollfd{.{
            .fd = stderr.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        while (try std.posix.poll(&polled, 0) > 0) {
            if (try stderr.read(&said.text) == 0) return error.ServerEnded;
        }
        said.size = 0;
    }

    fn count(said: *const Said, words: []const u8) usize {
        return std.mem.count(u8, said.text[0..said.size], words);
    }
};

/// A page, which needs no save.
fn page_answered(site: *Site) !void {
    const answer = try site.request(
        "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    );
    try testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200"));
    try testing.expectEqual(null, failure_page.outcome_of(answer));
}

fn fill_remove(site: *Site, name: []const u8) !void {
    try std.fs.cwd().deleteFile(try site.path(name));
}

test "room: under 64 MB saves are refused and pages answered; at 128 MB they go on" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(400);
    defer site.deinit();

    // The failure record's room is taken at the start.
    try site.start(&.{});
    try site.save_many(20);
    var said: Said = .{ .site = &site };

    // 110 are not enough to go on with, once it has stopped.
    try site.fill("fill-a", 110);
    try site.save_many(1);
    try site.fill("fill-b", 50);
    try said.wait(" MB are free. Until 128 MB are, nothing is saved");
    for (0..5) |_| {
        try testing.expect(!try site.save());
        try page_answered(&site);
    }
    try fill_remove(&site, "fill-b");
    std.time.sleep(1500 * std.time.ns_per_ms);
    try testing.expect(!try site.save());

    try fill_remove(&site, "fill-a");
    try said.wait("saves are taken again: 6 were refused");
    try site.save_many(5);
    // On a disk in memory the server is a development's, whose failure
    // pages show their record: each has its line, where a site's server
    // has one for the first and no more (`sim_sidecar_saves.zig`).
    try testing.expectEqual(6, said.count("given up: "));
    try testing.expectEqual(6, said.count("There is no room for the database: free some"));
    try site.kill();
    try site.start(&.{});
    try site.saved_check();
}

test "room: a disk that is full under the saves themselves ends no server, and loses none" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(200);
    defer site.deinit();

    var prng = PRNG.from_seed(testing.random_seed);
    try site.settings("failures_max = 0\n");
    try site.start(&.{});
    var said: Said = .{ .site = &site };
    var refused: u32 = 0;
    for (0..6) |round| {
        try site.save_many(prng.range_inclusive(u32, 1, 40));
        // Full between two looks at the disk, a second apart: the save
        // finds it, in one file or the other, and not the server.
        std.time.sleep(prng.int_inclusive(u32, 900) * std.time.ns_per_ms);
        try fill_whole(&site, "fill-whole");
        for (0..60) |_| {
            // A line for each refusal: unread, they fill the pipe, which
            // may be one page when the machine has many, and stop it.
            try said.forget();
            if (!try site.save()) refused += 1;
        }
        try page_answered(&site);
        try testing.expect(!try site.save());
        try fill_remove(&site, "fill-whole");
        const again = try std.fmt.allocPrint(site.arena(), "saves are taken again", .{});
        while (said.count(again) == 0) {
            try said.wait(again);
            if (try site.save()) break;
            std.time.sleep(50 * std.time.ns_per_ms);
        }
        // Killed with a disk just full, now and then: one history. Every
        // third time at least: a server that finds no room again waits
        // twice as long before it tries, soon longer than `wait` does.
        if (round % 3 < 2 and prng.boolean()) continue;
        try site.kill();
        try site.start(&.{});
        try site.saved_check();
    }
    try testing.expect(refused > 0);
    try site.save_many(3);
    try site.kill();
    try site.start(&.{});
    try site.saved_check();
}

/// Not a byte is left.
fn fill_whole(site: *Site, name: []const u8) !void {
    const file = try std.fs.cwd().createFile(try site.path(name), .{});
    defer file.close();

    const zeros = [_]u8{0} ** (64 * 1024);
    while (true) file.writeAll(&zeros) catch |err| switch (err) {
        error.NoSpaceLeft => return,
        else => return err,
    };
}

/// SQLite's lock for a writer in the -shm (`WAL_WRITE_LOCK`, wal.c), held
/// by this process as the sqlite3 tool holds it.
fn lock_set(shm: std.fs.File, kind: @TypeOf(std.posix.F.WRLCK)) !void {
    const lock = std.mem.zeroInit(std.posix.Flock, .{
        .type = kind,
        .whence = std.posix.SEEK.SET,
        .start = 120,
        .len = 1,
    });
    _ = try std.posix.fcntl(shm.handle, std.posix.F.SETLK, @intFromPtr(&lock));
}

test "room: a program that locks the database is named, and stops the site once" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    try site.start(&.{});
    try site.save_many(5);
    var said: Said = .{ .site = &site };
    const shm = try std.fs.cwd().openFile(
        try site.path("tiger_web.db-shm"),
        .{ .mode = .read_write },
    );
    defer shm.close();

    try lock_set(shm, std.posix.F.WRLCK);
    var timer = try std.time.Timer.start();
    try testing.expect(!try site.save());
    const waited_ms = timer.lap() / std.time.ns_per_ms;
    try testing.expect(waited_ms >= 1000);
    var name: [16]u8 = undefined;
    const comm = try std.fs.cwd().readFile("/proc/self/comm", &name);
    try said.wait(try std.fmt.allocPrint(site.arena(), "is locked by another program: {s} " ++
        "(process {d}). It was waited for 1000 ms", .{
        std.mem.trimRight(u8, comm, "\n"), std.os.linux.getpid(),
    }));
    // Nobody waits for it again.
    for (0..10) |_| {
        try testing.expect(!try site.save());
        try page_answered(&site);
    }
    try testing.expect(timer.lap() / std.time.ns_per_ms < 1000);

    try lock_set(shm, std.posix.F.UNLCK);
    try said.wait("saves are taken again: 11 were refused");
    try site.save_many(5);
    try site.saved_check();
}

/// The server's clock, `offset` from the machine's (`+3h`), which a test
/// sets while it runs: libfaketime under the server's own calls.
const Clock = struct {
    path: []const u8,

    fn init(site: *Site) !Clock {
        const found = std.process.Child.run(.{
            .allocator = site.arena(),
            .argv = &.{ "faketime", "-f", "+0", "printenv", "LD_PRELOAD" },
        }) catch return error.SkipZigTest;
        const library = std.mem.trimRight(u8, found.stdout, "\n");
        if (library.len == 0) return error.SkipZigTest;
        const clock: Clock = .{ .path = try site.path("fill-clock") };
        try clock.set("+0");
        try site.env.put("LD_PRELOAD", library);
        try site.env.put("FAKETIME_TIMESTAMP_FILE", clock.path);
        try site.env.put("FAKETIME_NO_CACHE", "1");
        try site.env.put("FAKETIME_DONT_FAKE_MONOTONIC", "1");
        return clock;
    }

    /// One write, so that the server reads the old one or the new.
    fn set(clock: Clock, offset: []const u8) !void {
        const file = try std.fs.cwd().createFile(clock.path, .{ .truncate = false });
        defer file.close();

        var line = [_]u8{' '} ** 16;
        assert(offset.len < line.len);
        stdx.copy_disjoint(.exact, u8, line[0..offset.len], offset);
        line[offset.len] = '\n';
        try file.pwriteAll(&line, 0);
    }
};

test "clock: a save far ahead of the clock stops the next, at a start and while running" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const clock = try Clock.init(&site);
    try site.start(&.{});
    try site.save_many(3);
    var said: Said = .{ .site = &site };

    // Ahead: said, and taken.
    try clock.set("+50h");
    try said.wait("at once: this machine was paused, or its clock was set");
    try site.save_many(3);
    // Back, by less than an hour of what was saved: nothing. By more: no
    // save, until it is right.
    try clock.set("+49.5h");
    std.time.sleep(1500 * std.time.ns_per_ms);
    try site.save_many(1);
    try clock.set("+48.5h");
    try said.wait("one of the two is wrong, and until it is known which, nothing is saved");
    try testing.expect(!try site.save());
    try page_answered(&site);
    try clock.set("+50h");
    try said.wait("saves are taken again: 1 were refused");
    try site.save_many(1);

    // The same at a start, which serves.
    try site.kill();
    try clock.set("+0");
    try site.start(&.{});
    said.size = 0;
    try said.wait("start the server again with --clock-is-right=");
    try testing.expect(!try site.save());
    try page_answered(&site);
    try site.kill();
}

test "clock: a person's word that it is right holds for the day it names, and saves go on" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const clock = try Clock.init(&site);
    try clock.set("+50h");
    try site.start(&.{});
    try site.save_many(3);
    try site.kill();
    try clock.set("+0");

    // The day that is not today says nothing, and nothing is taken for it.
    try site.start(&.{"--clock-is-right=2020-02-29"});
    var said: Said = .{ .site = &site };
    try said.wait("--clock-is-right=2020-02-29 holds for that day only, and today is 20");
    try said.wait("one of the two is wrong");
    try testing.expect(!try site.save());

    // The command the server itself gives, at the end of its line.
    const words = "--clock-is-right=20";
    const at = std.mem.lastIndexOf(u8, said.text[0..said.size], words).?;
    const option = try site.arena().dupe(u8, said.text[at..][0 .. words.len + "26-12-27".len]);
    try site.kill();
    try site.start(&.{option});
    said.size = 0;
    try said.wait("saves go on from its time");
    try site.save_many(3);
    try site.kill();
    // What it saved with the right time is the last: nothing more to say.
    try site.start(&.{});
    try site.save_many(1);
    try site.saved_check();
}

test "clock: a day that is none is refused, with today's as it is written" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const said = try site.start_said(&.{"--clock-is-right=yesterday"}) orelse
        return error.TestUnexpectedResult;
    try testing.expect(std.mem.indexOf(u8, said, "--clock-is-right: a day is written " ++
        "YYYY-MM-DD, as 20") != null);
    try testing.expect(std.mem.indexOf(u8, said, ", given yesterday") != null);
}
