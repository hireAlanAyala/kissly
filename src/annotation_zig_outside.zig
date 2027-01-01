//! What a Zig route, prefetch, handle and render may not call in their own
//! code, as a TypeScript one may not (`annotation_body_checks.zig`,
//! `nondeterminism_check`): the clock, randomness that is not the action's,
//! a wait, the disk, the network, and a file's deletion outside a [handle].
//! A [worker] may do all but the last.
//!
//! What is looked for is the standard library's own names, as `std.` or
//! through one constant of the file (`const time = std.time;`). A call a
//! helper makes is not seen, nor one of a library.

const std = @import("std");
const assert = std.debug.assert;
const Ast = std.zig.Ast;
const Node = Ast.Node;

const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Called = struct { name: []const u8, kind: diagnostic.Kind };

const called = [_]Called{
    .{ .name = "std.time.timestamp", .kind = .clock_read },
    .{ .name = "std.time.milliTimestamp", .kind = .clock_read },
    .{ .name = "std.time.microTimestamp", .kind = .clock_read },
    .{ .name = "std.time.nanoTimestamp", .kind = .clock_read },
    .{ .name = "std.time." ++ "Instant.now", .kind = .clock_read },
    .{ .name = "std.time.Timer.start", .kind = .clock_read },
    .{ .name = "std.crypto.random", .kind = .randomness_unseeded },
    .{ .name = "std.posix.getrandom", .kind = .randomness_unseeded },
    .{ .name = "std.time.sleep", .kind = .handler_waits },
    .{ .name = "std.Thread.sleep", .kind = .handler_waits },
    .{ .name = "std.fs.cwd", .kind = .outside_reached },
    .{ .name = "std.fs.openFileAbsolute", .kind = .outside_reached },
    .{ .name = "std.fs.createFileAbsolute", .kind = .outside_reached },
    .{ .name = "std.fs.openDirAbsolute", .kind = .outside_reached },
    .{ .name = "std.http.Client", .kind = .outside_reached },
    .{ .name = "std.net.tcpConnectToHost", .kind = .outside_reached },
    .{ .name = "std.net.tcpConnectToAddress", .kind = .outside_reached },
    .{ .name = "std.net.connectUnixSocket", .kind = .outside_reached },
    .{ .name = "std.process.Child", .kind = .outside_reached },
};

pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    phase: *const scanner.Annotation,
    tree: *const Ast,
    declaration: Node.Index,
) error{OutOfMemory}!void {
    assert(phase.phase != .cron);
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .field_access) continue;
        const node: Node.Index = @intCast(index);
        if (!zig_phases.own_code(tree, declaration, node)) continue;
        const found: Called = found: {
            const deletes = zig_phases.sdk_member_is(tree, node, "pack_delete");
            if (deletes and phase.phase != .execute) {
                break :found .{ .name = "", .kind = .pack_delete_outside_handle };
            }
            if (phase.phase == .worker) continue;
            const name = try name_whole(arena, tree, node) orelse continue;
            for (called) |entry| {
                if (std.mem.eql(u8, entry.name, name)) break :found entry;
            }
            continue;
        };
        const at = zig_phases.node_span(tree, node);
        diagnostics.add(diagnostic.make(found.kind, phase.file_index, at, .{
            .annotation = phase.span,
            .name = found.name,
        }));
    }
}

/// `std.time.sleep`, when `node` names it, whatever the file calls `std` or
/// a part of it. Null for what is not of the standard library.
fn name_whole(
    arena: std.mem.Allocator,
    tree: *const Ast,
    node: Node.Index,
) error{OutOfMemory}!?[]const u8 {
    const text = tree.getNodeSource(node);
    const dot = std.mem.indexOfScalar(u8, text, '.') orelse return null;
    const constant = zig_phases.constant_find(tree, text[0..dot]) orelse return null;
    const value = tree.getNodeSource(constant.ast.init_node);
    const library = "@" ++ "import(\"std\")";
    if (std.mem.eql(u8, value, library)) {
        return try std.mem.concat(arena, u8, &.{ "std", text[dot..] });
    }
    for ([_][]const u8{ "std", library }) |root| {
        if (!std.mem.startsWith(u8, value, root)) continue;
        if (value.len == root.len or value[root.len] != '.') continue;
        return try std.mem.concat(arena, u8, &.{ "std", value[root.len..], text[dot..] });
    }
    return null;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const sources = "const std = @" ++ "import(\"std\");\nconst t = @" ++
    "import(\"kissly\");\nconst time = std.time;\n";
const handle = "// [handle] .a\npub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n";
const render = "// [render] .a\npub fn render(ctx: C, page: *t.Page) void {\n";
const worker = "// [worker] .w\n// timeout 5s\n// failed .f\n" ++
    "pub fn w(ctx: t.WorkerContext(D), db: *t.ReadDb) !void {\n";

fn refusals_expect(
    source: []const u8,
    expected: []const struct { diagnostic.Kind, []const u8 },
) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: diagnostic.List = .{};
    var annotations = std.ArrayList(scanner.Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &annotations);
    for (annotations.items) |*phase| {
        try zig_phases.check(arena, &diagnostics, phase, source);
    }
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors[0..expected.len]) |wanted, found| {
        const kind, const at = wanted;
        try testing.expectEqual(kind, found.kind);
        try testing.expectEqualStrings(at, found.span.text(source));
    }
}

test "zig outside: the clock, randomness, a wait and the disk are not a handler's" {
    inline for (called) |entry| {
        const use = "    _ = " ++ entry.name ++ ";\n}\n";
        try refusals_expect(sources ++ render ++ use, &.{.{ entry.kind, entry.name }});
        // All are a worker's to do.
        try refusals_expect(sources ++ worker ++ use, &.{});
    }
    const named = "    _ = time.timestamp();\n}\n";
    try refusals_expect(sources ++ render ++ named, &.{.{ .clock_read, "time.timestamp" }});
    const own = "    _ = ctx.now;\n    _ = ctx.time.timestamp();\n" ++
        "    _ = std.time.ms_per_s;\n}\n";
    try refusals_expect(sources ++ render ++ own, &.{});
}

test "zig outside: a file is deleted in a handle alone" {
    const use = "    t.pack_delete(name, .{});\n";
    const refused = .{ .pack_delete_outside_handle, "t.pack_delete" };
    try refusals_expect(sources ++ render ++ use ++ "}\n", &.{refused});
    try refusals_expect(sources ++ worker ++ use ++ "}\n", &.{refused});
    const kept = "    return .{ .status = .ok };\n}\n";
    try refusals_expect(sources ++ handle ++ use ++ kept, &.{});
}
