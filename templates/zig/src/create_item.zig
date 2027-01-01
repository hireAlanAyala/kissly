//! What the form in list_items.zig calls:
//! `action.create_item(genId(), { name })`. The page makes the item's id,
//! so the same call arriving twice adds one item.

const std = @import("std");
const t = @import("kissly");
const list_items = @import("list_items.zig");

pub const Status = enum { ok, name_missing, name_too_long };

const ExistingRow = struct { id: u128 };
pub const Prefetch = struct {
    existing: ?ExistingRow,
    items: []const list_items.ItemRow,
};
pub const Data = struct { name: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

/// The longest name, in the units a browser counts text in. The schema
/// holds the same number, in characters.
const name_max = 100;

/// Room to read a request's body in: twice the most a body is.
const body_memory = 8192;

// [route] .create_item
// match POST /items/:id
pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { name: ?[]u8 = null };
    const sent = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return null;
    const name: []u8 = sent.name orelse &.{};
    // Pasted text can carry a control character, which no page may hold.
    for (name) |*char| {
        if (std.ascii.isControl(char.*)) char.* = ' ';
    }
    return t.Message.init(.create_item, params.get("id"), Data{
        .name = std.mem.trim(u8, name, " "),
    });
}

// [prefetch] .create_item
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{
        .existing = storage.query(ExistingRow, "SELECT id FROM items WHERE id = ?1", .{ctx.id}),
        .items = storage.query_all(
            list_items.ItemRow,
            list_items.items_max,
            "SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50",
            .{},
        ),
    };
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

// The answer sends back what changed: the list, put in place by its id, and
// the page's signals. The rows were read before the write, so an item that is
// new is added to them here.

// [render] .create_item
pub fn render(ctx: Context, page: *t.Page) void {
    switch (ctx.status) {
        .ok => {
            var buffer: [t.page_max]u8 = undefined;
            const list = list_write(&buffer, ctx) catch {
                page.sig(.{ .name = "", .message = "Added. Load the page again to see it." });
                return;
            };
            page.html(list, .{});
            const message = std.fmt.bufPrint(&buffer, "Added {s}.", .{ctx.data.name}) catch
                "Added.";
            page.sig(.{ .name = "", .message = message });
        },
        .name_missing => page.sig(.{ .message = "Give the item a name." }),
        .name_too_long => page.sig(.{ .message = "A name is at most 100 characters." }),
    }
}

/// The list with the item in it, in `buffer`. An error is a list that does
/// not fit.
fn list_write(buffer: []u8, ctx: Context) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const added: ?list_items.ItemRow = if (ctx.prefetched.existing == null)
        .{ .id = ctx.id.?, .name = ctx.data.name }
    else
        null;
    try list_items.items_write(stream.writer(), added, ctx.prefetched.items);
    return stream.getWritten();
}
