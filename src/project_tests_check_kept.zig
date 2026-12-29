//! Project tests: a test that begins from kept rows (`check_kept.zig`),
//! end to end, on a project as `tiger-web new` writes it. `--keep` writes
//! the rows a test left; a migration is added; a test begins `from` the
//! file and reads the row as the migration made it. Then what is refused,
//! in the file and of `--keep`, and a migration that fails on the rows.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const Shell = @import("shell.zig");

const kept_path = "tests/kept/0001_lamp.sql";
const migration_2 = "migrations/0002_add_items_weight.sql";
const add_weight = "ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 7;\n";
const one_name = "CREATE UNIQUE INDEX items_one_name ON items (name);\n";

test "scaffolded project: check keeps a test's rows, and a later test begins from them" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    try project_tests_check.items_write(dir);
    const arena = shell.arena.allocator();

    // 1. The rows the scaffold's test leaves, written as the first
    // migration left the table.
    const items = [_][]const u8{ "--keep=" ++ kept_path, "tests/items.test" };
    try project_tests_check.check_tests_expect(shell, project, &items, 0, .{
        .stdout = "kept 1 row of 1 table in " ++ kept_path ++ ", as migration " ++
            "0001_initial.sql left them\n1 test passed, 3 steps\n",
    });
    const kept = try dir.readFileAlloc(arena, kept_path, 1 << 20);
    const head = "-- Rows kept by `tiger-web check --keep` from tests/items.test,\n" ++
        "-- as migration 0001_initial.sql left the tables.\n" ++
        "-- A test begins from them: `from kept/0001_lamp.sql` under its name,\n" ++
        "-- then an `at`.\n" ++
        "INSERT INTO items (rowid, id, name, created_at) VALUES (1, '";
    try std.testing.expect(std.mem.startsWith(u8, kept, head));
    try std.testing.expect(std.mem.indexOf(u8, kept[head.len..], "', 'Lamp', ") == 32);
    try std.testing.expectEqual(@as(usize, 5), std.mem.count(u8, kept, "\n"));

    // Never written twice: the second time it would hold today's rows.
    try check_holds(shell, project, &items, 2, .{
        .stderr = "error[keep_exists]: `--keep` does not write over " ++ kept_path ++
            "\n" ++
            "  = why: ",
    });
    try std.testing.expectEqualStrings(kept, try dir.readFileAlloc(arena, kept_path, 1 << 20));

    // 2. A column is added. The test of today begins from the row of
    // before, which the migration has given its default; `$item` is the
    // id it was, so the item sent again is the one there is.
    const schema = try dir.readFileAlloc(arena, "schema.sql", 1 << 20);
    const last = "  created_at INTEGER NOT NULL\n);\n";
    const schema_2 = try std.mem.replaceOwned(u8, arena, schema, last, "  created_at INTEGER " ++
        "NOT NULL,\n  weight INTEGER NOT NULL DEFAULT 7\n);\n");
    try std.testing.expect(schema_2.len > schema.len);
    try dir.writeFile(.{ .sub_path = "schema.sql", .data = schema_2 });
    try dir.writeFile(.{ .sub_path = migration_2, .data = add_weight });
    try dir.writeFile(.{ .sub_path = "tests/old.test", .data = old_test });
    try project_tests_check.check_tests_expect(shell, project, &.{"tests/old.test"}, 0, .{
        .stdout = "1 test passed, 4 steps\n",
    });
    // Beside a test that begins with nothing, twice the same.
    for (0..2) |_| try project_tests_check.check_tests_expect(
        shell,
        project,
        &.{ "tests/items.test", "tests/old.test" },
        0,
        .{ .stdout = "2 tests passed, 7 steps\n" },
    );
    // The row is there from the start: without it the test fails.
    try dir.writeFile(.{ .sub_path = "tests/old.test", .data = old_test_from_nothing });
    try check_holds(shell, project, &.{"tests/old.test"}, 1, .{
        .stdout = "    shows \"Lamp\"\n  |           ^^^^^^ the page does not say it\n",
    });
    try dir.writeFile(.{ .sub_path = "tests/old.test", .data = old_test });

    try refused(shell, project, dir, kept);
    try keep_refused(shell, project, dir);
    try migration_fails(shell, project, dir, kept, schema_2);
}

// The application of `gaps/old-rows`, which the guide's page shows
// (`docs/guide/testing-kept-rows.md`): a booking sold in January keeps
// January's terms. Its migration as it should be passes, and the list
// says which rule only rows of before reach; the migration that gives
// the old booking the new terms fails the test that begins from it,
// and no other.
test "kept rows: a booking of before keeps its terms, and a migration that takes them is found" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    const arena = shell.arena.allocator();
    for ([_][]const u8{ "src", "migrations" }) |folder| {
        try dir.deleteTree(folder);
        try dir.makeDir(folder);
    }
    try tree_copy(arena, gap_case ++ "/app", dir);

    try check_holds(shell, project, &.{}, 0, .{
        .stdout = "2 tests passed, 7 steps\n",
        .stderr = "note: audit.txt is new",
    });
    const audit = try dir.readFileAlloc(arena, "audit.txt", 1 << 20);
    for ([_][]const u8{
        "reached from kept rows by old_terms.test, once\n",
        "reached by new_terms.test, once\n",
        "\nnote     `reached from kept rows by`: only tests that begin from kept rows (`from`) " ++
            "got there. ",
    }) |line| try std.testing.expect(std.mem.indexOf(u8, audit, line) != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, audit, " by old_terms.test"));

    try tree_copy(arena, gap_case ++ "/wrong", dir);
    try check_holds(shell, project, &.{}, 1, .{ .stdout = 
        \\failed: a booking made in January keeps January's terms
        \\ --> tests/old_terms.test:6:15
        \\  |
        \\5 | ann POST /bookings/$early/cancel
        \\6 |     -> cancel ok_all_back
        \\  |               ^^^^^^^^^^^ it answered `ok`
        \\  |
        \\  = page: Cancelled. You get half back.
        \\  = this step wrote:
        \\      UPDATE bookings SET refund_cents = 4000 WHERE id = $early
        \\
    });
    try check_holds(shell, project, &.{}, 1, .{ .stdout = "\n1 of 2 tests failed\n" });
}

const gap_case = "gaps/old-rows";

/// Every file under `from`, a folder of the repository, laid over `to`.
fn tree_copy(arena: std.mem.Allocator, from: []const u8, to: std.fs.Dir) !void {
    var source = try std.fs.cwd().openDir(from, .{ .iterate = true });
    defer source.close();

    var walker = try source.walk(arena);
    defer walker.deinit();

    var copied: u32 = 0;
    while (try walker.next()) |entry| {
        switch (entry.kind) {
            .directory => try to.makePath(entry.path),
            .file => {
                try source.copyFile(entry.path, to, entry.path, .{});
                copied += 1;
            },
            else => return error.NotAFileOrFolder,
        }
    }
    try std.testing.expect(copied > 0);
}

/// `tiger-web check` with these arguments in the project, held to its
/// exit code and to text that what it said holds.
fn check_holds(
    shell: *Shell,
    project: []const u8,
    arguments: []const []const u8,
    exit: u8,
    held: struct { stdout: []const u8 = "", stderr: []const u8 = "" },
) !void {
    try shell.pushd(project);
    defer shell.popd();

    const result = try shell.exec_raw("{cli} check {arguments}", .{
        .cli = project_tests.cli_exe,
        .arguments = arguments,
    });
    errdefer std.debug.print("exit: {}\nstdout: {s}\nstderr: {s}\n", .{
        result.term,
        result.stdout,
        result.stderr,
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, held.stdout) != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, held.stderr) != null);
}

/// What a kept file may not hold, and a `from` that names none: the
/// test is not run, and the others are.
fn refused(shell: *Shell, project: []const u8, dir: std.fs.Dir, kept: []const u8) !void {
    const arena = shell.arena.allocator();
    const both = [_][]const u8{ "tests/items.test", "tests/old.test" };
    const into = "INSERT INTO items (id, name, created_at) ";
    const missing = "table items has no column named weight";
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "UPDATE items SET name = 'Lamb';\n", "error[kept_statement]: a file of kept rows " ++
            "holds what is no row\n --> " ++ kept_path ++ ":6:1\n" },
        .{ into ++ "SELECT id || 'x', name, 1 FROM items;\n", "^ reads `items.id`" },
        .{ into ++ "VALUES ('a', 'b', unixepoch());\n", "calls `unixepoch`" },
        .{ into ++ "VALUES ('a', '', 1);\n", "error[kept_row]: " ++
            "a kept row is not one the tables of its day take\n --> " ++ kept_path ++ ":6:1\n" },
        // The column of the second migration is not there on that day.
        .{ "INSERT INTO items (id, name, created_at, weight) VALUES ('a', 'b', 1, 2);\n", missing },
    };
    for (cases) |case| {
        try dir.writeFile(.{ .sub_path = kept_path, .data = try std.mem.concat(arena, u8, &.{
            kept, case[0],
        }) });
        for ([_][]const u8{
            case[1],
            kept_path ++ ": not run, as this test begins from it: tests/old.test\n",
        }) |text| try check_holds(shell, project, &both, 2, .{
            .stdout = "1 of 2 tests refused, 1 passed\n",
            .stderr = text,
        });
    }
    try dir.writeFile(.{ .sub_path = kept_path, .data = kept });

    const lines = [_]struct { []const u8, []const u8 }{
        .{ "from kept/0001_lamb.sql", "error[from_unknown]: a test begins from kept rows there " ++
            "are not\n --> tests/old.test:3:6\n" },
        .{ "from kept/0003_lamp.sql", "error[from_migration]" },
        .{ "from kept/lamp.sql", "error[from_form]" },
        .{ "from ../schema.sql", "error[from_form]" },
        .{ "from kept/0001_lamp.sql\nann GET /\n    -> list_items ok", "error[from_at]" },
    };
    for (lines) |line| {
        try dir.writeFile(.{ .sub_path = "tests/old.test", .data = try std.mem.replaceOwned(
            u8,
            arena,
            old_test,
            "from kept/0001_lamp.sql",
            line[0],
        ) });
        try check_holds(shell, project, &both, 2, .{
            .stdout = "1 of 2 tests refused, 1 passed\n",
            .stderr = line[1],
        });
    }
    // Not under the test's name.
    try dir.writeFile(.{ .sub_path = "tests/old.test", .data = old_test_from_late });
    try check_holds(shell, project, &both, 2, .{
        .stderr = "error[from_place]",
    });
    try dir.writeFile(.{ .sub_path = "tests/old.test", .data = old_test });
}

/// What `--keep` does not write: said, and no file made.
fn keep_refused(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const now = "tests/kept/0002_now.sql";
    const cases = [_]struct { u8, []const []const u8, []const u8 }{
        .{ 1, &.{"--keep=" ++ now}, "error[keep_one_test]: `--keep` takes one test\n" },
        .{ 1, &.{ "--keep", now, "tests/items.test" }, "error[argument_unknown]: `check` does " ++
            "not take `--keep`\n" ++
            "  = help: write `--keep=<file>`, once, and the test\n" },
        .{ 1, &.{ "--kep=" ++ now, "tests/items.test" }, "error[argument_unknown]: `check` does " ++
            "not take `--kep=" ++ now ++ "`\n" ++
            "  = help: write `--keep=<file>`" },
        .{ 1, &.{ "--keep=" ++ now, "tests/items.test", "tests/old.test" }, "error[keep_one" ++
            "_test]: `--keep` takes one test\n" },
        .{ 2, &.{ "--keep=tests/kept/0001_now.sql", "tests/items.test" }, "error[keep_" ++
            "number]: `--keep` writes rows of the newest migration, 0002_add_items_weight.sql, " ++
            "and `tests/kept/0001_now.sql` is numbered 1\n" },
        .{ 2, &.{ "--keep=tests/now.sql", "tests/items.test" }, "error[keep_name]: `--keep` " ++
            "does not take `tests/now.sql`\n" },
        .{ 2, &.{ "--keep=/tmp/0002_now.sql", "tests/items.test" }, "error[keep_name]: " ++
            "`--keep` does not take `/tmp/0002_now.sql`\n" },
    };
    for (cases) |case| {
        try check_holds(shell, project, case[1], case[0], .{
            .stderr = case[2],
        });
        try std.testing.expectError(error.FileNotFound, dir.access(now, .{}));
    }

    // A test that fails keeps nothing.
    try dir.writeFile(.{ .sub_path = "tests/fails.test", .data = fails_test });
    const fails = [_][]const u8{ "--keep=" ++ now, "tests/fails.test" };
    try check_holds(shell, project, &fails, 1, .{
        .stderr = "error[keep_failed]: " ++ now ++ " was not written: the test failed\n",
        .stdout = fails_shown,
    });
    try std.testing.expectError(error.FileNotFound, dir.access(now, .{}));
    try dir.deleteFile("tests/fails.test");

    // Nor one that leaves no row.
    try dir.writeFile(.{ .sub_path = "tests/empty.test", .data = empty_test });
    const empty = [_][]const u8{ "--keep=" ++ now, "tests/empty.test" };
    try check_holds(shell, project, &empty, 2, .{
        .stderr = "error[keep_empty]: " ++ now ++ " was not written: tests/empty.test left no " ++
            "row\n",
        .stdout = "1 test passed, 1 step\n",
    });
    try std.testing.expectError(error.FileNotFound, dir.access(now, .{}));
    try dir.deleteFile("tests/empty.test");

    // Nor one at whose end a worker runs: a worker is no row.
    try dir.writeFile(.{ .sub_path = "src/sweep.ts", .data = sweep_handlers });
    try dir.writeFile(.{ .sub_path = "src/answer.ts", .data = answer_handlers });
    try dir.writeFile(.{ .sub_path = "tests/left.test", .data = left_test });
    const left = [_][]const u8{ "--keep=" ++ now, "tests/left.test" };
    try check_holds(shell, project, &left, 2, .{
        .stderr = "error[keep_worker]: " ++ now ++ " was not written: `answer` still runs at " ++
            "the end of tests/left.test\n" ++
            "  = why: a worker that runs is no row",
        .stdout = "1 test passed, 3 steps\n",
    });
    try std.testing.expectError(error.FileNotFound, dir.access(now, .{}));
    for ([_][]const u8{ "src/sweep.ts", "src/answer.ts", "tests/left.test" }) |path| {
        try dir.deleteFile(path);
    }
}

/// A later migration that does not run on the rows fails the test, at
/// its `from`, in SQLite's words and at the migration's line. The tests
/// that begin with nothing pass: only the rows of before show it.
fn migration_fails(
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,
    kept: []const u8,
    schema: []const u8,
) !void {
    const arena = shell.arena.allocator();
    const first_end = std.mem.indexOf(u8, kept, "INSERT").?;
    const row = kept[first_end..];
    // The same row once more, under another id and rowid: two of a name.
    const second = try std.mem.replaceOwned(u8, arena, row, "VALUES (1, '", "VALUES (2, 'x");
    try std.testing.expect(second.len == row.len + 1);
    try dir.writeFile(.{ .sub_path = kept_path, .data = try std.mem.concat(arena, u8, &.{
        kept, second,
    }) });
    const both = [_][]const u8{ "tests/items.test", "tests/old.test" };
    try project_tests_check.check_tests_expect(shell, project, &both, 0, .{
        .stdout = "2 tests passed, 7 steps\n",
    });

    try dir.writeFile(.{ .sub_path = "schema.sql", .data = try std.mem.concat(arena, u8, &.{
        schema, one_name,
    }) });
    try dir.writeFile(.{ .sub_path = migration_2, .data = add_weight ++ one_name });
    try project_tests_check.check_tests_expect(shell, project, &both, 1, .{ .stdout = 
        \\failed: an item of before is listed, and has the weight it was given
        \\ --> tests/old.test:3:6
        \\  |
        \\3 | from kept/0001_lamp.sql
        \\  |      ^^^^^^^^^^^^^^^^^^ migration 0002_add_items_weight.sql does not run on these rows
        \\  |
        \\  = said: migrations/0002_add_items_weight.sql:2: UNIQUE constraint failed: items.name
        \\
    ++ "  = why: the rows of tests/kept/0001_lamp.sql are as migration 1 left the tables, and " ++
        "each later migration runs on them as on your real database: a server with such rows " ++
        "would not start\n" ++
        "  = help: correct the migration, so that it takes the rows there are. The rows were " ++
        "really made: changing the file would hide it\n" ++
        "\n" ++
        "1 of 2 tests failed\n" });
}

const old_test =
    \\test: an item of before is listed, and has the weight it was given
    \\
    \\from kept/0001_lamp.sql
    \\at 2026-12-27 09:00
    \\ann GET /
    \\    -> list_items ok
    \\    shows "Lamp"
    \\ann POST /items/$item {"name": "Lamp again"}
    \\    -> create_item ok
    \\expect SELECT name, weight FROM items WHERE id = $item
    \\    -> Lamp, 7
    \\
;

const old_test_from_nothing =
    \\test: an item of before is listed, and has the weight it was given
    \\
    \\at 2026-12-27 09:00
    \\ann GET /
    \\    -> list_items ok
    \\    shows "Lamp"
    \\
;

const old_test_from_late =
    \\test: an item of before is listed, and has the weight it was given
    \\
    \\at 2026-12-27 09:00
    \\from kept/0001_lamp.sql
    \\ann GET /
    \\    -> list_items ok
    \\
;

const fails_test =
    \\test: an item is named otherwise
    \\
    \\ann POST /items/$item {"name": "Lamp"}
    \\    -> create_item ok
    \\expect SELECT name FROM items WHERE id = $item
    \\    -> Lamb
    \\
;

const fails_shown = "failed: an item is named otherwise\n";

const empty_test =
    \\test: nothing is listed at first
    \\
    \\ann GET /
    \\    -> list_items ok
    \\
;

const left_test =
    \\test: a cron's worker runs at the end
    \\
    \\at 2026-12-26 10:00
    \\after 1m
    \\expect SELECT count(*) FROM items WHERE name = 'swept'
    \\    -> 1
    \\
;

/// A cron that asks for a worker, which a test's end finds running.
const sweep_handlers =
    \\import type { HandleContext, WriteDb } from "tigerweb-node";
    \\import { worker } from "tigerweb-node";
    \\
    \\// [cron] .sweep
    \\// every 1m
    \\
    \\// [prefetch] .sweep
    \\export function sweep_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .sweep
    \\export function sweep(ctx: HandleContext, db: WriteDb): string {
    \\  const id = ctx.random.id("swept");
    \\  db.execute(
    \\    "INSERT INTO items (id, name, created_at) VALUES (?1, 'swept', ?2)",
    \\    [id, ctx.now],
    \\  ).expectRows(1);
    \\  worker.answer(id, {});
    \\  return "ok";
    \\}
    \\
;

const answer_handlers =
    \\import type { WorkerContext, HandleContext, WriteDb } from "tigerweb-node";
    \\import { action } from "tigerweb-node";
    \\
    \\// [worker] .answer
    \\// timeout 30s
    \\// failed .answer_failed
    \\export async function answer(ctx: WorkerContext<{}>) {
    \\  action.answered(ctx.id, {});
    \\}
    \\
    \\// [prefetch] .answered
    \\export function answered_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .answered
    \\export function answered(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'answered' WHERE id = ?1", [ctx.id]).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [prefetch] .answer_failed
    \\export function answer_failed_prefetch() {
    \\  return {};
    \\}
    \\
    \\// [handle] .answer_failed
    \\export function answer_failed(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("UPDATE items SET name = 'failed' WHERE id = ?1", [ctx.id]).expectRows(1);
    \\  return "ok";
    \\}
    \\
;
