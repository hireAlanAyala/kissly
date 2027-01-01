//! The transfer test: the core as a library, between separate processes.
//!
//! This program is the server's side, its real code (`dte/shm_bus.zig`,
//! `dte/worker_dispatch.zig`). The other side is processes written in C
//! over the library's header and nothing else
//! (`packages/core/test/transfer_client.c`), as an adapter in any
//! language is. Every byte either side sends is computed from the CALL's
//! request id and a seed (`Content`), in both languages, and every byte
//! that arrives is compared.
//!
//! A message is one exchange through the shared memory, both of its
//! frames compared: a request's CALL and its RESULT, a worker's CALL and
//! its RESULT, or a QUERY of a run and its QUERY_RESULT. Sizes run from
//! nothing to the largest a frame holds, and a run of `transfer` checks
//! that it sent both.
//!
//! Then the faults, one at a time (`scenarios`). Each is a way the
//! hand-off can go wrong, planted in the library (`shm_process.Planted`,
//! `sidecar_core_planted.zig`), made by the client against the shipped
//! library, or made by this server against the protocol. Each names how
//! it must be caught, and is caught that way or the test fails; where a
//! fault needs two sides to meet, one side waits for the other, so that
//! no scenario passes or fails by timing.
//!
//! Some faults leave a frame that is of the right request, inside its
//! area, and wrong: a copy cut short, a byte written over. A frame has no
//! checksum, so a real server may take them as they are, and only this
//! test's compare of every byte sees them every time. Those scenarios say so
//! (`Scenario.unseen`) and are listed at the end of a run;
//! `docs/internal/sidecar-protocol.md`, "What nobody is told of".
//!
//!   transfer_driver --client=<path> --client-planted=<path>
//!       [--messages=<n>] [--seed=<n>] [--only=<scenario>]
//!
//! Every scenario runs in a process of its own (`--only`), one after
//! the other. The everyday run (`zig build test-transfer`) is under a
//! minute; the full one is `--messages=5000000`
//! (`zig build test-transfer-full`).

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;
const stdx = @import("stdx");
const constants = @import("dte/constants.zig");
const protocol = @import("dte/protocol.zig");
const shm_layout = @import("dte/shm_layout.zig");
const shm_process = @import("dte/shm_process.zig");
const testing_paths = @import("dte/testing/paths.zig");

/// As many slots as a server's request region has by default.
const bus_slots = 8;
const Bus = @import("dte/shm_bus.zig").SharedMemoryBusType(.{ .slot_count = bus_slots });
const Workers = @import("dte/worker_dispatch.zig").WorkerDispatchType(
    constants.worker_processes_max,
);

comptime {
    assert(builtin.os.tag == .linux);
    // The numbers the client writes by hand, as an adapter does.
    assert(@intFromEnum(protocol.CallTag.call) == 0x10);
    assert(@intFromEnum(protocol.CallTag.result) == 0x11);
    assert(@intFromEnum(protocol.CallTag.query) == 0x12);
    assert(@intFromEnum(protocol.CallTag.query_result) == 0x13);
    assert(@intFromEnum(protocol.ResultFlag.success) == 0x00);
    assert(@intFromEnum(protocol.QueryMode.query_all) == 0x01);
    assert(protocol.query_result_header_size == 12);
    assert(protocol.sql_max == 4096);
    assert(protocol.worker_args_max == worker_args_max);
    assert(protocol.worker_result_max == 4096);
    assert(queries_most <= constants.worker_queries_max);
    assert(request_processes + worker_processes <= clients_max);
    assert(worker_processes <= constants.worker_processes_max);
}

/// The processes of a scenario: two of each role, so that every CALL is
/// published beside another process's, and a process sees slots that
/// are not its own.
const request_processes = 2;
const worker_processes = 2;
const clients_max = 4;

/// A run asks 0 to 3 queries (the client's `queries_of`).
const queries_most = 3;
const worker_args_max = 4096;
/// A request's CALL is `[tag][id][name len][name "t"][args]`.
const request_args_max = protocol.frame_max - 12;
/// Its RESULT is `[tag][id][flag][data]`.
const answer_data_max = protocol.frame_max - 10;
/// A QUERY_RESULT is its header and the rows.
const rows_max = protocol.frame_max - protocol.query_result_header_size;

/// What READY must say of the handlers (the client's `main`).
const ready_checksum = 0x01020304;
const ready_fingerprint = 0xA0A1A2A3A4A5A6A7A8A9AAABACADAEAF;
const ready_digest = 0xB0B1B2B3B4B5B6B7B8B9BABBBCBDBEBF;

/// With nothing answered for this long, a scenario has stalled. Ten
/// seconds: a client answers in microseconds, and a machine that keeps
/// one from running for ten seconds fails the test rather than pass it.
const stall_ns_max = 10 * std.time.ns_per_s;
/// The lost wake's stall is expected, and found sooner: a CALL that
/// stands untaken for two seconds while its process sleeps.
const stall_expected_ns = 2 * std.time.ns_per_s;
/// A client has this long to connect and say READY, and to exit once
/// its socket is closed.
const client_wait_ms = 20_000;

// =====================================================================
// Content: what a frame holds, from its request id. The client's twin.
// =====================================================================

const Content = struct {
    const Kind = enum(u64) { args = 0, answer = 1, sql = 2, rows = 3 };

    fn mix(value: u64) u64 {
        var x = value +% 0x9E3779B97F4A7C15;
        x = (x ^ (x >> 30)) *% 0xBF58476D1CE4E5B9;
        x = (x ^ (x >> 27)) *% 0x94D049BB133111EB;
        return x ^ (x >> 31);
    }

    fn base(seed: u64, request_id: u64, kind: Kind, query: u64) u64 {
        return mix(seed ^ mix(request_id *% 1024 +% query * 4 +% @intFromEnum(kind)));
    }

    /// Sizes from nothing to `max`: most small, some large, and the
    /// largest and the one under it among them.
    fn size(content: u64, max: u32) u32 {
        const class = content % 1000;
        const rest = content >> 10;
        const wanted: u64 = if (class < 20)
            0
        else if (class < 780)
            rest % 257
        else if (class < 980)
            rest % 4097
        else if (class < 998)
            rest % 65537
        else if (class == 998)
            max - (if (max > 0) rest % 2 else 0)
        else
            max;
        return @intCast(@min(wanted, max));
    }

    fn fill(out: []u8, content: u64) void {
        var at: usize = 0;
        var counter: u64 = 1;
        while (at < out.len) : (counter += 1) {
            const word = mix(content +% counter);
            const part = @min(8, out.len - at);
            stdx.copy_disjoint(.exact, u8, out[at..][0..part], std.mem.asBytes(&word)[0..part]);
            at += part;
        }
    }

    comptime {
        // `fill` writes a word's bytes as the client shifts them out.
        assert(builtin.cpu.arch.endian() == .little);
    }

    fn queries_of(seed: u64, request_id: u64) u8 {
        return @intCast(mix(seed ^ (request_id *% 7 +% 3)) % (queries_most + 1));
    }
};

// =====================================================================
// Scenarios
// =====================================================================

/// What the client does beside answering (its `enum act`).
const Act = enum(u8) {
    answer = 0,
    misuse = 1,
    swap = 2,
    twice = 3,
    query_twice = 4,
    hold = 5,
    fork = 6,
    corrupt = 7,
    loop = 8,
    hold_blind = 9,
    run_query = 10,
    run_finish = 11,
    region = 12,
    descriptor = 13,
    corrupt_query = 14,
    ready_wrong = 15,
    serve = 16,
    serve_stopped = 17,
};

const Expect = union(enum) {
    /// Every byte arrived, and every client exited 0.
    passes,
    /// Every request "finished with no answer", nothing else wrong.
    nothing_answered,
    /// The server refused an answer, in these words (`shm_bus.zig`).
    server_refuses: []const u8,
    /// This test's comparison found a frame that is not what it must be.
    server_finds: []const u8,
    /// The core stopped its process, with this on standard error.
    core_aborts: []const u8,
    /// The client found it, and said this.
    client_says: []const u8,
    /// A CALL stands untaken while its process sleeps.
    stalls,
    /// The server did not take a client's READY, for this reason.
    ready_refused: []const u8,
};

const Scenario = struct {
    name: []const u8,
    /// What goes wrong, for the list.
    what: []const u8,
    planted: ?shm_process.Planted = null,
    /// The client linked with the planted library, with no fault on.
    planted_library: bool = false,
    act: Act = .answer,
    roles: enum { both, requests, workers } = .both,
    messages: u32 = 400,
    /// Nothing is published for 30 ms after every this many messages:
    /// the processes go idle, and must wake.
    pause_every: u32 = 0,
    /// The server answers the workers' queries.
    workers_poll: bool = true,
    /// What this server does against rule H, to a held slot.
    breaks: enum {
        nothing,
        gives_again,
        takes_away,
        takes_away_stops,
        /// Within the rules: a run's `cancel`, as at its deadline.
        stops_run,
        call_byte,
        rows_byte,
    } = .nothing,
    expect: Expect,
    /// A real server may take this frame as it is, and nobody is told: a
    /// parser refuses it only when the wrong bytes break its shape. This
    /// test, which knows every byte, sees it every time.
    unseen: bool = false,
};

const scenarios = [_]Scenario{
    .{
        .name = "transfer",
        .what = "nothing: every byte of every message, sizes from nothing to the largest",
        .expect = .passes,
    },
    .{
        .name = "pauses",
        .what = "nothing: the processes go idle between bursts, and wake",
        .pause_every = 25,
        .expect = .passes,
    },
    .{
        .name = "own-loop",
        .what = "nothing: the processes idle in a loop of their own, on the core's descriptor",
        .act = .loop,
        .pause_every = 25,
        .expect = .passes,
    },
    .{
        .name = "own-socket",
        .what = "nothing: the processes keep the server's socket themselves, connect and say " ++
            "READY, and open the core by the region's name",
        .act = .region,
        .pause_every = 25,
        .expect = .passes,
    },
    .{
        .name = "loop-shown",
        .what = "nothing: the processes run the loop an adapter's author is shown " ++
            "(packages/core/serve.c), for requests and for workers",
        .act = .serve,
        .messages = 2000,
        .pause_every = 25,
        .expect = .passes,
    },
    .{
        .name = "loop-stopped",
        .what = "nothing: the same loop, a run the server stops while its QUERY stands: it " ++
            "finishes, waits until the server has the slot back, and exits",
        .act = .serve_stopped,
        .roles = .workers,
        .breaks = .stops_run,
        .expect = .passes,
    },
    .{
        .name = "misuse",
        .what = "the client makes every wrong call (a dead, invented or other slot's ticket, " ++
            "a second finish, a QUERY while one stands, two threads taking, a fork's child, a " ++
            "second core by the region's name, waits under a timer signal): each is told by " ++
            "its status, and nothing reaches the server",
        .act = .misuse,
        .expect = .passes,
    },
    .{
        .name = "planted-none",
        .what = "nothing: the planted library with no fault on is the shipped one",
        .planted_library = true,
        .expect = .passes,
    },
    .{
        .name = "swapped-answers",
        .what = "the client hands each of two CALLs the other's answer: the core refuses both",
        .act = .swap,
        .roles = .requests,
        .expect = .nothing_answered,
    },
    .{
        .name = "stopped-then-finished",
        .what = "nothing: the server gives a held CALL up, and the process finishes it",
        .act = .hold,
        .roles = .requests,
        .expect = .passes,
    },
    .{
        .name = "swapped-answers-unchecked",
        .what = "the same swap, and the core does not check the answer's request id",
        .planted = .request_id_unchecked,
        .act = .swap,
        .roles = .requests,
        .expect = .{ .server_refuses = "another request's" },
    },
    .{
        .name = "done-before-bytes",
        .what = "the core stores done before the answer's bytes (a skipped order)",
        .planted = .done_before_bytes,
        .roles = .requests,
        .expect = .{ .server_refuses = "it finished with no answer" },
    },
    .{
        .name = "torn-copy",
        .what = "the core copies the answer's request id and half of what follows it",
        .planted = .torn_copy,
        .roles = .requests,
        .expect = .{ .server_finds = "the RESULT: byte " },
        .unseen = true,
    },
    .{
        .name = "stray-write",
        .what = "the process writes over a byte of an answer after the core copied it",
        .planted = .stray_write,
        .roles = .requests,
        .expect = .{ .server_finds = "the RESULT: byte " },
        .unseen = true,
    },
    .{
        .name = "stray-write-run",
        .what = "the same, of a run's result",
        .planted = .stray_write,
        .roles = .workers,
        .expect = .{ .server_finds = "the run's RESULT: byte " },
        .unseen = true,
    },
    .{
        .name = "wrong-offset",
        .what = "the core copies the answer one byte into the area",
        .planted = .wrong_offset,
        .roles = .requests,
        .expect = .{ .server_refuses = "another request's" },
    },
    .{
        .name = "length-past-end",
        .what = "the core stores a length past the answer area",
        .planted = .length_past_end,
        .roles = .requests,
        .expect = .{ .server_refuses = "a length past the area" },
    },
    .{
        .name = "stale-ticket",
        .what = "the client finishes every ticket twice, and the core does not check that " ++
            "the ticket is held (a skipped check)",
        .planted = .held_unchecked,
        .act = .twice,
        .roles = .requests,
        .expect = .{ .core_aborts = "a store into a slot this process does not hold\n" },
    },
    .{
        .name = "query-over-query",
        .what = "the client hands a QUERY over while the last stands unanswered, and the " ++
            "core does not check that one stands",
        .planted = .query_stands_unchecked,
        .act = .query_twice,
        .roles = .workers,
        .workers_poll = false,
        .expect = .{ .core_aborts = "a QUERY handed over while the run's last stands " ++
            "unanswered\n" },
    },
    .{
        .name = "descriptor-closed",
        .what = "the client closes the descriptor the core gave it to poll, and waits",
        .act = .descriptor,
        .roles = .requests,
        .expect = .{ .core_aborts = "the server's socket was closed in this process" },
    },
    .{
        .name = "descriptor-closed-close",
        .what = "the same, and the client closes its core",
        .act = .descriptor,
        .roles = .workers,
        .expect = .{ .core_aborts = "the server's socket was closed in this process" },
    },
    .{
        .name = "lost-wake",
        .what = "the core sleeps long past what its process asked",
        .planted = .wait_overlong,
        .roles = .requests,
        .pause_every = 25,
        .expect = .stalls,
    },
    .{
        .name = "fork-unchecked",
        .what = "a child made by fork is let into the core, and has the region",
        .planted = .fork_unchecked,
        .act = .fork,
        .roles = .requests,
        .expect = .{ .client_says = "used the core and was not stopped" },
    },
    .{
        .name = "wrong-byte-answer",
        .what = "the client changes one byte of an answer before it hands it over",
        .act = .corrupt,
        .roles = .requests,
        .expect = .{ .server_finds = "the RESULT: byte " },
        .unseen = true,
    },
    .{
        .name = "wrong-byte-run",
        .what = "the client changes one byte of a run's result before it hands it over",
        .act = .corrupt,
        .roles = .workers,
        .expect = .{ .server_finds = "the run's RESULT: byte " },
        .unseen = true,
    },
    .{
        .name = "wrong-byte-query",
        .what = "the client changes one byte of a QUERY's SQL before it hands it over",
        .act = .corrupt_query,
        .roles = .workers,
        .expect = .{ .server_finds = "the QUERY: byte " },
        .unseen = true,
    },
    .{
        .name = "wrong-ready",
        .what = "a client that says READY itself says another fingerprint than its handlers'",
        .act = .ready_wrong,
        .roles = .requests,
        .expect = .{ .ready_refused = "ReadyFingerprint" },
    },
    .{
        .name = "wrong-byte-call",
        .what = "the server changes one byte of a CALL before it publishes it",
        .roles = .requests,
        .breaks = .call_byte,
        .expect = .{ .client_says = "the CALL: a byte is wrong" },
        .unseen = true,
    },
    .{
        .name = "wrong-byte-rows",
        .what = "the server changes one byte of a query's rows before it answers",
        .roles = .workers,
        .breaks = .rows_byte,
        .expect = .{ .client_says = "the QUERY_RESULT: a byte is wrong" },
        .unseen = true,
    },
    .{
        .name = "slot-given-again",
        .what = "the server publishes a slot again while its process holds it",
        .act = .hold,
        .roles = .requests,
        .breaks = .gives_again,
        .expect = .{ .core_aborts = "published again while it held it" },
    },
    .{
        .name = "slot-taken-away",
        .what = "the server gives a held slot to another process; the process's next take",
        .act = .hold,
        .roles = .requests,
        .breaks = .takes_away,
        .expect = .{ .core_aborts = "given to another process while it held it" },
    },
    .{
        .name = "slot-taken-away-unseen",
        .what = "the same, to a process that takes nothing more, then the CALL stopped",
        .act = .hold_blind,
        .roles = .requests,
        .breaks = .takes_away_stops,
        .expect = .{ .core_aborts = "a slot taken from this process before it finished\n" },
    },
    .{
        .name = "run-taken-away-query",
        .what = "the server gives a run's slot to another process; the run's next QUERY",
        .act = .run_query,
        .roles = .workers,
        .breaks = .takes_away,
        .expect = .{ .core_aborts = "a slot taken from this process before it finished\n" },
    },
    .{
        .name = "run-taken-away-finish",
        .what = "the same, to a run that asks nothing more; its finish",
        .act = .run_finish,
        .roles = .workers,
        .breaks = .takes_away,
        .expect = .{ .core_aborts = "a slot taken from this process before it finished\n" },
    },
};

// =====================================================================
// What a scenario found
// =====================================================================

const Finding = union(enum) {
    /// It ran through: every message compared, every client exited 0.
    none,
    server_refused: []const u8,
    /// The server's own comparison: a byte, a length or a kind.
    wrong: []const u8,
    client_exited: struct { status: u32, stderr: []const u8 },
    stalled,
    /// A READY that is not what a client of this test says (`client_ready`).
    ready_wrong: []const u8,
};

const Client = struct {
    process: u64,
    role: protocol.ProcessRole,
    child: std.process.Child,
    socket: posix.socket_t = -1,
    exited: ?u32 = null,
    stderr: std.ArrayListUnmanaged(u8) = .empty,
};

/// One scenario's server. A global: the bus's callbacks and the workers'
/// storage reach it, and a process runs one scenario.
const Run = struct {
    scenario: *const Scenario,
    seed: u64,
    allocator: std.mem.Allocator,
    bus: *Bus,
    workers: *Workers,
    clients: stdx.BoundedArrayType(Client, clients_max) = .{},
    listener: posix.socket_t = -1,
    scratch: []u8,

    finding: Finding = .none,
    /// Requests published and not yet answered.
    requests_out: u32 = 0,
    request_id_next: u64 = 1,
    /// Messages begun (a published CALL; a run counts its queries when
    /// it is dispatched) and messages whose every byte was compared.
    begun: u64 = 0,
    compared: u64 = 0,
    bytes: u64 = 0,
    sizes_none: u64 = 0,
    sizes_largest: u64 = 0,
    nothing_answered: u64 = 0,
    queries_seen: u64 = 0,
    tick: u32 = 1,

    fn found(run: *Run, finding: Finding) void {
        // The first is the one: what follows a fault is its debris.
        if (run.finding == .none) run.finding = finding;
    }

    fn wrong(run: *Run, comptime fmt: []const u8, args: anytype) void {
        run.found(.{ .wrong = std.fmt.allocPrint(run.allocator, fmt, args) catch @panic("oom") });
    }

    const Limits = struct { least: u32 = 0, max: u32 };

    /// `bytes` is the content of `kind` for `request_id`, all of it:
    /// `least` to `max` bytes, as many as the content says.
    fn content_expect(
        run: *Run,
        bytes: []const u8,
        request_id: u64,
        kind: Content.Kind,
        query: u64,
        limits: Limits,
        what: []const u8,
    ) void {
        const content = Content.base(run.seed, request_id, kind, query);
        const size = limits.least + Content.size(content, limits.max - limits.least);
        if (bytes.len != size) {
            return run.wrong("request {d}: {s}: {d} bytes, expected {d}", .{
                request_id, what, bytes.len, size,
            });
        }
        const expected = run.scratch[0..bytes.len];
        Content.fill(expected, content);
        if (std.mem.indexOfDiff(u8, bytes, expected)) |at| {
            return run.wrong("request {d}: {s}: byte {d} of {d} is wrong", .{
                request_id, what, at, bytes.len,
            });
        }
        run.bytes += bytes.len;
        if (bytes.len == 0) run.sizes_none += 1;
        if (bytes.len == limits.max) run.sizes_largest += 1;
    }

    // --- Requests ---

    fn request_publish(run: *Run, slot: u8, owner: u64) u64 {
        const request_id = run.request_id_next;
        run.request_id_next += 1;
        const content = Content.base(run.seed, request_id, .args, 0);
        const args = run.scratch[0..Content.size(content, request_args_max)];
        Content.fill(args, content);
        const frame = run.bus.get_slot_request_buf(slot).?;
        const len = protocol.build_call(frame, request_id, "t", args).?;
        if (run.scenario.breaks == .call_byte and args.len > 0) frame[len - 1] ^= 1;
        run.bytes += args.len;
        if (args.len == 0) run.sizes_none += 1;
        if (args.len == request_args_max) run.sizes_largest += 1;
        run.bus.finalize_slot_send(slot, @intCast(len), owner);
        run.requests_out += 1;
        run.begun += 1;
        return request_id;
    }

    fn on_frame(context: *anyopaque, slot: u8, frame: []const u8) void {
        const run: *Run = @ptrCast(@alignCast(context));
        const request_id = run.bus.sent_request_ids[slot];
        run.requests_out -= 1;
        // The bus checked the id; the tag and the flag are this test's.
        if (frame.len < 10 or frame[0] != @intFromEnum(protocol.CallTag.result) or
            frame[9] != @intFromEnum(protocol.ResultFlag.success))
        {
            return run.wrong("request {d}: its answer is not a RESULT that succeeded", .{
                request_id,
            });
        }
        const limits: Limits = .{ .max = answer_data_max };
        run.content_expect(frame[10..], request_id, .answer, 0, limits, "the RESULT");
        run.compared += 1;
    }

    fn on_broken(context: *anyopaque, _: u8, why: []const u8) void {
        const run: *Run = @ptrCast(@alignCast(context));
        run.requests_out -= 1;
        if (run.scenario.expect == .nothing_answered and
            std.mem.eql(u8, why, "it finished with no answer"))
        {
            run.nothing_answered += 1;
            run.compared += 1;
            return;
        }
        run.found(.{ .server_refused = why });
    }

    // --- Workers ---

    /// The database a run's queries reach: it checks the SQL the QUERY
    /// carried, and its rows are content.
    const Storage = struct {
        pub const QueryMode = enum { query, query_all };
        raw_fault: protocol.SqlFault = .sql,

        pub fn raw_error(_: *const Storage) []const u8 {
            return "the transfer test's database answers every query";
        }

        pub fn query_raw_worker(
            _: *const Storage,
            sql: []const u8,
            _: []const u8,
            param_count: u8,
            _: QueryMode,
            out: []u8,
        ) ?[]const u8 {
            const run = &global.?;
            assert(out.len == rows_max);
            run.queries_seen += 1;
            if (sql.len < 10 or param_count != 0) {
                run.wrong("a QUERY of {d} bytes of SQL and {d} parameters", .{
                    sql.len, param_count,
                });
                return out[0..0];
            }
            // The SQL names its run and which of its queries it is.
            const request_id = std.mem.readInt(u64, sql[0..8], .big);
            const query = std.mem.readInt(u16, sql[8..10], .big);
            const limits: Limits = .{ .max = protocol.sql_max - 10 };
            run.content_expect(sql[10..], request_id, .sql, query, limits, "the QUERY");
            const rows_content = Content.base(run.seed, request_id, .rows, query);
            const rows = out[0..Content.size(rows_content, rows_max)];
            Content.fill(rows, rows_content);
            if (run.scenario.breaks == .rows_byte and rows.len > 0) rows[rows.len - 1] ^= 1;
            run.bytes += rows.len;
            if (rows.len == 0) run.sizes_none += 1;
            if (rows.len == rows_max) run.sizes_largest += 1;
            return rows;
        }
    };

    fn worker_dispatch(run: *Run, owner: u64) void {
        const slot = run.workers.acquire_slot().?;
        const request_id = run.workers.next_request_id;
        const content = Content.base(run.seed, request_id, .args, 0);
        const args = run.scratch[0..Content.size(content, worker_args_max)];
        Content.fill(args, content);
        run.bytes += args.len;
        run.workers.dispatch(
            slot,
            "w",
            args,
            .{ .op = request_id, .index = 0 },
            owner,
            run.tick,
            constants.worker_timeout_max_ticks,
        );
        run.begun += 1 + @as(u64, run.queries_expected(request_id));
    }

    fn queries_expected(run: *const Run, request_id: u64) u8 {
        const queries = Content.queries_of(run.seed, request_id);
        // The client that hands a QUERY over twice asks one at least.
        if (run.scenario.act == .query_twice and queries == 0) return 1;
        return queries;
    }

    fn workers_poll(run: *Run) void {
        const storage: Storage = .{};
        run.workers.poll_completions(&storage, run.tick);
        if (run.workers.take_cut_short()) |entry| {
            return run.wrong("run {d}: cut short: {s}", .{
                entry.request_id, @tagName(entry.run_failure),
            });
        }
        while (run.workers.take_completed()) |entry| {
            const request_id = entry.request_id;
            const queries = run.queries_expected(request_id);
            if (entry.run_failure != .none or entry.result_kind != .named or
                entry.result_operation != 1 or entry.result_id != request_id or
                entry.queries != queries)
            {
                run.wrong("run {d}: {s}, a result {s} of operation {d}, {d} queries of {d}", .{
                    request_id,                  @tagName(entry.run_failure),
                    @tagName(entry.result_kind), entry.result_operation,
                    entry.queries,               queries,
                });
            } else {
                const data = entry.result_data_slice();
                const limits: Limits = .{ .least = 2, .max = protocol.worker_result_max };
                run.content_expect(data, request_id, .answer, 0, limits, "the run's RESULT");
                run.compared += 1 + @as(u64, queries);
            }
            run.workers.release(entry);
        }
    }

    // --- The processes ---

    fn client_start(
        run: *Run,
        paths: *const Paths,
        role: protocol.ProcessRole,
        process: u64,
    ) !void {
        const scenario = run.scenario;
        const planted = scenario.planted != null or scenario.planted_library;
        var seed_buf: [24]u8 = undefined;
        var act_buf: [4]u8 = undefined;
        var fault_buf: [4]u8 = undefined;
        var process_buf: [24]u8 = undefined;
        const fault: u8 = if (scenario.planted) |fault| @intFromEnum(fault) else 0;
        const argv = [_][]const u8{
            if (planted) paths.client_planted else paths.client,
            try std.fmt.bufPrint(&seed_buf, "{d}", .{run.seed}),
            try std.fmt.bufPrint(&act_buf, "{d}", .{@intFromEnum(scenario.act)}),
            try std.fmt.bufPrint(&fault_buf, "{d}", .{fault}),
        };
        var environment = std.process.EnvMap.init(run.allocator);
        try environment.put("SHM", paths.shm);
        try environment.put("SOCK", paths.sock);
        try environment.put("FRAMEWORK_ROLE", @tagName(role));
        try environment.put(
            "FRAMEWORK_PROCESS",
            try std.fmt.bufPrint(&process_buf, "{d}", .{process}),
        );
        var child = std.process.Child.init(&argv, run.allocator);
        child.env_map = &environment;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Inherit;
        child.stderr_behavior = .Pipe;
        try child.spawn();
        _ = try posix.fcntl(child.stderr.?.handle, posix.F.SETFL, @as(
            usize,
            @as(u32, @bitCast(posix.O{ .NONBLOCK = true })),
        ));
        run.clients.push(.{ .process = process, .role = role, .child = child });
    }

    /// The next connection's READY: every field, and whose it is.
    fn client_ready(run: *Run) !void {
        try run.readable_wait(run.listener);
        const socket = try posix.accept(run.listener, null, null, posix.SOCK.CLOEXEC);
        var frame: [8 + protocol.ready_frame_size]u8 = undefined;
        var have: usize = 0;
        while (have < frame.len) {
            try run.readable_wait(socket);
            const len = try posix.read(socket, frame[have..]);
            if (len == 0) return error.ClientClosedBeforeReady;
            have += len;
        }
        const payload = frame[8..];
        if (std.mem.readInt(u32, frame[0..4], .big) != payload.len) return error.ReadyLength;
        const crc = shm_layout.crc_frame(@intCast(payload.len), payload);
        if (std.mem.readInt(u32, frame[4..8], .little) != crc) return error.ReadyChecksum;
        const ready = protocol.parse_ready_frame(payload) orelse return error.ReadyUnreadable;
        if (ready.version != protocol.protocol_version) return error.ReadyVersion;
        if (ready.registry_checksum != ready_checksum) return error.ReadyRegistry;
        if (ready.handlers_fingerprint != ready_fingerprint) return error.ReadyFingerprint;
        if (ready.build_digest != ready_digest) return error.ReadyDigest;
        for (run.clients.slice()) |*client| {
            if (client.process != ready.process) continue;
            if (client.role != ready.role) return error.ReadyRole;
            if (client.socket != -1) return error.ReadyTwice;
            client.socket = socket;
            return;
        }
        return error.ReadyProcessUnknown;
    }

    /// Wait for `fd` to have something to read, a client's exit, or the
    /// time a client has.
    fn readable_wait(run: *Run, fd: posix.fd_t) !void {
        var fds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
        var waited_ms: u32 = 0;
        while (try posix.poll(&fds, 20) == 0) : (waited_ms += 20) {
            if (run.clients_reap()) return error.ClientExited;
            if (waited_ms >= client_wait_ms) return error.ClientNeverReady;
        }
    }

    /// Reap what has exited and keep what it said. True when a client
    /// exited that had not before.
    fn clients_reap(run: *Run) bool {
        var exited_now = false;
        for (run.clients.slice()) |*client| {
            var chunk: [4096]u8 = undefined;
            while (client.stderr.items.len < 64 * 1024) {
                const len = posix.read(client.child.stderr.?.handle, &chunk) catch break;
                if (len == 0) break;
                client.stderr.appendSlice(run.allocator, chunk[0..len]) catch @panic("oom");
            }
            if (client.exited != null) continue;
            const result = posix.waitpid(client.child.id, posix.W.NOHANG);
            if (result.pid == 0) continue;
            client.exited = result.status;
            exited_now = true;
        }
        return exited_now;
    }

    fn clients_kill(run: *Run) void {
        for (run.clients.slice()) |*client| {
            if (client.exited != null) continue;
            posix.kill(client.child.id, posix.SIG.KILL) catch {};
            client.exited = posix.waitpid(client.child.id, 0).status;
        }
        _ = run.clients_reap();
    }

    /// A client that exited before the server closed its socket: what
    /// the server finds in the memory comes first (the client stored
    /// before it exited), then the exit itself.
    fn exit_found(run: *Run) void {
        run.bus.poll_responses();
        for (run.clients.slice()) |*client| {
            const status = client.exited orelse continue;
            // Give the pipe its last bytes: the process is gone.
            _ = run.clients_reap();
            run.found(.{ .client_exited = .{ .status = status, .stderr = client.stderr.items } });
        }
    }

    fn client_of(run: *Run, role: protocol.ProcessRole, nth: u64) *Client {
        var seen: u64 = 0;
        for (run.clients.slice()) |*client| {
            if (client.role != role) continue;
            if (seen == nth) return client;
            seen += 1;
        }
        unreachable;
    }

    /// Whether the process sleeps: the state in `/proc/<pid>/stat`.
    fn client_sleeps(client: *const Client) bool {
        var path_buf: [64]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buf, "/proc/{d}/stat", .{client.child.id}) catch
            unreachable;
        var stat_buf: [512]u8 = undefined;
        const stat = std.fs.cwd().readFile(path, &stat_buf) catch return false;
        // After the name, which is in brackets and may hold any byte.
        const close = std.mem.lastIndexOfScalar(u8, stat, ')') orelse return false;
        return stat.len > close + 2 and stat[close + 2] == 'S';
    }

    // --- The transfer ---

    fn transfer(run: *Run, messages: u64) void {
        const scenario = run.scenario;
        const requests = scenario.roles != .workers;
        const workers = scenario.roles != .requests;
        // A swap takes two CALLs: an even count, so that none is left
        // held for one that never comes.
        const target = if (scenario.act == .swap) messages + messages % 2 else messages;
        var prng = Content.mix(run.seed);
        var timer = std.time.Timer.start() catch unreachable;
        var progress_at: u64 = 0;
        var compared_last: u64 = 0;
        // Nothing is begun past this until every message begun is
        // compared and the processes have been left idle.
        var burst_end: u64 = if (scenario.pause_every == 0) target else scenario.pause_every;
        var looks: u64 = 0;

        while (run.finding == .none) : (looks += 1) {
            run.bus.poll_responses();
            if (workers and scenario.workers_poll) run.workers_poll();
            if (run.finding != .none) break;
            // A run begins its queries with it, so the last may pass
            // the count by three.
            if (run.compared >= target and run.begun == run.compared) break;

            if (run.begun >= burst_end and run.begun == run.compared) {
                // Past the ten milliseconds a process looks without a
                // pause: each is in its wait when the next CALL comes.
                std.time.sleep(30 * std.time.ns_per_ms);
                burst_end = run.begun + scenario.pause_every;
            }
            const begin_end = @min(target, burst_end);
            if (workers) {
                for (0..worker_processes) |nth| {
                    const owner = run.client_of(.worker, nth).process;
                    if (run.begun >= begin_end) break;
                    if (run.workers.idle(owner)) run.worker_dispatch(owner);
                }
            }
            if (requests) {
                for (0..bus_slots) |slot| {
                    if (run.begun >= begin_end) break;
                    if (!run.bus.slot_available(@intCast(slot))) continue;
                    prng = Content.mix(prng);
                    const owner = run.client_of(.requests, prng % request_processes).process;
                    _ = run.request_publish(@intCast(slot), owner);
                }
            }

            if (looks % 64 != 0) continue;
            if (run.clients_reap()) return run.exit_found();
            const now = timer.read();
            run.tick = @intCast(1 + now / (constants.tick_ms * std.time.ns_per_ms));
            if (run.compared != compared_last) {
                compared_last = run.compared;
                progress_at = now;
            }
            const stalled_ns = now - progress_at;
            if (scenario.expect == .stalls and stalled_ns > stall_expected_ns and
                run.requests_out > 0)
            {
                // Asleep, not slow: a process kept from running is not.
                var asleep = true;
                for (run.clients.slice()) |*client| asleep = asleep and client_sleeps(client);
                if (asleep) return run.found(.stalled);
            }
            if (stalled_ns > stall_ns_max) return run.found(.stalled);
        }
    }

    /// The CALL in slot 0 is held; one in slot 1, answered after it was
    /// taken, says so. Then the server gives the held CALL up, or breaks
    /// rule H on its slot, and the process finishes or is stopped.
    fn hold(run: *Run) void {
        const scenario = run.scenario;
        const client = run.client_of(.requests, 0);
        // The first request is the one the client holds.
        assert(run.request_publish(0, client.process) == 1);
        const assignment = run.bus.assignments[0];
        _ = run.request_publish(1, client.process);
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                r.bus.poll_responses();
                return r.compared == 1;
            }
        }.done)) return;
        // Not answered, and never will be read: the held CALL.
        assert(!run.bus.slot_available(0));

        const header = &run.bus.region.?.slots[0].header;
        switch (scenario.breaks) {
            .call_byte, .rows_byte, .stops_run => unreachable,
            .nothing => {
                run.bus.release(0);
                run.requests_out -= 1;
                // The process finishes; the slot is the server's again.
                if (!run.wait_until(struct {
                    fn done(r: *Run) bool {
                        r.bus.poll_responses();
                        return r.bus.slot_available(0);
                    }
                }.done)) return;
                run.compared += 1;
                return;
            },
            .gives_again => {
                // A new number in a slot whose `done` never came.
                const again = assignment + shm_layout.assignment_step * 1024;
                @atomicStore(u64, &header.assignment, again, .seq_cst);
            },
            .takes_away, .takes_away_stops => |breaks| {
                // Another process's, under a new number: the process
                // sees it at its next take. One that takes no more is
                // stopped too, which is how it comes to finish.
                const again = assignment + shm_layout.assignment_step * 1024;
                @atomicStore(u64, &header.owner, client.process + 1000, .seq_cst);
                @atomicStore(u64, &header.assignment, again, .seq_cst);
                if (breaks == .takes_away_stops) {
                    @atomicStore(u64, &header.cancel, assignment, .seq_cst);
                }
            },
        }
        // Nothing of the memory is read from here: the server broke it.
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                return r.client_of(.requests, 0).exited != null;
            }
        }.done)) return;
        _ = run.clients_reap();
        run.found(.{ .client_exited = .{
            .status = client.exited.?,
            .stderr = client.stderr.items,
        } });
    }

    /// A run's process has handed its first QUERY over and waits for the
    /// answer. The server gives the slot to another process and answers
    /// the QUERY: the process reads the answer (a look for one compares
    /// nothing but `cancel` and `reply`), and is stopped where it stores
    /// into the slot next, at its second QUERY or its finish.
    fn run_taken(run: *Run) void {
        assert(run.scenario.breaks == .takes_away);
        const client = run.client_of(.worker, 0);
        run.worker_dispatch(client.process);
        // The region is new: its first slot.
        const assignment = run.workers.assignments[0];
        assert(assignment != 0);
        const header = &run.workers.region.?.slots[0].header;
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                const turn = @atomicLoad(u64, &r.workers.region.?.slots[0].header.turn, .seq_cst);
                return turn == shm_layout.exchange(r.workers.assignments[0], 1);
            }
        }.done)) return;
        const again = assignment + shm_layout.assignment_step * 1024;
        @atomicStore(u64, &header.owner, client.process + 1000, .seq_cst);
        @atomicStore(u64, &header.assignment, again, .seq_cst);
        // One look: the QUERY that stands is compared and answered.
        run.workers_poll();
        assert(run.queries_seen == 1);
        // Nothing of the memory is read from here: the server broke it.
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                return r.client_of(.worker, 0).exited != null;
            }
        }.done)) return;
        _ = run.clients_reap();
        run.found(.{ .client_exited = .{
            .status = client.exited.?,
            .stderr = client.stderr.items,
        } });
    }

    /// A run's process waits for the answer to its first QUERY, which is
    /// never given: the server stops the run, as it does at its deadline.
    /// The process hands the slot back and exits by itself, 0.
    fn run_stopped(run: *Run) void {
        assert(run.scenario.breaks == .stops_run);
        const client = run.client_of(.worker, 0);
        run.worker_dispatch(client.process);
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                const turn = @atomicLoad(u64, &r.workers.region.?.slots[0].header.turn, .seq_cst);
                return turn == shm_layout.exchange(r.workers.assignments[0], 1);
            }
        }.done)) return;
        const entry = run.workers.entry_of(client.process).?;
        run.workers.stop(entry, run.tick, std.math.maxInt(u16));
        // A process that is gone before the server took its slot back
        // died holding it, as far as the server can tell.
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                const storage: Storage = .{};
                r.workers.poll_completions(&storage, r.tick);
                return r.workers.assignments[0] == 0;
            }
        }.done)) return;
        assert(run.queries_seen == 0);
        assert(run.workers.take_settled().? == entry);
        run.workers.release(entry);
        if (!run.wait_until(struct {
            fn done(r: *Run) bool {
                return r.client_of(.worker, 0).exited != null;
            }
        }.done)) return;
        run.compared += 1;
    }

    /// Look until `done`, a client's exit or the stall limit. False when
    /// it was not `done` that ended the wait; the finding says what did.
    fn wait_until(run: *Run, comptime done: fn (*Run) bool) bool {
        var timer = std.time.Timer.start() catch unreachable;
        while (true) {
            const exited = run.clients_reap();
            if (done(run)) return run.finding == .none;
            if (run.finding != .none) return false;
            if (exited) {
                run.exit_found();
                return false;
            }
            if (timer.read() > stall_ns_max) {
                run.found(.stalled);
                return false;
            }
            std.Thread.yield() catch {};
        }
    }

    /// Close every socket: each process's wait says ENDED, and it exits.
    fn end(run: *Run) void {
        for (run.clients.slice()) |*client| {
            if (client.socket != -1) posix.close(client.socket);
            client.socket = -1;
        }
        var timer = std.time.Timer.start() catch unreachable;
        while (timer.read() < client_wait_ms * std.time.ns_per_ms) {
            _ = run.clients_reap();
            var running = false;
            for (run.clients.slice()) |*client| {
                const status = client.exited orelse {
                    running = true;
                    continue;
                };
                if (status != 0) {
                    return run.found(.{ .client_exited = .{
                        .status = status,
                        .stderr = client.stderr.items,
                    } });
                }
            }
            if (!running) return;
            std.time.sleep(std.time.ns_per_ms);
        }
        run.found(.stalled);
    }
};

var global: ?Run = null;

const Paths = struct {
    client: []const u8,
    client_planted: []const u8,
    shm: []const u8,
    sock: [:0]const u8,
};

// =====================================================================
// One scenario, in this process
// =====================================================================

fn scenario_run(
    allocator: std.mem.Allocator,
    scenario: *const Scenario,
    arguments: *const Arguments,
) !bool {
    var shm_buf: [48]u8 = undefined;
    var sock_buf: [testing_paths.path_max]u8 = undefined;
    const pid = std.os.linux.getpid();
    const paths: Paths = .{
        .client = arguments.client,
        .client_planted = arguments.client_planted,
        .shm = try std.fmt.bufPrint(&shm_buf, "transfer-test-{d}", .{pid}),
        .sock = testing_paths.temporary(&sock_buf, "transfer", ".sock"),
    };
    var workers_name_buf: [64]u8 = undefined;
    const workers_name = try std.fmt.bufPrint(&workers_name_buf, "{s}-workers", .{paths.shm});

    const bus = try allocator.create(Bus);
    bus.* = .{};
    const workers = try allocator.create(Workers);
    workers.* = .{};
    global = .{
        .scenario = scenario,
        .seed = arguments.seed,
        .allocator = allocator,
        .bus = bus,
        .workers = workers,
        .scratch = try allocator.alloc(u8, protocol.frame_max),
    };
    const run = &global.?;
    try bus.create(paths.shm, Run.on_frame, Run.on_broken, run);
    defer bus.deinit();

    bus.set_ready();
    try workers.create(workers_name);
    defer {
        workers.deinit();
        var path_buf: [96]u8 = undefined;
        const path = std.fmt.bufPrintZ(&path_buf, "/{s}", .{workers_name}) catch unreachable;
        _ = std.c.shm_unlink(path.ptr);
    }

    var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = undefined };
    if (paths.sock.len >= address.path.len) return error.SocketPathTooLong;
    @memset(&address.path, 0);
    stdx.copy_disjoint(.exact, u8, address.path[0..paths.sock.len], paths.sock);
    run.listener = try posix.socket(posix.AF.UNIX, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(run.listener);

    try posix.bind(run.listener, @ptrCast(&address), @sizeOf(posix.sockaddr.un));
    defer posix.unlink(paths.sock) catch {};

    try posix.listen(run.listener, clients_max);
    defer run.clients_kill();

    var process: u64 = 0x7000_0000_0000 + @as(u64, @intCast(pid));
    for ([_]protocol.ProcessRole{ .requests, .worker }) |role| {
        const wanted = switch (scenario.roles) {
            .both => true,
            .requests => role == .requests,
            .workers => role == .worker,
        };
        if (!wanted) continue;
        const count: u8 = if (role == .requests) request_processes else worker_processes;
        for (0..count) |_| {
            process += 1;
            try run.client_start(&paths, role, process);
        }
    }
    for (0..run.clients.count()) |_| {
        run.client_ready() catch |err| {
            // A client that exited before READY said why.
            _ = run.clients_reap();
            for (run.clients.slice()) |*client| {
                if (client.exited) |status| run.found(.{ .client_exited = .{
                    .status = status,
                    .stderr = client.stderr.items,
                } });
            }
            switch (err) {
                error.ReadyLength,
                error.ReadyChecksum,
                error.ReadyUnreadable,
                error.ReadyVersion,
                error.ReadyRegistry,
                error.ReadyFingerprint,
                error.ReadyDigest,
                error.ReadyRole,
                error.ReadyTwice,
                error.ReadyProcessUnknown,
                => run.found(.{ .ready_wrong = @errorName(err) }),
                else => {},
            }
            if (run.finding == .none) return err;
            break;
        };
    }

    var timer = std.time.Timer.start() catch unreachable;
    if (run.finding == .none) {
        const messages = if (std.mem.eql(u8, scenario.name, "transfer"))
            arguments.messages
        else
            scenario.messages;
        switch (scenario.act) {
            .hold, .hold_blind => run.hold(),
            .run_query, .run_finish => run.run_taken(),
            .serve_stopped => run.run_stopped(),
            else => run.transfer(messages),
        }
    }
    if (run.finding == .none) run.end();
    const elapsed_ms = timer.read() / std.time.ns_per_ms;
    return verdict(run, elapsed_ms);
}

/// Say what the scenario found, and whether it is what it must find.
fn verdict(run: *Run, elapsed_ms: u64) !bool {
    const scenario = run.scenario;
    const stdout = std.io.getStdOut().writer();
    var how_buf: [512]u8 = undefined;
    var as_expected = false;
    const how: []const u8 = switch (run.finding) {
        .none => how: {
            as_expected = switch (scenario.expect) {
                .passes => true,
                .nothing_answered => run.nothing_answered == run.compared and run.compared > 0,
                else => false,
            };
            if (std.mem.eql(u8, scenario.name, "transfer")) {
                // From nothing to the largest: both were sent.
                as_expected = as_expected and run.sizes_none > 0 and run.sizes_largest > 0 and
                    run.queries_seen > 0;
            }
            break :how try std.fmt.bufPrint(&how_buf, "{d} messages, {d} bytes compared " ++
                "({d} frames of nothing, {d} of the largest, {d} queries, {d} finished with " ++
                "nothing)", .{
                run.compared,      run.bytes,        run.sizes_none,
                run.sizes_largest, run.queries_seen, run.nothing_answered,
            });
        },
        .server_refused => |why| how: {
            as_expected = switch (scenario.expect) {
                .server_refuses => |expected| std.mem.eql(u8, why, expected),
                else => false,
            };
            break :how try std.fmt.bufPrint(&how_buf, "the server refused the answer: {s}", .{
                why,
            });
        },
        .wrong => |what| how: {
            as_expected = switch (scenario.expect) {
                .server_finds => |text| std.mem.indexOf(u8, what, text) != null,
                else => false,
            };
            break :how try std.fmt.bufPrint(&how_buf, "the server found: {s}", .{what});
        },
        .client_exited => |exit| how: {
            const said = std.mem.trimRight(u8, exit.stderr, "\n");
            const aborted = posix.W.IFSIGNALED(exit.status) and
                posix.W.TERMSIG(exit.status) == posix.SIG.ABRT;
            const refused = posix.W.IFEXITED(exit.status) and posix.W.EXITSTATUS(exit.status) == 9;
            as_expected = switch (scenario.expect) {
                .core_aborts => |text| aborted and
                    std.mem.startsWith(u8, exit.stderr, "kissly core: ") and
                    std.mem.indexOf(u8, exit.stderr, text) != null,
                .client_says => |text| refused and std.mem.indexOf(u8, exit.stderr, text) != null,
                else => false,
            };
            break :how try std.fmt.bufPrint(&how_buf, "a process {s}: {s}", .{
                if (aborted) "was stopped by the core" else if (refused) "found it" else "ended",
                said[0..@min(said.len, 300)],
            });
        },
        .ready_wrong => |why| how: {
            as_expected = switch (scenario.expect) {
                .ready_refused => |expected| std.mem.eql(u8, why, expected),
                else => false,
            };
            break :how try std.fmt.bufPrint(&how_buf, "a READY was not taken: {s}", .{why});
        },
        .stalled => how: {
            as_expected = scenario.expect == .stalls;
            break :how if (as_expected)
                "a CALL stood untaken while its process slept"
            else
                "nothing was compared for longer than the test waits";
        },
    };
    try stdout.print("{s} {s}: {s} ({d} ms)\n", .{
        if (as_expected) "ok  " else "FAIL", scenario.name, how, elapsed_ms,
    });
    if (!as_expected) {
        try stdout.print("     expected: {s}\n     the fault: {s}\n", .{
            switch (scenario.expect) {
                .passes => "every byte right and every process exiting 0",
                .nothing_answered => "every request finished with nothing",
                .server_refuses => |why| why,
                .server_finds => |text| text,
                .core_aborts => |text| text,
                .client_says => |text| text,
                .stalls => "a stall",
                .ready_refused => |why| why,
            },
            scenario.what,
        });
        for (run.clients.slice()) |*client| {
            if (client.stderr.items.len == 0) continue;
            try stdout.print("     process {d} said: {s}\n", .{
                client.process, std.mem.trimRight(u8, client.stderr.items, "\n"),
            });
        }
    }
    return as_expected;
}

// =====================================================================
// A process that cannot open: the words of each refusal
// =====================================================================

const Refusal = struct {
    what: []const u8,
    shm: ?[]const u8 = "transfer-test-none",
    sock: ?[]const u8 = "/nonexistent/kissly.sock",
    role: ?[]const u8 = "requests",
    process: ?[]const u8 = "7",
    says: []const u8,
};

const refusals = [_]Refusal{
    .{ .what = "no SHM", .shm = null, .says = "SHM is not set" },
    .{ .what = "no SOCK", .sock = null, .says = "SOCK is not set" },
    .{ .what = "no role", .role = null, .says = "FRAMEWORK_ROLE is not set" },
    .{ .what = "no process", .process = null, .says = "FRAMEWORK_PROCESS is not set" },
    .{ .what = "a role the server never writes", .role = "cron", .says = "is \"cron\"" },
    .{ .what = "process 0", .process = "0", .says = "FRAMEWORK_PROCESS is \"0\"" },
    .{ .what = "a name too long", .shm = "n" ** 65, .says = "SHM is longer" },
    .{ .what = "an empty name", .shm = "", .says = "SHM is empty" },
    .{ .what = "an empty name, a worker", .shm = "", .role = "worker", .says = "SHM is empty" },
    .{ .what = "a path for a name", .shm = "../shm/x", .says = "with no / in it" },
    .{ .what = "no region of that name", .says = "it cannot be opened" },
};

/// The client started with an environment the library must refuse:
/// exit 9, and the library's words.
fn refusals_run(allocator: std.mem.Allocator, arguments: *const Arguments) !bool {
    const stdout = std.io.getStdOut().writer();
    var all = true;
    for (refusals) |refusal| {
        var environment = std.process.EnvMap.init(allocator);
        if (refusal.shm) |value| try environment.put("SHM", value);
        if (refusal.sock) |value| try environment.put("SOCK", value);
        if (refusal.role) |value| try environment.put("FRAMEWORK_ROLE", value);
        if (refusal.process) |value| try environment.put("FRAMEWORK_PROCESS", value);
        const result = try std.process.Child.run(.{
            .allocator = allocator,
            .argv = &.{ arguments.client, "1", "0" },
            .env_map = &environment,
        });
        const refused = result.term == .Exited and result.term.Exited == 9 and
            std.mem.indexOf(u8, result.stderr, "open: kissly core: ") != null and
            std.mem.indexOf(u8, result.stderr, refusal.says) != null;
        all = all and refused;
        try stdout.print("{s} refusals: {s}: {s}\n", .{
            if (refused) "ok  " else "FAIL",
            refusal.what,
            std.mem.trimRight(u8, result.stderr, "\n"),
        });
    }
    return all;
}

// =====================================================================
// Every scenario, each in a process of its own
// =====================================================================

/// The fewest messages of `transfer`: a frame in a thousand is of the
/// largest size, and a run must send some (`verdict`).
const messages_min = 20_000;

const Arguments = struct {
    client: []const u8,
    client_planted: []const u8,
    /// The messages of `transfer`. The everyday count: with every other
    /// scenario, under a minute on a shared machine.
    messages: u32 = 500_000,
    seed: u64 = 20261231,
    only: ?[]const u8 = null,
};

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    const allocator = arena.allocator();
    var args = try std.process.argsWithAllocator(allocator);
    const arguments = stdx.flags(&args, Arguments);
    if (arguments.messages < messages_min) {
        std.debug.print("transfer_driver: --messages: at least {d}: fewer may send no " ++
            "frame of the largest size\n", .{messages_min});
        std.process.exit(2);
    }

    if (arguments.only) |name| {
        if (std.mem.eql(u8, name, "refusals")) {
            std.process.exit(if (try refusals_run(allocator, &arguments)) 0 else 1);
        }
        for (&scenarios) |*scenario| {
            if (!std.mem.eql(u8, scenario.name, name)) continue;
            std.process.exit(if (try scenario_run(allocator, scenario, &arguments)) 0 else 1);
        }
        std.debug.print("transfer_driver: no scenario \"{s}\"\n", .{name});
        std.process.exit(2);
    }

    const self = try std.fs.selfExePathAlloc(allocator);
    var failed: u32 = 0;
    var names: [scenarios.len + 1][]const u8 = undefined;
    for (&scenarios, 0..) |*scenario, index| names[index] = scenario.name;
    names[scenarios.len] = "refusals";
    for (names) |name| {
        var child = std.process.Child.init(&.{
            self,
            try std.fmt.allocPrint(allocator, "--client={s}", .{arguments.client}),
            try std.fmt.allocPrint(allocator, "--client-planted={s}", .{arguments.client_planted}),
            try std.fmt.allocPrint(allocator, "--messages={d}", .{arguments.messages}),
            try std.fmt.allocPrint(allocator, "--seed={d}", .{arguments.seed}),
            try std.fmt.allocPrint(allocator, "--only={s}", .{name}),
        }, allocator);
        const term = try child.spawnAndWait();
        if (term != .Exited or term.Exited != 0) {
            failed += 1;
            if (term != .Exited or term.Exited != 1) {
                std.debug.print("FAIL {s}: the driver itself ended: {any}\n", .{ name, term });
            }
        }
    }
    if (failed > 0) {
        std.debug.print("transfer: {d} of {d} scenarios did not end as they must\n", .{
            failed, names.len,
        });
        std.process.exit(1);
    }
    const stdout = std.io.getStdOut().writer();
    try stdout.writeAll("Faults a real server may take as they are, and tell nobody:\n");
    for (&scenarios) |*scenario| {
        if (scenario.unseen) try stdout.print("  {s}: {s}\n", .{ scenario.name, scenario.what });
    }
}
