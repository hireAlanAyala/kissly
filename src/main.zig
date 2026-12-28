const std = @import("std");
const assert = std.debug.assert;

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const tiger_web = @import("tiger_web.zig");
const stdx = @import("stdx");
pub const build_options = @import("build_options");
const IO = @import("framework/io.zig").IO;
const App = @import("app.zig");
// Resolve Handlers (needs IO for sidecar), then construct SM.
// SM is handler-agnostic — pure framework services.
const StateMachine = App.StateMachineWithType(App.Storage);
const ServerType = @import("framework/server.zig").ServerType;
const Time = @import("framework/time.zig").Time;
const TimeOS = @import("framework/time.zig").TimeOS;
const saves = @import("framework/saves.zig");
const Trace = @import("trace.zig");
const TraceWriter = @import("framework/trace_writer.zig").TraceWriter;
const auth = @import("framework/auth.zig");
const constants = @import("framework/constants.zig");
const failure_record = @import("framework/failure_record.zig");
const failure_page = @import("framework/failure_page.zig");
const backup_command = @import("backup_command.zig");
const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");
const database_lock = @import("framework/database_lock.zig");
const panic_bounded = stdx.panic_bounded;
const framework_files = @import("framework/files.zig");
const migrations = @import("framework/migrations.zig");
const project_shapes = @import("framework/project.zig");
const protocol = @import("framework/protocol.zig");
const secrets = @import("framework/secrets.zig");
const call_text = @import("call_text.zig");
const schema_command = @import("schema_command.zig");
const rescue = @import("rescue.zig");
const restore_command = @import("restore_command.zig");
const start_command = @import("start_command.zig");
const FirstStart = @import("framework/first_start.zig").FirstStart;
const start_address = @import("start_address.zig");
const start_refusal = @import("start_refusal.zig");
const trace_file = @import("trace_file.zig");
/// The commands and their flags (`server_arguments.zig`, which the
/// reference page of the command line is written from).
const arguments = @import("server_arguments.zig");
const Command = arguments.Command;
pub const StartArgs = arguments.StartArgs;
const TraceArgs = arguments.TraceArgs;
pub const BenchmarkArgs = arguments.BenchmarkArgs;
const FailuresArgs = arguments.FailuresArgs;
const ReplayArgs = arguments.ReplayArgs;
const SchemaArgs = arguments.SchemaArgs;
/// A CALL as text for this build's operations (`failures --export=*.json`,
/// `replay *.json`).
const CallText = call_text.CallTextType(call_text.ProjectType(App));

const Server = ServerType(App, IO, App.Storage);
const supervisor = @import("framework/supervisor.zig");
const Supervisor = supervisor.SupervisorType(supervisor.OS);
const Supervision = @import("framework/supervision.zig").SupervisionType(Server, Supervisor);
const admin = @import("framework/admin.zig");
const marks = @import("framework/marks.zig");
const log = marks.wrap_log(std.log.scoped(.main));

/// Tick interval in nanoseconds (10ms).
const tick_ns: u64 = constants.tick_ms * std.time.ns_per_ms;

/// Runtime log level — compile at .debug so nothing is stripped,
/// filter at runtime. Same pattern as TigerBeetle's main.zig.
pub var log_level_runtime: std.log.Level = .info;

pub fn log_runtime(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (@intFromEnum(message_level) <= @intFromEnum(log_level_runtime)) {
        std.log.defaultLog(message_level, scope, format, args);
    }
}

/// A panic or a fault stops the server, whatever its trace meets.
pub const panic = panic_bounded.panic;

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = log_runtime,
};

/// One GPA for all init-time allocations. TB pattern: GPA at startup,
/// no allocations after init. page_allocator wastes 4KB per small alloc.
var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};

pub fn main() !void {
    panic_bounded.faults_install();
    var args = std.process.args();
    const cmd = stdx.flags(&args, Command);
    switch (cmd) {
        .create => |cli| cmd_create(cli),
        .start => |cli| cmd_start(cli, &args),
        .trace => |cli| cmd_trace(cli),
        .schema => |cli| cmd_schema(cli),
        .backup => |cli| cmd_copy(.backup, cli.data, cli.file),
        .restore => |cli| cmd_copy(.restore, cli.data, cli.file),
        .failures => |cli| cmd_failures(cli),
        .replay => |cli| cmd_replay(cli),
        .benchmark => |cli| cmd_benchmark(cli),
    }
}

fn cmd_benchmark(cli: BenchmarkArgs) void {
    const driver = @import("benchmark_driver.zig");
    driver.run(gpa.allocator(), cli) catch |err| {
        log.err("benchmark failed: {}", .{err});
        std.process.exit(1);
    };
}

/// `tiger-web create <folder>`.
fn cmd_create(cli: arguments.CreateArgs) void {
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    if (migrations.digests_verify(&App.schema)) |name| {
        build_differs(name);
        std.process.exit(1);
    }
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    create_command.create(arena.allocator(), stdout.any(), stderr.any(), cli.data) catch |err| {
        switch (err) {
            error.Refused => {}, // Said by `create`.
            else => log.err("create: {}", .{err}),
        }
        std.process.exit(1);
    };
}

/// `tiger-web backup` and `tiger-web restore`.
fn cmd_copy(command: enum { backup, restore }, data: []const u8, file: []const u8) void {
    const stdout = std.io.getStdOut().writer().any();
    const stderr = std.io.getStdErr().writer().any();
    // What a database copied has to have is what this build says.
    if (migrations.digests_verify(&App.schema)) |name| {
        build_differs(name);
        std.process.exit(1);
    }
    if (data.len == 0) {
        stderr.writeAll("error: --data is empty: name the folder the server was started on\n") catch
            {};
        std.process.exit(1);
    }
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    const done = switch (command) {
        .backup => backup_command.backup(arena.allocator(), stdout, stderr, data, file),
        .restore => restore_command.restore(arena.allocator(), stdout, stderr, data, file),
    };
    done catch |err| {
        switch (err) {
            error.Refused => {}, // Said by the command.
            else => log.err("{s}: {}", .{ @tagName(command), err }),
        }
        std.process.exit(1);
    };
}

pub fn cmd_start(cli: StartArgs, args: *std.process.ArgIterator) void {
    const sidecar_argv = collect_sidecar_argv(args);
    const key = secrets.read(.SECRET_KEY);
    const address, const data = needs_check(cli, key) orelse std.process.exit(1);
    server_run(gpa.allocator(), .{
        .address = address,
        .address_given = cli.address != null,
        .data = data,
        .development = cli.development,
        .sidecar = cli.sidecar,
        .sidecar_argv = sidecar_argv,
        .log_debug = cli.log_debug,
        .log_trace = cli.log_trace,
        .log_quiet = cli.log_quiet,
        .trace = cli.trace,
        .trace_max = cli.@"trace-max",
        .failures = cli.failures,
        .failures_inputs = cli.failures_inputs,
        .failures_calls = cli.failures_calls,
        .failures_on_page = cli.failures_on_page,
        .workers = cli.workers,
        .clock_is_right = cli.@"clock-is-right",
    }) catch |err| {
        // Said whole already, and the last line should be what to do.
        switch (err) {
            error.StartRefused, error.InvalidConfig => {},
            else => log.err("server failed: {}", .{err}),
        }
        std.process.exit(1);
    };
}

/// What only the person who starts a server can say: where its data is,
/// which address it listens on, and its key. Null when one of them is
/// missing or cannot be taken: each is said, so that nobody corrects one
/// and then meets the next.
fn needs_check(cli: StartArgs, key: ?[]const u8) ?struct { std.net.Address, []const u8 } {
    const stderr = std.io.getStdErr().writer();
    const data: ?[]const u8 = if (cli.data) |data| (if (data.len > 0) data else null) else null;
    if (data == null) stderr.writeAll(data_missing) catch {};
    const address = start_address.read(cli.address, cli.port, cli.development);
    if (address == .refused) start_address.refusal_write(stderr, address.refused) catch {};
    const key_refusal = start_refusal.key_refused(key, cli.development);
    if (key_refusal) |refusal| start_refusal.key_write(stderr, refusal) catch {};

    if (data == null or address == .refused or key_refusal != null) return null;
    return .{ address.address, data.? };
}

/// There is no folder a start takes when none is given: one would be
/// silently wrong in a container, where it goes with the container.
const data_missing = "error: start needs --data=<folder>, the folder the site's data is in\n" ++
    "  = why: which disk it is on, and what is backed up, is yours to say\n" ++
    "  = help: a new site, once: `tiger-web create /var/lib/shop`, which says the command " ++
    "that runs it\n";

/// Server configuration.
/// No process args, no global state, no exit calls.
pub const ServerOptions = struct {
    /// Where it listens, with its port (0: the system picks one).
    address: std.net.Address,
    /// False: a development server's own (`start_address.read`).
    address_given: bool,
    /// The folder of the site's data (`data_folder.zig`).
    data: []const u8,
    /// `StartArgs.development`.
    development: bool = false,
    sidecar: ?[]const u8 = null,
    sidecar_argv: ?[]const []const u8 = null,
    log_debug: bool = false,
    log_trace: bool = false,
    /// Only warnings and errors are logged.
    log_quiet: bool = false,
    /// Trace from the start (`trace_start`), to a file of at most
    /// `trace_max` bytes: `--trace` and `--trace-max`, given together.
    trace: bool = false,
    trace_max: ?[]const u8 = null,
    /// Slots of the failure record (`<db>.failures`); 0 keeps none.
    failures: u32 = failure_record.slots_default,
    /// The failure record keeps each failure's CALL and answer.
    failures_inputs: bool = false,
    /// The failure record keeps every CALL answered, with its answer,
    /// not only failures; its inputs too (`failure_record.Options.calls`).
    failures_calls: bool = false,
    /// The failure page shows the failure's record
    /// (`failure_page.write_development`): for development only.
    failures_on_page: bool = false,
    /// Worker processes the supervisor starts (`StartArgs.workers`).
    workers: u8 = constants.worker_processes_default,
    /// `--clock-is-right`: the day it holds for, as given.
    clock_is_right: ?[]const u8 = null,
};

/// Run the server. Returns errors instead of calling process.exit.
/// Blocks indefinitely in the event loop until the process is killed.
pub fn server_run(allocator: std.mem.Allocator, opts: ServerOptions) !void {
    const secret_key = auth.Key.init(try validate_config_opts(opts));
    if (opts.sidecar_argv) |argv| {
        // Before anything is opened: it changes nothing, and is said once.
        const stderr = std.io.getStdErr().writer();
        if (start_refusal.handlers_write(stderr, argv) catch true) return error.StartRefused;
    }
    const trace_max_bytes: ?u64 = if (opts.trace)
        trace_size_parse("--trace-max", opts.trace_max.?) orelse return error.InvalidConfig
    else
        null;

    var io = try IO.init();
    defer io.deinit();

    // The files of a site's data are in one folder, their names the
    // framework's (`data_folder.zig`): two servers each have their own,
    // and a disk mounted elsewhere takes all of it along.
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const db = try data_folder.database_path(arena, opts.data);
    const wal_path = try std.mem.concatWithSentinel(arena, u8, &.{ db, wal_suffix }, 0);

    // The files compiled into the server are the ones the build read:
    // a browser keeps each served file for a year by its address
    // (`framework/files.zig`, `verify`), and a migration that is not
    // the one the build checked is not run (`framework/migrations.zig`).
    if (framework_files.verify(App.files)) |file| {
        build_differs(file.path);
        return error.InvalidConfig;
    }
    if (migrations.digests_verify(&App.schema)) |name| {
        build_differs(name);
        return error.InvalidConfig;
    }

    // The order from here to the first request is what a crash or a
    // refusal rests on (`docs/internal/decision-database.md`, "A start"):
    // one server at a time; the database checked before anything is
    // written; the port, so that a taken one changes nothing; the log
    // against the database; the tables; then the statements and the
    // workers, which are the new schema's.
    const stderr = std.io.getStdErr().writer();
    if (opts.development) try create_command.create_development(arena, stderr.any(), opts.data);
    const refused = if (opts.development)
        data_folder.start_refused_development(arena, stderr, opts.data)
    else
        data_folder.start_refused(arena, stderr, opts.data);
    if (refused catch true) return error.StartRefused;
    // Before SQLite opens the file, and until after it has closed it:
    // closing any descriptor of it drops SQLite's own locks.
    const lock = database_lock.acquire(db, .existing) catch |err| {
        database_lock.refusal_write(stderr, err, db) catch {};
        return error.StartRefused;
    };
    defer std.posix.close(lock);

    var storage = App.Storage.open_existing(db) catch |err| {
        stderr.print("error: {s} could not be opened: {}\n", .{ db, err }) catch {};
        return error.StartRefused;
    };
    defer storage.deinit();

    if (storage.check()) |refusal| return database_refused(&refusal, db);
    if (!storage.log_table_exists()) {
        not_created_write(stderr, db) catch {};
        return error.StartRefused;
    }

    // Now, so that a port that is taken is said now; who calls before the
    // handlers are ready is held (`first_start_check`).
    const listen_fd = listener_open(&io, opts.address) catch |err| {
        const port = opts.address.getPort();
        if (start_refusal.port_write(stderr, err, port) catch false) return error.StartRefused;
        if (start_address.listen_write(stderr, err, opts.address) catch false) {
            return error.StartRefused;
        }
        return err;
    };
    const actual_port = resolve_port(listen_fd, opts.address.getPort());

    if (storage.settings_begin()) |refusal| return database_refused(&refusal, db);
    // Here, with SQLite's own files made and before the first request.
    try data_folder.files_private(arena, db);
    const pending_index = try App.Wal.PendingIndex.create(allocator);
    const wal_opened = App.Wal.open(
        wal_path,
        pending_index,
        &storage,
        // Its own, which `create` gave it.
        null,
    ) catch |err| {
        // The database could not be read: its log is not at fault.
        if (storage.disk_fault()) |refusal| return database_refused(&refusal, db);
        log_open_refused(stderr, err, wal_path, db) catch {};
        return error.StartRefused;
    };
    var wal = wal_opened;
    defer wal.deinit();
    // Before the first save, and before the server takes the last one's
    // time from the log (`Server.init`).
    if (opts.clock_is_right) |text| {
        clock_said_right(&wal, saves.Day.parse(text).?, std.time.milliTimestamp());
    }

    // On stderr and not in the log output, which `--log-quiet` cuts: a
    // migration changes the database once, and is said once.
    const refusal_migrate = storage.migrate(&.{
        .writer = std.io.getStdErr().writer().any(),
        .db_path = db,
        .now_ms = std.time.milliTimestamp(),
    });
    if (refusal_migrate) |refusal| return database_refused(&refusal, db);
    storage.ready();
    // SQLite made its two beside the database: from here on, whether all
    // three stay what they are is asked once a tick.
    const files_watched = storage.files_watch(
        db,
        try std.mem.concatWithSentinel(arena, u8, &.{ db, "-wal" }, 0),
        try std.mem.concatWithSentinel(arena, u8, &.{ db, "-shm" }, 0),
    );
    files_watched catch {
        files_moved_write(stderr, db) catch {};
        return error.StartRefused;
    };
    assert(wal.migration == 0);
    wal.migration = @intCast(App.schema.migrations.len);

    var sm = StateMachine.init(
        &storage,
        @truncate(std.crypto.random.int(u128)),
        &secret_key,
    );

    // The failure record, beside the log (`failure_record.zig`).
    const failures_path =
        try std.mem.concatWithSentinel(arena, u8, &.{ db, failures_suffix }, 0);
    var failures: ?failure_record.Writer = if (opts.failures == 0) null else blk: {
        break :blk failure_record.Writer.open(failures_path, .{
            .slot_count = opts.failures,
            // A call record is its frames: calls keep inputs.
            .inputs = opts.failures_inputs or opts.failures_calls,
            .calls = opts.failures_calls,
            .registry_checksum = comptime protocol.registry_checksum(App.Operation),
        }) catch |err| switch (err) {
            // Said by `open`; the server runs without a record.
            error.FailuresNoSpace => break :blk null,
            error.FailuresUnusable => return error.InvalidConfig,
        };
    };
    defer if (failures) |*writer| writer.deinit();

    // Failure pages that show their record: what a handler threw goes to
    // the browser. Only when asked for by name; no other flag implies it
    // (`docs/internal/decision-failure-record.md`).
    var failure_development: failure_page.Development =
        if (opts.failures_on_page) failure_page.Development.init(opts.data) else undefined;
    if (opts.failures_on_page) {
        log.info("failure pages show their record (--failures-on-page): for development; " ++
            "a server that users reach must not be started with it", .{});
    }

    var time_real = TimeOS{};

    var tracer = try Trace.Tracer.init(allocator, time_real.time(), .{
        .log_trace = opts.log_trace,
    });

    var server = try Server.init(
        allocator,
        &io,
        &sm,
        &tracer,
        listen_fd,
        time_real.time(),
        &wal,
        pending_index,
    );
    server.wire_connections();
    if (failures) |*writer| server.failures = writer;
    if (opts.failures_on_page) server.failure_development = &failure_development;

    // Sidecar machinery is compiled in unconditionally, but pairing a
    // sidecar process is opt-in at runtime: only when the user passes
    // `--sidecar=<path>` or supplies a `--` argv for the supervisor to
    // spawn. Pure-native deployments leave Server.sidecar_bus_wired
    // false; tick-side SHM operations short-circuit on that flag.
    var sidecar_path_buffer: SidecarPathBuffer = undefined;
    const sidecar_path: ?[]const u8 = if (opts.sidecar != null or opts.sidecar_argv != null)
        opts.sidecar orelse sidecar_path_default(&sidecar_path_buffer, actual_port)
    else
        null;
    if (sidecar_path) |path| try server.wire_sidecar(allocator, path, actual_port);

    var listening: start_address.Listening = .{
        .address = opts.address,
        .given = opts.address_given,
    };
    listening.address.setPort(actual_port);

    // The system's process calls, which the supervisor makes: the
    // starts, the reaps, and the kills of the sidecars the server gave
    // up on.
    var os: supervisor.OS = .{};
    if (opts.sidecar_argv) |argv| {
        var env_requests = try sidecar_env_init(allocator, &server, sidecar_path.?, .requests);
        defer env_requests.deinit();

        var env_workers = try sidecar_env_init(allocator, &server, sidecar_path.?, .worker);
        defer env_workers.deinit();

        var sup = try Supervisor.init(
            allocator,
            &os,
            argv,
            &env_requests,
            &env_workers,
            App.sidecar_count,
            worker_processes_count(opts),
        );
        // A process that cannot start says why beside the socket.
        sup.socket_path = sidecar_path.?;
        var state = RunState{
            .server = &server,
            .io = &io,
            .time = time_real.time(),
            // From here the server pairs only the processes it is told
            // of (`SidecarProcesses.sidecar_ready_attested`).
            .supervision = Supervision.init(&server, sup),
            .tracer = &tracer,
            .admin = admin.Socket.init(actual_port),
            .data = opts.data,
            .development = opts.development,
            .listening = listening,
        };
        defer state.admin.deinit();
        defer state.trace_close();

        // Before the first child, which would be left running when the
        // trace file cannot be made.
        try trace_from_start(&state, trace_max_bytes);
        // Before the first child: from then on a stop takes them too.
        stop_signals_install();
        if (App.routes_need_sidecar) {
            state.first_start = .{ .development = opts.development };
            server.accepting = false;
            state.supervision.?.supervisor.failures_hold = !opts.development;
        }
        try state.supervision.?.start(&server);
        log_startup_opts(opts, actual_port);
        if (server.accepting) log.info("{}", .{listening});
        emit_port(actual_port);
        run_loop(&state);
    } else {
        var state = RunState{
            .server = &server,
            .io = &io,
            .time = time_real.time(),
            .supervision = null,
            .tracer = &tracer,
            .admin = admin.Socket.init(actual_port),
            .data = opts.data,
            .development = opts.development,
            .listening = listening,
        };
        defer state.admin.deinit();
        defer state.trace_close();

        try trace_from_start(&state, trace_max_bytes);
        stop_signals_install();
        log_startup_opts(opts, actual_port);
        if (sidecar_path == null and App.routes_need_sidecar) {
            log.warn("no command was given to run the project's handlers, so every page of " ++
                "theirs fails: start it with one after --, as in {}", .{
                start_command.StartCommand.init(opts.data, true),
            });
        }
        log.info("{}", .{listening});
        emit_port(actual_port);
        run_loop(&state);
    }
}

/// `start --clock-is-right=<day>`: on that day, a last save that is too
/// far ahead of the clock for saves to be taken (`saves.zig`) is put at
/// the clock's time, and the next one follows it. The saved rows are left
/// as they are. On another day it does nothing, and says so.
fn clock_said_right(wal: *App.Wal, day: saves.Day, now_ms: i64) void {
    assert(now_ms > 0);
    const today = saves.Day.of(now_ms);
    if (!std.meta.eql(day, today)) {
        log.warn("--clock-is-right={} holds for that day only, and today is {} (UTC): it " ++
            "does nothing. Take it out of the command", .{ day, today });
        return;
    }
    // The end of its second, as the server takes it.
    const last_ms = (wal.mutation_timestamp_s + 1) * std.time.ms_per_s;
    if (last_ms - now_ms <= saves.clock_ahead_max_ms) return;
    log.warn("the last save was at {}, and the clock says {}: the clock is right, as " ++
        "--clock-is-right says, and saves go on from its time. Rows saved with the wrong " ++
        "time keep it", .{ saves.Moment{ .ms = last_ms }, saves.Moment{ .ms = now_ms } });
    wal.clock_is_right(@divFloor(now_ms, std.time.ms_per_s));
}

/// `start --trace`: the admin socket's `start_trace` (`tiger-web trace`)
/// taken before the first tick, with no client to answer: one
/// mechanism, one file rule, one bound (`trace_start`).
fn trace_from_start(state: *RunState, trace_max_bytes: ?u64) !void {
    assert(state.tracer.options.writer == null);
    const max_bytes = trace_max_bytes orelse return;
    const stderr = std.io.getStdErr().writer();
    _ = trace_start(state, null, max_bytes, stderr.any()) catch return error.StartRefused;
    assert(state.tracer.options.writer != null);
}

/// The environment the supervisor starts a sidecar of `role` in: the
/// server's own without its secrets (`secrets.zig`), plus what tells the
/// sidecar which server it belongs to (`SHM`, `SOCK`) and what it is
/// started for (`TIGERWEB_ROLE`, `supervisor.env_role_put`). The same
/// three names a project's `start` hook is given by `tiger-web dev`.
fn sidecar_env_init(
    allocator: std.mem.Allocator,
    server: *const Server,
    sock: []const u8,
    role: protocol.ProcessRole,
) !std.process.EnvMap {
    assert(sock.len > 0);
    var env = try secrets.project_environment(allocator);
    errdefer env.deinit();

    const shm_bus = &server.shm_bus;
    assert(shm_bus.shm_name_len > 0);
    try env.put("SHM", shm_bus.shm_name[0..shm_bus.shm_name_len]);
    try env.put("SOCK", sock);
    try supervisor.env_role_put(&env, role);
    return env;
}

/// How many worker processes the supervisor starts: `--workers`, or none
/// for a project with no worker, whatever the flag says. A worker
/// process runs one run at a time and no request handler, so a project
/// with workers has at least one (`validate_config_opts`).
fn worker_processes_count(opts: ServerOptions) u8 {
    assert(opts.sidecar_argv != null);
    assert(opts.workers <= constants.worker_processes_max);
    if (!App.has_workers) return 0;
    assert(opts.workers >= 1);
    return opts.workers;
}

fn cmd_trace(cli: TraceArgs) void {
    const command = @import("trace_command.zig");
    const stderr = std.io.getStdErr().writer();
    if (std.mem.endsWith(u8, cli.target, ".json")) {
        if (cli.max != null) {
            stderr.print("error: --max is the bound of a trace to make, and {s} is one " ++
                "made before\n" ++
                "  = help: leave --max out: tiger-web trace {s}\n", .{
                cli.target, cli.target,
            }) catch {};
            std.process.exit(1);
        }
        trace_summary(cli.target, .unknown);
    }
    // Parse ":port" target.
    const port = if (std.mem.startsWith(u8, cli.target, ":"))
        std.fmt.parseInt(u16, cli.target[1..], 10) catch 0
    else
        0;
    if (port == 0) {
        stderr.print("error: '{s}': expected the port of a running server, as in :3000, or a " ++
            "trace, <file>.json\n", .{cli.target}) catch {};
        std.process.exit(1);
    }
    const max = cli.max orelse {
        stderr.print("error: a trace of a running server needs --max=<size>, the most bytes " ++
            "its file may take\n" ++
            "  = help: tiger-web trace --max=50mb :{d}\n", .{port}) catch {};
        std.process.exit(1);
    };
    // Refused before the server is asked: the server holds the bound
    // to the same rule (`trace_start`).
    const max_bytes = trace_size_parse("--max", max) orelse std.process.exit(1);

    var path_buffer: [admin.answer_size_max]u8 = undefined;
    const path, const end = trace_capture(port, max_bytes, &path_buffer);
    trace_summary(path, switch (end) {
        .stopped => command.Bound{ .not_reached = max_bytes },
        .limit_reached => command.Bound{ .reached = max_bytes },
        .server_silent => command.Bound.unknown,
    });
}

/// Print the summary of the trace at `path`, and exit.
fn trace_summary(path: []const u8, bound: @import("trace_command.zig").Bound) noreturn {
    const command = @import("trace_command.zig");
    const exit = command.run(gpa.allocator(), path, &operation_name, bound) catch |err| {
        std.io.getStdErr().writer().print("error: {s}: {}\n", .{ path, err }) catch {};
        std.process.exit(@intFromEnum(command.Exit.refused));
    };
    std.process.exit(@intFromEnum(exit));
}

/// How a trace of a running server ended.
const TraceEnd = enum {
    /// Ctrl-C, and the server said it stopped.
    stopped,
    /// The server stopped it at its bound.
    limit_reached,
    /// The server is gone, or did not answer: its file holds what it
    /// wrote until then.
    server_silent,
};

/// Have the server on `port` write a trace, until Ctrl-C or the bound.
/// The file's path, in `path_buffer`, and how it ended. Exits when no
/// trace was begun. All it says is on stderr: the result is the summary.
fn trace_capture(
    port: u16,
    max_bytes: u64,
    path_buffer: *[admin.answer_size_max]u8,
) struct { []const u8, TraceEnd } {
    assert(port != 0);
    assert(max_bytes >= trace_size_min);

    // Connect to admin socket.
    var admin_path_buffer: admin.PathBuffer = undefined;
    const admin_path = admin.path_format(&admin_path_buffer, port);

    const stderr = std.io.getStdErr().writer();
    stderr.print("connecting to server at :{d}...\n", .{port}) catch {};

    // Connect to the admin socket.
    const fd = std.posix.socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0) catch |err| {
        stderr.print("error: no socket to reach the server with could be made: {s}\n", .{
            @errorName(err),
        }) catch {};
        std.process.exit(1);
    };
    defer std.posix.close(fd);

    var addr: std.posix.sockaddr.un = .{ .family = std.posix.AF.UNIX, .path = undefined };
    @memset(&addr.path, 0);
    stdx.copy_disjoint(.exact, u8, addr.path[0..admin_path.len], admin_path);
    std.posix.connect(fd, @ptrCast(&addr), @sizeOf(std.posix.sockaddr.un)) catch |err| {
        stderr.print("error: no server could be reached on port {d}, so nothing was traced\n" ++
            "  --> {s}: {s}\n" ++
            "  = help: start the server, or give the port it runs on. A server that another " ++
            "user started is traced as that user\n", .{
            port, admin_path, @errorName(err),
        }) catch {};
        std.process.exit(1);
    };

    // Send start_trace command with max bytes.
    var cmd_buf: [admin.command_size_max]u8 = undefined;
    const cmd = std.fmt.bufPrint(&cmd_buf, "start_trace {d}\n", .{max_bytes}) catch unreachable;
    _ = std.posix.sendto(fd, cmd, std.posix.MSG.NOSIGNAL, null, 0) catch |err| {
        stderr.print("error: the server on port {d} ended before it was asked to trace: {s}\n", .{
            port, @errorName(err),
        }) catch {};
        std.process.exit(1);
    };

    // Read response.
    const resp_n = std.posix.recv(fd, path_buffer, 0) catch 0;
    if (resp_n == 0) {
        stderr.print("error: the server on port {d} ended before it began the trace: its log " ++
            "says why\n", .{port}) catch {};
        std.process.exit(1);
    }
    const resp = std.mem.trimRight(u8, path_buffer[0..resp_n], "\n");
    stderr.print("{s}\n", .{resp}) catch {};
    const started = "started: ";
    if (!std.mem.startsWith(u8, resp, started)) {
        std.process.exit(1);
    }
    stderr.print("tracing... press Ctrl-C to stop\n", .{}) catch {};
    const end = trace_wait(fd);
    stderr.print("{s}\n", .{switch (end) {
        .stopped => "stopped",
        .limit_reached => "stopped: the trace reached its bound",
        .server_silent => "stopped: the server gave no answer. What follows is of what it had " ++
            "written until then",
    }}) catch {};
    return .{ resp[started.len..], end };
}

/// Wait for Ctrl-C, then have the server stop the trace; or for the
/// server's word that it reached its bound.
fn trace_wait(fd: std.posix.fd_t) TraceEnd {
    // Wait for Ctrl-C (SIGINT).
    const handler = struct {
        var stop: bool = false;
        fn handle(_: c_int) callconv(.C) void {
            stop = true;
        }
    };
    const act = std.posix.Sigaction{
        .handler = .{ .handler = handler.handle },
        .mask = std.posix.empty_sigset,
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.INT, &act, null);

    // Set a receive timeout so we don't hang if the server is slow or
    // the connection is broken.
    const timeout = std.posix.timeval{ .sec = 2, .usec = 0 };
    std.posix.setsockopt(
        fd,
        std.posix.SOL.SOCKET,
        std.posix.SO.RCVTIMEO,
        std.mem.asBytes(&timeout),
    ) catch {};

    // The server says nothing until it is asked, unless the bound is
    // reached or it is gone: then the wait is over too.
    var polled = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
    while (!handler.stop) {
        const ready = std.posix.poll(&polled, 100) catch return .server_silent;
        if (ready > 0) break;
    } else {
        _ = std.posix.sendto(fd, "stop_trace\n", std.posix.MSG.NOSIGNAL, null, 0) catch
            return .server_silent;
    }

    var answer_buffer: [128]u8 = undefined;
    const answer_size = std.posix.recv(fd, &answer_buffer, 0) catch 0;
    const answer = answer_buffer[0..answer_size];
    if (std.mem.startsWith(u8, answer, admin.trace_limit_answer)) return .limit_reached;
    if (std.mem.startsWith(u8, answer, "stopped")) return .stopped;
    return .server_silent;
}

/// The commands that read a failure record, which serve no request:
/// also the simulated server's program (`check_main.zig`), for the
/// records of its runs.
pub const RecordCommand = union(enum) {
    failures: FailuresArgs,
    replay: ReplayArgs,

    pub fn run(command: RecordCommand) void {
        switch (command) {
            .failures => |cli| cmd_failures(cli),
            .replay => |cli| cmd_replay(cli),
        }
    }
};

fn cmd_failures(cli: FailuresArgs) void {
    failures_run(gpa.allocator(), cli) catch |err| {
        std.io.getStdErr().writer().print("error: {}\n", .{err}) catch {};
        std.process.exit(1);
    };
}

/// The operations' names, for a record of this server's registry.
fn operation_name(operation: u16) ?[]const u8 {
    const value = project_shapes.operation_from_value(App.Operation, operation) orelse return null;
    return @tagName(value);
}

/// The names of an action's queries, for the same commands.
fn operation_keys(operation: u16) []const []const u8 {
    if (operation >= App.prefetch_keys.len) return &.{};
    return App.prefetch_keys[operation];
}

/// The failure record a command reads: the one of a server's data, when
/// `given` is a folder; else the file itself, one moved aside or exported.
fn record_path(arena: std.mem.Allocator, given: []const u8) ![]const u8 {
    if (given.len == 0) return given;
    const stat = std.fs.cwd().statFile(given) catch return given;
    if (stat.kind != .directory) return given;
    const db = try data_folder.database_path(arena, given);
    return std.mem.concat(arena, u8, &.{ db, failures_suffix });
}

/// The record's file, open to be read. Null when it is not one, and why is
/// said on `stderr`.
fn record_open(stderr: anytype, given: []const u8, path: []const u8) !?std.fs.File {
    const named_help = "  = help: name the folder the server was started on (--data; `.` for " ++
        "dev's), or a record's own file\n";
    const file = std.fs.cwd().openFile(path, .{}) catch |err| {
        const missing = switch (err) {
            error.FileNotFound => true,
            else => false,
        };
        if (!missing) {
            try stderr.print("error: {s}: {}\n", .{ path, err });
        } else if (std.mem.eql(u8, given, path)) {
            try stderr.print("error: {s} is not there\n" ++ named_help, .{path});
        } else {
            try stderr.print("error: {s} has no failure record in it ({s})\n" ++
                "  = why: a server makes one as it starts, unless it is given --failures=0\n" ++
                named_help, .{ given, path });
        }
        return null;
    };
    errdefer file.close();

    var beginning: [schema_command.sqlite_header.len]u8 = undefined;
    const len = try file.preadAll(&beginning, 0);
    if (!std.mem.eql(u8, beginning[0..len], schema_command.sqlite_header)) return file;
    try stderr.print("error: {s} is a database, not its failure record\n" ++
        "  = help: name the folder it is in: {s}\n", .{
        path, std.fs.path.dirname(path) orelse ".",
    });
    file.close();
    return null;
}

fn failures_run(allocator: std.mem.Allocator, cli: FailuresArgs) !void {
    const command = @import("failures_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    const path = try record_path(allocator, cli.data);
    const file = try record_open(stderr, cli.data, path) orelse std.process.exit(1);
    defer file.close();

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = try failures_slot_count(file, source, stderr, path);
    const names = command.Names{
        .registry_checksum = comptime protocol.registry_checksum(App.Operation),
        .name_of = &operation_name,
        .keys_of = &operation_keys,
    };
    const prefix = cli.reference orelse {
        if (cli.raw or cli.call != null or cli.@"export" != null) {
            try stderr.print("error: --raw, --call and --export name a record: " ++
                "give its reference\n", .{});
            std.process.exit(1);
        }
        const count = try command.list(allocator, source, slot_count, names, cli.calls, stdout);
        if (count == 0) try stderr.print("{s}: no records\n", .{path});
        return;
    };
    var header: failure_record.SlotHeader = undefined;
    _ = command.lookup(source, slot_count, prefix, &header) catch |err| {
        try stderr.print("error: {s}: '{s}': {s}\n", .{ path, prefix, switch (err) {
            error.PrefixInvalid => "a reference is 8 to 32 hex digits",
            error.NotFound => "no record has this reference",
            error.Ambiguous => "more than one record's reference begins so: give more digits",
        } });
        std.process.exit(1);
    };
    try failures_reference_run(allocator, cli, source, slot_count, names, path, header.reference);
}

/// One reference's records: every one in full, or one's frames (`--raw`).
fn failures_reference_run(
    allocator: std.mem.Allocator,
    cli: FailuresArgs,
    source: failure_record.Target,
    slot_count: u32,
    names: @import("failures_command.zig").Names,
    path: []const u8,
    reference: u128,
) !void {
    const command = @import("failures_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    if (cli.@"export") |export_path| {
        if (std.mem.endsWith(u8, export_path, ".json")) {
            if (cli.raw) {
                try stderr.print("error: --raw writes the frames to stdout, --export a file: " ++
                    "one or the other\n", .{});
                std.process.exit(1);
            }
            const exported = try failures_export_text(
                allocator,
                source,
                slot_count,
                reference,
                cli.call,
                export_path,
            );
            if (!exported) std.process.exit(1);
            return;
        }
        if (cli.raw) {
            try stderr.print("error: --raw writes the frames to stdout, --export a file: " ++
                "one or the other\n", .{});
            std.process.exit(1);
        }
        const target = try allocator.dupeZ(u8, export_path);
        const count = command.export_records(
            allocator,
            source,
            slot_count,
            reference,
            cli.call,
            target,
        ) catch |err| {
            const reason = switch (err) {
                error.NotFound => "no record of that CALL",
                error.FramesDamaged => "a record's frames do not match their checksum: " ++
                    "damaged, or written over by a running server; nothing exported",
                error.PathAlreadyExists => "a file is there already: give a new path",
                else => @errorName(err),
            };
            try stderr.print("error: {s}: {x:0>32}: {s}\n", .{ export_path, reference, reason });
            std.process.exit(1);
        };
        try stdout.print("{s}: {d} record{s} of {x:0>32}. Read with: tiger-web failures " ++
            "{s}; replay with: tiger-web replay {s}\n", .{
            export_path,
            count,
            if (count == 1) "" else "s",
            reference,
            export_path,
            export_path,
        });
        return;
    }
    if (!cli.raw) {
        const shown = try command.show_reference(
            allocator,
            stdout,
            source,
            slot_count,
            reference,
            cli.call,
            names,
        );
        if (shown == 0) {
            try stderr.print("error: {s}: {x:0>32}: no record of CALL {?d}\n", .{
                path,
                reference,
                cli.call,
            });
            std.process.exit(1);
        }
        return;
    }
    var header: failure_record.SlotHeader = undefined;
    const index = command.raw_pick(
        allocator,
        source,
        slot_count,
        reference,
        cli.call,
        &header,
    ) catch |err| {
        try stderr.print("error: {s}: {x:0>32}: {s}\n", .{ path, reference, switch (err) {
            error.NotFound => "no record of that CALL",
            error.CallNeeded => "it has a record per CALL: name one with --call=<n>",
            else => |e| return e,
        } });
        std.process.exit(1);
    };
    const frames = try allocator.create([failure_record.frames_size]u8);
    defer allocator.destroy(frames);

    const frames_checked = command.frames_checked(source, slot_count, index, &header, frames);
    try command.show(allocator, stderr, &header, names, frames_checked);
    if (frames_checked) |bytes| try stdout.writeAll(bytes);
}

/// `failures --export=<file>.json`: one record's CALL written as text
/// (`call_text.zig`), to a new file, to read, edit and run with
/// `tiger-web replay <file>.json`. False when refused, said on stderr.
fn failures_export_text(
    allocator: std.mem.Allocator,
    source: failure_record.Target,
    slot_count: u32,
    reference: u128,
    call_number: ?u8,
    export_path: []const u8,
) !bool {
    const replay = @import("replay_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const call = try replay.call_pick(
        arena,
        stderr,
        source,
        slot_count,
        reference,
        call_number,
        replay_project(),
    ) orelse return false;
    var diagnostic: call_text.Diagnostic = .{};
    const text = CallText.export_text(arena, call, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            try stderr.print("error: {x:0>32}: its CALL cannot be written as text: {s}\n", .{
                reference,
                diagnostic.message,
            });
            return false;
        },
    };
    const file = std.fs.cwd().createFile(export_path, .{ .exclusive = true }) catch |err| {
        try stderr.print("error: {s}: {s}\n", .{ export_path, switch (err) {
            error.PathAlreadyExists => "a file is there already: give a new path",
            else => @errorName(err),
        } });
        return false;
    };
    defer file.close();

    try file.writeAll(text);
    try stdout.print("{s}: the CALL of {x:0>32} as text. Edit it, then run it with: " ++
        "tiger-web replay {s}\n", .{ export_path, reference, export_path });
    return true;
}

/// What replay knows of this build's project.
fn replay_project() @import("replay_command.zig").Project {
    return .{
        .names = .{
            .registry_checksum = comptime protocol.registry_checksum(App.Operation),
            .name_of = &operation_name,
            .keys_of = &operation_keys,
        },
        .native = &operation_native,
    };
}

/// The slots of the file: its header's, or, when the header does not
/// check (a file moved aside for it), as many as its size holds.
fn failures_slot_count(
    file: std.fs.File,
    source: failure_record.Target,
    stderr: anytype,
    path: []const u8,
) !u32 {
    if (failure_record.file_header_read(source)) |header| return header.slot_count;
    const size = (try file.stat()).size;
    const slots = if (size <= failure_record.header_size)
        0
    else
        (size - failure_record.header_size) / failure_record.slot_size;
    const slot_count: u32 = @intCast(@min(slots, failure_record.slots_max));
    try stderr.print("{s}: its header is not this format's: reading the {d} slots its " ++
        "size holds\n", .{ path, slot_count });
    if (slot_count == 0) std.process.exit(1);
    return slot_count;
}

fn cmd_replay(cli: ReplayArgs) void {
    const exit = replay_run(gpa.allocator(), cli) catch |err| {
        std.io.getStdErr().writer().print("error: {}\n", .{err}) catch {};
        std.process.exit(@intFromEnum(@import("replay_command.zig").Exit.refused));
    };
    std.process.exit(@intFromEnum(exit));
}

/// The operation's handler is native Zig: the server calls it with no
/// CALL, so a record of it holds nothing to replay.
fn operation_native(operation: u16) bool {
    @setEvalBranchQuota(project_shapes.branches_max);
    const value = project_shapes.operation_from_value(App.Operation, operation) orelse return false;
    switch (value) {
        inline else => |comptime_value| {
            return !App.handler_dispatch.is_sidecar_operation(comptime_value);
        },
    }
}

fn replay_run(allocator: std.mem.Allocator, cli: ReplayArgs) !@import("replay_command.zig").Exit {
    const command = @import("failures_command.zig");
    const replay = @import("replay_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    const handlers = cli.handlers orelse {
        try stderr.print("error: --handlers: the command that runs the project's handlers. " ++
            "tiger-web replay gives the TypeScript SDK's\n", .{});
        return .refused;
    };
    if (std.mem.endsWith(u8, cli.path, ".json")) {
        if (cli.all or cli.call != null or cli.reference != null) {
            try stderr.print("error: {s}: a CALL as text is one CALL: give no reference, no " ++
                "--call and no --all\n", .{cli.path});
            return .refused;
        }
        return replay_text_run(allocator, cli.path, handlers);
    }
    const path = try record_path(allocator, cli.path);
    const file = try record_open(stderr, cli.path, path) orelse return .refused;
    defer file.close();

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = try failures_slot_count(file, source, stderr, path);
    const project = replay_project();
    if (cli.all) {
        if (cli.reference != null or cli.call != null) {
            try stderr.print("error: --all replays every record: give no reference and " ++
                "no --call\n", .{});
            return .refused;
        }
        return replay.run_all(allocator, stdout, source, slot_count, cli.path, handlers, project);
    }
    const reference = if (cli.reference) |prefix| reference: {
        var header: failure_record.SlotHeader = undefined;
        _ = command.lookup(source, slot_count, prefix, &header) catch |err| {
            try stderr.print("error: {s}: '{s}': {s}\n", .{ path, prefix, switch (err) {
                error.PrefixInvalid => "a reference is 8 to 32 hex digits",
                error.NotFound => "no record has this reference",
                error.Ambiguous => "more than one record's reference begins so: give more digits",
            } });
            return .refused;
        };
        break :reference header.reference;
    } else try replay.sole_reference(source, slot_count, stderr) orelse return .refused;
    const call = cli.call;
    return replay.run(allocator, stdout, source, slot_count, reference, call, handlers, project);
}

/// `replay <file>.json`: the CALL the text says, read as outside input
/// and encoded by the server's builders (`call_text.zig`), given to the
/// handlers (`replay_command.run_text`).
fn replay_text_run(
    allocator: std.mem.Allocator,
    path: []const u8,
    handlers: []const u8,
) !@import("replay_command.zig").Exit {
    const replay = @import("replay_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    // One byte past the most read, so that a text over it is refused by
    // `import_frame`, which names the limit, and not cut short here.
    const text = std.fs.cwd().readFileAlloc(arena, path, call_text.text_size_max + 1) catch |err|
        switch (err) {
            error.FileTooBig => {
                try stderr.print("error: {s}: over {d} bytes, the most a CALL's text is " ++
                    "(text_size_max)\n", .{ path, call_text.text_size_max });
                return .refused;
            },
            else => {
                try stderr.print("error: {s}: {}\n", .{ path, err });
                return .refused;
            },
        };
    const frame = try arena.create([protocol.frame_max]u8);
    var diagnostic: call_text.Diagnostic = .{};
    const len = CallText.import_frame(arena, text, frame, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            try stderr.print("error: {s}: {s}\n", .{ path, diagnostic.message });
            return .refused;
        },
    };
    try stdout.print("replay {s}\n", .{path});
    return replay.run_text(allocator, stdout, frame[0..len], handlers, replay_project().names);
}

/// `tiger-web schema --data=<folder> reset`.
pub fn cmd_schema(cli: SchemaArgs) void {
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    if (!std.mem.eql(u8, cli.action, "reset")) {
        stderr.print("error: unknown schema action '{s}': the only one is `reset`. A start " ++
            "makes the tables, from schema.sql and migrations/\n", .{cli.action}) catch {};
        std.process.exit(1);
    }
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    schema_command.reset(arena.allocator(), stdout.any(), stderr.any(), cli.data) catch |err| {
        switch (err) {
            error.Refused => {}, // Said by `reset`.
            else => log.err("schema reset: {}", .{err}),
        }
        std.process.exit(1);
    };
}

// --- Init helpers (each under 70 lines) ---

/// The smallest bound a trace file is given: one event of the largest
/// size the tracer writes. A smaller file could hold no event, and the
/// trace would stop before it began.
const trace_size_min: u64 = Trace.trace_span_size_max;

/// The bound of a trace file, `trace --max` and `start --trace-max`
/// alike: a size string (e.g. "50mb", "100kb", "1gb", or bytes) to
/// bytes, at least `trace_size_min`. Null when refused, said in the log
/// under the flag's name.
fn trace_size_parse(flag: []const u8, raw: []const u8) ?u64 {
    var i: usize = 0;
    while (i < raw.len and raw[i] >= '0' and raw[i] <= '9') : (i += 1) {}
    if (i == 0) {
        log.err("{s}: invalid size '{s}' (e.g. 50mb, 100kb, 1gb)", .{ flag, raw });
        return null;
    }
    const number = std.fmt.parseInt(u64, raw[0..i], 10) catch {
        log.err("{s}: invalid number in size '{s}'", .{ flag, raw[0..i] });
        return null;
    };
    const suffix = raw[i..];
    const multiplier: u64 = if (std.ascii.eqlIgnoreCase(suffix, "kb"))
        1024
    else if (std.ascii.eqlIgnoreCase(suffix, "mb"))
        1024 * 1024
    else if (std.ascii.eqlIgnoreCase(suffix, "gb"))
        1024 * 1024 * 1024
    else if (suffix.len == 0)
        1 // bare number = bytes
    else {
        log.err("{s}: unknown unit '{s}' (use kb, mb, or gb)", .{ flag, suffix });
        return null;
    };
    const size = std.math.mul(u64, number, multiplier) catch {
        log.err("{s}: '{s}' is more bytes than can be counted", .{ flag, raw });
        return null;
    };
    if (size < trace_size_min) {
        log.err("{s}: a trace file holds at least {d} bytes (one event), given {d}", .{
            flag,
            trace_size_min,
            size,
        });
        return null;
    }
    assert(size >= trace_size_min);
    return size;
}

/// Generate a trace filename from the current timestamp.
/// Format: trace-YYYY-MM-DD-HHMMSS.json (30 chars + sentinel)
const trace_path_len = "trace-YYYY-MM-DD-HHMMSS.json".len;

fn generate_trace_path() [trace_path_len:0]u8 {
    var buf: [trace_path_len:0]u8 = undefined;
    const ts: u64 = @intCast(std.time.timestamp());
    const epoch = std.time.epoch.EpochSeconds{ .secs = ts };
    const day = epoch.getEpochDay().calculateYearDay();
    const month_day = day.calculateMonthDay();
    const day_secs = epoch.getDaySeconds();
    _ = std.fmt.bufPrint(&buf, "trace-{d:0>4}-{d:0>2}-{d:0>2}-{d:0>2}{d:0>2}{d:0>2}.json", .{
        day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
    }) catch unreachable;
    buf[trace_path_len] = 0;
    return buf;
}

/// Collect sidecar command argv from extended args after `--`.
/// Static buffer — the returned slice must outlive main() because
/// the supervisor respawns processes using this argv.
var sidecar_argv_buf: [16][]const u8 = undefined;

fn collect_sidecar_argv(args: *std.process.ArgIterator) ?[]const []const u8 {
    var argc: usize = 0;
    while (args.next()) |arg| {
        if (argc >= sidecar_argv_buf.len) {
            log.err("too many sidecar command arguments (max {d})", .{sidecar_argv_buf.len});
            std.process.exit(1);
        }
        sidecar_argv_buf[argc] = arg;
        argc += 1;
    }
    return if (argc > 0) sidecar_argv_buf[0..argc] else null;
}

/// Listen on `address`. On a port of its own on the whole machine, whatever
/// the address: a server's shared memory and sockets are named by its port.
fn listener_open(io: *IO, address: std.net.Address) !IO.fd_t {
    if (address.getPort() != 0) try io.port_free_check(address.getPort());
    return io.open_listener(address, constants.listen_backlog);
}

/// Read back the actual port when port=0 (OS-assigned).
fn resolve_port(listen_fd: IO.fd_t, requested: u16) u16 {
    if (requested != 0) return requested;
    var bound_addr = std.net.Address.initIp6(.{0} ** 16, 0, 0, 0);
    // The longer of the two families' (IPv6's).
    var addr_len = bound_addr.getOsSockLen();
    std.posix.getsockname(listen_fd, &bound_addr.any, &addr_len) catch unreachable;
    return bound_addr.getPort();
}

fn log_startup_opts(opts: ServerOptions, actual_port: u16) void {
    // cp-discipline: from tigerbeetle@5d934474:src/tigerbeetle/main.zig:331-334.
    // Stamps the binary's identity at startup. release_client_min is the
    // minimum compatible adapter package version (TigerWeb's analog to TB's
    // minimum compatible client SDK). releases_bundled is a Tracked
    // follow-up — wired once the server loads its own multiversion binary
    // on startup (currently multiversion code is present but not invoked
    // by main; logging it requires a `Multiversion.releases_bundled()`
    // call site, which lands with the multiversion-loader phase).
    log.info("release={}", .{constants.config.process.release});
    log.info("release_client_min={}", .{constants.config.process.release_client_min});
    log.info("git_commit={?s}", .{constants.config.process.git_commit});
    log.info("data: {s}", .{opts.data});
    if (opts.failures == 0) log.info("failure record: none (--failures=0)", .{});
    log.info("tick_interval={d}ms connections={d}", .{
        tick_ns / std.time.ns_per_ms,
        Server.connections_max,
    });
    if (opts.log_debug) log.info("log_level=debug log_trace={}", .{opts.log_trace});
    if (opts.sidecar != null or opts.sidecar_argv != null) {
        // Not "paired": that is when one connects and passes the
        // handshake, which the server logs then.
        var path_buffer: SidecarPathBuffer = undefined;
        log.info("sidecar: expected on {s}", .{
            opts.sidecar orelse sidecar_path_default(&path_buffer, actual_port),
        });
        if (App.has_workers) {
            if (opts.sidecar_argv != null) {
                log.info("worker processes: {d} (--workers), each runs one run at a time", .{
                    worker_processes_count(opts),
                });
            } else {
                log.info(
                    "worker processes: those that connect with TIGERWEB_ROLE=worker, at most {d}",
                    .{constants.worker_processes_max},
                );
            }
        }
    } else {
        // A cron and a worker run in sidecar processes, as handlers do:
        // without them, none runs, and nothing else would say so.
        if (App.crons.len > 0) {
            log.warn("{d} cron{s} and no sidecar: none runs. A cron runs in the sidecar; " ++
                "start the server with its command after `--`", .{
                App.crons.len,
                if (App.crons.len == 1) "" else "s",
            });
        }
        if (App.has_workers) {
            log.warn("this project has workers and no sidecar: none runs, and their " ++
                "dispatches wait. A worker runs in a worker process; start the server " ++
                "with its command after `--`", .{});
        }
    }
}

/// The write-ahead log's file is the database's path with this added.
/// SQLite's own files beside a database are `-wal` and `-shm`.
const wal_suffix = @import("framework/wal.zig").file_suffix;

/// The failure record's file, as the log's (`failure_record.zig`).
const failures_suffix = failure_record.file_suffix;

/// The database has no table of the server's: `create` did not make it.
/// Its log would be begun by the start, and its tables made: a new site.
fn not_created_write(w: anytype, db: []const u8) !void {
    try w.print("error: {s} was not made by `tiger-web create`\n" ++
        "  = why: it has no tables, and a start on it would be a new, empty site\n" ++
        "  = help: if this is the wrong folder, correct --data. A new site is made in a folder " ++
        "of its own: `tiger-web create <folder>`. Nothing was changed\n", .{db});
}

/// Why the server does not start on this database, as the last thing
/// said (`migrations.refusal_write`). The caller returns without
/// changing the file: `Storage.open` keeps the close from moving SQLite's
/// own log into it.
fn database_refused(refusal: *const migrations.Refusal, db: []const u8) error{StartRefused} {
    var buffered = std.io.bufferedWriter(std.io.getStdErr().writer());
    migrations.refusal_write(buffered.writer(), refusal, &App.schema, db) catch {};
    buffered.flush() catch {};
    return error.StartRefused;
}

/// The names led to other files by the time the server had opened them.
fn files_moved_write(w: anytype, db: []const u8) !void {
    try w.print("error: {s}, or a file SQLite keeps beside it, was moved or replaced while the " ++
        "server started on it\n" ++
        "  = help: end what moves it, then start again\n", .{db});
}

fn build_differs(name: []const u8) void {
    log.err("{s}: the file compiled into this server is not the one the build read. " ++
        "Build the project again (`tiger-web build`); nothing under tigerweb/ is " ++
        "edited by hand", .{name});
}

/// Why the server does not start on this database and this log. It
/// starts on files it can show to be one history, and on a log that is
/// missing its end (said in the log output); on anything else it does
/// not, and changes nothing. The way out keeps every file
/// (`restore_command.zig`): a database that is restored has every row,
/// and no log.
fn log_open_refused(
    w: anytype,
    err: App.Wal.OpenError,
    log_path: []const u8,
    db: []const u8,
) !void {
    const folder = std.fs.path.dirname(db) orelse ".";
    try switch (err) {
        error.NotALog => w.print("error: {s} is not a log of this server\n" ++
            "  = why: the log of {s} is kept there, and another file is in its place\n", .{
            log_path, db,
        }),
        error.LogVersionUnsupported => w.print("error: {s} was written by another version of " ++
            "the server\n" ++
            "  = why: this one reads the format's versions {d} to {d}; the one found is in the " ++
            "warning above. The version that wrote it can still start on it\n", .{
            log_path,
            App.Wal.entry_format_version_oldest_read,
            App.Wal.entry_format_version,
        }),
        error.EntryKindUnknown => w.print("error: {s} holds an entry this server does not know\n" ++
            "  = why: a server of another build wrote it (the entry is in the warning above). " ++
            "That build can still start on it\n", .{log_path}),
        error.LineageMismatch => w.print("error: {s} is the log of another database than {s}\n" ++
            "  = why: one of the two files came from somewhere else\n", .{ log_path, db }),
        error.DatabaseNotOfThisLog => w.print("error: {s} is a log, and {s} has never had one\n" ++
            "  = why: the database is new, or not the one this log was written for\n", .{
            log_path, db,
        }),
        error.HistoryMismatch => w.print("error: {s} and {s} are not of one moment\n" ++
            "  = why: they began together, and the log holds another entry than the last one " ++
            "the database saved for a worker: one of the two was put back from a copy\n", .{
            log_path, db,
        }),
        error.SetAsideFailed => return w.print("error: {s} could not be put in order\n" ++
            "  = why: its last entries go to a file beside it before the server can start, and " ++
            "that file could not be written: the warning above says why. The log still holds " ++
            "them\n" ++
            "  = help: if the disk is full, " ++ migrations.room_help ++ "\n", .{log_path}),
        error.LogIdentityUnreadable => {
            try w.print("error: {s} does not say which log is its own\n" ++
                "  = why: its table tiger_web_log, which is the server's, does not hold the row " ++
                "the server wrote\n" ++
                "  = help: ", .{db});
            try migrations.restore_write(w, folder);
            return w.writeAll(" Nothing was changed\n");
        },
    };
    try w.print("  = help: to go on with every row of the database and a new log, restore the " ++
        "database into its own place: `tiger-web restore --data={s} {s}`. It keeps these " ++
        "files, in a folder beside it, and does not run the workers that had not finished. " ++
        "Nothing was changed\n", .{ folder, db });
}

/// Where a sidecar connects when the server is given a sidecar command
/// and no `--sidecar=<path>`: named by the server's port, as its shared
/// memory is (`/dev/shm/tiger-<port>`), so each server on a machine has
/// its own. One fixed name was shared by every server started so: the
/// second took the socket over, and the first's sidecars, started again,
/// connected to the second, which refused to pair with them.
const sidecar_path_prefix = "/tmp/tiger_web_sidecar_";
const sidecar_path_suffix = ".sock";
/// The longest path: a port has at most 5 digits. Under the 107 bytes a
/// Unix socket's path holds (`io.zig` asserts it at the listen).
const SidecarPathBuffer = [sidecar_path_prefix.len + 5 + sidecar_path_suffix.len]u8;

comptime {
    assert(@sizeOf(SidecarPathBuffer) <= 107);
}

fn sidecar_path_default(buffer: *SidecarPathBuffer, port: u16) []const u8 {
    assert(port > 0);
    const path = std.fmt.bufPrint(buffer, sidecar_path_prefix ++ "{d}" ++ sidecar_path_suffix, .{
        port,
    }) catch unreachable;
    assert(path.len > sidecar_path_prefix.len + sidecar_path_suffix.len);
    return path;
}

fn validate_config_opts(opts: ServerOptions) error{InvalidConfig}!*const [auth.key_length]u8 {
    assert(opts.data.len > 0); // `needs_check`.
    if (opts.sidecar) |path| {
        // The kernel's limit on a socket address, less its final zero.
        const path_max = @typeInfo(std.meta.FieldType(std.posix.sockaddr.un, .path)).array.len - 1;
        if (path.len == 0 or path.len > path_max) {
            log.err(
                "--sidecar: a socket path has 1 to {d} bytes, this one has {d}: {s}",
                .{ path_max, path.len, path },
            );
            return error.InvalidConfig;
        }
    }
    if (opts.clock_is_right) |text| if (saves.Day.parse(text) == null) {
        log.err("--clock-is-right: a day is written YYYY-MM-DD, as {}, given {s}", .{
            saves.Day.of(std.time.milliTimestamp()), text,
        });
        return error.InvalidConfig;
    };
    if (opts.failures > failure_record.slots_max) {
        log.err("--failures: at most {d} slots, given {d}", .{
            failure_record.slots_max,
            opts.failures,
        });
        return error.InvalidConfig;
    }
    if (opts.failures_inputs and opts.failures == 0) {
        log.err("--failures-inputs keeps inputs in the failure record, and --failures=0 " ++
            "keeps none", .{});
        return error.InvalidConfig;
    }
    if (opts.failures_on_page and opts.failures == 0) {
        log.err("--failures-on-page shows each failure's record, and --failures=0 " ++
            "keeps none", .{});
        return error.InvalidConfig;
    }
    if (opts.failures_on_page and opts.data.len > failure_page.data_path_max) {
        log.err("--failures-on-page: the page's commands name the data's folder, of at most " ++
            "{d} bytes; --data has {d}", .{ failure_page.data_path_max, opts.data.len });
        return error.InvalidConfig;
    }
    if (opts.failures_calls and opts.failures == 0) {
        log.err("--failures-calls keeps every call in the failure record, and --failures=0 " ++
            "keeps none", .{});
        return error.InvalidConfig;
    }
    if (opts.workers > constants.worker_processes_max) {
        log.err("--workers: at most {d} worker processes, given {d}", .{
            constants.worker_processes_max,
            opts.workers,
        });
        return error.InvalidConfig;
    }
    // A worker runs only in a worker process: with none, every dispatch
    // would wait for good (`docs/internal/lifecycles.md`).
    if (App.has_workers and opts.sidecar_argv != null and opts.workers == 0) {
        log.err("this project has workers: --workers is 1 to {d}", .{
            constants.worker_processes_max,
        });
        return error.InvalidConfig;
    }
    if (opts.log_trace and !opts.log_debug) {
        log.err("--log-debug must be provided when using --log-trace", .{});
        return error.InvalidConfig;
    }
    // As `trace --max` is: a trace file has a bound, and the bound is
    // given with the trace it bounds.
    if (opts.trace and opts.trace_max == null) {
        log.err("--trace needs --trace-max=<size> (e.g. 50mb): a trace file has a bound", .{});
        return error.InvalidConfig;
    }
    if (opts.trace_max != null and !opts.trace) {
        log.err("--trace must be provided when using --trace-max (to trace a running " ++
            "server: tiger-web trace --max=<size> :<port>)", .{});
        return error.InvalidConfig;
    }
    if (opts.log_quiet and opts.log_debug) {
        log.err("--log-quiet and --log-debug ask for opposite things", .{});
        return error.InvalidConfig;
    }
    log_level_runtime = if (opts.log_debug) .debug else if (opts.log_quiet) .warn else .info;

    const secret = secrets.read(.SECRET_KEY);
    assert(start_refusal.key_refused(secret, opts.development) == null); // `needs_check`.
    const secret_env = secret orelse blk: {
        assert(opts.development);
        log.warn("SECRET_KEY not set — using development default (not safe for production: " ++
            "cookies can be forged, and handlers' random values follow from a failure's " ++
            "reference)", .{});
        break :blk start_refusal.key_development;
    };
    return secret_env[0..auth.key_length];
}

/// The port, as a bare number on a line of its own: the first thing the
/// server writes to stdout, once its port is its own and, if it has a
/// sidecar, the shared memory the sidecar attaches to exists. Whoever
/// started the server (`tiger-web dev`, the benchmark and integration
/// harnesses) waits for it.
///
/// Whoever connects from then on is answered, with a page: one that comes
/// before the handlers are ready is held until they are
/// (`first_start_check`). When that is, is the log's "listening on", and
/// the admin socket's `sidecars-status`, which `dev` asks. This line does
/// not wait for it, because it has to be first: a handler file that prints
/// as it loads writes to the same stdout, before it is ready.
///
/// TB prints its port only when asked for port 0, since that is the
/// only time its tests cannot know it. Ours is printed always: the dev
/// loop starts the server on a fixed port too and still has to know
/// when the shared memory is there, and one behaviour is one path less
/// than two.
fn emit_port(actual_port: u16) void {
    assert(actual_port != 0);
    std.io.getStdOut().writer().print("{d}\n", .{actual_port}) catch {};
}

// --- Main event loop ---

/// All mutable state for the event loop. No module-level vars.
/// TB pattern: state on a struct, passed by pointer.
const RunState = struct {
    server: *Server,
    io: *IO,
    /// Paces the ticks. Monotonic: a wall-clock step must not stretch
    /// or skip one.
    time: Time,
    /// The server and the supervisor of its sidecar processes, wired
    /// (`supervision.zig`); null for a server that started none
    /// (`--sidecar` without `--`, or no sidecar).
    supervision: ?Supervision,
    tracer: *Trace.Tracer,
    admin: admin.Socket,
    /// What a server that lost its database's files needs to write them
    /// out (`rescue.zig`): `ServerOptions`.
    data: []const u8,
    development: bool,
    /// Said when the server takes its callers.
    listening: start_address.Listening,
    /// Until the handlers' first process is ready; null from then on, and
    /// for a server that has none to wait for.
    first_start: ?FirstStart = null,

    // The trace being written, from the start (`--trace`) or from the
    // admin socket's `start_trace` (`trace_start`): one at a time, and
    // the tracer's writer is this one's while it lasts.
    trace_file: ?std.fs.File = null,
    trace_writer: ?TraceWriter = null,
    /// The admin client that started the trace: told when it fills.
    /// Null for a trace from the start, which no client asked for.
    trace_client: ?admin.Client = null,

    fn trace_close(self: *RunState) void {
        assert((self.trace_file == null) == (self.trace_writer == null));
        self.tracer.options.writer = null;
        self.trace_writer = null;
        self.trace_client = null;
        if (self.trace_file) |*f| {
            f.close();
            self.trace_file = null;
        }
    }
};

/// A trace file's name: `trace-YYYY-MM-DD-HHMMSS.json`.
const TracePath = [trace_path_len:0]u8;

/// Begin writing the tracer's events to a new file in the working
/// directory, named for the time it begins (`generate_trace_path`), of
/// at most `max_bytes`: what `start --trace` does before the first tick
/// and the admin socket's `start_trace` (`tiger-web trace`) does on a
/// running server, for `client`. A file of that name is not written
/// over: of two traces begun in one second, the second is refused. Why
/// there is none is said on `words` (`trace_file.zig`).
fn trace_start(
    state: *RunState,
    client: ?admin.Client,
    max_bytes: u64,
    words: std.io.AnyWriter,
) error{Refused}!TracePath {
    assert(state.tracer.options.writer == null);
    assert(state.trace_file == null);
    assert(state.trace_writer == null);
    assert(max_bytes >= trace_size_min);

    const path = generate_trace_path();
    state.trace_file = switch (trace_file.make(&path)) {
        .file => |file| file,
        .refused => |errno| return trace_refused(words, errno),
    };
    state.trace_writer = TraceWriter.init(state.trace_file.?, max_bytes);
    const writer = state.trace_writer.?.any();
    writer.writeAll("[\n") catch |err| {
        state.trace_close();
        std.fs.cwd().deleteFile(&path) catch {};
        return trace_refused(words, switch (err) {
            error.NoSpaceLeft => .NOSPC,
            else => .IO,
        });
    };
    state.trace_client = client;
    state.tracer.options.writer = writer;
    log.info("tracing started: {s}, at most {d} bytes", .{ @as([]const u8, &path), max_bytes });
    return path;
}

fn trace_refused(words: std.io.AnyWriter, errno: std.posix.E) error{Refused} {
    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder: ?[]const u8 = std.posix.getcwd(&folder_buffer) catch null;
    const named = if (folder) |path| path.len <= trace_file.folder_size_max else false;
    const user = trace_file.geteuid();
    trace_file.refusal_write(words, errno, if (named) folder else null, user) catch {};
    return error.Refused;
}

fn run_loop(state: *RunState) void {
    while (true) {
        stop_signal_check(state);
        const tick_start = state.time.monotonic();
        state.server.tick();
        server_stop_check(state);
        // Before the supervisor's tick, which reaps what was killed.
        sidecar_kills_carry_out(state);

        // Stop tracing when size limit reached.
        if (state.trace_writer) |*tw| {
            if (tw.limit_reached()) {
                log.info(
                    "trace file limit reached ({d} bytes), tracing stopped",
                    .{tw.bytes_written},
                );
                if (state.trace_client) |client| {
                    state.admin.respond(client, admin.trace_limit_answer);
                }
                state.trace_close();
            }
        }

        if (state.admin.poll()) |received| admin_command_run(state, received);

        // Composition root wiring: server ↔ supervisor.
        if (state.supervision) |*supervision| {
            supervision.tick(state.server, state.server.tick_count);
        }
        if (state.first_start != null) first_start_check(state);

        // Run IO until the next tick is due. Ticks stay `tick_ns`
        // apart however busy the server is: see `Server.wait_next`.
        while (true) {
            const elapsed = state.time.monotonic().duration_since(tick_start);
            switch (state.server.wait_next(tick_ns, elapsed.ns)) {
                .tick => break,
                .poll => {
                    state.io.run();
                    state.server.poll();
                },
                .block_ns => |wait_ns| state.io.run_once_for_ns(wait_ns),
            }
            // The IO's callbacks reach the server too (a frame read
            // from a sidecar's socket).
            server_stop_check(state);
            sidecar_kills_carry_out(state);
        }
    }
}

/// While the handlers' first process is starting: accept the callers the
/// kernel holds once it is ready, or stop (`first_start.zig`). Once a tick,
/// after the supervisor's.
fn first_start_check(state: *RunState) void {
    assert(!state.server.accepting);
    const processes = &state.supervision.?.supervisor;
    const elapsed_ms = @as(u64, state.server.tick_count) * constants.tick_ms;
    switch (state.first_start.?.step(switch (sidecars_status(state)) {
        .ready => .ready,
        .failed => .failed,
        .starting => .starting,
    }, elapsed_ms)) {
        .wait => {},
        .accept => {
            processes.failures_hold = false;
            state.first_start = null;
            state.server.accepting = true;
            log.info("{}", .{state.listening});
        },
        .stop => {
            // Before the last words: what the processes print is over.
            processes.shutdown();
            state.admin.deinit();
            const stderr = std.io.getStdErr().writer();
            const kept = if (processes.failure_kept) |*kept| kept else null;
            start_refusal.handlers_late_write(stderr, processes.argv, kept) catch {};
            std.process.exit(1);
        },
    }
}

/// Carry out a command from the admin socket (`framework/admin.zig`),
/// and answer the client that sent it.
fn admin_command_run(state: *RunState, received: admin.Received) void {
    const client = received.client;
    switch (received.command) {
        .start_trace => |max_bytes| runtime_trace_start(state, client, max_bytes),
        .stop_trace => {
            if (state.trace_writer) |*tw| {
                log.info("tracing stopped ({d} bytes)", .{tw.bytes_written});
                var resp_buf: [80]u8 = undefined;
                const resp = std.fmt.bufPrint(
                    &resp_buf,
                    "stopped: {d} bytes\n",
                    .{tw.bytes_written},
                ) catch "stopped\n";
                state.admin.respond(client, resp);
                state.trace_close();
            } else {
                state.admin.respond(client, "error: tracing not active\n");
            }
        },
        .sidecars_restart => sidecars_restart(state, client),
        .sidecars_status => switch (sidecars_status(state)) {
            inline else => |status| state.admin.respond(client, @tagName(status) ++ "\n"),
        },
        .unknown => state.admin.respond(client, "error: unknown command\n"),
    }
}

fn runtime_trace_start(state: *RunState, client: admin.Client, max_bytes: u64) void {
    if (state.tracer.options.writer != null) {
        state.admin.respond(client, "error: this server is being traced already, by another " ++
            "`tiger-web trace` or by `start --trace`: one trace at a time\n");
        return;
    }
    // From outside the server: `tiger-web trace` refuses it first
    // (`trace_size_parse`); anything else on the socket may not.
    if (max_bytes < trace_size_min) {
        state.admin.respond(client, "error: the bound is below one event\n");
        return;
    }
    var resp_buf: [admin.answer_size_max]u8 = undefined;
    var words = std.io.fixedBufferStream(&resp_buf);
    const path = trace_start(state, client, max_bytes, words.writer().any()) catch {
        // It has room for the longest (`trace_file.zig`, its test).
        return state.admin.respond(client, words.getWritten());
    };
    // The whole path: the client reads the file, from a directory of its
    // own. One too long for the answer is given by its name.
    var whole_buf: [std.fs.max_path_bytes]u8 = undefined;
    const name: []const u8 = &path;
    const whole = std.fs.cwd().realpath(name, &whole_buf) catch name;
    const resp = std.fmt.bufPrint(&resp_buf, "started: {s}\n", .{whole}) catch
        std.fmt.bufPrint(&resp_buf, "started: {s}\n", .{name}) catch unreachable;
    state.admin.respond(client, resp);
}

/// `sidecars-status`: whether a page can be served now. After
/// `sidecars-restart` it is not `ready` until a new process has paired:
/// the restart gave up on every connection before it was answered.
fn sidecars_status(state: *const RunState) admin.SidecarsStatus {
    if (state.server.sidecar_any_ready()) return .ready;
    const supervision = if (state.supervision) |*supervision| supervision else return .starting;
    if (supervision.supervisor.start_failed(.requests)) return .failed;
    return .starting;
}

/// `sidecars-restart`: every sidecar process this server started is
/// replaced by one started now, from the command as it is on the disk
/// (`tiger-web dev`, after a handler changed): `Supervision.restart`.
/// Refused by a server that started no process (`--sidecar` without
/// `--`): whoever started its sidecars restarts them.
fn sidecars_restart(state: *RunState, client: admin.Client) void {
    const supervision = if (state.supervision) |*supervision| supervision else {
        state.admin.respond(client, "error: this server started no sidecar process " ++
            "(start ... -- <command>): whoever started its sidecars restarts them\n");
        return;
    };
    const connections = supervision.restart(state.server, state.server.tick_count);
    const processes = supervision.supervisor.processes.len;
    log.info("sidecars-restart: {d} connections given up on, {d} processes started again", .{
        connections,
        processes,
    });
    var answer_buffer: [64]u8 = undefined;
    const answer = std.fmt.bufPrint(
        &answer_buffer,
        admin.sidecars_restart_answer ++ "{d} processes\n",
        .{processes},
    ) catch unreachable;
    state.admin.respond(client, answer);
}

/// Kill the sidecar processes the server gave up on (a response
/// timeout, a protocol violation, a worker process whose run the server
/// ended and that did not stop in the grace after it) or replaces (a
/// worker process whose run did not end cleanly): it names them, by the
/// id each paired with, and kills none itself (`SidecarProcesses.kills`).
/// Called after every call into the server, so that each kill follows
/// its ask in the same turn of the loop, before the supervisor reaps;
/// `tick` asserts all were taken. Who is killed, and why SIGKILL:
/// `Supervisor.kill_process`. A server that started no process asks
/// none (`Server.Processes.terminate_sidecar_connection`).
fn sidecar_kills_carry_out(state: *RunState) void {
    if (state.supervision) |*supervision| {
        _ = supervision.kills_carry_out(state.server, .server_asked);
    } else {
        assert(state.server.sidecar_kill_take() == null);
    }
}

/// The server found it cannot go on serving correctly (`Server.stop`,
/// said in its log where it was found): the sidecars it started are
/// killed, as at a stop signal, and it exits with 1 (with
/// `failure_record.assertion_stop_exit_code` at an assertion on a
/// development server: piece 9.5), before it runs again. Called after
/// every call into the server.
fn server_stop_check(state: *RunState) void {
    const reason = state.server.stop orelse return;
    // Whatever ends it, its files may have gone since the last tick.
    state.server.files_check();
    if (state.server.files_trouble != null) files_lost(state);
    log.err("the server stops: {s}", .{switch (reason) {
        .sidecar_not_child => "a sidecar process is not the process the server started " ++
            "(its start line, above)",
        .slots_quarantined => "every request slot is quarantined (above)",
        .assertion => "an assertion failed (its record, above): a development server " ++
            "(--failures-on-page) stops at one",
        .database_files => unreachable, // `files_lost`, above.
    }});
    if (state.supervision) |*supervision| supervision.supervisor.shutdown();
    std.process.exit(switch (reason) {
        .sidecar_not_child, .slots_quarantined => 1,
        .assertion => failure_record.assertion_stop_exit_code,
        .database_files => unreachable,
    });
}

/// The database's files are not the ones the server has open: it answers
/// nothing more, writes what was saved to a new file (`rescue.zig`), and
/// ends. The connections are closed first, and the port, so that nobody
/// waits for an answer and nothing is saved that the copy does not hold.
fn files_lost(state: *RunState) noreturn {
    const server = state.server;
    if (state.supervision) |*supervision| supervision.supervisor.shutdown();
    state.admin.deinit();
    std.posix.close(server.listen_fd);
    for (server.connections) |*connection| {
        // The descriptor is still the ring's: its end is said, not closed.
        if (connection.fd > 0) std.posix.shutdown(connection.fd, .both) catch {};
    }
    // The server's own memory is made at the start; this is its last work.
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const arena = arena_state.allocator();
    const database_copy = @import("framework/database_copy.zig");
    const workers = database_copy.Workers.of_pending(arena, server.pending_index) catch
        database_copy.Workers{ .kinds = &.{} };
    rescue.run(arena, std.io.getStdErr().writer().any(), &.{
        .connection = server.state_machine.storage.db,
        .data = state.data,
        .workers = if (state.development) null else workers,
        .trouble = server.files_trouble.?,
        .signal = &stop_signal,
    });
    std.process.exit(1);
}

/// The signal that asked the server to stop
/// (SIGTERM, SIGINT), 0 for none: set by the handler, read by the loop
/// (`stop_signal_check`). The handler only stores it: nothing else is
/// safe in a signal handler.
var stop_signal = std.atomic.Value(u8).init(0);

fn stop_signal_store(signal: c_int) callconv(.C) void {
    stop_signal.store(@intCast(signal), .release);
}

/// A server that starts its sidecars stops them as it stops: each
/// process group killed and its leader reaped (`Supervisor.shutdown`).
/// Left to see their sockets close, as a sidecar does, one stuck in a
/// handler's loop would see nothing and run on with no server, and
/// under `tiger-web dev` every reload of the server would leave one.
/// The server has no shutdown procedure of its own: after its sidecars
/// it dies by the signal that came, as it did with none caught. But first
/// it looks at the database's files, with sidecars or without: whoever
/// deleted them may stop the site in the same tick, and what it has open
/// goes with it.
fn stop_signals_install() void {
    const action = std.posix.Sigaction{
        .handler = .{ .handler = stop_signal_store },
        .mask = std.posix.empty_sigset,
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.TERM, &action, null);
    std.posix.sigaction(std.posix.SIG.INT, &action, null);
}

fn stop_signal_check(state: *RunState) void {
    const signal: u6 = @intCast(stop_signal.load(.acquire));
    if (signal == 0) return;
    assert(signal == std.posix.SIG.TERM or signal == std.posix.SIG.INT);
    state.server.files_check();
    server_stop_check(state);
    if (state.supervision) |*supervision| {
        log.info("signal {d}: the sidecar processes are killed, then the server", .{signal});
        supervision.supervisor.shutdown();
    }
    state.admin.deinit();
    const default = std.posix.Sigaction{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.empty_sigset,
        .flags = 0,
    };
    std.posix.sigaction(signal, &default, null);
    std.posix.raise(signal) catch {};
    // A signal blocked, or ignored since: still stopped, as asked.
    std.process.exit(128 + @as(u8, signal));
}
