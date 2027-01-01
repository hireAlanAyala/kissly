//! An item's photo: a file the page packed, whose name is kept in a row.

const std = @import("std");
const t = @import("kissly");

const PhotoRow = struct { photo: []const u8 };
pub const Prefetch = struct { kept: ?PhotoRow };

const kept_sql = "SELECT photo FROM photos WHERE item_id = ?1";

/// Room to read a request's body in.
const body_memory = 1024;

pub const Status = enum { ok, not_a_photo };
pub const Data = struct { photo: []const u8 };
pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .keep_photo
// match POST /items/:id/photo
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const sent = std.json.parseFromSliceLeaky(std.json.Value, memory.allocator(), body, .{
        .allocate = .alloc_always,
    }) catch return null;
    const photo: []const u8 = switch (sent) {
        .object => |fields| if (fields.get("photo")) |value| switch (value) {
            .string => |text| text,
            else => "",
        } else "",
        else => "",
    };
    return t.Message.init(.keep_photo, params.get("id"), Data{ .photo = photo });
}

// [prefetch] .keep_photo
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .kept = storage.query(PhotoRow, kept_sql, .{ctx.id}) };
}

// [handle] .keep_photo
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const photo = ctx.packs.photo orelse return .{ .status = .not_a_photo };
    if (photo.public) return .{ .status = .not_a_photo };
    if (ctx.prefetched.kept != null) return .{ .status = .ok };
    db.execute(
        "INSERT INTO photos (item_id, photo) VALUES (?1, ?2)",
        .{ ctx.id, photo.name },
        .{},
    );
    return .{ .status = .ok };
}

// [render] .keep_photo
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.sig(.{ .message = "The photo is kept." }),
        .not_a_photo => page.sig(.{ .message = "That is not a photo." }),
    }
}
