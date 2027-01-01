//! The simulated server of the project compiled into this binary: the
//! server of `dte/server.zig` on `SimIO`, on a database, a log and
//! a failure record of its own, driven tick by tick, with the project's
//! own handlers behind it on the pipes `replay` uses
//! (`replay_command.HandlersProcess`).
//!
//! It names no project and no test. Two drive it: the comparison with
//! production (`sim_production_simulated.zig`), which gives it what a
//! production server did and so holds it to that server byte for byte,
//! and `kissly check` (`check_main.zig`), a developer's own tests.
//!
//! What it plays in the place of a process or of the machine: the
//! client (`request_run`), the request process (`calls_answer`), the
//! worker processes (`runs_play`: no worker function runs), the supervisor
//! (`kills_take`) and the clock (`Clock`). What is left to choose is its
//! driver's: when a cron runs, how a worker's run ends and when, and
//! what the random source and the clock give.
//!
//! The same driver and the same handlers give the same run: nothing here
//! reads the machine's clock or its random source. The one real time is
//! a deadline on the handlers' process (`call_timeout_ms`), which a run
//! meets only by failing.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const build_lock = @import("build_lock.zig");
const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const command = @import("failures_command.zig");
const cron = @import("dte/cron.zig");
const failure_record = @import("dte/failure_record.zig");
const migrations = @import("dte/migrations.zig");
const pending_dispatch = @import("dte/pending_dispatch.zig");
const PacksMemory = @import("dte/pack_memory.zig").Memory;
const pack_name = @import("dte/pack_name.zig");
const server_packs = @import("dte/server_packs.zig");
const Packs = server_packs.Packs;
const protocol = @import("dte/protocol.zig");
const replay = @import("replay_command.zig");
const shm_process = @import("dte/shm_process.zig");
const sim_io = @import("sim_io.zig");
const SimIO = sim_io.SimIO;
const Time = @import("dte/time.zig").Time;
const Trace = @import("trace.zig");

const write_places = @import("dte/write_places.zig");
pub const Server = @import("dte/server.zig").ServerType(App, SimIO, App.Storage);
const StateMachine = @import("state_machine.zig").StateMachineType(App.Storage);

const registry_checksum = protocol.registry_checksum(App.Operation);

const http_listen_fd = 1;
const sidecar_listen_fd = 2;

const client_http = 0;
const client_requests = 1;
/// The first worker process; the others follow it.
const client_worker_first = 2;

/// The connections of live pages' streams, one each: after the last
/// worker process, clients of small buffers (`SimIO.client_small_first`).
pub const client_stream_first = client_worker_first + constants.worker_processes_max;
/// As many as the server has places for streams, each used again once
/// its stream has ended.
pub const stream_clients = constants.live_streams_max;
/// The most bytes of a stream's request: what a small client sends at
/// once. A GET with a cookie and the engine's headers is a few hundred.
pub const stream_request_size_max = 4 * 1024;

comptime {
    assert(client_stream_first >= SimIO.client_small_first);
    assert(client_stream_first + stream_clients <= SimIO.max_clients);
}

/// The supervisor's places (`Supervisor.processes`): the request
/// processes, of which there is one here, then the workers'.
const place_requests = 0;
const place_worker_first = App.sidecar_count;

const tick_ns = constants.tick_ms * std.time.ns_per_ms;
/// The most time that passes at once with nothing due: a day, far below
/// the 2^31 ticks past which the server's own differences between two
/// ticks would wrap (`cron.Schedule.advance`).
pub const ticks_due_max: u32 = std.time.s_per_day * std.time.ms_per_s / constants.tick_ms;
/// Where each write of the handlers is written: in `check`'s copy of
/// them, which the handlers' process loads.
const write_places_path = build_lock.check_run_path ++ "/" ++ write_places.file_name;

/// More than any request takes when nothing is wrong: a page of the
/// largest size, sent in random parts, takes a few hundred.
const ticks_max = 2_000;
/// The longest a handler may take, in real time: past the server's own
/// limit for a CALL (`sidecar_response_timeout_ms`, 5 s), which a tick
/// of the simulation does not count, so that a slow machine fails no
/// run, and a handler that never returns fails one.
const call_timeout_ms = 30_000;

pub const Response = struct {
    bytes: []const u8 = "",
    /// The server closed the connection after it.
    closed: bool = false,
};

/// How a run of a worker ends, as its process would end it.
pub const RunEnd = union(enum) {
    /// It answers: with an action it names, or with why it threw.
    result: protocol.WorkerResult,
    /// Its process, which runs no other, dies with it, at this time.
    process_lost: struct { now_us: i64 },
};

/// The time the server is given: the wall clock is set, the monotonic
/// clock counts ticks.
pub const Clock = struct {
    ticks: u64 = 0,
    now_us: i64,

    fn time(clock: *Clock) Time {
        return .{ .context = clock, .vtable = &.{
            .monotonic = monotonic,
            .realtime = realtime,
            .tick = tick,
        } };
    }

    fn monotonic(context: *anyopaque) u64 {
        const clock: *Clock = @ptrCast(@alignCast(context));
        return clock.ticks * tick_ns;
    }

    fn realtime(context: *anyopaque) i64 {
        const clock: *Clock = @ptrCast(@alignCast(context));
        return clock.now_us * std.time.ns_per_us;
    }

    fn tick(context: *anyopaque) void {
        const clock: *Clock = @ptrCast(@alignCast(context));
        clock.ticks += 1;
    }
};

/// A process of the simulation: what its supervisor told the server.
const Process = struct { id: u64 = 0, group: std.posix.pid_t = 0 };

/// A worker process, and its side of the workers' region (rule H).
const Worker = struct { process: Process, core: shm_process.Core };

pub const Options = struct {
    /// The lineage a new log is given.
    lineage: u128,
    secret_key: *const auth.Key,
    /// The slots of the failure record, which keeps every CALL.
    record_slots: u32,
    /// What the handlers' processes are started with (`sh -c`).
    handlers: []const u8,
    /// The worker processes, each of which runs one run at a time.
    workers: u8 = 1,
    /// The server's ticks do not count while it works: a tick is the
    /// server's unit of time, for its workers' timeouts and its crons,
    /// so with them time stands still but where the driver lets it pass
    /// (`server.tick_count`). How many turns of its loop a step takes is
    /// then nothing a test can see.
    ticks_stand: bool = false,
    /// Rows of before, which the database is made with: put in after
    /// their migration, with every later one applied to them
    /// (`migrations.migrate_kept`). Whoever gives them has held them to
    /// the project (`check_kept.zig`).
    kept: ?*const migrations.Kept = null,
};

/// The most files of a run that are there at once: a test gives each a
/// `$name`, of which it has as many (`check_steps.names_max`).
pub const packs_max = 256;

/// The simulation of `Driver`, which has:
///
///   - `tick_give(*Driver, *Simulation) void`, called before each time
///     the server or its IO runs: the clock and the random source;
///   - `crons_give(*Driver, *Simulation) void`, once a tick, before it;
///   - `answer_given(*Driver, call: []const u8, answer: []u8) !void`: a
///     CALL and the handlers' answer, before the server is given it;
///   - `run_end(*Driver, *const Simulation, index: usize) !?RunEnd`: how
///     the run in this entry of the server's dispatch ends, or null
///     while it goes on.
pub fn SimulationType(comptime Driver: type) type {
    return struct {
        const Simulation = @This();

        allocator: std.mem.Allocator,
        /// The responses and the paths it returns.
        arena: std.mem.Allocator,
        driver: *Driver,
        db: [:0]const u8,
        options: Options,
        clock: Clock,

        io: SimIO,
        storage: App.Storage,
        sm: StateMachine,
        tracer: Trace.Tracer,
        wal: App.Wal,
        failures: failure_record.Writer,
        server: Server,
        /// The project's packed files, in memory: a store that does what it
        /// is asked, for what is tried is the project.
        packs: if (App.uses_pack) Packed else void,
        handlers: replay.HandlersProcess,
        /// The process the next start takes, started before it was needed;
        /// null, and the start makes its own.
        handlers_started: ?replay.HandlersProcess,
        handlers_fingerprint: u128,
        /// Where the process of one run is kept for the next, when it is:
        /// the start takes the one there, and the stop puts it back. A run
        /// that needs a new process is given none.
        handlers_kept: ?*?HandlersKept,
        /// A CALL is with the handlers: left so by a run that ended
        /// between it and its answer, whose process is then not kept.
        handlers_asked: bool,
        running: bool,

        requests: Process,
        workers: [constants.worker_processes_max]Worker,
        processes_started: u32,
        /// The request process's side of the requests' region (rule H).
        requests_core: shm_process.Core,
        /// The runs the worker processes have, by the entry of each.
        worker_runs: [constants.worker_processes_max]?Run,
        /// Where a CALL is taken: one at a time, and given to the
        /// handlers, or to the driver, before the next is.
        call_buf: [protocol.frame_max]u8,
        call_frame: shm_process.Frame,
        /// The handlers' answer, for the driver to change.
        answer_buf: [protocol.frame_max]u8,
        /// The action of the CALL the handlers have, when it says one: what
        /// ran when they gave no answer (`error.HandlersNeverAnswered`,
        /// `error.HandlersEnded`).
        call_operation: ?App.Operation,

        const Packed = struct { store: PacksMemory, packs: Packs };

        const Run = struct { ticket: shm_process.Ticket, request_id: u64 };

        /// A handlers' process that has loaded the project and said READY.
        pub const HandlersKept = struct {
            process: replay.HandlersProcess,
            fingerprint: u128,
        };

        /// Where it is: megabytes, too large for the stack.
        pub fn init(
            sim: *Simulation,
            allocator: std.mem.Allocator,
            arena: std.mem.Allocator,
            driver: *Driver,
            db: [:0]const u8,
            now_us: i64,
            options: Options,
        ) void {
            sim.allocator = allocator;
            sim.arena = arena;
            sim.driver = driver;
            sim.db = db;
            assert(options.workers <= constants.worker_processes_max);
            sim.options = options;
            sim.clock = .{ .now_us = now_us };
            sim.running = false;
            sim.processes_started = 0;
            sim.handlers_started = null;
            sim.handlers_kept = null;
            sim.handlers_asked = false;
            sim.call_operation = null;
        }

        pub fn path(sim: *const Simulation, suffix: []const u8) ![:0]const u8 {
            return std.fmt.allocPrintZ(sim.arena, "{s}{s}", .{ sim.db, suffix });
        }

        // ----- the server's start and stop -----

        /// In `main.zig`'s order (`server_run`).
        pub fn start(sim: *Simulation) !void {
            assert(!sim.running);
            // Paths before the server's own: a failure to make one
            // leaves nothing open.
            const wal_path = try sim.path(".wal");
            const failures_path = try sim.path(".failures");
            sim.storage = try App.Storage.open(sim.db);
            errdefer sim.storage.deinit();
            if (sim.storage.check() != null) return error.DatabaseRefused;
            if (sim.storage.settings_begin() != null) return error.DatabaseRefused;
            // The server's once it has it: until then this start's to free.
            const pending_index = try App.Wal.PendingIndex.create(sim.allocator);
            var pending_index_taken = false;
            errdefer if (!pending_index_taken) sim.allocator.destroy(pending_index);
            sim.wal = try App.Wal.open(
                wal_path,
                pending_index,
                &sim.storage,
                sim.options.lineage,
            );
            errdefer sim.wal.deinit();

            const report: migrations.Report = .{
                .writer = std.io.null_writer.any(),
                .db_path = sim.db,
                .now_ms = @divFloor(sim.clock.now_us, std.time.us_per_ms),
            };
            if (sim.options.kept) |kept| {
                const refusal = migrations.migrate_kept(sim.storage.db, &App.schema, &report, kept);
                if (refusal != null) return error.DatabaseRefused;
            } else {
                if (sim.storage.migrate(&report) != null) return error.DatabaseRefused;
            }
            // A new one is a site's, as one that `create` makes is.
            if (sim.storage.mark_read() == .none) {
                if (sim.storage.mark_write(.site) != null) return error.DatabaseRefused;
            }
            sim.storage.ready();
            sim.wal.migration = @intCast(App.schema.migrations.len);

            sim.sm = StateMachine.init(&sim.storage, 0, sim.options.secret_key);
            sim.failures = try failure_record.Writer.open(failures_path, .{
                .slot_count = sim.options.record_slots,
                .inputs = true,
                .calls = true,
                .registry_checksum = registry_checksum,
            });
            errdefer sim.failures.deinit();
            sim.io.init_in_place(1);
            sim.io.peer_groups = .{
                .context = sim,
                .group_of_client = client_group,
                .pid_of_client = client_group,
            };
            sim.tracer = try Trace.Tracer.init(sim.allocator, sim.clock.time(), .{});
            errdefer sim.tracer.deinit(sim.allocator);
            pending_index_taken = true;
            sim.server = try Server.init(
                sim.allocator,
                &sim.io,
                &sim.sm,
                &sim.tracer,
                http_listen_fd,
                sim.clock.time(),
                &sim.wal,
                pending_index,
            );
            errdefer sim.server.deinit(sim.allocator);
            sim.server.wire_connections();
            sim.server.failures = &sim.failures;
            sim.server.write_places_path = write_places_path;
            if (App.uses_pack) try sim.packs_start();
            errdefer if (App.uses_pack) sim.packs_stop();
            // A test's server is a site's: every cron and worker runs.
            Server.Workers.runs_set(&sim.server, Server.Workers.Runs.everything);
            try sim.server.wire_sidecar_test(sim.allocator);
            // Not 0, where a tick that stands would be the server's first
            // for each of its turns, and log its metrics in each.
            if (sim.options.ticks_stand) sim.server.tick_count = 1;
            sim.server.sidecar_bus.listen_fd = sidecar_listen_fd;
            try sim.handlers_start();
            sim.processes_start();
            sim.running = true;
        }

        fn packs_start(sim: *Simulation) !void {
            if (sim.storage.packs_create(&sim_io.test_pack_key) != null) {
                return error.DatabaseRefused;
            }
            const key = try sim.storage.packs_begin();
            const now_ms = @divFloor(sim.clock.now_us, std.time.us_per_ms);
            sim.packs.store = try PacksMemory.init(sim.allocator, now_ms, .{
                .seed = 0,
                .objects_max = packs_max,
            });
            errdefer sim.packs.store.deinit(sim.allocator);

            sim.packs.store.faults_stop();
            const store: server_packs.Store = .{ .memory = &sim.packs.store };
            sim.packs.packs = try Packs.init(sim.allocator, &key, store, .recommended);
            sim.server.packs = &sim.packs.packs;
        }

        /// A file that a page has just sent whole and that nothing has
        /// saved: what its `pack` leaves, once the server has said its name
        /// (`server_packs.zig`, `done_end`). The name, in `buffer`.
        pub fn pack_finish(
            sim: *Simulation,
            buffer: *[pack_name.name_size_max]u8,
            kind: pack_name.Kind,
            size: u32,
            extension: pack_name.Extension,
        ) []const u8 {
            if (comptime !App.uses_pack) unreachable; // `check_before.zig`.
            assert(sim.running);
            const object = Server.PackExpiry.object_make(&sim.server, kind, size, extension);
            sim.packs.store.put_unread(&object);
            return pack_name.write(buffer, &object, &sim.packs.packs.key);
        }

        fn packs_stop(sim: *Simulation) void {
            sim.packs.packs.deinit(sim.allocator);
            sim.packs.store.deinit(sim.allocator);
        }

        fn handlers_start(sim: *Simulation) !void {
            const Handlers = replay.HandlersProcess;
            if (sim.handlers_kept) |kept| if (kept.*) |ready| {
                assert(sim.handlers_started == null);
                sim.handlers = ready.process;
                sim.handlers_fingerprint = ready.fingerprint;
                kept.* = null;
                return;
            };
            sim.handlers = sim.handlers_started orelse
                try Handlers.start(sim.allocator, sim.options.handlers, .held_back);
            sim.handlers_started = null;
            errdefer _ = sim.handlers.end() catch {};
            var deadline = try replay.Deadline.start(call_timeout_ms);
            const ready = switch (try sim.handlers.frame_receive(&deadline)) {
                .frame => |frame| protocol.parse_ready_frame(frame) orelse
                    return error.HandlersNeverReady,
                .ended, .late => return error.HandlersNeverReady,
            };
            assert(ready.version == protocol.protocol_version);
            assert(ready.registry_checksum == registry_checksum);
            assert(ready.build_digest == App.build_digest);
            sim.handlers_fingerprint = ready.handlers_fingerprint;
        }

        fn processes_start(sim: *Simulation) void {
            sim.server.processes.supervised_enable();
            sim.call_frame = .init(&sim.call_buf);
            sim.process_start(&sim.requests, .requests, place_requests, client_requests);
            sim.requests_core = .init(&sim.server.shm_bus.region.?.slots, sim.requests.id);
            sim.worker_runs = @splat(null);
            for (0..sim.options.workers) |index| sim.worker_start(index);
        }

        fn worker_start(sim: *Simulation, index: usize) void {
            assert(index < sim.options.workers);
            const worker = &sim.workers[index];
            sim.process_start(
                &worker.process,
                .worker,
                @intCast(place_worker_first + index),
                client_worker_first + index,
            );
            worker.core = .init(&sim.server.worker_dispatch.region.?.slots, worker.process.id);
        }

        /// Which worker process has this id; null when none has it now.
        fn worker_of(sim: *const Simulation, id: u64) ?usize {
            for (sim.workers[0..sim.options.workers], 0..) |*worker, index| {
                if (worker.process.id == id) return index;
            }
            return null;
        }

        /// Start a process in its place, connect it, and have it say READY.
        fn process_start(
            sim: *Simulation,
            process: *Process,
            role: protocol.ProcessRole,
            place: u8,
            client: usize,
        ) void {
            sim.processes_started += 1;
            process.* = .{
                .id = sim.processes_started,
                .group = 1_000 + @as(std.posix.pid_t, @intCast(sim.processes_started)),
            };
            sim.server.processes.supervised_started(place, .{
                .id = process.id,
                .role = role,
                .group = process.group,
            });
            sim.io.connect_client(client, sidecar_listen_fd);
            var ready: [protocol.ready_frame_size]u8 = undefined;
            protocol.build_ready_frame(
                &ready,
                registry_checksum,
                process.id,
                sim.handlers_fingerprint,
                App.build_digest,
                role,
            );
            var wire_buf: [8 + protocol.ready_frame_size]u8 = undefined;
            const wire = sim_io.build_wire_frame(&wire_buf, &ready);
            sim.io.inject_bytes(client, wire);
        }

        /// The pid of the process on a client, which leads its group
        /// (`SimIO.peer_groups`).
        fn client_group(context: *anyopaque, client: usize) ?std.posix.pid_t {
            const sim: *Simulation = @ptrCast(@alignCast(context));
            if (client == client_requests) return sim.requests.group;
            if (client < client_worker_first) return null;
            const index = client - client_worker_first;
            return if (index < sim.options.workers) sim.workers[index].process.group else null;
        }

        /// The server stopped, if it runs; its files are left.
        pub fn stop(sim: *Simulation) void {
            if (!sim.running) return;
            sim.running = false;
            for (0..client_worker_first + sim.options.workers) |client| {
                if (sim.io.clients[client].connected) sim.io.disconnect_client(client);
            }
            // The closes are read, and every kill they ask is dropped: the
            // processes end with their server.
            for (0..8) |_| {
                sim.io.run_for_ns(tick_ns);
                while (sim.server.sidecar_kill_take() != null) {}
            }
            sim.server.deinit(sim.allocator);
            if (App.uses_pack) sim.packs_stop();
            sim.tracer.deinit(sim.allocator);
            sim.failures.deinit();
            sim.wal.deinit();
            sim.storage.deinit();
            sim.handlers_stop();
        }

        fn handlers_stop(sim: *Simulation) void {
            const kept = sim.handlers_kept orelse {
                _ = sim.handlers.end() catch {};
                return;
            };
            assert(kept.* == null);
            if (sim.handlers_asked) {
                _ = sim.handlers.end() catch {};
            } else {
                kept.* = .{
                    .process = sim.handlers,
                    .fingerprint = sim.handlers_fingerprint,
                };
            }
        }

        // ----- one step -----

        /// The bytes of one HTTP request sent, on the connection the last
        /// one left open, and its response.
        pub fn request_run(sim: *Simulation, request: []const u8) !Response {
            const client = &sim.io.clients[client_http];
            if (!client.connected) {
                sim.io.connect_client(client_http, http_listen_fd);
            }
            for (0..ticks_max) |_| {
                // Once at least: the server reads the step's clock.
                try sim.tick();
                if (client.accepted) break;
            } else return error.ClientNeverAccepted;
            sim.io.inject_bytes(client_http, request);
            for (0..ticks_max) |_| {
                try sim.tick();
                const bytes = client.recv_buf[0..client.recv_len];
                const closed = client.server_closed;
                const length = response_length(bytes, closed) orelse continue;
                assert(length == bytes.len);
                const response = Response{
                    .bytes = try sim.arena.dupe(u8, bytes),
                    .closed = closed,
                };
                client.recv_len = 0;
                if (closed) sim.io.disconnect_client(client_http);
                return response;
            }
            return error.NoResponse;
        }

        // ----- streams -----

        /// A live page's stream, asked for on a connection of its own
        /// that stays: `request` as a browser sends it. What the server
        /// sends on it is taken with `stream_take`.
        pub fn stream_open(sim: *Simulation, client: usize, request: []const u8) !void {
            assert(client >= client_stream_first);
            assert(client < client_stream_first + stream_clients);
            assert(request.len <= stream_request_size_max);
            // The one before on this client has ended, and the server
            // has seen it end.
            assert(!sim.io.clients[client].connected);
            sim.io.connect_client(client, http_listen_fd);
            for (0..ticks_max) |_| {
                try sim.tick();
                if (sim.io.clients[client].accepted) break;
            } else return error.ClientNeverAccepted;
            sim.io.inject_bytes(client, request);
            // To the first of its answer, as `request_run` waits for a
            // response: its action has run, or it was refused.
            for (0..ticks_max) |_| {
                try sim.tick();
                const stream = &sim.io.clients[client];
                if (stream.recv_len > 0 or SimIO.sent_end(stream)) return;
            }
            return error.NoResponse;
        }

        /// What the server sent on a stream since the last take, and
        /// whether it ended the stream: the client then closes too.
        pub fn stream_take(sim: *Simulation, client: usize) !Response {
            assert(client >= client_stream_first);
            const stream = &sim.io.clients[client];
            assert(stream.connected);
            const response = Response{
                .bytes = try sim.arena.dupe(u8, stream.recv_buf[0..stream.recv_len]),
                .closed = SimIO.sent_end(stream),
            };
            stream.recv_len = 0;
            if (response.closed) sim.io.disconnect_client(client);
            return response;
        }

        /// Whether no stream is on this connection.
        pub fn stream_free(sim: *const Simulation, client: usize) bool {
            assert(client >= client_stream_first);
            assert(client < client_stream_first + stream_clients);
            return !sim.io.clients[client].connected;
        }

        /// The page gave the stream up.
        pub fn stream_close(sim: *Simulation, client: usize) void {
            assert(client >= client_stream_first);
            if (sim.io.clients[client].connected) sim.io.disconnect_client(client);
        }

        /// The server comes to rest, and the streams are looked at: one
        /// that is due is rendered again in the next turn, whatever the
        /// server's wait between two renders, which is time that does
        /// not pass here (`ticks_stand`). `busy`: a page is on its way to
        /// a client, which has to take it (`stream_take`) for the next.
        pub fn streams_turn(sim: *Simulation) !enum { rest, busy, due } {
            assert(sim.options.ticks_stand);
            try sim.settle();
            const streams = &sim.server.live.streams;
            var busy = false;
            var due = false;
            for (&streams.entries) |*entry| {
                if (entry.state == .free) continue;
                if (entry.rendering or entry.sending) busy = true;
                if (entry.state != .open or !entry.due) continue;
                due = true;
                entry.wait_ticks = 0;
            }
            if (streams.rerender != null) busy = true;
            if (due) streams.rerender_after_ns = 0;
            if (busy) return .busy;
            return if (due) .due else .rest;
        }

        /// Until nothing is left to do but what the driver leaves standing:
        /// no operation in a slot, no cron, and no worker but those that
        /// run on (`run_end` says they do) or cannot start.
        pub fn settle(sim: *Simulation) !void {
            for (0..ticks_max) |_| {
                try sim.tick();
                if (sim.at_rest()) return;
            }
            return error.NeverSettled;
        }

        /// Let time pass: `ticks` of it, at once, as if nothing had come
        /// to the server meanwhile. No more than to where something is
        /// due (`ticks_until_due`): it runs as the server turns next.
        pub fn time_pass(sim: *Simulation, ticks: u32) void {
            assert(sim.options.ticks_stand);
            assert(sim.at_rest());
            assert(ticks <= sim.ticks_until_due());
            sim.server.tick_count +%= ticks;
            sim.clock.ticks += ticks;
            sim.clock.now_us += @as(i64, ticks) * constants.tick_ms * std.time.us_per_ms;
        }

        /// How long until a cron is due, a worker is past its timeout, or
        /// the server has something to send a stream that is open (its
        /// heartbeat, or its end when it has lived its time):
        /// `ticks_due_max` when none is before it. Without the streams, a
        /// live page that stays open while time passes would hear nothing
        /// from a server that was never given the turn to speak, and say
        /// that it gets no updates.
        pub fn ticks_until_due(sim: *Simulation) u32 {
            var least: u32 = ticks_due_max;
            for (sim.crons()) |*entry| {
                if (entry.state == .waiting) least = @min(least, entry.wait_ticks);
            }
            for (0..sim.server.worker_dispatch.entries.len) |index| {
                if (sim.worker_ticks_left(index)) |left| least = @min(least, left);
            }
            for (&sim.server.live.streams.entries) |*entry| {
                if (entry.state != .open) continue;
                // At least a tick: what is due now is sent as the server
                // turns, and is then due no more.
                least = @min(least, @max(1, entry.life_ticks));
                if (!entry.rendered or entry.sending or entry.rendering) continue;
                const quiet_left = constants.live_heartbeat_ticks -| entry.quiet_ticks;
                least = @min(least, @max(1, quiet_left));
            }
            assert(least > 0);
            return least;
        }

        /// How long the run in this entry has until its timeout; null
        /// when none is.
        pub fn worker_ticks_left(sim: *const Simulation, index: usize) ?u32 {
            const entry = &sim.server.worker_dispatch.entries[index];
            if (entry.state != .in_flight) return null;
            const passed = sim.server.tick_count -% entry.dispatched_tick;
            // Past it, the server would have ended it.
            assert(passed < entry.timeout_ticks);
            return entry.timeout_ticks - passed;
        }

        fn at_rest(sim: *Simulation) bool {
            for (sim.server.pipeline_slots) |*slot| {
                if (slot.stage != .idle) return false;
            }
            for (sim.crons()) |*entry| {
                if (entry.state != .waiting) return false;
            }
            // A process told to stop has finished, and another is in its
            // place.
            for (&sim.server.worker_dispatch.entries) |*entry| {
                if (entry.state != .free and entry.state != .in_flight) return false;
            }
            const index = sim.server.pending_index;
            for (index.entries[0..index.len]) |*dispatch| {
                switch (dispatch.state) {
                    // It starts once a process is free, and its worker
                    // leaves the others enough.
                    .pending => {
                        const worker: App.Operation = @enumFromInt(dispatch.operation);
                        const free = sim.workers_idle();
                        if (Server.Workers.run_has_room(&sim.server, worker, free)) return false;
                    },
                    .running => if (!sim.run_stands(dispatch.id)) return false,
                    // What it came to is submitted, unless its failure
                    // action was refused: the server holds that one.
                    .ended => if (!dispatch.held) return false,
                }
            }
            return true;
        }

        fn workers_idle(sim: *const Simulation) u8 {
            var count: u8 = 0;
            for (sim.workers[0..sim.options.workers]) |*worker| {
                count += @intFromBool(sim.server.worker_dispatch.idle(worker.process.id));
            }
            return count;
        }

        /// Whether the run of this dispatch is with a process, which was
        /// told to go on.
        fn run_stands(sim: *const Simulation, id: pending_dispatch.DispatchId) bool {
            const entries = &sim.server.worker_dispatch.entries;
            for (entries, &sim.worker_runs) |*entry, *run| {
                if (entry.state != .in_flight) continue;
                if (entry.dispatch_id().eql(id)) return run.* != null;
            }
            return false;
        }

        fn tick(sim: *Simulation) !void {
            sim.driver.tick_give(sim);
            sim.driver.crons_give(sim);
            // Counted back before the tick counts it, not after: every
            // tick the server notes is the one it is at.
            if (sim.options.ticks_stand) sim.server.tick_count -%= 1;
            sim.server.tick();
            sim.driver.tick_give(sim);
            try sim.kills_take();
            try sim.calls_answer();
            try sim.runs_play();
            sim.io.run_for_ns(tick_ns);
            sim.driver.tick_give(sim);
            try sim.kills_take();
        }

        pub fn crons(sim: *Simulation) []cron.Schedule.Entry {
            return sim.server.cron_schedule.entries[0..sim.server.cron_schedule.count];
        }

        /// The request process: each CALL the server published to it, given
        /// to the handlers, and finished with their answer.
        fn calls_answer(sim: *Simulation) !void {
            while (true) {
                const call = switch (sim.requests_core.take(&sim.call_frame)) {
                    .call => |call| call,
                    .none => return,
                    .busy => unreachable,
                };
                sim.call_operation = operation_of(call.frame);
                sim.handlers_asked = true;
                var deadline = try replay.Deadline.start(call_timeout_ms);
                const sent = try sim.handlers.call_send(call.frame, &deadline);
                if (sent == .late) return error.HandlersNeverAnswered;
                const received = switch (try sim.handlers.frame_receive(&deadline)) {
                    .frame => |frame| frame,
                    .ended => return error.HandlersEnded,
                    .late => return error.HandlersNeverAnswered,
                };
                sim.handlers_asked = false;
                const answer = sim.answer_buf[0..received.len];
                stdx.copy_disjoint(.exact, u8, answer, received);
                try sim.driver.answer_given(call.frame, answer);
                const finished = sim.requests_core.finish(call.ticket, answer);
                assert(finished == .ok);
            }
        }

        /// The reference of the operation whose CALL the handlers were given
        /// last, when they have not answered it: null when none waits.
        pub fn call_held(sim: *const Simulation) ?u128 {
            if (!sim.handlers_asked) return null;
            for (sim.server.pipeline_slots) |*slot| {
                switch (slot.stage) {
                    .route_prefetch_pending => if (sim.call_operation != null) continue,
                    .handle_pending => if (slot.sidecar.operation != sim.call_operation) continue,
                    else => continue,
                }
                return slot.reference;
            }
            return null;
        }

        /// The action a CALL names: every CALL but a `route_prefetch`,
        /// whose route is still to say it (`sidecar_dispatch.zig`).
        fn operation_of(frame: []const u8) ?App.Operation {
            const function = command.call_function(frame);
            assert(function.len > 0);
            if (std.mem.eql(u8, function, "route_prefetch")) return null;
            const args = frame[11 + function.len ..];
            const size = @sizeOf(protocol.OperationValue);
            const value = std.mem.readInt(
                protocol.OperationValue,
                args[protocol.operation_context_size..][0..size],
                .big,
            );
            return @enumFromInt(value);
        }

        /// The worker processes: each takes the run it is sent, and the
        /// run ends when and as the driver says.
        fn runs_play(sim: *Simulation) !void {
            const dispatch = &sim.server.worker_dispatch;
            for (&dispatch.entries, 0..) |*entry, index| {
                if (entry.state == .stopping) {
                    // Ended by the server, past its time: its process
                    // heeds that, and finishes with nothing.
                    const run = sim.worker_runs[index] orelse continue;
                    sim.worker_runs[index] = null;
                    const core = &sim.workers[sim.worker_of(entry.owner).?].core;
                    assert(core.stopped(run.ticket) == .stopped);
                    const finished = core.finish(run.ticket, &.{});
                    assert(finished == .ok);
                    continue;
                }
                const owner = if (entry.state == .in_flight) sim.worker_of(entry.owner) else null;
                const place = owner orelse {
                    sim.worker_runs[index] = null;
                    continue;
                };
                const worker = &sim.workers[place];
                const client = client_worker_first + place;
                if (!sim.io.clients[client].connected) continue;
                switch (worker.core.take(&sim.call_frame)) {
                    .call => |call| {
                        // A worker process has one run at a time: this one.
                        assert(call.ticket.slot() == index);
                        sim.worker_runs[index] = .{
                            .ticket = call.ticket,
                            .request_id = call.request_id,
                        };
                    },
                    .none => {},
                    .busy => unreachable,
                }
                const run = sim.worker_runs[index] orelse continue;
                const end = try sim.driver.run_end(sim, index) orelse continue;
                sim.worker_runs[index] = null;
                const result = switch (end) {
                    .result => |result| result,
                    .process_lost => |lost| {
                        // Its connection closes, which the server reads
                        // in this tick's IO.
                        sim.sm.set_time(lost.now_us);
                        sim.io.disconnect_client(client);
                        continue;
                    },
                };
                var payload: [protocol.worker_result_payload_max]u8 = undefined;
                const payload_len = protocol.build_worker_result(&payload, result);
                var frame: [1 + 8 + protocol.worker_result_payload_max]u8 = undefined;
                const tag = @intFromEnum(protocol.CallTag.result);
                const len =
                    shm_process.frame_write(&frame, tag, run.request_id, payload[0..payload_len]);
                const finished = worker.core.finish(run.ticket, frame[0..len]);
                assert(finished == .ok);
            }
        }

        /// The supervisor: a process the server gives up on is killed and
        /// reaped, and another started in its place.
        fn kills_take(sim: *Simulation) error{RequestProcessLost}!void {
            while (sim.server.sidecar_kill_take()) |id| {
                const index = sim.worker_of(id) orelse return error.RequestProcessLost;
                const place: u8 = @intCast(place_worker_first + index);
                Server.Processes.supervised_reaped(&sim.server, place);
                const client = client_worker_first + index;
                if (sim.io.clients[client].connected) sim.io.disconnect_client(client);
                sim.worker_start(index);
            }
        }
    };
}

// ----- reading a response -----

/// The length of the response that begins `bytes`, or null while it is
/// not whole. One with no Content-Length, or that says it closes, ends
/// with the connection (`closed`).
pub fn response_length(bytes: []const u8, closed: bool) ?usize {
    if (closed) return bytes.len;
    const head_len = (std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse return null) + 4;
    const head = bytes[0..head_len];
    if (std.mem.indexOf(u8, head, "\r\nConnection: close\r\n") != null) return null;
    const length = header_value(head, "Content-Length") orelse return null;
    const total = head_len + (std.fmt.parseInt(usize, length, 10) catch return null);
    return if (bytes.len < total) null else total;
}

/// The value of the first header `name`.
pub fn header_value(head: []const u8, comptime name: []const u8) ?[]const u8 {
    const marker = "\r\n" ++ name ++ ": ";
    const start = (std.mem.indexOf(u8, head, marker) orelse return null) + marker.len;
    const end = std.mem.indexOfPos(u8, head, start, "\r\n") orelse return null;
    return head[start..end];
}
