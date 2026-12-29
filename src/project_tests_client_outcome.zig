//! Project tests: what `await action.x(...)` says of the database.
//!
//! The promise of a call resolves when the action was carried out, and
//! rejects when nothing was changed or nobody knows
//! (`docs/plans/client-light-state.md`, "Calls"). The engine's own tests
//! show each answer read as it should be; here the word is held against
//! the table, on a built server with its real sidecar and a real browser
//! (`packages/client/test/client_outcome_page.js`): a write, one the
//! action refuses, one the schema refuses, one whose handler throws, one
//! that was committed and whose page could not be shown, one whose answer
//! was lost on the way, and one whose server was killed. The server is
//! started as a site's is, without `--development`.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const paths = @import("framework/testing/paths.zig");
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;
const cli_exe = project_tests.cli_exe;
const zig_exe = project_tests.zig_exe;

/// Each button calls with the id and the name of the two boxes. `keep`
/// and `keep_big` say in `said` which way the call went; `leave` catches
/// nothing.
const ledger_source =
    \\import type {
    \\  RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb,
    \\  RenderContext, Page,
    \\} from "tigerweb-node";
    \\
    \\const hex32 = /^[0-9a-f]{32}$/;
    \\
    \\// [route] .show_ledger
    \\// match GET /ledger
    \\export function route(_req: RouteRequest): RouteResult | null {
    \\  return {};
    \\}
    \\
    \\// [prefetch] .show_ledger
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return { ledger: db.query("SELECT count(*) AS total FROM items", []) };
    \\}
    \\
    \\// [handle] .show_ledger
    \\export function handle(ctx: HandleContext): string {
    \\  return "ok";
    \\}
    \\
    \\// [render] .show_ledger
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  page.html(`<!DOCTYPE html><html><head><title>Ledger</title></head><body>
    \\<script type="kissly">sig said = "";
    \\const box = (id) => document.getElementById(id).value;
    \\async function keep() {
    \\  said = "saving";
    \\  try {
    \\    await action.add_row(null, { id: box("id"), name: box("name") });
    \\    said = "done";
    \\  } catch (error) {
    \\    said = error.nothingChanged ? "nothing was changed" : "not known";
    \\  }
    \\}
    \\async function keep_big() {
    \\  said = "saving";
    \\  try {
    \\    await action.add_big(box("id"), {});
    \\    said = "done";
    \\  } catch (error) {
    \\    said = error.nothingChanged ? "nothing was changed" : "not known";
    \\  }
    \\}
    \\async function leave() {
    \\  said = "saving";
    \\  try {
    \\    await action.add_row(null, { id: box("id"), name: box("name") });
    \\    said = "done";
    \\  } finally {
    \\    if (said === "saving") said = "ended";
    \\  }
    \\}</script>
    \\<p id="total">${ctx.prefetched.ledger.total} rows</p>
    \\<p id="last">Nothing yet.</p>
    \\<input id="id"><input id="name">
    \\<button id="keep" onclick="keep()">Keep</button>
    \\<button id="keep-big" onclick="keep_big()">Keep a big one</button>
    \\<button id="leave" onclick="leave()">Leave</button>
    \\<output id="said">{{said}}</output>
    \\</body></html>`, {});
    \\}
    \\
    \\// [route] .add_row
    \\// match POST /rows
    \\export function add_route(req: RouteRequest): RouteResult | null {
    \\  const parsed = JSON.parse(req.body || "{}");
    \\  const id = String(parsed.id || "");
    \\  if (!hex32.test(id)) return null;
    \\  return { id, data: { name: String(parsed.name || "") } };
    \\}
    \\
    \\// [prefetch] .add_row
    \\export function add_prefetch() { return {}; }
    \\
    \\// [handle] .add_row
    \\export function add_handle(ctx: HandleContext, db: WriteDb): string {
    \\  if (ctx.data.name === "") return "no_name";
    \\  if (ctx.data.name === "broken") throw new Error("the shelf is broken");
    \\  // Long enough for the test to kill the server while it runs.
    \\  if (ctx.data.name === "slow") {
    \\    let sum = 0;
    \\    for (let step = 0; step < 3_000_000_000; step++) sum = (sum + step) % 1_000_003;
    \\    if (sum < 0) return "no_name";
    \\  }
    \\  db.execute("INSERT INTO items (id, name) VALUES (?1, ?2)", [ctx.id, ctx.data.name])
    \\    .expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [render] .add_row
    \\export function add_render(ctx: RenderContext, page: Page): void {
    \\  switch (ctx.status) {
    \\    case "ok": page.html(`<p id="last">Added ${ctx.data.name}.</p>`, {}); return;
    \\    case "no_name": page.html(`<p id="last">Give it a name.</p>`, {}); return;
    \\  }
    \\  throw new Error("unreachable: " + ctx.status);
    \\}
    \\
    \\// [route] .add_big
    \\// match POST /big/:id
    \\export function big_route(req: RouteRequest): RouteResult | null {
    \\  if (!hex32.test(req.params.id ?? "")) return null;
    \\  return { id: req.params.id, data: {} };
    \\}
    \\
    \\// [prefetch] .add_big
    \\export function big_prefetch() { return {}; }
    \\
    \\// [handle] .add_big
    \\export function big_handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute("INSERT INTO items (id, name) VALUES (?1, ?2)", [ctx.id, "big"]).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [render] .add_big
    \\export function big_render(ctx: RenderContext, page: Page): void {
    \\  page.html(`<p id="last">Added a big one.</p>`, {});
    \\}
    \\
;

/// The project as built, but that `add_big` has a Zig handler whose
/// page is one byte over what the engine's call may be answered with.
/// The server renders a sidecar's page before the commit, so only a Zig
/// handler's page can be found too large after it; `tiger-web build`
/// makes no project with both, so the test puts this into the built
/// project's file, in place of its empty table of Zig handlers.
const native_source =
    \\const tiger_web = @import("host").tiger_web;
    \\
    \\pub fn prefetch_specs(
    \\    comptime PrefetchSpec: type,
    \\) @TypeOf(prefetch_specs_built(PrefetchSpec)) {
    \\    var specs = prefetch_specs_built(PrefetchSpec);
    \\    specs[@intFromEnum(Operation.add_big)] = null;
    \\    return specs;
    \\}
    \\
    \\pub const handlers = struct {
    \\    pub const add_big = struct {
    \\        pub const route = big.route;
    \\        pub const prefetch = big.prefetch;
    \\        pub const handle = big.handle;
    \\        pub const render = big.render;
    \\    };
    \\};
    \\
    \\const big = struct {
    \\    const Message = tiger_web.app.Message;
    \\
    \\    pub const Prefetch = struct {};
    \\
    \\    pub const Context = tiger_web.handler.HandlerContextType(
    \\        Prefetch,
    \\        void,
    \\        tiger_web.message.Identity,
    \\        enum { ok },
    \\    );
    \\
    \\    pub fn route(params: tiger_web.parse.RouteParams, body: []const u8) ?Message {
    \\        _ = body;
    \\        const text = params.get("id") orelse return null;
    \\        const id = std.fmt.parseInt(u128, text, 16) catch return null;
    \\        return Message.init(.add_big, id, {});
    \\    }
    \\
    \\    pub fn prefetch(storage: anytype, msg: *const Message) ?Prefetch {
    \\        _ = storage;
    \\        _ = msg;
    \\        return .{};
    \\    }
    \\
    \\    pub fn handle(ctx: Context, db: anytype) tiger_web.state_machine.HandleResult {
    \\        const id = ctx.fw.random.id("big");
    \\        const name: []const u8 = "big";
    \\        db.execute("INSERT INTO items (id, name) VALUES (?1, ?2);", .{ id, name });
    \\        return .{};
    \\    }
    \\
    \\    pub fn render(ctx: Context) []const u8 {
    \\        @memset(ctx.render_buf, 'p');
    \\        return ctx.render_buf;
    \\    }
    \\};
    \\
;

test "scaffolded project: a call says done, nothing changed or not known, as the table has it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_scaffold(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.deleteTree("src");
    try dir.makeDir("src");
    try dir.writeFile(.{ .sub_path = "src/ledger.ts", .data = ledger_source });

    const cache = try project_tests.toolchain_cache(shell);
    try shell.env.put("TIGERWEB_ZIG", zig_exe);
    try shell.env.put("TIGERWEB_CACHE", cache);
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = cli_exe });
    }

    // The same server with the one Zig handler, over the one just built:
    // the build's own command (`server_build` in toolchain.zig).
    const generated = "tigerweb/project.generated.zig";
    const specs = "pub fn prefetch_specs(";
    try project_tests.handler_edit(shell, dir, generated, specs, "pub fn prefetch_specs_built(");
    const handlers_none = "pub const handlers = struct {};\n";
    try project_tests.handler_edit(shell, dir, generated, handlers_none, native_source);
    try shell.exec(
        "{zig} build --build-file build_project.zig {project} -Dprogram=server " ++
            "-Doptimize=Debug -Dcpu=baseline {commit} --cache-dir {cache} " ++
            "--global-cache-dir {global} --prefix {prefix}",
        .{
            .zig = zig_exe,
            .project = try shell.fmt("-Dproject={s}/{s}", .{ project, generated }),
            .commit = "-Dgit-commit=" ++ "0" ** 40,
            .cache = try shell.fmt("{s}/zig-cache", .{cache}),
            .global = try shell.fmt("{s}/zig-global-cache", .{cache}),
            .prefix = try shell.fmt("{s}/tigerweb", .{project}),
        },
    );

    // A site's start never makes a database, and its data is not in the
    // project.
    const data = try shell.fmt("{s}-data", .{project});
    defer std.fs.cwd().deleteTree(data) catch {};

    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} create --data={data}", .{ .cli = cli_exe, .data = data });
    }
    var server = try ProjectServer.start_built_site(shell, project, data);
    defer server.stop();

    defer paths.shared_memory_remove(server.port);

    try server.wait_until_body(.GET, "/ledger", ">0 rows<");

    // The page's calls, each held against the table; the last with the
    // server killed under it, by its process id.
    try shell.exec("node packages/client/test/client_outcome_page.js {base} {pid}", .{
        .base = try shell.fmt("http://127.0.0.1:{d}", .{server.port}),
        .pid = try shell.fmt("{d}", .{server.child.?.id}),
    });

    // Started again: the four writes that were carried out (one of them
    // unknown to its page), and nothing of the call the server died in.
    server.stop();
    paths.shared_memory_remove(server.port);
    server = try ProjectServer.start_built_site(shell, project, data);
    try server.wait_until_body(.GET, "/ledger", ">4 rows<");
}
