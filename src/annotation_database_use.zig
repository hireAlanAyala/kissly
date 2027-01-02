//! A `db` stays in the function it is given to. The build checks a
//! phase's SQL where the phase calls `db.query(`, `db.queryAll(` or
//! `db.execute(` (`annotation_sql.zig`: written out, never a value in
//! its text, a read or a write as the phase may, no REPLACE). A function
//! that is given `db` runs SQL that nothing of this sees: a visitor's
//! text pasted into it was run, and a [prefetch] whose queries were all
//! in one ran none of them (promise 20 of `database_guarantees.zig`). So
//! in a [prefetch] and a [handle] the parameter is named `db`
//! (`prefetch_parameters`, `db_not_named`), and its name is only the receiver of a call, made
//! there (`db_not_called`), that `annotation_sql.zig` has read
//! (`db_call_not_read`). A worker's is held to the same by its words
//! (`worker_reads_check`).
//!
//! The file is read as a syntax tree, as `annotation_call_shape.zig`
//! reads it, so that a word in a string or a comment, a member and
//! another variable named `db` are none of the parameter's. What the
//! tree cannot tell apart is refused: `db` declared again with `var` is
//! still the parameter.
//!
//! Zig handlers are not read here: their SQL is a comptime argument, in
//! a helper as in the handler, which no value can be a part of.

const std = @import("std");
const assert = std.debug.assert;

const client_closure = @import("client_closure.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");
const ts = @import("tree_sitter.zig");

const Annotation = scanner.Annotation;
const FileRecord = scanner.FileRecord;
const Kind = diagnostic.Kind;
const Span = diagnostic.Span;

/// The name a phase's second parameter has.
const db_name = "db";

/// What each file's grammar has for a line comment.
const line_comment = "//";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Every [prefetch] and [handle] of a sidecar's language, held to it.
/// `files` are the handler files, which the annotations are of, and
/// `codes` their code: the tree is of the file, and `annotation_sql.zig`
/// finds the calls it read in the code (`annotation_code.zig`).
///
/// A project has thousands of phases, and any number of them in one
/// file: a file is parsed once and gone through once, its annotations in
/// the order they are written, and a phase's body is walked once.
pub fn check(
    allocator: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    files: []const FileRecord,
) error{OutOfMemory}!void {
    var frames = std.ArrayList(Frame).init(allocator);
    defer frames.deinit();

    var start: usize = 0;
    while (start < annotations.len) {
        const index = annotations[start].file_index;
        // A file's annotations are together: it is read whole.
        const count = for (annotations[start..], 0..) |*annotation, count| {
            if (annotation.file_index != index) break count;
        } else annotations.len - start;
        const of_file = annotations[start..][0..count];
        try file_check(&frames, diagnostics, of_file, &codes[index], &files[index]);
        start += count;
    }
    assert(start == annotations.len);
}

fn file_check(
    frames: *std.ArrayList(Frame),
    diagnostics: *diagnostic.List,
    annotations: []const Annotation,
    code: *const scanner.CodeRecord,
    file: *const FileRecord,
) error{OutOfMemory}!void {
    const language = client_closure.grammar_of(file.path) orelse return;
    const tree = ts.parse(switch (language) {
        .typescript => ts.typescript(),
        .javascript => ts.javascript(),
        // `grammar_of` names none for a Zig file, nor for a Rust one.
        .zig, .rust => unreachable,
    }, file.content) orelse return error.OutOfMemory;
    defer tree.deinit();

    // Refused by the client's checks (`client_file_not_parsed`).
    if (tree.root().has_error()) return;
    var statements = ts.Cursor.init(tree.root());
    defer statements.deinit();

    if (!statements.child_first()) return;
    for (annotations) |*annotation| {
        if (annotation.phase != .prefetch and annotation.phase != .execute) continue;
        if (annotation.binding != .function) continue;
        const header = annotation.binding.function.header;
        // The binding read the head of a function with a body there, in
        // a file that parses.
        while (statements.current().end() <= header.start) assert(statements.sibling_next());
        try phase_check(&.{
            .frames = frames,
            .diagnostics = diagnostics,
            .annotation = annotation,
            .code = code.code,
            .content = file.content,
            .function = function_find(statements.current(), header) orelse unreachable,
        });
    }
}

/// A node the walk is inside of, and whether it declares the name that
/// is looked for: asked once, when a use of the name is first met in it.
const Frame = struct { node: ts.Node, declares: ?bool = null };

const Phase = struct {
    /// The walk's, kept from one phase to the next for its memory.
    frames: *std.ArrayList(Frame),
    diagnostics: *diagnostic.List,
    annotation: *const Annotation,
    code: []const u8,
    content: []const u8,
    /// The function under the annotation, with its parameters.
    function: ts.Node,

    fn text(phase: *const Phase, node: ts.Node) []const u8 {
        return phase.content[node.start()..node.end()];
    }

    /// A name's own word, read or written: a variable, or a key that is
    /// one (`{ db }`), and no member, key or type of that name.
    fn word(phase: *const Phase, node: ts.Node) ?[]const u8 {
        return word_of(phase.content, node);
    }

    fn refuse(phase: *const Phase, kind: Kind, at: ts.Node, name: []const u8) void {
        const annotation = phase.annotation;
        const span: Span = .{ .start = at.start(), .end = at.end() };
        const at_error: ?u32 = if (kind == .db_not_named) null else span.start;
        consequences_remove(phase.diagnostics, annotation, at_error);
        var made = diagnostic.make(kind, annotation.file_index, span, .{
            .annotation = annotation.span,
            .name = name,
        });
        if (kind == .db_not_called) {
            made.help_code = if (annotation.phase == .prefetch) shape_prefetch else shape_handle;
        }
        phase.diagnostics.add(made);
    }
};

/// `Phase.word`, of a file's `content`.
pub fn word_of(content: []const u8, node: ts.Node) ?[]const u8 {
    const names = eql(node.kind(), "identifier") or
        eql(node.kind(), "shorthand_property_identifier") or
        eql(node.kind(), "shorthand_property_identifier_pattern");
    return if (names) content[node.start()..node.end()] else null;
}

/// The shape to write instead: a function makes values, and the phase
/// has the SQL.
pub const shape_prefetch =
    "return { order: db.query(\"SELECT * FROM orders WHERE id = ?1\", [order_id(ctx)]) };";
pub const shape_handle =
    "db.execute(\"INSERT INTO orders (id, note) VALUES (?1, ?2)\", [ctx.id, note_of(ctx)], {});";

fn phase_check(phase: *const Phase) error{OutOfMemory}!void {
    const parameter = switch (try parameter_read(phase)) {
        .refused => return,
        .none => null,
        .named => |node| node,
    };
    try uses_check(phase, parameter);
}

/// The first function with a body that begins in a header. Its end is the
/// tree's word: the binding's can be cut short by a template in another's
/// `${}`.
fn function_find(statement: ts.Node, header: Span) ?ts.Node {
    var cursor = ts.Cursor.init(statement);
    defer cursor.deinit();

    while (true) {
        const node = cursor.current();
        const within = node.start() >= header.start and node.start() < header.end;
        if (within and function_like(node) and node.child_by_field("body") != null) return node;
        const apart = node.end() <= header.start or node.start() >= header.end;
        if (!apart and cursor.child_first()) continue;
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) return null;
        }
    }
}

pub fn function_like(node: ts.Node) bool {
    // Its `parameter` is the error.
    if (eql(node.kind(), "catch_clause")) return false;
    return node.child_by_field("parameters") != null or node.child_by_field("parameter") != null;
}

const Parameter = union(enum) {
    /// The function takes no `db`, or never uses what it is given.
    none,
    /// Where the function names it `db`.
    named: ts.Node,
    refused,
};

/// The second parameter, which must be the one name `db`. Renamed or
/// taken apart, nothing the build reads by that name is there; and a
/// rest parameter holds it in a list. A [prefetch]'s names are held to
/// it already, both of them (`prefetch_parameters`).
fn parameter_read(phase: *const Phase) error{OutOfMemory}!Parameter {
    // An arrow's one parameter without parentheses has no second.
    const parameters = phase.function.child_by_field("parameters") orelse return .none;
    var count: u32 = 0;
    for (0..parameters.named_count()) |index| {
        const parameter = parameters.named_child(@intCast(index));
        if (eql(parameter.kind(), "comment")) continue;
        var pattern = parameter.child_by_field("pattern") orelse parameter;
        // TypeScript's `this: void`, which is no parameter.
        if (eql(pattern.kind(), "this")) continue;
        if (eql(pattern.kind(), "assignment_pattern")) pattern = pattern.child_by_field("left").?;
        count += 1;
        if (eql(pattern.kind(), "rest_pattern")) return misnamed(phase, pattern);
        if (count < 2) continue;
        if (!eql(pattern.kind(), "identifier")) return misnamed(phase, pattern);
        if (eql(phase.text(pattern), db_name)) return .{ .named = pattern };
        // `_db`, as an unused one is often called.
        return if (try parameter_used(phase, pattern)) misnamed(phase, pattern) else .none;
    }
    return .none;
}

fn misnamed(phase: *const Phase, pattern: ts.Node) Parameter {
    if (phase.annotation.phase == .execute) phase.refuse(.db_not_named, pattern, "");
    return .refused;
}

fn parameter_used(phase: *const Phase, parameter: ts.Node) error{OutOfMemory}!bool {
    var words = Words.init(phase, phase.text(parameter));
    defer words.deinit();

    while (try words.next()) |node| {
        if (node.start() == parameter.start()) continue;
        if (eql(phase.word(node).?, words.name) and !words.shadowed(node)) return true;
    }
    return false;
}

/// Every name's word in a phase's function, in order, with the nodes it
/// is in. The cursor visits each node once, as
/// `annotation_call_shape.zig`'s does; a node's own parent is not asked
/// for, which tree-sitter finds from the file's top each time.
const Words = struct {
    phase: *const Phase,
    /// The name whose other declarations are looked for.
    name: []const u8,
    cursor: ts.Cursor,
    /// What the current node is in, the phase's function first.
    frames: *std.ArrayList(Frame),
    state: enum { before, within, ended } = .before,

    fn init(phase: *const Phase, name: []const u8) Words {
        assert(name.len > 0);
        phase.frames.clearRetainingCapacity();
        return .{
            .phase = phase,
            .name = name,
            .cursor = ts.Cursor.init(phase.function),
            .frames = phase.frames,
        };
    }

    fn deinit(words: *Words) void {
        words.cursor.deinit();
    }

    fn next(words: *Words) error{OutOfMemory}!?ts.Node {
        while (words.state != .ended) {
            if (words.state == .within) try words.step();
            if (words.state == .ended) break;
            words.state = .within;
            const node = words.cursor.current();
            if (words.phase.word(node) != null) return node;
        }
        return null;
    }

    fn step(words: *Words) error{OutOfMemory}!void {
        const node = words.cursor.current();
        if (words.cursor.child_first()) return words.frames.append(.{ .node = node });
        while (!words.cursor.sibling_next()) {
            if (!words.cursor.parent()) {
                assert(words.frames.items.len == 0);
                words.state = .ended;
                return;
            }
            _ = words.frames.pop().?;
        }
    }

    /// The node the current one is in, `above` further out. A word is
    /// never the phase's function, nor its child but for a name.
    fn within(words: *const Words, above: usize) ?ts.Node {
        const frames = words.frames.items;
        return if (above < frames.len) frames[frames.len - 1 - above].node else null;
    }

    /// Whether the current word, at `node`, is another variable's of the
    /// name, declared inside the phase around it: a parameter, a `const`
    /// or `let`, a function, a loop's or a catch's.
    fn shadowed(words: *const Words, node: ts.Node) bool {
        for (words.frames.items[1..]) |*frame| {
            const declares = frame.declares orelse
                scope_declares(words.phase.content, frame.node, words.name);
            frame.declares = declares;
            if (!declares) continue;
            if (eql(frame.node.kind(), "for_in_statement")) {
                // What is gone through is read before the loop's name is.
                const right = frame.node.child_by_field("right").?;
                if (node.start() >= right.start() and node.end() <= right.end()) continue;
            }
            return true;
        }
        return false;
    }

    /// `arguments` in a function of its own, or in an arrow that is the
    /// phase itself, is not the phase's list of parameters.
    fn arguments_own(words: *const Words) bool {
        const frames = words.frames.items;
        if (eql(frames[0].node.kind(), "arrow_function")) return true;
        for (frames[1..]) |*frame| {
            const arrow = eql(frame.node.kind(), "arrow_function");
            if (function_like(frame.node) and !arrow) return true;
        }
        return false;
    }
};

/// Each use of the parameter: a call that was read, or refused.
fn uses_check(phase: *const Phase, parameter: ?ts.Node) error{OutOfMemory}!void {
    const body = phase.annotation.binding.function.body;
    var read = sql_calls.CallIterator.init(phase.code, body, line_comment);
    var read_last: ?u32 = null;
    var refused_last: ?ts.Node = null;
    var words = Words.init(phase, db_name);
    defer words.deinit();

    while (try words.next()) |node| {
        const name = phase.word(node).?;
        if (eql(name, "arguments")) {
            if (!words.arguments_own()) phase.refuse(.db_not_called, node, "holds `db`");
            continue;
        }
        const declared = parameter orelse continue;
        if (!eql(name, db_name) or node.start() == declared.start()) continue;
        if (words.shadowed(node)) continue;
        const said = switch (use_read(&words, node)) {
            .type_only, .method_unknown => continue,
            .call => {
                // Both go through the file in order.
                // By where the method's name ends: `db` itself may stand
                // elsewhere in the code (`annotation_code.zig`).
                const method_end = words.within(0).?.end();
                while (read_last == null or read_last.? < method_end) {
                    read_last = if (read.next()) |call| call.name.end else phase.function.end();
                }
                if (read_last.? != method_end) phase.refuse(.db_call_not_read, node, "");
                continue;
            },
            .other => |said| said,
        };
        // `db.execute.call(db, ...)`: one mistake.
        if (refused_last) |last| if (argument_of(&words, last)) continue;
        phase.refuse(.db_not_called, node, said);
        refused_last = node;
    }
}

const Use = union(enum) {
    /// `db.execute(...)`, or as it might be written.
    call,
    /// `db.all(...)`: refused by that name (`db_method_unknown`).
    method_unknown,
    /// `typeof db`, as a type: nothing of it is there when it runs.
    type_only,
    /// Anything else, as the refusal says it.
    other: []const u8,
};

fn use_read(words: *const Words, node: ts.Node) Use {
    if (eql(node.kind(), "shorthand_property_identifier")) return .{ .other = kept };
    const parent = words.within(0).?;
    const kind = parent.kind();
    if (eql(kind, "type_query")) return .type_only;
    if (eql(kind, "arguments")) return .{ .other = "given to a function" };
    const returned = eql(kind, "return_statement") or eql(kind, "arrow_function");
    if (returned) return .{ .other = "returned" };
    if (eql(kind, "variable_declarator") or eql(kind, "assignment_expression")) {
        return .{ .other = "given another name" };
    }
    if (eql(kind, "pair") or eql(kind, "array")) return .{ .other = kept };
    if (!eql(kind, "member_expression")) return .{ .other = "not a call" };
    const outer = words.within(1).?;
    if (eql(outer.kind(), "type_query")) return .type_only;
    const called = eql(outer.kind(), "call_expression") and
        outer.child_by_field("function").?.id == parent.id;
    if (!called) return .{ .other = "not called here" };
    const method = words.phase.text(parent.child_by_field("property").?);
    for ([_][]const u8{ "query", "queryAll", "execute" }) |name| {
        if (eql(method, name)) return .call;
    }
    return .method_unknown;
}

const kept = "put into a value";

/// Whether the current word is an argument of a call of what `last` is a
/// part of.
fn argument_of(words: *const Words, last: ts.Node) bool {
    if (!eql(words.within(0).?.kind(), "arguments")) return false;
    const function = words.within(1).?.child_by_field("function") orelse return false;
    return last.start() >= function.start() and last.end() <= function.end();
}

/// Whether the function, block, loop or `catch` at `scope` declares
/// `name`, in the file `content`.
pub fn scope_declares(content: []const u8, scope: ts.Node, name: []const u8) bool {
    // A function's, an arrow's one, a catch's.
    for ([_][]const u8{ "parameters", "parameter" }) |field| {
        const declared = scope.child_by_field(field) orelse continue;
        if (binds(content, declared, name)) return true;
    }
    if (eql(scope.kind(), "for_in_statement")) {
        const kind = scope.child_by_field("kind") orelse return false;
        if (eql(content[kind.start()..kind.end()], "var")) return false;
        return binds(content, scope.child_by_field("left").?, name);
    }
    const block = eql(scope.kind(), "statement_block") or eql(scope.kind(), "for_statement") or
        eql(scope.kind(), "switch_case") or eql(scope.kind(), "switch_default");
    if (!block) return false;
    var cursor = ts.Cursor.init(scope);
    defer cursor.deinit();

    var more = cursor.child_first();
    while (more) : (more = cursor.sibling_next()) {
        const child = cursor.current();
        const declared = if (eql(child.kind(), "lexical_declaration"))
            child
        else if (eql(child.kind(), "function_declaration"))
            child.child_by_field("name").?
        else
            continue;
        if (binds(content, declared, name)) return true;
    }
    return false;
}

/// Whether a parameter list, a pattern or a `const` declares `name`: its
/// words, but for types, computed keys and what stands after an `=`.
pub fn binds(content: []const u8, pattern: ts.Node, name: []const u8) bool {
    var cursor = ts.Cursor.init(pattern);
    defer cursor.deinit();

    // The nodes after an `=` beside it: a default, or a value.
    var value = false;
    while (true) {
        const node = cursor.current();
        const passed = value or eql(cursor.field() orelse "", "type") or
            eql(node.kind(), "computed_property_name");
        if (!passed) {
            if (word_of(content, node)) |word| if (eql(word, name)) return true;
            if (cursor.child_first()) continue;
        }
        if (eql(node.kind(), "=")) value = true;
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) return false;
            value = false;
        }
    }
}

/// One error for one mistake: what the prefetch then returns is not one
/// of its queries, and a GET's handle given `db` away was taken to
/// write. Neither is said beside it. No place: the handle's `db` has
/// another name, and whether it writes is asked once it has its own.
fn consequences_remove(
    diagnostics: *diagnostic.List,
    annotation: *const Annotation,
    at_maybe: ?u32,
) void {
    // A list that is full does not hold every error it has counted.
    if (diagnostics.errors_total > diagnostics.errors_count) return;
    var kept_count: u32 = 0;
    for (diagnostics.errors_slice()) |said| {
        const same = said.file == annotation.file_index and
            std.meta.eql(said.annotation, @as(?Span, annotation.span));
        const follows = same and switch (said.kind) {
            .prefetch_value_not_query, .prefetch_returns_no_object => true,
            .get_writes => if (at_maybe) |at|
                said.span.start <= at and at < said.span.end
            else
                true,
            else => false,
        };
        if (follows) continue;
        diagnostics.errors[kept_count] = said;
        kept_count += 1;
    }
    assert(kept_count <= diagnostics.errors_count);
    diagnostics.errors_count = kept_count;
    diagnostics.errors_total = kept_count;
}
