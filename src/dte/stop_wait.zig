//! A stop that finishes the requests the server holds.
//!
//! At SIGTERM the server ended at once, and an update lost the answers
//! of the requests in progress: the saves were made or not, and nobody
//! was told. Now it first takes no new caller, lets go every connection
//! that holds no request, ends the live pages, and answers what it
//! holds; then, or after `stop_wait_max_ms`, it stops as it always did.
//!
//! **A stop may give answers, never safety.** The wait writes nothing
//! that a crash would not, syncs nothing, leaves no mark of a clean end
//! and waits for no worker: a kill during it is an ordinary crash, and
//! the next start reads the log as after any other. So nothing about
//! what is saved rests on it
//! (`docs/internal/decision-stop.md`).
//!
//! `StopWait` is pure, as `first_start.zig`'s machine is: its owner
//! (main.zig) says what the server still holds, once a tick, and carries
//! out the step. `ServerStopWaitType` is the server's side, as functions
//! that take the server.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

/// The most time from a stop asked (SIGTERM) until the server stops.
///
/// What it bounds: how long a stop takes, and so how long an update
/// keeps its visitors waiting before the next server has the port. Why
/// 5 s: it is the time a handler's CALL is given
/// (`protocol.sidecar_response_timeout_ms`), so every request whose
/// handler was running is answered within it, with its page or with the
/// failure page; and with the start that follows (a second or two) it
/// stays under the 10 s the guide's proxy holds a visitor for
/// (`lb_try_duration`), so a visitor who came during an update is held
/// and never told that the site is down. What an excess gets: the
/// server stops, and what it still held gets no answer, as at a kill.
/// Who checks: main.zig, once a tick (`StopWait.step`). A limit and
/// not an option: a second signal ends the wait at once.
pub const stop_wait_max_ms: u32 = 5_000;

pub const stop_wait_max_ticks: u32 = @divExact(stop_wait_max_ms, constants.tick_ms);

/// How long, from the stop asked, a connection kept open with no request
/// on it is still read before it is let go.
///
/// What it bounds: the least time a stop takes when a browser or a proxy
/// keeps a connection open, which is nearly always. Why it is there at
/// all: HTTP/1.1 gives a server no way to say that a kept connection is
/// about to end. A proxy that sends its next request as the server closes
/// has sent a request nobody reads, and answers 502; it does not send a
/// save twice. In the grace such a request is read and answered, and its
/// answer says the connection ends (`Bounds.stopping`), which a proxy
/// obeys: it calls again, is refused, and holds the request for the next
/// server. Why 100 ms: a connection in use sees its next request within
/// a few ticks, and one that saw none in ten is as idle as a connection
/// gets; measured with the guide's proxy, 20 people saving through six
/// updates lost from 0 to 9 saves to this without the grace
/// (`docs/internal/decision-stop.md`). What an excess gets: the
/// connection is let go, as one idle for its time is. Who checks:
/// main.zig, once a tick (`StopWait.idle_due`).
pub const stop_idle_grace_ms: u32 = 100;

pub const stop_idle_grace_ticks: u32 = @divExact(stop_idle_grace_ms, constants.tick_ms);

comptime {
    // Every CALL out at the stop is answered or given up within it.
    assert(stop_wait_max_ms >= @import("protocol.zig").sidecar_response_timeout_ms);
    // With the next server's start, under the guide's proxy's 10 s.
    assert(stop_wait_max_ms <= 5_000);
    // The grace is a small part of the wait.
    assert(stop_idle_grace_ms > 0);
    assert(stop_idle_grace_ms * 10 <= stop_wait_max_ms);
}

pub const StopWait = struct {
    /// The server's tick at which the stop was asked. It wraps: compared
    /// by difference alone.
    began_tick: u32,

    pub const Step = enum { wait, stop };

    /// The connections with no request have had their grace
    /// (`stop_idle_grace_ms`), and are let go from now on.
    pub fn idle_due(wait: StopWait, tick: u32) bool {
        const elapsed = tick -% wait.began_tick;
        assert(elapsed < 1 << 31);
        return elapsed >= stop_idle_grace_ticks;
    }

    /// `connections` is how many the server still has; `again`, that a
    /// second signal came.
    pub fn step(wait: StopWait, connections: u32, again: bool, tick: u32) Step {
        const elapsed = tick -% wait.began_tick;
        // Ticks only move on, and the wait is a few hundred.
        assert(elapsed < 1 << 31);
        if (again) return .stop;
        if (connections == 0) return .stop;
        return if (elapsed < stop_wait_max_ticks) .wait else .stop;
    }
};

pub fn ServerStopWaitType(comptime Server: type) type {
    return struct {
        /// The stop was asked: from here the server accepts no caller
        /// and starts no worker's run, no operation a worker's run
        /// named and no cron (`Server.Workers`). Called after a tick,
        /// which took the callers the kernel held: its owner then stops
        /// the port from taking more.
        pub fn begin(server: *Server) StopWait {
            assert(!server.stopping);
            assert(server.accepting);
            assert(server.stop == null);
            assert(!server.bounds.stopping);
            server.accepting = false;
            server.stopping = true;
            server.bounds.stopping = true;
            return .{ .began_tick = server.tick_count };
        }

        /// Once a tick while the server waits to stop, after the tick
        /// in which it began: once their grace is over (`idle_due`, and
        /// as long since the connection's own last answer),
        /// every connection that holds no request is
        /// let go, as one idle for its time is (the receive comes back
        /// with the end, or with a request that arrived meanwhile, which
        /// is then held and answered); every live page is ended, as one
        /// that lived its time is, so that its browser opens it again,
        /// on the next server. A connection with a part of a request is
        /// left to receive the rest: its client would otherwise not know
        /// whether to send it again.
        pub fn tick(server: *Server, idle_due: bool) void {
            assert(server.stopping);
            assert(!server.accepting);
            if (idle_due) server.bounds.stop_let_go(server.connections, stop_idle_grace_ticks);
            for (server.connections) |*conn| {
                if (conn.state != .streaming) continue;
                switch (server.live.place_of(server.connections, conn)) {
                    .held => |stream| server.live.end(
                        server.connections,
                        stream,
                        server.tick_count,
                    ),
                    // Ended already, and waiting for its connection.
                    .none, .ended => {},
                }
            }
        }
    };
}

const testing = std.testing;

test "stop wait: it waits while a connection is held, to its bound" {
    const wait: StopWait = .{ .began_tick = 100 };
    try testing.expectEqual(StopWait.Step.wait, wait.step(1, false, 100));
    try testing.expectEqual(StopWait.Step.wait, wait.step(128, false, 101));
    const last = 100 + stop_wait_max_ticks;
    try testing.expectEqual(StopWait.Step.wait, wait.step(1, false, last - 1));
    try testing.expectEqual(StopWait.Step.stop, wait.step(1, false, last));
    try testing.expectEqual(StopWait.Step.stop, wait.step(1, false, last + 1));
}

test "stop wait: with nothing held, or at a second signal, it stops at once" {
    const wait: StopWait = .{ .began_tick = 100 };
    try testing.expectEqual(StopWait.Step.stop, wait.step(0, false, 100));
    try testing.expectEqual(StopWait.Step.stop, wait.step(0, false, 101));
    try testing.expectEqual(StopWait.Step.stop, wait.step(7, true, 100));
    try testing.expectEqual(StopWait.Step.stop, wait.step(7, true, 101));
}

test "stop wait: a connection with no request has its grace, and no more" {
    const wait: StopWait = .{ .began_tick = 100 };
    try testing.expect(!wait.idle_due(100));
    try testing.expect(!wait.idle_due(100 + stop_idle_grace_ticks - 1));
    try testing.expect(wait.idle_due(100 + stop_idle_grace_ticks));
    try testing.expect(wait.idle_due(100 + stop_wait_max_ticks));
    const wraps: StopWait = .{ .began_tick = std.math.maxInt(u32) };
    try testing.expect(!wraps.idle_due(stop_idle_grace_ticks -% 2));
    try testing.expect(wraps.idle_due(stop_idle_grace_ticks -% 1));
}

test "stop wait: the tick counter wraps within the wait" {
    const began: u32 = std.math.maxInt(u32) - 3;
    const wait: StopWait = .{ .began_tick = began };
    try testing.expectEqual(StopWait.Step.wait, wait.step(1, false, began +% 10));
    try testing.expectEqual(
        StopWait.Step.wait,
        wait.step(1, false, began +% (stop_wait_max_ticks - 1)),
    );
    try testing.expectEqual(
        StopWait.Step.stop,
        wait.step(1, false, began +% stop_wait_max_ticks),
    );
}
