//! The application that keeps the record of builds (`packages/compiler/`),
//! built and run: its own check, and the orchestrator against it. A binary
//! of its own, `zig build test-compiler-app`.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

const compiler_app = @import("compiler_app.zig");
const orchestrator_test = @import("compile_orchestrator_test.zig");
const project_tests = @import("project_tests.zig");
const record_test = @import("compile_record_test.zig");
const Shell = @import("shell.zig");

const cli_exe: []const u8 = @import("test_options").cli_exe;
const zig_exe: []const u8 = @import("test_options").zig_exe;

/// What `kissly check` writes when what it found is not what is there. They
/// are committed, so a check that changes one in the copy says that the
/// repository's is of another source.
const files_of_check = [_][]const u8{ "audit.txt", "operations.json" };

test "compiler app: built once, checked, and given the repository's projects" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(testing.allocator);
    defer shell.destroy();

    const arena = shell.arena.allocator();
    const root = try shell.project_root.realpathAlloc(arena, ".");
    // The one the gates and the tests of projects build with.
    const cache = try shell.fmt("{s}/.zig-cache/tmp/framework-cache", .{root});
    const options: compiler_app.Options = .{ .cli = cli_exe, .zig = zig_exe, .cache = cache };
    const made = try compiler_app.make(arena, shell.project_root, &options);
    const again = try compiler_app.make(arena, shell.project_root, &options);
    try testing.expectEqualStrings(made.path, again.path);
    try testing.expect(!again.built);

    // In a copy: what the cache holds is not changed by who uses it.
    const copy = try shell.create_tmp_dir();
    defer std.fs.cwd().deleteTree(copy) catch {};

    try shell.exec("cp -a {made}/. {copy}", .{ .made = made.path, .copy = copy });

    try shell.env.put("KISSLY_ZIG", zig_exe);
    try shell.env.put("KISSLY_CACHE", cache);
    try check(shell, copy);

    var server = try project_tests.ProjectServer.start_built(shell, copy, 0);
    defer server.stop();

    try orchestrator_test.application_check(server.port);
    try record_test.record_check(shell, cli_exe, zig_exe, made.path);
}

/// The application's own tests, its random requests, and what it is audited
/// for.
fn check(shell: *Shell, copy: []const u8) !void {
    const arena = shell.arena.allocator();
    {
        try shell.pushd(copy);
        defer shell.popd();

        const ran = try shell.exec_raw("{cli} check", .{ .cli = cli_exe });
        if (ran.term != .Exited or ran.term.Exited != 0) {
            std.debug.print("{s}{s}\n", .{ ran.stdout, ran.stderr });
            return error.CheckFailed;
        }
    }
    for (files_of_check) |name| {
        const path = try shell.fmt("packages/compiler/{s}", .{name});
        const committed = try shell.project_root.readFileAlloc(arena, path, 1024 * 1024);
        const copied = try shell.fmt("{s}/{s}", .{ copy, name });
        const written = try std.fs.cwd().readFileAlloc(arena, copied, 1024 * 1024);
        testing.expectEqualStrings(committed, written) catch |err| {
            std.debug.print("{s} is of another source: `kissly check` wrote it anew\n", .{path});
            return err;
        };
    }
}
