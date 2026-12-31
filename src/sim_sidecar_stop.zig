//! Sidecar sim tests: a stop that answers what the server holds
//! (`dte/stop_wait.zig`, `docs/internal/decision-stop.md`).
//!
//! The stop is asked at every tick of a request's life, and the server
//! killed at every tick of the wait: after the restart the log is read as
//! after any crash. A handler that never answers ends the wait at its
//! limit. What holds no request is let go, a part of a request is waited
//! for, and nothing new begins: no caller, no cron.

const std = @import("std");
const sidecar_harness = @import("sim_sidecar_harness.zig");
const sidecar_streams = @import("sim_sidecar_streams.zig");
const stop_wait = @import("dte/stop_wait.zig");
const StopWait = stop_wait.StopWait;
const Server = sidecar_harness.Server;
const TestHarness = sidecar_harness.TestHarness;
const ServerStopWait = stop_wait.ServerStopWaitType(Server);

const http_slot = TestHarness.http_slot;

/// One tick of the wait, as main.zig's loop makes it: the server's tick,
/// then `stop_check`.
fn stop_tick(h: *TestHarness, wait: StopWait, sidecar: enum { answers, hangs }) StopWait.Step {
    switch (sidecar) {
        .answers => h.tick_all(),
        .hangs => h.tick_server(),
    }
    ServerStopWait.tick(&h.server, wait.idle_due(h.server.tick_count));
    return wait.step(h.server.connections_used, false, h.server.tick_count);
}

/// The ticks the wait took to say `.stop`, with a sidecar that answers.
fn wait_out(h: *TestHarness, wait: StopWait) !u32 {
    for (0..stop_wait.stop_wait_max_ticks + 2) |ticks| {
        if (stop_tick(h, wait, .answers) == .stop) return @intCast(ticks + 1);
    }
    return error.TestUnexpectedResult;
}

/// The write every save of these tests makes: one row, which counts the
/// saves that were committed. What a stop did is read from it, and not
/// only from what the client was told.
const save_sql = "INSERT INTO login_codes (email, code, expires_at) VALUES ('s', 's', 1) " ++
    "ON CONFLICT DO UPDATE SET expires_at = expires_at + 1;";

fn saves(h: *TestHarness) i64 {
    const Count = struct { n: i64 };
    const sql = "SELECT coalesce(sum(expires_at), 0) AS n FROM login_codes;";
    return (h.storage.query(Count, sql, .{}) orelse unreachable).n;
}

fn answer(h: *TestHarness) ?sidecar_harness.SimIO.HttpResponse {
    if (h.io.read_response(http_slot)) |resp| return resp;
    return h.io.read_close_response(http_slot);
}

test "stop: asked at every tick of a save, the save is answered, and nothing is left" {
    // Tick 0 is before the server has read the request; the last, after
    // its answer was sent.
    for (0..16) |ticks_before| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        h.sidecar.write_sql = save_sql;
        h.inject_post();
        for (0..ticks_before) |_| h.tick_all();

        const wait = ServerStopWait.begin(&h.server);
        const waited = try wait_out(&h, wait);
        errdefer std.debug.print("\nasked after {d} ticks, waited {d}\n", .{
            ticks_before,
            waited,
        });
        // Answered, and long before the limit.
        try std.testing.expect(waited < 100);
        try std.testing.expectEqual(0, h.server.connections_used);
        const resp = answer(&h) orelse return error.TestUnexpectedResult;
        try resp.expect_ok();
        try std.testing.expect(h.io.clients[http_slot].server_closed);
        // Saved, once, and its entry the log's last.
        try std.testing.expectEqual(@as(i64, 1), saves(&h));
        const op_saved = (try h.wal_entry_last()).op;

        // The stop itself, as a kill: the log is whole, and the next
        // server serves.
        try h.restart();
        try std.testing.expectEqual(@as(i64, 1), saves(&h));
        try std.testing.expectEqual(op_saved, (try h.wal_entry_last()).op);
        h.connect_sidecar();
        h.connect_http();
        // The sidecar is a new one too, as after any restart.
        h.sidecar.write_sql = save_sql;
        h.inject_post();
        const next = h.wait_response() orelse return error.TestUnexpectedResult;
        try next.expect_ok();
        try std.testing.expectEqual(@as(i64, 2), saves(&h));
        try std.testing.expectEqual(op_saved + 1, (try h.wal_entry_last()).op);
    }
}

test "stop: killed at every tick of the wait, it is a crash like any other" {
    for (0..12) |ticks_waited| {
        var h: TestHarness = undefined;
        try h.init_options(.{ .wal = true });
        defer h.deinit();

        h.connect_sidecar();
        h.connect_http();
        h.sidecar.write_sql = save_sql;
        h.inject_post();
        h.tick_all();
        const wait = ServerStopWait.begin(&h.server);
        for (0..ticks_waited) |_| _ = stop_tick(&h, wait, .answers);
        // Killed with the save anywhere in its life. A save the client
        // was told of is in the database; one it was not told of is
        // there whole or not at all.
        const told = if (answer(&h)) |resp| resp.is_ok() else false;
        const saved = saves(&h);
        try std.testing.expect(saved == 0 or saved == 1);
        if (told) try std.testing.expectEqual(@as(i64, 1), saved);

        try h.restart();
        try std.testing.expect(!h.server.stopping);
        try std.testing.expect(h.server.accepting);
        // The restart neither loses it nor makes it again.
        try std.testing.expectEqual(saved, saves(&h));
        h.connect_sidecar();
        h.connect_http();
        // The sidecar is a new one too, as after any restart.
        h.sidecar.write_sql = save_sql;
        h.inject_post();
        const next = h.wait_response() orelse return error.TestUnexpectedResult;
        try next.expect_ok();
        try std.testing.expectEqual(saved + 1, saves(&h));
    }
}

test "stop: a handler that never answers ends the wait at its limit, and no sooner" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.sidecar.write_sql = save_sql;
    h.inject_post();
    h.tick_server();
    h.tick_server();
    const wait = ServerStopWait.begin(&h.server);
    var waited: u32 = 0;
    while (stop_tick(&h, wait, .hangs) == .wait) {
        waited += 1;
        // Held all the while: its connection is not let go.
        try std.testing.expect(h.server.connections_used >= 1);
        if (waited > stop_wait.stop_wait_max_ticks) return error.TestUnexpectedResult;
    }
    try std.testing.expect(waited + 1 >= stop_wait.stop_wait_max_ticks - 2);
    // Never answered: never saved, before the restart or after it.
    try std.testing.expectEqual(@as(i64, 0), saves(&h));

    try h.restart();
    try std.testing.expectEqual(@as(i64, 0), saves(&h));
    h.connect_sidecar();
    h.connect_http();
    // The sidecar is a new one too, as after any restart.
    h.sidecar.write_sql = save_sql;
    h.inject_post();
    const next = h.wait_response() orelse return error.TestUnexpectedResult;
    try next.expect_ok();
    try std.testing.expectEqual(@as(i64, 1), saves(&h));
}

test "stop: a connection that holds no request is let go, and no caller is taken" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    try std.testing.expectEqual(1, h.server.connections_used);

    const wait = ServerStopWait.begin(&h.server);
    // Who comes now is not accepted.
    h.io.connect_client(TestHarness.http_slot_b, TestHarness.http_listen_fd);
    const waited = try wait_out(&h, wait);
    // Its grace, in which a request would have been read, and no more.
    try std.testing.expect(waited >= stop_wait.stop_idle_grace_ticks);
    try std.testing.expect(waited <= stop_wait.stop_idle_grace_ticks + 3);
    try std.testing.expectEqual(0, h.server.connections_used);
    try std.testing.expect(h.io.clients[http_slot].server_closed);
    try std.testing.expect(!h.io.clients[TestHarness.http_slot_b].accepted);
}

test "stop: a part of a request is waited for, and answered when the rest comes" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const request = "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n";
    h.io.inject_bytes(http_slot, request[0..20]);
    h.tick_all();

    const wait = ServerStopWait.begin(&h.server);
    for (0..20) |_| {
        try std.testing.expectEqual(StopWait.Step.wait, stop_tick(&h, wait, .answers));
    }
    try std.testing.expectEqual(1, h.server.connections_used);
    try std.testing.expect(!h.io.clients[http_slot].server_closed);

    h.io.inject_bytes(http_slot, request[20..]);
    const waited = try wait_out(&h, wait);
    try std.testing.expect(waited < 100);
    const resp = answer(&h) orelse return error.TestUnexpectedResult;
    try resp.expect_ok();
}

test "stop: no cron begins, though one is due and a process is ready" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    // Before the sidecar is there: every cron is due, and none ran.
    try std.testing.expect(!h.crons_settled());
    h.connect_http();
    h.io.inject_bytes(http_slot, "GET / HT");
    h.tick_all();
    const wait = ServerStopWait.begin(&h.server);
    h.connect_sidecar_unsettled();
    try std.testing.expect(h.server.sidecar_any_ready());
    for (0..100) |_| {
        try std.testing.expectEqual(StopWait.Step.wait, stop_tick(&h, wait, .answers));
        try std.testing.expectEqual(null, h.server.cron_schedule.running);
    }
    try std.testing.expect(!h.crons_settled());
    try std.testing.expectEqual(@as(u32, 0), h.sidecar.cron_calls_processed);
}

test "stop: a live page is ended at once, and its connection freed" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    const client = sidecar_streams.client_first;
    try sidecar_streams.stream_open(&h, client, sidecar_streams.order_path);
    try std.testing.expectEqual(1, h.server.live.open_count());
    try std.testing.expectEqual(1, h.server.connections_used);

    const wait = ServerStopWait.begin(&h.server);
    const waited = try wait_out(&h, wait);
    // Ended as one that lived its time: no minutes of it are waited for.
    try std.testing.expect(waited <= 5);
    try std.testing.expectEqual(0, h.server.live.open_count());
    try std.testing.expectEqual(0, h.server.connections_used);
    try std.testing.expect(h.io.clients[client].server_closed);
}

test "stop: a worker a save dispatched in the wait is not run, and the next server has it" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    h.connect_workers();
    h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
    h.inject_post();
    h.tick_all();

    const wait = ServerStopWait.begin(&h.server);
    var waited: u32 = 0;
    while (stop_tick(&h, wait, .answers) == .wait) : (waited += 1) {
        try std.testing.expect(!h.worker_in_flight());
        if (waited > 100) return error.TestUnexpectedResult;
    }
    // The save is answered, its dispatch is in the log, and no run began:
    // the stop waits for no worker.
    const resp = answer(&h) orelse return error.TestUnexpectedResult;
    try resp.expect_ok();
    try std.testing.expectEqual(@as(u8, 1), h.server.pending_index.len);
    const id = h.server.pending_index.entries[0].id;
    try std.testing.expectEqual(@as(u8, 0), h.worker_calls_of(id));
    for (0..50) |_| {
        h.tick_all();
        try std.testing.expect(!h.worker_in_flight());
    }

    // As after a crash: the dispatch is read from the log.
    try h.restart();
    try std.testing.expectEqual(@as(u8, 1), h.server.pending_index.len);
    try std.testing.expectEqual(id, h.server.pending_index.entries[0].id);
}

test "stop: an operation a run named in the wait is not begun, and the next server runs it" {
    var h: TestHarness = undefined;
    try h.init_options(.{ .wal = true });
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    _ = try h.dispatch_worker();

    // The run was out when the stop was asked. Its end is recorded as
    // any is; what it named waits in the log.
    _ = ServerStopWait.begin(&h.server);
    h.worker_answer(.{ .named = .{
        .operation = sidecar_harness.worker_named,
        .id = sidecar_harness.worker_dispatch_id,
        .data = "{\"charge_id\":\"ch_1\"}",
    } });
    for (0..100) |_| {
        h.tick_all();
        ServerStopWait.tick(&h.server, true);
    }
    try std.testing.expectEqual(@as(u32, 0), h.sidecar.submitted_prefetch_calls);
    try std.testing.expectEqual(@as(u8, 1), h.server.pending_index.len);

    try h.restart();
    h.connect_sidecar();
    try std.testing.expect(h.worker_lifecycle_settles());
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
}

test "stop: a request on a kept connection within its grace is answered, and ends it" {
    var h: TestHarness = undefined;
    try h.init();
    defer h.deinit();

    h.connect_sidecar();
    h.connect_http();
    const wait = ServerStopWait.begin(&h.server);
    for (0..stop_wait.stop_idle_grace_ticks / 2) |_| {
        try std.testing.expectEqual(StopWait.Step.wait, stop_tick(&h, wait, .answers));
    }
    // A proxy's next request, sent on the connection it kept: it asks to
    // keep it still, and is told that it ends.
    h.io.inject_bytes(http_slot, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
    const waited = try wait_out(&h, wait);
    try std.testing.expect(waited < 100);
    const client = &h.io.clients[http_slot];
    try std.testing.expect(std.mem.indexOf(
        u8,
        client.recv_buf[0..client.recv_len],
        "\r\nConnection: close\r\n",
    ) != null);
    const resp = h.io.read_close_response(http_slot) orelse return error.TestUnexpectedResult;
    try resp.expect_ok();
    try std.testing.expect(h.io.clients[http_slot].server_closed);
    try std.testing.expectEqual(0, h.server.connections_used);
}
