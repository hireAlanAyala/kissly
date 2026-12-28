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
//! And the first second (`framework/first_start.zig`): who asks for a page
//! before the handlers are ready is held and gets it, not the failure
//! page; and handlers that are not ready in the time a start has end it,
//! with their own error last.
//!
//! Called by a test of `project_tests.zig` that has built a project: a
//! build of its own would cost the gate a compile.

const std = @import("std");
const assert = std.debug.assert;
const paths = @import("framework/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const package = "tigerweb/node";
const script = package ++ "/src/bin/tigerweb-sidecar.ts";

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
    try slow_starts(shell, project, site, run);

    // In a folder that is not the project's, by the program's whole path.
    const program = "tigerweb/bin/tiger-web";
    try std.testing.expect(std.mem.startsWith(u8, run, program ++ " "));
    const elsewhere = try shell.fmt("{s}/{s}", .{ project, run });
    try refused(shell, site, elsewhere, try shell.fmt("error: the server was started in {s}, " ++
        "which is not in a project\n" ++
        "  = why: it runs the project's handlers from the project's folder: no page could be " ++
        "answered\n" ++
        "  = help: `cd` to the project's folder first, the one with .tigerweb in it " ++
        "(systemd: WorkingDirectory=). Nothing was changed\n", .{site}));

    // In the project's, of which a part was not copied.
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.rename(package, package ++ "-taken");
    defer dir.rename(package ++ "-taken", package) catch {};

    try refused(shell, project, run, try shell.fmt("error: the framework's package is not " ++
        "in {s}\n" ++
        "  = why: the server runs the project's handlers with " ++ script ++ ", and it is " ++
        "not there: no page could be answered\n" ++
        "  = help: build the project there with `tiger-web build`, which writes it. A copy " ++
        "of a built project needs all of its tigerweb/. Nothing was changed\n", .{project}));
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
/// same time, and two of them take all of it.
fn slow_starts(shell: *Shell, project: []const u8, site: []const u8, command: []const u8) !void {
    const arena = shell.arena.allocator();
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // The built copy, which is what a server's handlers are loaded from.
    const handler = "tigerweb/run/src/list_items.ts";
    const source = try dir.readFileAlloc(arena, handler, 64 * 1024);
    try dir.writeFile(.{
        .sub_path = handler,
        .data = try shell.fmt("{s}{s}", .{ source, handler_slow }),
    });
    defer dir.writeFile(.{ .sub_path = handler, .data = source }) catch {};
    defer dir.deleteFile("later.txt") catch {};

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

            try shell.exec("{cli} create {data}", .{ .cli = project_tests.cli_exe, .data = data });
        }
        const run = try std.mem.replaceOwned(u8, arena, command, site, data);
        server.* = try Slow.start(shell, project, run, kind);
        servers_count += 1;
    }

    // One that fails and then works: the caller who came meanwhile was
    // held, and gets the page.
    const later = &servers[0];
    const caller = try std.net.tcpConnectToHost(arena, "127.0.0.1", later.port);
    defer caller.close();

    try caller.writeAll("GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
    for (0..1000) |_| {
        const log = try later.log(arena);
        if (std.mem.indexOf(u8, log, "did not start: they are started again") != null) break;
        std.time.sleep(10 * std.time.ns_per_ms);
    } else return error.TheFailureWasNeverSaid;
    const held = try later.log(arena);
    try std.testing.expectEqual(null, std.mem.indexOf(u8, held, "listening on 127."));
    try dir.writeFile(.{ .sub_path = "later.txt", .data = "" });
    const page = try caller.reader().readAllAlloc(arena, 1 << 20);
    errdefer std.debug.print("\n--- the held caller's page ---\n{s}\n", .{page});
    try std.testing.expect(std.mem.indexOf(u8, page, "No items yet") != null);
    try std.testing.expect(std.mem.indexOf(u8, try later.log(arena), "listening on 127.") != null);

    // Two that never do: the server ends by itself, at its limit, and the
    // last it says is why.
    const first = "error: the server stopped, because your handlers were not ready 30 s after " ++
        "its start\n  = why: without them it can answer no page. ";
    for (servers[1..], [_][2][]const u8{
        .{ "Their process runs, and has not said that it is ready\n", "" },
        .{ "They were started again", "threw as it loaded: Error: no key for the payments" },
    }) |*server, words| {
        const term = try ended_wait(server, &timer);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, term);
        const log = try server.log(arena);
        const last = log[std.mem.indexOf(u8, log, first) orelse return error.NotSaid ..];
        try std.testing.expect(std.mem.startsWith(u8, last[first.len..], words[0]));
        try std.testing.expectEqual(null, std.mem.indexOf(u8, log, "listening on 127."));
        if (words[1].len == 0) continue;
        // Its own error: once in the whole log, in the last words.
        try std.testing.expectEqual(1, std.mem.count(u8, log, words[1]));
        try std.testing.expect(std.mem.indexOf(u8, last, "\nerror: a handler file threw as it " ++
            "loaded: Error: no key for the payments\n") != null);
        // The developer's own file, not the built copy that ran.
        try std.testing.expect(std.mem.indexOf(u8, last, "  --> src/list_items.ts:") != null);
    }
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
    try shell.pushd(folder);
    defer shell.popd();

    const line = try shell.fmt("exec timeout --signal=KILL 10 {s}", .{command});
    const result = try shell.exec_raw("sh -c {line}", .{ .line = line });
    errdefer std.debug.print("\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(words, result.stderr);
    try std.testing.expectEqualStrings("", result.stdout);
}
