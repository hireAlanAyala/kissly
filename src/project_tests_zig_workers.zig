//! A project whose actions are Zig, with a worker
//! (`src/testdata/zig_workers/src/jobs.zig`), under `dev`: the request dispatches the worker, a
//! process of workers runs it and reads the database through the server,
//! and the action it names, or the one of a run that failed, is run with
//! no visitor. A cron beside them (`src/testdata/zig_workers/src/sweep.zig`)
//! marks what was counted.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

test "zig project: a worker's run ends in the action it names, and a failed one in its own" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // A job that is not there: a status its handle chooses by an expression.
    const missing = try dev.request(.GET, "/jobs/000000000000000000000000000000a0", null);
    try missing.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, missing.body, "data-framework-failure") == null);

    const counted = "/jobs/000000000000000000000000000000a1";
    const started = try dev.request(.POST, counted, "{\"text\":\"one two  three\"}");
    try started.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, started.body, "Counting.") != null);
    try dev.wait_until_body(.GET, counted, "<p id=\"job\">counted 3 ");
    // The cron's next run, within a second or two, finds it.
    try dev.wait_until_body(.GET, counted, "<p id=\"job\">counted 3 swept=1 ");

    // The worker returns an error: its run failed, and the failed action
    // is given why.
    const refused = "/jobs/000000000000000000000000000000a2";
    try (try dev.request(.POST, refused, "{\"text\":\"refuse this\"}")).expect_ok();
    try dev.wait_until_body(
        .GET,
        refused,
        "<p id=\"job\">failed 0 swept=0 reason=the worker returned error.TextRefused</p>",
    );
}

// `check` starts the project's program of actions for the worker's own
// code (`packages/zig/src/worker_run.zig`): its read is answered from the
// test's database, and its end is the action the test says.
test "zig project: check runs a worker's own code" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    const checked = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ project_tests.cli_exe, "check" },
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 4 * 1024 * 1024,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ checked.stdout, checked.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, checked.term);
    try std.testing.expect(std.mem.indexOf(u8, checked.stdout, "1 test passed") != null);
    // A machine that lets no program make a network of its own runs no
    // worker, and says so.
    const refused = "note: no worker's own code was run, and workers.txt is as it was: ";
    if (std.mem.indexOf(u8, checked.stderr, refused) != null) return error.SkipZigTest;

    const list = try tmp.dir.readFileAlloc(arena, "workers.txt", 1 << 20);
    errdefer std.debug.print("{s}\n", .{list});
    for ([_][]const u8{
        "\ncount_words  ran  as tests/count.test gave it  {\"text\": \"one two\"}\n",
        "\ncount_words  read  SELECT text, state FROM jobs WHERE id = ?1\n",
        "-> job_counted {\"words\": 2}\n",
    }) |line| try std.testing.expect(std.mem.indexOf(u8, list, line) != null);
    try std.testing.expect(std.mem.indexOf(u8, list, "threw") == null);
}
