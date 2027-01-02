//! Project tests: a project at every limit of its size at once
//! (`dte/protocol.zig`, "A project's size") is built, started and
//! asked, and its tests run.
//!
//! What it proves: the limits are ones the framework keeps. A project
//! grows by an action at a time, and whatever stops it is said by the
//! build at the developer's line. A check whose work grew, a compile
//! time allowance (`@setEvalBranchQuota`) that no longer covers the
//! limits, a table with less room than a limit says, or a limit raised
//! without the rest, stops this project in the compiler or as it
//! starts. (2026-12-27: a project of 42 actions stopped compiling, with
//! an error from inside `dte/project.zig`; nothing in the
//! repository had more than 34.)
//!
//! At once: every action the operations file has room for (256 workers,
//! each naming 32 actions; 16 crons; 128 actions the workers name; 600
//! with a route, each its own page), names as long as they may be,
//! paths of 256 bytes with four parameters, half of them live, 1,000
//! statuses with 64 in each action that writes, prefetches of 16
//! queries and of the 4 the server runs ahead, SQL as long as it may
//! be, 1,000 migrations and 1,023 files of `assets/`. Not at their
//! limits: the bytes of files and migrations together, which are read
//! and not compiled, and every query's SQL at once, which is more text
//! than a project's files may hold.
//!
//! What it costs: about 100 seconds of one core. The scan is 20 s of
//! each of the two builds (the CLI under test is a Debug build), the
//! compiler 20 to 30 s for the server and as long for the check program,
//! both Debug, whose checks are the most there are. `ReleaseSafe`
//! compiles no loop over a project that these do not.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary. A project of Zig, whose actions the compiler
//! goes over too: `project_tests_zig_size.zig`.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const files = @import("dte/files.zig");
const migrations = @import("dte/migrations.zig");
const parse = @import("dte/parse.zig");
const protocol = @import("dte/protocol.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

/// The actions with no route that workers name; the first of them is
/// every worker's failure action.
const submitted_count = 128;
const requests_count = protocol.operations_max - protocol.workers_max - protocol.crons_max -
    submitted_count;
/// The actions of one file: some tens of files, each under the size a
/// file may have.
const file_actions_max = 40;

comptime {
    // A worker names its limit of actions, and not its failure action.
    assert(submitted_count > protocol.worker_operations_max);
    assert(requests_count > 0);
    // Reads and writes by turns, so both ends of the table are asked.
    assert(requests_count % 2 == 0);
}

const imports =
    \\import { worker, action } from "kissly";
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "kissly";
    \\import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";
    \\import type { WorkerContext, ReadDb } from "kissly";
    \\
    \\
;

/// The project as it is written, an action at a time. `text` is the
/// file being written; each kind of action begins one of its own.
const Writer = struct {
    arena: std.mem.Allocator,
    project: std.fs.Dir,
    text: std.ArrayList(u8),
    files_count: u32 = 0,
    file_actions: u32 = 0,
    actions_count: u32 = 0,
    /// Every refusal given so far, so that each of the project's is
    /// returned by some action.
    refusals: u32 = 0,

    fn action_begin(writer: *Writer) !void {
        if (writer.file_actions == file_actions_max) try writer.file_end();
        if (writer.file_actions == 0) try writer.text.appendSlice(imports);
        writer.file_actions += 1;
        writer.actions_count += 1;
    }

    fn file_end(writer: *Writer) !void {
        assert(writer.file_actions > 0);
        const path = try std.fmt.allocPrint(writer.arena, "src/part_{d}.ts", .{writer.files_count});
        try writer.project.writeFile(.{ .sub_path = path, .data = writer.text.items });
        writer.text.clearRetainingCapacity();
        writer.file_actions = 0;
        writer.files_count += 1;
    }

    fn print(writer: *Writer, comptime format: []const u8, args: anytype) !void {
        try writer.text.writer().print(format, args);
    }

    fn prefetch(
        writer: *Writer,
        name: []const u8,
        param: []const u8,
        count: u32,
        sql_size: u32,
    ) !void {
        assert(count <= protocol.queries_max);
        const index = writer.actions_count;
        try writer.print("// [prefetch] .{s}\nexport function prefetch_{d}" ++
            "(ctx: PrefetchContext, db: PrefetchDb) {{\n  return {{\n", .{ name, index });
        for (0..count) |query| {
            const key = try name_of(writer.arena, "rows", query, protocol.prefetch_key_max);
            const sql = "SELECT id, name FROM items WHERE created_at < 0 OR id=?1 LIMIT 5";
            assert(sql.len <= sql_size);
            const pad = try writer.arena.alloc(u8, sql_size - sql.len);
            @memset(pad, ' ');
            try writer.print("    {s}: db.queryAll(\"{s}{s}\", [{s}]),\n", .{
                key, sql, pad, param,
            });
        }
        try writer.print("  }};\n}}\n\n", .{});
    }

    /// A handle that writes, and returns as many statuses as one may:
    /// `ok`, which it answers, and refusals. Returns where they begin.
    fn handle(writer: *Writer, name: []const u8, id: []const u8, worker: ?[]const u8) !u32 {
        const first = writer.refusals;
        try writer.print("// [handle] .{s}\nexport function handle_{d}" ++
            "(ctx: HandleContext, db: WriteDb): string {{\n", .{ name, writer.actions_count });
        for (0..protocol.operation_statuses_max - 1) |index| {
            const status = try status_of(writer.arena, writer.refusals);
            try writer.print("  if (ctx.now === {d}) return \"{s}\";\n", .{ index, status });
            writer.refusals += 1;
        }
        try writer.print("  db.execute(\"INSERT OR IGNORE INTO items (id, name, created_at) " ++
            "VALUES (?1, 'n', ?2)\", [{s}, ctx.now], {{ rows: \"any\" }});\n", .{id});
        if (worker) |dispatched| try writer.print("  worker.{s}(ctx.id, {{}});\n", .{dispatched});
        try writer.print("  return \"ok\";\n}}\n\n", .{});
        return first;
    }

    /// The refusals from `first` on, or none.
    fn render(writer: *Writer, name: []const u8, first: ?u32) !void {
        try writer.print("// [render] .{s}\nexport function render_{d}" ++
            "(ctx: RenderContext, page: Page): void {{\n  switch (ctx.status) {{\n" ++
            "    case \"ok\": page.html(\"<p>it is {d}</p>\", {{}}); return;\n", .{
            name, writer.actions_count, writer.actions_count,
        });
        if (first) |refusal| {
            for (0..protocol.operation_statuses_max - 1) |index| {
                const status = try status_of(writer.arena, refusal + @as(u32, @intCast(index)));
                try writer.print("    case \"{s}\": page.html(\"<p>no</p>\", {{}}); return;\n", .{
                    status,
                });
            }
        }
        try writer.print("  }}\n}}\n\n", .{});
    }
};

/// `word` and `index`, made as long as the name may be.
pub fn name_of(arena: std.mem.Allocator, word: []const u8, index: usize, size: u32) ![]const u8 {
    const name = try arena.alloc(u8, size);
    @memset(name, 'x');
    _ = std.fmt.bufPrint(name, "{s}_{d}_", .{ word, index }) catch unreachable;
    return name;
}

pub fn request_name(arena: std.mem.Allocator, index: u32) ![]const u8 {
    return name_of(arena, "request", index, protocol.operation_name_max);
}

pub fn submitted_name(arena: std.mem.Allocator, index: u32) ![]const u8 {
    return name_of(arena, "submitted", index, protocol.operation_name_max);
}

pub fn worker_name(arena: std.mem.Allocator, index: u32) ![]const u8 {
    return name_of(arena, "worker", index, protocol.worker_name_max);
}

/// The refusals, round and round: as many as a project may have beside
/// `ok`. The first of them are as long as a name may be; all of them
/// would be 20 MB of handlers.
pub fn status_of(arena: std.mem.Allocator, count: u32) ![]const u8 {
    const index = count % (protocol.statuses_max - 1);
    const size: u32 = if (index < 64) protocol.operation_name_max else 24;
    return name_of(arena, "refused", index, size);
}

/// The path of request `index`, as its `// match` writes it, or as a
/// client asks for it with `id`: four parameters, 256 bytes as written.
pub fn path_of(arena: std.mem.Allocator, index: u32, id: ?[]const u8) ![]const u8 {
    comptime assert(parse.max_route_params == 4);
    const pattern = try std.fmt.allocPrint(arena, "/{d}/:id/:a/:b/:c/", .{index});
    const last = try arena.alloc(u8, protocol.route_pattern_max - pattern.len);
    @memset(last, 'z');
    if (id) |value| return std.fmt.allocPrint(arena, "/{d}/{s}/a/b/c/{s}", .{ index, value, last });
    return std.fmt.allocPrint(arena, "{s}{s}", .{ pattern, last });
}

/// The requests: a live page and a write by turns, each write
/// dispatching a worker.
fn requests_write(writer: *Writer) !void {
    for (0..requests_count) |request| {
        const index: u32 = @intCast(request);
        const name = try request_name(writer.arena, index);
        const reads = index % 2 == 0;
        try writer.action_begin();
        try writer.print("// [route] .{s}\n// match {s} {s}\n{s}export function route_{d}" ++
            "(req: RouteRequest): RouteResult | null {{\n  return {{ id: req.params.id }};\n" ++
            "}}\n\n", .{
            name,
            if (reads) "GET" else "POST",
            try path_of(writer.arena, index, null),
            if (reads) "// live\n" else "",
            writer.actions_count,
        });
        // The queries the server runs ahead, and in the other half the
        // most there may be. The first's SQL is as long as it may be.
        const ahead = index % 4 < 2;
        const count: u32 = if (ahead) protocol.queries_ahead_max else protocol.queries_max;
        try writer.prefetch(name, "ctx.id", count, if (index == 0) protocol.sql_max else 64);
        if (reads) {
            try writer.print("// [handle] .{s}\nexport function handle_{d}(): string " ++
                "{{ return \"ok\"; }}\n\n", .{ name, writer.actions_count });
            try writer.render(name, null);
        } else {
            const worker = try worker_name(writer.arena, index / 2 % protocol.workers_max);
            const refusals = try writer.handle(name, "ctx.id", worker);
            try writer.render(name, refusals);
        }
    }
    try writer.file_end();
}

/// The workers and the actions they name, and the crons.
fn background_write(writer: *Writer) !void {
    for (0..submitted_count) |index| {
        const name = try submitted_name(writer.arena, @intCast(index));
        try writer.action_begin();
        try writer.prefetch(name, "ctx.id", protocol.queries_max, 64);
        _ = try writer.handle(name, "ctx.id", null);
    }
    try writer.file_end();
    for (0..protocol.workers_max) |index| {
        try writer.action_begin();
        try writer.print("// [worker] .{s}\n// timeout 30s\n// failed .{s}\n" ++
            "export async function run_{d}(ctx: WorkerContext<{{}}>, db: ReadDb) {{\n" ++
            "  const row = await db.query(\"SELECT id FROM items WHERE id = ?1\", [ctx.id]);\n", .{
            try worker_name(writer.arena, @intCast(index)),
            try submitted_name(writer.arena, 0),
            writer.actions_count,
        });
        for (0..protocol.worker_operations_max) |named| {
            const target: u32 = @intCast(1 + (index * 7 + named) % (submitted_count - 1));
            try writer.print("  if (row !== null) action.{s}(ctx.id, {{}});\n", .{
                try submitted_name(writer.arena, target),
            });
        }
        try writer.print("}}\n\n", .{});
    }
    try writer.file_end();
    for (0..protocol.crons_max) |index| {
        const name = try name_of(writer.arena, "cron", index, protocol.operation_name_max);
        try writer.action_begin();
        try writer.print("// [cron] .{s}\n// every 24h\n\n", .{name});
        try writer.prefetch(name, "ctx.now", protocol.queries_ahead_max, 64);
        _ = try writer.handle(name, "ctx.random.id(\"row\")", null);
    }
    try writer.file_end();
}

/// The most files of `assets/`, each in a folder of its own and under
/// the longest name; and the most migrations, which end where the
/// scaffold's schema and one table more are.
fn files_write(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    for (0..files.assets_max) |index| {
        const folder = try std.fmt.allocPrint(arena, "assets/{d}", .{index});
        try project.makePath(folder);
        const path = try std.fmt.allocPrint(arena, "{s}/{s}.txt", .{ folder, "f" ** 190 });
        try project.writeFile(.{ .sub_path = path, .data = folder });
    }
    const table = "CREATE TABLE passing (id TEXT PRIMARY KEY) STRICT;\n";
    comptime assert(migrations.migrations_max % 2 == 0);
    for (2..migrations.migrations_max + 1) |number| {
        const path = try std.fmt.allocPrint(arena, "migrations/{d:0>4}_step.sql", .{number});
        const make = number % 2 == 0;
        try project.writeFile(.{
            .sub_path = path,
            .data = if (make) table else "DROP TABLE passing;\n",
        });
    }
    const schema = try project.readFileAlloc(arena, "schema.sql", 64 * 1024);
    const whole = try std.mem.concat(arena, u8, &.{ schema, "\n", table });
    try project.writeFile(.{ .sub_path = "schema.sql", .data = whole });
}

/// Make a new project the one at every limit: its actions in place of
/// those it has. `compile_compare_samples.zig` builds it two ways.
pub fn project_write(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    try project.deleteTree("src");
    try project.makeDir("src");
    var writer: Writer = .{
        .arena = arena,
        .project = project,
        .text = std.ArrayList(u8).init(arena),
    };
    try requests_write(&writer);
    try background_write(&writer);
    assert(writer.actions_count == protocol.operations_max);
    assert(writer.refusals >= protocol.statuses_max);
    try files_write(arena, project);
}

test "a project at every limit of its size at once builds, starts and answers" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const arena = shell.arena.allocator();
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    try project_write(arena, dir);

    // The server, with the real sidecar: its first route and its last.
    {
        var dev = try ProjectServer.start(shell, project);
        defer dev.stop();

        // A page of its own, not `wait_until_serving`: no action here has
        // the route `/`, which the server then answers by itself, whether
        // the handlers run or not.
        const id = "000000000000000000000000000000d1";
        try dev.wait_until_body(.GET, try path_of(arena, 0, id), "it is 1<");
        const last = try path_of(arena, requests_count - 1, id);
        const written = try dev.request(.POST, last, "{}");
        try written.expect_ok();
        const said = std.fmt.comptimePrint("it is {d}<", .{requests_count});
        try std.testing.expect(std.mem.indexOf(u8, written.body, said) != null);
    }

    // The program `kissly check` compiles, on the same project.
    try dir.makePath("tests");
    try dir.writeFile(.{ .sub_path = "tests/largest.test", .data = try check_test(arena) });
    try shell.pushd(project);
    defer shell.popd();

    const checked = try shell.exec_raw("{cli} check", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n{s}\n", .{ checked.stdout, checked.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, checked.term);
    // Of the thousands of statuses nothing can reach, a screen: twenty, and
    // how many more.
    const unreached = std.mem.count(u8, checked.stdout, "\nnever reached  ");
    try std.testing.expectEqual(@as(usize, 21), unreached);
    try std.testing.expectEqualStrings(
        "1 test passed, 4 steps\n6400 random requests in 32 runs: nothing went wrong\n",
        try project_tests_check.workers_left_out(
            arena,
            try project_tests_check.missed_left_out(
                arena,
                try project_tests_check.units_left_out(
                    checked.stdout,
                    project_tests_check.units_none,
                ),
            ),
        ),
    );
}

/// A read, the last write, the worker it dispatched and what that
/// worker names, and the row.
fn check_test(arena: std.mem.Allocator) ![]const u8 {
    const worker: u32 = (requests_count - 1) / 2 % protocol.workers_max;
    return std.fmt.allocPrint(arena,
        \\test: the largest project answers
        \\
        \\ann GET {s}
        \\    -> {s} ok
        \\ann POST {s} {{}}
        \\    -> {s} ok
        \\{s} $row ends {s} {{}}
        \\    given {{}}
        \\    -> ok
        \\expect SELECT count(*) FROM items WHERE id = $row
        \\    -> 1
        \\
    , .{
        try path_of(arena, 0, "$row"),
        try request_name(arena, 0),
        try path_of(arena, requests_count - 1, "$row"),
        try request_name(arena, requests_count - 1),
        try worker_name(arena, worker),
        try submitted_name(arena, 1 + (worker * 7) % (submitted_count - 1)),
    });
}
