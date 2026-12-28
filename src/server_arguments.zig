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

const protocol = @import("framework/protocol.zig");
const failure_record = @import("framework/failure_record.zig");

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

pub const StartArgs = struct {
    const usage =
        \\  tiger-web start     --address=<ip> --data=<folder> [options] [-- sidecar-command...]
        \\
    ;
    const about =
        \\  start      Run the server. The command after -- is the sidecar's: the
        \\             server starts it, supervises it and starts it again.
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
        \\                         and SECRET_KEY and --address may be left out.
        \\                         dev passes it: never on a server users reach
        \\    --sidecar=<path>     The Unix socket sidecars connect to, for a
        \\                         sidecar started by something else
        \\    --workers=<n>        Worker processes started with the command
        \\                         after --, 1 to 16 (4); none for a project
        \\                         with no worker
        \\    --clock-is-right=<YYYY-MM-DD>
        \\                         The clock is right and the last save's time,
        \\                         ahead of it, is not: saves go on from the
        \\                         clock's time. Holds on that day (UTC) only
        \\    --failures=<n>       Slots of the failure record, each one
        \\                         failure (256, at most 16384; 0 keeps none)
        \\    --failures-inputs    Keep each failure's CALL and answer, the
        \\                         user's input with them
        \\    --failures-calls     Keep every CALL a sidecar answered, not only
        \\                         failures (implies --failures-inputs)
        \\    --failures-on-page   Show a failure's record on its page. For
        \\                         development: never on a server users reach
        \\    --log-debug          Log debug messages too
        \\    --log-trace          Log each request's timings (needs --log-debug)
        \\    --log-quiet          Log only warnings and errors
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
    log_debug: bool = false,
    log_trace: bool = false,
    /// Only warnings and errors are logged.
    log_quiet: bool = false,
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
    /// The database is there to be thrown away: made when there is none,
    /// in any place. `tiger-web dev` passes it.
    development: bool = false,
    /// Today, in UTC, said by a person who has looked at the clock: the
    /// last save is ahead of it and is what is wrong
    /// (`main.clock_said_right`). A day and not a switch: left in a
    /// deploy's command it says nothing of a clock that is wrong later.
    @"clock-is-right": ?[]const u8 = null,
    /// Slots of the failure record, `tiger_web.db.failures`: each keeps one
    /// failure (`failure_record.zig`). 0 keeps none.
    failures: u32 = failure_record.slots_default,
    /// Keep each failure's CALL and answer, the user's input with
    /// them.
    failures_inputs: bool = false,
    /// Keep every CALL the sidecar answered, with its answer, not only
    /// failures: what replay gives the sidecar again. Implies
    /// `--failures-inputs`. `tiger-web dev` passes it, with
    /// `--failures=4096` (`failure_record.slots_development`).
    failures_calls: bool = false,
    /// Each failure page shows the failure's record under its message:
    /// the operation, stage, cause, what was applied, how long its CALL
    /// took, what the handler threw, and the commands that read and
    /// replay it. For development: `tiger-web dev` passes it, and no
    /// other flag implies it. Without it the page says only what is
    /// known and the reference (`docs/internal/decision-teapot.md`).
    failures_on_page: bool = false,
    /// Worker processes the supervisor starts with the command after
    /// `--`, beside the `sidecar_count` processes that answer requests:
    /// how many workers' runs go at once, since one runs one run at a
    /// time and no request handler. 1 to `worker_processes_max`; none is
    /// started for a project with no worker, whatever this says. Without
    /// `--` the server starts no process, and the worker processes are
    /// whichever connect with `TIGERWEB_ROLE=worker` (`tiger-web dev` starts two).
    workers: u8 = protocol.worker_processes_default,
    /// Extended args after `--` are the sidecar command argv.
    @"--": void,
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
        \\  tiger-web benchmark [options]
        \\
    ;
    const about =
        \\  benchmark  Closed-loop HTTP load test: throughput and latencies. Its requests
        \\             are the framework's own shop's: another project has none
        \\    --port=<n>           The port of the server to load (3000)
        \\    --connections=<n>    Connections held open (128)
        \\    --requests=<n>       Requests sent in all (100000)
        \\    --ops=<mix>          The actions and their weights
        \\                         (create_product:80,list_products:20)
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    port: u16 = 3000,
    connections: u16 = 128,
    requests: u32 = 100_000,
    /// Operation-weight mix, e.g. `create_product:80,list_products:20`.
    /// Weights are relative; PRNG-driven selection per request so
    /// replay under the same seed is deterministic.
    ops: []const u8 = "create_product:80,list_products:20",
};

/// `tiger-web failures`: reads the failure record (`failures_command.zig`).
pub const FailuresArgs = struct {
    const usage =
        \\  tiger-web failures  [--calls] [--call=<n>] [--raw | --export=<file>]
        \\                      <data> [<reference>]
        \\
    ;
    const about =
        \\  failures   The failure record of <data>, the folder a server was started
        \\             on (. for dev's), or a record's own file, one moved aside
        \\             or exported too: every failure, newest first, and with
        \\             --calls every call recorded too (--failures-calls); with a reference (8 to 32
        \\             of its hex digits), its records in full, one per CALL
        \\             (--call=<n>: CALL n's only); --raw writes one record's
        \\             CALL then its answer to stdout (--call=<n> picks it when
        \\             there are several); --export=<file> copies its records to
        \\             a new file of the same format, which failures and replay
        \\             read as given; --export=<file>.json writes one record's
        \\             CALL as text to read and edit (--call=<n> when there are
        \\             several). Only reads: safe beside a running server
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    /// Write the record's CALL and answer, as bytes, to stdout.
    raw: bool = false,
    /// List the call records too, not only failures.
    calls: bool = false,
    /// The record of this CALL of the reference's operation, from 1.
    call: ?u8 = null,
    /// Copy the reference's records (or CALL `call`'s) to a new file of
    /// the record's format, to keep past the ring and replay later; or,
    /// to a name ending `.json`, write one record's CALL as text, to
    /// read, edit and replay (`call_text.zig`).
    @"export": ?[]const u8 = null,
    @"--": void,
    /// The folder the record is in, or the record's own file.
    data: []const u8,
    /// A record's reference, or at least 8 of its first hex digits.
    reference: ?[]const u8 = null,
};

/// `tiger-web replay`: a record's CALLs given to the project's handlers
/// again (`replay_command.zig`).
pub const ReplayArgs = struct {
    const usage =
        \\  tiger-web replay    --handlers=<command> [--call=<n>]
        \\                      <data> [<reference>]
        \\  tiger-web replay    --handlers=<command> --all <data>
        \\  tiger-web replay    --handlers=<command> <file>.json
        \\
    ;
    const about =
        \\  replay     The project's handlers, as they are now, given a record's
        \\             CALLs again (every CALL of the reference, or --call=<n>):
        \\             what they print, then whether they answer as recorded,
        \\             and what differs. Opens no database, applies nothing,
        \\             runs no worker. <data> is as for failures. --handlers is
        \\             the shell command that runs
        \\             them (tiger-web replay gives the TypeScript SDK's). Exit
        \\             0: every answer the recorded one; 1: one differs; 2:
        \\             refused, or the handlers could not answer. --all: every
        \\             record that can be replayed, oldest first, each CALL in
        \\             a process of its own, the handlers' output held back;
        \\             a line for each CALL that differs or is not answered
        \\             in 10 s (its process killed), then the counts
        \\             (replayed, same, different, skipped and why). Exit 2
        \\             also when nothing could be replayed. <file>.json: the
        \\             CALL a text says (failures --export=<file>.json, edited
        \\             or not), checked as outside input, encoded and given to
        \\             the handlers: what they print, then their answer
        \\             decoded. Exit 0: they answered; 1: they refused it (a
        \\             handler threw, or the SDK's limits); 2: the file was
        \\             refused, or the handlers could not answer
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
    @"--": void,
    /// The folder the record is in, a record's own file (one
    /// `failures --export` made), or a CALL as text (a name ending
    /// `.json`, one `failures --export=<file>.json` made).
    path: []const u8,
    /// A record's reference, or at least 8 of its first hex digits. Not
    /// needed for a file that holds one reference's records.
    reference: ?[]const u8 = null,
};

pub const SchemaArgs = struct {
    const usage =
        \\  tiger-web schema    --data=<folder> reset
        \\
    ;
    const about =
        \\  schema     reset: delete the database of --data, every row of it, and
        \\             what its log holds. create makes a new one, and dev its
        \\             own. Its tables are changed by start, from the migrations
        \\             the server was built with
        \\
    ;
    pub const help = "Usage:\n" ++ usage ++ "\n" ++ about;

    data: []const u8,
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
