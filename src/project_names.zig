//! The project's operations and statuses by name, for the tests, the
//! simulations, the fuzzers and the benchmarks that are compiled with one
//! project: `ops.create_product`, `statuses.not_found`.
//!
//! To the framework an operation is a number whose name is in the project's
//! tables (`dte/tables.zig`), so the type has no names to write in a test. A
//! test is about one project all the same, and says which action it means. The
//! names are the project file's, read by the compiler: one that the project
//! does not have does not compile.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");

const App = @import("app.zig");
const project_shapes = @import("dte/project.zig");
const tables_file = @import("dte/tables.zig");
const tables_prepared = @import("dte/tables_prepared.zig");

/// A field for each of the project's operations: its number.
pub const ops: NamesType(App.Operation, project.Operation) = .{};

/// A field for each of the project's statuses: its number.
pub const statuses: NamesType(App.Status, project.Status) = .{};

/// The project's tables as the compiler sees them, for what a test makes
/// before it runs: a list, the size of an array. A program reads the linked
/// ones (`App`), which are the same (`tables_linked_test.zig`).
pub const compiled: *const tables_file.Tables = &@import("tables_object.zig").value;

/// `App.body_max`, for the compiler.
pub const body_max: u32 =
    tables_prepared.body_max_of(compiled.route_body_max, compiled.worker_timeouts_ms);

/// The crons, their intervals, and what the framework submits, as the
/// program makes them of the linked tables when it starts.
pub const crons: []const App.Operation = derived.crons.operations();
pub const cron_intervals_ticks: []const u32 = derived.crons.intervals_ticks();
pub const submitted = derived.submitted;

/// `App.is_live` and `App.engine_page`, for the compiler.
pub fn is_live(comptime operation: App.Operation) bool {
    return compiled.live_operations[@intFromEnum(operation)];
}

pub fn engine_page(comptime operation: App.Operation) bool {
    return compiled.engine_pages[@intFromEnum(operation)];
}

const derived = struct {
    const crons = tables_prepared.crons_of(compiled);
    const submitted = submitted: {
        @setEvalBranchQuota(project_shapes.branches_max);
        break :submitted tables_prepared.submitted_of(compiled);
    };
};

/// The project's own enum for an operation, for a `switch` over its names.
/// And for what the compiler is to know of it, its name or its kind: the
/// tables that say them to a running program are linked to it, and the
/// compiler does not see them. Only of an operation the project has: the
/// compiler's check refuses a number that is none's.
pub fn operation_named(operation: App.Operation) project.Operation {
    if (!@inComptime()) assert(App.operation_from_value(@intFromEnum(operation)) != null);
    return @enumFromInt(@intFromEnum(operation));
}

/// The framework's number of an operation that is written as the project's
/// own enum has it, as in `sim_sidecar_project.zig`.
pub fn operation_number(operation: project.Operation) App.Operation {
    return @enumFromInt(@intFromEnum(operation));
}

/// Every operation, and every status, of the project, for a list or a draw
/// that the compiler makes. `App.operations` has them when a program runs.
pub const operations_all = numbers_all(App.Operation, project.Operation);
pub const statuses_all = numbers_all(App.Status, project.Status);

fn numbers_all(
    comptime Number: type,
    comptime Named: type,
) [@typeInfo(Named).@"enum".fields.len]Number {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        const named = @typeInfo(Named).@"enum".fields;
        var made: [named.len]Number = undefined;
        for (named, &made) |entry, *number| number.* = @enumFromInt(entry.value);
        return made;
    }
}

fn NamesType(comptime Number: type, comptime Named: type) type {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        const named = @typeInfo(Named).@"enum".fields;
        var fields: [named.len]std.builtin.Type.StructField = undefined;
        for (named, &fields) |entry, *field| {
            const number: Number = @enumFromInt(entry.value);
            field.* = .{
                .name = entry.name,
                .type = Number,
                .default_value_ptr = @ptrCast(&number),
                .is_comptime = true,
                .alignment = 0,
            };
        }
        return @Type(.{ .@"struct" = .{
            .layout = .auto,
            .fields = &fields,
            .decls = &.{},
            .is_tuple = false,
        } });
    }
}

const testing = std.testing;

test "project names: each is the number its name has in the linked tables" {
    inline for (@typeInfo(project.Operation).@"enum".fields) |field| {
        const operation: App.Operation = @field(ops, field.name);
        try testing.expectEqual(App.operation_from_name(field.name).?, operation);
        try testing.expectEqualStrings(field.name, @tagName(operation_named(operation)));
    }
    inline for (@typeInfo(project.Status).@"enum".fields) |field| {
        const status: App.Status = @field(statuses, field.name);
        try testing.expectEqualStrings(field.name, App.status_name(status));
    }

    var operations = App.operations();
    var operations_count: usize = 0;
    while (operations.next()) |operation| : (operations_count += 1) {
        const index = std.mem.indexOfScalar(App.Operation, &operations_all, operation);
        try testing.expect(index != null);
    }
    try testing.expectEqual(operations_all.len, operations_count);
    var statuses_linked = App.statuses();
    var statuses_count: usize = 0;
    while (statuses_linked.next()) |status| : (statuses_count += 1) {
        try testing.expect(std.mem.indexOfScalar(App.Status, &statuses_all, status) != null);
    }
    try testing.expectEqual(statuses_all.len, statuses_count);
}
