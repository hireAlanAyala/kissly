//! Sidecar sim tests: whether saves are taken (`dte/saves.zig`),
//! through the whole server. The disk almost full, the disk full under a
//! save's own COMMIT or its log entry, another program's lock, a clock
//! behind the last save: each refuses saves and answers reads, says so
//! once, loses no worker's end and no cron's run, and is over by itself.
//!
//! The disk here is a number (`Storage.test_free_bytes`) and a refusal at
//! a place (`test_commit_full`, `Wal.test_room_none`); a real one that
//! fills is in `integration_tests_data.zig`.

const std = @import("std");
const assert = std.debug.assert;
const sidecar_harness = @import("sim_sidecar_harness.zig");
const App = @import("app.zig");
const project_names = @import("project_names.zig");
const ops = project_names.ops;
const marks = @import("dte/marks.zig");
const constants = @import("dte/constants.zig");
const disk = @import("dte/disk.zig");
const failure_record = @import("dte/failure_record.zig");
const failure_words = @import("dte/failure_words.zig");
const paths = @import("dte/testing/paths.zig");
const saves = @import("dte/saves.zig");
const sqlite = @import("dte/sqlite.zig").c;
const native_script = sidecar_harness.native_script;
const native_path = sidecar_harness.native_path;
const TestHarness = sidecar_harness.TestHarness;
const PRNG = @import("stdx").PRNG;

const read_path = "/products/aabbccdd11223344aabbccdd11223344";
const lamp_read = sidecar_harness.lamp_read;
const lamp_version_bump = sidecar_harness.lamp_version_bump;

/// Ticks enough for the server to look at the disk and the clock again.
const look_ticks = saves.look_ticks + 1;

fn ticks(h: *TestHarness, count: u32) void {
    for (0..count) |_| h.tick_all();
}

/// A server with a log, a failure record, one client and the lamp, whose
/// mutations write.
fn shop_init(h: *TestHarness, database: [:0]const u8) !void {
    try h.init_options(.{ .wal = true, .database = database });
    errdefer h.deinit();

    try h.failures_record(64, false);
    h.connect_sidecar();
    h.connect_http();
    try std.testing.expect(h.storage.execute(sidecar_harness.lamp_insert, .{}));
    h.sidecar.write_sql = lamp_version_bump;
}

/// The line `mark` waited for was logged, and says `text`.
fn expect_said(mark: marks.Mark, text: []const u8) !void {
    if (std.mem.indexOf(u8, mark.message(), text) == null) {
        std.debug.print("not said: {s}\nin: {s}\n", .{ text, mark.message() });
        mark.clear();
        return error.TestUnexpectedResult;
    }
    try mark.expect_hit();
}

const Request = enum { save, save_native, read };

fn request(h: *TestHarness, kind: Request) !@import("sim_io.zig").SimIO.HttpResponse {
    h.prepare_next_request();
    h.sidecar.write_sql = if (kind == .save) lamp_version_bump else null;
    switch (kind) {
        .save => h.inject_post(),
        .save_native => h.io.inject_post(TestHarness.http_slot, native_path, ""),
        .read => h.io.inject_get(TestHarness.http_slot, read_path),
    }
    return h.wait_response() orelse error.TestUnexpectedResult;
}

fn expect_saved(h: *TestHarness) !void {
    const version = lamp_read(h).version;
    const op = h.wal.?.op;
    try (try request(h, .save)).expect_ok();
    try std.testing.expectEqual(version + 1, lamp_read(h).version);
    try std.testing.expectEqual(op + 1, h.wal.?.op);
}

/// A save is refused with nothing changed, and a page is answered.
fn expect_refused(h: *TestHarness, cause: failure_record.Cause) !void {
    const version = lamp_read(h).version;
    const op = h.wal.?.op;
    const failures = h.failures_count();
    const response = try request(h, .save);
    try response.expect_failure(.nothing_applied);
    try std.testing.expectEqual(version, lamp_read(h).version);
    try std.testing.expectEqual(op, h.wal.?.op);
    try std.testing.expect(!h.storage.in_transaction());
    if (h.failures_count() > failures) {
        try std.testing.expectEqual(@intFromEnum(cause), h.failure_newest().?.cause);
        const kind: u8 = @intFromEnum(failure_record.Kind.infrastructure);
        try std.testing.expectEqual(kind, h.failure_newest().?.kind);
    }
    const dispatch_name = h.sidecar.dispatch_worker_name;
    h.sidecar.dispatch_worker_name = null;
    defer h.sidecar.dispatch_worker_name = dispatch_name;

    try (try request(h, .read)).expect_ok();
}

test "saves: under 64 MB free they are refused and pages answered; taken again at 128 MB" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    h.storage.test_free_bytes = disk.free_min;
    ticks(&h, look_ticks);
    try expect_saved(&h);

    h.storage.test_free_bytes = disk.free_min - 1;
    const stopped = marks.check("is almost full");
    ticks(&h, look_ticks);
    try expect_said(stopped, "63 MB are free. Until 128 MB are, nothing is saved");
    const given_up = marks.check("error[{s}]: {s} .{s} (");
    try expect_refused(&h, .disk_full);
    try expect_said(given_up, failure_words.of(.disk_full).help);
    try std.testing.expectEqualStrings("not tried: less than 64 MB were free on the " ++
        "database's disk, and saves are taken again at 128 MB", h.failure_newest().?.text());
    // The first has its line and its record; the others are counted.
    try std.testing.expectEqual(1, h.failures_count());
    const more = marks.check("error[{s}]: {s} .{s} (");
    for (0..3) |_| try expect_refused(&h, .disk_full);
    try more.expect_not_hit();
    try std.testing.expectEqual(1, h.failures_count());

    // An action that saves nothing is as good as a page.
    h.prepare_next_request();
    h.sidecar.write_sql = null;
    h.inject_post();
    try (h.wait_response() orelse return error.TestUnexpectedResult).expect_ok();

    h.storage.test_free_bytes = disk.free_resume - 1;
    ticks(&h, look_ticks);
    try expect_refused(&h, .disk_full);
    h.storage.test_free_bytes = disk.free_resume;
    const again = marks.check("saves are taken again:");
    ticks(&h, look_ticks);
    try expect_said(again, "5 were refused");
    try expect_saved(&h);
}

test "saves: a refused save counts as a failed request, each of them" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    h.storage.test_free_bytes = 0;
    ticks(&h, look_ticks);
    const before = sidecar_harness.failures_counted(&h);
    for (0..3) |_| try expect_refused(&h, .disk_full);
    try sidecar_harness.expect_failures_counted(&h, before, .requests, .nothing_applied, 3);
    const more = marks.check("more saves refused:");
    ticks(&h, (saves.said_seconds + 1) * saves.look_ticks);
    try expect_said(more, "2 more saves refused: the disk of the database is full");
}

test "saves: a Zig handler's are refused before it runs" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();
    defer native_script.reset();

    native_script.dispatch_count = 0;
    try (try request(&h, .save_native)).expect_ok();
    const handled = native_script.now_handle;
    h.storage.test_free_bytes = 0;
    ticks(&h, 5 * look_ticks);
    try (try request(&h, .save_native)).expect_failure(.nothing_applied);
    try std.testing.expectEqual(handled, native_script.now_handle);
    h.storage.test_free_bytes = disk.free_resume;
    ticks(&h, look_ticks);
    try (try request(&h, .save_native)).expect_ok();
}

const Full = enum { log, commit };

fn disk_fill_at(h: *TestHarness, full: Full) void {
    switch (full) {
        .log => h.wal.?.test_room_none = true,
        .commit => h.storage.test_commit_full = true,
    }
}

test "saves: no room for a log entry or a COMMIT: nothing is saved, and the site goes on" {
    for ([_]Full{ .log, .commit }) |full| {
        var h: TestHarness = undefined;
        try shop_init(&h, ":memory:");
        defer h.deinit();

        try expect_saved(&h);
        const size = (try std.fs.cwd().statFile(h.wal_path)).size;
        const time_us = h.sm.mutation_committed_us;
        disk_fill_at(&h, full);
        try expect_refused(&h, .disk_full);
        // Its entry is not in the file, whole or in part.
        try std.testing.expectEqual(size, (try std.fs.cwd().statFile(h.wal_path)).size);
        try std.testing.expect(!h.wal.?.disabled);
        try std.testing.expectEqual(time_us, h.sm.mutation_committed_us);

        // Tried again a second later, with nobody's help.
        ticks(&h, look_ticks);
        try expect_saved(&h);

        // The log and the database are one history to the next server.
        const op = h.wal.?.op;
        try h.restart();
        try std.testing.expectEqual(op, h.wal.?.op);
        try std.testing.expectEqual(0, h.wal.?.recovery.aside_op);
        try std.testing.expectEqual(3, lamp_read(&h).version);
    }
}

test "saves: a request that dispatches a worker and finds no room dispatches none" {
    for ([_]Full{ .log, .commit }) |full| {
        var h: TestHarness = undefined;
        try shop_init(&h, ":memory:");
        defer h.deinit();

        h.connect_workers();
        h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
        disk_fill_at(&h, full);
        try expect_refused(&h, .disk_full);
        try std.testing.expectEqual(0, h.server.pending_index.len);
        h.sidecar.dispatch_worker_name = null;
        ticks(&h, look_ticks);
        try std.testing.expect(!h.worker_in_flight());

        // The marker is where it was: the next one goes past it.
        h.prepare_next_request();
        _ = try h.dispatch_worker();
        h.worker_answer(.none);
        try std.testing.expect(h.worker_lifecycle_settles());
        try h.restart();
        try std.testing.expectEqual(0, h.server.pending_index.len);
    }
}

const answer_named: sidecar_harness.WorkerAnswer = .{ .named = .{
    .operation = sidecar_harness.worker_named,
    .id = sidecar_harness.worker_dispatch_id,
    .data = "{}",
} };

test "saves: a worker's end waits for room, and is saved once" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    h.sidecar.write_sql = null;
    _ = try h.dispatch_worker();
    h.sidecar.write_sql = lamp_version_bump;
    h.storage.test_free_bytes = 0;
    ticks(&h, look_ticks);
    h.worker_answer(answer_named);
    ticks(&h, 10 * look_ticks);
    try std.testing.expectEqual(1, h.server.pending_index.len);
    try std.testing.expectEqual(0, h.sidecar.submitted_handle_calls);

    h.storage.test_free_bytes = disk.free_resume;
    try std.testing.expect(h.worker_lifecycle_settles());
    try std.testing.expectEqual(1, h.sidecar.submitted_handle_calls);
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
    try std.testing.expectEqual(2, lamp_read(&h).version);
    try std.testing.expectEqual(0, h.failures_count());
}

test "saves: a worker's end that found the disk full is tried until it is saved, and never failed" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    h.sidecar.write_sql = null;
    _ = try h.dispatch_worker();
    h.sidecar.write_sql = lamp_version_bump;
    // More often than a server's own losses are tried for.
    const tries = constants.submitted_lost_max + 2;
    h.worker_answer(answer_named);
    for (0..tries) |attempt| {
        h.storage.test_commit_full = true;
        for (0..(saves.retry_seconds_max + 1) * saves.look_ticks) |_| {
            if (!h.storage.test_commit_full) break;
            h.tick_all();
        }
        try std.testing.expect(!h.storage.test_commit_full);
        try std.testing.expectEqual(1, h.server.pending_index.len);
        try std.testing.expectEqual(attempt + 1, h.sidecar.submitted_handle_calls);
        try std.testing.expectEqual(1, lamp_read(&h).version);
    }
    ticks(&h, (saves.retry_seconds_max + 1) * saves.look_ticks);
    try std.testing.expect(h.worker_lifecycle_settled());
    try std.testing.expectEqual(tries + 1, h.sidecar.submitted_handle_calls);
    // The named one each time, and not its failure's.
    try std.testing.expectEqual(
        sidecar_harness.worker_named,
        h.sidecar.submitted_handle_last.?.operation,
    );
    try std.testing.expectEqual(2, lamp_read(&h).version);
}

test "saves: no room for a run's own end in the log: it is kept, and the log goes on" {
    for ([_]sidecar_harness.WorkerAnswer{ answer_named, .none }) |answer| {
        var h: TestHarness = undefined;
        try shop_init(&h, ":memory:");
        defer h.deinit();

        h.sidecar.write_sql = null;
        _ = try h.dispatch_worker();
        h.sidecar.write_sql = lamp_version_bump;
        h.wal.?.test_room_none = true;
        h.worker_answer(answer);
        for (0..TestHarness.max_wait_ticks) |_| {
            if (!h.wal.?.test_room_none) break;
            h.tick_all();
        }
        try std.testing.expect(!h.wal.?.test_room_none);
        try std.testing.expectEqual(saves.Reason.disk_failed, h.server.saves.refusal());
        try std.testing.expect(!h.wal.?.disabled);
        try std.testing.expectEqual(1, h.server.pending_index.len);
        try std.testing.expect(h.worker_lifecycle_settles());
        // What it came to was submitted, and saved: the operation it
        // named, or its failure's.
        try std.testing.expectEqual(2, lamp_read(&h).version);
        try h.restart();
        try std.testing.expectEqual(0, h.server.pending_index.len);
    }
}

test "saves: no worker's run is started while its end could not be saved" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    // Dispatched with no worker process to run it.
    for (0..sidecar_harness.sim_worker_processes) |index| h.worker_disconnect(index);
    ticks(&h, look_ticks);
    h.sidecar.write_sql = null;
    h.sidecar.dispatch_worker_name = sidecar_harness.worker_name;
    h.inject_post();
    try (h.wait_response() orelse return error.TestUnexpectedResult).expect_ok();
    h.sidecar.dispatch_worker_name = null;
    try std.testing.expectEqual(1, h.server.pending_index.len);
    h.storage.test_free_bytes = 0;
    ticks(&h, look_ticks);
    h.connect_workers();
    ticks(&h, 5 * look_ticks);
    try std.testing.expect(!h.worker_in_flight());
    try std.testing.expectEqual(1, h.server.pending_index.len);
    h.storage.test_free_bytes = disk.free_resume;
    h.run_until(TestHarness.worker_in_flight);
    h.worker_answer(.none);
    try std.testing.expect(h.worker_lifecycle_settles());
}

const purge: App.Operation = ops.purge_login_codes;
const purge_index = index: {
    for (project_names.crons, 0..) |operation, index| if (operation == purge) break :index index;
    unreachable;
};
const purge_interval_ticks = project_names.cron_intervals_ticks[purge_index];

test "saves: a cron whose save finds no room runs again when there is, and is no failure" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    const entry = &h.server.cron_schedule.entries[purge_index];
    h.sidecar.cron_operation = purge;
    h.sidecar.cron_write_sql = lamp_version_bump;
    // Its own save finds the disk full.
    h.storage.test_commit_full = true;
    for (0..2 * purge_interval_ticks) |_| {
        if (!h.storage.test_commit_full) break;
        h.tick_all();
    }
    try std.testing.expect(!h.storage.test_commit_full);
    try std.testing.expect(entry.state == .due);
    try std.testing.expectEqual(0, entry.failures);
    try std.testing.expectEqual(1, lamp_read(&h).version);
    // Then it is short of room: the cron stays due, and is not asked.
    h.storage.test_free_bytes = 0;
    ticks(&h, look_ticks);
    const calls = h.sidecar.cron_calls_processed;
    ticks(&h, 2 * purge_interval_ticks);
    try std.testing.expectEqual(calls, h.sidecar.cron_calls_processed);
    try std.testing.expect(entry.state == .due);
    // Room again: at once, and once.
    h.storage.test_free_bytes = disk.free_resume;
    ticks(&h, 2 * look_ticks);
    try std.testing.expectEqual(2, lamp_read(&h).version);
    try std.testing.expect(entry.state == .waiting);
    try std.testing.expectEqual(0, entry.failures);
}

test "saves: the clock more than an hour behind the last save, until it is set right" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    try expect_saved(&h);
    h.time_sim.advance(-(std.time.s_per_hour + 60));
    const stopped = marks.check("the clock says");
    ticks(&h, look_ticks);
    try expect_said(stopped, "start the server again with --clock-is-right=20");
    const given_up = marks.check("error[{s}]: {s} .{s} (");
    try expect_refused(&h, .clock_behind);
    try expect_said(given_up, failure_words.of(.clock_behind).help);
    // Both times, in the record.
    const header = h.failure_newest().?;
    const last: saves.Moment = .{
        .ms = @divFloor(h.sm.mutation_committed_us, std.time.us_per_ms),
    };
    var buffer: [128]u8 = undefined;
    try std.testing.expectStringStartsWith(header.text(), try std.fmt.bufPrint(
        &buffer,
        "not tried: the last save was at {}, and the clock says ",
        .{last},
    ));

    h.time_sim.advance(120);
    ticks(&h, look_ticks);
    try expect_saved(&h);
}

test "saves: a clock that jumps ahead is taken, and said" {
    var h: TestHarness = undefined;
    try shop_init(&h, ":memory:");
    defer h.deinit();

    try expect_saved(&h);
    h.time_sim.advance(std.time.s_per_hour - 60);
    const not_said = marks.check("the clock went from");
    ticks(&h, look_ticks);
    try not_said.expect_not_hit();
    h.time_sim.advance(2 * std.time.s_per_hour);
    const said = marks.check("the clock went from");
    ticks(&h, look_ticks);
    try said.expect_hit();
    try expect_saved(&h);
    try std.testing.expect(h.sm.mutation_committed_us <= h.sm.now_us);
}

/// A database in a file, and another program's connection to it.
const Beside = struct {
    path_buffer: [paths.path_max]u8,
    path: [:0]const u8,
    outside: ?*sqlite.sqlite3,

    fn init(beside: *Beside, comptime name: []const u8) void {
        beside.path = paths.temporary(&beside.path_buffer, name, ".db");
        beside.outside = null;
    }

    fn run(beside: *Beside, sql: [*:0]const u8) void {
        if (beside.outside == null) {
            assert(sqlite.sqlite3_open(beside.path.ptr, &beside.outside) == sqlite.SQLITE_OK);
        }
        assert(sqlite.sqlite3_exec(beside.outside, sql, null, null, null) == sqlite.SQLITE_OK);
    }

    /// The one number a query gives.
    fn number(beside: *Beside, sql: [*:0]const u8) i64 {
        var stmt: ?*sqlite.sqlite3_stmt = null;
        const code = sqlite.sqlite3_prepare_v2(beside.outside, sql, -1, &stmt, null);
        assert(code == sqlite.SQLITE_OK);
        defer _ = sqlite.sqlite3_finalize(stmt);

        assert(sqlite.sqlite3_step(stmt) == sqlite.SQLITE_ROW);
        return sqlite.sqlite3_column_int64(stmt, 0);
    }

    fn deinit(beside: *Beside) void {
        if (beside.outside) |db| assert(sqlite.sqlite3_close(db) == sqlite.SQLITE_OK);
        var buffer: [paths.path_max + 4]u8 = undefined;
        for ([_][]const u8{ "", "-wal", "-shm" }) |suffix| {
            const file = std.fmt.bufPrint(&buffer, "{s}{s}", .{ beside.path, suffix }) catch
                unreachable;
            std.fs.cwd().deleteFile(file) catch {};
        }
    }
};

test "saves: another program's lock is waited for once, and then only asked for" {
    var beside: Beside = undefined;
    beside.init("sim_sidecar_saves_lock");
    defer beside.deinit();

    var h: TestHarness = undefined;
    try shop_init(&h, beside.path);
    defer h.deinit();

    try expect_saved(&h);
    beside.run("BEGIN IMMEDIATE;");
    var timer = try std.time.Timer.start();
    const locked = marks.check("is locked by another program");
    try expect_refused(&h, .database_locked);
    try locked.expect_hit();
    const wait_ns = App.Storage.busy_timeout_ms * std.time.ns_per_ms;
    try std.testing.expect(timer.lap() >= wait_ns);
    // Ten more, and a page after each: under the wait of one.
    for (0..10) |_| try expect_refused(&h, .database_locked);
    try std.testing.expect(timer.read() < wait_ns);
    try std.testing.expectEqual(1, h.failures_count());

    beside.run("ROLLBACK;");
    h.tick_all();
    try std.testing.expectEqual(null, h.server.saves.refusal());
    try expect_saved(&h);
}

const Harm = enum { page, header, read };

const page_size = 4096;

/// Harm the database's file under the server, and make the server read it
/// again: another program saved.
fn harm(beside: *Beside, what: Harm) !void {
    beside.run("CREATE TABLE IF NOT EXISTS other (n INTEGER);");
    const page = beside.number("SELECT rootpage FROM sqlite_master WHERE name = 'products';");
    beside.run("PRAGMA wal_checkpoint(TRUNCATE);");
    const file = try std.fs.cwd().openFile(beside.path, .{ .mode = .read_write });
    defer file.close();

    const garbage = [_]u8{0xa5} ** page_size;
    switch (what) {
        .page => try file.pwriteAll(&garbage, @intCast((page - 1) * page_size)),
        .header => try file.pwriteAll(garbage[0..64], 0),
        .read => try reads_fail(beside.path),
    }
    beside.run("INSERT INTO other (n) VALUES (1);");
}

/// Every descriptor this process has of the file at `path` is made one of
/// a folder: to read it fails, as a disk that fails does.
fn reads_fail(path: []const u8) !void {
    var folder = try std.fs.cwd().openDir("/", .{});
    defer folder.close();

    var made: u32 = 0;
    for (3..1024) |fd| {
        var name_buffer: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "/proc/self/fd/{d}", .{fd});
        var link_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const link = std.posix.readlink(name, &link_buffer) catch continue;
        if (!std.mem.eql(u8, link, path)) continue;
        try std.posix.dup2(folder.fd, @intCast(fd));
        made += 1;
    }
    // The server's and the other program's.
    assert(made >= 2);
}

test "saves: a damaged database, one that is none and a disk that fails are told apart" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;

    const Told = struct { Harm, failure_record.Cause, []const u8 };
    for ([_]Told{
        .{ .page, .database_damaged, "malformed" },
        .{ .header, .not_a_database, "not a database" },
        .{ .read, .database_fault, "disk I/O error" },
    }) |told| {
        var beside: Beside = undefined;
        beside.init("sim_sidecar_saves_harm");
        defer beside.deinit();

        var h: TestHarness = undefined;
        try shop_init(&h, beside.path);
        defer h.deinit();

        try expect_saved(&h);
        // Nobody is signed in: whose session is over is in the database
        // too, and a server that cannot read that stops.
        h.io.cookie = .none;
        // The reads this test made itself (`expect_saved`) are held,
        // and would keep the other program's checkpoint back: the
        // server lets go before it waits.
        try std.testing.expect(h.server.wait_next(1, 0) == .block_ns);
        try harm(&beside, told[0]);
        const op = h.wal.?.op;
        const given_up = marks.check("error[{s}]: {s} .{s} (");
        const response = try request(&h, .save);
        const line = "): {s}; saved: nothing; cause: ";
        var line_buffer: [512]u8 = undefined;
        const about = failure_words.of(told[1]).what;
        try expect_said(given_up, try std.fmt.bufPrint(&line_buffer, line, .{about}));
        try response.expect_failure(.failed);
        const header = h.failure_newest().?;
        try std.testing.expectEqual(@intFromEnum(told[1]), header.cause);
        try std.testing.expect(std.mem.indexOf(u8, header.text(), told[2]) != null);
        try std.testing.expectEqual(op, h.wal.?.op);
        // Nothing that passes by itself: each one is tried, and told.
        try std.testing.expectEqual(null, h.server.saves.refusal());
        try std.testing.expectEqual(1, h.failures_count());
    }
}

test "saves: whatever goes wrong in whatever order, a save is made whole or refused whole" {
    var beside: Beside = undefined;
    beside.init("sim_sidecar_saves_any");
    defer beside.deinit();

    var h: TestHarness = undefined;
    try shop_init(&h, beside.path);
    defer h.deinit();

    var prng = PRNG.from_seed(std.testing.random_seed);
    var locked = false;
    // One of each first: a seed can leave the clock behind from its
    // beginning, and then has none that is saved.
    try expect_saved(&h);
    var saved: i64 = 1;
    h.storage.test_free_bytes = 0;
    ticks(&h, look_ticks);
    try (try request(&h, .save)).expect_failure(.nothing_applied);
    // `TestHarness.post_body` has more ids than this takes.
    for (0..200) |_| {
        const Step = enum { save, read, room, no_room, full_log, full_commit, clock, lock, start };
        switch (prng.enum_weighted(Step, .{
            .save = 40,
            .read = 10,
            .room = 12,
            .no_room = 5,
            .full_log = 5,
            .full_commit = 5,
            .clock = 10,
            .lock = 4,
            .start = 2,
        })) {
            .save => {
                const response = try request(&h, .save);
                if (response.failure() == null) saved += 1;
                if (response.failure()) |outcome| {
                    try std.testing.expectEqual(.nothing_applied, outcome);
                }
            },
            .read => try (try request(&h, .read)).expect_ok(),
            .room => h.storage.test_free_bytes = disk.free_resume,
            .no_room => h.storage.test_free_bytes = prng.int_inclusive(u64, disk.free_resume - 1),
            .full_log => h.wal.?.test_room_none = true,
            .full_commit => h.storage.test_commit_full = true,
            .clock => h.time_sim.advance(
                @as(i64, prng.int_inclusive(u32, 4 * std.time.s_per_hour)) -
                    2 * std.time.s_per_hour,
            ),
            .lock => {
                beside.run(if (locked) "ROLLBACK;" else "BEGIN IMMEDIATE;");
                locked = !locked;
            },
            .start => if (!locked) try start_again(&h),
        }
        ticks(&h, prng.int_inclusive(u32, 2 * look_ticks));
        try std.testing.expectEqual(1 + saved, lamp_read(&h).version);
        try std.testing.expect(!h.storage.in_transaction());
        try std.testing.expect(!h.wal.?.disabled);
    }

    // Everything put right: saves are taken with nobody's help.
    if (locked) beside.run("ROLLBACK;");
    h.storage.test_free_bytes = null;
    h.storage.test_commit_full = false;
    h.wal.?.test_room_none = false;
    h.time_sim.advance(400 * std.time.s_per_hour);
    ticks(&h, (saves.retry_seconds_max + 1) * saves.look_ticks);
    try expect_saved(&h);
    // One entry for each, and the next server finds them all.
    try std.testing.expectEqual(2 + saved, lamp_read(&h).version);
    try std.testing.expectEqual(@as(u64, @intCast(1 + saved)), h.wal.?.op - 1);
    try h.restart();
    try std.testing.expectEqual(@as(u64, @intCast(1 + saved)), h.wal.?.op - 1);
}

fn start_again(h: *TestHarness) !void {
    try h.restart();
    // Not `connect_sidecar`: its crons wait for a save.
    h.connect_sidecar_unsettled();
    h.connect_http();
}
