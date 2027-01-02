//! What the build holds a project's Zig to when it runs in a program beside
//! the server (`annotation_placement.zig`), before that program is compiled.
//!
//! - A handle's write that can miss says its rows, as a TypeScript one does
//!   (`annotation_handle_checks.write_rows_check`), `.{ .rows = 1 }` or
//!   `.{ .rows = .any }`, the third argument of `db.execute`.
//! - A status that is not `ok` after a write says `.keep = true`, or the
//!   write is lost (`annotation_handle_checks.refusal_after_write_check`).
//! - A name a route gives `params.get` is one its match line has.
//! - A worker reads with SQL written out, and each is a SELECT.
//! - A [handle] alone starts a worker, `t.worker.<name>(...)`, one the scan
//!   has; a [worker] alone names an action, `t.action.<name>(...)`. `t` is
//!   the file's name for the SDK, `const t = @import(...)` at its top.
//!
//! It also reads, for the tables the build writes, the actions a worker
//! names and the type of a function's first parameter.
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

const body_checks = @import("annotation_body_checks.zig");
const call_shape = @import("annotation_call_shape.zig");
const diagnostic = @import("build_diagnostic.zig");
const mistakes = @import("annotation_mistakes.zig");
const native_sql = @import("annotation_native_sql.zig");
const outside = @import("annotation_zig_outside.zig");
const product = @import("product.zig");
const scanner = @import("annotation_scanner.zig");
const sql = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const Span = diagnostic.Span;

/// Hold one function of a Zig action, whose file is `source`, to the above,
/// but for its uses of the SDK (`uses_check`).
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    phase: *const Annotation,
    source: []const u8,
) error{OutOfMemory}!void {
    if (phase.phase == .cron) return;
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
    try outside.check(arena, diagnostics, phase, &tree, declaration);
    switch (phase.phase) {
        .execute => {
            try reader.writes_check();
            try reader.refusals_check();
            try reader.statuses_check();
        },
        .translate => try reader.params_check(),
        .worker => try reader.reads_check(),
        .prefetch, .render => {},
        .cron => unreachable,
    }
}

/// Every use of the SDK's `worker` and `action` in a file: a call of a name
/// written out, `t.worker.<name>(...)` in the own code of a [handle] and
/// `t.action.<name>(...)` in that of a [worker], so that the build sees
/// each worker a handle starts and each action a worker names. Either may
/// be named at the file's top, `const action = t.action;`, and then is that
/// word. What is started is a [worker] of the scan; what a worker names is held to
/// `annotation_binding.worker_targets_check`.
///
/// `read` says what `annotations` are of: of the `project`, or of this
/// `file` alone. Which workers there are, the file alone does not say: one
/// it does not have may be another's.
pub fn uses_check(
    arena: std.mem.Allocator,
    diagnostics: *Diagnostics,
    file_index: u16,
    file: scanner.CodeRecord,
    annotations: []const Annotation,
    read: enum { file, project },
) error{OutOfMemory}!void {
    // Most files have neither word: they are not parsed again.
    if (std.mem.indexOf(u8, file.code, body_checks.primitive_worker) == null and
        std.mem.indexOf(u8, file.code, body_checks.primitive_operation) == null) return;
    var tree = try Ast.parse(arena, try arena.dupeZ(u8, file.code), .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .field_access and tag != .identifier) continue;
        const node: Node.Index = @intCast(index);
        const starts = sdk_word_is(&tree, node, body_checks.primitive_worker);
        if (!starts and !sdk_word_is(&tree, node, body_checks.primitive_operation)) continue;
        // What names it is read where the name is used.
        const member = if (starts)
            body_checks.primitive_worker
        else
            body_checks.primitive_operation;
        if (tag == .field_access and file_constant_of(&tree, node, member)) continue;

        const inside = function_own_phase(
            &tree,
            annotations,
            file_index,
            if (starts) .execute else .worker,
            node,
        );
        const start = node_span(&tree, node).start;
        if (!inside and body_checks.function_refused_above(file.path, annotations, start)) continue;
        const named = member_called(&tree, node);
        const kind: diagnostic.Kind = if (!inside)
            if (starts) .worker_used_outside_handle else .action_used_outside_worker
        else if (named == null)
            if (starts) .worker_not_called else .action_not_called
        else if (starts and read == .project and
            !scanner.worker_declared(annotations, named.?.text(file.code)))
            .worker_not_declared
        else
            continue;
        const at = if (kind == .worker_not_declared) named.? else node_span(&tree, node);
        const name = if (kind == .worker_not_declared) at.text(file.code) else "";
        diagnostics.add(diagnostic.make(kind, file_index, at, .{
            .annotation = body_checks.annotation_around(file.path, annotations, at.start),
            .name = name,
            .related = if (kind == .worker_not_declared) scanner.annotation_place(
                mistakes.annotation_near(annotations, name, .worker),
            ) else null,
        }));
    }
}

/// What a Zig file does with packed files, as the build needs it to know:
/// a project that takes or shows them has a server with a store, and one
/// that deletes them is started with the days they are kept.
pub const PacksUse = struct {
    /// `ctx.packs`, `page.pack`, or the SDK's `pack`, `unpack` or
    /// `pack_delete`: written anywhere.
    used: bool = false,
    /// `t.pack_delete(...)`, each with the action whose handle it is in,
    /// null in a helper.
    deletes: []const ?[]const u8 = &.{},
};

const packs_word = "packs";
const pack_word = "pack";
const unpack_word = "unpack";
const pack_delete_word = "pack_delete";

pub fn packs_use(
    arena: std.mem.Allocator,
    file_index: u16,
    source: []const u8,
    annotations: []const Annotation,
) error{OutOfMemory}!PacksUse {
    // Most files have no such word: they are not parsed again.
    if (std.mem.indexOf(u8, source, pack_word) == null) return .{};
    var tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return .{};
    var use: PacksUse = .{};
    var deletes = std.ArrayList(?[]const u8).init(arena);
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .field_access) continue;
        const node: Node.Index = @intCast(index);
        const member = tree.tokenSlice(tree.nodes.items(.data)[node].rhs);
        if (std.mem.eql(u8, member, packs_word)) use.used = true;
        if (std.mem.eql(u8, member, pack_word)) use.used = true;
        if (sdk_member_is(&tree, node, unpack_word)) use.used = true;
        if (!sdk_member_is(&tree, node, pack_delete_word)) continue;
        use.used = true;
        try deletes.append(for (annotations) |*ann| {
            if (ann.phase != .execute or ann.file_index != file_index) continue;
            if (ann.binding != .function) continue;
            const body_start = ann.binding.function.body.start;
            const declaration = function_find(&tree, body_start) orelse continue;
            if (own_code(&tree, declaration, node)) break ann.operation;
        } else null);
    }
    use.deletes = deletes.items;
    return use;
}

test "packs_use: what a Zig file does with packed files" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const sdk = "const t = @" ++ "import(\"" ++ product.package ++ "\");\n";
    const none = sdk ++ comptime handle_source("    _ = db;");
    const taken = sdk ++ comptime handle_source("    _ = ctx.packs.photo;");
    const shown = sdk ++ comptime handle_source("    page.pack(name, .{});");
    // In no handle of the scan: a helper's.
    const deleted = sdk ++ comptime handle_source("    t.pack_delete(name, .{});");
    // Another thing's `pack_delete` is not the SDK's.
    const other = sdk ++ comptime handle_source("    ctx.pack.pack_delete(name, .{});");
    inline for (.{ none, taken, shown, deleted, other }, 0..) |source, index| {
        const use = try packs_use(arena, 0, source, &.{});
        try std.testing.expectEqual(index > 0, use.used);
        try std.testing.expectEqual(@intFromBool(index == 3), use.deletes.len);
        if (index == 3) try std.testing.expectEqual(null, use.deletes[0]);
    }
}

/// The actions a worker's own code names, `t.action.<name>(...)` or by the
/// file's name for `t.action`, in the order it names them, once each:
/// where each name is in `source`, the worker's file. None when the file
/// does not parse.
pub fn actions_named(
    arena: std.mem.Allocator,
    source: []const u8,
    worker: *const Annotation,
) error{OutOfMemory}![]const Span {
    assert(worker.phase == .worker);
    var tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return &.{};
    const body_start = worker.binding.function.body.start;
    const declaration = function_find(&tree, body_start) orelse return &.{};
    var names = std.ArrayList(Span).init(arena);
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .field_access and tag != .identifier) continue;
        const node: Node.Index = @intCast(index);
        if (!sdk_word_is(&tree, node, body_checks.primitive_operation)) continue;
        if (!own_code(&tree, declaration, node)) continue;
        const name = member_called(&tree, node) orelse continue;
        for (names.items) |known| {
            if (std.mem.eql(u8, known.text(source), name.text(source))) break;
        } else try names.append(name);
    }
    return names.items;
}

/// The name of the type of a function's first parameter, when it is one
/// identifier that names a `pub const` at the top of the function's file,
/// `source`. Null for any other, which no other file can name.
pub fn context_type(
    arena: std.mem.Allocator,
    source: []const u8,
    phase: *const Annotation,
) error{OutOfMemory}!?[]const u8 {
    // The name given back is of this copy.
    const text = try arena.dupeZ(u8, source);
    var tree = try Ast.parse(arena, text, .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return null;
    const declaration = function_find(&tree, phase.binding.function.body.start) orelse return null;
    var buffer: [1]Node.Index = undefined;
    const prototype = tree.fullFnProto(&buffer, declaration) orelse return null;
    var parameters = prototype.iterate(&tree);
    const parameter = parameters.next() orelse return null;
    // `anytype` has none.
    if (parameter.type_expr == 0) return null;
    if (tree.nodes.items(.tag)[parameter.type_expr] != .identifier) return null;
    const name = tree.getNodeSource(parameter.type_expr);
    const variable = constant_find(&tree, name) orelse return null;
    return if (variable.visib_token == null) null else name;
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
        return own_code(reader.tree, reader.declaration, node);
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
            const text = try text_read(reader.arena, tree, call.ast.params[0], 0) orelse "";
            var made = diagnostic.make(
                .write_rows_unstated,
                reader.phase.file_index,
                node_span(tree, at),
                .{ .annotation = reader.phase.span, .name = form },
            );
            made.help_code = try std.fmt.allocPrint(
                reader.arena,
                "{s}.execute({s}, {s}, .{{ .rows = {s} }})",
                .{
                    db,
                    try sql.shown(reader.arena, tree.getNodeSource(call.ast.params[0]), text),
                    if (call.ast.params.len < 2) ".{...}" else call_shape.shown_text(
                        tree.getNodeSource(call.ast.params[1]),
                        ".{...}",
                    ),
                    if (sql.rows_one(text)) "1" else ".any",
                },
            );
            reader.diagnostics.add(made);
        }
    }

    /// A status that is not `ok` after a write, in the same block or one
    /// inside it, loses the write: refused, unless it says `.keep = true`.
    /// And `.keep = true` beside `.ok` says nothing. Every answer the
    /// handle returns is read (`answers_read`), and every status an
    /// answer chooses between is judged: one branch that loses the write
    /// is refused, and so is a `.keep` beside a choice that has `.ok`. A
    /// write in a branch of its own says nothing of what is after the
    /// branch.
    fn refusals_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        const answers = try answers_read(reader.arena, tree, reader.declaration);
        for (answers.written) |answer| {
            const status = field_of(tree, answer.node, "status") orelse continue;
            var literals = std.ArrayList(Node.Index).init(reader.arena);
            // One that is not read is refused (`statuses_check`).
            if (!try status_branches(tree, status, &literals)) continue;
            const ok = for (literals.items) |literal| {
                if (std.mem.eql(u8, literal_name(tree, literal), "ok")) break true;
            } else false;
            if (keep_of(tree, answer.node)) |keep| {
                if (ok) reader.refuse(.keep_without_write, tree.nodeToSpan(keep), "");
                continue;
            }
            const write = reader.write_before(answer.returned) orelse continue;
            const lost = tree.nodeToSpan(write);
            for (literals.items) |literal| {
                const name = literal_name(tree, literal);
                if (std.mem.eql(u8, name, "ok")) continue;
                const at = tree.nodeToSpan(literal);
                reader.diagnostics.add(diagnostic.make(
                    .write_before_refusal,
                    reader.phase.file_index,
                    .{ .start = at.start, .end = at.end },
                    .{
                        .annotation = reader.phase.span,
                        .name = name,
                        .related = .{
                            .file = reader.phase.file_index,
                            .span = .{ .start = lost.start, .end = lost.end },
                        },
                    },
                ));
            }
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

    /// Every read a worker makes, `db.query(Row, sql, ...)` and
    /// `db.query_all(Row, max, sql, ...)`, has SQL the build reads, and it
    /// is a SELECT.
    fn reads_check(reader: *const Reader) error{OutOfMemory}!void {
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
            const place: u8 = if (method_is(tree, call.ast.fn_expr, db, "query"))
                1
            else if (method_is(tree, call.ast.fn_expr, db, "query_all"))
                2
            else
                continue;
            if (!reader.own(node)) continue;
            // Of another shape: the compiler says so.
            if (call.ast.params.len <= place) continue;
            const argument = call.ast.params[place];
            const text = try text_read(reader.arena, tree, argument, 0) orelse {
                reader.refuse(.worker_sql_not_literal, tree.nodeToSpan(argument), "");
                continue;
            };
            if (sql.statement_read(text).verb == .select) continue;
            reader.refuse(.worker_sql_not_select, tree.nodeToSpan(argument), "");
        }
    }

    /// The statement's form when it can miss, for the words. Null for an
    /// INSERT of one row, and for what is no write, which the server says.
    fn rows_form(reader: *const Reader, node: Node.Index) error{OutOfMemory}!?[]const u8 {
        const text = try text_read(reader.arena, reader.tree, node, 0) orelse
            return "a write whose SQL is not written out here";
        return sql.rows_form(sql.statement_read(text));
    }

    /// A status that no answer writes out, nor chooses between statuses
    /// written out, is one the build cannot read: the render is not held
    /// to it, and the server would refuse it when it is answered.
    fn statuses_check(reader: *const Reader) error{OutOfMemory}!void {
        const tree = reader.tree;
        const answers = try answers_read(reader.arena, tree, reader.declaration);
        // An answer the build cannot follow has a status it cannot read.
        for (answers.unread) |value| {
            reader.refuse(.status_not_literal, tree.nodeToSpan(value), "");
        }
        var literals = std.ArrayList(Node.Index).init(reader.arena);
        for (answers.written) |answer| {
            const value = field_of(tree, answer.node, "status") orelse continue;
            if (try status_branches(tree, value, &literals)) continue;
            reader.refuse(.status_not_literal, tree.nodeToSpan(value), "");
        }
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

/// The statuses of a [handle]'s answers, each written out: alone,
/// `.status = .ok`, or chosen by an expression whose every branch is one,
/// `.status = if (full) .sold_out else .ok`, or a `switch` of such. Only
/// what the handle returns is read (`answers_read`): a struct with a
/// `status` of its own that the handle gives to something else is no
/// answer. Null for a file that is not Zig the build can read.
pub fn statuses_chosen(
    arena: std.mem.Allocator,
    source: []const u8,
    handle: *const Annotation,
) error{OutOfMemory}!?[]const []const u8 {
    assert(handle.phase == .execute);
    const function = switch (handle.binding) {
        .function => |function| function,
        .none, .skipped, .refused => return null,
    };
    var tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return null;
    const declaration = function_find(&tree, function.body.start) orelse return null;
    var literals = std.ArrayList(Node.Index).init(arena);
    const answers = try answers_read(arena, &tree, declaration);
    for (answers.written) |answer| {
        const value = field_of(&tree, answer.node, "status") orelse continue;
        const before = literals.items.len;
        // One that is not read is refused (`Reader.statuses_check`).
        if (!try status_branches(&tree, value, &literals)) literals.shrinkRetainingCapacity(before);
    }
    // In the order they are written: the parser's nodes are not in it.
    std.mem.sort(Node.Index, literals.items, &tree, struct {
        fn before(sorted: *const Ast, a: Node.Index, b: Node.Index) bool {
            const tokens = sorted.nodes.items(.main_token);
            return tokens[a] < tokens[b];
        }
    }.before);
    var names = std.ArrayList([]const u8).init(arena);
    for (literals.items) |literal| {
        const name = literal_name(&tree, literal);
        // `.@""` is no status, and the compiler says so. The tree goes;
        // the names stay.
        if (name.len == 0) continue;
        // Its place is known by where the name is: in `source`, whose bytes
        // the tree's copy has. `.@"error"` is said without its quotes.
        const start = tree.tokens.items(.start)[tree.nodes.items(.main_token)[literal]];
        const plain = std.mem.startsWith(u8, source[start..], name);
        try names.append(if (plain) source[start..][0..name.len] else try arena.dupe(u8, name));
    }
    return names.items;
}

/// One answer of a handle: a struct written out, and the `return` it is
/// the value of, or a branch of the value of.
const Written = struct { node: Node.Index, returned: Node.Index };

const Answers = struct {
    written: []const Written,
    /// What a `return` gives that is no struct written out there, and
    /// does not choose between such: a name, a call.
    unread: []const Node.Index,
};

/// What a handle returns, in its own code: each `return`'s value, a
/// struct written out, or an `if` with an `else` or a `switch` whose
/// every branch is one.
fn answers_read(
    arena: std.mem.Allocator,
    tree: *const Ast,
    declaration: Node.Index,
) error{OutOfMemory}!Answers {
    var written = std.ArrayList(Written).init(arena);
    var unread = std.ArrayList(Node.Index).init(arena);
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        const node: Node.Index = @intCast(index);
        if (tag != .@"return" or !own_code(tree, declaration, node)) continue;
        const value = tree.nodes.items(.data)[node].lhs;
        // No value, or an error: the compiler says so.
        if (value == 0 or tree.nodes.items(.tag)[value] == .error_value) continue;
        const before = written.items.len;
        if (try answer_branches(tree, value, node, &written)) continue;
        written.shrinkRetainingCapacity(before);
        try unread.append(value);
    }
    return .{ .written = written.items, .unread = unread.items };
}

/// Whether `value` is a struct written out, or chooses between such:
/// each is added to `written`.
fn answer_branches(
    tree: *const Ast,
    value: Node.Index,
    returned: Node.Index,
    written: *std.ArrayList(Written),
) error{OutOfMemory}!bool {
    var buffer: [2]Node.Index = undefined;
    if (tree.fullStructInit(&buffer, value) != null) {
        try written.append(.{ .node = value, .returned = returned });
        return true;
    }
    switch (tree.nodes.items(.tag)[value]) {
        .grouped_expression => {
            const inner = tree.nodes.items(.data)[value].lhs;
            return answer_branches(tree, inner, returned, written);
        },
        .if_simple, .@"if" => {
            const chosen = tree.fullIf(value).?;
            if (chosen.ast.else_expr == 0) return false;
            return try answer_branches(tree, chosen.ast.then_expr, returned, written) and
                try answer_branches(tree, chosen.ast.else_expr, returned, written);
        },
        .@"switch", .switch_comma => {
            const chosen = tree.fullSwitch(value).?;
            for (chosen.ast.cases) |case| {
                const prong = tree.fullSwitchCase(case).?;
                if (!try answer_branches(tree, prong.ast.target_expr, returned, written)) {
                    return false;
                }
            }
            return chosen.ast.cases.len > 0;
        },
        else => return false,
    }
}

/// The value of the field `name` of a struct written out.
fn field_of(tree: *const Ast, answer: Node.Index, name: []const u8) ?Node.Index {
    var buffer: [2]Node.Index = undefined;
    const fields = tree.fullStructInit(&buffer, answer).?;
    for (fields.ast.fields) |value| {
        if (std.mem.eql(u8, tree.tokenSlice(tree.firstToken(value) - 2), name)) return value;
    }
    return null;
}

/// An answer's `.keep`, when it is written and not `false`, which is the
/// same as none written.
fn keep_of(tree: *const Ast, answer: Node.Index) ?Node.Index {
    const keep = field_of(tree, answer, "keep") orelse return null;
    if (std.mem.eql(u8, tree.getNodeSource(keep), "false")) return null;
    return keep;
}

/// The name of a status written out: `.late`, `.@"error"`.
fn literal_name(tree: *const Ast, literal: Node.Index) []const u8 {
    assert(tree.nodes.items(.tag)[literal] == .enum_literal);
    const text = tree.tokenSlice(tree.nodes.items(.main_token)[literal]);
    if (std.mem.startsWith(u8, text, "@\"")) return text[2 .. text.len - 1];
    return text;
}

/// Whether `value` is a status written out, or chooses between such by an
/// `if` with an `else` or by a `switch`: each is added to `literals`.
fn status_branches(
    tree: *const Ast,
    value: Node.Index,
    literals: *std.ArrayList(Node.Index),
) error{OutOfMemory}!bool {
    switch (tree.nodes.items(.tag)[value]) {
        .enum_literal => {
            try literals.append(value);
            return true;
        },
        .grouped_expression => {
            return status_branches(tree, tree.nodes.items(.data)[value].lhs, literals);
        },
        .if_simple, .@"if" => {
            const chosen = tree.fullIf(value).?;
            if (chosen.ast.else_expr == 0) return false;
            return try status_branches(tree, chosen.ast.then_expr, literals) and
                try status_branches(tree, chosen.ast.else_expr, literals);
        },
        .@"switch", .switch_comma => {
            const chosen = tree.fullSwitch(value).?;
            for (chosen.ast.cases) |case| {
                const prong = tree.fullSwitchCase(case).?;
                if (!try status_branches(tree, prong.ast.target_expr, literals)) return false;
            }
            return chosen.ast.cases.len > 0;
        },
        else => return false,
    }
}

/// Whether the node is in the function's body, and not in a function
/// declared there.
pub fn own_code(tree: *const Ast, declaration: Node.Index, node: Node.Index) bool {
    const token = tree.nodes.items(.main_token)[node];
    const body = tree.nodes.items(.data)[declaration].rhs;
    if (!token_within(tree, token, body)) return false;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .fn_decl or index == declaration) continue;
        const inner: Node.Index = @intCast(index);
        if (!token_within(tree, tree.firstToken(inner), body)) continue;
        if (token_within(tree, token, inner)) return false;
    }
    return true;
}

/// Whether the node is the own code of a function of the file under an
/// annotation of `phase`.
fn function_own_phase(
    tree: *const Ast,
    annotations: []const Annotation,
    file_index: u16,
    phase: scanner.Phase,
    node: Node.Index,
) bool {
    for (annotations) |*ann| {
        if (ann.phase != phase or ann.file_index != file_index) continue;
        if (ann.binding != .function) continue;
        const body_start = ann.binding.function.body.start;
        const declaration = function_find(tree, body_start) orelse continue;
        if (own_code(tree, declaration, node)) return true;
    }
    return false;
}

/// Whether `node` is `<sdk>.<member>`: of the file's name for the SDK's
/// module, or of the import written there.
pub fn sdk_member_is(tree: *const Ast, node: Node.Index, member: []const u8) bool {
    assert(tree.nodes.items(.tag)[node] == .field_access);
    const data = tree.nodes.items(.data)[node];
    if (!std.mem.eql(u8, tree.tokenSlice(data.rhs), member)) return false;
    if (sdk_import_is(tree, data.lhs)) return true;
    if (tree.nodes.items(.tag)[data.lhs] != .identifier) return false;
    const variable = constant_find(tree, tree.getNodeSource(data.lhs)) orelse return false;
    return sdk_import_is(tree, variable.ast.init_node);
}

/// Whether `node` is the SDK's `member`: itself, `<sdk>.<member>`, or the
/// file's name for it, `const action = t.action;`. Under another name it is
/// not followed: a handle is taken to write by the word `worker`
/// (`annotation_body_checks.handle_write_word`), and one that read
/// `jobs.charge(...)` would be built as a read. In Zig no name inside hides
/// one of the file's top.
fn sdk_word_is(tree: *const Ast, node: Node.Index, member: []const u8) bool {
    if (tree.nodes.items(.tag)[node] == .field_access) return sdk_member_is(tree, node, member);
    assert(tree.nodes.items(.tag)[node] == .identifier);
    if (!std.mem.eql(u8, tree.getNodeSource(node), member)) return false;
    const variable = constant_find(tree, member) orelse return false;
    const value = variable.ast.init_node;
    if (variable.visib_token != null) return false;
    if (tree.nodes.items(.tag)[value] != .field_access) return false;
    return sdk_member_is(tree, value, member);
}

/// Whether `node`, the SDK's `member`, is the value of the file's constant
/// of that name, which no other file can name.
fn file_constant_of(tree: *const Ast, node: Node.Index, member: []const u8) bool {
    const variable = constant_find(tree, member) orelse return false;
    return variable.ast.init_node == node and variable.visib_token == null;
}

fn sdk_import_is(tree: *const Ast, node: Node.Index) bool {
    const import = "@" ++ "import(\"" ++ product.package ++ "\")";
    return std.mem.eql(u8, tree.getNodeSource(node), import);
}

/// The `name` of `<node>.name(...)`, where it is written. Null when `node`
/// stands there in any other way.
fn member_called(tree: *const Ast, node: Node.Index) ?Span {
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        switch (tag) {
            .call, .call_comma, .call_one, .call_one_comma => {},
            else => continue,
        }
        // What is called is the first part of each.
        const callee = tree.nodes.items(.data)[index].lhs;
        if (tree.nodes.items(.tag)[callee] != .field_access) continue;
        const data = tree.nodes.items(.data)[callee];
        if (data.lhs != node) continue;
        const start = tree.tokens.items(.start)[data.rhs];
        const text = tree.tokenSlice(data.rhs);
        const end: u32 = @intCast(start + text.len);
        // A word of the language is written `@"error"`.
        if (std.mem.startsWith(u8, text, "@\"")) return .{ .start = start + 2, .end = end - 1 };
        return .{ .start = start, .end = end };
    }
    return null;
}

/// The file's `const <name> = ...;`, at its top.
pub fn constant_find(tree: *const Ast, name: []const u8) ?Ast.full.VarDecl {
    for (tree.rootDecls()) |declaration| {
        const variable = tree.fullVarDecl(declaration) orelse continue;
        if (tree.tokens.items(.tag)[variable.ast.mut_token] != .keyword_const) continue;
        if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
        // `const Name;` parses, and has no value: the compiler refuses it, in its own words.
        if (variable.ast.init_node == 0) return null;
        return variable;
    }
    return null;
}

test "constant_find: a constant with no value is none, and does not stop the build" {
    const source = "const Empty;\nconst Whole = 1;\nvar Changed = 2;\n";
    var tree = try Ast.parse(std.testing.allocator, source, .zig);
    defer tree.deinit(std.testing.allocator);

    assert(tree.errors.len == 0);
    try std.testing.expect(constant_find(&tree, "Empty") == null);
    try std.testing.expect(constant_find(&tree, "Changed") == null);
    try std.testing.expect(constant_find(&tree, "Absent") == null);
    const whole = constant_find(&tree, "Whole").?;
    try std.testing.expect(whole.ast.init_node != 0);
}

pub fn node_span(tree: *const Ast, node: Node.Index) Span {
    const span = tree.nodeToSpan(node);
    return .{ .start = span.start, .end = span.end };
}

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
/// the first, a handle's and a worker's `db` the second.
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
            .negation => {
                const negated = tree.nodes.items(.data)[value].lhs;
                if (tree.nodes.items(.tag)[negated] != .number_literal) return .said;
            },
            .string_literal, .multiline_string_literal, .char_literal => {},
            // Not written out: the server compares what it is.
            else => return .said,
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
            const variable = constant_find(tree, name) orelse return null;
            return text_read(arena, tree, variable.ast.init_node, depth + 1);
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

/// Every call `phase` makes on its database whose SQL the build reads, in
/// the file `source`.
pub fn calls_read(
    arena: std.mem.Allocator,
    phase: *const Annotation,
    source: []const u8,
) error{OutOfMemory}![]const native_sql.Call {
    const tree = try Ast.parse(arena, try arena.dupeZ(u8, source), .zig);
    if (tree.errors.len > 0) return &.{};
    const declaration = function_find(&tree, phase.binding.function.body.start) orelse
        return &.{};
    const db = parameter_named(&tree, declaration, 1) orelse return &.{};
    return calls_of(arena, &tree, declaration, db, .whole);
}

/// The calls a function makes on `db`, a parameter of its own: in all of its
/// body, or only in its `own` code, without that of a function inside it.
pub fn calls_of(
    arena: std.mem.Allocator,
    tree: *const Ast,
    declaration: Node.Index,
    db: []const u8,
    code: enum { whole, own },
) error{OutOfMemory}![]const native_sql.Call {
    const body = tree.nodes.items(.data)[declaration].rhs;
    var found: std.ArrayListUnmanaged(native_sql.Call) = .empty;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        switch (tag) {
            .call, .call_comma, .call_one, .call_one_comma => {},
            else => continue,
        }
        const node: Node.Index = @intCast(index);
        if (!token_within(tree, tree.firstToken(node), body)) continue;
        var buffer: [1]Node.Index = undefined;
        const call = tree.fullCall(&buffer, node).?;
        const known = for (sql_calls) |known| {
            if (method_is(tree, call.ast.fn_expr, db, known.name)) break known;
        } else continue;
        if (code == .own and !own_code(tree, declaration, node)) continue;
        const place = known.argument;
        // Of another shape: the compiler says so.
        if (call.ast.params.len <= place) continue;
        const argument = call.ast.params[place];
        const text = try text_read(arena, tree, argument, 0) orelse continue;
        const values: ?u32 = values: {
            if (call.ast.params.len <= place + 1) break :values null;
            const given = call.ast.params[place + 1];
            var elements: [2]Node.Index = undefined;
            if (tree.fullArrayInit(&elements, given)) |list| {
                break :values @intCast(list.ast.elements.len);
            }
            // `.{}`, which is read as a struct of no fields.
            const none = tree.fullStructInit(&elements, given) orelse break :values null;
            break :values if (none.ast.fields.len == 0) 0 else null;
        };
        try found.append(arena, .{
            .sql = text,
            .argument = node_span(tree, argument),
            .plain = tree.nodes.items(.tag)[argument] == .string_literal,
            .list = std.mem.eql(u8, known.name, "query_all"),
            .values = values,
        });
    }
    std.mem.sort(native_sql.Call, found.items, {}, native_sql.Call.before);
    return found.items;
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
    const file: scanner.CodeRecord = .{ .path = "src/a.zig", .code = source };
    try uses_check(arena, &diagnostics, 0, file, annotations.items, .project);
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

test "statuses: one chosen by an expression is read when each branch is written out" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source = comptime handle_source(
        "    if (a) return .{ .status = .gone };\n" ++
            "    if (b) return .{ .status = if (c) .full else\n" ++
            "        (if (d) .late else .@\"error\") };\n" ++
            "    return .{ .keep = true, .status = switch (e) {\n" ++
            "        .x => .one,\n        else => .two,\n    } };",
    );
    var diagnostics: Diagnostics = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &annotations);
    const names = (try statuses_chosen(arena, source, &annotations.items[0])).?;
    try testing.expectEqual(6, names.len);
    for (names, [_][]const u8{ "gone", "full", "late", "error", "one", "two" }) |name, expected| {
        try testing.expectEqualStrings(expected, name);
    }
    try refusals_expect(source, &.{});

    // A name of nothing is no status: the compiler refuses it.
    const nameless = comptime handle_source("    return .{ .status = .@\"\", .keep = true };");
    _ = try scanner.file_scan(arena, &diagnostics, 0, nameless, "src/a.zig", &annotations);
    const none = (try statuses_chosen(arena, nameless, &annotations.items[1])).?;
    try testing.expectEqual(0, none.len);
    try refusals_expect(nameless, &.{});

    // What is not written out, whole or in a branch, is refused where it is.
    inline for (.{ "chosen", "if (c) .full else other", "if (c) .full", "pick(c)" }) |value| {
        const refused = comptime handle_source("    return .{ .status = " ++ value ++ " };");
        try refusals_expect(refused, &.{.{ .status_not_literal, value, "" }});
    }
}

test "statuses: only what the handle returns is an answer, and each is one the build follows" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // A struct with a status of its own, given to a worker, is no answer.
    const source = comptime handle_source(
        "    t.worker.ship(ctx.id, .{ .status = \"paid\" });\n" ++
            "    t.worker.ship(ctx.id, .{ .status = .shipped });\n" ++
            "    const other: Other = .{ .status = chosen };\n    _ = other;\n" ++
            "    return if (ctx.late) .{ .status = .late } else switch (ctx.n) {\n" ++
            "        0 => .{ .status = .none },\n        else => (.{ .status = .ok }),\n    };",
    );
    var diagnostics: Diagnostics = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &annotations);
    const names = (try statuses_chosen(arena, source, &annotations.items[0])).?;
    try testing.expectEqual(3, names.len);
    for (names, [_][]const u8{ "late", "none", "ok" }) |name, expected| {
        try testing.expectEqualStrings(expected, name);
    }
    try refusals_expect(source, &.{});
    // An error is no answer: the compiler says a lifecycle returns none.
    try refusals_expect(comptime handle_source("    return error.Thrown;"), &.{});

    // An answer the build cannot follow is refused where it is returned.
    inline for (.{ "helper()", "result", "if (a) .{ .status = .ok } else result" }) |value| {
        const refused = comptime handle_source("    return " ++ value ++ ";");
        try refusals_expect(refused, &.{.{ .status_not_literal, value, "" }});
    }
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
    // A count that is not written out is the server's to compare.
    inline for (.{ "n", "ids.len", "@intCast(n)", "if (a) 1 else .any", "-n" }) |rows| {
        const source = comptime handle_source(update ++ ".{ .rows = " ++ rows ++ " });");
        try refusals_expect(source, &.{});
    }
    // One that is, and is no count, is refused where it is.
    inline for (.{ "\"any\"", ".all", "-1", "4294967296", "1.5" }) |rows| {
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
        // A status chosen is judged branch by branch.
        .{ write ++ "return .{ .status = if (ctx.late) .late else .ok };", lost },
        .{ write ++ "return .{ .status = if (ctx.late) .ok else (.late) };", lost },
        .{ write ++ "return if (ctx.late) .{ .status = .late } else .{ .status = .ok };", lost },
        .{
            write ++ "return .{ .status = if (ctx.late) .late else .ok, .keep = true };",
            &.{.{ .keep_without_write, "true", "" }},
        },
        .{ "return .{ .status = if (ctx.late) .late else .ok };" ++ write, &.{} },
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

/// A file that has the SDK as `t`, a worker `.charge` whose body is `body`,
/// and its handle, whose body is `started`.
fn worker_source(comptime started: []const u8, comptime body: []const u8) []const u8 {
    return "const t = @" ++ "import(\"" ++ product.package ++ "\");\n" ++ handle_source(started) ++
        "// [worker] .charge\n// timeout 30s\n// failed .unpaid\n" ++
        "pub fn charge(ctx: t.WorkerContext(D), db: *t.ReadDb) !void {\n" ++ body ++ "\n}\n\n";
}

test "worker reads: SQL the build reads, and a SELECT" {
    inline for (.{
        "    _ = db.query(Row, \"SELECT a FROM b\", .{});",
        "    _ = db.query_all(Row, 9, \"SELECT a \" ++ \"FROM b\", .{});",
        "    _ = db.query(Row, read, .{}) orelse return error.Gone;",
        // Another thing's.
        "    _ = other.query(Row, made(1), .{});",
    }) |body| {
        const source = comptime worker_source("", body) ++ "const read = \"SELECT a FROM b\";\n";
        try refusals_expect(source, &.{});
    }
    inline for (.{
        .{ "query(Row, ", "made(1)", diagnostic.Kind.worker_sql_not_literal },
        .{ "query_all(Row, 9, ", "Other.text", diagnostic.Kind.worker_sql_not_literal },
        .{ "query(Row, ", "\"DELETE FROM b\"", diagnostic.Kind.worker_sql_not_select },
        .{ "query_all(Row, 9, ", "\"VALUES (1)\"", diagnostic.Kind.worker_sql_not_select },
    }) |case| {
        const call, const text, const kind = case;
        const body = "    _ = db." ++ call ++ text ++ ", .{});";
        try refusals_expect(comptime worker_source("", body), &.{.{ kind, text, "" }});
    }
}

test "SDK uses: a handle starts a worker and a worker names an action, each by a call" {
    const start = "    t.worker.charge(ctx.id, .{ .worker = 1 });";
    const end = "    if (a) t.action.paid(ctx.id, .{}) else t.action.unpaid(ctx.id, .{});";
    // A member of another thing is none of the SDK's.
    const other = "fn f(x: X) void {\n    x.worker.charge(x.action);\n}\n" ++
        "pub const Failed = struct { worker: []const u8, action: u8 };\n";
    try refusals_expect(comptime worker_source(start, end) ++ other, &.{});

    inline for (.{
        .{ "    t.worker.charged(1, .{});", "", .worker_not_declared, "charged", "charged" },
        .{ "    t.worker.@\"error\"(1, .{});", "", .worker_not_declared, "error", "error" },
        .{ "    const w = t.worker;", "", .worker_not_called, "t.worker", "" },
        .{ "    f(t.worker.charge);", "", .worker_not_called, "t.worker", "" },
        .{ "    t.action.paid(1, .{});", "", .action_used_outside_worker, "t.action", "" },
        .{
            "    const S = struct { fn f() void { t.worker.charge(1, .{}); } };",
            "",
            .worker_used_outside_handle,
            "t.worker",
            "",
        },
        .{ "", "    t.worker.charge(1, .{});", .worker_used_outside_handle, "t.worker", "" },
        .{ "", "    const a = t.action;", .action_not_called, "t.action", "" },
        .{ "", "    t.action(1);", .action_not_called, "t.action", "" },
    }) |case| {
        const started, const body, const kind, const at, const name = case;
        const source = comptime worker_source(started, body);
        try refusals_expect(source, &.{.{ kind, at, name }});
    }
    // At the top of the file, a part of it, or a name other files have.
    const sdk = "@" ++ "import(\"" ++ product.package ++ "\")";
    inline for (.{
        .{ "const w = " ++ sdk ++ ".worker;\n", sdk ++ ".worker" },
        .{ "const worker = t.worker.charge;\n", "t.worker" },
        .{ "pub const worker = t.worker;\n", "t.worker" },
        .{ "var worker = t.worker;\n", "t.worker" },
    }) |case| {
        const refused: Refused = .{ .worker_used_outside_handle, case[1], "" };
        try refusals_expect(comptime worker_source("", "") ++ case[0], &.{refused});
    }
}

test "SDK uses: `worker` and `action` named at the top of the file are followed" {
    const names = "const worker = t.worker;\nconst action = t.action;\n";
    const start = "    worker.charge(ctx.id, .{});";
    const end = "    if (a) action.paid(ctx.id, .{}) else action.unpaid(ctx.id, .{});";
    const source = comptime worker_source(start, end) ++ names;
    try refusals_expect(source, &.{});

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: Diagnostics = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.zig", &annotations);
    const named = try actions_named(arena, source, &annotations.items[1]);
    try testing.expectEqual(2, named.len);
    try testing.expectEqualStrings("paid", named[0].text(source));
    try testing.expectEqualStrings("unpaid", named[1].text(source));

    // What is refused of the SDK's word is refused of the name.
    inline for (.{
        .{ "    worker.charged(1, .{});", "", .worker_not_declared, "charged", "charged" },
        .{ "    f(worker);", "", .worker_not_called, "worker", "" },
        .{ "    const c = worker.charge;", "", .worker_not_called, "worker", "" },
        .{ "    action.paid(1, .{});", "", .action_used_outside_worker, "action", "" },
        .{ "", "    worker.charge(1, .{});", .worker_used_outside_handle, "worker", "" },
        .{ "", "    f(action);", .action_not_called, "action", "" },
    }) |case| {
        const started, const body, const kind, const at, const name = case;
        const refused = comptime worker_source(started, body) ++ names;
        try refusals_expect(refused, &.{.{ kind, at, name }});
    }
    const helper = comptime worker_source("", "") ++ names ++
        "fn f() void {\n    worker.charge(1, .{});\n}\n";
    try refusals_expect(helper, &.{.{ .worker_used_outside_handle, "worker", "" }});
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
