//! The memory of the one CALL that is being answered: its values, what
//! its statements bind, its page, and the first thing refused in it.
//!
//! All of it is static: nothing is allocated once the process has
//! started. There is one, because an adapter's process answers one CALL
//! at a time on one thread, and because `Message.init` is given nothing
//! it could hold it by. What a CALL used is written over with zeros when
//! it is answered (`clear`), so that no CALL's answer can depend on the
//! ones before it: a value read past what was written is zero every time,
//! and not another visitor's.
//!
//! A worker's run is the one exception, and only in a process of workers
//! (`worker.zig`): the rows of its queries live until it ends, and it may
//! ask sixty-four times, so its values come from the machine and go back
//! to it when the run ends (`run_begin`, `run_end`). A process of requests
//! never begins a run, and `Adapter.answer` asserts that none is on.

const std = @import("std");
const assert = std.debug.assert;
const protocol = @import("protocol");
const stdx = @import("stdx");

const wire = protocol.wire;

/// The bytes for a CALL's values: the request's text made UTF-8, the
/// route's data as JSON, the strings and lists read from it, and the rows
/// of the lists a handle and a render are given.
///
/// Why 4 MiB: the request's text is at most `cell_value_max` (64 KiB)
/// of path and as much of body, each byte of which becomes three when it
/// is not UTF-8 (384 KiB); a query's parameters are decoded each in copies
/// of their own, at most ten times its bytes (320 KiB: four parameters of
/// a target the server's `max_header_size` holds to 8 KiB); the data is
/// written once and read once, a string of it copied when it holds
/// an escape, and a list of it grown by halves (under 1 MiB for 64 KiB of
/// the shortest elements); a row takes a frame's bytes for its cells (256
/// KiB for all of them) and here its type's, at most six times as many
/// while a cell is text, a number or an id (an empty text is 3 bytes there
/// and 16 here: 1.4 MiB). A request of one trip has all of them, under
/// 3.2 MiB. Rows of nothing but NULL take more for their bytes (an
/// optional id is 1 byte there and 32 here), and a frame full of those may
/// not fit. A page of it that no CALL touches is never the machine's.
/// What an excess gets: the CALL fails, the limit named.
/// Who checks: `alloc`, at each value.
pub const arena_size = 4 * 1024 * 1024;

/// The bytes for the statements of one phase, a prefetch's reads or a
/// handle's writes, as they are bound: a frame's, as neither can be
/// answered with more.
pub const statements_size = wire.frame_max;

/// The bytes for the pieces of a page, encoded: a frame's.
pub const page_size = wire.frame_max;

/// The bytes for the workers one handle dispatches, as its answer carries
/// them: the most there are, each with the longest name and args.
pub const dispatches_size = wire.dispatches_per_handle_max *
    (1 + wire.worker_name_max + 2 + wire.worker_args_max);

/// The bytes for the names of the files one handle deletes, as its
/// answer carries them: `[name_len: u8][name]` each.
pub const deletes_size = protocol.pack_limits.deletes_max * (1 + protocol.pack_limits.name_max);

/// The most bytes the values of one worker's run take of the machine:
/// its data, and the rows of every query it asked, which live until it
/// ends.
///
/// Why 128 MiB: a run asks at most `worker_queries_max` (64) times, each
/// answer is at most a frame of cells (256 KiB), and a cell takes here at
/// most six times its bytes there (`arena_size` says why): 96 MiB. Nothing
/// of it is held before a run asks.
/// What an excess gets: that query fails, and the run with it.
/// Who checks: `Run.alloc`, at each value.
pub const run_size_max = 128 * 1024 * 1024;

comptime {
    assert(arena_size >= 2 * 3 * wire.cell_value_max + 12 * wire.frame_max);
    assert(wire.declarations_max < statements_size);
    assert(protocol.page_max < page_size);
    assert(run_size_max >= 6 * wire.worker_queries_max * wire.frame_max);
}

/// What an adapter says of a CALL it could not answer.
pub const Class = wire.FailureClass;

/// The first refusal of the CALL. What an action calls gives it no
/// error to handle, so a refusal is kept here, what follows it does
/// nothing, and the phase's answer is a failure when it returns.
pub const Refusal = struct {
    class: ?Class = null,
    text_buffer: [wire.failure_text_max]u8 = @splat(0),
    text_size: u32 = 0,

    pub fn text(said: *const Refusal) []const u8 {
        assert(said.class != null);
        return said.text_buffer[0..said.text_size];
    }
};

/// Values one after another, none given back before the CALL ends.
const Arena = struct {
    buffer: [arena_size]u8 align(16) = @splat(0),
    /// Where the next value goes.
    used: u32 = 0,
    /// The furthest any value reached: a list that shrank left its bytes.
    touched: u32 = 0,

    fn alloc(
        context: *anyopaque,
        size: usize,
        alignment: std.mem.Alignment,
        _: usize,
    ) ?[*]u8 {
        const values: *Arena = @ptrCast(@alignCast(context));
        const base = @intFromPtr(&values.buffer);
        const start = alignment.forward(base + values.used) - base;
        if (size > arena_size or start > arena_size - size) return null;
        values.used = @intCast(start + size);
        values.touched = @max(values.touched, values.used);
        return values.buffer[start..].ptr;
    }

    /// Only the last value grows where it is.
    fn resize(
        context: *anyopaque,
        memory: []u8,
        _: std.mem.Alignment,
        size: usize,
        _: usize,
    ) bool {
        const values: *Arena = @ptrCast(@alignCast(context));
        const start = @intFromPtr(memory.ptr) - @intFromPtr(&values.buffer);
        assert(start + memory.len <= values.used);
        if (start + memory.len != values.used) return size <= memory.len;
        if (size > arena_size - start) return false;
        values.used = @intCast(start + size);
        values.touched = @max(values.touched, values.used);
        return true;
    }

    fn remap(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        address: usize,
    ) ?[*]u8 {
        return if (resize(context, memory, alignment, size, address)) memory.ptr else null;
    }

    fn free(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
};

/// The values of a worker's run, from the machine: given back, all of
/// them, when the run ends.
const Run = struct {
    heap: std.heap.ArenaAllocator,
    /// The bytes asked for so far, those given back or outgrown counted
    /// too: what is held to `run_size_max`.
    asked: usize = 0,

    fn alloc(
        context: *anyopaque,
        size: usize,
        alignment: std.mem.Alignment,
        address: usize,
    ) ?[*]u8 {
        const values: *Run = @ptrCast(@alignCast(context));
        if (size > run_size_max - values.asked) return null;
        values.asked += size;
        return values.heap.allocator().rawAlloc(size, alignment, address);
    }

    fn resize(
        context: *anyopaque,
        held: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        address: usize,
    ) bool {
        const values: *Run = @ptrCast(@alignCast(context));
        if (size <= held.len) return values.heap.allocator().rawResize(
            held,
            alignment,
            size,
            address,
        );
        if (size - held.len > run_size_max - values.asked) return false;
        if (!values.heap.allocator().rawResize(held, alignment, size, address)) return false;
        values.asked += size - held.len;
        return true;
    }

    fn remap(
        context: *anyopaque,
        held: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        address: usize,
    ) ?[*]u8 {
        return if (resize(context, held, alignment, size, address)) held.ptr else null;
    }

    fn free(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
};

var arena: Arena = .{};
var refusal: Refusal = .{};
var run: ?Run = null;

/// What may dispatch a worker now (`worker.zig`): nothing, the handle of
/// a request or of a cron, or the handle of an action a worker's run
/// submitted, which takes that run's place and dispatches one at most.
pub const Dispatching = enum { closed, handle, handle_submitted };

/// The statements of the phase that runs (`statement.zig`).
pub var statements: [statements_size]u8 = @splat(0);
pub var statements_used: u32 = 0;
/// The page's pieces (`page.zig`).
pub var page: [page_size]u8 = @splat(0);
pub var page_used: u32 = 0;
/// The workers the handle dispatched, each as its answer has it:
/// `[name_len: u8][name][args_len: u16 BE][id: 16 LE][data: JSON]`.
pub var dispatches: [dispatches_size]u8 = @splat(0);
pub var dispatches_used: u32 = 0;
pub var dispatches_count: u8 = 0;
pub var dispatching: Dispatching = .closed;
/// The files the handle deletes (`packs.zig`).
pub var deletes: [deletes_size]u8 = @splat(0);
pub var deletes_used: u32 = 0;
pub var deletes_count: u8 = 0;
/// The names of packed files the server vouched for in this CALL: its
/// own bytes, and none when it came with no file.
pub var packs: []const u8 = "";

/// A worker's run begins: its values are the machine's from here to
/// `run_end`. Only a process of workers, and one run at a time.
pub fn run_begin() void {
    assert(run == null);
    assert(refused() == null);
    assert(arena.used == 0);
    run = .{ .heap = std.heap.ArenaAllocator.init(std.heap.page_allocator) };
}

/// The run has ended and its answer is written: everything it was given
/// goes back to the machine, and what it used here is zeros again.
pub fn run_end() void {
    run.?.heap.deinit();
    run = null;
    clear();
}

pub fn run_on() bool {
    return run != null;
}

pub fn allocator() std.mem.Allocator {
    if (run) |*values| return .{ .ptr = values, .vtable = &.{
        .alloc = Run.alloc,
        .resize = Run.resize,
        .remap = Run.remap,
        .free = Run.free,
    } };
    return .{ .ptr = &arena, .vtable = &.{
        .alloc = Arena.alloc,
        .resize = Arena.resize,
        .remap = Arena.remap,
        .free = Arena.free,
    } };
}

/// Refuse the CALL, unless it is refused already: the first reason is
/// the one said, as what follows is often its consequence.
pub fn refuse(class: Class, comptime format: []const u8, values: anytype) void {
    if (refusal.class != null) return;
    refusal.class = class;
    var stream = std.io.fixedBufferStream(&refusal.text_buffer);
    stream.writer().print(format, values) catch {
        // Cut at what a failure carries, on a character.
        const stopped = wire.text_stopped(&refusal.text_buffer);
        refusal.text_size = @intCast(stopped.len);
        return;
    };
    refusal.text_size = @intCast(stream.pos);
    assert(refusal.text_size > 0);
}

/// Refuse the CALL: its values do not fit the arena.
pub fn refuse_full() void {
    if (run != null) {
        return refuse(.limit, "the values of one worker's run, its data, the rows of its " ++
            "queries and its files, are more than {d} bytes (run_size_max)", .{run_size_max});
    }
    refuse(.limit, "the values of one request are more than the {d} bytes there are for " ++
        "them (arena_size)", .{arena_size});
}

pub fn refused() ?*const Refusal {
    return if (refusal.class == null) null else &refusal;
}

/// Write zeros over the statements of a phase that is done with them: a
/// request of one trip has a prefetch's and then a handle's.
pub fn statements_clear() void {
    assert(refused() == null);
    @memset(statements[0..statements_used], 0);
    statements_used = 0;
}

/// The same, of a read a worker asked, which may have been refused: its
/// bytes went into the QUERY, or nowhere.
pub fn statements_drop() void {
    assert(run != null or refused() != null);
    @memset(statements[0..statements_used], 0);
    statements_used = 0;
}

/// The run's failure is taken to be written into its RESULT.
pub fn refusal_clear() void {
    assert(run != null);
    assert(refused() != null);
    refusal = .{};
}

/// Write zeros over what the CALL used, for the next.
pub fn clear() void {
    @memset(arena.buffer[0..arena.touched], 0);
    arena.used = 0;
    arena.touched = 0;
    @memset(statements[0..statements_used], 0);
    statements_used = 0;
    @memset(page[0..page_used], 0);
    page_used = 0;
    @memset(dispatches[0..dispatches_used], 0);
    dispatches_used = 0;
    dispatches_count = 0;
    dispatching = .closed;
    @memset(deletes[0..deletes_used], 0);
    deletes_used = 0;
    deletes_count = 0;
    packs = "";
    refusal = .{};
    assert(refused() == null);
}

/// Whether every byte is as it was before the first CALL. It walks all
/// of them: for tests.
pub fn untouched() bool {
    return arena.used == 0 and arena.touched == 0 and run == null and
        statements_used == 0 and page_used == 0 and refused() == null and
        dispatches_used == 0 and dispatches_count == 0 and dispatching == .closed and
        refusal.text_size == 0 and deletes_used == 0 and deletes_count == 0 and
        packs.len == 0 and zeros(&deletes) and
        zeros(&arena.buffer) and zeros(&statements) and zeros(&page) and
        zeros(&dispatches) and zeros(&refusal.text_buffer);
}

/// Whether `bytes` are all zero, 64 at a time. The tests ask it of all the
/// memory after each of 20,000 CALLs, and a byte at a time (`stdx.zeroed`)
/// took a build that is not optimized past a test's five minutes on Arm.
fn zeros(bytes: []const u8) bool {
    const size = 64;
    const whole = bytes.len - bytes.len % size;
    var at: usize = 0;
    while (at < whole) : (at += size) {
        const chunk: @Vector(size, u8) = bytes[at..][0..size].*;
        if (@reduce(.Or, chunk) != 0) return false;
    }
    return stdx.zeroed(bytes[whole..]);
}
