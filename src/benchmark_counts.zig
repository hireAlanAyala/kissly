//! The answers a benchmark's server gave, by action and status: how
//! many, and their bytes together. The server counts them
//! (`Tracer.answer_count` in `trace.zig`) and writes them when asked
//! (the admin socket's `answers_counted`):
//!
//!     answers <action> <status> <get | other | both | none> <count> <bytes>
//!
//! `kissly benchmark` plays the developer's requests again and gives a
//! rate only when the answers were the program's (DESIGN-3, "How a
//! difference is noticed"): what the server counted while the requests
//! were played is held here against what it counted while the program
//! ran (`differ`).
//!
//! The rule for bytes (ruling 4: `ok` with an empty list is not `ok`
//! with 500 rows). The same request on the same rows gives the same
//! page, but for what the page shows of the clock: a time, a date. So an
//! action's answers of one status are taken for the same when their
//! bytes together are within one part in a hundred (`bytes_apart_max`)
//! of what they were. An empty list against a full one is far past it; a
//! time written with one digit more is far within.
//!
//! One writer and one reader, both of this version of Kissly: a line of
//! another shape is a fault of ours, and the file is refused whole.

const std = @import("std");
const assert = std.debug.assert;

/// How far the bytes of an action's answers of one status may be from
/// what they were, as a share, and still be the same answers.
pub const bytes_apart_max = 0.01;

/// The most bytes of the file: a line for each action and status that
/// was answered, of at most 1,000 actions with at most 1,000 statuses
/// between them (`protocol.zig`), each line under 600 bytes (two names
/// of 255, two numbers of 20 digits). A project answers with a few
/// statuses for each action: 16 MiB is room for 26,000 such lines.
pub const file_size_max = 16 * 1024 * 1024;

pub const Method = enum { none, get, other, both };

pub const Count = struct {
    action: []const u8,
    status: []const u8,
    method: Method,
    count: u64,
    bytes: u64,
};

/// Which of the answers are held against each other.
pub const Which = enum {
    /// Those of actions a GET reaches.
    reads,
    /// Those of actions another method reaches.
    writes,
    all,

    fn has(which: Which, method: Method) bool {
        return switch (which) {
            .reads => method == .get,
            .writes => method == .other,
            .all => true,
        };
    }
};

pub const ReadError = error{ CountsDamaged, OutOfMemory };

/// The counts whose file's bytes are `text`, in the file's order.
/// Everything returned is `arena`'s.
pub fn read(arena: std.mem.Allocator, text: []const u8) ReadError![]const Count {
    assert(text.len <= file_size_max);
    var counts: std.ArrayListUnmanaged(Count) = .empty;
    // Bounded by the file.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) {
            if (lines.next() != null) return error.CountsDamaged;
            break;
        }
        var words = std.mem.splitScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.first(), "answers")) return error.CountsDamaged;
        const action = words.next() orelse return error.CountsDamaged;
        const status = words.next() orelse return error.CountsDamaged;
        const method = std.meta.stringToEnum(Method, words.next() orelse "") orelse
            return error.CountsDamaged;
        const count = std.fmt.parseInt(u64, words.next() orelse "", 10) catch
            return error.CountsDamaged;
        const bytes = std.fmt.parseInt(u64, words.next() orelse "", 10) catch
            return error.CountsDamaged;
        if (words.next() != null) return error.CountsDamaged;
        if (action.len == 0 or status.len == 0 or count == 0) return error.CountsDamaged;
        try counts.append(arena, .{
            .action = try arena.dupe(u8, action),
            .status = try arena.dupe(u8, status),
            .method = method,
            .count = count,
            .bytes = bytes,
        });
    }
    return counts.items;
}

/// How many answers of `which` kind `counts` hold.
pub fn total(counts: []const Count, which: Which) u64 {
    var sum: u64 = 0;
    for (counts) |count| {
        if (which.has(count.method)) sum += count.count;
    }
    return sum;
}

/// An action that is reached by a GET and by another method, among
/// `counts`: its answers are neither reads nor writes, so neither can be
/// held against the program's.
pub fn reached_both(counts: []const Count) ?[]const u8 {
    for (counts) |count| {
        if (count.method == .both) return count.action;
    }
    return null;
}

fn find(counts: []const Count, action: []const u8, status: []const u8) ?*const Count {
    for (counts) |*count| {
        if (!std.mem.eql(u8, count.status, status)) continue;
        if (std.mem.eql(u8, count.action, action)) return count;
    }
    return null;
}

/// An action and status whose answers were not the same.
pub const Difference = struct {
    action: []const u8,
    status: []const u8,
    count: u64,
    count_was: u64,
    /// The bytes of one pass, and of what they are held against.
    bytes: u64,
    bytes_was: u64,

    /// The counts are the same and the bytes are not.
    pub fn of_bytes(difference: *const Difference) bool {
        return difference.count == difference.count_was;
    }
};

/// Whether two totals of bytes are the same answers' (the rule at the
/// top of the file).
pub fn bytes_same(now: u64, was: u64) bool {
    const larger: f64 = @floatFromInt(@max(now, was));
    const smaller: f64 = @floatFromInt(@min(now, was));
    return larger - smaller <= larger * bytes_apart_max;
}

/// The first answers of `which` kind, by `was`'s order and then
/// `now`'s, that are not the same in the two: `now` is what the server
/// counted over `passes` whole passes of the requests `was` counts once.
/// Null when every action's answers of every status are as often, and
/// their bytes within the rule (`bytes_apart_max`); `bytes` false leaves
/// the bytes out, for reads played on rows that changed since.
pub fn differ(
    now: []const Count,
    was: []const Count,
    which: Which,
    passes: u64,
    bytes: bool,
) ?Difference {
    assert(passes > 0);
    for ([_][]const Count{ was, now }) |list| {
        for (list) |*one| {
            if (!which.has(one.method)) continue;
            const now_count = find(now, one.action, one.status);
            const was_count = find(was, one.action, one.status);
            const difference: Difference = .{
                .action = one.action,
                .status = one.status,
                .count = if (now_count) |count| count.count else 0,
                .count_was = if (was_count) |count| count.count * passes else 0,
                .bytes = if (now_count) |count| count.bytes / passes else 0,
                .bytes_was = if (was_count) |count| count.bytes else 0,
            };
            if (difference.count != difference.count_was) return difference;
            if (bytes and !bytes_same(difference.bytes, difference.bytes_was)) return difference;
        }
    }
    return null;
}

const testing = std.testing;

fn counted(action: []const u8, status: []const u8, method: Method, count: u64, bytes: u64) Count {
    return .{
        .action = action,
        .status = status,
        .method = method,
        .count = count,
        .bytes = bytes,
    };
}

test "benchmark counts: the file read, and what is no such file" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const counts = try read(arena, "answers create_order ok other 6000 1200000\n" ++
        "answers create_order product_missing other 2 500\n" ++
        "answers list_orders ok get 3000 9000000\n" ++
        "answers payment_failed ok none 6000 0\n");
    try testing.expectEqual(4, counts.len);
    try testing.expectEqualStrings("product_missing", counts[1].status);
    try testing.expectEqual(Method.get, counts[2].method);
    try testing.expectEqual(9_000_000, counts[2].bytes);
    try testing.expectEqual(3000, total(counts, .reads));
    try testing.expectEqual(6002, total(counts, .writes));
    try testing.expectEqual(15002, total(counts, .all));
    try testing.expectEqual(null, reached_both(counts));
    try testing.expectEqual(0, (try read(arena, "")).len);

    for ([_][]const u8{
        "answers a ok get 1\n",
        "answers a ok get 1 2 3\n",
        "answers a ok put 1 2\n",
        "answers a ok get 0 0\n",
        "answers a ok get one 2\n",
        "answer a ok get 1 2\n",
        "answers a ok get 1 2\n\nanswers a ok get 1 2\n",
    }) |text| {
        errdefer std.debug.print("\nread: {s}\n", .{text});
        try testing.expectError(error.CountsDamaged, read(arena, text));
    }
    const both = try read(arena, "answers a ok both 1 2\n");
    try testing.expectEqualStrings("a", reached_both(both).?);
}

test "benchmark counts: the answers that differ, by count and by bytes" {
    const was = [_]Count{
        counted("create_order", "ok", .other, 6000, 600_000),
        counted("list_orders", "ok", .get, 3000, 9_000_000),
        counted("payment_failed", "ok", .none, 6000, 0),
    };
    try testing.expectEqual(null, differ(&was, &was, .all, 1, true));

    // Three whole passes of the reads, and a time on the page.
    const reads = [_]Count{
        counted("list_orders", "ok", .get, 9000, 27_100_000),
    };
    try testing.expectEqual(null, differ(&reads, &was, .reads, 3, true));
    try testing.expect(differ(&reads, &was, .reads, 2, true) != null);
    // The writes were not played: nothing of them is held against it.
    const missing = differ(&reads, &was, .all, 3, true).?;
    try testing.expectEqualStrings("create_order", missing.action);
    try testing.expectEqual(0, missing.count);
    try testing.expectEqual(18000, missing.count_was);

    // An empty list is not the list: the same count, other bytes.
    const empty = [_]Count{
        counted("list_orders", "ok", .get, 3000, 300_000),
    };
    const lighter = differ(&empty, &was, .reads, 1, true).?;
    try testing.expect(lighter.of_bytes());
    try testing.expectEqual(300_000, lighter.bytes);
    try testing.expectEqual(9_000_000, lighter.bytes_was);
    try testing.expectEqual(null, differ(&empty, &was, .reads, 1, false));

    // A status the program never got.
    const other = [_]Count{
        counted("create_order", "ok", .other, 5788, 578_800),
        counted("create_order", "gone", .other, 212, 1),
    };
    const fewer = differ(&other, &was, .writes, 1, true).?;
    try testing.expectEqualStrings("ok", fewer.status);
    try testing.expectEqual(5788, fewer.count);
    const never = differ(&other, &other[0..1].*, .writes, 1, true).?;
    try testing.expectEqualStrings("gone", never.status);
    try testing.expectEqual(0, never.count_was);
}
