//! What `tiger-web check` says of a project with no tests, and of files
//! that look like tests and are not played. Said by the program that plays
//! the tests; and when there is none at all, by the CLI (`cli.zig`), which
//! would else compile that program first, 47 s on a small machine, to say
//! that there is nothing for it to do. The tests of functions are run
//! all the same, by either (`check_units.zig`, `run_say`).

const std = @import("std");
const command_error = @import("command_error.zig");

const tests_path = "tests";

pub fn none_write(writer: anytype) !void {
    try command_error.write(writer, .tests_missing, "nothing was played: the project has no " ++
        ".test file\n" ++
        "  = help: write tests/home.test, three lines: `test: the home page opens`, `ann GET " ++
        "/`, `    -> <the action's name> ok`\n", .{});
}

/// Whether tests/ holds no test, or is not there. False when it cannot be
/// read: the program that plays them says why.
pub fn none() bool {
    var dir = std.fs.cwd().openDir(tests_path, .{ .iterate = true }) catch |err| {
        return switch (err) {
            error.FileNotFound => true,
            else => false,
        };
    };
    defer dir.close();

    var entries = dir.iterate();
    while (entries.next() catch return false) |entry| {
        if (entry.kind == .directory) continue;
        if (std.mem.endsWith(u8, entry.name, ".test")) return false;
    }
    return true;
}

/// The most files that are named as left out, and the most entries of
/// `tests/` that are looked at for them.
const left_out_said_max = 5;
const left_out_entries_max = 10_000;

/// What is under tests/ and looks like a test, and is not played: said on
/// standard error, as a person who wrote one thinks that it is.
pub fn left_out_say(arena: std.mem.Allocator, stderr: anytype) !void {
    var dir = std.fs.cwd().openDir(tests_path, .{ .iterate = true }) catch return;
    defer dir.close();

    var walker = try dir.walk(arena);
    defer walker.deinit();

    var functions: std.ArrayListUnmanaged([]const u8) = .empty;
    var elsewhere: std.ArrayListUnmanaged([]const u8) = .empty;
    for (0..left_out_entries_max) |_| {
        const entry = walker.next() catch return orelse break;
        if (entry.kind == .directory) continue;
        const path = try std.fs.path.join(arena, &.{ tests_path, entry.path });
        const name = std.fs.path.basename(entry.path);
        const written = std.mem.endsWith(u8, name, ".test");
        if (std.mem.indexOf(u8, name, ".test.") != null) {
            try functions.append(arena, path);
        } else if (written and std.mem.indexOfScalar(u8, entry.path, '/') != null) {
            try elsewhere.append(arena, path);
        }
    }
    try left_out_write(stderr, functions.items, "`check` plays files that end in .test; a test " ++
        "of a function goes beside it under src/, where the command `unit_tests` of " ++
        ".tigerweb finds it");
    try left_out_write(stderr, elsewhere.items, "`check` plays the files of tests/ itself, not " ++
        "of a folder in it; name one to play it");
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
