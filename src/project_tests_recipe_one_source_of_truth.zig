//! Project tests: the recipe "One source of truth".
//!
//! `examples/recipes/one-source-of-truth`, the app the code of
//! `site/docs/recipes/one-source-of-truth.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser
//! (`packages/client/test/recipe_one_source_of_truth.js`).

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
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

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try shell.exec("node packages/client/test/recipe_one_source_of_truth.js {base}", .{
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
    });
    try project_tests_types.check(shell, project);
}
