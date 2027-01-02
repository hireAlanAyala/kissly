//! The edge between the framework and a project's Zig handlers compiled into
//! the server.
//!
//! The framework knows an operation and a status as numbers, whose names are
//! in the project's tables (`dte/tables.zig`). A Zig handler is code, and is
//! typed by the project's own enums: its message is of one of the project's
//! operations and has a body of the operation's type, and its handle returns
//! one of the project's statuses. Everything that is typed so is here, and
//! whatever passes between the two is turned from one into the other here
//! and nowhere else.
//!
//! Only the reference shop (`examples/ecommerce-zig/`), the sidecar
//! simulation's one operation and the packs test's project have such
//! handlers. The table is empty in the server of every user's project, and
//! then nothing below can be called: every function asks for a handler first.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");

const App = @import("app.zig");
const fw_message = @import("dte/message.zig");
const fw_worker = @import("dte/worker.zig");
const parse = @import("dte/parse.zig");
const project_shapes = @import("dte/project.zig");
const http = @import("dte/http.zig");
const protocol = @import("dte/protocol.zig");
const route_table = @import("dte/route_table.zig");
const state_machine = @import("state_machine.zig");
const tables_file = @import("dte/tables.zig");
const tables_prepared = @import("dte/tables_prepared.zig");
const HandlerDispatchType = @import("dte/handler_dispatch.zig").HandlerDispatchType;

/// The message as a Zig handler is given it, and as its `route` makes it.
pub const Message = fw_message.MessageType(project.Operation, body_max, project.handlers);

/// The largest body of a message, as the tables have it (`App.body_max`): the
/// compiler is to know it, for a handler's message is a value of this size.
/// The start compares the two (`differs`).
const body_max: u32 = body_max: {
    @setEvalBranchQuota(project_shapes.branches_max);
    const request_body_max: u32 = if (@hasDecl(project, "request_body_max"))
        project.request_body_max
    else
        http.body_max;
    const route_body_max: u32 = if (@hasDecl(project, "body_max"))
        project.body_max
    else
        request_body_max;
    break :body_max tables_prepared.body_max_of(route_body_max, &project.worker_timeouts_ms);
};

/// What a Zig handler's `handle` returns.
pub const HandleResult = struct {
    status: project.Status = .ok,
    session: fw_message.SessionChange = .none,
};

/// What a Zig handle dispatches workers through:
/// `worker.<name>(id, body)`, one name per worker operation.
pub const worker: fw_worker.WorkerType(project.Operation) = .{};

/// The project's Zig handlers, by operation. Its functions take the project's
/// types: the framework calls the ones below.
pub const dispatch = HandlerDispatchType(
    project.Operation,
    Message,
    project.Status,
    HandleResult,
    project.handlers,
);

/// What a prefetch found, tagged by the project's operation. The framework
/// keeps it between the phases and looks into none.
pub const PrefetchCache = dispatch.PrefetchCache;

comptime {
    // A message is given to the other side as it lies in memory: the same
    // fields, and then the body, whose size the start compares (`differs`).
    assert(@sizeOf(Message) == App.Message.size_of(body_max));
    assert(@alignOf(Message) == @alignOf(App.Message));
    assert(Message.body_offset == App.Message.body_offset);
    for (@typeInfo(App.Message).@"struct".fields) |field| {
        assert(@offsetOf(Message, field.name) == @offsetOf(App.Message, field.name));
    }
    assert(@typeInfo(Message).@"struct".fields.len ==
        @typeInfo(App.Message).@"struct".fields.len + 1);
    // And a number is the same number.
    assert(@typeInfo(project.Operation).@"enum".tag_type ==
        @typeInfo(App.Operation).@"enum".tag_type);
    assert(@typeInfo(project.Status).@"enum".tag_type ==
        @typeInfo(App.Status).@"enum".tag_type);
    assert(@intFromEnum(project.Operation.root) == @intFromEnum(App.Operation.root));
    assert(@intFromEnum(project.Status.ok) == @intFromEnum(App.Status.ok));
}

/// An operation that has a Zig handler, by its name and its number.
pub const Handler = struct { name: []const u8, value: protocol.OperationValue };

/// The handlers compiled into this program.
pub const handlers: []const Handler = handlers: {
    @setEvalBranchQuota(project_shapes.branches_max);
    const declarations = @typeInfo(project.handlers).@"struct".decls;
    var made: [declarations.len]Handler = undefined;
    for (declarations, &made) |declaration, *target| target.* = .{
        .name = declaration.name,
        .value = @intFromEnum(@field(project.Operation, declaration.name)),
    };
    const final = made;
    break :handlers &final;
};

/// Whether each number is an operation's that has a handler here.
const handled: [handled_end]bool = handled: {
    @setEvalBranchQuota(project_shapes.branches_max);
    var made = [_]bool{false} ** handled_end;
    for (handlers) |handler| made[handler.value] = true;
    break :handled made;
};

const handled_end = end: {
    @setEvalBranchQuota(project_shapes.branches_max);
    // `root`, which has none: a table of no place could not be asked.
    var end: usize = 1;
    for (handlers) |handler| end = @max(end, @as(usize, handler.value) + 1);
    break :end end;
};

/// The project's own enum for an operation that runs here. That the tables
/// call it native and that its handler is compiled in are two sources of one
/// fact, which the start compared (`differs`).
fn operation_typed(operation: App.Operation) project.Operation {
    const value = @intFromEnum(operation);
    assert(App.operation_is_native(operation));
    assert(value < handled.len);
    assert(handled[value]);
    return @enumFromInt(value);
}

/// The framework's message as a handler is given it: the same bytes.
pub fn message_typed(message: *const App.Message) *const Message {
    assert(@intFromEnum(operation_typed(message.operation)) ==
        @intFromEnum(message.operation));
    return @ptrCast(message);
}

/// A handler's message as the framework carries it: the same bytes.
pub fn message_numbered(message: *const Message) *const App.Message {
    const numbered: *const App.Message = @ptrCast(message);
    assert(operation_typed(numbered.operation) == message.operation);
    return numbered;
}

/// Memory of a handler's message, for the framework to have one made in.
pub fn message_memory(message: *Message) *App.Message {
    return @ptrCast(message);
}

/// Make in `message` the message that the handler's `route` makes of a request
/// for the route `found`. False where it refuses the request, and for a route
/// whose operation is the sidecar's: `message` is then not written.
pub fn route(
    found: *const route_table.Found,
    raw_path: []const u8,
    body: []const u8,
    message: *App.Message,
) bool {
    const query_sep = std.mem.indexOfScalar(u8, raw_path, '?');
    const query_string = if (query_sep) |q| raw_path[q + 1 ..] else "";

    // A route is data; the native handler, if the operation has one, is found
    // through the dispatch table: its `route` is the function under the
    // operation's `[route]`. A sidecar operation's route function runs in the
    // sidecar, not here.
    const entry = &App.routes()[found.index];
    if (!App.operation_is_native(entry.operation)) return false;
    var params = found.params;
    for (entry.query_params) |name| {
        if (parse.query_param(query_string, name)) |value| {
            params.keys[params.len] = name;
            params.values[params.len] = value;
            params.len += 1;
        }
    }
    @setEvalBranchQuota(project_shapes.branches_max);
    switch (operation_typed(entry.operation)) {
        inline else => |operation| {
            const HandlerType = dispatch.HandlerType(operation);
            // `operation_typed`: it has one.
            if (HandlerType == void) unreachable;
            const typed: *Message = @ptrCast(message);
            typed.* = HandlerType.route(params, body) orelse return false;
            assert(typed.operation == operation);
            return true;
        },
    }
}

/// The handler's `prefetch`; null when the storage was busy.
pub fn prefetch(storage: anytype, message: *const App.Message) ?PrefetchCache {
    const typed = message_typed(message);
    const cache = dispatch.dispatch_prefetch(storage, typed) orelse return null;
    assert(std.meta.activeTag(cache) == typed.operation);
    return cache;
}

/// The handler's `handle`, its status as the framework's number.
pub fn execute(
    cache: PrefetchCache,
    message: *const App.Message,
    fw: anytype,
    db: anytype,
    dispatches: *fw_worker.DispatchScope,
) state_machine.HandleResult {
    const typed = message_typed(message);
    assert(std.meta.activeTag(cache) == typed.operation);
    const result = dispatch.dispatch_execute(cache, typed.*, fw, db, dispatches);
    return result_numbered(result);
}

/// A handler's status as the framework's number.
pub fn status_numbered(status: project.Status) App.Status {
    return @enumFromInt(@intFromEnum(status));
}

/// The framework's status as a handler knows it. The project's enum has every
/// status a handle returned, and the compiler's own check refuses a number
/// that is none's.
pub fn status_typed(status: App.Status) project.Status {
    return @enumFromInt(@intFromEnum(status));
}

/// Field by field: one that is added to either does not compile until it is
/// carried over here.
fn result_numbered(result: HandleResult) state_machine.HandleResult {
    comptime assert(@typeInfo(HandleResult).@"struct".fields.len == 2);
    comptime assert(@typeInfo(state_machine.HandleResult).@"struct".fields.len == 2);
    return .{
        .status = status_numbered(result.status),
        .session = result.session,
    };
}

/// The handler's `render`.
pub fn render(
    cache: PrefetchCache,
    operation: App.Operation,
    status: App.Status,
    fw: anytype,
    render_buf: []u8,
    storage: anytype,
) []const u8 {
    const typed = operation_typed(operation);
    assert(std.meta.activeTag(cache) == typed);
    return dispatch.dispatch_render(
        cache,
        typed,
        status_typed(status),
        fw,
        render_buf,
        storage,
    );
}

/// Validate a message's body for its operation: the `input_valid` of the
/// operation's entry in the project's `fuzz_hooks` (`fuzz_messages.zig`),
/// where it has one, otherwise true. Used by the fuzzer and the benchmark to
/// filter random messages before calling prefetch/commit. Only they call it,
/// so only a project with `fuzz_messages` compiles it: a project with no Zig
/// code has none.
pub fn input_valid(message: Message) bool {
    return switch (message.operation) {
        .root => false,
        inline else => |operation| {
            // Sidecar-only — no native validation.
            if (comptime dispatch.is_sidecar_operation(operation)) return true;
            const hooks = @field(project.fuzz_messages.fuzz_hooks, @tagName(operation));
            if (@hasDecl(hooks, "input_valid")) return hooks.input_valid(message);
            return true; // no custom validation
        },
    };
}

/// How the handlers compiled into this program and the project's tables do
/// not agree.
pub const Difference = union(enum) {
    /// The tables say that this operation has a Zig handler, and it has none
    /// here.
    absent: []const u8,
    /// This operation has a Zig handler here, and the tables do not say so,
    /// or give the operation another number.
    unsaid: []const u8,
    /// A handler here may return this status, and the tables have another
    /// under its number, or none.
    status: []const u8,
    /// A message of the handlers compiled in, this one's among them, has room
    /// for another length of body than the tables' limit.
    body: []const u8,
};

/// Whether `tables` and the handlers compiled into this program are of one
/// project; null when they are. Asked at the start, of tables that passed
/// every other check: after it an operation the tables call native is called
/// by its number.
pub fn differs(tables: *const tables_file.Tables) ?Difference {
    if (handlers_differ(tables, handlers)) |difference| return difference;
    if (handlers.len == 0) return null;
    if (body_max != tables_prepared.body_max_of(
        tables.route_body_max,
        tables.worker_timeouts_ms,
    )) return .{ .body = handlers[0].name };
    for (std.enums.values(project.Status)) |status| {
        const value = @intFromEnum(status);
        if (value >= tables.status_names.len or
            !std.mem.eql(u8, tables.status_names[value], @tagName(status)))
        {
            return .{ .status = @tagName(status) };
        }
    }
    return null;
}

fn handlers_differ(
    tables: *const tables_file.Tables,
    compiled: []const Handler,
) ?Difference {
    var native_count: usize = 0;
    for (tables.operations, 0..) |*said, value| {
        if (!said.native) continue;
        assert(said.exists);
        native_count += 1;
        const found = for (compiled) |handler| {
            if (handler.value == value and std.mem.eql(u8, handler.name, said.name)) break true;
        } else false;
        if (!found) return .{ .absent = said.name };
    }
    for (compiled) |handler| {
        if (handler.value >= tables.operations.len) return .{ .unsaid = handler.name };
        const said = &tables.operations[handler.value];
        if (!said.native) return .{ .unsaid = handler.name };
        // The first pass found a handler of this name for the number, and the
        // compiler gives each number one.
        assert(std.mem.eql(u8, said.name, handler.name));
    }
    assert(native_count == compiled.len);
    return null;
}

const testing = std.testing;

test "native: the handlers compiled in are the ones the linked tables name" {
    try testing.expectEqual(null, differs(tables_file.get()));
    var count: usize = 0;
    var operations = App.operations();
    while (operations.next()) |operation| {
        const value = @intFromEnum(operation);
        const compiled = value < handled.len and handled[value];
        try testing.expectEqual(compiled, App.operation_is_native(operation));
        count += @intFromBool(compiled);
    }
    try testing.expectEqual(handlers.len, count);
}

test "native: tables and handlers that are not of one project differ" {
    const absent: tables_file.OperationSaid = .{
        .exists = false,
        .native = false,
        .mutation = false,
        .worker = false,
        .name = "",
    };
    var operations = [_]tables_file.OperationSaid{absent} ** 4;
    operations[0] = absent;
    operations[0].exists = true;
    operations[0].name = "root";
    operations[1] = .{
        .exists = true,
        .native = true,
        .mutation = true,
        .worker = false,
        .name = "pay",
    };
    operations[3] = operations[1];
    operations[3].native = false;
    operations[3].name = "refund";
    var tables = tables_file.get().*;
    tables.operations = &operations;

    const pay: Handler = .{ .name = "pay", .value = 1 };
    try testing.expectEqual(null, handlers_differ(&tables, &.{pay}));
    // Compiled without the handlers, and with one the tables do not have.
    try testing.expectEqualStrings("pay", handlers_differ(&tables, &.{}).?.absent);
    for ([_]protocol.OperationValue{ 2, 3, 4, 65_535 }) |value| {
        const refund: Handler = .{ .name = "refund", .value = value };
        const difference = handlers_differ(&tables, &.{ pay, refund }).?;
        try testing.expectEqualStrings("refund", difference.unsaid);
    }
    // The same number under another name, and the same name under another.
    const other_name: Handler = .{ .name = "paid", .value = 1 };
    try testing.expectEqualStrings("pay", handlers_differ(&tables, &.{other_name}).?.absent);
    const other_number: Handler = .{ .name = "pay", .value = 3 };
    try testing.expectEqualStrings("pay", handlers_differ(&tables, &.{other_number}).?.absent);
}

test "native: tables with another body limit differ" {
    if (handlers.len == 0) return error.SkipZigTest;
    // More than what a worker's failure is given, so that it decides.
    var tables = tables_file.get().*;
    tables.route_body_max = http.body_max_ceiling;
    try testing.expectEqualStrings(handlers[0].name, differs(&tables).?.body);
}

test "native: a status with another number in the tables differs" {
    if (handlers.len == 0) return error.SkipZigTest;
    var tables = tables_file.get().*;
    tables.status_names = tables.status_names[0 .. tables.status_names.len - 1];
    const last = tables_file.get().status_names[tables.status_names.len];
    try testing.expectEqualStrings(last, differs(&tables).?.status);
}
