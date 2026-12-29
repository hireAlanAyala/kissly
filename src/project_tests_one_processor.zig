//! Project tests: a built site on a machine with one processor.
//!
//! The server and the process of the handlers look at shared memory without
//! a pause. With one processor between them, each gives it up after a look
//! that found nothing (`framework/processor.zig`, and `look_empty` of
//! `packages/ts/native/shm.c`). Without that, in either of the two, a
//! request waits until Linux takes the processor from the one that looks,
//! and the site is as right and very slow: nothing but a clock finds it.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const linux = std.os.linux;
const paths = @import("framework/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

/// Pages asked for one after the other, timed together. Enough that the few
/// answers a slow server gives at once by chance do not decide.
const run_requests = 100;

/// The most the fastest such run may take: 1 ms a page. Measured on one
/// processor (2026-12-28, i7-14700K, the machine at work for others), the
/// fastest of the runs of eight seconds: 97 us a page, 2,991 with the
/// yield taken out of the server, 3,282 out of the handlers' process,
/// 6,183 out of both. So a machine ten times slower passes, and a side
/// that keeps the processor fails by three times. It fails on a faster
/// machine too: what it waits for is the kernel's turn, which no processor
/// makes shorter.
const run_ns_max = run_requests * std.time.ns_per_ms;

/// How long a run that fast is waited for. A machine that builds something
/// else on the same processor slows most of them, and not every one.
const runs_ns_max = 60 * std.time.ns_per_s;

test "scaffolded project: on one processor the server and the handlers give it to each other" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
    }

    // A process starts with the processors of the thread that starts it:
    // the server takes this one's, and its processes the server's.
    var server = server: {
        const all = try processors_read();
        try linux.sched_setaffinity(0, &processor_last(all));
        defer linux.sched_setaffinity(0, &all) catch {};

        break :server try ProjectServer.start_built(shell, project, 0);
    };
    defer server.stop();
    defer paths.shared_memory_remove(server.port);

    try server.wait_until_body(.GET, "/", "No items yet");
    const log_text = try server.log_read();
    try std.testing.expect(std.mem.indexOf(u8, log_text, "one processor: ") != null);

    const socket = try std.net.tcpConnectToAddress(
        std.net.Address.initIp4(.{ 127, 0, 0, 1 }, server.port),
    );
    defer socket.close();

    var run_ns_min: u64 = std.math.maxInt(u64);
    var timer = try std.time.Timer.start();
    var runs: u32 = 0;
    while (timer.read() < runs_ns_max) : (runs += 1) {
        const start_ns = timer.read();
        for (0..run_requests) |_| try page_get(socket);
        run_ns_min = @min(run_ns_min, timer.read() - start_ns);
        if (run_ns_min <= run_ns_max) return;
    }
    std.debug.print("\non one processor the fastest {d} pages of {d} runs took {d} us each, " ++
        "not {d}: the server or the handlers' process keeps the processor while it waits\n", .{
        run_requests,
        runs,
        run_ns_min / run_requests / std.time.ns_per_us,
        run_ns_max / run_requests / std.time.ns_per_us,
    });
    return error.TestUnexpectedResult;
}

/// One page, on a connection kept open, read to its end.
fn page_get(socket: std.net.Stream) !void {
    try socket.writeAll("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
    var buffer: [64 * 1024]u8 = undefined;
    var received: usize = 0;
    while (received < buffer.len) {
        const count = try socket.read(buffer[received..]);
        if (count == 0) return error.ConnectionClosed;
        received += count;
        const text = buffer[0..received];
        const head_end = std.mem.indexOf(u8, text, "\r\n\r\n") orelse continue;
        try std.testing.expect(std.mem.startsWith(u8, text, "HTTP/1.1 200 "));
        const name = "\r\nContent-Length: ";
        const at = (std.mem.indexOf(u8, text[0..head_end], name) orelse
            return error.TestUnexpectedResult) + name.len;
        const digits_end = std.mem.indexOfScalarPos(u8, text, at, '\r').?;
        const length = try std.fmt.parseInt(usize, text[at..digits_end], 10);
        if (received < head_end + 4 + length) continue;
        assert(received == head_end + 4 + length);
        try std.testing.expect(std.mem.indexOf(u8, text, "No items yet") != null);
        return;
    }
    return error.PageTooLong;
}

fn processors_read() !linux.cpu_set_t {
    var set: linux.cpu_set_t = undefined;
    const result = linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &set);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.E.init(result));
    return set;
}

/// The last of `all` alone: the first takes most of a machine's interrupts.
fn processor_last(all: linux.cpu_set_t) linux.cpu_set_t {
    var last = std.mem.zeroes(linux.cpu_set_t);
    var word_index: usize = all.len;
    while (word_index > 0) {
        word_index -= 1;
        if (all[word_index] == 0) continue;
        const bit: std.math.Log2Int(usize) = @intCast(std.math.log2_int(usize, all[word_index]));
        last[word_index] = @as(usize, 1) << bit;
        return last;
    }
    unreachable; // This thread runs on one.
}
