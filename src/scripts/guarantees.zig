//! The breaks of the database's guarantees, made one after the other
//! (`src/database_guarantees.zig`): does a test fail when the framework
//! breaks its promise?
//!
//! The tree is copied, with what is changed and not committed, and only
//! the copy is edited. Each test that a break names is run on the copy as
//! it is first, and must pass: a test that always fails catches nothing.
//! Then each break is made, its test run, and the file put back.
//!
//! A break is caught when its test fails by its own check. It is not when
//! the test passes, and neither when the edit does not compile or the
//! process stops: any mistake at all would do that.
//!
//! One takes some ten seconds and there are some fifty, so it is not in
//! the gates: before a release, and at night.
//!
//! Usage:
//!   zig build scripts -- guarantees
//!   zig build scripts -- guarantees --only="COMMIT"
//!   zig build scripts -- guarantees --page

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const Shell = @import("../shell.zig");
const guarantees = @import("../database_guarantees.zig");

const log = std.log;

pub const CLIArgs = struct {
    /// Write `docs/internal/database-guarantees.md`, and break nothing.
    page: bool = false,
    /// Only the breaks whose claim, file or test holds this text.
    only: ?[]const u8 = null,
};

/// Where the copy is. It is kept, and brought up to date by the next
/// run, so that only what changed is compiled again.
const copy_path = ".zig-cache/guarantees";

/// One test, built and run, takes no longer: an edit that makes it wait
/// for ever has not failed its check.
const test_seconds_max = "600";

/// What a run of one test may print.
const output_size_max = 16 * 1024 * 1024;

/// The largest file of the tree (the vendored SQLite) is 9 MiB.
const file_size_max = 32 * 1024 * 1024;

const Verdict = enum { passed, failed_check, not_compiled, stopped, not_run };

pub fn main(shell: *Shell, gpa: std.mem.Allocator, cli_args: CLIArgs) !void {
    if (builtin.os.tag == .windows) return error.NotSupported;

    if (cli_args.page) return page_write(shell, gpa);

    try shell.project_root.makePath(copy_path);
    // Two at once would edit one copy.
    const lock = shell.project_root.createFile(copy_path ++ ".lock", .{
        .lock = .exclusive,
        .lock_nonblocking = true,
    }) catch |err| switch (err) {
        error.WouldBlock => {
            log.err("another run is using {s}", .{copy_path});
            return error.AlreadyRunning;
        },
        else => return err,
    };
    defer lock.close();

    var copy = try shell.project_root.openDir(copy_path, .{});
    defer copy.close();

    const files = try tree_copy(shell, copy);
    log.info("{d} files in {s}", .{ files, copy_path });

    var counts: struct { caught: u32 = 0, missed: u32 = 0 } = .{};
    var proved = std.StringHashMap(void).init(gpa);
    defer proved.deinit();

    for (&guarantees.guarantees) |*guarantee| {
        for (guarantee.claims) |*claim| {
            for (claim.breaks) |*edit| {
                if (!wanted(cli_args.only, claim, edit)) continue;
                log.info("{d}. {s}\n  {s}: \"{s}\"", .{
                    guarantee.number, claim.says, edit.file, edit.fails.name,
                });
                const sound = proved.contains(edit.fails.name) or
                    try test_passes(shell, copy, edit.fails);
                if (sound) try proved.put(edit.fails.name, {});
                if (sound and try break_caught(shell, gpa, copy, edit)) {
                    counts.caught += 1;
                } else {
                    counts.missed += 1;
                }
            }
        }
    }
    log.info("{d} breaks caught, {d} not", .{ counts.caught, counts.missed });
    if (counts.missed > 0) return error.BreakNotCaught;
    if (counts.caught == 0) return error.NoBreak;
}

fn page_write(shell: *Shell, gpa: std.mem.Allocator) !void {
    var page: std.ArrayListUnmanaged(u8) = .empty;
    defer page.deinit(gpa);

    try guarantees.page_write(page.writer(gpa));
    try shell.project_root.writeFile(.{ .sub_path = guarantees.page_path, .data = page.items });
    log.info("{s}: {d} bytes", .{ guarantees.page_path, page.items.len });
}

fn wanted(only: ?[]const u8, claim: *const guarantees.Claim, edit: *const guarantees.Break) bool {
    const text = only orelse return true;
    for ([_][]const u8{ claim.says, edit.file, edit.fails.name }) |words| {
        if (std.mem.indexOf(u8, words, text) != null) return true;
    }
    return false;
}

/// The files of the tree as they are, those not yet committed too, and
/// the compiler and the packages the tests are run with as links. How
/// many files there are.
fn tree_copy(shell: *Shell, copy: std.fs.Dir) !u32 {
    const listed = try shell.exec_stdout(
        "git ls-files -z --cached --others --exclude-standard",
        .{},
    );
    var files: u32 = 0;
    var paths = std.mem.tokenizeScalar(u8, listed, 0);
    while (paths.next()) |path| {
        if (std.fs.path.dirname(path)) |parent| try copy.makePath(parent);
        // One that was deleted and is still in git's list.
        _ = shell.project_root.updateFile(path, copy, path, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        files += 1;
    }
    for ([_][]const u8{ "zig", "node_modules" }) |name| {
        const target = shell.project_root.realpathAlloc(shell.arena.allocator(), name) catch |err|
            switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
        // The compiler's directory holds files that are git's too.
        if (std.mem.eql(u8, name, "zig")) {
            try link(copy, try shell.fmt("{s}/zig", .{target}), "zig/zig");
            try link(copy, try shell.fmt("{s}/lib", .{target}), "zig/lib");
        } else {
            try link(copy, target, name);
        }
    }
    return files;
}

fn link(copy: std.fs.Dir, target: []const u8, name: []const u8) !void {
    copy.symLink(target, name, .{}) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

fn test_passes(shell: *Shell, copy: std.fs.Dir, proof: guarantees.Test) !bool {
    const verdict = try test_run(shell, copy, proof);
    if (verdict == .passed) return true;
    log.err("  NOT CAUGHT: with nothing broken its test does not pass: {s}", .{@tagName(verdict)});
    return false;
}

fn break_caught(
    shell: *Shell,
    gpa: std.mem.Allocator,
    copy: std.fs.Dir,
    edit: *const guarantees.Break,
) !bool {
    const sound = try copy.readFileAlloc(gpa, edit.file, file_size_max);
    defer gpa.free(sound);

    // Pair: tidy finds it once in the tree.
    const at = std.mem.indexOf(u8, sound, edit.text) orelse {
        log.err("  NOT CAUGHT: its text is not in {s}", .{edit.file});
        return false;
    };
    const broken = try std.mem.concat(gpa, u8, &.{
        sound[0..at], edit.wrong, sound[at + edit.text.len ..],
    });
    defer gpa.free(broken);

    try copy.writeFile(.{ .sub_path = edit.file, .data = broken });
    defer copy.writeFile(.{ .sub_path = edit.file, .data = sound }) catch |err| {
        std.debug.panic("{s}/{s} is left broken: {}", .{ copy_path, edit.file, err });
    };

    const verdict = try test_run(shell, copy, edit.fails);
    if (verdict == .failed_check) {
        log.info("  caught", .{});
        return true;
    }
    log.err("  NOT CAUGHT: {s}", .{switch (verdict) {
        .passed => "its test passes on the broken code",
        .not_compiled => "the broken code does not compile",
        .stopped => "the process stopped before the test's own check",
        .not_run => "its test was not run",
        .failed_check => unreachable,
    }});
    return false;
}

/// Run one test in the copy, and say how it ended.
fn test_run(shell: *Shell, copy: std.fs.Dir, proof: guarantees.Test) !Verdict {
    const typescript = std.mem.endsWith(u8, proof.file, ".ts");
    const filter = try shell.fmt("-Dtest-filter={s}", .{proof.name});
    const argv: []const []const u8 = if (typescript)
        &.{ "timeout", test_seconds_max, "npx", "--no", "--", "tsx", proof.file }
    else
        &.{ "timeout", test_seconds_max, "./zig/zig", "build", "-j2", step_of(proof.file), filter };
    const result = try std.process.Child.run(.{
        .allocator = shell.arena.allocator(),
        .argv = argv,
        .cwd_dir = copy,
        .env_map = &shell.env,
        .max_output_bytes = output_size_max,
    });
    const verdict = if (typescript)
        try verdict_typescript(shell.arena.allocator(), proof.name, &result)
    else
        try verdict_zig(shell.arena.allocator(), proof.name, &result);
    // What it said, for whoever asks why.
    try copy.writeFile(.{ .sub_path = "guarantees-last.txt", .data = result.stderr });
    return verdict;
}

/// The build step whose program holds the file's tests.
fn step_of(file: []const u8) []const u8 {
    assert(std.mem.endsWith(u8, file, ".zig"));
    const steps = [_][2][]const u8{
        .{ "src/sim_sidecar", "test-sidecar" },
        .{ "src/sim.zig", "test" },
        .{ "src/integration_tests", "test-integration" },
        .{ "src/project_tests", "test-project" },
    };
    for (steps) |entry| if (std.mem.startsWith(u8, file, entry[0])) return entry[1];
    return "unit-test";
}

/// What Zig's test program says of a test: `'file.test.NAME' failed:`.
fn verdict_zig(
    arena: std.mem.Allocator,
    name: []const u8,
    result: *const std.process.Child.RunResult,
) !Verdict {
    const failed = try std.fmt.allocPrint(arena, "test.{s}' failed", .{name});
    if (std.mem.indexOf(u8, result.stderr, failed) != null) return .failed_check;
    if (result.term == .Exited and result.term.Exited == 0) return .passed;
    if (std.mem.indexOf(u8, result.stderr, "compilation errors") != null) return .not_compiled;
    if (std.mem.indexOf(u8, result.stderr, "while executing test") != null) return .stopped;
    return .not_run;
}

/// What the package's tests say of a check: `  NAME: FAILED`. The name in
/// the list is as it is written, up to a value put into it.
fn verdict_typescript(
    arena: std.mem.Allocator,
    name: []const u8,
    result: *const std.process.Child.RunResult,
) !Verdict {
    const begins = name[0 .. std.mem.indexOf(u8, name, "${") orelse name.len];
    assert(begins.len > 0);
    const line_start = try std.fmt.allocPrint(arena, "  {s}", .{begins});
    var lines = std.mem.splitScalar(u8, result.stderr, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, line_start)) continue;
        if (std.mem.indexOf(u8, line, ": FAILED") != null) return .failed_check;
    }
    if (result.term == .Exited and result.term.Exited == 0) return .passed;
    return .stopped;
}

test "guarantees: how a run of a test is judged" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const ended = struct {
        fn ended(code: u8, stderr: []const u8) std.process.Child.RunResult {
            return .{ .term = .{ .Exited = code }, .stdout = &.{}, .stderr = @constCast(stderr) };
        }
    }.ended;
    const zig = [_]struct { Verdict, u8, []const u8 }{
        .{ .passed, 0, "" },
        .{ .failed_check, 1, "error: 'a.test.it holds' failed: /src/a.zig:1:2: 0x1 in test" },
        // Another test, whose name begins or ends the same.
        .{ .not_run, 1, "error: 'a.test.it holds more' failed: x" },
        .{ .not_run, 1, "error: 'a.test.so it holds' failed: x" },
        .{ .not_compiled, 1, "a.zig:1:1: error: x\nerror: the following command failed with 1 " ++
            "compilation errors:" },
        .{ .stopped, 1, "error: while executing test 'a.test.it holds', the following command " ++
            "terminated with signal 6" },
        .{ .not_run, 124, "" },
    };
    for (zig) |case| {
        const result = ended(case[1], case[2]);
        try std.testing.expectEqual(case[0], try verdict_zig(arena, "it holds", &result));
    }
    const typescript = [_]struct { Verdict, u8, []const u8 }{
        .{ .passed, 0, "" },
        .{ .failed_check, 1, "  the number 7 is read: FAILED 8\n1 FAILED\n" },
        .{ .stopped, 1, "TypeError: x\n  a column: FAILED\n" },
    };
    for (typescript) |case| {
        const result = ended(case[1], case[2]);
        const name = "the number ${value} is read";
        try std.testing.expectEqual(case[0], try verdict_typescript(arena, name, &result));
    }
}
