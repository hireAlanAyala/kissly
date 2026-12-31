//! Project tests: how `kissly dev` ends.
//!
//! A service manager's stop, a closed terminal and a Ctrl-C reach the
//! server `dev` runs as well as `dev`, and the server may be gone before
//! `dev` has looked. That printed our own stack trace, `error:
//! ServerExited`, to a developer who had only stopped their work.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const End = struct {
    /// Sent to the server alone, the moment before `dev` learns of it.
    signal: u8,
    exit_code: u8,
    /// The log's last line.
    said: []const u8,
};

const ends = [_]End{
    // Somebody stopped it: nothing is wrong, and nothing is said to be.
    .{
        .signal = std.posix.SIG.TERM,
        .exit_code = 0,
        .said = "[dev]     shutting down...",
    },
    .{
        .signal = std.posix.SIG.INT,
        .exit_code = 0,
        .said = "[dev]     shutting down...",
    },
    // It died: said, with no trace of ours.
    .{
        .signal = std.posix.SIG.KILL,
        .exit_code = 1,
        .said = "[server]  ended by signal 9, for what is said above, so dev ends. " ++
            "Everything answered as saved is saved",
    },
};

test "scaffolded project: a server stopped under dev ends dev, and no trace of ours is printed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    for (ends) |end| {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try dev.wait_until_serving();
        // This project's pages have no code of their own: `dev` says at its
        // start, once, what that leaves out (`dte/server_changes.zig`).
        const reload = "is not drawn again after a save: reload it\n";
        try std.testing.expectEqual(1, std.mem.count(u8, try dev.log_read(), reload));
        const server = (try dev.dev_server_pid()).?;
        try std.posix.kill(server, end.signal);
        const term = try dev.child.?.wait();
        dev.child = null;

        const log = std.mem.trimRight(u8, try dev.log_read(), "\n");
        errdefer std.debug.print("signal {d}:\n{s}\n", .{ end.signal, log });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = end.exit_code }, term);
        try std.testing.expect(std.mem.endsWith(u8, log, end.said));
        try std.testing.expectEqual(null, std.mem.indexOf(u8, log, ".zig:"));
        try std.testing.expectEqual(null, std.mem.indexOf(u8, log, "error["));
    }
}
