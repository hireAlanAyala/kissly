//! The build's tests of the calls of the SDK and what each is given
//! (`annotation_call_shape.zig`): which calls are the SDK's, and what is
//! written in place of one that leaves its last argument out, or gives a
//! statement's parameters as anything but one list. A case is a file and
//! every refusal in it.

const std = @import("std");
const annotation_code = @import("annotation_code.zig");
const call_shape = @import("annotation_call_shape.zig");
const scanner = @import("annotation_scanner.zig");
const build_diagnostic = @import("build_diagnostic.zig");

const Annotation = scanner.Annotation;
const Diagnostics = build_diagnostic.List;
const Kind = build_diagnostic.Kind;

/// A refusal: its kind, the text it is at, and the call it shows.
const Refusal = struct { kind: Kind, at: []const u8, write: []const u8 };

fn test_check(content: []const u8, expected: []const Refusal) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const path = "src/t.ts";
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: Diagnostics = .{};
    const files = [_]scanner.FileRecord{.{ .path = path, .content = content }};
    const code = (try annotation_code.code_read(arena, path, content)).code;
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, code, "//", path, &annotations);
    try build_diagnostic.expect_errors(&files, &diagnostics, &.{});

    var said: Diagnostics = .{};
    _ = try call_shape.check(arena, &said, annotations.items, &files);
    errdefer {
        std.debug.print("{s}\n", .{content});
        for (said.errors_slice()) |*diagnostic| std.debug.print("said: {s} at {s}: {s}\n", .{
            @tagName(diagnostic.kind), diagnostic.span.text(content), diagnostic.help_code.?,
        });
    }
    try std.testing.expectEqual(expected.len, said.errors_total);
    for (expected, said.errors_slice()) |refusal, diagnostic| {
        try std.testing.expectEqual(refusal.kind, diagnostic.kind);
        try std.testing.expectEqualStrings(refusal.at, diagnostic.span.text(content));
        try std.testing.expectEqualStrings(refusal.write, diagnostic.help_code.?);
    }
}

test "call shape: the calls as they are written, and what only looks like one" {
    try test_check(
        \\import { action, worker } from "tigerweb-node";
        \\// db.query("SELECT 1"), page.html(x) and worker.a(id), said in a comment.
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  return { a: db.query("SELECT 1", []), b: db.queryAll("SELECT ?1", [...ctx.data.ids]) };
        \\}
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  db.execute(`INSERT INTO t VALUES (?1)`, [ctx.id], );
        \\  worker.a(ctx.id, { n: 1 });
        \\  worker.a(...given);
        \\  const said = "db.execute('DELETE FROM t')";
        \\  other.execute("DELETE FROM t");
        \\  ctx.db.query("SELECT 1");
        \\  return "ok";
        \\}
        \\// [render] .t
        \\export function render(ctx, page) {
        \\  page.html("<p>a</p>", {});
        \\  page.html("<p>a</p>", { append: "#a" });
        \\  page.run("x()", { a: 1 } /* the values */);
        \\  page.pack(ctx.prefetched.row.file, { download: "a.pdf" });
        \\  page.remove("#b");
        \\  page.sig({ a: 1 });
        \\}
        \\// Not the SDK's: a helper's own, of no type said.
        \\function count(db) { return db.query("SELECT 1"); }
        \\const names = (worker) => worker.length(1);
        \\function mine(db: Database) { return db.query("SELECT 1"); }
        \\
    , &.{});
}

test "call shape: the last argument left out, and one too many" {
    try test_check(
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  worker.a(ctx.id);
        \\  worker.a();
        \\  worker.a(ctx.id, {}, 5);
        \\  return "ok";
        \\}
        \\// [render] .t
        \\export function render(ctx, page) {
        \\  page.html("<p>a</p>");
        \\  page.html(`<p>
        \\  </p>`, /* where */);
        \\  page.run("x()");
        \\  page.pack(row.file);
        \\  list(ctx, page);
        \\}
        \\function list(ctx, page) { ctx.rows.forEach((row) => page.html(row.markup)); }
        \\
    , &.{
        .{
            .kind = .call_argument_left_out,
            .at = "worker.a",
            .write = "worker.a(ctx.id, {})",
        },
        .{ .kind = .call_argument_left_out, .at = "worker.a", .write = "worker.a(id, {})" },
        .{ .kind = .call_argument_extra, .at = "5", .write = "worker.a(id, data)" },
        .{
            .kind = .call_argument_left_out,
            .at = "page.html",
            .write = "page.html(\"<p>a</p>\", {})",
        },
        .{ .kind = .call_argument_left_out, .at = "page.html", .write = "page.html(markup, {})" },
        .{ .kind = .call_argument_left_out, .at = "page.run", .write = "page.run(\"x()\", {})" },
        .{
            .kind = .call_argument_left_out,
            .at = "page.pack",
            .write = "page.pack(row.file, {})",
        },
        .{
            .kind = .call_argument_left_out,
            .at = "page.html",
            .write = "page.html(row.markup, {})",
        },
    });
}

test "call shape: a worker's action, and its db" {
    try test_check(
        \\// [worker] .t
        \\// timeout 30s
        \\// failed .t_failed
        \\export async function run(ctx, db) {
        \\  const row = await db.query("SELECT a FROM t WHERE id = ?1", ctx.id);
        \\  if (row) action.done(ctx.id);
        \\  else action.not_found(ctx.id, {});
        \\}
        \\
    , &.{
        .{
            .kind = .sql_parameters_not_list,
            .at = "ctx.id",
            .write = "db.query(\"SELECT a FROM t WHERE id = ?1\", [ctx.id])",
        },
        .{
            .kind = .call_argument_left_out,
            .at = "action.done",
            .write = "action.done(ctx.id, {})",
        },
    });
}

test "call shape: a statement's parameters are one list, written in place" {
    try test_check(
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  const ids = ctx.data.ids;
        \\  return {
        \\    a: db.query("SELECT 1"),
        \\    b: db.query("SELECT ?1", ids),
        \\    c: db.queryAll("SELECT ?1, ?2", ctx.id, ctx.now),
        \\    d: db.queryAll("SELECT ?1", ...ids),
        \\    e: db.queryAll("SELECT ?1, ?2", [ctx.id], ctx.now),
        \\    f: db.query("SELECT ?1", ids as string[]),
        \\  };
        \\}
        \\function save(id: string, db: WriteDb) { db.execute("DELETE FROM t WHERE id = ?1", id); }
        \\const load = (db: ReadDb) => [1].map(() => db.query(SQL));
        \\
    , &.{
        .{ .kind = .sql_parameters_not_list, .at = ")", .write = "db.query(\"SELECT 1\", [])" },
        .{
            .kind = .sql_parameters_not_list,
            .at = "ids",
            .write = "db.query(\"SELECT ?1\", [ids])",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "ctx.id",
            .write = "db.queryAll(\"SELECT ?1, ?2\", [ctx.id, ctx.now])",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "...ids",
            .write = "db.queryAll(\"SELECT ?1\", [...ids])",
        },
        .{
            .kind = .call_argument_extra,
            .at = "ctx.now",
            .write = "db.queryAll(sql, parameters)",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "ids as string[]",
            .write = "db.query(\"SELECT ?1\", [ids as string[]])",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "id",
            .write = "db.execute(\"DELETE FROM t WHERE id = ?1\", [id])",
        },
        .{ .kind = .sql_parameters_not_list, .at = ")", .write = "db.query(SQL, [])" },
    });
}

test "call shape: a worker's files, by the names the file imports" {
    try test_check(
        \\import { action, pack, unpack as open } from "tigerweb-node";
        \\// [worker] .t
        \\// timeout 30s
        \\// failed .t_failed
        \\export async function t(ctx, db) {
        \\  const photo = await open(ctx.data.url);
        \\  await pack(photo);
        \\  await pack(photo, { type: "image/png", public: true }, 1);
        \\  await pack(photo, { type: "image/png", public: false });
        \\  await unpack(ctx.data.url);
        \\}
    , &.{
        .{
            .kind = .call_argument_left_out,
            .at = "open",
            .write = "open(ctx.data.url, {})",
        },
        .{
            .kind = .worker_pack_access_missing,
            .at = "pack",
            .write = "pack(photo, { type: \"image/jpeg\", public: false })",
        },
        .{ .kind = .call_argument_extra, .at = "1", .write = "pack(bytes, options)" },
    });
    // One of the project's own.
    try test_check(
        \\import { pack } from "./archive.ts";
        \\export const packed = pack("x");
    , &.{});
}

test "call shape: a worker says who may see a file it packs" {
    const missing: Kind = .worker_pack_access_missing;
    try test_check(
        \\import { pack as keep } from "tigerweb-node";
        \\await keep();
        \\await keep(a, {});
        \\await keep(b, { type: "image/png" });
        \\await keep(c, { type });
        \\await keep(d, { "type": kind_of(d), /* public: true */ }, 1);
    , &.{
        .{
            .kind = missing,
            .at = "keep",
            .write = "keep(bytes, { type: \"image/jpeg\", public: false })",
        },
        .{
            .kind = missing,
            .at = "keep",
            .write = "keep(a, { type: \"image/jpeg\", public: false })",
        },
        .{
            .kind = missing,
            .at = "keep",
            .write = "keep(b, { type: \"image/png\", public: false })",
        },
        .{ .kind = missing, .at = "keep", .write = "keep(c, { type: type, public: false })" },
        .{
            .kind = missing,
            .at = "keep",
            .write = "keep(d, { type: kind_of(d), public: false })",
        },
    });
    // Said; or not to be read here, and the SDK's to refuse.
    try test_check(
        \\import { pack, unpack } from "tigerweb-node";
        \\await pack(a, { type: "image/png", public: false });
        \\await pack(a, { "public": true, type: "image/png" });
        \\await pack(a, { 'public': shared, type: "image/png" });
        \\await pack(a, { "p\\u0075blic": true, type: "image/png" });
        \\await pack(a, { type: "image/png", ...options });
        \\await pack(a, { type: "image/png", ["public"]: true });
        \\await pack(a, options);
        \\await pack(...both);
        \\await pack(a, ...options);
        \\await unpack(name, {});
    , &.{});
    // Options it cannot read are still two arguments and no third.
    try test_check(
        \\import { pack } from "tigerweb-node";
        \\await pack(a, options, 1);
    , &.{.{ .kind = .call_argument_extra, .at = "1", .write = "pack(bytes, options)" }});
}

test "call shape: a pack beside a regular expression, and with one in it" {
    // The tree is of the file: the call is shown as it was written, with
    // what its regular expression holds.
    try test_check(
        \\import { pack, unpack } from "tigerweb-node";
        \\// [worker] .shrink
        \\// timeout 5s
        \\// failed .t
        \\export async function shrink(ctx, db) {
        \\  if (/[{"'`]/.test(ctx.data.name)) await pack(photo, { type: "image/png" });
        \\  await pack(text.replace(/["`}]/g, ""), { type: "text/plain" });
        \\  await pack(text.replace(/["`}]/g, ""), { type: "text/plain", public: false });
        \\  await pack(photo, { type: name.replace(/[}`]/g, ""), public: true });
        \\  await unpack(ctx.data.url.replace(/`/, ""));
        \\}
    , &.{
        .{
            .kind = .worker_pack_access_missing,
            .at = "pack",
            .write = "pack(photo, { type: \"image/png\", public: false })",
        },
        .{
            .kind = .worker_pack_access_missing,
            .at = "pack",
            .write = "pack(text.replace(/[\"`}]/g, \"\"), { type: \"text/plain\", public: false })",
        },
        .{
            .kind = .call_argument_left_out,
            .at = "unpack",
            .write = "unpack(ctx.data.url.replace(/`/, \"\"), {})",
        },
    });
}

fn uses_pack(content: []const u8) !bool {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    var said: Diagnostics = .{};
    const files = [_]scanner.FileRecord{.{ .path = "src/t.ts", .content = content }};
    return call_shape.check(arena_state.allocator(), &said, &.{}, &files);
}

test "call shape: which projects have files" {
    for ([_][]const u8{
        "import { pack } from \"tigerweb-node\";",
        "import { type Page, unpack as open } from 'tigerweb-node';",
        "export function render(ctx, page) { page.pack(ctx.prefetched.file, {}); }",
    }) |content| try std.testing.expect(try uses_pack(content));
    for ([_][]const u8{
        "import { action, value } from \"tigerweb-node\";",
        "import { pack } from \"msgpack\"; pack({}); msgpack.pack({});",
        "import type { Packed } from \"tigerweb-node\"; // page.pack(name, {})",
        "import \"tigerweb-node\";",
    }) |content| try std.testing.expect(!try uses_pack(content));
}
