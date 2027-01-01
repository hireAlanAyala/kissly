//! The SQL of a Zig project's helpers: every function of its files that is
//! under no annotation and is given the database a lifecycle has, by the type
//! of the parameter (`*t.Storage`, `*t.Db`, `*t.ReadDb`). The type says which
//! lifecycle the function is for, so its calls are held to what that
//! lifecycle's own are (`annotation_native_sql.zig`) and to the project's
//! tables (`annotation_queries.zig`).
//!
//! The compiler refuses SQL it does not know (`packages/zig/src/statement.zig`,
//! `sql_known`); it does not read it. What neither sees, and a test of the
//! action does, is a statement that no one file writes out whole: one given to
//! a helper (`comptime sql`), or with a part in a constant of another file; and
//! the calls of a database that is `anytype`.
//!
//! A function inside an annotated one is read with that one.

const std = @import("std");
const assert = std.debug.assert;
const Ast = std.zig.Ast;
const Node = Ast.Node;

const diagnostic = @import("build_diagnostic.zig");
const native_sql = @import("annotation_native_sql.zig");
const scanner = @import("annotation_scanner.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Annotation = scanner.Annotation;
const Span = diagnostic.Span;

pub const Helper = struct {
    /// What a lifecycle's checks read, as if the function were one. Its text,
    /// for a refusal, is `fn name`.
    as: Annotation,
    calls: []const native_sql.Call,
};

const databases = [_]struct { name: []const u8, phase: scanner.Phase }{
    .{ .name = "Storage", .phase = .prefetch },
    .{ .name = "Db", .phase = .execute },
    .{ .name = "ReadDb", .phase = .worker },
};

/// The helpers of every Zig file of a project whose Zig runs beside the
/// server, in the order of the files and of each file's text.
pub fn helpers_read(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    files: []const scanner.CodeRecord,
) error{OutOfMemory}![]const Helper {
    const beside = for (annotations) |*ann| {
        if (ann.zig_in_process and zig_file(ann.file)) break true;
    } else false;
    if (!beside) return &.{};

    var found: std.ArrayListUnmanaged(Helper) = .empty;
    for (files, 0..) |file, file_index| {
        if (!zig_file(file.path)) continue;
        try file_read(arena, annotations, file, @intCast(file_index), &found);
    }
    return found.items;
}

fn zig_file(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".zig");
}

fn file_read(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    file: scanner.CodeRecord,
    file_index: u16,
    found: *std.ArrayListUnmanaged(Helper),
) error{OutOfMemory}!void {
    const tree = try Ast.parse(arena, try arena.dupeZ(u8, file.code), .zig);
    // The compiler says so.
    if (tree.errors.len > 0) return;
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        if (tag != .fn_decl) continue;
        const declaration: Node.Index = @intCast(index);
        const body = body_span(&tree, declaration);
        if (annotated(annotations, file_index, body)) continue;

        var buffer: [1]Node.Index = undefined;
        const prototype = tree.fullFnProto(&buffer, declaration).?;
        // A function's declaration has a name: the parser refuses one without.
        const name_token = prototype.name_token.?;
        const name = tree.tokenSlice(name_token);
        const name_start = tree.tokens.items(.start)[name_token];
        const header: Span = .{
            .start = tree.tokens.items(.start)[prototype.ast.fn_token],
            .end = @intCast(name_start + name.len),
        };
        const line = diagnostic.location(file.code, header.start).line;
        var parameters = prototype.iterate(&tree);
        while (parameters.next()) |parameter| {
            const phase = database_phase(&tree, parameter.type_expr) orelse continue;
            const db = tree.tokenSlice(parameter.name_token orelse continue);
            const calls = try zig_phases.calls_of(arena, &tree, declaration, db, .own);
            if (calls.len == 0) continue;
            try found.append(arena, .{
                .calls = calls,
                .as = .{
                    .phase = phase,
                    .operation = name,
                    .file = file.path,
                    .line = line,
                    .file_index = file_index,
                    .span = header,
                    .binding = .{
                        .function = .{
                            .name = name,
                            .line = line,
                            .declaration = .{ .start = header.start, .end = body.end },
                            .header = .{ .start = header.start, .end = body.start },
                            // Past its `{`, as a bound function's.
                            .body = .{ .start = body.start + 1, .end = body.end },
                            .body_kind = .block,
                        },
                    },
                    .zig_in_process = true,
                },
            });
        }
    }
}

/// From the function's `{` past its `}`: the tree's own span of a node of
/// several lines is its first token alone.
fn body_span(tree: *const Ast, declaration: Node.Index) Span {
    const body = tree.nodes.items(.data)[declaration].rhs;
    const starts = tree.tokens.items(.start);
    return .{
        .start = starts[tree.firstToken(body)],
        .end = starts[tree.lastToken(body)] + 1,
    };
}

/// Whether the function whose body is at `body` is under an annotation, or
/// inside one that is.
fn annotated(annotations: []const Annotation, file_index: u16, body: Span) bool {
    for (annotations) |*ann| {
        if (ann.file_index != file_index or ann.binding != .function) continue;
        const own = ann.binding.function.body;
        if (body.start + 1 >= own.start and body.start < own.end) return true;
    }
    return false;
}

/// The lifecycle whose database a parameter of this type is: `*t.Db`, or a
/// constant of the file that names it, `const Db = t.Db;`.
fn database_phase(tree: *const Ast, type_node: Node.Index) ?scanner.Phase {
    // `anytype` has no node.
    if (type_node == 0) return null;
    const pointer = tree.fullPtrType(type_node) orelse return null;
    var named = pointer.ast.child_type;
    if (tree.nodes.items(.tag)[named] == .identifier) {
        const variable = zig_phases.constant_find(tree, tree.getNodeSource(named)) orelse
            return null;
        named = variable.ast.init_node;
    }
    if (tree.nodes.items(.tag)[named] != .field_access) return null;
    for (databases) |database| {
        if (zig_phases.sdk_member_is(tree, named, database.name)) return database.phase;
    }
    return null;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;
const Refused = struct { diagnostic.Kind, []const u8, []const u8 };

/// A handle that is under an annotation, in a file of its own.
const action: scanner.CodeRecord = .{
    .path = "src/a.zig",
    .code = "// [handle] .a\npub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n" ++
        "    db.execute(\"INSERT INTO a VALUES (1)\", .{}, .{});\n" ++
        "    return .{ .status = .ok };\n}\n",
};

/// What the file `source`, beside an action's, is refused for by the rules on
/// SQL: each kind, the text it points at and the function it is in.
fn refusals_expect(source: []const u8, expected: []const Refused) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: diagnostic.List = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    const files = [_]scanner.CodeRecord{ action, .{ .path = "src/part.zig", .code = source } };
    for (files, 0..) |file, index| {
        _ = try scanner.file_scan(
            arena,
            &diagnostics,
            @intCast(index),
            file.code,
            file.path,
            &annotations,
        );
    }
    try testing.expectEqual(0, diagnostics.errors_total);
    for (annotations.items) |*ann| ann.zig_in_process = true;
    try native_sql.check(arena, &diagnostics, annotations.items, &files);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors[0..expected.len]) |wanted, found| {
        const kind, const at, const function = wanted;
        try testing.expectEqual(kind, found.kind);
        try testing.expectEqual(1, found.file);
        try testing.expectEqualStrings(at, found.span.text(source));
        try testing.expectEqualStrings(function, found.annotation.?.text(source));
    }
}

const import = "const t = @" ++ "import(\"kissly\");\n";

test "zig helpers: a helper's SQL is held to what its lifecycle may run" {
    const read = "\"SELECT id FROM a\"";
    const write = "\"DELETE FROM a\"";
    const cases = [_]struct { []const u8, []const u8, []const Refused }{
        // By the type of the database, whatever it is called and wherever.
        .{
            "pub fn save(n: u32, store: *t.Db) void {\n    store.execute(",
            ", .{n}, .{});\n}\n",
            &.{.{ .handle_sql_not_write, read, "fn save" }},
        },
        .{
            "const Db = t.Db;\nfn save(db: *Db) void {\n    db.execute(",
            ", .{}, .{});\n}\n",
            &.{.{ .handle_sql_not_write, read, "fn save" }},
        },
        .{
            "const Part = struct {\n    fn save(db: *t.Db) void {\n        db.execute(",
            ", .{}, .{});\n    }\n};\n",
            &.{.{ .handle_sql_not_write, read, "fn save" }},
        },
        // A list with no most, and one row of the same, in a read's helper.
        .{
            "fn all(db: *t.Storage) t.Q {\n    return db.query_all(Row, 9, ",
            ", .{});\n}\n",
            &.{.{ .query_all_without_limit, read, "fn all" }},
        },
        .{ "fn one(db: *t.ReadDb) ?Row {\n    return db.query(Row, ", ", .{});\n}\n", &.{} },
        // No database of ours.
        .{ "fn other(db: *Other) void {\n    db.execute(", ", .{}, .{});\n}\n", &.{} },
        .{ "fn any(db: anytype) void {\n    db.execute(", ", .{}, .{});\n}\n", &.{} },
        // One inside another is said once, and as its own.
        .{
            "fn out(db: *t.Db) void {\n    const In = struct {\n" ++
                "        fn in(db: *t.Db) void {\n            db.execute(",
            ", .{}, .{});\n        }\n    };\n    In.in(db);\n}\n",
            &.{.{ .handle_sql_not_write, read, "fn in" }},
        },
    };
    for (cases) |case| {
        const before, const after, const expected = case;
        const source = try std.mem.concat(
            testing.allocator,
            u8,
            &.{ import, before, read, after },
        );
        defer testing.allocator.free(source);

        try refusals_expect(source, expected);
    }
    // What a worker's reads are told is said of its helper's too.
    try refusals_expect(
        import ++ "fn one(db: *t.ReadDb) ?Row {\n    return db.query(Row, " ++ write ++
            ", .{});\n}\n",
        &.{.{ .worker_sql_not_select, write, "fn one" }},
    );
    const replaces = "\"INSERT OR REPLACE INTO a VALUES (1)\"";
    try refusals_expect(
        import ++ "fn save(db: *t.Db) void {\n    db.execute(" ++ replaces ++ ", .{}, .{});\n}\n",
        &.{.{ .write_replace, replaces, "fn save" }},
    );
}

test "zig helpers: what is given no database, or runs in the server, is not read" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var diagnostics: diagnostic.List = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    const files = [_]scanner.CodeRecord{ action, .{
        .path = "src/part.zig",
        .code = import ++ "fn save(db: *t.Db) void {\n    db.execute(\"X\", .{}, .{});\n}\n" ++
            "fn sum(a: u32, b: u32) u32 {\n    return a + b;\n}\n",
    } };
    _ = try scanner.file_scan(arena, &diagnostics, 0, action.code, action.path, &annotations);
    try testing.expectEqual(0, (try helpers_read(arena, annotations.items, &files)).len);

    for (annotations.items) |*ann| ann.zig_in_process = true;
    const helpers = try helpers_read(arena, annotations.items, &files);
    try testing.expectEqual(1, helpers.len);
    try testing.expectEqualStrings("save", helpers[0].as.operation);
    try testing.expectEqual(2, helpers[0].as.line);
    assert(helpers[0].calls.len == 1);
}
