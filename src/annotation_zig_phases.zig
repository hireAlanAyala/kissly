//! What the build holds the phases of a Zig action to when they run in a
//! program beside the server (`annotation_placement.zig`), before that
//! program is compiled.
//!
//! - A phase settles every error itself. A `try` in one cannot work, since
//!   no phase returns an error, and it is refused here so that the words
//!   say what to do, which the compiler's do not. A `catch` that throws
//!   the error away and says nothing is refused as well: `catch return`,
//!   in a block of its own or not, `catch {}` and `catch unreachable`. Any
//!   other `catch` settles it, and
//!   `catch return null` in a route is one. Only the four phase functions
//!   are read: a helper may return an error, or ignore one.
//! - A write that can miss says its rows, as a TypeScript one does
//!   (`annotation_handle_checks.write_rows_check`): `.{ .rows = 1 }` or
//!   `.{ .rows = .any }`, the third argument of `db.execute`. The calls
//!   read are those the handle makes on its own `db`. One a helper makes is
//!   not seen, and neither is one on another name for it.
//!
//! The file is read with the standard library's parser. One that does not
//! parse is left to the compiler, which says where.

const std = @import("std");
const assert = std.debug.assert;
const Ast = std.zig.Ast;
const Node = Ast.Node;

const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sql = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const Span = diagnostic.Span;

/// Hold one phase of a Zig action, whose file is `source`, to the above.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    phase: *const Annotation,
    source: []const u8,
) error{OutOfMemory}!void {
    switch (phase.phase) {
        .translate, .prefetch, .execute, .render => {},
        // No Zig worker or cron is run: refused elsewhere.
        else => return,
    }
    const function = switch (phase.binding) {
        .function => |function| function,
        // Refused where it is bound, or no code of the action's.
        .none, .skipped, .refused => return,
    };
    var tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return;
    const declaration = function_find(&tree, function.body.start) orelse return;
    const reader: Reader = .{
        .arena = arena,
        .diagnostics = diagnostics,
        .phase = phase,
        .tree = &tree,
        .declaration = declaration,
    };
    try reader.errors_check();
    if (phase.phase == .execute) try reader.writes_check();
}

/// The function whose body's first byte, past its `{`, is at `body_start`.
fn function_find(tree: *const Ast, body_start: usize) ?Node.Index {
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .fn_decl) continue;
        const body = tree.nodes.items(.data)[index].rhs;
        const open = tree.firstToken(body);
        if (tree.tokens.items(.start)[open] + 1 == body_start) return @intCast(index);
    }
    return null;
}

const Reader = struct {
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    phase: *const Annotation,
    tree: *const Ast,
    declaration: Node.Index,

    /// Whether the node is the phase's own code: in its body, and not in
    /// a function declared there.
    fn own(reader: *const Reader, node: Node.Index) bool {
        const tree = reader.tree;
        const token = tree.nodes.items(.main_token)[node];
        const body = tree.nodes.items(.data)[reader.declaration].rhs;
        if (!token_within(tree, token, body)) return false;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            if (tag != .fn_decl or index == reader.declaration) continue;
            const inner: Node.Index = @intCast(index);
            if (!token_within(tree, tree.firstToken(inner), body)) continue;
            if (token_within(tree, token, inner)) return false;
        }
        return true;
    }

    fn errors_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            if (tag != .@"try" and tag != .@"catch") continue;
            const node: Node.Index = @intCast(index);
            if (!reader.own(node)) continue;
            const token = tree.nodes.items(.main_token)[node];
            if (tag == .@"try") {
                reader.refuse(.phase_try, tree.tokenToSpan(token), reader.settled());
                continue;
            }
            const caught = tree.nodes.items(.data)[node].rhs;
            const says_nothing = silent(tree, caught) orelse continue;
            var span = tree.tokenToSpan(token);
            span.end = tree.nodeToSpan(caught).end;
            reader.refuse(.phase_catch_silent, span, says_nothing);
        }
    }

    /// How this phase settles an error.
    fn settled(reader: *const Reader) []const u8 {
        return switch (reader.phase.phase) {
            .translate => "`catch return null;`",
            .prefetch => "do what can fail in the route, which returns null",
            .execute => "`catch return .{ .status = .not_read };`",
            .render => "`catch { page.html(\"<p>It could not be shown.</p>\", .{}); " ++
                "return; };`",
            else => unreachable,
        };
    }

    fn writes_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        const db = parameter_second(tree, reader.declaration) orelse return;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            switch (tag) {
                .call, .call_comma, .call_one, .call_one_comma => {},
                else => continue,
            }
            const node: Node.Index = @intCast(index);
            var buffer: [1]Node.Index = undefined;
            const call = tree.fullCall(&buffer, node).?;
            if (!execute_is(tree, call.ast.fn_expr, db) or !reader.own(node)) continue;
            // Of another shape: the compiler says so.
            if (call.ast.params.len == 0) continue;
            const form = try reader.rows_form(call.ast.params[0]) orelse continue;
            const at = switch (rows_said(tree, call.ast.params)) {
                .said => continue,
                .unsaid => call.ast.fn_expr,
                .unread => |value| value,
            };
            reader.refuse(.write_rows_unstated, tree.nodeToSpan(at), form);
        }
    }

    /// The statement's form when it can miss, for the words. Null for an
    /// INSERT of one row, and for what is no write, which the server says.
    fn rows_form(reader: *const Reader, node: Node.Index) error{OutOfMemory}!?[]const u8 {
        const text = try text_read(reader.arena, reader.tree, node, 0) orelse
            return "a write whose SQL is not written out here";
        return sql.rows_form(sql.statement_read(text));
    }

    fn refuse(
        reader: *const Reader,
        kind: diagnostic.Kind,
        at: Ast.Span,
        name: []const u8,
    ) void {
        const span: Span = .{ .start = at.start, .end = at.end };
        reader.diagnostics.add(diagnostic.make(kind, reader.phase.file_index, span, .{
            .annotation = reader.phase.span,
            .name = name,
        }));
    }
};

fn token_within(tree: *const Ast, token: Ast.TokenIndex, node: Node.Index) bool {
    return token >= tree.firstToken(node) and token <= tree.lastToken(node);
}

/// The words of a `catch` whose error goes nowhere; null for any other.
fn silent(tree: *const Ast, caught: Node.Index) ?[]const u8 {
    const data = tree.nodes.items(.data)[caught];
    return switch (tree.nodes.items(.tag)[caught]) {
        .@"return" => if (data.lhs == 0) "catch return" else null,
        .block_two, .block_two_semicolon => block: {
            if (data.lhs == 0 and data.rhs == 0) break :block "catch {}";
            // A `return` alone in it says no more for the braces.
            const alone = data.rhs == 0 and tree.nodes.items(.tag)[data.lhs] == .@"return";
            const value = if (alone) tree.nodes.items(.data)[data.lhs].lhs else 0;
            break :block if (alone and value == 0) "catch return" else null;
        },
        .unreachable_literal => "catch unreachable",
        else => null,
    };
}

/// The name of a function's second parameter: a handle's `db`.
fn parameter_second(tree: *const Ast, declaration: Node.Index) ?[]const u8 {
    var buffer: [1]Node.Index = undefined;
    const prototype = tree.fullFnProto(&buffer, declaration) orelse return null;
    var parameters = prototype.iterate(tree);
    _ = parameters.next() orelse return null;
    const second = parameters.next() orelse return null;
    return tree.tokenSlice(second.name_token orelse return null);
}

/// Whether `node` is `<db>.execute`.
fn execute_is(tree: *const Ast, node: Node.Index, db: []const u8) bool {
    if (tree.nodes.items(.tag)[node] != .field_access) return false;
    const data = tree.nodes.items(.data)[node];
    if (!std.mem.eql(u8, tree.tokenSlice(data.rhs), "execute")) return false;
    if (tree.nodes.items(.tag)[data.lhs] != .identifier) return false;
    return std.mem.eql(u8, tree.getNodeSource(data.lhs), db);
}

const RowsSaid = union(enum) {
    /// A whole number written out, or `.any`.
    said,
    /// The options have no `rows`, or are not written out at the call.
    unsaid,
    /// `rows` is something else: the value, to refuse it there.
    unread: Node.Index,
};

fn rows_said(tree: *const Ast, arguments: []const Node.Index) RowsSaid {
    if (arguments.len < 3) return .unsaid;
    var buffer: [2]Node.Index = undefined;
    const options = tree.fullStructInit(&buffer, arguments[2]) orelse return .unsaid;
    for (options.ast.fields) |value| {
        // `.rows = 1`: the name is two tokens before its value.
        const name = tree.tokenSlice(tree.firstToken(value) - 2);
        if (!std.mem.eql(u8, name, "rows")) continue;
        const text = tree.getNodeSource(value);
        switch (tree.nodes.items(.tag)[value]) {
            .enum_literal => if (std.mem.eql(u8, text, ".any")) return .said,
            .number_literal => if (std.fmt.parseInt(u32, text, 0)) |_| {
                return .said;
            } else |_| {},
            else => {},
        }
        return .{ .unread = value };
    }
    return .unsaid;
}

/// How many constants may name one another before the text itself: more is
/// read as not written out. It bounds the calls of `text_read`.
const text_depth_max = 16;

/// The text of an expression the build reads whole: a string, one of
/// several lines, some joined by `++`, or a constant of the file that is
/// one. Null for any other.
fn text_read(
    arena: std.mem.Allocator,
    tree: *const Ast,
    node: Node.Index,
    depth: u8,
) error{OutOfMemory}!?[]const u8 {
    if (depth == text_depth_max) return null;
    const data = tree.nodes.items(.data)[node];
    switch (tree.nodes.items(.tag)[node]) {
        .string_literal => {
            const text = tree.getNodeSource(node);
            return std.zig.string_literal.parseAlloc(arena, text) catch |err| switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidLiteral => null,
            };
        },
        .multiline_string_literal => {
            var text = std.ArrayList(u8).init(arena);
            for (data.lhs..data.rhs + 1) |token| {
                if (text.items.len > 0) try text.append('\n');
                // Past its `\\`.
                const line = tree.tokenSlice(@intCast(token));
                try text.appendSlice(std.mem.trimRight(u8, line[2..], "\r\n"));
            }
            return text.items;
        },
        .array_cat => {
            const before = try text_read(arena, tree, data.lhs, depth + 1) orelse return null;
            const after = try text_read(arena, tree, data.rhs, depth + 1) orelse return null;
            return try std.mem.concat(arena, u8, &.{ before, after });
        },
        .grouped_expression => return text_read(arena, tree, data.lhs, depth + 1),
        .identifier => {
            const name = tree.getNodeSource(node);
            for (tree.rootDecls()) |declaration| {
                const variable = tree.fullVarDecl(declaration) orelse continue;
                if (tree.tokens.items(.tag)[variable.ast.mut_token] != .keyword_const) continue;
                if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
                assert(variable.ast.init_node != 0);
                return text_read(arena, tree, variable.ast.init_node, depth + 1);
            }
            return null;
        },
        else => return null,
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// What one phase is refused for: each kind, and the text it points at.
const Refused = struct { diagnostic.Kind, []const u8, []const u8 };

fn refusals_expect(source: []const u8, expected: []const Refused) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: Diagnostics = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    const errors = try scanner.file_scan(
        arena,
        &diagnostics,
        0,
        source,
        "src/a.zig",
        &annotations,
    );
    try testing.expectEqual(0, errors);
    errdefer std.debug.print("in:\n{s}\n", .{source});
    for (annotations.items) |*phase| try check(arena, &diagnostics, phase, source);
    try testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors[0..expected.len]) |wanted, found| {
        const kind, const at, const name = wanted;
        try testing.expectEqual(kind, found.kind);
        try testing.expectEqualStrings(at, source[found.span.start..found.span.end]);
        try testing.expectEqualStrings(name, found.name.slice());
    }
}

/// A phase whose body is `body`, and a helper after it.
fn phase_source(comptime phase: []const u8, comptime body: []const u8) []const u8 {
    const declared = .{
        .route = "// match GET /a\npub fn route(params: P, body: []const u8) ?t.Message",
        .prefetch = "pub fn prefetch(ctx: R, storage: *t.Storage) t.Queries(Prefetch)",
        .handle = "pub fn handle(ctx: C, db: *t.Db) t.HandleResult",
        .render = "pub fn render(ctx: C, page: *t.Page) void",
    };
    return "// [" ++ phase ++ "] .get_a\n" ++ @field(declared, phase) ++ " {\n" ++ body ++
        "\n}\n\nfn helper() !void {\n    try other();\n    other() catch {};\n" ++
        "    other() catch return;\n    other() catch unreachable;\n}\n";
}

test "phase errors: a catch that says nothing is refused in each phase, and a helper is not" {
    inline for (.{ "route", "prefetch", "handle", "render" }) |phase| {
        try refusals_expect(comptime phase_source(phase, "    a() catch return;"), &.{
            .{ .phase_catch_silent, "catch return", "catch return" },
        });
        try refusals_expect(comptime phase_source(phase, "    a() catch {};"), &.{
            .{ .phase_catch_silent, "catch {}", "catch {}" },
        });
        try refusals_expect(
            comptime phase_source(phase, "    const b = a() catch unreachable;"),
            &.{.{ .phase_catch_silent, "catch unreachable", "catch unreachable" }},
        );
        // Naming the error and not using it says no more.
        try refusals_expect(comptime phase_source(phase, "    a() catch |err| {};"), &.{
            .{ .phase_catch_silent, "catch |err| {}", "catch {}" },
        });
        // Nor do braces around the return.
        const lines = "catch {\n        return;\n    }";
        inline for (.{
            .{ "catch { return; }", "catch { return; }" },
            .{ "catch |err| { return; }", "catch |err| { return; }" },
            // Of several lines, the first is pointed at.
            .{ lines, "catch {" },
        }) |case| {
            const caught, const at = case;
            try refusals_expect(comptime phase_source(phase, "    a() " ++ caught ++ ";"), &.{
                .{ .phase_catch_silent, at, "catch return" },
            });
        }
    }
}

test "phase errors: a catch that settles the error is left alone" {
    inline for (.{
        .{ "route", "    const b = a() catch return null;" },
        .{ "handle", "    a() catch return .{ .status = .bad };" },
        .{ "handle", "    const b = a() catch 0;" },
        .{ "route", "    const b = a() catch { return null; };" },
        .{ "handle", "    a() catch { return .{ .status = .bad }; };" },
        .{ "render", "    a() catch { page.html(\"\", .{}); };" },
        .{ "render", "    a() catch {\n        page.html(\"\", .{});\n        return;\n    };" },
        .{ "render", "    const b = a() catch |err| switch (err) {\n        else => 0,\n    };" },
        // Code after a return: the compiler refuses it.
        .{ "render", "    a() catch { return; b(); };" },
        // What is said to be unreachable is no error here.
        .{ "render", "    const b = c orelse unreachable;" },
        .{ "handle", "    // a() catch {};\n    b(\"catch {}\");" },
    }) |case| {
        try refusals_expect(comptime phase_source(case[0], case[1]), &.{});
    }
}

test "phase errors: a try, which no phase can use, but a function in it can" {
    inline for (.{
        .{ "route", "`catch return null;`" },
        .{ "prefetch", "do what can fail in the route, which returns null" },
        .{ "handle", "`catch return .{ .status = .not_read };`" },
        .{
            "render",
            "`catch { page.html(\"<p>It could not be shown.</p>\", .{}); return; };`",
        },
    }) |case| {
        const phase, const words = case;
        try refusals_expect(comptime phase_source(phase, "    const b = try a();"), &.{
            .{ .phase_try, "try", words },
        });
        try refusals_expect(comptime phase_source(phase, "    const S = struct {\n" ++
            "        fn b() !void {\n            try a();\n            a() catch {};\n" ++
            "        }\n    };\n    S.b() catch |err| said(err);"), &.{});
    }
}

test "write rows: a write that can miss says them, in the third argument" {
    const update = "    db.execute(\"UPDATE a SET b = 1 WHERE id = ?1\", .{ctx.id}, ";
    inline for (.{ ".{ .rows = 1 });", ".{ .rows = 0 });", ".{ .rows = .any });" }) |options| {
        try refusals_expect(comptime phase_source("handle", update ++ options), &.{});
    }
    const unstated: Refused = .{ .write_rows_unstated, "db.execute", "an UPDATE" };
    // `other` is not said at the call.
    inline for (.{ ".{});", "other);" }) |options| {
        try refusals_expect(comptime phase_source("handle", update ++ options), &.{unstated});
    }
    // A count that is not written out is refused where it is.
    inline for (.{ "n", ".all", "-1", "4294967296", "1.5" }) |rows| {
        const source = comptime phase_source("handle", update ++ ".{ .rows = " ++ rows ++ " });");
        try refusals_expect(source, &.{.{ .write_rows_unstated, rows, "an UPDATE" }});
    }
}

test "write rows: which statements can miss, however their text is written" {
    inline for (.{
        .{ "\"INSERT INTO a VALUES (?1)\"", "" },
        .{ "\"INSERT INTO a \" ++ \"VALUES (?1)\"", "" },
        .{ "\"INSERT INTO a \" ++\n        \"VALUES (?1), (?2)\"", "an INSERT of several rows" },
        .{ "(\"DELETE \" ++ \"FROM a\")", "a DELETE" },
        .{ "\n        \\\\UPDATE a\n        \\\\SET b = 1\n    ", "an UPDATE" },
        .{
            "\"INSERT INTO a VALUES (?1) \" ++ \"ON CONFLICT DO NOTHING\"",
            "an INSERT ... ON CONFLICT",
        },
        .{ "\"INSERT OR IGNORE INTO a VALUES (?1)\"", "an INSERT OR IGNORE" },
        .{ "added", "" },
        .{ "deleted", "a DELETE" },
        .{ "made(1)", "a write whose SQL is not written out here" },
        .{ "Other.text", "a write whose SQL is not written out here" },
    }) |case| {
        const text, const form = case;
        const source = comptime phase_source("handle", "    db.execute(" ++ text ++
            ", .{ctx.id}, .{});") ++ "const added = \"INSERT INTO a VALUES (?1)\";\n" ++
            "const deleted = \"DELETE \" ++ \"FROM a\";\n";
        try refusals_expect(source, if (form.len == 0) &.{} else &.{
            .{ .write_rows_unstated, "db.execute", form },
        });
    }
}
