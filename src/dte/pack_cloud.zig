//! The store of packed files that a real site uses: a bucket of a cloud
//! provider with S3's interface (Cloudflare R2, AWS). It holds nothing;
//! the bucket does. What the provider was seen to do is in
//! `docs/internal/decision-pack.md`, and each rule here is a line of it.
//!
//! The contract's calls never wait, and a call to a provider does, so
//! each is made by one of a few threads. They share with the server only
//! the places below, under one lock, and what they were told is given out
//! in `tick`.
//!
//! What is believed, and all else is `cannot_tell`:
//!
//! | Call | Certain |
//! |---|---|
//! | PUT | 200 "saved"; 412 "exists" |
//! | HEAD | 200 with a length and no encoding "there"; 404 "not there" |
//! | GET | 200 with the size its name says "there"; 404 of the key |
//! | LIST | 200 with a whole list of what was asked for |
//! | DELETE | 204 or 200 "deleted" |
//!
//! A put is made twice when the first try ended in a doubt
//! (`pack_call.zig`). If the first one saved after all, the second is told
//! that the name is taken, and so is the caller: `exists`.
//!
//! A bucket is one application's: names that are not a key of ours are
//! passed over in a list, and nothing else is looked at or removed.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const pack_call = @import("pack_call.zig");
const pack_contract = @import("pack_contract.zig");
const pack_name = @import("pack_name.zig");
const pack_sign = @import("pack_sign.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;
const Account = pack_sign.Account;
const Answer = pack_store.Answer;
const Call = pack_store.Call;
const Doubt = pack_store.Doubt;

/// The threads that make calls: how many the provider is asked at once.
/// Why 4: a call takes about 0.1 s, so they answer 40 a second, and a
/// server gives out far fewer uploads than that. More would only let a
/// provider that is silent hold more. An excess waits in its place
/// (`pack_store.calls_max`).
pub const threads_max = 4;

comptime {
    assert(threads_max < pack_call.Watch.callers_max);
}

/// Room for one answer that is no file: a list of `pack_store.list_max`
/// files, each about 330 bytes on R2 and 400 on AWS, with room for a
/// provider that says three times as much. An excess: the list cannot be
/// read.
pub const list_answer_size_max = 128 * 1024;

pub const Options = struct {
    account: Account,
    small: pack_call.Limits = .small,
    file: pack_call.Limits = .file,
    /// For a test with a server of its own: its certificate, and where
    /// its name leads.
    trusted: ?std.crypto.Certificate.Bundle = null,
    resolve: pack_call.Resolve = pack_call.resolve_system,
};

/// Its threads hold its address: it stays where it was started.
pub const Cloud = struct {
    gpa: std.mem.Allocator,
    options: Options,
    trusted: std.crypto.Certificate.Bundle,
    lookup: pack_call.Lookup,
    watch: pack_call.Watch = .{},
    workers: [threads_max]Worker = undefined,

    /// Guards what is below.
    mutex: std.Thread.Mutex = .{},
    work: std.Thread.Condition = .{},
    places: [pack_store.calls_max]Place = @splat(.{}),
    now_ms: i64,
    /// How far this server's clock is ahead of the provider's, in seconds,
    /// by the last answer that said its time. A call may take some seconds,
    /// so it is known no better than that. For the start, which refuses a
    /// clock that no upload would hold with.
    clock_ahead_s: ?i64 = null,
    stopping: bool = false,
    /// Numbers the calls, so that they are begun in their order.
    submitted: u64 = 0,

    const Place = struct {
        state: enum { free, waiting, under_way, answered } = .free,
        number: u64 = 0,
        call: *Call = undefined,
        answer: Answer = undefined,
    };

    /// Begins the threads. Reads the system's certificates once, unless
    /// it was given others. `gpa` is used by all of the threads.
    pub fn start(
        store: *Cloud,
        gpa: std.mem.Allocator,
        now_ms: i64,
        options: Options,
    ) !void {
        assert(now_ms > 0);
        const host, const port = host_port(options.account.host) orelse
            return error.PortInvalid;
        store.* = .{
            .gpa = gpa,
            .options = options,
            .trusted = options.trusted orelse .{},
            .lookup = .{ .host = host, .port = port, .resolve = options.resolve },
            .now_ms = now_ms,
        };
        errdefer if (options.trusted == null) store.trusted.deinit(gpa);
        if (options.trusted == null) try store.trusted.rescan(gpa);
        if (store.trusted.map.count() == 0) return error.NoCertificates;

        try store.lookup.start();
        errdefer store.lookup.stop();

        try store.watch.start();
        errdefer store.watch.stop();

        var started: u8 = 0;
        errdefer store.workers_stop(started);
        for (&store.workers) |*worker| {
            const answer_buffer = try gpa.alloc(u8, list_answer_size_max);
            errdefer gpa.free(answer_buffer);

            worker.* = .{
                .store = store,
                .caller = pack_call.Caller.init(.{
                    .gpa = gpa,
                    .trusted = store.trusted,
                    .watch = &store.watch,
                    .watch_index = started,
                    .lookup = &store.lookup,
                }),
                .thread = undefined,
                .answer_buffer = answer_buffer,
            };
            worker.thread = try std.Thread.spawn(.{}, worker_run, .{worker});
            started += 1;
        }
    }

    /// Waits for the calls under way: for tests and tools. A server is
    /// killed, not stopped.
    pub fn stop(store: *Cloud) void {
        store.workers_stop(threads_max);
        store.watch.stop();
        store.lookup.stop();
        if (store.options.trusted == null) store.trusted.deinit(store.gpa);
        store.* = undefined;
    }

    fn workers_stop(store: *Cloud, started: u8) void {
        {
            store.mutex.lock();
            defer store.mutex.unlock();

            store.stopping = true;
            store.work.broadcast();
        }
        for (store.workers[0..started]) |*worker| {
            worker.thread.join();
            worker.caller.deinit();
            store.gpa.free(worker.answer_buffer);
        }
    }

    /// The host without the port, and the port.
    fn host_port(host: []const u8) ?struct { []const u8, u16 } {
        const name, const port_text = stdx.cut(host, ":") orelse return .{ host, 443 };
        if (name.len == 0) return null;
        const port = std.fmt.parseInt(u16, port_text, 10) catch return null;
        if (port == 0) return null;
        return .{ name, port };
    }

    // The contract.

    pub fn room(store: *Cloud) bool {
        store.mutex.lock();
        defer store.mutex.unlock();

        return for (&store.places) |*place| {
            if (place.state == .free) break true;
        } else false;
    }

    pub fn submit(store: *Cloud, call: *Call) void {
        call.check();
        store.mutex.lock();
        defer store.mutex.unlock();

        const place = for (&store.places) |*place| {
            if (place.state == .free) break place;
        } else unreachable; // The caller asked `room`.
        store.submitted += 1;
        place.* = .{ .state = .waiting, .number = store.submitted, .call = call };
        store.work.signal();
    }

    pub fn tick(store: *Cloud, now_ms: i64) void {
        store.mutex.lock();
        defer store.mutex.unlock();

        store.now_ms = now_ms;
        for (&store.places) |*place| {
            if (place.state != .answered) continue;
            place.call.answered(place.answer);
            place.* = .{};
        }
    }

    pub fn link(
        store: *const Cloud,
        object: *const Object,
        download: []const u8,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        // Written by `tick` alone, which the caller of this calls.
        return pack_sign.address_get(
            &store.options.account,
            object,
            download,
            store.now_ms,
            buffer,
        );
    }

    /// The address a browser sends the file to, and what it must send with
    /// it: `pack_sign.PutHeaders`. The store's own puts use the same.
    pub fn upload_address(
        store: *const Cloud,
        object: *const Object,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return pack_sign.address_put(&store.options.account, object, buffer);
    }

    /// What a browser that is sent to `address` is told: for tests and
    /// tools. It waits, as nothing else here does.
    pub fn link_follow(
        store: *Cloud,
        address: []const u8,
        into: []u8,
    ) pack_contract.Followed {
        var refusal: [1024]u8 = undefined;
        var caller = pack_call.Caller.init(.{
            .gpa = store.gpa,
            .trusted = store.trusted,
            .watch = &store.watch,
            // The one after the workers'.
            .watch_index = threads_max,
            .lookup = &store.lookup,
        });
        defer caller.deinit();

        const reply = switch (caller.call(&.{
            .method = .GET,
            .address = address,
            .limits = store.options.small,
            .into = into,
            .into_refusal = &refusal,
        })) {
            .reply => |reply| reply,
            .doubt => return .cannot_tell,
        };
        return switch (reply.status) {
            200 => .{ .bytes = reply.body },
            403 => .refused,
            else => .cannot_tell,
        };
    }

    // The threads.

    fn worker_run(worker: *Worker) void {
        const store = worker.store;
        store.mutex.lock();
        defer store.mutex.unlock();

        while (!store.stopping) {
            const place = store.place_next() orelse {
                store.work.wait(&store.mutex);
                continue;
            };
            place.state = .under_way;
            const now_ms = store.now_ms;
            // The call's request is not written to until it is answered.
            const request = &place.call.request;
            var answer: Answer = undefined;
            worker.caller.date_s = null;
            {
                store.mutex.unlock();
                defer store.mutex.lock();

                answer = worker.perform(request, now_ms);
            }
            assert(place.state == .under_way);
            place.answer = answer;
            place.state = .answered;
            if (worker.caller.date_s) |date_s| {
                store.clock_ahead_s = @divFloor(now_ms, std.time.ms_per_s) - date_s;
            }
        }
    }

    pub fn clock_ahead(store: *Cloud) ?i64 {
        store.mutex.lock();
        defer store.mutex.unlock();

        return store.clock_ahead_s;
    }

    fn place_next(store: *Cloud) ?*Place {
        var first: ?*Place = null;
        for (&store.places) |*place| {
            if (place.state != .waiting) continue;
            if (first == null or place.number < first.?.number) first = place;
        }
        return first;
    }
};

// =====================================================================
// One call
// =====================================================================

const query_size_max = 512;
const path_size_max = 1 + pack_sign.bucket_size_max + 1 + pack_name.key_size_max;
const address_size_max = "https://".len + pack_sign.host_size_max + path_size_max + 1 +
    query_size_max;

const Worker = struct {
    store: *Cloud,
    caller: pack_call.Caller,
    thread: std.Thread,
    answer_buffer: []u8,

    fn perform(worker: *Worker, request: *const pack_store.Request, now_ms: i64) Answer {
        return switch (request.*) {
            .put => |*put| worker.perform_put(&put.object, put.bytes),
            .stat => |*object| worker.perform_stat(object, now_ms),
            .get => |*get| worker.perform_get(&get.object, get.into, now_ms),
            .list => |*list| worker.perform_list(list, now_ms),
            .delete => |*object| worker.perform_delete(object, now_ms),
        };
    }

    /// As a browser does it: the same address, the same headers.
    fn perform_put(worker: *Worker, object: *const Object, bytes: []const u8) Answer {
        var address_buffer: [pack_store.link_size_max]u8 = undefined;
        const reply = switch (worker.caller.call(&.{
            .method = .PUT,
            .address = worker.store.upload_address(object, &address_buffer),
            // The length is said by the client, from the body.
            .content_type = object.extension.content_type(),
            .headers = &.{
                .{ .name = "content-encoding", .value = "identity" },
                .{ .name = "if-none-match", .value = "*" },
            },
            .body = bytes,
            .limits = worker.store.options.file,
            .into = worker.answer_buffer,
            .into_refusal = worker.answer_buffer,
        })) {
            .reply => |reply| reply,
            .doubt => |doubt| return .{ .cannot_tell = doubt },
        };
        return switch (reply.status) {
            200 => .saved,
            412 => .exists,
            else => refused(&reply),
        };
    }

    fn perform_stat(worker: *Worker, object: *const Object, now_ms: i64) Answer {
        const reply = switch (worker.call_signed(.HEAD, object, now_ms, .{
            .limits = worker.store.options.small,
        })) {
            .reply => |reply| reply,
            .doubt => |doubt| return .{ .cannot_tell = doubt },
        };
        switch (reply.status) {
            200 => {},
            // It has no body to say more in: a bucket that is not there is
            // answered the same way. The list says that one.
            404 => return .not_there,
            else => return refused(&reply),
        }
        if (!reply.plain) return unreadable("EncodedOnTheWay");
        const length = reply.length orelse return unreadable("NoLength");
        return .{ .there = length };
    }

    fn perform_get(worker: *Worker, object: *const Object, into: []u8, now_ms: i64) Answer {
        const reply = switch (worker.call_signed(.GET, object, now_ms, .{
            .limits = worker.store.options.file,
            .into = into[0..object.size],
        })) {
            .reply => |reply| reply,
            .doubt => |doubt| return .{ .cannot_tell = doubt },
        };
        switch (reply.status) {
            200 => {},
            404 => if (std.mem.eql(u8, error_code(reply.body), "NoSuchKey")) {
                return .not_there;
            } else return refused(&reply),
            else => return refused(&reply),
        }
        if (!reply.plain) return unreadable("EncodedOnTheWay");
        if (reply.body.len != object.size) return unreadable("SizeIsNotTheNames");
        return .{ .there = object.size };
    }

    fn perform_delete(worker: *Worker, object: *const Object, now_ms: i64) Answer {
        const reply = switch (worker.call_signed(.DELETE, object, now_ms, .{
            .limits = worker.store.options.small,
        })) {
            .reply => |reply| reply,
            .doubt => |doubt| return .{ .cannot_tell = doubt },
        };
        return switch (reply.status) {
            200, 204 => .deleted,
            else => refused(&reply),
        };
    }

    const List = @FieldType(pack_store.Request, "list");

    fn perform_list(worker: *Worker, request: *const List, now_ms: i64) Answer {
        // The hour's first key is after this, and so are no others: the
        // time is what a key begins with, after its kind.
        const first: Object = .{
            .kind = request.kind,
            .time_ms = @as(i64, request.hour) * pack_name.hour_ms,
            .random = 1,
            .size = 0,
            .extension = @enumFromInt(0),
        };
        var after_buffer: [pack_name.key_size_max]u8 = undefined;
        const after_key = (request.after orelse first).key_write(&after_buffer);
        const time_end = std.mem.indexOfScalarPos(u8, after_key, pack_name.key_prefix.len, '-').?;
        const after = if (request.after == null) after_key[0..time_end] else after_key;

        // Every part has only characters that are sent as they are, but
        // for the slash.
        var query_buffer: [query_size_max]u8 = undefined;
        const slash = comptime std.mem.indexOfScalar(u8, pack_name.key_prefix, '/').?;
        const query = std.fmt.bufPrint(
            &query_buffer,
            "list-type=2&max-keys={d}&prefix={s}%2F{c}&start-after={s}%2F{s}",
            .{
                request.into.len, after[0..slash],     @intFromEnum(request.kind),
                after[0..slash],  after[slash + 1 ..],
            },
        ) catch unreachable;
        const reply = switch (worker.call_signed(.GET, null, now_ms, .{
            .limits = worker.store.options.small,
            .into = worker.answer_buffer,
            .query = query,
        })) {
            .reply => |reply| reply,
            .doubt => |doubt| return .{ .cannot_tell = doubt },
        };
        if (reply.status != 200) return refused(&reply);
        if (!reply.plain) return unreadable("EncodedOnTheWay");
        return list_read(reply.body, request);
    }

    /// A call signed in its headers, on one file or on the bucket.
    fn call_signed(
        worker: *Worker,
        method: std.http.Method,
        object: ?*const Object,
        now_ms: i64,
        options: struct { limits: pack_call.Limits, into: []u8 = &.{}, query: []const u8 = "" },
    ) pack_call.Result {
        const account = &worker.store.options.account;
        var path_buffer: [path_size_max]u8 = undefined;
        var key_buffer: [pack_name.key_size_max]u8 = undefined;
        const path = if (object) |o|
            std.fmt.bufPrint(&path_buffer, "/{s}/{s}", .{
                account.bucket, o.key_write(&key_buffer),
            }) catch unreachable
        else
            std.fmt.bufPrint(&path_buffer, "/{s}", .{account.bucket}) catch unreachable;
        var address_buffer: [address_size_max]u8 = undefined;
        const address = std.fmt.bufPrint(&address_buffer, "https://{s}{s}{s}{s}", .{
            account.host,
            path,
            if (options.query.len > 0) "?" else "",
            options.query,
        }) catch unreachable;
        var signed: pack_sign.Headers = .{};
        const name = @tagName(method);
        const authorization = signed.sign(account, name, path, options.query, now_ms);
        return worker.caller.call(&.{
            .method = method,
            .address = address,
            .authorization = authorization,
            .headers = &.{
                .{ .name = "x-amz-content-sha256", .value = pack_sign.Headers.content_sha256 },
                .{ .name = "x-amz-date", .value = &signed.date },
            },
            .limits = options.limits,
            .into = options.into,
            .into_refusal = worker.answer_buffer,
        });
    }
};

fn refused(reply: *const pack_call.Reply) Answer {
    assert(reply.status != 200);
    return .{ .cannot_tell = Doubt.init(.refused, reply.status, error_code(reply.body)) };
}

fn unreadable(code: []const u8) Answer {
    return .{ .cannot_tell = Doubt.init(.unreadable, 200, code) };
}

/// `NoSuchKey` of `<Error><Code>NoSuchKey</Code>...`, or nothing. A proxy
/// before the provider may answer with a page of its own.
fn error_code(body: []const u8) []const u8 {
    return element(body, "Code") orelse "";
}

/// What is inside the first element of this name. Nothing that is asked
/// for has an element or an escaped character in it.
fn element(body: []const u8, comptime name: []const u8) ?[]const u8 {
    _, const inside = stdx.cut(body, "<" ++ name ++ ">") orelse return null;
    const text, _ = stdx.cut(inside, "</" ++ name ++ ">") orelse return null;
    return text;
}

/// Reads a provider's list. It is believed only as a whole: every key in
/// order, after the one asked from, and an end that is there.
fn list_read(body: []const u8, request: *const Worker.List) Answer {
    if (!std.mem.endsWith(u8, std.mem.trimRight(u8, body, "\r\n "), "</ListBucketResult>")) {
        return unreadable("ListWithoutEnd");
    }
    const truncated_text = element(body, "IsTruncated") orelse return unreadable("ListNoTruncated");
    const truncated = std.mem.eql(u8, truncated_text, "true");
    if (!truncated and !std.mem.eql(u8, truncated_text, "false")) {
        return unreadable("ListNoTruncated");
    }

    var count: u32 = 0;
    var foreign: u32 = 0;
    var previous = request.after;
    var rest = body;
    while (stdx.cut(rest, "<Key>")) |parts| {
        const key, rest = stdx.cut(parts[1], "</Key>") orelse return unreadable("ListKeyCut");
        const object = Object.key_read(key) orelse {
            foreign += 1;
            continue;
        };
        if (object.kind != request.kind or object.hour() < request.hour) {
            return unreadable("ListNotAsAsked");
        }
        // The hour's end: what follows was not asked for.
        if (object.hour() > request.hour) {
            return .{ .listed = .{ .count = count, .more = false } };
        }
        if (previous) |before| {
            if (!pack_store.less_than({}, before, object)) return unreadable("ListNotInOrder");
        }
        if (count == request.into.len) return unreadable("ListTooLong");
        request.into[count] = object;
        count += 1;
        previous = object;
    }
    // Asked for more, it would answer with the same names for ever.
    if (truncated and count == 0) {
        return unreadable(if (foreign > 0) "ListOnlyForeignKeys" else "ListEmptyWithMore");
    }
    return .{ .listed = .{ .count = count, .more = truncated } };
}
// =====================================================================
// Tests: over the network of this machine, against `bucket_server.zig`.
// A real bucket is asked by `zig build scripts -- pack-bucket`.
// =====================================================================

const testing = std.testing;
const bucket_server = @import("testing/bucket_server.zig");
const BucketServer = bucket_server.BucketServer;

fn test_resolve(_: []const u8, port: u16, found: *pack_call.Addresses) anyerror!void {
    found.push(std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port));
}

/// A provider and a store that knows it.
const TestPair = struct {
    server: BucketServer,
    trusted: std.crypto.Certificate.Bundle,
    store: Cloud,

    /// Unless a test is of the limits: far over the server's, which are
    /// seconds, and which kcov passed on CI by holding a program.
    const held: pack_call.Limits = .{ .attempt_ms = 60_000, .wait_ms = 60_000 };
    const Limits = struct { small: pack_call.Limits = held, file: pack_call.Limits = held };

    fn start(pair: *TestPair, limits: Limits) !void {
        // Another in each run, as the names are.
        try pair.server.start(testing.allocator, testing.random_seed);
        errdefer pair.server.stop();

        pair.trusted = try pair.server.identity.bundle(testing.allocator);
        errdefer pair.trusted.deinit(testing.allocator);

        try pair.store.start(testing.allocator, std.time.milliTimestamp(), .{
            .account = pair.server.account(),
            .small = limits.small,
            .file = limits.file,
            .trusted = pair.trusted,
            .resolve = test_resolve,
        });
    }

    fn stop(pair: *TestPair) void {
        pair.store.stop();
        pair.trusted.deinit(testing.allocator);
        pair.server.stop();
    }

    fn turn(pair: *TestPair) void {
        pair.store.tick(std.time.milliTimestamp());
        std.time.sleep(std.time.ns_per_ms);
    }

    /// One call by itself.
    fn ask(pair: *TestPair, request: pack_store.Request) Answer {
        var call: Call = .{ .request = request };
        pair.store.submit(&call);
        while (call.answer == null) pair.turn(); // Bounded by the store's limits.
        return call.answer.?;
    }

    fn object_new(size: u32) Object {
        return .{
            .kind = .private,
            .time_ms = std.time.milliTimestamp(),
            .random = std.crypto.random.int(u128) | 1,
            .size = size,
            .extension = .jpg,
        };
    }
};

const TestHarness = struct {
    pair: *TestPair,
    store: *Cloud,
    bytes_large: []u8,

    pub fn now_ms(harness: *TestHarness) i64 {
        return harness.store.now_ms;
    }

    pub fn turn(harness: *TestHarness) void {
        harness.pair.turn();
    }

    pub fn random(_: *TestHarness) u128 {
        return std.crypto.random.int(u128) | 1;
    }

    pub fn follow(
        harness: *TestHarness,
        address: []const u8,
        into: []u8,
    ) pack_contract.Followed {
        return harness.store.link_follow(address, into);
    }

    pub fn told(_: *TestHarness, _: *const Call) void {}

    pub const runs_max = pack_contract.runs_max_faulty;
};

test "pack cloud: the contract, against a provider that fails one request in five" {
    const bytes_large = try testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer testing.allocator.free(bytes_large);

    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    try pair.start(.{});
    defer pair.stop();

    var harness: TestHarness = .{
        .pair = pair,
        .store = &pair.store,
        .bytes_large = bytes_large,
    };
    try pack_contract.ContractType(TestHarness).run(&harness);
    // Of a good provider, nothing was refused but the late upload and the
    // two links that were turned to another file.
    const good = pair.server.counted();
    try testing.expectEqual(0, pair.server.objects_count());
    try testing.expectEqual(3, good.forbidden);

    pair.server.faults = stdx.PRNG.ratio(1, 5);
    try pack_contract.ContractType(TestHarness).run(&harness);
    try testing.expect(pair.server.counted().faults > 3);
    // Late or lost, what was made was found again and removed.
    try testing.expectEqual(0, pair.server.objects_count());
}

/// Asks for one of each, and says what the caller was told.
fn test_each(pair: *TestPair, saved: *const Object) [5]Answer {
    var into: [16]u8 = undefined;
    var page: [4]Object = undefined;
    const new = TestPair.object_new(3);
    return .{
        pair.ask(.{ .put = .{ .object = new, .bytes = "new" } }),
        pair.ask(.{ .stat = saved.* }),
        pair.ask(.{ .get = .{ .object = saved.*, .into = &into } }),
        pair.ask(.{ .list = .{
            .kind = saved.kind,
            .hour = saved.hour(),
            .after = null,
            .into = &page,
        } }),
        pair.ask(.{ .delete = new }),
    };
}

test "pack cloud: every way a provider can be silent ends in time" {
    // It measures time, which a tracer takes. CI's other jobs run it.
    if (test_traced()) return error.SkipZigTest;

    const Row = struct {
        manner: bucket_server.Manner,
        failure: ?anyerror = null,
        thread: std.Thread = undefined,

        fn run(row: *@This()) void {
            test_silent(row.manner) catch |err| {
                row.failure = err;
            };
        }
    };
    // Beside each other: each of them is mostly waiting.
    var rows = [_]Row{
        .{ .manner = .silent },          .{ .manner = .handshake_stops },
        .{ .manner = .handshake_drips }, .{ .manner = .no_answer },
        .{ .manner = .headers_stop },    .{ .manner = .body_stops },
        .{ .manner = .body_drips },      .{ .manner = .never_reads },
        .{ .manner = .refuses_early },
    };
    for (&rows) |*row| row.thread = try std.Thread.spawn(.{}, Row.run, .{row});
    for (&rows) |*row| row.thread.join();
    for (&rows) |*row| if (row.failure) |failure| {
        std.debug.print("pack cloud: {s}\n", .{@tagName(row.manner)});
        return failure;
    };
}

/// Whether a tracer runs this program: the coverage run's kcov, which stops
/// its threads at each line met for the first time. Six seconds took ten
/// under it on a workstation and more than eleven in CI, and with four times
/// the limits two runs of four still failed (2026-12-27).
fn test_traced() bool {
    var buffer: [4096]u8 = undefined;
    // Not Linux: no such file, and no kcov.
    const status = std.fs.cwd().readFile("/proc/self/status", &buffer) catch return false;
    const name = "\nTracerPid:\t";
    const at = std.mem.indexOf(u8, status, name) orelse return false;
    return status[at + name.len] != '0';
}

fn test_silent(manner: bucket_server.Manner) !void {
    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    // Room for a handshake of a debug build on a busy machine.
    const short: pack_call.Limits = .{ .attempt_ms = 3_000, .wait_ms = 1_500 };
    try pair.start(.{ .small = short, .file = short });
    defer pair.stop();

    // Where it matters that not all of it is sent, more than the buffers
    // on the way hold.
    const large = manner == .never_reads or manner == .refuses_early;
    const bytes = try testing.allocator.alloc(u8, if (large) pack_store.size_max else 100);
    defer testing.allocator.free(bytes);

    @memset(bytes, 'p');

    // It misbehaves for as long as it is asked: told after two tries.
    pair.server.misbehave(manner, std.math.maxInt(u32));
    const object = TestPair.object_new(@intCast(bytes.len));
    const begun_ms = std.time.milliTimestamp();
    const answer = pair.ask(.{ .put = .{ .object = object, .bytes = bytes } });
    const took_ms = std.time.milliTimestamp() - begun_ms;
    const expected: Doubt.Cause = if (manner == .refuses_early) .cut else .time;
    try testing.expectEqual(expected, answer.cannot_tell.cause);
    try testing.expect(took_ms < 2 * short.attempt_ms + 5_000);
    if (!large) {
        // Which of the two bounds ended it: one wait's, unless the
        // provider lets none grow long.
        const watched = std.mem.eql(u8, answer.cannot_tell.code.const_slice(), "CallTooSlow");
        try testing.expectEqual(manner == .handshake_drips or manner == .body_drips, watched);
    }
    try testing.expectEqual(2, pair.server.counted().connections);

    // And once only: the second try is on a new connection, and saves.
    pair.server.misbehave(manner, 1);
    const small = TestPair.object_new(5);
    const second = pair.ask(.{ .put = .{ .object = small, .bytes = "right" } });
    if (manner == .refuses_early and second == .cannot_tell) {
        // So short a file may be sent whole, and then the refusal is read.
        // It is an answer, and is not asked for again.
        try testing.expectEqual(403, second.cannot_tell.status);
    } else try testing.expectEqual(.saved, second);
}

test "pack cloud: a kept connection that was closed without a word" {
    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    try pair.start(.{});
    defer pair.stop();

    pair.server.misbehave(.closes_after_answer, std.math.maxInt(u32));
    const object = TestPair.object_new(4);
    try testing.expectEqual(.saved, pair.ask(.{ .put = .{ .object = object, .bytes = "kept" } }));
    // More than there are threads, so that each has had its own closed.
    for (0..3 * threads_max) |_| {
        try testing.expectEqual(4, pair.ask(.{ .stat = object }).there);
    }
}

test "pack cloud: answers that are none" {
    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    try pair.start(.{});
    defer pair.stop();

    var saved: [2]Object = undefined;
    for (&saved) |*object| {
        object.* = TestPair.object_new(4);
        const put: pack_store.Request = .{ .put = .{ .object = object.*, .bytes = "here" } };
        try testing.expectEqual(.saved, pair.ask(put));
    }
    std.mem.sort(Object, &saved, {}, pack_store.less_than);
    const gone = "NoSuchBucket";
    const failed = "InternalError";
    const half = "SizeIsNotTheNames";
    const encoded = "DecompressionFailure";
    // What each of `test_each` is told: null for an answer, or the code of
    // its doubt.
    const Row = struct { bucket_server.Oddity, [5]?[]const u8 };
    for ([_]Row{
        .{ .none, @splat(null) },
        .{ .head_without_length, .{ null, "NoLength", null, null, null } },
        .{ .encoded_on_the_way, .{ null, "EncodedOnTheWay", encoded, encoded, null } },
        .{ .size_wrong, .{ null, null, half, "ListWithoutEnd", null } },
        .{ .list_cut, .{ null, null, half, "ListWithoutEnd", null } },
        .{ .list_out_of_order, .{ null, null, null, "ListNotInOrder", null } },
        .{ .page_of_a_proxy, @splat("") },
        .{ .failing, .{ failed, "", failed, failed, failed } },
        // Of a HEAD's 404 nobody can tell which of the two is not there.
        .{ .bucket_gone, .{ gone, null, gone, gone, gone } },
    }) |row| {
        const oddity, const codes = row;
        errdefer std.debug.print("pack cloud: {s}\n", .{@tagName(oddity)});
        pair.server.answer_oddly(oddity);
        for (test_each(pair, &saved[0]), codes) |answer, code| {
            errdefer std.debug.print("pack cloud: told {}\n", .{answer});
            if (code) |expected| {
                try testing.expectEqualStrings(expected, answer.cannot_tell.code.const_slice());
            } else try testing.expect(answer != .cannot_tell);
        }
    }
}

test "pack cloud: who is not the provider, or not to be found" {
    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    try pair.start(.{});
    defer pair.stop();

    const object = TestPair.object_new(4);
    const Cause = Doubt.Cause;
    const other = bucket_server.identity_new();
    var others = try other.bundle(testing.allocator);
    defer others.deinit(testing.allocator);

    const Nowhere = struct {
        fn none(_: []const u8, _: u16, _: *pack_call.Addresses) anyerror!void {}

        fn closed(_: []const u8, _: u16, found: *pack_call.Addresses) anyerror!void {
            // Nothing listens on port 1 of this machine.
            found.push(std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 1));
        }

        fn closed_first(host: []const u8, port: u16, found: *pack_call.Addresses) anyerror!void {
            try closed(host, port, found);
            try test_resolve(host, port, found);
        }
    };
    const Row = struct {
        trusted: std.crypto.Certificate.Bundle,
        resolve: pack_call.Resolve,
        cause: ?Cause,
    };
    for ([_]Row{
        .{ .trusted = others, .resolve = test_resolve, .cause = .certificate },
        .{ .trusted = pair.trusted, .resolve = Nowhere.none, .cause = .lookup },
        .{ .trusted = pair.trusted, .resolve = Nowhere.closed, .cause = .connect },
        .{ .trusted = pair.trusted, .resolve = Nowhere.closed_first, .cause = null },
    }) |row| {
        const store = try testing.allocator.create(Cloud);
        defer testing.allocator.destroy(store);

        try store.start(testing.allocator, std.time.milliTimestamp(), .{
            .account = pair.server.account(),
            .small = TestPair.held,
            .file = TestPair.held,
            .trusted = row.trusted,
            .resolve = row.resolve,
        });
        defer store.stop();

        var call: Call = .{ .request = .{ .stat = object } };
        store.submit(&call);
        while (call.answer == null) {
            store.tick(std.time.milliTimestamp());
            std.time.sleep(std.time.ns_per_ms);
        }
        const answer = call.answer.?;
        if (row.cause) |cause| {
            try testing.expectEqual(cause, answer.cannot_tell.cause);
        } else try testing.expectEqual(.not_there, answer);
    }
}

test "pack cloud: a provider that takes no connection" {
    // How a full queue of a listener looks is each system's own.
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;

    const Full = struct {
        var address: std.net.Address = undefined;

        fn resolve(_: []const u8, _: u16, found: *pack_call.Addresses) anyerror!void {
            found.push(address);
        }
    };
    const local = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
    var listener = try local.listen(.{ .kernel_backlog = 0 });
    defer listener.deinit();

    Full.address = listener.listen_address;
    var waiting: [4]std.posix.socket_t = undefined;
    for (&waiting) |*socket| {
        const kind = std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC | std.posix.SOCK.NONBLOCK;
        socket.* = try std.posix.socket(std.posix.AF.INET, kind, 0);
        const size = Full.address.getOsSockLen();
        std.posix.connect(socket.*, &Full.address.any, size) catch |err| switch (err) {
            error.WouldBlock => {},
            else => return err,
        };
    }
    defer for (&waiting) |socket| std.posix.close(socket);

    const pair = try testing.allocator.create(TestPair);
    defer testing.allocator.destroy(pair);

    // The one wait is the limit here. Of the whole attempt there is enough
    // left when this process is held before it connects.
    try pair.start(.{ .small = .{ .attempt_ms = TestPair.held.attempt_ms, .wait_ms = 100 } });
    defer pair.stop();

    pair.store.lookup.resolve = Full.resolve;
    const doubt = pair.ask(.{ .stat = TestPair.object_new(1) }).cannot_tell;
    try testing.expectEqual(.connect, doubt.cause);
    try testing.expectEqualStrings("ConnectTooSlow", doubt.code.const_slice());
}

test "pack cloud: what is believed of a list" {
    const hour: u32 = 500_000;
    var objects: [4]Object = undefined;
    var keys: [4][]const u8 = undefined;
    var key_buffers: [4][pack_name.key_size_max]u8 = undefined;
    // Two of the hour, one of the next, one public.
    for (&objects, 0..) |*object, index| {
        object.* = .{
            .kind = if (index == 3) .public else .private,
            .time_ms = @as(i64, if (index == 2) hour + 1 else hour) * pack_name.hour_ms,
            .random = index + 1,
            .size = 1,
            .extension = .pdf,
        };
        keys[index] = object.key_write(&key_buffers[index]);
    }
    const Row = struct {
        after: ?Object = null,
        keys: []const []const u8,
        truncated: []const u8 = "false",
        count: u32 = 0,
        more: bool = false,
        code: ?[]const u8 = null,
    };
    for ([_]Row{
        .{ .keys = &.{} },
        .{ .keys = keys[0..2], .count = 2 },
        .{ .keys = keys[0..2], .truncated = "true", .count = 2, .more = true },
        .{ .keys = &.{ "notes.txt", keys[0], "engine-pack/v/x" }, .count = 1 },
        // The next hour's end this one, whatever comes after them.
        .{ .keys = keys[0..3], .truncated = "true", .count = 2 },
        .{ .keys = keys[2..3], .truncated = "true" },
        .{ .after = objects[0], .keys = keys[1..2], .count = 1 },
        .{ .after = objects[0], .keys = keys[0..2], .code = "ListNotInOrder" },
        .{ .keys = &.{ keys[1], keys[0] }, .code = "ListNotInOrder" },
        .{ .keys = &.{ keys[0], keys[0] }, .code = "ListNotInOrder" },
        .{ .keys = keys[3..4], .code = "ListNotAsAsked" },
        .{ .keys = &.{}, .truncated = "true", .code = "ListEmptyWithMore" },
        .{ .keys = &.{"notes.txt"}, .truncated = "true", .code = "ListOnlyForeignKeys" },
        .{ .keys = keys[0..1], .truncated = "maybe", .code = "ListNoTruncated" },
    }) |row| {
        var body_buffer: [2048]u8 = undefined;
        var stream = std.io.fixedBufferStream(&body_buffer);
        const writer = stream.writer();
        try writer.print("<ListBucketResult><IsTruncated>{s}</IsTruncated>", .{row.truncated});
        for (row.keys) |key| try writer.print("<Contents><Key>{s}</Key></Contents>", .{key});
        try writer.writeAll("</ListBucketResult>");
        const body = stream.getWritten();

        var into: [2]Object = undefined;
        const request: Worker.List = .{
            .kind = .private,
            .hour = hour,
            .after = row.after,
            .into = &into,
        };
        const answer = list_read(body, &request);
        if (row.code) |code| {
            try testing.expectEqualStrings(code, answer.cannot_tell.code.const_slice());
        } else {
            try testing.expectEqual(row.count, answer.listed.count);
            try testing.expectEqual(row.more, answer.listed.more);
        }
        // Cut anywhere, it is no list.
        for (0..body.len) |size| {
            try testing.expect(list_read(body[0..size], &request) == .cannot_tell);
        }
    }
    // More than there was room for.
    var into: [1]Object = undefined;
    var buffer: [2048]u8 = undefined;
    const body = try std.fmt.bufPrint(&buffer, "<IsTruncated>false</IsTruncated>" ++
        "<Key>{s}</Key><Key>{s}</Key></ListBucketResult>", .{ keys[0], keys[1] });
    const answer = list_read(body, &.{
        .kind = .private,
        .hour = hour,
        .after = null,
        .into = &into,
    });
    try testing.expectEqualStrings("ListTooLong", answer.cannot_tell.code.const_slice());
}
