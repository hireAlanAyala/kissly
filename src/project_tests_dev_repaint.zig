//! Project tests: `kissly dev` draws the open pages again after each save
//! (`packages/client/src/repaint.js`, `dte/server_changes.zig`,
//! `dte/server_dev_files.zig`), and a shipped site holds none of it.
//!
//! The first saves files under a real `dev`, with a page open in a real
//! browser (`packages/client/test/dev_repaint_page.js`), and holds the
//! server to one process throughout: neither a handler's body, nor a
//! stylesheet, nor the page's own code compiles it. Then a save that does
//! compile it, while pages of the server before are asked for.
//!
//! The second looks for all of it in a built site and must find nothing: in
//! its files, and in what its server answers, started as a deployment
//! starts it and with `--development`.
//!
//! Imported by `project_tests.zig`: it uses its helpers, and so is in its
//! binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const paths = @import("dte/testing/paths.zig");
const project_tests = @import("project_tests.zig");
const project_tests_client = @import("project_tests_client.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const stylesheet = "h1 { color: rgb(1, 1, 1); }\n";
const stylesheet_link = "<link rel=\"stylesheet\" href=\"/assets/css/site.css\">";

/// A page with a form that the browser sends by itself: nothing in it is
/// the engine's.
const plain_source =
    \\import type { RouteRequest, RouteResult, HandleContext, RenderContext, Page } from "kissly";
    \\
    \\// [route] .plain
    \\// match GET /plain
    \\export function route(_req: RouteRequest): RouteResult | null {
    \\  return {};
    \\}
    \\
    \\// [prefetch] .plain
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .plain
    \\export function handle(_ctx: HandleContext): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .plain
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html(`<!DOCTYPE html><html><head><title>Plain</title></head><body><h1>Plain</h1>
    \\<form method="post" action="/plain"><button id="send">Send</button></form></body></html>`, {});
    \\}
    \\
;

/// What the form is sent to: an item more each time it arrives.
const plain_send_source =
    \\import type {
    \\  RouteRequest, RouteResult, HandleContext, WriteDb, RenderContext, Page,
    \\} from "kissly";
    \\
    \\// [route] .plain_send
    \\// match POST /plain
    \\export function route(_req: RouteRequest): RouteResult | null {
    \\  return {};
    \\}
    \\
    \\// [prefetch] .plain_send
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .plain_send
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(
    \\    "INSERT INTO items (id, name, created_at) VALUES (?1, ?2, ?3)",
    \\    [ctx.random.id("item"), "By a form", ctx.now], {},
    \\  );
    \\  return "ok";
    \\}
    \\
    \\// [render] .plain_send
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.html(`<!DOCTYPE html><html><head><title>Sent</title></head><body><h1>Sent</h1>
    \\</body></html>`, {});
    \\}
    \\
;

/// The scaffold, its page with a stylesheet of the project's.
fn project_styled(shell: *Shell) ![]const u8 {
    const project = try project_tests.project_new(shell);
    errdefer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.makePath("assets/css");
    try dir.writeFile(.{ .sub_path = "assets/css/site.css", .data = stylesheet });
    try project_tests.handler_edit(
        shell,
        dir,
        "src/list_items.ts",
        "<title>Items</title>",
        "<title>Items</title>" ++ stylesheet_link,
    );
    return project;
}

/// The words of the repaint that a file of the build's or a server can
/// hold: the question and the element (`engine-development`, the box that
/// says what is wrong in development, is another), and the directory that
/// `dev`'s server reads.
const traces = [_][]const u8{
    "engine-dev?",
    "engine-dev\"",
    "engine-dev'",
    "engine-places",
    "page_places",
    // As it is declared: a server's debug names have the bare word.
    "pub const development_assets",
    "pub const development_engine",
    "development_build",
    "framework/assets",
};

/// What the build makes of this project alone. The server is not among them:
/// every server holds the code, and the project's tables, which are of the
/// second file, say whether it does anything.
const files_generated = [_][]const u8{
    "framework/client.generated.js",
    "framework/project.generated.zig",
};

/// How many of `files` hold any of `traces`.
fn traces_count(shell: *Shell, dir: std.fs.Dir, files: []const []const u8) !u32 {
    const arena = shell.arena.allocator();
    var count: u32 = 0;
    for (files) |path| {
        const bytes = try dir.readFileAlloc(arena, path, 1 << 30);
        defer arena.free(bytes);

        for (traces) |trace| {
            if (std.mem.indexOf(u8, bytes, trace) == null) continue;
            std.debug.print("{s} holds {s}\n", .{ path, trace });
            count += 1;
            break;
        }
    }
    return count;
}

test "scaffolded project: dev draws the open page again after a save, and compiles nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_styled(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    {
        var dir = try std.fs.openDirAbsolute(project, .{});
        defer dir.close();

        try dir.writeFile(.{ .sub_path = "src/plain.ts", .data = plain_source });
        try dir.writeFile(.{ .sub_path = "src/plain_send.ts", .data = plain_send_source });
    }
    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const server = (try dev.dev_server_pid()).?;
    {
        // Pair: what a built site's files are searched for is in `dev`'s.
        var dir = try std.fs.openDirAbsolute(project, .{});
        defer dir.close();

        const binary = try shell.fmt("/proc/{d}/exe", .{server});
        const files = files_generated ++ .{binary};
        try std.testing.expectEqual(@as(u32, 3), try traces_count(shell, dir, &files));
    }
    // A loopback name: the browser gives its tabs locks there.
    try shell.exec("node packages/client/test/dev_repaint_page.js {base} {project}", .{
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
        .project = project,
    });
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
    try shell.exec("node packages/client/test/dev_repaint_page.js {base} {project} compiled", .{
        .base = try shell.fmt("http://localhost:{d}", .{dev.port}),
        .project = project,
    });
    try std.testing.expect(server != (try dev.dev_server_pid()).?);
}

test "scaffolded project: a built site is told nothing of dev's repaint, and answers as if none" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_styled(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
    }
    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try std.testing.expectEqual(@as(u32, 0), try traces_count(shell, dir, &files_generated));

    // The server needs none of the files the build left beside it.
    try dir.deleteTree("framework/assets");
    const data = try shell.fmt("{s}-data", .{project});
    defer std.fs.cwd().deleteTree(data) catch {};

    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} create --data={data}", .{
            .cli = project_tests.cli_exe,
            .data = data,
        });
    }
    for ([_]bool{ false, true }) |development| {
        var server = if (development)
            try ProjectServer.start_built(shell, project, 0)
        else
            try ProjectServer.start_built_site(shell, project, data);
        defer server.stop();
        defer paths.shared_memory_remove(server.port);

        try server.wait_until_body(.GET, "/", "<h1>Items</h1>");
        try site_check(shell, server.port);
    }
}

fn site_check(shell: *Shell, port: u16) !void {
    const page = try get(shell, port, "/", "");
    try std.testing.expect(std.mem.indexOf(u8, page.body, "engine-answer") != null);
    try std.testing.expect(std.mem.indexOf(u8, page.body, "engine-dev") == null);

    // The question is answered as an address that no route has, byte for
    // byte, whoever asks.
    const unknown = try get(shell, port, "/engine-abc?seen=none", "");
    try std.testing.expect(std.mem.indexOf(u8, unknown.head, "text/plain") != null);
    for ([_][]const u8{
        "/engine-dev",
        "/engine-dev?seen=none",
        "/engine-dev?seen=x",
        "/engine-dev?seen=0000000000000001-0000000000000001",
    }) |path| {
        for ([_][]const u8{ "", "Sec-Fetch-Site: same-origin\r\n" }) |header| {
            const answer = try get(shell, port, path, header);
            try std.testing.expectEqualStrings(unknown.head, answer.head);
            try std.testing.expectEqualStrings(unknown.body, answer.body);
        }
    }

    // The stylesheet is in the server.
    const before = "href=\"/assets/css/site.";
    const at = std.mem.indexOf(u8, page.body, before) orelse return error.TestUnexpectedResult;
    const path = std.mem.sliceTo(page.body[at + "href=\"".len ..], '"');
    const sheet = try get(shell, port, path, "");
    try std.testing.expectEqualStrings(stylesheet, sheet.body);
}

fn get(
    shell: *Shell,
    port: u16,
    path: []const u8,
    header: []const u8,
) !project_tests_client.Exchange {
    return project_tests_client.http_exchange(shell, port, try shell.fmt(
        "GET {s} HTTP/1.1\r\nHost: 127.0.0.1\r\n{s}Connection: close\r\n\r\n",
        .{ path, header },
    ));
}

test "scaffolded project: dev compiles nothing for a function or an action's file renamed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = "src/plain.ts", .data = plain_source });

    var dev = try ProjectServer.start(shell, project);
    defer dev.stop();

    try dev.wait_until_serving();
    const server = (try dev.dev_server_pid()).?;
    const Edit = struct { before: []const u8, after: []const u8, shown: []const u8 };
    for ([_]Edit{
        .{ .before = "function render(", .after = "function shown(", .shown = "<h1>Once</h1>" },
        // Back again, and a body with it: each name pairs, in both directions.
        .{ .before = "function shown(", .after = "function render(", .shown = "<h1>Twice</h1>" },
    }, [_][]const u8{ "<h1>Plain</h1>", "<h1>Once</h1>" }, 1..) |edit, shown_before, count| {
        const arena = shell.arena.allocator();
        const source = try dir.readFileAlloc(arena, "src/plain.ts", 64 * 1024);
        const named = try std.mem.replaceOwned(u8, arena, source, edit.before, edit.after);
        assert(!std.mem.eql(u8, source, named));
        const edited = try std.mem.replaceOwned(u8, arena, named, shown_before, edit.shown);
        assert(!std.mem.eql(u8, named, edited));
        try dir.writeFile(.{ .sub_path = "src/plain.ts", .data = edited });
        try dev.wait_until_log_count("rebuilt\n", @intCast(count));
        try dev.wait_until_body(.GET, "/plain", edit.shown);
        try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
    }
    // Before every other file by its name, where it was after them.
    try dir.rename("src/plain.ts", "src/a_page.ts");
    try dev.wait_until_log_count("rebuilt\n", 3);
    try dev.wait_until_body(.GET, "/plain", "<h1>Twice</h1>");
    try std.testing.expectEqual(server, (try dev.dev_server_pid()).?);
    // The handlers that serve are of the last build, and the table names it.
    const manifest = try dir.readFileAlloc(
        shell.arena.allocator(),
        "framework/manifest.json",
        1024 * 1024,
    );
    try std.testing.expect(std.mem.indexOf(u8, manifest, "a_page.ts") != null);
    try std.testing.expect(std.mem.indexOf(u8, manifest, "src/plain.ts") == null);
}
