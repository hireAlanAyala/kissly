//! The simulated server of the project compiled into this binary: the
//! server of `framework/server.zig` on `SimIO`, on a database, a log and
//! a failure record of its own, driven tick by tick, with the project's
//! own handlers behind it on the pipes `replay` uses
//! (`replay_command.HandlersProcess`).
//!
//! It names no project and no test. Two drive it: the comparison with
//! production (`sim_production_simulated.zig`), which gives it what a
//! production server did and so holds it to that server byte for byte,
//! and `tiger-web check` (`check_main.zig`), a developer's own tests.
//!
//! What it plays in the place of a process or of the machine: the
//! client (`request_run`), the request process (`calls_answer`), the
//! worker process (`runs_play`: no worker function runs), the supervisor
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
const auth = @import("framework/auth.zig");
const constants = @import("framework/constants.zig");
const cron = @import("framework/cron.zig");
const failure_record = @import("framework/failure_record.zig");
const protocol = @import("framework/protocol.zig");
const replay = @import("replay_command.zig");
const shm_process = @import("framework/shm_process.zig");
const sim_io = @import("sim_io.zig");
const SimIO = sim_io.SimIO;
const Time = @import("framework/time.zig").Time;
const Trace = @import("trace.zig");

pub const Server = @import("framework/server.zig").ServerType(App, SimIO, App.Storage);
const StateMachine = @import("state_machine.zig").StateMachineType(App.Storage);

const registry_checksum = protocol.registry_checksum(App.Operation);

const http_listen_fd = 1;
const sidecar_listen_fd = 2;

const client_http = 0;
const client_requests = 1;
const client_worker = 2;

/// The supervisor's places (`Supervisor.processes`): the request
/// processes, then the workers'. One of each here.
const place_requests = 0;
const place_worker = App.sidecar_count;

const tick_ns = constants.tick_ms * std.time.ns_per_ms;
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
    /// Its process dies with the run in it, at this time.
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

pub const Options = struct {
    /// The lineage a new log is given.
    lineage: u128,
    secret_key: *const [auth.key_length]u8,
    /// The slots of the failure record, which keeps every CALL.
    record_slots: u32,
    /// What the handlers' processes are started with (`sh -c`).
    handlers: []const u8,
};

/// The simulation of `Driver`, which has:
///
///   - `tick_give(*Driver, *Simulation) void`, called before each time
///     the server or its IO runs: the clock and the random source;
///   - `crons_give(*Driver, *Simulation) void`, once a tick, before it;
///   - `answer_given(*Driver, []u8) void`: a handler's answer, before
///     the server is given it;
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
        handlers: replay.HandlersProcess,
        handlers_fingerprint: u128,
        running: bool,

        requests: Process,
        worker: Process,
        processes_started: u32,
        call_holders: [constants.pipeline_slots_max]shm_process.Holder,
        worker_holders: [constants.in_flight_workers_max]shm_process.Holder,
        /// The runs the worker process has, by the entry of each.
        worker_runs: [constants.in_flight_workers_max]?Run,
        call_buf: [protocol.frame_max]u8,

        const Run = struct { assignment: u64, request_id: u64 };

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
            sim.options = options;
            sim.clock = .{ .now_us = now_us };
            sim.running = false;
            sim.processes_started = 0;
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
            var pending_index = App.Wal.PendingIndex{};
            sim.wal = try App.Wal.open(
                wal_path,
                &pending_index,
                &sim.storage,
                sim.options.lineage,
            );
            errdefer sim.wal.deinit();

            const refusal = sim.storage.migrate(&.{
                .writer = std.io.null_writer.any(),
                .db_path = sim.db,
                .now_ms = @divFloor(sim.clock.now_us, std.time.us_per_ms),
            });
            if (refusal != null) return error.DatabaseRefused;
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
            try sim.server.wire_sidecar_test(sim.allocator);
            sim.server.sidecar_bus.listen_fd = sidecar_listen_fd;
            try sim.handlers_start();
            sim.processes_start();
            sim.running = true;
        }

        fn handlers_start(sim: *Simulation) !void {
            const Handlers = replay.HandlersProcess;
            sim.handlers = try Handlers.start(sim.allocator, sim.options.handlers, .held_back);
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
            Server.Processes.supervised_enable(&sim.server);
            sim.call_holders = @splat(.{});
            sim.process_start(&sim.requests, .requests);
            sim.process_start(&sim.worker, .worker);
        }

        /// Start a process in its place, connect it, and have it say READY.
        fn process_start(
            sim: *Simulation,
            process: *Process,
            role: protocol.ProcessRole,
        ) void {
            sim.processes_started += 1;
            process.* = .{
                .id = sim.processes_started,
                .group = 1_000 + @as(std.posix.pid_t, @intCast(sim.processes_started)),
            };
            const place: u8, const client: usize = switch (role) {
                .requests => .{ place_requests, client_requests },
                .worker => .{ place_worker, client_worker },
            };
            if (role == .worker) {
                sim.worker_holders = @splat(.{});
                sim.worker_runs = @splat(null);
            }
            Server.Processes.supervised_started(&sim.server, place, .{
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
            return switch (client) {
                client_requests => sim.requests.group,
                client_worker => sim.worker.group,
                else => null,
            };
        }

        /// The server stopped, if it runs; its files are left.
        pub fn stop(sim: *Simulation) void {
            if (!sim.running) return;
            sim.running = false;
            for (0..SimIO.clients_large) |client| {
                if (sim.io.clients[client].connected) sim.io.disconnect_client(client);
            }
            // The closes are read, and every kill they ask is dropped: the
            // processes end with their server.
            for (0..8) |_| {
                sim.io.run_for_ns(tick_ns);
                while (sim.server.sidecar_kill_take() != null) {}
            }
            sim.server.deinit(sim.allocator);
            sim.tracer.deinit(sim.allocator);
            sim.failures.deinit();
            sim.wal.deinit();
            sim.storage.deinit();
            _ = sim.handlers.end() catch {};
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

        /// Until nothing is left to do: no operation, no run of a worker
        /// and no cron.
        pub fn settle(sim: *Simulation) !void {
            for (0..ticks_max) |_| {
                try sim.tick();
                const slots_idle = for (sim.server.pipeline_slots) |*slot| {
                    if (slot.stage != .idle) break false;
                } else true;
                const crons_wait = for (sim.crons()) |*entry| {
                    if (entry.state != .waiting) break false;
                } else true;
                if (sim.server.pending_index.len == 0 and slots_idle and crons_wait) return;
            }
            return error.NeverSettled;
        }

        fn tick(sim: *Simulation) !void {
            sim.driver.tick_give(sim);
            sim.driver.crons_give(sim);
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
        /// to the handlers, and their answer written in its slot.
        fn calls_answer(sim: *Simulation) !void {
            const region = sim.server.shm_bus.region orelse return;
            for (&region.slots, &sim.call_holders) |*slot, *holder| {
                const taken = shm_process.call_take(slot, holder, sim.requests.id, &sim.call_buf);
                const call = switch (taken) {
                    .call => |call| call,
                    .none, .other, .finished => continue,
                };
                var deadline = try replay.Deadline.start(call_timeout_ms);
                const sent = try sim.handlers.call_send(call.frame, &deadline);
                if (sent == .late) return error.HandlersNeverAnswered;
                const answer = switch (try sim.handlers.frame_receive(&deadline)) {
                    .frame => |frame| frame,
                    .ended, .late => return error.HandlersNeverAnswered,
                };
                stdx.copy_disjoint(.exact, u8, slot.response[0..answer.len], answer);
                sim.driver.answer_given(slot.response[0..answer.len]);
                const process = sim.requests.id;
                shm_process.call_answer(slot, call.assignment, process, @intCast(answer.len));
            }
        }

        /// The worker process: it takes each run it is sent, and the run
        /// ends when and as the driver says.
        fn runs_play(sim: *Simulation) !void {
            const dispatch = &sim.server.worker_dispatch;
            for (&dispatch.entries, &sim.worker_holders, 0..) |*entry, *holder, index| {
                const mine = entry.state == .in_flight and entry.owner == sim.worker.id;
                if (!mine) {
                    // Ended by the server, past its time: the process
                    // was told, and holds it no longer.
                    sim.worker_runs[index] = null;
                    continue;
                }
                if (!sim.io.clients[client_worker].connected) continue;
                const slot = &dispatch.region.?.slots[index];
                const taken = shm_process.call_take(slot, holder, sim.worker.id, &sim.call_buf);
                switch (taken) {
                    .call => |call| sim.worker_runs[index] = .{
                        .assignment = call.assignment,
                        .request_id = call.request_id,
                    },
                    .none, .other, .finished => {},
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
                        sim.io.disconnect_client(client_worker);
                        continue;
                    },
                };
                var payload: [protocol.worker_result_payload_max]u8 = undefined;
                const len = protocol.build_worker_result(&payload, result);
                const tag = @intFromEnum(protocol.CallTag.result);
                shm_process.worker_finish(
                    slot,
                    run.assignment,
                    sim.worker.id,
                    tag,
                    run.request_id,
                    payload[0..len],
                );
            }
        }

        /// The supervisor: a process the server gives up on is killed and
        /// reaped, and another started in its place.
        fn kills_take(sim: *Simulation) error{RequestProcessLost}!void {
            while (sim.server.sidecar_kill_take()) |id| {
                if (id != sim.worker.id) return error.RequestProcessLost;
                Server.Processes.supervised_reaped(&sim.server, place_worker);
                const client = &sim.io.clients[client_worker];
                if (client.connected) sim.io.disconnect_client(client_worker);
                sim.process_start(&sim.worker, .worker);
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
