//! Project tests: a project whose actions are written in Zig
//! (`packages/zig/`, working, not official), under each command of
//! `kissly`. It is the guide's app as `examples/first-app-zig` has it: no
//! Node.js and no package is asked for.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_first_app = @import("project_tests_first_app.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const exited = std.process.Child.Term{ .Exited = 0 };

const page_path = "src/list_items.zig";

/// The guide's app in a new folder, whose path is returned.
fn project_make(shell: *Shell, tmp: *const std.testing.TmpDir) ![]const u8 {
    const project = try tmp.dir.realpathAlloc(shell.arena.allocator(), ".");
    try shell.exec("cp -r examples/first-app-zig/. {project}", .{ .project = project });
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    // What a command of `kissly` builds with, when no `dev` runs it.
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    return project;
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

test "zig project: the guide's app under dev, in a browser, a saved change, and its calls again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try project_tests_first_app.browse(shell, dev.port, "first-app-empty");

        // Every call of it, given again to the code that answered it.
        const again = try run(shell, project, &.{ "replay", "--all" });
        try project_tests.replay_expect(again, 0, &.{" 0 different; skipped 0\n"}, &.{});

        // Only a body: the server stays, and the program is compiled again.
        try project_tests.handler_edit(shell, tmp.dir, page_path, "<h1>Items", "<h1>Things");
        try dev.wait_until_log_count("\nrebuilt\n", 1);
        const page = try dev.request(.GET, "/", null);
        try page.expect_ok();
        try std.testing.expect(std.mem.indexOf(u8, page.body, "<h1>Things") != null);
    }
    try replayed(shell, project, tmp.dir);
}

// What `new` writes, untouched, in a browser.
test "zig project: kissly new --zig, its page under dev" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const folder = try tmp.dir.realpathAlloc(shell.arena.allocator(), ".");
    const made = try run(shell, folder, &.{ "new", "--zig", "app" });
    try project_tests.replay_expect(made, 0, &.{"  Created app/\n"}, &.{});
    const project = try shell.fmt("{s}/app", .{folder});
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        try project_tests_first_app.browse(shell, dev.port, "starter");
    }
    // No language, and both: nothing is made.
    for ([_][]const []const u8{ &.{ "new", "b" }, &.{ "new", "--ts", "--zig", "b" } }) |argv| {
        const refused = try run(shell, folder, argv);
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, refused.term);
        const said = "error[language_missing]";
        try std.testing.expect(std.mem.indexOf(u8, refused.stderr, said) != null);
    }
    try std.testing.expectError(error.FileNotFound, tmp.dir.access("b", .{}));
}

/// What was recorded while the page said "Items" differs now that it says
/// "Things", whatever was built since: of one reference, and of a folder of
/// texts. An action that panics is said, with its line.
fn replayed(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const changed = [_][]const u8{ "<h1>Items</h1>", "<h1>Things</h1>", "have changed since" };
    const all = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(all, 1, &changed, &.{});

    const shop = try run(shell, project, &.{ "failures", "--calls" });
    const reference = reference: {
        // The newest first: the last line is the first page that was asked.
        var lines = std.mem.splitBackwardsScalar(u8, shop.stdout, '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, ".list_items(") == null) continue;
            var words = std.mem.tokenizeScalar(u8, line, ' ');
            _ = words.next();
            break :reference words.next().?;
        }
        return error.NoCallRecorded;
    };
    const one = try run(shell, project, &.{ "replay", reference });
    try project_tests.replay_expect(one, 1, &changed, &.{});

    try dir.makeDir("calls");
    const text = "--export-text=calls/page.json";
    const exported = try run(shell, project, &.{ "failures", text, reference });
    try std.testing.expectEqual(exited, exported.term);
    const folder = try run(shell, project, &.{ "replay", "calls" });
    try project_tests.replay_expect(folder, 1, &changed, &.{});

    try project_tests.handler_edit(shell, dir, page_path, "<h1>Things", "<h1>Items");
    const restored = try run(shell, project, &.{ "replay", "calls" });
    try project_tests.replay_expect(restored, 0, &.{"ran 1: 1 same"}, &.{});

    try project_tests.handler_edit(
        shell,
        dir,
        page_path,
        "    page.html(markup, .{});\n",
        "    page.html(markup, .{});\n    @panic(\"planted\");\n",
    );
    const panicked = try run(shell, project, &.{ "replay", reference });
    try project_tests.replay_expect(panicked, 2, &.{
        "panic: planted",
        page_path ++ ":",
        "the handlers' process ended without answering",
    }, &.{});
}

/// A read by a field of the request's body.
const find_source =
    \\//! An item by its name, and how many trips it takes.
    \\
    \\const std = @import("std");
    \\const t = @import("kissly");
    \\
    \\pub const Status = enum { ok, not_found };
    \\
    \\const ItemRow = struct { name: []const u8 };
    \\pub const Prefetch = struct { item: ?ItemRow };
    \\pub const Data = struct { name: []const u8 };
    \\
    \\pub const Request = t.RequestContext(Data);
    \\pub const Context = t.HandlerContext(Prefetch, Data, Status);
    \\
    \\// [route] .find_item
    \\// match POST /find
    \\pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    \\    var buffer: [1024]u8 = undefined;
    \\    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    \\    const sent = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
    \\        .duplicate_field_behavior = .use_last,
    \\    }) catch return null;
    \\    return t.Message.init(.find_item, null, sent);
    \\}
    \\
    \\// [prefetch] .find_item
    \\pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    \\    return .{ .item = storage.query(
    \\        ItemRow,
    \\        "SELECT name FROM (SELECT 'Milk' AS name UNION SELECT 'Tea') WHERE name = ?1",
    \\        .{ctx.data.name},
    \\    ) };
    \\}
    \\
    \\// [handle] .find_item
    \\pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    \\    if (ctx.prefetched.item == null) return .{ .status = .not_found };
    \\    return .{ .status = .ok };
    \\}
    \\
    \\// [render] .find_item
    \\pub fn render(ctx: Context, page: *t.Page) void {
    \\    switch (ctx.status) {
    \\        .not_found => page.html("<p>None.</p>", .{}),
    \\        .ok => {
    \\            const milk = std.mem.eql(u8, ctx.prefetched.item.?.name, "Milk");
    \\            page.html(if (milk) "<p>Found Milk.</p>" else "<p>Found Tea.</p>", .{});
    \\        },
    \\    }
    \\}
    \\
;

/// What `dev` answered, and in how many calls of the program.
const Found = struct { body: []const u8, said: []const u8, calls: usize };

// The server reads the first `name` of a body and the route its last, so of
// a body with two the rows the server read are for another name: they are
// refused, and the right ones are read on a second trip.
test "zig project: a read takes one trip, and a second when the server read for another name" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try tmp.dir.writeFile(.{ .sub_path = "src/find_item.zig", .data = find_source });
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    var calls: usize = 0;
    for ([_]Found{
        .{ .body = "{\"name\": \"Milk\"}", .said = "<p>Found Milk.</p>", .calls = 1 },
        .{ .body = "{\"name\": \"None\"}", .said = "<p>None.</p>", .calls = 1 },
        .{
            .body = "{\"name\": \"Milk\", \"name\": \"Tea\"}",
            .said = "<p>Found Tea.</p>",
            .calls = 2,
        },
    }) |found| {
        errdefer std.debug.print("of: {s}\n", .{found.body});
        const answer = try dev.request(.POST, "/find", found.body);
        try answer.expect_ok();
        errdefer std.debug.print("answered: {s}\n", .{answer.body});
        try std.testing.expect(std.mem.indexOf(u8, answer.body, found.said) != null);

        calls += found.calls;
        const listed = try run(shell, project, &.{ "failures", "--calls" });
        try std.testing.expectEqual(calls, std.mem.count(u8, listed.stdout, ".find_item("));
    }
    // The program as it is answers each of them the same.
    const again = try run(shell, project, &.{ "replay", "--all" });
    try project_tests.replay_expect(again, 0, &.{" 0 different; skipped 0\n"}, &.{});
}

const vote_path = "src/add_vote.zig";

/// A person types and presses, in the page's own code.
const page_test =
    \\test: the form adds an item
    \\
    \\ann opens /
    \\    -> list_items ok
    \\ann types "Milk" in "Name"
    \\ann clicks "Add"
    \\    -> create_item ok
    \\    shows "Added Milk."
    \\expect SELECT count(*) FROM items
    \\    -> 1
    \\
;

/// A plain function and its test, which `zig test` runs.
const price_source =
    \\const std = @import("std");
    \\pub fn total_cents(cents: u32, count: u32) u32 {
    \\    return cents * count;
    \\}
    \\test "a price times how many" {
    \\    try std.testing.expectEqual(6, total_cents(2, 3));
    \\}
    \\
;

/// What the build reads of the actions' SQL, and what the tests reached.
const audit_lines = [_][]const u8{
    "\nrule     add_vote already_voted  src/add_vote.zig                       reached by " ++
        "one_vote.test, once\n",
    "\nwrites   votes.visitor add_vote  src/add_vote.zig                       in a new row\n",
    "\nreads    items.name list_items  src/list_items.zig                      in its SQL\n",
    "\nquery    add_vote vote  src/add_vote.zig                                finds by " ++
        "votes.item_id, votes.visitor\n",
};

test "zig project: check plays its tests, and repl its steps" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try project_make(shell, &tmp);
    try tmp.dir.writeFile(.{ .sub_path = "tests/page.test", .data = page_test });
    try tmp.dir.writeFile(.{ .sub_path = "src/price.zig", .data = price_source });
    try tmp.dir.writeFile(.{
        .sub_path = ".framework",
        .data = "version = 0.1.0\nunit_tests = zig test src/price.zig\n",
    });

    const all = try run(shell, project, &.{"check"});
    try project_tests.replay_expect(all, 0, &.{
        "3 tests passed, 11 steps\n",
        " random requests in 32 runs: nothing went wrong\n",
        "\n1 unit test passed\n",
    }, &.{});
    const audit = try tmp.dir.readFileAlloc(arena, "audit.txt", 1 << 20);
    for (audit_lines) |line| {
        errdefer std.debug.print("{s}not in:\n{s}", .{ line, audit });
        try std.testing.expect(std.mem.indexOf(u8, audit, line) != null);
    }
    // The compiler keeps its files in the machine's cache, and not here.
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(".zig-cache", .{}));

    try rule_broken(shell, project, tmp.dir);
    try repl_played(shell, project);
}

/// The rule's query forgets whose vote it asks for; then an action panics.
fn rule_broken(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const source = try dir.readFileAlloc(arena, vote_path, 64 * 1024);
    const voted = "    if (ctx.prefetched.vote != null) return";
    const one_vote = [_][]const u8{ "check", "tests/one_vote.test" };

    try project_tests.handler_edit(shell, dir, vote_path, "AND visitor = ?2", "AND ?2 = ?2");
    try project_tests.handler_edit(shell, dir, vote_path, voted, "    std.debug.print(" ++
        "\"voted: {}\\n\", .{ctx.prefetched.vote != null});\n" ++ voted);
    const forgotten = try run(shell, project, &one_vote);
    try project_tests.replay_expect(forgotten, 1, &.{
        "^^ it answered `already_voted`\n",
        "= printed: voted: true\n",
    }, &.{});

    try dir.writeFile(.{ .sub_path = vote_path, .data = source });
    try project_tests.handler_edit(shell, dir, vote_path, voted, "    if (ctx.prefetched.vote " ++
        "!= null) @panic(\"a second vote\");\n" ++ voted);
    const panicked = try run(shell, project, &one_vote);
    try project_tests.replay_expect(panicked, 1, &.{
        "^^^^^^^^ a handler ended the process it runs in\n",
        "`add_vote` ran: its code panicked",
    }, &.{});
    // The command it gives plays the same call, which says where.
    const before = "= again: ";
    const command = command: {
        const start = std.mem.indexOf(u8, panicked.stdout, before).? + before.len;
        const end = std.mem.indexOfScalarPos(u8, panicked.stdout, start, '\n').?;
        break :command panicked.stdout[start..end];
    };
    var words = std.mem.tokenizeScalar(u8, command, ' ');
    try std.testing.expectEqualStrings("kissly", words.next().?);
    const again = try run(shell, project, &.{ words.next().?, words.next().?, words.next().? });
    try project_tests.replay_expect(again, 2, &.{
        "panic: a second vote",
        "\n" ++ vote_path ++ ":",
    }, &.{});
    try dir.writeFile(.{ .sub_path = vote_path, .data = source });

    // The compiler, too, names the file that is edited and not its copy.
    try project_tests.handler_edit(shell, dir, vote_path, "fetched.vote !=", "fetched.votes !=");
    const refused = try run(shell, project, &one_vote);
    try project_tests.replay_expect(refused, 1, &.{
        vote_path ++ ":36:24: error: no field named 'votes' in struct",
        "\nerror: the build stopped: 1 error, in the words of Zig's compiler\n",
    }, &.{ "zig build-exe", "Build Summary", "referenced by" });
    try std.testing.expect(std.mem.startsWith(u8, refused.stderr, vote_path));
    try dir.writeFile(.{ .sub_path = vote_path, .data = source });
}

fn repl_played(shell: *Shell, project: []const u8) !void {
    try shell.pushd(project);
    defer shell.popd();

    const steps = "ann POST /items/$milk {\"name\": \"Milk\"}\nann POST /items/$milk/votes\n";
    try shell.cwd.writeFile(.{ .sub_path = "steps.txt", .data = steps });
    const played = try shell.exec_raw("sh -c {script}", .{
        .script = try shell.fmt("{s} repl empty < steps.txt", .{project_tests.cli_exe}),
    });
    try project_tests.replay_expect(played, 0, &.{
        "    -> add_vote ok\n    prefetch  item  1 row  name Milk\n",
        "{ message : You voted for Milk. }\n2 steps played\n",
    }, &.{});
}

const benchmark_program =
    \\const at = "http://" + process.env.ADDRESS;
    \\for (let turn = 0; turn < 1050; turn++) await (await fetch(at + "/")).text();
    \\
;

// The build it makes is timed with the program of the actions beside it.
// How long a request took is not looked at, only that it was answered.
test "zig project: benchmark times its requests" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = try project_make(shell, &tmp);
    try tmp.dir.writeFile(.{ .sub_path = "load.mjs", .data = benchmark_program });
    const timed = try run(shell, project, &.{
        "benchmark", "--against=none", "--rows=none", "--rounds=1", "--", "node", "load.mjs",
    });
    try project_tests.replay_expect(timed, 0, &.{"list_items "}, &.{});
}
