//! An action's phases held to their shapes when the project is compiled.
//! A phase that has another is refused in words, with the action, the
//! phase, and the shape it has; what is wrong inside one points at the
//! developer's line by itself.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");

const branches = @import("branches.zig");
const context = @import("context.zig");
const Page = @import("page.zig").Page;
const protocol = @import("protocol");
const ReadDb = @import("worker.zig").ReadDb;
const storage = @import("storage.zig");

const operations_count = @typeInfo(project.Operation).@"enum".fields.len;

/// What the adapter needs to know of an action to run it. One with a
/// route is a request's, and has a render; one with none is a cron's or
/// one a worker names, which have a prefetch and a handle and no more.
pub fn ActionType(comptime name: []const u8, comptime Phases: type) type {
    const routed = @hasDecl(Phases, "route");
    const Context = if (routed) render_context(name, Phases) else handle_context(name, Phases);
    return struct {
        pub const operation = @field(project.Operation, name);
        pub const phases = Phases;
        pub const HandlerContext = Context;
        pub const Prefetch = Context.handler_prefetch;
        pub const Data = Context.handler_data;
        pub const Status = Context.handler_status;
        pub const RequestContext = context.RequestContextType(Data);
        /// Whether a request reaches it.
        pub const asked = routed;
        /// Whether it runs with no visitor: a cron's run, and an action a
        /// worker names or that runs when one fails.
        pub const unasked = @FieldType(Context, "visitor") == ?u128;
        pub const cron = project.cron_intervals_ms[@intFromEnum(operation)] != null;
        /// Whether it is the action some worker's failed run ends in.
        pub const failure = failure: {
            @setEvalBranchQuota(branches.project_max);
            break :failure for (project.worker_failures) |failed| {
                if (failed == operation) break true;
            } else false;
        };

        comptime {
            @setEvalBranchQuota(branches.action_max);
            // What the last lifecycle says of the action, before the others
            // are held to it.
            keys_check(name, Prefetch);
            status_check(name, Status);
            if (routed) route_check(name, @TypeOf(Phases.route));
            prefetch_check(name, @TypeOf(Phases.prefetch), RequestContext, Prefetch);
            handle_check(name, @TypeOf(Phases.handle), Context);
            visitor_check(name, routed, Context, RequestContext);
        }
    };
}

/// What the adapter needs to know of a worker to run it.
pub fn WorkerType(comptime name: []const u8, comptime Phases: type) type {
    const Function = @TypeOf(Phases.worker);
    const Context = parameter(.worker, name, Function, 0);
    if (@typeInfo(Context) != .@"struct" or !@hasDecl(Context, "worker_data")) {
        refuse(.worker, name, Function, "its first parameter is not the worker's context");
    }
    if (parameter(.worker, name, Function, 1) != *ReadDb) {
        refuse(.worker, name, Function, "its second parameter is not the db a worker reads");
    }
    if (@typeInfo(Function).@"fn".params.len > 2) {
        refuse(.worker, name, Function, "it takes too many parameters");
    }
    const Returned = @typeInfo(Function).@"fn".return_type orelse
        refuse(.worker, name, Function, "what it returns is not one type");
    const info = @typeInfo(Returned);
    if (info != .error_union or info.error_union.payload != void) {
        refuse(.worker, name, Function, "it returns `!void`: nothing, or an error, which is " ++
            "a failed run. What it did is the action it names, `t.action.<name>(ctx.id, data);`");
    }
    if (name.len > protocol.wire.worker_name_max) {
        @compileError(std.fmt.comptimePrint("[worker] .{s}: its name is {d} bytes; the most " ++
            "is {d} (worker_name_max)", .{ name, name.len, protocol.wire.worker_name_max }));
    }
    return struct {
        pub const operation = @field(project.Operation, name);
        pub const run = Phases.worker;
        pub const Data = Context.worker_data;
        pub const WorkerContext = Context;
    };
}

/// The data a worker is dispatched with: its context's. Its first
/// parameter alone is read, so that a handle can be compiled before the
/// worker it dispatches is.
pub fn worker_data(comptime name: []const u8, comptime Phases: type) type {
    const Function = @TypeOf(Phases.worker);
    const Context = parameter(.worker, name, Function, 0);
    if (@typeInfo(Context) != .@"struct" or !@hasDecl(Context, "worker_data")) {
        refuse(.worker, name, Function, "its first parameter is not the worker's context");
    }
    return Context.worker_data;
}

/// The data an action is named with: its handle's context's.
pub fn action_data(comptime name: []const u8, comptime Phases: type) type {
    return handle_context(name, Phases).handler_data;
}

/// An action that runs with no visitor says so in the type of its
/// `ctx.visitor`, in the prefetch and in the handle alike. The build
/// tells the adapter which contexts those are by their names in the
/// action's file.
fn visitor_check(
    comptime name: []const u8,
    comptime routed: bool,
    comptime Context: type,
    comptime RequestContext: type,
) void {
    const handle_unasked = @FieldType(Context, "visitor") == ?u128;
    const prefetch_unasked = @FieldType(RequestContext, "visitor") == ?u128;
    if (handle_unasked == prefetch_unasked and (routed or handle_unasked)) return;
    const which = if (!handle_unasked) "handle" else "prefetch";
    @compileError("[" ++ which ++ "] ." ++ name ++ ": no visitor asks for this action every " ++
        "time it runs, so its `ctx.visitor` is a `?u128`, and the build finds the type by a " ++
        "public name in the action's file. Give the context of its " ++ which ++ " one, `pub " ++
        "const " ++ (if (handle_unasked) "Request = t.RequestContext(Data);" else "Context = " ++
        "t.HandlerContext(Prefetch, Data, Status);") ++ "`, and run `kissly build`");
}

const Shape = enum {
    route,
    prefetch,
    handle,
    render,
    worker,

    fn text(shape: Shape) []const u8 {
        return switch (shape) {
            .route => "`pub fn route(params: t.RouteParams, body: []const u8) ?t.Message`",
            .prefetch => "`pub fn prefetch(ctx: t.RequestContext(Data), storage: " ++
                "*t.Storage) t.Queries(Prefetch)`",
            .handle => "`pub fn handle(ctx: t.HandlerContext(Prefetch, Data, Status), " ++
                "db: *t.Db) t.HandleResult`",
            .render => "`pub fn render(ctx: t.HandlerContext(Prefetch, Data, Status), " ++
                "page: *t.Page) void`",
            .worker => "`pub fn <name>(ctx: t.WorkerContext(Data), db: *t.ReadDb) !void`",
        };
    }

    /// Where an error of the phase goes.
    fn settled(shape: Shape) []const u8 {
        return switch (shape) {
            .route => "returns null for a request that is not to be answered",
            .prefetch => "leaves what can fail to the route, which returns null",
            .handle => "returns a status, which the render puts in words",
            .render => "puts something on the page",
            .worker => unreachable,
        };
    }
};

fn refuse(
    comptime shape: Shape,
    comptime name: []const u8,
    comptime Found: type,
    comptime why: []const u8,
) noreturn {
    @compileError("[" ++ @tagName(shape) ++ "] ." ++ name ++ ": " ++ why ++ ". It is " ++
        shape.text() ++ "; this one is `" ++ @typeName(Found) ++ "`");
}

/// The type of a phase's parameter, refusing the phase when it is not a
/// function of that many, each of a type it says.
fn parameter(
    comptime shape: Shape,
    comptime name: []const u8,
    comptime Function: type,
    comptime index: usize,
) type {
    const info = @typeInfo(Function);
    if (info != .@"fn") refuse(shape, name, Function, "it is not a function");
    const params = info.@"fn".params;
    if (index >= params.len) refuse(shape, name, Function, "it takes too few parameters");
    return params[index].type orelse
        refuse(shape, name, Function, "a parameter of it is `anytype`: say its type");
}

fn returned(comptime shape: Shape, comptime name: []const u8, comptime Function: type) type {
    // Said first: the compiler infers what `!` returns only when it is
    // called, and then it is no one type.
    const Returned = @typeInfo(Function).@"fn".return_type orelse
        refuse(shape, name, Function, "what it returns is not one type");
    if (@typeInfo(Returned) == .error_union) {
        refuse(shape, name, Function, "a phase returns no error: a helper may, and the phase " ++
            "catches it and " ++ shape.settled());
    }
    return Returned;
}

fn render_context(comptime name: []const u8, comptime Phases: type) type {
    const Function = @TypeOf(Phases.render);
    const Context = parameter(.render, name, Function, 0);
    if (@typeInfo(Context) != .@"struct" or !@hasDecl(Context, "handler_prefetch")) {
        refuse(.render, name, Function, "its first parameter is not the handler's context");
    }
    const Returned = returned(.render, name, Function);
    if (@typeInfo(Function).@"fn".params.len == 1) {
        refuse(.render, name, Function, "it is not given the page, which it writes its answer " ++
            "on: `page.html(markup, .{});`");
    }
    if (@typeInfo(Function).@"fn".params.len > 2) {
        refuse(.render, name, Function, "it takes too many parameters");
    }
    if (parameter(.render, name, Function, 1) != *Page) {
        refuse(.render, name, Function, "its second parameter is not the page");
    }
    if (Returned != void) refuse(.render, name, Function, "it returns nothing: what it answers " ++
        "is what it writes on the page");
    return Context;
}

/// The context of an action with no render: its handle's.
fn handle_context(comptime name: []const u8, comptime Phases: type) type {
    const Function = @TypeOf(Phases.handle);
    const Context = parameter(.handle, name, Function, 0);
    if (@typeInfo(Context) != .@"struct" or !@hasDecl(Context, "handler_prefetch")) {
        refuse(.handle, name, Function, "its first parameter is not the handler's context");
    }
    return Context;
}

fn route_check(comptime name: []const u8, comptime Function: type) void {
    if (@typeInfo(Function) == .@"fn") _ = returned(.route, name, Function);
    if (Function != fn (context.RouteParams, []const u8) ?context.Message) {
        refuse(.route, name, Function, "it is not a route's shape");
    }
}

fn prefetch_check(
    comptime name: []const u8,
    comptime Function: type,
    comptime RequestContext: type,
    comptime Prefetch: type,
) void {
    if (parameter(.prefetch, name, Function, 0) != RequestContext) {
        refuse(.prefetch, name, Function, "its context is not the request's, of the same " ++
            "data as the render's");
    }
    if (parameter(.prefetch, name, Function, 1) != *storage.Storage) {
        refuse(.prefetch, name, Function, "its second parameter is not the storage");
    }
    if (@typeInfo(Function).@"fn".params.len > 2) {
        refuse(.prefetch, name, Function, "it takes too many parameters");
    }
    if (returned(.prefetch, name, Function) != storage.QueriesType(Prefetch)) {
        refuse(.prefetch, name, Function, "it does not return the reads of the render's " ++
            "Prefetch");
    }
}

fn handle_check(
    comptime name: []const u8,
    comptime Function: type,
    comptime Context: type,
) void {
    if (parameter(.handle, name, Function, 0) != Context) {
        refuse(.handle, name, Function, "its context is not the one its render is given");
    }
    if (parameter(.handle, name, Function, 1) != *storage.Db) {
        refuse(.handle, name, Function, "its second parameter is not the db");
    }
    if (@typeInfo(Function).@"fn".params.len > 2) {
        refuse(.handle, name, Function, "it takes too many parameters");
    }
    if (returned(.handle, name, Function) != context.HandleResult) {
        refuse(.handle, name, Function, "it does not return a t.HandleResult");
    }
}

/// The names of the reads as the build read them out of the source, which
/// the server holds the first trip's answer to, are the struct's fields.
fn keys_check(comptime name: []const u8, comptime Prefetch: type) void {
    @setEvalBranchQuota(branches.action_max);
    const keys = project.prefetch_keys[@intFromEnum(@field(project.Operation, name))];
    const fields = storage.prefetch_fields(Prefetch);
    const same = keys.len == fields.len and for (keys, fields) |key, field| {
        if (!std.mem.eql(u8, key, field.name)) break false;
    } else true;
    if (!same) @compileError("[prefetch] ." ++ name ++ ": the fields of " ++
        @typeName(Prefetch) ++ " are not the reads the build found: run `kissly build`");
}

/// Every status the build read in the handle is one the render can be
/// given.
fn status_check(comptime name: []const u8, comptime Status: type) void {
    @setEvalBranchQuota(branches.action_max);
    if (@typeInfo(Status) != .@"enum") @compileError("[handle] ." ++ name ++ ": its Status is " ++
        "an enum, `pub const Status = enum { ok, not_found };`; this is " ++ @typeName(Status));
    for (project.operation_statuses[@intFromEnum(@field(project.Operation, name))]) |status| {
        if (!@hasField(Status, @tagName(status))) @compileError("[handle] ." ++ name ++
            ": it answers `." ++ @tagName(status) ++ "`, which " ++ @typeName(Status) ++
            " does not have");
    }
}

comptime {
    // The tables read above are indexed by the operation's number.
    assert(project.prefetch_keys.len >= operations_count);
    assert(project.operation_statuses.len >= operations_count);
}
