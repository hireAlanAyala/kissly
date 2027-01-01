//! What the phases of an action are given and what they return.

const std = @import("std");
const assert = std.debug.assert;
const actions = @import("actions").actions;
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

const branches = @import("branches.zig");
const json = @import("json.zig");
const memory = @import("memory.zig");
const packs = @import("packs.zig");
const query_reader = @import("query.zig");

/// The operation's randomness, drawn by name from the CALL's seed.
pub const Random = @import("random.zig").Random;

/// The most bytes of JSON a route's data may be: the server's limit for
/// the project (`body_max` in `.framework`, or its default).
pub const body_max: u32 = if (@hasDecl(project, "body_max"))
    project.body_max
else
    protocol.http.body_max;

comptime {
    assert(body_max >= protocol.http.body_max_floor);
    assert(body_max <= protocol.http.body_max_ceiling);
}

/// What a route is given of its address: the parameters of its path and
/// those of its `// query`, each text, as the request has them.
pub const RouteParams = struct {
    /// Those the request gives a value: all of the path's, and of the
    /// query's the ones it holds.
    given: protocol.parse.RouteParams,
    /// The names of the route's `// query`, in the request or not.
    query_names: []const []const u8,

    /// The value of one, by its name in the route's match line; null when
    /// it is a query's that this request does not have. Another name is a
    /// mistake, never an absent value: it fails the request by name. The
    /// build refuses it first where it can read the name
    /// (`src/annotation_zig_phases.zig`).
    pub fn get(params: *const RouteParams, name: []const u8) ?[]const u8 {
        if (params.given.get(name)) |value| return value;
        for (params.query_names) |query_name| {
            if (std.mem.eql(u8, query_name, name)) return null;
        }
        params.refuse(name);
        return null;
    }

    /// The names there are, as a TypeScript route is told them when its id
    /// is undefined (`idEmptyWords`, `packages/ts/src/route_request.ts`).
    fn refuse(params: *const RouteParams, name: []const u8) void {
        // The name may be a visitor's text: shown as far as it is a word's.
        const most = names_shown_max;
        const text = query_reader.text_utf8(name[0..@min(name.len, most + 3)]);
        const shown = protocol.wire.text_cut(text, most);

        const paths = params.given.keys[0..params.given.len];
        var names = stdx.BoundedArrayType([]const u8, 2 * protocol.parse.max_route_params){};
        for (paths) |path_name| names.push(path_name);
        for (params.query_names) |query_name| {
            const held = for (paths) |path_name| {
                if (std.mem.eql(u8, path_name, query_name)) break true;
            } else false;
            if (!held) names.push(query_name);
        }
        var buffer: [names.buffer.len * (names_shown_max + 4)]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buffer);
        for (names.const_slice(), 0..) |each, index| {
            const separator = if (index == 0) "" else ", ";
            // Each is cut to the room it has.
            stream.writer().print("{s}`{s}`", .{
                separator, protocol.wire.text_cut(each, most),
            }) catch unreachable;
        }
        memory.refuse(.threw, "params.get(\"{s}\"): {s}{s}; the action did not run. Write the " ++
            "name as the route's `// match` or `// query` has it", .{
            shown,
            if (names.empty()) "this path has no parameters" else "this path's parameters are ",
            stream.getWritten(),
        });
    }

    /// The most bytes of a name that are shown in a refusal: a name is a
    /// word, and the refusal's own text is to be read past it.
    const names_shown_max = 64;
};

/// What a route gives: the action, the id it is about as text, 32
/// lowercase hex digits with or without dashes (null for none), and its
/// data, a struct of the action's own.
pub const Message = struct {
    operation: project.Operation,
    id: Id,
    /// The data as JSON: in the CALL's memory, so that text in it may
    /// have been in the route's own buffer.
    data: []const u8,

    /// The id as it was read when it was given: its text may have been in
    /// the route's own buffer. What is wrong with it is said when the
    /// route returns the message, and not before.
    const Id = union(enum) {
        none,
        some: u128,
        /// Text that is no id, as much of it as is shown: whoever sent the
        /// request wrote it, most likely, and the request is turned away.
        malformed: []const u8,
        /// Text of no bytes: a name misspelt, or a field the body did not
        /// hold. The route's own fault.
        empty,
    };

    pub fn init(comptime operation: project.Operation, id: ?[]const u8, data: anytype) Message {
        comptime {
            const info = @typeInfo(@TypeOf(data));
            if (info != .@"struct" or
                (info.@"struct".is_tuple and info.@"struct".fields.len > 0))
            {
                @compileError("the data of ." ++ @tagName(operation) ++ " is a struct, " ++
                    "`Data{ .name = name }`; this is " ++ @typeName(@TypeOf(data)));
            }
        }
        const given: Id = if (id) |text| id_read(text) else .none;
        return .{
            .operation = operation,
            .id = given,
            .data = switch (given) {
                .none, .some => data_write(data),
                // The action does not run.
                .malformed, .empty => "",
            },
        };
    }

    /// By the server's rule for an id in an address, which is every
    /// language's (`idParse`, `packages/ts/src/routing.ts`): 32 zeros are
    /// none either.
    fn id_read(text: []const u8) Id {
        if (text.len == 0) return .empty;
        if (protocol.parse.id_parse(text)) |id| return .{ .some = id };
        // A character that begins before the cut is whole within 3 bytes
        // more of it.
        const most = protocol.wire.declined_id_max;
        const start = query_reader.text_utf8(text[0..@min(text.len, most + 3)]);
        const shown = memory.allocator().dupe(u8, protocol.wire.text_cut(start, most)) catch {
            memory.refuse_full();
            return .empty;
        };
        if (memory.refused() == null) assert(shown.len > 0);
        return .{ .malformed = shown };
    }

    /// Empty when it was refused: the CALL fails when the route returns.
    fn data_write(data: anytype) []const u8 {
        const values = memory.allocator();
        const buffer = values.alloc(u8, body_max) catch {
            memory.refuse_full();
            return "";
        };
        var writer: json.Writer = .{
            .audience = .data,
            .buffer = buffer,
            .what = "the route's data (body_max)",
        };
        writer.value(data, "data", 0) catch return "";
        // What was not written is given back.
        const shrunk = values.resize(buffer, writer.used);
        assert(shrunk);
        assert(writer.used >= "{}".len);
        return buffer[0..writer.used];
    }
};

/// Who is signed in once the handle's writes are saved: the server's own
/// (`src/dte/message.zig`, `SessionChange`), name for name.
pub const Session = union(enum) {
    /// As it was.
    none,
    /// This browser is signed in as this user.
    sign_in: u128,
    /// This browser is signed out.
    sign_out,
    /// This user is signed out of every browser.
    revoke: u128,
    /// Both: this user is signed out of every browser, and in on this one.
    revoke_sign_in: u128,
};

pub const HandleResult = struct {
    /// Always written, `ok` too.
    status: project.Status,
    session: Session = .none,
    /// Of a status that is not `ok`: its writes are saved all the same.
    keep: bool = false,
};

/// Which call of which page an action is, as the browser's engine stated
/// it. Null for every action no such call started: a navigation, a form,
/// a live page drawn again, a cron's run, an action a worker names.
pub const CallOrder = struct {
    /// The page that called, a new one each time a page loads.
    page: u128,
    /// The page's calls, counted from 1 in the order it made them.
    order: u32,

    pub fn of(asked: *const protocol.wire.OperationContext) ?CallOrder {
        const call = asked.dispatch;
        // The CALL has both or neither (`operation_context_read`).
        assert(call.valid());
        if (call.page == 0) return null;
        return .{ .page = call.page, .order = call.order };
    }
};

/// Whether `Context` is the context of an action that runs with no
/// visitor: a cron's, and one a worker names. The build writes those it
/// can name into the table of actions (`unasked`), and a context is one
/// of them by being the same type.
fn unasked(comptime Context: type) bool {
    @setEvalBranchQuota(branches.project_max);
    for (std.meta.declarations(actions)) |action| {
        const Action = @field(actions, action.name);
        if (!@hasDecl(Action, "unasked")) continue;
        for (Action.unasked) |Each| {
            if (Each == Context) return true;
        }
    }
    return false;
}

/// The type of a context's `visitor`: `u128` where a visitor always asks,
/// and `?u128` in a cron and in an action a worker names, which run with
/// none.
fn VisitorType(comptime Context: type) type {
    return if (unasked(Context)) ?u128 else u128;
}

/// A visitor as a context of type `Visitor` holds it. Zero is how a CALL
/// says none, which the caller has refused for a context that takes one.
pub fn visitor_of(comptime Visitor: type, visitor: u128) Visitor {
    if (Visitor == u128) {
        assert(visitor != 0);
        return visitor;
    }
    comptime assert(Visitor == ?u128);
    return if (visitor == 0) null else visitor;
}

/// What a prefetch is given: the request, and who asks.
pub fn RequestContextType(comptime Data: type) type {
    data_check(Data);
    return struct {
        /// The route's id. Null for none, never zero.
        id: ?u128,
        data: Data,
        /// Who asks. In a cron and in an action a worker names it is
        /// `?u128`, null when nobody does.
        visitor: VisitorType(@This()),
        /// Null for nobody, never zero.
        user: ?u128,
        /// The operation's time, in milliseconds and in microseconds.
        now: i64,
        now_us: i64,
        random: Random,
        /// This action's name.
        action: []const u8,
        call: ?CallOrder,

        pub const request_data = Data;
    };
}

/// What a handle and a render are given: the same, with the rows of the
/// prefetch and the status the handle gave. In the handle, which gives
/// it, the status is `.ok`.
pub fn HandlerContextType(
    comptime Prefetch: type,
    comptime Data: type,
    comptime Status: type,
) type {
    data_check(Data);
    return struct {
        id: ?u128,
        data: Data,
        visitor: VisitorType(@This()),
        user: ?u128,
        now: i64,
        now_us: i64,
        random: Random,
        /// This action's name.
        action: []const u8,
        call: ?CallOrder,
        /// The packed files the data names, a field for each of its
        /// texts: null for one that names no file of this server.
        packs: packs.PacksType(Data) = .{},
        prefetched: Prefetch,
        status: Status,

        pub const handler_prefetch = Prefetch;
        pub const handler_data = Data;
        pub const handler_status = Status;
    };
}

/// What a worker is given: the id its handle dispatched it with, and the
/// data. No time and nobody who asks: a worker runs outside any operation.
pub fn WorkerContextType(comptime Data: type) type {
    data_check(Data);
    return struct {
        /// Never zero.
        id: u128,
        data: Data,

        pub const worker_data = Data;
    };
}

fn data_check(comptime Data: type) void {
    const info = @typeInfo(Data);
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("a route's data is a struct, `pub const Data = struct { name: " ++
            "[]const u8 };`; this is " ++ @typeName(Data));
    }
}
