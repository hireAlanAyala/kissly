//! `kissly benchmark` of a folder against its last commit, end to end
//! (`zig build test-project`): the example shop committed, then one
//! action's handle given far more work, and the folder held against the
//! commit.
//!
//! That the command runs, judges each action and the reads, and ends as
//! its table says is held here; which verdict it gives is not. That is
//! the machine's of that minute: three rounds of a test beside other
//! tests were `cannot say` of a tenfold slowdown on GitHub's machines
//! (2026-12-31). The verdicts are held with fixed numbers where they are
//! given: `benchmark_verdict.zig` ("a planted slowdown in three rounds")
//! and `benchmark_rates.zig`.
//!
//! The work is planted all the same: the command then has two versions
//! that differ, and on most machines it takes the way of `SLOWER`, which
//! sends the action's requests again by themselves.
//!
//! How many requests: a verdict takes 1,000 of an action in a round.

const std = @import("std");
const assert = std.debug.assert;

const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const program_name = "benchmark-reads.mjs";

const program =
    \\const at = "http://" + process.env.ADDRESS;
    \\for (let turn = 0; turn < 1050; turn++) {
    \\  await (await fetch(at + "/products")).text();
    \\  await (await fetch(at + "/products/" + "ab".repeat(16))).text();
    \\}
    \\
;

const handler_path = "src/list_products.ts";
const handle_before = "export function handle(_ctx: HandleContext): string {\n  return \"ok\";\n}";

/// The same answer, after a third of a millisecond or so of work: a few
/// times what the action takes. More only makes each of the rounds longer.
const handle_planted = "export function handle(_ctx: HandleContext): string {\n" ++
    "  let sum = 0;\n" ++
    "  for (let index = 0; index < 300000; index++) sum += Math.sqrt(index);\n" ++
    "  return sum > 0 ? \"ok\" : \"ok\";\n" ++
    "}";

/// Run `$1` with the rest as a copy whose file is gone when it starts, as
/// after an update of Kissly during a benchmark: the earlier version is
/// still built, and by the program that measures it.
const script_replaced = "set -e; cp \"$1\" replaced-program; exec 3<replaced-program; " ++
    "rm replaced-program; shift; exec /proc/self/fd/3 \"$@\"";

fn git(shell: *Shell, project: []const u8, arguments: []const []const u8) !void {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    const arena = shell.arena.allocator();
    try argv.appendSlice(arena, &.{
        "git", "-c", "user.name=test", "-c", "user.email=test@example.com",
    });
    try argv.appendSlice(arena, arguments);
    // The gates run their tests under an index of their own.
    var env = try std.process.getEnvMap(arena);
    env.remove("GIT_INDEX_FILE");
    const result = try std.process.Child.run(.{
        .allocator = arena,
        .argv = argv.items,
        .cwd = project,
        .env_map = &env,
        .max_output_bytes = 1024 * 1024,
    });
    errdefer std.debug.print("\ngit said:\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);
}

/// The one line of the table for `name`, an action or a rate, with its
/// verdict: whether that is `SLOWER`.
fn judged_slower(said: []const u8, name: []const u8) !bool {
    errdefer std.debug.print("\nno verdict of {s}, or two\n", .{name});
    var found: ?bool = null;
    var lines = std.mem.splitScalar(u8, said, '\n');
    // Bounded by what the command said.
    while (lines.next()) |line| {
        for (verdict_words) |word| {
            if (!std.mem.startsWith(u8, line, word)) continue;
            if (!std.mem.startsWith(u8, line[word.len..], name)) continue;
            if (found != null) return error.VerdictTwice;
            found = std.mem.startsWith(u8, word, "SLOWER");
        }
    }
    return found orelse error.VerdictMissing;
}

/// What a line of the table begins with: the four verdicts, each to the
/// width of the column (`benchmark_verdict.zig`, `verdict_width`).
const verdict_words = [_][]const u8{
    "SLOWER      ", "faster      ", "the same    ", "cannot say  ",
};

/// What a build leaves for `kissly dev` to serve: every file of
/// `framework/` by name, size and time written, in one number whatever
/// their order. Not the benchmark's own folder, and not Kissly's package
/// and guide, which every command writes again, each file renamed over
/// the old one, the same bytes from the same program (`package_write`),
/// nor the empty files the commands lock each other out with. `said`:
/// each file counted is printed.
fn served_files(dir: std.fs.Dir, said: bool) !u64 {
    var framework = try dir.openDir("framework", .{ .iterate = true });
    defer framework.close();

    var walker = try framework.walk(std.testing.allocator);
    defer walker.deinit();

    var all: u64 = 0;
    // Bounded by the files of a build.
    while (try walker.next()) |entry| {
        const own = [_][]const u8{ "benchmark", "node" ++ std.fs.path.sep_str, "guide" };
        const skipped = for (own) |prefix| {
            if (std.mem.startsWith(u8, entry.path, prefix)) break true;
        } else false;
        if (skipped or std.mem.endsWith(u8, entry.path, ".lock")) continue;
        if (said) std.debug.print("framework/{s}\n", .{entry.path});
        if (entry.kind != .file) continue;
        const stat = try framework.statFile(entry.path);
        var hash = std.hash.Wyhash.init(0);
        hash.update(entry.path);
        hash.update(std.mem.asBytes(&stat.size));
        hash.update(std.mem.asBytes(&stat.mtime));
        all ^= hash.final();
    }
    return all;
}

pub fn check(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const arena = shell.arena.allocator();
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = program_name, .data = program });
    try git(shell, project, &.{ "init", "--quiet" });
    try git(shell, project, &.{ "add", "." });
    try git(shell, project, &.{ "commit", "--quiet", "-m", "the shop" });

    const handler = try dir.readFileAlloc(arena, handler_path, 1024 * 1024);
    try std.testing.expectEqual(1, std.mem.count(u8, handler, handle_before));
    const planted = try std.mem.replaceOwned(u8, arena, handler, handle_before, handle_planted);
    try dir.writeFile(.{ .sub_path = handler_path, .data = planted });

    const served_before = try served_files(dir, false);
    const result = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{
            "sh",        "-c",             script_replaced, "sh",         project_tests.cli_exe,
            "benchmark", "--against=HEAD", "--rows=none",   "--rounds=3", "--slower=50%",
            "--",        "node",           program_name,
        },
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 16 * 1024 * 1024,
    });
    const said = result.stdout;
    errdefer std.debug.print("\nbenchmark said:\n{s}{s}\n", .{ said, result.stderr });
    // It built beside the files a `kissly dev` of this folder serves,
    // and wrote none of them (the second attack, A5).
    errdefer _ = served_files(dir, true) catch {};
    try std.testing.expectEqual(served_before, try served_files(dir, false));
    // A verdict of each action and of the reads, and an end that is the
    // table's: 1 and the names of what was slower, or 2 when an action was
    // not judged, or 0. Three rounds say `SLOWER` only of what is over the
    // half that was asked about (`separation_min`).
    const table = std.mem.trimRight(u8, said, "\n");
    const last = table[if (std.mem.lastIndexOfScalar(u8, table, '\n')) |at| at + 1 else 0..];
    var slower: std.ArrayListUnmanaged([]const u8) = .empty;
    for ([_][]const u8{ "get_product ", "list_products ", "reads " }) |name| {
        if (try judged_slower(said, name)) try slower.append(arena, name[0 .. name.len - 1]);
    }
    const exit: u32 = if (slower.items.len > 0)
        1
    else if (std.mem.startsWith(u8, last, "cannot say: "))
        2
    else
        0;
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = @intCast(exit) }, result.term);
    try std.testing.expectEqual(exit == 1, std.mem.startsWith(u8, last, "Slower than "));
    if (exit == 1) {
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(
            arena,
            "Slower than --slower=50%: {s}. Exit 1.",
            .{try std.mem.join(arena, ", ", slower.items)},
        ), last);
    }
}
