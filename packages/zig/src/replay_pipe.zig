//! The adapter over a pipe, as `kissly replay` and `kissly check` run it
//! (`packages/ts/src/replay.ts` is the other; the server's side is
//! `src/replay_command.zig`): CALLs come in on standard input, and the
//! answers go out on the file descriptor `FRAMEWORK_REPLAY_FD` names.
//! Each frame, both ways, is `[len: u32 LE][frame]`. The first frame
//! written is a READY. It ends when its input does.
//!
//! Standard output is the developer's, for what an action prints;
//! standard error too, where a failure's reason is written.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");

const encode = @import("encode.zig");

const handlers_fingerprint = @import("root.zig").handlers_fingerprint;

const wire = protocol.wire;

/// The environment variable that names the descriptor answers go to.
pub const answers_variable = "FRAMEWORK_REPLAY_FD";

/// Set to 1 by `kissly check` when it reads what an action printed: it has
/// said already why the CALL failed (`packages/ts/src/bin/framework-replay.ts`).
const quiet_variable = "FRAMEWORK_REPLAY_QUIET";

/// The process READY names: never a live sidecar's, so no server gives it
/// work by this number.
const replay_process = 1;

/// `[tag 0x10][request_id: u64 BE][name_len: u16 BE]`, before the name.
const call_header_size = 1 + 8 + 2;

/// The frame that came in and the one that goes out: static, the process
/// answers one CALL at a time. Zeros but for the CALL being answered.
var call_frame: [wire.frame_max]u8 = @splat(0);
var answer_frame: [wire.frame_max]u8 = @splat(0);

pub const Error = error{
    /// The input is not a server's: a frame over `frame_max`, one that
    /// ends early, or one that is no CALL. Said on standard error.
    InputMalformed,
    /// The pipes cannot be read or written. Said on standard error.
    PipeBroken,
};

/// Write the READY, then answer every CALL until the input ends.
pub fn serve(comptime Adapter: type, input: std.fs.File, output: std.fs.File) Error!void {
    var hello: [wire.ready_frame_size]u8 = undefined;
    encode.ready(&hello, .{
        .registry_checksum = comptime wire.registry_checksum(project.Operation),
        .process = replay_process,
        .handlers_fingerprint = handlers_fingerprint,
        .build_digest = @import("actions").build_digest,
        .role = .requests,
    });
    try frame_write(output, &hello);

    const quiet = std.mem.eql(u8, std.posix.getenv(quiet_variable) orelse "", "1");
    // Each turn answers one CALL.
    while (try frame_read(input)) |frame| {
        const call = call_read(frame) orelse {
            std.debug.print("replay: a frame of {d} bytes that is no CALL\n", .{frame.len});
            return error.InputMalformed;
        };
        const answer = Adapter.answer(call.name, call.request_id, call.args, &answer_frame);
        if (!quiet) failure_say(answer);
        try frame_write(output, answer);
        @memset(answer_frame[0..answer.len], 0);
        @memset(call_frame[0..frame.len], 0);
    }
}

pub const Call = struct { request_id: u64, name: []const u8, args: []const u8 };

/// A CALL frame taken apart, or null when the bytes are not one.
pub fn call_read(frame: []const u8) ?Call {
    if (frame.len < call_header_size) return null;
    if (frame[0] != @intFromEnum(wire.CallTag.call)) return null;
    const name_size = std.mem.readInt(u16, frame[9..11], .big);
    if (name_size > frame.len - call_header_size) return null;
    return .{
        .request_id = std.mem.readInt(u64, frame[1..9], .big),
        .name = frame[call_header_size..][0..name_size],
        .args = frame[call_header_size + name_size ..],
    };
}

/// The next frame, or null when the input ended before one.
fn frame_read(input: std.fs.File) Error!?[]const u8 {
    var size_bytes: [4]u8 = undefined;
    const size_read = input.readAll(&size_bytes) catch |err| return broken("read", err);
    if (size_read == 0) return null;
    if (size_read < size_bytes.len) {
        std.debug.print("replay: the input ended after {d} bytes of a frame's length\n", .{
            size_read,
        });
        return error.InputMalformed;
    }
    const size = std.mem.readInt(u32, &size_bytes, .little);
    if (size > wire.frame_max) {
        std.debug.print("replay: a frame of {d} bytes; the most is {d} (frame_max)\n", .{
            size, wire.frame_max,
        });
        return error.InputMalformed;
    }
    const read = input.readAll(call_frame[0..size]) catch |err| return broken("read", err);
    if (read < size) {
        std.debug.print("replay: the input ended after {d} bytes of a frame of {d}\n", .{
            read, size,
        });
        return error.InputMalformed;
    }
    return call_frame[0..size];
}

fn frame_write(output: std.fs.File, frame: []const u8) Error!void {
    assert(frame.len > 0);
    assert(frame.len <= wire.frame_max);
    var size_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &size_bytes, @intCast(frame.len), .little);
    output.writeAll(&size_bytes) catch |err| return broken("write", err);
    output.writeAll(frame) catch |err| return broken("write", err);
}

fn broken(what: []const u8, err: anyerror) Error {
    std.debug.print("replay: cannot {s} the pipe: {s}\n", .{ what, @errorName(err) });
    return error.PipeBroken;
}

/// A failure's reason, for whoever watches the process.
fn failure_say(answer: []const u8) void {
    assert(answer.len >= wire.result_prefix_size);
    if (answer[wire.result_prefix_size - 1] != @intFromEnum(wire.ResultFlag.failure)) return;
    const said = wire.parse_failure(answer[wire.result_prefix_size..]) orelse unreachable;
    std.debug.print("{s}\n", .{said.text});
}
