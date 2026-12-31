//! The core with a fault planted in it, for the transfer test
//! (`transfer_driver.zig`): the library's functions under the same names,
//! and one more that says which fault (`sidecar_planted_set`). A root file
//! of its own, linked only into the transfer test's second client: the
//! library a sidecar is built on (`sidecar_core.zig`) has no fault to turn
//! on, and no code for one.
//!
//! One fault at a time, by number (`shm_process.Planted`); 0 is none, and
//! this library then does what the shipped one does, a branch slower.

const std = @import("std");
const sidecar_core = @import("sidecar_core.zig");
const shm_process = @import("dte/shm_process.zig");

pub const panic = sidecar_core.panic;

var planted_now: std.atomic.Value(u8) = .init(0);

const Plant = struct {
    pub inline fn planted(comptime fault: shm_process.Planted) bool {
        return planted_now.load(.monotonic) == @intFromEnum(fault);
    }

    /// `done` was stored before the answer's bytes: wait here until the
    /// server has taken the slot back, so that what it read is certain
    /// to be the area as it was before this answer, and the fault shows
    /// at every CALL and not only when the two processes happen to meet.
    /// Bounded: a server that never looks is a test that fails anyway.
    pub fn pause(comptime point: shm_process.Pause, slot: *shm_process.Slot) void {
        if (point != .done_early) return;
        const finished = @atomicLoad(u64, &slot.header.done, .seq_cst);
        var timer = std.time.Timer.start() catch unreachable;
        while (@atomicLoad(u64, &slot.header.assignment, .seq_cst) == finished) {
            if (timer.read() > pause_ns_max) return;
            std.atomic.spinLoopHint();
        }
    }

    /// The driver looks at every slot many times a millisecond; two
    /// seconds is one that has stopped.
    const pause_ns_max = 2 * std.time.ns_per_s;
};

const Library = sidecar_core.LibraryType(Plant);

/// Plant fault `fault` (`shm_process.Planted`'s number), or none with 0.
/// Before `sidecar_open`.
fn planted_set(fault: u8) callconv(.c) void {
    if (fault != 0) _ = std.meta.intToEnum(shm_process.Planted, fault) catch
        @panic("sidecar_planted_set: not a fault's number");
    planted_now.store(fault, .monotonic);
}

comptime {
    Library.exports();
    @export(&planted_set, .{ .name = "sidecar_planted_set" });
}
