//! Project tests: `tiger-web check`, end to end, on a project as
//! `tiger-web new` writes it: the CLI under test generates the project's
//! files, compiles its simulated server from the source it carries and
//! becomes it, with the project's own handlers behind it.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

/// Run `tiger-web check` in the project, and hold it to its exit code
/// and to text of its output.
fn check_expect(
    shell: *Shell,
    project: []const u8,
    exit: u8,
    expected: struct { stdout: []const u8 = "", stderr: []const u8 = "" },
) !void {
    try shell.pushd(project);
    defer shell.popd();

    const result = try shell.exec_raw("{cli} check src/", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("exit: {}\nstdout: {s}\nstderr: {s}\n", .{
        result.term,
        result.stdout,
        result.stderr,
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    if (expected.stderr.len == 0) {
        try std.testing.expectEqualStrings(expected.stdout, result.stdout);
        try std.testing.expectEqualStrings("", result.stderr);
        return;
    }
    try std.testing.expectEqualStrings("", result.stdout);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, expected.stderr) != null);
}

/// `source` with the first `from` in it, which is there, made `to`.
fn replaced(
    arena: std.mem.Allocator,
    source: []const u8,
    from: []const u8,
    to: []const u8,
) ![]const u8 {
    const at = std.mem.indexOf(u8, source, from) orelse return error.TextNotFound;
    return std.mem.concat(arena, u8, &.{ source[0..at], to, source[at + from.len ..] });
}

test "scaffolded project: check runs its handlers in the simulated server, twice the same" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const arena = shell.arena.allocator();
    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));

    // Nothing but the scaffold and its packages: no build came before.
    try check_expect(shell, project, 0, .{ .stdout = "1 pages opened, 0 failed\n" });
    const db = "tigerweb/check/runs/pages.db";
    const files = [_][]const u8{ db, db ++ ".wal" };
    var first: [files.len][]const u8 = undefined;
    for (&first, files) |*bytes, file| bytes.* = try dir.readFileAlloc(arena, file, 1 << 24);
    try check_expect(shell, project, 0, .{ .stdout = "1 pages opened, 0 failed\n" });
    for (first, files) |bytes, file| {
        try std.testing.expectEqualSlices(u8, bytes, try dir.readFileAlloc(arena, file, 1 << 24));
    }

    try written_tests(shell, project, dir);

    // The handler that runs is the project's, as it is now: one that
    // throws fails, and one the build refuses is not run.
    const path = "src/list_items.ts";
    const source = try dir.readFileAlloc(arena, path, 1 << 20);
    try dir.writeFile(.{ .sub_path = path, .data = try replaced(
        arena,
        source,
        "  return \"ok\";\n",
        "  if (_ctx.now > 0) throw new Error(\"planted\");\n  return \"ok\";\n",
    ) });
    try check_expect(shell, project, 1, .{
        .stdout = "GET / (list_items): failed\n1 pages opened, 1 failed\n",
    });
    try dir.writeFile(.{ .sub_path = path, .data = try replaced(
        arena,
        source,
        "export function handle",
        "function handle",
    ) });
    try check_expect(shell, project, 1, .{ .stderr = "error[function_not_exported]" });

    // A file that throws as it is loaded: nothing was tried.
    try dir.writeFile(.{ .sub_path = path, .data = try shell.fmt("{s}\nthrow new Error();\n", .{
        source,
    }) });
    try check_expect(shell, project, 2, .{ .stderr = "a handler file throws as it is loaded" });
}

/// Tests of the scaffold, read and checked against it: its paths, its
/// statuses and its tables.
fn written_tests(shell: *Shell, project: []const u8, dir: std.fs.Dir) !void {
    const pages = "1 pages opened, 0 failed\n";
    try dir.makeDir("tests");
    defer dir.deleteTree("tests") catch {};

    const items =
        \\test: an item made is listed
        \\
        \\ann POST /items/$item {"name": "Lamp"}
        \\    -> create_item ok
        \\ann GET /
        \\    -> list_items ok
        \\    shows "Lamp"
        \\expect SELECT name FROM items WHERE id = $item
        \\    -> Lamp
        \\
    ;
    try dir.writeFile(.{ .sub_path = "tests/items.test", .data = items });
    // Not a test, by its name.
    try dir.writeFile(.{ .sub_path = "tests/notes.md", .data = "nothing\n" });
    try check_expect(shell, project, 0, .{ .stdout = "1 tests read, 0 refused\n" ++ pages });

    // Each file's mistakes, and nothing is run.
    const wrong =
        \\test: what the project does not have
        \\
        \\ann POST /items/$item {"name": "Lamp"}
        \\    -> create_item made
        \\expect SELECT nmae FROM items
        \\    -> Lamp
        \\
    ;
    try dir.writeFile(.{ .sub_path = "tests/wrong.test", .data = wrong });
    for ([_][]const u8{
        "error[status_never]",
        " --> tests/wrong.test:4:20\n",
        "`create_item` does not answer `made`",
        " --> tests/wrong.test:5:15\n",
        "no such column: nmae",
        "1 of 2 tests refused, nothing run\n",
    }) |text| try check_expect(shell, project, 2, .{ .stderr = text });
}
