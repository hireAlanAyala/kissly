//! Project tests: what a person sees of their handlers' mistakes. Under
//! `kissly dev` one failure is one line of the log, the server's, and the
//! handlers' process does not say it a second time. Under `kissly check`
//! what a handler printed is shown beside the test that failed, and the
//! help of a line not understood names the project's own actions.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const check = @import("project_tests_check.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const create = "src/create_item.ts";
const item = "/items/0123456789abcdef0123456789abcdef";

test "scaffolded project: dev says a failure once" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try source_change(shell, dir, "ctx.data.name === \"\"", "ctx.data.nme.length === 0");
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const failed = try dev.request(.POST, item, "{\"name\":\"Milk\"}");
    try failed.expect_failure(.failed);
    const reason = "Cannot read properties of undefined (reading 'length')";
    try dev.wait_until_log_count(reason, 1);
    // One more request, answered after anything the first left to say.
    try (try dev.request(.GET, "/", null)).expect_ok();
    const log = try dev.log_read();
    errdefer std.debug.print("{s}\n", .{log});
    try std.testing.expectEqual(1, std.mem.count(u8, log, reason));
    try std.testing.expectEqual(1, std.mem.count(u8, log, "error[sidecar_failed]"));
}

test "scaffolded project: check shows what a handler printed, where a test fails" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    const check_name = "  if (ctx.data.name === \"\")";
    // It prints, and throws for one name. What a file prints as it loads
    // is of no step.
    try source_change(shell, dir, check_name, "  console.log(\"name:\", ctx.data.name);\n" ++
        "  if (ctx.data.name === \"Salt\") throw new Error(\"no salt\");\n" ++ check_name);
    try source_change(shell, dir, "// [route]", "console.log(\"loaded\");\n\n// [route]");
    try dir.makeDir("tests");
    const milk = "ann POST /items/$milk {\"name\": \"Milk\"}\n    -> create_item ";
    const cases = [_]struct { []const u8, u8, []const []const u8 }{
        .{ milk ++ "ok\n", 0, &.{"1 test passed"} },
        .{ milk ++ "name_missing\n", 1, &.{"\n  = printed: name: Milk\n"} },
        .{
            "ann POST /items/$salt {\"name\": \"Salt\"}\n    -> create_item ok\n",
            1,
            &.{ "= create_item: [handle] .create_item: no salt", "\n  = printed: name: Salt\n" },
        },
        .{
            "ann POST /items/$milk {\"name\": \"Milk\"}\n",
            2,
            &.{"`-> create_item ok`; its statuses: name_missing, name_too_long, ok\n"},
        },
    };
    try shell.pushd(project);
    defer shell.popd();

    for (cases) |case| {
        const text = try shell.fmt("test: an item\n{s}", .{case[0]});
        try dir.writeFile(.{ .sub_path = "tests/item.test", .data = text });
        const result = try shell.exec_raw("{cli} check tests/item.test", .{
            .cli = project_tests.cli_exe,
        });
        errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = case[1] }, result.term);
        const said = try shell.fmt("{s}{s}", .{ result.stdout, result.stderr });
        for (case[2]) |words| try std.testing.expect(std.mem.indexOf(u8, said, words) != null);
        // A test that passes has nothing to show, and one failure is said
        // once.
        const printed = std.mem.count(u8, said, "= printed:");
        try std.testing.expectEqual(@as(usize, if (case[1] == 1) 1 else 0), printed);
        try std.testing.expect(std.mem.count(u8, said, "no salt") <= 1);
        try std.testing.expect(std.mem.indexOf(u8, said, "loaded") == null);
    }
}

fn source_change(shell: *Shell, dir: std.fs.Dir, from: []const u8, to: []const u8) !void {
    const arena = shell.arena.allocator();
    const source = try dir.readFileAlloc(arena, create, 1 << 20);
    try dir.writeFile(.{
        .sub_path = create,
        .data = try check.replaced(arena, source, from, to),
    });
}
