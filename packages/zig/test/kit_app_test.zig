//! The kit's app as written here (`packages/zig/kit_app`), asked what the
//! kit asks of it: a request that fails in each lifecycle and the same
//! requests before and after it, each thing at its limit and one past it,
//! and ids that are none. The kit asks them of the program, over its pipe.

const std = @import("std");
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");

const bytes = @import("bytes.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

const post = 2;

fn route(path: []const u8, body: []const u8) !wire.ResultPayload {
    var call: Bytes = .{};
    call.route_prefetch(0, post, path, body);
    return bytes.answer("route_prefetch", call.slice());
}

/// The second CALL of a request that read `first`, with no row in it.
fn render(operation: project.Operation, data: []const u8) !wire.ResultPayload {
    var call: Bytes = .{};
    call.handle_render(0, @intFromEnum(operation), 0, data);
    call.raw(&.{1});
    call.rows(&.{"name"}, 0);
    return bytes.answer("handle_render", call.slice());
}

fn failure_expect(
    result: wire.ResultPayload,
    class: wire.FailureClass,
    text: []const u8,
) !void {
    try testing.expectEqual(wire.ResultFlag.failure, result.flag);
    const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
    try testing.expectEqualStrings(text, failure.text);
    try testing.expectEqual(class, failure.class);
}

/// The markup alone, of an answer with no writes.
fn nothing_thrown_expect() !void {
    const result = try render(.throw_at, "{\"at\":\"route\"}");
    try testing.expectEqual(wire.ResultFlag.success, result.flag);
    var reader: bytes.Reader = .{ .bytes = result.data };
    try bytes.said_expect(&reader, .{ .status = "ok" });
    try bytes.pieces_expect(&reader, &.{.{ .html, "<p>Nothing was thrown.</p>" }});
}

test "throw_at: each lifecycle fails by a call that is refused, and the next request is answered" {
    try nothing_thrown_expect();
    const unnamed = "ctx.random.id: the name is 0 bytes; it is 1 to 64 (name_max)";
    for ([_]struct { []const u8, wire.FailureClass, []const u8 }{
        .{ "route", .threw, "it gives the id \"\": an id is 32 lowercase hex digits, and the " ++
            "action did not run. Give null if the action has none" },
        .{ "prefetch", .limit, unnamed },
        .{ "handle", .limit, unnamed },
        .{ "render", .threw, "page.html: the markup holds the control character 0x01 at 3; " ++
            "only a tab, a line feed and a carriage return may be in it" },
    }) |case| {
        const lifecycle, const class, const words = case;
        errdefer std.debug.print("the lifecycle: {s}\n", .{lifecycle});
        var data: [32]u8 = undefined;
        const at = try std.fmt.bufPrint(&data, "{{\"at\":\"{s}\"}}", .{lifecycle});
        const first = std.mem.eql(u8, lifecycle, "route") or std.mem.eql(u8, lifecycle, "prefetch");
        const result = if (first) try route("/throw", at) else try render(.throw_at, at);
        var text: [256]u8 = undefined;
        try failure_expect(result, class, try std.fmt.bufPrint(&text, "[{s}] .throw_at: {s}", .{
            lifecycle, words,
        }));
        try nothing_thrown_expect();
    }
    // Any other lifecycle, and no JSON, is no request.
    for ([_][]const u8{ "{\"at\":\"reload\"}", "{}", "" }) |body| {
        try testing.expectEqual(wire.ResultFlag.route_declined, (try route("/throw", body)).flag);
    }
}

test "at_limit: each thing whole at its limit, and refused one past it" {
    for ([_]struct { []const u8, u32, u8 }{
        .{ "writes", wire.writes_max, 0 },
        .{ "value", wire.cell_value_max, 'v' },
        .{ "page", protocol.page_max, 'p' },
        .{ "items", wire.items_max, 0 },
    }) |case| {
        const what, const most, const letter = case;
        errdefer std.debug.print("the limit: {s}\n", .{what});
        for ([_]u32{ most, most + 1 }) |n| {
            var body: [96]u8 = undefined;
            const asked = try std.fmt.bufPrint(&body, "{{\"what\":\"{s}\",\"n\":\"{d}\"," ++
                "\"text\":\"a mark\"}}", .{ what, n });
            try testing.expectEqual(wire.ResultFlag.success, (try route("/limit", asked)).flag);
            var data: [96]u8 = undefined;
            const result = try render(.at_limit, try std.fmt.bufPrint(&data, "{{\"what\":" ++
                "\"{s}\",\"n\":{d},\"text\":\"a mark\"}}", .{ what, n }));
            if (n > most) {
                try testing.expectEqual(wire.ResultFlag.failure, result.flag);
                try testing.expectEqual(.limit, wire.parse_failure(result.data).?.class);
                continue;
            }
            try testing.expectEqual(wire.ResultFlag.success, result.flag);
            const carried = if (letter == 0)
                std.mem.count(u8, result.data, "a mark")
            else
                run_longest(result.data, letter);
            try testing.expectEqual(most, carried);
        }
    }
}

fn run_longest(data: []const u8, letter: u8) usize {
    var longest: usize = 0;
    var run: usize = 0;
    for (data) |byte| {
        run = if (byte == letter) run + 1 else 0;
        longest = @max(longest, run);
    }
    return longest;
}

test "by_id: an id is carried as it is, and what is none turns the request away" {
    var body: [128]u8 = undefined;
    for ([_][]const u8{ bytes.id_text, "01020304-0506-0708-090a-0b0c0d0e0f10" }) |id| {
        const asked = try std.fmt.bufPrint(&body, "{{\"id\":\"{s}\"}}", .{id});
        const result = try route("/by-id", asked);
        try testing.expectEqual(wire.ResultFlag.success, result.flag);
        var reader: bytes.Reader = .{ .bytes = result.data };
        try testing.expectEqual(@intFromEnum(project.Operation.by_id), reader.int(u16, .big));
        try testing.expectEqual(bytes.id, reader.int(u128, .little));
    }
    // On the page it is the text that TypeScript's `ctx.id` is.
    var call: Bytes = .{};
    call.handle_render(0, @intFromEnum(project.Operation.by_id), bytes.id, "{}");
    call.raw(&.{1});
    call.rows(&.{"name"}, 0);
    const shown = try bytes.answer("handle_render", call.slice());
    try testing.expectEqual(wire.ResultFlag.success, shown.flag);
    var page: bytes.Reader = .{ .bytes = shown.data };
    try bytes.said_expect(&page, .{ .status = "ok" });
    try bytes.pieces_expect(&page, &.{.{ .signals, "{\"id\":\"" ++ bytes.id_text ++ "\"}" }});

    for ([_][]const u8{ "0102", "0" ** 32, "A" ** 32, "g" ** 32, "1" ** 100 }) |id| {
        const asked = try std.fmt.bufPrint(&body, "{{\"id\":\"{s}\"}}", .{id});
        const result = try route("/by-id", asked);
        try testing.expectEqual(wire.ResultFlag.route_declined, result.flag);
    }
}
