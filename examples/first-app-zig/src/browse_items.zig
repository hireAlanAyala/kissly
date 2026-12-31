//! Every item, newest first, 20 to a page. A page is asked for by the last
//! item of the page before it: when it was made, and its id. With neither,
//! the first page: everything made before the greatest number there is.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

const items_shown_max = 20;

const ItemRow = struct { id: []const u8, name: []const u8, created_at: i64 };
/// One more than a page holds: whether it is there says whether there is a
/// next page.
pub const Prefetch = struct { items: ?t.BoundedListType(ItemRow, items_shown_max + 1) };
pub const Data = struct { before: []const u8, before_id: []const u8 };

pub const Request = t.RequestContextType(Data);
pub const Context = t.HandlerContextType(Prefetch, Data, Status);

// [route] .browse_items
// match GET /browse
// query before
// query before_id
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const before = params.get("before") orelse "";
    return t.Message.init(.browse_items, null, Data{
        .before = if (before.len > 0) before else "9007199254740991",
        .before_id = params.get("before_id") orelse "",
    });
}

// [prefetch] .browse_items
pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .items = storage.query_all(
        ItemRow,
        items_shown_max + 1,
        \\SELECT id, name, created_at FROM items
        \\       WHERE (created_at, id) < (?1, ?2)
        \\       ORDER BY created_at DESC, id DESC
        \\       LIMIT 21
    ,
        .{ ctx.data.before, ctx.data.before_id },
    ) };
}

// [handle] .browse_items
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

/// The page around the items, and for each a name of 100 characters, at
/// most 4 bytes each, in its element.
const markup_max = 1024 + items_shown_max * (4 * 100 + 16);

// [render] .browse_items
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [markup_max]u8 = undefined;
    const markup = document_write(&buffer, ctx.prefetched.items.?.slice()) catch {
        page.html("<p>The items could not be shown.</p>", .{});
        return;
    };
    page.html(markup, .{});
}

fn document_write(buffer: []u8, found: []const ItemRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const w = stream.writer();
    const items = found[0..@min(found.len, items_shown_max)];
    try w.writeAll(
        \\<!DOCTYPE html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>All items</title>
        \\</head>
        \\<body>
        \\<h1>All items</h1>
        \\<ul>
    );
    for (items) |item| try w.print("<li>{s}</li>", .{item.name});
    try w.writeAll("</ul>\n");
    if (found.len > items.len) {
        const last = items[items.len - 1];
        try w.print(
            "<p><a id=\"next\" href=\"/browse?before={d}&before_id={s}\">Older items</a></p>",
            .{ last.created_at, last.id },
        );
    }
    try w.writeAll("\n</body>\n</html>");
    return stream.getWritten();
}
