//! Tables check fuzzer: a project's tables broken at random, given to the
//! check every start is to make (`dte/tables_check.zig`).
//!
//! An event is a copy of valid tables (`tables_testing.zig`) with none to
//! three things changed: an entry for another entry or for a number that
//! may be out of range, a list cut, grown or emptied, a text of any bytes, a
//! flag turned. Each is as likely to land on a rule's edge as past it.
//!
//! - The check never crashes, whatever the tables hold.
//! - What it refuses, it says: a sentence, whole.
//! - What it passes keeps what the server relies on, read again here
//!   (`verify`) from the limits and the types alone: an index that is used,
//!   a size a buffer has room for, and who may be what.
//!
//! That every rule is refused by its own name is the unit tests'
//! (`tables_check_test.zig`).

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const constants = @import("dte/constants.zig");
const files = @import("dte/files.zig");
const http = @import("dte/http.zig");
const migrations = @import("dte/migrations.zig");
const parse = @import("dte/parse.zig");
const project = @import("dte/project.zig");
const protocol = @import("dte/protocol.zig");
const route_table = @import("dte/route_table.zig");
const tables_check = @import("dte/tables_check.zig");
const tables_file = @import("dte/tables.zig");
const tables_testing = @import("tables_testing.zig");
const FuzzArgs = @import("fuzz_lib.zig").FuzzArgs;

const Copy = tables_testing.Copy;
const Operation = tables_file.Operation;
const Status = tables_file.Status;
const Tables = tables_file.Tables;

const log = std.log.scoped(.fuzz);

/// Every refusal there is, to count them by.
const refusals: [refusals_count]tables_check.Refusal = made: {
    var made: [refusals_count]tables_check.Refusal = undefined;
    for (@typeInfo(tables_check.Refusal).error_set.?, &made) |refusal, *target| {
        target.* = @field(tables_check.Refusal, refusal.name);
    }
    break :made made;
};
const refusals_count = @typeInfo(tables_check.Refusal).error_set.?.len;

/// What a change is made to: a table of the project, or a part of one.
const Target = enum {
    operation,
    status_name,
    route,
    prefetch_spec,
    prefetch_keys,
    operation_statuses,
    live_operation,
    worker_timeout,
    worker_failure,
    worker_operations,
    cron_interval,
    engine_page,
    file,
    schema,
    size,
    length,
    flag,
    grown,
};

/// A number near what is valid, at an edge of the type, or any.
fn number_random(prng: *PRNG, comptime Int: type, near: u64) Int {
    const most = std.math.maxInt(Int);
    const around: Int = @intCast(@min(near, most));
    return switch (prng.chances(.{ .under = 6, .near = 3, .edge = 1, .any = 1 })) {
        .under => prng.int_inclusive(Int, around),
        .near => (around -| 1) +| prng.int_inclusive(Int, 2),
        .edge => if (prng.boolean()) 0 else most,
        .any => prng.int(Int),
    };
}

fn operation_random(prng: *PRNG, copy: *const Copy) Operation {
    const part = [_]Operation{
        copy.worker, copy.worker_second, copy.named_first, copy.named,
        copy.cron,   copy.failure,       copy.page,        copy.native,
    };
    if (prng.boolean()) return part[prng.index(part)];
    return @enumFromInt(number_random(prng, protocol.OperationValue, copy.operations.len));
}

/// A text of a length near `size_max`, or short, of any bytes or of letters.
fn text_random(prng: *PRNG, copy: *Copy, size_max: u32) ![]const u8 {
    const size = if (prng.boolean())
        prng.int_inclusive(u32, 12)
    else
        number_random(prng, u32, size_max) % (2 * size_max + 1);
    const text = try copy.arena.alloc(u8, size);
    if (prng.boolean()) prng.fill(text) else {
        for (text) |*byte| byte.* = "abc/:."[prng.index("abc/:.")];
    }
    return text;
}

/// An entry of `list` becomes another of its entries.
fn entry_copied(prng: *PRNG, list: anytype) void {
    if (list.len == 0) return;
    list[prng.index(list)] = list[prng.index(list)];
}

fn change(prng: *PRNG, copy: *Copy) !void {
    const value = @intFromEnum(operation_random(prng, copy)) % copy.operations.len;
    switch (prng.enum_uniform(Target)) {
        .operation => try operation_change(prng, copy, &copy.operations[value]),
        .status_name => {
            const name = &copy.status_names[prng.index(copy.status_names)];
            name.* = try text_random(prng, copy, 4);
        },
        .route => try route_change(prng, copy),
        .prefetch_spec => try spec_change(prng, copy, value),
        .prefetch_keys => copy.prefetch_keys[value] = try keys_random(prng, copy),
        .operation_statuses => {
            const count = number_random(prng, u32, protocol.operation_statuses_max) % 200;
            const statuses = try copy.arena.alloc(Status, if (prng.boolean()) count else 2);
            for (statuses) |*status| {
                status.* = if (prng.boolean())
                    .ok
                else
                    @enumFromInt(number_random(prng, u16, copy.status_names.len));
            }
            copy.operation_statuses[value] = statuses;
        },
        .live_operation => if (prng.boolean()) {
            copy.live_operations[value] = prng.boolean();
        } else {
            // A cron that reads, so that nothing else is wrong with it.
            copy.said(copy.cron).mutation = false;
            copy.live_operations[@intFromEnum(copy.cron)] = true;
        },
        .worker_timeout => copy.worker_timeouts_ms[value] = if (prng.boolean())
            null
        else
            time_random(prng, protocol.worker_timeout_min_ms, protocol.worker_timeout_max_ms),
        .worker_failure => copy.worker_failures[value] = if (prng.boolean())
            null
        else
            operation_random(prng, copy),
        .worker_operations => try worker_operations_change(prng, copy, value),
        .cron_interval => copy.cron_intervals_ms[value] = if (prng.boolean())
            null
        else
            time_random(prng, protocol.cron_interval_min_ms, protocol.cron_interval_max_ms),
        .engine_page => copy.engine_pages[value] = prng.boolean(),
        .file => try file_change(prng, copy),
        .schema => try schema_change(prng, copy),
        .size => size_change(prng, copy),
        .length => length_change(prng, copy),
        .flag => flag_change(prng, copy),
        .grown => try grown_change(prng, copy),
    }
}

/// Near either end of the range, and whole ticks as often as not.
fn time_random(prng: *PRNG, least: u32, most: u32) u32 {
    const near = number_random(prng, u32, if (prng.boolean()) least else most);
    return if (prng.boolean()) near -| near % constants.tick_ms else near;
}

fn operation_change(prng: *PRNG, copy: *Copy, operation: *tables_file.OperationSaid) !void {
    switch (prng.chances(.{
        .exists = 1,
        .native = 1,
        .mutation = 1,
        .worker = 1,
        .name = 1,
        .copied = 1,
    })) {
        .exists => operation.exists = prng.boolean(),
        .native => operation.native = prng.boolean(),
        .mutation => operation.mutation = prng.boolean(),
        .worker => operation.worker = prng.boolean(),
        .name => operation.name = try text_random(prng, copy, protocol.operation_name_max),
        .copied => entry_copied(prng, copy.operations),
    }
    // What is said of an operation is in the checksum: without this nearly
    // every change would be refused by it and none of the rest reached.
    registry_set(copy);
}

/// The checksum of the operations as they are, where they have one.
fn registry_set(copy: *Copy) void {
    for (copy.operations) |*operation| {
        if (operation.exists and operation.name.len == 0) return;
        if (operation.name.len > protocol.operation_name_max) return;
    }
    if (copy.operations.len > protocol.operations_max + 1) return;
    copy.tables.registry_checksum = tables_check.registry_checksum(copy.operations);
}

fn route_change(prng: *PRNG, copy: *Copy) !void {
    const route = if (prng.boolean())
        &copy.routes[copy.page_route]
    else
        &copy.routes[prng.index(copy.routes)];
    switch (prng.chances(.{ .operation = 3, .method = 2, .pattern = 3, .taken = 2, .query = 1 })) {
        .operation => route.operation = operation_random(prng, copy),
        .method => route.method = prng.enum_uniform(http.Method),
        // Another route's, whatever its method: the two may meet.
        .taken => route.pattern = copy.routes[prng.index(copy.routes)].pattern,
        .pattern => {
            const text = try text_random(prng, copy, protocol.route_pattern_max);
            route.pattern = if (prng.boolean()) text else pattern: {
                break :pattern try std.fmt.allocPrint(copy.arena, "/{s}", .{text});
            };
        },
        .query => {
            const names = try copy.arena.alloc([]const u8, prng.int_inclusive(u32, 6));
            @memset(names, "q");
            route.query_params = names;
        },
    }
}

fn keys_random(prng: *PRNG, copy: *Copy) ![]const []const u8 {
    const count = number_random(prng, u32, protocol.queries_max) % (2 * protocol.queries_max);
    const keys = try copy.arena.alloc([]const u8, count);
    // Valid ones, and then as often as not one that is not.
    for (keys, 0..) |*key, index| key.* = try std.fmt.allocPrint(copy.arena, "k{d}", .{index});
    if (prng.boolean() or count == 0) return keys;
    if (prng.boolean()) entry_copied(prng, keys) else {
        keys[prng.index(keys)] = try text_random(prng, copy, protocol.prefetch_key_max);
    }
    return keys;
}

fn spec_change(prng: *PRNG, copy: *Copy, value: usize) !void {
    const operation: Operation = @enumFromInt(value);
    try copy.query_set(operation, prng.enum_uniform(project.ParamSource));
    var query = copy.prefetch_specs[value].?.queries[0];
    switch (prng.chances(.{ .none = 3, .sql = 2, .params = 2, .key = 1, .keys = 1 })) {
        .none => {},
        .sql => query.sql = try text_random(prng, copy, protocol.sql_max),
        .params => {
            const count = number_random(prng, u32, protocol.parameters_max) % 1000;
            const params = try copy.arena.alloc(project.ParamSpec, count);
            @memset(params, query.params[0]);
            query.params = params;
        },
        .key => query.key = try text_random(prng, copy, protocol.prefetch_key_max),
        .keys => copy.prefetch_keys[value] = try keys_random(prng, copy),
    }
    try copy.queries_set(operation, &.{query});
}

fn worker_operations_change(prng: *PRNG, copy: *Copy, value: usize) !void {
    const count = if (prng.boolean()) prng.int_inclusive(u32, 3) else prng.int_inclusive(u32, 40);
    const named = try copy.arena.alloc(Operation, count);
    for (named) |*operation| operation.* = operation_random(prng, copy);
    if (prng.boolean()) std.mem.sort(Operation, named, {}, operation_before);
    const worker = if (prng.boolean()) @intFromEnum(copy.worker) else value;
    copy.worker_operations[worker % copy.worker_operations.len] = named;
}

fn operation_before(_: void, a: Operation, b: Operation) bool {
    return @intFromEnum(a) < @intFromEnum(b);
}

fn file_change(prng: *PRNG, copy: *Copy) !void {
    const file = &copy.files[prng.index(copy.files)];
    switch (prng.chances(.{
        .path = 2,
        .content_type = 2,
        .digest = 1,
        .bytes = 1,
        .copied = 1,
        .many = 1,
        .more = 1,
        .prefix = 1,
        .engine_zero = 1,
    })) {
        .path => file.path = if (prng.boolean())
            try text_random(prng, copy, files.path_size_max)
        else
            try std.fmt.allocPrint(copy.arena, "{s}{s}", .{
                file.path, try text_random(prng, copy, files.path_size_max),
            }),
        .content_type => {
            file.content_type = try text_random(prng, copy, files.content_type_size_max);
        },
        .digest => file.digest = prng.int(u128),
        .bytes => file.bytes = zeros[0 .. number_random(prng, u32, files.file_size_max) %
            (zeros.len + 1)],
        .copied => entry_copied(prng, copy.files),
        .many => {
            // Their sizes together are on either side of the most.
            const count = prng.range_inclusive(u32, 2, 6);
            const served = try copy.arena.alloc(files.File, count + 1);
            for (served[0..count], 0..) |*target, index| {
                target.* = copy.files[tables_testing.file_first];
                target.digest = 0;
                target.path = try std.fmt.allocPrint(copy.arena, "/assets/{d}.{s}.js", .{
                    index, files.digest_hex(0),
                });
                target.bytes = zeros[0..files.file_size_max];
            }
            served[count] = copy.files[tables_testing.file_engine];
            copy.tables.files = served;
        },
        .more => {
            const count = files.files_max - 1 + prng.int_inclusive(u32, 2);
            const served = try copy.arena.alloc(files.File, count);
            for (served[0 .. count - 1], 0..) |*target, index| {
                target.* = copy.files[tables_testing.file_first];
                target.path = try std.fmt.allocPrint(copy.arena, "/assets/{d:0>4}.{s}.js", .{
                    index, files.digest_hex(target.digest),
                });
            }
            served[count - 1] = copy.files[tables_testing.file_engine];
            copy.tables.files = served;
        },
        // Before the others in the order, and right but for where it is.
        .prefix => {
            copy.files[0].path = try std.fmt.allocPrint(copy.arena, "/a.{s}.js", .{
                files.digest_hex(copy.files[0].digest),
            });
        },
        // The address an engine's file has where there is no build.
        .engine_zero => {
            const engine = &copy.files[tables_testing.file_engine];
            engine.digest = 0;
            engine.path = try copy.arena.dupe(u8, &files.engine_path(0));
            if (prng.boolean()) copy.tables.engine_build = 0;
            if (prng.boolean()) @memset(copy.engine_pages, false);
        },
    }
}

/// Bytes of files and of SQL, which nothing reads: one past the largest.
var zeros: [files.file_size_max + 1]u8 = @splat(0);

fn schema_change(prng: *PRNG, copy: *Copy) !void {
    const schema = &copy.tables.schema;
    const sql = zeros[0 .. number_random(prng, u32, migrations.file_size_max) % (zeros.len + 1)];
    if (prng.chance(PRNG.ratio(1, 3))) {
        schema.sql = sql;
        return;
    }
    const count = if (prng.chance(PRNG.ratio(1, 10)))
        number_random(prng, u32, migrations.migrations_max) % 1100
    else
        prng.int_inclusive(u32, 3);
    const list = try copy.arena.alloc(migrations.Migration, count);
    for (list, 1..) |*migration, number| {
        migration.* = .{
            .number = @intCast(number),
            .name = "0001_initial.sql",
            .sql = "SELECT 1;",
            .digest = 0,
        };
    }
    schema.migrations = list;
    if (count == 0) return;
    const migration = &list[prng.index(list)];
    switch (prng.chances(.{ .none = 2, .number = 1, .name = 1, .sql = 1 })) {
        .none => {},
        .number => migration.number = number_random(prng, u16, count),
        .name => migration.name = try text_random(prng, copy, migrations.name_size_max),
        .sql => migration.sql = if (prng.boolean()) "" else sql,
    }
}

fn size_change(prng: *PRNG, copy: *Copy) void {
    const near: u32 = if (prng.boolean()) http.body_max_floor else http.body_max_ceiling;
    switch (prng.chances(.{ .request = 2, .route = 2, .checksum = 1, .engine = 1 })) {
        .request => copy.tables.request_body_max = number_random(prng, u32, near),
        .route => copy.tables.route_body_max = number_random(prng, u32, near),
        .checksum => copy.tables.registry_checksum = prng.int(u32),
        .engine => copy.tables.engine_build = if (prng.boolean()) 0 else prng.int(u128),
    }
}

/// The lists of the tables that a server walks or indexes.
const Length = enum {
    operations,
    status_names,
    routes,
    prefetch_specs,
    prefetch_keys,
    operation_statuses,
    live_operations,
    worker_timeouts_ms,
    worker_failures,
    worker_operations,
    cron_intervals_ms,
    engine_pages,
    files,
};

/// One table is shorter than it was, or as long.
fn length_change(prng: *PRNG, copy: *Copy) void {
    switch (prng.enum_uniform(Length)) {
        inline else => |length| {
            const list = &@field(copy.tables, @tagName(length));
            list.* = list.*[0 .. number_random(prng, u32, list.len) % (list.len + 1)];
        },
    }
}

fn flag_change(prng: *PRNG, copy: *Copy) void {
    const tables = &copy.tables;
    switch (prng.chances(.{
        .pack = 1,
        .pack_delete = 1,
        .assets = 1,
        .learned = 2,
        .engine = 1,
    })) {
        .pack => tables.uses_pack = prng.boolean(),
        .pack_delete => tables.uses_pack_delete = prng.boolean(),
        .assets => tables.development_assets = if (prng.boolean()) "assets" else null,
        .engine => tables.development_engine = if (prng.boolean()) prng.boolean() else null,
        // A build of `kissly dev`, valid but for what else is changed.
        .learned => {
            tables.development_engine = true;
            tables.development_assets = if (prng.chance(PRNG.ratio(1, 4))) null else "assets";
            tables.engine_build = 0;
            tables.files = copy.files[0..tables_testing.file_engine];
        },
    }
}

/// More of one kind, about as many as there may be.
fn grown_change(prng: *PRNG, copy: *Copy) !void {
    // Grown already, perhaps to the most: once is enough.
    if (copy.operations.len > tables_file.get().operations.len) return;
    switch (prng.chances(.{
        .absent = 2,
        .operations = 2,
        .statuses = 2,
        .workers = 2,
        .crons = 2,
        .routes = 2,
    })) {
        .absent => try copy.grow(copy.operations.len + prng.range_inclusive(u32, 1, 3)),
        .operations => {
            const most = protocol.operations_max + 1 - copy.operations.len;
            _ = try copy.operations_add(most - 1 + prng.int_inclusive(usize, 2));
        },
        .statuses => {
            const count = protocol.statuses_max + prng.int_inclusive(u32, 2);
            const names = try copy.arena.alloc([]const u8, count);
            for (names, 0..) |*name, index| {
                name.* = copy.status_names[@min(index, copy.status_names.len - 1)];
            }
            copy.status_names = names;
            copy.tables.status_names = names;
        },
        .workers => {
            const first = try copy.operations_add(
                protocol.workers_max - 3 + prng.int_inclusive(usize, 2),
            );
            for (copy.operations[first..], first..) |*operation, value| {
                operation.worker = true;
                copy.worker_timeouts_ms[value] = protocol.worker_timeout_min_ms;
                copy.worker_failures[value] = copy.failure;
            }
        },
        .crons => {
            const first = try copy.operations_add(
                protocol.crons_max - 2 + prng.int_inclusive(usize, 2),
            );
            @memset(copy.cron_intervals_ms[first..], protocol.cron_interval_min_ms);
        },
        .routes => {
            const count = protocol.operations_max - 1 + prng.int_inclusive(u32, 2);
            const routes = try copy.arena.alloc(tables_file.Route, count);
            for (routes, 0..) |*route, index| {
                route.* = copy.routes[index % copy.routes.len];
                // Addresses of its own, for as many as there may be.
                if (index < copy.routes.len) continue;
                route.pattern = try std.fmt.allocPrint(copy.arena, "/r{d}/:id", .{index});
            }
            copy.routes = routes;
            copy.tables.routes = routes;
        },
    }
    registry_set(copy);
}

// =====================================================================
// What tables that passed are relied on for, said again
// =====================================================================

fn verify(tables: *const Tables) void {
    const count = tables.operations.len;
    assert(count >= 1);
    assert(count - 1 <= protocol.operations_max);
    inline for (.{
        "prefetch_specs",  "prefetch_keys",     "operation_statuses", "live_operations",
        "worker_failures", "worker_operations", "worker_timeouts_ms", "cron_intervals_ms",
        "engine_pages",
    }) |name| {
        assert(@field(tables, name).len == count);
    }
    assert(std.mem.eql(u8, tables.operations[0].name, "root"));
    assert(std.mem.eql(u8, tables.status_names[1], "ok"));
    assert(tables.status_names.len - 1 <= protocol.statuses_max);
    // The sidecar of this project states this checksum in READY.
    assert(tables.registry_checksum == registry_checksum_of(tables));

    assert(tables.request_body_max >= http.body_max_floor);
    assert(tables.request_body_max <= std.math.maxInt(u16));
    assert(tables.route_body_max > 0);
    assert(tables.route_body_max <= std.math.maxInt(u16));
    if (tables.uses_pack_delete) assert(tables.uses_pack);
    if (tables.development_engine != null) {
        assert(tables.engine_build == 0);
        assert(tables.development_assets != null);
    }

    var kinds: Kinds = .{};
    for (0..count) |value| verify_operation(tables, value, &kinds);
    assert(kinds.workers <= protocol.workers_max);
    assert(kinds.crons <= protocol.crons_max);
    verify_routes(tables, kinds.workers > 0);
    verify_files(tables);
    verify_schema(&tables.schema);
}

const Kinds = struct { workers: u32 = 0, crons: u32 = 0 };

fn registry_checksum_of(tables: *const Tables) u32 {
    var entries: [protocol.operations_max + 1]protocol.RegistryEntry = undefined;
    var count: usize = 0;
    for (tables.operations, 0..) |*operation, value| {
        if (!operation.exists) continue;
        entries[count] = .{ .name = operation.name, .value = @intCast(value) };
        count += 1;
    }
    return protocol.registry_checksum_entries(entries[0..count]);
}

/// How many routes name the operation, by a GET and by another method.
fn routes_of(tables: *const Tables, value: usize) struct { get: u32, other: u32 } {
    var get: u32 = 0;
    var other: u32 = 0;
    for (tables.routes) |*route| {
        if (@intFromEnum(route.operation) != value) continue;
        if (route.method == .get) get += 1 else other += 1;
    }
    return .{ .get = get, .other = other };
}

fn verify_operation(tables: *const Tables, value: usize, kinds: *Kinds) void {
    const operation = &tables.operations[value];
    const live = tables.live_operations[value];
    const page = tables.engine_pages[value];
    const cron_ms = tables.cron_intervals_ms[value];
    const some = operation.exists and value != 0;
    if (!some) {
        assert(!operation.worker);
        assert(!operation.mutation);
        assert(!live);
        assert(!page);
        assert(cron_ms == null);
    }
    if (operation.exists) {
        assert(operation.name.len >= 1);
        assert(operation.name.len <= std.math.maxInt(u8));
    } else assert(operation.name.len == 0);

    if (operation.worker) kinds.workers += 1;
    verify_worker(tables, value);
    if (cron_ms) |interval_ms| {
        kinds.crons += 1;
        assert(!operation.worker);
        assert(interval_ms / constants.tick_ms >= 1);
        assert(interval_ms % constants.tick_ms == 0);
        assert(interval_ms >= protocol.cron_interval_min_ms);
        assert(interval_ms <= protocol.cron_interval_max_ms);
    }
    if (live or page) {
        const routed = routes_of(tables, value);
        assert(routed.get > 0);
        assert(!operation.native);
        assert(!operation.worker);
        if (live) assert(routed.other == 0);
        if (live) assert(!operation.mutation);
        if (live) assert(cron_ms == null);
        if (page) assert(tables.engine_build != 0 or tables.development_engine.?);
    }
    verify_statuses(tables, value);
    verify_prefetch(tables, value);
}

fn verify_statuses(tables: *const Tables, value: usize) void {
    const operation = &tables.operations[value];
    // Of a number no operation has, no handle answers.
    if (!operation.exists) return;
    const statuses = tables.operation_statuses[value];
    if (operation.worker) assert(statuses.len == 0);
    assert(statuses.len <= protocol.operation_statuses_max);
    var seen = [_]u32{0} ** (protocol.statuses_max + 1);
    for (statuses) |status| {
        const name = tables.status_names[@intFromEnum(status)];
        assert(name.len > 0);
        seen[@intFromEnum(status)] += 1;
        assert(seen[@intFromEnum(status)] == 1);
    }
    if (statuses.len > 0) assert(seen[@intFromEnum(Status.ok)] == 1);
}

fn verify_prefetch(tables: *const Tables, value: usize) void {
    const keys = tables.prefetch_keys[value];
    assert(keys.len <= protocol.queries_max);
    for (keys, 0..) |key, index| {
        assert(key.len >= 1);
        assert(key.len <= std.math.maxInt(u8));
        for (keys[index + 1 ..]) |later| assert(!std.mem.eql(u8, key, later));
    }
    const spec = tables.prefetch_specs[value] orelse return;
    assert(spec.queries.len == keys.len);
    for (spec.queries, keys) |*query, key| {
        assert(std.mem.eql(u8, query.key, key));
        assert(query.sql.len >= 1);
        assert(query.sql.len <= protocol.sql_max);
        assert(query.params.len <= std.math.maxInt(u8));
        if (tables.cron_intervals_ms[value] == null) continue;
        for (query.params) |*parameter| {
            assert(parameter.source == .now or parameter.source == .literal_int);
        }
    }
}

fn verify_worker(tables: *const Tables, value: usize) void {
    const worker = tables.operations[value].worker;
    const named = tables.worker_operations[value];
    assert((tables.worker_timeouts_ms[value] != null) == worker);
    assert((tables.worker_failures[value] != null) == worker);
    if (!worker) {
        assert(named.len == 0);
        return;
    }
    const timeout_ms = tables.worker_timeouts_ms[value].?;
    assert(timeout_ms >= protocol.worker_timeout_min_ms);
    assert(timeout_ms <= protocol.worker_timeout_max_ms);
    assert(timeout_ms % constants.tick_ms == 0);
    verify_submitted(tables, tables.worker_failures[value].?);

    assert(named.len <= protocol.worker_operations_max);
    for (named, 0..) |target, index| {
        verify_submitted(tables, target);
        for (named[0..index]) |earlier| {
            assert(@intFromEnum(earlier) < @intFromEnum(target));
        }
        for (tables.worker_failures) |failure| assert(failure != target);
    }
}

/// An operation the framework submits for a run.
fn verify_submitted(tables: *const Tables, target: Operation) void {
    const value = @intFromEnum(target);
    assert(value != 0);
    const operation = &tables.operations[value];
    assert(operation.exists);
    assert(operation.mutation);
    assert(!operation.worker);
    assert(!tables.live_operations[value]);
    assert(tables.cron_intervals_ms[value] == null);
}

fn verify_routes(tables: *const Tables, workers: bool) void {
    assert(tables.routes.len <= protocol.operations_max);
    const body_max = if (workers)
        @max(tables.route_body_max, protocol.worker_failure_body_max)
    else
        tables.route_body_max;
    for (tables.routes, 0..) |*route, index| {
        for (tables.routes[0..index]) |*other| {
            if (other.method != route.method) continue;
            assert(route_table.overlap(other.pattern, route.pattern) != .same);
        }
        const value = @intFromEnum(route.operation);
        assert(value != 0);
        const operation = &tables.operations[value];
        assert(operation.exists);
        assert(!operation.worker);
        assert(tables.cron_intervals_ms[value] == null);
        if (!operation.native) assert(body_max >= tables.request_body_max);

        // As the routes' index cuts a pattern into segments.
        assert(route.pattern.len <= protocol.route_pattern_max);
        assert(route.pattern[0] == '/');
        var parameters: usize = route.query_params.len;
        if (route.pattern.len > 1) {
            var segments = std.mem.splitScalar(u8, route.pattern[1..], '/');
            while (segments.next()) |segment| {
                assert(segment.len > 0);
                if (segment[0] == ':') parameters += 1;
            }
        }
        assert(parameters <= parse.max_route_params);
    }
}

fn verify_files(tables: *const Tables) void {
    assert(tables.files.len <= files.files_max);
    var assets_size: u64 = 0;
    var engine: ?usize = null;
    for (tables.files, 0..) |*file, index| {
        // The lookup of a request's path gives this file and no other.
        assert(files.find(tables.files, file.path) == file);
        assert(file.path.len <= files.path_size_max);
        for (file.path) |byte| {
            assert(byte > ' ');
            assert(byte < 0x7f);
            assert(byte != '"' and byte != '<' and byte != '?' and byte != '%');
        }
        var header: [files.header_size_max]u8 = undefined;
        assert(files.header_write(&header, file, true) > 0);
        for (file.content_type) |byte| assert(byte >= ' ' and byte < 0x7f);
        if (std.mem.startsWith(u8, file.path, "/engine-")) {
            assert(engine == null);
            engine = index;
            assert(file.digest == tables.engine_build);
        } else {
            assert(std.mem.startsWith(u8, file.path, "/assets/"));
            assets_size += file.bytes.len;
        }
    }
    assert((engine != null) == (tables.engine_build != 0));
    assert(assets_size <= files.files_size_max);
}

fn verify_schema(schema: *const migrations.Schema) void {
    assert((schema.sql.len > 0) == (schema.migrations.len > 0));
    assert(schema.sql.len <= migrations.file_size_max);
    assert(schema.migrations.len <= migrations.migrations_max);
    for (schema.migrations, 0..) |*migration, index| {
        assert(migration.number == index + 1);
        // Four digits are read of it.
        _ = migrations.name_number(migration.name);
        assert(migration.sql.len > 0);
        assert(migration.sql.len <= migrations.file_size_max);
    }
}

pub fn main(gpa: std.mem.Allocator, args: FuzzArgs) !void {
    const events_max = args.events_max orelse 100_000;
    var prng = PRNG.from_seed(args.seed);
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    var passed: u64 = 0;
    var passed_changed: u64 = 0;
    var refused = [_]u64{0} ** refusals_count;
    for (0..events_max) |_| {
        _ = arena_state.reset(.retain_capacity);
        var copy = try Copy.init(arena_state.allocator(), tables_file.get());
        const changes = prng.int_inclusive(u32, 3);
        for (0..changes) |_| try change(&prng, &copy);

        var said: tables_check.Said = .{};
        if (tables_check.check(&copy.tables, &said)) |_| {
            assert(said.sentence().len == 0);
            verify(&copy.tables);
            passed += 1;
            if (changes > 0) passed_changed += 1;
        } else |refusal| {
            assert(changes > 0);
            assert(said.sentence().len > 0);
            // None is cut by the room for it.
            assert(said.sentence().len < tables_check.sentence_size_max);
            refused[std.mem.indexOfScalar(tables_check.Refusal, &refusals, refusal).?] += 1;
        }
    }
    log.info("tables check: {d} passed, {d} of them changed, each refusal {d} times or more", .{
        passed, passed_changed, std.mem.min(u64, &refused),
    });
    var unseen: u32 = 0;
    for (refusals, refused) |refusal, count| {
        if (count > 0) continue;
        log.info("not refused once: {s}", .{@errorName(refusal)});
        unseen += 1;
    }
    if (events_max < 2_000) return;
    assert(passed_changed > events_max / 20);
    assert(passed < events_max - events_max / 4);
    // The rarest comes some four times in 20,000 events.
    if (events_max >= 100_000) assert(unseen == 0);
}
