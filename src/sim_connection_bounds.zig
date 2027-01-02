//! The bounds in time of a connection (`dte/connection_bounds.zig`),
//! through the whole server of the shop with `SimIO`: 128 clients that
//! hold every place in each way a client can, and beside them one that
//! behaves, which is served; and what must never be ended: a request in
//! progress, one that had arrived, a client that is slow and honest.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;
const App = @import("app.zig");
const SimIO = @import("sim_io.zig").SimIO;
const Trace = @import("trace.zig");
const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const marks = @import("dte/marks.zig");
const time_mod = @import("dte/time.zig");
const ServerType = @import("dte/server.zig").ServerType;

const Server = ServerType(App, SimIO, App.Storage);
const Connection = @typeInfo(@TypeOf(@as(Server, undefined).connections)).pointer.child;
const test_key: *const auth.Key = &auth.Key.init("framework-test-key-0123456789ab!");

/// The client that behaves, and another beside it.
const honest = 0;
const honest_other = 1;
/// The clients that hold every place.
const hostile_first = SimIO.client_small_first;
const hostile_count = constants.connections_max;
const hostile_end = hostile_first + hostile_count;
const second = 1_000 / constants.tick_ms;
/// The ticks in which a client is accepted and its request answered.
const answer_ticks_max = 60;

/// How often a client asks that is to keep its place. The rule
/// (`Bounds.idle_longest`): a connection idle for
/// `constants.connection_idle_min_ticks` gives its place up when every one
/// is taken and a client waits. From one answer to the first byte of the
/// next request is this and the ticks that byte takes, less those the
/// answer took: half the rule's time leaves the other half for them. To
/// ask once in the rule's own time is to be let go for some seeds.
const honest_ask_ticks = constants.connection_idle_min_ticks / 2;

const path = "/products";
const request_whole = "GET " ++ path ++ " HTTP/1.1\r\n\r\n";

comptime {
    assert(hostile_end <= SimIO.max_clients);
    assert(honest_other < hostile_first);
    assert(second % honest_ask_ticks == 0);
}

const Harness = struct {
    io: SimIO,
    storage: App.Storage,
    sm: App.SM,
    time: time_mod.TimeSim,
    tracer: Trace.Tracer,
    server: Server,

    fn create() !*Harness {
        const allocator = std.testing.allocator;
        var seed = PRNG.from_seed_testing();
        const h = try allocator.create(Harness);
        errdefer allocator.destroy(h);
        h.io.init_in_place(seed.int(u64));
        h.storage = try App.Storage.init(":memory:", App.schema());
        errdefer h.storage.deinit();
        h.sm = App.SM.init(&h.storage, 0, test_key);
        h.time = time_mod.init_time(.{});
        h.tracer = try Trace.Tracer.init(allocator, h.time.time(), .{});
        errdefer h.tracer.deinit(allocator);
        h.server = try Server.init(
            allocator,
            &h.io,
            &h.sm,
            &h.tracer,
            1,
            h.time.time(),
            null,
            null,
        );
        h.server.wire_connections();
        return h;
    }

    fn destroy(h: *Harness) void {
        const allocator = std.testing.allocator;
        h.server.deinit(allocator);
        h.tracer.deinit(allocator);
        h.storage.deinit();
        allocator.destroy(h);
    }

    fn tick(h: *Harness) void {
        h.server.tick();
        h.io.run_for_ns(constants.tick_ms * std.time.ns_per_ms);
    }

    fn ticks(h: *Harness, count: u32) void {
        for (0..count) |_| h.tick();
    }

    fn connect(h: *Harness, client: usize) !void {
        h.io.connect_client(client, h.server.listen_fd);
        for (0..3) |_| {
            h.tick();
            if (h.io.clients[client].accepted) return;
        }
        return error.TestUnexpectedResult;
    }

    /// A client asks, connected or waiting to be, and is answered.
    /// Returns the ticks it took.
    fn ask(h: *Harness, client: usize, ticks_max: u32) !u32 {
        h.io.inject_get(client, path);
        for (0..ticks_max) |ticks_waited| {
            h.tick();
            const response = h.io.read_response(client) orelse continue;
            try std.testing.expectEqual(@as(u16, 200), response.status_code);
            h.io.clear_response(client);
            return @intCast(ticks_waited + 1);
        }
        return error.TestUnexpectedResult;
    }

    /// Every place taken by a client that has sent nothing, one a tick,
    /// so that the first is the one idle longest.
    fn hostile_connect(h: *Harness) !void {
        for (hostile_first..hostile_end) |client| {
            h.io.connect_client(client, h.server.listen_fd);
            h.tick();
            try std.testing.expect(h.io.clients[client].accepted);
        }
        try std.testing.expectEqual(constants.connections_max, h.server.connections_used);
    }

    fn connection_of(h: *Harness, client: usize) ?*Connection {
        const fd = h.io.clients[client].fd;
        for (h.server.connections) |*conn| {
            if (conn.state != .free and conn.fd == fd) return conn;
        }
        return null;
    }

    fn hostile_open(h: *Harness) u32 {
        var open: u32 = 0;
        for (hostile_first..hostile_end) |client| {
            if (h.connection_of(client) != null) open += 1;
        }
        return open;
    }

    /// The client reads `count` bytes of what it holds, and makes room.
    fn read(h: *Harness, client: usize, count: u32) void {
        const sim = &h.io.clients[client];
        const taken = @min(count, sim.recv_len);
        stdx.copy_left(
            .exact,
            u8,
            sim.recv_buf[0 .. sim.recv_len - taken],
            sim.recv_buf[taken..sim.recv_len],
        );
        sim.recv_len -= taken;
    }
};

test "bounds: 128 idle connections: a new client is served at once in the place idle longest" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    h.ticks(second);
    // Nobody waits: nobody is ended.
    try std.testing.expectEqual(@as(u32, hostile_count), h.hostile_open());

    const mark = marks.check("bound: let go: for a client that waits");
    errdefer mark.clear();

    h.io.connect_client(honest, h.server.listen_fd);
    // Two ticks before it is accepted: its request takes no more than on
    // an empty server.
    h.tick();
    h.tick();
    try std.testing.expect(h.io.clients[honest].accepted);
    try mark.expect_hit();
    _ = try h.ask(honest, answer_ticks_max);

    // One place was wanted, and one given: that of the first.
    try std.testing.expectEqual(@as(u32, hostile_count - 1), h.hostile_open());
    try std.testing.expect(h.io.clients[hostile_first].server_closed);
    try std.testing.expect(h.connection_of(hostile_first + 1) != null);

    // And as many as wait at once, in the order they became idle.
    for (0..8) |client| if (client != honest) h.io.connect_client(client, h.server.listen_fd);
    h.tick();
    h.tick();
    for (0..8) |client| try std.testing.expect(h.io.clients[client].accepted);
    try std.testing.expectEqual(@as(u32, hostile_count - 8), h.hostile_open());
    for (hostile_first..hostile_end) |client| {
        const ended = client < hostile_first + 8;
        try std.testing.expectEqual(ended, h.connection_of(client) == null);
    }
}

test "bounds: 128 connections idle after an answer: the one answered longest ago gives way" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    for (hostile_first..hostile_end) |client| _ = try h.ask(client, answer_ticks_max);
    // The first asks again: it is no longer the one idle longest.
    _ = try h.ask(hostile_first, answer_ticks_max);
    h.ticks(second);

    h.io.connect_client(honest, h.server.listen_fd);
    _ = try h.ask(honest, answer_ticks_max);
    try std.testing.expect(h.connection_of(hostile_first) != null);
    try std.testing.expect(h.connection_of(hostile_first + 1) == null);
    try std.testing.expectEqual(@as(u32, hostile_count - 1), h.hostile_open());
}

test "bounds: a connection answered less than a second ago keeps its place, and gives it then" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    h.ticks(second);
    // All idle for a second, then all answered in one tick.
    h.io.recv_whole = true;
    for (hostile_first..hostile_end) |client| h.io.inject_get(client, path);
    h.ticks(3);
    for (hostile_first..hostile_end) |client| {
        try std.testing.expect(h.io.read_response(client) != null);
    }
    h.io.connect_client(honest, h.server.listen_fd);
    h.ticks(second - 10);
    try std.testing.expect(!h.io.clients[honest].accepted);
    try std.testing.expectEqual(@as(u32, hostile_count), h.hostile_open());
    h.ticks(12);
    try std.testing.expect(h.io.clients[honest].accepted);
    _ = try h.ask(honest, answer_ticks_max);
}

test "bounds: a request in progress is never ended for a client that waits" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    // Every one has sent part of a request but two, the last: the two
    // give way, and then a client waits until a place is free.
    for (hostile_first..hostile_end - 2) |client| h.io.inject_bytes(client, "GET /");
    h.ticks(2 * second);
    for ([_]usize{ 0, 1, 2 }) |client| h.io.connect_client(client, h.server.listen_fd);
    for ([_]usize{ 0, 1, 2 }) |client| h.io.inject_bytes(client, "GET /");
    h.ticks(2 * second);
    try std.testing.expectEqual(@as(u32, hostile_count - 2), h.hostile_open());
    try std.testing.expect(h.io.clients[0].accepted);
    try std.testing.expect(h.io.clients[1].accepted);
    try std.testing.expect(!h.io.clients[2].accepted);

    // One of them finishes its request, is answered whole, and waits a
    // second more: its place is the one given.
    h.io.inject_bytes(hostile_first, "products HTTP/1.1\r\n\r\n");
    h.ticks(answer_ticks_max);
    try std.testing.expect(h.io.read_response(hostile_first) != null);
    h.ticks(second);
    try std.testing.expect(h.io.clients[2].accepted);
    try std.testing.expect(h.connection_of(hostile_first) == null);
}

/// 128 clients send `head`, then a byte of `rest` every second.
fn dribble(head: []const u8, rest: []const u8) !void {
    const h = try Harness.create();
    defer h.destroy();

    // One that was there before them, and keeps being served: it asks
    // again well before its connection is idle for as long as gives a
    // place up (`honest_ask_ticks`), for every place is taken and a client
    // waits throughout.
    try h.connect(honest_other);
    for (hostile_first..hostile_end) |client| {
        h.io.connect_client(client, h.server.listen_fd);
        h.io.inject_bytes(client, head);
    }
    h.ticks(second / 2);
    try std.testing.expectEqual(constants.connections_max, h.server.connections_used);
    // One of them waits with the honest client, which came first.
    h.io.connect_client(honest, h.server.listen_fd);
    h.io.inject_get(honest, path);

    const mark = marks.check("bound: let go: its request did not arrive whole in time");
    errdefer mark.clear();

    const bound = constants.request_arrival_max_ticks / second;
    for (0..bound + 2) |sent| {
        for (hostile_first..hostile_end) |client| {
            if (h.io.clients[client].server_closed) continue;
            h.io.inject_bytes(client, rest[sent..][0..1]);
        }
        for (0..second / honest_ask_ticks) |_| {
            const answered = try h.ask(honest_other, honest_ask_ticks);
            h.ticks(honest_ask_ticks - answered);
        }
        // Not before its time, however little arrives.
        if (sent + 2 < bound) try std.testing.expect(!h.io.clients[honest].accepted);
    }
    try mark.expect_hit();
    try std.testing.expect(h.io.read_response(honest) != null);
    for (hostile_first..hostile_end - 1) |client| {
        try std.testing.expect(h.connection_of(client) == null);
        // Nothing was answered: nothing was asked.
        try std.testing.expectEqual(@as(u32, 0), h.io.clients[client].recv_len);
    }
}

test "bounds: 128 requests a byte at a time: each ended in its time, and who waits is served" {
    try dribble("G", "ET /products HTTP/1.1\r\nX-Slow: aaaaaaaaaaaaaaaaaaaaaa");
}

test "bounds: 128 bodies a byte at a time: each ended in its time, and who waits is served" {
    try dribble("POST /products HTTP/1.1\r\nContent-Length: 500\r\n\r\n", "{" ++ " " ** 60);
}

test "bounds: a request that arrives slowly and whole within its time is answered" {
    const h = try Harness.create();
    defer h.destroy();

    try h.connect(honest);
    // Its time runs from its first byte, not from the connection.
    h.ticks(2 * constants.request_arrival_max_ticks);
    const pieces = 18;
    for (0..pieces) |piece| {
        const from = piece * request_whole.len / pieces;
        const to = (piece + 1) * request_whole.len / pieces;
        h.io.inject_bytes(honest, request_whole[from..to]);
        h.ticks(second);
    }
    h.ticks(answer_ticks_max);
    try std.testing.expect(h.io.read_response(honest) != null);
}

test "bounds: an idle connection is closed after its time, and one that asks before it is not" {
    const h = try Harness.create();
    defer h.destroy();

    try h.connect(honest);
    try h.connect(honest_other);
    h.ticks(constants.connection_idle_max_ticks - 2 * second);
    try std.testing.expect(h.connection_of(honest) != null);
    _ = try h.ask(honest, answer_ticks_max);

    const mark = marks.check("bound: let go: idle for its time");
    errdefer mark.clear();

    h.ticks(4 * second);
    try mark.expect_hit();
    try std.testing.expect(h.connection_of(honest_other) == null);
    try std.testing.expect(h.io.clients[honest_other].server_closed);
    try std.testing.expect(h.connection_of(honest) != null);
    _ = try h.ask(honest, answer_ticks_max);
}

test "bounds: the tick wraps: an idle time across it is its length" {
    const h = try Harness.create();
    defer h.destroy();

    h.server.bounds.tick = std.math.maxInt(u32) - 10 * second;
    try h.connect(honest);
    h.ticks(30 * second);
    try std.testing.expect(h.server.bounds.tick < 30 * second);
    try std.testing.expect(h.connection_of(honest) != null);
    h.ticks(constants.connection_idle_max_ticks - 28 * second);
    try std.testing.expect(h.connection_of(honest) == null);
}

test "bounds: a request that had arrived when its place was given up is answered whole" {
    const h = try Harness.create();
    defer h.destroy();

    for (0..20) |round| {
        try h.hostile_connect();
        h.ticks(second);
        h.io.connect_client(honest, h.server.listen_fd);
        // In the tick that gives the place up, received after it: the
        // race a proxy loses.
        h.io.inject_get(hostile_first, path);
        if (round % 2 == 1) h.io.inject_get(hostile_first, path);
        h.server.tick();
        const conn = h.connection_of(hostile_first).?;
        try std.testing.expectEqual(.let_go, conn.bound.ending);
        h.io.run_for_ns(1);
        h.ticks(answer_ticks_max);

        const response = h.io.read_response(hostile_first) orelse
            return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u16, 200), response.status_code);
        const sim = &h.io.clients[hostile_first];
        const answer = sim.recv_buf[0..sim.recv_len];
        // It says so, and then it is: one answer, whole.
        try std.testing.expect(std.mem.indexOf(u8, answer, "Connection: close\r\n") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, answer, "HTTP/1.1 200"));
        try std.testing.expect(sim.server_closed);
        try std.testing.expect(h.io.clients[honest].accepted);

        for (0..hostile_end) |client| {
            if (h.io.clients[client].connected) h.io.disconnect_client(client);
        }
        h.ticks(5);
        try std.testing.expectEqual(@as(u32, 0), h.server.connections_used);
    }
}

/// `count` requests at once, and none of their answers read.
fn ask_many(h: *Harness, client: usize, count: u32) void {
    for (0..count) |_| h.io.inject_bytes(client, request_whole);
}

/// As many more as make `count` that the server has not taken yet: what
/// it holds of them is not counted, so the client is owed at least
/// `count - 1` answers from here on, however large one is.
fn ask_up_to(h: *Harness, client: usize, count: u32) void {
    const sim = &h.io.clients[client];
    const left = sim.send_len - sim.send_pos;
    if (sim.send_pos > 0) {
        const untaken = sim.send_buf[sim.send_pos..sim.send_len];
        stdx.copy_left(.exact, u8, sim.send_buf[0..left], untaken);
        sim.send_pos = 0;
        sim.send_len = left;
    }
    // The part of one the server took the beginning of counts for none.
    const whole: u32 = @intCast(left / request_whole.len);
    assert(whole <= count);
    ask_many(h, client, count - whole);
}

fn sending(h: *Harness, client: usize) bool {
    const conn = h.connection_of(client) orelse return false;
    return conn.state == .sending;
}

test "bounds: 128 clients that read a few bytes a second are cut, and who waits is served" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    // Answers for more than the client holds, so a send is always
    // waiting for it to read.
    for (hostile_first..hostile_end) |client| ask_many(h, client, 100);
    h.ticks(answer_ticks_max);
    for (hostile_first..hostile_end) |client| try std.testing.expect(sending(h, client));
    h.io.connect_client(honest, h.server.listen_fd);
    h.io.inject_get(honest, path);

    const mark = marks.check("bound: cut: its answer is read too slowly");
    errdefer mark.clear();

    const seconds = constants.send_progress_window_ticks / second;
    for (0..seconds + 4) |elapsed| {
        for (hostile_first..hostile_end) |client| h.read(client, 7);
        h.ticks(second);
        if (elapsed + 2 < seconds) {
            try std.testing.expectEqual(@as(u32, hostile_count), h.hostile_open());
        }
    }
    try mark.expect_hit();
    try std.testing.expectEqual(@as(u32, 0), h.hostile_open());
    try std.testing.expect(h.io.read_response(honest) != null);
}

test "bounds: a client on the slowest line that takes its answers is never cut" {
    const h = try Harness.create();
    defer h.destroy();

    try h.hostile_connect();
    ask_many(h, hostile_first, 100);
    h.ticks(answer_ticks_max);
    const a_second = constants.send_progress_bytes_min * second /
        constants.send_progress_window_ticks + 20;
    const sim = &h.io.clients[hostile_first];
    for (0..5 * constants.send_progress_window_ticks / second) |_| {
        // Owed more than it reads, throughout, or this says nothing. Not
        // asked only once the last request is taken: the answers to it
        // and to the one before may be less than a second's reading.
        ask_up_to(h, hostile_first, 100);
        const delivered = sim.delivered;
        h.read(hostile_first, a_second);
        h.ticks(second);
        try std.testing.expectEqual(delivered + a_second, sim.delivered);
        try std.testing.expect(sending(h, hostile_first));
        try std.testing.expectEqual(.none, h.connection_of(hostile_first).?.bound.ending);
    }

    // What it took before does not count for later: it stops, still owed.
    const mark = marks.check("bound: cut: its answer is read too slowly");
    errdefer mark.clear();
    h.ticks(2 * constants.send_progress_window_ticks + 2 * second);
    try std.testing.expect(h.connection_of(hostile_first) == null);
    try mark.expect_hit();
}
