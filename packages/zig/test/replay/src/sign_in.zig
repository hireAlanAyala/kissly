//! Signs in as whom the body names, and says who was signed in and how
//! many items there were by then. No password: it is a test's.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, already };

const BeforeRow = struct { items: u32, account: ?u128 };
const VotesRow = struct { votes: u32 };
pub const Prefetch = struct { before: ?BeforeRow, votes: ?VotesRow };
pub const Data = struct {};

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

/// Room to read a request's body in: twice the most a body is.
const body_memory = 8192;

// [route] .sign_in
// match POST /sign-in
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { account: []const u8 };
    const read = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    const account = t.parse_uuid(read.account) orelse return null;
    if (account == 0) return null;
    return t.Message.init(.sign_in, account, Data{});
}

// [prefetch] .sign_in
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .before = storage.query(
            BeforeRow,
            "SELECT count(*) AS items, ?1 AS account FROM items WHERE created_at <= ?2",
            .{ ctx.user, ctx.now },
        ),
        .votes = storage.query(
            VotesRow,
            "SELECT count(*) AS votes FROM votes WHERE visitor = ?1",
            .{ctx.id},
        ),
    };
}

// [handle] .sign_in
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    if (ctx.user == ctx.id) return .{ .status = .already };
    return .{ .status = .ok, .session = .{ .sign_in = ctx.id.? } };
}

// [render] .sign_in
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.run("signedIn(account, before, items, votes, at)", .{
            .account = ctx.id,
            .before = ctx.prefetched.before.?.account,
            .items = ctx.prefetched.before.?.items,
            .votes = ctx.prefetched.votes.?.votes,
            .at = ctx.now,
        }),
        .already => page.sig(.{ .message = "You are signed in as that one." }),
    }
}
