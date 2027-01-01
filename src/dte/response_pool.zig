//! The large response buffers: a fixed number of buffers of
//! `http.response_large_max` (128 KiB), allocated once at startup and
//! lent to the responses whose page is over a connection's own send
//! buffer (`http.send_buf_max`, 64 KiB). How many is
//! `constants.response_large_buffers_max`, which says what was measured
//! and when the count is to be revisited.
//!
//! Ownership: a buffer has exactly one holder at a time.
//!
//!   free ──acquire──▶ pipeline slot ──render──▶ connection ──send ends──▶ free
//!
//! - A pipeline slot holds it from the moment the server accepts the
//!   handle RESULT whose page needs it (`page_buffer_reserve`, before
//!   any write is applied) until the render hands it to the connection
//!   (`commit_render_sidecar`). A slot that is reset holding one
//!   releases it (`pipeline_reset`).
//! - The connection holds it from the render until its send ends:
//!   completed (`send_complete`, before the next pipelined request is
//!   dispatched) or the connection closed (`do_close`, every other
//!   exit). Then it is free.
//!
//! What bounds how many are held: the slots that hold one (at most
//! `pipeline_slots_max`, each within one dispatch, so none between
//! dispatches) plus the sends out that hold one. A send holds its
//! buffer until its completion is run, never to the end of the call
//! that queued it (`decision-answers-together.md`), so the answers of
//! one look, or of a look and the tick after it, can hold every buffer
//! though every client reads at once.
//!
//! A send to a client that reads is done in the very entry into the
//! kernel that submits it, and its completion is run in the next pass
//! of the IO. So a buffer "returns soon" exactly until that pass: from
//! its send queued until the IO has run once (`returns_soon`). An
//! answer that finds none free with such a send out is left unread,
//! the look ends, the IO runs at once and the look goes on
//! (`Server.Answers.take`, `Server.wait_next`). After that pass the
//! send is over and its buffer free, or it is not: then its reader is
//! slow, nobody waits for it again, and with every buffer so held a
//! large page is refused, as it always was. The bound is the IO's
//! pass and not a time: a send that never completes (a client that
//! reads nothing, its socket full) ends one look early, once, and can
//! hold no answer back; it was two ticks at first, and one visitor
//! with eight connections kept every answer waiting with it.
//!
//! Each hand-over asserts that the giver held it and the taker did not;
//! `release` asserts the buffer is one of the pool's and is held. The
//! server's `invariants` (under `constants.verify`) checks the whole:
//! free + held by slots + held by connections == count, and no buffer
//! held twice.
//!
//! The shape of TigerBeetle's `message_pool.zig`: every buffer
//! allocated in `init` from the init allocator, never after; `acquire`
//! and `release` touch no allocator and take no lock (one thread). What
//! is ours, and why:
//! - `acquire` returns null when every buffer is held, where TB's
//!   `get_message` asserts one is free: TB sizes its pool so that a
//!   replica can always progress, while here running out is ordinary
//!   load (large pages from slow clients), answered by refusing the
//!   request before anything of it is applied.
//! - The free set is a bit set, not TB's intrusive free list: the
//!   buffers are bare bytes with no header to link through, and a bit
//!   set makes the check that a released buffer is held one load.
//! - No reference counts: one holder at a time. (`message_pool.zig`,
//!   TB's pool as the message bus uses it, is not reused for that
//!   reason and the first: it counts references and asserts on
//!   exhaustion.)
//! - Buffers are not sector-aligned: they go to `send`, not Direct I/O.
//! - `deinit` does not assert every buffer is free (TB's does): the
//!   server has no shutdown procedure and is killed; a test that stops
//!   it may find a client still being sent to.
const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const constants = @import("constants.zig");
const http = @import("http.zig");

pub const ResponsePool = struct {
    pub const count: u8 = constants.response_large_buffers_max;
    pub const Buffer = [http.response_large_max]u8;

    /// The buffers, `count` of them, on the heap. The slice never moves:
    /// a holder keeps a pointer to its buffer.
    buffers: []Buffer,
    /// Bit i is set while buffer i is held (by a slot or a connection).
    busy: stdx.BitSetType(count) = .{},
    /// Bit i is set from buffer i's send being queued until its first
    /// completion is run. A subset of `busy`.
    queued: stdx.BitSetType(count) = .{},
    /// For each bit of `queued`: the IO's pass (`IO.passes`) its send
    /// was queued in or after. The pass that follows submits it, or
    /// finds it submitted, and runs its completion if there is one.
    queued_pass: [count]u64 = @splat(0),
    /// The bus slot whose answer waited for a buffer last: the look
    /// for answers starts there, so that it is the first to take what
    /// came back (`Server.Answers.take`). Always under the slots' count.
    take_from: u8 = 0,

    comptime {
        assert(count >= 1);
        assert(http.response_large_max > http.send_buf_max);
    }

    pub fn init(allocator: std.mem.Allocator) error{OutOfMemory}!ResponsePool {
        const buffers = try allocator.alloc(Buffer, count);
        assert(buffers.len == count);
        return .{ .buffers = buffers };
    }

    pub fn deinit(pool: *ResponsePool, allocator: std.mem.Allocator) void {
        assert(pool.buffers.len == count);
        allocator.free(pool.buffers);
        pool.* = undefined;
    }

    /// A free buffer, now held by the caller; null when all are held.
    pub fn acquire(pool: *ResponsePool) ?*Buffer {
        const index = pool.busy.first_unset() orelse {
            assert(pool.busy.full());
            return null;
        };
        assert(index < count);
        pool.busy.set(index);
        return &pool.buffers[index];
    }

    /// Give back a buffer `acquire` returned. The caller held it, and no
    /// longer does.
    pub fn release(pool: *ResponsePool, buffer: *Buffer) void {
        const index = pool.index_of(buffer);
        assert(pool.busy.is_set(index));
        // No send is out with it: a send's first completion is run
        // (`send_returned`) before anything gives its buffer back.
        assert(!pool.queued.is_set(index));
        pool.busy.unset(index);
        // TB's `unref` does the same: whoever reads a buffer after
        // giving it back reads garbage, in the builds that check.
        if (constants.verify) @memset(buffer, undefined);
    }

    /// Whether `buffer`, one of the pool's, is held.
    pub fn held(pool: *const ResponsePool, buffer: *const Buffer) bool {
        return pool.busy.is_set(pool.index_of(buffer));
    }

    /// The send of `buffer`, held by a connection, was queued, the
    /// IO having run `pass` times: it comes back soon until the IO has
    /// run once more.
    pub fn send_queued(pool: *ResponsePool, buffer: *const Buffer, pass: u64) void {
        const index = pool.index_of(buffer);
        assert(pool.busy.is_set(index));
        assert(!pool.queued.is_set(index));
        pool.queued.set(index);
        pool.queued_pass[index] = pass;
    }

    /// The first completion of `buffer`'s send was run. Whatever it
    /// said, nobody waits for this buffer from here: the send is over
    /// and the buffer is given back next, or its reader is slow.
    pub fn send_returned(pool: *ResponsePool, buffer: *const Buffer) void {
        const index = pool.index_of(buffer);
        assert(pool.busy.is_set(index));
        pool.queued.unset(index);
    }

    /// Whether an answer that may want a buffer is to wait for the IO:
    /// none is free, and one is with a send queued since the IO last
    /// ran, `pass` being how often it has. False for good once the IO
    /// has run after the send, completion or none.
    pub fn returns_soon(pool: *const ResponsePool, pass: u64) bool {
        if (!pool.busy.full()) return false;
        if (pool.queued.empty()) return false;
        for (0..count) |index| {
            if (!pool.queued.is_set(index)) continue;
            assert(pool.busy.is_set(index));
            if (pool.queued_pass[index] == pass) return true;
        }
        return false;
    }

    pub fn free_count(pool: *const ResponsePool) u8 {
        const busy = pool.busy.count();
        assert(busy <= count);
        return @intCast(count - busy);
    }

    /// The buffer's place in the pool. Asserts it is one of the pool's,
    /// at the start of a buffer.
    pub fn index_of(pool: *const ResponsePool, buffer: *const Buffer) u8 {
        const first = @intFromPtr(pool.buffers.ptr);
        const address = @intFromPtr(buffer);
        assert(address >= first);
        const offset = address - first;
        assert(offset % @sizeOf(Buffer) == 0);
        const index = offset / @sizeOf(Buffer);
        assert(index < count);
        return @intCast(index);
    }
};

test "response pool: every buffer is lent once, then refused, then lent again" {
    var pool = try ResponsePool.init(std.testing.allocator);
    defer pool.deinit(std.testing.allocator);

    try std.testing.expectEqual(ResponsePool.count, pool.free_count());

    var lent: [ResponsePool.count]*ResponsePool.Buffer = undefined;
    for (&lent, 0..) |*buffer, index| {
        buffer.* = pool.acquire().?;
        try std.testing.expect(pool.held(buffer.*));
        const free_expected: u8 = @intCast(ResponsePool.count - index - 1);
        try std.testing.expectEqual(free_expected, pool.free_count());
        // Distinct: no buffer is lent twice.
        for (lent[0..index]) |other| try std.testing.expect(other != buffer.*);
    }
    try std.testing.expectEqual(@as(?*ResponsePool.Buffer, null), pool.acquire());
    try std.testing.expectEqual(@as(u8, 0), pool.free_count());

    // A buffer given back is the one lent next, whole.
    const middle = lent[ResponsePool.count / 2];
    pool.release(middle);
    try std.testing.expect(!pool.held(middle));
    try std.testing.expectEqual(@as(u8, 1), pool.free_count());
    const again = pool.acquire().?;
    try std.testing.expectEqual(middle, again);
    try std.testing.expectEqual(@as(usize, http.response_large_max), again.len);

    for (lent) |buffer| pool.release(buffer);
    try std.testing.expectEqual(ResponsePool.count, pool.free_count());
}
