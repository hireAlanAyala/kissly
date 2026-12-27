//! Project tests: the recipe "Chaining actions".
//!
//! `examples/recipes/chaining-actions`, the app the code of
//! `site/docs/recipes/chaining-actions.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser
//! (`packages/client/test/recipe_chaining_actions.js`): as it is, then
//! with a worker that throws.
//!
//! A recipe has a test of its own, written out: copy this file and that
//! one for the next.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/recipes/chaining-actions";

test "recipe: a page shows that a worker is running, in a browser" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // The recipe's actions and tables in place of the scaffold's.
    try dir.deleteTree("src");
    try shell.exec("cp -R {example}/. {project}", .{ .example = example, .project = project });

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try browse(shell, dev.port, "ready");
    try project_tests_types.check(shell, project);

    // Two reports were made with four clicks. The button stopped one, on
    // its own page; a second page's was sent, and the row stopped it: two
    // runs of the worker, each of which submits `report_ready` once.
    {
        try shell.pushd(project);
        defer shell.popd();

        const calls = try shell.exec_stdout(
            "{cli} failures --calls tiger_web.db",
            .{ .cli = project_tests.cli_exe },
        );
        errdefer std.debug.print("{s}\n", .{calls});
        const made = std.mem.count(u8, calls, "  handle_pending  .make_report(");
        const ready = std.mem.count(u8, calls, "  handle_pending  .report_ready(");
        try std.testing.expectEqual(@as(usize, 3), made);
        try std.testing.expectEqual(@as(usize, 2), ready);
    }

    // The slow work throws at its end.
    const slow = "// the slow work\n";
    try project_tests.handler_edit(
        shell,
        dir,
        "src/build_report.ts",
        slow,
        slow ++ "  throw new Error(\"the report service is down\");\n",
    );
    try dev.wait_until_log_count("sidecar and worker processes restarted", 1);
    try browse(shell, dev.port, "failed");
    try dev.wait_until_log_count("it threw: the report service is down", 2);
}

fn browse(shell: *Shell, port: u16, page: []const u8) !void {
    try shell.exec("node packages/client/test/recipe_chaining_actions.js {page} {base}", .{
        .page = page,
        .base = try shell.fmt("http://localhost:{d}", .{port}),
    });
}
