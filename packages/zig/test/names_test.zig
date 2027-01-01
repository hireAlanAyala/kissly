//! The names an action may write after `t.`: these, and no other. One more
//! is a new thing for a developer to know, and is decided for every
//! language at once before it is added here.

const std = @import("std");
const testing = std.testing;
const t = @import("kissly");

const names = [_][]const u8{
    "Blob",           "Db",          "HandleResult",
    "HandlerContext", "Message",     "Page",
    "Queries",        "ReadDb",      "RequestContext",
    "RouteParams",    "Session",     "Storage",
    "WorkerContext",  "action",      "html",
    "pack",           "pack_delete", "page_max",
    "unpack",         "worker",
};

test "what an action imports has the names written down, and no other" {
    try names_expect(t, &names);
    try names_expect(t.html, &.{"escaped"});
}

fn names_expect(comptime Module: type, expected: []const []const u8) !void {
    const declarations = @typeInfo(Module).@"struct".decls;
    inline for (declarations) |declaration| {
        for (expected) |name| {
            if (std.mem.eql(u8, name, declaration.name)) break;
        } else {
            std.debug.print("`{s}` is not on the list\n", .{declaration.name});
            return error.TestNameNotListed;
        }
    }
    try testing.expectEqual(expected.len, declarations.len);
}
