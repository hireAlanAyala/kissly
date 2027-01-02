//! Project tests: how `kissly dev` ends.
//!
//! A service manager's stop, a closed terminal and a Ctrl-C reach the
//! server `dev` runs as well as `dev`, and the server may be gone before
//! `dev` has looked. That printed our own stack trace, `error:
//! ServerExited`, to a developer who had only stopped their work.
//!
//! A `dev` that is killed stops nothing itself. Its server went on, with
//! the processes of the handlers, and the next `dev` was refused the
//! database.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_stop = @import("project_tests_stop.zig");
const Shell = @import("shell.zig");
const cli_exe = @import("test_options").cli_exe;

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

/// The processes that run in the project's folder.
fn processes_in(shell: *Shell, project: []const u8) !u32 {
    var all = try std.fs.openDirAbsolute("/proc", .{ .iterate = true });
    defer all.close();

    var count: u32 = 0;
    var entries = all.iterate();
    while (try entries.next()) |entry| {
        _ = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const link = try shell.fmt("{s}/cwd", .{entry.name});
        // Another person's, or gone meanwhile.
        const folder = all.readLink(link, &buffer) catch continue;
        if (std.mem.eql(u8, folder, project)) count += 1;
    }
    return count;
}

/// `dev` is killed, and nothing of it runs on. Another serves then.
fn killed_leaves_nothing(shell: *Shell, project: []const u8) !void {
    for (0..2) |_| {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try dev.wait_until_serving();
        // `dev`, the server, and the process of the handlers with its guard.
        try std.testing.expect(try processes_in(shell, project) >= 4);
        try std.posix.kill(dev.child.?.id, std.posix.SIG.KILL);
        _ = try dev.child.?.wait();
        dev.child = null;

        const poll_ms = 50;
        // A server that answers nobody has nothing to wait for.
        for (0..30 * std.time.ms_per_s / poll_ms) |_| {
            if (try processes_in(shell, project) == 0) break;
            std.time.sleep(poll_ms * std.time.ns_per_ms);
        } else return error.ProcessLeft;
    }
}

test "scaffolded project: a dev that is killed leaves nothing running, and the next one serves" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    try killed_leaves_nothing(shell, project);

    const zig = try shell.fmt("{s}-zig", .{project});
    defer std.fs.cwd().deleteTree(zig) catch {};

    try shell.exec("{cli} new --zig {folder}", .{ .cli = cli_exe, .folder = zig });
    try killed_leaves_nothing(shell, zig);
}

test "scaffolded project: a dev that is stopped tells its server once, and no request is cut" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const hung = try project_tests_stop.hang_send(dev.port);
    defer hung.close();

    try std.posix.kill(dev.child.?.id, std.posix.SIG.TERM);
    const term = try dev.child.?.wait();
    dev.child = null;

    const log = try dev.log_read();
    errdefer std.debug.print("dev said:\n{s}\n", .{log});
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
    // The server waited for the handler until it was given up on, and was
    // not told to end that wait.
    try std.testing.expectEqual(1, std.mem.count(u8, log, project_tests_stop.given_up));
    try std.testing.expectEqual(0, std.mem.count(u8, log, project_tests_stop.cut_short));
}
