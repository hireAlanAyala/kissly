//! The core: the process side of the shared-memory protocol, written
//! once. It is the only code of a sidecar process that touches the memory
//! shared with the server. The server's side is `shm_bus.zig` (requests)
//! and `worker_dispatch.zig` (workers).
//!
//! **What a process is given.** A process asks for a CALL (`take`) and
//! gets a copy of it in its own memory, with a ticket. It builds its
//! answer in its own memory and hands it back with the ticket (`finish`).
//! A worker's run asks the database the same way (`query`, `reply`). The
//! process is never given an address in the shared memory: a handler
//! that was given up on, and goes on writing, writes its own buffer and
//! holds a dead ticket, which reaches nothing
//! (`docs/plans/adapter-kit.md`, "A known hole").
//!
//! **A ticket** names one assignment of one slot. It is good from the
//! take that made it to the finish that ends it, once. What the core
//! knows of each slot it keeps in its own memory (`Holder`), and every
//! call but `take` begins by comparing the ticket with it: a ticket that
//! is finished, invented or another's is refused before anything of the
//! slot is loaded.
//!
//! **Which call may follow which** is the table in
//! `docs/internal/sidecar-protocol.md` ("The core's calls"); every wrong
//! order has a status of its own, and none stores anything.
//!
//! Every sidecar process uses this and writes no header word itself: the
//! TypeScript SDK's, as a library linked into its native addon
//! (`sidecar_core.zig`, called by `packages/ts/native/shm.c`), the
//! benchmark's (`zig_sidecar.zig`), the simulator's
//! (`sim_sidecar_harness.zig`), and the fuzzers and tests that answer for
//! one. So a change to the protocol's process side is one change, here.
//! What a test
//! stores that no core would (a length past the area, another
//! request's id) is written by `testing/process_fault.zig`, named as a
//! fault.
//!
//! Both regions follow rule H, the hand-off (`shm_layout.zig`): a
//! process holds a slot from the assignment it takes to the `done` it
//! stores, reads only its own copy of the CALL (and of a QUERY_RESULT),
//! and stores nothing and reads nothing of the slot after `done`.
//!
//! **What it checks of the shared words stops the process in every
//! build.** A word of a slot can be written by another process. Each
//! check of one is an `if` that ends in `@panic` with its own line, never
//! an `assert`: an assertion is gone from a build without safety, and
//! these are what keeps one process's answer out of another's CALL. The
//! assertions left here are of the core's own memory and its callers.
//!
//! **Why a file of its own, not `shm_layout.zig`.** shm_layout is the
//! substrate both sides read (the offsets, the numbers),
//! and the server is built from it. This is one side's half, which the
//! server never runs: no file of the server's imports it, and a server
//! path that stored a process's word would be a bug that file boundary
//! makes visible.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol.zig");
const shm_layout = @import("shm_layout.zig");

/// A slot of either region: both are made of the protocol's `frame_max`.
pub const Slot = shm_layout.HandoffSlotType(protocol.frame_max);

/// The most slots a region has: the request region's 32 (`shm_bus.zig`,
/// 18 MiB of slots), and the worker region has `worker_processes_max`,
/// fewer. What the core keeps of the slots is this many holders, in the
/// core itself: nothing is allocated for a region.
pub const slots_max = 32;

comptime {
    assert(protocol.worker_processes_max <= slots_max);
    assert(std.math.isPowerOfTwo(slots_max));
}

/// What a process holds of one CALL, as one number: a number that no
/// core of this process gives twice, with the slot's index in its low
/// bits (`number * 32 + index`). 0 is none.
///
/// It names the core that made it, and not only the CALL. The server
/// numbers each region's assignments from the same start, at every
/// start: so the first CALL of the request region and the first run of
/// the worker region come under one assignment, and so does the first
/// CALL after a server's restart. A ticket made from the assignment
/// would be good in the wrong core. This one is good in the core that
/// gave it, until its finish, and nowhere else: every core takes its
/// numbers from one counter of the process (`ticket_numbers`).
pub const Ticket = enum(u64) {
    none = 0,
    _,

    const slot_bits = std.math.log2_int(u8, slots_max);

    fn make(number: u64, index: u8) Ticket {
        assert(number > 0);
        assert(number <= ticket_number_max);
        assert(index < slots_max);
        return @enumFromInt((number << slot_bits) | index);
    }

    /// The slot's index in its region. A ticket that no take made may
    /// put it anywhere under 32: the core compares it with the region
    /// before it is used (`Core.ticket_index`).
    pub fn slot(ticket: Ticket) u8 {
        return @intCast(@intFromEnum(ticket) & (slots_max - 1));
    }
};

/// The largest number a ticket holds: what 64 bits leave above the slot.
const ticket_number_max = std.math.maxInt(u64) >> Ticket.slot_bits;

/// A core takes its tickets' numbers from the process's counter in
/// blocks of this many, so that a take adds to a number of its own and
/// no two cores share a word they write at every CALL. 2^32: a core
/// that takes a million CALLs a second asks for a block every 71
/// minutes, and the 2^59 numbers are 2^27 blocks, which a process that
/// opened a core every second would spend in four years. Past them the
/// process stops (`ticket_block_take`): a number given twice is the
/// fault this is here against.
const ticket_block_size = 1 << 32;

/// The first number of the block the next core takes, for every core of
/// the process. Never reset: a core made after another ended (a server
/// that started again) gives none of the other's tickets.
var ticket_numbers: std.atomic.Value(u64) = .init(1);

fn ticket_block_take() u64 {
    const first = ticket_numbers.fetchAdd(ticket_block_size, .monotonic);
    if (first > ticket_number_max - ticket_block_size) {
        @panic("shm process: this process has used every ticket number");
    }
    return first;
}

/// A buffer of the process's own that the core copies a frame into: a
/// CALL (`take`) or a QUERY_RESULT (`reply`). `used` is how many of its
/// bytes an earlier frame may have left: every byte at or past it is 0.
/// The core clears from the new frame's end to `used`, so the buffer
/// holds this frame's bytes and zeros, and nothing of the frame before,
/// which was another request's. (Clearing the whole buffer instead would
/// be 256 KiB at every take, a hundred times the take.) The process
/// keeps the two together and writes neither.
pub const Frame = struct {
    bytes: []u8,
    used: u32,

    /// A buffer the core has not filled: whatever it holds, all of it
    /// may be left over.
    pub fn init(bytes: []u8) Frame {
        assert(bytes.len >= protocol.frame_max);
        assert(bytes.len <= std.math.maxInt(u32));
        return .{ .bytes = bytes, .used = @intCast(bytes.len) };
    }

    /// The buffer now holds a frame of `len` bytes, written over its
    /// first bytes: what the frame before left past them is cleared.
    fn filled(frame: *Frame, len: u32) []const u8 {
        assert(len <= frame.bytes.len);
        assert(frame.used <= frame.bytes.len);
        if (frame.used > len) @memset(frame.bytes[len..frame.used], 0);
        frame.used = len;
        return frame.bytes[0..len];
    }

    /// `len` bytes were written over its first bytes, and are no frame
    /// the process is given: they are left over, as the frame before is.
    fn spoiled(frame: *Frame, len: u32) void {
        assert(len <= frame.bytes.len);
        frame.used = @max(frame.used, len);
    }
};

/// A CALL a process took: `[tag][request_id: u64 BE][name_len: u16 BE][name][args]`
/// (`protocol.build_call`). Every slice is of the process's own buffer,
/// the one it gave the take, never of shared memory.
pub const Call = struct {
    /// The slot is the process's until it finishes with this.
    ticket: Ticket,
    /// The whole frame.
    frame: []const u8,
    request_id: u64,
    /// The number the server gave this use of the slot: a name for it,
    /// as the server's lines have it. Nothing is reached by it.
    assignment: u64,
    name: []const u8,
    args: []const u8,
};

/// What a take finds.
pub const Taken = union(enum) {
    /// No CALL of this process's in any slot.
    none,
    /// Another thread is inside `take`: it is for one thread at a time.
    /// Nothing was looked at.
    busy,
    /// A CALL to run: the process holds its slot until it finishes
    /// (`finish`).
    call: Call,
};

/// What a finish did.
pub const Finished = enum {
    /// Finished: with the answer, or with nothing when it was given no
    /// bytes. The ticket is dead.
    ok,
    /// The process does not hold a slot under this ticket: finished
    /// already, never taken, or not a ticket. Nothing of any slot was
    /// loaded or stored.
    not_held,
    /// A QUERY of the run stands unanswered and the run was not stopped:
    /// from its `turn` to its `reply` the answer area is the server's to
    /// read. Nothing was stored, and the ticket is still good.
    query_stands,
    /// The answer is longer than a slot's area: none of it was written,
    /// and the slot is finished with nothing. The ticket is dead.
    too_long,
    /// The answer does not begin `[tag][this CALL's request id]`: none of
    /// it was written, and the slot is finished with nothing. The ticket
    /// is dead. An adapter that hands one CALL's answer in with another's
    /// ticket is told here; the server compares the two again
    /// (`shm_bus.zig`, `answer_copy`).
    not_this_call,
};

/// Whether the server gave a CALL up.
pub const Stopped = enum {
    /// Not stopped.
    ok,
    /// `cancel = g`: the process may finish with nothing, and still holds
    /// the slot until it does.
    stopped,
    not_held,
};

/// Whether the server took a finished slot back.
pub const Collected = enum {
    /// Its `assignment` is another, or none: the server has what the
    /// process finished with.
    ok,
    /// The assignment still stands: the server has not looked yet.
    waiting,
    /// Not the ticket this process finished last in that slot.
    not_held,
};

/// Whether a QUERY was handed to the server.
pub const Stood = enum {
    /// It stands: the turn is the server's (`turn = g + k`).
    ok,
    /// The run was stopped (`cancel = g`): the query is refused, and
    /// nothing was stored.
    stopped,
    not_held,
    /// The run's last QUERY stands unanswered: one at a time, each after
    /// the reply to the one before was taken. Nothing was stored.
    query_stands,
    /// The run handed over its queries and the one past them
    /// (`shm_layout.exchanges_max`), which the server answered as a
    /// failure: no word names another. Nothing was stored.
    queries_spent,
    /// Longer than a slot's area. Nothing was stored.
    too_long,
    /// It does not begin `[tag][this CALL's request id][query id]`.
    /// Nothing was stored.
    not_this_call,
};

/// What a process waiting on its QUERY finds, at one look.
pub const Reply = union(enum) {
    /// `reply = g + k`: the QUERY_RESULT, in the process's own buffer,
    /// checked there. The turn is the process's again.
    answer: []const u8,
    /// Neither the answer nor a stop: the turn is still the server's.
    waiting,
    /// `cancel = g`: the run was stopped; the query is refused.
    stopped,
    /// `reply = g + k`, and what the request area holds is not this
    /// query's QUERY_RESULT: the server is wrong, and the query fails.
    /// The turn is the process's again.
    broken,
    not_held,
    /// No QUERY of the run stands unanswered. Nothing was loaded.
    no_query,
};

/// Why a take finished an assignment with nothing, at once, and passed
/// it over.
pub const Refused = enum {
    /// Its length past the area, or a frame that is not a CALL: not a
    /// CALL the server finished writing.
    unreadable,
    /// The CALL's request id is the one this process ran last on the
    /// slot. Under rule H it cannot happen; a second check.
    ran_already,
    /// The server gave it up (`cancel = g`) before it ran.
    cancelled,
};

/// `[tag][request_id: u64 BE]` begins every frame a process hands over;
/// a QUERY's id follows (`[query_id: u16 BE]`).
const answer_header_size = 1 + 8;
const query_header_size = 1 + 8 + 2;

/// What the core keeps of each slot, in its own memory. Everything but
/// `seen`, `ticket` and `held` is read and written under `lock`.
const Holder = struct {
    /// Held by a take while it claims the slot, and by `finish`, `query`
    /// and `reply` from their check of the ticket to their last store:
    /// the check and the store are one step, so of two threads that
    /// finish one ticket the second finds it dead. Nothing waits on it
    /// for longer than one copy of a frame.
    lock: std.Thread.Mutex = .{},
    /// The assignment the take looked at most recently. The take's own:
    /// one thread at a time is inside it (`Core.taking`).
    seen: u64 = 0,
    /// The ticket the process holds the slot under, or 0: stored under
    /// `lock`, as a take hands its CALL out and as a finish begins its
    /// last store. Loaded without it by `stopped` and, first, by every
    /// call that takes a ticket, so a dead ticket is refused by one load
    /// of the core's own memory.
    ticket: std.atomic.Value(u64) = .init(0),
    /// The assignment that ticket's CALL came under, or 0: stored before
    /// `ticket` at a take and cleared after it at a finish, so whoever
    /// loads `ticket`, this, and `ticket` again and finds its ticket
    /// both times has that ticket's assignment (`stopped`).
    held: std.atomic.Value(u64) = .init(0),
    /// The ticket the process finished last in the slot and the
    /// assignment it came under, or 0 (`collected`).
    finished_ticket: u64 = 0,
    finished_assignment: u64 = 0,
    /// The request id of the CALL taken last in the slot: the one held,
    /// or the one that ran last (a new assignment of it is not run).
    request_id: u64 = 0,
    /// In a run: the k of its last QUERY handed over, or 0.
    handed: u8 = 0,
    /// That QUERY's reply was taken: the turn is the process's.
    replied: bool = false,
    /// That QUERY's id, as the process wrote it in its frame: the
    /// QUERY_RESULT must name it.
    query_id: u16 = 0,
};

comptime {
    assert(shm_layout.exchanges_max <= std.math.maxInt(@FieldType(Holder, "handed")));
}

/// One process's hold on one region.
pub const Core = CoreType(Unplanted);

/// What a test build puts into the core, and the core as shipped does
/// not have. A fault is one wrong step, for the transfer test to catch
/// (`src/transfer_driver.zig` lists what catches each). A pause is a
/// place where a test runs its own code inside a call, so that what two
/// threads would have to meet for happens every time, on one thread.
pub const Planted = enum(u8) {
    /// `done` stored before the answer's bytes and length.
    done_before_bytes = 1,
    /// The answer's request id copied, and half of what follows it: the
    /// tear that no check of the server's sees.
    torn_copy = 2,
    /// The answer copied one byte into its area.
    wrong_offset = 3,
    /// A length past the area stored for the answer.
    length_past_end = 4,
    /// An answer's request id not compared with its CALL's.
    request_id_unchecked = 5,
    /// A ticket not compared with what the core holds.
    held_unchecked = 6,
    /// A QUERY handed over while the run's last stands.
    query_stands_unchecked = 7,
    /// The library's wait sleeps on past what it was asked (a lost wake).
    wait_overlong = 8,
    /// The library does not stop a forked child at its first call, and
    /// leaves the child its map.
    fork_unchecked = 9,
    /// The answer's last byte changed in its area after the copy, as a
    /// stray write of the process's own does.
    stray_write = 10,
};

pub const Pause = enum {
    /// A ticket passed the first look at what the core holds, and the
    /// slot's lock is not yet taken.
    ticket_checked,
    /// An answer's bytes are in its area; its length and `done` are not
    /// yet stored.
    answer_copied,
    /// `done` was stored before the bytes (`Planted.done_before_bytes`).
    done_early,
    /// `stopped` found its ticket held, and has not yet read under which
    /// assignment.
    stopped_ticket_read,
};

/// The core as shipped: no fault, no pause, and no code for either.
pub const Unplanted = struct {
    pub inline fn planted(comptime fault: Planted) bool {
        _ = fault;
        return false;
    }

    pub inline fn pause(comptime point: Pause, slot: *Slot) void {
        _ = point;
        _ = slot;
    }
};

pub fn CoreType(comptime Plant: type) type {
    return struct {
        const ThisCore = @This();
        /// The region's slots, as the process mapped them.
        slots: []Slot,
        /// This process, as it told the server in READY: a CALL is run only
        /// if its slot names it.
        process: u64,
        holders: [slots_max]Holder = @splat(.{}),
        /// The slot a take looks at first: the one after the slot it served
        /// last, so that no slot waits behind a busy one before it.
        cursor: u8 = 0,
        /// The number of the next ticket, and the end of the block of
        /// numbers it is from (`ticket_block_take`). The take's own.
        ticket_next: u64 = 0,
        ticket_block_end: u64 = 0,
        /// A thread is inside `take`.
        taking: std.atomic.Value(bool) = .init(false),
        /// The process takes nothing more and exits after the answers it
        /// still owes (`leave`): each says so (`response_last`).
        leaving: std.atomic.Value(bool) = .init(false),
        /// The assignments a take finished with nothing and passed over, by
        /// why: for the process's own account, and a simulator's checks.
        refused: std.enums.EnumArray(Refused, u64) = .initFill(0),

        pub fn init(slots: []Slot, process: u64) ThisCore {
            assert(slots.len > 0);
            assert(slots.len <= slots_max);
            assert(process != 0);
            return .{ .slots = slots, .process = process };
        }

        /// The first CALL that is this process's to run, copied into `frame`:
        /// every slot is looked at once (`slot_take`), from the one after the
        /// slot served last. An assignment it cannot read, has run, or that
        /// was given up before it ran is finished with nothing and passed
        /// over (`refused`).
        pub fn take(core: *ThisCore, frame: *Frame) Taken {
            assert(frame.bytes.len >= protocol.frame_max);
            assert(frame.used <= frame.bytes.len);
            if (core.taking.swap(true, .acquire)) return .busy;
            defer core.taking.store(false, .release);

            const count: u8 = @intCast(core.slots.len);
            assert(core.cursor < count);
            // Round the region without a division for each slot: this is
            // every look of a process that waits.
            var index: u8 = core.cursor;
            for (0..count) |_| {
                assert(index < count);
                const next: u8 = if (index + 1 == count) 0 else index + 1;
                switch (core.slot_take(index, frame)) {
                    .none, .other => {},
                    .refused => |why| core.refused.getPtr(why).* += 1,
                    .call => |call| {
                        core.cursor = next;
                        return .{ .call = call };
                    },
                }
                index = next;
            }
            assert(index == core.cursor);
            return .none;
        }

        /// What a take finds in one slot.
        const SlotTaken = union(enum) {
            /// No new assignment: 0, the one judged last, or one that changed
            /// between the loads (looked at again at the next take).
            none,
            /// A new assignment, for another process.
            other,
            /// This process's, finished with nothing as it was taken: the
            /// slot is the server's again.
            refused: Refused,
            call: Call,
        };

        /// Look at one slot:
        ///   1. load `assignment`: 0, or `seen`, is nothing new;
        ///   2. load `owner`;
        ///   3. load `assignment` again: another number means the two loads
        ///      straddle a reclaim and a publish, and `owner` may be the later
        ///      one's: nothing now, and looked at again (`seen` untouched);
        ///   4. `seen` = it; another `owner` is another process's (and the
        ///      server's fault, when this process holds the slot);
        ///   5. this process's: claimed (`slot_claim`).
        fn slot_take(core: *ThisCore, index: u8, frame: *Frame) SlotTaken {
            assert(index < core.slots.len);
            const slot = &core.slots[index];
            const holder = &core.holders[index];
            const assignment = @atomicLoad(u64, &slot.header.assignment, .seq_cst);
            if (assignment == 0 or assignment == holder.seen) return .none;
            const owner = @atomicLoad(u64, &slot.header.owner, .seq_cst);
            if (@atomicLoad(u64, &slot.header.assignment, .seq_cst) != assignment) return .none;
            holder.seen = assignment;
            // A number the server never gives. Every later word of the
            // slot is told from it (`cancel`, `done`, a run's `turn` and
            // `reply`), so nothing is run under one that is not one.
            if (assignment < shm_layout.assignment_first or
                assignment % shm_layout.assignment_step != 0)
            {
                @panic("shm process: an assignment the server never gives");
            }
            if (owner != core.process) {
                // Another process's, in a slot this one still holds: the
                // server gave the slot away before this process's `done`.
                // Its handler would finish into the other's CALL: stop here,
                // at the first sight of it, not at that finish.
                if (holder.held.load(.acquire) != 0) {
                    @panic("shm process: a slot taken from this process before it finished: " ++
                        "given to another process while it held it");
                }
                return .other;
            }
            return core.slot_claim(index, assignment, frame);
        }

        /// Assignment `assignment` of the slot is this process's:
        ///   1. copy `request_len` bytes into `frame`, the process's own, and
        ///      check the length and the tag on the copy;
        ///   2. a request id equal to the last run there is not run;
        ///   3. `cancel` equal to the assignment is not run;
        ///   4. the CALL, to run, from the copy: held from here.
        /// At 1, 2 and 3 the process finishes with nothing (`done = g`) before
        /// it returns. Out of line: the look at a slot that holds nothing new
        /// is three loads and no call.
        noinline fn slot_claim(
            core: *ThisCore,
            index: u8,
            assignment: u64,
            frame: *Frame,
        ) SlotTaken {
            const slot = &core.slots[index];
            const holder = &core.holders[index];
            holder.lock.lock();
            defer holder.lock.unlock();

            // A new assignment of this process's in a slot it still holds:
            // the server gave the slot again before this process's `done`.
            if (holder.held.load(.monotonic) != 0) {
                @panic("shm process: a slot taken from this process before it finished: " ++
                    "published again while it held it");
            }
            holder.handed = 0;
            holder.replied = false;
            holder.query_id = 0;

            const request_len = slot.header.request_len;
            const why: Refused = why: {
                if (request_len > slot.request.len) break :why .unreadable;
                const copy = frame.bytes[0..request_len];
                stdx.copy_disjoint(.exact, u8, copy, slot.request[0..request_len]);
                // Not yet a frame the process is given: left over, until it is.
                frame.spoiled(request_len);
                const call = call_parse(copy) orelse break :why .unreadable;
                if (call.request_id == holder.request_id) break :why .ran_already;
                holder.request_id = call.request_id;
                if (cancelled(slot, assignment)) break :why .cancelled;

                const whole = frame.filled(request_len);
                assert(whole.ptr == copy.ptr);
                const ticket = core.ticket_make(index);
                holder.held.store(assignment, .release);
                holder.ticket.store(@intFromEnum(ticket), .release);
                return .{ .call = .{
                    .ticket = ticket,
                    .frame = whole,
                    .request_id = call.request_id,
                    .assignment = assignment,
                    .name = call.name,
                    .args = call.args,
                } };
            };
            core.publish(index, assignment, &.{}, .done);
            return .{ .refused = why };
        }

        /// A ticket for a CALL in slot `index`, with a number this process
        /// has given to no CALL before, in any core.
        fn ticket_make(core: *ThisCore, index: u8) Ticket {
            if (core.ticket_next == core.ticket_block_end) {
                core.ticket_next = ticket_block_take();
                core.ticket_block_end = core.ticket_next + ticket_block_size;
            }
            assert(core.ticket_next < core.ticket_block_end);
            const number = core.ticket_next;
            core.ticket_next += 1;
            return Ticket.make(number, index);
        }

        /// The assignment `ticket` was made for: the one its slot is held
        /// under, or was when it was the ticket finished last there; 0 for
        /// any other ticket. For tests' expectations and their models, on
        /// the one thread that takes and finishes: nothing is locked.
        pub fn assignment_of(core: *const ThisCore, ticket: Ticket) u64 {
            const index = core.ticket_index(ticket) orelse return 0;
            const holder = &core.holders[index];
            const number = @intFromEnum(ticket);
            if (holder.ticket.load(.monotonic) == number) return holder.held.load(.monotonic);
            if (holder.finished_ticket == number) return holder.finished_assignment;
            return 0;
        }

        /// Finish the CALL of `ticket` with `answer`, bytes of the process's
        /// own, read during this call only; none is "finished with nothing":
        /// what a process hands back for a CALL it gave up on. Checked, then
        /// copied into the answer area, then `done = g`, last. Once `done` is
        /// stored the process neither writes nor reads the slot: by then it
        /// can be another's, and the ticket is dead.
        pub fn finish(core: *ThisCore, ticket: Ticket, answer: []const u8) Finished {
            const index = core.hold(ticket) orelse return .not_held;
            const holder = &core.holders[index];
            defer holder.lock.unlock();

            const slot = &core.slots[index];
            const assignment = holder.held.load(.monotonic);
            // A worker's run: no QUERY of it stands unanswered, unless the run
            // was stopped. From its `turn` to its `reply` the answer area and
            // its length are the server's to read; after a stop the server
            // reads only `done`.
            if (holder.handed != 0 and !holder.replied) {
                if (!cancelled(slot, assignment)) return .query_stands;
            }
            const status: Finished = status: {
                if (answer.len == 0) break :status .ok;
                if (answer.len > slot.response.len) break :status .too_long;
                if (answer.len < answer_header_size) break :status .not_this_call;
                const request_id = std.mem.readInt(u64, answer[1..answer_header_size], .big);
                if (Plant.planted(.request_id_unchecked)) break :status .ok;
                if (request_id != holder.request_id) break :status .not_this_call;
                break :status .ok;
            };
            core.publish(index, assignment, if (status == .ok) answer else &.{}, .done);
            return status;
        }

        /// The process is leaving: every answer stored from now on says it
        /// is a last one. Nothing is stored in the region here: a server
        /// that learned it before the answer would take the process for one
        /// that ended with its CALL unanswered. Any thread.
        pub fn leave(core: *ThisCore) void {
            core.leaving.store(true, .seq_cst);
        }

        /// Whether the server gave the CALL of `ticket` up. One load of the
        /// slot, and no lock: from any thread, at any time, a dead ticket too.
        pub fn stopped(core: *ThisCore, ticket: Ticket) Stopped {
            const index = core.ticket_index(ticket) orelse return .not_held;
            const holder = &core.holders[index];
            if (holder.ticket.load(.acquire) != @intFromEnum(ticket)) return .not_held;
            Plant.pause(.stopped_ticket_read, &core.slots[index]);
            const assignment = holder.held.load(.acquire);
            // Finished by another thread between the two loads, and the
            // slot perhaps taken again: the assignment may be the next
            // CALL's. The ticket is dead either way.
            if (holder.ticket.load(.acquire) != @intFromEnum(ticket)) return .not_held;
            // The slot may have been finished since: the load is then of a
            // slot that is not this process's, which it only reads, and
            // `cancel` never holds this assignment's number for another's.
            return if (cancelled(&core.slots[index], assignment)) .stopped else .ok;
        }

        /// Whether the server took back the slot this process finished under
        /// `ticket`: its `assignment` no longer stands there. For a ticket
        /// that is dead, and only the one finished last in its slot: a worker
        /// process whose run was stopped finishes, waits for this, and exits
        /// (its exit before it would look to the server like a process that
        /// died holding the slot). One load of the slot, which the process
        /// no longer holds and only reads. Any thread.
        pub fn collected(core: *ThisCore, ticket: Ticket) Collected {
            const index = core.ticket_index(ticket) orelse return .not_held;
            const holder = &core.holders[index];
            holder.lock.lock();
            defer holder.lock.unlock();

            if (holder.finished_ticket != @intFromEnum(ticket)) return .not_held;
            const assignment = holder.finished_assignment;
            const stands = @atomicLoad(u64, &core.slots[index].header.assignment, .seq_cst);
            return if (stands == assignment) .waiting else .ok;
        }

        /// Hand the turn to the server with the run's next QUERY, bytes of
        /// the process's own, read during this call only:
        ///   1. load `cancel`: `g` refuses the query, and nothing is stored;
        ///   2. the QUERY's bytes in the answer area, its length, then
        ///      `turn = g + k`, last. From that store the answer area is
        ///      the server's to read, until its `reply`.
        /// The core counts the run's queries (`k`); the process writes the
        /// frame, and its query id is kept for the reply's check.
        pub fn query(core: *ThisCore, ticket: Ticket, bytes: []const u8) Stood {
            const index = core.hold(ticket) orelse return .not_held;
            const holder = &core.holders[index];
            defer holder.lock.unlock();

            const slot = &core.slots[index];
            const assignment = holder.held.load(.monotonic);
            // A QUERY handed over while another stands would be written into
            // the area the server may be copying.
            if (holder.handed != 0 and !holder.replied) {
                if (!Plant.planted(.query_stands_unchecked)) return .query_stands;
            }
            if (holder.handed == shm_layout.exchanges_max) return .queries_spent;
            if (bytes.len > slot.response.len) return .too_long;
            if (bytes.len < query_header_size) return .not_this_call;
            const request_id = std.mem.readInt(u64, bytes[1..answer_header_size], .big);
            if (request_id != holder.request_id) return .not_this_call;
            if (cancelled(slot, assignment)) return .stopped;

            const query_id = bytes[answer_header_size..query_header_size];
            holder.query_id = std.mem.readInt(u16, query_id, .big);
            core.publish(index, assignment, bytes, .turn);
            return .ok;
        }

        /// One look of a process waiting for the answer to the QUERY that
        /// stands:
        ///   `cancel == g`: stopped (looked at first: the order between a stop
        ///   and an answer that both stand is the process's to take);
        ///   `reply == g + k`: the request area (`request_len` bytes) copied
        ///   into `into`, the process's own, and the length, the tag
        ///   QUERY_RESULT, the run's request id and the query's id checked on
        ///   the copy.
        pub fn reply(core: *ThisCore, ticket: Ticket, into: *Frame) Reply {
            assert(into.bytes.len >= protocol.frame_max);
            assert(into.used <= into.bytes.len);
            const index = core.hold(ticket) orelse return .not_held;
            const holder = &core.holders[index];
            defer holder.lock.unlock();

            const slot = &core.slots[index];
            const assignment = holder.held.load(.monotonic);
            if (holder.handed == 0) return .no_query;
            if (holder.replied) return .no_query;
            const exchange = shm_layout.exchange(assignment, holder.handed);
            // Pair: the QUERY that stands is the one the core handed over.
            // `turn` is the process's own word: a relaxed load, only checked.
            if (@atomicLoad(u64, &slot.header.turn, .monotonic) != exchange) {
                @panic(panic_turn);
            }
            if (cancelled(slot, assignment)) return .stopped;
            if (@atomicLoad(u64, &slot.header.reply, .seq_cst) != exchange) return .waiting;
            holder.replied = true;

            const request_len = slot.header.request_len;
            const header_size = protocol.query_result_header_size;
            if (request_len < header_size) return .broken;
            if (request_len > slot.request.len) return .broken;
            const copy = into.bytes[0..request_len];
            stdx.copy_disjoint(.exact, u8, copy, slot.request[0..request_len]);
            into.spoiled(request_len);
            if (copy[0] != @intFromEnum(protocol.CallTag.query_result)) return .broken;
            if (std.mem.readInt(u64, copy[1..9], .big) != holder.request_id) return .broken;
            if (std.mem.readInt(u16, copy[9..11], .big) != holder.query_id) return .broken;
            return .{ .answer = into.filled(request_len) };
        }

        /// The slot a ticket names, when the region has it. Reads nothing.
        fn ticket_index(core: *const ThisCore, ticket: Ticket) ?u8 {
            if (ticket == .none) return null;
            const index = ticket.slot();
            if (index >= core.slots.len) return null;
            return index;
        }

        /// The slot the process holds under `ticket`, its lock taken, or
        /// null: the ticket is finished, was never made, or is another
        /// slot's. A dead ticket is refused by the first load, of the core's
        /// own memory, and waits for nothing; the second, under the lock, is
        /// the one that counts: of two threads here with one ticket, the
        /// second finds what the first left.
        fn hold(core: *ThisCore, ticket: Ticket) ?u8 {
            const index = core.ticket_index(ticket) orelse return null;
            const holder = &core.holders[index];
            const number = @intFromEnum(ticket);
            const checked = !Plant.planted(.held_unchecked);
            if (checked and holder.ticket.load(.acquire) != number) return null;
            Plant.pause(.ticket_checked, &core.slots[index]);
            holder.lock.lock();
            if (checked and holder.ticket.load(.monotonic) != number) {
                holder.lock.unlock();
                return null;
            }
            return index;
        }

        /// The held ticket dies and becomes the one finished last in its
        /// slot. Under the slot's lock, before `done`: a thread that reads
        /// `ticket` afterwards finds it dead without the lock. A CALL
        /// refused at its take was given no ticket: nothing dies.
        fn ticket_end(holder: *Holder, assignment: u64) void {
            const ticket = holder.ticket.load(.monotonic);
            if (ticket == 0) {
                assert(holder.held.load(.monotonic) == 0);
                return;
            }
            assert(holder.held.load(.monotonic) == assignment);
            holder.finished_ticket = ticket;
            holder.finished_assignment = assignment;
            holder.ticket.store(0, .release);
            holder.held.store(0, .release);
        }

        /// Out of line: every store into a slot is in this one function, in
        /// the binary as in the source (`src/scripts/handoff_checks.sh`
        /// counts them there).
        noinline fn publish(
            core: *ThisCore,
            index: u8,
            assignment: u64,
            bytes: []const u8,
            word: enum { done, turn },
        ) void {
            const slot = &core.slots[index];
            const holder = &core.holders[index];
            // The last check before a store: a ticket that reached here
            // for a slot the process does not hold would store into
            // another's.
            if (assignment == 0) {
                @panic("shm process: a store into a slot this process does not hold");
            }
            assert(bytes.len <= slot.response.len);
            // While a process holds a slot the server stores only `cancel` (and
            // in a run `reply`), so `assignment` and `owner` must still be ours.
            // If they are not, the server is broken, and storing anything now
            // could do harm: stop.
            if (@atomicLoad(u64, &slot.header.assignment, .seq_cst) != assignment or
                @atomicLoad(u64, &slot.header.owner, .seq_cst) != core.process)
            {
                @panic("shm process: a slot taken from this process before it finished");
            }
            const len: u32 = @intCast(bytes.len);
            switch (word) {
                .done => {
                    // Not finished already: a second finish would store into a
                    // slot that may be another's.
                    if (@atomicLoad(u64, &slot.header.done, .seq_cst) == assignment) {
                        @panic("shm process: a slot finished before this process finished it");
                    }
                    holder.handed = 0;
                    holder.replied = false;
                    if (Plant.planted(.done_before_bytes)) {
                        ticket_end(holder, assignment);
                        @atomicStore(u64, &slot.header.done, assignment, .seq_cst);
                        Plant.pause(.done_early, slot);
                    }
                    // A fault copies half, or one byte in; the core, all of it.
                    const torn = Plant.planted(.torn_copy) and len > answer_header_size;
                    const copied = if (torn) len - (len - answer_header_size) / 2 else len;
                    const wrong = Plant.planted(.wrong_offset) and len < slot.response.len;
                    const area = slot.response[@intFromBool(wrong)..][0..copied];
                    if (copied > 0) stdx.copy_disjoint(.exact, u8, area, bytes[0..copied]);
                    // Past the flag, which is one byte after the request id.
                    const stray = Plant.planted(.stray_write) and len > answer_header_size + 1;
                    if (stray) slot.response[len - 1] ^= 1;
                    Plant.pause(.answer_copied, slot);
                    const past: u32 = @intCast(slot.response.len + 1);
                    slot.header.response_len = if (Plant.planted(.length_past_end)) past else len;
                    slot.header.response_last = @intFromBool(core.leaving.load(.acquire));
                    if (Plant.planted(.done_before_bytes)) return;
                    // The ticket is dead before the slot can be another's.
                    ticket_end(holder, assignment);
                    @atomicStore(u64, &slot.header.done, assignment, .seq_cst);
                },
                .turn => {
                    assert(len >= query_header_size);
                    assert(holder.handed < shm_layout.exchanges_max);
                    // Pair: none of the run handed over yet (`turn` still an
                    // earlier run's, or 0), or the last one, answered. Both
                    // words were loaded or stored by this process already:
                    // relaxed loads, only checked.
                    const turn = @atomicLoad(u64, &slot.header.turn, .monotonic);
                    if (holder.handed == 0) {
                        if (turn >= shm_layout.exchange(assignment, 1)) @panic(panic_turn);
                    } else {
                        if (turn != shm_layout.exchange(assignment, holder.handed)) {
                            @panic(panic_turn);
                        }
                        if (@atomicLoad(u64, &slot.header.reply, .monotonic) != turn) {
                            @panic("shm process: a QUERY handed over while the run's last " ++
                                "stands unanswered");
                        }
                    }
                    stdx.copy_disjoint(.exact, u8, slot.response[0..len], bytes);
                    slot.header.response_len = len;
                    holder.handed += 1;
                    holder.replied = false;
                    const exchange = shm_layout.exchange(assignment, holder.handed);
                    @atomicStore(u64, &slot.header.turn, exchange, .seq_cst);
                },
            }
        }
    };
}

/// `turn` is the process's alone to store. Another value there than the
/// one the core stored is another writer in the slot.
const panic_turn = "shm process: a run's turn is not what this process stored";

/// Whether the server gave up assignment `assignment` (`cancel`).
fn cancelled(slot: *const Slot, assignment: u64) bool {
    assert(assignment != 0);
    return @atomicLoad(u64, &slot.header.cancel, .seq_cst) == assignment;
}

/// A CALL's frame read as one, or null: too short for its header, a tag
/// that is not a CALL's, or a name past the frame.
pub fn call_parse(frame: []const u8) ?struct {
    request_id: u64,
    name: []const u8,
    args: []const u8,
} {
    const header_size = 1 + 8 + 2;
    if (frame.len < header_size) return null;
    if (frame[0] != @intFromEnum(protocol.CallTag.call)) return null;
    // Widened before it is added to: the length is the frame's word, any
    // 16 bits, and the sum of two of them does not fit in 16.
    const name_len: usize = std.mem.readInt(u16, frame[9..11], .big);
    if (header_size + name_len > frame.len) return null;
    return .{
        .request_id = std.mem.readInt(u64, frame[1..9], .big),
        .name = frame[header_size..][0..name_len],
        .args = frame[header_size + name_len ..],
    };
}

/// Write `[tag][request_id: u64 BE][payload]` in `buf`, a frame of the
/// process's own: a RESULT (`Core.finish`), or a QUERY (`Core.query`).
/// The tag is a byte, not a `CallTag`, so that a test can write a frame
/// of no kind. Its length.
pub fn frame_write(buf: []u8, tag: u8, request_id: u64, payload: []const u8) u32 {
    assert(1 + 8 + payload.len <= buf.len);
    buf[0] = tag;
    std.mem.writeInt(u64, buf[1..9], request_id, .big);
    if (payload.len > 0) {
        stdx.copy_disjoint(.exact, u8, buf[9..][0..payload.len], payload);
    }
    return @intCast(1 + 8 + payload.len);
}

/// A region as a process maps it, the request region or the worker
/// region (one layout: `shm_layout.zig`). Every byte from a read-write
/// descriptor, then the region's header and each slot's request area
/// mapped again over themselves (`MAP_FIXED`) from a second descriptor,
/// opened read-only, and read-only: what the server writes (a CALL, a
/// QUERY_RESULT). Any code in the process that stores there faults, and
/// no `mprotect` call can make the area writable again: the kernel
/// refuses `PROT_WRITE` for a shared map whose descriptor lacks write
/// access. Every piece starts on a 64 KiB boundary
/// (`shm_layout.handoff_block_size`), so each is a map of its own on
/// every supported kernel. Both descriptors are closed once mapped.
///
/// A block with no access stands before the region and after it
/// (`guard_size`): a store that runs off the end of a neighbouring map
/// faults there before it reaches a slot. And no child made by `fork`
/// has any of it (`MADV_DONTFORK`, Linux): a child of the handlers'
/// process is not a process the server gave the region to, and a touch
/// of it there faults.
///
/// Correctness never depends on this map: it only makes a stray store
/// crash instead of quietly corrupting an answer or a later CALL.
pub const RegionMap = struct {
    /// The guards and the region between them.
    reserved: []align(std.heap.page_size_min) u8,
    /// The region.
    memory: []align(std.heap.page_size_min) u8,
    slots: []Slot,

    /// One block either side: a whole number of pages on every kernel
    /// (4, 16 and 64 KiB pages), and as much as a run of stores past an
    /// end has to cross before anything of the region is reached.
    pub const guard_size = shm_layout.handoff_block_size;

    pub const Error = error{
        ShmOpenFailed,
        NotTheSameRegion,
        RegionTooSmall,
        FrameMaxNotOurs,
        SlotCountInvalid,
        MapFailed,
    };

    /// Map the region `name` (without its leading `/`). The region's
    /// `frame_max` must be this build's, its `slot_count` 1 to
    /// `slot_count_max`, and its file as long as both say: a shorter one
    /// would fault at the first touch, not fail here.
    pub fn open(name: []const u8, slot_count_max: u16) Error!RegionMap {
        assert(name.len > 0);
        assert(slot_count_max > 0);
        assert(slot_count_max <= slots_max);
        const fd_write = try region_open(name, .RDWR);
        defer std.posix.close(fd_write);

        const fd_read = try region_open(name, .RDONLY);
        defer std.posix.close(fd_read);

        // The two opens are one object: a name unlinked and created
        // again between them would give two.
        const stat_write = std.posix.fstat(fd_write) catch return error.ShmOpenFailed;
        const stat_read = std.posix.fstat(fd_read) catch return error.ShmOpenFailed;
        if (stat_write.ino != stat_read.ino or stat_write.dev != stat_read.dev) {
            return error.NotTheSameRegion;
        }
        const block = shm_layout.handoff_block_size;
        const size: u64 = @intCast(stat_write.size);
        if (size < block) return error.RegionTooSmall;

        const header_map = std.posix.mmap(
            null,
            block,
            std.posix.PROT.READ,
            .{ .TYPE = .SHARED },
            fd_read,
            0,
        ) catch return error.MapFailed;
        const header: *const shm_layout.RegionHeader = @ptrCast(header_map.ptr);
        const slot_count = header.slot_count;
        const frame_max = header.frame_max;
        std.posix.munmap(header_map);
        if (frame_max != protocol.frame_max) return error.FrameMaxNotOurs;
        if (slot_count == 0 or slot_count > slot_count_max) return error.SlotCountInvalid;
        const total = block + @as(usize, slot_count) * @sizeOf(Slot);
        if (size < total) return error.RegionTooSmall;

        // The guards and the room between them, with no access; the
        // region then goes over the middle.
        const reserved = std.posix.mmap(
            null,
            guard_size + total + guard_size,
            std.posix.PROT.NONE,
            .{ .TYPE = .PRIVATE, .ANONYMOUS = true },
            -1,
            0,
        ) catch return error.MapFailed;
        errdefer std.posix.munmap(reserved);

        const memory: []align(std.heap.page_size_min) u8 = @alignCast(
            reserved[guard_size..][0..total],
        );
        const mapped = std.posix.mmap(
            memory.ptr,
            total,
            std.posix.PROT.READ | std.posix.PROT.WRITE,
            .{ .TYPE = .SHARED, .FIXED = true },
            fd_write,
            0,
        ) catch return error.MapFailed;
        if (mapped.ptr != memory.ptr) return error.MapFailed;

        // The region's header: the server's alone to write.
        try map_read_only(memory, 0, block, fd_read);
        for (0..slot_count) |index| {
            const offset = block + index * @sizeOf(Slot) + @offsetOf(Slot, "request");
            try map_read_only(memory, offset, protocol.frame_max, fd_read);
        }
        if (builtin.os.tag == .linux) {
            std.posix.madvise(reserved.ptr, reserved.len, std.posix.MADV.DONTFORK) catch
                return error.MapFailed;
        }
        const slots: [*]Slot = @ptrCast(@alignCast(memory.ptr + block));
        return .{ .reserved = reserved, .memory = memory, .slots = slots[0..slot_count] };
    }

    /// The region's object, opened. On Linux by its path in `/dev/shm`,
    /// which is what `shm_open` opens there, so that the core needs no C
    /// library; elsewhere by `shm_open`.
    fn region_open(name: []const u8, access: std.posix.ACCMODE) Error!std.posix.fd_t {
        var path_buf: [128]u8 = undefined;
        if (builtin.os.tag == .linux) {
            const path = std.fmt.bufPrintZ(&path_buf, "/dev/shm/{s}", .{name}) catch
                return error.ShmOpenFailed;
            const flags: std.posix.O = .{ .ACCMODE = access, .NOFOLLOW = true, .CLOEXEC = true };
            return std.posix.openZ(path, flags, 0) catch return error.ShmOpenFailed;
        }
        const path = std.fmt.bufPrintZ(&path_buf, "/{s}", .{name}) catch
            return error.ShmOpenFailed;
        const fd = std.c.shm_open(path.ptr, @bitCast(std.posix.O{ .ACCMODE = access }), 0);
        if (fd < 0) return error.ShmOpenFailed;
        return fd;
    }

    fn map_read_only(
        memory: []align(std.heap.page_size_min) u8,
        offset: usize,
        len: usize,
        fd_read: std.posix.fd_t,
    ) Error!void {
        assert(offset % shm_layout.handoff_block_size == 0);
        assert(offset + len <= memory.len);
        const at: [*]align(std.heap.page_size_min) u8 = @alignCast(memory.ptr + offset);
        const mapped = std.posix.mmap(
            at,
            len,
            std.posix.PROT.READ,
            .{ .TYPE = .SHARED, .FIXED = true },
            fd_read,
            offset,
        ) catch return error.MapFailed;
        if (mapped.ptr != at) return error.MapFailed;
    }

    pub fn close(map: *RegionMap) void {
        std.posix.munmap(map.reserved);
        map.* = undefined;
    }
};

// =====================================================================
// Tests
// =====================================================================

test call_parse {
    var buf: [128]u8 = undefined;
    const request_id: u64 = 0x0102_0304_0506_0708;
    const len = protocol.build_call(&buf, request_id, "handle_render", "args!").?;
    const call = call_parse(buf[0..len]).?;
    try std.testing.expectEqual(request_id, call.request_id);
    try std.testing.expectEqualStrings("handle_render", call.name);
    try std.testing.expectEqualStrings("args!", call.args);

    // Cut anywhere, it is not a CALL; nor is a frame of another kind.
    for (0..1 + 8 + 2 + "handle_render".len) |cut| {
        try std.testing.expect(call_parse(buf[0..cut]) == null);
    }
    buf[0] = @intFromEnum(protocol.CallTag.result);
    try std.testing.expect(call_parse(buf[0..len]) == null);
    buf[0] = @intFromEnum(protocol.CallTag.call);

    // A name's length that is any 16 bits: one byte past the frame, the
    // most there is, and the least whose sum with the header's size is
    // past 16 bits. A name that ends the frame is a CALL with no args.
    const name_room: u16 = @intCast(len - (1 + 8 + 2));
    for ([_]u16{ name_room + 1, 0xFFFF, 0xFFFF - (1 + 8 + 2) + 1 }) |name_len| {
        std.mem.writeInt(u16, buf[9..11], name_len, .big);
        try std.testing.expect(call_parse(buf[0..len]) == null);
    }
    std.mem.writeInt(u16, buf[9..11], name_room, .big);
    try std.testing.expectEqualStrings("", call_parse(buf[0..len]).?.args);
}

/// The server's side, for the tests of the two together: the request
/// region's bus on anonymous memory, its callbacks recorded.
const TestBus = @import("shm_bus.zig").SharedMemoryBusType(.{ .slot_count = 2 });
/// What no core stores, for the tests of what the server does with it.
const process_fault = @import("testing/process_fault.zig");

const TestServer = struct {
    bus: TestBus = .{},
    answers: u32 = 0,
    broken: u32 = 0,
    answer_last: [64]u8 = undefined,
    answer_last_len: usize = 0,
    answer_last_size: usize = 0,
    /// Publish a CALL for `republish` on the slot from inside the
    /// callback, as the server's two round trips do.
    republish: ?struct { owner: u64, request_id: u64 } = null,

    fn create(server: *TestServer) void {
        server.bus.create_test(on_frame, on_broken, server);
    }

    fn on_frame(context: *anyopaque, slot_index: u8, frame: []const u8) void {
        const server: *TestServer = @ptrCast(@alignCast(context));
        server.answers += 1;
        // The answer's first bytes, and how long all of it was.
        const kept = @min(frame.len, server.answer_last.len);
        stdx.copy_disjoint(.exact, u8, server.answer_last[0..kept], frame[0..kept]);
        server.answer_last_len = kept;
        server.answer_last_size = frame.len;
        if (server.republish) |next| {
            server.republish = null;
            server.publish(slot_index, next.request_id, next.owner);
        }
    }

    fn on_broken(context: *anyopaque, _: u8, _: []const u8) void {
        const server: *TestServer = @ptrCast(@alignCast(context));
        server.broken += 1;
    }

    fn publish(server: *TestServer, slot_index: u8, request_id: u64, owner: u64) void {
        const request = server.bus.get_slot_request_buf(slot_index).?;
        const len = protocol.build_call(request, request_id, "handle_render", "args").?;
        server.bus.finalize_slot_send(slot_index, @intCast(len), owner);
    }

    fn slots(server: *TestServer) []Slot {
        return &server.bus.region.?.slots;
    }

    fn slot(server: *TestServer, slot_index: u8) *Slot {
        return &server.bus.region.?.slots[slot_index];
    }

    fn assignment(server: *TestServer, slot_index: u8) u64 {
        return @atomicLoad(u64, &server.slot(slot_index).header.assignment, .seq_cst);
    }
};

/// A process's side of a region: its core, and its own buffers.
const TestProcess = struct {
    core: Core,
    buf: [protocol.frame_max]u8 = undefined,
    frame: Frame = undefined,
    answer_buf: [64]u8 = undefined,

    fn create(slots: []Slot, id: u64) !*TestProcess {
        const process = try std.testing.allocator.create(TestProcess);
        process.* = .{ .core = Core.init(slots, id) };
        process.frame = Frame.init(&process.buf);
        return process;
    }

    fn destroy(process: *TestProcess) void {
        std.testing.allocator.destroy(process);
    }

    /// One slot's look, with what it found there.
    fn take(process: *TestProcess, index: u8) Core.SlotTaken {
        return process.core.slot_take(index, &process.frame);
    }

    /// The answer "ok", built in the process's own memory.
    fn answer(process: *TestProcess, call: Call) !void {
        const len = protocol.build_result(&process.answer_buf, call.request_id, .success, "ok").?;
        try std.testing.expectEqual(
            Finished.ok,
            process.core.finish(call.ticket, process.answer_buf[0..len]),
        );
    }

    fn finish_nothing(process: *TestProcess, call: Call) !void {
        try std.testing.expectEqual(Finished.ok, process.core.finish(call.ticket, &.{}));
    }
};

test "rule H: publish, answer, publish again on one slot" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 7);
    defer p.destroy();

    // 1. Frame, length; owner = P; assignment = 128. Before the
    // last store P would read 0; after it, its own.
    try std.testing.expectEqual(Core.SlotTaken.none, p.take(0));
    server.publish(0, 41, p.core.process);
    try std.testing.expectEqual(@as(u64, 128), server.assignment(0));
    try std.testing.expect(!server.bus.slot_available(0));

    // 2. P loads 128, owner P, 128 again: its own. It copies and checks.
    const call = p.take(0).call;
    try std.testing.expectEqual(@as(u64, 128), p.core.assignment_of(call.ticket));
    try std.testing.expectEqual(@as(u8, 0), call.ticket.slot());
    try std.testing.expectEqual(@as(u64, 41), call.request_id);
    try std.testing.expectEqual(@as(u64, 128), p.core.holders[0].seen);
    // The copy is the process's own memory, not the request area.
    try std.testing.expect(call.frame.ptr == &p.buf);
    // The server, polling before done, reads nothing.
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 0), server.answers);

    // 3. Answer, length; done = 128.
    try p.answer(call);
    try std.testing.expectEqual(@as(u64, 128), server.slot(0).header.done);

    // 4. The server loads done 128: copies, checks; assignment = 0; the
    // callback gets the copy. 5. It publishes at once: 256.
    server.republish = .{ .owner = p.core.process, .request_id = 42 };
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u64, 256), server.assignment(0));

    // P: 256 is new; it takes it.
    const again = p.take(0).call;
    try std.testing.expectEqual(@as(u64, 256), p.core.assignment_of(again.ticket));
    try std.testing.expectEqual(@as(u64, 42), again.request_id);
    try std.testing.expectEqual(Core.SlotTaken.none, p.take(0));
}

test "rule H: a CALL given up keeps its slot from the next CALL until done" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 7);
    defer p.destroy();

    const r = try TestProcess.create(server.slots(), 8);
    defer r.destroy();

    // Both orders of P's finish: with its answer (it ran), with nothing
    // (it saw the cancellation first).
    for ([_]bool{ true, false }, 0..) |ran, round| {
        const request_id: u64 = 51 + 10 * round;
        // 1. Published for P; the client closes: cancel = g.
        server.publish(0, request_id, p.core.process);
        const assignment = server.assignment(0);
        const call: ?Call = if (ran) p.take(0).call else null;
        server.bus.release(0);
        try std.testing.expectEqual(assignment, server.slot(0).header.cancel);
        try std.testing.expect(server.bus.slot_abandoned(0));
        // No new CALL can have the slot before done.
        try std.testing.expect(!server.bus.slot_available(0));
        server.bus.poll_responses();
        try std.testing.expect(!server.bus.slot_available(0));
        // R sees another's.
        try std.testing.expectEqual(Core.SlotTaken.other, r.take(0));

        // 2. P finishes.
        if (call) |taken| {
            try std.testing.expectEqual(Stopped.stopped, p.core.stopped(taken.ticket));
            try p.answer(taken);
        } else {
            try std.testing.expectEqual(Core.SlotTaken{ .refused = .cancelled }, p.take(0));
        }
        try std.testing.expectEqual(assignment, server.slot(0).header.done);

        // 3. done == g: nothing read; assignment = 0.
        server.bus.poll_responses();
        try std.testing.expectEqual(@as(u32, 0), server.answers);
        try std.testing.expectEqual(@as(u32, 0), server.broken);
        try std.testing.expectEqual(@as(u64, 0), server.assignment(0));
        try std.testing.expect(server.bus.slot_available(0));

        // 4. Published for R: P finds it is not its own; R takes it.
        server.publish(0, request_id + 1, r.core.process);
        try std.testing.expectEqual(Core.SlotTaken.other, p.take(0));
        const call_r = r.take(0).call;
        try std.testing.expectEqual(request_id + 1, call_r.request_id);
        try r.answer(call_r);
        server.bus.poll_responses();
        try std.testing.expectEqual(@as(u32, 1), server.answers);
        server.answers = 0;
    }
}

test "rule H, the stale writer: a process late on a CALL given up cannot answer another's" {
    // The stale writer, before rule H: Q runs a CALL, the client
    // closes, and on the sequence protocol the slot went at once to R;
    // Q's late answer then stood where R's was read, R's answer was
    // lost, and R, which did nothing wrong, was killed at the time limit. Under rule H the
    // slot stays Q's until Q stores done, so R's CALL is published only
    // after Q's last store, and the answer read is R's.
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const q = try TestProcess.create(server.slots(), 7);
    defer q.destroy();

    const r = try TestProcess.create(server.slots(), 8);
    defer r.destroy();

    server.publish(0, 61, q.core.process);
    const call_q = q.take(0).call;
    server.bus.release(0);
    // The server cannot publish R's CALL here: the slot is Q's.
    try std.testing.expect(!server.bus.slot_available(0));
    // Q answers late: into its own slot, which nobody reads.
    try q.answer(call_q);
    server.bus.poll_responses();
    try std.testing.expect(server.bus.slot_available(0));
    // Now R's.
    server.publish(0, 62, r.core.process);
    const call_r = r.take(0).call;
    try r.answer(call_r);
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u32, 0), server.broken);
    try std.testing.expectEqual(
        @as(u64, 62),
        std.mem.readInt(u64, server.answer_last[1..9], .big),
    );
}

test "rule H, a finished answer that is not whole fails its CALL at once" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 7);
    defer p.destroy();

    // Each but the first is a fault no core stores: planted
    // (`process_fault`), or written over what the core stored.
    const Fault = enum { nothing, short, request_id, length };
    for (std.enums.values(Fault), 1..) |fault, broken| {
        server.publish(1, 70 + broken, p.core.process);
        const call = p.take(1).call;
        const slot = server.slot(1);
        switch (fault) {
            .nothing => try p.finish_nothing(call),
            .short => {
                try p.answer(call);
                slot.header.response_len = answer_header_size - 1;
            },
            .request_id => {
                const other_id = call.request_id + 1;
                const len = protocol.build_result(&p.answer_buf, other_id, .success, "").?;
                process_fault.answer(&p.core, call.ticket, p.answer_buf[0..len]);
            },
            .length => {
                try p.answer(call);
                slot.header.response_len = protocol.frame_max + 1;
            },
        }
        server.bus.poll_responses();
        try std.testing.expectEqual(@as(u32, @intCast(broken)), server.broken);
        try std.testing.expectEqual(@as(u32, 0), server.answers);
        // Reclaimed: the process said it had finished.
        try std.testing.expect(server.bus.slot_available(1));
    }
}

test "take: each step's refusal, finished with nothing where the slot is this process's" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 7);
    defer p.destroy();

    const slot = server.slot(0);

    // A slot that has held nothing.
    try std.testing.expectEqual(Core.SlotTaken.none, p.take(0));

    // Another process's: judged, not run, not finished.
    server.publish(0, 80, p.core.process + 1);
    try std.testing.expectEqual(Core.SlotTaken.other, p.take(0));
    try std.testing.expectEqual(server.assignment(0), p.core.holders[0].seen);
    try std.testing.expectEqual(Core.SlotTaken.none, p.take(0));
    try std.testing.expectEqual(@as(u64, 0), slot.header.done);
    server.bus.release(0);
    const other = try TestProcess.create(server.slots(), p.core.process + 1);
    defer other.destroy();

    try std.testing.expectEqual(Core.SlotTaken{ .refused = .cancelled }, other.take(0));
    server.bus.poll_responses();

    // A length past the area, one too short for a CALL, a frame of
    // another kind, a name longer than the frame (by any 16 bits):
    // finished with nothing, and the server's CALL fails.
    const Fault = enum { length, short, tag, name };
    for (std.enums.values(Fault), 1..) |fault, broken| {
        server.publish(0, 80 + broken, p.core.process);
        switch (fault) {
            .length => slot.header.request_len = protocol.frame_max + 1,
            .short => slot.header.request_len = 10,
            .tag => slot.request[0] = @intFromEnum(protocol.CallTag.query_result),
            .name => std.mem.writeInt(u16, slot.request[9..11], 0xFFFF, .big),
        }
        try std.testing.expectEqual(Core.SlotTaken{ .refused = .unreadable }, p.take(0));
        try std.testing.expectEqual(server.assignment(0), slot.header.done);
        try std.testing.expectEqual(@as(u32, 0), slot.header.response_len);
        server.bus.poll_responses();
        try std.testing.expectEqual(@as(u32, @intCast(broken)), server.broken);
    }

    // The once-only guard: a new assignment of the request id run last.
    server.publish(0, 90, p.core.process);
    try p.answer(p.take(0).call);
    server.bus.poll_responses();
    server.publish(0, 90, p.core.process);
    try std.testing.expectEqual(Core.SlotTaken{ .refused = .ran_already }, p.take(0));
    server.bus.poll_responses();

    // Cancelled before it ran.
    server.publish(0, 91, p.core.process);
    server.bus.release(0);
    try std.testing.expectEqual(Core.SlotTaken{ .refused = .cancelled }, p.take(0));
    server.bus.poll_responses();
    try std.testing.expect(server.bus.slot_available(0));
}

test "rule H, a process gone holds its slot until its reap, and one that finished does not" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 7);
    defer p.destroy();

    // Gone before done: held through its release, free at its reap.
    server.publish(0, 100, p.core.process);
    _ = p.take(0).call;
    const gone = server.bus.process_gone(p.core.process);
    try std.testing.expect(gone.isSet(0));
    server.bus.release(0);
    try std.testing.expect(server.bus.slot_held(0));
    server.bus.poll_responses();
    try std.testing.expect(!server.bus.slot_available(0));
    server.bus.process_reaped(p.core.process);
    try std.testing.expect(server.bus.slot_available(0));
    try std.testing.expectEqual(@as(u64, 0), server.assignment(0));

    // Gone after done: it stores nothing more; free at the release.
    server.publish(1, 101, p.core.process);
    try p.answer(p.take(1).call);
    try std.testing.expect(server.bus.process_gone(p.core.process).count() == 0);
    server.bus.poll_responses();
    // Its answer is not read: the server gave up on it.
    try std.testing.expectEqual(@as(u32, 0), server.answers);
    try std.testing.expect(!server.bus.slot_available(1));
    server.bus.release(1);
    try std.testing.expect(server.bus.slot_available(1));
}

test "rule H, the CALL's limit runs per bus slot, through its give-up" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const limit = 10;
    server.bus.ticks_set(5);
    server.publish(0, 110, 7);
    server.bus.ticks_set(9);
    server.bus.release(0);
    try std.testing.expect(!server.bus.overdue(0, limit));
    server.bus.ticks_set(14);
    try std.testing.expect(!server.bus.overdue(0, limit));
    server.bus.ticks_set(15);
    try std.testing.expect(server.bus.overdue(0, limit));
    // Its kill asked: gone, the limit is not passed again.
    _ = server.bus.process_gone(7);
    try std.testing.expect(!server.bus.overdue(0, limit));
    try std.testing.expectEqual(@as(u8, 1), server.bus.slots_held_by(7));
    server.bus.process_reaped(7);
    try std.testing.expectEqual(@as(u8, 0), server.bus.slots_held_by(7));
}

// ---------------------------------------------------------------------
// The worker region: the server's side (`worker_dispatch.zig`) and this
// one together, 2.2's tables step by step.
// ---------------------------------------------------------------------

const TestWorkers = @import("worker_dispatch.zig").WorkerDispatchType(2);
const test_worker_timeout_ticks: u32 = 3000;
const test_worker_grace_ticks: u32 = 500;

/// A storage that no test here should ask: a stopped run's QUERY is not
/// read.
const TestNoStorage = struct {
    pub const QueryMode = enum { query, query_all };
    raw_fault: protocol.SqlFault = .sql,

    pub fn raw_error(_: anytype) []const u8 {
        return "the test storage refused it";
    }

    pub fn query_raw_worker(
        _: *const TestNoStorage,
        _: []const u8,
        _: []const u8,
        _: u8,
        _: QueryMode,
        _: []u8,
    ) ?[]const u8 {
        @panic("TestNoStorage: a QUERY the server should not have read");
    }
};

/// Answers each query with no columns and no rows.
const TestEmptyStorage = struct {
    pub const QueryMode = enum { query, query_all };
    raw_fault: protocol.SqlFault = .sql,
    queries: *u32,
    pub fn raw_error(_: anytype) []const u8 {
        return "the test storage refused it";
    }

    pub fn query_raw_worker(
        storage: *const TestEmptyStorage,
        _: []const u8,
        _: []const u8,
        _: u8,
        _: QueryMode,
        out: []u8,
    ) ?[]const u8 {
        storage.queries.* += 1;
        @memset(out[0..6], 0);
        return out[0..6];
    }
};

/// A worker process's side of the worker region: its core, and its own
/// buffers.
const TestWorker = struct {
    core: Core,
    buf: [protocol.frame_max]u8 = undefined,
    frame: Frame = undefined,
    query_buf: [64]u8 = undefined,
    result_buf: [64]u8 = undefined,

    fn create(slots: []Slot, id: u64) !*TestWorker {
        const worker = try std.testing.allocator.create(TestWorker);
        worker.* = .{ .core = Core.init(slots, id) };
        worker.frame = Frame.init(&worker.buf);
        return worker;
    }

    fn destroy(worker: *TestWorker) void {
        std.testing.allocator.destroy(worker);
    }

    fn take(worker: *TestWorker, index: u8) Core.SlotTaken {
        return worker.core.slot_take(index, &worker.frame);
    }

    /// Its k-th QUERY, `SELECT 1` of every row, with query id k - 1.
    fn query(worker: *TestWorker, call: Call, k: u64) Stood {
        return worker.core.query(call.ticket, worker.query_frame(call.request_id, k));
    }

    fn query_frame(worker: *TestWorker, request_id: u64, k: u64) []const u8 {
        const sql = "SELECT 1";
        var payload: [2 + 2 + sql.len + 2]u8 = undefined;
        std.mem.writeInt(u16, payload[0..2], @intCast(k - 1), .big);
        std.mem.writeInt(u16, payload[2..4], sql.len, .big);
        stdx.copy_disjoint(.exact, u8, payload[4..][0..sql.len], sql);
        payload[4 + sql.len] = @intFromEnum(protocol.QueryMode.query_all);
        payload[5 + sql.len] = 0;
        const tag = @intFromEnum(protocol.CallTag.query);
        const len = frame_write(&worker.query_buf, tag, request_id, &payload);
        return worker.query_buf[0..len];
    }

    /// One look for the answer to the QUERY that stands. It is copied
    /// over the CALL: a test keeps what it needs of the CALL by value.
    fn reply(worker: *TestWorker, call: Call) Reply {
        return worker.core.reply(call.ticket, &worker.frame);
    }

    /// A RESULT that names nothing, built in the worker's own memory.
    fn result_frame(worker: *TestWorker, request_id: u64) []const u8 {
        var payload: [3]u8 = undefined;
        const payload_len = protocol.build_worker_result(&payload, .none);
        const tag = @intFromEnum(protocol.CallTag.result);
        const len = frame_write(&worker.result_buf, tag, request_id, payload[0..payload_len]);
        return worker.result_buf[0..len];
    }

    fn finish(worker: *TestWorker, call: Call) !void {
        const result = worker.result_frame(call.request_id);
        try std.testing.expectEqual(Finished.ok, worker.core.finish(call.ticket, result));
    }

    fn finish_nothing(worker: *TestWorker, call: Call) !void {
        try std.testing.expectEqual(Finished.ok, worker.core.finish(call.ticket, &.{}));
    }
};

const TestWorkersServer = struct {
    wd: TestWorkers,
    tick: u32 = 0,

    fn init() TestWorkersServer {
        return .{ .wd = TestWorkers.init_test() };
    }

    fn deinit(server: *TestWorkersServer) void {
        server.wd.deinit_test();
    }

    fn dispatch(server: *TestWorkersServer, owner: u64, op: u64) u8 {
        const index = server.wd.acquire_slot().?;
        const tick = server.tick;
        const timeout = test_worker_timeout_ticks;
        server.wd.dispatch(index, "w", "", .{ .op = op, .index = 0 }, owner, tick, timeout);
        return index;
    }

    fn slots(server: *TestWorkersServer) []Slot {
        return &server.wd.region.?.slots;
    }

    fn slot(server: *TestWorkersServer, index: u8) *Slot {
        return &server.wd.region.?.slots[index];
    }

    /// The run's deadline passes: it is stopped, `cancel = g`.
    fn stop(server: *TestWorkersServer, index: u8) void {
        server.tick +%= test_worker_timeout_ticks;
        const entry = server.wd.expire_past_deadline(server.tick).?;
        assert(server.wd.entry_index(entry) == index);
        server.wd.stop(entry, server.tick, test_worker_grace_ticks);
    }

    fn poll(server: *TestWorkersServer, storage: anytype) void {
        server.wd.poll_completions(storage, server.tick);
        server.wd.invariants();
    }

    /// The stopped run's process has finished: the slot is the server's,
    /// and freed with no kill asked, at its grace or after.
    fn settled_expect(server: *TestWorkersServer, index: u8, owner: u64) !void {
        server.poll(&TestNoStorage{});
        try std.testing.expect(server.wd.take_completed() == null);
        const settled = server.wd.take_settled().?;
        try std.testing.expectEqual(index, server.wd.entry_index(settled));
        const assignment = @atomicLoad(u64, &server.slot(index).header.assignment, .seq_cst);
        try std.testing.expectEqual(@as(u64, 0), assignment);
        // Nothing of an answer read (I8).
        try std.testing.expectEqual(@as(u16, 0), settled.result_len);
        server.wd.release(settled);
        try std.testing.expect(server.wd.idle(owner));
        const later = server.tick +% 2 * test_worker_grace_ticks;
        try std.testing.expect(server.wd.stop_overdue(later) == null);
        server.wd.invariants();
    }
};

test "rule H, worker region: a run with one query, step by step" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x31);
    defer w.destroy();

    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };

    // 1. CALL, owner = W, assignment = g; W takes it, once.
    const index = server.dispatch(w.core.process, 1);
    const slot = server.slot(index);
    const call = w.take(index).call;
    try std.testing.expectEqual(Core.SlotTaken.none, w.take(index));
    // 2. db.query: QUERY, length; turn = g + 1; W waits.
    try std.testing.expectEqual(Stood.ok, w.query(call, 1));
    try std.testing.expectEqual(w.core.assignment_of(call.ticket) + 1, slot.header.turn);
    try std.testing.expectEqual(Reply.waiting, w.reply(call));
    // 3. The server loads turn g + 1: runs the query; reply = g + 1. W
    // copies, checks, returns its rows.
    server.poll(&storage);
    try std.testing.expectEqual(@as(u32, 1), queries);
    try std.testing.expectEqual(w.core.assignment_of(call.ticket) + 1, slot.header.reply);
    const answer = w.reply(call).answer;
    try std.testing.expect(answer.ptr == &w.buf);
    try std.testing.expectEqual(@as(usize, protocol.query_result_header_size + 6), answer.len);
    // 4. turn is still g + 1, and the server expects g + 2: nothing.
    server.poll(&storage);
    try std.testing.expectEqual(@as(u32, 1), queries);
    // The function returns: RESULT, length; done = g.
    try w.finish(call);
    try std.testing.expectEqual(w.core.assignment_of(call.ticket), slot.header.done);
    // 5. The server loads done g: copies, checks, completes; assignment = 0.
    server.poll(&storage);
    const entry = server.wd.take_completed().?;
    // It named nothing, which is a failed run.
    try std.testing.expectEqual(TestWorkers.Entry.ResultKind.failed, entry.result_kind);
    try std.testing.expectEqual(@as(u64, 0), slot.header.assignment);
    server.wd.release(entry);
    // assignment is 0: nothing to run.
    try std.testing.expectEqual(Core.SlotTaken.none, w.take(index));
}

test "rule H, worker region, the stop table: it had not taken the CALL" {
    // It takes it at its next poll, loads cancel, runs nothing, finishes
    // with nothing; the server settles on done == g. No kill.
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x32);
    defer w.destroy();

    const index = server.dispatch(w.core.process, 2);
    server.stop(index);
    server.poll(&TestNoStorage{});
    try std.testing.expect(server.wd.take_settled() == null);
    try std.testing.expectEqual(Core.SlotTaken{ .refused = .cancelled }, w.take(index));
    try server.settled_expect(index, w.core.process);
}

test "rule H, worker region, the stop table: it was running and had stored nothing" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x33);
    defer w.destroy();

    const index = server.dispatch(w.core.process, 3);
    const slot = server.slot(index);
    const call = w.take(index).call;
    try std.testing.expectEqual(Stopped.ok, w.core.stopped(call.ticket));
    server.stop(index);
    // ctx.signal.stopped(), or its next db.query refused.
    try std.testing.expectEqual(Stopped.stopped, w.core.stopped(call.ticket));
    try std.testing.expectEqual(Stood.stopped, w.query(call, 1));
    try std.testing.expectEqual(@as(u64, 0), slot.header.turn);
    server.poll(&TestNoStorage{});
    try std.testing.expect(server.wd.take_settled() == null);
    try w.finish_nothing(call);
    try server.settled_expect(index, w.core.process);
}

test "rule H, worker region, the stop table: inside a QUERY's write, or its QUERY unread" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x34);
    defer w.destroy();

    for ([_]bool{ true, false }, 4..) |inside, op| {
        const index = server.dispatch(w.core.process, op);
        const slot = server.slot(index);
        const call = w.take(index).call;
        if (inside) {
            // The stop lands between the query's load of `cancel` and its
            // store of `turn`: it completes the write. One thread cannot
            // stop inside the core's call, so the stores are made by hand
            // after the stop, with no look at `cancel` (`process_fault`):
            // what the server finds is the same.
            try std.testing.expectEqual(Stopped.ok, w.core.stopped(call.ticket));
            server.stop(index);
            process_fault.query(&w.core, call.ticket, w.query_frame(call.request_id, 1));
            try std.testing.expectEqual(w.core.assignment_of(call.ticket) + 1, slot.header.turn);
        } else {
            try std.testing.expectEqual(Stood.ok, w.query(call, 1));
            server.stop(index);
        }
        // The QUERY is not read (the storage would stop the test); the
        // wait ends "stopped"; the function returns; nothing.
        server.poll(&TestNoStorage{});
        try std.testing.expectEqual(@as(u64, 0), slot.header.reply);
        try std.testing.expectEqual(Reply.stopped, w.reply(call));
        try w.finish_nothing(call);
        try server.settled_expect(index, w.core.process);
    }
}

test "rule H, worker region, the stop table: its QUERY answered, the answer not yet taken" {
    // Its wait ends on cancel or on reply, whichever it loads first; it
    // finishes with nothing or with a RESULT; the RESULT is not read.
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x35);
    defer w.destroy();

    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    for ([_]bool{ true, false }, 6..) |reply_first, op| {
        const index = server.dispatch(w.core.process, op);
        const slot = server.slot(index);
        const call = w.take(index).call;
        try std.testing.expectEqual(Stood.ok, w.query(call, 1));
        server.poll(&storage);
        try std.testing.expectEqual(w.core.assignment_of(call.ticket) + 1, slot.header.reply);
        if (reply_first) {
            // It loaded reply before the stop landed.
            _ = w.reply(call).answer;
            server.stop(index);
            try w.finish(call);
        } else {
            server.stop(index);
            // Both stand; it looks at cancel first.
            try std.testing.expectEqual(Reply.stopped, w.reply(call));
            try w.finish_nothing(call);
        }
        try server.settled_expect(index, w.core.process);
    }
}

test "rule H, worker region, the stop table: it had stored its RESULT" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x36);
    defer w.destroy();

    const index = server.dispatch(w.core.process, 8);
    try w.finish(w.take(index).call);
    // The deadline passes before the server's next look: done == g
    // already; reclaimed, and the RESULT is not read.
    server.stop(index);
    try server.settled_expect(index, w.core.process);
}

test "rule H, worker region, the stop table: its function never returns" {
    // Killed at the grace; gone at its close; reclaimed at its reap.
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x37);
    defer w.destroy();

    const index = server.dispatch(w.core.process, 9);
    const slot = server.slot(index);
    const call = w.take(index).call;
    server.stop(index);
    const stop_tick = server.tick;
    try std.testing.expect(server.wd.stop_overdue(stop_tick + test_worker_grace_ticks - 1) == null);
    const overdue = server.wd.stop_overdue(stop_tick + test_worker_grace_ticks).?;
    try std.testing.expect(overdue.kill_asked);
    server.wd.end_lost(server.wd.entry_of(w.core.process).?);
    try std.testing.expectEqual(TestWorkers.Entry.State.gone, server.wd.entries[index].state);
    // Not reaped: it still holds the slot, and may still store into it.
    try std.testing.expectEqual(w.core.assignment_of(call.ticket), slot.header.assignment);
    try std.testing.expect(server.wd.acquire_slot().? != index);
    server.wd.process_reaped(w.core.process);
    try std.testing.expectEqual(@as(u64, 0), slot.header.assignment);
    try std.testing.expect(server.wd.idle(w.core.process));
    server.wd.invariants();
}

test "rule H, worker region: the next run on a slot is not answered by the last run's process" {
    // W's run is stopped and settles; the slot goes to V. W, finished,
    // can store nothing: its next take finds V's.
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x38);
    defer w.destroy();

    const v = try TestWorker.create(server.slots(), 0x39);
    defer v.destroy();

    const index = server.dispatch(w.core.process, 10);
    const call_w = w.take(index).call;
    try std.testing.expectEqual(Stood.ok, w.query(call_w, 1));
    server.stop(index);
    try std.testing.expectEqual(Reply.stopped, w.reply(call_w));
    try w.finish_nothing(call_w);
    try server.settled_expect(index, w.core.process);

    try std.testing.expectEqual(index, server.dispatch(v.core.process, 11));
    try std.testing.expectEqual(Core.SlotTaken.other, w.take(index));
    const call_v = v.take(index).call;
    try std.testing.expect(
        v.core.assignment_of(call_v.ticket) != w.core.assignment_of(call_w.ticket),
    );
    // W's turn and done stand in the slot, of its own number: nothing.
    server.poll(&TestNoStorage{});
    try std.testing.expectEqual(TestWorkers.Entry.State.in_flight, server.wd.entries[index].state);
    try v.finish(call_v);
    server.poll(&TestNoStorage{});
    server.wd.release(server.wd.take_completed().?);
}

// ---------------------------------------------------------------------
// The cross-language vectors of the hand-off
// (`packages/vectors/transport_vectors.json`): 2.2's sequences, the
// server's side run for real (`shm_bus.zig`, `worker_dispatch.zig`) and
// the process's side by the functions above, every step written with
// the slot's words after it. An adapter's process side is held to them
// by playing the server's steps into a region of its own (each server
// or fault step stores the server's words it lists and, where given,
// the request area) and running its own for each process step, which
// must end with the process's words (`done`, `turn`, `response_len`)
// and the outcome given.
// ---------------------------------------------------------------------

const Transport = struct {
    out: std.ArrayList(u8),
    steps: u32 = 0,
    cases: u32 = 0,
    /// The request area as the last step left it: a frame of the same
    /// length and other bytes is a new one.
    request: [256]u8 = undefined,
    request_len: u32 = 0,

    fn case_begin(t: *Transport, name: []const u8, region: []const u8) !void {
        if (t.cases > 0) try t.out.appendSlice(",");
        t.cases += 1;
        t.steps = 0;
        t.request_len = 0;
        try t.out.writer().print("\n    {{\"name\": \"{s}\", \"region\": \"{s}\", \"steps\": [", .{
            name, region,
        });
    }

    fn case_end(t: *Transport) !void {
        try t.out.appendSlice("\n    ]}");
    }

    /// One step: `fields` (JSON members), then the request area when
    /// the server wrote a new frame into it, then the slot's words.
    fn step(t: *Transport, slot: anytype, comptime fields: []const u8, args: anytype) !void {
        const writer = t.out.writer();
        if (t.steps > 0) try writer.writeAll(",");
        t.steps += 1;
        try writer.print("\n      {{" ++ fields, args);
        const header = &slot.header;
        // The CRC of protocol 31 and before, which neither side stores, and
        // a process that stays.
        try std.testing.expectEqual(@as(u32, 0), header._request_reserved);
        try std.testing.expectEqual(@as(u32, 0), header.response_last);
        // A length past the area is a fault's, and the area is as it was.
        if (t.request_changed(slot) and header.request_len <= slot.request.len) {
            const request = slot.request[0..header.request_len];
            try writer.print(", \"request\": \"{s}\"", .{std.fmt.fmtSliceHexLower(request)});
            stdx.copy_disjoint(.exact, u8, t.request[0..request.len], request);
        }
        t.request_len = header.request_len;
        try writer.print(", \"words\": {{\"assignment\": \"{d}\", \"owner\": \"{d}\", " ++
            "\"cancel\": \"{d}\", \"reply\": \"{d}\", \"done\": \"{d}\", \"turn\": \"{d}\", " ++
            "\"request_len\": {d}, \"response_len\": {d}}}}}", .{
            header.assignment, header.owner, header.cancel,      header.reply,
            header.done,       header.turn,  header.request_len, header.response_len,
        });
    }

    /// Whether the server wrote another frame into the request area
    /// since the last step.
    fn request_changed(t: *const Transport, slot: anytype) bool {
        const len = slot.header.request_len;
        if (len != t.request_len) return true;
        if (len > slot.request.len) return false;
        return !std.mem.eql(u8, slot.request[0..len], t.request[0..len]);
    }

    fn take(t: *Transport, slot: anytype, process: u64, taken: Core.SlotTaken) !void {
        switch (taken) {
            .call => |call| try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                "\"do\": \"take\", \"outcome\": \"run\", \"request_id\": \"{d}\"", .{
                process,
                call.request_id,
            }),
            .refused => |why| try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                "\"do\": \"take\", \"outcome\": \"finished_{s}\"", .{ process, @tagName(why) }),
            .none, .other => try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                "\"do\": \"take\", \"outcome\": \"{s}\"", .{ process, @tagName(taken) }),
        }
    }

    /// The process's answer, as it wrote it into the answer area.
    fn answered(t: *Transport, slot: anytype, process: u64) !void {
        const response = slot.response[0..slot.header.response_len];
        try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", \"do\": \"answer\", " ++
            "\"response\": \"{s}\"", .{ process, std.fmt.fmtSliceHexLower(response) });
    }

    fn requests_poll(t: *Transport, server: *TestServer) !void {
        const answers = server.answers;
        const broken = server.broken;
        server.bus.poll_responses();
        const outcome = if (server.answers > answers)
            "answered"
        else if (server.broken > broken) "failed" else "nothing";
        try t.step(server.slot(0), "\"by\": \"server\", \"do\": \"poll\", \"outcome\": \"{s}\", " ++
            "\"available\": {}", .{ outcome, server.bus.slot_available(0) });
    }

    fn requests_publish(t: *Transport, server: *TestServer, request_id: u64, owner: u64) !void {
        server.publish(0, request_id, owner);
        try t.step(server.slot(0), "\"by\": \"server\", \"do\": \"publish\", \"available\": {}", .{
            server.bus.slot_available(0),
        });
    }

    fn requests_cancel(t: *Transport, server: *TestServer) !void {
        server.bus.release(0);
        try t.step(server.slot(0), "\"by\": \"server\", \"do\": \"cancel\", \"available\": {}", .{
            server.bus.slot_available(0),
        });
    }

    fn workers_poll(t: *Transport, server: *TestWorkersServer, index: u8, storage: anytype) !void {
        server.poll(storage);
        var outcome: []const u8 = "nothing";
        if (server.wd.take_completed()) |entry| {
            outcome = "completed";
            server.wd.release(entry);
        } else if (server.wd.take_settled()) |entry| {
            outcome = "settled";
            server.wd.release(entry);
        }
        const slot = server.slot(index);
        if (std.mem.eql(u8, outcome, "nothing") and slot.header.reply != 0 and
            slot.header.reply == slot.header.turn and t.request_changed(slot))
        {
            outcome = "query_answered";
        }
        try t.step(slot, "\"by\": \"server\", \"do\": \"poll\", \"outcome\": \"{s}\"", .{outcome});
    }
};

const RequestsCase = enum {
    answer_publish_again,
    cancelled_untaken,
    cancelled_running,
    unreadable_length,
    unreadable_short,
    unreadable_tag,
    ran_already,
    finished_nothing,
    gone,

    fn name(case: RequestsCase) []const u8 {
        return switch (case) {
            .answer_publish_again => "publish, answer, publish again",
            .cancelled_untaken => "given up before it was taken: not run, finished with nothing",
            .cancelled_running => "given up while it ran: its answer is not read, " ++
                "the slot then another's",
            .unreadable_length => "a CALL it cannot read: a length past the area",
            .unreadable_short => "a CALL it cannot read: too short for its header",
            .unreadable_tag => "a CALL it cannot read: a frame that is not a CALL",
            .ran_already => "the request id it ran last: not run again, finished with nothing",
            .finished_nothing => "finished with nothing after it ran: the CALL fails at once",
            .gone => "its process gone before done: the slot is held until the reap",
        };
    }
};

/// Each case on a region of its own, as a server makes it, and
/// processes that start with it.
fn transport_requests(t: *Transport) !void {
    for (std.enums.values(RequestsCase)) |case| {
        var server: TestServer = .{};
        server.create();
        defer server.bus.deinit();

        const p = try TestProcess.create(server.slots(), 7);
        defer p.destroy();

        const r = try TestProcess.create(server.slots(), 8);
        defer r.destroy();

        const slot = server.slot(0);
        try t.case_begin(case.name(), "requests");
        try t.requests_publish(&server, 41, p.core.process);
        switch (case) {
            .answer_publish_again => {
                const call = p.take(0).call;
                try t.take(slot, p.core.process, .{ .call = call });
                try t.requests_poll(&server);
                try p.answer(call);
                try t.answered(slot, p.core.process);
                server.republish = .{ .owner = p.core.process, .request_id = 42 };
                try t.requests_poll(&server);
                const again = p.take(0).call;
                try t.take(slot, p.core.process, .{ .call = again });
                try t.take(slot, p.core.process, p.take(0));
                try p.answer(again);
                try t.answered(slot, p.core.process);
                try t.requests_poll(&server);
            },
            .cancelled_untaken => {
                try t.requests_cancel(&server);
                try t.take(slot, r.core.process, r.take(0));
                try t.take(slot, p.core.process, p.take(0));
                try t.requests_poll(&server);
            },
            .cancelled_running => {
                const late = p.take(0).call;
                try t.take(slot, p.core.process, .{ .call = late });
                try t.requests_cancel(&server);
                try p.answer(late);
                try t.answered(slot, p.core.process);
                try t.requests_poll(&server);
                try t.requests_publish(&server, 42, r.core.process);
                try t.take(slot, p.core.process, p.take(0));
                const call_r = r.take(0).call;
                try t.take(slot, r.core.process, .{ .call = call_r });
                try r.answer(call_r);
                try t.answered(slot, r.core.process);
                try t.requests_poll(&server);
            },
            .unreadable_length, .unreadable_short, .unreadable_tag => {
                switch (case) {
                    .unreadable_length => slot.header.request_len = protocol.frame_max + 1,
                    .unreadable_short => slot.header.request_len = 10,
                    .unreadable_tag => {
                        slot.request[0] = @intFromEnum(protocol.CallTag.query_result);
                    },
                    else => unreachable,
                }
                try t.step(slot, "\"by\": \"fault\", \"do\": \"{s}\"", .{@tagName(case)});
                try t.take(slot, p.core.process, p.take(0));
                try t.requests_poll(&server);
            },
            .ran_already => {
                const first = p.take(0).call;
                try t.take(slot, p.core.process, .{ .call = first });
                try p.answer(first);
                try t.answered(slot, p.core.process);
                try t.requests_poll(&server);
                try t.requests_publish(&server, 41, p.core.process);
                try t.take(slot, p.core.process, p.take(0));
                try t.requests_poll(&server);
            },
            .finished_nothing => {
                const nothing = p.take(0).call;
                try t.take(slot, p.core.process, .{ .call = nothing });
                try p.finish_nothing(nothing);
                try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                    "\"do\": \"finish_nothing\"", .{p.core.process});
                try t.requests_poll(&server);
            },
            .gone => {
                try t.take(slot, p.core.process, p.take(0));
                _ = server.bus.process_gone(p.core.process);
                try t.step(slot, "\"by\": \"server\", \"do\": \"process_gone\", " ++
                    "\"available\": {}", .{
                    server.bus.slot_available(0),
                });
                try t.requests_cancel(&server);
                try t.requests_poll(&server);
                server.bus.process_reaped(p.core.process);
                try t.step(slot, "\"by\": \"server\", \"do\": \"process_reaped\", " ++
                    "\"available\": {}", .{server.bus.slot_available(0)});
            },
        }
        try t.case_end();
    }
}

fn transport_workers(t: *Transport) !void {
    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const Stop = enum { none, untaken, running, query_unread, query_answered, result_stored };
    for (std.enums.values(Stop), 1..) |stop, op| {
        var server = TestWorkersServer.init();
        defer server.deinit();

        const w = try TestWorker.create(server.slots(), 0x31);
        defer w.destroy();

        try t.case_begin(switch (stop) {
            .none => "a worker's run with one query, step by step",
            .untaken => "stopped before it took the CALL: not run, finished with nothing",
            .running => "stopped while it ran and had stored nothing: its query is refused",
            .query_unread => "stopped with its QUERY unread: the QUERY is not read",
            .query_answered => "stopped with its QUERY answered and the answer not taken",
            .result_stored => "stopped after it stored its RESULT: the RESULT is not read",
        }, "workers");
        const index = server.dispatch(w.core.process, op);
        const slot = server.slot(index);
        try t.step(slot, "\"by\": \"server\", \"do\": \"publish\"", .{});
        if (stop == .untaken) {
            server.stop(index);
            try t.step(slot, "\"by\": \"server\", \"do\": \"cancel\"", .{});
            try t.take(slot, w.core.process, w.take(index));
            try t.workers_poll(&server, index, &TestNoStorage{});
            try t.case_end();
            continue;
        }
        const call = w.take(index).call;
        try t.take(slot, w.core.process, .{ .call = call });
        if (stop == .running) {
            server.stop(index);
            try t.step(slot, "\"by\": \"server\", \"do\": \"cancel\"", .{});
        }
        var stood: Stood = .stopped;
        if (stop != .result_stored) {
            stood = w.query(call, 1);
            try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", \"do\": \"query\", " ++
                "\"k\": 1, \"query\": \"{s}\", \"outcome\": \"{s}\"", .{
                w.core.process,
                std.fmt.fmtSliceHexLower(w.query_frame(call.request_id, 1)),
                // The vectors' word for a QUERY that stands.
                if (stood == .ok) "stood" else @tagName(stood),
            });
        }
        if (stop == .query_unread) {
            server.stop(index);
            try t.step(slot, "\"by\": \"server\", \"do\": \"cancel\"", .{});
        }
        if (stop == .none or stop == .query_unread or stop == .query_answered) {
            if (stop == .query_unread) {
                try t.workers_poll(&server, index, &TestNoStorage{});
            } else {
                try t.workers_poll(&server, index, &storage);
            }
        }
        if (stop == .query_answered) {
            server.stop(index);
            try t.step(slot, "\"by\": \"server\", \"do\": \"cancel\"", .{});
        }
        if (stood == .ok) {
            const reply = w.reply(call);
            switch (reply) {
                .answer => |frame| try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                    "\"do\": \"reply\", \"k\": 1, \"query_id\": 0, \"outcome\": \"answer\", " ++
                    "\"answer\": \"{s}\"", .{ w.core.process, std.fmt.fmtSliceHexLower(frame) }),
                else => try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                    "\"do\": \"reply\", \"k\": 1, \"query_id\": 0, \"outcome\": \"{s}\"", .{
                    w.core.process, @tagName(reply),
                }),
            }
        }
        if (stop == .none or stop == .result_stored) {
            if (stop == .none) try t.workers_poll(&server, index, &storage);
            try w.finish(call);
            try t.answered(slot, w.core.process);
            if (stop == .result_stored) {
                server.stop(index);
                try t.step(slot, "\"by\": \"server\", \"do\": \"cancel\"", .{});
            }
        } else {
            try w.finish_nothing(call);
            try t.step(slot, "\"by\": \"process\", \"process\": \"{d}\", " ++
                "\"do\": \"finish_nothing\"", .{w.core.process});
        }
        try t.workers_poll(&server, index, &TestNoStorage{});
        try t.take(slot, w.core.process, w.take(index));
        try t.case_end();
    }
}

test "transport vectors: rule H's sequences, both regions, as committed" {
    var t: Transport = .{ .out = std.ArrayList(u8).init(std.testing.allocator) };
    defer t.out.deinit();

    try t.out.writer().print("{{\n  \"description\": \"Rule H, the hand-off, step by step: the " ++
        "server's side of each region run for real and the process's by the reference process " ++
        "(src/dte/shm_process.zig), the slot's words after every step. A server or fault " ++
        "step stores the server's words (assignment, owner, cancel, reply, request_len) " ++
        "and the request area, where given; a process step is the process's own " ++
        "and must end with its words (done, turn, response_len) and outcome. " ++
        "Outcomes of a take: none (nothing new), other (another process's), run, " ++
        "finished_unreadable, finished_ran_already, finished_cancelled (finished with " ++
        "nothing at " ++
        "the take). Of a server's poll: nothing, answered, failed (the CALL failed at once), " ++
        "query_answered, completed, settled. Every case is on slot 0 of a region of its own of " ++
        "one slot, its areas frame_max bytes; the words are u64 (decimal strings) and u32.\",\n" ++
        "  \"frame_max\": {d},\n  \"cases\": [", .{protocol.frame_max});
    try transport_requests(&t);
    try transport_workers(&t);
    try t.out.appendSlice("\n  ]\n}\n");
    try @import("vectors.zig").check("packages/vectors/transport_vectors.json", .text, t.out.items);
}

/// What a store at `offset` from a region's start does, in a child: the
/// signal that killed it, or null. `.own`: the child maps the region for
/// itself, as a process does. `.inherited`: it uses the map its parent
/// made before the fork.
fn region_store_in_child(
    name: []const u8,
    parent: *const RegionMap,
    whose: enum { own, inherited },
    offset: isize,
) !?u32 {
    const pid = try std.posix.fork();
    if (pid == 0) {
        // The child dies of the fault itself, not through the test
        // runner's handler, which reports to the parent.
        const default: std.posix.Sigaction = .{
            .handler = .{ .handler = std.posix.SIG.DFL },
            .mask = std.posix.empty_sigset,
            .flags = 0,
        };
        std.posix.sigaction(std.posix.SIG.SEGV, &default, null);
        std.posix.sigaction(std.posix.SIG.BUS, &default, null);
        const memory = switch (whose) {
            .own => (RegionMap.open(name, slots_max) catch std.posix.exit(2)).memory,
            .inherited => parent.memory,
        };
        const base: isize = @intCast(@intFromPtr(memory.ptr));
        const at: *volatile u8 = @ptrFromInt(@as(usize, @intCast(base + offset)));
        at.* = 0x5a;
        std.posix.exit(0);
    }
    const result = std.posix.waitpid(pid, 0);
    if (std.posix.W.IFSIGNALED(result.status)) return std.posix.W.TERMSIG(result.status);
    try std.testing.expectEqual(@as(u32, 0), std.posix.W.EXITSTATUS(result.status));
    return null;
}

test "RegionMap: stores fault in what the server writes, past either end, and in a fork's child" {
    // The region as the server makes it, in /dev/shm (Linux) or the
    // system's shared memory (macOS).
    var server: TestServer = .{};
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "framework-region-map-test-{d}", .{
        std.c.getpid(),
    });
    try server.bus.create(name, TestServer.on_frame, TestServer.on_broken, &server);
    defer server.bus.deinit();

    var map = try RegionMap.open(name, slots_max);
    defer map.close();

    try std.testing.expectEqual(@as(usize, TestBus.slot_count), map.slots.len);

    // What the server writes, read through the read-only map.
    server.publish(1, 7, 0x77);
    const slot = &map.slots[1];
    try std.testing.expectEqual(@as(u64, 7), std.mem.readInt(u64, slot.request[1..9], .big));
    try std.testing.expectEqual(
        server.assignment(1),
        @atomicLoad(u64, &slot.header.assignment, .seq_cst),
    );

    const Store = struct {
        fn faults(signal: ?u32) bool {
            return signal == std.posix.SIG.SEGV or signal == std.posix.SIG.BUS;
        }
    };
    const base = @intFromPtr(map.memory.ptr);
    const request: isize = @intCast(@intFromPtr(&slot.request[3]) - base);
    const response: isize = @intCast(@intFromPtr(&slot.response[0]) - base);
    const words: isize = @intCast(@intFromPtr(&slot.header._block[0]) - base);
    const end: isize = @intCast(map.memory.len);

    // A process's own map: the request area and the region's header
    // fault; the answer area and the slot's header block do not.
    try std.testing.expect(Store.faults(try region_store_in_child(name, &map, .own, request)));
    try std.testing.expect(Store.faults(try region_store_in_child(name, &map, .own, 8)));
    try std.testing.expectEqual(
        @as(?u32, null),
        try region_store_in_child(name, &map, .own, response),
    );
    try std.testing.expectEqual(
        @as(?u32, null),
        try region_store_in_child(name, &map, .own, words),
    );

    // The guards: the byte before the region, the byte after it, and the
    // far end of each.
    for ([_]isize{ -1, end, -RegionMap.guard_size, end + RegionMap.guard_size - 1 }) |offset| {
        try std.testing.expect(Store.faults(try region_store_in_child(name, &map, .own, offset)));
    }

    // A fork's child has none of its parent's map: even the answer area,
    // which the parent may write, faults there.
    if (builtin.os.tag == .linux) {
        for ([_]isize{ response, words, request }) |offset| {
            const signal = try region_store_in_child(name, &map, .inherited, offset);
            try std.testing.expect(Store.faults(signal));
        }
    }

    // The read-only map was of a read-only descriptor: it stays so.
    const request_area: []align(std.heap.page_size_min) u8 = @alignCast(
        @constCast(&slot.request),
    );
    try std.testing.expectError(
        error.AccessDenied,
        std.posix.mprotect(request_area, std.posix.PROT.READ | std.posix.PROT.WRITE),
    );
}

// ---------------------------------------------------------------------
// A handler that was given up on, and goes on
// (`docs/plans/adapter-kit.md`, "A known hole"). It was given no address
// in the shared memory: it has its own buffer and a ticket, and the
// ticket is dead from the finish that gave its CALL up. Whatever it
// writes and whenever it hands it in, the CALL that has its slot now is
// answered as if it were not there. In both regions.
//
// Nothing here is decided by timing: one thread takes every step in
// order. (Node's native code is held to the same in
// `src/project_tests_handoff.zig` and `packages/ts/test/worker_slot_test.ts`.)
// ---------------------------------------------------------------------

/// The request region: CALL A, taken and given up, finished with
/// nothing; then CALL B on the same slot, taken. A's handler still has
/// its ticket, and its own buffer.
const TestAbandoned = struct {
    server: TestServer = .{},
    process: *TestProcess,
    slot: *Slot,
    ticket_a: Ticket,
    request_id_a: u64,
    buf_a: [64]u8 = undefined,
    call_b: Call,

    const value_a = "amount=1111";
    const value_b = "amount=2222";

    fn init(abandoned: *TestAbandoned) !void {
        abandoned.server = .{};
        abandoned.server.create();
        const server = &abandoned.server;
        const p = try TestProcess.create(server.slots(), 0x51);
        abandoned.process = p;
        abandoned.slot = server.slot(0);

        server.publish(0, 100, p.core.process);
        const call_a = p.take(0).call;
        abandoned.ticket_a = call_a.ticket;
        abandoned.request_id_a = call_a.request_id;
        server.bus.release(0);
        assert(p.core.stopped(call_a.ticket) == .stopped);
        try p.finish_nothing(call_a);
        server.bus.poll_responses();
        assert(server.bus.slot_available(0));
        assert(server.answers == 0);
        assert(server.broken == 0);

        server.publish(0, 101, p.core.process);
        abandoned.call_b = p.take(0).call;
        assert(abandoned.call_b.ticket != call_a.ticket);
        assert(abandoned.call_b.ticket.slot() == call_a.ticket.slot());
    }

    fn deinit(abandoned: *TestAbandoned) void {
        abandoned.server.bus.deinit();
        abandoned.process.destroy();
    }

    /// A's handler runs on, and hands its answer in: once as it would
    /// have, once under B's request id (the most a handler that knew of
    /// B could try). Both are refused, and nothing of the slot changes.
    fn handler_a_finishes(abandoned: *TestAbandoned) !void {
        const core = &abandoned.process.core;
        const slot = abandoned.slot;
        for ([_]u64{ abandoned.request_id_a, abandoned.call_b.request_id }) |request_id| {
            const header = slot.header;
            const area = checksum(&slot.response);
            const buf = &abandoned.buf_a;
            const len = protocol.build_result(buf, request_id, .success, value_a).?;
            const late = core.finish(abandoned.ticket_a, buf[0..len]);
            try std.testing.expectEqual(Finished.not_held, late);
            try std.testing.expectEqual(Stopped.not_held, core.stopped(abandoned.ticket_a));
            try slot_unchanged_expect(slot, &header, area);
        }
    }

    /// B answers, in its own buffer, and the server takes that answer.
    fn b_answers(abandoned: *TestAbandoned) !void {
        const p = abandoned.process;
        const call_b = abandoned.call_b;
        const len = protocol.build_result(&p.answer_buf, call_b.request_id, .success, value_b).?;
        try std.testing.expectEqual(
            Finished.ok,
            p.core.finish(call_b.ticket, p.answer_buf[0..len]),
        );
    }

    fn b_answer_expect(abandoned: *TestAbandoned) !void {
        const server = &abandoned.server;
        server.bus.poll_responses();
        try std.testing.expectEqual(@as(u32, 1), server.answers);
        try std.testing.expectEqual(@as(u32, 0), server.broken);
        const answer = server.answer_last[0..server.answer_last_len];
        const request_id = std.mem.readInt(u64, answer[1..9], .big);
        try std.testing.expectEqual(abandoned.call_b.request_id, request_id);
        try std.testing.expectEqualStrings(value_b, answer[protocol.result_prefix_size..]);
    }
};

/// A slot's two areas as one number: a test compares it before and after
/// a call that must leave them alone.
fn checksum(area: []const u8) u64 {
    return std.hash.Wyhash.hash(0, area);
}

/// Nothing of the slot was stored: every word, both lengths and the
/// answer area are as they were.
fn slot_unchanged_expect(
    slot: *const Slot,
    header: *const shm_layout.HandoffSlotHeader,
    area: u64,
) !void {
    inline for (.{
        "assignment",  "owner",             "cancel",       "reply",         "done", "turn",
        "request_len", "_request_reserved", "response_len", "response_last",
    }) |word| {
        try std.testing.expectEqual(@field(header, word), @field(slot.header, word));
    }
    try std.testing.expectEqual(area, checksum(&slot.response));
}

test "an abandoned handler that hands its answer in before another CALL's changes nothing" {
    var abandoned: TestAbandoned = undefined;
    try abandoned.init();
    defer abandoned.deinit();

    try abandoned.handler_a_finishes();
    try abandoned.b_answers();
    try abandoned.b_answer_expect();
}

test "an abandoned handler that hands its answer in after another CALL's changes nothing" {
    var abandoned: TestAbandoned = undefined;
    try abandoned.init();
    defer abandoned.deinit();

    try abandoned.b_answers();
    try abandoned.handler_a_finishes();
    try abandoned.b_answer_expect();
}

/// The worker region: run A, taken and stopped, finished with nothing and
/// settled; then run B on the same slot, taken by the same process. A's
/// function still has its ticket, and its own buffer.
const TestAbandonedRun = struct {
    server: TestWorkersServer,
    worker: *TestWorker,
    index: u8,
    slot: *Slot,
    ticket_a: Ticket,
    request_id_a: u64,
    buf_a: [64]u8 = undefined,
    ticket_b: Ticket,
    request_id_b: u64,

    const id_a: u128 = 0x1111;
    const id_b: u128 = 0x2222;

    fn init(abandoned: *TestAbandonedRun) !void {
        abandoned.server = TestWorkersServer.init();
        const server = &abandoned.server;
        const w = try TestWorker.create(server.slots(), 0x52);
        abandoned.worker = w;

        const index = server.dispatch(w.core.process, 20);
        const slot = server.slot(index);
        const call_a = w.take(index).call;
        abandoned.ticket_a = call_a.ticket;
        abandoned.request_id_a = call_a.request_id;
        server.stop(index);
        assert(w.core.stopped(call_a.ticket) == .stopped);
        try w.finish_nothing(call_a);
        try server.settled_expect(index, w.core.process);

        const index_b = server.dispatch(w.core.process, 21);
        assert(index_b == index);
        abandoned.index = index;
        abandoned.slot = slot;
        const call_b = w.take(index).call;
        abandoned.ticket_b = call_b.ticket;
        abandoned.request_id_b = call_b.request_id;
        assert(call_b.ticket != call_a.ticket);
    }

    fn deinit(abandoned: *TestAbandonedRun) void {
        abandoned.server.deinit();
        abandoned.worker.destroy();
    }

    /// A RESULT that names operation 5 for `id`, for the run `request_id`.
    fn result(buf: []u8, request_id: u64, id: u128) []const u8 {
        var payload: [48]u8 = undefined;
        const payload_len = protocol.build_worker_result(&payload, .{ .named = .{
            .operation = 5,
            .id = id,
            .data = "{}",
        } });
        const tag = @intFromEnum(protocol.CallTag.result);
        const len = frame_write(buf, tag, request_id, payload[0..payload_len]);
        return buf[0..len];
    }

    /// A's function runs on: it hands in its RESULT, asks the database,
    /// and looks for an answer, as itself and under B's request id. Each
    /// is refused, and nothing of the slot changes.
    fn function_a_goes_on(abandoned: *TestAbandonedRun) !void {
        const w = abandoned.worker;
        const core = &w.core;
        const slot = abandoned.slot;
        const ticket = abandoned.ticket_a;
        for ([_]u64{ abandoned.request_id_a, abandoned.request_id_b }) |request_id| {
            const header = slot.header;
            const area = checksum(&slot.response);
            const result_a = result(&abandoned.buf_a, request_id, id_a);
            try std.testing.expectEqual(Finished.not_held, core.finish(ticket, result_a));
            const query_a = w.query_frame(request_id, 1);
            try std.testing.expectEqual(Stood.not_held, core.query(ticket, query_a));
            try std.testing.expectEqual(Reply.not_held, core.reply(ticket, &w.frame));
            try std.testing.expectEqual(Stopped.not_held, core.stopped(ticket));
            try slot_unchanged_expect(slot, &header, area);
        }
    }

    fn b_finishes(abandoned: *TestAbandonedRun) !void {
        const w = abandoned.worker;
        const result_b = result(&w.result_buf, abandoned.request_id_b, id_b);
        try std.testing.expectEqual(Finished.ok, w.core.finish(abandoned.ticket_b, result_b));
    }

    fn b_completed_expect(abandoned: *TestAbandonedRun, storage: anytype) !void {
        const server = &abandoned.server;
        server.poll(storage);
        const entry = server.wd.take_completed().?;
        try std.testing.expectEqual(TestWorkers.Entry.RunFailure.none, entry.run_failure);
        try std.testing.expectEqual(TestWorkers.Entry.ResultKind.named, entry.result_kind);
        try std.testing.expectEqual(id_b, entry.result_id);
        server.wd.release(entry);
    }
};

test "an abandoned run that hands its RESULT in before another run's changes nothing" {
    var abandoned: TestAbandonedRun = undefined;
    try abandoned.init();
    defer abandoned.deinit();

    try abandoned.function_a_goes_on();
    try abandoned.b_finishes();
    try abandoned.b_completed_expect(&TestNoStorage{});
}

test "an abandoned run that hands its RESULT in after another run's changes nothing" {
    var abandoned: TestAbandonedRun = undefined;
    try abandoned.init();
    defer abandoned.deinit();

    try abandoned.b_finishes();
    try abandoned.function_a_goes_on();
    try abandoned.b_completed_expect(&TestNoStorage{});
}

test "an abandoned run that goes on while another run's QUERY stands changes nothing" {
    var abandoned: TestAbandonedRun = undefined;
    try abandoned.init();
    defer abandoned.deinit();

    const w = abandoned.worker;
    const query_b = w.query_frame(abandoned.request_id_b, 1);
    try std.testing.expectEqual(Stood.ok, w.core.query(abandoned.ticket_b, query_b));
    try abandoned.function_a_goes_on();

    // B's query is run, and answered; B's RESULT is taken.
    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const server = &abandoned.server;
    server.poll(&storage);
    try std.testing.expectEqual(@as(u32, 1), queries);
    try std.testing.expect(server.wd.take_cut_short() == null);
    try std.testing.expect(w.core.reply(abandoned.ticket_b, &w.frame) == .answer);
    try abandoned.function_a_goes_on();
    try abandoned.b_finishes();
    try abandoned.b_completed_expect(&storage);
}

// ---------------------------------------------------------------------
// Which call may follow which (`docs/internal/sidecar-protocol.md`, "The
// core's calls"): every wrong order has its status, and stores nothing.
// ---------------------------------------------------------------------

test "a ticket that is none, invented, past the region or finished reaches nothing" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 0x61);
    defer p.destroy();

    server.publish(0, 300, p.core.process);
    const call = p.take(0).call;
    const held: u64 = @intFromEnum(call.ticket);
    const slot = server.slot(0);
    const answer_len = protocol.build_result(&p.answer_buf, 300, .success, "ok").?;
    const answer = p.answer_buf[0..answer_len];

    const tickets = [_]u64{
        0, // none
        1, // slot 1, no number
        slots_max - 1, // the last index, no number
        held + 1, // this number, another slot of the region
        held + TestBus.slot_count, // this number, a slot past the region
        held + slots_max - 1, // this number, the last index a ticket can name
        held + slots_max, // the next number, not given yet
        held - slots_max, // the number before, which no take gave
        shm_layout.assignment_first, // the slot's assignment, which is no ticket
        std.math.maxInt(u64),
    };
    for (tickets) |number| {
        const ticket: Ticket = @enumFromInt(number);
        const header = slot.header;
        const area = checksum(&slot.response);
        try std.testing.expectEqual(Finished.not_held, p.core.finish(ticket, answer));
        try std.testing.expectEqual(Finished.not_held, p.core.finish(ticket, &.{}));
        try std.testing.expectEqual(Stood.not_held, p.core.query(ticket, answer));
        try std.testing.expectEqual(Reply.not_held, p.core.reply(ticket, &p.frame));
        try std.testing.expectEqual(Stopped.not_held, p.core.stopped(ticket));
        try slot_unchanged_expect(slot, &header, area);
    }

    // The real one finishes, once: the second finish finds it dead.
    try std.testing.expectEqual(Finished.ok, p.core.finish(call.ticket, answer));
    const header = slot.header;
    const area = checksum(&slot.response);
    try std.testing.expectEqual(Finished.not_held, p.core.finish(call.ticket, answer));
    try std.testing.expectEqual(Finished.not_held, p.core.finish(call.ticket, &.{}));
    try std.testing.expectEqual(Stopped.not_held, p.core.stopped(call.ticket));
    try slot_unchanged_expect(slot, &header, area);
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u32, 0), server.broken);
}

/// Every call that takes a ticket, given `ticket`, refuses it in `core`
/// and leaves `slot` as it was.
fn ticket_refused_expect(core: *Core, ticket: Ticket, slot: *Slot, frame: *Frame) !void {
    var answer_buf: [64]u8 = undefined;
    const header = slot.header;
    const request_id = std.mem.readInt(u64, slot.request[1..9], .big);
    const answer_len = protocol.build_result(&answer_buf, request_id, .success, "ok").?;
    const answer = answer_buf[0..answer_len];
    const area = checksum(&slot.response);
    try std.testing.expectEqual(Finished.not_held, core.finish(ticket, answer));
    try std.testing.expectEqual(Finished.not_held, core.finish(ticket, &.{}));
    try std.testing.expectEqual(Stood.not_held, core.query(ticket, answer));
    try std.testing.expectEqual(Reply.not_held, core.reply(ticket, frame));
    try std.testing.expectEqual(Stopped.not_held, core.stopped(ticket));
    try std.testing.expectEqual(Collected.not_held, core.collected(ticket));
    try std.testing.expectEqual(@as(u64, 0), core.assignment_of(ticket));
    try slot_unchanged_expect(slot, &header, area);
}

test "a ticket of the process's other region is refused, and changes nothing" {
    // One process, two cores, as every worker process's adapter could
    // hold them: each region's first CALL is in slot 0 under assignment
    // 128, to this process. The two tickets are not one number, and
    // neither is good in the other's core.
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    var workers = TestWorkersServer.init();
    defer workers.deinit();

    const p = try TestProcess.create(server.slots(), 0x71);
    defer p.destroy();

    const w = try TestWorker.create(workers.slots(), 0x71);
    defer w.destroy();

    server.publish(0, 500, p.core.process);
    const index = workers.dispatch(w.core.process, 40);
    try std.testing.expectEqual(@as(u8, 0), index);
    const call_p = p.take(0).call;
    const call_w = w.take(0).call;
    try std.testing.expectEqual(shm_layout.assignment_first, p.core.assignment_of(call_p.ticket));
    try std.testing.expectEqual(shm_layout.assignment_first, w.core.assignment_of(call_w.ticket));
    try std.testing.expectEqual(call_p.ticket.slot(), call_w.ticket.slot());
    try std.testing.expect(call_p.ticket != call_w.ticket);

    try ticket_refused_expect(&p.core, call_w.ticket, server.slot(0), &p.frame);
    try ticket_refused_expect(&w.core, call_p.ticket, workers.slot(0), &w.frame);

    // Each is still good where it was made.
    try p.answer(call_p);
    try w.finish(call_w);
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u32, 0), server.broken);
}

test "a ticket kept across the server's restart is refused, and changes nothing" {
    // The server starts again: a new region, its assignments from 128
    // again, and the process's new core for it. The handler of the old
    // server's CALL is still running, and hands its ticket to the new
    // core, whose slot 0 is held under the same assignment.
    var before: TestServer = .{};
    before.create();
    defer before.bus.deinit();

    const old = try TestProcess.create(before.slots(), 0x72);
    defer old.destroy();

    before.publish(0, 600, old.core.process);
    const call_old = old.take(0).call;

    var after: TestServer = .{};
    after.create();
    defer after.bus.deinit();

    const new = try TestProcess.create(after.slots(), 0x72);
    defer new.destroy();

    // Not yet taken in the new core, then taken: refused both times.
    after.publish(0, 601, new.core.process);
    try ticket_refused_expect(&new.core, call_old.ticket, after.slot(0), &new.frame);
    const call_new = new.take(0).call;
    try std.testing.expectEqual(
        old.core.assignment_of(call_old.ticket),
        new.core.assignment_of(call_new.ticket),
    );
    try std.testing.expect(call_old.ticket != call_new.ticket);
    try ticket_refused_expect(&new.core, call_old.ticket, after.slot(0), &new.frame);

    // The new CALL is answered by its own ticket, once; the old ticket
    // is no better after it, though the slot's last finish was under its
    // assignment.
    try new.answer(call_new);
    try ticket_refused_expect(&new.core, call_old.ticket, after.slot(0), &new.frame);
    after.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), after.answers);
    try std.testing.expectEqual(@as(u32, 0), after.broken);
}

test "finish: an answer too long, or not this CALL's, finishes the slot with nothing" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 0x62);
    defer p.destroy();

    const long = try std.testing.allocator.alloc(u8, protocol.frame_max + 1);
    defer std.testing.allocator.free(long);

    @memset(long, 0x5a);
    const Case = enum { too_long, another_request, no_request_id, largest };
    for (std.enums.values(Case), 0..) |case, round| {
        const request_id: u64 = 310 + round;
        server.publish(0, request_id, p.core.process);
        const call = p.take(0).call;
        // An answer as long as the area is the largest: its first bytes
        // are a RESULT's, the rest whatever a page holds.
        _ = protocol.build_result(long, request_id, .success, "").?;
        const answer: []const u8, const expected: Finished = switch (case) {
            .too_long => .{ long, .too_long },
            .another_request => other: {
                const len = protocol.build_result(&p.answer_buf, request_id + 1, .success, "").?;
                break :other .{ p.answer_buf[0..len], .not_this_call };
            },
            // A tag and seven bytes: no request id to compare.
            .no_request_id => .{ long[0..8], .not_this_call },
            .largest => .{ long[0..protocol.frame_max], .ok },
        };
        try std.testing.expectEqual(expected, p.core.finish(call.ticket, answer));
        // Finished either way, and the ticket dead.
        try std.testing.expectEqual(p.core.assignment_of(call.ticket), server.slot(0).header.done);
        try std.testing.expectEqual(Finished.not_held, p.core.finish(call.ticket, &.{}));
        server.bus.poll_responses();
        if (expected == .ok) {
            try std.testing.expectEqual(@as(u32, 1), server.answers);
            try std.testing.expectEqual(@as(usize, protocol.frame_max), server.answer_last_size);
        } else {
            // With nothing: none of the refused bytes is in the slot.
            try std.testing.expectEqual(@as(u32, 0), server.slot(0).header.response_len);
            try std.testing.expectEqual(@as(u32, @intCast(round + 1)), server.broken);
        }
        try std.testing.expect(server.bus.slot_available(0));
    }
    try std.testing.expectEqual(@as(u32, 3), server.broken);
}

/// A core whose pauses run a test's code, once: what two threads would
/// have to meet for, done on one thread at the very place.
const PausedPlant = struct {
    var at: ?Pause = null;
    var run: *const fn (slot: *Slot) void = undefined;

    pub inline fn planted(comptime fault: Planted) bool {
        _ = fault;
        return false;
    }

    pub fn pause(comptime point: Pause, slot: *Slot) void {
        if (at != point) return;
        at = null;
        run(slot);
    }
};
const PausedCore = CoreType(PausedPlant);

/// A paused core over a test server's slots, with one CALL taken.
const PausedProcess = struct {
    var core: PausedCore = undefined;
    var ticket: Ticket = .none;
    var answer_buf: [64]u8 = undefined;
    var answer_len: usize = 0;

    fn take(server: *TestServer, request_id: u64) !void {
        core = PausedCore.init(server.slots(), 0x64);
        const buf = try std.testing.allocator.alloc(u8, protocol.frame_max);
        defer std.testing.allocator.free(buf);

        var frame = Frame.init(buf);
        server.publish(0, request_id, core.process);
        ticket = core.take(&frame).call.ticket;
        answer_len = protocol.build_result(&answer_buf, request_id, .success, "ok").?;
    }

    fn answer() []const u8 {
        return answer_buf[0..answer_len];
    }
};

test "finish: a ticket finished between another finish's look and its lock is finished once" {
    // Two threads finish one ticket, and the second is inside `finish`,
    // past its first look at what the core holds, when the first
    // finishes: the look under the lock is what tells it. The second is
    // this thread, paused there; the first is the pause's code.
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    try PausedProcess.take(&server, 330);
    const First = struct {
        fn finish(_: *Slot) void {
            const process = PausedProcess;
            assert(process.core.finish(process.ticket, process.answer()) == .ok);
        }
    };
    PausedPlant.at = .ticket_checked;
    PausedPlant.run = First.finish;
    const second = PausedProcess.core.finish(PausedProcess.ticket, &.{});
    try std.testing.expectEqual(Finished.not_held, second);
    try std.testing.expectEqual(@as(?Pause, null), PausedPlant.at);

    // The server has the first's answer, whole, and nothing of the second.
    server.bus.poll_responses();
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u32, 0), server.broken);
    try std.testing.expectEqualSlices(
        u8,
        PausedProcess.answer(),
        server.answer_last[0..server.answer_last_len],
    );
}

test "stopped: a ticket finished, and its slot taken again, between its two looks is dead" {
    // `stopped` takes no lock. Between its look at the ticket and its
    // look at the assignment another thread finishes the ticket, the
    // server takes the slot back and gives it again, a third takes that
    // CALL, and the server gives that one up. The assignment `stopped`
    // then reads is the new CALL's: without its second look at the
    // ticket it would say that the old one was stopped.
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    try PausedProcess.take(&server, 350);
    const Others = struct {
        var bus: *TestServer = undefined;
        var buf: [protocol.frame_max]u8 = undefined;

        fn run(_: *Slot) void {
            const process = PausedProcess;
            assert(process.core.finish(process.ticket, process.answer()) == .ok);
            bus.bus.poll_responses();
            bus.publish(0, 351, process.core.process);
            var frame = Frame.init(&buf);
            const next = process.core.take(&frame).call;
            bus.bus.release(0);
            assert(process.core.stopped(next.ticket) == .stopped);
        }
    };
    Others.bus = &server;
    PausedPlant.at = .stopped_ticket_read;
    PausedPlant.run = Others.run;
    try std.testing.expectEqual(Stopped.not_held, PausedProcess.core.stopped(PausedProcess.ticket));
    try std.testing.expectEqual(@as(?Pause, null), PausedPlant.at);
    try std.testing.expectEqual(@as(u32, 1), server.answers);
}

/// A finish with one byte of the answer changed in its area after the
/// core copied it there, before `done`: code of the process that is not
/// the core's, a native library with a stale pointer.
fn stray_write_finish(server: *TestServer, request_id: u64, comptime at: enum { id, last }) !void {
    try PausedProcess.take(server, request_id);
    const Stray = struct {
        fn write(slot: *Slot) void {
            slot.response[
                switch (at) {
                    .id => answer_header_size - 1,
                    .last => PausedProcess.answer_len - 1,
                }
            ] ^= 0xFF;
        }
    };
    PausedPlant.at = .answer_copied;
    PausedPlant.run = Stray.write;
    const finished = PausedProcess.core.finish(PausedProcess.ticket, PausedProcess.answer());
    try std.testing.expectEqual(Finished.ok, finished);
    try std.testing.expectEqual(@as(?Pause, null), PausedPlant.at);
    server.bus.poll_responses();
    try std.testing.expect(server.bus.slot_available(0));
}

test "finish: a stray write into the answer's request id after the copy is refused" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    try stray_write_finish(&server, 331, .id);
    try std.testing.expectEqual(@as(u32, 0), server.answers);
    try std.testing.expectEqual(@as(u32, 1), server.broken);
}

test "not caught: a stray write into the answer's data after the copy is taken as the answer" {
    // On record, not wished for: the CRC refused it until protocol 32.
    // The owner accepted this (docs/internal/sidecar-protocol.md, "What
    // nobody is told of"). Whoever closes it turns this test round.
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    try stray_write_finish(&server, 332, .last);
    try std.testing.expectEqual(@as(u32, 1), server.answers);
    try std.testing.expectEqual(@as(u32, 0), server.broken);
    const given = PausedProcess.answer();
    const taken = server.answer_last[0..server.answer_last_len];
    try std.testing.expectEqualSlices(u8, given[0 .. given.len - 1], taken[0 .. taken.len - 1]);
    try std.testing.expectEqual(given[given.len - 1] ^ 0xFF, taken[taken.len - 1]);
}

test "collected: a finished slot, once the server has taken it back" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 0x66);
    defer p.destroy();

    server.publish(0, 340, p.core.process);
    const call = p.take(0).call;
    // Held, it is not a finished ticket; nor is one that was never made.
    try std.testing.expectEqual(Collected.not_held, p.core.collected(call.ticket));
    try std.testing.expectEqual(Collected.not_held, p.core.collected(.none));
    try p.answer(call);
    try std.testing.expectEqual(Collected.waiting, p.core.collected(call.ticket));
    try std.testing.expectEqual(Collected.waiting, p.core.collected(call.ticket));
    server.bus.poll_responses();
    try std.testing.expectEqual(Collected.ok, p.core.collected(call.ticket));

    // The slot's next CALL: the first ticket is still collected, until
    // the next is finished there, and then it is no ticket of the slot's.
    server.publish(0, 341, p.core.process);
    const next = p.take(0).call;
    try std.testing.expectEqual(Collected.ok, p.core.collected(call.ticket));
    try std.testing.expectEqual(Collected.not_held, p.core.collected(next.ticket));
    try p.finish_nothing(next);
    try std.testing.expectEqual(Collected.not_held, p.core.collected(call.ticket));
    try std.testing.expectEqual(Collected.waiting, p.core.collected(next.ticket));
}

test "a run's queries: one at a time, each this run's, and no finish under one" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x63);
    defer w.destroy();

    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const index = server.dispatch(w.core.process, 30);
    const slot = server.slot(index);
    const call = w.take(index).call;
    const ticket = call.ticket;
    const request_id = call.request_id;

    // No QUERY stands: there is no reply to look for.
    try std.testing.expectEqual(Reply.no_query, w.core.reply(ticket, &w.frame));

    // A QUERY that is not this run's, has no query id, or is too long:
    // refused, and nothing stored.
    const long = try std.testing.allocator.alloc(u8, protocol.frame_max + 1);
    defer std.testing.allocator.free(long);

    @memset(long, 0);
    const Refusal = enum { another_request, no_query_id, empty, too_long };
    for (std.enums.values(Refusal)) |refusal| {
        const bytes: []const u8, const expected: Stood = switch (refusal) {
            .another_request => .{ w.query_frame(request_id + 1, 1), .not_this_call },
            .no_query_id => .{
                w.query_frame(request_id, 1)[0 .. query_header_size - 1],
                .not_this_call,
            },
            .empty => .{ &.{}, .not_this_call },
            .too_long => .{ long, .too_long },
        };
        const header = slot.header;
        const area = checksum(&slot.response);
        try std.testing.expectEqual(expected, w.core.query(ticket, bytes));
        try slot_unchanged_expect(slot, &header, area);
    }

    // It stands: no second QUERY, and no finish, until its reply is taken.
    try std.testing.expectEqual(Stood.ok, w.query(call, 1));
    {
        const header = slot.header;
        const area = checksum(&slot.response);
        try std.testing.expectEqual(Stood.query_stands, w.query(call, 2));
        const result = w.result_frame(request_id);
        try std.testing.expectEqual(Finished.query_stands, w.core.finish(ticket, result));
        try std.testing.expectEqual(Finished.query_stands, w.core.finish(ticket, &.{}));
        try std.testing.expectEqual(Reply.waiting, w.core.reply(ticket, &w.frame));
        try slot_unchanged_expect(slot, &header, area);
    }
    server.poll(&storage);
    try std.testing.expect(w.core.reply(ticket, &w.frame) == .answer);
    // Taken: there is no second reply to it.
    try std.testing.expectEqual(Reply.no_query, w.core.reply(ticket, &w.frame));

    // The next stands, and the run is stopped: the query that waits is
    // told, and the finish under it is the run's last word.
    try std.testing.expectEqual(Stood.ok, w.core.query(ticket, w.query_frame(request_id, 2)));
    server.stop(index);
    try std.testing.expectEqual(Reply.stopped, w.core.reply(ticket, &w.frame));
    const third = w.query_frame(request_id, 3);
    try std.testing.expectEqual(Stood.query_stands, w.core.query(ticket, third));
    try std.testing.expectEqual(Finished.ok, w.core.finish(ticket, &.{}));
    try server.settled_expect(index, w.core.process);
    try std.testing.expectEqual(@as(u32, 1), queries);
}

test "a run's queries: the one past the most is the last a run can hand over" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x64);
    defer w.destroy();

    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const index = server.dispatch(w.core.process, 31);
    const slot = server.slot(index);
    const call = w.take(index).call;
    const ticket = call.ticket;
    const request_id = call.request_id;

    for (1..shm_layout.exchanges_max + 1) |k| {
        try std.testing.expectEqual(Stood.ok, w.core.query(ticket, w.query_frame(request_id, k)));
        try std.testing.expectEqual(w.core.assignment_of(ticket) + k, slot.header.turn);
        server.poll(&storage);
        // The one past the most is answered, as a query that failed.
        try std.testing.expect(w.core.reply(ticket, &w.frame) == .answer);
    }
    try std.testing.expectEqual(@as(u32, protocol.worker_queries_max), queries);

    // No word names a 66th: refused before the server's stop is looked at.
    const header = slot.header;
    const area = checksum(&slot.response);
    const one_more = w.query_frame(request_id, shm_layout.exchanges_max + 1);
    try std.testing.expectEqual(Stood.queries_spent, w.core.query(ticket, one_more));
    try slot_unchanged_expect(slot, &header, area);

    // The server ends the run on its own word; the process finishes.
    const cut = server.wd.take_cut_short().?;
    try std.testing.expectEqual(TestWorkers.Entry.RunFailure.queries_too_many, cut.run_failure);
    try std.testing.expectEqual(Finished.ok, w.core.finish(ticket, &.{}));
}

test "take: one thread at a time, and the slot after the one served last" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 0x65);
    defer p.destroy();

    comptime assert(TestBus.slot_count == 2);
    try std.testing.expectEqual(Taken.none, p.core.take(&p.frame));

    // Another thread is inside: nothing is looked at, and nothing taken.
    server.publish(0, 320, p.core.process);
    p.core.taking.store(true, .release);
    try std.testing.expectEqual(Taken.busy, p.core.take(&p.frame));
    try std.testing.expectEqual(@as(u64, 0), p.core.holders[0].seen);
    p.core.taking.store(false, .release);

    // Both slots hold a CALL at every take: a take that began at slot 0
    // each time would serve slot 0 for ever.
    var served: [TestBus.slot_count]u32 = @splat(0);
    server.publish(1, 321, p.core.process);
    for (0..6) |round| {
        const call = p.core.take(&p.frame).call;
        const index = call.ticket.slot();
        try std.testing.expectEqual(round % 2, index);
        served[index] += 1;
        try p.answer(call);
        server.bus.poll_responses();
        server.publish(index, 330 + round, p.core.process);
    }
    try std.testing.expectEqual([_]u32{ 3, 3 }, served);

    // What a take passes over, it counts by why.
    server.bus.release(0);
    server.bus.release(1);
    try std.testing.expectEqual(Taken.none, p.core.take(&p.frame));
    try std.testing.expectEqual(@as(u64, 2), p.core.refused.get(.cancelled));
    try std.testing.expectEqual(@as(u64, 0), p.core.refused.get(.unreadable));
    try std.testing.expectEqual(@as(u64, 0), p.core.refused.get(.ran_already));
}

test "take: a short CALL after a long one is the short one's bytes, and zeros" {
    var server: TestServer = .{};
    server.create();
    defer server.bus.deinit();

    const p = try TestProcess.create(server.slots(), 0x53);
    defer p.destroy();

    // The process's buffer starts full of what the core never wrote.
    @memset(&p.buf, 0xee);
    try std.testing.expectEqual(@as(u32, protocol.frame_max), p.frame.used);

    const long_args = try std.testing.allocator.alloc(u8, 4096);
    defer std.testing.allocator.free(long_args);

    @memset(long_args, 0xaa);
    for ([_][]const u8{ long_args, "short" }, [_]u64{ 200, 201 }) |args, request_id| {
        const request = server.bus.get_slot_request_buf(0).?;
        const len = protocol.build_call(request, request_id, "handle_render", args).?;
        server.bus.finalize_slot_send(0, @intCast(len), p.core.process);
        const call = p.core.take(&p.frame).call;
        // Its frame is the process's own copy, from its first byte to the
        // CALL's last; its args end where the CALL ends.
        try std.testing.expect(call.frame.ptr == &p.buf);
        try std.testing.expectEqual(len, call.frame.len);
        try std.testing.expectEqualSlices(u8, args, call.args);
        try std.testing.expect(call.args.ptr + call.args.len == call.frame.ptr + call.frame.len);
        // Past the CALL, to the buffer's end: zeros. Nothing the buffer
        // held before, and nothing of the CALL before this one.
        try std.testing.expectEqual(@as(u32, @intCast(len)), p.frame.used);
        try std.testing.expect(std.mem.allEqual(u8, p.buf[len..], 0));
        try p.answer(call);
        server.bus.poll_responses();
    }
    try std.testing.expectEqual(@as(u32, 2), server.answers);

    // A CALL the take cannot read was copied before it was judged: its
    // bytes are left over, and the next CALL's take clears them.
    const request = server.bus.get_slot_request_buf(0).?;
    const unreadable_len = protocol.build_call(request, 202, "handle_render", long_args).?;
    server.bus.finalize_slot_send(0, @intCast(unreadable_len), p.core.process);
    server.slot(0).request[0] = @intFromEnum(protocol.CallTag.query_result);
    try std.testing.expectEqual(Taken.none, p.core.take(&p.frame));
    try std.testing.expectEqual(@as(u64, 1), p.core.refused.get(.unreadable));
    try std.testing.expectEqual(@as(u32, @intCast(unreadable_len)), p.frame.used);
    server.bus.poll_responses();
    const short_len = protocol.build_call(request, 203, "handle_render", "short").?;
    server.bus.finalize_slot_send(0, @intCast(short_len), p.core.process);
    const call = p.core.take(&p.frame).call;
    try std.testing.expectEqualStrings("short", call.args);
    try std.testing.expect(std.mem.allEqual(u8, p.buf[short_len..], 0));
}

test "reply: a short answer after a long CALL is the answer's bytes, and zeros" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x66);
    defer w.destroy();

    @memset(&w.buf, 0xee);
    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const index = server.dispatch(w.core.process, 32);
    const call = w.take(index).call;
    try std.testing.expect(std.mem.allEqual(u8, w.buf[call.frame.len..], 0));
    // The buffer holds something longer than the answer will be.
    const ticket = call.ticket;
    @memset(w.buf[0..1024], 0xdd);
    w.frame.used = 1024;
    try std.testing.expectEqual(Stood.ok, w.query(call, 1));
    server.poll(&storage);
    const answer = w.core.reply(ticket, &w.frame).answer;
    try std.testing.expect(answer.len < 1024);
    try std.testing.expect(answer.ptr == &w.buf);
    try std.testing.expect(std.mem.allEqual(u8, w.buf[answer.len..], 0));
    try std.testing.expectEqual(Finished.ok, w.core.finish(ticket, &.{}));
}

test "reply: an answer that is not this query's is broken, and none of it is left behind" {
    var server = TestWorkersServer.init();
    defer server.deinit();

    const w = try TestWorker.create(server.slots(), 0x67);
    defer w.destroy();

    var queries: u32 = 0;
    const storage = TestEmptyStorage{ .queries = &queries };
    const index = server.dispatch(w.core.process, 33);
    const slot = server.slot(index);
    const call = w.take(index).call;
    const ticket = call.ticket;
    const header_size = protocol.query_result_header_size;

    // What the server answered, and one thing of it wrong: each of the
    // reply's checks, alone.
    const Wrong = enum { tag, request_id, query_id, too_short, too_long };
    for (std.enums.values(Wrong), 1..) |wrong, k| {
        try std.testing.expectEqual(Stood.ok, w.query(call, k));
        server.poll(&storage);
        const whole_len = slot.header.request_len;
        try std.testing.expect(whole_len >= header_size);
        // A long answer: what a refused copy leaves in the buffer.
        const long_len = 2000;
        @memset(slot.request[whole_len..long_len], 0xbb);
        const len: u32 = switch (wrong) {
            .too_short => header_size - 1,
            .too_long => @intCast(slot.request.len + 1),
            else => long_len,
        };
        switch (wrong) {
            .too_short, .too_long => {},
            .tag => slot.request[0] = @intFromEnum(protocol.CallTag.result),
            .request_id => slot.request[8] ^= 1,
            .query_id => slot.request[10] ^= 1,
        }
        slot.header.request_len = len;
        try std.testing.expectEqual(Reply.broken, w.core.reply(ticket, &w.frame));
        // The QUERY was answered, however: there is no second look.
        try std.testing.expectEqual(Reply.no_query, w.core.reply(ticket, &w.frame));

        // The next answer is right and short: after it the buffer is
        // zeros, with nothing of the answer that was refused.
        try std.testing.expectEqual(Stood.ok, w.query(call, k + 100));
        server.poll(&storage);
        const answer = w.core.reply(ticket, &w.frame).answer;
        try std.testing.expect(answer.len < long_len);
        try std.testing.expect(std.mem.allEqual(u8, w.buf[answer.len..], 0));
    }
    try std.testing.expectEqual(Finished.ok, w.core.finish(ticket, &.{}));
}

/// Run `body` in a child made by fork, which the core must stop: the
/// first of what the child said on standard error, where the line of the
/// stop is. An error when the child ended any other way than by abort.
fn test_stopped_child(
    context: anytype,
    comptime body: fn (@TypeOf(context)) void,
    said: *[512]u8,
) ![]const u8 {
    const words = try std.posix.pipe();
    const pid = try std.posix.fork();
    if (pid == 0) {
        std.posix.close(words[0]);
        std.posix.dup2(words[1], std.posix.STDERR_FILENO) catch std.posix.exit(3);
        body(context);
        std.posix.exit(0);
    }
    std.posix.close(words[1]);
    var len: usize = 0;
    var rest: [4096]u8 = undefined;
    while (true) {
        // The line first; the stack the test's own panic writes after it
        // is read and dropped.
        const into = if (len < said.len) said[len..] else &rest;
        const read = try std.posix.read(words[0], into);
        if (read == 0) break;
        if (len < said.len) len += read;
    }
    std.posix.close(words[0]);
    const result = std.posix.waitpid(pid, 0);
    try std.testing.expect(std.posix.W.IFSIGNALED(result.status));
    try std.testing.expectEqual(std.posix.SIG.ABRT, std.posix.W.TERMSIG(result.status));
    return said[0..len];
}

test "a word of a held slot that the server may not store stops the process, by name" {
    // Each is the server breaking rule H under a process that holds the
    // slot. The checks are not assertions: they stand in every build.
    const Broken = enum { owner, done, assignment_never };
    const Context = struct { broken: Broken, server: *TestServer, p: *TestProcess };
    for (std.enums.values(Broken)) |broken| {
        var server: TestServer = .{};
        server.create();
        defer server.bus.deinit();

        const p = try TestProcess.create(server.slots(), 7);
        defer p.destroy();

        var said_buf: [512]u8 = undefined;
        const context: Context = .{ .broken = broken, .server = &server, .p = p };
        const said = try test_stopped_child(context, struct {
            fn body(c: Context) void {
                const header = &c.server.slot(0).header;
                c.server.publish(0, 41, c.p.core.process);
                if (c.broken == .assignment_never) {
                    const never = shm_layout.assignment_first + 1;
                    @atomicStore(u64, &header.assignment, never, .seq_cst);
                }
                const call = c.p.take(0).call;
                switch (c.broken) {
                    // Only `owner`: the assignment beside it still stands.
                    .owner => @atomicStore(u64, &header.owner, c.p.core.process + 1, .seq_cst),
                    .done => @atomicStore(u64, &header.done, call.assignment, .seq_cst),
                    .assignment_never => unreachable,
                }
                _ = c.p.core.finish(call.ticket, &.{});
            }
        }.body, &said_buf);
        const line = switch (broken) {
            .owner => "shm process: a slot taken from this process before it finished\n",
            .done => "shm process: a slot finished before this process finished it\n",
            .assignment_never => "shm process: an assignment the server never gives\n",
        };
        try std.testing.expect(std.mem.indexOf(u8, said, line) != null);
    }
}

test "a run's turn or reply that is not what the run left stops the process, by name" {
    const Broken = enum {
        turn_before_first,
        turn_before_next,
        turn_before_reply,
        reply_taken_back,
    };
    const Context = struct { broken: Broken, server: *TestWorkersServer, w: *TestWorker };
    for (std.enums.values(Broken)) |broken| {
        var server = TestWorkersServer.init();
        defer server.deinit();

        const w = try TestWorker.create(server.slots(), 0x68);
        defer w.destroy();

        var said_buf: [512]u8 = undefined;
        const context: Context = .{ .broken = broken, .server = &server, .w = w };
        const said = try test_stopped_child(context, struct {
            fn body(c: Context) void {
                var queries: u32 = 0;
                const storage = TestEmptyStorage{ .queries = &queries };
                const index = c.server.dispatch(c.w.core.process, 34);
                const header = &c.server.slot(index).header;
                const call = c.w.take(index).call;
                const first = shm_layout.exchange(call.assignment, 1);
                switch (c.broken) {
                    .turn_before_first => {
                        @atomicStore(u64, &header.turn, first, .seq_cst);
                        _ = c.w.query(call, 1);
                    },
                    .turn_before_next => {
                        assert(c.w.query(call, 1) == .ok);
                        c.server.poll(&storage);
                        assert(c.w.reply(call) == .answer);
                        @atomicStore(u64, &header.turn, first + 1, .seq_cst);
                        _ = c.w.query(call, 2);
                    },
                    .turn_before_reply => {
                        assert(c.w.query(call, 1) == .ok);
                        @atomicStore(u64, &header.turn, first + 1, .seq_cst);
                        _ = c.w.reply(call);
                    },
                    .reply_taken_back => {
                        assert(c.w.query(call, 1) == .ok);
                        c.server.poll(&storage);
                        assert(c.w.reply(call) == .answer);
                        @atomicStore(u64, &header.reply, 0, .seq_cst);
                        _ = c.w.query(call, 2);
                    },
                }
            }
        }.body, &said_buf);
        const line = switch (broken) {
            .turn_before_first, .turn_before_next, .turn_before_reply => panic_turn ++ "\n",
            .reply_taken_back => "shm process: a QUERY handed over while the run's last " ++
                "stands unanswered\n",
        };
        try std.testing.expect(std.mem.indexOf(u8, said, line) != null);
    }
}
