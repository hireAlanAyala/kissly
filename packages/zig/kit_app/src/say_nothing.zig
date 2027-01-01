//! An action that says nothing in the lifecycle its request names: the kit
//! asks what an adapter answers when a route, a handle or a render does not
//! say what happens next. Asked of anything else, it says everything.
//!
//! In Zig only the render can. A route or a handle with a path that returns
//! nothing does not compile, nor does a status of no characters: the kit
//! sees each by writing it here (`refused` in adapter.json). A route's null
//! is said, and is another answer.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

const Silence = enum { route, handle, status, render, none };

/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

const FirstRow = struct { name: []const u8 };

pub const Prefetch = struct { first: ?FirstRow };
pub const Data = struct { at: []const u8, text: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .say_nothing
// match POST /silent
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    const at = std.meta.stringToEnum(Silence, read.at) orelse return null;
    if (at == .route) return null;
    return t.Message.init(.say_nothing, null, read);
}

// [prefetch] .say_nothing
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .first = storage.query(
        FirstRow,
        "SELECT name FROM items ORDER BY id LIMIT 1",
        .{},
    ) };
}

// [handle] .say_nothing
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    // Asked to save before it says nothing: nothing of it may be saved.
    db.execute(
        "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        .{ ctx.random.id("note"), ctx.visitor, ctx.data.text, false, null, ctx.now },
        .{},
    );
    return .{ .status = .ok };
}

// [render] .say_nothing
pub fn render(ctx: Context, page: *t.Page) void {
    // A branch of a render that writes nothing on its page.
    if (std.mem.eql(u8, ctx.data.at, "render")) return;
    var buffer: [t.page_max]u8 = undefined;
    const markup = std.fmt.bufPrint(&buffer, "<p>{s}</p>", .{ctx.data.text}) catch unreachable;
    page.html(markup, .{});
}
