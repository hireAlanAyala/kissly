//! Project tests: a built TypeScript project's first start, by the words
//! the program itself says.
//!
//! `create` says a command that runs the site. It is run here as it is
//! said, and a page has to be the project's: it was said without the
//! command that runs the handlers, and whoever followed it had a site
//! where every page failed. Then the same command in the wrong folder,
//! and in the right one without the framework's package: each is refused
//! once and ends, where Node's own error was printed at every retry.
//!
//! Called by a test of `project_tests.zig` that has built a project: a
//! build of its own would cost the gate a compile.

const std = @import("std");
const assert = std.debug.assert;
const paths = @import("framework/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const package = "node_modules/tigerweb-node";
const script = package ++ "/src/bin/tigerweb-sidecar.ts";
const why = "  = why: the command after -- is run in the folder the server is started in, and " ++
    "there is no " ++ script ++ " in it: no page could be answered\n";

pub fn check(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const site = try shell.fmt("{s}-site", .{project});
    defer std.fs.cwd().deleteTree(site) catch {};

    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    defer shell.env.remove("SECRET_KEY");

    const command = blk: {
        try shell.pushd(project);
        defer shell.popd();

        const output = try shell.exec_stdout("{cli} create {site}", .{
            .cli = project_tests.cli_exe,
            .site = site,
        });
        const said = std.mem.trimRight(u8, output, "\n");
        // Its last line.
        break :blk std.mem.trim(u8, said[std.mem.lastIndexOfScalar(u8, said, '\n').?..], "\n ");
    };
    errdefer std.debug.print("\n`create` said: {s}\n", .{command});
    // A port that is free, and else as it is.
    const port_said = " --port=3000 ";
    try std.testing.expectEqual(1, std.mem.count(u8, command, port_said));
    const arena = shell.arena.allocator();
    const run = try std.mem.replaceOwned(u8, arena, command, port_said, " --port=0 ");
    try serves(shell, project, site, run);

    // In a folder that is not the project's, by the program's whole path.
    const program = "tigerweb/bin/tiger-web";
    try std.testing.expect(std.mem.startsWith(u8, run, program ++ " "));
    const elsewhere = try shell.fmt("{s}/{s}", .{ project, run });
    try refused(shell, site, elsewhere, try shell.fmt("error: the server was started in {s}, " ++
        "which is not the folder of a built project\n" ++ why ++
        "  = help: `cd` to the project's folder first, the one with tigerweb and node_modules " ++
        "in it (systemd: WorkingDirectory=). Nothing was changed\n", .{site}));

    // In the project's, after an `npm ci`, which takes the package out.
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.rename(package, package ++ "-taken");
    defer dir.rename(package ++ "-taken", package) catch {};

    try refused(shell, project, run, try shell.fmt("error: the framework's package is not " ++
        "installed in {s}\n" ++ why ++
        "  = help: where the project is built: `npm ci`, and then `tiger-web build src/`, which " ++
        "puts the package in after npm has taken it out. A copy of the built project needs its " ++
        "node_modules too. Nothing was changed\n", .{project}));
}

/// The command, run by a shell in `folder`, serves the project's page.
fn serves(shell: *Shell, folder: []const u8, site: []const u8, command: []const u8) !void {
    const arena = shell.arena.allocator();
    const port_path = try shell.fmt("{s}/port", .{site});
    const log_path = try shell.fmt("{s}/log", .{site});
    const line = try shell.fmt("exec {s} >\"$0\" 2>\"$1\"", .{command});
    var child = std.process.Child.init(&.{ "sh", "-c", line, port_path, log_path }, arena);
    child.cwd = folder;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    var port: u16 = 0;
    defer {
        // SIGTERM: the server kills its sidecars first.
        _ = child.kill() catch {};
        if (port != 0) paths.shared_memory_remove(port);
    }
    errdefer {
        const log = std.fs.cwd().readFileAlloc(arena, log_path, 1 << 20) catch "";
        std.debug.print("\n--- log ---\n{s}\n", .{log});
    }

    var page: []const u8 = "";
    for (0..600) |_| {
        std.time.sleep(100 * std.time.ns_per_ms);
        if (port == 0) {
            const text = try std.fs.cwd().readFileAlloc(arena, port_path, 1 << 20);
            const end = std.mem.indexOfScalar(u8, text, '\n') orelse continue;
            port = try std.fmt.parseInt(u16, text[0..end], 10);
        }
        page = try shell.http_get(try shell.fmt("http://127.0.0.1:{d}/", .{port}), .{});
        if (std.mem.indexOf(u8, page, "No items yet") != null) return;
    }
    std.debug.print("\n--- the last page ---\n{s}\n", .{page});
    return error.ThePageNeverCame;
}

/// The command ends with 1, and says `words` and nothing else.
fn refused(shell: *Shell, folder: []const u8, command: []const u8, words: []const u8) !void {
    try shell.pushd(folder);
    defer shell.popd();

    const line = try shell.fmt("exec timeout --signal=KILL 10 {s}", .{command});
    const result = try shell.exec_raw("sh -c {line}", .{ .line = line });
    errdefer std.debug.print("\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(words, result.stderr);
    try std.testing.expectEqualStrings("", result.stdout);
}
