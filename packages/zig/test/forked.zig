//! A worker's run in a process of its own, for the adapter's tests. A
//! server's run has one, and a run that a read failed in, or that was
//! stopped, ends its process there (`worker.Asker.end`): a test that
//! asked for it here would end with it. So each run is a copy of the
//! test's process (fork), and what it leaves is read from memory the two
//! share: its RESULT, how it ended, and what the test's stand-in for the
//! server was asked.

const std = @import("std");
const testing = std.testing;
const protocol = @import("protocol");
const stdx = @import("stdx");
const adapter = @import("adapter");

const bytes = @import("bytes.zig");

const wire = protocol.wire;

/// How a run ended.
pub const How = enum(u8) {
    /// Its process said nothing: it died.
    unsaid,
    /// The worker's function returned.
    returned,
    /// A read of its failed, and the run ended there, as failed.
    read_failed,
    /// It was stopped, and ended at the read that saw it.
    stopped,
};

pub const Run = struct {
    how: How,
    /// Null for a run that was stopped.
    result: ?[]const u8,
};

const Ended = struct {
    how: How,
    untouched: bool,
    size: u32,
    bytes: [wire.frame_max]u8,
};

var ended: ?*Ended = null;
var out: [wire.frame_max]u8 = @splat(0xa5);

/// Memory this process and the run's share. It is kept for the life of
/// the tests: what a stand-in holds points into it.
fn shared(comptime T: type) !*T {
    const mapped = try std.posix.mmap(
        null,
        @sizeOf(T),
        std.posix.PROT.READ | std.posix.PROT.WRITE,
        .{ .TYPE = .SHARED, .ANONYMOUS = true },
        -1,
        0,
    );
    return @ptrCast(mapped.ptr);
}

/// Run the worker `name`, its reads answered by `context`, which is what
/// the run left it when this returns.
pub fn run(
    comptime Runner: type,
    name: []const u8,
    args: []const u8,
    comptime Context: type,
    context: *Context,
    ask: *const fn (*anyopaque, []const u8) adapter.worker.Reply,
    fetch: ?*const fn (*anyopaque, *const adapter.store.Request) adapter.store.Answer,
) !Run {
    const kept = ended orelse try shared(Ended);
    ended = kept;
    kept.how = .unsaid;
    const outside = try shared(Context);
    outside.* = context.*;

    const process = try std.posix.fork();
    if (process == 0) {
        const asker: adapter.worker.Asker = .{
            .context = outside,
            .ask = ask,
            .fetch = fetch,
            .end = end,
        };
        const result = Runner.run_call(name, bytes.request_id, args, asker, &out);
        // Nothing of a run stays when it has ended.
        kept.untouched = adapter.memory.untouched();
        finish(.returned, result);
    }
    const status = std.posix.waitpid(process, 0).status;
    context.* = outside.*;
    if (!std.posix.W.IFEXITED(status)) return error.TestRunDied;
    if (std.posix.W.EXITSTATUS(status) != 0) return error.TestRunDied;
    switch (kept.how) {
        .unsaid => return error.TestRunUnsaid,
        .returned => try testing.expect(kept.untouched),
        .read_failed => {},
        .stopped => return .{ .how = .stopped, .result = null },
    }
    return .{ .how = kept.how, .result = kept.bytes[0..kept.size] };
}

fn end(_: *anyopaque, result: ?[]const u8) noreturn {
    finish(if (result == null) .stopped else .read_failed, result);
}

fn finish(how: How, result: ?[]const u8) noreturn {
    const kept = ended.?;
    if (result) |given| {
        stdx.copy_disjoint(.exact, u8, kept.bytes[0..given.len], given);
        kept.size = @intCast(given.len);
    }
    kept.how = how;
    std.posix.exit(0);
}
