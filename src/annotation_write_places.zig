//! The list of where each write is written, for a save that fails
//! (`dte/write_places.zig`): the text of each `db.execute` in a sidecar's
//! [handle], as the SDK sends it, and its line and column in the file the
//! developer edits.

const std = @import("std");
const assert = std.debug.assert;

const closure_reader = @import("client_closure.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");
const write_places = @import("dte/write_places.zig");

/// Room for what ends a place that does not say each: " or 4096 more".
const more_size_max = " or ".len + 10 + " more".len;

/// Every place of one text in one handle, `src/pay.ts:31:3 or
/// src/pay.ts:40:3`: as many as there is room for, and how many more.
const Place = struct {
    buffer: [write_places.place_max - more_size_max]u8 = undefined,
    len: usize = 0,
    more: u32 = 0,

    fn add(place: *Place, path: []const u8, at: diagnostic.Location) void {
        assert(at.line > 0);
        const word = if (place.len == 0) "" else " or ";
        // One left out ends them: those said are the first.
        if (place.more == 0) {
            if (std.fmt.bufPrint(place.buffer[place.len..], "{s}{s}:{d}:{d}", .{
                word, path, at.line, at.column,
            })) |added| {
                place.len += added.len;
                return;
            } else |_| {}
        }
        place.more += 1;
    }

    fn said(place: *const Place) []const u8 {
        return place.buffer[0..place.len];
    }
};

/// The list's text. The build refused every `db.execute` whose SQL it
/// could not read whole.
pub fn text(
    arena: std.mem.Allocator,
    annotations: []const scanner.Annotation,
    codes: []const scanner.CodeRecord,
    files: []const scanner.FileRecord,
    members: []const closure_reader.Member,
) ![]const u8 {
    var list = std.ArrayList(u8).init(arena);
    for (annotations) |ann| {
        if (ann.phase != .execute) continue;
        const adapter = scanner.find_adapter(ann.file) orelse unreachable;
        if (adapter.runtime != .sidecar) continue;
        const body = switch (ann.binding) {
            .function => |function| function.body,
            .none, .skipped, .refused => continue,
        };
        // From the project's directory, as the SDK names a file.
        const path = for (members) |member| {
            if (member.file == ann.file_index) break member.project_path;
        } else unreachable; // Every handler file is in the copy.
        // A name of two lines is no line of the list.
        if (std.mem.indexOfScalar(u8, path, '\n') != null) continue;

        const code = codes[ann.file_index].code;
        var places: std.StringArrayHashMapUnmanaged(Place) = .empty;
        var calls = sql_calls.CallIterator.init(code, body, adapter.comment_prefix);
        while (calls.next()) |call| {
            var buffer: [sql_calls.text_max]u8 = undefined;
            const literal = sql_calls.argument_sql(
                code,
                call.argument,
                adapter.comment_prefix,
                &buffer,
            ) catch unreachable; // `sql_not_literal`, `sql_too_long`.
            const entry = try places.getOrPut(arena, literal.text);
            if (!entry.found_existing) {
                entry.key_ptr.* = try arena.dupe(u8, literal.text);
                entry.value_ptr.* = .{};
            }
            const content = files[ann.file_index].content;
            entry.value_ptr.add(path, diagnostic.location(content, call.name.start));
        }
        for (places.keys(), places.values()) |sql, *place| {
            // The path alone is too long: no place is said.
            if (place.len == 0) continue;
            var said_buffer: [write_places.place_max]u8 = undefined;
            const said = if (place.more == 0) place.said() else std.fmt.bufPrint(
                &said_buffer,
                "{s} or {d} more",
                .{ place.said(), place.more },
            ) catch unreachable;
            try write_places.line_write(list.writer(), ann.operation, sql, said);
        }
    }
    return list.items;
}

test "write places: as many as there is room for, and how many more" {
    var place: Place = .{};
    place.add("src/a.ts", .{ .line = 3, .column = 5 });
    try std.testing.expectEqualStrings("src/a.ts:3:5", place.said());
    place.add("src/a.ts", .{ .line = 9, .column = 5 });
    try std.testing.expectEqualStrings("src/a.ts:3:5 or src/a.ts:9:5", place.said());
    try std.testing.expectEqual(0, place.more);
    for (0..100) |_| place.add("src/a.ts", .{ .line = 10, .column = 5 });
    try std.testing.expect(place.more > 0);
    try std.testing.expect(std.mem.endsWith(u8, place.said(), " or src/a.ts:10:5"));
    const more = place.more;
    // A shorter one that would fit is counted, not said out of its turn.
    place.add("a", .{ .line = 1, .column = 1 });
    try std.testing.expectEqual(more + 1, place.more);

    var long: Place = .{};
    long.add("a" ** write_places.place_max, .{ .line = 1, .column = 1 });
    try std.testing.expectEqual(0, long.len);
}
