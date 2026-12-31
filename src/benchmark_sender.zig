//! The sender of `kissly benchmark`: it plays the requests the
//! developer's program sent (`benchmark_forward.zig` kept them) to a
//! server as fast as the server answers, over a given number of
//! connections. Closed-loop: each connection waits for its answer before
//! it sends its next request, and never waits otherwise.
//!
//! **Port source:** `examples/ecommerce-zig/benchmark_load.zig`, the
//! shop's load, copied whole and cut down (itself a transplant of
//! TigerBeetle's `src/tigerbeetle/benchmark_load.zig`).
//!
//! **Kept from it:** one IO instance (`dte/io.zig`, the server's own
//! primitive) drives every connection from one thread; a connection is a
//! `Client` with its one completion and the states connecting, writing,
//! reading; `on_connect`, `on_send`, `on_recv` and the response's
//! framing by its head and `Content-Length`; a connection that fails is
//! ended by `terminate`, and the run ends when none is at work.
//!
//! **Cut, each because the sender is given what the load made up:**
//!
//! - The op mix, the PRNG and the bodies built field by field
//!   (principled): the requests are the program's, byte for byte.
//! - The histogram, the percentiles and the report (principled): the
//!   times of a request are the server's own (`benchmark_requests.zig`),
//!   and the answers are counted by the server (`benchmark_counts.zig`).
//!   The sender says only how long the requests took together.
//! - The probe of the server (principled): `benchmark_round.zig` started
//!   it and waited until it served.
//! - "No reconnect" (flaw fix): the server closes a connection after a
//!   failure page, and one failed answer must not take every later
//!   request of the pass with it. A connection that ended is opened
//!   again, a bounded number of times (`reconnects_max`).
//!
//! **Ours (the load has none of it):**
//!
//! - Two ways to play (`Way`). `repeated`: the requests over and over in
//!   whole passes, any connection taking the next, each given a fresh
//!   reference (a reference names one operation): the reads, which
//!   change nothing. `once`: each visitor's requests in their order, one
//!   at a time, visitors side by side, the request that arrived first
//!   going first, with the reference and visitor it had: writes and the
//!   mix. At one connection that is the order they arrived in.
//! - A cookie for each visitor, as a browser keeps it (`once`): the
//!   request is sent with what this server set for its visitor, in
//!   place of what the round's server had set.
//! - The processor time of the sender's own thread, so that a rate the
//!   sender held back is said as "at least".
//!
//! A stream is not played: an answer in chunks is counted (`streams`)
//! and its connection closed.

const std = @import("std");
const posix = std.posix;
const assert = std.debug.assert;

const stdx = @import("stdx");

const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const forward = @import("benchmark_forward.zig");
const http = @import("dte/http.zig");
const reference_given = @import("dte/reference_given.zig");
const IO = @import("dte/io.zig").IO;

const Request = forward.Request;

/// The most connections: the most the server takes at once.
pub const connections_max = constants.connections_max;

/// What is held of an answer while its head is read. The head of a
/// server's answer is under 1 KiB (`http_response.zig`); its body is
/// counted and dropped as it comes.
const recv_buf_size: u32 = 64 * 1024;

/// What is held of a request's head on its way out: the head kept (at
/// most the server's limit), its cookie written new, and its
/// reference's line.
const write_buf_size: u32 = http.max_header_size + auth.cookie_value_max +
    reference_given.line_size + 2;

/// How often the loop looks at the clock and at Ctrl-C.
const tick_ns: u64 = 1 * std.time.ns_per_ms;

/// How often one connection is opened again in a pass: a server that
/// closes after every answer is still played, and one that takes no
/// connection ends the pass.
const reconnects_max: u32 = 100_000;

pub const Way = union(enum) {
    /// Whole passes until this long has passed; one pass when it is 0.
    repeated: struct { least_ns: u64 },
    once,
};

pub const Plan = struct {
    port: u16,
    /// The round's requests, and which of them are played, in the order
    /// they arrived in.
    requests: []const Request,
    order: []const u32,
    /// How many visitors the round had.
    visitors: u32,
    connections: u32,
    way: Way,
    /// The pass is given up when it takes longer.
    deadline_ns: u64,
    stop: *const std.atomic.Value(bool),
    /// A fault planted by a test (`Fault`); none in the command.
    fault: Fault = .none,
};

/// The sender broken on purpose, each to be caught by the counts
/// (DESIGN-3, "the deliberate breaks"): only tests set one.
pub const Fault = enum {
    none,
    /// The last request is left out.
    request_dropped,
    /// Every request is sent without the cookie this server set.
    cookies_dropped,
    /// Every body is sent one byte short.
    body_cut,
    /// Before each request the sender is busy with nothing.
    slow,
};

pub const Played = struct {
    /// Requests answered whole.
    answered: u64 = 0,
    /// Whole passes of `order` (`repeated`); 1 for `once`.
    passes: u32 = 0,
    /// From the first request sent to the last answer read.
    duration_ns: u64 = 0,
    /// The sender's own thread's time on a processor, over the same.
    sender_ns: u64 = 0,
    /// Requests whose connection ended before their answer was whole.
    unanswered: u64 = 0,
    /// Answers that were a live page's stream.
    streams: u64 = 0,
    /// The pass passed its deadline, or the command was stopped.
    given_up: bool = false,
};

// --- Client state machine ---

const State = enum {
    connecting,
    /// Connected, with no request to send now.
    idle,
    writing_head,
    writing_body,
    reading,
    done,
    failed,
};

const Runner = struct {
    io: *IO,
    plan: *const Plan,
    address: std.net.Address,
    clients: []Client,
    active: u32,
    timer: std.time.Timer,
    played: Played = .{},
    random: std.Random,

    /// No further request is begun: the passes asked for are played
    /// (`repeated`), or the pass is given up.
    closing: bool = false,
    last_answer_ns: u64 = 0,
    /// `repeated`: the next place in `order`, counted on through the
    /// passes.
    cursor: u64 = 0,

    // `once`: the places in `order` whose visitor waits for nothing,
    // the first to arrive first; the place after each of its visitor's;
    // and how many are still to be answered or given up.
    ready: std.PriorityQueue(u32, void, place_order),
    next_of: []u32,
    left: u64 = 0,
    /// A visitor's cookie as this server set it: an index into
    /// `cookies`, 0 for none yet.
    jar: []u32,
    cookies: std.ArrayListUnmanaged([auth.cookie_value_max]u8),

    const none: u32 = std.math.maxInt(u32);

    fn place_order(_: void, a: u32, b: u32) std.math.Order {
        return std.math.order(a, b);
    }

    /// The place in `order` an idle connection plays next, or null.
    fn take(runner: *Runner) ?u32 {
        const plan = runner.plan;
        switch (plan.way) {
            .repeated => |repeated| {
                if (runner.closing) return null;
                const place: u32 = @intCast(runner.cursor % plan.order.len);
                // Only whole passes: the last ends where the next would
                // begin, once the time asked for has passed.
                if (place == 0 and runner.cursor > 0) {
                    if (runner.timer.read() >= repeated.least_ns) {
                        runner.closing = true;
                        return null;
                    }
                }
                runner.cursor += 1;
                return place;
            },
            .once => return if (runner.closing) null else runner.ready.removeOrNull(),
        }
    }

    /// The request at `place` is over: answered, or given up.
    fn finished(runner: *Runner, place: u32, answered: bool) void {
        const plan = runner.plan;
        if (answered) runner.played.answered += 1 else runner.played.unanswered += 1;
        runner.last_answer_ns = runner.timer.read();
        switch (plan.way) {
            .repeated => {},
            .once => {
                assert(runner.left > 0);
                runner.left -= 1;
                const next = runner.next_of[place];
                // Room for every place was made at the start.
                if (next != none) runner.ready.add(next) catch unreachable;
            },
        }
    }

    /// Whether every request was begun and is over.
    fn all_over(runner: *const Runner) bool {
        return runner.closing or (runner.plan.way == .once and runner.left == 0);
    }

    /// Give every idle connection a request, while there is one.
    fn idle_start(runner: *Runner) void {
        for (runner.clients) |*client| {
            if (client.state != .idle) continue;
            const place = runner.take() orelse break;
            advance_send(client, place);
        }
        if (!runner.all_over()) return;
        for (runner.clients) |*client| {
            if (client.state == .idle) terminate(client, .done);
        }
    }
};

const Client = struct {
    fd: IO.fd_t,
    completion: IO.Completion,
    runner: *Runner,

    state: State,
    reconnects: u32,
    /// The place in `order` of the request on its way; valid while
    /// writing and reading.
    place: u32,

    // Write path.
    write_buf: [write_buf_size]u8,
    write_len: u32,
    write_offset: u32,
    body_offset: u32,

    // Read path.
    read_buf: [recv_buf_size]u8,
    read_len: u32,
    /// Of the answer's body, once its head is read.
    body_left: ?u64,
    /// The answer asks for the connection to be closed after it.
    closes: bool,

    fn request(client: *const Client) *const Request {
        const plan = client.runner.plan;
        return &plan.requests[plan.order[client.place]];
    }
};

fn connect(client: *Client) void {
    const runner = client.runner;
    client.fd = runner.io.open_client_socket(posix.AF.INET) catch {
        client.fd = -1;
        return terminate(client, .failed);
    };
    client.state = .connecting;
    runner.io.connect(client.fd, runner.address, &client.completion, @ptrCast(client), on_connect);
}

fn on_connect(ctx_raw: *anyopaque, result: i32) void {
    const client: *Client = @alignCast(@ptrCast(ctx_raw));
    assert(client.state == .connecting);

    if (result < 0) {
        terminate(client, .failed);
        return;
    }
    client.state = .idle;
    client.runner.idle_start();
}

/// The connection ended with no request on its way, or its request was
/// given up: open it again, while it may be.
fn reconnect(client: *Client) void {
    assert(client.state != .done);
    assert(client.state != .failed);
    const runner = client.runner;
    runner.io.close(client.fd);
    client.fd = -1;
    client.reconnects += 1;
    if (client.reconnects > reconnects_max or runner.all_over()) {
        return terminate(client, if (runner.all_over()) .done else .failed);
    }
    connect(client);
}

fn advance_send(client: *Client, place: u32) void {
    assert(client.state == .idle);
    const runner = client.runner;
    client.place = place;
    if (runner.plan.fault == .slow) fault_spin();
    client.write_len = build_head(runner, client.request(), &client.write_buf);
    assert(client.write_len > 0);
    client.write_offset = 0;
    client.body_offset = 0;
    client.state = .writing_head;
    submit_send(client);
}

/// How long the `slow` fault holds the sender's thread before each
/// request, at work: a sender that is the slow part is one that is
/// busy, and that is what its thread's time on a processor shows.
const fault_spin_ns = 2 * std.time.ns_per_ms;

fn fault_spin() void {
    const start = thread_ns();
    // Bounded: the thread's own clock moves while it turns.
    while (thread_ns() - start < fault_spin_ns) std.atomic.spinLoopHint();
}

/// The request's body as it is sent.
fn body_of(runner: *const Runner, request: *const Request) []const u8 {
    const body = request.body();
    if (runner.plan.fault == .body_cut and body.len > 0) return body[0 .. body.len - 1];
    return body;
}

fn submit_send(client: *Client) void {
    const slice = switch (client.state) {
        .writing_head => client.write_buf[client.write_offset..client.write_len],
        .writing_body => body_of(client.runner, client.request())[client.body_offset..],
        else => unreachable,
    };
    assert(slice.len > 0);
    client.runner.io.send(client.fd, slice, &client.completion, @ptrCast(client), on_send);
}

fn on_send(ctx_raw: *anyopaque, result: i32) void {
    const client: *Client = @alignCast(@ptrCast(ctx_raw));
    assert(client.state == .writing_head or client.state == .writing_body);

    if (result <= 0) return given_up(client);
    const body = body_of(client.runner, client.request());
    if (client.state == .writing_head) {
        client.write_offset += @intCast(result);
        assert(client.write_offset <= client.write_len);
        if (client.write_offset < client.write_len) return submit_send(client);
        if (body.len > 0) {
            client.state = .writing_body;
            return submit_send(client);
        }
    } else {
        client.body_offset += @intCast(result);
        assert(client.body_offset <= body.len);
        if (client.body_offset < body.len) return submit_send(client);
    }

    // Full request sent; transition to reading.
    client.state = .reading;
    client.read_len = 0;
    client.body_left = null;
    client.closes = false;
    submit_recv(client);
}

fn submit_recv(client: *Client) void {
    assert(client.state == .reading);
    const slice = client.read_buf[client.read_len..];
    assert(slice.len > 0);
    client.runner.io.recv(client.fd, slice, &client.completion, @ptrCast(client), on_recv);
}

/// The request on its way has no answer: its connection ended.
fn given_up(client: *Client) void {
    const runner = client.runner;
    const place = client.place;
    client.state = .idle;
    runner.finished(place, false);
    reconnect(client);
    runner.idle_start();
}

fn on_recv(ctx_raw: *anyopaque, result: i32) void {
    const client: *Client = @alignCast(@ptrCast(ctx_raw));
    assert(client.state == .reading);
    const runner = client.runner;

    // 0 = peer closed mid-response; <0 = recv error.
    if (result <= 0) return given_up(client);

    if (client.body_left) |left| {
        // The body is counted and dropped. More than was stated is no
        // answer of the server's.
        const count: u64 = @intCast(result);
        if (count > left) return given_up(client);
        client.body_left = left - count;
    } else {
        client.read_len += @intCast(result);
        assert(client.read_len <= client.read_buf.len);
        const held = client.read_buf[0..client.read_len];
        const head_end = std.mem.indexOf(u8, held, "\r\n\r\n") orelse {
            // A head larger than the buffer is none of the server's.
            if (client.read_len == client.read_buf.len) return given_up(client);
            return submit_recv(client);
        };
        const head = response_head(held[0..head_end]) orelse return given_up(client);
        if (head.stream) {
            runner.played.streams += 1;
            return given_up(client);
        }
        if (head.cookie) |value| cookie_keep(runner, client.request(), value);
        client.closes = head.closes;
        const body_len = if (client.request().method == .head) 0 else head.body_len;
        const arrived = client.read_len - (head_end + 4);
        if (arrived > body_len) return given_up(client);
        client.body_left = body_len - arrived;
        client.read_len = 0;
    }
    if (client.body_left.? > 0) return submit_recv(client);

    // The answer is whole.
    const place = client.place;
    client.state = .idle;
    runner.finished(place, true);
    if (client.closes) reconnect(client);
    runner.idle_start();
}

/// Mark client terminal, close the fd, decrement active count. The
/// runner's main loop uses `runner.active == 0` as the exit signal.
fn terminate(client: *Client, final: State) void {
    assert(final == .done or final == .failed);
    assert(client.state != .done);
    assert(client.state != .failed);
    client.state = final;
    if (client.fd >= 0) client.runner.io.close(client.fd);
    client.fd = -1;
    assert(client.runner.active > 0);
    client.runner.active -= 1;
}

// --- The request as it is sent ---

/// The head of `request` as this pass sends it, with its empty line:
/// the head kept, the identity cookie's value replaced by what this
/// server set for the visitor (`once`), and the reference's line.
fn build_head(runner: *Runner, request: *const Request, buf: *[write_buf_size]u8) u32 {
    const head = request.head();
    var len: usize = 0;
    const kept_cookie: ?[]const u8 = switch (runner.plan.way) {
        .repeated => null,
        .once => kept: {
            if (runner.plan.fault == .cookies_dropped) break :kept null;
            const index = runner.jar[request.visitor];
            break :kept if (index == 0) null else &runner.cookies.items[index];
        },
    };
    if (request.cookie_len > 0 and kept_cookie != null) {
        const before = head[0..request.cookie_start];
        const after = head[request.cookie_start + request.cookie_len ..];
        for ([_][]const u8{ before, kept_cookie.?, after }) |part| {
            stdx.copy_disjoint(.exact, u8, buf[len..][0..part.len], part);
            len += part.len;
        }
    } else {
        stdx.copy_disjoint(.exact, u8, buf[0..head.len], head);
        len = head.len;
    }
    // A reference names one operation: a request played many times is
    // given a fresh one each time, and one played once the one it had.
    const given: reference_given.Given = switch (runner.plan.way) {
        .repeated => .{ .reference = drawn(runner.random), .visitor = drawn(runner.random) },
        .once => request.given,
    };
    var line_buffer: [reference_given.line_size]u8 = undefined;
    const line = reference_given.line_write(&line_buffer, given);
    stdx.copy_disjoint(.exact, u8, buf[len..][0..line.len], line);
    len += line.len;
    stdx.copy_disjoint(.exact, u8, buf[len..][0..2], "\r\n");
    return @intCast(len + 2);
}

fn drawn(random: std.Random) u128 {
    // Bounded: zero is one value of 2^128.
    while (true) {
        const value = random.int(u128);
        if (value != 0) return value;
    }
}

/// Keep the cookie the server set for the visitor of `request`
/// (`once`): its later requests are sent with it.
fn cookie_keep(runner: *Runner, request: *const Request, value: []const u8) void {
    if (runner.plan.way != .once) return;
    if (value.len != auth.cookie_value_max) return;
    const index = &runner.jar[request.visitor];
    if (index.* == 0) {
        // Room for a cookie of every visitor was made at the start.
        runner.cookies.appendAssumeCapacity(undefined);
        index.* = @intCast(runner.cookies.items.len - 1);
    }
    stdx.copy_disjoint(.exact, u8, &runner.cookies.items[index.*], value);
}

// --- HTTP response parse helpers ---
//
// Pure functions with no I/O, driven from `on_recv`.

const ResponseHead = struct {
    body_len: u64,
    /// In chunks: a live page's stream, which has no end.
    stream: bool,
    closes: bool,
    /// The identity cookie's value, when the answer sets one.
    cookie: ?[]const u8,
};

/// The head of an answer, without its empty line. Null when it is none
/// of the server's.
fn response_head(head: []const u8) ?ResponseHead {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    if (!std.mem.startsWith(u8, lines.first(), "HTTP/1.1 ")) return null;
    var found: ResponseHead = .{ .body_len = 0, .stream = false, .closes = false, .cookie = null };
    // Bounded by the head, which is within the receive buffer.
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " ");
        if (std.ascii.eqlIgnoreCase(name, "Content-Length")) {
            found.body_len = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.ascii.eqlIgnoreCase(name, "Transfer-Encoding")) {
            found.stream = true;
        } else if (std.ascii.eqlIgnoreCase(name, "Connection")) {
            found.closes = std.ascii.eqlIgnoreCase(value, "close");
        } else if (std.ascii.eqlIgnoreCase(name, "Set-Cookie")) {
            const prefix = auth.cookie_name ++ "=";
            if (!std.mem.startsWith(u8, value, prefix)) continue;
            const rest = value[prefix.len..];
            found.cookie = rest[0 .. std.mem.indexOfScalar(u8, rest, ';') orelse rest.len];
        }
    }
    return found;
}

// --- The pass ---

fn thread_ns() u64 {
    const time = posix.clock_gettime(.THREAD_CPUTIME_ID) catch return 0;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

/// For `once`: the place after each place of the same visitor, and the
/// first place of each visitor ready.
fn order_link(runner: *Runner, gpa: std.mem.Allocator) !void {
    const plan = runner.plan;
    const last_of = try gpa.alloc(u32, plan.visitors);
    defer gpa.free(last_of);

    @memset(last_of, Runner.none);
    @memset(runner.next_of, Runner.none);
    try runner.ready.ensureTotalCapacity(plan.order.len);
    for (plan.order, 0..) |number, place| {
        const visitor = plan.requests[number].visitor;
        assert(visitor < plan.visitors);
        if (last_of[visitor] == Runner.none) {
            runner.ready.add(@intCast(place)) catch unreachable;
        } else {
            runner.next_of[last_of[visitor]] = @intCast(place);
        }
        last_of[visitor] = @intCast(place);
    }
}

/// Play `plan` to its end. The sender's memory is `gpa`'s, and freed.
pub fn play(gpa: std.mem.Allocator, plan: *const Plan) !Played {
    assert(plan.port > 0);
    assert(plan.connections > 0);
    assert(plan.connections <= connections_max);
    assert(plan.order.len > 0);
    assert(plan.order.len <= forward.requests_max);
    assert(plan.deadline_ns > 0);

    var order = plan.order;
    if (plan.fault == .request_dropped) order = order[0 .. order.len - 1];
    var plan_played = plan.*;
    plan_played.order = order;
    if (order.len == 0) return .{ .passes = 1 };

    // Single IO instance drives every client. Same primitive as the
    // server (`dte/io.zig`).
    var io = try IO.init();
    defer io.deinit();

    const clients = try gpa.alloc(Client, plan.connections);
    defer gpa.free(clients);

    const once = plan.way == .once;
    const next_of = try gpa.alloc(u32, if (once) order.len else 0);
    defer gpa.free(next_of);

    const jar = try gpa.alloc(u32, if (once) plan.visitors else 0);
    defer gpa.free(jar);

    @memset(jar, 0);
    var csprng = std.Random.DefaultCsprng.init(seed: {
        var seed: [std.Random.DefaultCsprng.secret_seed_length]u8 = undefined;
        std.crypto.random.bytes(&seed);
        break :seed seed;
    });
    var runner: Runner = .{
        .io = &io,
        .plan = &plan_played,
        .address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, plan.port),
        .clients = clients,
        .active = plan.connections,
        .timer = std.time.Timer.start() catch @panic("clock unavailable"),
        .random = csprng.random(),
        .ready = std.PriorityQueue(u32, void, Runner.place_order).init(gpa, {}),
        .next_of = next_of,
        .left = if (once) order.len else 0,
        .jar = jar,
        .cookies = .empty,
    };
    defer runner.ready.deinit();
    defer runner.cookies.deinit(gpa);

    if (once) {
        try order_link(&runner, gpa);
        // The first is no visitor's: an index of 0 is "none yet".
        try runner.cookies.ensureTotalCapacity(gpa, @as(usize, plan.visitors) + 1);
        runner.cookies.appendAssumeCapacity(undefined);
    }
    for (clients) |*client| {
        client.* = .{
            .fd = -1,
            .completion = .{},
            .runner = &runner,
            .state = .connecting,
            .reconnects = 0,
            .place = 0,
            .write_buf = undefined,
            .write_len = 0,
            .write_offset = 0,
            .body_offset = 0,
            .read_buf = undefined,
            .read_len = 0,
            .body_left = null,
            .closes = false,
        };
    }
    const sender_before = thread_ns();
    runner.timer.reset();
    for (clients) |*client| connect(client);

    // Drive the ring until every client has reached a terminal state.
    while (runner.active > 0) {
        io.run_once_for_ns(tick_ns);
        if (runner.timer.read() < plan.deadline_ns and !plan.stop.load(.acquire)) continue;
        runner.played.given_up = true;
        break;
    }
    if (runner.played.given_up) give_up(&runner);

    runner.played.duration_ns = runner.last_answer_ns;
    runner.played.sender_ns = thread_ns() -| sender_before;
    runner.played.passes = switch (plan.way) {
        .repeated => @intCast(runner.cursor / order.len),
        .once => 1,
    };
    if (once) runner.played.unanswered += runner.left;
    return runner.played;
}

/// End every connection, and wait until the kernel has given back what
/// it held of them: the clients' memory is freed after.
fn give_up(runner: *Runner) void {
    for (runner.clients) |*client| {
        if (client.state == .done or client.state == .failed) continue;
        if (client.fd >= 0) runner.io.shutdown(client.fd, .both);
    }
    // No further request is begun, so each connection ends at its next
    // completion.
    runner.closing = true;
    // Bounded: a shut connection's receive or send comes back at once.
    const turns_max = 2 * std.time.ns_per_s / tick_ns;
    for (0..turns_max) |_| {
        if (runner.active == 0) return;
        for (runner.clients) |*client| {
            if (client.state == .idle) terminate(client, .done);
        }
        runner.io.run_once_for_ns(tick_ns);
    }
    @panic("benchmark sender: a connection did not end");
}

// ---------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------

const testing = std.testing;

test "benchmark sender: an answer's head" {
    const plain = response_head("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n" ++
        "Content-Length: 120\r\nConnection: keep-alive").?;
    try testing.expectEqual(120, plain.body_len);
    try testing.expect(!plain.stream);
    try testing.expect(!plain.closes);
    try testing.expectEqual(null, plain.cookie);

    const set = response_head("HTTP/1.1 200 OK\r\nSet-Cookie: other=1; Path=/\r\n" ++
        "Set-Cookie: " ++ auth.cookie_name ++ "=abc.def; Path=/; HttpOnly\r\n" ++
        "content-length: 0\r\nConnection: close").?;
    try testing.expectEqualStrings("abc.def", set.cookie.?);
    try testing.expect(set.closes);

    const stream = response_head("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked").?;
    try testing.expect(stream.stream);

    try testing.expectEqual(null, response_head("HTTP/1.0 200 OK"));
    try testing.expectEqual(null, response_head("HTTP/1.1 200 OK\r\nContent-Length: x"));
    try testing.expectEqual(null, response_head("HTTP/1.1 200 OK\r\nno colon"));
}

/// A server for a test: answers every request with a body that says
/// how many it has answered on all connections and the request's
/// cookie, and sets a cookie on the first request of each connection
/// that sent none.
const TestServer = struct {
    listener: posix.fd_t,
    port: u16,
    /// A thread serves one connection at a time: as many as the most
    /// connections a test plays over, and one.
    threads: [6]?std.Thread = @splat(null),
    lock: std.Thread.Mutex = .{},
    /// Every request's first line and what it sent of the headers the
    /// sender writes, a line each.
    seen: std.ArrayListUnmanaged(u8) = .empty,
    bodies: u64 = 0,

    fn start(server: *TestServer) !void {
        server.listener = try posix.socket(posix.AF.INET, posix.SOCK.STREAM, 0);
        var address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
        try posix.bind(server.listener, &address.any, address.getOsSockLen());
        try posix.listen(server.listener, 8);
        var bound: posix.sockaddr.in = undefined;
        var bound_len: posix.socklen_t = @sizeOf(posix.sockaddr.in);
        try posix.getsockname(server.listener, @ptrCast(&bound), &bound_len);
        server.port = std.mem.bigToNative(u16, bound.port);
        for (&server.threads) |*thread| thread.* = try std.Thread.spawn(.{}, serve, .{server});
    }

    fn stop(server: *TestServer) void {
        posix.shutdown(server.listener, .both) catch {};
        for (&server.threads) |*thread| thread.*.?.join();
        posix.close(server.listener);
        server.seen.deinit(testing.allocator);
    }

    fn serve(server: *TestServer) void {
        while (true) {
            const fd = posix.accept(server.listener, null, null, 0) catch return;
            server.connection(fd) catch {};
            posix.close(fd);
        }
    }

    fn connection(server: *TestServer, fd: posix.fd_t) !void {
        var buffer: [16 * 1024]u8 = undefined;
        var len: usize = 0;
        while (true) {
            const head_end = std.mem.indexOf(u8, buffer[0..len], "\r\n\r\n") orelse {
                const count = try posix.read(fd, buffer[len..]);
                if (count == 0) return;
                len += count;
                continue;
            };
            const read = forward.head_read(buffer[0..len]).head;
            const whole: usize = @intCast(read.len + read.body_len);
            while (len < whole) {
                const count = try posix.read(fd, buffer[len..]);
                if (count == 0) return;
                len += count;
            }
            var out: [512]u8 = undefined;
            const answered = try server.answer(buffer[0..head_end], read.body_len, &out);
            _ = try posix.write(fd, answered);
            stdx.copy_left(.exact, u8, buffer[0 .. len - whole], buffer[whole..len]);
            len -= whole;
        }
    }

    fn answer(server: *TestServer, head: []const u8, body_len: u64, out: []u8) ![]const u8 {
        server.lock.lock();
        defer server.lock.unlock();

        var lines = std.mem.splitSequence(u8, head, "\r\n");
        const first = lines.first();
        var cookie: []const u8 = "";
        var given: ?reference_given.Given = null;
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "Cookie: ")) cookie = line["Cookie: ".len..];
            if (reference_given.line_named(line)) given = reference_given.read(head);
        }
        server.bodies += body_len;
        try server.seen.writer(testing.allocator).print("{s} [{s}] {x}\n", .{
            first, cookie, if (given) |found| found.reference else 0,
        });
        // The cookie a new visitor is set names the visitor given.
        var set_buffer: [256]u8 = undefined;
        const set = if (cookie.len == 0 and given != null)
            try std.fmt.bufPrint(&set_buffer, "Set-Cookie: " ++ auth.cookie_name ++
                "={x:0>147}; Path=/\r\n", .{given.?.visitor})
        else
            "";
        return std.fmt.bufPrint(out, "HTTP/1.1 200 OK\r\n{s}Content-Length: 5\r\n" ++
            "Connection: keep-alive\r\n\r\nhello", .{set});
    }
};

/// The requests of a test's round: `visitors` visitors, each a POST
/// with no cookie and then GETs and POSTs with the cookie it was set.
fn test_requests(arena: std.mem.Allocator, visitors: u32, each: u32) ![]Request {
    const requests = try arena.alloc(Request, visitors * each);
    for (requests, 0..) |*request, number| {
        const visitor: u32 = @intCast(number % visitors);
        const turn = number / visitors;
        const get = turn % 2 == 1;
        const head = if (turn == 0)
            try std.fmt.allocPrint(arena, "POST /v{d}/t{d} HTTP/1.1\r\nHost: a\r\n" ++
                "Content-Length: 3\r\n", .{ visitor, turn })
        else
            try std.fmt.allocPrint(arena, "{s} /v{d}/t{d} HTTP/1.1\r\nCookie: " ++
                auth.cookie_name ++ "={s}\r\nContent-Length: {d}\r\n", .{
                if (get) "GET" else "POST",   visitor,                     turn,
                "r" ** auth.cookie_value_max, @as(u32, if (get) 0 else 3),
            });
        var out = try arena.alloc(u8, head.len + 4);
        const rewritten = forward.head_rewrite(
            try std.mem.concat(arena, u8, &.{ head, "\r\n" }),
            out,
        );
        const bytes = try std.mem.concat(arena, u8, &.{
            out[0..rewritten.len], if (get) "" else "abc",
        });
        request.* = .{
            .bytes = bytes,
            .head_len = rewritten.len,
            .cookie_start = rewritten.cookie_start,
            .cookie_len = rewritten.cookie_len,
            .visitor = visitor,
            .given = .{ .reference = number + 1, .visitor = 1000 + visitor },
            .method = if (get) .get else .other,
            .whole = true,
        };
    }
    return requests;
}

test "benchmark sender: once, each visitor in its order with the cookie this server set" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const visitors = 5;
    const each = 6;
    const requests = try test_requests(arena, visitors, each);
    const order = try arena.alloc(u32, requests.len);
    for (order, 0..) |*number, index| number.* = @intCast(index);
    var stop = std.atomic.Value(bool).init(false);

    for ([_]u32{ 1, 3, 5 }) |connections| {
        var server: TestServer = .{ .listener = -1, .port = 0 };
        try server.start();
        defer server.stop();

        const played = try play(testing.allocator, &.{
            .port = server.port,
            .requests = requests,
            .order = order,
            .visitors = visitors,
            .connections = connections,
            .way = .once,
            .deadline_ns = 30 * std.time.ns_per_s,
            .stop = &stop,
        });
        errdefer std.debug.print("\n{d} connections: {any}\n", .{ connections, played });
        try testing.expectEqual(requests.len, played.answered);
        try testing.expectEqual(0, played.unanswered);
        try testing.expectEqual(1, played.passes);
        try testing.expect(!played.given_up);
        try testing.expect(played.duration_ns > 0);
        try testing.expectEqual(visitors * (each / 2) * 3, server.bodies);

        // Each visitor's requests arrived in its order, each with the
        // reference it had, and from the second on with the cookie the
        // server set, not the one that was kept.
        var turns: [visitors]u32 = @splat(0);
        var lines = std.mem.tokenizeScalar(u8, server.seen.items, '\n');
        var seen: u32 = 0;
        while (lines.next()) |line| : (seen += 1) {
            const path_start = std.mem.indexOf(u8, line, "/v").? + 2;
            const visitor: u32 = line[path_start] - '0';
            const turn = turns[visitor];
            turns[visitor] += 1;
            var expected_buffer: [512]u8 = undefined;
            const cookie = if (turn == 0)
                ""
            else
                try std.fmt.bufPrint(expected_buffer[256..], auth.cookie_name ++ "={x:0>147}", .{
                    @as(u128, 1000 + visitor),
                });
            const expected = try std.fmt.bufPrint(expected_buffer[0..256], "/v{d}/t{d} HTTP/1.1 " ++
                "[{s}] {x}", .{ visitor, turn, cookie, turn * visitors + visitor + 1 });
            errdefer std.debug.print("\n{d} connections, saw: {s}\n", .{ connections, line });
            try testing.expect(std.mem.endsWith(u8, line, expected));
            // At one connection, the order they arrived in.
            if (connections == 1) try testing.expectEqual(seen % visitors, visitor);
        }
        try testing.expectEqual(requests.len, seen);
    }
}

test "benchmark sender: repeated, whole passes with the cookies kept and fresh references" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const requests = try test_requests(arena, 2, 6);
    // The GETs alone.
    var order: std.ArrayListUnmanaged(u32) = .empty;
    for (requests, 0..) |request, number| {
        if (request.method == .get) try order.append(arena, @intCast(number));
    }
    var stop = std.atomic.Value(bool).init(false);
    var server: TestServer = .{ .listener = -1, .port = 0 };
    try server.start();
    defer server.stop();

    var plan: Plan = .{
        .port = server.port,
        .requests = requests,
        .order = order.items,
        .visitors = 2,
        .connections = 3,
        .way = .{ .repeated = .{ .least_ns = 0 } },
        .deadline_ns = 30 * std.time.ns_per_s,
        .stop = &stop,
    };
    const one = try play(testing.allocator, &plan);
    try testing.expectEqual(1, one.passes);
    try testing.expectEqual(order.items.len, one.answered);

    plan.way = .{ .repeated = .{ .least_ns = 20 * std.time.ns_per_ms } };
    const many = try play(testing.allocator, &plan);
    try testing.expect(many.passes > 1);
    try testing.expectEqual(many.passes * order.items.len, many.answered);
    try testing.expect(many.duration_ns >= 20 * std.time.ns_per_ms);
    try testing.expectEqual(0, many.unanswered);

    // Every request with the cookie that was kept, and no reference
    // twice.
    var references: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.tokenizeScalar(u8, server.seen.items, '\n');
    while (lines.next()) |line| {
        try testing.expect(std.mem.indexOf(u8, line, "=" ++ "r" ** auth.cookie_value_max) != null);
        const reference = line[std.mem.lastIndexOfScalar(u8, line, ' ').? + 1 ..];
        try testing.expect(reference.len > 1);
        const entry = try references.getOrPut(arena, reference);
        try testing.expect(!entry.found_existing);
    }
}

test "benchmark sender: each fault planted is seen by the server, and a dead server ends the pass" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const requests = try test_requests(arena, 2, 4);
    const order = try arena.alloc(u32, requests.len);
    for (order, 0..) |*number, index| number.* = @intCast(index);
    var stop = std.atomic.Value(bool).init(false);
    var plan: Plan = .{
        .port = 0,
        .requests = requests,
        .order = order,
        .visitors = 2,
        .connections = 2,
        .way = .once,
        .deadline_ns = 30 * std.time.ns_per_s,
        .stop = &stop,
    };
    {
        var server: TestServer = .{ .listener = -1, .port = 0 };
        try server.start();
        defer server.stop();

        plan.port = server.port;
        plan.fault = .request_dropped;
        const dropped = try play(testing.allocator, &plan);
        try testing.expectEqual(requests.len - 1, dropped.answered);

        plan.fault = .cookies_dropped;
        server.seen.clearRetainingCapacity();
        _ = try play(testing.allocator, &plan);
        try testing.expect(std.mem.indexOf(u8, server.seen.items, "=" ++ "r" ** 147) != null);

        // A sender held at work: its thread's time says so, whatever
        // else the machine does (`benchmark_played.zig` then says "at
        // least").
        plan.fault = .slow;
        const slow = try play(testing.allocator, &plan);
        try testing.expectEqual(requests.len, slow.answered);
        try testing.expect(slow.sender_ns >= requests.len * fault_spin_ns);
        try testing.expect(slow.duration_ns >= requests.len * fault_spin_ns / 2);

        // A body one byte short: the server waits for the byte, and
        // the pass is given up at its deadline with requests unanswered.
        plan.fault = .body_cut;
        plan.deadline_ns = 300 * std.time.ns_per_ms;
        const cut = try play(testing.allocator, &plan);
        try testing.expect(cut.given_up);
        try testing.expect(cut.answered < requests.len);
        plan.deadline_ns = 30 * std.time.ns_per_s;
    }
    // Nobody listens: every connection fails, and the pass ends with
    // every request unanswered.
    plan.fault = .none;
    const dead = try play(testing.allocator, &plan);
    try testing.expectEqual(0, dead.answered);
    try testing.expectEqual(requests.len, dead.unanswered);
}
