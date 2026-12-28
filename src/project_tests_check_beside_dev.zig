//! Project tests: `tiger-web check` while `dev` runs, as whoever writes
//! the code does it: a file is saved, which `dev` builds, and `check` is
//! run at once, which builds the same (`build_lock.zig`).
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const runs_path = "tigerweb/check/runs";

/// Several tests: each is played by processes of its own, which load the
/// handlers.
const tests_count = 8;
const home_test =
    \\test: the home page opens
    \\ann GET /
    \\    -> list_items ok
    \\
;

/// An action in a file of its own: `$` is its name, its path and what
/// its page says. It takes a while to load, so that the processes of a
/// `check` load it one after another for longer than a build takes.
const action =
    \\import type { RenderContext, Page } from "tigerweb-node";
    \\Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 500);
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
    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    try action_replace(shell, dir, null, "hello");
    for (0..2) |_| {
        // Both build the new action, in either order. `dev` compiles a
        // server for it also when `check` wrote its files first.
        try action_replace(shell, dir, "hello", "goodbye");
        var first = try check_start(shell, project);
        try check_passed(shell, dir, &first);
        try dev.wait_until_body(.GET, "/goodbye", "it is goodbye");

        // An action's file goes while the tests play, each of which loads
        // the handlers again: they play the ones `check` began with.
        try dir.deleteTree(runs_path);
        var second = try check_start(shell, project);
        try runs_wait(dir);
        try action_replace(shell, dir, "goodbye", "hello");
        try check_passed(shell, dir, &second);
        try dev.wait_until_body(.GET, "/hello", "it is hello");
    }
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

fn check_start(shell: *Shell, project: []const u8) !std.process.Child {
    var child = std.process.Child.init(&.{
        "sh", "-c", "exec \"$0\" check >check.log 2>&1", project_tests.cli_exe,
    }, shell.arena.allocator());
    child.cwd = project;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    return child;
}

fn check_passed(shell: *Shell, dir: std.fs.Dir, child: *std.process.Child) !void {
    const passed = std.fmt.comptimePrint("{d} tests passed", .{tests_count});
    const term = try child.wait();
    const said = try dir.readFileAlloc(shell.arena.allocator(), "check.log", 1024 * 1024);
    errdefer std.debug.print("check: {}\n{s}\n", .{ term, said });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
    try std.testing.expect(std.mem.indexOf(u8, said, passed) != null);
}

const poll_ms = 20;
const polls_max = 120 * std.time.ms_per_s / poll_ms;

/// The program `check` built plays the tests: it makes their folder first.
fn runs_wait(dir: std.fs.Dir) !void {
    for (0..polls_max) |_| {
        if (dir.access(runs_path, .{})) |_| return else |_| {}
        std.time.sleep(poll_ms * std.time.ns_per_ms);
    }
    return error.CheckNeverPlayed;
}
