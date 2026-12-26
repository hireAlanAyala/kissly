//! `tiger-web check`'s own program: a project's server simulated in one
//! process, with the project's real handlers behind it and a real
//! database (`sim_project.zig`). The CLI builds it for the project
//! (`cli.zig`, `cmd_check`) and becomes it.
//!
//! A program of its own, not a command of the project's server: the
//! server that ships holds no simulated clock, network or client, and is
//! the same bytes with this file or without it. The two are compiled
//! from the same source and the same project file, so what is simulated
//! is the server that ships.
//!
//! It starts the simulated server on a new database and opens every page
//! whose path names nothing (`GET /products`, not `GET /products/:id`).
//!
//! Exit code: 0 when every page was answered, 1 when one was not, 2 when
//! nothing could be tried.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const failure_page = @import("framework/failure_page.zig");
const panic_bounded = @import("framework/panic.zig");
const sim_io = @import("sim_io.zig");
const sim_project = @import("sim_project.zig");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const tiger_web = @import("tiger_web.zig");

pub const panic = panic_bounded.panic;

/// What the simulated server logs is not shown: a refused request or a
/// handler that throws may be what a test is about. Errors are.
pub const std_options: std.Options = .{ .log_level = .err };

const Arguments = struct {
    /// How the project's handlers are started, from its directory: the
    /// CLI gives the SDK's command, as it does to `replay`.
    handlers: []const u8,
    /// Where the runs' files are kept: emptied first.
    runs: []const u8,

    pub const help =
        \\Usage:
        \\  tiger-web-check --handlers=<command> --runs=<directory>
        \\
        \\  Started by `tiger-web check`.
        \\
    ;
};

const Exit = enum(u8) { passed = 0, failed = 1, refused = 2 };

/// When every run begins: 2026-01-01 00:00:00 UTC. A fixed time, so that
/// a run is the same tomorrow.
const start_ms: i64 = 1_767_225_600 * std.time.ms_per_s;

/// The slots of a run's failure record, which keeps every CALL, for
/// `replay`. The file is sparse: a slot costs the disk what is in it.
const record_slots = 4_096;

const Simulation = sim_project.SimulationType(Driver);

/// What `check` gives the simulation: a clock that stands still, no cron
/// and no worker's end.
const Driver = struct {
    pub fn tick_give(_: *Driver, sim: *Simulation) void {
        assert(sim.clock.now_ms >= start_ms);
    }

    /// None is due: a server makes every cron due as it starts, and
    /// counts its interval in ticks, which pass as it works, while the
    /// time stands still here.
    pub fn crons_give(_: *Driver, sim: *Simulation) void {
        for (sim.crons()) |*entry| {
            assert(entry.state != .running);
            entry.state = .waiting;
            entry.late_ticks = 0;
            entry.wait_ticks = entry.interval_ticks;
        }
    }

    pub fn answer_given(_: *Driver, answer: []u8) void {
        assert(answer.len > 0);
    }

    pub fn run_end(_: *Driver, _: *const Simulation, _: usize) !?sim_project.RunEnd {
        return null;
    }
};

pub fn main() !u8 {
    panic_bounded.faults_install();
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer switch (gpa.deinit()) {
        .ok => {},
        .leak => @panic("memory leak"),
    };

    var args = try std.process.argsWithAllocator(gpa.allocator());
    defer args.deinit();

    const arguments = stdx.flags(&args, Arguments);
    const exit = run(gpa.allocator(), &arguments) catch |err| exit: {
        std.io.getStdErr().writer().print("error: {s}\n", .{error_text(err)}) catch {};
        break :exit Exit.refused;
    };
    return @intFromEnum(exit);
}

/// What stopped the program, in a developer's words where one can act.
fn error_text(err: anyerror) []const u8 {
    return switch (err) {
        error.HandlersNeverReady => "the handlers' process ended or said nothing: a handler " ++
            "file throws as it is loaded, or the SDK is not installed (npm install). " ++
            "`tiger-web dev` shows what it prints",
        error.HandlersNeverAnswered => "a handler gave no answer in 30 seconds, or its " ++
            "process ended",
        else => @errorName(err),
    };
}

fn run(allocator: std.mem.Allocator, arguments: *const Arguments) !Exit {
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const stdout = std.io.getStdOut().writer();
    try std.fs.cwd().deleteTree(arguments.runs);
    try std.fs.cwd().makePath(arguments.runs);
    const db = try std.fmt.allocPrintZ(arena, "{s}/pages.db", .{arguments.runs});

    var driver: Driver = .{};
    // Megabytes: too large for the stack.
    const sim = try arena.create(Simulation);
    sim.init(allocator, arena, &driver, db, start_ms, .{
        .lineage = 1,
        .secret_key = sim_io.test_key,
        .record_slots = record_slots,
        .handlers = arguments.handlers,
    });
    defer sim.stop();

    try sim.start();
    try sim.settle();

    var pages: u32 = 0;
    var failed: u32 = 0;
    for (App.routes) |route| {
        const names_nothing = std.mem.indexOfScalar(u8, route.pattern, ':') == null;
        if (route.method != .get or !names_nothing) continue;
        const request = try std.fmt.allocPrint(arena, "GET {s} HTTP/1.1\r\n" ++
            "Host: check\r\nConnection: close\r\n\r\n", .{route.pattern});
        const response = try sim.request_run(request);
        try sim.settle();
        pages += 1;
        const outcome = failure_page.outcome_of(response.bytes) orelse continue;
        failed += 1;
        try stdout.print("GET {s} ({s}): {s}\n", .{
            route.pattern,
            @tagName(route.operation),
            @tagName(outcome),
        });
    }
    try stdout.print("{d} pages opened, {d} failed\n", .{ pages, failed });
    return if (failed == 0) .passed else .failed;
}
