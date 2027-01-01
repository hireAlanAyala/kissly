//! Project tests: a developer's first hour.
//!
//! What `kissly new` writes, untouched, under `dev`; then the app
//! `docs/guide/your-first-app.md` makes of it (`examples/first-app`, the
//! files the guide's code is taken from: `docs_check.zig` holds the two
//! together), on the same database, each used in a real browser
//! (`packages/client/test/first_app_page.js`). The same for the feature
//! of `docs/guide/start.md` (`examples/first-feature`), which is another
//! app on the scaffold: its page is not live, and its action sends back
//! the piece it changed.
//!
//! And what `dev` says of readiness: it says it is running, or that a
//! saved file was reloaded, only when a page can be served, so the first
//! request after either is a page; and it says when the handlers failed
//! to start, and when they are slow.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const project_tests_repl = @import("project_tests_repl.zig");
const project_tests_types = @import("project_tests_types.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const example = "examples/first-app";
/// The files of the guide's app: every one is copied over the
/// scaffold's.
const example_files = [_][]const u8{
    "schema.sql",
    "migrations/0002_add_votes.sql",
    "migrations/0003_add_items_by_age.sql",
    "src/list_items.ts",
    "src/create_item.ts",
    "src/add_vote.ts",
    "src/browse_items.ts",
    "tests/one_vote.test",
};

/// What `dev` prints when the handlers' process ended before it was
/// ready, and when it is not ready in `handlers_slow_s` (cli.zig).
const said_failed = "your handlers did not start";
const said_slow = "your handlers are not ready after 10 s";

test "scaffolded project: the starter's page, then the guide's app, in a browser" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        // `start` returns when `dev` has said it is running: the first
        // request is a page.
        const first = try dev.request(.GET, "/", null);
        try first.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, first.body, "No items yet.") != null);
        try browse(shell, dev.port, "starter");
        try project_tests_types.check(shell, project);
        try project_tests_types.mistake_check(shell, project);
    }

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    var app = try std.fs.cwd().openDir(example, .{});
    defer app.close();

    try dir.makeDir("tests");
    for (example_files) |path| try app.copyFile(path, dir, path, .{});
    // The guide leaves the first migration as the scaffold wrote it, which
    // a migration that was applied has to be.
    const arena = shell.arena.allocator();
    try std.testing.expectEqualStrings(
        try std.fs.cwd().readFileAlloc(arena, "templates/ts/schema.sql", 64 * 1024),
        try app.readFileAlloc(arena, "migrations/0001_initial.sql", 64 * 1024),
    );

    // Its rule as a test, as the guide's last section and
    // `docs/guide/testing.md` show it: what they say `check` prints is
    // this file (`docs_check.zig`, `output_files`).
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try project_tests_check.check_expect(shell, project, 0, .{
        .stdout = @embedFile("testdata/check_first_app.txt"),
    });
    try rule_forgotten(shell, project, dir);
    try rule_broken(shell, project, dir);
    try project_tests_repl.first_app(shell, project, dir);

    // A name no page could hold. A test of its own, which the guide does
    // not show: what it says `check` prints counts one test.
    const pasted_name = [_][]const u8{"tests/pasted_name.test"};
    try app.copyFile(pasted_name[0], dir, pasted_name[0], .{});
    try project_tests_check.check_tests_expect(shell, project, &pasted_name, 0, .{
        .stdout = "1 test passed, 2 steps\n",
    });

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // The database the scaffold made is brought to the guide's schema.
    try dev.wait_until_log_count("site.db: applying migration 2 (0002_add_votes.sql)", 1);
    try dev.wait_until_log_count("site.db: migration 3 applied in ", 1);
    try browse(shell, dev.port, "first-app");
    try project_tests_types.check(shell, project);
}

const feature_example = "examples/first-feature";
/// The files a reader of `start.md` writes or changes: the feature's.
const feature_files = [_][]const u8{
    "schema.sql",
    "migrations/0002_add_votes.sql",
    "src/list_items.ts",
    "src/show_item.ts",
    "src/add_vote.ts",
    "tests/one_vote.test",
};

// What the guide's first page says, in its order: the feature is written
// while `dev` runs, its one test is played by name and with all the
// others, the test fails when the rule is broken, and a browser votes.
test "scaffolded project: the feature of the guide's first page, in a browser" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    var feature = try std.fs.cwd().openDir(feature_example, .{});
    defer feature.close();

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dir.makeDir("tests");
    for (feature_files) |path| try feature.copyFile(path, dir, path, .{});
    try dev.wait_until_log_count("site.db: applying migration 2 (0002_add_votes.sql)", 1);

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    const one_vote = [_][]const u8{"tests/one_vote.test"};
    try project_tests_check.check_tests_expect(shell, project, &one_vote, 0, .{
        .stdout = "1 test passed, 4 steps\n",
    });
    try project_tests_check.check_expect(shell, project, 0, .{
        .stdout = "1 test passed, 4 steps\n" ++
            "6400 random requests in 32 runs: nothing went wrong\n",
    });
    try browse(shell, dev.port, "first-feature");
    try project_tests_types.check(shell, project);

    // "Then break the rule in the code and see the test fail."
    try project_tests.handler_edit(
        shell,
        dir,
        "src/add_vote.ts",
        "WHERE item_id = ?1 AND visitor = ?2\", [ctx.id, ctx.visitor]),",
        "WHERE item_id = ?1\", [ctx.id]),",
    );
    try project_tests_check.check_tests_expect(shell, project, &one_vote, 1, .{
        .stdout = "failed: a person votes for an item once\n" ++
            "  --> tests/one_vote.test:13:17\n" ++
            "   |\n" ++
            "12 | bob POST /items/$milk/votes\n" ++
            "13 |     -> add_vote ok\n" ++
            "   |                 ^^ it answered `already_voted`\n" ++
            "   |\n" ++
            "   = page: { message : You have already voted for Milk. }\n" ++
            "\n1 of 1 test failed\n",
    });
}

/// The mistake the guide makes once its rule is a test ("Write the rule as
/// a test"): the query forgets whose vote it asks for. The build accepts
/// it, and the test's second person is refused. What the guide shows of
/// the failure is this file, but for the line that runs the call again
/// (`project_tests_check.zig`, `again_left_out`).
fn rule_forgotten(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const path = "src/add_vote.ts";
    const source = try dir.readFileAlloc(shell.arena.allocator(), path, 64 * 1024);

    try project_tests.handler_edit(
        shell,
        dir,
        path,
        "WHERE item_id = ?1 AND visitor = ?2\", [ctx.id, ctx.visitor]),",
        "WHERE item_id = ?1\", [ctx.id]),",
    );
    try project_tests_check.check_expect(shell, project, 1, .{
        .stdout = @embedFile("testdata/check_first_app_rule_broken.txt"),
    });
    try dir.writeFile(.{ .sub_path = path, .data = source });
}

/// The two ways the guide breaks its rule ("Watch the rule hold"): the
/// build refuses the first, and the database the second. The action is
/// left as it was.
fn rule_broken(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const path = "src/add_vote.ts";
    const source = try dir.readFileAlloc(shell.arena.allocator(), path, 64 * 1024);

    try project_tests.handler_edit(
        shell,
        dir,
        path,
        "  if (ctx.prefetched.vote) return \"already_voted\";\n",
        "",
    );
    try project_tests_check.check_expect(shell, project, 1, .{
        .stderr = "error[render_status_unreturned]: a [render] tests for a status its " ++
            "[handle] does not return\n  --> src/add_vote.ts:30:10\n",
    });

    try dir.writeFile(.{ .sub_path = path, .data = source });
    try project_tests.handler_edit(
        shell,
        dir,
        path,
        "[ctx.id, ctx.visitor]),",
        "[ctx.visitor, ctx.id]),",
    );
    try shell.pushd(project);
    defer shell.popd();

    const failed = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ failed.stdout, failed.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, failed.term);
    try std.testing.expect(std.mem.indexOf(u8, failed.stdout, "UNIQUE constraint failed: " ++
        "votes.item_id, votes.visitor, in write 1: INSERT INTO votes (item_id, visitor) " ++
        "VALUES (?1, ?2) (at src/add_vote.ts:21:3)\n") != null);
    try dir.writeFile(.{ .sub_path = path, .data = source });
}

fn browse(shell: *Shell, port: u16, page: []const u8) !void {
    try shell.exec("node packages/client/test/first_app_page.js {page} {base}", .{
        .page = page,
        .base = try shell.fmt("http://localhost:{d}", .{port}),
    });
}

// What the guide's app is in Zig (`examples/first-app-zig`), which has no
// scaffold yet: a folder of its files and a `.framework`. No Node.js and
// no package is asked for.
test "zig project: the guide's app under dev, in a browser, and a saved change" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r examples/first-app-zig/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try browse(shell, dev.port, "first-app-empty");

    // Only a body: the server stays, and the program is compiled again.
    const path = "src/list_items.zig";
    const source = try tmp.dir.readFileAlloc(arena, path, 64 * 1024);
    const changed = try std.mem.replaceOwned(u8, arena, source, "<h1>Items", "<h1>Things");
    try std.testing.expect(!std.mem.eql(u8, source, changed));
    try tmp.dir.writeFile(.{ .sub_path = path, .data = changed });
    try dev.wait_until_log_count("\nrebuilt\n", 1);
    const page = try dev.request(.GET, "/", null);
    try page.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, page.body, "<h1>Things") != null);

    // What is not built for Zig yet says so, and starts nothing.
    const refused = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ project_tests.cli_exe, "check" },
        .cwd = project,
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, refused.term);
    try std.testing.expect(std.mem.startsWith(u8, refused.stderr, "error[language_unready]: "));
}

test "scaffolded project: dev says it serves only when it does, and when it does not" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const path = "src/list_items.ts";
    const source = try dir.readFileAlloc(shell.arena.allocator(), path, 64 * 1024);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // A saved handler: said once the new process serves it.
    try dir.writeFile(.{ .sub_path = path, .data = try edited(shell, source, "") });
    try dev.wait_until_log_count("rebuilt\n", 1);
    const reloaded = try dev.request(.GET, "/", null);
    try reloaded.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, reloaded.body, "Nothing here yet.") != null);

    // Handlers that do not load: said, and not said to be restarted,
    // until a fix is saved.
    try dir.writeFile(.{
        .sub_path = path,
        .data = try edited(shell, source, "throw new Error(\"not today\");\n"),
    });
    try dev.wait_until_log_count(said_failed, 1);
    const failed = try dev.request(.GET, "/", null);
    try failed.expect_failure(.nothing_applied);
    try dir.writeFile(.{ .sub_path = path, .data = source });
    try dev.wait_until_log_count("rebuilt\n", 2);
    const fixed = try dev.request(.GET, "/", null);
    try fixed.expect_ok();

    // Handlers that load late: said once they are late, and again when
    // they serve.
    try dir.writeFile(.{
        .sub_path = path,
        .data = try edited(shell, source, "await new Promise((r) => setTimeout(r, 12_000));\n"),
    });
    try dev.wait_until_log_count(said_slow, 1);
    try dev.wait_until_log_count("rebuilt\n", 3);
    const late = try dev.request(.GET, "/", null);
    try late.expect_ok();

    // Each was said once.
    const log = try dev.log_read();
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, log, said_failed));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, log, said_slow));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, log, "listening on http://"));
    dev.stop();
    try dev_first_start(shell, project, dir, path, source);
}

/// `dev` started on handlers that do not load at once: its server answers
/// as soon as they failed, with a page that says why; and holds who asks
/// while they load late, until `dev` says that they are slow.
fn dev_first_start(
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,
    path: []const u8,
    source: []const u8,
) !void {
    try dir.writeFile(.{
        .sub_path = path,
        .data = try edited(shell, source, "throw new Error(\"not today\");\n"),
    });
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_log_count(said_failed, 1);
    const failed = try dev.request(.GET, "/", null);
    try failed.expect_failure(.nothing_applied);
    try dir.writeFile(.{ .sub_path = path, .data = source });
    try dev.wait_until_log_count("listening on http://", 1);
    dev.stop();

    try dir.writeFile(.{
        .sub_path = path,
        .data = try edited(shell, source, "await new Promise((r) => setTimeout(r, 14_000));\n"),
    });
    dev = try ProjectServer.start(shell, project);
    // The port is known from here on.
    try dev.wait_until_log_count(said_slow, 1);
    const early = try dev.request(.GET, "/", null);
    try early.expect_failure(.nothing_applied);
    try dev.wait_until_log_count("listening on http://", 1);
    const page = try dev.request(.GET, "/", null);
    try page.expect_ok();
}

/// The page's source with other words in it, and `last` after it.
fn edited(shell: *Shell, source: []const u8, last: []const u8) ![]const u8 {
    const arena = shell.arena.allocator();
    const words = try std.mem.replaceOwned(u8, arena, source, "No items yet.", "Nothing here yet.");
    try std.testing.expect(!std.mem.eql(u8, words, source));
    return shell.fmt("{s}{s}", .{ words, last });
}
