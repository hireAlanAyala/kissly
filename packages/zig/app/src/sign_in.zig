//! Signing in with a code that was sent: read by who is asking and by
//! the time.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, code_unknown, signed_in_already };

const AccountRow = struct { email: []const u8 };
const CodeRow = struct { user_id: u128, sent_at: i64 };

pub const Prefetch = struct {
    account: ?AccountRow,
    code: ?CodeRow,
};

pub const Data = struct { code: []const u8 };

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

/// How long a code is good for, in milliseconds.
const code_life_ms = 10 * 60 * 1000;
/// The digits of a code: a longer one is no request.
const code_max = 6;
/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

// [route] .sign_in
// match POST /sign-in
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    _ = params;
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    if (read.code.len > code_max) return null;
    return t.Message.init(.sign_in, null, read);
}

// [prefetch] .sign_in
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .account = storage.query(
            AccountRow,
            "SELECT email FROM users WHERE id = ?1",
            .{ctx.user},
        ),
        .code = storage.query(
            CodeRow,
            "SELECT user_id, sent_at FROM codes WHERE code = ?1 AND sent_at > ?2",
            .{ ctx.data.code, ctx.now - code_life_ms },
        ),
    };
}

// [handle] .sign_in
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.account != null) return .{ .status = .signed_in_already };
    const code = ctx.prefetched.code orelse return .{ .status = .code_unknown };
    db.execute(
        // About no item: it has no id, which is NULL.
        "INSERT INTO sign_ins (user_id, at_us, item_id) VALUES (?1, ?2, ?3)",
        .{ code.user_id, ctx.now_us, ctx.id },
        .{},
    );
    return .{ .status = .ok, .session = .{ .sign_in = code.user_id } };
}

// [render] .sign_in
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => page.run("location.assign(to)", .{ .to = "/" }),
        .code_unknown => page.sig(.{ .message = "That code is not one we sent." }),
        .signed_in_already => page.sig(.{ .message = "You are signed in." }),
    }
}
