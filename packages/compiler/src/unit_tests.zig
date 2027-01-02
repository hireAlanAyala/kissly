//! The tests of plain functions, for `unit_tests` in .framework. An
//! action is tested by tests/.

const std = @import("std");

test {
    _ = @import("compile_facts.zig");
    _ = @import("limits.zig");
}

const actions = .{
    "check_text.zig", "name_files.zig", "put_piece.zig",
    "save_file.zig",  "show_build.zig", "start_build.zig",
};

fn holds(source: []const u8, text: []const u8) bool {
    return std.mem.indexOf(u8, source, text) != null;
}

// Rule 2. The one write that may change a row is the seal's, which is not
// there yet.
test "no action changes or deletes a row" {
    inline for (actions) |name| {
        const source = @embedFile(name);
        for ([_][]const u8{ "UPDATE", "DELETE", "REPLACE", "ON CONFLICT" }) |word| {
            try std.testing.expect(!holds(source, word));
        }
    }
}

// Rule 6. A reading is found by the text it is of and by who read it, and
// never by its path alone.
test "every query for a reading names the text, the reader and where Zig runs" {
    inline for (.{ "name_files.zig", "save_file.zig", "show_build.zig" }) |name| {
        const source = @embedFile(name);
        try std.testing.expect(holds(source, "files.text_hash = "));
        try std.testing.expect(holds(source, "files.made_by = builds.made_by"));
        try std.testing.expect(holds(source, "files.zig = builds.zig"));
    }
    inline for (.{ "check_text.zig", "put_piece.zig", "start_build.zig" }) |name| {
        try std.testing.expect(!holds(@embedFile(name), "FROM files"));
    }
}

// A fact's `how` and `flags` are numbers here, kept as they came: what they
// mean is known by the functions of their kind in compile_facts.zig alone.
test "no action reads what a fact's `how` or `flags` means" {
    inline for (actions ++ .{"limits.zig"}) |name| {
        const source = @embedFile(name);
        // In two parts: our own check of raw fields reads this file too.
        for ([_][]const u8{ "." ++ "how", "." ++ "flags", "HowType", "FlagsType" }) |field| {
            try std.testing.expect(!holds(source, field));
        }
    }
}
