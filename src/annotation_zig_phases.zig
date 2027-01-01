//! What the build holds the route and the handle of a Zig action to when it
//! runs in a program beside the server (`annotation_placement.zig`), before
//! that program is compiled.
//!
//! - A handle's write that can miss says its rows, as a TypeScript one does
//!   (`annotation_handle_checks.write_rows_check`), `.{ .rows = 1 }` or
//!   `.{ .rows = .any }`, the third argument of `db.execute`.
//! - A status that is not `ok` after a write says `.keep = true`, or the
//!   write is lost (`annotation_handle_checks.refusal_after_write_check`).
//! - A name a route gives `params.get` is one its match line has.
//!
//! The calls read are those the function makes on its own parameter. One a
//! helper makes is not seen, and neither is one on another name for it.
//!
//! What an action does with an error is not looked for: what a function
//! gives back says what happens next, and the adapter holds it to that when
//! it runs.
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

/// Hold one phase of a Zig action, whose file is `source`, to the above:
/// there is nothing to hold a prefetch or a render to.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    phase: *const Annotation,
    source: []const u8,
) error{OutOfMemory}!void {
    if (phase.phase != .execute and phase.phase != .translate) return;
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
    switch (phase.phase) {
        .execute => {
            try reader.writes_check();
            reader.refusals_check();
        },
        .translate => try reader.params_check(),
        else => unreachable,
    }
}

/// The function whose body's first byte, past its `{`, is at `body_start`.
pub fn function_find(tree: *const Ast, body_start: usize) ?Node.Index {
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

    fn writes_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        const db = parameter_named(tree, reader.declaration, 1) orelse return;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            switch (tag) {
                .call, .call_comma, .call_one, .call_one_comma => {},
                else => continue,
            }
            const node: Node.Index = @intCast(index);
            var buffer: [1]Node.Index = undefined;
            const call = tree.fullCall(&buffer, node).?;
            if (!method_is(tree, call.ast.fn_expr, db, "execute") or !reader.own(node)) continue;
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

    /// A status that is not `ok` after a write, in the same block or one
    /// inside it, loses the write: refused, unless it says `.keep = true`.
    /// And `.keep = true` beside `.ok` says nothing. Only an answer written
    /// out, `return .{ .status = .late };`, is read, and a write in a
    /// branch of its own says nothing of what is after the branch.
    fn refusals_check(reader: *const Reader) void {
        const tree = reader.tree;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            const node: Node.Index = @intCast(index);
            if (tag != .@"return" or !reader.own(node)) continue;
            const value = tree.nodes.items(.data)[node].lhs;
            if (value == 0) continue;
            const answer = answer_read(tree, value) orelse continue;
            const ok = std.mem.eql(u8, answer.status, "ok");
            if (answer.keep) |keep| {
                if (ok) reader.refuse(.keep_without_write, tree.nodeToSpan(keep), "");
                continue;
            }
            if (ok) continue;
            const write = reader.write_before(node) orelse continue;
            const at = tree.nodeToSpan(answer.status_node);
            const lost = tree.nodeToSpan(write);
            reader.diagnostics.add(diagnostic.make(
                .write_before_refusal,
                reader.phase.file_index,
                .{ .start = at.start, .end = at.end },
                .{
                    .annotation = reader.phase.span,
                    .name = answer.status,
                    .related = .{
                        .file = reader.phase.file_index,
                        .span = .{ .start = lost.start, .end = lost.end },
                    },
                },
            ));
        }
    }

    /// The last write whose innermost block or branch holds `node` too,
    /// after it.
    fn write_before(reader: *const Reader, node: Node.Index) ?Node.Index {
        const tree = reader.tree;
        const db = parameter_named(tree, reader.declaration, 1) orelse return null;
        const at = tree.nodes.items(.main_token)[node];
        var found: ?Node.Index = null;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            switch (tag) {
                .call, .call_comma, .call_one, .call_one_comma => {},
                else => continue,
            }
            const call_node: Node.Index = @intCast(index);
            var buffer: [1]Node.Index = undefined;
            const call = tree.fullCall(&buffer, call_node).?;
            if (!method_is(tree, call.ast.fn_expr, db, "execute")) continue;
            if (!reader.own(call_node) or tree.lastToken(call_node) >= at) continue;
            const scope = scope_of(tree, call_node) orelse continue;
            if (!token_within(tree, at, scope)) continue;
            if (found == null or tree.firstToken(call_node) > tree.firstToken(found.?)) {
                found = call_node;
            }
        }
        return found;
    }

    /// Every name a route gives `params.get` is one its match line has: the
    /// path's, or a `// query`'s.
    fn params_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        // A route with no match line is refused for that.
        const match = reader.phase.route_match orelse return;
        const params = parameter_named(tree, reader.declaration, 0) orelse return;
        for (tree.nodes.items(.tag), 0..) |tag, index| {
            switch (tag) {
                .call, .call_comma, .call_one, .call_one_comma => {},
                else => continue,
            }
            const node: Node.Index = @intCast(index);
            var buffer: [1]Node.Index = undefined;
            const call = tree.fullCall(&buffer, node).?;
            if (!method_is(tree, call.ast.fn_expr, params, "get") or !reader.own(node)) continue;
            // Of another shape: the compiler says so.
            if (call.ast.params.len != 1) continue;
            const argument = call.ast.params[0];
            // A name the build cannot read is held to this when it runs
            // (`RouteParams.get`, `packages/zig/src/context.zig`).
            const name = try text_read(reader.arena, tree, argument, 0) orelse continue;
            if (match_names(&match, name)) continue;
            // The words say the name: one of no text is said as it is written.
            const said = if (name.len > 0) name else "\"\"";
            reader.refuse(.route_parameter_unknown, tree.nodeToSpan(argument), said);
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

pub fn token_within(tree: *const Ast, token: Ast.TokenIndex, node: Node.Index) bool {
    return token >= tree.firstToken(node) and token <= tree.lastToken(node);
}

/// The innermost block a call is a statement of. Null when it is a branch
/// of its own, `if (late) db.execute(...);`.
fn scope_of(tree: *const Ast, call: Node.Index) ?Node.Index {
    const token = tree.firstToken(call);
    var innermost: ?Node.Index = null;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        switch (tag) {
            .block, .block_semicolon, .block_two, .block_two_semicolon => {},
            .@"if", .if_simple, .@"while", .while_simple, .while_cont => {},
            .@"for", .for_simple, .switch_case, .switch_case_inline => {},
            .switch_case_one, .switch_case_inline_one, .@"catch", .@"orelse" => {},
            else => continue,
        }
        const node: Node.Index = @intCast(index);
        if (!token_within(tree, token, node)) continue;
        if (innermost) |known| {
            if (!token_within(tree, tree.firstToken(node), known)) continue;
            if (!token_within(tree, tree.lastToken(node), known)) continue;
        }
        innermost = node;
    }
    const scope = innermost orelse return null;
    return switch (tree.nodes.items(.tag)[scope]) {
        .block, .block_semicolon, .block_two, .block_two_semicolon => scope,
        else => null,
    };
}

const Answer = struct { status: []const u8, status_node: Node.Index, keep: ?Node.Index };

/// A handle's answer written out, its status a literal.
fn answer_read(tree: *const Ast, node: Node.Index) ?Answer {
    var buffer: [2]Node.Index = undefined;
    const fields = tree.fullStructInit(&buffer, node) orelse return null;
    var status: ?Node.Index = null;
    var keep: ?Node.Index = null;
    for (fields.ast.fields) |value| {
        const name = tree.tokenSlice(tree.firstToken(value) - 2);
        const text = tree.getNodeSource(value);
        if (std.mem.eql(u8, name, "status")) {
            if (tree.nodes.items(.tag)[value] == .enum_literal) status = value;
        } else if (std.mem.eql(u8, name, "keep")) {
            // `false` is the same as none written.
            if (!std.mem.eql(u8, text, "false")) keep = value;
        }
    }
    const given = status orelse return null;
    return .{ .status = tree.getNodeSource(given)[1..], .status_node = given, .keep = keep };
}

/// Whether the route's match line has a parameter `name`: `:name` in its
/// path, or a `// query name`.
fn match_names(match: *const scanner.RouteMatch, name: []const u8) bool {
    var parts = std.mem.splitScalar(u8, match.pattern, '/');
    while (parts.next()) |part| {
        if (part.len > 1 and part[0] == ':' and std.mem.eql(u8, part[1..], name)) return true;
    }
    for (match.query_params) |query_name| {
        if (std.mem.eql(u8, query_name, name)) return true;
    }
    return false;
}

/// The name of a function's parameter, by its place: a route's `params` is
/// the first, a handle's `db` the second.
pub fn parameter_named(tree: *const Ast, declaration: Node.Index, place: u8) ?[]const u8 {
    var buffer: [1]Node.Index = undefined;
    const prototype = tree.fullFnProto(&buffer, declaration) orelse return null;
    var parameters = prototype.iterate(tree);
    for (0..place) |_| _ = parameters.next() orelse return null;
    const parameter = parameters.next() orelse return null;
    return tree.tokenSlice(parameter.name_token orelse return null);
}

/// Whether `node` is `<object>.<method>`.
pub fn method_is(
    tree: *const Ast,
    node: Node.Index,
    object: []const u8,
    method: []const u8,
) bool {
    if (tree.nodes.items(.tag)[node] != .field_access) return false;
    const data = tree.nodes.items(.data)[node];
    if (!std.mem.eql(u8, tree.tokenSlice(data.rhs), method)) return false;
    if (tree.nodes.items(.tag)[data.lhs] != .identifier) return false;
    return std.mem.eql(u8, tree.getNodeSource(data.lhs), object);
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
pub fn text_read(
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
// For the list an auditor reads
// =====================================================================

/// The SQL one lifecycle of a Zig action gives its database.
pub const Statements = struct {
    found: []const Found = &.{},
    /// There is more than `found`, which the build does not read: SQL that is
    /// not written out in the file, or a database handed to a function.
    more: bool = false,

    pub const Found = struct {
        sql: []const u8,
        /// What the code calls what it gives: the field of the prefetch's
        /// answer, or the constant it is kept in.
        name: ?[]const u8,
    };
};

/// The calls of a database, and the place of the SQL in each
/// (`packages/zig/src/storage.zig`).
const sql_calls = [_]struct { name: []const u8, argument: u8 }{
    .{ .name = "query", .argument = 1 },
    .{ .name = "query_all", .argument = 2 },
    .{ .name = "execute", .argument = 0 },
};

/// What `phase`, a prefetch or a handle of the file `source`, asks of the
/// database it is given, in the order it is written.
pub fn statements_read(
    arena: std.mem.Allocator,
    phase: *const Annotation,
    source: []const u8,
) error{OutOfMemory}!Statements {
    const tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    if (tree.errors.len > 0) return .{ .more = true };
    const declaration = function_find(&tree, phase.binding.function.body.start) orelse
        return .{ .more = true };
    // One with no name is given to nobody: `_: *t.Db`.
    const db = parameter_named(&tree, declaration, 1) orelse return .{};
    if (std.mem.eql(u8, db, "_")) return .{};

    const body = tree.nodes.items(.data)[declaration].rhs;
    var found: std.ArrayListUnmanaged(Statements.Found) = .empty;
    var places: std.ArrayListUnmanaged(Ast.TokenIndex) = .empty;
    var calls: u32 = 0;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        switch (tag) {
            .call, .call_comma, .call_one, .call_one_comma => {},
            else => continue,
        }
        const node: Node.Index = @intCast(index);
        const first = tree.firstToken(node);
        if (!token_within(&tree, first, body)) continue;
        var buffer: [1]Node.Index = undefined;
        const call = tree.fullCall(&buffer, node).?;
        const argument = for (sql_calls) |known| {
            if (method_is(&tree, call.ast.fn_expr, db, known.name)) break known.argument;
        } else continue;
        calls += 1;
        // Of another shape: the compiler says so.
        if (call.ast.params.len <= argument) continue;
        const text = try text_read(arena, &tree, call.ast.params[argument], 0) orelse continue;
        // The parser's nodes are not in the file's order.
        const at = for (places.items, 0..) |other, place| {
            if (other > first) break place;
        } else places.items.len;
        try places.insert(arena, at, first);
        try found.insert(arena, at, .{ .sql = text, .name = name_given(&tree, first) });
    }
    // Each call names it once, and so does whatever else is done with it.
    var named: u32 = 0;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .identifier) continue;
        const token = tree.nodes.items(.main_token)[index];
        if (!token_within(&tree, token, body)) continue;
        if (std.mem.eql(u8, tree.tokenSlice(token), db)) named += 1;
    }
    assert(named >= calls);
    return .{ .found = found.items, .more = named > found.items.len };
}

/// `.item = db.query(...)`, `const item = db.query(...)`: the name before the
/// call's first token.
fn name_given(tree: *const Ast, first: Ast.TokenIndex) ?[]const u8 {
    if (first < 2) return null;
    const tags = tree.tokens.items(.tag);
    if (tags[first - 1] != .equal or tags[first - 2] != .identifier) return null;
    return tree.tokenSlice(first - 2);
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// What a file is refused for: each kind, and the text it points at.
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

/// A handle whose body is `body`.
fn handle_source(comptime body: []const u8) []const u8 {
    return "// [handle] .get_a\npub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n" ++
        body ++ "\n}\n\n";
}

test "write rows: a write that can miss says them, in the third argument" {
    const update = "    db.execute(\"UPDATE a SET b = 1 WHERE id = ?1\", .{ctx.id}, ";
    inline for (.{ ".{ .rows = 1 });", ".{ .rows = 0 });", ".{ .rows = .any });" }) |options| {
        try refusals_expect(comptime handle_source(update ++ options), &.{});
    }
    const unstated: Refused = .{ .write_rows_unstated, "db.execute", "an UPDATE" };
    // `other` is not said at the call.
    inline for (.{ ".{});", "other);" }) |options| {
        try refusals_expect(comptime handle_source(update ++ options), &.{unstated});
    }
    // A count that is not written out is refused where it is.
    inline for (.{ "n", ".all", "-1", "4294967296", "1.5" }) |rows| {
        const source = comptime handle_source(update ++ ".{ .rows = " ++ rows ++ " });");
        try refusals_expect(source, &.{.{ .write_rows_unstated, rows, "an UPDATE" }});
    }
}

test "a refusal after a write: refused where the write is on its way, unless it keeps it" {
    const write = "    db.execute(\"INSERT INTO a VALUES (?1)\", .{ctx.id}, .{});\n";
    const late = "return .{ .status = .late };";
    const lost: []const Refused = &.{.{ .write_before_refusal, ".late", "late" }};
    inline for (.{
        .{ write ++ late, lost },
        .{ write ++ "if (ctx.late) " ++ late, lost },
        .{ "if (ctx.late) {\n" ++ write ++ late ++ "\n}", lost },
        .{ write ++ "if (ctx.late) { const a = 1; _ = a; " ++ late ++ " }", lost },
        .{ late ++ write, &.{} },
        .{ write ++ "return .{ .status = .ok };", &.{} },
        .{ write ++ "return .{ .status = .late, .keep = true };", &.{} },
        .{ write ++ "return .{ .status = .late, .keep = false };", lost },
        // The write's branch has its own answer, or is not every way here.
        .{ "if (ctx.a) {\n" ++ write ++ "}\n" ++ late, &.{} },
        .{ "if (ctx.a)\n" ++ write ++ late, &.{} },
        .{
            write ++ "return .{ .status = .ok, .keep = true };",
            &.{.{ .keep_without_write, "true", "" }},
        },
    }) |case| {
        const body, const expected = case;
        errdefer std.debug.print("of:\n{s}\n", .{body});
        try refusals_expect(comptime handle_source(body), expected);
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
        const source = comptime handle_source("    db.execute(" ++ text ++
            ", .{ctx.id}, .{});") ++ "const added = \"INSERT INTO a VALUES (?1)\";\n" ++
            "const deleted = \"DELETE \" ++ \"FROM a\";\n";
        try refusals_expect(source, if (form.len == 0) &.{} else &.{
            .{ .write_rows_unstated, "db.execute", form },
        });
    }
}

/// A route of `GET /items/:id` with `// query before`, whose body is `body`.
fn route_source(comptime body: []const u8) []const u8 {
    return "// [route] .get_a\n// match GET /items/:id\n// query before\n" ++
        "pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {\n" ++ body ++ "\n}\n\n";
}

test "route parameters: a name that is not in the match line is refused where it is written" {
    inline for (.{
        "    _ = params.get(\"id\");",
        "    _ = params.get(\"before\");",
        "    _ = params.get(known);",
        // Not read here: the request that runs it fails.
        "    _ = params.get(name(1));",
        "    _ = params.get(Other.name);",
        // Another thing's.
        "    _ = other.get(\"idd\");",
        "    _ = params.other(\"idd\");",
        "    const Inner = struct { fn f(x: X) void { _ = x.get(\"idd\"); } };",
    }) |body| {
        const source = comptime route_source(body) ++ "const known = \"id\";\n";
        try refusals_expect(source, &.{});
    }
    inline for (.{
        .{ "\"idd\"", "idd" },
        .{ "\"ID\"", "ID" },
        .{ "\":id\"", ":id" },
        .{ "\"items\"", "items" },
        .{ "\"\"", "\"\"" },
        .{ "\"be\" ++ \"fore_id\"", "before_id" },
        .{ "unknown", "other" },
    }) |case| {
        const text, const name = case;
        const source = comptime route_source("    _ = params.get(" ++ text ++ ") orelse \"\";") ++
            "const unknown = \"other\";\n";
        try refusals_expect(source, &.{.{ .route_parameter_unknown, text, name }});
    }
}

test "statements: a lifecycle's SQL in order, its names, and what is not read" {
    const source =
        \\const named = "SELECT 3";
        \\// [prefetch] .get_a
        \\pub fn prefetch(ctx: R, storage: *t.Storage) t.Queries(P) {
        \\    const first = storage.query(A, "SELECT 1", .{});
        \\    return .{ .b = first, .c = storage.query_all(A, 5,
        \\        \\SELECT 2
        \\        \\  LIMIT 5
        \\    , .{}), .d = storage.query(A, named, .{ctx.id}) };
        \\}
        \\// [handle] .get_a
        \\pub fn handle(ctx: C, db: *t.Db) t.HandleResult {
        \\    db.execute("DELETE FROM a", .{}, .{ .rows = .any });
        \\    save(db, ctx);
        \\}
        \\// [render] .get_a
        \\pub fn render(_: C, _: *t.Page) void {}
    ;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: Diagnostics = .{};
    var phases = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &phases);

    const prefetch = try statements_read(arena, &phases.items[0], source);
    try testing.expect(!prefetch.more);
    try testing.expectEqualDeep(@as([]const Statements.Found, &.{
        .{ .sql = "SELECT 1", .name = "first" },
        .{ .sql = "SELECT 2\n  LIMIT 5", .name = "c" },
        .{ .sql = "SELECT 3", .name = "d" },
    }), prefetch.found);

    const handle = try statements_read(arena, &phases.items[1], source);
    try testing.expect(handle.more);
    try testing.expectEqual(1, handle.found.len);
    try testing.expectEqual(null, handle.found[0].name);
}
