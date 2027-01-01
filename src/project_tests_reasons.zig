//! Project tests: why something did not happen, told where it is asked.
//!
//! With the real sidecar, under `kissly dev`: a worker's query that
//! did not run gives the database's words to the worker, to the log's
//! line and the record of its run, and to its failure action; and a
//! request that an action's route turned away is told, logged and
//! recorded by which of three things the route did. An SDK that writes
//! or reads any of these frames as an older protocol did fails here.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in
//! its binary.

const std = @import("std");
const builtin = @import("builtin");
const failure_page = @import("dte/failure_page.zig");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const item_id = "0123456789abcdef0123456789abcdef";

/// What the worker's `db.query` throws, and where: the database's words,
/// its SQL, and the line of the project.
const query_said = "db.query: integer overflow: SELECT abs(-9223372036854775808) AS n " ++
    "WHERE ?1 <> 'x'; help: ";

const Declined = struct {
    body: []const u8,
    cause: []const u8,
    words: []const u8,
};

const declines = [_]Declined{
    .{
        .body = "{}",
        .cause = "route_null",
        .words = failure_page.declined_words(.returned_null),
    },
    .{
        .body = "{\"id\":\"" ++ item_id ++ "\",\"mode\":\"nothing\"}",
        .cause = "route_nothing",
        .words = failure_page.declined_words(.returned_nothing),
    },
    .{
        .body = "{\"id\":\"B3\"}",
        .cause = "route_id_malformed",
        .words = failure_page.declined_words(.id_malformed) ++ "B3",
    },
};

test "scaffolded project: why a query did not run and a route declined is told where it is asked" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();

    const created = try dev.request(.POST, "/", "{\"id\":\"" ++ item_id ++ "\",\"name\":\"one\"}");
    try created.expect_ok();

    // The worker does not catch it: what it was told is what its run
    // says, and the failure action writes that into the item.
    const query = "{\"id\":\"" ++ item_id ++ "\",\"mode\":\"query\"}";
    try (try dev.request(.POST, "/stamp", query)).expect_ok();
    try dev.wait_until_log_count("it stopped with an error, at src/stamp_item.ts:14:", 1);
    try dev.wait_until_log_count("; saved: nothing; cause: " ++ query_said, 1);
    try dev.wait_until_body(.GET, "/", "reason:db.query: integer overflow: SELECT abs(");
    try dev.wait_until_body(.GET, "/", "(at src/stamp_item.ts:14:");

    for (declines) |declined| {
        errdefer std.debug.print("declined: {s}\n", .{declined.cause});
        const answer = try dev.request(.POST, "/late", declined.body);
        // `dev` says it on the page; a server users reach says only the
        // first line (`sim_sidecar_failures.zig`).
        try std.testing.expectEqualStrings(
            try shell.fmt("invalid request\nrequest_late: {s}\n", .{declined.words}),
            answer.body,
        );
        const line = try shell.fmt(": .request_late: turned away: {s}", .{declined.words});
        try dev.wait_until_log_count(line, 1);
    }
    // No route takes this address: the addresses there are.
    const nowhere = try dev.request(.POST, "/nowhere", "{}");
    try std.testing.expectStringStartsWith(
        nowhere.body,
        "invalid request\nno action takes POST /nowhere\nthe addresses there are:\n  ",
    );
    try std.testing.expect(
        std.mem.indexOf(u8, nowhere.body, "\n  POST /late is .request_late\n") != null,
    );

    dev.stop();

    // Each is in the failure record, by its cause.
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    try shell.pushd(project);
    defer shell.popd();

    const listed = try shell.exec_stdout("{cli} failures", .{ .cli = project_tests.cli_exe });
    errdefer std.debug.print("{s}\n", .{listed});
    for (declines) |declined| {
        try std.testing.expectEqual(1, std.mem.count(u8, listed, declined.cause));
    }
    try std.testing.expectEqual(1, std.mem.count(u8, listed, "worker_failed"));
}
