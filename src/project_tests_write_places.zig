//! Project tests: a save that failed names the `db.execute` it came from,
//! in the file the developer edits, wherever the failure is said.
//!
//! An action with several saves breaks a rule of the table in each way
//! its SQL can be written: a template over several lines, a `$name`, one
//! text in two places of an action, and the same text in another action.
//! The development page, the server's log, `failures`, `replay` and
//! `check` each say the line. A line added above moves it, and the
//! server that answers is the same process: the list is of the handlers
//! and is not compiled in (`dte/write_places.zig`).
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const failure_page = @import("dte/failure_page.zig");
const Shell = @import("shell.zig");

const book_path = "src/book.ts";

/// Each save it can fail at has its mark, in a comment on the line above:
/// where a test finds the line it expects.
const book_source =
    \\import type { RouteRequest, RouteResult, HandleContext, WriteDb, Page } from "kissly";
    \\
    \\// [route] .book
    \\// match POST /book/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id, data: { mode: String(JSON.parse(req.body).mode) } };
    \\}
    \\
    \\// [prefetch] .book
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .book
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  const { mode } = ctx.data;
    \\  // at:first
    \\  db.execute("INSERT INTO items VALUES (?1, 'first', 0)", [ctx.id], {});
    \\  if (mode === "lines") {
    \\    // at:lines
    \\    db.execute(`
    \\      INSERT INTO items (id, name, created_at)
    \\      VALUES (?1, 'its caf\u00e9', 0)
    \\    `, [ctx.id], {});
    \\  }
    \\  if (mode === "dollar") {
    \\    // at:dollar
    \\    db.execute(`UPDATE items SET name = $name WHERE id = $id`, ["", ctx.id], { rows: 1 });
    \\  }
    \\  if (mode === "twice") {
    \\    // at:twice
    \\    db.execute("INSERT INTO items VALUES (?1, 'x', 0)", [ctx.id], {});
    \\    // at:again
    \\    db.execute('INSERT INTO items VALUES (?1, \'x\', 0)', [ctx.id], {});
    \\  }
    \\  if (mode === "rows") {
    \\    // at:rows
    \\    db.execute("DELETE FROM items WHERE id = ?1", ["none"], { rows: 1 });
    \\  }
    \\  return "ok";
    \\}
    \\
    \\// [render] .book
    \\export function render(_ctx: unknown, page: Page): void {
    \\  page.html("<p>Booked</p>", {});
    \\}
    \\
;

/// The first save's SQL, in an action of its own.
const other_path = "src/book_other.ts";
const other_source =
    \\import type { RouteRequest, RouteResult, HandleContext, WriteDb, Page } from "kissly";
    \\
    \\// [route] .book_other
    \\// match POST /other/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .book_other
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .book_other
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  // at:other
    \\  db.execute("INSERT INTO items VALUES (?1, 'first', 0)", [ctx.id], {});
    \\  return "ok";
    \\}
    \\
    \\// [render] .book_other
    \\export function render(_ctx: unknown, page: Page): void {
    \\  page.html("<p>Booked</p>", {});
    \\}
    \\
;

const book_test =
    \\test: a save that breaks a rule of the table
    \\ann POST /book/000000000000000000000000000000d1 {"mode":"lines"}
    \\    -> book ok
    \\
;

const booked_id = "000000000000000000000000000000d0";

/// `src/book.ts:19:5`: the `db.execute` under a mark, as an editor
/// counts lines and columns.
fn place_of(shell: *Shell, path: []const u8, source: []const u8, mark: []const u8) ![]const u8 {
    const comment = try shell.fmt("// at:{s}\n", .{mark});
    const start = std.mem.indexOf(u8, source, comment).? + comment.len;
    const call = std.mem.indexOfPos(u8, source, start, "db.execute(").?;
    assert(std.mem.indexOfScalar(u8, source[start..call], '\n') == null);
    const line = std.mem.count(u8, source[0..start], "\n") + 1;
    return shell.fmt("{s}:{d}:{d}", .{ path, line, call - start + 1 });
}

const Case = struct {
    path: []const u8,
    mode: []const u8,
    cause: []const u8,
    place: []const u8,
};

/// The request fails, and its page says the place. The failure's reference.
fn refused(
    shell: *Shell,
    dev: *const project_tests.ProjectServer,
    case: Case,
) ![]const u8 {
    const body = try shell.fmt("{{\"mode\":\"{s}\"}}", .{case.mode});
    const response = try dev.request(.POST, case.path, body);
    try response.expect_failure(.failed);
    const said = try shell.fmt("error[{s}]: .", .{case.cause});
    const placed = try shell.fmt("&#10;  --&gt; {s}&#10;  = saved: nothing&#10;", .{case.place});
    for ([_][]const u8{ said, placed }) |text| {
        if (std.mem.indexOf(u8, response.body, text) != null) continue;
        std.debug.print("{s}: not on the page: {s}\n{s}\n", .{ case.mode, text, response.body });
        return error.TestUnexpectedResult;
    }
    // Said once: apart from the cause, and not at its end too.
    try std.testing.expectEqual(1, std.mem.count(u8, response.body, case.place));
    return shell.fmt("{x:0>32}", .{failure_page.reference_of(response.body).?});
}

test "scaffolded project: a save that breaks a rule names its line wherever it is said" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = book_path, .data = book_source });
    try dir.writeFile(.{ .sub_path = other_path, .data = other_source });
    try dir.makePath("tests");
    try dir.writeFile(.{ .sub_path = "tests/book.test", .data = book_test });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    var dev = try project_tests.ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const lines_place = try place_of(shell, book_path, book_source, "lines");
    const reference = try refused(shell, &dev, .{
        .path = "/book/" ++ booked_id,
        .mode = "lines",
        .cause = "write_constraint",
        .place = lines_place,
    });
    for ([_]Case{
        .{
            .path = "/book/" ++ booked_id,
            .mode = "dollar",
            .cause = "write_constraint",
            .place = try place_of(shell, book_path, book_source, "dollar"),
        },
        .{
            .path = "/book/" ++ booked_id,
            .mode = "twice",
            .cause = "write_constraint",
            .place = try shell.fmt("{s} or {s}", .{
                try place_of(shell, book_path, book_source, "twice"),
                try place_of(shell, book_path, book_source, "again"),
            }),
        },
        .{
            .path = "/book/" ++ booked_id,
            .mode = "rows",
            .cause = "write_rows_unexpected",
            .place = try place_of(shell, book_path, book_source, "rows"),
        },
    }) |case| _ = try refused(shell, &dev, case);

    // One text in two actions: each says its own.
    const booked = try dev.request(.POST, "/book/" ++ booked_id, "{\"mode\":\"none\"}");
    try booked.expect_ok();
    _ = try refused(shell, &dev, .{
        .path = "/other/" ++ booked_id,
        .mode = "none",
        .cause = "write_constraint",
        .place = try place_of(shell, other_path, other_source, "other"),
    });
    _ = try refused(shell, &dev, .{
        .path = "/book/" ++ booked_id,
        .mode = "none",
        .cause = "write_constraint",
        .place = try place_of(shell, book_path, book_source, "first"),
    });

    try dev.wait_until_log_count(try shell.fmt("refused a write, at {s}; saved: nothing; " ++
        "cause: UNIQUE constraint failed: items.id, in write 2: ", .{lines_place}), 1);
    try commands_say(shell, project, reference, lines_place);

    // A line above: another place, said by the server that ran before.
    const server = (try dev.dev_server_pid()).?;
    const moved = "// A line more.\n" ++ book_source;
    try dir.writeFile(.{ .sub_path = book_path, .data = moved });
    try dev.wait_until_log_count("\nrebuilt", 1);
    _ = try refused(shell, &dev, .{
        .path = "/book/" ++ booked_id,
        .mode = "none",
        .cause = "write_constraint",
        .place = try place_of(shell, book_path, moved, "first"),
    });
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
}

fn commands_say(
    shell: *Shell,
    project: []const u8,
    reference: []const u8,
    place: []const u8,
) !void {
    try shell.pushd(project);
    defer shell.popd();

    const cli = project_tests.cli_exe;
    const failures = try shell.exec_raw("{cli} failures {reference}", .{
        .cli = cli,
        .reference = reference,
    });
    try project_tests.replay_expect(failures, 0, &.{
        try shell.fmt("refused a write\n  --> {s}\n  = saved: nothing\n", .{place}),
    }, &.{});
    const replayed = try shell.exec_raw("{cli} replay {reference}", .{
        .cli = cli,
        .reference = reference,
    });
    const at = try shell.fmt("(at {s})\n", .{place});
    try project_tests.replay_expect(replayed, 0, &.{at}, &.{});
    const checked = try shell.exec_raw("{cli} check", .{ .cli = cli });
    try project_tests.replay_expect(checked, 1, &.{at}, &.{});
}
