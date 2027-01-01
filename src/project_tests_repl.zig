//! Project tests: `kissly repl` (`repl.zig`), end to end, on a project
//! as `kissly new` writes it, with a worker and a cron.
//!
//! That `repl` is `check`'s own player and nothing beside it: one
//! scenario played by `check` and by `repl` leaves the same database, the
//! same log and the same record of every CALL with its answer, byte for
//! byte, with what is expected written and with none of it written. Then
//! what `repl` prints, the same twice; what it refuses, each with its
//! exit code; and what does not hold.
//!
//! That what it prints is true (`lines_typed_back`, `said_true`): every
//! line of the test language it prints is typed back under its step and
//! holds; a write is under the action that made it; no row changed is
//! said when none did; the phase that failed is the one named; and the
//! end says what `kissly check` would still ask of the steps as a test.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const Shell = @import("shell.zig");

/// What a run leaves in its data folder: the database, the server's log
/// (every write that committed and every worker asked for, in order), and
/// the record, which in `check` and in `repl` holds every CALL the
/// handlers were sent with the answer each gave.
const run_files = [_][]const u8{ "site.db", "site.db.wal", "site.db.failures" };

/// The record is made at its full size, most of it never written.
const run_file_size_max = 4 * 1024 * 1024 * 1024;

const steps_path = "repl_steps.txt";

test "scaffolded project: repl plays steps on check's player, and says what it does not play" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try project_tests_check.items_write(dir);
    const handlers = [_][2][]const u8{
        .{ "src/ask.ts", project_tests_check.ask_handlers },
        .{ "src/answer.ts", project_tests_check.answer_handlers },
        .{ "src/count.ts", project_tests_check.count_handlers },
        .{ "src/say.ts", say_handlers },
        .{ "src/echo.ts", echo_handlers },
        .{ "src/peek.ts", peek_handlers },
    };
    for (handlers) |file| try dir.writeFile(.{ .sub_path = file[0], .data = file[1] });

    try shell.pushd(project);
    defer shell.popd();

    // What needs no build is said without one.
    try starts_refused(shell);
    try std.testing.expectError(error.FileNotFound, dir.access("framework/check/bin", .{}));

    try one_engine(shell, dir);
    try steps_shown(shell, dir);
    try steps_refused(shell, dir);
    try steps_failed(shell, dir);
    try kept_begun(shell, dir);
    try lines_typed_back(shell, dir);
    try rows_not_typed(shell, dir);
    try said_true(shell, dir);
    try end_asked(shell, dir);
    try end_large_in_check(shell, dir);
    try pipe_read_first(shell, dir);
    try reader_gone(shell, dir);
    try link_not_followed(shell, dir);
    try ends_own(shell, dir);
    try unrecorded_fails(shell, dir);
    try input_unread(shell, dir);
    try rows_no_values(shell, dir);
    try end_says_all(shell, dir);
    try output_closed(shell, dir);
}

/// An action whose update meets a row or none, whose render throws,
/// whose handle ends the process, and which asks for a worker, as it is
/// told.
const say_handlers =
    \\import type { RouteRequest, PrefetchContext, PrefetchDb } from "kissly";
    \\import type { HandleContext, WriteDb, RenderContext, Page } from "kissly";
    \\import { worker } from "kissly";
    \\
    \\// [route] .say
    \\// match POST /says/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: { mode: String(JSON.parse(req.body).mode) } };
    \\}
    \\
    \\// [prefetch] .say
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { said: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .say
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  if (ctx.data.mode === "exit") process.kill(process.pid, "SIGKILL");
    \\  db.execute("UPDATE items SET name = 'said' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  if (ctx.data.mode === "echo") worker.echo(ctx.id, {});
    \\  return "ok";
    \\}
    \\
    \\// [render] .say
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  if (ctx.data.mode === "render") throw new Error("no page");
    \\  page.html("<p>Said</p>", {});
    \\}
    \\
;

/// A worker whose failure action reads the item of its id, and answers
/// by it: two of them that end in one step answer differently.
const echo_handlers =
    \\import type { WorkerContext, PrefetchContext, PrefetchDb } from "kissly";
    \\import type { HandleContext, WriteDb } from "kissly";
    \\import { action } from "kissly";
    \\
    \\// [worker] .echo
    \\// timeout 30s
    \\// failed .echo_failed
    \\export async function echo(ctx: WorkerContext<{}>) {
    \\  action.echoed(ctx.id, {});
    \\}
    \\
    \\// [prefetch] .echoed
    \\export function echoed_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .echoed
    \\export function echoed(): string {
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .echo_failed
    \\export function echo_failed_prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .echo_failed
    \\export function echo_failed(ctx: HandleContext, db: WriteDb): string {
    \\  if (!ctx.prefetched.item) return "missing";
    \\  db.execute("UPDATE items SET name = 'late' WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  return "ok";
    \\}
    \\
;

/// A page by an id in its path: with a value that is no id, the path is
/// one no action has, and the server answers it before any action.
const peek_handlers =
    \\import type { RouteRequest, RenderContext, Page } from "kissly";
    \\
    \\// [route] .peek
    \\// match GET /peeks/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .peek
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .peek
    \\export function handle(): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .peek
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<p>Peek</p>", {});
    \\}
    \\
;

/// The run the guide shows (`docs/guide/testing-repl.md`), on the
/// guide's app: its steps and what it prints are these two files
/// (`docs_check.zig`, `code_files` and `output_files`).
pub fn first_app(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    try shell.pushd(project);
    defer shell.popd();

    try repl_expect(shell, dir, "empty", @embedFile("testdata/repl_first_app_steps.txt"), .{
        .exit = 0,
        .stdout = @embedFile("testdata/repl_first_app.txt"),
        .stderr = "",
    });
}

const Played = struct {
    exit: u8,
    stdout: []const u8,
    stderr: []const u8,
};

/// `kissly repl <start>` with these steps on its standard input, which
/// is a file.
fn repl(shell: *Shell, dir: std.fs.Dir, start: []const u8, steps: []const u8) !Played {
    try dir.writeFile(.{ .sub_path = steps_path, .data = steps });
    const result = try shell.exec_raw("sh -c {script} {cli} {start} {steps}", .{
        .script = "exec \"$0\" repl \"$1\" < \"$2\"",
        .cli = project_tests.cli_exe,
        .start = start,
        .steps = steps_path,
    });
    errdefer std.debug.print("exit: {}\nstdout: {s}\nstderr: {s}\n", .{
        result.term,
        result.stdout,
        result.stderr,
    });
    try std.testing.expect(result.term == .Exited);
    return .{
        .exit = result.term.Exited,
        .stdout = result.stdout,
        .stderr = project_tests_check.machine_first_left_out(result.stderr),
    };
}

fn repl_expect(
    shell: *Shell,
    dir: std.fs.Dir,
    start: []const u8,
    steps: []const u8,
    expected: Played,
) !void {
    const played = try repl(shell, dir, start, steps);
    errdefer std.debug.print("exit: {d}\nstdout: {s}\nstderr: {s}\n", .{
        played.exit,
        played.stdout,
        played.stderr,
    });
    const arena = shell.arena.allocator();
    try std.testing.expectEqualStrings(
        expected.stdout,
        try project_tests_check.again_left_out(arena, played.stdout),
    );
    try std.testing.expectEqualStrings(expected.stderr, played.stderr);
    try std.testing.expectEqual(expected.exit, played.exit);
}

const start_help = "  = help: name what to begin from, and send the steps: `kissly " ++
    "repl empty < steps.txt`, the database as the migrations make it, or `kissly repl " ++
    "tests/<name>.test < steps.txt`, a test's start with its steps played\n";

fn starts_refused(shell: *Shell) !void {
    const cases = [_]struct { arguments: []const []const u8, stderr: []const u8 }{
        .{ .arguments = &.{}, .stderr = "error[repl_start]: `repl` is not told what to " ++
            "begin from\n" ++ start_help },
        .{ .arguments = &.{"nothing"}, .stderr = "error[repl_start]: `repl` does not take " ++
            "`nothing`\n" ++ start_help },
        .{ .arguments = &.{"tests/items.txt"}, .stderr = "error[repl_start]: `repl` does " ++
            "not take `tests/items.txt`\n" ++ start_help },
        .{ .arguments = &.{ "empty", "more" }, .stderr = "error[repl_start]: `repl` does " ++
            "not take `more`\n" ++ start_help },
    };
    for (cases) |case| {
        const result = try shell.exec_raw("{cli} repl {arguments}", .{
            .cli = project_tests.cli_exe,
            .arguments = case.arguments,
        });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 2 }, result.term);
        try std.testing.expectEqualStrings("", result.stdout);
        try std.testing.expectEqualStrings(case.stderr, result.stderr);
    }
}

fn run_read(arena: std.mem.Allocator, dir: std.fs.Dir, run: []const u8) ![run_files.len][]u8 {
    var files: [run_files.len][]u8 = undefined;
    for (run_files, &files) |name, *file| {
        const path = try std.fs.path.join(arena, &.{ "framework/check/runs", run, name });
        file.* = try dir.readFileAlloc(arena, path, run_file_size_max);
    }
    return files;
}

fn run_expect_same(
    arena: std.mem.Allocator,
    dir: std.fs.Dir,
    expected: *const [run_files.len][]u8,
) !void {
    const played = try run_read(arena, dir, "repl");
    for (run_files, expected, &played) |name, of_check, of_repl| {
        errdefer std.debug.print("{s} is not the one `check` left\n", .{name});
        try std.testing.expect(of_check.len > 0);
        try std.testing.expectEqual(of_check.len, of_repl.len);
        try std.testing.expect(std.mem.eql(u8, of_check, of_repl));
    }
}

/// A test whose last step fails, so that `check` keeps what its run
/// left: requests, workers that end each way, the clock, crons.
const one_test = project_tests_check.time_test ++
    \\expect SELECT count(*) FROM items
    \\    -> 0
    \\
;

/// The steps of `text` with nothing that is expected: no name, no `->`,
/// no `given`.
fn steps_bare(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var bare: std.ArrayListUnmanaged(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "test: ")) continue;
        if (std.mem.startsWith(u8, line, "    ")) continue;
        try bare.appendSlice(arena, line);
        try bare.append(arena, '\n');
    }
    return bare.items;
}

fn one_engine(shell: *Shell, dir: std.fs.Dir) !void {
    // Megabytes of files, read several times.
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();

    try dir.writeFile(.{ .sub_path = "tests/one.test", .data = one_test });
    const checked = try shell.exec_raw("{cli} check tests/one.test", .{
        .cli = project_tests.cli_exe,
    });
    errdefer std.debug.print("check: {s}\n{s}\n", .{ checked.stdout, checked.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, checked.term);
    const of_check = try run_read(arena, dir, "one");
    // The log holds the 24 steps' writes, and the record their CALLs.
    try std.testing.expect(of_check[1].len > 10_000);

    // The test's own file, with nothing after it.
    const written = try repl(shell, dir, "tests/one.test", "");
    try std.testing.expectEqual(@as(u8, 1), written.exit);
    try run_expect_same(arena, dir, &of_check);
    // What did not hold is said by `check`'s printer: the same lines, but
    // for the folder the data is in.
    const failed_at = std.mem.indexOf(u8, checked.stdout, "failed: ").?;
    const failed_end = std.mem.indexOf(u8, checked.stdout, "\n\n").? + 2;
    const failure = try std.mem.replaceOwned(
        u8,
        arena,
        checked.stdout[failed_at..failed_end],
        "--data=framework/check/runs/one ",
        "--data=framework/check/runs/repl ",
    );
    try std.testing.expect(std.mem.indexOf(u8, written.stdout, failure) != null);
    try std.testing.expect(std.mem.endsWith(u8, written.stdout, "\n25 steps played, 1 failed\n"));

    // The file's steps sent as `repl`'s, with nothing after them: the
    // same again, and its lines are counted on from the file's.
    const split = std.mem.indexOf(u8, one_test, "after 29s\n").?;
    try dir.writeFile(.{ .sub_path = "tests/half.test", .data = one_test[0..split] });
    const halves = try repl(shell, dir, "tests/half.test", one_test[split..]);
    try std.testing.expectEqual(@as(u8, 1), halves.exit);
    try run_expect_same(arena, dir, &of_check);
    try std.testing.expect(std.mem.indexOf(u8, halves.stdout, " --> tests/half.test, then " ++
        "standard input:54:8\n") != null);
    try dir.deleteFile("tests/half.test");

    // With nothing expected, the steps alone: the same calls, the same
    // answers, the same rows, and nothing that fails.
    const bare = try steps_bare(arena, one_test);
    try std.testing.expect(std.mem.indexOf(u8, bare, "->") == null);
    const unsaid = try repl(shell, dir, "empty", bare);
    try std.testing.expectEqualStrings("", unsaid.stderr);
    try std.testing.expectEqual(@as(u8, 0), unsaid.exit);
    try run_expect_same(arena, dir, &of_check);
    try std.testing.expect(std.mem.endsWith(u8, unsaid.stdout, "\n25 steps played\n"));

    // The same input prints the same bytes.
    const again = try repl(shell, dir, "empty", bare);
    try std.testing.expectEqualStrings(unsaid.stdout, again.stdout);
    try std.testing.expectEqualStrings(unsaid.stderr, again.stderr);
    const written_again = try repl(shell, dir, "tests/one.test", "");
    try std.testing.expectEqualStrings(written.stdout, written_again.stdout);
    try dir.deleteFile("tests/one.test");
}

const empty_start = "empty database, made by the project's 1 migration. Nothing here is kept.\n";

/// One run whole, with what it prints (`testdata/repl_shown.txt`,
/// but for the lines that name a call to run again).
const shown_steps = @embedFile("testdata/repl_shown_steps.txt");
const shown_stdout = @embedFile("testdata/repl_shown.txt");

/// `repl` prints, after each step, what passed between the phases of
/// its action. The whole of it for one run: an answer that is not
/// written is printed, one that is written is checked and the run
/// goes on after it. A write is under the action that made it, the cron's
/// and the failure action's under `ran`; a write that met no row says so;
/// a render that threw is not a handle that threw; a text under
/// `prefetch` that reads as a number is in quotes; and a request no
/// action takes says so.
fn steps_shown(shell: *Shell, dir: std.fs.Dir) !void {
    const played = try repl(shell, dir, "empty", shown_steps);
    errdefer std.debug.print("stdout: {s}\nstderr: {s}\n", .{ played.stdout, played.stderr });
    const arena = shell.arena.allocator();
    const stdout = try project_tests_check.again_left_out(arena, played.stdout);
    try std.testing.expectEqualStrings(shown_stdout, stdout);
    try std.testing.expectEqualStrings("", played.stderr);
    try std.testing.expectEqual(@as(u8, 1), played.exit);
    // The line `check` gives to run the call again is `repl`'s too.
    try std.testing.expect(std.mem.indexOf(u8, played.stdout, "  = again: kissly replay " ++
        "--data=framework/check/runs/repl ") != null);
}

fn steps_refused(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    // A line that is not a step: those before it are played, and it and
    // those after it are not.
    const line = try repl(shell, dir, "empty", "ann GET /\nwhat is this\nann GET /\n");
    try std.testing.expectEqual(@as(u8, 2), line.exit);
    try std.testing.expect(std.mem.startsWith(u8, line.stderr, "error["));
    try std.testing.expect(std.mem.indexOf(u8, line.stderr, " --> standard input:2:1\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, line.stdout, "\n1 step played, 2 not played\n"));

    // A test's name, where steps are sent.
    const named = try repl(shell, dir, "empty", "test: a name\n\nann GET /\n");
    try std.testing.expectEqual(@as(u8, 2), named.exit);
    try std.testing.expect(std.mem.startsWith(u8, named.stderr, "error[name_repeated]: "));
    try std.testing.expect(std.mem.indexOf(u8, named.stderr, "`kissly repl tests/<name>.test`") !=
        null);
    try std.testing.expectEqualStrings(
        empty_start ++ "0 steps played, 2 not played\n",
        named.stdout,
    );

    // A step on a page.
    try repl_expect(shell, dir, "empty", "ann opens /\n", .{
        .exit = 2,
        .stdout = empty_start ++ "00:00:00 > ann opens /\n0 steps played, 1 not played\n",
        .stderr = "error[repl_page]: `repl` does not open a page yet\n" ++
            "  --> standard input:1\n" ++
            "  = why: `opens`, `clicks`, `types` and `sees` run a page's own code, in a " ++
            "program that `repl` does not start yet\n" ++
            "  = help: send the request the page sends, `ann POST /orders {...}`, or read " ++
            "the page once, `ann GET /orders`; `kissly check` plays a test that opens a page\n",
    });
    // A line that looks for an element: answered by that program too.
    try repl_expect(shell, dir, "empty", "ann GET /\n    shows #items\n", .{
        .exit = 2,
        .stdout = empty_start ++ "00:00:00 > ann GET /\n0 steps played, 1 not played\n",
        .stderr = "error[repl_page]: `repl` does not look for an element yet\n" ++
            "  --> standard input:1\n" ++
            "  = why: `#items` is a selector, answered by the program that runs pages, which " ++
            "`repl` does not start yet\n" ++
            "  = help: a text in double quotes is read here, `shows \"Cancelled\"`; `kissly " ++
            "check` plays a test that looks for an element\n",
    });

    // The end of a worker nothing asked for: of an id that is known, and
    // of a worker that has ended.
    const unasked = "error[worker_unasked]: `answer $one` does not run, so it cannot end\n" ++
        "  --> standard input:{d}\n" ++
        "  = cause: no worker runs here: its action asks for one with `worker.<name>(id, " ++
        "data)`, and one that has ended does not end again\n" ++
        "  = why: an end for a worker that no action asked for is an answer that could " ++
        "never come\n" ++
        "  = help: play the step whose action asks for it first, and end it by the id it " ++
        "was asked with\n";
    const never = try repl(shell, dir, "empty", "ann POST /items/$one {\"name\": \"x\"}\n" ++
        "answer $one ends timed out\nann GET /\n");
    try std.testing.expectEqual(@as(u8, 2), never.exit);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(arena, unasked, .{2}), never.stderr);
    try std.testing.expect(std.mem.endsWith(u8, never.stdout, "\n00:00:00 > answer $one ends " ++
        "timed out\n1 step played, 2 not played\n"));
    const ended = try repl(shell, dir, "empty", "ann POST /asks/$one {}\n" ++
        "answer $one ends threw\nanswer $one ends threw\n");
    try std.testing.expectEqual(@as(u8, 2), ended.exit);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(arena, unasked, .{3}), ended.stderr);
    try std.testing.expect(std.mem.endsWith(u8, ended.stdout, "\n2 steps played, 1 not played\n"));

    // An end whose data is more than the server takes of a worker, once
    // its names have their values: 130 ids of 32 digits.
    const ids = "\"$a\", " ** 129 ++ "\"$a\"";
    const large = try repl(shell, dir, "empty", "ann POST /asks/$a {}\n" ++
        "answer $a ends answered {\"text\": [" ++ ids ++ "]}\n");
    try std.testing.expectEqual(@as(u8, 2), large.exit);
    try std.testing.expectEqualStrings("error[worker_end_shape]: the data `answer $a` ends " ++
        "with is not what the server takes of a worker\n" ++
        "  --> standard input:2\n" ++
        "  = cause: with the values of its `$names` it is 4690 bytes, and a worker gives " ++
        "its action at most 4096\n" ++
        "  = help: a worker gives the action it names one JSON object of at most 4096 bytes, " ++
        "with the values of its `$names` in it\n", large.stderr);
    try std.testing.expect(std.mem.endsWith(u8, large.stdout, "\n1 step played, 1 not played\n"));

    try files_refused(shell, dir);
}

fn files_refused(shell: *Shell, dir: std.fs.Dir) !void {
    // A test that is not there.
    try repl_expect(shell, dir, "tests/none.test", "ann GET /\n", .{
        .exit = 2,
        .stdout = "",
        .stderr = "error[test_missing]: tests/none.test cannot be read\n" ++
            "  = cause: there is no such file here\n" ++
            "  = help: name a test of the project, `kissly repl tests/<name>.test`, or begin " ++
            "from nothing, `kissly repl empty`\n",
    });

    // More text than a test's file may hold.
    const text = try shell.arena.allocator().alloc(u8, 1024 * 1024 + 1);
    @memset(text, '\n');
    try repl_expect(shell, dir, "empty", text, .{
        .exit = 2,
        .stdout = "",
        .stderr = "error[repl_large]: the steps are over 1048576 bytes\n" ++
            "  = why: they are read whole before the first is played, as a test's file is, " ++
            "and a test's file is at most so long\n" ++
            "  = help: send fewer steps\n",
    });

    // Nothing sent: nothing played, and nothing wrong.
    try repl_expect(shell, dir, "empty", "", .{
        .exit = 0,
        .stdout = empty_start ++ "no step was given: `repl` plays the steps of the test " ++
            "it begins from, then those sent to it\n0 steps played\n",
        .stderr = "",
    });
    // A test alone is its steps.
    try repl_expect(shell, dir, "tests/items.test", "", .{
        .exit = 0,
        .stdout = try items_played(shell, dir),
        .stderr = "",
    });
}

/// What `repl` of the scaffold's own test prints, which `check` passes.
fn items_played(shell: *Shell, dir: std.fs.Dir) ![]const u8 {
    const played = try repl(shell, dir, "tests/items.test", "");
    try std.testing.expect(std.mem.startsWith(u8, played.stdout, empty_start ++
        "tests/items.test: its steps are played.\n"));
    try std.testing.expect(std.mem.endsWith(u8, played.stdout, "\n3 steps played\n"));
    return played.stdout;
}

/// `repl` begins from kept rows as a test does: by its first line.
fn kept_begun(shell: *Shell, dir: std.fs.Dir) !void {
    const kept = try shell.exec_raw("{cli} check --keep={kept} tests/items.test", .{
        .cli = project_tests.cli_exe,
        .kept = "tests/kept/0001_lamp.sql",
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, kept.term);
    try repl_expect(shell, dir, "empty", "from kept/0001_lamp.sql\nat 2026-02-01 10:00\n" ++
        "expect SELECT name FROM items\n", .{
        .exit = 0,
        .stdout = "the rows of tests/kept/0001_lamp.sql, and the 0 migrations that follow " ++
            "them. Nothing here is kept.\n" ++
            "10:00:00 > at 2026-02-01 10:00\n" ++
            "10:00:00 > expect SELECT name FROM items\n" ++
            "    -> Lamp\n" ++
            "2 steps played\n",
        .stderr = "",
    });
}

fn steps_failed(shell: *Shell, dir: std.fs.Dir) !void {
    // After a step that was not played whole none is played: the steps
    // after it would stand on what it did not do.
    const ends = "no step after this one is played: it was not played whole, and they " ++
        "stand on it\n";
    const none = try repl(shell, dir, "empty", "let x = SELECT name FROM items\nann GET /\n");
    try std.testing.expectEqual(@as(u8, 1), none.exit);
    try std.testing.expectEqualStrings("", none.stderr);
    try std.testing.expect(std.mem.indexOf(u8, none.stdout, "no row is found: `let` takes the " ++
        "value of one\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, none.stdout, "\n" ++ ends ++
        "1 step played, 1 failed, 1 not played\n"));

    // Two runs of a worker for one id: which would end is not known.
    const twice = try repl(shell, dir, "empty", "ann POST /asks/$one {}\n" ++
        "ann POST /asks/$one {}\nanswer $one ends timed out\nann GET /\n");
    try std.testing.expectEqual(@as(u8, 1), twice.exit);
    try std.testing.expect(std.mem.indexOf(u8, twice.stdout, "it runs more than once for this " ++
        "id\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, twice.stdout, "\n" ++ ends ++
        "3 steps played, 1 failed, 1 not played\n"));

    // An action that threw is a step played whole: it is said, and the
    // run goes on, with no status expected and with one.
    for ([_][]const u8{ "", "    -> ok\n" }) |expected| {
        const steps = try std.mem.concat(shell.arena.allocator(), u8, &.{
            "ann POST /asks/$one {}\nanswer $one ends answered {\"text\": \"boom\"}\n",
            expected,
            "expect SELECT name FROM items\n",
        });
        const threw = try repl(shell, dir, "empty", steps);
        errdefer std.debug.print("stdout: {s}\n", .{threw.stdout});
        try std.testing.expectEqual(@as(u8, 1), threw.exit);
        // The action that threw made no write: the one shown is the
        // failure action's, under its name.
        try std.testing.expect(std.mem.indexOf(u8, threw.stdout, "    (`answered` gave no " ++
            "status)\n    handle    it stopped with an error\n    ran       answer_failed (ok)\n" ++
            "      answer_failed: write   UPDATE items SET name = 'operation_failed' WHERE " ++
            "id = $one\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, threw.stdout, "`answered` gave no status: " ++
            "it stopped with an error\n") != null);
        try std.testing.expect(std.mem.endsWith(u8, threw.stdout, "\n00:00:00 > expect SELECT " ++
            "name FROM items\n    -> operation_failed\n3 steps played, 1 failed\n"));
    }

    // A status that is written and is not the one answered.
    const status = try repl(shell, dir, "empty", "ann POST /items/$one {\"name\": \"\"}\n" ++
        "    -> create_item ok\nann GET /\n    -> list_items ok\n");
    try std.testing.expectEqual(@as(u8, 1), status.exit);
    try std.testing.expect(std.mem.indexOf(u8, status.stdout, "it answered `name_missing`\n") !=
        null);
    try std.testing.expect(std.mem.endsWith(u8, status.stdout, "\n2 steps played, 1 failed\n"));
}

/// The steps of `steps`, each with the lines of the test language the
/// run printed under it: what a developer has after copying them.
/// A step is a line of `steps` (none is indented here), and the run
/// printed each with the time before it.
fn typed_back(arena: std.mem.Allocator, steps: []const u8, stdout: []const u8) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    var step_lines = std.mem.tokenizeScalar(u8, steps, '\n');
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        const step = line.len > 11 and std.mem.eql(u8, line[8..11], " > ") and
            std.ascii.isDigit(line[0]);
        const copied = std.mem.startsWith(u8, line, "    -> ") or
            std.mem.startsWith(u8, line, "    given ");
        if (!step and !copied) continue;
        try text.appendSlice(arena, if (step) step_lines.next().? else line);
        try text.append(arena, '\n');
    }
    try std.testing.expect(step_lines.next() == null);
    return text.items;
}

/// The lines of the test language in what `repl` printed.
fn lines_copied(arena: std.mem.Allocator, stdout: []const u8) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        const copied = std.mem.startsWith(u8, line, "    -> ") or
            std.mem.startsWith(u8, line, "    given ");
        if (!copied) continue;
        try text.appendSlice(arena, line);
        try text.append(arena, '\n');
    }
    return text.items;
}

/// Longer than a line `repl` prints of anything else.
const typed_long = "z" ** 300;

/// Steps with nothing expected, whose answers hold all that a line can:
/// an id, a text over the width, hidden characters, a text that reads as
/// a number, as null, with a comma, a number, null, a status that is not
/// `ok`, every way a worker ends.
const typed_steps =
    \\ann POST /asks/$one {"text": "caf\u00e9 \u202ex\u200b \"q\" \\", "long": "
++ typed_long ++
    \\"}
    \\answer $one ends answered {"text": "caf\u00e9 \u202ex\u200b"}
    \\expect SELECT id, name, created_at, NULL, 1.5, -3 FROM items
    \\ann POST /asks/$two {"n": 1}
    \\answer $two ends timed out
    \\ann POST /asks/$three {}
    \\answer $three ends threw
    \\ann POST /asks/$four {}
    \\answer $four ends answered {"text": ""}
    \\ann POST /items/$five {"name": "5"}
    \\ann POST /items/$null {"name": "null"}
    \\ann POST /items/$comma {"name": "a, b"}
    \\ann POST /items/$none {"name": ""}
    \\after 1m
    \\expect SELECT id, name FROM items ORDER BY created_at, name
    \\expect SELECT count(*) FROM items
    \\expect SELECT name FROM items WHERE id = $none
    \\let name = SELECT name FROM items WHERE id = $five
    \\ann GET /
    \\
;

/// Every line `repl` prints in the test language is typed back under
/// its step, and holds: the second run fails nothing, asks nothing
/// more at its end, and prints the same lines.
fn lines_typed_back(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const first = try repl(shell, dir, "empty", typed_steps);
    errdefer std.debug.print("first: {s}\n{s}\n", .{ first.stdout, first.stderr });
    try std.testing.expectEqualStrings("", first.stderr);
    try std.testing.expectEqual(@as(u8, 0), first.exit);
    // What is typed back is whole, with its hidden characters written out.
    const told = "    given {\"text\": \"caf\u{e9} \\u202ex\\u200b \\\"q\\\" \\\\\", " ++
        "\"long\": \"" ++
        typed_long ++ "\"}\n";
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, told) != null);
    // An id is its digits, as a row takes it, and its name is said beside.
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "    -> " ++
        "eb71a408368bdf1a2a114de8831fb202, \"caf\u{e9} \\u202ex\\u200b\", 1767225600000, null, " ++
        "1.5, -3\n    ($one is eb71a408368bdf1a2a114de8831fb202)\n") != null);
    const expected = [_][]const u8{
        "    -> ask ok\n",
        "    -> ok\n",
        "    -> answer_failed ok\n",
        "    -> empty\n",
        "    -> create_item name_missing\n",
        ", \"5\"\n",
        ", \"null\"\n",
        ", \"a, b\"\n",
        "    (no row)\n",
        "    ($name is \"5\")\n",
    };
    for (expected) |line| {
        errdefer std.debug.print("not printed: {s}", .{line});
        try std.testing.expect(std.mem.indexOf(u8, first.stdout, line) != null);
    }
    // No hidden character reaches the terminal.
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "\u{202e}") == null);
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "\u{200b}") == null);

    const copied = try lines_copied(arena, first.stdout);
    try std.testing.expect(std.mem.count(u8, copied, "\n") >= 25);
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, copied, "    given "));
    const second = try repl(shell, dir, "empty", try typed_back(arena, typed_steps, first.stdout));
    errdefer std.debug.print("second: {s}\n{s}\n", .{ second.stdout, second.stderr });
    try std.testing.expectEqualStrings("", second.stderr);
    try std.testing.expectEqual(@as(u8, 0), second.exit);
    try std.testing.expect(std.mem.indexOf(u8, second.stdout, "failed: ") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.stdout, "`kissly check` would") == null);
    try std.testing.expectEqualStrings(copied, try lines_copied(arena, second.stdout));
    // Nothing is said of the end before a `given` is under each end.
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "`kissly check` would") != null);
}

/// Rows that an `expect` cannot hold are not printed as lines of one:
/// more than 64 of them, several in no order.
fn rows_not_typed(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    var steps: std.ArrayListUnmanaged(u8) = .empty;
    for (0..65) |number| {
        try steps.writer(arena).print("ann POST /items/$i{d} {{\"name\": \"n{d:0>2}\"}}\n", .{
            number, number,
        });
    }
    try steps.appendSlice(arena, "expect SELECT name FROM items ORDER BY name\n" ++
        "expect SELECT name FROM items ORDER BY name LIMIT 64\n" ++
        "expect SELECT name FROM items LIMIT 2\n" ++
        "expect SELECT name FROM items LIMIT 1\n");
    const first = try repl(shell, dir, "empty", steps.items);
    errdefer std.debug.print("first: {s}\n{s}\n", .{ first.stdout, first.stderr });
    try std.testing.expectEqual(@as(u8, 0), first.exit);
    // 65 rows: the first 64 as values, and why they are no lines.
    try std.testing.expectEqual(@as(usize, 64 + 2), std.mem.count(u8, first.stdout, "    row  "));
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "    row       n63\n    (1 more " ++
        "row: an `expect` holds at most 64 rows, so these are not lines of one. Select " ++
        "fewer)\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "    row       n01\n    (several " ++
        "rows in no order are not lines of an `expect`. Add `ORDER BY` with a column that " ++
        "tells them apart)\n") != null);
    // 64 rows, and one row of a query in no order: lines, which hold.
    try std.testing.expectEqual(@as(usize, 64 + 1), std.mem.count(u8, first.stdout, "    -> n"));
    const second = try repl(shell, dir, "empty", try typed_back(arena, steps.items, first.stdout));
    errdefer std.debug.print("second: {s}\n{s}\n", .{ second.stdout, second.stderr });
    try std.testing.expectEqualStrings("", second.stderr);
    try std.testing.expectEqual(@as(u8, 0), second.exit);
    try std.testing.expect(std.mem.indexOf(u8, second.stdout, "failed: ") == null);
}

/// What `repl` says of an action is so: `no action took it` only of a
/// request that was declined, and a wrong `given` is a step played whole.
fn said_true(shell: *Shell, dir: std.fs.Dir) !void {
    // A handle that ends its process ran: it is not said that none did.
    const exits = try repl(shell, dir, "empty", "ann POST /says/$one {\"mode\": \"exit\"}\n" ++
        "ann GET /\n");
    errdefer std.debug.print("exits: {s}\n{s}\n", .{ exits.stdout, exits.stderr });
    try std.testing.expectEqual(@as(u8, 1), exits.exit);
    try std.testing.expect(std.mem.indexOf(u8, exits.stdout, "no action took it") == null);
    try std.testing.expect(std.mem.startsWith(u8, exits.stdout, empty_start ++
        "00:00:00 > ann POST /says/$one {\"mode\": \"exit\"}\nfailed: the steps\n"));
    try std.testing.expect(std.mem.indexOf(u8, exits.stdout, "a handler ended the process it " ++
        "runs in\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, exits.stdout, "\n1 step played, 1 failed, 1 " ++
        "not played\n"));

    // A `given` that is not what the worker was told: said, and the end
    // is played all the same, so the steps after it stand on it.
    const given = try repl(shell, dir, "empty", "ann POST /asks/$one {\"n\": 1}\n" ++
        "answer $one ends answered {\"text\": \"done\"}\n    given {\"n\": 2}\n" ++
        "expect SELECT name FROM items\n    -> done\n" ++
        "answer $one ends timed out\n");
    errdefer std.debug.print("given: {s}\n{s}\n", .{ given.stdout, given.stderr });
    try std.testing.expectEqual(@as(u8, 2), given.exit);
    try std.testing.expect(std.mem.indexOf(u8, given.stdout, "^^^^^^^^ it was given " ++
        "{\"n\": 1}\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, given.stdout, "    given {\"n\": 1}\n    -> ok\n" ++
        "    handle    ok\n      write   UPDATE items SET name = 'done' WHERE id = $one\n" ++
        "failed: the steps\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, given.stdout, "no step after this one is played") ==
        null);
    // The worker ended: it does not end again.
    try std.testing.expect(std.mem.startsWith(u8, given.stderr, "error[worker_unasked]: "));
    try std.testing.expect(std.mem.endsWith(u8, given.stdout, "\n3 steps played, 1 failed, 1 " ++
        "not played\n"));
}

const end_asked_words = "every step held. As a test, `kissly check` would still fail these " ++
    "steps at their end:\nfailed: the steps\n";

/// `repl` whose steps all hold says, at its end, what `kissly check`
/// would still ask of them as a test: a `given` under each worker's end,
/// and no worker that still runs. Its exit code is the steps'.
fn end_asked(shell: *Shell, dir: std.fs.Dir) !void {
    const ask = "ann POST /asks/$one {\"n\": 1}\n";
    const ungiven = try repl(shell, dir, "empty", ask ++ "answer $one ends answered " ++
        "{\"text\": \"done\"}\n    -> ok\n");
    errdefer std.debug.print("ungiven: {s}\n{s}\n", .{ ungiven.stdout, ungiven.stderr });
    try std.testing.expectEqual(@as(u8, 0), ungiven.exit);
    try std.testing.expectEqualStrings("", ungiven.stderr);
    try std.testing.expect(std.mem.indexOf(u8, ungiven.stdout, end_asked_words ++
        " --> standard input:2:1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, ungiven.stdout, " it does not say what the " ++
        "worker was told: no `given` under it\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, ungiven.stdout, "  = add: under standard " ++
        "input:2\n      given {\"n\": 1}\n\nAnd before it plays a test, `kissly check` " ++
        "refuses one with a step that has no `->` under it: 1 of these steps has none.\n" ++
        "2 steps played\n"));

    const running = try repl(shell, dir, "empty", ask);
    errdefer std.debug.print("running: {s}\n{s}\n", .{ running.stdout, running.stderr });
    try std.testing.expectEqual(@as(u8, 0), running.exit);
    try std.testing.expect(std.mem.indexOf(u8, running.stdout, end_asked_words ++
        " --> standard input:1:1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, running.stdout, "`answer $one` still runs at " ++
        "the end of the test") != null);
    try std.testing.expect(std.mem.endsWith(u8, running.stdout, "\n1 step played\n"));

    // With both, nothing more is asked; and after a step that failed,
    // which `check` ends at, the end is not spoken of.
    const whole = ask ++ "answer $one ends answered {\"text\": \"done\"}\n    given {\"n\": 1}\n";
    const held = try repl(shell, dir, "empty", whole);
    try std.testing.expectEqual(@as(u8, 0), held.exit);
    try std.testing.expect(std.mem.indexOf(u8, held.stdout, "`kissly check` would") == null);
    const failed = try repl(shell, dir, "empty", ask ++ "ann POST /items/$two {\"name\": " ++
        "\"\"}\n    -> create_item ok\n");
    try std.testing.expectEqual(@as(u8, 1), failed.exit);
    try std.testing.expect(std.mem.indexOf(u8, failed.stdout, "`kissly check` would") == null);
}

/// `kissly check` on a worker's end whose data is more than the server
/// takes once its names have their values: the test fails with the size,
/// by the check `repl` refuses the step with (`steps_refused`). It was
/// an assertion of the server's that failed.
fn end_large_in_check(shell: *Shell, dir: std.fs.Dir) !void {
    const ids = "\"$a\", " ** 129 ++ "\"$a\"";
    try dir.writeFile(.{ .sub_path = "tests/large.test", .data = "test: an end over the " ++
        "size\n\nann POST /asks/$a {}\n    -> ask ok\n" ++
        "answer $a ends answered {\"text\": [" ++ ids ++ "]}\n    given {}\n    -> ok\n" });
    defer dir.deleteFile("tests/large.test") catch {};

    const checked = try shell.exec_raw("{cli} check tests/large.test", .{
        .cli = project_tests.cli_exe,
    });
    errdefer std.debug.print("check: {}\n{s}\n{s}\n", .{
        checked.term, checked.stdout, checked.stderr,
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, checked.term);
    try std.testing.expect(std.mem.startsWith(u8, checked.stdout, "failed: an end over the " ++
        "size\n --> tests/large.test:5:25\n"));
    try std.testing.expect(std.mem.indexOf(u8, checked.stdout, " with the values of its " ++
        "`$names` it is 4690 bytes, and a worker gives its action at most 4096\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, checked.stdout, "1 of 1 test failed\n") != null);
}

/// A pipe is read to its end before the project's lock is taken: while
/// one run waits for its steps, another is played to its end.
fn pipe_read_first(shell: *Shell, dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = steps_path, .data = "ann GET /\n" });
    // The first run's pipe is held open, and nothing is sent, until
    // the second has ended. Were the lock taken first, the second would
    // wait for the first: `timeout` ends it then, and nothing is in
    // `second.txt`.
    const script =
        \\mkfifo steps.pipe
        \\exec 3<>steps.pipe
        \\"$0" repl empty < steps.pipe 3>&- > first.txt 2>&1 &
        \\sleep 2
        \\timeout 120 "$0" repl empty < "$1" 3>&- > second.txt 2>&1
        \\echo "second: $?"
        \\wc -c < first.txt
        \\echo 'ann GET /' >&3
        \\exec 3>&-
        \\wait
        \\echo "first: $?"
        \\rm steps.pipe
    ;
    const result = try shell.exec_raw("sh -c {script} {cli} {steps}", .{
        .script = script,
        .cli = project_tests.cli_exe,
        .steps = steps_path,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqualStrings("second: 0\n0\nfirst: 0\n", result.stdout);
    for ([_][]const u8{ "first.txt", "second.txt" }) |path| {
        const said = try dir.readFileAlloc(shell.arena.allocator(), path, 1 << 20);
        try std.testing.expect(std.mem.endsWith(u8, said, "\n1 step played\n"));
        try dir.deleteFile(path);
    }
    // The file the steps were held in has no name.
    var framework = try dir.openDir("framework", .{ .iterate = true });
    defer framework.close();

    var entries = framework.iterate();
    while (try entries.next()) |entry| {
        try std.testing.expect(!std.mem.startsWith(u8, entry.name, ".repl-input"));
    }
}

/// Whoever reads what `repl` or `check` prints may go before the end:
/// that is no fault, and nothing is said of it.
fn reader_gone(shell: *Shell, dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = steps_path, .data = "ann GET /\n" ** 50 });
    const commands = [_][]const u8{
        "\"$0\" repl empty < \"$1\" 2> gone.txt | true",
        "\"$0\" check tests/items.test 2> gone.txt | true",
    };
    for (commands) |script| {
        const result = try shell.exec_raw("sh -c {script} {cli} {steps}", .{
            .script = script,
            .cli = project_tests.cli_exe,
            .steps = steps_path,
        });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
        const said = try dir.readFileAlloc(shell.arena.allocator(), "gone.txt", 1 << 20);
        try std.testing.expectEqualStrings("", project_tests_check.machine_first_left_out(said));
        try dir.deleteFile("gone.txt");
    }
}

/// `repl` empties its own folder, a folder of the project: where a
/// link stands on the way to it, nothing is emptied and it is said.
fn link_not_followed(shell: *Shell, dir: std.fs.Dir) !void {
    try dir.deleteTree("framework/check/runs");
    try dir.makePath("elsewhere/repl");
    try dir.writeFile(.{ .sub_path = "elsewhere/repl/kept.txt", .data = "kept" });
    try dir.symLink("../../elsewhere", "framework/check/runs", .{});
    defer dir.deleteTree("elsewhere") catch {};
    defer dir.deleteFile("framework/check/runs") catch {};

    const played = try repl(shell, dir, "empty", "ann GET /\n");
    errdefer std.debug.print("{s}\n{s}\n", .{ played.stdout, played.stderr });
    try std.testing.expectEqual(@as(u8, 2), played.exit);
    try std.testing.expect(std.mem.startsWith(u8, played.stderr, "error[repl_failed]: the " ++
        "steps could not be played to their end\n  = cause: a folder on the way to " ++
        "framework/check/runs/repl, where `repl` keeps its files, is a link, "));
    try dir.access("elsewhere/repl/kept.txt", .{});
    try std.testing.expectError(error.FileNotFound, dir.access("elsewhere/repl/site.db", .{}));

    // A file there is a file, and is said as one.
    try dir.deleteFile("framework/check/runs");
    try dir.writeFile(.{ .sub_path = "framework/check/runs", .data = "kept" });
    const file = try repl(shell, dir, "empty", "ann GET /\n");
    errdefer std.debug.print("{s}\n{s}\n", .{ file.stdout, file.stderr });
    try std.testing.expectEqual(@as(u8, 2), file.exit);
    try std.testing.expect(std.mem.startsWith(u8, file.stderr, "error[repl_failed]: the " ++
        "steps could not be played to their end\n  = cause: on the way to " ++
        "framework/check/runs/repl, where `repl` keeps its files, a file is where a folder " ++
        "would be. Take the file away\n"));
}

/// Three workers with one failure action, whose times end in one step:
/// the end the step names, the second's, is shown its own action, by its
/// run and not as the first or the last of that name, with the rows and
/// the write of that action; the others' stand under `ran`. What is
/// printed holds when typed back.
fn ends_own(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const steps = "ann POST /items/$two {\"name\": \"Milk\"}\n" ++
        "ann POST /says/$one {\"mode\": \"echo\"}\n" ++
        "ann POST /says/$two {\"mode\": \"echo\"}\n" ++
        "ann POST /says/$three {\"mode\": \"echo\"}\n" ++
        "echo $two ends timed out\n";
    const first = try repl(shell, dir, "empty", steps);
    errdefer std.debug.print("first: {s}\n{s}\n", .{ first.stdout, first.stderr });
    try std.testing.expectEqual(@as(u8, 0), first.exit);
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "00:00:00 > echo $two ends " ++
        "timed out\n" ++
        "    given {}\n" ++
        "    -> echo_failed ok\n" ++
        "    prefetch  item  1 row  name said\n" ++
        "    handle    ok\n" ++
        "      write   UPDATE items SET name = 'late' WHERE id = $two\n" ++
        "    ran       echo_failed (missing), then echo_failed (missing)\n") != null);
    // A worker asked for writes the framework's own row, which is no row
    // of the project's: the update that met none is said all the same.
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "      asked   echo $three {}\n" ++
        "    render    Said\n" ++
        "    (no row changed: no write of this step met a row)\n") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, first.stdout, "(no row changed"));
    const second = try repl(shell, dir, "empty", try typed_back(arena, steps, first.stdout));
    errdefer std.debug.print("second: {s}\n{s}\n", .{ second.stdout, second.stderr });
    try std.testing.expectEqual(@as(u8, 0), second.exit);
    try std.testing.expect(std.mem.indexOf(u8, second.stdout, "failed: ") == null);
}

/// Whether this machine lets a program mount a small disk of its own
/// (`unshare`): the tests of a disk with no room left need one.
fn disk_small_can(shell: *Shell) !bool {
    const probe = shell.exec_raw("unshare -Urm mount -t tmpfs -o size=64k none /mnt", .{}) catch {
        return false;
    };
    return probe.term == .Exited and probe.term.Exited == 0;
}

/// A step whose actions could not all be recorded fails in words, and no
/// step after it is played; a request that no action took fails too. With
/// no `->` under it, such a step said nothing, and the run ended 0.
fn unrecorded_fails(shell: *Shell, dir: std.fs.Dir) !void {
    const untaken = try repl(shell, dir, "empty", "let path = SELECT 'a/b'\n" ++
        "ann GET /peeks/$path\nann GET /\n");
    errdefer std.debug.print("untaken: {s}\n{s}\n", .{ untaken.stdout, untaken.stderr });
    try std.testing.expectEqual(@as(u8, 1), untaken.exit);
    try std.testing.expect(std.mem.indexOf(u8, untaken.stdout, "^ no action took it\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, untaken.stdout, "\n3 steps played, 1 failed\n"));

    if (!try disk_small_can(shell)) return;
    try dir.writeFile(.{ .sub_path = steps_path, .data = "ann GET /\n" ** 300 });
    // Where the disk ends in a record differs with its size: one that is
    // cut short is refused, one that is not written at all fails its step.
    var unwritten: u32 = 0;
    for ([_][]const u8{ "300k", "500k", "700k", "900k", "1100k", "1300k" }) |size| {
        const result = try shell.exec_raw("unshare -Urm sh -c {script} {cli} {steps} {size}", .{
            .script = "mount -t tmpfs -o size=\"$2\" none framework/check/runs && " ++
                "exec \"$0\" repl empty < \"$1\"",
            .cli = project_tests.cli_exe,
            .steps = steps_path,
            .size = size,
        });
        errdefer std.debug.print("{s}: {}\n{s}\n{s}\n", .{
            size, result.term, result.stdout, result.stderr,
        });
        try std.testing.expect(result.term == .Exited);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\n300 steps played") == null);
        if (result.term.Exited == 2) {
            try std.testing.expect(std.mem.indexOf(u8, result.stderr, "  = cause: a record " ++
                "of what a step ran is cut short, which a disk with no room left does\n") != null);
            continue;
        }
        try std.testing.expectEqual(@as(u8, 1), result.term.Exited);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "^ what it ran is not all " ++
            "known: 1 of the records of its actions could not be kept (a disk with no room " ++
            "left does this)\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\nno step after this one " ++
            "is played: ") != null);
        unwritten += 1;
    }
    try std.testing.expect(unwritten > 0);
}

/// Standard input that cannot be read, or kept until it is played: a
/// refusal in words, exit 2, and no build.
fn input_unread(shell: *Shell, dir: std.fs.Dir) !void {
    _ = dir;
    const read = "error[repl_failed]: the steps could not be read\n  = cause: ";
    const cases = [_][2][]const u8{
        .{ "\"$0\" repl empty <&-", read ++ "standard input is closed\n" },
        .{ "\"$0\" repl empty < .", read ++ "standard input is a folder\n" },
        .{
            "unshare -Urm sh -c 'mount -t tmpfs -o size=64k none framework && " ++
                "head -c 300000 /dev/zero | tr \"\\0\" x | \"$0\" repl empty' \"$0\"",
            "error[folder_not_writable]: the build cannot write in framework/, or " ++
                "operations.json\n  = cause: the disk is full\n",
        },
    };
    for (cases, 0..) |case, number| {
        if (number == 2 and !try disk_small_can(shell)) continue;
        const result = try shell.exec_raw("sh -c {script} {cli}", .{
            .script = case[0],
            .cli = project_tests.cli_exe,
        });
        errdefer std.debug.print("{s}: {}\n{s}\n{s}\n", .{
            case[0], result.term, result.stdout, result.stderr,
        });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 2 }, result.term);
        try std.testing.expectEqualStrings("", result.stdout);
        try std.testing.expect(std.mem.startsWith(u8, result.stderr, case[1]));
    }
}

const columns_33 = "1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, " ++
    "22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33";

/// Two more rows that an `expect` cannot hold: one with an infinite
/// number, one of over 32 values. `repl` prints them as `row`, with the
/// reason, and plays on; `check` fails a test for the first in words.
/// Both were an assertion that failed, `check`'s on `main` too.
fn rows_no_values(shell: *Shell, dir: std.fs.Dir) !void {
    try repl_expect(shell, dir, "empty", "expect SELECT 1, 1e999, -1e999\n" ++
        "expect SELECT " ++ columns_33 ++ "\n" ++
        "expect SELECT " ++ columns_33[0 .. columns_33.len - 4] ++ "\n", .{
        .exit = 0,
        .stdout = empty_start ++
            "00:00:00 > expect SELECT 1, 1e999, -1e999\n" ++
            "    row       1, (an infinite number), (an infinite number below zero)\n" ++
            "    (an infinite number is no value of an `expect`, so these are not lines of " ++
            "one)\n" ++
            "00:00:00 > expect SELECT " ++ columns_33 ++ "\n" ++
            "    row       " ++ columns_33 ++ "\n" ++
            "    (a row of an `expect` is at most 32 values, and these have 33, so they are " ++
            "not lines of one. Select fewer columns)\n" ++
            "00:00:00 > expect SELECT " ++ columns_33[0 .. columns_33.len - 4] ++ "\n" ++
            "    -> " ++ columns_33[0 .. columns_33.len - 4] ++ "\n" ++
            "3 steps played\n",
        .stderr = "",
    });

    const tests = [_][2][]const u8{
        .{ "expect SELECT 1e999\n    -> 1\n", "^ the row holds an infinite number, which a " ++
            "row cannot say\n" },
        .{ "let big = SELECT -1e999\n", "^ the value is an infinite number, which no value " ++
            "of a test is\n" },
    };
    for (tests) |case| {
        try dir.writeFile(.{ .sub_path = "tests/infinite.test", .data = try std.fmt.allocPrint(
            shell.arena.allocator(),
            "test: an infinite number\n\n{s}",
            .{case[0]},
        ) });
        defer dir.deleteFile("tests/infinite.test") catch {};

        const checked = try shell.exec_raw("{cli} check tests/infinite.test", .{
            .cli = project_tests.cli_exe,
        });
        errdefer std.debug.print("check: {}\n{s}\n{s}\n", .{
            checked.term, checked.stdout, checked.stderr,
        });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, checked.term);
        try std.testing.expect(std.mem.indexOf(u8, checked.stdout, case[1]) != null);
    }
}

/// The end says everything `check` would still ask: the worker that
/// still runs and the end with no `given`, both, and that a test's file
/// with a step that has no `->` is refused before it is played.
fn end_says_all(shell: *Shell, dir: std.fs.Dir) !void {
    const said = try repl(shell, dir, "empty", "ann POST /asks/$one {\"n\": 1}\n" ++
        "ann POST /asks/$two {\"n\": 2}\n    -> ask ok\n" ++
        "answer $one ends answered {\"text\": \"done\"}\n");
    errdefer std.debug.print("said: {s}\n{s}\n", .{ said.stdout, said.stderr });
    try std.testing.expectEqual(@as(u8, 0), said.exit);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, said.stdout, "every step held."));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, said.stdout, "failed: the steps"));
    const runs = std.mem.indexOf(u8, said.stdout, "`answer $two` still runs at the end of the " ++
        "test\n").?;
    const ungiven = std.mem.indexOf(u8, said.stdout, " it does not say what the worker was " ++
        "told: no `given` under it\n").?;
    try std.testing.expect(runs < ungiven);
    try std.testing.expect(std.mem.endsWith(u8, said.stdout, "      given {\"n\": 1}\n\n" ++
        "And before it plays a test, `kissly check` refuses one with a step that has no `->` " ++
        "under it: 2 of these steps have none.\n3 steps played\n"));
}

/// With standard output closed, nothing that is printed is written into
/// a file the command opens: the project's lock took its number.
fn output_closed(shell: *Shell, dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = steps_path, .data = "ann GET /\n" });
    const commands = [_][]const u8{
        "\"$0\" repl empty < \"$1\" >&-",
        "\"$0\" check tests/items.test >&-",
    };
    for (commands) |script| {
        const result = try shell.exec_raw("sh -c {script} {cli} {steps}", .{
            .script = script,
            .cli = project_tests.cli_exe,
            .steps = steps_path,
        });
        errdefer std.debug.print("{s}: {}\n{s}\n", .{ script, result.term, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
        try std.testing.expectEqual(@as(u64, 0), (try dir.statFile("framework/check.lock")).size);
    }
}
