//! Tests of the scan's facts (`compile_facts_scan.zig`): the lists the
//! emitters take come back whole from the facts, for every shape they have
//! and for the repository's own projects. `ci -- scan` holds the generated
//! files that are written of them to the committed ones.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const annotation_binding = @import("annotation_binding.zig");
const annotation_folders = @import("annotation_folders.zig");
const annotation_placement = @import("annotation_placement.zig");
const annotation_rust = @import("annotation_rust.zig");
const annotation_zig_plan = @import("annotation_zig_plan.zig");
const body_checks = @import("annotation_body_checks.zig");
const compile_facts_scan = @import("compile_facts_scan.zig");
const diagnostic = @import("build_diagnostic.zig");
const facts = @import("compile_facts");
const handle_checks = @import("annotation_handle_checks.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const CodeRecord = scanner.CodeRecord;
const OperationStatuses = scanner.OperationStatuses;
const Scan = compile_facts_scan.Scan;

/// A project read as `scan` reads it, up to where its facts are made.
pub const Reading = struct {
    arena: std.mem.Allocator,
    diagnostics: diagnostic.List = .{},
    annotations: std.ArrayList(Annotation),
    files: std.ArrayList(diagnostic.File),
    codes: std.ArrayList(CodeRecord),

    pub fn init(arena: std.mem.Allocator) Reading {
        return .{
            .arena = arena,
            .annotations = std.ArrayList(Annotation).init(arena),
            .files = std.ArrayList(diagnostic.File).init(arena),
            .codes = std.ArrayList(CodeRecord).init(arena),
        };
    }

    pub fn file_add(reading: *Reading, path: []const u8, content: []const u8) !void {
        const errors = try scanner.file_scan(
            reading.arena,
            &reading.diagnostics,
            @intCast(reading.files.items.len),
            content,
            path,
            &reading.annotations,
        );
        try testing.expectEqual(0, errors);
        try reading.files.append(.{ .path = path, .content = content });
        try reading.codes.append(.{ .path = path, .code = content });
    }

    pub fn folder_add(reading: *Reading, path: []const u8) !void {
        var errors: u32 = 0;
        const reader: annotation_folders.Reader = .{
            .allocator = reading.arena,
            .stderr = std.io.getStdErr().writer(),
            .diagnostics = &reading.diagnostics,
            .annotations = &reading.annotations,
            .files = &reading.files,
            .codes = &reading.codes,
            .errors = &errors,
        };
        try reader.actions_read(path);
        try testing.expectEqual(0, errors);
    }

    /// What the scan then holds, of which no check refused a thing.
    pub fn scan(reading: *Reading, zig: annotation_placement.ZigPlacement) !Scan {
        const arena = reading.arena;
        const diagnostics = &reading.diagnostics;
        const annotations = reading.annotations.items;
        const codes = reading.codes.items;
        try annotation_placement.place(arena, diagnostics, zig, annotations, codes);
        const targets = try scanner.operations_check(arena, diagnostics, annotations, codes);
        var statuses = std.ArrayList(OperationStatuses).init(arena);
        for (annotations) |*ann| {
            if (ann.phase == .prefetch) try typescript_plan_set(arena, ann, codes);
            if (ann.phase == .execute) try statuses.append(.{
                .operation = ann.operation,
                .statuses = try statuses_of(arena, diagnostics, ann, codes),
            });
        }
        try annotation_zig_plan.plans_set(arena, annotations, codes);
        try annotation_rust.plans_set(arena, annotations, codes);
        try diagnostic.expect_errors(reading.files.items, diagnostics, &.{});
        return compile_facts_scan.scan_make(arena, &.{
            .annotations = annotations,
            .codes = codes,
            .files = reading.files.items,
            .targets = targets,
            .statuses = statuses.items,
            .registry = &.{ .{ .name = "root", .value = 0 }, .{ .name = "later", .value = 7 } },
            .options = .{
                .body_max = 4096,
                .zig = if (zig == .server) .server else .process,
                .development = false,
            },
        });
    }
};

fn statuses_of(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    ann: *const Annotation,
    codes: []const CodeRecord,
) ![]const []const u8 {
    const code = codes[ann.file_index].code;
    if (ann.binding == .skipped) return &.{"ok"};
    const function = ann.binding.function;
    const adapter = scanner.find_adapter(ann.file).?;
    var read: scanner.StatusSet = undefined;
    if (adapter.runtime == .sidecar) {
        var handle = try handle_checks.handle_read(arena, code, function, "//");
        defer handle.deinit();

        read = handle_checks.handle_statuses(diagnostics, ann.*, code, &handle);
    } else {
        const body = function.body.text(code);
        read = scanner.extract_statuses_from_handle(body, adapter.handle_patterns);
        try annotation_placement.statuses_chosen(arena, code, ann, &read);
    }
    return read.owned(arena);
}

/// The plan of a TypeScript prefetch, its parameters taken from the request
/// as it is: following its route is `scan`'s, and no matter here.
fn typescript_plan_set(
    arena: std.mem.Allocator,
    ann: *Annotation,
    codes: []const CodeRecord,
) !void {
    if (diagnostic.Language.of_path(ann.file) != .typescript) return;
    const code = codes[ann.file_index].code;
    const reading = annotation_binding.prefetch_reading(ann.binding.function, code);
    var refused: body_checks.PrefetchRefused = .{};
    const declared = try body_checks.prefetch_declared(
        reading.header,
        reading.body,
        "//",
        &refused,
    );
    ann.prefetch_keys = try arena.dupe(body_checks.PrefetchKey, declared.keys[0..declared.count]);
    const plan = try scanner.prefetch_plan(
        arena,
        reading.body,
        reading.literal,
        "//",
        ann.param_hints,
        ann.param_hint_count,
    );
    switch (plan) {
        .two_trips => |why| ann.two_trips = why,
        .one_trip => |queries| {
            const trace: scanner.RouteTrace = .request_shaped;
            ann.prefetch_queries = (try body_checks.prefetch_queries_named(
                arena,
                queries,
                ann.prefetch_keys,
            )).?;
            ann.prefetch_server_queries = scanner.server_queries(arena, queries, &trace).?;
        },
    }
}

/// Every list of `scan` is what comes back of it, field by field, and its
/// facts are again the same.
fn expect_whole(arena: std.mem.Allocator, scan: *const Scan) !void {
    var refused: []const u8 = "";
    const returned = try compile_facts_scan.round(arena, scan, &refused);
    const given = try arena.dupe(Annotation, scan.annotations);
    for (given) |*ann| {
        // The `;` after a function, which no fact keeps.
        if (ann.binding != .function) continue;
        const function = &ann.binding.function;
        assert(function.declaration.end - function.body.end <= 1);
        function.declaration.end = function.body.end;
    }
    try testing.expectEqual(given.len, returned.annotations.len);
    for (given, returned.annotations) |ann, back| try testing.expectEqualDeep(ann, back);
    try testing.expectEqualDeep(scan.reads, returned.reads);
    try testing.expectEqualDeep(scan.targets, returned.targets);
    try testing.expectEqualDeep(scan.statuses, returned.statuses);
    try testing.expectEqualDeep(scan.registry, returned.registry);
    try testing.expectEqualDeep(scan.options, returned.options);
}

test "compile facts: the repository's projects come back from their facts whole" {
    for ([_]struct { []const u8, annotation_placement.ZigPlacement, u32 }{
        .{ "examples/first-app-zig/src", .process, 10 },
        .{ "examples/ecommerce-zig/handlers", .server, 50 },
        .{ "examples/ecommerce-ts/src", .server, 100 },
    }) |project| {
        const path, const zig, const annotations_min = project;
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        var reading = Reading.init(arena_state.allocator());
        try reading.folder_add(path);
        const scan = try reading.scan(zig);
        // Not a folder that was moved and is empty now.
        try testing.expect(scan.annotations.len >= annotations_min);
        try expect_whole(arena_state.allocator(), &scan);
    }
}

const orders_ts =
    \\// [route] .get_order
    \\// match GET /orders/:id
    \\// query page
    \\// query size
    \\// live
    \\export const route = (req) => ({ id: req.params.id, data: {} });
    \\
    \\// [prefetch] .get_order
    \\export function prefetch(ctx, db) {
    \\  return {
    \\    items: db.queryAll("SELECT name FROM items WHERE order_id = ?1", [ctx.id]),
    \\    order: db.query("SELECT id FROM orders WHERE id = ?1", [ctx.id]),
    \\  };
    \\}
    \\
    \\// [handle] .get_order
    \\export function handle(ctx, db) { return "ok"; }
    \\
    \\// [render] .get_order
    \\export function render(ctx, page) { page.html("x"); }
    \\
    \\// [route] .pay
    \\// match POST /orders/:id/pay
    \\export function route_pay(req) { return { id: req.params.id, data: {} }; }
    \\
    \\// [prefetch] .pay
    \\export function prefetch_pay(ctx, db) { return {}; };
    \\
    \\// [handle] .pay
    \\export function handle_pay(ctx, db) {
    \\  if (ctx.data.late) return "late";
    \\  db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  return "ok";
    \\}
    \\
    \\// [render] .pay
    \\export function render_pay(ctx, page) { page.html("x"); }
    \\
;

const workers_ts =
    \\// [worker] .charge
    \\// timeout 30s
    \\// failed .unpaid
    \\export async function charge(ctx, db) {
    \\  if (ctx.data.paid) return action.paid(ctx.id, {});
    \\  return action.paid_twice(ctx.id, {});
    \\}
    \\
    \\// [prefetch] .unpaid
    \\export function prefetch_unpaid(ctx, db) { return {}; }
    \\// [handle] .unpaid
    \\export function handle_unpaid(ctx, db) { return "ok"; }
    \\// [prefetch] .paid
    \\export function prefetch_paid(ctx, db) { return {}; }
    \\// [handle] .paid
    \\export function handle_paid(ctx, db) { return "ok"; }
    \\// [prefetch] .paid_twice
    \\export function prefetch_paid_twice(ctx, db) { return {}; }
    \\// [handle] .paid_twice
    \\export function handle_paid_twice(ctx, db) { return "ok"; }
    \\
    \\// [cron] .sweep
    \\// every 5m
    \\// [prefetch] .sweep
    \\export function prefetch_sweep(ctx, db) { return {}; }
    \\// [handle] .sweep
    \\export function handle_sweep(ctx, db) { return "ok"; }
    \\
;

test "compile facts: every shape an emitter reads comes back" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var reading = Reading.init(arena);
    // The facts' files are in order of their paths, and the scan's are not.
    try reading.file_add("src/workers.ts", workers_ts);
    try reading.file_add("src/orders.ts", orders_ts);
    try reading.file_add("plugins/empty.ts", "export const nothing = 1;\n");
    var scan = try reading.scan(.server);
    try testing.expectEqual(3, scan.targets.len);
    try expect_whole(arena, &scan);

    // What those projects have none of, given to the prefetch of an order.
    const annotations = try arena.dupe(Annotation, scan.annotations);
    scan.annotations = annotations;
    const prefetch = for (annotations) |*ann| {
        if (ann.phase == .prefetch and std.mem.eql(u8, ann.operation, "get_order")) break ann;
    } else unreachable;
    prefetch.param_hints[0] = .{ .source = .json_array, .field = "lines", .subfield = "sku" };
    prefetch.param_hint_count = 1;
    const queries = try arena.dupe(scanner.PrefetchQuery, prefetch.prefetch_queries);
    try testing.expectEqual(2, queries.len);
    queries[0].params = &.{
        .{ .source = .id, .field = "", .int_val = 0 },
        .{ .source = .body_field, .field = "q", .int_val = 0 },
        .{ .source = .literal_int, .field = "", .int_val = std.math.minInt(i64) },
        .{ .source = .body_json_array, .field = "lines", .subfield = "sku", .int_val = 0 },
        .{ .source = .now, .field = "", .int_val = 0 },
        .{ .source = .visitor, .field = "", .int_val = 0 },
        .{ .source = .user, .field = "", .int_val = 0 },
    };
    queries[1].params = queries[0].params[0..6];
    prefetch.prefetch_queries = queries;
    prefetch.prefetch_server_queries = &.{ &.{
        .path_id,
        .{ .path_param = "name" },
        .{ .literal_int = std.math.minInt(i64) },
        .{ .body_json_array = .{ .field = "lines", .subfield = "sku" } },
        .now,
        .visitor,
        .user,
    }, &.{
        .no_id,
        .{ .body_field = .{ .field = "q", .absent = .null_value } },
        .{ .body_field = .{ .field = "q", .absent = .empty } },
        .{ .query_param = .{ .name = "page", .absent = .fallback, .fallback = "1\n\"" } },
        .{ .query_param = .{ .name = "page", .absent = .fallback_or_empty, .fallback = "é" } },
        .{ .query_param = .{ .name = "page", .absent = .null_value, .fallback = "" } },
    } };
    try expect_whole(arena, &scan);

    // And each reason for two trips.
    prefetch.prefetch_queries = &.{};
    prefetch.prefetch_server_queries = &.{};
    for (std.enums.values(scanner.TwoTrips)) |why| {
        prefetch.two_trips = why;
        try expect_whole(arena, &scan);
    }
}

const split_route = "// [route] .get_order\n// match GET /orders/:id\n" ++
    "export const route = (req) => ({ id: req.params.id, data: {} });\n";
const split_rest =
    \\// [prefetch] .get_order
    \\export function prefetch(ctx, db) {
    \\  return { order: db.query("SELECT id FROM orders WHERE id = ?1", [ctx.id]) };
    \\}
    \\// [handle] .get_order
    \\export function handle(ctx, db) { return "ok"; }
    \\// [render] .get_order
    \\export function render(ctx, page) { page.html("x"); }
    \\
;

test "compile facts: a file's own facts do not follow another file" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var reading = Reading.init(arena);
    try reading.file_add("src/rest.ts", split_rest);
    try reading.file_add("src/route.ts", split_route);
    var scan = try reading.scan(.server);
    try expect_whole(arena, &scan);
    const before = try compile_facts_scan.project_of_scan(arena, &scan);

    // The route's file changed, and its id is no longer one the server can
    // follow: what `scan` then says of the prefetch in the other file.
    const annotations = try arena.dupe(Annotation, scan.annotations);
    const prefetch = for (annotations) |*ann| {
        if (ann.phase == .prefetch) break ann;
    } else unreachable;
    try testing.expectEqual(1, prefetch.prefetch_queries.len);
    prefetch.prefetch_queries = &.{};
    prefetch.prefetch_server_queries = &.{};
    prefetch.two_trips = .route;
    scan.annotations = annotations;
    try expect_whole(arena, &scan);
    const after = try compile_facts_scan.project_of_scan(arena, &scan);

    var own = before.files[0];
    var own_after = after.files[0];
    try testing.expectEqualStrings("src/rest.ts", own.path);
    try testing.expect(own.hash() != own_after.hash());
    own.facts = facts.facts_own(own.facts);
    own_after.facts = facts.facts_own(own_after.facts);
    try testing.expectEqual(own.hash(), own_after.hash());
}

test "compile facts: a text the stored form cannot hold is refused, with its file" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var reading = Reading.init(arena);
    try reading.file_add("src/rest.ts", split_rest);
    try reading.file_add("src/route.ts", split_route);
    var scan = try reading.scan(.server);
    const annotations = try arena.dupe(Annotation, scan.annotations);
    for (annotations) |*ann| {
        if (ann.phase == .translate) ann.route_match.?.pattern = "/\xff";
    }
    scan.annotations = annotations;
    var refused: []const u8 = "";
    const round = compile_facts_scan.round(arena, &scan, &refused);
    try testing.expectError(error.TextNotUtf8, round);
    try testing.expectEqualStrings("src/route.ts", refused);
}
