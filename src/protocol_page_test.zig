//! The protocol page's table of constants (`docs/internal/sidecar-protocol.md`,
//! "Constants") held to the numbers the server writes for every adapter
//! (`packages/vectors/primitives.json`, `constants`). The page is what an
//! author of a new adapter reads, and twice a number in it had gone stale
//! with nothing to say so. A row is compared by its name; the few rows that
//! file does not hold are named here, so a new row is either checked or
//! added to that list on purpose.

const std = @import("std");
const testing = std.testing;

const page_path = "docs/internal/sidecar-protocol.md";
const vectors_path = "packages/vectors/primitives.json";

/// The rows `primitives.json` does not state. One that it comes to state
/// fails the test until it is taken off this list.
const rows_not_in_vectors = [_][]const u8{
    "session_user_size",
    "pipeline_slots_max",
    "worker_stop_grace_ms",
    "parameters_max",
    "max_route_params",
};

/// The table has 34 rows today. Fewer than this and the test is reading
/// another table, or none.
const rows_min = 30;

test "protocol page: every constant in its table is the vectors' number" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const page = try std.fs.cwd().readFileAlloc(arena, page_path, 1024 * 1024);
    const vectors_text = try std.fs.cwd().readFileAlloc(arena, vectors_path, 1024 * 1024);
    const vectors = try std.json.parseFromSliceLeaky(std.json.Value, arena, vectors_text, .{});
    const constants = vectors.object.get("constants").?.object;

    const heading = "\n## Constants\n";
    const start = std.mem.indexOf(u8, page, heading).? + heading.len;
    const end = start + std.mem.indexOf(u8, page[start..], "\n## ").?;

    var rows: u32 = 0;
    var compared: u32 = 0;
    var listed_seen: u32 = 0;
    var lines = std.mem.splitScalar(u8, page[start..end], '\n');
    while (lines.next()) |line| {
        // A row: | `name` | 4096 (words) | what it is |
        if (!std.mem.startsWith(u8, line, "| `")) continue;
        var cells = std.mem.splitSequence(u8, line[2..], " | ");
        const name = std.mem.trim(u8, cells.next().?, "`");
        const value_text = cells.next().?;
        var digits: usize = 0;
        while (digits < value_text.len and std.ascii.isDigit(value_text[digits])) digits += 1;
        try testing.expect(digits > 0);
        const value = try std.fmt.parseInt(i64, value_text[0..digits], 10);
        rows += 1;

        const listed = for (rows_not_in_vectors) |absent| {
            if (std.mem.eql(u8, absent, name)) break true;
        } else false;
        if (constants.get(name)) |stated| {
            if (listed) {
                std.debug.print("{s}: the vectors state it now: take it off the list\n", .{name});
                return error.TestUnexpectedResult;
            }
            if (stated.integer != value) {
                std.debug.print("{s}: the page says {d}, the vectors {d}\n", .{
                    name, value, stated.integer,
                });
                return error.TestExpectedEqual;
            }
            compared += 1;
        } else {
            if (!listed) {
                std.debug.print("{s}: a row that is in no vector and on no list\n", .{name});
                return error.TestUnexpectedResult;
            }
            listed_seen += 1;
        }
    }
    try testing.expect(rows >= rows_min);
    try testing.expectEqual(rows, compared + listed_seen);
    // Every name on the list is a row: a name left behind checks nothing.
    try testing.expectEqual(@as(u32, rows_not_in_vectors.len), listed_seen);
}

test "protocol page: the rule on a CALL's length names the test that holds the server to it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const page = try std.fs.cwd().readFileAlloc(arena, page_path, 1024 * 1024);
    const harness = try std.fs.cwd().readFileAlloc(
        arena,
        "src/sim_sidecar_harness.zig",
        1024 * 1024,
    );
    try testing.expect(std.mem.indexOf(
        u8,
        page,
        "A CALL is exactly as long as its fields say.",
    ) != null);
    try testing.expect(std.mem.indexOf(u8, page, "`calls_as_text_check`") != null);
    // The check the page names is there, and stops on a length that is wrong.
    try testing.expect(std.mem.indexOf(u8, harness, "fn calls_as_text_check(") != null);
    try testing.expect(std.mem.indexOf(
        u8,
        harness,
        "the server sent a CALL that is not exactly as long",
    ) != null);
}
