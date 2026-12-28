//! The commands of a project's server (`main.zig`) and the flags each
//! takes: the structs `stdx.flags` parses the command line into, and
//! the text `--help` prints. In a file of their own so that the
//! reference page of the command line (`reference.zig`, written to
//! docs/guide/reference-cli.md) is made from these definitions and
//! not from a copy of them.
//!
//! Each command holds its own part of the help, printed by itself for
//! `tiger-web <command> --help`, and the whole is those parts.
//!
//! The help is written by hand, as TigerBeetle's is (`stdx/flags.zig`
//! says why). `reference.zig` checks, when it is compiled, that every
//! flag of every command is named in the help and that the help names
//! no flag that does not exist.

const std = @import("std");

const protocol = @import("framework/protocol.zig");

pub const Command = union(enum) {
    create: CreateArgs,
    start: StartArgs,
    trace: TraceArgs,
    schema: SchemaArgs,
    backup: BackupArgs,
    restore: RestoreArgs,
    failures: FailuresArgs,
    replay: ReplayArgs,
    benchmark: BenchmarkArgs,

    pub const help = "Usage:\n" ++
        CreateArgs.usage ++ StartArgs.usage ++ TraceArgs.usage ++ SchemaArgs.usage ++
        BackupArgs.usage ++ RestoreArgs.usage ++ FailuresArgs.usage ++ ReplayArgs.usage ++
        BenchmarkArgs.usage ++ "\n" ++
        CreateArgs.about ++ StartArgs.about ++ TraceArgs.about ++ SchemaArgs.about ++
        BackupArgs.about ++ RestoreArgs.about ++ FailuresArgs.about ++ ReplayArgs.about ++
        BenchmarkArgs.about;
};

pub const CreateArgs = struct {
    const usage =
        \\  tiger-web create    <folder>
        \\
    ;
    const about =
        \\  create     Make a new site's database, once, in <folder>: a folder on a
        \\             disk of this machine, outside the project, as /var/lib/shop.
        \\             The folder is made when the one it is in is there. Never
        \\             in the place of a database
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    @"--": void,
    /// The folder `start` is given as `--data` (`create_command.zig`).
    data: []const u8,
};

/// `start --log`: each level logs what the one before it does too.
pub const LogLevel = enum {
    /// Warnings and errors.
    warn,
    /// What the server does: its start, its processes, its counts.
    info,
    /// Each connection, and what the parts of the server decide.
    debug,
    /// Each request, with how long its parts took.
    trace,
};

/// `start --failures`: each level keeps what the one before it keeps too.
pub const FailuresKept = enum {
    /// A record of each failure: the operation, the stage, the cause.
    failures,
    /// Each failure's CALL and answer, the user's input with them: what
    /// replay gives the handlers again.
    inputs,
    /// Every CALL a sidecar answered, with its answer.
    calls,

    pub fn keeps(kept: FailuresKept, level: FailuresKept) bool {
        return @intFromEnum(kept) >= @intFromEnum(level);
    }
};

pub const StartArgs = struct {
    const usage =
        \\  tiger-web start     --address=<ip> --data=<folder> [options]
        \\
    ;
    const about =
        \\  start      Run the server. It starts the processes that run the
        \\             project's handlers, and starts each again when it ends.
        \\             Without --development the server needs a key of 32 bytes
        \\             in SECRET_KEY: openssl rand -hex 16 makes one
        \\    --address=<ip>       The address to listen on. Always given, but with
        \\                         --development, whose own is 127.0.0.1.
        \\                         127.0.0.1: this machine only, for a proxy on
        \\                         it (recommended). 0.0.0.0: every address, in a
        \\                         container. Or one address of the machine
        \\    --port=<n>           The port to listen on (3000)
        \\    --data=<folder>      The folder the site's data is in, made once with
        \\                         create. Always given: a start makes no
        \\                         database
        \\    --development        The data is there to be thrown away: a database
        \\                         is made when there is none, in any folder,
        \\                         a failure's page shows its record, and
        \\                         SECRET_KEY and --address may be left out.
        \\                         dev passes it: never on a server users reach
        \\    --pack=<address>     The bucket that the files people add are kept
        \\                         in, as https://<endpoint>/<bucket>, for an
        \\                         application that packs any. Its key is in
        \\                         the environment: PACK_KEY_ID, PACK_SECRET
        \\    --sidecar=<path>     The processes that run the handlers are
        \\                         started by something else, and connect to
        \\                         this Unix socket
        \\    --workers=<n>        Processes that each run one worker at a time,
        \\                         1 to 16 (6); none for a project with no
        \\                         worker. Of one worker at most 16 runs go
        \\                         on or wait
        \\    --clock-is-right=<YYYY-MM-DD>
        \\                         The clock is right and the last save's time,
        \\                         ahead of it, is not: saves go on from the
        \\                         clock's time. Holds on that day (UTC) only
        \\    --failures=<what>    What is kept of what fails: failures (that it
        \\                         failed, and why), inputs (also the call the
        \\                         action got and its answer, the user's input
        \\                         with them) or calls (also every call that did
        \\                         not fail) (failures). How many are kept is
        \\                         failures_max in .tigerweb
        \\    --log=<level>        What is logged: warn (warnings and errors), info
        \\                         (also what the server does), debug (also each
        \\                         connection) or trace (also how long each
        \\                         request took) (info)
        \\    --trace              Trace from the start until the bound, to a
        \\                         file named as the trace command's is (below)
        \\    --trace-max=<size>   The trace file's bound, needed with --trace
        \\                         and only with it, as the trace command's --max
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// Optional here so that a start without one says what it is for
    /// (`start_address.zig`).
    address: ?[]const u8 = null,
    port: u16 = 3000,
    log: LogLevel = .info,
    /// Trace from the start: what `tiger-web trace` asks of a running
    /// server, done before the first tick (`main.trace_start`).
    trace: bool = false,
    /// The bound of `--trace`'s file, as `trace --max` is: given with
    /// `--trace` and only with it.
    @"trace-max": ?[]const u8 = null,
    sidecar: ?[]const u8 = null,
    /// The folder of the site's data (`data_folder.zig`). Optional here so
    /// that a start without one says what it is for (`main.data_missing`).
    data: ?[]const u8 = null,
    /// The data is there to be thrown away: the database is made when
    /// there is none, in any place, and each failure page shows the
    /// failure's record under its message: the operation, stage, cause,
    /// what was applied, how long its CALL took, what the handler threw,
    /// and the commands that read and replay it. `tiger-web dev` passes
    /// it. Without it a page says only what is known and the reference
    /// (`docs/internal/decision-teapot.md`).
    development: bool = false,
    /// The bucket that packed files are kept in (`pack_start.zig`).
    pack: ?[]const u8 = null,
    /// Today, in UTC, said by a person who has looked at the clock: the
    /// last save is ahead of it and is what is wrong
    /// (`main.clock_said_right`). A day and not a switch: left in a
    /// deploy's command it says nothing of a clock that is wrong later.
    @"clock-is-right": ?[]const u8 = null,
    /// What the failure record, `tiger_web.db.failures`, keeps
    /// (`failure_record.zig`); `tiger-web dev` passes `calls`. How many
    /// records it holds is `failures_max` in `.tigerweb`
    /// (`project_settings.zig`).
    failures: FailuresKept = .failures,
    /// Worker processes the supervisor starts, beside the `sidecar_count`
    /// processes that answer requests: how many workers' runs go at once,
    /// since one runs one run at a time and no request handler. 1 to
    /// `worker_processes_max`; none is started for a project with no
    /// worker, whatever this says. With `--sidecar` the server starts no
    /// process, and the worker processes are whichever connect with
    /// `TIGERWEB_ROLE=worker` (`tiger-web dev` has two started).
    workers: u8 = protocol.worker_processes_default,
};

pub const TraceArgs = struct {
    const usage =
        \\  tiger-web trace     --max=<size> :<port>
        \\  tiger-web trace     <file>.json
        \\
    ;
    const about =
        \\  trace      Attach to a running server, capture a Chrome Tracing file
        \\             of at most --max=<size> (50mb, 1gb; at least 1kb): the
        \\             server writes trace-YYYY-MM-DD-HHMMSS.json, the time it
        \\             began, in its working directory, never over another,
        \\             and stops at the bound. When it has stopped, and for
        \\             <file>.json, a trace made before: where the time went,
        \\             as text on stdout. Each kind of span (the stage and the
        \\             action) with its count, total, median, p99 and longest,
        \\             the slowest single spans, and whether the trace reached
        \\             its bound. Exit 0: read; 1: refused, or not a trace
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// The bound of a trace to make: given with a port and only with it.
    max: ?[]const u8 = null,
    /// Positional args follow @"--" sentinel.
    @"--": void,
    /// Positional: ":port" (e.g. ":3000"), or a trace made before, a name
    /// ending `.json`, to print the summary of (`trace_command.zig`).
    target: []const u8,
};

/// Closed-loop HTTP load test. Drives N persistent TCP connections
/// against a running server, issues `--requests` total operations
/// across them according to `--ops` weights, and prints per-metric
/// throughput + latency percentiles.
///
/// Output shape matches TB's `get_measurement` parser
/// (`docs/internal/decision-benchmark-tracking.md` DR-2):
///   `label = value unit`. Fed into `scripts/devhub.zig` when invoked
/// from CI on main.
///
/// **No warmup.** The initial `--warmup-seconds` flag was stripped
/// after Phase D.5 measured zero p50 delta on a cold DB (plan
/// speculated ≥20% reduction; actual 0%). Our system hits steady
/// state within the first few requests — SQLite prepared-statement
/// cache and TCP handshake complete too fast for warmup to shift the
/// histogram. Per TIGER_STYLE "don't design for hypothetical future
/// requirements": if a future workload reveals the need, add it back
/// then with observed data.
pub const BenchmarkArgs = struct {
    const usage =
        \\  tiger-web benchmark --ops=<mix> [options]
        \\
    ;
    const about =
        \\  benchmark  Closed-loop HTTP load test: throughput and latencies. Its requests
        \\             are the framework's own shop's: another project has none.
        \\             It writes, so it loads only a server started with
        \\             --development, whose data is there to be thrown away:
        \\             start --development --data=<a new folder>
        \\    --ops=<mix>          The actions and their weights, as
        \\                         create_product:80,list_products:20
        \\    --port=<n>           The port of the server to load (3000)
        \\    --connections=<n>    Connections held open (128)
        \\    --requests=<n>       Requests sent in all (100000)
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    port: u16 = 3000,
    connections: u16 = 128,
    requests: u32 = 100_000,
    /// Operation-weight mix, e.g. `create_product:80,list_products:20`.
    /// Weights are relative; PRNG-driven selection per request so
    /// replay under the same seed is deterministic. Always given: a mix
    /// that writes is not begun by a command that did not say so.
    ops: []const u8,
};

/// `tiger-web failures`: reads the failure record (`failures_command.zig`).
pub const FailuresArgs = struct {
    const usage =
        \\  tiger-web failures  [--calls] [--call=<n>]
        \\                      [--export=<file> | --export-text=<file>]
        \\                      [--data=<folder>] [<file>] [<reference>]
        \\
    ;
    const about =
        \\  failures   The failure record of the project's data (data in .tigerweb),
        \\             or of --data=<folder>, the folder a server was started
        \\             on, or a record's own file, one moved aside or exported:
        \\             every failure, newest first, and with --calls every call
        \\             recorded too (start --failures=calls); with a reference
        \\             (8 to 32 of its hex digits; a file of such a name is
        \\             given as ./<file>), its records in full, one per CALL
        \\             (--call=<n>: CALL n's only); --export=<file> copies them
        \\             to a new file of the same format, which failures and
        \\             replay read as given; --export-text=<file> writes one
        \\             record's CALL and its answer as text, to read, edit and
        \\             keep as a test (--call=<n> when there are several): it
        \\             holds the request's data. Only reads: safe beside a
        \\             running server
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// List the call records too, not only failures.
    calls: bool = false,
    /// The record of this CALL of the reference's operation, from 1.
    call: ?u8 = null,
    /// Copy the reference's records (or CALL `call`'s) to a new file of
    /// the record's format, to keep past the ring and replay later.
    @"export": ?[]const u8 = null,
    /// Write one record's CALL, and the answer recorded, as text to a new
    /// file, to read, edit and replay (`call_text.zig`).
    export_text: ?[]const u8 = null,
    /// The folder the record is in, when it is not the project's own.
    data: ?[]const u8 = null,
    @"--": void,
    /// A record's own file, or the reference when it comes alone
    /// (`record_command.zig`).
    file: ?[]const u8 = null,
    /// A record's reference, or at least 8 of its first hex digits.
    reference: ?[]const u8 = null,
};

/// `tiger-web replay`: a record's CALLs given to the project's handlers
/// again (`replay_command.zig`).
pub const ReplayArgs = struct {
    const usage =
        \\  tiger-web replay    --handlers=<command> [--call=<n>]
        \\                      [--data=<folder>] [<file>] [<reference>]
        \\  tiger-web replay    --handlers=<command> --all [--data=<folder>] [<file>]
        \\  tiger-web replay    --handlers=<command> <text or folder of texts>
        \\
    ;
    const about =
        \\  replay     The project's handlers, as last built, given a record's
        \\             CALLs again (every CALL of the reference, or --call=<n>):
        \\             what they print, then whether they answer as recorded,
        \\             and what differs. Opens no database, applies nothing,
        \\             runs no worker. Which record is as for failures.
        \\             --handlers is the shell command that runs them
        \\             (tiger-web replay gives the TypeScript SDK's). Exit
        \\             0: every answer the recorded one; 1: one differs; 2:
        \\             refused, or the handlers could not answer. --all: every
        \\             record that can be replayed, oldest first, each CALL in
        \\             a process of its own, the handlers' output held back;
        \\             a line for each CALL that differs or is not answered
        \\             in 10 s (its process killed), then the counts
        \\             (replayed, same, different, skipped and why). Exit 2
        \\             also when nothing could be replayed. A text (failures
        \\             --export-text=<file>, edited or not) is told from a
        \\             record by what is in it, and is run the same way: its
        \\             answer compared, the same exits. One whose `answer` was
        \\             taken out is run and its answer shown; exit 0: they
        \\             answered; 1: they refused it (a handler threw, or the
        \\             SDK's limits). A folder: every text in it, in the order
        \\             of their names, each in a process of its own; a line for
        \\             each, then the counts; exit 1 if any differs
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// The shell command that runs the project's handlers for replay,
    /// from the project's directory. The CLI gives the TypeScript SDK's.
    handlers: ?[]const u8 = null,
    /// Replay only this CALL of the reference's operation, from 1.
    call: ?u8 = null,
    /// Replay every record that can be replayed, each CALL in a process
    /// of its own (`replay_command.run_all`): the determinism check of a
    /// whole session or test run.
    all: bool = false,
    /// The folder the record is in, when it is not the project's own.
    data: ?[]const u8 = null,
    @"--": void,
    /// A record's own file (one `failures --export` made), a CALL as text
    /// (`failures --export-text`), a folder of texts, or the reference
    /// when it comes alone.
    file: ?[]const u8 = null,
    /// A record's reference, or at least 8 of its first hex digits. Not
    /// needed for a file that holds one reference's records.
    reference: ?[]const u8 = null,
};

pub const SchemaArgs = struct {
    const usage =
        \\  tiger-web schema    [--data=<folder>] reset
        \\
    ;
    const about =
        \\  schema     reset: delete the database of the project's data (data in
        \\             .tigerweb), or of --data, every row of it, and what its
        \\             log holds. create makes a new one, and dev its own. Its
        \\             tables are changed by start, from the migrations the
        \\             server was built with
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// The folder, when it is not the project's own.
    data: ?[]const u8 = null,
    /// Positional: what to do, `reset`.
    @"--": void,
    action: []const u8,
};

/// `tiger-web backup`: the database in one new file (`backup_command.zig`).
pub const BackupArgs = struct {
    const usage =
        \\  tiger-web backup    --data=<folder> <file>
        \\
    ;
    const about =
        \\  backup     Write the database of --data, as it is at one moment, to
        \\             <file>: while the server runs or not. The copy is read
        \\             through before it has its name, is its owner's alone to
        \\             read, and never goes over a file that is there
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    data: []const u8,
    @"--": void,
    /// The file to make.
    file: []const u8,
};

/// `tiger-web restore`: a copy put in the database's place
/// (`restore_command.zig`).
pub const RestoreArgs = struct {
    const usage =
        \\  tiger-web restore   --data=<folder> <file>
        \\
    ;
    const about =
        \\  restore    Put <file>, a backup, in the place of the database of --data,
        \\             with the server stopped. What is there is moved aside
        \\             together, into a folder beside it, and nothing is deleted.
        \\             Stopped half way, a start refuses, and the same command
        \\             ends it. Workers that had not finished in the backup are
        \\             said, by name, and not run
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    data: []const u8,
    @"--": void,
    /// The file to put in place.
    file: []const u8,
};

test "failures kept: each level keeps what the one before it keeps too" {
    const levels = std.enums.values(FailuresKept);
    try std.testing.expectEqualSlices(FailuresKept, &.{ .failures, .inputs, .calls }, levels);
    for (levels, 0..) |kept, place| {
        for (levels, 0..) |level, other| {
            try std.testing.expectEqual(other <= place, kept.keeps(level));
        }
    }
}
