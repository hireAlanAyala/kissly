const std = @import("std");
const start_error = @import("dte/start_error.zig");
const command_error = @import("command_error.zig");
const assert = std.debug.assert;

/// Where the project compiled into this binary finds the framework
/// (it imports this file as `host`).
pub const dte = @import("dte.zig");
const stdx = @import("stdx");
pub const build_options = @import("build_options");
const IO = @import("dte/io.zig").IO;
const App = @import("app.zig");
// Resolve Handlers (needs IO for sidecar), then construct SM.
// SM is handler-agnostic — pure framework services.
const StateMachine = App.StateMachineWithType(App.Storage);
const ServerType = @import("dte/server.zig").ServerType;
const Time = @import("dte/time.zig").Time;
const TimeOS = @import("dte/time.zig").TimeOS;
const saves = @import("dte/saves.zig");
const Trace = @import("trace.zig");
const TraceWriter = @import("dte/trace_writer.zig").TraceWriter;
const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const failure_record = @import("dte/failure_record.zig");
const failure_page = @import("dte/failure_page.zig");
const backup_command = @import("backup_command.zig");
const create_command = @import("create_command.zig");
const data_folder = @import("data_folder.zig");
const database_lock = @import("dte/database_lock.zig");
const panic_bounded = stdx.panic_bounded;
const framework_files = @import("dte/files.zig");
const migrations = @import("dte/migrations.zig");
const processor = @import("dte/processor.zig");
const protocol = @import("dte/protocol.zig");
const secrets = @import("dte/secrets.zig");
const call_text = @import("call_text.zig");
const reset_command = @import("reset_command.zig");
const rescue = @import("rescue.zig");
const restore_command = @import("restore_command.zig");
const project_root = @import("project_root.zig");
const project_settings = @import("project_settings.zig");
const server_dev_files = @import("dte/server_dev_files.zig");
const server_processes = @import("dte/server_processes.zig");
const first_start = @import("dte/first_start.zig");
const FirstStart = first_start.FirstStart;
const stop_wait = @import("dte/stop_wait.zig");
const ServerStopWait = stop_wait.ServerStopWaitType(Server);
const start_address = @import("start_address.zig");
const start_refusal = @import("start_refusal.zig");
const start_runs = @import("start_runs.zig");
const pack_start = @import("pack_start.zig");
const tables_prepared = @import("dte/tables_prepared.zig");
const tables_refusal = @import("tables_refusal.zig");
const trace_file = @import("trace_file.zig");
/// The commands and their flags (`server_arguments.zig`, which the
/// reference page of the command line is written from).
const arguments = @import("server_arguments.zig");
const arguments_gone = @import("arguments_gone.zig");
const Command = arguments.Command;
pub const StartArgs = arguments.StartArgs;
const TraceArgs = arguments.TraceArgs;
const FailuresArgs = arguments.FailuresArgs;
const ReplayArgs = arguments.ReplayArgs;
/// A CALL as text for this build's operations (`failures --export-text`,
/// `replay *.json`).
const CallText = call_text.CallTextType(call_text.ProjectType(App));

const Server = ServerType(App, IO, App.Storage);
const supervisor = @import("dte/supervisor.zig");
const Supervisor = supervisor.SupervisorType(supervisor.OS);
const Supervision = @import("dte/supervision.zig").SupervisionType(Server, Supervisor);
const admin = @import("dte/admin.zig");
const marks = @import("dte/marks.zig");
const storage_packs = @import("dte/storage_packs.zig");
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
    if (arguments_gone.find(std.os.argv[1..])) |refusal| {
        refusal.write(std.io.getStdErr().writer()) catch {};
        std.process.exit(1);
    }
    if (std.os.argv.len == 2 and std.mem.eql(u8, std.mem.span(std.os.argv[1]), "--version")) {
        std.io.getStdOut().writer().print("{}\n", .{Version{}}) catch {};
        return;
    }
    if (std.os.argv.len == 2 and
        std.mem.eql(u8, std.mem.span(std.os.argv[1]), arguments.tables_check))
    {
        std.process.exit(@intFromBool(tables_refusal.linked_refused()));
    }
    help_asked();
    var args = std.process.args();
    const cmd = stdx.flags(&args, Command);
    // Before any command, and so before anything reads a table.
    if (tables_refusal.linked_refused()) std.process.exit(1);
    try tables_prepared.make();
    // From the project's folder, wherever in it the command was typed.
    // Outside one, a server that needs its files says so (`start`).
    _ = project_root.enter();
    switch (cmd) {
        .create => |cli| cmd_create(cli),
        .start => |cli| cmd_start(cli),
        .trace => |cli| cmd_trace(cli),
        .reset => cmd_reset(),
        .backup => |cli| cmd_copy(.backup, cli.data, cli.file),
        .restore => |cli| cmd_copy(.{ .restore = cli.as }, cli.data, cli.file),
        .failures => |cli| cmd_failures(cli),
        .replay => |cli| cmd_replay(cli),
    }
}

/// The version of the `kissly` that built this server, and the commit
/// that was made from: what `kissly --version` says of itself.
/// The log of a start says it too.
const Version = struct {
    pub fn format(_: Version, comptime _: []const u8, _: anytype, writer: anytype) !void {
        const process = constants.config.process;
        const commit = process.git_commit orelse [_]u8{'0'} ** 40;
        try writer.print("kissly {} ({s})", .{ process.release, commit[0..12] });
    }
};

/// Typed alone the server says what there is to type, as the CLI does; and
/// for `help`, a word people try.
fn help_asked() void {
    const argv = std.os.argv;
    if (argv.len < 2) {
        std.io.getStdErr().writeAll(Command.help) catch {};
        std.process.exit(1);
    }
    if (std.mem.eql(u8, std.mem.span(argv[1]), "help")) {
        std.io.getStdOut().writeAll(Command.help) catch {};
        std.process.exit(0);
    }
}

/// `kissly create`.
fn cmd_create(cli: arguments.CreateArgs) void {
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    if (migrations.digests_verify(App.schema())) |name| {
        build_differs(name);
        std.process.exit(1);
    }
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    create_command.create(arena.allocator(), stdout.any(), stderr.any(), cli.data) catch |err| {
        switch (err) {
            error.Refused => {}, // Said by `create`.
            else => unexpected_write(stderr, "create", err),
        }
        std.process.exit(1);
    };
}

/// `kissly backup` and `kissly restore`.
fn cmd_copy(
    command: union(enum) { backup, restore: ?arguments.RestoreAs },
    data: []const u8,
    file: []const u8,
) void {
    const stdout = std.io.getStdOut().writer().any();
    const stderr = std.io.getStdErr().writer().any();
    // What a database copied has to have is what this build says.
    if (migrations.digests_verify(App.schema())) |name| {
        build_differs(name);
        std.process.exit(1);
    }
    if (data.len == 0) {
        command_error.write(stderr, .data_unnamed, "--data is empty\n" ++
            "  = why: it names the folder the server was started on\n" ++
            "  = help: write the folder; a variable that is not set gives nothing\n", .{}) catch
            {};
        std.process.exit(1);
    }
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    const done = switch (command) {
        .backup => backup_command.backup(arena.allocator(), stdout, stderr, data, file),
        .restore => |as_said| restore_command.restore(
            arena.allocator(),
            stdout,
            stderr,
            data,
            file,
            as_said orelse {
                restore_command.as_missing_write(stderr, data, file) catch {};
                std.process.exit(1);
            },
        ),
    };
    done catch |err| {
        switch (err) {
            error.Refused => {}, // Said by the command.
            else => unexpected_write(stderr, @tagName(command), err),
        }
        std.process.exit(1);
    };
}

/// An error no command expects: ours, until somebody shows otherwise.
fn unexpected_write(writer: anytype, name: []const u8, err: anyerror) void {
    command_error.write(writer, .command_failed, "`{s}` could not go on\n" ++
        "  = cause: {s}\n" ++
        "  = help: this is a fault of Kissly, not of your project: report it, with these " ++
        "lines\n", .{ name, @errorName(err) }) catch {};
}

pub fn cmd_start(cli: StartArgs) void {
    const key = secrets.read(.SECRET_KEY);
    const address, const data = needs_check(cli, key) orelse std.process.exit(1);
    server_run(gpa.allocator(), .{
        .address = address,
        .address_given = cli.address != null,
        .data = data,
        .development = cli.development,
        .pack = cli.pack,
        .pack_delete_days = cli.@"pack-delete-days",
        .pack_hour = pack_hour_of(&cli),
        .sidecar = cli.sidecar,
        .log = cli.log,
        .trace = cli.trace,
        .trace_max = cli.@"trace-max",
        .failures = cli.failures,
        .settings = project_settings_read(),
        .workers = cli.workers,
        .clock_is_right = cli.@"clock-is-right",
        .run = cli.run,
    }) catch |err| {
        // Said whole already, and the last line should be what to do.
        switch (err) {
            error.StartRefused, error.InvalidConfig => {},
            else => start_error.write(
                std.io.getStdErr().writer(),
                .server_failed,
                "the server could not go on\n" ++
                    "  = cause: {s}\n" ++
                    "  = help: the lines above say what it was doing. When neither they nor the " ++
                    "machine explain it, it is a fault of Kissly: report it, with them\n",
                .{@errorName(err)},
            ) catch {},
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
    if (data == null) data_missing_write(stderr);
    const address = start_address.read(cli.address, cli.port, cli.development);
    if (address == .refused) start_address.refusal_write(stderr, address.refused) catch {};
    const key_refusal = start_refusal.key_refused(key, cli.development);
    if (key_refusal) |refusal| start_refusal.key_write(stderr, refusal) catch {};
    // Read again where the server is made (`server_run`).
    const packs_refused = if (pack_settings_read(stderr, cli.pack, cli.development)) |_|
        false
    else |_|
        true;
    const days_refused = if (pack_delete_days_read(
        stderr,
        cli.@"pack-delete-days",
        cli.development,
    )) |_| false else |_| true;
    const hour_refused = if (pack_hour_read(stderr, pack_hour_of(&cli), cli.development)) |_|
        false
    else |_|
        true;

    if (data == null or address == .refused or key_refusal != null or packs_refused or
        days_refused or hour_refused)
    {
        return null;
    }
    return .{ address.address, data.? };
}

/// There is no folder a start takes when none is given: one would be
/// silently wrong in a container, where it goes with the container.
fn data_missing_write(writer: anytype) void {
    start_error.write(writer, .data_missing, "start needs --data=<folder>, the folder the " ++
        "site's data is in\n" ++
        "  = why: which disk it is on, and what is backed up, is yours to say\n" ++
        "  = help: a new site, once: `kissly create --data=/var/lib/shop`, which says the " ++
        "command that runs it\n", .{}) catch {};
}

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
    /// `StartArgs.pack`.
    pack: ?[]const u8 = null,
    /// `StartArgs.pack-delete-days`.
    pack_delete_days: ?u32 = null,
    /// `StartArgs.pack-hour-site`, `-person` and `-strangers`, in bytes.
    pack_hour: PackHour = .{},
    sidecar: ?[]const u8 = null,
    log: arguments.LogLevel = .info,
    /// Trace from the start (`trace_start`), to a file of at most
    /// `trace_max` bytes: `--trace` and `--trace-max`, given together.
    trace: bool = false,
    trace_max: ?[]const u8 = null,
    /// What the failure record (`<db>.failures`) keeps.
    failures: arguments.FailuresKept = .failures,
    /// The project's `.framework`: how many failures are kept. Null in a
    /// folder that has none.
    settings: ?project_settings.Settings = null,
    /// Worker processes the supervisor starts (`StartArgs.workers`).
    workers: u8 = constants.worker_processes_default,
    /// `--clock-is-right`: the day it holds for, as given.
    clock_is_right: ?[]const u8 = null,
    /// `--run`: the crons and workers a trial's start runs, as given.
    run: ?[]const u8 = null,

    /// The folder as a command has to be given it: null for the
    /// project's own, which every command reads when none is named.
    fn data_named(opts: *const ServerOptions) ?[]const u8 {
        if (opts.settings) |*settings| {
            if (std.mem.eql(u8, settings.data(), opts.data)) return null;
        }
        return opts.data;
    }
};

/// The project's `.framework`, read from the working directory, which is
/// the project's folder when there is one. Ends the program when it does
/// not read: said by the reader.
fn project_settings_read() ?project_settings.Settings {
    const stderr = std.io.getStdErr().writer();
    return project_settings.read(gpa.allocator(), stderr) catch std.process.exit(1);
}

/// How many records the failure record holds: `.framework`'s, or what the
/// kind kept is given.
fn failures_max_of(opts: *const ServerOptions) error{InvalidConfig}!u32 {
    const stderr = std.io.getStdErr().writer();
    if (opts.settings) |*settings| {
        const given = settings.failures_max(stderr) catch return error.InvalidConfig;
        if (given) |failures_max| return failures_max;
    }
    return switch (opts.failures) {
        .failures, .inputs => failure_record.slots_default,
        // Successes share the ring with the failures.
        .calls => failure_record.slots_development,
    };
}

/// Run the server. Returns errors instead of calling process.exit.
/// Blocks indefinitely in the event loop until the process is killed.
pub fn server_run(allocator: std.mem.Allocator, opts: ServerOptions) !void {
    if (sidecar_supervised(opts)) {
        // Before anything is opened: it changes nothing, and is said once.
        const words = std.io.getStdErr().writer();
        var actions_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const actions = actions_program_path(&actions_buffer) catch return error.StartRefused;
        if (start_refusal.handlers_write(words, actions) catch true) return error.StartRefused;
    }
    const secret_key = auth.Key.init(try validate_config_opts(opts));
    const failures_max = try failures_max_of(&opts);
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
    // (`dte/files.zig`, `verify`), and a migration that is not
    // the one the build checked is not run (`dte/migrations.zig`).
    if (framework_files.verify(App.files())) |file| {
        build_differs(file.path);
        return error.InvalidConfig;
    }
    if (migrations.digests_verify(App.schema())) |name| {
        build_differs(name);
        return error.InvalidConfig;
    }
    // `kissly dev`'s server alone: which build it serves is beside it, and
    // not in it (`App.build_learned`).
    const build_first: ?server_dev_files.Build = if (App.build_learned())
        Server.Changes.build_read() orelse {
            build_differs("framework/" ++ server_dev_files.Build.file_name);
            return error.InvalidConfig;
        }
    else
        null;

    // The order from here to the first request is what a crash or a
    // refusal rests on (`docs/internal/decision-database.md`, "A start",
    // and `docs/internal/decision-start-order.md`): one server at a time;
    // the database checked before anything is written; the port, so that
    // a taken one changes nothing; the log against the database; the
    // server, its files and the processes of its handlers, one of them
    // ready; and only then the tables (`tables_open`), the statements and
    // the workers, which are the new schema's. Whatever can refuse comes
    // before the tables: a start that failed changed none.
    const stderr = std.io.getStdErr().writer();
    const pack_settings = try pack_settings_read(stderr, opts.pack, opts.development);
    const pack_delete_days = try pack_delete_days_read(
        stderr,
        opts.pack_delete_days,
        opts.development,
    );
    const pack_hour = try pack_hour_read(stderr, opts.pack_hour, opts.development);
    // Before the development database is made: a mistyped name makes none.
    try run_names_check(arena, stderr, opts.run, opts.data, opts.development);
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

    var storage = App.Storage.open_existing(db, App.schema()) catch |err| {
        start_error.write(stderr, .database_unopened, "{s} could not be opened\n" ++
            "  = saved: nothing was changed\n" ++
            "  = cause: {s}\n" ++
            "  = help: `ls -la` in its folder says whose the file is: run the server as that " ++
            "user\n", .{ db, @errorName(err) }) catch {};
        return error.StartRefused;
    };
    defer storage.deinit();

    if (storage.check()) |refusal| return database_refused(&refusal, db);
    if (!storage.log_table_exists()) {
        not_created_write(stderr, db) catch {};
        return error.StartRefused;
    }
    if (storage.mark_read() == .resetting) {
        data_folder.resetting_write(stderr, db) catch {};
        return error.StartRefused;
    }
    // Which crons and workers this start runs: read once, here, before
    // anything of the database is changed and before the server is made,
    // and the same for as long as it lives (`dte/runs.zig`).
    const runs_context: start_runs.Context = .{
        .data = opts.data,
        .db = db,
        .development = opts.development,
    };
    const runs_word, const runs = try runs_read(stderr, &storage, opts.run, &runs_context);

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

    // Before anything of the database is changed: a bucket that cannot be
    // used is one more reason not to start.
    if (!App.uses_pack()) assert(pack_settings == null);
    const pack_bucket: ?*pack_start.PackFiles = if (pack_settings) |settings| switch (settings) {
        .folder => null,
        .bucket => |account| try pack_start.PackFiles.bucket_open(
            allocator,
            stderr,
            .{ .account = account },
        ),
    } else null;

    if (storage.settings_begin()) |refusal| return database_refused(&refusal, db);
    // Every start of a trial says that it is one, and what it runs. Where
    // files are kept, the eraser says what it means for them
    // (`server_packs_erase.zig`).
    try runs_say(arena, &runs, runs_word, &runs_context);
    // Here, with SQLite's own files made and before the first request.
    try data_folder.files_private(arena, db);
    const pending_index = try App.Wal.pending_index_create(allocator);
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

    // Not read before the tables are the project's (`tables_open`).
    var sm = StateMachine.init_before_tables(
        &storage,
        @truncate(std.crypto.random.int(u128)),
        &secret_key,
    );

    // The failure record, beside the log (`failure_record.zig`).
    const failures_path =
        try std.mem.concatWithSentinel(arena, u8, &.{ db, failures_suffix }, 0);
    var failures: ?failure_record.Writer = if (failures_max == 0) null else blk: {
        break :blk failure_record.Writer.open(failures_path, .{
            .slot_count = failures_max,
            // A call record is its frames: calls keep inputs.
            .inputs = opts.failures.keeps(.inputs),
            .calls = opts.failures.keeps(.calls),
            .registry_checksum = App.registry_checksum(),
        }) catch |err| switch (err) {
            // Said by `open`; the server runs without a record.
            error.FailuresNoSpace => break :blk null,
            error.FailuresUnusable => return error.InvalidConfig,
        };
    };
    defer if (failures) |*writer| writer.deinit();

    // Failure pages that show their record: what a handler threw goes to
    // the browser. In development only
    // (`docs/internal/decision-failure-record.md`).
    var failure_development: failure_page.Development = undefined;
    if (opts.development) {
        failure_development = failure_page.Development.init(opts.data_named());
        log.info("failure pages show their record (--development): a server that users " ++
            "reach must not be started with it", .{});
    }

    var time_real = TimeOS{};

    var tracer = try Trace.Tracer.init(allocator, time_real.time(), .{
        .log_trace = opts.log == .trace,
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
    if (build_first) |*build| Server.Changes.build_set(&server, build);
    // Before its sidecar is wired and before its first tick: until here it
    // is a server that runs nothing.
    Server.Workers.runs_set(&server, runs);
    if (failures) |*writer| server.failures = writer;
    if (opts.development) server.failure_development = &failure_development;

    // Sidecar machinery is compiled in unconditionally, but pairing a
    // sidecar process is decided at runtime: the supervisor starts them
    // for a project whose handlers run in one, or `--sidecar=<path>`
    // says that something else does. Pure-native deployments leave
    // Server.sidecar_bus_wired false; tick-side SHM operations
    // short-circuit on that flag.
    var sidecar_path_buffer: SidecarPathBuffer = undefined;
    const sidecar_path: ?[]const u8 = if (opts.sidecar != null or sidecar_supervised(opts))
        opts.sidecar orelse sidecar_path_default(&sidecar_path_buffer, opts.data)
    else
        null;
    if (sidecar_path) |path| try server.wire_sidecar(allocator, path, actual_port);
    if (sidecar_path != null) server.write_places_path = server_processes.write_places_path;

    var listening: start_address.Listening = .{
        .address = opts.address,
        .given = opts.address_given,
    };
    listening.address.setPort(actual_port);
    const tables: Tables = .{
        .allocator = allocator,
        .arena = arena,
        .storage = &storage,
        .wal = &wal,
        .db = db,
        .packs = pack_settings != null,
        .pack_bucket = pack_bucket,
        .pack_hour = pack_hour,
        .pack_delete_days = pack_delete_days,
        .port = actual_port,
    };

    // Read once, here: what a change of it later does is said there.
    const processor_one = processor.one();

    // The system's process calls, which the supervisor makes: the
    // starts, the reaps, and the kills of the sidecars the server gave
    // up on.
    var os: supervisor.OS = .{};
    if (sidecar_supervised(opts)) {
        const shm_bus = &server.shm_bus;
        const argv_typescript = server_processes.command_typescript ++ [_][]const u8{
            shm_bus.shm_name[0..shm_bus.shm_name_len],
            sidecar_path.?,
        };
        // The project's Zig actions: a program that reads where the server
        // is from its environment alone.
        var actions_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const actions = try actions_program_path(&actions_buffer);
        const argv_zig = [_][]const u8{ actions orelse "", "serve" };
        const argv: []const []const u8 = if (actions != null) &argv_zig else &argv_typescript;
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
            worker_processes_count(opts, &runs),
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
            .processor_one = processor_one,
        };
        defer state.admin.deinit();
        defer state.trace_close();

        // Before the first child, which would be left running when the
        // trace file cannot be made.
        try trace_from_start(&state, trace_max_bytes);
        // Before the first child: from then on a stop takes them too.
        stop_signals_install();
        if (App.routes_need_sidecar()) {
            state.first_start = .{ .development = opts.development };
            server.accepting = false;
            state.supervision.?.supervisor.failures_hold = !opts.development;
            state.supervision.?.supervisor.development = opts.development;
        }
        // Before the first child: what a handler file prints as it loads
        // is on the same stdout, and the port is its first line.
        emit_port(actual_port);
        try state.supervision.?.start(&server);
        // Until a process of the handlers is ready, or the start ends
        // here, with no table changed.
        if (state.first_start != null) start_wait(&state);
        assert(state.first_start == null);
        tables_open(&state, &tables) catch |err| {
            state.supervision.?.supervisor.shutdown();
            return err;
        };
        server.accepting = true;
        log_startup_opts(opts, &runs, processor_one);
        listening_say(&listening, opts.development);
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
            .processor_one = processor_one,
        };
        defer state.admin.deinit();
        defer state.trace_close();

        try trace_from_start(&state, trace_max_bytes);
        stop_signals_install();
        try tables_open(&state, &tables);
        log_startup_opts(opts, &runs, processor_one);
        listening_say(&listening, opts.development);
        emit_port(actual_port);
        run_loop(&state);
    }
}

/// What `tables_open` is given of a start (`server_run`).
const Tables = struct {
    allocator: std.mem.Allocator,
    arena: std.mem.Allocator,
    storage: *App.Storage,
    wal: *App.Wal,
    db: [:0]const u8,
    /// The application packs files (`pack_settings_read`).
    packs: bool,
    pack_bucket: ?*pack_start.PackFiles,
    /// Null for an application that packs none (`pack_hour_read`).
    pack_hour: ?pack_start.Limits,
    /// Null for one that deletes none (`pack_delete_days_read`).
    pack_delete_days: ?u32,
    port: u16,
};

/// The last step of a start, and the first that changes a table: the
/// migrations the database lacks, each in its transaction; then the
/// server's own statements and tables, and the workers the log left
/// unresolved. Everything that can refuse a start for a reason known
/// before is behind it (`docs/internal/decision-start-order.md`): the
/// server is made, its files are, and where it waits for its handlers
/// one of their processes is ready. A migration that fails rolls back
/// whole, and is the one refusal here that the build could not find.
fn tables_open(state: *RunState, tables: *const Tables) !void {
    const server = state.server;
    const storage = tables.storage;
    const stderr = std.io.getStdErr().writer();
    assert(server.connections_used == 0);
    assert(server.wal.? == tables.wal);
    assert(server.state_machine.storage == storage);
    // While a migration runs nothing reads a stored signal, and a table
    // made again can take minutes: a stop then ends the server at once,
    // as it did before a start had any process (the transaction rolls
    // back; the processes see their socket close, and run no handler).
    // One that came before is carried out here.
    stop_signals_default();
    stop_signal_check(state);
    // On stderr and not in the log output, which `--log=warn` cuts: a
    // migration changes the database once, and is said once.
    const refusal_migrate = storage.migrate(&.{
        .writer = stderr.any(),
        .db_path = tables.db,
        .now_ms = std.time.milliTimestamp(),
    });
    if (refusal_migrate) |refusal| return database_refused(&refusal, tables.db);
    if (!state.development) try site_mark(stderr, storage, tables.db);
    stop_signals_install();
    storage.ready();
    // SQLite made its two beside the database: from here on, whether all
    // three stay what they are is asked once a tick.
    const files_watched = storage.files_watch(
        tables.db,
        try std.mem.concatWithSentinel(tables.arena, u8, &.{ tables.db, "-wal" }, 0),
        try std.mem.concatWithSentinel(tables.arena, u8, &.{ tables.db, "-shm" }, 0),
    );
    files_watched catch {
        files_moved_write(stderr, tables.db) catch {};
        return error.StartRefused;
    };
    assert(tables.wal.migration == 0);
    tables.wal.migration = @intCast(App.schema().migrations.len);
    server.state_machine.revocations_load();
    if (tables.packs) {
        try packs_wire(server, tables);
    }
    // What the log left unresolved, now that its entries are the new
    // tables' and nothing else can run before it is ended.
    if (server.sidecar_bus_wired) Server.Workers.recovered_end(server);
}

/// The ticks of a start before its tables: the server pairs the
/// processes of its handlers and does nothing else
/// (`Processes.start_tick`), until `first_start_check` says that one is
/// ready, or ends the start. `run_loop`'s order, without what a server
/// with no tables cannot do.
fn start_wait(state: *RunState) void {
    assert(state.supervision != null);
    assert(!state.server.accepting);
    while (state.first_start != null) {
        stop_signal_check(state);
        const tick_start = state.time.monotonic();
        Server.Processes.start_tick(state.server);
        server_stop_check(state);
        sidecar_kills_carry_out(state);
        if (state.admin.poll()) |received| admin_command_run(state, received);
        state.supervision.?.tick(state.server, state.server.tick_count);
        first_start_check(state);
        // The IO's callbacks are how a READY is read.
        while (true) {
            const elapsed = state.time.monotonic().duration_since(tick_start);
            if (elapsed.ns >= tick_ns) break;
            state.io.run_once_for_ns(tick_ns - elapsed.ns);
            server_stop_check(state);
            sidecar_kills_carry_out(state);
        }
    }
    assert(!state.server.accepting);
}

/// Where packed files go, and no core dump from here on when the key of a
/// bucket was given. Null for an application that packs none.
fn pack_settings_read(
    stderr: std.fs.File.Writer,
    address: ?[]const u8,
    development: bool,
) !?pack_start.Settings {
    const secret = std.posix.getenv(pack_start.env_secret);
    if (secret != null) pack_start.core_dumps_off();
    return pack_start.settings_read(stderr, &.{
        .used = App.uses_pack(),
        .address = address,
        .key_id = std.posix.getenv(pack_start.env_key_id),
        .secret = secret,
        .development = development,
    });
}

/// How long the bytes of a deleted packed file are kept. Null for an
/// application that deletes none.
fn pack_delete_days_read(stderr: std.fs.File.Writer, days: ?u32, development: bool) !?u32 {
    return pack_start.delete_days_read(stderr, &.{
        .used = App.uses_pack_delete(),
        .days = days,
        .development = development,
    });
}

/// How much may be added in an hour, as the start gave it.
const PackHour = struct { site: ?u64 = null, person: ?u64 = null, strangers: ?u64 = null };

fn pack_hour_of(cli: *const StartArgs) PackHour {
    return .{
        .site = if (cli.@"pack-hour-site") |size| size.bytes() else null,
        .person = if (cli.@"pack-hour-person") |size| size.bytes() else null,
        .strangers = if (cli.@"pack-hour-strangers") |size| size.bytes() else null,
    };
}

/// Null for an application that packs no files.
fn pack_hour_read(
    stderr: std.fs.File.Writer,
    given: PackHour,
    development: bool,
) !?pack_start.Limits {
    return pack_start.hour_limits_read(stderr, &.{
        .used = App.uses_pack(),
        .site = given.site,
        .person = given.person,
        .strangers = given.strangers,
        .development = development,
    });
}

/// Give the server its packed files: in the bucket that the start asked,
/// or in the folder beside the database.
fn packs_wire(
    server: *Server,
    tables: *const Tables,
) !void {
    assert(App.uses_pack()); // `pack_settings_read` gave none.
    const allocator = tables.allocator;
    const bucket = tables.pack_bucket;
    const db = tables.db;
    const limits = tables.pack_hour.?;
    const stderr = std.io.getStdErr().writer();
    var random: [32]u8 = undefined;
    std.crypto.random.bytes(&random);
    const storage = server.state_machine.storage;
    if (storage.packs_create(&random)) |refusal| return database_refused(&refusal, db);
    const key = storage.packs_begin() catch |err| switch (err) {
        error.PackKeyMissing => {
            try start_error.write(stderr, .pack_key_lost, "{s} has lost the key that its " ++
                "packed files are named with\n" ++
                "  = why: rows name files, and with a new key the server would take those " ++
                "names for text, and delete the files\n" ++
                "  = help: put back a backup: kissly restore\n", .{db});
            return error.StartRefused;
        },
    };
    const files = bucket orelse files: {
        const path = try std.mem.concat(allocator, u8, &.{ db, pack_start.folder_suffix });
        defer allocator.free(path);

        break :files try pack_start.PackFiles.folder_open(allocator, stderr, path, &key, limits);
    };
    if (bucket != null) {
        try files.bucket_key(&key, limits);
        log.debug("packed files: in the bucket (--pack)", .{});
    } else {
        server.bounds.uploads = &files.uploads;
        log.debug("packed files: in {s}" ++ pack_start.folder_suffix ++ " (--development)", .{db});
    }
    log.debug("packed files: in an hour {d} MiB may be added, {d} MiB by one person and " ++
        "{d} MiB by those who are not signed in (--pack-hour-site, -person, -strangers)", .{
        limits.site_bytes >> 20,
        limits.person_bytes >> 20,
        limits.strangers_bytes >> 20,
    });
    files.packs.erase.days = tables.pack_delete_days;
    if (tables.pack_delete_days) |days| {
        log.debug("packed files: the bytes of a deleted one are kept {d} day(s) " ++
            "(--pack-delete-days)", .{days});
    }
    files.packs.port = tables.port;
    server.packs = &files.packs;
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

/// `start --trace`: the admin socket's `start_trace` (`kissly trace`)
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
/// started for (`FRAMEWORK_ROLE`, `supervisor.env_role_put`).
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
    // The project's handlers never speak to the store.
    env.remove(pack_start.env_key_id);
    env.remove(pack_start.env_secret);
    try supervisor.env_role_put(&env, role);
    // What its processes say of themselves is a debug server's to log
    // (`debugSay`, shm_client.ts).
    if (log_level_runtime == .debug) try env.put("FRAMEWORK_LOG", "debug");
    return env;
}

/// The program of the project's actions, when they are Zig: built beside
/// this one (`build_actions.zig`), and looked for there, so that a copy of
/// the two works wherever it is put. Null for a project in TypeScript.
fn actions_program_path(buffer: *[std.fs.max_path_bytes]u8) !?[]const u8 {
    if (!build_options.actions_program) return null;
    var folder_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try std.fs.selfExeDirPath(&folder_buffer);
    return try std.fmt.bufPrint(buffer, "{s}/actions", .{folder});
}

/// Whether the server starts the processes that run the project's
/// handlers: always, for a project with a handler that is not compiled
/// into it, but when `--sidecar` says that something else starts them.
fn sidecar_supervised(opts: ServerOptions) bool {
    if (opts.sidecar != null) return false;
    return App.handlers_outside();
}

/// How many worker processes the supervisor starts: `--workers`, or none
/// for a project with no worker, whatever the flag says. A worker
/// process runs one run at a time and no request handler, so a project
/// with workers has at least one (`validate_config_opts`). None either
/// for a start that runs no worker (a trial whose `--run` names none):
/// the server sends no worker's CALL (`Workers.dispatch_pending_workers`),
/// and with no process to take one this is a second wall, and their
/// memory is saved.
fn worker_processes_count(opts: ServerOptions, runs: *const start_runs.Runs) u8 {
    assert(sidecar_supervised(opts));
    assert(opts.workers <= constants.worker_processes_max);
    if (!App.has_workers()) return 0;
    assert(opts.workers >= 1);
    const count: u8 = if (workers_run(runs)) opts.workers else 0;
    // A server that runs no worker has no worker process.
    if (!workers_run(runs)) assert(count == 0);
    if (!runs.trial) assert(count == opts.workers);
    return count;
}

/// Whether this start runs any of the project's workers.
fn workers_run(runs: *const start_runs.Runs) bool {
    var operations = start_runs.Runs.operations();
    while (operations.next()) |operation| {
        if (operation.is_worker() and runs.has(operation)) return true;
    }
    return false;
}

/// `--run`'s names, before anything is opened or made, so that a mistyped
/// one changes nothing and is said whatever the database is. And
/// `--run` with development data that is not there yet: the database a
/// start would make runs everything, so none is made to say so.
fn run_names_check(
    arena: std.mem.Allocator,
    stderr: std.fs.File.Writer,
    run: ?[]const u8,
    data: []const u8,
    development: bool,
) error{StartRefused}!void {
    const text = run orelse return;
    // No refusal here says the database's path.
    const context: start_runs.Context = .{ .data = data, .db = data, .development = development };
    const refusal = start_runs.names_refused(text) orelse refusal: {
        if (!development) return;
        const db = data_folder.database_path(arena, data) catch return;
        std.fs.cwd().access(db, .{}) catch |err| switch (err) {
            // Unless a restore was stopped here, which the start's own
            // checks say.
            error.FileNotFound => {
                const unsettled = data_folder.unsettled_find(arena, data) catch return;
                if (unsettled != null) return;
                break :refusal start_runs.Refusal.on_site;
            },
            else => return,
        };
        return;
    };
    start_runs.refusal_write(stderr, refusal, &context) catch {};
    return error.StartRefused;
}

/// What this start runs, from the database's word about itself and the
/// start's `--run` (`start_runs.zig`); or the start is refused, in words.
/// Its names were checked before anything was opened (`run_names_check`).
fn runs_read(
    stderr: std.fs.File.Writer,
    storage: *App.Storage,
    run: ?[]const u8,
    context: *const start_runs.Context,
) error{StartRefused}!struct { start_runs.Word, start_runs.Runs } {
    if (run) |text| assert(start_runs.names_refused(text) == null);
    const restored = storage_packs.restored_strict(storage) catch {
        const cause = std.mem.span(@import("dte/sqlite.zig").c.sqlite3_errmsg(storage.db));
        start_runs.unread_write(stderr, context.db, cause) catch {};
        return error.StartRefused;
    };
    const word = start_runs.Word.of(restored);
    switch (start_runs.read(run, word)) {
        .runs => |runs| {
            // Pair: only a database that was put back holds any back.
            assert(runs.trial == word.holds());
            if (restored == null) assert(!runs.trial);
            return .{ word, runs };
        },
        .refused => |refusal| {
            start_runs.refusal_write(stderr, refusal, context) catch {};
            return error.StartRefused;
        },
    }
}

/// A trial's start says what it is and what it runs, each line a warning
/// of its log: a site that was put back as a trial by mistake goes quiet,
/// and nothing else says so.
fn runs_say(
    arena: std.mem.Allocator,
    runs: *const start_runs.Runs,
    word: start_runs.Word,
    context: *const start_runs.Context,
) !void {
    var said: std.ArrayListUnmanaged(u8) = .empty;
    try start_runs.said_write(said.writer(arena), runs, word, context);
    var lines = std.mem.tokenizeScalar(u8, said.items, '\n');
    while (lines.next()) |line| log.warn("{s}", .{line});
}

/// The most a trace's file takes when nobody says: some minutes of a busy
/// server, and what a person can still open in a browser. The trace ends
/// there, and its summary says so.
const trace_file_max_default = "50mb";

/// The longest trace asked for: an hour. What it bounds: how long a
/// command left alone goes on, and the server's work for it. A trace of
/// more is one nobody waits for. An excess is refused, before the server is
/// asked.
const trace_seconds_max = 3600;

fn cmd_trace(cli: TraceArgs) void {
    const command = @import("trace_command.zig");
    const stderr = std.io.getStdErr().writer();
    const wanted = trace_wanted(stderr, cli) catch std.process.exit(1);
    const make = switch (wanted) {
        .file => |file| trace_summary(file, .unknown),
        .make => |make| make,
    };
    var path_buffer: [admin.answer_size_max]u8 = undefined;
    const path, const end = trace_capture(make, &path_buffer);
    trace_summary(path, switch (end) {
        .stopped => command.Bound{ .not_reached = make.size_max },
        .limit_reached => command.Bound{ .reached = make.size_max },
        .server_silent => command.Bound.unknown,
    });
}

const TraceMake = struct { port: u16, seconds: u32, size_max: u64 };
const TraceWanted = union(enum) { file: []const u8, make: TraceMake };

/// What a line of `kissly trace` asks for. Refused before the server is
/// asked, everything that is missing at once.
fn trace_wanted(stderr: anytype, cli: TraceArgs) !TraceWanted {
    const example = "`kissly trace --port=3000 --seconds=30`";
    if (cli.file) |file| {
        if (!std.mem.endsWith(u8, file, ".json")) {
            try command_error.write(stderr, .trace_name, "{s} is not a trace: its name ends " ++
                "in .json\n" ++
                "  = help: to make one of a running server: " ++ example ++ "\n", .{file});
            return error.Refused;
        }
        if (cli.port == null and cli.seconds == null and cli.@"file-max" == null) {
            return .{ .file = file };
        }
        try command_error.write(stderr, .trace_or_file, "a trace is made of a running " ++
            "server, or {s}, made before, is read: not both\n" ++
            "  = help: to read it, `kissly trace {s}`\n", .{ file, file });
        return error.Refused;
    }
    if (cli.port == null or cli.seconds == null) {
        try command_error.write(stderr, .trace_incomplete, "trace needs {s}{s}{s}\n" ++
            "  = help: " ++ example ++ ", and Ctrl-C ends it earlier. To read a trace made " ++
            "before, give its file\n", .{
            if (cli.port == null) "--port=<n>, the port of a running server" else "",
            if (cli.port == null and cli.seconds == null) ", and " else "",
            if (cli.seconds == null) "--seconds=<n>, how long to trace" else "",
        });
        return error.Refused;
    }
    const port, const seconds = .{ cli.port.?, cli.seconds.? };
    if (port == 0) {
        try command_error.write(stderr, .argument_value, "--port is the port of a server that " ++
            "runs, " ++
            "and 0 is none\n" ++
            "  = help: the server's first line of its log says its port\n", .{});
        return error.Refused;
    }
    if (seconds == 0 or seconds > trace_seconds_max) {
        try command_error.write(stderr, .argument_value, "--seconds is from 1 to {d}, and {d} " ++
            "is " ++
            "not\n" ++
            "  = help: 30 is enough for most: `--seconds=30`\n", .{
            trace_seconds_max, seconds,
        });
        return error.Refused;
    }
    // The server holds the bound to the same rule (`trace_start`).
    const size = cli.@"file-max" orelse trace_file_max_default;
    const size_max = trace_size_parse("--file-max", size) orelse return error.Refused;
    return .{ .make = .{ .port = port, .seconds = seconds, .size_max = size_max } };
}

/// Print the summary of the trace at `path`, and exit.
fn trace_summary(path: []const u8, bound: @import("trace_command.zig").Bound) noreturn {
    const command = @import("trace_command.zig");
    const exit = command.run(gpa.allocator(), path, &operation_name, bound) catch |err| {
        command_error.write(std.io.getStdErr().writer(), .trace_unread, "{s} cannot be read\n" ++
            "  = cause: {s}\n" ++
            "  = help: name a file that `kissly trace` wrote: it says which as it ends\n", .{
            path, @errorName(err),
        }) catch {};
        std.process.exit(@intFromEnum(command.Exit.refused));
    };
    std.process.exit(@intFromEnum(exit));
}

/// How a trace of a running server ended.
const TraceEnd = enum {
    /// Its time was over, or Ctrl-C, and the server said it stopped.
    stopped,
    /// The server stopped it at its bound.
    limit_reached,
    /// The server is gone, or did not answer: its file holds what it
    /// wrote until then.
    server_silent,
};

/// Have a server write a trace, until its time is over, Ctrl-C or the bound.
/// The file's path, in `path_buffer`, and how it ended. Exits when no
/// trace was begun. All it says is on stderr: the result is the summary.
fn trace_capture(
    make: TraceMake,
    path_buffer: *[admin.answer_size_max]u8,
) struct { []const u8, TraceEnd } {
    const port = make.port;
    assert(port != 0);
    assert(make.size_max >= trace_size_min);
    assert(make.seconds >= 1 and make.seconds <= trace_seconds_max);

    // Connect to admin socket.
    var admin_path_buffer: admin.PathBuffer = undefined;
    const admin_path = admin.path_format(&admin_path_buffer, port);

    const stderr = std.io.getStdErr().writer();
    stderr.print("connecting to server at :{d}...\n", .{port}) catch {};

    // Connect to the admin socket.
    const fd = std.posix.socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0) catch |err| {
        command_error.write(stderr, .server_unreachable, "no socket to reach the server with " ++
            "could be made\n" ++
            "  = cause: {s}\n" ++
            "  = help: the machine has no more open files to give: end what holds them, and ask " ++
            "again\n", .{
            @errorName(err),
        }) catch {};
        std.process.exit(1);
    };
    defer std.posix.close(fd);

    var addr: std.posix.sockaddr.un = .{ .family = std.posix.AF.UNIX, .path = undefined };
    @memset(&addr.path, 0);
    stdx.copy_disjoint(.exact, u8, addr.path[0..admin_path.len], admin_path);
    std.posix.connect(fd, @ptrCast(&addr), @sizeOf(std.posix.sockaddr.un)) catch |err| {
        command_error.write(stderr, .server_unreachable, "no server could be reached on " ++
            "port {d}, so nothing was traced\n" ++
            "  --> {s}\n" ++
            "  = cause: {s}\n" ++
            "  = help: start the server, or give the port it runs on. A server that another " ++
            "user started is traced as that user\n", .{
            port, admin_path, @errorName(err),
        }) catch {};
        std.process.exit(1);
    };

    // Send start_trace command with max bytes.
    var cmd_buf: [admin.command_size_max]u8 = undefined;
    const cmd = std.fmt.bufPrint(&cmd_buf, "start_trace {d}\n", .{
        make.size_max,
    }) catch unreachable;
    _ = std.posix.sendto(fd, cmd, std.posix.MSG.NOSIGNAL, null, 0) catch |err| {
        command_error.write(stderr, .server_ended, "the server on port {d} ended before it was " ++
            "asked to trace\n" ++
            "  = cause: {s}\n" ++
            "  = help: its log says why it ended. Start it, and ask again\n", .{
            port, @errorName(err),
        }) catch {};
        std.process.exit(1);
    };

    // Read response.
    const resp_n = std.posix.recv(fd, path_buffer, 0) catch 0;
    if (resp_n == 0) {
        command_error.write(stderr, .server_ended, "the server on port {d} ended before it " ++
            "began the trace\n" ++
            "  = help: its log says why it ended. Start it, and ask again\n", .{port}) catch {};
        std.process.exit(1);
    }
    const resp = std.mem.trimRight(u8, path_buffer[0..resp_n], "\n");
    stderr.print("{s}\n", .{resp}) catch {};
    const started = "started: ";
    if (!std.mem.startsWith(u8, resp, started)) {
        std.process.exit(1);
    }
    stderr.print("tracing for {d} s. Ctrl-C ends it earlier\n", .{make.seconds}) catch {};
    const end = trace_wait(fd, make.seconds);
    stderr.print("{s}\n", .{switch (end) {
        .stopped => "stopped",
        .limit_reached => "stopped: the trace reached its bound",
        .server_silent => "stopped: the server gave no answer. What follows is of what it had " ++
            "written until then",
    }}) catch {};
    return .{ resp[started.len..], end };
}

/// Wait until the time is over, or for Ctrl-C, then have the server stop
/// the trace; or for the server's word that it reached its bound.
fn trace_wait(fd: std.posix.fd_t, seconds: u32) TraceEnd {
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
    var time_os: TimeOS = .{};
    const time = time_os.time();
    const begun = time.monotonic();
    const wait_ns = @as(u64, seconds) * std.time.ns_per_s;
    while (!handler.stop and time.monotonic().duration_since(begun).ns < wait_ns) {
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
    failures_run(gpa.allocator(), cli) catch |err| switch (err) {
        // Whoever reads it has enough: `kissly failures | head -5`.
        error.BrokenPipe => {},
        else => {
            command_error.write(std.io.getStdErr().writer(), .command_failed, "the failures " ++
                "could not be shown\n" ++
                "  = cause: {s}\n" ++
                "  = help: this is a fault of Kissly, not of your project: report it, with " ++
                "these lines\n", .{@errorName(err)}) catch {};
            std.process.exit(1);
        },
    };
}

/// The operations' names, for a record of this server's registry.
fn operation_name(operation: u16) ?[]const u8 {
    return App.operation_name(App.operation_from_value(operation) orelse return null);
}

/// The names of an action's queries, for the same commands.
fn operation_keys(operation: u16) []const []const u8 {
    if (operation >= App.prefetch_keys().len) return &.{};
    return App.prefetch_keys()[operation];
}

/// Which record `failures` and `replay` read, of what was typed.
const RecordNamed = struct {
    /// The folder of a server's data; null when a file is named.
    data: ?[]const u8,
    /// The record's file.
    path: []const u8,
    reference: ?[]const u8,
    /// The words that named it, to type before a reference: none for the
    /// project's own data.
    again: []const u8,

    /// `--data=<folder> [<file>] [<reference>]`: a word alone is a
    /// reference when it is one, and else a file. With neither a folder
    /// nor a file, the project's own data. Null when refused, said on
    /// `stderr`.
    fn of(
        arena: std.mem.Allocator,
        stderr: anytype,
        data: ?[]const u8,
        first: ?[]const u8,
        second: ?[]const u8,
    ) !?RecordNamed {
        var file = first;
        var reference = second;
        if (first) |word| if (second == null and reference_like(word)) {
            file = null;
            reference = word;
        };
        if (file) |path| {
            if (data) |folder| {
                try command_error.write(stderr, .record_twice, "--data={s} and {s} each " ++
                    "name a record\n" ++
                    "  = help: give one of them\n", .{ folder, path });
                return null;
            }
            const stat = std.fs.cwd().statFile(path) catch null;
            if (stat != null and stat.?.kind == .directory) {
                try command_error.write(stderr, .record_is_folder, "{s} is a folder, and " ++
                    "not a record's file\n" ++
                    "  = help: a server's data is named with --data={s}; with neither, the " ++
                    "project's own is read\n", .{ path, path });
                return null;
            }
            return .{
                .data = null,
                .path = path,
                .reference = reference,
                .again = try std.mem.concat(arena, u8, &.{ path, " " }),
            };
        }
        const folder = data_of(data) orelse return null;
        const db = try data_folder.database_path(arena, folder);
        return .{
            .data = folder,
            .path = try std.mem.concat(arena, u8, &.{ db, failures_suffix }),
            .reference = reference,
            .again = if (data == null)
                ""
            else
                try std.fmt.allocPrint(arena, "--data={s} ", .{folder}),
        };
    }

    fn reference_like(word: []const u8) bool {
        if (word.len < @import("failures_command.zig").prefix_min or word.len > 32) return false;
        return digits_only(word);
    }

    fn digits_only(word: []const u8) bool {
        for (word) |digit| if (!std.ascii.isHex(digit)) return false;
        return true;
    }
};

/// The folder a command works on: the one it was given, or the project's.
/// Null in a folder that is in no project, said on standard error.
fn data_of(given: ?[]const u8) ?[]const u8 {
    if (given) |folder| return folder;
    if (project_settings_read()) |settings| return settings.data();
    command_error.write(std.io.getStdErr().writer(), .data_unnamed, "which data is not " ++
        "said, and this folder is in no project\n" ++
        "  = help: name the folder the server was started on: --data=<folder>. Or go to the " ++
        "project's folder: its own data is in .framework\n", .{}) catch {};
    return null;
}

/// No record was found by the reference that was typed.
fn lookup_refused_write(
    stderr: anytype,
    named: *const RecordNamed,
    prefix: []const u8,
    err: @import("failures_command.zig").LookupError,
) !void {
    switch (err) {
        error.PrefixInvalid => try command_error.write(stderr, .reference_invalid, "`{s}` " ++
            "is no reference\n" ++
            "  = help: " ++ reference_help ++ "\n", .{prefix}),
        error.NotFound => try command_error.write(stderr, .reference_unknown, "{s}: '{s}': " ++
            "no record has this reference\n" ++
            "  = why: only the newest failures are kept, as many as `failures_max` in " ++
            ".framework says\n" ++
            "  = help: `kissly failures{s}{s}` lists them\n", .{
            named.path,
            prefix,
            if (named.again.len == 0) "" else " ",
            std.mem.trimRight(u8, named.again, " "),
        }),
        error.Ambiguous => try command_error.write(stderr, .reference_ambiguous, "{s}: " ++
            "'{s}': more than one record's reference begins so\n" ++
            "  = help: give more digits\n", .{ named.path, prefix }),
    }
}

const reference_help = "a reference is 32 digits, 0 to 9 and a to f, and is given by its first " ++
    "8 or more";

/// The record's file, open to be read. Null when it is not one, and why is
/// said on `stderr`.
fn record_open(stderr: anytype, named: *const RecordNamed) !?std.fs.File {
    const path = named.path;
    const file = std.fs.cwd().openFile(path, .{}) catch |err| {
        const missing = switch (err) {
            error.FileNotFound => true,
            else => false,
        };
        if (!missing) {
            try command_error.write(stderr, .record_unread, "{s} cannot be read\n" ++
                "  = cause: {s}\n" ++
                "  = help: name the folder the server was started on, --data=<folder>, or a " ++
                "record's own file\n", .{ path, @errorName(err) });
        } else if (named.data == null and named.reference == null and
            RecordNamed.digits_only(path))
        {
            try command_error.write(stderr, .reference_invalid, "`{s}` is too short for a " ++
                "reference\n" ++
                "  = help: " ++ reference_help ++ "\n", .{path});
        } else if (named.data == null) {
            try command_error.write(stderr, .record_missing, "{s} is not there\n" ++
                "  = help: name the folder the server was started on, --data=<folder>, or a " ++
                "record's own file\n", .{path});
        } else {
            try command_error.write(stderr, .record_missing, "{s} has no failure record in it\n" ++
                "  --> {s}\n" ++
                "  = why: a server makes one as it starts, unless .framework says `failures_max " ++
                "= 0`\n" ++
                "  = help: name the folder the server was started on, --data=<folder>, or a " ++
                "record's own file\n", .{ named.data.?, path });
        }
        return null;
    };
    errdefer file.close();

    var beginning: [reset_command.sqlite_header.len]u8 = undefined;
    const len = try file.preadAll(&beginning, 0);
    if (!std.mem.eql(u8, beginning[0..len], reset_command.sqlite_header)) return file;
    try command_error.write(stderr, .record_is_database, "{s} is a database, not its " ++
        "failure record\n" ++
        "  = help: name the folder it is in: --data={s}\n", .{
        path, std.fs.path.dirname(path) orelse ".",
    });
    file.close();
    return null;
}

fn failures_run(allocator: std.mem.Allocator, cli: FailuresArgs) !void {
    const command = @import("failures_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    const named = try RecordNamed.of(allocator, stderr, cli.data, cli.file, cli.reference) orelse
        std.process.exit(1);
    const path = named.path;
    const file = try record_open(stderr, &named) orelse std.process.exit(1);
    defer file.close();

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = try failures_slot_count(file, source, stderr, path) orelse
        std.process.exit(1);
    const names = command.Names{
        .registry_checksum = App.registry_checksum(),
        .name_of = &operation_name,
        .keys_of = &operation_keys,
    };
    const prefix = named.reference orelse {
        if (cli.call != null or cli.@"export" != null or cli.export_text != null) {
            try command_error.write(stderr, .reference_missing, "--call, --export and " ++
                "--export-text are of one failure, and none is named\n" ++
                "  = help: give its reference too: `kissly failures` lists them\n", .{});
            std.process.exit(1);
        }
        const count = try command.list(allocator, source, slot_count, names, cli.calls, stdout);
        if (count == 0) try stderr.print("{s}: no records\n", .{path});
        return;
    };
    var header: failure_record.SlotHeader = undefined;
    _ = command.lookup(source, slot_count, prefix, &header) catch |err| {
        try lookup_refused_write(stderr, &named, prefix, err);

        std.process.exit(1);
    };
    try failures_reference_run(allocator, cli, source, slot_count, names, path, header.reference);
}

/// One reference's records: every one in full, copied to a file
/// (`--export`), or one's CALL written as text (`--export-text`).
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
    if (cli.export_text) |export_path| {
        if (cli.@"export" != null) {
            try command_error.write(stderr, .export_twice, "--export and --export-text are not " ++
                "given together\n" ++
                "  = why: the first copies the record, and the second writes a text\n" ++
                "  = help: leave one\n", .{});
            std.process.exit(1);
        }
        const call = cli.call;
        if (!try failures_export_text(allocator, source, slot_count, reference, call, export_path))
            std.process.exit(1);
        return;
    }
    if (cli.@"export") |export_path| {
        const target = try allocator.dupeZ(u8, export_path);
        const count = command.export_records(
            allocator,
            source,
            slot_count,
            reference,
            cli.call,
            target,
        ) catch |err| {
            try switch (err) {
                error.NotFound => command_error.write(stderr, .call_unknown, "{x:0>32} has no " ++
                    "record of CALL {?d}\n" ++
                    "  --> {s}\n" ++
                    "  = help: `kissly failures <reference>`, with no --call, shows all it " ++
                    "has\n", .{ reference, cli.call, path }),
                error.FramesDamaged => command_error.write(stderr, .record_damaged, "{x:0>32} " ++
                    "cannot be copied: a part of its record is damaged\n" ++
                    "  --> {s}\n" ++
                    "  = saved: nothing was written\n" ++
                    "  = why: a running server writes over the oldest records, or the disk " ++
                    "changed it\n" ++
                    "  = help: `kissly failures <reference>` shows what is whole of it\n", .{
                    reference, path,
                }),
                else => export_refused_write(stderr, export_path, err),
            };
            std.process.exit(1);
        };
        try stdout.print("{s}: {d} record{s} of {x:0>32}. Read with: kissly failures " ++
            "{s}; replay with: kissly replay {s}\n", .{
            export_path,
            count,
            if (count == 1) "" else "s",
            reference,
            export_path,
            export_path,
        });
        return;
    }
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
        try command_error.write(stderr, .call_unknown, "{x:0>32} has no record of CALL {?d}\n" ++
            "  --> {s}\n" ++
            "  = help: `kissly failures <reference>`, with no --call, shows all it has\n", .{
            reference, cli.call, path,
        });
        std.process.exit(1);
    }
}

/// Why the file an export is written to could not be made.
fn export_refused_write(stderr: anytype, export_path: []const u8, err: anyerror) !void {
    switch (err) {
        error.PathAlreadyExists => try command_error.write(stderr, .export_exists, "{s} is " ++
            "there already\n" ++
            "  = saved: nothing was written\n" ++
            "  = why: an export never writes over a file\n" ++
            "  = help: give another name, or delete that file first\n", .{export_path}),
        error.FileNotFound => {
            const folder = std.fs.path.dirname(export_path) orelse ".";
            try command_error.write(stderr, .export_folder, "the folder {s} is not there\n" ++
                "  = saved: nothing was written\n" ++
                "  = why: {s} would be in it, and an export makes no folder\n" ++
                "  = help: make it first: `mkdir -p {s}`\n", .{
                folder, std.fs.path.basename(export_path), folder,
            });
        },
        else => try command_error.write(stderr, .export_failed, "{s} could not be written\n" ++
            "  = cause: {s}\n" ++
            "  = help: name a file in a folder that you may write in\n", .{
            export_path, @errorName(err),
        }),
    }
}

/// `failures --export-text=<file>`: one record's CALL, and the answer
/// recorded, written as text (`call_text.zig`) to a new file, to read,
/// edit and run with `kissly replay <file>`. False when refused, said
/// on stderr.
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
    const record = try replay.call_pick(
        arena,
        stderr,
        source,
        slot_count,
        reference,
        call_number,
        replay_project(),
    ) orelse return false;
    // Its CALL failed with no answer: the text says none, and is run and
    // shown.
    const answer: ?call_text.Answer = if (record.answer.len == 0) null else .{
        .handlers = record.header.handlers_fingerprint,
        .bytes = record.answer,
    };
    var diagnostic: call_text.Diagnostic = .{};
    const exported = CallText.export_text(arena, record.call, answer, &diagnostic);
    const text = exported catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            try command_error.write(stderr, .export_failed, "{x:0>32}: what its handlers were " ++
                "given cannot be written as text\n" ++
                "  = saved: nothing was written\n" ++
                "  = cause: {s}\n" ++
                "  = help: `--export=<file>` copies the record as it is, and `kissly replay` " ++
                "plays that\n", .{
                reference, diagnostic.message,
            });
            return false;
        },
    };
    const file = std.fs.cwd().createFile(export_path, .{ .exclusive = true }) catch |err| {
        try export_refused_write(stderr, export_path, err);
        return false;
    };
    defer file.close();

    try file.writeAll(text);
    try stdout.print("{s}: the CALL of {x:0>32} as text{s}. Run it with: kissly replay {s}\n" ++
        "It holds the request's own data, its user's too: take out what is private before " ++
        "you keep it as a test.\n", .{
        export_path,
        reference,
        if (answer == null) ": no answer was recorded" else ", and what it was answered",
        export_path,
    });
    return true;
}

/// What replay knows of this build's project.
fn replay_project() @import("replay_command.zig").Project {
    return .{
        .names = .{
            .registry_checksum = App.registry_checksum(),
            .name_of = &operation_name,
            .keys_of = &operation_keys,
        },
        .native = &operation_native,
    };
}

/// The slots of the file: its header's, or, when the header does not
/// check (a file moved aside for it), as many as its size holds. Null
/// when it holds none, said.
fn failures_slot_count(
    file: std.fs.File,
    source: failure_record.Target,
    stderr: anytype,
    path: []const u8,
) !?u32 {
    if (failure_record.file_header_read(source)) |header| return header.slot_count;
    const size = (try file.stat()).size;
    const slots = if (size <= failure_record.header_size)
        0
    else
        (size - failure_record.header_size) / failure_record.slot_size;
    const slot_count: u32 = @intCast(@min(slots, failure_record.slots_max));
    if (slot_count == 0) {
        try command_error.write(stderr, .record_unknown, "{s} is not a failure record\n" ++
            "  = help: name the folder the server was started on, --data=<folder>, or a " ++
            "record's own file\n", .{path});
        return null;
    }
    try stderr.print("{s}: its header is not this format's: reading the {d} slots its " ++
        "size holds\n", .{ path, slot_count });
    return slot_count;
}

fn cmd_replay(cli: ReplayArgs) void {
    const exit = replay_run(gpa.allocator(), cli) catch |err| {
        command_error.write(std.io.getStdErr().writer(), .command_failed, "the replay could not " ++
            "go on\n" ++
            "  = cause: {s}\n" ++
            "  = help: this is a fault of Kissly, not of your project: report it, with these " ++
            "lines\n", .{@errorName(err)}) catch {};
        std.process.exit(@intFromEnum(@import("replay_command.zig").Exit.refused));
    };
    std.process.exit(@intFromEnum(exit));
}

/// The operation's handler is native Zig: the server calls it with no
/// CALL, so a record of it holds nothing to replay.
fn operation_native(operation: u16) bool {
    return App.operation_is_native(App.operation_from_value(operation) orelse return false);
}

fn replay_run(allocator: std.mem.Allocator, cli: ReplayArgs) !@import("replay_command.zig").Exit {
    const command = @import("failures_command.zig");
    const replay = @import("replay_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    const handlers = cli.handlers orelse {
        try command_error.write(stderr, .handlers_unnamed, "--handlers is not given: the " ++
            "command that runs the project's handlers\n" ++
            "  = help: run `kissly replay` in the project: it gives its own\n", .{});
        return .refused;
    };
    if (try replay_folder_named(allocator, stderr, &cli)) |folder| {
        return replay_folder_run(allocator, folder, handlers);
    }
    const named = try RecordNamed.of(allocator, stderr, cli.data, cli.file, cli.reference) orelse
        return .refused;
    const path = named.path;
    const file = try record_open(stderr, &named) orelse return .refused;
    defer file.close();

    switch (replay_contents(file)) {
        .record => {},
        .record_other => |version| {
            try command_error.write(stderr, .record_format, "{s}: a failure record of format " ++
                "{d}, and this build reads {d}\n" ++
                "  = help: replay it with the Kissly that wrote it, the one its project's " ++
                ".framework named then\n", .{ path, version, failure_record.format_version });
            return .refused;
        },
        .text => {
            if (cli.all or cli.call != null or named.reference != null) {
                try command_error.write(stderr, .text_alone, "{s} is one CALL, as text\n" ++
                    "  = why: it has no reference, and no other CALL beside it\n" ++
                    "  = help: leave out the reference, --call and --all\n", .{path});
                return .refused;
            }
            return replay_text_run(allocator, path, handlers);
        },
        .neither => {
            try command_error.write(stderr, .record_unknown, "{s}: neither a failure record " ++
                "nor a CALL as text\n" ++
                "  = help: `kissly failures` writes both: --export=<file> a record, and " ++
                "--export-text=<file> a text\n", .{path});
            return .refused;
        },
    }

    const source: failure_record.Target = .{ .file = file.handle };
    const slot_count = try failures_slot_count(file, source, stderr, path) orelse
        return .refused;
    const project = replay_project();
    if (cli.all) {
        if (named.reference != null or cli.call != null) {
            try command_error.write(stderr, .all_alone, "--all replays every record, and one of " ++
                "them is named too\n" ++
                "  = help: leave out --all, or the reference and --call\n", .{});
            return .refused;
        }
        const again = named.again;
        return replay.run_all(allocator, stdout, source, slot_count, again, handlers, project);
    }
    const reference = if (named.reference) |prefix| reference: {
        var header: failure_record.SlotHeader = undefined;
        _ = command.lookup(source, slot_count, prefix, &header) catch |err| {
            try lookup_refused_write(stderr, &named, prefix, err);

            return .refused;
        };
        break :reference header.reference;
    } else try replay.sole_reference(source, slot_count, stderr) orelse return .refused;
    const call = cli.call;
    return replay.run(allocator, stdout, source, slot_count, reference, call, handlers, project);
}

/// What a file `replay` is given holds: told by its contents, never by
/// its name.
const ReplayContents = union(enum) {
    record,
    /// A failure record of another version of the format.
    record_other: u32,
    text,
    neither,
};

fn replay_contents(file: std.fs.File) ReplayContents {
    var beginning: [failure_record.header_size]u8 align(@alignOf(failure_record.FileHeader)) =
        undefined;
    const len = file.preadAll(&beginning, 0) catch return .neither;
    if (len == beginning.len) {
        const header: *const failure_record.FileHeader = @ptrCast(&beginning);
        if (header.magic == failure_record.magic) {
            if (header.format_version == failure_record.format_version) return .record;
            return .{ .record_other = header.format_version };
        }
    }
    if (call_text.text_like(beginning[0..len])) return .text;
    // Its first page is damaged, and its slots may be whole: what they
    // hold is read as `failures` reads it.
    const size = (file.stat() catch return .neither).size;
    if (size >= failure_record.header_size + failure_record.slot_size) return .record;
    return .neither;
}

/// The folder of texts `replay` was given, or null when it was given no
/// folder. A server's data is a folder too, and is named another way:
/// `RecordNamed.of` says so.
fn replay_folder_named(
    arena: std.mem.Allocator,
    stderr: anytype,
    cli: *const ReplayArgs,
) !?[]const u8 {
    if (cli.data != null) return null;
    const folder = cli.file orelse return null;
    if (cli.reference == null and RecordNamed.reference_like(folder)) return null;
    const stat = std.fs.cwd().statFile(folder) catch return null;
    if (stat.kind != .directory) return null;
    const db = try data_folder.database_path(arena, folder);
    if (std.fs.cwd().access(db, .{})) |_| return null else |_| {}
    if (cli.reference != null or cli.call != null or cli.all) {
        try command_error.write(stderr, .text_alone, "{s} is a folder: every text in it is run\n" ++
            "  = help: leave out the reference, --call and --all, or name one file of it\n", .{
            folder,
        });
        std.process.exit(@intFromEnum(@import("replay_command.zig").Exit.refused));
    }
    return folder;
}

/// `replay <folder>`: every text in it, in the order of their names, each
/// given to handlers of its own (`replay_command.TextsRun`).
fn replay_folder_run(
    allocator: std.mem.Allocator,
    folder: []const u8,
    handlers: []const u8,
) !@import("replay_command.zig").Exit {
    const replay = @import("replay_command.zig");
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    var names_arena = std.heap.ArenaAllocator.init(allocator);
    defer names_arena.deinit();

    const names = try replay.texts_folder_names(names_arena.allocator(), stderr, folder) orelse
        return .refused;
    var run: replay.TextsRun = .{};
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    for (names) |name| {
        _ = arena_instance.reset(.retain_capacity);
        const arena = arena_instance.allocator();
        const path = try std.fs.path.join(arena, &.{ folder, name });
        const file = std.fs.cwd().openFile(path, .{}) catch |err| {
            try stdout.print("refused: {s}: {}\n", .{ name, err });
            run.refused += 1;
            continue;
        };
        defer file.close();

        const contents = replay_contents(file);
        if (contents != .text and (try file.stat()).size > 0) {
            try stdout.print("left out: {s}: not a CALL as text\n", .{name});
            run.left_out += 1;
            continue;
        }
        var why: []const u8 = "";
        const text = try replay_text_read(arena, path, &why) orelse {
            try stdout.print("refused: {s}: {s}\n", .{ name, why });
            run.refused += 1;
            continue;
        };
        const project_names = replay_project().names;
        if (!try run.text_run(allocator, stdout, name, text, handlers, project_names)) {
            return .refused;
        }
    }
    return run.end(stdout, folder);
}

/// `replay <file>` of a text: the CALL it says, given to the handlers
/// (`replay_command.run_text`).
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

    var why: []const u8 = "";
    const text = try replay_text_read(arena_instance.allocator(), path, &why) orelse {
        try command_error.write(stderr, .text_refused, "{s} is not a CALL the handlers can be " ++
            "given\n" ++
            "  = cause: {s}\n" ++
            "  = help: correct that field. `kissly failures <reference> " ++
            "--export-text=<file>` writes a whole one\n", .{ path, why });
        return .refused;
    };
    try stdout.print("replay {s}\n", .{path});
    return replay.run_text(allocator, stdout, text, handlers, replay_project().names);
}

/// The CALL the text at `path` says, read as outside input and encoded by
/// the server's builders (`call_text.zig`), with the answer it holds.
/// Null when refused, and `why` says why.
fn replay_text_read(
    arena: std.mem.Allocator,
    path: []const u8,
    why: *[]const u8,
) !?@import("replay_command.zig").TextCall {
    // One byte past the most read, so that a text over it is refused by
    // `import_frame`, which names the limit, and not cut short here.
    const text = std.fs.cwd().readFileAlloc(arena, path, call_text.text_size_max + 1) catch |err| {
        why.* = switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileTooBig => std.fmt.comptimePrint("over {d} bytes, the most a CALL's text " ++
                "is (text_size_max)", .{call_text.text_size_max}),
            else => @errorName(err),
        };
        return null;
    };
    const frame = try arena.create([protocol.frame_max]u8);
    var diagnostic: call_text.Diagnostic = .{};
    const imported = CallText.import_frame(arena, text, frame, &diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => why.* = diagnostic.message,
        }
        return null;
    };
    return .{ .call = frame[0..imported.len], .answer = imported.answer };
}

/// `kissly reset`: the project's own data, and no other.
fn cmd_reset() void {
    const stdout = std.io.getStdOut().writer();
    const stderr = std.io.getStdErr().writer();
    const settings = project_settings_read() orelse {
        command_error.write(stderr, .project_missing, "reset deletes a project's " ++
            "development data, and this folder is in no project\n" ++
            "  = help: go to the project's folder, and give it again\n", .{}) catch {};
        std.process.exit(1);
    };
    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
    defer arena.deinit();

    const folder = settings.data();
    reset_command.reset(arena.allocator(), stdout.any(), stderr.any(), folder) catch |err| {
        switch (err) {
            error.Refused => {}, // Said by `reset`.
            else => unexpected_write(stderr, "reset", err),
        }
        std.process.exit(1);
    };
}

// --- Init helpers (each under 70 lines) ---

/// The smallest bound a trace file is given: one event of the largest
/// size the tracer writes. A smaller file could hold no event, and the
/// trace would stop before it began.
const trace_size_min: u64 = Trace.trace_span_size_max;

/// The bound of a trace file, `trace --file-max` and `start --trace-max`
/// alike: a size string (e.g. "50mb", "100kb", "1gb", or bytes) to
/// bytes, at least `trace_size_min`. Null when refused, and
/// why is said on standard error.
fn trace_size_parse(flag: []const u8, raw: []const u8) ?u64 {
    var i: usize = 0;
    while (i < raw.len and raw[i] >= '0' and raw[i] <= '9') : (i += 1) {}
    if (i == 0) {
        size_refused_write(flag, raw, "it does not begin with a number");
        return null;
    }
    const number = std.fmt.parseInt(u64, raw[0..i], 10) catch {
        size_refused_write(flag, raw, "its number is too large");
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
        size_refused_write(flag, raw, "after its number comes kb, mb or gb");
        return null;
    };
    const size = std.math.mul(u64, number, multiplier) catch {
        size_refused_write(flag, raw, "its number is too large");
        return null;
    };
    if (size < trace_size_min) {
        size_refused_write(flag, raw, std.fmt.comptimePrint("a trace's file has at least {d} " ++
            "bytes: one event", .{trace_size_min}));
        return null;
    }
    assert(size >= trace_size_min);
    return size;
}

fn size_refused_write(flag: []const u8, raw: []const u8, why: []const u8) void {
    command_error.write(std.io.getStdErr().writer(), .argument_value, "`{s}` is a size, and " ++
        "`{s}` is not one it takes\n" ++
        "  = why: {s}\n" ++
        "  = help: write it as `{s}=50mb`, 100kb or 1gb\n", .{ flag, raw, why, flag }) catch {};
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

/// The line that says the site answers, at every `--log` level: a
/// deployment waits for it, and with `--log=warn` one waited in vain. So
/// it is no line of the log's. Of a development server it is one: `dev`
/// says where it is reached itself.
fn listening_say(listening: *const start_address.Listening, development: bool) void {
    if (development) return log.info("{}", .{listening.*});
    std.io.getStdErr().writer().print("{}\n", .{listening.*}) catch {};
}

/// What a person looks for in the log of a start is which release it is,
/// where the data is and what is kept of failures (`failure_record.zig`);
/// the rest is ours.
fn log_startup_opts(
    opts: ServerOptions,
    runs: *const start_runs.Runs,
    processor_one: bool,
) void {
    // cp-discipline: from tigerbeetle@5d934474:src/tigerbeetle/main.zig:331-334.
    // Stamps the binary's identity at startup. release_client_min is the
    // minimum compatible adapter package version (Kissly's analog to TB's
    // minimum compatible client SDK). releases_bundled is a Tracked
    // follow-up — wired once the server loads its own multiversion binary
    // on startup (currently multiversion code is present but not invoked
    // by main; logging it requires a `Multiversion.releases_bundled()`
    // call site, which lands with the multiversion-loader phase).
    log.info("{}", .{Version{}});
    log.debug("release_client_min={}", .{constants.config.process.release_client_min});
    log.debug("git_commit={?s}", .{constants.config.process.git_commit});
    log.info("data: {s}", .{opts.data});
    if (failures_max_of(&opts) catch unreachable == 0) {
        log.info("failure record: none (failures_max = 0 in .framework)", .{});
    }
    log.debug("tick_interval={d}ms connections={d}", .{
        tick_ns / std.time.ns_per_ms,
        Server.connections_max,
    });
    if (processor_one) {
        log.info("one processor: the server and its handlers take turns on it", .{});
    }
    log.debug("log: {s} (--log)", .{@tagName(opts.log)});
    // One that is made is said as it begins (`trace_start`).
    if (!opts.trace) log.debug("trace: none (--trace)", .{});
    if (opts.sidecar != null or sidecar_supervised(opts)) {
        // Not "paired": that is when one connects and passes the
        // handshake, which the server logs then.
        var path_buffer: SidecarPathBuffer = undefined;
        log.debug("sidecar: expected on {s}", .{
            opts.sidecar orelse sidecar_path_default(&path_buffer, opts.data),
        });
        if (App.has_workers()) {
            if (sidecar_supervised(opts)) {
                log.debug("worker processes: {d} (--workers), each runs one run at a time", .{
                    worker_processes_count(opts, runs),
                });
            } else {
                log.debug(
                    "worker processes: those that connect with FRAMEWORK_ROLE=worker, at most {d}",
                    .{constants.worker_processes_max},
                );
            }
        }
    }
}

/// The write-ahead log's file is the database's path with this added.
/// SQLite's own files beside a database are `-wal` and `-shm`.
const wal_suffix = @import("dte/wal.zig").file_suffix;

/// The failure record's file, as the log's (`failure_record.zig`).
const failures_suffix = failure_record.file_suffix;

/// The database has no table of the server's: `create` did not make it.
/// Its log would be begun by the start, and its tables made: a new site.
fn not_created_write(w: anytype, db: []const u8) !void {
    try start_error.write(w, .database_not_created, "{s} was not made by `kissly " ++
        "create`\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: it has no tables, and a start on it would be a new, empty site\n" ++
        "  = help: if this is the wrong folder, correct --data. A new site is made in a " ++
        "folder of its own: `kissly create --data=<folder>`\n", .{db});
}

/// Why the server does not start on this database, as the last thing
/// said (`migrations.refusal_write`). The caller returns without
/// changing the file: `Storage.open` keeps the close from moving SQLite's
/// own log into it.
fn database_refused(refusal: *const migrations.Refusal, db: []const u8) error{StartRefused} {
    var buffered = std.io.bufferedWriter(std.io.getStdErr().writer());
    migrations.refusal_write(buffered.writer(), refusal, App.schema(), db) catch {};
    buffered.flush() catch {};
    return error.StartRefused;
}

/// People's data goes into what a start without --development serves: from
/// the first such start on, a development's database is a site's, which
/// `reset` deletes no more (`dte/data_mark.zig`).
fn site_mark(w: anytype, storage: *App.Storage, db: []const u8) error{StartRefused}!void {
    if (storage.mark_read() != .development) return;
    if (storage.mark_write(.site)) |refusal| return database_refused(&refusal, db);
    w.print("{s}: was development data, and is a site's from now on: `kissly reset` does " ++
        "not delete it\n", .{db}) catch {};
}

/// The names led to other files by the time the server had opened them.
fn files_moved_write(w: anytype, db: []const u8) !void {
    try start_error.write(w, .database_moved, "{s}, or a file SQLite keeps beside it, was " ++
        "moved or replaced while the server started on it\n" ++
        "  = help: end what moves it, then start again\n", .{db});
}

fn build_differs(name: []const u8) void {
    start_error.write(std.io.getStdErr().writer(), .build_differs, "{s} is not the file the " ++
        "build read\n" ++
        "  = saved: nothing was changed\n" ++
        "  = why: it is compiled into this server, and the build noted it otherwise: it was " ++
        "changed in between\n" ++
        "  = help: build the project again, `kissly build`, and edit nothing under " ++
        "framework/\n", .{name}) catch {};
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
        error.NotALog => start_error.write(w, .log_not_ours, "{s} is not a log of this server\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the log of {s} is kept there, and another file is in its place\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path, db, folder, db,
        }),
        error.LogVersionUnsupported => start_error.write(w, .log_version, "{s} was written by " ++
            "another version of the server\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: this one reads the format's versions {d} to {d}; the one found is in the " ++
            "warning above\n" ++
            "  = help: the version that wrote it can still start on it\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path,
            App.Wal.entry_format_version_oldest_read,
            App.Wal.entry_format_version,
            folder,
            db,
        }),
        error.EntryKindUnknown => start_error.write(w, .log_entry_unknown, "{s} holds an entry " ++
            "this server does not know\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: a server of another build wrote it: the entry is in the warning above\n" ++
            "  = help: that build can still start on it\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path, folder, db,
        }),
        error.LineageMismatch => start_error.write(w, .log_other_database, "{s} is the log of " ++
            "another database than {s}\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: one of the two files came from somewhere else\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path, db, folder, db,
        }),
        error.DatabaseNotOfThisLog => start_error.write(w, .log_unexpected, "{s} is a log, and " ++
            "{s} has never had one\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: the database is new, or not the one this log was written for\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path, db, folder, db,
        }),
        error.HistoryMismatch => start_error.write(w, .log_other_moment, "{s} and {s} are not " ++
            "of one moment\n" ++
            "  = saved: nothing was changed\n" ++
            "  = why: they began together, and the log holds another entry than the last one " ++
            "the database saved for a worker: one of the two was put back from a copy\n" ++
            "  = help: to go on with every row of the database and a new log, restore the " ++
            "database into its own place: `kissly restore --as=<site|trial> --data={s} {s}` " ++
            "(`site` when this database is the site from now on, `trial` for a copy to look " ++
            "at). It keeps these " ++
            "files, in a folder beside it, and does not run the workers that had not finished\n", .{
            log_path, db, folder, db,
        }),
        error.SetAsideFailed => return start_error.write(w, .log_unsettled, "{s} could not " ++
            "be put in order\n" ++
            "  = why: its last entries go to a file beside it before the server can start, " ++
            "and that file could not be written: the warning above says why. The log still " ++
            "holds them\n" ++
            "  = help: if the disk is full, " ++ migrations.room_help ++ "\n", .{log_path}),
        error.LogIdentityUnreadable => {
            return start_error.write(w, .log_unnamed, "{s} does not say which log is its own\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: its table framework_log, which is the server's, does not hold the row " ++
                "the server wrote\n" ++
                "  = help: {}\n", .{ db, migrations.Restore{ .folder = folder } });
        },
    };
}

/// Where the processes the server starts for the handlers connect: in
/// the data's folder, beside the database (`data_folder.zig` says why,
/// `sidecar_socket_name`). A folder whose name is too long for it was
/// refused before this (`validate_config_opts`).
const SidecarPathBuffer = data_folder.SocketPathBuffer;

fn sidecar_path_default(buffer: *SidecarPathBuffer, data: []const u8) []const u8 {
    assert(data.len > 0);
    return data_folder.sidecar_socket_path(buffer, data).?;
}

fn validate_config_opts(opts: ServerOptions) error{InvalidConfig}!*const [auth.key_length]u8 {
    assert(opts.data.len > 0); // `needs_check`.
    const stderr = std.io.getStdErr().writer();
    if (opts.sidecar) |path| {
        // The kernel's limit on a socket address, less its final zero.
        const path_max = @typeInfo(std.meta.FieldType(std.posix.sockaddr.un, .path)).array.len - 1;
        if (path.len == 0 or path.len > path_max) {
            start_error.write(stderr, .argument_value, "--sidecar is the path of a socket, and " ++
                "this one has {d} bytes\n" ++
                "  --> {s}\n" ++
                "  = why: the system takes 1 to {d}\n" ++
                "  = help: give a shorter one, as /run/shop/handlers.sock\n", .{
                path.len, path, path_max,
            }) catch {};
            return error.InvalidConfig;
        }
    }
    if (sidecar_supervised(opts)) {
        // The socket of the handlers' processes is made in the folder.
        const folder = data_folder.folder_name(opts.data);
        if (folder.len > data_folder.socket_folder_max) {
            start_error.write(stderr, .data_name_long, "--data has {d} bytes, and at most {d} " ++
                "when the server starts the handlers' processes\n" ++
                "  --> {s}/" ++ data_folder.sidecar_socket_name ++ "\n" ++
                "  = saved: nothing was changed\n" ++
                "  = why: they connect to a socket in that folder, and the system takes a " ++
                "socket's path of at most {d} bytes\n" ++
                "  = help: name the folder by a shorter path. One counted from the folder the " ++
                "server is started in is as good: `cd /srv && kissly start --data=shop`\n", .{
                folder.len,
                data_folder.socket_folder_max,
                folder,
                data_folder.socket_path_max,
            }) catch {};
            return error.InvalidConfig;
        }
    }
    if (opts.clock_is_right) |text| if (saves.Day.parse(text) == null) {
        start_error.write(stderr, .argument_value, "--clock-is-right is a day, and `{s}` is " ++
            "none\n" ++
            "  = help: write today's as `--clock-is-right={}`\n", .{
            text, saves.Day.of(std.time.milliTimestamp()),
        }) catch {};
        return error.InvalidConfig;
    };
    if (opts.development and opts.data.len > failure_page.data_path_max) {
        start_error.write(stderr, .data_name_long, "--data has {d} bytes, and with " ++
            "--development at most {d}\n" ++
            "  = why: a failure's page names the folder in its commands\n" ++
            "  = help: name a folder with a shorter path\n", .{
            opts.data.len, failure_page.data_path_max,
        }) catch {};
        return error.InvalidConfig;
    }
    const failures_none = try failures_max_of(&opts) == 0;
    if (failures_none and opts.failures != .failures) {
        start_error.write(stderr, .failures_none, "--failures={s} keeps what an action was " ++
            "given, and .framework keeps no failure\n" ++
            "  --> .framework: `failures_max = 0`\n" ++
            "  = help: take that line out, or leave out --failures\n", .{
            @tagName(opts.failures),
        }) catch {};
        return error.InvalidConfig;
    }
    if (opts.workers > constants.worker_processes_max) {
        start_error.write(stderr, .argument_value, "--workers is at most {d}, and {d} is more\n" ++
            "  = help: `--workers={d}` is the most processes there can be\n", .{
            constants.worker_processes_max, opts.workers, constants.worker_processes_max,
        }) catch {};
        return error.InvalidConfig;
    }
    // A worker runs only in a worker process: with none, every dispatch
    // would wait for good (`docs/internal/lifecycles.md`).
    if (App.has_workers() and sidecar_supervised(opts) and opts.workers == 0) {
        start_error.write(stderr, .argument_value, "--workers=0, and this project has workers\n" ++
            "  = why: with no process for them, none would ever run\n" ++
            "  = help: write --workers=1, up to {d}, or leave it out\n", .{
            constants.worker_processes_max,
        }) catch {};
        return error.InvalidConfig;
    }
    // A trace from the start ends at nothing else, so its bound is given.
    if (opts.trace and opts.trace_max == null) {
        start_error.write(stderr, .trace_unbounded, "--trace needs --trace-max=<size>\n" ++
            "  = why: such a trace ends only with the server, so its file is given a bound\n" ++
            "  = help: write `--trace --trace-max=50mb`\n", .{}) catch {};
        return error.InvalidConfig;
    }
    if (opts.trace_max != null and !opts.trace) {
        start_error.write(stderr, .trace_unbounded, "--trace-max is of --trace, which is not " ++
            "given\n" ++
            "  = help: write both. To trace a server that runs: `kissly trace --port=<n> " ++
            "--seconds=<n>`\n", .{}) catch {};
        return error.InvalidConfig;
    }
    log_level_runtime = switch (opts.log) {
        .warn => .warn,
        .info => .info,
        .debug, .trace => .debug,
    };

    const secret = secrets.read(.SECRET_KEY);
    assert(start_refusal.key_refused(secret, opts.development) == null); // `needs_check`.
    const secret_env = secret orelse blk: {
        assert(opts.development);
        log.info("SECRET_KEY not set — using development default (not safe for production: " ++
            "cookies can be forged, and handlers' random values follow from a failure's " ++
            "reference)", .{});
        break :blk start_refusal.key_development;
    };
    return secret_env[0..auth.key_length];
}

/// The port, as a bare number on a line of its own: the first thing the
/// server writes to stdout, once its port is its own and, if it has a
/// sidecar, the shared memory the sidecar attaches to exists. Whoever
/// started the server (`kissly dev`, the benchmark and integration
/// harnesses) waits for it.
///
/// Whoever connects from then on is answered, with a page: one that comes
/// before the handlers are ready is held until they are
/// (`first_start_check`). When that is, is said by "listening on", and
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
    /// Whether the server and its handlers' process have one processor
    /// between them, as it was when the server started (`processor.zig`).
    processor_one: bool,
    /// With one processor, what each slot was assigned under at the last
    /// look (`looked_on_one_processor`); unused with more.
    assignments_looked: [constants.pipeline_slots_max]u64 =
        [_]u64{0} ** constants.pipeline_slots_max,
    /// Until the handlers' first process is ready; null from then on, and
    /// for a server that has none to wait for.
    first_start: ?FirstStart = null,
    /// From a SIGTERM until the server stops (`stop_check`).
    stop_wait: ?stop_wait.StopWait = null,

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
        self.tracer.options.requests_only = false;
        self.tracer.requests_forget();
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
/// and the admin socket's `start_trace` (`kissly trace`) does on a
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
    assert(!state.tracer.options.requests_only);
    state.tracer.requests_forget();
    state.tracer.options.writer = writer;
    log.info("tracing started: {s}, at most {d} bytes", .{ @as([]const u8, &path), max_bytes });
    return path;
}

/// The admin socket's `requests_trace`: the requests alone, a line each
/// (`Tracer.request_stop`), into a new file at the path named, which
/// `kissly benchmark` reads when its program has ended. Only a server
/// on data to be thrown away takes it: the path is another program's
/// word, and a site's server writes a file only where it was started
/// (`trace_start`). Ended by `stop_trace`, or by the bound.
fn requests_trace_start(
    state: *RunState,
    client: admin.Client,
    max_bytes: u64,
    path: []const u8,
) void {
    assert(max_bytes > 0);
    assert(path.len > 0);
    assert(path[0] == '/');
    if (!state.development) {
        return state.admin.respond(client, "error: not a development server\n");
    }
    if (state.tracer.options.writer != null) {
        return state.admin.respond(client, "error: a trace is being written\n");
    }
    assert(state.trace_file == null);
    assert(state.trace_writer == null);
    state.trace_file = std.fs.createFileAbsolute(path, .{ .exclusive = true }) catch |err| {
        var answer_buffer: [128]u8 = undefined;
        const answer = std.fmt.bufPrint(&answer_buffer, "error: the file was not made: {s}\n", .{
            @errorName(err),
        }) catch unreachable;
        return state.admin.respond(client, answer);
    };
    state.trace_writer = TraceWriter.init(state.trace_file.?, max_bytes);
    state.trace_client = client;
    state.tracer.requests_forget();
    state.tracer.options.requests_only = true;
    state.tracer.options.writer = state.trace_writer.?.any();
    log.info("the requests' times are written: {s}, at most {d} bytes", .{ path, max_bytes });
    state.admin.respond(client, "started\n");
}

/// The admin socket's `answers_counted`: the answers since the server
/// started or was last asked, by action and status, into a new file at
/// the path named, and the counts begin again. Only a server on data to
/// be thrown away takes it, as `requests_trace`: the path is another
/// program's word.
fn answers_counted_write(state: *RunState, client: admin.Client, path: []const u8) void {
    assert(path.len > 0);
    assert(path[0] == '/');
    if (!state.development) {
        return state.admin.respond(client, "error: not a development server\n");
    }
    const methods = Trace.Tracer.answers_methods(App.routes());
    const written = written: {
        const file = std.fs.createFileAbsolute(path, .{ .exclusive = true }) catch |err|
            break :written err;
        defer file.close();

        var buffered = std.io.bufferedWriter(file.writer());
        state.tracer.answers_write(buffered.writer(), &methods) catch |err| break :written err;
        buffered.flush() catch |err| break :written err;
        break :written {};
    };
    written catch |err| {
        var answer_buffer: [128]u8 = undefined;
        const answer = std.fmt.bufPrint(&answer_buffer, "error: the file was not written: {s}\n", .{
            @errorName(err),
        }) catch unreachable;
        return state.admin.respond(client, answer);
    };
    state.tracer.answers_clear();
    state.admin.respond(client, admin.answers_counted_answer ++ "\n");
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
        const tick_start = state.time.monotonic();
        state.server.tick();
        server_stop_check(state);
        // Before the supervisor's tick, which reaps what was killed.
        sidecar_kills_carry_out(state);
        // After the tick, which took the callers the kernel held, and
        // after the database's files were looked at.
        stop_check(state);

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

        // Run IO until the next tick is due. Ticks stay `tick_ns`
        // apart however busy the server is: see `Server.wait_next`.
        while (true) {
            const elapsed = state.time.monotonic().duration_since(tick_start);
            switch (state.server.wait_next(tick_ns, elapsed.ns)) {
                .tick => break,
                .poll => {
                    state.io.run();
                    state.server.poll();
                    if (state.processor_one) looked_on_one_processor(state);
                },
                // The server has let its reads go (`wait_next`).
                .block_ns => |wait_ns| state.io.run_once_for_ns(wait_ns),
            }
            // The IO's callbacks reach the server too (a frame read
            // from a sidecar's socket).
            server_stop_check(state);
            sidecar_kills_carry_out(state);
        }
    }
}

/// After a look for the answers of the handlers' process: when nothing
/// moved since the look before, the processor is given up to it, which
/// cannot answer while the server looks (`processor.zig`). Not when
/// something did: it may have left more to do.
///
/// Moved: a CALL was handed over or its slot taken back. The number a slot
/// is assigned under is never used twice (`shm_layout.Assignments`), so
/// equal numbers are equal slots. What moved for a worker is not seen, and
/// giving up the processor then is right: the worker is who has work.
///
/// Apart from the loop, which with more processors never comes here.
noinline fn looked_on_one_processor(state: *RunState) void {
    @branchHint(.cold);
    assert(state.processor_one);
    const assignments = &state.server.shm_bus.assignments;
    if (std.mem.eql(u64, &state.assignments_looked, assignments)) {
        processor.yield();
    } else {
        state.assignments_looked = assignments.*;
    }
}

/// While the handlers' first process is starting: go on to the tables,
/// and then to the callers the kernel holds, once it is ready, or stop
/// (`first_start.zig`). Once a tick of `start_wait`, after the
/// supervisor's.
fn first_start_check(state: *RunState) void {
    assert(!state.server.accepting);
    const processes = &state.supervision.?.supervisor;
    const elapsed_ms = @as(u64, state.server.tick_count) * constants.tick_ms;
    switch (state.first_start.?.step(switch (sidecars_status(state)) {
        .ready => .ready,
        .failed => .failed,
        .starting => .starting,
    }, elapsed_ms)) {
        .wait => {
            // Once: a tick is one of these milliseconds or none.
            comptime assert(first_start.first_start_said_ms % constants.tick_ms == 0);
            if (elapsed_ms == first_start.first_start_said_ms and !state.development and
                processes.failure_kept == null)
            {
                log.warn("the project's handlers are not ready after {d} s: their process runs, " ++
                    "and has not failed. Code outside a file's functions runs as the file " ++
                    "loads: look there for something it waits for. The server stops when {d} s " ++
                    "have passed", .{
                    first_start.first_start_said_ms / std.time.ms_per_s,
                    first_start.first_start_max_ms / std.time.ms_per_s,
                });
            }
        },
        .accept => {
            processes.failures_hold = false;
            // `server_run` accepts, after the tables.
            state.first_start = null;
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

/// Carry out a command from the admin socket (`dte/admin.zig`),
/// and answer the client that sent it.
fn admin_command_run(state: *RunState, received: admin.Received) void {
    const client = received.client;
    switch (received.command) {
        .start_trace => |max_bytes| runtime_trace_start(state, client, max_bytes),
        .requests_trace => |asked| {
            requests_trace_start(state, client, asked.max_bytes, asked.path.slice());
        },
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
        .answers_counted => |path| answers_counted_write(state, client, path.slice()),
        .references_given => {
            // The server says whether it is one that may: a development
            // server whose key is the published one, and no other.
            if (Server.Failures.references_give(state.server)) {
                log.info("references are taken from the requests (kissly benchmark)", .{});
                state.admin.respond(client, admin.references_given_answer ++ "\n");
            } else {
                state.admin.respond(client, "error: not a development server with the " ++
                    "published key\n");
            }
        },
        .sidecars_restart => sidecars_restart(state, client),
        .sidecars_status => switch (sidecars_status(state)) {
            inline else => |status| state.admin.respond(client, @tagName(status) ++ "\n"),
        },
        .data_kind => {
            const kind: admin.DataKind = if (state.development) .development else .kept;
            switch (kind) {
                inline else => |tag| state.admin.respond(client, @tagName(tag) ++ "\n"),
            }
        },
        .unknown => state.admin.respond(client, "error: unknown command\n"),
    }
}

fn runtime_trace_start(state: *RunState, client: admin.Client, max_bytes: u64) void {
    if (state.tracer.options.writer != null) {
        var refused_buf: [512]u8 = undefined;
        var refused = std.io.fixedBufferStream(&refused_buf);
        command_error.write(refused.writer(), .trace_running, "this server is being traced " ++
            "already\n" ++
            "  = why: one trace at a time, and another `kissly trace`, or `start --trace`, " ++
            "began one\n" ++
            "  = help: end that one, or wait until it ends\n", .{}) catch unreachable;
        state.admin.respond(client, refused.getWritten());
        return;
    }
    // From outside the server: `kissly trace` refuses it first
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
/// (`kissly dev`, after a handler changed): `Supervision.restart`.
/// Refused by a server that started no process (`--sidecar`, or
/// a project in Zig): whoever started its sidecars restarts them.
fn sidecars_restart(state: *RunState, client: admin.Client) void {
    const supervision = if (state.supervision) |*supervision| supervision else {
        state.admin.respond(client, "error: this server started no process for the " ++
            "handlers (--sidecar): whoever started them restarts them\n");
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
        _ = supervision.kills_carry_out(state.server);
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
            "(--development) stops at one",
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
    const database_copy = @import("dte/database_copy.zig");
    const workers = database_copy.Workers.of_pending(arena, server.pending_index) catch
        database_copy.Workers{ .kinds = &.{} };
    // What is written out is the newest the open files hold, not the
    // state the reads were held at.
    server.state_machine.storage.reads_release();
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
/// under `kissly dev` every reload of the server would leave one.
/// A stop writes nothing of its own (`stop_check`): after its sidecars
/// the server dies by the signal that came, as it did with none caught.
/// But first it looks at the database's files, with sidecars or without: whoever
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

/// A stop ends the server at once again, as before `stop_signals_install`.
fn stop_signals_default() void {
    const action = std.posix.Sigaction{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.empty_sigset,
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.TERM, &action, null);
    std.posix.sigaction(std.posix.SIG.INT, &action, null);
}

/// A stop asked of a server that serves, once a tick. SIGINT stops it at
/// once, as ever. SIGTERM first lets it answer the requests it holds
/// (`stop_wait.zig`, `docs/internal/decision-stop.md`): no new caller, no
/// new work, and then, when no connection is left, at its limit or at a
/// second signal, the stop it always had (`stop_now`). Nothing is written
/// for the stop, and a kill during the wait is a crash like any other.
fn stop_check(state: *RunState) void {
    const signal: u6 = @intCast(stop_signal.swap(0, .acq_rel));
    const server = state.server;
    if (state.stop_wait) |*wait| {
        ServerStopWait.tick(server, wait.idle_due(server.tick_count));
        // The ends of the connections let go are told to their clients
        // now, not a tick later: a proxy that has not heard sends its
        // next request to nobody.
        state.io.run();
        const connections = server.connections_used;
        if (wait.step(connections, signal != 0, server.tick_count) == .wait) return;
        if (connections > 0) {
            log.warn("stop: {d} connections were not done after {d} ms, and get no answer", .{
                connections,
                @as(u64, server.tick_count -% wait.began_tick) * constants.tick_ms,
            });
        }
        stop_now(state, std.posix.SIG.TERM);
    }
    if (signal == 0) return;
    if (signal != std.posix.SIG.TERM) stop_now(state, signal);
    // The files first: one whose database was taken away answers nobody.
    server.files_check();
    server_stop_check(state);
    // The callers the kernel holds are taken, and are answered. Who calls
    // from here on is refused at once, and tried again by the proxy until
    // the next server has the port: held in the kernel, a caller would
    // lose the request it had sent when this server ends.
    server.maybe_accept();
    state.stop_wait = ServerStopWait.begin(server);
    std.posix.shutdown(server.listen_fd, .recv) catch {};
    if (server.connections_used == 0) stop_now(state, signal);
    log.info("signal {d}: {d} connections are answered first, for {d} s at most", .{
        signal,
        server.connections_used,
        stop_wait.stop_wait_max_ms / std.time.ms_per_s,
    });
}

/// A stop asked while the server starts (`start_wait`, `tables_open`):
/// at once, whatever the signal. It holds no request yet.
fn stop_signal_check(state: *RunState) void {
    const signal: u6 = @intCast(stop_signal.load(.acquire));
    if (signal == 0) return;
    stop_now(state, signal);
}

fn stop_now(state: *RunState, signal: u6) noreturn {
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
