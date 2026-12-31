//! What one round of `kissly benchmark` measured: the file its server
//! wrote, a line for each request it answered (`Tracer.request_stop` in
//! `trace.zig`, asked for with the admin socket's `requests_trace`), read
//! into the round's figures by action.
//!
//!     request <start> <duration> <queries> <visitor> <action> <status>
//!
//! One writer and one reader, both of this version of Kissly: the earlier
//! commit's application is built with today's too. So a line that is not
//! of this shape is a fault of ours, and the file is refused whole.
//!
//! A request's time is the server's own: from the moment it took the
//! request up to its answer written. The way to the program and back is
//! not in it, nor the wait for a free place.
//!
//! That time holds the wait behind another request: a project's handlers
//! run in one process, one request at a time. So a request's time is its
//! action's own only when no other request was with the server while it
//! was (`alone`), which the lines say: each has its start and how long it
//! took. An action's times are of its requests that were alone, when a
//! round had `alone_min` of them; else they are of all of them, and the
//! action says so (`waited`), and no verdict names it
//! (`benchmark_verdict.zig`). A program that sends one request after the
//! other has every request alone.

const std = @import("std");
const assert = std.debug.assert;

/// The most bytes of the file, which the server is told (`requests_trace`):
/// 256 MiB, about 4 million requests of a short action's name. A round
/// that sends more is timed by the requests before the file was full, and
/// the table says so (`Round.full`). The bound is of the disk: two
/// versions' files are never there at once, and each is deleted when it
/// is read.
pub const file_size_max = 256 * 1024 * 1024;

/// The longest line: the tracer writes one from a buffer of 1 KiB
/// (`trace.trace_span_size_max`).
const line_size_max = 1024;

/// A file within this of its bound is taken for full: the server drops
/// the first line that does not fit, and a line is at most this long.
const full_margin = line_size_max;

/// The fewest bytes of a line: its word, four numbers of one digit, two
/// names of one letter, six spaces and its end.
const line_size_min = "request".len + 4 + 2 + 6 + 1;

/// The most requests of one round that are read: every line of a full
/// file.
pub const requests_max = file_size_max / line_size_min;

/// The fewest requests of an action in a round for a verdict (DESIGN-3:
/// "under 1,000 requests"): the time 99 of 100 stay under is then held
/// by ten requests, and half by five hundred. As many of them had to be
/// alone with the server for its times to be its own.
pub const alone_min = 1000;

pub const StatusCount = struct {
    name: []const u8,
    count: u32,
    /// The bytes of these answers together, which the server counted
    /// (`benchmark_counts.zig`); the round fills it in.
    bytes: u64 = 0,
};

/// One action's requests in one round.
pub const Action = struct {
    name: []const u8,
    count: u32,
    /// How many of them had no other request with the server while they
    /// were with it.
    alone: u32 = 0,
    /// Some were not alone, and too few were for the times to be of
    /// those: the times below hold the wait behind other requests.
    waited: bool = false,
    /// Half of its requests took at most this long, in microseconds: of
    /// those alone, or of all when it `waited`.
    half_us: u32,
    /// 99 of 100 took at most this long: of all of them, alone or not.
    /// A request that took long is the one others come to wait beside,
    /// so the slow end of those alone would leave out the slow ones
    /// (the second attack, A2). It holds waits, so it never makes an
    /// action `SLOWER`: it keeps one from being called the same.
    most_us: u32,
    /// The time of all of them together, alone or not: the mean is what
    /// one request in 200 that takes 26 ms moves, and neither time
    /// above does.
    sum_us: u64 = 0,
    /// Half of its requests spent at most this long in their statements.
    queries_half_us: u32,
    /// By name, in the order of the names.
    statuses: []StatusCount,
};

pub const Round = struct {
    /// By name, in the order of the names.
    actions: []Action,
    requests: u32,
    visitors: u32,
    /// From the first request taken up to the last one answered.
    duration_us: u64,
    /// How long the server had a request with it: where two were with it
    /// at once the time is counted once. Over the requests, it is what a
    /// request costs the server whichever action it was, with no wait
    /// counted twice.
    busy_us: u64,
    /// The file was full: the figures are of the requests before that.
    full: bool,

    pub fn action(round: *const Round, name: []const u8) ?*const Action {
        for (round.actions) |*found| {
            if (std.mem.eql(u8, found.name, name)) return found;
        }
        return null;
    }
};

pub const Line = struct {
    start_us: u64,
    duration_us: u32,
    queries_us: u32,
    visitor: u64,
    action: []const u8,
    status: []const u8,
};

/// One line, without its end. Null when it is not one the tracer writes.
pub fn line_read(line: []const u8) ?Line {
    var words = std.mem.splitScalar(u8, line, ' ');
    if (!std.mem.eql(u8, words.first(), "request")) return null;
    const start = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const duration = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const queries = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const visitor = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const action = words.next() orelse return null;
    const status = words.next() orelse return null;
    if (words.next() != null) return null;
    if (action.len == 0) return null;
    if (status.len == 0) return null;
    // The server's statements ran within the request.
    if (queries > duration) return null;
    return .{
        .start_us = start,
        // Over an hour for one request is none the server gives: it gives
        // up on a request long before. Kept from overflowing, not refused.
        .duration_us = @intCast(@min(duration, std.math.maxInt(u32))),
        .queries_us = @intCast(@min(queries, std.math.maxInt(u32))),
        .visitor = visitor,
        .action = action,
        .status = status,
    };
}

const Collected = struct {
    times: std.ArrayListUnmanaged(u32) = .empty,
    queries: std.ArrayListUnmanaged(u32) = .empty,
    /// Of the requests that were alone.
    alone_times: std.ArrayListUnmanaged(u32) = .empty,
    alone_queries: std.ArrayListUnmanaged(u32) = .empty,
    statuses: std.ArrayListUnmanaged(StatusCount) = .empty,
};

/// One request as it was with the server.
const Taken = struct {
    start_us: u64,
    end_us: u64,
    duration_us: u32,
    queries_us: u32,
    /// Which action, in the order they were first seen.
    action: u32,

    fn before(_: void, a: Taken, b: Taken) bool {
        return a.start_us < b.start_us;
    }
};

/// Put each request that was alone with the server into its action's
/// lists, and return how long the server had any request. Sorts `taken`
/// by start. A request that begins at the microsecond another ends was
/// not with it.
fn alone_collect(
    arena: std.mem.Allocator,
    taken: []Taken,
    collected: []Collected,
) error{OutOfMemory}!u64 {
    std.mem.sort(Taken, taken, {}, Taken.before);
    var busy_us: u64 = 0;
    // The latest end of the requests before this one.
    var reach_us: u64 = 0;
    for (taken, 0..) |request, index| {
        assert(request.end_us >= request.start_us);
        const free_before = request.start_us >= reach_us;
        const free_after = index + 1 == taken.len or
            taken[index + 1].start_us >= request.end_us;
        if (free_before and free_after) {
            const action = &collected[request.action];
            try action.alone_times.append(arena, request.duration_us);
            try action.alone_queries.append(arena, request.queries_us);
        }
        if (request.end_us > reach_us) {
            busy_us += request.end_us - @max(reach_us, request.start_us);
            reach_us = request.end_us;
        }
    }
    return busy_us;
}

pub const ReadError = error{ RequestsDamaged, OutOfMemory };

/// The round whose file's bytes are `text`. Everything it returns is
/// `arena`'s, and nothing points into `text`.
pub fn read(arena: std.mem.Allocator, text: []const u8) ReadError!Round {
    assert(text.len <= file_size_max);
    var actions: std.StringArrayHashMapUnmanaged(Collected) = .empty;
    var visitors: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var all: std.ArrayListUnmanaged(Taken) = .empty;
    var first_us: u64 = std.math.maxInt(u64);
    var last_us: u64 = 0;

    // Bounded: a line takes at least `line_size_min` of at most
    // `file_size_max` bytes.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |text_line| {
        if (text_line.len == 0) {
            // Only after the last line's end.
            if (lines.next() != null) return error.RequestsDamaged;
            break;
        }
        if (text_line.len >= line_size_max) return error.RequestsDamaged;
        const line = line_read(text_line) orelse return error.RequestsDamaged;
        const entry = try actions.getOrPut(arena, line.action);
        if (!entry.found_existing) {
            entry.key_ptr.* = try arena.dupe(u8, line.action);
            entry.value_ptr.* = .{};
        }
        try entry.value_ptr.times.append(arena, line.duration_us);
        try entry.value_ptr.queries.append(arena, line.queries_us);
        try status_count(arena, &entry.value_ptr.statuses, line.status);
        try visitors.put(arena, line.visitor, {});
        try all.append(arena, .{
            .start_us = line.start_us,
            .end_us = line.start_us + line.duration_us,
            .duration_us = line.duration_us,
            .queries_us = line.queries_us,
            .action = @intCast(entry.index),
        });
        first_us = @min(first_us, line.start_us);
        last_us = @max(last_us, line.start_us + line.duration_us);
    }
    assert(all.items.len <= requests_max);
    const busy_us = try alone_collect(arena, all.items, actions.values());

    const found = try arena.alloc(Action, actions.count());
    for (found, actions.keys(), actions.values()) |*action, name, *collected| {
        assert(collected.times.items.len > 0);
        assert(collected.times.items.len == collected.queries.items.len);
        std.mem.sort(StatusCount, collected.statuses.items, {}, status_before);
        const alone = collected.alone_times.items.len;
        assert(alone <= collected.times.items.len);
        assert(alone == collected.alone_queries.items.len);
        const own = alone >= alone_min;
        const times = if (own) collected.alone_times.items else collected.times.items;
        const queries = if (own) collected.alone_queries.items else collected.queries.items;
        action.* = .{
            .name = name,
            .count = @intCast(collected.times.items.len),
            .alone = @intCast(alone),
            .waited = !own and alone < collected.times.items.len,
            .half_us = part_under(times, 50),
            .most_us = part_under(collected.times.items, 99),
            .sum_us = sum_of(collected.times.items),
            .queries_half_us = part_under(queries, 50),
            .statuses = collected.statuses.items,
        };
    }
    std.mem.sort(Action, found, {}, action_before);
    return .{
        .actions = found,
        .requests = @intCast(all.items.len),
        .visitors = visitors.count(),
        .duration_us = if (all.items.len == 0) 0 else last_us - first_us,
        .busy_us = busy_us,
        .full = text.len + full_margin > file_size_max,
    };
}

fn sum_of(times: []const u32) u64 {
    var sum: u64 = 0;
    for (times) |time| sum += time;
    assert(sum <= times.len * @as(u64, std.math.maxInt(u32)));
    return sum;
}

/// Which of `round`'s actions each request was, in the order the server
/// took them up: for giving each request the program sent its action,
/// by its place (`benchmark_round.zig`, `itself`). `text` is the file
/// `round` was read from. Null when two requests were with the server
/// at once: their order there is not the order they were sent in.
pub fn sequence(
    arena: std.mem.Allocator,
    text: []const u8,
    round: *const Round,
) error{OutOfMemory}!?[]const u32 {
    assert(text.len <= file_size_max);
    const all = try arena.alloc(Taken, round.requests);
    var count: u32 = 0;
    // Bounded: as `read`, which read these lines.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |text_line| {
        if (text_line.len == 0) break;
        const line = line_read(text_line).?;
        const index = for (round.actions, 0..) |*action, index| {
            if (std.mem.eql(u8, action.name, line.action)) break index;
        } else unreachable;
        all[count] = .{
            .start_us = line.start_us,
            .end_us = line.start_us + line.duration_us,
            .duration_us = line.duration_us,
            .queries_us = line.queries_us,
            .action = @intCast(index),
        };
        count += 1;
    }
    assert(count == round.requests);
    std.mem.sort(Taken, all, {}, Taken.before);
    const found = try arena.alloc(u32, count);
    var reach_us: u64 = 0;
    for (all, found) |request, *action| {
        if (request.start_us < reach_us) return null;
        reach_us = request.end_us;
        action.* = request.action;
    }
    return found;
}

fn status_count(
    arena: std.mem.Allocator,
    statuses: *std.ArrayListUnmanaged(StatusCount),
    name: []const u8,
) !void {
    // Bounded: an action has at most 64 statuses
    // (`protocol.operation_statuses_max`).
    for (statuses.items) |*status| {
        if (!std.mem.eql(u8, status.name, name)) continue;
        status.count += 1;
        return;
    }
    try statuses.append(arena, .{ .name = try arena.dupe(u8, name), .count = 1 });
}

fn status_before(_: void, a: StatusCount, b: StatusCount) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn action_before(_: void, a: Action, b: Action) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// The value that `percent` of 100 of `values` are at most. Sorts them.
fn part_under(values: []u32, comptime percent: u8) u32 {
    comptime assert(percent > 0);
    comptime assert(percent <= 100);
    assert(values.len > 0);
    std.mem.sort(u32, values, {}, std.sort.asc(u32));
    // The least index with `percent` of 100 at or under it, rounded up.
    const index = (values.len * percent + 99) / 100 - 1;
    assert(index < values.len);
    return values[index];
}

const testing = std.testing;

test "benchmark requests: a round by action, its halves, statuses and visitors" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const text =
        "request 1000 300 100 7 list_orders ok\n" ++
        "request 2000 100 10 7 list_orders ok\n" ++
        "request 2500 900 0 8 create_order insufficient_stock\n" ++
        "request 3000 200 50 9 list_orders not_found\n" ++
        "request 3100 400 399 9 create_order ok\n";
    const round = try read(arena_state.allocator(), text);
    try testing.expectEqual(5, round.requests);
    try testing.expectEqual(3, round.visitors);
    try testing.expectEqual(2500, round.duration_us);
    // 1000 to 1300, 2000 to 2100, and 2500 to 3500 with three at once.
    try testing.expectEqual(1400, round.busy_us);
    try testing.expect(!round.full);
    try testing.expectEqual(2, round.actions.len);

    const orders = round.action("list_orders").?;
    try testing.expectEqual(3, orders.count);
    try testing.expectEqual(2, orders.alone);
    try testing.expect(orders.waited);
    try testing.expectEqual(200, orders.half_us);
    try testing.expectEqual(300, orders.most_us);
    try testing.expectEqual(50, orders.queries_half_us);
    try testing.expectEqual(2, orders.statuses.len);
    try testing.expectEqualStrings("not_found", orders.statuses[0].name);
    try testing.expectEqual(1, orders.statuses[0].count);
    try testing.expectEqualStrings("ok", orders.statuses[1].name);
    try testing.expectEqual(2, orders.statuses[1].count);

    const create = round.action("create_order").?;
    try testing.expectEqualStrings("create_order", round.actions[0].name);
    try testing.expectEqual(0, create.alone);
    try testing.expectEqual(400, create.half_us);
    try testing.expectEqual(900, create.most_us);
    try testing.expectEqual(null, round.action("list"));

    const none = try read(arena_state.allocator(), "");
    try testing.expectEqual(0, none.requests);
    try testing.expectEqual(0, none.actions.len);
    try testing.expectEqual(0, none.duration_us);
}

test "benchmark requests: an action's times are of its requests that were alone" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var text = std.ArrayList(u8).init(arena_state.allocator());
    // `alone_min` requests of `quick` one after the other, 50 each. Then
    // as many that each wait behind a `slow` one that began first: their
    // own work is 50 still, and their time 950.
    var start: u64 = 0;
    for (0..alone_min) |_| {
        try text.writer().print("request {d} 50 10 1 quick ok\n", .{start});
        start += 100;
    }
    for (0..alone_min) |_| {
        try text.writer().print("request {d} 900 10 2 slow ok\n", .{start});
        try text.writer().print("request {d} 950 10 1 quick ok\n", .{start + 10});
        start += 1000;
    }
    const round = try read(arena_state.allocator(), text.items);
    const quick = round.action("quick").?;
    try testing.expectEqual(2 * alone_min, quick.count);
    try testing.expectEqual(alone_min, quick.alone);
    try testing.expect(!quick.waited);
    // Half is of those alone. The slow end and the sum are of all of
    // them: the ones that took long are the ones never alone (A2).
    try testing.expectEqual(50, quick.half_us);
    try testing.expectEqual(950, quick.most_us);
    try testing.expectEqual(alone_min * 50 + alone_min * 950, quick.sum_us);
    try testing.expectEqual(null, try sequence(arena_state.allocator(), text.items, &round));
    // None of `slow` was alone: its times are all it has, and it says so.
    const slow = round.action("slow").?;
    try testing.expectEqual(0, slow.alone);
    try testing.expect(slow.waited);
    try testing.expectEqual(900, slow.half_us);
    try testing.expectEqual(alone_min * 50 + alone_min * 960, round.busy_us);

    // One request after the other: every one alone, and none waited,
    // though they are too few for a verdict.
    const few = try read(arena_state.allocator(), "request 1 5 1 1 a ok\nrequest 6 5 1 1 a ok\n");
    try testing.expectEqual(2, few.action("a").?.alone);
    try testing.expect(!few.action("a").?.waited);

    // Which action each request was, in the order they were taken up:
    // the lines are in the order they were answered in.
    const turns = "request 20 5 1 1 b ok\nrequest 1 5 1 1 a ok\nrequest 6 5 1 1 b ok\n";
    const taken = try read(arena_state.allocator(), turns);
    const order = (try sequence(arena_state.allocator(), turns, &taken)).?;
    try testing.expectEqualSlices(u32, &.{ 0, 1, 1 }, order);
    try testing.expectEqualStrings("b", taken.actions[order[1]].name);
}

test "benchmark requests: 99 of 100, and half, of one to a thousand values" {
    var values: [1000]u32 = undefined;
    for (&values, 0..) |*value, index| value.* = @intCast(1000 - index);
    try testing.expectEqual(500, part_under(&values, 50));
    try testing.expectEqual(990, part_under(&values, 99));
    try testing.expectEqual(1000, part_under(&values, 100));
    try testing.expectEqual(1, part_under(values[0..1], 50));
    try testing.expectEqual(1, part_under(values[0..1], 99));
    try testing.expectEqual(1, part_under(values[0..2], 50));
    try testing.expectEqual(2, part_under(values[0..2], 99));
    try testing.expectEqual(99, part_under(values[0..100], 99));
    try testing.expectEqual(100, part_under(values[0..101], 99));
}

test "benchmark requests: a line that is not the tracer's refuses the file" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const good = "request 1 2 1 7 list_orders ok";
    try testing.expect(line_read(good) != null);
    for ([_][]const u8{
        "",
        "request",
        "request 1 2 1 7 list_orders",
        "request 1 2 1 7 list_orders ok more",
        "request 1 2 3 7 list_orders ok",
        "request -1 2 1 7 list_orders ok",
        "request 1 2 1 seven list_orders ok",
        "request 1 2 1 7  ok",
        "requests 1 2 1 7 list_orders ok",
        " request 1 2 1 7 list_orders ok",
    }) |line| {
        errdefer std.debug.print("taken: `{s}`\n", .{line});
        try testing.expectEqual(null, line_read(line));
    }
    for ([_][]const u8{
        good ++ "\n\n",
        "\n" ++ good ++ "\n",
        good ++ "\n" ++ "request 1 2\n",
        good ++ "\n" ++ "a" ** line_size_max ++ "\n",
    }) |text| {
        errdefer std.debug.print("taken: `{s}`\n", .{text});
        try testing.expectError(error.RequestsDamaged, read(arena_state.allocator(), text));
    }
    // A time past what a number of 32 bits holds is kept at the most.
    const long = line_read("request 1 99999999999 5 7 a ok").?;
    try testing.expectEqual(std.math.maxInt(u32), long.duration_us);
}
