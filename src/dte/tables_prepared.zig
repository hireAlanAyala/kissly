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

const route_table = @import("route_table.zig");
const tables_file = @import("tables.zig");

const Tables = tables_file.Tables;

pub const Prepared = struct {
    /// The project's routes, found by their segments.
    route_index: route_table.Index,
    /// By method: whether a mutation has a route of it. The build lets none
    /// have a GET's, so a GET is known to write nothing by one read here.
    methods_mutate: [route_table.methods_count]bool,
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
    };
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
