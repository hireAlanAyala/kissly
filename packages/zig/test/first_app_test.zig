//! The first app as written in Zig (`examples/first-app-zig`): what its
//! `tests/*.test` files cannot be run for yet, since no server serves it.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

test "a name pasted with a character no page may hold is cleaned, and the page still opens" {
    const post = 2;
    var route: Bytes = .{};
    const pasted = "{\"name\":\"Oat\\u007fmilk\\u0007\"}";
    route.route_prefetch(0, post, "/items/" ++ bytes.id_text, pasted);
    const routed = try bytes.answer("route_prefetch", route.slice());
    try testing.expectEqual(wire.ResultFlag.success, routed.flag);
    var reader: bytes.Reader = .{ .bytes = routed.data };
    try testing.expectEqual(@intFromEnum(project.Operation.create_item), reader.int(u16, .big));
    try testing.expectEqual(bytes.id, reader.int(u128, .little));
    const data = reader.sized();

    var create: Bytes = .{};
    create.handle_render(0, @intFromEnum(project.Operation.create_item), bytes.id, data);
    create.raw(&.{0});
    var name_saved: Bytes = .{};
    try write_name_read(&name_saved, try bytes.answer("handle_render", create.slice()));

    // What was saved is what the page is then given.
    var list: Bytes = .{};
    list.handle_render(0, @intFromEnum(project.Operation.list_items), 0, "{}");
    list.raw(&.{1});
    list.rows(&.{ "id", "name", "votes" }, 1);
    list.cell(.{ .text = bytes.id_text });
    list.cell(.{ .text = name_saved.slice() });
    list.cell(.{ .integer = 0 });
    const listed = try bytes.answer("handle_render", list.slice());
    try testing.expectEqual(wire.ResultFlag.success, listed.flag);
    try testing.expect(std.mem.indexOf(u8, listed.data, "Oat milk: 0") != null);
}

/// The second value of the one write in a handle's answer: the name.
fn write_name_read(name: *Bytes, result: wire.ResultPayload) !void {
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    var reader: bytes.Reader = .{ .bytes = result.data };
    try testing.expectEqualStrings("ok", reader.sized());
    try testing.expectEqual(0, reader.int(u8, .big)); // session
    try testing.expectEqual(0, reader.int(u8, .big)); // keep
    try testing.expectEqual(1, reader.int(u8, .big)); // writes
    _ = reader.take(1 + 4); // The rows it says.
    _ = reader.sized(); // Its SQL.
    try testing.expectEqual(3, reader.int(u8, .big));
    const id = wire.read_value(reader.bytes, reader.pos).?;
    const value = wire.read_value(reader.bytes, id.pos).?;
    name.raw(value.value.text);
}
