//! The shapes of the tables a project gives its server.
//!
//! The scanner writes one file per project, `project.generated.zig`:
//! the operation list, the status list, the routes, the queries the
//! server may run itself before a sidecar handler, and the table of
//! native handlers. That file imports nothing from the framework, so it
//! is the same text wherever the project lives. Its tables are functions
//! that take their element type from here:
//!
//!     project.routes(RouteType(project.Operation))
//!     project.prefetch_specs(PrefetchSpec)
//!
//! A table of plain values is a constant: `worker_timeouts_ms`,
//! `cron_intervals_ms`, `live_operations`. So is a table of operations,
//! which the generated file's own `Operation` types: `worker_failures`,
//! `worker_operations`.

const std = @import("std");
const assert = std.debug.assert;
const http = @import("http.zig");
const protocol = @import("protocol.zig");

// =====================================================================
// The size of a project
//
// The limits are `protocol.zig`'s ("A project's size"). The build
// refuses a project over one at the developer's line, before any Zig is
// compiled, and `tables_check.zig` holds the tables to them whoever wrote
// the project file. What a table costs the compiler follows from them.
// =====================================================================

/// The backward branches one function that walks a table may take when it is
/// compiled, the check of a project's tables in a test among them: the one
/// allowance of every such place (`@setEvalBranchQuota`). The compiler
/// takes 1,000 where nothing is said, and a project past that did not
/// compile (42 actions, 2026-12-27). It is a bound against a loop with
/// no end and costs nothing when it is not used, so it is worked out
/// from the limits and not from the project at hand: what is enough for
/// the largest project is enough for every other.
///
/// Each takes a few passes over a table, and what is in an entry
/// is bounded too. The most is where an entry holds the most: a
/// prefetch's names, each compared with those before it (`queries_max`
/// squared, halved), and a worker's operations or an operation's
/// statuses, 32 and 64 of them: at most `entry_steps_max` steps an
/// entry, a step at most 8 branches (the loop, the calls it makes,
/// their loops' ends).
///
/// Proved by a project at every limit at once, which is compiled,
/// started and asked (`project_tests_size.zig`): an allowance
/// that no longer fits the limits fails it.
pub const branches_max = (protocol.operations_max + 1) * entry_steps_max * 8;

const entry_steps_max = @max(
    protocol.queries_max * protocol.queries_max / 2,
    protocol.operation_statuses_max * 2,
    protocol.worker_operations_max * 4,
);

/// The operations by value, `count` of them (the tables' length): null
/// for a value no operation has. Made once for each project, so that a
/// check finds an operation in one step and not by a pass over all.
fn operations_by_value(comptime Operation: type, comptime count: usize) [count]?Operation {
    comptime {
        @setEvalBranchQuota(branches_max);
        var operations: [count]?Operation = .{null} ** count;
        for (@typeInfo(Operation).@"enum".fields) |field| {
            if (field.value < count) operations[field.value] = @enumFromInt(field.value);
        }
        return operations;
    }
}

/// The questions the framework asks a project's binding about its
/// operations (`src/app.zig`, "The operations and statuses, as data"),
/// answered from an enum: for a test, a fuzzer or a tool whose operations
/// are its own and no project's.
pub fn EnumOperationsType(comptime OperationEnum: type) type {
    return struct {
        pub const Operation = OperationEnum;

        comptime {
            assert(@typeInfo(Operation).@"enum".is_exhaustive);
        }

        const by_value = operations_by_value(Operation, protocol.operations_max + 1);

        const values_end = end: {
            @setEvalBranchQuota(branches_max);
            var end: u32 = 0;
            for (by_value, 0..) |operation, value| {
                if (operation != null) end = value + 1;
            }
            assert(end > 0);
            break :end end;
        };

        const list = list: {
            @setEvalBranchQuota(branches_max);
            var made: [@typeInfo(Operation).@"enum".fields.len]Operation = undefined;
            var count: u32 = 0;
            for (by_value) |operation_maybe| {
                const operation = operation_maybe orelse continue;
                made[count] = operation;
                count += 1;
            }
            assert(count == made.len);
            break :list made;
        };

        pub fn operation_name(operation: Operation) []const u8 {
            return @tagName(operation);
        }

        /// `std.meta.intToEnum` compiles for at most 1,000 values, and
        /// looks through all of them.
        pub fn operation_from_value(value: protocol.OperationValue) ?Operation {
            if (value >= by_value.len) return null;
            return by_value[value];
        }

        pub fn operation_from_name(name: []const u8) ?Operation {
            for (list) |operation| {
                if (std.mem.eql(u8, operation_name(operation), name)) return operation;
            }
            return null;
        }

        /// The operations, in the order of their values.
        pub fn operations() OperationsIterator {
            return .{};
        }

        pub const OperationsIterator = struct {
            index: u32 = 0,

            pub fn next(iterator: *OperationsIterator) ?Operation {
                if (iterator.index == list.len) return null;
                assert(iterator.index < list.len);
                const operation = list[iterator.index];
                iterator.index += 1;
                return operation;
            }
        };

        pub fn operation_values_end() u32 {
            return values_end;
        }
    };
}

/// The tables indexed by operation value have an entry for each
/// operation: a table is as long as the highest value.
fn entries_check(
    comptime Operation: type,
    comptime count: usize,
    comptime table: []const u8,
) void {
    @setEvalBranchQuota(branches_max);
    for (@typeInfo(Operation).@"enum".fields) |field| {
        if (field.value >= count) {
            @compileError("operation " ++ field.name ++ " has no entry in " ++ table);
        }
    }
}

/// A route is data for every language: the method and pattern that
/// select an operation. Which runtime then serves the operation is the
/// dispatch table's business (`handler_dispatch.zig`), not the route's.
pub fn RouteType(comptime Operation: type) type {
    return struct {
        operation: Operation,
        method: http.Method,
        pattern: []const u8,
        query_params: []const []const u8,
    };
}

/// Where the server takes a query parameter from in the request,
/// before the handler's route function has run. `id` is the path's
/// `:id`; `no_id` is NULL, for an action whose `route` gives none;
/// `field` names a path parameter, a body field or a `// query`
/// parameter of the route (`query_param`, read from the request's query
/// as the sidecar reads it: `query_string.zig`). `now` is the
/// operation's time, `ctx.now`, and `visitor` and `user` are who is
/// asking, `ctx.visitor` and `ctx.user` (`protocol.operation_context_size`):
/// the server fixed them before it runs the queries and sends the same
/// values in the CALL, so they are known exactly, not predicted. A user
/// of nobody is NULL.
pub const ParamSource = enum {
    none,
    id,
    path_param,
    body_field,
    query_param,
    no_id,
    literal_int,
    body_json_array,
    now,
    visitor,
    user,
};

/// What a body field that is absent (or not a string), or a query
/// parameter that is absent, is bound as: NULL, "", or the
/// `fallback` of `route`'s `?? "text"` (absent) or `|| "text"` (absent
/// or empty). The last two are a query parameter's only.
pub const Absent = enum { null_value, empty, fallback, fallback_or_empty };

pub const ParamSpec = struct {
    source: ParamSource,
    field: []const u8,
    subfield: []const u8 = "",
    int_val: i64,
    absent: Absent = .null_value,
    /// `route`'s text for an absent query parameter (`Absent.fallback`,
    /// `fallback_or_empty`).
    fallback: []const u8 = "",
};

pub const QuerySpec = struct {
    sql: []const u8,
    mode: protocol.QueryMode,
    params: []const ParamSpec,
    key: []const u8,
};

/// The queries of one sidecar operation's prefetch, which the server
/// runs itself so that the request takes one round trip. An operation
/// with no entry takes two: its SQL is not a literal, its parameters
/// are not predictable from the request, or its handler is native.
pub const PrefetchSpec = struct {
    queries: []const QuerySpec,
};

comptime {
    // Method enum values match the cross-language contract
    // (method_vectors.json). If someone adds or reorders variants this
    // fires: update method_vectors.json and re-verify all languages.
    assert(@intFromEnum(http.Method.get) == 0);
    assert(@intFromEnum(http.Method.put) == 1);
    assert(@intFromEnum(http.Method.post) == 2);
    assert(@intFromEnum(http.Method.delete) == 3);
    assert(@typeInfo(http.Method).@"enum".fields.len == 4);
}

/// The pages of the browser engine (`engine_pages`, by operation value,
/// and `engine`, whether the project has the engine's file; `src/app.zig`):
/// none without it, and each a GET's operation, the address a
/// navigation reaches. Not a worker's: no browser asks for one.
pub fn engine_pages_check(
    comptime Operation: type,
    comptime engine: bool,
    comptime pages: anytype,
    comptime routes: anytype,
) void {
    comptime {
        @setEvalBranchQuota(branches_max);
        entries_check(Operation, pages.len, "engine_pages");
        const operations = operations_by_value(Operation, pages.len);
        var routed = [_]bool{false} ** pages.len;
        for (routes) |route| {
            const value = @intFromEnum(route.operation);
            if (route.method == .get and value < pages.len) routed[value] = true;
        }
        for (pages, 0..) |page, value| {
            if (!page) continue;
            if (!engine) {
                @compileError(std.fmt.comptimePrint(
                    "value {d} is a page of the engine, and the project has no engine_build",
                    .{value},
                ));
            }
            const operation: Operation = operations[value] orelse
                @compileError(std.fmt.comptimePrint(
                    "value {d}: no operation has it, and it is a page of the engine",
                    .{value},
                ));
            const name = @tagName(operation);
            if (operation.is_worker()) {
                @compileError("operation " ++ name ++ " is a worker and a page of the engine");
            }
            if (!routed[value]) {
                @compileError("operation " ++ name ++ " is a page of the engine and no GET " ++
                    "route names it");
            }
        }
    }
}
