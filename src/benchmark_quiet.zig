//! Whether this computer is quiet enough for `kissly benchmark`: how much
//! of its processors other programs use, before the first round and over
//! each round, and what else slows it (a battery, a processor held at a
//! lower speed, a virtual machine whose processor others take).
//!
//! A warning and never a refusal: a busy computer alone fails nothing,
//! and a rough picture is still one. Linux only: elsewhere nothing is
//! read and nothing is said.

const std = @import("std");
const assert = std.debug.assert;

/// The share of the processors that other programs may use before the
/// warning. Measured on a desktop of 28 processors (2026-12-29): with
/// others using 9 to 20 of them (two builds and a measurement), the
/// rounds of one commit's actions were 15% to 100% apart and every
/// verdict of a commit against itself was `cannot say`. The quiet side
/// was not measured: the machine was never quiet that day. An eighth is
/// under the least use at which the verdicts were seen to go, and over
/// what a desktop does at rest (a browser, an editor); to be measured
/// again on a quiet machine.
pub const others_share_max = 0.125;

/// And never under one processor's worth: on a machine of four, half a
/// processor used by others is a browser, and is said to nobody.
pub const others_processors_min = 1.0;

/// How long the computer is watched before the first round: long enough
/// that a program at work shows in the kernel's counts (100 a second),
/// short enough to be no wait.
pub const watch_ms = 1000;

/// The programs named in the warning, at the most: by name only, never
/// their arguments, which can hold secrets.
pub const programs_named_max = 3;

/// The share of the processors' time a virtual machine may lose to its
/// host ("steal") before it is said.
pub const steal_share_max = 0.01;

/// The kernel's counts are in these, a hundredth of a second, whatever
/// its own tick is (`USER_HZ`).
const ticks_per_s = 100;

/// The first line of `/proc/stat`, in ticks: all processors together.
pub const Sample = struct {
    busy: u64,
    total: u64,
    steal: u64,
};

/// `cpu  user nice system idle iowait irq softirq steal ...`. Null: not
/// that line.
pub fn sample_read(stat: []const u8) ?Sample {
    const line = stat[0 .. std.mem.indexOfScalar(u8, stat, '\n') orelse stat.len];
    if (!std.mem.startsWith(u8, line, "cpu ")) return null;
    var words = std.mem.tokenizeScalar(u8, line["cpu ".len..], ' ');
    var counts: [8]u64 = @splat(0);
    for (&counts, 0..) |*count, index| {
        // An old kernel has no steal: the first four are always there.
        const word = words.next() orelse if (index >= 4) break else return null;
        count.* = std.fmt.parseInt(u64, word, 10) catch return null;
    }
    const idle = counts[3] + counts[4];
    const busy = counts[0] + counts[1] + counts[2] + counts[5] + counts[6] + counts[7];
    return .{ .busy = busy, .total = busy + idle, .steal = counts[7] };
}

pub const Process = struct {
    id: u32,
    parent: u32,
    /// Its time on a processor since it began, in ticks.
    ticks: u64,
    /// The kernel's name of it: 15 bytes at the most, no arguments.
    name: []const u8,
};

/// One `/proc/<pid>/stat`: `pid (name) state ppid ... utime stime ...`.
/// The name may hold spaces and brackets, so it ends at the last `)`.
pub fn process_read(stat: []const u8) ?Process {
    const open = std.mem.indexOfScalar(u8, stat, '(') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, stat, ')') orelse return null;
    if (close < open) return null;
    const id = std.fmt.parseInt(u32, std.mem.trim(u8, stat[0..open], " "), 10) catch return null;
    var words = std.mem.tokenizeScalar(u8, stat[close + 1 ..], ' ');
    // After the name: state, ppid, then nine more before utime and stime.
    _ = words.next() orelse return null;
    const parent = std.fmt.parseInt(u32, words.next() orelse return null, 10) catch return null;
    for (0..9) |_| _ = words.next() orelse return null;
    const user = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const system = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    return .{ .id = id, .parent = parent, .ticks = user + system, .name = stat[open + 1 .. close] };
}

/// How much of the processors others used between two samples.
pub const Use = struct {
    processors: u32,
    /// Processors' worth used by programs that are not the benchmark's.
    others: f64,
    /// The share of all time the host took from this virtual machine.
    steal: f64,

    pub fn busy(use: Use) bool {
        assert(use.processors > 0);
        const most = @max(
            others_processors_min,
            @as(f64, @floatFromInt(use.processors)) * others_share_max,
        );
        return use.others > most;
    }
};

/// `own_ticks`: what the benchmark's own processes used meanwhile, which
/// is taken off. More than was used at all (they are read a moment
/// apart) counts as all of it.
pub fn use_of(before: Sample, after: Sample, own_ticks: u64, processors: u32) Use {
    assert(processors > 0);
    assert(after.total >= before.total);
    assert(after.busy >= before.busy);
    const total = after.total - before.total;
    if (total == 0) return .{ .processors = processors, .others = 0, .steal = 0 };
    const busy = after.busy - before.busy;
    const others = busy - @min(own_ticks, busy);
    const count: f64 = @floatFromInt(processors);
    return .{
        .processors = processors,
        .others = @as(f64, @floatFromInt(others)) / @as(f64, @floatFromInt(total)) * count,
        .steal = @as(f64, @floatFromInt(after.steal - before.steal)) /
            @as(f64, @floatFromInt(total)),
    };
}

// ---------------------------------------------------------------------
// Reading the machine.
// ---------------------------------------------------------------------

pub fn sample_now() ?Sample {
    var buffer: [4096]u8 = undefined;
    const text = std.fs.cwd().readFile("/proc/stat", &buffer) catch return null;
    return sample_read(text);
}

pub fn processors_now() u32 {
    return @intCast(@max(1, std.Thread.getCpuCount() catch 1));
}

/// Every process there is. Bounded by the machine's processes; one that
/// ends while it is read is left out.
pub fn processes_now(arena: std.mem.Allocator) ![]Process {
    var found: std.ArrayListUnmanaged(Process) = .empty;
    var proc = std.fs.cwd().openDir("/proc", .{ .iterate = true }) catch return found.items;
    defer proc.close();

    var entries = proc.iterate();
    while (entries.next() catch null) |entry| {
        if (entry.kind != .directory) continue;
        if (!std.ascii.isDigit(entry.name[0])) continue;
        var path_buffer: [64]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "{s}/stat", .{entry.name}) catch continue;
        var buffer: [1024]u8 = undefined;
        const text = proc.readFile(path, &buffer) catch continue;
        var process = process_read(text) orelse continue;
        process.name = try arena.dupe(u8, process.name);
        try found.append(arena, process);
    }
    return found.items;
}

/// The ticks of the processes that descend from this one and still run:
/// the benchmark's server and what it started.
pub fn descendants_ticks(processes: []const Process, self: u32) u64 {
    var ticks: u64 = 0;
    for (processes) |process| {
        var parent = process.parent;
        // Bounded: a chain of parents is no longer than the processes.
        for (0..processes.len) |_| {
            if (parent == self) {
                ticks += process.ticks;
                break;
            }
            if (parent <= 1) break;
            parent = for (processes) |other| {
                if (other.id == parent) break other.parent;
            } else break;
        }
    }
    return ticks;
}

/// What this process's children that ended used, in ticks.
pub fn children_ended_ticks() u64 {
    const usage = std.posix.getrusage(std.posix.rusage.CHILDREN);
    const seconds: u64 = @intCast(usage.utime.sec + usage.stime.sec);
    const micros: u64 = @intCast(usage.utime.usec + usage.stime.usec);
    return seconds * ticks_per_s + micros * ticks_per_s / std.time.us_per_s;
}

/// The names of the programs that used the most between two readings, the
/// most first, at most `programs_named_max`; `self` is not one of them.
pub fn programs_top(
    arena: std.mem.Allocator,
    before: []const Process,
    after: []const Process,
    self: u32,
) ![]const []const u8 {
    var used: std.StringArrayHashMapUnmanaged(u64) = .empty;
    for (after) |process| {
        if (process.id == self) continue;
        const earlier: u64 = for (before) |other| {
            if (other.id == process.id) break other.ticks;
        } else 0;
        if (process.ticks <= earlier) continue;
        // Its first word: a program may write its arguments into its
        // name (`npm ci`), and those are never said.
        const word_end = std.mem.indexOfScalar(u8, process.name, ' ') orelse process.name.len;
        if (word_end == 0) continue;
        const entry = try used.getOrPutValue(arena, process.name[0..word_end], 0);
        entry.value_ptr.* += process.ticks - earlier;
    }
    const Context = struct {
        values: []const u64,
        pub fn lessThan(context: @This(), a: usize, b: usize) bool {
            return context.values[a] > context.values[b];
        }
    };
    used.sort(Context{ .values = used.values() });
    return used.keys()[0..@min(used.count(), programs_named_max)];
}

fn file_number(path: []const u8) ?u64 {
    var buffer: [64]u8 = undefined;
    const text = std.fs.cwd().readFile(path, &buffer) catch return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n"), 10) catch null;
}

/// Whether a battery of this computer is being used up.
fn on_battery() bool {
    var supplies = std.fs.cwd().openDir("/sys/class/power_supply", .{ .iterate = true }) catch
        return false;
    defer supplies.close();

    var entries = supplies.iterate();
    while (entries.next() catch null) |entry| {
        var path_buffer: [300]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "{s}/status", .{entry.name}) catch continue;
        var buffer: [32]u8 = undefined;
        const text = supplies.readFile(path, &buffer) catch continue;
        if (std.mem.startsWith(u8, text, "Discharging")) return true;
    }
    return false;
}

const frequency = "/sys/devices/system/cpu/cpu0/cpufreq/";
const throttle = "/sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count";

/// How often the first processor was slowed for its heat, since the
/// machine began. Null where Linux does not say.
pub fn throttled_now() ?u64 {
    return file_number(throttle);
}

/// Watch for `watch_ms` and say what would spoil the figures. Before the
/// benchmark starts a process of its own, so all that is used is others'.
pub fn before_write(arena: std.mem.Allocator, writer: anytype) !void {
    const first = sample_now() orelse return;
    const processes_first = try processes_now(arena);
    std.time.sleep(watch_ms * std.time.ns_per_ms);
    const second = sample_now() orelse return;
    const processes_second = try processes_now(arena);
    const self: u32 = @intCast(std.os.linux.getpid());
    const use = use_of(first, second, 0, processors_now());
    if (use.busy()) {
        try writer.print("warning: this computer is busy: other programs use {d:.0} of its {d} " ++
            "processors (", .{ use.others, use.processors });
        const names = try programs_top(arena, processes_first, processes_second, self);
        for (names, 0..) |name, index| {
            try writer.print("{s}{s}", .{ if (index == 0) "" else ", ", name });
        }
        try writer.writeAll(").\n" ++ why_help);
    }
    if (use.steal > steal_share_max) {
        try writer.print("warning: this is a virtual machine, and others take {d:.0}% of its " ++
            "processors' time.\n" ++ why_help, .{use.steal * 100});
    }
    if (on_battery()) {
        try writer.writeAll("warning: this computer runs on its battery, which slows its " ++
            "processors.\n" ++ why_help);
    }
    const speed_held = file_number(frequency ++ "scaling_max_freq");
    const speed_most = file_number(frequency ++ "cpuinfo_max_freq");
    if (speed_held != null and speed_most != null and speed_held.? < speed_most.?) {
        try writer.print("warning: this computer's processors are held at {d} of their {d} " ++
            "MHz.\n" ++ why_help, .{ speed_held.? / 1000, speed_most.? / 1000 });
    }
}

const why_help =
    "  = why: small differences between two versions cannot be seen, and will be " ++
    "`cannot say`\n" ++
    "  = help: end that and run it again, or go on for a rough picture\n";

const testing = std.testing;

/// Recorded on the desktop the limit was measured on (28 processors), a
/// second apart, with two builds running (2026-12-29).
const stat_first =
    "cpu  187180999 122922878 40538361 663175142 86566382 4218733 1868574 0 1749572 22676994\n" ++
    "cpu0 1 2 3 4\n";
const stat_busy =
    "cpu  187181481 122923061 40538432 663176773 86566756 4218744 1868578 0 1749574 22677094\n";
/// Not recorded, the machine was never quiet: the first, a second of
/// rest later (40 ticks at work of 2,800).
const stat_quiet =
    "cpu  187181029 122922878 40538371 663177902 86566382 4218733 1868574 0 1749572 22676994\n";

test "benchmark quiet: the processors others use, from two lines of the kernel" {
    const first = sample_read(stat_first).?;
    const busy = sample_read(stat_busy).?;
    const quiet = sample_read(stat_quiet).?;
    // 751 of 2,756 ticks: 7.6 of 28 processors.
    const use = use_of(first, busy, 0, 28);
    try testing.expect(use.others > 7.6 and use.others < 7.7);
    try testing.expect(use.busy());
    // 40 of 2,800: under half a processor.
    const rest = use_of(first, quiet, 0, 28);
    try testing.expect(rest.others < 0.5);
    try testing.expect(!rest.busy());
    // The benchmark's own use is taken off, and more than all is all.
    try testing.expect(!use_of(first, busy, 700, 28).busy());
    try testing.expectEqual(@as(f64, 0), use_of(first, busy, 5000, 28).others);
    // The limit: an eighth of the processors, and never under one.
    try testing.expect(!(Use{ .processors = 28, .others = 3.4, .steal = 0 }).busy());
    try testing.expect((Use{ .processors = 28, .others = 3.6, .steal = 0 }).busy());
    try testing.expect(!(Use{ .processors = 4, .others = 0.9, .steal = 0 }).busy());
    try testing.expect((Use{ .processors = 4, .others = 1.1, .steal = 0 }).busy());
    // Steal, and lines that are not the kernel's.
    const stolen = sample_read("cpu  100 0 100 700 0 0 0 100 0 0\n").?;
    try testing.expectEqual(@as(u64, 100), stolen.steal);
    try testing.expectEqual(@as(u64, 1000), stolen.total);
    try testing.expectEqual(null, sample_read("cpu0 1 2 3 4\n"));
    try testing.expectEqual(null, sample_read("cpu  1 2 x 4\n"));
    try testing.expectEqual(null, sample_read(""));
}

test "benchmark quiet: a process's line, its descendants, and the programs that use the most" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // A name with a space and a bracket, as a browser's is.
    const line = "4242 (Web Content (x)) S 4000 4242 4000 0 -1 4194560 1 0 0 0 250 50 0 0 20 0";
    const read = process_read(line).?;
    try testing.expectEqual(@as(u32, 4242), read.id);
    try testing.expectEqual(@as(u32, 4000), read.parent);
    try testing.expectEqual(@as(u64, 300), read.ticks);
    try testing.expectEqualStrings("Web Content (x)", read.name);
    try testing.expectEqual(null, process_read("4242 no name"));

    const before = [_]Process{
        .{ .id = 10, .parent = 1, .ticks = 100, .name = "zig" },
        .{ .id = 11, .parent = 1, .ticks = 100, .name = "node" },
        .{ .id = 12, .parent = 1, .ticks = 100, .name = "idle" },
        .{ .id = 20, .parent = 1, .ticks = 0, .name = "kissly" },
    };
    const after = [_]Process{
        .{ .id = 10, .parent = 1, .ticks = 150, .name = "zig" },
        .{ .id = 11, .parent = 1, .ticks = 190, .name = "node --token=x" },
        .{ .id = 12, .parent = 1, .ticks = 100, .name = "idle" },
        .{ .id = 13, .parent = 10, .ticks = 70, .name = "zig" },
        .{ .id = 14, .parent = 1, .ticks = 5, .name = "firefox" },
        .{ .id = 15, .parent = 1, .ticks = 1, .name = "sh" },
        .{ .id = 20, .parent = 1, .ticks = 900, .name = "kissly" },
        .{ .id = 21, .parent = 20, .ticks = 30, .name = "server" },
        .{ .id = 22, .parent = 21, .ticks = 12, .name = "node" },
    };
    // By name, the most first, three at the most, and never this process.
    const top = try programs_top(arena, &before, &after, 20);
    try testing.expectEqual(@as(usize, 3), top.len);
    try testing.expectEqualStrings("zig", top[0]);
    try testing.expectEqualStrings("node", top[1]);
    try testing.expectEqualStrings("server", top[2]);
    // Its server and what that started, and nothing of another's.
    try testing.expectEqual(@as(u64, 42), descendants_ticks(&after, 20));
    try testing.expectEqual(@as(u64, 70), descendants_ticks(&after, 10));
}
