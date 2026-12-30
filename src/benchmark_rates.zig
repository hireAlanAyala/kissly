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
//! - Two `at least` figures are never compared. One is, where it can
//!   only make the verdict truer: a version that is at least as fast as
//!   a figure above the other's is faster, and one whose figure is under
//!   what the other did at least is slower.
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

/// Why two versions' figures are not held against each other.
pub const Apart = union(enum) {
    /// The earlier version has no rate.
    was: Reason,
    /// They were not sent the same, or did not answer the same.
    versions: counts.Difference,
    /// Both are `at least`, or one is and the verdict would lean on it.
    at_least: struct { was: u64, was_at_least: bool },
    /// The table's reasons, of the rates.
    table: verdict.Reason,
};

pub const Line = struct {
    kind: Kind,
    /// Null: there is no earlier version, or this version has no rate.
    verdict: ?Verdict,
    said: union(enum) {
        /// The middle of the rounds. `was` with `SLOWER` and `faster`.
        rate: struct { now: Rate, was: ?u64 },
        cannot_say: Reason,
        apart: struct { now: Rate, why: Apart },
    },
    /// This version's time for a request over the earlier one's, less
    /// one: what `--slower` is held against.
    change: f64 = 0,
    /// With more than one round: the round the reason is of.
    round: u32 = 0,
};

fn rate_before(_: void, a: Rate, b: Rate) bool {
    return a.per_second < b.per_second;
}

/// What the rounds of one version say together: the first round with no
/// rate decides, then the first that is `at least`; else the middle.
const Together = union(enum) {
    rate: Rate,
    cannot_say: struct { reason: Reason, round: u32 },
};

fn together(figures: []const Figure) Together {
    assert(figures.len > 0);
    assert(figures.len <= verdict.rounds_max);
    var rates: [verdict.rounds_max]Rate = undefined;
    var at_least: ?Rate = null;
    for (figures, 0..) |figure, index| {
        switch (figure) {
            .cannot_say => |reason| return .{ .cannot_say = .{
                .reason = reason,
                .round = @intCast(index + 1),
            } },
            .rate => |rate| {
                rates[index] = rate;
                if (rate.at_least != null and at_least == null) at_least = rate;
            },
        }
    }
    std.mem.sort(Rate, rates[0..figures.len], {}, rate_before);
    var middle = rates[figures.len / 2];
    if (figures.len % 2 == 0) {
        const lower = rates[figures.len / 2 - 1].per_second;
        middle.per_second = lower + (middle.per_second - lower) / 2;
    }
    if (at_least) |first| {
        middle.at_least = first.at_least;
        middle.connections = first.connections;
    }
    return .{ .rate = middle };
}

/// One kind of the one version there is.
pub fn alone(kind: Kind, now: []const Figure) Line {
    return switch (together(now)) {
        .rate => |rate| .{ .kind = kind, .verdict = null, .said = .{
            .rate = .{ .now = rate, .was = null },
        } },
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

/// One kind of this version against the earlier one's.
pub fn judge(kind: Kind, now: []const Figure, was: []const Figure) Line {
    assert(now.len == was.len);
    assert(now.len <= verdict.rounds_max);
    const now_rate = switch (together(now)) {
        .rate => |rate| rate,
        .cannot_say => |none| return .{
            .kind = kind,
            .verdict = .cannot_say,
            .said = .{ .cannot_say = none.reason },
            .round = if (now.len > 1) none.round else 0,
        },
    };
    var line: Line = .{ .kind = kind, .verdict = .cannot_say, .said = undefined };
    const was_rate = switch (together(was)) {
        .rate => |rate| rate,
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

    // The table's verdict, on each round's time for one request.
    var actions: [2][verdict.rounds_max]requests.Action = undefined;
    var rounds: [2][verdict.rounds_max]?*const requests.Action = undefined;
    for ([_][]const Figure{ now, was }, 0..) |figures, version| {
        for (figures, 0..) |figure, index| {
            actions[version][index] = .{
                .name = kind.name(),
                // Not how many it answered: a slower version answers
                // fewer whole passes in the same time, and that is the
                // difference to say, not a reason to say nothing. That
                // both were sent the same is held above, by the answers.
                .count = verdict.requests_min,
                .alone = verdict.requests_min,
                .half_us = request_ns(figure.rate),
                .most_us = 0,
                .queries_half_us = 0,
                .statuses = &.{},
            };
            rounds[version][index] = &actions[version][index];
        }
    }
    const row = verdict.judge(kind.name(), rounds[0][0..now.len], rounds[1][0..now.len], null);
    line.change = row.change;
    const leans = switch (row.verdict.?) {
        // Slower than the least the earlier did: true whatever its most.
        .slower => now_rate.at_least != null,
        // Faster at the least than all the earlier did.
        .faster => was_rate.at_least != null,
        .same => now_rate.at_least != null or was_rate.at_least != null,
        .cannot_say => false,
    };
    if (leans) {
        line.said = .{ .apart = .{ .now = now_rate, .why = .{ .at_least = .{
            .was = was_rate.per_second,
            .was_at_least = was_rate.at_least != null,
        } } } };
        return line;
    }
    if (row.reason) |reason| {
        line.said = .{ .apart = .{ .now = now_rate, .why = .{ .table = reason } } };
        return line;
    }
    line.verdict = row.verdict.?;
    const changed = line.verdict == .slower or line.verdict == .faster;
    line.said = .{ .rate = .{
        .now = now_rate,
        .was = if (changed) was_rate.per_second else null,
    } };
    return line;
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

fn at_least_write(writer: anytype, rate: Rate, at_least: AtLeast) !void {
    try connections_write(writer, rate.connections);
    try writer.writeAll(": ");
    switch (at_least) {
        .sender => try writer.writeAll("Kissly's sender was the slow part"),
        .machine_small => try writer.writeAll("this machine has under three processors"),
        .machine_busy => try writer.writeAll("no processor of this machine was idle"),
        .rising_server => try writer.writeAll("still rising at the most the server takes"),
        .rising_visitors => try writer.writeAll("the program had no more visitors"),
        .answers => |answers| try writer.print("with {d}, the answers were not the program's", .{
            answers.connections,
        }),
        .short => |connections| try writer.print("with {d}, the pass was under {} s", .{
            connections, Seconds{ .ns = pass_ns_min },
        }),
    }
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
    if (line.verdict) |said| {
        try writer.writeAll(said.word());
        try writer.writeByteNTimes(' ', verdict_width - said.word().len);
    }
    try writer.writeAll(line.kind.name());
    try writer.writeByteNTimes(' ', kind_width - line.kind.name().len);
    var more: ?Reason = null;
    switch (line.said) {
        .rate => |said| {
            try rate_write(writer, said.now);
            if (said.was) |was| try writer.print(", was {}", .{Grouped{ .value = was }});
            if (said.now.at_least) |at_least| {
                try writer.writeAll("      ");
                try at_least_write(writer, said.now, at_least);
            }
        },
        .cannot_say => |reason| {
            try reason_write(writer, line.kind, reason);
            more = reason;
        },
        .apart => |apart| switch (apart.why) {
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
                try writer.print(", was {s}{}: a figure that is at least is not held against " ++
                    "another", .{
                    if (earlier.was_at_least) "at least " else "", Grouped{ .value = earlier.was },
                });
            },
            .table => |reason| {
                try rate_write(writer, apart.now);
                try writer.writeAll(": ");
                try verdict.reason_write(writer, reason, against);
            },
        },
    }
    if (line.round != 0) try writer.print(" (round {d})", .{line.round});
    try writer.writeByte('\n');
    if (more) |reason| try reason_more_write(writer, reason);
    const rate: ?Rate = switch (line.said) {
        .rate => |said| said.now,
        .apart => |apart| apart.now,
        .cannot_say => null,
    };
    if (rate) |said| {
        if (said.at_least) |at_least| switch (at_least) {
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
    // A figure that is at least and under the earlier one may be over
    // it in truth: nothing is said.
    const low = least(3_000, .sender);
    const exact_high = exacts(.{ 21_400, 21_300, 21_500, 21_400, 21_450 });
    const leaning = judge(.reads, &.{ low, low, low, low, low }, &exact_high);
    try testing.expectEqual(Verdict.cannot_say, leaning.verdict.?);
    try testing.expectEqualStrings(
        "cannot say  reads     at least 3,000 a second, was 21,400: a figure that is at least " ++
            "is not held against another\n",
        try written(leaning, "3f228b72", false),
    );
    // Two that are at least are never held against each other.
    const both = judge(.reads, &high, &high);
    try testing.expectEqual(Verdict.cannot_say, both.verdict.?);
    try testing.expect(both.said.apart.why.at_least.was_at_least);

    // One round that is at least makes the line so.
    const one = [_]Figure{ exact(3_000), least(3_100, .rising_server), exact(2_900) };
    const line = alone(.writes, &one);
    try testing.expect(line.said.rate.now.at_least.? == .rising_server);
    try testing.expectEqual(3_000, line.said.rate.now.per_second);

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
    }
    // The second of three rounds, and the earlier version's.
    const rounds = [_]Figure{ exact(100), .{ .cannot_say = .stream }, exact(100) };
    try testing.expectEqualStrings(
        "reads     the program opened a live page's stream, which is not played (round 2)\n",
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
