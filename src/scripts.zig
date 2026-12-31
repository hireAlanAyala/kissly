//! Automation scripts for Kissly.
//!
//! Design rationale (from TigerBeetle):
//! - Bash is not cross platform, suffers from high accidental complexity, and is a second language.
//!   We strive to centralize on Zig for all of the things.
//! - While build.zig is great for _building_ software using a graph of tasks with dependency
//!   tracking, higher-level orchestration is easier if you just write direct imperative code.
//! - To minimize the number of things that need compiling and improve link times, all scripts are
//!   subcommands of a single binary.
//!
//!   This is a special case of the following rule-of-thumb: length of `build.zig` should be O(1).
const std = @import("std");

const stdx = @import("stdx");
const Shell = @import("shell.zig");

const bench_calibrate = @import("./scripts/bench_calibrate.zig");
const bridge_compare = @import("./scripts/bridge_compare.zig");
const cfo = @import("./scripts/cfo.zig");
const changelog = @import("./scripts/changelog.zig");
const ci = @import("./scripts/ci.zig");
const compare = @import("./scripts/compare.zig");
const coverage = @import("./scripts/coverage.zig");
const devhub = @import("./scripts/devhub.zig");
const guarantees = @import("./scripts/guarantees.zig");
const handoff_compare = @import("./scripts/handoff_compare.zig");
const pack_bucket = @import("./scripts/pack_bucket.zig");
const perf_script = @import("./scripts/perf.zig");
const release = @import("./scripts/release.zig");
const seeds = @import("./scripts/seeds.zig");

pub fn log_fn(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (comptime !std.log.logEnabled(message_level, scope)) return;
    stdx.log_with_timestamp(message_level, scope, format, args);
}

pub const std_options: std.Options = .{ .logFn = log_fn };

const CLIArgs = union(enum) {
    @"bench-calibrate": bench_calibrate.CLIArgs,
    @"bridge-compare": bridge_compare.CLIArgs,
    cfo: cfo.CLIArgs,
    changelog: void,
    ci: ci.CLIArgs,
    compare: compare.CLIArgs,
    coverage: coverage.CLIArgs,
    devhub: devhub.CLIArgs,
    guarantees: guarantees.CLIArgs,
    @"handoff-compare": handoff_compare.CLIArgs,
    @"pack-bucket": void,
    perf: perf_script.CLIArgs,
    release: release.CLIArgs,
    seeds: seeds.CLIArgs,

    pub const help =
        \\Usage:
        \\
        \\  zig build scripts -- [-h | --help]
        \\
        \\  zig build scripts -- bench-calibrate
        \\
        \\  zig build scripts -- bridge-compare --base=<commit> [--rounds=<n>]
        \\
        \\  zig build scripts -- cfo [--budget=<duration>] [--refresh=<duration>] [--concurrency=<n>]
        \\
        \\  zig build scripts -- changelog
        \\
        \\  zig build scripts -- ci
        \\
        \\  zig build scripts -- compare [--base=<commit>]
        \\
        \\  zig build scripts -- coverage [--kcov=all|tests|none] [--concurrency=<n>]
        \\
        \\  zig build scripts -- devhub --sha=<sha> [--dry-run]
        \\
        \\  zig build scripts -- guarantees [--only=<text>] [--page]
        \\
        \\  zig build scripts -- handoff-compare (--base=<commit> | --base-tree=<path>)
        \\        [--seeds=<n>] [--steps=<n>]
        \\        [--base-order=<rising|cursor>] [--head-order=<rising|cursor>]
        \\        [--base-rules=<c|core>] [--head-rules=<c|core>]
        \\
        \\  zig build scripts -- pack-bucket
        \\
        \\  zig build scripts -- perf [--connections=<n>] [--requests=<n>]
        \\
        \\  zig build scripts -- release --sha=<sha> (--build [--trial] | --publish)
        \\
        \\  zig build scripts -- seeds [--budget=<duration>] [--runs=<n>]
        \\        [--only=<sim|sidecar|unit|stdx>] [--concurrency=<n>]
        \\
        \\Options:
        \\
        \\  -h, --help
        \\        Print this help message and exit.
        \\
    ;
};

pub fn main() !void {
    var gpa_allocator = std.heap.GeneralPurposeAllocator(.{}){};
    defer switch (gpa_allocator.deinit()) {
        .ok => {},
        .leak => @panic("memory leak"),
    };

    const gpa = gpa_allocator.allocator();

    const shell = try Shell.create(gpa);
    defer shell.destroy();

    var args = try std.process.argsWithAllocator(gpa);
    defer args.deinit();

    const cli_args = stdx.flags(&args, CLIArgs);

    switch (cli_args) {
        .@"bench-calibrate" => |args_bcal| try bench_calibrate.main(shell, gpa, args_bcal),
        .@"bridge-compare" => |args_bridge| try bridge_compare.main(shell, gpa, args_bridge),
        .cfo => |args_cfo| try cfo.main(shell, gpa, args_cfo),
        .changelog => try changelog.main(shell, gpa),
        .ci => |args_ci| try ci.main(shell, gpa, args_ci),
        .compare => |args_compare| try compare.main(shell, gpa, args_compare),
        .coverage => |args_coverage| try coverage.main(shell, gpa, args_coverage),
        .devhub => |args_devhub| try devhub.main(shell, gpa, args_devhub),
        .guarantees => |args_guarantees| try guarantees.main(shell, gpa, args_guarantees),
        .@"handoff-compare" => |args_handoff| try handoff_compare.main(shell, gpa, args_handoff),
        .@"pack-bucket" => try pack_bucket.main(shell, gpa),
        .perf => |args_perf| try perf_script.main(shell, gpa, args_perf),
        .release => |args_release| try release.main(shell, gpa, args_release),
        .seeds => |args_seeds| try seeds.main(shell, gpa, args_seeds),
    }
}
