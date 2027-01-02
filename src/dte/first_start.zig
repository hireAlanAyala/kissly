//! When a server that was just started takes its first visitor.
//!
//! The server binds and listens at once, so that a port that is taken
//! ends the start at once; but the handlers' process takes a fifth of a
//! second to a second to load. Until it is ready no connection is
//! accepted: the kernel holds the callers (`constants.listen_backlog`),
//! and each is answered with a page. They got the failure page.
//!
//! Only at the first start, and only by not accepting: when every process
//! is gone later, a request gets the failure page at once, and the server
//! keeps no queue (`docs/internal/decision-first-start.md`).
//!
//! The wait is bounded. A server that people reach stops at the bound:
//! nothing it could answer is a page. A development server accepts as
//! soon as the handlers failed, or at a shorter bound, so that the
//! developer sees the page that says why.
//!
//! Pure: its owner (main.zig) says what became of the handlers, once a
//! tick, and carries out the step.

const std = @import("std");
const assert = std.debug.assert;

/// The most time from a server's start until its handlers' first process
/// is ready, on a server that people reach. Migrations are applied before
/// it begins.
///
/// What it bounds: how long callers are held with no answer, and how long
/// a start that cannot work looks like one that is slow. Why 30 s:
/// handlers take up to a second to load, and ten times that on a cold
/// disk or a small rented machine; three times that again is out of reach
/// of a start that works. It is long enough for a dozen tries
/// (`Supervisor`, 5 s apart at most), so that what is not there yet at a
/// machine's boot, and is a few seconds later, ends no start. What an
/// excess gets: the server stops, with what the handlers said last. Who
/// checks: main.zig, once a tick (`FirstStart.step`). A limit and not an
/// option: handlers that need longer to load do work that belongs in an
/// action.
///
/// The same is the most time any process started later may run before it is
/// ready (`Supervisor.Process.ready_ticks`): a process started again, or a
/// worker's, loads the same handlers on the same machine. What it bounds
/// there: how long a place is taken by a process that hangs as it loads, or
/// that the server refused and that did not exit. What an excess gets: its
/// group is killed and another is started, after a longer wait each time.
/// Who checks: `Supervisor.tick`. A development server kills none, as it
/// does not stop at its first start: it says so, once for each start. A
/// debugger may hold the process, and a save replaces it.
pub const first_start_max_ms: u32 = 30_000;

/// The same on a development server, which then accepts, so that its pages
/// say what is wrong, and does not stop: the developer saves a fix. Ten
/// times what the handlers take; `kissly dev` says at the same time
/// that they are slow.
pub const first_start_development_max_ms: u32 = 10_000;

/// When a server that people reach says that it still waits for handlers
/// whose process runs and neither failed nor said that it is ready, such as
/// one that waits, as it loads, for an answer that does not come. A failed
/// start says why at once; this one would say nothing until the bound. Five
/// times what handlers take to load: a start that works says no such line.
pub const first_start_said_ms: u32 = 5_000;

comptime {
    assert(first_start_said_ms < first_start_max_ms);
    assert(first_start_development_max_ms < first_start_max_ms);
}

pub const FirstStart = struct {
    development: bool,

    /// What became of the processes that answer requests: one is ready;
    /// or one ended before it was, and none has started since.
    pub const Handlers = enum { starting, failed, ready };

    pub const Step = enum { wait, accept, stop };

    /// `elapsed_ms` is since the server's first tick.
    pub fn step(first: FirstStart, handlers: Handlers, elapsed_ms: u64) Step {
        if (handlers == .ready) return .accept;
        if (first.development) {
            if (handlers == .failed) return .accept;
            return if (elapsed_ms < first_start_development_max_ms) .wait else .accept;
        }
        return if (elapsed_ms < first_start_max_ms) .wait else .stop;
    }
};

const testing = std.testing;

test "first start: a server that people reach waits for a process that is ready, to its bound" {
    const first: FirstStart = .{ .development = false };
    try testing.expectEqual(FirstStart.Step.wait, first.step(.starting, 0));
    // One that failed may start at the next try.
    try testing.expectEqual(FirstStart.Step.wait, first.step(.failed, 0));
    try testing.expectEqual(FirstStart.Step.wait, first.step(.failed, first_start_max_ms - 1));
    for ([_]u64{ 0, 1, first_start_max_ms, first_start_max_ms + 1 }) |elapsed_ms| {
        try testing.expectEqual(FirstStart.Step.accept, first.step(.ready, elapsed_ms));
    }
    for ([_]FirstStart.Handlers{ .starting, .failed }) |handlers| {
        try testing.expectEqual(FirstStart.Step.stop, first.step(handlers, first_start_max_ms));
    }
}

test "first start: a development server accepts at the first failure, and never stops" {
    const first: FirstStart = .{ .development = true };
    const max_ms = first_start_development_max_ms;
    try testing.expectEqual(FirstStart.Step.wait, first.step(.starting, 0));
    try testing.expectEqual(FirstStart.Step.wait, first.step(.starting, max_ms - 1));
    try testing.expectEqual(FirstStart.Step.accept, first.step(.starting, max_ms));
    for ([_]FirstStart.Handlers{ .failed, .ready }) |handlers| {
        for ([_]u64{ 0, max_ms, first_start_max_ms }) |elapsed_ms| {
            try testing.expectEqual(FirstStart.Step.accept, first.step(handlers, elapsed_ms));
        }
    }
}
