//! The tables a program is linked with are the project that is compiled into
//! it: every field of `dte/tables.zig` says what `app.zig` reads of the
//! project file. A pair assertion, for as long as a project is read both
//! ways. Run with each project that is compiled into tests: the shop
//! (`unit_tests.zig`), the TypeScript example in production's mode
//! (`memory_snapshot_test.zig`), and the sidecar simulation's
//! (`sim_sidecar.zig`).

const std = @import("std");
const testing = std.testing;

const App = @import("app.zig");
const files = @import("dte/files.zig");
const native = @import("native.zig");
/// The project file, whose enums the numbers and names came from.
const given = @import("project");
const project = @import("dte/project.zig");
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

test "linked tables: every field is what the binding reads" {
    // Each field there is: one that is added has to be compared here.
    for (std.enums.values(std.meta.FieldEnum(Tables))) |field| {
        errdefer std.debug.print("the field is {s}\n", .{@tagName(field)});
        try expect_field(field, App.tables());
    }
}

fn expect_field(field: std.meta.FieldEnum(Tables), tables: *const Tables) !void {
    switch (field) {
        .source_id => try testing.expectEqual(tables_file.source_id, tables.source_id),
        .registry_checksum => {
            try testing.expectEqual(App.registry_checksum, tables.registry_checksum);
        },
        .build_digest => try testing.expectEqual(App.build_digest, tables.build_digest),
        .request_body_max => {
            try testing.expectEqual(App.request_body_max, tables.request_body_max);
        },
        .route_body_max => try testing.expectEqual(App.route_body_max, tables.route_body_max),
        .operations => try expect_operations(tables.operations),
        .status_names => try expect_status_names(tables.status_names),
        .routes => try expect_routes(tables.routes),
        .prefetch_specs => try expect_list(
            ?project.PrefetchSpec,
            &App.prefetch_specs,
            tables.prefetch_specs,
        ),
        .prefetch_keys => try expect_list(
            []const []const u8,
            &App.prefetch_keys,
            tables.prefetch_keys,
        ),
        .operation_statuses => {
            try testing.expectEqual(App.operation_statuses.len, tables.operation_statuses.len);
            for (App.operation_statuses, tables.operation_statuses) |list, said| {
                try expect_numbers(list, said);
            }
        },
        .live_operations => try expect_list(bool, &App.live_operations, tables.live_operations),
        .worker_timeouts_ms => {
            try expect_list(?u32, &App.worker_timeouts_ms, tables.worker_timeouts_ms);
        },
        .worker_failures => try expect_worker_failures(tables.worker_failures),
        .worker_operations => {
            try testing.expectEqual(App.worker_operations.len, tables.worker_operations.len);
            for (App.worker_operations, tables.worker_operations) |list, said| {
                try expect_numbers(list, said);
            }
        },
        .cron_intervals_ms => {
            try expect_list(?u32, &App.cron_intervals_ms, tables.cron_intervals_ms);
        },
        .engine_build => try testing.expectEqual(App.engine_build, tables.engine_build),
        .engine_pages => try expect_list(bool, &App.engine_pages, tables.engine_pages),
        .files => try expect_list(files.File, App.files, tables.files),
        .schema => try testing.expectEqualDeep(App.schema, tables.schema),
        .uses_pack => try testing.expectEqual(App.uses_pack, tables.uses_pack),
        .uses_pack_delete => {
            try testing.expectEqual(App.uses_pack_delete, tables.uses_pack_delete);
        },
        .development_assets => {
            try testing.expectEqualDeep(App.development_assets, tables.development_assets);
        },
        .development_engine => {
            try testing.expectEqual(App.build_learned, tables.development_engine != null);
            if (tables.development_engine) |engine| try testing.expectEqual(App.engine, engine);
        },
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
    try testing.expectEqual(App.routes.len, routes.len);
    for (App.routes, App.routes_mutations, routes) |*route, mutation, *said| {
        try testing.expectEqual(said.operation.is_mutation(), mutation);
        try testing.expectEqual(@intFromEnum(route.operation), @intFromEnum(said.operation));
        try testing.expectEqual(route.method, said.method);
        try testing.expectEqualStrings(route.pattern, said.pattern);
        try testing.expectEqualDeep(route.query_params, said.query_params);
    }
}

fn expect_worker_failures(failures: []const ?tables_file.Operation) !void {
    try testing.expectEqual(App.worker_failures.len, failures.len);
    for (App.worker_failures, failures) |failure_maybe, said_maybe| {
        try testing.expectEqual(failure_maybe == null, said_maybe == null);
        const failure = failure_maybe orelse continue;
        try testing.expectEqual(@intFromEnum(failure), @intFromEnum(said_maybe.?));
    }
}
