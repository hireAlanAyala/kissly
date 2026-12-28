//! Project tests: the recipe "Ask, don't trust".
//!
//! `examples/recipes/ask-dont-trust`, the app the code of
//! `site/docs/recipes/ask-dont-trust.md` is from (`docs_check.zig` holds
//! the two together), in a scaffolded project under `dev`: a message
//! that is true, one that is false, one that comes twice, and one that
//! never comes. No browser: its caller is a bank.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/recipes/ask-dont-trust";

test "recipe: a bank's message is a reason to ask, and one that is lost is asked about" {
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
        .stdout = "3 tests passed, 26 steps\n" ++
            "never reached  payment_answered settled\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });

    const paid = "/orders/" ++ "a" ** 32;
    const declined = "/orders/" ++ "b" ** 32;
    const open = "/orders/" ++ "c" ** 32;
    const lost = "/orders/" ++ "d" ** 32;
    {
        var dev = try project_tests.ProjectServer.start(shell, project);
        defer dev.stop();

        try send(&dev, paid, "{\"charge\":\"paid-1\"}");
        try send(&dev, declined, "{\"charge\":\"declined-1\"}");
        try send(&dev, open, "{\"charge\":\"open-1\"}");
        try send(&dev, lost, "{\"charge\":\"paid-2\"}");
        for ([_][]const u8{ paid, declined, open, lost }) |order| {
            try dev.wait_until_body(.GET, order, ">charging<");
        }

        // It says "paid" of an open charge, and names one there is not.
        try send(&dev, "/bank", "{\"charge\":\"open-1\",\"status\":\"succeeded\"}");
        try send(&dev, "/bank", "{\"charge\":\"nobody's\",\"status\":\"succeeded\"}");
        try send(&dev, "/bank", "{\"charge\":\"paid-1\"}");
        try send(&dev, "/bank", "{\"charge\":\"paid-1\"}");
        try send(&dev, "/bank", "{\"charge\":\"declined-1\",\"status\":\"succeeded\"}");
        try dev.wait_until_body(.GET, paid, ">paid<");
        try dev.wait_until_body(.GET, declined, ">declined<");
        // One more after they are settled: nobody is asked.
        try send(&dev, "/bank", "{\"charge\":\"paid-1\"}");
        // The bank answers in 100 ms, and was asked about the open one
        // before the others.
        std.time.sleep(std.time.ns_per_s);
        try dev.wait_until_body(.GET, open, ">charging<");
        try dev.wait_until_body(.GET, lost, ">charging<");
        try project_tests_types.check(shell, project);
    }

    // No message ever came: the cron asks, sooner than in the recipe.
    try project_tests.handler_edit(shell, dir, "src/ask_again.ts", "// every 1m", "// every 1s");
    try project_tests.handler_edit(shell, dir, "src/ask_again.ts", "?1 - 60000", "?1 - 1000");
    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_body(.GET, lost, ">paid<");
    try dev.wait_until_body(.GET, open, ">charging<");
    try dev.wait_until_body(.GET, declined, ">declined<");
}

fn send(dev: *const project_tests.ProjectServer, path: []const u8, body: []const u8) !void {
    const response = try dev.request(.POST, path, body);
    try response.expect_ok();
}
