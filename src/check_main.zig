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
//! It reads the project's written tests (`tests/*.test`,
//! `check_steps.zig`) and refuses those that ask for what the project
//! does not have (`check_before.zig`). Then it starts the simulated
//! server on a new database and opens every page whose path names
//! nothing (`GET /products`, not `GET /products/:id`). It does not play
//! the tests' steps: `docs/plans/action-tests.md`, "Order".
//!
//! Exit code: 0 when every page was answered, 1 when one was not, 2 when
//! a test was refused or nothing could be tried.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const check_before = @import("check_before.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");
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

/// When every run begins, unless its test says another time. A fixed
/// time, so that a run is the same tomorrow.
const start_us: i64 = @as(i64, check_steps.start_minutes) * std.time.us_per_min;

/// Where a project's written tests are, from its directory: the files
/// of it, and of no directory in it, that end in `.test`.
const tests_path = "tests";

/// The most tests of a project. They are listed and read before the
/// first is run; at a file of 2 KiB, 2 MiB. A larger project's are
/// refused, none run: a part run in silence would read as all of them.
const tests_max = 1_000;

/// The slots of a run's failure record, which keeps every CALL, for
/// `replay`. The file is sparse: a slot costs the disk what is in it.
const record_slots = 4_096;

const Simulation = sim_project.SimulationType(Driver);

/// What `check` gives the simulation: a clock that stands still, no cron
/// and no worker's end.
const Driver = struct {
    pub fn tick_give(_: *Driver, sim: *Simulation) void {
        assert(sim.clock.now_us >= start_us);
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
        error.TestsTooMany => std.fmt.comptimePrint(
            "tests/ holds more than {d} tests",
            .{tests_max},
        ),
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
    const paths = try tests_list(arena);
    if (paths.len > 0) {
        const refused = try tests_check(arena, paths);
        if (refused > 0) {
            const stderr = std.io.getStdErr().writer();
            try stderr.print("{d} of {d} tests refused, nothing run\n", .{ refused, paths.len });
            return .refused;
        }
        try stdout.print("{d} tests read, 0 refused\n", .{paths.len});
    }

    try std.fs.cwd().deleteTree(arguments.runs);
    try std.fs.cwd().makePath(arguments.runs);
    const db = try std.fmt.allocPrintZ(arena, "{s}/pages.db", .{arguments.runs});

    var driver: Driver = .{};
    // Megabytes: too large for the stack.
    const sim = try arena.create(Simulation);
    sim.init(allocator, arena, &driver, db, start_us, .{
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

/// The project's written tests, by path, in the order of their names:
/// the directory's own order is another on another machine.
fn tests_list(arena: std.mem.Allocator) ![]const []const u8 {
    var dir = std.fs.cwd().openDir(tests_path, .{ .iterate = true }) catch |err| switch (err) {
        // A project with no written test.
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close();

    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind == .directory) continue;
        if (!std.mem.endsWith(u8, entry.name, ".test")) continue;
        if (paths.items.len == tests_max) return error.TestsTooMany;
        try paths.append(arena, try std.fs.path.join(arena, &.{ tests_path, entry.name }));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return paths.items;
}

/// Read every test and check it against the project: how many were
/// refused, each said on standard error.
fn tests_check(arena: std.mem.Allocator, paths: []const []const u8) !u32 {
    assert(paths.len > 0);
    assert(paths.len <= tests_max);
    // The project's tables, and no row.
    var storage = try App.Storage.init(":memory:");
    defer storage.deinit();

    var stderr = std.io.bufferedWriter(std.io.getStdErr().writer());
    var refused: u32 = 0;
    for (paths) |path| {
        const content = try file_read(arena, path);
        var refusals: check_refusal.Refusals = .{};
        if (try check_steps.parse(arena, content, &refusals)) |written| {
            try check_before.BeforeType(App).check(arena, storage.db, &written, &refusals);
        }
        if (refusals.total == 0) continue;
        refused += 1;
        try refusals.write(stderr.writer(), .{ .path = path, .content = content });
    }
    try stderr.flush();
    return refused;
}

/// A test's file, or as much of a longer one as shows that it is: the
/// parser refuses it, by its size.
fn file_read(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const size = @min((try file.stat()).size, check_steps.file_size_max + 1);
    const content = try arena.alloc(u8, size);
    return content[0..try file.readAll(content)];
}
