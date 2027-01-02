//! The tests of plain functions, for `unit_tests` in .framework. An
//! action is tested by tests/.

const std = @import("std");

test {
    _ = @import("compile_facts.zig");
    _ = @import("compile_files.zig");
    _ = @import("compile_lines.zig");
    _ = @import("limits.zig");
    _ = @import("parts.zig");
}

const actions = .{
    "check_text.zig",  "get_output.zig", "make_part.zig",  "name_files.zig",
    "put_piece.zig",   "save_file.zig",  "seal_build.zig", "show_build.zig",
    "start_build.zig",
};

fn holds(source: []const u8, text: []const u8) bool {
    return std.mem.indexOf(u8, source, text) != null;
}

/// The one write that changes a row, whole.
const seal_sql = "\"UPDATE builds SET sealed = 1 WHERE id = ?1 AND sealed = 0\"";

// Rule 2. A build's seal is the one thing that changes, and only
// `seal_build` writes it.
test "no action changes or deletes a row, but for the seal" {
    var seals: u32 = 0;
    inline for (actions) |name| {
        const source = @embedFile(name);
        seals += @intCast(std.mem.count(u8, source, seal_sql));
        const updates = comptime std.mem.eql(u8, name, "seal_build.zig");
        try std.testing.expectEqual(@intFromBool(updates), std.mem.count(u8, source, "UPDATE"));
        for ([_][]const u8{ "DELETE", "REPLACE", "ON CONFLICT" }) |word| {
            try std.testing.expect(!holds(source, word));
        }
    }
    try std.testing.expectEqual(1, seals);
}

// Rule 3. The size of a piece is said once, in `limits.pieces`, and checked by
// parts.zig as the pieces are read.
test "no action cuts a text in its own way" {
    inline for (actions ++ .{"compile_files.zig"}) |name| {
        const source = @embedFile(name);
        for ([_][]const u8{
            "Cut{", "Cut = .{", ".part_bytes = ", "* limits.piece_bytes",
        }) |own| {
            try std.testing.expect(!holds(source, own));
        }
    }
    // Who reads the pieces of a text takes them from a run.
    inline for (.{ "check_text.zig", "save_file.zig" }) |name| {
        try std.testing.expect(holds(@embedFile(name), "run.take("));
    }
}

// Rule 6. A reading is found by the text it is of and by who read it, and
// never by its path alone.
test "every query for a reading names the text, the reader and where Zig runs" {
    inline for (.{
        "name_files.zig", "save_file.zig", "seal_build.zig", "show_build.zig",
    }) |name| {
        const source = @embedFile(name);
        try std.testing.expect(holds(source, "files.text_hash = "));
        try std.testing.expect(holds(source, "files.made_by = builds.made_by"));
        try std.testing.expect(holds(source, "files.zig = builds.zig"));
    }
    inline for (.{ "make_part.zig", "seal_build.zig" }) |name| {
        const source = @embedFile(name);
        const joins = std.mem.count(u8, source, "JOIN files USING (");
        const whole = std.mem.count(u8, source, "JOIN files USING (path, text_hash, made_by, zig)");
        // And by its number, which a query found so.
        const by_number = std.mem.count(u8, source, "files USING (version)");
        try std.testing.expectEqual(joins, whole + by_number);
    }
    inline for (.{
        "check_text.zig", "get_output.zig", "put_piece.zig", "start_build.zig",
    }) |name| {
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
