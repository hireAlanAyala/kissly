//! Project tests: the project's own tests of plain functions under
//! `tiger-web check` (`check_units.zig`), end to end, on a project as
//! `tiger-web new` writes it: its `.tigerweb` names the command, and a
//! test is put beside the function it is about.
//!
//! What only a command that misbehaves shows (its time over, what it
//! leaves running, a long output) is tested in `check_units.zig`.
//!
//! In a file of its own, imported by `project_tests.zig`: it uses its
//! helpers, and so is in its binary.

const std = @import("std");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const project_tests_check = @import("project_tests_check.zig");
const Shell = @import("shell.zig");

const units_none = project_tests_check.units_none;

/// A refund of a part, in whole cents.
const refund_source =
    \\export function refund(paid: number, percent: number): number {
    \\  return Math.floor((paid * percent) / 100);
    \\}
    \\
;
const refund_test =
    \\import { test } from "node:test";
    \\import assert from "node:assert/strict";
    \\import { refund } from "./refund.ts";
    \\
    \\test("half of an odd amount is rounded down", () => assert.equal(refund(1225, 50), 612));
    \\test("all of it is all of it", () => assert.equal(refund(1225, 100), 1225));
    \\
;
const home_test =
    \\test: the home page opens
    \\
    \\ann GET /
    \\    -> list_items ok
    \\
;
const home_refused = "test: the home page opens\n\nann GET /\n    -> list_items okk\n";
const home_failing = home_test ++ "    shows \"Lamp\"\n";

const command = "node --import tsx --test --test-reporter=spec \"src/**/*.test.ts\"";

test "scaffolded project: check runs the tests of its functions, and gives one result" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try shell.env.put("TIGERWEB_ZIG", project_tests.zig_exe);
    try shell.env.put("TIGERWEB_CACHE", try project_tests.toolchain_cache(shell));
    try shell.pushd(project);
    defer shell.popd();

    // No test of either kind: both are said, on one stream or the other.
    try units_expect(shell, &.{}, 2, "", units_none);

    // The functions' alone. A project with no written test is refused, as
    // before, and they are run all the same.
    try dir.writeFile(.{ .sub_path = "src/refund.ts", .data = refund_source });
    try dir.writeFile(.{ .sub_path = "src/refund.test.ts", .data = refund_test });
    try units_expect(shell, &.{}, 2, "", "2 unit tests passed\n");
    // The program that plays written tests is not compiled for them.
    try std.testing.expectError(error.FileNotFound, dir.access("tigerweb/check/bin", .{}));

    // Both kinds.
    const written = "tests/home.test";
    try dir.makeDir("tests");
    try dir.writeFile(.{ .sub_path = written, .data = home_test });
    try units_expect(shell, &.{}, 0, "1 test passed, 1 step\n", "\n2 unit tests passed\n");
    try units_expect(shell, &.{written}, 0, "1 test passed, 1 step\n", project_tests_check
        .units_named);

    // A rule of money broken: every written test passes, and `check`
    // fails, with what the test tool said before its own line.
    try dir.writeFile(.{ .sub_path = "src/refund.ts", .data = try std.mem.replaceOwned(
        u8,
        shell.arena.allocator(),
        refund_source,
        "Math.floor",
        "Math.ceil",
    ) });
    const failed = "\nunit tests failed: `" ++ command ++ "` exited with 1\n";
    try units_expect(shell, &.{}, 1, "1 test passed, 1 step\n", failed);
    try units_expect(shell, &.{}, 1, "half of an odd amount is rounded down", failed);
    try units_expect(shell, &.{}, 1, "613 !== 612", failed);
    // Named, a written test is played alone.
    try units_expect(shell, &.{written}, 0, "1 test passed, 1 step\n", project_tests_check
        .units_named);

    // Neither kind keeps the other from running, and the exit code is that
    // of the worse.
    try dir.writeFile(.{ .sub_path = written, .data = home_failing });
    try units_expect(shell, &.{}, 1, "1 of 1 test failed\n", failed);
    try dir.writeFile(.{ .sub_path = written, .data = home_refused });
    try units_expect(shell, &.{}, 2, "1 of 1 test refused, nothing run\n", failed);
    try dir.writeFile(.{ .sub_path = "src/refund.ts", .data = refund_source });
    try units_expect(shell, &.{}, 2, "1 of 1 test refused, nothing run\n", "\n2 unit tests " ++
        "passed\n");
    try dir.writeFile(.{ .sub_path = written, .data = home_failing });
    try units_expect(shell, &.{}, 1, "1 of 1 test failed\n", "\n2 unit tests passed\n");
    try dir.writeFile(.{ .sub_path = written, .data = home_test });

    try commands_other(shell, dir);
}

/// Another command, and none.
fn commands_other(shell: *Shell, dir: std.fs.Dir) !void {
    const arena = shell.arena.allocator();
    const settings = try dir.readFileAlloc(arena, ".tigerweb", 1 << 16);
    const line = "unit_tests = " ++ command ++ "\n";
    try std.testing.expect(std.mem.indexOf(u8, settings, line) != null);

    const passed = "1 test passed, 1 step\n";
    for ([_]struct { line: []const u8, exit: u8, last: []const u8 }{
        .{ .line = "", .exit = 0, .last = "\nno unit tests: .tigerweb names no command for " ++
            "them. For those beside your functions, add `" ++ line[0 .. line.len - 1] ++ "`\n" },
        .{ .line = "unit_tests = true\n", .exit = 0, .last = "\nunit tests passed, and `true` " ++
            "did not say how many\n" },
        // The folder that is not there: Node's test tool ends well.
        .{
            .line = "unit_tests = node --test \"lib/*.test.ts\"\n",
            .exit = 0,
            .last = "\nno unit test ran: `node --test \"lib/*.test.ts\"` found none\n",
        },
        .{ .line = "unit_tests = exit 3\n", .exit = 1, .last = "\nunit tests failed: `exit 3` " ++
            "exited with 3\n" },
    }) |case| {
        const changed = try std.mem.replaceOwned(u8, arena, settings, line, case.line);
        try dir.writeFile(.{ .sub_path = ".tigerweb", .data = changed });
        try units_expect(shell, &.{}, case.exit, passed, case.last);
    }
    try dir.writeFile(.{ .sub_path = ".tigerweb", .data = settings });
}

/// `check` in the shell's directory: its exit code, a text it says, and
/// how what it says ends.
fn units_expect(
    shell: *Shell,
    tests: []const []const u8,
    exit: u8,
    said: []const u8,
    last: []const u8,
) !void {
    const result = try shell.exec_raw("{cli} check {tests}", .{
        .cli = project_tests.cli_exe,
        .tests = tests,
    });
    errdefer std.debug.print("{s}\n{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, said) != null);
    try std.testing.expect(std.mem.endsWith(u8, result.stdout, last));
}
