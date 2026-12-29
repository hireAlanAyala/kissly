//! What was meant by a word that is none of those there are: a flag, a
//! command, a key of a settings file. Ours: `flags.zig` uses it for a
//! mistyped argument, and has it from no other place because it is built
//! alone in its own test.

const std = @import("std");
const assert = std.debug.assert;

/// The most of a word that may be wrong for it to be another one: two
/// characters, and of a short word only one in three: `fix` is two from
/// `dev` and from nothing anybody meant.
const distance_max = 2;

/// A longer word is no mistyping of ours, which are all shorter: `find`
/// asserts it. It bounds the row `edit_distance` works in.
const name_length_max = 32;

/// The one name `typed` is a mistyping of: the nearest, when no other is
/// as near. Null otherwise: a wrong guess costs more than none.
pub fn find(names: []const []const u8, typed: []const u8) ?[]const u8 {
    if (typed.len > name_length_max + distance_max) return null;
    const most = @min(distance_max, @max(typed.len, 3) / 3);
    assert(most >= 1);

    var near: ?[]const u8 = null;
    var near_distance: usize = most + 1;
    for (names) |name| {
        assert(name.len <= name_length_max);
        const distance = edit_distance(typed, name);
        if (distance < near_distance) {
            near = name;
            near_distance = distance;
        } else if (distance == near_distance and distance <= most) {
            near = null;
        }
    }
    return near;
}

/// Levenshtein distance: how many characters are put in, taken out or
/// changed. One row at a time.
fn edit_distance(a: []const u8, b: []const u8) usize {
    assert(b.len <= name_length_max);
    var row: [name_length_max + 1]usize = undefined;
    for (row[0 .. b.len + 1], 0..) |*cell, index| cell.* = index;
    for (a, 0..) |a_byte, a_index| {
        var diagonal = row[0];
        row[0] = a_index + 1;
        for (b, 0..) |b_byte, b_index| {
            const above = row[b_index + 1];
            const replace = diagonal + @intFromBool(a_byte != b_byte);
            row[b_index + 1] = @min(replace, @min(above, row[b_index]) + 1);
            diagonal = above;
        }
    }
    return row[b.len];
}

test "near: the one name a word is a mistyping of, and none when two are as near" {
    const names = [_][]const u8{ "--port", "--address", "--data", "--trace", "--trace-max" };
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "--adress", "--address" },
        .{ "--prot", "--port" },
        .{ "--port", "--port" },
        .{ "--dta", "--data" },
        .{ "--trace-mx", "--trace-max" },
        .{ "--seconds", null },
        .{ "", null },
        .{ "--address-of-the-server-that-is-asked", null },
    }) |case| {
        const near = find(&names, case[0]);
        if (case[1]) |name| {
            try std.testing.expectEqualStrings(name, near.?);
        } else {
            try std.testing.expectEqual(null, near);
        }
    }
    const commands = [_][]const u8{ "new", "dev", "check", "start", "restore" };
    try std.testing.expectEqualStrings("check", find(&commands, "chek").?);
    // One from `dev`, and one from `new`.
    try std.testing.expectEqual(null, find(&commands, "dew"));
    try std.testing.expectEqual(null, find(&commands, "fix"));
    try std.testing.expectEqual(null, find(&.{ "ab1", "ab2" }, "ab3"));
    // A nearer one after two that tie, and a tie after a nearer one.
    const ties_first = [_][]const u8{ "abcdxx", "abcdyy", "abcdef" };
    try std.testing.expectEqualStrings("abcdef", find(&ties_first, "abcdeg").?);
    const ties_last = [_][]const u8{ "abcdef", "abcdxx", "abcdyy" };
    try std.testing.expectEqualStrings("abcdef", find(&ties_last, "abcdeg").?);
}
