//! `zig-out/bin/benchmark`: the load of our own measurements (the
//! devhub's SLA run, `src/scripts/perf.zig`), built with the shop, whose
//! requests it sends. A program of its own since 2026-12-28: it was a
//! command of every project's server, and worked with one project's.

const std = @import("std");
const stdx = @import("stdx");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");
const benchmark_driver = @import("benchmark_driver.zig");
const project = @import("project");

const log = std.log.scoped(.benchmark);

pub const panic = stdx.panic_bounded.panic;

pub const std_options: std.Options = .{ .log_level = .info };

pub fn main() void {
    stdx.panic_bounded.faults_install();

    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var args = std.process.args();
    const cli = stdx.flags(&args, benchmark_driver.BenchmarkArgs);
    benchmark_driver.run(project.benchmark_load, gpa.allocator(), cli) catch |err| {
        switch (err) {
            // Said by `run`.
            error.Refused => {},
            else => log.err("benchmark failed: {}", .{err}),
        }
        std.process.exit(1);
    };
}
