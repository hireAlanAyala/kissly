//! `kissly benchmark` on a project with a worker and a cron, end to end
//! (`zig build test-project`): the copy its server runs on is a trial, so
//! neither runs, whatever the program asks for.
//!
//! The project is `project_tests.zig`'s: its worker `stamp_item` writes a
//! line to a file of the project at each run, on any database, and its
//! cron `tick_items` adds an item each second. The benchmark's program
//! asks for the worker six times and then waits three of the cron's
//! intervals, and at its end counts the items of the copy it was given.
//! A copy restored as a site would have run both: the file would have
//! six lines more and the copy more than six items. (And the benchmark
//! refuses a server that does not say it is a trial, before the program:
//! `benchmark_round.zig`, `trial_check`.)

const std = @import("std");
const assert = std.debug.assert;

const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

/// How often the program asks for the worker.
const asked = 6;

const program_name = "benchmark-load.mjs";
const rows_name = "benchmark-rows.txt";

/// The developer's program: any program that sends HTTP to `ADDRESS`.
const program =
    \\import { writeFileSync } from "node:fs";
    \\import { DatabaseSync } from "node:sqlite";
    \\const at = "http://" + process.env.ADDRESS;
    \\async function post(path, body) {
    \\  const answer = await fetch(at + path, {
    \\    method: "POST",
    \\    headers: { "content-type": "application/json" },
    \\    body: JSON.stringify(body),
    \\  });
    \\  if (!answer.ok) throw new Error(path + " answered " + answer.status);
    \\  return answer.text();
    \\}
    \\for (let index = 1; index <= 6; index++) {
    \\  const id = index.toString(16).padStart(32, "b");
    \\  await post("/", { id, name: "item " + index });
    \\  await post("/stamp", { id, mode: "plain" });
    \\}
    \\await new Promise((done) => setTimeout(done, 3000));
    \\const database = new DatabaseSync(process.env.DATABASE, { readOnly: true });
    \\const rows = database.prepare("SELECT COUNT(*) AS n FROM items").get().n;
    \\writeFileSync("benchmark-rows.txt", String(rows));
    \\
;

fn worker_runs(shell: *Shell, project: []const u8) !usize {
    const path = try shell.fmt("{s}/worker-runs.log", .{project});
    const arena = shell.arena.allocator();
    const text = std.fs.cwd().readFileAlloc(arena, path, 1 << 20) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return err,
    };
    return std.mem.count(u8, text, "\n");
}

pub fn check(shell: *Shell, project: []const u8) !void {
    assert(std.fs.path.isAbsolute(project));
    const arena = shell.arena.allocator();
    const program_path = try shell.fmt("{s}/{s}", .{ project, program_name });
    const rows_path = try shell.fmt("{s}/{s}", .{ project, rows_name });
    try std.fs.cwd().writeFile(.{ .sub_path = program_path, .data = program });
    defer std.fs.cwd().deleteFile(program_path) catch {};
    defer std.fs.cwd().deleteFile(rows_path) catch {};

    const runs_before = try worker_runs(shell, project);
    const result = try std.process.Child.run(.{
        .allocator = arena,
        .argv = &.{
            project_tests.cli_exe, "benchmark", "--against=none", "--rows=none",
            "--rounds=1",          "--",        "node",           program_name,
        },
        .cwd = project,
        .env_map = &shell.env,
        .max_output_bytes = 16 * 1024 * 1024,
    });
    errdefer std.debug.print("\nbenchmark said:\n{s}{s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, result.term);

    // What it says: the copy was a trial, and each worker asked for was
    // not run.
    for ([_][]const u8{
        "\nrows: empty tables, as a trial: no cron and no worker ran\n",
        "\nworkers not run: 6 stamp_item a round, each told no_answer\n",
        "\nrequest_stamp ",
    }) |said| {
        errdefer std.debug.print("\nnot said: {s}\n", .{said});
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, said) != null);
    }
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\nfailed:") == null);

    // What happened: the worker did not run, and the cron added no item
    // in three of its intervals.
    try std.testing.expectEqual(runs_before, try worker_runs(shell, project));
    const rows = try std.fs.cwd().readFileAlloc(arena, rows_path, 64);
    try std.testing.expectEqualStrings(std.fmt.comptimePrint("{d}", .{asked}), rows);
}
