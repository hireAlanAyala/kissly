//! How long a change waits for its answer: three of the devhub's metrics
//! (`devhub.zig`), for each commit of main.
//!
//! - `check_after_edit_ms`: from an action's file saved to the end of
//!   `kissly check`, in the TypeScript example. What a developer, or the
//!   agent that writes for them, waits at every turn.
//! - `landing_duration_s`: from the push to `landing` to its suite's end.
//!   A run tried again counts from its first try.
//! - `landings_failed`: how many failed between the landing that passed
//!   before this one and this one, its own earlier tries too. One that was
//!   stopped has not failed.
//!
//! Written fresh. TigerBeetle has one figure of this kind,
//! `ci_pipeline_duration_s` (its `devhub.zig:311-332`), and takes it from
//! its merge queue's run as we take the landing's. The other two are ours.

const std = @import("std");
const assert = std.debug.assert;
const log = std.log;

const stdx = @import("stdx");
const Shell = @import("../shell.zig");

// --- A save to its answer ---

const example = "examples/ecommerce-ts";
/// The edit: a few words that one action's page says and no test reads.
/// The build and every test stay right, and the action's code is another.
const edit_file = "src/list_products.ts";
const edit_before = ">No results<";
const edit_after = ">No such products<";

/// The example is copied, and not checked where it is: its generated
/// files are committed, and the edit is a change to the tree. The CLI is
/// a release build, as the one a developer has.
pub fn check_after_edit_ms(shell: *Shell) !u64 {
    var section = try shell.open_section("check after an edit");
    defer section.close();

    const arena = shell.arena.allocator();
    const root = try shell.project_root.realpathAlloc(arena, ".");
    const folder = ".zig-cache/tmp/devhub_loop";
    try shell.project_root.deleteTree(folder);
    try shell.project_root.makePath(folder ++ "/cache");

    // The repository's compiler, so that nothing is downloaded, and a
    // cache that no earlier run has filled: as `ci.zig` has them.
    try shell.env.put("KISSLY_ZIG", try shell.fmt("{s}/zig/zig", .{root}));
    try shell.env.put("KISSLY_CACHE", try shell.fmt("{s}/" ++ folder ++ "/cache", .{root}));
    defer shell.env.remove("KISSLY_ZIG");
    defer shell.env.remove("KISSLY_CACHE");

    try shell.exec_zig("build --release=safe cli", .{});
    const cli = try shell.fmt("{s}/zig-out/dist/kissly", .{root});

    var copy = try shell.project_root.makeOpenPath(folder ++ "/example", .{});
    defer copy.close();

    try example_copy(shell, copy);

    try shell.pushd_dir(copy);
    defer shell.popd();

    try shell.exec("npm ci", .{});
    // The first compiles everything; the answer that is waited for is the
    // next one's.
    try check_passes(shell, cli);

    const source = try copy.readFileAlloc(arena, edit_file, stdx.MiB);
    try copy.writeFile(.{ .sub_path = edit_file, .data = try edited(arena, source) });
    var timer = try std.time.Timer.start();
    try check_passes(shell, cli);
    const elapsed_ms = timer.read() / std.time.ns_per_ms;
    // A `check` that answers in a tenth of a second has checked nothing.
    if (elapsed_ms < 100) return error.CheckTooFast;
    return elapsed_ms;
}

/// What git holds of the example: nothing that was built in it.
fn example_copy(shell: *Shell, copy: std.fs.Dir) !void {
    const listed = try shell.exec_stdout("git ls-files -- {example}", .{ .example = example });
    var files: u32 = 0;
    var paths = std.mem.splitScalar(u8, listed, '\n');
    while (paths.next()) |path| {
        if (path.len == 0) continue;
        const name = stdx.cut_prefix(path, example ++ "/") orelse return error.ExampleListed;
        try Shell.copy_path(shell.project_root, path, copy, name);
        files += 1;
    }
    if (files == 0) return error.ExampleEmpty;
}

fn check_passes(shell: *Shell, cli: []const u8) !void {
    const said = try shell.exec_stdout_stderr("{cli} check", .{ .cli = cli });
    for ([_][]const u8{ said[0], said[1] }) |stream| {
        if (std.mem.indexOf(u8, stream, " tests passed, ") != null) return;
    }
    log.err("`kissly check` played no test:\n{s}\n{s}", .{ said[0], said[1] });
    return error.CheckPlayedNothing;
}

/// The file with the edit made. An error when the words are not there
/// once: the example has changed, and another edit is to be chosen.
fn edited(arena: std.mem.Allocator, source: []const u8) ![]const u8 {
    if (std.mem.count(u8, source, edit_before) != 1) return error.EditNotThere;
    const result = try std.mem.replaceOwned(u8, arena, source, edit_before, edit_after);
    assert(!std.mem.eql(u8, source, result));
    return result;
}

// --- Landings ---

pub const Landing = struct { duration_s: u64, failed: u64 };

/// Which landing is asked for.
pub const LandingOf = union(enum) {
    /// This commit's: main is moved to the commit whose landing passed.
    commit: []const u8,
    /// The newest that passed: for a dry run, whose own landing still runs.
    newest_passed,
};

/// A run of `ci.yml` on `landing`, as GitHub gives it: the fields read.
const Run = struct {
    run_number: u64,
    run_attempt: u64,
    head_sha: []const u8,
    head_branch: []const u8,
    event: []const u8,
    status: []const u8,
    /// Null until it has ended.
    conclusion: ?[]const u8,
    created_at: []const u8,
    updated_at: []const u8,

    fn passed(run: *const Run) bool {
        const conclusion = run.conclusion orelse return false;
        return std.mem.eql(u8, run.status, "completed") and
            std.mem.eql(u8, conclusion, "success");
    }

    /// The tries of it that failed. Only one that has failed, or was
    /// stopped, is tried again; the two cannot be told apart afterwards,
    /// and a landing that is stopped is not tried again but replaced.
    fn failures(run: *const Run) u64 {
        assert(run.run_attempt > 0);
        const earlier = run.run_attempt - 1;
        const conclusion = run.conclusion orelse return earlier;
        const failed = std.mem.eql(u8, conclusion, "failure") or
            std.mem.eql(u8, conclusion, "timed_out") or
            std.mem.eql(u8, conclusion, "startup_failure");
        return earlier + @intFromBool(failed);
    }
};

const Runs = struct { total_count: u64, workflow_runs: []const Run };

/// What one question to GitHub holds at most: the limit is GitHub's.
/// Between two landings that passed there were at most three that did not.
const runs_max = 100;

/// Null when this commit did not come by a landing that passed: it was
/// pushed to main by hand, and there is nothing to say of it.
pub fn landing(shell: *Shell, of: LandingOf) !?Landing {
    var section = try shell.open_section("landings");
    defer section.close();

    const answer = try runs_ask(shell);
    const runs = try std.json.parseFromSliceLeaky(Runs, shell.arena.allocator(), answer, .{
        .ignore_unknown_fields = true,
    });
    const found = try landing_find(runs, of) orelse return null;
    const begun = try shell.iso8601_to_timestamp_seconds(found.run.created_at);
    const ended = try shell.iso8601_to_timestamp_seconds(found.run.updated_at);
    if (ended <= begun) return error.LandingEndsBeforeItBegins;
    log.info("landing of {s}: run {d}", .{ found.run.head_sha, found.run.run_number });
    return .{ .duration_s = ended - begun, .failed = found.failed };
}

/// Asked up to three times: a landing must not fail because GitHub did not
/// answer how the last one went.
fn runs_ask(shell: *Shell) ![]const u8 {
    const url = std.fmt.comptimePrint("repos/hireAlanAyala/kissly/actions/workflows/ci.yml/" ++
        "runs?branch=landing&event=push&per_page={d}", .{runs_max});
    for (0..2) |_| {
        return shell.exec_stdout("gh api {url}", .{ .url = url }) catch {
            std.time.sleep(5 * std.time.ns_per_s);
            continue;
        };
    }
    return shell.exec_stdout("gh api {url}", .{ .url = url });
}

const Found = struct { run: Run, failed: u64 };

fn landing_find(runs: Runs, of: LandingOf) !?Found {
    // Newest first is GitHub's order, and what "before" means below.
    for (runs.workflow_runs, 0..) |run, index| {
        if (!std.mem.eql(u8, run.head_branch, "landing")) return error.NotALanding;
        if (!std.mem.eql(u8, run.event, "push")) return error.NotALanding;
        if (run.run_attempt == 0) return error.RunNeverTried;
        if (index == 0) continue;
        if (run.run_number >= runs.workflow_runs[index - 1].run_number) return error.RunsNotInOrder;
    }

    const index = for (runs.workflow_runs, 0..) |run, index| {
        if (!run.passed()) continue;
        switch (of) {
            .newest_passed => break index,
            .commit => |sha| if (std.mem.eql(u8, run.head_sha, sha)) break index,
        }
    } else return null;

    const run = runs.workflow_runs[index];
    assert(run.passed());
    var failed: u64 = run.failures();
    for (runs.workflow_runs[index + 1 ..]) |before| {
        if (before.passed()) break;
        failed += before.failures();
    } else if (runs.total_count > runs.workflow_runs.len) {
        // It is further back than the answer goes: a count would be short.
        return error.LandingBeforeNotSeen;
    }
    return .{ .run = run, .failed = failed };
}

// --- Tests ---

const testing = std.testing;

fn test_run(number: u64, attempt: u64, sha: []const u8, conclusion: ?[]const u8) Run {
    return .{
        .run_number = number,
        .run_attempt = attempt,
        .head_sha = sha,
        .head_branch = "landing",
        .event = "push",
        .status = if (conclusion == null) "in_progress" else "completed",
        .conclusion = conclusion,
        .created_at = "2027-01-02T15:15:27Z",
        .updated_at = "2027-01-02T15:44:57Z",
    };
}

fn test_found(runs: []const Run, of: LandingOf) !?Found {
    return landing_find(.{ .total_count = runs.len, .workflow_runs = runs }, of);
}

test "loop metrics: a landing and the ones that failed before it" {
    const runs = [_]Run{
        test_run(9, 1, "i", null),
        test_run(8, 2, "h", "success"),
        test_run(7, 1, "g", "cancelled"),
        test_run(6, 3, "f", "failure"),
        test_run(5, 1, "e", "timed_out"),
        test_run(4, 1, "d", "success"),
        test_run(3, 1, "c", "failure"),
    };
    // Its own first try, three of `f`, one of `e`; `g` was stopped.
    const newest = (try test_found(&runs, .newest_passed)).?;
    try testing.expectEqual(8, newest.run.run_number);
    try testing.expectEqual(5, newest.failed);
    const by_commit = (try test_found(&runs, .{ .commit = "h" })).?;
    try testing.expectEqual(newest.failed, by_commit.failed);
    // The first landing there was: all before it are seen.
    try testing.expectEqual(1, (try test_found(&runs, .{ .commit = "d" })).?.failed);
    // One that runs, one that failed, and one that never was.
    for ([_][]const u8{ "i", "f", "z" }) |sha| {
        try testing.expectEqual(null, try test_found(&runs, .{ .commit = sha }));
    }
    try testing.expectEqual(null, try test_found(&.{}, .newest_passed));
}

test "loop metrics: an answer that cannot be counted is refused" {
    const failed = [_]Run{ test_run(8, 1, "h", "success"), test_run(7, 1, "g", "failure") };
    try testing.expectError(error.LandingBeforeNotSeen, landing_find(.{
        .total_count = 101,
        .workflow_runs = &failed,
    }, .newest_passed));

    const turned = [_]Run{ failed[1], failed[0] };
    try testing.expectError(error.RunsNotInOrder, test_found(&turned, .newest_passed));

    var request = [_]Run{failed[0]};
    request[0].event = "pull_request";
    try testing.expectError(error.NotALanding, test_found(&request, .newest_passed));
    var main = [_]Run{failed[0]};
    main[0].head_branch = "main";
    try testing.expectError(error.NotALanding, test_found(&main, .newest_passed));
    var untried = [_]Run{failed[0]};
    untried[0].run_attempt = 0;
    try testing.expectError(error.RunNeverTried, test_found(&untried, .newest_passed));
}

test "loop metrics: the edit is made in the example, and no test reads its words" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const cwd = std.fs.cwd();
    const source = try cwd.readFileAlloc(arena, example ++ "/" ++ edit_file, stdx.MiB);
    const result = try edited(arena, source);
    try testing.expectEqual(1, std.mem.count(u8, result, edit_after));
    try testing.expectError(error.EditNotThere, edited(arena, result));

    const words = edit_before[1 .. edit_before.len - 1];
    var tests = try cwd.openDir(example ++ "/tests", .{ .iterate = true });
    defer tests.close();

    var read: u32 = 0;
    var entries = tests.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .file) continue;
        const text = try tests.readFileAlloc(arena, entry.name, stdx.MiB);
        try testing.expect(std.mem.indexOf(u8, text, words) == null);
        read += 1;
    }
    try testing.expect(read > 0);
}
