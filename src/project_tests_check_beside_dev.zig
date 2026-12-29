//! Project tests: `kissly check` while `dev` runs, as whoever writes
//! the code does it: a file is saved, which `dev` builds, and `check` is
//! run at once, which builds the same; then another is saved while the
//! tests play (`build_lock.zig`). `replay` beside `dev` too.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const runs_path = "framework/check/runs";

/// Each test is played by a process of its own, which loads the handlers,
/// and eight load at once (`check_play.zig`): with the wait below, more
/// than twenty seconds of them, where `dev` takes a few to build.
const tests_count = 40;
const home_test =
    \\test: the home page opens
    \\ann GET /
    \\    -> list_items ok
    \\
;

/// Of an action that is there when `check` begins, and gone before this
/// is played: the last by its name.
const goodbye_path = "tests/last.test";
const goodbye_test =
    \\test: the page that goes
    \\ann GET /goodbye
    \\    -> goodbye ok
    \\
;

/// Each process that loads the action waits while this file is there, for
/// a while: so a `check` goes on until the test lets it end.
const hold_path = "hold";

/// An action in a file of its own: `$` is its name, its path and what
/// its page says.
const action =
    \\import { existsSync } from "node:fs";
    \\import type { RenderContext, Page } from "kissly";
    \\
    \\const wait = new Int32Array(new SharedArrayBuffer(4));
    \\for (let i = 0; i < 50 && "$" === "goodbye" && existsSync("hold"); i++) {
    \\  Atomics.wait(wait, 0, 0, 100);
    \\}
    \\
    \\// [route] .$
    \\// match GET /$
    \\export function route() { return {}; }
    \\
    \\// [prefetch] .$
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .$
    \\export function handle() { return "ok"; }
    \\
    \\// [render] .$
    \\export function render(ctx: RenderContext, page: Page) { page.html("<p>it is $</p>", {}); }
    \\
;

test "scaffolded project: check and dev build the same project at the same time" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.makeDir("tests");
    for (0..tests_count) |index| {
        const name = try shell.fmt("tests/home_{d}.test", .{index});
        try dir.writeFile(.{ .sub_path = name, .data = home_test });
    }
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    try action_replace(shell, dir, null, "hello");
    for (0..2) |_| {
        // Both build the new action, in either order. `dev` compiles a
        // server for it also when `check` wrote its files first.
        try action_replace(shell, dir, "hello", "goodbye");
        try dir.writeFile(.{ .sub_path = goodbye_path, .data = goodbye_test });
        var first = try check_start(shell, project, "first.log");
        try check_passed(shell, dir, &first, "first.log", tests_count + 1);
        try dev.wait_until_body(.GET, "/goodbye", "it is goodbye");

        // An action's file goes while the tests play. `dev` serves what
        // was saved while they go on, and they play what they began with,
        // to the end.
        try dir.deleteTree(runs_path);
        try dir.writeFile(.{ .sub_path = hold_path, .data = "" });
        var second = try check_start(shell, project, "second.log");
        // The program `check` built makes it first, then plays.
        try path_wait(dir, runs_path);
        try action_replace(shell, dir, "goodbye", "hello");
        try dir.deleteFile(goodbye_path);
        try dev.wait_until_body(.GET, "/hello", "it is hello");
        try running_still(shell, dir, &second, "second.log");

        // Another `check` waits for it, and plays what is there now.
        var third = try check_start(shell, project, "third.log");
        try said_wait(shell, dir, "third.log", "another `kissly check` or `kissly repl` is " ++
            "running");
        try dir.deleteFile(hold_path);
        try check_passed(shell, dir, &second, "second.log", tests_count + 1);
        try check_passed(shell, dir, &third, "third.log", tests_count);
    }
    try replay_check(shell, project, dir, &dev);
}

/// `replay --all` starts a process for each CALL: all are of the version
/// it began with, though `dev` builds another meanwhile.
fn replay_check(
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,
    dev: *const project_tests.ProjectServer,
) !void {
    const arena = shell.arena.allocator();
    try action_replace(shell, dir, "hello", "goodbye");
    try dev.wait_until_body(.GET, "/goodbye", "it is goodbye");
    // The last it plays, and more than it plays at once.
    const pages = 12;
    for (0..pages) |_| _ = try dev.request(.GET, "/", null);

    try dir.writeFile(.{ .sub_path = hold_path, .data = "" });
    var child = std.process.Child.init(&.{
        "sh", "-c", "exec \"$0\" replay --all >replay.log 2>&1", project_tests.cli_exe,
    }, arena);
    child.cwd = project;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    try path_wait(dir, "framework/replay/0/handlers.generated.ts");
    try action_replace(shell, dir, "goodbye", "hello");
    try dev.wait_until_body(.GET, "/hello", "it is hello");
    try running_still(shell, dir, &child, "replay.log");
    try dir.deleteFile(hold_path);

    const term = try child.wait();
    const said = try dir.readFileAlloc(arena, "replay.log", log_size_max);
    errdefer std.debug.print("replay: {}\n{s}\n", .{ term, said });
    // Of pages of other versions some differ (1), and that is no refusal:
    // every page names the script of its build. These are all the same.
    try std.testing.expect(term == .Exited and term.Exited <= 1);
    const counts = std.mem.indexOf(u8, said, "\nreplayed ").?;
    const same_at = std.mem.indexOfPos(u8, said, counts, ": ").? + 2;
    const same_end = std.mem.indexOfPos(u8, said, same_at, " same").?;
    try std.testing.expect(try std.fmt.parseInt(u32, said[same_at..same_end], 10) >= pages);
}

/// One action goes and another comes: the server is another, and so are
/// the files of the handlers.
fn action_replace(shell: *Shell, dir: std.fs.Dir, old: ?[]const u8, new: []const u8) !void {
    const arena = shell.arena.allocator();
    if (old) |name| try dir.deleteFile(try shell.fmt("src/{s}.ts", .{name}));
    try dir.writeFile(.{
        .sub_path = try shell.fmt("src/{s}.ts", .{new}),
        .data = try std.mem.replaceOwned(u8, arena, action, "$", new),
    });
}

fn check_start(shell: *Shell, project: []const u8, log: []const u8) !std.process.Child {
    var child = std.process.Child.init(&.{
        "sh", "-c", "exec \"$0\" check >\"$1\" 2>&1", project_tests.cli_exe, log,
    }, shell.arena.allocator());
    child.cwd = project;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    return child;
}

fn check_passed(
    shell: *Shell,
    dir: std.fs.Dir,
    child: *std.process.Child,
    log: []const u8,
    count: u32,
) !void {
    const term = try child.wait();
    const said = try dir.readFileAlloc(shell.arena.allocator(), log, log_size_max);
    errdefer std.debug.print("{s}: {}\n{s}\n", .{ log, term, said });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
    const passed = try shell.fmt("{d} tests passed", .{count});
    try std.testing.expect(std.mem.indexOf(u8, said, passed) != null);
    // The next one's rules are others, which its list would tell.
    try dir.deleteFile("audit.txt");
}

fn running_still(
    shell: *Shell,
    dir: std.fs.Dir,
    child: *const std.process.Child,
    log: []const u8,
) !void {
    const ended = std.posix.waitpid(child.id, std.posix.W.NOHANG);
    if (ended.pid == 0) return;
    const said = try dir.readFileAlloc(shell.arena.allocator(), log, log_size_max);
    std.debug.print("{s}, ended with {d}:\n{s}\n", .{ log, ended.status, said });
    return error.EndedTooSoon;
}

const log_size_max = 1024 * 1024;
const poll_ms = 20;
const polls_max = 120 * std.time.ms_per_s / poll_ms;

fn said_wait(shell: *Shell, dir: std.fs.Dir, log: []const u8, text: []const u8) !void {
    for (0..polls_max) |_| {
        const said = dir.readFileAlloc(shell.arena.allocator(), log, log_size_max) catch "";
        if (std.mem.indexOf(u8, said, text) != null) return;
        std.time.sleep(poll_ms * std.time.ns_per_ms);
    }
    return error.NeverSaid;
}

fn path_wait(dir: std.fs.Dir, path: []const u8) !void {
    for (0..polls_max) |_| {
        if (dir.access(path, .{})) |_| return else |_| {}
        std.time.sleep(poll_ms * std.time.ns_per_ms);
    }
    return error.NeverThere;
}
