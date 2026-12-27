//! The build's tests of a project's size (`annotation_size.zig`, and the
//! counts the scanner makes beside what it counts): each limit is met by
//! a project that passes, and passed by one more, which is refused once,
//! at the line that is one too many. A project at all of them at once is
//! built and run in `project_tests_size.zig`.

const std = @import("std");
const assert = std.debug.assert;
const scanner = @import("annotation_scanner.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const annotation_size = @import("annotation_size.zig");
const body_checks = @import("annotation_body_checks.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const parse = @import("framework/parse.zig");
const protocol = @import("framework/protocol.zig");

const Annotation = scanner.Annotation;
const Diagnostics = build_diagnostic.List;
const Expected = build_diagnostic.Expected;
const File = build_diagnostic.File;

const path = "src/size.ts";

/// `content` scanned, with what its workers name and what its handles
/// return checked against the limits, is refused exactly as `expected`
/// says.
fn expect_scan(content: []const u8, expected: []const Expected) !void {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    var diagnostics: Diagnostics = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    const files = [_]File{.{ .path = path, .content = content }};
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, content, "//", path, &annotations);

    var targets = std.ArrayList(scanner.WorkerTarget).init(arena);
    for (annotations.items) |ann| {
        if (ann.binding != .function) continue;
        const body = ann.binding.function.body.text(content);
        switch (ann.phase) {
            .execute => {
                const function = ann.binding.function;
                const code = try handle_checks.handle_read(arena, content, function, "//");
                const read = handle_checks.handle_statuses(&diagnostics, ann, content, &code);
                const within =
                    annotation_size.statuses_check(&diagnostics, ann, content, &read);
                try std.testing.expectEqual(expected.len == 0, within);
            },
            .prefetch => {
                const header = ann.binding.function.header.text(content);
                var refused: body_checks.PrefetchRefused = .{};
                const declared =
                    try body_checks.prefetch_declared(header, body, "//", &refused);
                const keys = declared.keys[0..declared.count];
                annotation_size.prefetch_names_check(&diagnostics, ann, content, keys);
            },
            .worker => {
                var calls = std.mem.splitSequence(u8, body, "action.");
                _ = calls.first();
                while (calls.next()) |call| try targets.append(.{
                    .worker = ann.operation,
                    .operation = call[0..std.mem.indexOfScalar(u8, call, '(').?],
                    .failure = false,
                    .site = build_diagnostic.Span.of(
                        content,
                        call[0..std.mem.indexOfScalar(u8, call, '(').?],
                    ),
                });
                // The failure action is not one of those it names.
                try targets.append(.{
                    .worker = ann.operation,
                    .operation = ann.failed.?,
                    .failure = true,
                    .site = ann.failed_span.?,
                });
            },
            .translate, .render, .cron => {},
        }
    }
    annotation_size.workers_check(&diagnostics, annotations.items, targets.items);
    try build_diagnostic.expect_errors(&files, &diagnostics, expected);
}

const Text = std.ArrayList(u8);

test "size: an action returns as many statuses as one may, and not one more" {
    // Each as a return of its own, and all as one chain of conditionals,
    // which was refused past 16 of them.
    for ([_]bool{ false, true }) |chained| {
        for ([_]u32{ 0, 1 }) |over| {
            var text = Text.init(std.testing.allocator);
            defer text.deinit();

            const w = text.writer();
            try w.writeAll("// [handle] .t\nexport function handle(ctx, db) {\n");
            // `ok` is one of them, wherever it is returned.
            const refusals = protocol.operation_statuses_max - 1 + over;
            if (chained) try w.writeAll("  return ");
            for (0..refusals) |index| {
                try if (chained)
                    w.print("ctx.now === {d} ? \"s{d}\" :\n", .{ index, index })
                else
                    w.print("  if (ctx.now === {d}) return \"s{d}\";\n", .{ index, index });
            }
            try w.writeAll(if (chained) "\"ok\";\n}\n" else "  return \"ok\";\n}\n");
            const first: u32 = 3;
            const column: u32 = if (chained) "ctx.now === 63 ? \"".len + 1 else //
                "  if (ctx.now === 63) return \"".len + 1;
            comptime assert(protocol.operation_statuses_max == 64);
            try expect_scan(text.items, if (over == 0) &.{} else &.{.{
                .kind = .action_statuses_too_many,
                .path = path,
                .line = first + protocol.operation_statuses_max - 1,
                .column = column,
                .operation = "t",
            }});
        }
    }
}

fn worker_write(w: anytype, name: []const u8, index: usize, names: usize) !void {
    try w.print("// [worker] .{s}\n// timeout 30s\n// failed .gone\n" ++
        "export async function run{d}(ctx, db) {{\n", .{ name, index });
    for (0..names) |named| try w.print("  action.done{d}(ctx.id, {{}});\n", .{named});
    try w.writeAll("}\n");
}

test "size: a project has as many workers as one may, and not one more" {
    for ([_]u32{ 0, 1 }) |over| {
        var text = Text.init(std.testing.allocator);
        defer text.deinit();

        for (0..protocol.workers_max + over) |index| {
            var name: [16]u8 = undefined;
            const worker = try std.fmt.bufPrint(&name, "work{d}", .{index});
            try worker_write(text.writer(), worker, index, 0);
        }
        try expect_scan(text.items, if (over == 0) &.{} else &.{.{
            .kind = .workers_too_many,
            .path = path,
            .line = protocol.workers_max * 5 + 1,
            .column = 4,
            .operation = std.fmt.comptimePrint("work{d}", .{protocol.workers_max}),
        }});
    }
}

test "size: a worker's name and the actions it names" {
    for ([_]u32{ 0, 1 }) |over| {
        const name = ("w" ** (protocol.worker_name_max + 1))[0 .. protocol.worker_name_max + over];
        var text = Text.init(std.testing.allocator);
        defer text.deinit();

        try worker_write(text.writer(), name, 0, 1);
        try expect_scan(text.items, if (over == 0) &.{} else &.{.{
            .kind = .worker_name_too_long,
            .path = path,
            .line = 1,
            .column = 4,
            .operation = name,
        }});

        text.clearRetainingCapacity();
        try worker_write(text.writer(), "work", 0, protocol.worker_operations_max + over);
        try expect_scan(text.items, if (over == 0) &.{} else &.{.{
            .kind = .worker_actions_too_many,
            .path = path,
            .line = 5 + protocol.worker_operations_max,
            .column = 10,
            .operation = "work",
        }});
    }
}

test "size: a route's path and its parameters" {
    comptime assert(parse.max_route_params == 4);
    const long = "/" ++ "a" ** (protocol.route_pattern_max - 1);
    const function = "export function route(req) {\n  return {};\n}\n";
    const Case = struct { match: []const u8, kind: ?build_diagnostic.Kind, line: u32, column: u32 };
    for ([_]Case{
        .{ .match = long, .kind = null, .line = 0, .column = 0 },
        .{ .match = long ++ "a", .kind = .route_pattern_too_long, .line = 2, .column = 14 },
        .{ .match = "/:a/:b/:c/:d", .kind = null, .line = 0, .column = 0 },
        .{
            .match = "/:a/:b/:c/:d/:e",
            .kind = .route_parameters_too_many,
            .line = 2,
            .column = 14,
        },
        // The path's and the query's are held together.
        .{ .match = "/:a/:b\n// query c\n// query d", .kind = null, .line = 0, .column = 0 },
        .{ .match = "/:a/:b/:c/:d\n// query e", .kind = .query_too_many, .line = 3, .column = 1 },
        .{
            .match = "/a\n// query a\n// query b\n// query c\n// query d\n// query e",
            .kind = .query_too_many,
            .line = 7,
            .column = 1,
        },
    }) |case| {
        const content = try std.fmt.allocPrint(
            std.testing.allocator,
            "// [route] .t\n// match GET {s}\n{s}",
            .{ case.match, function },
        );
        defer std.testing.allocator.free(content);

        try expect_scan(content, if (case.kind) |kind| &.{.{
            .kind = kind,
            .path = path,
            .line = case.line,
            .column = case.column,
            .operation = "t",
        }} else &.{});
    }
}

test "size: the name a prefetch gives a query" {
    for ([_]u32{ 0, 1 }) |over| {
        const key = ("k" ** (protocol.prefetch_key_max + 1))[0 .. protocol.prefetch_key_max + over];
        const content = try std.fmt.allocPrint(
            std.testing.allocator,
            "// [prefetch] .t\nexport function prefetch(ctx, db) {{\n  return {{\n" ++
                "    {s}: db.query(\"SELECT 1\", []),\n  }};\n}}\n",
            .{key},
        );
        defer std.testing.allocator.free(content);

        try expect_scan(content, if (over == 0) &.{} else &.{.{
            .kind = .prefetch_name_too_long,
            .path = path,
            .line = 4,
            .column = 5,
            .operation = "t",
        }});
    }
}

test "size: the name a prefetch gives a query is given once" {
    try expect_scan(
        "// [prefetch] .t\nexport function prefetch(ctx, db) {\n  return {\n" ++
            "    rows: db.query(\"SELECT 1\", []),\n" ++
            "    lines: db.query(\"SELECT 2\", []),\n" ++
            "    rows: db.query(\"SELECT 3\", []),\n  };\n}\n",
        &.{.{
            .kind = .prefetch_name_twice,
            .path = path,
            .line = 6,
            .column = 5,
            .operation = "t",
        }},
    );
}
