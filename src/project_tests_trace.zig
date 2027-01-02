//! Project tests: `kissly trace` on a project whose actions run in a
//! program of their own. The server writes other lines for such an
//! action than for one compiled into it, as the shop's are, which
//! `integration_tests.zig` traces: the file is read back here too.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

test "scaffolded project: a trace of its requests ends in its summary" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();

    var tracing = std.process.Child.init(&.{
        project_tests.cli_exe,
        "trace",
        try shell.fmt("--port={d}", .{dev.port}),
        "--seconds=2",
    }, arena);
    tracing.cwd = project;
    tracing.env_map = &shell.env;
    tracing.stdin_behavior = .Ignore;
    tracing.stdout_behavior = .Pipe;
    tracing.stderr_behavior = .Pipe;
    try tracing.spawn();
    errdefer _ = tracing.kill() catch {};

    // It says on stderr that the server has begun, after where it connects.
    var line_buffer: [1024]u8 = undefined;
    const words = tracing.stderr.?.reader();
    for (0..8) |_| {
        const line = try words.readUntilDelimiter(&line_buffer, '\n');
        if (std.mem.startsWith(u8, line, "started: /")) break;
    } else return error.TheTraceNeverBegan;

    // Two pages while it is traced.
    try (try dev.request(.GET, "/", null)).expect_ok();
    try (try dev.request(.GET, "/", null)).expect_ok();

    var out: std.ArrayListUnmanaged(u8) = .{};
    var err: std.ArrayListUnmanaged(u8) = .{};
    try tracing.collectOutput(arena, &out, &err, 64 * 1024);
    const term = try tracing.wait();
    errdefer std.debug.print("stdout:\n{s}\nstderr:\n{s}\n", .{ out.items, err.items });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
    try std.testing.expect(std.mem.startsWith(u8, out.items, "trace    /"));
    try std.testing.expect(std.mem.indexOf(u8, out.items, "render list_items ") != null);
}
