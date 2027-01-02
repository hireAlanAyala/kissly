//! Folders, for `compile_compare.zig`: one copied with the times of its
//! files, and two compared, entry by entry and byte by byte. Nothing is
//! left out and nothing is made alike first: what two builds leave is
//! the same or is said to differ.

const std = @import("std");
const assert = std.debug.assert;

/// The most entries of a built project. The largest sample has about
/// 5,000 (a thousand migrations, a thousand files of `assets/`, and the
/// copies a build makes of both); past this a build writes without end,
/// and the run fails.
pub const entries_max = 64 * 1024;

/// The most bytes of one file. The largest a build writes is some MB (the
/// tables of a thousand actions); past this the run fails.
pub const file_size_max = 64 * 1024 * 1024;

/// The most bytes of a line shown: a screen's width, more than once.
/// The files are kept, for who needs the rest.
const shown_max = 160;

pub const Entry = struct {
    path: []const u8,
    kind: std.fs.File.Kind,

    fn less_than(_: void, a: Entry, b: Entry) bool {
        return std.mem.lessThan(u8, a.path, b.path);
    }
};

/// Every entry of the folder at any depth, sorted by path: folders and
/// links too, so that an empty folder left behind is seen.
pub fn entries_read(arena: std.mem.Allocator, folder: std.fs.Dir) ![]const Entry {
    var entries = std.ArrayList(Entry).init(arena);
    var walker = try folder.walk(arena);
    defer walker.deinit();

    while (try walker.next()) |entry| {
        if (entries.items.len == entries_max) return error.EntriesTooMany;
        try entries.append(.{ .path = try arena.dupe(u8, entry.path), .kind = entry.kind });
    }
    std.mem.sort(Entry, entries.items, {}, Entry.less_than);
    return entries.items;
}

/// Copy a folder into another that is there, but for the entries of its
/// top that `left_out` names. A file keeps its time: whether npm
/// installs is decided by the times of two files (`install_needed` in
/// project_tools.zig), and a copy must be built as what it is a copy of.
pub fn copy(
    arena: std.mem.Allocator,
    from: std.fs.Dir,
    to: std.fs.Dir,
    left_out: []const []const u8,
) !void {
    for (try entries_read(arena, from)) |entry| {
        const top = entry.path[0 .. std.mem.indexOfScalar(u8, entry.path, '/') orelse
            entry.path.len];
        const left = for (left_out) |name| {
            if (std.mem.eql(u8, top, name)) break true;
        } else false;
        if (left) continue;
        switch (entry.kind) {
            .directory => try to.makePath(entry.path),
            .file => {
                try from.copyFile(entry.path, to, entry.path, .{});
                const stat = try from.statFile(entry.path);
                const file = try to.openFile(entry.path, .{ .mode = .read_write });
                defer file.close();

                try file.updateTimes(stat.atime, stat.mtime);
            },
            .sym_link => {
                var buffer: [std.fs.max_path_bytes]u8 = undefined;
                try to.symLink(try from.readLink(entry.path, &buffer), entry.path, .{});
            },
            else => return error.EntryOfOtherKind,
        }
    }
}

/// One way in which two folders, or two texts, are not the same.
pub const Difference = struct {
    path: []const u8,
    what: What,

    const What = union(enum) {
        only_a: std.fs.File.Kind,
        only_b: std.fs.File.Kind,
        /// A file in one and a folder or a link in the other.
        kind: struct { a: std.fs.File.Kind, b: std.fs.File.Kind },
        /// Whether it may be read, written or run.
        mode: struct { a: std.fs.File.Mode, b: std.fs.File.Mode },
        /// Where a link leads.
        link: struct { a: []const u8, b: []const u8 },
        text: Text,
    };

    /// The first place where two texts differ: its line from 1, and the
    /// byte in that line, from 1.
    pub const Text = struct {
        line: u32,
        byte: u32,
        a: []const u8,
        b: []const u8,
    };

    pub fn print(difference: *const Difference, writer: anytype) !void {
        const path = difference.path;
        switch (difference.what) {
            .only_a => |kind| try only_print(writer, "A", path, kind),
            .only_b => |kind| try only_print(writer, "B", path, kind),
            .kind => |kinds| try writer.print("  {s}: a {s} in A, a {s} in B\n", .{
                path, @tagName(kinds.a), @tagName(kinds.b),
            }),
            .mode => |modes| try writer.print("  {s}: mode {o} in A, {o} in B\n", .{
                path, modes.a, modes.b,
            }),
            .link => |links| try writer.print("  {s}: a link to {s} in A, to {s} in B\n", .{
                path, links.a, links.b,
            }),
            .text => |text| {
                try writer.print("  {s}: line {d} differs from byte {d}\n", .{
                    path, text.line, text.byte,
                });
                try shown_print(writer, "A", text.a, text.byte);
                try shown_print(writer, "B", text.b, text.byte);
            },
        }
    }

    fn only_print(
        writer: anytype,
        name: []const u8,
        path: []const u8,
        kind: std.fs.File.Kind,
    ) !void {
        try writer.print("  only in {s}: {s}{s}\n", .{
            name, path, if (kind == .directory) "/" else "",
        });
    }

    /// A line, from a little before where it differs when it is long.
    fn shown_print(writer: anytype, name: []const u8, line: []const u8, byte: u32) !void {
        assert(byte >= 1);
        const before = shown_max / 4;
        const from = if (line.len <= shown_max) 0 else @min(byte -| before, line.len);
        const shown = line[from..@min(line.len, from + shown_max)];
        try writer.print("    {s}: {s}{}{s}\n", .{
            name,
            if (from > 0) "..." else "",
            std.zig.fmtEscapes(shown),
            if (from + shown.len < line.len) "..." else "",
        });
    }
};

/// Where two texts first differ, or null when they are the same bytes.
pub fn text_difference(a: []const u8, b: []const u8) ?Difference.Text {
    if (std.mem.eql(u8, a, b)) return null;
    const at = std.mem.indexOfDiff(u8, a, b).?;
    const line_start = if (std.mem.lastIndexOfScalar(u8, a[0..at], '\n')) |end| end + 1 else 0;
    return .{
        .line = @intCast(std.mem.count(u8, a[0..at], "\n") + 1),
        .byte = @intCast(at - line_start + 1),
        .a = line_of(a, line_start),
        .b = line_of(b, line_start),
    };
}

fn line_of(text: []const u8, start: usize) []const u8 {
    assert(start <= text.len);
    const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
    return text[start..end];
}

/// Every difference of two folders, in the order of their paths. Empty:
/// they are the same.
pub fn compare(arena: std.mem.Allocator, a: std.fs.Dir, b: std.fs.Dir) ![]const Difference {
    const entries_a = try entries_read(arena, a);
    const entries_b = try entries_read(arena, b);
    var differences = std.ArrayList(Difference).init(arena);
    var index_a: usize = 0;
    var index_b: usize = 0;
    while (index_a < entries_a.len or index_b < entries_b.len) {
        const order: std.math.Order = if (index_a == entries_a.len)
            .gt
        else if (index_b == entries_b.len)
            .lt
        else
            std.mem.order(u8, entries_a[index_a].path, entries_b[index_b].path);
        switch (order) {
            .lt => {
                const entry = entries_a[index_a];
                try differences.append(.{ .path = entry.path, .what = .{ .only_a = entry.kind } });
                index_a += 1;
            },
            .gt => {
                const entry = entries_b[index_b];
                try differences.append(.{ .path = entry.path, .what = .{ .only_b = entry.kind } });
                index_b += 1;
            },
            .eq => {
                if (try entry_compare(arena, a, entries_a[index_a], b, entries_b[index_b])) |what| {
                    try differences.append(.{ .path = entries_a[index_a].path, .what = what });
                }
                index_a += 1;
                index_b += 1;
            },
        }
    }
    return differences.items;
}

fn entry_compare(
    arena: std.mem.Allocator,
    a: std.fs.Dir,
    entry_a: Entry,
    b: std.fs.Dir,
    entry_b: Entry,
) !?Difference.What {
    assert(std.mem.eql(u8, entry_a.path, entry_b.path));
    const path = entry_a.path;
    if (entry_a.kind != entry_b.kind) return .{ .kind = .{ .a = entry_a.kind, .b = entry_b.kind } };
    switch (entry_a.kind) {
        .directory => return null,
        .sym_link => {
            var buffer_a: [std.fs.max_path_bytes]u8 = undefined;
            var buffer_b: [std.fs.max_path_bytes]u8 = undefined;
            const link_a = try a.readLink(path, &buffer_a);
            const link_b = try b.readLink(path, &buffer_b);
            if (std.mem.eql(u8, link_a, link_b)) return null;
            return .{ .link = .{
                .a = try arena.dupe(u8, link_a),
                .b = try arena.dupe(u8, link_b),
            } };
        },
        .file => {},
        else => return error.EntryOfOtherKind,
    }
    const mode_a = (try a.statFile(path)).mode;
    const mode_b = (try b.statFile(path)).mode;
    if (mode_a != mode_b) return .{ .mode = .{ .a = mode_a, .b = mode_b } };
    // Freed at once when they are the same: a run reads some GB.
    const gpa = std.heap.page_allocator;
    const text_a = try a.readFileAlloc(gpa, path, file_size_max);
    defer gpa.free(text_a);

    const text_b = try b.readFileAlloc(gpa, path, file_size_max);
    defer gpa.free(text_b);

    var text = text_difference(text_a, text_b) orelse return null;
    text.a = try arena.dupe(u8, text.a);
    text.b = try arena.dupe(u8, text.b);
    return .{ .text = text };
}

test "compile compare: the first place two texts differ" {
    const expect_equal = std.testing.expectEqual;
    try expect_equal(null, text_difference("", ""));
    try expect_equal(null, text_difference("one\ntwo\n", "one\ntwo\n"));
    {
        const text = text_difference("one\ntwo\n", "one\ntwa\n").?;
        try expect_equal(2, text.line);
        try expect_equal(3, text.byte);
        try std.testing.expectEqualStrings("two", text.a);
        try std.testing.expectEqualStrings("twa", text.b);
    }
    {
        // One is the other's beginning: it differs where the shorter ends.
        const text = text_difference("one\n", "one\ntwo").?;
        try expect_equal(2, text.line);
        try expect_equal(1, text.byte);
        try std.testing.expectEqualStrings("", text.a);
        try std.testing.expectEqualStrings("two", text.b);
    }
}

test "compile compare: each way two folders can differ is seen, and no other" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var a = try tmp.dir.makeOpenPath("a", .{ .iterate = true });
    defer a.close();

    try a.makePath("run/empty");
    try a.writeFile(.{ .sub_path = "run/item.js", .data = "1\n2\n" });
    try a.symLink("item.js", "run/link", .{});
    var b = try tmp.dir.makeOpenPath("b", .{ .iterate = true });
    defer b.close();

    try copy(arena, a, b, &.{});
    try std.testing.expectEqual(0, (try compare(arena, a, b)).len);
    const time_a = (try a.statFile("run/item.js")).mtime;
    try std.testing.expectEqual(time_a, (try b.statFile("run/item.js")).mtime);

    try b.writeFile(.{ .sub_path = "run/item.js", .data = "1\n3\n" });
    try b.deleteDir("run/empty");
    try b.deleteFile("run/link");
    try b.symLink("other.js", "run/link", .{});
    try b.writeFile(.{ .sub_path = "more", .data = "" });
    const differences = try compare(arena, a, b);
    try std.testing.expectEqual(4, differences.len);
    try std.testing.expect(differences[0].what == .only_b);
    try std.testing.expectEqualStrings("more", differences[0].path);
    try std.testing.expect(differences[1].what == .only_a);
    try std.testing.expectEqualStrings("run/empty", differences[1].path);
    try std.testing.expectEqual(2, differences[2].what.text.line);
    try std.testing.expectEqualStrings("other.js", differences[3].what.link.b);
}
