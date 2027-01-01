//! A cloud provider for tests: one bucket behind S3's interface, on this
//! machine, over TLS, that can misbehave as the real one was seen to
//! (`docs/internal/decision-pack.md`) and in the ways that nobody could make it.
//!
//! What it holds a caller to, as the real one does: the signature over
//! everything signed, a time that is not over nor a quarter of an hour
//! off, the exact length, and "only if absent". It answers with the codes
//! seen there. The signature is worked out by `pack_sign.zig`, which AWS's
//! examples hold to be right.
//!
//! Three ways to misbehave, from the outside in:
//!
//! - `Manner`: what a connection does, for the next `manner_left` of them.
//! - `Oddity`: what an answer looks like, while it is set.
//! - `faults`: how many requests go wrong, by chance: the answer lost, or
//!   500, and what was asked for done or not.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const pack_sign = @import("../pack_sign.zig");
const pack_store = @import("../pack_store.zig");
const tls_server = @import("tls_server.zig");
const Session = tls_server.Session;

/// Somebody else than the server of a test.
pub const identity_new = tls_server.Identity.generate;

const head_size_max = 8 * 1024;
const headers_max = 24;
/// The longest that a connection which misbehaves is held: a test is over
/// long before.
const hold_ms_max = 20_000;
const drip_ms = 20;
const skew_s_max = 15 * std.time.s_per_min;

pub const Manner = enum {
    good,
    /// Takes the connection, and nothing after it.
    silent,
    handshake_stops,
    /// A byte now and then, so that no single wait is long.
    handshake_drips,
    no_answer,
    headers_stop,
    body_stops,
    body_drips,
    /// Never reads what it is sent.
    never_reads,
    /// Answers 403 while the body is still coming, and closes.
    refuses_early,
    /// Closes the connection after one good answer, and does not say so.
    closes_after_answer,
};

pub const Oddity = enum {
    none,
    head_without_length,
    encoded_on_the_way,
    size_wrong,
    list_cut,
    list_out_of_order,
    page_of_a_proxy,
    /// Does what it is asked, and says 500 every time.
    failing,
    bucket_gone,
    /// The key may not.
    put_denied,
    delete_denied,
};

pub const BucketServer = struct {
    gpa: std.mem.Allocator,
    identity: tls_server.Identity,
    listener: std.net.Server,
    host_buffer: [32]u8,
    host_size: u32,
    thread: std.Thread,
    sessions: std.ArrayListUnmanaged(std.Thread),
    stopping: std.atomic.Value(bool),

    mutex: std.Thread.Mutex,
    objects: std.StringArrayHashMapUnmanaged([]const u8),
    prng: PRNG,
    /// Requests that go wrong by chance.
    faults: PRNG.Ratio,
    manner: Manner,
    manner_left: u32,
    oddity: Oddity,
    /// How far its clock is ahead of this machine's.
    clock_ahead_s: i64,
    counts: Counts,

    pub const Counts = struct {
        connections: u32 = 0,
        requests: u32 = 0,
        saves: u32 = 0,
        faults: u32 = 0,
        /// Refused for its signature, its time, or what it did not send.
        forbidden: u32 = 0,
    };

    pub fn start(server: *BucketServer, gpa: std.mem.Allocator, seed: u64) !void {
        const address = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
        server.* = .{
            .gpa = gpa,
            .identity = tls_server.Identity.generate(),
            .listener = try address.listen(.{}),
            .host_buffer = undefined,
            .host_size = undefined,
            .thread = undefined,
            .sessions = .{},
            .stopping = .init(false),
            .mutex = .{},
            .objects = .{},
            .prng = PRNG.from_seed(seed),
            .faults = PRNG.Ratio.zero(),
            .manner = .good,
            .manner_left = 0,
            .oddity = .none,
            .clock_ahead_s = 0,
            .counts = .{},
        };
        errdefer server.listener.deinit();

        const host = std.fmt.bufPrint(&server.host_buffer, "localhost:{d}", .{
            server.listener.listen_address.getPort(),
        }) catch unreachable;
        server.host_size = @intCast(host.len);
        server.thread = try std.Thread.spawn(.{}, run, .{server});
    }

    /// After every client has closed its connections.
    pub fn stop(server: *BucketServer) void {
        server.stopping.store(true, .release);
        // The one way to end a wait for a connection that every system has.
        const last = std.net.tcpConnectToAddress(server.listener.listen_address) catch
            unreachable;
        last.close();
        server.thread.join();
        for (server.sessions.items) |session| session.join();
        server.sessions.deinit(server.gpa);
        for (server.objects.keys(), server.objects.values()) |key, bytes| {
            server.gpa.free(key);
            server.gpa.free(bytes);
        }
        server.objects.deinit(server.gpa);
        server.listener.deinit();
        server.* = undefined;
    }

    pub fn account(server: *const BucketServer) pack_sign.Account {
        return .{
            .host = server.host_buffer[0..server.host_size],
            .bucket = "test-bucket",
            .region = "auto",
            .key_id = "TESTKEYID",
            .secret = "test/secret",
        };
    }

    pub fn misbehave(server: *BucketServer, manner: Manner, connections: u32) void {
        server.mutex.lock();
        defer server.mutex.unlock();

        server.manner = manner;
        server.manner_left = connections;
    }

    pub fn answer_oddly(server: *BucketServer, oddity: Oddity) void {
        server.mutex.lock();
        defer server.mutex.unlock();

        server.oddity = oddity;
    }

    pub fn clock_set(server: *BucketServer, ahead_s: i64) void {
        server.mutex.lock();
        defer server.mutex.unlock();

        server.clock_ahead_s = ahead_s;
    }

    pub fn counted(server: *BucketServer) Counts {
        server.mutex.lock();
        defer server.mutex.unlock();

        return server.counts;
    }

    pub fn objects_count(server: *BucketServer) usize {
        server.mutex.lock();
        defer server.mutex.unlock();

        return server.objects.count();
    }

    fn run(server: *BucketServer) void {
        while (true) {
            const connection = server.listener.accept() catch |err| {
                std.debug.panic("bucket server: accept: {}", .{err});
            };
            if (server.stopping.load(.acquire)) {
                connection.stream.close();
                return;
            }
            const manner = server.manner_next();
            const thread = std.Thread.spawn(.{}, session_run, .{
                server, connection.stream, manner,
            }) catch |err| std.debug.panic("bucket server: thread: {}", .{err});
            server.sessions.append(server.gpa, thread) catch @panic("bucket server: memory");
        }
    }

    fn manner_next(server: *BucketServer) Manner {
        server.mutex.lock();
        defer server.mutex.unlock();

        server.counts.connections += 1;
        if (server.manner_left == 0) return .good;
        server.manner_left -= 1;
        return server.manner;
    }

    /// The client may go away at any moment, and that is no failure here.
    fn session_run(server: *BucketServer, stream: std.net.Stream, manner: Manner) void {
        defer stream.close();

        server.session_serve(stream, manner) catch |err| switch (err) {
            error.OutOfMemory => @panic("bucket server: memory"),
            else => {},
        };
    }

    fn session_serve(server: *BucketServer, stream: std.net.Stream, manner: Manner) !void {
        const half_hello = [_]u8{ 22, 3, 3, 0, 122 };
        switch (manner) {
            .silent => return server.hold(),
            .handshake_stops => {
                try stream.writeAll(&half_hello);
                return server.hold();
            },
            .handshake_drips => {
                try stream.writeAll(&half_hello);
                return server.drip(stream);
            },
            else => {},
        }
        var session: Session = .{ .stream = stream };
        try session.handshake(&server.identity);
        if (manner == .never_reads) return server.hold();

        while (true) {
            var request: Request = .{};
            try request.head_read(&session);
            const head = "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n";
            switch (manner) {
                .good, .closes_after_answer => {},
                .no_answer => return server.hold(),
                .headers_stop => {
                    try session.write(head[0..30]);
                    return server.hold();
                },
                .body_stops => {
                    try session.write(head ++ "x" ** 500);
                    return server.hold();
                },
                .body_drips => {
                    try session.write(head);
                    return server.drip(&session);
                },
                .refuses_early => {
                    try session.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n");
                    return;
                },
                .silent, .handshake_stops, .handshake_drips, .never_reads => unreachable,
            }
            const body = try server.gpa.alloc(u8, request.body_size);
            defer server.gpa.free(body);

            try request.body_read(&session, body);
            try server.answer(&session, &request, body);
            if (manner == .closes_after_answer) return;
        }
    }

    fn hold(server: *BucketServer) void {
        for (0..hold_ms_max / 5) |_| {
            if (server.stopping.load(.acquire)) return;
            std.time.sleep(5 * std.time.ns_per_ms);
        }
    }

    fn drip(server: *BucketServer, writer: anytype) !void {
        for (0..hold_ms_max / drip_ms) |_| {
            if (server.stopping.load(.acquire)) return;
            switch (@TypeOf(writer)) {
                *Session => try writer.write("x"),
                else => try writer.writeAll(&.{2}),
            }
            std.time.sleep(drip_ms * std.time.ns_per_ms);
        }
    }

    // One request.

    const Reply = struct {
        status: u16,
        code: []const u8 = "",
        body: []const u8 = "",
        /// A file of the bucket.
        stored: bool = false,
    };

    fn answer(server: *BucketServer, session: *Session, request: *Request, body: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(server.gpa);
        defer arena.deinit();

        const Fault = enum { lost, failed };
        var fault: ?Fault = null;
        var reply: Reply = undefined;
        var oddity: Oddity = undefined;
        var now_s = std.time.timestamp();
        {
            server.mutex.lock();
            defer server.mutex.unlock();

            server.counts.requests += 1;
            oddity = server.oddity;
            now_s += server.clock_ahead_s;
            var done = true;
            if (server.prng.chance(server.faults)) {
                server.counts.faults += 1;
                fault = server.prng.enum_uniform(Fault);
                done = server.prng.boolean();
            }
            if (done) {
                reply = try server.perform(arena.allocator(), request, body, now_s);
            }
        }
        if (fault) |f| switch (f) {
            .lost => return error.Closed,
            .failed => reply = .{ .status = 500, .code = "InternalError" },
        };
        try reply_write(session, request, &reply, oddity, now_s, arena.allocator());
    }

    fn perform(
        server: *BucketServer,
        arena: std.mem.Allocator,
        request: *Request,
        body: []const u8,
        now_s: i64,
    ) !Reply {
        const mine = server.account();
        if (try request.refusal(&mine, now_s, arena)) |code| {
            server.counts.forbidden += 1;
            return .{ .status = 403, .code = code };
        }
        if (server.oddity == .bucket_gone) return .{ .status = 404, .code = "NoSuchBucket" };
        const place = stdx.cut_prefix(request.path(), "/test-bucket") orelse
            return .{ .status = 404, .code = "NoSuchBucket" };
        if (place.len == 0) return .{ .status = 200, .body = try server.list(arena, request) };
        const key = place[1..];

        if (std.mem.eql(u8, request.method(), "PUT")) {
            if (server.oddity == .put_denied) return .{ .status = 403, .code = "AccessDenied" };
            // The real one holds to it although it is only a header.
            const once = std.mem.eql(u8, request.header("if-none-match") orelse "", "*");
            if (server.objects.contains(key)) {
                if (once) return .{ .status = 412, .code = "PreconditionFailed" };
                return .{ .status = 501, .code = "NotImplemented" };
            }
            const key_owned = try server.gpa.dupe(u8, key);
            errdefer server.gpa.free(key_owned);

            const bytes = try server.gpa.dupe(u8, body);
            errdefer server.gpa.free(bytes);

            try server.objects.put(server.gpa, key_owned, bytes);
            server.counts.saves += 1;
            return .{ .status = 200 };
        }
        if (std.mem.eql(u8, request.method(), "DELETE")) {
            if (server.oddity == .delete_denied) return .{ .status = 403, .code = "AccessDenied" };
            if (server.objects.fetchSwapRemove(key)) |removed| {
                server.gpa.free(removed.key);
                server.gpa.free(removed.value);
            }
            return .{ .status = 204 };
        }
        const bytes = server.objects.get(key) orelse
            return .{ .status = 404, .code = "NoSuchKey" };
        return .{ .status = 200, .body = try arena.dupe(u8, bytes), .stored = true };
    }

    fn list(server: *BucketServer, arena: std.mem.Allocator, request: *const Request) ![]const u8 {
        const prefix = try request.query(arena, "prefix");
        const after = try request.query(arena, "start-after");
        const count_max = try std.fmt.parseInt(u32, try request.query(arena, "max-keys"), 10);
        const version = try std.fmt.parseInt(u32, try request.query(arena, "list-type"), 10);
        assert(version == 2);

        const Sort = struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        };
        const keys = try arena.dupe([]const u8, server.objects.keys());
        std.mem.sort([]const u8, keys, {}, Sort.less);
        if (server.oddity == .list_out_of_order) std.mem.reverse([]const u8, keys);
        var out: std.ArrayListUnmanaged(u8) = .{};
        const writer = out.writer(arena);
        var count: u32 = 0;
        var truncated = false;
        for (keys) |key| {
            if (!std.mem.startsWith(u8, key, prefix)) continue;
            if (!std.mem.lessThan(u8, after, key)) continue;
            if (count == count_max) {
                truncated = true;
                break;
            }
            count += 1;
            try writer.print("<Contents><Key>{s}</Key><LastModified>2026-12-27T00:00:00.000Z" ++
                "</LastModified><Size>{d}</Size></Contents>", .{
                key, server.objects.get(key).?.len,
            });
        }
        return std.fmt.allocPrint(arena, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ++
            "<ListBucketResult><Name>test-bucket</Name><IsTruncated>{}</IsTruncated>{s}" ++
            "</ListBucketResult>", .{ truncated, out.items });
    }
};

fn reply_write(
    session: *Session,
    request: *const Request,
    reply: *const BucketServer.Reply,
    oddity: Oddity,
    now_s: i64,
    arena: std.mem.Allocator,
) !void {
    const head_only = std.mem.eql(u8, request.method(), "HEAD");
    var status = reply.status;
    var body = if (reply.code.len > 0)
        try std.fmt.allocPrint(arena, "<Error><Code>{s}</Code></Error>", .{reply.code})
    else
        reply.body;
    var length_said = true;
    var encoding: []const u8 = if (reply.stored) "content-encoding: identity\r\n" else "";
    if (reply.stored) {
        // As seen: the length is said to who asks for no encoding.
        const accepted = request.header("accept-encoding") orelse "";
        if (head_only and !std.mem.eql(u8, accepted, "identity")) length_said = false;
    }
    switch (oddity) {
        .none, .list_out_of_order, .bucket_gone, .put_denied, .delete_denied => {},
        .head_without_length => if (head_only) {
            length_said = false;
        },
        .encoded_on_the_way => encoding = "content-encoding: gzip\r\n",
        .size_wrong => body = body[0 .. body.len / 2],
        .list_cut => body = body[0..body.len -| 5],
        .failing => {
            status = 500;
            body = "<Error><Code>InternalError</Code></Error>";
        },
        .page_of_a_proxy => {
            status = 502;
            body = "<html>Bad gateway</html>";
        },
    }
    var head: std.ArrayListUnmanaged(u8) = .{};
    const writer = head.writer(arena);
    try writer.print("HTTP/1.1 {d} Said\r\n{s}", .{ status, encoding });
    if (length_said and status != 204) {
        try writer.print("content-length: {d}\r\n", .{body.len});
    }
    try writer.writeAll("Date: ");
    try date_write(writer, now_s);
    try writer.writeAll("\r\n\r\n");
    try session.write(head.items);
    if (!head_only and status != 204) try session.write(body);
}

const Request = struct {
    head_buffer: [head_size_max]u8 = undefined,
    head_size: u32 = 0,
    /// What came with the headers and is the body's.
    early: []const u8 = "",
    body_size: u32 = 0,

    fn head_read(request: *Request, session: *Session) !void {
        const buffer = &request.head_buffer;
        var size: usize = 0;
        const end = while (size < buffer.len) {
            size += try session.read(buffer[size..]);
            if (std.mem.indexOf(u8, buffer[0..size], "\r\n\r\n")) |end| break end;
        } else return error.HeadTooLong;
        request.head_size = @intCast(end + 2);
        request.early = buffer[end + 4 .. size];
        const length = request.header("content-length") orelse "0";
        request.body_size = try std.fmt.parseInt(u32, length, 10);
        assert(request.body_size <= pack_store.size_max);
    }

    fn body_read(request: *const Request, session: *Session, body: []u8) !void {
        assert(request.early.len <= body.len);
        stdx.copy_disjoint(.inexact, u8, body, request.early);
        var size = request.early.len;
        while (size < body.len) size += try session.read(body[size..]);
    }

    fn word(request: *const Request, index: usize) []const u8 {
        var words = std.mem.tokenizeAny(u8, request.head_buffer[0..request.head_size], " \r\n");
        for (0..index) |_| _ = words.next().?;
        return words.next().?;
    }

    fn method(request: *const Request) []const u8 {
        return request.word(0);
    }

    fn path(request: *const Request) []const u8 {
        const target = request.word(1);
        return target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
    }

    fn query_text(request: *const Request) []const u8 {
        const target = request.word(1);
        const cut = stdx.cut(target, "?") orelse return "";
        return cut[1];
    }

    /// One part of the query, decoded. Every part that is asked for is
    /// there in a right request.
    fn query(request: *const Request, arena: std.mem.Allocator, name: []const u8) ![]const u8 {
        var parts = std.mem.splitScalar(u8, request.query_text(), '&');
        while (parts.next()) |part| {
            const key, const value = stdx.cut(part, "=") orelse continue;
            if (!std.mem.eql(u8, key, name)) continue;
            return std.Uri.percentDecodeInPlace(try arena.dupe(u8, value));
        }
        return error.QueryPartMissing;
    }

    fn header(request: *const Request, name: []const u8) ?[]const u8 {
        var lines = std.mem.splitSequence(u8, request.head_buffer[0..request.head_size], "\r\n");
        _ = lines.next();
        while (lines.next()) |line| {
            const key, const value = stdx.cut(line, ":") orelse continue;
            if (std.ascii.eqlIgnoreCase(key, name)) return std.mem.trim(u8, value, " ");
        }
        return null;
    }

    /// Why the request is not taken, in the provider's word, or null.
    fn refusal(
        request: *const Request,
        account: *const pack_sign.Account,
        now_s: i64,
        arena: std.mem.Allocator,
    ) !?[]const u8 {
        const denied = "AccessDenied";
        const wrong = "SignatureDoesNotMatch";
        var signed_query = request.query_text();
        var names: []const u8 = undefined;
        var given: []const u8 = undefined;
        var date: []const u8 = undefined;
        if (request.header("authorization")) |authorization| {
            const names_cut = stdx.cut(authorization, "SignedHeaders=") orelse return denied;
            const signature_cut = stdx.cut(names_cut[1], ",Signature=") orelse return denied;
            names, given = signature_cut;
            date = request.header("x-amz-date") orelse return denied;
            if (@abs(date_read(date) - now_s) > skew_s_max) return "RequestTimeTooSkewed";
        } else {
            signed_query, given = stdx.cut(signed_query, "&X-Amz-Signature=") orelse
                return denied;
            names = try request.query(arena, "X-Amz-SignedHeaders");
            date = try request.query(arena, "X-Amz-Date");
            const for_s = try std.fmt.parseInt(
                i64,
                try request.query(arena, "X-Amz-Expires"),
                10,
            );
            if (date_read(date) - now_s > skew_s_max) return "RequestTimeTooSkewed";
            if (now_s > date_read(date) + for_s) return "ExpiredRequest";
        }
        var headers: std.ArrayListUnmanaged(pack_sign.Pair) = .{};
        var names_each = std.mem.splitScalar(u8, names, ';');
        while (names_each.next()) |name| try headers.append(arena, .{
            .name = name,
            .value = request.header(name) orelse return wrong,
        });
        assert(headers.items.len <= headers_max);
        const right = pack_sign.signature(account, date[0..16], &.{
            .method = request.method(),
            .path = request.path(),
            .query = signed_query,
            .headers = headers.items,
            .payload = pack_sign.payload_unsigned,
        });
        return if (std.mem.eql(u8, &right, given)) null else wrong;
    }
};

/// `Fri, 24 May 2013 00:00:00 GMT`.
fn date_write(writer: anytype, seconds: i64) !void {
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(seconds) };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const time = epoch.getDaySeconds();
    // 1970 began on a Thursday.
    const weekday = 3 * ((@as(usize, epoch.getEpochDay().day) + 3) % 7);
    const month = 3 * (@as(usize, month_day.month.numeric()) - 1);
    try writer.print("{s}, {d:0>2} {s} {d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
        "MonTueWedThuFriSatSun"[weekday..][0..3],
        month_day.day_index + 1,
        "JanFebMarAprMayJunJulAugSepOctNovDec"[month..][0..3],
        year_day.year,
        time.getHoursIntoDay(),
        time.getMinutesIntoHour(),
        time.getSecondsIntoMinute(),
    });
}

/// The seconds of `20130524T000000Z`, which the client wrote.
fn date_read(date: []const u8) i64 {
    assert(date.len == 16);
    const number = struct {
        fn read(text: []const u8) u32 {
            return std.fmt.parseInt(u32, text, 10) catch unreachable;
        }
    }.read;
    const year: u16 = @intCast(number(date[0..4]));
    var days: i64 = 0;
    for (std.time.epoch.epoch_year..year) |y| days += std.time.epoch.getDaysInYear(@intCast(y));
    const leap: std.time.epoch.YearLeapKind =
        if (std.time.epoch.isLeapYear(year)) .leap else .not_leap;
    for (1..number(date[4..6])) |month| {
        days += std.time.epoch.getDaysInMonth(leap, @enumFromInt(month));
    }
    days += number(date[6..8]) - 1;
    return days * std.time.s_per_day + number(date[9..11]) * std.time.s_per_hour +
        number(date[11..13]) * std.time.s_per_min + number(date[13..15]);
}

test "bucket server: a date read back" {
    var buffer: [40]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buffer);
    try date_write(stream.writer(), 1_369_353_600);
    try std.testing.expectEqualStrings("Fri, 24 May 2013 00:00:00 GMT", stream.getWritten());
    try std.testing.expectEqual(1_369_353_600, date_read("20130524T000000Z"));
    try std.testing.expectEqual(1_709_251_199, date_read("20240229T235959Z"));
}
