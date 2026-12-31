//! Project tests: two tabs of one browser do not disturb each other.
//!
//! Two tabs share a cookie, and so a visitor. An application that keeps
//! "the one open now" once for a visitor saves what is typed in one tab on
//! what the other tab opened: another application did, and people's work
//! landed where they were not looking. Nothing in Kissly keeps such a
//! thing: an action is told what it is for by its address.
//!
//! A small project of notes, on the built server with the real sidecar, in
//! a real Chromium and a real Firefox (`packages/client/test/
//! two_tabs_page.js`, which says what is tried). The example shop's pages
//! do not allow it: no page of it edits one product or one collection, and
//! an order's page has a button only after a payment failed.
//!
//! Each page says which note it opened (`open_note`), as for a list of what
//! was opened last. The project is right, for no save reads that. Then the
//! same project with one line changed, the mistake: `save_note` saves on the
//! note the visitor opened last. There the run must fail, on the wrong row.
//!
//! In a file of its own (`project_tests.zig` is near the size past which
//! a file is split), imported by that file: it uses its helpers, and so
//! is in its binary.

const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const project_tests = @import("project_tests.zig");
const Shell = @import("shell.zig");

const ProjectServer = project_tests.ProjectServer;

const browser_run = "packages/client/test/two_tabs_page.js";
const browsers = [_][]const u8{ "chromium", "firefox" };

const schema =
    \\CREATE TABLE notes (
    \\  id TEXT PRIMARY KEY,
    \\  kind TEXT NOT NULL,
    \\  title TEXT NOT NULL,
    \\  version INTEGER NOT NULL
    \\);
    \\
    \\-- The note each visitor opened last.
    \\CREATE TABLE opened (
    \\  visitor TEXT PRIMARY KEY,
    \\  note_id TEXT NOT NULL
    \\);
    \\
    \\-- Every save, and whose it was.
    \\CREATE TABLE saves (
    \\  number INTEGER PRIMARY KEY,
    \\  note_id TEXT NOT NULL,
    \\  title TEXT NOT NULL,
    \\  visitor TEXT NOT NULL
    \\);
    \\
;

const Source = struct { name: []const u8, source: []const u8 };

const imports =
    \\import type { RouteRequest, RouteResult, RenderContext, Page } from "kissly";
    \\import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";
    \\
;

/// What the pages are made of. `live`: a page its stream draws, in which an
/// action's answer cannot draw.
const pages = Source{ .name = "pages", .source = 
    \\import { value } from "kissly";
    \\
    \\export type Note = { id: string; title: string; version: number };
    \\
    \\export function heading(title: string): string {
    \\  return `<h1 id="heading">${title}</h1>`;
    \\}
    \\
    \\export function note_form(note: Note): string {
    \\  return `<form id="note-${note.id}" data-note="${note.id}" data-version="${note.version}"
    \\ onsubmit="save(this, false)">
    \\<input name="text" id="text-${note.id}" autocomplete="off" value="${note.title}">
    \\<button>Save</button>
    \\<button type="button" onclick="save(this.form, true)">Save anyway</button></form>`;
    \\}
    \\
    \\// One note: which one is in a signal.
    \\export function note_page(note: Note, live: boolean): string {
    \\  return `<!DOCTYPE html><html><head><title>${note.title}</title></head>
    \\<body onload="action.open_note(noteId, {})">
    \\<script type="kissly">sig noteId = ${value(note.id)};
    \\sig live = ${value(live)};
    \\sig noted = false;
    \\sig said = "";
    \\async function save(form, anyway) {
    \\  said = "";
    \\  const version = Number(form.dataset.version);
    \\  await action.save_note(noteId, { title: form.text.value, version, anyway, live });
    \\}</script>
    \\${heading(note.title)}
    \\${note_form(note)}
    \\<p id="said">{{said}}</p><p id="noted">{{noted}}</p>
    \\</body></html>`;
    \\}
    \\
    \\// Several: each form says which it is of.
    \\export function list_page(kind: string, notes: Note[]): string {
    \\  return `<!DOCTYPE html><html><head><title>${kind}</title></head><body>
    \\<script type="kissly">sig noted = true;
    \\sig said = "";
    \\async function save(form, anyway) {
    \\  said = "";
    \\  await action.save_note(form.dataset.note, {
    \\    title: form.text.value, version: Number(form.dataset.version), anyway, live: true,
    \\  });
    \\}</script>
    \\${heading(kind)}
    \\<div id="notes">${notes.map(note_form).join("\n")}</div>
    \\<p id="said">{{said}}</p><p id="noted">{{noted}}</p>
    \\</body></html>`;
    \\}
    \\
};

fn show_note(
    comptime name: []const u8,
    comptime match: []const u8,
    comptime live: []const u8,
) Source {
    return .{ .name = name, .source = imports ++
        "import { note_page } from \"./pages.js\";\n\n" ++
        "// [route] ." ++ name ++ "\n// match GET " ++ match ++ "\n" ++
        (if (std.mem.eql(u8, live, "true")) "// live\n" else "") ++
        \\export function route(req: RouteRequest): RouteResult | null {
        \\  return { id: req.params.id };
        \\}
        \\
        \\
    ++ "// [prefetch] ." ++ name ++ "\n" ++
        \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
        \\  return { note: db.query(
        \\    "SELECT id, title, version FROM notes WHERE id = ?1", [ctx.id]) };
        \\}
        \\
        \\
    ++ "// [handle] ." ++ name ++ "\n" ++
        \\export function handle(ctx: HandleContext): string {
        \\  return ctx.prefetched.note ? "ok" : "not_found";
        \\}
        \\
        \\
    ++ "// [render] ." ++ name ++ "\n" ++
        \\export function render(ctx: RenderContext, page: Page): void {
        \\  if (ctx.status === "not_found") page.html("<h1>No such note</h1>", {});
        \\
    ++ "  const live = " ++ live ++ ";\n" ++
        \\  if (ctx.status === "ok") page.html(note_page(ctx.prefetched.note, live), {});
        \\}
        \\
    };
}

const list_notes = Source{ .name = "list_notes", .source = imports ++
    \\import { list_page } from "./pages.js";
    \\
    \\// [route] .list_notes
    \\// match GET /notes
    \\// live
    \\// query kind
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { data: { kind: req.params.kind || "" } };
    \\}
    \\
    \\// [prefetch] .list_notes
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return {
    \\    notes: db.queryAll(
    \\      "SELECT id, title, version FROM notes WHERE kind = ?1 ORDER BY id LIMIT 20",
    \\      [ctx.data.kind]),
    \\  };
    \\}
    \\
    \\// [handle] .list_notes
    \\
    \\// [render] .list_notes
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  page.html(list_page(ctx.data.kind, ctx.prefetched.notes), {});
    \\}
    \\
};

const open_note = Source{ .name = "open_note", .source = imports ++
    \\
    \\// [route] .open_note
    \\// match POST /notes/:id/open
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  return { id: req.params.id };
    \\}
    \\
    \\// [prefetch] .open_note
    \\export function prefetch() { return {}; }
    \\
    \\// [handle] .open_note
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  db.execute(`INSERT INTO opened (visitor, note_id) VALUES (?1, ?2)
    \\    ON CONFLICT (visitor) DO UPDATE SET note_id = ?2`,
    \\    [ctx.visitor, ctx.id]).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [render] .open_note
    \\export function render(_ctx: RenderContext, page: Page): void {
    \\  page.sig({ noted: true });
    \\}
    \\
};

const note_asked =
    \\db.query("SELECT id, version FROM notes WHERE id = ?1", [ctx.id])
;
/// The mistake: the note that is open now, once for a visitor.
const note_opened_last =
    \\db.query(`SELECT id, version FROM notes
    \\      WHERE id = (SELECT note_id FROM opened WHERE visitor = ?1)`, [ctx.visitor])
;

const save_note = Source{ .name = "save_note", .source = imports ++
    \\import { heading, note_form } from "./pages.js";
    \\
    \\// [route] .save_note
    \\// match POST /notes/:id
    \\export function route(req: RouteRequest): RouteResult | null {
    \\  const { title, version, anyway, live } = JSON.parse(req.body);
    \\  return { id: req.params.id, data: { title, version, anyway, live } };
    \\}
    \\
    \\// [prefetch] .save_note
    \\export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
    \\  return {
    \\
++ "    note: " ++ note_asked ++ ",\n" ++
    \\  };
    \\}
    \\
    \\// [handle] .save_note
    \\export function handle(ctx: HandleContext, db: WriteDb): string {
    \\  const note = ctx.prefetched.note;
    \\  if (!note) return "not_found";
    \\  if (!ctx.data.anyway && ctx.data.version !== note.version) return "version_conflict";
    \\  db.execute("UPDATE notes SET title = ?2, version = version + 1 WHERE id = ?1",
    \\    [note.id, ctx.data.title]).expectRows(1);
    \\  db.execute("INSERT INTO saves (note_id, title, visitor) VALUES (?1, ?2, ?3)",
    \\    [note.id, ctx.data.title, ctx.visitor]).expectRows(1);
    \\  return "ok";
    \\}
    \\
    \\// [render] .save_note
    \\export function render(ctx: RenderContext, page: Page): void {
    \\  const { title, live } = ctx.data;
    \\  if (ctx.status === "not_found") page.sig({ said: `No such note: ${title}` });
    \\  if (ctx.status === "version_conflict") {
    \\    page.sig({ said: `Not saved, it was changed since: ${title}` });
    \\  }
    \\  if (ctx.status === "ok") {
    \\    const { id, version } = ctx.prefetched.note;
    \\    const note = { id, title, version: version + 1 };
    \\    if (!live) page.html(heading(title) + note_form(note), {});
    \\    page.sig({ said: `Saved: ${title}` });
    \\  }
    \\}
    \\
};

const sources = [_]Source{
    pages,
    show_note("show_note", "/notes/:id", "false"),
    show_note("show_note_live", "/live/:id", "true"),
    list_notes,
    open_note,
    save_note,
};

test "two tabs: each saves and shows its own, in two browsers" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const shell = try Shell.create(std.testing.allocator);
    defer shell.destroy();

    const project = try project_tests.project_new(shell);
    defer std.fs.cwd().deleteTree(project) catch {};

    var dir = try std.fs.openDirAbsolute(project, .{});
    defer dir.close();

    try dir.deleteTree("src");
    try dir.makeDir("src");
    for ([_][]const u8{ "schema.sql", "migrations/0001_initial.sql" }) |path| {
        try dir.writeFile(.{ .sub_path = path, .data = schema });
    }
    inline for (sources) |file| {
        try dir.writeFile(.{ .sub_path = "src/" ++ file.name ++ ".ts", .data = file.source });
    }
    try shell.env.put("KISSLY_ZIG", project_tests.zig_exe);
    try shell.env.put("KISSLY_CACHE", try project_tests.toolchain_cache(shell));

    for (browsers) |browser| {
        const run = try tabs_run(shell, project, dir, browser);
        errdefer std.debug.print("{s}{s}\n", .{ run.stdout, run.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 0 }, run.term);
        try expect_said(run.stdout, "\nparts that failed: none\n");
    }

    try project_tests.handler_edit(shell, dir, "src/save_note.ts", note_asked, note_opened_last);
    for (browsers) |browser| {
        const run = try tabs_run(shell, project, dir, browser);
        errdefer std.debug.print("{s}{s}\n", .{ run.stdout, run.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .Exited = 1 }, run.term);
        // The harm itself, and in every part but those of one note alone.
        try expect_said(run.stdout, "wrong row: \"A1, by tab 1\" is on B1\n");
        try expect_said(run.stdout, "wrong row: \"A2, by tab 1\" is on B2\n");
        try expect_said(run.stdout, "wrong row: \"A4, by tab 1\" is on B4\n");
        try expect_said(run.stdout, "\nparts that failed: 1 2 3 4 5 8\n");
    }
}

/// The project as its files are now, built and started on a new database,
/// and one browser's run against it.
fn tabs_run(
    shell: *Shell,
    project: []const u8,
    dir: std.fs.Dir,
    browser: []const u8,
) !std.process.Child.RunResult {
    {
        try shell.pushd(project);
        defer shell.popd();

        try shell.exec("{cli} build", .{ .cli = project_tests.cli_exe });
    }
    try dir.deleteTree("built");
    try dir.makeDir("built");

    var server = try ProjectServer.start_built(shell, project, 0);
    defer server.stop();

    try server.wait_until_serving();
    assert(server.port != 0);

    return shell.exec_raw("node " ++ browser_run ++ " {base} {database} --browser={browser}", .{
        .base = try shell.fmt("http://127.0.0.1:{d}", .{server.port}),
        .database = try shell.fmt("{s}/built/site.db", .{project}),
        .browser = browser,
    });
}

fn expect_said(stdout: []const u8, text: []const u8) !void {
    if (std.mem.indexOf(u8, stdout, text) != null) return;
    std.debug.print("the browser's run did not say: {s}\n", .{text});
    return error.TestUnexpectedResult;
}
