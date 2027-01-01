//! Project tests: after a sign-out, Back does not show the private page
//! (`docs/internal/decision-sessions.md`, "Back after signing out").
//!
//! A small project of a private page, a public one, and every way of
//! changing who is signed in, on the built server with the real sidecar,
//! in a real Chromium and a real Firefox, each with its back/forward cache
//! on and off (`packages/client/test/sign_out_page.js`). No browser is a
//! failure. The built server and not `dev`, whose pages keep a request
//! open: a browser may leave such a page out of that cache.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const paths = @import("dte/testing/paths.zig");
const PortHeld = @import("dte/testing/port_held.zig").PortHeld;
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const Action = struct { name: []const u8, source: []const u8 };

const imports =
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "kissly";
    \\import type { PrefetchContext, HandleContext } from "kissly";
    \\
;

const actions = [_]Action{
    .{ .name = "show_private", .source = imports ++
        \\
        \\// [route] .show_private
        \\// match GET /private
        \\export function route(_req: RouteRequest): RouteResult | null {
        \\  return {};
        \\}
        \\
        \\// [prefetch] .show_private
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .show_private
        \\export function handle(ctx: HandleContext): string {
        \\  return ctx.user ? "ok" : "signed_out";
        \\}
        \\
        \\// [render] .show_private
        \\export function render(ctx: RenderContext, page: Page): void {
        \\  let heading = "";
        \\  if (ctx.status === "ok") {
        \\    const ana = ctx.user?.startsWith("a");
        \\    heading = ana ? "SECRET OF ANA" : "SECRET OF BEN";
        \\  }
        \\  if (ctx.status === "signed_out") heading = "Nobody is signed in";
        \\  page.html(`<!DOCTYPE html><html><head><title>Private</title></head><body>
        \\<h1>${heading}</h1><a id="to-public" href="/public">On</a>
        \\<script type="kissly">sig unused = 0;</script></body></html>`, {});
        \\}
        \\
    },
    .{ .name = "show_public", .source = imports ++
        \\
        \\// [route] .show_public
        \\// match GET /public
        \\export function route(_req: RouteRequest): RouteResult | null {
        \\  return {};
        \\}
        \\
        \\// [prefetch] .show_public
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .show_public
        \\export function handle(): string { return "ok"; }
        \\
        \\// [render] .show_public
        \\export function render(_ctx: RenderContext, page: Page): void {
        \\  page.html(`<!DOCTYPE html><html><head><title>Public</title></head><body>
        \\<h1>Public</h1><p id="said"></p>
        \\<form id="form" method="post" action="/sign-out/form"></form>
        \\<script type="kissly">sig unused = 0;</script></body></html>`, {});
        \\}
        \\
    },
    .{ .name = "sign_in", .source = imports ++
        \\
        \\// [route] .sign_in
        \\// match POST /sign-in
        \\export function route(req: RouteRequest): RouteResult | null {
        \\  return { data: { user: String(JSON.parse(req.body).user) } };
        \\}
        \\
        \\// [prefetch] .sign_in
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .sign_in
        \\export function handle(ctx: HandleContext) {
        \\  return { status: "ok", session: { signIn: ctx.data.user } };
        \\}
        \\
        \\// [render] .sign_in
        \\export function render(_ctx: RenderContext, page: Page): void {
        \\  page.html(`<p id="said">signed in</p>`, {});
        \\}
        \\
    },
    .{ .name = "sign_out", .source = imports ++
        \\
        \\// [route] .sign_out
        \\// match POST /sign-out
        \\export function route(_req: RouteRequest): RouteResult | null {
        \\  return {};
        \\}
        \\
        \\// [prefetch] .sign_out
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .sign_out
        \\export function handle(_ctx: HandleContext) {
        \\  return { status: "ok", session: "signOut" };
        \\}
        \\
        \\// [render] .sign_out
        \\export function render(_ctx: RenderContext, page: Page): void {
        \\  page.html(`<p id="said">signed out</p>`, {});
        \\}
        \\
    },
    .{ .name = "sign_out_form", .source = imports ++
        \\
        \\// [route] .sign_out_form
        \\// match POST /sign-out/form
        \\export function route(_req: RouteRequest): RouteResult | null {
        \\  return {};
        \\}
        \\
        \\// [prefetch] .sign_out_form
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .sign_out_form
        \\export function handle(_ctx: HandleContext) {
        \\  return { status: "ok", session: "signOut" };
        \\}
        \\
        \\// [render] .sign_out_form
        \\export function render(_ctx: RenderContext, page: Page): void {
        \\  page.html(`<!DOCTYPE html><html><head><title>Out</title></head><body>
        \\<h1>Signed out</h1></body></html>`, {});
        \\}
        \\
    },
    .{ .name = "sign_out_everywhere", .source = imports ++
        \\
        \\// [route] .sign_out_everywhere
        \\// match POST /sign-out/everywhere
        \\export function route(_req: RouteRequest): RouteResult | null {
        \\  return {};
        \\}
        \\
        \\// [prefetch] .sign_out_everywhere
        \\export function prefetch() { return {}; }
        \\
        \\// [handle] .sign_out_everywhere
        \\export function handle(ctx: HandleContext) {
        \\  if (!ctx.user) return "nobody";
        \\  return { status: "ok", session: { revoke: ctx.user } };
        \\}
        \\
        \\// [render] .sign_out_everywhere
        \\export function render(ctx: RenderContext, page: Page): void {
        \\  if (ctx.status === "nobody") page.html(`<p id="said">nobody</p>`, {});
        \\  if (ctx.status === "ok") page.html(`<p id="said">signed out everywhere</p>`, {});
        \\}
        \\
    },
};

test "sessions: after a sign-out, Back does not show the private page, in two browsers" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    inline for (actions) |action| {
        const sub_path = "src/" ++ action.name ++ ".ts";
        try dir.writeFile(.{ .sub_path = sub_path, .data = action.source });
    }
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
        try dir.makeDir("built");
    }

    var held = try PortHeld.take();
    defer held.release();
    defer paths.shared_memory_remove(held.port);

    var server = try ProjectServer.start_built(shell, project, held.port);
    defer server.stop();

    try server.wait_until_serving();
    assert(server.port == held.port);

    const base = try shell.fmt("http://127.0.0.1:{d}", .{server.port});
    for ([_][]const u8{ "chromium", "firefox" }) |browser| {
        try shell.exec("node packages/client/test/sign_out_page.js {base} --browser={browser}", .{
            .base = base,
            .browser = browser,
        });
    }
}
