//! A worker's own code under `check`: the one place an application
//! talks to the outside, which no step of a test runs (a step only says
//! how the worker ended).
//!
//! Each worker that a test ends is run for real, with the id and the
//! data the test's action gave it and the test's database as it was at
//! that step, in a process that has no network but a stand-in, can write
//! no file of the project's and leaves no process behind
//! (`check_worker_sandbox.zig`). The stand-in fails in six ways, and each
//! is tried twice, in two processes (`check_worker_standin.zig`). What
//! the worker sent and how each case ended is written to `workers.txt`,
//! which is committed like `audit.txt`; two things fail `check`
//! (`check_worker_said.zig`). Nothing here needs a word from the
//! developer.
//!
//! **Which data.** The first step, in the order of the tests' names, that
//! ends the worker: one run of data for each worker (`Runs.step` takes
//! the first and passes the rest). The file names the test, so the choice
//! is in sight; more than one is twelve more runs each, and which others
//! are worth it is not known yet.
//!
//! **When.** Not in every `check`: a worker's code is run again only
//! when it could say something new. That is when `key_of` differs from
//! the run before: any file of the project changed (`Project`: a worker
//! reads files that no import names, a template, a rate), the program
//! that runs it did (`node`), the test that gives it its data, or the
//! id, the data or the time it gives; or when a query the worker made
//! then is answered otherwise by the test's database now (`Kept.fresh`).
//! Else what the run before said is said again from
//! `framework/check/workers/`, word for word: a `check` in which nothing
//! changed reads the project's files and makes a few queries, and starts
//! no process. A clone that has no such folder runs them all.
//!
//! **Where the machine cannot hold the process** (`sandbox.Refusal`),
//! nothing is run with less: one line says why, `workers.txt` is left as
//! it is, and the rest of `check` goes on and is not failed by it.
//!
//! **What reaches the process.** None of the developer's environment
//! (`environment_passed`), and the project's `.env` files are empty for
//! it (`Project.hidden`): no key of a real service is in what it reads.
//! A library that needs one throws, and that is what the file then says.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;
const linux = std.os.linux;

const audit_facts = @import("audit_facts.zig");
const protocol = @import("dte/protocol.zig");
const said = @import("check_worker_said.zig");
const sandbox = @import("check_worker_sandbox.zig");
const standin = @import("check_worker_standin.zig");

/// The list a person reads, beside `audit.txt`.
pub const file_path = "workers.txt";
/// What the run before said of each worker, and what the stand-in needs.
/// Beside the runs' folder, which every `check` empties, and not in it.
const kept_folder = "framework/check/workers";

/// What the kept runs were made by: another, and each worker is run
/// again. To be raised with any change to what the stand-in answers, to
/// the cases, or to what is written of a run.
const kept_version = "kissly worker run 2\n";

const header =
    \\# What each worker's own code did when `kissly check` ran it. Commit this file.
    \\#
    \\# A worker is run with the id and data of the first test that ends it, in a
    \\# process with no network, on a clock nobody waits for. Whatever it sends goes
    \\# to a stand-in that fails in six ways; each is tried twice, in two processes.
    \\#   read       what it asked the test's database
    \\#   sent       each request it sent, in a fixed order (not the order sent)
    \\#   ->         how its run ended when the service did that
    \\#   two tries  whether the second try sent what the first did
    \\# Read each `->`: is that what should happen when the service does this?
    \\# <varies> differed between the two tries, <id> is the id it was given,
    \\# <kept out> a value that may be a secret: only its name is written.
    \\# `check` fails for a worker that does not stop when its timeout has passed, and
    \\# for an idempotency key that is new at each try. The rest is for you to judge.
    \\
    \\
;

/// The most files of a project that are hashed, and the most bytes:
/// the bounds of the SDK's own fingerprint of a project's code
/// (`packages/ts/src/fingerprint.ts`), for the same reason. Past either
/// the workers are run in every `check`, which is slow and never wrong.
const project_files_max = 4096;
const project_bytes_max = 64 * 1024 * 1024;

/// The most `.env` files of a project that are hidden from a worker.
/// What it bounds: the mounts the stand-in makes. Why this number: a
/// project has one, or one for each place it runs. With more, no worker
/// is run: one that is not hidden would break what is promised.
const hidden_max = 64;

/// What is not the project's own, at its top: what is installed, the
/// history, what a build makes (`build_digest` stands for it), the two
/// lists `check` itself writes, and the data of `kissly dev`
/// (`templates/ts/dot-gitignore`).
const project_apart = [_][]const u8{
    "node_modules", ".git", "framework", file_path, "audit.txt",
};
const project_data_prefix = "site.db";

/// The most bytes of a kept run. What it bounds: what a `check` reads
/// into memory for each worker. Why this number: a section is a few
/// dozen lines, and a worker's queries at most 64 of 4 KiB as hex. A
/// larger file is not ours: the worker is run again.
const kept_size_max = 2 * 1024 * 1024;

/// How long the stand-in may take for one worker. What it bounds:
/// `check`, should the stand-in itself never end; its own waits are all
/// bounded, and their sum is under this. Past it the stand-in is killed,
/// and `check` stops with an error: that is a fault of ours.
const standin_limit_ms = standin.tries_count * standin.Case.all.len *
    (standin.load_limit_ms + standin.run_limit_ms + standin.stop_grace_ms + 1000);

/// The variables of `check`'s environment that the workers' process is
/// given, when they are set: where programs are. Nothing else of it but
/// `TMPDIR` (`temporary_folder`): an application's keys are in the rest.
const environment_passed = [_][]const u8{ "PATH", "HOME" };

/// Where files of the moment go: `TMPDIR`, and `/tmp` where `check` has
/// none. The worker is always given one: many machines set none, and what
/// a worker did there would be written otherwise in `workers.txt`, which
/// is to be the same on every machine.
fn temporary_folder() [:0]const u8 {
    const folder = posix.getenv("TMPDIR") orelse return sandbox.shared_temporary;
    return if (folder.len > 0) folder else sandbox.shared_temporary;
}

/// An answer of the test's database to a worker's query.
pub const Answer = union(enum) {
    /// A set of rows, in the wire's format.
    rows: []const u8,
    /// Why it was not run, in the database's words.
    refused: []const u8,
};

/// Asks the test's database as a worker's `db.query` does. `out` holds
/// the rows.
pub const Ask = *const fn (
    context: *anyopaque,
    sql: []const u8,
    parameters: []const u8,
    count: u8,
    all: bool,
    out: []u8,
) Answer;

/// A step of a test that ends a worker.
pub const Step = struct {
    worker: []const u8,
    /// The action its failure runs.
    failure_action: []const u8,
    id: u128,
    /// What the action gave it, as it was sent: JSON.
    data: []const u8,
    /// The same as a test's `given` writes it.
    given: []const u8,
    now_ms: u64,
    /// The worker's `// timeout`.
    timeout_ms: u32,
    context: *anyopaque,
    ask: Ask,
};

const Query = struct {
    all: bool,
    count: u8,
    parameters: []const u8,
    sql: []const u8,
    /// Of its answer.
    hash: u64,
};

/// The workers of one `check`.
pub const Runs = struct {
    /// The suite's: what is said of a worker lives to the end.
    arena: std.mem.Allocator,
    /// How the workers' process is started, from the project's directory.
    command: [:0]const u8,
    /// The project's build (`build_digest` in its project file): its
    /// actions, their statuses and data, and the SDK that made them. A run
    /// that was kept under another is made again.
    build: u128,
    workers: []const audit_facts.Worker,
    sections: []?said.Section,
    /// The test that is played, which the file names.
    test_path: []const u8 = "",
    /// The project's files, read at the first step.
    project: ?Project = null,
    /// The machine cannot hold a process: said once, and no other is
    /// tried.
    refusal: ?sandbox.Refusal = null,
    rows: []u8,

    pub fn init(
        arena: std.mem.Allocator,
        command: []const u8,
        build: u128,
        workers: []const audit_facts.Worker,
    ) !Runs {
        const sections = try arena.alloc(?said.Section, workers.len);
        @memset(sections, null);
        return .{
            .arena = arena,
            .command = try arena.dupeZ(u8, command),
            .build = build,
            .workers = workers,
            .sections = sections,
            .rows = try arena.alloc(u8, protocol.frame_max),
        };
    }

    /// A test ends a worker here. The first such step of a worker is the
    /// one its code is run with; every later one is passed.
    pub fn step(runs: *Runs, ended: *const Step) !void {
        assert(runs.test_path.len > 0);
        const index = for (runs.workers, 0..) |worker, index| {
            if (std.mem.eql(u8, worker.name, ended.worker)) break index;
        } else return;
        if (runs.sections[index] != null) return;
        if (runs.refusal != null) return;

        const arena = runs.arena;
        var id_buffer: [32]u8 = undefined;
        const id = std.fmt.bufPrint(&id_buffer, "{x:0>32}", .{ended.id}) catch unreachable;
        if (runs.project == null) runs.project = try Project.read(arena, std.fs.cwd());
        const project = &runs.project.?;
        if (project.hidden_more) return;
        const key = key_of(runs.command, runs.build, project, runs.test_path, id, ended);
        if (try Kept.read(arena, ended.worker)) |kept| {
            if (kept.fresh(&key, ended, runs.rows)) {
                runs.sections[index] = kept.section;
                return;
            }
        }

        var queries: std.ArrayListUnmanaged(Query) = .empty;
        const outcome = try runs.outcome_of(id, ended, &queries);
        if (outcome.refusal) |refusal| {
            runs.refusal = refusal;
            return;
        }
        var texts: std.ArrayListUnmanaged([]const u8) = .empty;
        for (queries.items) |query| try texts.append(arena, query.sql);
        const sample: said.Sample = .{
            .worker = try arena.dupe(u8, ended.worker),
            .file = runs.workers[index].file,
            .failure_action = ended.failure_action,
            // Without its line: a line that moves says nothing.
            .place = try arena.dupe(u8, runs.test_path),
            .given = try arena.dupe(u8, ended.given),
            .id = try arena.dupe(u8, id),
            .queries = texts.items,
            .folders = try folders_make(arena),
            .printed = try printed_path_of(arena, ended.worker),
        };
        const section = try said.section_make(arena, &sample, &outcome);
        runs.sections[index] = section;
        // One that did not load says nothing of the worker: tried again.
        if (outcome.load_failed != null) return;
        try Kept.write(arena, ended.worker, &key, queries.items, &section);
    }

    /// The file of what a worker printed when its own code was run.
    fn printed_path_of(arena: std.mem.Allocator, worker: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, kept_folder ++ "/{s}.printed", .{worker});
    }

    /// Run the worker in a process held by the stand-in, and answer its
    /// queries from the test's database.
    fn outcome_of(
        runs: *Runs,
        id: []const u8,
        ended: *const Step,
        queries: *std.ArrayListUnmanaged(Query),
    ) !standin.Outcome {
        const arena = runs.arena;
        try std.fs.cwd().makePath(kept_folder);
        const names_path = kept_folder ++ "/resolv.conf";
        try std.fs.cwd().writeFile(.{ .sub_path = names_path, .data = sandbox.names_file });
        const printed_path = try arena.dupeZ(u8, try printed_path_of(arena, ended.worker));
        const environment = try environment_make(arena);

        const to_check = try posix.pipe2(.{ .CLOEXEC = true });
        const from_check = try posix.pipe2(.{ .CLOEXEC = true });
        const options: standin.Options = .{
            .command = runs.command,
            .environment = environment,
            .names_path = names_path,
            .printed_path = printed_path,
            .temporary = temporary_folder(),
            .hidden = runs.project.?.hidden,
            .worker = ended.worker,
            .id = id,
            .data = ended.data,
            .now_ms = ended.now_ms,
            .timeout_ms = ended.timeout_ms,
            .to_check = to_check[1],
            .from_check = from_check[0],
        };
        const pid = try posix.fork();
        if (pid == 0) {
            // Dies with `check`, and so does the process it holds.
            _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), posix.SIG.KILL, 0, 0, 0);
            // A write to a process that has ended is an error to read,
            // and not the end of this one.
            var ignore = std.mem.zeroes(posix.Sigaction);
            ignore.handler = .{ .handler = posix.SIG.IGN };
            posix.sigaction(posix.SIG.PIPE, &ignore, null);
            posix.close(to_check[0]);
            posix.close(from_check[1]);
            standin.serve(&options);
        }
        posix.close(to_check[1]);
        posix.close(from_check[0]);
        defer posix.close(to_check[0]);
        defer posix.close(from_check[1]);
        defer {
            _ = linux.kill(pid, posix.SIG.KILL);
            var status: u32 = 0;
            _ = linux.waitpid(pid, &status, 0);
        }

        // A clock nobody sets, as in `check_worker_standin.zig` (`timer_ms`).
        var timer = try std.time.Timer.start();
        while (true) {
            var fds = [_]posix.pollfd{
                .{ .fd = to_check[0], .events = posix.POLL.IN, .revents = 0 },
            };
            const left = standin_limit_ms -| timer.read() / std.time.ns_per_ms;
            if (left == 0) return error.StandinNeverEnded;
            if (try posix.poll(&fds, @intCast(@min(left, 1000))) == 0) continue;
            var frame_header: [5]u8 = undefined;
            standin.fd_read(to_check[0], &frame_header) catch return error.StandinEnded;
            const length = std.mem.readInt(u32, frame_header[1..5], .little);
            const length_max: u32 = switch (frame_header[0]) {
                standin.frame_done => standin.outcome_size_max,
                else => standin.answer_size_max,
            };
            if (length > length_max) return error.StandinEnded;
            const bytes = try arena.alloc(u8, length);
            standin.fd_read(to_check[0], bytes) catch return error.StandinEnded;
            switch (frame_header[0]) {
                standin.frame_done => return std.json.parseFromSliceLeaky(
                    standin.Outcome,
                    arena,
                    bytes,
                    .{},
                ) catch error.StandinEnded,
                standin.frame_query => {
                    const answer = try runs.query_answer(bytes, ended, queries);
                    var answer_header: [4]u8 = undefined;
                    std.mem.writeInt(u32, &answer_header, @intCast(answer.len), .little);
                    standin.fd_write(from_check[1], &answer_header) catch return error.StandinEnded;
                    standin.fd_write(from_check[1], answer) catch return error.StandinEnded;
                },
                else => return error.StandinEnded,
            }
        }
    }

    /// The line the workers' process is answered with
    /// (`packages/ts/src/worker_run.ts`).
    fn query_answer(
        runs: *Runs,
        line: []const u8,
        ended: *const Step,
        queries: *std.ArrayListUnmanaged(Query),
    ) ![]const u8 {
        const Asked = struct {
            query: struct { mode: []const u8, sql: []const u8, count: u8, params: []const u8 },
        };
        const arena = runs.arena;
        const asked = (std.json.parseFromSliceLeaky(Asked, arena, line, .{}) catch {
            return error.StandinEnded;
        }).query;
        const all = std.mem.eql(u8, asked.mode, "queryAll");
        if (asked.params.len % 2 != 0) return error.StandinEnded;
        const parameters = try arena.alloc(u8, asked.params.len / 2);
        _ = std.fmt.hexToBytes(parameters, asked.params) catch return error.StandinEnded;

        const answer = ended.ask(ended.context, asked.sql, parameters, asked.count, all, runs.rows);
        // Once each: the runs of a worker ask the same.
        const known = for (queries.items) |*query| {
            if (query.all != all or query.count != asked.count) continue;
            if (!std.mem.eql(u8, query.parameters, parameters)) continue;
            if (std.mem.eql(u8, query.sql, asked.sql)) break true;
        } else false;
        if (!known) try queries.append(arena, .{
            .all = all,
            .count = asked.count,
            .parameters = parameters,
            .sql = asked.sql,
            .hash = answer_hash(answer),
        });
        return switch (answer) {
            .rows => |rows| std.fmt.allocPrint(arena, "{{\"answer\":{{\"ok\":true,\"rows\":" ++
                "\"{}\"}}}}", .{std.fmt.fmtSliceHexLower(rows)}),
            .refused => |why| std.fmt.allocPrint(arena, "{{\"answer\":{{\"ok\":false,\"text\":" ++
                "{s}}}}}", .{try std.json.stringifyAlloc(arena, why, .{})}),
        };
    }

    /// Say what the workers' own code came to, and write the file. False
    /// when a worker failed.
    pub fn finish(runs: *Runs, stdout: anytype, stderr: anytype) !bool {
        if (runs.workers.len == 0) return true;
        const env_many = if (runs.project) |*project| project.hidden_more else false;
        const refused: ?[]const u8 = if (runs.refusal) |refusal|
            refusal.words()
        else if (env_many)
            std.fmt.comptimePrint("the project has more than {d} `.env` files, and each " ++
                "would have to be hidden from a worker", .{hidden_max})
        else
            null;
        if (refused) |why| {
            try stderr.print("note: no worker's own code was run, and " ++ file_path ++ " is " ++
                "as it was: {s}. The rest of `check` is not changed by it\n", .{why});
            return true;
        }
        const arena = runs.arena;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        try text.appendSlice(arena, header);
        var ran: u32 = 0;
        var failed: u32 = 0;
        for (runs.workers, runs.sections) |worker, found| {
            const section = found orelse {
                try text.appendSlice(arena, try said.section_unended(arena, worker.name));
                continue;
            };
            ran += 1;
            failed += @intFromBool(section.failures.len > 0);
            try text.appendSlice(arena, section.lines);
            try stdout.writeAll(section.failures);
            try stderr.writeAll(section.notes);
        }
        try file_keep(arena, text.items, stderr);
        if (ran == 0) return true;
        try stdout.print("{d} {s} run on {s} own code, against a service that fails: ", .{
            ran,
            if (ran == 1) "worker" else "workers",
            if (ran == 1) "its" else "their",
        });
        if (failed == 0) {
            try stdout.writeAll("nothing failed (" ++ file_path ++ ")\n");
        } else {
            try stdout.print("{d} failed\n", .{failed});
        }
        return failed == 0;
    }
};

/// Write the list when it is not what the project has, and say so.
fn file_keep(arena: std.mem.Allocator, text: []const u8, stderr: anytype) !void {
    const cwd = std.fs.cwd();
    const before = cwd.readFileAlloc(arena, file_path, kept_size_max) catch |err| switch (err) {
        error.FileNotFound => {
            try cwd.writeFile(.{ .sub_path = file_path, .data = text });
            try stderr.writeAll("note: " ++ file_path ++ " is new: what each worker's own " ++
                "code sent, and how it ended when the service failed. Read it and commit it\n");
            return;
        },
        error.FileTooBig => "",
        else => return err,
    };
    if (std.mem.eql(u8, before, text)) return;
    try cwd.writeFile(.{ .sub_path = file_path, .data = text });
    try stderr.writeAll("note: " ++ file_path ++ " changed: `git diff " ++ file_path ++ "`\n");
}

fn environment_make(arena: std.mem.Allocator) ![]const [*:0]const u8 {
    var environment: std.ArrayListUnmanaged([*:0]const u8) = .empty;
    for (environment_passed) |name| {
        const value = posix.getenv(name) orelse continue;
        try environment.append(arena, try std.fmt.allocPrintZ(arena, "{s}={s}", .{ name, value }));
    }
    const temporary = temporary_folder();
    assert(temporary.len > 0);
    try environment.append(arena, try std.fmt.allocPrintZ(arena, "TMPDIR={s}", .{temporary}));
    assert(environment.items.len <= standin.environment_max);
    return environment.items;
}

comptime {
    // And `TMPDIR`.
    assert(environment_passed.len + 1 <= standin.environment_max);
}

/// The folders of this machine that a worker's words may hold, which
/// the file names otherwise: it is the same on another machine.
fn folders_make(arena: std.mem.Allocator) !said.Folders {
    return .{
        .project = try std.fs.cwd().realpathAlloc(arena, "."),
        .home = posix.getenv("HOME") orelse "",
        .temporary = temporary_folder(),
    };
}

fn answer_hash(answer: Answer) u64 {
    return switch (answer) {
        .rows => |rows| std.hash.Wyhash.hash(1, rows),
        .refused => |why| std.hash.Wyhash.hash(2, why),
    };
}

// --- When a worker is run again ---

const Key = [std.crypto.hash.sha2.Sha256.digest_length]u8;

/// What a run of a worker depends on that is not the database: the
/// project's files, the program that runs them, and what a test gives it.
fn key_of(
    command: []const u8,
    build: u128,
    project: *const Project,
    test_path: []const u8,
    id: []const u8,
    ended: *const Step,
) Key {
    const files = project.digest orelse return random_key();
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(kept_version);
    part(&hash, command);
    part(&hash, std.mem.asBytes(&std.mem.nativeToLittle(u128, build)));
    part(&hash, &files);
    part(&hash, &project.node);
    part(&hash, test_path);
    part(&hash, ended.worker);
    part(&hash, id);
    part(&hash, ended.data);
    part(&hash, ended.given);
    part(&hash, std.mem.asBytes(&std.mem.nativeToLittle(u64, ended.now_ms)));
    part(&hash, std.mem.asBytes(&std.mem.nativeToLittle(u32, ended.timeout_ms)));
    var key: Key = undefined;
    hash.final(&key);
    return key;
}

fn random_key() Key {
    var key: Key = undefined;
    std.crypto.random.bytes(&key);
    return key;
}

/// A part of the key, framed by its length: no two lists of parts give
/// the same bytes.
fn part(hash: *std.crypto.hash.sha2.Sha256, bytes: []const u8) void {
    hash.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, bytes.len)));
    hash.update(bytes);
}

/// The project's files, as a worker's run depends on them.
///
/// All of them, and not those a worker's imports name: a worker reads a
/// template by its path, a rate from a file another file imports under
/// another name, and a run kept over such a change says what is no
/// longer so. A change to any file runs every worker again; that costs
/// seconds, and is never wrong.
const Project = struct {
    /// Of every file's path and bytes, in the order of the paths; null
    /// when the project is past `project_files_max` or
    /// `project_bytes_max`: its workers are run in every `check`.
    digest: ?Key,
    /// Of the program that runs the workers, by where it is, its length
    /// and when it was written: another version is another file.
    node: Key,
    /// The `.env` files, which are empty for a worker, so what they hold
    /// is no part of `digest`.
    hidden: []const [*:0]const u8,
    /// There are more than `hidden_max` of them: no worker is run.
    hidden_more: bool,

    fn read(arena: std.mem.Allocator, root: std.fs.Dir) !Project {
        var walk: Walk = .{ .arena = arena, .root = root };
        try walk.folder("", true);
        var digest: Key = undefined;
        walk.hash.final(&digest);
        return .{
            .digest = if (walk.whole) digest else null,
            .node = node_digest(),
            .hidden = walk.hidden.items,
            .hidden_more = walk.hidden_more,
        };
    }

    const Walk = struct {
        arena: std.mem.Allocator,
        root: std.fs.Dir,
        hash: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
        hidden: std.ArrayListUnmanaged([*:0]const u8) = .empty,
        files: u32 = 0,
        bytes: u64 = 0,
        whole: bool = true,
        hidden_more: bool = false,

        const Entry = struct { name: []const u8, kind: std.fs.Dir.Entry.Kind };

        /// The files of one folder, in the order of their names: the
        /// order a folder is listed in is the file system's.
        fn folder(walk: *Walk, path: []const u8, top: bool) !void {
            const arena = walk.arena;
            var dir = try walk.root.openDir(if (top) "." else path, .{ .iterate = true });
            defer dir.close();

            var entries: std.ArrayListUnmanaged(Entry) = .empty;
            var listed = dir.iterate();
            while (try listed.next()) |entry| {
                if (apart(entry.name, top)) continue;
                try entries.append(arena, .{
                    .name = try arena.dupe(u8, entry.name),
                    .kind = entry.kind,
                });
            }
            std.mem.sort(Entry, entries.items, {}, struct {
                fn before(_: void, a: Entry, b: Entry) bool {
                    return std.mem.lessThan(u8, a.name, b.name);
                }
            }.before);
            for (entries.items) |entry| {
                const below = if (top)
                    entry.name
                else
                    try std.fs.path.join(arena, &.{ path, entry.name });
                switch (entry.kind) {
                    .directory => try walk.folder(below, false),
                    .file => try walk.file(below, entry.name),
                    .sym_link => {
                        // Where it points, and not what is there.
                        var buffer: [std.fs.max_path_bytes]u8 = undefined;
                        const target = walk.root.readLink(below, &buffer) catch "";
                        part(&walk.hash, below);
                        part(&walk.hash, target);
                    },
                    else => {},
                }
            }
        }

        fn file(walk: *Walk, path: []const u8, name: []const u8) !void {
            if (env_file(name)) {
                if (walk.hidden.items.len == hidden_max) {
                    walk.hidden_more = true;
                    return;
                }
                try walk.hidden.append(walk.arena, try walk.arena.dupeZ(u8, path));
                part(&walk.hash, path);
                return;
            }
            // Past a bound the walk goes on, for the `.env` files.
            if (!walk.whole) return;
            const left = project_bytes_max - walk.bytes;
            const bytes = walk.root.readFileAlloc(walk.arena, path, left) catch |err| {
                switch (err) {
                    error.FileTooBig => {
                        walk.whole = false;
                        return;
                    },
                    // Gone since it was listed, or not ours to read: the
                    // worker cannot read it either.
                    else => return,
                }
            };
            walk.files += 1;
            walk.bytes += bytes.len;
            if (walk.files > project_files_max) {
                walk.whole = false;
                return;
            }
            part(&walk.hash, path);
            part(&walk.hash, bytes);
        }
    };

    fn apart(name: []const u8, top: bool) bool {
        if (std.mem.eql(u8, name, "node_modules")) return true;
        if (std.mem.eql(u8, name, ".git")) return true;
        if (!top) return false;
        for (project_apart) |other| if (std.mem.eql(u8, name, other)) return true;
        return std.mem.startsWith(u8, name, project_data_prefix);
    }

    /// `.env`, `.env.local`, `.env.production`.
    fn env_file(name: []const u8) bool {
        return std.mem.eql(u8, name, ".env") or std.mem.startsWith(u8, name, ".env.");
    }

    /// Reads no more than a folder's entry: no process is started to ask
    /// the program its version.
    fn node_digest() Key {
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        var folders = std.mem.tokenizeScalar(u8, posix.getenv("PATH") orelse "", ':');
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        while (folders.next()) |folder_path| {
            const path = std.fmt.bufPrint(&buffer, "{s}/node", .{folder_path}) catch continue;
            const stat = std.fs.cwd().statFile(path) catch continue;
            part(&hash, path);
            part(&hash, std.mem.asBytes(&std.mem.nativeToLittle(u64, stat.size)));
            part(&hash, std.mem.asBytes(&std.mem.nativeToLittle(i128, stat.mtime)));
            break;
        }
        var key: Key = undefined;
        hash.final(&key);
        return key;
    }
};

/// What the run before said of a worker, and what it rested on.
const Kept = struct {
    key: Key,
    queries: []const Query,
    section: said.Section,

    fn path_of(arena: std.mem.Allocator, worker: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, kept_folder ++ "/{s}.run", .{worker});
    }

    /// Null when there is none, or it is not one of ours.
    fn read(arena: std.mem.Allocator, worker: []const u8) !?Kept {
        const path = try path_of(arena, worker);
        const text = std.fs.cwd().readFileAlloc(arena, path, kept_size_max) catch return null;
        return parse(arena, text) catch |err| switch (err) {
            error.OutOfMemory => |oom| return oom,
            error.NotOurs => null,
        };
    }

    fn parse(arena: std.mem.Allocator, text: []const u8) error{ OutOfMemory, NotOurs }!Kept {
        var reader: Lines = .{ .text = text };
        const version = reader.line() orelse return error.NotOurs;
        if (!std.mem.eql(u8, version, kept_version[0 .. kept_version.len - 1])) {
            return error.NotOurs;
        }
        var kept: Kept = .{ .key = undefined, .queries = &.{}, .section = undefined };
        const key_line = reader.line() orelse return error.NotOurs;
        if (!std.mem.startsWith(u8, key_line, "key ")) return error.NotOurs;
        _ = std.fmt.hexToBytes(&kept.key, key_line[4..]) catch return error.NotOurs;
        if (key_line.len != 4 + 2 * kept.key.len) return error.NotOurs;

        var queries: std.ArrayListUnmanaged(Query) = .empty;
        while (reader.peek_prefix("query ")) {
            const query_line = reader.line() orelse return error.NotOurs;
            var words = std.mem.splitScalar(u8, query_line["query ".len..], ' ');
            const mode = words.next() orelse return error.NotOurs;
            const count = words.next() orelse return error.NotOurs;
            const parameters = words.next() orelse return error.NotOurs;
            const hash = words.next() orelse return error.NotOurs;
            const sql = words.next() orelse return error.NotOurs;
            if (words.next() != null) return error.NotOurs;
            try queries.append(arena, .{
                .all = std.mem.eql(u8, mode, "all"),
                .count = std.fmt.parseInt(u8, count, 10) catch return error.NotOurs,
                .parameters = try unhex(arena, parameters),
                .sql = try unhex(arena, sql),
                .hash = std.fmt.parseInt(u64, hash, 16) catch return error.NotOurs,
            });
        }
        kept.queries = queries.items;
        kept.section = .{
            .lines = try reader.block("lines "),
            .failures = try reader.block("failures "),
            .notes = try reader.block("notes "),
        };
        if (reader.at != text.len) return error.NotOurs;
        return kept;
    }

    fn unhex(arena: std.mem.Allocator, text: []const u8) error{ OutOfMemory, NotOurs }![]const u8 {
        if (std.mem.eql(u8, text, "-")) return "";
        if (text.len % 2 != 0) return error.NotOurs;
        const bytes = try arena.alloc(u8, text.len / 2);
        _ = std.fmt.hexToBytes(bytes, text) catch return error.NotOurs;
        return bytes;
    }

    /// Whether a run now would say what this one said: the same key, and
    /// each query it made answered as it was.
    fn fresh(kept: *const Kept, key: *const Key, ended: *const Step, rows: []u8) bool {
        if (!std.mem.eql(u8, &kept.key, key)) return false;
        for (kept.queries) |*query| {
            const answer = ended.ask(
                ended.context,
                query.sql,
                query.parameters,
                query.count,
                query.all,
                rows,
            );
            if (answer_hash(answer) != query.hash) return false;
        }
        return true;
    }

    fn write(
        arena: std.mem.Allocator,
        worker: []const u8,
        key: *const Key,
        queries: []const Query,
        section: *const said.Section,
    ) !void {
        var text: std.ArrayListUnmanaged(u8) = .empty;
        const writer = text.writer(arena);
        try writer.print("{s}key {}\n", .{ kept_version, std.fmt.fmtSliceHexLower(key) });
        for (queries) |*query| {
            try writer.print("query {s} {d} ", .{ if (query.all) "all" else "one", query.count });
            if (query.parameters.len == 0) {
                try writer.writeAll("-");
            } else {
                try writer.print("{}", .{std.fmt.fmtSliceHexLower(query.parameters)});
            }
            try writer.print(" {x} {}\n", .{ query.hash, std.fmt.fmtSliceHexLower(query.sql) });
        }
        try writer.print("lines {d}\n{s}", .{ section.lines.len, section.lines });
        try writer.print("failures {d}\n{s}", .{ section.failures.len, section.failures });
        try writer.print("notes {d}\n{s}", .{ section.notes.len, section.notes });
        // Pair: what is written is read back as it was, or a later
        // `check` would say something else of the same code.
        const back = parse(arena, text.items) catch unreachable;
        assert(std.mem.eql(u8, back.section.lines, section.lines));
        assert(back.queries.len == queries.len);
        try std.fs.cwd().makePath(kept_folder);
        try std.fs.cwd().writeFile(.{ .sub_path = try path_of(arena, worker), .data = text.items });
    }
};

const Lines = struct {
    text: []const u8,
    at: usize = 0,

    fn line(lines: *Lines) ?[]const u8 {
        const rest = lines.text[lines.at..];
        const end = std.mem.indexOfScalar(u8, rest, '\n') orelse return null;
        lines.at += end + 1;
        return rest[0..end];
    }

    fn peek_prefix(lines: *const Lines, prefix: []const u8) bool {
        return std.mem.startsWith(u8, lines.text[lines.at..], prefix);
    }

    /// `<name><bytes>\n`, and then that many bytes.
    fn block(lines: *Lines, name: []const u8) error{NotOurs}![]const u8 {
        const first = lines.line() orelse return error.NotOurs;
        if (!std.mem.startsWith(u8, first, name)) return error.NotOurs;
        const size = std.fmt.parseInt(usize, first[name.len..], 10) catch return error.NotOurs;
        if (size > lines.text.len - lines.at) return error.NotOurs;
        const taken = lines.text[lines.at..][0..size];
        lines.at += size;
        return taken;
    }
};

// --- Tests ---

const testing = std.testing;

fn test_key(project: *const Project, test_path: []const u8, ended: *const Step) Key {
    return key_of("node run", 7, project, test_path, "0" ** 32, ended);
}

test "Project, key_of: a run is made again when anything it rests on is another" {
    var folder = testing.tmpDir(.{ .iterate = true });
    defer folder.cleanup();

    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    try folder.dir.makePath("src/lib");
    try folder.dir.makePath("templates");
    try folder.dir.makePath("node_modules/left");
    try folder.dir.makePath("framework/check");
    try folder.dir.writeFile(.{ .sub_path = "src/charge.ts", .data = "charge" });
    try folder.dir.writeFile(.{ .sub_path = "src/lib/rate.ts", .data = "rate 1" });
    try folder.dir.writeFile(.{ .sub_path = "templates/mail.txt", .data = "Dear" });
    try folder.dir.writeFile(.{ .sub_path = ".env", .data = "KEY=1" });
    try folder.dir.writeFile(.{ .sub_path = "src/.env.local", .data = "KEY=2" });
    var database: TestDatabase = .{ .total = 7 };
    var ended: Step = .{
        .worker = "charge",
        .failure_action = "failed",
        .id = 1,
        .data = "{}",
        .given = "{}",
        .now_ms = 0,
        .timeout_ms = 30_000,
        .context = &database,
        .ask = TestDatabase.ask,
    };
    const first = try Project.read(arena, folder.dir);
    const key = test_key(&first, "tests/a.test", &ended);
    try testing.expectEqualSlices(u8, &key, &test_key(&first, "tests/a.test", &ended));
    try testing.expectEqual(@as(usize, 2), first.hidden.len);
    try testing.expectEqualStrings(".env", std.mem.span(first.hidden[0]));
    try testing.expectEqualStrings("src/.env.local", std.mem.span(first.hidden[1]));

    // Another test, another `given`, another timeout.
    try testing.expect(!std.mem.eql(u8, &key, &test_key(&first, "tests/b.test", &ended)));
    ended.given = "{ }";
    try testing.expect(!std.mem.eql(u8, &key, &test_key(&first, "tests/a.test", &ended)));
    ended.given = "{}";
    ended.timeout_ms = 60_000;
    try testing.expect(!std.mem.eql(u8, &key, &test_key(&first, "tests/a.test", &ended)));
    ended.timeout_ms = 30_000;

    // Another node.
    var other_node = first;
    other_node.node[0] +%= 1;
    try testing.expect(!std.mem.eql(u8, &key, &test_key(&other_node, "tests/a.test", &ended)));

    // What is not the project's own, and what a worker is not given.
    try folder.dir.writeFile(.{ .sub_path = "node_modules/left/index.js", .data = "x" });
    try folder.dir.writeFile(.{ .sub_path = "framework/check/kept", .data = "x" });
    try folder.dir.writeFile(.{ .sub_path = "workers.txt", .data = "x" });
    try folder.dir.writeFile(.{ .sub_path = "audit.txt", .data = "x" });
    try folder.dir.writeFile(.{ .sub_path = "site.db-wal", .data = "x" });
    try folder.dir.writeFile(.{ .sub_path = ".env", .data = "KEY=another" });
    const same = try Project.read(arena, folder.dir);
    try testing.expectEqualSlices(u8, &key, &test_key(&same, "tests/a.test", &ended));

    // A file no import names, one a file imports, a new file, a name.
    const changes = [_]struct { path: []const u8, data: []const u8 }{
        .{ .path = "templates/mail.txt", .data = "Hello" },
        .{ .path = "src/lib/rate.ts", .data = "rate 2" },
        .{ .path = "src/new.ts", .data = "" },
        .{ .path = "tests/a.test", .data = "test: a" },
    };
    var before = key;
    try folder.dir.makePath("tests");
    for (changes) |change| {
        try folder.dir.writeFile(.{ .sub_path = change.path, .data = change.data });
        const changed = try Project.read(arena, folder.dir);
        const after = test_key(&changed, "tests/a.test", &ended);
        try testing.expect(!std.mem.eql(u8, &before, &after));
        before = after;
    }
    try folder.dir.rename("src/new.ts", "src/newer.ts");
    const renamed = try Project.read(arena, folder.dir);
    try testing.expect(!std.mem.eql(u8, &before, &test_key(&renamed, "tests/a.test", &ended)));

    // Past the bound: no key twice, so the worker is run.
    var large = renamed;
    large.digest = null;
    try testing.expect(!large.hidden_more);
    try testing.expect(!std.mem.eql(
        u8,
        &test_key(&large, "tests/a.test", &ended),
        &test_key(&large, "tests/a.test", &ended),
    ));
}

test "Kept: what is written is read back, and what is not ours is not read" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const text = kept_version ++ "key " ++ "ab" ** 32 ++ "\n" ++
        "query one 1 0a0b 1f 53454c454354\n" ++
        "query all 0 - 2 53\n" ++
        "lines 12\nw  sent  x\n\n" ++
        "failures 0\n" ++
        "notes 5\nnote\n";
    const kept = try Kept.parse(arena, text);
    try testing.expectEqual(@as(u8, 0xab), kept.key[31]);
    try testing.expectEqual(@as(usize, 2), kept.queries.len);
    try testing.expectEqualStrings("SELECT", kept.queries[0].sql);
    try testing.expectEqualSlices(u8, &.{ 0x0a, 0x0b }, kept.queries[0].parameters);
    try testing.expect(kept.queries[1].all);
    try testing.expectEqualStrings("", kept.queries[1].parameters);
    try testing.expectEqualStrings("w  sent  x\n\n", kept.section.lines);
    try testing.expectEqualStrings("", kept.section.failures);
    try testing.expectEqualStrings("note\n", kept.section.notes);

    // Another version, a part cut off, more after the end: run again.
    const older = "kissly worker run 1\n" ++ text[20..];
    try testing.expectError(error.NotOurs, Kept.parse(arena, older));
    for (0..text.len) |end| {
        try testing.expectError(error.NotOurs, Kept.parse(arena, text[0..end]));
    }
    try testing.expectError(error.NotOurs, Kept.parse(arena, text ++ "x"));
}

const TestDatabase = struct {
    total: u8,

    fn ask(context: *anyopaque, _: []const u8, _: []const u8, _: u8, _: bool, out: []u8) Answer {
        const database: *TestDatabase = @ptrCast(@alignCast(context));
        out[0] = database.total;
        return .{ .rows = out[0..1] };
    }
};

test "Kept.fresh: run again when the key differs, or a query is answered otherwise" {
    var database: TestDatabase = .{ .total = 7 };
    const ended: Step = .{
        .worker = "charge",
        .failure_action = "failed",
        .id = 1,
        .data = "{}",
        .given = "{}",
        .now_ms = 0,
        .timeout_ms = 30_000,
        .context = &database,
        .ask = TestDatabase.ask,
    };
    var rows: [8]u8 = undefined;
    const key: Key = @splat(1);
    const kept: Kept = .{
        .key = key,
        .queries = &.{.{
            .all = false,
            .count = 0,
            .parameters = "",
            .sql = "SELECT total",
            .hash = answer_hash(.{ .rows = &.{7} }),
        }},
        .section = .{ .lines = "", .failures = "", .notes = "" },
    };
    try testing.expect(kept.fresh(&key, &ended, &rows));
    const other: Key = @splat(2);
    try testing.expect(!kept.fresh(&other, &ended, &rows));
    // The action before now saves another total.
    database.total = 8;
    try testing.expect(!kept.fresh(&key, &ended, &rows));
}
