//! An action that makes as much of one thing as its request says: writes,
//! a value, a page, items. The kit asks for each exactly at its limit,
//! where it is carried, and one past it, where the adapter refuses it.

const std = @import("std");
const t = @import("kissly");

pub const Status = enum { ok };

/// What a request can name.
const What = enum { writes, value, page, items };
/// The most a request may ask for: above every limit there is.
const n_max = 1_000_000;
/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

const value_text = "v" ** n_max;
const page_text = "p" ** n_max;

const FirstRow = struct { name: []const u8 };

pub const Prefetch = struct { first: ?FirstRow };
pub const Data = struct { what: []const u8, n: u32, text: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .at_limit
// match POST /limit
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const Body = struct { what: []const u8, n: []const u8, text: []const u8 };
    const read = std.json.parseFromSliceLeaky(Body, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    if (std.meta.stringToEnum(What, read.what) == null) return null;
    const n = std.fmt.parseInt(u32, read.n, 10) catch return null;
    if (n > n_max) return null;
    return t.Message.init(.at_limit, null, Data{ .what = read.what, .n = n, .text = read.text });
}

// [prefetch] .at_limit
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .first = storage.query(
        FirstRow,
        "SELECT name FROM items ORDER BY id LIMIT 1",
        .{},
    ) };
}

// [handle] .at_limit
pub fn handle(ctx: Context, db: *t.Db) t.HandleResult {
    const writes_wanted = std.mem.eql(u8, ctx.data.what, "writes");
    const value_wanted = std.mem.eql(u8, ctx.data.what, "value");
    const writes: u32 = if (writes_wanted) ctx.data.n else if (value_wanted) 1 else 0;
    // One value of n bytes, or the request's text in each of n writes.
    const name = if (value_wanted) value_text[0..ctx.data.n] else ctx.data.text;
    for (0..writes) |index| {
        var buffer: [16]u8 = undefined;
        db.execute(
            "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) " ++
                "VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            .{ ctx.random.id(note_name(&buffer, index)), ctx.visitor, name, false, null, ctx.now },
            .{},
        );
    }
    return .{ .status = .ok };
}

/// The random id's name of one write: "note 999999" fits.
fn note_name(buffer: *[16]u8, index: usize) []const u8 {
    return std.fmt.bufPrint(buffer, "note {d}", .{index}) catch unreachable;
}

// [render] .at_limit
pub fn render(ctx: Context, page: *t.Page) void {
    if (std.mem.eql(u8, ctx.data.what, "page")) {
        page.html(page_text[0..ctx.data.n], .{});
    } else if (std.mem.eql(u8, ctx.data.what, "items")) {
        var buffer: [t.page_max]u8 = undefined;
        const item = std.fmt.bufPrint(&buffer, "<li>{s}</li>", .{ctx.data.text}) catch {
            page.html("<p>The text does not fit a page.</p>", .{});
            return;
        };
        for (0..ctx.data.n) |_| page.html(item, .{ .append = "#list" });
    } else {
        page.html("<p>Done.</p>", .{});
    }
}
