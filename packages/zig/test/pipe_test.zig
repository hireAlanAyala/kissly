//! The program itself, started as `replay` starts it: CALLs written to
//! its input, its READY and its answers read from the descriptor it was
//! told, and how it ends.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");

const bytes = @import("bytes.zig");
const calls_test = @import("calls_test.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

/// The program `build.zig` compiled from the app, as a project's is when
/// it is built for a server, and as it is built while it is written.
pub const program = @import("paths").program;
const program_debug = @import("paths").program_debug;

/// How long an answer may take before the test fails instead of waiting
/// for ever: an answer takes under a millisecond, and a loaded machine
/// starts a process in seconds.
const answer_wait_ms = 60 * std.time.ms_per_s;

/// The most the program prints in a test.
const printed_max = 64 * 1024;

/// The program, running.
pub const Running = struct {
    child: std.process.Child,
    /// Where its answers are read.
    answers: std.fs.File,

    pub fn start(which: []const u8) !Running {
        return start_with(which, .Pipe);
    }

    /// One whose refusals are not read: they would fill the pipe they are
    /// printed to, and the program would wait for ever.
    pub fn start_quiet(which: []const u8) !Running {
        return start_with(which, .Ignore);
    }

    fn start_with(which: []const u8, printed: std.process.Child.StdIo) !Running {
        // Not closed when the program is executed: it writes to it.
        const pipe = try std.posix.pipe();
        defer std.posix.close(pipe[1]);

        // The program is not to hold the end that is read here: it would
        // keep its own pipe open.
        _ = try std.posix.fcntl(pipe[0], std.posix.F.SETFD, std.posix.FD_CLOEXEC);

        var number: [12]u8 = undefined;
        const child = try child_start(&.{ which, "replay" }, .{
            "FRAMEWORK_REPLAY_FD",
            try std.fmt.bufPrint(&number, "{d}", .{pipe[1]}),
        }, printed);
        return .{ .child = child, .answers = .{ .handle = pipe[0] } };
    }

    pub fn write(running: *Running, frame: []const u8) !void {
        var size: [4]u8 = undefined;
        std.mem.writeInt(u32, &size, @intCast(frame.len), .little);
        try running.child.stdin.?.writeAll(&size);
        try running.child.stdin.?.writeAll(frame);
    }

    /// The answer to one CALL's frame, until the next is asked.
    pub fn ask(running: *Running, frame: []const u8) ![]const u8 {
        try running.write(frame);
        return (try running.read(&answer_buffer)) orelse error.TestNoAnswer;
    }

    pub fn ready_read(running: *Running) !void {
        const hello = (try running.read(&answer_buffer)) orelse return error.TestNoReady;
        try testing.expect(wire.parse_ready_frame(hello) != null);
    }

    /// The next frame, or null when the program closed its end.
    fn read(running: *Running, buffer: *[wire.frame_max]u8) !?[]const u8 {
        var size_bytes: [4]u8 = undefined;
        const got = try running.read_all(&size_bytes);
        if (got == 0) return null;
        try testing.expectEqual(size_bytes.len, got);
        const size = std.mem.readInt(u32, &size_bytes, .little);
        try testing.expect(size <= wire.frame_max);
        try testing.expectEqual(size, try running.read_all(buffer[0..size]));
        return buffer[0..size];
    }

    fn read_all(running: *Running, buffer: []u8) !usize {
        var used: usize = 0;
        // Each turn reads a byte at least, or ends it.
        while (used < buffer.len) {
            var ready = [_]std.posix.pollfd{.{
                .fd = running.answers.handle,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            if (try std.posix.poll(&ready, answer_wait_ms) == 0) return error.TestNoAnswer;
            const count = try running.answers.read(buffer[used..]);
            if (count == 0) break;
            used += count;
        }
        return used;
    }

    /// Close its input; hold it to the code it ends with, to nothing more
    /// answered, and to what it printed.
    pub fn end(running: *Running, code: u8, printed: []const u8) !void {
        try running.input_end();
        try child_end(&running.child, code, printed);
    }

    /// The end of one that was started quiet.
    pub fn end_quiet(running: *Running, code: u8) !void {
        try running.input_end();
        const out = try running.child.stdout.?.readToEndAlloc(testing.allocator, printed_max);
        defer testing.allocator.free(out);

        try testing.expectEqualStrings("", out);
        const term = try running.child.wait();
        try testing.expectEqual(std.process.Child.Term{ .Exited = code }, term);
    }

    fn input_end(running: *Running) !void {
        defer running.answers.close();

        running.child.stdin.?.close();
        running.child.stdin = null;
        var buffer: [wire.frame_max]u8 = undefined;
        try testing.expectEqual(null, try running.read(&buffer));
    }
};

fn child_start(
    arguments: []const []const u8,
    variable: ?[2][]const u8,
    printed: std.process.Child.StdIo,
) !std.process.Child {
    var child = std.process.Child.init(arguments, testing.allocator);
    child.stdin_behavior = .Pipe;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = printed;
    var environment = std.process.EnvMap.init(testing.allocator);
    defer environment.deinit();

    if (variable) |pair| try environment.put(pair[0], pair[1]);
    child.env_map = &environment;
    try child.spawn();
    child.env_map = null;
    return child;
}

/// Standard output is the developer's: the program prints none.
fn child_end(child: *std.process.Child, code: u8, printed: []const u8) !void {
    const out = try child.stdout.?.readToEndAlloc(testing.allocator, printed_max);
    defer testing.allocator.free(out);

    const err = try child.stderr.?.readToEndAlloc(testing.allocator, printed_max);
    defer testing.allocator.free(err);

    const term = try child.wait();
    try testing.expectEqualStrings(printed, err);
    try testing.expectEqualStrings("", out);
    try testing.expectEqual(std.process.Child.Term{ .Exited = code }, term);
}

/// A CALL's frame.
pub fn call_frame(frame: *Bytes, request_id: u64, name: []const u8, args: []const u8) void {
    frame.used = 0;
    frame.raw(&.{0x10});
    frame.int(u64, request_id, .big);
    frame.sized(name);
    frame.raw(args);
}

var answer_buffer: [wire.frame_max]u8 = undefined;
var expected_buffer: [wire.frame_max]u8 = undefined;

test "the program: READY, an answer to each CALL, and its end when its input ends" {
    var running = try Running.start(program);
    const hello = (try running.read(&answer_buffer)) orelse return error.TestNoReady;
    const ready = wire.parse_ready_frame(hello) orelse return error.TestNoReady;
    try testing.expectEqual(wire.ReadyPayload{
        .version = wire.protocol_version,
        .registry_checksum = comptime wire.registry_checksum(project.Operation),
        .process = 1,
        .handlers_fingerprint = @import("fingerprint").handlers_fingerprint,
        .build_digest = project.build_digest,
        .role = .requests,
    }, ready);

    var route: Bytes = .{};
    route.route_prefetch(0, 0, "/items/" ++ bytes.id_text, "");
    var handle: Bytes = .{};
    handle.handle_render(0, @intFromEnum(project.Operation.get_item), bytes.id, "{}");
    handle.raw(&.{1});
    handle.rows(&.{ "name", "price_cents", "weight", "sold_out" }, 0);
    // As large as a frame may be.
    const large: [wire.frame_max - 12]u8 = @splat('a');
    var frame: Bytes = .{};
    // A refusal among them: the process lives.
    for ([_]struct { []const u8, []const u8, wire.ResultFlag }{
        .{ "route_prefetch", route.slice(), .success },
        .{ "handle_render", handle.slice(), .success },
        .{ "x", &large, .failure },
        .{ "handle_render", route.slice(), .failure },
        .{ "handle_render", handle.slice(), .success },
        .{ "route_prefetch", route.slice(), .success },
    }, 1..) |call, request_id| {
        const name, const args, const flag = call;
        call_frame(&frame, request_id, name, args);
        try running.write(frame.slice());
        const answer = (try running.read(&answer_buffer)) orelse return error.TestNoAnswer;
        const result = wire.parse_sidecar_frame(answer) orelse return error.TestNoFrame;
        try testing.expectEqual(request_id, result.request_id);
        try testing.expectEqual(flag, wire.parse_result_payload(result.payload).?.flag);
        // What `answer` gives in this process: its tests are of that.
        const expected = bytes.Adapter.answer(name, request_id, args, &expected_buffer);
        try testing.expectEqualSlices(u8, expected, answer);
    }
    try running.end(0, "`x` is not built in the Zig sidecar, or is no CALL of this protocol\n" ++
        "handle_render: the CALL ends inside its args\n");
}

test "the program has the stack for two buffers of the page's size, in both ways it is built" {
    const name = "n" ** (protocol.page_max / 2 - 40);
    var call: Bytes = .{};
    calls_test.list_call(&call, &.{ name, name });
    for ([_][]const u8{ program, program_debug }) |which| {
        var running = try Running.start(which);
        _ = (try running.read(&answer_buffer)) orelse return error.TestNoReady;
        var frame: Bytes = .{};
        call_frame(&frame, 1, "handle_render", call.slice());
        try running.write(frame.slice());
        const answer = (try running.read(&answer_buffer)) orelse return error.TestNoAnswer;
        const expected = bytes.Adapter.answer("handle_render", 1, call.slice(), &expected_buffer);
        try testing.expectEqualSlices(u8, expected, answer);
        // Nearly all of both buffers was written.
        try testing.expect(answer.len > protocol.page_max - 40);
        try running.end(0, "");
    }
}

test "the program ends when its input is no CALL, and says so" {
    for ([_]struct { []const u8, []const u8 }{
        .{ "", "" },
        .{ "\x01\x00", "replay: the input ended after 2 bytes of a frame's length\n" },
        .{ "\x01\x00\x04\x00", "replay: a frame of 262145 bytes; the most is 262144 " ++
            "(frame_max)\n" },
        .{ "\x09\x00\x00\x00abc", "replay: the input ended after 3 bytes of a frame of 9\n" },
        .{ "\x00\x00\x00\x00", "replay: a frame of 0 bytes that is no CALL\n" },
        // A RESULT's tag, and a name longer than the frame.
        .{ "\x0b\x00\x00\x00\x11" ++ "\x00" ** 10, "replay: a frame of 11 bytes that " ++
            "is no CALL\n" },
        .{ "\x0b\x00\x00\x00\x10" ++ "\x00" ** 9 ++ "\x01", "replay: a frame of 11 bytes that " ++
            "is no CALL\n" },
    }) |case| {
        const input, const printed = case;
        var running = try Running.start(program);
        _ = (try running.read(&answer_buffer)) orelse return error.TestNoReady;
        try running.child.stdin.?.writeAll(input);
        try running.end(if (input.len == 0) 0 else 1, printed);
    }
}

test "the program started without its command or its descriptor" {
    const usage = "usage: <this program> serve | replay | worker-run\n" ++
        "serve answers the server that started it, replay the CALLs of a pipe,\n" ++
        "worker-run the runs `kissly check` asks for.\n";
    const descriptor = "FRAMEWORK_REPLAY_FD";
    for ([_]struct { []const []const u8, ?[2][]const u8, []const u8 }{
        .{ &.{program}, null, usage },
        .{ &.{ program, "serve", "more" }, null, usage },
        .{ &.{ program, "replay", "more" }, .{ descriptor, "9" }, usage },
        .{ &.{ program, "replay" }, null, "replay: FRAMEWORK_REPLAY_FD is ``: it names the " ++
            "file descriptor answers go to\n" },
        .{ &.{ program, "replay" }, .{ descriptor, "-1" }, "replay: FRAMEWORK_REPLAY_FD is " ++
            "`-1`: it names the file descriptor answers go to\n" },
        // Standard output is the developer's.
        .{ &.{ program, "replay" }, .{ descriptor, "1" }, "replay: FRAMEWORK_REPLAY_FD is " ++
            "`1`: it names the file descriptor answers go to\n" },
    }) |case| {
        const arguments, const variable, const printed = case;
        var child = try child_start(arguments, variable, .Pipe);
        // One that did start would wait for its input, and the test for it.
        child.stdin.?.close();
        child.stdin = null;
        try child_end(&child, 2, printed);
    }
    // A descriptor that is not open: there is nowhere to answer.
    var child = try child_start(&.{ program, "replay" }, .{ descriptor, "999" }, .Pipe);
    try child_end(&child, 1, "replay: cannot write the pipe: NotOpenForWriting\n");
}
