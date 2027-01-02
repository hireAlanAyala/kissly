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
//! request's reference, and twice would read as two failures. Nor is why
//! this process could not start, when the server asks for that in a file
//! (`start_failure_say`).
//!
//! One process, one CALL at a time. The server starts this program for
//! requests and, for a project with a worker, again for workers
//! (`FRAMEWORK_ROLE`): a process of workers runs one worker's run at a
//! time, and its queries wait for the server's answers (`worker.zig`).

const std = @import("std");
const assert = std.debug.assert;
const adapter = @import("adapter");
const store = adapter.store;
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
    assert(c.SIDECAR_ROLE_WORKER == @intFromEnum(wire.ProcessRole.worker));
}

/// The CALL being answered, which the core copies in and clears, and its
/// answer. Static, as the process answers one at a time.
var call_bytes: [wire.frame_max]u8 = @splat(0);
var answer_bytes: [wire.frame_max]u8 = @splat(0);
/// The answer to the query of a worker's run that stands, which the core
/// copies in: the run's CALL is read until the run ends, so it has a
/// frame of its own.
var reply_bytes: [wire.frame_max]u8 = @splat(0);

/// How long a process whose run the server stopped waits for the server
/// to take the run's place back before it exits anyway. The server takes
/// it at its next look, a few milliseconds away, and what the process
/// stored is read whether or not it is still there.
const collected_wait_ms_max = 1000;
/// How long a run that waits to try the store again sleeps between two
/// looks for the server's stop.
const store_wait_step_ms = 50;

/// The most bytes of the core's words for an open it refused: a line with
/// a path of at most 108 bytes in it, and room for twice that.
const refusal_size_max = 512;

/// The environment variable that names the file the server made for why
/// this process could not start (`src/dte/start_failure.zig`).
const start_failure_variable = "FRAMEWORK_START_FAILURE";
/// The most bytes of a reason: the core's words, or this file's, and the
/// "serve: " before them. The server reads up to 8 KiB.
const start_failure_size_max = refusal_size_max + 64;

/// Serve until the server closes its socket, and return the code to exit
/// with: 1, as the TypeScript adapter's. A process with no server to serve
/// has not done what it was started for, whoever closed.
pub fn serve(comptime Adapter: type, comptime Runner: type) u8 {
    const opened = open() orelse return 1;
    const core = opened.core;
    if (opened.worker and Runner.workers_count == 0) {
        start_failure_say("this project has no [worker], and this process was started as " ++
            "one of workers (FRAMEWORK_ROLE)");
        return 1;
    }
    var frame: ?*c.sidecar_frame = null;
    expect_ok(c.sidecar_frame_open(core, &call_bytes, call_bytes.len, &frame));
    var reply: ?*c.sidecar_frame = null;
    if (opened.worker) {
        expect_ok(c.sidecar_frame_open(core, &reply_bytes, reply_bytes.len, &reply));
    }

    // The actions are compiled in, so what READY says is true from the
    // start: this process answers the next CALL.
    var hello: c.sidecar_ready_options = .{
        .registry_checksum = comptime wire.registry_checksum(project.Operation),
    };
    std.mem.writeInt(u128, &hello.handlers_fingerprint, adapter.handlers_fingerprint, .big);
    std.mem.writeInt(u128, &hello.build_digest, @import("actions").build_digest, .big);
    switch (c.sidecar_ready(core, &hello)) {
        c.SIDECAR_OK => {},
        c.SIDECAR_ENDED => return 1,
        else => unreachable,
    }

    // For the life of the process: each turn takes one CALL, or sleeps.
    while (true) {
        var call: c.sidecar_call = undefined;
        switch (c.sidecar_take(core, frame, &call)) {
            c.SIDECAR_OK => if (opened.worker) {
                if (run_serve(Runner, core, &call, reply.?)) |code| return code;
            } else {
                call_serve(Adapter, core, &call);
            },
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

const Opened = struct { core: *c.sidecar_core, worker: bool };

fn open() ?Opened {
    var words: [refusal_size_max]u8 = @splat(0);
    const options: c.sidecar_options = .{ .message = &words, .message_size = words.len };
    var core: ?*c.sidecar_core = null;
    switch (c.sidecar_open(&options, &core)) {
        c.SIDECAR_OK => {},
        c.SIDECAR_REFUSED => {
            start_failure_say(std.mem.sliceTo(&words, 0));
            return null;
        },
        else => unreachable,
    }
    var info: c.sidecar_info = undefined;
    expect_ok(c.sidecar_info_read(core, &info));
    assert(info.role == c.SIDECAR_ROLE_REQUESTS or info.role == c.SIDECAR_ROLE_WORKER);
    return .{ .core = core.?, .worker = info.role == c.SIDECAR_ROLE_WORKER };
}

/// Leave why this process could not start with the server that started it,
/// in the file it made, which it reads as this process ends and says once,
/// however many starts fail for it. One that is not there (no server that
/// makes one, or another file system) is not made, and the reason is
/// printed.
fn start_failure_say(why: []const u8) void {
    assert(why.len <= refusal_size_max);
    var buffer: [start_failure_size_max]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "serve: {s}\n", .{why}) catch unreachable;
    if (std.posix.getenv(start_failure_variable)) |path| {
        if (start_failure_write(path, text)) return else |_| {} // Printed instead.
    }
    std.debug.print("{s}", .{text});
}

fn start_failure_write(path: []const u8, text: []const u8) !void {
    const file = try std.fs.cwd().openFile(path, .{ .mode = .write_only });
    defer file.close();

    try file.writeAll(text);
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

/// What hands a run's queries to the server and waits for each answer.
const Asking = struct {
    core: *c.sidecar_core,
    ticket: u64,
    reply: *c.sidecar_frame,
    /// The server is gone, or its answer was not the query's: the run is
    /// told it was stopped, and the process ends there (`end`).
    ended: bool = false,

    /// The run goes no further, and neither does the process: a worker's
    /// function cannot be left from outside it but by the process's end,
    /// and the server starts another. A run that failed is finished with
    /// its failure first, and the process ends at once after: the server
    /// reads a RESULT that is whole whether or not its process is still
    /// there. Before the finish the process says it is leaving
    /// (`sidecar_leave`), which the failure then carries: the server gives
    /// it no run after this one, which would be lost with the process.
    fn end(context: *anyopaque, result: ?[]const u8) noreturn {
        const asking: *Asking = @ptrCast(@alignCast(context));
        // As the loop ends when the server does: nothing is finished.
        if (asking.ended) std.posix.exit(1);
        const failure = result orelse std.posix.exit(stopped_finish(asking.core, asking.ticket));
        assert(failure.len >= wire.result_prefix_size);
        if (c.sidecar_stopped(asking.core, asking.ticket) == c.SIDECAR_STOPPED) {
            std.posix.exit(stopped_finish(asking.core, asking.ticket));
        }
        switch (c.sidecar_leave(asking.core)) {
            // The server closed first: it gives this process nothing.
            c.SIDECAR_OK, c.SIDECAR_ENDED => {},
            else => unreachable,
        }
        expect_ok(c.sidecar_finish(asking.core, asking.ticket, failure.ptr, @intCast(failure.len)));
        std.debug.print("serve: exiting after a run that a read of its failed in\n", .{});
        std.posix.exit(0);
    }

    /// A further try of the store waits first, by the core's wait, which
    /// the server's end cuts short, and looks for the server's stop as it
    /// does.
    fn fetch(context: *anyopaque, request: *const store.Request) store.Answer {
        const asking: *Asking = @ptrCast(@alignCast(context));
        if (asking.ended) return .stopped;
        var waited_ms: u32 = 0;
        while (true) : (waited_ms += store_wait_step_ms) {
            switch (c.sidecar_stopped(asking.core, asking.ticket)) {
                c.SIDECAR_OK => {},
                c.SIDECAR_STOPPED => return .stopped,
                else => unreachable,
            }
            if (waited_ms >= request.after_ms) break;
            switch (c.sidecar_wait(asking.core, store_wait_step_ms)) {
                c.SIDECAR_OK => {},
                c.SIDECAR_ENDED => {
                    asking.ended = true;
                    return .stopped;
                },
                else => unreachable,
            }
        }
        return store.send(request);
    }

    fn ask(context: *anyopaque, query: []const u8) adapter.worker.Reply {
        const asking: *Asking = @ptrCast(@alignCast(context));
        if (asking.ended) return .stopped;
        switch (c.sidecar_query(asking.core, asking.ticket, query.ptr, @intCast(query.len))) {
            c.SIDECAR_OK => {},
            c.SIDECAR_STOPPED => return .stopped,
            // One more than a run may ask is refused before it comes here
            // (`worker.zig`), and each waits for the one before it.
            else => unreachable,
        }
        // Each turn looks once for the answer, and sleeps as the core says.
        while (true) {
            var size: u32 = 0;
            switch (c.sidecar_reply(asking.core, asking.ticket, asking.reply, &size)) {
                c.SIDECAR_OK => return .{ .answer = reply_bytes[0..size] },
                c.SIDECAR_STOPPED => return .stopped,
                c.SIDECAR_WAITING => {},
                // Not this query's answer: the server, or the region, is not
                // to be gone on with.
                c.SIDECAR_BROKEN => {
                    std.debug.print("serve: the answer to a worker's query is not that " ++
                        "query's; this process ends\n", .{});
                    asking.ended = true;
                    return .stopped;
                },
                else => unreachable,
            }
            var ms: u32 = 0;
            switch (c.sidecar_wait_arm(asking.core, &ms)) {
                c.SIDECAR_OK => {},
                c.SIDECAR_WAITING => switch (c.sidecar_wait(asking.core, ms)) {
                    c.SIDECAR_OK => {},
                    c.SIDECAR_ENDED => asking.ended = true,
                    else => unreachable,
                },
                c.SIDECAR_ENDED => asking.ended = true,
                else => unreachable,
            }
            if (asking.ended) return .stopped;
        }
    }
};

/// Run the worker of one CALL and finish it. The code to exit with when
/// the process is to end; null to take the next.
fn run_serve(
    comptime Runner: type,
    core: *c.sidecar_core,
    call: *const c.sidecar_call,
    reply: *c.sidecar_frame,
) ?u8 {
    assert(call.frame_len <= wire.frame_max);
    assert(call.name_offset + call.name_len <= call.args_offset);
    assert(call.args_offset <= call.frame_len);
    // Taken only after the server gave it up: nothing of it runs.
    if (c.sidecar_stopped(core, call.ticket) == c.SIDECAR_STOPPED) {
        return stopped_finish(core, call.ticket);
    }
    var asking: Asking = .{ .core = core, .ticket = call.ticket, .reply = reply };
    const answer = Runner.run_call(
        call_bytes[call.name_offset..][0..call.name_len],
        call.request_id,
        call_bytes[call.args_offset..call.frame_len],
        .{
            .context = &asking,
            .ask = Asking.ask,
            .fetch = Asking.fetch,
            .end = Asking.end,
        },
        &answer_bytes,
    );
    // A read that found the server gone ended the process.
    assert(!asking.ended);
    defer @memset(answer_bytes[0..answer.len], 0);

    assert(answer.len >= wire.result_prefix_size);
    if (c.sidecar_stopped(core, call.ticket) == c.SIDECAR_STOPPED) {
        return stopped_finish(core, call.ticket);
    }
    expect_ok(c.sidecar_finish(core, call.ticket, answer.ptr, @intCast(answer.len)));
    return null;
}

/// A run the server stopped is finished with nothing, and its process
/// exits once the server has the run's place back: not a failure of the
/// process, and the server starts another.
fn stopped_finish(core: *c.sidecar_core, ticket: u64) u8 {
    expect_ok(c.sidecar_finish(core, ticket, null, 0));
    // By the core's wait, a millisecond at a time: a server that has
    // ended is waited for no longer.
    var waited_ms: u32 = 0;
    while (waited_ms < collected_wait_ms_max) : (waited_ms += 1) {
        switch (c.sidecar_collected(core, ticket)) {
            c.SIDECAR_OK => break,
            c.SIDECAR_WAITING => switch (c.sidecar_wait(core, 1)) {
                c.SIDECAR_OK => {},
                c.SIDECAR_ENDED => break,
                else => unreachable,
            },
            else => unreachable,
        }
    }
    std.debug.print("serve: exiting after a run the server stopped\n", .{});
    return 0;
}

/// Of a call that is refused only for a mistake of this file's.
fn expect_ok(status: c.sidecar_status) void {
    assert(status == c.SIDECAR_OK);
}
