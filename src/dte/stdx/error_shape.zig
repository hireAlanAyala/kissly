//! The one shape of an error that is not of a line of the project's source
//! (those are `build_diagnostic.zig`'s and `check_refusal.zig`'s):
//!
//!     error[disk_full]: the disk of /var/lib/shop is full
//!       --> database or disk is full
//!       = saved: nothing was changed
//!       = cause: ...
//!       = why: ...
//!       = help: ...
//!
//! Whoever has read one knows where to look in every other
//! (`docs/internal/decision-error-messages.md`, "One shape, everywhere").
//! The words stay where the error is raised, and `check` holds them to the
//! shape as they are compiled: an error whose lines are in another order,
//! or that does not say what to do now, does not compile.
//!
//! What prints one is a function for each kind, which takes a name of that
//! kind's list: a refused start's (`start_error.zig`), a command's
//! (`command_error.zig`).

const std = @import("std");

/// The lines after the first, in their order. A place and a help may be
/// given more than once; every other line, once.
const Line = enum { place, saved, cause, why, help, note };

/// Where a line is of `format`, by how it begins.
const begins = std.enums.directEnumArray(Line, []const u8, 0, .{
    .place = "  --> ",
    .saved = "  = saved: ",
    .cause = "  = cause: ",
    .why = "  = why: ",
    .help = "  = help: ",
    .note = "  = note: ",
});

/// What is wrong with the shape of an error's words, or null. `format` is
/// everything after `error[name]: `.
fn fault(comptime format: []const u8) ?[]const u8 {
    @setEvalBranchQuota(200_000);
    if (!std.mem.endsWith(u8, format, "\n")) return "it does not end its last line";
    var lines = std.mem.splitScalar(u8, format[0 .. format.len - 1], '\n');
    const title = lines.first();
    if (title.len == 0) return "it does not say what happened";
    if (title[title.len - 1] == '.') return "its first line ends with a full stop";
    var last: ?Line = null;
    var helped = false;
    while (lines.next()) |line| {
        const found: Line = for (begins, 0..) |begin, index| {
            if (std.mem.startsWith(u8, line, begin)) break @enumFromInt(index);
        } else return "a line is none of `-->`, saved, cause, why, help and note";
        if (last) |before| {
            if (@intFromEnum(found) < @intFromEnum(before)) return "its lines are out of order";
            const again = found == .place or found == .help;
            if (found == before and !again) return "a line is given twice";
        }
        if (found == .help) helped = true;
        last = found;
    }
    if (!helped) return "it does not say what to do now";
    return null;
}

/// Hold an error's words to the shape, as they are compiled.
pub fn check(comptime format: []const u8) void {
    comptime if (fault(format)) |what| {
        @compileError("an error's words: " ++ what ++ ": " ++ format);
    };
}

test "error shape: the lines are in one order, and the last says what to do" {
    const good = "it is so\n  --> a\n  --> b\n  = saved: nothing\n  = cause: c\n  = why: w\n" ++
        "  = help: h\n  = help: i\n  = note: n\n";
    try std.testing.expectEqual(null, comptime fault(good));
    try std.testing.expectEqual(null, comptime fault("it is so\n  = help: h\n"));
    const bad = [_]struct { []const u8, []const u8 }{
        .{ "it is so\n  = help: h", "it does not end its last line" },
        .{ "\n  = help: h\n", "it does not say what happened" },
        .{ "it is so.\n  = help: h\n", "its first line ends with a full stop" },
        .{ "it is so\n", "it does not say what to do now" },
        .{ "it is so\n  = why: w\n", "it does not say what to do now" },
        .{ "it is so\n  = help: h\n  = why: w\n", "its lines are out of order" },
        .{ "it is so\n  = why: w\n  = saved: s\n  = help: h\n", "its lines are out of order" },
        .{ "it is so\n  = why: w\n  = why: w\n  = help: h\n", "a line is given twice" },
        .{
            "it is so\nand more\n  = help: h\n",
            "a line is none of `-->`, saved, cause, why, help and note",
        },
    };
    inline for (bad) |case| {
        try std.testing.expectEqualStrings(case[1], (comptime fault(case[0])).?);
    }
}
