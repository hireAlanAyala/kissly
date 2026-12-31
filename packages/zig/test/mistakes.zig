//! Actions that are not of their shape: each is refused when it is
//! compiled, in words that name the action and the phase. `build.zig`
//! compiles this file once for each, and holds the compiler's error to
//! the words beside the mistake's name (`adapter_mistakes`).

const std = @import("std");
const t = @import("kissly");
const app = @import("actions").actions;
const items = app.get_item;

const name = @import("mistake").name;

/// The app's reading action, whole but for what a mistake takes the place
/// of.
const Prefetch = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_prefetch;
const Status = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_status;
const Data = @typeInfo(@TypeOf(items.render)).@"fn".params[0].type.?.handler_data;
const Request = t.RequestContextType(Data);

fn chosen(comptime phase: []const u8, comptime mistaken: []const u8) bool {
    return std.mem.eql(u8, name, phase ++ "_" ++ mistaken);
}

const actions = struct {
    pub const get_item = struct {
        pub const route = if (chosen("route", "shape")) mistakes.route_shape else items.route;
        pub const prefetch = if (chosen("prefetch", "row"))
            mistakes.prefetch_row
        else if (chosen("prefetch", "anytype"))
            mistakes.prefetch_anytype
        else
            items.prefetch;
        pub const handle = if (chosen("handle", "returns"))
            mistakes.handle_returns
        else
            items.handle;
        pub const render = if (chosen("render", "page"))
            mistakes.render_page
        else if (chosen("render", "status"))
            mistakes.render_status
        else if (chosen("render", "plain"))
            mistakes.render_plain
        else if (chosen("render", "size"))
            mistakes.render_size
        else if (chosen("render", "column"))
            mistakes.render_column
        else if (chosen("render", "key"))
            mistakes.render_key
        else
            items.render;
    };
    pub const add_note = app.add_note;
    pub const sign_in = app.sign_in;
};

const mistakes = struct {
    // Named, for the words of the compiler to name them the same each time.
    const Row = struct { name: []const u8 };
    const StatusFewer = enum { ok };
    const PrefetchPlain = struct { item: u32 };
    const PrefetchSize = struct { item: ?t.BoundedListType(Row, 100_000) };
    const RowPointer = struct { at: *u32 };
    const PrefetchColumn = struct { item: ?RowPointer };
    /// Longer than the wire has room for.
    const PrefetchKey = @Type(.{ .@"struct" = .{
        .layout = .auto,
        .fields = &.{.{
            .name = "a" ** 256,
            .type = ?Row,
            .default_value_ptr = null,
            .is_comptime = false,
            .alignment = @alignOf(?Row),
        }},
        .decls = &.{},
        .is_tuple = false,
    } });

    /// No body.
    fn route_shape(params: t.RouteParams) ?t.Message {
        _ = params;
        return null;
    }

    /// Another row than the field's.
    fn prefetch_row(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
        return .{ .item = storage.query(Row, "SELECT name FROM items WHERE id = ?1", .{ctx.id}) };
    }

    fn prefetch_anytype(ctx: Request, storage: anytype) t.Queries(Prefetch) {
        _ = ctx;
        _ = storage;
        unreachable;
    }

    /// The status alone.
    fn handle_returns(ctx: t.HandlerContextType(Prefetch, Data, Status), db: *t.Db) Status {
        _ = ctx;
        _ = db;
        return .ok;
    }

    /// Given the page, and returning markup too.
    fn render_page(
        ctx: t.HandlerContextType(Prefetch, Data, Status),
        page: *t.Page,
    ) []const u8 {
        _ = ctx;
        _ = page;
        return "";
    }

    /// Without a status the handle answers.
    fn render_status(
        ctx: t.HandlerContextType(Prefetch, Data, StatusFewer),
    ) []const u8 {
        _ = ctx;
        return "";
    }

    /// A field of the prefetch that is no read.
    fn render_plain(
        ctx: t.HandlerContextType(PrefetchPlain, Data, Status),
    ) []const u8 {
        _ = ctx;
        return "";
    }

    /// A list no CALL can fill.
    fn render_size(
        ctx: t.HandlerContextType(PrefetchSize, Data, Status),
    ) []const u8 {
        _ = ctx;
        return "";
    }

    /// A read whose name does not fit.
    fn render_key(
        ctx: t.HandlerContextType(PrefetchKey, Data, Status),
    ) []const u8 {
        _ = ctx;
        return "";
    }

    /// A row with a field no column gives.
    fn render_column(
        ctx: t.HandlerContextType(PrefetchColumn, Data, Status),
    ) []const u8 {
        _ = ctx;
        return "";
    }
};

export fn adapter_compiled() void {
    var out: [256 * 1024]u8 = undefined;
    _ = t.AdapterType(actions).answer("", 1, "", &out);
}
