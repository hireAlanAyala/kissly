//! Worker dispatch boundary fuzzer — drives WorkerDispatch through runs
//! given to a few worker processes, against a model of what each slot
//! holds, under rule H (`shm_layout.zig`). The processes finish
//! (`done = g`) with every kind of protocol-16 RESULT (none, named,
//! threw), with RESULTs that are not a worker's, and with what is no
//! RESULT of the run at all (another request id, a bad checksum, cut
//! short, another tag, nothing): each fails the run at once. They write
//! without handing anything over (nothing is read), hand the turn over
//! with QUERYs the server refuses up to and past the query limit, and
//! with turns that hold no QUERY of the run, or one with bytes left over
//! after its last parameter (the run is cut short, the query not run).
//! Time passes; runs past their deadline, and runs cut short, are
//! stopped (`cancel = g`); a stopped run's process hands over a QUERY
//! (it is waited on still), or finishes, with its RESULT, another's, or
//! nothing (the slot is the server's, and freed, nothing of it read);
//! one past its grace is to be killed, and nothing it stores after is
//! looked at; processes close, and are reaped by their supervisor, the
//! reap before the close or after it, with any of the rest between the
//! two (a process reaped and not yet closed stores nothing, and is still
//! sent runs: its channel is ready until its close is read).
//!
//! Verifies, after every event, that the slots are what the model says,
//! and:
//! - every run comes to exactly one end: its RESULT, its deadline, a
//!   query past the limit, or its process's close while it was out
//!   (I3);
//! - a process holds at most one run, and is idle exactly when it holds
//!   none (I7): a run the server ended keeps its process until the
//!   process settles, closes, or is killed;
//! - a stopped run's slot is cancelled and still its process's, nothing
//!   its process writes after the stop is read as the run's, and only
//!   its `done = g` or its process's reap frees it (I8);
//! - a run whose process closed is held, its slot given to no other run
//!   and nothing in it read, until that process is reaped: a close, or
//!   a kill asked, is not a death;
//! - the kill of a stopped run's process is asked for once (I9).
//!
//! Follows TigerBeetle's fuzz pattern: library called by fuzz_tests.zig.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const constants = @import("dte/constants.zig");
const wd_mod = @import("dte/worker_dispatch.zig");
const protocol = @import("dte/protocol.zig");
const shm_layout = @import("dte/shm_layout.zig");
const shm_process = @import("dte/shm_process.zig");
const process_fault = @import("dte/testing/process_fault.zig");
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;
const DummyStorage = @import("fuzz_lib.zig").DummyStorage;
const PRNG = @import("stdx").PRNG;

const slot_count = 8;
const WorkerDispatch = wd_mod.WorkerDispatchType(slot_count);
const Entry = WorkerDispatch.Entry;
const log = std.log.scoped(.fuzz);

/// The worker processes runs are given to: fewer than the slots, so
/// that a dispatch often finds no idle process.
const owners = [_]u64{ 0xF021, 0xF022, 0xF023, 0xF024, 0xF025 };
comptime {
    assert(owners.len < slot_count);
    // The QUERY past the most is the last a run can hand over.
    assert(shm_layout.exchanges_max == constants.worker_queries_max + 1);
}

const timeout_min_ticks = constants.worker_timeout_min_ms / constants.tick_ms;
const timeout_max_ticks = constants.worker_timeout_max_ticks;
const grace_ticks = constants.worker_stop_grace_ticks;

/// What the model knows of the run in one slot. A run whose answer
/// came is taken at once (`end_take`), so the model has no `completed`.
const Run = struct {
    state: State = .free,
    owner: u64 = 0,
    request_id: u64 = 0,
    dispatched_tick: u32 = 0,
    timeout_ticks: u32 = 0,
    stop_tick: u32 = 0,
    kill_asked: bool = false,
    /// Its process was reaped while the run was out (the entry's
    /// `owner_reaped`): its close, read later, frees the entry.
    reaped: bool = false,
    /// The run has come to its end: never twice (I3).
    ended: bool = false,
    queries: u8 = 0,
    /// Its assignment (rule H), and the ticket its process took it
    /// under: none for a process reaped before it was sent, which takes
    /// nothing.
    assignment: u64 = 0,
    ticket: shm_process.Ticket = .none,
    /// Its process stored `done = g`: it stores nothing more.
    finished: bool = false,
    /// Its process handed the turn over and waits (stopping: its turn is
    /// never answered, and it may still finish).
    waiting: bool = false,

    /// `gone`: its process closed, not reaped: the entry is held.
    const State = enum { free, in_flight, stopping, gone };
};

const Counters = struct {
    dispatches: u64 = 0,
    dispatches_no_process: u64 = 0,
    ends_none: u64 = 0,
    ends_named: u64 = 0,
    ends_threw: u64 = 0,
    ends_malformed: u64 = 0,
    ends_queries: u64 = 0,
    ends_query_malformed: u64 = 0,
    ends_query_over: u64 = 0,
    finished_then_closed: u64 = 0,
    ends_deadline: u64 = 0,
    ends_process: u64 = 0,
    held_reaped: u64 = 0,
    reaped_first: u64 = 0,
    sent_after_reap: u64 = 0,
    rejected: u64 = 0,
    refused_queries: u64 = 0,
    late_answers: u64 = 0,
    stops_settled_empty: u64 = 0,
    stops_settled_result: u64 = 0,
    stops_ignored: u64 = 0,
    stops_closed: u64 = 0,
    kills: u64 = 0,
};

/// Where an owner's process is, as its supervisor and the server see it:
/// `live` (it runs, and its connection is up), `closed` (its connection
/// closed, and it is not reaped: it may still run, and write into the
/// slot held for it), `reaped` (its supervisor reaped it, and the server
/// has not read its close: it writes nothing, and its channel is still
/// ready, so a run may still be sent to it). A close and a reap both
/// seen, in either order, make it `live` again: the id stands for a new
/// process from then on.
const Phase = enum { live, closed, reaped };

const Fuzz = struct {
    wd: *WorkerDispatch,
    models: [slot_count]Run = [_]Run{.{}} ** slot_count,
    phases: [owners.len]Phase = [_]Phase{.live} ** owners.len,
    /// Each process's side of the region.
    cores: [owners.len]shm_process.Core,
    counters: Counters = .{},
    prng: *PRNG,
    tick: u32 = 1,
    /// The last dispatch's entry: each dispatch's is later, so that no
    /// two runs out are of one dispatch.
    op_last: u64 = 0,
};

pub fn main(allocator: std.mem.Allocator, args: FuzzArgs) !void {
    _ = allocator;
    var prng = PRNG.from_seed(args.seed);
    const events_max = args.events_max orelse 10_000;

    var wd = WorkerDispatch.init_test();
    defer wd.deinit_test();
    // Half the seeds start a few assignments short of the last number
    // below the limit, so that the run there and the last take are run
    // through; the seed stops well before it would exhaust them
    // (`shm_layout.Assignments`).
    if (prng.boolean()) {
        const step = shm_layout.assignment_step;
        const left: u64 = 2 * @as(u64, events_max) + 64;
        wd.assignments_next.next = shm_layout.assignment_limit - step * left;
    }

    var fuzz: Fuzz = .{ .wd = &wd, .prng = &prng, .cores = undefined };
    for (&fuzz.cores, owners) |*core, owner| core.* = .init(&wd.region.?.slots, owner);

    for (0..events_max) |_| {
        fuzz.tick +%= 1;
        const action = prng.range_inclusive(u32, 0, 99);
        if (action < 18) {
            fuzz_dispatch(&fuzz);
        } else if (action < 32) {
            fuzz_answer(&fuzz);
        } else if (action < 37) {
            fuzz_answer_malformed(&fuzz);
        } else if (action < 48) {
            fuzz_not_an_answer(&fuzz);
        } else if (action < 54) {
            fuzz_refused_queries(&fuzz);
        } else if (action < 62) {
            fuzz_time_passes(&fuzz);
        } else if (action < 70) {
            fuzz_deadlines(&fuzz);
        } else if (action < 78) {
            fuzz_stopped_answer(&fuzz);
        } else if (action < 84) {
            fuzz_stops_overdue(&fuzz);
        } else if (action < 88) {
            fuzz_process_closes(&fuzz);
        } else if (action < 92) {
            fuzz_process_reaped(&fuzz);
        } else if (action < 96) {
            fuzz_query_over(&fuzz);
        } else {
            // Nothing written since, or only by a process that is gone:
            // nothing changes.
            fuzz_gone_writes(&fuzz);
            wd.poll_completions(&DummyStorage{}, fuzz.tick);
            assert(wd.take_completed() == null);
            assert(wd.take_cut_short() == null);
            assert(wd.take_settled() == null);
        }

        wd.invariants();
        model_check(&fuzz);
    }

    const c = &fuzz.counters;
    log.info("Worker dispatch fuzz: dispatches={d} (no process {d}) " ++
        "ends none={d} named={d} threw={d} malformed={d} queries={d} query malformed={d} " ++
        "query over={d} deadline={d} process={d} rejected={d} refused_queries={d} " ++
        "late={d} settled empty={d} result={d} ignored={d} closed={d} kills={d} " ++
        "held then reaped={d} reaped first={d} sent after the reap={d}", .{
        c.dispatches,           c.dispatches_no_process, c.ends_none,
        c.ends_named,           c.ends_threw,            c.ends_malformed,
        c.ends_queries,         c.ends_query_malformed,  c.ends_query_over,
        c.ends_deadline,        c.ends_process,          c.rejected,
        c.refused_queries,      c.late_answers,          c.stops_settled_empty,
        c.stops_settled_result, c.stops_ignored,         c.stops_closed,
        c.kills,                c.held_reaped,           c.reaped_first,
        c.sent_after_reap,
    });
    assert(c.dispatches > 0);
    assert(c.ends_none + c.ends_named + c.ends_threw > 0);
    assert(c.ends_malformed > 0);
    assert(c.ends_query_over > 0);
    assert(c.ends_deadline > 0);
    assert(c.rejected > 0);
    assert(c.held_reaped > 0);
    assert(c.reaped_first > 0);
    assert(c.sent_after_reap > 0);
}

// =========================================================================
// The model
// =========================================================================

/// The slots are what the model says, and each process holds at most
/// one run (I7).
fn model_check(fuzz: *const Fuzz) void {
    const wd = fuzz.wd;
    for (&wd.entries, &fuzz.models, 0..) |*entry, *run, index| {
        const header = &wd.region.?.slots[index].header;
        switch (run.state) {
            .free => {
                assert(entry.state == .free);
                assert(header.assignment == 0);
                continue;
            },
            .in_flight => {
                assert(entry.state == .in_flight);
                assert(!run.ended);
                assert(!run.finished);
                assert(!run.waiting);
                assert(header.assignment == run.assignment);
                assert(header.owner == run.owner);
                assert(entry.queries == run.queries);
                assert(!entry.kill_asked);
                // A run cut short is stopped in the poll that cut it.
                assert(entry.run_failure == .none);
            },
            .stopping => {
                assert(entry.state == .stopping);
                assert(run.ended);
                // I8: the slot is cancelled and still the process's, and
                // nothing it wrote since was read.
                assert(header.cancel == run.assignment);
                assert(header.assignment == run.assignment);
                assert(entry.result_len == 0);
                assert(entry.result_kind == .none);
                assert(entry.stop_tick == run.stop_tick);
                assert(entry.kill_asked == run.kill_asked);
                // One that settled is released in the poll that saw it.
                assert(!entry.settled);
            },
            .gone => {
                assert(entry.state == .gone);
                assert(run.ended);
                // Held: not reclaimed until the reap.
                assert(header.assignment == run.assignment);
                assert(!entry.owner_reaped);
            },
        }
        if (run.state == .in_flight or run.state == .stopping) {
            assert(entry.owner_reaped == run.reaped);
        }
        assert(entry.owner == run.owner);
        assert(entry.assignment == run.assignment);
        assert(entry.request_id == run.request_id);
        assert(entry.dispatched_tick == run.dispatched_tick);
        assert(entry.timeout_ticks == run.timeout_ticks);
    }
    for (owners, fuzz.phases) |owner, phase| {
        var held: u8 = 0;
        for (&fuzz.models) |*run| {
            if (run.state == .free or run.owner != owner) continue;
            held += 1;
            switch (phase) {
                // Closed: its run ended, and is held; reaped: nothing of
                // it is held yet (the close frees it), and what is out
                // was out at the reap or sent since.
                .closed => assert(run.state == .gone),
                .reaped => assert(run.state != .gone),
                .live => if (run.reaped) unreachable,
            }
        }
        assert(held <= 1);
        assert(wd.idle(owner) == (held == 0));
    }
}

/// The run in `slot` comes to its end, once (I3).
fn run_end(fuzz: *Fuzz, slot: u8) void {
    const run = &fuzz.models[slot];
    assert(run.state != .free);
    assert(!run.ended);
    run.ended = true;
}

/// A slot the model holds in `state`, picked at random, or null.
fn pick(fuzz: *Fuzz, state: Run.State) ?u8 {
    return pick_of(fuzz, state, null);
}

/// A slot the model holds in `state` whose process may write into it
/// now (`phase`: a process that is reaped writes nothing), picked at
/// random, or null.
fn pick_writer(fuzz: *Fuzz, state: Run.State, phase: Phase) ?u8 {
    return pick_of(fuzz, state, phase);
}

fn pick_of(fuzz: *Fuzz, state: Run.State, phase: ?Phase) ?u8 {
    var indices: [slot_count]u8 = undefined;
    var count: u8 = 0;
    for (&fuzz.models, 0..) |*run, index| {
        if (run.state != state) continue;
        if (phase) |wanted| {
            if (fuzz.phases[owner_index(run.owner)] != wanted) continue;
        }
        indices[count] = @intCast(index);
        count += 1;
    }
    if (count == 0) return null;
    return indices[fuzz.prng.range_inclusive(u8, 0, count - 1)];
}

/// The process finished the run in `slot` and its answer was read: the
/// run is `completed`, its slot reclaimed (`assignment = 0`), and the
/// server takes it (the only one completed). `end_release` frees the
/// entry.
fn end_take(fuzz: *Fuzz, slot: u8) *const Entry {
    const wd = fuzz.wd;
    const entry = &wd.entries[slot];
    assert(entry.state == .completed);
    assert(entry.answered_tick == fuzz.tick);
    assert(wd.region.?.slots[slot].header.assignment == 0);
    assert(wd.take_completed().? == entry);
    // A process whose answer waits to be taken is not idle (I7).
    assert(!wd.idle(fuzz.models[slot].owner));
    run_end(fuzz, slot);
    return entry;
}

fn end_release(fuzz: *Fuzz, slot: u8) void {
    fuzz.wd.release(&fuzz.wd.entries[slot]);
    fuzz.models[slot] = .{};
    assert(fuzz.wd.take_completed() == null);
}

// =========================================================================
// Actions
// =========================================================================

/// A dispatch is given to an idle process, in the first free slot.
fn fuzz_dispatch(fuzz: *Fuzz) void {
    const wd = fuzz.wd;
    var idle: [owners.len]u64 = undefined;
    var idle_count: u8 = 0;
    for (owners, fuzz.phases) |owner, phase| {
        if (!wd.idle(owner)) continue;
        // Its connection closed: not ready, given nothing. One reaped
        // and not yet closed is still ready.
        if (phase == .closed) continue;
        idle[idle_count] = owner;
        idle_count += 1;
    }
    if (idle_count == 0) {
        fuzz.counters.dispatches_no_process += 1;
        return;
    }
    const owner = idle[fuzz.prng.range_inclusive(u8, 0, idle_count - 1)];
    const slot = wd.acquire_slot() orelse return;
    for (fuzz.models[0..slot]) |*run| assert(run.state != .free);
    assert(fuzz.models[slot].state == .free);

    fuzz.op_last += fuzz.prng.range_inclusive(u64, 1, 1_000);
    const op = fuzz.op_last;
    const index = fuzz.prng.range_inclusive(u8, 0, constants.dispatches_per_handle_max - 1);
    // Each worker has its own timeout, anywhere in the range.
    const timeout_ticks = fuzz.prng.range_inclusive(u32, timeout_min_ticks, timeout_max_ticks);
    wd.dispatch(
        slot,
        "fuzz_worker",
        "fuzz_args",
        .{ .op = op, .index = index },
        owner,
        fuzz.tick,
        timeout_ticks,
    );
    if (fuzz.phases[owner_index(owner)] == .reaped) fuzz.counters.sent_after_reap += 1;
    fuzz.models[slot] = .{
        .state = .in_flight,
        .owner = owner,
        .assignment = wd.entries[slot].assignment,
        .request_id = wd.entries[slot].request_id,
        .dispatched_tick = fuzz.tick,
        .timeout_ticks = timeout_ticks,
    };
    if (fuzz.phases[owner_index(owner)] == .live) call_take(fuzz, slot);
    fuzz.counters.dispatches += 1;
}

/// The process the run in `slot` was given to takes its CALL.
fn call_take(fuzz: *Fuzz, slot: u8) void {
    const run = &fuzz.models[slot];
    assert(run.ticket == .none);
    var frame = shm_process.Frame.init(&process_buf);
    const call = core_of(fuzz, slot).take(&frame).call;
    assert(call.ticket.slot() == slot);
    assert(core_of(fuzz, slot).assignment_of(call.ticket) == run.assignment);
    assert(call.request_id == run.request_id);
    assert(std.mem.eql(u8, call.name, "fuzz_worker"));
    assert(std.mem.eql(u8, call.args, "fuzz_args"));
    run.ticket = call.ticket;
}

/// Random bytes of `len`, in a buffer of this function's.
fn data_random(fuzz: *Fuzz, len: usize) []const u8 {
    const Data = struct {
        var bytes: [constants.frame_max]u8 = undefined;
    };
    assert(len <= Data.bytes.len);
    fuzz.prng.fill(Data.bytes[0..len]);
    return Data.bytes[0..len];
}

/// A length in `min..max`, often at one end.
fn len_random(fuzz: *Fuzz, min: usize, max: usize) usize {
    assert(min <= max);
    return switch (fuzz.prng.range_inclusive(u8, 0, 3)) {
        0 => min,
        1 => max,
        else => fuzz.prng.range_inclusive(usize, min, max),
    };
}

fn named_random(fuzz: *Fuzz) protocol.WorkerResult {
    return .{ .named = .{
        .operation = fuzz.prng.range_inclusive(protocol.OperationValue, 1, 0xFFFF),
        .id = fuzz.prng.int(u128),
        .data = data_random(fuzz, len_random(fuzz, 2, constants.worker_result_max)),
    } };
}

/// A failure's place, any bytes of any length it may have.
fn place_random(fuzz: *Fuzz) []const u8 {
    const static = struct {
        var buf: [protocol.failure_place_max]u8 = undefined;
    };
    const place = static.buf[0..fuzz.prng.int_inclusive(usize, static.buf.len)];
    fuzz.prng.fill(place);
    return place;
}

/// A run's process answers with a RESULT that is a worker's: it named
/// nothing, it named one operation, or it failed, of any class.
fn fuzz_answer(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .in_flight, .live) orelse return;
    var payload: [protocol.worker_result_payload_max]u8 = undefined;
    const Kind = enum { none, named, failed };
    const result: protocol.WorkerResult = switch (fuzz.prng.enum_uniform(Kind)) {
        .none => .none,
        .named => named_random(fuzz),
        .failed => .{ .failed = .{
            .class = fuzz.prng.enum_uniform(protocol.FailureClass),
            .place = place_random(fuzz),
            .text = data_random(fuzz, len_random(fuzz, 0, protocol.failure_text_max)),
        } },
    };
    const payload_len = protocol.build_worker_result(&payload, result);
    finish_result(fuzz, slot, fuzz.models[slot].request_id, payload[0..payload_len]);
    fuzz.wd.poll_completions(&DummyStorage{}, fuzz.tick);

    const entry = end_take(fuzz, slot);
    switch (result) {
        .none => {
            // A worker names an action, or has failed.
            assert(entry.result_kind == .failed);
            assert(entry.run_failure == .failed);
            assert(entry.result_class.? == .threw);
            assert(std.mem.eql(u8, entry.result_data_slice(), protocol.worker_named_none_text));
            fuzz.counters.ends_none += 1;
        },
        .named => |named| {
            assert(entry.result_kind == .named);
            assert(entry.run_failure == .none);
            assert(entry.result_operation == named.operation);
            assert(entry.result_id == named.id);
            assert(std.mem.eql(u8, entry.result_data_slice(), named.data));
            fuzz.counters.ends_named += 1;
        },
        .failed => |failed| {
            assert(entry.result_kind == .failed);
            assert(entry.run_failure == .failed);
            assert(entry.result_class.? == failed.class);
            var said_buf: [protocol.failure_text_max]u8 = undefined;
            assert(std.mem.eql(u8, entry.result_data_slice(), failed.said(&said_buf)));
            fuzz.counters.ends_threw += 1;
        },
    }
    end_release(fuzz, slot);
}

/// A run's process answers with a RESULT that is not a worker's
/// (`protocol.parse_worker_result` refuses it): an answer came, and
/// the run has failed.
fn fuzz_answer_malformed(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .in_flight, .live) orelse return;
    const Buffer = struct {
        var bytes: [constants.frame_max - 9]u8 = undefined;
    };
    const buf = &Buffer.bytes;
    const Malformed = enum {
        empty,
        flag_handler,
        flag_unknown,
        success_short,
        none_with_bytes,
        named_id_short,
        named_data_short,
        named_data_over,
        threw_text_over,
    };
    const payload: []const u8 = switch (fuzz.prng.enum_uniform(Malformed)) {
        .empty => buf[0..0],
        // A handler's flags (a worker cannot give them), or no flag.
        .flag_handler, .flag_unknown => |malformed| payload: {
            buf[0] = if (malformed == .flag_handler)
                fuzz.prng.range_inclusive(u8, 2, 3)
            else
                fuzz.prng.range_inclusive(u8, 4, 0xFF);
            const len = len_random(fuzz, 0, 64);
            stdx.copy_disjoint(.exact, u8, buf[1..][0..len], data_random(fuzz, len));
            break :payload buf[0 .. 1 + len];
        },
        .success_short => payload: {
            buf[0] = 0;
            buf[1] = fuzz.prng.int(u8);
            break :payload buf[0..fuzz.prng.range_inclusive(usize, 1, 2)];
        },
        .none_with_bytes => payload: {
            @memset(buf[0..3], 0);
            const len = len_random(fuzz, 1, 64);
            stdx.copy_disjoint(.exact, u8, buf[3..][0..len], data_random(fuzz, len));
            break :payload buf[0 .. 3 + len];
        },
        .named_id_short, .named_data_short, .named_data_over => |malformed| payload: {
            buf[0] = 0;
            const operation = fuzz.prng.range_inclusive(protocol.OperationValue, 1, 0xFFFF);
            std.mem.writeInt(protocol.OperationValue, buf[1..3], operation, .big);
            // After the operation: the id (16 bytes) and the data.
            const len: usize = switch (malformed) {
                .named_id_short => fuzz.prng.range_inclusive(usize, 0, 15),
                .named_data_short => 16 + fuzz.prng.range_inclusive(usize, 0, 1),
                .named_data_over => 16 + len_random(
                    fuzz,
                    constants.worker_result_max + 1,
                    buf.len - 3 - 16,
                ),
                else => unreachable,
            };
            stdx.copy_disjoint(.exact, u8, buf[3..][0..len], data_random(fuzz, len));
            break :payload buf[0 .. 3 + len];
        },
        // A failure's text past the limit, after its class and an empty
        // place, its length as long as it is or as long as it may be.
        .threw_text_over => payload: {
            buf[0] = 1;
            buf[1] = @intFromEnum(fuzz.prng.enum_uniform(protocol.FailureClass));
            const head = 2 + 2 + 2;
            const len = len_random(fuzz, protocol.failure_text_max + 1, buf.len - head);
            std.mem.writeInt(u16, buf[2..4], 0, .big);
            const said = if (fuzz.prng.boolean()) len else protocol.failure_text_max;
            std.mem.writeInt(u16, buf[4..6], std.math.lossyCast(u16, said), .big);
            stdx.copy_disjoint(.exact, u8, buf[head..][0..len], data_random(fuzz, len));
            break :payload buf[0 .. head + len];
        },
    };
    assert(protocol.parse_worker_result(payload) == null);
    finish_result(fuzz, slot, fuzz.models[slot].request_id, payload);
    fuzz.wd.poll_completions(&DummyStorage{}, fuzz.tick);

    const entry = end_take(fuzz, slot);
    assert(entry.run_failure == .answer_malformed);
    assert(entry.result_len == 0);
    fuzz.counters.ends_malformed += 1;
    end_release(fuzz, slot);
}

/// A run's process stores what is no answer of its run. Bytes alone,
/// nothing handed over: nothing is read, and the run is still out. A
/// finish with no RESULT of the run (`done = g`: another request id, its
/// own written over, cut short, another tag, nothing): the run fails at
/// once, its answer malformed. A turn with no QUERY of the run (`turn =
/// g + k`: another request id, its own written over, another tag, a QUERY that
/// does not parse): not answered, and the run is cut short, stopped as
/// at a deadline.
fn fuzz_not_an_answer(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .in_flight, .live) orelse return;
    const wd = fuzz.wd;
    const request_id = fuzz.models[slot].request_id;
    var none: [3]u8 = undefined;
    const none_len = protocol.build_worker_result(&none, .none);
    const NotAnAnswer = enum {
        request_id_other,
        request_id_spoilt,
        frame_short,
        tag_other,
        nothing,
    };
    const How = enum { unhanded, finished, turn };
    const how = fuzz.prng.enum_uniform(How);
    const not_an_answer = fuzz.prng.enum_uniform(NotAnAnswer);
    const pair = &wd.region.?.slots[slot];
    // The bytes of a frame that is not this run's, or whose request id
    // the process then writes over.
    const frame: []const u8 = frame: switch (not_an_answer) {
        .request_id_other => {
            const other = request_id +% fuzz.prng.range_inclusive(u64, 1, 1_000_000);
            break :frame frame_build(result_tag, other, none[0..none_len]);
        },
        .request_id_spoilt, .tag_other => {
            const tag: u8 = if (not_an_answer == .tag_other) tag: {
                const tags = [_]protocol.CallTag{ .call, .query_result, .ready };
                break :tag @intFromEnum(tags[fuzz.prng.index(&tags)]);
            } else if (how == .turn) query_tag else result_tag;
            break :frame frame_build(tag, request_id, none[0..none_len]);
        },
        .frame_short => {
            // Too short to be one: of a RESULT, the tag and part of the
            // request id; of a QUERY, its tag and request id alone, or
            // with an unknown mode.
            const short = process_buf[0..15];
            @memset(short, 0);
            if (how == .turn) {
                short[0] = query_tag;
                std.mem.writeInt(u64, short[1..9], request_id, .big);
                short[13] = 0xFF; // an unknown mode, after query_id and sql_len 0.
                break :frame short[0..if (fuzz.prng.boolean()) 9 else 15];
            }
            short[0] = result_tag;
            break :frame short[0..fuzz.prng.range_inclusive(usize, 1, 8)];
        },
        .nothing => &.{},
    };
    const run = &fuzz.models[slot];
    const core = core_of(fuzz, slot);
    // A frame of this run goes through the core, and its request id is
    // spoilt after. One that is not is stored past the core, which looks
    // at some of it itself: the refusal here is the server's.
    switch (how) {
        .unhanded => frame_plant(pair, frame),
        .finished => {
            switch (not_an_answer) {
                .request_id_spoilt, .nothing => {
                    const finished = core.finish(run.ticket, frame);
                    assert(finished == .ok);
                },
                .request_id_other, .frame_short, .tag_other => {
                    process_fault.answer(core, run.ticket, frame);
                },
            }
            run.finished = true;
        },
        .turn => switch (not_an_answer) {
            .request_id_spoilt => {
                const stood = core.query(run.ticket, frame);
                assert(stood == .ok);
            },
            .request_id_other, .frame_short, .tag_other, .nothing => {
                process_fault.query(core, run.ticket, frame);
            },
        },
    }
    if (not_an_answer == .request_id_spoilt) {
        const at = fuzz.prng.range_inclusive(usize, 1, 8);
        pair.response[at] ^= fuzz.prng.range_inclusive(u8, 1, 255);
    }
    const reply = pair.header.reply;
    wd.poll_completions(&DummyStorage{}, fuzz.tick);
    // Nothing is answered.
    assert(pair.header.reply == reply);
    switch (how) {
        .unhanded => {
            assert(wd.entries[slot].state == .in_flight);
            assert(wd.take_completed() == null);
            assert(wd.take_cut_short() == null);
            fuzz.counters.rejected += 1;
        },
        .finished => {
            const entry = end_take(fuzz, slot);
            assert(entry.run_failure == .answer_malformed);
            assert(entry.result_len == 0);
            fuzz.counters.ends_malformed += 1;
            end_release(fuzz, slot);
        },
        .turn => {
            turn_cuts_short(fuzz, slot);
            fuzz.counters.ends_query_malformed += 1;
        },
    }
}

/// The turn the process of the run in `slot` handed over, just polled,
/// held no QUERY: the run is cut short, and stopped as at a deadline.
fn turn_cuts_short(fuzz: *Fuzz, slot: u8) void {
    const wd = fuzz.wd;
    const run = &fuzz.models[slot];
    const entry = &wd.entries[slot];
    assert(entry.state == .in_flight);
    assert(entry.run_failure == .query_malformed);
    assert(entry.answered_tick == fuzz.tick);
    assert(entry.queries == run.queries);
    assert(wd.take_completed() == null);
    assert(wd.take_cut_short().? == entry);
    run_end(fuzz, slot);
    wd.stop(entry, fuzz.tick, grace_ticks);
    run.state = .stopping;
    run.stop_tick = fuzz.tick;
    // It handed the turn over: it waits, and finds the stop.
    run.waiting = true;
}

/// A value of any type a parameter may be.
fn value_random(fuzz: *Fuzz) protocol.Value {
    return switch (fuzz.prng.enum_uniform(protocol.TypeTag)) {
        .integer => .{ .integer = @bitCast(fuzz.prng.int(u64)) },
        .float => .{ .float = @bitCast(fuzz.prng.int(u64)) },
        .text => .{ .text = data_random(fuzz, len_random(fuzz, 0, 64)) },
        .blob => .{ .blob = data_random(fuzz, len_random(fuzz, 0, 64)) },
        .null => .null,
    };
}

/// A QUERY the server would run, of any mode and any parameters, with
/// bytes left over after the last: any bytes, or one more parameter
/// whole. A frame is exactly as long as its fields say: it is not
/// answered, the database is never asked (`DummyStorage` stops the
/// fuzzer if it is), and the run is cut short.
fn fuzz_query_over(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .in_flight, .live) orelse return;
    const wd = fuzz.wd;
    const run = &fuzz.models[slot];
    const params_max = 8;
    var payload: [128 + (params_max + 1) * (1 + 2 + 64)]u8 = undefined;
    const sql = "SELECT 1";
    const params_count = fuzz.prng.range_inclusive(u8, 0, params_max);
    std.mem.writeInt(u16, payload[0..2], fuzz.prng.int(u16), .big); // query_id.
    std.mem.writeInt(u16, payload[2..4], sql.len, .big);
    stdx.copy_disjoint(.exact, u8, payload[4..][0..sql.len], sql);
    payload[4 + sql.len] = @intFromEnum(fuzz.prng.enum_uniform(protocol.WorkerQueryMode));
    payload[5 + sql.len] = params_count;
    var len: usize = 6 + sql.len;
    for (0..params_count) |_| len = protocol.write_value(&payload, len, value_random(fuzz)).?;
    // Without what is left over it is a QUERY.
    assert(protocol.parse_query_payload(payload[0..len]) != null);

    const len_exact = len;
    if (fuzz.prng.boolean()) {
        len = protocol.write_value(&payload, len, value_random(fuzz)).?;
    } else {
        const over = len_random(fuzz, 1, 64);
        stdx.copy_disjoint(.exact, u8, payload[len..][0..over], data_random(fuzz, over));
        len += over;
    }
    assert(len > len_exact);

    const pair = &wd.region.?.slots[slot];
    const reply = pair.header.reply;
    const frame = frame_build(query_tag, run.request_id, payload[0..len]);
    const stood = core_of(fuzz, slot).query(run.ticket, frame);
    assert(stood == .ok);
    wd.poll_completions(&DummyStorage{}, fuzz.tick);
    // Not answered: neither rows, nor why there are none.
    assert(pair.header.reply == reply);
    turn_cuts_short(fuzz, slot);
    fuzz.counters.ends_query_over += 1;
}

/// QUERYs that parse, whose SQL is empty or longer than
/// `protocol.sql_max`: one, or a run of them past the query limit.
fn fuzz_refused_queries(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .in_flight, .live) orelse return;
    const count: u32 = if (fuzz.prng.range_inclusive(u8, 0, 7) == 0)
        constants.worker_queries_max + 1
    else
        1;
    for (0..count) |_| {
        if (fuzz.models[slot].state != .in_flight) break;
        refused_query(fuzz, slot);
    }
}

/// A QUERY answered as a failed query (no row set), the database never
/// asked (`DummyStorage` stops the fuzzer if it is). One past the query
/// limit is answered so too, and cuts the run short: the server ends it,
/// failed, and stops it as at a deadline (`run_stop` in
/// `server_workers.zig`). Its process is still in the run's function,
/// so it is not idle and its slot is not freed (I7, I8).
fn refused_query(fuzz: *Fuzz, slot: u8) void {
    const wd = fuzz.wd;
    assert(fuzz.models[slot].state == .in_flight);
    const sql_len: u16 = if (fuzz.prng.boolean())
        0
    else
        fuzz.prng.range_inclusive(u16, protocol.sql_max + 1, std.math.maxInt(u16));
    const Payload = struct {
        var bytes: [6 + std.math.maxInt(u16)]u8 = undefined;
    };
    const payload = Payload.bytes[0 .. 6 + @as(usize, sql_len)];
    std.mem.writeInt(u16, payload[0..2], fuzz.prng.int(u16), .big); // query_id.
    std.mem.writeInt(u16, payload[2..4], sql_len, .big);
    @memset(payload[4..][0..sql_len], ' ');
    payload[4 + @as(usize, sql_len)] = fuzz.prng.range_inclusive(u8, 0, 3); // mode.
    payload[5 + @as(usize, sql_len)] = 0; // param_count.
    const run = &fuzz.models[slot];
    const pair = &wd.region.?.slots[slot];
    const k: u64 = @as(u64, run.queries) + 1;
    const core = core_of(fuzz, slot);
    const stood = core.query(run.ticket, frame_build(query_tag, run.request_id, payload));
    assert(stood == .ok);

    const over_limit = run.queries == constants.worker_queries_max;
    wd.poll_completions(&DummyStorage{}, fuzz.tick);
    // Answered either way, on its turn: [tag][request_id][query_id] and
    // why there are no rows, under reply = g + k.
    assert(pair.header.reply == shm_layout.exchange(run.assignment, k));
    // Its process takes the answer.
    var frame = shm_process.Frame.init(&process_buf);
    const answered = core.reply(run.ticket, &frame).answer;
    const failed = protocol.parse_query_answer(answered[11..]).?.failed;
    if (over_limit) assert(failed.fault == .limit);
    assert(failed.text.len > 0);
    assert(answered[0] == @intFromEnum(protocol.CallTag.query_result));
    run.queries += 1;
    if (over_limit) {
        const entry = &wd.entries[slot];
        assert(entry.state == .in_flight);
        assert(entry.run_failure == .queries_too_many);
        assert(entry.result_len == 0);
        assert(entry.answered_tick == fuzz.tick);
        // Never completed: nothing of it is an answer.
        assert(wd.take_completed() == null);
        assert(wd.take_cut_short().? == entry);
        assert(!wd.idle(fuzz.models[slot].owner));
        run_end(fuzz, slot);
        wd.stop(entry, fuzz.tick, grace_ticks);
        assert(wd.take_cut_short() == null);
        assert(pair.header.cancel == run.assignment);
        fuzz.models[slot].state = .stopping;
        fuzz.models[slot].stop_tick = fuzz.tick;
        fuzz.counters.ends_queries += 1;
    } else {
        assert(wd.entries[slot].state == .in_flight);
        fuzz.counters.refused_queries += 1;
    }
}

/// Time passes: a little, or to one tick either side of a run's
/// deadline or of a stopped run's grace. Never back.
fn fuzz_time_passes(fuzz: *Fuzz) void {
    const prng = fuzz.prng;
    var target = fuzz.tick +% prng.range_inclusive(u32, 0, timeout_min_ticks);
    if (prng.boolean()) {
        if (pick(fuzz, .in_flight)) |slot| {
            const run = &fuzz.models[slot];
            target = run.dispatched_tick +% run.timeout_ticks;
        }
    } else if (prng.boolean()) {
        if (pick(fuzz, .stopping)) |slot| {
            target = fuzz.models[slot].stop_tick +% grace_ticks;
        }
    }
    target -%= prng.range_inclusive(u32, 0, 1);
    if (target -% fuzz.tick < std.math.maxInt(u32) / 2) fuzz.tick = target;
}

/// Each run past its own deadline, in slot order, ends unanswered and
/// is stopped (`cancel = g`): its process has the grace to finish with
/// its slot.
fn fuzz_deadlines(fuzz: *Fuzz) void {
    const wd = fuzz.wd;
    for (0..slot_count + 1) |_| {
        var expected: ?u8 = null;
        for (&fuzz.models, 0..) |*run, index| {
            if (run.state != .in_flight) continue;
            if (fuzz.tick -% run.dispatched_tick >= run.timeout_ticks) {
                expected = @intCast(index);
                break;
            }
        }
        const expired = wd.expire_past_deadline(fuzz.tick) orelse {
            assert(expected == null);
            return;
        };
        const slot = wd.entry_index(expired);
        assert(slot == expected.?);
        assert(expired.state == .in_flight);
        run_end(fuzz, slot);
        wd.stop(expired, fuzz.tick, grace_ticks);
        fuzz.models[slot].state = .stopping;
        fuzz.models[slot].stop_tick = fuzz.tick;
        fuzz.counters.ends_deadline += 1;
    } else unreachable;
}

/// A stopped run's process stores. A finish (`done = g`): with its
/// RESULT (one it wrote before it saw the stop), another's, or nothing
/// (it saw the stop): the slot is the server's again, the entry freed,
/// and nothing of the RESULT read (I8). A QUERY handed over (`turn`, one
/// it began before it saw the stop), or bytes alone: it is waited on
/// still, as it may still be in the run's function. After its kill is
/// asked nothing it stores is looked at: its close (and reap) frees the
/// slot.
fn fuzz_stopped_answer(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .stopping, .live) orelse return;
    const run = &fuzz.models[slot];
    if (run.finished) return; // It stores nothing more.
    const wd = fuzz.wd;
    const pair = &wd.region.?.slots[slot];
    const request_id = run.request_id;
    const Write = enum { empty, result, result_other, query, bytes };
    var write = fuzz.prng.enum_uniform(Write);
    // A process that waits on its QUERY, or has handed over the last it
    // may, hands no other over.
    const queries_spent = run.queries == shm_layout.exchanges_max;
    if ((run.waiting or queries_spent) and write == .query) write = .empty;
    var payload: [protocol.worker_result_payload_max]u8 = undefined;
    switch (write) {
        .empty => {
            const finished = core_of(fuzz, slot).finish(run.ticket, &.{});
            assert(finished == .ok);
            run.finished = true;
        },
        .result, .result_other => {
            const payload_len = protocol.build_worker_result(&payload, named_random(fuzz));
            const id = if (write == .result)
                request_id
            else
                request_id +% fuzz.prng.range_inclusive(u64, 1, 1_000_000);
            finish_result(fuzz, slot, id, payload[0..payload_len]);
        },
        .query => {
            // A QUERY: [query_id][sql_len][sql][mode][param_count]. The
            // core looked at `cancel` before the stop and stores after it:
            // here the two are one step, so it is stored past the core's
            // look.
            const sql = "SELECT 1";
            std.mem.writeInt(u16, payload[0..2], 0, .big);
            std.mem.writeInt(u16, payload[2..4], sql.len, .big);
            stdx.copy_disjoint(.exact, u8, payload[4..][0..sql.len], sql);
            payload[4 + sql.len] = 0;
            payload[5 + sql.len] = 0;
            const frame = frame_build(query_tag, request_id, payload[0 .. 6 + sql.len]);
            process_fault.query(core_of(fuzz, slot), run.ticket, frame);
            run.waiting = true;
        },
        .bytes => {
            const payload_len = protocol.build_worker_result(&payload, .none);
            frame_plant(pair, frame_build(result_tag, request_id, payload[0..payload_len]));
        },
    }
    const reply = pair.header.reply;
    wd.poll_completions(&DummyStorage{}, fuzz.tick);
    const entry = &wd.entries[slot];
    // Nothing is answered, and nothing is an answer to take.
    assert(pair.header.reply == reply);
    assert(wd.take_completed() == null);
    assert(entry.state == .stopping);
    assert(entry.result_len == 0);
    assert(entry.result_kind == .none);
    const finished = write == .empty or write == .result or write == .result_other;
    if (!finished or run.kill_asked) {
        assert(!entry.settled);
        assert(wd.take_settled() == null);
        if (run.kill_asked) {
            fuzz.counters.stops_ignored += 1;
        } else {
            fuzz.counters.late_answers += 1;
        }
        return;
    }
    assert(entry.settled);
    assert(pair.header.assignment == 0);
    assert(wd.take_settled().? == entry);
    // Not idle until it is released: one run per process (I7).
    const owner = run.owner;
    assert(!wd.idle(owner));
    wd.release(entry);
    assert(wd.take_settled() == null);
    assert(wd.idle(owner));
    fuzz.models[slot] = .{};
    switch (write) {
        .empty => fuzz.counters.stops_settled_empty += 1,
        .result, .result_other => fuzz.counters.stops_settled_result += 1,
        .query, .bytes => unreachable,
    }
}

/// Each stopped run past its grace whose process the server has not
/// yet been asked to kill, in slot order: asked for once (I9). The run
/// keeps its slot until the process's connection closes.
fn fuzz_stops_overdue(fuzz: *Fuzz) void {
    const wd = fuzz.wd;
    for (0..slot_count + 1) |_| {
        var expected: ?u8 = null;
        for (&fuzz.models, 0..) |*run, index| {
            if (run.state != .stopping or run.kill_asked) continue;
            if (fuzz.tick -% run.stop_tick >= grace_ticks) {
                expected = @intCast(index);
                break;
            }
        }
        const overdue = wd.stop_overdue(fuzz.tick) orelse {
            assert(expected == null);
            return;
        };
        const slot = wd.entry_index(overdue);
        assert(slot == expected.?);
        assert(overdue.state == .stopping);
        assert(overdue.kill_asked);
        fuzz.models[slot].kill_asked = true;
        fuzz.counters.kills += 1;
    } else unreachable;
}

/// A worker process's connection closes (it ended, or was killed): the
/// run out to it ends now, unanswered; a run of its being stopped had
/// ended already. Its entry is held until the process is reaped: freed
/// now if it was reaped while the run was out (`owner_reaped`), and
/// otherwise at the reap. A process reaped before its close was read
/// may have been sent a run since: the server frees that at the close
/// (`Processes.sidecar_reaped_closed`, `process_reaped` again).
fn fuzz_process_closes(fuzz: *Fuzz) void {
    const wd = fuzz.wd;
    const owner = owners[fuzz.prng.index(&owners)];
    const phase = &fuzz.phases[owner_index(owner)];
    if (phase.* == .closed) return; // Closed once.
    var expected: ?u8 = null;
    for (&fuzz.models, 0..) |*run, index| {
        if (run.owner != owner) continue;
        if (run.state != .in_flight and run.state != .stopping) continue;
        assert(expected == null); // I7.
        expected = @intCast(index);
    }
    if (wd.entry_of(owner)) |entry| {
        const slot = wd.entry_index(entry);
        assert(slot == expected.?);
        switch (fuzz.models[slot].state) {
            .free, .gone => unreachable,
            .in_flight => {
                run_end(fuzz, slot);
                fuzz.counters.ends_process += 1;
            },
            .stopping => fuzz.counters.stops_closed += 1,
        }
        wd.end_lost(entry);
        if (fuzz.models[slot].reaped or fuzz.models[slot].finished) {
            // Reaped, or finished with its slot before it went (`done =
            // g`, after its kill was asked): it stores nothing more, and
            // the slot is the server's now.
            assert(wd.entries[slot].state == .free);
            if (fuzz.models[slot].finished) fuzz.counters.finished_then_closed += 1;
            if (!fuzz.models[slot].finished) assert(phase.* == .reaped);
            fuzz.models[slot] = .{};
        } else {
            // Held: the process may still run.
            assert(wd.entries[slot].state == .gone);
            fuzz.models[slot].state = .gone;
            fuzz.models[slot].kill_asked = false;
            assert(!wd.idle(owner));
            assert(wd.acquire_slot() != slot);
        }
    } else {
        assert(expected == null);
    }
    switch (phase.*) {
        .live => phase.* = .closed,
        .reaped => {
            // Reaped first: what it was given since is freed now.
            const held = for (&fuzz.models, 0..) |*run, index| {
                if (run.state == .gone and run.owner == owner) break @as(?u8, @intCast(index));
            } else null;
            wd.process_reaped(owner);
            if (held) |index| {
                assert(wd.entries[index].state == .free);
                fuzz.models[index] = .{};
            }
            assert(wd.idle(owner));
            phase.* = .live;
            process_new(fuzz, owner);
        },
        .closed => unreachable,
    }
}

/// A process that closed and is not reaped still runs, and finishes its
/// run with its RESULT in the slot held for it: nothing of it is read,
/// and the slot stays held until the reap.
fn fuzz_gone_writes(fuzz: *Fuzz) void {
    const slot = pick_writer(fuzz, .gone, .closed) orelse return;
    if (fuzz.models[slot].finished) return;
    var payload: [protocol.worker_result_payload_max]u8 = undefined;
    const payload_len = protocol.build_worker_result(&payload, named_random(fuzz));
    finish_result(fuzz, slot, fuzz.models[slot].request_id, payload[0..payload_len]);
}

/// A worker process is reaped by its supervisor: its run's entry held
/// since its close is freed; one whose run the server has not ended yet
/// (its close not read) is marked, and stays so across whatever comes
/// next (polls, its deadline, its stop, its kill asked) until the close
/// frees it.
fn fuzz_process_reaped(fuzz: *Fuzz) void {
    const wd = fuzz.wd;
    const owner = owners[fuzz.prng.index(&owners)];
    const phase = &fuzz.phases[owner_index(owner)];
    if (phase.* == .reaped) return; // Reaped once.
    const slot: ?u8 = for (&fuzz.models, 0..) |*run, index| {
        if (run.state != .free and run.owner == owner) break @intCast(index);
    } else null;
    wd.process_reaped(owner);
    if (slot) |index| switch (fuzz.models[index].state) {
        .free => unreachable,
        .gone => {
            assert(phase.* == .closed);
            assert(wd.entries[index].state == .free);
            fuzz.models[index] = .{};
            fuzz.counters.held_reaped += 1;
        },
        .in_flight, .stopping => {
            assert(phase.* == .live);
            fuzz.models[index].reaped = true;
            assert(wd.entries[index].owner_reaped);
            fuzz.counters.reaped_first += 1;
        },
    };
    phase.* = switch (phase.*) {
        .live => .reaped,
        .closed => .live,
        .reaped => unreachable,
    };
    if (phase.* == .live) {
        assert(wd.idle(owner));
        process_new(fuzz, owner);
    }
}

/// The id stands for a new process: it knows nothing of the last one's
/// CALLs.
fn process_new(fuzz: *Fuzz, owner: u64) void {
    fuzz.cores[owner_index(owner)] = .init(&fuzz.wd.region.?.slots, owner);
}

fn owner_index(owner: u64) usize {
    for (owners, 0..) |each, index| {
        if (each == owner) return index;
    }
    unreachable;
}

// =========================================================================
// What a worker process writes
// =========================================================================

const result_tag = @intFromEnum(protocol.CallTag.result);
const query_tag = @intFromEnum(protocol.CallTag.query);

/// The processes' own memory, one frame at a time: a CALL or an answer
/// being read, or a frame being built.
var process_buf: [constants.frame_max]u8 = undefined;

/// The core of the process that has the run in `slot`.
fn core_of(fuzz: *Fuzz, slot: u8) *shm_process.Core {
    assert(slot < slot_count);
    return &fuzz.cores[owner_index(fuzz.models[slot].owner)];
}

/// The process finishes the run in `slot` with a RESULT for
/// `request_id`, `[tag][request_id u64 BE][payload]`. Once. The core
/// refuses another request's: that is stored past it, for the server.
fn finish_result(fuzz: *Fuzz, slot: u8, request_id: u64, payload: []const u8) void {
    const run = &fuzz.models[slot];
    assert(!run.finished);
    const core = core_of(fuzz, slot);
    const frame = frame_build(result_tag, request_id, payload);
    if (request_id == run.request_id) {
        const finished = core.finish(run.ticket, frame);
        assert(finished == .ok);
    } else {
        process_fault.answer(core, run.ticket, frame);
    }
    run.finished = true;
}

/// `[tag][request_id u64 BE][payload]` in the process's own memory.
fn frame_build(tag: u8, request_id: u64, payload: []const u8) []const u8 {
    return process_buf[0..shm_process.frame_write(&process_buf, tag, request_id, payload)];
}

/// What a process stopped between two stores leaves in the slot: a
/// frame's bytes and length, and neither `turn` nor `done`. The core
/// makes its stores in one call, so they are planted here.
fn frame_plant(pair: *WorkerDispatch.SlotPair, frame: []const u8) void {
    const len: u32 = @intCast(frame.len);
    stdx.copy_disjoint(.exact, u8, pair.response[0..len], frame);
    pair.header.response_len = len;
}
