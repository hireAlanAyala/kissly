//! `kissly benchmark` says `SLOWER`, and of the right action, end to
//! end (`zig build test-project`): the example shop committed, then one
//! action's handle given far more work, and the folder held against the
//! commit.
//!
//! The plant is large, so that the test does not need a quiet machine:
//! `list_products` answers in about a tenth of a millisecond, and the
//! loop planted in it takes a millisecond or two. Three rounds say
//! `SLOWER` of what is near twice as slow at the least
//! (`benchmark_verdict.zig`, `separation_min`); this is many times.
//!
//! The program sends one request after the other, so each request's
//! time is its action's own. `get_product`, which is not touched, is
//! asked as often: it is never the one called slower. The reads' rate
//! is of both actions' requests, and falls with the planted one.
//!
//! The rate is `SLOWER` too, but for one case that no size of plant
//! takes away: on a machine with no processor idle a rate is `at least`
//! (the server may do more), and a figure that is at least is not held
//! against another. Seen with a load of 47 on 28 processors, while the
//! table still named the action. The test then asks for that line, and
//! for nothing else: the rule itself is held by the rates' own tests.
//!
//! How many requests: a verdict takes 1,000 of an action in a round.

const std = @import("std");
const assert = std.debug.assert;

const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const program_name = "benchmark-reads.mjs";

const program =
    \\const at = "http://" + process.env.ADDRESS;
    \\for (let turn = 0; turn < 1200; turn++) {
    \\  await (await fetch(at + "/products")).text();
    \\  await (await fetch(at + "/products/" + "ab".repeat(16))).text();
    \\}
    \\
;

const handler_path = "src/list_products.ts";
const handle_before = "export function handle(_ctx: HandleContext): string {\n  return \"ok\";\n}";

/// The same answer, after a millisecond or two of work, which every
/// request of every round pays. Of two sizes tried (2026-12-31): over
/// three times this passed the test's ten minutes on GitHub's machines;
/// a third of it was `cannot say` on a machine with a load of 47.
const handle_planted = "export function handle(_ctx: HandleContext): string {\n" ++
    "  let sum = 0;\n" ++
    "  for (let index = 0; index < 1200000; index++) sum += Math.sqrt(index);\n" ++
    "  return sum > 0 ? \"ok\" : \"ok\";\n" ++
    "}";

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

fn starts(said: []const u8, start: []const u8) bool {
    var lines = std.mem.splitScalar(u8, said, '\n');
    // Bounded by what the command said.
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, start)) return true;
    }
    return false;
}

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
            project_tests.cli_exe, "benchmark",    "--against=HEAD", "--rows=none",
            "--rounds=3",          "--slower=50%", "--",             "node",
            program_name,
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
    // The table names the action that was changed, and not the other.
    try std.testing.expect(starts(said, "SLOWER      list_products "));
    // Named because it is slower by itself too (the second attack, A1):
    // its own requests of the last round, sent again with no other
    // action's between, on a fresh copy.
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "list_products is slower in " ++
        "your program: its requests are timed by themselves\n") != null);
    try std.testing.expect(!starts(said, "SLOWER      get_product "));
    try std.testing.expect(!starts(said, "faster "));
    // The reads' rate is slower with it, where the machine let a rate
    // be more than `at least`.
    if (starts(said, "cannot say  reads     at least ")) {
        try std.testing.expect(std.mem.indexOf(u8, said, ": a figure that is at least is not " ++
            "held against another\n") != null);
        try std.testing.expect(std.mem.endsWith(u8, said, "\nSlower than --slower=50%: " ++
            "list_products. Exit 1.\n"));
    } else {
        try std.testing.expect(starts(said, "SLOWER      reads     "));
        try std.testing.expect(std.mem.endsWith(u8, said, "\nSlower than --slower=50%: " ++
            "list_products, reads. Exit 1.\n"));
    }
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
}
