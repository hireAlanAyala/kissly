//! The page: a form that adds an item, and the items.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

/// The most items the page shows: the number in the query's LIMIT.
pub const items_max = 50;

pub const ItemRow = struct { id: u128, name: []const u8 };
pub const Prefetch = struct { items: []const ItemRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .list_items
// match GET /
pub fn route(_: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.list_items, null, Data{});
}

// [prefetch] .list_items
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .items = storage.query_all(
        ItemRow,
        items_max,
        "SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50",
        .{},
    ) };
}

// [handle] .list_items
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

/// The items as the page shows them: `added`, when there is one, before
/// the others. `create_item` sends them back so too.
pub fn items_write(writer: anytype, added: ?ItemRow, items: []const ItemRow) !void {
    try writer.writeAll("<ul id=\"items\">");
    if (added == null and items.len == 0) {
        try writer.writeAll("<li id=\"empty\">No items yet.</li>");
    }
    if (added) |item| try item_write(writer, item);
    for (items) |item| try item_write(writer, item);
    try writer.writeAll("</ul>");
}

fn item_write(writer: anytype, item: ItemRow) !void {
    try writer.print("<li id=\"item-{x:0>32}\">{s}</li>", .{ item.id, item.name });
}

// [render] .list_items
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    const markup = document_write(&buffer, ctx.prefetched.items) catch {
        page.html("<p>The items could not be shown.</p>", .{});
        return;
    };
    page.html(markup, .{});
}

/// The whole page, in `buffer`. An error is a page that does not fit.
fn document_write(buffer: []u8, items: []const ItemRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    try writer.writeAll(document_start);
    try items_write(writer, null, items);
    try writer.writeAll("\n</body>\n</html>");
    return stream.getWritten();
}

const document_start =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head>
    \\<meta charset="utf-8">
    \\<meta name="viewport" content="width=device-width, initial-scale=1">
    \\<title>Items</title>
    \\<style>
    \\body { font: 1rem/1.5 system-ui, sans-serif; max-width: 36rem; margin: 2rem auto; padding: 0 1rem; }
    \\input, button { font: inherit; padding: 0.3rem 0.6rem; }
    \\</style>
    \\</head>
    \\<body>
    \\<script type="kissly">
    \\sig name = "";
    \\sig message = "";
    \\async function add() {
    \\  await action.create_item(genId(), { name });
    \\}
    \\</script>
    \\<h1>Items</h1>
    \\<form onsubmit="add()">
    \\  <label for="name">Name</label>
    \\  <input id="name" autocomplete="off" value="{{name}}" oninput="name = this.value">
    \\  <button>Add</button>
    \\</form>
    \\<p id="message" role="status">{{message}}</p>
    \\
;
