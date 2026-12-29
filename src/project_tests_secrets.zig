//! Project tests: the server's secrets are not given to the project's
//! code (`framework/secrets.zig`).
//!
//! Two tests of `project_tests.zig` call `prepare` before they start
//! anything and `check` at their end, so every program that starts the
//! project's code is covered where it already runs: the built server's
//! sidecar and its worker processes, started and started again, `dev`'s,
//! `replay`'s, and what npm runs of package.json as `build` and `dev`
//! install the project's packages.
//!
//! The project's code says what it was given itself: a handler file
//! writes a line as it loads, as a package it imports could, and so does
//! a script of package.json's, as a package's own could. Each line has
//! the server's key, or none, and a key of the project's own, which has
//! to arrive: an application that needs one uses another variable.

const std = @import("std");
const assert = std.debug.assert;
const auth = @import("framework/auth.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

/// Not the development key: a server that was not given it signs with
/// another, and `check_cookie` fails.
const secret_key: *const [auth.key_length]u8 = "a-key-only-the-server-may-see-01";
const project_key = "a-key-of-the-project";

const said_path = "environment.txt";
const handler = "src/list_items.ts";

const handler_last =
    \\import { appendFileSync } from "node:fs";
    \\appendFileSync("environment.txt", (process.env.FRAMEWORK_ROLE ?? "replay") + " " +
    \\  (process.env.SECRET_KEY ?? "none") + " " + (process.env.PROJECT_KEY ?? "none") + "\n");
    \\
;

const package_before = "{\n";
const package_script = "  \"scripts\": { \"postinstall\": \"echo build ${SECRET_KEY-none} " ++
    "${PROJECT_KEY-none} >> environment.txt\" },\n";

/// Who starts the project's code: the word its line begins with.
pub const Starter = enum { requests, worker, replay, build };

/// Give what the test starts both keys, and have the project's code say
/// what of them reaches it.
pub fn prepare(shell: *Shell, project: []const u8) !void {
    const arena = shell.arena.allocator();
    try shell.env.put("SECRET_KEY", secret_key);
    try shell.env.put("PROJECT_KEY", project_key);

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const source = try dir.readFileAlloc(arena, handler, 64 * 1024);
    assert(std.mem.endsWith(u8, source, "\n"));
    try dir.writeFile(.{
        .sub_path = handler,
        .data = try shell.fmt("{s}{s}", .{ source, handler_last }),
    });

    const package = try dir.readFileAlloc(arena, "package.json", 64 * 1024);
    assert(std.mem.startsWith(u8, package, package_before));
    try dir.writeFile(.{
        .sub_path = "package.json",
        .data = try shell.fmt("{s}{s}{s}", .{
            package_before, package_script, package[package_before.len..],
        }),
    });
}

/// The server signs with the key it was given.
pub fn check_cookie(server: *const project_tests.ProjectServer) !void {
    const answer = try server.request_with_cookie(.GET, "/", null, null);
    try answer.response.expect_ok();
    const cookie = answer.set_cookie orelse return error.TestUnexpectedResult;
    try std.testing.expect(auth.verify_cookie(cookie, &auth.Key.init(secret_key)) != null);
}

/// Every one of `starters` started the project's code, and no start of
/// it was given the server's key; each was given the project's own.
pub fn check(shell: *Shell, project: []const u8, starters: []const Starter) !void {
    assert(starters.len > 0);
    const text = try std.fs.cwd().readFileAlloc(
        shell.arena.allocator(),
        try shell.fmt("{s}/{s}", .{ project, said_path }),
        1024 * 1024,
    );
    errdefer std.debug.print("\n--- {s} ---\n{s}\n", .{ said_path, text });

    var counts = std.EnumArray(Starter, u32).initFill(0);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        const starter = std.meta.stringToEnum(Starter, words.first()) orelse
            return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings("none", words.next().?);
        try std.testing.expectEqualStrings(project_key, words.next().?);
        try std.testing.expectEqual(null, words.next());
        counts.getPtr(starter).* += 1;
    }
    for (starters) |starter| try std.testing.expect(counts.get(starter) > 0);
}
