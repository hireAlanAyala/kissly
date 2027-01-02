//! Every check of a project's tables (`tables.zig`), as one function.
//!
//! The build writes the tables and refuses a mistake at the developer's
//! line. This holds the tables to the same rules whoever wrote them, and is
//! what everything that reads a table relies on. Every command makes it first
//! (`src/tables_refusal.zig`), and a test has the compiler make it too, on
//! the project that is compiled into it.
//!
//! - **It trusts nothing of the contents.** A table is as long as it says
//!   and its texts are memory: the compiler made them. Each length is
//!   checked before the table is walked by another's, and each number before
//!   it is an index. Broken tables end in a refusal, never in a panic.
//! - **It is pure**: no memory of its own but the stack, no system call, and
//!   nothing the compiler cannot run.
//! - **One refusal, one name.** The first found is said. The order is what
//!   makes that safe: what a check relies on was checked before it, in
//!   `check`'s order.
//!
//! The sentences were the compiler's, word for word, where it had one: until
//! 2027-01-02 these checks were made of the project file as it was compiled.
//! A text in them that is longer than any valid one is cut.

const std = @import("std");
const assert = std.debug.assert;

const constants = @import("constants.zig");
const files = @import("files.zig");
const http = @import("http.zig");
const migrations = @import("migrations.zig");
const parse = @import("parse.zig");
const protocol = @import("protocol.zig");
const route_table = @import("route_table.zig");
const tables_file = @import("tables.zig");

const Operation = tables_file.Operation;
const OperationSaid = tables_file.OperationSaid;
const Tables = tables_file.Tables;

/// Why tables are refused: one name for each rule.
pub const Refusal = error{
    // The operations, the statuses and the tables' lengths.
    OperationsNone,
    OperationsMany,
    OperationRoot,
    OperationLast,
    OperationNameSize,
    OperationAbsent,
    StatusesMany,
    StatusOk,
    EntryMissing,
    EntryExtra,
    RegistryChecksum,

    // The limits of a body, and the routes.
    RequestBodyMax,
    RouteBodyMax,
    RoutesMany,
    RouteOperation,
    RoutePatternSize,
    RoutePattern,
    RouteParametersMany,
    RouteWorker,
    RoutesShared,
    RouteBodySidecar,

    // What a prefetch asks, and what a handle answers.
    PrefetchKeysMany,
    PrefetchKeySize,
    PrefetchKeyTwice,
    PrefetchKeysCount,
    PrefetchKeyOther,
    PrefetchSqlNone,
    PrefetchSqlSize,
    PrefetchParametersMany,
    StatusesWorker,
    OperationStatusesMany,
    StatusUnknown,
    StatusTwice,
    StatusesWithoutOk,

    // Workers, and what the framework submits for them.
    WorkerTimeoutGiven,
    WorkerTimeoutRange,
    WorkerTimeoutTicks,
    WorkersMany,
    WorkerFailureGiven,
    WorkerOperationsAbsent,
    WorkerOperationsGiven,
    WorkerOperationsMany,
    WorkerOperationsOrder,
    WorkerOperationFailure,
    WorkerTargetUnknown,
    WorkerTargetRoot,
    WorkerTargetWorker,
    WorkerTargetCron,
    WorkerTargetLive,
    WorkerTargetRead,

    // Crons.
    CronAbsent,
    CronWorker,
    CronIntervalRange,
    CronIntervalTicks,
    CronParameter,
    CronRoute,
    CronsMany,

    // Live operations, and the pages of the engine.
    LiveRouteMethod,
    LiveAbsent,
    LiveWorker,
    LiveMutation,
    LiveCron,
    LiveRouteNone,
    LiveNative,
    EnginePageWithoutEngine,
    EnginePageAbsent,
    EnginePageWorker,
    EnginePageRouteNone,
    EnginePageNative,

    // The files it serves.
    FilesMany,
    FileAddressSize,
    FileAddressByte,
    FilesOrder,
    FileSize,
    FileTypeNone,
    FileTypeSize,
    FileTypeByte,
    FileDigest,
    FilePrefix,
    EngineFileAddress,
    FilesSize,
    EngineFileWithoutBuild,
    EngineFileNone,

    // The database's tables.
    MigrationsMany,
    SchemaSize,
    SchemaAlone,
    MigrationNumber,
    MigrationName,
    MigrationNone,
    MigrationSize,

    // What the build turned on.
    PackDeleteAlone,
    DevelopmentEngineBuild,
    DevelopmentAssets,
};

/// The most bytes of one text of the tables in a sentence. What it bounds:
/// the sentence. Why 256: every valid name, key, pattern and address is
/// shorter or as long, so only one that is refused for its length is cut.
const text_shown_max = 256;

comptime {
    assert(protocol.operation_name_max <= text_shown_max);
    assert(protocol.prefetch_key_max <= text_shown_max);
    assert(protocol.route_pattern_max <= text_shown_max);
    assert(files.path_size_max <= text_shown_max);
    assert(migrations.name_size_max <= text_shown_max);
}

/// The most bytes of a sentence: two texts of the tables, and the words and
/// numbers around them, which are under 200.
pub const sentence_size_max = 2 * text_shown_max + 256;

/// What a refusal says to a person, in memory the caller gives.
pub const Said = struct {
    buffer: [sentence_size_max]u8 = undefined,
    len: u32 = 0,

    pub fn sentence(said: *const Said) []const u8 {
        assert(said.len <= sentence_size_max);
        return said.buffer[0..said.len];
    }
};

/// Whether each operation has something, by its number.
const Marks = [protocol.operations_max + 1]bool;

/// The first rule `tables` break, said in `said`; nothing when they keep
/// them all. Everything a table's reader may rely on is held here.
pub fn check(tables: *const Tables, said: *Said) Refusal!void {
    said.len = 0;
    // First what every other check indexes by, or puts in a sentence.
    try check_operations(tables, said);
    try check_statuses(tables, said);
    try check_entries(tables, said);
    try check_registry(tables, said);

    try check_body_limits(tables, said);
    try check_routes(tables, said);
    try check_routes_apart(tables, said);
    try check_route_bodies(tables, said);
    try check_prefetch_keys(tables, said);
    try check_prefetch_specs(tables, said);
    try check_operation_statuses(tables, said);
    try check_worker_timeouts(tables, said);
    try check_worker_failures(tables, said);
    try check_worker_operations(tables, said);
    try check_crons(tables, said);
    try check_cron_routes(tables, said);
    try check_live_operations(tables, said);
    try check_development(tables, said);
    try check_engine_pages(tables, said);
    try check_files(tables, said);
    try check_schema(tables, said);
    try check_migrations(tables, said);
    assert(said.len == 0);
}

fn refuse(
    said: *Said,
    refusal: Refusal,
    comptime format: []const u8,
    arguments: anytype,
) Refusal {
    assert(said.len == 0);
    // A sentence past the room would be cut and not lost; the fuzzer holds
    // that none is.
    const text = std.fmt.bufPrint(&said.buffer, format, arguments) catch &said.buffer;
    said.len = @intCast(text.len);
    assert(said.len > 0);
    return refusal;
}

/// A text of the tables as a sentence holds it.
fn shown(text: []const u8) []const u8 {
    return text[0..@min(text.len, text_shown_max)];
}

/// The operation a number stands for. Null for `root`, which stands for
/// none, and for a number no operation has.
fn operation_of(tables: *const Tables, value: usize) ?*const OperationSaid {
    if (value == @intFromEnum(Operation.root)) return null;
    if (value >= tables.operations.len) return null;
    const operation = &tables.operations[value];
    return if (operation.exists) operation else null;
}

// =====================================================================
// The operations, the statuses and the tables' lengths
// =====================================================================

fn check_operations(tables: *const Tables, said: *Said) Refusal!void {
    const operations = tables.operations;
    if (operations.len == 0) {
        return refuse(said, error.OperationsNone, "the project has no operations, " ++
            "not even root, which stands for none", .{});
    }
    // `root` is not counted. A number whose action is gone is: it is never
    // given to another (`protocol.operations_max`).
    if (operations.len > protocol.operations_max + 1) {
        return refuse(said, error.OperationsMany, "{d} operations, the most is {d}", .{
            operations.len - 1, protocol.operations_max,
        });
    }
    for (operations, 0..) |*operation, value| {
        try check_operation(operation, value, said);
    }
    const root = &operations[0];
    const root_is = root.exists and std.mem.eql(u8, root.name, "root");
    if (!root_is or root.worker or root.mutation) {
        return refuse(said, error.OperationRoot, "operation 0 is not root, which stands for " ++
            "no operation: no worker and no mutation", .{});
    }
    // So that a table too short always lacks an operation's entry.
    if (!operations[operations.len - 1].exists) {
        return refuse(said, error.OperationLast, "the last entry of the operations, {d}, " ++
            "is a number no operation has", .{operations.len - 1});
    }
}

fn check_operation(operation: *const OperationSaid, value: usize, said: *Said) Refusal!void {
    assert(value <= protocol.operations_max);
    if (!operation.exists) {
        const kind = operation.native or operation.mutation or operation.worker;
        if (kind or operation.name.len > 0) {
            return refuse(said, error.OperationAbsent, "no operation has the number {d}, " ++
                "and something is said of it", .{value});
        }
        return;
    }
    // The failure page shows a name whole, and the registry's checksum
    // writes its length in a byte.
    if (operation.name.len == 0 or operation.name.len > protocol.operation_name_max) {
        return refuse(said, error.OperationNameSize, "operation {d} has a name of {d} bytes, " ++
            "not 1 to {d}", .{ value, operation.name.len, protocol.operation_name_max });
    }
}

fn check_statuses(tables: *const Tables, said: *Said) Refusal!void {
    const names = tables.status_names;
    // Number 0 is no status's.
    if (names.len > protocol.statuses_max + 1) {
        return refuse(said, error.StatusesMany, "{d} statuses, the most is {d}", .{
            names.len - 1, protocol.statuses_max,
        });
    }
    const ok = @intFromEnum(tables_file.Status.ok);
    if (names.len <= ok or !std.mem.eql(u8, names[ok], "ok")) {
        return refuse(said, error.StatusOk, "status {d} is not ok", .{ok});
    }
}

/// Each table by operation has an entry for each number, and no more.
fn check_entries(tables: *const Tables, said: *Said) Refusal!void {
    const operations = tables.operations;
    const by_operation = [_]struct { []const u8, usize }{
        .{ "prefetch_specs", tables.prefetch_specs.len },
        .{ "prefetch_keys", tables.prefetch_keys.len },
        .{ "operation_statuses", tables.operation_statuses.len },
        .{ "live_operations", tables.live_operations.len },
        .{ "worker_timeouts_ms", tables.worker_timeouts_ms.len },
        .{ "worker_failures", tables.worker_failures.len },
        .{ "worker_operations", tables.worker_operations.len },
        .{ "cron_intervals_ms", tables.cron_intervals_ms.len },
        .{ "engine_pages", tables.engine_pages.len },
    };
    for (by_operation) |table| {
        const name, const entries_count = table;
        if (entries_count > operations.len) {
            return refuse(said, error.EntryExtra, "{s} has {d} entries, and the operations " ++
                "are {d}", .{ name, entries_count, operations.len });
        }
        for (operations[entries_count..]) |*operation| {
            if (!operation.exists) continue;
            return refuse(said, error.EntryMissing, "operation {s} has no entry in {s}", .{
                operation.name, name,
            });
        }
        // The last operation exists (`check_operations`), so a shorter
        // table was refused.
        assert(entries_count == operations.len);
    }
}

/// The checksum of the operations, as `protocol.registry_checksum` makes it
/// of an enum: their numbers ascending, each with its name.
pub fn registry_checksum(operations: []const OperationSaid) u32 {
    assert(operations.len > 0);
    assert(operations.len <= protocol.operations_max + 1);
    var crc = std.hash.Crc32.init();
    for (operations, 0..) |*operation, value| {
        if (!operation.exists) continue;
        protocol.registry_checksum_update(&crc, operation.name, @intCast(value));
    }
    return crc.final();
}

fn check_registry(tables: *const Tables, said: *Said) Refusal!void {
    const checksum = registry_checksum(tables.operations);
    if (tables.registry_checksum != checksum) {
        return refuse(said, error.RegistryChecksum, "registry_checksum is 0x{x:0>8}, and " ++
            "the operations' is 0x{x:0>8}", .{ tables.registry_checksum, checksum });
    }
}

// =====================================================================
// The limits of a body, and the routes
// =====================================================================

fn check_body_limits(tables: *const Tables, said: *Said) Refusal!void {
    if (tables.request_body_max < http.body_max_floor or
        tables.request_body_max > http.body_max_ceiling)
    {
        return refuse(said, error.RequestBodyMax, "request_body_max is {d}, the range is " ++
            "{d} to {d}", .{ tables.request_body_max, http.body_max_floor, http.body_max_ceiling });
    }
    // A Zig project's is the size of its largest body, which may be under
    // the floor. Its length goes on the wire in two bytes.
    if (tables.route_body_max == 0 or tables.route_body_max > http.body_max_ceiling) {
        return refuse(said, error.RouteBodyMax, "body_max is {d}, the range is 1 to {d}", .{
            tables.route_body_max, http.body_max_ceiling,
        });
    }
}

fn check_routes(tables: *const Tables, said: *Said) Refusal!void {
    if (tables.routes.len > protocol.operations_max) {
        return refuse(said, error.RoutesMany, "{d} routes, the most is {d}", .{
            tables.routes.len, protocol.operations_max,
        });
    }
    for (tables.routes) |*route| try check_route(tables, route, said);
}

fn check_route(tables: *const Tables, route: *const tables_file.Route, said: *Said) Refusal!void {
    const pattern = route.pattern;
    if (pattern.len > protocol.route_pattern_max) {
        return refuse(said, error.RoutePatternSize, "route {s} is {d} bytes, the most is {d}", .{
            shown(pattern), pattern.len, protocol.route_pattern_max,
        });
    }
    if (!pattern_valid(pattern)) {
        return refuse(said, error.RoutePattern, "route {s} is not a path: it begins with a " ++
            "slash, and something stands between two and after the last", .{pattern});
    }
    // Every colon is counted, as the compiler does: one inside fixed text
    // makes no parameter, and takes a place all the same.
    const parameters_count = std.mem.count(u8, pattern, ":") + route.query_params.len;
    if (parameters_count > parse.max_route_params) {
        return refuse(said, error.RouteParametersMany, "route {s} has too many params " ++
            "(path + query)", .{pattern});
    }
    const value = @intFromEnum(route.operation);
    const operation = operation_of(tables, value) orelse {
        return refuse(said, error.RouteOperation, "route {s} names operation {d}, and the " ++
            "project has none of that number", .{ pattern, value });
    };
    if (operation.worker) {
        return refuse(said, error.RouteWorker, "route {s} names .{s}, a worker action", .{
            pattern, operation.name,
        });
    }
}

/// What the routes' index takes apart: "/" alone, or segments that each have
/// a slash before them and are not empty.
fn pattern_valid(pattern: []const u8) bool {
    if (pattern.len == 0 or pattern[0] != '/') return false;
    if (pattern.len == 1) return true;
    if (pattern[pattern.len - 1] == '/') return false;
    return std.mem.indexOf(u8, pattern, "//") == null;
}

/// The places routes are remembered in, by what their addresses are. Twice
/// as many as there can be routes, so that one always stays free and a search
/// ends at it, and a power of two, which a hash is cut to.
const routes_places_count = 2048;

comptime {
    assert(routes_places_count >= 2 * protocol.operations_max);
    assert(std.math.isPowerOfTwo(routes_places_count));
}

/// Two routes of one method that take the same addresses: no request would
/// reach the second, and the routes' index (`route_table.zig`) has no place
/// for it. In one pass, a route held only against those whose addresses hash
/// as its own do.
fn check_routes_apart(tables: *const Tables, said: *Said) Refusal!void {
    assert(tables.routes.len <= protocol.operations_max);
    var places: [routes_places_count]?u16 = @splat(null);
    for (tables.routes, 0..) |*route, index| {
        var place = route_hash(route) % routes_places_count;
        for (0..routes_places_count) |_| {
            const other = &tables.routes[places[place] orelse break];
            if (other.method == route.method and
                route_table.overlap(other.pattern, route.pattern) == .same)
            {
                return refuse(said, error.RoutesShared, "two routes take the same addresses: " ++
                    "{s} and {s}", .{ other.pattern, route.pattern });
            }
            place = (place + 1) % routes_places_count;
        } else unreachable; // More places than routes.
        assert(places[place] == null);
        places[place] = @intCast(index);
    }
}

/// The same for two routes that take the same addresses: a parameter takes
/// them whatever it is called.
fn route_hash(route: *const tables_file.Route) usize {
    assert(route.pattern[0] == '/');
    var hash = std.hash.Fnv1a_64.init();
    hash.update(&.{@intFromEnum(route.method)});
    var segments = std.mem.splitScalar(u8, route.pattern[1..], '/');
    while (segments.next()) |segment| {
        hash.update("/");
        const parameter = segment.len > 0 and segment[0] == ':';
        hash.update(if (parameter) ":" else segment);
    }
    return @truncate(hash.final());
}

/// A sidecar handler's `route` is given the request's body in the message:
/// every body the parser takes has to fit in one.
fn check_route_bodies(tables: *const Tables, said: *Said) Refusal!void {
    // As `body_max` in `src/app.zig`: a project with a worker has room for
    // the body of its failure operation.
    const workers = for (tables.worker_timeouts_ms) |timeout_ms| {
        if (timeout_ms != null) break true;
    } else false;
    const body_max = if (workers)
        @max(tables.route_body_max, protocol.worker_failure_body_max)
    else
        tables.route_body_max;
    assert(body_max > 0);
    assert(body_max <= http.body_max_ceiling);
    if (body_max >= tables.request_body_max) return;
    for (tables.routes) |*route| {
        const operation = &tables.operations[@intFromEnum(route.operation)];
        assert(operation.exists);
        if (operation.native) continue;
        return refuse(said, error.RouteBodySidecar, "body_max ({d}) is less than " ++
            "request_body_max ({d}), and .{s} is a sidecar handler's: its request's body is " ++
            "its message's", .{ body_max, tables.request_body_max, operation.name });
    }
}

// =====================================================================
// What a prefetch asks, and what a handle answers
// =====================================================================

/// The names of an operation's queries, and that the queries the server runs
/// itself are those, in that order: a CALL's rows are read by them.
fn check_prefetch_keys(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.prefetch_keys, tables.prefetch_specs, 0..) |keys, spec_maybe, value| {
        if (keys.len > protocol.queries_max) {
            return refuse(said, error.PrefetchKeysMany, "value {d}: {d} prefetch keys, the " ++
                "limit is {d}", .{ value, keys.len, protocol.queries_max });
        }
        for (keys, 0..) |key, index| {
            if (key.len == 0 or key.len > protocol.prefetch_key_max) {
                return refuse(said, error.PrefetchKeySize, "value {d}: prefetch key {d} is " ++
                    "{d} bytes, not 1 to 255", .{ value, index, key.len });
            }
            for (keys[0..index]) |earlier| {
                if (!std.mem.eql(u8, earlier, key)) continue;
                return refuse(said, error.PrefetchKeyTwice, "value {d}: prefetch key " ++
                    "\"{s}\" twice", .{ value, key });
            }
        }
        const spec = spec_maybe orelse continue;
        if (spec.queries.len != keys.len) {
            return refuse(said, error.PrefetchKeysCount, "value {d}: the server runs {d} " ++
                "queries, and its prefetch keys are {d}", .{ value, spec.queries.len, keys.len });
        }
        for (spec.queries, keys) |*query, key| {
            if (std.mem.eql(u8, query.key, key)) continue;
            return refuse(said, error.PrefetchKeyOther, "value {d}: the server's query is " ++
                "named \"{s}\" and its key \"{s}\"", .{ value, shown(query.key), key });
        }
    }
}

/// The queries the server runs itself: `Storage.prepare_raw` asserts these
/// sizes. How many there are is checked with their keys.
fn check_prefetch_specs(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.prefetch_specs, 0..) |spec_maybe, value| {
        const spec = spec_maybe orelse continue;
        assert(spec.queries.len <= protocol.queries_max);
        for (spec.queries) |*query| {
            if (query.sql.len == 0) {
                return refuse(said, error.PrefetchSqlNone, "operation {d}: a prefetch query " ++
                    "has no SQL", .{value});
            }
            if (query.sql.len > protocol.sql_max) {
                return refuse(said, error.PrefetchSqlSize, "operation {d}: a prefetch query's " ++
                    "SQL is {d} bytes, the limit is {d}", .{
                    value, query.sql.len, protocol.sql_max,
                });
            }
            if (query.params.len > protocol.parameters_max) {
                return refuse(said, error.PrefetchParametersMany, "operation {d}: a prefetch " ++
                    "query has {d} parameters, the limit is {d}", .{
                    value, query.params.len, protocol.parameters_max,
                });
            }
        }
    }
}

fn check_operation_statuses(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.operations, tables.operation_statuses) |*operation, statuses| {
        if (!operation.exists) continue;
        if (statuses.len == 0) continue;
        if (operation.worker) {
            return refuse(said, error.StatusesWorker, "worker {s} has statuses, and no " ++
                "handle", .{operation.name});
        }
        if (statuses.len > protocol.operation_statuses_max) {
            return refuse(said, error.OperationStatusesMany, "operation {s} has {d} statuses, " ++
                "the most is {d}", .{
                operation.name, statuses.len, protocol.operation_statuses_max,
            });
        }
        var ok = false;
        for (statuses, 0..) |status, index| {
            const value = @intFromEnum(status);
            if (value >= tables.status_names.len or tables.status_names[value].len == 0) {
                return refuse(said, error.StatusUnknown, "operation {s} has status {d}, and " ++
                    "the project has none of that number", .{ operation.name, value });
            }
            for (statuses[0..index]) |earlier| {
                if (earlier != status) continue;
                return refuse(said, error.StatusTwice, "operation {s} has a status twice", .{
                    operation.name,
                });
            }
            if (status == .ok) ok = true;
        }
        if (!ok) {
            return refuse(said, error.StatusesWithoutOk, "operation {s}'s statuses do not " ++
                "hold ok", .{operation.name});
        }
    }
}

// =====================================================================
// Workers, and what the framework submits for them
// =====================================================================

fn check_worker_timeouts(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.operations, tables.worker_timeouts_ms, 0..) |*operation, timeout_maybe, value| {
        if (operation.worker != (timeout_maybe != null)) {
            return refuse(said, error.WorkerTimeoutGiven, "operation {d}: a timeout is given " ++
                "to a worker, and only to one", .{value});
        }
        const timeout_ms = timeout_maybe orelse continue;
        assert(operation.exists);
        if (timeout_ms < protocol.worker_timeout_min_ms or
            timeout_ms > protocol.worker_timeout_max_ms)
        {
            return refuse(said, error.WorkerTimeoutRange, "operation {d}: a worker's timeout " ++
                "is {d} ms, the range is {d} to {d}", .{
                value,                          timeout_ms,
                protocol.worker_timeout_min_ms, protocol.worker_timeout_max_ms,
            });
        }
        if (timeout_ms % constants.tick_ms != 0) {
            return refuse(said, error.WorkerTimeoutTicks, "operation {d}: a worker's timeout " ++
                "is {d} ms, not a whole number of ticks", .{ value, timeout_ms });
        }
    }
}

/// A worker has a failure operation and nothing else does, as with its
/// timeout: so the two tables that say which operations are workers agree.
fn check_worker_failures(tables: *const Tables, said: *Said) Refusal!void {
    var workers_count: u32 = 0;
    for (tables.operations, tables.worker_failures, 0..) |*operation, failure_maybe, value| {
        if (operation.worker != (failure_maybe != null)) {
            return refuse(said, error.WorkerFailureGiven, "operation {d}: every worker has a " ++
                "failure operation, and only a worker does", .{value});
        }
        const failure = failure_maybe orelse continue;
        workers_count += 1;
        try check_worker_target(tables, operation, failure, said);
    }
    assert(workers_count <= tables.operations.len);
    if (workers_count > protocol.workers_max) {
        return refuse(said, error.WorkersMany, "{d} workers, the most is {d}", .{
            workers_count, protocol.workers_max,
        });
    }
}

fn check_worker_operations(tables: *const Tables, said: *Said) Refusal!void {
    var failures: Marks = @splat(false);
    for (tables.worker_failures) |failure_maybe| {
        if (failure_maybe) |failure| failures[@intFromEnum(failure)] = true;
    }
    for (tables.worker_operations, 0..) |named, value| {
        if (named.len == 0) continue;
        const worker = operation_of(tables, value) orelse {
            return refuse(said, error.WorkerOperationsAbsent, "value {d}: no operation has " ++
                "it, and it names operations", .{value});
        };
        if (!worker.worker) {
            return refuse(said, error.WorkerOperationsGiven, "operation {s} names operations, " ++
                "and only a worker does", .{worker.name});
        }
        if (named.len > protocol.worker_operations_max) {
            return refuse(said, error.WorkerOperationsMany, "worker {s} names {d} operations, " ++
                "the most is {d}", .{ worker.name, named.len, protocol.worker_operations_max });
        }
        for (named, 0..) |target, index| {
            try check_worker_target(tables, worker, target, said);
            // To fail, a worker throws, and the framework submits that one.
            // So the log says of an entry which of the two it was.
            if (failures[@intFromEnum(target)]) {
                return refuse(said, error.WorkerOperationFailure, "action {s} is named by a " ++
                    "worker and is a worker's failure action: to fail, a worker throws", .{
                    tables.operations[@intFromEnum(target)].name,
                });
            }
            if (index == 0) continue;
            if (@intFromEnum(named[index - 1]) >= @intFromEnum(target)) {
                return refuse(said, error.WorkerOperationsOrder, "worker {s}: the operations " ++
                    "it names are not in value order, each once", .{worker.name});
            }
        }
    }
}

/// What the framework submits for a run of `worker`, its failure operation
/// or one it names, against what it can submit: an operation whose commit
/// is in the log with the end of the run. That it is not live follows from
/// its being a mutation, and is checked all the same: a page that is sent
/// again would run the operation again.
fn check_worker_target(
    tables: *const Tables,
    worker: *const OperationSaid,
    target: Operation,
    said: *Said,
) Refusal!void {
    assert(worker.exists);
    assert(worker.worker);
    const value = @intFromEnum(target);
    if (target == .root) {
        return refuse(said, error.WorkerTargetRoot, "worker {s} names root, the root, which " ++
            "is no operation", .{worker.name});
    }
    const operation = operation_of(tables, value) orelse {
        return refuse(said, error.WorkerTargetUnknown, "worker {s} names operation {d}, and " ++
            "the project has none of that number", .{ worker.name, value });
    };
    const format = "worker {s} names {s}, ";
    const names = .{ worker.name, operation.name };
    if (operation.worker) {
        return refuse(said, error.WorkerTargetWorker, format ++ "a worker", names);
    }
    if (tables.cron_intervals_ms[value] != null) {
        return refuse(said, error.WorkerTargetCron, format ++ "a cron", names);
    }
    if (tables.live_operations[value]) {
        return refuse(said, error.WorkerTargetLive, format ++ "which is live", names);
    }
    if (!operation.mutation) {
        return refuse(said, error.WorkerTargetRead, format ++ "which is not a mutation", names);
    }
}

// =====================================================================
// Crons
// =====================================================================

fn check_crons(tables: *const Tables, said: *Said) Refusal!void {
    var crons_count: u32 = 0;
    for (tables.cron_intervals_ms, 0..) |interval_maybe, value| {
        const interval_ms = interval_maybe orelse continue;
        crons_count += 1;
        const cron = operation_of(tables, value) orelse {
            return refuse(said, error.CronAbsent, "value {d}: an interval is given to no " ++
                "operation", .{value});
        };
        if (cron.worker) {
            return refuse(said, error.CronWorker, "operation {s} is a worker and a cron", .{
                cron.name,
            });
        }
        if (interval_ms < protocol.cron_interval_min_ms or
            interval_ms > protocol.cron_interval_max_ms)
        {
            return refuse(said, error.CronIntervalRange, "operation {s}: a cron's interval is " ++
                "{d} ms, the range is {d} to {d}", .{
                cron.name,                     interval_ms,
                protocol.cron_interval_min_ms, protocol.cron_interval_max_ms,
            });
        }
        if (interval_ms % constants.tick_ms != 0) {
            return refuse(said, error.CronIntervalTicks, "operation {s}: a cron's interval is " ++
                "{d} ms, not a whole number of ticks", .{ cron.name, interval_ms });
        }
        try check_cron_parameters(tables, value, said);
    }
    if (crons_count > protocol.crons_max) {
        return refuse(said, error.CronsMany, "{d} crons, the most is {d}", .{
            crons_count, protocol.crons_max,
        });
    }
}

/// The queries the server runs for a cron itself can be run without a
/// request.
fn check_cron_parameters(tables: *const Tables, value: usize, said: *Said) Refusal!void {
    assert(tables.cron_intervals_ms[value] != null);
    const spec = tables.prefetch_specs[value] orelse return;
    for (spec.queries) |*query| {
        for (query.params) |*parameter| {
            switch (parameter.source) {
                .now, .literal_int => {},
                else => return refuse(said, error.CronParameter, "cron {s}: a prefetch " ++
                    "parameter from .{s}; a cron has no request, only the operation's time " ++
                    "and numbers", .{ tables.operations[value].name, @tagName(parameter.source) }),
            }
        }
    }
}

fn check_cron_routes(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.routes) |*route| {
        const value = @intFromEnum(route.operation);
        if (tables.cron_intervals_ms[value] == null) continue;
        return refuse(said, error.CronRoute, "route {s} names .{s}, a cron: a cron has no " ++
            "request", .{ route.pattern, tables.operations[value].name });
    }
}

// =====================================================================
// Live operations, and the pages of the engine
// =====================================================================

/// The operations a GET's route names.
fn routed_by_get(tables: *const Tables) Marks {
    var routed: Marks = @splat(false);
    for (tables.routes) |*route| {
        if (route.method == .get) routed[@intFromEnum(route.operation)] = true;
    }
    assert(!routed[@intFromEnum(Operation.root)]);
    return routed;
}

fn check_live_operations(tables: *const Tables, said: *Said) Refusal!void {
    for (tables.routes) |*route| {
        const value = @intFromEnum(route.operation);
        if (!tables.live_operations[value] or route.method == .get) continue;
        return refuse(said, error.LiveRouteMethod, "route {s} names .{s}, which is live, and " ++
            "is not a GET", .{ route.pattern, tables.operations[value].name });
    }
    const routed = routed_by_get(tables);
    for (tables.live_operations, 0..) |live, value| {
        if (!live) continue;
        const operation = operation_of(tables, value) orelse {
            return refuse(said, error.LiveAbsent, "value {d}: no operation has it, and it is " ++
                "live", .{value});
        };
        const name = operation.name;
        if (operation.worker) {
            return refuse(said, error.LiveWorker, "operation {s} is a worker and live", .{name});
        }
        if (operation.mutation) {
            return refuse(said, error.LiveMutation, "operation {s} is a mutation and live: " ++
                "only a read is", .{name});
        }
        if (tables.cron_intervals_ms[value] != null) {
            return refuse(said, error.LiveCron, "operation {s} is a cron and live", .{name});
        }
        if (!routed[value]) {
            return refuse(said, error.LiveRouteNone, "operation {s} is live and has no " ++
                "route", .{name});
        }
        // Ours, for now. A stream's first render is answered where a
        // sidecar's page is (`server.zig`, `stream_first_render_end`), and
        // its re-renders are dispatched as a sidecar's request; a Zig
        // handler's page is rendered elsewhere, and no project has one that
        // is live (`docs/plans/todo.md`, "Live updates").
        if (operation.native) {
            return refuse(said, error.LiveNative, "action {s} is live and has a Zig handler: " ++
                "only a sidecar's action can be live", .{name});
        }
    }
}

/// A build of `kissly dev` learns its engine's build, and has its files in a
/// folder.
fn check_development(tables: *const Tables, said: *Said) Refusal!void {
    if (tables.uses_pack_delete and !tables.uses_pack) {
        return refuse(said, error.PackDeleteAlone, "uses_pack_delete is true and uses_pack " ++
            "is not: who deletes packed files packs them", .{});
    }
    if (tables.development_engine == null) return;
    if (tables.engine_build != 0) {
        return refuse(said, error.DevelopmentEngineBuild, "the project has " ++
            "development_engine, whose server learns the engine's build, and an engine_build", .{});
    }
    if (tables.development_assets == null) {
        return refuse(said, error.DevelopmentAssets, "the project has development_engine and " ++
            "no development_assets, the folder its files are in", .{});
    }
}

fn check_engine_pages(tables: *const Tables, said: *Said) Refusal!void {
    const engine = tables.development_engine orelse (tables.engine_build != 0);
    const routed = routed_by_get(tables);
    for (tables.engine_pages, 0..) |page, value| {
        if (!page) continue;
        if (!engine) {
            return refuse(said, error.EnginePageWithoutEngine, "value {d} is a page of the " ++
                "engine, and the project has no engine_build", .{value});
        }
        const operation = operation_of(tables, value) orelse {
            return refuse(said, error.EnginePageAbsent, "value {d}: no operation has it, and " ++
                "it is a page of the engine", .{value});
        };
        const name = operation.name;
        if (operation.worker) {
            return refuse(said, error.EnginePageWorker, "operation {s} is a worker and a page " ++
                "of the engine", .{name});
        }
        if (!routed[value]) {
            return refuse(said, error.EnginePageRouteNone, "operation {s} is a page of the " ++
                "engine and no GET route names it", .{name});
        }
        // A Zig handler's render makes no list, which the engine's page is.
        if (operation.native) {
            return refuse(said, error.EnginePageNative, "action {s} is a page of the engine " ++
                "and has a Zig handler: only a sidecar's action renders a list", .{name});
        }
    }
}

// =====================================================================
// The files it serves
// =====================================================================

fn check_files(tables: *const Tables, said: *Said) Refusal!void {
    if (tables.files.len > files.files_max) {
        return refuse(said, error.FilesMany, "the project has {d} files to serve, and the " ++
            "most is {d}", .{ tables.files.len, files.files_max });
    }
    var engines_count: u32 = 0;
    var assets_size: u64 = 0;
    for (tables.files, 0..) |*file, index| {
        try check_file(file, said);
        if (index > 0 and !std.mem.lessThan(u8, tables.files[index - 1].path, file.path)) {
            return refuse(said, error.FilesOrder, "the files are not sorted by address, or " ++
                "one is there twice: {s}", .{file.path});
        }
        if (std.mem.startsWith(u8, file.path, files.engine_prefix)) {
            engines_count += 1;
            const path = files.engine_path(tables.engine_build);
            if (file.digest != tables.engine_build or !std.mem.eql(u8, file.path, &path)) {
                return refuse(said, error.EngineFileAddress, "the engine's file is not at the " ++
                    "address of the project's engine_build: {s}", .{file.path});
            }
        } else if (std.mem.startsWith(u8, file.path, files.assets_prefix)) {
            assets_size += file.bytes.len;
        } else {
            return refuse(said, error.FilePrefix, "a file is served under {s} or {s}: {s}", .{
                files.engine_prefix, files.assets_prefix, file.path,
            });
        }
    }
    if (assets_size > files.files_size_max) {
        return refuse(said, error.FilesSize, "the project's files are {d} bytes in all, and " ++
            "the most is {d}", .{ assets_size, files.files_size_max });
    }
    if (tables.engine_build == 0 and engines_count != 0) {
        return refuse(said, error.EngineFileWithoutBuild, "the project has the engine's file " ++
            "and no engine_build", .{});
    }
    if (tables.engine_build != 0 and engines_count != 1) {
        return refuse(said, error.EngineFileNone, "the project has an engine_build and not " ++
            "the engine's file", .{});
    }
}

/// One file by itself. That its bytes give its digest is `files.verify`'s.
fn check_file(file: *const files.File, said: *Said) Refusal!void {
    const path = file.path;
    if (path.len > files.path_size_max) {
        return refuse(said, error.FileAddressSize, "the address of a file is too long: {s}", .{
            shown(path),
        });
    }
    for (path) |byte| {
        if (files.path_char(byte)) continue;
        return refuse(said, error.FileAddressByte, "a file's address holds a byte that is not " ++
            "a letter, a digit or one of / . _ - : {s}", .{path});
    }
    if (file.bytes.len > files.file_size_max) {
        return refuse(said, error.FileSize, "{s} is {d} bytes, and a file is at most {d}", .{
            path, file.bytes.len, files.file_size_max,
        });
    }
    if (file.content_type.len == 0) {
        return refuse(said, error.FileTypeNone, "no content type: {s}", .{path});
    }
    if (file.content_type.len > files.content_type_size_max) {
        return refuse(said, error.FileTypeSize, "a content type of {d} bytes, and the most is " ++
            "{d}: {s}", .{ file.content_type.len, files.content_type_size_max, path });
    }
    for (file.content_type) |byte| {
        if (byte >= ' ' and byte <= '~') continue;
        return refuse(said, error.FileTypeByte, "a content type that is not printable ASCII: " ++
            "{s}", .{path});
    }
    if (std.mem.indexOf(u8, path, &files.digest_hex(file.digest)) == null) {
        return refuse(said, error.FileDigest, "the address does not hold the file's digest: " ++
            "{s}", .{path});
    }
}

// =====================================================================
// The database's tables
// =====================================================================

fn check_schema(tables: *const Tables, said: *Said) Refusal!void {
    const schema = &tables.schema;
    if (schema.migrations.len > migrations.migrations_max) {
        return refuse(said, error.MigrationsMany, "{d} migrations, the most is {d}", .{
            schema.migrations.len, migrations.migrations_max,
        });
    }
    if (schema.sql.len > migrations.file_size_max) {
        return refuse(said, error.SchemaSize, "schema.sql is {d} bytes, the most is {d}", .{
            schema.sql.len, migrations.file_size_max,
        });
    }
    // The build proved that the two make the same tables.
    if ((schema.sql.len == 0) != (schema.migrations.len == 0)) {
        return refuse(said, error.SchemaAlone, "schema.sql is {d} bytes, and the migrations " ++
            "are {d}: a project has both, or neither", .{
            schema.sql.len, schema.migrations.len,
        });
    }
}

fn check_migrations(tables: *const Tables, said: *Said) Refusal!void {
    assert(tables.schema.migrations.len <= migrations.migrations_max);
    for (tables.schema.migrations, 1..) |*migration, number| {
        if (migration.number != number) {
            return refuse(said, error.MigrationNumber, "migration {d} has the number {d}: " ++
                "they are numbered from 1, in order", .{ number, migration.number });
        }
        if (!migrations.name_valid(migration.name)) {
            return refuse(said, error.MigrationName, "migration {d} is named {s}, which is " ++
                "not like 0001_add_weight.sql", .{ number, shown(migration.name) });
        }
        if (migration.sql.len == 0) {
            return refuse(said, error.MigrationNone, "{s} is empty", .{migration.name});
        }
        if (migration.sql.len > migrations.file_size_max) {
            return refuse(said, error.MigrationSize, "{s} is {d} bytes, the most is {d}", .{
                migration.name, migration.sql.len, migrations.file_size_max,
            });
        }
    }
}
