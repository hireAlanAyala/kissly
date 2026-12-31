//! The passes of `kissly benchmark`: one round's requests, kept by the
//! forwarder, played back to find the most the server answers in a
//! second (DESIGN-3, "How the most is found"):
//!
//! - **Reads**, the round's GETs, on the round's own server and rows as
//!   the program left them: once to see that the answers are the
//!   program's, then over and over in whole passes for a second.
//! - **Writes**, the other requests, and **the mix**, all of them: each
//!   once, on a fresh copy of the rows and a fresh server, warmed for
//!   half a second with the reads.
//!
//! After every pass the server's count of its answers is held against
//! what it counted while the program ran (`benchmark_counts.zig`): a
//! rate is given only for the program's answers.
//!
//! At how many connections: found once for a version, in its first
//! round (`Rise`), and kept for its later rounds (`Levels`). 1, 2, 4 and
//! on, to the most the server takes or, for writes and the mix, the
//! number of visitors the program had; until two levels in a row gain
//! nothing on the best. What a gain is: more than 3%, and more than the
//! two passes at one connection were apart (ruling 6).
//!
//! A figure is `at least` (`figures.AtLeast`) when something other than
//! the server was the limit in the pass, or when the rise ended at its
//! last level still rising, or at a level whose answers were wrong.

const std = @import("std");
const assert = std.debug.assert;

const command_error = @import("command_error.zig");
const counts = @import("benchmark_counts.zig");
const figures = @import("benchmark_rates.zig");
const forward = @import("benchmark_forward.zig");
const quiet = @import("benchmark_quiet.zig");
const round = @import("benchmark_round.zig");
const sender = @import("benchmark_sender.zig");

const Failure = round.Failure;
const Figure = figures.Figure;
const Rate = figures.Rate;

const stderr = std.io.getStdErr().writer();

/// How long a fresh server is warmed with the round's reads before its
/// writes are played (DESIGN-3, "Enough requests").
const warm_ns = std.time.ns_per_s / 2;

/// The least a level gains on the best to count as a gain (DESIGN-3),
/// when the machine's own variation is under it.
pub const gain_min = 0.03;

/// How many levels in a row gain nothing before the rise ends (ruling 6).
pub const flat_levels = 2;

/// The sender's thread's share of a processor above which it, not the
/// server, was the slow part (DESIGN-3).
const sender_share_max = 0.8;

/// A machine with fewer processors has none for the sender beside the
/// server and the process that runs its handlers (DESIGN-3).
const processors_min = 3;

/// The longest a pass of reads is played when a second of it answered
/// under `pass_requests_min`: a server that slow is given the time to
/// answer that many, up to this.
const reads_ns_max = 30 * std.time.ns_per_s;

/// How long a pass is given beyond what it should take, before it is
/// given up: a server that stopped answering must not hold the command.
/// The sender never waits, so a pass is shorter than the program's run;
/// four times that run and five seconds is far past any pass that ends.
fn deadline_ns(round_ns: u64, least_ns: u64) u64 {
    return least_ns + 4 * round_ns + 5 * std.time.ns_per_s;
}

/// At how many connections a version's requests of one kind are played,
/// and why the figure there is `at least`, when the rise said so.
pub const Level = struct {
    connections: u32,
    at_least: ?figures.AtLeast = null,
};

/// A version's levels, found in its first round.
pub const Levels = struct {
    reads: ?Level = null,
    writes: ?Level = null,
    mix: ?Level = null,

    fn of(levels: *Levels, kind: figures.Kind) *?Level {
        return switch (kind) {
            .reads => &levels.reads,
            .writes => &levels.writes,
            .mix => &levels.mix,
        };
    }

    fn found(levels: *const Levels, kind: figures.Kind) ?Level {
        return switch (kind) {
            .reads => levels.reads,
            .writes => levels.writes,
            .mix => levels.mix,
        };
    }
};

// ---------------------------------------------------------------------
// The rise: which level next, and where it ends. No server: a test
// drives it with rates of its own.
// ---------------------------------------------------------------------

pub const Rise = struct {
    /// The most connections: the server's, or the visitors'.
    cap: u32,
    /// The cap is the number of visitors the program had.
    cap_visitors: bool,
    /// A level gains when it is this much over the best, as a share.
    threshold: f64,
    best: Rate,
    flat: u32 = 0,
    /// The next level, or 0: the rise is over.
    next: u32,
    at_least: ?figures.AtLeast = null,

    /// After the two passes at one connection, which say how far two
    /// passes of the same are apart on this machine now.
    pub fn begin(first: Rate, again: Rate, cap: u32, cap_visitors: bool) Rise {
        assert(cap >= 1);
        assert(cap <= sender.connections_max);
        assert(first.connections == 1);
        assert(again.connections == 1);
        const high: f64 = @floatFromInt(@max(first.per_second, again.per_second));
        const low: f64 = @floatFromInt(@min(first.per_second, again.per_second));
        const apart = if (high == 0) 0 else (high - low) / high;
        var rise: Rise = .{
            .cap = cap,
            .cap_visitors = cap_visitors,
            .threshold = @max(gain_min, apart),
            .best = if (first.per_second >= again.per_second) first else again,
            .next = @min(2, cap),
        };
        if (cap == 1) rise.end_at_cap();
        return rise;
    }

    /// The rise ended at its last level without two flat levels: more
    /// connections might have given more.
    fn end_at_cap(rise: *Rise) void {
        assert(rise.flat < flat_levels);
        rise.next = 0;
        // Flat at the cap itself: one flat level is not two, but the
        // best is under the cap, and the server was given more.
        if (rise.flat > 0) return;
        rise.at_least = if (rise.cap_visitors) .rising_visitors else .rising_server;
    }

    /// What the pass at `next` connections gave.
    pub fn tell(rise: *Rise, told: Figure) void {
        assert(rise.next >= 2);
        assert(rise.next <= rise.cap);
        const connections = rise.next;
        const found = switch (told) {
            .rate => |rate_told| rate_told,
            .cannot_say => |reason| {
                // The level below stands (DESIGN-3: "the rate is given
                // for the last level whose answers were right").
                rise.at_least = switch (reason) {
                    .answers => |difference| .{ .answers = .{
                        .connections = connections,
                        .difference = difference,
                    } },
                    .short => .{ .short = connections },
                    else => .{ .answers = .{ .connections = connections, .difference = null } },
                };
                rise.next = 0;
                return;
            },
        };
        assert(found.connections == connections);
        const best: f64 = @floatFromInt(rise.best.per_second);
        if (@as(f64, @floatFromInt(found.per_second)) > best * (1 + rise.threshold)) {
            rise.best = found;
            rise.flat = 0;
        } else {
            rise.flat += 1;
            if (rise.flat == flat_levels) {
                rise.next = 0;
                return;
            }
        }
        if (connections == rise.cap) return rise.end_at_cap();
        rise.next = @min(connections * 2, rise.cap);
    }

    pub fn level(rise: *const Rise) Level {
        assert(rise.next == 0);
        return .{ .connections = rise.best.connections, .at_least = rise.at_least };
    }
};

// ---------------------------------------------------------------------
// One pass.
// ---------------------------------------------------------------------

/// What a round's passes are played from.
pub const Round = struct {
    arena: std.mem.Allocator,
    bench: *round.Bench,
    kept: *const forward.Kept,
    /// What the server counted while the program ran.
    recorded: []const counts.Count,
    levels: *Levels,
    /// The levels of the version this one is held against, when there
    /// is one (`Player.across`).
    other: ?*const Levels,
    /// How long the program's requests took.
    round_ns: u64,
};

/// Which of the round's requests each kind plays, in the order they
/// arrived in.
const Orders = struct {
    reads: []u32,
    all: []u32,
    writes: []u32,

    fn init(gpa: std.mem.Allocator, kept: []const forward.Request) error{OutOfMemory}!Orders {
        assert(kept.len <= forward.requests_max);
        const all = try gpa.alloc(u32, kept.len);
        errdefer gpa.free(all);
        const split = try gpa.alloc(u32, kept.len);
        var reads: u32 = 0;
        for (kept) |*request| reads += @intFromBool(request.method != .other);
        var read: u32 = 0;
        var write: u32 = reads;
        for (kept, 0..) |*request, index| {
            assert(request.whole);
            all[index] = @intCast(index);
            // A HEAD is a GET answered with its headers (`dte/http.zig`).
            const place = if (request.method != .other) &read else &write;
            split[place.*] = @intCast(index);
            place.* += 1;
        }
        assert(read == reads);
        assert(write == kept.len);
        return .{ .reads = split[0..reads], .all = all, .writes = split[reads..] };
    }

    fn deinit(orders: *Orders, gpa: std.mem.Allocator) void {
        // One allocation holds the reads and then the writes.
        gpa.free(orders.reads.ptr[0 .. orders.reads.len + orders.writes.len]);
        gpa.free(orders.all);
    }
};

/// How many processors' worth of this machine were idle between the two.
/// Null where the kernel does not say.
fn idle_processors(before: ?quiet.Sample, after: ?quiet.Sample, processors: u32) ?f64 {
    assert(processors > 0);
    const first = before orelse return null;
    const last = after orelse return null;
    if (last.total <= first.total) return null;
    const total: f64 = @floatFromInt(last.total - first.total);
    const busy: f64 = @floatFromInt(@min(last.busy -| first.busy, last.total - first.total));
    return (total - busy) / total * @as(f64, @floatFromInt(processors));
}

/// Why a pass's rate is the least the server does: something other than
/// the server was the limit while it was played (DESIGN-3).
fn limit_of(played: *const sender.Played, idle: ?f64, processors: u32) ?figures.AtLeast {
    assert(played.duration_ns > 0);
    assert(processors > 0);
    const share = @as(f64, @floatFromInt(played.sender_ns)) /
        @as(f64, @floatFromInt(played.duration_ns));
    if (share > sender_share_max) return .sender;
    if (processors < processors_min) return .machine_small;
    if (idle) |processors_idle| {
        if (processors_idle < 1.0) return .machine_busy;
    }
    return null;
}

/// The requests of one kind, and how one pass of them is played.
const Player = struct {
    context: *const Round,
    kind: figures.Kind,
    order: []const u32,
    /// The round's reads: what a fresh server is warmed with.
    reads: []const u32,
    /// Reads: the round's server, and what it answered to one pass.
    served: ?*round.Served = null,
    once: []const counts.Count = &.{},

    const Sampled = struct {
        played: sender.Played,
        idle: ?f64,
    };

    fn play(
        player: *const Player,
        port: u16,
        order: []const u32,
        connections: u32,
        way: sender.Way,
    ) Failure!Sampled {
        const context = player.context;
        const options = context.bench.options;
        if (options.stop.load(.acquire)) return error.Interrupted;
        const least_ns = switch (way) {
            .repeated => |repeated| repeated.least_ns,
            .once => 0,
        };
        const plan: sender.Plan = .{
            .port = port,
            .requests = context.kept.requests,
            .order = order,
            .visitors = context.kept.visitors,
            .connections = connections,
            .way = way,
            .deadline_ns = deadline_ns(context.round_ns, least_ns),
            .stop = options.stop,
        };
        const before = quiet.sample_now();
        // The sender's memory is a pass's: not the arena's, which lasts
        // to the command's end.
        const played = sender.play(std.heap.page_allocator, &plan) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                command_error.write(stderr, .command_failed, "the benchmark could not play the " ++
                    "requests back\n" ++
                    "  = saved: nothing is kept; the copies are deleted\n" ++
                    "  = cause: {s}\n" ++
                    "  = help: run it again\n", .{@errorName(err)}) catch {};
                return error.Refused;
            },
        };
        if (options.stop.load(.acquire)) return error.Interrupted;
        return .{
            .played = played,
            .idle = idle_processors(before, quiet.sample_now(), quiet.processors_now()),
        };
    }

    /// Why a pass that was played gives no rate, whatever its counts.
    fn trouble(
        served: *round.Served,
        played: *const sender.Played,
    ) Failure!?figures.Reason {
        const failed = try served.failed();
        if (played.streams > 0) return .stream;
        const lost = failed + played.unanswered;
        if (lost > 0) return .{ .failed = lost };
        if (played.given_up or served.gone()) return .{ .failed = 1 };
        return null;
    }

    fn rate_of(player: *const Player, sampled: *const Sampled, connections: u32) Figure {
        const played = &sampled.played;
        assert(played.answered > 0);
        assert(played.duration_ns > 0);
        return .{ .rate = .{
            .per_second = figures.per_second(played.answered, played.duration_ns),
            .connections = connections,
            .requests = played.answered,
            .at_least = limit_of(played, sampled.idle, quiet.processors_now()),
            .answers = player.once,
        } };
    }

    /// Reads, once at one connection: are the answers the program's.
    /// Their bytes are not held against the round's: a list read before
    /// the program's writes is longer after them.
    fn reads_check(player: *Player) Failure!?figures.Reason {
        const served = player.served.?;
        const recorded = player.context.recorded;
        _ = try served.answers();
        _ = try served.failed();
        const sampled = try player.play(served.port(), player.order, 1, .{
            .repeated = .{ .least_ns = 0 },
        });
        const once = try served.answers();
        if (try trouble(served, &sampled.played)) |reason| return reason;
        if (counts.differ(once, recorded, .reads, 1, false)) |difference| {
            return .{ .answers = difference };
        }
        assert(sampled.played.passes == 1);
        player.once = once;
        return null;
    }

    /// Reads, in whole passes for `pass_ns_min`: longer, once, when the
    /// server answered under `pass_requests_min` in that.
    fn reads_pass(player: *Player, connections: u32) Failure!Figure {
        const served = player.served.?;
        var least_ns: u64 = figures.pass_ns_min;
        // Bounded: the second turn is the last.
        for (0..2) |turn| {
            const sampled = try player.play(served.port(), player.order, connections, .{
                .repeated = .{ .least_ns = least_ns },
            });
            const played = &sampled.played;
            const now = try served.answers();
            if (try trouble(served, played)) |reason| return .{ .cannot_say = reason };
            assert(played.passes > 0);
            // Every pass answered as the one at one connection did.
            if (counts.differ(now, player.once, .all, played.passes, true)) |difference| {
                return .{ .cannot_say = .{ .answers = difference } };
            }
            if (played.answered >= figures.pass_requests_min) {
                return player.rate_of(&sampled, connections);
            }
            if (turn == 1) return .{ .cannot_say = .{ .few = played.answered } };
            // Half as long again as the rate just seen says it takes.
            const needed = played.duration_ns * figures.pass_requests_min * 3 /
                (@max(played.answered, 1) * 2);
            least_ns = @min(reads_ns_max, @max(needed, 2 * figures.pass_ns_min));
        }
        unreachable;
    }

    /// Writes or the mix, once, on a fresh copy and a fresh server.
    fn once_pass(player: *Player, connections: u32) Failure!Figure {
        const context = player.context;
        var served = try context.bench.serve();
        defer served.stop();

        if (player.reads.len > 0) {
            _ = try player.play(served.port(), player.reads, 1, .{
                .repeated = .{ .least_ns = warm_ns },
            });
        }
        // What the warming was answered is not the pass's.
        _ = try served.answers();
        _ = try served.failed();
        const sampled = try player.play(served.port(), player.order, connections, .once);
        const played = &sampled.played;
        const now = try served.answers();
        if (try trouble(&served, played)) |reason| return .{ .cannot_say = reason };
        if (counts.differ(now, context.recorded, player.kind.which(), 1, true)) |difference| {
            return .{ .cannot_say = .{ .answers = difference } };
        }
        assert(played.answered == player.order.len);
        if (played.duration_ns < figures.pass_ns_min) {
            return .{ .cannot_say = .{ .short = .{
                .requests = played.answered,
                .ns = played.duration_ns,
            } } };
        }
        player.once = now;
        return player.rate_of(&sampled, connections);
    }

    fn pass(player: *Player, connections: u32) Failure!Figure {
        assert(connections >= 1);
        assert(connections <= sender.connections_max);
        return switch (player.kind) {
            .reads => player.reads_pass(connections),
            .writes, .mix => player.once_pass(connections),
        };
    }

    /// The first round of a version: the level is found.
    fn rise(player: *Player, cap: u32, cap_visitors: bool) Failure!Figure {
        const first = try player.pass(1);
        if (first == .cannot_say) return first;
        const again = try player.pass(1);
        if (again == .cannot_say) return again;
        var rising = Rise.begin(first.rate, again.rate, cap, cap_visitors);
        // Bounded: each level is twice the one before, up to the cap.
        const levels_max = std.math.log2_int(u32, sender.connections_max) + 1;
        for (0..levels_max) |_| {
            if (rising.next == 0) break;
            rising.tell(try player.pass(rising.next));
        }
        assert(rising.next == 0);
        const level = rising.level();
        player.context.levels.of(player.kind).* = level;
        return .{ .rate = at_level(rising.best, level) };
    }

    /// A pass's rate as its level says it. What the rise found wrong at
    /// the level above comes first: the developer can mend it. Then
    /// what limited this pass; then that the rise ended still rising.
    fn at_level(found: Rate, level: Level) Rate {
        assert(found.connections == level.connections);
        var said = found;
        const at_least = level.at_least orelse return said;
        switch (at_least) {
            .answers, .short => said.at_least = at_least,
            else => if (said.at_least == null) {
                said.at_least = at_least;
            },
        }
        return said;
    }

    /// A later round: one pass at the level found. Answers that are
    /// right at several connections in one round may be wrong in the
    /// next (who came first is not the same twice): then the level is
    /// one connection from here on, said as the rise says it.
    fn later(player: *Player, level: Level) Failure!Figure {
        const first = try player.pass(level.connections);
        const reason = switch (first) {
            .rate => |found| return .{ .rate = at_level(found, level) },
            .cannot_say => |reason| reason,
        };
        if (level.connections == 1) return first;
        const lower: Level = .{ .connections = 1, .at_least = switch (reason) {
            .answers => |difference| .{ .answers = .{
                .connections = level.connections,
                .difference = difference,
            } },
            .short => .{ .short = level.connections },
            else => return first,
        } };
        player.context.levels.of(player.kind).* = lower;
        return switch (try player.pass(1)) {
            .rate => |found| .{ .rate = at_level(found, lower) },
            .cannot_say => |again| .{ .cannot_say = again },
        };
    }

    /// Two versions each find their own level (ruling 2), and the same
    /// code may find two: where a level gains about what a gain is, one
    /// rise takes it and the next does not. Each version held at its own
    /// would then differ by that gain in every round, and the same code
    /// would be `SLOWER` than itself. So a version is played at the other
    /// version's level too, and its figure is the better of the two:
    /// the same code then draws from the same two levels, and a version
    /// that peaks elsewhere still has its own.
    fn across(player: *Player, own: Figure) Failure!Figure {
        const context = player.context;
        const other = (context.other orelse return own).found(player.kind) orelse return own;
        const here = switch (own) {
            .rate => |here| here,
            .cannot_say => return own,
        };
        if (other.connections == here.connections) return own;
        const there = switch (try player.pass(other.connections)) {
            .rate => |there| there,
            // Wrong answers or too short a pass there: its own stands.
            .cannot_say => return own,
        };
        if (there.per_second <= here.per_second) return own;
        var better = there;
        // What its own level says of it stays said.
        if (here.at_least) |at_least| better.at_least = at_least;
        return .{ .rate = better };
    }

    fn figure(player: *Player) Failure!Figure {
        const context = player.context;
        if (player.order.len == 0) return .{ .cannot_say = .none };
        if (player.kind != .mix) {
            if (counts.reached_both(context.recorded)) |action| {
                return .{ .cannot_say = .{ .both = action } };
            }
        }
        if (player.kind == .reads) {
            if (try player.reads_check()) |reason| return .{ .cannot_say = reason };
        } else if (player.order.len < figures.pass_requests_min) {
            return .{ .cannot_say = .{ .few = player.order.len } };
        }
        if (context.levels.of(player.kind).*) |level| {
            return player.across(try player.later(level));
        }
        // A visitor's requests go one at a time: writes and the mix
        // never use more connections than the program had visitors.
        const visitors = @max(context.kept.visitors, 1);
        const cap_visitors = player.kind != .reads and visitors < sender.connections_max;
        return player.rise(if (cap_visitors) visitors else sender.connections_max, cap_visitors);
    }
};

/// One pass of `order` at one connection, each request as it was sent:
/// an action's requests by themselves (`round.itself`).
pub fn once_alone(context: Round, port: u16, order: []const u32) Failure!sender.Played {
    assert(order.len > 0);
    assert(order.len <= context.kept.requests.len);
    const player: Player = .{ .context = &context, .kind = .mix, .order = order, .reads = &.{} };
    return (try player.play(port, order, 1, .once)).played;
}

/// The round's three figures. `served` is the round's server, on the
/// rows as the program left them: it is stopped when the reads are
/// played.
pub fn rates(context: Round, served: *round.Served) Failure!figures.Rates {
    assert(context.kept.requests.len <= forward.requests_max);
    if (context.kept.unkept) |unkept| {
        const none: Figure = .{ .cannot_say = .{ .unkept = unkept } };
        return .{ .reads = none, .writes = none, .mix = none };
    }
    // Not the arena's: a round's orders are freed with the round.
    const gpa = std.heap.page_allocator;
    var orders = try Orders.init(gpa, context.kept.requests);
    defer orders.deinit(gpa);

    var reads: Player = .{
        .context = &context,
        .kind = .reads,
        .order = orders.reads,
        .reads = orders.reads,
        .served = served,
    };
    const reads_figure = try reads.figure();
    served.stop();

    var writes: Player = .{
        .context = &context,
        .kind = .writes,
        .order = orders.writes,
        .reads = orders.reads,
    };
    const writes_figure = try writes.figure();
    var mix: Player = .{
        .context = &context,
        .kind = .mix,
        .order = orders.all,
        .reads = orders.reads,
    };
    return .{ .reads = reads_figure, .writes = writes_figure, .mix = try mix.figure() };
}

// ---------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------

const testing = std.testing;

fn rate(per_second: u64, connections: u32) Rate {
    return .{ .per_second = per_second, .connections = connections, .requests = 6000 };
}

/// The rise over a server that gives `model[i]` at the level `1 << i`.
fn risen(model: []const u64, cap: u32, cap_visitors: bool, again: u64) Level {
    var rise = Rise.begin(rate(model[0], 1), rate(again, 1), cap, cap_visitors);
    for (0..8) |_| {
        if (rise.next == 0) break;
        const index = std.math.log2_int_ceil(u32, rise.next);
        rise.tell(.{ .rate = rate(model[index], rise.next) });
    }
    return rise.level();
}

test "benchmark played: the rise ends after two flat levels, at the best" {
    // The most at 4; 8 and 16 gain nothing, and 32 is never played.
    const model = [_]u64{ 3000, 5800, 9000, 9100, 9050, 1, 1, 1 };
    const level = risen(&model, 128, false, 3010);
    try testing.expectEqual(4, level.connections);
    try testing.expectEqual(null, level.at_least);

    // One flat level is not the end (ruling 6): 4 is no gain, 8 is.
    const dip = [_]u64{ 3000, 6000, 6050, 9000, 9010, 9020, 1, 1 };
    try testing.expectEqual(8, risen(&dip, 128, false, 3000).connections);

    // A machine whose two passes at one connection are 10% apart: 6%
    // more is no gain.
    const noisy = [_]u64{ 3000, 3180, 3200, 1, 1, 1, 1, 1 };
    try testing.expectEqual(1, risen(&noisy, 128, false, 2700).connections);
    // On a quiet one it is.
    try testing.expectEqual(2, risen(&noisy, 128, false, 3000).connections);
    // Never by less than 3%, however alike the two passes were.
    const flat = [_]u64{ 3000, 3080, 3085, 1, 1, 1, 1, 1 };
    try testing.expectEqual(1, risen(&flat, 128, false, 3000).connections);
}

test "benchmark played: still rising at the last level is at least" {
    const model = [_]u64{ 1000, 2000, 4000, 8000, 16_000, 32_000, 64_000, 128_000 };
    const server = risen(&model, 128, false, 1000);
    try testing.expectEqual(128, server.connections);
    try testing.expect(server.at_least.? == .rising_server);

    // Three visitors: 1, 2, 3.
    var rise = Rise.begin(rate(1000, 1), rate(1000, 1), 3, true);
    try testing.expectEqual(2, rise.next);
    rise.tell(.{ .rate = rate(2000, 2) });
    try testing.expectEqual(3, rise.next);
    rise.tell(.{ .rate = rate(3000, 3) });
    try testing.expectEqual(3, rise.level().connections);
    try testing.expect(rise.level().at_least.? == .rising_visitors);

    // One visitor: no more connections could be tried.
    const one = Rise.begin(rate(1000, 1), rate(1000, 1), 1, true);
    try testing.expectEqual(1, one.level().connections);
    try testing.expect(one.level().at_least.? == .rising_visitors);

    // Flat at the last level: the best is under the cap, and exact.
    var under = Rise.begin(rate(1000, 1), rate(1000, 1), 3, true);
    under.tell(.{ .rate = rate(2000, 2) });
    under.tell(.{ .rate = rate(2010, 3) });
    try testing.expectEqual(2, under.level().connections);
    try testing.expectEqual(null, under.level().at_least);
}

test "benchmark played: a level whose answers are wrong leaves the one below, as at least" {
    const difference: counts.Difference = .{
        .action = "create_order",
        .status = "ok",
        .count = 5788,
        .count_was = 6000,
        .bytes = 0,
        .bytes_was = 0,
    };
    var rise = Rise.begin(rate(3100, 1), rate(3090, 1), 20, true);
    rise.tell(.{ .cannot_say = .{ .answers = difference } });
    const level = rise.level();
    try testing.expectEqual(1, level.connections);
    try testing.expectEqual(2, level.at_least.?.answers.connections);
    try testing.expectEqual(5788, level.at_least.?.answers.difference.?.count);

    var short = Rise.begin(rate(3100, 1), rate(3090, 1), 20, true);
    short.tell(.{ .rate = rate(6000, 2) });
    short.tell(.{ .cannot_say = .{ .short = .{ .requests = 6000, .ns = 600_000_000 } } });
    try testing.expectEqual(2, short.level().connections);
    try testing.expectEqual(4, short.level().at_least.?.short);

    var failed = Rise.begin(rate(3100, 1), rate(3090, 1), 20, true);
    failed.tell(.{ .cannot_say = .{ .failed = 3 } });
    try testing.expectEqual(null, failed.level().at_least.?.answers.difference);
}

test "benchmark played: the orders, and what makes a pass's rate at least" {
    var requests: [5]forward.Request = undefined;
    const methods = [_]forward.Method{ .get, .other, .head, .other, .get };
    for (&requests, methods) |*request, method| {
        request.* = .{
            .bytes = &.{},
            .head_len = 0,
            .cookie_start = 0,
            .cookie_len = 0,
            .visitor = 0,
            .given = .{ .reference = 1, .visitor = 1 },
            .method = method,
            .whole = true,
        };
    }
    var orders = try Orders.init(testing.allocator, &requests);
    defer orders.deinit(testing.allocator);

    try testing.expectEqualSlices(u32, &.{ 0, 2, 4 }, orders.reads);
    try testing.expectEqualSlices(u32, &.{ 1, 3 }, orders.writes);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4 }, orders.all);

    const second = std.time.ns_per_s;
    var quick: sender.Played = .{ .answered = 9000, .duration_ns = second };
    quick.sender_ns = second / 2;
    var slow = quick;
    slow.sender_ns = second * 9 / 10;
    try testing.expectEqual(null, limit_of(&quick, 5.0, 8));
    try testing.expectEqual(null, limit_of(&quick, null, 8));
    try testing.expect(limit_of(&slow, 5.0, 8).? == .sender);
    try testing.expect(limit_of(&quick, 5.0, 2).? == .machine_small);
    try testing.expect(limit_of(&quick, 0.4, 8).? == .machine_busy);

    const before: quiet.Sample = .{ .busy = 1000, .total = 2000, .steal = 0 };
    const after: quiet.Sample = .{ .busy = 1300, .total = 2800, .steal = 0 };
    // 300 of 800 ticks busy on 8 processors: 5 idle.
    try testing.expectEqual(5.0, idle_processors(before, after, 8).?);
    try testing.expectEqual(null, idle_processors(null, after, 8));
    try testing.expectEqual(null, idle_processors(after, after, 8));
    try testing.expect(deadline_ns(second, second) > 5 * second);
}
