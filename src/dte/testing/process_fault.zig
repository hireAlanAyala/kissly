//! What no core stores, planted by hand: the faults a test or a simulator
//! gives the server to refuse.
//!
//! A process hands its bytes to the server through the core alone
//! (`shm_process.zig`, `Core.finish` and `Core.query`), which refuses an
//! answer or a QUERY that names another request and stores nothing of
//! it. The server makes the same comparison again, on its own copy, and a
//! test of that refusal needs the bytes to arrive: these put them in the
//! slot as a process with no core would, the same stores in the same
//! order, with no check of what they are.
//!
//! Each takes the core that holds the slot and its ticket, and leaves the
//! core as its own call would: after `answer` the ticket is dead, after
//! `query` a QUERY stands. What a test plants on top of what a core
//! stored (a CRC changed, a length past the area) it writes itself, into
//! the region it made as the server.
//!
//! For tests, simulators and fuzzers only: nothing a server or a sidecar
//! is built from imports this file.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const shm_layout = @import("../shm_layout.zig");
const shm_process = @import("../shm_process.zig");

const Core = shm_process.Core;
const Ticket = shm_process.Ticket;

/// Finish the CALL the core holds under `ticket` with `bytes`, whatever
/// they are: an answer of another request's id, of no kind, cut short.
pub fn answer(core: *Core, ticket: Ticket, bytes: []const u8) void {
    const index = ticket.slot();
    const slot = &core.slots[index];
    const holder = &core.holders[index];
    assert(bytes.len <= slot.response.len);
    holder.lock.lock();
    defer holder.lock.unlock();

    assert(holder.ticket.load(.monotonic) == @intFromEnum(ticket));
    const assignment = holder.held.load(.monotonic);
    const len: u32 = @intCast(bytes.len);
    if (len > 0) stdx.copy_disjoint(.exact, u8, slot.response[0..len], bytes);
    slot.header.response_len = len;
    slot.header.response_crc = shm_layout.crc_frame(len, bytes);
    holder.handed = 0;
    holder.replied = false;
    holder.finished_ticket = @intFromEnum(ticket);
    holder.finished_assignment = assignment;
    holder.ticket.store(0, .release);
    holder.held.store(0, .release);
    @atomicStore(u64, &slot.header.done, assignment, .seq_cst);
}

/// Hand the turn over with `bytes` as the run's next QUERY, whatever
/// they are: a QUERY of another request's id, of no kind, cut short.
/// The run's last QUERY, if it had one, was answered.
pub fn query(core: *Core, ticket: Ticket, bytes: []const u8) void {
    const index = ticket.slot();
    const slot = &core.slots[index];
    const holder = &core.holders[index];
    assert(bytes.len <= slot.response.len);
    holder.lock.lock();
    defer holder.lock.unlock();

    assert(holder.ticket.load(.monotonic) == @intFromEnum(ticket));
    const assignment = holder.held.load(.monotonic);
    if (holder.handed != 0) assert(holder.replied);
    assert(holder.handed < shm_layout.exchanges_max);
    const len: u32 = @intCast(bytes.len);
    if (len > 0) stdx.copy_disjoint(.exact, u8, slot.response[0..len], bytes);
    slot.header.response_len = len;
    slot.header.response_crc = shm_layout.crc_frame(len, bytes);
    holder.handed += 1;
    holder.replied = false;
    // The id the reply is checked against, where the bytes have one.
    holder.query_id = if (len >= 11) std.mem.readInt(u16, bytes[9..11], .big) else 0;
    const exchange = shm_layout.exchange(assignment, holder.handed);
    @atomicStore(u64, &slot.header.turn, exchange, .seq_cst);
}
