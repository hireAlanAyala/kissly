//! An item's photo is removed: its row, and the file the row names.

const t = @import("kissly");

const PhotoRow = struct { photo: []const u8 };
pub const Prefetch = struct { kept: ?PhotoRow };

const kept_sql = "SELECT photo FROM photos WHERE item_id = ?1";

pub const Status = enum { ok, not_found };
pub const Data = struct {};
pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .drop_photo
// match POST /items/:id/photo/drop
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.drop_photo, params.get("id"), Data{});
}

// [prefetch] .drop_photo
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(PhotoRow, kept_sql, .{ctx.id}) };
}

// [handle] .drop_photo
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const kept = ctx.prefetched.kept orelse return .{ .status = .not_found };
    db.execute("DELETE FROM photos WHERE item_id = ?1", .{ctx.id}, .{ .rows = 1 });
    t.pack_delete(kept.photo, .{});
    return .{ .status = .ok };
}

// [render] .drop_photo
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.sig(.{ .message = "The photo is removed." }),
        .not_found => page.sig(.{ .message = "That item has no photo." }),
    }
}
