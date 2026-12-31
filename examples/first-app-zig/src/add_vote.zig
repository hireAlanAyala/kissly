const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, already_voted, not_found };

const ItemRow = struct { name: []const u8 };
const VoteRow = struct { item_id: u128 };

pub const Prefetch = struct { item: ?ItemRow, vote: ?VoteRow };
pub const Data = struct {};

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

// [route] .add_vote
// match POST /items/:id/votes
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const id = t.parse_uuid(params.get("id") orelse return null) orelse return null;
    return t.Message.init(.add_vote, id, Data{});
}

// [prefetch] .add_vote
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .item = storage.query(ItemRow, "SELECT name FROM items WHERE id = ?1", .{ctx.id}),
        .vote = storage.query(
            VoteRow,
            "SELECT item_id FROM votes WHERE item_id = ?1 AND visitor = ?2",
            .{ ctx.id, ctx.visitor },
        ),
    };
}

// [handle] .add_vote
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.item == null) return .{ .status = .not_found };
    if (ctx.prefetched.vote != null) return .{ .status = .already_voted };
    db.execute(
        "INSERT INTO votes (item_id, visitor) VALUES (?1, ?2)",
        .{ ctx.id, ctx.visitor },
        .{},
    );
    return .{ .status = .ok };
}

/// A sentence with an item's name in it: the schema holds a name to 100
/// characters, each of at most 4 bytes.
const message_max = 4 * 100 + 64;

// [render] .add_vote
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [message_max]u8 = undefined;
    const message = switch (ctx.status) {
        .ok => std.fmt.bufPrint(
            &buffer,
            "You voted for {s}.",
            .{ctx.prefetched.item.?.name},
        ) catch "You voted.",
        .already_voted => std.fmt.bufPrint(
            &buffer,
            "You have already voted for {s}.",
            .{ctx.prefetched.item.?.name},
        ) catch "You have already voted.",
        .not_found => "That item is not there any more.",
    };
    page.sig(.{ .message = message });
}
