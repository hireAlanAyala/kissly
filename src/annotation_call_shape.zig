//! One shape for every call of the SDK: the same arguments each time,
//! its options, data or parameters last and always there, empty when
//! there is nothing to say (docs/internal/decision-one-call-shape.md).
//! The build refuses, at the developer's line and with the call as it
//! is to be written:
//!
//! - `page.html(markup)`, `page.run(code)`, `page.pack(name)`,
//!   `worker.<name>(id)` and `action.<name>(id)`: the last argument left out
//!   (`call_argument_left_out`), and one argument too many
//!   (`call_argument_extra`);
//! - a worker's `pack(bytes)` and `unpack(name)`, where the file imports
//!   them, in the same way; and a `pack` whose options, written in the
//!   call, do not say who may see the file (`worker_pack_access_missing`).
//!   Options it cannot read there, as a variable's, are left to their type
//!   and to the SDK, which refuses the call when it is made
//!   (packages/ts/src/pack.ts);
//! - a handle's `packDelete(name)`, where the file imports it, in the
//!   same way; and one that stands in another phase or in a worker
//!   (`pack_delete_outside_handle`). In a helper it is let through: which
//!   phase calls the helper is known when it runs, and the SDK refuses the
//!   call there;
//! - `pack.delete(name, {})`, as it was written before it was a function
//!   of its own (`pack_delete_renamed`);
//! - `db.execute(sql, [...])` with its options left out, the third
//!   argument of a write: `{}`, or `{ rows: 1 }` where the write says its
//!   rows (`write_rows_unstated` when its SQL can miss), and the rows said
//!   after the call, `.expectRows(1)`, which is no call of the SDK's
//!   (`write_rows_after_call`);
//! - `db.query`, `db.queryAll` and `db.execute` whose parameters are not
//!   one list written in place (`sql_parameters_not_list`): none, a
//!   value on its own, several. The list is written in place, `[...]`,
//!   and one made before is spread into it, `[...ids]`: from a name on
//!   its own (`db.query(sql, id)`) the build cannot tell a list from the
//!   one value the call was given before the parameters were a list, and
//!   it must never take the one for the other.
//!
//! Which calls are the SDK's is read as the build's other checks read
//! it: `page` by its name in every function of a file, since a helper
//! that writes on a page is given it under that name
//! (`client_literals.zig`, `Call`); `worker`, `action` and `db` in the
//! bodies of the phases that have them; and `db` in a helper whose
//! parameter `db` is declared one of the SDK's (`db_types`). A call it
//! cannot read, as one of a `db` a helper was given with no type, is
//! refused by the SDK when it is made (packages/ts/src/arguments.ts).
//!
//! The file is read as a syntax tree, as `client_literals.zig` reads
//! it, never by its text. A file with no whole tree is refused by the
//! client's checks (`client_file_not_parsed`) and passed over here.

const std = @import("std");
const assert = std.debug.assert;

const product = @import("product.zig");
const annotation_code = @import("annotation_code.zig");
const body_checks = @import("annotation_body_checks.zig");
const database_use = @import("annotation_database_use.zig");
const client_closure = @import("client_closure.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sql_reader = @import("annotation_sql.zig");
const ts = @import("tree_sitter.zig");
const zig_phases = @import("annotation_zig_phases.zig");

const Annotation = scanner.Annotation;
const FileRecord = scanner.FileRecord;
const Kind = diagnostic.Kind;
const Span = diagnostic.Span;

/// Every call read here takes two arguments: what it is about, and its
/// options or its list. A write takes its options after its list.
const arguments_count = 2;
const write_arguments_count = 3;

/// How a write's rows were said before they were an option.
const rows_method = "expectRows";

/// The longest text of an argument that a refusal writes again in the
/// call it shows, in bytes. What it bounds: the line shown, which the
/// writer cuts at `line_columns_max` (160); a longer one is shown by its
/// name, as `markup`.
const argument_shown_max = 72;

/// The SDK's types of a phase's `db` (packages/ts/src/types.ts).
const db_types = [_][]const u8{ "PrefetchDb", "WriteDb", "ReadDb" };

/// A call of the SDK's that takes two arguments.
const Shape = struct {
    /// The first argument's name, and the last's.
    first: []const u8,
    last: []const u8,
    /// The last is a list: a statement's parameters.
    list: bool = false,
    /// A write: its options follow the list.
    write: bool = false,

    fn count(shape: Shape) usize {
        return if (shape.write) write_arguments_count else arguments_count;
    }

    fn of(object: []const u8, method: []const u8) ?Shape {
        if (eql(object, "page")) {
            if (eql(method, "html")) return .{ .first = "markup", .last = "place" };
            if (eql(method, "run")) return .{ .first = "code", .last = "values" };
            if (eql(method, "pack")) return .{ .first = "name", .last = "shown" };
            return null;
        }
        if (eql(object, body_checks.primitive_worker)) return .{ .first = "id", .last = "data" };
        if (eql(object, body_checks.primitive_operation)) {
            return .{ .first = "id", .last = "data" };
        }
        if (eql(object, "db")) {
            for ([_][]const u8{ "query", "queryAll", "execute" }) |name| {
                if (!eql(method, name)) continue;
                const write = eql(name, "execute");
                return .{ .first = "sql", .last = "parameters", .list = true, .write = write };
            }
        }
        return null;
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

const Checker = struct {
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    file: FileRecord,
    file_index: u16,
    /// The words of the SDK's files that this file imports
    /// (`packs_imported`), under the names it gives them.
    packs: [packs_words.len]?[]const u8,
    uses: *Uses,
    deletes: *std.ArrayListUnmanaged(Uses.Delete),
};

/// What the handler files do with files. The server the build makes
/// follows it (`annotation_scanner.zig`, `uses_pack_text`).
pub const Uses = struct {
    /// The project packs files, or shows them.
    pack: bool = false,
    /// Each place that deletes them.
    deletes: []const Delete = &.{},

    pub const Delete = struct {
        file_index: u16,
        /// The operation whose handle it is in; null in a helper, which any
        /// handle may call.
        operation: ?[]const u8,
    };
};

/// A worker's own two calls about a file and a handle's one, and the name
/// of the module.
const packs_words = [_][]const u8{ pack_word, "unpack", pack_delete_word };
const pack_word = "pack";
const pack_delete_word = "packDelete";
const sdk_module = product.package;

/// How a handle deleted a file before: a method of `pack`.
const pack_delete_method = "delete";

/// Every call of the SDK's in the files of a sidecar's language, held to
/// its shape. `files` are the handler files and what they import: the
/// annotations are of the first of them. What they do with files is the
/// answer: a project that packs or shows them has a server with a store.
pub fn check(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    files: []const FileRecord,
) !Uses {
    var uses: Uses = .{};
    var deletes: std.ArrayListUnmanaged(Uses.Delete) = .empty;
    for (files, 0..) |file, index| {
        if (std.mem.endsWith(u8, file.path, ".zig")) {
            // Its calls are held to their shapes by the compiler.
            const use = try zig_phases.packs_use(arena, @intCast(index), file.content, annotations);
            if (use.used) uses.pack = true;
            for (use.deletes) |operation| try deletes.append(arena, .{
                .file_index = @intCast(index),
                .operation = operation,
            });
            continue;
        }
        const language = client_closure.grammar_of(file.path) orelse continue;
        const tree = ts.parse(switch (language) {
            .typescript => ts.typescript(),
            .javascript => ts.javascript(),
            // `grammar_of` names none for a Zig file, nor for a Rust one.
            .zig, .rust => unreachable,
        }, file.content) orelse return error.OutOfMemory;
        defer tree.deinit();

        if (tree.root().has_error()) continue;
        const packs = packs_imported(file.content, tree.root());
        for (packs) |name| if (name != null) {
            uses.pack = true;
        };
        const checker: Checker = .{
            .packs = packs,
            .uses = &uses,
            .deletes = &deletes,
            .arena = arena,
            .diagnostics = diagnostics,
            .annotations = annotations,
            .file = file,
            .file_index = @intCast(index),
        };
        try tree_walk(&checker, tree.root());
    }
    // Only a file that imports the SDK's word deletes.
    if (deletes.items.len > 0) assert(uses.pack);
    uses.deletes = deletes.items;
    return uses;
}

/// The names that a file imports the SDK's `packs_words` under. The
/// SDK is imported by its names: `import * as` gives none here, and such a
/// call is refused by the server when it is made, in words that say so
/// (`worker_dispatch.zig`, `files_ask`).
fn packs_imported(content: []const u8, root: ts.Node) [packs_words.len]?[]const u8 {
    var names: [packs_words.len]?[]const u8 = @splat(null);
    for (0..root.named_count()) |index| {
        const statement = root.named_child(@intCast(index));
        if (!eql(statement.kind(), "import_statement")) continue;
        const source = statement.child_by_field("source") orelse continue;
        const quoted = content[source.start()..source.end()];
        if (quoted.len < 2 or !eql(quoted[1 .. quoted.len - 1], sdk_module)) continue;
        const clause = child_of_kind(statement, "import_clause") orelse continue;
        const imports = child_of_kind(clause, "named_imports") orelse continue;
        for (0..imports.named_count()) |place| {
            const specifier = imports.named_child(@intCast(place));
            const name = specifier.child_by_field("name") orelse continue;
            const alias = specifier.child_by_field("alias") orelse name;
            for (packs_words, &names) |word, *imported| {
                if (!eql(content[name.start()..name.end()], word)) continue;
                imported.* = content[alias.start()..alias.end()];
            }
        }
    }
    return names;
}

fn child_of_kind(node: ts.Node, kind: []const u8) ?ts.Node {
    return for (0..node.named_count()) |index| {
        const child = node.named_child(@intCast(index));
        if (eql(child.kind(), kind)) break child;
    } else null;
}

/// Every call of the tree, in the order they begin. The cursor visits
/// each node once: its first child, else its next sibling, else up to
/// the first of its ancestors that has one.
fn tree_walk(checker: *const Checker, root: ts.Node) !void {
    var cursor = ts.Cursor.init(root);
    defer cursor.deinit();

    while (true) {
        const node = cursor.current();
        if (eql(node.kind(), "call_expression")) try call_check(checker, node);
        if (cursor.child_first()) continue;
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) return;
        }
    }
}

fn call_check(checker: *const Checker, node: ts.Node) !void {
    const content = checker.file.content;
    const function = node.child_by_field("function") orelse return;
    const arguments = node.child_by_field("arguments") orelse return;
    // A tagged template has no argument list.
    if (!eql(arguments.kind(), "arguments")) return;
    if (eql(function.kind(), "identifier")) return packs_check(checker, node, function, arguments);
    if (!eql(function.kind(), "member_expression")) return;
    const receiver = function.child_by_field("object") orelse return;
    const property = function.child_by_field("property") orelse return;
    if (!eql(receiver.kind(), "identifier")) return;
    const object = content[receiver.start()..receiver.end()];
    if (checker.packs[0]) |pack| {
        const method = content[property.start()..property.end()];
        if (eql(object, pack) and eql(method, pack_delete_method)) {
            return pack_delete_renamed(checker, function, arguments);
        }
    }
    const shape = Shape.of(object, content[property.start()..property.end()]) orelse return;
    if (!sdk_object(checker, node, object)) return;
    if (eql(object, "page") and eql(shape.last, "shown")) checker.uses.pack = true;
    const call: Call = .{
        .name = content[function.start()..function.end()],
        .shape = shape,
        .arguments = arguments,
    };
    if (shape.write) {
        if (try rows_after_call_check(checker, node, call)) return;
    }
    return shape_check(checker, call, function);
}

/// Whether the write `node` says its rows after the call,
/// `db.execute(sql, [...]).expectRows(1)`: refused at the word, with the
/// call as it is written now, and nothing else is said of the call.
fn rows_after_call_check(checker: *const Checker, node: ts.Node, call: Call) !bool {
    const content = checker.file.content;
    const member = node.parent() orelse return false;
    if (!eql(member.kind(), "member_expression")) return false;
    const property = member.child_by_field("property") orelse return false;
    if (!eql(content[property.start()..property.end()], rows_method)) return false;
    const outer = member.parent() orelse return false;
    if (!eql(outer.kind(), "call_expression")) return false;
    const said = outer.child_by_field("arguments") orelse return false;

    var given: [write_arguments_count + 1]ts.Node = undefined;
    const count = arguments_read(call.arguments, &given);
    var rows: [write_arguments_count + 1]ts.Node = undefined;
    const rows_count = arguments_read(said, &rows);
    const sql = if (count == 0) call.shape.first else shown(content, given[0], call.shape.first);
    // A value on its own is shown as the list it is to be.
    const listed = count >= 2 and eql(given[1].kind(), "array");
    const list = if (count < 2)
        "[]"
    else if (listed)
        shown(content, given[1], "[...]")
    else
        try std.fmt.allocPrint(checker.arena, "[{s}]", .{shown(content, given[1], "...")});
    const number = if (rows_count == 0) "1" else shown(content, rows[0], "1");
    try refuse(
        checker,
        .write_rows_after_call,
        span_of(property),
        "",
        "{s}({s}, {s}, {{ rows: {s} }})",
        .{ call.name, sql, list, number },
    );
    return true;
}

/// A write whose options are left out: it says its rows there when its
/// SQL can miss, and `{}` when it cannot or the build does not read it.
fn options_left_out(
    checker: *const Checker,
    call: Call,
    function: ts.Node,
    given: []const ts.Node,
) !void {
    assert(call.shape.write);
    assert(given.len == arguments_count);
    const content = checker.file.content;
    const list = shown(content, given[1], "[...]");
    var buffer: [sql_reader.text_max]u8 = undefined;
    const start = given[0].start();
    const sql: []const u8 = if (sql_reader.literal_read(
        content,
        start,
        given[0].end(),
        &buffer,
    )) |literal| literal.text else |_| "";
    const at = span_of(function);
    if (sql_reader.rows_form(sql_reader.statement_read(sql))) |name| {
        const text = try sql_reader.shown(checker.arena, content[start..given[0].end()], sql);
        const rows = if (sql_reader.rows_one(sql)) "1" else "\"any\"";
        const format = "{s}({s}, {s}, {{ rows: {s} }})";
        return refuse(checker, .write_rows_unstated, at, name, format, .{
            call.name, text, list, rows,
        });
    }
    const text = shown(content, given[0], call.shape.first);
    const format = "{s}({s}, {s}, {{}})";
    try refuse(checker, .call_argument_left_out, at, "options", format, .{ call.name, text, list });
}

/// `pack(bytes, options)`, `unpack(name, options)` and
/// `packDelete(name, options)`, as this file imports them.
fn packs_check(
    checker: *const Checker,
    node: ts.Node,
    function: ts.Node,
    arguments: ts.Node,
) !void {
    const called = checker.file.content[function.start()..function.end()];
    for (checker.packs, packs_words) |imported, word| {
        if (!eql(called, imported orelse continue)) continue;
        const call: Call = .{
            .name = called,
            .shape = .{
                .first = if (eql(word, pack_word)) "bytes" else "name",
                .last = "options",
            },
            .arguments = arguments,
        };
        if (eql(word, pack_delete_word)) return pack_delete_check(checker, node, call, function);
        if (eql(word, pack_word) and try pack_access_check(checker, call, function)) return;
        return shape_check(checker, call, function);
    }
}

/// `pack.delete(name, options)`, the name before `packDelete`: refused
/// wherever it is, with the call as it is written now, and nothing else
/// is said of it.
fn pack_delete_renamed(checker: *const Checker, function: ts.Node, arguments: ts.Node) !void {
    assert(checker.packs[0] != null);
    const content = checker.file.content;
    var given: [write_arguments_count + 1]ts.Node = undefined;
    const count = arguments_read(arguments, &given);
    const name = if (count == 0) "name" else shown(content, given[0], "name");
    const at = span_of(function);
    try refuse(checker, .pack_delete_renamed, at, "", pack_delete_word ++ "({s}, {{}})", .{name});
}

/// `packDelete(name, options)`, as this file imports it: a handle's, for
/// the file is deleted in the transaction that deletes its row.
fn pack_delete_check(
    checker: *const Checker,
    node: ts.Node,
    call: Call,
    function: ts.Node,
) !void {
    const around = annotation_of(checker, node);
    try checker.deletes.append(checker.arena, .{
        .file_index = checker.file_index,
        .operation = if (around) |ann| ann.operation else null,
    });
    if (around != null and around.?.phase != .execute) {
        // Shown with a row's name, whatever this call was given: a handle
        // deletes only what a row that its prefetch read names.
        const at = span_of(function);
        return refuse(checker, .pack_delete_outside_handle, at, "", "{s}(row.file, {{}})", .{
            call.name,
        });
    }
    return shape_check(checker, call, function);
}

/// Whether a worker's `pack` was refused because it does not say who may
/// see the file. Refused is only what is certain from the call: its
/// options are left out, or every name in them can be read and none is
/// `public`.
fn pack_access_check(checker: *const Checker, call: Call, function: ts.Node) !bool {
    const content = checker.file.content;
    var given: [write_arguments_count + 1]ts.Node = undefined;
    const count = arguments_read(call.arguments, &given);
    for (given[0..count]) |argument| if (eql(argument.kind(), "spread_element")) return false;

    // The type as the call gives it, for the call shown.
    var file_type: []const u8 = "\"image/jpeg\"";
    if (count >= arguments_count) {
        const options = given[1];
        if (!eql(options.kind(), "object")) return false;
        for (0..options.named_count()) |index| {
            const option = options.named_child(@intCast(index));
            if (eql(option.kind(), "comment")) continue;
            const name = option_name(content, option) orelse return false;
            if (eql(name, "public")) return false;
            if (!eql(name, "type")) continue;
            const value = option.child_by_field("value") orelse option;
            file_type = shown(content, value, file_type);
        }
    }
    const bytes = if (count == 0) call.shape.first else shown(content, given[0], call.shape.first);
    try refuse(
        checker,
        .worker_pack_access_missing,
        span_of(function),
        "",
        "{s}({s}, {{ type: {s}, public: false }})",
        .{ call.name, bytes, file_type },
    );
    return true;
}

/// The name of one option of an object written in place, or null where it
/// is known only when it runs: `...options`, `[name]: true`, or a name
/// with an escape in it.
fn option_name(content: []const u8, option: ts.Node) ?[]const u8 {
    const named = if (eql(option.kind(), "pair"))
        option.child_by_field("key") orelse return null
    else if (eql(option.kind(), "shorthand_property_identifier"))
        option
    else
        return null;
    const text = content[named.start()..named.end()];
    if (std.mem.indexOfScalar(u8, text, '\\') != null) return null;
    if (eql(named.kind(), "computed_property_name")) return null;
    return std.mem.trim(u8, text, "'\"");
}

fn shape_check(checker: *const Checker, call: Call, function: ts.Node) !void {
    const content = checker.file.content;
    const shape = call.shape;
    var given: [write_arguments_count + 1]ts.Node = undefined;
    const count = arguments_read(call.arguments, &given);
    if (shape.list) return list_check(checker, call, function, given[0..count]);
    // `page.html(...given)`: how many it is given is known when it runs.
    for (given[0..count]) |argument| if (eql(argument.kind(), "spread_element")) return;
    if (count < arguments_count) {
        const first = if (count == 0) shape.first else shown(content, given[0], shape.first);
        const at = span_of(function);
        try refuse(checker, .call_argument_left_out, at, shape.last, "{s}({s}, {{}})", .{
            call.name, first,
        });
    }
    if (count > arguments_count) {
        try extra_refuse(checker, call, given[arguments_count]);
    }
}

const Call = struct { name: []const u8, shape: Shape, arguments: ts.Node };

fn extra_refuse(checker: *const Checker, call: Call, extra: ts.Node) !void {
    const shape = call.shape;
    const options = if (shape.write) ", options" else "";
    try refuse(checker, .call_argument_extra, span_of(extra), call.name, "{s}({s}, {s}{s})", .{
        call.name, shape.first, shape.last, options,
    });
}

/// The arguments given, up to one past what a call takes, and their
/// number.
fn arguments_read(arguments: ts.Node, given: *[write_arguments_count + 1]ts.Node) usize {
    var count: usize = 0;
    for (0..arguments.named_count()) |index| {
        const argument = arguments.named_child(@intCast(index));
        if (eql(argument.kind(), "comment")) continue;
        given[count] = argument;
        count += 1;
        if (count == given.len) break;
    }
    return count;
}

/// The annotation whose function `node` stands in; null in a helper.
fn annotation_of(checker: *const Checker, node: ts.Node) ?*const Annotation {
    return for (checker.annotations) |*ann| {
        if (ann.file_index != checker.file_index) continue;
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        const whole = function.declaration;
        if (node.start() >= whole.start and node.start() < whole.end) break ann;
    } else null;
}

/// Whether `object`, the receiver of the call `node`, is the SDK's there.
fn sdk_object(checker: *const Checker, node: ts.Node, object: []const u8) bool {
    if (eql(object, "page")) return true;
    const around = annotation_of(checker, node) orelse
        return eql(object, "db") and db_declared(checker.file.content, node);
    const phase = around.phase;
    const worker = eql(object, body_checks.primitive_worker);
    if (worker or eql(object, body_checks.primitive_operation)) {
        if (phase != @as(scanner.Phase, if (worker) .execute else .worker)) return false;
        return !declared_around(checker.file.content, node, object);
    }
    assert(eql(object, "db"));
    return switch (phase) {
        .prefetch, .execute, .worker => true,
        .translate, .render, .cron => false,
    };
}

/// Whether a scope `node` is in declares `name`, or the file's top does:
/// `rows.map((worker) => worker.label())` is no call of the SDK's.
fn declared_around(content: []const u8, node: ts.Node, name: []const u8) bool {
    var inner = node;
    // Up to the root: a tree is no deeper than its file is long.
    for (0..content.len + 1) |_| {
        const scope = inner.parent() orelse
            return annotation_code.top_declares(content, inner, name);
        if (database_use.scope_declares(content, scope, name)) return true;
        inner = scope;
    } else unreachable;
}

/// Whether a function `node` is in takes a parameter `db` declared as one
/// of the SDK's types: `function save(db: WriteDb, ...)`.
fn db_declared(content: []const u8, node: ts.Node) bool {
    var inner = node;
    // Up to the root: a tree is no deeper than its file is long.
    for (0..content.len + 1) |_| {
        inner = inner.parent() orelse return false;
        const parameters = inner.child_by_field("parameters") orelse continue;
        for (0..parameters.named_count()) |index| {
            const parameter = parameters.named_child(@intCast(index));
            const pattern = parameter.child_by_field("pattern") orelse continue;
            if (!eql(content[pattern.start()..pattern.end()], "db")) continue;
            const annotation = parameter.child_by_field("type") orelse return false;
            const declared = content[annotation.start()..annotation.end()];
            const name = std.mem.trim(u8, declared, ": \t\r\n");
            return for (db_types) |db_type| {
                if (eql(name, db_type)) break true;
            } else false;
        }
    } else unreachable;
}

/// The most values shown by name for a statement whose list is left out.
const values_shown_max = 9;

/// `value_1, value_2` for a statement that takes `?1` and `?2`: the
/// greatest number written, or none.
fn values_named(arena: std.mem.Allocator, sql: []const u8) ![]const u8 {
    var count: u32 = 0;
    for (sql, 0..) |byte, at| {
        if (byte != '?' or at + 1 == sql.len) continue;
        if (!std.ascii.isDigit(sql[at + 1])) continue;
        count = @max(count, sql[at + 1] - '0');
    }
    assert(count <= values_shown_max);
    var names = std.ArrayList(u8).init(arena);
    for (1..count + 1) |number| {
        if (number > 1) try names.appendSlice(", ");
        try names.writer().print("value_{d}", .{number});
    }
    return names.items;
}

/// A statement's parameters: one list, written in place.
fn list_check(
    checker: *const Checker,
    call: Call,
    function: ts.Node,
    given: []const ts.Node,
) !void {
    assert(call.shape.list);
    const content = checker.file.content;
    const wanted = call.shape.count();
    const options = if (call.shape.write) ", {}" else "";
    if (given.len >= arguments_count and eql(given[1].kind(), "array")) {
        if (given.len == wanted) return;
        if (given.len > wanted) return extra_refuse(checker, call, given[wanted]);
        return options_left_out(checker, call, function, given);
    }

    const name = call.shape.first;
    const sql = if (given.len == 0) name else shown(content, given[0], name);
    if (given.len < arguments_count) {
        const at: Span = .{
            .start = call.arguments.end() - 1,
            .end = call.arguments.end(),
        };
        return refuse(
            checker,
            .sql_parameters_not_list,
            at,
            "the list is left out",
            "{s}({s}, [{s}]{s})",
            .{ call.name, sql, try values_named(checker.arena, sql), options },
        );
    }
    // What stands between the SQL and the closing parenthesis, as it is
    // written: each value of it is a value of the list, a spread too.
    // A write's last argument is its options when it is an object: the
    // values end before it.
    const last = given[given.len - 1];
    const optioned = call.shape.write and given.len > arguments_count and
        eql(last.kind(), "object");
    const values_end = if (optioned) last.start() else call.arguments.end() - 1;
    const values = content[given[1].start()..values_end];
    const count = given.len - @intFromBool(optioned);
    const label = if (count == arguments_count) "not a list" else "not one list";
    const said = if (optioned) shown(content, last, "{}") else "{}";
    const format = "{s}({s}, [{s}]{s}{s})";
    try refuse(checker, .sql_parameters_not_list, span_of(given[1]), label, format, .{
        call.name,
        sql,
        shown_text(std.mem.trim(u8, values, ", \t\r\n"), "..."),
        if (call.shape.write) ", " else "",
        if (call.shape.write) said else "",
    });
}

/// An argument as it is written, or `name` when it is over a line or
/// longer than a refusal shows.
fn shown(content: []const u8, argument: ts.Node, name: []const u8) []const u8 {
    return shown_text(content[argument.start()..argument.end()], name);
}

pub fn shown_text(text: []const u8, name: []const u8) []const u8 {
    assert(name.len > 0);
    if (text.len == 0 or text.len > argument_shown_max) return name;
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return name;
    return text;
}

fn span_of(node: ts.Node) Span {
    return .{ .start = node.start(), .end = node.end() };
}

/// Refuse a call at `at`, showing it as it is to be written.
fn refuse(
    checker: *const Checker,
    kind: Kind,
    at: Span,
    name: []const u8,
    comptime call_format: []const u8,
    call_arguments: anytype,
) !void {
    var made = diagnostic.make(kind, checker.file_index, at, .{
        .annotation = body_checks.annotation_around(
            checker.file.path,
            checker.annotations,
            at.start,
        ),
        .name = name,
    });
    made.help_code = try std.fmt.allocPrint(checker.arena, call_format, call_arguments);
    checker.diagnostics.add(made);
}
