//! The hand-off between the real server's bus and Node's real native
//! code, two processes on a real region: what must stay true when the
//! hand-off is moved to the core (`docs/plans/sidecar-core.md`, step 2),
//! proved on today's code first.
//!
//! The test is the server: `dte/shm_bus.zig`, unchanged, as `main.zig`
//! makes it. The other side is a Node process that runs the SDK's request
//! loop over its native code and answers as its CALLs tell it
//! (`packages/ts/test/handoff_process.ts`). Nothing here is decided by
//! how fast either runs: the test waits for a word of the region or for a
//! file the process writes, each with a bound, and what it plants it
//! plants while the process waits or after it has finished.
//!
//!   - A handler given up on, which goes on writing everything it was
//!     given and everything it returned, changes nobody's answer.
//!   - A stray write into the request id of a finished answer is refused
//!     by the server. One anywhere else is on record as what the bus hands
//!     on: a frame has no checksum.
//!   - No byte past a CALL's end reaches a handler, after a long CALL
//!     and a short one.
//!
//! In `test-project` because it needs Node and the native code this
//! build compiled, as the CLI's install has them.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const stdx = @import("stdx");
const protocol = @import("dte/protocol.zig");
const shm_bus = @import("dte/shm_bus.zig");
const Shell = @import("shell.zig");

const Bus = shm_bus.SharedMemoryBusType(.{ .slot_count = 2 });

/// The process's id, as the server gives one: never 0.
const process_id: u64 = 0x4A0D_0FF5;

/// How long the test waits for the other process, at most: a word, or a
/// file. tsx starts in seconds on a machine that is busy.
const wait_interval_ms = 1;
const wait_count_max = 60_000;

/// What the bus told the server: answers whole, and answers refused.
const Seen = struct {
    frames: u32 = 0,
    broken: u32 = 0,
    frame: [protocol.frame_max]u8 = undefined,
    frame_len: usize = 0,
    why: [64]u8 = undefined,
    why_len: usize = 0,

    fn on_frame(context: *anyopaque, _: u8, frame: []const u8) void {
        const seen: *Seen = @ptrCast(@alignCast(context));
        seen.frames += 1;
        stdx.copy_disjoint(.exact, u8, seen.frame[0..frame.len], frame);
        seen.frame_len = frame.len;
    }

    fn on_broken(context: *anyopaque, _: u8, why: []const u8) void {
        const seen: *Seen = @ptrCast(@alignCast(context));
        seen.broken += 1;
        stdx.copy_disjoint(.exact, u8, seen.why[0..why.len], why);
        seen.why_len = why.len;
    }

    fn payload(seen: *const Seen) []const u8 {
        assert(seen.frame_len >= protocol.result_prefix_size);
        return seen.frame[protocol.result_prefix_size..seen.frame_len];
    }
};

/// The server's bus on a region of this test's own, and the Node process
/// that answers on it.
const Pair = struct {
    shell: *Shell,
    seen: *Seen,
    bus: *Bus,
    tmp: std.testing.TmpDir,
    folder: []const u8,
    child: std.process.Child,
    request_id: u64 = 100,
    args: []u8,

    fn start(pair: *Pair, comptime name: []const u8) !void {
        const shell = try Shell.create(std.testing.allocator);
        errdefer shell.destroy();

        const arena = shell.arena.allocator();
        const seen = try arena.create(Seen);
        seen.* = .{};
        const bus = try arena.create(Bus);
        bus.* = .{};
        const region = try shell.fmt("framework-handoff-" ++ name ++ "-{d}", .{
            std.os.linux.getpid(),
        });
        try bus.create(region, Seen.on_frame, Seen.on_broken, seen);
        errdefer bus.deinit();

        bus.set_ready();

        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        const folder = try tmp.dir.realpathAlloc(arena, ".");
        const root = try shell.project_root.realpathAlloc(arena, ".");
        // Node itself, as the server starts it: one process, which the
        // test ends by its id.
        var child = std.process.Child.init(&.{
            "node",
            "--import",
            "tsx",
            "packages/ts/test/handoff_process.ts",
            region,
            try shell.fmt("{d}", .{process_id}),
            folder,
        }, arena);
        child.cwd = root;
        child.env_map = &shell.env;
        child.stdin_behavior = .Ignore;
        try child.spawn();
        pair.* = .{
            .shell = shell,
            .seen = seen,
            .bus = bus,
            .tmp = tmp,
            .folder = folder,
            .child = child,
            .args = try arena.alloc(u8, protocol.frame_max),
        };
        pair.file_wait("ready") catch |err| {
            _ = pair.child.kill() catch {};
            return err;
        };
    }

    /// The process is told to end, and is waited for; then the region and
    /// the files go.
    fn end(pair: *Pair) !void {
        const frames_before = pair.seen.frames;
        try pair.call(0, "x");
        try std.testing.expectEqual(frames_before + 1, pair.seen.frames);
        const term = try pair.child.wait();
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
        pair.files_end();
    }

    /// For a test that failed: the process by its id, and no other.
    fn end_killed(pair: *Pair) void {
        _ = pair.child.kill() catch {};
        pair.files_end();
    }

    fn files_end(pair: *Pair) void {
        pair.bus.deinit();
        pair.tmp.cleanup();
        pair.shell.destroy();
    }

    fn file_wait(pair: *Pair, name: []const u8) !void {
        for (0..wait_count_max) |_| {
            if (pair.tmp.dir.access(name, .{})) |_| return else |_| {}
            std.time.sleep(wait_interval_ms * std.time.ns_per_ms);
        }
        std.debug.print("the process never wrote the file '{s}'\n", .{name});
        return error.ProcessNeverSaidSo;
    }

    /// Publish a CALL in `slot` whose args are `args`. Its request id.
    fn publish(pair: *Pair, slot: u8, args: []const u8) u64 {
        assert(args.len > 0);
        pair.request_id += 1;
        const request = pair.bus.get_slot_request_buf(slot).?;
        const len = protocol.build_call(request, pair.request_id, "handle_render", args).?;
        pair.bus.finalize_slot_send(slot, @intCast(len), process_id);
        return pair.request_id;
    }

    /// Wait until the process has finished the slot's assignment
    /// (`done = g`), and read nothing of its answer: the server has not
    /// looked yet.
    fn done_wait(pair: *Pair, slot: u8) !void {
        const header = &pair.bus.region.?.slots[slot].header;
        const assignment = @atomicLoad(u64, &header.assignment, .seq_cst);
        assert(assignment != 0);
        for (0..wait_count_max) |_| {
            if (@atomicLoad(u64, &header.done, .seq_cst) == assignment) return;
            std.time.sleep(wait_interval_ms * std.time.ns_per_ms);
        }
        return error.ProcessNeverFinished;
    }

    /// A CALL published, finished by the process, and taken by the
    /// server: what the bus said of it is in `seen`.
    fn call(pair: *Pair, slot: u8, args: []const u8) !void {
        _ = pair.publish(slot, args);
        try pair.done_wait(slot);
        pair.bus.poll_responses();
        try std.testing.expect(pair.bus.slot_available(slot));
    }

    /// The answer the server took last is the echo of `args`, for the
    /// request published last.
    fn echo_expect(pair: *const Pair, args: []const u8) !void {
        const frame = pair.seen.frame[0..pair.seen.frame_len];
        try std.testing.expectEqual(@intFromEnum(protocol.CallTag.result), frame[0]);
        try std.testing.expectEqual(pair.request_id, std.mem.readInt(u64, frame[1..9], .big));
        try std.testing.expectEqual(@as(u8, 0), frame[9]);
        try std.testing.expectEqualSlices(u8, args[1..], pair.seen.payload());
    }
};

test "handoff, Node: a handler given up on that goes on writing changes nobody's answer" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var pair: Pair = undefined;
    try pair.start("abandoned");
    errdefer pair.end_killed();

    // CALL A, in slot 0. Its handler runs, and waits.
    _ = pair.publish(0, "w" ++ "amount=1111;" ** 8);
    try pair.file_wait("running");
    // The server gives A up while its handler runs, and tells nobody: the
    // handler goes on, and answers. The slot is the server's again when
    // the process has finished it; nothing of A's answer is read.
    pair.bus.release(0);
    try pair.tmp.dir.writeFile(.{ .sub_path = "go", .data = "" });
    try pair.done_wait(0);
    pair.bus.poll_responses();
    try std.testing.expect(pair.bus.slot_available(0));
    try std.testing.expectEqual(@as(u32, 0), pair.seen.frames);
    try std.testing.expectEqual(@as(u32, 0), pair.seen.broken);

    // CALL B, in the same slot, to the same process. Before it answers,
    // its handler writes over everything A's handler was given and
    // everything it returned, as A's code would if it ran on.
    const args_b = "s" ++ "amount=2222;" ** 8;
    try pair.call(0, args_b);
    try std.testing.expectEqual(@as(u32, 1), pair.seen.frames);
    try std.testing.expectEqual(@as(u32, 0), pair.seen.broken);
    try pair.echo_expect(args_b);

    // And the next, in the other slot and in this one: theirs as well.
    for ([_]u8{ 1, 0 }) |slot| {
        const args = "e" ++ "amount=3333;" ** 8;
        try pair.call(slot, args);
        try pair.echo_expect(args);
    }
    try std.testing.expectEqual(@as(u32, 3), pair.seen.frames);
    try std.testing.expectEqual(@as(u32, 0), pair.seen.broken);
    try pair.end();
}

test "handoff, Node: a stray write into a finished answer: which the server's bus refuses" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var pair: Pair = undefined;
    try pair.start("stray");
    errdefer pair.end_killed();

    const args = "e" ++ "amount=101000;";
    // Untouched, the answer is taken whole: what follows is refused for
    // the write, and for nothing else.
    try pair.call(0, args);
    try std.testing.expectEqual(@as(u32, 1), pair.seen.frames);
    try pair.echo_expect(args);

    // Each write lands after the process stored `done`, and before the
    // server looks. One in the request id is refused: the answer is
    // another request's. One anywhere else is not, by the bus: a frame
    // has no checksum. What the bus hands on is read by the answer's
    // parser, which refuses an unknown flag and a length that is not the
    // answer's own; a byte of a value it takes as it is
    // (docs/internal/sidecar-protocol.md, "What nobody is told of").
    const Stray = union(enum) { byte: struct { at: u32, xor: u8 }, length: i32 };
    const value_at = protocol.result_prefix_size + "amount=".len;
    const answer_len = protocol.result_prefix_size + args.len - 1;
    const strays = [_]struct { write: Stray, refused: bool }{
        .{ .write = .{ .byte = .{ .at = 1, .xor = 0x01 } }, .refused = true },
        .{ .write = .{ .byte = .{ .at = 8, .xor = 0x80 } }, .refused = true },
        // One bit of the value, a digit that becomes another digit, the
        // answer's flag, its last byte, and its length, both ways.
        .{ .write = .{ .byte = .{ .at = value_at, .xor = 0x01 } }, .refused = false },
        .{ .write = .{ .byte = .{ .at = value_at + 1, .xor = '0' ^ '9' } }, .refused = false },
        .{ .write = .{ .byte = .{ .at = 9, .xor = 0x01 } }, .refused = false },
        .{ .write = .{ .byte = .{ .at = answer_len - 1, .xor = 0xff } }, .refused = false },
        .{ .write = .{ .length = -1 }, .refused = false },
        .{ .write = .{ .length = 1 }, .refused = false },
    };
    var frames: u32 = 1;
    var broken: u32 = 0;
    for (strays, 1..) |stray, round| {
        errdefer std.debug.print("the stray write of round {d}: {}\n", .{ round, stray });
        _ = pair.publish(0, args);
        try pair.done_wait(0);
        const slot = &pair.bus.region.?.slots[0];
        try std.testing.expectEqual(@as(u32, answer_len), slot.header.response_len);
        switch (stray.write) {
            .byte => |byte| slot.response[byte.at] ^= byte.xor,
            .length => |by| slot.header.response_len = @intCast(@as(i32, answer_len) + by),
        }
        pair.bus.poll_responses();
        if (stray.refused) {
            broken += 1;
            const why = pair.seen.why[0..pair.seen.why_len];
            try std.testing.expectEqualStrings("another request's", why);
        } else {
            frames += 1;
        }
        try std.testing.expectEqual(frames, pair.seen.frames);
        try std.testing.expectEqual(broken, pair.seen.broken);
        // Either way the slot is the server's again.
        try std.testing.expect(pair.bus.slot_available(0));
    }

    // The same CALL after them is answered whole.
    try pair.call(0, args);
    try std.testing.expectEqual(frames + 1, pair.seen.frames);
    try pair.echo_expect(args);
    try pair.end();
}

test "handoff, Node: no byte past a CALL's end reaches a handler, a long CALL then a short" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var pair: Pair = undefined;
    try pair.start("past");
    errdefer pair.end_killed();

    // A long CALL: every byte of its args is 0xAA, to the area's end.
    const call_header_size = 1 + 8 + 2 + "handle_render".len;
    const long = pair.args[0 .. protocol.frame_max - call_header_size];
    @memset(long, 0xaa);
    long[0] = 'e';
    // Then a short one, in the same slot and in the other: the process
    // copies every CALL into one buffer of its own.
    for ([_]u8{ 0, 1 }) |slot_short| {
        try pair.call(0, long);
        try pair.echo_expect(long);

        const short = "r" ++ "\x01\x02\x03\x04";
        try pair.call(slot_short, short);
        const report = pair.seen.payload();
        try std.testing.expectEqual(@as(usize, 12), report.len);
        // Its args are the CALL's own, to the byte.
        try std.testing.expectEqual(@as(u32, short.len), std.mem.readInt(u32, report[0..4], .big));
        // The memory behind them holds nothing else,
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, report[4..8], .big));
        // and no byte of the long CALL.
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, report[8..12], .big));

        const echoed = "e" ++ "short";
        try pair.call(slot_short, echoed);
        try pair.echo_expect(echoed);
    }
    try std.testing.expectEqual(@as(u32, 0), pair.seen.broken);
    try pair.end();
}
