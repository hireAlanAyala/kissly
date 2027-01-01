//! Whether a running server takes saves: a server that cannot keep its
//! word stops giving it (`docs/internal/decision-database.md`). A pure state
//! machine: no IO, no clock, no text. The server tells it what the disk
//! and the clock are once a second and what a save that failed met, and
//! asks it before each save whether to try (`server_saves.zig`).
//! Unit-tested here against a model, without a server.
//!
//! Reads go on whatever it says, and a request that is refused is told
//! that nothing was changed.
//!
//! Saves are refused for one of three reasons, and taken again by
//! themselves when it is over, with no restart:
//!
//! - **The disk.** Under `disk.free_min` free, until `disk.free_resume`
//!   are. Or a save found no room though the system says there is some (a
//!   quota, a limit of the database's own): then nobody but a save can
//!   tell when there is room again, so one is tried after a wait, which
//!   doubles up to `retry_seconds_max` as long as they fail.
//! - **The clock.** The last save is more than `clock_ahead_max_ms` ahead
//!   of it, until it is not.
//! - **A lock.** Another program held the database's lock for as long as a
//!   save waits (`Storage.busy_timeout_ms`), until it lets go. The whole
//!   site stands behind each wait, so only the first save waits: the
//!   server asks for the lock on its tick, waiting for nothing.

const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const disk = @import("disk.zig");

/// How far the last save's time may be ahead of the clock. What it bounds:
/// how wrong a clock can be with nobody told. A save's time never goes
/// back (`StateMachine.mutation_issue`), so while the clock is behind the
/// last one every save has a wrong time, and all of them the same one. Why
/// an hour: a clock that is set right over the network moves by seconds,
/// and one read in the wrong time zone, or left by an empty battery, by an
/// hour or more. What is over it: saves are refused until the clock is
/// set, or a person says that it is right (`start --clock-is-right`). Who
/// checks: `Saves.look`, once a second.
pub const clock_ahead_max_ms = std.time.ms_per_hour;

/// The longest wait before a save is tried on a disk that has room and
/// refuses it. What it bounds: how long saves are refused after somebody
/// made room, since nothing else says that they did. Why a minute: it is
/// what somebody waits who looks, and one failed save a minute costs
/// nothing.
pub const retry_seconds_max = 60;

/// How often the refusals after the first are said, all in one line. A
/// busy site would fill the log with them, and the failure record.
pub const said_seconds = 60;

/// How often `look` is called.
pub const look_ticks: u32 = @divExact(std.time.ms_per_s, constants.tick_ms);

comptime {
    assert(look_ticks > 0);
    assert(clock_ahead_max_ms > constants.mutation_ahead_log_ms);
}

pub const Reason = enum {
    /// Less than `disk.free_min` is free.
    disk_low,
    /// A save found no room, and the system does not say that it is short.
    disk_failed,
    clock,
    lock,
};

/// What the server found, once a second.
pub const Look = struct {
    /// Null for a database in memory, or a system that does not say.
    free_bytes: ?u64,
    /// The last save's time less the clock's.
    clock_ahead_ms: i64,
};

pub const Saves = struct {
    /// Counts the calls of `look`.
    seconds: u64 = 0,
    disk_low: bool = false,
    disk_failed: bool = false,
    clock_behind: bool = false,
    locked: bool = false,
    /// While `locked`: who has it, when the system says.
    holder: ?disk.Holder = null,

    /// While `disk_failed`: the second in which a save is tried again.
    retry_at: u64 = 0,
    /// The last wait, and the second it ended in: a save that fails soon
    /// after it waits twice as long.
    retry_wait: u64 = 0,
    retried_at: u64 = 0,

    /// Refused since saves were last taken, and of those the ones not yet
    /// said.
    refused: u64 = 0,
    unsaid: u64 = 0,
    said_at: u64 = 0,

    /// Why no save is taken now, or null: one is. One reason is told where
    /// there are more, the one that most needs a person first.
    pub fn refusal(saves: *const Saves) ?Reason {
        if (saves.disk_low) return .disk_low;
        if (saves.disk_failed) return .disk_failed;
        if (saves.clock_behind) return .clock;
        if (saves.locked) return .lock;
        return null;
    }

    /// Once a second, and before the first save.
    pub fn look(saves: *Saves, found: Look) void {
        saves.seconds += 1;
        saves.disk_low = disk_low_next(saves.disk_low, found.free_bytes);
        saves.clock_behind = found.clock_ahead_ms > clock_ahead_max_ms;
        if (saves.disk_failed and saves.seconds >= saves.retry_at) {
            saves.disk_failed = false;
            saves.retried_at = saves.seconds;
        }
        saves.invariants();
    }

    fn disk_low_next(low: bool, free_bytes: ?u64) bool {
        const free = free_bytes orelse return false;
        if (free < disk.free_min) return true;
        if (free >= disk.free_resume) return false;
        return low;
    }

    /// A save found no room, with `free_bytes` left as the system has it.
    pub fn disk_full(saves: *Saves, free_bytes: ?u64) void {
        saves.disk_low = disk_low_next(saves.disk_low, free_bytes);
        if (saves.disk_failed) return;
        saves.disk_failed = true;
        // One that has gone well for as long as the longest wait is over:
        // the next trouble is a new one.
        const again = saves.retry_wait > 0 and
            saves.seconds - saves.retried_at < retry_seconds_max;
        saves.retry_wait = if (again) @min(saves.retry_wait * 2, retry_seconds_max) else 1;
        saves.retry_at = saves.seconds + saves.retry_wait;
        saves.invariants();
    }

    /// A save waited for another program's lock, and did not get it.
    pub fn lock_held(saves: *Saves, holder: ?disk.Holder) void {
        saves.locked = true;
        saves.holder = holder;
    }

    /// The lock is free, asked of it while `locked`.
    pub fn lock_free(saves: *Saves) void {
        assert(saves.locked);
        saves.locked = false;
        saves.holder = null;
    }

    /// A save was refused, or failed for one of the reasons. True for the
    /// first since saves were taken, which is said and recorded as itself;
    /// the others are counted.
    pub fn refused_first(saves: *Saves) bool {
        assert(saves.refusal() != null);
        saves.refused += 1;
        if (saves.refused == 1) {
            saves.said_at = saves.seconds;
            return true;
        }
        saves.unsaid += 1;
        return false;
    }

    /// After a `look`: the refusals to say in one line, or null.
    pub fn unsaid_take(saves: *Saves) ?u64 {
        if (saves.unsaid == 0) return null;
        if (saves.seconds - saves.said_at < said_seconds) return null;
        saves.said_at = saves.seconds;
        const count = saves.unsaid;
        saves.unsaid = 0;
        return count;
    }

    /// Saves are taken again: how many were refused since they were not.
    pub fn resumed(saves: *Saves) u64 {
        assert(saves.refusal() == null);
        const count = saves.refused;
        saves.refused = 0;
        saves.unsaid = 0;
        return count;
    }

    fn invariants(saves: *const Saves) void {
        if (saves.disk_failed) assert(saves.retry_at > saves.seconds);
        assert(saves.retry_wait <= retry_seconds_max);
        assert(saves.retried_at <= saves.seconds);
        assert(saves.said_at <= saves.seconds);
        assert(saves.unsaid <= saves.refused);
    }
};

/// A moment as a person reads it: `2026-12-27 18:04 UTC`.
pub const Moment = struct {
    ms: i64,

    pub fn format(
        moment: Moment,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        assert(moment.ms >= 0);
        const epoch: std.time.epoch.EpochSeconds = .{
            .secs = @intCast(@divFloor(moment.ms, std.time.ms_per_s)),
        };
        const day_seconds = epoch.getDaySeconds();
        try writer.print("{} {d:0>2}:{d:0>2} UTC", .{
            Day.of(moment.ms),
            day_seconds.getHoursIntoDay(),
            day_seconds.getMinutesIntoHour(),
        });
    }
};

/// A day as `--clock-is-right` is given it, in UTC: `2026-12-27`.
pub const Day = struct {
    year: u16,
    month: u4,
    day: u5,

    const text_size = "2026-12-27".len;

    pub fn of(ms: i64) Day {
        assert(ms >= 0);
        const epoch: std.time.epoch.EpochSeconds = .{
            .secs = @intCast(@divFloor(ms, std.time.ms_per_s)),
        };
        const year_day = epoch.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        return .{
            .year = year_day.year,
            .month = month_day.month.numeric(),
            .day = month_day.day_index + 1,
        };
    }

    /// The day `text` is, or null when it is none.
    pub fn parse(text: []const u8) ?Day {
        if (text.len != text_size) return null;
        if (text[4] != '-' or text[7] != '-') return null;
        for (text, 0..) |byte, index| {
            if (index == 4 or index == 7) continue;
            // `parseInt` takes a sign and underscores.
            if (!std.ascii.isDigit(byte)) return null;
        }
        const year = std.fmt.parseInt(u16, text[0..4], 10) catch return null;
        const month = std.fmt.parseInt(u4, text[5..7], 10) catch return null;
        const day = std.fmt.parseInt(u5, text[8..10], 10) catch return null;
        if (year < std.time.epoch.epoch_year) return null;
        if (month < 1 or month > 12) return null;
        const leap: std.time.epoch.YearLeapKind =
            if (std.time.epoch.isLeapYear(year)) .leap else .not_leap;
        const days = std.time.epoch.getDaysInMonth(leap, @enumFromInt(month));
        if (day < 1 or day > days) return null;
        return .{ .year = year, .month = month, .day = day };
    }

    pub fn format(
        day: Day,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        try writer.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ day.year, day.month, day.day });
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const PRNG = @import("stdx").PRNG;

const fine: Look = .{ .free_bytes = disk.free_resume, .clock_ahead_ms = 0 };

test "saves: refused under 64 MB, and taken again at 128, not before" {
    var saves: Saves = .{};
    // The numbers and not their names: they are the design's.
    const floor: u64 = 64 * 1024 * 1024;
    const enough: u64 = 128 * 1024 * 1024;
    const Step = struct { u64, ?Reason };
    for ([_]Step{
        .{ enough - 1, null },
        .{ floor, null },
        .{ floor - 1, .disk_low },
        .{ floor, .disk_low },
        .{ enough - 1, .disk_low },
        .{ enough, null },
        .{ floor, null },
        .{ 0, .disk_low },
    }) |step| {
        saves.look(.{ .free_bytes = step[0], .clock_ahead_ms = 0 });
        try testing.expectEqual(step[1], saves.refusal());
    }
    // Not known is not short.
    saves.look(.{ .free_bytes = null, .clock_ahead_ms = 0 });
    try testing.expectEqual(null, saves.refusal());
}

test "saves: a disk with room that refuses is tried after 1, 2, 4 and at most 60 seconds" {
    var saves: Saves = .{};
    saves.look(fine);
    for ([_]u64{ 1, 2, 4, 8, 16, 32, 60, 60 }) |wait| {
        saves.disk_full(fine.free_bytes);
        for (0..wait) |_| {
            try testing.expectEqual(Reason.disk_failed, saves.refusal());
            saves.look(fine);
        }
        try testing.expectEqual(null, saves.refusal());
    }
    // A minute without a failure, and the next wait is the first again.
    for (0..retry_seconds_max) |_| saves.look(fine);
    saves.disk_full(fine.free_bytes);
    saves.look(fine);
    try testing.expectEqual(null, saves.refusal());
}

test "saves: refused when the last one is more than an hour ahead of the clock" {
    var saves: Saves = .{};
    const Step = struct { i64, ?Reason };
    for ([_]Step{
        .{ -clock_ahead_max_ms * 1000, null },
        .{ clock_ahead_max_ms, null },
        .{ clock_ahead_max_ms + 1, .clock },
        .{ clock_ahead_max_ms, null },
    }) |step| {
        saves.look(.{ .free_bytes = null, .clock_ahead_ms = step[0] });
        try testing.expectEqual(step[1], saves.refusal());
    }
}

test "saves: the first refusal is said, and the others counted once a minute" {
    var saves: Saves = .{};
    saves.look(fine);
    saves.lock_held(null);
    try testing.expect(saves.refused_first());
    for (0..5) |_| try testing.expect(!saves.refused_first());
    for (1..said_seconds) |_| {
        saves.look(fine);
        try testing.expectEqual(null, saves.unsaid_take());
    }
    saves.look(fine);
    try testing.expectEqual(5, saves.unsaid_take());
    for (0..said_seconds) |_| saves.look(fine);
    try testing.expectEqual(null, saves.unsaid_take());
    saves.lock_free();
    try testing.expectEqual(6, saves.resumed());
    saves.lock_held(null);
    try testing.expect(saves.refused_first());
}

test "saves: against a model, whatever comes in whatever order" {
    for (0..20) |seed| {
        var prng = PRNG.from_seed(0x5a7e5 + seed);
        var saves: Saves = .{};
        var low = false;
        var behind = false;
        var locked = false;
        // The seconds a full disk is waited for from now, zero for none.
        var wait_left: u64 = 0;
        var refused: u64 = 0;
        for (0..5_000) |_| {
            switch (prng.enum_uniform(enum { look, look_more, full, held, free, refuse })) {
                .look, .look_more => {
                    const free = prng.int_inclusive(u64, 3 * disk.free_min);
                    const ahead = prng.int_inclusive(u32, 2 * clock_ahead_max_ms);
                    saves.look(.{ .free_bytes = free, .clock_ahead_ms = ahead });
                    if (free < disk.free_min) low = true;
                    if (free >= disk.free_resume) low = false;
                    behind = ahead > clock_ahead_max_ms;
                    wait_left -|= 1;
                },
                .full => {
                    const was = wait_left;
                    saves.disk_full(null);
                    low = false;
                    if (was == 0) wait_left = saves.retry_wait;
                    try testing.expect(wait_left >= 1);
                    try testing.expect(wait_left <= retry_seconds_max);
                },
                .held => {
                    saves.lock_held(null);
                    locked = true;
                },
                .free => {
                    if (locked) saves.lock_free();
                    locked = false;
                },
                .refuse => if (saves.refusal() != null) {
                    try testing.expectEqual(refused == 0, saves.refused_first());
                    refused += 1;
                },
            }
            const expected: ?Reason = if (low)
                .disk_low
            else if (wait_left > 0)
                .disk_failed
            else if (behind)
                .clock
            else if (locked)
                .lock
            else
                null;
            try testing.expectEqual(expected, saves.refusal());
            if (expected == null) {
                try testing.expectEqual(refused, saves.resumed());
                refused = 0;
            }
        }
    }
}

test "saves: a moment and a day, written and read" {
    try testing.expectFmt("1970-01-01 00:00 UTC", "{}", .{Moment{ .ms = 0 }});
    try testing.expectFmt("2026-12-27 18:04 UTC", "{}", .{Moment{ .ms = 1_798_394_699_999 }});
    try testing.expectFmt("2024-02-29", "{}", .{Day.of(1_709_164_800_000)});
    try testing.expectEqual(Day.of(1_709_164_800_000), Day.parse("2024-02-29").?);
    for ([_][]const u8{
        "",           "today",      "2026-2-29",   "2026-02-29", "2026-13-01",
        "2026-00-10", "2026-01-00", "2026-04-31",  "27-12-2026", "2026/12/27",
        "+026-12-27", "2026-1_-27", "2026-12-27 ", "1969-12-31", "2026-12-32",
    }) |text| try testing.expectEqual(null, Day.parse(text));
}
