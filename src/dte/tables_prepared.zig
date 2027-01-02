//! What a program makes of its project's tables (`tables.zig`) once, when it
//! starts, so that nothing has to be worked out again for a request.
//!
//! `make` runs after the tables were checked (`src/tables_refusal.zig`) and
//! before anything else: everything here follows from them, and relies on
//! every rule of `tables_check.zig`. It is never changed after, and nothing
//! of it is allocated after: `get` is a read of memory.
//!
//! One value for the program, as its tables are: what asks is as often a
//! tool with no server as the server.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");

const constants = @import("constants.zig");
const http = @import("http.zig");
const protocol = @import("protocol.zig");
const route_table = @import("route_table.zig");
const tables_file = @import("tables.zig");

const Operation = tables_file.Operation;
const Tables = tables_file.Tables;

pub const Prepared = struct {
    /// The project's routes, found by their segments.
    route_index: route_table.Index,
    /// By method: whether a mutation has a route of it. The build lets none
    /// have a GET's, so a GET is known to write nothing by one read here.
    methods_mutate: [route_table.methods_count]bool,
    /// Whether a request can need the handlers' process.
    routes_need_sidecar: bool,
    /// Whether a handler runs outside the server, a worker's among them.
    handlers_outside: bool,
    /// Whether the project has a worker.
    workers: bool,
    /// The largest body a message carries.
    body_max: u32,
    /// By operation: whether the framework submits it for a worker's run.
    submitted: Marks,
    crons: Crons,
};

/// Whether each operation is something, by its number: a place for each
/// that any project may have.
pub const Marks = [protocol.operations_max + 1]bool;

/// The crons, in the order of their numbers, and how long each waits.
pub const Crons = struct {
    operations_buffer: [protocol.crons_max]Operation,
    intervals_ticks_buffer: [protocol.crons_max]u32,
    count: u8,

    pub fn operations(crons: *const Crons) []const Operation {
        return crons.operations_buffer[0..crons.count];
    }

    pub fn intervals_ticks(crons: *const Crons) []const u32 {
        return crons.intervals_ticks_buffer[0..crons.count];
    }
};

var prepared: Prepared = undefined;
var prepared_made: bool = false;

/// What is made of the linked tables, which were checked.
pub fn get() *const Prepared {
    // A test has no start: the first that asks makes it.
    if (builtin.is_test and !prepared_made) make() catch @panic("no memory for the tables");
    assert(prepared_made);
    return &prepared;
}

/// Make it, once.
pub fn make() error{OutOfMemory}!void {
    assert(!prepared_made);
    // As long as the program, so nobody gives it back.
    prepared = try prepared_of(std.heap.page_allocator, tables_file.get());
    prepared_made = true;
}

/// `make`, of tables that are given, in memory of `gpa`.
fn prepared_of(gpa: std.mem.Allocator, tables: *const Tables) error{OutOfMemory}!Prepared {
    const route_index = route_table.Index.init(gpa, tables.routes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // `tables_check.zig` refused them.
        error.RoutesShared => unreachable,
    };
    return .{
        .route_index = route_index,
        .methods_mutate = methods_mutate_of(tables),
        .routes_need_sidecar = routes_need_sidecar_of(tables),
        .handlers_outside = handlers_outside_of(tables),
        .workers = workers_of(tables),
        .body_max = body_max_of(tables.route_body_max, tables.worker_timeouts_ms),
        .submitted = submitted_of(tables),
        .crons = crons_of(tables),
    };
}

fn routes_need_sidecar_of(tables: *const Tables) bool {
    for (tables.routes) |*route| {
        const said = &tables.operations[@intFromEnum(route.operation)];
        assert(said.exists);
        assert(!said.worker);
        if (!said.native) return true;
    }
    return false;
}

fn handlers_outside_of(tables: *const Tables) bool {
    for (tables.operations, tables.operation_statuses) |*said, statuses| {
        if (said.worker) return true;
        // `root` and an action that is gone have no handle, and no status.
        if (!said.native and statuses.len > 0) return true;
    }
    return false;
}

fn workers_of(tables: *const Tables) bool {
    const workers = for (tables.worker_timeouts_ms) |timeout_ms| {
        if (timeout_ms != null) break true;
    } else false;
    // Pair: the operations' own word for it.
    for (tables.operations) |*said| {
        if (said.worker) break assert(workers);
    } else assert(!workers);
    return workers;
}

/// The largest body a message carries: the project's limit, or, for a project
/// with a worker, the body of a worker's failure operation if that is larger
/// (`protocol.worker_failure_body_max`: the dispatched data, the worker's name
/// and how it ended, and what its run named). The framework keeps that room
/// itself, so that no project changes a setting for it (the owner, 2026-12-23).
/// An operation a worker names is given the worker's data, up to
/// `worker_result_max`, which is less.
pub fn body_max_of(route_body_max: u32, worker_timeouts_ms: []const ?u32) u32 {
    assert(route_body_max > 0);
    assert(route_body_max <= http.body_max_ceiling);
    comptime assert(protocol.worker_failure_body_max <= http.body_max_ceiling);
    for (worker_timeouts_ms) |timeout_ms| {
        if (timeout_ms != null) return @max(route_body_max, protocol.worker_failure_body_max);
    }
    return route_body_max;
}

/// What each worker names, and the failure operation of each. The compiler
/// can make it of tables it has: a simulation's tests do (`project_names.zig`).
pub fn submitted_of(tables: *const Tables) Marks {
    var submitted: Marks = @splat(false);
    for (tables.worker_failures, tables.worker_operations) |failure_maybe, named| {
        const failure = failure_maybe orelse {
            assert(named.len == 0);
            continue;
        };
        submitted[@intFromEnum(failure)] = true;
        for (named) |target| submitted[@intFromEnum(target)] = true;
    }
    // Pair with the check of each: what is submitted is one that can be.
    for (submitted[0..tables.operations.len], tables.operations) |is, *said| {
        if (!is) continue;
        assert(said.exists);
        assert(said.mutation);
        assert(!said.worker);
    }
    return submitted;
}

/// As `submitted_of`, of the crons.
pub fn crons_of(tables: *const Tables) Crons {
    var crons: Crons = .{
        .operations_buffer = @splat(.root),
        .intervals_ticks_buffer = @splat(0),
        .count = 0,
    };
    for (tables.cron_intervals_ms, 0..) |interval_maybe, value| {
        const interval_ms = interval_maybe orelse continue;
        assert(tables.operations[value].exists);
        assert(interval_ms % constants.tick_ms == 0);
        crons.operations_buffer[crons.count] = @enumFromInt(value);
        crons.intervals_ticks_buffer[crons.count] = interval_ms / constants.tick_ms;
        crons.count += 1;
    }
    assert(crons.count <= protocol.crons_max);
    return crons;
}

fn methods_mutate_of(tables: *const Tables) [route_table.methods_count]bool {
    var mutate: [route_table.methods_count]bool = @splat(false);
    for (tables.routes) |*route| {
        const said = &tables.operations[@intFromEnum(route.operation)];
        assert(said.exists);
        if (said.mutation) mutate[@intFromEnum(route.method)] = true;
    }
    return mutate;
}
