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

/// A refusal: its kind, the text it is at, the call it shows, and the
/// name in its words where a case says it.
const Refusal = struct {
    kind: Kind,
    at: []const u8,
    write: []const u8,
    name: ?[]const u8 = null,
};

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
        if (refusal.name) |name| try std.testing.expectEqualStrings(name, diagnostic.name.slice());
    }
}

test "call shape: the calls as they are written, and what only looks like one" {
    try test_check(
        \\import { action, worker } from "kissly";
        \\// db.query("SELECT 1"), page.html(x) and worker.a(id), said in a comment.
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  return { a: db.query("SELECT 1", []), b: db.queryAll("SELECT ?1", [...ctx.data.ids]) };
        \\}
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  db.execute(`INSERT INTO t VALUES (?1)`, [ctx.id], {}, );
        \\  worker.a(ctx.id, { n: 1 });
        \\  worker.a(...given);
        \\  ctx.data.people.map((worker) => worker.label("short"));
        \\  for (const worker of ctx.data.people) worker.greet();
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
            .write = "db.execute(\"DELETE FROM t WHERE id = ?1\", [id], {})",
        },
        .{ .kind = .sql_parameters_not_list, .at = ")", .write = "db.query(SQL, [])" },
    });
}

test "call shape: a write takes its options after its list" {
    // Left out: what is said is what the SQL needs. The options given are
    // not read here, and `db.query` and `db.queryAll` take none.
    try test_check(
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  return { a: db.query("SELECT 1", []), b: db.queryAll("SELECT ?1", [ctx.id]) };
        \\}
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  db.execute("INSERT INTO t VALUES (?1)", [ctx.id]);
        \\  db.execute("UPDATE t SET a = 1 WHERE id = ?1", [ctx.id], );
        \\  db.execute("INSERT INTO t VALUES (?1) ON CONFLICT DO NOTHING", [1]);
        \\  db.execute(`
        \\    DELETE FROM t`, []);
        \\  db.execute(SQL, [ctx.id]);
        \\  db.execute("UPDATE t SET a = 1", [], { rows: 1 }, 7);
        \\  db.execute("INSERT INTO t VALUES (?1)", [ctx.id], {});
        \\  db.execute("UPDATE t SET a = 2", [], options);
        \\  return "ok";
        \\}
        \\function save(id: string, db: WriteDb) { db.execute("DELETE FROM u", []); }
        \\
    , &.{
        .{
            .kind = .call_argument_left_out,
            .at = "db.execute",
            .name = "options",
            .write = "db.execute(\"INSERT INTO t VALUES (?1)\", [ctx.id], {})",
        },
        .{
            .kind = .write_rows_unstated,
            .at = "db.execute",
            .name = "an UPDATE",
            .write = "db.execute(\"UPDATE t SET a = 1 WHERE id = ?1\", [ctx.id], { rows: 1 })",
        },
        .{
            .kind = .write_rows_unstated,
            .at = "db.execute",
            .name = "an INSERT ... ON CONFLICT",
            .write = "db.execute(\"INSERT INTO t VALUES (?1) ON CONFLICT DO NOTHING\", [1], " ++
                "{ rows: \"any\" })",
        },
        .{
            .kind = .write_rows_unstated,
            .at = "db.execute",
            .name = "a DELETE",
            .write = "db.execute(\"DELETE FROM t ...\", [], { rows: 1 })",
        },
        // SQL that is not written out is refused as that, elsewhere.
        .{
            .kind = .call_argument_left_out,
            .at = "db.execute",
            .name = "options",
            .write = "db.execute(SQL, [ctx.id], {})",
        },
        .{
            .kind = .call_argument_extra,
            .at = "7",
            .name = "db.execute",
            .write = "db.execute(sql, parameters, options)",
        },
        .{
            .kind = .write_rows_unstated,
            .at = "db.execute",
            .name = "a DELETE",
            .write = "db.execute(\"DELETE FROM u\", [], { rows: 1 })",
        },
    });
    // A query's third argument is one too many, and a write's list is a
    // list with its options after it.
    try test_check(
        \\function save(id: string, ids: string[], db: WriteDb) {
        \\  db.query("SELECT 1", [], {});
        \\  db.queryAll("SELECT 1", [], { rows: 1 });
        \\  db.execute("DELETE FROM t WHERE id = ?1");
        \\  db.execute("DELETE FROM t WHERE id = ?1", id, { rows: 1 });
        \\  db.execute("DELETE FROM t WHERE id IN (?1, ?2)", id, ...ids);
        \\}
        \\
    , &.{
        .{ .kind = .call_argument_extra, .at = "{}", .write = "db.query(sql, parameters)" },
        .{
            .kind = .call_argument_extra,
            .at = "{ rows: 1 }",
            .write = "db.queryAll(sql, parameters)",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = ")",
            .write = "db.execute(\"DELETE FROM t WHERE id = ?1\", [value_1], {})",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "id",
            .write = "db.execute(\"DELETE FROM t WHERE id = ?1\", [id], { rows: 1 })",
        },
        .{
            .kind = .sql_parameters_not_list,
            .at = "id",
            .write = "db.execute(\"DELETE FROM t WHERE id IN (?1, ?2)\", [id, ...ids], {})",
        },
    });
}

test "call shape: a write's rows said after the call, once, at the word" {
    try test_check(
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  db.execute("UPDATE t SET a = 1 WHERE id = ?1", [ctx.id]).expectRows(1);
        \\  db.execute("DELETE FROM t WHERE id = ?1", [ctx.id])
        \\    .expectRows("any");
        \\  db.execute("INSERT INTO t VALUES (?1)", [ctx.id], {}).expectRows(1);
        \\  other.execute("DELETE FROM t", []).expectRows(1);
        \\  // db.execute("DELETE FROM t", []).expectRows(1);
        \\  return "ok";
        \\}
        \\
    , &.{
        .{
            .kind = .write_rows_after_call,
            .at = "expectRows",
            .write = "db.execute(\"UPDATE t SET a = 1 WHERE id = ?1\", [ctx.id], { rows: 1 })",
        },
        .{
            .kind = .write_rows_after_call,
            .at = "expectRows",
            .write = "db.execute(\"DELETE FROM t WHERE id = ?1\", [ctx.id], { rows: \"any\" })",
        },
        .{
            .kind = .write_rows_after_call,
            .at = "expectRows",
            .write = "db.execute(\"INSERT INTO t VALUES (?1)\", [ctx.id], { rows: 1 })",
        },
    });
}

test "call shape: a worker's files, by the names the file imports" {
    try test_check(
        \\import { action, pack, unpack as open } from "kissly";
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
        \\import { pack as keep } from "kissly";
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
        \\import { pack, unpack } from "kissly";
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
        \\import { pack } from "kissly";
        \\await pack(a, options, 1);
    , &.{.{ .kind = .call_argument_extra, .at = "1", .write = "pack(bytes, options)" }});
}

test "call shape: a pack beside a regular expression, and with one in it" {
    // The tree is of the file: the call is shown as it was written, with
    // what its regular expression holds.
    try test_check(
        \\import { pack, unpack } from "kissly";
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

test "call shape: a handle's packDelete, by the name the file imports" {
    try test_check(
        \\import { packDelete as forget } from "kissly";
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  forget(ctx.prefetched.row.file, {});
        \\  forget(ctx.prefetched.row.file);
        \\  forget();
        \\  forget(row.file, {}, 3);
        \\  forget(...given);
        \\  [1].forEach(() => forget?.(row.file));
        \\  packDelete(row.file);
        \\  rows.delete(row.file);
        \\  return "ok";
        \\}
        \\
    , &.{
        .{
            .kind = .call_argument_left_out,
            .at = "forget",
            .write = "forget(ctx.prefetched.row.file, {})",
        },
        .{
            .kind = .call_argument_left_out,
            .at = "forget",
            .write = "forget(name, {})",
        },
        .{ .kind = .call_argument_extra, .at = "3", .write = "forget(name, options)" },
        .{
            .kind = .call_argument_left_out,
            .at = "forget",
            .write = "forget(row.file, {})",
        },
    });
    // A `pack` of the project's own.
    try test_check(
        \\import { packDelete } from "./archive.ts";
        \\packDelete("x");
    , &.{});
}

test "call shape: packDelete is a handle's, and a helper's that a handle calls" {
    const outside: Refusal = .{
        .kind = .pack_delete_outside_handle,
        .at = "packDelete",
        .write = "packDelete(row.file, {})",
    };
    // Each phase that is not a handle, once; its shape is not said too.
    try test_check(
        \\import { packDelete } from "kissly";
        \\// [route] .t
        \\// match GET /t/:id
        \\export function route(req) { packDelete(req.params.id, {}); return { id: req.params.id }; }
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  packDelete(ctx.data.file);
        \\  return { a: db.query("SELECT 1", []) };
        \\}
        \\// [handle] .t
        \\export function handle(ctx, db) { packDelete(ctx.prefetched.a.file, {}); return "ok"; }
        \\// [render] .t
        \\export function render(ctx, page) { page.html("a", {}); packDelete(ctx.id, {}); }
        \\// [worker] .w
        \\// timeout 30s
        \\// failed .w_failed
        \\export async function w(ctx, db) { rows.map((row) => packDelete(row.file, {})); }
        \\
    , &.{ outside, outside, outside, outside });
    try test_check(
        \\import { packDelete } from "kissly";
        \\// A helper: which phase calls it is known when it runs. Its shape is not.
        \\function forget(row) { packDelete(row.file, {}); packDelete(row.small); }
        \\
    , &.{.{
        .kind = .call_argument_left_out,
        .at = "packDelete",
        .write = "packDelete(row.small, {})",
    }});
}

test "call shape: pack.delete, as it was before packDelete" {
    // By the name the file gives `pack`, in any phase and in a helper, and
    // nothing else is said of the call.
    try test_check(
        \\import { pack as files, unpack } from "kissly";
        \\function forget(row) { files.delete(row.file); }
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  files.delete(ctx.prefetched.row.file, {});
        \\  files?.delete();
        \\  rows.delete(row.file); pack.delete(row.file); unpack.delete(row.file);
        \\  return "ok";
        \\}
        \\// [render] .t
        \\export function render(ctx, page) { page.html("a", {}); files.delete(ctx.id, {}); }
        \\
    , &.{
        .{
            .kind = .pack_delete_renamed,
            .at = "files.delete",
            .write = "packDelete(row.file, {})",
        },
        .{
            .kind = .pack_delete_renamed,
            .at = "files.delete",
            .write = "packDelete(ctx.prefetched.row.file, {})",
        },
        .{
            .kind = .pack_delete_renamed,
            .at = "files?.delete",
            .write = "packDelete(name, {})",
        },
        .{
            .kind = .pack_delete_renamed,
            .at = "files.delete",
            .write = "packDelete(ctx.id, {})",
        },
    });
    // A `pack` of the project's own.
    try test_check(
        \\import { pack } from "./archive.ts";
        \\pack.delete("x");
    , &.{});
}

fn uses(content: []const u8) !call_shape.Uses {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    var said: Diagnostics = .{};
    const files = [_]scanner.FileRecord{.{ .path = "src/t.ts", .content = content }};
    return call_shape.check(arena_state.allocator(), &said, &.{}, &files);
}

test "call shape: which projects have files" {
    for ([_][]const u8{
        "import { pack } from \"kissly\";",
        "import { type Page, unpack as open } from 'kissly';",
        "export function render(ctx, page) { page.pack(ctx.prefetched.file, {}); }",
    }) |content| {
        const files = try uses(content);
        try std.testing.expect(files.pack);
        try std.testing.expect(files.deletes.len == 0);
    }
    for ([_][]const u8{
        "import { action, value } from \"kissly\";",
        "import { pack } from \"msgpack\"; pack({}); msgpack.pack({}); packDelete(a, {});",
        "import type { Packed } from \"kissly\"; // page.pack(name, {})",
        "import \"kissly\";",
    }) |content| {
        const files = try uses(content);
        try std.testing.expect(!files.pack);
        try std.testing.expect(files.deletes.len == 0);
    }
}

test "call shape: which projects delete files" {
    const deletes = try uses(
        "import { packDelete as forget } from \"kissly\"; function f(row) " ++
            "{ forget(row.file, {}); }",
    );
    try std.testing.expect(deletes.pack);
    try std.testing.expect(deletes.deletes.len == 1);
    for ([_][]const u8{
        "import { unpack } from \"kissly\"; packDelete(a, {});",
        "import { packDelete } from \"kissly\"; rows.delete(a, {}); // packDelete(a, {})",
        "import { packDelete } from \"kissly\"; const said = \"packDelete(a, {})\";",
    }) |content| {
        const files = try uses(content);
        try std.testing.expect(files.pack);
        try std.testing.expect(files.deletes.len == 0);
    }
}
