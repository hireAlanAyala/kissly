//! Where a project's Zig actions run: in the server, or in a program of
//! their own beside it.
//!
//! The scanner's `Runtime` is how a language's text is read: Zig by its
//! patterns and its compiler, a sidecar's as statements. Where the code
//! runs was the same thing while only TypeScript ran outside the server.
//! It no longer is: a `.zig` file is read as Zig wherever it runs, and
//! this says where (`ScanOptions.zig`).
//!
//! - `server`: compiled into the server, in its table of native
//!   handlers. The repository's shop, which is the framework's reference
//!   and what its benchmarks measure.
//! - `process`: a sidecar's operation to the server. It is left out of
//!   the native table, the manifest says `sidecar` of it, a GET route of
//!   it is a page of the engine, and the server runs no query for it, so
//!   each request takes two round trips. The names of its prefetch's
//!   reads are the fields of its file's `Prefetch` struct, read here.
//!
//! A project of Zig in a process and TypeScript at once is refused: one
//! program beside the server is started, not two.

const std = @import("std");
const assert = std.debug.assert;

const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");

const Annotation = scanner.Annotation;
const PrefetchKey = body_checks.PrefetchKey;

pub const ZigPlacement = enum {
    server,
    process,

    /// As `--zig=<word>` writes it; null for another word.
    pub fn parse(word: []const u8) ?ZigPlacement {
        return std.meta.stringToEnum(ZigPlacement, word);
    }
};

/// The word of a field's type that makes its read a list.
const list_type = "BoundedListType";

/// Mark every annotation of a Zig file as its placement says, and for
/// `process` give each Zig prefetch its keys. Before any check that
/// reads `zig_in_process` or the keys.
pub fn place(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    placement: ZigPlacement,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) error{OutOfMemory}!void {
    for (annotations) |ann| assert(!ann.zig_in_process);
    if (placement == .server) return;

    var zig_first: ?Annotation = null;
    var other_first: ?Annotation = null;
    for (annotations) |*ann| {
        if (!zig_file(ann.file)) {
            if (other_first == null) other_first = ann.*;
            continue;
        }
        if (zig_first == null) zig_first = ann.*;
        ann.zig_in_process = true;
        if (ann.phase != .prefetch) continue;
        assert(ann.prefetch_keys.len == 0);
        // A prefetch with no function is refused where it is bound.
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        const code = files[ann.file_index].code;
        if (try prefetch_keys_read(arena, code, function.header.text(code))) |keys| {
            ann.prefetch_keys = keys;
        } else {
            diagnostics.add(scanner.annotation_diagnostic(.prefetch_struct_unread, ann.*, ""));
        }
    }

    if (zig_first != null and other_first != null) {
        const zig = zig_first.?;
        const other = other_first.?;
        assert(zig.file_index != other.file_index);
        diagnostics.add(diagnostic.make(.zig_beside_typescript, zig.file_index, zig.span, .{
            .annotation = zig.span,
            .related = .{ .file = other.file_index, .span = other.span },
        }));
    }
}

fn zig_file(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".zig");
}

/// The names of the reads of the prefetch whose declaration is `header`
/// (`pub fn name(...) Type`), in `source`: the fields, in their order,
/// of the struct its return type names, which the file declares as
/// `pub const Name = struct { ... };`. A field is a list when its type
/// names `BoundedListType`. A file may hold several operations, each
/// with a struct of its own, so the struct is found by the function and
/// not by a fixed name.
///
/// Null: the return type names no such declaration of the file (none,
/// not public, not a struct written there, or the file does not parse),
/// or a field's name is not a plain one.
pub fn prefetch_keys_read(
    arena: std.mem.Allocator,
    source: []const u8,
    header: []const u8,
) error{OutOfMemory}!?[]const PrefetchKey {
    const returned = return_type(header) orelse return null;
    // The tree's slices are of this copy, which the keys outlive.
    const text = try arena.dupeZ(u8, source);
    var tree = try std.zig.Ast.parse(arena, text, .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return null;

    // The last name of the type that is a struct of the file: `Rows` of
    // `?Rows`, and of a type made from it, `Made(Rows)`.
    var end = returned.len;
    while (end > 0) {
        while (end > 0 and !name_char(returned[end - 1])) end -= 1;
        var start = end;
        while (start > 0 and name_char(returned[start - 1])) start -= 1;
        if (start == end) break;
        if (try struct_fields(arena, &tree, returned[start..end])) |keys| return keys;
        end = start;
    }
    return null;
}

/// What follows a function's parameters in its declaration: its return
/// type. Null when the parameters do not close.
fn return_type(header: []const u8) ?[]const u8 {
    const open = std.mem.indexOfScalar(u8, header, '(') orelse return null;
    var depth: u32 = 0;
    for (header[open..], open..) |char, at| {
        if (char == '(') depth += 1;
        if (char == ')') {
            depth -= 1;
            if (depth == 0) return header[at + 1 ..];
        }
    }
    return null;
}

/// The fields of the file's `pub const <name> = struct { ... };`.
fn struct_fields(
    arena: std.mem.Allocator,
    tree: *const std.zig.Ast,
    name: []const u8,
) error{OutOfMemory}!?[]const PrefetchKey {
    assert(name.len > 0);
    for (tree.rootDecls()) |declaration| {
        const variable = tree.fullVarDecl(declaration) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
        if (variable.visib_token == null) return null;
        if (variable.ast.init_node == 0) return null;

        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        const container = tree.fullContainerDecl(&buffer, variable.ast.init_node) orelse
            return null;
        if (tree.tokens.items(.tag)[container.ast.main_token] != .keyword_struct) return null;

        var keys = std.ArrayList(PrefetchKey).init(arena);
        for (container.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            const key = tree.tokenSlice(field.ast.main_token);
            if (!name_plain(key)) return null;
            if (field.ast.type_expr == 0) return null;
            const field_type = tree.getNodeSource(field.ast.type_expr);
            const list = std.mem.indexOf(u8, field_type, list_type) != null;
            try keys.append(.{ .key = key, .mode = if (list) .query_all else .query });
        }
        return keys.items;
    }
    return null;
}

fn name_char(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or char == '_';
}

/// A name the generated files write as it is: letters, digits and `_`.
fn name_plain(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |char| {
        if (!name_char(char)) return false;
    }
    return true;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const header_test = "pub fn prefetch(storage: anytype, msg: *const t.Message) ";

test "prefetch keys: the fields of the struct the return type names, a list by its type" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const source =
        \\const t = rows;
        \\pub const Status = enum { ok, not_found };
        \\pub const Prefetch = struct {
        \\    order: ?t.OrderRow,
        \\    items: ?t.BoundedListType(t.OrderItemRow, t.order_items_max),
        \\};
        \\pub const Other = struct { stock: ?u32 };
        \\pub const None = struct {};
    ;
    // Its optional, and a type made from it.
    inline for (.{ "?Prefetch", "t.Queries(Prefetch)" }) |returned| {
        const keys = (try prefetch_keys_read(arena, source, header_test ++ returned)).?;
        try testing.expectEqual(@as(usize, 2), keys.len);
        try testing.expectEqualStrings("order", keys[0].key);
        try testing.expect(keys[0].mode == .query);
        try testing.expectEqualStrings("items", keys[1].key);
        try testing.expect(keys[1].mode == .query_all);
    }
    // A second operation of the file has its own.
    const other = (try prefetch_keys_read(arena, source, header_test ++ "?Other")).?;
    try testing.expectEqual(@as(usize, 1), other.len);
    try testing.expectEqualStrings("stock", other[0].key);
    // No read at all is a struct with no field.
    const none = (try prefetch_keys_read(arena, source, header_test ++ "?None")).?;
    try testing.expectEqual(@as(usize, 0), none.len);
}

test "prefetch keys: what is not that declaration is not read as it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const header = header_test ++ "?Prefetch";
    const unread = [_][]const u8{
        // None.
        "pub const Status = enum { ok };\n",
        // Not public: the adapter could not name it.
        "const Prefetch = struct { order: ?u32 };\n",
        // Another file's, whose fields are not here to read.
        "pub const Prefetch = rows.Prefetch;\n",
        // Not a struct.
        "pub const Prefetch = union { order: u32 };\n",
        // A name the generated file would have to quote.
        "pub const Prefetch = struct { @\"an order\": ?u32 };\n",
        // Inside another declaration: not the file's.
        "pub const inner = struct { pub const Prefetch = struct { order: ?u32 }; };\n",
        // A file that is not Zig.
        "pub const Prefetch = struct { order: ?u32 \n",
    };
    for (unread) |source| {
        try testing.expectEqual(
            @as(?[]const PrefetchKey, null),
            try prefetch_keys_read(arena, source, header),
        );
    }
    // A return type that names nothing of the file, and none at all.
    const source = "pub const Prefetch = struct { order: ?u32 };\n";
    const headers = [_][]const u8{
        header_test ++ "?rows.Order",
        header_test ++ "void",
        "pub fn prefetch(",
    };
    for (headers) |h| {
        try testing.expectEqual(
            @as(?[]const PrefetchKey, null),
            try prefetch_keys_read(arena, source, h),
        );
    }
}

const action_zig =
    \\pub const Rows = struct {
    \\    order: ?t.OrderRow,
    \\    items: ?t.BoundedListType(t.OrderItemRow, 20),
    \\};
    \\
    \\// [route] .get_order
    \\// match GET /orders/:id
    \\pub fn route(params: t.RouteParams, body: []const u8) ?t.Message {
    \\    return null;
    \\}
    \\
    \\// [prefetch] .get_order
    \\pub fn prefetch(storage: anytype, msg: *const t.Message) ?Rows {
    \\    return null;
    \\}
    \\
    \\// [handle] .get_order
    \\pub fn handle(ctx: Context, db: anytype) t.HandleResult {
    \\    return .{};
    \\}
    \\
    \\// [render] .get_order
    \\pub fn render(ctx: Context) []const u8 {
    \\    return "";
    \\}
    \\
;

const action_ts =
    \\// [route] .get_stock
    \\// match GET /stock/:id
    \\export function route(req) {
    \\  return { id: req.params.id };
    \\}
    \\
;

const Scanned = struct {
    diagnostics: diagnostic.List = .{},
    annotations: std.ArrayList(Annotation),
    files: [2]scanner.CodeRecord = undefined,
    count: u16 = 0,

    fn add(scanned: *Scanned, arena: std.mem.Allocator, path: []const u8, code: []const u8) !void {
        scanned.files[scanned.count] = .{ .path = path, .code = code };
        const errors = try scanner.file_scan(
            arena,
            &scanned.diagnostics,
            scanned.count,
            code,
            path,
            &scanned.annotations,
        );
        try testing.expectEqual(@as(u32, 0), errors);
        scanned.count += 1;
    }
};

const registry_test = [_]scanner.OperationEntry{
    .{ .name = "root", .value = 0, .mutation = false },
    .{ .name = "get_order", .value = 1, .mutation = false },
};

test "placement: Zig in the server is a native handler, in a process a sidecar's operation" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    for ([_]ZigPlacement{ .server, .process }) |placement| {
        var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
        try scanned.add(arena, "src/get_order.zig", action_zig);
        const annotations = scanned.annotations.items;
        try testing.expectEqual(@as(usize, 4), annotations.len);
        try place(arena, &scanned.diagnostics, placement, annotations, scanned.files[0..1]);
        try testing.expectEqual(@as(u32, 0), scanned.diagnostics.errors_total);
        const process = placement == .process;

        for (annotations) |ann| try testing.expectEqual(process, ann.zig_in_process);

        // The server's table of native handlers.
        const bindings = try scanner.handler_bindings_collect(
            arena,
            annotations,
            &registry_test,
            &.{},
            "src",
        );
        try testing.expectEqual(@as(usize, if (process) 0 else 1), bindings.len);

        // The names of a CALL's rows.
        var keys = std.ArrayList(u8).init(arena);
        try scanner.emit_prefetch_keys_section(keys.writer(), annotations, &registry_test);
        const named = "    &.{ \"order\", \"items\" }, // .get_order\n";
        try testing.expectEqual(process, std.mem.indexOf(u8, keys.items, named) != null);
        try testing.expectEqual(
            !process,
            std.mem.indexOf(u8, keys.items, "    &.{}, // .get_order\n") != null,
        );

        // What the manifest says of each of its phases.
        const manifest = try scanner.manifest_text(arena, annotations, &.{}, &.{}, null);
        const sidecar = std.mem.count(u8, manifest, "\"runtime\": \"sidecar\"");
        const native = std.mem.count(u8, manifest, "\"runtime\": \"native\"");
        try testing.expectEqual(@as(usize, if (process) 4 else 0), sidecar);
        try testing.expectEqual(@as(usize, if (process) 0 else 4), native);
        try testing.expectEqual(process, std.mem.indexOf(u8, manifest, "\"keys\": [" ++
            "{ \"key\": \"order\", \"mode\": \"query\" }, " ++
            "{ \"key\": \"items\", \"mode\": \"queryAll\" }]") != null);
        // No query of it is the server's to run.
        try testing.expect(std.mem.indexOf(u8, manifest, "\"queries\"") == null);
    }
}

test "placement: Zig in a process beside TypeScript is refused, in the server it is not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    for ([_]ZigPlacement{ .server, .process }) |placement| {
        var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
        try scanned.add(arena, "src/get_order.zig", action_zig);
        try scanned.add(arena, "src/get_stock.ts", action_ts);
        const annotations = scanned.annotations.items;
        try place(arena, &scanned.diagnostics, placement, annotations, &scanned.files);
        if (placement == .server) {
            try testing.expectEqual(@as(u32, 0), scanned.diagnostics.errors_total);
            continue;
        }
        try testing.expectEqual(@as(u32, 1), scanned.diagnostics.errors_total);
        const refusal = scanned.diagnostics.errors[0];
        try testing.expect(refusal.kind == .zig_beside_typescript);
        try testing.expectEqual(@as(u16, 0), refusal.file);
        // The TypeScript action is no Zig in a process.
        try testing.expect(!annotations[4].zig_in_process);
    }
}

test "placement: a Zig prefetch in a process whose struct is another file's is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const source = try std.mem.replaceOwned(u8, arena, action_zig, "?Rows {", "?rows.Order {");
    for ([_]ZigPlacement{ .server, .process }) |placement| {
        var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
        try scanned.add(arena, "src/get_order.zig", source);
        const annotations = scanned.annotations.items;
        try place(arena, &scanned.diagnostics, placement, annotations, scanned.files[0..1]);
        if (placement == .server) {
            try testing.expectEqual(@as(u32, 0), scanned.diagnostics.errors_total);
            continue;
        }
        try testing.expectEqual(@as(u32, 1), scanned.diagnostics.errors_total);
        const refusal = scanned.diagnostics.errors[0];
        try testing.expect(refusal.kind == .prefetch_struct_unread);
        try testing.expectEqual(@as(usize, 0), annotations[1].prefetch_keys.len);
    }
}
