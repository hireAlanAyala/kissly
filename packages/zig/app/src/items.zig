//! One item, read by its id.

const t = @import("kissly");

pub const Status = enum { ok, not_found };

const ItemRow = struct {
    name: []const u8,
    price_cents: u32,
    weight: ?f64,
    sold_out: bool,
};

pub const Prefetch = struct { item: ?ItemRow };

pub const Data = struct {};

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

// [route] .get_item
// match GET /items/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    _ = body;
    const id = t.parse_uuid(params.get("id") orelse return null) orelse return null;
    return t.Message.init(.get_item, id, Data{});
}

// [prefetch] .get_item
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .item = storage.query(
        ItemRow,
        "SELECT name, price_cents, weight, sold_out FROM items WHERE id = ?1",
        .{ctx.id},
    ) };
}

// [handle] .get_item
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    _ = db;
    if (ctx.prefetched.item == null) return .{ .status = .not_found };
    return .{ .status = .ok };
}

// [render] .get_item
pub fn render(ctx: Context, page: *t.Page) void {
    const markup = switch (ctx.status) {
        .ok => if (ctx.prefetched.item.?.sold_out) "<p>Sold out</p>" else "<p>For sale</p>",
        .not_found => "<p>That item is not there.</p>",
    };
    page.html(markup, .{});
}
