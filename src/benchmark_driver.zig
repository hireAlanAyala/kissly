//! `benchmark` (`benchmark_main.zig`): the SLA-tier load generator's
//! command. Ours, and in no program that is handed out: its requests are
//! the shop's, which no other project has.
//!
//! Thin orchestrator. CLI arg validation + dispatch to
//! `benchmark_load.zig`. Kept separate from `benchmark_load.zig` so
//! the loader is reusable by future sim/replay callers without the
//! stdout-driver boilerplate.
//!
//! **Port source:** shape from TigerBeetle
//! `src/tigerbeetle/benchmark_driver.zig`. TB's driver spawns a
//! `tigerbeetle` child process, hands VSR `io`/`time` refs to
//! `benchmark_load.command_benchmark`. Our driver is much simpler —
//! the server is an already-running HTTP process we connect to by
//! port. No child process, no VSR.

const std = @import("std");
const assert = std.debug.assert;

const admin = @import("dte/admin.zig");
const command_error = @import("command_error.zig");

/// Closed-loop HTTP load test. Drives N persistent TCP connections
/// against a running server, issues `--requests` total operations
/// across them according to `--ops` weights, and prints per-metric
/// throughput + latency percentiles.
///
/// Output shape matches TB's `get_measurement` parser
/// (`docs/internal/decision-benchmark-tracking.md` DR-2):
///   `label = value unit`. Fed into `scripts/devhub.zig` when invoked
/// from CI on main.
///
/// **No warmup.** The initial `--warmup-seconds` flag was stripped
/// after Phase D.5 measured zero p50 delta on a cold DB (plan
/// speculated ≥20% reduction; actual 0%). Our system hits steady
/// state within the first few requests — SQLite prepared-statement
/// cache and TCP handshake complete too fast for warmup to shift the
/// histogram. Per TIGER_STYLE "don't design for hypothetical future
/// requirements": if a future workload reveals the need, add it back
/// then with observed data.
pub const BenchmarkArgs = struct {
    pub const help =
        \\benchmark: load a server with the shop's requests, and say its throughput
        \\and latencies. Ours: the requests are of examples/ecommerce-zig, and no other
        \\project has them.
        \\
        \\It writes, so it loads only a server started with --development:
        \\  zig-out/bin/server start --development --data=<a new folder>
        \\  zig-out/bin/benchmark --ops=create_product:80,list_products:20
        \\
        \\  --ops=<mix>          The actions and their weights. Always given
        \\  --port=<n>           The port of the server to load (3000)
        \\  --connections=<n>    Connections held open (128)
        \\  --requests=<n>       Requests sent in all (100000)
        \\
    ;

    port: u16 = 3000,
    connections: u16 = 128,
    requests: u32 = 100_000,
    /// Operation-weight mix, e.g. `create_product:80,list_products:20`.
    /// Weights are relative; PRNG-driven selection per request so
    /// replay under the same seed is deterministic. Always given: a mix
    /// that writes is not begun by a command that did not say so.
    ops: []const u8,
};

/// `load`: the project's own, which sends its requests (the shop's
/// `benchmark_load.zig`; `benchmark_main.zig` gives it).
pub fn run(comptime load: type, gpa: std.mem.Allocator, cli: BenchmarkArgs) !void {
    assert(cli.port > 0);
    assert(cli.connections > 0);
    assert(cli.requests > 0);

    if (!data_thrown_away(cli.port)) return error.Refused;
    try load.run(gpa, cli);
}

/// Whether the server on `port` said that its data is there to be thrown
/// away. A load writes rows by the thousand, and into a site's own data
/// they would stay: said on standard error, and nothing is sent.
fn data_thrown_away(port: u16) bool {
    const stderr = std.io.getStdErr().writer();
    const help = "  = help: start one on a new folder, `kissly start --development " ++
        "--data=<folder> --port={d}`, and delete the folder after\n";
    if (port == 0) {
        command_error.write(stderr, .argument_value, "--port is the port of a server that " ++
            "runs, and 0 is none\n" ++
            "  = help: give the port that `kissly start` said\n", .{}) catch {};
        return false;
    }
    var answer_buffer: [64]u8 = undefined;
    const answer = admin.request(port, admin.data_kind_line, &answer_buffer, 5) catch |err| {
        command_error.write(stderr, .server_unreachable, "no server on port {d} could be " ++
            "asked what its data is, so nothing was sent\n" ++
            "  = cause: {s}\n" ++ help, .{ port, @errorName(err), port }) catch {};
        return false;
    };
    const kind = std.meta.stringToEnum(admin.DataKind, answer) orelse .kept;
    if (kind == .development) return true;
    command_error.write(stderr, .server_not_development, "the server on port {d} was not " ++
        "started with --development, so nothing was sent\n" ++
        "  = why: a load writes rows into its database, and they stay\n" ++ help, .{
        port, port,
    }) catch {};
    return false;
}
