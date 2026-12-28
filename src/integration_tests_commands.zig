//! What the commands of a project's server read and are given: the data
//! of `.tigerweb` or another's, how much is logged, how much of what
//! fails is kept, and which server a load is sent to
//! (docs/plans/syntax-audit.md, piece 15). A part of the
//! `integration_tests.zig` binary, in a file of its own.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const failure_record = @import("framework/failure_record.zig");
const Site = @import("integration_tests_data.zig").Site;

fn said_expect(said: []const u8, words: []const u8) !void {
    if (std.mem.indexOf(u8, said, words) != null) return;
    std.debug.print("\nnot said: {s}\nin:\n{s}\n", .{ words, said });
    return error.TestUnexpectedResult;
}

test "commands: failures, replay and schema reset read the project's data, or the one named" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const arena = site.arena();
    // The record is made at a start. The site's folder is named by the
    // project, whose own folder is another.
    try site.settings(try std.fmt.allocPrint(arena, "data = {s}\n", .{site.folder}));
    try site.start(&.{});
    try site.kill();
    const record = try std.fs.path.join(arena, &.{ site.folder, "tiger_web.db.failures" });
    const data = try std.fmt.allocPrint(arena, "--data={s}", .{site.folder});

    const none = try std.fmt.allocPrint(arena, "{s}: no records\n", .{record});
    try testing.expectEqualStrings(none, try site.expect_run(&.{"failures"}, 0));
    try testing.expectEqualStrings(none, try site.expect_run(&.{ "failures", record }, 0));

    // A word alone is a reference when it is one, and a file when not.
    const reference = "0123abcd";
    const unknown = try std.fmt.allocPrint(arena, "error: {s}: '{s}': no record has this " ++
        "reference\n", .{ record, reference });
    try testing.expectEqualStrings(unknown, try site.expect_run(&.{ "failures", reference }, 1));
    const file_absent = "error: 0123abc is not there\n";
    try said_expect(try site.expect_run(&.{ "failures", "0123abc" }, 1), file_absent);
    const file_named = try site.expect_run(&.{ "failures", "./0123abcd" }, 1);
    try said_expect(file_named, "error: ./0123abcd is not there\n");
    const in_file = try site.expect_run(&.{ "failures", record, reference }, 1);
    try testing.expectEqualStrings(unknown, in_file);
    const replayed = try site.expect_run(&.{ "replay", "--handlers=false", reference }, 2);
    try testing.expectEqualStrings(unknown, replayed);

    // Two places at once, and a folder in the place of a file.
    try testing.expectEqualStrings(
        try std.fmt.allocPrint(arena, "error: {s} and {s} each name a record\n" ++
            "  = help: give one of them\n", .{ data, record }),
        try site.expect_run(&.{ "failures", data, record }, 1),
    );
    try testing.expectEqualStrings(
        try std.fmt.allocPrint(arena, "error: {0s} is a folder, and not a record's file\n" ++
            "  = help: a server's data is named with --data={0s}; with neither, the project's " ++
            "own is read\n", .{site.folder}),
        try site.expect_run(&.{ "failures", site.folder }, 1),
    );

    // Another folder than the project's; then the project's own folder,
    // which has no data in it.
    try site.settings("");
    try testing.expectEqualStrings(none, try site.expect_run(&.{ "failures", data }, 0));
    try said_expect(
        try site.expect_run(&.{"failures"}, 1),
        "error: . has no failure record in it (tiger_web.db.failures)\n",
    );
    try said_expect(
        try site.expect_run(&.{ "schema", "reset" }, 1),
        "error: there is no database tiger_web.db, so nothing was deleted\n",
    );
    try site.settings(try std.fmt.allocPrint(arena, "data = {s}\n", .{site.folder}));
    const deleted = try std.fmt.allocPrint(arena, "deleted {s}/tiger_web.db\n", .{site.folder});
    try said_expect(try site.expect_run(&.{ "schema", "reset" }, 0), deleted);
}

test "commands: in no project, the data has to be named" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    // A folder with no `.tigerweb` in it or above it.
    try site.settings("");
    try site.project.?.dir.deleteFile(".tigerweb");
    for ([_][]const []const u8{
        &.{"failures"},
        &.{ "schema", "reset" },
    }) |command| {
        try testing.expectEqualStrings("error: which data is not said, and this folder is in no " ++
            "project\n" ++
            "  = help: name the folder the server was started on: --data=<folder>. Or go to " ++
            "the project's folder: its own data is in .tigerweb\n", try site.expect_run(
            command,
            1,
        ));
    }
}

test "start: --log says what is logged, each level with what the one before it has" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const levels = [_]struct { flags: []const []const u8, has: []const []const u8 }{
        .{ .flags = &.{"--log=warn"}, .has = &.{} },
        .{ .flags = &.{}, .has = &.{"info("} },
        .{ .flags = &.{"--log=info"}, .has = &.{"info("} },
        .{ .flags = &.{"--log=debug"}, .has = &.{ "info(", "debug(" } },
        .{ .flags = &.{"--log=trace"}, .has = &.{ "info(", "debug(", ": stop:  " } },
    };
    for (levels) |level| {
        try site.start(level.flags);
        try testing.expect(try site.save());
        const said = try site.kill_said();
        errdefer std.debug.print("{s}:\n{s}\n", .{ level.flags, said });
        for ([_][]const u8{ "info(", "debug(", ": stop:  " }) |mark| {
            const wanted = for (level.has) |has| {
                if (std.mem.eql(u8, has, mark)) break true;
            } else false;
            try testing.expectEqual(wanted, std.mem.indexOf(u8, said, mark) != null);
        }
    }
    const unknown = try site.expect_run(try start_of(&site, "--log=quiet"), 1);
    try said_expect(unknown, "--log: expected one of 'warn', 'info', 'debug', or 'trace', " ++
        "but found 'quiet'");
}

fn start_of(site: *Site, flag: []const u8) ![]const []const u8 {
    const arena = site.arena();
    const data = try std.fmt.allocPrint(arena, "--data={s}", .{site.folder});
    return arena.dupe([]const u8, &.{ "start", "--address=127.0.0.1", "--port=0", data, flag });
}

test "start: how many failures are kept is .tigerweb's, and --failures says what of each" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const cases = [_]struct { settings: []const u8, flags: []const []const u8, slots: ?u32 }{
        .{ .settings = "", .flags = &.{}, .slots = failure_record.slots_default },
        .{ .settings = "", .flags = &.{"--failures=inputs"}, .slots = 256 },
        .{ .settings = "", .flags = &.{"--failures=calls"}, .slots = 4_096 },
        .{ .settings = "failures_max = 3\n", .flags = &.{"--failures=calls"}, .slots = 3 },
        .{ .settings = "failures_max = 5\n", .flags = &.{}, .slots = 5 },
        .{ .settings = "failures_max = 0\n", .flags = &.{}, .slots = null },
    };
    const path = try site.path("tiger_web.db.failures");
    for (cases) |case| {
        std.fs.cwd().deleteFile(path) catch {};
        try site.settings(case.settings);
        try site.start(case.flags);
        try site.kill();
        const slots = case.slots orelse {
            try testing.expectError(error.FileNotFound, std.fs.cwd().statFile(path));
            continue;
        };
        const size = (try std.fs.cwd().statFile(path)).size;
        try testing.expectEqual(failure_record.file_size(slots), size);
    }

    try site.settings("failures_max = 0\n");
    try said_expect(
        try site.expect_run(try start_of(&site, "--failures=calls"), 1),
        "--failures=calls keeps what an action was given in the failure record, and " ++
            "`failures_max = 0` in .tigerweb keeps none\n",
    );
    try site.settings("failures_max = 16385\n");
    try testing.expectEqualStrings("error: .tigerweb: failures_max = 16385 is out of range; it " ++
        "is how many failures the server keeps, from 0 (none) to 16384; without the " ++
        "line, 256\n", try site.expect_run(try start_of(&site, "--log=info"), 1));
    try site.settings("failures = 3\n");
    try said_expect(
        try site.expect_run(try start_of(&site, "--log=info"), 1),
        "error: .tigerweb:1: unknown key `failures`",
    );
}

test "benchmark: it loads a server whose data is there to be thrown away, and no other" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const arena = site.arena();
    try site.start(&.{});
    try testing.expect(try site.save());
    const port = try std.fmt.allocPrint(arena, "--port={d}", .{site.port});
    const load = [_][]const u8{
        "benchmark", port, "--connections=2", "--requests=20", "--ops=create_product:1",
    };
    try testing.expectEqualStrings(
        try std.fmt.allocPrint(arena, "error: the server on port {0d} was not started with " ++
            "--development, so nothing was sent\n" ++
            "  = why: a load writes rows into its database, and they stay\n" ++
            "  = help: start one on a new folder, `tiger-web start --development " ++
            "--data=<folder> --port={0d}`, and delete the folder after\n", .{site.port}),
        try site.expect_run(&load, 1),
    );
    try said_expect(
        try site.expect_run(&.{ "benchmark", port }, 1),
        "--ops: argument is required",
    );
    try site.kill();
    try said_expect(try site.expect_run(&load, 1), "could be asked what its data is, so nothing " ++
        "was sent");

    assert(!site.development);
    site.development = true;
    try site.start(&.{});
    const port_new = try std.fmt.allocPrint(arena, "--port={d}", .{site.port});
    const loaded = try site.expect_run(&(load[0..1].* ++ .{port_new} ++ load[2..].*), 0);
    try said_expect(loaded, "benchmark_errors = 0 count");
    try site.kill();
}
