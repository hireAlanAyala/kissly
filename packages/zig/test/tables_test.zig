//! The tables the adapter shares with the server, held to the vectors
//! every adapter is held to: the protocol's numbers, a row set's bytes,
//! the registry's checksum, and which route a request is for. The adapter
//! has no copy of its own of most of these. It calls the server's code
//! (`src/adapter_protocol.zig`), and it is that code, as the adapter calls
//! it, that is held here.

const std = @import("std");
const testing = std.testing;
const protocol = @import("protocol");
const adapter = @import("adapter");
const t = @import("kissly");

const vectors = @import("vectors_test.zig");

const wire = protocol.wire;

/// Each number of `constants`, as the adapter has it. What it has no use
/// for yet (workers', packed files') is the number it will use.
const constants = .{
    .{ "frame_max", wire.frame_max },
    .{ "columns_max", wire.columns_max },
    .{ "column_name_max", wire.column_name_max },
    .{ "cell_value_max", wire.cell_value_max },
    .{ "sql_max", wire.sql_max },
    .{ "writes_max", wire.writes_max },
    .{ "protocol_version", wire.protocol_version },
    .{ "ready_frame_size", wire.ready_frame_size },
    .{ "dispatches_per_handle_max", wire.dispatches_per_handle_max },
    .{ "submitted_dispatches_max", wire.submitted_dispatches_max },
    .{ "worker_name_max", wire.worker_name_max },
    .{ "worker_args_max", wire.worker_args_max },
    .{ "worker_result_max", wire.worker_result_max },
    .{ "worker_queries_max", wire.worker_queries_max },
    .{ "failure_text_max", wire.failure_text_max },
    .{ "failure_place_max", wire.failure_place_max },
    .{ "query_failure_text_max", wire.query_failure_text_max },
    .{ "declined_id_max", wire.declined_id_max },
    .{ "queries_max", wire.queries_max },
    .{ "declarations_max", wire.declarations_max },
    .{ "body_max_default", protocol.http.body_max },
    .{ "page_max", t.page_max },
    .{ "operation_context_size", wire.operation_context_size },
    .{ "worker_processes_max", wire.worker_processes_max },
    .{ "worker_failure_body_max", wire.worker_failure_body_max },
    .{ "items_max", wire.items_max },
    .{ "json_depth_max", protocol.json_depth_max },
    .{ "selector_max", wire.selector_max },
    .{ "pack_download_max", protocol.pack_limits.download_max },
    .{ "pack_fields_max", protocol.pack_limits.fields_max },
    .{ "pack_name_max", protocol.pack_limits.name_max },
    .{ "pack_deletes_max", protocol.pack_limits.deletes_max },
    .{ "response_large_max", protocol.http.response_large_max },
};

test "primitives.json: every constant" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "primitives.json");
    const given = all.get("constants").?.object;
    // One the file has and the list has not, or the other way, is a count.
    try testing.expectEqual(constants.len, given.count());
    inline for (constants) |constant| {
        const name, const value = constant;
        errdefer std.debug.print("the constant: {s}\n", .{name});
        const expected = given.get(name) orelse return error.TestConstantMissing;
        try testing.expectEqual(expected.integer, @as(i64, value));
    }
}

test "primitives.json: the number of every name of an enum" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "primitives.json");
    inline for (.{
        .{ "type_tags", wire.TypeTag },
        .{ "call_tags", wire.CallTag },
        .{ "result_flags", wire.ResultFlag },
        .{ "failure_classes", wire.FailureClass },
        .{ "route_declines", wire.RouteDecline },
        .{ "query_modes", wire.QueryMode },
        .{ "process_roles", wire.ProcessRole },
        .{ "item_kinds", wire.ItemKind },
        .{ "sql_faults", wire.SqlFault },
        .{ "worker_query_modes", wire.WorkerQueryMode },
        .{ "worker_ended", wire.WorkerEnded },
    }) |table| {
        const name, const Enum = table;
        errdefer std.debug.print("the table: {s}\n", .{name});
        const given = all.get(name).?.object;
        try testing.expectEqual(std.enums.values(Enum).len, given.count());
        for (std.enums.values(Enum)) |value| {
            const expected = given.get(@tagName(value)) orelse return error.TestNameMissing;
            try testing.expectEqual(expected.integer, @intFromEnum(value));
        }
    }
}

test "primitives.json: a cell and a parameter begin with their type's tag" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const all = try vectors.document(arena_state.allocator(), "primitives.json");
    const tags = all.get("type_tags").?.object;
    var db: t.Db = .{};
    db.execute("X", .{7}, .{});
    db.execute("X", .{2.5}, .{});
    db.execute("X", .{"text"}, .{});
    db.execute("X", .{t.Blob{ .bytes = "blob" }}, .{});
    db.execute("X", .{null}, .{});
    for ([_][]const u8{ "integer", "float", "text", "blob", "null" }, 0..) |name, index| {
        // [param_count: u8][tag: u8]
        const parameters = db.writes[index].statement.parameters();
        try testing.expectEqual(tags.get(name).?.integer, parameters[1]);
    }
}

/// The row of `row_sets.bin`: a column of each type, and the price a whole
/// number in some rows and not in others.
const SetRow = struct {
    id: i64,
    name: ?[]const u8,
    price: ?f64,
    data: ?t.Blob,
    score: ?f64,
    note: ?[]const u8,
};

test "row_sets.bin: every cell of a row set, and a value at the limit" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    defer adapter.memory.clear();

    const arena = arena_state.allocator();
    // The file is one row set, and a CALL says before its sets how many.
    const set = try vectors.content_of(arena, "row_sets.bin");
    const bytes = try std.mem.concat(arena, u8, &.{ &.{1}, set });
    var rows: adapter.Rows = .{ .bytes = bytes, .pos = 0 };
    var read: struct { set: []const SetRow } = undefined;
    rows.read_all(@TypeOf(read), &.{4}, &read);
    // Every byte was read: what is left over is refused.
    try testing.expectEqual(null, adapter.memory.refused());

    var note: [wire.cell_value_max]u8 = undefined;
    for (&note, 0..) |*byte, index| byte.* = 'a' + @as(u8, @intCast(index % 26));
    const expected = [_]SetRow{
        .{
            .id = 42,
            .name = "Widget",
            .price = -1,
            .data = .{ .bytes = "\xde\xad" },
            .score = 3.14,
            .note = null,
        },
        .{
            .id = 0,
            .name = "",
            .price = 999,
            .data = .{ .bytes = "" },
            .score = -0.0,
            .note = "b",
        },
        .{ .id = 7, .name = null, .price = 2.5, .data = null, .score = null, .note = null },
        .{ .id = 8, .name = null, .price = null, .data = null, .score = null, .note = &note },
    };
    try testing.expectEqual(expected.len, read.set.len);
    for (expected, read.set, 0..) |want, got, index| {
        errdefer std.debug.print("row {d}\n", .{index});
        try testing.expectEqual(want.id, got.id);
        try text_expect(want.name, got.name);
        try float_expect(want.price, got.price);
        try text_expect(
            if (want.data) |blob| blob.bytes else null,
            if (got.data) |blob| blob.bytes else null,
        );
        try float_expect(want.score, got.score);
        try text_expect(want.note, got.note);
    }
}

fn text_expect(want: ?[]const u8, got: ?[]const u8) !void {
    try testing.expectEqual(want == null, got == null);
    if (want) |text| try testing.expectEqualSlices(u8, text, got.?);
}

/// By its bits: -0.0 is not 0.0.
fn float_expect(want: ?f64, got: ?f64) !void {
    try testing.expectEqual(want == null, got == null);
    if (want) |float| {
        try testing.expectEqual(@as(u64, @bitCast(float)), @as(u64, @bitCast(got.?)));
    }
}

/// The registry of `registry_checksum.json`. The checksum is made while
/// the program is compiled, from an enum, so the vector's is written here
/// and held to the file name by name.
const Registry = enum(u16) {
    root = 0,
    create_product = 1,
    get_product = 2,
    list_products = 3,
    update_product = 4,
    delete_product = 5,
    get_product_inventory = 6,
    create_collection = 7,
    get_collection = 8,
    list_collections = 9,
    delete_collection = 10,
    add_collection_member = 11,
    remove_collection_member = 12,
    transfer_inventory = 13,
    create_order = 14,
    get_order = 15,
    list_orders = 16,
    complete_order = 17,
    cancel_order = 18,
    search_products = 19,
    page_load_dashboard = 20,
    request_login_code = 21,
    verify_login_code = 22,
    logout = 23,
    page_load_login = 24,
    charge_payment = 25,
    process_image = 26,
    send_order_email = 27,
    list_items = 28,
    create_item = 29,
};

test "registry_checksum.json: the checksum a READY states of a registry" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "registry_checksum.json");
    const entries = all.get("entries").?.array.items;
    try testing.expectEqual(std.enums.values(Registry).len, entries.len);
    for (entries) |entry| {
        const name = entry.object.get("name").?.string;
        const value = std.meta.stringToEnum(Registry, name) orelse return error.TestNameMissing;
        try testing.expectEqual(entry.object.get("value").?.integer, @intFromEnum(value));
    }
    // As `replay_pipe.zig` and `serve.zig` make theirs of the project's.
    const checksum = comptime wire.registry_checksum(Registry);
    try testing.expectEqual(all.get("checksum").?.integer, checksum);
}

/// The patterns of `route_match_vectors.json`. A pattern is read while the
/// program is compiled, so they are here, and one the file has and this has
/// not fails.
const match_patterns = [_][]const u8{
    "/",
    "/products",
    "/products/:id",
    "/products/:id/transfer_inventory/:sub_id",
    "/orders/:id/complete",
    "/login/verify",
    "/login/code",
    "/products/:id/inventory",
};

fn route_match(path: []const u8, pattern: []const u8) !?protocol.parse.RouteParams {
    inline for (match_patterns) |known| {
        if (std.mem.eql(u8, known, pattern)) return protocol.parse.match_route(path, known);
    }
    std.debug.print("the pattern {s} is not in match_patterns\n", .{pattern});
    return error.TestPatternMissing;
}

test "route_match_vectors.json: a path against a pattern, and its parameters" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "route_match_vectors.json");
    const matches = all.get("match").?.array.items;
    try testing.expect(matches.len > 0);
    for (matches) |each| {
        const path = each.object.get("path").?.string;
        const pattern = each.object.get("pattern").?.string;
        errdefer std.debug.print("{s} against {s}\n", .{ path, pattern });
        const found = (try route_match(path, pattern)) orelse return error.TestNoMatch;
        const params = each.object.get("params").?.object;
        try testing.expectEqual(params.count(), found.len);
        for (params.keys(), params.values()) |name, value| {
            const got = found.get(name) orelse return error.TestNoParameter;
            try testing.expectEqualStrings(value.string, got);
        }
    }
    const misses = all.get("no_match").?.array.items;
    try testing.expect(misses.len > 0);
    for (misses) |each| {
        const path = each.object.get("path").?.string;
        const pattern = each.object.get("pattern").?.string;
        errdefer std.debug.print("{s} against {s}\n", .{ path, pattern });
        try testing.expectEqual(null, try route_match(path, pattern));
    }
}

/// The table of `route_table_vectors.json`, in the order the build writes
/// it. A table too is read while the program is compiled, and is held to
/// the file route by route.
const Route = struct { action: []const u8, method: protocol.http.Method, pattern: []const u8 };
const routes_known = [_]Route{
    .{ .action = "draft_lines", .method = .get, .pattern = "/orders/draft/lines" },
    .{ .action = "order_lines", .method = .get, .pattern = "/orders/:id/lines" },
    .{ .action = "about", .method = .get, .pattern = "/pages/about" },
    .{ .action = "order_part", .method = .get, .pattern = "/orders/:ref/:part" },
    .{ .action = "change_page", .method = .post, .pattern = "/pages/:name" },
    .{ .action = "get_page", .method = .get, .pattern = "/pages/:name" },
    .{ .action = "home", .method = .get, .pattern = "/" },
};

test "route_table_vectors.json: which action a request is for" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "route_table_vectors.json");
    const routes = all.get("routes").?.array.items;
    try testing.expectEqual(routes_known.len, routes.len);
    for (routes_known, routes) |route, given| {
        try testing.expectEqualStrings(given.object.get("action").?.string, route.action);
        try testing.expectEqualStrings(given.object.get("method").?.string, @tagName(route.method));
        try testing.expectEqualStrings(given.object.get("pattern").?.string, route.pattern);
    }
    const requests = all.get("requests").?.array.items;
    try testing.expect(requests.len > 0);
    for (requests) |request| {
        const method_name = request.object.get("method").?.string;
        const target = request.object.get("target").?.string;
        errdefer std.debug.print("{s} {s}\n", .{ method_name, target });
        const method = std.meta.stringToEnum(protocol.http.Method, method_name).?;
        const path = adapter.query.target_split(target).path;
        const found = protocol.route_table.find(routes_known, method, path);
        switch (request.object.get("action").?) {
            .null => try testing.expect(found == null),
            .string => |action| {
                const route = found orelse return error.TestNoRoute;
                try testing.expectEqualStrings(action, routes_known[route.index].action);
            },
            else => return error.TestVectorMalformed,
        }
    }
}

test "method_vectors.json: a method's number in a CALL" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const all = try vectors.document(arena_state.allocator(), "method_vectors.json");
    const methods = all.get("methods").?.array.items;
    try testing.expectEqual(std.enums.values(protocol.http.Method).len, methods.len);
    for (methods, 0..) |name, number| {
        // As `adapter.zig` reads the byte.
        const method = try std.meta.intToEnum(protocol.http.Method, number);
        try testing.expectEqualStrings(name.string, @tagName(method));
    }
}
