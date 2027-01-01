//! An action with a bug: a year that is not on its list ends the process.

const std = @import("std");
const assert = std.debug.assert;
const t = @import("kissly");

pub const Status = enum { ok };
pub const Prefetch = struct {};
pub const Data = struct { year: []const u8 };

pub const Request = t.RequestContext(Data);
pub const Context = t.HandlerContext(Prefetch, Data, Status);

// [route] .leap
// match GET /leap/:year
pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
    const year = params.get("year") orelse return null;
    // What a visitor sent is never to be asserted on.
    assert(std.mem.eql(u8, year, "2024"));
    return t.Message.init(.leap, null, Data{ .year = year });
}

// [prefetch] .leap
pub fn prefetch(_: Request, _: *t.Storage) t.Queries(Prefetch) {
    return .{};
}

// [handle] .leap
pub fn handle(_: Context, _: *t.Db) t.HandleResult {
    return .{ .status = .ok };
}

// [render] .leap
pub fn render(_: Context, page: *t.Page) void {
    page.html("<p>A leap year.</p>", .{});
}
