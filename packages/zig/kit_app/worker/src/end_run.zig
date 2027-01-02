//! How a worker's run ends: by the action it names, or, when it names
//! none, as a run that failed.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };
pub const Prefetch = struct {};

pub const Given = struct { at: []const u8, text: []const u8 };

// [worker] .end_run
// timeout 30s
// failed .run_failed
pub fn end_run(ctx: t.WorkerContext(Given), _: *t.ReadDb) !void {
    if (std.mem.eql(u8, ctx.data.at, "unsaid")) return;
    t.action.run_ended(ctx.id, .{ .text = ctx.data.text });
}

pub const Ended = struct { text: []const u8 };
pub const EndedRequest = t.RequestContext(Ended);
pub const EndedContext = t.HandlerContext(Prefetch, Ended, Status);

// [prefetch] .run_ended
pub fn ended_prefetch(_: EndedRequest, _: *t.Storage) t.Queries(Prefetch) {
    return .{};
}

// [handle] .run_ended
pub fn ended_handle(_: EndedContext, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

pub const Failed = struct { worker: []const u8, ended: []const u8, reason: []const u8 };
pub const FailedRequest = t.RequestContext(Failed);
pub const FailedContext = t.HandlerContext(Prefetch, Failed, Status);

// [prefetch] .run_failed
pub fn failed_prefetch(_: FailedRequest, _: *t.Storage) t.Queries(Prefetch) {
    return .{};
}

// [handle] .run_failed
pub fn failed_handle(_: FailedContext, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}
