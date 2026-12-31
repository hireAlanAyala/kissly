//! What the form in list_items.zig calls:
//! `action.create_item(genId(), { name })`. The page makes the item's id,
//! so the same call arriving twice adds one item.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok, name_missing, name_too_long };

pub const Prefetch = struct {};
pub const Data = struct { name: []const u8 };

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

/// The longest name, in the units a browser counts text in. The schema
/// holds the same number, in characters.
const name_max = 100;

/// Room to read a request's body in: twice the most a body is.
const body_memory = 8192;

// [route] .create_item
// match POST /items/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    const id = t.parse_uuid(params.get("id") orelse return null) orelse return null;
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { name: ?[]u8 = null };
    const read = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    const name: []u8 = read.name orelse &.{};
    // Pasted text can carry a control character, which no page may hold.
    for (name) |*char| {
        if (char.* < ' ') char.* = ' ';
    }
    return t.Message.init(.create_item, id, Data{ .name = std.mem.trim(u8, name, " ") });
}

// [prefetch] .create_item
pub fn prefetch(_: Request, _: *t.Storage) t.Queries(Prefetch) {
    return .{};
}

// What a person can get wrong is a status of its own, which `render` puts
// in words. The schema holds the same rule for every other write.

// [handle] .create_item
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    if (ctx.data.name.len == 0) return .{ .status = .name_missing };
    const length = std.unicode.calcUtf16LeLen(ctx.data.name) catch
        return .{ .status = .name_missing };
    if (length > name_max) return .{ .status = .name_too_long };
    db.execute(
        "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, ?2, ?3)",
        .{ ctx.id, ctx.data.name, ctx.now },
        .{ .rows = .any },
    );
    return .{ .status = .ok };
}

/// The name, each unit of it at most 3 bytes, with words around it.
const message_max = 3 * name_max + 32;

// The answer sets the page's signals. It does not send the list: the page
// is live, and shows the new item by itself.

// [render] .create_item
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => {
            var buffer: [message_max]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "Added {s}.", .{ctx.data.name}) catch
                "Added.";
            page.sig(.{ .name = "", .message = message });
        },
        .name_missing => page.sig(.{ .message = "Give the item a name." }),
        .name_too_long => page.sig(.{ .message = "A name is at most 100 characters." }),
    }
}
