//! Project tests: a built TypeScript project's first start, by the words
//! the program itself says.
//!
//! `create` says a command that runs the site. It is run here as it is
//! said, and a page has to be the project's: it was once said without what
//! runs the handlers, and whoever followed it had a site where every page
//! failed. Then the same command in the wrong folder, and in the right one
//! without the framework's package: each is refused once and ends, where
//! Node's own error was printed at every retry. (Without the project's own
//! packages: `integration_tests.zig`, as here the repository's are found.)
//!
//! And the first second (`dte/first_start.zig`): who asks for a page
//! before the handlers are ready is held and gets it, not the failure
//! page; and handlers that are not ready in the time a start has end it.
//! Their own error is in the log from the first time they failed.
//!
//! And what else a machine that is not the builder's meets: a Node that is
//! too old, which the server names before it starts anything, and the
//! program itself, in which nothing says who built it.
//!
//! Called by a test of `project_tests.zig` that has built a project: a
//! build of its own would cost the gate a compile.

const std = @import("std");
const assert = std.debug.assert;
const paths = @import("dte/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");
const ProjectServer = project_tests.ProjectServer;

const package = "framework/node";
const script = package ++ "/js/bin/framework-sidecar.js";

pub fn check(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const site = try shell.fmt("{s}-site", .{project});
    defer std.fs.cwd().deleteTree(site) catch {};

    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    defer shell.env.remove("SECRET_KEY");

    const command = blk: {
        try shell.pushd(project);
        defer shell.popd();

        const output = try shell.exec_stdout("{cli} create --data={site}", .{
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
    const typed = try std.mem.replaceOwned(u8, arena, command, port_said, " --port=0 ");
    // It names the program as it was typed to `create`. On the server's
    // machine that is the project's server, and the rest is the same.
    const cli = project_tests.cli_exe;
    const program = "framework/bin/server";
    try std.testing.expect(std.mem.startsWith(u8, typed, cli));
    try std.testing.expect(std.mem.startsWith(u8, typed[cli.len..], " start "));
    const run = try shell.fmt("{s}{s}", .{ program, typed[cli.len..] });
    try builder_not_named(shell, project);
    try node_refused(shell, project, run);
    try serves(shell, project, site, typed);
    try slow_starts(shell, project, site, run);

    // In a folder that is not the project's, by the program's whole path.
    const elsewhere = try shell.fmt("{s}/{s}", .{ project, run });
    try refused(shell, site, elsewhere, try shell.fmt("error[project_missing]: the server was " ++
        "started in {s}, which is not in a project\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: it runs the project's handlers from the project's folder: no page could be " ++
        "answered\n" ++
        "  = help: `cd` to the project's folder first, the one with .framework in it (systemd: " ++
        "WorkingDirectory=)\n", .{site}));

    // In the project's, of which a part was not copied.
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.rename(package, package ++ "-taken");
    defer dir.rename(package ++ "-taken", package) catch {};

    try refused(shell, project, run, try shell.fmt("error[package_missing]: the framework's " ++
        "package is not in {s}\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: the server runs the project's handlers with " ++ script ++
        ", and it is not there: no page could be answered\n" ++
        "  = help: build the project there with `kissly build`, which writes it. A copy of a " ++
        "built project needs all of its framework/\n", .{project}));
}

/// The program that is handed out, and the server it built, hold no path of
/// this machine and say which release they are of.
fn builder_not_named(shell: *Shell, project: []const u8) !void {
    const arena = shell.arena.allocator();
    const server = try shell.fmt("{s}/framework/bin/server", .{project});
    const root = try std.fs.cwd().realpathAlloc(arena, ".");
    const folders = [_][]const u8{
        // The repository's, which the CLI is compiled in, and what this
        // server was compiled from and with.
        root,
        project,
        shell.env.get("KISSLY_CACHE").?,
        std.fs.path.dirname(project_tests.zig_exe).?,
        std.posix.getenv("HOME") orelse root,
    };
    for ([_][]const u8{ project_tests.cli_exe, server }) |program_path| {
        const program = try std.fs.cwd().readFileAlloc(arena, program_path, 1 << 30);
        for (folders) |folder| {
            try std.testing.expect(folder.len > 1);
            const found = std.mem.indexOf(u8, program, folder) orelse continue;
            std.debug.print("\n{s} holds, at {d}: {s}\n", .{
                program_path, found, program[found..@min(program.len, found + 200)],
            });
            return error.TheBuilderIsNamed;
        }
        // The names in their place: the debugging data is still there.
        try std.testing.expect(std.mem.indexOf(u8, program, "/kissly//") != null);
    }

    const cli_said = try shell.exec_stdout("{cli} --version", .{ .cli = project_tests.cli_exe });
    try std.testing.expect(std.mem.startsWith(u8, cli_said, "kissly 0.1.0 ("));
    const server_said = try shell.exec_stdout("{server} --version", .{ .server = server });
    try std.testing.expectEqualStrings(cli_said, server_said);
}

/// A server whose PATH has an old Node, and one whose PATH has none, say so
/// once and change nothing.
fn node_refused(shell: *Shell, project: []const u8, command: []const u8) !void {
    const folder = try shell.fmt("{s}-node", .{project});
    try std.fs.cwd().makePath(folder);
    defer std.fs.cwd().deleteTree(folder) catch {};

    const path = shell.env.get("PATH").?;
    const path_kept = try shell.arena.allocator().dupe(u8, path);
    defer shell.env.put("PATH", path_kept) catch unreachable;

    const why = "  = saved: nothing was changed\n" ++
        "  = why: the project's handlers run in Node.js, of version 22 or later: no " ++
        "page could be answered\n";
    const rest = " where the server finds it, as /usr/bin/node. A service " ++
        "has a PATH of its own, so the `node` of your terminal can be another. Its PATH is {s}. " ++
        "framework/guide/on-the-internet.md has the commands\n";
    // The shell itself is found by its whole path.
    const run = try shell.fmt("PATH={s} {s}", .{ folder, command });
    try refused_by(shell, project, run, try shell.fmt("error[node_missing]: the server finds no " ++
        "`node` to run your handlers with\n" ++ why ++ "  = help: install it" ++ rest, .{folder}));

    const node = try shell.fmt("{s}/node", .{folder});
    const file = try std.fs.cwd().createFile(node, .{ .mode = 0o755 });
    try file.writeAll("#!/bin/sh\necho v18.19.1\n");
    file.close();
    try refused_by(shell, project, run, try shell.fmt("error[node_old]: node v18.19.1 is too " ++
        "old to run your handlers\n" ++ why ++ "  = help: install a newer one" ++ rest, .{folder}));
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

    port = try port_wait(arena, port_path);
    // The first request, at once: the handlers have not loaded yet.
    const page = try shell.http_get(try shell.fmt("http://127.0.0.1:{d}/", .{port}), .{});
    errdefer std.debug.print("\n--- the first page ---\n{s}\n", .{page});
    try std.testing.expect(std.mem.indexOf(u8, page, "No items yet") != null);
}

/// The port the server says as soon as it is its own.
fn port_wait(arena: std.mem.Allocator, port_path: []const u8) !u16 {
    for (0..3000) |_| {
        const text = std.fs.cwd().readFileAlloc(arena, port_path, 1 << 20) catch "";
        if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
            return std.fmt.parseInt(u16, text[0..end], 10);
        }
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    return error.ThePortWasNeverSaid;
}

/// What a handler file does as it loads, by the variable its server was
/// started with: throws, never ends, or throws until a file is there. And
/// it prints: the port is the first line of the output all the same.
const handler_slow =
    \\
    \\import { existsSync } from "node:fs";
    \\console.log("a handler file loads");
    \\const slow = process.env["SLOW_START"];
    \\if (slow === "never") await new Promise((done) => setTimeout(done, 3_600_000));
    \\if (slow === "throws") throw new Error("no key for the payments");
    \\if (slow === "later" && !existsSync("later.txt")) throw new Error("not there yet");
    \\if (slow === "later" && existsSync("hang.txt")) await new Promise((done) =>
    \\  setTimeout(done, 3_600_000));
    \\
;

const Slow = struct {
    kind: []const u8,
    log_path: []const u8,
    port: u16,
    child: std.process.Child,

    fn start(shell: *Shell, project: []const u8, command: []const u8, kind: []const u8) !Slow {
        const arena = shell.arena.allocator();
        const base = try shell.fmt("{s}-{s}", .{ project, kind });
        const port_path = try shell.fmt("{s}/port", .{base});
        const log_path = try shell.fmt("{s}/log", .{base});
        const line = try shell.fmt("export SLOW_START={s}; exec {s} " ++
            ">\"$0\" 2>\"$1\"", .{ kind, command });
        var child = std.process.Child.init(&.{ "sh", "-c", line, port_path, log_path }, arena);
        child.cwd = project;
        child.env_map = &shell.env;
        child.stdin_behavior = .Ignore;
        try child.spawn();
        errdefer _ = child.kill() catch {};

        const port = try port_wait(arena, port_path);
        return .{ .kind = kind, .log_path = log_path, .port = port, .child = child };
    }

    fn log(slow: *const Slow, arena: std.mem.Allocator) ![]const u8 {
        return std.fs.cwd().readFileAlloc(arena, slow.log_path, 1 << 20);
    }
};

/// Handlers that are not ready soon, three servers at once: each has the
/// same time, and two of them take all of it; and then, on the third,
/// which serves, the process started in place of one that ended.
fn slow_starts(shell: *Shell, project: []const u8, site: []const u8, command: []const u8) !void {
    const arena = shell.arena.allocator();
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const handler = "src/list_items.ts";
    const source = try dir.readFileAlloc(arena, handler, 64 * 1024);
    try dir.writeFile(.{
        .sub_path = handler,
        .data = try shell.fmt("{s}{s}", .{ source, handler_slow }),
    });
    defer dir.writeFile(.{ .sub_path = handler, .data = source }) catch {};

    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
    }
    defer dir.deleteFile("later.txt") catch {};
    defer dir.deleteFile("hang.txt") catch {};

    var servers: [3]Slow = undefined;
    var servers_count: u32 = 0;
    defer for (servers[0..servers_count]) |*server| {
        _ = server.child.kill() catch {};
        paths.shared_memory_remove(server.port);
        std.fs.cwd().deleteTree(std.fs.path.dirname(server.log_path).?) catch {};
    };
    errdefer for (servers[0..servers_count]) |*server| {
        std.debug.print("\n--- log, {s} ---\n{s}\n", .{ server.kind, server.log(arena) catch "" });
    };

    var timer = try std.time.Timer.start();
    for ([_][]const u8{ "later", "never", "throws" }, &servers) |kind, *server| {
        const data = try shell.fmt("{s}-{s}", .{ project, kind });
        {
            try shell.pushd(project);
            defer shell.popd();

            try shell.exec("{cli} create --data={data}", .{
                .cli = project_tests.cli_exe,
                .data = data,
            });
        }
        const run = try std.mem.replaceOwned(u8, arena, command, site, data);
        server.* = try Slow.start(shell, project, run, kind);
        servers_count += 1;
    }

    // Why it failed is in the log at once, whole, with the file and line:
    // whoever updates a site looks in its first seconds.
    const throws = &servers[2];
    const reason = "threw as it loaded: Error: no key for the payments\n  --> src/list_items.ts:";
    while (std.mem.indexOf(u8, try throws.log(arena), reason) == null) {
        if (timer.read() > 20 * std.time.ns_per_s) return error.TheReasonWasNotSaidAtOnce;
        std.time.sleep(10 * std.time.ns_per_ms);
    }

    // And one whose process runs and never says that it is ready.
    const waits = "the project's handlers are not ready after 5 s: their process runs, and " ++
        "has not failed.";
    while (std.mem.indexOf(u8, try servers[1].log(arena), waits) == null) {
        if (timer.read() > 20 * std.time.ns_per_s) return error.TheWaitWasNotSaid;
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    try std.testing.expectEqual(null, std.mem.indexOf(u8, try throws.log(arena), waits));

    // One that fails and then works: the caller who came meanwhile was
    // held, and gets the page.
    const later = &servers[0];
    const caller = try std.net.tcpConnectToHost(arena, "127.0.0.1", later.port);
    defer caller.close();

    try caller.writeAll("GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
    for (0..1000) |_| {
        const log = try later.log(arena);
        if (std.mem.indexOf(u8, log, "they are started again, until 30 s") != null) break;
        std.time.sleep(10 * std.time.ns_per_ms);
    } else return error.TheFailureWasNeverSaid;
    const held = try later.log(arena);
    try std.testing.expectEqual(null, std.mem.indexOf(u8, held, "listening on 127."));
    try dir.writeFile(.{ .sub_path = "later.txt", .data = "" });
    const page = try caller.reader().readAllAlloc(arena, 1 << 20);
    errdefer std.debug.print("\n--- the held caller's page ---\n{s}\n", .{page});
    try std.testing.expect(std.mem.indexOf(u8, page, "No items yet") != null);
    try std.testing.expect(std.mem.indexOf(u8, try later.log(arena), "listening on 127.") != null);

    // Its process ends, and the one started in its place hangs as it
    // loads: looked at once the other two have taken their time.
    try dir.writeFile(.{ .sub_path = "hang.txt", .data = "" });
    const served = try ProjectServer.processes_of_role(shell, later.child.id, "requests");
    try std.testing.expectEqual(@as(usize, 1), served.len);
    try std.posix.kill(served[0], std.posix.SIG.KILL);

    // Two that never do: the server ends by itself, at its limit, and the
    // last it says is why.
    const first = "error[handlers_late]: the server stopped, because your handlers were not " ++
        "ready 30 s after its start\n" ++
        "  = saved: no table was changed: the version before this one starts on the data as it " ++
        "is\n";
    for (servers[1..], [_][2][]const u8{
        .{ "  = why: without them it can answer no page. Their process runs, and has not said " ++
            "that it is ready\n", "" },
        .{ "  = cause: ", "threw as it loaded: Error: no key for the payments" },
    }) |*server, words| {
        const term = try ended_wait(server, &timer);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, term);
        const log = try server.log(arena);
        const last = log[std.mem.indexOf(u8, log, first) orelse return error.NotSaid ..];
        try std.testing.expect(std.mem.startsWith(u8, last[first.len..], words[0]));
        try std.testing.expectEqual(null, std.mem.indexOf(u8, log, "listening on 127."));
        if (words[1].len == 0) continue;
        // Its own error: whole once, however often it was started, and in
        // the last words in a line, with the developer's own file and not
        // the built copy that ran.
        try std.testing.expectEqual(1, std.mem.count(u8, log, reason));
        try std.testing.expectEqual(2, std.mem.count(u8, log, words[1]));
        try std.testing.expect(std.mem.indexOf(u8, last, "error[handlers_threw]: a handler file " ++
            "threw as it loaded: Error: no key for the payments --> src/list_items.ts:") != null);
    }
    try hung_replaced(shell, dir, later, served[0], &timer);
}

/// The process that hangs, started by a server that serves, holds its
/// place for 30 s and no longer: it is killed, and the next, which
/// starts, serves. It hung for as long as the server ran.
fn hung_replaced(
    shell: *Shell,
    dir: std.fs.Dir,
    server: *Slow,
    served: std.posix.pid_t,
    timer: *std.time.Timer,
) !void {
    const arena = shell.arena.allocator();
    const hung = try ProjectServer.processes_of_role(shell, server.child.id, "requests");
    try std.testing.expectEqual(@as(usize, 1), hung.len);
    try std.testing.expect(hung[0] != served);
    try dir.deleteFile("hang.txt");

    const killed = "error[handlers_late]: sidecar (role=requests): not ready 30 s after its " ++
        "start: it runs and has not failed. Killed, and started again";
    while (std.mem.indexOf(u8, try server.log(arena), killed) == null) {
        if (timer.read() > 90 * std.time.ns_per_s) return error.TheHungProcessWasKept;
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    while (true) {
        const caller = try std.net.tcpConnectToHost(arena, "127.0.0.1", server.port);
        defer caller.close();

        try caller.writeAll("GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
        const page = try caller.reader().readAllAlloc(arena, 1 << 20);
        if (std.mem.indexOf(u8, page, "No items yet") != null) break;
        if (timer.read() > 120 * std.time.ns_per_s) return error.TheNextNeverServed;
        std.time.sleep(100 * std.time.ns_per_ms);
    }
    std.posix.kill(hung[0], 0) catch |err| {
        return std.testing.expectEqual(error.ProcessNotFound, err);
    };
    return error.TheHungProcessRuns;
}

/// The server's end, within a minute of `timer`, and no sooner than its
/// limit.
fn ended_wait(server: *Slow, timer: *std.time.Timer) !std.process.Child.Term {
    while (timer.read() < 60 * std.time.ns_per_s) {
        std.posix.kill(server.child.id, 0) catch unreachable; // Not reaped.
        var info: std.posix.siginfo_t = undefined;
        const flags = std.posix.W.EXITED | std.posix.W.NOWAIT | std.posix.W.NOHANG;
        info.fields.common.first.piduid.pid = 0;
        const id = server.child.id;
        assert(std.os.linux.waitid(.PID, id, &info, flags) == 0);
        if (info.fields.common.first.piduid.pid == id) {
            try std.testing.expect(timer.read() > 25 * std.time.ns_per_s);
            return server.child.wait();
        }
        std.time.sleep(50 * std.time.ns_per_ms);
    }
    return error.TheServerNeverStopped;
}

/// The command ends with 1, and says `words` and nothing else.
fn refused(shell: *Shell, folder: []const u8, command: []const u8, words: []const u8) !void {
    return refused_by(shell, folder, try shell.fmt("exec {s}", .{command}), words);
}

/// As `refused`, of a line of the shell's.
fn refused_by(shell: *Shell, folder: []const u8, command: []const u8, words: []const u8) !void {
    try shell.pushd(folder);
    defer shell.popd();

    const result = try shell.exec_raw("timeout --signal=KILL 10 sh -c {line}", .{
        .line = command,
    });
    errdefer std.debug.print("\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(words, result.stderr);
    try std.testing.expectEqualStrings("", result.stdout);
}
