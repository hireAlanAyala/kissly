//! The adapter beside a running server: CALLs taken from the shared
//! memory the server names in this process's environment, each answered
//! by the function that answers them over the pipe (`replay_pipe.zig`).
//! `packages/ts/src/sidecar.ts` is the TypeScript adapter's.
//!
//! Everything about the shared memory and the server's socket is the
//! core's (`packages/core/sidecar_core.h`): where they are, READY's
//! bytes, a CALL's hand-off, how long to sleep. This file calls the
//! header's functions and touches neither. The core finishes a CALL it
//! cannot read, one cut inside its header, with no answer; it never
//! comes here, and the server fails that one request. One whose header is
//! whole and whose args are cut is the adapter's to refuse, with an answer.
//!
//! A failure's reason is not printed: the server logs it with the
//! request's reference, and twice would read as two failures.
//!
//! One process, one CALL at a time, requests alone: no worker runs here.

const std = @import("std");
const assert = std.debug.assert;
const adapter = @import("adapter");
const project = @import("project");
const protocol = @import("protocol");

const c = @cImport(@cInclude("sidecar_core.h"));

const wire = protocol.wire;

comptime {
    // Pair: the header this is compiled with is of the protocol the
    // answers are written in.
    assert(c.SIDECAR_PROTOCOL == wire.protocol_version);
    assert(c.SIDECAR_FRAME_MAX == wire.frame_max);
    assert(c.SIDECAR_ROLE_REQUESTS == @intFromEnum(wire.ProcessRole.requests));
}

/// The CALL being answered, which the core copies in and clears, and its
/// answer. Static, as the process answers one at a time.
var call_bytes: [wire.frame_max]u8 = @splat(0);
var answer_bytes: [wire.frame_max]u8 = @splat(0);

/// The most bytes of the core's words for an open it refused: a line with
/// a path of at most 108 bytes in it, and room for twice that.
const refusal_size_max = 512;

/// Serve until the server closes its socket, and return the code to exit
/// with: 1, as the TypeScript adapter's. A process with no server to serve
/// has not done what it was started for, whoever closed.
pub fn serve(comptime Adapter: type) u8 {
    const core = open() orelse return 1;
    var frame: ?*c.sidecar_frame = null;
    expect_ok(c.sidecar_frame_open(core, &call_bytes, call_bytes.len, &frame));

    // The actions are compiled in, so what READY says is true from the
    // start: this process answers the next CALL.
    var hello: c.sidecar_ready_options = .{
        .registry_checksum = comptime wire.registry_checksum(project.Operation),
    };
    std.mem.writeInt(u128, &hello.handlers_fingerprint, adapter.handlers_fingerprint, .big);
    std.mem.writeInt(u128, &hello.build_digest, project.build_digest, .big);
    switch (c.sidecar_ready(core, &hello)) {
        c.SIDECAR_OK => {},
        c.SIDECAR_ENDED => return 1,
        else => unreachable,
    }

    // For the life of the process: each turn takes one CALL, or sleeps.
    while (true) {
        var call: c.sidecar_call = undefined;
        switch (c.sidecar_take(core, frame, &call)) {
            c.SIDECAR_OK => call_serve(Adapter, core, &call),
            // How long is the core's to say: 0 for a while after a CALL, when
            // the next look is at once, and never for ever.
            c.SIDECAR_NONE => if (call.idle_ms > 0) {
                switch (c.sidecar_wait(core, call.idle_ms)) {
                    c.SIDECAR_OK => {},
                    c.SIDECAR_ENDED => return 1,
                    else => unreachable,
                }
            },
            c.SIDECAR_ENDED => return 1,
            else => unreachable,
        }
    }
}

fn open() ?*c.sidecar_core {
    var words: [refusal_size_max]u8 = @splat(0);
    const options: c.sidecar_options = .{ .message = &words, .message_size = words.len };
    var core: ?*c.sidecar_core = null;
    switch (c.sidecar_open(&options, &core)) {
        c.SIDECAR_OK => {},
        c.SIDECAR_REFUSED => {
            std.debug.print("serve: {s}\n", .{std.mem.sliceTo(&words, 0)});
            return null;
        },
        else => unreachable,
    }
    var info: c.sidecar_info = undefined;
    expect_ok(c.sidecar_info_read(core, &info));
    if (info.role != c.SIDECAR_ROLE_REQUESTS) {
        std.debug.print("serve: the Zig sidecar runs no worker yet, and this process was " ++
            "started as one (FRAMEWORK_ROLE)\n", .{});
        return null;
    }
    return core;
}

fn call_serve(comptime Adapter: type, core: *c.sidecar_core, call: *const c.sidecar_call) void {
    assert(call.frame_len <= wire.frame_max);
    assert(call.name_offset + call.name_len <= call.args_offset);
    assert(call.args_offset <= call.frame_len);
    const answer = Adapter.answer(
        call_bytes[call.name_offset..][0..call.name_len],
        call.request_id,
        call_bytes[call.args_offset..call.frame_len],
        &answer_bytes,
    );
    assert(answer.len >= wire.result_prefix_size);
    expect_ok(c.sidecar_finish(core, call.ticket, answer.ptr, @intCast(answer.len)));
    @memset(answer_bytes[0..answer.len], 0);
}

/// Of a call that is refused only for a mistake of this file's.
fn expect_ok(status: c.sidecar_status) void {
    assert(status == c.SIDECAR_OK);
}
