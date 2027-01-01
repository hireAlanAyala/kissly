//! The compiler's allowance for what the adapter works out of a project
//! when it is compiled (`@setEvalBranchQuota`). The compiler takes 1,000
//! backward branches in one function where nothing is said, each turn of a
//! loop and each call being one. A project of 40 ordinary actions was past
//! that, and did not compile.
//!
//! An allowance stops a loop with no end, and costs nothing when it is not
//! used. So each is the most there can be: an action at every limit, and
//! as many of them as the project has. Every function that walks the
//! project's actions, its workers or its routes says `project_max`, and
//! one that reads an action's own types `action_max`.
//!
//! Proved by a Zig project at the limits (`src/project_tests_zig_size.zig`).

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");

const wire = protocol.wire;

/// What one action takes, most of which is its reads: each has a name,
/// compared a byte at a time with the one the build read, and a row, each
/// column of which has a type to look at. Then its statuses and, in the
/// table of routes, its pattern. Each is gone over at most `passes_max`
/// times in one function, for the types made of it: the shape the
/// prefetch returns, the context of the handle, and that of the render.
pub const action_max = 1_000 + passes_max * (wire.queries_max *
    (wire.prefetch_key_max + wire.columns_max) +
    wire.operation_statuses_max + wire.route_pattern_max);

const passes_max = 8;

/// A walk of the whole project. An entry more than its actions: the
/// tables are indexed by an action's number, and have one for 0.
pub const project_max = (operations_count + 1) * action_max;

const operations_count = @typeInfo(project.Operation).@"enum".fields.len;

comptime {
    // The compiler keeps the count in 32 bits: the most actions there may
    // be fit, and `.root` beside them.
    assert((wire.operations_max + 2) * action_max <= std.math.maxInt(u32));
    assert(operations_count <= wire.operations_max + 1);
}
