//! Project tests: what a project holds for whoever builds it, an agent
//! among them. `AGENTS.md`, which `tiger-web new` writes once and which is
//! the project's from then on, and the guide of the version it is built
//! with, `tigerweb/guide/`, which every build brings up to date
//! (`project_guide.zig`).

const std = @import("std");
const assert = std.debug.assert;
const project_tests = @import("project_tests.zig");
const project_guide = @import("project_guide.zig");
const Shell = @import("shell.zig");

const guide_dir = project_guide.guide_dir;
const agents_path = "AGENTS.md";
const page_size_max = 1024 * 1024;

test "scaffolded project: the guide is its version's, and AGENTS.md is the developer's" {
    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // A new project holds both, before anything is built.
    const template = "templates/ts/AGENTS.md";
    const agents = try std.fs.cwd().readFileAlloc(arena, template, page_size_max);
    try expect_file(arena, dir, agents_path, agents);
    try guide_expect(arena, dir);

    // Neither git nor the container's image takes the guide: each file
    // names it, or the folder it is in, on a line of its own.
    try expect_line(arena, dir, ".gitignore", "tigerweb/");
    try expect_line(arena, dir, ".dockerignore", guide_dir);

    // The project as an older version left it: a page that says
    // something else, one that is not there, and one that is no longer.
    const own = "# How we work here\n";
    try dir.writeFile(.{ .sub_path = agents_path, .data = own });
    try dir.writeFile(.{ .sub_path = guide_dir ++ "/workers.md", .data = "# Workers, before\n" });
    try dir.writeFile(.{ .sub_path = guide_dir ++ "/removed.md", .data = "# Removed\n" });
    try dir.deleteFile(guide_dir ++ "/cron.md");
    try build(shell, project);
    try guide_expect(arena, dir);
    try expect_file(arena, dir, agents_path, own);

    // One from before there was either.
    try dir.deleteTree(guide_dir);
    try dir.deleteFile(agents_path);
    try build(shell, project);
    try guide_expect(arena, dir);
    try std.testing.expectError(error.FileNotFound, dir.access(agents_path, .{}));

    // A build that finds the pages as they are writes none.
    const before = try dir.statFile(guide_dir);
    try build(shell, project);
    try std.testing.expectEqual(before.mtime, (try dir.statFile(guide_dir)).mtime);
}

fn build(shell: *Shell, project: []const u8) !void {
    try shell.pushd(project);
    defer shell.popd();

    try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
}

/// The project's guide is `docs/guide/`: every page, and no other file.
fn guide_expect(arena: std.mem.Allocator, project: std.fs.Dir) !void {
    var source = try std.fs.cwd().openDir("docs/guide", .{ .iterate = true });
    defer source.close();

    var pages: u32 = 0;
    var entries = source.iterate();
    while (try entries.next()) |entry| : (pages += 1) {
        const text = try source.readFileAlloc(arena, entry.name, page_size_max);
        const path = try std.fs.path.join(arena, &.{ guide_dir, entry.name });
        try expect_file(arena, project, path, text);
    }
    assert(pages > 0);

    var guide = try project.openDir(guide_dir, .{ .iterate = true });
    defer guide.close();

    var found: u32 = 0;
    entries = guide.iterate();
    while (try entries.next()) |_| found += 1;
    try std.testing.expectEqual(pages, found);
}

fn expect_file(
    arena: std.mem.Allocator,
    dir: std.fs.Dir,
    path: []const u8,
    text: []const u8,
) !void {
    errdefer std.debug.print("\n{s} is not as it should be\n", .{path});
    try std.testing.expectEqualStrings(text, try dir.readFileAlloc(arena, path, page_size_max));
}

fn expect_line(
    arena: std.mem.Allocator,
    dir: std.fs.Dir,
    path: []const u8,
    line: []const u8,
) !void {
    const text = try dir.readFileAlloc(arena, path, page_size_max);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |found| if (std.mem.eql(u8, found, line)) return;
    std.debug.print("\n{s} has no line {s}\n", .{ path, line });
    return error.LineMissing;
}
