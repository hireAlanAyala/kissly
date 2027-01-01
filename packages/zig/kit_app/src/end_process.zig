//! An action with a bug that ends the process, in its handle: the kit asks
//! what becomes of its request, of the ones beside it, and of the process
//! that is started after. It is asked only of a served process.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

pub const Status = enum { ok };

/// Room to read a body in: text with an escape in it is copied here.
const body_memory = 4096;

const FirstRow = struct { name: []const u8 };

pub const Prefetch = struct { first: ?FirstRow };
pub const Data = struct { text: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .end_process
// match POST /end
pub fn route(_: t.RouteParams, body: []const u8) ?t.Message {
    var buffer: [body_memory]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const read = std.json.parseFromSliceLeaky(Data, memory.allocator(), body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch return null;
    return t.Message.init(.end_process, null, read);
}

// [prefetch] .end_process
pub fn prefetch(_: Request, storage: *t.Storage) t.Queries(Prefetch) {
    return .{ .first = storage.query(
        FirstRow,
        "SELECT name FROM items ORDER BY id LIMIT 1",
        .{},
    ) };
}

// [handle] .end_process
pub fn handle(ctx: Context, _: *t.Db) t.HandleResult {
    // The bug: an index one past the end of the text.
    const last = ctx.data.text[ctx.data.text.len];
    assert(last != 0);
    return .{ .status = .ok };
}

// [render] .end_process
pub fn render(_: Context, page: *t.Page) void {
    page.html("<p>The process did not end.</p>", .{});
}
