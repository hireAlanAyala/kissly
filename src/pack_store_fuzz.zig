//! Packed files' store fuzzer: the simulator's store
//! (`framework/pack_memory.zig`) against what the contract
//! (`framework/pack_store.zig`) lets a caller conclude.
//!
//! The model is a caller that keeps, for each of a few names, only what
//! its answers have proved: the file is there (and which of a few contents
//! it has), it is not there, or it cannot be known. An answer without a
//! doubt proves something, unless a put or a delete whose answer was
//! doubtful may still be under way: then until the last moment it could
//! happen, nothing about that name is sure. Every later answer is held to
//! what was proved. So the model says nothing about how the store works,
//! only what may never be seen:
//!
//! - a name saved twice with nothing deleting it between, or a content
//!   that is another than before, or none that was ever put;
//! - a file that was saved and is not there, or one that is there and
//!   was never put, or was deleted;
//! - a list that lacks a file, holds one too many, or is out of order;
//! - of puts at once on one new name, two winners;
//! - an upload that began after its pass and was saved;
//! - a call that is not answered in the time that bounds it.
//!
//! One name has one call at a time, but for the races. The server dies now
//! and then: its calls are forgotten and happen all the same. At the end
//! the faults stop, everything under way ends, and then every answer must
//! be sure and `stat`, `get` and `list` must say the same.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const pack_memory = @import("framework/pack_memory.zig");
const pack_name = @import("framework/pack_name.zig");
const pack_store = @import("framework/pack_store.zig");
const Object = pack_name.Object;
const Call = pack_store.Call;
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;

const log = std.log.scoped(.fuzz);

const names_max = 12;
const size_max = 64;
const contents_max = 4;
const racers_max = 4;
const hour_ms = pack_name.hour_ms;

const Known = enum { there, absent, unknown };

const Name = struct {
    object: Object,
    known: Known = .absent,
    /// The content it has, when that is known.
    content: ?u8 = null,
    /// The contents ever put under it.
    contents_put: u8 = 0,
    /// Until when a put or a delete with a doubtful answer may still
    /// happen.
    put_until_ms: i64 = 0,
    delete_until_ms: i64 = 0,

    call: ?Call = null,
    call_content: u8 = 0,
    call_begun_ms: i64 = 0,
    /// Whether, when the call began, an earlier put or delete could still
    /// happen.
    put_pending: bool = false,
    delete_pending: bool = false,
    bytes: [size_max]u8 = undefined,

    fn content_write(name: *const Name, content: u8, into: []u8) []u8 {
        const bytes = into[0..name.object.size];
        for (bytes, 0..) |*byte, index| {
            byte.* = @truncate((index +% 1) *% (@as(usize, content) * 2 + 3));
        }
        return bytes;
    }

    /// An answer proved this. Not when an earlier call with a doubtful
    /// answer may have changed it since, or may yet.
    fn learn(name: *Name, known: Known, content: ?u8) void {
        assert(known != .unknown);
        const pending = switch (known) {
            .there => name.delete_pending,
            .absent => name.put_pending,
            .unknown => unreachable,
        };
        if (pending) {
            name.known = .unknown;
            name.content = null;
            return;
        }
        if (name.known != .there or known != .there) name.content = null;
        if (content != null) name.content = content;
        name.known = known;
    }

    /// The call may have happened, or not, or may yet.
    fn doubted(name: *Name, request: *const pack_store.Request, pass_held: bool) void {
        const until_ms = name.call_begun_ms + pack_memory.effect_ms_max;
        switch (request.*) {
            .put => {
                if (!pass_held) return;
                name.put_until_ms = @max(name.put_until_ms, until_ms);
                if (name.known == .absent) name.known = .unknown;
            },
            .delete => {
                name.delete_until_ms = @max(name.delete_until_ms, until_ms);
                if (name.known == .there) name.known = .unknown;
                name.content = null;
            },
            .stat, .get => {},
            .list => unreachable,
        }
    }

    fn content_read(name: *const Name, bytes: []const u8) ?u8 {
        for (0..contents_max) |content| {
            var expected: [size_max]u8 = undefined;
            if (std.mem.eql(u8, bytes, name.content_write(@intCast(content), &expected))) {
                return @intCast(content);
            }
        }
        return null;
    }
};

/// What a run must have seen, so that a run that sees nothing fails.
const Seen = struct {
    saved: u32 = 0,
    exists: u32 = 0,
    there: u32 = 0,
    not_there: u32 = 0,
    deleted: u32 = 0,
    doubts: u32 = 0,
    listed: u32 = 0,
    listed_more: u32 = 0,
    races: u32 = 0,
    races_all_sure: u32 = 0,
    passes_ended: u32 = 0,
    died: u32 = 0,
};

const Fuzzer = struct {
    prng: PRNG,
    store: *pack_memory.Memory,
    now_ms: i64,
    names: [names_max]Name = undefined,
    seen: Seen = .{},

    fn name_new(fuzzer: *Fuzzer) Name {
        const prng = &fuzzer.prng;
        return .{
            .object = .{
                .kind = prng.enum_uniform(pack_name.Kind),
                // A pass that is good, ending soon, or over.
                .time_ms = fuzzer.now_ms - prng.range_inclusive(u32, 0, pack_store.pass_ms * 5 / 4),
                .random = prng.int(u128) | 1,
                .size = prng.range_inclusive(u32, 1, size_max),
                .extension = prng.enum_uniform(pack_name.Extension),
            },
        };
    }

    fn calls_count(fuzzer: *const Fuzzer) u32 {
        var count: u32 = 0;
        for (&fuzzer.names) |*name| count += @intFromBool(name.call != null);
        return count;
    }

    // Time.

    fn time_pass(fuzzer: *Fuzzer, ms: i64) void {
        fuzzer.now_ms += ms;
        fuzzer.store.tick(fuzzer.now_ms);
        for (&fuzzer.names) |*name| {
            const call = if (name.call) |*call| call else continue;
            if (call.answer) |*answer| {
                fuzzer.answer_check(name, call, answer);
                name.call = null;
            } else {
                // Every call is bounded.
                const bound_ms: i64 = if (call.request == .put)
                    pack_memory.slow_put_ms_max
                else
                    pack_memory.slow_ms_max;
                assert(fuzzer.now_ms - name.call_begun_ms <= bound_ms);
            }
        }
    }

    fn calls_end(fuzzer: *Fuzzer) void {
        fuzzer.time_pass(pack_memory.slow_put_ms_max);
        assert(fuzzer.calls_count() == 0);
    }

    // One call on one name.

    fn call_begin(fuzzer: *Fuzzer, name: *Name) void {
        assert(name.call == null);
        if (!fuzzer.store.room()) return;
        const object = name.object;
        const request: pack_store.Request = switch (fuzzer.prng.chances(.{
            .put = 5,
            .stat = 3,
            .get = 3,
            .delete = 1,
        })) {
            .put => put: {
                name.call_content = fuzzer.prng.int_inclusive(u8, contents_max - 1);
                const bytes = name.content_write(name.call_content, &name.bytes);
                break :put .{ .put = .{ .object = object, .bytes = bytes } };
            },
            .stat => .{ .stat = object },
            .get => .{ .get = .{ .object = object, .into = &name.bytes } },
            .delete => .{ .delete = object },
        };
        if (request == .put and pack_store.pass_holds(&object, fuzzer.now_ms)) {
            name.contents_put |= @as(u8, 1) << @intCast(name.call_content);
        }
        name.call = .{ .request = request };
        name.call_begun_ms = fuzzer.now_ms;
        name.put_pending = name.put_until_ms >= fuzzer.now_ms;
        name.delete_pending = name.delete_until_ms >= fuzzer.now_ms;
        fuzzer.store.submit(&name.call.?);
        // The caller's memory is its own again once a put is answered, and
        // the store must not look at it later: `bytes` is used by the next
        // call.
    }

    fn answer_check(
        fuzzer: *Fuzzer,
        name: *Name,
        call: *const Call,
        answer: *const pack_store.Answer,
    ) void {
        const seen = &fuzzer.seen;
        const pass_held = pack_store.pass_holds(&name.object, name.call_begun_ms);
        switch (answer.*) {
            .saved => {
                seen.saved += 1;
                assert(pass_held);
                if (name.known == .there) assert(name.delete_pending);
                name.learn(.there, name.call_content);
            },
            .exists => {
                seen.exists += 1;
                assert(pass_held);
                if (name.known == .absent) assert(name.put_pending);
                name.learn(.there, null);
            },
            .there => |size| {
                seen.there += 1;
                assert(size == name.object.size);
                assert(name.contents_put != 0);
                if (name.known == .absent) assert(name.put_pending);
                var content: ?u8 = null;
                if (call.request == .get) {
                    // Whole, and one that was put.
                    content = name.content_read(name.bytes[0..name.object.size]).?;
                    assert(name.contents_put & (@as(u8, 1) << @intCast(content.?)) != 0);
                    if (name.known == .there and !name.delete_pending) {
                        if (name.content) |known| assert(known == content.?);
                    }
                }
                name.learn(.there, content);
            },
            .not_there => {
                seen.not_there += 1;
                if (name.known == .there) assert(name.delete_pending);
                name.learn(.absent, null);
            },
            .deleted => {
                seen.deleted += 1;
                name.learn(.absent, null);
            },
            .listed => unreachable,
            .cannot_tell => |*doubt| {
                seen.doubts += 1;
                assert((doubt.cause == .pass_ended) == (call.request == .put and !pass_held));
                if (doubt.cause == .pass_ended) seen.passes_ended += 1;
                name.doubted(&call.request, pass_held);
            },
        }
    }

    // Puts at once on one new name.

    fn race(fuzzer: *Fuzzer) void {
        const seen = &fuzzer.seen;
        var name = fuzzer.name_new();
        name.object.time_ms = fuzzer.now_ms;
        var bytes: [racers_max][size_max]u8 = undefined;
        var calls: [racers_max]Call = undefined;
        const count = fuzzer.prng.range_inclusive(u32, 2, racers_max);
        if (fuzzer.calls_count() + count > pack_store.calls_max) return;
        for (calls[0..count], 0..) |*call, index| {
            if (!fuzzer.store.room()) {
                // Those begun name this frame's memory.
                fuzzer.server_dies();
                return;
            }
            call.* = .{ .request = .{ .put = .{
                .object = name.object,
                .bytes = name.content_write(@intCast(index), &bytes[index]),
            } } };
            fuzzer.store.submit(call);
        }
        fuzzer.calls_end();
        seen.races += 1;
        var saved: u32 = 0;
        var exists: u32 = 0;
        var winner: u8 = 0;
        for (calls[0..count], 0..) |*call, index| switch (call.answer.?) {
            .saved => {
                saved += 1;
                winner = @intCast(index);
            },
            .exists => exists += 1,
            .cannot_tell => {},
            else => unreachable,
        };
        assert(saved <= 1);
        if (saved + exists == count) {
            assert(saved == 1);
            seen.races_all_sure += 1;
        }
        // What is kept is the winner's.
        if (saved == 1) {
            const get = fuzzer.ask(.{ .get = .{ .object = name.object, .into = &name.bytes } });
            if (get != .cannot_tell) {
                assert(get.there == name.object.size);
                assert(name.content_read(name.bytes[0..name.object.size]).? == winner);
            }
        }
        // It is in no list of the model's: out of the way.
        name.put_until_ms = fuzzer.now_ms + pack_memory.effect_ms_max;
        for (0..1000) |_| {
            if (fuzzer.now_ms > name.put_until_ms) break;
            fuzzer.time_pass(pack_memory.late_ms_max);
        }
        while (fuzzer.ask(.{ .delete = name.object }) != .deleted) {}
        if (fuzzer.store.has(&name.object)) {
            // A doubtful delete cannot bring it back; nothing may.
            unreachable;
        }
    }

    /// A call that is waited for, with nothing beside it.
    fn ask(fuzzer: *Fuzzer, request: pack_store.Request) pack_store.Answer {
        if (!fuzzer.store.room()) fuzzer.time_pass(pack_memory.effect_ms_max);
        var call: Call = .{ .request = request };
        fuzzer.store.submit(&call);
        fuzzer.calls_end();
        return call.answer.?;
    }

    // Lists.

    /// All of one hour and kind, a page of a random size at a time, with
    /// nothing else asked meanwhile.
    fn list(fuzzer: *Fuzzer) void {
        const prng = &fuzzer.prng;
        const like = &fuzzer.names[prng.index(fuzzer.names)].object;
        const kind = like.kind;
        const hour = like.hour();
        fuzzer.calls_end();
        var known_before: [names_max]Known = undefined;
        for (&known_before, &fuzzer.names) |*known, *name| {
            // What may still change says nothing.
            const pending = name.put_until_ms >= fuzzer.now_ms or
                name.delete_until_ms >= fuzzer.now_ms;
            known.* = if (pending) .unknown else name.known;
        }

        var found: [names_max]bool = @splat(false);
        var after: ?Object = null;
        for (0..names_max + 1) |_| {
            var page_buffer: [4]Object = undefined;
            const page = page_buffer[0..prng.range_inclusive(u32, 1, page_buffer.len)];
            const answer = fuzzer.ask(.{ .list = .{
                .kind = kind,
                .hour = hour,
                .after = after,
                .into = page,
            } });
            if (answer == .cannot_tell) return;
            const listed = answer.listed;
            for (page[0..listed.count]) |object| {
                if (after) |previous| assert(pack_store.less_than({}, previous, object));
                after = object;
                assert(object.kind == kind);
                assert(object.hour() == hour);
                // Of the names there ever were; one that was let go may
                // still be there.
                for (&fuzzer.names, 0..) |*name, index| {
                    if (name.object.equal(&object)) found[index] = true;
                }
            }
            fuzzer.seen.listed += 1;
            if (!listed.more) break;
            assert(listed.count > 0);
            fuzzer.seen.listed_more += 1;
        } else unreachable;

        for (&fuzzer.names, &known_before, &found) |*name, known, is_found| {
            if (name.object.kind != kind or name.object.hour() != hour) {
                assert(!is_found);
                continue;
            }
            switch (known) {
                .there => assert(is_found),
                .absent => assert(!is_found),
                .unknown => {},
            }
        }
    }

    fn server_dies(fuzzer: *Fuzzer) void {
        fuzzer.seen.died += 1;
        fuzzer.store.server_died();
        for (&fuzzer.names) |*name| {
            const call = if (name.call) |*call| call else continue;
            const pass_held = pack_store.pass_holds(&name.object, name.call_begun_ms);
            name.doubted(&call.request, pass_held);
            name.call = null;
        }
    }

    /// Everything has ended: then all is sure, and says the same.
    fn quiet(fuzzer: *Fuzzer) void {
        fuzzer.calls_end();
        fuzzer.store.faults_stop();
        fuzzer.time_pass(pack_memory.effect_ms_max);
        for (&fuzzer.names) |*name| {
            const object = name.object;
            const is_there = fuzzer.store.has(&object);
            switch (name.known) {
                .there => assert(is_there),
                .absent => assert(!is_there),
                .unknown => {},
            }
            const stat = fuzzer.ask(.{ .stat = object });
            assert((stat == .there) == is_there);
            assert((stat == .not_there) == !is_there);
            const get = fuzzer.ask(.{ .get = .{ .object = object, .into = &name.bytes } });
            assert((get == .there) == is_there);
            name.known = if (is_there) .there else .absent;
            name.put_until_ms = 0;
            name.delete_until_ms = 0;
        }
        for (0..names_max) |_| fuzzer.list();
        for (&fuzzer.names) |*name| {
            assert(fuzzer.ask(.{ .delete = name.object }) == .deleted);
            assert(fuzzer.ask(.{ .stat = name.object }) == .not_there);
        }
    }
};

pub fn main(gpa: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse 100_000;
    var prng = PRNG.from_seed(args.seed);
    const now_ms: i64 = 1_798_300_800_000 + @as(i64, prng.range_inclusive(u32, 0, hour_ms));
    var store = try pack_memory.Memory.init(gpa, now_ms, .{
        .seed = prng.int(u64),
        // Names that were let go while a put of theirs was under way stay.
        .objects_max = 4096,
        .object_size_max = size_max,
        .doubt = PRNG.ratio(prng.range_inclusive(u32, 0, 5), 10),
        .slow = PRNG.ratio(prng.range_inclusive(u32, 0, 5), 10),
    });
    defer store.deinit(gpa);

    var fuzzer: Fuzzer = .{ .prng = prng, .store = &store, .now_ms = now_ms };
    for (&fuzzer.names) |*name| name.* = fuzzer.name_new();

    const doubt = store.options.doubt;
    const slow = store.options.slow;
    for (0..events_max) |_| {
        switch (fuzzer.prng.chances(.{
            .call = 40,
            .time = 40,
            .name = 3,
            .race = 1,
            .list = 2,
            .die = 1,
            .quiet = 1,
        })) {
            .call => {
                const name = &fuzzer.names[fuzzer.prng.index(fuzzer.names)];
                if (name.call != null) continue;
                // Most names whose pass is over and that nobody saved are
                // of no more use.
                if (name.known == .absent and name.put_until_ms < fuzzer.now_ms and
                    !pack_store.pass_holds(&name.object, fuzzer.now_ms) and
                    fuzzer.prng.chance(PRNG.ratio(3, 4)))
                {
                    name.* = fuzzer.name_new();
                }
                fuzzer.call_begin(name);
            },
            .time => fuzzer.time_pass(switch (fuzzer.prng.chances(.{
                .none = 5,
                .short = 40,
                .long = 1,
            })) {
                .none => 0,
                .short => fuzzer.prng.range_inclusive(u32, 1, 1000),
                .long => fuzzer.prng.range_inclusive(u32, 1, pack_store.pass_ms),
            }),
            .name => {
                const name = &fuzzer.names[fuzzer.prng.index(fuzzer.names)];
                if (name.call != null) continue;
                // As expiry does, so that the store does not fill.
                _ = fuzzer.ask(.{ .delete = name.object });
                name.* = fuzzer.name_new();
            },
            .race => fuzzer.race(),
            .list => fuzzer.list(),
            .die => fuzzer.server_dies(),
            .quiet => {
                fuzzer.quiet();
                store.options.doubt = doubt;
                store.options.slow = slow;
                for (&fuzzer.names) |*name| name.* = fuzzer.name_new();
            },
        }
    }
    fuzzer.quiet();
    log.info("pack store: {}, {}", .{ fuzzer.seen, store.counts });

    if (events_max < 5_000) return;
    inline for (std.meta.fields(Seen)) |field| {
        const always = comptime !std.mem.eql(u8, field.name, "races_all_sure");
        if (always and doubt.numerator > 0) assert(@field(fuzzer.seen, field.name) > 0);
    }
    assert(store.counts.put_exists > 0);
    if (doubt.numerator > 0) assert(store.counts.saved_late > 0);
    if (doubt.numerator > 0) assert(store.counts.deleted_late > 0);
    if (slow.numerator > 0) assert(store.counts.saved_after_pass > 0);
}
