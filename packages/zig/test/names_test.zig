//! The names an action may write after `t.`: these, and no other. One more
//! is a new thing for a developer to know, and is decided for every
//! language at once before it is added here.

const std = @import("std");
const testing = std.testing;
const t = @import("kissly");

const names = [_][]const u8{
    "BoundedListType", "Blob",               "Db",
    "HandleResult",    "HandlerContextType", "Message",
    "Operation",       "Page",               "Queries",
    "Random",          "RequestContextType", "RouteParams",
    "Session",         "Status",             "Storage",
    "html",            "page_max",           "parse_uuid",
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
