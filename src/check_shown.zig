//! Whether some test of the project shows the text a `hides` looks for.
//! A `hides` whose text is misspelt holds whatever the page says, so
//! `kissly check` refuses one that nothing shows (`hides_unshown`):
//! a `shows` of the same text is what says that a page can hold it.
//!
//! The project's tests are read for it, and none is played: a run of one
//! test by its name refuses what a run of them all refuses, and no more.
//! They are read by their lines (`check_steps.Words`), so that a mistake
//! elsewhere in a file does not take its `shows` from the others.
//!
//!   - `shows "Lamp, 39.98"` shows `39.98` too: a page that says the
//!     first says the second. White space is compared as on a page.
//!   - Under a request, `ann opens` or `ann sees`, it is one and the same.
//!   - A list's lines count when a test plays the list, and its `hides`
//!     are looked at then: a list no test plays shows nothing to anyone.
//!   - No `$name` is in such a text (`value_in_page_text`), and no value
//!     is needed to compare two of them.

const std = @import("std");
const assert = std.debug.assert;
const check_lists = @import("check_lists.zig");
const check_page = @import("check_page.zig");
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");

pub const Shown = struct {
    arena: std.mem.Allocator,
    /// Every text shown, once, each after `text_end`.
    texts: std.ArrayListUnmanaged(u8) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    /// The names of the lists a test plays.
    played: std.StringHashMapUnmanaged(void) = .empty,

    /// Between two texts: no UTF-8 text holds it, so none is found in
    /// the end of one and the beginning of the next.
    const text_end = 0xff;

    /// What the lines of a test show, and the lists it plays.
    pub fn test_add(shown: *Shown, content: []const u8) !void {
        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |line_raw| {
            var words = words_of(line_raw) orelse continue;
            if (indented(line_raw)) {
                try shown.line_add(&words);
                continue;
            }
            // `ann plays sign_in {...}`.
            _ = words.next();
            const second = words.next() orelse continue;
            if (!std.mem.eql(u8, second.text, "plays")) continue;
            const list = words.next() orelse continue;
            try shown.played.put(shown.arena, list.text, {});
        }
    }

    /// What the lines of a list show, when a test plays it: after every
    /// test was read.
    pub fn list_add(shown: *Shown, list: *const check_lists.List) !void {
        if (!shown.played.contains(list.name)) return;
        var lines = std.mem.splitScalar(u8, list.content, '\n');
        while (lines.next()) |line_raw| {
            if (!indented(line_raw)) continue;
            var words = words_of(line_raw) orelse continue;
            try shown.line_add(&words);
        }
    }

    fn line_add(shown: *Shown, words: *check_steps.Words) !void {
        if (!std.mem.eql(u8, words.next().?.text, "shows")) return;
        const source = words.rest() orelse return;
        const text = try check_steps.string_parse(shown.arena, source.text) orelse return;
        const words_one = try check_page.spaces_one(shown.arena, text);
        if (words_one.len == 0) return;
        const entry = try shown.seen.getOrPut(shown.arena, words_one);
        if (entry.found_existing) return;
        try shown.texts.append(shown.arena, text_end);
        try shown.texts.appendSlice(shown.arena, words_one);
    }

    fn says(shown: *const Shown, text: []const u8) !bool {
        const sought = try check_page.spaces_one(shown.arena, text);
        assert(sought.len > 0);
        return std.mem.indexOf(u8, shown.texts.items, sought) != null;
    }

    /// Refuse each `hides` of `steps` whose text nothing shows. The steps
    /// of a list are looked at with the list, and not in the tests that
    /// play it.
    pub fn refuse(
        shown: *const Shown,
        steps: []const check_steps.Step,
        refusals: *check_refusal.Refusals,
    ) !void {
        for (steps) |*step| {
            if (step.played != null) continue;
            const page = switch (step.action) {
                .request => |*request| request.page,
                .page => |*on_page| on_page.page,
                else => continue,
            };
            for (page) |*line| {
                if (line.kind != .hides or try shown.says(line.text)) continue;
                refusals.add(.hides_unshown, line.source, "no test shows this", try std.fmt
                    .allocPrint(shown.arena, "correct the text if it is misspelt. If it is " ++
                    "right, write `shows {s}` at a step whose page says it, in this test or in " ++
                    "another file of tests/: all of them are read, those this run does not play " ++
                    "too. If only a mistake would put it on a page, no step can show it: say " ++
                    "with `shows` what the page says instead", .{line.source.text}));
            }
        }
    }
};

fn indented(line: []const u8) bool {
    return line.len > 0 and (line[0] == ' ' or line[0] == '\t');
}

/// The line's words, as the parser takes them; null for a blank line.
fn words_of(line_raw: []const u8) ?check_steps.Words {
    const line = std.mem.trimRight(u8, line_raw, " \t\r");
    if (line.len == 0) return null;
    return .{ .line = .{ .text = line } };
}

const testing = std.testing;

fn unshown_expect(expected: []const []const u8, tests: []const []const u8) !void {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const list = try check_lists.test_list(arena, "buy", "steps: buys\n\n" ++
        "they GET /a\n    -> list ok\n    shows \"Bought\"\n");
    var shown: Shown = .{ .arena = arena };
    for (tests) |content| try shown.test_add(content);
    try shown.list_add(&list);
    var refusals: check_refusal.Refusals = .{};
    const written = (try check_steps.parse(arena, tests[0], &refusals)).?;
    try shown.refuse(written.steps, &refusals);
    try testing.expectEqual(expected.len, refusals.total);
    for (expected, refusals.items.const_slice()) |text, *refusal| {
        try testing.expectEqual(check_refusal.Kind.hides_unshown, refusal.kind);
        try testing.expectEqualStrings(text, refusal.span.text(tests[0]));
    }
}

test "shown: a `hides` is refused when no test shows its text" {
    const get = "ann GET /a\n    -> list ok\n    ";
    const hides = "test: a\n\n" ++ get ++ "hides \"Sold  out\"\n";
    const cases = [_]struct { shown: bool, other: []const u8 }{
        .{ .shown = false, .other = "test: b\n" ++ get ++ "shows \"Sold ot\"\n" },
        .{ .shown = false, .other = "test: b\n" ++ get ++ "hides \"Sold out\"\n" },
        // Two texts are not one.
        .{ .shown = false, .other = get ++ "shows \"Sold\"\n    shows \"out\"\n" },
        // In a step's data, and in its name.
        .{ .shown = false, .other = "test: shows \"Sold out\"\nann POST /a {\"b\": \"Sold out\"}" },
        .{ .shown = false, .other = "shows \"Sold out\"\n" },
        .{ .shown = true, .other = "test: b\n" ++ get ++ "shows \"Sold out\"\n" },
        .{ .shown = true, .other = "ann sees\r\n\tshows  \"All Sold\\u0020 out today\" \r\n" },
        // A mistake elsewhere in the file takes nothing from its `shows`.
        .{ .shown = true, .other = "tset b\nwait 5\n" ++ get ++ "shows \"Sold out\"\n" },
    };
    for (cases) |case| {
        errdefer std.debug.print("for:\n{s}\n", .{case.other});
        const expected: []const []const u8 = if (case.shown) &.{} else &.{"\"Sold  out\""};
        try unshown_expect(expected, &.{ hides, case.other });
    }
}

test "shown: a list's `shows` counts when a test plays the list" {
    const hides = "test: a\nann opens /a\n    -> list ok\nann sees\n    hides \"Bought\"\n";
    try unshown_expect(&.{"\"Bought\""}, &.{hides});
    try unshown_expect(&.{}, &.{ hides, "test: b\nbob plays buy {\"order\": \"$order\"}\n" });
}
