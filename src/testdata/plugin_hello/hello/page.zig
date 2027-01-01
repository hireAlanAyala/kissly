//! The page: a form to say hello, and who did.

const std = @import("std");
const t = @import("kissly");
const yours = @import("yours.zig");

pub const Status = enum { ok };

/// The most guests the page shows: the number in the query's LIMIT.
const guests_max = 20;

pub const GuestRow = struct {
    id: u128,
    name: []const u8,
    card: []const u8,
    failed: []const u8,
    seen: bool,
};
pub const Prefetch = struct { guests: []const GuestRow };
pub const Data = struct {};

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .hello_page
// match GET /hello
pub fn route(_: t.RouteParams, _: []const u8) ?t.Message {
    return t.Message.init(.hello_page, null, Data{});
}

// [prefetch] .hello_page
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .guests = storage.query_all(
        GuestRow,
        guests_max,
        "SELECT id, name, card, failed, seen FROM hello_guests ORDER BY id LIMIT 20",
        .{},
    ) };
}

// [handle] .hello_page
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

// [render] .hello_page
pub fn render(ctx: Context, page: *t.Page) void {
    var buffer: [t.page_max]u8 = undefined;
    page.html(document_write(&buffer, ctx.prefetched.guests) catch "<p>Too many.</p>", .{});
}

fn document_write(buffer: []u8, guests: []const GuestRow) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    try writer.print(document_start, .{ yours.heading, yours.heading });
    for (guests) |guest| {
        try writer.print("<li>{s} seen={d} card={s} failed={s}</li>", .{
            guest.name, @intFromBool(guest.seen), guest.card, guest.failed,
        });
    }
    try writer.writeAll("</ul>\n</body>\n</html>");
    return stream.getWritten();
}

const document_start =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head><meta charset="utf-8"><title>{s}</title></head>
    \\<body>
    \\<script type="kissly">
    \\sig name = "";
    \\async function leave() {{
    \\  await action.hello_leave(genId(), {{ name }});
    \\}}
    \\</script>
    \\<h1>{s}</h1>
    \\<form onsubmit="leave()">
    \\  <label for="name">Your name</label>
    \\  <input id="name" value="{{{{name}}}}" oninput="name = this.value">
    \\  <button>Say hello</button>
    \\</form>
    \\<p id="message" role="status"></p>
    \\<ul id="guests">
    \\
;
