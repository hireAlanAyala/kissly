//! An action that fails in the lifecycle its request names: the kit asks what
//! a process answers after it.
//!
//! A lifecycle in Zig returns no error, so there is none to throw (the kit
//! sees that by writing one here, `refused` in adapter.json): what fails
//! a request and leaves the process alive is a call that is given what it
//! cannot take. Each lifecycle makes one.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

const Lifecycle = enum { route, prefetch, handle, render };

/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

const FirstRow = struct { name: []const u8 };

pub const Prefetch = struct { first: ?FirstRow };
pub const Data = struct { at: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .throw_at
// match POST /throw
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    const at = std.meta.stringToEnum(Lifecycle, read.at) orelse return null;
    // An id of no text, as a field left empty gives.
    const id: ?[]const u8 = if (at == .route) "" else null;
    return t.Message.init(.throw_at, id, read);
}

// [prefetch] .throw_at
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    // A random value of no name.
    if (std.mem.eql(u8, ctx.data.at, "prefetch")) _ = ctx.random.id("");
    return .{ .first = storage.query(
        FirstRow,
        "SELECT name FROM items ORDER BY id LIMIT 1",
        .{},
    ) };
}

// [handle] .throw_at
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    if (std.mem.eql(u8, ctx.data.at, "handle")) _ = ctx.random.id("");
    return .{ .status = .ok };
}

// [render] .throw_at
pub fn render(ctx: Context, page: *t.Page) void {
    // A control character, which no page may hold.
    if (std.mem.eql(u8, ctx.data.at, "render")) page.html("<p>\x01</p>", .{});
    page.html("<p>Nothing was thrown.</p>", .{});
}
