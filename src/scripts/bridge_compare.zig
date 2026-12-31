//! The bridge's parts at the head against a base commit, on this machine,
//! now: `zig build scripts -- bridge-compare --base=<commit> [--refuse]`.
//!
//! In CI (the devhub job) it reports and never refuses: a part that is
//! slower is said, and the job stays green. What may refuse is run with
//! `--refuse`, on a machine with nothing else on it (owner's advisers,
//! 2026-12-30). A build or a run that fails, or a benchmark that reports
//! no numbers, fails either way. The base is any commit that has the
//! benchmark: the parent, or a fixed old version, so that a slow drift of
//! small losses, each under the threshold, is seen against it.
//!
//! Why this and not a limit: the same code measures several times apart
//! on two of GitHub's machines (`compare.zig` says what was seen), so a
//! fixed number means nothing there. Two builds run in turn on one
//! machine differ by what the code does.
//!
//! What it does:
//!
//! 1. Checks the base out as a git worktree under .zig-cache/compare/ (the
//!    folder `compare` uses) and builds `bench-bridge`, the bridge's
//!    benchmark alone (`src/bridge_benchmark.zig`), there and here, for
//!    production.
//! 2. Runs them in turn, `rounds` times: the base, the head, the base
//!    again. The base's two runs of a round stand either side of the
//!    head's, so a machine that drifts slows both alike.
//! 3. Judges each part by itself, by the medians, on its processor time
//!    (the metrics in `ns`). The base's first runs against its second
//!    runs say how much the same code differs by on this machine: a part
//!    where that is over 3% gets no verdict. Otherwise the head is slower at
//!    over 1.10 of the base, and is warned at over 1.05.
//! 4. Calls a second (the round trip) are shown and never judged: they
//!    depend on which processors the two processes were given.
//!
//! Where the numbers are from (2026-12-30, a desktop at work for others,
//! thirty runs of one build): the medians of five runs of a part differed
//! by at most 2.3% (0.1% for most), and single runs by at most 7%. The
//! copies by themselves, tens of nanoseconds, differed by up to 29%: they
//! are what the 3% gate is for. A part under 50 ns is not judged at all:
//! the figures are whole nanoseconds.
//!
//! 5. Counts the instructions of the four parts together, a call, for
//!    each size, at the base (twice) and at the head: `bridge-count` under
//!    valgrind's cachegrind, a fixed load less an empty run. Shown, never
//!    judged here. Left out, and said, where valgrind is not installed or
//!    the base has no `bridge-count`.
//!
//! No verdict is said, never passed over in silence, and is not a
//! failure: the base has no bridge benchmark (it is older than this
//! file), the base is not a commit of this checkout, or the machine is
//! too busy for a part. A metric that only one side has (added, removed
//! or renamed) is named and not compared.
//!
//! It exits 0 when it has reported; with `--refuse`, 1 when a part is
//! slower. 2 when nothing could be judged, 1 when it failed itself.
//! (`zig build` exits 1 for all but 0; zig-out/bin/scripts gives the code.)

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const stdx = @import("stdx");
const Shell = @import("../shell.zig");

pub const CLIArgs = struct {
    /// The commit to compare with. CI gives the pull request's base, or
    /// on main the commit before the push.
    base: []const u8,
    /// How many times each is run: the head once a round, the base twice.
    rounds: u32 = 5,
    /// Exit 1 when a part is slower. Off: it is said, and the exit is 0.
    refuse: bool = false,
};

/// The most of the base's time the head may take.
const ratio_fail = 1.10;
const ratio_warn = 1.05;
/// How far apart the base's first runs and its second runs may be.
const noise_max = 0.03;
/// A part under this is shown and not judged: a whole nanosecond is too
/// much of it.
const judge_ns_min = 50;

const rounds_max = 15;
/// More than the benchmark reports, and the bound of what is read.
const metrics_max = 128;

/// The round trip is not judged, so its runs are short. The benchmark's
/// parameter of this name (`Bench.parameter`), from the environment.
const round_trip_ms = "20";

const benchmark_path = "src/bridge_benchmark.zig";

const Verdict = enum(u8) { pass = 0, slower = 1, none = 2 };

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    _ = gpa;
    // A build or a run that failed, or numbers that are missing, fail
    // this run: the error is returned.
    const verdict = try compare(shell, cli_args);
    switch (verdict) {
        .pass => {},
        .none => {
            shell.echo("bridge-compare: no verdict", .{});
            std.process.exit(@intFromEnum(verdict));
        },
        .slower => {
            if (cli_args.refuse) std.process.exit(@intFromEnum(verdict));
            shell.echo("bridge-compare: reported, not refused (--refuse is off)", .{});
        },
    }
}

fn compare(shell: *Shell, cli_args: CLIArgs) !Verdict {
    if (builtin.os.tag != .linux) return error.LinuxOnly;
    if (cli_args.rounds < 1 or cli_args.rounds > rounds_max) return error.RoundsOutOfRange;

    const base = shell.exec_stdout("git rev-parse --verify --quiet {name}^{commit}", .{
        .name = cli_args.base,
        .commit = "{commit}",
    }) catch {
        shell.echo("{s} is no commit of this checkout: nothing to compare with", .{cli_args.base});
        return .none;
    };
    const benchmark = try shell.exec_stdout("git ls-tree --name-only {base} {path}", .{
        .base = base,
        .path = benchmark_path,
    });
    if (benchmark.len == 0) {
        shell.echo("the base {s} has no bridge benchmark: nothing to compare with", .{base});
        return .none;
    }

    const root = try shell.project_root.realpathAlloc(shell.arena.allocator(), ".");
    const base_dir = try shell.fmt("{s}/.zig-cache/compare/{s}", .{ root, base });
    try base_checkout(shell, base_dir, base);

    try shell.env.put("round_trip_ms", round_trip_ms);
    // The first run of each builds it, and is not counted.
    shell.echo("building the base, {s}", .{base});
    _ = try run(shell, base_dir);
    shell.echo("building the head", .{});
    _ = try run(shell, root);

    var base_first: [rounds_max][]const Metric = undefined;
    var base_second: [rounds_max][]const Metric = undefined;
    var head: [rounds_max][]const Metric = undefined;
    for (0..cli_args.rounds) |round| {
        base_first[round] = try run(shell, base_dir);
        head[round] = try run(shell, root);
        base_second[round] = try run(shell, base_dir);
        shell.echo("round {d} of {d}", .{ round + 1, cli_args.rounds });
    }
    const verdict = conclude(shell, .{
        .base_first = base_first[0..cli_args.rounds],
        .base_second = base_second[0..cli_args.rounds],
        .head = head[0..cli_args.rounds],
    });
    try instructions_compare(shell, base_dir, root);
    return verdict;
}

// ---------------------------------------------------------------------
// Instructions.
// ---------------------------------------------------------------------

pub const instruction_sizes = [_][]const u8{ "small", "medium", "large" };
pub const instructions_unit = "instructions";

/// The cycles of the counted run; each is 32 calls (`bridge-count`).
const instruction_cycles = 16;
const instruction_calls = instruction_cycles * 32;

/// The base's count twice and the head's, a call, for each size.
fn instructions_compare(shell: *Shell, base_dir: []const u8, head_dir: []const u8) !void {
    const base_first = try instructions(shell, base_dir) orelse return;
    const head = try instructions(shell, head_dir) orelse return;
    const base_second = try instructions(shell, base_dir) orelse return;
    shell.echo("{s: <36} {s: >10} {s: >10} {s: >7} {s: >7}", .{
        "instructions a call", "base", "head", "ratio", "noise",
    });
    for (instruction_sizes, base_first, base_second, head) |size, first, second, count| {
        shell.echo("bridge_instructions_{s: <16} {d: >10} {d: >10} {d: >7.4} {d: >7.4}  {s}", .{
            size,                                                  first,
            count,                                                 ratio(count, first),
            ratio(@max(first, second), @min(first, second)) - 1.0, "recorded, not judged",
        });
    }
}

/// The instructions of one call's four parts, for each size, of the
/// checkout in `dir`. Null, and said, when they cannot be counted here.
pub fn instructions(shell: *Shell, dir: []const u8) !?[instruction_sizes.len]u64 {
    shell.exec("which valgrind", .{}) catch {
        shell.echo("instructions: not counted, valgrind is not installed", .{});
        return null;
    };
    try shell.pushd(dir);
    defer shell.popd();

    const steps = try shell.exec_stdout("./zig/zig build --list-steps", .{});
    if (std.mem.indexOf(u8, steps, "bridge-count") == null) {
        shell.echo("instructions: not counted, {s} has no bridge-count", .{dir});
        return null;
    }
    try shell.exec("./zig/zig build bridge-count --release=safe", .{});
    var counts: [instruction_sizes.len]u64 = undefined;
    for (&counts, instruction_sizes) |*count, size| {
        const empty = try instructions_run(shell, size, 0);
        const loaded = try instructions_run(shell, size, instruction_cycles);
        if (loaded <= empty) return error.InstructionsNotCounted;
        count.* = (loaded - empty) / instruction_calls;
    }
    return counts;
}

fn instructions_run(shell: *Shell, size: []const u8, cycles: u32) !u64 {
    const captured = try shell.exec_stdout_stderr(
        "valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null " ++
            "zig-out/bin/bridge-count {size} {cycles}",
        .{ .size = size, .cycles = cycles },
    );
    return instructions_parse(captured[1]) orelse error.InstructionsNotCounted;
}

/// The count in cachegrind's summary: "==123== I refs:  1,893,667"
/// ("I   refs:" before valgrind 3.21).
fn instructions_parse(output: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        _, const after = stdx.cut(line, "== I") orelse continue;
        const label, const digits = stdx.cut(after, "refs:") orelse continue;
        if (std.mem.trim(u8, label, " ").len != 0) continue;
        var count: u64 = 0;
        var seen = false;
        for (std.mem.trim(u8, digits, " ")) |char| {
            if (char == ',') continue;
            if (!std.ascii.isDigit(char)) return null;
            count = count * 10 + (char - '0');
            seen = true;
        }
        return if (seen) count else null;
    }
    return null;
}

const Runs = struct {
    base_first: []const []const Metric,
    base_second: []const []const Metric,
    head: []const []const Metric,
};

fn conclude(shell: *Shell, runs: Runs) Verdict {
    var counts = std.enums.EnumArray(Judgement.Kind, u32).initFill(0);
    shell.echo("{s: <36} {s: >10} {s: >10} {s: >7} {s: >7}", .{
        "metric", "base", "head", "ratio", "noise",
    });
    for (runs.head[0]) |metric| {
        var values: [3][rounds_max]u64 = undefined;
        const all = [_][]const []const Metric{ runs.base_first, runs.base_second, runs.head };
        const whole = for (all, &values) |side, *side_values| {
            if (!values_of(side, metric, side_values)) break false;
        } else true;
        if (!whole) {
            shell.echo("{s: <36} not in every run of the base: not compared", .{metric.name});
            continue;
        }
        const rounds = runs.head.len;
        const judgement = judge(
            metric.unit,
            values[0][0..rounds],
            values[1][0..rounds],
            values[2][0..rounds],
        );
        counts.set(judgement.kind, counts.get(judgement.kind) + 1);
        shell.echo("{s: <36} {d: >10} {d: >10} {d: >7.3} {d: >7.3}  {s}", .{
            metric.name,     judgement.base,  judgement.head,
            judgement.ratio, judgement.noise, judgement.kind.words(),
        });
    }
    for (runs.base_first[0]) |metric| {
        if (metric_find(runs.head[0], metric.name) == null) {
            shell.echo("{s: <36} only the base has it: not compared", .{metric.name});
        }
    }

    shell.echo("{d} parts passed, {d} warned, {d} slower, {d} with no verdict (the base " ++
        "against itself over {d}%)", .{
        counts.get(.pass),  counts.get(.warn), counts.get(.slower),
        counts.get(.noisy), noise_max * 100,
    });
    if (counts.get(.slower) > 0) {
        shell.echo("slower: a part takes over {d:.2} of the base's processor time", .{ratio_fail});
        return .slower;
    }
    if (counts.get(.pass) + counts.get(.warn) == 0) return .none;
    return .pass;
}

/// The metric's value in every run of a side; false when a run lacks it,
/// or has it in another unit.
fn values_of(side: []const []const Metric, metric: Metric, values: *[rounds_max]u64) bool {
    assert(side.len <= rounds_max);
    for (side, values[0..side.len]) |metrics, *value| {
        const found = metric_find(metrics, metric.name) orelse return false;
        if (!std.mem.eql(u8, found.unit, metric.unit)) return false;
        value.* = found.value;
    }
    return true;
}

// ---------------------------------------------------------------------
// The arithmetic.
// ---------------------------------------------------------------------

const Judgement = struct {
    kind: Kind,
    base: u64,
    head: u64,
    /// The head's for each of the base's.
    ratio: f64,
    /// How far the base's first runs are from its second, as a part of
    /// the smaller.
    noise: f64,

    const Kind = enum {
        pass,
        warn,
        slower,
        /// The same code differed too much: no verdict.
        noisy,
        /// Not a processor time, or too small a one: shown only.
        recorded,

        fn words(kind: Kind) []const u8 {
            return switch (kind) {
                .pass => "",
                .warn => "warning",
                .slower => "SLOWER",
                .noisy => "no verdict: the base differs from itself",
                .recorded => "recorded, not judged",
            };
        }
    };
};

fn judge(
    unit: []const u8,
    base_first: []const u64,
    base_second: []const u64,
    head: []const u64,
) Judgement {
    assert(head.len >= 1);
    assert(base_first.len == head.len);
    assert(base_second.len == head.len);
    var both: [2 * rounds_max]u64 = undefined;
    stdx.copy_disjoint(.inexact, u64, &both, base_first);
    stdx.copy_disjoint(.inexact, u64, both[base_first.len..], base_second);

    const base = median(both[0 .. 2 * head.len]);
    const head_median = median(head);
    const first = median(base_first);
    const second = median(base_second);
    var judgement: Judgement = .{
        .kind = .recorded,
        .base = base,
        .head = head_median,
        .ratio = ratio(head_median, base),
        .noise = ratio(@max(first, second), @min(first, second)) - 1.0,
    };
    if (!std.mem.eql(u8, unit, "ns")) return judgement;
    if (base < judge_ns_min) return judgement;
    judgement.kind = if (judgement.noise > noise_max)
        .noisy
    else if (judgement.ratio > ratio_fail)
        .slower
    else if (judgement.ratio > ratio_warn)
        .warn
    else
        .pass;
    return judgement;
}

/// `a` for each of `b`; 1 when `b` is nothing, which a time under a
/// nanosecond is.
fn ratio(a: u64, b: u64) f64 {
    if (b == 0) return 1.0;
    return @as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b));
}

/// The middle value; of an even number, the lower of the two.
fn median(values: []const u64) u64 {
    assert(values.len >= 1);
    assert(values.len <= 2 * rounds_max);
    var sorted_buf: [2 * rounds_max]u64 = undefined;
    const sorted = sorted_buf[0..values.len];
    stdx.copy_disjoint(.exact, u64, sorted, values);
    std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
    return sorted[(values.len - 1) / 2];
}

// ---------------------------------------------------------------------
// The benchmark's lines.
// ---------------------------------------------------------------------

pub const Metric = struct {
    name: []const u8,
    unit: []const u8,
    value: u64,
};

/// The prefix of every metric of the bridge, whichever side or language
/// it is of.
pub const metric_prefix = "bridge_";

/// Every `bridge_<name> = <value> <unit>` line of a benchmark's output,
/// in its order. Slices of `output`. Lines of anything else are passed
/// over; a line that begins as a metric and is not one is an error.
pub fn metrics_parse(arena: std.mem.Allocator, output: []const u8) ![]const Metric {
    var metrics: std.ArrayListUnmanaged(Metric) = .empty;
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, metric_prefix)) continue;
        const name, const rest = stdx.cut(line, " = ") orelse continue;
        if (std.mem.indexOfScalar(u8, name, ' ') != null) continue;
        const value_text, const unit = stdx.cut(rest, " ") orelse return error.BadMeasurement;
        const value = std.fmt.parseInt(u64, value_text, 10) catch return error.BadMeasurement;
        if (unit.len == 0) return error.BadMeasurement;
        if (metric_find(metrics.items, name) != null) return error.MetricTwice;
        if (metrics.items.len == metrics_max) return error.TooManyMetrics;
        try metrics.append(arena, .{ .name = name, .unit = unit, .value = value });
    }
    return metrics.items;
}

pub fn metric_find(metrics: []const Metric, name: []const u8) ?Metric {
    for (metrics) |metric| {
        if (std.mem.eql(u8, metric.name, name)) return metric;
    }
    return null;
}

// ---------------------------------------------------------------------
// The two builds, and a run.
// ---------------------------------------------------------------------

/// The base's files, as a worktree of this repository, with this
/// checkout's compiler (`compare.zig`, `base_checkout`: the same folder).
/// `handoff_compare.zig` checks its base out with it too.
pub fn base_checkout(shell: *Shell, dir: []const u8, commit: []const u8) !void {
    try shell.exec("git worktree prune", .{});
    if (!try shell.dir_exists(dir)) {
        try shell.exec("git worktree add --detach {dir} {commit}", .{
            .dir = dir,
            .commit = commit,
        });
    }
    // Over whatever is there, then the commit's own files put back. `cp`'s
    // options for "only what is missing" differ between its versions: the one
    // on GitHub's machines refused ours.
    try shell.exec("cp -a --remove-destination zig/. {dir}/zig/", .{ .dir = dir });
    try shell.pushd(dir);
    defer shell.popd();

    try shell.exec("git checkout --quiet -- zig", .{});

    // The directory's name says which commit it is; so does git.
    const checked_out = try shell.exec_stdout("git rev-parse HEAD", .{});
    if (!std.mem.eql(u8, checked_out, commit)) return error.BaseMoved;
}

/// One run of the bridge's benchmark of the checkout in `dir`, built for
/// production: its metrics.
fn run(shell: *Shell, dir: []const u8) ![]const Metric {
    try shell.pushd(dir);
    defer shell.popd();

    const captured = try shell.exec_stdout_stderr(
        "./zig/zig build bench-bridge --release=safe",
        .{},
    );
    // `Bench.report` writes to stderr, and says the build first.
    if (std.mem.indexOf(u8, captured[1], "build: ReleaseSafe") == null) return error.NotRelease;
    const metrics = try metrics_parse(shell.arena.allocator(), captured[1]);
    if (metrics.len == 0) return error.NoMetrics;
    return metrics;
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

test "bridge-compare: the benchmark's lines" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const metrics = try metrics_parse(arena,
        \\build: ReleaseSafe
        \\samples=35
        \\bridge_server_publish_small = 96 ns
        \\bridge_round_trip_small_depth_8 = 3598944 calls/s
        \\bridge answers 1711161, bytes 2201031882, counter 0000d1fff73f3404
        \\crc_frame_64 = 12 ns
        \\
    );
    try std.testing.expectEqual(2, metrics.len);
    try std.testing.expectEqualStrings("bridge_server_publish_small", metrics[0].name);
    try std.testing.expectEqualStrings("ns", metrics[0].unit);
    try std.testing.expectEqual(96, metrics[0].value);
    try std.testing.expectEqualStrings("calls/s", metrics[1].unit);
    try std.testing.expectEqual(3_598_944, metric_find(metrics, metrics[1].name).?.value);
    try std.testing.expectEqual(null, metric_find(metrics, "bridge_server_publish"));

    try std.testing.expectError(error.BadMeasurement, metrics_parse(arena, "bridge_a = x ns\n"));
    try std.testing.expectError(error.BadMeasurement, metrics_parse(arena, "bridge_a = 1\n"));
    try std.testing.expectError(
        error.MetricTwice,
        metrics_parse(arena, "bridge_a = 1 ns\nbridge_a = 2 ns\n"),
    );
}

test "bridge-compare: cachegrind's count" {
    try std.testing.expectEqual(1_893_667, instructions_parse(
        \\==3313540== Cachegrind, a high-precision tracing profiler
        \\==3313540==
        \\==3313540== I refs:        1,893,667
        \\
    ));
    try std.testing.expectEqual(28_947_583, instructions_parse("==1== I   refs:      28,947,583"));
    try std.testing.expectEqual(null, instructions_parse("==1== I1  misses:      1,234\n"));
    try std.testing.expectEqual(null, instructions_parse("==1== I refs:\n"));
    try std.testing.expectEqual(null, instructions_parse(""));
}

test "bridge-compare: the median, and the verdict at its edges" {
    try std.testing.expectEqual(3, median(&.{ 5, 1, 3, 2, 4 }));
    try std.testing.expectEqual(2, median(&.{ 4, 1, 3, 2 }));
    try std.testing.expectEqual(7, median(&.{7}));

    const T = struct {
        fn check(head: u64, want: Judgement.Kind) !void {
            const judgement = judge("ns", &.{ 1000, 1000, 1000 }, &.{ 1000, 1000, 1000 }, &.{
                head, head, head,
            });
            try std.testing.expectEqual(want, judgement.kind);
        }
    };
    try T.check(1000, .pass);
    try T.check(700, .pass);
    try T.check(1050, .pass);
    try T.check(1051, .warn);
    try T.check(1100, .warn);
    try T.check(1101, .slower);
    try T.check(5000, .slower);

    // One run that another process interrupted does not move a median.
    try std.testing.expectEqual(
        Judgement.Kind.pass,
        judge("ns", &.{ 1000, 9000, 1000 }, &.{ 1000, 1000, 1000 }, &.{ 1000, 9000, 1000 }).kind,
    );
    // The base against itself: under 3% is judged, over it is not,
    // however slow the head.
    const base_first = [_]u64{ 1000, 1000, 1000 };
    try std.testing.expectEqual(
        Judgement.Kind.slower,
        judge("ns", &base_first, &.{ 1029, 1029, 1029 }, &.{ 2000, 2000, 2000 }).kind,
    );
    try std.testing.expectEqual(
        Judgement.Kind.noisy,
        judge("ns", &base_first, &.{ 1031, 1031, 1031 }, &.{ 2000, 2000, 2000 }).kind,
    );
    try std.testing.expectEqual(
        Judgement.Kind.noisy,
        judge("ns", &.{ 1031, 1031, 1031 }, &base_first, &.{ 2000, 2000, 2000 }).kind,
    );
    // Calls a second, and a time too small for whole nanoseconds: shown.
    try std.testing.expectEqual(
        Judgement.Kind.recorded,
        judge("calls/s", &base_first, &base_first, &.{ 10, 10, 10 }).kind,
    );
    try std.testing.expectEqual(
        Judgement.Kind.recorded,
        judge("ns", &.{ 49, 49, 49 }, &.{ 49, 49, 49 }, &.{ 490, 490, 490 }).kind,
    );
    try std.testing.expectEqual(
        Judgement.Kind.slower,
        judge("ns", &.{ 50, 50, 50 }, &.{ 50, 50, 50 }, &.{ 56, 56, 56 }).kind,
    );
    try std.testing.expectEqual(1.0, judge("ns", &.{0}, &.{0}, &.{0}).ratio);
}
