//! Project tests: the requests `kissly check` makes up
//! (`check_random.zig`), end to end, on a project with a mistake of each
//! kind it can know: found, shortened, written as a test, shown again
//! until it is mended, and then said to be. And on a project with a
//! mistake that only a late cron shows: found by the runs that make crons
//! late, and stood at by a written test with `runs late`.
//!
//! Three tests, each with a project of its own: they run in different
//! processes, and each has the time one test may take
//! (`test_runner.zig`). The second begins with a `check` that finds the
//! mistakes, as the first does: some eight seconds more.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const Shell = @import("shell.zig");

const found_path = "framework/check/found";

/// An item is taken once: what a second taking comes to was not thought
/// of.
const take_item =
    \\import { assert } from "kissly";
    \\import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext } from "kissly";
    \\import type { WriteDb, RenderContext, Page } from "kissly";
    \\
    \\// [route] .take_item
    \\// match POST /items/:id/take
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .take_item
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .take_item
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  if (!ctx.prefetched.item) return "not_found";
    \\  assert(ctx.prefetched.item.name !== "taken");
    \\  db.execute("UPDATE items SET name = 'taken' WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  return "ok";
    \\}
    \\
    \\// [render] .take_item
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  if (ctx.status === "ok") page.sig({ message: "Taken." });
    \\  if (ctx.status === "not_found") page.sig({ message: "It is gone." });
    \\}
    \\
;
/// Kept in memory from one request to the next.
const count_visits =
    \\import type { RenderContext, Page } from "kissly";
    \\
    \\let visits = 0;
    \\
    \\// [route] .count_visits
    \\// match GET /visits
    \\export function route() {
    \\  return {};
    \\}
    \\
    \\// [prefetch] .count_visits
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .count_visits
    \\export function handle(): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .count_visits
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  visits += 1;
    \\  if (ctx.status === "ok") page.html(`<p>${visits} visits</p>`, {});
    \\}
    \\
;
/// Ends the process that every request is answered in.
const close_shop =
    \\import type { RouteRequest, HandleContext, RenderContext, Page } from "kissly";
    \\
    \\// [route] .close_shop
    \\// match POST /close
    \\export function route(req: RouteRequest) {
    \\  return { data: { at_once: JSON.parse(req.body).at_once === true } };
    \\}
    \\
    \\// [prefetch] .close_shop
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .close_shop
    \\export function handle(ctx: HandleContext): string {
    \\  if (ctx.data.at_once) process.kill(process.pid, "SIGKILL");
    \\  return "ok";
    \\}
    \\
    \\// [render] .close_shop
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.sig({ message: "Closed." });
    \\}
    \\
;

/// Its route refuses what no page sends, which is no mistake of its.
const ring_bell =
    \\import type { RouteRequest, RenderContext, Page } from "kissly";
    \\
    \\// [route] .ring_bell
    \\// match POST /bell
    \\export function route(req: RouteRequest) {
    \\  if (JSON.parse(req.body).loud === true) return null;
    \\  return {};
    \\}
    \\
    \\// [prefetch] .ring_bell
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .ring_bell
    \\export function handle(): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .ring_bell
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.sig({ message: "Rung." });
    \\}
    \\
;

/// A worker, the action that asks for it, and the three its end runs.
/// Its failure action was written for a failure that says nothing, and
/// there is none: no test of the project ends the worker in a failure,
/// so only the ends `check` gives it come to that.
const send_note =
    \\import { assert, worker, action } from "kissly";
    \\import type { RouteRequest, HandleContext, WriteDb } from "kissly";
    \\import type { RenderContext, Page, WorkerContext } from "kissly";
    \\
    \\// [route] .send_note
    \\// match POST /notes/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: JSON.parse(req.body) };
    \\}
    \\
    \\// [prefetch] .send_note
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .send_note
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, 'noting', ?2)",
    \\    [ctx.id, ctx.now], { rows: "any" },
    \\  );
    \\  worker.note(ctx.id, { text: String(ctx.data.text) });
    \\  return "ok";
    \\}
    \\
    \\// [render] .send_note
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.sig({ message: "Sending." });
    \\}
    \\
    \\// [worker] .note
    \\// timeout 30s
    \\// failed .note_failed
    \\export async function note(ctx: WorkerContext<{ text: string }>) {
    \\  if (ctx.data.text === "") return action.note_lost(ctx.id, {});
    \\  action.noted(ctx.id, { text: ctx.data.text });
    \\}
    \\
    \\// [prefetch] .noted
    \\export function noted_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .noted
    \\export function noted(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'noted' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .note_lost
    \\export function note_lost_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .note_lost
    \\export function note_lost(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'lost' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .note_failed
    \\export function note_failed_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .note_failed
    \\export function note_failed(ctx: HandleContext, db: WriteDb): string {
    \\  assert(ctx.data.reason === "");
    \\  db.execute("UPDATE items SET name = 'unsent' WHERE id = ?1", [ctx.id], { rows: "any" });
    \\  return "ok";
    \\}
    \\
;

const day_test =
    \\test: a day in the shop
    \\
    \\ann POST /items/$lamp {"name": "Lamp"}
    \\    -> create_item ok
    \\ann POST /items/$lamp/take
    \\    -> take_item ok
    \\ben POST /items/$none/take
    \\    -> take_item not_found
    \\ann POST /close {"at_once": false}
    \\    -> close_shop ok
    \\ann POST /bell {"loud": false}
    \\    -> ring_bell ok
    \\ann POST /notes/$note {"text": "hello"}
    \\    -> send_note ok
    \\note $note ends noted {"text": "hello"}
    \\    given {"text": "hello"}
    \\    -> ok
    \\
;

/// What the report says of the worker's ends, once nothing fails: every
/// one a run was dealt was given, and the action no test ends it with is
/// named.
const never_ended = "never ended    note note_lost: a test that ends it so says what its " ++
    "data is\n";

const Mistake = struct {
    path: []const u8,
    source: []const u8,
    /// The file of the test it makes, and its name.
    file: []const u8,
    name: []const u8,
    /// The least that shows it, and how its last step is written.
    steps: u32,
    last: []const u8,
    /// The mistake mended, and its test's last answer then.
    from: []const u8,
    to: []const u8,
    mended: []const u8,
};

const mistakes = [_]Mistake{
    .{
        .path = "src/close_shop.ts",
        .source = close_shop,
        .file = "close_shop_stopped.test",
        .name = "close_shop: it ended its process, or gave no answer",
        .steps = 1,
        .last = " POST /close {\"at_once\": true}\n    -> close_shop ok\n",
        .from = "process.kill(process.pid, \"SIGKILL\");",
        .to = "return \"ok\";",
        .mended = "    -> close_shop ok\n",
    },
    .{
        .path = "src/count_visits.ts",
        .source = count_visits,
        .file = "count_visits_differs.test",
        .name = "count_visits: asked the same again, the handlers answer otherwise",
        // The second is the one that differs, whichever is asked first.
        .steps = 2,
        .last = " GET /visits\n    -> count_visits ok\n",
        .from = "  visits += 1;\n",
        .to = "",
        .mended = "    -> count_visits ok\n",
    },
    .{
        .path = "src/take_item.ts",
        .source = take_item,
        .file = "take_item_assert.test",
        .name = "take_item: an `assert` in it did not hold",
        // Made, taken, and taken again.
        .steps = 3,
        .last = "/take\n    -> take_item ok\n",
        .from = "  assert(ctx.prefetched.item.name !== \"taken\");\n",
        .to = "  if (ctx.prefetched.item.name === \"taken\") return \"not_found\";\n",
        .mended = "    -> take_item not_found\n",
    },
    .{
        .path = "src/send_note.ts",
        .source = send_note,
        .file = "note_failed_assert.test",
        .name = "note_failed: an `assert` in it did not hold",
        // Asked for, and ended in one of the three failures: which of
        // them is the first run's that asked.
        .steps = 2,
        .last = "\n    -> note_failed ok\n",
        .from = "  assert(ctx.data.reason === \"\");\n",
        .to = "",
        .mended = "    -> note_failed ok\n",
    },
};

/// The actions with a mistake each, one with none, and a test of them.
fn mistakes_write(dir: std.fs.Dir) !void {
    try project_tests_check.items_write(dir);
    for (&mistakes) |*mistake| try dir.writeFile(.{
        .sub_path = mistake.path,
        .data = mistake.source,
    });
    try dir.writeFile(.{ .sub_path = "src/ring_bell.ts", .data = ring_bell });
    try dir.writeFile(.{ .sub_path = "tests/day.test", .data = day_test });
}

test "scaffolded project: check finds each mistake, and shows it again until it is mended" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try mistakes_write(dir);
    try shell.pushd(project);
    defer shell.popd();

    const arena = shell.arena.allocator();
    const first = try check_run(shell, 1);
    errdefer std.debug.print("{s}\n{s}\n", .{ first.stdout, first.stderr });
    try ends_expect(first.stdout, ": 4 mistakes found\n");
    for (&mistakes) |*mistake| try mistake_expect(arena, dir, mistake, first.stdout);
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));

    // Played again: the same ones, from their files, and no new file.
    const second = try check_run(shell, 1);
    try ends_expect(second.stdout, ": 4 mistakes found\n");
    for (&mistakes) |*mistake| try mistake_expect(arena, dir, mistake, second.stdout);
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));
}

test "scaffolded project: check says what a test it made needs, once its mistake is mended" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try mistakes_write(dir);
    try shell.pushd(project);
    defer shell.popd();

    // The tests to mend are those that `check` makes, so it makes them.
    const found = try check_run(shell, 1);
    errdefer std.debug.print("{s}\n{s}\n", .{ found.stdout, found.stderr });
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));
    try mended_expect(shell, dir);
}

/// Of `count_visits`: a handler that remembers, and ends its process for
/// it. Its first mistake ends most runs before they have come to their
/// end, and a process that was asked before ends sooner.
const visits_from = "  visits += 1;\n";
const visits_to = visits_from ++
    "  if (visits === 3) process.kill(process.pid, \"SIGKILL\");\n";

test "scaffolded project: check finds what a handler remembers, though it ends its process too" {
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
    const arena = shell.arena.allocator();
    assert(std.mem.count(u8, count_visits, visits_from) == 1);
    try dir.writeFile(.{
        .sub_path = "src/count_visits.ts",
        .data = try std.mem.replaceOwned(u8, arena, count_visits, visits_from, visits_to),
    });
    try shell.pushd(project);
    defer shell.popd();

    const found = try check_run(shell, 1);
    errdefer std.debug.print("{s}\n{s}\n", .{ found.stdout, found.stderr });
    try ends_expect(found.stdout, ": 2 mistakes found\n");
    try std.testing.expectEqual(@as(u32, 2), try files_count(dir));
    // Each has a test that fails on a new process: none "came once".
    try std.testing.expect(std.mem.indexOf(u8, found.stdout, "it came once") == null);
    for ([_]struct { file: []const u8, visits: u32 }{
        .{ .file = "count_visits_differs.test", .visits = 2 },
        .{ .file = "count_visits_stopped.test", .visits = 3 },
    }) |expected| {
        const path = try shell.fmt("{s}/{s}", .{ found_path, expected.file });
        const text = try dir.readFileAlloc(arena, path, 1 << 20);
        try std.testing.expectEqual(
            @as(usize, expected.visits),
            std.mem.count(u8, text, " GET /visits\n"),
        );
    }
}

test "scaffolded project: a test check made that a person changed is kept, and refused" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try mistakes_write(dir);
    try shell.pushd(project);
    defer shell.popd();

    const arena = shell.arena.allocator();
    const found = try check_run(shell, 1);
    errdefer std.debug.print("{s}\n{s}\n", .{ found.stdout, found.stderr });
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));

    // A person mends the first into a test to keep, and their hand slips:
    // a status its action does not have. Their work is not deleted.
    const path = try shell.fmt("{s}/{s}", .{ found_path, mistakes[0].file });
    const written = try dir.readFileAlloc(arena, path, 1 << 20);
    try std.testing.expect(std.mem.endsWith(u8, written, " ok\n"));
    const slipped = try std.mem.concat(arena, u8, &.{
        written[0 .. written.len - " ok\n".len], " okk\n",
    });
    try dir.writeFile(.{ .sub_path = path, .data = slipped });
    for (0..2) |_| {
        const refused = try check_run(shell, 1);
        errdefer std.debug.print("{s}\n{s}\n", .{ refused.stdout, refused.stderr });
        try std.testing.expectEqualStrings(slipped, try dir.readFileAlloc(arena, path, 1 << 20));
        for ([_][]const u8{
            try shell.fmt(" --> {s}:", .{path}),
            try shell.fmt("error[test_damaged]: {s} is not as `check` wrote it, and cannot be " ++
                "read as a test: it is kept as it is, and was not played\n", .{path}),
        }) |said| try std.testing.expectEqual(@as(usize, 1), std.mem.count(
            u8,
            refused.stderr,
            said,
        ));
        try std.testing.expect(std.mem.indexOf(u8, refused.stderr, "is removed") == null);
    }

    // One they changed that reads, and whose mistake is then mended, is
    // not written over either: not a byte of it.
    const theirs = try std.mem.concat(arena, u8, &.{ written, "\n\n" });
    try dir.writeFile(.{ .sub_path = path, .data = theirs });
    for (&mistakes) |*mistake| {
        const mended = try std.mem.replaceOwned(
            u8,
            arena,
            mistake.source,
            mistake.from,
            mistake.to,
        );
        try dir.writeFile(.{ .sub_path = mistake.path, .data = mended });
    }
    _ = try check_run(shell, 0);
    try std.testing.expectEqualStrings(theirs, try dir.readFileAlloc(arena, path, 1 << 20));

    // What `check` wrote and nobody touched is its own to remove, when the
    // project is no longer what it was made for.
    const own = try shell.fmt("{s}/{s}", .{ found_path, mistakes[1].file });
    try dir.deleteFile(mistakes[1].path);
    const gone = try check_run_any(shell);
    errdefer std.debug.print("{s}\n{s}\n", .{ gone.stdout, gone.stderr });
    const removed = try shell.fmt("note: {s} no longer fits the project, and is removed\n", .{own});
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, gone.stderr, removed));
    try std.testing.expectError(error.FileNotFound, dir.access(own, .{}));
}

/// Two tests such as `check` writes, whose mistake is gone, and that do
/// not pass as they are: what the first asks a worker for is never ended,
/// and the route refuses what the second sends. Written here, since which
/// requests a mistake is found with follows from the seed, and the seed
/// from all of the project's code and the SDK's.
const held_running = found_path ++ "/send_note_assert.test";
const held_running_text =
    \\test: send_note: an `assert` in it did not hold
    \\
    \\ann POST /notes/$note {"text": "hello"}
    \\    -> send_note ok
    \\
;
const held_refused = found_path ++ "/ring_bell_assert.test";
const held_refused_text =
    \\test: ring_bell: an `assert` in it did not hold
    \\
    \\ann POST /bell {"loud": true}
    \\    -> ring_bell ok
    \\
;

/// How `check` says what is missing, in a test whose worker still runs.
const held_running_note = "note: " ++ held_running ++
    " no longer fails as it did, and does not pass as a test yet:\n" ++
    "  line 3: `note $note` still runs at the end of the test\n" ++
    "  say how it ends, one of:\n" ++
    "  note $note ends note_lost {...}\n" ++
    "  note $note ends noted {...}\n" ++
    "  note $note ends threw   (or: timed out, no answer), which runs note_failed\n" ++
    "  under it, `given {...}`: what your rule says the worker was told; then its `->`\n" ++
    "  Keep it, and mend that in it: mv " ++ held_running ++ " tests/\n";
const held_refused_note = "note: " ++ held_refused ++
    " no longer fails as it did, and does not pass as a test yet:\n" ++
    "  line 4: no action took it\n" ++
    "  Keep it, and mend that in it: mv " ++ held_refused ++ " tests/\n";

/// Mended, each is said to be, and is a test to keep.
fn mended_expect(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    for (&mistakes) |*mistake| {
        assert(std.mem.count(u8, mistake.source, mistake.from) == 1);
        const mended = try std.mem.replaceOwned(
            u8,
            arena,
            mistake.source,
            mistake.from,
            mistake.to,
        );
        try dir.writeFile(.{ .sub_path = mistake.path, .data = mended });
    }
    try dir.writeFile(.{ .sub_path = held_running, .data = held_running_text });
    try dir.writeFile(.{ .sub_path = held_refused, .data = held_refused_text });
    const third = try check_run(shell, 0);
    errdefer std.debug.print("{s}\n{s}\n", .{ third.stdout, third.stderr });
    try ends_expect(third.stdout, ": nothing went wrong\n");
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, third.stdout, never_ended));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, third.stdout, "never ended"));
    for ([_][]const u8{ held_running_note, held_refused_note }) |note| {
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, third.stderr, note));
    }
    try kept_expect(shell, dir, held_running, third.stderr);
    for (&mistakes) |*mistake| {
        const path = try shell.fmt("{s}/{s}", .{ found_path, mistake.file });
        const text = try dir.readFileAlloc(arena, path, 1 << 20);
        try std.testing.expect(std.mem.endsWith(u8, text, mistake.mended));
        try kept_expect(shell, dir, path, third.stderr);
    }
}

/// Kept, a test does as `check` said of it: it passes, or it needs what
/// was named, and passes with it. Which of the two follows from the
/// requests drawn: the row that is taken twice is one a person made, or
/// one that `send_note` did, whose worker the test does not end.
fn kept_expect(shell: *Shell, dir: std.fs.Dir, path: []const u8, said: []const u8) !void {
    const arena = shell.arena.allocator();
    const keep = try shell.fmt(
        "note: {s} no longer fails. Keep it as a test: mv {s} tests/\n",
        .{ path, path },
    );
    const passes = std.mem.indexOf(u8, said, keep) != null;
    const text = try dir.readFileAlloc(arena, path, 1 << 20);
    const kept = try shell.fmt("tests/{s}", .{std.fs.path.basename(path)});
    try dir.rename(path, kept);
    defer dir.deleteFile(kept) catch {};

    if (!passes) {
        // What `send_note` told it, as the test sends it.
        const row = note_running(text) orelse return error.KeptTestNeedsNothing;
        const missing = try shell.fmt("`note {s}` still runs at the end of the test\n", .{row});
        try std.testing.expect(std.mem.indexOf(u8, said, missing) != null);
        _ = try kept_run(shell, kept, 1);
        // Its end written with no `given`, the failure shows the line.
        const end = try shell.fmt("{s}note {s} ends threw\n", .{ text, row });
        const answer = "    -> note_failed ok\n";
        try dir.writeFile(.{ .sub_path = kept, .data = try shell.fmt("{s}{s}", .{ end, answer }) });
        const untold = try kept_run(shell, kept, 1);
        try dir.writeFile(.{ .sub_path = kept, .data = try shell.fmt(
            "{s}    {s}\n{s}",
            .{ end, try given_shown(untold), answer },
        ) });
    }
    _ = try kept_run(shell, kept, 0);
}

fn kept_run(shell: *Shell, path: []const u8, exit: u8) ![]const u8 {
    const result = try shell.exec_raw("{cli} check {path}", .{
        .cli = project_tests.cli_exe,
        .path = path,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    return result.stdout;
}

/// The line a failure says to add, as it is pasted: what the note's worker
/// was told.
fn given_shown(stdout: []const u8) ![]const u8 {
    const said = "\n      given ";
    const start = (std.mem.indexOf(u8, stdout, said) orelse return error.GivenNotShown) + 7;
    return stdout[start..std.mem.indexOfScalarPos(u8, stdout, start, '\n').?];
}

/// The row a test asks the worker `note` for and does not end it on.
fn note_running(text: []const u8) ?[]const u8 {
    if (std.mem.indexOf(u8, text, "\nnote $") != null) return null;
    const asked = "POST /notes/";
    const start = (std.mem.indexOf(u8, text, asked) orelse return null) + asked.len;
    const end = std.mem.indexOfScalarPos(u8, text, start, ' ') orelse return null;
    assert(text[start] == '$');
    return text[start..end];
}

/// It is shown as a test that failed, and its file is the least that
/// shows it.
/// Two crons of one interval: one holds what was asked for, for a minute,
/// and the other ends the holds that are over. `take` trusts the second:
/// its `assert` says that a hold still `held` is not over. In a written
/// test that is so, since both crons run in one instant. On a server the
/// second comes some seconds after the first, and somebody takes in
/// between.
const hold_source =
    \\import type {
    \\  RouteRequest, HandleContext, PrefetchContext, PrefetchDb, WriteDb, RenderContext, Page,
    \\} from "kissly";
    \\import { assert } from "kissly";
    \\
    \\// [route] .hold
    \\// match POST /holds/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .hold
    \\export function prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .hold
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, 'asked', ?2)",
    \\    [ctx.id, ctx.now], { rows: "any" },
    \\  );
    \\  return "ok";
    \\}
    \\
    \\// [render] .hold
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<p>Asked</p>", {});
    \\}
    \\
    \\// [route] .take
    \\// match POST /holds/:id/take
    \\export function take_route(req: RouteRequest) {
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .take
    \\export function take_prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { item: db.query("SELECT name, created_at FROM items WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .take
    \\export function take(ctx: HandleContext, db: WriteDb): string {
    \\  const item = ctx.prefetched.item;
    \\  if (!item) return "not_found";
    \\  assert(item.name !== "held" || ctx.now < item.created_at);
    \\  if (item.name !== "held" || ctx.now >= item.created_at) return "over";
    \\  db.execute("UPDATE items SET name = 'taken' WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  return "ok";
    \\}
    \\
    \\// [render] .take
    \\export function take_render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) {
    \\    case "ok": page.html("<p>Yours</p>", {}); return;
    \\    case "over": page.html("<p>Not held</p>", {}); return;
    \\    case "not_found": page.html("<p>Not asked for</p>", {}); return;
    \\  }
    \\}
    \\
;
const hold_trusting = "  assert(item.name !== \"held\" || ctx.now < item.created_at);\n";
const hold_crons =
    \\import type { HandleContext, WriteDb } from "kissly";
    \\
    \\// What is asked for is held for a minute, and `created_at` says until when.
    \\
    \\// [cron] .give_holds
    \\// every 30s
    \\
    \\// [prefetch] .give_holds
    \\export function give_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .give_holds
    \\export function give_holds(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "UPDATE items SET name = 'held', created_at = ?1 WHERE name = 'asked'",
    \\    [ctx.now + 60_000], { rows: "any" },
    \\  );
    \\  return "ok";
    \\}
    \\
    \\// [cron] .end_holds
    \\// every 30s
    \\
    \\// [prefetch] .end_holds
    \\export function end_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .end_holds
    \\export function end_holds(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "UPDATE items SET name = 'over' WHERE name = 'held' AND created_at <= ?1",
    \\    [ctx.now], { rows: "any" },
    \\  );
    \\  return "ok";
    \\}
    \\
;
const hold_test =
    \\test: what is asked for is held for a minute, and taken in it or not at all
    \\
    \\ann POST /holds/$a
    \\    -> hold ok
    \\ann POST /holds/$b
    \\    -> hold ok
    \\after 30s
    \\ann POST /holds/$a/take
    \\    -> take ok
    \\after 1m
    \\ann POST /holds/$b/take
    \\    -> take over
    \\expect SELECT name FROM items ORDER BY name
    \\    -> over
    \\    -> taken
    \\
;
const hold_once_test =
    \\test: what was taken is not taken again, and what was never asked for is not there
    \\
    \\ann POST /holds/$a
    \\    -> hold ok
    \\ann POST /holds/$c/take
    \\    -> take not_found
    \\after 30s
    \\ann POST /holds/$a/take
    \\    -> take ok
    \\ann POST /holds/$a/take
    \\    -> take over
    \\after 1m
    \\ann POST /holds/$a/take
    \\    -> take over
    \\
;

/// The first `check` that finds the fault. Its requests follow from a seed,
/// and the seed from all of the project's code and the SDK's: not every
/// seed makes the cron late between the two requests that need it, and any
/// change to the SDK gives another. So a comment gives the project another
/// one, until a check finds it. The first is the project as it stands.
fn hold_found(shell: *Shell, dir: std.fs.Dir) !std.process.Child.RunResult {
    // Measured, 2026-12-28: 24 of 24 other seeds found it, after one that did
    // not. If one in ten misses, five in a row are one in 100,000.
    const seeds_max = 5;
    for (0..seeds_max) |number| {
        const source = if (number == 0)
            hold_source
        else
            try shell.fmt("{s}// Seed {d}.\n", .{ hold_source, number });
        try dir.writeFile(.{ .sub_path = "src/hold.ts", .data = source });
        const checked = try check_run_any(shell);
        if (checked.term == .Exited and checked.term.Exited == 1) return checked;
        errdefer std.debug.print("{s}\n{s}\n", .{ checked.stdout, checked.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, checked.term);
        // Written by a check that found nothing, and not there for the next.
        try dir.deleteFile("audit.txt");
    }
    return error.LateCronNeverFound;
}

// A fault that only a late cron shows is found by the runs that make
// crons late, and by none before: kept as a test with the `runs late`
// line that makes it fail, which fails again when it is run.
test "scaffolded project: check finds what only a late cron shows, and a test stands there" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try dir.makeDir("tests");
    try shell.pushd(project);
    defer shell.popd();

    const arena = shell.arena.allocator();
    const files = [_][2][]const u8{
        .{ "src/hold.ts", hold_source },
        .{ "src/hold_crons.ts", hold_crons },
        .{ "tests/hold.test", hold_test },
        .{ "tests/hold_once.test", hold_once_test },
    };
    for (files) |file| try dir.writeFile(.{ .sub_path = file[0], .data = file[1] });

    const found = found_path ++ "/take_assert.test";

    const first = try hold_found(shell, dir);
    errdefer std.debug.print("{s}\n{s}\n", .{ first.stdout, first.stderr });
    try ends_expect(first.stdout, ": 1 mistake found\n");
    for ([_][]const u8{
        "failed: take: an `assert` in it did not hold\n",
        " --> " ++ found ++ ":",
    }) |text| try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, first.stdout, text));

    // The cron that ends the holds is late in it, and it is what a
    // developer may write: played by itself, it fails again.
    const text = try dir.readFileAlloc(arena, found, 1 << 20);
    errdefer std.debug.print("{s}\n", .{text});
    try std.testing.expect(std.mem.indexOf(u8, text, "\nend_holds runs ") != null);
    const again = try shell.exec_raw("{cli} check {test}", .{
        .cli = project_tests.cli_exe,
        .@"test" = found,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ again.stdout, again.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, again.term);
    try std.testing.expect(std.mem.endsWith(
        u8,
        try project_tests_check.units_left_out(again.stdout, project_tests_check.units_named),
        "\n1 of 1 test failed\n",
    ));

    // With every cron on time the hold is ended before anybody takes: the
    // lateness is the fault's cause.
    var on_time: std.ArrayListUnmanaged(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.endsWith(u8, line, " late")) continue;
        try on_time.appendSlice(arena, line);
        if (lines.index != null) try on_time.append(arena, '\n');
    }
    assert(on_time.items.len < text.len);
    try dir.writeFile(.{ .sub_path = "tests/hold_on_time.test", .data = on_time.items });
    const passed = try shell.exec_raw("{cli} check tests/hold_on_time.test", .{
        .cli = project_tests.cli_exe,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ passed.stdout, passed.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, passed.term);
    try std.testing.expect(std.mem.indexOf(u8, passed.stdout, "it answered `over`") != null);
    try dir.deleteFile("tests/hold_on_time.test");

    // Mended, nothing is found.
    assert(std.mem.count(u8, hold_source, hold_trusting) == 1);
    const right = try std.mem.replaceOwned(u8, arena, hold_source, hold_trusting, "");
    try dir.writeFile(.{ .sub_path = "src/hold.ts", .data = right });
    const mended = try check_run(shell, 0);
    try ends_expect(mended.stdout, ": nothing went wrong\n");

    // A written test stands where a hold is over and not yet ended, by
    // making the cron that ends it late. It passes on the right code and
    // fails on each wrong one. Without its line it fails on all of them,
    // at the step that says the hold is not ended yet: no test could
    // stand there.
    const on_grid = try std.mem.replaceOwned(u8, arena, hold_late_test, hold_late_line, "");
    assert(on_grid.len < hold_late_test.len);
    try written_expect(shell, dir, hold_late_test, 0, "1 test passed, 12 steps\n");
    try written_expect(shell, dir, on_grid, 1, "the row holds over\n");
    for (hold_wrong) |wrong| {
        assert(std.mem.count(u8, right, wrong[0]) == 1);
        try dir.writeFile(.{ .sub_path = "src/hold.ts", .data = try std.mem.replaceOwned(
            u8,
            arena,
            right,
            wrong[0],
            wrong[1],
        ) });
        try written_expect(shell, dir, hold_late_test, 1, "it answered `ok`\n");
        try written_expect(shell, dir, on_grid, 1, "the row holds over\n");
    }

    // A found test that a person changed and that cannot be read fails
    // the check, and the last line says so: with nothing else wrong it
    // does not read as all being well.
    try dir.writeFile(.{ .sub_path = "src/hold.ts", .data = right });
    try dir.deleteFile("tests/hold_late.test");
    assert(std.mem.endsWith(u8, text, " ok\n"));
    try dir.writeFile(.{ .sub_path = found, .data = try std.mem.concat(arena, u8, &.{
        text[0 .. text.len - " ok\n".len], " okk\n",
    }) });
    const refused = try check_run(shell, 1);
    try ends_expect(
        refused.stdout,
        ": nothing went wrong; 1 test in " ++ found_path ++ "/ refused, see above\n",
    );
    try std.testing.expect(std.mem.indexOf(u8, refused.stderr, "error[status_never]") != null);
}

/// The hold is given at 00:00:30 and is over at 00:01:30. The cron that
/// ends holds, 20 seconds late, comes at 00:00:50, 00:01:20 and 00:01:50.
const hold_late_line = "end_holds runs 20s late\n";
const hold_late_test =
    \\test: a hold is over in the second it ends, whether the cron has ended it or not
    \\
    \\end_holds runs 20s late
    \\ann POST /holds/$a
    \\    -> hold ok
    \\after 30s
    \\after 59s
    \\expect SELECT name FROM items WHERE id = $a
    \\    -> held
    \\after 1s
    \\ann POST /holds/$a/take
    \\    -> take over
    \\after 10s
    \\expect SELECT name FROM items WHERE id = $a
    \\    -> held
    \\ann POST /holds/$a/take
    \\    -> take over
    \\after 10s
    \\expect SELECT name FROM items WHERE id = $a
    \\    -> over
    \\
;

/// The two shapes the booking applications got wrong: the second a hold
/// ends counted as still in it, and the cron's word taken for the time.
const hold_wrong = [_][2][]const u8{
    .{ "ctx.now >= item.created_at", "ctx.now > item.created_at" },
    .{ " || ctx.now >= item.created_at", "" },
};

fn written_expect(
    shell: *Shell,
    dir: std.fs.Dir,
    text: []const u8,
    exit: u8,
    said: []const u8,
) !void {
    try dir.writeFile(.{ .sub_path = "tests/hold_late.test", .data = text });
    const result = try shell.exec_raw("{cli} check tests/hold_late.test", .{
        .cli = project_tests.cli_exe,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, said) != null);
}

fn mistake_expect(
    arena: std.mem.Allocator,
    dir: std.fs.Dir,
    mistake: *const Mistake,
    stdout: []const u8,
) !void {
    const path = try std.fs.path.join(arena, &.{ found_path, mistake.file });
    for ([_][]const u8{
        try std.mem.concat(arena, u8, &.{ "failed: ", mistake.name, "\n" }),
        try std.mem.concat(arena, u8, &.{ " --> ", path, ":" }),
        try std.mem.concat(arena, u8, &.{ "= keep: mv ", path, " tests/\n" }),
    }) |text| try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, stdout, text));

    const text = try dir.readFileAlloc(arena, path, 1 << 20);
    errdefer std.debug.print("{s}\n", .{text});
    const name = try std.mem.concat(arena, u8, &.{ "test: ", mistake.name, "\n" });
    try std.testing.expect(std.mem.startsWith(u8, text, name));
    try std.testing.expect(std.mem.endsWith(u8, text, mistake.last));
    try std.testing.expectEqual(mistake.steps, std.mem.count(u8, text, "\n    -> "));
    // Each end of a worker says what the worker was told: kept, the test
    // is held to it.
    const ends = std.mem.count(u8, text, "\nnote $");
    try std.testing.expectEqual(ends, std.mem.count(u8, text, "\n    given {\"text\": \""));
}

fn files_count(dir: std.fs.Dir) !u32 {
    var found = try dir.openDir(found_path, .{ .iterate = true });
    defer found.close();

    var count: u32 = 0;
    var entries = found.iterate();
    while (try entries.next()) |_| count += 1;
    return count;
}

/// `check`, whatever it comes to: what is asked of it is in its output.
fn check_run_any(shell: *Shell) !std.process.Child.RunResult {
    return shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
}

/// How a check of all the tests ended, before its line on the tests of
/// functions, of which these projects have none.
fn ends_expect(stdout: []const u8, last: []const u8) !void {
    const written = try project_tests_check.units_left_out(stdout, project_tests_check.units_none);
    try std.testing.expect(std.mem.endsWith(u8, written, last));
}

fn check_run(shell: *Shell, exit: u8) !std.process.Child.RunResult {
    const result = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    // The server's own line for a failure action that did not commit is
    // shown as the found test is played and shortened, and not once more
    // for each run that came to it (some hundreds, past what is read).
    try std.testing.expect(std.mem.count(u8, result.stderr, "dispatch held") < 100);
    return result;
}
