//! HTTP route-match primitive benchmark.
//!
//! **Port:** `cp` of TigerBeetle's `src/vsr/checksum_benchmark.zig`,
//! trimmed. Diff against TB's file is the audit trail.
//!
//! **Edits vs TB's original:**
//!
//!   - Import paths rewritten for our layout (principled).
//!   - Kernel: `checksum(blob)` → `route_table.find` over the project's
//!     routes, the function a request's route is found by (principled —
//!     our domain).
//!   - A sample is many passes, and the figure is one's (flaw fix): a
//!     pass takes a few hundred ns, and a sample of one was a few ticks
//!     of the clock and whatever the cache held. The same machine code
//!     was published as 210 and as 942 ns.
//!   - `cache_line_size` + arena + `alignedAlloc` + `prng.fill`
//!     removed (principled — the probes are a fixed set of paths).
//!   - `blob_size` + `KiB`/`MiB` removed (principled — fixed probe
//!     set).
//!   - Counter `u128` → `u64` (principled).
//!   - Report format per DR-2.
//!   - Pair-assertions added (flaw fix — TIGER_STYLE golden rule):
//!     positive every-probe-resolves-to-expected, negative
//!     unmatched-probe-returns-null. 404 path is DoS surface — if
//!     a path that should 404 is matching, that's a correctness
//!     regression, not performance.
//!   - `bench.assert_budget` call (flaw fix — documented in
//!     `framework/bench.zig`).
//!
//! **External commitment:** scanner → generated-table contract.
//! Matcher implementation is plastic; interface (method+path →
//! Operation) is locked by the scanner output.
//!
//! **Actionability:** if ns/pass rises >10%, check whether the
//! generated route table grew or `parse.match_route` changed. If the
//! *negative* pair-assertion fires, a path that should 404 is now
//! matching — DoS-surface regression, fix before shipping.
//!
//! **Budget:** `docs/internal/benchmark-budgets.md#route_match_benchmarkzig`
//! holds the 3-run calibration. Phase F regenerates on `ubuntu-22.04`.

const std = @import("std");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const tiger_web = @import("tiger_web.zig");

const stdx = @import("stdx");

const Bench = @import("framework/bench.zig");

const http = @import("framework/http.zig");
const route_table = @import("framework/route_table.zig");
const message = @import("project").message;
const gen = @import("app.zig");

const repetitions = 35;

/// How often a sample goes over the probes: some 0.3 ms of a release
/// build, thousands of the clock's ticks, and 0.2 s of `unit-test`.
const passes = 1000;

// Budget — see docs/internal/benchmark-budgets.md. Of one pass.
const budget_ns_smoke_max: stdx.Duration = .{ .ns = 25_000 };

const Probe = struct {
    method: http.Method,
    path: []const u8,
    expect: ?message.Operation, // null = expected unmatched
};

const id = "0123456789abcdef0123456789abcdef";

const probes = [_]Probe{
    .{ .method = .get, .path = "/products", .expect = .list_products },
    .{ .method = .get, .path = "/products/" ++ id, .expect = .get_product },
    .{
        .method = .post,
        .path = "/collections/" ++ id ++ "/products/p9",
        .expect = .add_collection_member,
    },
    .{ .method = .get, .path = "/definitely-not-a-route/extra", .expect = null },
    .{ .method = .get, .path = "/", .expect = .page_load_dashboard },
};

/// As the server asks it (`server.zig`, `app.zig`), of a path it did not
/// know when it was compiled.
fn route_find(method: http.Method, path: []const u8) ?message.Operation {
    @setEvalBranchQuota(100_000);
    const found = route_table.find(gen.routes, method, path) orelse return null;
    // By the index alone, as the server's switch: no copy of the table.
    return switch (found.index) {
        inline 0...gen.routes.len - 1 => |index| gen.routes[index].operation,
        else => unreachable,
    };
}

test "benchmark: route_match" {
    var bench: Bench = .init();
    defer bench.deinit();

    // Pair-assertion: every probe is for its operation, and the one that
    // is for none finds none.
    for (probes) |probe| {
        const found = route_find(probe.method, probe.path);
        if (found != probe.expect) {
            std.debug.panic("route_match: probe {s} {s} resolved to {?}, want {?}", .{
                @tagName(probe.method), probe.path, found, probe.expect,
            });
        }
    }

    var duration_samples: [repetitions]stdx.Duration = undefined;
    var match_counter_sum: u64 = 0;

    for (&duration_samples) |*duration| {
        bench.start();
        for (0..passes) |_| {
            var asked = probes;
            std.mem.doNotOptimizeAway(&asked);
            for (&asked) |*probe| {
                if (route_find(probe.method, probe.path)) |operation| {
                    match_counter_sum +%= @intFromEnum(operation);
                }
            }
        }
        duration.* = bench.stop();
        duration.ns /= passes;
    }

    const result = bench.estimate(&duration_samples);

    bench.report("match_sum {x:0>16}", .{match_counter_sum});
    bench.report("route_match = {d} ns", .{result.ns});
    bench.assert_budget(result, budget_ns_smoke_max, "route_match");
}
