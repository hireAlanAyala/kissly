//! A request of one trip: the server ran its reads before the route ran,
//! so the route runs here, and the rows are used only when the prefetch
//! asks for what was read.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;
const Reader = bytes.Reader;

const wire = protocol.wire;

const get_item = @intFromEnum(project.Operation.get_item);
const add_note = @intFromEnum(project.Operation.add_note);

const note_path = "/notes?pinned=yes";
const note_body = "{\"name\":\"A \\u00e9 <b>\"}";

/// What the server gave `add_note`'s read: `[1 read][2 parameters]`, who
/// asks and the most notes there may be, and one.
const note_params = [_]u8{ 1, 2, 3, 0, 32 } ++ "2122232425262728292a2b2c2d2e2f30".* ++
    [_]u8{ 1, 4, 0, 0, 0, 0, 0, 0, 0 };

fn note_rows(call: *Bytes) void {
    call.raw(&.{1});
    call.rows(&.{ "id", "name" }, 1);
    call.cell(.{ .text = bytes.id_text });
    call.cell(.{ .text = "one" });
}

fn note_one_trip(call: *Bytes, params: []const u8) void {
    call.one_trip(0, add_note, 2, note_path, params, note_body);
    note_rows(call);
}

test "one trip: answered as the second of two trips is" {
    var one: Bytes = .{};
    note_one_trip(&one, &note_params);
    var buffer: [512]u8 = undefined;
    const result = try bytes.answer("handle_render", one.slice());
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    const answered = try std.fmt.bufPrint(&buffer, "{s}", .{result.data});

    // Its data as the first trip gives it.
    var two: Bytes = .{};
    const data = "{\"name\":\"A \xc3\xa9 <b>\",\"pinned\":true,\"parent\":null}";
    two.handle_render(0, add_note, 0, data);
    note_rows(&two);
    const second = try bytes.answer("handle_render", two.slice());
    try testing.expectEqual(wire.ResultFlag.success, second.flag);
    try testing.expectEqualSlices(u8, second.data, answered);

    var reader: Reader = .{ .bytes = answered };
    try bytes.said_expect(&reader, .{ .status = "ok", .writes = 1 });
}

test "one trip: rows read for other parameters are not used: rerouted, as the first trip" {
    var first: Bytes = .{};
    first.route_prefetch(0, 2, note_path, note_body);
    var buffer: [512]u8 = undefined;
    const declared = try bytes.answer("route_prefetch", first.slice());
    try testing.expectEqual(wire.ResultFlag.success, declared.flag);
    const expected = try std.fmt.bufPrint(&buffer, "{s}", .{declared.data});

    // Any one byte of them another, one fewer, one more, or none.
    for (0..note_params.len) |index| {
        var params = note_params;
        params[index] +%= 1;
        try rerouted_expect(&params, expected);
        try rerouted_expect(note_params[0..index], expected);
    }
    try rerouted_expect(&(note_params ++ [_]u8{0}), expected);
}

test "one trip: a damaged parameters section answers rerouted, and nothing wrong is saved" {
    var buffers: [2][512]u8 = undefined;
    var first: Bytes = .{};
    first.route_prefetch(0, 2, note_path, note_body);
    const declared = try bytes.answer("route_prefetch", first.slice());
    const expected = try std.fmt.bufPrint(&buffers[0], "{s}", .{declared.data});
    var whole: Bytes = .{};
    note_one_trip(&whole, &note_params);
    const good = try bytes.answer("handle_render", whole.slice());
    try testing.expectEqual(wire.ResultFlag.success, good.flag);
    const saved = try std.fmt.bufPrint(&buffers[1], "{s}", .{good.data});

    // Each byte of it every other value. The answer is what to read, the
    // whole of it: it has no status, no write and no page.
    for (0..note_params.len) |index| {
        for (1..256) |change| {
            var params = note_params;
            params[index] ^= @intCast(change);
            try rerouted_expect(&params, expected);
        }
    }

    // The server reads again and asks for the second trip, which saves
    // what the request would have saved at once.
    var reader: Reader = .{ .bytes = expected };
    const operation = reader.int(u16, .big);
    const id = reader.int(u128, .little);
    var again: Bytes = .{};
    again.handle_render(0, operation, id, reader.sized());
    note_rows(&again);
    const second = try bytes.answer("handle_render", again.slice());
    try testing.expectEqual(wire.ResultFlag.success, second.flag);
    try testing.expectEqualSlices(u8, saved, second.data);
}

fn rerouted_expect(params: []const u8, expected: []const u8) !void {
    var call: Bytes = .{};
    note_one_trip(&call, params);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.rerouted, result.flag);
    try testing.expectEqualSlices(u8, expected, result.data);
}

test "one trip: a route that gives null has refused the request" {
    var call: Bytes = .{};
    call.one_trip(0, add_note, 2, "/notes", &note_params, "{}");
    note_rows(&call);
    const result = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.route_declined, result.flag);
    const declined = wire.parse_route_declined(result.data) orelse return error.TestNone;
    try testing.expectEqual(wire.RouteDecline.returned_null, declined.decline);
    try testing.expectEqual(add_note, declined.operation);
}

test "one trip refused: an address of another action, of none, and a method that is none" {
    for ([_]struct { u16, u8, []const u8, []const u8 }{
        .{ get_item, 2, "/notes", "handle_render: the server sent action 1 a request that is " ++
            ".add_note's" },
        .{ add_note, 2, "/nothing", "handle_render: the server sent action 2 a request that is " ++
            "no action's" },
        .{ add_note, 9, "/notes", "handle_render: unknown method 9" },
        .{ 77, 2, "/notes", "handle_render: the action number 77 has no handlers in this " ++
            "sidecar" },
    }) |case| {
        const operation, const method, const path, const words = case;
        var call: Bytes = .{};
        call.one_trip(0, operation, method, path, &note_params, note_body);
        note_rows(&call);
        try bytes.failure_expect("handle_render", call.slice(), .call_unreadable, words);
    }
}
