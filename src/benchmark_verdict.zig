//! What `kissly benchmark` says of each action: its times in the middle of
//! the rounds, and, against an earlier version, one of four verdicts.
//!
//! The method is `scripts/compare.zig`'s, by action: the two versions are
//! run in turn on one machine, the middles of their rounds are compared,
//! and how far a version's own rounds are apart is what a difference is
//! held against. A difference that the machine makes by itself is never
//! called one.
//!
//! - `the same`: the two middles are no further apart than the rounds of
//!   either version are from each other.
//! - `SLOWER`, `faster`: every round of the one is slower than every
//!   round of the other, and the nearest two are further apart than
//!   `separation_min` asks for the rounds there were.
//! - `cannot say`, with its reason: everything else. Too few requests, an
//!   action only one version has, requests or answers that are not the
//!   same in both, rounds too far apart, or a difference too small for
//!   the rounds there were.
//!
//! The verdict is of the time half of the requests stay under. Two more
//! times are held to the same rule beside it (`Beside`): the time 99 of
//! 100 stay under, and the mean, both of every request of the action.
//! An action is `the same` or `faster` only when both of those are too;
//! one that is slower, or that cannot be said, makes the row `cannot
//! say`, with its figures. One request in 50 that takes twenty times as
//! long leaves the half as it was and moves the slow end; one in 200
//! moves neither, and the mean (the second attack, A2). On a machine at
//! work for others these two vary more than the half does, so fewer
//! rows are `the same` there: that is the price of the word being true.
//!
//! `SLOWER` names an action only when it is slower sent by itself too
//! (`by_itself`, the second attack, A1): an action that nobody changed is
//! answered slower after a request that took longer, or that left
//! garbage, and its time in the program cannot tell the two apart.
//!
//! What a verdict that names an action may rest on (the first attack,
//! F9, F5, F3b):
//!
//! - Time that is the action's own. A request's time holds its wait
//!   behind other requests, so an action is judged by its requests that
//!   were alone with the server (`benchmark_requests.zig`), and not at
//!   all when too few were (`beside`). The version is then judged as a
//!   whole (`whole`), by what a request cost the server, which no wait
//!   is counted twice in, and no action is named.
//! - Versions that were given the same requests, all of them (ruling 3,
//!   for the round): a version asked for less answers the rest faster or
//!   slower for it. One action's requests that differ leave every
//!   action unjudged (`given_differ`), and so do requests that failed
//!   (`failed`): they are in no time, and others waited behind them.
//! - Answers that are the same by status and by their bytes together
//!   (ruling 4, the rule of `benchmark_counts.zig`).
//! - More than one round (`one_round`).

const std = @import("std");
const assert = std.debug.assert;

const counts_file = @import("benchmark_counts.zig");
const requests = @import("benchmark_requests.zig");

/// The most rounds: `--rounds` is refused above it. A round is the
/// program run once for each version, so 100 rounds of a program of ten
/// seconds are over half an hour, and the middle of 100 rounds does not
/// move with one more.
pub const rounds_max = 100;

/// The fewest requests of an action in each round for a verdict
/// (DESIGN-3: "under 1,000 requests"): the time 99 of 100 stay under is
/// then held by ten requests, and half by five hundred.
pub const requests_min = requests.alone_min;

/// How far apart the rounds of one version may be, as a share of the
/// fastest, for an action to be called the same: past it the machine is
/// at work for others, and "the same" would cover almost any difference.
/// A version far slower is still said (`separation_min`). A fifth: on a
/// desktop with a load of 12 from other builds, the rounds of the
/// example's actions (0.05 to 0.2 ms each) were 7% to 76% apart, and all
/// its rounds together 2% to 21% (2026-12-29); a quiet machine is asked.
pub const apart_max = 0.20;

/// The least difference that is called one: the same server measured
/// twice on a quiet machine differs by up to 3% (`compare.zig`,
/// `noise_max`).
pub const change_min = 0.03;

/// How far apart the nearest rounds of the two versions are, at the
/// least, for `SLOWER` or `faster`, given how far the rounds of one
/// version are (`apart`). With few rounds the rounds of one version are
/// close by luck, so more is asked. Null: so few rounds never say it.
///
/// - Seven rounds or more: further than a version's own rounds.
/// - Six: twice as far. Five: three times. Four: five times.
/// - Three: twelve times as far, and further than four times `apart_max`:
///   three rounds say only what is near twice as slow.
/// - Two, one: never. Two rounds of the same server are in the order
///   "both of one slower than both of the other" one time in six.
///
/// Chosen by drawing both versions from one distribution (each round
/// 0.5% to 30% either way, a quiet machine to a busy one, and a fifth of
/// them up to 30% slower again) 3 million times for each count of rounds
/// and counting the verdicts that were `SLOWER` or `faster`. With the
/// factors one step weaker (8, 5, 3, 2, 1): 31 for three rounds, 9 for
/// four, 5 for five, none for six and seven. Three rounds with twelve
/// times and twice `apart_max`: 23 in 6 million; with four times, none.
/// With a factor of 1 for all:
/// 1 in 117 for three rounds, 1 in 1,200 for four, 1 in 12,000 for five.
/// No rule makes it never: rounds that were each slowed alike look as a
/// slower version does. The rounds of the two versions are run in turn,
/// so a machine that is busy for a while slows both. The test below
/// holds the rule to none in 200,000.
pub fn separation_min(rounds: u32, apart: f64) ?f64 {
    assert(rounds >= 1);
    assert(rounds <= rounds_max);
    assert(apart >= 0);
    const least: f64 = switch (rounds) {
        1, 2 => return null,
        3 => @max(apart * 12, apart_max * 4),
        4 => apart * 5,
        5 => apart * 3,
        6 => apart * 2,
        else => apart,
    };
    assert(least >= 0);
    return @max(least, change_min);
}

pub const Verdict = enum {
    slower,
    faster,
    same,
    cannot_say,

    pub fn word(verdict: Verdict) []const u8 {
        return switch (verdict) {
            .slower => "SLOWER",
            .faster => "faster",
            .same => "the same",
            .cannot_say => "cannot say",
        };
    }
};

pub const Reason = union(enum) {
    /// The fewest requests it had in a round.
    few: u32,
    /// The earlier version was not asked for it, or has no such action.
    absent_was,
    /// The earlier version answered it, this many times a round, and
    /// this one never.
    absent_now: u32,
    /// The two versions were not given the same requests: one action's,
    /// a round. `action` is empty for the requests that reached none.
    given_differ: struct { action: []const u8, now: u32, was: u32 },
    /// Requests failed in a round of either version.
    failed,
    /// One status's answers, their bytes together over all rounds.
    bytes_differ: struct { status: []const u8, now: u64, was: u64 },
    /// The fewest of its requests in a round that were alone with the
    /// server.
    beside: u32,
    one_round,
    /// The time 99 of 100 stay under is slower, and half is not.
    slow_end: struct { now_us: u32, was_us: u32 },
    /// Half is the same or faster, and one of the two times beside it
    /// is slower (the mean), or cannot be said.
    beside_half: struct { which: Beside, slower: bool, now_us: u32, was_us: u32 },
    /// Slower in the program, and not when its requests were sent by
    /// themselves: half of them, of both ways.
    among: struct { now_us: u32, was_us: u32, itself_now_us: u32, itself_was_us: u32 },
    /// Slower in the program, and it could not be timed by itself.
    itself_untimed: struct { now_us: u32, was_us: u32, why: Untimed },
    /// Requests a round, of each version: the program did not send the
    /// two the same.
    requests_differ: struct { now: u32, was: u32 },
    /// One status's answers over all rounds.
    answers_differ: struct { status: []const u8, now: u32, was: u32 },
    /// The rounds of one version, the farthest two, as a share.
    rounds_apart: f64,
    /// A difference, and what it was held against.
    close: struct { change: f64, apart: f64, rounds: u32 },
};

/// The two times held beside the half.
pub const Beside = enum { most, mean };

/// Why an action's requests could not be timed by themselves.
pub const Untimed = enum {
    /// Which request was which action's is told by their order, and two
    /// were with the server at once, or one reached no action.
    order,
    /// Sent by themselves they were not answered as in the program: they
    /// need what another action's requests did first.
    answers,
};

/// The middle of the rounds, in microseconds.
pub const Middle = struct {
    half_us: u32,
    most_us: u32,
    queries_us: u32,
    mean_us: u32 = 0,
};

pub const Row = struct {
    action: []const u8,
    /// Null: there is no earlier version to say it against.
    verdict: ?Verdict,
    /// With `cannot_say`.
    reason: ?Reason = null,
    now: Middle,
    was: ?Middle = null,
    /// This version's time for each of the earlier one's, less one.
    change: f64 = 0,
    /// How far the rounds of one version were apart, the farther of the
    /// two: what the machine varied by for this action. Null when no
    /// time was looked at, or there was one round.
    apart: ?f64 = null,
    /// One of the three rates, not an action (`benchmark_rates.zig`).
    rate: bool = false,
    /// All actions together (`whole`).
    whole: bool = false,
    /// Under a `SLOWER` action, what `audit.txt` says of its queries now
    /// and said before: the command's to fill in.
    audit: ?[]const u8 = null,
};

/// One action's rounds of one version: null for a round that had no
/// request of it.
pub const Rounds = []const ?*const requests.Action;

fn middle_of(values: []u32) u32 {
    assert(values.len > 0);
    std.mem.sort(u32, values, {}, std.sort.asc(u32));
    const upper = values[values.len / 2];
    if (values.len % 2 == 1) return upper;
    // The mean of the middle two, without overflow.
    const lower = values[values.len / 2 - 1];
    return lower + (upper - lower) / 2;
}

/// The middles of the rounds that had the action. At least one has.
fn middle(rounds: Rounds) Middle {
    assert(rounds.len > 0);
    assert(rounds.len <= rounds_max);
    var half: [rounds_max]u32 = undefined;
    var most: [rounds_max]u32 = undefined;
    var queries: [rounds_max]u32 = undefined;
    var mean: [rounds_max]u32 = undefined;
    var count: u32 = 0;
    for (rounds) |round| {
        const action = round orelse continue;
        half[count] = action.half_us;
        most[count] = action.most_us;
        queries[count] = action.queries_half_us;
        mean[count] = mean_us(action);
        count += 1;
    }
    assert(count > 0);
    return .{
        .half_us = middle_of(half[0..count]),
        .most_us = middle_of(most[0..count]),
        .queries_us = middle_of(queries[0..count]),
        .mean_us = middle_of(mean[0..count]),
    };
}

/// What one of the action's requests took, all of them counted.
pub fn mean_us(action: *const requests.Action) u32 {
    assert(action.count > 0);
    return @intCast(@min(action.sum_us / action.count, std.math.maxInt(u32)));
}

const Extent = struct {
    fastest_us: u32,
    slowest_us: u32,

    /// The farthest two rounds apart, as a share of the fastest.
    fn apart(found: Extent) f64 {
        assert(found.fastest_us <= found.slowest_us);
        const fastest: f64 = @floatFromInt(@max(found.fastest_us, 1));
        return @as(f64, @floatFromInt(found.slowest_us - found.fastest_us)) / fastest;
    }
};

fn extent_of(times: []const u32) Extent {
    assert(times.len > 0);
    var found: Extent = .{ .fastest_us = std.math.maxInt(u32), .slowest_us = 0 };
    for (times) |time| {
        found.fastest_us = @min(found.fastest_us, time);
        found.slowest_us = @max(found.slowest_us, time);
    }
    return found;
}

/// `later` over `earlier`, less one. A time of nothing is taken for one
/// microsecond, the least the server writes.
fn share(later_us: u32, earlier_us: u32) f64 {
    const earlier: f64 = @floatFromInt(@max(earlier_us, 1));
    return @as(f64, @floatFromInt(@max(later_us, 1))) / earlier - 1.0;
}

/// The fewest requests in a round, and whether every round had the same.
const Counts = struct { fewest: u32, most: u32 };

fn counts(rounds: Rounds) Counts {
    var found: Counts = .{ .fewest = std.math.maxInt(u32), .most = 0 };
    for (rounds) |round| {
        const count = if (round) |action| action.count else 0;
        found.fewest = @min(found.fewest, count);
        found.most = @max(found.most, count);
    }
    return found;
}

/// One status's answers over all the rounds.
fn status_total(rounds: Rounds, name: []const u8) u32 {
    var total: u32 = 0;
    for (rounds) |round| {
        const action = round orelse continue;
        for (action.statuses) |status| {
            if (std.mem.eql(u8, status.name, name)) total += status.count;
        }
    }
    return total;
}

/// One status's bytes over all the rounds.
fn status_bytes(rounds: Rounds, name: []const u8) u64 {
    var total: u64 = 0;
    for (rounds) |round| {
        const action = round orelse continue;
        for (action.statuses) |status| {
            if (std.mem.eql(u8, status.name, name)) total += status.bytes;
        }
    }
    return total;
}

/// The first status, by name, that the two versions did not answer with
/// equally often, or with as many bytes. Ruling 3: two versions are
/// compared only when what they were given, and gave, is the same by
/// action. Ruling 4: and by their bytes, within the rule of
/// `benchmark_counts.zig`: `ok` with an empty list is not `ok` with 500
/// rows, and is answered sooner.
fn answers_differ(now: Rounds, was: Rounds) ?Reason {
    for ([_]Rounds{ now, was }) |rounds| {
        for (rounds) |round| {
            const action = round orelse continue;
            for (action.statuses) |status| {
                const now_total = status_total(now, status.name);
                const was_total = status_total(was, status.name);
                if (now_total != was_total) return .{ .answers_differ = .{
                    .status = status.name,
                    .now = now_total,
                    .was = was_total,
                } };
                const now_bytes = status_bytes(now, status.name);
                const was_bytes = status_bytes(was, status.name);
                if (counts_file.bytes_same(now_bytes, was_bytes)) continue;
                return .{ .bytes_differ = .{
                    .status = status.name,
                    .now = now_bytes,
                    .was = was_bytes,
                } };
            }
        }
    }
    return null;
}

/// The fewest of an action's requests in a round that were alone with
/// the server, when a round of either version has times that hold a
/// wait (`requests.Action.waited`).
fn beside(now: Rounds, was: Rounds) ?u32 {
    var waited = false;
    var fewest: u32 = std.math.maxInt(u32);
    for ([_]Rounds{ now, was }) |rounds| {
        for (rounds) |round| {
            const action = round orelse continue;
            waited = waited or action.waited;
            fewest = @min(fewest, action.alone);
        }
    }
    return if (waited) fewest else null;
}

/// Why nothing is said of the action, before any time is looked at.
/// `round_reason`: why no action of these rounds is judged, when the
/// two versions were not given the same.
fn unfit(now: Rounds, was: Rounds, round_reason: ?Reason) ?Reason {
    const now_counts = counts(now);
    const was_counts = counts(was);
    if (was_counts.most == 0) return .absent_was;
    if (now_counts.most == 0) return .{ .absent_now = was_counts.fewest };
    if (now_counts.fewest != was_counts.fewest or now_counts.most != was_counts.most) {
        return .{ .requests_differ = .{ .now = now_counts.fewest, .was = was_counts.fewest } };
    }
    if (round_reason) |reason| return reason;
    if (answers_differ(now, was)) |reason| return reason;
    if (now_counts.fewest < requests_min) return .{ .few = now_counts.fewest };
    if (beside(now, was)) |alone_fewest| return .{ .beside = alone_fewest };
    if (now.len == 1) return .one_round;
    return null;
}

/// What a time of each round of the two versions says.
pub const Judged = struct {
    verdict: Verdict,
    reason: ?Reason = null,
    change: f64,
    apart: f64,
    /// Every round of this version took longer than every round of the
    /// earlier one.
    above: bool = false,
};

/// The fewest rounds at which "slower in every round" is held against a
/// time beside the half (`beside_half`). Two equal versions are in that
/// order by chance one time in 20 with three rounds, in 70 with four,
/// in 252 with five and in 3,432 with seven; an action has two such
/// times, and a program a handful of actions. Three rounds say only
/// what `separation_min` lets them.
pub const above_rounds_min = 4;

/// The rule at the top of the file, on one time of each round: its unit
/// is not looked at. More than one round of each.
pub fn judge_times(now: []const u32, was: []const u32) Judged {
    assert(now.len > 1);
    assert(now.len == was.len);
    assert(now.len <= rounds_max);
    var sorted: [2][rounds_max]u32 = undefined;
    for ([_][]const u32{ now, was }, &sorted) |times, *copy| {
        for (times, copy[0..times.len]) |time, *target| target.* = time;
    }
    const change = share(middle_of(sorted[0][0..now.len]), middle_of(sorted[1][0..was.len]));
    const now_extent = extent_of(now);
    const was_extent = extent_of(was);
    const apart = @max(now_extent.apart(), was_extent.apart());
    const rounds: u32 = @intCast(now.len);
    var said: Judged = .{
        .verdict = .cannot_say,
        .change = change,
        .apart = apart,
        .above = now_extent.fastest_us > was_extent.slowest_us,
    };
    // The nearest two rounds of the two versions, the slower over the
    // faster: under nothing when they overlap.
    const gap = if (change > 0)
        share(now_extent.fastest_us, was_extent.slowest_us)
    else
        share(was_extent.fastest_us, now_extent.slowest_us);
    // First, because a version ten times slower is slower on a busy
    // machine too: what is asked of the gap grows with `apart`.
    if (separation_min(rounds, apart)) |least| {
        if (gap > least) {
            said.verdict = if (change > 0) .slower else .faster;
            return said;
        }
    }
    if (apart > apart_max) {
        said.reason = .{ .rounds_apart = apart };
        return said;
    }
    if (@abs(change) <= @max(apart, change_min)) {
        said.verdict = .same;
        return said;
    }
    said.reason = .{ .close = .{ .change = change, .apart = apart, .rounds = rounds } };
    return said;
}

const Which = enum { half, most, mean };

/// One time of each round, which every round has.
fn times_of(rounds: Rounds, which: Which, buffer: *[rounds_max]u32) []const u32 {
    assert(rounds.len <= rounds_max);
    for (rounds, buffer[0..rounds.len]) |round, *time| {
        time.* = switch (which) {
            .half => round.?.half_us,
            .most => round.?.most_us,
            .mean => mean_us(round.?),
        };
    }
    return buffer[0..rounds.len];
}

/// One action of this version against the earlier one's. One of the two
/// has it in at least one round. `round_reason`: see `unfit`.
pub fn judge(name: []const u8, now: Rounds, was: Rounds, round_reason: ?Reason) Row {
    assert(now.len > 0);
    assert(now.len == was.len);
    assert(now.len <= rounds_max);
    const none: Middle = .{ .half_us = 0, .most_us = 0, .queries_us = 0 };
    var row: Row = .{ .action = name, .verdict = .cannot_say, .now = none };
    if (counts(now).most > 0) row.now = middle(now);
    if (counts(was).most > 0) row.was = middle(was);
    if (unfit(now, was, round_reason)) |reason| {
        row.reason = reason;
        return row;
    }
    var buffers: [2][rounds_max]u32 = undefined;
    var said: [3]Judged = undefined;
    for ([_]Which{ .half, .most, .mean }, &said) |which, *judged_time| {
        judged_time.* = judge_times(
            times_of(now, which, &buffers[0]),
            times_of(was, which, &buffers[1]),
        );
    }
    const half = said[0];
    row.verdict = half.verdict;
    row.reason = half.reason;
    row.change = half.change;
    row.apart = half.apart;
    switch (half.verdict) {
        .cannot_say => {},
        // How much slower is the most of the three that are: a version
        // whose slow end is slower too is not held to the half's few
        // percent (A2c).
        .slower => for (said[1..]) |other| {
            if (other.verdict == .slower) row.change = @max(row.change, other.change);
        },
        .same, .faster => row.reason = beside_half(&row, said[1], said[2], now.len),
    }
    if (row.reason != null) row.verdict = .cannot_say;
    return row;
}

/// Why an action whose half is the same or faster is not called so:
/// the first of its slow end slower, its mean slower, and either of
/// them slower in every round though the rule does not call it
/// `SLOWER`. A slow end whose rounds overlap the earlier version's does
/// not take the word away. It did at first (the ruling's letter: "a slow
/// end that could not be judged is `cannot say`"), and on a quiet machine
/// of production's plan two equal versions then had no row `the same`:
/// 99 of 100 of 1,100 requests is the eleventh slowest, which moves by
/// half between rounds of one version (1.2 to 1.8 ms where half took
/// 0.08). What is held is evidence that it got worse, not proof that it
/// did not; the row shows both versions' figures whatever the word.
fn beside_half(row: *const Row, most: Judged, mean: Judged, rounds: usize) ?Reason {
    assert(row.verdict == .same or row.verdict == .faster);
    assert(rounds > 1);
    const now = row.now;
    const was = row.was.?;
    if (most.verdict == .slower) {
        return .{ .slow_end = .{ .now_us = now.most_us, .was_us = was.most_us } };
    }
    for ([_]bool{ true, false }) |slower| {
        for ([_]Beside{ .mean, .most }, [_]Judged{ mean, most }) |which, judged_time| {
            const wanted: Verdict = if (slower) .slower else .cannot_say;
            if (judged_time.verdict != wanted) continue;
            if (!slower and !(judged_time.above and rounds >= above_rounds_min)) continue;
            return .{ .beside_half = .{
                .which = which,
                .slower = slower,
                .now_us = if (which == .mean) now.mean_us else now.most_us,
                .was_us = if (which == .mean) was.mean_us else was.most_us,
            } };
        }
    }
    return null;
}

/// An action's requests sent by themselves, a round of each version:
/// what `by_itself` is given.
pub const Itself = union(enum) {
    /// Half of them took this, and each of them this, by round.
    timed: struct {
        now_half: []const u32,
        was_half: []const u32,
        now_mean: []const u32,
        was_mean: []const u32,
    },
    untimed: Untimed,
};

/// A row that says `SLOWER` of an action, held to its requests sent by
/// themselves: it stays only when they are slower there too, by half
/// of them or by all of them.
pub fn by_itself(row: *Row, found: Itself) void {
    assert(row.verdict == .slower);
    assert(!row.rate);
    assert(!row.whole);
    const now_us = row.now.half_us;
    const was_us = row.was.?.half_us;
    row.verdict = .cannot_say;
    switch (found) {
        .untimed => |why| row.reason = .{ .itself_untimed = .{
            .now_us = now_us,
            .was_us = was_us,
            .why = why,
        } },
        .timed => |timed| {
            assert(timed.now_half.len > 1);
            const half = judge_times(timed.now_half, timed.was_half);
            const mean = judge_times(timed.now_mean, timed.was_mean);
            if (half.verdict == .slower or mean.verdict == .slower) {
                row.verdict = .slower;
                return;
            }
            var sorted: [2][rounds_max]u32 = undefined;
            for ([_][]const u32{ timed.now_half, timed.was_half }, &sorted) |times, *copy| {
                for (times, copy[0..times.len]) |time, *target| target.* = time;
            }
            const rounds = timed.now_half.len;
            row.reason = .{ .among = .{
                .now_us = now_us,
                .was_us = was_us,
                .itself_now_us = middle_of(sorted[0][0..rounds]),
                .itself_was_us = middle_of(sorted[1][0..rounds]),
            } };
        },
    }
}

/// An action of the one version there is.
pub fn alone(name: []const u8, now: Rounds) Row {
    assert(now.len > 0);
    var row: Row = .{ .action = name, .verdict = null, .now = middle(now) };
    if (now.len > 1 and counts(now).fewest > 0) {
        var buffer: [rounds_max]u32 = undefined;
        row.apart = extent_of(times_of(now, .half, &buffer)).apart();
    }
    return row;
}

/// The name of the line that is of no action (`whole`).
pub const whole_name = "all together";

/// A version as a whole against the earlier one, when its actions
/// cannot be named: by what a request cost the server in each round, in
/// nanoseconds (`requests.Round.busy_us` over its requests). `was` null:
/// the one version there is. `reason`: why it is not judged either.
pub fn whole(now_ns: []const u32, was_ns: ?[]const u32, reason: ?Reason) Row {
    assert(now_ns.len > 0);
    assert(now_ns.len <= rounds_max);
    var sorted: [rounds_max]u32 = undefined;
    for (now_ns, sorted[0..now_ns.len]) |time, *target| target.* = time;
    const none: Middle = .{ .half_us = 0, .most_us = 0, .queries_us = 0 };
    var row: Row = .{ .action = whole_name, .verdict = null, .now = none, .whole = true };
    row.now.half_us = middle_of(sorted[0..now_ns.len]) / std.time.ns_per_us;
    const earlier = was_ns orelse return row;
    assert(earlier.len == now_ns.len);
    for (earlier, sorted[0..earlier.len]) |time, *target| target.* = time;
    row.was = none;
    row.was.?.half_us = middle_of(sorted[0..earlier.len]) / std.time.ns_per_us;
    row.verdict = .cannot_say;
    row.reason = reason orelse if (now_ns.len == 1) Reason.one_round else null;
    if (row.reason != null) return row;
    const cost = judge_times(now_ns, earlier);
    row.verdict = cost.verdict;
    row.reason = cost.reason;
    row.change = cost.change;
    row.apart = cost.apart;
    return row;
}

/// How far the machine varies, by action: the least and the most its
/// actions' rounds were apart.
pub const Varies = struct { least: f64, most: f64 };

/// Null with one round, or when no action's times were looked at.
pub fn varies_of(rows: []const Row) ?Varies {
    var found: ?Varies = null;
    for (rows) |row| {
        if (row.rate or row.whole) continue;
        const apart = row.apart orelse continue;
        const before = found orelse Varies{ .least = apart, .most = apart };
        found = .{ .least = @min(before.least, apart), .most = @max(before.most, apart) };
    }
    return found;
}

/// How the command ends, by its rows.
pub const Exit = enum(u8) {
    fine = 0,
    slower = 1,
    cannot_say = 2,
};

/// Whether `--slower`'s share holds this row: it was judged, and its
/// own rounds were no further apart than the share.
fn held(row: *const Row, slower: ?f64) bool {
    assert(row.verdict != null);
    if (row.verdict == .cannot_say) return false;
    const limit = slower orelse return true;
    return limit >= (row.apart orelse 0);
}

/// `slower`: the share `--slower` gave, or null. 0 only when every
/// action with enough requests was judged and none is slower than the
/// share: one that was not judged may be the slower one. An action with
/// too few requests for a verdict (`few`) says so on its row and does
/// not end the command with 2 while another was judged: a program that
/// signs in as a person does has a few requests of that action, and a
/// script could never use its exit (the second attack, A6). A rate that was not judged says so on
/// its line and does not end the command with 2: a rate is `at least`
/// whenever the program's visitors are the limit, on any machine.
pub fn exit_of(rows: []const Row, slower: ?f64) Exit {
    var compared: u32 = 0;
    var unheld: u32 = 0;
    var few: u32 = 0;
    var judged_count: u32 = 0;
    for (rows) |*row| {
        const verdict = row.verdict orelse continue;
        compared += 1;
        const limit = slower orelse std.math.inf(f64);
        if (verdict == .slower and row.change > limit) return .slower;
        if (row.rate) continue;
        if (held(row, slower)) {
            judged_count += 1;
        } else if (row.reason != null and row.reason.? == .few) {
            few += 1;
        } else {
            unheld += 1;
        }
    }
    // Nothing to compare with: the table is all there is to say.
    if (compared == 0) return .fine;
    if (unheld > 0) return .cannot_say;
    if (few > 0 and judged_count == 0) return .cannot_say;
    return .fine;
}

// ---------------------------------------------------------------------
// The words.
// ---------------------------------------------------------------------

/// Milliseconds, of microseconds: one digit after the point from one
/// millisecond on, two under it.
pub const Milliseconds = struct {
    us: u32,

    pub fn format(time: Milliseconds, comptime _: []const u8, _: anytype, writer: anytype) !void {
        if (time.us >= 1000) {
            const tenths = (@as(u64, time.us) + 50) / 100;
            return writer.print("{d}.{d}", .{ tenths / 10, tenths % 10 });
        }
        const hundredths = (time.us + 5) / 10;
        try writer.print("{d}.{d:0>2}", .{ hundredths / 100, hundredths % 100 });
    }
};

/// A share as a percentage with one digit after the point, unsigned.
pub const Percent = struct {
    share: f64,

    pub fn format(percent: Percent, comptime _: []const u8, _: anytype, writer: anytype) !void {
        const tenths: u64 = @intFromFloat(@round(@abs(percent.share) * 1000));
        try writer.print("{d}.{d}%", .{ tenths / 10, tenths % 10 });
    }
};

/// A number with a comma between its thousands (as `reference.zig`'s).
pub const Grouped = struct {
    value: u64,

    pub fn format(grouped: Grouped, comptime _: []const u8, _: anytype, writer: anytype) !void {
        var digits: [20]u8 = undefined;
        const text = std.fmt.bufPrint(&digits, "{d}", .{grouped.value}) catch unreachable;
        for (text, 0..) |digit, index| {
            if (index > 0 and (text.len - index) % 3 == 0) try writer.writeByte(',');
            try writer.writeByte(digit);
        }
    }
};

pub fn reason_write(writer: anytype, reason: Reason, against: []const u8) !void {
    switch (reason) {
        .few => |count| try writer.print("{} requests in a round: too few, it takes {}", .{
            Grouped{ .value = count },
            Grouped{ .value = requests_min },
        }),
        .absent_was => try writer.print("{s} was not asked for it, or has no such action", .{
            against,
        }),
        .absent_now => |count| try writer.print("{s} answered it {} times a round, and this " ++
            "version never", .{ against, Grouped{ .value = count } }),
        .given_differ => |differ| if (differ.action.len == 0)
            try writer.print("the versions were not given the same requests: {} reached no " ++
                "action in a round, was {}", .{
                Grouped{ .value = differ.now }, Grouped{ .value = differ.was },
            })
        else
            try writer.print("the versions were not given the same requests: {s} {} in a " ++
                "round, was {}", .{
                differ.action, Grouped{ .value = differ.now }, Grouped{ .value = differ.was },
            }),
        .failed => try writer.writeAll("requests failed, and are in no time: the others " ++
            "may have waited behind them"),
        .bytes_differ => |differ| try writer.print("the answers differ: `{s}` {} bytes, was {}", .{
            differ.status,
            Grouped{ .value = differ.now },
            Grouped{ .value = differ.was },
        }),
        .beside => |count| try writer.print("{} of its requests in a round were alone with " ++
            "the server: too few, it takes {}", .{
            Grouped{ .value = count }, Grouped{ .value = requests_min },
        }),
        .one_round => try writer.writeAll("one round gives no verdict: it takes --rounds=3 " ++
            "or more"),
        .slow_end => |end| try writer.print("its slow end is slower: 99 of 100 under {} ms, " ++
            "was {}", .{ Milliseconds{ .us = end.now_us }, Milliseconds{ .us = end.was_us } }),
        .requests_differ => |differ| try writer.print("{} answered in a round, was {}: " ++
            "they did not do the same work", .{
            Grouped{ .value = differ.now },
            Grouped{ .value = differ.was },
        }),
        .answers_differ => |differ| try writer.print("the answers differ: `{s}` {}, was {}", .{
            differ.status,
            Grouped{ .value = differ.now },
            Grouped{ .value = differ.was },
        }),
        .rounds_apart => |apart| try writer.print("its rounds are {} apart: too far to say", .{
            Percent{ .share = apart },
        }),
        .close => |close| try writer.print("{} {s}, where its own rounds are {} apart: too " ++
            "little for {d} rounds to say", .{
            Percent{ .share = close.change },
            if (close.change > 0) "slower" else "faster",
            Percent{ .share = close.apart },
            close.rounds,
        }),
        .beside_half => |beside_it| {
            const now = Milliseconds{ .us = beside_it.now_us };
            const was = Milliseconds{ .us = beside_it.was_us };
            const what = if (beside_it.which == .mean) "a request" else "99 of 100 under";
            if (beside_it.slower) {
                try writer.print("a few of its requests are far slower: {s} {} ms, was {}", .{
                    what, now, was,
                });
            } else {
                try writer.print("half are not slower, and the rest were in every round: {s} {} " ++
                    "ms, was {}", .{ what, now, was });
            }
        },
        .among => |among| try writer.print("slower among the others ({} ms, was {}), not " ++
            "sent by itself ({} ms, was {})", .{
            Milliseconds{ .us = among.now_us },
            Milliseconds{ .us = among.was_us },
            Milliseconds{ .us = among.itself_now_us },
            Milliseconds{ .us = among.itself_was_us },
        }),
        .itself_untimed => |untimed| try writer.print("slower among the others ({} ms, was " ++
            "{}); not timed by itself: {s}", .{
            Milliseconds{ .us = untimed.now_us },
            Milliseconds{ .us = untimed.was_us },
            switch (untimed.why) {
                .order => "requests came at once, or reached no action",
                .answers => "it is answered otherwise there",
            },
        }),
    }
}

/// The widest verdict, `cannot say`, and two spaces.
const verdict_width = 12;

/// One row. `name_width` is the longest action's name and one space;
/// `against` the earlier version as it is said, when there is one.
pub fn row_write(writer: anytype, row: *const Row, name_width: usize, against: []const u8) !void {
    assert(name_width > row.action.len);
    if (row.verdict) |verdict| {
        try writer.writeAll(verdict.word());
        try writer.writeByteNTimes(' ', verdict_width - verdict.word().len);
    }
    try writer.writeAll(row.action);
    try writer.writeByteNTimes(' ', name_width - row.action.len);
    if (row.reason) |reason| {
        try reason_write(writer, reason, against);
        try writer.writeByte('\n');
        // Its times all the same: what is not judged is still measured.
        if (row.whole or row.rate or reason == .absent_now) return;
        const now = row.now;
        try writer.print("              half under {} ms", .{Milliseconds{ .us = now.half_us }});
        if (row.was) |was| try writer.print(", was {}", .{Milliseconds{ .us = was.half_us }});
        try writer.print("   99 of 100 under {} ms", .{Milliseconds{ .us = now.most_us }});
        if (row.was) |was| try writer.print(", was {}", .{Milliseconds{ .us = was.most_us }});
        return writer.writeByte('\n');
    }
    if (row.whole) {
        try writer.print("{} ms a request", .{Milliseconds{ .us = row.now.half_us }});
        if (row.was) |was| try writer.print(", was {}", .{Milliseconds{ .us = was.half_us }});
        return writer.writeByte('\n');
    }
    const changed = row.verdict == .slower or row.verdict == .faster;
    var number_buffer: [16]u8 = undefined;
    var half_buffer: [64]u8 = undefined;
    const half_now = std.fmt.bufPrint(&number_buffer, "{}", .{
        Milliseconds{ .us = row.now.half_us },
    }) catch unreachable;
    const half = if (changed)
        std.fmt.bufPrint(&half_buffer, "half under {s:>4} ms, was {}", .{
            half_now, Milliseconds{ .us = row.was.?.half_us },
        }) catch unreachable
    else
        std.fmt.bufPrint(&half_buffer, "half under {s:>4} ms", .{half_now}) catch unreachable;
    const most_now = std.fmt.bufPrint(&number_buffer, "{}", .{
        Milliseconds{ .us = row.now.most_us },
    }) catch unreachable;
    try writer.print("{s:<30} 99 of 100 under {s:>4} ms", .{ half, most_now });
    // Of both versions whatever the verdict: the slow end is not in it.
    if (row.was) |was| try writer.print(", was {}", .{Milliseconds{ .us = was.most_us }});
    if (row.verdict == null) {
        try writer.print("    queries {} ms", .{Milliseconds{ .us = row.now.queries_us }});
    }
    try writer.writeByte('\n');
    if (row.verdict != .slower) return;
    try writer.print("              queries {} ms, was {}", .{
        Milliseconds{ .us = row.now.queries_us }, Milliseconds{ .us = row.was.?.queries_us },
    });
    if (row.audit) |audit| try writer.print(".  audit.txt: {s}", .{audit});
    try writer.writeByte('\n');
}

/// The last line, when the command does not end with 0: with 2, which
/// actions were not judged, or not held to `--slower`.
pub fn exit_write(writer: anytype, rows: []const Row, slower: ?f64) !Exit {
    const exit = exit_of(rows, slower);
    switch (exit) {
        .fine => {},
        .slower => {
            try writer.print("Slower than --slower={d}%:", .{@round(slower.? * 100)});
            var first = true;
            for (rows) |row| {
                if (row.verdict != .slower or row.change <= slower.?) continue;
                try writer.print("{s} {s}", .{ if (first) "" else ",", row.action });
                first = false;
            }
            try writer.writeAll(". Exit 1.\n");
        },
        .cannot_say => {
            try writer.writeAll("cannot say:");
            var unjudged: u32 = 0;
            for (rows) |*row| {
                if (row.rate or row.verdict != .cannot_say) continue;
                try writer.print("{s} {s}", .{ if (unjudged == 0) "" else ",", row.action });
                unjudged += 1;
            }
            if (unjudged > 0) {
                const verb = if (unjudged == 1) "was" else "were";
                try writer.print(" {s} not judged. Exit 2.\n", .{verb});
                return exit;
            }
            // Every action was judged, and one's rounds are further
            // apart than the share it is held to.
            try writer.print(" --slower={d}% is under what this machine varies by for", .{
                @round(slower.? * 100),
            });
            for (rows) |*row| {
                if (row.rate or held(row, slower)) continue;
                try writer.print("{s} {s}, {}", .{
                    if (unjudged == 0) "" else ";", row.action, Percent{ .share = row.apart.? },
                });
                unjudged += 1;
            }
            assert(unjudged > 0);
            try writer.writeAll(". Exit 2.\n");
        },
    }
    return exit;
}

// ---------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------

const testing = std.testing;
const PRNG = @import("stdx").PRNG;

/// One action's rounds, each of `count` requests answered `ok`.
const Made = struct {
    actions: [rounds_max]requests.Action = undefined,
    pointers: [rounds_max]?*const requests.Action = undefined,
    statuses: [1]requests.StatusCount = undefined,
    len: usize = 0,

    fn init(made: *Made, halves: []const u32, count: u32) void {
        made.statuses = .{.{ .name = "ok", .count = count }};
        made.len = halves.len;
        for (halves, 0..) |half, index| {
            made.actions[index] = .{
                .name = "list_orders",
                .count = count,
                .alone = count,
                .half_us = half,
                .most_us = half * 3,
                .sum_us = @as(u64, half) * 2 * count,
                .queries_half_us = half / 2,
                .statuses = &made.statuses,
            };
            made.pointers[index] = if (count == 0) null else &made.actions[index];
        }
    }

    fn rounds(made: *const Made) Rounds {
        return made.pointers[0..made.len];
    }
};

fn judged(now_halves: []const u32, was_halves: []const u32) Row {
    var now: Made = .{};
    var was: Made = .{};
    now.init(now_halves, 6000);
    was.init(was_halves, 6000);
    return judge("list_orders", now.rounds(), was.rounds(), null);
}

test "benchmark verdict: the same, slower, faster, and too close to say" {
    try testing.expectEqual(.same, judged(&.{ 3900, 3950, 4000 }, &.{ 3920, 3980, 3940 }).verdict);
    // Seven times slower, in three rounds.
    const slower = judged(&.{ 28_400, 28_000, 29_000 }, &.{ 3900, 3950, 4000 });
    try testing.expectEqual(.slower, slower.verdict);
    try testing.expectEqual(28_400, slower.now.half_us);
    try testing.expectEqual(3950, slower.was.?.half_us);
    try testing.expect(slower.change > 6.1 and slower.change < 6.2);
    const faster = judged(&.{ 3900, 3950, 4000 }, &.{ 28_400, 28_000, 29_000 });
    try testing.expectEqual(.faster, faster.verdict);

    // A tenth slower with rounds 2.5% apart: three rounds cannot say it
    // (it is under four times `apart_max`), nor five (under three times 2.5%
    // from the nearest round); seven can.
    const close = judged(&.{ 4400, 4450, 4510 }, &.{ 4000, 4050, 4100 });
    try testing.expectEqual(.cannot_say, close.verdict);
    try testing.expectEqual(3, close.reason.?.close.rounds);
    const five = judged(&.{ 4400, 4450, 4510, 4420, 4480 }, &.{ 4000, 4050, 4100, 4020, 4080 });
    try testing.expectEqual(.cannot_say, five.verdict);
    const seven = judged(
        &.{ 4400, 4450, 4510, 4420, 4480, 4410, 4500 },
        &.{ 4000, 4050, 4100, 4020, 4080, 4010, 4090 },
    );
    try testing.expectEqual(.slower, seven.verdict);
    // Two rounds never say it, however far apart.
    try testing.expectEqual(.cannot_say, judged(&.{ 9000, 9100 }, &.{ 4000, 4050 }).verdict);
    // Under the least difference: the same, though the rounds agree.
    try testing.expectEqual(.same, judged(&.{ 4100, 4100, 4100 }, &.{ 4000, 4000, 4000 }).verdict);
    // Rounds that overlap are never slower.
    try testing.expectEqual(.cannot_say, judged(&.{ 4000, 5000, 5100 }, &.{ 4050, 4100, 4150 })
        .verdict);
}

test "benchmark verdict: each reason nothing is said" {
    var now: Made = .{};
    var was: Made = .{};
    now.init(&.{ 4000, 4000, 4000 }, 20);
    was.init(&.{ 4000, 4000, 4000 }, 20);
    try testing.expectEqual(20, judge("a", now.rounds(), was.rounds(), null).reason.?.few);

    was.init(&.{ 4000, 4000, 4000 }, 0);
    const absent = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(Reason.absent_was, absent.reason.?);
    try testing.expectEqual(null, absent.was);

    now.init(&.{ 4000, 4000, 4000 }, 6000);
    was.init(&.{ 4000, 4000, 4000 }, 5000);
    const differ = judge("a", now.rounds(), was.rounds(), null).reason.?.requests_differ;
    try testing.expectEqual(6000, differ.now);
    try testing.expectEqual(5000, differ.was);

    // The same requests, other answers.
    was.init(&.{ 4000, 4000, 4000 }, 6000);
    was.statuses[0].name = "product_missing";
    const answers = judge("a", now.rounds(), was.rounds(), null).reason.?.answers_differ;
    try testing.expectEqualStrings("ok", answers.status);
    try testing.expectEqual(18_000, answers.now);
    try testing.expectEqual(0, answers.was);

    // One version's rounds too far apart, though the other is far slower.
    // Ten times slower is said on a busy machine too; a third slower is not.
    const busy = judged(&.{ 40_000, 41_000, 42_000 }, &.{ 4000, 4000, 5000 });
    try testing.expectEqual(.slower, busy.verdict);
    const apart = judged(&.{ 5200, 5300, 5400 }, &.{ 4000, 4000, 5000 }).reason.?;
    try testing.expect(apart.rounds_apart > 0.24 and apart.rounds_apart < 0.26);
}

/// A round's time: `middle_us`, moved by a spread of `spread_thousandths`
/// either way, and a fifth of the rounds up to 30% slower.
fn drawn(prng: *PRNG, middle_us: u32, spread_thousandths: u32) u32 {
    const span = middle_us * spread_thousandths / 1000;
    var value = middle_us - span + prng.int_inclusive(u32, 2 * span);
    if (prng.int_inclusive(u32, 4) == 0) value += value * prng.int_inclusive(u32, 300) / 1000;
    return value;
}

test "benchmark verdict: a version against itself is never slower, a planted slowdown always" {
    var prng = PRNG.from_seed(0x6b6973736c79);
    var itself_judged: u32 = 0;
    var planted_found: u32 = 0;
    const runs = 200_000;
    for (0..runs) |run| {
        const rounds: usize = 3 + run % 5;
        // Half a percent to 30% either way: a quiet machine to a busy one.
        const spread = 5 + prng.int_inclusive(u32, 295);
        var now: [7]u32 = undefined;
        var was: [7]u32 = undefined;
        var planted: [7]u32 = undefined;
        for (0..rounds) |index| {
            now[index] = drawn(&prng, 4000, spread);
            was[index] = drawn(&prng, 4000, spread);
            // Three times slower: a query that reads a whole table.
            planted[index] = drawn(&prng, 12_000, spread);
        }
        const itself = judged(now[0..rounds], was[0..rounds]);
        errdefer std.debug.print("run {d}: {any} against {any}\n", .{
            run, now[0..rounds], was[0..rounds],
        });
        try testing.expect(itself.verdict != .slower);
        try testing.expect(itself.verdict != .faster);
        if (itself.verdict == .same) itself_judged += 1;
        const slower = judged(planted[0..rounds], was[0..rounds]);
        if (slower.reason) |reason| {
            // The one way out: this machine was too busy to say, its
            // rounds over 8% apart.
            switch (reason) {
                .rounds_apart => {},
                .close => |close| try testing.expect(close.apart > 0.08),
                else => return error.TestUnexpectedResult,
            }
            continue;
        }
        try testing.expectEqual(.slower, slower.verdict);
        planted_found += 1;
    }
    // Most are said: the rule does not hide behind `cannot say`.
    // (Two thirds of these machines are busier than `apart_max`.)
    try testing.expect(itself_judged > runs / 20);
    try testing.expect(planted_found > runs / 5);
}

test "benchmark verdict: the middle of the rounds, and how far the machine varies" {
    var odd = [_]u32{ 9, 1, 5 };
    try testing.expectEqual(5, middle_of(&odd));
    var even = [_]u32{ 9, 1, 5, 8 };
    try testing.expectEqual(6, middle_of(&even));
    var one = [_]u32{7};
    try testing.expectEqual(7, middle_of(&one));

    // By action: the least and the most its actions' rounds were apart.
    var rows = [_]Row{
        judged(&.{ 1000, 1021, 1000 }, &.{ 1000, 1000, 1000 }),
        judged(&.{ 1000, 1000, 1000 }, &.{ 1000, 1100, 1000 }),
        judged(&.{ 4000, 4000 }, &.{ 4000, 4000 }),
    };
    rows[2].apart = null;
    const varies = varies_of(&rows).?;
    try testing.expect(varies.least > 0.0209 and varies.least < 0.0211);
    try testing.expect(varies.most > 0.099 and varies.most < 0.101);
    try testing.expectEqual(null, varies_of(rows[2..]));
}

test "benchmark verdict: the rows' words, and how the command ends" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    var rows = [_]Row{
        judged(&.{ 28_400, 28_000, 29_000 }, &.{ 3900, 3950, 4000 }),
        judged(&.{ 3900, 3950, 4000 }, &.{ 3920, 3980, 3940 }),
        judged(&.{ 4400, 4450, 4510 }, &.{ 4000, 4050, 4100 }),
    };
    rows[0].audit = "reads all of `orders`, was: by id";
    rows[1].action = "get_order";
    for (&rows) |*row| try row_write(text.writer(), row, 12, "3f228b72");
    try testing.expectEqual(.slower, try exit_write(text.writer(), &rows, 0.10));
    try testing.expectEqualStrings(
        \\SLOWER      list_orders half under 28.4 ms, was 4.0    99 of 100 under 85.2 ms, was 11.9
        \\              queries 14.2 ms, was 2.0.  audit.txt: reads all of `orders`, was: by id
        \\the same    get_order   half under  4.0 ms             99 of 100 under 11.9 ms, was 11.8
        \\cannot say  list_orders 9.9% slower, where its own rounds are 2.5% apart: too little for
    ++ " 3 rounds to say\n" ++
        \\              half under 4.5 ms, was 4.1   99 of 100 under 13.4 ms, was 12.2
        \\Slower than --slower=10%: list_orders. Exit 1.
        \\
    , text.items);

    // No limit: never 1. One action was not judged: 2, and it is named
    // (F25: it may be the one that is slower).
    try testing.expectEqual(.cannot_say, exit_of(&rows, null));
    try testing.expectEqual(.cannot_say, exit_of(&rows, 7.0));
    text.clearRetainingCapacity();
    try testing.expectEqual(.cannot_say, try exit_write(text.writer(), rows[1..], null));
    try testing.expectEqualStrings("cannot say: list_orders was not judged. Exit 2.\n", text.items);
    // Every action judged: 0 with no limit, or one the slowdown is under.
    try testing.expectEqual(.fine, exit_of(rows[0..2], null));
    try testing.expectEqual(.fine, exit_of(rows[0..2], 7.0));
    // A limit under what the machine varies by for an action holds
    // nothing of it (F24: by action, not of all requests in one heap).
    text.clearRetainingCapacity();
    try testing.expectEqual(.cannot_say, try exit_write(text.writer(), rows[1..2], 0.01));
    try testing.expectEqualStrings("cannot say: --slower=1% is under what this machine varies " ++
        "by for get_order, 2.6%. Exit 2.\n", text.items);
    // A rate that was not judged says so on its line, and ends nothing.
    rows[2].rate = true;
    try testing.expectEqual(.fine, exit_of(rows[1..], null));
    rows[0].rate = true;
    try testing.expectEqual(.slower, exit_of(&rows, 0.10));

    text.clearRetainingCapacity();
    var made: Made = .{};
    made.init(&.{ 420, 400, 380 }, 6000);
    const only = [_]Row{alone("list_orders", made.rounds())};
    try row_write(text.writer(), &only[0], 12, "");
    try testing.expectEqual(.fine, try exit_write(text.writer(), &only, 0.10));
    try testing.expectEqualStrings(
        "list_orders half under 0.40 ms             99 of 100 under  1.2 ms    queries 0.20 ms\n",
        text.items,
    );
}

test "benchmark verdict: the slow end and the mean are held beside the half (A2)" {
    var now: Made = .{};
    var was: Made = .{};
    const level = [_]u32{ 80, 81, 80, 82, 80, 81, 80 };
    now.init(&level, 1100);
    was.init(&level, 1100);
    try testing.expectEqual(.same, judge("a", now.rounds(), was.rounds(), null).verdict);

    // One request in 200 takes 26 ms: half and 99 of 100 as they were,
    // and each request two and a half times what it took.
    for (now.actions[0..level.len]) |*action| action.sum_us += 6 * 26_000;
    const mean = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.cannot_say, mean.verdict);
    try testing.expect(mean.reason.?.beside_half.slower);
    try testing.expectEqual(Beside.mean, mean.reason.?.beside_half.which);

    // A slow end that moves between the rounds of one version, as the
    // eleventh slowest of 1,100 does on a quiet machine, and overlaps
    // the earlier version's: the half's word stands.
    now.init(&level, 1100);
    was.init(&level, 1100);
    for (now.actions[0..level.len], [_]u32{ 1200, 1800, 1300, 1700, 1250, 1500, 1400 }) |*a, most| {
        a.most_us = most;
    }
    for (was.actions[0..level.len], [_]u32{ 1700, 1250, 1800, 1300, 1500, 1200, 1450 }) |*a, most| {
        a.most_us = most;
    }
    try testing.expectEqual(.same, judge("a", now.rounds(), was.rounds(), null).verdict);
    // Slower in every round, though too far apart for the rule to say
    // `SLOWER` of it: not `the same` (A2e).
    for (now.actions[0..level.len], [_]u32{ 1900, 2900, 2000, 2600, 1950, 2400, 2100 }) |*a, most| {
        a.most_us = most;
    }
    const unsure = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.cannot_say, unsure.verdict);
    try testing.expect(!unsure.reason.?.beside_half.slower);
    try testing.expectEqual(Beside.most, unsure.reason.?.beside_half.which);
    was.init(&level, 1100);

    // Worse in both ways never ends better than worse in one (A2c): the
    // half 8% slower and the slow end twenty times: over --slower=10%.
    const slower_level = [_]u32{ 87, 88, 87, 89, 87, 88, 87 };
    now.init(&slower_level, 1100);
    for (now.actions[0..level.len]) |*action| action.most_us = 27_600;
    const both = [_]Row{judge("a", now.rounds(), was.rounds(), null)};
    try testing.expectEqual(.slower, both[0].verdict);
    try testing.expect(both[0].change > 10);
    try testing.expectEqual(.slower, exit_of(&both, 0.10));
    now.init(&level, 1100);
    for (now.actions[0..level.len]) |*action| action.most_us = 27_600;
    const end = [_]Row{judge("a", now.rounds(), was.rounds(), null)};
    try testing.expectEqual(27_600, end[0].reason.?.slow_end.now_us);
    try testing.expectEqual(.cannot_say, exit_of(&end, 0.10));
}

test "benchmark verdict: SLOWER names an action only when it is slower by itself too (A1)" {
    const slow = [_]u32{ 100, 101, 100, 102, 100 };
    const level = [_]u32{ 80, 81, 80, 82, 80 };
    var row = judged(&slow, &level);
    try testing.expectEqual(.slower, row.verdict);
    // By itself it is as it was: the program made it slower, not its code.
    by_itself(&row, .{ .timed = .{
        .now_half = &level,
        .was_half = &level,
        .now_mean = &level,
        .was_mean = &level,
    } });
    try testing.expectEqual(.cannot_say, row.verdict);
    try testing.expectEqual(100, row.reason.?.among.now_us);
    try testing.expectEqual(80, row.reason.?.among.itself_now_us);
    const rows = [_]Row{row};
    try testing.expectEqual(.cannot_say, exit_of(&rows, 0.10));

    // Slower by itself too, by its half or by all its requests: named.
    for ([_]bool{ true, false }) |half| {
        row = judged(&slow, &level);
        by_itself(&row, .{ .timed = .{
            .now_half = if (half) &slow else &level,
            .was_half = &level,
            .now_mean = if (half) &level else &slow,
            .was_mean = &level,
        } });
        try testing.expectEqual(.slower, row.verdict);
        try testing.expectEqual(null, row.reason);
    }

    row = judged(&slow, &level);
    by_itself(&row, .{ .untimed = .answers });
    try testing.expectEqual(.cannot_say, row.verdict);
    try testing.expectEqual(Untimed.answers, row.reason.?.itself_untimed.why);
}

test "benchmark verdict: a planted slowdown in three rounds, by fixed numbers" {
    // What the end-to-end test plants (`project_tests_benchmark_slower.zig`),
    // where the verdict is the machine's of that minute: here the times
    // are given. One action takes ten times as long, the other is as it
    // was, and the reads of both are answered at a third of the rate.
    var now: Made = .{};
    var was: Made = .{};
    now.init(&.{ 1500, 1450, 1620 }, 1200);
    was.init(&.{ 150, 145, 158 }, 1200);
    var planted = judge("list_products", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.slower, planted.verdict);
    try testing.expect(planted.change > 8.9 and planted.change < 9.1);
    by_itself(&planted, .{ .timed = .{
        .now_half = &.{ 1400, 1410, 1430 },
        .was_half = &.{ 120, 122, 125 },
        .now_mean = &.{ 1450, 1460, 1480 },
        .was_mean = &.{ 130, 131, 135 },
    } });
    try testing.expectEqual(.slower, planted.verdict);

    now.init(&.{ 160, 152, 165 }, 1200);
    was.init(&.{ 155, 150, 163 }, 1200);
    const untouched = judge("get_product", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.same, untouched.verdict);

    // A rate's times are what a request took: 333 us at 3,000 a second.
    const rate = judge_times(&.{ 990, 1000, 1010 }, &.{ 333, 330, 340 });
    var reads: Row = .{
        .action = "reads",
        .verdict = rate.verdict,
        .now = .{ .half_us = 0, .most_us = 0, .queries_us = 0 },
        .change = rate.change,
        .rate = true,
    };
    try testing.expectEqual(.slower, reads.verdict.?);

    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    var rows = [_]Row{ untouched, planted, reads };
    try testing.expectEqual(.slower, try exit_write(text.writer(), &rows, 0.50));
    try testing.expectEqualStrings(
        "Slower than --slower=50%: list_products, reads. Exit 1.\n",
        text.items,
    );
    // On a machine with no processor idle the rate is `at least`, and not
    // judged: the action is named all the same.
    reads.verdict = .cannot_say;
    rows[2] = reads;
    text.clearRetainingCapacity();
    try testing.expectEqual(.slower, try exit_write(text.writer(), &rows, 0.50));
    try testing.expectEqualStrings(
        "Slower than --slower=50%: list_products. Exit 1.\n",
        text.items,
    );
}

test "benchmark verdict: an action with too few requests does not end the command with 2" {
    var now: Made = .{};
    var was: Made = .{};
    now.init(&.{ 4000, 4000, 4000 }, 20);
    was.init(&.{ 4000, 4000, 4000 }, 20);
    const sign_in = judge("sign_in", now.rounds(), was.rounds(), null);
    try testing.expectEqual(20, sign_in.reason.?.few);
    const same = judged(&.{ 3900, 3950, 4000 }, &.{ 3920, 3980, 3940 });
    try testing.expectEqual(.fine, exit_of(&.{ sign_in, same }, 0.10));
    // No action was judged: there is nothing the 0 would be of.
    try testing.expectEqual(.cannot_say, exit_of(&.{sign_in}, 0.10));
    // Any other reason still ends it with 2.
    const close = judged(&.{ 4400, 4450, 4510 }, &.{ 4000, 4050, 4100 });
    try testing.expectEqual(.cannot_say, exit_of(&.{ sign_in, same, close }, 0.10));
}

test "benchmark verdict: each reason's words" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    for ([_]Reason{
        .{ .few = 20 },
        .absent_was,
        .{ .requests_differ = .{ .now = 6000, .was = 5788 } },
        .{ .answers_differ = .{ .status = "ok", .now = 5788, .was = 6000 } },
        .{ .rounds_apart = 0.314 },
        .{ .close = .{ .change = -0.048, .apart = 0.021, .rounds = 4 } },
        .{ .absent_now = 1000 },
        .{ .given_differ = .{ .action = "list_orders", .now = 0, .was = 1000 } },
        .{ .given_differ = .{ .action = "", .now = 1000, .was = 0 } },
        .failed,
        .{ .bytes_differ = .{ .status = "ok", .now = 12_000, .was = 610_000 } },
        .{ .beside = 212 },
        .one_round,
        .{ .slow_end = .{ .now_us = 18_400, .was_us = 600 } },
        .{ .beside_half = .{ .which = .mean, .slower = true, .now_us = 210, .was_us = 80 } },
        .{ .beside_half = .{ .which = .most, .slower = false, .now_us = 2900, .was_us = 320 } },
        .{ .beside_half = .{ .which = .mean, .slower = false, .now_us = 140, .was_us = 80 } },
        .{ .among = .{ .now_us = 100, .was_us = 80, .itself_now_us = 80, .itself_was_us = 80 } },
        .{ .itself_untimed = .{ .now_us = 100, .was_us = 80, .why = .order } },
        .{ .itself_untimed = .{ .now_us = 100, .was_us = 80, .why = .answers } },
    }) |reason| {
        try reason_write(text.writer(), reason, "3f228b72");
        try text.append('\n');
    }
    try testing.expectEqualStrings(
        \\20 requests in a round: too few, it takes 1,000
        \\3f228b72 was not asked for it, or has no such action
        \\6,000 answered in a round, was 5,788: they did not do the same work
        \\the answers differ: `ok` 5,788, was 6,000
        \\its rounds are 31.4% apart: too far to say
        \\4.8% faster, where its own rounds are 2.1% apart: too little for 4 rounds to say
        \\3f228b72 answered it 1,000 times a round, and this version never
        \\the versions were not given the same requests: list_orders 0 in a round, was 1,000
        \\the versions were not given the same requests: 1,000 reached no action in a round, was 0
        \\requests failed, and are in no time: the others may have waited behind them
        \\the answers differ: `ok` 12,000 bytes, was 610,000
        \\212 of its requests in a round were alone with the server: too few, it takes 1,000
        \\one round gives no verdict: it takes --rounds=3 or more
        \\its slow end is slower: 99 of 100 under 18.4 ms, was 0.60
        \\a few of its requests are far slower: a request 0.21 ms, was 0.08
        \\half are not slower, and the rest were in every round: 99 of 100 under 2.9 ms, was 0.32
        \\half are not slower, and the rest were in every round: a request 0.14 ms, was 0.08
        \\slower among the others (0.10 ms, was 0.08), not sent by itself (0.08 ms, was 0.08)
        \\slower among the others (0.10 ms, was 0.08); not timed by itself: requests came at once,
    ++ " or reached no action\n" ++
        \\slower among the others (0.10 ms, was 0.08); not timed by itself: it is answered
    ++ " otherwise there\n" ++
        \\
    , text.items);
}

test "benchmark verdict: what a verdict that names an action may rest on" {
    var now: Made = .{};
    var was: Made = .{};
    // F9, F5: times that hold the wait behind other requests name no
    // action, however far apart they are.
    now.init(&.{ 40_000, 41_000, 42_000 }, 6000);
    was.init(&.{ 4000, 4000, 4000 }, 6000);
    try testing.expectEqual(.slower, judge("a", now.rounds(), was.rounds(), null).verdict);
    for (now.actions[0..3]) |*action| {
        action.waited = true;
        action.alone = 212;
    }
    const beside_row = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.cannot_say, beside_row.verdict);
    try testing.expectEqual(212, beside_row.reason.?.beside);

    // F3b, ruling 3 for the round: another action's requests were not
    // the same, so this one is not judged though its own were.
    now.init(&.{ 40_000, 41_000, 42_000 }, 6000);
    const given: Reason = .{ .given_differ = .{ .action = "b", .now = 0, .was = 1000 } };
    const unjudged = judge("a", now.rounds(), was.rounds(), given);
    try testing.expectEqual(.cannot_say, unjudged.verdict);
    try testing.expectEqualStrings("b", unjudged.reason.?.given_differ.action);
    // F3: an action the earlier version answered and this one never.
    now.init(&.{ 4000, 4000, 4000 }, 0);
    const gone = judge("a", now.rounds(), was.rounds(), given);
    try testing.expectEqual(6000, gone.reason.?.absent_now);
    try testing.expectEqual(4000, gone.was.?.half_us);

    // F4, ruling 4: as many answers of the status, of far fewer bytes.
    now.init(&.{ 1000, 1000, 1000 }, 6000);
    now.statuses[0].bytes = 12_000;
    was.statuses[0].bytes = 610_000;
    const bytes = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.cannot_say, bytes.verdict);
    try testing.expectEqual(36_000, bytes.reason.?.bytes_differ.now);
    // Within one part in a hundred: a time on the page.
    now.statuses[0].bytes = 606_000;
    try testing.expectEqual(.faster, judge("a", now.rounds(), was.rounds(), null).verdict);

    // F13: one round is no verdict, though the times are the same.
    try testing.expectEqual(Reason.one_round, judged(&.{4000}, &.{4000}).reason.?);

    // F23: half of them faster, and the slow end thirty times slower.
    now.init(&.{ 2100, 2100, 2150 }, 6000);
    was.init(&.{ 4400, 4400, 4450 }, 6000);
    try testing.expectEqual(.faster, judge("a", now.rounds(), was.rounds(), null).verdict);
    for (now.actions[0..3]) |*action| action.most_us = 184_000;
    const end = judge("a", now.rounds(), was.rounds(), null);
    try testing.expectEqual(.cannot_say, end.verdict);
    try testing.expectEqual(184_000, end.reason.?.slow_end.now_us);
    try testing.expectEqual(13_200, end.reason.?.slow_end.was_us);
    // A slow end that is faster changes nothing.
    for (now.actions[0..3]) |*action| action.most_us = 100;
    try testing.expectEqual(.faster, judge("a", now.rounds(), was.rounds(), null).verdict);
}

test "benchmark verdict: a version as a whole, when no action can be named" {
    var text = std.ArrayList(u8).init(testing.allocator);
    defer text.deinit();

    // Nanoseconds a request; three rounds, a third slower every round.
    const slower = whole(&.{ 280_000, 281_000, 279_000 }, &.{ 110_000, 111_000, 112_000 }, null);
    try testing.expect(slower.whole);
    try testing.expectEqual(.slower, slower.verdict);
    try row_write(text.writer(), &slower, 13, "3f228b72");
    const same = whole(&.{ 110_000, 111_000, 112_000 }, &.{ 110_500, 111_000, 112_000 }, null);
    try testing.expectEqual(.same, same.verdict);
    try row_write(text.writer(), &same, 13, "3f228b72");
    // Not judged either when the versions were not given the same.
    const slow = [_]u32{ 280_000, 281_000, 279_000 };
    const unjudged = whole(&slow, &.{ 110_000, 111_000, 112_000 }, .failed);
    try testing.expectEqual(.cannot_say, unjudged.verdict);
    try testing.expectEqual(.cannot_say, whole(&.{280_000}, &.{110_000}, null).verdict);
    // The one version there is.
    const only = whole(&.{ 110_000, 111_000 }, null, null);
    try testing.expectEqual(null, only.verdict);
    try row_write(text.writer(), &only, 13, "");
    try testing.expectEqualStrings(
        \\SLOWER      all together 0.28 ms a request, was 0.11
        \\the same    all together 0.11 ms a request, was 0.11
        \\all together 0.11 ms a request
        \\
    , text.items);
}
