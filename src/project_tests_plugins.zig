//! Project tests: a plugin in a project whose actions are Zig. The plugin
//! is `src/testdata/plugin_hello/hello/`: a page, a save, a worker that
//! packs a card, a cron, and a test of its own. It is taken in as the
//! guide says (`docs/guide/plugins.md`): the folder is copied, its tables
//! are added, and the file it asks for is written.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const exited = std.process.Child.Term{ .Exited = 0 };

/// The guide's app in Zig with the plugin's folder in it and its tables.
/// The file the plugin asks for is not written yet.
fn project_make(shell: *Shell, tmp: *const std.testing.TmpDir) ![]const u8 {
    const project = try tmp.dir.realpathAlloc(shell.arena.allocator(), ".");
    try shell.exec("cp -r examples/first-app-zig/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    try tmp.dir.makeDir("plugins");
    try shell.exec("cp -r src/testdata/plugin_hello/hello {project}/plugins/hello", .{
        .project = project,
    });
    const arena = shell.arena.allocator();
    const tables = try tmp.dir.readFileAlloc(arena, "plugins/hello/tables.sql", 1 << 16);
    try tmp.dir.writeFile(.{ .sub_path = "migrations/0004_hello.sql", .data = tables });
    const schema = try tmp.dir.openFile("schema.sql", .{ .mode = .read_write });
    defer schema.close();

    try schema.seekFromEnd(0);
    try schema.writeAll(tables);
    return project;
}

fn yours_write(dir: std.fs.Dir) !void {
    try dir.writeFile(.{
        .sub_path = "plugins/hello/yours.zig",
        .data = "pub const heading = \"Guests\";\n",
    });
}

/// A command of `kissly` in the project.
fn run(shell: *Shell, project: []const u8, argv: []const []const u8) !std.process.Child.RunResult {
    const arena = shell.arena.allocator();
    return std.process.Child.run(.{
        .allocator = arena,
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{project_tests.cli_exe}, argv }),
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 4 * 1024 * 1024,
    });
}

fn said(text: []const u8, part: []const u8) !void {
    errdefer std.debug.print("not said: {s}\nin:\n{s}\n", .{ part, text });
    try std.testing.expect(std.mem.indexOf(u8, text, part) != null);
}

// What a person reads on the way in: the file that is theirs to write, and
// a mistake in the plugin's code at its place in plugins/, not in a copy.
test "plugin: the build says which file to write, and where a mistake is" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    const missing = try run(shell, project, &.{"build"});
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, missing.term);
    try said(missing.stderr, " --> plugins/hello/page.zig:5:");
    try said(missing.stderr, "no file `plugins/hello/yours.zig`");
    try said(missing.stderr, "= help: write that file");

    try yours_write(tmp.dir);
    const path = "plugins/hello/see.zig";
    try project_tests.handler_edit(shell, tmp.dir, path, ".{guest.id}", ".{guest.name}");
    const mistaken = try run(shell, project, &.{"build"});
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, mistaken.term);
    // At the start of a line: no folder before it.
    const lines = try shell.fmt("\n{s}", .{mistaken.stderr});
    try said(lines, "\nplugins/hello/see.zig:30:");

    try project_tests.handler_edit(shell, tmp.dir, path, ".{guest.name}", ".{guest.id}");
    // A plugin's worker names an action as any worker does.
    const worker = "plugins/hello/leave.zig";
    const names = "t.action.hello_card_made(ctx.id, .{ .card = packed_card });";
    try project_tests.handler_edit(shell, tmp.dir, worker, names, "_ = packed_card;");
    const unsaid = try run(shell, project, &.{"build"});
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, unsaid.term);
    try said(unsaid.stderr, "error[worker_names_no_action]");
    try said(unsaid.stderr, " --> plugins/hello/leave.zig:71:");

    try project_tests.handler_edit(shell, tmp.dir, worker, "_ = packed_card;", names);

    // What the build itself refuses, and the place a help names.
    const leave = "plugins/hello/leave.zig";
    const misspelt = [_][]const u8{ "= .name_missing }", "= .name_mising }" };
    try project_tests.handler_edit(shell, tmp.dir, path, " LIMIT 8", "");
    try project_tests.handler_edit(shell, tmp.dir, leave, misspelt[0], misspelt[1]);
    const refused = try run(shell, project, &.{"build"});
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, refused.term);
    for ([_]struct { []const u8, []const u8 }{
        .{ "query_all_without_limit", "plugins/hello/see.zig:22:9" },
        .{ "render_status_missing", "plugins/hello/leave.zig:46:54" },
    }) |wanted| {
        errdefer std.debug.print("{s}\n", .{refused.stderr});
        try std.testing.expect(project_tests.build_said(refused.stderr, wanted[0], wanted[1]));
    }
    try said(refused.stderr, "as the render writes it at plugins/hello/leave.zig:63?");

    try project_tests.handler_edit(shell, tmp.dir, path, "BY id\"", "BY id LIMIT 8\"");
    try project_tests.handler_edit(shell, tmp.dir, leave, misspelt[1], misspelt[0]);
    const built = try run(shell, project, &.{"build"});
    errdefer std.debug.print("{s}{s}\n", .{ built.stdout, built.stderr });
    try std.testing.expectEqual(exited, built.term);
    try said(built.stdout, "1 worker, 1 cron)");
}

// A plugin's tests are played after the project's, one of them by its
// path, and a run of it is a step of `repl` as any test's is.
test "plugin: check plays the plugin's tests after the project's, and one by its path" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try yours_write(tmp.dir);
    const card = "plugins/hello/tests/card.test";

    const one = try run(shell, project, &.{ "check", card });
    try project_tests.replay_expect(one, 0, &.{"1 test passed"}, &.{});
    const all = try run(shell, project, &.{"check"});
    try project_tests.replay_expect(all, 0, &.{"3 tests passed"}, &.{});
    const audit = try tmp.dir.readFileAlloc(shell.arena.allocator(), "audit.txt", 1 << 20);
    try said(audit, "hello/card.test");

    const steps = try run(shell, project, &.{ "repl", card });
    try project_tests.replay_expect(steps, 0, &.{"hello_card_made"}, &.{});

    // One that looks like a test and is not played is said, and refused.
    const misspelt = "plugins/hello/tests/late.tset";
    try tmp.dir.writeFile(.{ .sub_path = misspelt, .data = "test: late\n" });
    const late = try run(shell, project, &.{"check"});
    try project_tests.replay_expect(late, 2, &.{"  --> " ++ misspelt}, &.{});
    try tmp.dir.deleteFile(misspelt);

    // A name in both folders: each has a run of its own.
    try tmp.dir.rename(card, "plugins/hello/tests/one_vote.test");
    const same = try run(shell, project, &.{
        "check", "tests/one_vote.test", "plugins/hello/tests/one_vote.test",
    });
    try project_tests.replay_expect(same, 0, &.{"2 tests passed"}, &.{});

    // Broken, it is the plugin's file that is named.
    try project_tests.handler_edit(
        shell,
        tmp.dir,
        "plugins/hello/page.zig",
        "<li>{s} seen",
        "<li>{s}. seen",
    );
    try project_tests.handler_edit(
        shell,
        tmp.dir,
        "plugins/hello/tests/one_vote.test",
        "shows \"Ann\"",
        "shows \"Ann seen\"",
    );
    const broken = try run(shell, project, &.{"check"});
    try project_tests.replay_expect(
        broken,
        1,
        &.{"plugins/hello/tests/one_vote.test:"},
        &.{},
    );
}

// Copied in while `dev` runs: the folder `plugins/` is new to it, and a
// file saved in the plugin is a change as one in src/ is.
test "plugin: dev builds a plugin that is copied in, and a file of it that is saved" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try yours_write(tmp.dir);
    try tmp.dir.rename("plugins", "aside");

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try tmp.dir.rename("aside", "plugins");
    try dev.wait_until_body(.GET, "/hello", "<h1>Guests</h1>");
    const yours = "plugins/hello/yours.zig";
    try project_tests.handler_edit(shell, tmp.dir, yours, "Guests", "Visitors");
    try dev.wait_until_body(.GET, "/hello", "<h1>Visitors</h1>");
}

const guest_a = "/hello/000000000000000000000000000000a1";
const guest_b = "/hello/000000000000000000000000000000a2";
const guest_c = "/hello/000000000000000000000000000000a3";

// What a plugin brings runs as the application's own does: a worker that
// packs a file and the action it names, the action a failed run is given
// to, and a cron. Its calls are played again from their records.
test "plugin: its worker, its packed file, its cron, and its calls again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try yours_write(tmp.dir);
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        const left = try dev.request(.POST, guest_a, "{\"name\":\"Ada\"}");
        try said(left.body, "Hello!");
        try dev.wait_until_body(.GET, "/hello", "<li>Ada seen=1 card=/engine-pack/p");
        const page = try dev.request(.GET, "/hello", null);
        const start = std.mem.indexOf(u8, page.body, "/engine-pack/p").?;
        const end = std.mem.indexOfScalarPos(u8, page.body, start, ' ').?;
        const card = try dev.request(.GET, page.body[start..end], null);
        try std.testing.expectEqualStrings("Hello, Ada!", card.body);

        try (try dev.request(.POST, guest_b, "{\"name\":\"Nobody\"}")).expect_ok();
        try dev.wait_until_body(
            .GET,
            "/hello",
            "<li>Nobody seen=0 card= failed=the worker returned error.NobodyThere</li>",
        );
    }
    const again = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(again, 0, &.{" 0 different; skipped "}, &.{});
}

// The folder deleted while its worker had work: the next start names the
// worker, skips what it was asked, and serves the rest.
test "plugin: taken out while its worker had work, the start says so and goes on" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try yours_write(tmp.dir);
    try project_tests.handler_edit(
        shell,
        tmp.dir,
        "plugins/hello/leave.zig",
        "    var buffer: [64]u8 = undefined;\n",
        "    std.time.sleep(9 * std.time.ns_per_s);\n    var buffer: [64]u8 = undefined;\n",
    );
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try (try dev.request(.POST, guest_c, "{\"name\":\"Ada\"}")).expect_ok();
        // Killed at once: one that is asked to stop waits for its workers.
        const server = (try dev.dev_server_pid()).?;
        try std.posix.kill(server, std.posix.SIG.KILL);
    }
    try tmp.dir.deleteTree("plugins");

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try said(
        try dev.log_read(),
        "dispatches 'hello_card', which is not a worker of this project. Skipped: it can never " ++
            "complete",
    );
    try said((try dev.request(.GET, "/", null)).body, "<h1>Items");
    const gone = try dev.request(.GET, "/hello", null);
    try std.testing.expect(std.mem.indexOf(u8, gone.body, "Guests") == null);
}
