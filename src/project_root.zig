//! Where a project is: the nearest folder, from the working directory
//! up, that holds a `.framework` file. Every command of a project works
//! from there (`cli.zig`, and the project's server, `main.zig`), so one
//! typed in `src/` is the one typed at the root, and every path a
//! command is given counts from the root.

const std = @import("std");
const assert = std.debug.assert;

pub const settings_name = ".framework";

/// The most folders looked in: a path of the system's longest, of names
/// of one letter, has fewer.
const folders_max = std.fs.max_path_bytes / 2;

/// The project's folder, for the working directory `from`; null when
/// neither it nor a folder above it holds the file.
pub fn find(from: []const u8) ?[]const u8 {
    assert(std.fs.path.isAbsolute(from));
    var folder: []const u8 = from;
    for (0..folders_max) |_| {
        if (holds_settings(folder)) return folder;
        folder = std.fs.path.dirname(folder) orelse return null;
    }
    return null;
}

/// Go to the project's folder. False when there is none: the working
/// directory is as it was.
pub fn enter() bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const from = std.posix.getcwd(&buffer) catch return false;
    const root = find(from) orelse return false;
    if (root.len == from.len) return true;
    std.posix.chdir(root) catch return false;
    return true;
}

fn holds_settings(folder: []const u8) bool {
    var dir = std.fs.openDirAbsolute(folder, .{}) catch return false;
    defer dir.close();

    const stat = dir.statFile(settings_name) catch return false;
    return stat.kind == .file;
}

test "project root: the nearest folder upward that holds the file" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("outer/inner/src/deep");
    const deep = try tmp.dir.realpathAlloc(arena, "outer/inner/src/deep");
    const inner = try tmp.dir.realpathAlloc(arena, "outer/inner");
    const outer = try tmp.dir.realpathAlloc(arena, "outer");
    try std.testing.expectEqual(null, find(deep));

    try tmp.dir.writeFile(.{ .sub_path = "outer/.framework", .data = "" });
    try std.testing.expectEqualStrings(outer, find(deep).?);
    // The nearest, not the outermost.
    try tmp.dir.writeFile(.{ .sub_path = "outer/inner/.framework", .data = "" });
    try std.testing.expectEqualStrings(inner, find(deep).?);
    try std.testing.expectEqualStrings(inner, find(inner).?);
    // A folder of that name is not the file.
    try tmp.dir.makePath("outer/inner/src/.framework");
    try std.testing.expectEqualStrings(inner, find(deep).?);
}
