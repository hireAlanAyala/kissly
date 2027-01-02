//! Project tests: a project whose tables break a rule
//! (`dte/tables_check.zig`) starts nothing, and is refused where it is built.
//!
//! The build refuses a developer's mistake at its line, so no source makes
//! such tables: only a fault of the framework does. It is planted between the
//! two: the compiler the CLI is given is a script, which breaks the project
//! file the scan just wrote, while a file says that it is to, and then is
//! Zig's compiler.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in its
//! binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const server_arguments = @import("server_arguments.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

/// What is broken: the checksum of the operations, which every project has.
/// A sentence of `check_registry`.
const compiler_source =
    \\#!/bin/sh
    \\if [ -e "{s}" ]; then
    \\  for argument in "$@"; do
    \\    case "$argument" in
    \\      -Dproject=*) sed -i \
    \\        's/^pub const registry_checksum: u32 = .*/pub const registry_checksum: u32 = 1;/' \
    \\        "${{argument#-Dproject=}}" ;;
    \\    esac
    \\  done
    \\fi
    \\exec "{s}" "$@"
    \\
;
const sentence = "the project's tables are refused: registry_checksum is 0x00000001, and ";

/// The script, and the file that says it breaks the tables.
const Compiler = struct {
    path: []const u8,
    breaks: []const u8,

    fn make(shell: *Shell, project: []const u8) !Compiler {
        const compiler: Compiler = .{
            .path = try shell.fmt("{s}/compiler.sh", .{project}),
            .breaks = try shell.fmt("{s}/breaks", .{project}),
        };
        try std.fs.cwd().writeFile(.{
            .sub_path = compiler.path,
            .data = try shell.fmt(compiler_source, .{ compiler.breaks, project_tests.zig_exe }),
            .flags = .{ .mode = 0o755 },
        });
        try shell.env.put("KISSLY_ZIG", compiler.path);
        try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
        return compiler;
    }

    fn breaks_set(compiler: *const Compiler, breaks: bool) !void {
        if (breaks) {
            try std.fs.cwd().writeFile(.{ .sub_path = compiler.breaks, .data = "" });
        } else try std.fs.cwd().deleteFile(compiler.breaks);
    }
};

/// How `benchmark` ends with every refusal (`exit_refused` of
/// `benchmark_command.zig`, which would bring the tests of the server's files
/// into this binary).
const benchmark_exit_refused = 2;

/// A command of the CLI, or a program it built, ends with `exit` and says
/// the rule that is broken.
fn refused_expect(
    shell: *Shell,
    argv: []const []const u8,
    exit: u8,
    said: []const u8,
) !void {
    const result = try std.process.Child.run(.{
        .allocator = shell.arena.allocator(),
        .argv = argv,
        .env_map = &shell.env,
        .cwd_dir = shell.cwd,
        .max_output_bytes = 16 * 1024 * 1024,
    });
    errdefer std.debug.print("{s}: {any}\n{s}\n{s}\n", .{
        argv, result.term, result.stdout, result.stderr,
    });
    try std.testing.expectEqual(std.process.Child.Term{ .Exited = exit }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, said) != null);
}

test "scaffolded project: tables that break a rule are refused by build, and by every command" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    const compiler = try Compiler.make(shell, project);
    try shell.pushd(project);
    defer shell.popd();

    const cli = project_tests.cli_exe;
    try shell.exec("{cli} build", .{ .cli = cli });
    const server = "framework/bin/server";
    const built = try shell.cwd.statFile(server);

    // The compiler refuses, in the sentence of the server's start, and the
    // server that was built before stays.
    try compiler.breaks_set(true);
    try refused_expect(shell, &.{ cli, "build" }, 1, "error: " ++ sentence);
    const kept = try shell.cwd.statFile(server);
    try std.testing.expectEqual(built.inode, kept.inode);
    try std.testing.expectEqual(built.mtime, kept.mtime);
    // The server `benchmark` measures is built as the one that ships is.
    try refused_expect(shell, &.{
        cli, "benchmark", "--against=none", "--rows=none", "--rounds=3", "--", "true",
    }, benchmark_exit_refused, "error: " ++ sentence);

    // `dev` starts its server to be told, and the programs of `check` and
    // `repl` are started here too.
    const said = "error[tables_refused]: " ++ sentence;
    try refused_dev_expect(shell, cli, said);
    try shell.cwd.makePath("tests");
    try shell.cwd.writeFile(.{
        .sub_path = "tests/home.test",
        .data = "test: the home page opens\nann GET /\n    -> list_items ok\n",
    });
    try refused_expect(shell, &.{ cli, "check" }, 1, said);
    try refused_expect(shell, &.{ cli, "repl", "empty" }, 1, said);

    // Every command of the server itself, whichever program passes it on.
    const dev_server = try shell.fmt("{s}/framework/dev/bin/server", .{project});
    for ([_][]const []const u8{
        &.{ "create", "--data=made" },
        &.{ "start", "--data=made", "--development" },
        &.{ "trace", "--port=1", "--seconds=1" },
        &.{"reset"},
        &.{ "backup", "--data=made", "kept.backup" },
        &.{ "restore", "--data=made", "--as=trial", "kept.backup" },
        &.{"failures"},
        &.{ "replay", "00000000" },
        &.{server_arguments.tables_check},
    }) |command| {
        const argv = try std.mem.concat(shell.arena.allocator(), []const u8, &.{
            &.{dev_server}, command,
        });
        try refused_expect(shell, argv, 1, said);
    }
    // Every command there is was asked: one that is added is added here.
    comptime assert(@typeInfo(server_arguments.Command).@"union".fields.len == 8);
    try std.testing.expectError(error.FileNotFound, shell.cwd.access("made", .{}));
}

/// `dev` whose first server is refused goes on without one, and waits for a
/// save; here it is told to end as soon as it waits.
fn refused_dev_expect(shell: *Shell, cli: []const u8, said: []const u8) !void {
    const dev = try shell.exec_raw(
        "{cli} dev --port=0 --timeout=1",
        .{ .cli = cli },
    );
    errdefer std.debug.print("{s}\n{s}\n", .{ dev.stdout, dev.stderr });
    try std.testing.expect(std.mem.indexOf(u8, dev.stderr, said) != null);
    try std.testing.expect(std.mem.indexOf(u8, dev.stderr, "[server]  did not start") != null);
    try std.testing.expect(std.mem.indexOf(u8, dev.stdout, "listening on") == null);
}

const count_source =
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "kissly";
    \\import type { PrefetchContext, PrefetchDb } from "kissly";
    \\
    \\// [route] .show_count
    \\// match GET /planted-count
    \\export function route(_req: RouteRequest): RouteResult | null {
    \\  return { data: {} };
    \\}
    \\
    \\// [prefetch] .show_count
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { count: db.query("SELECT COUNT(*) AS items FROM items", []) };
    \\}
    \\
    \\// [handle] .show_count
    \\export function handle(): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .show_count
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html("<p>Counted</p>", {});
    \\}
    \\
;

test "scaffolded project: a save of dev's whose tables are refused leaves the old server serving" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    const compiler = try Compiler.make(shell, project);
    try shell.env.put("DEV_ZIG", compiler.path);
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();
    errdefer std.debug.print("{s}\n", .{dev.log_read() catch "no log"});

    try dev.wait_until_serving();
    try dev.wait_until_body(.GET, "/", "No items yet");
    const server = (try dev.dev_server_pid()).?;

    // A new action compiles a server, and its tables are refused.
    try compiler.breaks_set(true);
    try dir.writeFile(.{ .sub_path = "src/show_count.ts", .data = count_source });
    try dev.wait_until_log_count("build failed — still running the previous build", 1);
    const log_refused = try dev.log_read();
    try std.testing.expect(
        std.mem.indexOf(u8, log_refused, "error[tables_refused]: " ++ sentence) != null,
    );
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
    try dev.wait_until_body(.GET, "/", "No items yet");

    // The next save is good, and its server takes the other's place.
    try compiler.breaks_set(false);
    try dir.writeFile(.{ .sub_path = "src/show_count.ts", .data = count_source ++ "\n" });
    try dev.wait_until_body(.GET, "/planted-count", "Counted");
    try std.testing.expect(server != (try dev.dev_server_pid()).?);
}
