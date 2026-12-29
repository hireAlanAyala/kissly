//! Whether this process has one processor and no more, and giving it up.
//!
//! The server and the processes of its handlers look at shared memory
//! without a pause while a request is in flight (`shm_bus.zig`). On two
//! processors that is the fastest hand-over there is. On one, the side
//! that looks keeps the other from running, and a request moved across
//! only when Linux took the processor away, after 1 to 3 ms: 650 to 790
//! requests a second. So a process that has one processor gives it up
//! after each look that found nothing (`sched_yield`); one that has more
//! does not, and pays one branch.
//!
//! The process of the handlers does the same, on its own reading:
//! `packages/ts/native/shm.c` (`processor_one`). It takes both: with one
//! side that yields, each request still waits for the other to lose the
//! processor, about half as long as when neither does.
//!
//! Read once, at the start, and never again. What that leaves out:
//! - An affinity changed later (`taskset -p`, a container's processors
//!   changed while it runs). From many to one, the server is as slow as it
//!   was before this file, until it is started again; from one to many, it
//!   yields where it need not, a system call for each empty look.
//! - A share of the time of several processors (Docker's `--cpus=1`,
//!   systemd's `CPUQuota=`) is not one processor. Both sides run at the
//!   same time until the share is spent, and are then stopped together: a
//!   yield would hand over nothing. Nor is it as slow: 15,000 requests a
//!   second on one processor's share of two, the slowest 1% held up 54 ms.
//! - A server and a process of its handlers that somebody pins to one
//!   processor each, not the same: both yield and need not. Measured, it
//!   costs nothing that shows (31,500 requests a second, as without).
//!
//! Not in the IO layer: the simulation replaces that, and has no processor
//! to give up. Only the server's own loop (`main.zig`) calls this.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const linux = std.os.linux;

/// Elsewhere (macOS, for development) no process is held to a processor,
/// and no machine has only one.
const supported = builtin.os.tag == .linux;

/// Whether the calling thread may run on exactly one processor. A set of
/// processors given to a container (`--cpuset-cpus`) is counted too, and
/// one that is switched off is not: the kernel gives the set less those.
pub fn one() bool {
    if (!supported) return false;
    return count() == 1;
}

/// How many processors the calling thread may run on, or null when the
/// kernel does not say: on a machine with more than the 1,024 the set
/// holds it refuses (EINVAL), and that is not one. Asked directly:
/// `std.posix.sched_getaffinity` takes that refusal for impossible.
fn count() ?u32 {
    comptime assert(supported);
    var set: linux.cpu_set_t = undefined;
    const result = linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &set);
    if (linux.E.init(result) != .SUCCESS) return null;
    var processors: u32 = 0;
    for (set) |word| processors += @popCount(word);
    return processors;
}

/// Let another process that waits for this processor run now. Returns at
/// once when none does. Linux never refuses it; a sandbox that did would
/// cost the server its speed and nothing else, so what it says is not read.
pub fn yield() void {
    if (!supported) return;
    _ = linux.sched_yield();
}

const testing = std.testing;

/// Counts on a thread of its own, held to processors of the test's: the
/// other tests of this program keep theirs.
const TestThread = struct {
    set: linux.cpu_set_t,
    counted: ?u32 = null,
    one: bool = false,
    failed: bool = false,

    fn run(self: *TestThread) void {
        linux.sched_setaffinity(0, &self.set) catch {
            self.failed = true;
            return;
        };
        self.counted = count();
        self.one = one();
        yield();
    }
};

fn test_counted(set: linux.cpu_set_t) !TestThread {
    var held: TestThread = .{ .set = set };
    const thread = try std.Thread.spawn(.{}, TestThread.run, .{&held});
    thread.join();
    try testing.expect(!held.failed);
    return held;
}

test "processor: one is told from two, from the processors a thread is held to" {
    if (!supported) return error.SkipZigTest;

    var all: linux.cpu_set_t = undefined;
    const result = linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &all);
    try testing.expectEqual(linux.E.SUCCESS, linux.E.init(result));

    // The first, then the first two, of the test's own.
    var held = std.mem.zeroes(linux.cpu_set_t);
    var processors: u32 = 0;
    for (all, 0..) |word, word_index| {
        for (0..@bitSizeOf(usize)) |bit_index| {
            const bit = @as(usize, 1) << @intCast(bit_index);
            if (word & bit == 0) continue;
            held[word_index] |= bit;
            processors += 1;

            const seen = try test_counted(held);
            try testing.expectEqual(@as(?u32, processors), seen.counted);
            try testing.expectEqual(processors == 1, seen.one);
            if (processors == 2) return;
        }
    }
    // A machine with one processor: the first was all there is to hold to.
    try testing.expectEqual(@as(u32, 1), processors);
}
