//! Project tests: a project of Zig of 40 actions, with one action at the
//! limits of an action, is built, started and asked.
//!
//! Zig has a test of its size of its own because the compiler goes over its
//! actions as well: what the adapter works out of them (`packages/zig/src/`)
//! has an allowance each (`branches.zig`), and one that is missing stops a
//! project in the compiler, with an error from inside the adapter. 40 is
//! past what the compiler allows when nothing is said: 35 ordinary actions
//! built and 36 did not. The names and the paths are as long as they may be,
//! the first request reads 32 columns in each of 16 queries, and the first
//! write returns 64 statuses.
//!
//! Not covered, as it takes minutes: an allowance that is missed only by
//! more actions. One was, by 1,000 and not by 100 (the walk in
//! `AdapterType` that looks at every action's shape). A project of 1,000
//! ordinary actions was built by hand when each walk was given its
//! allowance, and one of Zig at every limit of `project_tests_size.zig` was
//! built, started and asked: a new walk of the project's actions is to be
//! tried so again.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const size = @import("project_tests_size.zig");
const protocol = @import("dte/protocol.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const requests_count = 24;
/// The actions with no route that workers name; the first of them is
/// every worker's failure action.
const submitted_count = 8;
const workers_count = 4;
const crons_count = 4;
const actions_count = requests_count + submitted_count + workers_count + crons_count;

comptime {
    assert(actions_count == 40);
    assert(actions_count <= protocol.operations_max);
    // Reads and writes by turns, so both ends of the table are asked.
    assert(requests_count % 2 == 0);
}

/// The project as it is written: a file for each action.
const Writer = struct {
    arena: std.mem.Allocator,
    project: std.fs.Dir,
    text: std.ArrayList(u8),
    actions_count: u32 = 0,
    refusals: u32 = 0,

    /// How many refusals the next action that writes has: the first as
    /// many as one may, the others one.
    fn refusals_next(writer: *const Writer) u32 {
        if (writer.refusals > 0) return 1;
        return protocol.operation_statuses_max - 1;
    }

    fn action_end(writer: *Writer) !void {
        assert(writer.text.items.len > 0);
        const path = try std.fmt.allocPrint(
            writer.arena,
            "src/action_{d}.zig",
            .{writer.actions_count},
        );
        try writer.project.writeFile(.{ .sub_path = path, .data = writer.text.items });
        writer.text.clearRetainingCapacity();
        writer.actions_count += 1;
    }

    fn print(writer: *Writer, comptime format: []const u8, args: anytype) !void {
        try writer.text.writer().print(format, args);
    }

    const Reads = struct { count: u32, param: []const u8 = "ctx.id", at_limits: bool = false };

    /// The types of an action: as many statuses as one may have when it
    /// refuses, and `data`'s fields.
    fn types(writer: *Writer, reads: Reads, refuses: bool, data: []const u8) !void {
        assert(reads.count <= protocol.queries_max);
        try writer.print("const t = @import(\"kissly\");\n\npub const Status = enum {{ ok", .{});
        if (refuses) for (0..writer.refusals_next()) |index| {
            const refusal = writer.refusals + @as(u32, @intCast(index));
            try writer.print(", {s}", .{try size.status_of(writer.arena, refusal)});
        };
        try writer.print(" }};\nconst Row = struct {{ ", .{});
        if (reads.at_limits) {
            for (0..protocol.columns_max) |index| try writer.print("c{d}: i64, ", .{index});
        } else {
            try writer.print("id: u128, name: []const u8 ", .{});
        }
        try writer.print("}};\npub const Prefetch = struct {{\n", .{});
        for (0..reads.count) |query| try writer.print("    {s}: []const Row,\n", .{
            try read_name(writer.arena, query),
        });
        try writer.print("}};\npub const Data = struct {{ {s} }};\n" ++
            "pub const Request = t.RequestContext(Data);\n" ++
            "pub const Context = t.HandlerContext(Prefetch, Data, Status);\n\n", .{data});
    }

    fn prefetch(writer: *Writer, name: []const u8, reads: Reads) !void {
        const sql = if (reads.at_limits)
            try columns_sql(writer.arena)
        else
            "SELECT id, name FROM items WHERE created_at < 0 OR id=?1 LIMIT 5";
        try writer.print("// [prefetch] .{s}\n" ++
            "pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {{\n" ++
            "    return .{{\n", .{name});
        for (0..reads.count) |query| {
            // SQL as long as it may be once: of every read it is more than
            // a file of a project may hold.
            const pad = if (reads.at_limits and query == 0) protocol.sql_max - sql.len else 0;
            const spaces = try writer.arena.alloc(u8, pad);
            @memset(spaces, ' ');
            try writer.print("        .{s} = storage.query_all(Row, 5, \"{s}{s}\", .{{{s}}}),\n", .{
                try read_name(writer.arena, query), sql, spaces, reads.param,
            });
        }
        try writer.print("    }};\n}}\n\n", .{});
    }

    /// A handle that writes, and returns every status its type has: `ok`,
    /// which it answers, and the refusals.
    fn handle(writer: *Writer, name: []const u8, id: []const u8, worker: ?[]const u8) !void {
        try writer.print("// [handle] .{s}\n" ++
            "pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {{\n", .{name});
        for (0..writer.refusals_next()) |index| {
            try writer.print("    if (ctx.now == {d}) return .{{ .status = .{s} }};\n", .{
                index, try size.status_of(writer.arena, writer.refusals),
            });
            writer.refusals += 1;
        }
        try writer.print("    db.execute(\"INSERT OR IGNORE INTO items (id, name, created_at) " ++
            "VALUES (?1, 'n', ?2)\", .{{ {s}, ctx.now }}, .{{ .rows = .any }});\n", .{id});
        if (worker) |dispatched| {
            try writer.print("    t.worker.{s}(ctx.id, .{{}});\n", .{dispatched});
        }
        try writer.print("    return .{{ .status = .ok }};\n}}\n\n", .{});
    }

    /// Of the refusals given since `first`.
    fn render(writer: *Writer, name: []const u8, first: u32) !void {
        try writer.print("// [render] .{s}\npub fn render(ctx: Context, page: *t.Page) void {{\n" ++
            "    switch (ctx.status) {{\n" ++
            "        .ok => page.html(\"<p>it is {d}</p>\", .{{}}),\n", .{
            name, writer.actions_count,
        });
        for (first..writer.refusals) |refusal| {
            try writer.print("        .{s} => page.html(\"<p>no</p>\", .{{}}),\n", .{
                try size.status_of(writer.arena, @intCast(refusal)),
            });
        }
        try writer.print("    }}\n}}\n", .{});
    }
};

fn read_name(arena: std.mem.Allocator, query: usize) ![]const u8 {
    return size.name_of(arena, "rows", query, protocol.prefetch_key_max);
}

fn columns_sql(arena: std.mem.Allocator) ![]const u8 {
    var sql = std.ArrayList(u8).init(arena);
    try sql.appendSlice("SELECT ");
    for (0..protocol.columns_max) |index| {
        try sql.writer().print("{s}c{d}", .{ if (index == 0) "" else ", ", index });
    }
    try sql.appendSlice(" FROM wide WHERE id = ?1 LIMIT 5");
    return sql.items;
}

/// The requests: a live page and a write by turns, each write dispatching
/// a worker.
fn requests_write(writer: *Writer) !void {
    for (0..requests_count) |request| {
        const index: u32 = @intCast(request);
        const name = try size.request_name(writer.arena, index);
        const live = index % 2 == 0;
        const reads: Writer.Reads = .{
            .count = if (index == 0) protocol.queries_max else protocol.queries_ahead_max,
            .at_limits = index == 0,
        };
        try writer.types(reads, !live, "");
        try writer.print("// [route] .{s}\n// match {s} {s}\n{s}" ++
            "pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {{\n" ++
            "    return t.Message.init(.{s}, params.get(\"id\"), Data{{}});\n}}\n\n", .{
            name,
            if (live) "GET" else "POST",
            try size.path_of(writer.arena, index, null),
            if (live) "// live\n" else "",
            name,
        });
        try writer.prefetch(name, reads);
        if (live) {
            try writer.print("// [handle] .{s}\n" ++
                "pub fn handle(_: Context, _: *t.Db) t.HandleResult {{\n" ++
                "    return .{{ .status = .ok }};\n}}\n\n", .{name});
            try writer.render(name, writer.refusals);
        } else {
            const refusals = writer.refusals;
            const worker = try size.worker_name(writer.arena, index / 2 % workers_count);
            try writer.handle(name, "ctx.id", worker);
            try writer.render(name, refusals);
        }
        try writer.action_end();
    }
}

/// The workers and the actions they name, and the crons.
fn background_write(writer: *Writer) !void {
    for (0..submitted_count) |index| {
        const name = try size.submitted_name(writer.arena, @intCast(index));
        const reads: Writer.Reads = .{ .count = 1 };
        // The first is every worker's failure action, and is given what
        // the server says of the run.
        try writer.types(reads, true, if (index == 0)
            "worker: []const u8, ended: []const u8, reason: []const u8, data: struct {}"
        else
            "");
        try writer.prefetch(name, reads);
        try writer.handle(name, "ctx.id", null);
        try writer.action_end();
    }
    for (0..workers_count) |index| {
        try writer.print("const t = @import(\"kissly\");\n\n" ++
            "const Row = struct {{ id: u128 }};\n" ++
            "const Work = struct {{}};\n\n// [worker] .{s}\n// timeout 30s\n// failed .{s}\n" ++
            "pub fn run(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {{\n" ++
            "    const row = db.query(Row, \"SELECT id FROM items WHERE id = ?1\", " ++
            ".{{ctx.id}});\n", .{
            try size.worker_name(writer.arena, @intCast(index)),
            try size.submitted_name(writer.arena, 0),
        });
        for (1..submitted_count) |target| {
            try writer.print("    if (row != null) return t.action.{s}(ctx.id, .{{}});\n", .{
                try size.submitted_name(writer.arena, @intCast(target)),
            });
        }
        try writer.print("}}\n", .{});
        try writer.action_end();
    }
    for (0..crons_count) |index| {
        const name = try size.name_of(writer.arena, "cron", index, protocol.operation_name_max);
        const reads: Writer.Reads = .{ .count = protocol.queries_ahead_max, .param = "ctx.now" };
        try writer.types(reads, true, "");
        try writer.print("// [cron] .{s}\n// every 24h\n\n", .{name});
        try writer.prefetch(name, reads);
        try writer.handle(name, "ctx.random.id(\"row\")", null);
        try writer.action_end();
    }
}

/// The tables, as the first migration makes them.
fn schema_write(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    var schema = std.ArrayList(u8).init(arena);
    try schema.appendSlice("CREATE TABLE items (\n  id TEXT PRIMARY KEY,\n" ++
        "  name TEXT NOT NULL,\n  created_at INTEGER NOT NULL\n) STRICT;\n" ++
        "CREATE TABLE wide (\n  id TEXT PRIMARY KEY");
    for (0..protocol.columns_max) |index| {
        try schema.writer().print(",\n  c{d} INTEGER NOT NULL", .{index});
    }
    try schema.appendSlice("\n) STRICT;\n");
    try project.makePath("migrations");
    try project.writeFile(.{ .sub_path = "schema.sql", .data = schema.items });
    try project.writeFile(.{ .sub_path = "migrations/0001_initial.sql", .data = schema.items });
}

/// The project in an empty folder, but for its `.framework`.
/// `compile_compare_samples.zig` builds it two ways.
pub fn project_write(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    try project.makeDir("src");
    var writer: Writer = .{
        .arena = arena,
        .project = project,
        .text = std.ArrayList(u8).init(arena),
    };
    try requests_write(&writer);
    try background_write(&writer);
    assert(writer.actions_count == actions_count);
    try schema_write(arena, project);
}

test "zig project: one of 40 actions builds, starts and answers, its first at an action's limits" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = shell.arena.allocator();
    const project = try tmp.dir.realpathAlloc(arena, ".");
    try tmp.dir.writeFile(.{ .sub_path = ".framework", .data = "version = 0.1.0\n" });
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    try project_write(arena, tmp.dir);

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    // The first route and the last. A page of its own is waited for: no
    // action here has the route `/`.
    const id = "000000000000000000000000000000d1";
    try dev.wait_until_body(.GET, try size.path_of(arena, 0, id), "it is 0<");
    const last = try size.path_of(arena, requests_count - 1, id);
    const written = try dev.request(.POST, last, "{}");
    try written.expect_ok();
    const said = std.fmt.comptimePrint("it is {d}<", .{requests_count - 1});
    try std.testing.expect(std.mem.indexOf(u8, written.body, said) != null);
}
