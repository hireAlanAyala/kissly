//! App — the domain binding consumed by the framework.
//!
//! Provides types, functions, and constants that the framework's ServerType
//! calls at comptime. The framework never switches on Operation — it reads
//! response fields and calls these functions.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const protocol = @import("dte/protocol.zig");
const state_machine = @import("state_machine.zig");
const http = @import("dte/http.zig");
const auth = @import("dte/auth.zig");
const constants = @import("dte/constants.zig");
const marks = @import("dte/marks.zig");
const PRNG = @import("stdx").PRNG;

const log = marks.wrap_log(std.log.scoped(.app));

// Everything below is derived from the project: the module the build
// names `project`, whose root gives the scanner's generated names and,
// optionally, a body limit and a schema. Nothing here knows which
// project it is.
const project = @import("project");
const project_shapes = @import("dte/project.zig");
const route_table = @import("dte/route_table.zig");
const tables_file = @import("dte/tables.zig");
const framework_files = @import("dte/files.zig");
const migrations = @import("dte/migrations.zig");
const fw_message = @import("dte/message.zig");
const SqliteStorageType = @import("dte/storage.zig").SqliteStorageType;
const fw_worker = @import("dte/worker.zig");
const native = @import("native.zig");

/// An operation and a status are numbers, in every program and for every
/// project. What they are called and which kind they are is in the linked
/// tables. The project's own enums are met in two places: below, where the
/// compiler reads the project file, and in `native.zig`, where a Zig handler
/// is called.
pub const Operation = tables_file.Operation;
pub const Status = tables_file.Status;

/// The project's tables as data, which this program is linked with. Nothing
/// may be read of them before they are checked (`tables_refusal.zig`), which
/// is the first thing a command does.
pub fn tables() *const tables_file.Tables {
    return tables_file.get();
}

// Until the framework is compiled with no project, only the names and the
// kinds of the operations and statuses are read from the linked tables. What
// else is below is read from the project file by the compiler, turned into
// numbers, and is the same as the tables have (`tables_linked_test.zig`).

// =====================================================================
// The operations and statuses, as data
//
// The framework asks these, and never the compiler, what an operation or
// a status is called, which there are, and how many: the types are
// numbers, which a server compiled for no project can hold, and the
// answers are in the project's tables. A module that knows no `App` is
// given one, or whatever else answers the same questions
// (`project_shapes.EnumOperationsType`, for a test's own operations).
// Only what is compiled with a project's Zig handlers asks the project's
// types (`native.zig`).
// =====================================================================

/// An operation's name, as `operations.json` has it.
pub fn operation_name(operation: Operation) []const u8 {
    return operation.said().name;
}

/// A status's name, which is what crosses the wire.
pub fn status_name(status: Status) []const u8 {
    const name = tables().status_names[@intFromEnum(status)];
    assert(name.len > 0);
    return name;
}

/// The operation whose number is `value`, of the bytes of a frame, a log
/// or a record; null when the project has none.
pub fn operation_from_value(value: protocol.OperationValue) ?Operation {
    if (value >= operation_values_end()) return null;
    if (!tables().operations[value].exists) return null;
    return @enumFromInt(value);
}

/// The operation of that name; null when the project has none.
pub fn operation_from_name(name: []const u8) ?Operation {
    // A number no operation has is named by the empty text.
    if (name.len == 0) return null;
    for (tables().operations, 0..) |*said, value| {
        if (std.mem.eql(u8, said.name, name)) return @enumFromInt(value);
    }
    return null;
}

/// The operations there are, `root` first, in the order of their values.
pub fn operations() OperationsIterator {
    return .{};
}

/// An iterator, and not a list: the tables have a place for each number, and
/// an operation that is gone leaves its own empty.
pub const OperationsIterator = struct {
    value: u32 = 0,

    pub fn next(iterator: *OperationsIterator) ?Operation {
        const said = tables().operations;
        while (iterator.value < said.len) {
            const value: protocol.OperationValue = @intCast(iterator.value);
            iterator.value += 1;
            if (said[value].exists) return @enumFromInt(value);
        }
        return null;
    }
};

/// The statuses there are, in the order of their values.
pub fn statuses() StatusesIterator {
    return .{};
}

pub const StatusesIterator = struct {
    value: u32 = 0,

    pub fn next(iterator: *StatusesIterator) ?Status {
        const names = tables().status_names;
        while (iterator.value < names.len) {
            const value: u16 = @intCast(iterator.value);
            iterator.value += 1;
            if (names[value].len > 0) return @enumFromInt(value);
        }
        return null;
    }
};

/// One past the highest value an operation has: the length of a table by
/// value, which may have places no operation has the value of.
pub fn operation_values_end() u32 {
    return @intCast(tables().operations.len);
}

/// One past the highest value a status has, as `operation_values_end`.
pub fn status_values_end() u32 {
    return @intCast(tables().status_names.len);
}

/// Whether the operation has a Zig handler, compiled into the server.
pub fn operation_is_native(operation: Operation) bool {
    return operation.said().native;
}

/// Whether the operation is a sidecar's: every one that is not native,
/// `root` among them.
pub fn operation_is_sidecar(operation: Operation) bool {
    return !operation_is_native(operation);
}

/// A list of the project's operations or statuses as the framework's
/// numbers, made by the compiler.
fn numbers(comptime Number: type, comptime list: anytype) []const Number {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        var made: [list.len]Number = undefined;
        for (list, &made) |item, *target| target.* = @enumFromInt(@intFromEnum(item));
        const final = made;
        return &final;
    }
}

/// `numbers`, of a table that has such a list for each operation.
fn numbers_by_operation(
    comptime Number: type,
    comptime table: anytype,
) [table.len][]const Number {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        var made: [table.len][]const Number = undefined;
        for (table, &made) |list, *target| target.* = numbers(Number, list);
        return made;
    }
}

/// The most bytes of an HTTP request's body the server reads. A longer
/// body is not read: its request is answered that it is too large, with
/// this limit (`connection_refusal.zig`). The project's, if it
/// declares one (a TypeScript project's `body_max` in `.framework`
/// declares both limits), else the framework's default, 4,096.
///
/// What raising it costs: every connection's receive buffer holds a
/// request's headers and a body of this size whole
/// (`http.recv_buf_size`), so each byte of it is a byte per connection:
/// 128 bytes over `constants.connections_max` (128). At the ceiling a
/// receive buffer is 73,727 bytes, 9.0 MiB over 128 connections, where
/// the default's is 12,288 (1.5 MiB).
pub const request_body_max: u32 = if (@hasDecl(project, "request_body_max"))
    project.request_body_max
else
    http.body_max;

/// The project's body limit: the largest body a route returns, and,
/// with no worker, the largest a `Message` carries. A project with Zig
/// handlers gives the size of its largest body type. For a sidecar handler the
/// body is the request's own bytes on one trip and the JSON its `route`
/// returned on two: without a limit of its own it is the request body
/// limit. A two-trip route body over it is refused, and the request
/// fails (`parse_route_result` in `sidecar_answer.zig`); the
/// SDK refuses the same at the `route` that returned it.
///
/// What raising it costs: each pipeline slot holds a message
/// (`pipeline_slots_max` of them), a byte per byte; and a handle_render
/// CALL's room for rows loses a byte per byte
/// (`sidecar_dispatch.HandleRenderType`: 247,832 bytes at the default,
/// 186,393 at the ceiling).
pub const route_body_max: u32 = if (@hasDecl(project, "body_max"))
    project.body_max
else
    request_body_max;

/// The largest body a `Message` carries: the project's limit, or, for a
/// project with a worker, the body of a worker's failure operation if
/// that is larger (`protocol.worker_failure_body_max`: the dispatched
/// data, the worker's name and how it ended, and what its run named).
/// The framework keeps that room itself, so that no project changes a
/// setting for it (the owner, 2026-12-23). An operation a worker names
/// is given the worker's data, up to `worker_result_max`, which is less.
pub const body_max: u32 = if (has_workers)
    @max(route_body_max, protocol.worker_failure_body_max)
else
    route_body_max;

comptime {
    // The range of the request body limit (`http.body_max_floor` and
    // `http.body_max_ceiling`; the CLI refuses a `body_max` in
    // `.framework` outside it, naming the range).
    // The ceiling: every body length on the wire is two bytes (a CALL's
    // body_len, a route result's), so a longer body could not be sent
    // to a sidecar.
    // The floor: a smaller limit saves at most 3 KiB a connection (the
    // receive buffer's 8 KiB of headers stay), under 400 KiB over 128
    // connections, and refuses ordinary forms; a limit that low is far
    // more likely a slip (40 for 4,000) than a wish.
    assert(request_body_max >= http.body_max_floor);
    assert(request_body_max <= http.body_max_ceiling);
    // A message body is never empty, and its length goes on the wire in
    // two bytes. A native project's is the size of its largest body
    // type, which may be below the floor (the shop's is 672).
    assert(body_max > 0);
    assert(body_max <= http.body_max_ceiling);
    // On one trip the server hands a sidecar handler's `route` the
    // request's body in the message (`try_dispatch_1rt_slot` in
    // `server.zig`): every body the parser accepts must fit it. A
    // project that routes a request to a sidecar handler has a message
    // body at least as long as a request's.
    @setEvalBranchQuota(project_shapes.branches_max);
    for (routes_said) |route| {
        if (native.dispatch.is_sidecar_operation(route.operation) and
            body_max < request_body_max)
        {
            @compileError(std.fmt.comptimePrint(
                "body_max ({d}) is less than request_body_max ({d}), and " ++
                    ".{s} is a sidecar handler's: its request's body is its message's",
                .{ body_max, request_body_max, @tagName(route.operation) },
            ));
        }
    }
}

/// The request as the framework carries it. What type its body has is the
/// project's Zig handlers' to know, and nobody else reads one: `native.zig`
/// has the message they are given.
pub const Message = fw_message.MessageType(Operation, body_max, struct {});
pub const SessionChange = fw_message.SessionChange;
pub const Identity = fw_message.Identity;
pub const PipelineResponse = fw_message.PipelineResponseType(Status);

pub const PrefetchCache = native.PrefetchCache;

pub const Route = project_shapes.RouteType(Operation);

/// The route table: method and pattern to operation, most specific
/// first (the first match is the winner).
pub const routes: []const Route = routes: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [routes_said.len]Route = undefined;
    for (routes_said, &made) |route, *target| target.* = .{
        .operation = @enumFromInt(@intFromEnum(route.operation)),
        .method = route.method,
        .pattern = route.pattern,
        .query_params = route.query_params,
    };
    const final = made;
    break :routes &final;
};

/// The route table as the project file has it, for what the compiler checks.
const routes_said = project.routes(project_shapes.RouteType(project.Operation));

/// By a route's place: whether its operation is a mutation. Read by the
/// compiler, for as long as the routes are: a method no mutation has then
/// costs a request nothing (`may_write` in `dte/server_routes.zig`).
pub const routes_mutations: [routes_said.len]bool = made: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [routes_said.len]bool = undefined;
    for (routes_said, &made) |route, *mutation| mutation.* = route.operation.is_mutation();
    break :made made;
};

/// Whether a request can need the handlers' process: false when every
/// route's handler is in Zig, in the server itself.
pub const routes_need_sidecar: bool = need: {
    @setEvalBranchQuota(project_shapes.branches_max);
    for (routes_said) |route| {
        if (native.dispatch.is_sidecar_operation(route.operation)) break :need true;
    }
    break :need false;
};

comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    project_shapes.size_check(project.Operation, project.Status);
    // What a name is written into is sized by this, for any project.
    for (@typeInfo(project.Operation).@"enum".fields) |field| {
        assert(field.name.len <= protocol.operation_name_max);
    }
    project_shapes.routes_check(routes_said);
    for (routes_said) |route| {
        // Pair with the scanner, which refuses a [route] on a
        // worker: a request never runs a worker's completion
        // handler, whose input is the worker's result.
        if (route.operation.is_worker()) {
            @compileError("route " ++ route.pattern ++ " names ." ++
                @tagName(route.operation) ++ ", a worker action");
        }
    }

    // Pair assertion across the two paths: the scanner hashed
    // operations.json at runtime and wrote the result next to the enum;
    // here the enum itself is hashed at comptime. A registry edited
    // without re-running the scanner fails to compile.
    assert(project.registry_checksum == protocol.registry_checksum(project.Operation));
}

/// The checksum of the operations' numbers and names, which a sidecar
/// states in READY: this server takes no other's.
pub const registry_checksum: u32 = project.registry_checksum;

/// The digest of the build this server is compiled from (the scanner's,
/// `build_digest` in the project file): what a sidecar's READY must state;
/// but where `build_learned`, the digest of this project file alone.
pub const build_digest: u128 = project.build_digest;

/// The queries the server runs itself before a sidecar handler, by
/// operation value (see `dte/project.zig`).
pub const prefetch_specs = project.prefetch_specs(project_shapes.PrefetchSpec);

comptime {
    project_shapes.prefetch_specs_check(prefetch_specs);
}

/// Each worker's timeout in milliseconds, by operation value: its
/// `// timeout` directive's (see `dte/project.zig`).
pub const worker_timeouts_ms = project.worker_timeouts_ms;

comptime {
    project_shapes.worker_timeouts_check(project.Operation, &worker_timeouts_ms);
}

/// A worker's timeout in ticks, as its run is counted
/// (`WorkerDispatch.expire_past_deadline`).
pub fn worker_timeout_ticks(operation: Operation) u32 {
    assert(operation.is_worker());
    const timeout_ms = worker_timeouts_ms[@intFromEnum(operation)].?;
    // Whole ticks, in range: `worker_timeouts_check`.
    return timeout_ms / constants.tick_ms;
}

/// Each worker's failure operation, by operation value: its `// failed`
/// directive's, what the framework submits when a run of it fails; null
/// for what is not a worker (see `dte/project.zig`).
pub const worker_failures: [project.worker_failures.len]?Operation = failures: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [project.worker_failures.len]?Operation = undefined;
    for (project.worker_failures, &made) |failure_maybe, *target| {
        target.* = if (failure_maybe) |failure| @enumFromInt(@intFromEnum(failure)) else null;
    }
    break :failures made;
};

/// The operations each worker's body names, by operation value, in
/// value order: what a run of it may submit; empty for what is not a
/// worker (see `dte/project.zig`).
pub const worker_operations = numbers_by_operation(Operation, project.worker_operations);

comptime {
    project_shapes.worker_failures_check(
        project.Operation,
        &project.worker_failures,
        &cron_intervals_ms,
        &live_operations,
    );
    project_shapes.worker_operations_check(
        project.Operation,
        &project.worker_operations,
        &cron_intervals_ms,
        &live_operations,
    );
    // One entry per operation value in each table (the checks above and
    // `worker_timeouts_check`), so the tables are as long as one another.
    assert(worker_failures.len == worker_operations.len);
    assert(worker_failures.len == worker_timeouts_ms.len);
}

/// Whether each operation, by value, is a worker's failure operation.
const failure_operations: [worker_failures.len]bool = failures: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var failures = [_]bool{false} ** worker_failures.len;
    for (worker_failures) |failure_maybe| {
        if (failure_maybe) |failure| failures[@intFromEnum(failure)] = true;
    }
    break :failures failures;
};

comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    // An operation a worker names is not a worker's failure operation:
    // to fail, a worker throws, and the framework submits that one. So
    // the operation a run named and the one its failure runs are never
    // the same, and the log's entries for each say which it was.
    for (project.worker_operations) |named| {
        for (named) |target| {
            if (failure_operations[@intFromEnum(target)]) {
                @compileError("action " ++ @tagName(target) ++ " is named by a worker " ++
                    "and is a worker's failure action: to fail, a worker throws");
            }
        }
    }
}

/// Whether a handler of the project runs outside the server. Told by the
/// statuses the build read in each `handle`, and not by the operations
/// without a Zig handler (`has_sidecar_handlers`): the name of an action
/// that is gone stays in operations.json for good, with no handler.
pub const handlers_outside: bool = has: {
    @setEvalBranchQuota(project_shapes.branches_max);
    if (has_workers) break :has true;
    for (std.enums.values(project.Operation)) |operation| {
        if (operation == .root) continue;
        if (!native.dispatch.is_sidecar_operation(operation)) continue;
        if (operation_statuses[@intFromEnum(operation)].len > 0) break :has true;
    }
    break :has false;
};

/// Whether the project has a worker: a server with none starts no
/// worker process, and holds its bodies to no worker's sizes.
pub const has_workers: bool = has: {
    @setEvalBranchQuota(project_shapes.branches_max);
    for (worker_timeouts_ms) |timeout_ms| {
        if (timeout_ms != null) break :has true;
    }
    break :has false;
};

comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    // Pair assertion: the two tables that say which operations are
    // workers agree (`worker_timeouts_check`, `worker_failures_check`).
    for (worker_timeouts_ms, worker_failures) |timeout_ms, failure| {
        assert((timeout_ms == null) == (failure == null));
    }
    // A submitted operation is given its data as its message's body: a
    // worker's, up to `worker_result_max`, or the failure operation's,
    // up to `worker_failure_body_max`. A project with a worker holds
    // both: the message is sized for them (`body_max`).
    if (has_workers) {
        assert(body_max >= protocol.worker_failure_body_max);
        assert(body_max >= protocol.worker_result_max);
    }
    assert(body_max >= route_body_max);
}

/// The operation the framework submits when a run of `worker_operation`
/// fails.
pub fn worker_failure(worker_operation: Operation) Operation {
    assert(worker_operation.is_worker());
    const failure = worker_failures[@intFromEnum(worker_operation)].?;
    // A worker's failure operation is submitted (`worker_failures_check`).
    assert(!failure.is_worker());
    assert(is_submitted(failure));
    return failure;
}

/// Whether `worker_operation`'s body names `target`, `operation.<target>(`:
/// what a run of it may submit. A target that is no operation, a worker or
/// a failure operation is named by none, so this is false for it.
pub fn worker_names(worker_operation: Operation, target: Operation) bool {
    assert(worker_operation.is_worker());
    const named = worker_operations[@intFromEnum(worker_operation)];
    assert(named.len < worker_operations.len);
    for (named) |candidate| {
        if (candidate == target) return true;
    }
    return false;
}

/// Whether the framework may submit `operation` for a run: a worker
/// names it, or it is a worker's failure operation.
pub fn is_submitted(operation: Operation) bool {
    return submitted_operations[@intFromEnum(operation)];
}

const submitted_operations: [worker_failures.len]bool = submitted: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var submitted = failure_operations;
    for (worker_operations) |named| {
        for (named) |target| submitted[@intFromEnum(target)] = true;
    }
    break :submitted submitted;
};

comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    // Every operation has an entry in each table (`worker_failures_check`,
    // `worker_operations_check`), so `is_submitted` reads every operation;
    // each it says yes of is one the framework can submit.
    for (submitted_operations, 0..) |submitted, value| {
        if (!submitted) continue;
        const operation: project.Operation = @enumFromInt(value);
        assert(!operation.is_worker());
        assert(operation.is_mutation());
    }
}

/// Each cron's interval in milliseconds, by operation value: its
/// `// every` directive's; null for what is not a cron (see
/// `dte/project.zig`). The one record of which operations are
/// crons: the server's schedule is built from it, and the order of the
/// crons in it is the order ties are broken in (`cron.zig`).
pub const cron_intervals_ms = project.cron_intervals_ms;

comptime {
    project_shapes.cron_intervals_check(
        project.Operation,
        &cron_intervals_ms,
        prefetch_specs,
        routes_said,
    );
}

/// The project's crons, in operation value order: the schedule's index
/// of a cron is its place here.
pub const crons: []const Operation = crons: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var list: []const Operation = &.{};
    for (cron_intervals_ms, 0..) |interval_maybe, value| {
        if (interval_maybe != null) list = list ++ .{@as(Operation, @enumFromInt(value))};
    }
    break :crons list;
};

/// The crons' intervals in ticks, as the schedule counts them, in the
/// order of `crons`.
pub const cron_intervals_ticks: [crons.len]u32 = ticks: {
    var ticks: [crons.len]u32 = undefined;
    for (crons, 0..) |operation, index| {
        // Whole ticks, in range: `cron_intervals_check`.
        ticks[index] = cron_intervals_ms[@intFromEnum(operation)].? / constants.tick_ms;
    }
    break :ticks ticks;
};

/// Whether an operation is a cron (the sidecar answer is checked
/// against the operation its CALL named, and the slot's kind says which
/// a run is; this is for the places that hold only the operation).
pub fn is_cron(operation: Operation) bool {
    return cron_intervals_ms[@intFromEnum(operation)] != null;
}

/// Whether each operation is live, by operation value: its route has
/// `// live` (see `dte/project.zig`).
pub const live_operations = project.live_operations;

comptime {
    project_shapes.live_operations_check(
        project.Operation,
        &live_operations,
        &cron_intervals_ms,
        routes_said,
    );
}

/// The names each operation's prefetch returns its queries under, by
/// operation value, in order: what the handlers call a CALL's row sets
/// (see `dte/project.zig`). Read by the CALL text
/// (`call_text.zig`), never by the server's pipeline.
pub const prefetch_keys = project.prefetch_keys;

comptime {
    project_shapes.prefetch_keys_check(project.Operation, &prefetch_keys, prefetch_specs);
}

/// The statuses each operation's handle may return, by operation value:
/// a sidecar's answer that names another fails
/// (`dte/sidecar_answer.zig`).
pub const operation_statuses = numbers_by_operation(Status, project.operation_statuses);

comptime {
    project_shapes.operation_statuses_check(
        project.Operation,
        project.Status,
        &project.operation_statuses,
    );
}

/// Whether a request routed to `operation` may open a stream.
pub fn is_live(operation: Operation) bool {
    return live_operations[@intFromEnum(operation)];
}

/// Whether the application packs files (`docs/plans/pack.md`): its server
/// then looks for their names in what every save writes, takes uploads,
/// and has to have a store. The build is to declare it in the project file
/// when a handler or a page of the project packs. Absent: it does not, and
/// nothing of the framework's `pack` is compiled into its server.
pub const uses_pack: bool = @hasDecl(project, "uses_pack") and project.uses_pack;

/// Whether a handle of the application deletes packed files
/// (`packDelete`): its start is then told how long their bytes are kept
/// (`--pack-delete-days`). Declared by the build, as `uses_pack` is.
pub const uses_pack_delete: bool = @hasDecl(project, "uses_pack_delete") and
    project.uses_pack_delete;

comptime {
    if (uses_pack_delete) assert(uses_pack);
}

/// The browser engine of the project's pages (`docs/plans/client-travel.md`,
/// `dte/server_answers.zig`). `engine_build`: the digest of the
/// engine's file the project was built with, the build every answer of
/// the engine is stamped with and every call states (`Engine-Build`);
/// the engine's file is served at `/engine-<build>.js`. `engine_pages`:
/// by operation value, whether a navigation's answer is the engine's
/// document. Zero and none when the project declares neither: every
/// request is answered as before the engine.
///
/// `kissly build` writes both into the project file of a project
/// that writes the client's syntax, from the engine's file it joins
/// (`annotation_files.zig`); the project of the sidecar simulation
/// declares its own (`src/sim_sidecar_project.zig`).
pub const engine_build: u128 = if (@hasDecl(project, "engine_build")) project.engine_build else 0;

/// The project file is one that `kissly dev` compiles its server with: it
/// leaves out what a save changes and no server is compiled for, the engine's
/// build and its file among it. The server reads which build it serves from
/// what the build left beside its files (`dte/server_dev_files.zig`,
/// `Build`), and `engine_build` is zero. False in every other build, and
/// nothing of it is compiled.
pub const build_learned: bool = @hasDecl(project, "development_engine");

/// Whether the project's pages use the engine, whichever its build.
pub const engine: bool = if (build_learned) project.development_engine else engine_build != 0;

pub const engine_pages: [live_operations.len]bool = if (@hasDecl(project, "engine_pages"))
    project.engine_pages
else
    .{false} ** live_operations.len;

comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    if (build_learned) assert(engine_build == 0);
    if (build_learned) assert(development_assets != null);
    project_shapes.engine_pages_check(project.Operation, engine, &engine_pages, routes_said);
    // A page of the engine is a sidecar's operation: its answer is a
    // render's list, which a Zig handler's render does not make (Open 4
    // of the plan). A Zig handler still answers the engine's call, its
    // page the list's one html item (`Answers.native_write`).
    for (engine_pages, 0..) |page, value| {
        if (!page) continue;
        const operation: project.Operation = @enumFromInt(value);
        if (!native.dispatch.is_sidecar_operation(operation)) {
            @compileError("action " ++ @tagName(operation) ++ " is a page of the engine " ++
                "and has a Zig handler: only a sidecar's action renders a list");
        }
    }
}

/// The files the server serves from its own binary
/// (`dte/files.zig`): the engine's one file and the files of the
/// project's `assets/` directory, each at an address that holds its
/// digest, sorted by address. The build writes the table into the
/// project file with the files beside it; none when the project
/// declares none. Checked where the server binds it
/// (`dte/server_files.zig`).
pub const files: []const framework_files.File = if (@hasDecl(project, "files"))
    project.files(framework_files.File)
else
    &.{};

/// The build is `kissly dev`'s: the directory its server sends the
/// project's own files from (`dte/server_dev_files.zig`), which are then
/// not among `files`. Null in every other build, and with it everything
/// that a page and its server do for a developer who saves
/// (`dte/server_changes.zig`): it is not compiled.
pub const development_assets: ?[]const u8 = if (@hasDecl(project, "development_assets"))
    project.development_assets
else
    null;

/// Whether a navigation routed to `operation` is answered with the
/// engine's document.
pub fn engine_page(operation: Operation) bool {
    return engine_pages[@intFromEnum(operation)];
}

// Ours, for now: a live operation runs in the sidecar. A stream's first
// render is answered where a sidecar's page is (`server.zig`,
// `stream_first_render_end`), and its re-renders are dispatched as a
// sidecar's request; a Zig handler's page is rendered elsewhere, and no
// project has one that is live (`docs/plans/todo.md`, "Live updates").
comptime {
    @setEvalBranchQuota(project_shapes.branches_max);
    for (live_operations, 0..) |live, value| {
        if (!live) continue;
        const operation: project.Operation = @enumFromInt(value);
        if (!native.dispatch.is_sidecar_operation(operation)) {
            @compileError("action " ++ @tagName(operation) ++ " is live and has a Zig " ++
                "handler: only a sidecar's action can be live");
        }
    }
}

/// Handlers interface — passed to StateMachineType so the SM can call
/// handler dispatch without importing App. The SM is parameterized on
/// this type. It calls prefetch/execute through it. App defines the
/// implementation. Clean one-way dependency: App → SM, never SM → App.
///
/// The runtime `if (sidecar)` checks in handler_prefetch/execute/render
/// are intentional. The sidecar decision is a framework orchestration
/// concern (CALL/RESULT protocol, async epoll, state management), not
/// a dispatch concern. The dispatch (dte/handler_dispatch.zig)
/// is pure: handler module → function call. Moving the sidecar logic
/// into it would couple it to the protocol layer.
///
/// Fault injection configuration — module-level because single-threaded,
/// one message at a time. Set by sim/fuzz tests before running operations.
/// Production leaves these at defaults (no faults).
pub var fault_prng: ?*PRNG = null;
pub var fault_busy_ratio: PRNG.Ratio = PRNG.Ratio.zero();

// =====================================================================
// Handler type selection — two paths, intentionally.
//
// Native handlers (NativeHandlersType below) compile Zig handler code
// directly into the server binary. Zero overhead — function calls.
// 53K req/s.
//
// Sidecar handlers (SidecarHandlersType, Phase 2) implement the same
// interface but delegate to an external runtime via the message bus.
// Any language that speaks the sidecar protocol: TypeScript, Python,
// Rust, C, Go. With shared memory transport: ~34K req/s for native-
// compiled handlers (Rust/C/Go), ~25K for V8 (TypeScript).
//
// The two-path split is worth keeping. The complexity is contained
// entirely in the handler implementation files — the SM, server, and
// pipeline see ONE handler interface. The comptime selection is one
// line. Native handlers never pay sidecar overhead. Sidecar handlers
// get any-runtime flexibility.
//
// Future: dlopen for native-compiled handler plugins (Rust, C, Go)
// would reach near-native speed (~53K) without the sidecar protocol.
// That's additive — a third handler implementation behind the same
// interface.
// =====================================================================

/// Native handler dispatch — zero-size struct, all state external.
/// Instance methods take `self` for interface consistency.
pub fn HandlersType(comptime StorageParam: type) type {
    return struct {
        pub const Cache = PrefetchCache;
        pub const FwCtx = @import("dte/handler.zig")
            .FrameworkCtxType(Identity);

        pub fn is_handler_pending(_: *const @This()) bool {
            return false;
        }

        pub fn handler_prefetch(
            _: *@This(),
            storage: *StorageParam,
            msg: *const Message,
        ) ?PrefetchCache {
            if (fault_prng) |prng| {
                if (prng.chance(fault_busy_ratio)) {
                    log.mark.debug("storage: busy fault injected", .{});
                    return null;
                }
            }
            const ro = StorageParam.ReadView.init(storage);
            return native.prefetch(ro, msg);
        }

        pub fn query_dispatch_fn(
            ctx: *anyopaque,
            sql: []const u8,
            params_buf: []const u8,
            param_count: u8,
            mode: protocol.QueryMode,
            out_buf: []u8,
        ) ?[]const u8 {
            const s: *StorageParam = @ptrCast(@alignCast(ctx));
            const ro = StorageParam.ReadView.init(s);
            return ro.query_raw(sql, params_buf, param_count, mode, out_buf);
        }

        pub fn handler_execute(
            _: *@This(),
            cache: PrefetchCache,
            msg: Message,
            fw: FwCtx,
            db: anytype,
            dispatches: *fw_worker.DispatchScope,
        ) state_machine.HandleResult {
            return native.execute(cache, &msg, fw, db, dispatches);
        }

        pub fn handler_route(
            _: *@This(),
            /// The route the request is for (`route_table.zig`): one that
            /// gives no message has refused the request, and no other is
            /// tried.
            found: *const route_table.Found,
            raw_path: []const u8,
            body: []const u8,
        ) ?Message {
            return native.route(found, raw_path, body);
        }

        pub fn handler_render(
            _: *@This(),
            cache: PrefetchCache,
            operation: Operation,
            status: Status,
            fw: FwCtx,
            render_buf: []u8,
            storage: anytype,
        ) ?[]const u8 {
            return native.render(
                cache,
                operation,
                status,
                fw,
                render_buf,
                storage,
            );
        }

        /// Native handlers have no state — invariants is a no-op.
        pub fn invariants(_: *const @This()) void {}

        /// Native handlers have no state — reset is a no-op.
        pub fn reset_handler_state(_: *@This()) void {}

        /// Native handlers don't have a paired sidecar — close is a no-op.
        /// Kept for interface parity with sidecar-binding deployments
        /// that expect Handlers to expose `on_sidecar_close`.
        pub fn on_sidecar_close(_: *@This()) void {}
    };
}

// =====================================================================
// Comptime handler selection — two paths, one interface.
//
// Native handlers (in-process Zig) and sidecar handlers (external runtime
// via CALL/RESULT protocol over SHM transport) both implement the same
// Handlers interface.
//
// The server resolves HandlersForType(Storage, IO) and passes the concrete
// Handlers type to HandlersForType(Storage, IO). The SM never
// sees IO — it receives only the resolved Handlers type. This matches
// TB's pattern: the Replica resolves types, the SM is pure business logic.
// Tests use SM (native-only alias) — they don't need sidecar.
// =====================================================================

/// Construct SM — framework services (auth, transactions).
/// SM doesn't see handlers or tracer — those are on the server.
pub fn StateMachineWithType(comptime StorageParam: type) type {
    return state_machine.StateMachineType(StorageParam);
}

/// Build option: number of sidecar connections (1 for `main` and a user's build,
/// 2 for `sidecar-sim`'s primary+standby tests). Sizes the per-process
/// channel array; whether any of those channels are actually paired at
/// runtime is governed by `Server.sidecar_bus_wired` (see `wire_sidecar`).
pub const sidecar_count: u8 = @import("build_options").sidecar_count;

// =====================================================================
// Deployment.
//
// One runtime axis: `Server.sidecar_bus_wired` — has `wire_sidecar`
// been called? A server may run with or without a sidecar paired;
// `wire_sidecar` is gated in `main.zig` on the user-passed `--sidecar`
// CLI arg. `sidecar-sim` always pairs one.
//
// The SHM transport plumbing (`shm_bus`, `worker_dispatch`, `sidecar_bus`)
// is compiled into every binary unconditionally — the manifest declares
// sidecar-runtime ops (workers) in every binary today, so there's no
// build to dead-strip them from. A future binary with no sidecar
// handlers AND no workers can re-introduce a comptime gate here.
//
// There is no build without the project's route table: every server is
// built for one project and has that project's routes
// (docs/internal/decision-project-compile.md).
// =====================================================================

comptime {
    // Keep `has_sidecar_handlers` reachable so a future binary with no
    // sidecar handlers AND no workers can reintroduce a comptime gate
    // and dead-strip the SHM machinery.
    _ = native.dispatch.has_sidecar_handlers;
}
/// Resolve the Handlers type. Always returns the native
/// `HandlersType(StorageParam)`. A project with no native handlers
/// has none to invoke: `try_dispatch`'s per-op fork sends its
/// requests through the SHM transport directly.
pub fn HandlersForType(comptime StorageParam: type, comptime IOParam: type) type {
    _ = IOParam;
    const H = HandlersType(StorageParam);
    validateHandlersInterface(H);
    return H;
}

/// Comptime assertion that a Handlers type exposes the required interface.
/// Both native and sidecar handlers must have identical public declarations.
/// If the compiler can check it, make the compiler check it.
fn validateHandlersInterface(comptime H: type) void {
    // Type constants.
    _ = H.Cache;
    _ = H.FwCtx;

    // Instance methods — verify they exist and are functions.
    // The compiler checks parameter/return types at call sites.
    comptime {
        assert(@hasDecl(H, "is_handler_pending"));
        assert(@hasDecl(H, "handler_route"));
        assert(@hasDecl(H, "handler_prefetch"));
        assert(@hasDecl(H, "handler_execute"));
        assert(@hasDecl(H, "handler_render"));
        assert(@hasDecl(H, "query_dispatch_fn"));
        assert(@hasDecl(H, "invariants"));
        assert(@hasDecl(H, "reset_handler_state"));
    }
}

// --- Composition root ---
//
// The App binds all type parameters once. Every other file imports App
// and uses these concrete types. Nobody else imports storage.zig or
// picks a storage backend. The App made that choice.
//
// This is the composition root pattern — one place binds types,
// everyone else consumes. Same as TigerBeetle's vsr.zig.
/// The project's tables, `schema.sql` and `migrations/` as the build
/// read them; none when the project has neither, and its server then
/// refuses a database that has tables (`dte/migrations.zig`).
pub const schema: migrations.Schema = if (@hasDecl(project, "schema"))
    project.schema(migrations.Schema, migrations.Migration)
else
    migrations.Schema.empty;

pub const Storage = SqliteStorageType(schema);

/// Pre-computed SM type for native-only consumers (tests, fuzz,
/// benchmarks). SM is handler-agnostic — pure framework services.
pub const SM = state_machine.StateMachineType(Storage);

pub const Wal = @import("dte/wal.zig").WalType(@This());

/// Translate an HTTP request into a typed Message. Returns null if the
/// request doesn't map to a valid operation.
///
/// For native handlers only (used by tests that don't have a server).
/// The server calls sm.handlers.handler_route() directly.
pub fn translate(method: http.Method, raw_path: []const u8, body: []const u8) ?Message {
    var h: HandlersType(Storage) = .{};
    const path = raw_path[0 .. std.mem.indexOfScalar(u8, raw_path, '?') orelse raw_path.len];
    const found = route_table.find(routes, method, path) orelse return null;
    return h.handler_route(&found, raw_path, body);
}

// =====================================================================
// Handler dispatch — called by the SM through the Handlers interface.
//
// The switch IS the dispatch table (TigerBeetle pattern). No handler
// maps, no function pointers, no comptime-generated tables. Each arm
// resolves the concrete handler module and its Prefetch type. The
// compiler verifies exhaustiveness — adding a new operation without
// a handler arm is a compile error.
//
// Split into two phases matching the SM's prefetch/commit lifecycle:
// - dispatch_prefetch: calls handler.prefetch() via ReadOnlyStorage,
//   returns ?PrefetchCache (null = busy).
// - dispatch_execute: unpacks PrefetchCache, constructs HandlerContextType,
//   calls handler.handle(), applies writes via callback.
//
// The SM owns the cross-cutting concerns (auth, tracer).

// Render scratch buffer — module-level, single-threaded. Used by a
// native page that answers the engine's call: the page is one item of
// an event, whose framing wraps it, so render's output is written to a
// separate buffer and copied into send_buf by the event's writer
// (`Answers.native_write`). The full-page path renders directly into a
// slice of send_buf via `render_buf_for_response` — no scratch needed,
// no copy in encode_response.
pub var render_scratch_buf: [http.send_buf_max]u8 = undefined;

/// Returns the buffer slice that handler `render` should write into.
/// For full-page responses: a slice of `send_buf` starting at the
/// header reserve. The headers are backfilled into `send_buf[0..header_reserve]`
/// after rendering, so writing the body to `send_buf[header_reserve..]`
/// puts it at its final wire position with no copy. Mirrors TB's
/// `state_machine.zig:3045` shape: handler writes through a slice of
/// the outgoing buffer; encode_response just sets the header offsets.
///
/// For the engine's request: the scratch buffer (above).
pub fn render_buf_for_response(send_buf: []u8, client: http.Client) []u8 {
    return switch (client) {
        .navigation => send_buf[http_response.header_reserve..],
        .engine_call, .engine_stream => &render_scratch_buf,
    };
}

const http_response = @import("dte/http_response.zig");

/// The most bytes of page a navigation's answer can carry, for the
/// buffer it is encoded into: a connection's own, or a large one
/// borrowed for a sidecar's page. The arithmetic and who checks are
/// beside it, in the framework (`http_response.page_max`), where the
/// protocol's vectors read it too.
pub const response_body_max = http_response.page_max;
pub const ResponseBuffer = http_response.ResponseBuffer;

// commit_and_encode removed — inlined into server.commit_dispatch.
// The pipeline stages (handle, render, encode) are now driven by the
// server's stage-based state machine, not a single function call.

pub const CommitResult = struct {
    status: Status,
    response: http_response.Response,
};

/// Encode a navigation's answer — shared by native and sidecar
/// pipelines: the cookie header, and `html` behind its backfilled
/// headers. The engine's answers are `dte/server_answers.zig`'s.
pub fn encode_response(
    status: Status,
    html: []const u8,
    send_buf: []u8,
    identity: *const Identity,
    session: SessionChange,
    secret_key: *const auth.Key,
) CommitResult {
    const cookie_hdr = http_response.format_cookie_header(identity, session, secret_key);
    const set_cookie: ?[]const u8 = if (cookie_hdr.len > 0) cookie_hdr.slice() else null;

    // Encoded into whichever buffer it is handed: a connection's own, or
    // a large one a sidecar's page borrowed. The budget is that buffer's.
    const buffer: ResponseBuffer =
        if (send_buf.len == http.response_large_max) .large else .connection;
    assert(send_buf.len == buffer.size());
    // A native page was rendered into the room `render_buf_for_response`
    // gave it, and a sidecar's was held to `answer_page_max` where it was
    // read: past them, one that does not fit is a bug, and is not cut.
    if (html.len > response_body_max(buffer)) {
        @panic("render output exceeded its response's buffer");
    }
    // If `html` was already rendered directly into `send_buf` at the
    // header reserve offset (the native path via
    // `render_buf_for_response`), skip the copy. The pointer comparison
    // is exact: render writes `html.ptr =
    // &send_buf[http_response.header_reserve]` and returns the slice.
    // Only a sidecar's page, in its slot's own buffer, is copied.
    const dest = send_buf[http_response.header_reserve..];
    const html_in_send_buf = html.len > 0 and html.ptr == dest.ptr;
    if (html.len > 0 and !html_in_send_buf) {
        stdx.copy_disjoint(.exact, u8, dest[0..html.len], html);
    }
    return .{
        .status = status,
        .response = http_response.backfill_headers(send_buf, html.len, set_cookie, false),
    };
}

// Sidecar pipeline removed — sidecar now goes through the same
// HandlersType dispatch as native. See handler_prefetch, handler_execute,
// handler_render sidecar branches. One pipeline driven by
// server.commit_dispatch (stage-based state machine).
