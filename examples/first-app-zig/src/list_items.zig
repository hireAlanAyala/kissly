//! The page: a form that adds an item, and the items. `// live` keeps it
//! current: when anyone adds an item or votes, every browser that has the
//! page open is sent the new list.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

const items_max = 50;

const ItemRow = struct { id: []const u8, name: []const u8, votes: u32 };
pub const Prefetch = struct { items: ?t.BoundedListType(ItemRow, items_max) };
pub const Data = struct {};

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

// [route] .list_items
// match GET /
// live
pub fn route(_: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.list_items, null, Data{});
}

// [prefetch] .list_items
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .items = storage.query_all(
        ItemRow,
        items_max,
        \\SELECT items.id, items.name, COUNT(votes.visitor) AS votes
        \\       FROM items LEFT JOIN votes ON votes.item_id = items.id
        \\       GROUP BY items.id
        \\       ORDER BY votes DESC, items.created_at DESC, items.id
        \\       LIMIT 50
    ,
        .{},
    ) };
}

// [handle] .list_items
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

/// The page around the items, and for each a name of 100 characters, at
/// most 4 bytes each, in its element.
const markup_max = 2048 + items_max * (4 * 100 + 256);

// [render] .list_items
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [markup_max]u8 = undefined;
    const markup = document_write(&buffer, ctx.prefetched.items.?.slice()) catch {
        page.html("<p>The items could not be shown.</p>", .{});
        return;
    };
    page.html(markup, .{});
}

fn document_write(buffer: []u8, items: []const ItemRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const w = stream.writer();
    try w.writeAll(document_start);
    try items_write(w, items);
    try w.writeAll("\n</body>\n</html>");
    return stream.getWritten();
}

/// The items as the page shows them.
fn items_write(w: anytype, items: []const ItemRow) !void {
    try w.writeAll("<ul id=\"items\">");
    if (items.len == 0) try w.writeAll("<li id=\"empty\">No items yet.</li>");
    for (items) |item| try w.print(
        \\<li id="item-{s}" data-id="{s}">
        \\  {s}: {d}
        \\  <button onclick="vote(this)">Vote</button>
        \\</li>
    , .{ item.id, item.id, item.name, item.votes });
    try w.writeAll("</ul>");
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
    \\async function vote(button) {
    \\  await action.add_vote(button.closest("li").dataset.id, {});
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
