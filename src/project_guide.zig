//! The guide in a project, `framework/guide/`: the pages of `docs/guide/`
//! as they were when this `kissly` was built, so that what a person or
//! an agent reads is what the version they run does.
//!
//! The CLI carries the pages (`cli.zig`, `guide_pages`), and `new` and
//! every build write them. The folder is generated, as all of `framework/`
//! is, and a page in it is this program's: one that differs is written
//! again, and a Markdown file that is no page of this version, which an
//! older one wrote, is deleted. Nothing outside the folder is touched, and
//! nothing is written when the pages are the ones there.

const std = @import("std");
const assert = std.debug.assert;

pub const guide_dir = "framework/guide";
pub const page_extension = ".md";

pub const Page = struct { name: []const u8, text: []const u8 };

/// Have the pages, and no other, in the project's guide.
pub fn write(project: std.fs.Dir, pages: []const Page) !void {
    assert(pages.len > 0);

    try project.makePath(guide_dir);
    // A link to a folder is not followed: what is behind it, such as the
    // framework's own `docs/guide`, is not generated.
    var guide = try project.openDir(guide_dir, .{ .iterate = true, .no_follow = true });
    defer guide.close();

    for (pages) |*page| {
        assert(std.mem.endsWith(u8, page.name, page_extension));
        assert(std.mem.indexOfScalar(u8, page.name, '/') == null);
        assert(page.text.len > 0);
        if (page_current(guide, page)) continue;
        // Renamed into place: whoever reads the page has a whole one.
        var atomic = try guide.atomicFile(page.name, .{});
        defer atomic.deinit();

        try atomic.file.writeAll(page.text);
        try atomic.finish();
    }

    var entries = guide.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, page_extension)) continue;
        if (!page_named(pages, entry.name)) try guide.deleteFile(entry.name);
    }
}

/// Whether the file there is the page. One that cannot be read is not:
/// writing it says why.
fn page_current(guide: std.fs.Dir, page: *const Page) bool {
    const file = guide.openFile(page.name, .{}) catch return false;
    defer file.close();

    const stat = file.stat() catch return false;
    if (stat.size != page.text.len) return false;
    var buffer: [16 * 1024]u8 = undefined;
    var compared: usize = 0;
    while (compared < page.text.len) {
        const size = file.read(&buffer) catch return false;
        if (size == 0 or size > page.text.len - compared) return false;
        if (!std.mem.eql(u8, buffer[0..size], page.text[compared..][0..size])) return false;
        compared += size;
    }
    assert(compared == page.text.len);
    return true;
}

fn page_named(pages: []const Page, name: []const u8) bool {
    for (pages) |*page| if (std.mem.eql(u8, page.name, name)) return true;
    return false;
}

fn expect_file(dir: std.fs.Dir, path: []const u8, text: []const u8) !void {
    const found = try dir.readFileAlloc(std.testing.allocator, path, 64 * 1024);
    defer std.testing.allocator.free(found);

    try std.testing.expectEqualStrings(text, found);
}

test "project guide: the pages of this version, and no page of an older one" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const long = "a line of a page\n" ** 2000;
    const old = [_]Page{
        .{ .name = "kept.md", .text = "kept\n" },
        .{ .name = "gone.md", .text = "gone\n" },
        .{ .name = "long.md", .text = long },
    };
    try write(tmp.dir, &old);
    for (old) |page| {
        const path = try std.fs.path.join(std.testing.allocator, &.{ guide_dir, page.name });
        defer std.testing.allocator.free(path);

        try expect_file(tmp.dir, path, page.text);
    }

    // What is not a page of the folder is nobody's to delete.
    const others = [_][]const u8{
        "gone.md",                "framework/gone.md", guide_dir ++ "/notes.txt",
        guide_dir ++ "/my/of.md",
    };
    try tmp.dir.makePath(guide_dir ++ "/my");
    for (others) |path| try tmp.dir.writeFile(.{ .sub_path = path, .data = "mine\n" });

    // The same size with another end, and a page that is new.
    const new = [_]Page{
        .{ .name = "kept.md", .text = "kept\n" },
        .{ .name = "long.md", .text = long[0 .. long.len - 2] ++ ".\n" },
        .{ .name = "new.md", .text = "new\n" },
    };
    try write(tmp.dir, &new);
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(guide_dir ++ "/gone.md", .{}));
    try expect_file(tmp.dir, guide_dir ++ "/long.md", new[1].text);
    try expect_file(tmp.dir, guide_dir ++ "/new.md", "new\n");
    for (others) |path| try expect_file(tmp.dir, path, "mine\n");
}

test "project guide: nothing is written when nothing changed" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const pages = [_]Page{
        .{ .name = "a.md", .text = "a\n" },
        .{ .name = "b.md", .text = "b\n" },
    };
    try write(tmp.dir, &pages);
    const folder = try tmp.dir.statFile(guide_dir);
    const before = try tmp.dir.statFile(guide_dir ++ "/a.md");
    try write(tmp.dir, &pages);
    // A page written again is another file, and a file made in the folder
    // changes the folder.
    const after = try tmp.dir.statFile(guide_dir ++ "/a.md");
    try std.testing.expectEqual(before.inode, after.inode);
    try std.testing.expectEqual(folder.mtime, (try tmp.dir.statFile(guide_dir)).mtime);
}

test "project guide: a link in the folder's place is not followed" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("framework");
    try tmp.dir.makeDir("elsewhere");
    try tmp.dir.writeFile(.{ .sub_path = "elsewhere/mine.md", .data = "mine\n" });
    try tmp.dir.symLink("../elsewhere", guide_dir, .{ .is_directory = true });
    const pages = [_]Page{.{ .name = "a.md", .text = "a\n" }};
    try std.testing.expectError(error.NotDir, write(tmp.dir, &pages));
    try expect_file(tmp.dir, "elsewhere/mine.md", "mine\n");
}
