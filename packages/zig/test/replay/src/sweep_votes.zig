//! A cron: the tally's own votes (`tally.zig`) are taken out again, two
//! at each run.

const t = @import("kissly");

pub const Status = enum { ok };

const votes_max = 2;

const VoteRow = struct { item_id: []const u8 };
pub const Prefetch = struct { votes: []const VoteRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [cron] .sweep_votes
// every 1s

// [prefetch] .sweep_votes
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .votes = storage.query_all(
        VoteRow,
        votes_max,
        "SELECT item_id FROM votes WHERE visitor = 'tally' ORDER BY item_id LIMIT 2",
        .{},
    ) };
}

// [handle] .sweep_votes
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    for (ctx.prefetched.votes) |vote| {
        db.execute(
            "DELETE FROM votes WHERE item_id = ?1 AND visitor = 'tally'",
            .{vote.item_id},
            .{ .rows = 1 },
        );
    }
    return .{ .status = .ok };
}
