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
//! does not have (`check_before.zig`): then none is run. It plays each
//! (`check_run.zig`), in the order of their names, on a new database
//! with a handlers' process of its own, and says of each that failed
//! what did not hold (`check_failure.zig`); one that fails stops no
//! other. When all passed, it says which may prove less than they state
//! (`check_notes.zig`).
//!
//! The same tests and the same code give the same output: no time taken
//! is in it, and no path of the machine.
//!
//! Exit code: 0 when every test passed, 1 when one failed, 2 when a test
//! was refused or none could be run, or there is none.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const check_before = @import("check_before.zig");
const check_failure = @import("check_failure.zig");
const check_notes = @import("check_notes.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const failure_record = @import("framework/failure_record.zig");
const replay = @import("replay_command.zig");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const tiger_web = @import("tiger_web.zig");

pub const panic = stdx.panic_bounded.panic;

/// What the simulated server logs is not shown: a refused request or a
/// handler that throws may be what a test is about. Errors are.
pub const std_options: std.Options = .{ .log_level = .err };

const Arguments = struct {
    /// How the project's handlers are started, from its directory: the
    /// CLI gives the SDK's command, as it does to `replay`.
    handlers: []const u8,
    /// Where the runs' files are kept: emptied first.
    runs: []const u8,
    /// The tests to play follow; none, and all of the project's are.
    @"--": void,

    pub const help =
        \\Usage:
        \\  tiger-web-check --handlers=<command> --runs=<directory> [-- <test> ...]
        \\
        \\  Started by `tiger-web check`.
        \\
    ;
};

const Exit = enum(u8) { passed = 0, failed = 1, refused = 2 };

/// Where a project's written tests are, from its directory: the files
/// of it, and of no directory in it, that end in `.test`.
const tests_path = "tests";

/// The most tests of a project. They are listed and read before the
/// first is run; at a file of 2 KiB, 2 MiB. A larger project's are
/// refused, none run: a part run in silence would read as all of them.
const tests_max = 1_000;

/// The most handlers' processes started before their test is played:
/// each takes the tenths of a second of a Node start, on a core of its
/// own. More than the cores would start no sooner, and past 8 they are
/// ready sooner than the tests before them are played.
const processes_ahead_max = 8;

/// Before the command that starts the handlers: the same time zone and
/// language on every machine, so that a page with a date on it is the
/// same page. UTC, as `at` is.
const handlers_environment = "export TZ=UTC LC_ALL=en_US.UTF-8; ";

pub fn main() !u8 {
    stdx.panic_bounded.faults_install();
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer switch (gpa.deinit()) {
        .ok => {},
        .leak => @panic("memory leak"),
    };

    var args = try std.process.argsWithAllocator(gpa.allocator());
    defer args.deinit();

    if (record_command()) {
        const server = @import("main.zig");
        stdx.flags(&args, server.RecordCommand).run();
        return @intFromEnum(Exit.passed);
    }
    const arguments = stdx.flags(&args, Arguments);
    const exit = run(gpa.allocator(), &arguments, &args) catch |err| exit: {
        switch (err) {
            error.HandlersNeverReady => if (handlers_load_say(gpa.allocator(), &arguments)) {
                break :exit Exit.refused;
            },
            else => {},
        }
        std.io.getStdErr().writer().print("error: {s}\n", .{error_text(err)}) catch {};
        break :exit Exit.refused;
    };
    return @intFromEnum(exit);
}

/// `replay` and `failures`, of the record a failed test left: this is
/// the program that wrote it, and a project that was only checked has no
/// server yet (`cli.zig`, `server_forward`).
fn record_command() bool {
    var args = std.process.args();
    _ = args.next();
    const command = args.next() orelse return false;
    return std.mem.eql(u8, command, "replay") or std.mem.eql(u8, command, "failures");
}

/// Load the handlers once more, with what their process prints shown:
/// the error, at its line in the developer's file, as `dev` shows it.
/// False when this one loaded, or printed nothing we know of: then the
/// general words are said.
fn handlers_load_say(allocator: std.mem.Allocator, arguments: *const Arguments) bool {
    const command = std.mem.concat(allocator, u8, &.{
        handlers_environment, arguments.handlers,
    }) catch return false;
    defer allocator.free(command);

    var deadline = replay.Deadline.start(replay.all_call_timeout_ms) catch return false;
    var process = replay.HandlersProcess.start(allocator, command, .shown) catch return false;
    const ended = if (process.frame_receive(&deadline)) |received| switch (received) {
        .ended => true,
        .frame, .late => false,
    } else |_| false;
    const term = process.end() catch return false;
    // Its own exit code for what could not be loaded.
    return ended and term == .Exited and term.Exited == 2;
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
        else => @errorName(err),
    };
}

/// Plays the tests `names` gives, or all of the project's when it gives
/// none. A test that is refused is said, and does not hold up the others.
fn run(
    allocator: std.mem.Allocator,
    arguments: *const Arguments,
    names: *std.process.ArgIterator,
) !Exit {
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const paths = try tests_named(arena, names) orelse return .refused;
    if (paths.len == 0) {
        try std.io.getStdErr().writer().writeAll("nothing checked: the project has no tests. " ++
            "Write tests/home.test, three lines: `test: the home page opens`, `ann GET /`, " ++
            "`    -> <the action's name> ok`\n");
        return .refused;
    }
    const files = try tests_read(arena, paths);
    const refused: u32 = @intCast(paths.len - files.len);
    if (files.len == 0) {
        try std.io.getStdOut().writer().print("{d} of {d} {s} refused, nothing run\n", .{
            refused, paths.len, tests_word(paths.len),
        });
        return .refused;
    }

    try std.fs.cwd().deleteTree(arguments.runs);
    try std.fs.cwd().makePath(arguments.runs);
    var suite: Suite = .{
        .allocator = allocator,
        .runs = arguments.runs,
        .handlers = try std.mem.concat(arena, u8, &.{ handlers_environment, arguments.handlers }),
        .notes = .{ .arena = arena },
        .ahead = .{ .tests_left = @intCast(files.len) },
        // Megabytes: too large for the stack.
        .sim = try arena.create(check_run.Simulation),
        .frames = try arena.create([failure_record.frames_size]u8),
    };
    defer suite.ahead.deinit();

    for (files) |*file| try suite.notes.file_add(file);
    for (files) |*file| try suite.play(file);
    assert(suite.passed + suite.failed == files.len);
    var stdout = std.io.bufferedWriter(std.io.getStdOut().writer());
    if (refused > 0) {
        // The refusals are above, on standard error.
        try stdout.writer().print("{d} of {d} {s} refused, ", .{
            refused, paths.len, tests_word(paths.len),
        });
        if (suite.failed > 0) try stdout.writer().print("{d} failed, ", .{suite.failed});
        try stdout.writer().print("{d} passed\n", .{suite.passed});
    } else if (suite.failed > 0) {
        try stdout.writer().print("{d} of {d} {s} failed\n", .{
            suite.failed, files.len, tests_word(files.len),
        });
    } else {
        try suite.notes.write(stdout.writer(), files);
        try stdout.writer().print("{d} {s} passed, {d} {s}\n", .{
            files.len,   tests_word(files.len),
            suite.steps, build_diagnostic.plural(suite.steps, "step", "steps"),
        });
    }
    try stdout.flush();
    if (refused > 0) return .refused;
    return if (suite.failed == 0) .passed else .failed;
}

fn tests_word(count: usize) []const u8 {
    return build_diagnostic.plural(@intCast(count), "test", "tests");
}

/// The tests of one command, played one after the other.
const Suite = struct {
    allocator: std.mem.Allocator,
    runs: []const u8,
    handlers: []const u8,
    notes: check_notes.Notes,
    ahead: Ahead,
    sim: *check_run.Simulation,
    frames: *[failure_record.frames_size]u8,
    passed: u32 = 0,
    failed: u32 = 0,
    steps: u32 = 0,

    fn play(suite: *Suite, file: *const check_notes.File) !void {
        // What a test takes is let go after it.
        var arena_instance = std.heap.ArenaAllocator.init(suite.allocator);
        defer arena_instance.deinit();

        const arena = arena_instance.allocator();
        const name = std.fs.path.stem(file.path);
        const db = try std.fmt.allocPrintZ(arena, "{s}/{s}.db", .{ suite.runs, name });
        const result = try check_run.run(arena, &.{
            .allocator = suite.allocator,
            .db = db,
            .handlers = suite.handlers,
            .handlers_started = try suite.ahead.take(suite.allocator, suite.handlers),
            .sim = suite.sim,
            .frames = suite.frames,
        }, &file.written);
        if (result.failure) |*failure| {
            suite.failed += 1;
            // Its files stay, for `replay` and `failures`.
            return failure_write(arena, file, db, &result, failure);
        }
        suite.passed += 1;
        suite.steps += @intCast(result.steps.len);
        try suite.notes.test_passed(arena, file, result.steps);
        for ([_][]const u8{ "", "-wal", "-shm", ".wal", ".failures" }) |suffix| {
            const path = try std.mem.concat(arena, u8, &.{ db, suffix });
            std.fs.cwd().deleteFile(path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
    }
};

fn failure_write(
    arena: std.mem.Allocator,
    file: *const check_notes.File,
    db: []const u8,
    result: *const check_run.Result,
    failure: *const check_failure.Failure,
) !void {
    const log_path = try std.mem.concat(arena, u8, &.{ db, ".wal" });
    const log_size = result.steps[result.steps.len - 1].log_end;
    // To where the last step left it: a server that stops writes what
    // its workers came to.
    const log = try arena.alloc(u8, log_size);
    const log_file = try std.fs.cwd().openFile(log_path, .{});
    defer log_file.close();

    if (try log_file.readAll(log) != log_size) return error.LogCutShort;
    // Written at once: seen as its test ends, whatever comes after.
    var stdout = std.io.bufferedWriter(std.io.getStdOut().writer());
    try check_failure.write(stdout.writer(), &.{
        .file = .{ .path = file.path, .content = file.content },
        .written = &file.written,
        .steps = result.steps,
        .log_start = result.log_start,
        .log = log,
        .db = db,
    }, failure);
    try stdout.flush();
}

/// The handlers' processes started before they are needed: a test is
/// given one that has loaded the project, and no test waits for the one
/// of the test before it.
const Ahead = struct {
    /// The tests with no process yet.
    tests_left: u32,
    /// A ring: the oldest is the next taken.
    processes: [processes_ahead_max]replay.HandlersProcess = undefined,
    first: u32 = 0,
    count: u32 = 0,

    fn take(ahead: *Ahead, allocator: std.mem.Allocator, handlers: []const u8) !replay
        .HandlersProcess {
        const cores: u32 = @intCast(@min(std.Thread.getCpuCount() catch 1, processes_ahead_max));
        // One more than are kept: the one this test takes.
        while (ahead.count < cores and ahead.tests_left > 0) {
            const place = (ahead.first + ahead.count) % processes_ahead_max;
            ahead.processes[place] =
                try replay.HandlersProcess.start(allocator, handlers, .held_back);
            ahead.count += 1;
            ahead.tests_left -= 1;
        }
        assert(ahead.count > 0);
        const process = ahead.processes[ahead.first];
        ahead.first = (ahead.first + 1) % processes_ahead_max;
        ahead.count -= 1;
        return process;
    }

    /// Those no test took: the run stopped before it.
    fn deinit(ahead: *Ahead) void {
        while (ahead.count > 0) : (ahead.count -= 1) {
            _ = ahead.processes[ahead.first].end() catch {};
            ahead.first = (ahead.first + 1) % processes_ahead_max;
        }
    }
};

/// The tests to play: the ones `names` gives, in that order, each once;
/// or all of the project's. Null when one that is named cannot be played,
/// which is said: a part played in silence would read as all of it.
fn tests_named(arena: std.mem.Allocator, names: *std.process.ArgIterator) !?[]const []const u8 {
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    const stderr = std.io.getStdErr().writer();
    next: while (names.next()) |name| {
        // `./tests/a.test` is `tests/a.test`: what a failure says.
        const path = try std.fs.path.resolve(arena, &.{name});
        for (paths.items) |other| {
            if (std.mem.eql(u8, other, path)) continue :next;
            // The files of a run are named by its test.
            if (!std.mem.eql(u8, std.fs.path.stem(other), std.fs.path.stem(path))) continue;
            try stderr.print("error: {s} and {s} have one name: play them one after the " ++
                "other\n", .{ other, path });
            return null;
        }
        const stat = std.fs.cwd().statFile(path) catch |err| {
            try stderr.print("error: {s}: {s}\n", .{ path, switch (err) {
                error.FileNotFound => "there is no such test here",
                else => @errorName(err),
            } });
            return null;
        };
        if (stat.kind == .directory) {
            try stderr.print("error: {s} is a folder, not a test\n", .{path});
            return null;
        }
        if (paths.items.len == tests_max) return error.TestsTooMany;
        try paths.append(arena, path);
    }
    if (paths.items.len > 0) return paths.items;
    try tests_left_out_say(arena, stderr);
    return try tests_list(arena);
}

/// The most files that are named as left out, and the most entries of
/// `tests/` that are looked at for them.
const left_out_said_max = 5;
const left_out_entries_max = 10_000;

/// What is under tests/ and looks like a test, and is not played: said on
/// standard error, as a person who wrote one thinks that it is.
fn tests_left_out_say(arena: std.mem.Allocator, stderr: anytype) !void {
    var dir = std.fs.cwd().openDir(tests_path, .{ .iterate = true }) catch return;
    defer dir.close();

    var walker = try dir.walk(arena);
    defer walker.deinit();

    var functions: std.ArrayListUnmanaged([]const u8) = .empty;
    var elsewhere: std.ArrayListUnmanaged([]const u8) = .empty;
    for (0..left_out_entries_max) |_| {
        const entry = walker.next() catch return orelse break;
        if (entry.kind == .directory) continue;
        const path = try std.fs.path.join(arena, &.{ tests_path, entry.path });
        const name = std.fs.path.basename(entry.path);
        const written = std.mem.endsWith(u8, name, ".test");
        if (std.mem.indexOf(u8, name, ".test.") != null) {
            try functions.append(arena, path);
        } else if (written and std.mem.indexOfScalar(u8, entry.path, '/') != null) {
            try elsewhere.append(arena, path);
        }
    }
    try left_out_write(stderr, functions.items, "`check` plays files that end in .test; a test " ++
        "of the project's functions is node's to run: `node --import tsx --test " ++
        "\"tests/*.test.ts\"`");
    try left_out_write(stderr, elsewhere.items, "`check` plays the files of tests/ itself, not " ++
        "of a folder in it; name one to play it");
}

fn left_out_write(stderr: anytype, paths: [][]const u8, why: []const u8) !void {
    if (paths.len == 0) return;
    std.mem.sort([]const u8, paths, {}, path_before);
    try stderr.writeAll("note: not played: ");
    for (paths[0..@min(paths.len, left_out_said_max)], 0..) |path, index| {
        try stderr.print("{s}{s}", .{ if (index == 0) "" else ", ", path });
    }
    if (paths.len > left_out_said_max) {
        try stderr.print(" and {d} more", .{paths.len - left_out_said_max});
    }
    try stderr.print("\n  = {s}\n", .{why});
}

fn path_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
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
    std.mem.sort([]const u8, paths.items, {}, path_before);
    return paths.items;
}

/// Read every test and check it against the project. Those that are not
/// refused, in their order; each that is, is said on standard error.
fn tests_read(arena: std.mem.Allocator, paths: []const []const u8) ![]const check_notes.File {
    assert(paths.len > 0);
    assert(paths.len <= tests_max);
    // The project's tables, and no row.
    var storage = try App.Storage.init(":memory:");
    defer storage.deinit();

    var files: std.ArrayListUnmanaged(check_notes.File) = .empty;
    var stderr = std.io.bufferedWriter(std.io.getStdErr().writer());
    for (paths) |path| {
        const content = try file_read(arena, path);
        var refusals: check_refusal.Refusals = .{};
        if (try check_steps.parse(arena, content, &refusals)) |written| {
            try check_before.BeforeType(App).check(arena, storage.db, &written, &refusals);
            if (refusals.total == 0) {
                const file: check_notes.File =
                    .{ .path = path, .content = content, .written = written };
                try files.append(arena, file);
                continue;
            }
        }
        assert(refusals.total > 0);
        try refusals.write(stderr.writer(), .{ .path = path, .content = content });
    }
    try stderr.flush();
    return files.items;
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
