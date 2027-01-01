//! One HTTPS call that ends in time, whatever the other side does: the
//! calls of `pack_cloud.zig` to its provider.
//!
//! Zig's client (`std.http.Client`) waits for ever on a server that says
//! nothing. What was tried against one that misbehaves in eleven ways is
//! in `docs/internal/decision-pack.md`; what is here is what held:
//!
//! - **Each wait** for the socket is bounded by the socket itself
//!   (`SO_RCVTIMEO`, `SO_SNDTIMEO`; the second bounds `connect` too).
//!   This alone is not enough: a server that sends a byte now and then
//!   never lets one wait end.
//! - **The whole call** is bounded by one thread (`Watch`) that shuts the
//!   socket down when its time is over. Whoever reads or writes it then
//!   hears that the connection ended.
//! - **The lookup of the provider's name** cannot be interrupted, so it
//!   has a thread of its own (`Lookup`) which is only given up on. While
//!   it is stuck, the addresses it found last are used.
//! - **Once more, on a new connection**, when a call ended in a doubt: a
//!   kept connection may have been closed without a word, and was, 34
//!   times of 48, after a refused upload.
//!
//! What is not bounded, for nobody here can: what the provider still does
//! with a call that was given up on.
//!
//! Nothing here is written to a log. An address holds a signature, and
//! the errors carry only names.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;
const http = std.http;
const stdx = @import("stdx");

const constants = @import("constants.zig");
const pack_store = @import("pack_store.zig");
const Doubt = pack_store.Doubt;

/// How long one try of a call may last. A call has two tries, and the
/// lookup, connecting and the handshake are in each.
pub const Limits = struct {
    /// From the first byte to the last.
    attempt_ms: u32,
    /// The longest one wait for the socket.
    wait_ms: u32,

    /// For a call without a file in it. The provider's median was 77 ms,
    /// the worst of 500 was 201 ms, and a new connection 396 ms. 5 s is
    /// what somebody who added a file may be made to wait, twice.
    pub const small: Limits = .{ .attempt_ms = 5_000, .wait_ms = 2_000 };

    /// For a call with a file in it: 16 MiB in a minute is 280 KB a
    /// second, less than any server's line; it took 0.6 to 1.2 s. One wait
    /// may be long: what the system still holds of the file is sent while
    /// the answer is waited for.
    pub const file: Limits = .{ .attempt_ms = 60_000, .wait_ms = 15_000 };
};

/// The most of one try that the lookup may take. Why: a system's resolver
/// asks a silent name server for 5 to 10 s; past this the addresses found
/// before are the better answer.
const lookup_ms_max = 2_000;

/// The most addresses of one name that are tried. A provider gives two to
/// four, half of them IPv6, which some machines cannot reach.
const addresses_max = 8;

/// Room for the headers of an answer. An excess: "cannot be read".
const headers_size_max = 16 * 1024;

const tries_max = 2;

fn monotonic_ms() u64 {
    const now = posix.clock_gettime(.MONOTONIC) catch unreachable;
    return @as(u64, @intCast(now.sec)) * std.time.ms_per_s +
        @as(u64, @intCast(now.nsec)) / std.time.ns_per_ms;
}

const Deadline = struct {
    end_ms: u64,

    fn in(ms: u64) Deadline {
        return .{ .end_ms = monotonic_ms() + ms };
    }

    fn left_ms(deadline: Deadline) u64 {
        return deadline.end_ms -| monotonic_ms();
    }
};

// =====================================================================
// The lookup
// =====================================================================

pub const Addresses = stdx.BoundedArrayType(std.net.Address, addresses_max);

/// Finds the addresses of a name, however long it takes.
pub const Resolve = *const fn (host: []const u8, port: u16, found: *Addresses) anyerror!void;

/// The system's own.
pub fn resolve_system(host: []const u8, port: u16, found: *Addresses) anyerror!void {
    var buffer: [16 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const list = try std.net.getAddressList(fixed.allocator(), host, port);
    defer list.deinit();

    for (list.addrs) |address| {
        if (found.full()) break;
        found.push(address);
    }
}

/// One name, looked up in one thread for every caller of this store, so
/// a name server that is silent holds one thread and no more.
pub const Lookup = struct {
    host: []const u8,
    port: u16,
    resolve: Resolve,

    thread: std.Thread = undefined,
    mutex: std.Thread.Mutex = .{},
    asked: std.Thread.Condition = .{},
    ended: std.Thread.Condition = .{},
    /// Lookups wanted, begun and ended, counted. At most one is under way.
    wanted: u64 = 0,
    done: u64 = 0,
    stopping: bool = false,
    /// What the last one that went well found.
    addresses: Addresses = .{},
    failure: ?anyerror = null,

    pub fn start(lookup: *Lookup) !void {
        assert(lookup.host.len > 0);
        lookup.thread = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, run, .{lookup});
    }

    /// Waits for a lookup that is under way, however long it takes: for
    /// tests and tools. A server is killed, not stopped.
    pub fn stop(lookup: *Lookup) void {
        {
            lookup.mutex.lock();
            defer lookup.mutex.unlock();

            lookup.stopping = true;
            lookup.asked.signal();
        }
        lookup.thread.join();
    }

    fn run(lookup: *Lookup) void {
        lookup.mutex.lock();
        defer lookup.mutex.unlock();

        while (!lookup.stopping) {
            if (lookup.wanted == lookup.done) {
                lookup.asked.wait(&lookup.mutex);
                continue;
            }
            const answers = lookup.wanted;
            assert(answers > lookup.done);
            var found: Addresses = .{};
            var failure: ?anyerror = null;
            {
                lookup.mutex.unlock();
                defer lookup.mutex.lock();

                lookup.resolve(lookup.host, lookup.port, &found) catch |err| {
                    failure = err;
                };
            }
            if (failure == null and found.empty()) failure = error.NoAddress;
            lookup.failure = failure;
            if (failure == null) lookup.addresses = found;
            lookup.done = answers;
            lookup.ended.broadcast();
        }
    }

    /// The name's addresses, or those found last when it cannot be found
    /// now or not in time.
    fn find(lookup: *Lookup, limit_ms: u64) !Addresses {
        const deadline = Deadline.in(limit_ms);
        lookup.mutex.lock();
        defer lookup.mutex.unlock();

        lookup.wanted += 1;
        const mine = lookup.wanted;
        lookup.asked.signal();
        while (lookup.done < mine) {
            const left_ms = deadline.left_ms();
            if (left_ms == 0) break;
            lookup.ended.timedWait(&lookup.mutex, left_ms * std.time.ns_per_ms) catch {};
        }
        if (!lookup.addresses.empty()) return lookup.addresses;
        if (lookup.done < mine) return error.LookupTooSlow;
        return lookup.failure.?;
    }
};

// =====================================================================
// The watch
// =====================================================================

/// Shuts sockets down at their end time, in one thread for every caller.
pub const Watch = struct {
    thread: std.Thread = undefined,
    mutex: std.Thread.Mutex = .{},
    changed: std.Thread.Condition = .{},
    stopping: bool = false,
    places: [callers_max]Place = @splat(.{}),

    /// The most callers of one store, each with one socket at a time.
    pub const callers_max = 8;

    const Place = struct { socket: ?posix.socket_t = null, end_ms: u64 = 0, ended: bool = false };

    pub fn start(watch: *Watch) !void {
        watch.thread = try std.Thread.spawn(.{ .stack_size = 128 * 1024 }, run, .{watch});
    }

    pub fn stop(watch: *Watch) void {
        {
            watch.mutex.lock();
            defer watch.mutex.unlock();

            for (&watch.places) |*place| assert(place.socket == null);
            watch.stopping = true;
            watch.changed.signal();
        }
        watch.thread.join();
    }

    fn run(watch: *Watch) void {
        watch.mutex.lock();
        defer watch.mutex.unlock();

        while (!watch.stopping) {
            const now_ms = monotonic_ms();
            var next_ms: ?u64 = null;
            for (&watch.places) |*place| {
                const socket = place.socket orelse continue;
                if (now_ms < place.end_ms) {
                    next_ms = @min(next_ms orelse place.end_ms, place.end_ms);
                    continue;
                }
                // Under the lock, and the caller takes its socket back
                // under it before it closes it: this is never the socket
                // of another call with the same number.
                posix.shutdown(socket, .both) catch {};
                place.ended = true;
                place.socket = null;
            }
            if (next_ms) |ms| {
                const wait_ns = (ms - now_ms) * std.time.ns_per_ms;
                watch.changed.timedWait(&watch.mutex, wait_ns) catch {};
            } else {
                watch.changed.wait(&watch.mutex);
            }
        }
    }

    fn give(watch: *Watch, index: u8, socket: posix.socket_t, deadline: Deadline) void {
        watch.mutex.lock();
        defer watch.mutex.unlock();

        assert(watch.places[index].socket == null);
        watch.places[index] = .{ .socket = socket, .end_ms = deadline.end_ms };
        watch.changed.signal();
    }

    /// Before the socket is closed or kept. True: its time was over.
    fn take(watch: *Watch, index: u8) bool {
        watch.mutex.lock();
        defer watch.mutex.unlock();

        const place = &watch.places[index];
        const ended = place.ended;
        assert(ended == (place.socket == null));
        place.* = .{};
        return ended;
    }
};

// =====================================================================
// The call
// =====================================================================

pub const Ask = struct {
    method: http.Method,
    /// Whole: `https://<host>/...`, encoded as it is to be sent. Its host
    /// is the one of the caller's `Lookup`.
    address: []const u8,
    authorization: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    headers: []const http.Header = &.{},
    /// What is sent, or null when the method has no body.
    body: ?[]const u8 = null,
    limits: Limits,
    /// Where the body of an answer of 200 goes. One that is larger cannot
    /// be read.
    into: []u8,
    /// Where the body of any other answer goes, as much of it as there is
    /// room for: a provider says there what it did not like.
    into_refusal: []u8,
};

pub const Reply = struct {
    status: u16,
    /// What the answer says its body's length is, also when it has none
    /// (HEAD).
    length: ?u64,
    /// Whether the body is as it was stored, with no encoding on top.
    plain: bool,
    /// In `into` or `into_refusal`.
    body: []const u8,
    /// The provider's clock when it answered, in seconds, if it said it.
    date_s: ?i64,
};

pub const Result = union(enum) { reply: Reply, doubt: Doubt };

/// Makes calls one after the other, in one thread, and keeps one
/// connection between them.
pub const Caller = struct {
    /// Its allocator makes two objects for each new connection and frees
    /// them with it.
    client: http.Client,
    watch: *Watch,
    watch_index: u8,
    lookup: *Lookup,
    /// The headers of the last answer.
    headers_buffer: [headers_size_max]u8 = undefined,
    /// For tests: connections made.
    connections: u32 = 0,
    /// The provider's clock at the last answer that said it.
    date_s: ?i64 = null,

    pub fn init(options: struct {
        gpa: std.mem.Allocator,
        /// The certificates that are trusted. The caller's: it is shared,
        /// and stays where it is.
        trusted: std.crypto.Certificate.Bundle,
        watch: *Watch,
        watch_index: u8,
        lookup: *Lookup,
    }) Caller {
        assert(options.watch_index < Watch.callers_max);
        return .{
            .client = .{
                .allocator = options.gpa,
                .ca_bundle = options.trusted,
                .next_https_rescan_certs = false,
                .connection_pool = .{ .free_size = 1 },
            },
            .watch = options.watch,
            .watch_index = options.watch_index,
            .lookup = options.lookup,
        };
    }

    pub fn deinit(caller: *Caller) void {
        // Not the client's own `deinit`, which frees the certificates.
        caller.client.connection_pool.deinit(caller.client.allocator);
        caller.* = undefined;
    }

    /// The answer, or why there is none, after at most two tries.
    pub fn call(caller: *Caller, ask: *const Ask) Result {
        var result: Result = undefined;
        for (0..tries_max) |try_index| {
            // The second is on a new connection: the first closed its own.
            if (try_index > 0) assert(caller.client.connection_pool.free_len == 0);
            result = .{ .reply = caller.call_once(ask) catch |err| {
                result = .{ .doubt = doubt_of(err) };
                continue;
            } };
            caller.date_s = result.reply.date_s;
            if (!worth_another(result.reply.status)) break;
        }
        return result;
    }

    /// What a provider says when it could not, now.
    fn worth_another(status: u16) bool {
        return status == 408 or status == 409 or status == 429 or status >= 500;
    }

    fn call_once(caller: *Caller, ask: *const Ask) !Reply {
        const deadline = Deadline.in(ask.limits.attempt_ms);
        const uri = std.Uri.parse(ask.address) catch unreachable;
        if (constants.verify) assert(std.mem.eql(u8, uri.scheme, "https"));
        const connection = try caller.connect(ask, deadline);

        // From here on the request owns the connection: its `deinit` keeps
        // it for the next call, or closes it.
        var request = caller.client.open(ask.method, uri, .{
            .server_header_buffer = &caller.headers_buffer,
            .redirect_behavior = .unhandled,
            .connection = connection,
            .extra_headers = ask.headers,
            .headers = .{
                .user_agent = .{ .override = "kissly" },
                .authorization = if (ask.authorization) |value|
                    .{ .override = value }
                else
                    .omit,
                .content_type = if (ask.content_type) |value| .{ .override = value } else .omit,
                // Without it, a provider may encode the answer on the way,
                // and a HEAD then says no length.
                .accept_encoding = .{ .override = "identity" },
            },
        }) catch unreachable; // It neither connects nor writes.
        defer request.deinit();

        const reply = exchange(&request, ask);
        const ended = caller.watch.take(caller.watch_index);
        const kept = if (reply) |r| keep(ask.method, r.status) and !ended else |_| false;
        if (!kept) {
            // Shut first, so that the client's goodbye, which it sends as
            // it closes, cannot wait either.
            connection.closing = true;
            posix.shutdown(connection.stream.handle, .both) catch {};
        }
        if (ended) return error.CallTooSlow;
        return reply;
    }

    /// Whether the connection is good for another call. After a refused
    /// upload the provider may close it without saying so.
    fn keep(method: http.Method, status: u16) bool {
        return switch (status) {
            200, 204 => true,
            404 => method != .PUT,
            else => false,
        };
    }

    fn exchange(request: *http.Client.Request, ask: *const Ask) !Reply {
        if (ask.body) |body| request.transfer_encoding = .{ .content_length = body.len };
        try request.send();
        if (ask.body) |body| {
            try request.writeAll(body);
            try request.finish();
        }
        try request.wait();

        const response = &request.response;
        const status: u16 = @intFromEnum(response.status);
        const into = if (status == 200) ask.into else ask.into_refusal;
        const length = response.content_length;
        var size: usize = 0;
        if (ask.method != .HEAD) {
            if (status == 200 and (length orelse 0) > into.len) return error.AnswerTooLong;
            size = try request.readAll(into);
            if (status == 200 and size == into.len and !response.parser.done) {
                // It said no length, and there may be more of it.
                var more: [1]u8 = undefined;
                if (try request.readAll(&more) > 0) return error.AnswerTooLong;
            }
        }
        return .{
            .status = status,
            .length = length,
            .plain = response.transfer_compression == .identity,
            .body = into[0..size],
            .date_s = date_of(response),
        };
    }

    fn date_of(response: *const http.Client.Response) ?i64 {
        var headers = response.iterateHeaders();
        while (headers.next()) |header| { // Bounded by `headers_size_max`.
            if (std.ascii.eqlIgnoreCase(header.name, "date")) return date_read(header.value);
        }
        return null;
    }

    /// The kept connection, or a new one, watched until `deadline`.
    fn connect(caller: *Caller, ask: *const Ask, deadline: Deadline) !*http.Client.Connection {
        const pool = &caller.client.connection_pool;
        if (pool.findConnection(.{
            .host = caller.lookup.host,
            .port = caller.lookup.port,
            .protocol = .tls,
        })) |kept| {
            waits_limit(kept.stream.handle, ask.limits.wait_ms) catch unreachable;
            caller.watch.give(caller.watch_index, kept.stream.handle, deadline);
            return kept;
        }
        const addresses = caller.lookup.find(@min(lookup_ms_max, deadline.left_ms())) catch
            return error.LookupFailed;
        var failure: anyerror = error.ConnectFailed;
        for (addresses.const_slice(), 0..) |*address, index| {
            // Each has its share of what is left, so that one that does
            // not answer leaves time for the next.
            const share_ms = @min(
                ask.limits.wait_ms,
                deadline.left_ms() / (addresses.count() - index),
            );
            if (share_ms == 0) return error.CallTooSlow;
            const socket = socket_connect(address, @intCast(share_ms)) catch |err| {
                failure = err;
                continue;
            };
            waits_limit(socket, ask.limits.wait_ms) catch unreachable;
            return caller.connection_open(socket, deadline);
        }
        return failure;
    }

    /// The handshake, on a connected socket, which is this call's to close.
    fn connection_open(
        caller: *Caller,
        socket: posix.socket_t,
        deadline: Deadline,
    ) !*http.Client.Connection {
        const gpa = caller.client.allocator;
        const stream: std.net.Stream = .{ .handle = socket };
        errdefer stream.close();

        caller.watch.give(caller.watch_index, socket, deadline);
        const node = caller.connection_node(gpa, stream) catch |err| {
            return if (caller.watch.take(caller.watch_index)) error.CallTooSlow else err;
        };
        caller.client.connection_pool.addUsed(node);
        caller.connections += 1;
        return &node.data;
    }

    fn connection_node(
        caller: *Caller,
        gpa: std.mem.Allocator,
        stream: std.net.Stream,
    ) !*http.Client.ConnectionPool.Node {
        const node = try gpa.create(http.Client.ConnectionPool.Node);
        errdefer gpa.destroy(node);

        const tls_client = try gpa.create(std.crypto.tls.Client);
        errdefer gpa.destroy(tls_client);

        const host = try gpa.dupe(u8, caller.lookup.host);
        errdefer gpa.free(host);

        tls_client.* = try std.crypto.tls.Client.init(stream, .{
            .host = .{ .explicit = host },
            .ca = .{ .bundle = caller.client.ca_bundle },
        });
        // As Zig's client: many servers do not say goodbye. Every length
        // is held to, so an answer that was cut is seen all the same.
        tls_client.allow_truncation_attacks = true;
        node.* = .{ .data = .{
            .stream = stream,
            .tls_client = tls_client,
            .protocol = .tls,
            .host = host,
            .port = caller.lookup.port,
        } };
        return node;
    }
};

fn socket_connect(address: *const std.net.Address, limit_ms: u32) !posix.socket_t {
    const kind = posix.SOCK.STREAM | posix.SOCK.CLOEXEC;
    const socket = try posix.socket(address.any.family, kind, posix.IPPROTO.TCP);
    errdefer posix.close(socket);

    try waits_limit(socket, limit_ms);
    posix.connect(socket, &address.any, address.getOsSockLen()) catch |err| return switch (err) {
        error.WouldBlock => error.ConnectTooSlow,
        else => err,
    };
    return socket;
}

fn waits_limit(socket: posix.socket_t, limit_ms: u32) !void {
    assert(limit_ms > 0); // Zero is "for ever".
    const limit = std.mem.toBytes(posix.timeval{
        .sec = @intCast(limit_ms / std.time.ms_per_s),
        .usec = @intCast(limit_ms % std.time.ms_per_s * std.time.us_per_ms),
    });
    try posix.setsockopt(socket, posix.SOL.SOCKET, posix.SO.RCVTIMEO, &limit);
    try posix.setsockopt(socket, posix.SOL.SOCKET, posix.SO.SNDTIMEO, &limit);
}

/// The seconds of `Sun, 06 Nov 1994 08:49:37 GMT`, the one form that a
/// server may send (RFC 9110, 5.6.7). Null for anything else.
fn date_read(text: []const u8) ?i64 {
    const form = "Sun, 06 Nov 1994 08:49:37 GMT";
    if (text.len != form.len) return null;
    for (text, form) |byte, expected| {
        if (std.ascii.isAlphabetic(expected)) continue;
        if (std.ascii.isDigit(expected)) {
            if (!std.ascii.isDigit(byte)) return null;
        } else if (byte != expected) return null;
    }
    const epoch = std.time.epoch;
    const months = "JanFebMarAprMayJunJulAugSepOctNovDec";
    const month_index = std.mem.indexOf(u8, months, text[8..11]) orelse return null;
    if (month_index % 3 != 0) return null;
    const month: epoch.Month = @enumFromInt(month_index / 3 + 1);
    const year = date_number(text[12..16]);
    if (year < epoch.epoch_year) return null;

    var days: i64 = date_number(text[5..7]);
    if (days == 0) return null;
    for (epoch.epoch_year..year) |before| days += epoch.getDaysInYear(@intCast(before));
    const leap: epoch.YearLeapKind = if (epoch.isLeapYear(year)) .leap else .not_leap;
    if (date_number(text[5..7]) > epoch.getDaysInMonth(leap, month)) return null;
    for (1..@intFromEnum(month)) |before| {
        days += epoch.getDaysInMonth(leap, @enumFromInt(before));
    }
    return (days - 1) * std.time.s_per_day +
        @as(i64, date_number(text[17..19])) * std.time.s_per_hour +
        @as(i64, date_number(text[20..22])) * std.time.s_per_min + date_number(text[23..25]);
}

/// Digits alone, at most four.
fn date_number(digits: []const u8) u16 {
    assert(digits.len <= 4);
    return std.fmt.parseInt(u16, digits, 10) catch unreachable;
}

fn doubt_of(err: anyerror) Doubt {
    const cause: Doubt.Cause = switch (err) {
        error.LookupFailed => .lookup,
        error.ConnectFailed,
        error.ConnectTooSlow,
        error.ConnectionRefused,
        error.NetworkUnreachable,
        error.ConnectionTimedOut,
        => .connect,
        error.CallTooSlow,
        // A socket's own limit, as it comes through TLS and HTTP.
        error.WouldBlock,
        error.UnexpectedReadFailure,
        error.UnexpectedWriteFailure,
        => .time,
        error.ConnectionResetByPeer,
        error.BrokenPipe,
        error.EndOfStream,
        error.TlsConnectionTruncated,
        // What Zig's client makes of the same within an answer.
        error.TlsFailure,
        => .cut,
        else => if (std.mem.indexOf(u8, @errorName(err), "Certificate") != null)
            .certificate
        else
            .unreadable,
    };
    return Doubt.init(cause, 0, @errorName(err));
}

// =====================================================================
// Tests: of the lookup and the watch alone. The calls are tested with
// the store, against a server that misbehaves (`pack_cloud.zig`).
// =====================================================================

const testing = std.testing;

const TestResolver = struct {
    var stuck: std.Thread.ResetEvent = .{};
    var mode: enum { found, failed, silent, none } = .found;

    fn resolve(_: []const u8, port: u16, found: *Addresses) anyerror!void {
        switch (mode) {
            .found => found.push(std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port)),
            .failed => return error.TemporaryNameServerFailure,
            .silent => stuck.wait(),
            .none => {},
        }
    }
};

test "pack call: the provider's clock" {
    const good = [_]struct { []const u8, i64 }{
        .{ "Sun, 06 Nov 1994 08:49:37 GMT", 784_111_777 },
        .{ "Thu, 01 Jan 1970 00:00:00 GMT", 0 },
        .{ "Thu, 29 Feb 2024 23:59:59 GMT", 1_709_251_199 },
    };
    for (good) |row| try testing.expectEqual(row[1], date_read(row[0]).?);
    for ([_][]const u8{
        "",
        "Sun, 06 Nov 1994 08:49:37 UTC ",
        "Sun, 06 Nov 1994 08:49:3x GMT",
        "Sun, 06 Nav 1994 08:49:37 GMT",
        "Sun, 06 anF 1994 08:49:37 GMT",
        "Sun, 00 Nov 1994 08:49:37 GMT",
        "Sun, 31 Nov 1994 08:49:37 GMT",
        "Thu, 29 Feb 2023 23:59:59 GMT",
        "Sun, 06 Nov 1969 08:49:37 GMT",
        "Sunday, 06-Nov-94 08:49:37 GMT",
        "Sun Nov  6 08:49:37 1994",
    }) |text| try testing.expectEqual(null, date_read(text));
}

test "pack call: a lookup that is silent or fails, and what was found before" {
    TestResolver.stuck.reset();
    TestResolver.mode = .none;
    var lookup: Lookup = .{ .host = "store", .port = 443, .resolve = TestResolver.resolve };
    try lookup.start();
    defer {
        TestResolver.stuck.set();
        lookup.stop();
    }

    try testing.expectError(error.NoAddress, lookup.find(10_000));
    TestResolver.mode = .failed;
    try testing.expectError(error.TemporaryNameServerFailure, lookup.find(10_000));
    TestResolver.mode = .found;
    try testing.expectEqual(1, (try lookup.find(10_000)).count());
    TestResolver.mode = .failed;
    try testing.expectEqual(1, (try lookup.find(10_000)).count());

    // Given up on, by one caller and by the next, with one thread stuck.
    TestResolver.mode = .silent;
    for (0..2) |_| {
        const begun_ms = monotonic_ms();
        try testing.expectEqual(1, (try lookup.find(50)).count());
        try testing.expect(monotonic_ms() - begun_ms >= 50);
        try testing.expect(monotonic_ms() - begun_ms < 10_000);
    }
}

test "pack call: a lookup that was never answered" {
    TestResolver.stuck.reset();
    TestResolver.mode = .silent;
    var lookup: Lookup = .{ .host = "store", .port = 443, .resolve = TestResolver.resolve };
    try lookup.start();
    defer {
        TestResolver.stuck.set();
        lookup.stop();
    }

    try testing.expectError(error.LookupTooSlow, lookup.find(20));
}

test "pack call: the watch shuts a socket at its time, and no other" {
    var watch: Watch = .{};
    try watch.start();
    defer watch.stop();

    var pairs: [2][2]posix.socket_t = undefined;
    for (&pairs) |*pair| {
        if (std.c.socketpair(posix.AF.UNIX, posix.SOCK.STREAM, 0, pair) != 0) {
            return error.SocketPairFailed;
        }
    }
    defer for (&pairs) |*pair| for (pair) |socket| posix.close(socket);

    watch.give(0, pairs[0][0], Deadline.in(60_000));
    watch.give(1, pairs[1][0], Deadline.in(30));
    var byte: [1]u8 = undefined;
    // Nobody writes, so only the watch can end this.
    try testing.expectEqual(0, try posix.read(pairs[1][0], &byte));
    try testing.expect(watch.take(1));
    try testing.expectEqual(1, try posix.write(pairs[0][1], "x"));
    try testing.expectEqual(1, try posix.read(pairs[0][0], &byte));
    try testing.expect(!watch.take(0));
}
