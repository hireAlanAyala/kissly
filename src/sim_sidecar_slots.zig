//! Sidecar simulation with four pipeline slots: a one-trip mutation
//! waits for the mutation turn in a slot,
//! its time given, so that the first trip of a two-trip one behind it can
//! run (`Mutations.waiting_may_start`). It takes two free slots beside a
//! mutation in flight, and the simulation's own server
//! (`sim_sidecar.zig`) has two in all. A binary of its own under
//! `test-sidecar`, for that one option. A project's server has eight
//! (`build_project.pipeline_slots_default`); these tests fill every slot
//! but one with the simulated IO's six clients, so they keep four. The
//! rule they hold counts the slots that are free and knows no total,
//! and the fuzzers run it with eight (`fuzz-sidecar`).
//!
//! What is held: the order of the times, that no wait is without an end,
//! and that the slots so held are not kept from reads.

const std = @import("std");
const assert = std.debug.assert;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const constants = @import("dte/constants.zig");
const marks = @import("dte/marks.zig");
const CommitStage = @import("dte/server.zig").CommitStage;
const native_path = sidecar_harness.native_path;
const two_trips_path = sidecar_harness.two_trips_path;
const SimIO = @import("sim_io.zig").SimIO;
const streams = @import("sim_sidecar_streams.zig");
const TestHarness = sidecar_harness.TestHarness;
const run_server_ticks = sidecar_harness.run_server_ticks;
const slots_in_stage = sidecar_harness.slots_in_stage;
const one_slot_handle_pending = sidecar_harness.one_slot_handle_pending;

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");

pub const std_options: std.Options = .{
    .log_level = .err,
};

comptime {
    assert(constants.pipeline_slots_max == 4);
}

comptime {
    // "mutation slot" tests that hold with two slots too.
    _ = @import("sim_sidecar_workers.zig");
}

/// `purge_login_codes` (`sim_sidecar_cron.zig`).
const purge_index = 1;

const one_trip_path = "/products";
const read_path = "/products/aabbccdd11223344aabbccdd11223344";
const body = "{\"name\":\"A\"}";

const client_a: usize = 1;
// Not 2, the second sidecar process.
const client_b: usize = 3;
const client_c: usize = 4;

fn clients_connect(h: *TestHarness, clients: []const usize) void {
    h.connect_sidecar();
    for (clients) |client| h.io.connect_client(client, TestHarness.http_listen_fd);
    h.tick_all();
}

fn one_connection_waits(h: *TestHarness) bool {
    const conn = h.server.mutation_waiting_head orelse return false;
    return conn.active_next == null;
}

fn two_connections_wait(h: *TestHarness) bool {
    return h.server.mutation_waiting_head != null and !one_connection_waits(h);
}

fn one_slot_waits(h: *TestHarness) bool {
    return slots_in_stage(h, .mutation_wait) == 1 and
        slots_in_stage(h, .route_prefetch_pending) == 1;
}

/// A one-trip mutation A is in flight, unanswered; B, which needs the
/// turn before it reads anything, waits in a slot for it; C, on two
/// trips, has its first trip out.
fn b_waits_in_a_slot(h: *TestHarness, b_path: []const u8) !void {
    clients_connect(h, &.{ client_a, client_b, client_c });
    h.io.inject_post(client_a, one_trip_path, body);
    h.run_server_until(one_slot_handle_pending);
    h.io.inject_post(client_b, b_path, body);
    // With no two-trip mutation behind it, it is not worth a slot.
    h.run_server_until(one_connection_waits);
    run_server_ticks(h, 10);
    try std.testing.expectEqual(@as(u32, 3), slots_in_stage(h, .idle));
    try std.testing.expect(one_connection_waits(h));
    h.io.inject_post(client_c, two_trips_path, body);
    h.run_server_until(one_slot_waits);
    try std.testing.expect(h.server.mutation_waiting_head == null);
    try std.testing.expectEqual(@as(u8, 3), h.server.mutation_queue.count);
}

fn answer_wait(h: *TestHarness, client: usize) !SimIO.HttpResponse {
    for (0..TestHarness.max_wait_ticks) |_| {
        if (h.io.read_response(client)) |answer| return answer;
        if (h.io.read_close_response(client)) |answer| return answer;
        h.tick_all();
    }
    return error.TestUnexpectedResult;
}

fn slot_of(h: *TestHarness, stage: CommitStage) usize {
    for (h.server.pipeline_slots, 0..) |*slot, index| {
        if (slot.stage == stage) return index;
    }
    unreachable;
}

test "mutation slot: one trip's waits in a slot, and the first trip behind it runs beside" {
    for ([_][]const u8{ one_trip_path, native_path }) |b_path| {
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();
        defer sidecar_harness.native_script.reset();

        sidecar_harness.native_script.dispatch_count = 0;

        try b_waits_in_a_slot(&h, b_path);
        const slot_b = slot_of(&h, .mutation_wait);
        const slot_c = slot_of(&h, .route_prefetch_pending);
        const a_us = h.server.pipeline_slots[h.server.mutation_turn.?].now_us;
        const b_us = h.server.pipeline_slots[slot_b].now_us;
        const c_us = h.server.pipeline_slots[slot_c].now_us;
        try std.testing.expect(a_us < b_us);
        try std.testing.expect(b_us < c_us);

        // C's first trip comes back first, and is not given the turn.
        const slot_a = h.server.mutation_turn.?;
        _ = h.sidecar.call_hold(slot_a);
        h.sidecar.tick();
        run_server_ticks(&h, 5);
        try std.testing.expectEqual(@as(?u8, slot_a), h.server.mutation_turn);
        const stage_c = h.server.pipeline_slots[slot_c].stage;
        try std.testing.expectEqual(CommitStage.execute_route_prefetch, stage_c);
        h.sidecar.call_release(slot_a);

        for ([_]usize{ client_a, client_b, client_c }) |client| {
            try (try answer_wait(&h, client)).expect_ok();
        }
        // The server asserts each commit's time is after the last's.
        try std.testing.expectEqual(c_us, h.sm.mutation_committed_us);
        try std.testing.expectEqual(@as(u32, 4), slots_in_stage(&h, .idle));
    }
}

test "mutation slot: one trip's does not take the last free slot" {
    // It could not be followed by the first trip it would wait there for.
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    const readers = [_]usize{ 5, 6, 7 };
    clients_connect(&h, &([_]usize{ client_a, client_b, client_c } ++ readers));
    h.io.inject_post(client_a, one_trip_path, body);
    h.run_server_until(one_slot_handle_pending);
    for (readers[0..2]) |client| h.io.inject_get(client, read_path);
    h.run_server_until(three_slots_handle_pending);
    h.io.inject_post(client_b, one_trip_path, body);
    h.run_server_until(one_connection_waits);
    h.io.inject_post(client_c, two_trips_path, body);
    h.run_server_until(two_connections_wait);
    run_server_ticks(&h, 5);
    try std.testing.expectEqual(@as(u32, 1), slots_in_stage(&h, .idle));
    // A read has it.
    h.io.inject_get(readers[2], read_path);
    h.run_server_until(four_slots_handle_pending);
    for ([_]usize{ client_a, client_b, client_c } ++ readers) |client| {
        try (try answer_wait(&h, client)).expect_ok();
    }
}

fn three_slots_handle_pending(h: *TestHarness) bool {
    return slots_in_stage(h, .handle_pending) == 3;
}

fn four_slots_handle_pending(h: *TestHarness) bool {
    return slots_in_stage(h, .handle_pending) == 4;
}

const Ends = enum { client_goes, sidecar_goes, deadline };

test "mutation slot: however the wait ends, the one behind goes on" {
    for (std.enums.values(Ends)) |ends| {
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();

        try b_waits_in_a_slot(&h, one_trip_path);
        const waiting = &h.server.pipeline_slots[slot_of(&h, .mutation_wait)];
        switch (ends) {
            .client_goes => h.io.disconnect_client(client_b),
            .sidecar_goes => h.sidecar.disconnect(),
            .deadline => {
                const mark = marks.check("request deadline: waited");
                waiting.connection.?.dispatched_tick -%= constants.request_deadline_ticks;
                run_server_ticks(&h, 1);
                try mark.expect_hit();
                try std.testing.expectEqual(CommitStage.idle, waiting.stage);
            },
        }
        // The server is not reading from a client whose request waits: one
        // that went is found when it is answered, after its turn.
        if (ends != .client_goes) {
            try (try answer_wait(&h, client_b)).expect_failure(.nothing_applied);
        }
        for ([_]usize{ client_a, client_c }) |client| {
            const answer = try answer_wait(&h, client);
            if (ends == .sidecar_goes) {
                try answer.expect_failure(.nothing_applied);
            } else try answer.expect_ok();
        }
        h.run_until(all_idle);
        try std.testing.expect(h.server.mutation_turn == null);
        try std.testing.expectEqual(@as(u8, 0), h.server.mutation_queue.count);
    }
}

test "mutation slot: no sidecar at its turn: those behind go on, and its later time is new" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();
    defer sidecar_harness.native_script.reset();

    sidecar_harness.native_script.dispatch_count = 0;
    try b_waits_in_a_slot(&h, one_trip_path);
    const b_us = h.server.pipeline_slots[slot_of(&h, .mutation_wait)].now_us;
    // A Zig handler's, which needs no sidecar.
    const client_d: usize = 5;
    h.io.connect_client(client_d, TestHarness.http_listen_fd);
    // Without the sidecar's tick: A is not answered.
    run_server_ticks(&h, 2);
    h.io.inject_post(client_d, native_path, body);
    h.run_server_until(one_connection_waits);

    // A second process has connected, and has not said it is ready.
    h.sidecar_process_follow(&h.sidecar_b);
    h.sidecar_b.connect();
    h.run_server_until(TestHarness.standby_accepted);

    // A and C end with their process. B has the turn, and no process to
    // send to: it gives its place back, and waits for the second.
    h.sidecar.disconnect();
    try (try answer_wait(&h, client_d)).expect_ok();
    const d_us = h.sm.mutation_committed_us;
    try std.testing.expect(d_us > b_us);
    for ([_]usize{ client_a, client_c }) |client| {
        try (try answer_wait(&h, client)).expect_failure(.nothing_applied);
    }
    try std.testing.expect(h.io.read_response(client_b) == null);
    try std.testing.expect(h.server.suspended_head != null);
    try std.testing.expectEqual(@as(u8, 0), h.server.mutation_queue.count);

    h.sidecar_b.inject_ready();
    try (try answer_wait(&h, client_b)).expect_ok();
    // Later than D, which committed while it waited: B's time is a new one.
    try std.testing.expect(h.sm.mutation_committed_us > d_us);
}

fn all_idle(h: *TestHarness) bool {
    return slots_in_stage(h, .idle) == constants.pipeline_slots_max;
}

/// Clients that send one kind of request each, again as soon as each is
/// answered. Many more than there are slots: those that wait to join the
/// mutations' queue, and those that wait for a slot, are never few.
const Load = struct {
    const Kind = enum { one_trip, two_trips, read };
    const Count = struct {
        one_trip: u32 = 0,
        two_trips: u32 = 0,
        read: u32 = 0,
        /// The writes of one trip are sent once each, and then no more:
        /// the queue they made others wait in is kept by the others.
        once: bool = false,
    };
    const clients_max = 24;

    kinds: [clients_max]Kind = undefined,
    count: u32 = 0,
    once: bool = false,
    done: [clients_max]bool = @splat(false),
    /// Answers to each other client since this one's last.
    others: [clients_max]u32 = @splat(0),
    others_most: u32 = 0,
    answers: u32 = 0,
    handle_ticks: [constants.pipeline_slots_max]u32 = @splat(0),
    /// The most slots held by mutations that wait with nothing run.
    waiting_most: u32 = 0,

    /// The kinds spread over the clients, as evenly as they go.
    fn init(counts: Count) Load {
        var load: Load = .{ .once = counts.once };
        var left = counts;
        while (left.one_trip + left.two_trips + left.read > 0) {
            inline for (std.meta.fields(Kind)) |field| {
                if (@field(left, field.name) > 0) {
                    @field(left, field.name) -= 1;
                    load.kinds[load.count] = @field(Kind, field.name);
                    load.count += 1;
                }
            }
        }
        return load;
    }

    fn client_of(index: usize) usize {
        return SimIO.client_small_first + index;
    }

    fn send(load: *const Load, h: *TestHarness, index: usize) void {
        const client = client_of(index);
        // Its last request was read whole, or it had no answer.
        const sim_client = &h.io.clients[client];
        assert(sim_client.send_pos == sim_client.send_len);
        sim_client.send_pos = 0;
        sim_client.send_len = 0;
        switch (load.kinds[index]) {
            .one_trip => h.io.inject_post(client, one_trip_path, body),
            .two_trips => h.io.inject_post(client, two_trips_path, body),
            .read => h.io.inject_get(client, read_path),
        }
    }

    fn tick(load: *Load, h: *TestHarness) !void {
        h.tick_handles_slow(&load.handle_ticks);
        load.waiting_most = @max(load.waiting_most, slots_in_stage(h, .mutation_wait));
        for (0..load.count) |index| {
            const answer = h.io.read_response(client_of(index)) orelse continue;
            try answer.expect_ok();
            load.answers += 1;
            for (load.others[0..load.count]) |*count| count.* += 1;
            load.others[index] = 0;
            h.io.clear_response(client_of(index));
            if (load.once and load.kinds[index] == .one_trip) {
                load.done[index] = true;
            } else load.send(h, index);
            for (load.others[0..load.count], load.done[0..load.count]) |count, done| {
                if (!done) load.others_most = @max(load.others_most, count);
            }
        }
    }

    fn start(load: *Load, h: *TestHarness) void {
        for (0..load.count) |index| {
            h.io.connect_client(client_of(index), TestHarness.http_listen_fd);
        }
        h.tick_all();
        for (0..load.count) |index| load.send(h, index);
    }

    fn run(load: *Load, h: *TestHarness, answers: u32) !void {
        for (0..40_000) |_| {
            if (load.answers >= answers) return;
            try load.tick(h);
        }
        return error.TestUnexpectedResult;
    }
};

test "mutation slot: reads, writes of one trip and writes of two beside each other: none starves" {
    // A mutation that waits is asked before a read whenever a slot is
    // let go. The bound: three answers to each of the others.
    const cases = [_]Load.Count{
        .{ .one_trip = 5, .two_trips = 14, .read = 2 },
        .{ .one_trip = 7, .two_trips = 7, .read = 7 },
        .{ .one_trip = 1, .two_trips = 1, .read = 5 },
        .{ .one_trip = 14, .two_trips = 5, .read = 2 },
        .{ .one_trip = 2, .two_trips = 14 },
        .{ .one_trip = 2, .two_trips = 14, .read = 3, .once = true },
    };
    for (cases) |counts| {
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();

        h.connect_sidecar();
        var load = Load.init(counts);
        load.start(&h);
        try load.run(&h, 400);
        try std.testing.expect(load.others_most <= 3 * (load.count - 1));
        // At most every other slot (`waiting_may_start`), and one does
        // where there is a two-trip one behind it, sooner or later.
        const waits = counts.two_trips > 1 and !counts.once;
        if (waits) try std.testing.expect(load.waiting_most >= 1);
        try std.testing.expect(load.waiting_most <= constants.pipeline_slots_max / 2);
    }
}

test "mutation slot: a live page is rendered again while waiting writes would take every slot" {
    // No request waits for a slot here, only writes for their time: a
    // re-render is asked after them whenever a slot is let go. A few
    // writes of one trip make the others wait so, and mostly those then
    // keep it so by themselves.
    var kept: u32 = 0;
    for (2..8) |one_trip| {
        var h: TestHarness = undefined;
        try h.init();
        defer h.deinit();

        h.connect_sidecar();
        var load = Load.init(.{
            .one_trip = @intCast(one_trip),
            .two_trips = 14,
            .once = true,
        });
        const watcher = Load.client_of(load.count);
        try streams.stream_open(&h, watcher, streams.order_path);
        h.sidecar.writes_mutations_only = true;
        h.sidecar.write_sql = "DELETE FROM orders";
        load.start(&h);
        const tick_start = h.server.tick_count;
        try load.run(&h, 400);
        if (h.server.mutation_waiting_head == null) continue;
        kept += 1;
        const ticks = h.server.tick_count - tick_start;
        const renders = streams.metric(&h, .stream_rerenders_unchanged);
        // Due all the time, so `live_render_gap_ticks` apart, and more
        // by its own render, the wait after it and the wait for a slot.
        try std.testing.expect(renders >= ticks / (2 * constants.live_render_gap_ticks));
        try std.testing.expect(renders > 2);
    }
    try std.testing.expect(kept > 0);
}

test "mutation slot: writes of one trip and reads only: no write waits in a slot" {
    // There is no first trip to run beside them: the slot is the reads'.
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    var load = Load.init(.{ .one_trip = 8, .read = 8 });
    load.start(&h);
    try load.run(&h, 200);
    try std.testing.expectEqual(@as(u32, 0), load.waiting_most);
}

test "mutation slot: a cron that writes and a run's submitted operation go in under a mixed load" {
    // The queue is never seen empty by itself here. A cron keeps new
    // ones from it until it is; a submitted operation joins it as it is.
    try submitted_and_cron_under(.{ .one_trip = 7, .two_trips = 7 });
    try submitted_and_cron_under(.{ .one_trip = 2, .two_trips = 14, .once = true });
}

fn submitted_and_cron_under(counts: Load.Count) !void {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    _ = try h.dispatch_worker();
    h.io.disconnect_client(TestHarness.http_slot);
    run_server_ticks(&h, 5);

    var load = Load.init(counts);
    load.start(&h);
    try load.run(&h, 50);

    h.worker_answer(.{ .named = .{
        .operation = sidecar_harness.worker_named,
        .id = sidecar_harness.worker_dispatch_id,
        .data = "{\"charge_id\":\"ch_order\"}",
    } });
    const answers_before = load.answers;
    while (h.server.pending_index.len > 0) {
        try load.tick(&h);
        try std.testing.expect(load.answers - answers_before <= 2 * constants.pipeline_slots_max);
    }

    const crons_before = h.sidecar.cron_calls_processed;
    h.server.cron_schedule.entries[purge_index].wait_ticks = 1;
    const answers_due = load.answers;
    while (h.sidecar.cron_calls_processed == crons_before) {
        try load.tick(&h);
        try std.testing.expect(load.answers - answers_due <= 2 * constants.pipeline_slots_max);
    }
}
