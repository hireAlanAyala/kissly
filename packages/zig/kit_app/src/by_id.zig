//! An action whose route returns, as its id, whatever text its request
//! holds: the kit asks what an adapter does with an id that is not one.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

const ItemRow = struct { name: []const u8 };

pub const Prefetch = struct { item: ?ItemRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .by_id
// match POST /by-id
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { id: []const u8 };
    const read = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    return t.Message.init(.by_id, read.id, Data{});
}

// [prefetch] .by_id
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .item = storage.query(
        ItemRow,
        "SELECT name FROM items WHERE id = ?1",
        .{ctx.id},
    ) };
}

// [handle] .by_id
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

// [render] .by_id
pub fn render(ctx: Context, page: *t.Page) void {
    // The route gives an id, or the request is turned away.
    const id = ctx.id.?;
    var buffer: [32]u8 = undefined;
    page.sig(.{ .id = id_text(&buffer, id) });
}

/// The digits of an id: 32 of them, always.
fn id_text(buffer: *[32]u8, id: u128) []const u8 {
    return std.fmt.bufPrint(buffer, "{x:0>32}", .{id}) catch unreachable;
}
