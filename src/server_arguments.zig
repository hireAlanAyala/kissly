//! The commands of a project's server (`main.zig`) and the flags each
//! takes: the structs `stdx.flags` parses the command line into, and
//! the text `--help` prints. In a file of their own so that the
//! reference page of the command line (`reference.zig`, written to
//! docs/guide/reference-cli.md) is made from these definitions and
//! not from a copy of them.
//!
//! Each command holds its own help, printed for `kissly <command>
//! --help`; the program's, which lists them, is made of `commands.zig`.
//! Every one is in this order, a part left out when there is nothing to
//! say: the command and what it does, in a line; `Usage`; an example that
//! can be pasted as it stands; what is always given; options, the default
//! at the end in brackets; what the exit codes mean; the guide's page. An
//! option has two lines or three: its reasons are in the guide, and in the
//! refusal of a line it was left out of.
//!
//! The help is written by hand, as TigerBeetle's is (`stdx/flags.zig`
//! says why). `reference.zig` checks that every flag of a command is named
//! in its help, that the help names no flag that does not exist, and that
//! its example is one the command takes.

const std = @import("std");
const stdx = @import("stdx");

const commands = @import("commands.zig");
const protocol = @import("dte/protocol.zig");

pub const Command = union(enum) {
    create: CreateArgs,
    start: StartArgs,
    trace: TraceArgs,
    reset: ResetArgs,
    backup: BackupArgs,
    restore: RestoreArgs,
    failures: FailuresArgs,
    replay: ReplayArgs,

    /// What there is to type on the machine a site runs on.
    pub const help = commands.main_help(std.meta.fieldNames(Command));
};

/// What `kissly dev` gives the server it built, alone, before it ends the one
/// that serves: whether this one would refuse its project's tables as it
/// starts. It says why and ends with 1, or ends with 0, and starts nothing.
/// No command, and in no help: `dev` types it, and no person has a use for it.
pub const tables_check = "--tables-check";

pub const CreateArgs = struct {
    pub const help =
        \\kissly create: make a site's data, once
        \\
        \\Usage:
        \\  kissly create --data=<folder>
        \\
        \\Example, on the machine the site runs on:
        \\  kissly create --data=/var/lib/shop
        \\
        \\Always given:
        \\  --data=<folder>     The folder to make: on a disk of this machine, and
        \\                      outside the project. The folder it is in is there
        \\
        \\It never writes in the place of a database that is there.
        \\
        \\Exit 0: made. 1: refused, and nothing was changed.
        \\Guide: framework/guide/on-the-internet.md
        \\
    ;

    /// The folder `start` is given as `--data` (`create_command.zig`).
    data: []const u8,
};

/// `start --log`: each level logs what the one before it does too.
pub const LogLevel = enum {
    /// Warnings and errors.
    warn,
    /// Where the data is, what is kept of failures, a process started
    /// again, its counts.
    info,
    /// Each connection, and what the parts of the server do and decide,
    /// from its start on.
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
    pub const help =
        \\kissly start: run the server on a site's data
        \\
        \\Usage:
        \\  kissly start --data=<folder> --address=<ip> [options]
        \\
        \\Example, for a site made with `kissly create --data=/var/lib/shop`:
        \\  kissly start --data=/var/lib/shop --address=127.0.0.1 --port=3000
        \\
        \\Always given:
        \\  --data=<folder>     The site's data, made once by `kissly create`
        \\  --address=<ip>      Where it listens. Recommended: 127.0.0.1, behind a proxy
        \\                      on this machine. In a container: 0.0.0.0
        \\  SECRET_KEY          In the environment: 32 bytes, kept for the site's life.
        \\                      `openssl rand -hex 16` makes one
        \\
        \\Options:
        \\  --port=<n>          The port (3000)
        \\  --log=<level>       What is logged: warn, info, debug or trace (info)
        \\  --failures=<what>   What is kept of a failure: failures, inputs, or calls,
        \\                      which keeps what did not fail too (failures)
        \\  --workers=<n>       Processes that run workers, 1 to 16 (6)
        \\  --development       For data to be thrown away: needs no key and no address,
        \\                      and shows failures on the page. Never where people reach
        \\  --pack=<address>    The bucket for people's files, if the project keeps any:
        \\                      https://<endpoint>/<bucket>
        \\  --pack-hour-site=<size> --pack-hour-person=<size> --pack-hour-strangers=<size>
        \\                      How much may be added in an hour: by everyone, by one
        \\                      person, by all who are not signed in. Always given, all
        \\                      three, if the project keeps files
        \\  --pack-delete-days=<n>  How many days a deleted file's bytes are kept, always
        \\                      given if the project deletes any: at least the age of the
        \\                      oldest backup you would put back
        \\  --run=<names>       For a trial (`restore --as=trial`) alone: the crons and
        \\                      workers it runs, with commas. Without it, none
        \\  Seldom: --trace --trace-max=<size>, --sidecar=<path>,
        \\          --clock-is-right=<YYYY-MM-DD> (framework/guide/build-dev-deploy.md)
        \\
        \\Exit: it runs until it is stopped. 1: refused, and nothing was changed.
        \\Every missing thing is said at once.
        \\Guide: framework/guide/on-the-internet.md
        \\
    ;

    /// Optional here so that a start without one says what it is for
    /// (`start_address.zig`).
    address: ?[]const u8 = null,
    port: u16 = 3000,
    log: LogLevel = .info,
    /// Trace from the start: what `kissly trace` asks of a running
    /// server, done before the first tick (`main.trace_start`).
    trace: bool = false,
    /// The bound of `--trace`'s file, as `trace --file-max` is: given with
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
    /// and the commands that read and replay it. `kissly dev` passes
    /// it. Without it a page says only what is known and the reference
    /// (`docs/internal/decision-teapot.md`).
    development: bool = false,
    /// The bucket that packed files are kept in (`pack_start.zig`).
    pack: ?[]const u8 = null,
    /// How long the bytes of a deleted packed file are kept
    /// (`pack_start.delete_days_read`).
    @"pack-delete-days": ?u32 = null,
    /// How much may be added in an hour (`pack_start.hour_limits_read`).
    @"pack-hour-site": ?stdx.ByteSize = null,
    @"pack-hour-person": ?stdx.ByteSize = null,
    @"pack-hour-strangers": ?stdx.ByteSize = null,
    /// Today, in UTC, said by a person who has looked at the clock: the
    /// last save is ahead of it and is what is wrong
    /// (`main.clock_said_right`). A day and not a switch: left in a
    /// deploy's command it says nothing of a clock that is wrong later.
    @"clock-is-right": ?[]const u8 = null,
    /// The crons and workers this start runs, of a database that was put
    /// back as a trial, which runs none (`start_runs.zig`): names with
    /// commas between. Refused on any other database.
    run: ?[]const u8 = null,
    /// What the failure record, `site.db.failures`, keeps
    /// (`failure_record.zig`); `kissly dev` passes `calls`. How many
    /// records it holds is `failures_max` in `.framework`
    /// (`project_settings.zig`).
    failures: FailuresKept = .failures,
    /// Worker processes the supervisor starts, beside the `sidecar_count`
    /// processes that answer requests: how many workers' runs go at once,
    /// since one runs one run at a time and no request handler. 1 to
    /// `worker_processes_max`; none is started for a project with no
    /// worker, whatever this says. With `--sidecar` the server starts no
    /// process, and the worker processes are whichever connect with
    /// `FRAMEWORK_ROLE=worker` (`kissly dev` has two started).
    workers: u8 = protocol.worker_processes_default,
};

pub const TraceArgs = struct {
    pub const help =
        \\kissly trace: say where a running server's time goes
        \\
        \\Usage:
        \\  kissly trace --port=<n> --seconds=<n> [--file-max=<size>]
        \\  kissly trace <file>.json
        \\
        \\Example, with a server on port 3000 (ask it for the slow page meanwhile):
        \\  kissly trace --port=3000 --seconds=30
        \\
        \\Always given:
        \\  --port=<n>          The port of the running server
        \\  --seconds=<n>       How long to trace, 1 to 3600. Ctrl-C ends it earlier
        \\
        \\Options:
        \\  --file-max=<size>   The most the trace's file may take, as 100kb or 1gb: the
        \\                      trace ends when it is full (50mb)
        \\  <file>.json         A trace made before, to say it again of
        \\
        \\The file is made in the server's folder, trace-<time>.json. What is printed:
        \\each stage of each action, with its count, total, median, p99 and longest, then
        \\the slowest single ones.
        \\
        \\Exit 0: said. 1: refused, or the file is no trace.
        \\Guide: framework/guide/build-dev-deploy.md, "Profiling actions"
        \\
    ;

    /// The three of a trace to make. Optional here, so that a line without
    /// one says what it is for (`main.trace_wanted`).
    port: ?u16 = null,
    seconds: ?u32 = null,
    /// The bound of the file (`main.trace_file_max_default`).
    @"file-max": ?[]const u8 = null,
    @"--": void,
    /// A trace made before, a name ending `.json`, to print the summary of
    /// (`trace_command.zig`).
    file: ?[]const u8 = null,
};

/// `kissly failures`: reads the failure record (`failures_command.zig`).
pub const FailuresArgs = struct {
    pub const help =
        \\kissly failures: list what failed, or show one by its reference
        \\
        \\Usage:
        \\  kissly failures [options] [<file>] [<reference>]
        \\
        \\Example, in the project:
        \\  kissly failures
        \\
        \\Options:
        \\  <reference>         The one a failure's page and log line give, or its first
        \\                      8 digits or more: that one, in full
        \\  --data=<folder>     A site's data (the project's own)
        \\  <file>              A record's own file, as --export makes
        \\  --calls             List the requests that did not fail too, when they are
        \\                      kept: under dev, and with start --failures=calls
        \\  --call=<n>          Of the reference, only its call <n>, from 1
        \\  --export-text=<file>  Write one call and its answer as text, to read, edit
        \\                      and give to replay. It holds what the person sent
        \\  --export=<file>     Copy the reference's records to a file, to keep
        \\
        \\It only reads: beside a running server too.
        \\
        \\Exit 0: said, and none is an answer. 1: refused, and why is said.
        \\Guide: framework/guide/failures.md
        \\
    ;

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

/// `kissly replay`: a record's CALLs given to the project's handlers
/// again (`replay_command.zig`).
pub const ReplayArgs = struct {
    pub const help =
        \\kissly replay: run a failed request again, on the code as it is now
        \\
        \\Usage:
        \\  kissly replay [options] [<file>] [<reference>]
        \\  kissly replay --all [--data=<folder>]
        \\
        \\Example, with a reference that `kissly failures` gave:
        \\  kissly replay 3f9a0c51
        \\
        \\It says whether your actions answer as they did, and what differs. It changes
        \\no data: no database is opened and no worker is run.
        \\
        \\Options:
        \\  <reference>         The failure's, or its first 8 digits or more
        \\  --data=<folder>     A site's data (the project's own)
        \\  <file>              A record's own file; or a call as text, which
        \\                      `failures --export-text` makes; or a folder of texts
        \\  --all               Every request that is kept, each in a process of its own
        \\  --call=<n>          Of the reference, only its call <n>, from 1
        \\  --handlers=<command>  What runs the handlers. The program gives it itself
        \\
        \\Exit 0: every answer is the one recorded. 1: one differs. 2: refused, or
        \\nothing could be replayed. Of a text whose `answer` was taken out: 0, they
        \\answered; 1, they refused it.
        \\Guide: framework/guide/failures.md
        \\
    ;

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

/// `kissly reset`: the project's development data deleted
/// (`reset_command.zig`).
pub const ResetArgs = struct {
    pub const help =
        \\kissly reset: delete the development data, to begin again
        \\
        \\Usage:
        \\  kissly reset
        \\
        \\Example, in the project:
        \\  kissly reset
        \\
        \\Deleted: every row, and the files people added. `kissly dev` makes a new
        \\database. The folder is the one `data` names in .framework, or the project's.
        \\A site's data is refused, and so is a database that does not say which it is.
        \\
        \\Exit 0: deleted, and each file is named. 1: refused, and nothing was deleted.
        \\Guide: framework/guide/build-dev-deploy.md
        \\
    ;
};

/// `kissly backup`: the database in one new file (`backup_command.zig`).
pub const BackupArgs = struct {
    pub const help =
        \\kissly backup: copy a site's data to a file, with the server running or not
        \\
        \\Usage:
        \\  kissly backup --data=<folder> <file>
        \\
        \\Example, for a site made with `kissly create --data=/var/lib/shop`:
        \\  kissly backup --data=/var/lib/shop /var/backups/shop-monday.db
        \\
        \\Always given:
        \\  --data=<folder>     The site's data
        \\  <file>              The file to make: never one that is there
        \\
        \\The copy is of one moment, is read through before it has its name, and only its
        \\owner may read it.
        \\
        \\Exit 0: made. 1: refused or failed, and there is no such file.
        \\Guide: framework/guide/on-the-internet.md
        \\
    ;

    data: []const u8,
    @"--": void,
    /// The file to make.
    file: []const u8,
};

/// What a database that is put back is, which only the operator knows
/// (`restore --as=`): the word the database keeps.
pub const RestoreAs = @import("dte/storage_packs.zig").RestoredAs;

/// `kissly restore`: a copy put in the database's place
/// (`restore_command.zig`).
pub const RestoreArgs = struct {
    pub const help =
        \\kissly restore: put a backup in the data's place, with the server stopped
        \\
        \\Usage:
        \\  kissly restore --as=site --data=<folder> <file>
        \\  kissly restore --as=trial --data=<folder> <file>
        \\
        \\Example, for a file `kissly backup` made:
        \\  kissly restore --as=site --data=/var/lib/shop /mnt/backups/shop.db
        \\  kissly restore --as=trial --data=/var/lib/shop-try /mnt/backups/shop.db
        \\
        \\Always given:
        \\  --as=site           This database is the site from now on. It erases the
        \\                      files that are deleted, on the days of the start
        \\  --as=trial          A copy to look at, while the site runs on. It runs no
        \\                      cron and no worker, but the ones a start names
        \\                      (start --run=<names>), and never erases a file that
        \\                      the backup names, nor one that was added before now
        \\  --data=<folder>     The site's data, or a new folder for a trial
        \\  <file>              The backup
        \\
        \\There is no default: only you know which it is.
        \\
        \\What was there is moved aside, into a folder beside it: nothing is deleted.
        \\Workers that had not finished in the backup are named, and not run.
        \\
        \\Exit 0: in place. 1: refused, and why is said. One that was stopped half way is
        \\ended by the command a start then says, and a server does not start before.
        \\Guide: framework/guide/on-the-internet.md
        \\
    ;

    /// Null is refused by the command, with what each word means
    /// (`restore_command.as_refused`): the flags' own words say only that
    /// it is missing.
    as: ?RestoreAs = null,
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
