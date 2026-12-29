//! What the server's commands say when they refuse, each whole, as the
//! developer reads it: `testdata/command_errors.txt`. One list, so that a
//! changed wording is read beside every other
//! (`docs/internal/decision-error-messages.md`). The refusals that need
//! more than a command line, as a full disk, are in the tests of what
//! they are about. A part of the `integration_tests.zig` binary, in a
//! file of its own.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const failure_record = @import("dte/failure_record.zig");
const Site = @import("integration_tests_data.zig").Site;

const slot_count = 4;

/// Two failures whose references begin alike, in a file of their own.
fn record_write(site: *Site, name: []const u8, references: []const u128) !void {
    assert(references.len <= slot_count);
    const memory = try site.arena().alloc(u8, failure_record.file_size(slot_count));
    @memset(memory, 0);
    var writer = failure_record.Writer.init_memory(memory, .{
        .slot_count = slot_count,
        .inputs = true,
        .calls = false,
        .registry_checksum = 0xabcd,
    });
    for (references) |given| _ = writer.write(&.{
        .reference = given,
        .time_ms = 1_765_000_000_000,
        .slot_kind = .request,
        .operation = 1,
        .stage = .handle_pending,
        .cause = .sidecar_failed,
        .outcome = .failed,
        .failure_text = "[handle] .pay: no card (at src/pay.ts:31:11)",
        .call_number = 1,
        .call_duration = .{ .ticks = 0, .tick_ms = 10 },
    });
    try site.project.?.dir.writeFile(.{ .sub_path = name, .data = memory });
}

/// A line of `.framework`, or none, and the command given in the project.
/// `$DATA` is the site's folder.
const Case = struct { settings: ?[]const u8 = null, command: []const u8 };

const known = "0123456789abcdef0123456789abcdef";

const cases = [_]Case{
    // Which data.
    .{ .command = "failures --data=" },
    .{ .command = "failures ." },
    .{ .command = "failures $DATA/site.db" },
    .{ .command = "failures gone.failures" },
    .{ .command = "failures .framework" },
    .{ .command = "start --address=127.0.0.1 --port=0 --data=$DATA/gone" },
    .{ .command = "start --address=127.0.0.1 --port=0 --data=$DATA/site.db" },
    .{ .command = "start --data=$DATA" },
    // Which failure.
    .{ .command = "failures two.failures zzzzzzzz" },
    .{ .command = "failures two.failures 0123" },
    .{ .command = "failures two.failures 01234567" },
    .{ .command = "failures two.failures ffffffff" },
    .{ .command = "failures --call=2 two.failures" },
    .{ .command = "failures --call=2 one.failures " ++ known },
    .{ .command = "failures one.failures " ++ known },
    // An export.
    .{ .command = "failures --export=a.failures --export-text=b.json one.failures 01234567" },
    .{ .command = "failures --export=none/a.failures one.failures 01234567" },
    .{ .command = "failures --export=one.failures one.failures 01234567" },
    .{ .command = "failures --export-text=none/b.json one.failures 01234567" },
    // Replay.
    .{ .command = "replay one.failures" },
    .{ .command = "replay --handlers=false two.failures" },
    .{ .command = "replay --handlers=false empty.failures" },
    .{ .command = "replay --handlers=false .framework" },
    .{ .command = "replay --handlers=false gone.json" },
    .{ .command = "replay --handlers=false texts" },
    .{ .command = "replay --handlers=false texts 01234567" },
    .{ .command = "replay --handlers=false --all one.failures 01234567" },
    .{ .command = "replay --handlers=false --all one.failures" },
    .{ .command = "replay --handlers=false bad.json" },
    // A trace.
    .{ .command = "trace" },
    .{ .command = "trace trace.txt" },
    .{ .command = "trace gone.json" },
    .{ .command = "trace bad.json" },
    .{ .command = "trace --port=1 --seconds=1 bad.json" },
    .{ .command = "trace --port=0 --seconds=1" },
    .{ .command = "trace --port=1 --seconds=0" },
    .{ .command = "trace --port=1 --seconds=1" },
    // A start's flags.
    .{ .command = "start --development --data=$DATA --trace" },
    .{ .command = "start --development --data=$DATA --trace-max=1mb" },
    .{ .command = "start --development --data=$DATA --trace --trace-max=1" },
    .{ .command = "start --development --data=$DATA --workers=1000" },
    .{ .command = "start --development --data=$DATA --address=localhost" },
    .{ .command = "start --development --data=$DATA --address=192.0.2.1" },
    .{ .command = "start --development --data=$DATA --port=x" },
    .{ .command = "start --development --data=$DATA --prot=1" },
    .{ .command = "start --development --data" },
    // What a trial runs. This project has no cron and no worker: the
    // ones with names are refused in the project's own test.
    .{ .command = "start --development --data=$DATA --run=" },
    .{ .command = "start --development --data=$DATA --run=send_code" },
    .{ .command = "start --development --data=$DATA --run=,send_code" },
    // The project's settings.
    .{ .settings = "failures_max = many", .command = "start --development --data=$DATA" },
    .{ .settings = "failures_max", .command = "failures" },
    .{ .settings = "failures_max =", .command = "failures" },
    .{ .settings = "data = a\ndata = b", .command = "failures" },
    .{ .settings = "dta = a", .command = "failures" },
    .{ .settings = "colour = a", .command = "failures" },
    // A command that is not there, and one that is not there any more.
    .{ .command = "strat" },
    .{ .command = "backup --data=$DATA" },
    .{ .command = "backup --data=$DATA $DATA" },
    .{ .command = "backup --data=$DATA/gone a.db" },
    // Nothing says for the operator what a database that is put back is.
    .{ .command = "restore --data=$DATA a.db" },
    .{ .command = "restore --as=copy --data=$DATA a.db" },
    // A text that cannot know the word writes it so. Pasted as it is, a
    // shell stops at `<` and `|`; quoted, the command refuses it, and a
    // shell that found a file named `site` leaves `--as=` with no word.
    .{ .command = "restore --as=<site|trial> --data=$DATA a.db" },
    .{ .command = "restore --as= --data=$DATA a.db" },
};

const golden_path = "src/testdata/command_errors.txt";

test "errors: what the server's commands refuse with is the golden file" {
    var site: Site = undefined;
    try site.init(null);
    defer site.deinit();

    const arena = site.arena();
    try site.settings("");
    const dir = site.project.?.dir;
    const whole = comptime std.fmt.parseInt(u128, known, 16) catch unreachable;
    try record_write(&site, "one.failures", &.{whole});
    try record_write(&site, "two.failures", &.{ whole, whole + 1 });
    try record_write(&site, "empty.failures", &.{});
    try dir.makeDir("texts");
    try dir.writeFile(.{ .sub_path = "bad.json", .data = "{\"no\": 1}\n" });

    var said: std.ArrayListUnmanaged(u8) = .empty;
    for (cases) |case| {
        try site.settings(if (case.settings) |line|
            try std.fmt.allocPrint(arena, "{s}\n", .{line})
        else
            "");
        if (case.settings) |line| try said.writer(arena).print("# .framework: {s}\n", .{line});
        try said.writer(arena).print("$ kissly {s}\n", .{case.command});
        const command = try std.mem.replaceOwned(u8, arena, case.command, "$DATA", site.folder);
        var words = std.ArrayList([]const u8).init(arena);
        var split = std.mem.tokenizeScalar(u8, command, ' ');
        while (split.next()) |word| try words.append(word);
        const result = try std.process.Child.run(.{
            .allocator = arena,
            .argv = try std.mem.concat(arena, []const u8, &.{
                &.{ "timeout", "20" }, try site.command(words.items),
            }),
            .env_map = &site.env,
        });
        errdefer std.debug.print("{s}{s}{s}", .{ said.items, result.stdout, result.stderr });
        try testing.expect(result.term == .Exited);
        try testing.expect(result.term.Exited != 124);
        const text = try std.mem.concat(arena, u8, &.{ result.stdout, result.stderr });
        const project = try dir.realpathAlloc(arena, ".");
        const folder = try std.mem.replaceOwned(u8, arena, text, site.folder, "$DATA");
        const masked = try std.mem.replaceOwned(u8, arena, folder, project, "$PROJECT");
        try said.appendSlice(arena, masked);
        try said.writer(arena).print("exit {d}\n\n", .{result.term.Exited});
    }
    // To write the file again after a wording is changed on purpose, and
    // read its diff: SNAP_UPDATE=1.
    if (std.process.hasEnvVarConstant("SNAP_UPDATE")) {
        return std.fs.cwd().writeFile(.{ .sub_path = golden_path, .data = said.items });
    }
    try testing.expectEqualStrings(@embedFile("testdata/command_errors.txt"), said.items);
}
