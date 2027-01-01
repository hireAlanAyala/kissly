//! An item's votes are counted by a worker. An item nobody voted for
//! fails the run, and the failed action has the tally vote once itself
//! and starts the count again.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, not_found };

const ItemRow = struct { name: []const u8 };
pub const Prefetch = struct { item: ?ItemRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// What the worker is given.
pub const Work = struct { name: []const u8 };

const item_sql = "SELECT name FROM items WHERE id = ?1";

// [route] .tally_item
// match POST /items/:id/tally
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.tally_item, params.get("id"), Data{});
}

// [prefetch] .tally_item
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .item = storage.query(ItemRow, item_sql, .{ctx.id}) };
}

// [handle] .tally_item
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    const item = ctx.prefetched.item orelse return .{ .status = .not_found };
    t.worker.count_votes(ctx.id, .{ .name = item.name });
    return .{ .status = .ok };
}

// [render] .tally_item
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    const message = switch (ctx.status) {
        .ok => std.fmt.bufPrint(
            &buffer,
            "Counting the votes for {s}.",
            .{ctx.prefetched.item.?.name},
        ) catch "Counting.",
        .not_found => "That item is not there any more.",
    };
    page.sig(.{ .message = message });
}

const CountRow = struct { votes: u32 };

// [worker] .count_votes
// timeout 30s
// failed .count_failed
pub fn count_votes(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {
    const counted = db.query(
        CountRow,
        "SELECT COUNT(*) AS votes FROM votes WHERE item_id = ?1",
        .{ctx.id},
    ) orelse return error.NothingCounted;
    if (counted.votes == 0) return error.NobodyVoted;
    t.action.votes_counted(ctx.id, .{ .votes = counted.votes });
}

pub const CountedStatus = enum { ok };
pub const Counted = struct { votes: u32 };
pub const CountedRequest = t.RequestContext(Counted);
pub const CountedContext = t.HandlerContext(Prefetch, Counted, CountedStatus);

// [prefetch] .votes_counted
pub fn counted_prefetch(ctx: CountedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .item = storage.query(ItemRow, item_sql, .{ctx.id}) };
}

// [handle] .votes_counted
pub fn counted_handle(ctx: CountedContext, db: *t.Db) t.HandleResult {
    // There is no column for a count: the write says only that the item
    // was there when its votes were counted.
    db.execute(
        "UPDATE items SET name = ?2 WHERE id = ?1",
        .{ ctx.id, ctx.prefetched.item.?.name },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

const TalliedRow = struct { item_id: []const u8 };
pub const FailedPrefetch = struct { tallied: ?TalliedRow };

/// What the server says of a run that failed, and the data the run had.
pub const Failed = struct {
    worker: []const u8,
    ended: []const u8,
    reason: []const u8,
    data: Work,
};
pub const FailedRequest = t.RequestContext(Failed);
pub const FailedContext = t.HandlerContext(FailedPrefetch, Failed, CountedStatus);

// [prefetch] .count_failed
pub fn failed_prefetch(ctx: FailedRequest, storage: *t.Storage) t.Queries(FailedPrefetch) {
    return .{ .tallied = storage.query(
        TalliedRow,
        "SELECT item_id FROM votes WHERE item_id = ?1 AND visitor = 'tally'",
        .{ctx.id},
    ) };
}

// [handle] .count_failed
pub fn failed_handle(ctx: FailedContext, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.tallied == null) {
        db.execute(
            "INSERT INTO votes (item_id, visitor) VALUES (?1, 'tally')",
            .{ctx.id},
            .{ .rows = 1 },
        );
    }
    t.worker.count_votes(ctx.id, ctx.data.data);
    return .{ .status = .ok };
}
