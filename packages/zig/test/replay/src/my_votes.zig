//! What this visitor voted for, at most as many as asked for.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, none };

const votes_max = 5;

const VoteRow = struct { item_id: []const u8 };
pub const Prefetch = struct { votes: []const VoteRow };
pub const Data = struct { most: u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .my_votes
// match GET /votes
// query most
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const asked = params.get("most") orelse "";
    const most = if (asked.len > 0) asked else "5";
    if (most.len != 1 or most[0] < '1' or most[0] > '0' + votes_max) return null;
    return t.Message.init(.my_votes, null, Data{ .most = most[0] - '0' });
}

// [prefetch] .my_votes
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .votes = storage.query_all(
        VoteRow,
        votes_max,
        "SELECT item_id FROM votes WHERE visitor = ?1 ORDER BY item_id LIMIT 5",
        .{ctx.visitor},
    ) };
}

// [handle] .my_votes
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    if (ctx.prefetched.votes.len == 0) return .{ .status = .none };
    return .{ .status = .ok };
}

// [render] .my_votes
pub fn render(ctx: Context, page: *t.Page) void {
    const found = ctx.prefetched.votes;
    const first = if (found.len > 0) found[0].item_id else "";
    var buffer: [1024]u8 = undefined;
    const markup = std.fmt.bufPrint(&buffer,
        \\<div id="votes"><script type="kissly">
        \\sig votes_first = {s};
        \\sig votes_any = {};
        \\sig votes_count = {d};
        \\</script><p>{{{{votes_first}}}}</p><p>{{{{votes_count}}}}</p></div>
    , .{ first, found.len > 0, found.len }) catch unreachable;
    page.html(markup, .{});
    page.run("votesFrom(action, call)", .{ .action = ctx.action, .call = ctx.call });
    const votes = found[0..@min(found.len, ctx.data.most)];
    const last: ?[]const u8 = switch (ctx.status) {
        .ok => votes[votes.len - 1].item_id,
        .none => null,
    };
    page.run("votesShow(votes, last)", .{ .votes = votes.len, .last = last });
}
