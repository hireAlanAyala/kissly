//! Project tests: what a project holds for whoever builds it, an agent
//! among them. `AGENTS.md`, which `kissly new` writes once and which is
//! the project's from then on, and the guide of the version it is built
//! with, `framework/guide/`, which every build brings up to date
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

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // A new project holds both, before anything is built.
    const template = "templates/ts/AGENTS.md";
    const agents = try std.fs.cwd().readFileAlloc(arena, template, page_size_max);
    try expect_file(arena, dir, agents_path, agents);
    try guide_expect(arena, dir);

    // Neither git nor the container's image takes the guide: each file
    // names it, or the folder it is in, on a line of its own.
    try expect_line(arena, dir, ".gitignore", "/framework/");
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

test "scaffolded project: its level is not chosen, and its AGENTS.md's pages are there" {
    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    // Only what `new` writes and says: nothing is installed or built.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(arena, ".");
    const project = try shell.fmt("{s}/app", .{tmp_path});
    const said = try shell.exec_stdout("{cli} new --ts {project}", .{
        .cli = project_tests.cli_exe,
        .project = project,
    });
    // The person is told, before an agent asks.
    const line = "\n  How careful your agent should be is not chosen yet. It will ask you.\n";
    try std.testing.expect(std.mem.indexOf(u8, said, line) != null);

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    // No level is written for the person: an agent that finds this asks.
    try expect_line(arena, dir, agents_path, "Level: not chosen");

    // Every page it sends an agent to, the one with the question among
    // them. A file in capitals is one the agent writes (`RULES.md`).
    const agents = try dir.readFileAlloc(arena, agents_path, page_size_max);
    var question = false;
    var pages: u32 = 0;
    var spans = std.mem.splitScalar(u8, agents, '`');
    while (spans.next()) |span| {
        if (!std.mem.endsWith(u8, span, ".md")) continue;
        const name = if (std.mem.startsWith(u8, span, guide_dir ++ "/"))
            span[guide_dir.len + 1 ..]
        else
            span;
        if (std.ascii.isUpper(name[0])) continue;
        errdefer std.debug.print("\nAGENTS.md names {s}, no page of the project's\n", .{name});
        try dir.access(try std.fs.path.join(arena, &.{ guide_dir, name }), .{});
        if (std.mem.eql(u8, name, "level-choosing.md")) question = true;
        pages += 1;
    }
    try std.testing.expect(question);
    try std.testing.expect(pages > 1);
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
