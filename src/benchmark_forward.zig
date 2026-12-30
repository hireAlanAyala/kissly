//! The forwarder of `kissly benchmark`: it stands between the
//! developer's program and the round's server, so that the program's
//! requests can be played again (`benchmark_sender.zig`).
//!
//! `ADDRESS` names the forwarder. Every connection of the program is one
//! connection of the forwarder's to the server, and the bytes go through
//! in both directions as they come. On the way to the server each
//! request is read as far as its head and the length of its body, and
//! kept: its bytes, which visitor sent it, and its place in the order
//! the requests arrived in. Its head gets one line more, the reference
//! and the visitor the server is to use (`dte/reference_given.zig`); a
//! line of that name which the program sent is taken out. The way back
//! is not read at all: an answer in chunks and a live page's stream pass
//! as any bytes do.
//!
//! Who owns what. A pair owns its two sockets from the accept until both
//! are closed, which is when the kernel has given back every receive and
//! send of its (`Pair.end`, `Pair.completed`). When one side ends its
//! sending, the other side is told once what was still on the way has
//! been sent (`shutdown`), and the other direction goes on: a program
//! that ends its sending and reads the answer gets it. An error on
//! either socket ends the pair. The requests kept are the forwarder's
//! until its thread has ended, and its caller's from then on (`stop`).
//!
//! A request the forwarder cannot tell the end of (a body in chunks, two
//! lengths, a head over the server's limit) is one the server refuses:
//! from there the connection's bytes pass unread, and the round says
//! that not every request was kept (`Unkept.unframed`).
//!
//! Bounds. `pairs_max` connections at once, the server's own number; a
//! further one waits to be accepted, as it would at the server.
//! `requests_max` requests and `kept_bytes_max` bytes are kept of a
//! round; past either the requests still go through, the table is still
//! given, and the rates are not (DESIGN-3, "Refusals").
//!
//! The times of the table are the server's own, from taking a request up
//! to writing its answer (`benchmark_requests.zig`): the forwarder is in
//! none of them. What it costs is a processor of the machine while the
//! program runs (`docs/internal/decision-user-benchmark.md`, "The
//! forwarder").

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const posix = std.posix;

const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const http = @import("dte/http.zig");
const reference_given = @import("dte/reference_given.zig");
const IO = @import("dte/io.zig").IO;

/// The most requests of a round that are kept (DESIGN-3).
pub const requests_max = 1_000_000;

/// The most bytes of a round's requests that are kept (DESIGN-3): they
/// are held in memory until the command ends, two versions' at the most.
pub const kept_bytes_max = 256 * 1024 * 1024;

/// The most connections of the program at once: as many as the server
/// takes. One more waits in the listener's queue.
pub const pairs_max = constants.connections_max;

/// The longest head: the server's limit. A longer one it refuses.
const head_size_max = http.max_header_size;

/// What is held of the bytes on their way to the server before they are
/// read: a whole head and as much again, so a head is never cut by the
/// buffer's end.
const up_in_size = 2 * head_size_max;
/// What is held of them once read: a head with its line more, and room
/// for a body's bytes beside it.
const up_out_size = 4 * head_size_max;
/// What is held of the bytes on their way back: a response of the
/// server's is sent in pieces of at most this (`http.send_buf_max`).
const down_size = 64 * 1024;

comptime {
    assert(up_in_size >= head_size_max);
    assert(up_out_size >= head_size_max + reference_given.line_size + 2);
}

/// How long the forwarder waits for the kernel when nothing happens,
/// before it looks for a new connection: the server looks once a tick,
/// so a millisecond here is not what a new connection waits for.
const wait_ns = 1 * std.time.ns_per_ms;

/// How long connections are given to end by themselves once the program
/// has ended (`stop`): the server answers what is on the way and closes.
/// Past it they are ended.
const drain_ns = 2 * std.time.ns_per_s;

/// One request of the program, as it is played again.
pub const Request = struct {
    /// Its head without the empty line at its end and without a
    /// reference's line, then its body.
    bytes: []u8,
    head_len: u32,
    /// Where the identity cookie's value is in the head. None when the
    /// request sent none, or sent it twice, which names nobody.
    cookie_start: u32,
    cookie_len: u32,
    /// Which of the round's visitors sent it, counted from 0 in the
    /// order they first came.
    visitor: u32,
    /// What the server was told to use for it.
    given: reference_given.Given,
    method: Method,
    /// Its body arrived whole. One that did not is not played.
    whole: bool,

    pub fn head(request: *const Request) []const u8 {
        return request.bytes[0..request.head_len];
    }

    pub fn body(request: *const Request) []const u8 {
        return request.bytes[request.head_len..];
    }

    pub fn cookie(request: *const Request) ?[]const u8 {
        if (request.cookie_len == 0) return null;
        return request.bytes[request.cookie_start..][0..request.cookie_len];
    }
};

pub const Method = enum {
    /// A read: the build refuses a GET that writes.
    get,
    /// A GET answered with its headers alone.
    head,
    other,
};

/// Why not every request of the round was kept.
pub const Unkept = enum {
    /// Over `requests_max`.
    too_many,
    /// Over `kept_bytes_max`.
    too_much,
    /// A request whose end the forwarder could not tell.
    unframed,
};

/// What a round's forwarder kept.
pub const Kept = struct {
    /// In the order they arrived; every one whole.
    requests: []const Request,
    visitors: u32,
    unkept: ?Unkept,
};

// ---------------------------------------------------------------------
// A request's head.
// ---------------------------------------------------------------------

pub const Head = struct {
    /// With the empty line at its end.
    len: u32,
    body_len: u64,
    method: Method,
};

pub const HeadRead = union(enum) {
    /// Not all of it is there yet.
    more,
    /// Its end cannot be told, or it is over the server's limit.
    unframed,
    head: Head,
};

/// The head that begins `bytes`, as the server's parser frames it
/// (`http.parse_request`): to the first empty line, a body of
/// `Content-Length` bytes. What that parser refuses for its framing is
/// `unframed` here.
pub fn head_read(bytes: []const u8) HeadRead {
    const window = bytes[0..@min(bytes.len, head_size_max)];
    const end = std.mem.indexOf(u8, window, "\r\n\r\n") orelse {
        return if (bytes.len >= head_size_max) .unframed else .more;
    };
    const head = window[0..end];
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const request_line = lines.first();
    const method_end = std.mem.indexOfScalar(u8, request_line, ' ') orelse return .unframed;
    const method_name = request_line[0..method_end];
    const method: Method = if (std.mem.eql(u8, method_name, "GET"))
        .get
    else if (std.mem.eql(u8, method_name, "HEAD"))
        .head
    else
        .other;

    var length: ?u64 = null;
    // Bounded by the head.
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return .unframed;
        const name = line[0..colon];
        if (std.ascii.eqlIgnoreCase(name, "Transfer-Encoding")) return .unframed;
        if (!std.ascii.eqlIgnoreCase(name, "Content-Length")) continue;
        const stated = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (stated.len == 0) return .unframed;
        for (stated) |digit| {
            if (!std.ascii.isDigit(digit)) return .unframed;
        }
        const value = std.fmt.parseInt(u64, stated, 10) catch return .unframed;
        if (length) |first| {
            if (first != value) return .unframed;
        }
        length = value;
    }
    return .{ .head = .{
        .len = @intCast(end + 4),
        .body_len = length orelse 0,
        .method = method,
    } };
}

pub const Rewritten = struct {
    /// The head's lines that are kept, each with its end, and no empty
    /// line after them.
    len: u32,
    cookie_start: u32,
    cookie_len: u32,
};

/// The lines of `head` (which ends with its empty line) written into
/// `out` without any line of a reference's name, and where the identity
/// cookie's value is in what was written.
pub fn head_rewrite(head: []const u8, out: []u8) Rewritten {
    assert(std.mem.endsWith(u8, head, "\r\n\r\n"));
    assert(out.len >= head.len);
    var rewritten: Rewritten = .{ .len = 0, .cookie_start = 0, .cookie_len = 0 };
    var cookies: u32 = 0;
    var lines = std.mem.splitSequence(u8, head[0 .. head.len - 4], "\r\n");
    var first = true;
    // Bounded by the head.
    while (lines.next()) |line| {
        defer first = false;

        if (!first and reference_given.line_named(line)) continue;
        if (!first and line.len > 6 and std.ascii.eqlIgnoreCase(line[0..7], "Cookie:")) {
            cookie_find(line, rewritten.len, &rewritten, &cookies);
        }
        stdx.copy_disjoint(.exact, u8, out[rewritten.len..][0..line.len], line);
        stdx.copy_disjoint(.exact, u8, out[rewritten.len + line.len ..][0..2], "\r\n");
        rewritten.len += @intCast(line.len + 2);
    }
    // Sent twice it names nobody (`http.cookie_pairs_scan`).
    if (cookies != 1) rewritten.cookie_len = 0;
    return rewritten;
}

/// The identity cookie's pairs in one `Cookie` line, which is written at
/// `line_start`: as the server reads them, each pair trimmed and its
/// name compared whole.
fn cookie_find(line: []const u8, line_start: u32, rewritten: *Rewritten, cookies: *u32) void {
    var offset: usize = "Cookie:".len;
    var pairs = std.mem.splitScalar(u8, line[offset..], ';');
    while (pairs.next()) |pair| {
        defer offset += pair.len + 1;

        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const name = std.mem.trim(u8, pair[0..equals], " \t");
        if (!std.mem.eql(u8, name, auth.cookie_name)) continue;
        const value = std.mem.trim(u8, pair[equals + 1 ..], " \t");
        cookies.* += 1;
        if (value.len == 0) continue;
        const value_start = @intFromPtr(value.ptr) - @intFromPtr(line.ptr);
        rewritten.cookie_start = line_start + @as(u32, @intCast(value_start));
        rewritten.cookie_len = @intCast(value.len);
    }
}

// ---------------------------------------------------------------------
// What is kept.
// ---------------------------------------------------------------------

/// The requests of a round, as they are kept: the forwarder's thread
/// writes, and its caller reads once that thread has ended.
pub const Keeper = struct {
    arena: std.heap.ArenaAllocator,
    requests: std.ArrayListUnmanaged(Request) = .empty,
    /// Each visitor's number, by the id its cookie names.
    visitors: std.AutoHashMapUnmanaged(u128, u32) = .empty,
    bytes: u64 = 0,
    unkept: ?Unkept = null,
    random: std.Random,

    const key_published: auth.Key = auth.Key.init(auth.key_development);

    pub fn init(gpa: std.mem.Allocator, random: std.Random) Keeper {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa), .random = random };
    }

    pub fn deinit(keeper: *Keeper) void {
        keeper.arena.deinit();
    }

    fn drawn(keeper: *Keeper) u128 {
        // Bounded: zero is one value of 2^128.
        while (true) {
            const value = keeper.random.int(u128);
            if (value != 0) return value;
        }
    }

    /// What the server is to use for the next request.
    pub fn give(keeper: *Keeper) reference_given.Given {
        return .{ .reference = keeper.drawn(), .visitor = keeper.drawn() };
    }

    /// Keep the request whose rewritten head is `head`: its number, or
    /// null when it is not kept (a bound was passed, or memory ran out).
    /// Its body is copied in as it passes (`body_room`).
    pub fn keep(
        keeper: *Keeper,
        head: []const u8,
        rewritten: Rewritten,
        read: Head,
        given: reference_given.Given,
    ) ?u32 {
        assert(head.len == rewritten.len);
        if (keeper.unkept != null and keeper.unkept.? != .unframed) return null;
        if (keeper.requests.items.len == requests_max) {
            keeper.unkept = .too_many;
            return null;
        }
        const size = head.len + read.body_len;
        if (size > kept_bytes_max - keeper.bytes) {
            keeper.unkept = .too_much;
            return null;
        }
        const allocator = keeper.arena.allocator();
        const cookie: ?[]const u8 = if (rewritten.cookie_len == 0)
            null
        else
            head[rewritten.cookie_start..][0..rewritten.cookie_len];
        // Who the server takes the request to be from: the visitor of a
        // cookie it accepts, or a new one, which is the one given.
        const id = if (cookie) |value|
            if (auth.verify_cookie(value, &key_published)) |verified| verified.visitor else null
        else
            null;
        const visitor = keeper.visitors.getOrPut(allocator, id orelse given.visitor) catch
            return keeper.memory_out();
        if (!visitor.found_existing) visitor.value_ptr.* = keeper.visitors.count() - 1;
        const bytes = allocator.alloc(u8, @intCast(size)) catch return keeper.memory_out();
        stdx.copy_disjoint(.exact, u8, bytes[0..head.len], head);
        keeper.requests.append(allocator, .{
            .bytes = bytes,
            .head_len = rewritten.len,
            .cookie_start = rewritten.cookie_start,
            .cookie_len = rewritten.cookie_len,
            .visitor = visitor.value_ptr.*,
            .given = given,
            .method = read.method,
            .whole = read.body_len == 0,
        }) catch return keeper.memory_out();
        keeper.bytes += size;
        return @intCast(keeper.requests.items.len - 1);
    }

    fn memory_out(keeper: *Keeper) ?u32 {
        keeper.unkept = .too_much;
        return null;
    }

    /// `bytes` of request `number`'s body passed, `left` still to come
    /// after them.
    pub fn body_passed(keeper: *Keeper, number: u32, bytes: []const u8, left: u64) void {
        const request = &keeper.requests.items[number];
        assert(!request.whole);
        const body_len = request.bytes.len - request.head_len;
        const at = body_len - left - bytes.len;
        const target = request.bytes[request.head_len + at ..][0..bytes.len];
        stdx.copy_disjoint(.exact, u8, target, bytes);
        if (left == 0) request.whole = true;
    }

    /// What was kept, the requests that arrived whole. The slices are
    /// the keeper's, to its `deinit`.
    pub fn kept(keeper: *Keeper) error{OutOfMemory}!Kept {
        const allocator = keeper.arena.allocator();
        var whole: std.ArrayListUnmanaged(Request) = .empty;
        try whole.ensureTotalCapacity(allocator, keeper.requests.items.len);
        for (keeper.requests.items) |request| {
            if (request.whole) whole.appendAssumeCapacity(request);
        }
        return .{
            .requests = whole.items,
            .visitors = keeper.visitors.count(),
            .unkept = keeper.unkept,
        };
    }
};

// ---------------------------------------------------------------------
// The way to the server, without its sockets.
// ---------------------------------------------------------------------

/// One connection's bytes on their way to the server: received into
/// `room`, read and kept by `pump`, which writes what the server is
/// sent. No socket: the pair owns those, and a test drives this alone.
pub const Upstream = struct {
    in: [up_in_size]u8 = undefined,
    in_start: u32 = 0,
    in_end: u32 = 0,
    /// Of the body that is passing.
    body_left: u64 = 0,
    /// The request that body is of, when it is kept.
    body_of: ?u32 = null,
    /// From here the bytes pass unread.
    raw: bool = false,

    /// Where the next bytes received go. Empty: `pump` first.
    pub fn room(up: *Upstream) []u8 {
        if (up.in_start == up.in_end) {
            up.in_start = 0;
            up.in_end = 0;
        }
        if (up.in_end == up.in.len and up.in_start > 0) {
            const held = up.in_end - up.in_start;
            stdx.copy_left(.exact, u8, up.in[0..held], up.in[up.in_start..up.in_end]);
            up.in_start = 0;
            up.in_end = held;
        }
        return up.in[up.in_end..];
    }

    pub fn received(up: *Upstream, count: u32) void {
        assert(count > 0);
        assert(count <= up.in.len - up.in_end);
        up.in_end += count;
    }

    /// Whether bytes are held that `pump` has not passed on.
    pub fn holds(up: *const Upstream) bool {
        return up.in_end > up.in_start;
    }

    /// Pass on what can be, into `out`: how many bytes were written. A
    /// head goes whole or not at all, so `out` is at least
    /// `up_out_size`'s least (a head and its line more) when empty.
    pub fn pump(up: *Upstream, keeper: *Keeper, out: []u8) u32 {
        var written: u32 = 0;
        // Bounded: each turn passes bytes on or returns.
        while (up.holds()) {
            const held = up.in[up.in_start..up.in_end];
            const space = out[written..];
            if (up.raw or up.body_left > 0) {
                const most = if (up.raw) held.len else @min(held.len, up.body_left);
                const count: u32 = @intCast(@min(most, space.len));
                if (count == 0) return written;
                stdx.copy_disjoint(.exact, u8, space[0..count], held[0..count]);
                if (!up.raw) {
                    up.body_left -= count;
                    if (up.body_of) |number| {
                        keeper.body_passed(number, held[0..count], up.body_left);
                    }
                }
                up.in_start += count;
                written += count;
                continue;
            }
            const read = switch (head_read(held)) {
                .more => return written,
                .unframed => {
                    keeper.unkept = .unframed;
                    up.raw = true;
                    continue;
                },
                .head => |read| read,
            };
            if (space.len < read.len + reference_given.line_size) return written;
            const rewritten = head_rewrite(held[0..read.len], space);
            const given = keeper.give();
            up.body_of = keeper.keep(space[0..rewritten.len], rewritten, read, given);
            var line_buffer: [reference_given.line_size]u8 = undefined;
            const line = reference_given.line_write(&line_buffer, given);
            stdx.copy_disjoint(.exact, u8, space[rewritten.len..][0..line.len], line);
            stdx.copy_disjoint(.exact, u8, space[rewritten.len + line.len ..][0..2], "\r\n");
            written += @intCast(rewritten.len + line.len + 2);
            up.in_start += read.len;
            up.body_left = read.body_len;
            if (read.body_len == 0) up.body_of = null;
        }
        return written;
    }
};

// ---------------------------------------------------------------------
// A pair of connections.
// ---------------------------------------------------------------------

const Pair = struct {
    forwarder: *Forwarder,
    state: enum { free, connecting, open, ending } = .free,
    client: IO.fd_t = -1,
    server: IO.fd_t = -1,
    /// Receives, sends and the connect the kernel has not given back.
    in_flight: u8 = 0,

    connect: IO.Completion = .{},
    up_recv: IO.Completion = .{},
    up_send: IO.Completion = .{},
    down_recv: IO.Completion = .{},
    down_send: IO.Completion = .{},

    up: Upstream = .{},
    up_out: [up_out_size]u8 = undefined,
    up_out_len: u32 = 0,
    up_out_sent: u32 = 0,
    /// The program ended its sending; and the server was told so.
    up_ended: bool = false,
    up_shut: bool = false,

    down: [down_size]u8 = undefined,
    down_len: u32 = 0,
    down_sent: u32 = 0,
    down_ended: bool = false,
    down_shut: bool = false,

    fn begin(pair: *Pair, client: IO.fd_t) void {
        assert(pair.state == .free);
        assert(pair.in_flight == 0);
        const forwarder = pair.forwarder;
        pair.* = .{ .forwarder = forwarder, .client = client };
        pair.server = forwarder.io.open_client_socket(posix.AF.INET) catch {
            forwarder.io.close(client);
            return;
        };
        pair.state = .connecting;
        pair.in_flight += 1;
        forwarder.io.connect(pair.server, forwarder.target, &pair.connect, pair, on_connect);
    }

    /// The kernel gave one back. True when the pair goes on.
    fn completed(pair: *Pair) bool {
        assert(pair.in_flight > 0);
        pair.in_flight -= 1;
        if (pair.state != .ending) return true;
        if (pair.in_flight == 0) {
            pair.forwarder.io.close(pair.client);
            pair.forwarder.io.close(pair.server);
            pair.state = .free;
        }
        return false;
    }

    /// End both connections: what the kernel still holds comes back
    /// once they are shut down, and they are closed then (`completed`).
    fn end(pair: *Pair) void {
        assert(pair.state == .connecting or pair.state == .open);
        const io = pair.forwarder.io;
        io.shutdown(pair.client, .both);
        io.shutdown(pair.server, .both);
        pair.state = .ending;
        if (pair.in_flight > 0) return;
        io.close(pair.client);
        io.close(pair.server);
        pair.state = .free;
    }

    fn on_connect(context: *anyopaque, result: i32) void {
        const pair: *Pair = @alignCast(@ptrCast(context));
        if (!pair.completed()) return;
        assert(pair.state == .connecting);
        if (result < 0) return pair.end();
        pair.state = .open;
        pair.up_advance();
        pair.down_advance();
    }

    /// Whatever the way to the server can do now: read what is held,
    /// send it, receive more, and tell the server the program's end.
    fn up_advance(pair: *Pair) void {
        if (pair.state != .open) return;
        const io = pair.forwarder.io;
        if (pair.up_send.operation == .none) {
            if (pair.up_out_sent == pair.up_out_len) {
                pair.up_out_sent = 0;
                pair.up_out_len = pair.up.pump(&pair.forwarder.keeper, &pair.up_out);
            }
            if (pair.up_out_sent < pair.up_out_len) {
                pair.in_flight += 1;
                const bytes = pair.up_out[pair.up_out_sent..pair.up_out_len];
                io.send(pair.server, bytes, &pair.up_send, pair, on_up_send);
            } else if (pair.up_ended and !pair.up_shut) {
                // What is still held is the start of a request that
                // will never be whole.
                pair.up_shut = true;
                io.shutdown(pair.server, .send);
                return pair.ended_check();
            }
        }
        if (pair.up_recv.operation == .none and !pair.up_ended) {
            const room = pair.up.room();
            if (room.len == 0) return;
            pair.in_flight += 1;
            io.recv(pair.client, room, &pair.up_recv, pair, on_up_recv);
        }
    }

    fn on_up_recv(context: *anyopaque, result: i32) void {
        const pair: *Pair = @alignCast(@ptrCast(context));
        if (!pair.completed()) return;
        if (result < 0) return pair.end();
        if (result == 0) pair.up_ended = true else pair.up.received(@intCast(result));
        pair.up_advance();
    }

    fn on_up_send(context: *anyopaque, result: i32) void {
        const pair: *Pair = @alignCast(@ptrCast(context));
        if (!pair.completed()) return;
        if (result <= 0) return pair.end();
        pair.up_out_sent += @intCast(result);
        assert(pair.up_out_sent <= pair.up_out_len);
        pair.up_advance();
    }

    /// The way back: nothing is read, the bytes are passed on.
    fn down_advance(pair: *Pair) void {
        if (pair.state != .open) return;
        const io = pair.forwarder.io;
        if (pair.down_send.operation != .none or pair.down_recv.operation != .none) return;
        if (pair.down_sent < pair.down_len) {
            pair.in_flight += 1;
            const bytes = pair.down[pair.down_sent..pair.down_len];
            return io.send(pair.client, bytes, &pair.down_send, pair, on_down_send);
        }
        if (pair.down_ended) {
            if (pair.down_shut) return;
            pair.down_shut = true;
            io.shutdown(pair.client, .send);
            return pair.ended_check();
        }
        pair.down_sent = 0;
        pair.down_len = 0;
        pair.in_flight += 1;
        io.recv(pair.server, &pair.down, &pair.down_recv, pair, on_down_recv);
    }

    fn on_down_recv(context: *anyopaque, result: i32) void {
        const pair: *Pair = @alignCast(@ptrCast(context));
        if (!pair.completed()) return;
        if (result < 0) return pair.end();
        if (result == 0) pair.down_ended = true else pair.down_len = @intCast(result);
        pair.down_advance();
    }

    fn on_down_send(context: *anyopaque, result: i32) void {
        const pair: *Pair = @alignCast(@ptrCast(context));
        if (!pair.completed()) return;
        if (result <= 0) return pair.end();
        pair.down_sent += @intCast(result);
        assert(pair.down_sent <= pair.down_len);
        pair.down_advance();
    }

    /// Both sides ended their sending, and each was told of the other's.
    fn ended_check(pair: *Pair) void {
        assert(pair.state == .open);
        if (pair.up_shut and pair.down_shut) pair.end();
    }
};

// ---------------------------------------------------------------------
// The forwarder.
// ---------------------------------------------------------------------

pub const Forwarder = struct {
    io: *IO,
    listener: IO.fd_t,
    /// The port `ADDRESS` names.
    port: u16,
    /// The round's server.
    target: std.net.Address,
    pairs: []Pair,
    keeper: Keeper,
    csprng: std.Random.DefaultCsprng,
    stopping: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    gpa: std.mem.Allocator,
    io_storage: IO,

    /// A forwarder to the server on `server_port`, listening on a port
    /// of its own, its thread running. At its own place in memory:
    /// its pairs and the kernel hold pointers into it.
    pub fn start(gpa: std.mem.Allocator, server_port: u16) !*Forwarder {
        assert(server_port != 0);
        const forwarder = try gpa.create(Forwarder);
        errdefer gpa.destroy(forwarder);

        const pairs = try gpa.alloc(Pair, pairs_max);
        errdefer gpa.free(pairs);

        var seed: [std.Random.DefaultCsprng.secret_seed_length]u8 = undefined;
        std.crypto.random.bytes(&seed);
        forwarder.* = .{
            .io = &forwarder.io_storage,
            .listener = -1,
            .port = 0,
            .target = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, server_port),
            .pairs = pairs,
            .keeper = undefined,
            .csprng = std.Random.DefaultCsprng.init(seed),
            .gpa = gpa,
            .io_storage = try IO.init(),
        };
        errdefer forwarder.io.deinit();

        forwarder.keeper = Keeper.init(gpa, forwarder.csprng.random());
        errdefer forwarder.keeper.deinit();

        for (pairs) |*pair| pair.* = .{ .forwarder = forwarder };
        forwarder.listener = try listener_open();
        errdefer forwarder.io.close(forwarder.listener);

        var bound: posix.sockaddr.in = undefined;
        var bound_len: posix.socklen_t = @sizeOf(posix.sockaddr.in);
        try posix.getsockname(forwarder.listener, @ptrCast(&bound), &bound_len);
        forwarder.port = std.mem.bigToNative(u16, bound.port);
        assert(forwarder.port != 0);
        forwarder.thread = try std.Thread.spawn(.{}, run, .{forwarder});
        return forwarder;
    }

    /// A listener on this machine alone, at a port the kernel picks:
    /// `IO.open_listener` cut down (it logs, and a command says nothing
    /// its user did not ask for).
    fn listener_open() !IO.fd_t {
        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
        const fd = try posix.socket(
            address.any.family,
            posix.SOCK.STREAM | posix.SOCK.NONBLOCK | posix.SOCK.CLOEXEC,
            0,
        );
        errdefer posix.close(fd);

        // The program's connections take it from the listener: an
        // answer's last piece does not wait for the kernel to fill it.
        posix.setsockopt(
            fd,
            posix.IPPROTO.TCP,
            posix.TCP.NODELAY,
            &std.mem.toBytes(@as(c_int, 1)),
        ) catch {};
        try posix.bind(fd, &address.any, address.getOsSockLen());
        try posix.listen(fd, constants.listen_backlog);
        return fd;
    }

    fn run(forwarder: *Forwarder) void {
        // Bounded by `stop`, which whoever started the forwarder calls.
        while (!forwarder.stopping.load(.acquire)) {
            forwarder.accept();
            forwarder.io.run_once_for_ns(wait_ns);
        }
        // The program has ended: its connections end by themselves when
        // the server has answered what was on the way.
        forwarder.accept();
        const turns_max = drain_ns / wait_ns;
        for (0..turns_max) |_| {
            if (forwarder.pairs_busy() == 0) break;
            forwarder.io.run_once_for_ns(wait_ns);
        }
        for (forwarder.pairs) |*pair| {
            if (pair.state == .connecting or pair.state == .open) pair.end();
        }
        for (0..turns_max) |_| {
            if (forwarder.pairs_busy() == 0) break;
            forwarder.io.run_once_for_ns(wait_ns);
        }
    }

    fn pairs_busy(forwarder: *const Forwarder) u32 {
        var busy: u32 = 0;
        for (forwarder.pairs) |*pair| busy += @intFromBool(pair.state != .free);
        return busy;
    }

    /// Take every connection that waits, while a pair is free.
    fn accept(forwarder: *Forwarder) void {
        for (forwarder.pairs) |*pair| {
            if (pair.state != .free) continue;
            const client = forwarder.io.try_accept(forwarder.listener) orelse return;
            pair.begin(client);
        }
    }

    /// End the forwarder once the program has ended: what was kept. The
    /// requests are the forwarder's memory, to `deinit`.
    pub fn stop(forwarder: *Forwarder) error{OutOfMemory}!Kept {
        assert(forwarder.thread != null);
        forwarder.stopping.store(true, .release);
        forwarder.thread.?.join();
        forwarder.thread = null;
        forwarder.io.close(forwarder.listener);
        forwarder.listener = -1;
        return forwarder.keeper.kept();
    }

    /// Free everything but the requests kept, which stay until
    /// `kept_free`: the pairs' buffers are most of a forwarder.
    pub fn deinit(forwarder: *Forwarder) void {
        if (forwarder.thread != null) _ = forwarder.stop() catch {};
        forwarder.io.deinit();
        forwarder.gpa.free(forwarder.pairs);
        forwarder.keeper.deinit();
        forwarder.gpa.destroy(forwarder);
    }
};

// ---------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------

const testing = std.testing;
const PRNG = stdx.PRNG;

test "benchmark forward: a head's end, its body's length, and what has no end to tell" {
    const head = "POST /orders HTTP/1.1\r\nHost: a\r\ncontent-length:  12 \r\n\r\n";
    const read = head_read(head ++ "{}").head;
    try testing.expectEqual(head.len, read.len);
    try testing.expectEqual(12, read.body_len);
    try testing.expectEqual(Method.other, read.method);
    try testing.expectEqual(Method.get, head_read("GET / HTTP/1.1\r\n\r\n").head.method);
    try testing.expectEqual(Method.head, head_read("HEAD / HTTP/1.1\r\n\r\n").head.method);
    try testing.expectEqual(0, head_read("GET / HTTP/1.1\r\n\r\n").head.body_len);
    // The same length twice is one length.
    const twice = "POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 3\r\n\r\n";
    try testing.expectEqual(3, head_read(twice).head.body_len);

    try testing.expect(head_read("") == .more);
    try testing.expect(head_read(head[0 .. head.len - 1]) == .more);
    for ([_][]const u8{
        "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: +3\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: \r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 99999999999999999999999\r\n\r\n",
        "POST / HTTP/1.1\r\nno colon\r\n\r\n",
        "POST\r\n\r\n",
        "GET / HTTP/1.1\r\nA: " ++ "a" ** head_size_max,
    }) |bytes| {
        errdefer std.debug.print("\nframed: {s}\n", .{bytes[0..@min(bytes.len, 80)]});
        try testing.expect(head_read(bytes) == .unframed);
    }
}

test "benchmark forward: a head rewritten loses a reference's line, and names its cookie" {
    const value = "a" ** 32;
    const head = "GET /orders HTTP/1.1\r\n" ++
        "Benchmark-Reference: " ++ "1" ** 64 ++ "\r\n" ++
        "Cookie: theme=dark; " ++ auth.cookie_name ++ "= " ++ value ++ " ; b=c\r\n" ++
        "benchmark-reference: x\r\n" ++
        "Host: a\r\n\r\n";
    var out: [512]u8 = undefined;
    const rewritten = head_rewrite(head, &out);
    try testing.expectEqualStrings("GET /orders HTTP/1.1\r\n" ++
        "Cookie: theme=dark; " ++ auth.cookie_name ++ "= " ++ value ++ " ; b=c\r\n" ++
        "Host: a\r\n", out[0..rewritten.len]);
    try testing.expectEqualStrings(value, out[rewritten.cookie_start..][0..rewritten.cookie_len]);

    // Twice names nobody; another cookie whose name ends with ours is
    // not ours; a request's line is no header.
    const twice = "GET / HTTP/1.1\r\nCookie: " ++ auth.cookie_name ++ "=a\r\nCookie: " ++
        auth.cookie_name ++ "=b\r\n\r\n";
    try testing.expectEqual(0, head_rewrite(twice, &out).cookie_len);
    const other = "GET / HTTP/1.1\r\nCookie: x" ++ auth.cookie_name ++ "=a\r\n\r\n";
    try testing.expectEqual(0, head_rewrite(other, &out).cookie_len);
    const line = "Benchmark-Reference: /a HTTP/1.1\r\n\r\n";
    try testing.expectEqual(line.len - 2, head_rewrite(line, &out).len);
}

/// A request a program might send, written into `buffer`.
fn request_drawn(prng: *PRNG, buffer: []u8, number: u32) []const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    const body_len = if (prng.boolean()) 0 else prng.range_inclusive(u32, 1, 3000);
    const method = if (body_len == 0) "GET" else "POST";
    writer.print("{s} /items/{d}?n={d} HTTP/1.1\r\nHost: 127.0.0.1\r\n", .{
        method, number, prng.int(u32),
    }) catch unreachable;
    if (prng.boolean()) {
        writer.writeAll("Benchmark-Reference: " ++ "2" ** 64 ++ "\r\n") catch unreachable;
    }
    for (0..prng.int_inclusive(u32, 4)) |index| {
        writer.print("X-Filler-{d}: ", .{index}) catch unreachable;
        writer.writeByteNTimes('f', prng.int_inclusive(u32, 300)) catch unreachable;
        writer.writeAll("\r\n") catch unreachable;
    }
    if (body_len > 0 or prng.boolean()) {
        writer.print("Content-Length: {d}\r\n", .{body_len}) catch unreachable;
    }
    writer.writeAll("\r\n") catch unreachable;
    for (0..body_len) |index| writer.writeByte(@truncate(number +% index)) catch unreachable;
    return stream.getWritten();
}

/// What the server is sent for `request`, less its reference's line:
/// the request with every line of that name taken out.
fn request_expected(request: []const u8, out: *std.ArrayList(u8)) !void {
    const head_end = std.mem.indexOf(u8, request, "\r\n\r\n").? + 4;
    var lines = std.mem.splitSequence(u8, request[0 .. head_end - 4], "\r\n");
    while (lines.next()) |line| {
        if (reference_given.line_named(line)) continue;
        try out.appendSlice(line);
        try out.appendSlice("\r\n");
    }
    try out.appendSlice("\r\n");
    try out.appendSlice(request[head_end..]);
}

test "benchmark forward: requests split, joined and one behind another arrive byte for byte" {
    var prng = PRNG.from_seed_testing();
    var csprng = std.Random.DefaultCsprng.init(@splat(7));
    const rounds: u32 = 200;
    for (0..rounds) |_| {
        var keeper = Keeper.init(testing.allocator, csprng.random());
        defer keeper.deinit();

        var sent = std.ArrayList(u8).init(testing.allocator);
        defer sent.deinit();

        var expected = std.ArrayList(u8).init(testing.allocator);
        defer expected.deinit();

        var arrived = std.ArrayList(u8).init(testing.allocator);
        defer arrived.deinit();

        const count = prng.range_inclusive(u32, 1, 20);
        var request_buffer: [head_size_max]u8 = undefined;
        for (0..count) |number| {
            const request = request_drawn(&prng, &request_buffer, @intCast(number));
            try sent.appendSlice(request);
            try request_expected(request, &expected);
        }

        // The bytes arrive in pieces of any size, and the way out takes
        // what it takes: a whole buffer, or the least a head needs.
        var up: Upstream = .{};
        var out: [up_out_size]u8 = undefined;
        var at: usize = 0;
        while (at < sent.items.len or up.holds()) {
            const room = up.room();
            const piece = @min(room.len, sent.items.len - at, prng.range_inclusive(u32, 1, 5000));
            if (piece > 0) {
                stdx.copy_disjoint(.exact, u8, room[0..piece], sent.items[at..][0..piece]);
                up.received(@intCast(piece));
                at += piece;
            }
            const out_len = if (prng.boolean())
                out.len
            else
                head_size_max + reference_given.line_size + 2;
            const written = up.pump(&keeper, out[0..out_len]);
            try arrived.appendSlice(out[0..written]);
        }

        // What arrived, less the line each request was given, is what
        // was sent; and each request kept is the one sent, with what it
        // was given.
        const kept = try keeper.kept();
        try testing.expectEqual(count, kept.requests.len);
        try testing.expectEqual(null, kept.unkept);
        var stripped = std.ArrayList(u8).init(testing.allocator);
        defer stripped.deinit();

        var rest: []const u8 = arrived.items;
        for (kept.requests) |*request| {
            try testing.expect(request.whole);
            try testing.expect(std.mem.startsWith(u8, rest, request.head()));
            rest = rest[request.head_len..];
            var line_buffer: [reference_given.line_size]u8 = undefined;
            const line = reference_given.line_write(&line_buffer, request.given);
            try testing.expect(std.mem.startsWith(u8, rest, line));
            rest = rest[line.len..];
            try testing.expect(std.mem.startsWith(u8, rest, "\r\n"));
            rest = rest[2..];
            try testing.expect(std.mem.startsWith(u8, rest, request.body()));
            rest = rest[request.body().len..];
            try stripped.appendSlice(request.head());
            try stripped.appendSlice("\r\n");
            try stripped.appendSlice(request.body());
        }
        try testing.expectEqual(0, rest.len);
        try testing.expectEqualSlices(u8, expected.items, stripped.items);
    }
}

test "benchmark forward: a request with no end to tell passes unread, and the round says so" {
    var csprng = std.Random.DefaultCsprng.init(@splat(7));
    var keeper = Keeper.init(testing.allocator, csprng.random());
    defer keeper.deinit();

    const first = "GET /a HTTP/1.1\r\n\r\n";
    const chunked = "POST /b HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" ++
        "GET /c HTTP/1.1\r\n\r\n";
    var up: Upstream = .{};
    var out: [up_out_size]u8 = undefined;
    const sent = first ++ chunked;
    stdx.copy_disjoint(.exact, u8, up.room()[0..sent.len], sent);
    up.received(sent.len);
    const written = up.pump(&keeper, &out);
    try testing.expect(std.mem.endsWith(u8, out[0..written], chunked));
    const kept = try keeper.kept();
    try testing.expectEqual(1, kept.requests.len);
    try testing.expectEqual(Unkept.unframed, kept.unkept.?);
}

test "benchmark forward: visitors by their cookies, and a body that never came whole" {
    var csprng = std.Random.DefaultCsprng.init(@splat(7));
    var keeper = Keeper.init(testing.allocator, csprng.random());
    defer keeper.deinit();

    var up: Upstream = .{};
    var out: [up_out_size]u8 = undefined;
    // Two requests with no cookie are two visitors.
    const anonymous = "GET /a HTTP/1.1\r\n\r\n" ** 2;
    stdx.copy_disjoint(.exact, u8, up.room()[0..anonymous.len], anonymous);
    up.received(anonymous.len);
    _ = up.pump(&keeper, &out);
    // The cookie the server sets for the first names the visitor given.
    const first = keeper.requests.items[0];
    var cookie_buffer: [auth.cookie_value_max]u8 = undefined;
    const cookie = auth.sign_cookie(&cookie_buffer, .{
        .visitor = first.given.visitor,
        .user = 0,
        .issued_ms = 1000,
    }, &Keeper.key_published);
    var request_buffer: [512]u8 = undefined;
    const signed = try std.fmt.bufPrint(&request_buffer, "POST /b HTTP/1.1\r\nCookie: " ++
        auth.cookie_name ++ "={s}\r\nContent-Length: 5\r\n\r\nabc", .{cookie});
    stdx.copy_disjoint(.exact, u8, up.room()[0..signed.len], signed);
    up.received(@intCast(signed.len));
    _ = up.pump(&keeper, &out);
    try testing.expect(up.body_left == 2);
    try testing.expectEqual(3, keeper.requests.items.len);
    try testing.expectEqual(0, keeper.requests.items[2].visitor);
    try testing.expectEqualStrings(cookie, keeper.requests.items[2].cookie().?);
    try testing.expect(!keeper.requests.items[2].whole);

    // A cookie nobody signed is a new visitor. (On another connection:
    // this one waits for its body's end.)
    var other: Upstream = .{};
    const forged = "GET /c HTTP/1.1\r\nCookie: " ++ auth.cookie_name ++ "=" ++ "0" ** 147 ++
        "\r\n\r\n";
    stdx.copy_disjoint(.exact, u8, other.room()[0..forged.len], forged);
    other.received(forged.len);
    _ = other.pump(&keeper, &out);
    try testing.expectEqual(2, keeper.requests.items[3].visitor);

    // The body's end never comes: the request is not one to play.
    const kept = try keeper.kept();
    try testing.expectEqual(3, kept.requests.len);
    try testing.expectEqual(3, kept.visitors);
}

/// A server for a test: answers each request with its path, and ends
/// when its client does.
fn echo_serve(listener: posix.fd_t, received: *std.ArrayList(u8)) void {
    const fd = posix.accept(listener, null, null, 0) catch return;
    defer posix.close(fd);

    var buffer: [4096]u8 = undefined;
    var answered: usize = 0;
    while (true) {
        const count = posix.read(fd, &buffer) catch return;
        if (count == 0) return;
        received.appendSlice(buffer[0..count]) catch return;
        // An answer for each head that is whole now.
        while (std.mem.indexOfPos(u8, received.items, answered, "\r\n\r\n")) |end| {
            answered = end + 4;
            const answer = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
            _ = posix.write(fd, answer) catch return;
        }
    }
}

test "benchmark forward: through its sockets, two requests one behind another, and the end" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    const listener = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(listener);

    var address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
    try posix.bind(listener, &address.any, address.getOsSockLen());
    try posix.listen(listener, 1);
    var bound: posix.sockaddr.in = undefined;
    var bound_len: posix.socklen_t = @sizeOf(posix.sockaddr.in);
    try posix.getsockname(listener, @ptrCast(&bound), &bound_len);

    var received = std.ArrayList(u8).init(testing.allocator);
    defer received.deinit();

    const server = try std.Thread.spawn(.{}, echo_serve, .{ listener, &received });
    const forwarder = try Forwarder.start(testing.allocator, std.mem.bigToNative(u16, bound.port));
    defer forwarder.deinit();

    const client = try std.net.tcpConnectToAddress(
        std.net.Address.initIp4(.{ 127, 0, 0, 1 }, forwarder.port),
    );
    const requests = "GET /a HTTP/1.1\r\nHost: x\r\n\r\n" ++
        "POST /b HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc";
    try client.writeAll(requests);
    // The program ends its sending, and reads both answers to the end.
    try posix.shutdown(client.handle, .send);
    var answers: [256]u8 = undefined;
    const answers_len = try client.readAll(&answers);
    client.close();
    server.join();
    try testing.expectEqualStrings(
        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok" ** 2,
        answers[0..answers_len],
    );

    const kept = try forwarder.stop();
    try testing.expectEqual(2, kept.requests.len);
    try testing.expectEqual(2, kept.visitors);
    try testing.expectEqualStrings("abc", kept.requests[1].body());
    try testing.expectEqual(Method.get, kept.requests[0].method);
    // The server was sent each with the line it was given.
    var expected = std.ArrayList(u8).init(testing.allocator);
    defer expected.deinit();

    for (kept.requests) |*request| {
        var line_buffer: [reference_given.line_size]u8 = undefined;
        try expected.appendSlice(request.head());
        try expected.appendSlice(reference_given.line_write(&line_buffer, request.given));
        try expected.appendSlice("\r\n");
        try expected.appendSlice(request.body());
    }
    try testing.expectEqualStrings(expected.items, received.items);
}
