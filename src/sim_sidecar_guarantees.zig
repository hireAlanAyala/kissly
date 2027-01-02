//! Sidecar sim tests: a save the database refuses to finish
//! (`src/database_guarantees.zig`, promises 4 and 35). COMMIT returns an
//! error, on each of the three roads to one: a request, an action a
//! worker's run named, a cron's run. The server stops at it: nobody is
//! told "saved", and nobody "nothing was changed", which it does not
//! know then.
//!
//! The server is a child process here, forked with the simulation in it,
//! since its end is what is tested. It tells what it came to through a
//! pipe. SQLite's own hook refuses the COMMIT (`sqlite3_commit_hook`),
//! so the error is SQLite's and goes the way a disk's would. A disk that
//! refuses one under a real server: `integration_tests_saves.zig`.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const assert = std.debug.assert;
const App = @import("app.zig");
const ops = @import("project_names.zig").ops;
const c = @import("dte/sqlite.zig").c;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const TestHarness = sidecar_harness.TestHarness;
const lamp_read = sidecar_harness.lamp_read;

const Road = enum { request, named, cron };

const purge: App.Operation = ops.purge_login_codes;

const answer_named: sidecar_harness.WorkerAnswer = .{ .named = .{
    .operation = sidecar_harness.worker_named,
    .id = sidecar_harness.worker_dispatch_id,
    .data = "{\"charge_id\":\"ch_1\"}",
} };

/// The ticks a cron takes to be due and run, and an answer to come.
const ticks_max = 20_000;

/// What the server came to, told in this order.
const Told = enum(u8) {
    /// A COMMIT was refused.
    refused = 'r',
    /// The server went on: it answered, or took the run as done.
    went_on = 'g',
};

const Ended = struct {
    status: u32,
    told: [2]u8,
    told_count: usize,
    said: []const u8,
};

/// Run the road in a child whose COMMIT is refused, to its end.
fn commit_refused(h: *TestHarness, road: Road, said: []u8) !Ended {
    const told_pipe = try posix.pipe();
    defer posix.close(told_pipe[0]);

    const said_pipe = try posix.pipe();
    defer posix.close(said_pipe[0]);

    const child = try posix.fork();
    if (child == 0) {
        posix.setrlimit(.CORE, .{ .cur = 0, .max = 0 }) catch posix.exit(2);
        posix.dup2(said_pipe[1], posix.STDERR_FILENO) catch posix.exit(2);
        const code = c.sqlite3_commit_hook(h.storage.db, refuse, @constCast(&told_pipe[1]));
        assert(code == null);
        const went_on = road_go(h, road) catch false;
        if (went_on) tell(told_pipe[1], .went_on);
        posix.exit(0);
    }
    posix.close(told_pipe[1]);
    posix.close(said_pipe[1]);

    // Until it closes its standard error, which its end does; what does
    // not fit is read and let go.
    var said_count: usize = 0;
    var dropped: [4096]u8 = undefined;
    while (true) {
        const room = if (said_count < said.len) said[said_count..] else &dropped;
        const count = try posix.read(said_pipe[0], room);
        if (count == 0) break;
        if (said_count < said.len) said_count += count;
    }
    var ended: Ended = .{
        .status = posix.waitpid(child, 0).status,
        .told = undefined,
        .told_count = 0,
        .said = said[0..said_count],
    };
    ended.told_count = try posix.read(told_pipe[0], &ended.told);
    return ended;
}

/// SQLite's commit hook: not zero refuses the COMMIT, which returns an
/// error and rolls back.
fn refuse(context: ?*anyopaque) callconv(.c) c_int {
    const fd: *const posix.fd_t = @ptrCast(@alignCast(context.?));
    tell(fd.*, .refused);
    return 1;
}

fn tell(fd: posix.fd_t, told: Told) void {
    const count = posix.write(fd, &.{@intFromEnum(told)}) catch posix.exit(3);
    assert(count == 1);
}

/// Take the road, whose save is the lamp's version, up to what follows
/// its COMMIT. False: that did not come.
fn road_go(h: *TestHarness, road: Road) !bool {
    switch (road) {
        .request => {
            h.inject_post();
            return h.wait_response() != null;
        },
        .named => {
            h.worker_answer(answer_named);
            for (0..ticks_max) |_| {
                h.tick_all();
                if (h.server.pending_index.len == 0) return true;
            }
        },
        .cron => {
            const index = for (App.crons(), 0..) |cron, index| {
                if (cron == purge) break index;
            } else unreachable;
            const runs_before = h.sidecar.cron_calls_processed;
            for (0..ticks_max) |_| {
                h.tick_all();
                if (h.sidecar.cron_calls_processed == runs_before) continue;
                if (h.server.cron_schedule.entries[index].state == .waiting) return true;
            }
        },
    }
    return false;
}

/// A server at the start of the road: a lamp in the database, and a
/// handler that writes its next version.
fn road_prepare(h: *TestHarness, road: Road) !void {
    try h.init_options(.{ .wal = true });
    errdefer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    try std.testing.expect(h.storage.execute(sidecar_harness.lamp_insert, .{}));
    switch (road) {
        .request => h.sidecar.write_sql = sidecar_harness.lamp_version_bump,
        .named => {
            _ = try h.dispatch_worker();
            h.sidecar.write_sql = sidecar_harness.lamp_version_bump;
        },
        .cron => {
            h.sidecar.cron_operation = purge;
            h.sidecar.cron_write_sql = sidecar_harness.lamp_version_bump;
        },
    }
}

fn expect_stops(road: Road) !void {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var h: TestHarness = undefined;
    try road_prepare(&h, road);
    defer h.deinit();

    var said: [64 * 1024]u8 = undefined;
    const ended = try commit_refused(&h, road, &said);
    errdefer std.debug.print("{s}: status {d}, told \"{s}\", said:\n{s}\n", .{
        @tagName(road), ended.status, ended.told[0..ended.told_count], ended.said,
    });
    // The COMMIT was refused, and nothing came after it.
    try std.testing.expectEqualStrings("r", ended.told[0..ended.told_count]);
    try std.testing.expect(posix.W.IFSIGNALED(ended.status));
    try std.testing.expectEqual(@as(u32, posix.SIG.ABRT), posix.W.TERMSIG(ended.status));
    // It says what stopped it: the words a developer finds in the log.
    try std.testing.expect(std.mem.indexOf(u8, ended.said, "sqlite3_exec failed: ") != null);
}

/// The same road with a COMMIT that is not refused.
fn expect_goes_on(road: Road) !void {
    var h: TestHarness = undefined;
    try road_prepare(&h, road);
    defer h.deinit();

    const version = lamp_read(&h).version;
    try std.testing.expect(try road_go(&h, road));
    try std.testing.expectEqual(version + 1, lamp_read(&h).version);
}

test "guarantees: a request whose COMMIT returns an error is not answered, and the server stops" {
    try expect_stops(.request);
}

test "guarantees: a request whose COMMIT succeeds is answered" {
    try expect_goes_on(.request);
}

test "guarantees: an action a worker's run named whose COMMIT returns an error stops the server" {
    try expect_stops(.named);
}

test "guarantees: an action a worker's run named whose COMMIT succeeds is resolved" {
    try expect_goes_on(.named);
}

test "guarantees: a cron's run whose COMMIT returns an error stops the server" {
    try expect_stops(.cron);
}

test "guarantees: a cron's run whose COMMIT succeeds is saved" {
    try expect_goes_on(.cron);
}
