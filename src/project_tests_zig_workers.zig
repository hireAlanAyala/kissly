//! A project whose actions are Zig, with a worker
//! (`src/testdata/zig_workers/src/jobs.zig`), under `dev`: the request dispatches the worker, a
//! process of workers runs it and reads the database through the server,
//! and the action it names, or the one of a run that failed, is run with
//! no visitor. A cron beside them (`src/testdata/zig_workers/src/sweep.zig`)
//! marks what was counted.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

test "zig project: a worker's run ends in the action it names, and a failed one in its own" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // A job that is not there: a status its handle chooses by an expression.
    const missing = try dev.request(.GET, "/jobs/000000000000000000000000000000a0", null);
    try missing.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, missing.body, "data-framework-failure") == null);

    const counted = "/jobs/000000000000000000000000000000a1";
    const started = try dev.request(.POST, counted, "{\"text\":\"one two  three\"}");
    try started.expect_ok();
    try std.testing.expect(std.mem.indexOf(u8, started.body, "Counting.") != null);
    try dev.wait_until_body(.GET, counted, "<p id=\"job\">counted 3 ");
    // The cron's next run, within a second or two, finds it.
    try dev.wait_until_body(.GET, counted, "<p id=\"job\">counted 3 swept=1 ");

    // The worker returns an error: its run failed, and the failed action
    // is given why.
    const refused = "/jobs/000000000000000000000000000000a2";
    try (try dev.request(.POST, refused, "{\"text\":\"refuse this\"}")).expect_ok();
    try dev.wait_until_body(
        .GET,
        refused,
        "<p id=\"job\">failed 0 swept=0 reason=the worker returned error.TextRefused</p>",
    );

    // And one that returns with no action named has failed the same way.
    const unsaid = "/jobs/000000000000000000000000000000a3";
    try (try dev.request(.POST, unsaid, "{\"text\":\"/say nothing\"}")).expect_ok();
    try dev.wait_until_body(
        .GET,
        unsaid,
        "<p id=\"job\">failed 0 swept=0 reason=returned without naming an action</p>",
    );
}

// A read that failed is not "no row": the worker's code for no row does
// not run (`packages/zig/src/worker.zig`, `read_settle`). The run's
// process ends there, the server has why, and the next run has a process.
test "zig project: a worker's read that failed, or came after its time, ends the run there" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var noted = std.testing.tmpDir(.{});
    defer noted.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    const folder = try noted.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // The database cannot answer the read.
    const unread = "/jobs/000000000000000000000000000000b1";
    const unread_body = try std.fmt.allocPrint(arena, "{{\"text\":\"{s}/unread\"}}", .{folder});
    try (try dev.request(.POST, unread, unread_body)).expect_ok();
    try dev.wait_until_body(
        .GET,
        unread,
        "<p id=\"job\">failed 0 swept=0 reason=db.query: integer overflow: SELECT abs(",
    );
    try std.testing.expectError(error.FileNotFound, noted.dir.access("unread", .{}));

    // The run's time is up before the read is asked.
    const late = "/jobs/000000000000000000000000000000b2";
    const late_body = try std.fmt.allocPrint(arena, "{{\"text\":\"{s}/late\"}}", .{folder});
    try (try dev.request(.POST, late, late_body)).expect_ok();
    try dev.wait_until_body(.GET, late, "<p id=\"job\">failed 0 ");
    // Past the time the worker wakes and asks.
    std.time.sleep(2 * std.time.ns_per_s);
    try std.testing.expectError(error.FileNotFound, noted.dir.access("late", .{}));

    // Each of the two ended its process, and the next run has one.
    const counted = "/jobs/000000000000000000000000000000b3";
    try (try dev.request(.POST, counted, "{\"text\":\"one two\"}")).expect_ok();
    try dev.wait_until_body(.GET, counted, "<p id=\"job\">counted 2 ");
}

// `check` starts the project's program of actions for the worker's own
// code (`packages/zig/src/worker_run.zig`): its read is answered from the
// test's database, and its end is the action the test says.
test "zig project: check runs a worker's own code" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    const checked = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{ project_tests.cli_exe, "check" },
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 4 * 1024 * 1024,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ checked.stdout, checked.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, checked.term);
    try std.testing.expect(std.mem.indexOf(u8, checked.stdout, "1 test passed") != null);
    // A machine that lets no program make a network of its own runs no
    // worker, and says so.
    const refused = "note: no worker's own code was run, and workers.txt is as it was: ";
    if (std.mem.indexOf(u8, checked.stderr, refused) != null) return error.SkipZigTest;

    const list = try tmp.dir.readFileAlloc(arena, "workers.txt", 1 << 20);
    errdefer std.debug.print("{s}\n", .{list});
    for ([_][]const u8{
        "\ncount_words  ran  as tests/count.test gave it  {\"text\": \"one two\"}\n",
        "\ncount_words  read  SELECT text, state FROM jobs WHERE id = ?1\n",
        "-> job_counted {\"words\": 2}\n",
    }) |line| try std.testing.expect(std.mem.indexOf(u8, list, line) != null);
    try std.testing.expect(std.mem.indexOf(u8, list, "threw") == null);
}

/// A field of a small JSON answer, which holds no escape.
fn field(answer: []const u8, comptime name: []const u8) ![]const u8 {
    const before = "\"" ++ name ++ "\":\"";
    const start = (std.mem.indexOf(u8, answer, before) orelse return error.TestNoField) +
        before.len;
    const end = std.mem.indexOfScalarPos(u8, answer, start, '"') orelse return error.TestNoField;
    return answer[start..end];
}

// A visitor's file (`src/testdata/zig_workers/src/files.zig`): the page's
// three requests put it in the store, a handle is told of it and keeps
// its name, a render answers with it, a worker reads it from the store
// and packs half of it for anybody, and a handle deletes it.
test "zig project: a packed file is kept, shown, read and packed by a worker, and deleted" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try shell.exec("cp -r src/testdata/zig_workers/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    const contract = "%PDF-1.4 a contract of the test\n";
    const file = "/files/000000000000000000000000000000f1";
    const first = try dev.request_with_cookie(.GET, file, null, null);
    const visitor = first.set_cookie orelse return error.TestNoVisitor;
    const cookie: std.http.Header = .{
        .name = "Cookie",
        .value = try shell.fmt("__Host-visit_id={s}", .{visitor}),
    };
    const json: std.http.Header = .{ .name = "Content-Type", .value = "application/json" };

    // What the page's `pack` does: a pass, the bytes, and the name.
    const asked = try dev.request_headers(.POST, "/engine-pack", try shell.fmt(
        "{{\"size\":{d},\"type\":\"application/pdf\",\"public\":false}}",
        .{contract.len},
    ), &.{ cookie, json });
    try asked.expect_ok();
    const pass = try field(asked.body, "pass");
    const put = try dev.request_headers(.PUT, try field(asked.body, "put"), contract, &.{
        .{ .name = "Content-Type", .value = "application/pdf" },
        .{ .name = "Content-Encoding", .value = "identity" },
        .{ .name = "If-None-Match", .value = "*" },
    });
    try put.expect_ok();
    const done = try dev.request_headers(.POST, "/engine-pack/done", try shell.fmt(
        "{{\"pass\":\"{s}\"}}",
        .{pass},
    ), &.{ cookie, json });
    try done.expect_ok();
    const name = try field(done.body, "name");

    // A text nobody vouches for is no file, and the packed one is.
    const forged = try dev.request_headers(
        .POST,
        "/files/000000000000000000000000000000f2",
        "{\"file\":\"/photos/x.pdf\"}",
        &.{ cookie, json },
    );
    const refused = "<p id=\"file\">not a pdf</p>";
    try std.testing.expect(std.mem.indexOf(u8, forged.body, refused) != null);
    const added = try dev.request_headers(.POST, file, try shell.fmt(
        "{{\"file\":\"{s}\"}}",
        .{name},
    ), &.{ cookie, json });
    errdefer std.debug.print("added: {s}\n", .{added.body});
    try std.testing.expect(std.mem.indexOf(u8, added.body, "<p id=\"file\">kept</p>") != null);

    // The render's answer is the file: its visitor gets the bytes, and
    // another visitor a page.
    const shown = try dev.request_headers(.GET, file, null, &.{cookie});
    try std.testing.expectEqualStrings(contract, shown.body);
    const stranger = try dev.request(.GET, file, null);
    try std.testing.expect(std.mem.indexOf(u8, stranger.body, "No such file.") != null);

    // The worker read the file and packed its first half, which the
    // action it named was told of as a file: anybody may fetch it.
    const small = file ++ "/small";
    try dev.wait_until_body(.GET, small, "<p id=\"small\">/engine-pack/p");
    const told = try dev.request(.GET, small, null);
    const start = std.mem.indexOf(u8, told.body, "/engine-pack/p") orelse unreachable;
    const end = std.mem.indexOfScalarPos(u8, told.body, start, '<') orelse unreachable;
    const half = try dev.request(.GET, told.body[start..end], null);
    try std.testing.expectEqualStrings(contract[0 .. contract.len / 2], half.body);

    // Deleted with its row: it is shown no more.
    const removed = try dev.request_headers(.DELETE, file, null, &.{cookie});
    const gone = "<p id=\"file\">removed</p>";
    try std.testing.expect(std.mem.indexOf(u8, removed.body, gone) != null);
    const after = try dev.request_headers(.GET, file, null, &.{cookie});
    try std.testing.expect(std.mem.indexOf(u8, after.body, "No such file.") != null);
}
