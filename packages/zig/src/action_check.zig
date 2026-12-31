//! An action's phases held to their shapes when the project is compiled.
//! A phase that has another is refused in words, with the action, the
//! phase, and the shape it has; what is wrong inside one points at the
//! developer's line by itself.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");

const context = @import("context.zig");
const memory = @import("memory.zig");
const Page = @import("page.zig").Page;
const storage = @import("storage.zig");

const operations_count = @typeInfo(project.Operation).@"enum".fields.len;

/// What the adapter needs to know of an action to run it.
pub fn ActionType(comptime name: []const u8, comptime Phases: type) type {
    const Context = render_context(name, Phases);
    return struct {
        pub const operation = @field(project.Operation, name);
        pub const phases = Phases;
        pub const HandlerContext = Context;
        pub const Prefetch = Context.handler_prefetch;
        pub const Data = Context.handler_data;
        pub const Status = Context.handler_status;
        pub const RequestContext = context.RequestContextType(Data);
        /// The render writes on a page; else it returns its markup.
        pub const render_on_page = @typeInfo(@TypeOf(Phases.render)).@"fn".params.len == 2;
        pub const handle_skipped = @TypeOf(Phases.handle) == @TypeOf(null);

        comptime {
            // What the render says of the action, before the other phases
            // are held to it.
            keys_check(name, Prefetch);
            status_check(name, Status);
            size_check(name, Context);
            route_check(name, @TypeOf(Phases.route));
            prefetch_check(name, @TypeOf(Phases.prefetch), RequestContext, Prefetch);
            if (!handle_skipped) handle_check(name, @TypeOf(Phases.handle), Context);
        }
    };
}

const Shape = enum {
    route,
    prefetch,
    handle,
    render,

    fn text(shape: Shape) []const u8 {
        return switch (shape) {
            .route => "`pub fn route(params: t.RouteParams, body: []const u8) ?t.Message`",
            .prefetch => "`pub fn prefetch(ctx: t.RequestContextType(Data), storage: " ++
                "*t.Storage) t.Queries(Prefetch)`",
            .handle => "`pub fn handle(ctx: t.HandlerContextType(Prefetch, Data, Status), " ++
                "db: *t.Db) t.HandleResult`",
            .render => "`pub fn render(ctx: t.HandlerContextType(Prefetch, Data, Status), " ++
                "page: *t.Page) void`, or without the page and returning `[]const u8`",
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
    return @typeInfo(Function).@"fn".return_type orelse
        refuse(shape, name, Function, "what it returns is not one type");
}

fn render_context(comptime name: []const u8, comptime Phases: type) type {
    const Function = @TypeOf(Phases.render);
    const Context = parameter(.render, name, Function, 0);
    if (@typeInfo(Context) != .@"struct" or !@hasDecl(Context, "handler_prefetch")) {
        refuse(.render, name, Function, "its first parameter is not the handler's context");
    }
    const Returned = returned(.render, name, Function);
    const params_count = @typeInfo(Function).@"fn".params.len;
    if (params_count == 1) {
        if (Returned != []const u8) refuse(.render, name, Function, "given no page, it " ++
            "returns its markup");
        return Context;
    }
    if (params_count > 2) refuse(.render, name, Function, "it takes too many parameters");
    if (parameter(.render, name, Function, 1) != *Page) {
        refuse(.render, name, Function, "its second parameter is not the page");
    }
    if (Returned != void) refuse(.render, name, Function, "given a page, it returns nothing");
    return Context;
}

fn route_check(comptime name: []const u8, comptime Function: type) void {
    if (Function != fn (protocol.parse.RouteParams, []const u8) ?context.Message) {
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
    @setEvalBranchQuota(10_000);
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
    @setEvalBranchQuota(100_000);
    if (@typeInfo(Status) != .@"enum") @compileError("[handle] ." ++ name ++ ": its Status is " ++
        "an enum, `pub const Status = enum { ok, not_found };`; this is " ++ @typeName(Status));
    for (project.operation_statuses[@intFromEnum(@field(project.Operation, name))]) |status| {
        if (!@hasField(Status, @tagName(status))) @compileError("[handle] ." ++ name ++
            ": it answers `." ++ @tagName(status) ++ "`, which " ++ @typeName(Status) ++
            " does not have");
    }
}

fn size_check(comptime name: []const u8, comptime Context: type) void {
    if (@sizeOf(Context) > memory.context_size_max) {
        @compileError(std.fmt.comptimePrint("[prefetch] .{s}: its rows and data take {d} " ++
            "bytes when its lists are full; the most is {d} (context_size_max). Give a list " ++
            "a smaller length, or read less of each row", .{
            name, @sizeOf(Context), memory.context_size_max,
        }));
    }
}

comptime {
    // The tables read above are indexed by the operation's number.
    assert(project.prefetch_keys.len >= operations_count);
    assert(project.operation_statuses.len >= operations_count);
}
