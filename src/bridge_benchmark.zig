//! The sidecar bridge, its parts measured apart.
//!
//! The bridge is what a request pays to be answered by another process:
//! the server writes a CALL into shared memory and publishes it, a
//! process takes it and answers, the server collects the answer. This
//! file times each of those with the functions the server and a process
//! call (`shm_bus.zig`, `shm_process.zig`, `protocol.zig`), never a copy
//! of them, on a region made and mapped as a server and a process make
//! and map theirs. There is no HTTP, no SQL and no handler: the answer is
//! a fixed page.
//!
//! **What is reported**, each for three sizes of CALL and answer
//! (`sizes`):
//!
//!   - `bridge_server_publish_<size>`: the CALL built in the slot and
//!     published (`build_call`, `finalize_slot_send`).
//!   - `bridge_zig_take_<size>`: a process takes it (`Core.take`).
//!   - `bridge_zig_answer_<size>`: the process builds its answer in its
//!     own memory and hands it over (`build_result`, `Core.finish`).
//!   - `bridge_server_collect_<size>`: the server collects the answer
//!     (`poll_responses`).
//!   - `bridge_checksum_<size>`: the checksums of one call by themselves:
//!     the CALL's twice, the answer's twice.
//!   - `bridge_copy_<size>`: the copies of one call by themselves: the
//!     CALL's bytes twice, the answer's twice.
//!   - `bridge_handoff_empty`: the four parts together for a CALL and an
//!     answer of next to no bytes: the words and the bookkeeping.
//!   - `bridge_round_trip_<size>_depth_<n>`: calls a second between two
//!     processes, one at a time and eight in flight.
//!
//! A language's half is `bridge_<language>_take_` and `_answer_`: Zig's
//! here, Node's in `packages/ts/test/bridge_benchmark.ts`, which takes
//! and answers through the real addon. A language that comes later uses
//! the same names.
//!
//! **Kept from `dte/bench.zig` and TigerBeetle's benchmarks:** the
//! harness (`Bench`), parameters with a smoke and a real value, a fixed
//! number of samples and the third fastest of them (`estimate`), one
//! `label = value unit` line a figure, a hash of the run, a budget in
//! smoke mode.
//!
//! **Where it differs, and why:**
//!
//!   - The parts are timed in the thread's processor time
//!     (`CLOCK_THREAD_CPUTIME_ID`), not `Bench.start` and `stop`'s
//!     monotonic clock. They are compared in CI, base against head, on a
//!     machine shared with others (`src/scripts/bridge_compare.zig`),
//!     and time the thread did not run is not the code's. Reading that
//!     clock is a system call, so beside every interval measured one
//!     with nothing in it is measured too, and taken off it (`Lap.empty`).
//!   - A sample is several cycles of `slot_count` calls, each part
//!     summed over them: one call's part is tens of nanoseconds, under
//!     what the clock resolves.
//!   - The round trip forks a second process. Two processes are what is
//!     measured there; a thread would share this one's memory and caches.
//!     It is timed by the monotonic clock: calls a second is elapsed
//!     time's. It is recorded and never judged: it depends on which
//!     processors the two are given.
//!
//! **Actionability:** a part that moves alone names its function. The
//! checksum and the copies move with the bytes; `bridge_handoff_empty`
//! moves with the words and the server's bookkeeping. If take moves and
//! the checksum does not, look at the copy and the parse.
//!
//! **Instructions, beside time.** This file is also a program,
//! `bridge-count` (`main`): the four parts of a fixed number of calls of
//! one size and nothing else, with no clock and no second process, to be
//! run under an instruction counter (`src/scripts/bridge_compare.zig`,
//! `instructions`). The same instructions run on every machine, so the
//! count does not move with the runner as time does.
//!
//! **Budgets:** `docs/internal/benchmark-budgets.md#bridge_benchmarkzig`.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");

const processor = @import("dte/processor.zig");
const protocol = @import("dte/protocol.zig");
const shm_bus = @import("dte/shm_bus.zig");
const shm_layout = @import("dte/shm_layout.zig");
const shm_process = @import("dte/shm_process.zig");

const stdx = @import("stdx");
const Duration = stdx.Duration;

const Bench = @import("dte/bench.zig");

/// The most slots a server has (`constants.pipeline_slots_max`'s bound).
/// A cycle is one call in each, so that a reading of the clock is shared
/// by this many calls.
const slot_count = 32;
const Bus = shm_bus.SharedMemoryBusType(.{ .slot_count = slot_count });

/// The most samples; smoke mode takes the fewest `Bench.estimate` allows.
const samples_max = 35;
const samples_smoke = 8;

/// How many CALLs are in flight in the round trip's two runs.
const depths = [_]u8{ 1, 8 };

/// The process the CALLs are for, as it would say in READY.
const process_id: u64 = 0x6272_6964_6765;

const call_name = "handle_render";

const Size = struct {
    name: []const u8,
    /// The CALL's args and the answer's page, in bytes. The frames are
    /// these and their headers (`call_frame_size`, `answer_frame_size`).
    call: u32,
    answer: u32,
    /// For the four parts of one call together, in smoke mode (Debug).
    budget_ns_smoke_max: u64,
};

/// About those of a login page, a page of one row and a list of fifteen.
/// Budgets, and what was measured: docs/internal/benchmark-budgets.md.
const sizes = [_]Size{
    .{ .name = "small", .call = 200, .answer = 300, .budget_ns_smoke_max = 30_000 },
    .{ .name = "medium", .call = 2048, .answer = 4096, .budget_ns_smoke_max = 250_000 },
    .{ .name = "large", .call = 16384, .answer = 32768, .budget_ns_smoke_max = 2_000_000 },
};

/// Next to no bytes: the smallest CALL and the smallest answer.
const size_empty: Size = .{ .name = "empty", .call = 0, .answer = 0, .budget_ns_smoke_max = 0 };

fn call_frame_size(size: Size) u32 {
    return @as(u32, 1 + 8 + 2 + call_name.len) + size.call;
}

fn answer_frame_size(size: Size) u32 {
    return protocol.result_prefix_size + size.answer;
}

comptime {
    for (sizes) |size| {
        // The answer's length rides in the CALL's first bytes.
        assert(size.call >= 4);
        assert(call_frame_size(size) <= protocol.frame_max);
        assert(answer_frame_size(size) <= protocol.frame_max);
    }
}

/// What the server's callbacks count: every answer collected, and its
/// bytes, checked against what was sent after every cycle.
const Collected = struct {
    frames: u64 = 0,
    bytes: u64 = 0,

    fn on_frame(context: *anyopaque, _: u8, frame: []const u8) void {
        const collected: *Collected = @ptrCast(@alignCast(context));
        collected.frames += 1;
        collected.bytes += frame.len;
    }

    fn on_broken(_: *anyopaque, slot: u8, why: []const u8) void {
        std.debug.panic("bridge benchmark: slot {d}: answer not whole: {s}", .{ slot, why });
    }
};

/// A CALL a process took and has not answered: what `answer` needs of it
/// once the one copy buffer holds a later CALL.
const Held = struct {
    ticket: shm_process.Ticket,
    request_id: u64,
    answer: u32,
};

/// Both halves in one thread: the server's bus on a named region, and
/// the region mapped again as a process maps it.
const Bridge = struct {
    bus: *Bus,
    collected: *Collected,
    map: shm_process.RequestsMap,
    core: shm_process.Core,
    held: [slot_count]Held = undefined,
    /// A process's one copy of the CALL it is taking, as the Zig
    /// sidecar's and the addon's.
    copy: shm_process.Frame,
    /// Where a process builds its answer, as they do: its own memory.
    page: []u8,
    /// Args and pages are cut from these bytes.
    bytes: []u8,
    request_id: u64 = 1,
    name_buf: [48]u8 = undefined,
    name_len: usize = 0,

    fn init(bridge: *Bridge, arena: std.mem.Allocator, seed: u64) !void {
        const bus = try arena.create(Bus);
        bus.* = .{};
        const collected = try arena.create(Collected);
        collected.* = .{};
        // One region a process: its id names it.
        const name = try std.fmt.bufPrint(
            &bridge.name_buf,
            "framework-bridge-benchmark-{d}",
            .{std.c.getpid()},
        );
        try bus.create(name, Collected.on_frame, Collected.on_broken, collected);
        errdefer bus.deinit();

        const bytes = try arena.alloc(u8, 64 * 1024);
        var prng = stdx.PRNG.from_seed(seed);
        prng.fill(bytes);
        const map = try shm_process.RequestsMap.open(name, slot_count);
        bridge.* = .{
            .bus = bus,
            .collected = collected,
            .map = map,
            .core = shm_process.Core.init(map.slots, process_id),
            .copy = shm_process.Frame.init(try arena.alloc(u8, protocol.frame_max)),
            .page = try arena.alloc(u8, protocol.frame_max),
            .bytes = bytes,
            .name_buf = bridge.name_buf,
            .name_len = name.len,
        };
        assert(bridge.map.slots.len == slot_count);
    }

    fn deinit(bridge: *Bridge) void {
        bridge.map.close();
        bridge.bus.deinit();
    }

    fn region_name(bridge: *const Bridge) []const u8 {
        return bridge.name_buf[0..bridge.name_len];
    }

    /// The answer's length where a process reads it: the first bytes of
    /// the args of every CALL of this size.
    fn size_set(bridge: *Bridge, size: Size) void {
        std.mem.writeInt(u32, bridge.bytes[0..4], size.answer, .little);
    }

    /// The server's half of a call, first part.
    fn publish(bridge: *Bridge, slot: u8, size: Size) void {
        const buf = bridge.bus.get_slot_request_buf(slot).?;
        const len = protocol.build_call(
            buf,
            bridge.request_id,
            call_name,
            bridge.bytes[0..size.call],
        ).?;
        assert(len == call_frame_size(size));
        bridge.request_id += 1;
        bridge.bus.finalize_slot_send(slot, @intCast(len), process_id);
    }

    /// The process's half, first part: the CALL of `slot`, which is the
    /// next the core finds (it looks first at the slot after the one it
    /// served last, and a cycle publishes them in order).
    fn take(bridge: *Bridge, slot: u8) void {
        switch (bridge.core.take(&bridge.copy)) {
            .call => |call| {
                assert(call.ticket.slot() == slot);
                bridge.held[slot] = .{
                    .ticket = call.ticket,
                    .request_id = call.request_id,
                    .answer = answer_size(call.args),
                };
            },
            .none, .busy => @panic("bridge benchmark: a CALL was not taken"),
        }
    }

    /// The process's half, second part.
    fn answer(bridge: *Bridge, slot: u8) void {
        const held = bridge.held[slot];
        answer_write(&bridge.core, held, bridge.page, bridge.bytes);
    }

    /// The server's half, second part: every slot's answer.
    fn collect(bridge: *Bridge) void {
        bridge.bus.poll_responses();
    }
};

/// How long an answer a CALL asks for: its args' first four bytes, or
/// nothing when it has none.
fn answer_size(args: []const u8) u32 {
    if (args.len < 4) return 0;
    return std.mem.readInt(u32, args[0..4], .little);
}

/// A process's answer: the page built in `page`, its own memory, then
/// the finish, which copies it into the slot. What `zig_sidecar.zig` does
/// with its own page.
fn answer_write(core: *shm_process.Core, held: Held, page: []u8, bytes: []const u8) void {
    const len = protocol.build_result(
        page,
        held.request_id,
        .success,
        bytes[0..held.answer],
    ).?;
    const finished = core.finish(held.ticket, page[0..len]);
    assert(finished == .ok);
}

/// The calling thread's processor time.
fn processor_time() u64 {
    const time = posix.clock_gettime(.THREAD_CPUTIME_ID) catch
        @panic("bridge benchmark: no processor time for a thread");
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

/// Processor time between one reading and the next.
const Lap = struct {
    last: u64,

    fn start() Lap {
        return .{ .last = processor_time() };
    }

    fn next(lap: *Lap) u64 {
        const now = processor_time();
        assert(now >= lap.last);
        const elapsed = now - lap.last;
        lap.last = now;
        return elapsed;
    }

    /// What two readings with nothing between them differ by. Every
    /// interval measured holds as much, so it is measured beside each,
    /// on the same processor at the same moment, and taken off it.
    fn empty(lap: *Lap) u64 {
        _ = lap.next();
        return lap.next();
    }
};

const Run = struct {
    bench: *const Bench,
    samples: u64,
    cycles: u64,

    /// One call's time, from the samples of `cycles` cycles each (the
    /// clock's own share taken off already): the estimate, over the calls.
    fn per_call(run: Run, samples: []Duration) Duration {
        assert(samples.len == run.samples);
        const estimate = run.bench.estimate(samples);
        return .{ .ns = estimate.ns / (run.cycles * slot_count) };
    }
};

const Parts = struct {
    publish: Duration,
    take: Duration,
    answer: Duration,
    collect: Duration,

    fn total(parts: Parts) Duration {
        return .{ .ns = parts.publish.ns + parts.take.ns + parts.answer.ns + parts.collect.ns };
    }
};

/// The four parts of a call, each over a whole cycle before the next
/// begins, as a server with every slot in flight does them.
fn parts_measure(bridge: *Bridge, run: Run, size: Size) Parts {
    var samples: [4][samples_max]Duration = undefined;
    bridge.size_set(size);
    for (0..run.samples) |sample| {
        var sums: [4]u64 = @splat(0);
        var clock: u64 = 0;
        for (0..run.cycles) |_| {
            const frames_before = bridge.collected.frames;
            const bytes_before = bridge.collected.bytes;
            var lap = Lap.start();
            for (0..slot_count) |slot| bridge.publish(@intCast(slot), size);
            sums[0] += lap.next();
            for (0..slot_count) |slot| bridge.take(@intCast(slot));
            sums[1] += lap.next();
            for (0..slot_count) |slot| bridge.answer(@intCast(slot));
            sums[2] += lap.next();
            bridge.collect();
            sums[3] += lap.next();
            clock += lap.empty();
            // Every answer came back whole, and no other.
            assert(bridge.collected.frames == frames_before + slot_count);
            assert(bridge.collected.bytes ==
                bytes_before + @as(u64, slot_count) * answer_frame_size(size));
        }
        for (&samples, sums) |*part, sum| part[sample] = .{ .ns = sum -| clock };
    }
    return .{
        .publish = run.per_call(samples[0][0..run.samples]),
        .take = run.per_call(samples[1][0..run.samples]),
        .answer = run.per_call(samples[2][0..run.samples]),
        .collect = run.per_call(samples[3][0..run.samples]),
    };
}

/// The checksums of one call and nothing else: each side checks or
/// stamps each frame, so the CALL's twice and the answer's twice, with
/// the function the bridge calls.
fn checksum_measure(bridge: *Bridge, run: Run, size: Size, counter: *u64) Duration {
    var samples: [samples_max]Duration = undefined;
    const call_len = call_frame_size(size);
    const answer_len = answer_frame_size(size);
    for (samples[0..run.samples]) |*sample| {
        var lap = Lap.start();
        for (0..run.cycles * slot_count) |index| {
            // Other bytes each time: nothing to remember.
            bridge.bytes[8] = @truncate(index);
            counter.* +%= shm_layout.crc_frame(call_len, bridge.bytes);
            counter.* +%= shm_layout.crc_frame(call_len, bridge.bytes);
            counter.* +%= shm_layout.crc_frame(answer_len, bridge.bytes);
            counter.* +%= shm_layout.crc_frame(answer_len, bridge.bytes);
        }
        const elapsed = lap.next();
        sample.* = .{ .ns = elapsed -| lap.empty() };
    }
    return run.per_call(samples[0..run.samples]);
}

/// The copies of one call and nothing else: the args into the request
/// area and out of it, the page into the answer area and out of it.
fn copy_measure(bridge: *Bridge, run: Run, size: Size, counter: *u64) Duration {
    var samples: [samples_max]Duration = undefined;
    const call_len = call_frame_size(size);
    const answer_len = answer_frame_size(size);
    const target = bridge.copy.bytes;
    for (samples[0..run.samples]) |*sample| {
        var lap = Lap.start();
        for (0..run.cycles * slot_count) |index| {
            bridge.bytes[8] = @truncate(index);
            stdx.copy_disjoint(.inexact, u8, target, bridge.bytes[0..call_len]);
            stdx.copy_disjoint(.inexact, u8, target[call_len..], bridge.bytes[0..call_len]);
            stdx.copy_disjoint(.inexact, u8, target, bridge.bytes[0..answer_len]);
            stdx.copy_disjoint(.inexact, u8, target[answer_len..], bridge.bytes[0..answer_len]);
            std.mem.doNotOptimizeAway(target.ptr);
        }
        const elapsed = lap.next();
        sample.* = .{ .ns = elapsed -| lap.empty() };
        counter.* +%= target[answer_len];
    }
    return run.per_call(samples[0..run.samples]);
}

// ---------------------------------------------------------------------
// Two processes.
// ---------------------------------------------------------------------

/// The second process: it maps the region by its name and answers every
/// CALL that is its own, as `zig_sidecar.zig` does, until its parent is
/// gone or kills it.
fn process_run(region: []const u8, parent: posix.pid_t, bytes: []const u8) noreturn {
    const map = shm_process.RequestsMap.open(region, slot_count) catch posix.exit(1);
    var core = shm_process.Core.init(map.slots, process_id);
    const allocator = std.heap.page_allocator;
    var copy = shm_process.Frame.init(allocator.alloc(u8, protocol.frame_max) catch posix.exit(1));
    const page = allocator.alloc(u8, protocol.frame_max) catch posix.exit(1);
    // With one processor for both, the server cannot publish while this
    // looks (`processor.zig`).
    const processor_one = processor.one();
    var looks: u32 = 0;
    while (true) {
        looks +%= 1;
        if (looks % 4096 == 0 and std.c.getppid() != parent) posix.exit(0);
        var found = false;
        // Every CALL that waits, as a pass over the slots was.
        for (0..slot_count) |_| {
            switch (core.take(&copy)) {
                .call => |call| {
                    found = true;
                    answer_write(&core, .{
                        .ticket = call.ticket,
                        .request_id = call.request_id,
                        .answer = answer_size(call.args),
                    }, page, bytes);
                },
                .none => break,
                .busy => unreachable, // one thread
            }
        }
        if (!found and processor_one) processor.yield();
    }
}

const Pair = struct {
    child: posix.pid_t,

    fn start(bridge: *Bridge) !Pair {
        const parent = std.c.getpid();
        const child = try posix.fork();
        if (child == 0) process_run(bridge.region_name(), parent, bridge.bytes);
        return .{ .child = child };
    }

    fn stop(pair: Pair) void {
        posix.kill(pair.child, posix.SIG.KILL) catch {};
        _ = posix.waitpid(pair.child, 0);
    }
};

/// How long the server waits for an answer before it says the second
/// process is not answering: it answers in microseconds.
const answer_wait_max: Duration = .{ .ns = 20 * std.time.ns_per_s };

/// Calls a second with `depth` CALLs in flight for `duration`, the
/// second process answering.
fn round_trip(bridge: *Bridge, bench: *Bench, size: Size, depth: u8, duration: Duration) u64 {
    assert(depth >= 1);
    assert(depth <= slot_count);
    assert(duration.ns > 0);
    const time = bench.time.time();
    const processor_one = processor.one();
    bridge.size_set(size);
    // One call first: the second process is there, and its pages are.
    round_trip_send(bridge, size, 1);
    round_trip_drain(bridge, time);

    const frames_start = bridge.collected.frames;
    const bytes_start = bridge.collected.bytes;
    const start = time.monotonic();
    var elapsed: Duration = .{ .ns = 0 };
    while (elapsed.ns < duration.ns) {
        // The clock is read once for many looks.
        for (0..256) |_| {
            const frames_before = bridge.collected.frames;
            round_trip_send(bridge, size, depth);
            bridge.collect();
            if (bridge.collected.frames == frames_before and processor_one) processor.yield();
        }
        elapsed = time.monotonic().duration_since(start);
        if (elapsed.ns > duration.ns + answer_wait_max.ns) {
            @panic("bridge benchmark: the second process stopped answering");
        }
    }
    const frames = bridge.collected.frames - frames_start;
    round_trip_drain(bridge, time);
    const frames_all = bridge.collected.frames - frames_start;
    assert(bridge.collected.bytes - bytes_start == frames_all * answer_frame_size(size));
    return frames * std.time.ns_per_s / elapsed.ns;
}

/// A CALL into each of the first `depth` slots that is free.
fn round_trip_send(bridge: *Bridge, size: Size, depth: u8) void {
    for (0..depth) |slot| {
        if (bridge.bus.slot_available(@intCast(slot))) bridge.publish(@intCast(slot), size);
    }
}

/// Wait for every CALL in flight.
fn round_trip_drain(bridge: *Bridge, time: @import("dte/time.zig").Time) void {
    const start = time.monotonic();
    for (0..slot_count) |slot| {
        while (!bridge.bus.slot_available(@intCast(slot))) {
            bridge.collect();
            if (time.monotonic().duration_since(start).ns > answer_wait_max.ns) {
                @panic("bridge benchmark: the second process did not answer");
            }
        }
    }
}

/// `bridge-count <size> <cycles>`: `cycles` cycles of `slot_count` calls
/// of that size, each through the four parts. Nothing is timed and
/// nothing printed: what is read is the count of the instructions it
/// ran, and `cycles` of 0 says what the start and the end cost.
pub fn main() !void {
    var arena_instance = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_instance.deinit();

    var args = try std.process.argsWithAllocator(arena_instance.allocator());
    _ = args.next();
    const size_name = args.next() orelse return error.SizeMissing;
    const cycles_text = args.next() orelse return error.CyclesMissing;
    if (args.next() != null) return error.ArgumentsUnknown;
    const cycles = try std.fmt.parseInt(u32, cycles_text, 10);
    const size = inline for (sizes) |size| {
        if (std.mem.eql(u8, size.name, size_name)) break size;
    } else return error.SizeUnknown;

    var bridge: Bridge = undefined;
    // The seed of every benchmark (`bench.zig`): the same bytes each run.
    try bridge.init(arena_instance.allocator(), 42);
    defer bridge.deinit();

    bridge.size_set(size);
    for (0..cycles) |_| {
        for (0..slot_count) |slot| bridge.publish(@intCast(slot), size);
        for (0..slot_count) |slot| bridge.take(@intCast(slot));
        for (0..slot_count) |slot| bridge.answer(@intCast(slot));
        bridge.collect();
    }
    assert(bridge.collected.frames == @as(u64, cycles) * slot_count);
    assert(bridge.collected.bytes == bridge.collected.frames * answer_frame_size(size));
}

test "benchmark: bridge" {
    // The region is a file of /dev/shm, and the second process a fork.
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var bench: Bench = .init();
    defer bench.deinit();

    const samples = bench.parameter("samples", samples_smoke, samples_max);
    const cycles = bench.parameter("cycles", 1, 8);
    const round_trip_ms = bench.parameter("round_trip_ms", 5, 300);
    assert(samples >= samples_smoke);
    assert(samples <= samples_max);
    assert(cycles >= 1);

    var arena_instance = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_instance.deinit();

    var bridge: Bridge = undefined;
    try bridge.init(arena_instance.allocator(), bench.seed);
    defer bridge.deinit();

    const run: Run = .{
        .bench = &bench,
        .samples = samples,
        .cycles = cycles,
    };

    var counter: u64 = 0;
    inline for (sizes) |size| {
        const parts = parts_measure(&bridge, run, size);
        const n = "_" ++ size.name ++ " = {d} ns";
        bench.report("bridge_server_publish" ++ n, .{parts.publish.ns});
        bench.report("bridge_zig_take" ++ n, .{parts.take.ns});
        bench.report("bridge_zig_answer" ++ n, .{parts.answer.ns});
        bench.report("bridge_server_collect" ++ n, .{parts.collect.ns});
        bench.report("bridge_checksum" ++ n, .{
            checksum_measure(&bridge, run, size, &counter).ns,
        });
        bench.report("bridge_copy" ++ n, .{copy_measure(&bridge, run, size, &counter).ns});
        bench.assert_budget(
            parts.total(),
            .{ .ns = size.budget_ns_smoke_max },
            "bridge_" ++ size.name,
        );
    }
    const empty = parts_measure(&bridge, run, size_empty);
    bench.report("bridge_handoff_empty = {d} ns", .{empty.total().ns});

    const pair = try Pair.start(&bridge);
    defer pair.stop();

    inline for (sizes) |size| {
        inline for (depths) |depth| {
            const calls = round_trip(&bridge, &bench, size, depth, .ms(round_trip_ms));
            bench.report(
                "bridge_round_trip_" ++ size.name ++ "_depth_{d} = {d} calls/s",
                .{ depth, calls },
            );
        }
    }

    // See "benchmark: API tutorial" in dte/bench.zig: the hash of the run.
    bench.report("bridge answers {d}, bytes {d}, counter {x:0>16}", .{
        bridge.collected.frames,
        bridge.collected.bytes,
        counter,
    });
}
