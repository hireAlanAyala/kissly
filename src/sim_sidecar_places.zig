//! Sidecar simulation tests: a worker's places, and the worker
//! processes it leaves to the others. Each worker has `constants.worker_places_max`
//! places of its own, held by its dispatches and by the chains that
//! began with one, and leaves processes free for the others
//! (`constants.worker_run_may`): one whose service does not answer
//! stops no other. `worker_lifecycle_fuzz.zig` interleaves the same rules at
//! random, against a model; a cron's refusal is in
//! `sim_sidecar_cron.zig`, a Zig handle's in `sim_sidecar_native.zig`.

const std = @import("std");
const assert = std.debug.assert;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const App = @import("app.zig");
const ops = @import("project_names.zig").ops;
const operation_named = @import("project_names.zig").operation_named;
const marks = @import("dte/marks.zig");
const constants = @import("dte/constants.zig");
const failure_record = @import("dte/failure_record.zig");
const pd = @import("dte/pending_dispatch.zig");
const native_project = @import("project");
const TestHarness = sidecar_harness.TestHarness;
const WorkerAnswer = sidecar_harness.WorkerAnswer;
const worker_first = sidecar_harness.worker_operation;
const worker_second = sidecar_harness.worker_operation_second;
/// The project's third worker.
const worker_third: App.Operation = ops.process_image;
const testing = std.testing;

const places = constants.worker_places_max;

const answer_named: WorkerAnswer = .{ .named = .{
    .operation = sidecar_harness.worker_named,
    .id = sidecar_harness.worker_dispatch_id,
    .data = "{\"charge_id\":\"ch_1\"}",
} };

/// The dispatches that hold a place of `worker`'s.
fn placed(h: *const TestHarness, worker: App.Operation) u16 {
    return h.server.pending_index.placed(@intFromEnum(worker)).counted();
}

/// The runs of `worker` that keep a process, a stopped one's included.
fn runs(h: *const TestHarness, worker: App.Operation) u8 {
    return h.server.worker_dispatch.runs_of(@intFromEnum(worker));
}

/// One request whose handle writes `write` and asks for `first` and,
/// when given, `second`.
fn ask(
    h: *TestHarness,
    first: App.Operation,
    second: ?App.Operation,
    write: ?[]const u8,
) !@import("sim_io.zig").SimIO.HttpResponse {
    h.sidecar.dispatch_worker_name = App.operation_name(first);
    h.sidecar.dispatch_worker_name_second =
        if (second) |worker| App.operation_name(worker) else null;
    h.sidecar.write_sql = write;
    h.inject_post();
    const response = h.wait_response() orelse return error.TestUnexpectedResult;
    h.sidecar.dispatch_worker_name = null;
    h.sidecar.dispatch_worker_name_second = null;
    h.sidecar.write_sql = null;
    h.prepare_next_request();
    return response;
}

fn ask_times(h: *TestHarness, worker: App.Operation, count: u16) !void {
    for (0..count) |_| {
        const response = try ask(h, worker, null, null);
        try response.expect_ok();
    }
}

const row = "INSERT INTO login_codes (email, code, expires_at) VALUES ('w', 'x', 1);";

/// A request asking for `first` and `second` is refused whole: nothing
/// is saved, logged or added, and its record names `refused` and what
/// to do.
fn expect_refused(
    h: *TestHarness,
    first: App.Operation,
    second: ?App.Operation,
    refused: App.Operation,
) !void {
    const op_before = h.wal.?.op;
    const pending_before = h.server.pending_index.len;
    const rows_before = sidecar_harness.rows_count(h);
    const mark = marks.check("handle RESULT refused: .{s} dispatches");
    const response = try ask(h, first, second, row);
    try mark.expect_hit();
    try response.expect_failure(.nothing_applied);
    try testing.expectEqual(op_before, h.wal.?.op);
    try testing.expectEqual(pending_before, h.server.pending_index.len);
    try testing.expectEqual(rows_before, sidecar_harness.rows_count(h));

    const record = h.failure_newest().?;
    try testing.expectEqual(@intFromEnum(failure_record.Cause.no_room), record.cause);
    var buf: [128]u8 = undefined;
    const names = try std.fmt.bufPrint(&buf, "worker.{s}, ", .{App.operation_name(refused)});
    try testing.expect(std.mem.startsWith(u8, record.text(), names));
    const all = std.fmt.comptimePrint("its {d} places are taken", .{places});
    try testing.expect(std.mem.indexOf(u8, record.text(), all) != null);
    try testing.expect(std.mem.indexOf(u8, record.text(), "`// timeout`") != null);
}

test "places: one worker's are its own; one more is refused whole, and names the worker" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();

    // One short of all its places, two more do not fit, and one does.
    try ask_times(&h, worker_first, places - 1);
    try expect_refused(&h, worker_first, worker_first, worker_first);
    try ask_times(&h, worker_first, 1);
    try testing.expectEqual(@as(u16, places), placed(&h, worker_first));
    try expect_refused(&h, worker_first, null, worker_first);

    // The other worker has all of its own.
    try testing.expectEqual(@as(u16, 0), placed(&h, worker_second));
    try ask_times(&h, worker_second, places);
    try expect_refused(&h, worker_second, null, worker_second);
}

test "places: an answer that asks for two kinds is refused when either is full" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    try ask_times(&h, worker_second, places);

    // Whichever is said first; nothing of the one with room is added.
    try expect_refused(&h, worker_first, worker_second, worker_second);
    try expect_refused(&h, worker_second, worker_first, worker_second);
    try testing.expectEqual(@as(u16, 0), placed(&h, worker_first));
}

test "places: a chain holds the place of the worker first asked for, after a restart too" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    try h.failures_record(8, false);
    h.connect_sidecar();
    h.connect_http();
    try ask_times(&h, worker_first, 1);
    h.run_until(TestHarness.worker_in_flight);
    h.sidecar.submitted_dispatch_name = App.operation_name(worker_second);
    h.worker_answer(answer_named);
    h.run_until(TestHarness.one_submitted_handled);
    const chained = h.server.pending_index.entries[0].id;

    // The second's run, in the first's place: the second has all of its
    // own, the first one less.
    try testing.expectEqual(@as(u16, 1), h.server.pending_index.len);
    const entry = h.server.pending_index.find(chained).?;
    try testing.expectEqual(@intFromEnum(worker_second), entry.operation);
    try testing.expectEqual(@intFromEnum(worker_first), entry.place);
    try ask_times(&h, worker_second, places);
    try ask_times(&h, worker_first, places - 1);
    try expect_refused(&h, worker_first, null, worker_first);
    try expect_refused(&h, worker_second, null, worker_second);

    // Read back from the log as it was.
    try h.restart();
    try testing.expectEqual(@as(u16, 2 * places), h.server.pending_index.len);
    const recovered = h.server.pending_index.find(chained).?;
    try testing.expectEqual(@intFromEnum(worker_second), recovered.operation);
    try testing.expectEqual(@intFromEnum(worker_first), recovered.place);
    try testing.expectEqual(@as(u16, places), placed(&h, worker_first));
    try testing.expectEqual(@as(u16, places), placed(&h, worker_second));
}

test "places: a place is given back however the run ends" {
    // The run names nothing; its action commits; it throws, passes its
    // timeout, or its process dies, and its failure action commits; or
    // the server restarts under it.
    const End = enum { none, named, threw, timeout, process_dies, restart };
    for (std.enums.values(End)) |end| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        try ask_times(&h, worker_first, 1);
        h.run_until(TestHarness.worker_in_flight);
        try testing.expectEqual(@as(u16, 1), placed(&h, worker_first));
        try testing.expectEqual(@as(u8, 1), runs(&h, worker_first));
        const index = h.worker_in_flight_index().?;
        const run = &h.server.worker_dispatch.entries[index];
        switch (end) {
            .none => h.worker_answer(.none),
            .named => h.worker_answer(answer_named),
            .threw => h.worker_answer(.{ .threw = "declined" }),
            .timeout => {
                const ticks = run.timeout_ticks + 2;
                for (0..ticks) |_| h.tick_all();
                try testing.expect(run.state == .stopping);
                // Its process has not let go: the place is given back,
                // the process is not.
                h.run_until(index_empty);
                try testing.expectEqual(@as(u8, 1), runs(&h, worker_first));
                h.worker_stopped_answer(index);
            },
            .process_dies => h.worker_process_close(run.owner),
            .restart => {
                try h.restart();
                h.connect_sidecar();
                h.connect_http();
            },
        }
        try testing.expect(h.worker_lifecycle_settles());
        try testing.expectEqual(@as(u16, 0), placed(&h, worker_first));
        try testing.expectEqual(@as(u8, 0), runs(&h, worker_first));
        // All of them can be taken again.
        h.connect_workers();
        try ask_times(&h, worker_first, places);
    }
}

fn index_empty(h: *TestHarness) bool {
    return h.server.pending_index.len == 0;
}

/// Every place of `worker` taken, and a while for its runs to start.
fn fill(h: *TestHarness, worker: App.Operation) !void {
    try ask_times(h, worker, places);
    for (0..100) |_| h.tick_all();
}

fn free(h: *const TestHarness) u8 {
    return sidecar_harness.Server.Workers.worker_channels_idle(&h.server).count;
}

/// The entry of a run of `worker` that waits for its service.
fn run_index(h: *const TestHarness, worker: App.Operation) ?usize {
    for (&h.server.worker_dispatch.entries, 0..) |*entry, index| {
        if (entry.state != .in_flight) continue;
        if (entry.worker == @intFromEnum(worker)) return index;
    }
    return null;
}

/// One run of `worker` ends, and a while for what follows.
fn run_ends(h: *TestHarness, worker: App.Operation) void {
    const index = run_index(h, worker).?;
    const request_id = h.server.worker_dispatch.entries[index].request_id;
    h.worker_answer_call(@intCast(index), request_id, .none);
    for (0..100) |_| h.tick_all();
}

fn waiting(h: *const TestHarness, worker: App.Operation) u16 {
    var count: u16 = 0;
    for (h.server.pending_index.entries[0..h.server.pending_index.len]) |*dispatch| {
        if (dispatch.state != .pending) continue;
        count += @intFromBool(dispatch.operation == @intFromEnum(worker));
    }
    return count;
}

/// A server with the processes it starts by default.
fn init_default(h: *TestHarness) !void {
    try h.init_options(.{
        .wal = true,
        .worker_processes = sidecar_harness.sim_worker_processes_max,
    });
}

test "processes: a worker takes those no other uses, and leaves two of six" {
    var h: TestHarness = undefined;
    try init_default(&h);
    defer h.deinit();

    try testing.expectEqual(@as(usize, 6), h.workers.len);
    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();

    // The first's service does not answer: four run.
    try fill(&h, worker_first);
    try testing.expectEqual(@as(u8, 4), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 2), free(&h));

    // The second's, asked for after all of those, starts at once; its
    // next would leave none free, and waits. A third worker's starts.
    try ask_times(&h, worker_second, 3);
    for (0..100) |_| h.tick_all();
    try testing.expectEqual(@as(u8, 1), runs(&h, worker_second));
    try testing.expectEqual(@as(u8, 1), free(&h));

    // One of the first's ends. Its next is the oldest that waits, and
    // would leave one free, not two: the second's runs in its place.
    run_ends(&h, worker_first);
    try testing.expectEqual(@as(u8, 3), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 2), runs(&h, worker_second));
    try testing.expectEqual(@as(u8, 1), free(&h));

    // A third worker's takes the last.
    try ask_times(&h, worker_third, 2);
    for (0..100) |_| h.tick_all();
    try testing.expectEqual(@as(u8, 1), runs(&h, worker_third));
    try testing.expectEqual(@as(u8, 0), free(&h));

    // The second's and the third's end: the first's have what is left.
    for (0..3) |_| run_ends(&h, worker_second);
    for (0..2) |_| run_ends(&h, worker_third);
    try testing.expectEqual(@as(u8, 4), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 2), free(&h));
}

test "processes: the oldest that waits is next" {
    var h: TestHarness = undefined;
    try init_default(&h);
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();
    try fill(&h, worker_first);
    for (0..3) |_| {
        const oldest = oldest_waiting(&h, worker_first).?;
        run_ends(&h, worker_first);
        try testing.expect(h.server.pending_index.find(oldest).?.state == .running);
    }
}

fn oldest_waiting(h: *TestHarness, worker: App.Operation) ?pd.DispatchId {
    var oldest: ?pd.DispatchId = null;
    for (h.server.pending_index.entries[0..h.server.pending_index.len]) |*dispatch| {
        if (dispatch.state != .pending) continue;
        if (dispatch.operation != @intFromEnum(worker)) continue;
        if (oldest) |id| {
            if (!dispatch.id.older(id)) continue;
        }
        oldest = dispatch.id;
    }
    return oldest;
}

test "processes: with one or two a worker runs in one, with three in two" {
    for ([_]u8{ 1, 2, 3 }, [_]u8{ 1, 1, 2 }) |processes, runs_most| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true, .worker_processes = processes });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        h.connect_workers();
        try ask_times(&h, worker_first, 5);
        // It goes on to the last of them, never past what it may.
        for (0..5) |done| {
            for (0..100) |_| h.tick_all();
            const left: u8 = @intCast(5 - done);
            try testing.expectEqual(@min(left, runs_most), runs(&h, worker_first));
            run_ends(&h, worker_first);
        }
        try testing.expectEqual(@as(u8, 0), runs(&h, worker_first));
        try testing.expect(h.worker_lifecycle_settles());
    }
}

test "processes: a run told to stop keeps its own until it lets go" {
    // The service does not answer and the function ignores its signal:
    // past the timeout the failure action runs, and the process is kept
    // until it finishes or is killed. Counted out at the timeout, each
    // grace would give the worker more of the others'.
    var h: TestHarness = undefined;
    try init_default(&h);
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();
    try ask_times(&h, worker_first, 5);
    h.run_until(four_run);
    const timeout = App.worker_timeout_ticks(worker_first);
    for (0..timeout + 2) |_| {
        h.tick_all();
        try testing.expect(runs(&h, worker_first) <= 4);
    }
    // All four stopping, and the fifth waits beside two idle processes.
    try testing.expectEqual(@as(u8, 4), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 0), h.workers_in_flight_count());
    try testing.expectEqual(@as(u8, 2), free(&h));
    try testing.expectEqual(@as(u16, 1), waiting(&h, worker_first));
    for (0..constants.worker_stop_grace_ticks / 2) |_| {
        h.tick_all();
        try testing.expectEqual(@as(u8, 0), h.workers_in_flight_count());
    }
    // One lets go, another is started in its place: the fifth runs.
    h.worker_stopped_answer(h.worker_stopping_index().?);
    h.run_until(TestHarness.worker_in_flight);
    try testing.expectEqual(@as(u16, 0), waiting(&h, worker_first));
}

fn four_run(h: *TestHarness) bool {
    return runs(h, worker_first) == 4;
}

test "processes: counted at the worker that runs, not at the place it holds" {
    // The second worker, run in chains that began with the first: the
    // processes wait for the second's service.
    var h: TestHarness = undefined;
    try init_default(&h);
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();
    for (0..5) |_| {
        try ask_times(&h, worker_first, 1);
        h.run_until(first_unanswered);
        h.sidecar.submitted_dispatch_name = App.operation_name(worker_second);
        const index = run_index(&h, worker_first).?;
        const request_id = h.server.worker_dispatch.entries[index].request_id;
        h.worker_answer_call(@intCast(index), request_id, answer_named);
        h.run_until(TestHarness.one_submitted_handled);
        h.sidecar.submitted_handle_calls = 0;
        h.run_until(first_done);
    }
    for (0..100) |_| h.tick_all();
    try testing.expectEqual(@as(u16, 5), placed(&h, worker_first));
    try testing.expectEqual(@as(u8, 0), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 4), runs(&h, worker_second));
    try testing.expectEqual(@as(u16, 1), waiting(&h, worker_second));
}

fn first_unanswered(h: *TestHarness) bool {
    return runs(h, worker_first) == 1;
}

fn first_done(h: *TestHarness) bool {
    return runs(h, worker_first) == 0 and h.pipeline_idle();
}

test "processes: one that died is not free until another is in its place" {
    var h: TestHarness = undefined;
    try init_default(&h);
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();
    for (0..2) |index| h.worker_process_close(h.workers[index].process);
    try ask_times(&h, worker_first, 4);
    h.run_until(TestHarness.two_workers_in_flight);
    for (0..5) |_| h.tick_all();
    try testing.expectEqual(@as(u8, 2), runs(&h, worker_first));
    try testing.expectEqual(@as(u8, 2), free(&h));
    h.connect_workers();
    h.run_until(four_run);
}

comptime {
    // The native handler's worker is the first: its refusal is tested
    // where it is (`sim_sidecar_native.zig`).
    assert(native_project.native_worker_operation == operation_named(worker_first));
    assert(worker_first != worker_second);
}
