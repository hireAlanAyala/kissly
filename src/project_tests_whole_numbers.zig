//! Project tests: a whole number JavaScript does not hold exactly, end to
//! end.
//!
//! SQLite's integers go to 2^63 - 1 and a JavaScript number is exact to
//! 2^53 - 1. The SDK once gave a handler the rounded number, and nobody
//! was told. Under `tiger-web dev`, with the real sidecar, a column holds
//! 9007199254740993 (2^53 + 1): every read of it as a number is refused,
//! naming the column and the value, in a request of one trip and of two,
//! a cron's run, a worker's own query and the action a worker names; and
//! so is a number past the same limit that a handler gives a write. What
//! the refusals say to do works: read as text the number is whole, and a
//! bigint, or the text itself, is stored as the integer it is.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_items = @import("project_tests_items.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const schema = project_tests_items.schema ++
    \\CREATE TABLE amounts (
    \\  id TEXT PRIMARY KEY,
    \\  total INTEGER NOT NULL
    \\);
    \\
;

/// Stores a total given as text: as a bigint, as the text, or, the
/// mistake, as a number. Then asks a worker to read it.
const keep_amount_source =
    \\import type {
    \\  RouteRequest, RouteResult, HandleContext, WriteDb, RenderContext, Page,
    \\} from "tigerweb-node";
    \\
    \\// [route] .keep_amount
    \\// match POST /amounts/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  const { total, as } = JSON.parse(req.body || "{}");
    \\  return { id: req.params.id, data: { total, as } };
    \\}
    \\
    \\// [prefetch] .keep_amount
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .keep_amount
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  const { total, as } = ctx.data;
    \\  const given = as === "bigint" ? BigInt(total) : as === "number" ? Number(total) : total;
    \\  db.execute("INSERT INTO amounts (id, total) VALUES (?1, ?2)", [ctx.id, given]);
    \\  return "ok";
    \\}
    \\
    \\// [render] .keep_amount
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) { case "ok": page.html("<p>kept</p>", {}); return; }
    \\}
    \\
;

/// Shows the total: `NAME` the action, `COLUMNS` what its query reads and
/// `ID` the parameter (`see_amount`).
const see_amount_source =
    \\import type {
    \\  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page,
    \\} from "tigerweb-node";
    \\
    \\// [route] .NAME
    \\// match GET /NAME/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .NAME
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { amount: db.query("SELECT COLUMNS FROM amounts WHERE id = ?1", [ID]) };
    \\}
    \\
    \\// [handle] .NAME
    \\export function handle(_ctx: HandleContext): string { return "ok"; }
    \\
    \\// [render] .NAME
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) {
    \\    case "ok": page.html(`<p>${Object.values(ctx.prefetched.amount).join(" ")}</p>`, {}); return;
    \\  }
    \\}
    \\
;

/// The total as a number on one trip and, with a parameter the build
/// cannot follow, on two; and as text.
const see_amounts = [_]struct { name: []const u8, columns: []const u8, id: []const u8 }{
    .{ .name = "see_once", .columns = "total", .id = "ctx.id" },
    .{ .name = "see_twice", .columns = "total", .id = "String(ctx.id).toLowerCase()" },
    .{
        .name = "see_text",
        .columns = "CAST(total AS TEXT) AS total, typeof(total) AS kind",
        .id = "ctx.id",
    },
};

/// A worker that reads the total as text, then names an action whose
/// prefetch reads it as a number; or reads it as a number itself.
const count_amount_source =
    \\import type {
    \\  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, RenderContext, Page,
    \\  WorkerContext, ReadDb,
    \\} from "tigerweb-node";
    \\import { action, worker } from "tigerweb-node";
    \\
    \\// [route] .count_amount
    \\// match POST /count/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id, data: { text: req.body === "text" } };
    \\}
    \\
    \\// [prefetch] .count_amount
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .count_amount
    \\export function handle(ctx: HandleContext): string {
    \\  worker.read_amount(ctx.id, { text: ctx.data.text });
    \\  return "ok";
    \\}
    \\
    \\// [render] .count_amount
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) { case "ok": page.html("<p>asked</p>", {}); return; }
    \\}
    \\
    \\// [worker] .read_amount
    \\// timeout 30s
    \\// failed .amount_unread
    \\export async function read_amount(ctx: WorkerContext, db: ReadDb): Promise<void> {
    \\  if (ctx.data.text) {
    \\    const row = await db.query(
    \\      "SELECT CAST(total AS TEXT) AS total FROM amounts WHERE id = ?1", [ctx.id]);
    \\    console.error(`the worker read ${row.total}`);
    \\  } else {
    \\    const row = await db.query("SELECT total FROM amounts WHERE id = ?1", [ctx.id]);
    \\    console.error(`the worker read a number, ${row.total}`);
    \\  }
    \\  action.amount_read(ctx.id, {});
    \\}
    \\
    \\// [prefetch] .amount_read
    \\export function amount_read_prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { amount: db.query("SELECT total FROM amounts WHERE id = ?1", [ctx.id]) };
    \\}
    \\
    \\// [handle] .amount_read
    \\export function amount_read(_ctx: HandleContext): string { return "ok"; }
    \\
    \\// [prefetch] .amount_unread
    \\export function amount_unread_prefetch() { return {}; }
    \\
    \\// [handle] .amount_unread
    \\export function amount_unread(_ctx: HandleContext): string { return "ok"; }
    \\
;

const sweep_amounts_source =
    \\import type { PrefetchContext, PrefetchDb, HandleContext } from "tigerweb-node";
    \\
    \\// [cron] .sweep_amounts
    \\// every 1s
    \\
    \\// [prefetch] .sweep_amounts
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { amounts: db.queryAll("SELECT id, total FROM amounts ORDER BY id LIMIT 10", []) };
    \\}
    \\
    \\// [handle] .sweep_amounts
    \\export function handle(_ctx: HandleContext): string { return "ok"; }
    \\
;

const huge = "9007199254740993";
/// What every refused read says after the column and its value.
const read_refused = " a JavaScript number holds a whole number exactly only up to " ++
    "9007199254740991 (Number.MAX_SAFE_INTEGER), either side of zero. Read it as text, " ++
    "CAST(... AS TEXT) AS ";

fn expect_holds(response: project_tests.Response, parts: []const []const u8) !void {
    for (parts) |part| {
        if (std.mem.indexOf(u8, response.body, part) != null) continue;
        std.debug.print("not on the page: {s}\npage: {s}\n", .{ part, response.body });
        return error.TestUnexpectedResult;
    }
}

const id_safe = "0" ** 30 ++ "a0";
const id_bigint = "0" ** 30 ++ "a1";
const id_text = "0" ** 30 ++ "a2";
const id_number = "0" ** 30 ++ "a3";

test "scaffolded project: a whole number JavaScript would round is refused, never rounded" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    for ([_][2][]const u8{
        .{ "schema.sql", schema },
        .{ "migrations/0001_initial.sql", schema },
        .{ "src/keep_amount.ts", keep_amount_source },
        .{ "src/count_amount.ts", count_amount_source },
        .{ "src/sweep_amounts.ts", sweep_amounts_source },
    }) |file| try dir.writeFile(.{ .sub_path = file[0], .data = file[1] });
    const arena = shell.arena.allocator();
    for (see_amounts) |see| {
        var source: []const u8 = see_amount_source;
        source = try std.mem.replaceOwned(u8, arena, source, "NAME", see.name);
        source = try std.mem.replaceOwned(u8, arena, source, "COLUMNS", see.columns);
        source = try std.mem.replaceOwned(u8, arena, source, "ID", see.id);
        const path = try shell.fmt("src/{s}.ts", .{see.name});
        try dir.writeFile(.{ .sub_path = path, .data = source });
    }

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();

    // The greatest number JavaScript holds exactly is read as a number.
    try expect_kept(&dev, id_safe, "9007199254740991", "bigint");
    const safe = try dev.request(.GET, "/see_once/" ++ id_safe, null);
    try safe.expect_ok();
    try expect_holds(safe, &.{"<p>9007199254740991</p>"});

    // Two past it, stored as a bigint and as text: an integer either way,
    // whole when it is read as text.
    inline for (.{ id_bigint, id_text }, .{ "bigint", "text" }) |id, as| {
        try expect_kept(&dev, id, huge, as);
        const seen = try dev.request(.GET, "/see_text/" ++ id, null);
        try seen.expect_ok();
        try expect_holds(seen, &.{"<p>" ++ huge ++ " integer</p>"});
    }

    // As a number: refused, on one trip and on two.
    inline for (.{ "see_once", "see_twice" }) |name| {
        const refused = try dev.request(.GET, "/" ++ name ++ "/" ++ id_bigint, null);
        try refused.expect_failure(.failed);
        try expect_holds(refused, &.{
            "it went over a limit&#10;  = saved: nothing&#10;  = cause: ",
            "[prefetch] ." ++ name ++ ": the row of &quot;amount&quot; has " ++ huge ++
                " in column &quot;total&quot;:" ++ read_refused ++ "&quot;total&quot;",
        });
    }

    // Given as a number to a write: refused at the line that gave it, and
    // nothing is stored.
    const rounded = try dev.request(
        .POST,
        "/amounts/" ++ id_number,
        "{\"total\":\"" ++ huge ++ "\",\"as\":\"number\"}",
    );
    try rounded.expect_failure(.failed);
    try expect_holds(rounded, &.{
        "it went over a limit&#10;  --&gt; src/", "&#10;  = saved: nothing&#10;  = cause: ",
        "[handle] .keep_amount: db.execute: ?2 is 9007199254740992, a whole number past " ++
            "9007199254740991 (Number.MAX_SAFE_INTEGER), where JavaScript rounds",
        "src/keep_amount.ts:",
    });

    try expect_background_refused(&dev, id_bigint);

    // None of it cost the server or its handlers: the next request is
    // answered.
    const after = try dev.request(.GET, "/see_once/" ++ id_safe, null);
    try after.expect_ok();
}

fn expect_kept(
    dev: *const ProjectServer,
    comptime id: []const u8,
    comptime total: []const u8,
    comptime as: []const u8,
) !void {
    const kept = try dev.request(
        .POST,
        "/amounts/" ++ id,
        "{\"total\":\"" ++ total ++ "\",\"as\":\"" ++ as ++ "\"}",
    );
    try kept.expect_ok();
}

/// Where nobody is asking: a cron's rows, a worker's own query, and the
/// rows of the action a worker names. The log says each, in the words a
/// request's page has.
fn expect_background_refused(dev: *const ProjectServer, comptime id: []const u8) !void {
    try dev.wait_until_log_count("[prefetch] .sweep_amounts: a row of ", 1);

    const by_number = try dev.request(.POST, "/count/" ++ id, "number");
    try by_number.expect_ok();
    try dev.wait_until_log_count(
        "db.query: a row of `SELECT total FROM amounts WHERE id = ?1` has " ++ huge,
        1,
    );
    try dev.wait_until_log_count("Its failure action .amount_unread is submitted", 1);

    const by_text = try dev.request(.POST, "/count/" ++ id, "text");
    try by_text.expect_ok();
    try dev.wait_until_log_count("the worker read " ++ huge, 1);
    try dev.wait_until_log_count("[prefetch] .amount_read: the row of ", 1);

    const log_text = try dev.log_read();
    try std.testing.expect(std.mem.indexOf(u8, log_text, "the worker read a number") == null);
    try std.testing.expect(std.mem.indexOf(u8, log_text, "9007199254740992 in column") == null);
    try std.testing.expect(std.mem.indexOf(u8, log_text, "panic") == null);
}
