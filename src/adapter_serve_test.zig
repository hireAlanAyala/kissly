//! The Zig adapter's program beside a server's shared memory and socket
//! (`packages/zig/src/serve.zig`), started as a server starts it. This is
//! the server's side, with its real code (`dte/shm_bus.zig`), which
//! writes the CALLs and checks that each answer is whole: `zig build
//! test-zig-adapter`. That the answers are right is held over the pipe,
//! by the same function.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;
const testing = std.testing;
const project = @import("project");
/// The program as it is built for a server, and as it is built while its
/// actions are written, whose stack is whole.
const program = @import("paths").program;
const program_debug = @import("paths").program_debug;
const stdx = @import("stdx");

const protocol = @import("dte/protocol.zig");
const sidecar_dispatch = @import("dte/sidecar_dispatch.zig");
const start_failure = @import("dte/start_failure.zig");
const testing_paths = @import("dte/testing/paths.zig");

const Bus = @import("dte/shm_bus.zig").SharedMemoryBusType(.{ .slot_count = 2 });

/// The process's id, as a server gives one.
const process_id = 0x7000_1234;

/// How long anything is waited for before the test fails: each takes
/// milliseconds, and a loaded machine starts a process in seconds.
const wait_ms_max = 60 * std.time.ms_per_s;

/// How long the program is left with nothing to do.
const rest_ms = 3 * std.time.ms_per_s;

/// The most processor time it may take meanwhile: a twentieth of the
/// time, the adapter kit's bound for one that is asleep. It looks once a
/// millisecond; one that looks without a pause takes all of it.
const rest_cpu_ms_max = rest_ms / 20;

/// A `/proc/<pid>/stat` line: under 52 numbers and a name of 16 bytes.
const stat_size_max = 1024;

/// The most the program prints in a test: a panic's words and its stack.
const printed_max = 1024 * 1024;

const Server = struct {
    bus: Bus = .{},
    child: std.process.Child = undefined,
    listener: posix.socket_t = -1,
    socket: posix.socket_t = -1,
    request_id: u64 = 0x1122_3344,
    answered: u32 = 0,
    broken: u32 = 0,
    flag: protocol.ResultFlag = .failure,

    fn start(server: *Server, comptime name: []const u8, which: []const u8) !void {
        var name_buffer: [64]u8 = undefined;
        const shm = try std.fmt.bufPrint(&name_buffer, "adapter-serve-" ++ name ++ "-{d}", .{
            std.os.linux.getpid(),
        });
        try server.bus.create(shm, on_frame, on_broken, server);
        errdefer server.bus.deinit();
        server.bus.set_ready();

        var path_buffer: [testing_paths.path_max]u8 = undefined;
        const path = testing_paths.temporary(&path_buffer, "adapter_serve_" ++ name, ".sock");
        var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = @splat(0) };
        assert(path.len < address.path.len);
        stdx.copy_disjoint(.exact, u8, address.path[0..path.len], path);
        const flags = posix.SOCK.STREAM | posix.SOCK.CLOEXEC;
        server.listener = try posix.socket(posix.AF.UNIX, flags, 0);
        errdefer posix.close(server.listener);
        try posix.bind(server.listener, @ptrCast(&address), @sizeOf(posix.sockaddr.un));
        defer posix.unlink(path) catch {};

        try posix.listen(server.listener, 1);

        var environment = std.process.EnvMap.init(testing.allocator);
        defer environment.deinit();

        try environment.put("SHM", shm);
        try environment.put("SOCK", path);
        try environment.put("FRAMEWORK_ROLE", @tagName(protocol.ProcessRole.requests));
        try environment.put("FRAMEWORK_PROCESS", std.fmt.comptimePrint("{d}", .{process_id}));
        server.child = std.process.Child.init(&.{ which, "serve" }, testing.allocator);
        server.child.env_map = &environment;
        server.child.stdin_behavior = .Ignore;
        server.child.stdout_behavior = .Ignore;
        server.child.stderr_behavior = .Pipe;
        try server.child.spawn();
        server.child.env_map = null;
        errdefer _ = server.child.kill() catch {};

        try server.ready_expect();
    }

    /// The program is ended by now: each test holds how.
    fn end(server: *Server) void {
        if (server.socket != -1) posix.close(server.socket);
        posix.close(server.listener);
        server.bus.deinit();
    }

    fn ready_expect(server: *Server) !void {
        try readable_wait(server.listener);
        server.socket = try posix.accept(server.listener, null, null, posix.SOCK.CLOEXEC);
        var frame: [8 + protocol.ready_frame_size]u8 = undefined;
        var used: usize = 0;
        while (used < frame.len) {
            try readable_wait(server.socket);
            const count = try posix.read(server.socket, frame[used..]);
            if (count == 0) return error.TestNoReady;
            used += count;
        }
        try testing.expectEqual(protocol.ReadyPayload{
            .version = protocol.protocol_version,
            .registry_checksum = comptime protocol.registry_checksum(project.Operation),
            .process = process_id,
            .handlers_fingerprint = @import("fingerprint").handlers_fingerprint,
            .build_digest = project.build_digest,
            .role = .requests,
        }, protocol.parse_ready_frame(frame[8..]).?);
    }

    fn readable_wait(descriptor: posix.fd_t) !void {
        var polled = [_]posix.pollfd{.{
            .fd = descriptor,
            .events = posix.POLL.IN,
            .revents = 0,
        }};
        if (try posix.poll(&polled, wait_ms_max) == 0) return error.TestProgramSilent;
    }

    /// Give the program the first CALL of a GET of `path`.
    fn call(server: *Server, path: []const u8) void {
        server.request_id += 1;
        const buffer = server.bus.get_slot_request_buf(0).?;
        const size = sidecar_dispatch.build_route_prefetch_frame(buffer, server.request_id, &.{
            .context = .{
                .now_us = 1_765_000_000_123_456,
                .visitor = 7,
                .user = 0,
                .seed = @splat(3),
                .dispatch = .{ .page = 0, .order = 0 },
            },
            .method = .get,
            .path = path,
            .body = "",
        });
        server.bus.finalize_slot_send(0, @intCast(size), process_id);
    }

    /// Wait for the next answer, and hold it to one of success.
    fn answer_expect(server: *Server) !void {
        const answered = server.answered;
        for (0..wait_ms_max) |_| {
            server.bus.poll_responses();
            try testing.expectEqual(0, server.broken);
            if (server.answered == answered) {
                std.time.sleep(std.time.ns_per_ms);
                continue;
            }
            try testing.expectEqual(answered + 1, server.answered);
            return testing.expectEqual(protocol.ResultFlag.success, server.flag);
        }
        return error.TestNoAnswer;
    }

    fn on_frame(context: *anyopaque, _: u8, frame: []const u8) void {
        const server: *Server = @ptrCast(@alignCast(context));
        const parsed = protocol.parse_sidecar_frame(frame) orelse return;
        const result = protocol.parse_result_payload(parsed.payload) orelse return;
        server.flag = result.flag;
        server.answered += 1;
    }

    fn on_broken(context: *anyopaque, _: u8, _: []const u8) void {
        const server: *Server = @ptrCast(@alignCast(context));
        server.broken += 1;
    }

    /// The processor time the program has had, in the kernel's ticks.
    fn cpu_ticks(server: *const Server) !u64 {
        var path_buffer: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "/proc/{d}/stat", .{server.child.id});
        var buffer: [stat_size_max]u8 = undefined;
        const stat = try std.fs.cwd().readFile(path, &buffer);
        // proc(5): utime and stime are fields 14 and 15, and the name,
        // which may hold a space, is the second, in parentheses.
        const name_end = std.mem.lastIndexOfScalar(u8, stat, ')').?;
        var fields = std.mem.tokenizeScalar(u8, stat[name_end + 1 ..], ' ');
        for (3..14) |_| _ = fields.next().?;
        const user = try std.fmt.parseInt(u64, fields.next().?, 10);
        const system = try std.fmt.parseInt(u64, fields.next().?, 10);
        return user + system;
    }

    /// Wait for the program to end by itself. What it printed is the
    /// caller's to free.
    fn end_wait(server: *Server) !struct { term: std.process.Child.Term, printed: []const u8 } {
        const pipe = server.child.stderr.?;
        var printed = std.ArrayList(u8).init(testing.allocator);
        errdefer printed.deinit();

        var chunk: [4096]u8 = undefined;
        while (printed.items.len < printed_max) {
            try readable_wait(pipe.handle);
            const count = try pipe.read(&chunk);
            if (count == 0) break;
            try printed.appendSlice(chunk[0..count]);
        }
        return .{ .term = try server.child.wait(), .printed = try printed.toOwnedSlice() };
    }
};

test "serve: it answers, sleeps when idle, answers after a rest, and ends with the server" {
    var server: Server = .{};
    try server.start("rest", program);
    defer server.end();
    errdefer _ = server.child.kill() catch {};

    server.call("/leap/2024");
    try server.answer_expect();

    // Past the milliseconds after a CALL in which it looks without a pause.
    std.time.sleep(100 * std.time.ns_per_ms);
    const ticks_before = try server.cpu_ticks();
    std.time.sleep(rest_ms * std.time.ns_per_ms);
    const ticks = try server.cpu_ticks() - ticks_before;
    // Linux counts these in hundredths of a second on every machine.
    const cpu_ms = ticks * 10;
    if (cpu_ms > rest_cpu_ms_max) {
        std.debug.print("idle for {d} ms, the program took {d} ms of processor time; " ++
            "the most is {d}\n", .{ rest_ms, cpu_ms, rest_cpu_ms_max });
        return error.TestNotAsleep;
    }

    server.call("/leap/2024");
    try server.answer_expect();

    posix.close(server.socket);
    server.socket = -1;
    const ended = try server.end_wait();
    defer testing.allocator.free(ended.printed);

    try testing.expectEqualStrings("", ended.printed);
    try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, ended.term);
}

test "serve: why it cannot start is left in the server's file, when there is one" {
    var path_buffer: [testing_paths.path_max]u8 = undefined;
    const path = testing_paths.temporary(&path_buffer, "adapter_serve_start", ".said");
    defer std.fs.cwd().deleteFile(path) catch {};

    // No file: printed, and none is made.
    const printed = try start_refused(path);
    defer testing.allocator.free(printed);

    try testing.expect(std.mem.startsWith(u8, printed, "serve: "));
    try testing.expect(std.mem.indexOf(u8, printed, "SHM") != null);
    try testing.expectError(error.FileNotFound, std.fs.cwd().access(path, .{}));

    // The server's: the same words there, and nothing printed.
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = "" });
    const nothing = try start_refused(path);
    defer testing.allocator.free(nothing);

    var said_buffer: [start_failure.size_max]u8 = undefined;
    try testing.expectEqualStrings("", nothing);
    try testing.expectEqualStrings(printed, try std.fs.cwd().readFile(path, &said_buffer));
}

/// Start the program with no server to serve, and `path` named as the file
/// for why it could not start. What it printed, which is the caller's to
/// free.
fn start_refused(path: []const u8) ![]const u8 {
    var environment = std.process.EnvMap.init(testing.allocator);
    defer environment.deinit();

    try environment.put(start_failure.env_name, path);
    const ran = try std.process.Child.run(.{
        .allocator = testing.allocator,
        .argv = &.{ program, "serve" },
        .env_map = &environment,
        .max_output_bytes = printed_max,
    });
    defer testing.allocator.free(ran.stdout);
    errdefer testing.allocator.free(ran.stderr);

    try testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, ran.term);
    return ran.stderr;
}

test "serve: a panic ends the process, with its words and its stack and no answer" {
    var server: Server = .{};
    try server.start("panic", program_debug);
    defer server.end();
    errdefer _ = server.child.kill() catch {};

    // `app/src/leap.zig` asserts on the year.
    server.call("/leap/2023");
    const ended = try server.end_wait();
    defer testing.allocator.free(ended.printed);

    errdefer std.debug.print("{s}\n", .{ended.printed});
    try testing.expectEqual(std.process.Child.Term{ .Signal = posix.SIG.ABRT }, ended.term);
    try testing.expect(std.mem.indexOf(u8, ended.printed, "reached unreachable code") != null);
    try testing.expect(std.mem.indexOf(u8, ended.printed, "leap.zig:19") != null);
    server.bus.poll_responses();
    try testing.expectEqual(0, server.answered);
    try testing.expectEqual(0, server.broken);
}
