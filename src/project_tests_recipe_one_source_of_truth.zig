//! Project tests: the recipe "One source of truth".
//!
//! `examples/recipes/one-source-of-truth`, the app the code of
//! `site/docs/recipes/one-source-of-truth.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser
//! (`packages/client/test/recipe_one_source_of_truth.js`): as it is, then
//! with a move that fails.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/recipes/one-source-of-truth";

test "recipe: a board the server draws, and a card the browser moves first" {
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

    // Its own tests, and what `check` makes up from them: nobody has to
    // find a mistake in code they copied.
    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    try project_tests_check.check_expect(shell, project, 0, .{
        .by_chance = "never reached  add_task too_many: a refusal nobody has " ++
            "seen work, or one that cannot happen\n",
        .stdout = "2 tests passed, 14 steps\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try shell.exec("node packages/client/test/recipe_one_source_of_truth.js {page} {base}", .{
        .page = "saves",
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
    });
    try project_tests_types.check(shell, project);

    // A move fails after its write, and nothing of it is saved.
    const saved = "[ctx.id, ctx.data.to]).expectRows(1);\n";
    try project_tests.handler_edit(
        shell,
        dir,
        "src/move_task.ts",
        saved,
        saved ++ "  throw new Error(\"the move is broken\");\n",
    );
    try dev.wait_until_log_count("sidecar restarted", 1);
    try shell.exec("node packages/client/test/recipe_one_source_of_truth.js {page} {base}", .{
        .page = "fails",
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
    });
}
