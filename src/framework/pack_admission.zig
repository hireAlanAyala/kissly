//! Who may upload how much: the counters a pass is asked of
//! (`docs/plans/pack.md`, `server_packs.zig`). A bucket takes whatever a
//! pass lets in and has no limit of its own, so the bound is here.
//!
//! Counted in windows of an hour of the server's ticks: in all, for each
//! person, and for everyone who is not signed in together. How many bytes
//! each may add is the site's owner's to say, at the start (`Limits`): it
//! bounds their bill and their disk. A window begins empty, so in the hour around its
//! beginning at most twice a limit is let through: said, and accepted,
//! since what is bounded is a bill and a disk, not a moment.
//!
//! In memory alone: a server that starts again begins an empty window, so
//! in an hour with some starts in it, the limits hold for each start and
//! not for the hour. That is safe, for two reasons. No visitor can start a
//! server again, so nobody gets more by asking for it. And what was let in
//! before is not forgotten: the hour stands in the database
//! (`tiger_web_pack_hours`), and its files that no save named are deleted
//! after `pack_store.expiry_ms` by whichever server runs then. Counting in
//! the database would cost a write for each pass, and an hour of refused
//! uploads after a deploy that went wrong a few times.
//!
//! A visitor is a cookie, and a cookie costs one request: the limits of a
//! visitor keep one page's mistake, or one person, from using up what is
//! everybody's. Somebody who means it takes a new cookie for each file. So
//! those who are not signed in have a part of the site's hour together,
//! of its bytes and of its files alike, and a signed-in person is counted
//! by who they are and not by their cookie. Strangers fill their part and
//! refuse each other; what is above it only signed-in people can use.
//! Where anyone may make an account, accounts cost as little as cookies:
//! who may sign up is the application's rule.
//!
//! It owns no clock and calls nobody. The server gives it its ticks.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const pack_store = @import("pack_store.zig");

/// The bytes whose uploads may begin in one window, by the sizes that were
/// stated: the three numbers a start is given (`--pack-hour-site`,
/// `--pack-hour-person`, `--pack-hour-strangers`). What they bound: what
/// the store can be made to hold that nobody saved, twice the site's, for
/// `pack_store.expiry_ms`. An excess: the pass is refused, and says whose
/// limit it was and when the window ends.
pub const Limits = struct {
    /// Everyone together.
    site_bytes: u64,
    /// One visitor who is not signed in, or one signed-in person.
    person_bytes: u64,
    /// Everyone who is not signed in, together.
    strangers_bytes: u64,

    /// What a start is told to give when it gives none, and what
    /// `--development` takes. Why 1 GiB: 250 photos of 4 MiB, or 64 files
    /// of the largest size. A person a quarter of it, 60 photos. Strangers
    /// half: four of them with new cookies fill it, and as much is left.
    pub const recommended: Limits = .{
        .site_bytes = 1024 * 1024 * 1024,
        .person_bytes = 256 * 1024 * 1024,
        .strangers_bytes = 512 * 1024 * 1024,
    };

    pub const Problem = enum { person_small, strangers_small, strangers_large, site_large };

    /// What a start refuses (`pack_start.hour_limits_read`).
    pub fn problem(limits: *const Limits) ?Problem {
        if (limits.person_bytes < person_bytes_min) return .person_small;
        if (limits.strangers_bytes < limits.person_bytes) return .strangers_small;
        if (limits.strangers_bytes > limits.site_bytes) return .strangers_large;
        if (limits.site_bytes > site_bytes_max) return .site_large;
        return null;
    }

    /// The passes those who are not signed in may be given together: the
    /// part of `passes_max` that their bytes are of the site's, so that
    /// files of no size do not use up what bytes cannot. At least one
    /// person's.
    fn strangers_passes(limits: *const Limits) u32 {
        assert(limits.problem() == null);
        const part = @as(u128, passes_max) * limits.strangers_bytes / limits.site_bytes;
        assert(part <= passes_max);
        return @max(visitor_passes_max, @as(u32, @intCast(part)));
    }
};

/// The least a person may be let add in an hour: one file of the largest
/// size. Less, and a file the site takes could never be added.
pub const person_bytes_min: u64 = pack_store.size_max;

/// The most a site may be let take in an hour. What it bounds: nothing the
/// server holds; the files of an hour are `passes_max` at most, and that
/// many of the largest size are this. More could not be added.
pub const site_bytes_max: u64 = passes_max * @as(u64, pack_store.size_max);

/// The passes given in one window. What it bounds: the files expiry has to
/// go through, however small they are, and the visitors counted here. Why
/// 4,096: more than one a second, and 256 KiB a file at `bytes_max`. An
/// excess is refused as one of bytes is.
pub const passes_max: u32 = 4096;

/// The same, of one visitor: many more files than anyone adds by hand.
pub const visitor_passes_max: u32 = 128;

/// The times one visitor may say "done" in one window: eight for each of
/// its passes, for a store that says "not yet" or "cannot tell" is asked
/// again. What it bounds: the calls to a provider, which are paid for. An
/// excess is refused.
pub const visitor_dones_max: u32 = 8 * visitor_passes_max;

/// The visitors counted in one window: those given a pass in it, and as
/// many that say "done" to a pass of the window before. An excess, which
/// only servers started again and again in one hour can cause, is refused.
pub const visitors_max: u32 = 2 * passes_max;

/// Twice the visitors, so that a search ends after a place or two.
const places_count = 2 * visitors_max;

const window_ticks: u32 = @divExact(60 * 60 * 1000, constants.tick_ms);

comptime {
    assert(site_bytes_max == 64 * 1024 * 1024 * 1024);
    assert(Limits.recommended.problem() == null);
    assert(Limits.recommended.strangers_passes() == passes_max / 2);
    assert(visitor_passes_max < passes_max);
    assert(visitor_passes_max <= std.math.maxInt(u16));
    assert(visitor_dones_max <= std.math.maxInt(u16));
    assert(std.math.isPowerOfTwo(places_count));
    // 512 KiB, allocated at the start, for an application that uses pack.
    assert(@sizeOf(Visitor) * places_count == 512 * 1024);
}

/// Whose limit is reached: what a person can be told differs. `visitor`
/// is one person's, signed in or not; `strangers` is that of everyone who
/// is not signed in, which signing in lifts.
pub const Refused = enum { visitor, strangers, site };

/// Who asks: a signed-in person by the user the cookie names, anyone else
/// by the cookie's visitor.
pub const Who = struct {
    id: u128,
    signed_in: bool,

    pub fn of(visitor: u128, user: u128) Who {
        assert(visitor != 0);
        return if (user != 0)
            .{ .id = user, .signed_in = true }
        else
            .{ .id = visitor, .signed_in = false };
    }
};

const Visitor = extern struct {
    /// Zero: a free place. No visitor is zero, and no user.
    id: u128 = 0,
    bytes: u64 = 0,
    passes: u16 = 0,
    dones: u16 = 0,
    /// 1: `id` is a user's. A user and a visitor of one number are two.
    signed_in: u32 = 0,
};

pub const Admission = struct {
    places: []Visitor,
    limits: Limits,
    visitors: u32 = 0,
    window: u32 = 0,
    bytes: u64 = 0,
    passes: u32 = 0,
    /// Of those who are not signed in: a part of the two above.
    strangers_bytes: u64 = 0,
    strangers_passes: u32 = 0,

    pub fn init(gpa: std.mem.Allocator, limits: Limits) !Admission {
        assert(limits.problem() == null);
        const places = try gpa.alloc(Visitor, places_count);
        @memset(places, .{});
        return .{ .places = places, .limits = limits };
    }

    pub fn deinit(admission: *Admission, gpa: std.mem.Allocator) void {
        gpa.free(admission.places);
        admission.* = undefined;
    }

    /// Count a pass for a file of `size` bytes, or say whose limit refuses
    /// it, with nothing counted and no place taken: a place is taken only
    /// with a pass that is given. Were it taken before, strangers that
    /// their part refuses, a request without a cookie each, would use up
    /// the places, and nobody else could add a file for the hour.
    pub fn pass(admission: *Admission, tick: u32, who: Who, size: u32) ?Refused {
        assert(size <= pack_store.size_max);
        admission.window_check(tick);
        const limits = &admission.limits;
        if (admission.passes == passes_max) return .site;
        if (admission.bytes + size > limits.site_bytes) return .site;
        const place = admission.visitor_find(who);
        const known = place.id != 0;
        if (place.passes == visitor_passes_max) return .visitor;
        if (place.bytes + size > limits.person_bytes) return .visitor;
        if (!who.signed_in) {
            if (admission.strangers_passes == limits.strangers_passes()) return .strangers;
            if (admission.strangers_bytes + size > limits.strangers_bytes) return .strangers;
        }
        if (!known and !admission.visitor_take(place, who)) return .site;

        if (!who.signed_in) {
            admission.strangers_passes += 1;
            admission.strangers_bytes += size;
        }
        place.passes += 1;
        place.bytes += size;
        admission.passes += 1;
        admission.bytes += size;
        assert(place.passes <= admission.passes);
        assert(place.bytes <= admission.bytes);
        assert(admission.strangers_passes <= admission.passes);
        assert(admission.strangers_bytes <= admission.bytes);
        return null;
    }

    /// Count a "done" that the store will be asked about. The server asks
    /// only for a pass it signed for this visitor, so a place taken here
    /// cost a pass that was given.
    pub fn done(admission: *Admission, tick: u32, who: Who) ?Refused {
        admission.window_check(tick);
        const place = admission.visitor_find(who);
        if (place.id == 0 and !admission.visitor_take(place, who)) return .site;
        if (place.dones == visitor_dones_max) return .visitor;
        place.dones += 1;
        return null;
    }

    /// Until the window ends: what a refusal says to wait.
    pub fn window_left_s(tick: u32) u32 {
        const left = window_ticks - tick % window_ticks;
        return std.math.divCeil(u32, left * constants.tick_ms, std.time.ms_per_s) catch unreachable;
    }

    fn window_check(admission: *Admission, tick: u32) void {
        // When the ticks wrap, after 497 days, a window ends early.
        const window = tick / window_ticks;
        if (window == admission.window) return;
        // 512 KiB, once an hour.
        @memset(admission.places, .{});
        admission.* = .{
            .places = admission.places,
            .limits = admission.limits,
            .window = window,
        };
    }

    /// The place of `who`, or the free one that would be theirs (its `id`
    /// zero, and nothing counted in it). Takes nothing.
    fn visitor_find(admission: *Admission, who: Who) *Visitor {
        assert(who.id != 0);
        assert(admission.visitors <= visitors_max);
        // A visitor is drawn at random by the server, and signed: nobody
        // chooses one. A user is the application's number: users that
        // follow each other take places that do, and ones chosen to meet
        // in one place cost a search of `visitors_max` at most.
        const signed_in: u32 = @intFromBool(who.signed_in);
        var index: usize = @truncate(who.id % places_count);
        for (0..places_count) |_| {
            const place = &admission.places[index];
            if (place.id == who.id and place.signed_in == signed_in) return place;
            if (place.id == 0) {
                assert(place.passes == 0);
                assert(place.bytes == 0);
                assert(place.dones == 0);
                return place;
            }
            index = (index + 1) % places_count;
        } else unreachable; // Half of the places are free.
    }

    /// Take the free place `visitor_find` gave for `who`. False: every
    /// place that may be taken is.
    fn visitor_take(admission: *Admission, place: *Visitor, who: Who) bool {
        assert(place.id == 0);
        assert(who.id != 0);
        if (admission.visitors == visitors_max) return false;
        admission.visitors += 1;
        place.* = .{ .id = who.id, .signed_in = @intFromBool(who.signed_in) };
        return true;
    }
};

const testing = std.testing;
const stdx = @import("stdx");

const largest = pack_store.size_max;

fn stranger(id: u128) Who {
    return Who.of(id, 0);
}

fn person(user: u128) Who {
    // Whatever the cookie: a new one gives a signed-in person nothing.
    return Who.of(user + 1_000_000, user);
}

test "pack admission: a visitor's limits, and what a refusal does not count" {
    const limits = Limits.recommended;
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    for (0..limits.person_bytes / largest) |_| {
        try testing.expectEqual(null, admission.pass(7, stranger(1), largest));
    }
    try testing.expectEqual(.visitor, admission.pass(7, stranger(1), 1).?);
    // An empty file takes no bytes, and is counted all the same.
    try testing.expectEqual(null, admission.pass(7, stranger(1), 0));
    try testing.expectEqual(limits.person_bytes, admission.bytes);
    try testing.expectEqual(limits.person_bytes, admission.strangers_bytes);
    try testing.expectEqual(null, admission.pass(7, stranger(2), 1));

    for (0..visitor_passes_max) |_| {
        try testing.expectEqual(null, admission.pass(7, stranger(3), 0));
    }
    try testing.expectEqual(.visitor, admission.pass(7, stranger(3), 0).?);

    for (0..visitor_dones_max) |_| try testing.expectEqual(null, admission.done(7, stranger(1)));
    try testing.expectEqual(.visitor, admission.done(7, stranger(1)).?);
    try testing.expectEqual(null, admission.done(7, stranger(2)));

    // Another hour, another window.
    try testing.expectEqual(null, admission.pass(window_ticks, stranger(1), largest));
    try testing.expectEqual(null, admission.done(window_ticks, stranger(1)));
    try testing.expectEqual(1, admission.passes);
    try testing.expectEqual(1, admission.strangers_passes);
    try testing.expectEqual(largest, admission.strangers_bytes);
    try testing.expectEqual(1, admission.visitors);
    try testing.expectEqual(limits, admission.limits);
}

test "pack admission: the limits in all" {
    // Nobody signs in here: strangers may have all of it.
    const limits: Limits = .{
        .site_bytes = 1024 * 1024 * 1024,
        .person_bytes = 256 * 1024 * 1024,
        .strangers_bytes = 1024 * 1024 * 1024,
    };
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    for (0..limits.site_bytes / largest) |index| {
        try testing.expectEqual(null, admission.pass(0, stranger(1 + index), largest));
    }
    try testing.expectEqual(.site, admission.pass(0, stranger(5000), 1).?);
    try testing.expectEqual(.site, admission.pass(0, person(5000), 1).?);
    // Of a visitor of its own each.
    for (admission.passes..passes_max) |index| {
        try testing.expectEqual(null, admission.pass(0, stranger(1 + index), 0));
    }
    try testing.expectEqual(.site, admission.pass(0, stranger(1), 0).?);
    try testing.expectEqual(.site, admission.pass(0, person(1), 0).?);
    try testing.expectEqual(passes_max, admission.visitors);
    // Those who say "done" to a pass of the window before.
    for (passes_max..visitors_max) |index| {
        try testing.expectEqual(null, admission.done(0, stranger(1 + index)));
    }
    try testing.expectEqual(.site, admission.done(0, stranger(1 + visitors_max)).?);
    try testing.expectEqual(null, admission.done(0, stranger(1)));
}

test "pack admission: strangers fill their part, and a signed-in person still adds" {
    const limits = Limits.recommended;
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    // Each with a new cookie, as somebody who means it.
    for (0..limits.strangers_bytes / largest) |index| {
        try testing.expectEqual(null, admission.pass(0, stranger(1 + index), largest));
    }
    try testing.expectEqual(.strangers, admission.pass(0, stranger(9000), 1).?);
    // Refused, the stranger took no place.
    try testing.expectEqual(limits.strangers_bytes / largest, admission.visitors);
    try testing.expectEqual(limits.strangers_bytes, admission.bytes);
    // No bytes, and a place in the hour all the same.
    try testing.expectEqual(null, admission.pass(0, stranger(9000), 0));
    try testing.expectEqual(1 + limits.strangers_bytes / largest, admission.visitors);

    // What is left is theirs who are signed in, each up to a person's.
    const left = limits.site_bytes - limits.strangers_bytes;
    for (0..left / limits.person_bytes) |user| {
        for (0..limits.person_bytes / largest) |_| {
            try testing.expectEqual(null, admission.pass(0, person(1 + user), largest));
        }
        // The site's is said before a person's own.
        const last = admission.bytes == limits.site_bytes;
        try testing.expectEqual(
            @as(Refused, if (last) .site else .visitor),
            admission.pass(0, person(1 + user), 1).?,
        );
    }
    try testing.expectEqual(limits.site_bytes, admission.bytes);
    try testing.expectEqual(limits.strangers_bytes, admission.strangers_bytes);
    try testing.expectEqual(.site, admission.pass(0, person(77), 1).?);
}

test "pack admission: strangers who are refused take no place" {
    const limits = Limits.recommended;
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    // Strangers fill their part of the bytes, a new cookie each.
    const filling = limits.strangers_bytes / largest;
    for (0..filling) |index| {
        try testing.expectEqual(null, admission.pass(0, stranger(1 + index), largest));
    }
    try testing.expectEqual(filling, admission.visitors);
    // Then many more than there are places, each a request with no cookie.
    for (0..3 * visitors_max) |index| {
        try testing.expectEqual(.strangers, admission.pass(0, stranger(100_000 + index), 1).?);
    }
    try testing.expectEqual(filling, admission.visitors);
    try testing.expectEqual(filling, admission.passes);
    try testing.expectEqual(limits.strangers_bytes, admission.bytes);
    // A signed-in person who has added nothing adds a file, and says so.
    try testing.expectEqual(null, admission.pass(0, person(1), 1000));
    try testing.expectEqual(null, admission.done(0, person(1)));
    try testing.expectEqual(filling + 1, admission.visitors);

    // The same when it is their files that are used up, not their bytes.
    var files = try Admission.init(testing.allocator, limits);
    defer files.deinit(testing.allocator);

    for (0..limits.strangers_passes()) |index| {
        try testing.expectEqual(null, files.pass(0, stranger(1 + index), 0));
    }
    for (0..3 * visitors_max) |index| {
        try testing.expectEqual(.strangers, files.pass(0, stranger(100_000 + index), 0).?);
    }
    try testing.expectEqual(limits.strangers_passes(), files.visitors);
    try testing.expectEqual(null, files.pass(0, person(1), 1000));

    // Every place passes can take leaves the half for those who say
    // "done" to a pass of the window before.
    try testing.expect(files.visitors <= passes_max);
}

test "pack admission: strangers' files of no size do not use up the hour's files" {
    const limits = Limits.recommended;
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    const theirs = limits.strangers_passes();
    try testing.expectEqual(passes_max / 2, theirs);
    for (0..theirs) |index| {
        try testing.expectEqual(null, admission.pass(0, stranger(1 + index), 0));
    }
    try testing.expectEqual(.strangers, admission.pass(0, stranger(1), 0).?);
    try testing.expectEqual(.strangers, admission.pass(0, stranger(99_999), 0).?);
    for (theirs..passes_max) |index| {
        try testing.expectEqual(null, admission.pass(0, person(1 + index), 0));
    }
    try testing.expectEqual(.site, admission.pass(0, person(1), 0).?);

    // The least part: one person's files.
    const least: Limits = .{
        .site_bytes = site_bytes_max,
        .person_bytes = person_bytes_min,
        .strangers_bytes = person_bytes_min,
    };
    try testing.expectEqual(null, least.problem());
    try testing.expectEqual(visitor_passes_max, least.strangers_passes());
    const all: Limits = .{
        .site_bytes = site_bytes_max,
        .person_bytes = person_bytes_min,
        .strangers_bytes = site_bytes_max,
    };
    try testing.expectEqual(passes_max, all.strangers_passes());
}

test "pack admission: a signed-in person is counted by who they are" {
    const limits = Limits.recommended;
    var admission = try Admission.init(testing.allocator, limits);
    defer admission.deinit(testing.allocator);

    // One user, a new cookie for each file: one person's limit.
    for (0..limits.person_bytes / largest) |index| {
        try testing.expectEqual(null, admission.pass(0, Who.of(100 + index, 5), largest));
    }
    try testing.expectEqual(.visitor, admission.pass(0, Who.of(9999, 5), 1).?);
    try testing.expectEqual(1, admission.visitors);
    try testing.expectEqual(0, admission.strangers_bytes);
    // The visitor whose number is the user's is another, and a stranger.
    try testing.expectEqual(null, admission.pass(0, stranger(5), largest));
    try testing.expectEqual(2, admission.visitors);
    try testing.expectEqual(largest, admission.strangers_bytes);
    // Signed out, the cookie is a stranger's of its own.
    try testing.expectEqual(null, admission.pass(0, stranger(100), 1));
    try testing.expectEqual(3, admission.visitors);
}

test "pack admission: what a start refuses" {
    const mib = 1024 * 1024;
    const cases = [_]struct { u64, u64, u64, ?Limits.Problem }{
        .{ 1024 * mib, 256 * mib, 512 * mib, null },
        .{ 16 * mib, 16 * mib, 16 * mib, null },
        .{ 65536 * mib, 16 * mib, 65536 * mib, null },
        .{ 1024 * mib, 16 * mib - 1, 512 * mib, .person_small },
        .{ 1024 * mib, 256 * mib, 256 * mib - 1, .strangers_small },
        .{ 1024 * mib, 256 * mib, 1024 * mib + 1, .strangers_large },
        .{ 65536 * mib + 1, 256 * mib, 512 * mib, .site_large },
        // A site's under a person's: said of the strangers', between them.
        .{ 100 * mib, 256 * mib, 256 * mib, .strangers_large },
    };
    for (cases) |case| {
        const limits: Limits = .{
            .site_bytes = case[0],
            .person_bytes = case[1],
            .strangers_bytes = case[2],
        };
        try testing.expectEqual(case[3], limits.problem());
    }
}

test "pack admission: any passes, against the rules written apart" {
    var prng = stdx.PRNG.from_seed_testing();
    const mib = 1024 * 1024;
    for (0..40) |_| {
        const person_bytes = prng.range_inclusive(u64, 16, 64) * mib;
        const strangers_bytes = person_bytes + prng.range_inclusive(u64, 0, 128) * mib;
        const limits: Limits = .{
            .site_bytes = strangers_bytes + prng.range_inclusive(u64, 0, 256) * mib,
            .person_bytes = person_bytes,
            .strangers_bytes = strangers_bytes,
        };
        var admission = try Admission.init(testing.allocator, limits);
        defer admission.deinit(testing.allocator);

        // Twelve people: a visitor and a user of one number among them.
        const Count = struct { bytes: u64 = 0, passes: u32 = 0 };
        var of_each: [2][6]Count = @splat(@splat(.{}));
        var site: Count = .{};
        var strangers: Count = .{};
        const sizes = [_]u32{ 0, 1, mib, largest - 1, largest };
        const strangers_files = @max(128, 4096 * (strangers_bytes / mib) /
            (limits.site_bytes / mib));
        for (0..3000) |_| {
            const signed_in = prng.boolean();
            const number = prng.int_inclusive(u8, 5);
            const who: Who = if (signed_in)
                Who.of(prng.range_inclusive(u128, 1, 1 << 100), 1 + @as(u128, number))
            else
                Who.of(1 + @as(u128, number), 0);
            const size = sizes[prng.index(&sizes)];
            const one = &of_each[@intFromBool(signed_in)][number];

            const expected: ?Refused = if (site.passes == passes_max)
                .site
            else if (site.bytes + size > limits.site_bytes)
                .site
            else if (one.passes == visitor_passes_max)
                .visitor
            else if (one.bytes + size > limits.person_bytes)
                .visitor
            else if (!signed_in and strangers.passes == strangers_files)
                .strangers
            else if (!signed_in and strangers.bytes + size > limits.strangers_bytes)
                .strangers
            else
                null;
            try testing.expectEqual(expected, admission.pass(0, who, size));
            if (expected == null) {
                for ([_]*Count{ one, &site }) |count| {
                    count.bytes += size;
                    count.passes += 1;
                }
                if (!signed_in) {
                    strangers.bytes += size;
                    strangers.passes += 1;
                }
            }
            try testing.expectEqual(site.bytes, admission.bytes);
            try testing.expectEqual(site.passes, admission.passes);
            try testing.expectEqual(strangers.bytes, admission.strangers_bytes);
            try testing.expectEqual(strangers.passes, admission.strangers_passes);
            // The promise: what strangers took never keeps a signed-in
            // person from what is above their part.
            try testing.expect(strangers.bytes <= limits.strangers_bytes);
        }
    }
}

test "pack admission: how long is left" {
    try testing.expectEqual(3600, Admission.window_left_s(0));
    try testing.expectEqual(1, Admission.window_left_s(window_ticks - 1));
    try testing.expectEqual(3600, Admission.window_left_s(window_ticks));
}
