//! Whether the handlers answer the same when they are asked the same
//! again: each CALL of a run (`check_run.Calls`) given to another
//! handlers' process, and its answer compared with the first, byte for
//! byte.
//!
//! A handler's answer may come only from what its CALL holds. One that
//! counts in a variable of its own, or keeps what an earlier request
//! gave it, answers otherwise in another process, and in production the
//! same request then does one thing after a restart and another before.
//! The clock and the random source are refused as a phase runs
//! (`decision-handler-determinism.md`); what is kept in memory is not
//! seen there, and is seen here.
//!
//! The last CALL is given first: in the order of the run, a process that
//! counts would count the same.

const std = @import("std");
const assert = std.debug.assert;
const check_failure = @import("check_failure.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const replay = @import("replay_command.zig");

/// The longest a CALL may take, in real time: as long as the run gave it
/// (`sim_project.zig`). It has been answered once.
const call_timeout_ms = 30_000;

pub const Again = struct {
    allocator: std.mem.Allocator,
    /// How the handlers are started.
    handlers: []const u8,
    process: ?replay.HandlersProcess = null,
    /// It has said READY.
    ready: bool = false,

    /// Start the process, or another in its place, one that has been
    /// asked nothing. It loads the project while others work.
    pub fn restart(again: *Again) !void {
        again.deinit();
        again.process = try replay.HandlersProcess.start(
            again.allocator,
            again.handlers,
            .held_back,
        );
        again.ready = false;
    }

    pub fn deinit(again: *Again) void {
        if (again.process) |*process| _ = process.end() catch {};
        again.process = null;
    }

    /// The step of a CALL that is answered otherwise now; null when none
    /// is. The last one of the run: what differs is what the steps before
    /// it left behind, and `replay` of it differs too.
    pub fn step_differing(again: *Again, calls: *const check_run.Calls) !?u32 {
        if (again.process == null) try again.restart();
        var step_after: u32 = std.math.maxInt(u32);
        var left = calls.items.items.len;
        while (left > 0) {
            left -= 1;
            const call = &calls.items.items[left];
            assert(call.step <= step_after);
            step_after = call.step;
            if (!try again.answers_same(call)) return call.step;
        }
        return null;
    }

    fn answers_same(again: *Again, call: *const check_run.Calls.Call) !bool {
        const process = &again.process.?;
        var deadline = try replay.Deadline.start(call_timeout_ms);
        if (!again.ready) {
            switch (try process.frame_receive(&deadline)) {
                .frame => again.ready = true,
                .ended, .late => return error.HandlersNeverReady,
            }
        }
        const answer = try answer_get(process, call.call, &deadline) orelse {
            // It ended, or hangs: the other CALLs are another's to answer.
            try again.restart();
            return false;
        };
        return std.mem.eql(u8, answer, call.answer);
    }

    /// Null when the process ends or does not answer.
    pub fn answer_get(
        process: *replay.HandlersProcess,
        call: []const u8,
        deadline: *replay.Deadline,
    ) !?[]const u8 {
        assert(call.len > 0);
        const sent = process.call_send(call, deadline) catch |err| switch (err) {
            error.BrokenPipe => return null,
            else => return err,
        };
        if (sent == .late) return null;
        return switch (try process.frame_receive(deadline)) {
            .frame => |answer| answer,
            .ended, .late => null,
        };
    }
};

pub const label = "asked the same again, the handlers answer otherwise";

/// What is said of a step whose CALL is answered otherwise. `names` are
/// the run's.
pub fn failure_of(
    written: *const check_steps.Test,
    step: u32,
    names: []const check_failure.Name,
) check_failure.Failure {
    assert(step < written.steps.len);
    return .{
        .step = step,
        .at = check_run.Runner.step_at(&written.steps[step]),
        .label = label,
        .note = "an answer may come only from what the handler is given: look for a variable " ++
            "outside the functions that a request changes",
        .names = names,
    };
}
