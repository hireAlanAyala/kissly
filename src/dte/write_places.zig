//! Where each write of a sidecar's handles is written: which
//! `db.execute` a save that failed came from.
//!
//! The server knows a write by its action and its SQL, and the build read
//! each SQL text in the developer's file (`annotation_sql.zig`), byte for
//! byte as the SDK sends it: one that is not written out whole, in the
//! handle itself, is refused (`sql_not_literal`, `db_not_called`). So the
//! build leaves a list, a line for each text of each action, and the
//! server looks in it after a write has failed. It is not read, and
//! nothing is sent or counted for it, when a request succeeds.
//!
//! It lies in the copy of the handlers that runs (`framework/run/`), and
//! so changes places with it in one step (`annotation_client.swap`): the
//! list is of the code that answers. Not in the project file: that is
//! compiled into the server, and a line added to a handler would compile
//! the server again, where today only the handlers' process is replaced.
//!
//! A line is `<action> <checksum of the SQL> <place>`, the place
//! `src/pay.ts:31:3`. The same SQL twice in one handle is two places, and
//! which of them ran is not known: both are said, `src/pay.ts:31:3 or
//! src/pay.ts:40:3`. In two actions it is two lines, each told by its
//! action.
//!
//! What is not found has no place: no list, a line that is none, an
//! action or a text that is not in it. No place is better than a wrong one.

const std = @import("std");
const stdx = @import("stdx");
const assert = std.debug.assert;
const checksum = @import("checksum.zig").checksum;
const protocol = @import("protocol.zig");

/// Its name in the copy of the handlers.
pub const file_name = "write_places.txt";

/// The most bytes of a place: what a failure's may have.
pub const place_max = protocol.failure_place_max;

/// The most bytes of a line: the action, the checksum's digits, the place
/// and what is between them.
const line_max = protocol.operation_name_max + 1 + 32 + 1 + place_max + 1;

/// The most bytes read of a list: what one failure costs the server is
/// bounded. A line of an ordinary project has about 80 bytes: this is
/// 50,000 writes.
const size_max = 4 * 1024 * 1024;

/// One line of the list.
pub fn line_write(writer: anytype, action: []const u8, sql: []const u8, place: []const u8) !void {
    assert(action.len > 0);
    assert(action.len <= protocol.operation_name_max);
    assert(sql.len > 0);
    assert(place.len > 0);
    assert(place.len <= place_max);
    // Run by the build alone.
    for (action) |byte| assert(byte != ' ' and byte != '\n');
    for (place) |byte| assert(byte != '\n');
    try writer.print("{s} {x:0>32} {s}\n", .{ action, checksum(sql), place });
}

/// Where the handle of `action` writes `sql`, from the list at `path`:
/// null when it is not there.
pub fn find(
    path: []const u8,
    action: []const u8,
    sql: []const u8,
    buffer: *[place_max]u8,
) ?[]const u8 {
    assert(path.len > 0);
    assert(action.len > 0);
    assert(sql.len > 0);
    const file = std.fs.cwd().openFile(path, .{}) catch return null;
    defer file.close();

    var limited = std.io.limitedReader(file.reader(), size_max);
    var buffered = std.io.bufferedReader(limited.reader());
    const reader = buffered.reader();

    var digits: [32]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{x:0>32}", .{checksum(sql)}) catch unreachable;
    var line_buffer: [line_max]u8 = undefined;
    // Each turn reads a line, or ends it: `size_max` bounds them.
    while (reader.readUntilDelimiter(&line_buffer, '\n')) |line| {
        var parts = std.mem.splitScalar(u8, line, ' ');
        if (!std.mem.eql(u8, parts.first(), action)) continue;
        if (!std.mem.eql(u8, parts.next() orelse return null, &digits)) continue;
        const place = parts.rest();
        if (place.len == 0 or place.len > place_max) return null;
        stdx.copy_disjoint(.exact, u8, buffer[0..place.len], place);
        return buffer[0..place.len];
    } else |_| return null;
}

const testing = std.testing;

test "write places: a write is found by its action and its SQL, and nothing else is" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const longest = "s" ** (place_max - ":1:1".len) ++ ":1:1";
    {
        const file = try tmp.dir.createFile(file_name, .{});
        defer file.close();

        const writer = file.writer();
        try line_write(writer, "pay", "INSERT INTO a VALUES (?1)", "src/a.ts:3:5");
        try line_write(writer, "refund", "INSERT INTO a VALUES (?1)", "src/my file.ts:9:5");
        try line_write(writer, "refund", "DELETE FROM b", "src/b.ts:1:2 or src/b.ts:4:2");
        try line_write(writer, "a" ** protocol.operation_name_max, "DELETE FROM c", longest);
    }
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try tmp.dir.realpath(file_name, &path_buffer);

    const Case = struct { action: []const u8, sql: []const u8, place: ?[]const u8 };
    for ([_]Case{
        .{ .action = "pay", .sql = "INSERT INTO a VALUES (?1)", .place = "src/a.ts:3:5" },
        .{ .action = "refund", .sql = "INSERT INTO a VALUES (?1)", .place = "src/my file.ts:9:5" },
        .{ .action = "refund", .sql = "DELETE FROM b", .place = "src/b.ts:1:2 or src/b.ts:4:2" },
        .{ .action = "a" ** protocol.operation_name_max, .sql = "DELETE FROM c", .place = longest },
        // Another action's, a part of a name, a byte more.
        .{ .action = "pay", .sql = "DELETE FROM b", .place = null },
        .{ .action = "pa", .sql = "INSERT INTO a VALUES (?1)", .place = null },
        .{ .action = "pay", .sql = "INSERT INTO a VALUES (?1) ", .place = null },
    }) |case| {
        var buffer: [place_max]u8 = undefined;
        const found = find(path, case.action, case.sql, &buffer);
        if (case.place) |place| {
            try testing.expectEqualStrings(place, found.?);
        } else try testing.expectEqual(null, found);
    }
}

test "write places: a list that is not one gives no place" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const directory = try tmp.dir.realpath(".", &path_buffer);
    var buffer: [place_max]u8 = undefined;
    // None, and a folder in its place.
    try testing.expectEqual(null, find("write_places/none", "pay", "DELETE FROM a", &buffer));
    try testing.expectEqual(null, find(directory, "pay", "DELETE FROM a", &buffer));

    const digits = comptime "0" ** 32;
    for ([_][]const u8{
        "",
        "\n",
        "pay\n",
        "pay " ++ digits,
        "pay " ++ digits ++ "\n",
        "x" ** (line_max + 1) ++ "\n",
        "\x00\xff\n \n",
    }) |text| {
        try tmp.dir.writeFile(.{ .sub_path = file_name, .data = text });
        const path = try std.fs.path.join(testing.allocator, &.{ directory, file_name });
        defer testing.allocator.free(path);

        try testing.expectEqual(null, find(path, "pay", "DELETE FROM a", &buffer));
    }
}
