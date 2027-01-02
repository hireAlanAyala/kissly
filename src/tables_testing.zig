//! A project's tables that a test can change, for the tests and the fuzzer
//! of `dte/tables_check.zig`.
//!
//! A copy of the compiled-in project's, the shop's. The shop has Zig
//! handlers and leaves most kinds of table empty, so the copy is given what
//! it lacks: two workers, a cron, a live operation that is a page of the
//! engine, files, and packs. The operations taken for them are named in
//! `Copy`. What is made keeps every rule; a test then breaks one.

const std = @import("std");
const assert = std.debug.assert;

const files = @import("dte/files.zig");
const project = @import("dte/project.zig");
const tables_file = @import("dte/tables.zig");

const Operation = tables_file.Operation;
const Status = tables_file.Status;
const Tables = tables_file.Tables;

/// Where the files of the copy are in its table, in its order.
pub const file_first = 0;
pub const file_second = 1;
pub const file_engine = 2;

pub const Copy = struct {
    arena: std.mem.Allocator,
    /// What is checked. Each list below is the memory of the one of its name
    /// here, and can be written.
    tables: Tables,
    operations: []tables_file.OperationSaid,
    status_names: [][]const u8,
    routes: []tables_file.Route,
    prefetch_specs: []?project.PrefetchSpec,
    prefetch_keys: [][]const []const u8,
    operation_statuses: [][]const Status,
    live_operations: []bool,
    worker_timeouts_ms: []?u32,
    worker_failures: []?Operation,
    worker_operations: [][]const Operation,
    cron_intervals_ms: []?u32,
    engine_pages: []bool,
    files: []files.File,

    /// A worker that names `named`, and one that names `named_first` and it.
    worker: Operation,
    worker_second: Operation,
    named_first: Operation,
    named: Operation,
    /// The failure operation of both.
    failure: Operation,
    /// Its one query is run by the server, with the operation's time.
    cron: Operation,
    /// A sidecar's, live, and a page of the engine. Its one query is run by
    /// the server.
    page: Operation,
    /// The place of its route.
    page_route: usize,
    /// A page with a Zig handler and a GET's route.
    native: Operation,

    /// `source` is the shop's. Everything is in `arena`.
    pub fn init(arena: std.mem.Allocator, source: *const Tables) !Copy {
        const asset_files = try files_make(arena);
        var copy: Copy = .{
            .arena = arena,
            .tables = source.*,
            .operations = try arena.dupe(tables_file.OperationSaid, source.operations),
            .status_names = try arena.dupe([]const u8, source.status_names),
            .routes = try arena.dupe(tables_file.Route, source.routes),
            .prefetch_specs = try arena.dupe(?project.PrefetchSpec, source.prefetch_specs),
            .prefetch_keys = try arena.dupe([]const []const u8, source.prefetch_keys),
            .operation_statuses = try arena.dupe([]const Status, source.operation_statuses),
            .live_operations = try arena.dupe(bool, source.live_operations),
            .worker_timeouts_ms = try arena.dupe(?u32, source.worker_timeouts_ms),
            .worker_failures = try arena.dupe(?Operation, source.worker_failures),
            .worker_operations = try arena.dupe([]const Operation, source.worker_operations),
            .cron_intervals_ms = try arena.dupe(?u32, source.cron_intervals_ms),
            .engine_pages = try arena.dupe(bool, source.engine_pages),
            .files = asset_files,
            .worker = find(source, "charge_payment"),
            .worker_second = find(source, "process_image"),
            .named_first = find(source, "search_products"),
            .named = find(source, "send_order_email"),
            .failure = find(source, "create_item"),
            .cron = find(source, "list_items"),
            .page = find(source, "get_order"),
            .page_route = undefined,
            .native = find(source, "get_product"),
        };
        copy.page_route = for (copy.routes, 0..) |*route, index| {
            if (route.operation == copy.page) break index;
        } else unreachable;
        try copy.dress();
        copy.lists_set();
        return copy;
    }

    /// Give the copy what the shop lacks.
    fn dress(copy: *Copy) !void {
        for ([_]Operation{ copy.worker, copy.worker_second }) |worker| {
            copy.said(worker).worker = true;
            copy.worker_timeouts_ms[@intFromEnum(worker)] = 30_000;
            copy.worker_failures[@intFromEnum(worker)] = copy.failure;
        }
        assert(@intFromEnum(copy.named_first) < @intFromEnum(copy.named));
        copy.worker_operations[@intFromEnum(copy.worker)] =
            try copy.arena.dupe(Operation, &.{copy.named});
        copy.worker_operations[@intFromEnum(copy.worker_second)] =
            try copy.arena.dupe(Operation, &.{ copy.named_first, copy.named });

        copy.cron_intervals_ms[@intFromEnum(copy.cron)] = 60_000;
        try copy.query_set(copy.cron, .now);

        copy.said(copy.page).native = false;
        copy.live_operations[@intFromEnum(copy.page)] = true;
        copy.engine_pages[@intFromEnum(copy.page)] = true;
        try copy.query_set(copy.page, .id);
        copy.tables.engine_build = copy.files[file_engine].digest;
        copy.tables.uses_pack = true;
        copy.tables.uses_pack_delete = true;
    }

    /// The tables' lists are the copy's again, whole.
    fn lists_set(copy: *Copy) void {
        copy.tables.operations = copy.operations;
        copy.tables.status_names = copy.status_names;
        copy.tables.routes = copy.routes;
        copy.tables.prefetch_specs = copy.prefetch_specs;
        copy.tables.prefetch_keys = copy.prefetch_keys;
        copy.tables.operation_statuses = copy.operation_statuses;
        copy.tables.live_operations = copy.live_operations;
        copy.tables.worker_timeouts_ms = copy.worker_timeouts_ms;
        copy.tables.worker_failures = copy.worker_failures;
        copy.tables.worker_operations = copy.worker_operations;
        copy.tables.cron_intervals_ms = copy.cron_intervals_ms;
        copy.tables.engine_pages = copy.engine_pages;
        copy.tables.files = copy.files;
    }

    pub fn said(copy: *Copy, operation: Operation) *tables_file.OperationSaid {
        return &copy.operations[@intFromEnum(operation)];
    }

    /// The server runs one query for `operation`, whose one parameter is
    /// from `source`.
    pub fn query_set(copy: *Copy, operation: Operation, source: project.ParamSource) !void {
        const parameters = try copy.arena.dupe(project.ParamSpec, &.{
            .{ .source = source, .field = "", .int_val = 0 },
        });
        const query: project.QuerySpec = .{
            .sql = "SELECT ?1",
            .mode = .query,
            .params = parameters,
            .key = "rows",
        };
        try copy.queries_set(operation, &.{query});
        copy.prefetch_keys[@intFromEnum(operation)] =
            try copy.arena.dupe([]const u8, &.{query.key});
    }

    pub fn queries_set(
        copy: *Copy,
        operation: Operation,
        queries: []const project.QuerySpec,
    ) !void {
        copy.prefetch_specs[@intFromEnum(operation)] = .{
            .queries = try copy.arena.dupe(project.QuerySpec, queries),
        };
    }

    /// An entry for each number up to `count`, the new ones for numbers no
    /// operation has: then only what a test adds is new.
    pub fn grow(copy: *Copy, count: usize) !void {
        assert(count > copy.operations.len);
        copy.operations = try copy.longer(copy.operations, count, .{
            .exists = false,
            .native = false,
            .mutation = false,
            .worker = false,
            .name = "",
        });
        copy.prefetch_specs = try copy.longer(copy.prefetch_specs, count, null);
        copy.prefetch_keys = try copy.longer(copy.prefetch_keys, count, &.{});
        copy.operation_statuses = try copy.longer(copy.operation_statuses, count, &.{});
        copy.live_operations = try copy.longer(copy.live_operations, count, false);
        copy.worker_timeouts_ms = try copy.longer(copy.worker_timeouts_ms, count, null);
        copy.worker_failures = try copy.longer(copy.worker_failures, count, null);
        copy.worker_operations = try copy.longer(copy.worker_operations, count, &.{});
        copy.cron_intervals_ms = try copy.longer(copy.cron_intervals_ms, count, null);
        copy.engine_pages = try copy.longer(copy.engine_pages, count, false);
        copy.lists_set();
    }

    fn longer(
        copy: *Copy,
        list: anytype,
        count: usize,
        entry: std.meta.Elem(@TypeOf(list)),
    ) !@TypeOf(list) {
        const made = try copy.arena.alloc(std.meta.Elem(@TypeOf(list)), count);
        for (made, 0..) |*target, index| target.* = if (index < list.len) list[index] else entry;
        return made;
    }

    /// `grow` so that `count` operations are new, and give each its name.
    /// The first new number. The registry's checksum is no longer theirs.
    pub fn operations_add(copy: *Copy, count: usize) !usize {
        const first = copy.operations.len;
        try copy.grow(first + count);
        for (copy.operations[first..], first..) |*operation, value| {
            operation.exists = true;
            operation.mutation = true;
            operation.name = try std.fmt.allocPrint(copy.arena, "added_{d}", .{value});
        }
        return first;
    }
};

fn find(source: *const Tables, name: []const u8) Operation {
    for (source.operations, 0..) |*operation, value| {
        if (std.mem.eql(u8, operation.name, name)) return @enumFromInt(value);
    }
    unreachable;
}

fn files_make(arena: std.mem.Allocator) ![]files.File {
    const made = try arena.alloc(files.File, 3);
    made[file_first] = try file_make(arena, "app.js", "let a = 1;\n");
    made[file_second] = try file_make(arena, "app.css", "body {}\n");
    const engine = "void 0;\n";
    const digest = files.digest_of(engine);
    made[file_engine] = .{
        .path = try arena.dupe(u8, &files.engine_path(digest)),
        .content_type = files.engine_content_type,
        .digest = digest,
        .bytes = engine,
    };
    // By address: the two of `assets/` are in the order of their digests.
    if (!std.mem.lessThan(u8, made[file_first].path, made[file_second].path)) {
        std.mem.swap(files.File, &made[file_first], &made[file_second]);
    }
    return made;
}

/// A file of `assets/`, at its address.
pub fn file_make(arena: std.mem.Allocator, name: []const u8, bytes: []const u8) !files.File {
    const digest = files.digest_of(bytes);
    const buffer = try arena.create([files.path_size_max]u8);
    const dot = std.mem.lastIndexOfScalar(u8, name, '.').?;
    return .{
        .path = files.asset_path(buffer, name, digest),
        .content_type = files.content_type_of(name[dot + 1 ..]).?,
        .digest = digest,
        .bytes = bytes,
    };
}
