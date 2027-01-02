//! The two texts of a handler file, and who reads which.
//!
//! - Its `content` (`FileRecord`): the bytes as they were read.
//! - Its `code` (`CodeRecord`): the same bytes, with what each regular
//!   expression holds between its slashes blanked, a call of `db` put
//!   together (`call_join`) and a call of a name of the file's own
//!   marked (`Names`). As long, with the same line breaks, so a place in
//!   one is the same place in the other.
//!
//! Most of the build's checks read a handler as text: they skip strings
//! and comments, count brackets and find words. To them a quote, a
//! backtick, a bracket or a `//` in a regular expression began a string,
//! a block or a comment: valid code was refused, and code after one on
//! its line was not read, a `Date.now()` with it. Whether a `/` divides
//! or begins a regular expression cannot be told from the text before it
//! (`if (x) /"/.test(y)`, `(x) / 2`), so no text reader decides it. The
//! language's own grammar does, here, once, when the file is read.
//!
//! Who reads which, in a scan (`annotation_scanner.zig`, `scan`):
//!
//! - `code`: the walk that finds the annotations and binds their
//!   functions (`file_scan`, `annotation_binding.zig`), and every check
//!   that reads text: `annotation_body_checks.zig`,
//!   `annotation_handle_checks.zig`, `annotation_handle_end.zig`,
//!   `annotation_render_checks.zig`, `annotation_get_writes.zig`,
//!   `annotation_size.zig`, `annotation_mistakes.zig`,
//!   `annotation_query_limit.zig`, `annotation_queries.zig` and
//!   `annotation_sql.zig` for a handler's SQL, and the scanner's own (the
//!   route's trace, the prefetch's plan, whether an action writes).
//! - `content`: what a diagnostic shows (`build_diagnostic.zig`); the
//!   readers of the tree, `annotation_call_shape.zig` and the client's
//!   build (`client_build.zig`, `client_closure.zig`,
//!   `client_literals.zig`); the copy of the handlers that runs
//!   (`annotation_client.zig`), and through it the fingerprint the SDK
//!   takes of what runs.
//! - Both: `annotation_database_use.zig` (the uses of `db` in the tree,
//!   against the calls read in the code) and `annotation_audit.zig` (the
//!   asserts from the tree; the writes, and the statuses kept with
//!   `keep: true`, from the code).
//!
//! The two are two types, so that one is never given for the other: a
//! check that takes `CodeRecord`s cannot be handed the files, nor the
//! diagnostics the code. What a text reader passes on to a generated
//! file is a name, a number or a string's value, and no regular
//! expression is in one: the bytes are the same in both.
//!
//! A word of ours is not ours everywhere. `worker` is the SDK's where the
//! file imports it, and in `rows.map((worker) => worker.name)` it is the
//! arrow's; a file's own function may be called `fetch`. Which of the two
//! a word means is the tree's to say, too: see `Names`.
//!
//! In a template, the code of a `${...}` is code of the grammar's: a
//! regular expression there is blanked too. A page's own script (a
//! `<script type="kissly">` in a template) is the template's text: it
//! stays, and `client_js.zig` reads it by the grammar.
//!
//! A file that does not parse is refused by the client's checks, and
//! what the text readers said of it is not (`List.unread_alone`), so
//! what its half-read tree blanks is never believed.

const std = @import("std");
const assert = std.debug.assert;

const client_closure = @import("client_closure.zig");
const database_use = @import("annotation_database_use.zig");
const scanner = @import("annotation_scanner.zig");
const stdx = @import("stdx");
const ts = @import("tree_sitter.zig");

/// A handler file as the text readers have it. In the order of the
/// scan's files: an annotation's `file_index` is of both.
pub const CodeRecord = struct {
    path: []const u8,
    code: []const u8,
    /// Where each word of `names_watched` begins that is the file's own
    /// name there, and each module's name in a type,
    /// `import("kissly").Page`, which is not there when the file runs. In
    /// order.
    own: []const u32 = &.{},

    /// Whether the word at `start` is the file's own name.
    pub fn is_own(record: *const CodeRecord, start: usize) bool {
        // Most files have none, and few have many.
        for (record.own) |at| if (at == start) return true;
        return false;
    }
};

/// The words the text readers take for the SDK's or the machine's
/// wherever they stand in code (`worker_uses_check`,
/// `operation_uses_check`, `nondeterminism_check`).
const names_watched = [_][]const u8{
    "worker",     "action",      "fetch",        "Date",           "performance", "Math", "crypto",
    "setTimeout", "setInterval", "setImmediate", "queueMicrotask",
};

/// The code of the file `path`, whose bytes are `content`: `content`
/// itself for a language with no regular expressions (Zig).
pub fn code_read(
    allocator: std.mem.Allocator,
    path: []const u8,
    content: []const u8,
) error{OutOfMemory}!CodeRecord {
    const language = client_closure.grammar_of(path) orelse
        return .{ .path = path, .code = content };
    const tree = ts.parse(switch (language) {
        .typescript => ts.typescript(),
        .javascript => ts.javascript(),
        // `grammar_of` names none for a Zig file, nor for a Rust one.
        .zig, .rust => unreachable,
    }, content) orelse return error.OutOfMemory;
    defer tree.deinit();

    const code = try allocator.dupe(u8, content);
    var names: Names = .{ .content = content, .code = code, .allocator = allocator };
    defer names.around.deinit(allocator);

    var cursor = ts.Cursor.init(tree.root());
    defer cursor.deinit();

    // Every node once, as `annotation_call_shape.zig` walks a tree.
    walk: while (true) {
        const node = cursor.current();
        if (std.mem.eql(u8, node.kind(), "regex")) regex_blank(code, node);
        if (std.mem.eql(u8, node.kind(), "call_expression")) call_join(content, code, node);
        try names.node_read(node);
        if (cursor.child_first()) {
            try names.around.append(allocator, node);
            continue;
        }
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) break :walk;
            _ = names.around.pop().?;
        }
    }
    assert(code.len == content.len);
    assert(std.mem.count(u8, code, "\n") == std.mem.count(u8, content, "\n"));
    return .{ .path = path, .code = code, .own = try names.own.toOwnedSlice(allocator) };
}

/// Which words of `names_watched` are the file's own, and not the SDK's
/// or the machine's: declared around the word by a parameter, a `const`
/// or `let`, a function, a loop or a `catch`, or at the top of the file;
/// or a method's own name, `{ fetch(a) { ... } }`. An import declares
/// nothing here: what another module gives under such a name may be the
/// thing itself. Nor does a `var`, which the walk of scopes does not
/// follow.
///
/// A call of one, `worker.label(` or `fetch(`, is no call of ours to any
/// text reader: in the code its first letter is `_`. The word itself
/// stays elsewhere, where a reader may follow it to its declaration
/// (`return { action }`), and is in `CodeRecord.own`.
const Names = struct {
    content: []const u8,
    code: []u8,
    allocator: std.mem.Allocator,
    /// What the walk is inside of, the file first.
    around: std.ArrayListUnmanaged(ts.Node) = .{},
    own: std.ArrayListUnmanaged(u32) = .{},
    /// Whether the file's top declares each watched word, once asked.
    top: [names_watched.len]?bool = .{null} ** names_watched.len,

    fn node_read(names: *Names, node: ts.Node) error{OutOfMemory}!void {
        const kind = node.kind();
        if (std.mem.eql(u8, kind, "string")) {
            if (names.type_import(node)) try names.own.append(names.allocator, node.start());
            return;
        }
        const private = std.mem.eql(u8, kind, "private_property_identifier");
        const method = private or std.mem.eql(u8, kind, "property_identifier");
        // `#fetch`, whose word is past its mark.
        const start = node.start() + @intFromBool(private);
        const text = if (method)
            names.content[start..node.end()]
        else
            database_use.word_of(names.content, node) orelse return;
        const watched = for (names_watched, 0..) |name, index| {
            if (std.mem.eql(u8, name, text)) break index;
        } else return;
        const around = names.around.items;
        const parent = around[around.len - 1];
        if (method) {
            if (!private and !std.mem.eql(u8, parent.kind(), "method_definition")) return;
        } else if (!names.declared(watched)) return;

        try names.own.append(names.allocator, start);
        if (method or names.called(node, parent)) names.code[start] = '_';
    }

    /// Whether the string at `node` is the module of an `import(...)` that
    /// is a type, or whose member is.
    fn type_import(names: *const Names, node: ts.Node) bool {
        const around = names.around.items;
        if (around.len < 3) return false;
        const call = around[around.len - 2];
        if (!std.mem.eql(u8, call.kind(), "call_expression")) return false;
        const function = call.child_by_field("function") orelse return false;
        if (!std.mem.eql(u8, function.kind(), "import")) return false;
        assert(node.start() > call.start());
        var index = around.len - 3;
        while (index > 0 and std.mem.eql(u8, around[index].kind(), "member_expression")) index -= 1;
        const holder = around[index];
        // `a as import("kissly").Page`, the type and not the value.
        if (std.mem.eql(u8, holder.kind(), "as_expression") or
            std.mem.eql(u8, holder.kind(), "satisfies_expression"))
        {
            return call.start() != holder.start();
        }
        return for ([_][]const u8{
            "type_annotation",     "type_alias_declaration", "type_arguments",
            "union_type",          "intersection_type",      "array_type",
            "tuple_type",          "parenthesized_type",     "type_query",
            "readonly_type",       "lookup_type",            "index_type_query",
            "constraint",          "default_type",           "conditional_type",
            "extends_type_clause",
        }) |kind| {
            if (std.mem.eql(u8, holder.kind(), kind)) break true;
        } else false;
    }

    /// Whether a scope around the walk declares the watched word.
    fn declared(names: *Names, watched: usize) bool {
        const name = names_watched[watched];
        const around = names.around.items;
        var phase = annotated(names.content, around[1]);
        for (around[1..]) |scope| {
            // What a phase takes is the framework's to give, and it gives
            // none of these: `handle(ctx, db, worker)` is the SDK's word
            // misplaced.
            if (phase and database_use.function_like(scope)) {
                phase = false;
                continue;
            }
            if (database_use.scope_declares(names.content, scope, name)) return true;
        }
        return names.top[watched] orelse {
            names.top[watched] = top_declares(names.content, around[0], name);
            return names.top[watched].?;
        };
    }

    /// Whether the word at `node` is called, or a member of it is.
    fn called(names: *const Names, node: ts.Node, parent: ts.Node) bool {
        const around = names.around.items;
        if (std.mem.eql(u8, parent.kind(), "call_expression")) {
            return parent.child_by_field("function").?.start() == node.start();
        }
        if (!std.mem.eql(u8, parent.kind(), "member_expression") or around.len < 2) return false;
        const outer = around[around.len - 2];
        if (!std.mem.eql(u8, outer.kind(), "call_expression")) return false;
        return outer.child_by_field("function").?.start() == node.start();
    }
};

/// Whether the statement at the file's top is under an annotation, with
/// nothing but comments between them.
fn annotated(content: []const u8, statement: ts.Node) bool {
    var lines = std.mem.splitBackwardsScalar(u8, content[0..statement.start()], '\n');
    while (lines.next()) |line| {
        const text = std.mem.trim(u8, line, &std.ascii.whitespace);
        if (scanner.parse_annotation(text, "//") != null) return true;
        if (text.len > 0 and text[0] != '/' and text[0] != '*') return false;
    }
    return false;
}

/// Whether the file's top declares `name` itself, exported or not.
pub fn top_declares(content: []const u8, program: ts.Node, name: []const u8) bool {
    var cursor = ts.Cursor.init(program);
    defer cursor.deinit();

    var more = cursor.child_first();
    while (more) : (more = cursor.sibling_next()) {
        const statement = cursor.current();
        const child = if (std.mem.eql(u8, statement.kind(), "export_statement"))
            statement.child_by_field("declaration") orelse continue
        else
            statement;
        const declaration = if (std.mem.eql(u8, child.kind(), "lexical_declaration"))
            child
        else if (std.mem.eql(u8, child.kind(), "function_declaration") or
            std.mem.eql(u8, child.kind(), "class_declaration"))
            child.child_by_field("name") orelse continue
        else
            continue;
        if (database_use.binds(content, declaration, name)) return true;
    }
    return false;
}

/// A call of `db` as the text readers look for one, `db.query(`: with its
/// type arguments, `db.query<Item>(`, its `(` is put after its name, and
/// they are blanked; with its method on a line of its own, as a formatter
/// breaks a chain, its `db.` is put before the name, where it is indented
/// enough. Its method's name and its arguments stay where they are. One
/// that is neither stays as it is, and is refused (`db_call_not_read`).
fn call_join(content: []const u8, code: []u8, call: ts.Node) void {
    const function = call.child_by_field("function") orelse return;
    const arguments = call.child_by_field("arguments") orelse return;
    if (!std.mem.eql(u8, function.kind(), "member_expression")) return;
    if (!std.mem.eql(u8, arguments.kind(), "arguments")) return;
    const object = function.child_by_field("object") orelse return;
    const method = function.child_by_field("property") orelse return;
    if (!std.mem.eql(u8, content[object.start()..object.end()], "db")) return;
    for ([_][]const u8{ "query", "queryAll", "execute" }) |name| {
        if (std.mem.eql(u8, content[method.start()..method.end()], name)) break;
    } else return;

    if (call.child_by_field("type_arguments")) |types| {
        const before = content[method.end()..types.start()];
        const after = content[types.end()..arguments.start()];
        if (std.mem.trim(u8, before, &std.ascii.whitespace).len > 0) return;
        if (std.mem.trim(u8, after, &std.ascii.whitespace).len > 0) return;
        blank(code[method.end() .. arguments.start() + 1]);
        code[method.end()] = '(';
    }
    const object_text = "db.";
    const between = content[object.end()..method.start()];
    const joined = between.len == 1;
    // A `?.`, or a comment, is no such break.
    if (joined or !std.mem.eql(u8, std.mem.trim(u8, between, &std.ascii.whitespace), ".")) return;
    const start = method.start() - object_text.len;
    if (std.mem.indexOfScalar(u8, content[start..method.start()], '\n') != null) return;
    blank(code[object.start()..method.start()]);
    stdx.copy_disjoint(.exact, u8, code[start..method.start()], object_text);
}

/// Spaces, but for the line breaks.
fn blank(code: []u8) void {
    for (code) |*char| if (char.* != '\n') {
        char.* = ' ';
    };
}

/// What `/.../` holds, made spaces. Its slashes and flags stay: it is
/// still a thing of code, an argument where it was one.
fn regex_blank(code: []u8, regex: ts.Node) void {
    // Missing only in a file that does not parse.
    const pattern = regex.child_by_field("pattern") orelse return;
    if (pattern.start() == pattern.end()) return;
    assert(regex.start() < pattern.start());
    assert(code[pattern.start() - 1] == '/');
    @memset(code[pattern.start()..pattern.end()], ' ');

    // `/a// 2` divides, and a comment may follow at once, `/a//* b */`.
    // With the closing slash before it, either would read as a comment
    // to the end of the line, so there that slash is blanked too.
    const close = pattern.end();
    if (close + 1 < code.len and code[close] == '/' and code[close + 1] == '/') {
        code[close] = ' ';
    }
}
