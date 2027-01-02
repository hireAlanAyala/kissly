//! The bounds in time of a connection of the server's: nobody holds one
//! of the 128 places (`constants.connections_max`) without making
//! progress, and a client that waits for a place gets one that nobody
//! uses.
//!
//! - A connection idle, between requests or before its first, is ended
//!   after `constants.connection_idle_max_ms`. Well before that, when
//!   every place is taken and a client waits for one, the connection idle
//!   longest gives its place up (`Bounds.room_make`).
//! - A request arrives whole within `constants.request_arrival_max_ms`
//!   of its first byte, however its bytes are spread over it.
//! - A client being sent an answer takes `constants.send_progress_bytes_min`
//!   of it in every `constants.send_progress_window_ms`.
//!
//! A request read whole is never ended here, whatever waits: from there
//! to its answer it has deadlines of its own (`request_deadline_ms`, and
//! a CALL's). Nor is a refusal (`connection_refusal.zig`), nor a stream
//! (`live.zig`, `server_streams.zig`): each has its bounds.
//!
//! How one ends, and the request already on its way. HTTP/1.1 has no way
//! to say "send no more" to a client that may be sending: one that writes
//! a request on a connection the server is closing gets a reset. A
//! browser sends such a request again by itself, and so do Go's client,
//! Caddy (a GET) and nginx (all but a POST and its like). It cannot be
//! ruled out from this side, so it is made rare, and harmless here:
//!
//! - the bound on an idle connection is longer than any proxy known keeps
//!   one, so the proxy ends it first;
//! - the place given up is the one idle longest: proxies and browsers
//!   send on the one they used last;
//! - a connection is let go by shutting down its receiving side alone.
//!   A request that has reached the kernel is then still received, and is
//!   answered whole (`Connection: close`); with none there the receive
//!   ends as if the client had closed, and so does the connection. Never
//!   is a request dropped that this machine had received, and a request
//!   that was not received changed nothing.
//!
//! What it costs. A request pays for one store of the tick, and none of
//! it reads a clock. The connections are looked at once a second
//! (`constants.connection_sweep_ms`), and in a tick in which every place
//! is taken and a client waits.
//!
//! Ours, not TigerBeetle's: its clients are its own.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const http = @import("http.zig");
const connection_upload = @import("connection_upload.zig");
const connection_refusal = @import("connection_refusal.zig");
const marks = @import("marks.zig");
const log = marks.wrap_log(std.log.scoped(.connection));

/// Where a connection stands against its bounds.
pub const Bound = struct {
    /// The tick since which a connection that is `.receiving` is idle, or
    /// since which its request arrives. Of no meaning in another state.
    since_tick: u32 = 0,
    ending: Ending = .none,
    /// The window its answer is being sent in: null when the last sweep
    /// found it sending none.
    window: ?Window = null,

    pub const Ending = enum {
        none,
        /// Its receiving side is shut down: it ends when nothing that had
        /// arrived is left to answer.
        let_go,
        /// Shut down both ways: it ends when its send comes back.
        cut,
    };

    pub const Window = struct {
        since_tick: u32,
        /// What the client had taken when it began (`IO.delivered`).
        delivered: u64,
    };
};

/// Connections ended here, by why. Counted since the last tick.
pub const Ended = struct {
    idle: u32 = 0,
    room: u32 = 0,
    request_late: u32 = 0,
    send_slow: u32 = 0,
};

/// What the server's connections share. One for the server, at a stable
/// address; the server's tick moves it.
pub const Bounds = struct {
    /// The server's ticks, for what the connections stamp. It wraps:
    /// compared by difference alone.
    tick: u32 = 0,
    /// Requests over a limit, being refused.
    refusals: connection_refusal.Refusals = .{},
    ended: Ended = .{},
    /// Where packed files are taken in: a development server's
    /// (`connection_upload.zig`). Null: nowhere.
    uploads: ?*connection_upload.Uploads = null,
    /// The server waits to stop (`stop_wait.zig`): every answer says
    /// that its connection ends, and ends it, so that no proxy sends
    /// its next request on a connection about to be let go.
    stopping: bool = false,
    /// The project's request body limit: the parser refuses a longer body,
    /// and a connection's receive buffer holds one this long with its headers.
    request_body_max: u32,
    /// Whether the project's pages use the browser's engine, which decides
    /// which client a request is (`http.Client.of`).
    engine: bool,
    /// The build of the browser's engine that the handlers' pages name, which
    /// the server's answers are stamped with and a page's calls are held to:
    /// zero when no page has one. The server's own (`App.engine_build`), for
    /// its whole life; but under `kissly dev`, whose server is not compiled
    /// for it, what the handlers that pair are of (`Server.Changes.build_learn`).
    engine_build: u128,

    /// What holds of a server's, once its limits are given.
    pub fn invariants(bounds: *const Bounds) void {
        assert(bounds.request_body_max >= http.body_max_floor);
        assert(bounds.request_body_max <= http.body_max_ceiling);
        // Under `kissly dev` the build is learned, and may be none yet.
        if (!bounds.engine) assert(bounds.engine_build == 0);
    }

    /// A tick of the server's passed.
    pub fn advance(bounds: *Bounds, connections: anytype) void {
        bounds.tick +%= 1;
        if (bounds.tick % constants.connection_sweep_ticks != 0) return;
        for (connections) |*conn| {
            assert(conn.bounds == bounds);
            sweep(bounds, conn);
        }
    }

    /// `waiting` clients wait for a place, and every one is taken: as
    /// many of the connections idle longest give theirs up. Each is free
    /// once its receive has come back, before the next tick, which
    /// accepts. With none idle, the clients wait.
    pub fn room_make(bounds: *Bounds, connections: anytype, waiting: u32) void {
        if (waiting == 0) return;
        const wanted = @min(waiting, constants.connection_room_per_tick_max);
        // Let go before, and not back yet.
        var coming: u32 = 0;
        for (connections) |*conn| {
            if (conn.state == .receiving and conn.bound.ending == .let_go) coming += 1;
        }
        while (coming < wanted) : (coming += 1) {
            const conn = idle_longest(bounds, connections) orelse return;
            bounds.ended.room += 1;
            let_go(conn, "for a client that waits");
        }
        assert(coming >= wanted);
    }

    fn idle_longest(bounds: *const Bounds, connections: anytype) ?@TypeOf(&connections[0]) {
        var longest: ?@TypeOf(&connections[0]) = null;
        var ticks_longest: u32 = constants.connection_idle_min_ticks;
        for (connections) |*conn| {
            if (conn.state != .receiving) continue;
            if (conn.recv_pos > 0) continue;
            if (conn.bound.ending != .none) continue;
            const ticks = bounds.tick -% conn.bound.since_tick;
            if (ticks < ticks_longest) continue;
            if (ticks == ticks_longest and longest != null) continue;
            longest = conn;
            ticks_longest = ticks;
        }
        if (longest) |conn| assert(conn.state == .receiving);
        return longest;
    }

    fn sweep(bounds: *Bounds, conn: anytype) void {
        switch (conn.state) {
            .receiving => {
                conn.bound.window = null;
                if (conn.bound.ending == .none) sweep_receiving(bounds, conn);
            },
            .sending, .sending_file => {
                if (conn.bound.ending != .cut) sweep_sending(bounds, conn);
            },
            // The handler's time is not its client's.
            .ready => conn.bound.window = null,
            .uploading => @TypeOf(conn.*).upload_of.sweep(conn),
            // Bounded where they are kept, or in no client's hands.
            .free, .refusing, .streaming, .ending, .closing => {},
        }
    }

    fn sweep_receiving(bounds: *Bounds, conn: anytype) void {
        assert(conn.state == .receiving);
        assert(conn.bound.ending == .none);
        const ticks = bounds.tick -% conn.bound.since_tick;
        if (conn.recv_pos == 0) {
            if (ticks < constants.connection_idle_max_ticks) return;
            bounds.ended.idle += 1;
            let_go(conn, "idle for its time");
        } else {
            if (ticks < constants.request_arrival_max_ticks) return;
            bounds.ended.request_late += 1;
            let_go(conn, "its request did not arrive whole in time");
        }
    }

    fn sweep_sending(bounds: *Bounds, conn: anytype) void {
        assert(conn.state == .sending or conn.state == .sending_file);
        assert(conn.bound.ending != .cut);
        // Not known (`IO.delivered`): the kernel's timeout alone bounds it.
        const delivered = conn.io.delivered(conn.fd) orelse return;
        if (conn.bound.window) |window| {
            assert(delivered >= window.delivered);
            const taken = delivered - window.delivered;
            if (taken < constants.send_progress_bytes_min) {
                const ticks = bounds.tick -% window.since_tick;
                if (ticks < constants.send_progress_window_ticks) return;
                bounds.ended.send_slow += 1;
                log.mark.debug("bound: cut: its answer is read too slowly fd={d}", .{conn.fd});
                conn.bound.ending = .cut;
                // The send in flight comes back failed, and closes it.
                conn.io.shutdown(conn.fd, .both);
                return;
            }
        }
        conn.bound.window = .{ .since_tick = bounds.tick, .delivered = delivered };
    }

    /// The server waits to stop (`stop_wait.zig`): every connection that
    /// holds no byte of a request, and has held none for `grace_ticks`,
    /// is let go, once. One with a part of a request receives on,
    /// within its own bounds. The grace is each connection's own, from
    /// its last answer (or its accept): one told keep-alive before the
    /// stop, whose answer a slow reader took long after it began, is
    /// read for as long as any other was.
    pub fn stop_let_go(bounds: *Bounds, connections: anytype, grace_ticks: u32) void {
        assert(bounds.stopping);
        assert(grace_ticks > 0);
        for (connections) |*conn| {
            assert(conn.bounds == bounds);
            if (conn.state != .receiving) continue;
            if (conn.bound.ending != .none) continue;
            if (conn.recv_pos > 0) continue;
            const idle_ticks = bounds.tick -% conn.bound.since_tick;
            assert(idle_ticks < 1 << 31);
            if (idle_ticks < grace_ticks) continue;
            let_go(conn, "the server stops");
        }
    }

    /// End a connection that is receiving, unless a request of its has
    /// arrived: the receive in flight comes back with that, or with the
    /// end, and the connection does the rest (`Connection.recv_request`).
    fn let_go(conn: anytype, comptime why: []const u8) void {
        assert(conn.state == .receiving);
        assert(conn.bound.ending == .none);
        assert(conn.recv_completion.operation == .recv);
        log.mark.debug("bound: let go: " ++ why ++ " fd={d}", .{conn.fd});
        conn.bound.ending = .let_go;
        conn.io.shutdown(conn.fd, .recv);
    }
};
