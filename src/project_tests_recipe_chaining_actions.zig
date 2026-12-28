//! Project tests: the recipe "Chaining actions".
//!
//! `examples/recipes/chaining-actions`, the app the code of
//! `site/docs/recipes/chaining-actions.md` is from
//! (`docs_check.zig` holds the two together), in a scaffolded project
//! under `dev`, used in a real browser
//! (`packages/client/test/recipe_chaining_actions.js`): as it is, then
//! with a worker that throws. Its AI service answers when the test says
//! (`service_held`), not after the recipe's three seconds: a slow machine
//! took longer to load a page (2026-12-28).
//!
//! A recipe has a test of its own, written out: copy this file and that
//! one for the next.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/recipes/chaining-actions";

test "recipe: a note, and its summary by a worker, in a browser" {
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
        .stdout = "1 test passed, 4 steps\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });

    // From here on, for the browser.
    try service_held(shell, dir, project);

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try browse(shell, project, dev.port, "ready");
    try project_tests_types.check(shell, project);

    // Two notes, three calls of `save_note`: one came for a note already
    // saved, and the row stopped it. Two started the worker.
    {
        try shell.pushd(project);
        defer shell.popd();

        const calls = try shell.exec_stdout(
            "{cli} failures --calls .",
            .{ .cli = project_tests.cli_exe },
        );
        errdefer std.debug.print("{s}\n", .{calls});
        const saved = std.mem.count(u8, calls, "  handle_pending  .save_note(");
        const ready = std.mem.count(u8, calls, "  handle_pending  .summary_ready(");
        try std.testing.expectEqual(@as(usize, 3), saved);
        try std.testing.expectEqual(@as(usize, 2), ready);
    }

    // The AI service is down.
    const call = "  const summary = await ai.summarize(ctx.data.text);\n";
    try project_tests.handler_edit(
        shell,
        dir,
        "src/summarize.ts",
        call,
        call ++ "  throw new Error(\"the AI is down\");\n",
    );
    try dev.wait_until_log_count("sidecar and worker processes restarted", 1);
    try browse(shell, project, dev.port, "failed");
    try dev.wait_until_log_count("it threw: the AI is down", 2);
}

/// The recipe's service answers for a note once the browser's run wrote
/// the note's file into `answers`, and its worker has all the time there
/// is until then.
fn service_held(shell: *Shell, dir: std.fs.Dir, project: []const u8) !void {
    try dir.makeDir("answers");
    try project_tests.handler_edit(
        shell,
        dir,
        "src/ai.ts",
        "    await new Promise((done) => setTimeout(done, 3000));\n",
        try shell.fmt(
            \\    while (!existsSync(`{s}/answers/${{encodeURIComponent(text)}}`)) {{
            \\      await new Promise((done) => setTimeout(done, 20));
            \\    }}
            \\
        , .{project}),
    );
    try project_tests.handler_edit(
        shell,
        dir,
        "src/ai.ts",
        "export const ai",
        "import { existsSync } from \"node:fs\";\nexport const ai",
    );
    try project_tests.handler_edit(
        shell,
        dir,
        "src/summarize.ts",
        "// timeout 30s",
        "// timeout 10m",
    );
}

fn browse(shell: *Shell, project: []const u8, port: u16, page: []const u8) !void {
    try shell.exec("node {run} {page} {base} {answers}", .{
        .run = "packages/client/test/recipe_chaining_actions.js",
        .page = page,
        .base = try shell.fmt("http://localhost:{d}", .{port}),
        .answers = try shell.fmt("{s}/answers", .{project}),
    });
}
