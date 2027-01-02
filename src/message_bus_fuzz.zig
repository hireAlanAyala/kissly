//! Message bus transport fuzzer.
//!
//! Exercises ConnectionType(FuzzIO) with PRNG-driven fault injection.
//! No protocol knowledge — tests the transport layer in isolation.
//!
//! One connection after another, until the events are used: each with
//! faults and event weights of its own, and no reconnects. A connection
//! ends at its first malformed frame, so with one for a whole run half
//! of the seeds were over after 5 ticks, whatever `--events-max` said
//! (200 seeds, 2026-12-28). After its events, error injection is
//! disabled and it is drained — asserts all valid frames delivered (or
//! connection already terminated during its events).
//!
//! Re-entrancy: on_frame callback sometimes calls send_frame, terminate
//! or suspend_recv — exercises the try_drain_recv interleaving path.

const std = @import("std");
const assert = std.debug.assert;
const Crc32 = std.hash.crc.Crc32;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;
const Ratio = PRNG.Ratio;
const message_bus = @import("dte/message_bus.zig");
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;
const fuzz_lib = @import("fuzz_lib.zig");
const FuzzIO = @import("fuzz_io.zig").FuzzIO;

const log = std.log.scoped(.fuzz);

const fuzz_frame_max: u32 = 1024;
const fuzz_send_queue_max: u32 = 4;
const fuzz_options: message_bus.Options = .{
    .send_queue_max = fuzz_send_queue_max,
    .frame_max = fuzz_frame_max,
};

const Connection = message_bus.ConnectionType(FuzzIO, fuzz_options);

/// The most events one connection is given. Few live as long; one that
/// does is drained, and its frames counted.
const connection_events_max = 2_000;

/// From this many events on, a run must have done each thing it is for.
/// At 10,000 one seed in a thousand missed one by chance.
const events_covering = 100_000;

/// Drive pending recv/send completions. The fuzzer owns the timing —
/// FuzzIO returns results, this function fires callbacks.
fn tick_connection(io: *FuzzIO, conn: *Connection) void {
    if (io.prng.boolean()) {
        tick_recv(io, conn);
        tick_send(io, conn);
    } else {
        tick_send(io, conn);
        tick_recv(io, conn);
    }
}

fn tick_recv(io: *FuzzIO, conn: *Connection) void {
    if (conn.recv_completion.operation != .recv) return;
    const result = io.do_recv(conn.recv_completion.fd, conn.recv_completion.buffer.?) orelse return;
    conn.recv_completion.operation = .none;
    conn.recv_completion.callback(conn.recv_completion.context, result);
}

fn tick_send(io: *FuzzIO, conn: *Connection) void {
    if (conn.send_completion.operation != .send) return;
    const result = io.do_send(
        conn.send_completion.fd,
        conn.send_completion.buffer_const.?,
    ) orelse return;
    conn.send_completion.operation = .none;
    conn.send_completion.callback(conn.send_completion.context, result);
}

/// A send that failed is a peer that is gone: the kernel then ends the
/// receive too, which the bus counts on (it shuts nothing down).
fn peer_gone(io: *FuzzIO, conn: *const Connection, peer_fd: FuzzIO.fd_t) void {
    if (conn.state == .terminating and conn.close_reason == .send_error) io.close_peer(peer_fd);
}

pub fn main(allocator: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse events_covering;
    var prng = PRNG.from_seed(args.seed);

    var pool = try Connection.Pool.init(allocator, 8);
    defer pool.deinit(allocator);

    var stats = Stats{};
    while (stats.events < events_max) {
        const events_left = events_max - stats.events;
        const events = prng.range_inclusive(u64, 1, connection_events_max);
        fuzz_connection(args.seed, &prng, &pool, @min(events, events_left), &stats);
        stats.connections += 1;
    }
    assert(stats.events == events_max);

    log.info("Message bus fuzz done:", .{});
    inline for (std.meta.fields(Stats)) |field| {
        log.info("  {s}={d}", .{ field.name, @field(stats, field.name) });
    }

    // Each thing the fuzzer is for happened. The counts were too random
    // to be asserted when a run was one connection; over the hundreds of
    // a run they are not.
    if (events_max >= events_covering) {
        inline for (std.meta.fields(Stats)) |field| {
            if (@field(stats, field.name) == 0) {
                std.debug.panic("seed={d}: no {s} in {d} events", .{
                    args.seed, field.name, events_max,
                });
            }
        }
    }
}

/// One connection, from its opening to its end.
fn fuzz_connection(
    seed: u64,
    prng: *PRNG,
    pool: *Connection.Pool,
    events_max: u64,
    stats: *Stats,
) void {
    assert(events_max > 0);
    assert(events_max <= connection_events_max);
    const events_before = stats.events;
    var io = FuzzIO.init(prng);

    const pair = io.create_socketpair();

    var conn: Connection = undefined;
    conn.state = .closed;
    conn.recv_message = null;
    conn.peer_group = null;
    conn.peer_pid = null;
    conn.recv_completion = .{};
    conn.send_completion = .{};

    // Re-entrancy context: on_frame may call send_frame or terminate.
    var ctx = FuzzContext.init(&conn, pool, prng);
    conn.init(&io, pool, pair[0], @ptrCast(&ctx), FuzzContext.on_frame, null);

    const Event = enum {
        inject_valid_frame,
        inject_corrupt_frame,
        inject_oversized_frame,
        inject_empty_frame,
        send_frame,
        send_message_zerocopy,
        tick,
        tick_multiple,
        resume_recv,
        terminate,
        disconnect,
    };
    var weights = fuzz_lib.random_enum_weights(prng, Event);
    if (weights.tick == 0 and weights.tick_multiple == 0) weights.tick = 1;
    if (weights.inject_valid_frame == 0) weights.inject_valid_frame = 1;
    // `on_frame` suspends; without this a connection could stay so.
    if (weights.resume_recv == 0) weights.resume_recv = 1;

    // Per-connection corruption-class selection. The bus terminates on the
    // FIRST malformed frame in the byte stream — once any rejection
    // fires, no other rejection path can be exercised on it.
    // To get coverage of every rejection (CRC, oversized, empty), each
    // connection is dedicated to ONE corruption class
    // (PRNG-chosen at init): one of them only, or mixed.
    // Across many connections, every path gets exercised; per connection, the
    // selected path is reached deterministically. (Round-8 audit,
    // 2026-04-30: TB-shape replacement for the previous best-effort
    // weight floors that yielded 2/9 catch rate on a disabled CRC.)
    const CorruptionClass = enum { corrupt_only, oversized_only, empty_only, mixed };
    const corruption_class = prng.enum_uniform(CorruptionClass);
    switch (corruption_class) {
        .corrupt_only => {
            weights.inject_oversized_frame = 0;
            weights.inject_empty_frame = 0;
            if (weights.inject_corrupt_frame == 0) weights.inject_corrupt_frame = 1;
        },
        .oversized_only => {
            weights.inject_corrupt_frame = 0;
            weights.inject_empty_frame = 0;
            if (weights.inject_oversized_frame == 0) weights.inject_oversized_frame = 1;
        },
        .empty_only => {
            weights.inject_corrupt_frame = 0;
            weights.inject_oversized_frame = 0;
            if (weights.inject_empty_frame == 0) weights.inject_empty_frame = 1;
        },
        .mixed => {
            if (weights.inject_corrupt_frame == 0) weights.inject_corrupt_frame = 1;
            if (weights.inject_oversized_frame == 0) weights.inject_oversized_frame = 1;
            if (weights.inject_empty_frame == 0) weights.inject_empty_frame = 1;
        },
    }

    // Cap destructive events. They end the connection, so they need to fire
    // RARELY relative to fault-injection actions. Round-8 audit
    // (2026-04-30): previous cap of 3 caused smoke seed 123 to hit
    // `terminate` on event 1, killing the connection before any
    // coverage was generated. Cap at 1 each — sampleable, never
    // dominant.
    weights.terminate = @min(weights.terminate, 1);
    weights.disconnect = @min(weights.disconnect, 1);
    weights.inject_corrupt_frame = @min(weights.inject_corrupt_frame, 10);
    weights.inject_oversized_frame = @min(weights.inject_oversized_frame, 5);
    weights.inject_empty_frame = @min(weights.inject_empty_frame, 5);

    // Event loop — PRNG drives everything.
    for (0..events_max) |_| {
        if (conn.state == .closed) break;
        stats.events += 1;
        if (conn.state == .terminating) {
            peer_gone(&io, &conn, pair[1]);
            tick_connection(&io, &conn);
            stats.ticks += 1;
            continue;
        }

        const event = prng.enum_weighted(Event, weights);

        switch (event) {
            .inject_valid_frame => {
                const payload_len = prng.range_inclusive(u32, 1, fuzz_frame_max);
                var payload: [fuzz_frame_max]u8 = undefined;
                prng.fill(payload[0..payload_len]);

                var frame_buf: [fuzz_frame_max + 8]u8 = undefined;
                const frame = build_wire_frame(&frame_buf, payload[0..payload_len]);

                if (!io.inject_data(pair[1], frame)) continue;

                ctx.expect_frame(payload[0..payload_len]);
                stats.frames_injected += 1;
            },
            .inject_corrupt_frame => {
                const payload_len = prng.range_inclusive(u32, 1, fuzz_frame_max);
                var payload: [fuzz_frame_max]u8 = undefined;
                prng.fill(payload[0..payload_len]);

                var frame_buf: [fuzz_frame_max + 8]u8 = undefined;
                _ = build_wire_frame(&frame_buf, payload[0..payload_len]);

                const frame_total = 8 + payload_len;
                // Length bytes [0..4) are checked separately by the
                // oversized rejection path; flipping them would test
                // that path instead of CRC and terminate the
                // connection before any later corrupt frame reaches
                // the CRC validator. Restrict to [4, frame_total) so
                // every corrupt-frame injection deterministically
                // exercises CRC. (Round-8 audit, 2026-04-30: TB-shape
                // input-distribution fix replaces an attempted modal
                // split that would have wrapped the action list in
                // unnecessary build-time configurability.)
                const corrupt_pos = prng.range_inclusive(u32, 4, frame_total - 1);
                frame_buf[corrupt_pos] ^= prng.range_inclusive(u8, 1, 255);

                _ = io.inject_data(pair[1], frame_buf[0..frame_total]);
                stats.frames_corrupt += 1;
            },
            .inject_oversized_frame => {
                var buf: [8]u8 = undefined;
                const bad_len = fuzz_frame_max + prng.range_inclusive(u32, 1, 1000);
                std.mem.writeInt(u32, buf[0..4], bad_len, .big);
                prng.fill(buf[4..8]);
                _ = io.inject_data(pair[1], &buf);
                stats.oversized_frames += 1;
            },
            .inject_empty_frame => {
                // Whole, its checksum right: only its length is wrong.
                var buf: [8]u8 = undefined;
                _ = io.inject_data(pair[1], build_wire_frame(&buf, ""));
                stats.empty_frames += 1;
            },
            .send_frame => {
                if (conn.state != .connected) continue;
                if (conn.send_queue.count >= fuzz_send_queue_max) continue;
                const payload_len = prng.range_inclusive(u32, 1, @min(256, fuzz_frame_max));
                var payload: [fuzz_frame_max]u8 = undefined;
                prng.fill(payload[0..payload_len]);
                conn.send_frame(payload[0..payload_len]);
                stats.frames_sent += 1;
            },
            .send_message_zerocopy => {
                if (conn.state != .connected) continue;
                if (conn.send_queue.count >= fuzz_send_queue_max) continue;
                const msg = pool.get_message();
                const payload_len = prng.range_inclusive(u32, 1, @min(256, fuzz_frame_max));
                prng.fill(msg.buffer[Connection.frame_header_size..][0..payload_len]);
                conn.send_message(msg, payload_len);
                stats.frames_sent += 1;
            },
            .tick => {
                tick_connection(&io, &conn);
                stats.ticks += 1;
            },
            .tick_multiple => {
                const count = prng.range_inclusive(u32, 2, 10);
                for (0..count) |_| {
                    if (conn.state == .closed) break;
                    tick_connection(&io, &conn);
                    stats.ticks += 1;
                }
            },
            .resume_recv => {
                if (conn.state != .connected) continue;
                if (!conn.recv_suspended) continue;
                conn.resume_recv();
                stats.resumes += 1;
            },
            .terminate => {
                if (conn.state != .connected) continue;
                conn.terminate(.shutdown, .shutdown);
                stats.terminates += 1;
            },
            .disconnect => {
                if (conn.state != .connected) continue;
                io.close_peer(pair[1]);
                stats.disconnects += 1;
            },
        }
    }

    // Post-loop drain: disable error injection and deliver remaining
    // frames. If the connection is alive, all frames must be delivered.
    // Error injection is disabled because our Connection terminates on
    // errors (by design) — the drain verifies delivery, not error
    // handling (already tested during the event loop).
    const terminated_during_events = conn.state == .closed;

    if (!terminated_during_events) {
        io.recv_error_probability = Ratio.zero();
        io.send_error_probability = Ratio.zero();

        const ticks_drain = connection_events_max * 10;
        for (0..ticks_drain) |_| {
            if (conn.state == .closed) break;
            if (conn.state == .connected and ctx.all_delivered()) break;
            if (conn.state == .connected and conn.recv_suspended) {
                conn.resume_recv();
                stats.resumes += 1;
                continue;
            }
            tick_connection(&io, &conn);
            stats.ticks += 1;
        }

        if (conn.state == .connected) {
            if (!ctx.all_delivered()) {
                std.debug.panic(
                    "seed={}: only {}/{} frames delivered (connection alive, drain complete)",
                    .{ seed, ctx.delivered_count, ctx.expected_tail },
                );
            }
        }
    }

    // Clean termination.
    if (conn.state == .connected) {
        conn.terminate(.shutdown, .shutdown);
    }
    for (0..100) |_| {
        if (conn.state == .closed) break;
        peer_gone(&io, &conn, pair[1]);
        tick_connection(&io, &conn);
    }

    stats.frames_delivered += ctx.delivered_count;
    stats.reentrant_sends += ctx.reentrant_sends;
    stats.reentrant_terminates += ctx.reentrant_terminates;
    stats.suspends += ctx.suspends;
    stats.connections_drained += @intFromBool(!terminated_during_events);
    // The next connection has the pool to itself.
    assert(conn.state == .closed);
    assert(stats.events > events_before);
}

/// What a run did. Each is asserted to have happened (`main`).
const Stats = struct {
    events: u64 = 0,
    connections: u64 = 0,
    /// Alive after their events.
    connections_drained: u64 = 0,
    frames_delivered: u64 = 0,
    reentrant_sends: u64 = 0,
    reentrant_terminates: u64 = 0,
    frames_injected: u64 = 0,
    frames_corrupt: u64 = 0,
    frames_sent: u64 = 0,
    oversized_frames: u64 = 0,
    empty_frames: u64 = 0,
    ticks: u64 = 0,
    suspends: u64 = 0,
    resumes: u64 = 0,
    terminates: u64 = 0,
    disconnects: u64 = 0,
};

/// Tracks expected and delivered frames for verification.
/// Also exercises re-entrancy: on_frame sometimes calls send_frame,
/// terminate or suspend_recv on the Connection (the try_drain_recv interleaving).
const FuzzContext = struct {
    const max_pending = 4096;

    conn: *Connection,
    pool: *Connection.Pool,
    prng: *PRNG,

    expected: [max_pending]u32 = undefined,
    expected_head: u32 = 0,
    expected_tail: u32 = 0,
    delivered_count: u64 = 0,
    reentrant_sends: u64 = 0,
    reentrant_terminates: u64 = 0,
    suspends: u64 = 0,

    // Re-entrancy probabilities (swarm-tested).
    send_from_callback_probability: Ratio,
    terminate_from_callback_probability: Ratio,
    suspend_from_callback_probability: Ratio,

    fn init(conn: *Connection, pool: *Connection.Pool, prng: *PRNG) FuzzContext {
        return .{
            .conn = conn,
            .pool = pool,
            .prng = prng,
            .send_from_callback_probability = PRNG.ratio(prng.range_inclusive(u64, 0, 3), 10),
            .terminate_from_callback_probability = PRNG.ratio(prng.range_inclusive(u64, 0, 1), 10),
            .suspend_from_callback_probability = PRNG.ratio(prng.range_inclusive(u64, 0, 3), 10),
        };
    }

    fn all_delivered(self: *const FuzzContext) bool {
        return self.expected_head == self.expected_tail;
    }

    fn expect_frame(self: *FuzzContext, payload: []const u8) void {
        assert(self.expected_tail - self.expected_head < max_pending);
        self.expected[self.expected_tail % max_pending] = frame_checksum(payload);
        self.expected_tail += 1;
    }

    fn on_frame(ctx_ptr: *anyopaque, _: u8, frame: []const u8) void {
        const self: *FuzzContext = @ptrCast(@alignCast(ctx_ptr));
        const checksum = frame_checksum(frame);
        assert(!self.conn.recv_suspended);

        // Every delivered frame must have a matching expectation. The
        // fuzzer's only inbound source is `inject_valid_frame`, which
        // calls `expect_frame`. Corrupt, oversized and empty ones are
        // supposed to be REJECTED by the bus before reaching here —
        // if one arrives, the bus's check of its CRC or length is broken.
        //
        // Round-8 audit (2026-04-29) found this branch was previously
        // tolerated as "outbound send_frame echoes," which made a
        // disabled CRC undetectable: corrupt frames flowed through
        // and were silently treated as echoes. The connection in this
        // fuzzer does not loop back to itself; "echoes" was wishful
        // wording for what was really a coverage hole.
        assert(frame.len > 0);
        assert(self.expected_head < self.expected_tail);
        const expected = self.expected[self.expected_head % max_pending];
        assert(checksum == expected);
        self.expected_head += 1;

        self.delivered_count += 1;

        // Re-entrancy: sometimes send a frame from inside on_frame.
        // Exercises the try_drain_recv → on_frame_fn → send_frame
        // path (the QUERY sub-protocol pattern).
        if (self.conn.state == .connected and
            self.prng.chance(self.send_from_callback_probability))
        {
            if (self.conn.send_queue.count < fuzz_send_queue_max) {
                self.conn.send_frame("reentrant");
                self.reentrant_sends += 1;
            }
        }

        // Re-entrancy: sometimes terminate from inside on_frame.
        // Exercises maybe(state == .terminating) after on_frame_fn
        // in try_drain_recv. The loop must stop iterating.
        if (self.conn.state == .connected and
            self.prng.chance(self.terminate_from_callback_probability))
        {
            self.conn.terminate(.shutdown, .shutdown);
            self.reentrant_terminates += 1;
        }

        // Suspending is legal only here: outside a callback a connected
        // connection has a receive in flight. The frames already read
        // wait for the `resume_recv` event.
        if (self.conn.state == .connected and
            self.prng.chance(self.suspend_from_callback_probability))
        {
            self.conn.suspend_recv();
            self.suspends += 1;
        }
    }
};

fn frame_checksum(payload: []const u8) u32 {
    var crc = Crc32.init();
    crc.update(payload);
    return crc.final();
}

fn build_wire_frame(buf: []u8, payload: []const u8) []const u8 {
    const len: u32 = @intCast(payload.len);
    const total = 8 + payload.len;
    assert(total <= buf.len);

    std.mem.writeInt(u32, buf[0..4], len, .big);
    stdx.copy_disjoint(.exact, u8, buf[8..][0..payload.len], payload);

    // CRC pre-image is LE length + payload. See message_bus.zig send path.
    var len_le_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_le_bytes, len, .little);
    var crc = Crc32.init();
    crc.update(&len_le_bytes);
    crc.update(buf[8..][0..payload.len]);
    std.mem.writeInt(u32, buf[4..8], crc.final(), .little);

    return buf[0..total];
}
