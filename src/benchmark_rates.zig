//! The most requests a second of `kissly benchmark`: what one round
//! found for the reads, the writes and the mix (`Figure`,
//! `benchmark_played.zig` finds it), the verdict over the rounds of two
//! versions, and the words.
//!
//! A figure is a rate, a rate that is `at least` (something other than
//! the server was the limit, or the server's limit was not reached), or
//! none, with its reason: a rate is given only when the answers were the
//! program's (DESIGN-3).
//!
//! The verdict is the table's (`benchmark_verdict.zig`, `judge`), on the
//! time one request took, a second over the rate: the middle of the
//! rounds, against how far the rounds of one version are apart. Before
//! it, the rulings:
//!
//! - Two versions are compared only when they were sent the same and
//!   answered the same, by action, status and bytes (rulings 3 and 4,
//!   `benchmark_counts.zig`).
//! - Two `at least` figures are never compared, and one disturbed round
//!   does not make a line `at least`: the versions ran in turn, so
//!   rounds are pairs, and the pairs with both figures exact are judged
//!   (`Set`). One `at least` figure is compared where it can only make
//!   the verdict truer: a version that is at least as fast as a figure
//!   above the other's is faster, and one whose figure is under what the
//!   other did at least is slower.
//! - Each version's most is found for itself (ruling 2): the figures
//!   are not at the same number of connections.

const std = @import("std");
const assert = std.debug.assert;

const counts = @import("benchmark_counts.zig");
const forward = @import("benchmark_forward.zig");
const requests = @import("benchmark_requests.zig");
const verdict = @import("benchmark_verdict.zig");

const Grouped = verdict.Grouped;
const Verdict = verdict.Verdict;

/// How long a pass is at the least for a rate (DESIGN-3, "Enough
/// requests"): under it the start of the pass, when the connections
/// are made and the first pages of the database read, is too much of
/// it. Measured on the example: `docs/internal/decision-user-benchmark.md`,
/// "The length of a pass".
pub const pass_ns_min = 1 * std.time.ns_per_s;

/// How many requests a pass has at the least: the table's number.
pub const pass_requests_min = verdict.requests_min;

pub const Kind = enum {
    reads,
    writes,
    mix,

    pub fn name(kind: Kind) []const u8 {
        return switch (kind) {
            .reads => "reads",
            .writes => "writes",
            .mix => "the mix",
        };
    }

    /// The requests of the kind, as a pass's are called.
    fn played(kind: Kind) []const u8 {
        return switch (kind) {
            .reads => "reads",
            .writes => "writes",
            .mix => "requests",
        };
    }

    pub fn which(kind: Kind) counts.Which {
        return switch (kind) {
            .reads => .reads,
            .writes => .writes,
            .mix => .all,
        };
    }
};

/// Why a rate is the least the server does, and not the most.
pub const AtLeast = union(enum) {
    /// The sender's thread used most of a processor.
    sender,
    /// The machine has under three processors.
    machine_small,
    /// No processor was idle while the pass ran.
    machine_busy,
    /// Still rising at the most connections the server takes.
    rising_server,
    /// As many connections as the program had visitors, and not flat.
    rising_visitors,
    /// With more connections the answers were not the program's: the
    /// first that differed, or none when requests failed.
    answers: struct { connections: u32, difference: ?counts.Difference },
    /// With more connections the pass was too short.
    short: u32,
};

/// Why there is no rate.
pub const Reason = union(enum) {
    unkept: forward.Unkept,
    /// The program sent no request of the kind.
    none,
    /// An action a GET reaches and another method too.
    both: []const u8,
    /// The program opened a live page's stream.
    stream,
    /// The answers were not the program's.
    answers: counts.Difference,
    /// Requests the server gave up on, or did not answer.
    failed: u64,
    /// Too few requests in a pass.
    few: u64,
    /// A pass of so many requests took so long.
    short: struct { requests: u64, ns: u64 },
};

pub const Rate = struct {
    per_second: u64,
    connections: u32,
    /// The requests of one pass.
    requests: u64,
    at_least: ?AtLeast = null,
    /// What the server answered in one pass: by this two versions are
    /// held against each other.
    answers: []const counts.Count = &.{},
};

pub const Figure = union(enum) {
    rate: Rate,
    cannot_say: Reason,
};

/// One round's three figures of one version.
pub const Rates = struct {
    reads: Figure,
    writes: Figure,
    mix: Figure,

    pub fn of(rates: *const Rates, kind: Kind) *const Figure {
        return switch (kind) {
            .reads => &rates.reads,
            .writes => &rates.writes,
            .mix => &rates.mix,
        };
    }
};

/// A rate from a pass: `answered` requests in `ns`.
pub fn per_second(answered: u64, ns: u64) u64 {
    assert(ns > 0);
    return @intCast(@as(u128, answered) * std.time.ns_per_s / ns);
}

// ---------------------------------------------------------------------
// One line: a kind over the rounds, of one version or of two.
// ---------------------------------------------------------------------

/// The reasons that figures are `at least`, over several rounds.
const Whys = std.EnumSet(std.meta.Tag(AtLeast));

/// How many of a version's rounds are `at least`, and why.
const Least = struct {
    count: u32,
    rounds: u32,
    whys: Whys,

    fn all(found: Least) bool {
        assert(found.count <= found.rounds);
        return found.count == found.rounds;
    }
};

fn least_of(figures: []const Figure) Least {
    assert(figures.len > 0);
    assert(figures.len <= verdict.rounds_max);
    var found: Least = .{ .count = 0, .rounds = @intCast(figures.len), .whys = .{} };
    for (figures) |figure| {
        const at_least = figure.rate.at_least orelse continue;
        found.count += 1;
        found.whys.insert(at_least);
    }
    assert((found.count == 0) == (found.whys.count() == 0));
    return found;
}

/// Why two versions' figures are not held against each other.
pub const Apart = union(enum) {
    /// The earlier version has no rate.
    was: Reason,
    /// They were not sent the same, or did not answer the same.
    versions: counts.Difference,
    /// No round has both figures exact, and the verdict would lean on
    /// one that is `at least`.
    at_least: struct { was: Rate, now_least: Least, was_least: Least },
    /// Of several rounds, one has both figures exact.
    one_left: Rate,
    /// The table's reasons, of the rates.
    table: verdict.Reason,
};

/// The rounds a figure is of, when it is not of all of them.
const Part = struct {
    counted: u32,
    rounds: u32,
    /// Why the others were `at least`.
    others: Whys,
};

pub const Line = struct {
    kind: Kind,
    /// Null: there is no earlier version, or this version has no rate.
    verdict: ?Verdict,
    said: union(enum) {
        /// The middle of the rounds. `was` with `SLOWER` and `faster`.
        rate: struct { now: Rate, was: ?struct { rate: Rate, least: Least } },
        cannot_say: Reason,
        apart: struct { now: Rate, why: Apart },
    },
    /// This version's time for a request over the earlier one's, less
    /// one: what `--slower` is held against.
    change: f64 = 0,
    /// With more than one round: the round the reason is of.
    round: u32 = 0,
    part: ?Part = null,
};

fn rate_before(_: void, a: Rate, b: Rate) bool {
    return a.per_second < b.per_second;
}

/// The middle of some rounds' figures, which are sorted. It is `at
/// least` when any of them is: the middle of figures that may each be
/// higher is one that may be higher.
fn middle_of(rates: []Rate) Rate {
    assert(rates.len > 0);
    assert(rates.len <= verdict.rounds_max);
    std.mem.sort(Rate, rates, {}, rate_before);
    var middle = rates[rates.len / 2];
    if (rates.len % 2 == 0) {
        const lower = rates[rates.len / 2 - 1].per_second;
        middle.per_second = lower + (middle.per_second - lower) / 2;
    }
    if (middle.at_least != null) return middle;
    for (rates) |rate| {
        if (rate.at_least == null) continue;
        middle.at_least = rate.at_least;
        middle.connections = rate.connections;
        break;
    }
    return middle;
}

/// What the rounds of one version say together. The first round with no
/// rate decides. Else the middle of the exact rounds, unless the middle
/// of all of them, taken at their least, is above every exact one: then
/// the exact ones are not what the version does, and that middle is
/// said, as `at least`.
const Together = union(enum) {
    rate: struct { middle: Rate, part: ?Part },
    cannot_say: struct { reason: Reason, round: u32 },
};

fn together(figures: []const Figure) Together {
    assert(figures.len > 0);
    assert(figures.len <= verdict.rounds_max);
    var rates: [verdict.rounds_max]Rate = undefined;
    var exact_rates: [verdict.rounds_max]Rate = undefined;
    var exact_count: u32 = 0;
    for (figures, 0..) |figure, index| {
        switch (figure) {
            .cannot_say => |reason| return .{ .cannot_say = .{
                .reason = reason,
                .round = @intCast(index + 1),
            } },
            .rate => |rate| {
                rates[index] = rate;
                if (rate.at_least != null) continue;
                exact_rates[exact_count] = rate;
                exact_count += 1;
            },
        }
    }
    const all = middle_of(rates[0..figures.len]);
    if (exact_count == 0) return .{ .rate = .{ .middle = all, .part = null } };
    const middle = middle_of(exact_rates[0..exact_count]);
    assert(middle.at_least == null);
    // Sorted by `middle_of`: the last is the highest.
    if (all.per_second > exact_rates[exact_count - 1].per_second) {
        assert(all.at_least != null);
        return .{ .rate = .{ .middle = all, .part = null } };
    }
    const part: ?Part = if (exact_count == figures.len) null else .{
        .counted = exact_count,
        .rounds = @intCast(figures.len),
        .others = least_of(figures).whys,
    };
    return .{ .rate = .{ .middle = middle, .part = part } };
}

/// One kind of the one version there is.
pub fn alone(kind: Kind, now: []const Figure) Line {
    return switch (together(now)) {
        .rate => |rate| .{ .kind = kind, .verdict = null, .said = .{
            .rate = .{ .now = rate.middle, .was = null },
        }, .part = rate.part },
        .cannot_say => |none| .{
            .kind = kind,
            .verdict = null,
            .said = .{ .cannot_say = none.reason },
            .round = if (now.len > 1) none.round else 0,
        },
    };
}

/// The time of one request, in nanoseconds, as the table's verdict
/// takes a time (its unit is not looked at).
fn request_ns(rate: Rate) u32 {
    return @intCast(@min(std.time.ns_per_s / @max(rate.per_second, 1), std.math.maxInt(u32)));
}

/// The rounds a verdict is of. A round is a pair, as the versions ran in
/// turn, and it is left out or counted as a pair. What each set may say:
///
/// - `both_exact`: every verdict.
/// - `now_exact`, whatever the earlier one's: slower alone. The earlier
///   version's most is its figure or above it, so this one is as much
///   slower or more. Not faster or the same: that leans on the earlier
///   version doing no more than its least.
/// - `was_exact`, whatever this one's: faster alone, the same way about.
///
/// The first is asked first, as a disturbed round's low `at least` makes
/// the other two say less than there is. They are asked when it says
/// nothing: too few pairs are exact, or they are too close for so few.
const Set = enum {
    both_exact,
    now_exact,
    was_exact,

    fn has(set: Set, now: Figure, was: Figure) bool {
        const now_is = now.rate.at_least == null;
        const was_is = was.rate.at_least == null;
        return switch (set) {
            .both_exact => now_is and was_is,
            .now_exact => now_is,
            .was_exact => was_is,
        };
    }

    fn may_say(set: Set, said: Verdict) bool {
        return switch (set) {
            .both_exact => said != .cannot_say,
            .now_exact => said == .slower,
            .was_exact => said == .faster,
        };
    }
};

/// What one set of the rounds says.
const Judged = struct {
    now: Rate,
    was: Rate,
    verdict: Verdict,
    /// With `cannot_say`.
    reason: ?verdict.Reason,
    change: f64,
    count: u32,
    part: ?Part,
};

/// The table's verdict on each round's time for one request, of the
/// rounds in the set. Null: no round is in it.
fn judge_set(set: Set, kind: Kind, now: []const Figure, was: []const Figure) ?Judged {
    assert(now.len == was.len);
    assert(now.len <= verdict.rounds_max);
    var rates: [2][verdict.rounds_max]Rate = undefined;
    var actions: [2][verdict.rounds_max]requests.Action = undefined;
    var rounds: [2][verdict.rounds_max]?*const requests.Action = undefined;
    var others: Whys = .{};
    var count: u32 = 0;
    for (now, was) |now_figure, was_figure| {
        const pair = [2]Rate{ now_figure.rate, was_figure.rate };
        if (!set.has(now_figure, was_figure)) {
            for (pair) |rate| if (rate.at_least) |at_least| others.insert(at_least);
            continue;
        }
        for (pair, 0..) |rate, version| {
            rates[version][count] = rate;
            actions[version][count] = .{
                .name = kind.name(),
                // Not how many it answered: a slower version answers
                // fewer whole passes in the same time, and that is the
                // difference to say, not a reason to say nothing. That
                // both were sent the same is held by `judge`, by the
                // answers.
                .count = verdict.requests_min,
                .alone = verdict.requests_min,
                .half_us = request_ns(rate),
                .most_us = 0,
                .queries_half_us = 0,
                .statuses = &.{},
            };
            rounds[version][count] = &actions[version][count];
        }
        count += 1;
    }
    if (count == 0) return null;
    const row = verdict.judge(kind.name(), rounds[0][0..count], rounds[1][0..count], null);
    var judged: Judged = .{
        .now = middle_of(rates[0][0..count]),
        .was = middle_of(rates[1][0..count]),
        .verdict = row.verdict.?,
        .reason = row.reason,
        .change = row.change,
        .count = count,
        .part = null,
    };
    if (count == now.len) return judged;
    assert(others.count() > 0);
    judged.part = .{ .counted = count, .rounds = @intCast(now.len), .others = others };
    if (judged.verdict == .cannot_say) return judged;
    if (left_out_against(set, now, was, judged.verdict, count)) |apart| {
        judged.verdict = .cannot_say;
        judged.reason = .{ .rounds_apart = apart };
    }
    return judged;
}

/// The time of a request in a version's fastest and slowest round.
const Extent = struct {
    fastest_ns: u32 = std.math.maxInt(u32),
    slowest_ns: u32 = 0,

    fn apart(extent: Extent) f64 {
        assert(extent.fastest_ns <= extent.slowest_ns);
        return over(extent.slowest_ns, extent.fastest_ns);
    }
};

fn over(slow_ns: u32, fast_ns: u32) f64 {
    const fast: f64 = @floatFromInt(@max(fast_ns, 1));
    return @as(f64, @floatFromInt(@max(slow_ns, 1))) / fast - 1.0;
}

/// Whether the rounds left out speak against a verdict of the others:
/// how far a version's rounds are apart with them, or null when they do
/// not. A round that was at least three times as fast as those counted
/// is not nothing: the version can do that. So every figure is held to
/// be as fast as it says, and one that is exact, or was counted, as slow
/// too; a low one that is `at least` says nothing. The rules are the
/// table's, on these ends.
fn left_out_against(
    set: Set,
    now: []const Figure,
    was: []const Figure,
    said: Verdict,
    count: u32,
) ?f64 {
    assert(said != .cannot_say);
    assert(count > 0);
    assert(count < now.len);
    var extents: [2]Extent = .{ .{}, .{} };
    for (now, was) |now_figure, was_figure| {
        const counted = set.has(now_figure, was_figure);
        for ([2]Rate{ now_figure.rate, was_figure.rate }, &extents) |rate, *extent| {
            const time_ns = request_ns(rate);
            extent.fastest_ns = @min(extent.fastest_ns, time_ns);
            if (!counted and rate.at_least != null) continue;
            extent.slowest_ns = @max(extent.slowest_ns, time_ns);
        }
    }
    const apart = @max(extents[0].apart(), extents[1].apart());
    const gap = switch (said) {
        .slower => over(extents[0].fastest_ns, extents[1].slowest_ns),
        .faster => over(extents[1].fastest_ns, extents[0].slowest_ns),
        .same => return if (apart > verdict.apart_max) apart else null,
        .cannot_say => unreachable,
    };
    // The counted rounds were enough for a verdict: it is not null.
    return if (gap > verdict.separation_min(count, apart).?) null else apart;
}

/// One kind of this version against the earlier one's.
pub fn judge(kind: Kind, now: []const Figure, was: []const Figure) Line {
    assert(now.len == was.len);
    assert(now.len <= verdict.rounds_max);
    const now_rate = switch (together(now)) {
        .rate => |rate| rate.middle,
        .cannot_say => |none| return .{
            .kind = kind,
            .verdict = .cannot_say,
            .said = .{ .cannot_say = none.reason },
            .round = if (now.len > 1) none.round else 0,
        },
    };
    var line: Line = .{ .kind = kind, .verdict = .cannot_say, .said = undefined };
    const was_rate = switch (together(was)) {
        .rate => |rate| rate.middle,
        .cannot_say => |none| {
            line.said = .{ .apart = .{ .now = now_rate, .why = .{ .was = none.reason } } };
            line.round = if (now.len > 1) none.round else 0;
            return line;
        },
    };
    // Rulings 3 and 4, round by round: the two ran in turn.
    for (now, was, 0..) |now_figure, was_figure, index| {
        const difference = counts.differ(
            now_figure.rate.answers,
            was_figure.rate.answers,
            .all,
            1,
            true,
        ) orelse continue;
        line.said = .{ .apart = .{ .now = now_rate, .why = .{ .versions = difference } } };
        line.round = if (now.len > 1) @intCast(index + 1) else 0;
        return line;
    }
    const least_was = least_of(was);
    if (judge_rounds(kind, now, was)) |judged| {
        line.change = judged.change;
        line.part = judged.part;
        line.verdict = judged.verdict;
        const changed = judged.verdict == .slower or judged.verdict == .faster;
        line.said = if (judged.verdict != .cannot_say) .{ .rate = .{
            .now = judged.now,
            .was = if (changed) .{ .rate = judged.was, .least = least_was } else null,
        } } else .{ .apart = .{
            .now = judged.now,
            .why = if (judged.count == 1 and now.len > 1)
                .{ .one_left = judged.was }
            else
                .{ .table = judged.reason.? },
        } };
        return line;
    }
    line.said = .{ .apart = .{ .now = now_rate, .why = .{ .at_least = .{
        .was = was_rate,
        .now_least = least_of(now),
        .was_least = least_was,
    } } } };
    return line;
}

/// The set of rounds that gives a verdict, or else the one whose reason
/// for none is said. Null: no pair is exact, and it is the figures that
/// are `at least` that keep the versions from being compared.
fn judge_rounds(kind: Kind, now: []const Figure, was: []const Figure) ?Judged {
    const exact_pairs = judge_set(.both_exact, kind, now, was);
    if (exact_pairs) |judged| {
        if (judged.verdict != .cannot_say) return judged;
    }
    var unsaid = exact_pairs;
    for ([_]Set{ .now_exact, .was_exact }) |set| {
        const judged = judge_set(set, kind, now, was) orelse continue;
        if (set.may_say(judged.verdict)) return judged;
        // Its own reason, when it is not the `at least` that is in the
        // way: rounds too far apart, in the direction the set may say.
        const direction: Verdict = if (judged.change > 0) .slower else .faster;
        if (unsaid == null and judged.count > 1 and judged.verdict == .cannot_say and
            set.may_say(direction)) unsaid = judged;
    }
    return unsaid;
}

/// The line as a row of the table's, for how the command ends
/// (`verdict.exit_write`): its name, its verdict and its change.
pub fn row_of(line: *const Line) verdict.Row {
    return .{
        .action = line.kind.name(),
        .verdict = line.verdict,
        .now = .{ .half_us = 0, .most_us = 0, .queries_us = 0 },
        .change = line.change,
        .rate = true,
    };
}

// ---------------------------------------------------------------------
// The words.
// ---------------------------------------------------------------------

/// Seconds with one digit after the point, of nanoseconds: cut, not
/// rounded, so that a pass just under the least is not said to be it.
const Seconds = struct {
    ns: u64,

    pub fn format(time: Seconds, comptime _: []const u8, _: anytype, writer: anytype) !void {
        const tenths = time.ns / (std.time.ns_per_s / 10);
        try writer.print("{d}.{d}", .{ tenths / 10, tenths % 10 });
    }
};

const indent = "              ";

fn connections_write(writer: anytype, connections: u32) !void {
    try writer.print("at {d} connection{s}", .{ connections, if (connections == 1) "" else "s" });
}

fn difference_write(writer: anytype, difference: counts.Difference) !void {
    if (difference.of_bytes()) {
        try writer.print("{s} `{s}` {} bytes, was {}", .{
            difference.action,                    difference.status,
            Grouped{ .value = difference.bytes }, Grouped{ .value = difference.bytes_was },
        });
    } else {
        try writer.print("{s} `{s}` {}, was {}", .{
            difference.action,                    difference.status,
            Grouped{ .value = difference.count }, Grouped{ .value = difference.count_was },
        });
    }
}

fn reason_write(writer: anytype, kind: Kind, reason: Reason) !void {
    switch (reason) {
        .unkept => |unkept| switch (unkept) {
            .too_many => try writer.print("too much to keep: over {} requests in a round", .{
                Grouped{ .value = forward.requests_max },
            }),
            .too_much => try writer.print("too much to keep: over {d} MiB of requests in a " ++
                "round", .{forward.kept_bytes_max / (1024 * 1024)}),
            .unframed => try writer.writeAll("a request's end could not be told (a body in " ++
                "chunks, two lengths): it was passed on and not kept"),
        },
        .none => try writer.writeAll(switch (kind) {
            .reads => "the program sent no GET",
            .writes => "the program sent nothing but GETs",
            .mix => "no request of the program was kept",
        }),
        .both => |action| try writer.print("{s} is reached by GET and by another method: its " ++
            "answers are neither reads nor writes", .{action}),
        .stream => try writer.writeAll("the program opened a live page's stream, which is not " ++
            "played"),
        .answers => |difference| {
            try writer.writeAll("the answers were not the program's: ");
            try difference_write(writer, difference);
        },
        .failed => |count| try writer.print("{} request{s} failed when played", .{
            Grouped{ .value = count }, if (count == 1) "" else "s",
        }),
        .few => |count| try writer.print("{} {s} in a round: too few, it takes {}", .{
            Grouped{ .value = count }, kind.played(), Grouped{ .value = pass_requests_min },
        }),
        .short => |short| try writer.print("{} {s} were played in {} s, and a rate needs {} s: " ++
            "send about {d} times as many", .{
            Grouped{ .value = short.requests },
            kind.played(),
            Seconds{ .ns = short.ns },
            Seconds{ .ns = pass_ns_min },
            // Twice as many at the least: one more time is no advice.
            @max(2, (pass_ns_min + short.ns - 1) / @max(short.ns, 1)),
        }),
    }
}

/// The second line of a reason that has one.
fn reason_more_write(writer: anytype, reason: Reason) !void {
    switch (reason) {
        .answers, .failed => try writer.writeAll(indent ++ "no rate is given for answers the " ++
            "program did not get\n"),
        else => {},
    }
}

/// Of one round, with its connections.
fn at_least_write(writer: anytype, rate: Rate, at_least: AtLeast) !void {
    try connections_write(writer, rate.connections);
    try writer.writeAll(": ");
    switch (at_least) {
        .answers => |answers| try writer.print("with {d}, the answers were not the program's", .{
            answers.connections,
        }),
        .short => |connections| try writer.print("with {d}, the pass was under {} s", .{
            connections, Seconds{ .ns = pass_ns_min },
        }),
        else => try writer.writeAll(why(at_least)),
    }
}

/// Of any number of rounds, whose connections may differ.
fn why(at_least: std.meta.Tag(AtLeast)) []const u8 {
    return switch (at_least) {
        .sender => "Kissly's sender was the slow part",
        .machine_small => "this machine has under three processors",
        .machine_busy => "no processor of this machine was idle",
        .rising_server => "still rising at the most the server takes",
        .rising_visitors => "the program had no more visitors",
        .answers => "with more connections the answers were not the program's",
        .short => "with more connections the pass was too short",
    };
}

fn whys_write(writer: anytype, whys: Whys) !void {
    assert(whys.count() > 0);
    var iterator = whys.iterator();
    var first = true;
    // Bounded by the reasons there are.
    while (iterator.next()) |at_least| {
        if (!first) try writer.writeAll(", or ");
        try writer.writeAll(why(at_least));
        first = false;
    }
}

/// Which rounds a figure is of, when not of all.
fn part_write(writer: anytype, part: Part) !void {
    assert(part.counted > 0);
    assert(part.counted < part.rounds);
    try writer.print(" ({d} of {d} rounds; in the other{s} ", .{
        part.counted, part.rounds, if (part.rounds - part.counted == 1) "" else "s",
    });
    try whys_write(writer, part.others);
    try writer.writeByte(')');
}

/// Why a version's figure is `at least`.
fn least_write(writer: anytype, found: Least) !void {
    assert(found.count > 0);
    if (found.all()) {
        try writer.writeAll(" is at least, as ");
    } else {
        try writer.print(" was at least in {d} of {d} rounds, as ", .{ found.count, found.rounds });
    }
    try whys_write(writer, found.whys);
}

/// Under two figures that are not compared: why each is `at least`. Two
/// that are, for one reason, and far apart, are worth a look: that is no
/// verdict, as the earlier version may do no more and this one may.
fn uncompared_write(writer: anytype, line: *const Line, against: []const u8) !void {
    const now = line.said.apart.now;
    const found = line.said.apart.why.at_least;
    assert(found.now_least.count + found.was_least.count > 0);
    try writer.writeAll(indent);
    if (found.now_least.all() and found.was_least.all() and
        found.now_least.whys.eql(found.was_least.whys))
    {
        try writer.writeAll("both are at least, as ");
        try whys_write(writer, found.now_least.whys);
        if (now.per_second < found.was.per_second / 2) {
            const tenths = found.was.per_second * 10 / @max(now.per_second, 1);
            assert(tenths >= 20);
            try writer.print("; this version's is {d}.{d} times lower: look at it", .{
                tenths / 10, tenths % 10,
            });
        }
        return writer.writeByte('\n');
    }
    if (found.now_least.count > 0) {
        try writer.writeAll("this version's");
        try least_write(writer, found.now_least);
        if (found.was_least.count > 0) try writer.writeAll("; ");
    }
    if (found.was_least.count > 0) {
        try writer.print("{s}'s", .{against});
        try least_write(writer, found.was_least);
    }
    try writer.writeByte('\n');
}

fn rate_write(writer: anytype, rate: Rate) !void {
    if (rate.at_least != null) try writer.writeAll("at least ");
    try writer.print("{} a second", .{Grouped{ .value = rate.per_second }});
}

/// The widest verdict, `cannot say`, and two spaces; the widest kind,
/// `the mix`, and three.
const verdict_width = 12;
const kind_width = 10;

/// One line, and the lines under it. `against` is the earlier version
/// as it is said, when there is one; `workers` whether the round asked
/// for workers, which a benchmark does not run (ruling 8).
pub fn line_write(writer: anytype, line: *const Line, against: []const u8, workers: bool) !void {
    assert(line.round == 0 or line.part == null);
    // One version has no verdict, and a line of it with no figure is
    // begun as against another: a reason alone reads as a figure.
    const said_word: ?[]const u8 = if (line.verdict) |said|
        said.word()
    else if (line.said == .cannot_say)
        Verdict.cannot_say.word()
    else
        null;
    if (said_word) |word| {
        try writer.writeAll(word);
        try writer.writeByteNTimes(' ', verdict_width - word.len);
    }
    try writer.writeAll(line.kind.name());
    try writer.writeByteNTimes(' ', kind_width - line.kind.name().len);
    switch (line.said) {
        .rate => |said| {
            try rate_write(writer, said.now);
            if (said.was) |was| try was_write(writer, was.rate);
            if (said.now.at_least) |at_least| {
                try writer.writeAll("      ");
                try at_least_write(writer, said.now, at_least);
            }
        },
        .cannot_say => |reason| try reason_write(writer, line.kind, reason),
        .apart => try apart_write(writer, line, against),
    }
    if (line.part) |part| try part_write(writer, part);
    if (line.round != 0) try writer.print(" (round {d})", .{line.round});
    try writer.writeByte('\n');
    try more_write(writer, line, against, workers);
}

fn was_write(writer: anytype, was: Rate) !void {
    try writer.print(", was {s}{}", .{
        if (was.at_least != null) "at least " else "", Grouped{ .value = was.per_second },
    });
}

/// Why the two versions are not held against each other.
fn apart_write(writer: anytype, line: *const Line, against: []const u8) !void {
    const apart = line.said.apart;
    switch (apart.why) {
        .was => |reason| {
            try writer.print("{s}: ", .{against});
            try reason_write(writer, line.kind, reason);
        },
        .versions => |difference| {
            try writer.print("{s} was not sent the same, or did not answer the same: ", .{
                against,
            });
            try difference_write(writer, difference);
        },
        .at_least => |earlier| {
            try rate_write(writer, apart.now);
            try was_write(writer, earlier.was);
            try writer.writeAll(": a figure that is at least is not held against another");
        },
        .one_left => |was| {
            try rate_write(writer, apart.now);
            try was_write(writer, was);
            try writer.writeAll(": one round gives no verdict");
        },
        .table => |reason| {
            try rate_write(writer, apart.now);
            try writer.writeAll(": ");
            try verdict.reason_write(writer, reason, against);
        },
    }
}

/// The lines under a line.
fn more_write(writer: anytype, line: *const Line, against: []const u8, workers: bool) !void {
    const rate = switch (line.said) {
        .rate => |said| said.now,
        .apart => |apart| apart.now,
        .cannot_say => |reason| return reason_more_write(writer, reason),
    };
    switch (line.said) {
        .rate => |said| if (said.was) |was| if (was.rate.at_least != null) {
            try writer.print(indent ++ "{s}'s", .{against});
            try least_write(writer, was.least);
            try writer.writeByte('\n');
        },
        .apart => |apart| switch (apart.why) {
            .at_least => try uncompared_write(writer, line, against),
            .table => if (rate.at_least) |at_least| {
                try writer.writeAll(indent);
                try at_least_write(writer, rate, at_least);
                try writer.writeByte('\n');
            },
            .was, .versions, .one_left => {},
        },
        .cannot_say => unreachable,
    }
    if (rate.at_least) |at_least| switch (at_least) {
        .answers => |answers| if (answers.difference) |difference| {
            try writer.writeAll(indent);
            try difference_write(writer, difference);
            try writer.writeAll(". One visitor needs what another made: put it in --rows\n");
        },
        else => {},
    };
    if (line.kind == .mix and workers) {
        try writer.writeAll(indent ++ "workers were not run, and their failure actions were\n");
    }
}

pub const heading = "The most this machine served, your program's requests played back by " ++
    "Kissly:\n";
pub const footing = "These are this machine's figures, with the load made on it too. Your " ++
    "server has its own.\n";

// ---------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------

const testing = std.testing;
const PRNG = @import("stdx").PRNG;

fn exact(rate: u64) Figure {
    return .{ .rate = .{ .per_second = rate, .connections = 4, .requests = 6000 } };
}

/// Five rounds, each exact.
fn exacts(rates: [5]u64) [5]Figure {
    var figures: [5]Figure = undefined;
    for (&figures, rates) |*figure, rate| figure.* = exact(rate);
    return figures;
}

/// 3,000 lists of orders, of `bytes` together.
fn listed(bytes: u64) counts.Count {
    return .{
        .action = "list_orders",
        .status = "ok",
        .method = .get,
        .count = 3000,
        .bytes = bytes,
    };
}

fn least(rate: u64, at_least: AtLeast) Figure {
    return .{ .rate = .{
        .per_second = rate,
        .connections = 16,
        .requests = 6000,
        .at_least = at_least,
    } };
}

fn written(line: Line, against: []const u8, workers: bool) ![]const u8 {
    const Buffer = struct {
        var bytes: [1024]u8 = undefined;
    };
    var stream = std.io.fixedBufferStream(&Buffer.bytes);
    try line_write(stream.writer(), &line, against, workers);
    return stream.getWritten();
}

test "benchmark rates: the same, slower and faster, by the table's rule" {
    const was = exacts(.{ 14_800, 14_700, 14_900, 14_850, 14_750 });
    const slower = exacts(.{ 2_900, 2_950, 2_880, 2_910, 2_890 });
    const line = judge(.reads, &slower, &was);
    try testing.expectEqual(Verdict.slower, line.verdict.?);
    // The time of a request is five times the earlier one's.
    try testing.expect(line.change > 4.0);
    try testing.expectEqualStrings(
        "SLOWER      reads     2,900 a second, was 14,800\n",
        try written(line, "3f228b72", false),
    );
    const faster = judge(.reads, &was, &slower);
    try testing.expectEqual(Verdict.faster, faster.verdict.?);
    try testing.expect(faster.change < 0);

    const same = judge(.writes, &was, &was);
    try testing.expectEqual(Verdict.same, same.verdict.?);
    try testing.expectEqualStrings(
        "the same    writes    14,800 a second\n",
        try written(same, "3f228b72", false),
    );
    // The mix says that workers were not run, when any was asked for.
    const mix = judge(.mix, &was, &was);
    try testing.expectEqualStrings(
        "the same    the mix   14,800 a second\n" ++
            "              workers were not run, and their failure actions were\n",
        try written(mix, "3f228b72", true),
    );
    try testing.expectEqualStrings(
        "the mix   14,800 a second\n",
        try written(alone(.mix, &was), "", false),
    );
    // Two rounds never say slower: the table's rule.
    const two = judge(.reads, slower[0..2], was[0..2]);
    try testing.expectEqual(Verdict.cannot_say, two.verdict.?);
    try testing.expect(two.said.apart.why == .table);
    // The row for how the command ends carries the verdict and the change.
    try testing.expectEqual(Verdict.slower, row_of(&line).verdict.?);
    try testing.expectEqualStrings("reads", row_of(&line).action);
}

test "benchmark rates: a version against itself is never slower, a planted slowdown always" {
    // One seed, as the table's test of the same rule: no rule makes it
    // never (`benchmark_verdict.zig`, `separation_min`: rounds that were
    // each slowed alike look as a slower version does), and with a seed
    // drawn at each run this failed one run in sixteen, on a draw of
    // four rounds (2026-12-30). None in these 20,000 is what it holds.
    var prng = PRNG.from_seed(0x6b6973736c79);
    const draws: u32 = 20_000;
    for (0..draws) |_| {
        const rounds = prng.range_inclusive(u32, 1, 9);
        const rate = prng.range_inclusive(u32, 200, 60_000);
        // Each round up to a twentieth either way: a quiet machine's
        // passes are within 3%.
        var now: [9]Figure = undefined;
        var was: [9]Figure = undefined;
        var slow: [9]Figure = undefined;
        for (0..rounds) |index| {
            now[index] = exact(rate * prng.range_inclusive(u32, 950, 1050) / 1000);
            was[index] = exact(rate * prng.range_inclusive(u32, 950, 1050) / 1000);
            slow[index] = exact(now[index].rate.per_second / 4);
        }
        const itself = judge(.reads, now[0..rounds], was[0..rounds]);
        errdefer std.debug.print("\n{d} rounds at {d}: {any}\n", .{ rounds, rate, itself.verdict });
        try testing.expect(itself.verdict.? != .slower);
        try testing.expect(itself.verdict.? != .faster);
        const planted = judge(.reads, slow[0..rounds], was[0..rounds]);
        if (rounds >= 3) try testing.expectEqual(Verdict.slower, planted.verdict.?);
    }
}

test "benchmark rates: a slower version answered fewer requests in its passes, and is SLOWER" {
    // Reads are played for a second: at a quarter of the rate, a quarter
    // of the requests. Found by the end-to-end test of a planted
    // slowdown: the count was taken for the requests the versions were
    // given, and the line was `cannot say`.
    const was = exacts(.{ 24_000, 24_100, 23_900, 24_050, 23_950 });
    var now = exacts(.{ 6_000, 6_020, 5_990, 6_010, 6_000 });
    for (&now) |*figure| figure.rate.requests = 1500;
    try testing.expectEqual(Verdict.slower, judge(.reads, &now, &was).verdict.?);
    try testing.expectEqual(Verdict.faster, judge(.reads, &was, &now).verdict.?);
}

test "benchmark rates: a figure that is at least, and what it is held against" {
    const was = exacts(.{ 3_000, 3_050, 2_950, 3_010, 2_990 });
    const sender = least(21_400, .sender);
    const high = [_]Figure{ sender, sender, sender, sender, sender };
    // At least seven times the earlier figure: faster, whatever its most.
    const faster = judge(.reads, &high, &was);
    try testing.expectEqual(Verdict.faster, faster.verdict.?);
    try testing.expectEqualStrings(
        "faster      reads     at least 21,400 a second, was 3,000      at 16 connections: " ++
            "Kissly's sender was the slow part\n",
        try written(faster, "3f228b72", false),
    );
    // The other way about it is slower than the least the earlier did,
    // whatever its most.
    const slower = judge(.reads, &was, &high);
    try testing.expectEqual(Verdict.slower, slower.verdict.?);
    try testing.expectEqualStrings(
        "SLOWER      reads     3,000 a second, was at least 21,400\n" ++
            "              3f228b72's is at least, as Kissly's sender was the slow part\n",
        try written(slower, "3f228b72", false),
    );
    // A figure that is at least and under the earlier one may be over
    // it in truth: nothing is said.
    const low = least(3_000, .sender);
    const exact_high = exacts(.{ 21_400, 21_300, 21_500, 21_400, 21_450 });
    const leaning = judge(.reads, &.{ low, low, low, low, low }, &exact_high);
    try testing.expectEqual(Verdict.cannot_say, leaning.verdict.?);
    try testing.expectEqualStrings(
        "cannot say  reads     at least 3,000 a second, was 21,400: a figure that is at least " ++
            "is not held against another\n" ++
            "              this version's is at least, as Kissly's sender was the slow part\n",
        try written(leaning, "3f228b72", false),
    );
    // Two that are at least are never held against each other.
    const both = judge(.reads, &high, &high);
    try testing.expectEqual(Verdict.cannot_say, both.verdict.?);
    try testing.expect(both.said.apart.why.at_least.was.at_least != null);

    const difference: counts.Difference = .{
        .action = "create_order",
        .status = "ok",
        .count = 5788,
        .count_was = 6000,
        .bytes = 0,
        .bytes_was = 0,
    };
    var answers = exact(3_100);
    answers.rate.connections = 1;
    answers.rate.at_least = .{ .answers = .{ .connections = 2, .difference = difference } };
    try testing.expectEqualStrings(
        "writes    at least 3,100 a second      at 1 connection: with 2, the answers were not " ++
            "the program's\n" ++
            "              create_order `ok` 5,788, was 6,000. One visitor needs what another " ++
            "made: put it in --rows\n",
        try written(alone(.writes, &.{answers}), "", false),
    );
    for ([_]struct { AtLeast, []const u8 }{
        .{ .machine_small, "this machine has under three processors" },
        .{ .machine_busy, "no processor of this machine was idle" },
        .{ .rising_server, "still rising at the most the server takes" },
        .{ .rising_visitors, "the program had no more visitors" },
        .{ .{ .short = 8 }, "with 8, the pass was under 1.0 s" },
    }) |case| {
        const text = try written(alone(.mix, &.{least(900, case[0])}), "", false);
        errdefer std.debug.print("\n{s}\n", .{text});
        try testing.expect(std.mem.endsWith(u8, text[0 .. text.len - 1], case[1]));
    }
}

test "benchmark rates: one round that is at least does not make the line so" {
    const busy = least(400, .machine_busy);
    var now: [7]Figure = @splat(exact(1_599));
    var was: [7]Figure = @splat(exact(11_996));
    // A round of each disturbed, and not the same one: five pairs.
    now[2] = busy;
    was[5] = least(2_000, .sender);
    const slower = judge(.reads, &now, &was);
    try testing.expectEqual(Verdict.slower, slower.verdict.?);
    try testing.expect(slower.change > 6.0);
    try testing.expectEqualStrings(
        "SLOWER      reads     1,599 a second, was 11,996 (5 of 7 rounds; in the others " ++
            "Kissly's sender was the slow part, or no processor of this machine was idle)\n",
        try written(slower, "3f228b72", false),
    );
    try testing.expectEqual(Verdict.faster, judge(.reads, &was, &now).verdict.?);
    var equal = was;
    equal[1] = busy;
    const same = judge(.reads, &equal, &was);
    try testing.expectEqual(Verdict.same, same.verdict.?);

    // Of one pair no verdict is given, and the line says so.
    const one = judge(.reads, &.{ exact(1_599), busy, busy }, &.{ exact(11_996), busy, busy });
    try testing.expectEqual(Verdict.cannot_say, one.verdict.?);
    try testing.expectEqualStrings(
        "cannot say  reads     1,599 a second, was 11,996: one round gives no verdict (1 of 3 " ++
            "rounds; in the others no processor of this machine was idle)\n",
        try written(one, "3f228b72", false),
    );

    // One version alone: the middle of its exact rounds.
    const rounds = [_]Figure{ exact(3_000), least(700, .machine_busy), exact(2_900) };
    try testing.expectEqualStrings(
        "writes    2,950 a second (2 of 3 rounds; in the other no processor of this machine " ++
            "was idle)\n",
        try written(alone(.writes, &rounds), "", false),
    );
    // Most rounds did at least more than the exact one: it is not what
    // the version does.
    const high = least(9_000, .rising_server);
    try testing.expectEqualStrings(
        "reads     at least 9,000 a second      at 16 connections: still rising at the most " ++
            "the server takes\n",
        try written(alone(.reads, &.{ exact(3_000), high, high }), "", false),
    );
}

test "benchmark rates: a round with one figure exact counts only for what it can say" {
    const busy_low = least(3_000, .machine_busy);
    const busy_high = least(12_000, .machine_busy);
    const slow = exact(1_600);
    const fast = exact(12_000);
    // One pair is exact; this version's figure in all five. Slower than
    // the least the earlier one did is slower.
    const now = [_]Figure{ slow, slow, slow, slow, slow };
    const was = [_]Figure{ fast, busy_high, busy_high, busy_high, busy_high };
    const slower = judge(.reads, &now, &was);
    try testing.expectEqual(Verdict.slower, slower.verdict.?);
    try testing.expectEqualStrings(
        "SLOWER      reads     1,600 a second, was at least 12,000\n" ++
            "              3f228b72's was at least in 4 of 5 rounds, as no processor of this " ++
            "machine was idle\n",
        try written(slower, "3f228b72", false),
    );
    try testing.expectEqual(Verdict.faster, judge(.reads, &was, &now).verdict.?);

    // This version exact and above what the earlier did at least, and
    // the other way about: the earlier may have done more. Nothing.
    const least_slow = [_]Figure{ busy_low, busy_low, busy_low, busy_low, busy_low };
    const exact_fast = [_]Figure{ fast, fast, fast, fast, fast };
    try testing.expectEqual(Verdict.cannot_say, judge(.reads, &exact_fast, &least_slow).verdict.?);
    try testing.expectEqual(Verdict.cannot_say, judge(.reads, &least_slow, &exact_fast).verdict.?);

    // The set's own reason when its rounds are too far apart, and not
    // that the other is at least.
    const wide = [_]Figure{ exact(1_000), exact(2_000), exact(4_000), exact(1_500), exact(3_000) };
    const apart = judge(.reads, &wide, &.{
        busy_high, busy_high, busy_high, busy_high, busy_high,
    });
    try testing.expectEqualStrings(
        "cannot say  reads     2,000 a second: its rounds are 300.0% apart: too far to say\n",
        try written(apart, "3f228b72", false),
    );
}

test "benchmark rates: disturbed rounds never make a version slower than itself" {
    var prng = PRNG.from_seed(0x6b6973736c79);
    for (0..20_000) |_| {
        const rounds = prng.range_inclusive(u32, 1, 9);
        const rate = prng.range_inclusive(u32, 200, 60_000);
        var figures: [3][9]Figure = undefined;
        for (0..rounds) |index| {
            for (&figures, [_]u32{ 1, 1, 4 }) |*version, times| {
                const most = rate * prng.range_inclusive(u32, 950, 1050) / 1000 / times;
                // Two rounds in five are disturbed: at least a tenth of
                // what the version does, up to all of it.
                version[index] = if (prng.range_inclusive(u32, 1, 5) <= 2)
                    least(most * prng.range_inclusive(u32, 100, 1000) / 1000, .machine_busy)
                else
                    exact(most);
            }
        }
        const itself = judge(.reads, figures[0][0..rounds], figures[1][0..rounds]);
        try testing.expect(itself.verdict.? != .slower);
        try testing.expect(itself.verdict.? != .faster);
        const planted = judge(.reads, figures[2][0..rounds], figures[0][0..rounds]);
        try testing.expect(planted.verdict.? != .faster);
        try testing.expect(planted.verdict.? != .same);
        // Three rounds with both exact find a version four times slower,
        // whatever the others were.
        var pairs: u32 = 0;
        for (figures[2][0..rounds], figures[0][0..rounds]) |slow, was| {
            if (Set.both_exact.has(slow, was)) pairs += 1;
        }
        if (pairs >= 3) try testing.expectEqual(Verdict.slower, planted.verdict.?);
        // The words of any of them fit, and assert what they say.
        _ = try written(itself, "3f228b72", true);
        _ = try written(planted, "3f228b72", true);
    }
}

test "benchmark rates: a round left out that did more than those counted speaks" {
    const high = least(12_000, .rising_server);
    const slow = exact(1_600);
    const fast = exact(11_000);
    // This version did at least 12,000 in the rounds left out: it is not
    // slower, and against 1,600 it is not the same.
    const now = [_]Figure{ slow, slow, slow, slow, slow, high, high };
    const was: [7]Figure = @splat(fast);
    const slower = judge(.reads, &now, &was);
    try testing.expectEqual(Verdict.cannot_say, slower.verdict.?);
    try testing.expectEqualStrings(
        "cannot say  reads     1,600 a second: its rounds are 650.0% apart: too far to say (5 " ++
            "of 7 rounds; in the others still rising at the most the server takes)\n",
        try written(slower, "3f228b72", false),
    );
    try testing.expectEqual(Verdict.cannot_say, judge(.reads, &was, &now).verdict.?);
    const slows: [7]Figure = @splat(slow);
    try testing.expectEqual(Verdict.cannot_say, judge(.reads, &now, &slows).verdict.?);
    // A low one that is at least says nothing against them.
    const low = least(100, .machine_busy);
    const disturbed = [_]Figure{ slow, slow, slow, slow, slow, low, low };
    try testing.expectEqual(Verdict.slower, judge(.reads, &disturbed, &was).verdict.?);
    try testing.expectEqual(Verdict.same, judge(.reads, &disturbed, &slows).verdict.?);
}

test "benchmark rates: no pair is exact, and each reason is said" {
    const busy_now: [3]Figure = @splat(least(1_599, .machine_busy));
    const busy_was: [3]Figure = @splat(least(11_996, .machine_busy));
    const sender_was: [3]Figure = @splat(least(11_996, .sender));
    const start = "cannot say  reads     at least 1,599 a second, was at least 11,996: a figure " ++
        "that is at least is not held against another\n              ";
    const look = judge(.reads, &busy_now, &busy_was);
    try testing.expectEqual(Verdict.cannot_say, look.verdict.?);
    try testing.expectEqualStrings(
        start ++ "both are at least, as no processor of this machine was idle; this version's " ++
            "is 7.5 times lower: look at it\n",
        try written(look, "3f228b72", false),
    );
    // It is no verdict, and is held to no `--slower`.
    try testing.expectEqual(Verdict.cannot_say, row_of(&look).verdict.?);
    try testing.expectEqual(0, row_of(&look).change);
    // Not under half, and not for one reason: no more than the reasons.
    try testing.expect(std.mem.endsWith(
        u8,
        try written(judge(.reads, &busy_was, &busy_now), "3f228b72", false),
        "both are at least, as no processor of this machine was idle\n",
    ));
    try testing.expectEqualStrings(
        start ++ "this version's is at least, as no processor of this machine was idle; " ++
            "3f228b72's is at least, as Kissly's sender was the slow part\n",
        try written(judge(.reads, &busy_now, &sender_was), "3f228b72", false),
    );
    // Each exact in a round where the other was not.
    const crossed = judge(
        .reads,
        &.{ exact(1_600), busy_now[0], busy_now[0] },
        &.{ busy_was[0], exact(12_000), busy_was[0] },
    );
    try testing.expectEqualStrings(
        "cannot say  reads     1,600 a second, was 12,000: a figure that is at least is not " ++
            "held against another\n              this version's was at least in 2 of 3 rounds, " ++
            "as no processor of this machine was idle; 3f228b72's was at least in 2 of 3 " ++
            "rounds, as no processor of this machine was idle\n",
        try written(crossed, "3f228b72", false),
    );
}

test "benchmark rates: each reason there is no rate" {
    const difference: counts.Difference = .{
        .action = "confirm_order",
        .status = "ok",
        .count = 0,
        .count_was = 6000,
        .bytes = 0,
        .bytes_was = 0,
    };
    const lighter: counts.Difference = .{
        .action = "list_orders",
        .status = "ok",
        .count = 3000,
        .count_was = 3000,
        .bytes = 310,
        .bytes_was = 5100,
    };
    const more = "              no rate is given for answers the program did not get\n";
    for ([_]struct { Kind, Reason, []const u8 }{
        .{ .writes, .{ .answers = difference }, "cannot say  writes    the answers were not " ++
            "the program's: confirm_order `ok` 0, was 6,000\n" ++ more },
        .{ .reads, .{ .answers = lighter }, "cannot say  reads     the answers were not the " ++
            "program's: list_orders `ok` 310 bytes, was 5,100\n" ++ more },
        .{ .mix, .{ .short = .{ .requests = 6020, .ns = 400 * std.time.ns_per_ms } }, "cannot " ++
            "say  the mix   6,020 requests were played in 0.4 s, and a rate needs 1.0 s: send " ++
            "about 3 times as many\n" },
        .{ .writes, .{ .short = .{ .requests = 6020, .ns = 999_000_000 } }, "cannot " ++
            "say  writes    6,020 writes were played in 0.9 s, and a rate needs 1.0 s: send " ++
            "about 2 times as many\n" },
        .{ .writes, .{ .few = 20 }, "cannot say  writes    20 writes in a round: too few, it " ++
            "takes 1,000\n" },
        .{ .mix, .{ .failed = 1 }, "cannot say  the mix   1 request failed when played\n" ++ more },
        .{ .reads, .none, "cannot say  reads     the program sent no GET\n" },
        .{ .writes, .none, "cannot say  writes    the program sent nothing but GETs\n" },
        .{ .reads, .stream, "cannot say  reads     the program opened a live page's stream, " ++
            "which is not played\n" },
        .{ .reads, .{ .both = "search" }, "cannot say  reads     search is reached by GET and " ++
            "by another method: its answers are neither reads nor writes\n" },
        .{ .mix, .{ .unkept = .too_many }, "cannot say  the mix   too much to keep: over " ++
            "1,000,000 requests in a round\n" },
        .{ .mix, .{ .unkept = .too_much }, "cannot say  the mix   too much to keep: over 256 " ++
            "MiB of requests in a round\n" },
        .{ .mix, .{ .unkept = .unframed }, "cannot say  the mix   a request's end could not be " ++
            "told (a body in chunks, two lengths): it was passed on and not kept\n" },
    }) |case| {
        const none: Figure = .{ .cannot_say = case[1] };
        const line = judge(case[0], &.{none}, &.{exact(100)});
        try testing.expectEqualStrings(case[2], try written(line, "3f228b72", false));
        // Of one version alone the line begins the same way (A6), and
        // carries no verdict: there is nothing it is held against.
        const one = alone(case[0], &.{none});
        try testing.expectEqualStrings(case[2], try written(one, "", false));
        try testing.expectEqual(null, row_of(&one).verdict);
    }
    // The second of three rounds, and the earlier version's.
    const rounds = [_]Figure{ exact(100), .{ .cannot_say = .stream }, exact(100) };
    try testing.expectEqualStrings(
        "cannot say  reads     the program opened a live page's stream, which is not played " ++
            "(round 2)\n",
        try written(alone(.reads, &rounds), "", false),
    );
    const was = judge(.reads, &.{ exact(100), exact(100), exact(100) }, &rounds);
    try testing.expectEqualStrings(
        "cannot say  reads     3f228b72: the program opened a live page's stream, which is not " ++
            "played (round 2)\n",
        try written(was, "3f228b72", false),
    );
}

test "benchmark rates: two versions that were not sent the same, or did not answer the same" {
    const full = [_]counts.Count{
        listed(15_300_000),
    };
    const empty = [_]counts.Count{
        listed(930_000),
    };
    var now = exact(9_000);
    now.rate.answers = &empty;
    var was = exact(3_000);
    was.rate.answers = &full;
    // An empty list is not the list: three times the rate says nothing.
    const line = judge(.reads, &.{ now, now, now }, &.{ was, was, was });
    try testing.expectEqual(Verdict.cannot_say, line.verdict.?);
    try testing.expectEqualStrings(
        "cannot say  reads     3f228b72 was not sent the same, or did not answer the same: " ++
            "list_orders `ok` 930,000 bytes, was 15,300,000 (round 1)\n",
        try written(line, "3f228b72", false),
    );
    was.rate.answers = &empty;
    try testing.expectEqual(Verdict.faster, judge(.reads, &.{ now, now, now }, &.{
        was, was, was,
    }).verdict.?);
}

test "benchmark rates: a rate from a pass" {
    try testing.expectEqual(3000, per_second(6000, 2 * std.time.ns_per_s));
    try testing.expectEqual(0, per_second(0, 5));
    try testing.expectEqual(333_333, request_ns(exact(3000).rate));
}
