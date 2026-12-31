//! What `src/scripts/handoff_checks.sh disasm` compiles for aarch64 and
//! reads back: rule H's words are atomics, loaded and stored sequentially
//! consistent on both sides (`shm_layout.zig`), and on aarch64 that is
//! `ldar` for every load and `stlr` for every store, with no fence. The
//! check counts them exactly, per function: a load or store of a word
//! that is dropped, added, or made weaker (a monotonic load is `ldr`)
//! changes a count and fails it. Not part of any binary: its exports are
//! the process side of both regions (the core, `shm_process.zig`, which
//! every sidecar's process runs) and the server side of each
//! (`shm_bus.zig`, `worker_dispatch.zig`), so that each keeps a symbol of
//! its own.

const shm_process = @import("dte/shm_process.zig");
const ShmBus = @import("dte/shm_bus.zig").SharedMemoryBusType(.{ .slot_count = 4 });
const Core = shm_process.Core;
const Frame = shm_process.Frame;

/// The lowering itself: a sequentially consistent load and store of a
/// u64, alone.
export fn probe_load(word: *const u64) u64 {
    return @atomicLoad(u64, word, .seq_cst);
}

export fn probe_store(word: *u64, value: u64) void {
    @atomicStore(u64, word, value, .seq_cst);
}

/// The process side, the core (`shm_process.zig`). Beside rule H's
/// words it has three of its own, in its own memory, which are counted
/// with them: `taking` (one thread in a take: stored released as it
/// leaves) and each slot's `ticket` and `held` (the ticket that is good
/// and the assignment it is good for: `ticket` loaded acquired by every
/// call that is given one, both stored released as a take hands its CALL
/// out and as a finish begins its last store).
///
/// The take: per slot `assignment`, `owner`, `assignment` again, and
/// `held` where the slot is another process's; a slot that is this
/// process's is claimed out of line (`slot_claim`: `cancel`, and its
/// refusals finish through `publish`). The finish: `ticket`, `cancel`
/// (only while a QUERY stands), then `publish`: `assignment`, `owner`,
/// `done`, and the stores of `ticket`, `held` and `done`.
export fn process_take(core: *Core, frame: *Frame) u8 {
    return @intFromEnum(core.take(frame));
}

export fn process_finish(core: *Core, ticket: u64, answer: [*]const u8, len: u32) u8 {
    return @intFromEnum(core.finish(@enumFromInt(ticket), answer[0..len]));
}

/// Whether a CALL was given up: `ticket`, `held`, `ticket` again, then
/// `cancel`.
export fn process_stopped(core: *Core, ticket: u64) u8 {
    return @intFromEnum(core.stopped(@enumFromInt(ticket)));
}

/// The server side: the publish (`owner`, then `assignment`), one
/// slot's look (`done`, and the reclaim's store), the give-up (`cancel`,
/// or the reclaim of a slot whose process ended).
export fn server_publish(bus: *ShmBus, index: u8, len: u32, owner: u64) void {
    bus.finalize_slot_send(index, len, owner);
}

export fn server_check(bus: *ShmBus, index: u8) void {
    bus.check_response(index);
}

export fn server_release(bus: *ShmBus, index: u8) void {
    bus.release(index);
}

/// The worker region's process side, beside the take and finish above
/// (which it shares). A query: `held`, `cancel`, then `publish`:
/// `assignment`, `owner`, and the store of `turn`. A look for its reply:
/// `held`, `cancel`, then `reply`.
export fn process_worker_query(core: *Core, ticket: u64, query: [*]const u8, len: u32) u8 {
    return @intFromEnum(core.query(@enumFromInt(ticket), query[0..len]));
}

export fn process_worker_reply(core: *Core, ticket: u64, into: *Frame) u8 {
    return @intFromEnum(core.reply(@enumFromInt(ticket), into));
}

/// The worker region's server side: the publish (`owner`, then
/// `assignment`), the stop (`cancel`, one store), and the poll of one
/// region (each slot's `done`, then its `turn`; the reclaim's store of
/// `assignment`, and a query's `reply`).
const Workers = @import("dte/worker_dispatch.zig").WorkerDispatchType(4);

/// A storage whose every query fails: the poll's code, not the database.
const ProbeStorage = struct {
    pub const QueryMode = enum { query, query_all };
    raw_fault: @import("dte/protocol.zig").SqlFault = .sql,

    pub fn raw_error(_: anytype) []const u8 {
        return "the test storage refused it";
    }

    pub fn query_raw_worker(
        _: *const ProbeStorage,
        _: []const u8,
        _: []const u8,
        _: u8,
        _: QueryMode,
        _: []u8,
    ) ?[]const u8 {
        return null;
    }
};

export fn server_worker_dispatch(workers: *Workers, index: u8, owner: u64) void {
    workers.dispatch(index, "w", "", .{ .op = 1, .index = 0 }, owner, 0, 1000);
}

export fn server_worker_stop(workers: *Workers, index: u8) void {
    workers.stop(&workers.entries[index], 0, 1);
}

export fn server_worker_poll(workers: *Workers) void {
    workers.poll_completions(&ProbeStorage{}, 0);
}
