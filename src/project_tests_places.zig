//! Project tests: a worker whose service never answers stops itself and
//! no other.
//!
//! With real processes, under the built server as a deployment starts
//! it: a bank takes connections and never answers one. The worker that
//! asks it fills its places (`protocol.worker_places_max`) and runs in
//! the processes it may have alone (`protocol.worker_runs_alone`).
//! The next request that asks for it is refused, and told why; the
//! project's other worker is asked for and ends, and so do requests that
//! ask for none. In the simulator every rule of this is checked alone
//! (`sim_sidecar_places.zig`).
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const paths = @import("framework/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const protocol = @import("framework/protocol.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const places_max = protocol.worker_places_max;
const runs_max = protocol.worker_runs_alone(protocol.worker_processes_default);

/// How long the test waits for the bank's worker to run in all of them:
/// a minute, for processes that are still being started.
const bank_poll_ms = 50;
const bank_polls_max = 1200;

comptime {
    // The bank's worker leaves processes for the others.
    assert(runs_max >= 1);
    assert(runs_max == protocol.worker_processes_default - protocol.worker_processes_kept);
}

/// What the refused request's record and log line say of it.
const refusal = std.fmt.comptimePrint(
    "worker.charge_card, 1 more, and its {d} places are taken: {d} wait, run",
    .{ places_max, places_max },
);

test "scaffolded project: a worker whose service never answers takes no other worker's place" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    // Nothing accepts: the kernel completes each connect and holds it in
    // the queue, which has room for more than the worker's runs. A
    // caller has its connection, and waits for an answer.
    var bank = try std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0).listen(.{
        .kernel_backlog = 4 * places_max,
    });
    defer bank.deinit();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = "src/buy.ts", .data = buy_source });
    try dir.writeFile(.{ .sub_path = "src/sign_in.ts", .data = sign_in_source });
    try dir.writeFile(.{ .sub_path = "src/charge_card.ts", .data = charge_card_source });
    try dir.writeFile(.{ .sub_path = "src/send_code.ts", .data = send_code_source });

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    try shell.env.put("BANK", try shell.fmt("http://127.0.0.1:{d}/", .{
        bank.listen_address.getPort(),
    }));
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build src/", .{ .cli = project_tests.cli_exe });
    }

    // Short, and not in the project: a socket path has 107 bytes.
    var socket_path_buf: [paths.path_max]u8 = undefined;
    const socket_path = paths.temporary(&socket_path_buf, "web_places", ".sock");
    defer std.fs.cwd().deleteFile(socket_path) catch {};

    var server = try ProjectServer.start_built(shell, project, socket_path, 0);
    defer server.stop();
    defer paths.shared_memory_remove(server.port);

    errdefer places_say(&server, dir);
    try server.wait_until_body(.GET, "/", "No items yet");

    // The bank's customers take every place its worker has.
    for (1..places_max + 1) |number| {
        errdefer std.debug.print("bought: {d}\n", .{number - 1});
        try (try request_for(&server, "buy", number)).expect_ok();
    }
    // It runs in every process it may have, before any other is asked for.
    for (0..bank_polls_max) |_| {
        const called = dir.readFileAlloc(shell.arena.allocator(), "bank-calls.log", 4096) catch "";
        if (std.mem.count(u8, called, "called\n") == runs_max) break;
        std.time.sleep(bank_poll_ms * std.time.ns_per_ms);
    } else return error.BankNeverCalled;
    // One more is refused whole, and the log says which worker and why.
    // The items the others wrote are on the page; its is not.
    const refused = try request_for(&server, "buy", places_max + 1);
    try refused.expect_failure(.nothing_applied);
    try server.wait_until_log_count(refusal, 1);
    const shown = try server.request(.GET, "/", null);
    try std.testing.expectEqual(places_max, std.mem.count(u8, shown.body, ">waits for the bank<"));

    // Another worker is asked for, runs and ends, more than once over
    // every place it has: none of its places is lost to the bank.
    for (0..2 * places_max) |number| {
        errdefer std.debug.print("signed in: {d}\n", .{number});
        const id = 1000 + number;
        try (try request_for(&server, "sign-in", id)).expect_ok();
        try server.wait_until_body(.GET, "/", try shell.fmt("code sent to {x:0>32}", .{id}));
    }

    // All the while the bank's worker left the others' processes free,
    // and none of its runs has ended.
    const calls = try dir.readFileAlloc(shell.arena.allocator(), "bank-calls.log", 4096);
    try std.testing.expectEqual(runs_max, std.mem.count(u8, calls, "called\n"));
    const last = try server.request(.GET, "/", null);
    try std.testing.expectEqual(places_max, std.mem.count(u8, last.body, ">waits for the bank<"));

    const log_text = try server.log_read();
    try std.testing.expect(std.mem.indexOf(u8, log_text, "panic") == null);
    try std.testing.expectEqual(1, std.mem.count(u8, log_text, refusal));
}

/// What the bank's worker had done, for a failure: its calls, the rows as
/// a page shows them, and the server's whole log.
fn places_say(server: *const ProjectServer, dir: std.fs.Dir) void {
    const arena = server.shell.arena.allocator();
    const calls = dir.readFileAlloc(arena, "bank-calls.log", 64 * 1024) catch "";
    const page = if (server.request(.GET, "/", null)) |response| response.body else |_| "";
    std.debug.print("\n--- the bank's calls ---\n{s}\n--- the items ---\n{s}\n" ++
        "--- the server's log ---\n{s}\n", .{ calls, page, server.log_read() catch "" });
}

/// Ask `path` for the id `number`: not 0, as no address has an id of 32
/// zeros.
fn request_for(
    server: *const ProjectServer,
    comptime path: []const u8,
    number: usize,
) !project_tests.Response {
    assert(number > 0);
    const id = try server.shell.fmt("{x:0>32}", .{number});
    assert(id.len == 32);
    return server.request(.POST, try server.shell.fmt("/" ++ path ++ "/{s}", .{id}), "{}");
}

/// Asks for the worker that calls the bank.
const buy_source =
    \\import type { RouteRequest, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
    \\import { worker } from "tigerweb-node";
    \\
    \\// [route] .buy
    \\// match POST /buy/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .buy
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .buy
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT INTO items (id, name, created_at) VALUES (?1, 'waits for the bank', ?2)",
    \\    [ctx.id, ctx.now],
    \\  ).expectRows(1);
    \\  worker.charge_card(ctx.id, {});
    \\  return "ok";
    \\}
    \\
    \\// [render] .buy
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<p>Bought</p>", {});
    \\}
    \\
;

/// Asks for the worker that sends a code.
const sign_in_source =
    \\import type { RouteRequest, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
    \\import { worker } from "tigerweb-node";
    \\
    \\// [route] .sign_in
    \\// match POST /sign-in/:id
    \\export function route(req: RouteRequest) {
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .sign_in
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .sign_in
    \\export function handle(ctx: HandleContext, _db: WriteDb): string {
    \\  worker.send_code(ctx.id, {});
    \\  return "ok";
    \\}
    \\
    \\// [render] .sign_in
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<p>Look in your mail</p>", {});
    \\}
    \\
;

/// Calls the bank, and says that it does. Its timeout is far past the
/// test's end: no place comes back by itself.
const charge_card_source =
    \\import type { WorkerContext, HandleContext, WriteDb } from "tigerweb-node";
    \\import { action } from "tigerweb-node";
    \\import { appendFileSync } from "node:fs";
    \\
    \\// [worker] .charge_card
    \\// timeout 10m
    \\// failed .charge_failed
    \\export async function charge_card(ctx: WorkerContext) {
    \\  appendFileSync("bank-calls.log", "called\n");
    \\  const answer = await fetch(process.env.BANK!);
    \\  action.charged(ctx.id, { name: `charged ${answer.status}` });
    \\}
    \\
    \\// [prefetch] .charged
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .charged
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = ?1 WHERE id = ?2", [ctx.data.name, ctx.id])
    \\    .expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .charge_failed
    \\export function prefetch_failed() { return {}; }
    \\
    \\// [handle] .charge_failed
    \\export function handle_failed(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'not charged' WHERE id = ?1", [ctx.id]).expectRows(1);
    \\  return "ok";
    \\}
    \\
;

const send_code_source =
    \\import type { WorkerContext, HandleContext, WriteDb } from "tigerweb-node";
    \\import { action } from "tigerweb-node";
    \\
    \\// [worker] .send_code
    \\// timeout 30s
    \\// failed .code_failed
    \\export async function send_code(ctx: WorkerContext) {
    \\  await new Promise((resolve) => setTimeout(resolve, 5));
    \\  action.code_sent(ctx.id, {});
    \\}
    \\
    \\// [prefetch] .code_sent
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .code_sent
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT INTO items (id, name, created_at) VALUES (?1, 'code sent to ' || ?1, ?2)",
    \\    [ctx.id, ctx.now],
    \\  ).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .code_failed
    \\export function prefetch_failed() { return {}; }
    \\
    \\// [handle] .code_failed
    \\export function handle_failed(_ctx: HandleContext, _db: WriteDb): string {
    \\  return "ok";
    \\}
    \\
;
