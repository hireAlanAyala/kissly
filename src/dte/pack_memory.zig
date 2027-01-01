//! A store of packed files in memory, for the simulator and the fuzzers:
//! the contract of `pack_store.zig` at its weakest. TigerBeetle's
//! `testing/storage.zig` is the model.
//!
//! It is seeded, and by default it is slow and unsure, as a provider can
//! be (`docs/internal/decision-pack.md`). A store that behaved like a folder would
//! prove nothing about the cloud. What it does:
//!
//! - Every call takes time, now and then very long.
//! - Any call may end in `cannot_tell`. What it was to do was then done,
//!   or was not, or **is done later**: a file appears, or goes, up to
//!   `late_ms_max` after the answer.
//! - A put that began before its pass ended may take past it. One that
//!   begins after is refused, which the caller is told as `cannot_tell`.
//! - Puts at once on one name: one of them wins, and the others are told
//!   `exists` or nothing.
//! - After `cannot_tell` the caller's memory holds rubbish.
//!
//! What it does not do, for no provider was seen to: lose a file it said
//! it saved, change one, or answer with an old state.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;
const Ratio = PRNG.Ratio;

const auth = @import("auth.zig");
const pack_link = @import("pack_link.zig");
const pack_name = @import("pack_name.zig");
const pack_store = @import("pack_store.zig");
const Object = pack_name.Object;
const Call = pack_store.Call;
const Answer = pack_store.Answer;
const Request = pack_store.Request;

/// The most that are under way at once, those nobody waits for any more
/// with them. An excess: no room.
const operations_max = pack_store.calls_max * 4;

/// The longest a call takes that is not `slow`.
pub const usual_ms_max = 2_000;
/// The longest a slow put takes: longer than a pass is good for, so that
/// some end after it. Other slow calls end by `slow_ms_max`.
pub const slow_put_ms_max = 2 * pack_store.pass_ms;
pub const slow_ms_max = 10_000;
/// The longest after a doubtful answer that its call still does something.
pub const late_ms_max = 20 * 60 * 1000;
/// The longest after `submit` that a call can still do something.
pub const effect_ms_max = slow_put_ms_max + late_ms_max;

pub const Options = struct {
    seed: u64,
    objects_max: u32 = 256,
    object_size_max: u32 = 4096,
    /// Calls that end in `cannot_tell`.
    doubt: Ratio = PRNG.ratio(1, 10),
    /// Calls that are slow.
    slow: Ratio = PRNG.ratio(1, 20),
};

pub const Memory = struct {
    prng: PRNG,
    options: Options,
    now_ms: i64,
    link_key: auth.Key,

    entries: []Entry,
    entries_bytes: []u8,
    operations: [operations_max]Operation,
    operations_bytes: []u8,
    counts: Counts = .{},

    const Entry = struct {
        /// Null: a free place.
        object: ?Object = null,
        /// False for a file that is only there (`put_unread`).
        bytes: bool = true,
    };

    /// What happened, for a fuzzer to ask whether it saw everything.
    pub const Counts = struct {
        /// Saves that came after their caller was told `cannot_tell`.
        saved_late: u32 = 0,
        deleted_late: u32 = 0,
        /// Saves whose pass had ended by then.
        saved_after_pass: u32 = 0,
        /// Puts that found the name taken.
        put_exists: u32 = 0,
    };

    const Operation = struct {
        state: enum { free, pending } = .free,
        /// Null once answered, or when its caller is gone.
        call: ?*Call = null,
        /// The caller's request; a put's bytes are a copy, since they may
        /// be saved after the caller took its memory back.
        request: Request = undefined,
        bytes_size: u32 = 0,
        /// When it does what it was asked to. Null: never, or done.
        effect_ms: ?i64 = null,
        answer_ms: i64 = 0,
        doubt: ?pack_store.Doubt.Cause = null,
        /// What the effect found: the answer, unless there is a doubt.
        outcome: ?Answer = null,
        begun_ms: i64 = 0,
    };

    pub fn init(gpa: std.mem.Allocator, now_ms: i64, options: Options) !Memory {
        assert(options.objects_max > 0);
        assert(options.object_size_max <= pack_store.size_max);
        assert(now_ms > 0);
        const entries = try gpa.alloc(Entry, options.objects_max);
        errdefer gpa.free(entries);

        const entry_size: usize = options.object_size_max;
        const entries_bytes = try gpa.alloc(u8, options.objects_max * entry_size);
        errdefer gpa.free(entries_bytes);

        const operations_bytes = try gpa.alloc(u8, operations_max * entry_size);
        errdefer gpa.free(operations_bytes);

        @memset(entries, .{});
        var prng = PRNG.from_seed(options.seed);
        var secret: [auth.key_length]u8 = undefined;
        prng.fill(&secret);
        return .{
            .prng = prng,
            .options = options,
            .now_ms = now_ms,
            .link_key = auth.Key.init(&secret),
            .entries = entries,
            .entries_bytes = entries_bytes,
            .operations = @splat(.{}),
            .operations_bytes = operations_bytes,
        };
    }

    pub fn deinit(store: *Memory, gpa: std.mem.Allocator) void {
        gpa.free(store.operations_bytes);
        gpa.free(store.entries_bytes);
        gpa.free(store.entries);
        store.* = undefined;
    }

    // The contract.

    pub fn room(store: *const Memory) bool {
        var calls: u32 = 0;
        var free: u32 = 0;
        for (&store.operations) |*operation| {
            if (operation.state == .free) free += 1;
            if (operation.call != null) calls += 1;
        }
        return free > 0 and calls < pack_store.calls_max;
    }

    pub fn submit(store: *Memory, call: *Call) void {
        call.check();
        assert(store.room());
        const index = for (&store.operations, 0..) |*operation, index| {
            if (operation.state == .free) break index;
        } else unreachable;
        const operation = &store.operations[index];
        operation.* = .{
            .state = .pending,
            .call = call,
            .request = call.request,
            .begun_ms = store.now_ms,
        };
        if (call.request == .put) {
            const put = &call.request.put;
            assert(put.bytes.len <= store.options.object_size_max);
            operation.bytes_size = @intCast(put.bytes.len);
            const bytes = store.operation_bytes(index);
            stdx.copy_disjoint(.exact, u8, bytes[0..put.bytes.len], put.bytes);
        }
        store.plan(operation);
    }

    pub fn tick(store: *Memory, now_ms: i64) void {
        assert(now_ms >= store.now_ms);
        // In the order of their times, so that each finds what those
        // before it left. Every operation has at most two.
        for (0..2 * operations_max + 1) |_| {
            const next = store.event_next() orelse break;
            if (next.at_ms > now_ms) break;
            store.now_ms = next.at_ms;
            const operation = &store.operations[next.index];
            if (operation.effect_ms != null and operation.effect_ms.? == next.at_ms) {
                operation.effect_ms = null;
                store.effect(next.index);
            } else {
                store.answer(operation);
            }
            if (operation.call == null and operation.effect_ms == null) {
                operation.* = .{};
            }
        } else unreachable;
        store.now_ms = now_ms;
    }

    pub fn link(
        store: *const Memory,
        object: *const Object,
        download: []const u8,
        buffer: *[pack_store.link_size_max]u8,
    ) []const u8 {
        return pack_link.write(buffer, object, download, store.now_ms, &store.link_key);
    }

    // For the simulator and the tests.

    /// The server died: whoever waited is gone, and what was under way
    /// still happens, or does not, as it would have.
    pub fn server_died(store: *Memory) void {
        for (&store.operations) |*operation| {
            operation.call = null;
            if (operation.effect_ms == null) operation.* = .{};
        }
        assert(store.room());
    }

    /// From now on every call is answered, and soon. What was already
    /// under way is not changed.
    pub fn faults_stop(store: *Memory) void {
        store.options.doubt = Ratio.zero();
        store.options.slow = Ratio.zero();
    }

    /// Whether the file is there at this moment: what no caller can know,
    /// for a test that has to.
    pub fn has(store: *const Memory, object: *const Object) bool {
        return store.entry_find(object) != null;
    }

    /// A file that is there from now on, whole, and whose bytes nobody will
    /// ask for: of any size, so that a test can add one of the largest.
    /// Asking for them is a mistake of the caller's.
    pub fn put_unread(store: *Memory, object: *const Object) void {
        assert(object.size <= pack_store.size_max);
        assert(store.entry_find(object) == null);
        const entry = for (store.entries) |*entry| {
            if (entry.object == null) break entry;
        } else @panic("the memory store is full: give it more objects_max");
        entry.* = .{ .object = object.*, .bytes = false };
    }

    /// The bytes a browser that follows `address` now is sent.
    pub fn link_follow(store: *const Memory, address: []const u8) ?[]const u8 {
        const opened = pack_link.open(address, store.now_ms, &store.link_key) orelse return null;
        const index = store.entry_find(&opened.object) orelse return null;
        assert(store.entries[index].bytes);
        return store.entry_bytes(index)[0..opened.object.size];
    }

    // Inside.

    /// Decides, when a call begins, all that will become of it.
    fn plan(store: *Memory, operation: *Operation) void {
        const now_ms = store.now_ms;
        const is_put = operation.request == .put;
        const slow = store.prng.chance(store.options.slow);
        const duration_ms = store.prng.range_inclusive(u32, 1, if (!slow)
            usual_ms_max
        else if (is_put)
            slow_put_ms_max
        else
            slow_ms_max);
        operation.answer_ms = now_ms + duration_ms;

        if (is_put and !pack_store.pass_holds(&operation.request.put.object, now_ms)) {
            operation.doubt = .pass_ended;
            return;
        }
        const before_ms = now_ms + store.prng.range_inclusive(u32, 0, duration_ms);
        if (!store.prng.chance(store.options.doubt)) {
            operation.effect_ms = before_ms;
            return;
        }
        operation.doubt = .simulated;
        switch (store.prng.enum_uniform(enum { done, never, later })) {
            .done => operation.effect_ms = before_ms,
            .never => {},
            .later => operation.effect_ms = operation.answer_ms +
                store.prng.range_inclusive(u32, 1, late_ms_max),
        }
    }

    fn event_next(store: *const Memory) ?struct { index: usize, at_ms: i64 } {
        var index_next: ?usize = null;
        var at_ms: i64 = std.math.maxInt(i64);
        for (&store.operations, 0..) |*operation, index| {
            if (operation.state == .free) continue;
            // The effect first when both are at one time.
            const times = [_]?i64{
                operation.effect_ms,
                if (operation.call != null) operation.answer_ms else null,
            };
            for (times) |time| {
                if (time) |time_ms| {
                    if (time_ms < at_ms) {
                        at_ms = time_ms;
                        index_next = index;
                    }
                }
            }
        }
        return if (index_next) |index| .{ .index = index, .at_ms = at_ms } else null;
    }

    fn effect(store: *Memory, index: usize) void {
        const operation = &store.operations[index];
        assert(operation.outcome == null);
        const late = operation.call == null;
        switch (operation.request) {
            .put => |*put| {
                if (store.entry_find(&put.object) != null) {
                    store.counts.put_exists += 1;
                    operation.outcome = .exists;
                } else {
                    store.entry_add(&put.object, store.operation_bytes(index));
                    if (late) store.counts.saved_late += 1;
                    if (!pack_store.pass_holds(&put.object, store.now_ms)) {
                        store.counts.saved_after_pass += 1;
                    }
                    operation.outcome = .saved;
                }
            },
            .delete => |*object| {
                if (store.entry_find(object)) |entry| {
                    store.entries[entry] = .{};
                    if (late) store.counts.deleted_late += 1;
                }
                operation.outcome = .deleted;
            },
            // Nobody to read for.
            .stat, .get, .list => if (!late) store.effect_read(operation),
        }
    }

    fn effect_read(store: *Memory, operation: *Operation) void {
        switch (operation.request) {
            .stat => |*object| operation.outcome = if (store.entry_find(object) != null)
                .{ .there = object.size }
            else
                .not_there,
            .get => |*get| if (store.entry_find(&get.object)) |entry| {
                assert(store.entries[entry].bytes);
                const size = get.object.size;
                const bytes = store.entry_bytes(entry)[0..size];
                stdx.copy_disjoint(.exact, u8, get.into[0..size], bytes);
                operation.outcome = .{ .there = size };
            } else {
                operation.outcome = .not_there;
            },
            .list => |*list| {
                var count: u32 = 0;
                var more = false;
                for (store.entries) |*entry| {
                    const object = entry.object orelse continue;
                    if (object.kind != list.kind) continue;
                    if (object.hour() != list.hour) continue;
                    if (list.after) |after| {
                        if (!pack_store.less_than({}, after, object)) continue;
                    }
                    more = !list_insert(list.into, &count, object) or more;
                }
                operation.outcome = .{ .listed = .{ .count = count, .more = more } };
            },
            .put, .delete => unreachable,
        }
    }

    fn answer(store: *Memory, operation: *Operation) void {
        const call = operation.call.?;
        operation.call = null;
        const cause = operation.doubt orelse {
            call.answered(operation.outcome.?);
            return;
        };
        switch (call.request) {
            .get => |*get| store.prng.fill(get.into),
            .list => |*list| @memset(list.into, .{
                .kind = list.kind,
                .time_ms = 1,
                .random = 0xdead,
                .size = 0,
                .extension = .txt,
            }),
            .put, .stat, .delete => {},
        }
        call.answered(.{ .cannot_tell = pack_store.Doubt.init(cause, 0, "") });
    }

    fn operation_bytes(store: *Memory, index: usize) []u8 {
        const size: usize = store.options.object_size_max;
        return store.operations_bytes[index * size ..][0..size];
    }

    fn entry_bytes(store: *const Memory, index: usize) []u8 {
        const size: usize = store.options.object_size_max;
        return store.entries_bytes[index * size ..][0..size];
    }

    fn entry_find(store: *const Memory, object: *const Object) ?usize {
        for (store.entries, 0..) |*entry, index| {
            const other = entry.object orelse continue;
            if (other.equal(object)) return index;
        }
        return null;
    }

    fn entry_add(store: *Memory, object: *const Object, bytes: []const u8) void {
        assert(store.entry_find(object) == null);
        const index = for (store.entries, 0..) |*entry, index| {
            if (entry.object == null) break index;
        } else @panic("the memory store is full: give it more objects_max");
        store.entries[index] = .{ .object = object.* };
        const target = store.entry_bytes(index);
        stdx.copy_disjoint(.exact, u8, target[0..object.size], bytes[0..object.size]);
    }
};

/// Puts `object` in its place among the first `count` of `into`, which are
/// sorted, and lets the last go when there is no room. False: one did not
/// fit.
pub fn list_insert(into: []Object, count: *u32, object: Object) bool {
    assert(into.len > 0);
    assert(count.* <= into.len);
    var place: u32 = count.*;
    while (place > 0 and pack_store.less_than({}, object, into[place - 1])) place -= 1;
    const fits = count.* < into.len;
    if (place == into.len) return false;
    if (fits) count.* += 1;
    var index: u32 = count.* - 1;
    while (index > place) : (index -= 1) into[index] = into[index - 1];
    into[place] = object;
    return fits;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const pack_contract = @import("pack_contract.zig");

const TestHarness = struct {
    store: *Memory,
    prng: PRNG,
    bytes_large: []u8,

    pub fn now_ms(harness: *TestHarness) i64 {
        return harness.store.now_ms;
    }

    pub fn turn(harness: *TestHarness) void {
        harness.store.tick(harness.store.now_ms + 1000);
    }

    pub fn random(harness: *TestHarness) u128 {
        return harness.prng.int(u128) | 1;
    }

    pub fn follow(
        harness: *TestHarness,
        address: []const u8,
        into: []u8,
    ) pack_contract.Followed {
        const bytes = harness.store.link_follow(address) orelse return .refused;
        stdx.copy_disjoint(.exact, u8, into[0..bytes.len], bytes);
        return .{ .bytes = into[0..bytes.len] };
    }

    pub fn told(_: *TestHarness, _: *const Call) void {}

    pub const runs_max = pack_contract.runs_max_faulty;
};

test "pack memory: a file that is only there is told, listed and deleted as any" {
    var store = try Memory.init(testing.allocator, 1_798_300_800_123, .{
        .seed = 1,
        .objects_max = 2,
        .object_size_max = 1,
    });
    defer store.deinit(testing.allocator);

    store.faults_stop();
    const object: Object = .{
        .kind = .private,
        .time_ms = store.now_ms,
        .random = 7,
        .size = pack_store.size_max,
        .extension = .pdf,
    };
    store.put_unread(&object);
    try testing.expect(store.has(&object));

    var listed: [2]Object = undefined;
    const requests = [_]Request{
        .{ .stat = object },
        .{ .list = .{ .kind = .private, .hour = object.hour(), .after = null, .into = &listed } },
        .{ .delete = object },
        .{ .stat = object },
    };
    const answers = [_]Answer{
        .{ .there = object.size },
        .{ .listed = .{ .count = 1, .more = false } },
        .deleted,
        .not_there,
    };
    for (requests, answers) |request, answer| {
        var call: Call = .{ .request = request };
        store.submit(&call);
        store.tick(store.now_ms + usual_ms_max);
        try testing.expectEqual(answer, call.answer.?);
    }
    try testing.expect(listed[0].equal(&object));
    try testing.expect(!store.has(&object));
}

test "pack memory: the contract, unsure and slow, and without a fault" {
    var bytes_large: [4096]u8 = undefined;
    var prng = PRNG.from_seed_testing();
    for (0..20) |round| {
        var store = try Memory.init(testing.allocator, 1_798_300_800_123, .{
            .seed = prng.int(u64),
            .objects_max = 1024,
        });
        defer store.deinit(testing.allocator);

        if (round % 4 == 0) store.faults_stop();
        var harness: TestHarness = .{
            .store = &store,
            .prng = PRNG.from_seed(prng.int(u64)),
            .bytes_large = &bytes_large,
        };
        try pack_contract.ContractType(TestHarness).run(&harness);
        // Nothing of its own is left once nothing is under way.
        store.tick(store.now_ms + effect_ms_max);
        if (round % 4 == 0) {
            for (store.entries) |*entry| try testing.expectEqual(null, entry.object);
        }
    }
}
