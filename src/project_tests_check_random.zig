//! Project tests: the requests `tiger-web check` makes up
//! (`check_random.zig`), end to end, on a project with a mistake of each
//! kind it can know: found, shortened, written as a test, shown again
//! until it is mended, and then said to be.
//!
//! In a file of its own, called by `project_tests_check.zig`, whose
//! project it is given.

const std = @import("std");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const found_path = "tigerweb/check/found";

/// An item is taken once: what a second taking comes to was not thought
/// of.
const take_item =
    \\import { assert } from "tigerweb-node";
    \\import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext } from "tigerweb-node";
    \\import type { WriteDb, RenderContext, Page } from "tigerweb-node";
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
    \\  db.execute("UPDATE items SET name = 'taken' WHERE id = ?1", [ctx.id]).expectRows(1);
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
    \\import type { RenderContext, Page } from "tigerweb-node";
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
    \\import type { RouteRequest, HandleContext, RenderContext, Page } from "tigerweb-node";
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
    \\import type { RouteRequest, RenderContext, Page } from "tigerweb-node";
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
const ring_bell_path = "src/ring_bell.ts";

/// A worker, the action that asks for it, and the three its end runs.
/// Its failure action was written for a failure that says nothing, and
/// there is none: no test of the project ends the worker in a failure,
/// so only the ends `check` gives it come to that.
const send_note =
    \\import { assert, worker, action } from "tigerweb-node";
    \\import type { RouteRequest, HandleContext, WriteDb } from "tigerweb-node";
    \\import type { RenderContext, Page, WorkerContext } from "tigerweb-node";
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
    \\    [ctx.id, ctx.now],
    \\  ).expectRows("any");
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
    \\  db.execute("UPDATE items SET name = 'noted' WHERE id = ?1", [ctx.id]).expectRows("any");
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
    \\  db.execute("UPDATE items SET name = 'lost' WHERE id = ?1", [ctx.id]).expectRows("any");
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
    \\  db.execute("UPDATE items SET name = 'unsent' WHERE id = ?1", [ctx.id]).expectRows("any");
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

/// `dir` is the project's, with the scaffold's actions. The mistakes are
/// gone from it at the end.
pub fn check(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    try shell.pushd(project);
    defer shell.popd();

    const arena = shell.arena.allocator();
    for (&mistakes) |*mistake| try dir.writeFile(.{
        .sub_path = mistake.path,
        .data = mistake.source,
    });
    defer for (&mistakes) |*mistake| dir.deleteFile(mistake.path) catch {};

    try dir.writeFile(.{ .sub_path = ring_bell_path, .data = ring_bell });
    defer dir.deleteFile(ring_bell_path) catch {};

    const day_path = "tests/day.test";
    try dir.writeFile(.{ .sub_path = day_path, .data = day_test });
    defer dir.deleteFile(day_path) catch {};

    const first = try check_run(shell, 1);
    errdefer std.debug.print("{s}\n{s}\n", .{ first.stdout, first.stderr });
    try std.testing.expect(std.mem.endsWith(u8, first.stdout, ": 4 mistakes found\n"));
    for (&mistakes) |*mistake| try mistake_expect(arena, dir, mistake, first.stdout);
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));

    // Played again: the same ones, from their files, and no new file.
    const second = try check_run(shell, 1);
    try std.testing.expect(std.mem.endsWith(u8, second.stdout, ": 4 mistakes found\n"));
    for (&mistakes) |*mistake| try mistake_expect(arena, dir, mistake, second.stdout);
    try std.testing.expectEqual(@as(u32, mistakes.len), try files_count(dir));

    try mended_expect(shell, dir);
}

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
    const third = try check_run(shell, 0);
    try std.testing.expect(std.mem.endsWith(u8, third.stdout, ": nothing went wrong\n"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, third.stdout, never_ended));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, third.stdout, "never ended"));
    for (&mistakes) |*mistake| {
        const path = try shell.fmt("{s}/{s}", .{ found_path, mistake.file });
        const note = try shell.fmt(
            "note: {s} no longer fails. Keep it as a test: mv {s} tests/\n",
            .{ path, path },
        );
        try std.testing.expect(std.mem.indexOf(u8, third.stderr, note) != null);
        const text = try dir.readFileAlloc(arena, path, 1 << 20);
        try std.testing.expect(std.mem.endsWith(u8, text, mistake.mended));

        const kept = try shell.fmt("tests/{s}", .{mistake.file});
        try dir.rename(path, kept);
        defer dir.deleteFile(kept) catch {};

        const result = try shell.exec_raw("{cli} check {test}", .{
            .cli = project_tests.cli_exe,
            .@"test" = kept,
        });
        errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    }
}

/// It is shown as a test that failed, and its file is the least that
/// shows it.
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
}

fn files_count(dir: std.fs.Dir) !u32 {
    var found = try dir.openDir(found_path, .{ .iterate = true });
    defer found.close();

    var count: u32 = 0;
    var entries = found.iterate();
    while (try entries.next()) |_| count += 1;
    return count;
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
