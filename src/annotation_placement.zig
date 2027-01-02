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

const annotation_rust = @import("annotation_rust.zig");
const binding = @import("annotation_binding.zig");
const body_checks = @import("annotation_body_checks.zig");
const diagnostic = @import("build_diagnostic.zig");
const mistakes = @import("annotation_mistakes.zig");
const product = @import("product.zig");
const annotation_emit = @import("annotation_emit.zig");
const compile_facts_scan = @import("compile_facts_scan.zig");
const scanner = @import("annotation_scanner.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Annotation = scanner.Annotation;
const PrefetchKey = body_checks.PrefetchKey;
const Read = compile_facts_scan.Read;

pub const ZigPlacement = enum {
    server,
    process,

    /// As `--zig=<word>` writes it; null for another word.
    pub fn parse(word: []const u8) ?ZigPlacement {
        return std.meta.stringToEnum(ZigPlacement, word);
    }
};

/// Mark every annotation of a Zig file as its placement says, and for
/// `process` hold each Zig file to its rules (`annotation_zig_phases.zig`)
/// and give each prefetch its keys. Before any check that reads
/// `zig_in_process` or the keys.
pub fn place(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    placement: ZigPlacement,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) error{OutOfMemory}!void {
    for (annotations) |ann| assert(!ann.zig_in_process);
    // Rust runs beside the server whatever Zig's placement is.
    try annotation_rust.place(arena, diagnostics, annotations, files);
    if (placement == .server) return;

    var zig_first: ?Annotation = null;
    var other_first: ?Annotation = null;
    for (annotations) |*ann| {
        if (!zig_file(ann.file)) {
            // Beside Rust: said of the Rust (`annotation_rust.place`).
            if (annotation_rust.rust_file(ann.file)) continue;
            if (other_first == null) other_first = ann.*;
            continue;
        }
        if (zig_first == null) zig_first = ann.*;
        try process_place(arena, diagnostics, ann, files[ann.file_index].code);
    }

    // Helpers too: a worker is started in no file but its handle's. Without
    // an action in Zig the project has no placement to read its files by.
    if (zig_first != null) for (files, 0..) |file, index| {
        if (!zig_file(file.path)) continue;
        const file_index: u16 = @intCast(index);
        try zig_phases.uses_check(arena, diagnostics, file_index, file, annotations, .project);
    };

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

/// Mark one annotation of a Zig file as run beside the server, hold its
/// function to the rules of one, and give a prefetch its keys: all that
/// its own file, `code`, decides.
pub fn process_place(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    ann: *Annotation,
    code: []const u8,
) error{OutOfMemory}!void {
    assert(zig_file(ann.file));
    assert(!ann.zig_in_process);
    ann.zig_in_process = true;
    try zig_phases.check(arena, diagnostics, ann, code);
    if (ann.phase != .prefetch) return;
    assert(ann.prefetch_keys.len == 0);
    // A prefetch with no function is refused where it is bound.
    const function = switch (ann.binding) {
        .function => |function| function,
        .none, .skipped, .refused => return,
    };
    switch (try prefetch_keys_read(arena, code, function.header.text(code))) {
        .keys => |keys| ann.prefetch_keys = keys,
        .struct_unread => diagnostics.add(
            scanner.annotation_diagnostic(.prefetch_struct_unread, ann.*, ""),
        ),
        .field_unread => |field| diagnostics.add(diagnostic.make(
            .prefetch_field_unread,
            ann.file_index,
            field.type_span,
            .{ .annotation = ann.span, .name = field.name },
        )),
    }
}

/// The table's first lines (`actions_text`).
const actions_header =
    \\// Auto-generated by annotation scanner — do not edit.
    \\//
    \\// The project's actions as its Zig sidecar runs them: for each, its
    \\// lifecycles by the functions under their annotations. `unasked` holds
    \\// the context types of an action that runs without a visitor: a cron's,
    \\// and one a worker names. It stands at the top of the folder of
    \\// actions, where the paths below begin.
    \\
    \\
;

/// The statuses of a handle whose text is read by patterns, Zig's and
/// Rust's, wherever it runs.
pub fn statuses_read(
    arena: std.mem.Allocator,
    source: []const u8,
    handle: *const Annotation,
) error{OutOfMemory}!scanner.StatusSet {
    assert(handle.phase == .execute);
    const adapter = scanner.find_adapter(handle.file).?;
    assert(adapter.runtime == .native);
    var read = scanner.extract_statuses_from_handle(
        handle.binding.function.body.text(source),
        adapter.handle_patterns,
    );
    try statuses_chosen(arena, source, handle, &read);
    return read;
}

/// The statuses of a Zig handle in a process: those of the answers it
/// returns, and `ok` (`annotation_zig_phases.statuses_chosen`). They take
/// the place of what was read of its text, in which any `.status = .x`
/// counted, an answer's or not.
fn statuses_chosen(
    arena: std.mem.Allocator,
    source: []const u8,
    handle: *const Annotation,
    statuses: *scanner.StatusSet,
) error{OutOfMemory}!void {
    if (!handle.zig_in_process) return;
    if (annotation_rust.rust_file(handle.file)) {
        return annotation_rust.statuses_chosen(arena, source, handle, statuses);
    }
    const names = try zig_phases.statuses_chosen(arena, source, handle) orelse return;
    statuses.* = .{};
    for (names) |name| statuses.add(name);
    statuses.add("ok");
}

/// Write the table of actions the Zig adapter is compiled with
/// (`packages/zig/src/adapter.zig`, `AdapterType`): the server's table of
/// native handlers (`emit_handlers`) for actions the server does not
/// hold. Its paths are relative to `scan_dir`, where the file is to stand
/// when it is compiled: an action's file imports its neighbours by path,
/// so they are one module, rooted at the top of them all.
pub fn actions_write(
    allocator: std.mem.Allocator,
    path: []const u8,
    scan_dir: []const u8,
    annotations: []const Annotation,
    reads: []const Read,
    registry: []const scanner.OperationEntry,
    targets: []const scanner.WorkerTarget,
    build_digest: u128,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    const text = try actions_text(
        arena_state.allocator(),
        scan_dir,
        annotations,
        reads,
        registry,
        targets,
    );
    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();

    try file.writeAll(text);
    // Here, and not read from the project file: the one `kissly dev`'s server
    // is compiled with is not of one build (`project_text_learned`).
    try file.writer().print(
        \\
        \\/// The digest of this build, which the program states in READY: a server
        \\/// of another build refuses it.
        \\pub const build_digest: u128 = 0x{x:0>32};
        \\
    , .{build_digest});
}

/// The table's text, as `zig fmt` would write it, in registry order.
fn actions_text(
    arena: std.mem.Allocator,
    scan_dir: []const u8,
    annotations: []const Annotation,
    reads: []const Read,
    registry: []const scanner.OperationEntry,
    targets: []const scanner.WorkerTarget,
) ![]const u8 {
    var text = std.ArrayList(u8).init(arena);
    const w = text.writer();
    try w.writeAll(actions_header);
    var count: u32 = 0;
    for (registry) |entry| {
        const found = for (annotations) |ann| {
            if (std.mem.eql(u8, ann.operation, entry.name)) break ann;
        } else continue;
        // Another language's: a project has one in a process (`place`), so
        // the table of one in TypeScript is empty. The adapter kit asks for
        // the table of every language's copy of its app alike.
        if (!found.zig_in_process or !zig_file(found.file)) continue;
        if (count == 0) try w.writeAll("pub const actions = struct {\n");
        count += 1;
        try w.print("    pub const {} = struct {{\n", .{std.zig.fmtId(entry.name)});
        const kind = binding.operation_kind(annotations, targets, entry.name);
        for (phases_of(kind)) |phase| {
            // Each has its function, or was refused (`annotation_binding.zig`).
            const bound = (try annotation_emit.handler_phase_bound(
                arena,
                annotations,
                entry.name,
                phase,
                scan_dir,
            )).?;
            try annotation_emit.emit_handler_phase(w, scanner.user_phase_name(phase), bound);
        }
        const named = binding.worker_target_find(targets, entry.name) != null;
        if (kind == .cron or named) {
            try unasked_emit(arena, w, scan_dir, annotations, reads, entry.name);
        }
        try w.writeAll("    };\n");
    }
    try w.writeAll(if (count == 0) "pub const actions = struct {};\n" else "};\n");
    return text.items;
}

/// The functions an action of `kind` has, in the order they run.
fn phases_of(kind: binding.OperationKind) []const scanner.Phase {
    return switch (kind) {
        .request => &.{ .translate, .prefetch, .execute, .render },
        .worker => &.{.worker},
        .cron, .submitted => &.{ .prefetch, .execute },
    };
}

/// `unasked` of an action no visitor asks for: the type of the context of
/// each function such a run calls, its first parameter's, when the file has
/// a public name for it. The adapter gives these a visitor that may be none.
fn unasked_emit(
    arena: std.mem.Allocator,
    w: anytype,
    scan_dir: []const u8,
    annotations: []const Annotation,
    reads: []const Read,
    operation: []const u8,
) !void {
    // One of each of the three functions at most.
    var types: [3][]const u8 = undefined;
    var count: u32 = 0;
    for ([_]scanner.Phase{ .prefetch, .execute, .render }) |phase| {
        for (annotations, reads) |*ann, *read| {
            if (ann.phase != phase or !std.mem.eql(u8, ann.operation, operation)) continue;
            const name = read.context_type orelse continue;
            const bound = (try annotation_emit.handler_phase_bound(
                arena,
                annotations,
                operation,
                phase,
                scan_dir,
            )).?;
            const text = try std.fmt.allocPrint(
                arena,
                "@" ++ "import(\"{s}\").{s}",
                .{ bound.import_path, name },
            );
            for (types[0..count]) |known| {
                if (std.mem.eql(u8, known, text)) break;
            } else {
                types[count] = text;
                count += 1;
            }
        }
    }
    try w.writeAll("        pub const unasked = .{");
    for (types[0..count]) |text| try w.print("\n            {s},", .{text});
    try w.writeAll(if (count == 0) "};\n" else "\n        };\n");
}

fn zig_file(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".zig");
}

/// What a prefetch's struct says of its reads.
pub const PrefetchKeys = union(enum) {
    keys: []const PrefetchKey,
    /// The return type names no such declaration of the file (none, not
    /// public, not a struct written there, or the file does not parse), or
    /// a field's name is not a plain one.
    struct_unread,
    /// A field whose type no read gives.
    field_unread: struct { name: []const u8, type_span: diagnostic.Span },
};

/// The names of the reads of the prefetch whose declaration is `header`
/// (`pub fn name(...) Type`), in `source`: the fields, in their order,
/// of the struct its return type names, which the file declares as
/// `pub const Name = struct { ... };`. A field is a list when its type is
/// a slice of a row, `[]const Row`, and one row when it is an optional
/// one, `?Row`; a row is a struct, which a type's name does not say, so
/// the compiler holds it to that. A file may hold several operations, each
/// with a struct of its own, so the struct is found by the function and
/// not by a fixed name.
pub fn prefetch_keys_read(
    arena: std.mem.Allocator,
    source: []const u8,
    header: []const u8,
) error{OutOfMemory}!PrefetchKeys {
    const returned = return_type(header) orelse return .struct_unread;
    // The tree's slices are of this copy, which the keys outlive.
    const text = try arena.dupeZ(u8, source);
    var tree = try std.zig.Ast.parse(arena, text, .zig);
    defer tree.deinit(arena);

    if (tree.errors.len > 0) return .struct_unread;

    // The last name of the type that is a struct of the file: `Rows` of
    // `?Rows`, and of a type made from it, `Made(Rows)`.
    var end = returned.len;
    while (end > 0) {
        while (end > 0 and !name_char(returned[end - 1])) end -= 1;
        var start = end;
        while (start > 0 and name_char(returned[start - 1])) start -= 1;
        if (start == end) break;
        const keys = try struct_fields(arena, &tree, returned[start..end]);
        if (keys != .struct_unread) return keys;
        end = start;
    }
    return .struct_unread;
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
) error{OutOfMemory}!PrefetchKeys {
    assert(name.len > 0);
    for (tree.rootDecls()) |declaration| {
        const variable = tree.fullVarDecl(declaration) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(variable.ast.mut_token + 1), name)) continue;
        if (variable.visib_token == null) return .struct_unread;
        if (variable.ast.init_node == 0) return .struct_unread;

        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        const container = tree.fullContainerDecl(&buffer, variable.ast.init_node) orelse
            return .struct_unread;
        if (tree.tokens.items(.tag)[container.ast.main_token] != .keyword_struct) {
            return .struct_unread;
        }

        var keys = std.ArrayList(PrefetchKey).init(arena);
        for (container.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            const key = tree.tokenSlice(field.ast.main_token);
            if (!name_plain(key)) return .struct_unread;
            if (field.ast.type_expr == 0) return .struct_unread;
            if (field_mode(tree, field.ast.type_expr)) |mode| {
                try keys.append(.{ .key = key, .mode = mode });
                continue;
            }
            const span = tree.nodeToSpan(field.ast.type_expr);
            return .{ .field_unread = .{
                .name = key,
                .type_span = .{ .start = span.start, .end = span.end },
            } };
        }
        return .{ .keys = keys.items };
    }
    return .struct_unread;
}

/// The read that gives a field of this type; null when none does.
fn field_mode(
    tree: *const std.zig.Ast,
    type_node: std.zig.Ast.Node.Index,
) ?@FieldType(PrefetchKey, "mode") {
    if (tree.nodes.items(.tag)[type_node] == .optional_type) {
        const row = tree.nodes.items(.data)[type_node].lhs;
        return if (row_may_be(tree, row)) .query else null;
    }
    const pointer = tree.fullPtrType(type_node) orelse return null;
    // Not one a phase could write on.
    if (pointer.size != .slice or pointer.const_token == null) return null;
    return if (row_may_be(tree, pointer.ast.child_type)) .query_all else null;
}

/// Whether a type may be a row's: a name that is not one of the
/// language's own types, or a struct written in place.
fn row_may_be(tree: *const std.zig.Ast, node: std.zig.Ast.Node.Index) bool {
    return switch (tree.nodes.items(.tag)[node]) {
        .identifier => !std.zig.primitives.isPrimitive(tree.getNodeSource(node)),
        .field_access => true,
        .grouped_expression => row_may_be(tree, tree.nodes.items(.data)[node].lhs),
        else => container: {
            var buffer: [2]std.zig.Ast.Node.Index = undefined;
            const container = tree.fullContainerDecl(&buffer, node) orelse break :container false;
            const word = tree.tokens.items(.tag)[container.ast.main_token];
            break :container word == .keyword_struct;
        },
    };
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
        \\    items: []const t.OrderItemRow,
        \\};
        \\pub const Other = struct { stock: ?StockRow };
        \\pub const None = struct {};
    ;
    // Its optional, and a type made from it.
    inline for (.{ "?Prefetch", "t.Queries(Prefetch)" }) |returned| {
        const keys = (try prefetch_keys_read(arena, source, header_test ++ returned)).keys;
        try testing.expectEqual(@as(usize, 2), keys.len);
        try testing.expectEqualStrings("order", keys[0].key);
        try testing.expect(keys[0].mode == .query);
        try testing.expectEqualStrings("items", keys[1].key);
        try testing.expect(keys[1].mode == .query_all);
    }
    // A second operation of the file has its own.
    const other = (try prefetch_keys_read(arena, source, header_test ++ "?Other")).keys;
    try testing.expectEqual(@as(usize, 1), other.len);
    try testing.expectEqualStrings("stock", other[0].key);
    // No read at all is a struct with no field.
    const none = (try prefetch_keys_read(arena, source, header_test ++ "?None")).keys;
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
        "const Prefetch = struct { order: ?Row };\n",
        // Another file's, whose fields are not here to read.
        "pub const Prefetch = rows.Prefetch;\n",
        // Not a struct.
        "pub const Prefetch = union { order: u32 };\n",
        // A name the generated file would have to quote.
        "pub const Prefetch = struct { @\"an order\": ?Row };\n",
        // Inside another declaration: not the file's.
        "pub const inner = struct { pub const Prefetch = struct { order: ?Row }; };\n",
        // A file that is not Zig.
        "pub const Prefetch = struct { order: ?Row \n",
    };
    for (unread) |source| {
        try testing.expect(try prefetch_keys_read(arena, source, header) == .struct_unread);
    }
    // A return type that names nothing of the file, and none at all.
    const source = "pub const Prefetch = struct { order: ?Row };\n";
    const headers = [_][]const u8{
        header_test ++ "?rows.Order",
        header_test ++ "void",
        "pub fn prefetch(",
    };
    for (headers) |h| {
        try testing.expect(try prefetch_keys_read(arena, source, h) == .struct_unread);
    }
}

test "prefetch keys: a field is one row or a list of them, and any other is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const header = header_test ++ "t.Queries(Prefetch)";
    for ([_]struct { []const u8, @FieldType(PrefetchKey, "mode") }{
        .{ "?Row", .query },
        .{ "?rows.Order", .query },
        .{ "?(Row)", .query },
        .{ "?struct { name: []const u8 }", .query },
        .{ "[]const Row", .query_all },
        .{ "[]const rows.Order", .query_all },
        .{ "[]const struct { name: []const u8 }", .query_all },
    }) |case| {
        const field_type, const mode = case;
        const source = try std.fmt.allocPrint(arena, "pub const Prefetch = " ++
            "struct {{ first: ?Row, found: {s} }};\n", .{field_type});
        const keys = (try prefetch_keys_read(arena, source, header)).keys;
        try testing.expectEqual(2, keys.len);
        try testing.expectEqualStrings("found", keys[1].key);
        try testing.expectEqual(mode, keys[1].mode);
    }
    for ([_][]const u8{
        "Row",              "u32",          "?u32",         "?[]const u8",
        "[]const u8",       "[]Row",        "?[]const Row", "[]const []const u8",
        "*const Row",       "[*]const Row", "[4]Row",       "??Row",
        "?t.List(Row, 20)", "?enum { a }",
    }) |field_type| {
        errdefer std.debug.print("the type: {s}\n", .{field_type});
        const source = try std.fmt.allocPrint(arena, "pub const Prefetch = " ++
            "struct {{ first: ?Row, found: {s} }};\n", .{field_type});
        const field = (try prefetch_keys_read(arena, source, header)).field_unread;
        try testing.expectEqualStrings("found", field.name);
        try testing.expectEqualStrings(
            field_type,
            source[field.type_span.start..field.type_span.end],
        );
    }
}

const action_zig =
    \\pub const Rows = struct {
    \\    order: ?t.OrderRow,
    \\    items: []const t.OrderItemRow,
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
        const bindings = try annotation_emit.handler_bindings_collect(
            arena,
            annotations,
            &registry_test,
            &.{},
            "src",
        );
        try testing.expectEqual(@as(usize, if (process) 0 else 1), bindings.len);

        // The names of a CALL's rows.
        var keys = std.ArrayList(u8).init(arena);
        try annotation_emit.emit_prefetch_keys_section(keys.writer(), annotations, &registry_test);
        const named = "    &.{ \"order\", \"items\" }, // .get_order\n";
        try testing.expectEqual(process, std.mem.indexOf(u8, keys.items, named) != null);
        try testing.expectEqual(
            !process,
            std.mem.indexOf(u8, keys.items, "    &.{}, // .get_order\n") != null,
        );

        // What the manifest says of each of its phases, and no query for the
        // server to run: this prefetch asks for nothing it is known by.
        const plans_set = @import("annotation_zig_plan.zig").plans_set;
        try plans_set(arena, annotations, scanned.files[0..1]);
        const manifest = try annotation_emit.manifest_text(arena, annotations, &.{}, &.{}, null);
        const sidecar = std.mem.count(u8, manifest, "\"runtime\": \"sidecar\"");
        const native = std.mem.count(u8, manifest, "\"runtime\": \"native\"");
        try testing.expectEqual(@as(usize, if (process) 4 else 0), sidecar);
        try testing.expectEqual(@as(usize, if (process) 0 else 4), native);
        try testing.expectEqual(process, std.mem.indexOf(u8, manifest, "\"keys\": [" ++
            "{ \"key\": \"order\", \"mode\": \"query\" }, " ++
            "{ \"key\": \"items\", \"mode\": \"queryAll\" }]") != null);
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

test "placement: a field of a Zig prefetch's struct that no read gives is refused, at its type" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const source = try std.mem.replaceOwned(u8, arena, action_zig, "[]const t.Ord", "[]t.Ord");
    var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try scanned.add(arena, "src/get_order.zig", source);
    const annotations = scanned.annotations.items;
    try place(arena, &scanned.diagnostics, .process, annotations, scanned.files[0..1]);
    try testing.expectEqual(@as(u32, 1), scanned.diagnostics.errors_total);
    const refusal = scanned.diagnostics.errors[0];
    try testing.expect(refusal.kind == .prefetch_field_unread);
    try testing.expectEqualStrings("items", refusal.name.slice());
    const refused = source[refusal.span.start..refusal.span.end];
    try testing.expectEqualStrings("[]t.OrderItemRow", refused);
    try testing.expectEqual(@as(usize, 0), annotations[1].prefetch_keys.len);
}

test "placement: a Zig action in a process that leaves its handle out is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const annotation_at = std.mem.indexOf(u8, action_zig, "// [handle]").?;
    const handle_at = std.mem.indexOf(u8, action_zig, "pub fn handle").?;
    const render_at = std.mem.indexOf(u8, action_zig, "// [render]").?;
    // The annotation with no function under it, and neither.
    for ([_]struct { usize, []const u8 }{
        .{ handle_at, "[handle] .get_order" }, .{ annotation_at, "[route] .get_order" },
    }) |case| {
        const end, const at = case;
        const left_out = try std.mem.concat(arena, u8, &.{
            action_zig[0..end], action_zig[render_at..],
        });
        for ([_]ZigPlacement{ .server, .process }) |placement| {
            var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
            try scanned.add(arena, "src/get_order.zig", left_out);
            const files = scanned.files[0..1];
            const annotations = scanned.annotations.items;
            try place(arena, &scanned.diagnostics, placement, annotations, files);
            _ = try scanner.operations_check(arena, &scanned.diagnostics, annotations, files);
            const errors = scanned.diagnostics.errors[0..scanned.diagnostics.errors_total];
            if (placement == .server) {
                // One in the server may, as one in TypeScript may today.
                for (errors) |found| try testing.expect(found.kind == .request_phase_missing);
                try testing.expectEqual(@intFromBool(end == annotation_at), errors.len);
                continue;
            }
            try testing.expectEqual(1, errors.len);
            try testing.expect(errors[0].kind == .zig_handle_left_out);
            const span = errors[0].span;
            try testing.expectEqualStrings(at, left_out[span.start..span.end]);
        }
    }
}

test "placement: the table of actions, its paths from the folder that was scanned" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try scanned.add(arena, "app/src/orders/get_order.zig", action_zig);
    const annotations = scanned.annotations.items;
    try place(arena, &scanned.diagnostics, .process, annotations, scanned.files[0..1]);
    try testing.expectEqual(@as(u32, 0), scanned.diagnostics.errors_total);

    const files = scanned.files[0..1];
    const reads = try compile_facts_scan.reads_make(arena, annotations, files);
    const text = try actions_text(arena, "app/src/", annotations, reads, &registry_test, &.{});
    try testing.expectEqualStrings(actions_header ++
        "pub const actions = struct {\n" ++
        "    pub const get_order = struct {\n" ++
        "        pub const route = @" ++ "import(\"orders/get_order.zig\").route;\n" ++
        "        pub const prefetch = @" ++ "import(\"orders/get_order.zig\").prefetch;\n" ++
        "        pub const handle = @" ++ "import(\"orders/get_order.zig\").handle;\n" ++
        "        pub const render = @" ++ "import(\"orders/get_order.zig\").render;\n" ++
        "    };\n" ++
        "};\n", text);
    // `root` has no annotation, and so no place in it.
    try testing.expect(std.mem.indexOf(u8, text, "root") == null);
    const tree = try std.zig.Ast.parse(arena, try arena.dupeZ(u8, text), .zig);
    try testing.expectEqual(@as(usize, 0), tree.errors.len);
    try testing.expectEqualStrings(text, try tree.render(arena));

    const empty = actions_header ++ "pub const actions = struct {};\n";
    const none = try actions_text(arena, "app/src/", &.{}, &.{}, &registry_test, &.{});
    try testing.expectEqualStrings(empty, none);

    // A project in TypeScript has none.
    var other: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try other.add(arena, "app/src/orders/get_order.ts", action_ts);
    const others = other.annotations.items;
    try place(arena, &other.diagnostics, .process, others, other.files[0..1]);
    try testing.expectEqual(@as(u32, 0), other.diagnostics.errors_total);
    try testing.expect(others.len > 0);
    const registry = [_]scanner.OperationEntry{
        .{ .name = "get_stock", .value = 0, .mutation = false },
    };
    const skipped = try actions_text(
        arena,
        "app/src/",
        others,
        try compile_facts_scan.reads_make(arena, others, other.files[0..1]),
        &registry,
        &.{},
    );
    try testing.expectEqualStrings(empty, skipped);
}

/// A worker with what it names and a cron, in a process: `.paid` has a
/// route of its own, `.unpaid` has none.
const workers_zig = "const t = @" ++ "import(\"" ++ product.package ++ "\");\n" ++
    \\pub const Rows = struct { order: ?t.OrderRow };
    \\pub const Context = t.HandlerContext(Rows, Data, Status);
    \\pub const Request = t.RequestContext(Data);
    \\const Private = t.RequestContext(Data);
    \\
    \\// [worker] .charge
    \\// timeout 30s
    \\// failed .unpaid
    \\pub fn charge(ctx: t.WorkerContext(Data), db: *t.ReadDb) !void {
    \\    const order = db.query(Row, "SELECT a FROM b", .{}) orelse return error.Gone;
    \\    if (order.late) return t.action.paid(ctx.id, .{ .late = true });
    \\    t.action.paid(ctx.id, .{ .late = false });
    \\}
    \\
    \\// [prefetch] .unpaid
    \\pub fn unpaid_prefetch(ctx: Private, storage: *t.Storage) t.Queries(Rows) {
    \\    return .{ .order = null };
    \\}
    \\
    \\// [handle] .unpaid
    \\pub fn unpaid_handle(ctx: t.HandlerContext(Rows, Data, Status), db: *t.Db) t.HandleResult {
    \\    return .{ .status = .ok };
    \\}
    \\
    \\// [cron] .sweep
    \\// every 5m
    \\// [prefetch] .sweep
    \\pub fn sweep_prefetch(ctx: Request, storage: *t.Storage) t.Queries(Rows) {
    \\    return .{ .order = null };
    \\}
    \\
    \\// [handle] .sweep
    \\pub fn sweep_handle(ctx: Context, db: *t.Db) t.HandleResult {
    \\    t.worker.charge(ctx.id, .{});
    \\    return .{ .status = .ok };
    \\}
    \\
    \\// [route] .paid
    \\// match POST /orders/:id/paid
    \\pub fn paid_route(params: t.RouteParams, body: []const u8) ?t.Message {
    \\    return null;
    \\}
    \\
    \\// [prefetch] .paid
    \\pub fn paid_prefetch(ctx: Request, storage: *t.Storage) t.Queries(Rows) {
    \\    return .{ .order = null };
    \\}
    \\
    \\// [handle] .paid
    \\pub fn paid_handle(ctx: Context, db: *t.Db) t.HandleResult {
    \\    return .{ .status = .ok };
    \\}
    \\
    \\// [render] .paid
    \\pub fn paid_render(ctx: Context, page: *t.Page) void {}
    \\
;

test "placement: workers and crons in Zig, in a process, and their table" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try scanned.add(arena, "src/pay.zig", workers_zig);
    const annotations = scanned.annotations.items;
    const files = scanned.files[0..1];
    try place(arena, &scanned.diagnostics, .process, annotations, files);
    const targets = try scanner.operations_check(arena, &scanned.diagnostics, annotations, files);
    try body_checks_expect_none(&scanned.diagnostics, annotations, files[0]);

    // Its failure, then what its code names, once, where it is first named.
    try testing.expectEqual(2, targets.len);
    try testing.expectEqualStrings("unpaid", targets[0].operation);
    try testing.expect(targets[0].failure);
    try testing.expectEqualStrings("paid", targets[1].operation);
    try testing.expect(!targets[1].failure);
    const first = std.mem.indexOf(u8, workers_zig, "action.paid").? + "action.".len;
    try testing.expectEqual(first, targets[1].site.start);

    const registry = [_]scanner.OperationEntry{
        .{ .name = "root", .value = 0, .mutation = false },
        .{ .name = "charge", .value = 1, .mutation = true },
        .{ .name = "paid", .value = 2, .mutation = true },
        .{ .name = "sweep", .value = 3, .mutation = true },
        .{ .name = "unpaid", .value = 4, .mutation = true },
    };
    const reads = try compile_facts_scan.reads_make(arena, annotations, files);
    const text = try actions_text(arena, "src", annotations, reads, &registry, targets);
    const from = " = @" ++ "import(\"pay.zig\").";
    const unasked = "        pub const unasked = .{\n" ++
        "            @" ++ "import(\"pay.zig\").Request,\n" ++
        "            @" ++ "import(\"pay.zig\").Context,\n" ++
        "        };\n";
    try testing.expectEqualStrings(actions_header ++
        "pub const actions = struct {\n" ++
        "    pub const charge = struct {\n" ++
        "        pub const worker" ++ from ++ "charge;\n" ++
        "    };\n" ++
        "    pub const paid = struct {\n" ++
        "        pub const route" ++ from ++ "paid_route;\n" ++
        "        pub const prefetch" ++ from ++ "paid_prefetch;\n" ++
        "        pub const handle" ++ from ++ "paid_handle;\n" ++
        "        pub const render" ++ from ++ "paid_render;\n" ++
        unasked ++
        "    };\n" ++
        "    pub const sweep = struct {\n" ++
        "        pub const prefetch" ++ from ++ "sweep_prefetch;\n" ++
        "        pub const handle" ++ from ++ "sweep_handle;\n" ++
        unasked ++
        "    };\n" ++
        "    pub const unpaid = struct {\n" ++
        "        pub const prefetch" ++ from ++ "unpaid_prefetch;\n" ++
        "        pub const handle" ++ from ++ "unpaid_handle;\n" ++
        // A private name and a type written in place: none.
        "        pub const unasked = .{};\n" ++
        "    };\n" ++
        "};\n", text);
    const tree = try std.zig.Ast.parse(arena, try arena.dupeZ(u8, text), .zig);
    try testing.expectEqual(0, tree.errors.len);
    try testing.expectEqualStrings(text, try tree.render(arena));
}

/// What reads a file's text for TypeScript says nothing of Zig in a process.
fn body_checks_expect_none(
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    file: scanner.CodeRecord,
) !void {
    body_checks.worker_uses_check(diagnostics, 0, file, annotations);
    body_checks.operation_uses_check(diagnostics, 0, file, annotations);
    for (annotations) |ann| {
        if (ann.phase != .worker) continue;
        body_checks.worker_reads_check(diagnostics, ann, file.code, "//");
    }
    mistakes.check(diagnostics, annotations, &.{file});
    for (diagnostics.errors_slice()) |found| std.debug.print("{s}\n", .{@tagName(found.kind)});
    try testing.expectEqual(0, diagnostics.errors_total);
}

test "placement: workers and crons in Zig are refused in the server" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try scanned.add(arena, "src/pay.zig", workers_zig);
    const annotations = scanned.annotations.items;
    const files = scanned.files[0..1];
    try place(arena, &scanned.diagnostics, .server, annotations, files);
    _ = try scanner.operations_check(arena, &scanned.diagnostics, annotations, files);
    for ([_]diagnostic.Kind{ .worker_in_zig, .cron_in_zig, .worker_names_zig_action }) |kind| {
        for (scanned.diagnostics.errors_slice()) |found| {
            if (found.kind == kind) break;
        } else return error.NotRefused;
    }
}

test "placement: a helper that starts a worker is refused, whatever file it is in" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const helper = "const t = @" ++ "import(\"" ++ product.package ++ "\");\n" ++
        "pub fn start(id: u128) void {\n    t.worker.charge(id, .{});\n}\n";
    var scanned: Scanned = .{ .annotations = std.ArrayList(Annotation).init(arena) };
    try scanned.add(arena, "src/pay.zig", workers_zig);
    try scanned.add(arena, "src/helper.zig", helper);
    try place(
        arena,
        &scanned.diagnostics,
        .process,
        scanned.annotations.items,
        &scanned.files,
    );
    try testing.expectEqual(1, scanned.diagnostics.errors_total);
    const refusal = scanned.diagnostics.errors[0];
    try testing.expect(refusal.kind == .worker_used_outside_handle);
    try testing.expectEqual(1, refusal.file);
    try testing.expectEqualStrings("t.worker", refusal.span.text(helper));
}
