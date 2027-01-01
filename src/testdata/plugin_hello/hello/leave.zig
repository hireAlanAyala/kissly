//! What the page's form calls. The request keeps the guest and starts the
//! worker, which packs a card for them, and the action the worker names
//! keeps the card.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, name_missing, name_too_long, guest_missing };

const GuestRow = struct { name: []const u8 };
pub const Prefetch = struct { guest: ?GuestRow };
pub const Data = struct { name: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

const guest_sql = "SELECT name FROM hello_guests WHERE id = ?1";

/// The longest name, in bytes: the schema holds it in characters.
const name_max = 40;

// [route] .hello_leave
// match POST /hello/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [4096]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { name: []u8 };
    const sent = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return null;
    // Pasted text can carry a control character, which no page may hold.
    for (sent.name) |*char| {
        if (std.ascii.isControl(char.*)) char.* = ' ';
    }
    return t.Message.init(.hello_leave, params.get("id"), Data{ .name = sent.name });
}

// [prefetch] .hello_leave
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .guest = storage.query(GuestRow, guest_sql, .{ctx.id}) };
}

// [handle] .hello_leave
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.data.name.len == 0) return .{ .status = .name_missing };
    if (ctx.data.name.len > name_max) return .{ .status = .name_too_long };
    // The same request again: the guest is there, and the worker started.
    if (ctx.prefetched.guest != null) return .{ .status = .ok };
    db.execute(
        "INSERT INTO hello_guests (id, name) VALUES (?1, ?2)",
        .{ ctx.id, ctx.data.name },
        .{},
    );
    t.worker.hello_card(ctx.id, .{ .name = ctx.data.name });
    return .{ .status = .ok };
}

// [render] .hello_leave
pub fn render(ctx: Context, page: *t.Page) void {
    page.html(switch (ctx.status) {
        .ok => "<p id=\"message\" role=\"status\">Hello!</p>",
        .name_missing => "<p id=\"message\" role=\"status\">Say who you are.</p>",
        .name_too_long => "<p id=\"message\" role=\"status\">That name is too long.</p>",
        .guest_missing => "<p id=\"message\" role=\"status\">There is no such guest.</p>",
    }, .{});
}

pub const Work = struct { name: []const u8 };

// [worker] .hello_card
// timeout 10s
// failed .hello_card_failed
pub fn card(ctx: t.WorkerContext(Work), _: *t.ReadDb) !void {
    if (std.mem.eql(u8, ctx.data.name, "Nobody")) return error.NobodyThere;
    var buffer: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "Hello, {s}!", .{ctx.data.name});
    const packed_card = t.pack(text, .{ .type = "text/plain", .public = true });
    t.action.hello_card_made(ctx.id, .{ .card = packed_card });
}

pub const Made = struct { card: []const u8 };
pub const MadeRequest = t.RequestContext(Made);
pub const MadeContext = t.HandlerContext(Prefetch, Made, Status);

// [prefetch] .hello_card_made
pub fn made_prefetch(ctx: MadeRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .guest = storage.query(GuestRow, guest_sql, .{ctx.id}) };
}

// [handle] .hello_card_made
pub fn made_handle(ctx: MadeContext, db: *t.Db) t.HandleResult {
    const made = ctx.packs.card orelse return .{ .status = .guest_missing };
    if (ctx.prefetched.guest == null) return .{ .status = .guest_missing };
    db.execute(
        "UPDATE hello_guests SET card = ?2 WHERE id = ?1",
        .{ ctx.id, made.name },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}

pub const Failed = struct { reason: []const u8 };
pub const FailedRequest = t.RequestContext(Failed);
pub const FailedContext = t.HandlerContext(Prefetch, Failed, Status);

// [prefetch] .hello_card_failed
pub fn failed_prefetch(ctx: FailedRequest, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .guest = storage.query(GuestRow, guest_sql, .{ctx.id}) };
}

// [handle] .hello_card_failed
pub fn failed_handle(ctx: FailedContext, db: *t.Db) t.HandleResult {
    if (ctx.prefetched.guest == null) return .{ .status = .guest_missing };
    db.execute(
        "UPDATE hello_guests SET failed = ?2 WHERE id = ?1",
        .{ ctx.id, ctx.data.reason },
        .{ .rows = 1 },
    );
    return .{ .status = .ok };
}
