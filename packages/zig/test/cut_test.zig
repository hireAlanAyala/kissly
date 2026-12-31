//! CALLs that are not one: cut short at every byte, with bytes left over,
//! or with a value of no type. Each is refused as one that cannot be read,
//! never answered as if it were good, and the same CALL, whole, is then
//! answered as it was before.
//!
//! Where a CALL is cut, the bytes it lost are in memory after it: the rest
//! of the same buffer here, the CALL before it in the program. So a reader
//! that goes past the end reads a good CALL, and is found by its answer.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const project = @import("project");
const protocol = @import("protocol");
const stdx = @import("stdx");

const bytes = @import("bytes.zig");
const pipe_test = @import("pipe_test.zig");
const Bytes = bytes.Bytes;

const wire = protocol.wire;

const get_item = @intFromEnum(project.Operation.get_item);
const add_note = @intFromEnum(project.Operation.add_note);
const sign_in = @intFromEnum(project.Operation.sign_in);

/// A CALL of each kind, and a last value of each type: a text, an id, a
/// whole number, a float, NULL, a blob, and none, where the row's count
/// ends it.
const Kind = enum {
    route_path,
    route_body,
    render_no_row,
    render_integer,
    render_float,
    render_null,
    render_blob,
    render_list,
    render_two_sets,
    one_trip,

    fn name(kind: Kind) []const u8 {
        return switch (kind) {
            .route_path, .route_body => "route_prefetch",
            else => "handle_render",
        };
    }

    /// The answer of the CALL, whole. No row of the app has a blob, so its
    /// last value is read and then refused for its field's type.
    fn flag(kind: Kind) wire.ResultFlag {
        return if (kind == .render_blob) .failure else .success;
    }
};

const Call = struct {
    args: Bytes = .{},
    /// Where each value's type tag is.
    tags: stdx.BoundedArrayType(usize, 8) = .{},

    fn cell(call: *Call, value: wire.Value) void {
        call.tags.push(call.args.used);
        call.args.cell(value);
    }

    /// The row of an item, its columns in an order that ends with `last`.
    fn item(call: *Call, last: enum { sold_out, weight }, value: wire.Value) void {
        call.args.raw(&.{1});
        const columns: [4][]const u8 = switch (last) {
            .sold_out => .{ "name", "weight", "price_cents", "sold_out" },
            .weight => .{ "name", "sold_out", "price_cents", "weight" },
        };
        call.args.rows(&columns, 1);
        call.cell(.{ .text = "Mug" });
        call.cell(if (last == .sold_out) .null else .{ .integer = 1 });
        call.cell(.{ .integer = 5 });
        call.cell(value);
    }

    fn make(call: *Call, kind: Kind) void {
        call.* = .{};
        const args = &call.args;
        switch (kind) {
            .route_path => args.route_prefetch(0, 0, "/items/" ++ bytes.id_text, ""),
            .route_body => args.route_prefetch(0, 2, "/notes?pinned=1", "{\"name\":\"N\"}"),
            .render_no_row => {
                args.handle_render(0, get_item, bytes.id, "{}");
                args.raw(&.{1});
                args.rows(&.{ "name", "price_cents", "weight", "sold_out" }, 0);
            },
            .render_integer, .render_float, .render_null, .render_blob => {
                args.handle_render(0, get_item, bytes.id, "{}");
                switch (kind) {
                    .render_integer => call.item(.sold_out, .{ .integer = 1 }),
                    .render_float => call.item(.weight, .{ .float = 0.5 }),
                    .render_null => call.item(.weight, .null),
                    .render_blob => call.item(.weight, .{ .blob = "blob" }),
                    else => unreachable,
                }
            },
            .render_list => {
                args.handle_render(0, add_note, 0, "{\"name\":\"N\",\"pinned\":true," ++
                    "\"parent\":null}");
                args.raw(&.{1});
                args.rows(&.{ "id", "name" }, 2);
                for ([_][]const u8{ "one", "two" }) |text| {
                    call.cell(.{ .text = bytes.id_text });
                    call.cell(.{ .text = text });
                }
            },
            .render_two_sets => {
                args.handle_render(bytes.user, sign_in, 0, "{\"code\":\"123456\"}");
                args.raw(&.{2});
                args.rows(&.{"email"}, 0);
                args.rows(&.{ "sent_at", "user_id" }, 1);
                call.cell(.{ .integer = -5 });
                call.cell(.{ .text = bytes.id_text });
            },
            .one_trip => {
                const params = [_]u8{ 1, 1, 3, 0, 32 } ++ bytes.id_text;
                const path = "/items/" ++ bytes.id_text;
                args.one_trip(0, get_item, 0, path, params, "");
                call.item(.sold_out, .{ .integer = 1 });
            },
        }
    }
};

/// The answer to the CALL, whole, before anything was wrong with one.
const Whole = struct {
    data: Bytes = .{},

    fn of(kind: Kind, call: *const Call) !Whole {
        var whole: Whole = .{};
        const result = try bytes.answer(kind.name(), call.args.slice());
        try testing.expectEqual(kind.flag(), result.flag);
        whole.data.raw(result.data);
        return whole;
    }

    fn again(whole: *const Whole, kind: Kind, call: *const Call) !void {
        const result = try bytes.answer(kind.name(), call.args.slice());
        try testing.expectEqual(kind.flag(), result.flag);
        try testing.expectEqualSlices(u8, whole.data.slice(), result.data);
    }
};

fn unreadable_expect(kind: Kind, args: []const u8) !void {
    const result = try bytes.answer(kind.name(), args);
    try testing.expectEqual(wire.ResultFlag.failure, result.flag);
    const failure = wire.parse_failure(result.data) orelse return error.TestNoFailure;
    try testing.expectEqual(wire.FailureClass.call_unreadable, failure.class);
    try testing.expect(failure.text.len > 0);
}

test "a CALL cut at any byte cannot be read, and whole it is answered as before" {
    for (std.enums.values(Kind)) |kind| {
        errdefer std.debug.print("the CALL: {s}\n", .{@tagName(kind)});
        var call: Call = undefined;
        call.make(kind);
        const whole = try Whole.of(kind, &call);
        for (0..call.args.used) |size| {
            errdefer std.debug.print("cut at {d} of {d}\n", .{ size, call.args.used });
            // The rest of it is in the buffer, after the slice.
            try unreadable_expect(kind, call.args.slice()[0..size]);
            try whole.again(kind, &call);
        }
    }
}

test "a CALL with bytes left over cannot be read, whatever they are" {
    for (std.enums.values(Kind)) |kind| {
        // Its last value is refused before the end is reached.
        if (kind == .render_blob) continue;
        errdefer std.debug.print("the CALL: {s}\n", .{@tagName(kind)});
        var call: Call = undefined;
        call.make(kind);
        const whole = try Whole.of(kind, &call);
        const size = call.args.used;
        // Zeros, a NULL, and one CALL more.
        for ([_][]const u8{ "\x00", "\x05", "\x00\x00", &@as([64]u8, @splat(0)) }) |more| {
            call.args.raw(more);
            try unreadable_expect(kind, call.args.slice());
            call.args.used = size;
            try whole.again(kind, &call);
        }
        const same = call.args;
        call.args.raw(same.slice());
        try unreadable_expect(kind, call.args.slice());
        call.args.used = size;
        try whole.again(kind, &call);
    }
}

test "a CALL with a value of no type cannot be read" {
    var seen: u32 = 0;
    for (std.enums.values(Kind)) |kind| {
        errdefer std.debug.print("the CALL: {s}\n", .{@tagName(kind)});
        var call: Call = undefined;
        call.make(kind);
        const whole = try Whole.of(kind, &call);
        for (call.tags.const_slice()) |at| {
            const tag = call.args.buffer[at];
            assert(tag >= 1);
            assert(tag <= 5);
            for (0..256) |other| {
                if (other >= 1 and other <= 5) continue;
                call.args.buffer[at] = @intCast(other);
                try unreadable_expect(kind, call.args.slice());
                seen += 1;
            }
            call.args.buffer[at] = tag;
            try whole.again(kind, &call);
        }
    }
    try testing.expect(seen > 0);
    try testing.expectEqual(0, seen % 251);
}

test "the program: a CALL cut at any byte, after one whose bytes would complete it" {
    var running = try pipe_test.Running.start_quiet(pipe_test.program);
    try running.ready_read();

    var expected: Bytes = .{};
    var frame: Bytes = .{};
    for (std.enums.values(Kind)) |kind| {
        errdefer std.debug.print("the CALL: {s}\n", .{@tagName(kind)});
        var call: Call = undefined;
        call.make(kind);
        pipe_test.call_frame(&frame, 1, kind.name(), call.args.slice());
        const first = try running.ask(frame.slice());
        expected.used = 0;
        expected.raw(first);
        // Before its args there is no CALL to answer: the program ends, by
        // the test below.
        const args_start = frame.used - call.args.used;
        for (args_start..frame.used) |size| {
            errdefer std.debug.print("cut at {d} of {d}\n", .{ size, frame.used });
            const answer = try running.ask(frame.slice()[0..size]);
            const result = wire.parse_sidecar_frame(answer) orelse return error.TestNoFrame;
            const payload = wire.parse_result_payload(result.payload).?;
            try testing.expectEqual(wire.ResultFlag.failure, payload.flag);
            const failure = wire.parse_failure(payload.data) orelse return error.TestNoFailure;
            try testing.expectEqual(wire.FailureClass.call_unreadable, failure.class);
            // The whole CALL again: what the next one finds before it.
            try testing.expectEqualSlices(u8, expected.slice(), try running.ask(frame.slice()));
        }
    }
    try running.end_quiet(0);
}

test "the program: a frame cut inside a CALL's name is no CALL, and it ends" {
    var call: Call = undefined;
    call.make(.route_path);
    var frame: Bytes = .{};
    pipe_test.call_frame(&frame, 1, "route_prefetch", call.args.slice());
    const args_start = frame.used - call.args.used;
    for (0..args_start) |size| {
        var running = try pipe_test.Running.start(pipe_test.program);
        try running.ready_read();
        _ = try running.ask(frame.slice());
        try running.write(frame.slice()[0..size]);
        var words: [64]u8 = undefined;
        try running.end(1, try std.fmt.bufPrint(
            &words,
            "replay: a frame of {d} bytes that is no CALL\n",
            .{size},
        ));
    }
}
