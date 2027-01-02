//! A project's project file, turned into one value of `tables.Tables`.
//!
//! Data only, and with it what is meant where the file does not declare a
//! name. What makes a number of the file the same number in the tables is
//! checked here. The rest is `dte/tables_check.zig`'s, which every program
//! runs as it starts, and which the compiler runs here for a server that
//! ships (`tables_checked`): it may be built for another machine, and is
//! refused where it is built.
//!
//! The root of an object of its own, which every program that has a project
//! is linked with (`project_add` in `build_project.zig`), and which shows one
//! name, `tables.symbol_name`. Everything here is worked out by the compiler:
//! the object holds no function, so nothing in it can panic, and no trace is
//! ever printed from it.

const std = @import("std");
const assert = std.debug.assert;
const build_options = @import("build_options");
const project = @import("project");

const files = @import("dte/files.zig");
const http = @import("dte/http.zig");
const migrations = @import("dte/migrations.zig");
const project_shapes = @import("dte/project.zig");
const protocol = @import("dte/protocol.zig");
const tables = @import("dte/tables.zig");
const tables_check = @import("dte/tables_check.zig");

/// Where a project with Zig handlers finds the framework (it imports its
/// object's root as `host`): only what its root file works a limit out with,
/// and not `dte.zig`, which is the whole framework. A project file the scan
/// wrote imports nothing.
pub const dte = struct {
    pub const protocol = @import("dte/protocol.zig");
};

comptime {
    assert(@intFromEnum(project.Operation.root) == 0);
    assert(@intFromEnum(project.Status.ok) == 1);
    assert(@typeInfo(project.Operation).@"enum".tag_type == protocol.OperationValue);
    assert(@typeInfo(project.Operation).@"enum".tag_type ==
        @typeInfo(tables.Operation).@"enum".tag_type);
    assert(@typeInfo(project.Status).@"enum".tag_type ==
        @typeInfo(tables.Status).@"enum".tag_type);
}

/// One more than the highest value of `Enum`: how long a table by value is.
fn values_count(comptime Enum: type) comptime_int {
    @setEvalBranchQuota(project_shapes.branches_max);
    var highest: comptime_int = 0;
    for (@typeInfo(Enum).@"enum".fields) |field| highest = @max(highest, field.value);
    return highest + 1;
}

const operations: [values_count(project.Operation)]tables.OperationSaid = said: {
    @setEvalBranchQuota(project_shapes.branches_max);
    const absent: tables.OperationSaid = .{
        .exists = false,
        .native = false,
        .mutation = false,
        .worker = false,
        .name = "",
    };
    var said = [_]tables.OperationSaid{absent} ** values_count(project.Operation);
    for (@typeInfo(project.Operation).@"enum".fields) |field| {
        const operation: project.Operation = @enumFromInt(field.value);
        said[field.value] = .{
            .exists = true,
            .native = @hasDecl(project.handlers, field.name),
            .mutation = operation.is_mutation(),
            .worker = operation.is_worker(),
            .name = field.name,
        };
    }
    break :said said;
};

const status_names: [values_count(project.Status)][]const u8 = names: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var names = [_][]const u8{""} ** values_count(project.Status);
    for (@typeInfo(project.Status).@"enum".fields) |field| names[field.value] = field.name;
    break :names names;
};

const routes_said = project.routes(project_shapes.RouteType(project.Operation));

const routes: [routes_said.len]tables.Route = made: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [routes_said.len]tables.Route = undefined;
    for (routes_said, &made) |route, *target| {
        target.* = .{
            .operation = @enumFromInt(@intFromEnum(route.operation)),
            .method = route.method,
            .pattern = route.pattern,
            .query_params = route.query_params,
        };
    }
    break :made made;
};

/// A list of the project's operations or statuses, as the tables' numbers.
fn numbers(comptime Number: type, comptime list: anytype) []const Number {
    comptime {
        @setEvalBranchQuota(project_shapes.branches_max);
        var made: [list.len]Number = undefined;
        for (list, &made) |item, *target| target.* = @enumFromInt(@intFromEnum(item));
        const kept = made;
        return &kept;
    }
}

const operation_statuses: [project.operation_statuses.len][]const tables.Status = made: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [project.operation_statuses.len][]const tables.Status = undefined;
    for (project.operation_statuses, &made) |list, *target| {
        target.* = numbers(tables.Status, list);
    }
    break :made made;
};

const worker_operations: [project.worker_operations.len][]const tables.Operation = made: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [project.worker_operations.len][]const tables.Operation = undefined;
    for (project.worker_operations, &made) |list, *target| {
        target.* = numbers(tables.Operation, list);
    }
    break :made made;
};

const worker_failures: [project.worker_failures.len]?tables.Operation = made: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made: [project.worker_failures.len]?tables.Operation = undefined;
    for (project.worker_failures, &made) |failure_maybe, *target| {
        target.* = if (failure_maybe) |failure| @enumFromInt(@intFromEnum(failure)) else null;
    }
    break :made made;
};

const prefetch_specs = project.prefetch_specs(project_shapes.PrefetchSpec);

const engine_pages = if (@hasDecl(project, "engine_pages"))
    project.engine_pages
else
    [_]bool{false} ** operations.len;

const request_body_max: u32 = if (@hasDecl(project, "request_body_max"))
    project.request_body_max
else
    http.body_max;

pub const value: tables.Tables = .{
    .source_id = tables.source_id,
    .registry_checksum = project.registry_checksum,
    .build_digest = project.build_digest,
    .request_body_max = request_body_max,
    .route_body_max = if (@hasDecl(project, "body_max")) project.body_max else request_body_max,
    .operations = &operations,
    .status_names = &status_names,
    .routes = &routes,
    .prefetch_specs = &prefetch_specs,
    .prefetch_keys = &project.prefetch_keys,
    .operation_statuses = &operation_statuses,
    .live_operations = &project.live_operations,
    .worker_timeouts_ms = &project.worker_timeouts_ms,
    .worker_failures = &worker_failures,
    .worker_operations = &worker_operations,
    .cron_intervals_ms = &project.cron_intervals_ms,
    .engine_build = if (@hasDecl(project, "engine_build")) project.engine_build else 0,
    .engine_pages = &engine_pages,
    .files = if (@hasDecl(project, "files")) project.files(files.File) else &.{},
    .schema = if (@hasDecl(project, "schema"))
        project.schema(migrations.Schema, migrations.Migration)
    else
        migrations.Schema.empty,
    .uses_pack = @hasDecl(project, "uses_pack") and project.uses_pack,
    .uses_pack_delete = @hasDecl(project, "uses_pack_delete") and project.uses_pack_delete,
    .development_assets = if (@hasDecl(project, "development_assets"))
        project.development_assets
    else
        null,
    .development_engine = if (@hasDecl(project, "development_engine"))
        project.development_engine
    else
        null,
};

const pointer: *const tables.Tables = &value;

comptime {
    // A test that imports this file is linked with the object too, whose name
    // this is.
    if (@import("root") == @This()) @export(&pointer, .{ .name = tables.symbol_name });
}

comptime {
    if (build_options.tables_checked) {
        // `check` goes over a value whose every count is bounded, and its texts
        // byte by byte: no loop here can go on, so none is counted.
        @setEvalBranchQuota(std.math.maxInt(u32));
        var said: tables_check.Said = .{};
        // All of it in the one error: nothing can be put after what the
        // compiler says.
        tables_check.check(&value, &said) catch @compileError(refusal(said.sentence()));
        // The other half of the start's `native.differs`: a server whose
        // handlers are compiled in is compiled with this same file, and one
        // without takes tables that name none.
        if (!build_options.handlers_compiled) {
            for (value.operations) |operation| if (operation.native) {
                @compileError(refusal("the server is compiled without the project's Zig " ++
                    "handlers, and the tables name one for the action " ++ operation.name));
            };
        }
    }
}

fn refusal(comptime sentence: []const u8) []const u8 {
    return "the project's tables are refused: " ++ sentence ++ "\n" ++
        "  = saved: the server built before is as it was\n" ++
        "  = why: the tables are what the build made of the project's actions, and no " ++
        "server starts on tables that break a rule\n" ++
        "  = help: it is a fault of Kissly, not of your project: report it, with these lines";
}

/// The object is data, and the compiler holds it to that: whatever can fail
/// a check when it runs, in a build with checks, calls one of these, and none
/// compiles. A function of a project file that is not worked out by the
/// compiler alone came in once by its return type, with everything that
/// prints a trace.
pub const panic = struct {
    // The compiler says this too, twice, after a refusal of the tables
    // (`refusal`), whose sentence it made with functions of this kind: then it
    // is no mistake of its own.
    const message = "a function is compiled into the tables' object, which is to be data " ++
        "only (after a refusal of the tables, above: no other mistake)";

    pub fn call(_: []const u8, _: ?usize) noreturn {
        @compileError(message);
    }

    fn with_nothing() noreturn {
        @compileError(message);
    }

    fn with_size(_: usize) noreturn {
        @compileError(message);
    }

    fn with_sizes(_: usize, _: usize) noreturn {
        @compileError(message);
    }

    fn with_any(_: anytype, _: anytype) noreturn {
        @compileError(message);
    }

    pub fn unwrapError(_: anyerror) noreturn {
        @compileError(message);
    }

    pub const sentinelMismatch = with_any;
    pub const inactiveUnionField = with_any;
    pub const outOfBounds = with_sizes;
    pub const startGreaterThanEnd = with_sizes;
    pub const sliceCastLenRemainder = with_size;
    pub const reachedUnreachable = with_nothing;
    pub const unwrapNull = with_nothing;
    pub const castToNull = with_nothing;
    pub const incorrectAlignment = with_nothing;
    pub const invalidErrorCode = with_nothing;
    pub const castTruncatedData = with_nothing;
    pub const negativeToUnsigned = with_nothing;
    pub const integerOverflow = with_nothing;
    pub const shlOverflow = with_nothing;
    pub const shrOverflow = with_nothing;
    pub const divideByZero = with_nothing;
    pub const exactDivisionRemainder = with_nothing;
    pub const integerPartOutOfBounds = with_nothing;
    pub const corruptSwitch = with_nothing;
    pub const shiftRhsTooBig = with_nothing;
    pub const invalidEnumValue = with_nothing;
    pub const forLenMismatch = with_nothing;
    pub const memcpyLenMismatch = with_nothing;
    pub const memcpyAlias = with_nothing;
    pub const noreturnReturned = with_nothing;
};
