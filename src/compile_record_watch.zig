//! Whether the compiler's own application (`packages/compiler`) makes the
//! same files as the scanner, over the builds of a working day.
//!
//! On where the record of builds is (`compile_record.zig`), and nowhere else.
//! The scanner's files are the ones a project is built from; both texts it
//! made are in the file a build leaves, and the process that hands the build
//! on (`compile_record_feed.zig`) holds them against the application's, byte
//! for byte.
//!
//! **Every build that left the scanner has one outcome** (`Outcome`), a line
//! in `log_path`: a build that could not be compared is a line too, so nobody
//! takes a day of refusals for a day of equal files. `src/scripts/builds.sh
//! <project> watch` counts them.
//!
//! A difference is kept whole in `folder/<when>-<process>/`, with what the
//! build was made of. Beside the record's folders and in none of them: those
//! go when another Kissly builds the project, and a difference must be there
//! for who looks at it after that.

const std = @import("std");
const assert = std.debug.assert;

const emit = @import("compile").emit;
const place = @import("compile_record_place.zig");
const record = @import("compile_record.zig");

/// From the project's folder, which is the working directory.
pub const folder = record.folder_all ++ "/watch";
pub const log_path = folder ++ "/log";
const log_path_before = log_path ++ ".before";

/// A line is some hundred bytes, so this is ten thousand builds, and as many
/// in the log before it, which stays.
const log_bytes_max = 1024 * 1024;

/// How many differences stay, the newest. Each has every source of its
/// project, as a build's file has (`record.spool_files_max`). One cause makes
/// a difference at each save: this many tell it. The log counts them all.
pub const differences_max = 16;

pub const input_name = "build";
pub const about_name = "about";
pub const scanner_name = "scanner";
pub const application_name = "application";
pub const project_name = "project.generated.zig";
pub const manifest_name = "manifest.json";

pub const Outcome = enum {
    same,
    differs,
    /// The application does not take the project: which limit, and which file.
    refused,
    /// The application, or what hands builds to it, is at fault.
    failed,
    /// Kept by a process that was killed before it compared.
    uncompared,
    /// More builds waited than are kept waiting (`record.spool_files_max`).
    dropped,
};

/// One line: which build, of which application, its outcome, and why. A
/// build may have a second line when a process was killed after the first;
/// `builds.sh` takes the one that says more.
pub fn say(name: record.Name, id: *const place.Id, outcome: Outcome, why: []const u8) !void {
    assert(std.mem.indexOfScalar(u8, why, '\n') == null);
    try std.fs.cwd().makePath(folder);
    // Each line in one write at the end: a build and the process that hands
    // builds on may both say something.
    const file = try std.posix.open(log_path, .{
        .ACCMODE = .WRONLY,
        .APPEND = true,
        .CREAT = true,
        .CLOEXEC = true,
    }, 0o644);
    defer std.posix.close(file);

    var buffer: [line_bytes_max]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, "{s} {s} {s}{s}{s}\n", .{
        key(&name).const_slice(),
        id,
        @tagName(outcome),
        if (why.len > 0) " " else "",
        why[0..@min(why.len, why_bytes_max)],
    }) catch unreachable;
    if (try std.posix.write(file, line) != line.len) return error.DiskFull;
}

/// The name of an error and a file's path, which is cut when it is longer.
const why_bytes_max = 512;
const line_bytes_max = why_bytes_max + 128;

/// Begin the log again when it is long. By the process that hands builds on,
/// of which there is one.
pub fn log_bound() !void {
    const cwd = std.fs.cwd();
    const stat = cwd.statFile(log_path) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    if (stat.size > log_bytes_max) try cwd.rename(log_path, log_path_before);
}

/// A build's name without its tries, which are of no interest here.
fn key(name: *const record.Name) record.Name.Text {
    const text = name.text();
    const end = std.mem.lastIndexOfScalar(u8, text.const_slice(), '.').?;
    return record.Name.Text.from_slice(text.const_slice()[0..end]) catch unreachable;
}

pub fn same(a: *const emit.Texts, b: *const emit.Texts) bool {
    return std.mem.eql(u8, a.project, b.project) and std.mem.eql(u8, a.manifest, b.manifest);
}

pub const Difference = struct {
    name: record.Name,
    /// The application's folder in the cache, and the build in its record.
    application: *const place.Id,
    id: *const [32]u8,
    /// The build's number there, or why it is not known.
    number: []const u8,
    /// The file the build left: every source, and what was read of it.
    input: []const u8,
    scanner_made: *const emit.Texts,
    application_made: *const emit.Texts,
};

/// Keep both, and what they were made of. Seen by nobody until it is whole.
pub fn difference_keep(arena: std.mem.Allocator, difference: *const Difference) !void {
    assert(!same(difference.scanner_made, difference.application_made));
    var all = try std.fs.cwd().makeOpenPath(folder, .{ .iterate = true });
    defer all.close();

    // Left by a process that was killed here.
    try all.deleteTree(next_name);
    {
        var next = try all.makeOpenPath(next_name, .{});
        defer next.close();

        try next.writeFile(.{ .sub_path = input_name, .data = difference.input });
        try next.writeFile(.{
            .sub_path = about_name,
            .data = try std.fmt.allocPrint(arena, "number {s}\nid {s}\napplication {s}\n", .{
                difference.number, difference.id, difference.application,
            }),
        });
        for (
            [_][]const u8{ scanner_name, application_name },
            [_]*const emit.Texts{ difference.scanner_made, difference.application_made },
        ) |who, made| {
            var side = try next.makeOpenPath(who, .{});
            defer side.close();

            try side.writeFile(.{ .sub_path = project_name, .data = made.project });
            try side.writeFile(.{ .sub_path = manifest_name, .data = made.manifest });
        }
    }
    const name = key(&difference.name);
    try all.deleteTree(name.const_slice());
    try all.rename(next_name, name.const_slice());
    try differences_trim(arena, all, differences_max);
}

const next_name = "next";

/// Whether this build's was kept, by a process that was killed after it.
pub fn difference_kept(name: record.Name) !bool {
    var buffer: [folder.len + 1 + @sizeOf(record.Name.Text)]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, folder ++ "/{s}", .{
        key(&name).const_slice(),
    }) catch unreachable;
    std.fs.cwd().access(path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return true;
}

fn differences_trim(arena: std.mem.Allocator, all: std.fs.Dir, count_max: u32) !void {
    var names = std.ArrayList([]const u8).init(arena);
    var entries = all.iterate();
    while (try entries.next()) |entry| {
        if (entry.kind != .directory) continue;
        const whole = try std.fmt.allocPrint(arena, "{s}.0", .{entry.name});
        if (record.Name.parse(whole) == null) continue;
        try names.append(whole[0..entry.name.len]);
    }
    if (names.items.len <= count_max) return;
    // Each begins with the time, in as many digits: this is its order.
    std.mem.sort([]const u8, names.items, {}, text_before);
    for (names.items[0 .. names.items.len - count_max]) |name| try all.deleteTree(name);
}

fn text_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const testing = std.testing;

test "compile record watch: one byte is a difference, in either file" {
    const made: emit.Texts = .{ .project = "a", .manifest = "b" };
    try testing.expect(same(&made, &.{ .project = "a", .manifest = "b" }));
    try testing.expect(!same(&made, &.{ .project = "a", .manifest = "c" }));
    try testing.expect(!same(&made, &.{ .project = "c", .manifest = "b" }));
    try testing.expect(!same(&made, &.{ .project = "a ", .manifest = "b" }));
}

test "compile record watch: the newest differences stay, and nothing else is deleted" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const names = [_][]const u8{ "0000000000009-1", "0000000000002-7", "0000000000005-1" };
    for (names) |name| try tmp.dir.makeDir(name);
    try tmp.dir.makeDir("other");
    try tmp.dir.writeFile(.{ .sub_path = "log", .data = "" });
    try differences_trim(arena_state.allocator(), tmp.dir, 2);
    for ([_][]const u8{ names[0], names[2], "other", "log" }) |name| {
        try tmp.dir.access(name, .{});
    }
    try testing.expectError(error.FileNotFound, tmp.dir.access(names[1], .{}));
}
