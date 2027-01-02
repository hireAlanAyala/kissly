//! A whole cut in equal parts, checked as it is read back, and hashed in
//! steps. For bytes that are sent, or made, in several actions and that a
//! handle must read: each is at most what one action can be given.
//!
//! It is plain functions over numbers and bytes, of `std` alone, so another
//! application takes the file as it is. The caller has what it is used with:
//! the sizes, each with its reason, the tables, the queries and the words of
//! a refusal. To use it:
//!
//! - A table of parts, by whom they are from, the whole's name and the part's
//!   number; and a table of wholes.
//! - The action that is given a part holds the length the request says to its
//!   own limit, makes the `Cut`, asks `place_check`, and keeps the part. One
//!   that is there already is not changed.
//! - The action that is asked for the whole reads the parts in the order of
//!   their numbers and takes each from a `Run`, joining or hashing it as it
//!   passes. When the run is whole and the hash is the name, it writes the row
//!   of the whole: that one small write makes it real, and everybody else
//!   reads parts through that row.
//! - A whole longer than one action can be given is hashed in steps: what the
//!   hash has come to is kept (`hash_save`), and the next request goes on from
//!   there (`hash_resume`).
//!
//! What it does not do. It makes no whole readable at once that is longer than
//! one action can be given: whoever reads one of those reads it run by run. It
//! keeps nothing, and removes nothing: parts that no whole ever came of are
//! the caller's to remove. And it does not cut by meaning: between two
//! records, or where no character is in two parts. A file that a person gives
//! goes another way, which has the limits for it: a pack.

const std = @import("std");
const assert = std.debug.assert;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// The one way a whole of so many bytes is cut. Whoever makes one has held
/// `bytes` to a limit of their own before: a request says what it likes, and
/// here a length that no whole has is a mistake of ours.
pub const Cut = struct {
    /// Of the whole.
    bytes: u64,
    /// Of every part but the last.
    part_bytes: u32,

    /// How many parts there are. One at least: an empty whole has one empty
    /// part, so that it is there too. One that ends where a part does has no
    /// empty one after it.
    pub fn count(cut: Cut) u32 {
        assert(cut.part_bytes > 0);
        if (cut.bytes == 0) return 1;
        const parts = std.math.divCeil(u64, cut.bytes, cut.part_bytes) catch unreachable;
        // More than any limit lets in, as is said above.
        assert(parts <= std.math.maxInt(u32));
        return @intCast(parts);
    }

    /// The bytes of one part.
    pub fn size_at(cut: Cut, part: u32) u32 {
        const parts = cut.count();
        assert(part < parts);
        const before = @as(u64, part) * cut.part_bytes;
        const size: u32 = @intCast(@min(cut.bytes - before, cut.part_bytes));
        // Every part but the last is whole, and only an empty whole has an
        // empty one.
        if (part + 1 < parts) assert(size == cut.part_bytes);
        if (size == 0) assert(cut.bytes == 0);
        return size;
    }

    /// One part of `whole`: what its sender sends.
    pub fn at(cut: Cut, whole: []const u8, part: u32) []const u8 {
        assert(whole.len == cut.bytes);
        const size = cut.size_at(part);
        const start: usize = @intCast(@as(u64, part) * cut.part_bytes);
        return whole[start..][0..size];
    }

    /// Whether bytes of this length can be the part of this number. Which
    /// bytes they are, only the hash of the whole says.
    pub fn place_check(cut: Cut, part: u32, len: usize) PlaceError!void {
        if (part >= cut.count()) return error.PartBeyond;
        if (len != cut.size_at(part)) return error.SizeWrong;
    }
};

/// What can be wrong with one part that came from outside.
pub const PlaceError = error{
    /// The whole has no part of that number.
    PartBeyond,
    /// It is not as long as the cut has it.
    SizeWrong,
};

/// Parts as they are read, in the order of their numbers: none is left out,
/// and each is right for its place. Parts that were each right for the length
/// their own request gave need not be: two requests can say two lengths of one
/// whole.
pub const Run = struct {
    cut: Cut,
    /// The part that is to come. After `PartMissing`, the first there is not.
    next: u32,

    /// From `first` on: 0, or where an earlier run ended.
    pub fn from(cut: Cut, first: u32) Run {
        assert(first <= cut.count());
        return .{ .cut = cut, .next = first };
    }

    /// The next part, before its bytes are used.
    pub fn take(run: *Run, part: u32, len: usize) (PlaceError || error{PartMissing})!void {
        // They are read in the order of a key, so none comes twice or late.
        assert(part >= run.next);
        if (part >= run.cut.count()) return error.PartBeyond;
        if (part > run.next) return error.PartMissing;
        try run.cut.place_check(part, len);
        run.next += 1;
    }

    /// Whether every part up to the last was taken.
    pub fn whole(run: *const Run) bool {
        assert(run.next <= run.cut.count());
        return run.next == run.cut.count();
    }

    /// The bytes of every part that was taken, by this run and those before it.
    pub fn bytes(run: *const Run) u64 {
        assert(run.next <= run.cut.count());
        return @min(@as(u64, run.next) * run.cut.part_bytes, run.cut.bytes);
    }
};

/// The most that `hash_save` gives: eight words, and a block not full.
pub const hash_state_bytes_max = 32 + Sha256.block_length - 1;

/// What SHA-256 has come to: its eight words, and the bytes after the last
/// whole block, which it has not taken in yet. A step of whole blocks keeps
/// the words alone.
pub fn hash_save(hasher: *const Sha256, buffer: *[hash_state_bytes_max]u8) []const u8 {
    assert(hasher.total_len > 0);
    assert(hasher.buf_len == hasher.total_len % Sha256.block_length);
    for (hasher.s, 0..) |word, index| {
        std.mem.writeInt(u32, buffer[index * 4 ..][0..4], word, .big);
    }
    const rest = hasher.buf[0..hasher.buf_len];
    for (buffer[32..][0..rest.len], rest) |*to, from| to.* = from;
    return buffer[0 .. 32 + rest.len];
}

/// The hash that `hash_save` was given, which had taken in `bytes` of them.
pub fn hash_resume(state: []const u8, bytes: u64) Sha256 {
    assert(bytes > 0);
    assert(state.len == 32 + bytes % Sha256.block_length);
    var hasher = Sha256.init(.{});
    for (&hasher.s, 0..) |*word, index| {
        word.* = std.mem.readInt(u32, state[index * 4 ..][0..4], .big);
    }
    const rest = state[32..];
    for (hasher.buf[0..rest.len], rest) |*to, from| to.* = from;
    hasher.buf_len = @intCast(rest.len);
    hasher.total_len = bytes;
    return hasher;
}

// =====================================================================
// Tests: each edge by hand
// =====================================================================

const testing = std.testing;

test "parts: how many a whole has, and that their sizes add to it" {
    for ([_]u32{ 1, 64, 12_000 }) |size| {
        const p: u64 = size;
        for ([_][2]u64{
            .{ 0, 1 },     .{ 1, 1 },         .{ p, 1 },         .{ p + 1, 2 },
            .{ 2 * p, 2 }, .{ 2 * p + 1, 3 }, .{ 200 * p, 200 }, .{ 200 * p - p / 2, 200 },
        }) |case| {
            errdefer std.debug.print("{d} bytes in parts of {d}\n", .{ case[0], size });
            const cut: Cut = .{ .bytes = case[0], .part_bytes = size };
            try testing.expectEqual(case[1], cut.count());
            var sum: u64 = 0;
            for (0..cut.count()) |part| sum += cut.size_at(@intCast(part));
            try testing.expectEqual(cut.bytes, sum);
        }
        // One less than a part: nothing at all, in parts of one byte.
        const less: Cut = .{ .bytes = p - 1, .part_bytes = size };
        try testing.expectEqual(1, less.count());
        try testing.expectEqual(size - 1, less.size_at(0));
    }
    try testing.expectEqual(17, (Cut{ .bytes = 200_000, .part_bytes = 12_000 }).count());
    try testing.expectEqual(88, (Cut{ .bytes = 1024 * 1024, .part_bytes = 12_000 }).count());
    // The most parts there can be, of the most bytes one can have.
    const most: Cut = .{
        .bytes = @as(u64, std.math.maxInt(u32)) * std.math.maxInt(u32),
        .part_bytes = std.math.maxInt(u32),
    };
    try testing.expectEqual(std.math.maxInt(u32), most.count());
    try testing.expectEqual(most.part_bytes, most.size_at(most.count() - 1));
}

test "parts: joined, they are the whole" {
    const whole = "the quick brown fox";
    for ([_]usize{ 0, 1, 4, 5, 6, 10, 15, 16, 19 }) |bytes| {
        for ([_]u32{ 1, 5, 19, 20 }) |size| {
            const cut: Cut = .{ .bytes = bytes, .part_bytes = size };
            var joined = std.ArrayList(u8).init(testing.allocator);
            defer joined.deinit();

            for (0..cut.count()) |part| {
                try joined.appendSlice(cut.at(whole[0..bytes], @intCast(part)));
            }
            try testing.expectEqualStrings(whole[0..bytes], joined.items);
        }
    }
    const cut: Cut = .{ .bytes = whole.len, .part_bytes = 5 };
    try testing.expectEqualStrings("the q", cut.at(whole, 0));
    try testing.expectEqualStrings(" fox", cut.at(whole, 3));
    try testing.expectEqualStrings("", (Cut{ .bytes = 0, .part_bytes = 5 }).at("", 0));
}

test "parts: each place takes one length, and there is none after the last" {
    const cut: Cut = .{ .bytes = 24_001, .part_bytes = 12_000 };
    for ([_]struct { part: u32, len: usize, answer: PlaceError!void }{
        .{ .part = 0, .len = 12_000, .answer = {} },
        .{ .part = 1, .len = 12_000, .answer = {} },
        .{ .part = 2, .len = 1, .answer = {} },
        .{ .part = 0, .len = 11_999, .answer = error.SizeWrong },
        .{ .part = 0, .len = 12_001, .answer = error.SizeWrong },
        .{ .part = 0, .len = 0, .answer = error.SizeWrong },
        // One in the middle as long as the last, and the last as the others.
        .{ .part = 1, .len = 1, .answer = error.SizeWrong },
        .{ .part = 2, .len = 12_000, .answer = error.SizeWrong },
        .{ .part = 2, .len = 0, .answer = error.SizeWrong },
        .{ .part = 3, .len = 0, .answer = error.PartBeyond },
        .{ .part = 3, .len = 12_000, .answer = error.PartBeyond },
        .{ .part = std.math.maxInt(u32), .len = 1, .answer = error.PartBeyond },
    }) |case| {
        errdefer std.debug.print("part {d}, {d} bytes\n", .{ case.part, case.len });
        try testing.expectEqual(case.answer, cut.place_check(case.part, case.len));
    }
    const empty: Cut = .{ .bytes = 0, .part_bytes = 12_000 };
    try empty.place_check(0, 0);
    try testing.expectError(error.SizeWrong, empty.place_check(0, 1));
    try testing.expectError(error.PartBeyond, empty.place_check(1, 0));
    // It ends where a part does: there is no empty one after it.
    const even: Cut = .{ .bytes = 24_000, .part_bytes = 12_000 };
    try even.place_check(1, 12_000);
    try testing.expectError(error.PartBeyond, even.place_check(2, 0));
}

test "run: none is left out, and none comes after the last" {
    const cut: Cut = .{ .bytes = 24_001, .part_bytes = 12_000 };
    {
        var run = Run.from(cut, 0);
        for ([_]usize{ 12_000, 12_000, 1 }, 0..) |len, part| {
            try testing.expect(!run.whole());
            try run.take(@intCast(part), len);
        }
        try testing.expect(run.whole());
        try testing.expectError(error.PartBeyond, run.take(3, 0));
        try testing.expect(run.whole());
    }
    // The first is not there.
    var second = Run.from(cut, 0);
    try testing.expectError(error.PartMissing, second.take(1, 12_000));
    try testing.expectEqual(0, second.next);
    // One in the middle is not: that it is so is said before what is wrong
    // with the one after it, and what was refused was not taken.
    var middle = Run.from(cut, 0);
    try middle.take(0, 12_000);
    try testing.expectError(error.PartMissing, middle.take(2, 7));
    try testing.expectEqual(1, middle.next);
    try testing.expectError(error.SizeWrong, middle.take(1, 1));
    try testing.expectEqual(1, middle.next);
    try middle.take(1, 12_000);
    try testing.expect(!middle.whole());

    var one = Run.from(.{ .bytes = 0, .part_bytes = 1 }, 0);
    try testing.expect(!one.whole());
    try one.take(0, 0);
    try testing.expect(one.whole());
}

test "run: it goes on where the last one ended" {
    const cut: Cut = .{ .bytes = 49, .part_bytes = 1 };
    var first: u32 = 0;
    for ([_]u32{ 16, 16, 16, 1 }, 0..) |count, step| {
        var run = Run.from(cut, first);
        try testing.expectEqual(first, run.next);
        for (first..first + count) |part| try run.take(@intCast(part), 1);
        try testing.expectEqual(step == 3, run.whole());
        first = run.next;
        try testing.expectEqual(first, run.bytes());
    }
    try testing.expect(Run.from(cut, 49).whole());
    // The last is shorter.
    const short: Cut = .{ .bytes = 50, .part_bytes = 20 };
    for ([_]u64{ 0, 20, 40, 50 }, 0..) |bytes, part| {
        try testing.expectEqual(bytes, Run.from(short, @intCast(part)).bytes());
    }
    var late = Run.from(cut, 16);
    try testing.expectError(error.PartMissing, late.take(17, 1));
}

test "hash: in steps of parts it is the hash at once" {
    const part_bytes = 12_000;
    const step = 16 * part_bytes;
    const text = try testing.allocator.alloc(u8, 1024 * 1024);
    defer testing.allocator.free(text);

    var random = std.Random.DefaultPrng.init(testing.random_seed);
    random.random().bytes(text);
    // From one step to the six of the longest, and around each end.
    for ([_]usize{
        1,        step - 1, step,         step + 1, 2 * step - 1,
        2 * step, 800_000,  5 * step + 1, text.len,
    }) |bytes| {
        var hasher = Sha256.init(.{});
        var done: usize = 0;
        while (bytes - done > step) {
            hasher.update(text[done..][0..step]);
            done += step;
            // All that is kept of it. A step is of whole blocks.
            var state: [hash_state_bytes_max]u8 = undefined;
            const kept = hash_save(&hasher, &state);
            try testing.expectEqual(32, kept.len);
            hasher = hash_resume(kept, done);
        }
        hasher.update(text[done..bytes]);
        try testing.expectEqual(hash_at_once(text[0..bytes]), hasher.finalResult());
    }
}

test "hash: it goes on from any byte" {
    const text = "the quick brown fox jumps over the lazy dog " ** 8;
    for (1..text.len) |cut| {
        var first = Sha256.init(.{});
        first.update(text[0..cut]);
        var buffer: [hash_state_bytes_max]u8 = undefined;
        const state = hash_save(&first, &buffer);
        try testing.expectEqual(32 + cut % 64, state.len);
        var second = hash_resume(state, cut);
        second.update(text[cut..]);
        try testing.expectEqual(hash_at_once(text), second.finalResult());
    }
}

fn hash_at_once(bytes: []const u8) [Sha256.digest_length]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return digest;
}

// =====================================================================
// Any whole, in any parts, with a fault or none
// =====================================================================

/// A cut without the arithmetic above: a part's bytes are taken off the whole
/// until nothing is left.
const Model = struct {
    sizes: std.ArrayList(u32),

    fn init(arena: std.mem.Allocator, bytes: usize, part_bytes: u32) !Model {
        var sizes = std.ArrayList(u32).init(arena);
        var left = bytes;
        while (left > part_bytes) {
            try sizes.append(part_bytes);
            left -= part_bytes;
        }
        try sizes.append(@intCast(left));
        return .{ .sizes = sizes };
    }

    fn place(model: *const Model, part: u32, len: usize) PlaceError!void {
        if (part >= model.sizes.items.len) return error.PartBeyond;
        if (model.sizes.items[part] != len) return error.SizeWrong;
    }
};

const Sent = struct { part: u32, bytes: []const u8 };

const Fault = enum { none, dropped, short, long, beyond, other };

/// The parts of a whole as they are sent: in any order, some twice, and one
/// of them as the fault has it.
fn parts_sent(
    arena: std.mem.Allocator,
    random: std.Random,
    cut: Cut,
    whole: []const u8,
    fault: Fault,
) ![]const Sent {
    var sent = std.ArrayList(Sent).init(arena);
    for (0..cut.count()) |part| {
        try sent.append(.{ .part = @intCast(part), .bytes = cut.at(whole, @intCast(part)) });
    }
    const at = random.uintAtMost(usize, sent.items.len - 1);
    const one = &sent.items[at];
    switch (fault) {
        .none => {},
        .dropped => _ = sent.orderedRemove(at),
        .short => one.bytes = one.bytes[0..random.uintAtMost(usize, one.bytes.len)],
        .long => {
            const longer = try arena.alloc(u8, one.bytes.len + 1 + random.uintAtMost(usize, 8));
            random.bytes(longer);
            one.bytes = longer;
        },
        .beyond => one.part = cut.count() + random.uintAtMost(u32, 2),
        // Another whole's, as long.
        .other => {
            const other = try arena.dupe(u8, one.bytes);
            if (other.len > 0) other[random.uintAtMost(usize, other.len - 1)] +%= 1;
            one.bytes = other;
        },
    }
    // Room first: the list may not move while it is given one of its own.
    try sent.ensureUnusedCapacity(3);
    for (0..random.uintAtMost(usize, 3)) |_| {
        if (sent.items.len == 0) break;
        sent.appendAssumeCapacity(sent.items[random.uintAtMost(usize, sent.items.len - 1)]);
    }
    random.shuffle(Sent, sent.items);
    return sent.items;
}

/// What is kept of them, in the order of their numbers, as a table has it:
/// one of a number, the first that came. `checked` or not, as when a request
/// says another length of the whole.
fn parts_kept(
    arena: std.mem.Allocator,
    cut: Cut,
    model: *const Model,
    sent: []const Sent,
    checked: bool,
) ![]const Sent {
    var kept = std.ArrayList(Sent).init(arena);
    for (sent) |part| {
        const answer = cut.place_check(part.part, part.bytes.len);
        try testing.expectEqual(model.place(part.part, part.bytes.len), answer);
        if (checked) answer catch continue;
        const there = for (kept.items) |*before| {
            if (before.part == part.part) break true;
        } else false;
        if (!there) try kept.append(part);
    }
    std.mem.sort(Sent, kept.items, {}, struct {
        fn less(_: void, a: Sent, b: Sent) bool {
            return a.part < b.part;
        }
    }.less);
    return kept.items;
}

/// What became of the parts that are kept: joined and hashed, or why not.
const Read = union(enum) { whole: struct { bytes: []const u8, hash: [32]u8 }, refused: anyerror };

/// As a caller reads them, one step an action. Between two nothing is left of
/// the one before but what its rows would hold.
fn parts_read(arena: std.mem.Allocator, cut: Cut, kept: []const Sent, step: u32) !Read {
    var joined = std.ArrayList(u8).init(arena);
    var done: u32 = 0;
    var done_bytes: u64 = 0;
    var state: []const u8 = "";
    while (true) {
        var run = Run.from(cut, done);
        var hasher = if (done == 0) Sha256.init(.{}) else hash_resume(state, done_bytes);
        var taken: u32 = 0;
        for (kept) |*part| {
            if (part.part < done) continue;
            // After the last there is none: a step that ends there looks.
            if (taken == step and !run.whole()) break;
            run.take(part.part, part.bytes.len) catch |err| return .{ .refused = err };
            hasher.update(part.bytes);
            try joined.appendSlice(part.bytes);
            taken += 1;
        }
        if (run.whole()) {
            return .{ .whole = .{ .bytes = joined.items, .hash = hasher.finalResult() } };
        }
        if (taken < step) return .{ .refused = error.PartMissing };
        var buffer: [hash_state_bytes_max]u8 = undefined;
        state = try arena.dupe(u8, hash_save(&hasher, &buffer));
        done_bytes = hasher.total_len;
        done = run.next;
    }
}

/// The same by the model, in one go.
fn parts_read_model(arena: std.mem.Allocator, model: *const Model, kept: []const Sent) !Read {
    var joined = std.ArrayList(u8).init(arena);
    var next: usize = 0;
    for (kept) |*part| {
        model.place(part.part, part.bytes.len) catch |err| {
            const beyond = switch (err) {
                error.PartBeyond => true,
                error.SizeWrong => false,
            };
            if (beyond or part.part == next) return .{ .refused = err };
        };
        if (part.part != next) return .{ .refused = error.PartMissing };
        try joined.appendSlice(part.bytes);
        next += 1;
    }
    if (next < model.sizes.items.len) return .{ .refused = error.PartMissing };
    return .{ .whole = .{ .bytes = joined.items, .hash = hash_at_once(joined.items) } };
}

// A failure names its seed. Again with it, and a longer run with others:
// `zig test parts.zig --test-no-exec -femit-bin=parts`, `./parts --seed=7`.
test "parts: any whole in any parts is read as it was, or refused for what is wrong" {
    const seed = testing.random_seed;
    errdefer std.debug.print("seed {d}\n", .{seed});
    var random_state = std.Random.DefaultPrng.init(seed);
    const random = random_state.random();
    var ends = std.EnumArray(Fault, [2]u32).initFill(.{ 0, 0 });
    for (0..2000) |round| {
        errdefer std.debug.print("whole {d}\n", .{round});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const arena = arena_state.allocator();
        const sizes = [_]u32{ 1, 63, 64, 65, 1_000, 12_000 };
        const part_bytes = sizes[random.uintAtMost(usize, sizes.len - 1)];
        const step = 1 + random.uintAtMost(u32, 7);
        const bytes_max = @min(3 * step * part_bytes, 50_000);
        const whole = try arena.alloc(u8, random.uintAtMost(usize, bytes_max));
        random.bytes(whole);
        const cut: Cut = .{ .bytes = whole.len, .part_bytes = part_bytes };
        const model = try Model.init(arena, whole.len, part_bytes);
        const fault = random.enumValue(Fault);
        const checked = random.boolean();
        const sent = try parts_sent(arena, random, cut, whole, fault);
        const kept = try parts_kept(arena, cut, &model, sent, checked);
        const read = try parts_read(arena, cut, kept, step);
        try testing.expectEqualDeep(try parts_read_model(arena, &model, kept), read);
        switch (read) {
            .whole => |*read_whole| {
                // No other bytes ever have the whole's name.
                const same = std.mem.eql(u8, whole, read_whole.bytes);
                const hash = hash_at_once(whole);
                try testing.expectEqual(same, std.mem.eql(u8, &hash, &read_whole.hash));
                if (fault == .none) try testing.expect(same);
                if (fault == .dropped) return error.PartNotMissed;
                if (fault == .long) return error.PartNotRefused;
            },
            .refused => try testing.expect(fault != .none and fault != .other),
        }
        ends.getPtr(fault)[@intFromBool(read == .whole)] += 1;
    }
    // Each fault was met, and each end that it can have.
    for (std.enums.values(Fault)) |fault| {
        const whole_is = ends.get(fault)[1] > 0;
        const refused_is = ends.get(fault)[0] > 0;
        try testing.expectEqual(fault == .none or fault == .other or fault == .short, whole_is);
        try testing.expectEqual(fault != .none and fault != .other, refused_is);
    }
}
