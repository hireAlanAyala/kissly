//! One part of a list that is divided over several machines: `2/3` is
//! the second of three. An item is in a part by its place in the list,
//! so the list itself is what is divided: nobody
//! writes down which item is where, and a new item is in a part without
//! anybody giving it one.
//!
//! CI's machines for test-project are the use of it: the runner
//! (`src/test_runner.zig`) takes the tests of its part, the build
//! (`SharedCheck` in `build.zig`) checks that all of them ran, and
//! `src/tidy.zig` that the workflow starts every part.

const std = @import("std");
const assert = std.debug.assert;

pub const Part = struct {
    /// From 1.
    number: u32,
    count: u32,

    pub const whole: Part = .{ .number = 1, .count = 1 };

    /// More than the machines a run may have: a number over it is a
    /// mistake.
    pub const count_max = 16;

    /// `2/3`, and nothing but it. Null for anything else.
    pub fn parse(text: []const u8) ?Part {
        const slash = std.mem.indexOfScalar(u8, text, '/') orelse return null;
        const number = std.fmt.parseUnsigned(u32, text[0..slash], 10) catch return null;
        const count = std.fmt.parseUnsigned(u32, text[slash + 1 ..], 10) catch return null;
        if (count == 0 or count > count_max) return null;
        if (number == 0 or number > count) return null;
        return .{ .number = number, .count = count };
    }

    /// Whether the item at `index` of the list, from 0, is in this part. The
    /// items are dealt back and forth, 1 2 3 3 2 1 1 2 3: of a list with the
    /// largest first, no part has the larger of every deal.
    pub fn holds(part: Part, index: usize) bool {
        assert(part.number >= 1);
        assert(part.number <= part.count);
        const place = index % part.count;
        const back = (index / part.count) % 2 == 1;
        return part.number - 1 == if (back) part.count - 1 - place else place;
    }

    pub fn format(
        part: Part,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        try writer.print("{d}/{d}", .{ part.number, part.count });
    }
};

test "Part: the parts of a list are together the whole list, each item in one" {
    for (1..Part.count_max + 1) |count| {
        for (0..3 * Part.count_max) |index| {
            var held: u32 = 0;
            for (1..count + 1) |number| {
                const part: Part = .{ .number = @intCast(number), .count = @intCast(count) };
                held += @intFromBool(part.holds(index));
            }
            try std.testing.expectEqual(1, held);
        }
    }
}

test "Part: parse" {
    try std.testing.expectEqual(Part{ .number = 2, .count = 3 }, Part.parse("2/3").?);
    try std.testing.expectEqual(Part.whole, Part.parse("1/1").?);
    for ([_][]const u8{
        "", "2", "/", "2/", "/3", "0/3", "4/3", "1/0", "1/17", "-1/3", "1/3/3", "1 /3", "a/b",
    }) |text| {
        try std.testing.expectEqual(null, Part.parse(text));
    }
}
