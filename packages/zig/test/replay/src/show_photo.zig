//! The photo of an item, as the answer.

const t = @import("kissly");

const PhotoRow = struct { photo: []const u8 };
pub const Prefetch = struct { kept: ?PhotoRow };

const kept_sql = "SELECT photo FROM photos WHERE item_id = ?1";

pub const Status = enum { ok, not_found };
pub const Data = struct {};
pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .show_photo
// match GET /items/:id/photo
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.show_photo, params.get("id"), Data{});
}

// [prefetch] .show_photo
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(PhotoRow, kept_sql, .{ctx.id}) };
}

// [handle] .show_photo
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    return .{ .status = if (ctx.prefetched.kept == null) .not_found else .ok };
}

// [render] .show_photo
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.pack(ctx.prefetched.kept.?.photo, .{ .download = "photo.txt" }),
        .not_found => page.sig(.{ .message = "That item has no photo." }),
    }
}
