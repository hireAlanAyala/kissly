//! Project tests: a page that asks again for one of its parts.
//!
//! `examples/one-part`, the app the code of `docs/guide/update-one-part.md`
//! is from (`docs_check.zig` holds the two together), in a scaffolded
//! project: its own tests under `check`, whose pages run the timer, then
//! under `dev`, used in a real browser by two people
//! (`packages/client/test/one_part_page.js`).

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/one-part";

test "guide: a page asks again for one of its parts" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // The app's actions and table in place of the scaffold's.
    try dir.deleteTree("src");
    try shell.exec("cp -R {example}/. {project}", .{ .example = example, .project = project });

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try project_tests_check.check_expect(shell, project, 0, .{
        .stdout = "3 tests passed, 21 steps\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
        .stderr = "[npm]     installing what runs a page under `check` (jsdom, 23 MB, once)",
    });

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try shell.exec("node packages/client/test/one_part_page.js {base}", .{
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
    });
    try project_tests_types.check(shell, project);
}
