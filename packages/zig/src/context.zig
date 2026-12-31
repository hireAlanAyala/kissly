//! What the phases of an action are given and what they return.

const std = @import("std");
const assert = std.debug.assert;
const project = @import("project");
const protocol = @import("protocol");

const json = @import("json.zig");
const memory = @import("memory.zig");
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

/// Who is signed in once the handle's writes are saved.
pub const Session = union(enum) {
    /// As it was.
    none,
    /// Signed in as this user.
    sign_in: u128,
    /// Signed out.
    sign_out,
};

pub const HandleResult = struct {
    /// Always written, `ok` too.
    status: project.Status,
    session: Session = .none,
};

/// What a prefetch is given: the request, and who asks.
pub fn RequestContextType(comptime Data: type) type {
    data_check(Data);
    return struct {
        /// The route's id. Null for none, never zero.
        id: ?u128,
        data: Data,
        visitor: u128,
        /// Null for nobody, never zero.
        user: ?u128,
        /// The operation's time, in milliseconds and in microseconds.
        now: i64,
        now_us: i64,
        random: Random,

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
        visitor: u128,
        user: ?u128,
        now: i64,
        now_us: i64,
        random: Random,
        prefetched: Prefetch,
        status: Status,

        pub const handler_prefetch = Prefetch;
        pub const handler_data = Data;
        pub const handler_status = Status;
    };
}

fn data_check(comptime Data: type) void {
    const info = @typeInfo(Data);
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("a route's data is a struct, `pub const Data = struct { name: " ++
            "[]const u8 };`; this is " ++ @typeName(Data));
    }
}
