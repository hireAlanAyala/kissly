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
//! `check_steps.zig`) and the lists of steps they play (`tests/*.steps`,
//! `check_lists.zig`), and refuses those that ask for what the project
//! does not have (`check_before.zig`): then none is run. It plays each
//! (`check_run.zig`), in the order of their names, on a new database
//! with a handlers' process of its own, and says of each that failed
//! what did not hold (`check_failure.zig`); one that fails stops no
//! other. When all passed, it says which may prove less than they state
//! (`check_notes.zig`).
//!
//! When every test of the project was played and passed, it writes the
//! list an auditor reads, `audit.txt` (`check_audit_list.zig`): the
//! project's rules and what tested each, who writes each column, and the
//! steps the rows took. The list is committed with the project. A step it
//! does not have yet, or what it says was reached and no test reaches now,
//! fails the run until a person has accepted the new one.
//!
//! Then it sends requests of its own (`check_random.zig`), and says what
//! went wrong and what was never reached.
//!
//! The same tests and the same code give the same output: no time taken
//! is in it, and no path of the machine.
//!
//! Exit code: 0 when every test passed, 1 when one failed, the list waits
//! for a person or a request of its own found a mistake, 2 when a test was
//! refused or none could be run, or there is none.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const audit_facts = @import("audit_facts.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const check_again = @import("check_again.zig");
const check_audit = @import("check_audit.zig");
const check_audit_list = @import("check_audit_list.zig");
const check_before = @import("check_before.zig");
const check_lists = @import("check_lists.zig");
const check_notes = @import("check_notes.zig");
const check_play = @import("check_play.zig");
const check_random = @import("check_random.zig");
const check_random_inputs = @import("check_random_inputs.zig");
const check_refusal = @import("check_refusal.zig");
const check_pages = @import("check_pages.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const data_folder = @import("data_folder.zig");
const failure_record = @import("framework/failure_record.zig");
const checksum = @import("framework/checksum.zig").checksum;
const replay = @import("replay_command.zig");

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const tiger_web = @import("tiger_web.zig");

pub const panic = stdx.panic_bounded.panic;

/// What the simulated server logs is not shown: a refused request or a
/// handler that throws may be what a test is about. Errors are.
pub const std_options: std.Options = .{ .log_level = .err, .logFn = log_shown };

/// A copy that makes random runs logs nothing: `check_random.lane_process`.
fn log_shown(
    comptime level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (check_random.lane_process) return;
    std.log.defaultLog(level, scope, format, args);
}

const Arguments = struct {
    /// How the project's handlers are started, from its directory: the
    /// CLI gives the SDK's command, as it does to `replay`.
    handlers: []const u8,
    /// Where the runs' files are kept: emptied first.
    runs: []const u8,
    /// What the build read of the project (`audit_facts.zig`).
    facts: []const u8,
    /// How the process of the pages is started, for the tests that open
    /// one (`check_pages.zig`): the CLI gives it when a test does.
    pages: ?[]const u8 = null,
    /// The tests to play follow; none, and all of the project's are.
    @"--": void,

    pub const help =
        \\Usage:
        \\  tiger-web-check --handlers=<command> --runs=<directory> --facts=<file>
        \\      [--pages=<command>] [-- <test> ...]
        \\
        \\  Started by `tiger-web check`.
        \\
    ;
};

const Exit = enum(u8) { passed = 0, failed = 1, refused = 2 };

/// Where a project's written tests are, from its directory: the files
/// of it, and of no directory in it, that end in `.test`.
const tests_path = "tests";

/// Before the command that starts the handlers: the same time zone and
/// language on every machine, so that a page with a date on it is the
/// same page. UTC, as `at` is.
const handlers_environment = "export TZ=UTC LC_ALL=en_US.UTF-8; ";

/// The list an auditor reads, beside the project's `schema.sql` and
/// committed as it is. The new one, when it waits for a person, is beside
/// what a failed test left, and is accepted by putting it in its place.
const audit_path = "audit.txt";
const audit_waiting_path = "tigerweb/check/" ++ audit_path;
const audit_accept_command = "mv " ++ audit_waiting_path ++ " " ++ audit_path;

/// The most bytes read of `audit.txt`. What it bounds: the memory of the
/// comparison. Why this number: the largest application met has 40 KiB of
/// it, and this is hundreds of times that. A larger one is refused, with
/// its name.
const audit_size_max = 16 * 1024 * 1024;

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
        error.RandomRunsEnded => "a process that sent random requests ended before it said what " ++
            "it found; how it ended is said above. Killed (signal 9), the machine is out of " ++
            "memory: run `check` again. Anything else is Kissly's mistake, and not yours",
        error.FoundTestRefused => "a test made of a random run was refused: that is Kissly's " ++
            "mistake, and not yours",
        error.TestsTooMany => std.fmt.comptimePrint(
            "tests/ holds more than {d} tests",
            .{check_steps.tests_max},
        ),
        error.ListsTooMany => std.fmt.comptimePrint(
            "tests/ holds more than {d} lists of steps, files that end in .steps",
            .{check_steps.lists_max},
        ),
        error.LogNotReplayed, error.LogCutShort, error.RowsAlike, error.TableNotRead => "a " ++
            "test's log, replayed, does not give the test's database, so " ++ audit_path ++
            " was not written. This is a fault of tiger-web, not of the project",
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
    const named = try tests_named(arena, names) orelse return .refused;
    const paths = named.paths;
    if (paths.len == 0) {
        try std.io.getStdErr().writer().writeAll("nothing checked: the project has no tests. " ++
            "Write tests/home.test, three lines: `test: the home page opens`, `ann GET /`, " ++
            "`    -> <the action's name> ok`\n");
        return .refused;
    }
    const read = try tests_read(arena, &named);
    const files = read.files;
    const refused: u32 = @intCast(paths.len - files.len);
    if (files.len == 0) {
        try std.io.getStdOut().writer().print("{d} of {d} {s} refused, nothing run\n", .{
            refused, paths.len, tests_word(paths.len),
        });
        return .refused;
    }

    try std.fs.cwd().deleteTree(arguments.runs);
    try std.fs.cwd().makePath(arguments.runs);
    const facts = try audit_facts.read(arena, arguments.facts);
    // Whose asserts are not a test's.
    const handlers_unseen = try std.mem.concat(arena, u8, &.{
        handlers_environment, arguments.handlers,
    });
    var suite: Suite = .{
        .allocator = allocator,
        .runs = arguments.runs,
        .handlers = try handlers_seen(arena, arguments),
        .audit = try check_audit.Audit.init(arena, &facts),
        .notes = .{ .arena = arena },
        .again = .{
            .allocator = allocator,
            .handlers = handlers_unseen,
        },
        .inputs = .{ .arena = arena },
        .lists = read.lists,
        .ahead = .{ .tests_left = @intCast(files.len) },
        // Megabytes: too large for the stack.
        .sim = try arena.create(check_run.Simulation),
        .frames = try arena.create([failure_record.frames_size]u8),
        .pages = if (arguments.pages) |command| .{
            .allocator = allocator,
            .command = try std.mem.concat(arena, u8, &.{ handlers_environment, command }),
        } else null,
    };
    defer if (suite.pages) |*pages| pages.end();
    defer suite.ahead.deinit();
    defer suite.again.deinit();

    // It loads the project while the first test is played.
    try suite.again.restart();
    for (files) |*file| try suite.notes.file_add(file);
    for (files) |*file| try suite.play(file);
    try count_write(&suite, &read, refused);
    if (refused > 0 or read.lists_refused) return .refused;
    if (suite.failed > 0) return .failed;
    // Of some of the tests it would say of the others' rules that nothing
    // tests them.
    if (!named.all) return .passed;
    try suite.audit.finish();
    const accepted = try audit_keep(arena, &facts, &suite.audit.seen);
    const right = try suite.random_check(arena, &facts, files);
    return if (accepted and right) .passed else .failed;
}

/// The handlers' command for the tests, which says which asserts held.
fn handlers_seen(arena: std.mem.Allocator, arguments: *const Arguments) ![]const u8 {
    assert(arguments.runs.len > 0);
    assert(arguments.handlers.len > 0);
    return try std.mem.concat(arena, u8, &.{
        handlers_environment,
        // Of its own for each process: the shell becomes it.
        "export TIGERWEB_ASSERTS_SEEN=",
        arguments.runs,
        "/" ++ check_audit.asserts_seen_prefix ++ "$$; ",
        arguments.handlers,
    });
}

/// How many passed; and when all did, the notes on what may prove
/// nothing.
fn count_write(suite: *Suite, read: *const Read, refused: u32) !void {
    const files = read.files;
    const total = files.len + refused;
    assert(suite.passed + suite.failed == files.len);
    var stdout = std.io.bufferedWriter(std.io.getStdOut().writer());
    if (refused > 0) {
        // The refusals are above, on standard error.
        try stdout.writer().print("{d} of {d} {s} refused, ", .{
            refused, total, tests_word(total),
        });
        if (suite.failed > 0) try stdout.writer().print("{d} failed, ", .{suite.failed});
        try stdout.writer().print("{d} passed\n", .{suite.passed});
    } else if (suite.failed > 0) {
        try stdout.writer().print("{d} of {d} {s} failed\n", .{
            suite.failed, files.len, tests_word(files.len),
        });
    } else {
        try suite.notes.write(stdout.writer(), files, read.lists_unplayed);
        try stdout.writer().print("{d} {s} passed, {d} {s}\n", .{
            files.len,   tests_word(files.len),
            suite.steps, build_diagnostic.plural(suite.steps, "step", "steps"),
        });
    }
    try stdout.flush();
}

/// Write the list, or compare it with the one a person accepted. False
/// when it waits for a person: the list then says what the tests reach
/// now, with each line that waits marked, and the next run finds the same
/// waiting.
fn audit_keep(
    arena: std.mem.Allocator,
    facts: *const audit_facts.Facts,
    seen: *const check_audit_list.Seen,
) !bool {
    const stderr = std.io.getStdErr().writer();
    const cwd = std.fs.cwd();
    const lines = try check_audit_list.lines_make(arena, facts, seen);
    const text = try check_audit_list.text_of(arena, lines);
    const accepted = cwd.readFileAlloc(arena, audit_path, audit_size_max) catch |err| switch (err) {
        error.FileNotFound => {
            try cwd.writeFile(.{ .sub_path = audit_path, .data = text });
            try stderr.writeAll("note: " ++ audit_path ++ " is new: the rules, which tests " ++
                "reach each, and the steps the rows took. Read it and commit it\n");
            return true;
        },
        else => return err,
    };
    const difference = try check_audit_list.compare(arena, facts, accepted, lines);
    if (!difference.none()) {
        try cwd.writeFile(.{ .sub_path = audit_waiting_path, .data = text });
        // What the tests reach now, with what waits marked: left as it was
        // accepted, it says that nothing tests a rule whose test has just
        // passed.
        const waiting = try check_audit_list.text_waiting(arena, lines, &difference);
        if (!std.mem.eql(u8, accepted, waiting)) {
            try cwd.writeFile(.{ .sub_path = audit_path, .data = waiting });
        }
        var buffered = std.io.bufferedWriter(stderr);
        try check_audit_list.difference_write(
            buffered.writer(),
            &difference,
            audit_path,
            audit_accept_command,
        );
        try buffered.flush();
        return false;
    }
    // One that waited, and does no more, would undo this one.
    cwd.deleteFile(audit_waiting_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    if (std.mem.eql(u8, accepted, text)) return true;
    try cwd.writeFile(.{ .sub_path = audit_path, .data = text });
    try stderr.writeAll("note: " ++ audit_path ++ " changed: `git diff " ++ audit_path ++ "`\n");
    return true;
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
    audit: check_audit.Audit,
    ahead: check_play.Ahead,
    /// Every CALL of the tests is given again to this process, the same
    /// for them all.
    again: check_again.Again,
    /// What the tests teach the requests `check` makes up.
    inputs: check_random_inputs.Inputs,
    lists: []const check_lists.List,
    sim: *check_run.Simulation,
    frames: *[failure_record.frames_size]u8,
    /// The process of the pages, started by the first test that opens one.
    pages: ?check_pages.Process,
    passed: u32 = 0,
    failed: u32 = 0,
    steps: u32 = 0,

    fn play(suite: *Suite, file: *const check_notes.File) !void {
        // What a test takes is let go after it.
        var arena_instance = std.heap.ArenaAllocator.init(suite.allocator);
        defer arena_instance.deinit();

        const arena = arena_instance.allocator();
        const name = std.fs.path.stem(file.path);
        // Each run's data is in a folder of its own, as a server's is.
        const data = try std.fs.path.join(arena, &.{ suite.runs, name });
        try std.fs.cwd().makePath(data);
        const db = try data_folder.database_path(arena, data);
        var calls: check_run.Calls = .{ .arena = arena };
        const result = try check_run.run(arena, &.{
            .allocator = suite.allocator,
            .db = db,
            .handlers = suite.handlers,
            .handlers_started = try suite.ahead.take(suite.allocator, suite.handlers),
            .sim = suite.sim,
            .frames = suite.frames,
            .calls = &calls,
            .learn = &suite.inputs,
            .pages = if (suite.pages) |*pages| pages else null,
        }, &file.written);
        // Of a test that failed too, or the next would be given them.
        try suite.audit.asserts_take(
            arena,
            std.fs.path.basename(file.path),
            suite.runs,
            try suite.ahead.numbers(arena),
        );
        const failure_found = result.failure orelse failure: {
            const step = try suite.again.step_differing(&calls) orelse break :failure null;
            break :failure check_again.failure_of(&file.written, step, result.names);
        };
        if (failure_found) |*failure| {
            suite.failed += 1;
            // Its files stay, for `replay` and `failures`.
            return check_play.failure_write(arena, file, data, &result, failure, null);
        }
        suite.passed += 1;
        suite.steps += @intCast(result.steps.len);
        try suite.notes.test_passed(arena, file, result.steps);
        try suite.audit.test_passed(arena, file, db, &result);
        try suite.inputs.test_add(&file.written);
        try std.fs.cwd().deleteTree(data);
    }

    /// The requests of its own. False when they found a mistake.
    fn random_check(
        suite: *Suite,
        arena: std.mem.Allocator,
        facts: *const audit_facts.Facts,
        files: []const check_notes.File,
    ) !bool {
        assert(suite.failed == 0);
        // Of the code and the tests: a change to either is worth other
        // requests, and the same ones give the same.
        var seed: u128 = suite.sim.handlers_fingerprint;
        for (files) |*file| seed = checksum(std.mem.asBytes(&[_]u128{
            seed,
            checksum(file.content),
        }));
        for (suite.lists) |*list| seed = checksum(std.mem.asBytes(&[_]u128{
            seed,
            checksum(list.content),
        }));
        var random: check_random.Random = .{
            .allocator = suite.allocator,
            .arena = arena,
            .runs = suite.runs,
            .handlers = suite.again.handlers,
            .lists = suite.lists,
            .inputs = &suite.inputs,
            .facts = facts,
            .sim = suite.sim,
            .frames = suite.frames,
            .again = &suite.again,
            .seed = @truncate(seed),
        };
        defer random.deinit();

        var statuses = suite.audit.seen.statuses.keyIterator();
        while (statuses.next()) |key| try random.reached.put(arena, key.*, {});
        return random.check();
    }
};

const Named = struct {
    paths: []const []const u8,
    /// None was named: they are the project's.
    all: bool,
};

/// The tests to play: the ones `names` gives, in that order, each once;
/// or all of the project's. Null when one that is named cannot be played,
/// which is said: a part played in silence would read as all of it.
fn tests_named(arena: std.mem.Allocator, names: *std.process.ArgIterator) !?Named {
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
        if (paths.items.len == check_steps.tests_max) return error.TestsTooMany;
        try paths.append(arena, path);
    }
    if (paths.items.len > 0) return .{ .paths = paths.items, .all = false };
    try tests_left_out_say(arena, stderr);
    return .{ .paths = try tests_list(arena), .all = true };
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
        if (paths.items.len == check_steps.tests_max) return error.TestsTooMany;
        try paths.append(arena, try std.fs.path.join(arena, &.{ tests_path, entry.name }));
    }
    std.mem.sort([]const u8, paths.items, {}, path_before);
    return paths.items;
}

/// What was read of `tests/`.
const Read = struct {
    /// The tests that are not refused, in their order.
    files: []const check_notes.File,
    lists: []const check_lists.List,
    /// Of a run of all the tests: those no test plays.
    lists_unplayed: []const *const check_lists.List,
    /// One of them was refused, and said.
    lists_refused: bool,
};

/// Read every test and check it against the project, and first the lists
/// of steps they play. What is refused is said on standard error.
fn tests_read(arena: std.mem.Allocator, named: *const Named) !Read {
    const paths = named.paths;
    assert(paths.len > 0);
    assert(paths.len <= check_steps.tests_max);
    // The project's tables, and no row.
    var storage = try App.Storage.init(":memory:");
    defer storage.deinit();

    const lists = try lists_read(arena, &storage);
    const played = try arena.alloc(std.ArrayListUnmanaged([]const u8), lists.len);
    @memset(played, .empty);

    var files: std.ArrayListUnmanaged(check_notes.File) = .empty;
    var refused: std.ArrayListUnmanaged(u8) = .empty;
    for (paths) |path| {
        const content = try file_read(arena, path);
        var refusals: check_refusal.Refusals = .{};
        const read = try check_play.test_read(arena, &storage, lists, content, &refusals);
        for (read.plays) |list| {
            const index = @divExact(@intFromPtr(list) - @intFromPtr(lists.ptr), @sizeOf(
                check_lists.List,
            ));
            const known = played[index].items;
            if (known.len > 0 and std.mem.eql(u8, known[known.len - 1], path)) continue;
            try played[index].append(arena, path);
        }
        if (read.written) |written| {
            assert(refusals.total == 0);
            try files.append(arena, .{ .path = path, .content = content, .written = written });
        } else if (refusals.total > 0) {
            const file: build_diagnostic.File = .{ .path = path, .content = content };
            try refusals.write(refused.writer(arena), file);
        }
    }

    var unplayed: std.ArrayListUnmanaged(*const check_lists.List) = .empty;
    var lists_refused = false;
    var stderr = std.io.bufferedWriter(std.io.getStdErr().writer());
    for (lists, played) |*list, *tests| {
        // Of the tests that were named, only what they play.
        if (!named.all and tests.items.len == 0) continue;
        if (tests.items.len == 0) try unplayed.append(arena, list);
        if (list.refusals.total == 0) continue;
        lists_refused = true;
        try list.refusals.write(stderr.writer(), .{ .path = list.path, .content = list.content });
        try list_refused_say(stderr.writer(), list, tests.items);
    }
    try stderr.writer().writeAll(refused.items);
    try stderr.flush();
    return .{
        .files = files.items,
        .lists = lists,
        .lists_unplayed = unplayed.items,
        .lists_refused = lists_refused,
    };
}

/// The most tests named that a refused list holds up.
const tests_held_shown_max = 3;

fn list_refused_say(
    stderr: anytype,
    list: *const check_lists.List,
    tests: []const []const u8,
) !void {
    assert(list.refusals.total > 0);
    if (tests.len == 0) return;
    try stderr.print("{s}: not run, as {s} plays it: ", .{
        list.path,
        if (tests.len == 1) "this test" else "each of these tests",
    });
    for (tests[0..@min(tests.len, tests_held_shown_max)], 0..) |path, index| {
        try stderr.print("{s}{s}", .{ if (index == 0) "" else ", ", path });
    }
    if (tests.len > tests_held_shown_max) {
        try stderr.print(" and {d} more", .{tests.len - tests_held_shown_max});
    }
    try stderr.writeAll("\n\n");
}

/// The project's lists of steps, by the order of their names, each
/// checked against the project.
fn lists_read(arena: std.mem.Allocator, storage: *App.Storage) ![]const check_lists.List {
    var dir = std.fs.cwd().openDir(tests_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close();

    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind == .directory) continue;
        if (!std.mem.endsWith(u8, entry.name, lists_suffix)) continue;
        if (paths.items.len == check_steps.lists_max) return error.ListsTooMany;
        try paths.append(arena, try std.fs.path.join(arena, &.{ tests_path, entry.name }));
    }
    std.mem.sort([]const u8, paths.items, {}, path_before);

    const lists = try arena.alloc(check_lists.List, paths.items.len);
    for (lists, paths.items) |*list, path| {
        const base = std.fs.path.basename(path);
        list.* = .{
            .name = base[0 .. base.len - lists_suffix.len],
            .path = path,
            .content = try file_read(arena, path),
            .written = null,
            .values = &.{},
            .refusals = .{},
        };
        list.written = try check_steps.parse_list(arena, list.content, &list.refusals);
        if (!check_steps.name_valid(list.name)) list.refusals.add(
            .name_form,
            .{ .text = "" },
            "the file's name",
            "a test plays a list by it, `ann plays sign_in`: name the file with lowercase " ++
                "letters, digits and `_`, no digit first",
        );
        const written = &(list.written orelse continue);
        list.values = try check_lists.values_used(arena, written.steps);
        if (list.refusals.total > 0) continue;
        try check_before.BeforeType(App).check_list(
            arena,
            storage.db,
            written,
            list.values,
            &list.refusals,
        );
    }
    return lists;
}

const lists_suffix = ".steps";

/// A test's file, or as much of a longer one as shows that it is: the
/// parser refuses it, by its size.
fn file_read(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const size = @min((try file.stat()).size, check_steps.file_size_max + 1);
    const content = try arena.alloc(u8, size);
    return content[0..try file.readAll(content)];
}
