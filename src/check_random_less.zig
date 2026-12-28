//! What is left of a random run when parts of it are taken out: the
//! steps that still mean what they did, and a request that says less.
//! `check_random.zig` (`Shorter`) plays each, and keeps it when the same
//! mistake comes.

const std = @import("std");
const assert = std.debug.assert;
const check_steps = @import("check_steps.zig");
const stdx = @import("stdx");

const json = std.json;
const Step = check_steps.Step;

/// Those of `steps` that still mean what they did in `whole`: a step
/// that uses what a `let` or a `packs` gave stands on it, and a `let` or a worker's
/// end on the names in it.
pub fn steps_standing(
    arena: std.mem.Allocator,
    whole: []const Step,
    steps: []const Step,
) ![]const Step {
    var given: std.StringHashMapUnmanaged(void) = .empty;
    for (whole) |*step| {
        if (step.action.name_given()) |name| try given.put(arena, name.text, {});
    }
    var known: std.StringHashMapUnmanaged(void) = .empty;
    var standing: std.ArrayListUnmanaged(Step) = .empty;
    for (steps) |*step| {
        var names: std.StringHashMapUnmanaged(void) = .empty;
        try step_names_add(arena, step, &names);
        var keys = names.keyIterator();
        const stands = while (keys.next()) |name| {
            if (known.contains(name.*)) continue;
            // Any name a request or a worker's data says first is a new
            // id, but one that a step gives itself.
            const new = switch (step.action) {
                .request => !given.contains(name.*),
                .let => |*let| std.mem.eql(u8, let.name.text, name.*),
                .worker_end => |*end| !std.mem.eql(u8, end.id.text, name.*) and
                    !given.contains(name.*),
                .packs => true, // Its own, and it has no other.
                .at, .after, .runs_late, .expect, .plays, .page => unreachable,
            };
            if (!new) break false;
        } else true;
        if (!stands) continue;
        try standing.append(arena, step.*);
        keys = names.keyIterator();
        while (keys.next()) |name| try known.put(arena, name.*, {});
    }
    return standing.items;
}

/// The steps that share a `$name` with the last one, and in a second
/// round those that share one with these. None when the last one would
/// then not stand: what a `let` of it reads by is a round further.
pub fn steps_sharing(
    arena: std.mem.Allocator,
    steps: []const Step,
    rounds: u32,
) ![]const Step {
    assert(steps.len > 0);
    assert(rounds > 0);
    const last = &steps[steps.len - 1];
    var names: std.StringHashMapUnmanaged(void) = .empty;
    try step_names_add(arena, last, &names);
    var sharing: std.ArrayListUnmanaged(Step) = .empty;
    for (0..rounds) |_| {
        sharing = .empty;
        var wider = try names.clone(arena);
        for (steps, 0..) |*step, index| {
            var own: std.StringHashMapUnmanaged(void) = .empty;
            try step_names_add(arena, step, &own);
            var keys = own.keyIterator();
            const shares = while (keys.next()) |key| {
                if (names.contains(key.*)) break true;
            } else index + 1 == steps.len;
            if (!shares) continue;
            try sharing.append(arena, step.*);
            keys = own.keyIterator();
            while (keys.next()) |key| try wider.put(arena, key.*, {});
        }
        names = wider;
    }
    const left = try steps_standing(arena, steps, sharing.items);
    if (left.len == 0) return left;
    // By where its texts are: another step may say the same.
    if (!std.meta.eql(left[left.len - 1].action, last.action)) return left[0..0];
    return left;
}

/// The `$names` a step has in it.
pub fn step_names_add(
    arena: std.mem.Allocator,
    step: *const Step,
    names: *std.StringHashMapUnmanaged(void),
) !void {
    var texts: stdx.BoundedArrayType([]const u8, 2) = .{};
    switch (step.action) {
        .request => |*request| {
            texts.push(request.path.text);
            if (request.body) |body| texts.push(body.text);
        },
        .let => |*let| {
            try names.put(arena, let.name.text, {});
            texts.push(let.sql.text);
        },
        .worker_end => |*end| {
            try names.put(arena, end.id.text, {});
            if (end.ending == .named) if (end.ending.named.data) |data| texts.push(data.text);
        },
        .packs => |*packs| try names.put(arena, packs.name.text, {}),
        .at, .after, .runs_late, .expect => {},
        .plays, .page => unreachable,
    }
    for (texts.const_slice()) |text| {
        var pos: usize = 0;
        while (check_steps.name_next(text, pos)) |found| {
            pos = found.end;
            try names.put(arena, text[found.start + 1 .. found.end], {});
        }
    }
}

/// The longest text of a request that is left as it is: what a person
/// reads at a glance.
const text_short = 24;

/// `value` with one part less, the one `place` counts to: a field, an
/// element of a list, or half of a long text. Null when it has fewer.
/// Recursion as deep as `value`, which JSON's parser read.
pub fn json_less(
    arena: std.mem.Allocator,
    value: json.Value,
    place: *u32,
) error{OutOfMemory}!?json.Value {
    switch (value) {
        .object => |object| {
            for (object.keys(), 0..) |_, index| {
                if (place.* > 0) {
                    place.* -= 1;
                    continue;
                }
                var less = try object.clone();
                less.orderedRemoveAt(index);
                return .{ .object = less };
            }
            for (object.keys(), object.values()) |name, field| {
                const inner = try json_less(arena, field, place) orelse continue;
                var less = try object.clone();
                try less.put(name, inner);
                return .{ .object = less };
            }
        },
        .array => |array| {
            // Halves first: a long list is mostly not needed whole.
            for ([_]usize{ array.items.len / 2, array.items.len -| 1 }) |length| {
                if (length == array.items.len) continue;
                if (place.* > 0) {
                    place.* -= 1;
                    continue;
                }
                var less: json.Array = .init(arena);
                try less.appendSlice(array.items[0..length]);
                return .{ .array = less };
            }
            for (array.items, 0..) |item, index| {
                const inner = try json_less(arena, item, place) orelse continue;
                var less: json.Array = .init(arena);
                try less.appendSlice(array.items);
                less.items[index] = inner;
                return .{ .array = less };
            }
        },
        .string => |text| if (text.len > text_short) {
            if (place.* > 0) {
                place.* -= 1;
                return null;
            }
            var length = text.len / 2;
            while (length > 0 and text[length] & 0xc0 == 0x80) length -= 1;
            return .{ .string = text[0..length] };
        },
        .null, .bool, .integer, .float, .number_string => {},
    }
    return null;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_steps(arena: std.mem.Allocator, steps: []const u8) ![]const Step {
    const Refusals = @import("check_refusal.zig").Refusals;
    var refusals: Refusals = .{};
    const text = try std.fmt.allocPrint(arena, "test: a\n{s}", .{steps});
    return (try check_steps.parse(arena, text, &refusals)).?.steps;
}

test "random less: a step stands on the names it uses" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const whole = try test_steps(arena,
        \\ann POST /orders {"id": "$order"}
        \\    -> buy ok
        \\let code = SELECT code FROM orders WHERE id = $order
        \\ann POST /open/$code
        \\    -> open ok
        \\charge $order ends timed out
        \\    -> charge_failed ok
        \\after 1h
        \\ann GET /orders/$order
        \\    -> get_order ok
    );
    // All of it stands.
    try testing.expectEqual(whole.len, (try steps_standing(arena, whole, whole)).len);
    // Without the order: no `let` finds its row, nothing sends its code,
    // and no worker has its id. The time, and a request for an order
    // there is none of, are still steps.
    const without = try steps_standing(arena, whole, whole[1..]);
    try testing.expectEqual(@as(usize, 2), without.len);
    try testing.expect(without[0].action == .after);
    try testing.expect(without[1].action == .request);
    // Without the `let`, what it gave is no new id.
    const fewer = [_]Step{ whole[0], whole[2] };
    try testing.expectEqual(@as(usize, 1), (try steps_standing(arena, whole, &fewer)).len);
}

test "random less: without its file, a request that names it is not sent" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const whole = try test_steps(arena,
        \\ann packs $photo jpg 48213 public
        \\ann POST /photos/$cat {"photo": "$photo"}
        \\    -> add_photo ok
        \\ann packs $other pdf 1 private
    );
    try testing.expectEqual(whole.len, (try steps_standing(arena, whole, whole)).len);
    // `$photo` would be a new id there, and the request another.
    try testing.expectEqual(@as(usize, 1), (try steps_standing(arena, whole, whole[1..])).len);
    try testing.expectEqual(@as(usize, 2), (try steps_sharing(arena, whole[0..2], 1)).len);
}

test "random less: a step left out gives no name a value" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const whole = try test_steps(arena,
        \\ann POST /codes
        \\    -> ask ok
        \\let code = SELECT code FROM codes
        \\ann POST /open/$order {"code": "$code"}
        \\    -> open ok
        \\let total = SELECT total FROM orders WHERE id = $order
    );
    try testing.expectEqual(whole.len, (try steps_standing(arena, whole, whole)).len);
    // Without the code, the request that named the order is not sent.
    const fewer = [_]Step{ whole[0], whole[2], whole[3] };
    try testing.expectEqual(@as(usize, 1), (try steps_standing(arena, whole, &fewer)).len);
}

test "random less: the steps that share a name with the last one" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const steps = try test_steps(arena,
        \\ann POST /orders {"id": "$other"}
        \\    -> buy ok
        \\ann POST /orders {"id": "$order"}
        \\    -> buy ok
        \\let code = SELECT code FROM orders WHERE id = $order
        \\ann POST /open/$code
        \\    -> open ok
    );
    // The `let` alone shares its name, and does not stand without the
    // order it reads.
    try testing.expectEqual(@as(usize, 0), (try steps_sharing(arena, steps, 1)).len);
    const wider = try steps_sharing(arena, steps, 2);
    try testing.expectEqual(@as(usize, 3), wider.len);
    try testing.expectEqualStrings("{\"id\": \"$order\"}", wider[0].action.request.body.?.text);
    // To the `let`: the order it names is a round away.
    try testing.expectEqual(@as(usize, 2), (try steps_sharing(arena, steps[0..3], 1)).len);
}

test "random less: each part of a request left out once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const text = "{\"a\": 1, \"list\": [{\"b\": 2}, 3, 4], \"long\": \"" ++ "\u{e9}" ** 15 ++ "\"}";
    const value = try json.parseFromSliceLeaky(json.Value, arena, text, .{});
    const expected = [_][]const u8{
        "{\"list\":[{\"b\":2},3,4],\"long\":\"" ++ "\u{e9}" ** 15 ++ "\"}",
        "{\"a\":1,\"long\":\"" ++ "\u{e9}" ** 15 ++ "\"}",
        "{\"a\":1,\"list\":[{\"b\":2},3,4]}",
        "{\"a\":1,\"list\":[{\"b\":2}],\"long\":\"" ++ "\u{e9}" ** 15 ++ "\"}",
        "{\"a\":1,\"list\":[{\"b\":2},3],\"long\":\"" ++ "\u{e9}" ** 15 ++ "\"}",
        "{\"a\":1,\"list\":[{},3,4],\"long\":\"" ++ "\u{e9}" ** 15 ++ "\"}",
        // Half of its bytes would cut a character.
        "{\"a\":1,\"list\":[{\"b\":2},3,4],\"long\":\"" ++ "\u{e9}" ** 7 ++ "\"}",
    };
    for (expected, 0..) |line, number| {
        var place: u32 = @intCast(number);
        const less = (try json_less(arena, value, &place)).?;
        try testing.expectEqualStrings(line, try json.stringifyAlloc(arena, less, .{}));
    }
    var place: u32 = expected.len;
    try testing.expectEqual(@as(?json.Value, null), try json_less(arena, value, &place));
}
