//! Project tests: a project's tables, from the developer's save to the
//! deployed server (`dte/migrations.zig`,
//! `docs/internal/decision-database.md`).
//!
//! What only real processes show: `dev` applying a migration when it is
//! saved, and going on when a server refuses to start; a server killed
//! in the middle of a migration; two servers on one database; a worker
//! whose run was still open when the server was replaced by one with
//! other tables; the command of the Dockerfile.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");
const EntryHeader = @import("dte/wal.zig").EntryHeader;

const ProjectServer = project_tests.ProjectServer;
const cli_exe = @import("test_options").cli_exe;
const zig_exe = @import("test_options").zig_exe;

const schema_1 = "CREATE TABLE items (\n  id TEXT PRIMARY KEY,\n  name TEXT NOT NULL\n);\n";
const schema_2 = "CREATE TABLE items (\n  id TEXT PRIMARY KEY,\n  name TEXT NOT NULL,\n" ++
    "  weight INTEGER NOT NULL DEFAULT 0\n);\n";
const migration_2 = "migrations/0002_add_items_weight.sql";
const add_weight = "ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;\n";

const exited_1: std.process.Child.Term = .{ .Exited = 1 };
const item_id = "aabbccdd11223344aabbccdd11223344";

test "scaffolded project: under dev, a column is added as the guide says, and a refusal waits" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const arena = shell.arena.allocator();
    try std.testing.expectEqualStrings(
        schema_1,
        try dir.readFileAlloc(arena, "migrations/0001_initial.sql", 4096),
    );
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const made = "site.db: new database, made from schema.sql (migrations 1 to 1)";
    try dev.wait_until_log_count(made, 1);
    _ = try dev.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"anvil\"}");

    // 1. The column is written in schema.sql: the build refuses, with
    // the migration to save, and the server goes on.
    try dir.writeFile(.{ .sub_path = "schema.sql", .data = schema_2 });
    try dev.wait_until_log_count("build failed — still running the previous build", 1);
    try dev.wait_until_log_count("-- " ++ migration_2, 1);
    try dev.wait_until_log_count(std.mem.trimRight(u8, add_weight, "\n"), 1);
    try dev.wait_until_body(.GET, "/", "anvil");

    // 2. The migration is saved, and applied.
    try dir.writeFile(.{ .sub_path = migration_2, .data = add_weight });
    const applying = "site.db: applying migration 2 (0002_add_items_weight.sql)";
    try dev.wait_until_log_count(applying, 1);
    try dev.wait_until_log_count("site.db: migration 2 applied in ", 1);
    try dev.wait_until_log_count("rebuilt\n", 1);

    // 3. The handlers use it, on the row that was there.
    try project_tests.handler_edit(
        shell,
        dir,
        "src/list_items.ts",
        "SELECT id, name FROM items",
        "SELECT id, name || ':' || weight AS name FROM items",
    );
    try dev.wait_until_body(.GET, "/", "anvil:0");
    // Misspelt, it is an error at its place, and the server goes on.
    const right = "SELECT id, name || ':' || weight AS name FROM items";
    const wrong = "SELECT id, name || ':' || wieght AS name FROM items";
    try project_tests.handler_edit(shell, dir, "src/list_items.ts", right, wrong);
    try dev.wait_until_log_count("no column `wieght`; there is `items.weight`", 1);
    try dev.wait_until_log_count("last changed by 0002_add_items_weight.sql, has: ", 1);
    try dev.wait_until_log_count("build failed — still running the previous build", 2);
    try dev.wait_until_body(.GET, "/", "anvil:0");
    try project_tests.handler_edit(shell, dir, "src/list_items.ts", wrong, right);

    // 4. A migration that was applied is edited: the build cannot know,
    // the server refuses to start, and `dev` waits for the next save.
    try dir.writeFile(.{ .sub_path = migration_2, .data = "-- grams\n" ++ add_weight });
    const refused = "error[migration_changed]: migration 2 has changed since it was applied to " ++
        "site.db";
    try dev.wait_until_log_count(refused, 1);
    try dev.wait_until_log_count("Waiting for the next save", 1);
    try std.posix.kill(dev.child.?.id, 0);
    // The next save may be a mistake of its own.
    try dir.writeFile(.{ .sub_path = migration_2, .data = "ALTER TABLE itens;\n" });
    try dev.wait_until_log_count("build failed — no server is running", 1);
    // Put back as it was, it starts again, on the port it had.
    try dir.writeFile(.{ .sub_path = migration_2, .data = add_weight });
    try dev.wait_until_body(.GET, "/", "anvil:0");
    try dev.wait_until_log_count(applying, 1);
    const log_text = try dev.log_read();
    try std.testing.expectEqual(1, std.mem.count(u8, log_text, applying));
    try std.testing.expectEqual(1, std.mem.count(u8, log_text, "listening on http://"));
}

/// A built project, and the start and kill of its server.
const Built = struct {
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,

    fn init(built: *Built, shell: *Shell) !void {
        const project = try project_tests.project_scaffold(shell);
        built.* = .{
            .shell = shell,
            .project = project,
            .dir = try std.fs.openDirAbsolute(project, .{}),
        };
        try shell.env.put("KISSLY_ZIG", zig_exe);
        try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    }

    fn deinit(built: *Built) void {
        built.dir.close();
        std.fs.cwd().deleteTree(built.project) catch {};
    }

    fn write(built: *Built, path: []const u8, data: []const u8) !void {
        try built.dir.writeFile(.{ .sub_path = path, .data = data });
    }

    fn build(built: *Built) !void {
        try built.shell.pushd(built.project);
        defer built.shell.popd();

        try built.shell.exec("{cli} build", .{ .cli = cli_exe });
    }

    fn start(built: *Built) !ProjectServer {
        return ProjectServer.start_built(built.shell, built.project, 0);
    }

    /// The server started as `start` does, which refuses: its exit code
    /// and what it said. Null when it is still running after ten
    /// seconds; it is then killed.
    fn start_ends(built: *Built) !std.process.Child.RunResult {
        try built.shell.pushd(built.project);
        defer built.shell.popd();

        return built.shell.exec_raw(
            "timeout --signal=KILL 10 ./framework/bin/server start --port=0 " ++
                "--development --data=built",
            .{},
        );
    }
};

test "scaffolded project: one server per database, and one killed leaves it free" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var built: Built = undefined;
    try built.init(shell);
    defer built.deinit();

    try built.build();

    var server = try built.start();
    defer server.stop();

    try server.wait_until_serving();
    const second = try built.start_ends();
    try std.testing.expectEqual(exited_1, second.term);
    try std.testing.expect(std.mem.indexOf(
        u8,
        second.stderr,
        "error[database_in_use]: built/site.db is in use by another server, " ++
            "process ",
    ) != null);
    try std.testing.expect(std.mem.endsWith(
        u8,
        second.stderr,
        "  = saved: nothing was changed\n" ++
            "  = why: two servers would write one database and one log\n" ++
            "  = help: stop the other one first\n",
    ));
    {
        try shell.pushd(built.project);
        defer shell.popd();

        try shell.cwd.writeFile(.{ .sub_path = ".framework", .data = "data = built\n" });
        const reset = try shell.exec_raw("./framework/bin/server reset", .{});
        try std.testing.expectEqual(exited_1, reset.term);
        const in_use = "/built/site.db is in use by another server";
        try std.testing.expect(std.mem.indexOf(u8, reset.stderr, in_use) != null);
    }
    try server.wait_until_body(.GET, "/", "No items yet");

    // The server alone is killed: were the lock in the hands of the
    // sidecar or the workers it started, the next would be refused.
    server.kill_server();
    var next = try built.start();
    defer next.stop();

    try next.wait_until_body(.GET, "/", "No items yet");
}

/// Rows enough, one after the other, for a migration of some seconds.
const slow = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000000) " ++
    "INSERT INTO items SELECT 'row-' || i, 'slow', 1 FROM n;\n" ++
    "DELETE FROM items WHERE name = 'slow';\n";

test "scaffolded project: a server killed in a migration leaves it to the next, whole" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var built: Built = undefined;
    try built.init(shell);
    defer built.deinit();

    try built.build();
    {
        var server = try built.start();
        defer server.stop();

        try server.wait_until_serving();
        _ = try server.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"anvil\"}");
    }

    // What shows the weights is in this build too, so that the next server
    // is the same one: a build more is a minute and a half.
    try built.write("src/list_items.ts", list_weights_source);
    try built.write("schema.sql", schema_2);
    try built.write(migration_2, add_weight ++ slow ++ "UPDATE items SET weight = weight + 1;\n");
    try built.build();
    var child = std.process.Child.init(&.{
        "sh",
        "-c",
        "exec ./framework/bin/server start --port=0 --development --data=built " ++
            ">killed.log 2>&1",
    }, shell.arena.allocator());
    child.cwd = built.project;
    try child.spawn();
    // In the middle of it: SQLite's own log has some of the rows.
    const written = for (0..1000) |_| {
        const size = if (built.dir.statFile("built/site.db-wal")) |stat| stat.size else |_| 0;
        if (size > 4 * 1024 * 1024) break true;
        std.time.sleep(10 * std.time.ns_per_ms);
    } else false;
    try std.posix.kill(child.id, std.posix.SIG.KILL);
    _ = try child.wait();
    const said = try built.dir.readFileAlloc(shell.arena.allocator(), "killed.log", 64 * 1024);
    errdefer std.debug.print("\nthe server said:\n{s}\n", .{said});
    try std.testing.expect(written);
    try std.testing.expect(std.mem.indexOf(u8, said, "applying migration 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, said, "migration 2 applied") == null);

    var next = try built.start();
    defer next.stop();
    // Once, not twice and not half.
    try next.wait_until_body(.GET, "/", "<p>anvil:1</p>");
}

const list_weights_source =
    \\import type {
    \\  RouteRequest,
    \\  RouteResult,
    \\  PrefetchContext,
    \\  PrefetchDb,
    \\  HandleContext,
    \\  RenderContext,
    \\  Page,
    \\} from "kissly";
    \\
    \\// [route] .list_items
    \\// match GET /
    \\export function route(_req: RouteRequest): RouteResult | null {
    \\  return {};
    \\}
    \\
    \\// [prefetch] .list_items
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { items: db.queryAll("SELECT id, name, weight FROM items ORDER BY id LIMIT 50", []) };
    \\}
    \\
    \\// [handle] .list_items
    \\export function handle(_ctx: HandleContext): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .list_items
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  const items = ctx.prefetched.items as any[] | null;
    \\  page.html((items ?? []).map((i: any) => `<p>${i.name}:${i.weight}</p>`).join(""), {});
    \\}
    \\
;

test "scaffolded project: a worker pending across a migration ends on the new tables" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var built: Built = undefined;
    try built.init(shell);
    defer built.deinit();

    try built.build();
    {
        var server = try built.start();
        defer server.stop();

        try server.wait_until_serving();
        _ = try server.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"anvil\"}");
        // Its run is open for a second, and its server is gone before.
        const late = try server.request(
            .POST,
            "/late",
            "{\"id\":\"" ++ item_id ++ "\",\"mode\":\"stuck\"}",
        );
        try late.expect_ok();
    }

    try built.write("schema.sql", schema_2);
    try built.write(migration_2, add_weight);
    try built.write("src/list_items.ts", list_weights_source);
    // The action that runs when it fails writes the new column.
    try project_tests.handler_edit(
        shell,
        built.dir,
        "src/stamp_late.ts",
        "SET name = ?1 WHERE",
        "SET name = ?1, weight = 7 WHERE",
    );
    try built.build();
    // A log that is not this database's is found before any table is
    // changed: were the migration applied first, neither build could be
    // started on what is left.
    const arena = shell.arena.allocator();
    const log_kept = try built.dir.readFileAlloc(arena, "built/site.db.wal", 1 << 24);
    try built.write("built/site.db.wal", "not a log, and longer than a header is: " ** 4);
    const refused = try built.start_ends();
    try std.testing.expectEqual(exited_1, refused.term);
    try std.testing.expect(std.mem.indexOf(u8, refused.stderr, "built/site.db.wal") != null);
    try std.testing.expect(std.mem.indexOf(u8, refused.stderr, "applying migration") == null);
    try built.write("built/site.db.wal", log_kept);

    var next = try built.start();
    defer next.stop();

    try next.wait_until_log_count("built/site.db: applying migration 2", 1);
    try next.wait_until_body(.GET, "/", "<p>late:no_answer:7</p>");

    // Each entry of the log says which tables its SQL was written for.
    const log = try built.dir.readFileAlloc(arena, "built/site.db.wal", 1 << 24);
    var entries: [2]u32 = .{ 0, 0 };
    var migration_last: u32 = 0;
    var offset: usize = 0;
    while (offset + @sizeOf(EntryHeader) <= log.len) {
        const hdr = std.mem.bytesToValue(EntryHeader, log[offset..][0..@sizeOf(EntryHeader)]);
        try std.testing.expect(hdr.migration >= migration_last);
        migration_last = hdr.migration;
        if (hdr.op > 0) entries[hdr.migration - 1] += 1;
        offset += hdr.entry_len;
    }
    try std.testing.expect(entries[0] >= 2);
    try std.testing.expect(entries[1] >= 1);
}

/// A deployed server (no `--development`) on `data`, the folder `create`
/// made, with its port in port.txt and what it says in deployed.log.
fn deployed_start(built: *Built, data: []const u8) !ProjectServer {
    const shell = built.shell;
    const arena = shell.arena.allocator();
    built.dir.deleteFile("port.txt") catch {};
    var child = std.process.Child.init(&.{
        "sh",
        "-c",
        "exec ./framework/bin/server start --address=127.0.0.1 --port=0 --data=\"$0\" " ++
            ">port.txt 2>deployed.log",
        data,
    }, arena);
    child.cwd = built.project;
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    var server: ProjectServer = .{
        .shell = shell,
        .project = built.project,
        .child = child,
        .port = 0,
    };
    for (0..1200) |_| {
        const text = built.dir.readFileAlloc(arena, "port.txt", 64 * 1024) catch "";
        if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
            server.port = try std.fmt.parseInt(u16, text[0..end], 10);
            return server;
        }
        std.time.sleep(100 * std.time.ns_per_ms);
    }
    _ = server.child.?.kill() catch {};
    std.debug.print("\nthe server never said its port, and said:\n{s}\n", .{
        built.dir.readFileAlloc(arena, "deployed.log", 1 << 20) catch "",
    });
    return error.TestUnexpectedResult;
}

test "scaffolded project: a new version whose handlers do not load applies no migration" {
    // A start that fails has changed nothing
    // (`docs/internal/decision-start-order.md`): version 2 has a new column
    // and handlers that throw as they load. Its start ends, the migration
    // was never begun, and version 1 starts on the database again. With
    // the handlers mended, version 2 applies the migration and serves.
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var built: Built = undefined;
    try built.init(shell);
    defer built.deinit();

    const arena = shell.arena.allocator();
    const list_items_1 = try built.dir.readFileAlloc(arena, "src/list_items.ts", 64 * 1024);
    try built.build();

    const data = try std.fs.cwd().realpathAlloc(arena, try shell.fmt("{s}/..", .{built.project}));
    const site = try shell.fmt("{s}/{s}-site", .{ data, std.fs.path.basename(built.project) });
    defer std.fs.cwd().deleteTree(site) catch {};

    const program = try shell.fmt("{s}/framework/bin/server", .{built.project});
    try shell.exec("{program} create --data={site}", .{ .program = program, .site = site });
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    {
        var server = try deployed_start(&built, site);
        defer server.stop();

        try server.wait_until_body(.GET, "/", "No items yet");
        _ = try server.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"anvil\"}");
    }

    // Version 2: the column, the handlers that read it, and a file of
    // theirs that throws as it loads (the built copy is what runs).
    try built.write("schema.sql", schema_2);
    try built.write(migration_2, add_weight);
    try built.write("src/list_items.ts", list_weights_source);
    try built.build();
    const run_copy = "framework/run/src/list_items.ts";
    const run_source = try built.dir.readFileAlloc(arena, run_copy, 64 * 1024);
    try built.write(run_copy, try shell.fmt(
        "{s}\nthrow new Error(\"no key for the payments\");\n",
        .{run_source},
    ));
    {
        try shell.pushd(built.project);
        defer shell.popd();

        const failed = try shell.exec_raw(
            "timeout --signal=KILL 90 ./framework/bin/server start --address=127.0.0.1 " ++
                "--port=0 --data={site}",
            .{ .site = site },
        );
        errdefer std.debug.print("\nversion 2 said:\n{s}\n", .{failed.stderr});
        try std.testing.expectEqual(exited_1, failed.term);
        try std.testing.expect(std.mem.indexOf(
            u8,
            failed.stderr,
            "threw as it loaded: Error: no key for the payments",
        ) != null);
        try std.testing.expectEqual(null, std.mem.indexOf(u8, failed.stderr, "applying migration"));
        try std.testing.expect(std.mem.indexOf(
            u8,
            failed.stderr,
            "  = saved: no table was changed: the version before this one starts on the data " ++
                "as it is\n",
        ) != null);
    }

    // Version 1 again, built from what it was.
    try built.write("schema.sql", schema_1);
    try built.dir.deleteFile(migration_2);
    try built.write("src/list_items.ts", list_items_1);
    try built.build();
    {
        var server = try deployed_start(&built, site);
        defer server.stop();
        errdefer std.debug.print("\nversion 1 said:\n{s}\n", .{
            built.dir.readFileAlloc(arena, "deployed.log", 1 << 20) catch "",
        });

        try server.wait_until_body(.GET, "/", "anvil");
    }

    // Version 2 with handlers that load.
    try built.write("schema.sql", schema_2);
    try built.write(migration_2, add_weight);
    try built.write("src/list_items.ts", list_weights_source);
    try built.build();
    var server = try deployed_start(&built, site);
    defer server.stop();

    try server.wait_until_body(.GET, "/", "<p>anvil:0</p>");
    const said = try built.dir.readFileAlloc(arena, "deployed.log", 1 << 20);
    try std.testing.expectEqual(1, std.mem.count(u8, said, "applying migration 2"));
}

test "scaffolded project: the Dockerfile's command serves the database `create` made" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var built: Built = undefined;
    try built.init(shell);
    defer built.deinit();

    try built.build();

    const arena = shell.arena.allocator();
    const dockerfile = try built.dir.readFileAlloc(arena, "Dockerfile", 64 * 1024);
    const at = std.mem.indexOf(u8, dockerfile, "\nCMD ").? + "\nCMD ".len;
    const line = std.mem.sliceTo(dockerfile[at..], '\n');
    const command = try std.json.parseFromSliceLeaky([]const []const u8, arena, line, .{});
    // Its volume and its port are the container's: here a folder beside
    // the project, and a port the server picks. The log is the test's to
    // read.
    const data = try shell.fmt("{s}-data", .{built.project});
    defer std.fs.cwd().deleteTree(data) catch {};

    const program = try shell.fmt("{s}/framework/bin/server", .{built.project});
    try shell.exec("{program} create --data={data}", .{ .program = program, .data = data });
    const argv = try arena.alloc([]const u8, command.len + 3);
    argv[0..3].* = .{ "sh", "-c", "exec \"$0\" \"$@\" >port.txt 2>dev.log" };
    for (command, argv[3..]) |argument, *target| {
        target.* = if (std.mem.eql(u8, argument, "--port=3000"))
            "--port=0"
        else if (std.mem.eql(u8, argument, "--data=/data"))
            try shell.fmt("--data={s}", .{try std.fs.cwd().realpathAlloc(arena, data)})
        else
            argument;
    }
    var child = std.process.Child.init(argv, arena);
    child.cwd = built.project;
    // `docker run -e SECRET_KEY=`, as the Dockerfile says.
    try shell.env.put("SECRET_KEY", "0123456789abcdef0123456789abcdef");
    child.env_map = &shell.env;
    child.stdin_behavior = .Ignore;
    try child.spawn();
    var server: ProjectServer = .{
        .shell = shell,
        .project = built.project,
        .child = child,
        .port = 0,
    };
    defer server.stop();

    for (0..1200) |_| {
        const text = built.dir.readFileAlloc(arena, "port.txt", 64 * 1024) catch "";
        if (std.mem.indexOfScalar(u8, text, '\n')) |end| {
            server.port = try std.fmt.parseInt(u16, text[0..end], 10);
            break;
        }
        std.time.sleep(100 * std.time.ns_per_ms);
    } else return error.TestUnexpectedResult;
    try server.wait_until_body(.GET, "/", "No items yet");
}
