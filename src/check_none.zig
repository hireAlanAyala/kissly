//! What `kissly check` says of a project with no tests, and of files
//! that look like tests and are not played. Said by the program that plays
//! the tests; and when there is none at all, by the CLI (`cli.zig`), which
//! would else compile that program first, 47 s on a small machine, to say
//! that there is nothing for it to do. The tests of functions are run
//! all the same, by either (`check_units.zig`, `run_say`).

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const check_folders = @import("check_folders.zig");
const command_error = @import("command_error.zig");

pub fn none_write(writer: anytype) !void {
    try command_error.write(writer, .tests_missing, "nothing was played: the project has no " ++
        ".test file\n" ++
        "  = help: write tests/home.test, three lines: `test: the home page opens`, `ann GET " ++
        "/`, `    -> <the action's name> ok`\n", .{});
}

/// Whether the project and its plugins have no test. False when that
/// cannot be read: the program that plays them says why.
pub fn none(arena: std.mem.Allocator) bool {
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    const folders = check_folders.list(arena) catch return false;
    for (folders) |folder| {
        // One is enough to know.
        check_folders.files_add(arena, &paths, folder, ".test", 1) catch return false;
        if (paths.items.len > 0) return false;
    }
    return true;
}

/// The most files that are named as left out, and the most entries of
/// a folder of tests that are looked at for them.
const left_out_said_max = 5;
const left_out_entries_max = 10_000;

/// The most that is read of a file to see whether it is a test.
const left_out_read_max = 4096;

/// What is under tests/, or under a plugin's, and looks like a test, and is not played: said on
/// standard error, as a person who wrote one thinks that it is. Returns
/// how many are tests in all but their misspelt ending (`book.tset`),
/// each said as an error: the caller counts them as refused, or a run
/// that passed would stand for a test that nothing played.
///
/// Any other name may be meant, a test put aside, so it is a note.
pub fn left_out_say(arena: std.mem.Allocator, stderr: anytype) !u32 {
    var misspelt: u32 = 0;
    for (check_folders.list(arena) catch return 0) |folder| {
        var dir = std.fs.cwd().openDir(folder, .{ .iterate = true }) catch continue;
        defer dir.close();

        misspelt += try left_out_of(arena, folder, dir, stderr);
    }
    return misspelt;
}

/// As `left_out_say`, of one folder of tests, `dir`, whose path is `folder`.
fn left_out_of(
    arena: std.mem.Allocator,
    folder: []const u8,
    dir: std.fs.Dir,
    stderr: anytype,
) !u32 {
    var walker = try dir.walk(arena);
    defer walker.deinit();

    var misspelt: std.ArrayListUnmanaged([]const u8) = .empty;
    var renamed: std.ArrayListUnmanaged([]const u8) = .empty;
    var functions: std.ArrayListUnmanaged([]const u8) = .empty;
    var elsewhere: std.ArrayListUnmanaged([]const u8) = .empty;
    for (0..left_out_entries_max) |_| {
        // Of what cannot be read on, what was found so far is said.
        const entry = (walker.next() catch break) orelse break;
        if (entry.kind == .directory) continue;
        const path = try std.fs.path.join(arena, &.{ folder, entry.path });
        const in_folder = std.mem.indexOfScalar(u8, entry.path, '/') != null;
        if (std.mem.endsWith(u8, entry.basename, ".test")) {
            if (in_folder) try elsewhere.append(arena, path);
            continue;
        }
        switch (begins_as_test(entry.dir, entry.basename)) {
            .no => if (std.mem.indexOf(u8, entry.basename, ".test.") != null) {
                try functions.append(arena, path);
            },
            .name, .name_and_step => |begins| {
                if (copy_of_test(entry.dir, entry.basename)) continue;
                if (!in_folder and ending_misspelt(entry.basename)) {
                    try misspelt.append(arena, path);
                } else if (begins == .name_and_step) {
                    try renamed.append(arena, path);
                }
            },
        }
    }
    try misspelt_write(stderr, misspelt.items);
    try left_out_write(stderr, renamed.items, "it begins as a test, `test: ...`; `check` plays " ++
        "the files of tests/ whose names end in .test");
    try left_out_write(stderr, functions.items, "`check` plays files that end in .test; a test " ++
        "of a function goes beside it under src/, where the command `unit_tests` of " ++
        ".framework finds it");
    try left_out_write(stderr, elsewhere.items, "`check` plays the files of tests/ itself, not " ++
        "of a folder in it; name one to play it");
    return @intCast(misspelt.items.len);
}

/// Whether the first line that is not empty names a test (`test: a person
/// votes once`), as `check_steps.zig` reads it, and whether a step of it
/// says what it expects (`->`), which every whole test has. A setting of
/// another program's file, `test: true`, has the first alone.
fn begins_as_test(dir: std.fs.Dir, name: []const u8) enum { no, name, name_and_step } {
    var buffer: [left_out_read_max]u8 = undefined;
    // What cannot be read is no test that anybody could play.
    const content = dir.readFile(name, &buffer) catch return .no;
    var named = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line_whole| {
        const line = std.mem.trimRight(u8, line_whole, " \t\r");
        if (line.len == 0) continue;
        if (!named) {
            if (!std.mem.startsWith(u8, line, "test: ")) return .no;
            named = true;
        } else if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " \t"), "->")) {
            return .name_and_step;
        }
    }
    return if (named) .name else .no;
}

/// Whether what follows the name's last dot is `test` mistyped: one letter
/// wrong, missing or too many, the same letters in another order, or
/// capitals.
fn ending_misspelt(name: []const u8) bool {
    assert(!std.mem.endsWith(u8, name, ".test"));
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    const typed = name[dot + 1 ..];
    var lower_buffer: ["test".len + 1]u8 = undefined;
    if (typed.len > lower_buffer.len) return false;
    const lower = std.ascii.lowerString(&lower_buffer, typed);
    if (stdx.near(&.{"test"}, lower) != null) return true;
    return lower.len == "test".len and std.mem.count(u8, lower, "t") == 2 and
        std.mem.count(u8, lower, "e") == 1 and std.mem.count(u8, lower, "s") == 1;
}

/// Whether a file is hidden (`.book.test.swp`) or a copy that a program
/// left (`book.test~`; `book.test.orig` beside `book.test`): nobody means
/// it to be played. `book.test2` beside `book.test` is no copy.
fn copy_of_test(dir: std.fs.Dir, name: []const u8) bool {
    if (name[0] == '.' or name[name.len - 1] == '~') return true;
    const at = std.mem.indexOf(u8, name, ".test.") orelse return false;
    dir.access(name[0 .. at + ".test".len], .{}) catch return false;
    return true;
}

fn misspelt_write(stderr: anytype, paths: [][]const u8) !void {
    std.mem.sort([]const u8, paths, {}, path_before);
    for (paths[0..@min(paths.len, left_out_said_max)]) |path| {
        try command_error.write(stderr, .test_ending, "a test is not played: its name does not " ++
            "end in .test\n" ++
            "  --> {s}\n" ++
            "  = why: `check` plays the files of tests/ whose names end in .test, and would " ++
            "say that all passed with this one left out\n" ++
            "  = help: give the file a name that ends in .test\n", .{path});
    }
    if (paths.len > left_out_said_max) {
        try stderr.print("and {d} more whose names end so\n", .{paths.len - left_out_said_max});
    }
}

fn left_out_write(stderr: anytype, paths: [][]const u8, why: []const u8) !void {
    if (paths.len == 0) return;
    std.mem.sort([]const u8, paths, {}, path_before);
    try stderr.writeAll("note: not played: ");
    for (paths[0..@min(paths.len, left_out_said_max)], 0..) |path, index| {
        try stderr.print("{s}{s}", .{ if (index == 0) "" else ", ", path });
    }
    if (paths.len > left_out_said_max) {
        try stderr.print(" and {d} more", .{paths.len - left_out_said_max});
    }
    try stderr.print("\n  = {s}\n", .{why});
}

fn path_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// =====================================================================
// Tests
// =====================================================================

const tests_path = check_folders.tests_path;

test "check none: a test whose ending is misspelt is refused, and another file is not" {
    const testing = std.testing;
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const whole = "\ntest: a book is lent once\n\nann GET /\n    -> home ok\n";
    const Said = enum { nothing, refused, renamed, function, elsewhere };
    const cases = [_]struct { path: []const u8, data: []const u8 = whole, said: Said }{
        // The mistake: `book.tset` was passed over, and `check` passed.
        .{ .path = "book.tset", .said = .refused },
        .{ .path = "book.tets", .said = .refused },
        .{ .path = "book.tst", .said = .refused },
        .{ .path = "book.tests", .said = .refused },
        .{ .path = "book.Test", .said = .refused },
        .{ .path = "book.TEST", .said = .refused },
        .{ .path = "a.b.tes", .said = .refused },
        // Begun, with no step yet.
        .{ .path = "book.tset", .data = "test: a book is lent once", .said = .refused },
        // An ending so misspelt, of a file that is no test.
        .{ .path = "book.tset", .data = "1 2 3\n", .said = .nothing },
        .{ .path = "book.text", .data = "a book is lent once\ntest: no\n", .said = .nothing },
        .{ .path = "book.tset", .data = "", .said = .nothing },
        // A test by another name: put aside, it may be.
        .{ .path = "book.txt", .said = .renamed },
        .{ .path = "book", .said = .renamed },
        .{ .path = "book.test.off", .said = .renamed },
        .{ .path = "later/book.tset", .said = .renamed },
        // Another program's file, with a word that is ours.
        .{ .path = "deploy.yml", .data = "test: true\nbuild: false\n", .said = .nothing },
        // What is played, or is a file of `check`'s, or an editor's.
        .{ .path = "book.test", .said = .nothing },
        .{ .path = "sign_in.steps", .data = "steps: sign in\n", .said = .nothing },
        .{ .path = "beside.test~", .said = .nothing },
        .{ .path = "gone.test~", .said = .nothing },
        .{ .path = "beside.test2", .said = .refused },
        .{ .path = "beside.test.orig", .said = .nothing },
        .{ .path = ".book.tset", .said = .nothing },
        // As before.
        .{ .path = "sum.test.ts", .data = "test(\"sum\", () => {});\n", .said = .function },
        .{ .path = "later/book.test", .said = .elsewhere },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.path});
        var folder = testing.tmpDir(.{ .iterate = true });
        defer folder.cleanup();

        try folder.dir.writeFile(.{ .sub_path = "beside.test", .data = whole });
        try folder.dir.makeDir("later");
        try folder.dir.writeFile(.{ .sub_path = case.path, .data = case.data });
        var said: std.ArrayListUnmanaged(u8) = .empty;
        const refused = try left_out_of(arena, tests_path, folder.dir, said.writer(arena));
        try testing.expectEqual(@as(u32, @intFromBool(case.said == .refused)), refused);
        const begins = switch (case.said) {
            .nothing => {
                try testing.expectEqualStrings("", said.items);
                continue;
            },
            .refused => "error[test_ending]: a test is not played: its name does not end in " ++
                ".test\n  --> tests/",
            .renamed, .function, .elsewhere => "note: not played: tests/",
        };
        try testing.expectStringStartsWith(said.items, begins);
        try testing.expectStringStartsWith(said.items[begins.len..], case.path);
        const why = switch (case.said) {
            .nothing => unreachable,
            .refused => "give the file a name that ends in .test\n",
            .renamed => "it begins as a test",
            .function => "a test of a function goes beside it",
            .elsewhere => "not of a folder in it",
        };
        try testing.expect(std.mem.indexOf(u8, said.items, why) != null);
    }
}

test "check none: of many tests misspelt, the first are said and all are counted" {
    const testing = std.testing;
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var folder = testing.tmpDir(.{ .iterate = true });
    defer folder.cleanup();

    for (0..left_out_said_max + 2) |index| try folder.dir.writeFile(.{
        .sub_path = try std.fmt.allocPrint(arena, "t{d}.tset", .{index}),
        .data = "test: one of many\n",
    });
    var said: std.ArrayListUnmanaged(u8) = .empty;
    const refused = try left_out_of(arena, tests_path, folder.dir, said.writer(arena));
    try testing.expectEqual(@as(u32, left_out_said_max + 2), refused);
    try testing.expectEqual(left_out_said_max, std.mem.count(u8, said.items, "error["));
    try testing.expect(std.mem.endsWith(u8, said.items, "\nand 2 more whose names end so\n"));
}
