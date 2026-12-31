//! `kissly benchmark --against=<commit | none> --rows=<backup file | none>
//! --rounds=<n> [--slower=<percent>] -- <program>`: a developer's
//! benchmark of their own application.
//!
//! The load is a program of the developer's, in any language. Ours are
//! the surroundings (`benchmark_round.zig`: our own server on a copy of
//! the rows, as a trial, thrown away after), the measuring (the server
//! times every request by action, `benchmark_requests.zig`) and the
//! comparing (`benchmark_verdict.zig`: an earlier commit's application
//! and this folder's, in turn, on this machine).
//!
//! Here: the command's arguments, the earlier commit's files, the rounds
//! in their order, and what is printed. The builds are `cli.zig`'s.
//! The design and what was ruled: `docs/internal/decision-user-benchmark.md`.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const stdx = @import("stdx");

const command_error = @import("command_error.zig");
const rates = @import("benchmark_rates.zig");
const requests = @import("benchmark_requests.zig");
const quiet = @import("benchmark_quiet.zig");
const round = @import("benchmark_round.zig");
const verdict = @import("benchmark_verdict.zig");

const Grouped = verdict.Grouped;
const Percent = verdict.Percent;

/// How every refusal of the command ends (DESIGN-3, "Refusals").
pub const exit_refused = 2;

/// How many digits of a commit are said.
const commit_digits = 8;

/// The most of `audit.txt` read: `check` writes a line for each rule,
/// query and step of a project of at most 1,000 actions.
const audit_size_max = 16 * 1024 * 1024;

pub const Arguments = struct {
    /// Null: `none`, this version alone.
    against: ?[]const u8,
    /// Null: `none`, empty tables.
    rows: ?[]const u8,
    rounds: u32,
    /// A share of the earlier time: `--slower=10%` is 0.1.
    slower: ?f64,
    program: []const []const u8,
};

pub const Read = union(enum) {
    arguments: Arguments,
    /// `--help`, or `-h`: the flags' reader prints it.
    help,
    /// Said on the writer.
    refused,
};

const example = "kissly benchmark --against=none --rows=none --rounds=3 -- npx tsx " ++
    "benchmarks/afternoon.ts";

/// The arguments after `benchmark`. A refusal is written on `writer`.
pub fn arguments_read(writer: anytype, argv: []const []const u8) !Read {
    var against: ?[]const u8 = null;
    var rows: ?[]const u8 = null;
    var rounds: ?[]const u8 = null;
    var slower: ?[]const u8 = null;
    var program: []const []const u8 = &.{};
    for (argv, 0..) |argument, index| {
        if (std.mem.eql(u8, argument, "--")) {
            program = argv[index + 1 ..];
            break;
        }
        if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) return .help;
        const taken = inline for (.{
            .{ "--against=", &against }, .{ "--rows=", &rows },
            .{ "--rounds=", &rounds },   .{ "--slower=", &slower },
        }) |flag| {
            if (std.mem.startsWith(u8, argument, flag[0]) and flag[1].* == null) {
                flag[1].* = argument[flag[0].len..];
                break true;
            }
        } else false;
        if (taken) continue;
        try command_error.write(writer, .argument_unknown, "`benchmark` does not take `{s}`\n" ++
            "  = saved: nothing was started\n" ++
            "  = help: it takes --against, --rows, --rounds and --slower, each once, then " ++
            "`--` and the program: " ++ example ++ "\n", .{argument});
        return .refused;
    }
    if (against == null or rows == null or rounds == null) {
        try command_error.write(writer, .argument_missing, "`benchmark` needs " ++
            "`--against=<commit | none>`, `--rows=<backup file | none>` and `--rounds=<n>`\n" ++
            "  = saved: nothing was started\n" ++
            "  = help: the first time: " ++ example ++ "\n", .{});
        return .refused;
    }
    if (program.len == 0) {
        try command_error.write(writer, .benchmark_program_missing, "no program was given to " ++
            "send the requests\n" ++
            "  = saved: nothing was started\n" ++
            "  = help: write it after `--`: " ++ example ++ "\n", .{});
        return .refused;
    }
    // An empty variable in a script gives one.
    for ([_][]const u8{ against.?, rows.? }, [_][]const u8{ "--against", "--rows" }) |value, flag| {
        if (value.len > 0) continue;
        try command_error.write(writer, .argument_value, "`{s}` is given nothing\n" ++
            "  = saved: nothing was started\n" ++
            "  = help: --against=<commit | none>, --rows=<backup file | none>: the first time: " ++
            example ++ "\n", .{flag});
        return .refused;
    }
    const rounds_count = try rounds_read(writer, rounds.?) orelse return .refused;
    const slower_share = if (slower) |text|
        try slower_read(writer, text) orelse return .refused
    else
        null;
    return .{ .arguments = .{
        .against = if (std.mem.eql(u8, against.?, "none")) null else against.?,
        .rows = if (std.mem.eql(u8, rows.?, "none")) null else rows.?,
        .rounds = rounds_count,
        .slower = slower_share,
        .program = program,
    } };
}

fn rounds_read(writer: anytype, text: []const u8) !?u32 {
    const count = std.fmt.parseInt(u32, text, 10) catch 0;
    if (count >= 1 and count <= verdict.rounds_max) return count;
    try command_error.write(writer, .argument_value, "`--rounds` is a number from 1 to {d}, " ++
        "and `{s}` is none\n" ++
        "  = saved: nothing was started\n" ++
        "  = help: write --rounds=5: three rounds say only that a version is far slower, " ++
        "two say nothing of it\n", .{ verdict.rounds_max, text });
    return null;
}

/// The most `--slower` takes: ten times the earlier time and more is
/// said with any limit.
const slower_percent_max = 1000;

fn slower_read(writer: anytype, text: []const u8) !?f64 {
    if (std.mem.endsWith(u8, text, "%")) {
        const percent = std.fmt.parseInt(u32, text[0 .. text.len - 1], 10) catch 0;
        if (percent >= 1 and percent <= slower_percent_max) {
            return @as(f64, @floatFromInt(percent)) / 100.0;
        }
    }
    try command_error.write(writer, .argument_value, "`--slower` is a share of the earlier " ++
        "time, from 1% to {d}%, and `{s}` is none\n" ++
        "  = saved: nothing was started\n" ++
        "  = help: write --slower=10%: the command then ends with 1 when an action is over a " ++
        "tenth slower. Never milliseconds\n", .{ slower_percent_max, text });
    return null;
}

// ---------------------------------------------------------------------
// git: the earlier commit.
// ---------------------------------------------------------------------

const Git = struct {
    passed: bool,
    said: []const u8,
    /// What it wrote on standard error: its last lines.
    complained: []const u8 = "",
    /// There is no `git` to run.
    missing: bool = false,
};

/// The folder's own index is asked, whatever index the command was
/// started under: a hook of git's, and our gates, run their programs
/// with `GIT_INDEX_FILE` naming another, and git would read and write
/// that one for any repository (found by the gates: a test's `git add`
/// in a repository of its own failed under them).
fn git(arena: std.mem.Allocator, arguments: []const []const u8) !Git {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    try argv.append(arena, "git");
    try argv.appendSlice(arena, arguments);
    var env = std.process.getEnvMap(arena) catch return error.OutOfMemory;
    env.remove("GIT_INDEX_FILE");
    // Its own words, which are read (`repository_there`) and shown.
    try env.put("LC_ALL", "C");
    const result = std.process.Child.run(.{
        .allocator = arena,
        .argv = argv.items,
        .env_map = &env,
        .max_output_bytes = audit_size_max,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => return .{ .passed = false, .said = "", .missing = true },
        else => return .{ .passed = false, .said = "", .complained = @errorName(err) },
    };
    return .{
        .passed = result.term == .Exited and result.term.Exited == 0,
        .said = std.mem.trimRight(u8, result.stdout, "\n"),
        .complained = round.last_lines(result.stderr),
    };
}

pub const Commit = struct {
    /// All its digits.
    id: []const u8,
    /// The project's folder in its repository, with a slash at its end;
    /// empty when the project is the repository.
    prefix: []const u8,

    pub fn short(commit: *const Commit) []const u8 {
        return commit.id[0..commit_digits];
    }
};

/// Whether the project's folder is not as its last commit has it: a file
/// changed, or one that git does not know and is not told to ignore. The
/// version timed is then no commit's. False without git.
pub fn uncommitted(arena: std.mem.Allocator) !bool {
    // No lock of the repository is taken: the person may be using it.
    const status = try git(arena, &.{ "--no-optional-locks", "status", "--porcelain", "--", "." });
    return status.passed and status.said.len > 0;
}

/// The commit the folder is at, all its digits. Null without git, and in
/// a repository with no commit.
pub fn head_read(arena: std.mem.Allocator) !?[]const u8 {
    const head = try git(arena, &.{ "rev-parse", "--verify", "--quiet", "HEAD" });
    if (!head.passed or head.said.len != 40) return null;
    return head.said;
}

/// Whether git works in this folder, asked before a commit is looked for:
/// what is wrong with git or the folder is no fault of the commit's name.
/// Said when it does not.
fn repository_there(arena: std.mem.Allocator, writer: anytype) !bool {
    const inside = try git(arena, &.{ "rev-parse", "--git-dir" });
    if (inside.passed) return true;
    if (inside.missing) {
        try command_error.write(writer, .benchmark_commit_unknown, "--against names a commit, " ++
            "and there is no `git` here to read it with\n" ++
            "  = saved: nothing was started\n" ++
            "  = help: install git, or open the terminal where it is installed. " ++
            "--against=none times this version alone\n", .{});
    } else if (std.mem.indexOf(u8, inside.complained, "not a git repository") != null) {
        try command_error.write(writer, .benchmark_commit_unknown, "--against names a commit, " ++
            "and this folder is in no git repository\n" ++
            "  = saved: nothing was started\n" ++
            "  = cause: {s}\n" ++
            "  = help: `git init`, and a commit of what is here, is what a later version is " ++
            "held against. " ++
            "--against=none times this version alone\n", .{inside.complained});
    } else {
        try command_error.write(writer, .benchmark_commit_unknown, "--against names a commit, " ++
            "and git refuses this folder\n" ++
            "  = saved: nothing was started\n" ++
            "  = cause: {s}\n" ++
            "  = help: do what git says there, and give the command again. " ++
            "--against=none times this version alone\n", .{
            if (inside.complained.len == 0) "git said nothing" else inside.complained,
        });
    }
    return false;
}

/// The commit `--against` names, of the repository this folder is in.
/// Refused, and said, when it is none, or has not the project's folder.
pub fn commit_read(arena: std.mem.Allocator, writer: anytype, named: []const u8) !?Commit {
    assert(named.len > 0);
    if (!try repository_there(arena, writer)) return null;
    // A name that begins as a flag is none: git would read it as one.
    const verify = try std.fmt.allocPrint(arena, "{s}^{{commit}}", .{named});
    const found: Git = if (named[0] == '-')
        .{ .passed = false, .said = "" }
    else
        try git(arena, &.{ "rev-parse", "--verify", "--quiet", verify });
    if (found.passed and found.said.len == 40) {
        const prefix = try git(arena, &.{ "rev-parse", "--show-prefix" });
        if (prefix.passed) {
            const commit: Commit = .{ .id = found.said, .prefix = prefix.said };
            if (prefix.said.len == 0) return commit;
            const tree = try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit.id, commit.prefix });
            const there = try git(arena, &.{ "rev-parse", "--verify", "--quiet", tree });
            if (there.passed) return commit;
            try command_error.write(writer, .benchmark_commit_unknown, "--against names `{s}`, " ++
                "and {s} was not there at {s}\n" ++
                "  = saved: nothing was started\n" ++
                "  = help: take a later commit: `git log --oneline -- .` shows those that " ++
                "changed this folder\n", .{ named, commit.prefix, commit.short() });
            return null;
        }
    }
    try command_error.write(writer, .benchmark_commit_unknown, "--against names `{s}`, which " ++
        "is no commit of this folder\n" ++
        "  = saved: nothing was started\n" ++
        "  = help: take one from `git log --oneline`, or write --against=none for this " ++
        "version alone\n", .{named});
    return null;
}

/// The index of an export, in the folder it is written to: git writes
/// what it has checked out there, and never in the person's own index.
const export_index = ".benchmark-index";

/// The commit's files of the project, every one, written into `folder`,
/// which is made. False when git could not: `said` is why. Not by `git
/// archive`, which leaves out what `.gitattributes` calls `export-ignore`:
/// a file a project does not publish is one it may need to be built.
pub fn commit_export(
    arena: std.mem.Allocator,
    commit: *const Commit,
    folder: []const u8,
) !Git {
    assert(std.fs.path.isAbsolute(folder));
    try std.fs.cwd().makePath(folder);
    // The project's own folder of the commit, as a tree: its files are
    // written with no folder above them.
    const tree = try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit.id, commit.prefix });
    // `folder` is the work tree, and its index is its own. No hook of the
    // repository runs, and nothing is written beside its index
    // (`splitIndex`).
    const script = "set -e; GIT_DIR=$(git rev-parse --absolute-git-dir); cd \"$2\"; " ++
        "export GIT_DIR GIT_WORK_TREE=\"$2\" GIT_INDEX_FILE=\"$2/$3\"; " ++
        "own() { git -c core.hooksPath=/dev/null -c core.splitIndex=false " ++
        "-c core.fsmonitor=false \"$@\"; }; " ++
        "own read-tree \"$1\"; own checkout-index --all --force; rm \"$3\"";
    const result = std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ "sh", "-c", script, "sh", tree, folder, export_index },
        .max_output_bytes = 64 * 1024,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .passed = false, .said = @errorName(err) },
    };
    const passed = result.term == .Exited and result.term.Exited == 0;
    return .{ .passed = passed, .said = round.last_lines(result.stderr) };
}

/// The built servers of earlier commits that are kept in the cache
/// (`<cache>/benchmark/`), the one in use among them. A build is about
/// 60 MB (measured on the example, 2026-12-29) and a minute; a developer
/// holds a change against one or two commits (the last release, the
/// branch it left), and a script against one. Four: 240 MB at the most,
/// and the next commit to compare with costs its minute once. Past it the
/// one used longest ago is deleted. Nobody checks more: the folder is
/// the benchmark's own, and it is trimmed at every run with `--against`.
pub const earlier_builds_max = 4;

/// In an earlier build's folder: written when its build passed, and
/// written again at each use, so its time says when it was last used.
pub const earlier_mark = ".benchmark-built";

/// How long a run waits for another that is building the same commit, or
/// deleting it: a build is about a minute, and three on a slow machine
/// with its packages to install.
const earlier_wait_seconds = 10 * 60;
/// Past it, that it waits is said.
const earlier_silent_ms = 1000;
const earlier_poll_ms = 50;

/// The lock of an earlier build, on an empty file beside its folder. A
/// run holds it shared for as long as it runs that build, and alone to
/// build it; the trim deletes a build only when it has it alone. It is
/// flock(2)'s: gone with the process, however that ended. The files are
/// never deleted: a run that waits on one would have the lock of a file
/// that is not there. They hold no byte.
pub const EarlierLock = struct {
    file: std.fs.File,

    pub fn open(arena: std.mem.Allocator, folder: []const u8) !EarlierLock {
        assert(std.fs.path.isAbsolute(folder));
        const path = try std.fmt.allocPrint(arena, "{s}.lock", .{folder});
        try std.fs.cwd().makePath(std.fs.path.dirname(path).?);
        return .{ .file = try std.fs.cwd().createFile(path, .{ .truncate = false }) };
    }

    pub fn close(lock: EarlierLock) void {
        lock.file.close();
    }

    /// Wait until it is had, `shared` or alone. What was held of it
    /// before may be another's for a moment in between: what was read
    /// under it is read again.
    pub fn take(
        lock: EarlierLock,
        how: std.fs.File.Lock,
        commit: *const Commit,
        stop: *const std.atomic.Value(bool),
    ) !void {
        assert(how != .none);
        const polls_max = earlier_wait_seconds * std.time.ms_per_s / earlier_poll_ms;
        for (0..polls_max) |poll| {
            if (stop.load(.acquire)) return error.Interrupted;
            if (try lock.file.tryLock(how)) return;
            if (poll == earlier_silent_ms / earlier_poll_ms) {
                stderr.print("another `kissly benchmark` is building the application as it " ++
                    "was at {s}: waiting for it\n", .{commit.short()}) catch {};
            }
            std.time.sleep(earlier_poll_ms * std.time.ns_per_ms);
        }
        command_error.write(stderr, .command_failed, "another `kissly benchmark` is building " ++
            "the application as it was at {s}, and did not end in {d} minutes\n" ++
            "  = saved: nothing was measured\n" ++
            "  = help: stop it, or wait for it to end, and give the command again\n", .{
            commit.short(), earlier_wait_seconds / 60,
        }) catch {};
        return error.Refused;
    }
};

/// Delete the earlier builds past `earlier_builds_max`, those used
/// longest ago first; never the one at `keep`, nor one that another run
/// is using or building, which has its lock (`EarlierLock`). Only folders the
/// benchmark made are looked at: in `builds`, its own folder of the
/// cache, and named by a commit's 40 digits. One that has no mark (its
/// build failed or was killed) counts as never used.
pub fn earlier_builds_trim(arena: std.mem.Allocator, builds: []const u8, keep: []const u8) !void {
    assert(std.fs.path.isAbsolute(builds));
    assert(std.mem.eql(u8, std.fs.path.dirname(keep).?, builds));
    const Build = struct { name: []const u8, used: i128 };
    var found: std.ArrayListUnmanaged(Build) = .empty;
    var dir = std.fs.cwd().openDir(builds, .{ .iterate = true }) catch return;
    defer dir.close();

    var entries = dir.iterate();
    // Bounded by the folder: `earlier_builds_max` builds, those in use,
    // and an empty lock's file for each commit ever compared with.
    while (try entries.next()) |entry| {
        if (entry.kind != .directory) continue;
        if (!earlier_named(entry.name)) continue;
        if (std.mem.eql(u8, entry.name, std.fs.path.basename(keep))) continue;
        const mark = try std.fs.path.join(arena, &.{ entry.name, earlier_mark });
        const used = if (dir.statFile(mark)) |stat| stat.mtime else |_| 0;
        try found.append(arena, .{ .name = try arena.dupe(u8, entry.name), .used = used });
    }
    const less = struct {
        fn less(_: void, a: Build, b: Build) bool {
            return a.used > b.used;
        }
    }.less;
    std.mem.sort(Build, found.items, {}, less);
    // The one in use is one of the kept.
    const kept_others = earlier_builds_max - 1;
    if (found.items.len <= kept_others) return;
    for (found.items[kept_others..]) |build| {
        assert(earlier_named(build.name));
        const folder = try std.fs.path.join(arena, &.{ builds, build.name });
        const lock = EarlierLock.open(arena, folder) catch continue;
        defer lock.close();

        if (!(lock.file.tryLock(.exclusive) catch false)) continue;
        dir.deleteTree(build.name) catch {};
    }
}

/// Whether a folder's name is one the benchmark gives an earlier build:
/// the commit's 40 hex digits, then `-`.
fn earlier_named(name: []const u8) bool {
    if (name.len < 41 or name[40] != '-') return false;
    for (name[0..40]) |digit| {
        if (!std.ascii.isHex(digit)) return false;
    }
    return true;
}

/// What a build that failed said first: from its first line that begins
/// `error` to the end, or its last lines when none does.
pub fn build_error_first(said: []const u8) []const u8 {
    const whole = std.mem.trimRight(u8, said, "\n ");
    var start: usize = 0;
    // Bounded by the lines of what the build said.
    while (start < whole.len) {
        if (std.mem.startsWith(u8, whole[start..], "error")) {
            const rest = whole[start..];
            const tail = round.last_lines(rest);
            // Its first lines, when all of it is too much to say.
            if (tail.len == rest.len) return rest;
            return rest[0..tail.len];
        }
        start = (std.mem.indexOfScalarPos(u8, whole, start, '\n') orelse break) + 1;
    }
    return round.last_lines(whole);
}

/// The word of the program that names a file of the project which git
/// keeps, and whether it is as it was at the commit. Null: no word does.
fn program_file(
    arena: std.mem.Allocator,
    commit: *const Commit,
    program: []const []const u8,
) !?struct { name: []const u8, same: bool } {
    for (program) |word| {
        if (word.len == 0 or word[0] == '-') continue;
        std.fs.cwd().access(word, .{}) catch continue;
        const listed = try git(arena, &.{ "ls-files", "--error-unmatch", "--", word });
        if (!listed.passed) continue;
        const same = try git(arena, &.{ "diff", "--quiet", commit.id, "--", word });
        return .{ .name = word, .same = same.passed };
    }
    return null;
}

// ---------------------------------------------------------------------
// audit.txt: how a slower action's queries find their rows.
// ---------------------------------------------------------------------

const Query = struct {
    /// The action and the query's name, as the list has them.
    key: []const u8,
    how: []const u8,
};

/// One `query` line of `audit.txt` (`check_audit.zig`): its columns are
/// two spaces or more apart.
fn query_read(line: []const u8) ?Query {
    if (!std.mem.startsWith(u8, line, "query ")) return null;
    var columns = std.mem.tokenizeSequence(u8, line["query".len..], "  ");
    const key = std.mem.trim(u8, columns.next() orelse return null, " ");
    _ = columns.next() orelse return null;
    const how = std.mem.trim(u8, columns.next() orelse return null, " ");
    if (key.len == 0 or how.len == 0) return null;
    return .{ .key = key, .how = how };
}

/// What changed in how the action's queries find their rows, between
/// two lists: the first query, by the list's order, whose line is
/// another, as `<now>, was: <before>`. Null when none is.
pub fn audit_changed(
    arena: std.mem.Allocator,
    action: []const u8,
    now: []const u8,
    was: []const u8,
) !?[]const u8 {
    // Bounded: the lines of two lists of at most `audit_size_max` each.
    var lines = std.mem.splitScalar(u8, now, '\n');
    while (lines.next()) |line| {
        const query = query_read(line) orelse continue;
        if (!std.mem.startsWith(u8, query.key, action)) continue;
        if (query.key.len > action.len and query.key[action.len] != ' ') continue;
        var before: ?[]const u8 = null;
        var lines_was = std.mem.splitScalar(u8, was, '\n');
        while (lines_was.next()) |line_was| {
            const query_was = query_read(line_was) orelse continue;
            if (std.mem.eql(u8, query_was.key, query.key)) before = query_was.how;
        }
        if (before) |how| {
            if (std.mem.eql(u8, how, query.how)) continue;
            return try std.fmt.allocPrint(arena, "{s}, was: {s}", .{ query.how, how });
        }
        return try std.fmt.allocPrint(arena, "{s}, was: no such query", .{query.how});
    }
    return null;
}

// ---------------------------------------------------------------------
// The rounds.
// ---------------------------------------------------------------------

pub const Plan = struct {
    arguments: Arguments,
    /// The developer's project, whole from the root.
    project: []const u8,
    commit: ?Commit,
    /// This version's build, from the project's folder.
    build: []const u8,
    /// The commit the folder was at before the build, all its digits, and
    /// whether the folder had changes that commit has not: what was timed.
    head: ?[]const u8,
    changed: bool,
    /// The earlier commit's application, built: null with no commit.
    earlier: ?[]const u8,
    /// This program's version, as it is said.
    release: []const u8,
    stop: *const std.atomic.Value(bool),
};

const Measured = struct {
    /// A round of each, in the rounds' order.
    now: []round.Measured,
    was: ?[]round.Measured,
    /// What each action that was slower in the program took sent by
    /// itself (`itself_run`).
    itself: []const ItselfFound = &.{},
};

const ItselfFound = struct {
    action: []const u8,
    found: verdict.Itself,
};

/// Every round: the earlier version and this one in turn, the one that
/// goes first changing with each round, so that neither is always the
/// one measured on a machine the other warmed.
fn rounds_run(arena: std.mem.Allocator, plan: *const Plan, folder: []const u8) !Measured {
    const rows: ?[]const u8 = if (plan.arguments.rows) |named|
        std.fs.cwd().realpathAlloc(arena, named) catch |err| {
            command_error.write(stderr, .benchmark_rows_unreadable, "--rows names {s}, which " ++
                "is no backup of a database\n" ++
                "  --> {s}\n" ++
                "  = saved: nothing was started\n" ++
                "  = cause: {s}\n" ++
                "  = help: make one with `kissly backup --data=<folder> {s}`, or write " ++
                "--rows=none for empty tables\n", .{
                named, named, @errorName(err), named,
            }) catch {};
            return error.Refused;
        }
    else
        null;
    const options: round.Options = .{
        .stop = plan.stop,
        .folder = folder,
        .project = plan.project,
        .program = plan.arguments.program,
        .rows = rows,
        .rows_named = plan.arguments.rows orelse "none",
        // One round gives no verdict, and so nothing to time again.
        .keep_round = if (plan.earlier != null and plan.arguments.rounds > 1)
            plan.arguments.rounds
        else
            0,
    };
    var now_version: round.Version = .{
        .folder = plan.project,
        .build = plan.build,
    };
    var was_version: round.Version = .{ .folder = plan.earlier orelse plan.project };
    defer round.kept_free(&now_version);
    defer round.kept_free(&was_version);

    const count = plan.arguments.rounds;
    var timer = std.time.Timer.start() catch @panic("clock unavailable");
    var measured: Measured = .{
        .now = try arena.alloc(round.Measured, count),
        .was = if (plan.earlier == null) null else try arena.alloc(round.Measured, count),
    };
    if (measured.was != null) {
        // Each version once, not counted: it finds at how many
        // connections its requests are played (`benchmark_played.zig`).
        // In a counted round the one that went first would be played at
        // its own number alone, and the other at both.
        _ = try round.run(arena, &options, &was_version, null, 1);
        _ = try round.run(arena, &options, &now_version, null, 1);
        stderr.writeAll("the connections are found: a run of each version, not counted\n") catch {};
        // A counted round is a run of each too.
        took_write(timer.read() * count);
    }
    const now = &now_version;
    const earlier = &was_version;
    const was_other: ?*const round.Version = if (measured.was == null) null else earlier;
    for (0..count) |index| {
        const number: u32 = @intCast(index + 1);
        const earlier_first = index % 2 == 0;
        if (measured.was) |was| {
            if (earlier_first) was[index] = try round.run(arena, &options, earlier, now, number);
        }
        measured.now[index] = try round.run(arena, &options, now, was_other, number);
        if (measured.was) |was| {
            if (!earlier_first) was[index] = try round.run(arena, &options, earlier, now, number);
        }
        stderr.print("round {d} of {d} done\n", .{ number, count }) catch {};
        const first_alone = measured.was == null and index == 0;
        if (first_alone and count > 1) took_write(timer.read() * (count - 1));
    }
    if (measured.was != null) try itself_run(arena, &options, now, earlier, &measured);
    return measured;
}

/// How long the rest will take, by what the first run took: said once,
/// since a program of a quarter of an hour is else waited for blind
/// (the second attack, A6). The first run finds the connections too, so
/// it is the longest.
fn took_write(rest_ns: u64) void {
    const minutes = (rest_ns + 30 * std.time.ns_per_s) / std.time.ns_per_min;
    if (minutes < 2) return;
    stderr.print("about {d} minutes more, by the first run\n", .{minutes}) catch {};
}

/// Each action the rounds say is slower, timed again by itself: its
/// own requests of the last round, a round of each version in turn, as
/// many rounds as were counted, held to the same rule
/// (`verdict.by_itself`). Bounded by the actions and the rounds.
fn itself_run(
    arena: std.mem.Allocator,
    options: *const round.Options,
    now: *round.Version,
    earlier: *round.Version,
    measured: *Measured,
) !void {
    assert(measured.was != null);
    assert(measured.itself.len == 0);
    var found: std.ArrayListUnmanaged(ItselfFound) = .empty;
    for (try rows_of(arena, measured)) |row| {
        if (row.verdict != .slower or row.whole) continue;
        stderr.print("{s} is slower in your program: its requests are timed by themselves\n", .{
            row.action,
        }) catch {};
        try found.append(arena, .{
            .action = row.action,
            .found = try itself_time(arena, options, now, earlier, row.action, measured.now.len),
        });
    }
    measured.itself = found.items;
}

fn itself_time(
    arena: std.mem.Allocator,
    options: *const round.Options,
    now: *round.Version,
    earlier: *round.Version,
    name: []const u8,
    rounds: usize,
) !verdict.Itself {
    assert(rounds > 1);
    assert(rounds <= verdict.rounds_max);
    // Half and mean, of this version and the earlier one, by round.
    const times = try arena.alloc([4]u32, rounds);
    for (times, 0..) |*time, index| {
        // In turn, as the rounds: neither is always the one that goes
        // first.
        const versions: [2]*round.Version = if (index % 2 == 0)
            .{ earlier, now }
        else
            .{ now, earlier };
        for (versions) |version| {
            const place: usize = if (version == now) 0 else 2;
            switch (try round.itself(arena, options, version, name)) {
                .untimed => |why| return .{ .untimed = why },
                .timed => |timed| {
                    time[place] = timed.half_us;
                    time[place + 1] = timed.mean_us;
                },
            }
        }
    }
    const columns = try arena.alloc(u32, rounds * 4);
    for (times, 0..) |time, index| {
        for (time, 0..) |value, column| columns[column * rounds + index] = value;
    }
    return .{ .timed = .{
        .now_half = columns[0..rounds],
        .now_mean = columns[rounds..][0..rounds],
        .was_half = columns[2 * rounds ..][0..rounds],
        .was_mean = columns[3 * rounds ..][0..rounds],
    } };
}

const stderr = std.io.getStdErr().writer();

/// The rounds of one version as the table reads them: one action's.
fn action_rounds(
    arena: std.mem.Allocator,
    measured: []const round.Measured,
    name: []const u8,
) !verdict.Rounds {
    const found = try arena.alloc(?*const requests.Action, measured.len);
    for (found, measured) |*action, *one| action.* = one.round.action(name);
    return found;
}

/// Every action either version was asked for, by name, once.
fn action_names(arena: std.mem.Allocator, measured: *const Measured) ![]const []const u8 {
    var names: std.StringArrayHashMapUnmanaged(void) = .empty;
    for ([_]?[]const round.Measured{ measured.now, measured.was }) |version| {
        for (version orelse continue) |*one| {
            for (one.round.actions) |*action| try names.put(arena, action.name, {});
        }
    }
    const sorted = try arena.dupe([]const u8, names.keys());
    std.mem.sort([]const u8, sorted, {}, name_before);
    return sorted;
}

fn name_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Why no action of these rounds is judged: the two versions were not
/// given the same requests (ruling 3, held for the round: a version
/// asked for less answers the rest in another time), or requests failed.
fn round_reason(
    arena: std.mem.Allocator,
    measured: *const Measured,
    names: []const []const u8,
) !?verdict.Reason {
    const was = measured.was orelse return null;
    assert(was.len == measured.now.len);
    for (names) |name| {
        const now_rounds = try action_rounds(arena, measured.now, name);
        const was_rounds = try action_rounds(arena, was, name);
        for (now_rounds, was_rounds) |now_action, was_action| {
            const now_count = if (now_action) |action| action.count else 0;
            const was_count = if (was_action) |action| action.count else 0;
            if (now_count == was_count) continue;
            return .{ .given_differ = .{ .action = name, .now = now_count, .was = was_count } };
        }
    }
    var failed = false;
    for (measured.now, was) |*now_one, *was_one| {
        failed = failed or now_one.requests_failed.len > 0 or was_one.requests_failed.len > 0;
        const now_count = now_one.no_action orelse continue;
        const was_count = was_one.no_action orelse continue;
        if (now_count == was_count) continue;
        return .{ .given_differ = .{
            .action = "",
            .now = @intCast(@min(now_count, std.math.maxInt(u32))),
            .was = @intCast(@min(was_count, std.math.maxInt(u32))),
        } };
    }
    return if (failed) .failed else null;
}

/// What a request cost the server in each round, in nanoseconds.
fn whole_times(arena: std.mem.Allocator, measured: []const round.Measured) ![]const u32 {
    const times = try arena.alloc(u32, measured.len);
    for (times, measured) |*time, *one| {
        assert(one.round.requests > 0);
        const each = one.round.busy_us * std.time.ns_per_us / one.round.requests;
        time.* = @intCast(@min(each, std.math.maxInt(u32)));
    }
    return times;
}

/// The row of all actions together, when an action's times hold the
/// wait behind other requests: the version is judged as a whole, and no
/// action is named. Null when every action's times are its own.
fn whole_row(
    arena: std.mem.Allocator,
    measured: *const Measured,
    rows: []const verdict.Row,
    given: ?verdict.Reason,
) !?verdict.Row {
    var waited = false;
    var fewest: u32 = std.math.maxInt(u32);
    for ([_]?[]const round.Measured{ measured.now, measured.was }) |version| {
        for (version orelse continue) |*one| {
            fewest = @min(fewest, one.round.requests);
            // Some of an action's requests were not alone: their times
            // are in its slow end and its mean, and in no half (A2).
            for (one.round.actions) |*action| waited = waited or action.alone < action.count;
        }
    }
    if (!waited) return null;
    var reason = given;
    // An action whose answers are not the same did other work.
    for (rows) |row| {
        if (reason != null) break;
        switch (row.reason orelse continue) {
            .answers_differ, .bytes_differ => reason = row.reason,
            else => {},
        }
    }
    if (reason == null and fewest < verdict.requests_min) reason = .{ .few = fewest };
    const was = if (measured.was) |was| try whole_times(arena, was) else null;
    return verdict.whole(try whole_times(arena, measured.now), was, reason);
}

/// Under the row of all together.
const whole_advice = "            requests were with the server side by side, and a time then " ++
    "holds the wait\n" ++
    "            behind another: this line names no action. Run the program with one " ++
    "connection\n";

/// The table's rows: an action of this version against the earlier
/// one's, or alone, and all together when no action can be named. An
/// action only the earlier version answered has a row too.
fn rows_of(arena: std.mem.Allocator, measured: *const Measured) ![]verdict.Row {
    var rows: std.ArrayListUnmanaged(verdict.Row) = .empty;
    const names = try action_names(arena, measured);
    const given = try round_reason(arena, measured, names);
    for (names) |name| {
        const now = try action_rounds(arena, measured.now, name);
        if (measured.was) |was| {
            const earlier = try action_rounds(arena, was, name);
            var row = verdict.judge(name, now, earlier, given);
            for (measured.itself) |*itself| {
                if (row.verdict != .slower) break;
                if (std.mem.eql(u8, itself.action, name)) verdict.by_itself(&row, itself.found);
            }
            try rows.append(arena, row);
        } else {
            try rows.append(arena, verdict.alone(name, now));
        }
    }
    if (try whole_row(arena, measured, rows.items, given)) |row| try rows.append(arena, row);
    return rows.items;
}

/// Under each slower action, what `audit.txt` says of its queries now
/// and said at the commit. Nothing when either list is not there: `check`
/// writes it, and a project need not keep it.
fn audit_fill(arena: std.mem.Allocator, plan: *const Plan, rows: []verdict.Row) !void {
    const commit = plan.commit orelse return;
    const now = std.fs.cwd().readFileAlloc(arena, "audit.txt", audit_size_max) catch return;
    const path = try std.fmt.allocPrint(arena, "{s}:{s}audit.txt", .{ commit.id, commit.prefix });
    const was = try git(arena, &.{ "show", path });
    if (!was.passed) return;
    for (rows) |*row| {
        if (row.verdict != .slower) continue;
        row.audit = try audit_changed(arena, row.action, now, was.said);
    }
}

fn middle_u64(arena: std.mem.Allocator, values: []const u64) !u64 {
    assert(values.len > 0);
    const sorted = try arena.dupe(u64, values);
    std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
    return sorted[sorted.len / 2];
}

/// The lines above the table.
fn header_write(
    arena: std.mem.Allocator,
    writer: anytype,
    plan: *const Plan,
    measured: *const Measured,
    varies: ?verdict.Varies,
) !void {
    const arguments = &plan.arguments;
    try writer.print("kissly benchmark: `{s}`, a program of yours\n", .{
        try std.mem.join(arena, " ", arguments.program),
    });
    if (arguments.rows) |named| {
        try writer.print("rows: a copy of {s}, as a trial: no cron and no worker ran\n", .{named});
    } else {
        try writer.writeAll("rows: empty tables, as a trial: no cron and no worker ran\n");
    }
    if (plan.commit) |*commit| {
        try writer.print("versions: this folder against {s}, both built with Kissly {s}\n", .{
            commit.short(), plan.release,
        });
        if (try program_file(arena, commit, arguments.program)) |file| {
            if (file.same) {
                try writer.print("{s} is as it was at {s}. ", .{ file.name, commit.short() });
            } else {
                try writer.print("{s} changed since {s}. A new trend begins here. ", .{
                    file.name, commit.short(),
                });
            }
        }
    } else {
        try writer.print("version: this folder, built with Kissly {s}\n", .{plan.release});
    }
    // The version timed is the folder's as it was built at the start,
    // and no commit's when it had changes then (F8; the second attack,
    // A4e: a commit made while it ran is not the one that was timed).
    const changed = plan.changed;
    if (changed) try writer.writeAll("This folder has changes that are not committed. ");
    const head_now = try head_read(arena);
    const head_moved = (head_now == null) != (plan.head == null) or
        (head_now != null and !std.mem.eql(u8, head_now.?, plan.head.?));
    if (head_moved or try uncommitted(arena) != changed) {
        try writer.writeAll("It changed while the benchmark ran: the times are of what it " ++
            "was at the start. ");
    }
    if (varies) |shares| {
        // By action: all requests in one heap have a middle that jumps
        // between a slow action and a fast one.
        try writer.print("This machine varies by {}", .{Percent{ .share = shares.least }});
        if (shares.most - shares.least >= 0.001) {
            try writer.print(" to {}, by action", .{Percent{ .share = shares.most }});
        }
        try writer.writeByte('.');
    } else if (measured.now.len == 1) {
        try writer.writeAll("One round does not say how far this machine varies.");
    } else {
        // Several rounds, and no action whose times could be looked at.
        try writer.writeAll("No action's rounds say how far this machine varies.");
    }
    // Only when that commit is the version timed.
    if (plan.commit == null and !changed) {
        if (plan.head) |head| try writer.print(" Later: --against={s}", .{head[0..commit_digits]});
    }
    try writer.writeByte('\n');
    try program_write(arena, writer, measured.now);
}

/// `the program: 12,040 requests a round from 20 visitors, 1,310 a
/// second`: the middle round's, of this version.
fn program_write(
    arena: std.mem.Allocator,
    writer: anytype,
    measured: []const round.Measured,
) !void {
    const sent = try arena.alloc(u64, measured.len);
    const visitors = try arena.alloc(u64, measured.len);
    const seconds = try arena.alloc(u64, measured.len);
    var full = false;
    for (measured, sent, visitors, seconds) |*one, *count, *visitor, *rate| {
        count.* = one.round.requests;
        visitor.* = one.round.visitors;
        rate.* = @as(u64, one.round.requests) * std.time.us_per_s /
            @max(one.round.duration_us, 1);
        full = full or one.round.full;
    }
    try writer.print("the program: {} requests a round from {} visitors, {} a second\n", .{
        Grouped{ .value = try middle_u64(arena, sent) },
        Grouped{ .value = try middle_u64(arena, visitors) },
        Grouped{ .value = try middle_u64(arena, seconds) },
    });
    if (full) {
        try writer.print("Only the first requests of a round were timed: their times are kept " ++
            "in {d} MiB\n", .{requests.file_size_max / (1024 * 1024)});
    }
}

/// `workers not run: 6,000 charge_payment a round, each told no_answer`:
/// the middle round's, of this version.
fn workers_write(
    arena: std.mem.Allocator,
    writer: anytype,
    measured: []const round.Measured,
) !void {
    var names: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (measured) |*one| {
        for (one.workers_not_run) |worker| try names.put(arena, worker.name, {});
    }
    if (names.count() == 0) return;
    try writer.writeAll("workers not run:");
    for (names.keys(), 0..) |name, index| {
        const counts = try arena.alloc(u64, measured.len);
        for (measured, counts) |*one, *count| {
            count.* = 0;
            for (one.workers_not_run) |worker| {
                if (std.mem.eql(u8, worker.name, name)) count.* = worker.count;
            }
        }
        try writer.print("{s} {} {s}", .{
            if (index == 0) "" else ",", Grouped{ .value = try middle_u64(arena, counts) }, name,
        });
    }
    try writer.writeAll(" a round, each told no_answer\n");
}

/// `failed: 201 create_order (no_room) in a round, in no time above`: the
/// requests the server gave up on, the most of a round, of this version.
fn failed_write(
    arena: std.mem.Allocator,
    writer: anytype,
    measured: []const round.Measured,
) !void {
    var names: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (measured) |*one| {
        for (one.requests_failed) |failed| try names.put(arena, failed.name, {});
    }
    var said: u32 = 0;
    for (names.keys()) |name| {
        const counts = try arena.alloc(u64, measured.len);
        for (measured, counts) |*one, *count| {
            count.* = 0;
            for (one.requests_failed) |failed| {
                if (std.mem.eql(u8, failed.name, name)) count.* = failed.count;
            }
        }
        // The most of the rounds, not the middle: one round with a
        // failure is a round whose times leave a request out.
        const most = std.mem.max(u64, counts);
        assert(most > 0);
        try writer.print("{s} {} {s}", .{
            if (said == 0) "failed:" else ",", Grouped{ .value = most }, name,
        });
        said += 1;
    }
    if (said > 0) try writer.writeAll(" in a round, in no time above\n");
}

/// `reached no action: 30 requests a round`, and what the earlier
/// version's were when they are not as many: the most of a round. They
/// are in no time above, and the program is not told of them otherwise.
fn no_action_write(writer: anytype, measured: *const Measured) !void {
    var most: [2]u64 = .{ 0, 0 };
    for ([_]?[]const round.Measured{ measured.now, measured.was }, &most) |version, *count| {
        for (version orelse continue) |*one| count.* = @max(count.*, one.no_action orelse 0);
    }
    if (most[0] == 0 and most[1] == 0) return;
    try writer.print("reached no action: {} requests in a round", .{Grouped{ .value = most[0] }});
    if (measured.was != null and most[0] != most[1]) {
        try writer.print(", was {}", .{Grouped{ .value = most[1] }});
    }
    try writer.writeAll(", in no time above\n");
}

/// `disturbed: rounds 2, 3 of 5: other programs used up to 9 of this
/// computer's 28 processors while they ran`: beside the results, as a
/// computer may become busy after the first look at it.
fn disturbed_write(writer: anytype, measured: *const Measured) !void {
    var said: u32 = 0;
    var most: f64 = 0;
    var processors: u32 = 0;
    for (measured.now, 0..) |*now, index| {
        var use = now.others orelse continue;
        if (measured.was) |was| {
            if (was[index].others) |other| {
                if (other.others > use.others) use = other;
            }
        }
        if (!use.busy()) continue;
        try writer.print("{s} {d}", .{ if (said == 0) "disturbed: rounds" else ",", index + 1 });
        said += 1;
        most = @max(most, use.others);
        processors = use.processors;
    }
    if (said == 0) return;
    try writer.print(" of {d}: other programs used up to {d:.0} of this computer's {d} " ++
        "processors while they ran\n", .{ measured.now.len, most, processors });
}

/// The most requests a second, of the reads, the writes and the mix
/// (`benchmark_rates.zig`). Returns the table's rows and then a row for
/// each rate, for how the command ends: `--slower` holds them all.
fn rates_write(
    arena: std.mem.Allocator,
    writer: anytype,
    measured: *const Measured,
    rows: []const verdict.Row,
    against: []const u8,
    in_memory: ?[]const u8,
) ![]const verdict.Row {
    assert(measured.now.len > 0);
    assert(measured.now.len <= verdict.rounds_max);
    const kinds = comptime std.enums.values(rates.Kind);
    const all = try arena.alloc(verdict.Row, rows.len + kinds.len);
    stdx.copy_disjoint(.exact, verdict.Row, all[0..rows.len], rows);
    var workers = false;
    for (measured.now) |*one| workers = workers or one.workers_not_run.len > 0;

    try writer.writeAll("\n" ++ rates.heading);
    for (kinds, all[rows.len..]) |kind, *row| {
        const now = try figures_of(arena, measured.now, kind);
        const line = if (measured.was) |was|
            rates.judge(kind, now, try figures_of(arena, was, kind))
        else
            rates.alone(kind, now);
        try rates.line_write(writer, &line, against, workers);
        // F17: a write to memory waits for no disk.
        if (kind == .writes and in_memory != null and line.said != .cannot_say) {
            try writer.print("              the copy's data was in memory ({s}): a write " ++
                "costs less there than on a disk\n", .{in_memory.?});
        }
        row.* = rates.row_of(&line);
    }
    try writer.writeAll(rates.footing);
    return all;
}

fn figures_of(
    arena: std.mem.Allocator,
    measured: []const round.Measured,
    kind: rates.Kind,
) ![]const rates.Figure {
    const figures = try arena.alloc(rates.Figure, measured.len);
    for (figures, measured) |*figure, *one| figure.* = one.rates.of(kind).*;
    return figures;
}

/// Whether Ctrl-C stopped the command, which is said then, and nothing
/// else (`command_error.stop`).
pub fn stopped_said(stop: *const std.atomic.Value(bool)) bool {
    if (!stop.load(.acquire)) return false;
    stderr.writeAll("\nstopped: nothing is kept, and the copies are deleted\n") catch {};
    return true;
}

/// The whole of it, after the builds: the rounds, then what is said on
/// `writer`. How the command ends.
pub fn run(arena: std.mem.Allocator, writer: anytype, plan: *const Plan) !u8 {
    assert(std.fs.path.isAbsolute(plan.project));
    assert((plan.commit == null) == (plan.earlier == null));
    const folder = round.folder_make(arena) catch |err| switch (err) {
        error.Refused, error.Interrupted => {
            _ = stopped_said(plan.stop);
            return exit_refused;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer round.folder_delete(folder);

    // Before a process of its own is started, and before anybody waits.
    if (builtin.os.tag == .linux) try quiet.before_write(arena, stderr);
    const measured = rounds_run(arena, plan, folder) catch |err| switch (err) {
        // One that was refused is said by whoever refused it.
        error.Refused, error.Interrupted => {
            _ = stopped_said(plan.stop);
            return exit_refused;
        },
        else => return err,
    };
    const rows = try rows_of(arena, &measured);
    try header_write(arena, writer, plan, &measured, verdict.varies_of(rows));
    try audit_fill(arena, plan, rows);
    var name_width: usize = 0;
    for (rows) |row| name_width = @max(name_width, row.action.len);
    const against = if (plan.commit) |*commit| commit.short() else "";
    try writer.writeByte('\n');
    for (rows) |*row| {
        try verdict.row_write(writer, row, name_width + 1, against);
        if (row.whole) try writer.writeAll(whole_advice);
    }
    try workers_write(arena, writer, measured.now);
    try failed_write(arena, writer, measured.now);
    try no_action_write(writer, &measured);
    try disturbed_write(writer, &measured);
    const in_memory = if (round.folder_in_memory(folder)) std.fs.path.dirname(folder) else null;
    const all = try rates_write(arena, writer, &measured, rows, against, in_memory);
    const exit = try verdict.exit_write(writer, all, plan.arguments.slower);
    return @intFromEnum(exit);
}

const testing = std.testing;

fn read_expect(argv: []const []const u8, expected: []const u8) !void {
    var said = std.ArrayList(u8).init(testing.allocator);
    defer said.deinit();

    const read = try arguments_read(said.writer(), argv);
    errdefer std.debug.print("\n{s}\n", .{said.items});
    try testing.expect(read == .refused);
    try testing.expectEqualStrings(expected, said.items);
}

test "benchmark: the arguments, and each refusal of them" {
    var said = std.ArrayList(u8).init(testing.allocator);
    defer said.deinit();

    const whole = (try arguments_read(said.writer(), &.{
        "--against=3f228b72", "--rows=shop.backup", "--rounds=5", "--slower=10%",
        "--",                 "npx",                "tsx",        "--rounds=9",
    })).arguments;
    try testing.expectEqualStrings("3f228b72", whole.against.?);
    try testing.expectEqualStrings("shop.backup", whole.rows.?);
    try testing.expectEqual(5, whole.rounds);
    try testing.expectEqual(0.1, whole.slower.?);
    try testing.expectEqual(3, whole.program.len);
    try testing.expectEqualStrings("--rounds=9", whole.program[2]);

    const first = (try arguments_read(said.writer(), &.{
        "--rounds=1", "--rows=none", "--against=none", "--", "./load",
    })).arguments;
    try testing.expectEqual(null, first.against);
    try testing.expectEqual(null, first.rows);
    try testing.expectEqual(null, first.slower);
    try testing.expectEqualStrings("", said.items);
    try testing.expect(try arguments_read(said.writer(), &.{"--help"}) == .help);

    const saved = "  = saved: nothing was started\n";
    try read_expect(&.{ "--against=none", "--rows=none", "--rounds=3" }, "error[" ++
        "benchmark_program_missing]: no program was given to send the requests\n" ++ saved ++
        "  = help: write it after `--`: " ++ example ++ "\n");
    try read_expect(&.{ "--against=none", "--rows=none", "--rounds=3", "--" }, "error[" ++
        "benchmark_program_missing]: no program was given to send the requests\n" ++ saved ++
        "  = help: write it after `--`: " ++ example ++ "\n");
    try read_expect(&.{ "--against=none", "--rounds=3", "--", "./load" }, "error[" ++
        "argument_missing]: `benchmark` needs `--against=<commit | none>`, " ++
        "`--rows=<backup file | none>` and `--rounds=<n>`\n" ++ saved ++
        "  = help: the first time: " ++ example ++ "\n");
    const takes = "  = help: it takes --against, --rows, --rounds and --slower, each once, " ++
        "then `--` and the program: " ++ example ++ "\n";
    try read_expect(&.{ "--against=none", "--rows=none", "--rounds=3", "./load" }, "error[" ++
        "argument_unknown]: `benchmark` does not take `./load`\n" ++ saved ++ takes);
    try read_expect(&.{ "--rounds=3", "--rounds=4", "--", "./load" }, "error[" ++
        "argument_unknown]: `benchmark` does not take `--rounds=4`\n" ++ saved ++ takes);
    // An empty variable of a script.
    inline for (.{ "--against", "--rows" }, 0..) |flag, index| {
        const given: [2][]const u8 = if (index == 0)
            .{ "--against=", "--rows=none" }
        else
            .{ "--against=none", "--rows=" };
        try read_expect(&.{ given[0], given[1], "--rounds=1", "--", "true" }, "error[" ++
            "argument_value]: `" ++ flag ++ "` is given nothing\n" ++ saved ++
            "  = help: --against=<commit | none>, --rows=<backup file | none>: the first " ++
            "time: " ++ example ++ "\n");
    }
    for ([_][]const u8{ "0", "101", "three", "" }) |rounds| {
        const flag = try std.fmt.allocPrint(testing.allocator, "--rounds={s}", .{rounds});
        defer testing.allocator.free(flag);

        const expected = try std.fmt.allocPrint(testing.allocator, "error[argument_value]: " ++
            "`--rounds` is a number from 1 to 100, and `{s}` is none\n" ++ saved ++
            "  = help: write --rounds=5: three rounds say only that a version is far " ++
            "slower, two say nothing of it\n", .{rounds});
        defer testing.allocator.free(expected);

        try read_expect(&.{ "--against=none", "--rows=none", flag, "--", "./load" }, expected);
    }
    for ([_][]const u8{ "10", "0%", "1001%", "4.5%", "20ms", "%" }) |slower| {
        const flag = try std.fmt.allocPrint(testing.allocator, "--slower={s}", .{slower});
        defer testing.allocator.free(flag);

        const expected = try std.fmt.allocPrint(testing.allocator, "error[argument_value]: " ++
            "`--slower` is a share of the earlier time, from 1% to 1000%, and `{s}` is " ++
            "none\n" ++ saved ++
            "  = help: write --slower=10%: the command then ends with 1 when an action is " ++
            "over a tenth slower. Never milliseconds\n", .{slower});
        defer testing.allocator.free(expected);

        try read_expect(&.{
            "--against=none", "--rows=none", "--rounds=3", flag, "--", "./load",
        }, expected);
    }
}

/// A repository in the folder of `tmp`, by a shell's lines.
fn repository_make(arena: std.mem.Allocator, tmp: *testing.TmpDir, script: []const u8) !void {
    const whole = try std.mem.concat(arena, u8, &.{
        "set -e; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null; ",
        "unset GIT_INDEX_FILE; ",
        "commit() { git add -A; git -c user.name=a -c user.email=a@example.com commit -qm $1; }; ",
        "git init -q .; ",
        script,
    });
    const result = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ "sh", "-c", whole },
        .cwd_dir = tmp.dir,
    });
    errdefer std.debug.print("{s}\n", .{result.stderr});
    try testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
}

test "benchmark: an earlier commit's files are the project's, every one, and only read" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // The project is a folder of its repository, not there at the first
    // commit, with a file that `git archive` leaves out.
    try repository_make(arena, &tmp, "echo top >top.txt; commit one; mkdir -p web/migrations; " ++
        "echo '/migrations export-ignore' >web/.gitattributes; echo then >web/a.txt; " ++
        "echo m >web/migrations/0001.sql; commit two; echo now >web/a.txt; echo n >web/new.txt; " ++
        "git add web/a.txt; echo later >web/a.txt");
    const top = try tmp.dir.realpathAlloc(arena, ".");
    const before = try std.fs.cwd().openDir(".", .{});
    try (try tmp.dir.openDir("web", .{})).setAsCwd();
    defer before.setAsCwd() catch unreachable;

    var said = std.ArrayList(u8).init(arena);
    const index_before = try tmp.dir.readFileAlloc(arena, ".git/index", 1024 * 1024);
    const commit = (try commit_read(arena, said.writer(), "HEAD")).?;
    try testing.expectEqualStrings("web/", commit.prefix);
    const folder = try std.fs.path.join(arena, &.{ top, "out", "it's here" });
    const exported = try commit_export(arena, &commit, folder);
    errdefer std.debug.print("{s}\n", .{exported.said});
    try testing.expect(exported.passed);

    var out = try std.fs.cwd().openDir(folder, .{ .iterate = true });
    defer out.close();

    try testing.expectEqualStrings("then\n", try out.readFileAlloc(arena, "a.txt", 64));
    try testing.expectEqualStrings("m\n", try out.readFileAlloc(arena, "migrations/0001.sql", 64));
    // `a.txt`, `migrations` and `.gitattributes`: no more.
    var entries = out.iterate();
    var count: u32 = 0;
    while (try entries.next()) |_| count += 1;
    try testing.expectEqual(3, count);
    // The person's index and files are as they were.
    const index_after = try tmp.dir.readFileAlloc(arena, ".git/index", 1024 * 1024);
    try testing.expectEqualSlices(u8, index_before, index_after);
    try testing.expectEqualStrings("later\n", try tmp.dir.readFileAlloc(arena, "web/a.txt", 64));

    try testing.expectEqual(null, try commit_read(arena, said.writer(), "HEAD~1"));
    const first = (try git(arena, &.{ "rev-parse", "HEAD~1" })).said[0..commit_digits];
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "error[" ++
        "benchmark_commit_unknown]: --against names `HEAD~1`, and web/ was not there at {s}\n" ++
        "  = saved: nothing was started\n" ++
        "  = help: take a later commit: `git log --oneline -- .` shows those that changed this " ++
        "folder\n", .{first}), said.items);
}

test "benchmark: no repository, and git refusing the folder, are said as that" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var said = std.ArrayList(u8).init(arena);
    const before = try std.fs.cwd().openDir(".", .{});
    defer before.setAsCwd() catch unreachable;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // The root is in no repository.
    try (try std.fs.openDirAbsolute("/", .{})).setAsCwd();
    try testing.expectEqual(null, try head_read(arena));
    try testing.expectEqual(null, try commit_read(arena, said.writer(), "HEAD"));
    try testing.expect(std.mem.startsWith(u8, said.items, "error[benchmark_commit_unknown]: " ++
        "--against names a commit, and this folder is in no git repository\n"));
    try testing.expect(std.mem.indexOf(u8, said.items, "  = cause: fatal: not a git ") != null);

    // One that git does not read: its own words are there.
    try repository_make(arena, &tmp, "echo a >a.txt; commit one; git config " ++
        "core.repositoryformatversion 99");
    try tmp.dir.setAsCwd();
    said.clearRetainingCapacity();
    try testing.expectEqual(null, try commit_read(arena, said.writer(), "HEAD"));
    try testing.expect(std.mem.startsWith(u8, said.items, "error[benchmark_commit_unknown]: " ++
        "--against names a commit, and git refuses this folder\n"));
    try testing.expect(std.mem.indexOf(u8, said.items, ", found 99") != null);
}

test "benchmark: whether the project's folder is as its last commit has it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try repository_make(arena, &tmp, "mkdir web; echo a >web/a.txt; echo x >x.txt; " ++
        "echo ignored >web/.gitignore; commit one; echo y >x.txt; echo i >web/ignored");
    const before = try std.fs.cwd().openDir(".", .{});
    try (try tmp.dir.openDir("web", .{})).setAsCwd();
    defer before.setAsCwd() catch unreachable;

    // A file beside the project's folder is not the project's.
    try testing.expect(!try uncommitted(arena));
    try tmp.dir.writeFile(.{ .sub_path = "web/a.txt", .data = "b\n" });
    try testing.expect(try uncommitted(arena));
}

test "benchmark: what audit.txt says of a slower action's queries, now and before" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const was =
        "note     `query`: how SQLite finds the rows\n" ++
        "rule     list_orders ok  src/list_orders.ts  reached by a.test\n" ++
        "query    list_orders orders  src/list_orders.ts          finds by orders.user_id\n" ++
        "query    list_orders_all orders  src/list_orders_all.ts  finds by orders.id\n" ++
        "query    get_order order  src/get_order.ts               finds by orders.id\n";
    const now =
        "query    list_orders orders  src/list_orders.ts          reads all of `orders`\n" ++
        "query    list_orders_all orders  src/list_orders_all.ts  reads all of `orders`\n" ++
        "query    get_order order  src/get_order.ts               finds by orders.id\n" ++
        "query    get_order items  src/get_order.ts               finds by order_items.id\n";
    try testing.expectEqualStrings(
        "reads all of `orders`, was: finds by orders.user_id",
        (try audit_changed(arena, "list_orders", now, was)).?,
    );
    try testing.expectEqualStrings(
        "finds by order_items.id, was: no such query",
        (try audit_changed(arena, "get_order", now, was)).?,
    );
    try testing.expectEqual(null, try audit_changed(arena, "get_order", was, was));
    try testing.expectEqual(null, try audit_changed(arena, "create_order", now, was));
    try testing.expectEqual(null, try audit_changed(arena, "list", now, was));
    try testing.expectEqual(null, query_read("query    list_orders orders"));
    try testing.expectEqual(null, query_read("rule     a ok  src/a.ts  reached by a.test"));
}

test "benchmark: a build's lock is had by any that use it, or by the one that builds" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realpathAlloc(arena, ".");
    const folder = try std.fs.path.join(arena, &.{ root, "benchmark", "a-build" });
    const commit: Commit = .{ .id = "0" ** 40, .prefix = "" };
    var stop = std.atomic.Value(bool).init(false);
    const first = try EarlierLock.open(arena, folder);
    defer first.close();

    const second = try EarlierLock.open(arena, folder);
    defer second.close();

    try first.take(.exclusive, &commit, &stop);
    try testing.expect(!try second.file.tryLock(.shared));
    // Built: the one that built it uses it, with any other.
    try first.take(.shared, &commit, &stop);
    try second.take(.shared, &commit, &stop);
    try testing.expect(!try first.file.tryLock(.exclusive));
    // Ctrl-C ends the wait.
    stop.store(true, .release);
    try testing.expectError(error.Interrupted, first.take(.exclusive, &commit, &stop));
}

test "benchmark: the first error of a build that failed" {
    try testing.expectEqualStrings(
        "error[sql_table_unknown]: no table `ordrs`\n  --> src/list_orders.ts:9",
        build_error_first("[npm] installing\nerror[sql_table_unknown]: no table `ordrs`\n" ++
            "  --> src/list_orders.ts:9\n"),
    );
    // No line begins `error`: its last lines, as they are.
    try testing.expectEqualStrings(
        "building\nit stopped",
        build_error_first("building\nit stopped\n"),
    );
    try testing.expectEqualStrings("", build_error_first(""));
}

test "benchmark: the earlier builds kept are the four used last, and nothing else is deleted" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const builds = try tmp.dir.realpathAlloc(arena, ".");
    var names: [7][]const u8 = undefined;
    for (&names, 0..) |*name, index| {
        name.* = try std.fmt.allocPrint(arena, "{x:0>40}-1-2", .{index});
        try tmp.dir.makeDir(name.*);
        // The last has no mark: its build was killed.
        if (index == 6) continue;
        const mark = try std.fs.path.join(arena, &.{ name.*, earlier_mark });
        try tmp.dir.writeFile(.{ .sub_path = mark, .data = "" });
        var file = try tmp.dir.openFile(mark, .{ .mode = .read_write });
        defer file.close();

        const at: i128 = (1000 + @as(i128, @intCast(index))) * std.time.ns_per_s;
        try file.updateTimes(at, at);
    }
    // Not the benchmark's: another name, and a file.
    try tmp.dir.makeDir("zig-cache");
    try tmp.dir.writeFile(.{ .sub_path = "0" ** 40 ++ "-file", .data = "" });

    // The oldest is in use: kept, with the three used last.
    const keep = try std.fs.path.join(arena, &.{ builds, names[0] });
    try earlier_builds_trim(arena, builds, keep);
    const kept = [_]bool{ true, false, false, true, true, true, false };
    for (names, kept) |name, expected| {
        errdefer std.debug.print("the build is {s}\n", .{name});
        const there = if (tmp.dir.access(name, .{})) |_| true else |_| false;
        try testing.expectEqual(expected, there);
    }
    try tmp.dir.access("zig-cache", .{});
    try tmp.dir.access("0" ** 40 ++ "-file", .{});
    // One that another run uses, or is building, stays, however old.
    try tmp.dir.makeDir(names[1]);
    const used = try EarlierLock.open(arena, try std.fs.path.join(arena, &.{ builds, names[1] }));
    try testing.expect(try used.file.tryLock(.shared));
    try earlier_builds_trim(arena, builds, keep);
    try tmp.dir.access(names[1], .{});
    used.close();
    try earlier_builds_trim(arena, builds, keep);
    try testing.expectError(error.FileNotFound, tmp.dir.access(names[1], .{}));
    // Again: nothing more goes.
    try earlier_builds_trim(arena, builds, keep);
    try tmp.dir.access(names[3], .{});
}
