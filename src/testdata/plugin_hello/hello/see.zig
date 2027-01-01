//! A cron: each guest who has a card is marked as seen, every second.

const t = @import("kissly");

pub const Status = enum { ok };

const NewRow = struct { id: u128 };
pub const Prefetch = struct { new: []const NewRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [cron] .hello_see
// every 1s

// [prefetch] .hello_see
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .new = storage.query_all(
        NewRow,
        8,
        "SELECT id FROM hello_guests WHERE card <> '' AND seen = 0 ORDER BY id LIMIT 8",
        .{},
    ) };
}

// [handle] .hello_see
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    for (ctx.prefetched.new) |guest| {
        db.execute("UPDATE hello_guests SET seen = 1 WHERE id = ?1", .{guest.id}, .{ .rows = 1 });
    }
    return .{ .status = .ok };
}
