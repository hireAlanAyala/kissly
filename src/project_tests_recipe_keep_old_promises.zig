//! Project tests: the recipe "Keep old promises".
//!
//! `examples/recipes/keep-old-promises`, the app the code of
//! `site/docs/recipes/keep-old-promises.md` is from (`docs_check.zig`
//! holds the two together), in a scaffolded project under `dev`. First
//! as it was before its terms changed: Ann books. Then as it is, on the
//! same database: the migration runs, and in a real browser
//! (`packages/client/test/recipe_keep_old_promises.js`) she cancels late
//! and gets what she was promised.
//!
//! Then what the page says of its tests, by breaking the app: which of
//! them sees the old terms changed, and that the one that begins from a
//! booking kept in January sees a page that asks for today's terms and a
//! migration that gives them to every booking.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const example = "examples/recipes/keep-old-promises";
const browser_run = "packages/client/test/recipe_keep_old_promises.js";
const page = "site/docs/recipes/keep-old-promises.md";

const ann = "a" ** 32;
const bob = "b" ** 32;
/// Two days before her stay: too late by the new terms, not by hers.
const eve = "e" ** 32;
const kept_path = "tests/kept/0001_january.sql";

const new_terms_failed = "failed: in the last 72 hours, nothing comes back";
const old_terms_failed = "failed: a booking made in January keeps January's terms";

/// The query of the page that tells whether the old terms can go.
const still_promised =
    \\SELECT count(*) FROM bookings
    \\WHERE terms = 1 AND refund_cents IS NULL
    \\AND starts_at > unixepoch() * 1000
;

test "recipe: a booking made before the terms changed is refunded by the old ones" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.deleteTree("src");
    try shell.exec("cp -R {example}/. {project}", .{ .example = example, .project = project });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    // January: the version before the change, and two who book.
    try before_the_change(shell, dir);
    try kept_expect(shell, project, dir);
    const starts = try shell.exec_stdout("date -u -d {when} +%FT%TZ", .{ .when = "+12 hours" });
    const book = try shell.fmt("{{\"starts\":\"{s}\",\"terms\":1}}", .{starts});
    const later = try shell.exec_stdout("date -u -d {when} +%FT%TZ", .{ .when = "+48 hours" });
    const book_later = try shell.fmt("{{\"starts\":\"{s}\",\"terms\":1}}", .{later});
    {
        var dev = try project_tests.ProjectServer.start(shell, project);
        defer dev.stop();

        try dev.wait_until_body(.GET, "/", "you get $40.00 back.");
        for ([_][]const u8{ ann, bob }) |id| {
            const booked = try dev.request(.POST, try shell.fmt("/bookings/{s}", .{id}), book);
            try booked.expect_ok();
            try std.testing.expect(std.mem.indexOf(u8, booked.body, "Your booking") != null);
        }
        const booked = try dev.request(.POST, "/bookings/" ++ eve, book_later);
        try booked.expect_ok();
    }

    // February: the app as it is, on January's database.
    try shell.exec("cp -R {example}/. {project}", .{ .example = example, .project = project });
    try check_passes(shell, project);
    {
        var dev = try project_tests.ProjectServer.start(shell, project);
        defer dev.stop();

        try dev.wait_until_log_count("applying migration 2 (0002_add_bookings_terms.sql)", 1);
        try dev.wait_until_body(.GET, "/", "you get $0.00 back.");
        try promised_expect(shell, project, "3");
        // The page of the cabin was open since January: nothing is booked.
        const open = try dev.request(.POST, "/bookings/" ++ "c" ** 32, book);
        try open.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, open.body, "The terms have changed.") != null);

        const day = try shell.exec_stdout("date -u -d {when} +%F", .{ .when = "+3 days" });
        try shell.exec("node " ++ browser_run ++ " {base} {day} {ann}", .{
            .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
            .day = day,
            .ann = @as([]const u8, ann),
        });
        try dev.wait_until_body(.GET, "/bookings/" ++ ann, "Cancelled. You get $40.00 back.");
        const cancelled = try dev.request(.POST, "/bookings/" ++ eve ++ "/cancel", "{}");
        try cancelled.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, cancelled.body, "get $80.00 back.") != null);
        const bob_reads = "in the last 24 hours and you get $40.00 back.";
        try dev.wait_until_body(.GET, "/bookings/" ++ bob, bob_reads);
        try project_tests_types.check(shell, project);
    }
    try promised_expect(shell, project, "1");
    try mistakes(shell, project, dir);
}

/// The project as it was in January: one refund, and no column for it.
fn before_the_change(shell: *Shell, dir: std.fs.Dir) !void {
    try dir.deleteFile("migrations/0002_add_bookings_terms.sql");
    try dir.writeFile(.{
        .sub_path = "schema.sql",
        .data = try dir.readFileAlloc(
            shell.arena.allocator(),
            "migrations/0001_initial.sql",
            4096,
        ),
    });
    const edit = project_tests.handler_edit;
    try edit(shell, dir, "src/lib/refund.ts", "TERMS_TODAY = 2", "TERMS_TODAY = 1");
    try edit(shell, dir, "src/lib/refund.ts", "switch (booking.terms)", "switch (1 as number)");
    try book_without_terms(shell, dir);
    try edit(shell, dir, "src/show_booking.ts", "refund_cents, terms\n", "refund_cents\n");
    try edit(shell, dir, "src/cancel_booking.ts", "refund_cents, terms FROM", "refund_cents FROM");
}

/// Each mistake alone, and what sees it.
fn mistakes(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const edit = project_tests.handler_edit;

    // Terms that are wrong, in what they pay or from when: the old ones are
    // seen by the function's test and by the one that begins from January's
    // booking, the new ones by the `.test` alone.
    const path = "src/lib/refund.ts";
    const refund = try dir.readFileAlloc(arena, path, 4096);
    const old = "{ hours: 24, back: half }";
    for ([_][]const u8{ "{ hours: 24, back: 0 }", "{ hours: 72, back: half }" }) |wrong| {
        try edit(shell, dir, path, old, wrong);
        try std.testing.expect(!try functions_pass(shell, project));
        try check_fails(shell, project, old_terms_failed);
        try dir.writeFile(.{ .sub_path = path, .data = refund });
    }
    const new = "{ hours: 72, back: 0 }";
    for ([_][]const u8{ "{ hours: 72, back: half }", "{ hours: 24, back: 0 }" }) |wrong| {
        try edit(shell, dir, path, new, wrong);
        try std.testing.expect(try functions_pass(shell, project));
        try check_fails(shell, project, "failed: ");
        try dir.writeFile(.{ .sub_path = path, .data = refund });
    }

    // The save leans on the column's default: a new booking has old terms.
    const book = try dir.readFileAlloc(arena, "src/book.ts", 4096);
    try book_without_terms(shell, dir);
    try check_fails(shell, project, new_terms_failed);
    try dir.writeFile(.{ .sub_path = "src/book.ts", .data = book });

    // The booking's page asks for today's terms.
    const show = try dir.readFileAlloc(arena, "src/show_booking.ts", 4096);
    const today = "promise({ ...booking, terms: 2 })";
    try edit(shell, dir, "src/show_booking.ts", "promise(booking)", today);
    try std.testing.expect(try functions_pass(shell, project));
    try check_fails(shell, project, old_terms_failed);
    try dir.writeFile(.{ .sub_path = "src/show_booking.ts", .data = show });

    // The migration gives them to every booking there is.
    const migration = "migrations/0002_add_bookings_terms.sql";
    const add = try dir.readFileAlloc(arena, migration, 4096);
    const all = try shell.fmt("{s}UPDATE bookings SET terms = 2;\n", .{add});
    try dir.writeFile(.{ .sub_path = migration, .data = all });
    try std.testing.expect(try functions_pass(shell, project));
    try check_fails(shell, project, old_terms_failed);
    try dir.writeFile(.{ .sub_path = migration, .data = add });
    try check_passes(shell, project);
}

/// The booking the tests begin from is what January's code left: written
/// again by `check --keep`, it is the same bytes.
fn kept_expect(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const kept = try dir.readFileAlloc(arena, kept_path, 4096);
    try dir.deleteFile(kept_path);
    try dir.writeFile(.{ .sub_path = "tests/ann_books.test", .data = 
        \\test: Ann books in January
        \\
        \\at 2026-01-10 09:00
        \\ann POST /bookings/$ann {"starts": "2026-03-01", "terms": 1}
        \\    -> book ok
        \\
    });
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} check --keep={kept} tests/ann_books.test", .{
            .cli = project_tests.cli_exe,
            .kept = @as([]const u8, kept_path),
        });
    }
    try std.testing.expectEqualStrings(kept, try dir.readFileAlloc(arena, kept_path, 4096));
    try dir.deleteFile("tests/ann_books.test");
}

fn book_without_terms(shell: *Shell, dir: std.fs.Dir) !void {
    const edit = project_tests.handler_edit;
    try edit(shell, dir, "src/book.ts", "paid_cents, terms)", "paid_cents)");
    try edit(shell, dir, "src/book.ts", "?3, ?4)", "?3)");
    try edit(shell, dir, "src/book.ts", "PRICE, TERMS_TODAY]", "PRICE]");
}

fn functions_pass(shell: *Shell, project: []const u8) !bool {
    try shell.pushd(project);
    defer shell.popd();

    const result = try shell.exec_raw("node --import tsx --test src/lib/refund.test.ts", .{});
    return result.term == .Exited and result.term.Exited == 0;
}

fn check_fails(shell: *Shell, project: []const u8, said: []const u8) !void {
    try shell.pushd(project);
    defer shell.popd();

    const result = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, said) != null);
}

fn check_passes(shell: *Shell, project: []const u8) !void {
    try shell.pushd(project);
    defer shell.popd();

    const result = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
    for ([_][]const u8{
        "4 tests passed, 24 steps\n",
        "6400 random requests in 32 runs: nothing went wrong\n1 unit test passed\n",
    }) |said| try std.testing.expect(std.mem.indexOf(u8, result.stdout, said) != null);
}

/// How many bookings the old terms are still owed to, as the page asks.
fn promised_expect(shell: *Shell, project: []const u8, expected: []const u8) !void {
    const arena = shell.arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(arena, page, 1 << 20);
    try std.testing.expect(std.mem.indexOf(u8, text, still_promised) != null);
    const answer = try shell.exec_stdout("node -e {script} {database} {query}", .{
        .script = "const { DatabaseSync } = require('node:sqlite');" ++
            "const [path, query] = process.argv.slice(1);" ++
            "const database = new DatabaseSync(path, { readOnly: true });" ++
            "console.log(Object.values(database.prepare(query).get()).join());",
        .database = try shell.fmt("{s}/site.db", .{project}),
        .query = @as([]const u8, still_promised),
    });
    try std.testing.expectEqualStrings(expected, answer);
}
