//! Whether this machine has the memory to compile a server, asked before
//! the compiler is started.
//!
//! Compiling takes several times the memory the site runs in. On a rented
//! machine with 1 GB and no swap (2026-12-28) the system ended the build
//! with not a word of ours, and with a little more it did not end it: the
//! machine read the compiler's own pages from the disk again and again,
//! and answered nobody, ssh neither, for the 17 minutes it was watched.
//! So it is said before, while the terminal still answers.
//!
//! What is free is what the system says a program can have without another
//! being ended: `MemAvailable`, which counts files it can let go of, and
//! the swap that is not used, both in /proc/meminfo. A container is told
//! the whole machine's there. Its own limit is its control group's
//! (version 2), or that of a group above it: the least of all of them is
//! what counts. What cannot be read limits nothing: another system, or
//! control groups of version 1, and the build goes on.

const std = @import("std");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;

const MiB = 1024 * 1024;

/// Under this the build is refused, if none ever succeeded here.
/// Measured 2026-12-28 with Linux's control groups, one processor, no swap,
/// the project `new` makes. Held to 700 MB, neither came through: the
/// system ended `dev`'s compiler after a minute, and `build`'s after 11 of
/// reading its own pages again; held to 600 MB, `build` was not done after
/// 15. Held to 800 MB, `dev` came through and `build` was ended; held to
/// 900 MB, `build` did too. The machine that stopped answering had 632 to
/// 699 MB free. What is refused is to be sure to fail, so this is not more.
pub const refused_below = 700 * MiB;

/// Under this the build is warned of, and goes on.
/// The most any of the three took with no limit, the same day: `build`
/// 1,080 MB, `dev` 1,000 MB, `check` 1,140 MB, of which the compiler itself
/// is about 900 MB. The rest is files and the program that runs it. One job
/// at a time (`zig build -j1`) saves nothing: the compiler is one process
/// from its start to its end.
pub const warned_below = 1200 * MiB;

pub const Free = struct {
    memory: u64,
    swap: u64,
    /// The least is a control group's, and not the machine's.
    group: bool,

    pub fn total(free: Free) u64 {
        return free.memory + free.swap;
    }
};

pub const Answer = enum { enough, little, too_little };

/// `succeeded`: a build of this program did, on this machine. Then one may
/// again, as when nothing changed and nothing is compiled: it is warned of
/// and never refused.
pub fn answer(free: Free, succeeded: bool) Answer {
    comptime assert(refused_below < warned_below);
    if (free.total() >= warned_below) return .enough;
    if (free.total() >= refused_below or succeeded) return .little;
    return .too_little;
}

/// What is free for this process. Null: this system does not say.
pub fn read(arena: std.mem.Allocator) ?Free {
    const meminfo = file_read(arena, "/proc/meminfo") orelse return null;
    var free = Free{
        .memory = meminfo_field(meminfo, "MemAvailable") orelse return null,
        .swap = meminfo_field(meminfo, "SwapFree") orelse 0,
        .group = false,
    };
    const groups = file_read(arena, "/proc/self/cgroup") orelse return free;
    var path = group_path(groups) orelse return free;
    // This group and each above it, to the root, whose name is empty. As
    // many turns as the path has parts.
    while (true) {
        const folder = std.fmt.allocPrint(arena, "/sys/fs/cgroup{s}", .{path}) catch return free;
        group_take(arena, &free, folder);
        if (path.len == 0) return free;
        path = path[0..std.mem.lastIndexOfScalar(u8, path, '/').?];
    }
}

fn group_take(arena: std.mem.Allocator, free: *Free, folder: []const u8) void {
    if (group_number(arena, folder, "memory.max")) |max| {
        const used = group_number(arena, folder, "memory.current") orelse 0;
        // Files the group read, which it is given back before it is out of
        // memory: `memory.current` counts them.
        const stat = group_file(arena, folder, "memory.stat") orelse "";
        const files = (stat_field(stat, "inactive_file") orelse 0) +
            (stat_field(stat, "active_file") orelse 0);
        const left = @min(max, max -| used + files);
        if (left < free.memory) {
            free.memory = left;
            free.group = true;
        }
    }
    if (group_number(arena, folder, "memory.swap.max")) |max| {
        const used = group_number(arena, folder, "memory.swap.current") orelse 0;
        free.swap = @min(free.swap, max -| used);
    }
}

/// `text` is /proc/self/cgroup: the path on the line of version 2, "0::".
/// The root's is empty.
fn group_path(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "0::/")) continue;
        return std.mem.trimRight(u8, line["0::".len..], "/");
    }
    return null;
}

/// Null when it is not there, or is "max": no limit.
fn group_number(arena: std.mem.Allocator, folder: []const u8, name: []const u8) ?u64 {
    const text = group_file(arena, folder, name) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trimRight(u8, text, "\n"), 10) catch null;
}

fn group_file(arena: std.mem.Allocator, folder: []const u8, name: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ folder, name }) catch return null;
    return file_read(arena, path);
}

fn file_read(arena: std.mem.Allocator, path: []const u8) ?[]const u8 {
    return std.fs.cwd().readFileAlloc(arena, path, 256 * 1024) catch null;
}

/// "MemAvailable:   662812 kB", in bytes.
fn meminfo_field(text: []const u8, name: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, ": ");
        if (!std.mem.eql(u8, words.next() orelse continue, name)) continue;
        const number = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
        return number * 1024;
    }
    return null;
}

/// "inactive_file 1835008", in bytes.
fn stat_field(text: []const u8, name: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next() orelse continue, name)) continue;
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

/// Says it, when it is not enough: an error of the one shape, or its
/// warning, whose lines are the same.
pub fn write(writer: anytype, free: Free, said: Answer) !void {
    const lines = "  = cause: {d} MB of memory and {d} MB of swap are free{s}\n" ++
        "  = why: it takes about {d} MB. With less the system ends the compiler, or the " ++
        "machine answers nobody for a long time\n" ++
        "  = help: {s}build on another machine and copy the built project here " ++
        "(framework/guide/on-the-internet.md)\n";
    const args = .{
        free.memory / MiB,
        free.swap / MiB,
        if (free.group) ", by the limit of the container or service this runs in" else "",
        warned_below / MiB,
        if (free.group)
            "give it 2 GB (`docker run --memory=2g`), or "
        else
            "add 2 GB of swap, until the next reboot: `sudo fallocate -l 2G /swapfile && " ++
                "sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile`. " ++
                "Or end other programs, or ",
    };
    switch (said) {
        .enough => {},
        .little => try writer.print("warning: there is little memory free to compile your " ++
            "server with, and the build goes on\n" ++ lines, args),
        .too_little => try command_error.write(writer, .memory_low, "there is not enough " ++
            "memory free to compile your server with\n" ++ lines, args),
    }
}

const testing = std.testing;

test "build memory: refused only under the least, and never where a build succeeded" {
    const cases = [_]struct { u64, u64, bool, Answer }{
        .{ warned_below, 0, false, .enough },
        .{ 0, warned_below, false, .enough },
        .{ warned_below - 1, 0, false, .little },
        .{ refused_below / 2, refused_below / 2, false, .little },
        .{ refused_below - 1, 0, false, .too_little },
        .{ refused_below - 1, 0, true, .little },
        .{ 0, 0, true, .little },
        .{ warned_below, 0, true, .enough },
    };
    for (cases) |case| {
        const memory, const swap, const succeeded, const expected = case;
        const free = Free{ .memory = memory, .swap = swap, .group = false };
        try testing.expectEqual(expected, answer(free, succeeded));
    }
}

test "build memory: a machine's, and a group's limit where it is less" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const meminfo = "MemTotal:         978360 kB\nMemFree:          177152 kB\n" ++
        "MemAvailable:     647168 kB\nSwapTotal:       2457596 kB\nSwapFree:        2457084 kB\n";
    try testing.expectEqual(647168 * 1024, meminfo_field(meminfo, "MemAvailable").?);
    try testing.expectEqual(2457084 * 1024, meminfo_field(meminfo, "SwapFree").?);
    try testing.expectEqual(null, meminfo_field(meminfo, "Mem"));

    try testing.expectEqualStrings("/a/b", group_path("1:name=systemd:/x\n0::/a/b\n").?);
    try testing.expectEqualStrings("", group_path("0::/\n").?);
    try testing.expectEqual(null, group_path("5:memory:/docker/1f\n"));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const folder = try tmp.dir.realpathAlloc(arena, ".");
    const machine = Free{ .memory = 4000 * MiB, .swap = 1000 * MiB, .group = false };
    // No limit, and none of the files: nothing changes.
    var free = machine;
    group_take(arena, &free, folder);
    try testing.expectEqual(machine, free);
    try tmp.dir.writeFile(.{ .sub_path = "memory.max", .data = "max\n" });
    group_take(arena, &free, folder);
    try testing.expectEqual(machine, free);

    // 1000 MB, of which 300 are used, 100 of them files; and 50 of swap.
    const write_file = struct {
        fn write_file(dir: std.fs.Dir, name: []const u8, comptime text: []const u8, n: u64) !void {
            var buffer: [128]u8 = undefined;
            const data = try std.fmt.bufPrint(&buffer, text, .{n * MiB});
            try dir.writeFile(.{ .sub_path = name, .data = data });
        }
    }.write_file;
    try write_file(tmp.dir, "memory.max", "{d}\n", 1000);
    try write_file(tmp.dir, "memory.current", "{d}\n", 300);
    try write_file(tmp.dir, "memory.stat", "anon 7\ninactive_file 0\nactive_file {d}\n", 100);
    try write_file(tmp.dir, "memory.swap.max", "{d}\n", 60);
    try write_file(tmp.dir, "memory.swap.current", "{d}\n", 10);
    group_take(arena, &free, folder);
    try testing.expectEqual(
        Free{ .memory = 800 * MiB, .swap = 50 * MiB, .group = true },
        free,
    );
    // A machine that has less than the group may take.
    free = .{ .memory = 700 * MiB, .swap = 0, .group = false };
    group_take(arena, &free, folder);
    try testing.expectEqual(Free{ .memory = 700 * MiB, .swap = 0, .group = false }, free);
}

test "build memory: what is said has the numbers, and what to do there" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    var free = Free{ .memory = 632 * MiB, .swap = 5 * MiB, .group = false };
    try write(text.writer(), free, .enough);
    try testing.expectEqualStrings("", text.items);
    try write(text.writer(), free, .too_little);
    const has = struct {
        fn has(said: []const u8, words: []const u8) !void {
            errdefer std.debug.print("\n{s}\nhas not: {s}\n", .{ said, words });
            try testing.expect(std.mem.indexOf(u8, said, words) != null);
        }
    }.has;
    try testing.expect(std.mem.startsWith(u8, text.items, "error[memory_low]: "));
    try has(text.items, "  = cause: 632 MB of memory and 5 MB of swap are free\n");
    try has(text.items, "sudo swapon /swapfile`");
    try testing.expectEqual(null, std.mem.indexOf(u8, text.items, "the build goes on"));

    text.clearRetainingCapacity();
    free.group = true;
    try write(text.writer(), free, .little);
    try testing.expect(std.mem.startsWith(u8, text.items, "warning: "));
    try has(text.items, "are free, by the limit of the container");
    try has(text.items, "the build goes on\n");
    try has(text.items, "`docker run --memory=2g`");
    // No swap can be added from inside.
    try testing.expectEqual(null, std.mem.indexOf(u8, text.items, "swapon"));
}
