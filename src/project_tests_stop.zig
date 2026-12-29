//! Project tests: the stop of a deployed server (`framework/stop_wait.zig`,
//! `docs/internal/decision-stop.md`).
//!
//! What only real processes show: an update, the server stopped by
//! SIGTERM and the next started on its port and data, while people save.
//! Every save is answered, or was never begun: none is made and its
//! sender left without a word, and none the server took is cut. And the
//! stop's own ends: its limit, with a
//! handler that hangs; a second signal; SIGINT; the port, which takes no
//! caller from the moment the stop is asked.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const stdx = @import("stdx");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");
const stop_wait = @import("framework/stop_wait.zig");

const ProjectServer = project_tests.ProjectServer;
const cli_exe = @import("test_options").cli_exe;
const zig_exe = @import("test_options").zig_exe;

/// A built project and the folder of its deployed data.
const Site = struct {
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,
    data: []const u8,

    fn init(site: *Site, shell: *Shell) !void {
        const project = try project_tests.project_scaffold(shell);
        errdefer std.fs.cwd().deleteTree(project) catch {};

        try shell.env.put("TIGERWEB_ZIG", zig_exe);
        try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
        try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
        {
            try shell.pushd(project);
            defer shell.popd();

            try shell.exec("{cli} build", .{ .cli = cli_exe });
        }
        const data = try shell.fmt("{s}-site", .{project});
        try shell.exec("{project}/tigerweb/bin/tiger-web create --data={data}", .{
            .project = project,
            .data = data,
        });
        site.* = .{
            .shell = shell,
            .project = project,
            .dir = try std.fs.openDirAbsolute(project, .{}),
            .data = data,
        };
    }

    fn deinit(site: *Site) void {
        site.dir.close();
        std.fs.cwd().deleteTree(site.data) catch {};
        std.fs.cwd().deleteTree(site.project) catch {};
    }

    /// A deployed server (no `--development`) on the site's data, on
    /// `port` (0: any), with what it says in deployed.log.
    fn start(site: *Site, port: u16) !ProjectServer {
        const shell = site.shell;
        const arena = shell.arena.allocator();
        site.dir.deleteFile("port.txt") catch {};
        var child = std.process.Child.init(&.{
            "sh",
            "-c",
            "exec ./tigerweb/bin/tiger-web start --address=127.0.0.1 --port=\"$1\" " ++
                "--data=\"$0\" >port.txt 2>>deployed.log",
            site.data,
            try shell.fmt("{d}", .{port}),
        }, arena);
        child.cwd = site.project;
        child.env_map = &shell.env;
        child.stdin_behavior = .Ignore;
        try child.spawn();
        var server: ProjectServer = .{
            .shell = shell,
            .project = site.project,
            .child = child,
            .port = 0,
        };
        for (0..1200) |_| {
            const text = site.dir.readFileAlloc(arena, "port.txt", 64) catch "";
            if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
                server.port = try std.fmt.parseInt(u16, text[0..end], 10);
                assert(port == 0 or port == server.port);
                return server;
            }
            std.time.sleep(100 * std.time.ns_per_ms);
        }
        _ = server.child.?.kill() catch {};
        site.said_print();
        return error.TestUnexpectedResult;
    }

    fn said(site: *Site) []const u8 {
        const arena = site.shell.arena.allocator();
        return site.dir.readFileAlloc(arena, "deployed.log", 1 << 20) catch "";
    }

    fn said_print(site: *Site) void {
        std.debug.print("\nthe servers said:\n{s}\n", .{site.said()});
    }
};

/// The signal is sent to the server, and its end waited for: how it
/// ended, and after how long.
const Ended = struct {
    term: std.process.Child.Term,
    ms: u64,
};

fn signal_and_wait(server: *ProjectServer, signals: []const u8, between_ms: u32) !Ended {
    var timer = try std.time.Timer.start();
    const child = &server.child.?;
    for (signals, 0..) |signal, index| {
        if (index > 0) std.time.sleep(@as(u64, between_ms) * std.time.ns_per_ms);
        try std.posix.kill(child.id, signal);
    }
    const term = try child.wait();
    server.child = null;
    return .{ .term = term, .ms = timer.read() / std.time.ns_per_ms };
}

const Outcome = enum(u8) {
    /// Not sent yet.
    none,
    /// The whole answer came, and says the item was created.
    answered,
    /// No connection: the port took no caller.
    refused,
    /// A connection, and then no whole answer.
    cut,
    /// A whole answer that says something else.
    other,
};

fn address(port: u16) std.net.Address {
    return std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
}

fn request_send(port: u16, request: []const u8, buffer: []u8) !?[]const u8 {
    const socket = std.net.tcpConnectToAddress(address(port)) catch return null;
    defer socket.close();

    const timeout: std.posix.timeval = .{ .sec = 20, .usec = 0 };
    try std.posix.setsockopt(
        socket.handle,
        std.posix.SOL.SOCKET,
        std.posix.SO.RCVTIMEO,
        std.mem.asBytes(&timeout),
    );
    try socket.writeAll(request);
    var received: usize = 0;
    const headers_end = while (true) {
        if (std.mem.indexOf(u8, buffer[0..received], "\r\n\r\n")) |end| break end + 4;
        const count = try socket.read(buffer[received..]);
        if (count == 0) return error.ConnectionClosed;
        received += count;
    };
    const length_name = "\r\nContent-Length: ";
    const length_start = (std.mem.indexOf(u8, buffer[0..headers_end], length_name) orelse
        return error.NoLength) + length_name.len;
    const length_end = std.mem.indexOfScalarPos(u8, buffer, length_start, '\r').?;
    const length = try std.fmt.parseInt(usize, buffer[length_start..length_end], 10);
    if (headers_end + length > buffer.len) return error.TooLong;
    while (received < headers_end + length) {
        const count = try socket.read(buffer[received .. headers_end + length]);
        if (count == 0) return error.ConnectionClosed;
        received += count;
    }
    return buffer[0 .. headers_end + length];
}

const saves_per_saver_max = 8192;
const savers_count = 8;

/// One person who saves an item, and then the next, each on a connection
/// of its own, until told to stop.
const Saver = struct {
    index: u8,
    port: u16,
    done: *std.atomic.Value(bool),
    outcomes: [saves_per_saver_max]Outcome = [_]Outcome{.none} ** saves_per_saver_max,
    count: u32 = 0,
    /// The last answer that said something else, for the failure's words.
    other: [1024]u8 = undefined,
    other_len: u32 = 0,

    fn name(saver: *const Saver, save: u32, buffer: *[16]u8) []const u8 {
        // No name is a part of another: the check finds each by its own.
        return std.fmt.bufPrint(buffer, "s{d}x{d:0>5}e", .{ saver.index, save }) catch unreachable;
    }

    fn run(saver: *Saver) void {
        var buffer: [4096]u8 = undefined;
        var request_buffer: [512]u8 = undefined;
        var body_buffer: [128]u8 = undefined;
        var name_buffer: [16]u8 = undefined;
        while (!saver.done.load(.acquire) and saver.count < saves_per_saver_max) {
            const save = saver.count;
            // An id is not all zero: the saver's part of it starts at 1.
            const body = std.fmt.bufPrint(
                &body_buffer,
                "{{\"id\":\"{x:0>2}{x:0>30}\",\"name\":\"{s}\"}}",
                .{ saver.index + 1, save, saver.name(save, &name_buffer) },
            ) catch unreachable;
            const request = std.fmt.bufPrint(
                &request_buffer,
                "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n" ++
                    "Content-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}",
                .{ body.len, body },
            ) catch unreachable;
            const answer = request_send(saver.port, request, &buffer) catch {
                saver.outcomes[save] = .cut;
                saver.count += 1;
                continue;
            };
            saver.outcomes[save] = if (answer) |bytes|
                (if (std.mem.startsWith(u8, bytes, "HTTP/1.1 200 ") and
                    std.mem.endsWith(u8, bytes, "<p>Created.</p>")) .answered else .other)
            else
                .refused;
            if (saver.outcomes[save] == .other) {
                saver.other_len = @intCast(@min(answer.?.len, saver.other.len));
                stdx.copy_disjoint(
                    .exact,
                    u8,
                    saver.other[0..saver.other_len],
                    answer.?[0..saver.other_len],
                );
            }
            saver.count += 1;
            std.time.sleep(2 * std.time.ns_per_ms);
        }
    }
};

test "scaffolded project: a stop for an update answers every save, or never began it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var site: Site = undefined;
    try site.init(shell);
    defer site.deinit();
    errdefer site.said_print();

    var server = try site.start(0);
    defer server.stop();

    try server.wait_until_body(.GET, "/", "</");
    const port = server.port;

    var done = std.atomic.Value(bool).init(false);
    const savers = try shell.arena.allocator().alloc(Saver, savers_count);
    var threads: [savers_count]std.Thread = undefined;
    for (savers, 0..) |*saver, index| {
        saver.* = .{ .index = @intCast(index), .port = port, .done = &done };
    }
    for (savers, &threads) |*saver, *thread| {
        thread.* = try std.Thread.spawn(.{}, Saver.run, .{saver});
    }
    var joined = false;
    defer if (!joined) {
        done.store(true, .release);
        for (threads) |thread| thread.join();
    };

    // The update, three times over: the server is stopped as a service
    // manager stops it, and the next starts on its port and data.
    for (0..3) |_| {
        std.time.sleep(700 * std.time.ns_per_ms);
        const ended = try signal_and_wait(&server, &.{std.posix.SIG.TERM}, 0);
        try std.testing.expectEqual(
            std.process.Child.Term{ .Signal = std.posix.SIG.TERM },
            ended.term,
        );
        try std.testing.expect(ended.ms < stop_wait.stop_wait_max_ms);
        server = try site.start(port);
        try server.wait_until_body(.GET, "/", "</");
    }
    std.time.sleep(700 * std.time.ns_per_ms);
    done.store(true, .release);
    for (threads) |thread| thread.join();
    joined = true;

    // Every save against the table: answered and there, or never begun
    // and not there.
    var counts = std.enums.EnumArray(Outcome, u32).initFill(0);
    var made_unanswered: u32 = 0;
    var answered_missing: u32 = 0;
    var name_buffer: [16]u8 = undefined;
    for (savers) |*saver| {
        for (saver.outcomes[0..saver.count], 0..) |outcome, save| {
            assert(outcome != .none);
            counts.getPtr(outcome).* += 1;
            const name = saver.name(@intCast(save), &name_buffer);
            const found = try server.request_raw(try shell.fmt("/find?q={s}", .{name}));
            const there = std.mem.indexOf(u8, found, "total=1") != null;
            if (!there) try std.testing.expect(std.mem.indexOf(u8, found, "total=0") != null);
            if (there and outcome != .answered) made_unanswered += 1;
            if (!there and outcome == .answered) answered_missing += 1;
        }
    }
    errdefer std.debug.print(
        "\nsaves: {d} answered, {d} refused at the port, {d} cut, {d} answered otherwise; " ++
            "{d} made and not answered, {d} answered and not made\n",
        .{
            counts.get(.answered), counts.get(.refused), counts.get(.cut),
            counts.get(.other),    made_unanswered,      answered_missing,
        },
    );
    errdefer for (savers) |*saver| {
        if (saver.other_len > 0) std.debug.print("{s}\n", .{saver.other[0..saver.other_len]});
    };
    if (std.process.hasEnvVarConstant("KISSLY_STOP_COUNTS")) return error.TestUnexpectedResult;
    try std.testing.expectEqual(0, made_unanswered);
    try std.testing.expectEqual(0, answered_missing);
    try std.testing.expectEqual(0, counts.get(.other));
    // A save the server took was answered. Not none at all: a caller whose
    // connection the kernel completes between the server's last accept
    // and the closing of its port is reset, a few microseconds an update
    // (`docs/internal/decision-stop.md`). A server that ends at once cuts
    // every save in progress, several an update.
    try std.testing.expect(counts.get(.cut) <= 2);
    // The savers were at work through it: before, between and after.
    try std.testing.expect(counts.get(.answered) > 100);
    // The port said so at once while no server had it.
    try std.testing.expect(counts.get(.refused) > 0);
}

/// A request whose handler never returns, sent and left: its connection,
/// to close.
fn hang_send(port: u16) !std.net.Stream {
    const socket = try std.net.tcpConnectToAddress(address(port));
    errdefer socket.close();

    try socket.writeAll("GET /find?q=hang HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
    // The server has it, and its handler runs.
    std.time.sleep(500 * std.time.ns_per_ms);
    return socket;
}

test "scaffolded project: a stop ends at its limit, at a second signal, and at once for SIGINT" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var site: Site = undefined;
    try site.init(shell);
    defer site.deinit();
    errdefer site.said_print();

    const ended_term: std.process.Child.Term = .{ .Signal = std.posix.SIG.TERM };
    const ended_int: std.process.Child.Term = .{ .Signal = std.posix.SIG.INT };
    const waits = "connections are answered first";
    // What the server says when a wait ran on until the handler was given
    // up on, and when a wait was ended before. Not a time: on a busy
    // machine a process may take a second or two to die.
    const given_up = "response timeout";
    const cut_short = "connections were not done after";
    {
        // A handler that hangs: the stop waits for it, takes no caller
        // meanwhile, and ends within its limit.
        var server = try site.start(0);
        defer server.stop();

        try server.wait_until_body(.GET, "/", "</");
        const hung = try hang_send(server.port);
        defer hung.close();

        try std.posix.kill(server.child.?.id, std.posix.SIG.TERM);
        std.time.sleep(300 * std.time.ns_per_ms);
        try std.testing.expectError(
            error.ConnectionRefused,
            std.net.tcpConnectToAddress(address(server.port)),
        );
        const ended = try signal_and_wait(&server, &.{}, 0);
        try std.testing.expectEqual(ended_term, ended.term);
        try std.testing.expect(ended.ms >= 2_000);
        try std.testing.expect(ended.ms <= stop_wait.stop_wait_max_ms + 1_000);
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), waits));
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), given_up));
        try std.testing.expectEqual(0, std.mem.count(u8, site.said(), cut_short));
    }
    {
        // A second signal ends the wait.
        var server = try site.start(0);
        defer server.stop();

        try server.wait_until_body(.GET, "/", "</");
        const hung = try hang_send(server.port);
        defer hung.close();

        const ended = try signal_and_wait(
            &server,
            &.{ std.posix.SIG.TERM, std.posix.SIG.TERM },
            300,
        );
        try std.testing.expectEqual(ended_term, ended.term);
        try std.testing.expectEqual(2, std.mem.count(u8, site.said(), waits));
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), given_up));
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), cut_short));
    }
    {
        // SIGINT (Ctrl-C) waits for nothing, as ever.
        var server = try site.start(0);
        defer server.stop();

        try server.wait_until_body(.GET, "/", "</");
        const hung = try hang_send(server.port);
        defer hung.close();

        const ended = try signal_and_wait(&server, &.{std.posix.SIG.INT}, 0);
        try std.testing.expectEqual(ended_int, ended.term);
        try std.testing.expectEqual(2, std.mem.count(u8, site.said(), waits));
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), given_up));
        try std.testing.expectEqual(1, std.mem.count(u8, site.said(), cut_short));
    }
}
