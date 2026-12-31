//! The build's tests of what a phase may not do with an error
//! (`annotation_phase_errors.zig`): a `throw` of its own, and a catch
//! that says nothing.

const std = @import("std");
const assert = std.debug.assert;
const annotation_code = @import("annotation_code.zig");
const scanner = @import("annotation_scanner.zig");
const phase_errors = @import("annotation_phase_errors.zig");
const build_diagnostic = @import("build_diagnostic.zig");

const Diagnostics = build_diagnostic.List;
const Expected = build_diagnostic.Expected;
const File = build_diagnostic.File;
const Kind = build_diagnostic.Kind;
const Annotation = scanner.Annotation;
const expect_errors = build_diagnostic.expect_errors;

const test_path = "src/t.ts";

const TestRefusal = struct { kind: Kind, line: u32, column: u32, operation: []const u8 = "t" };

/// `source` scanned as `src/t.ts` is refused exactly as `expected` says.
fn test_refused(source: []const u8, expected: []const TestRefusal) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const allocator = arena_state.allocator();

    const code = (try annotation_code.code_read(allocator, test_path, source)).code;
    var annotations = std.ArrayList(Annotation).init(allocator);
    var diagnostics: Diagnostics = .{};
    const files = [1]File{.{ .path = test_path, .content = source }};
    _ = try scanner.scan_file_content(
        allocator,
        &diagnostics,
        0,
        code,
        "//",
        test_path,
        &annotations,
    );
    try expect_errors(&files, &diagnostics, &.{});

    try phase_errors.check(allocator, &diagnostics, 0, .{
        .path = test_path,
        .code = code,
    }, annotations.items);

    var wanted: [8]Expected = undefined;
    assert(expected.len <= wanted.len);
    for (expected, 0..) |refusal, index| {
        wanted[index] = .{
            .kind = refusal.kind,
            .path = test_path,
            .line = refusal.line,
            .column = refusal.column,
            .operation = refusal.operation,
        };
    }
    try expect_errors(&files, &diagnostics, wanted[0..expected.len]);
}

test "phase errors: a throw written in a route, a prefetch, a handle or a render is refused" {
    try test_refused(
        \\// [route] .t
        \\// match POST /t
        \\export function route(req) {
        \\  if (!req.body) throw new Error("no body");
        \\  return { data: {} };
        \\}
        \\
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  if (ctx.id === null) { throw new Error("no id"); }
        \\  return {};
        \\}
        \\
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  switch (ctx.data.kind) {
        \\    case "a": return "ok";
        \\    default: throw new Error("kind");
        \\  }
        \\}
        \\
        \\// [render] .t
        \\export function render(ctx, page) {
        \\  if (ctx.status === "ok") { page.html("<p>ok</p>", {}); return; }
        \\  throw new Error("unreachable: " + ctx.status);
        \\}
        \\
    , &.{
        .{ .kind = .phase_error_escapes, .line = 4, .column = 18 },
        .{ .kind = .phase_error_escapes, .line = 10, .column = 26 },
        .{ .kind = .phase_error_escapes, .line = 18, .column = 14 },
        .{ .kind = .phase_error_escapes, .line = 25, .column = 3 },
    });
}

test "phase errors: a function the phase calls may throw, an assert stays, a worker throws" {
    try test_refused(
        \\import { assert } from "kissly";
        \\
        \\function need(value) {
        \\  if (value === undefined) throw new Error("missing");
        \\  return value;
        \\}
        \\
        \\// [route] .t
        \\// match POST /t
        \\export function route(req) {
        \\  const strict = (text) => { if (text === "") throw new Error("no"); return text; };
        \\  let sent;
        \\  try { sent = JSON.parse(strict(req.body)); } catch { return null; }
        \\  return { data: { name: need(sent.name) } };
        \\}
        \\
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) { return {}; }
        \\
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  // A word in a string or a comment is text: throw.
        \\  const words = "throw catch {}";
        \\  assert(ctx.data.name !== "");
        \\  const iterator = { throw: 1 };
        \\  return iterator.throw === 1 ? "ok" : "odd";
        \\}
        \\
        \\// [render] .t
        \\export function render(ctx, page) {
        \\  page.html(`<p>${ctx.status === "ok" ? "ok" : "odd"}</p>`, {});
        \\}
        \\
        \\// [worker] .w
        \\// timeout 5s
        \\// failed .t
        \\export async function w(ctx, db) {
        \\  if (!ctx.id) throw new Error("no id");
        \\  try { await fetch("https://example.com"); } catch {}
        \\}
        \\
    , &.{});
}

test "phase errors: a catch that is empty or only returns nothing is refused, at the catch" {
    try test_refused(
        \\// [route] .t
        \\// match POST /t
        \\export function route(req) {
        \\  let sent = {};
        \\  try { sent = JSON.parse(req.body); } catch {}
        \\  try { sent = JSON.parse(req.body); } catch (e) { /* later */ }
        \\  try { sent = JSON.parse(req.body); } catch { return null; }
        \\  return { data: sent };
        \\}
        \\
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) { return {}; }
        \\
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  try {
        \\    BigInt(ctx.data.amount);
        \\  } catch (error) {
        \\    return "amount_wrong";
        \\  }
        \\  return "ok";
        \\}
        \\
        \\// [render] .t
        \\export function render(ctx, page) {
        \\  try {
        \\    page.html(show(ctx.prefetched.item), {});
        \\  } catch {
        \\    return;
        \\  }
        \\  try { page.sig({ n: count(ctx) }); } catch (e) { return undefined; }
        \\  try { page.sig({ m: count(ctx) }); } catch { page.html("<p>No.</p>", {}); return; }
        \\  [1].forEach((n) => { try { count(n); } catch {} });
        \\  Promise.resolve().catch(() => {});
        \\}
        \\
    , &.{
        .{ .kind = .phase_catch_silent, .line = 5, .column = 40 },
        .{ .kind = .phase_catch_silent, .line = 6, .column = 40 },
        .{ .kind = .phase_catch_silent, .line = 28, .column = 5 },
        .{ .kind = .phase_catch_silent, .line = 31, .column = 40 },
    });
}
