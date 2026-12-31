//! Where a step's data stops being JSON, and what is wrong there. The
//! data is a whole line of a test (`{"name": Milk, "quantity": 2}`), and
//! a mark under all of it sends its reader to look for what is one
//! character. Words are given to the slips of a hand: a text with no
//! quotes, or in single ones, a comma too many, a `}` too few.

const std = @import("std");
const assert = std.debug.assert;

const check_steps = @import("check_steps.zig");
const stdx = @import("stdx");
const json_validate = @import("dte/json_validate.zig");

const Word = check_steps.Word;

/// The part of the data that is wrong, and what is wrong with it.
pub const Wrong = struct { word: Word, label: []const u8 };

/// `data` is no JSON object: where, and why.
pub fn wrong(arena: std.mem.Allocator, data: Word) error{OutOfMemory}!Wrong {
    const text = data.text;
    assert(text.len > 0);
    const whole: Wrong = .{ .word = data, .label = "not a JSON object" };
    if (text[0] != '{') return whole;
    const refusal = json_validate.validate(text, .any) orelse return whole;
    // Nested too deep: every byte of it is JSON.
    if (refusal.reason != .syntax) return whole;
    if (refusal.offset == text.len) {
        return .{
            .word = data.part(text.len - 1, text.len),
            .label = if (open_last(text) == '[') "no `]` after it" else "no `}` after it",
        };
    }
    const at = refusal.offset;
    if (at > 0 and open_last(text[0..at]) == null) {
        return .{ .word = data.part(at, text.len), .label = "after the end of the object" };
    }
    switch (text[at]) {
        '\'' => return .{
            .word = data.part(at, value_end(text, at)),
            .label = "a text is in double quotes",
        },
        '"' => if (std.mem.indexOfScalarPos(u8, text, at + 1, '"') == null) return .{
            .word = data.part(at, text.len),
            .label = "a text with no `\"` at its end",
        } else return .{
            .word = data.part(at, value_end(text, at)),
            .label = "JSON does not read this here",
        },
        '}', ']' => {
            const before = std.mem.trimRight(u8, text[0..at], " \t");
            if (before[before.len - 1] == ',') return .{
                .word = data.part(before.len - 1, before.len),
                .label = "a comma, and nothing after it",
            };
            return .{ .word = data.part(at, at + 1), .label = "nothing before it" };
        },
        else => {},
    }
    const part = data.part(at, value_end(text, at));
    if (!std.ascii.isAlphabetic(text[at]) and text[at] != '_' and text[at] != '$' and
        text[at] < 0x80) return .{ .word = part, .label = "JSON does not read this here" };
    for ([_][]const u8{ "true", "false", "null" }) |known| {
        if (!std.ascii.eqlIgnoreCase(part.text, known)) continue;
        return .{ .word = part, .label = try std.fmt.allocPrint(
            arena,
            "`{s}`, in small letters",
            .{known},
        ) };
    }
    return .{ .word = part, .label = try std.fmt.allocPrint(
        arena,
        "write it in double quotes: `\"{s}\"`",
        .{std.mem.trim(u8, part.text, "\"")},
    ) };
}

/// Where what is written at `at` ends: a comma, a colon or a bracket of
/// the data around it, and the spaces before that.
fn value_end(text: []const u8, at: usize) usize {
    const stop = std.mem.indexOfAnyPos(u8, text, at + 1, ",:{}[]") orelse text.len;
    const end = std.mem.trimRight(u8, text[0..stop], " \t").len;
    return @max(end, at + 1);
}

/// The innermost bracket left open at the end of `text`, the start of
/// some JSON. Null: none is.
fn open_last(text: []const u8) ?u8 {
    var opened: [json_validate.depth_max]u8 = undefined;
    var depth: u32 = 0;
    var in_text = false;
    var pos: usize = 0;
    while (pos < text.len) : (pos += 1) switch (text[pos]) {
        '\\' => pos += 1,
        '"' => in_text = !in_text,
        '{', '[' => if (!in_text) {
            // It was read to its end: never deeper than the reader goes.
            opened[depth] = text[pos];
            depth += 1;
        },
        '}', ']' => if (!in_text) {
            depth -= 1;
        },
        else => {},
    };
    return if (depth == 0) null else opened[depth - 1];
}

const testing = std.testing;

test "data: a slip of a hand is marked where it is, with what to do" {
    const cases = [_][3][]const u8{
        .{ "{\"name\": Milk}", "Milk", "write it in double quotes: `\"Milk\"`" },
        .{ "{\"name\": Oat milk , \"n\": 2}", "Oat milk", "in double quotes: `\"Oat milk\"`" },
        .{ "{name: \"Milk\"}", "name", "write it in double quotes: `\"name\"`" },
        .{ "{\"id\": $milk}", "$milk", "write it in double quotes: `\"$milk\"`" },
        .{ "{'name': 'Milk'}", "'name'", "a text is in double quotes" },
        .{ "{\"name\": 'Milk'}", "'Milk'", "a text is in double quotes" },
        .{ "{\"name\": \"Milk\",}", ",", "a comma, and nothing after it" },
        .{ "{\"names\": [1, 2, ]}", ",", "a comma, and nothing after it" },
        .{ "{\"name\": \"Milk\"", "\"", "no `}` after it" },
        .{ "{\"names\": [\"]\", {}", "}", "no `]` after it" },
        .{ "{\"name\": \"Milk}", "\"Milk}", "a text with no `\"` at its end" },
        .{ "{\"name\": }", "}", "nothing before it" },
        .{ "{\"paid\": True}", "True", "`true`, in small letters" },
        .{ "{\"n\": .5}", ".5", "JSON does not read this here" },
        .{ "{\"n\": \"\\q\"}", "\"\\q\"", "JSON does not read this here" },
        .{ "{\"n\": 1} more", "more", "after the end of the object" },
        .{ "{\"n\": 1}}", "}", "after the end of the object" },
        .{ "{\"name\": Milk\"}", "Milk\"", "write it in double quotes: `\"Milk\"`" },
        .{ "Milk", "Milk", "not a JSON object" },
        .{ "[1]", "[1]", "not a JSON object" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const found = try wrong(arena_state.allocator(), .{ .text = case[0], .at = 7 });
        try testing.expectEqualStrings(case[1], found.word.text);
        try testing.expect(std.mem.endsWith(u8, found.label, case[2]));
        // Where it is said to be, it is.
        const at = found.word.at - 7;
        try testing.expectEqualStrings(case[1], case[0][at..][0..case[1].len]);
    }
}

test "data: any bytes have a place in them and words" {
    var prng = stdx.PRNG.from_seed_testing();
    const bytes = "{}[],:\"'\\ $a1-tn\xc3";
    for (0..2000) |_| {
        var text: [24]u8 = undefined;
        for (&text) |*byte| byte.* = bytes[prng.index(bytes)];
        text[0] = '{';
        const size = prng.range_inclusive(usize, 1, text.len);
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        const found = try wrong(arena_state.allocator(), .{ .text = text[0..size] });
        try testing.expect(found.word.text.len > 0);
        try testing.expect(found.word.end() <= size);
        try testing.expect(found.label.len > 0);
    }
}
