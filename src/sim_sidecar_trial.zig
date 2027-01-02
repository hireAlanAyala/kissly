//! Sidecar simulation tests: a server that does not run every cron and
//! worker, as one on a database that was put back as a trial
//! (`dte/runs.zig`). It runs the ones its start named, and of the others
//! no CALL is ever sent: an action that asks for such a worker commits,
//! the worker's run is ended in its place, and its failure action is
//! told `no_answer` with why; such a cron is never due.
//!
//! The harness is given what the server runs, and fails a test when its
//! sidecar or a worker process of its is sent a CALL of any other
//! (`TestHarness.call_allowed`, `SimSidecar.runs`): what these tests
//! show does not rest on the server's own asserts.

const std = @import("std");
const assert = std.debug.assert;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const protocol = @import("dte/protocol.zig");
const pd = @import("dte/pending_dispatch.zig");
const App = @import("app.zig");
const project_names = @import("project_names.zig");
const ops = project_names.ops;
const operation_named = project_names.operation_named;
const operation_number = project_names.operation_number;
const marks = @import("dte/marks.zig");
const constants = @import("dte/constants.zig");
const runs_file = @import("dte/runs.zig");
const wal = @import("dte/wal.zig");
const project = @import("project");
const TestHarness = sidecar_harness.TestHarness;
const Server = sidecar_harness.Server;
const Runs = Server.Workers.Runs;
const worker_operation = sidecar_harness.worker_operation;
const worker_operation_second = sidecar_harness.worker_operation_second;
const worker_name = sidecar_harness.worker_name;
const worker_name_second = sidecar_harness.worker_name_second;
const worker_dispatch_id = sidecar_harness.worker_dispatch_id;
const worker_dispatch_body = sidecar_harness.worker_dispatch_body;

const purge: App.Operation = ops.purge_login_codes;
const second: App.Operation = operation_number(project.cron_second);

comptime {
    assert(project_names.crons.len == 2);
    assert(project_names.crons[0] == second);
    assert(project_names.crons[1] == purge);
    assert(operation_named(worker_operation).is_worker());
    assert(operation_named(worker_operation_second).is_worker());
}

const purge_index = 1;
const second_index = 0;

/// What the start of a trial named: these, and nothing else.
fn trial(named: []const App.Operation) Runs {
    var runs = Runs.nothing;
    for (named) |operation| runs.name(operation);
    return runs;
}

/// Nothing is pending and no pipeline slot is busy.
fn settled(h: *TestHarness) bool {
    return h.server.pending_index.len == 0 and h.pipeline_idle();
}

fn dispatch_held(h: *TestHarness) bool {
    return h.server.pending_index.held_count() > 0;
}

/// The body the failure action of `worker` is given when the worker was
/// not run, written here and not by the code under test.
fn body_not_run(buf: []u8, worker: App.Operation) []const u8 {
    return std.fmt.bufPrint(buf, "{{\"worker\":\"{s}\",\"ended\":\"no_answer\"," ++
        "\"reason\":\"not run: this database is a trial, and its start did not name this " ++
        "worker\",\"data\":{s}}}", .{
        App.operation_name(worker), worker_dispatch_body,
    }) catch unreachable;
}

/// A request whose handle asks for `worker`: answered as saved.
fn ask(h: *TestHarness, name: []const u8) !void {
    h.sidecar.dispatch_worker_name = name;
    h.inject_post();
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    h.sidecar.dispatch_worker_name = null;
    h.prepare_next_request();
}

fn cron_slots(h: *TestHarness) u32 {
    var count: u32 = 0;
    for (h.server.pipeline_slots) |*slot| count += @intFromBool(slot.kind == .cron);
    return count;
}

test "trial: an action that asks for a worker is saved; no run, its failure action is told" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    try h.failures_record(8, false);
    // Its worker processes are ready and idle: nothing but the server
    // keeps a run from them.
    h.connect_sidecar();
    h.connect_http();
    const idle = Server.Workers.worker_channels_idle(&h.server);
    try std.testing.expectEqual(h.workers.len, @as(usize, idle.count));

    const op_before = h.wal.?.op;
    const said = marks.check(Server.Workers.not_run_said);
    try ask(&h, worker_name);
    h.run_until(settled);
    try said.expect_hit();

    // No CALL of the worker: not one was recorded at the worker
    // processes' side, and no worker slot was ever taken.
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expect(h.worker_slots_free());
    // Its failure action ran once, told `no_answer` and why.
    try std.testing.expectEqual(@as(u32, 1), h.sidecar.submitted_handle_calls);
    const seen = &h.sidecar.submitted_handle_last.?;
    try std.testing.expectEqual(App.worker_failure(worker_operation), seen.operation);
    try std.testing.expectEqual(worker_dispatch_id, seen.id);
    var buf: [protocol.worker_failure_body_max]u8 = undefined;
    try std.testing.expectEqualStrings(body_not_run(&buf, worker_operation), seen.body());
    try std.testing.expectEqualStrings(
        "not run: this database is a trial, and its start did not name this worker",
        runs_file.reason_not_run,
    );
    // The log: the action's entry, the run's end (entry 5), and the
    // failure action's, which resolves the dispatch.
    try std.testing.expectEqual(op_before + 3, h.wal.?.op);
    const entry = try h.wal_entry_last();
    try std.testing.expectEqual(wal.EntryFlags.completion_failure, entry.entry_flags);
    try std.testing.expectEqual(op_before, entry.completes_op);
    // The place is free, and nothing failed: no record.
    try std.testing.expectEqual(@as(u16, 0), h.server.pending_index.len);
    try std.testing.expectEqual(@as(u32, 0), h.failures_count());
    try std.testing.expectEqual(@as(u64, 1), h.server.runs.not_run_total);
    try std.testing.expectEqual(
        @as(u32, 1),
        h.server.runs.not_run[@intFromEnum(worker_operation)],
    );
}

test "trial: more actions in a row than a worker has places: none is refused for room" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const count = constants.worker_places_max + 1;
    for (0..count) |_| {
        try ask(&h, worker_name);
        h.run_until(settled);
    }
    try std.testing.expectEqual(@as(u32, count), h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expectEqual(@as(u64, count), h.server.runs.not_run_total);
}

test "trial: the minutes of every cron pass: no run, no slot, no failure, no backoff" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    try h.failures_record(8, false);
    const failed = marks.check("cron .");
    h.connect_sidecar();
    // Three times the longer interval, and the backoff a failure would
    // be given: a cron that could run did, many times.
    const ticks = 3 * App.cron_intervals_ticks()[second_index] + constants.cron_backoff_max_ticks;
    for (0..ticks) |_| {
        h.tick_all();
        try std.testing.expectEqual(@as(u32, 0), cron_slots(&h));
        try std.testing.expectEqual(@as(?u8, null), h.server.cron_schedule.running);
    }
    try failed.expect_not_hit();
    try std.testing.expectEqual(@as(u32, 0), h.sidecar.cron_calls_processed);
    try std.testing.expectEqual(@as(u32, 0), h.sidecar.cron_prefetches_processed);
    try std.testing.expectEqual(@as(u32, 0), h.failures_count());
    for (h.server.cron_schedule.entries[0..project_names.crons.len]) |*entry| {
        try std.testing.expect(entry.state == .off);
        try std.testing.expectEqual(@as(u32, 0), entry.failures);
        try std.testing.expectEqual(@as(u32, 0), entry.wait_ticks);
        try std.testing.expectEqual(@as(u32, 0), entry.late_ticks);
    }
    // The server still answers.
    h.connect_http();
    h.inject_post();
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
}

/// One of two dispatches is resolved.
fn one_dispatch_left(h: *TestHarness) bool {
    return h.server.pending_index.len == 1 and h.pipeline_idle();
}

test "trial: one worker named and one not: the first runs to its end, the second is told" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{worker_operation_second}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    // One action asks for both.
    h.sidecar.dispatch_worker_name = worker_name;
    h.sidecar.dispatch_worker_name_second = worker_name_second;
    h.inject_post();
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    h.sidecar.dispatch_worker_name = null;
    h.sidecar.dispatch_worker_name_second = null;

    h.run_until(TestHarness.worker_in_flight);
    const index = h.worker_in_flight_index().?;
    // Read from the run and not from the log's last entry: the worker
    // not named is ended at the next poll, which may be before the
    // response is seen, and its end is an entry too.
    const op_dispatched = h.server.worker_dispatch.entries[index].dispatch_id().op;
    try std.testing.expectEqual(
        @intFromEnum(worker_operation_second),
        h.server.worker_dispatch.entries[index].worker,
    );
    // The one not named was ended meanwhile, and its failure action ran
    // or runs; the one named runs on.
    h.run_until(one_dispatch_left);
    var buf: [protocol.worker_failure_body_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        body_not_run(&buf, worker_operation),
        h.sidecar.submitted_handle_last.?.body(),
    );
    h.worker_answer(.none);
    h.run_until(settled);
    try std.testing.expect(h.worker_lifecycle_settles());

    try std.testing.expectEqual(@as(u32, 1), h.worker_calls_count);
    const named: pd.DispatchId = .{ .op = op_dispatched, .index = 1 };
    const not_named: pd.DispatchId = .{ .op = op_dispatched, .index = 0 };
    try std.testing.expectEqual(@as(u8, 1), h.worker_calls_of(named));
    try std.testing.expectEqual(@as(u8, 0), h.worker_calls_of(not_named));
    // One for each: what the named one came to.
    try std.testing.expectEqual(@as(u32, 2), h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(@as(u64, 1), h.server.runs.not_run_total);
}

test "trial: a cron that is named runs, the other does not; the worker it asks for is not run" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{purge}) });
    defer h.deinit();

    try std.testing.expect(h.server.cron_schedule.entries[second_index].state == .off);
    try std.testing.expect(h.server.cron_schedule.entries[purge_index].state == .due);
    h.sidecar.cron_operation = purge;
    h.sidecar.cron_dispatch_name = worker_name;
    const said = marks.check(Server.Workers.not_run_said);
    h.connect_sidecar_unsettled();
    h.connect_workers();
    h.run_until(TestHarness.crons_settled);
    h.sidecar.cron_dispatch_name = null;
    h.run_until(settled);
    try said.expect_hit();

    // The named cron ran, as at any start; the other was never called.
    try std.testing.expectEqual(@as(u32, 1), h.sidecar.cron_calls_processed);
    try std.testing.expectEqual(purge, h.sidecar.cron_last.?.operation);
    try std.testing.expectEqual(@as(u32, 0), h.sidecar.cron_prefetches_processed);
    try std.testing.expect(h.server.cron_schedule.entries[purge_index].state == .waiting);
    try std.testing.expectEqual(@as(u32, 0), h.server.cron_schedule.entries[purge_index].failures);
    // Its worker was not run, and the failure action was told.
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expectEqual(@as(u32, 1), h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(
        App.worker_failure(worker_operation),
        h.sidecar.submitted_handle_last.?.operation,
    );
}

test "trial: a failure action that asks for a worker: that one is not run either, and it ends" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    // The failure action asks for the worker again, once.
    h.sidecar.submitted_dispatch_name = worker_name;
    try ask(&h, worker_name);
    h.run_until(settled);
    try std.testing.expectEqual(@as(?[]const u8, null), h.sidecar.submitted_dispatch_name);
    try std.testing.expectEqual(@as(u32, 2), h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(@as(u64, 2), h.server.runs.not_run_total);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expectEqual(@as(u16, 0), h.server.pending_index.len);
}

test "trial: a failure action that asks again without end: once a tick, nothing fills" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    // Every failure action asks for the worker again: the application's
    // own endless loop, as on a site whose service refuses at once.
    h.sidecar.submitted_fan_out = 1;
    try ask(&h, worker_name);
    const tick_first = h.server.tick_count;
    const ticks = 400;
    for (0..ticks) |_| {
        h.tick_all();
        // One chain holds one place, however long it goes on.
        try std.testing.expect(h.server.pending_index.len <= 1);
    }
    // Bounded: a round ends one dispatch, and there is one a tick at
    // the most.
    const rounds = h.server.runs.not_run_total;
    try std.testing.expect(rounds > 1);
    try std.testing.expect(rounds <= h.server.tick_count - tick_first + 1);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);

    // A request meanwhile is answered, and one that asks for the worker
    // has a place.
    for (0..4) |_| {
        try ask(&h, worker_name);
    }
    try std.testing.expect(h.server.pending_index.len <= 5);

    // The application stops asking: every chain ends.
    h.sidecar.submitted_fan_out = 0;
    h.run_until(settled);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
}

test "trial: a failure action that throws: its dispatch is held, as on a site" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.sidecar.submitted_fails = true;
    const held = marks.check("dispatch held: worker");
    try ask(&h, worker_name);
    h.run_until(dispatch_held);
    try held.expect_hit();
    try std.testing.expectEqual(@as(u16, 1), h.server.pending_index.len);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    // Held: nothing more is sent for it, and it is not ended again.
    const handled = h.sidecar.submitted_handle_calls;
    for (0..200) |_| h.tick_all();
    try std.testing.expectEqual(handled, h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(@as(u64, 1), h.server.runs.not_run_total);

    // A start again submits it, as a site's does, and it is resolved.
    h.sidecar.submitted_fails = false;
    try h.restart();
    h.connect_sidecar();
    h.run_until(settled);
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
}

test "trial: started again with the worker named, nothing of before is sent" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    for (0..3) |_| {
        try ask(&h, worker_name);
        h.run_until(settled);
    }
    try std.testing.expectEqual(@as(u64, 3), h.server.runs.not_run_total);

    // The log holds nothing unresolved: the start names the worker and
    // finds nothing to run.
    const unfinished = marks.check("unfinished in the log at start");
    h.runs = trial(&.{worker_operation});
    try h.restart();
    try unfinished.expect_not_hit();
    try std.testing.expectEqual(@as(u16, 0), h.server.pending_index.len);
    h.connect_sidecar();
    h.connect_http();
    for (0..200) |_| h.tick_all();
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expectEqual(@as(u64, 0), h.server.runs.not_run_total);

    // Asked for now, it runs.
    h.sidecar.dispatch_worker_name = worker_name;
    h.inject_post();
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    try response.expect_ok();
    h.sidecar.dispatch_worker_name = null;
    h.run_until(TestHarness.worker_in_flight);
    h.worker_answer(.none);
    try std.testing.expect(h.worker_lifecycle_settles());
    try std.testing.expectEqual(@as(u32, 1), h.worker_calls_count);

    // And started once more without the name, it is not run again.
    h.runs = trial(&.{});
    try h.restart();
    h.connect_sidecar();
    h.connect_http();
    h.prepare_next_request();
    try ask(&h, worker_name);
    h.run_until(settled);
    try std.testing.expectEqual(@as(u32, 1), h.worker_calls_count);
    try std.testing.expectEqual(@as(u64, 1), h.server.runs.not_run_total);
}

test "trial: a server that dies before it ended the run: the next start ends it, unsent" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    try ask(&h, worker_name);
    // The server dies before the tick that would have ended the run:
    // its dispatch is in the log with no end.
    try std.testing.expectEqual(@as(u16, 1), h.server.pending_index.len);
    // Who asked is kept with it, for the line that says it was not run.
    try std.testing.expectEqual(
        @intFromEnum(sidecar_harness.worker_named_routed),
        h.server.pending_index.entries[0].asker,
    );
    const unfinished = marks.check("unfinished in the log at start");
    try h.restart();
    try unfinished.expect_hit();
    h.connect_sidecar();
    h.run_until(settled);
    // Ended by the start, as a site's: never run, its failure action told.
    try std.testing.expectEqual(@as(u32, 0), h.worker_calls_count);
    try std.testing.expectEqual(
        App.worker_failure(worker_operation),
        h.sidecar.submitted_handle_last.?.operation,
    );
}

test "trial: how many workers were not run is said when the count moved, and only then" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true, .runs = trial(&.{}) });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    try ask(&h, worker_name);
    h.run_until(settled);
    try ask(&h, worker_name);
    h.run_until(settled);

    const counted = marks.check("workers not run since the start");
    try std.testing.expectEqual(@as(u64, 0), h.server.runs.not_run_said);
    for (0..constants.metrics_interval_ticks) |_| h.tick_all();
    try counted.expect_hit();
    try std.testing.expectEqual(@as(u64, 2), h.server.runs.not_run_said);
    const silent = marks.check("workers not run since the start");
    for (0..2 * constants.metrics_interval_ticks) |_| h.tick_all();
    try silent.expect_not_hit();
}

test "trial: the same as a site: the worker's CALL goes out and every cron runs" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    const said = marks.check(Server.Workers.not_run_said);
    h.connect_sidecar();
    h.connect_http();
    // Both crons' runs, the second's after its first trip.
    try std.testing.expectEqual(@as(u32, 2), h.sidecar.cron_calls_processed);
    try std.testing.expectEqual(@as(u32, 1), h.sidecar.cron_prefetches_processed);
    try h.run_worker_lifecycle(.none);
    try std.testing.expectEqual(@as(u32, 1), h.worker_calls_count);
    try said.expect_not_hit();
    try std.testing.expectEqual(@as(u64, 0), h.server.runs.not_run_total);
}
