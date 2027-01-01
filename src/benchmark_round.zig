//! One round of `kissly benchmark` for one version of the application:
//! the surroundings of the developer's program, made and taken away.
//!
//! 1. A copy of the rows, put back as a trial by the version's own
//!    server (`restore --as=trial`): it runs no cron and no worker, and
//!    tells a worker's failure action so at once. With `--rows=none` the
//!    copy is of empty tables, which that server makes once (`create`,
//!    `backup`).
//! 2. That server on the copy, started with `--development`: files go to
//!    a folder beside the copy and never to a bucket, and the key is the
//!    published development key. The site's key is taken out of what it
//!    is given.
//! 3. The server is told to write a line for each request it answers
//!    (the admin socket's `requests_trace`), the program is run to its
//!    end with `ADDRESS` and `DATABASE`, and the lines are read
//!    (`benchmark_requests.zig`).
//! 4. The server is stopped, and the copy, the lines and the logs are
//!    deleted.
//!
//! Everything is in one folder of the run's own, in the system's
//! temporary folder: the developer's database and folder are not written.
//! It is deleted when the command ends, also when it is refused, at
//! Ctrl-C and when it is ended by a signal it can take. A command that is
//! killed outright leaves the folder and its server: the next
//! `kissly benchmark` stops that server and deletes the folder
//! (`leftovers_remove`).

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;

const admin = @import("dte/admin.zig");
const disk = @import("dte/disk.zig");
const command_error = @import("command_error.zig");
const answers_counted = @import("benchmark_counts.zig");
const build_lock = @import("build_lock.zig");
const forward = @import("benchmark_forward.zig");
const played = @import("benchmark_played.zig");
const product = @import("product.zig");
const quiet = @import("benchmark_quiet.zig");
const rates = @import("benchmark_rates.zig");
const requests = @import("benchmark_requests.zig");
const verdict = @import("benchmark_verdict.zig");

/// The version's server, in the folder of its build (`Version.build`).
const server_name = "bin/server";

/// Where a run's folder is made when `TMPDIR` names no folder: the
/// system's. The folder's name ends with the process's id, so two runs
/// do not meet in it.
const temporary_default = "/tmp";
/// The folder of a run begins so, and ends with the id of its process.
const folder_prefix = product.command ++ "-benchmark-";
/// In a run's folder: the id of the server that runs on its copy.
const server_id_name = "server.id";
/// In a run's folder: written when the command makes the folder. Only a
/// folder that has it is ever deleted: a person's folder may have a name
/// as ours, a date for its number.
const folder_mark = "made-by-" ++ product.command ++ "-benchmark";

/// How often something that will come is looked for: a port, an answer,
/// a process's end. Short beside a request, long beside a system call.
const poll_ns = 5 * std.time.ns_per_ms;

/// How long a server may take from its start to a page it can serve: the
/// handlers' process loads the project's code, which `dev` gives a
/// minute too (`first_start.zig`).
const ready_seconds_max = 60;

/// How long a server is given to end after it is asked to: it kills the
/// processes it started and syncs nothing. Past it, it is killed.
const stop_seconds_max = 10;

/// How long the program is given to end after it is asked to: a program
/// that writes down what it has does it in less, and whoever pressed
/// Ctrl-C is waiting. Past it, it is killed with what it started.
const program_stop_seconds = 5;

/// The most kept of what a command or the program wrote on standard
/// error, to say why it failed: its last lines.
const said_size_max = 2048;

/// The most read of a server's log to count the workers not run: a line
/// for each (`runs.zig`), under 300 bytes, of at most
/// `requests.requests_max` requests that each ask for one. A longer log
/// is counted to there, and the count says "at least" nowhere: it is the
/// line of a table that is given anyway.
const log_size_max = 256 * 1024 * 1024;

pub const Failure = error{ Refused, Interrupted, OutOfMemory };

pub const Version = struct {
    /// The application's folder, whole from the root.
    folder: []const u8,
    /// Its build, from that folder: the server and what its handlers'
    /// process loads. An earlier commit's is where `kissly build` leaves
    /// one; this folder's is the run's own (`build_lock.benchmark_take`),
    /// as `framework/` is what a `kissly dev` serves.
    build: []const u8 = "framework",
    /// A backup of its empty tables, once made (`--rows=none`).
    empty_backup: ?[]const u8 = null,
    /// At how many connections its requests are played, found in its
    /// first round (`benchmark_played.zig`).
    levels: played.Levels = .{},
    /// The requests of its last counted round, kept to time an action
    /// by itself (`itself`); `kept_free` frees them.
    last: ?KeptRound = null,
};

/// A round's requests, and which action each reached.
pub const KeptRound = struct {
    /// Owns the requests' memory.
    forwarder: *forward.Forwarder,
    kept: forward.Kept,
    /// Which of `actions` each request reached, by its place. Null when
    /// their order does not tell (`requests.sequence`).
    sequence: ?[]const u32,
    actions: []const requests.Action,
    round_ns: u64,
};

pub const Options = struct {
    stop: *const std.atomic.Value(bool),
    /// The run's own folder, made (`folder_make`).
    folder: []const u8,
    /// The developer's project: where the program is run.
    project: []const u8,
    program: []const []const u8,
    /// The backup to copy, whole from the root. Null: empty tables.
    rows: ?[]const u8,
    /// As it was typed, for what is said.
    rows_named: []const u8,
    /// The round whose requests each version keeps (`Version.last`): the
    /// last one, when there are rounds enough for a verdict. 0: none.
    keep_round: u32 = 0,
};

pub const WorkerCount = struct {
    name: []const u8,
    count: u32,
};

pub const Measured = struct {
    round: requests.Round,
    /// By name: the workers asked for and not run.
    workers_not_run: []const WorkerCount,
    /// By action and cause (`create_order (no_room)`): the requests the
    /// server gave up on. They are in no time of the table.
    requests_failed: []const WorkerCount,
    /// What other programs used of the processors while the program ran
    /// (`benchmark_quiet.zig`). Null where the kernel does not say.
    others: ?quiet.Use,
    /// The requests the program sent that reached no action: a path
    /// that is no route's, an id that is none. They are in no time and
    /// no count of the server's, so: what the forwarder passed on, less
    /// what an action answered and what failed. Null when the forwarder
    /// did not keep them all, or the file of the times was full.
    no_action: ?u64,
    /// The most requests a second, of the program's requests played.
    rates: rates.Rates,
};

const stderr = std.io.getStdErr().writer();

// ---------------------------------------------------------------------
// The run's folder.
// ---------------------------------------------------------------------

const Temporary = struct {
    folder: []const u8,
    /// Why `TMPDIR`, which is set, is not the folder. Null: it is, or it
    /// is not set.
    unused: ?[]const u8 = null,
};

fn temporary_folder(named_or_null: ?[]const u8) Temporary {
    const named = named_or_null orelse return .{ .folder = temporary_default };
    if (named.len == 0) return .{ .folder = temporary_default };
    if (named[0] != '/') {
        return .{ .folder = temporary_default, .unused = "does not begin with /" };
    }
    // The server is told a file of this folder in one line of words
    // (`admin.requests_trace_line`): a path with a space is not one word.
    if (std.mem.indexOfAny(u8, named, " \n") != null) {
        return .{ .folder = temporary_default, .unused = "has a space in it" };
    }
    return .{ .folder = std.mem.trimRight(u8, named, "/") };
}

/// Whether the folder's files are in memory, as `/tmp`'s are on many
/// machines: a write there waits for no disk, so writes look faster than
/// they are on one. False when the system does not say. The numbers are
/// statfs(2)'s for tmpfs and ramfs (`file_systems_refused`,
/// `data_folder.zig`, which this program has not).
pub fn folder_in_memory(folder: []const u8) bool {
    assert(std.fs.path.isAbsolute(folder));
    const magic = disk.file_system_at(folder) orelse return false;
    return magic == 0x01021994 or magic == 0x858458f6;
}

/// Refused when the folder of a run could not be made. Asked before
/// anything is built: the build runs `node`, which makes a folder of its
/// own in the same place, and says less when it cannot.
pub fn temporary_check(arena: std.mem.Allocator) Failure!void {
    const temporary = temporary_folder(posix.getenv("TMPDIR")).folder;
    leftovers_remove(arena, temporary);
    const folder = try run_folder(arena, temporary);
    folder_mark_new(temporary, folder) catch |err| return folder_refused(folder, err);
    folder_delete(folder);
}

fn run_folder(arena: std.mem.Allocator, temporary: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}/" ++ folder_prefix ++ "{d}", .{
        temporary, std.os.linux.getpid(),
    });
}

fn folder_refused(folder: []const u8, err: anyerror) Failure {
    command_error.write(stderr, .folder_unmade, "the folder for the benchmark's copies " ++
        "could not be made\n" ++
        "  --> {s}\n" ++
        "  = saved: nothing was started\n" ++
        "  = cause: {s}\n" ++
        "  = help: name a folder that can be written, and whose path is short, in " ++
        "TMPDIR\n", .{ folder, @errorName(err) }) catch {};
    return error.Refused;
}

/// The folder of this run, made, after what a killed run left is taken
/// away. Its path is the arena's.
pub fn folder_make(arena: std.mem.Allocator) Failure![]const u8 {
    const named = temporary_folder(posix.getenv("TMPDIR"));
    if (named.unused) |why| {
        stderr.print("TMPDIR is not used, as its path {s}: the copies go to {s}\n", .{
            why, named.folder,
        }) catch {};
    }
    const temporary = named.folder;
    leftovers_remove(arena, temporary);
    const folder = try run_folder(arena, temporary);
    // The server is told the file of its lines by its whole path, in one
    // command of the admin socket.
    const longest = folder.len + "/requests.txt".len;
    comptime assert("/requests.txt".len >= "/answers.txt".len);
    const made = if (longest > admin.requests_trace_path_max)
        error.NameTooLong
    else
        folder_mark_new(temporary, folder);
    made catch |err| return folder_refused(folder, err);
    return folder;
}

/// Make the folder, which is not there, and put the mark in it. One that
/// is there is nobody's of ours, whatever its name: an error.
fn folder_mark_new(temporary: []const u8, folder: []const u8) !void {
    assert(std.mem.startsWith(u8, folder, temporary));
    // Each folder of the path, from the root. Not `makePath`: where the
    // system makes none (/proc) it goes back and forth for ever.
    var folders = try std.fs.path.componentIterator(temporary);
    while (folders.next()) |part| {
        std.fs.cwd().makeDir(part.path) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => {
                // A folder above it may be closed, and its own be there.
                std.fs.cwd().access(part.path, .{}) catch return err;
            },
        };
    }
    try std.fs.cwd().makeDir(folder);
    var dir = try std.fs.cwd().openDir(folder, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = folder_mark, .data = "" });
}

/// Whether the command made the folder: its mark is in it.
fn folder_ours(folder: []const u8) bool {
    var dir = std.fs.cwd().openDir(folder, .{}) catch return false;
    defer dir.close();

    dir.access(folder_mark, .{}) catch return false;
    return true;
}

/// Delete a folder the command made, and no other.
pub fn folder_delete(folder: []const u8) void {
    assert(std.mem.indexOf(u8, folder, "/" ++ folder_prefix) != null);
    if (!folder_ours(folder)) return;
    std.fs.cwd().deleteTree(folder) catch {};
}

/// What a run that was killed left in `temporary`: its server is stopped
/// and its folder deleted. A folder is a killed run's when it has the
/// command's mark and the process it is named for is no more, or is this
/// one, which has made none yet. Bounded by the entries of the folder.
fn leftovers_remove(arena: std.mem.Allocator, temporary: []const u8) void {
    var dir = std.fs.cwd().openDir(temporary, .{ .iterate = true }) catch return;
    defer dir.close();

    var entries = dir.iterate();
    while (entries.next() catch return) |entry| {
        if (entry.kind != .directory) continue;
        if (!std.mem.startsWith(u8, entry.name, folder_prefix)) continue;
        const owner = std.fmt.parseInt(posix.pid_t, entry.name[folder_prefix.len..], 10) catch
            continue;
        if (owner != std.os.linux.getpid() and process_alive(owner)) continue;
        const folder = std.fmt.allocPrint(arena, "{s}/{s}", .{ temporary, entry.name }) catch
            return;
        if (!folder_ours(folder)) continue;
        leftover_server_stop(arena, folder);
        folder_delete(folder);
    }
}

fn process_alive(id: posix.pid_t) bool {
    if (id <= 0) return false;
    posix.kill(id, 0) catch |err| switch (err) {
        error.ProcessNotFound => return false,
        // Another user's, or a signal refused: it is there.
        else => return true,
    };
    return true;
}

/// Stop the server a killed run left, by the id it wrote down, when the
/// process of that id is still that server: its command line names the
/// run's folder. An id that another process has since is left alone.
fn leftover_server_stop(arena: std.mem.Allocator, folder: []const u8) void {
    const id_path = std.fmt.allocPrint(arena, "{s}/" ++ server_id_name, .{folder}) catch return;
    const id_text = std.fs.cwd().readFileAlloc(arena, id_path, 32) catch return;
    const id = std.fmt.parseInt(posix.pid_t, std.mem.trim(u8, id_text, "\n"), 10) catch return;
    if (id <= 1) return;
    const line_path = std.fmt.allocPrint(arena, "/proc/{d}/cmdline", .{id}) catch return;
    const line = std.fs.cwd().readFileAlloc(arena, line_path, 64 * 1024) catch return;
    if (std.mem.indexOf(u8, line, folder) == null) return;
    posix.kill(id, posix.SIG.TERM) catch {};
}

// ---------------------------------------------------------------------
// Commands that end by themselves.
// ---------------------------------------------------------------------

/// The last lines of `text`, at most `said_size_max` bytes of them.
pub fn last_lines(text: []const u8) []const u8 {
    const trimmed = std.mem.trimRight(u8, text, "\n ");
    if (trimmed.len <= said_size_max) return trimmed;
    const tail = trimmed[trimmed.len - said_size_max ..];
    const line = std.mem.indexOfScalar(u8, tail, '\n') orelse return tail;
    return tail[line + 1 ..];
}

const Ran = struct { passed: bool, said: []const u8 };

/// Given to `create` and `restore --as=trial`: what they make is thrown
/// away, so it may be in memory or in a container's own files
/// (`thrown_away`, `data_folder.zig`, whose name for it this is).
const thrown_away_variable = "FRAMEWORK_DATA_THROWN_AWAY";

/// One of the version's server's commands, to its end.
fn server_command(
    arena: std.mem.Allocator,
    version: *const Version,
    env: *const std.process.EnvMap,
    arguments: []const []const u8,
) Failure!Ran {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    try argv.append(arena, try std.fs.path.join(arena, &.{ version.build, server_name }));
    try argv.appendSlice(arena, arguments);
    // Its own copy: the server and the program are not given it.
    var command_env = std.process.EnvMap.init(arena);
    var variables = env.iterator();
    while (variables.next()) |variable| {
        try command_env.put(variable.key_ptr.*, variable.value_ptr.*);
    }
    try command_env.put(thrown_away_variable, "1");
    const result = std.process.Child.run(.{
        .allocator = arena,
        .argv = argv.items,
        .cwd = version.folder,
        .env_map = &command_env,
        .max_output_bytes = 1024 * 1024,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .passed = false, .said = @errorName(err) },
    };
    const passed = result.term == .Exited and result.term.Exited == 0;
    return .{ .passed = passed, .said = last_lines(result.stderr) };
}

/// The version, as a sentence names it: the commit's first digits, with
/// which the folder of its build is named (`benchmark_earlier`,
/// `cli.zig`), or this folder.
fn version_named(options: *const Options, version: *const Version) []const u8 {
    if (std.mem.eql(u8, version.folder, options.project)) return "this folder";
    const name = std.fs.path.basename(version.folder);
    assert(name.len > 40);
    return name[0..8];
}

/// What `restore` says of a backup that has a migration its build has
/// not (`build_refused`, `restore_command.zig`), from `it has migration`
/// to the line's end. Null when it said another thing.
fn migration_newer(said: []const u8) ?[]const u8 {
    const error_start = std.mem.indexOf(u8, said, "error[database_newer]: ") orelse return null;
    const rest = said[error_start..];
    const line = rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
    const start = std.mem.indexOf(u8, line, "it has migration ") orelse return null;
    return line[start..];
}

/// The line of what a command, the server or its admin socket said that
/// says a disk has no room; null when none does. Its advice is not looked
/// at: a server's command ends many a refusal with what to do `if the
/// disk is full`.
fn disk_full_said(said: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, said, '\n');
    // Bounded by what was said: its last lines.
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "  = help: ")) continue;
        if (std.mem.startsWith(u8, line, "  = why: ")) continue;
        for ([_][]const u8{
            // The name of the refusal, SQLite's words, the system's.
            "error[disk_full]",             "disk is full",
            "NoSpaceLeft",                  "DiskQuota",
            // A running server's (`server_saves.zig`).
            "disk of the database is full", "is almost full",
            "found no room on the disk",    "has no room left for the",
        }) |words| {
            if (std.mem.indexOf(u8, line, words) == null) continue;
            const cause = "  = cause: ";
            return if (std.mem.startsWith(u8, line, cause)) line[cause.len..] else line;
        }
    }
    return null;
}

/// The disk the copies are on is full: said as that, whatever failed of
/// it, with the line `said` that says so. The rows given and the project have no part in it.
fn disk_refused(options: *const Options, comptime what: []const u8, said: []const u8) Failure {
    const temporary = std.fs.path.dirname(options.folder).?;
    var free_buffer: [64]u8 = undefined;
    const free = if (disk.free_bytes_at(temporary)) |bytes|
        std.fmt.bufPrint(&free_buffer, ": {d} MB are free there now", .{
            bytes / disk.mb,
        }) catch unreachable
    else
        "";
    command_error.write(stderr, .disk_full, what ++ ": the disk of the copies is full\n" ++
        "  --> {s}\n" ++
        "  = saved: nothing is kept; the copies are deleted\n" ++
        "  = cause: {s}\n" ++
        "  = help: make room in that folder{s}. Or name one on another disk in TMPDIR\n", .{
        temporary, said, free,
    }) catch {};
    return error.Refused;
}

fn copy_refused(options: *const Options, version: *const Version, said: []const u8) Failure {
    if (options.stop.load(.acquire)) return error.Interrupted;
    if (disk_full_said(said)) |line| {
        return disk_refused(options, "the benchmark's copy could not be made", line);
    }
    const newer = if (options.rows == null) null else migration_newer(said);
    if (newer) |migration| {
        const named = version_named(options, version);
        const this = std.mem.eql(u8, version.folder, options.project);
        command_error.write(stderr, .benchmark_rows_unreadable, "--rows names {s}, a backup " ++
            "with a migration that {s} has not\n" ++
            "  --> {s}\n" ++
            "  = saved: nothing is kept; the copies are deleted\n" ++
            "  = cause: {s}\n" ++
            "  = help: take {s}a backup made before that migration for --rows\n", .{
            options.rows_named,                                    named,
            options.rows_named,                                    migration,
            if (this) "" else "a later commit for --against, or ",
        }) catch {};
    } else if (options.rows != null) {
        // The file is there (`rounds_run`), and may be a good backup: no
        // command that writes over it is named.
        command_error.write(stderr, .benchmark_rows_unreadable, "no copy could be made of {s}, " ++
            "which --rows names\n" ++
            "  --> {s}\n" ++
            "  = saved: nothing is kept; the copies are deleted\n" ++
            "  = cause: {s}\n" ++
            "  = help: --rows takes a file that `kissly backup` made of this project's " ++
            "database, or `none` for empty tables\n", .{
            options.rows_named, options.rows_named, said,
        }) catch {};
    } else {
        command_error.write(stderr, .command_failed, "the empty tables for the benchmark could " ++
            "not be made\n" ++
            "  = saved: nothing is kept; the copies are deleted\n" ++
            "  = cause: {s}\n" ++
            "  = help: `kissly dev` makes the same tables, and says what is wrong with " ++
            "schema.sql or a migration\n", .{said}) catch {};
    }
    return error.Refused;
}

/// The backup the round's copy is made of: the one named, or the
/// version's own empty tables, made at its first round.
fn backup_of(
    arena: std.mem.Allocator,
    options: *const Options,
    version: *Version,
    env: *const std.process.EnvMap,
) Failure![]const u8 {
    if (options.rows) |rows| return rows;
    if (version.empty_backup) |made| return made;
    const seed = try std.fmt.allocPrint(arena, "{s}/empty", .{options.folder});
    const backup = try std.fmt.allocPrint(arena, "{s}/empty-{x}.backup", .{
        options.folder, std.hash.Wyhash.hash(0, version.folder),
    });
    defer std.fs.cwd().deleteTree(seed) catch {};

    const seed_flag = try std.fmt.allocPrint(arena, "--data={s}", .{seed});
    const created = try server_command(arena, version, env, &.{ "create", seed_flag });
    if (!created.passed) return copy_refused(options, version, created.said);
    const backed = try server_command(arena, version, env, &.{ "backup", seed_flag, backup });
    if (!backed.passed) return copy_refused(options, version, backed.said);
    version.empty_backup = backup;
    return backup;
}

// ---------------------------------------------------------------------
// The server on the copy.
// ---------------------------------------------------------------------

const Server = struct {
    id: posix.pid_t,
    port: u16,
    ended: bool = false,

    /// Whether it has ended by itself. Never blocks.
    fn gone(server: *Server) bool {
        if (server.ended) return true;
        const result = posix.waitpid(server.id, posix.W.NOHANG);
        if (result.pid == server.id) server.ended = true;
        return server.ended;
    }

    /// Ask it to end, wait, and take away what it leaves when a signal
    /// ends it: its shared memory, named by its port
    /// (`ServerChild.remove_leftovers` in `cli.zig`). Its handlers'
    /// socket is in its data folder (`site.db.sock`), which goes with
    /// the copy.
    fn stop(server: *Server) void {
        if (!server.gone()) posix.kill(server.id, posix.SIG.TERM) catch {};
        const polls_max = stop_seconds_max * std.time.ns_per_s / poll_ns;
        for (0..polls_max) |_| {
            if (server.gone()) break;
            std.time.sleep(poll_ns);
        } else {
            posix.kill(server.id, posix.SIG.KILL) catch {};
            _ = posix.waitpid(server.id, 0);
            server.ended = true;
        }
        if (server.port == 0) return;
        var name_buffer: [48]u8 = undefined;
        inline for (.{ "/framework-{d}", "/framework-{d}-workers" }) |format| {
            const name = std.fmt.bufPrintZ(&name_buffer, format, .{server.port}) catch unreachable;
            _ = std.c.shm_unlink(name.ptr);
        }
    }
};

const Paths = struct {
    options: *const Options,
    version: *const Version,
    data: []const u8,
    database: []const u8,
    lines: []const u8,
    answers: []const u8,
    server_out: []const u8,
    server_log: []const u8,
    server_id: []const u8,
    program_said: []const u8,

    fn init(arena: std.mem.Allocator, options: *const Options, version: *const Version) !Paths {
        const folder = options.folder;
        return .{
            .options = options,
            .version = version,
            .data = try std.fmt.allocPrint(arena, "{s}/data", .{folder}),
            .database = try std.fmt.allocPrint(arena, "{s}/data/site.db", .{folder}),
            .lines = try std.fmt.allocPrint(arena, "{s}/requests.txt", .{folder}),
            .answers = try std.fmt.allocPrint(arena, "{s}/answers.txt", .{folder}),
            .server_out = try std.fmt.allocPrint(arena, "{s}/server.out", .{folder}),
            .server_log = try std.fmt.allocPrint(arena, "{s}/server.log", .{folder}),
            .server_id = try std.fmt.allocPrint(arena, "{s}/" ++ server_id_name, .{folder}),
            .program_said = try std.fmt.allocPrint(arena, "{s}/program.err", .{folder}),
        };
    }

    /// Everything of one round: the next begins with none of it.
    fn delete(paths: *const Paths) void {
        std.fs.cwd().deleteTree(paths.data) catch {};
        for ([_][]const u8{
            paths.lines,      paths.answers,   paths.server_out,
            paths.server_log, paths.server_id, paths.program_said,
        }) |path| std.fs.cwd().deleteFile(path) catch {};
    }

    /// What one server leaves: the next begins with none of it. The
    /// program's own words stay to the round's end.
    fn server_delete(paths: *const Paths) void {
        std.fs.cwd().deleteTree(paths.data) catch {};
        for ([_][]const u8{
            paths.lines,      paths.answers,   paths.server_out,
            paths.server_log, paths.server_id,
        }) |path| std.fs.cwd().deleteFile(path) catch {};
    }
};

fn server_refused(
    paths: *const Paths,
    arena: std.mem.Allocator,
    comptime what: []const u8,
) Failure {
    if (paths.options.stop.load(.acquire)) return error.Interrupted;
    const log = std.fs.cwd().readFileAlloc(arena, paths.server_log, log_size_max) catch "";
    if (disk_full_said(last_lines(log))) |line| {
        return disk_refused(paths.options, "the benchmark's server " ++ what, line);
    }
    command_error.write(stderr, .server_ended, "the benchmark's server {s}\n" ++
        "  = saved: nothing is kept; the copies are deleted\n" ++
        "  = cause: {s}\n" ++
        "  = help: `kissly dev` starts the same server on the project's own data, and says " ++
        "what is wrong\n", .{ what, last_lines(log) }) catch {};
    return error.Refused;
}

/// Start the version's server on the copy, and wait until it serves.
fn server_start(
    arena: std.mem.Allocator,
    options: *const Options,
    version: *const Version,
    env: *const std.process.EnvMap,
    paths: *const Paths,
) Failure!Server {
    const data_flag = try std.fmt.allocPrint(arena, "--data={s}", .{paths.data});
    const server_path = try std.fs.path.join(arena, &.{ version.build, server_name });
    // Which build the handlers' process loads: the program is not told.
    var start_env = std.process.EnvMap.init(arena);
    var variables = env.iterator();
    while (variables.next()) |variable| {
        try start_env.put(variable.key_ptr.*, variable.value_ptr.*);
    }
    try start_env.put(build_lock.copy_variable, version.build);
    // The shell only names the two files, and becomes the server: its id
    // is the server's.
    const redirect = "out=$1; log=$2; shift 2; exec \"$@\" >\"$out\" 2>\"$log\"";
    var child = std.process.Child.init(&.{
        "sh",         "-c",                  redirect,
        "sh",         paths.server_out,      paths.server_log,
        server_path,  "start",               "--development",
        "--port=0",   data_flag,             "--workers=1",
        "--log=warn", "--failures=failures",
    }, arena);
    child.cwd = version.folder;
    child.env_map = &start_env;
    child.stdin_behavior = .Ignore;
    child.spawn() catch |err| {
        command_error.write(stderr, .server_ended, "the benchmark's server could not be " ++
            "started\n" ++
            "  --> {s}/{s}\n" ++
            "  = saved: nothing is kept; the copies are deleted\n" ++
            "  = cause: {s}\n" ++
            "  = help: run it again: it is built again\n", .{
            version.folder, server_path, @errorName(err),
        }) catch {};
        return error.Refused;
    };
    var server: Server = .{ .id = child.id, .port = 0 };
    errdefer server.stop();

    var id_buffer: [16]u8 = undefined;
    const id_text = std.fmt.bufPrint(&id_buffer, "{d}\n", .{server.id}) catch unreachable;
    std.fs.cwd().writeFile(.{ .sub_path = paths.server_id, .data = id_text }) catch {};

    try server_ready(arena, options, &server, paths);
    return server;
}

/// Wait for the port the server says first, then until its handlers'
/// process has paired (`sidecars-status`, as `kissly dev` asks).
fn server_ready(
    arena: std.mem.Allocator,
    options: *const Options,
    server: *Server,
    paths: *const Paths,
) Failure!void {
    const polls_max = ready_seconds_max * std.time.ns_per_s / poll_ns;
    for (0..polls_max) |_| {
        if (options.stop.load(.acquire)) return error.Interrupted;
        if (server.gone()) return server_refused(paths, arena, "ended as it started");
        if (server.port == 0) {
            var line_buffer: [16]u8 = undefined;
            const said = std.fs.cwd().readFile(paths.server_out, &line_buffer) catch "";
            const end = std.mem.indexOfScalar(u8, said, '\n') orelse {
                std.time.sleep(poll_ns);
                continue;
            };
            server.port = std.fmt.parseInt(u16, said[0..end], 10) catch 0;
            if (server.port == 0) return server_refused(paths, arena, "did not say its port");
        }
        var answer_buffer: [64]u8 = undefined;
        const answer = admin.request(server.port, admin.sidecars_status_line, &answer_buffer, 1);
        const status = std.meta.stringToEnum(admin.SidecarsStatus, answer catch "starting");
        if (status == .ready) return;
        if (status == .failed) return server_refused(paths, arena, "could not load the handlers");
        std.time.sleep(poll_ns);
    }
    return server_refused(paths, arena, "was not ready in a minute");
}

/// What the server says first of a database that is a trial
/// (`start_runs.zig`, `said_write`).
const trial_said = "this database is a trial (restore --as=trial)";

/// Pair: the copy was put back as a trial, so its server says so and
/// runs no cron and no worker. One that does not say it runs them all.
fn trial_check(arena: std.mem.Allocator, paths: *const Paths) Failure!void {
    const log = std.fs.cwd().readFileAlloc(arena, paths.server_log, log_size_max) catch "";
    if (std.mem.indexOf(u8, log, trial_said) != null) return;
    command_error.write(stderr, .benchmark_trial_ran, "a worker or a cron ran on the " ++
        "benchmark's copy\n" ++
        "  = saved: the copies are deleted; what it sent outside was sent\n" ++
        "  = cause: its server did not say that the copy is a trial, so it runs them " ++
        "all. It was stopped before the program began. It said: {s}\n" ++
        "  = help: this is a fault of Kissly's: send us the lines above\n", .{
        if (log.len == 0) "nothing" else last_lines(log),
    }) catch {};
    return error.Refused;
}

/// How long the server is given to answer its admin socket. It reads it
/// once a tick (10 ms), in the one thread that also syncs the database's
/// file at a checkpoint: beside other programs' builds a checkpoint of
/// 1,100 writes held that thread for 1.2 seconds (strace, 2026-12-31).
/// Five seconds were too short twice in six runs beside five builds; that
/// a longer sync was why is likely, and was not seen. Why 30: six times
/// that, and who ends the command by a signal waits no longer.
const admin_seconds_max = 30;

/// One answer of the server's admin socket to one line. None is said as
/// one that begins with `error: `, as the server says its own.
fn admin_ask(server: *const Server, line: []const u8, buffer: []u8) []const u8 {
    return admin.request(server.port, line, buffer, admin_seconds_max) catch |err| switch (err) {
        error.AdminUnreachable => "error: its admin socket could not be reached",
        error.AdminNoAnswer => std.fmt.comptimePrint("error: no answer on its admin socket, " ++
            "which is waited for {d} seconds at the most", .{admin_seconds_max}),
    };
}

/// The server did not do what it was asked on its admin socket: said with
/// what it answered, and with its log's last lines as those, not as the
/// cause.
fn answer_refused(
    paths: *const Paths,
    arena: std.mem.Allocator,
    comptime what: []const u8,
    answered: []const u8,
) Failure {
    if (paths.options.stop.load(.acquire)) return error.Interrupted;
    if (disk_full_said(answered)) |line| {
        return disk_refused(paths.options, "the benchmark's server " ++ what, line);
    }
    const log = std.fs.cwd().readFileAlloc(arena, paths.server_log, log_size_max) catch "";
    command_error.write(stderr, .server_ended, "the benchmark's server {s}\n" ++
        "  = saved: nothing is kept; the copies are deleted\n" ++
        "  = cause: asked for it, it gave this: {s}. Its log ends so, which may be of " ++
        "something else: {s}\n" ++
        "  = help: run it again. If it says the same, it is a fault of Kissly's: send us the " ++
        "lines above\n", .{
        what, answered, if (log.len == 0) "it is empty" else last_lines(log),
    }) catch {};
    return error.Refused;
}

// ---------------------------------------------------------------------
// The program.
// ---------------------------------------------------------------------

fn program_refused(
    arena: std.mem.Allocator,
    options: *const Options,
    paths: *const Paths,
    round_number: u32,
    comptime how: []const u8,
    how_args: anytype,
) Failure {
    if (options.stop.load(.acquire)) return error.Interrupted;
    const said = std.fs.cwd().readFileAlloc(arena, paths.program_said, 16 * 1024 * 1024) catch "";
    const line = std.mem.join(arena, " ", options.program) catch "<program>";
    command_error.write(stderr, .benchmark_program_failed, "the program " ++ how ++
        " in round {d}\n" ++
        "  = saved: nothing is kept; the copies are deleted\n" ++
        "  = cause: {s}\n" ++
        "  = help: run it alone: ADDRESS=127.0.0.1:3000 DATABASE=<folder>/site.db {s}, " ++
        "against `kissly start --development`\n", how_args ++ .{
        round_number, if (said.len == 0) "it wrote nothing on standard error" else last_lines(said),
        line,
    }) catch {};
    return error.Refused;
}

/// Ask the program to end, with every process of its group, and kill
/// what has not ended after `seconds`, which is said.
fn program_stop(id: posix.pid_t, seconds: u32) void {
    assert(id > 1);
    assert(seconds > 0);
    // The program may not have made its group yet: then it alone.
    posix.kill(-id, posix.SIG.TERM) catch posix.kill(id, posix.SIG.TERM) catch {};
    const polls_max = seconds * (std.time.ns_per_s / poll_ns);
    for (0..polls_max) |_| {
        if (posix.waitpid(id, posix.W.NOHANG).pid == id) break;
        std.time.sleep(poll_ns);
    } else {
        stderr.print("the program did not end in the {d} seconds it was given: it is killed, " ++
            "with what it started\n", .{seconds}) catch {};
        posix.kill(id, posix.SIG.KILL) catch {};
        _ = posix.waitpid(id, 0);
    }
    // What it started, and did not end.
    posix.kill(-id, posix.SIG.KILL) catch {};
}

/// How a program that ended by itself ended. Stopped by Ctrl-C it did
/// not fail, whatever it ended with. A signal is looked at twice: one
/// sent to it and to this command may end it before this command has
/// taken its own.
fn program_ended(
    arena: std.mem.Allocator,
    options: *const Options,
    paths: *const Paths,
    round_number: u32,
    status: u32,
) Failure!void {
    if (posix.W.IFEXITED(status)) {
        const code = posix.W.EXITSTATUS(status);
        if (code == 0) return;
        return program_refused(arena, options, paths, round_number, "ended with {d}", .{code});
    }
    const signal = posix.W.TERMSIG(status);
    if (signal == posix.SIG.INT or signal == posix.SIG.TERM) std.time.sleep(poll_ns);
    return program_refused(arena, options, paths, round_number, "was ended by a signal ({d})", .{
        signal,
    });
}

/// Run the developer's program to its end, in the project's folder, with
/// the server's address and the copy's file in its environment.
fn program_run(
    arena: std.mem.Allocator,
    options: *const Options,
    server: *Server,
    address_port: u16,
    env: *const std.process.EnvMap,
    paths: *const Paths,
    round_number: u32,
) Failure!void {
    assert(address_port != 0);
    var program_env = std.process.EnvMap.init(arena);
    var variables = env.iterator();
    while (variables.next()) |variable| {
        try program_env.put(variable.key_ptr.*, variable.value_ptr.*);
    }
    try program_env.put("ADDRESS", try std.fmt.allocPrint(arena, "127.0.0.1:{d}", .{address_port}));
    try program_env.put("DATABASE", paths.database);

    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        "sh", "-c", "said=$1; shift; exec \"$@\" >/dev/null 2>\"$said\"", "sh", paths.program_said,
    });
    try argv.appendSlice(arena, options.program);
    var child = std.process.Child.init(argv.items, arena);
    child.cwd = options.project;
    child.env_map = &program_env;
    child.stdin_behavior = .Ignore;
    // A group of its own, so that what it starts ends with it
    // (`program_stop`). A Ctrl-C then reaches this command alone, which
    // asks the program to end.
    child.pgid = 0;
    child.spawn() catch |err| {
        return program_refused(arena, options, paths, round_number, "could not be started " ++
            "({s})", .{@errorName(err)});
    };
    // Bounded by the program, which is the developer's: it ends, or
    // Ctrl-C ends the wait.
    while (true) {
        const result = posix.waitpid(child.id, posix.W.NOHANG);
        if (result.pid == child.id) {
            return program_ended(arena, options, paths, round_number, result.status);
        }
        if (options.stop.load(.acquire) or server.gone()) {
            program_stop(child.id, program_stop_seconds);
            if (options.stop.load(.acquire)) return error.Interrupted;
            return server_refused(paths, arena, "ended while the program ran");
        }
        std.time.sleep(poll_ns);
    }
}

// ---------------------------------------------------------------------
// The round.
// ---------------------------------------------------------------------

/// What the server logs for each worker it did not run
/// (`server_workers.zig`): `...: worker .<name> (asked for by ...): not
/// run, this database is a trial...`.
const not_run_before = ": worker .";
const not_run_after = "): not run, this database is a trial";

/// The workers not run, by name, as the server's log counts them.
pub fn workers_not_run(arena: std.mem.Allocator, log: []const u8) ![]const WorkerCount {
    var counts: std.ArrayListUnmanaged(WorkerCount) = .empty;
    // Bounded by the log, which is read up to `log_size_max`.
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, not_run_after) == null) continue;
        const start = std.mem.indexOf(u8, line, not_run_before) orelse continue;
        const rest = line[start + not_run_before.len ..];
        const name = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse continue];
        if (name.len == 0) continue;
        // Bounded: a project has at most 1,000 actions.
        for (counts.items) |*count| {
            if (!std.mem.eql(u8, count.name, name)) continue;
            count.count += 1;
            break;
        } else try counts.append(arena, .{ .name = try arena.dupe(u8, name), .count = 1 });
    }
    return counts.items;
}

/// What the server logs for each request it gave up on
/// (`server_failures.zig`): `...: error[<cause>]: request .<action> (...`.
const failed_before = ": request .";
const failed_cause_before = ": error[";

/// The requests the server gave up on, by action and cause, as its log
/// counts them. Counted because they are timed nowhere: a round with
/// 200 of them is not the round without, and has to say so.
pub fn requests_failed(arena: std.mem.Allocator, log: []const u8) ![]const WorkerCount {
    var counts: std.ArrayListUnmanaged(WorkerCount) = .empty;
    // Bounded by the log, which is read up to `log_size_max`.
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        const start = std.mem.indexOf(u8, line, failed_before) orelse continue;
        const rest = line[start + failed_before.len ..];
        const action = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse continue];
        const before = line[0..start];
        const cause_start = std.mem.indexOf(u8, before, failed_cause_before) orelse continue;
        const cause = line[cause_start + failed_cause_before.len .. start];
        if (action.len == 0 or cause.len < 2 or cause[cause.len - 1] != ']') continue;
        const name = try std.fmt.allocPrint(arena, "{s} ({s})", .{
            action, cause[0 .. cause.len - 1],
        });
        // Bounded: a project has at most 1,000 actions, and the causes are few.
        for (counts.items) |*count| {
            if (!std.mem.eql(u8, count.name, name)) continue;
            count.count += 1;
            break;
        } else try counts.append(arena, .{ .name = name, .count = 1 });
    }
    return counts.items;
}

/// The environment of the benchmark's servers: this command's, without
/// the site's key. A development server uses the published key when it
/// is given none, and the benchmark is never run with the site's.
fn server_env(arena: std.mem.Allocator) Failure!std.process.EnvMap {
    var env = std.process.getEnvMap(arena) catch return error.OutOfMemory;
    env.remove("SECRET_KEY");
    return env;
}

/// What one version's servers of one round are started with: a server
/// on a fresh copy of the rows, as often as the round needs one (the
/// program's, and one for each pass of writes, which are never played
/// twice on the same rows).
pub const Bench = struct {
    arena: std.mem.Allocator,
    options: *const Options,
    version: *Version,
    env: std.process.EnvMap,
    paths: Paths,
    backup: []const u8,

    fn init(arena: std.mem.Allocator, options: *const Options, version: *Version) Failure!Bench {
        var bench: Bench = .{
            .arena = arena,
            .options = options,
            .version = version,
            .env = try server_env(arena),
            .paths = try Paths.init(arena, options, version),
            .backup = undefined,
        };
        bench.paths.delete();
        bench.backup = try backup_of(arena, options, version, &bench.env);
        return bench;
    }

    /// A fresh copy of the rows, as a trial, and the version's server on
    /// it, which takes its references from the requests
    /// (`dte/reference_given.zig`). One at a time: the one before is
    /// stopped.
    pub fn serve(bench: *Bench) Failure!Served {
        const arena = bench.arena;
        if (bench.options.stop.load(.acquire)) return error.Interrupted;
        bench.paths.server_delete();
        const data_flag = try std.fmt.allocPrint(arena, "--data={s}", .{bench.paths.data});
        const restored = try server_command(arena, bench.version, &bench.env, &.{
            "restore", "--as=trial", data_flag, bench.backup,
        });
        if (!restored.passed) return copy_refused(bench.options, bench.version, restored.said);

        const options = bench.options;
        var served: Served = .{
            .bench = bench,
            .server = try server_start(arena, options, bench.version, &bench.env, &bench.paths),
        };
        errdefer served.stop();

        try trial_check(arena, &bench.paths);
        var answer_buffer: [admin.answer_size_max]u8 = undefined;
        const given = admin_ask(&served.server, admin.references_given_line, &answer_buffer);
        if (!std.mem.eql(u8, given, admin.references_given_answer)) {
            const what = "did not take the requests' references";
            return answer_refused(&bench.paths, arena, what, given);
        }
        return served;
    }
};

/// A server of a round, on its copy.
pub const Served = struct {
    bench: *const Bench,
    server: Server,
    /// How many failures of its log were counted already (`failed`).
    failed_counted: u64 = 0,

    pub fn port(served: *const Served) u16 {
        return served.server.port;
    }

    /// The answers the server wrote since it started or was last asked,
    /// by action and status (`benchmark_counts.zig`).
    pub fn answers(served: *Served) Failure![]const answers_counted.Count {
        const bench = served.bench;
        var line_buffer: [admin.command_size_max]u8 = undefined;
        var answer_buffer: [admin.answer_size_max]u8 = undefined;
        std.fs.cwd().deleteFile(bench.paths.answers) catch {};
        const asked = admin.answers_counted_line(&line_buffer, bench.paths.answers);
        const answered = admin_ask(&served.server, asked, &answer_buffer);
        if (!std.mem.eql(u8, answered, admin.answers_counted_answer)) {
            const what = "did not count its answers";
            return answer_refused(&bench.paths, bench.arena, what, answered);
        }
        const text = std.fs.cwd().readFileAlloc(
            bench.arena,
            bench.paths.answers,
            answers_counted.file_size_max,
        ) catch "";
        return answers_counted.read(bench.arena, text) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.CountsDamaged => return server_refused(&bench.paths, bench.arena, "wrote a " ++
                "count of its answers that cannot be read"),
        };
    }

    /// How many requests the server gave up on since it started or this
    /// was last asked, by its log.
    pub fn failed(served: *Served) Failure!u64 {
        const bench = served.bench;
        const path = bench.paths.server_log;
        const log = std.fs.cwd().readFileAlloc(bench.arena, path, log_size_max) catch "";
        var all: u64 = 0;
        for (try requests_failed(bench.arena, log)) |count| all += count.count;
        const new = all -| served.failed_counted;
        served.failed_counted = all;
        return new;
    }

    pub fn gone(served: *Served) bool {
        return served.server.gone();
    }

    /// Stop the server. Its copy and its files stay until the next
    /// server of the bench, or the round's end.
    pub fn stop(served: *Served) void {
        if (served.server.ended and served.server.port == 0) return;
        served.server.stop();
        served.server.port = 0;
    }
};

/// What the program's run left to say, read before any pass is played:
/// the passes' servers write the same files.
const Said = struct {
    round: requests.Round,
    /// Asked for with `sequenced`.
    sequence: ?[]const u32,
    workers_not_run: []const WorkerCount,
    requests_failed: []const WorkerCount,
};

fn said_read(
    arena: std.mem.Allocator,
    bench: *const Bench,
    round_number: u32,
    sent: usize,
    recorded: []const answers_counted.Count,
    sequenced: bool,
) Failure!Said {
    const paths = &bench.paths;
    const text = std.fs.cwd().readFileAlloc(arena, paths.lines, requests.file_size_max) catch "";
    const round = requests.read(arena, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.RequestsDamaged => return server_refused(paths, arena, "wrote a line of a " ++
            "request that cannot be read"),
    };
    if (round.requests == 0 and sent > 0) {
        return program_refused(arena, bench.options, paths, round_number, "sent {d} requests " ++
            "to ADDRESS, and none reached an action: their paths are no route's", .{sent});
    }
    if (round.requests == 0) {
        return program_refused(arena, bench.options, paths, round_number, "sent no request to " ++
            "ADDRESS", .{});
    }
    // Ruling 4: the bytes of each action's answers of each status.
    for (round.actions) |*action| {
        for (action.statuses) |*status| {
            for (recorded) |count| {
                if (!std.mem.eql(u8, count.status, status.name)) continue;
                if (std.mem.eql(u8, count.action, action.name)) status.bytes = count.bytes;
            }
        }
    }
    const log = std.fs.cwd().readFileAlloc(arena, paths.server_log, log_size_max) catch "";
    return .{
        .round = round,
        .sequence = if (sequenced) try requests.sequence(arena, text, &round) else null,
        .workers_not_run = try workers_not_run(arena, log),
        .requests_failed = try requests_failed(arena, log),
    };
}

/// What this process used of the processors so far, in the kernel's
/// hundredths of a second: the forwarder's thread is the benchmark's
/// own, and works while the program runs.
fn self_ticks() u64 {
    const usage = std.posix.getrusage(std.posix.rusage.SELF);
    var us: u64 = 0;
    for ([_]std.posix.timeval{ usage.utime, usage.stime }) |time| {
        us += @as(u64, @intCast(time.sec)) * std.time.us_per_s + @as(u64, @intCast(time.usec));
    }
    return us / (std.time.us_per_s / 100);
}

/// What other programs used of the processors since `before`, less the
/// benchmark's own: the program, which has ended, and the server with
/// what it started, which run still. The server's start is in it though
/// it was before the first sample: a little too much is taken off, never
/// too little, so a round is not called disturbed by the benchmark
/// itself.
fn others_use(
    arena: std.mem.Allocator,
    before: ?quiet.Sample,
    ended_before: u64,
    self_before: u64,
) Failure!?quiet.Use {
    const first = before orelse return null;
    const after = quiet.sample_now() orelse return null;
    const self: u32 = @intCast(std.os.linux.getpid());
    const own = quiet.children_ended_ticks() - ended_before + self_ticks() - self_before +
        quiet.descendants_ticks(try quiet.processes_now(arena), self);
    return quiet.use_of(first, after, own, quiet.processors_now());
}

/// The server writes a line for each request it answers from here on.
fn trace_start(bench: *const Bench, served: *Served) Failure!void {
    var line_buffer: [admin.command_size_max]u8 = undefined;
    var answer_buffer: [admin.answer_size_max]u8 = undefined;
    const lines = bench.paths.lines;
    const asked = admin.requests_trace_line(&line_buffer, requests.file_size_max, lines);
    const started = admin_ask(&served.server, asked, &answer_buffer);
    if (std.mem.eql(u8, started, "started")) return;
    return answer_refused(&bench.paths, bench.arena, "did not time its requests", started);
}

/// The program's run: through a forwarder, which keeps its requests,
/// while the server writes a line for each one it answers.
fn program_round(
    bench: *Bench,
    served: *Served,
    forwarder: *forward.Forwarder,
    round_number: u32,
) Failure!?quiet.Use {
    const arena = bench.arena;
    const paths = &bench.paths;
    try trace_start(bench, served);
    const sample_before = quiet.sample_now();
    const ended_before = quiet.children_ended_ticks();
    const self_before = self_ticks();
    try program_run(
        arena,
        bench.options,
        &served.server,
        forwarder.port,
        &bench.env,
        paths,
        round_number,
    );
    return others_use(arena, sample_before, ended_before, self_before);
}

/// The file of the requests' lines is whole once the server has closed
/// it.
fn trace_stop(bench: *const Bench, served: *Served) Failure!void {
    var answer_buffer: [admin.answer_size_max]u8 = undefined;
    const stopped = admin_ask(&served.server, "stop_trace\n", &answer_buffer);
    if (std.mem.startsWith(u8, stopped, "stopped")) return;
    // The file was full, and the server closed it then.
    if (std.mem.eql(u8, stopped, "error: tracing not active")) return;
    const what = "did not end the file of its requests";
    return answer_refused(&bench.paths, bench.arena, what, stopped);
}

/// One round of one version. What it returns is the arena's. `other` is
/// the version it is held against, when there is one: its requests are
/// played at that version's numbers of connections too
/// (`benchmark_played.zig`, `across`).
pub fn run(
    arena: std.mem.Allocator,
    options: *const Options,
    version: *Version,
    other: ?*const Version,
    round_number: u32,
) Failure!Measured {
    assert(std.fs.path.isAbsolute(options.folder));
    assert(std.fs.path.isAbsolute(options.project));
    assert(std.fs.path.isAbsolute(version.folder));
    assert(options.program.len > 0);
    assert(round_number >= 1);
    if (options.stop.load(.acquire)) return error.Interrupted;

    var bench = try Bench.init(arena, options, version);
    defer bench.paths.delete();

    var served = try bench.serve();
    defer served.stop();

    // The requests kept are the forwarder's memory, a round's at a time:
    // not the arena's, which lasts to the command's end.
    const forwarder = forward.Forwarder.start(std.heap.page_allocator, served.port()) catch |err| {
        command_error.write(stderr, .command_failed, "the benchmark could not listen for the " ++
            "program\n" ++
            "  = saved: nothing is kept; the copies are deleted\n" ++
            "  = cause: {s}\n" ++
            "  = help: run it again\n", .{@errorName(err)}) catch {};
        return error.Refused;
    };
    var forwarder_kept = false;
    defer if (!forwarder_kept) forwarder.deinit();

    const others = try program_round(&bench, &served, forwarder, round_number);
    // Its connections end first: what the server counts from here on is
    // the passes' alone.
    const kept = try forwarder.stop();
    try trace_stop(&bench, &served);
    const recorded = try served.answers();
    const keep = options.keep_round == round_number;
    const said = try said_read(arena, &bench, round_number, kept.requests.len, recorded, keep);
    var failed: u64 = 0;
    for (said.requests_failed) |count| failed += count.count;
    const no_action: ?u64 = if (kept.unkept != null or said.round.full)
        null
    else
        @as(u64, kept.requests.len) -| said.round.requests -| failed;
    const found = try played.rates(.{
        .arena = arena,
        .bench = &bench,
        .kept = &kept,
        .recorded = recorded,
        .levels = &version.levels,
        .other = if (other) |version_other| &version_other.levels else null,
        .round_ns = said.round.duration_us * std.time.ns_per_us,
    }, &served);
    if (keep) {
        assert(version.last == null);
        version.last = .{
            .forwarder = forwarder,
            .kept = kept,
            .sequence = said.sequence,
            .actions = said.round.actions,
            .round_ns = said.round.duration_us * std.time.ns_per_us,
        };
        forwarder_kept = true;
    }
    return .{
        .round = said.round,
        .workers_not_run = said.workers_not_run,
        .requests_failed = said.requests_failed,
        .others = others,
        .no_action = no_action,
        .rates = found,
    };
}

/// Free the requests a version kept of its last round.
pub fn kept_free(version: *Version) void {
    const last = version.last orelse return;
    last.forwarder.deinit();
    version.last = null;
}

/// What an action's requests took, sent by themselves.
pub const Itself = union(enum) {
    timed: struct { half_us: u32, mean_us: u32 },
    untimed: verdict.Untimed,
};

/// Which of the round's requests reached the action at `index`, when
/// their places tell: every request was kept, each reached an action,
/// and no two were with the server at once.
fn itself_order(arena: std.mem.Allocator, last: *const KeptRound, index: usize) !?[]const u32 {
    const sequence = last.sequence orelse return null;
    if (last.kept.unkept != null) return null;
    if (sequence.len != last.kept.requests.len) return null;
    const order = try arena.alloc(u32, last.actions[index].count);
    var count: u32 = 0;
    for (sequence, 0..) |action, place| {
        if (action != index) continue;
        order[count] = @intCast(place);
        count += 1;
    }
    assert(count == order.len);
    return order;
}

/// The requests of the action `name` in the version's last round, sent
/// again by themselves: one after the other on one connection, to a
/// server on a fresh copy of the rows, each with the reference it had,
/// nothing of another action between (the second attack, A1). An action
/// nobody changed is answered slower after a request that took longer,
/// or one that left garbage; here it follows only itself. `untimed`
/// when its requests cannot be told from the others', or are answered
/// otherwise without them: a page only a signed-in visitor gets, a row
/// another action's request made.
pub fn itself(
    arena: std.mem.Allocator,
    options: *const Options,
    version: *Version,
    name: []const u8,
) Failure!Itself {
    assert(name.len > 0);
    const last = &(version.last orelse return .{ .untimed = .order });
    const index = for (last.actions, 0..) |*action, index| {
        if (std.mem.eql(u8, action.name, name)) break index;
    } else return .{ .untimed = .order };
    const recorded = &last.actions[index];
    const order = try itself_order(arena, last, index) orelse return .{ .untimed = .order };

    var bench = try Bench.init(arena, options, version);
    defer bench.paths.delete();

    var served = try bench.serve();
    defer served.stop();

    try trace_start(&bench, &served);
    const sent = try played.once_alone(.{
        .arena = arena,
        .bench = &bench,
        .kept = &last.kept,
        .recorded = &.{},
        .levels = &version.levels,
        .other = null,
        .round_ns = last.round_ns,
    }, served.port(), order);
    try trace_stop(&bench, &served);
    if (sent.given_up or sent.unanswered > 0 or sent.streams > 0) return .{ .untimed = .answers };
    if (try served.failed() > 0) return .{ .untimed = .answers };

    const lines = bench.paths.lines;
    const text = std.fs.cwd().readFileAlloc(arena, lines, requests.file_size_max) catch "";
    const round = requests.read(arena, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.RequestsDamaged => return server_refused(&bench.paths, arena, "wrote a line of " ++
            "a request that cannot be read"),
    };
    // Pair, of the places: only this action answered, as often, and
    // with the statuses it answered the program with.
    if (round.actions.len != 1) return .{ .untimed = .answers };
    const again = &round.actions[0];
    if (!std.mem.eql(u8, again.name, name)) return .{ .untimed = .answers };
    if (again.statuses.len != recorded.statuses.len) return .{ .untimed = .answers };
    for (again.statuses, recorded.statuses) |now, before| {
        if (!std.mem.eql(u8, now.name, before.name)) return .{ .untimed = .answers };
        if (now.count != before.count) return .{ .untimed = .answers };
    }
    assert(again.count == recorded.count);
    return .{ .timed = .{ .half_us = again.half_us, .mean_us = verdict.mean_us(again) } };
}

const testing = std.testing;
const testing_paths = @import("dte/testing/paths.zig");

test "benchmark round: the workers not run, counted from the server's log" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const log =
        "warning(main): this database is a trial (restore --as=trial): it runs no cron\n" ++
        "warning(server): ref=00000000000000000000000000000001: worker .charge_payment " ++
        "(asked for by .create_order): not run, this database is a trial. Its failure " ++
        "action .payment_failed is told \"no_answer\"\n" ++
        "warning(server): ref=00000000000000000000000000000002: worker .send_order_email " ++
        "(asked for by .payment_failed): not run, this database is a trial. Its failure\n" ++
        "warning(server): ref=00000000000000000000000000000003: worker .charge_payment " ++
        "(asked for by .retry_payment): not run, this database is a trial. Its failure\n" ++
        "info(main): a worker .x was not run, this database is a trial\n";
    const counts = try workers_not_run(arena_state.allocator(), log);
    try testing.expectEqual(2, counts.len);
    try testing.expectEqualStrings("charge_payment", counts[0].name);
    try testing.expectEqual(2, counts[0].count);
    try testing.expectEqualStrings("send_order_email", counts[1].name);
    try testing.expectEqual(1, counts[1].count);
    try testing.expectEqual(0, (try workers_not_run(arena_state.allocator(), "")).len);
}

test "benchmark round: the requests the server gave up on, counted from its log" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const log =
        "warning(server): ref=00000000000000000000000000000001: error[no_room]: request " ++
        ".create_order (infrastructure, handle_pending): there was no room\n" ++
        "warning(server): ref=00000000000000000000000000000002: error[no_room]: request " ++
        ".create_order (infrastructure, handle_pending): there was no room\n" ++
        "warning(server): ref=00000000000000000000000000000003: error[handler_threw]: " ++
        "request .get_product (application, handle_pending): it stopped with an error\n" ++
        "warning(server): a request .x was slow\n";
    const counts = try requests_failed(arena_state.allocator(), log);
    try testing.expectEqual(2, counts.len);
    try testing.expectEqualStrings("create_order (no_room)", counts[0].name);
    try testing.expectEqual(2, counts[0].count);
    try testing.expectEqualStrings("get_product (handler_threw)", counts[1].name);
    try testing.expectEqual(1, counts[1].count);
}

fn options_testing(folder: []const u8, stop: *const std.atomic.Value(bool)) Options {
    return .{
        .stop = stop,
        .folder = folder,
        .project = folder,
        .program = &.{"./load"},
        .rows = "/shop.backup",
        .rows_named = "shop.backup",
    };
}

test "benchmark round: only a folder the command made is deleted" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // No process has these ids: they are over the kernel's most, 2^22.
    const temporary = try tmp.dir.realpathAlloc(arena, ".");
    const person = folder_prefix ++ "20261230";
    const left = folder_prefix ++ "20261231";
    try tmp.dir.makePath(person);
    try tmp.dir.writeFile(.{ .sub_path = person ++ "/results.txt", .data = "mine" });
    try folder_mark_new(temporary, try std.fs.path.join(arena, &.{ temporary, left }));
    try tmp.dir.access(left, .{});

    leftovers_remove(arena, temporary);
    try testing.expectError(error.FileNotFound, tmp.dir.access(left, .{}));
    try tmp.dir.access(person ++ "/results.txt", .{});
    const person_path = try std.fs.path.join(arena, &.{ temporary, person });
    folder_delete(person_path);
    try tmp.dir.access(person ++ "/results.txt", .{});
    // Where no folder can be made, that is said, and at once.
    if (builtin.os.tag == .linux) {
        const nowhere = folder_mark_new("/proc/nope", "/proc/nope/" ++ left);
        try testing.expectError(error.FileNotFound, nowhere);
    }
    // Nor is it taken for a run's own.
    const made = folder_mark_new(temporary, person_path);
    try testing.expectError(error.PathAlreadyExists, made);
}

test "benchmark round: the temporary folder, and why TMPDIR is not it" {
    try testing.expectEqualStrings(temporary_default, temporary_folder(null).folder);
    try testing.expectEqual(null, temporary_folder("").unused);
    try testing.expectEqualStrings("/mnt/ssd", temporary_folder("/mnt/ssd/").folder);
    try testing.expectEqual(null, temporary_folder("/mnt/ssd/").unused);
    for ([_][]const u8{ "tmp", "/mnt/my disk" }) |named| {
        try testing.expectEqualStrings(temporary_default, temporary_folder(named).folder);
        try testing.expect(temporary_folder(named).unused != null);
    }
    if (builtin.os.tag != .linux) return;
    var path_buffer: [testing_paths.path_max]u8 = undefined;
    const shared = testing_paths.shared_memory(&path_buffer, 1, .requests);
    try testing.expect(folder_in_memory(std.fs.path.dirname(shared).?));
    try testing.expect(!folder_in_memory("/proc"));
}

test "benchmark round: the migration a backup has and the build has not" {
    try testing.expectEqualStrings(
        "it has migration 3 (add_note), and the build has 2",
        migration_newer("error[database_newer]: new.backup is newer than this build: it has " ++
            "migration 3 (add_note), and the build has 2\n  = saved: nothing was changed\n").?,
    );
    try testing.expectEqual(null, migration_newer("error[not_a_database]: it has migration 3\n"));
    try testing.expectEqual(null, migration_newer(""));
}

test "benchmark round: a full disk is told from what is said, and from its advice" {
    for ([_][]const u8{
        "error[disk_full]: the disk of /small/data has no room for a copy of the database: 83 " ++
            "MB are needed, and 73 MB are free\n  = saved: nothing was changed\n",
        "error[restore_stopped]: the restore stopped\n  = cause: database or disk is full\n",
        "error[create_failed]: a/site.db could not be made\n  = cause: NoSpaceLeft\n",
        "error: the file was not written: NoSpaceLeft",
        "warning(server): the disk of a/site.db is almost full: 60 MB are free. Until 128 MB\n",
    }) |said| {
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expect(disk_full_said(said) != null);
    }
    for ([_][]const u8{
        "",
        "error[not_a_database]: bad.backup is not a database\n",
        "error[restore_stopped]: the restore stopped\n  = cause: AccessDenied\n" ++
            "  = help: if the disk is full, make room on it (`df -h` shows what is free)\n",
    }) |said| {
        errdefer std.debug.print("{s}\n", .{said});
        try testing.expectEqual(null, disk_full_said(said));
    }
}

test "benchmark round: what Ctrl-C ended is stopped, and no failure" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const folder = try tmp.dir.realpathAlloc(arena, ".");
    var stop = std.atomic.Value(bool).init(false);
    const options = options_testing(folder, &stop);
    const version: Version = .{ .folder = folder };
    const paths = try Paths.init(arena, &options, &version);
    const interrupted: u32 = posix.SIG.INT;
    const exited_1: u32 = 1 << 8;
    try program_ended(arena, &options, &paths, 1, 0);
    for ([_]bool{ false, true }) |stopped| {
        const expected: Failure = if (stopped) error.Interrupted else error.Refused;
        stop.store(stopped, .release);
        for ([_]u32{ interrupted, exited_1 }) |status| {
            const ended = program_ended(arena, &options, &paths, 1, status);
            try testing.expectError(expected, ended);
        }
        try testing.expectEqual(expected, copy_refused(&options, &version, ""));
        try testing.expectEqual(expected, server_refused(&paths, arena, "ended as it started"));
    }
}

test "benchmark round: a program that ignores its end is killed, with what it started" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // It says that it ignores the signal, by a file: before that the
    // signal would end it.
    var child = std.process.Child.init(&.{
        "sh",                                                                            "-c",
        "trap '' TERM; sleep 90 & echo $! >id; mv id ready; while :; do sleep 90; done",
    }, testing.allocator);
    child.cwd_dir = tmp.dir;
    child.pgid = 0;
    try child.spawn();
    // Bounded: 60 seconds for a shell to start, on any machine.
    var buffer: [16]u8 = undefined;
    const text = for (0..60 * 1000) |_| {
        break tmp.dir.readFile("ready", &buffer) catch {
            std.time.sleep(std.time.ns_per_ms);
            continue;
        };
    } else return error.TestUnexpectedResult;
    const started = try std.fmt.parseInt(posix.pid_t, std.mem.trim(u8, text, "\n"), 10);
    try testing.expect(process_alive(started));

    program_stop(child.id, 1);
    try testing.expect(!process_alive(child.id));
    // Its own parent, which reaps it, is init's part: it is gone, or dead
    // and not reaped yet.
    for (0..60 * 1000) |_| {
        if (!process_running(started)) break;
        std.time.sleep(std.time.ns_per_ms);
    } else return error.TestUnexpectedResult;
}

/// Alive, and not a dead process that nobody has reaped.
fn process_running(id: posix.pid_t) bool {
    if (!process_alive(id)) return false;
    var path_buffer: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/stat", .{id}) catch unreachable;
    var buffer: [512]u8 = undefined;
    const stat = std.fs.cwd().readFile(path, &buffer) catch return false;
    return std.mem.indexOf(u8, stat, ") Z ") == null;
}

test "benchmark round: a server that does not say its copy is a trial is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var stop = std.atomic.Value(bool).init(false);
    const folder = try tmp.dir.realpathAlloc(arena, ".");
    const options = options_testing(folder, &stop);
    const version: Version = .{ .folder = folder };
    const paths = try Paths.init(arena, &options, &version);
    // What a start says of a trial, and of a site.
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.server_log,
        .data = "warning(main): this database is a trial (restore --as=trial): it runs no\n",
    });
    try trial_check(arena, &paths);
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.server_log,
        .data = "info(main): listening\n",
    });
    try testing.expectError(error.Refused, trial_check(arena, &paths));
    // No log at all is no word that it is a trial.
    try std.fs.cwd().deleteFile(paths.server_log);
    try testing.expectError(error.Refused, trial_check(arena, &paths));
}

test "benchmark round: the last lines of what a program said" {
    try testing.expectEqualStrings("a\nb", last_lines("a\nb\n\n"));
    try testing.expectEqualStrings("", last_lines(""));
    const long = "first line\n" ++ "x" ** (said_size_max - 4) ++ "\nlast";
    const tail = last_lines(long);
    try testing.expect(tail.len <= said_size_max);
    try testing.expect(std.mem.endsWith(u8, tail, "\nlast") or std.mem.eql(u8, tail, "last"));
    try testing.expect(std.mem.indexOf(u8, tail, "first") == null);
}
