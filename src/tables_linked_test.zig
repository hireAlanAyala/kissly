//! The tables a program is linked with are the project that is compiled into
//! it: every field of `dte/tables.zig` says what the project file does, here
//! read by the compiler. Run with each project that is compiled into tests: the shop
//! (`unit_tests.zig`), the TypeScript example in production's mode
//! (`memory_snapshot_test.zig`), and the sidecar simulation's
//! (`sim_sidecar.zig`).

const std = @import("std");
const testing = std.testing;

const App = @import("app.zig");
const files = @import("dte/files.zig");
const http = @import("dte/http.zig");
const migrations = @import("dte/migrations.zig");
const native = @import("native.zig");
/// The project file, whose enums the numbers and names came from.
const given = @import("project");
const parse = @import("dte/parse.zig");
const project = @import("dte/project.zig");
const route_table = @import("dte/route_table.zig");
const tables_check = @import("dte/tables_check.zig");
const tables_file = @import("dte/tables.zig");

const Tables = tables_file.Tables;

test "linked tables: they are of this source and keep every rule" {
    try tables_file.verify();
    try testing.expectEqual(tables_file.get(), App.tables());
    try testing.expectEqualStrings(&tables_file.source_id, &App.tables().source_id);

    var said: tables_check.Said = .{};
    try tables_check.check(App.tables(), &said);
    try testing.expectEqualStrings("", said.sentence());
}

test "linked tables: every field is what the project file says" {
    // Each field there is: one that is added has to be compared here.
    for (std.enums.values(std.meta.FieldEnum(Tables))) |field| {
        errdefer std.debug.print("the field is {s}\n", .{@tagName(field)});
        try expect_field(field, App.tables());
    }
}

/// What the project file may leave out, and what is meant when it does.
fn optional(comptime name: []const u8, comptime Value: type, comptime default: Value) Value {
    return if (@hasDecl(given, name)) @field(given, name) else default;
}

fn expect_field(field: std.meta.FieldEnum(Tables), tables: *const Tables) !void {
    switch (field) {
        .source_id => try testing.expectEqual(tables_file.source_id, tables.source_id),
        .registry_checksum => {
            try testing.expectEqual(given.registry_checksum, tables.registry_checksum);
        },
        .build_digest => try testing.expectEqual(given.build_digest, tables.build_digest),
        .request_body_max => {
            const expected = optional("request_body_max", u32, http.body_max);
            try testing.expectEqual(expected, tables.request_body_max);
        },
        .route_body_max => {
            const request_body_max = comptime optional("request_body_max", u32, http.body_max);
            const expected = optional("body_max", u32, request_body_max);
            try testing.expectEqual(expected, tables.route_body_max);
        },
        .operations => try expect_operations(tables.operations),
        .status_names => try expect_status_names(tables.status_names),
        .routes => try expect_routes(tables.routes),
        .prefetch_specs => try expect_list(
            ?project.PrefetchSpec,
            &comptime given.prefetch_specs(project.PrefetchSpec),
            tables.prefetch_specs,
        ),
        .prefetch_keys => try expect_list(
            []const []const u8,
            &given.prefetch_keys,
            tables.prefetch_keys,
        ),
        .operation_statuses => {
            try testing.expectEqual(given.operation_statuses.len, tables.operation_statuses.len);
            for (given.operation_statuses, tables.operation_statuses) |list, said| {
                try expect_numbers(list, said);
            }
        },
        .live_operations => try expect_list(bool, &given.live_operations, tables.live_operations),
        .worker_timeouts_ms => {
            try expect_list(?u32, &given.worker_timeouts_ms, tables.worker_timeouts_ms);
        },
        .worker_failures => try expect_worker_failures(tables.worker_failures),
        .worker_operations => {
            try testing.expectEqual(given.worker_operations.len, tables.worker_operations.len);
            for (given.worker_operations, tables.worker_operations) |list, said| {
                try expect_numbers(list, said);
            }
        },
        .cron_intervals_ms => {
            try expect_list(?u32, &given.cron_intervals_ms, tables.cron_intervals_ms);
        },
        .engine_build => {
            const expected = optional("engine_build", u128, 0);
            try testing.expectEqual(expected, tables.engine_build);
        },
        .engine_pages => {
            const none = [_]bool{false} ** given.live_operations.len;
            const expected = optional("engine_pages", [none.len]bool, none);
            try expect_list(bool, &expected, tables.engine_pages);
        },
        .files => {
            const expected: []const files.File =
                if (@hasDecl(given, "files")) comptime given.files(files.File) else &.{};
            try expect_list(files.File, expected, tables.files);
        },
        .schema => {
            const expected = if (@hasDecl(given, "schema"))
                comptime given.schema(migrations.Schema, migrations.Migration)
            else
                migrations.Schema.empty;
            try testing.expectEqualDeep(expected, tables.schema);
        },
        .uses_pack => try testing.expectEqual(optional("uses_pack", bool, false), tables.uses_pack),
        .uses_pack_delete => {
            const expected = optional("uses_pack_delete", bool, false);
            try testing.expectEqual(expected, tables.uses_pack_delete);
        },
        .development_assets => {
            const expected = optional("development_assets", ?[]const u8, null);
            try testing.expectEqualDeep(expected, tables.development_assets);
        },
        .development_engine => {
            const expected = optional("development_engine", ?bool, null);
            try testing.expectEqual(expected, tables.development_engine);
        },
    }
}

/// How a route was found until 2027-01-01: each of the project file's tried
/// in turn, its pattern read by the compiler.
fn find_in_turn(method: http.Method, path: []const u8) ?route_table.Found {
    @setEvalBranchQuota(project.branches_max);
    inline for (comptime given.routes(project.RouteType(given.Operation)), 0..) |route, index| {
        if (method == route.method) {
            if (parse.match_route(path, route.pattern)) |params| {
                if (parse.route_params_id(&params)) |id| {
                    return .{ .index = index, .id = id, .params = params };
                }
            }
        }
    }
    return null;
}

/// Each path is asked by every method, and has the winner it had.
fn expect_found_in_turn(path: []const u8) !u32 {
    errdefer std.debug.print("path {s}\n", .{path});
    var found_count: u32 = 0;
    for (std.enums.values(http.Method)) |method| {
        const expected = find_in_turn(method, path);
        const found = App.route_find(method, path);
        try testing.expectEqual(expected == null, found == null);
        const want = expected orelse continue;
        found_count += 1;
        try testing.expectEqual(want.index, found.?.index);
        try testing.expectEqual(want.id, found.?.id);
        try testing.expectEqual(want.params.len, found.?.params.len);
        for (
            want.params.keys[0..want.params.len],
            want.params.values[0..want.params.len],
            found.?.params.keys[0..want.params.len],
            found.?.params.values[0..want.params.len],
        ) |key, value, found_key, found_value| {
            try testing.expectEqualStrings(key, found_key);
            try testing.expectEqual(value.ptr, found_value.ptr);
            try testing.expectEqual(value.len, found_value.len);
        }
    }
    return found_count;
}

test "linked tables: a route is found as by each pattern of the project in turn" {
    const id = "0123456789abcdef0123456789abcdef";
    // In the place of each parameter: an id in both its forms, what is none,
    // and nothing.
    const values = [_][]const u8{
        id,        "01234567-89ab-cdef-0123-456789abcdef", "0123456789ABCDEF0123456789ABCDEF",
        "0" ** 32, id ++ "0",                              "new",
        ":id",     "",
    };
    var found_count: u32 = 0;
    for (App.routes()) |*route| {
        for (values) |value| {
            var buffer: [1024]u8 = undefined;
            var path = std.io.fixedBufferStream(&buffer);
            var segments = std.mem.splitScalar(u8, route.pattern[1..], '/');
            while (segments.next()) |segment| {
                const parameter = segment.len > 0 and segment[0] == ':';
                try path.writer().print("/{s}", .{if (parameter) value else segment});
            }
            const size = path.pos;
            found_count += try expect_found_in_turn(buffer[0..size]);
            // A slash at the end, one segment more, one byte less.
            try path.writer().writeAll("/");
            _ = try expect_found_in_turn(buffer[0 .. size + 1]);
            try path.writer().writeAll("more");
            _ = try expect_found_in_turn(path.getWritten());
            _ = try expect_found_in_turn(buffer[0 .. size - 1]);
        }
    }
    // With an id, every route is found.
    try testing.expect(found_count >= App.routes().len);
    for ([_][]const u8{ "/", "//", "/nowhere", "/nowhere/at/all", "", "products", "/%20" }) |path| {
        _ = try expect_found_in_turn(path);
    }
}

fn expect_list(comptime Entry: type, expected: []const Entry, actual: []const Entry) !void {
    try testing.expectEqualDeep(expected, actual);
}

/// The project's operations or statuses, and the tables' numbers for them.
fn expect_numbers(list: anytype, numbers: anytype) !void {
    try testing.expectEqual(list.len, numbers.len);
    for (list, numbers) |item, number| {
        try testing.expectEqual(@intFromEnum(item), @intFromEnum(number));
    }
}

fn expect_operations(operations: []const tables_file.OperationSaid) !void {
    var count: u32 = 0;
    for (operations, 0..) |*said, value| {
        const operation = std.meta.intToEnum(given.Operation, value) catch {
            try testing.expect(!said.exists);
            try testing.expect(!said.native);
            try testing.expect(!said.mutation);
            try testing.expect(!said.worker);
            try testing.expectEqualStrings("", said.name);
            continue;
        };
        count += 1;
        try testing.expect(said.exists);
        try testing.expectEqualStrings(@tagName(operation), said.name);
        try testing.expectEqual(operation.is_mutation(), said.mutation);
        try testing.expectEqual(operation.is_worker(), said.worker);
    }
    try testing.expectEqual(std.enums.values(given.Operation).len, count);
    try testing.expect(operations[operations.len - 1].exists);
    inline for (comptime std.enums.values(given.Operation)) |operation| {
        const sidecar = comptime native.dispatch.is_sidecar_operation(operation);
        try testing.expectEqual(sidecar, !operations[@intFromEnum(operation)].native);
    }
}

fn expect_status_names(names: []const []const u8) !void {
    var count: u32 = 0;
    for (names, 0..) |name, value| {
        const status = std.meta.intToEnum(given.Status, value) catch {
            try testing.expectEqualStrings("", name);
            continue;
        };
        count += 1;
        try testing.expectEqualStrings(@tagName(status), name);
    }
    try testing.expectEqual(std.enums.values(given.Status).len, count);
}

fn expect_routes(routes: []const tables_file.Route) !void {
    const expected = comptime given.routes(project.RouteType(given.Operation));
    try testing.expectEqual(expected.len, routes.len);
    for (expected, routes) |*route, *said| {
        try testing.expectEqual(@intFromEnum(route.operation), @intFromEnum(said.operation));
        try testing.expectEqual(route.method, said.method);
        try testing.expectEqualStrings(route.pattern, said.pattern);
        try testing.expectEqualDeep(route.query_params, said.query_params);
    }
}

fn expect_worker_failures(failures: []const ?tables_file.Operation) !void {
    try testing.expectEqual(given.worker_failures.len, failures.len);
    for (given.worker_failures, failures) |failure_maybe, said_maybe| {
        try testing.expectEqual(failure_maybe == null, said_maybe == null);
        const failure = failure_maybe orelse continue;
        try testing.expectEqual(@intFromEnum(failure), @intFromEnum(said_maybe.?));
    }
}
