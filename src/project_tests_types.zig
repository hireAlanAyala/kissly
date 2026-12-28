//! Project tests: a project type-checks.
//!
//! `npx tsc --noEmit` in a project as `tiger-web new --ts` makes it, with
//! the settings and packages it writes: no error, and none in the SDK,
//! whose types are its own source (packages/ts/src), so TypeScript checks
//! that source under the project's settings. A developer whose own code is
//! right once got fourteen errors, all in files they cannot change.
//!
//! The check runs in the projects other tests make (`check`): the starter
//! and the guide's app (`project_tests_first_app.zig`), a recipe's app
//! (`project_tests_recipe_chaining_actions.zig`), and the example shop's
//! handlers (`project_tests.zig`). A developer's own mistake is
//! still an error, at their line (`mistake_check`).
//!
//! Imported by `project_tests.zig`: it is in its binary.

const std = @import("std");
const Shell = @import("shell.zig");

/// The project has no type error. Run once the SDK is in the project:
/// its first build puts it there.
pub fn check(shell: *Shell, project: []const u8) !void {
    const result = try tsc(shell, project);
    if (result.term == .Exited and result.term.Exited == 0) {
        return std.testing.expectEqualStrings("", result.stdout);
    }
    std.debug.print("\n{s}: tsc --noEmit: {}\n{s}{s}\n", .{
        project,
        result.term,
        result.stdout,
        result.stderr,
    });
    return error.ProjectHasTypeErrors;
}

/// A handler with two mistakes of type in it, one a worker's `pack` that
/// does not say who may see the file: those errors, at their lines, and
/// nothing else. So a file imported by its name with `.ts`, from an action
/// and from a test as the guide writes them, is no error.
pub fn mistake_check(shell: *Shell, project: []const u8) !void {
    const path = "src/mistaken.ts";
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const helper_path = "src/mistaken_amount.ts";
    try dir.writeFile(.{ .sub_path = helper_path, .data = "export const cents = 5;\n" });
    defer dir.deleteFile(helper_path) catch {};

    // Deleted only when it was not there: it is then empty.
    try dir.makePath("tests");
    defer dir.deleteDir("tests") catch {};

    const test_path = "tests/mistaken_amount.test.ts";
    try dir.writeFile(.{
        .sub_path = test_path,
        .data =
        \\import assert from "node:assert/strict";
        \\import { cents } from "../src/mistaken_amount.ts";
        \\
        \\assert.equal(cents, 5);
        \\
        ,
    });
    defer dir.deleteFile(test_path) catch {};

    try dir.writeFile(.{
        .sub_path = path,
        .data =
        \\import { pack, type RouteRequest } from "tigerweb-node";
        \\import { cents } from "./mistaken_amount.ts";
        \\
        \\export function id_of(req: RouteRequest): number {
        \\  return cents > 0 ? req.params.id : 0;
        \\}
        \\
        \\export const kept = (bytes: Uint8Array) => pack(bytes, { type: "image/jpeg" });
        \\
        ,
    });
    defer dir.deleteFile(path) catch {};

    const result = try tsc(shell, project);
    try std.testing.expectEqualStrings(
        "src/mistaken.ts(5,22): error TS2322: " ++
            "Type 'string' is not assignable to type 'number'.\n" ++
            "src/mistaken.ts(8,56): error TS2345: Argument of type '{ type: string; }' " ++
            "is not assignable to parameter of type 'Packed'.\n" ++
            "  Property 'public' is missing in type '{ type: string; }' " ++
            "but required in type 'Packed'.\n",
        result.stdout,
    );
    try std.testing.expect(result.term.Exited != 0);
}

fn tsc(shell: *Shell, project: []const u8) !std.process.Child.RunResult {
    try shell.pushd(project);
    defer shell.popd();

    // `--no`: the project's own compiler, never one fetched. The types of
    // packages from the project's own `node_modules/` only: TypeScript
    // looks in every directory above it too, and this one is below the
    // repository's, whose packages a developer does not have.
    return shell.exec_raw("npx --no -- tsc --noEmit --typeRoots ./node_modules/@types", .{});
}
