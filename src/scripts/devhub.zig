//! Devhub metrics uploader.
//!
//! Runs the benchmark pipeline on every merge to `main`, serializes
//! the results as a `MetricBatch` JSON object, and appends the entry
//! to `hireAlanAyala/kissly-devhubdb/devhub/data.json` via
//! git-clone-reset-append-commit-push. The dashboard (Phase G) reads
//! the same file.
//!
//! **Port source:** `src/scripts/devhub.zig` from TigerBeetle
//! (`/home/walker/Documents/personal/tigerbeetle`, 466 lines).
//! Survival ~25% (per DR-4). The transplantable structures live here;
//! tigerbeetle-binary-specific orchestration was dropped.
//!
//! **Granularity:** per-passage transplant with file:line citations,
//! not whole-file `cp`-then-trim. Engineering value 2 ("copy-first,
//! trim-second at whatever granularity the TB file permits") picks
//! the granularity from survival ratio: ≥80% → whole-file; below →
//! per-passage. DR-4 put this file at ~25%, so per-passage is the
//! correct scope. Transplanted passages below cite TB line numbers;
//! deletions are grouped by concern with bucket tags.
//!
//! **Transplanted verbatim from template:**
//!
//!   - `Metric` struct — TB lines 438–442.
//!   - `MetricBatch` struct — TB lines 444–452.
//!   - `get_measurement` helper — TB lines 379–393. Parses
//!     `"label = value unit"` lines; DR-2 confirmed our bench output
//!     matches this shape verbatim.
//!   - `upload_run` git-clone/fetch/reset/append/commit/push loop
//!     with 32-retry on conflict — TB lines 395–436.
//!
//! **Transplanted (TB lines verbatim, with path / unit swaps):**
//!
//!   - `build_time_debug_ms` + `build_time_ms` + `executable_size_bytes`
//!     (TB lines 109–127). Debug build → release build (cache
//!     cleaned between), each wrapped in a `std.time.Timer`. Release
//!     build's output is stat'd for size. Our binary is
//!     `zig-out/bin/server`; TB's is the top-level `tigerbeetle`.
//!   - `replica log lines` analog — `bench_log_lines`, counted from
//!     the SLA benchmark's stderr (TB lines 174 / 193 / 350).
//!   - `upload_nyrkio` (TB lines 454–466). POSTs each `MetricBatch`
//!     to Nyrkiö's change-point detection service alongside the
//!     devhubdb git-push. One principled divergence: `env_get` →
//!     `env_get_option` so a missing `NYRKIO_TOKEN` is a graceful
//!     no-op rather than an error routed through the outer catch.
//!     Semantically identical to TB's end-to-end behavior, but the
//!     intent (optional destination) is explicit at the call site.
//!   - `devhub_coverage` (TB lines 58–95) is `src/scripts/coverage.zig`:
//!     a machine that measures runs nothing beside it.
//!
//! **Deletions (all principled — tigerbeetle-binary-specific or
//! scoped to a later phase):**
//!
//!   - Changelog detection + `no_changelog_flag` branching
//!     (TB lines 129–164) — TB-release-specific.
//!   - `./tigerbeetle benchmark` stdout parsing for TB-specific
//!     metrics (TB lines 174–204): `tx/s`, `batch p100`, `query p100`,
//!     `rss`, `datafile`, `checksum(message_size_max)`. None apply
//!     to our benches.
//!   - `tigerbeetle inspect integrity` / `format` / `start` + manual
//!     `Header.PingClient` TCP ping (TB lines 180–309) — tigerbeetle-
//!     CLI-specific.
//!   - `ci_pipeline_duration_s` query (TB lines 311–332).
//!     **Revisit after `workflow_run` split** — TB uses `merge_group`
//!     (a completed prior workflow); our `push` trigger runs devhub
//!     inside the workflow it would measure, so `updatedAt -
//!     startedAt` is a partial duration that doesn't match the
//!     metric's name. See `devhub_metrics` body for full context.
//!
//! **Surgical edits on transplanted structures:**
//!
//!   - `upload_run` clone URL:
//!     `github.com/tigerbeetle/devhubdb` →
//!     `github.com/hireAlanAyala/kissly-devhubdb`.
//!   - `MetricBatch.attributes.git_repo` value:
//!     `https://github.com/tigerbeetle/tigerbeetle` →
//!     `https://github.com/hireAlanAyala/kissly`.
//!
//! **Written fresh for Kissly (no TB equivalent applies):**
//!
//!   - `devhub_metrics` body — runs `./zig/zig build bench`, captures
//!     stderr (where `bench.report` writes via `std.debug.print`),
//!     parses per-bench metrics via `get_measurement`, builds
//!     `MetricBatch`.
//!   - `CLIArgs` — `sha: []const u8` + `dry_run: bool = false`.
//!     Their `skip_kcov` is `coverage.zig`'s `kcov`.
//!
//! **Execution order note (plan 2026-04-22 revision):** at this
//! file's ship time, `MetricBatch.metrics` carries only primitive +
//! pipeline tiers (no SLA yet). Phase D adds the SLA tier by
//! inserting a `./zig-out/bin/benchmark` call into
//! `devhub_metrics` and appending its parsed metrics.
//!
//! **Upload semantics:** append-only, not merge. One entry per
//! `(commit_sha, timestamp)`; no deduplication, no aggregation. 32
//! push-conflict retries; fail hard if exhausted.
//!
//! Full PAT / secret setup is documented in the plan's
//! "Blocking on human" section.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;

const stdx = @import("stdx");
const Shell = @import("../shell.zig");
const bridge_compare = @import("bridge_compare.zig");

const log = std.log;

pub const CLIArgs = struct {
    sha: []const u8,
    /// Our addition, not in TB. **Principled divergence:** our
    /// CI invokes this script before a change lands too (for end-to-end
    /// dry verification — `.github/workflows/ci.yml`, the "dry-run"
    /// job); TB's pipeline only
    /// invokes devhub on merged commits. The `--dry-run` branch
    /// prints the `MetricBatch` JSON to stdout instead of cloning
    /// devhubdb + pushing.
    dry_run: bool = false,
};

pub fn main(shell: *Shell, _: std.mem.Allocator, cli_args: CLIArgs) !void {
    try devhub_metrics(shell, cli_args);
}

fn devhub_metrics(shell: *Shell, cli_args: CLIArgs) !void {
    var section = try shell.open_section("metrics");
    defer section.close();

    // Commit timestamp. Preserves TB's `git show -s --format=%ct` +
    // parseInt shape (TB lines 101–103).
    const commit_timestamp_str =
        try shell.exec_stdout("git show -s --format=%ct {sha}", .{ .sha = cli_args.sha });
    const commit_timestamp = try std.fmt.parseInt(u64, commit_timestamp_str, 10);

    // --- Build-time and binary-size metrics ---
    //
    // Transplanted from TB lines 107–127. Debug build first, then a
    // cache-cleared release build. Release build's binary is stat'd
    // for size. The SLA-tier benchmark later re-uses the release
    // install, so no wasted build work.
    //
    // Principled divergence from TB: TB wraps each build in a
    // `defer shell.project_root.deleteFile("tigerbeetle")` to avoid
    // stale-binary state between builds. We skip the delete — Zig's
    // `addInstallArtifact` step overwrites `zig-out/bin/server`
    // atomically on each `build install`, so there's no stale-state
    // risk. Also keeps the release binary on disk for the SLA bench
    // below (TB deletes theirs and unzips from `zig-out/dist/`).
    var timer = try std.time.Timer.start();

    // Not in a dry run, which prints 0 for it: it proves nothing that
    // other jobs do not, and costs that one, the longest, minutes.
    const build_time_debug_ms = if (cli_args.dry_run) 0 else blk: {
        timer.reset();
        try shell.exec_zig("build install", .{});
        break :blk timer.read() / std.time.ns_per_ms;
    };

    const build_time_ms, const executable_size_bytes = blk: {
        timer.reset();
        try shell.project_root.deleteTree(".zig-cache");
        try shell.exec_zig("build --release=safe install", .{});
        break :blk .{
            timer.read() / std.time.ns_per_ms,
            (try shell.cwd.statFile("zig-out/bin/server")).size,
        };
    };

    // Run the bench pipeline end-to-end once. `bench.report` writes
    // to stderr via `std.debug.print`, so the measurement lines are
    // in the stderr capture. A release build: the figures published
    // are what a user's server does, not Debug's (several times
    // slower). The budgets `unit-test` checks stay Debug's.
    const bench_captured = try shell.exec_stdout_stderr(
        "./zig/zig build bench --release=safe",
        .{},
    );
    assert(std.mem.indexOf(u8, bench_captured[1], "build: ReleaseSafe") != null);
    const bench_output = bench_captured[1];

    const aegis_checksum_ns = try get_measurement(bench_output, "aegis_checksum", "ns");
    const crc_frame_64_ns = try get_measurement(bench_output, "crc_frame_64", "ns");
    const crc_frame_256_ns = try get_measurement(bench_output, "crc_frame_256", "ns");
    const crc_frame_1024_ns = try get_measurement(bench_output, "crc_frame_1024", "ns");
    const crc_frame_4096_ns = try get_measurement(bench_output, "crc_frame_4096", "ns");
    const crc_frame_65536_ns = try get_measurement(bench_output, "crc_frame_65536", "ns");
    const hmac_session_ns = try get_measurement(bench_output, "hmac_session", "ns");
    const wal_parse_ns = try get_measurement(bench_output, "wal_parse", "ns");
    const route_match_ns = try get_measurement(bench_output, "route_match", "ns");
    const get_product_ns = try get_measurement(bench_output, "get_product", "ns");
    const list_products_ns = try get_measurement(bench_output, "list_products", "ns");
    const update_product_ns = try get_measurement(bench_output, "update_product", "ns");

    // The sidecar bridge's parts (`src/bridge_benchmark.zig`, and Node's
    // half, `packages/ts/test/bridge_benchmark.ts`): every line they
    // report, under the name they give it.
    const bridge_metrics = try bridge_metrics_read(shell, bench_output);

    // SLA tier: start an ephemeral server, run `benchmark`,
    // parse its output, kill the server. The release install above
    // already produced `zig-out/bin/server`, so no re-build here.
    // Separate function so the server's teardown is guaranteed via
    // defer even on parse error.
    const sla = try run_sla_benchmark(shell);

    // `ci_pipeline_duration_s` deliberately not emitted here — see
    // file header "Deletions" entry for full context. Short version:
    // our `push` trigger runs devhub inside the workflow it would
    // measure, so `gh run list`'s `updatedAt - startedAt` is a
    // partial duration that doesn't match the metric's name.
    // Revisit after `workflow_run` split (tracked follow-up).

    var batch = MetricBatch{
        .timestamp = commit_timestamp,
        .attributes = .{
            .git_repo = "https://github.com/hireAlanAyala/kissly",
            .git_commit = cli_args.sha,
            .branch = "main",
        },
        .metrics = &[_]Metric{
            // Primitive tier — one per kernel.
            .{ .name = "aegis_checksum", .value = aegis_checksum_ns, .unit = "ns" },
            .{ .name = "crc_frame_64", .value = crc_frame_64_ns, .unit = "ns" },
            .{ .name = "crc_frame_256", .value = crc_frame_256_ns, .unit = "ns" },
            .{ .name = "crc_frame_1024", .value = crc_frame_1024_ns, .unit = "ns" },
            .{ .name = "crc_frame_4096", .value = crc_frame_4096_ns, .unit = "ns" },
            .{ .name = "crc_frame_65536", .value = crc_frame_65536_ns, .unit = "ns" },
            .{ .name = "hmac_session", .value = hmac_session_ns, .unit = "ns" },
            .{ .name = "wal_parse", .value = wal_parse_ns, .unit = "ns" },
            .{ .name = "route_match", .value = route_match_ns, .unit = "ns" },
            // Pipeline tier — state machine prefetch + commit.
            .{ .name = "get_product", .value = get_product_ns, .unit = "ns" },
            .{ .name = "list_products", .value = list_products_ns, .unit = "ns" },
            .{ .name = "update_product", .value = update_product_ns, .unit = "ns" },
            // SLA tier — closed-loop HTTP throughput + percentiles.
            //
            // `benchmark_load` also emits `closed_loop = 1 count`
            // as stdout metadata. Not forwarded here: it's a
            // constant-1 signal (we're always closed-loop until the
            // open-loop follow-up lands), so it has no time-series
            // value for the dashboard. Documented so a reader
            // grepping the bench output against the dashboard's
            // metric list finds the principle (don't forward
            // constant-valued signals).
            .{ .name = "benchmark_throughput", .value = sla.throughput, .unit = "req/s" },
            .{ .name = "benchmark_latency_p1", .value = sla.p1, .unit = "ms" },
            .{ .name = "benchmark_latency_p50", .value = sla.p50, .unit = "ms" },
            .{ .name = "benchmark_latency_p99", .value = sla.p99, .unit = "ms" },
            .{ .name = "benchmark_latency_p100", .value = sla.p100, .unit = "ms" },
            .{ .name = "benchmark_errors", .value = sla.errors, .unit = "count" },
            .{ .name = "benchmark_failure_pages", .value = sla.failure_pages, .unit = "count" },
            // Build signals + log-volume. Audit 2026-04-23 retrofit
            // (H.2). TB emits these; we dropped them at E ship time
            // and re-added under the "don't omit what TB has" bias.
            // `ci_pipeline_duration_s` intentionally omitted — see
            // the note in `devhub_metrics` above.
            //
            // `bench_log_lines` baseline is tight: the current
            // `benchmark_load` emits exactly two lines (`log.info`
            // at startup + `log.warn` trailer about closed-loop
            // omission). A flat line at 2 on the dashboard is the
            // "no regression" state — any bump means a hot-path
            // logging call landed.
            .{ .name = "executable_size_bytes", .value = executable_size_bytes, .unit = "bytes" },
            .{ .name = "build_time_ms", .value = build_time_ms, .unit = "ms" },
            .{ .name = "build_time_debug_ms", .value = build_time_debug_ms, .unit = "ms" },
            .{ .name = "bench_log_lines", .value = sla.log_lines, .unit = "count" },
        },
    };
    batch.metrics = try std.mem.concat(
        shell.arena.allocator(),
        Metric,
        &.{ batch.metrics, bridge_metrics },
    );

    if (cli_args.dry_run) {
        log.info("dry-run: MetricBatch follows (not uploaded)", .{});
        const payload = try std.json.stringifyAlloc(
            shell.arena.allocator(),
            batch,
            .{ .whitespace = .indent_2 },
        );
        shell.echo("{s}", .{payload});
    } else {
        // TB lines 366–372 — two *independent* upload destinations.
        // Failure of one doesn't block the other: both catches log
        // and continue. devhubdb holds the raw time series; Nyrkiö
        // does change-point detection on the same batches. A
        // transient push failure to devhubdb shouldn't forfeit the
        // Nyrkiö datapoint for that commit.
        //
        // Surgical addition on top of TB's shape: we track which
        // destination actually succeeded so we can fail the CI job
        // if both silently no-op'd. TB doesn't need this because
        // they treat devhubdb + Nyrkiö as independent-but-parallel
        // destinations and accept rare simultaneous failures. Our
        // Nyrkiö token isn't set yet, so "Nyrkiö ok" under our
        // current state means "skipped because unconfigured" — not
        // a real data point. Without this check, a transient
        // devhubdb failure would silently drop a commit's row from
        // the dashboard, green CI included.
        const devhubdb_uploaded = if (upload_run(shell, &batch)) |_| true else |err| blk: {
            log.err("failed to upload devhubdb metrics: {}", .{err});
            break :blk false;
        };
        const nyrkio_uploaded = upload_nyrkio(shell, &batch) catch |err| blk: {
            log.err("failed to upload Nyrkiö metrics: {}", .{err});
            break :blk false;
        };
        if (!devhubdb_uploaded and !nyrkio_uploaded) {
            log.err(
                "all upload destinations failed or unconfigured — " ++
                    "dashboard will miss this commit",
                .{},
            );
            return error.AllUploadsFailed;
        }
    }

    for (batch.metrics) |metric| {
        std.log.info("{s} = {} {s}", .{ metric.name, metric.value, metric.unit });
    }
}

// --- The bridge's metrics ---
//
// Written fresh (no TB equivalent). The benchmarks name their own
// metrics, so a part or a language added there is in the batch with no
// change here (`bridge_compare.metrics_parse`, which CI's comparison
// reads the same lines with). What must not go missing unseen is named
// below: a benchmark that stopped reporting a part fails this run, as a
// figure `get_measurement` cannot find does.

const bridge_sizes = [_][]const u8{ "small", "medium", "large" };

/// The metrics every batch holds, each for the three sizes: the
/// server's two parts, a process's two in Zig and in Node, and the
/// checksum and the copies by themselves.
const bridge_parts = [_][]const u8{
    "bridge_server_publish_", "bridge_server_collect_",
    "bridge_zig_take_",       "bridge_zig_answer_",
    "bridge_node_take_",      "bridge_node_answer_",
    "bridge_checksum_",       "bridge_copy_",
};

fn bridge_metrics_read(shell: *Shell, bench_output: []const u8) ![]const Metric {
    const arena = shell.arena.allocator();
    const parsed = try bridge_compare.metrics_parse(arena, bench_output);
    inline for (bridge_sizes) |size| {
        inline for (bridge_parts) |part| try bridge_metric_require(parsed, part ++ size, "ns");
        inline for (.{ "1", "8" }) |depth| {
            const name = "bridge_round_trip_" ++ size ++ "_depth_" ++ depth;
            try bridge_metric_require(parsed, name, "calls/s");
        }
    }
    try bridge_metric_require(parsed, "bridge_handoff_empty", "ns");

    // The instructions of a call's four parts: the same on every runner,
    // where time is not. Left out where valgrind is not installed.
    const counted = try bridge_compare.instructions(shell, ".");
    const counted_len = if (counted == null) 0 else bridge_compare.instruction_sizes.len;

    const metrics = try arena.alloc(Metric, parsed.len + counted_len);
    for (metrics[0..parsed.len], parsed) |*metric, read| {
        metric.* = .{ .name = read.name, .unit = read.unit, .value = read.value };
    }
    if (counted) |counts| {
        inline for (bridge_compare.instruction_sizes, counts, metrics[parsed.len..]) |
            size,
            count,
            *metric,
        | {
            metric.* = .{
                .name = "bridge_instructions_" ++ size,
                .unit = bridge_compare.instructions_unit,
                .value = count,
            };
        }
    }
    return metrics;
}

fn bridge_metric_require(
    parsed: []const bridge_compare.Metric,
    name: []const u8,
    unit: []const u8,
) !void {
    const metric = bridge_compare.metric_find(parsed, name) orelse {
        std.log.err("can't extract '{s}' measurement", .{name});
        return error.BadMeasurement;
    };
    if (!std.mem.eql(u8, metric.unit, unit)) {
        std.log.err("'{s}' is in {s}, not {s}", .{ name, metric.unit, unit });
        return error.BadMeasurement;
    }
}

// --- SLA benchmark orchestration ---
//
// Written fresh (no TB equivalent — TB spawns `tigerbeetle` + runs
// `tigerbeetle benchmark`; ours spawns `kissly start` + runs
// `benchmark`). Shape borrows from the removed
// `scripts/perf.zig` orchestration at commit `67993e8~1`: start
// with --port=0, read actual port from stdout, run tool against
// it, SIGTERM on teardown.
//
// Errors during the run return error.SlaBenchmarkFailed rather
// than partial data; devhub would rather fail loud than upload a
// bad SLA row.

const SlaMetrics = struct {
    throughput: u64,
    p1: u64,
    p50: u64,
    p99: u64,
    p100: u64,
    errors: u64,
    /// Answers that were the framework's failure page: every answer is
    /// 200, so they are counted apart from the requests served.
    failure_pages: u64,
    /// Count of newlines in the benchmark's stderr. Analog of TB's
    /// `replica log lines` (TB `devhub.zig:193`). Silent spikes here
    /// flag hot-path logging regressions — e.g., someone adds a
    /// `log.debug` inside the send loop and doesn't notice until the
    /// dashboard's log-line metric steps up. H.2 retrofit.
    log_lines: u64,
};

const sla_data = "framework_devhub_sla";

fn run_sla_benchmark(shell: *Shell) !SlaMetrics {
    log.info("SLA benchmark: starting ephemeral server...", .{});
    var port_buf: [6]u8 = undefined;
    const spawn_result = try shell.spawn_server_read_port(
        &port_buf,
        "zig-out/bin/server start --development --port=0 --data={data}",
        .{ .data = sla_data },
    );
    var server = spawn_result.child;
    const port = spawn_result.port;
    defer {
        if (server.stdin) |stdin| {
            stdin.close();
            server.stdin = null;
        }
        _ = posix.kill(server.id, posix.SIG.TERM) catch {};
        _ = server.wait() catch {};
        // Clean up the database files regardless of success.
        shell.cwd.deleteTree(sla_data) catch {};
    }

    log.info("SLA benchmark: server on port {s}, running load...", .{port});

    // Capture both streams: stdout carries the parsed metric lines,
    // stderr carries log output. The stderr newline count is our
    // `bench_log_lines` metric (analog of TB's `replica log lines`).
    const bench_captured = shell.exec_stdout_stderr(
        "zig-out/bin/benchmark --port={port} --connections=64 --requests=50000 " ++
            "--ops=create_product:80,list_products:20",
        .{ .port = port },
    ) catch |err| {
        log.err("SLA benchmark: `benchmark` failed: {s}", .{@errorName(err)});
        return error.SlaBenchmarkFailed;
    };
    const bench_stdout = bench_captured[0];
    const bench_stderr = bench_captured[1];
    const log_lines: u64 = @intCast(std.mem.count(u8, bench_stderr, "\n"));

    return .{
        .throughput = try get_measurement(bench_stdout, "benchmark_throughput", "req/s"),
        .p1 = try get_measurement(bench_stdout, "benchmark_latency_p1", "ms"),
        .p50 = try get_measurement(bench_stdout, "benchmark_latency_p50", "ms"),
        .p99 = try get_measurement(bench_stdout, "benchmark_latency_p99", "ms"),
        .p100 = try get_measurement(bench_stdout, "benchmark_latency_p100", "ms"),
        .errors = try get_measurement(bench_stdout, "benchmark_errors", "count"),
        .failure_pages = try get_measurement(bench_stdout, "benchmark_failure_pages", "count"),
        .log_lines = log_lines,
    };
}

// =============================================================
// Transplanted from TB (verbatim + URL swap) — `src/scripts/devhub.zig`
// =============================================================

/// Verbatim from TB lines 379–393 — parses `"<label> = <value> <unit>"`
/// out of bench stdout/stderr. DR-2 confirmed our bench output
/// matches this exact shape.
fn get_measurement(
    benchmark_stdout: []const u8,
    comptime label: []const u8,
    comptime unit: []const u8,
) !u64 {
    errdefer {
        std.log.err("can't extract '" ++ label ++ "' measurement", .{});
    }

    _, const rest = stdx.cut(benchmark_stdout, label ++ " = ") orelse
        return error.BadMeasurement;
    const value_string, _ = stdx.cut(rest, " " ++ unit) orelse return error.BadMeasurement;

    return try std.fmt.parseInt(u64, value_string, 10);
}

/// Verbatim from TB lines 395–436 — clone, fetch, reset, append,
/// commit, push with 32-retry on conflict. One surgical edit: clone
/// URL swapped for our devhubdb repo.
fn upload_run(shell: *Shell, batch: *const MetricBatch) !void {
    const token = try shell.env_get("DEVHUBDB_PAT");
    try shell.exec(
        \\git clone --single-branch --depth 1
        \\  https://oauth2:{token}@github.com/hireAlanAyala/kissly-devhubdb.git
        \\  devhubdb
    , .{
        .token = token,
    });

    try shell.pushd("./devhubdb");
    defer shell.popd();

    for (0..32) |_| {
        try shell.exec("git fetch origin main", .{});
        try shell.exec("git reset --hard origin/main", .{});

        {
            const file = try shell.cwd.openFile("./devhub/data.json", .{
                .mode = .write_only,
            });
            defer file.close();

            try file.seekFromEnd(0);
            try std.json.stringify(batch, .{}, file.writer());
            try file.writeAll("\n");
        }

        try shell.exec("git add ./devhub/data.json", .{});
        try shell.git_env_setup(.{ .use_hostname = false });
        try shell.exec("git commit -m 📈", .{});
        if (shell.exec("git push", .{})) {
            log.info("metrics uploaded", .{});
            break;
        } else |_| {
            log.info("conflict, retrying", .{});
        }
    } else {
        log.err("can't push new data to devhub", .{});
        return error.CanNotPush;
    }
}

/// Near-verbatim from TB lines 454–466. Two principled divergences:
///
/// 1. `env_get` → `env_get_option` so a missing `NYRKIO_TOKEN` returns
///    null (graceful skip) rather than propagating an error. TB's
///    call site catches and logs without aborting; end-to-end
///    behavior matches, but the intent (optional destination) is
///    visible at the call.
///
/// 2. Return type `!void` → `!bool` where `true = actually uploaded,
///    `false = skipped because unconfigured`. Enables the caller to
///    distinguish "Nyrkiö is off by design" from "Nyrkiö uploaded a
///    real datapoint" — load-bearing for the at-least-one-destination
///    check at the call site (returns `error.AllUploadsFailed`, not
///    a TIGER_STYLE `assert()`-style panic — CI needs a loud
///    non-zero exit, not a crashed process). TB doesn't need this
///    distinction
///    because their Nyrkiö is always configured; our secret isn't
///    set yet, so the no-op state is the current default.
///
/// Nyrkiö is a hosted change-point detection service: POSTing
/// `MetricBatch` arrays on every commit lets it flag the exact SHA
/// where a metric's distribution shifts. Until we register an
/// account and set `NYRKIO_TOKEN` in CI, this function is a no-op.
///
/// **No unit test.** TB doesn't unit-test `upload_nyrkio`; the skip
/// path (3 lines of trivial logic) is exercised on the first main
/// merge with `NYRKIO_TOKEN` unset, which is the current state. A
/// unit test would require either process-env manipulation (fragile)
/// or refactoring to accept the token as a parameter (TB divergence).
fn upload_nyrkio(shell: *Shell, batch: *const MetricBatch) !bool {
    const token = shell.env_get_option("NYRKIO_TOKEN") orelse {
        // log.debug not log.info: this fires on every build until
        // the secret lands. Surfacing it once in a reviewer's terminal
        // is useful, but per-run `info` output is noise until the
        // change-point destination is wired up.
        log.debug("NYRKIO_TOKEN not set; skipping Nyrkiö upload", .{});
        return false;
    };
    const url = "https://nyrkio.com/api/v0/result/devhub";
    const payload = try std.json.stringifyAlloc(
        shell.arena.allocator(),
        [_]*const MetricBatch{batch}, // Nyrkiö needs an _array_ of batches.
        .{},
    );
    _ = try shell.http_post(url, payload, .{
        .content_type = .json,
        .authorization = try shell.fmt("Bearer {s}", .{token}),
    });
    log.info("Nyrkiö metrics uploaded", .{});
    return true;
}

/// Verbatim from TB lines 438–452.
const Metric = struct {
    name: []const u8,
    unit: []const u8,
    value: u64,
};

const MetricBatch = struct {
    timestamp: u64,
    metrics: []const Metric,
    attributes: struct {
        git_repo: []const u8,
        branch: []const u8,
        git_commit: []const u8,
    },
};
