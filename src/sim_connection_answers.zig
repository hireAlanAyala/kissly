//! An answer's send, queued on the ring (`Connection.send_queue`),
//! driven with `SimIO` and no server, as `sim_connection_streams.zig`
//! drives a stream. The rule: nothing of an answer is sent within the
//! call that places it; its send is the connection's until its
//! completion comes back, and whatever happens meanwhile (its client
//! gone, a reader that takes nothing, a stop, a request written behind)
//! the connection ends or goes on from that completion alone, told once.
//!
//! Each test holds a send in flight at one awkward moment. A client
//! that is stalled takes nothing, so its send stays with the kernel for
//! as long as the test wants.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;
const SimIO = @import("sim_io.zig").SimIO;
const ConnectionType = @import("dte/connection.zig").ConnectionType;
const connection_bounds = @import("dte/connection_bounds.zig");
const constants = @import("dte/constants.zig");
const http = @import("dte/http.zig");
const http_response = @import("dte/http_response.zig");
const ResponsePool = @import("dte/response_pool.zig").ResponsePool;

const body_max = @import("project_names.zig").compiled.request_body_max;
const Connection = ConnectionType(SimIO);
const client = 0;
const listen_fd: SimIO.fd_t = 1;
const request = "GET /page HTTP/1.1\r\n\r\n";
const answer = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
/// More than any run of the IO needs to send an answer whole: a send
/// takes a random part of what is left each time.
const runs_max = 64 * 1024;

const Harness = struct {
    io: SimIO,
    pool: ResponsePool,
    bounds: connection_bounds.Bounds,
    recv_memory: [http.recv_buf_size(body_max)]u8,
    conns: [1]Connection,
    fd: SimIO.fd_t,
    ready: u32,
    closed: u32,

    fn create() !*Harness {
        const h = try std.testing.allocator.create(Harness);
        errdefer std.testing.allocator.destroy(h);
        var prng = PRNG.from_seed_testing();
        h.io.init_in_place(prng.int(u64));
        // No server: the test is the loop, and runs the IO itself.
        h.io.submit_required = false;
        h.io.recv_whole = true;
        h.pool = try ResponsePool.init(std.testing.allocator);
        h.bounds = .{ .request_body_max = body_max, .engine = true, .engine_build = 0xb11d };
        h.conns[0] = Connection.init(
            &h.io,
            @ptrCast(h),
            on_ready,
            on_close,
            on_stream_sent,
            &h.pool,
            &h.bounds,
            &h.recv_memory,
        );
        h.fd = 0;
        h.ready = 0;
        h.closed = 0;
        return h;
    }

    fn destroy(h: *Harness) void {
        h.pool.deinit(std.testing.allocator);
        std.testing.allocator.destroy(h);
    }

    fn on_ready(context: *anyopaque, conn: *Connection) void {
        const h: *Harness = @ptrCast(@alignCast(context));
        assert(conn.state == .ready);
        h.ready += 1;
    }

    fn on_close(context: *anyopaque, conn: *Connection) void {
        const h: *Harness = @ptrCast(@alignCast(context));
        assert(conn.state == .free);
        conn.invariants();
        h.closed += 1;
    }

    fn on_stream_sent(_: *anyopaque, _: *Connection) void {
        unreachable;
    }

    fn conn_of(h: *Harness) *Connection {
        return &h.conns[0];
    }

    fn run(h: *Harness) void {
        h.io.run_for_ns(1);
        h.conns[0].invariants();
    }

    /// A tick of the server's: its IO, and its connections' bounds.
    fn tick(h: *Harness) void {
        h.run();
        h.bounds.advance(&h.conns);
        h.conns[0].invariants();
    }

    /// A client connects and sends `bytes`: its first request is read.
    fn request_read(h: *Harness, bytes: []const u8) !void {
        assert(h.conns[0].state == .free);
        h.io.connect_client(client, listen_fd);
        h.fd = h.io.try_accept(listen_fd).?;
        h.conns[0].on_accept(h.fd);
        h.io.inject_bytes(client, bytes);
        for (0..8) |_| {
            if (h.ready == 1) break;
            h.run();
        } else return error.TestUnexpectedResult;
        try std.testing.expectEqual(.ready, h.conns[0].state);
    }

    /// Place `answer` as the server does, in the connection's own
    /// buffer, and hold it to the rule: within the call nothing is
    /// sent and nobody is told; the send is the kernel's.
    fn answer_place(h: *Harness, after: http_response.After) !void {
        const conn = h.conn_of();
        const ready = h.ready;
        const received_before = h.received().len;
        stdx.copy_disjoint(.exact, u8, conn.send_buf[0..answer.len], answer);
        conn.set_response(0, answer.len, after);
        try h.expect_in_flight(ready, received_before);
    }

    fn expect_in_flight(h: *Harness, ready: u32, received_before: usize) !void {
        const conn = h.conn_of();
        try std.testing.expectEqual(.sending, conn.state);
        try std.testing.expectEqual(.send, conn.send_completion.operation);
        try std.testing.expectEqual(@as(u32, 1), h.io.pending_on(h.fd));
        try std.testing.expectEqual(@as(u32, 0), conn.send_pos);
        try std.testing.expectEqual(received_before, h.received().len);
        try std.testing.expectEqual(ready, h.ready);
        try std.testing.expectEqual(@as(u32, 0), h.closed);
        conn.invariants();
    }

    fn received(h: *Harness) []const u8 {
        const sim_client = &h.io.clients[client];
        return sim_client.recv_buf[0..sim_client.recv_len];
    }

    fn run_until(h: *Harness, state: Connection.State) !void {
        for (0..runs_max) |_| {
            if (h.conns[0].state == state) return;
            h.run();
        }
        return error.TestUnexpectedResult;
    }

    /// Free, told closed once, and no completion left with the kernel.
    fn expect_free(h: *Harness) !void {
        try std.testing.expectEqual(.free, h.conns[0].state);
        try std.testing.expectEqual(@as(u32, 1), h.closed);
        try std.testing.expectEqual(@as(u32, 0), h.io.pending_on(h.fd));
        try std.testing.expectEqual(@as(u32, 0), h.io.pending_count);
        try std.testing.expectEqual(ResponsePool.count, h.pool.free_count());
        h.conns[0].invariants();
    }
};

test "answer: nothing is sent within the call; it leaves when the ring runs" {
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    try h.answer_place(.keep);
    // The entry that follows: the answer whole, the connection kept.
    try h.run_until(.receiving);
    try std.testing.expectEqualStrings(answer, h.received());
    try std.testing.expectEqual(@as(u32, 1), h.ready);
    try std.testing.expectEqual(@as(u32, 0), h.closed);
    try std.testing.expectEqual(.none, h.conn_of().send_completion.operation);
}

test "answer: its client gone while the send is queued" {
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    try h.answer_place(.keep);
    h.io.disconnect_client(client);
    // The send comes back failed, and that alone closes it, once.
    try h.run_until(.free);
    try h.expect_free();
    try std.testing.expectEqual(@as(usize, 0), h.received().len);
}

test "answer: a reader that takes nothing holds the send until its bound cuts it" {
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    h.io.stall_client(client, true);
    try h.answer_place(.keep);
    // In flight for the whole window, and the connection is nobody
    // else's meanwhile: never free, never ready, never told.
    const window = constants.send_progress_window_ticks;
    const sweep = constants.connection_sweep_ticks;
    for (0..window) |_| {
        h.tick();
        try std.testing.expectEqual(.sending, h.conn_of().state);
        try std.testing.expectEqual(.send, h.conn_of().send_completion.operation);
        try std.testing.expectEqual(@as(u32, 0), h.closed);
    }
    for (0..2 * sweep + 2) |_| {
        if (h.conn_of().state == .free) break;
        h.tick();
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), h.bounds.ended.send_slow);
    try h.expect_free();
    try std.testing.expectEqual(@as(usize, 0), h.received().len);
}

test "answer: a large answer holds its buffer exactly as long as its send" {
    const h = try Harness.create();
    defer h.destroy();

    var prng = PRNG.from_seed_testing();

    for ([_]enum { read, gone }{ .read, .gone }) |ending| {
        h.ready = 0;
        h.closed = 0;
        try h.request_read(request);
        const conn = h.conn_of();
        const buffer = h.pool.acquire().?;
        const body_len = http.send_buf_max + 1 + prng.int_inclusive(u32, 4096);
        var head_buffer: [64]u8 = undefined;
        const head = try std.fmt.bufPrint(
            &head_buffer,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n",
            .{body_len},
        );
        const len: u32 = @intCast(head.len + body_len);
        stdx.copy_disjoint(.exact, u8, buffer[0..head.len], head);
        for (buffer[head.len..len], 0..) |*byte, index| byte.* = @truncate(index *% 31);
        // The pool's buffer is another's once it is given back.
        const expected = try std.testing.allocator.dupe(u8, buffer[0..len]);
        defer std.testing.allocator.free(expected);

        h.io.stall_client(client, true);
        conn.set_response_large(buffer, 0, len, .keep);
        try std.testing.expectEqual(.sending, conn.state);
        try std.testing.expectEqual(@as(usize, 0), h.received().len);
        // While the send is out the buffer is the connection's.
        for (0..16) |_| {
            h.run();
            try std.testing.expect(h.pool.held(buffer));
            try std.testing.expectEqual(buffer, conn.send_buf_large.?);
            try std.testing.expectEqual(.send, conn.send_completion.operation);
        }
        switch (ending) {
            .read => {
                h.io.stall_client(client, false);
                for (0..runs_max) |_| {
                    if (conn.state != .sending) break;
                    // Part by part: held until the last byte is out.
                    try std.testing.expect(h.pool.held(buffer));
                    h.run();
                } else return error.TestUnexpectedResult;
                try std.testing.expectEqual(.receiving, conn.state);
                try std.testing.expect(std.mem.eql(u8, expected, h.received()));
                try std.testing.expectEqual(ResponsePool.count, h.pool.free_count());
                try std.testing.expectEqual(@as(u32, 0), h.closed);
                h.io.end_client(client);
                try h.run_until(.free);
            },
            .gone => {
                h.io.disconnect_client(client);
                try h.run_until(.free);
            },
        }
        try h.expect_free();
    }
}

test "answer: a large buffer comes back soon until the IO has run once, completion or none" {
    // Who finds no buffer free waits for one that is with a send queued
    // since the IO last ran (`ResponsePool.returns_soon`), for that one
    // pass. A reader that takes a part, and one that takes nothing so
    // that no completion comes at all, are slow after it: nobody waits.
    const h = try Harness.create();
    defer h.destroy();

    for ([_]enum { part, nothing }{ .part, .nothing }) |reader| {
        h.ready = 0;
        h.closed = 0;
        try h.request_read(request);
        const conn = h.conn_of();
        // Every other buffer is someone's: this one decides.
        var others: [ResponsePool.count - 1]*ResponsePool.Buffer = undefined;
        for (&others) |*other| other.* = h.pool.acquire().?;
        const buffer = h.pool.acquire().?;
        try std.testing.expect(!h.pool.returns_soon(h.io.passes));

        const body_len = 100_000;
        var head_buffer: [64]u8 = undefined;
        const head = try std.fmt.bufPrint(
            &head_buffer,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n",
            .{body_len},
        );
        const len: u32 = @intCast(head.len + body_len);
        stdx.copy_disjoint(.exact, u8, buffer[0..head.len], head);
        @memset(buffer[head.len..len], 'x');
        // The socket takes a part and no more at once, or nothing.
        h.io.send_now_fault_probability = PRNG.ratio(1, 1);
        if (reader == .nothing) h.io.stall_client(client, true);
        const pass = h.io.passes;
        conn.set_response_large(buffer, 0, len, .close);
        try std.testing.expect(h.pool.returns_soon(pass));

        // One pass of the IO, and it is over whatever came of the send.
        h.run();
        try std.testing.expectEqual(pass + 1, h.io.passes);
        try std.testing.expectEqual(.sending, conn.state);
        try std.testing.expect(h.pool.held(buffer));
        switch (reader) {
            .part => {
                try std.testing.expect(conn.send_pos > 0);
                try std.testing.expect(conn.send_pos < len);
                try std.testing.expect(!h.pool.queued.is_set(h.pool.index_of(buffer)));
            },
            // No completion: the bit stands, and means nothing more.
            .nothing => {
                try std.testing.expectEqual(@as(u32, 0), conn.send_pos);
                try std.testing.expect(h.pool.queued.is_set(h.pool.index_of(buffer)));
            },
        }
        try std.testing.expect(!h.pool.returns_soon(h.io.passes));
        for (0..8) |_| {
            h.run();
            try std.testing.expect(!h.pool.returns_soon(h.io.passes));
        }

        h.io.stall_client(client, false);
        try h.run_until(.free);
        for (others) |other| h.pool.release(other);
        try h.expect_free();
        h.io.send_now_fault_probability = PRNG.Ratio.zero();
    }
}

test "answer: the request written behind is read at the completion, never in the call" {
    const h = try Harness.create();
    defer h.destroy();

    // Both in the receive buffer before the first is answered.
    try h.request_read(request ++ request);
    try h.answer_place(.keep);
    try std.testing.expectEqual(@as(u32, 1), h.ready);
    try h.run_until(.ready);
    try std.testing.expectEqual(@as(u32, 2), h.ready);
    try std.testing.expectEqualStrings(answer, h.received());
    try h.answer_place(.close);
    try h.run_until(.free);
    try h.expect_free();
    try std.testing.expectEqualStrings(answer ++ answer, h.received());
}

test "answer: told keep-alive before a stop, its connection is kept after it" {
    // What the header said is what happens. The stop begins while the
    // send is out: the next request, written the moment the client has
    // the answer, is read and answered, and that answer says close.
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    const conn = h.conn_of();
    const kept = http_response.backfill_headers(&conn.send_buf, 0, null, false);
    try std.testing.expectEqual(http_response.After.keep, conn.after_decide(kept.after));
    conn.set_response(kept.offset, kept.len, kept.after);
    try std.testing.expectEqual(http_response.After.keep, conn.response_after);
    h.bounds.stopping = true;
    try h.run_until(.receiving);
    try std.testing.expectEqual(@as(u32, 0), h.closed);
    try std.testing.expect(std.mem.indexOf(u8, h.received(), "Connection: keep-alive") != null);

    const first_len = h.received().len;
    h.io.inject_bytes(client, request);
    try h.run_until(.ready);
    try std.testing.expectEqual(@as(u32, 2), h.ready);
    // Written during the stop: it says close, and closes.
    const last = http_response.backfill_headers(&conn.send_buf, 0, null, false);
    try std.testing.expectEqual(http_response.After.close, conn.after_decide(last.after));
    conn.set_response(last.offset, last.len, last.after);
    try std.testing.expectEqual(http_response.After.close, conn.response_after);
    try h.run_until(.free);
    try h.expect_free();
    const second = h.received()[first_len..];
    try std.testing.expect(std.mem.indexOf(u8, second, "Connection: close") != null);
    try std.testing.expect(std.mem.indexOf(u8, second, "keep-alive") == null);
}

test "answer: told keep-alive, read slowly past a stop's grace, and still read for its own" {
    const grace_ticks = 10;
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    const conn = h.conn_of();
    const kept = http_response.backfill_headers(&conn.send_buf, 0, null, false);
    conn.set_response(kept.offset, kept.len, kept.after);
    h.bounds.stopping = true;
    h.io.stall_client(client, true);
    // The stop's grace passes with the answer still out.
    for (0..grace_ticks * 2) |_| {
        h.tick();
        h.bounds.stop_let_go(&h.conns, grace_ticks);
        try std.testing.expectEqual(.sending, conn.state);
    }
    h.io.stall_client(client, false);
    try h.run_until(.receiving);
    // Its client has the answer now, and may write: not let go yet.
    h.bounds.stop_let_go(&h.conns, grace_ticks);
    try std.testing.expectEqual(connection_bounds.Bound.Ending.none, conn.bound.ending);
    for (0..grace_ticks - 1) |_| {
        h.tick();
        h.bounds.stop_let_go(&h.conns, grace_ticks);
        try std.testing.expectEqual(connection_bounds.Bound.Ending.none, conn.bound.ending);
    }
    // Quiet for its grace: let go, as any idle connection of the stop.
    h.tick();
    h.bounds.stop_let_go(&h.conns, grace_ticks);
    try std.testing.expectEqual(connection_bounds.Bound.Ending.let_go, conn.bound.ending);
    try h.run_until(.free);
    try h.expect_free();
}

test "answer: told keep-alive, a stop, and the request written behind is answered" {
    const h = try Harness.create();
    defer h.destroy();

    // Both in the receive buffer before the first is answered.
    try h.request_read(request ++ request);
    const conn = h.conn_of();
    const kept = http_response.backfill_headers(&conn.send_buf, 0, null, false);
    conn.set_response(kept.offset, kept.len, kept.after);
    h.bounds.stopping = true;
    try h.run_until(.ready);
    try std.testing.expectEqual(@as(u32, 2), h.ready);
    try std.testing.expectEqual(@as(u32, 0), h.closed);
    try h.answer_place(.close);
    try h.run_until(.free);
    try h.expect_free();
}

test "answer: a server that stops ends the connection when the send comes back" {
    const h = try Harness.create();
    defer h.destroy();

    try h.request_read(request);
    h.bounds.stopping = true;
    h.io.stall_client(client, true);
    try h.answer_place(.close);
    // The stop waits for it: the connection is in use while it is out.
    for (0..16) |_| {
        h.run();
        try std.testing.expectEqual(.sending, h.conn_of().state);
        try std.testing.expectEqual(@as(u32, 0), h.closed);
    }
    h.io.stall_client(client, false);
    try h.run_until(.free);
    try h.expect_free();
    try std.testing.expectEqualStrings(answer, h.received());
}
