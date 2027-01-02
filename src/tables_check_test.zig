//! The check of a project's tables (`dte/tables_check.zig`): valid tables
//! pass, and each rule, broken alone, is refused by its own name in its own
//! words. Beside `dte/` because it needs a project's tables. What random
//! breakages end in is `tables_check_fuzz.zig`'s.

const std = @import("std");
const stdx = @import("stdx");
const testing = std.testing;

const App = @import("app.zig");
const files = @import("dte/files.zig");
const http = @import("dte/http.zig");
const migrations = @import("dte/migrations.zig");
const project = @import("dte/project.zig");
const protocol = @import("dte/protocol.zig");
const tables_check = @import("dte/tables_check.zig");
const tables_testing = @import("tables_testing.zig");

const Copy = tables_testing.Copy;
const Migration = migrations.Migration;
const Refusal = tables_check.Refusal;
const Said = tables_check.Said;
const Status = @import("dte/tables.zig").Status;
const Operation = @import("dte/tables.zig").Operation;

test "tables: the compiled-in project's keep every rule" {
    var said: Said = .{};
    try tables_check.check(&App.tables_value, &said);
    try testing.expectEqualStrings("", said.sentence());
}

test "tables: the compiler can make the check" {
    comptime {
        @setEvalBranchQuota(project.branches_max);
        var said: Said = .{};
        tables_check.check(&App.tables_value, &said) catch @compileError(said.sentence());
    }
}

test "app: what is asked of an operation and a status is what the enums say" {
    const operations = std.enums.values(App.Operation);
    try testing.expectEqualSlices(App.Operation, operations, App.operations());
    for (operations) |operation| {
        const name = @tagName(operation);
        try testing.expectEqualStrings(name, App.operation_name(operation));
        try testing.expectEqual(operation, App.operation_from_name(name).?);
        try testing.expectEqual(operation, App.operation_from_value(@intFromEnum(operation)).?);
        try testing.expect(@intFromEnum(operation) < App.operation_values_end());
        try testing.expect(App.operation_is_native(operation) !=
            App.operation_is_sidecar(operation));
    }
    inline for (comptime std.enums.values(App.Operation)) |operation| {
        const sidecar = comptime App.handler_dispatch.is_sidecar_operation(operation);
        try testing.expectEqual(sidecar, App.operation_is_sidecar(operation));
    }
    const statuses = std.enums.values(App.Status);
    try testing.expectEqualSlices(App.Status, statuses, App.statuses());
    for (statuses) |status| {
        try testing.expectEqualStrings(@tagName(status), App.status_name(status));
        try testing.expect(@intFromEnum(status) < App.status_values_end());
    }

    // None of the project's: a number past the last, and no name.
    var found: usize = 0;
    for (0..std.math.maxInt(protocol.OperationValue) + 1) |value| {
        found += @intFromBool(App.operation_from_value(@intCast(value)) != null);
    }
    try testing.expectEqual(operations.len, found);
    try testing.expectEqual(null, App.operation_from_name(""));
    try testing.expectEqual(null, App.operation_from_name("no_such_operation"));
}

test "app: a test's own operations answer as an enum with gaps" {
    const Gap = enum(protocol.OperationValue) { root = 0, later = 300, sooner = 1 };
    const Operations = project.EnumOperationsType(Gap);
    try testing.expectEqualSlices(Gap, &.{ .root, .sooner, .later }, Operations.operations());
    try testing.expectEqual(@as(u32, 301), Operations.operation_values_end());
    try testing.expectEqual(Gap.later, Operations.operation_from_value(300).?);
    try testing.expectEqual(null, Operations.operation_from_value(2));
    try testing.expectEqual(null, Operations.operation_from_value(65_535));
    try testing.expectEqual(Gap.sooner, Operations.operation_from_name("sooner").?);
    try testing.expectEqual(null, Operations.operation_from_name(""));
}

test "tables: the checksum of the tables is the enum's" {
    const of_enum = comptime protocol.registry_checksum(App.Operation);
    const operations = App.tables_value.operations;
    try testing.expectEqual(of_enum, tables_check.registry_checksum(operations));
    // A number with no operation adds nothing, as in an enum with a gap.
    const Gap = enum(protocol.OperationValue) { root = 0, later = 3, sooner = 1 };
    const absent: @TypeOf(operations[0]) = .{
        .exists = false,
        .native = false,
        .mutation = false,
        .worker = false,
        .name = "",
    };
    var gap = [_]@TypeOf(absent){absent} ** 4;
    for ([_]Gap{ .root, .later, .sooner }) |operation| {
        gap[@intFromEnum(operation)].exists = true;
        gap[@intFromEnum(operation)].name = @tagName(operation);
    }
    const of_gap = comptime protocol.registry_checksum(Gap);
    try testing.expectEqual(of_gap, tables_check.registry_checksum(&gap));
    gap[3].name = "latest";
    try testing.expect(of_gap != tables_check.registry_checksum(&gap));
}

test "tables: the value says what the binding says" {
    const tables = &App.tables_value;
    for (std.enums.values(App.Operation)) |operation| {
        const said = &tables.operations[@intFromEnum(operation)];
        try testing.expect(said.exists);
        try testing.expectEqualStrings(@tagName(operation), said.name);
        try testing.expectEqual(operation.is_mutation(), said.mutation);
        try testing.expectEqual(operation.is_worker(), said.worker);
    }
    for (std.enums.values(App.Status)) |status| {
        const name = tables.status_names[@intFromEnum(status)];
        try testing.expectEqualStrings(@tagName(status), name);
    }
    try testing.expectEqual(App.routes.len, tables.routes.len);
    for (App.routes, tables.routes) |*route, *said| {
        try testing.expectEqual(@intFromEnum(route.operation), @intFromEnum(said.operation));
        try testing.expectEqual(route.method, said.method);
        try testing.expectEqualStrings(route.pattern, said.pattern);
        try testing.expectEqual(route.query_params.len, said.query_params.len);
    }
    for (App.operation_statuses, tables.operation_statuses) |statuses, said| {
        try testing.expectEqual(statuses.len, said.len);
        for (statuses, said) |a, b| try testing.expectEqual(@intFromEnum(a), @intFromEnum(b));
    }
    try testing.expectEqual(App.build_digest, tables.build_digest);
    try testing.expectEqual(App.request_body_max, tables.request_body_max);
    try testing.expectEqual(App.route_body_max, tables.route_body_max);
    try testing.expectEqual(App.engine_build, tables.engine_build);
    try testing.expectEqual(App.uses_pack, tables.uses_pack);
    try testing.expectEqual(App.build_learned, tables.development_engine != null);
    try testing.expectEqual(App.schema.digest, tables.schema.digest);
}

/// A rule broken: what breaks it, and what is then said.
const Case = struct {
    refusal: Refusal,
    sentence: []const u8,
    broken: *const fn (copy: *Copy) anyerror!void,
};

test "tables: each rule broken alone is refused by its name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    for (cases) |case| {
        _ = arena_state.reset(.retain_capacity);
        var copy = try Copy.init(arena_state.allocator(), &App.tables_value);
        var said: Said = .{};
        try tables_check.check(&copy.tables, &said);
        try case.broken(&copy);
        errdefer std.debug.print("{s}: {s}\n", .{ @errorName(case.refusal), said.sentence() });
        try testing.expectError(case.refusal, tables_check.check(&copy.tables, &said));
        try testing.expectEqualStrings(case.sentence, said.sentence());
    }
}

test "tables: every refusal has a case" {
    const refusals = @typeInfo(Refusal).error_set.?;
    inline for (refusals) |refusal| {
        errdefer std.debug.print("no case breaks the rule {s}\n", .{refusal.name});
        const found = for (cases) |case| {
            if (case.refusal == @field(Refusal, refusal.name)) break true;
        } else false;
        try testing.expect(found);
    }
}

test "tables: a text longer than a valid one is cut, and the sentence is whole" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var copy = try Copy.init(arena_state.allocator(), &App.tables_value);
    const long = try copy.arena.alloc(u8, 100_000);
    @memset(long, 'a');
    copy.routes[0].pattern = long;
    var said: Said = .{};
    try testing.expectError(
        error.RoutePatternSize,
        tables_check.check(&copy.tables, &said),
    );
    const sentence = "route " ++ "a" ** 256 ++ " is 100000 bytes, the most is 256";
    try testing.expectEqualStrings(sentence, said.sentence());
}

// What the cases break, by the operation's part in the copy.

fn route_set(copy: *Copy, pattern: []const u8) void {
    copy.routes[copy.page_route].pattern = pattern;
}

fn live_set(copy: *Copy, operation: Operation) void {
    copy.live_operations[@intFromEnum(operation)] = true;
}

fn page_set(copy: *Copy, operation: Operation) void {
    copy.engine_pages[@intFromEnum(operation)] = true;
}

fn named_set(copy: *Copy, worker: Operation, named: []const Operation) !void {
    copy.worker_operations[@intFromEnum(worker)] = try copy.arena.dupe(Operation, named);
}

fn statuses_set(copy: *Copy, operation: Operation, statuses: []const Status) !void {
    copy.operation_statuses[@intFromEnum(operation)] = try copy.arena.dupe(Status, statuses);
}

fn keys_set(copy: *Copy, operation: Operation, keys: []const []const u8) !void {
    copy.prefetch_specs[@intFromEnum(operation)] = null;
    copy.prefetch_keys[@intFromEnum(operation)] = try copy.arena.dupe([]const u8, keys);
}

/// The page's one query, changed.
fn query_changed(copy: *Copy, change: struct {
    sql: ?[]const u8 = null,
    params: ?[]const project.ParamSpec = null,
    key: ?[]const u8 = null,
}) !void {
    var query = copy.prefetch_specs[@intFromEnum(copy.page)].?.queries[0];
    if (change.sql) |sql| query.sql = sql;
    if (change.params) |params| query.params = params;
    if (change.key) |key| query.key = key;
    try copy.queries_set(copy.page, &.{query});
}

fn migrations_set(copy: *Copy, list: []const Migration) !void {
    copy.tables.schema.migrations = try copy.arena.dupe(Migration, list);
}

/// The shop's one migration, changed.
fn migration_changed(copy: *Copy, change: struct {
    number: u16 = 1,
    name: []const u8 = "0001_initial.sql",
    sql: []const u8 = "SELECT 1;",
}) !void {
    const migration: Migration = .{
        .number = change.number,
        .name = change.name,
        .sql = change.sql,
        .digest = 0,
    };
    try migrations_set(copy, &.{migration});
}

fn zeros(copy: *Copy, size: usize) ![]u8 {
    const bytes = try copy.arena.alloc(u8, size);
    @memset(bytes, 0);
    return bytes;
}

fn names_many(copy: *Copy, count: usize) ![][]const u8 {
    const names = try copy.arena.alloc([]const u8, count);
    for (names, 0..) |*name, index| {
        name.* = try std.fmt.allocPrint(copy.arena, "name_{d}", .{index});
    }
    return names;
}

/// New operations, and the checksum that is theirs.
fn operations_added(copy: *Copy, count: usize) !usize {
    const first = try copy.operations_add(count);
    copy.tables.registry_checksum = tables_check.registry_checksum(copy.operations);
    return first;
}

/// Files of `assets/` in the place of the copy's, before the engine's.
fn assets_set(copy: *Copy, assets: []const files.File) !void {
    const engine = copy.files[tables_testing.file_engine];
    const served = try copy.arena.alloc(files.File, assets.len + 1);
    stdx.copy_disjoint(.exact, files.File, served[0..assets.len], assets);
    served[assets.len] = engine;
    copy.tables.files = served;
}

/// A file that keeps every rule: nothing here reads its bytes.
fn asset(change: struct {
    path: []const u8 = asset_path,
    content_type: []const u8 = "text/css",
    digest: u128 = 0,
    bytes: []const u8 = "",
}) files.File {
    return .{
        .path = change.path,
        .content_type = change.content_type,
        .digest = change.digest,
        .bytes = change.bytes,
    };
}

const asset_path = "/assets/a." ++ "0" ** 32 ++ ".css";

/// One for each refusal at least, in the order of their names there.
const cases = [_]Case{
    .{
        .refusal = error.OperationsNone,
        .sentence = "the project has no operations, not even root, which stands for none",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.operations = &.{};
            }
        }.broken,
    },
    .{
        .refusal = error.OperationsMany,
        .sentence = "1001 operations, the most is 1000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                _ = try copy.operations_add(1002 - copy.operations.len);
            }
        }.broken,
    },
    .{
        .refusal = error.OperationRoot,
        .sentence = "operation 0 is not root, which stands for no operation: no worker " ++
            "and no mutation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.operations[0].name = "toor";
            }
        }.broken,
    },
    .{
        .refusal = error.OperationRoot,
        .sentence = "operation 0 is not root, which stands for no operation: no worker " ++
            "and no mutation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.operations[0].worker = true;
            }
        }.broken,
    },
    .{
        .refusal = error.OperationRoot,
        .sentence = "operation 0 is not root, which stands for no operation: no worker " ++
            "and no mutation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.operations[0].mutation = true;
            }
        }.broken,
    },
    .{
        .refusal = error.OperationLast,
        .sentence = "the last entry of the operations, 30, is a number no operation has",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try copy.grow(copy.operations.len + 1);
            }
        }.broken,
    },
    .{
        .refusal = error.OperationNameSize,
        .sentence = "operation 15 has a name of 0 bytes, not 1 to 255",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.said(copy.page).name = "";
            }
        }.broken,
    },
    .{
        .refusal = error.OperationNameSize,
        .sentence = "operation 15 has a name of 256 bytes, not 1 to 255",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.said(copy.page).name = "n" ** 256;
            }
        }.broken,
    },
    .{
        .refusal = error.OperationAbsent,
        .sentence = "no operation has the number 15, and something is said of it",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.said(copy.page).exists = false;
            }
        }.broken,
    },
    .{
        .refusal = error.StatusesMany,
        .sentence = "1001 statuses, the most is 1000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const names = try names_many(copy, 1002);
                names[1] = "ok";
                copy.tables.status_names = names;
            }
        }.broken,
    },
    .{
        .refusal = error.StatusOk,
        .sentence = "status 1 is not ok",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.status_names[1] = "fine";
            }
        }.broken,
    },
    .{
        .refusal = error.StatusOk,
        .sentence = "status 1 is not ok",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.status_names = copy.status_names[0..1];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in prefetch_specs",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.prefetch_specs = copy.prefetch_specs[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in prefetch_keys",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.prefetch_keys = copy.prefetch_keys[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in operation_statuses",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.operation_statuses = copy.operation_statuses[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in live_operations",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.live_operations = copy.live_operations[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in worker_timeouts_ms",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.worker_timeouts_ms = copy.worker_timeouts_ms[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in worker_failures",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.worker_failures = copy.worker_failures[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in worker_operations",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.worker_operations = copy.worker_operations[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in cron_intervals_ms",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.cron_intervals_ms = copy.cron_intervals_ms[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryMissing,
        .sentence = "operation create_item has no entry in engine_pages",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.engine_pages = copy.engine_pages[0..29];
            }
        }.broken,
    },
    .{
        .refusal = error.EntryExtra,
        .sentence = "live_operations has 31 entries, and the operations are 30",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.live_operations = try copy.arena.alloc(bool, 31);
            }
        }.broken,
    },
    .{
        .refusal = error.RegistryChecksum,
        .sentence = "registry_checksum is 0x00000001, and the operations' is 0x78656d4b",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.registry_checksum = 1;
            }
        }.broken,
    },
    .{
        .refusal = error.RequestBodyMax,
        .sentence = "request_body_max is 1023, the range is 1024 to 65535",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.request_body_max = http.body_max_floor - 1;
            }
        }.broken,
    },
    .{
        .refusal = error.RequestBodyMax,
        .sentence = "request_body_max is 65536, the range is 1024 to 65535",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.request_body_max = http.body_max_ceiling + 1;
            }
        }.broken,
    },
    .{
        .refusal = error.RouteBodyMax,
        .sentence = "body_max is 0, the range is 1 to 65535",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.route_body_max = 0;
            }
        }.broken,
    },
    .{
        .refusal = error.RouteBodyMax,
        .sentence = "body_max is 65536, the range is 1 to 65535",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.route_body_max = http.body_max_ceiling + 1;
            }
        }.broken,
    },
    .{
        .refusal = error.RoutesMany,
        .sentence = "1001 routes, the most is 1000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const routes = try copy.arena.alloc(@TypeOf(copy.routes[0]), 1001);
                @memset(routes, copy.routes[0]);
                copy.tables.routes = routes;
            }
        }.broken,
    },
    .{
        .refusal = error.RouteOperation,
        .sentence = "route /orders/:id names operation 30, and the project has none of " ++
            "that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = @enumFromInt(30);
            }
        }.broken,
    },
    .{
        .refusal = error.RouteOperation,
        .sentence = "route /orders/:id names operation 65535, and the project has none " ++
            "of that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = @enumFromInt(65535);
            }
        }.broken,
    },
    .{
        .refusal = error.RouteOperation,
        .sentence = "route /orders/:id names operation 0, and the project has none of " ++
            "that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = .root;
            }
        }.broken,
    },
    .{
        .refusal = error.RoutePatternSize,
        .sentence = "route /" ++
            "a" ** 255 ++
            " is 257 bytes, the most is 256",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "/" ++ "a" ** 256);
            }
        }.broken,
    },
    .{
        .refusal = error.RoutePattern,
        .sentence = "route  is not a path: it begins with a slash, and something " ++
            "stands between two and after the last",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "");
            }
        }.broken,
    },
    .{
        .refusal = error.RoutePattern,
        .sentence = "route orders is not a path: it begins with a slash, and something " ++
            "stands between two and after the last",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "orders");
            }
        }.broken,
    },
    .{
        .refusal = error.RoutePattern,
        .sentence = "route /orders/ is not a path: it begins with a slash, and " ++
            "something stands between two and after the last",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "/orders/");
            }
        }.broken,
    },
    .{
        .refusal = error.RoutePattern,
        .sentence = "route /orders//:id is not a path: it begins with a slash, and " ++
            "something stands between two and after the last",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "/orders//:id");
            }
        }.broken,
    },
    .{
        .refusal = error.RouteParametersMany,
        .sentence = "route /:a/:b/:c/:d/:e has too many params (path + query)",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "/:a/:b/:c/:d/:e");
            }
        }.broken,
    },
    .{
        .refusal = error.RouteParametersMany,
        .sentence = "route /:a/:b/:c/:d has too many params (path + query)",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                route_set(copy, "/:a/:b/:c/:d");
                copy.routes[copy.page_route].query_params = &.{"e"};
            }
        }.broken,
    },
    .{
        .refusal = error.RouteWorker,
        .sentence = "route /orders/:id names .charge_payment, a worker action",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = copy.worker;
            }
        }.broken,
    },
    .{
        .refusal = error.RouteBodySidecar,
        .sentence = "body_max (9652) is less than request_body_max (9653), and " ++
            ".get_order is a sidecar handler's: its request's body is its " ++
            "message's",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.request_body_max = protocol.worker_failure_body_max + 1;
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeysMany,
        .sentence = "value 15: 17 prefetch keys, the limit is 16",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try keys_set(copy, copy.page, try names_many(copy, 17));
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeySize,
        .sentence = "value 15: prefetch key 1 is 0 bytes, not 1 to 255",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try keys_set(copy, copy.page, &.{ "a", "" });
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeySize,
        .sentence = "value 15: prefetch key 0 is 256 bytes, not 1 to 255",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try keys_set(copy, copy.page, &.{"k" ** 256});
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeyTwice,
        .sentence = "value 15: prefetch key \"a\" twice",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try keys_set(copy, copy.page, &.{ "a", "b", "a" });
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeysCount,
        .sentence = "value 15: the server runs 1 queries, and its prefetch keys are 0",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.prefetch_keys[@intFromEnum(copy.page)] = &.{};
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchKeyOther,
        .sentence = "value 15: the server's query is named \"lines\" and its key \"rows\"",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try query_changed(copy, .{ .key = "lines" });
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchSqlNone,
        .sentence = "operation 15: a prefetch query has no SQL",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try query_changed(copy, .{ .sql = "" });
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchSqlSize,
        .sentence = "operation 15: a prefetch query's SQL is 4097 bytes, the limit is " ++
            "4096",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try query_changed(copy, .{ .sql = try zeros(copy, protocol.sql_max + 1) });
            }
        }.broken,
    },
    .{
        .refusal = error.PrefetchParametersMany,
        .sentence = "operation 15: a prefetch query has 256 parameters, the limit is " ++
            "255",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const parameters = try copy.arena.alloc(project.ParamSpec, 256);
                @memset(parameters, .{ .source = .id, .field = "", .int_val = 0 });
                try query_changed(copy, .{ .params = parameters });
            }
        }.broken,
    },
    .{
        .refusal = error.StatusesWorker,
        .sentence = "worker charge_payment has statuses, and no handle",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try statuses_set(copy, copy.worker, &.{.ok});
            }
        }.broken,
    },
    .{
        .refusal = error.OperationStatusesMany,
        .sentence = "operation get_order has 65 statuses, the most is 64",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const statuses = try copy.arena.alloc(Status, 65);
                @memset(statuses, .ok);
                copy.operation_statuses[@intFromEnum(copy.page)] = statuses;
            }
        }.broken,
    },
    .{
        .refusal = error.StatusUnknown,
        .sentence = "operation get_order has status 7, and the project has none of " ++
            "that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try statuses_set(copy, copy.page, &.{ .ok, @enumFromInt(7) });
            }
        }.broken,
    },
    .{
        .refusal = error.StatusUnknown,
        .sentence = "operation get_order has status 0, and the project has none of " ++
            "that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try statuses_set(copy, copy.page, &.{ .ok, @enumFromInt(0) });
            }
        }.broken,
    },
    .{
        .refusal = error.StatusTwice,
        .sentence = "operation get_order has a status twice",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try statuses_set(copy, copy.page, &.{ .ok, @enumFromInt(3), .ok });
            }
        }.broken,
    },
    .{
        .refusal = error.StatusesWithoutOk,
        .sentence = "operation get_order's statuses do not hold ok",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try statuses_set(copy, copy.page, &.{@enumFromInt(3)});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTimeoutGiven,
        .sentence = "operation 25: a timeout is given to a worker, and only to one",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_timeouts_ms[@intFromEnum(copy.worker)] = null;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTimeoutGiven,
        .sentence = "operation 15: a timeout is given to a worker, and only to one",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_timeouts_ms[@intFromEnum(copy.page)] = 30_000;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTimeoutRange,
        .sentence = "operation 25: a worker's timeout is 999 ms, the range is 1000 to " ++
            "600000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_timeouts_ms[@intFromEnum(copy.worker)] = 999;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTimeoutRange,
        .sentence = "operation 25: a worker's timeout is 600001 ms, the range is 1000 " ++
            "to 600000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_timeouts_ms[@intFromEnum(copy.worker)] = 600001;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTimeoutTicks,
        .sentence = "operation 25: a worker's timeout is 1001 ms, not a whole number " ++
            "of ticks",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_timeouts_ms[@intFromEnum(copy.worker)] = 1_001;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkersMany,
        .sentence = "257 workers, the most is 256",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const first = try operations_added(copy, 255);
                for (first..first + 255) |value| {
                    copy.operations[value].worker = true;
                    copy.worker_timeouts_ms[value] = 30_000;
                    copy.worker_failures[value] = copy.failure;
                }
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerFailureGiven,
        .sentence = "operation 25: every worker has a failure operation, and only a " ++
            "worker does",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_failures[@intFromEnum(copy.worker)] = null;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerFailureGiven,
        .sentence = "operation 15: every worker has a failure operation, and only a " ++
            "worker does",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_failures[@intFromEnum(copy.page)] = copy.failure;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationsAbsent,
        .sentence = "value 0: no operation has it, and it names operations",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, .root, &.{copy.named});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationsGiven,
        .sentence = "operation get_order names operations, and only a worker does",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.page, &.{copy.named});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationsMany,
        .sentence = "worker charge_payment names 33 operations, the most is 32",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const named = try copy.arena.alloc(Operation, 33);
                @memset(named, copy.named);
                copy.worker_operations[@intFromEnum(copy.worker)] = named;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationsOrder,
        .sentence = "worker charge_payment: the operations it names are not in value " ++
            "order, each once",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{ copy.named, copy.named_first });
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationsOrder,
        .sentence = "worker charge_payment: the operations it names are not in value " ++
            "order, each once",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{ copy.named, copy.named });
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerOperationFailure,
        .sentence = "action create_item is named by a worker and is a worker's failure " ++
            "action: to fail, a worker throws",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{copy.failure});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetUnknown,
        .sentence = "worker charge_payment names operation 30, and the project has " ++
            "none of that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_failures[@intFromEnum(copy.worker)] = @enumFromInt(30);
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetUnknown,
        .sentence = "worker charge_payment names operation 65535, and the project has " ++
            "none of that number",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{@enumFromInt(65535)});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetRoot,
        .sentence = "worker charge_payment names root, the root, which is no operation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{.root});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetWorker,
        .sentence = "worker charge_payment names process_image, a worker",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.worker_failures[@intFromEnum(copy.worker)] = copy.worker_second;
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetCron,
        .sentence = "worker charge_payment names list_items, a cron",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{copy.cron});
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetLive,
        .sentence = "worker charge_payment names send_order_email, which is live",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                live_set(copy, copy.named);
            }
        }.broken,
    },
    .{
        .refusal = error.WorkerTargetRead,
        .sentence = "worker charge_payment names get_product, which is not a mutation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try named_set(copy, copy.worker, &.{copy.native});
            }
        }.broken,
    },
    .{
        .refusal = error.CronAbsent,
        .sentence = "value 0: an interval is given to no operation",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.cron_intervals_ms[0] = 60_000;
            }
        }.broken,
    },
    .{
        .refusal = error.CronWorker,
        .sentence = "operation charge_payment is a worker and a cron",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.cron_intervals_ms[@intFromEnum(copy.worker)] = 60_000;
            }
        }.broken,
    },
    .{
        .refusal = error.CronIntervalRange,
        .sentence = "operation list_items: a cron's interval is 999 ms, the range is " ++
            "1000 to 86400000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.cron_intervals_ms[@intFromEnum(copy.cron)] = 999;
            }
        }.broken,
    },
    .{
        .refusal = error.CronIntervalRange,
        .sentence = "operation list_items: a cron's interval is 86400001 ms, the range " ++
            "is 1000 to 86400000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.cron_intervals_ms[@intFromEnum(copy.cron)] = 86400001;
            }
        }.broken,
    },
    .{
        .refusal = error.CronIntervalTicks,
        .sentence = "operation list_items: a cron's interval is 1001 ms, not a whole " ++
            "number of ticks",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.cron_intervals_ms[@intFromEnum(copy.cron)] = 1_001;
            }
        }.broken,
    },
    .{
        .refusal = error.CronParameter,
        .sentence = "cron list_items: a prefetch parameter from .visitor; a cron has " ++
            "no request, only the operation's time and numbers",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try copy.query_set(copy.cron, .visitor);
            }
        }.broken,
    },
    .{
        .refusal = error.CronRoute,
        .sentence = "route /orders/:id names .list_items, a cron: a cron has no request",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = copy.cron;
            }
        }.broken,
    },
    .{
        .refusal = error.CronsMany,
        .sentence = "17 crons, the most is 16",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const first = try operations_added(copy, 16);
                @memset(copy.cron_intervals_ms[first..], 60_000);
            }
        }.broken,
    },
    .{
        .refusal = error.LiveRouteMethod,
        .sentence = "route /orders/:id names .get_order, which is live, and is not a " ++
            "GET",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].method = .put;
            }
        }.broken,
    },
    .{
        .refusal = error.LiveAbsent,
        .sentence = "value 0: no operation has it, and it is live",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                live_set(copy, .root);
            }
        }.broken,
    },
    .{
        .refusal = error.LiveWorker,
        .sentence = "operation charge_payment is a worker and live",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                live_set(copy, copy.worker);
            }
        }.broken,
    },
    .{
        .refusal = error.LiveMutation,
        .sentence = "operation get_order is a mutation and live: only a read is",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.said(copy.page).mutation = true;
            }
        }.broken,
    },
    .{
        .refusal = error.LiveCron,
        .sentence = "operation list_items is a cron and live",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.said(copy.cron).mutation = false;
                live_set(copy, copy.cron);
            }
        }.broken,
    },
    .{
        .refusal = error.LiveRouteNone,
        .sentence = "operation get_order is live and has no route",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.routes[copy.page_route].operation = copy.native;
            }
        }.broken,
    },
    .{
        .refusal = error.LiveNative,
        .sentence = "action get_product is live and has a Zig handler: only a " ++
            "sidecar's action can be live",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                live_set(copy, copy.native);
            }
        }.broken,
    },
    .{
        .refusal = error.EnginePageWithoutEngine,
        .sentence = "value 15 is a page of the engine, and the project has no " ++
            "engine_build",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.engine_build = 0;
            }
        }.broken,
    },
    .{
        .refusal = error.EnginePageAbsent,
        .sentence = "value 0: no operation has it, and it is a page of the engine",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                page_set(copy, .root);
            }
        }.broken,
    },
    .{
        .refusal = error.EnginePageWorker,
        .sentence = "operation charge_payment is a worker and a page of the engine",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                page_set(copy, copy.worker);
            }
        }.broken,
    },
    .{
        .refusal = error.EnginePageRouteNone,
        .sentence = "operation list_items is a page of the engine and no GET route " ++
            "names it",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                page_set(copy, copy.cron);
            }
        }.broken,
    },
    .{
        .refusal = error.EnginePageNative,
        .sentence = "action get_product is a page of the engine and has a Zig handler: " ++
            "only a sidecar's action renders a list",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                page_set(copy, copy.native);
            }
        }.broken,
    },
    .{
        .refusal = error.FilesMany,
        .sentence = "the project has 1025 files to serve, and the most is 1024",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const served = try copy.arena.alloc(files.File, 1025);
                @memset(served, asset(.{}));
                copy.tables.files = served;
            }
        }.broken,
    },
    .{
        .refusal = error.FileAddressSize,
        .sentence = "the address of a file is too long: " ++
            "b" ** 256,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .path = "b" ** 257 })});
            }
        }.broken,
    },
    .{
        .refusal = error.FileAddressByte,
        .sentence = "a file's address holds a byte that is not a letter, a digit or " ++
            "one of / . _ - : /assets/a b.css",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .path = "/assets/a b.css" })});
            }
        }.broken,
    },
    .{
        .refusal = error.FilesOrder,
        .sentence = "the files are not sorted by address, or one is there twice: " ++
            asset_path,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{ asset(.{}), asset(.{}) });
            }
        }.broken,
    },
    .{
        .refusal = error.FileSize,
        .sentence = asset_path ++
            " is 4194305 bytes, and a file is at most 4194304",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const bytes = try zeros(copy, files.file_size_max + 1);
                try assets_set(copy, &.{asset(.{ .bytes = bytes })});
            }
        }.broken,
    },
    .{
        .refusal = error.FileTypeNone,
        .sentence = "no content type: " ++
            asset_path,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .content_type = "" })});
            }
        }.broken,
    },
    .{
        .refusal = error.FileTypeSize,
        .sentence = "a content type of 65 bytes, and the most is 64: " ++
            asset_path,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .content_type = "t" ** 65 })});
            }
        }.broken,
    },
    .{
        .refusal = error.FileTypeByte,
        .sentence = "a content type that is not printable ASCII: " ++
            asset_path,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .content_type = "text/css\r\n" })});
            }
        }.broken,
    },
    .{
        .refusal = error.FileDigest,
        .sentence = "the address does not hold the file's digest: " ++
            asset_path,
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .digest = 1 })});
            }
        }.broken,
    },
    .{
        .refusal = error.FilePrefix,
        .sentence = "a file is served under /engine- or /assets/: /a." ++
            "0" ** 32 ++
            ".css",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try assets_set(copy, &.{asset(.{ .path = "/a." ++ "0" ** 32 ++ ".css" })});
            }
        }.broken,
    },
    .{
        .refusal = error.EngineFileAddress,
        .sentence = "the engine's file is not at the address of the project's " ++
            "engine_build: /engine-" ++
            "0" ** 32 ++
            ".js",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.files = try copy.arena.dupe(files.File, &.{
                    asset(.{ .path = "/engine-" ++ "0" ** 32 ++ ".js" }),
                });
            }
        }.broken,
    },
    .{
        .refusal = error.FilesSize,
        .sentence = "the project's files are 20971520 bytes in all, and the most is " ++
            "16777216",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const bytes = try zeros(copy, files.file_size_max);
                var assets: [5]files.File = undefined;
                for (&assets, 0..) |*file, index| {
                    file.* = asset(.{ .bytes = bytes });
                    file.path = try std.fmt.allocPrint(copy.arena, "/assets/{d}.{s}.css", .{
                        index, "0" ** 32,
                    });
                }
                try assets_set(copy, &assets);
            }
        }.broken,
    },
    .{
        .refusal = error.EngineFileWithoutBuild,
        .sentence = "the project has the engine's file and no engine_build",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.engine_pages[@intFromEnum(copy.page)] = false;
                copy.tables.engine_build = 0;
                copy.tables.files = try copy.arena.dupe(files.File, &.{
                    asset(.{ .path = "/engine-" ++ "0" ** 32 ++ ".js" }),
                });
            }
        }.broken,
    },
    .{
        .refusal = error.EngineFileNone,
        .sentence = "the project has an engine_build and not the engine's file",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.files = copy.files[0..tables_testing.file_engine];
            }
        }.broken,
    },
    .{
        .refusal = error.MigrationsMany,
        .sentence = "1001 migrations, the most is 1000",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const list = try copy.arena.alloc(Migration, 1001);
                @memset(list, copy.tables.schema.migrations[0]);
                copy.tables.schema.migrations = list;
            }
        }.broken,
    },
    .{
        .refusal = error.SchemaSize,
        .sentence = "schema.sql is 1048577 bytes, the most is 1048576",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.schema.sql = try zeros(copy, migrations.file_size_max + 1);
            }
        }.broken,
    },
    .{
        .refusal = error.SchemaAlone,
        .sentence = "schema.sql is 0 bytes, and the migrations are 1: a project has " ++
            "both, or neither",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.schema.sql = "";
            }
        }.broken,
    },
    .{
        .refusal = error.SchemaAlone,
        .sentence = "schema.sql is 1 bytes, and the migrations are 0: a project has " ++
            "both, or neither",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.schema.sql = ";";
                try migrations_set(copy, &.{});
            }
        }.broken,
    },
    .{
        .refusal = error.MigrationNumber,
        .sentence = "migration 1 has the number 2: they are numbered from 1, in order",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try migration_changed(copy, .{ .number = 2 });
            }
        }.broken,
    },
    .{
        .refusal = error.MigrationName,
        .sentence = "migration 1 is named initial.sql, which is not like " ++
            "0001_add_weight.sql",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try migration_changed(copy, .{ .name = "initial.sql" });
            }
        }.broken,
    },
    .{
        .refusal = error.MigrationNone,
        .sentence = "0001_initial.sql is empty",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                try migration_changed(copy, .{ .sql = "" });
            }
        }.broken,
    },
    .{
        .refusal = error.MigrationSize,
        .sentence = "0001_initial.sql is 1048577 bytes, the most is 1048576",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                const sql = try zeros(copy, migrations.file_size_max + 1);
                try migration_changed(copy, .{ .sql = sql });
            }
        }.broken,
    },
    .{
        .refusal = error.PackDeleteAlone,
        .sentence = "uses_pack_delete is true and uses_pack is not: who deletes packed " ++
            "files packs them",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.uses_pack = false;
            }
        }.broken,
    },
    .{
        .refusal = error.DevelopmentEngineBuild,
        .sentence = "the project has development_engine, whose server learns the " ++
            "engine's build, and an engine_build",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.development_engine = true;
                copy.tables.development_assets = "assets";
            }
        }.broken,
    },
    .{
        .refusal = error.DevelopmentAssets,
        .sentence = "the project has development_engine and no development_assets, the " ++
            "folder its files are in",
        .broken = &struct {
            fn broken(copy: *Copy) !void {
                copy.tables.development_engine = true;
                copy.tables.engine_build = 0;
            }
        }.broken,
    },
};
