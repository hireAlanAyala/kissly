//! Project tests: a project whose actions are written in Zig
//! (`packages/zig/`, working, not official), under each command of
//! `kissly`. It is the guide's app as `examples/first-app-zig` has it: no
//! Node.js and no package is asked for.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_first_app = @import("project_tests_first_app.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const page_path = "src/list_items.zig";

/// The guide's app in a new folder, whose path is returned.
fn project_make(shell: *Shell, tmp: *const std.testing.TmpDir) ![]const u8 {
    const project = try tmp.dir.realpathAlloc(shell.arena.allocator(), ".");
    try shell.exec("cp -r examples/first-app-zig/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    // What a command of `kissly` builds with, when no `dev` runs it.
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    return project;
}

/// A command of `kissly` in the project.
fn run(shell: *Shell, project: []const u8, argv: []const []const u8) !std.process.Child.RunResult {
    const arena = shell.arena.allocator();
    return std.process.Child.run(.{
        .allocator = arena,
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{project_tests.cli_exe}, argv }),
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 4 * 1024 * 1024,
    });
}

test "zig project: the guide's app under dev, in a browser, a saved change, and its calls again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try project_tests_first_app.browse(shell, dev.port, "first-app-empty");

        // Every call of it, given again to the code that answered it.
        const again = try run(shell, project, &.{ "replay", "--all" });
        try project_tests.replay_expect(again, 0, &.{" 0 different; skipped 0\n"}, &.{});

        // Only a body: the server stays, and the program is compiled again.
        try project_tests.handler_edit(shell, tmp.dir, page_path, "<h1>Items", "<h1>Things");
        try dev.wait_until_log_count("\nrebuilt\n", 1);
        const page = try dev.request(.GET, "/", null);
        try page.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, page.body, "<h1>Things") != null);
    }
    try replayed(shell, project, tmp.dir);
}

/// What was recorded while the page said "Items" differs now that it says
/// "Things", whatever was built since: of one reference, and of a folder of
/// texts. An action that panics is said, with its line.
fn replayed(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const changed = [_][]const u8{ "<h1>Items</h1>", "<h1>Things</h1>", "have changed since" };
    const all = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(all, 1, &changed, &.{});

    const shop = try run(shell, project, &.{ "failures", "--calls" });
    const reference = reference: {
        // The newest first: the last line is the first page that was asked.
        var lines = std.mem.splitBackwardsScalar(u8, shop.stdout, '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, ".list_items(") == null) continue;
            var words = std.mem.tokenizeScalar(u8, line, ' ');
            _ = words.next();
            break :reference words.next().?;
        }
        return error.NoCallRecorded;
    };
    const one = try run(shell, project, &.{ "replay", reference });
    try project_tests.replay_expect(one, 1, &changed, &.{});

    try dir.makeDir("calls");
    const text = "--export-text=calls/page.json";
    const exported = try run(shell, project, &.{ "failures", "--call=2", text, reference });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, exported.term);
    const folder = try run(shell, project, &.{ "replay", "calls" });
    try project_tests.replay_expect(folder, 1, &changed, &.{});

    try project_tests.handler_edit(shell, dir, page_path, "<h1>Things", "<h1>Items");
    const restored = try run(shell, project, &.{ "replay", "calls" });
    try project_tests.replay_expect(restored, 0, &.{"ran 1: 1 same"}, &.{});

    try project_tests.handler_edit(
        shell,
        dir,
        page_path,
        "    page.html(markup, .{});\n",
        "    page.html(markup, .{});\n    @panic(\"planted\");\n",
    );
    const panicked = try run(shell, project, &.{ "replay", reference });
    try project_tests.replay_expect(panicked, 2, &.{
        "panic: planted",
        page_path ++ ":",
        "the handlers' process ended without answering",
    }, &.{});
}
