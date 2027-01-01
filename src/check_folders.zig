//! Where a project's written tests are: `tests/`, and `tests/` in the
//! folder of each plugin. Asked by the program that plays them
//! (`check_play.zig`), by what says that there are none or that one is
//! left out (`check_none.zig`), and by the CLI before it installs what
//! page tests need (`check_pages_install.zig`), so that a test one of
//! them finds is a test for the others.

const std = @import("std");
const assert = std.debug.assert;

pub const tests_path = "tests";

const plugins_path = "plugins";

/// The most plugins whose tests are looked for. A project has a few, each
/// copied in by a person; past this the folder holds something else.
pub const plugins_max = 256;

/// The folders of tests, the project's own first and then the plugins' by
/// name: a folder's own order is another on another machine. A plugin
/// with no tests is in the list too, as a project with none is.
pub fn list(arena: std.mem.Allocator) ![]const []const u8 {
    return list_in(arena, std.fs.cwd());
}

fn list_in(arena: std.mem.Allocator, project: std.fs.Dir) ![]const []const u8 {
    var folders: std.ArrayListUnmanaged([]const u8) = .empty;
    try folders.append(arena, tests_path);
    var dir = project.openDir(plugins_path, .{ .iterate = true }) catch |err| switch (err) {
        // A project with no plugin.
        error.FileNotFound, error.NotDir => return folders.items,
        else => return err,
    };
    defer dir.close();

    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .directory) continue;
        if (folders.items.len > plugins_max) return error.PluginsTooMany;
        const folder = try std.fs.path.join(arena, &.{ plugins_path, entry.name, tests_path });
        try folders.append(arena, folder);
    }
    std.mem.sort([]const u8, folders.items[1..], {}, path_before);
    return folders.items;
}

pub fn path_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The files of one folder, and of no folder in it, whose names end in
/// `ending`, by path in the order of their names, appended to `paths`.
/// `error.FilesTooMany` past `count_max` in all.
pub fn files_add(
    arena: std.mem.Allocator,
    paths: *std.ArrayListUnmanaged([]const u8),
    folder: []const u8,
    ending: []const u8,
    count_max: u32,
) !void {
    return files_add_in(arena, std.fs.cwd(), paths, folder, ending, count_max);
}

fn files_add_in(
    arena: std.mem.Allocator,
    project: std.fs.Dir,
    paths: *std.ArrayListUnmanaged([]const u8),
    folder: []const u8,
    ending: []const u8,
    count_max: u32,
) !void {
    assert(ending[0] == '.');
    var dir = project.openDir(folder, .{ .iterate = true }) catch |err| switch (err) {
        // None is written there.
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close();

    const before = paths.items.len;
    var entries = dir.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind == .directory) continue;
        if (!std.mem.endsWith(u8, entry.name, ending)) continue;
        if (paths.items.len == count_max) return error.FilesTooMany;
        try paths.append(arena, try std.fs.path.join(arena, &.{ folder, entry.name }));
    }
    std.mem.sort([]const u8, paths.items[before..], {}, path_before);
}

/// The plugin whose test `path` is, or null for any other path.
pub fn plugin_of(path: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, parts.first(), plugins_path)) return null;
    const plugin = parts.next() orelse return null;
    if (!std.mem.eql(u8, parts.next() orelse return null, tests_path)) return null;
    return plugin;
}

/// Whether `path`, from plugins/, is a plugin's folder of tests, or in it.
pub fn in_tests(path: []const u8) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    assert(parts.first().len > 0);
    return std.mem.eql(u8, parts.next() orelse return false, tests_path);
}

/// What a test is called where its folder is not said: its file's name,
/// and a plugin's with the plugin's before it, `hello/card.test`. Two
/// plugins may each have a `card.test`, and the project one too.
pub fn name_short(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const base = std.fs.path.basename(path);
    const plugin = plugin_of(path) orelse return base;
    return std.fs.path.join(arena, &.{ plugin, base });
}

/// The folder of a test's run, which is one name: `card` for
/// `tests/card.test`, `hello.card` for a plugin's.
pub fn name_run(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const stem = std.fs.path.stem(path);
    const plugin = plugin_of(path) orelse return stem;
    return std.fmt.allocPrint(arena, "{s}.{s}", .{ plugin, stem });
}

const testing = std.testing;

test "check folders: the project's tests first, then each plugin's by name" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    // No folder at all: a project that has none yet.
    const none = try list_in(arena, tmp.dir);
    try testing.expectEqual(1, none.len);

    for ([_][]const u8{
        "tests/kept",
        "plugins/b/tests/deep",
        "plugins/a/tests",
        "plugins/c",
    }) |path| try tmp.dir.makePath(path);
    for ([_][]const u8{
        "tests/z.test",                "tests/kept/no.test", "plugins/b/tests/b.test",
        "plugins/b/tests/a.test",      "plugins/b/b.test",   "plugins/a/tests/z.test",
        "plugins/b/tests/deep/x.test", "plugins/stray.test", "plugins/a/tests/a.steps",
    }) |path| try tmp.dir.writeFile(.{ .sub_path = path, .data = "" });

    const folders = try list_in(arena, tmp.dir);
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    for (folders) |folder| {
        try files_add_in(arena, tmp.dir, &paths, folder, ".test", 4);
    }
    const expected = [_][]const u8{
        "tests/z.test",
        "plugins/a/tests/z.test",
        "plugins/b/tests/a.test",
        "plugins/b/tests/b.test",
    };
    try testing.expectEqual(expected.len, paths.items.len);
    for (expected, paths.items) |path, found| try testing.expectEqualStrings(path, found);
    try testing.expectError(
        error.FilesTooMany,
        files_add_in(arena, tmp.dir, &paths, "tests", ".test", 4),
    );
}

test "check folders: a plugin's test is named with its plugin" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_][3][]const u8{
        .{ "tests/card.test", "card.test", "card" },
        .{ "plugins/hello/tests/card.test", "hello/card.test", "hello.card" },
        .{ "elsewhere/card.test", "card.test", "card" },
        // No plugin's test: a file beside its folder of tests.
        .{ "plugins/hello/card.test", "card.test", "card" },
    }) |case| {
        const plugin_test = std.mem.startsWith(u8, case[0], "plugins/hello/tests/");
        if (std.mem.startsWith(u8, case[0], "plugins/")) {
            try testing.expectEqual(plugin_test, in_tests(case[0]["plugins/".len..]));
        }
        try testing.expectEqualStrings(case[1], try name_short(arena, case[0]));
        try testing.expectEqualStrings(case[2], try name_run(arena, case[0]));
    }
}
