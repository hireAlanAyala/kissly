//! Who may upload how much: the counters a pass is asked of
//! (`docs/plans/pack.md`, `server_packs.zig`). A bucket takes whatever a
//! pass lets in and has no limit of its own, so the bound is here.
//!
//! Counted in windows of an hour of the server's ticks, in all and for
//! each visitor. A window begins empty, so in the hour around its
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
//! everybody's. Against somebody who means it there are only the limits in
//! all, which then refuse everybody until the hour ends.
//!
//! It owns no clock and calls nobody. The server gives it its ticks.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const pack_store = @import("pack_store.zig");

/// The bytes whose uploads may begin in one window, by the sizes that were
/// stated. What it bounds: what the store can be made to hold that nobody
/// saved, twice this, for `pack_store.expiry_ms`. Why 1 GiB: 250 photos of
/// 4 MiB, or 64 files of the largest size. An excess: the pass is refused,
/// and says when the window ends.
pub const bytes_max: u64 = 1024 * 1024 * 1024;

/// The same, of one visitor: a quarter of it, 60 photos.
pub const visitor_bytes_max: u64 = 256 * 1024 * 1024;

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
    assert(visitor_bytes_max < bytes_max);
    assert(visitor_bytes_max >= pack_store.size_max);
    assert(visitor_passes_max < passes_max);
    assert(std.math.isPowerOfTwo(places_count));
    // 512 KiB, allocated at the start, for an application that uses pack.
    assert(@sizeOf(Visitor) * places_count == 512 * 1024);
}

/// Whose limit is reached: what a person can be told differs.
pub const Refused = enum { visitor, site };

const Visitor = extern struct {
    /// Zero: a free place. No visitor is zero.
    id: u128 = 0,
    bytes: u64 = 0,
    passes: u32 = 0,
    dones: u32 = 0,
};

pub const Admission = struct {
    places: []Visitor,
    visitors: u32 = 0,
    window: u32 = 0,
    bytes: u64 = 0,
    passes: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) !Admission {
        const places = try gpa.alloc(Visitor, places_count);
        @memset(places, .{});
        return .{ .places = places };
    }

    pub fn deinit(admission: *Admission, gpa: std.mem.Allocator) void {
        gpa.free(admission.places);
        admission.* = undefined;
    }

    /// Count a pass for a file of `size` bytes, or say whose limit refuses
    /// it, with nothing counted.
    pub fn pass(admission: *Admission, tick: u32, visitor: u128, size: u32) ?Refused {
        assert(size <= pack_store.size_max);
        admission.window_check(tick);
        if (admission.passes == passes_max) return .site;
        if (admission.bytes + size > bytes_max) return .site;
        const place = admission.visitor_place(visitor) orelse return .site;
        if (place.passes == visitor_passes_max) return .visitor;
        if (place.bytes + size > visitor_bytes_max) return .visitor;

        place.passes += 1;
        place.bytes += size;
        admission.passes += 1;
        admission.bytes += size;
        assert(place.passes <= admission.passes);
        assert(place.bytes <= admission.bytes);
        return null;
    }

    /// Count a "done" that the store will be asked about.
    pub fn done(admission: *Admission, tick: u32, visitor: u128) ?Refused {
        admission.window_check(tick);
        const place = admission.visitor_place(visitor) orelse return .site;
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
        admission.* = .{ .places = admission.places, .window = window };
    }

    /// The place of `visitor`, taken for it when it has none. Null: every
    /// place that may be taken is.
    fn visitor_place(admission: *Admission, visitor: u128) ?*Visitor {
        assert(visitor != 0);
        assert(admission.visitors <= visitors_max);
        // Drawn at random by the server, and signed: nobody chooses one.
        var index: usize = @truncate(visitor % places_count);
        for (0..places_count) |_| {
            const place = &admission.places[index];
            if (place.id == visitor) return place;
            if (place.id == 0) {
                if (admission.visitors == visitors_max) return null;
                admission.visitors += 1;
                place.* = .{ .id = visitor };
                return place;
            }
            index = (index + 1) % places_count;
        } else unreachable; // Half of the places are free.
    }
};

const testing = std.testing;

test "pack admission: a visitor's limits, and what a refusal does not count" {
    var admission = try Admission.init(testing.allocator);
    defer admission.deinit(testing.allocator);

    const largest = pack_store.size_max;
    for (0..visitor_bytes_max / largest) |_| {
        try testing.expectEqual(null, admission.pass(7, 1, largest));
    }
    try testing.expectEqual(.visitor, admission.pass(7, 1, 1).?);
    // An empty file takes no bytes, and is counted all the same.
    try testing.expectEqual(null, admission.pass(7, 1, 0));
    try testing.expectEqual(visitor_bytes_max, admission.bytes);
    try testing.expectEqual(null, admission.pass(7, 2, 1));

    for (0..visitor_passes_max) |_| try testing.expectEqual(null, admission.pass(7, 3, 0));
    try testing.expectEqual(.visitor, admission.pass(7, 3, 0).?);

    for (0..visitor_dones_max) |_| try testing.expectEqual(null, admission.done(7, 1));
    try testing.expectEqual(.visitor, admission.done(7, 1).?);
    try testing.expectEqual(null, admission.done(7, 2));

    // Another hour, another window.
    try testing.expectEqual(null, admission.pass(window_ticks, 1, largest));
    try testing.expectEqual(null, admission.done(window_ticks, 1));
    try testing.expectEqual(1, admission.passes);
    try testing.expectEqual(1, admission.visitors);
}

test "pack admission: the limits in all" {
    var admission = try Admission.init(testing.allocator);
    defer admission.deinit(testing.allocator);

    const largest = pack_store.size_max;
    for (0..bytes_max / largest) |index| {
        try testing.expectEqual(null, admission.pass(0, 1 + index, largest));
    }
    try testing.expectEqual(.site, admission.pass(0, 5000, 1).?);
    // Of a visitor of its own each.
    for (admission.passes..passes_max) |index| {
        try testing.expectEqual(null, admission.pass(0, 1 + index, 0));
    }
    try testing.expectEqual(.site, admission.pass(0, 1, 0).?);
    try testing.expectEqual(passes_max, admission.visitors);
    // Those who say "done" to a pass of the window before.
    for (passes_max..visitors_max) |index| {
        try testing.expectEqual(null, admission.done(0, 1 + index));
    }
    try testing.expectEqual(.site, admission.done(0, 1 + visitors_max).?);
    try testing.expectEqual(null, admission.done(0, 1));
}

test "pack admission: how long is left" {
    try testing.expectEqual(3600, Admission.window_left_s(0));
    try testing.expectEqual(1, Admission.window_left_s(window_ticks - 1));
    try testing.expectEqual(3600, Admission.window_left_s(window_ticks));
}
