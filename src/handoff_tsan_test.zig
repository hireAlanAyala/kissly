//! Rule H, the hand-off, on threads under ThreadSanitizer, in both
//! regions. The request region (first): the server's real side
//! (`shm_bus.zig`'s
//! `SharedMemoryBus`) on the test's thread, and two processes, each a
//! thread that takes and answers with the real process side, a core of
//! its own (`shm_process.zig`'s `Core`: `take`, `finish`), the code every
//! sidecar's process runs. Last, one core between two threads that
//! finish the same ticket.
//!
//! The six words are atomics, the lengths and both areas plain
//! memory, so ThreadSanitizer reports any access to them that the words
//! do not order: the hand-off's happens-before argument, checked on every
//! execution it sees, in the code that ships. The test itself checks what
//! a race report would not: no request runs twice (runs counted per
//! request id), every answer the server reads is whole and the right
//! one, no process finishes a CALL it should have run, and every CALL is
//! either answered or given up. The server gives CALLs up at random
//! (`release`, `cancel = g`) and publishes each to either process at
//! random, so slots move between processes and between assignments
//! under the processes' polls.
//!
//! Built with `sanitize_thread` (build.zig, `unit-test`, Linux): a
//! report makes the binary exit with ThreadSanitizer's code, and the
//! step fails. Mutations it catches: `assignment` stored before `owner`
//! in the publish (a process takes another's CALL: a race on the answer
//! area, and the finish's check stops it; or no process takes it, and
//! the assignment stands until the test's bound), `done` stored before
//! the answer's length (a race on it, and broken answers).
//! What threads cannot reach in practice (the window between a take's
//! two loads of `assignment`, a load made weaker than sequentially
//! consistent on x86-64) is counted instead in the aarch64 disassembly
//! (`src/scripts/handoff_checks.sh disasm`).
//!
//! That these tests can fail is checked too (`src/scripts/
//! handoff_checks.sh tsan`): two controls are built from this file, each
//! with one load of the server's real code made relaxed (the
//! `handoff_control` module, `Control` in build.zig), and
//! ThreadSanitizer must report a race in each. `done_relaxed` is the
//! request region's load of `done`: nothing then orders the process's
//! answer before the server's read of it. `turn_relaxed` is the worker
//! region's load of `turn`: the same for a run's QUERY.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("dte/protocol.zig");
const shm_process = @import("dte/shm_process.zig");
const Core = shm_process.Core;
const control = @import("handoff_control").control;
const Bus = @import("dte/shm_bus.zig").SharedMemoryBusType(.{
    .slot_count = 4,
    .done_load = if (control == .done_relaxed) .monotonic else .seq_cst,
});

const processes = [_]u64{ 0x11, 0x22 };
/// How many CALLs the server publishes. Under ThreadSanitizer a round is
/// some microseconds; 20,000 run in a few seconds.
const calls = 20_000;
const args_max = 96;
/// One in this many polls of a slot whose CALL is out gives it up.
const give_up_one_in = 512;

/// The arguments of request `request_id`, and the answer's payload to
/// them: functions of the id alone, so that either side can tell the
/// right CALL and the right answer from any other.
fn args_byte(request_id: u64, index: usize) u8 {
    return @truncate(request_id *% 31 +% index);
}

fn args_len(request_id: u64) usize {
    return @intCast(request_id % args_max);
}

fn answer_byte(request_id: u64, index: usize) u8 {
    return args_byte(request_id, index) ^ 0x5A;
}

const name = "handle";

const Harness = struct {
    bus: Bus = .{},
    stop: std.atomic.Value(bool) = .init(false),
    /// Per request id: how many times a process ran it.
    runs: [calls + 1]std.atomic.Value(u8) = @splat(.init(0)),
    /// A CALL a process copied that is not the one its id says, or one it
    /// finished with nothing though the server had not given it up.
    process_bad: std.atomic.Value(u32) = .init(0),

    // The server's thread only.
    answered: [calls + 1]u8 = @splat(0),
    answered_count: u32 = 0,
    given_up: u32 = 0,
    broken: u32 = 0,
    answers_bad: u32 = 0,

    fn on_frame(context: *anyopaque, slot_index: u8, frame: []const u8) void {
        const harness: *Harness = @ptrCast(@alignCast(context));
        const request_id = harness.bus.sent_request_ids[slot_index];
        assert(request_id >= 1 and request_id <= calls);
        harness.answered[request_id] += 1;
        harness.answered_count += 1;
        const len = args_len(request_id);
        const whole = frame.len == 10 + len and
            frame[0] == @intFromEnum(protocol.CallTag.result) and
            std.mem.readInt(u64, frame[1..9], .big) == request_id and
            frame[9] == 0;
        if (!whole) {
            harness.answers_bad += 1;
            return;
        }
        for (frame[10..], 0..) |byte, index| {
            if (byte != answer_byte(request_id, index)) {
                harness.answers_bad += 1;
                return;
            }
        }
    }

    fn on_broken(context: *anyopaque, _: u8, _: []const u8) void {
        const harness: *Harness = @ptrCast(@alignCast(context));
        harness.broken += 1;
    }
};

fn process_run(harness: *Harness, process: u64, buf: []u8) void {
    var core = Core.init(&harness.bus.region.?.slots, process);
    var frame = shm_process.Frame.init(buf);
    // The answer is built here, in the thread's own memory, and handed to
    // the core: no thread but the server's and the core's own code touches
    // the region.
    var answer: [10 + args_max]u8 = undefined;
    while (!harness.stop.load(.seq_cst)) {
        switch (core.take(&frame)) {
            .none => std.Thread.yield() catch {},
            // One thread takes from this core.
            .busy => unreachable,
            .call => |call| process_answer(harness, &core, call, &answer),
        }
    }
    // What it passed over, the server had given up: nothing else.
    const refused_wrongly = core.refused.get(.unreadable) + core.refused.get(.ran_already);
    if (refused_wrongly != 0) _ = harness.process_bad.fetchAdd(1, .seq_cst);
}

fn process_answer(
    harness: *Harness,
    core: *Core,
    call: shm_process.Call,
    answer: *[10 + args_max]u8,
) void {
    if (call.request_id == 0 or call.request_id > calls) {
        _ = harness.process_bad.fetchAdd(1, .seq_cst);
        assert(core.finish(call.ticket, &.{}) == .ok);
        return;
    }
    _ = harness.runs[call.request_id].fetchAdd(1, .seq_cst);
    const len = args_len(call.request_id);
    var right = std.mem.eql(u8, call.name, name) and call.args.len == len;
    if (right) {
        for (call.args, 0..) |byte, index| {
            if (byte != args_byte(call.request_id, index)) right = false;
        }
    }
    if (!right) _ = harness.process_bad.fetchAdd(1, .seq_cst);
    answer[0] = @intFromEnum(protocol.CallTag.result);
    std.mem.writeInt(u64, answer[1..9], call.request_id, .big);
    answer[9] = 0;
    for (answer[10..][0..len], 0..) |*byte, index| {
        byte.* = answer_byte(call.request_id, index);
    }
    // The process held the slot, whatever the server did meanwhile.
    if (core.finish(call.ticket, answer[0 .. 10 + len]) != .ok) {
        _ = harness.process_bad.fetchAdd(1, .seq_cst);
    }
}

fn server_publish(harness: *Harness, slot_index: u8, request_id: u64, owner: u64) void {
    var args: [args_max]u8 = undefined;
    const len = args_len(request_id);
    for (args[0..len], 0..) |*byte, index| byte.* = args_byte(request_id, index);
    const request = harness.bus.get_slot_request_buf(slot_index).?;
    const frame_len = protocol.build_call(request, request_id, name, args[0..len]).?;
    harness.bus.finalize_slot_send(slot_index, @intCast(frame_len), owner);
}

test "rule H on threads: the real server and process sides, no race, no CALL twice" {
    const allocator = std.testing.allocator;
    const harness = try allocator.create(Harness);
    defer allocator.destroy(harness);

    harness.* = .{};
    harness.bus.create_test(Harness.on_frame, Harness.on_broken, harness);
    defer harness.bus.deinit();

    harness.bus.set_ready();

    var buffers: [processes.len][]u8 = undefined;
    for (&buffers) |*buffer| buffer.* = try allocator.alloc(u8, protocol.frame_max);
    defer for (buffers) |buffer| allocator.free(buffer);

    var threads: [processes.len]std.Thread = undefined;
    for (&threads, processes, buffers) |*thread, process, buffer| {
        thread.* = try std.Thread.spawn(.{}, process_run, .{ harness, process, buffer });
    }

    var prng = stdx.PRNG.from_seed(0x5eed_4a3d);
    var request_next: u64 = 1;
    // How many passes each slot's assignment has stood: one that stands
    // for this many was taken by no process, or never finished, and the
    // test stops there rather than wait for ever. A process takes a CALL
    // within a few of its polls, so a normal run's longest wait is a
    // tiny fraction of the bound (some 15,000 passes, of 10,000,000).
    var standing: [Bus.slot_count]u64 = @splat(0);
    const standing_max: u64 = 10_000_000;
    var stuck = false;
    var passes: u64 = 0;
    while (true) : (passes += 1) {
        harness.bus.poll_responses();
        var all_free = true;
        for (0..Bus.slot_count) |index| {
            const slot_index: u8 = @intCast(index);
            if (harness.bus.slot_available(slot_index)) {
                standing[index] = 0;
                if (request_next > calls) continue;
                const owner = processes[prng.index(&processes)];
                server_publish(harness, slot_index, request_next, owner);
                request_next += 1;
            } else if (harness.bus.call_outstanding[slot_index] and
                prng.chance(stdx.PRNG.ratio(1, give_up_one_in)))
            {
                harness.bus.release(slot_index);
                harness.given_up += 1;
            }
            standing[index] += 1;
            if (standing[index] > standing_max) stuck = true;
            all_free = false;
        }
        if (stuck) break;
        if (all_free and request_next > calls) break;
        if (passes % 64 == 0) std.Thread.yield() catch {};
    }
    harness.stop.store(true, .seq_cst);
    for (threads) |thread| thread.join();

    // An assignment no process took or finished: lost.
    try std.testing.expect(!stuck);

    var ran: u32 = 0;
    for (1..calls + 1) |request_id| {
        const runs = harness.runs[request_id].load(.seq_cst);
        // Never twice.
        try std.testing.expect(runs <= 1);
        try std.testing.expect(harness.answered[request_id] <= 1);
        // An answer read is one the process ran.
        if (harness.answered[request_id] == 1) try std.testing.expectEqual(@as(u8, 1), runs);
        ran += runs;
    }
    try std.testing.expectEqual(@as(u32, 0), harness.process_bad.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 0), harness.answers_bad);
    try std.testing.expectEqual(@as(u32, 0), harness.broken);
    // Every CALL answered or given up, once.
    try std.testing.expectEqual(@as(u32, calls), harness.answered_count + harness.given_up);
    // Both kinds happened: the test is not one of answers only.
    try std.testing.expect(harness.given_up > 0);
    try std.testing.expect(harness.answered_count > 0);
    try std.testing.expect(ran >= harness.answered_count);
}

// =====================================================================
// The worker region: the real `WorkerDispatch` on the test's thread, two
// worker processes on others, a core each (`take`, `query`, `reply`,
// `finish`). Each run asks
// a few queries, each answered on the server's turn, and finishes with a
// RESULT; the server stops runs at random (`cancel = g`, one store), and
// a stopped run's process finishes with nothing. ThreadSanitizer checks
// every access to the QUERY in the answer area, the QUERY_RESULT in the
// request area and the RESULT against the words that order it (`turn`,
// `reply`, `done`); the test checks that no run runs twice, every QUERY
// the server reads is the run's next, every QUERY_RESULT a process
// reads is its query's, every RESULT read is whole and the run's, and
// every run ends once, answered or stopped. A run whose queries are
// never answered ends only by a stop, and would look clean: so a run
// that is answered must have had every query its request id calls for
// answered, and some answered runs must have had queries. Mutations it
// catches: in
// the server's query, `reply` stored before the QUERY_RESULT's length
// (races on it); in the process's query, `turn` stored before the
// QUERY's length (races, and QUERYs the server cannot read).
// =====================================================================

const WorkerDispatch = @import("dte/worker_dispatch.zig").WorkerDispatchOrderedType(
    4,
    if (control == .turn_relaxed) .monotonic else .seq_cst,
);
const DispatchId = @import("dte/pending_dispatch.zig").DispatchId;
const worker_processes = [_]u64{ 0x31, 0x32 };
const worker_runs = 4_000;
/// One in this many polls of a run that is out stops it.
const worker_stop_one_in = 64;

/// The QUERY of run `request_id`'s query `query_id`: its SQL names both,
/// and the server's storage answers with a row count that names them
/// too, so that either side can tell the right one from any other.
fn worker_sql(buf: []u8, request_id: u64, query_id: u16) []const u8 {
    return std.fmt.bufPrint(buf, "SELECT {d}, {d}", .{ request_id, query_id }) catch unreachable;
}

fn worker_rows_count(request_id: u64, query_id: u16) u32 {
    return @truncate(request_id *% 131 +% query_id);
}

fn worker_queries(request_id: u64) u16 {
    return @intCast(request_id % 4);
}

const WorkerHarness = struct {
    wd: WorkerDispatch,
    stop: std.atomic.Value(bool) = .init(false),
    runs: [worker_runs + 1]std.atomic.Value(u8) = @splat(.init(0)),
    process_bad: std.atomic.Value(u32) = .init(0),
    stopped_seen: std.atomic.Value(u32) = .init(0),

    // The server's thread only.
    queries_bad: u32 = 0,
    results_bad: u32 = 0,
    answered: u32 = 0,
    /// Of those, the runs that asked queries.
    answered_queries: u32 = 0,
    stopped: u32 = 0,
};

/// The server's storage: answers each QUERY with no columns and a row
/// count of its request id and query id, read from its SQL, which the
/// server copied out of the answer area.
const WorkerStorage = struct {
    pub const QueryMode = enum { query, query_all };
    raw_fault: protocol.SqlFault = .sql,
    harness: *WorkerHarness,

    pub fn raw_error(_: anytype) []const u8 {
        return "the test storage refused it";
    }

    pub fn query_raw_worker(
        storage: *const WorkerStorage,
        sql: []const u8,
        _: []const u8,
        _: u8,
        mode: QueryMode,
        out: []u8,
    ) ?[]const u8 {
        assert(mode == .query_all);
        var words = std.mem.tokenizeAny(u8, sql, "SELECT ,");
        const request_id = std.fmt.parseInt(u64, words.next() orelse "", 10) catch 0;
        const query_id = std.fmt.parseInt(u16, words.next() orelse "", 10) catch 0;
        if (request_id == 0 or request_id > worker_runs) storage.harness.queries_bad += 1;
        std.mem.writeInt(u16, out[0..2], 0, .big);
        std.mem.writeInt(u32, out[2..6], worker_rows_count(request_id, query_id), .big);
        return out[0..6];
    }
};

fn worker_process_run(harness: *WorkerHarness, process: u64, buf: []u8) void {
    var core = Core.init(&harness.wd.region.?.slots, process);
    // The CALL, and then each QUERY_RESULT over it: the run keeps its
    // ticket and its request id by value.
    var frame = shm_process.Frame.init(buf);
    var query_frame: [64]u8 = undefined;
    var sql_buf: [32]u8 = undefined;
    // Flag, operation, id and data, after the frame's tag and number.
    const result_size = 1 + 2 + 16 + "{}".len;
    var result_frame: [1 + 8 + result_size]u8 = undefined;
    while (!harness.stop.load(.seq_cst)) {
        const call = switch (core.take(&frame)) {
            .none => {
                std.Thread.yield() catch {};
                continue;
            },
            .busy => unreachable,
            .call => |call| call,
        };
        const ticket = call.ticket;
        const request_id = call.request_id;
        if (request_id == 0 or request_id > worker_runs) {
            _ = harness.process_bad.fetchAdd(1, .seq_cst);
            assert(core.finish(ticket, &.{}) == .ok);
            continue;
        }
        _ = harness.runs[request_id].fetchAdd(1, .seq_cst);
        var stopped = false;
        for (0..worker_queries(request_id)) |query| {
            const query_id: u16 = @intCast(query);
            const sql = worker_sql(&sql_buf, request_id, query_id);
            var payload: [48]u8 = undefined;
            std.mem.writeInt(u16, payload[0..2], query_id, .big);
            std.mem.writeInt(u16, payload[2..4], @intCast(sql.len), .big);
            stdx.copy_disjoint(.exact, u8, payload[4..][0..sql.len], sql);
            payload[4 + sql.len] = @intFromEnum(protocol.QueryMode.query_all);
            payload[5 + sql.len] = 0;
            const tag = @intFromEnum(protocol.CallTag.query);
            const query_payload = payload[0 .. 6 + sql.len];
            const len = shm_process.frame_write(&query_frame, tag, request_id, query_payload);
            switch (core.query(ticket, query_frame[0..len])) {
                .ok => {},
                .stopped => {
                    stopped = true;
                    break;
                },
                else => _ = harness.process_bad.fetchAdd(1, .seq_cst),
            }
            const reply = while (true) {
                switch (core.reply(ticket, &frame)) {
                    .waiting => std.Thread.yield() catch {},
                    else => |reply| break reply,
                }
            };
            switch (reply) {
                .waiting => unreachable,
                .stopped => {
                    stopped = true;
                    break;
                },
                .broken, .not_held, .no_query => _ = harness.process_bad.fetchAdd(1, .seq_cst),
                .answer => |answer| {
                    const rows = answer[protocol.query_result_header_size..];
                    if (rows.len != 6 or std.mem.readInt(u32, rows[2..6], .big) !=
                        worker_rows_count(request_id, query_id))
                    {
                        _ = harness.process_bad.fetchAdd(1, .seq_cst);
                    }
                },
            }
        }
        if (stopped or core.stopped(ticket) == .stopped) {
            _ = harness.stopped_seen.fetchAdd(1, .seq_cst);
            if (core.finish(ticket, &.{}) != .ok) _ = harness.process_bad.fetchAdd(1, .seq_cst);
            continue;
        }
        // The RESULT: an operation, and this run's number as its id.
        var result: [result_size]u8 = undefined;
        const result_len = protocol.build_worker_result(&result, .{
            .named = .{ .operation = 1, .id = request_id, .data = "{}" },
        });
        assert(result_len == result_size);
        const tag = @intFromEnum(protocol.CallTag.result);
        const len = shm_process.frame_write(&result_frame, tag, request_id, result[0..result_len]);
        if (core.finish(ticket, result_frame[0..len]) != .ok) {
            _ = harness.process_bad.fetchAdd(1, .seq_cst);
        }
    }
    const refused_wrongly = core.refused.get(.unreadable) + core.refused.get(.ran_already);
    if (refused_wrongly != 0) _ = harness.process_bad.fetchAdd(1, .seq_cst);
}

test "rule H on threads, worker region: the real server and worker sides, no race, no run twice" {
    const allocator = std.testing.allocator;
    const harness = try allocator.create(WorkerHarness);
    defer allocator.destroy(harness);

    harness.* = .{ .wd = WorkerDispatch.init_test() };
    defer harness.wd.deinit_test();

    var buffers: [worker_processes.len][]u8 = undefined;
    for (&buffers) |*buffer| buffer.* = try allocator.alloc(u8, protocol.frame_max);
    defer for (buffers) |buffer| allocator.free(buffer);

    var threads: [worker_processes.len]std.Thread = undefined;
    for (&threads, worker_processes, buffers) |*thread, process, buffer| {
        thread.* = try std.Thread.spawn(.{}, worker_process_run, .{ harness, process, buffer });
    }

    const wd = &harness.wd;
    const storage: WorkerStorage = .{ .harness = harness };
    var prng = stdx.PRNG.from_seed(0x5eed_70c4);
    var dispatched: u64 = 0;
    var tick: u32 = 0;
    var stuck_passes: u64 = 0;
    const timeout_ticks = @import("dte/constants.zig").worker_timeout_min_ms /
        @import("dte/constants.zig").tick_ms;
    while (true) : (tick +%= 1) {
        // Each process one run at a time (I7), in a free slot.
        for (worker_processes) |process| {
            if (dispatched == worker_runs) break;
            if (!wd.idle(process)) continue;
            const slot = wd.acquire_slot() orelse break;
            dispatched += 1;
            const id: DispatchId = .{ .op = dispatched, .index = 0 };
            wd.dispatch(slot, "w", "", id, process, tick, timeout_ticks);
            assert(wd.entries[slot].request_id == dispatched);
        }
        wd.poll_completions(&storage, tick);
        while (wd.take_completed()) |entry| {
            if (entry.run_failure != .none or entry.result_kind != .named or
                entry.result_id != entry.request_id) harness.results_bad += 1;
            // Every query of the run was answered before its RESULT.
            const queries = worker_queries(entry.request_id);
            if (entry.queries != queries) harness.queries_bad += 1;
            if (queries > 0) harness.answered_queries += 1;
            harness.answered += 1;
            wd.release(entry);
        }
        // A query past the most, or one that is not one: never here.
        if (wd.take_cut_short() != null) harness.queries_bad += 1;
        while (wd.take_settled()) |entry| wd.release(entry);
        for (&wd.entries) |*entry| {
            if (entry.state != .in_flight) continue;
            if (!prng.chance(stdx.PRNG.ratio(1, worker_stop_one_in))) continue;
            wd.stop(entry, tick, 1_000_000);
            harness.stopped += 1;
        }
        wd.invariants();
        var all_free = true;
        for (&wd.entries) |*entry| {
            if (entry.state != .free) all_free = false;
        }
        if (all_free and dispatched == worker_runs) break;
        stuck_passes += 1;
        if (stuck_passes > 50_000_000) break;
        if (tick % 64 == 0) std.Thread.yield() catch {};
    }
    harness.stop.store(true, .seq_cst);
    for (threads) |thread| thread.join();

    try std.testing.expect(stuck_passes <= 50_000_000);
    var ran: u32 = 0;
    for (1..worker_runs + 1) |request_id| {
        const runs = harness.runs[request_id].load(.seq_cst);
        try std.testing.expect(runs <= 1);
        ran += runs;
    }
    try std.testing.expectEqual(@as(u32, 0), harness.process_bad.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 0), harness.queries_bad);
    try std.testing.expectEqual(@as(u32, 0), harness.results_bad);
    // Every run ended once: answered, or stopped.
    try std.testing.expectEqual(@as(u32, worker_runs), harness.answered + harness.stopped);
    try std.testing.expect(harness.stopped > 0);
    try std.testing.expect(harness.answered > 0);
    try std.testing.expect(harness.answered_queries > 0);
    try std.testing.expect(harness.stopped_seen.load(.seq_cst) > 0);
    try std.testing.expect(ran >= harness.answered);
}

// =====================================================================
// One core, two threads, one ticket. A process's thread takes a CALL and
// answers it; a second thread of the same process holds the same ticket
// and finishes it with nothing, as a handler the adapter gave up on
// does when it returns late. The core's check of the ticket and its
// store of `done` are one step under the slot's lock (`Core.hold`), so
// each ticket is finished once, by whichever came first, and the other
// is told `not_held` and stores nothing. For a CALL of an odd request id
// the answering thread waits until the ticket is dead before it
// finishes, so the late thread is first there every time, not by
// chance; for an even one the two race, and ThreadSanitizer watches the
// answer area and its length. The test counts: every CALL
// finished exactly once, the server's count of answers the answering
// thread's, its count of CALLs finished with nothing the late thread's.
// Mutation it catches: the check under the lock removed from `hold`
// (both threads store: the core's own assertion on `done`, or a race).
// =====================================================================

const pair_process: u64 = 0x41;
const pair_calls = 4_000;

const PairHarness = struct {
    bus: Bus = .{},
    core: Core = undefined,
    stop: std.atomic.Value(bool) = .init(false),
    /// The ticket of the CALL the answering thread took last.
    ticket: std.atomic.Value(u64) = .init(0),
    answering_finished: std.atomic.Value(u32) = .init(0),
    answering_late: std.atomic.Value(u32) = .init(0),
    late_finished: std.atomic.Value(u32) = .init(0),
    bad: std.atomic.Value(u32) = .init(0),

    // The server's thread only.
    answered: u32 = 0,
    nothing: u32 = 0,
    broken: u32 = 0,

    fn on_frame(context: *anyopaque, slot_index: u8, frame: []const u8) void {
        const harness: *PairHarness = @ptrCast(@alignCast(context));
        const request_id = harness.bus.sent_request_ids[slot_index];
        const whole = frame.len == 10 and
            frame[0] == @intFromEnum(protocol.CallTag.result) and
            std.mem.readInt(u64, frame[1..9], .big) == request_id and
            frame[9] == 0;
        if (whole) harness.answered += 1 else harness.broken += 1;
    }

    fn on_broken(context: *anyopaque, _: u8, why: []const u8) void {
        const harness: *PairHarness = @ptrCast(@alignCast(context));
        if (std.mem.eql(u8, why, "it finished with no answer")) {
            harness.nothing += 1;
        } else {
            harness.broken += 1;
        }
    }
};

/// How many times a thread yields for the other before the test gives
/// up, rather than wait for ever: the other thread needs one pass.
const pair_yields_max = 50_000_000;

fn pair_answering_run(harness: *PairHarness, buf: []u8) void {
    const core = &harness.core;
    var frame = shm_process.Frame.init(buf);
    var answer: [10]u8 = undefined;
    while (!harness.stop.load(.seq_cst)) {
        const call = switch (core.take(&frame)) {
            .none => {
                std.Thread.yield() catch {};
                continue;
            },
            // The late thread never takes.
            .busy => unreachable,
            .call => |call| call,
        };
        harness.ticket.store(@intFromEnum(call.ticket), .seq_cst);
        if (call.request_id % 2 == 1) {
            // The late thread first: wait until the ticket is dead.
            var yields: u64 = 0;
            while (core.stopped(call.ticket) != .not_held) : (yields += 1) {
                if (yields == pair_yields_max) {
                    _ = harness.bad.fetchAdd(1, .seq_cst);
                    return;
                }
                std.Thread.yield() catch {};
            }
        }
        answer[0] = @intFromEnum(protocol.CallTag.result);
        std.mem.writeInt(u64, answer[1..9], call.request_id, .big);
        answer[9] = 0;
        switch (core.finish(call.ticket, &answer)) {
            .ok => _ = harness.answering_finished.fetchAdd(1, .seq_cst),
            .not_held => _ = harness.answering_late.fetchAdd(1, .seq_cst),
            else => _ = harness.bad.fetchAdd(1, .seq_cst),
        }
    }
}

fn pair_late_run(harness: *PairHarness) void {
    const core = &harness.core;
    while (!harness.stop.load(.seq_cst)) {
        // The last ticket it knows, live or dead, at every pass: a dead
        // one is refused each time.
        const ticket: shm_process.Ticket = @enumFromInt(harness.ticket.load(.seq_cst));
        switch (core.finish(ticket, &.{})) {
            .ok => _ = harness.late_finished.fetchAdd(1, .seq_cst),
            .not_held => {},
            else => _ = harness.bad.fetchAdd(1, .seq_cst),
        }
        std.Thread.yield() catch {};
    }
}

test "rule H on threads, one core on two: a ticket finished by both is finished once" {
    const allocator = std.testing.allocator;
    const harness = try allocator.create(PairHarness);
    defer allocator.destroy(harness);

    harness.* = .{};
    harness.bus.create_test(PairHarness.on_frame, PairHarness.on_broken, harness);
    defer harness.bus.deinit();

    harness.bus.set_ready();
    harness.core = Core.init(&harness.bus.region.?.slots, pair_process);

    const buffer = try allocator.alloc(u8, protocol.frame_max);
    defer allocator.free(buffer);

    const answering = try std.Thread.spawn(.{}, pair_answering_run, .{ harness, buffer });
    const late = try std.Thread.spawn(.{}, pair_late_run, .{harness});

    // One CALL at a time, in slot 0: the late thread's ticket is then the
    // CALL's that is out, or the one before it, which is dead.
    var request_next: u64 = 1;
    var passes: u64 = 0;
    var stuck = false;
    while (true) : (passes += 1) {
        harness.bus.poll_responses();
        if (harness.bus.slot_available(0)) {
            if (request_next > pair_calls) break;
            const request = harness.bus.get_slot_request_buf(0).?;
            const frame_len = protocol.build_call(request, request_next, name, "").?;
            harness.bus.finalize_slot_send(0, @intCast(frame_len), pair_process);
            request_next += 1;
            passes = 0;
        }
        if (passes > pair_yields_max) stuck = true;
        if (stuck or harness.bad.load(.seq_cst) != 0) break;
        if (passes % 64 == 0) std.Thread.yield() catch {};
    }
    harness.stop.store(true, .seq_cst);
    answering.join();
    late.join();

    try std.testing.expect(!stuck);
    try std.testing.expectEqual(@as(u32, 0), harness.bad.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 0), harness.broken);
    const answering_finished = harness.answering_finished.load(.seq_cst);
    const answering_late = harness.answering_late.load(.seq_cst);
    const late_finished = harness.late_finished.load(.seq_cst);
    // Every ticket finished once, and the server saw each as its finisher
    // left it.
    try std.testing.expectEqual(@as(u32, pair_calls), answering_finished + late_finished);
    try std.testing.expectEqual(@as(u32, pair_calls), answering_finished + answering_late);
    try std.testing.expectEqual(answering_finished, harness.answered);
    try std.testing.expectEqual(late_finished, harness.nothing);
    // The odd CALLs are the late thread's, by the wait and not by chance.
    try std.testing.expect(late_finished >= pair_calls / 2);
}
