//! Integration tests for kissly. Although the term is not particularly
//! well-defined, here it means a specific thing — borrowing TB's framing
//! (`tigerbeetle/src/integration_tests.zig`):
//!
//!   * the test binary itself doesn't contain any code from kissly,
//!   * but it has access to a pre-built `./kissly` binary.
//!
//! All testing is done by interacting with a separate kissly process.
//!
//! This is the **CLI/binary boundary** test layer. Handler-pipeline coverage
//! belongs in `src/sim.zig` and `src/state_machine_tests.zig` — those run
//! against the native Zig handlers deterministically. The shape here matches
//! TB's: small, scenario-light, asserts only properties that can't be
//! reached through the in-process sim (the binary boots, listens, serves
//! one happy-path request, exits cleanly).

const std = @import("std");
const paths = @import("dte/testing/paths.zig");
/// `data_folder.zig`'s `sidecar_socket_name` and `socket_folder_max`,
/// written again: that file brings the database with it, which this
/// binary does not link. A value that differs fails the tests that use
/// it, which expect the server's own words.
const sidecar_socket_name = "site.db.sock";
const socket_folder_max = 94;
const PortHeld = @import("dte/testing/port_held.zig").PortHeld;
const builtin = @import("builtin");
const assert = std.debug.assert;

const Shell = @import("shell.zig");
const stdx = @import("stdx");
const admin = @import("dte/admin.zig");
const auth = @import("dte/auth.zig");
const reference_given = @import("dte/reference_given.zig");
const failure_page = @import("dte/failure_page.zig");

comptime {
    _ = @import("integration_packs_tests.zig");
}

const server_exe: []const u8 = @import("test_options").server_exe;

/// The TypeScript example's server: it starts processes for its handlers.
const server_handlers: []const u8 = @import("test_options").server_handlers_exe;

// A start and the files of its database, and what a server keeps of its
// saves, each in a file of its own.
comptime {
    _ = @import("integration_tests_address.zig");
    _ = @import("integration_tests_commands.zig");
    _ = @import("integration_tests_errors.zig");
    _ = @import("integration_tests_data.zig");
    _ = @import("integration_tests_keep.zig");
    _ = @import("integration_tests_room.zig");
    _ = @import("integration_tests_saves.zig");
}

test "start smoke" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const random_suffix: [8]u8 = std.fmt.bytesToHex(random_bytes, .lower);
    const data = try shell.fmt("./.zig-cache/tmp/framework-int-{s}", .{&random_suffix});
    defer std.fs.cwd().deleteTree(data) catch {};

    try std.fs.cwd().makePath("./.zig-cache/tmp");

    var port_buffer: [6]u8 = undefined;
    const spawned = try shell.spawn_server_read_port(
        &port_buffer,
        "{server_exe} start --development --port=0 --data={data}",
        .{ .server_exe = server_exe, .data = data },
    );
    var child = spawned.child;
    defer {
        // wait() drains and closes the pipes via cleanupStreams; closing
        // stdin first would BADF inside that path. SIGTERM lets the
        // server's signal handler shut down cleanly.
        _ = std.posix.kill(child.id, std.posix.SIG.TERM) catch {};
        _ = child.wait() catch {};
    }

    const port = try std.fmt.parseInt(u16, spawned.port, 10);
    assert(port != 0);

    // Hit the happy path. /products is the simplest read endpoint.
    var client = std.http.Client{ .allocator = std.testing.allocator };
    defer client.deinit();

    const url = try std.fmt.allocPrint(
        std.testing.allocator,
        "http://127.0.0.1:{d}/products",
        .{port},
    );
    defer std.testing.allocator.free(url);

    var response_body = std.ArrayList(u8).init(std.testing.allocator);
    defer response_body.deinit();

    const response = try client.fetch(.{
        .location = .{ .url = url },
        .response_storage = .{ .dynamic = &response_body },
    });

    try std.testing.expectEqual(std.http.Status.ok, response.status);
    try std.testing.expect(response_body.items.len > 0);
    // Every answer is 200: the page says whether it is the handler's.
    const failure = failure_page.outcome_of(response_body.items);
    try std.testing.expectEqual(@as(?failure_page.Outcome, null), failure);

    // The write-ahead log is this database's, beside it.
    try std.fs.cwd().access(try shell.fmt("{s}/site.db.wal", .{data}), .{});
}

test "start: a process the server starts has none of its descriptors, and dies with it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // What runs the handlers is a project's code: it is told where the
    // server's socket and shared memory are, and is given no descriptor
    // of the server's: not its database, its log, its failure record, its
    // listeners, its ring. Every descriptor the server opens is closed on
    // exec, each where it is opened. Here the command writes down what it
    // was started with, once.
    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_fds", "");
    defer server_commanded_files_remove(shell, base);

    const script = try shell.fmt("{s}.sh", .{base});
    const listed = try shell.fmt("{s}.fds", .{base});
    defer std.fs.cwd().deleteFile(listed) catch {};
    // The shell's descriptors and what each is, listed by a program
    // it starts (`ls` of the shell's `/proc` entry: the shell listing
    // itself opens descriptors to do it, and lists those). The list is
    // written from a subshell: to write one command's output to a file
    // dash points its own there, and keeps the one it had at another
    // number meanwhile, which the list would show. Written whole, then
    // renamed, so the test never reads half. Then the shell stays, as a
    // sidecar does. A worker's process is started too, with the
    // same command: only the request sidecar's writes.
    try std.fs.cwd().writeFile(.{ .sub_path = script, .data = try shell.fmt(
        \\if [ "$FRAMEWORK_ROLE" = requests ] && [ ! -e {s} ]; then
        \\  (exec > {s}.part; echo "pid $$"; exec ls -l /proc/$$/fd)
        \\  mv {s}.part {s}
        \\fi
        \\exec sleep 600
        \\
    , .{ listed, listed, listed, listed }) });

    var server = try ServerCommanded.start(shell, base, try shell.fmt("sh {s}", .{script}));
    // The process started, once it has said who it is: stopped here
    // whatever the test found, with its group.
    var started: ?std.posix.pid_t = null;
    defer {
        if (started) |pid| std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
        server.kill();
    }

    const text = for (0..500) |_| {
        if (std.fs.cwd().readFileAlloc(shell.arena.allocator(), listed, 64 * 1024)) |text| {
            break text;
        } else |err| switch (err) {
            error.FileNotFound => std.time.sleep(20 * std.time.ns_per_ms),
            else => return err,
        }
    } else return error.TestUnexpectedResult;

    var count: u32 = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (stdx.cut_prefix(line, "pid ")) |pid_text| {
            started = try std.fmt.parseInt(std.posix.pid_t, pid_text, 10);
            continue;
        }
        // `ls -l`: `... <number> -> <target>`; its `total` line has no
        // arrow.
        const entry, const target = stdx.cut(line, " -> ") orelse continue;
        const number_at = std.mem.lastIndexOfScalar(u8, entry, ' ').? + 1;
        const number = try std.fmt.parseInt(u32, entry[number_at..], 10);
        count += 1;
        // Its input, output and error: the server gives it those.
        if (number <= 2) continue;
        // The shell's own: the script it reads.
        if (std.mem.eql(u8, target, script)) continue;
        std.debug.print("the started process was given descriptor {d}: {s}\nall:\n{s}", .{
            number,
            target,
            text,
        });
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(count >= 3);

    // The server is killed, as a server is (it has no shutdown): the
    // process it started, which never connected to it and so has no
    // closed socket to notice, is killed by the kernel with it.
    const pid = started.?;
    try std.posix.kill(pid, 0);
    try std.posix.kill(server.child.id, std.posix.SIG.KILL);
    for (0..500) |_| {
        // A process of this test's server only: no other can have the
        // number while the first is not yet reaped by anyone but init.
        std.posix.kill(pid, 0) catch |err| switch (err) {
            error.ProcessNotFound => break,
            else => return err,
        };
        std.time.sleep(10 * std.time.ns_per_ms);
    } else {
        std.debug.print("the process the server started ({d}) outlived it\n", .{pid});
        return error.TestUnexpectedResult;
    }
}

/// The TypeScript example's server, started in a project's folder made at
/// `<base>.project`: the files a start looks for, and first on the
/// PATH a `node` that is the test's own program, so that what the server
/// starts for the handlers is that. The server's port and log are in
/// files beside `base` (the log read while it runs). What the started
/// processes do, they write in files the test reads.
const ServerCommanded = struct {
    child: std.process.Child,
    port: u16,
    log_path: []const u8,

    /// The command the server runs for the handlers, as its log says it.
    const command = "node --enable-source-maps framework/node/js/bin/framework-sidecar.js";

    /// `node_program`: the command its `node` becomes, once it has said its
    /// version, which a start asks first; null: the PATH has no `node` when
    /// the handlers start, as it is gone after that.
    fn start(shell: *Shell, base: []const u8, node_program: ?[]const u8) !ServerCommanded {
        const arena = shell.arena.allocator();
        const project = try shell.fmt("{s}.project", .{base});
        try project_write(shell, project, node_program);

        // The program under test is named from here, not from the project.
        const program = try std.fs.cwd().realpathAlloc(arena, server_handlers);
        var child = std.process.Child.init(&.{
            "/bin/sh",
            "-c",
            "cd \"$2\" && PATH=\"$2/bin${3:+:$PATH}\" && export PATH && " ++
                "exec \"$0\" start --development --port=0 --workers=1 --log=debug --data=\"$1\" " ++
                ">\"$1.port\" 2>\"$1.log\"",
            program,
            base,
            project,
            if (node_program == null) "" else "and the rest",
        }, arena);
        child.env_map = &shell.env;
        child.stdin_behavior = .Ignore;
        try child.spawn();
        errdefer {
            _ = std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
            _ = child.wait() catch {};
        }

        const port_path = try shell.fmt("{s}.port", .{base});
        const log_path = try shell.fmt("{s}.log", .{base});
        const port = try port_wait(arena, port_path, log_path);
        return .{
            .child = child,
            .port = port,
            .log_path = log_path,
        };
    }

    fn project_write(shell: *Shell, project: []const u8, node_program: ?[]const u8) !void {
        assert(std.fs.path.isAbsolute(project));
        try std.fs.cwd().makePath(project);
        var folder = try std.fs.cwd().openDir(project, .{});
        defer folder.close();

        try folder.makePath("framework/node/js/bin");
        try folder.makePath("node_modules/kissly");
        try folder.makePath("bin");
        try folder.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
        try folder.writeFile(.{
            .sub_path = "framework/node/js/bin/framework-sidecar.js",
            .data = "",
        });
        try folder.writeFile(.{ .sub_path = "node_modules/kissly/package.json", .data = "{}" });
        const lines = if (node_program) |program|
            try shell.fmt("[ \"$1\" = --version ] && echo v22.0.0 && exit\nexec {s}", .{program})
        else
            "/bin/rm \"$0\"; echo v22.0.0";
        try folder.writeFile(.{
            .sub_path = "bin/node",
            .data = try shell.fmt("#!/bin/sh\n{s}\n", .{lines}),
            .flags = .{ .mode = 0o755 },
        });
    }

    /// SIGKILL: the server has no shutdown, and nothing of it runs after.
    fn kill(server: *ServerCommanded) void {
        _ = std.posix.kill(server.child.id, std.posix.SIG.KILL) catch {};
        _ = server.child.wait() catch {};
        // Its socket, which a killed server leaves, is in its data's
        // folder, and goes with it (`server_commanded_files_remove`).
        paths.shared_memory_remove(server.port);
    }

    /// Wait until the log holds `text`; its count then.
    fn log_wait(server: *const ServerCommanded, arena: std.mem.Allocator, text: []const u8) !u32 {
        for (0..1_000) |_| {
            const count = try log_count(arena, server.log_path, text);
            if (count > 0) return count;
            std.time.sleep(10 * std.time.ns_per_ms);
        }
        const log = std.fs.cwd().readFileAlloc(arena, server.log_path, 1 << 20) catch "";
        std.debug.print("the log never said '{s}':\n{s}\n", .{ text, log });
        return error.TheLogNeverSaidSo;
    }
};

/// The files of a `ServerCommanded` at `base`, removed.
fn server_commanded_files_remove(shell: *Shell, base: []const u8) void {
    std.fs.cwd().deleteTree(base) catch {};
    const project = shell.fmt("{s}.project", .{base}) catch return;
    std.fs.cwd().deleteTree(project) catch {};
    for ([_][]const u8{
        ".port",
        ".log",
        ".sh",
        ".pids",
        ".pids.part",
        ".env",
    }) |end| {
        const path = shell.fmt("{s}{s}", .{ base, end }) catch continue;
        std.fs.cwd().deleteFile(path) catch {};
    }
}

/// A started command that leaves a process of its own in its group,
/// in the background, as `npx` leaves `node`, and stays. Each start
/// adds a line to `<base>.pids`: the command's pid, then the one it
/// left. Written whole, then renamed: the test never reads half. A
/// worker process, which the server starts with the same command, only
/// stays.
fn script_write(shell: *Shell, base: []const u8) !void {
    try std.fs.cwd().writeFile(.{
        .sub_path = try shell.fmt("{s}.sh", .{base}),
        .data = try shell.fmt(
            \\[ "$FRAMEWORK_ROLE" = worker ] && exec sleep 600
            \\sleep 600 &
            \\{{ cat {s}.pids 2>/dev/null; echo "$$ $!"; }} > {s}.pids.part
            \\mv {s}.pids.part {s}.pids
            \\exec sleep 600
            \\
        , .{ base, base, base, base }),
    });
}

/// The pids each start of the script wrote, once `count` starts have.
fn script_pids(
    shell: *Shell,
    base: []const u8,
    count: u32,
) ![]const [2]std.posix.pid_t {
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}.pids", .{base});
    for (0..1_000) |_| {
        const text = std.fs.cwd().readFileAlloc(arena, path, 4096) catch "";
        if (std.mem.count(u8, text, "\n") >= count) {
            var pids = std.ArrayList([2]std.posix.pid_t).init(arena);
            var lines = std.mem.tokenizeScalar(u8, text, '\n');
            while (lines.next()) |line| {
                const command, const left = stdx.cut(line, " ") orelse
                    return error.TestUnexpectedResult;
                try pids.append(.{
                    try std.fmt.parseInt(std.posix.pid_t, command, 10),
                    try std.fmt.parseInt(std.posix.pid_t, left, 10),
                });
            }
            return pids.items;
        }
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    return error.TheCommandNeverStarted;
}

/// Wait until `pid` is gone: no process has it (a zombie still has it,
/// until whoever is its parent reaps it). Whether it went in time.
fn process_gone_wait(pid: std.posix.pid_t) !bool {
    for (0..500) |_| {
        std.posix.kill(pid, 0) catch |err| switch (err) {
            error.ProcessNotFound => return true,
            else => return err,
        };
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    return false;
}

/// The process group of `pid`, from `/proc/<pid>/stat` (`pid (comm)
/// state ppid pgrp ...`): this test binary links no libc for getpgid.
fn group_read(arena: std.mem.Allocator, pid: std.posix.pid_t) !std.posix.pid_t {
    const path = try std.fmt.allocPrint(arena, "/proc/{d}/stat", .{pid});
    const stat = try std.fs.cwd().readFileAlloc(arena, path, 4096);
    const fields_at = std.mem.lastIndexOfScalar(u8, stat, ')').? + 2;
    var fields = std.mem.tokenizeScalar(u8, stat[fields_at..], ' ');
    _ = fields.next().?; // state
    _ = fields.next().?; // ppid
    return std.fmt.parseInt(std.posix.pid_t, fields.next().?, 10);
}

/// The children of `parent` (its own threads' children: it has one
/// thread), and how many of them are zombies.
fn children_count(arena: std.mem.Allocator, parent: std.posix.pid_t) !struct {
    running: u32,
    zombies: u32,
} {
    var running: u32 = 0;
    var zombies: u32 = 0;
    const path = try std.fmt.allocPrint(arena, "/proc/{d}/task/{d}/children", .{ parent, parent });
    const text = try std.fs.cwd().readFileAlloc(arena, path, 4096);
    var pids = std.mem.tokenizeScalar(u8, text, ' ');
    while (pids.next()) |pid| {
        const stat_path = try std.fmt.allocPrint(arena, "/proc/{s}/stat", .{pid});
        const stat = std.fs.cwd().readFileAlloc(arena, stat_path, 4096) catch continue;
        // `pid (comm) state ...`: the state follows the last parenthesis.
        const state_at = std.mem.lastIndexOfScalar(u8, stat, ')').? + 2;
        if (stat[state_at] == 'Z') zombies += 1 else running += 1;
    }
    return .{ .running = running, .zombies = zombies };
}

test "start: the project's processes are given no key of the server's or of its bucket" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_environment", "");
    defer server_commanded_files_remove(shell, base);

    const secret = "0123456789abcdef0123456789abcdef";
    try shell.env.put("SECRET_KEY", secret);
    try shell.env.put("PACK_KEY_ID", "KEYID");
    try shell.env.put("PACK_SECRET", "s3cr3t/value");
    // What the project's own code needs is given to it.
    try shell.env.put("BANK_KEY", "of the bank");
    try std.fs.cwd().writeFile(.{
        .sub_path = try shell.fmt("{s}.sh", .{base}),
        .data = try shell.fmt("env >> {s}.env\nexec sleep 600\n", .{base}),
    });
    var server = try ServerCommanded.start(shell, base, try shell.fmt("sh {s}.sh", .{base}));
    defer server.kill();

    // The process of the requests, and the one of the workers.
    const arena = shell.arena.allocator();
    const path = try shell.fmt("{s}.env", .{base});
    const environments = for (0..1_000) |_| {
        const text = std.fs.cwd().readFileAlloc(arena, path, 1 << 20) catch "";
        if (std.mem.count(u8, text, "BANK_KEY=of the bank\n") == 2 and
            std.mem.count(u8, text, "FRAMEWORK_ROLE=") == 2) break text;
        std.time.sleep(10 * std.time.ns_per_ms);
    } else return error.TheCommandNeverStarted;
    for ([_][]const u8{ "PACK_KEY_ID", "PACK_SECRET", "s3cr3t", "SECRET_KEY", secret }) |text| {
        try std.testing.expect(std.mem.indexOf(u8, environments, text) == null);
    }
}

test "start: what a started process starts dies with the server, however the server dies" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // The command leaves a process in its group and stays. The server is
    // killed with SIGKILL, so nothing of it runs: the watcher it forked
    // beside the command, into the command's group, sees its end of
    // their link close, and kills the group. A death signal set in the
    // server's child reached that child only: the process left in the
    // background lived on.
    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_guard_death", "");
    defer server_commanded_files_remove(shell, base);

    try script_write(shell, base);

    var server = try ServerCommanded.start(
        shell,
        base,
        try shell.fmt("sh {s}.sh", .{base}),
    );
    var killed = false;
    defer if (!killed) server.kill();

    const pids = (try script_pids(shell, base, 1))[0];
    try std.posix.kill(pids[0], 0);
    try std.posix.kill(pids[1], 0);
    server.kill();
    killed = true;
    for (pids) |pid| {
        if (!try process_gone_wait(pid)) {
            std.debug.print("process {d}, which the server's command started, outlived " ++
                "the server\n", .{pid});
            // Not left behind by the test.
            std.posix.kill(pid, std.posix.SIG.KILL) catch {};
            return error.TestUnexpectedResult;
        }
    }
}

test "start: a command that exits is reaped and started again, with no zombie, and named" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_guard_restart", "");
    defer server_commanded_files_remove(shell, base);

    try script_write(shell, base);

    var server = try ServerCommanded.start(
        shell,
        base,
        try shell.fmt("sh {s}.sh", .{base}),
    );
    defer server.kill();

    // The command is killed, alone: it did not pair, and no one asked.
    // Its watcher kills what it left; the server reaps the command, the
    // child it started, says how it ended, and starts it again.
    const first = (try script_pids(shell, base, 1))[0];
    try std.posix.kill(first[0], std.posix.SIG.KILL);
    const second = (try script_pids(shell, base, 2))[1];
    try std.testing.expect(second[0] != first[0]);
    try std.testing.expect(try process_gone_wait(first[0]));
    try std.testing.expect(try process_gone_wait(first[1]));
    _ = try server.log_wait(arena, try shell.fmt(
        "exited before it paired with the server: its command '{s} framework-{d} {s}/" ++
            sidecar_socket_name ++ "' was ended by signal 9",
        .{ ServerCommanded.command, server.port, base },
    ));

    // The server's children in the request sidecar's group (the worker
    // process has its own) are the new command itself (the pid the
    // script wrote as its own) and its watcher, the server's fork in
    // the command's group, and no zombie of the old is left: the
    // server reaped both the command and the watcher it forked for it.
    const children = try children_count(arena, server.child.id);
    try std.testing.expectEqual(@as(u32, 4), children.running);
    try std.testing.expectEqual(@as(u32, 0), children.zombies);
    const children_path = try shell.fmt("/proc/{d}/task/{d}/children", .{
        server.child.id,
        server.child.id,
    });
    const children_text = try std.fs.cwd().readFileAlloc(arena, children_path, 4096);
    var children_pids = std.mem.tokenizeScalar(u8, children_text, ' ');
    var command_seen = false;
    var watcher_seen = false;
    while (children_pids.next()) |text| {
        const pid = try std.fmt.parseInt(std.posix.pid_t, std.mem.trim(u8, text, "\n"), 10);
        if (pid == second[0]) {
            command_seen = true;
            continue;
        }
        // The watcher is in the command's group. The other two are the
        // worker process and its own.
        if (try group_read(arena, pid) != second[0]) continue;
        try std.testing.expect(!watcher_seen);
        watcher_seen = true;
    }
    try std.testing.expect(command_seen);
    try std.testing.expect(watcher_seen);
    try std.posix.kill(second[0], 0);
    try std.posix.kill(second[1], 0);
}

test "start: a command that cannot be executed is named, with the errno of its exec" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_guard_exec", "");
    defer server_commanded_files_remove(shell, base);

    // A Node.js that was there when the start looked, and then was not: a
    // start that finds none is refused (`start_refusal.handlers_write`).
    var server = try ServerCommanded.start(shell, base, null);
    defer server.kill();

    // Said at each start that fails; the backoff between them holds.
    _ = try server.log_wait(
        shell.arena.allocator(),
        try shell.fmt("its command '{s} framework-{d} {s}/" ++ sidecar_socket_name ++
            "' could not be executed: NOENT", .{ ServerCommanded.command, server.port, base }),
    );
}

test "start: in a folder its handlers cannot run in, it says which part is missing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_no_project", "");
    defer server_commanded_files_remove(shell, base);

    const program = try std.fs.cwd().realpathAlloc(shell.arena.allocator(), server_handlers);
    const project = try shell.fmt("{s}.project", .{base});
    try ServerCommanded.project_write(shell, project, "sleep 600");
    var folder = try std.fs.openDirAbsolute(project, .{});
    defer folder.close();

    // Each is taken away in turn, the last a start looks for first.
    const steps = [_]struct { gone: []const u8, said: []const u8 }{
        .{ .gone = "node_modules", .said = "error[packages_missing]: the project's packages " ++
            "are not in " },
        .{ .gone = "framework", .said = "error[package_missing]: the framework's package is " ++
            "not in " },
        .{ .gone = ".framework", .said = "error[project_missing]: the server was started in " },
    };
    for (steps) |step| {
        try folder.deleteTree(step.gone);
        try shell.pushd(project);
        defer shell.popd();

        const result = try shell.exec_raw(
            "{program} start --development --port=0 --data={data}",
            .{ .program = program, .data = base },
        );
        errdefer said_print(result);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        const said = try shell.fmt("{s}{s}", .{ step.said, project });
        try std.testing.expect(std.mem.startsWith(u8, result.stderr, said));
        // The data's folder is not made.
        try std.testing.expectError(error.FileNotFound, std.fs.cwd().access(base, .{}));
    }
}

test "start: two servers each listen for their handlers on a socket of their own" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    // The default was one name for every server: the second took the
    // socket over, and the first's sidecars, started again, connected
    // to the second, which refused them. It is in each server's data
    // folder now, and its owner's alone.
    var bases: [2][paths.path_max]u8 = undefined;
    const base_first = paths.temporary(&bases[0], "int_socket_first", "");
    const base_second = paths.temporary(&bases[1], "int_socket_second", "");
    defer server_commanded_files_remove(shell, base_first);
    defer server_commanded_files_remove(shell, base_second);

    var first = try ServerCommanded.start(shell, base_first, "sleep 600");
    defer first.kill();

    var second = try ServerCommanded.start(shell, base_second, "sleep 600");
    defer second.kill();

    const said = "sidecar: expected on ";
    var sockets: [2][]const u8 = .{ "", "" };

    const servers = [_]*const ServerCommanded{ &first, &second };
    for (servers, [_][]const u8{ base_first, base_second }, &sockets) |server, base, *socket| {
        _ = try server.log_wait(arena, said);
        const log = try std.fs.cwd().readFileAlloc(arena, server.log_path, 1 << 20);
        const start = std.mem.indexOf(u8, log, said).? + said.len;
        const end = std.mem.indexOfScalarPos(u8, log, start, '\n') orelse log.len;
        socket.* = log[start..end];
        try std.testing.expectEqualStrings(
            try shell.fmt("{s}/" ++ sidecar_socket_name, .{base}),
            socket.*,
        );
        _ = try server.log_wait(arena, try shell.fmt("listening on {s}", .{socket.*}));
        // No other user of the machine can connect to it.
        const stat = try std.posix.fstatat(std.posix.AT.FDCWD, socket.*, 0);
        try std.testing.expect(std.posix.S.ISSOCK(stat.mode));
        try std.testing.expectEqual(@as(std.posix.mode_t, 0o600), stat.mode & 0o777);
    }
    try std.testing.expect(first.port != second.port);
    try std.testing.expect(!std.mem.eql(u8, sockets[0], sockets[1]));
}

test "start: a data folder with no room in its path for the handlers' socket is refused" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_socket_long", "");
    defer server_commanded_files_remove(shell, base);

    const project = try shell.fmt("{s}.project", .{base});
    try ServerCommanded.project_write(shell, project, "sleep 600");
    const program = try std.fs.cwd().realpathAlloc(shell.arena.allocator(), server_handlers);
    try shell.pushd(project);
    defer shell.popd();

    // The longest that has room starts the processes; one byte more is
    // refused, and nothing is made. A socket's path holds 107 bytes.
    const room = socket_folder_max;
    comptime assert(room == 94);
    const data_long = try shell.fmt("{s}/{s}", .{ base, "a" ** 100 });
    const data = data_long[0 .. room + 1];
    assert(data[data.len - 1] == 'a');
    const result = try shell.exec_raw(
        "{program} start --development --port=0 --workers=1 --data={data}",
        .{ .program = program, .data = data },
    );
    errdefer said_print(result);
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expectEqualStrings(try shell.fmt(
        "error[data_name_long]: --data has 95 bytes, and at most 94 when the server starts " ++
            "the handlers' processes\n" ++
            "  --> {s}/site.db.sock\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: they connect to a socket in that folder, and the system takes a socket's " ++
            "path of at most 107 bytes\n" ++
            "  = help: name the folder by a shorter path. One counted from the folder the " ++
            "server is started in is as good: `cd /srv && kissly start --data=shop`\n",
        .{data},
    ), result.stderr);
    try std.testing.expectError(error.FileNotFound, std.fs.cwd().access(data, .{}));
}

test "start: a killed server's socket is replaced by the next; a second server leaves it alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    var base_buffer: [paths.path_max]u8 = undefined;
    const base = paths.temporary(&base_buffer, "int_socket_again", "");
    defer server_commanded_files_remove(shell, base);

    const socket = try shell.fmt("{s}/" ++ sidecar_socket_name, .{base});
    const listening = try shell.fmt("listening on {s}", .{socket});

    var first = try ServerCommanded.start(shell, base, "sleep 600");
    var first_killed = false;
    defer if (!first_killed) first.kill();

    _ = try first.log_wait(arena, listening);
    const stat_first = try std.posix.fstatat(std.posix.AT.FDCWD, socket, 0);
    try socket_connects(socket);

    // A second server on the folder is refused for the database, before
    // it touches the socket: the first's is the same file, and answers.
    {
        const project = try shell.fmt("{s}.project", .{base});
        const program = try std.fs.cwd().realpathAlloc(arena, server_handlers);
        try shell.pushd(project);
        defer shell.popd();

        const result = try shell.exec_raw(
            "{program} start --development --port=0 --workers=1 --data={data}",
            .{ .program = program, .data = base },
        );
        errdefer said_print(result);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        const in_use = "/site.db is in use by another server, process ";
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, in_use) != null);
    }
    const stat_after = try std.posix.fstatat(std.posix.AT.FDCWD, socket, 0);
    try std.testing.expectEqual(stat_first.ino, stat_after.ino);
    try socket_connects(socket);

    // Killed, it leaves the name, and nothing listens on it.
    first.kill();
    first_killed = true;
    _ = try std.posix.fstatat(std.posix.AT.FDCWD, socket, 0);
    try std.testing.expectError(error.ConnectionRefused, socket_connects(socket));

    // The next start on the folder takes the name over, as private. Its
    // port and its log are new files: the first's are not read for it.
    try std.fs.cwd().deleteFile(try shell.fmt("{s}.port", .{base}));
    try std.fs.cwd().deleteFile(try shell.fmt("{s}.log", .{base}));
    var second = try ServerCommanded.start(shell, base, "sleep 600");
    defer second.kill();

    _ = try second.log_wait(arena, listening);
    const stat_second = try std.posix.fstatat(std.posix.AT.FDCWD, socket, 0);
    try std.testing.expectEqual(@as(std.posix.mode_t, 0o600), stat_second.mode & 0o777);
    try socket_connects(socket);
}

/// Connect to the Unix socket at `path`, and leave.
fn socket_connects(path: []const u8) !void {
    var address: std.posix.sockaddr.un = .{ .path = undefined };
    assert(path.len < address.path.len);
    @memset(&address.path, 0);
    stdx.copy_disjoint(.exact, u8, address.path[0..path.len], path);
    const fd = try std.posix.socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0);
    defer std.posix.close(fd);

    try std.posix.connect(fd, @ptrCast(&address), @sizeOf(std.posix.sockaddr.un));
}

test "start: a sidecar socket path that is too long is refused, not a crash" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // What an operator typed, not an invariant of the program: an
    // error that says so. It was an assertion failure.
    const path = "/" ++ "a" ** 120 ++ ".sock";
    const result = try shell.exec_raw(
        "{server_exe} start --development --port=0 --data=unused --sidecar={path}",
        .{ .server_exe = server_exe, .path = path },
    );
    errdefer said_print(result);
    try std.testing.expect(result.term == .Exited);
    try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "--sidecar") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "107") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "panic") == null);
}

test "start: a sidecar socket that cannot be made stops the server" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // The server went on without it and answered every request for a
    // sidecar that nothing was applied, with one warning in its log.
    // And it must leave no shared memory behind: it never got as far as
    // serving.
    try std.fs.cwd().makePath("./.zig-cache/tmp");
    const data = "./.zig-cache/tmp/framework-int-no-socket";
    defer std.fs.cwd().deleteTree(data) catch {};

    // A port of its own, so that the regions looked for are this
    // server's: counting every server's on the machine made this test
    // fail when another checkout's tests ran beside it. Known before the
    // start, because this server never says it, and held, because once
    // another process took it in between. Nothing listens on it, so a
    // region of its name is one a killed server left.
    var held = try PortHeld.take();
    defer held.release();

    const port = held.port;
    const port_text = try shell.fmt("{d}", .{port});
    paths.shared_memory_remove(port);
    try std.testing.expectEqual(@as(u32, 0), try paths.shared_memory_count(port));
    const result = try shell.exec_raw(
        "{server_exe} start --development --port={port} --data={data} " ++
            "--sidecar=/no-such-directory/sidecar.sock",
        .{ .server_exe = server_exe, .port = port_text, .data = data },
    );
    errdefer said_print(result);
    try std.testing.expect(result.term == .Exited);
    try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "sidecar socket") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "panic") == null);
    try std.testing.expectEqual(@as(u32, 0), try paths.shared_memory_count(port));
}

/// What a server that ended said, for a test that fails: why it ended
/// is in its own words, and often not what the test looks for.
fn said_print(result: std.process.Child.RunResult) void {
    std.debug.print("\nthe server ended: {}, and said:\n{s}\n", .{ result.term, result.stderr });
}

/// The port a server started with `--port=0` wrote to `port_path`, once
/// it listens. When it never does, what it said in its log.
fn port_wait(arena: std.mem.Allocator, port_path: []const u8, log_path: []const u8) !u16 {
    for (0..500) |_| {
        const text = std.fs.cwd().readFileAlloc(arena, port_path, 64 * 1024) catch "";
        if (std.mem.indexOfScalar(u8, text, '\n')) |line_end| {
            return std.fmt.parseInt(u16, text[0..line_end], 10);
        }
        std.time.sleep(10 * std.time.ns_per_ms);
    }
    const log = std.fs.cwd().readFileAlloc(arena, log_path, 1 << 20) catch "";
    std.debug.print("\nthe server never listened, and said:\n{s}\n", .{log});
    return error.ServerNeverListened;
}

test "start: at the connection limit the next client gets the place idle longest" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();

    // The server's connection limit (`constants.connections_max`). This
    // binary holds no code of the server, so the number is repeated; if
    // the limit changes this test fails at "the log never said so".
    const connections_max = 128;

    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const base = try shell.fmt(
        "./.zig-cache/tmp/framework-int-limit-{s}",
        .{&std.fmt.bytesToHex(random_bytes, .lower)},
    );
    try std.fs.cwd().makePath("./.zig-cache/tmp");
    defer {
        std.fs.cwd().deleteTree(base) catch {};
        for ([_][]const u8{ ".port", ".log" }) |suffix| {
            std.fs.cwd().deleteFile(shell.fmt("{s}{s}", .{ base, suffix }) catch "") catch {};
        }
    }

    const log_path = try shell.fmt("{s}.log", .{base});
    const port_path = try shell.fmt("{s}.port", .{base});

    // The port is the first line of stdout; the log goes to a file so
    // that it can be read while the server runs.
    var child = std.process.Child.init(&.{
        "sh",
        "-c",
        "exec \"$0\" start --development --port=0 --data=\"$1\" >\"$1.port\" 2>\"$1.log\"",
        server_exe,
        base,
    }, arena);
    child.stdin_behavior = .Ignore;
    try child.spawn();
    defer {
        _ = std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
        _ = child.wait() catch {};
    }

    const port = try port_wait(arena, port_path, log_path);
    const address = try std.net.Address.parseIp4("127.0.0.1", port);

    var streams: [connections_max]std.net.Stream = undefined;
    var streams_open: usize = 0;
    defer for (streams[0..streams_open]) |stream| stream.close();

    for (&streams) |*stream| {
        stream.* = try std.net.tcpConnectToAddress(address);
        streams_open += 1;
    }

    const limit_text = "connection limit";
    for (0..500) |_| {
        if (try log_count(arena, log_path, limit_text) > 0) break;
        std.time.sleep(10 * std.time.ns_per_ms);
    } else return error.TheLogNeverSaidSo;

    // Clients that open every connection and leave them open shut nobody
    // out: one more is served, once they were idle for a second, in the
    // place of the first of them; the rest stay.
    var buffer: [4096]u8 = undefined;
    for (0..3) |index| {
        const next = try std.net.tcpConnectToAddress(address);
        defer next.close();

        try receive_timeout_set(next, 10_000);
        try next.writeAll("GET /products HTTP/1.1\r\nHost: localhost\r\n\r\n");
        const read = try next.read(&buffer);
        try std.testing.expect(std.mem.startsWith(u8, buffer[0..read], "HTTP/1.1 200"));
        // The first gave way for the first of these; each of these leaves
        // its own place to the next.
        if (index > 0) continue;
        try receive_timeout_set(streams[0], 10_000);
        try std.testing.expectEqual(@as(usize, 0), try streams[0].read(&buffer));
    }
    // One that stayed is served on its connection.
    const last = streams[connections_max - 1];
    try receive_timeout_set(last, 10_000);
    try last.writeAll("GET /products HTTP/1.1\r\nHost: localhost\r\n\r\n");
    const read = try last.read(&buffer);
    try std.testing.expect(std.mem.startsWith(u8, buffer[0..read], "HTTP/1.1 200"));

    // The limit was reached a second time. Once is enough: the line is
    // there to say the limit exists, not to count.
    try std.testing.expectEqual(@as(u32, 1), try log_count(arena, log_path, limit_text));
}

fn receive_timeout_set(stream: std.net.Stream, timeout_ms: u32) !void {
    try std.posix.setsockopt(
        stream.handle,
        std.posix.SOL.SOCKET,
        std.posix.SO.RCVTIMEO,
        std.mem.asBytes(&std.posix.timeval{
            .sec = timeout_ms / 1000,
            .usec = @intCast(timeout_ms % 1000 * std.time.us_per_ms),
        }),
    );
}

/// What a client that sent all of its request, and only then reads, gets
/// until the server ends its side. A reset is an error of the read's: the
/// page it would destroy is what these tests are for.
fn answer_read(
    address: std.net.Address,
    head: []const u8,
    body_len: usize,
    options: struct { piece_len: usize, pause_ms: u64 },
    buffer: []u8,
) ![]const u8 {
    const stream = try std.net.tcpConnectToAddress(address);
    defer stream.close();

    try std.posix.setsockopt(
        stream.handle,
        std.posix.SOL.SOCKET,
        std.posix.SO.RCVTIMEO,
        std.mem.asBytes(&std.posix.timeval{ .sec = 20, .usec = 0 }),
    );
    try stream.writeAll(head);
    const piece = [_]u8{'b'} ** (64 * 1024);
    assert(options.piece_len <= piece.len);
    var sent: usize = 0;
    while (sent < body_len) {
        const len = @min(options.piece_len, body_len - sent);
        try stream.writeAll(piece[0..len]);
        sent += len;
        if (options.pause_ms > 0) std.time.sleep(options.pause_ms * std.time.ns_per_ms);
    }
    const len = try stream.readAll(buffer);
    assert(len < buffer.len);
    return buffer[0..len];
}

test "start: a request over a limit is answered whole, fast or slow; a malformed one is not" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const suffix: [8]u8 = std.fmt.bytesToHex(random_bytes, .lower);
    const data = try shell.fmt("./.zig-cache/tmp/framework-int-large-{s}", .{&suffix});
    try std.fs.cwd().makePath("./.zig-cache/tmp");
    defer std.fs.cwd().deleteTree(data) catch {};

    var port_buffer: [6]u8 = undefined;
    const spawned = try shell.spawn_server_read_port(
        &port_buffer,
        "{server_exe} start --development --port=0 --data={data}",
        .{ .server_exe = server_exe, .data = data },
    );
    var child = spawned.child;
    defer {
        _ = std.posix.kill(child.id, std.posix.SIG.TERM) catch {};
        _ = child.wait() catch {};
    }

    const port = try std.fmt.parseInt(u16, spawned.port, 10);
    const address = try std.net.Address.parseIp4("127.0.0.1", port);
    var buffer: [16 * 1024]u8 = undefined;

    // A file of 20 MB as fast as it goes, far past what the kernel holds
    // for a socket nobody reads; 400 KB over two seconds; a byte over.
    const post = "POST /products HTTP/1.1\r\nHost: localhost\r\nContent-Length: {d}\r\n\r\n";
    const bodies = [_]struct { len: usize, piece_len: usize, pause_ms: u64 }{
        .{ .len = 20_000_000, .piece_len = 64 * 1024, .pause_ms = 0 },
        .{ .len = 400_000, .piece_len = 4_000, .pause_ms = 20 },
        .{ .len = 4_097, .piece_len = 4_097, .pause_ms = 0 },
    };
    for (bodies) |body| {
        const head = try shell.fmt(post, .{body.len});
        const answer = try answer_read(address, head, body.len, .{
            .piece_len = body.piece_len,
            .pause_ms = body.pause_ms,
        }, &buffer);
        try expect_too_large(answer, "At most 4,096 bytes");
    }
    // An address of 300 KB; the page is a document's, whole as well.
    const long = try shell.fmt("GET /{s} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{
        "a" ** 300_000,
    });
    const address_long =
        try answer_read(address, long, 0, .{ .piece_len = 1, .pause_ms = 0 }, &buffer);
    try expect_too_large(address_long, "This address is too long");

    // Malformed: closed, with nothing said.
    const malformed = "POST /products HTTP/1.1\r\nContent-Length: 5\r\n" ++
        "Content-Length: 9000\r\n\r\n";
    const closed =
        try answer_read(address, malformed, 0, .{ .piece_len = 1, .pause_ms = 0 }, &buffer);
    try std.testing.expectEqualStrings("", closed);

    // And the server serves on.
    const served = try answer_read(
        address,
        "GET /products HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
        0,
        .{ .piece_len = 1, .pause_ms = 0 },
        &buffer,
    );
    try std.testing.expect(std.mem.startsWith(u8, served, "HTTP/1.1 200"));
    try std.testing.expectEqual(null, failure_page.outcome_of(served));
}

/// The framework's page, whole, that says `text`.
fn expect_too_large(answer: []const u8, text: []const u8) !void {
    errdefer std.debug.print("answered: {s}\n", .{answer});
    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200 OK\r\n"));
    const head, const page = stdx.cut(answer, "\r\n\r\n") orelse
        return error.TestUnexpectedResult;
    _, const length_on = stdx.cut(head, "Content-Length: ") orelse
        return error.TestUnexpectedResult;
    const length_end = std.mem.indexOfScalar(u8, length_on, '\r') orelse length_on.len;
    const length = try std.fmt.parseInt(usize, length_on[0..length_end], 10);
    try std.testing.expectEqual(length, page.len);
    try std.testing.expectEqual(.failed, failure_page.outcome_of(page).?);
    try std.testing.expect(std.mem.indexOf(u8, page, "Nothing was changed.") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, text) != null);
}

fn log_count(arena: std.mem.Allocator, path: []const u8, text: []const u8) !u32 {
    const log = std.fs.cwd().readFileAlloc(arena, path, 16 * 1024 * 1024) catch "";
    return @intCast(std.mem.count(u8, log, text));
}

test "start: a file at the log's path that is not this server's log is refused, and kept" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // The log is beside the database, so its path is not typed: it is
    // whatever `site.db.wal` already is. The server deleted a file
    // there that did not start with its root entry and began a new log.
    const cwd = std.fs.cwd();
    try cwd.makePath("./.zig-cache/tmp");
    const data = "./.zig-cache/tmp/framework-int-not-a-log";
    const wal_file = data ++ "/site.db.wal";
    try cwd.deleteTree(data);
    defer cwd.deleteTree(data) catch {};

    try database_begin(shell, data);
    const contents = "not a write-ahead log: somebody's notes, or a log of another version\n" ** 4;
    try cwd.writeFile(.{ .sub_path = wal_file, .data = contents });

    const result = try shell.exec_raw(
        "{server_exe} start --development --port=0 --data={data}",
        .{ .server_exe = server_exe, .data = data },
    );
    errdefer said_print(result);
    try std.testing.expect(result.term == .Exited);
    try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, wal_file) != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "panic") == null);

    const kept = try std.fs.cwd().readFileAlloc(shell.arena.allocator(), wal_file, 4096);
    try std.testing.expectEqualStrings(contents, kept);
}

/// Start a server on `data` until it listens, then end it: the database
/// and its log exist and belong together.
fn database_begin(shell: *Shell, data: []const u8) !void {
    var port_buffer: [6]u8 = undefined;
    const spawned = try shell.spawn_server_read_port(
        &port_buffer,
        "{server_exe} start --development --port=0 --data={data}",
        .{ .server_exe = server_exe, .data = data },
    );
    var child = spawned.child;
    _ = std.posix.kill(child.id, std.posix.SIG.TERM) catch {};
    _ = child.wait() catch {};
}

test "start: a log that is not this database's is refused, and both files are kept" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    try std.fs.cwd().makePath("./.zig-cache/tmp");
    const data_a = "./.zig-cache/tmp/framework-int-lineage-a";
    const data_b = "./.zig-cache/tmp/framework-int-lineage-b";
    const data_new = "./.zig-cache/tmp/framework-int-lineage-new";
    const cleanup = struct {
        fn all() void {
            inline for (.{ data_a, data_b, data_new }) |data| {
                std.fs.cwd().deleteTree(data) catch {};
            }
        }
    };
    cleanup.all();
    defer cleanup.all();

    try database_begin(shell, data_a);
    try database_begin(shell, data_b);
    // Each starts again on its own files.
    try database_begin(shell, data_a);

    // The log of A beside the database of B.
    const cwd = std.fs.cwd();
    const log = "/site.db.wal";
    try cwd.copyFile(data_a ++ log, cwd, data_b ++ log, .{});
    const log_a = try cwd.readFileAlloc(shell.arena.allocator(), data_a ++ log, 4096);
    {
        const result = try shell.exec_raw(
            "{server_exe} start --development --port=0 --data={data}",
            .{ .server_exe = server_exe, .data = data_b },
        );
        errdefer said_print(result);
        try std.testing.expect(result.term == .Exited);
        try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
        try std.testing.expect(
            std.mem.indexOf(u8, result.stderr, "is the log of another database") != null,
        );
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, "panic") == null);
        const kept = try cwd.readFileAlloc(shell.arena.allocator(), data_b ++ log, 4096);
        try std.testing.expectEqualSlices(u8, log_a, kept);
    }

    // The log of A where no database is: one was, and rows of it may be
    // in the log. Neither a start nor a `create` begins a new one there.
    try cwd.makePath(data_new);
    try cwd.copyFile(data_a ++ log, cwd, data_new ++ log, .{});
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    const commands = [_][]const []const u8{
        &.{ "start", "--address=127.0.0.1", "--port=0", "--data=" ++ data_new },
        &.{ "create", "--data=" ++ data_new },
    };
    for (commands) |command| {
        const result = try shell.exec_raw(
            "timeout 20 {server_exe} {command}",
            .{ .server_exe = server_exe, .command = command },
        );
        errdefer said_print(result);
        try std.testing.expect(result.term == .Exited);
        try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
        const said = "is gone, and files of it";
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, said) != null);
        const kept = try cwd.readFileAlloc(shell.arena.allocator(), data_new ++ log, 4096);
        try std.testing.expectEqualSlices(u8, log_a, kept);
    }
}

test "start --trace: a trace from the start, whole events, within its bound" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();

    // The bound, small enough for a few requests to reach it.
    const trace_max = 4 * 1024;

    // The trace file is written in the server's working directory, so
    // the server runs in a directory of its own.
    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const dir_path = try shell.fmt(
        "./.zig-cache/tmp/framework-int-trace-{s}",
        .{&std.fmt.bytesToHex(random_bytes, .lower)},
    );
    try std.fs.cwd().makePath(dir_path);
    defer std.fs.cwd().deleteTree(dir_path) catch {};

    const exe = try std.fs.cwd().realpathAlloc(arena, server_exe);

    var child = std.process.Child.init(&.{
        "sh",
        "-c",
        "cd \"$1\" && exec \"$0\" start --development --port=0 --data=. --trace " ++
            "--trace-max=$2 >port 2>log",
        exe,
        dir_path,
        try shell.fmt("{d}", .{trace_max}),
    }, arena);
    child.stdin_behavior = .Ignore;
    try child.spawn();
    defer {
        _ = std.posix.kill(child.id, std.posix.SIG.KILL) catch {};
        _ = child.wait() catch {};
    }

    const port_path = try shell.fmt("{s}/port", .{dir_path});
    const log_path = try shell.fmt("{s}/log", .{dir_path});
    const port = try port_wait(arena, port_path, log_path);
    const started = try log_count(arena, log_path, "tracing started: trace-");
    try std.testing.expectEqual(@as(u32, 1), started);

    // Requests until the trace reaches its bound and stops.
    var client = std.http.Client{ .allocator = std.testing.allocator };
    defer client.deinit();

    const url = try shell.fmt("http://127.0.0.1:{d}/products", .{port});
    for (0..500) |_| {
        if (try log_count(arena, log_path, "trace file limit reached") > 0) break;
        var response_body = std.ArrayList(u8).init(std.testing.allocator);
        defer response_body.deinit();

        const response = try client.fetch(.{
            .location = .{ .url = url },
            .response_storage = .{ .dynamic = &response_body },
        });
        try std.testing.expectEqual(std.http.Status.ok, response.status);
    } else return error.TheTraceNeverReachedItsBound;

    // One file, of the trace command's name.
    var dir = try std.fs.cwd().openDir(dir_path, .{ .iterate = true });
    defer dir.close();

    var trace_name: ?[]const u8 = null;
    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "trace-")) continue;
        try std.testing.expect(trace_name == null);
        try std.testing.expect(std.mem.endsWith(u8, entry.name, ".json"));
        try std.testing.expectEqual("trace-YYYY-MM-DD-HHMMSS.json".len, entry.name.len);
        trace_name = try arena.dupe(u8, entry.name);
    }
    const trace = try dir.readFileAlloc(arena, trace_name.?, 2 * trace_max);

    // Within the bound, and Chrome Tracing's array of events, each whole:
    // an object on a line of its own, then a comma (the closing bracket
    // is optional to its readers and never written).
    try std.testing.expect(trace.len <= trace_max);
    try std.testing.expect(std.mem.startsWith(u8, trace, "[\n"));
    try std.testing.expect(std.mem.endsWith(u8, trace, ",\n"));
    var events: u32 = 0;
    var lines = std.mem.splitScalar(u8, trace["[\n".len .. trace.len - "\n".len], '\n');
    while (lines.next()) |line| {
        try std.testing.expect(std.mem.endsWith(u8, line, ","));
        const parsed = try std.json.parseFromSlice(
            std.json.Value,
            arena,
            line[0 .. line.len - 1],
            .{},
        );
        try std.testing.expect(parsed.value == .object);
        try std.testing.expect(parsed.value.object.get("ph") != null);
        events += 1;
    }
    try std.testing.expect(events > 0);
}

test "trace: a running server's trace ends in its summary, at the bound and at Ctrl-C" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();

    // The server in a directory of its own, the command in this one: it
    // finds the file by the whole path the server answers.
    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const dir_path = try shell.fmt(
        "./.zig-cache/tmp/framework-int-trace-text-{s}",
        .{&std.fmt.bytesToHex(random_bytes, .lower)},
    );
    try std.fs.cwd().makePath(dir_path);
    defer std.fs.cwd().deleteTree(dir_path) catch {};

    const exe = try std.fs.cwd().realpathAlloc(arena, server_exe);
    var server = std.process.Child.init(&.{
        "sh",
        "-c",
        "cd \"$1\" && exec \"$0\" start --development --port=0 --data=data >port 2>log",
        exe,
        dir_path,
    }, arena);
    server.stdin_behavior = .Ignore;
    try server.spawn();
    defer {
        _ = std.posix.kill(server.id, std.posix.SIG.KILL) catch {};
        _ = server.wait() catch {};
    }

    const log_path = try shell.fmt("{s}/log", .{dir_path});
    const port = try port_wait(arena, try shell.fmt("{s}/port", .{dir_path}), log_path);
    const target = try shell.fmt("--port={d}", .{port});
    var client = std.http.Client{ .allocator = std.testing.allocator };
    defer client.deinit();

    const url = try shell.fmt("http://127.0.0.1:{d}/products", .{port});
    const End = enum { bound, ctrl_c, seconds };
    const Case = struct { max: []const u8, seconds: []const u8, end: End, bound: []const u8 };
    const not_reached = "\nbound    not reached: --file-max was ";
    const cases = [_]Case{
        .{
            .max = "--file-max=4kb",
            .seconds = "--seconds=3600",
            .end = .bound,
            .bound = "\nbound    reached: the trace ",
        },
        .{
            .max = "--file-max=1mb",
            .seconds = "--seconds=3600",
            .end = .ctrl_c,
            .bound = not_reached,
        },
        .{
            .max = "--file-max=1mb",
            .seconds = "--seconds=2",
            .end = .seconds,
            .bound = not_reached,
        },
    };
    for (cases, 1..) |case, traces| {
        // A trace is named by the second it began in, and never written over.
        if (traces > 1) std.time.sleep(1100 * std.time.ns_per_ms);
        var tracing = std.process.Child.init(&.{
            exe, "trace", target, case.seconds, case.max,
        }, arena);
        tracing.stdin_behavior = .Ignore;
        tracing.stdout_behavior = .Pipe;
        tracing.stderr_behavior = .Pipe;
        try tracing.spawn();
        var ended: std.Thread.ResetEvent = .{};
        const limit = try std.Thread.spawn(.{}, trace_limit, .{ &ended, tracing.id });
        defer limit.join();
        defer ended.set();

        for (0..500) |_| {
            if (try log_count(arena, log_path, "tracing started: ") == traces) break;
            std.time.sleep(10 * std.time.ns_per_ms);
        } else return error.TheTraceNeverBegan;
        for (0..30) |_| {
            const response = try client.fetch(.{ .location = .{ .url = url } });
            try std.testing.expectEqual(std.http.Status.ok, response.status);
        }
        // At the bound, and when its time is over, it ends by itself.
        if (case.end == .ctrl_c) {
            // The command sets its handler after the server's answer.
            std.time.sleep(500 * std.time.ns_per_ms);
            try std.posix.kill(tracing.id, std.posix.SIG.INT);
        }
        var out: std.ArrayListUnmanaged(u8) = .{};
        var err: std.ArrayListUnmanaged(u8) = .{};
        try tracing.collectOutput(arena, &out, &err, 64 * 1024);
        const term = try tracing.wait();
        // Its process number may be another's from here on.
        ended.set();
        errdefer std.debug.print("stdout:\n{s}\nstderr:\n{s}\n", .{ out.items, err.items });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);

        // The summary, whole, and nothing else on stdout.
        try std.testing.expect(std.mem.startsWith(u8, out.items, "trace    /"));
        try std.testing.expect(std.mem.indexOf(u8, out.items, case.bound) != null);
        try std.testing.expect(std.mem.indexOf(u8, out.items, "render list_products ") != null);
        try std.testing.expect(std.mem.indexOf(u8, err.items, "started: /") != null);

        // The same file read again gives the same text, but for the bound,
        // which only the server knows.
        const path_end = std.mem.indexOf(u8, out.items, ".json").? + ".json".len;
        const path = out.items["trace    ".len..path_end];
        const again = try shell.exec_raw("{exe} trace {path}", .{ .exe = exe, .path = path });
        errdefer said_print(again);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, again.term);
        try std.testing.expectEqualStrings("", again.stderr);
        const bound_at = std.mem.indexOf(u8, out.items, "\nbound ").?;
        try std.testing.expectEqualStrings(out.items[0..bound_at], again.stdout[0..bound_at]);
        const unknown = std.mem.indexOf(u8, again.stdout, "\nbound    not known: ");
        try std.testing.expectEqual(bound_at, unknown.?);
    }
}

/// A trace that never ends would hold its test for good: it is killed
/// after a minute, where each here takes some seconds.
fn trace_limit(ended: *std.Thread.ResetEvent, pid: std.posix.pid_t) void {
    ended.timedWait(std.time.ns_per_min) catch
        std.posix.kill(pid, std.posix.SIG.KILL) catch {};
}

test "trace: what is refused, on stderr alone, exit 1" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    try std.fs.cwd().makePath("./.zig-cache/tmp");
    const not_trace = "./.zig-cache/tmp/framework-int-not-a-trace.json";
    try std.fs.cwd().writeFile(.{ .sub_path = not_trace, .data = "{\"a\": 1}\n" });
    defer std.fs.cwd().deleteFile(not_trace) catch {};

    const absent = "./.zig-cache/tmp/framework-int-no-such-trace.json";
    const directory = "./.zig-cache/tmp/framework-int-directory.json";
    try std.fs.cwd().makePath(directory);
    defer std.fs.cwd().deleteDir(directory) catch {};

    const Case = struct { arguments: []const []const u8, said: []const u8 };
    const cases = [_]Case{
        .{ .arguments = &.{not_trace}, .said = "not a trace: it does not begin with" },
        .{ .arguments = &.{absent}, .said = "there is no such file" },
        .{ .arguments = &.{directory}, .said = "not a file" },
        .{ .arguments = &.{ "--port=3000", not_trace }, .said = "made before, is read: not both" },
        .{ .arguments = &.{}, .said = "error[trace_incomplete]: trace needs --port=<n>, the " ++
            "port of a running server, and --seconds=<n>, how long to trace\n" },
        .{ .arguments = &.{"--port=3000"}, .said = "error[trace_incomplete]: trace needs " ++
            "--seconds=<n>, how" },
        .{ .arguments = &.{"--seconds=1"}, .said = "error[trace_incomplete]: trace needs " ++
            "--port=<n>, the port" },
        .{ .arguments = &.{ "--port=0", "--seconds=1" }, .said = "0 is none" },
        .{ .arguments = &.{ "--port=1", "--seconds=0" }, .said = "from 1 to 3600, and 0 is not" },
        .{ .arguments = &.{ "--port=1", "--seconds=3601" }, .said = "1 to 3600, and 3601 is not" },
        .{ .arguments = &.{"3000"}, .said = "its name ends in .json" },
        .{
            .arguments = &.{ "--max=50mb", ":3000" },
            .said = "`kissly trace --port=3000 --seconds=30 --file-max=50mb`",
        },
    };
    for (cases) |case| {
        const result = try shell.exec_raw(
            "{server_exe} trace {arguments}",
            .{ .server_exe = server_exe, .arguments = case.arguments },
        );
        errdefer said_print(result);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, case.said) != null);
        try std.testing.expectEqualStrings("", result.stdout);
    }
}

test "start: --trace and --trace-max are given together, with a bound that holds an event" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    try std.fs.cwd().makePath("./.zig-cache/tmp");
    const data = "./.zig-cache/tmp/framework-int-trace-refused";
    defer std.fs.cwd().deleteTree(data) catch {};

    const Case = struct { flags: []const []const u8, said: []const u8 };
    const cases = [_]Case{
        .{
            .flags = &.{"--trace-max=50mb"},
            .said = "error[trace_unbounded]: --trace-max is of --trace, which",
        },
        .{ .flags = &.{"--trace"}, .said = "--trace needs --trace-max=<size>" },
        .{
            .flags = &.{ "--trace", "--trace-max=100" },
            .said = "`--trace-max` is a size, and `100` is not one it takes\n",
        },
        .{
            .flags = &.{ "--trace", "--trace-max=50tb" },
            .said = "`--trace-max` is a size, and `50tb` is not one it takes\n",
        },
    };
    for (cases) |case| {
        const result = try shell.exec_raw(
            "{server_exe} start --development --port=0 --data={data} {flags}",
            .{ .server_exe = server_exe, .data = data, .flags = case.flags },
        );
        errdefer said_print(result);
        try std.testing.expect(result.term == .Exited);
        try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, case.said) != null);
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, "panic") == null);
        // Refused before the database is made.
        try std.testing.expectError(error.FileNotFound, std.fs.cwd().access(data, .{}));
    }
}

test "start: a server that faults stops, says where, and lets go of its database" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    try std.fs.cwd().makePath("./.zig-cache/tmp");
    const data = "./.zig-cache/tmp/framework-int-fault";
    defer std.fs.cwd().deleteTree(data) catch {};

    // Twice on one database: the second start is given the lock.
    for (0..2) |_| {
        var server = std.process.Child.init(
            &.{ server_exe, "start", "--development", "--port=0", "--data=" ++ data },
            std.testing.allocator,
        );
        server.stdout_behavior = .Pipe;
        server.stderr_behavior = .Pipe;
        try server.spawn();
        errdefer _ = server.kill() catch {};

        var port: [6]u8 = undefined;
        const port_size = try server.stdout.?.read(&port);
        try std.posix.kill(server.id, std.posix.SIG.SEGV);
        // Until it closes its standard error, which its end does. One
        // that wrote without end is over the most that is read.
        const said = try server.stderr.?.readToEndAlloc(std.testing.allocator, 64 * 1024);
        defer std.testing.allocator.free(said);

        const term = try server.wait();
        errdefer std.debug.print("{}: {s}\n", .{ term, said });
        try std.testing.expect(port_size > 0);
        try std.testing.expectEqual(std.process.Child.Term{ .Signal = std.posix.SIG.ABRT }, term);
        // `panic.zig`'s words, not those of Zig's own handler.
        try std.testing.expect(std.mem.indexOf(u8, said, ": segmentation fault at") != null);
        // Where, by its addresses. Their functions come after, and the
        // bound may cut them on a slow machine: `panic_test.zig`, which
        // can give more time, reads those.
        try std.testing.expect(std.mem.indexOf(u8, said, "\nstack: 0x") != null);
    }
}

/// A server in `folder`, begun by `sh` with the words `start_words`, its
/// port in `<folder>/port`.
fn benchmark_server_start(
    arena: std.mem.Allocator,
    env: *const std.process.EnvMap,
    folder: []const u8,
    comptime start_words: []const u8,
) !std.process.Child {
    const exe = try std.fs.cwd().realpathAlloc(arena, server_exe);
    var server = std.process.Child.init(&.{
        "sh",
        "-c",
        "cd \"$1\" && exec \"$0\" start " ++ start_words ++ " --port=0 --data=data >port 2>log",
        exe,
        folder,
    }, arena);
    server.stdin_behavior = .Ignore;
    server.env_map = env;
    try server.spawn();
    return server;
}

test "benchmark: a site's server refuses the requests' trace and makes no file" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");

    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const Case = struct { name: []const u8, development: bool, answer: []const u8 };
    const cases = [_]Case{
        .{ .name = "site", .development = false, .answer = "error: not a development server" },
        .{ .name = "development", .development = true, .answer = "started" },
    };
    for (cases) |case| {
        const folder_relative = try shell.fmt("./.zig-cache/tmp/framework-int-benchmark-{s}-{s}", .{
            &std.fmt.bytesToHex(random_bytes, .lower), case.name,
        });
        try std.fs.cwd().makePath(folder_relative);
        defer std.fs.cwd().deleteTree(folder_relative) catch {};

        const folder = try std.fs.cwd().realpathAlloc(arena, folder_relative);

        if (!case.development) {
            const exe = try std.fs.cwd().realpathAlloc(arena, server_exe);
            const made = try std.process.Child.run(.{
                .allocator = arena,
                .argv = &.{ exe, "create", "--data=data" },
                .cwd = folder,
                .env_map = &shell.env,
            });
            errdefer std.debug.print("create said: {s}\n", .{made.stderr});
            try std.testing.expectEqual(@as(u8, 0), made.term.Exited);
        }
        var server = if (case.development)
            try benchmark_server_start(arena, &shell.env, folder, "--development")
        else
            try benchmark_server_start(arena, &shell.env, folder, "--address=127.0.0.1");
        defer {
            _ = std.posix.kill(server.id, std.posix.SIG.KILL) catch {};
            _ = server.wait() catch {};
        }

        const port = try port_wait(
            arena,
            try shell.fmt("{s}/port", .{folder}),
            try shell.fmt("{s}/log", .{folder}),
        );

        const file = try shell.fmt("{s}/requests.txt", .{folder});
        var line_buffer: [admin.command_size_max]u8 = undefined;
        var answer_buffer: [admin.answer_size_max]u8 = undefined;
        const line = admin.requests_trace_line(&line_buffer, 1024 * 1024, file);
        const answer = try admin.request(port, line, &answer_buffer, 5);
        errdefer std.debug.print("the {s} server answered: {s}\n", .{ case.name, answer });
        try std.testing.expectEqualStrings(case.answer, answer);
        // The site's server made no file; the development one did.
        const made = if (std.fs.cwd().access(file, .{})) |_| true else |_| false;
        try std.testing.expectEqual(case.development, made);
    }
}

/// The visitor a server names in the cookie it sets for a request that
/// had none, which gave `given` in the benchmark's header.
fn visitor_set(
    port: u16,
    given: reference_given.Given,
    key: *const auth.Key,
    buffer: []u8,
) !u128 {
    var line: [reference_given.line_size]u8 = undefined;
    var head: [256]u8 = undefined;
    const request = try std.fmt.bufPrint(&head, "GET / HTTP/1.1\r\nHost: shop\r\n{s}" ++
        "Connection: close\r\n\r\n", .{reference_given.line_write(&line, given)});
    const answer = try answer_read(
        std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port),
        request,
        0,
        .{ .piece_len = 0, .pause_ms = 0 },
        buffer,
    );
    errdefer std.debug.print("the server answered: {s}\n", .{answer});
    const named = "Set-Cookie: " ++ auth.cookie_name ++ "=";
    const start = (std.mem.indexOf(u8, answer, named) orelse return error.NoCookie) + named.len;
    const value = answer[start..][0..auth.cookie_value_max];
    const identity = auth.verify_cookie(value, key) orelse return error.CookieOfAnotherKey;
    return identity.visitor;
}

test "benchmark: only a development server with the published key takes a given reference" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const own = "0123456789abcdef0123456789abcdef";
    var env_own = std.process.EnvMap.init(arena);
    var env_published = std.process.EnvMap.init(arena);
    var variables = shell.env.iterator();
    // Bounded by the environment.
    while (variables.next()) |variable| {
        try env_own.put(variable.key_ptr.*, variable.value_ptr.*);
        try env_published.put(variable.key_ptr.*, variable.value_ptr.*);
    }
    try env_own.put("SECRET_KEY", own);
    env_published.remove("SECRET_KEY");

    var random_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);
    const refused = "error: not a development server with the published key";
    const Case = struct {
        name: []const u8,
        development: bool,
        env: *const std.process.EnvMap,
        key: auth.Key,
        answer: []const u8,
    };
    const cases = [_]Case{
        // A site: the command is refused, and the header is not looked at.
        .{
            .name = "site",
            .development = false,
            .env = &env_own,
            .key = .init(own),
            .answer = refused,
        },
        // A trial with the site's own key (`restore --as=trial` beside
        // a SECRET_KEY): a person may reach it, so neither does it.
        .{
            .name = "own",
            .development = true,
            .env = &env_own,
            .key = .init(own),
            .answer = refused,
        },
        .{
            .name = "published",
            .development = true,
            .env = &env_published,
            .key = .init(auth.key_development),
            .answer = admin.references_given_answer,
        },
    };
    for (&cases) |*case| {
        const folder_relative = try shell.fmt("./.zig-cache/tmp/framework-int-door-{s}-{s}", .{
            &std.fmt.bytesToHex(random_bytes, .lower), case.name,
        });
        try std.fs.cwd().makePath(folder_relative);
        defer std.fs.cwd().deleteTree(folder_relative) catch {};

        const folder = try std.fs.cwd().realpathAlloc(arena, folder_relative);

        if (!case.development) {
            const exe = try std.fs.cwd().realpathAlloc(arena, server_exe);
            const made = try std.process.Child.run(.{
                .allocator = arena,
                .argv = &.{ exe, "create", "--data=data" },
                .cwd = folder,
                .env_map = case.env,
            });
            errdefer std.debug.print("create said: {s}\n", .{made.stderr});
            try std.testing.expectEqual(@as(u8, 0), made.term.Exited);
        }
        var server = if (case.development)
            try benchmark_server_start(arena, case.env, folder, "--development")
        else
            try benchmark_server_start(arena, case.env, folder, "--address=127.0.0.1");
        defer {
            _ = std.posix.kill(server.id, std.posix.SIG.KILL) catch {};
            _ = server.wait() catch {};
        }

        const port = try port_wait(
            arena,
            try shell.fmt("{s}/port", .{folder}),
            try shell.fmt("{s}/log", .{folder}),
        );
        errdefer std.debug.print("the {s} server\n", .{case.name});
        const given: reference_given.Given = .{
            .reference = 0x1111_2222_3333_4444_5555_6666_7777_8888,
            .visitor = 0x9999_aaaa_bbbb_cccc_dddd_eeee_ffff_0001,
        };
        const buffer = try arena.alloc(u8, 256 * 1024);
        // Before it is told to, no server takes the header.
        try std.testing.expect(try visitor_set(port, given, &case.key, buffer) != given.visitor);

        var answer_buffer: [admin.answer_size_max]u8 = undefined;
        const answer = try admin.request(port, admin.references_given_line, &answer_buffer, 5);
        try std.testing.expectEqualStrings(case.answer, answer);

        // The same reference and visitor sent twice: the server that
        // was told draws what it was given both times; the others draw
        // their own, two of them.
        const first = try visitor_set(port, given, &case.key, buffer);
        const second = try visitor_set(port, given, &case.key, buffer);
        const told = std.mem.eql(u8, case.answer, admin.references_given_answer);
        try std.testing.expectEqual(told, first == given.visitor);
        try std.testing.expectEqual(told, second == given.visitor);
        try std.testing.expectEqual(told, first == second);

        // The count of its answers is a development server's too: a
        // site's makes no file.
        const file = try shell.fmt("{s}/answers.txt", .{folder});
        var line_buffer: [admin.command_size_max]u8 = undefined;
        const counted = try admin.request(
            port,
            admin.answers_counted_line(&line_buffer, file),
            &answer_buffer,
            5,
        );
        const made = if (std.fs.cwd().access(file, .{})) |_| true else |_| false;
        try std.testing.expectEqual(case.development, made);
        if (case.development) {
            try std.testing.expectEqualStrings(admin.answers_counted_answer, counted);
        } else {
            try std.testing.expectEqualStrings("error: not a development server", counted);
        }
    }
}
