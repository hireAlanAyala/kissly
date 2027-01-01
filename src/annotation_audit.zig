//! What the build tells the list an auditor reads (`audit_facts.zig`),
//! from the code alone: the statuses each action can answer, every
//! `assert`, what the schema holds, the columns whose `CHECK` lists their
//! values, and the actions that write and that read each column. Made for a
//! project the build accepts, so nothing here refuses: what it cannot read
//! it says (`Facts.unread`).
//!
//! Who writes a column is SQLite's word: each statement of a handle is
//! prepared on the tables `schema.sql` makes, and SQLite asks its
//! authorizer for every table and column the statement writes, those of a
//! trigger and of a foreign key's `CASCADE` too. All of a handle's SQL is
//! written out (`sql_not_literal`), so no writer is missed. A row made
//! writes each of its columns: those the INSERT does not name get their
//! defaults.
//!
//! Who reads a column is SQLite's word in the same way, of the statements a
//! prefetch and a worker run too. A statement is prepared twice, without
//! foreign keys and with them: what is read only the second time a foreign
//! key reads. What the code then does with a value is not known here.
//!
//! How each query finds its rows is `annotation_plans.zig`'s.

const std = @import("std");
const assert = std.debug.assert;

const annotation_call_shape = @import("annotation_call_shape.zig");
const annotation_code = @import("annotation_code.zig");
const annotation_migrations = @import("annotation_migrations.zig");
const annotation_plans = @import("annotation_plans.zig");
const audit_facts = @import("audit_facts.zig");
const annotation_zig_phases = @import("annotation_zig_phases.zig");
const client_closure = @import("client_closure.zig");
const diagnostic = @import("build_diagnostic.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const migrations = @import("dte/migrations.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");
const sqlite = @import("dte/sqlite.zig");
const ts = @import("tree_sitter.zig");
const c = sqlite.c;

const Annotation = scanner.Annotation;
const Database = annotation_migrations.Database;
const Facts = audit_facts.Facts;
const FileRecord = scanner.FileRecord;
const Token = annotation_migrations.Token;

/// The SDK's `assert`, as a file imports it.
const assert_name = "assert";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

const Lists = struct {
    arena: std.mem.Allocator,
    statuses: std.ArrayListUnmanaged(audit_facts.Status) = .empty,
    workers: std.ArrayListUnmanaged(audit_facts.Worker) = .empty,
    asserts: std.ArrayListUnmanaged(audit_facts.Assert) = .empty,
    constraints: std.ArrayListUnmanaged(audit_facts.Constraint) = .empty,
    columns: std.ArrayListUnmanaged(audit_facts.Column) = .empty,
    writes: std.ArrayListUnmanaged(audit_facts.Write) = .empty,
    deletes: std.ArrayListUnmanaged(audit_facts.Delete) = .empty,
    reads: std.ArrayListUnmanaged(audit_facts.Read) = .empty,
    queries: []const audit_facts.Query = &.{},
    pack_deletes: std.ArrayListUnmanaged(audit_facts.PackDelete) = .empty,
    unread: std.ArrayListUnmanaged(audit_facts.Unread) = .empty,

    fn unread_add(lists: *Lists, place: []const u8, why: []const u8) !void {
        for (lists.unread.items) |*said| {
            if (eql(said.place, place) and eql(said.why, why)) return;
        }
        try lists.unread.append(lists.arena, .{ .place = place, .why = why });
    }
};

/// `codes` are the handler files' code, `files` those files and what
/// they import. The strings of what is returned are `arena`'s, or slices
/// of what was given.
pub fn facts_of(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    files: []const FileRecord,
    statuses: []const scanner.OperationStatuses,
    schema: ?[]const u8,
    pack_deletes: []const annotation_call_shape.Uses.Delete,
) !Facts {
    var lists: Lists = .{ .arena = arena };
    for (annotations) |*ann| {
        switch (ann.phase) {
            .execute => {
                const found = for (statuses) |*operation| {
                    if (eql(operation.operation, ann.operation)) break operation.statuses;
                } else unreachable; // The build read every handle's.
                const kept = try statuses_kept(arena, ann, codes);
                for (found) |status| try lists.statuses.append(arena, .{
                    .action = ann.operation,
                    .status = status,
                    .file = try path_plain(arena, ann.file),
                    .keeps = for (kept) |name| {
                        if (eql(name, status)) break true;
                    } else false,
                });
            },
            .worker => try lists.workers.append(arena, .{
                .name = ann.operation,
                .file = try path_plain(arena, ann.file),
            }),
            .translate, .prefetch, .render, .cron => {},
        }
    }
    for (files, 0..) |*file, index| try asserts_read(&lists, annotations, file, index);
    for (files) |*file| try asserts_zig_say(&lists, file);
    for (pack_deletes) |found| try pack_delete_add(&lists, files, found);
    if (schema) |sql| try tables_read(&lists, annotations, codes, files, sql);
    return .{
        .statuses = lists.statuses.items,
        .workers = lists.workers.items,
        .asserts = lists.asserts.items,
        .constraints = lists.constraints.items,
        .columns = lists.columns.items,
        .writes = lists.writes.items,
        .deletes = lists.deletes.items,
        .reads = lists.reads.items,
        .queries = lists.queries,
        .pack_deletes = lists.pack_deletes.items,
        .unread = lists.unread.items,
    };
}

/// An action that deletes packed files, once. Which actions do so through a
/// helper the code does not say here: a test that reaches one does.
fn pack_delete_add(
    lists: *Lists,
    files: []const FileRecord,
    found: annotation_call_shape.Uses.Delete,
) !void {
    const file = try path_plain(lists.arena, files[found.file_index].path);
    const action = found.operation orelse return lists.unread_add(
        file,
        "deletes a packed file in a helper: an action that does so by it is listed once a test " ++
            "reaches that",
    );
    for (lists.pack_deletes.items) |*known| if (eql(known.action, action)) return;
    try lists.pack_deletes.append(lists.arena, .{ .action = action, .file = file });
}

/// The statuses of a sidecar's handle that every return of them keeps the
/// writes of (`keep: true`). The build has read each return as a literal
/// status already (`annotation_handle_checks.zig`).
fn statuses_kept(
    arena: std.mem.Allocator,
    handle: *const Annotation,
    codes: []const scanner.CodeRecord,
) ![]const []const u8 {
    assert(handle.phase == .execute);
    const adapter = scanner.find_adapter(handle.file) orelse return &.{};
    if (adapter.runtime != .sidecar) return &.{};
    const function = switch (handle.binding) {
        .function => |function| function,
        // An annotation with no function answers `ok`.
        else => return &.{},
    };
    assert(eql(codes[handle.file_index].path, handle.file));
    // Read as text: the file's code (`annotation_code.zig`).
    const content = codes[handle.file_index].code;
    var code = try handle_checks.handle_read(arena, content, function, adapter.comment_prefix);
    defer code.deinit();

    var kept: std.ArrayListUnmanaged([]const u8) = .empty;
    var lost: std.ArrayListUnmanaged([]const u8) = .empty;
    for (code.returns.items) |returned| {
        var branches = handle_checks.BranchIterator.init(content, returned);
        while (branches.next()) |branch| {
            if (branch != .status) continue;
            const list = if (branch.status.keep != null) &kept else &lost;
            try list.append(arena, branch.status.name.text(content));
        }
    }
    var whole: std.ArrayListUnmanaged([]const u8) = .empty;
    for (kept.items) |name| {
        const elsewhere = for (lost.items) |other| {
            if (eql(other, name)) break true;
        } else false;
        if (!elsewhere) try whole.append(arena, name);
    }
    return whole.items;
}

/// `./src/buy.ts` is `src/buy.ts`, as a stack's frame has it.
fn path_plain(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fs.path.resolve(arena, &.{path});
}

/// `text` on one line: each run of white space is a space.
fn one_line(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var line: std.ArrayListUnmanaged(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (words.next()) |word| {
        if (line.items.len > 0) try line.append(arena, ' ');
        try line.appendSlice(arena, word);
    }
    return line.items;
}

// =====================================================================
// The asserts
// =====================================================================

fn asserts_read(
    lists: *Lists,
    annotations: []const Annotation,
    file: *const FileRecord,
    file_index: usize,
) !void {
    const language = client_closure.grammar_of(file.path) orelse return;
    const tree = ts.parse(switch (language) {
        .typescript => ts.typescript(),
        .javascript => ts.javascript(),
        // `grammar_of` names none for a Zig file, nor for a Rust one.
        .zig, .rust => unreachable,
    }, file.content) orelse return error.OutOfMemory;
    defer tree.deinit();

    // The build refuses a handler file that does not parse.
    if (tree.root().has_error()) return;
    const imported = assert_imported(tree.root(), file.content) orelse return;
    const file_path = try path_plain(lists.arena, file.path);
    const asserts_before = lists.asserts.items.len;

    var cursor = ts.Cursor.init(tree.root());
    defer cursor.deinit();

    // Where the last call of it names it: that name is visited next.
    var called: u32 = 0;
    walk: while (true) {
        const node = cursor.current();
        if (eql(node.kind(), "call_expression")) {
            const function = node.child_by_field("function").?;
            if (eql(function.kind(), "identifier") and
                eql(file.content[function.start()..function.end()], imported))
            {
                called = function.start();
                const found = lists.asserts.items[asserts_before..];
                const added = try assert_of(lists.arena, file, file_path, node, found);
                try lists.asserts.append(lists.arena, added);
                const last = &lists.asserts.items[lists.asserts.items.len - 1];
                last.in_worker = worker_holds(annotations, file_index, node);
            }
        } else if (eql(node.kind(), "identifier") and node.start() != called and
            eql(file.content[node.start()..node.end()], imported))
        {
            try lists.unread_add(file_path, "hands `assert` on: those made there are not listed");
        }
        const import = eql(node.kind(), "import_statement");
        if (!import and cursor.child_first()) continue;
        while (!cursor.sibling_next()) {
            if (!cursor.parent()) break :walk;
        }
    }
}

/// A Zig file's asserts are the language's own, which nobody is told of when
/// they run: the list does not have them, and says so.
fn asserts_zig_say(lists: *Lists, file: *const FileRecord) !void {
    if (!std.mem.endsWith(u8, file.path, ".zig")) return;
    if (std.mem.indexOf(u8, file.content, "assert(") == null) return;
    try lists.unread_add(
        try path_plain(lists.arena, file.path),
        "is Zig: its asserts are not listed, nor whether a test ran them",
    );
}

/// The name the file gives the SDK's `assert`; null when it does not
/// import it. The SDK's module is imported by names only
/// (`sdk_imports_check`), at the file's top.
fn assert_imported(root: ts.Node, content: []const u8) ?[]const u8 {
    for (0..root.named_count()) |index| {
        const statement = root.named_child(@intCast(index));
        if (!eql(statement.kind(), "import_statement")) continue;
        const source = statement.child_by_field("source") orelse continue;
        const quoted = content[source.start()..source.end()];
        if (!eql(quoted[1 .. quoted.len - 1], scanner.ts_adapter.sdk_specifier)) continue;
        var cursor = ts.Cursor.init(statement);
        defer cursor.deinit();

        walk: while (true) {
            const node = cursor.current();
            if (eql(node.kind(), "import_specifier")) {
                const name = node.child_by_field("name").?;
                if (eql(content[name.start()..name.end()], assert_name)) {
                    const local = node.child_by_field("alias") orelse name;
                    return content[local.start()..local.end()];
                }
            }
            if (cursor.child_first()) continue;
            while (!cursor.sibling_next()) {
                if (!cursor.parent()) break :walk;
            }
        }
    }
    return null;
}

fn assert_of(
    arena: std.mem.Allocator,
    file: *const FileRecord,
    file_path: []const u8,
    call: ts.Node,
    before: []const audit_facts.Assert,
) !audit_facts.Assert {
    const arguments = call.child_by_field("arguments").?;
    assert(arguments.end() - arguments.start() >= 2);
    const inside = file.content[arguments.start() + 1 .. arguments.end() - 1];
    const condition = try one_line(arena, inside);
    var number: u32 = 1;
    for (before) |*other| {
        if (eql(other.condition, condition)) number += 1;
    }
    const place = diagnostic.location(file.content, call.start());
    return .{
        .file = file_path,
        .condition = condition,
        .number = number,
        .line = place.line,
        .column = place.column,
        .in_worker = false,
    };
}

fn worker_holds(annotations: []const Annotation, file_index: usize, node: ts.Node) bool {
    for (annotations) |*ann| {
        if (ann.phase != .worker or ann.file_index != file_index) continue;
        const declaration = ann.binding.function.declaration;
        if (node.start() >= declaration.start and node.end() <= declaration.end) return true;
    }
    return false;
}

// =====================================================================
// The schema
// =====================================================================

fn tables_read(
    lists: *Lists,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    files: []const FileRecord,
    schema: []const u8,
) !void {
    const arena = lists.arena;
    const database = try Database.open(.early);
    defer database.close();

    // The build made these tables already.
    if (database.script_run(schema) != null) return error.AuditSchemaRefused;
    // As the server has them: a CASCADE is a write.
    migrations.foreign_keys_set(database.db, true);
    const tables = try annotation_migrations.query(arena, database, "SELECT l.name, m.sql " ++
        "FROM pragma_table_list AS l JOIN sqlite_schema AS m ON m.name = l.name " ++
        "WHERE l.schema = 'main' AND l.type = 'table' AND m.type = 'table' " ++
        "AND l.name NOT LIKE 'sqlite!_%' ESCAPE '!' ORDER BY m.rowid", &.{});
    for (tables) |table| {
        const constraints_before = lists.constraints.items.len;
        var listed: std.ArrayListUnmanaged(Listed) = .empty;
        try constraints_read(lists, table[0], table[1], &listed);
        const indexes = try annotation_migrations.query(arena, database, "SELECT m.sql FROM " ++
            "pragma_index_list(?1) AS l JOIN sqlite_schema AS m ON m.name = l.name " ++
            "WHERE l.\"unique\" AND l.origin = 'c' ORDER BY m.rowid", &.{table[0]});
        for (indexes) |index| try lists.constraints.append(arena, .{
            .table = table[0],
            .text = try index_text(arena, index[0]),
        });
        assert(lists.constraints.items.len >= constraints_before);
        const columns = try annotation_migrations.query(
            arena,
            database,
            "SELECT name FROM pragma_table_info(?1) ORDER BY cid",
            &.{table[0]},
        );
        for (columns) |column| try lists.columns.append(arena, .{
            .table = table[0],
            .name = column[0],
            .values = for (listed.items) |*found| {
                if (std.ascii.eqlIgnoreCase(found.column, column[0])) break found.values;
            } else null,
        });
    }
    try statements_read(lists, annotations, codes, database);
    lists.queries = try annotation_plans.read(arena, annotations, codes, files, database);
}

/// A column and the values its `CHECK` lists.
const Listed = struct { column: []const u8, values: []const []const u8 };

/// What a `CREATE TABLE` that SQLite took holds: each `CHECK`, `UNIQUE`,
/// `PRIMARY KEY` and `REFERENCES`, as it is written. Not its `NOT NULL`s:
/// they are most columns', and a list of them hides the rest.
fn constraints_read(
    lists: *Lists,
    table: []const u8,
    sql: []const u8,
    listed: *std.ArrayListUnmanaged(Listed),
) !void {
    const arena = lists.arena;
    const tokens = try annotation_migrations.tokens_of(arena, sql);
    const open = for (tokens, 0..) |token, index| {
        if (symbol_is(token, sql, '(')) break index;
    } else return; // `CREATE TABLE ... AS SELECT` has no constraint.
    var items = ItemIterator{ .tokens = tokens, .sql = sql, .index = open + 1 };
    while (items.next()) |item| {
        const own = item[0].kind == .word and constraint_begins(item[0], sql) != null;
        const column: ?[]const u8 = if (own) null else item[0].named(sql);
        var index: usize = if (own) 0 else 1;
        var name: ?[]const u8 = null;
        while (index < item.len) {
            const word = constraint_begins(item[index], sql) orelse {
                index = group_end(item, sql, index);
                continue;
            };
            if (word == .constraint) {
                name = item[index + 1].named(sql);
                index += 2;
                continue;
            }
            const end = constraint_end(item, sql, index, word);
            const text = try tokens_text(arena, sql, item[index..end]);
            if (word == .check) {
                if (try values_listed(arena, sql, item[index + 2 .. end - 1])) |found| {
                    try listed.append(arena, found);
                }
            }
            // A column's own `UNIQUE` does not say whose it is.
            const whose = if (word == .check) null else column;
            try lists.constraints.append(arena, .{
                .table = table,
                .text = try std.mem.concat(arena, u8, &.{
                    name orelse "",  if (name == null) "" else " ",
                    whose orelse "", if (whose == null) "" else " ",
                    text,
                }),
            });
            name = null;
            index = end;
        }
    }
}

/// The columns and constraints between a table's brackets, each its
/// tokens.
const ItemIterator = struct {
    tokens: []const Token,
    sql: []const u8,
    index: usize,

    fn next(items: *ItemIterator) ?[]const Token {
        const start = items.index;
        while (items.index < items.tokens.len) {
            const token = items.tokens[items.index];
            const ends = symbol_is(token, items.sql, ')');
            if (ends or symbol_is(token, items.sql, ',')) {
                const item = items.tokens[start..items.index];
                items.index = if (ends) items.tokens.len else items.index + 1;
                assert(item.len > 0);
                return item;
            }
            items.index = group_end(items.tokens, items.sql, items.index);
        }
        return null;
    }
};

fn symbol_is(token: Token, sql: []const u8, symbol: u8) bool {
    return token.kind == .symbol and token.slice(sql)[0] == symbol;
}

/// Past the token at `index`, or past the bracket that closes it.
fn group_end(tokens: []const Token, sql: []const u8, index: usize) usize {
    var depth: u32 = 0;
    for (tokens[index..], index..) |token, at| {
        if (symbol_is(token, sql, '(')) depth += 1;
        if (symbol_is(token, sql, ')')) depth -|= 1;
        if (depth == 0) return at + 1;
    }
    return tokens.len;
}

const ConstraintWord = enum { constraint, check, unique, primary, foreign, references };

fn constraint_begins(token: Token, sql: []const u8) ?ConstraintWord {
    if (token.kind != .word) return null;
    for (std.enums.values(ConstraintWord)) |word| {
        if (token.is(sql, @tagName(word))) return word;
    }
    return null;
}

/// Past the last token of the constraint that begins at `start`.
fn constraint_end(
    item: []const Token,
    sql: []const u8,
    start: usize,
    word: ConstraintWord,
) usize {
    // `CHECK (...)`, `UNIQUE [(...)]`, `PRIMARY KEY [(...)]`; a FOREIGN KEY
    // is a table's, and runs to the item's end.
    var end = switch (word) {
        .constraint => unreachable,
        .check, .unique => start + 1,
        .primary => start + 2,
        .foreign => return item.len,
        .references => return references_end(item, sql, start),
    };
    if (end < item.len and symbol_is(item[end], sql, '(')) end = group_end(item, sql, end);
    return end;
}

/// `REFERENCES users (id) ON DELETE SET NULL`: to the next thing that is
/// said of the column.
fn references_end(item: []const Token, sql: []const u8, start: usize) usize {
    const others = [_][]const u8{ "NOT", "NULL", "DEFAULT", "COLLATE", "GENERATED", "AS" };
    var index = start + 1;
    while (index < item.len) : (index = group_end(item, sql, index)) {
        if (constraint_begins(item[index], sql) != null) return index;
        // `ON DELETE SET NULL`, and `SET DEFAULT`.
        if (item[index - 1].is(sql, "SET")) continue;
        for (others) |other| {
            if (item[index].kind == .word and item[index].is(sql, other)) return index;
        }
    }
    return item.len;
}

/// The tokens as they are written, on one line and without comments.
pub fn tokens_text(
    arena: std.mem.Allocator,
    sql: []const u8,
    tokens: []const Token,
) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    for (tokens, 0..) |token, index| {
        if (index > 0 and token.span.start > tokens[index - 1].span.end) {
            const opened = symbol_is(tokens[index - 1], sql, '(');
            if (!opened and !symbol_is(token, sql, ')')) try text.append(arena, ' ');
        }
        try text.appendSlice(arena, token.slice(sql));
    }
    return text.items;
}

/// `CREATE UNIQUE INDEX once ON orders (charge) WHERE charge != ''`, as
/// `once UNIQUE (charge) WHERE charge != ''`.
fn index_text(arena: std.mem.Allocator, sql: []const u8) ![]const u8 {
    const tokens = try annotation_migrations.tokens_of(arena, sql);
    const open = for (tokens, 0..) |token, index| {
        if (symbol_is(token, sql, '(')) break index;
    } else unreachable;
    // `<name> ON <table> (`.
    assert(tokens[open - 2].is(sql, "ON"));
    return std.fmt.allocPrint(arena, "{s} UNIQUE {s}", .{
        tokens[open - 3].named(sql),
        try tokens_text(arena, sql, tokens[open..]),
    });
}

/// The column and the values of `<column> IN (<literal>, ...)`, alone or
/// after `<column> IS NULL OR`; null for any other condition, which may
/// allow more, or less, than a list in it says.
fn values_listed(
    arena: std.mem.Allocator,
    sql: []const u8,
    condition_whole: []const Token,
) !?Listed {
    var condition = condition_whole;
    if (condition.len > 4 and condition[1].is(sql, "IS") and condition[2].is(sql, "NULL") and
        condition[3].is(sql, "OR") and condition[4].is(sql, condition[0].named(sql)))
    {
        condition = condition[4..];
    }
    if (condition.len < 5) return null;
    const column = condition[0].named(sql);
    if (column.len == 0 or !condition[1].is(sql, "IN")) return null;
    if (!symbol_is(condition[2], sql, '(')) return null;
    if (group_end(condition, sql, 2) != condition.len) return null;

    var values: std.ArrayListUnmanaged([]const u8) = .empty;
    for (condition[3 .. condition.len - 1], 0..) |token, index| {
        if (index % 2 == 1) {
            if (!symbol_is(token, sql, ',')) return null;
            continue;
        }
        const written = token.slice(sql);
        switch (token.kind) {
            .text => try values.append(
                arena,
                try std.mem.replaceOwned(u8, arena, written[1 .. written.len - 1], "''", "'"),
            ),
            .word => {
                for (written) |byte| if (!std.ascii.isDigit(byte)) return null;
                try values.append(arena, written);
            },
            .name, .symbol => return null,
        }
    }
    return .{ .column = column, .values = values.items };
}

// =====================================================================
// Who writes, and who reads
// =====================================================================

/// What the schema makes that has SQL of its own, which a statement sets off.
const Other = struct { name: []const u8, kind: enum { view, trigger } };

fn others_read(arena: std.mem.Allocator, database: Database) ![]const Other {
    const rows = try annotation_migrations.query(arena, database, "SELECT name, type FROM " ++
        "sqlite_schema WHERE type IN ('view', 'trigger') ORDER BY rowid", &.{});
    const others = try arena.alloc(Other, rows.len);
    for (rows, others) |row, *other| other.* = .{
        .name = row[0],
        .kind = std.meta.stringToEnum(@FieldType(Other, "kind"), row[1]).?,
    };
    return others;
}

/// What SQLite says a statement writes and reads, while it prepares it.
const Recorder = struct {
    lists: *Lists,
    others: []const Other,
    action: []const u8,
    file: []const u8,
    /// Which of a statement's two preparations it is (`statement_record`).
    foreign_keys: bool = false,
    /// What the statement reads without foreign keys: places in `Lists.reads`.
    reads_own: std.ArrayListUnmanaged(usize) = .empty,
    failed: ?anyerror = null,

    fn authorize(
        context: ?*anyopaque,
        code: c_int,
        first: [*c]const u8,
        second: [*c]const u8,
        _: [*c]const u8,
        inside: [*c]const u8,
    ) callconv(.c) c_int {
        const recorder: *Recorder = @ptrCast(@alignCast(context.?));
        const recorded = if (code == c.SQLITE_READ)
            recorder.record_read(
                std.mem.span(first),
                std.mem.span(second),
                if (inside == null) null else std.mem.span(inside),
            )
        else
            recorder.record(code, first, second);
        recorded catch |err| {
            recorder.failed = err;
        };
        return c.SQLITE_OK;
    }

    fn record(recorder: *Recorder, code: c_int, first: [*c]const u8, second: [*c]const u8) !void {
        switch (code) {
            c.SQLITE_INSERT, c.SQLITE_UPDATE, c.SQLITE_DELETE => {},
            else => return,
        }
        // The preparation with foreign keys has every write, a CASCADE's too.
        if (!recorder.foreign_keys) return;
        const table = std.mem.span(first);
        const lists = recorder.lists;
        var known = false;
        for (lists.columns.items, 0..) |*column, index| {
            if (!std.ascii.eqlIgnoreCase(column.table, table)) continue;
            known = true;
            if (code == c.SQLITE_DELETE) return recorder.delete_add(column.table);
            if (code == c.SQLITE_UPDATE and
                !std.ascii.eqlIgnoreCase(column.name, std.mem.span(second))) continue;
            try recorder.write_add(@intCast(index), code == c.SQLITE_INSERT);
        }
        if (known) return;
        // A view, whose trigger's writes are asked about by themselves, or
        // a table a module of SQLite's keeps.
        try lists.unread_add(
            try lists.arena.dupe(u8, table),
            "is written, and is no plain table: who writes it is not listed",
        );
    }

    fn record_read(
        recorder: *Recorder,
        table: []const u8,
        column_said: []const u8,
        inside: ?[]const u8,
    ) !void {
        const lists = recorder.lists;
        const named = for (lists.columns.items) |*column| {
            if (std.ascii.eqlIgnoreCase(column.table, table)) break column.table;
        } else return; // A view, whose SQL's reads are said by themselves; or `json_each`.
        // None for a table whose rows are found or counted.
        const column: ?[]const u8 = if (column_said.len == 0)
            null
        else for (lists.columns.items) |*known| {
            if (eql(known.table, named) and
                std.ascii.eqlIgnoreCase(known.name, column_said)) break known.name;
        } else try std.ascii.allocLowerString(lists.arena, column_said); // `rowid`

        const known = recorder.read_find(named, column);
        if (recorder.foreign_keys) {
            if (known) |index| {
                const own = std.mem.indexOfScalar(usize, recorder.reads_own.items, index);
                if (own != null) return;
            }
            _ = try recorder.read_add(known, named, column, "a foreign key");
            return;
        }
        const through = try read_through(recorder.others, lists.arena, inside);
        const index = try recorder.read_add(known, named, column, through);
        try recorder.reads_own.append(lists.arena, index);
    }

    /// The place of what this action reads there already.
    fn read_find(recorder: *const Recorder, table: []const u8, column: ?[]const u8) ?usize {
        for (recorder.lists.reads.items, 0..) |*other, index| {
            if (!eql(other.action, recorder.action) or !eql(other.table, table)) continue;
            const same = if (other.column) |name|
                column != null and eql(name, column.?)
            else
                column == null;
            if (same) return index;
        }
        return null;
    }

    /// `through` is null for what the SQL itself reads, which is read so
    /// whatever else reads it too.
    fn read_add(
        recorder: *Recorder,
        known: ?usize,
        table: []const u8,
        column: ?[]const u8,
        through: ?[]const u8,
    ) !usize {
        const arena = recorder.lists.arena;
        const reads = &recorder.lists.reads;
        const index = known orelse {
            try reads.append(arena, .{
                .table = table,
                .column = column,
                .action = recorder.action,
                .file = recorder.file,
                .through = if (through) |name| try arena.dupe([]const u8, &.{name}) else &.{},
            });
            return reads.items.len - 1;
        };
        const found = &reads.items[index];
        if (found.through.len == 0) return index;
        const name = through orelse {
            found.through = &.{};
            return index;
        };
        for (found.through) |other| if (eql(other, name)) return index;
        found.through = try std.mem.concat(arena, []const u8, &.{ found.through, &.{name} });
        return index;
    }

    fn write_add(recorder: *Recorder, column: u32, makes: bool) !void {
        const writes = &recorder.lists.writes;
        const found = for (writes.items) |*other| {
            if (other.column == column and eql(other.action, recorder.action)) break other;
        } else added: {
            try writes.append(recorder.lists.arena, .{
                .column = column,
                .action = recorder.action,
                .file = recorder.file,
                .makes = false,
                .changes = false,
            });
            break :added &writes.items[writes.items.len - 1];
        };
        if (makes) found.makes = true else found.changes = true;
    }

    fn delete_add(recorder: *Recorder, table: []const u8) !void {
        const deletes = &recorder.lists.deletes;
        for (deletes.items) |*other| {
            if (eql(other.table, table) and eql(other.action, recorder.action)) return;
        }
        try deletes.append(recorder.lists.arena, .{
            .table = table,
            .action = recorder.action,
            .file = recorder.file,
        });
    }
};

/// `inside` is the view or the trigger whose SQL reads it, or a name the
/// statement itself gives a part of it (`WITH recent AS ...`); null for the
/// rest of the statement.
fn read_through(others: []const Other, arena: std.mem.Allocator, inside: ?[]const u8) !?[]const u8 {
    const name = inside orelse return null;
    for (others) |*other| {
        if (!std.ascii.eqlIgnoreCase(other.name, name)) continue;
        return try std.fmt.allocPrint(arena, "{s} {s}", .{ @tagName(other.kind), other.name });
    }
    return null;
}

fn statements_read(
    lists: *Lists,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    database: Database,
) !void {
    const others = try others_read(lists.arena, database);
    for (annotations) |*ann| {
        if (ann.binding != .function) continue;
        switch (ann.phase) {
            .prefetch, .execute, .worker => {},
            .translate, .render, .cron => continue,
        }
        const adapter = scanner.find_adapter(ann.file).?;
        var recorder: Recorder = .{
            .lists = lists,
            .others = others,
            .action = ann.operation,
            .file = try path_plain(lists.arena, ann.file),
        };
        const content = codes[ann.file_index].code;
        if (adapter.runtime != .sidecar) {
            try statements_zig_read(&recorder, database, ann, content);
            continue;
        }
        const prefix = adapter.comment_prefix;
        var calls = sql_calls.CallIterator.init(content, ann.binding.function.body, prefix);
        while (calls.next()) |call| {
            var buffer: [sql_calls.text_max]u8 = undefined;
            // Refused by the build when it is no literal.
            const sql = try sql_calls.argument_sql(content, call.argument, prefix, &buffer);
            try statement_record(database, &recorder, sql.text);
        }
    }
}

/// Those of a lifecycle in Zig: of what the build does not read there, it
/// says so.
fn statements_zig_read(
    recorder: *Recorder,
    database: Database,
    ann: *const Annotation,
    content: []const u8,
) !void {
    const lists = recorder.lists;
    const more = "has SQL in a helper, or that the build does not read there: what it reads and " ++
        "writes is not listed";
    if (ann.phase == .worker) return lists.unread_add(recorder.file, more);
    const statements = try annotation_zig_phases.statements_read(lists.arena, ann, content);
    if (statements.more) try lists.unread_add(recorder.file, more);
    for (statements.found) |*statement| {
        statement_record(database, recorder, statement.sql) catch |err| switch (err) {
            // The build asks SQLite of a text written at the call alone: one in
            // a constant may be refused here first.
            error.AuditStatementRefused => try lists.unread_add(
                recorder.file,
                "has SQL that SQLite refuses on these tables: what it reads and writes is not " ++
                    "listed",
            ),
            else => return err,
        };
    }
}

/// Without foreign keys, for what the statement, and the views and triggers
/// in it, read; and with them, as the server has it.
fn statement_record(database: Database, recorder: *Recorder, sql: []const u8) !void {
    recorder.reads_own.clearRetainingCapacity();
    for ([_]bool{ false, true }) |foreign_keys| {
        migrations.foreign_keys_set(database.db, foreign_keys);
        recorder.foreign_keys = foreign_keys;
        try statement_prepare(database, recorder, sql);
    }
}

fn statement_prepare(database: Database, recorder: *Recorder, sql: []const u8) !void {
    const set = c.sqlite3_set_authorizer(database.db, Recorder.authorize, recorder);
    assert(set == c.SQLITE_OK);
    defer {
        const unset = c.sqlite3_set_authorizer(database.db, null, null);
        assert(unset == c.SQLITE_OK);
    }

    var stmt: ?*c.sqlite3_stmt = null;
    const code = c.sqlite3_prepare_v2(database.db, sql.ptr, @intCast(sql.len), &stmt, null);
    defer _ = c.sqlite3_finalize(stmt);

    if (recorder.failed) |err| return err;
    // The build prepared it on the same tables.
    if (code != c.SQLITE_OK) return error.AuditStatementRefused;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_facts(arena: std.mem.Allocator, content: []const u8, schema: []const u8) !Facts {
    const path = "./src/t.ts";
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: diagnostic.List = .{};
    const files = [_]FileRecord{.{ .path = path, .content = content }};
    const code = try annotation_code.code_read(arena, path, content);
    _ = try scanner.file_scan(arena, &diagnostics, 0, code.code, path, &annotations);
    try diagnostic.expect_errors(&files, &diagnostics, &.{});
    var statuses = std.ArrayList(scanner.OperationStatuses).init(arena);
    for (annotations.items) |*ann| if (ann.phase == .execute) try statuses.append(.{
        .operation = ann.operation,
        .statuses = &.{"ok"},
    });
    return facts_of(arena, annotations.items, &.{code}, &files, statuses.items, schema, &.{});
}

test "audit: what the schema holds, as it is written" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const facts = try test_facts(arena_state.allocator(), "",
        \\CREATE TABLE "users" (id TEXT, email TEXT NOT NULL CONSTRAINT one UNIQUE,
        \\  boss TEXT REFERENCES users (id) ON DELETE SET NULL NOT NULL DEFAULT (max(1, 2)),
        \\  role TEXT /* who, ( */ CHECK ( role IN ('a', 'it''s',
        \\    '') ), -- CHECK (nothing)
        \\  n INTEGER CHECK (n IS NULL OR n IN (0, 1)) UNIQUE,
        \\  m INTEGER CHECK (m IN (0, 1) OR n = 2) CHECK (m IN (n, 1)) CHECK (m NOT IN (3)),
        \\  CONSTRAINT both UNIQUE (id, email), PRIMARY KEY (id) ,
        \\  FOREIGN KEY (n, m) REFERENCES pairs (a, b) ON UPDATE CASCADE);
        \\CREATE UNIQUE INDEX IF NOT EXISTS boss_once ON users(boss) WHERE n = 1;
        \\CREATE INDEX plain ON users (n);
        \\CREATE TABLE pairs (a INTEGER, b INTEGER, PRIMARY KEY (a, b)) WITHOUT ROWID;
    );
    const expected = [_][]const u8{
        "one email UNIQUE",
        "boss REFERENCES users (id) ON DELETE SET NULL",
        "CHECK (role IN ('a', 'it''s', ''))",
        "CHECK (n IS NULL OR n IN (0, 1))",
        "n UNIQUE",
        "CHECK (m IN (0, 1) OR n = 2)",
        "CHECK (m IN (n, 1))",
        "CHECK (m NOT IN (3))",
        "both UNIQUE (id, email)",
        "PRIMARY KEY (id)",
        "FOREIGN KEY (n, m) REFERENCES pairs (a, b) ON UPDATE CASCADE",
        "boss_once UNIQUE (boss) WHERE n = 1",
        "PRIMARY KEY (a, b)",
    };
    try testing.expectEqual(expected.len, facts.constraints.len);
    for (expected, facts.constraints, 1..) |text, *constraint, number| {
        const table = if (number == expected.len) "pairs" else "users";
        try testing.expectEqualStrings(table, constraint.table);
        try testing.expectEqualStrings(text, constraint.text);
    }
    // Only a list that is the whole condition says what a value may be.
    const columns = [_]audit_facts.Column{
        .{ .table = "users", .name = "id", .values = null },
        .{ .table = "users", .name = "email", .values = null },
        .{ .table = "users", .name = "boss", .values = null },
        .{ .table = "users", .name = "role", .values = &.{ "a", "it's", "" } },
        .{ .table = "users", .name = "n", .values = &.{ "0", "1" } },
        .{ .table = "users", .name = "m", .values = null },
        .{ .table = "pairs", .name = "a", .values = null },
        .{ .table = "pairs", .name = "b", .values = null },
    };
    try testing.expectEqualDeep(@as([]const audit_facts.Column, &columns), facts.columns);
}

const test_actions =
    \\import { assert as sure, worker } from "kissly";
    \\// [route] .buy
    \\// match POST /buy/:id
    \\export function route(req) { return { id: req.params.id }; }
    \\// [prefetch] .buy
    \\export function prefetch() { return {}; }
    \\// [handle] .buy
    \\export function handle(ctx, db) {
    \\  sure(/\(/.test(ctx.id)
    \\    || ctx.data.n === 1); sure(true);
    \\  if (ctx.id) { sure(true); }
    \\  const text = `sure(false) ${sure(ctx.now > 0)}`;
    \\  // sure(false);
    \\  db.execute("INSERT INTO orders (id) VALUES (?1)", [ctx.id], {});
    \\  db.execute("UPDATE ORDERS SET State = 'paid' WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  db.execute("INSERT INTO stock VALUES (?1, 1) ON CONFLICT DO UPDATE SET n = n + 1",
    \\      [1], { rows: 1 });
    \\  return "ok";
    \\}
    \\// [render] .buy
    \\export function render(ctx, page) { page.html("", {}); }
    \\// [worker] .charge
    \\// timeout 5s
    \\// failed .charge_failed
    \\export async function charge(ctx, db) { sure(ctx.id !== ""); }
    \\// [prefetch] .charge_failed
    \\export function prefetch_failed() { return {}; }
    \\// [handle] .charge_failed
    \\export function failed(ctx, db) {
    \\  db.execute("DELETE FROM orders WHERE id = ?1", [ctx.id], { rows: 1 });
    \\  return "ok";
    \\}
    \\
;

const test_tables =
    \\CREATE TABLE orders (id TEXT PRIMARY KEY, state TEXT DEFAULT '');
    \\CREATE TABLE stock (id INTEGER PRIMARY KEY, n INTEGER);
    \\CREATE TABLE lines (order_id TEXT REFERENCES orders (id) ON DELETE CASCADE, n INTEGER);
    \\CREATE TABLE changes (n INTEGER, at INTEGER);
    \\CREATE TRIGGER counted AFTER UPDATE ON orders BEGIN UPDATE changes SET n = n + 1; END;
;

test "audit: every assert, by the name the file gives it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const facts = try test_facts(arena_state.allocator(), test_actions, test_tables);
    const expected = [_]struct { []const u8, u32, u32, u32, bool }{
        .{ "/\\(/.test(ctx.id) || ctx.data.n === 1", 1, 9, 3, false },
        .{ "true", 1, 10, 27, false },
        .{ "true", 2, 11, 17, false },
        .{ "ctx.now > 0", 1, 12, 31, false },
        .{ "ctx.id !== \"\"", 1, 25, 41, true },
    };
    try testing.expectEqual(expected.len, facts.asserts.len);
    for (expected, facts.asserts) |wanted, *found| {
        try testing.expectEqualStrings("src/t.ts", found.file);
        try testing.expectEqualStrings(wanted[0], found.condition);
        try testing.expectEqual(wanted[1], found.number);
        try testing.expectEqual(wanted[2], found.line);
        try testing.expectEqual(wanted[3], found.column);
        try testing.expectEqual(wanted[4], found.in_worker);
    }
    try testing.expectEqual(@as(usize, 0), facts.unread.len);
}

test "audit: an assert that is not the SDK's, or that is handed on" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const other = try test_facts(arena,
        \\import assert from "node:assert";
        \\assert(true);
    , test_tables);
    try testing.expectEqual(@as(usize, 0), other.asserts.len);
    try testing.expectEqual(@as(usize, 0), other.unread.len);
    const handed = try test_facts(arena,
        \\import { assert } from "kissly";
        \\[true].forEach(assert);
        \\assert(1 < 2);
    , test_tables);
    try testing.expectEqual(@as(usize, 1), handed.asserts.len);
    try testing.expectEqual(@as(usize, 1), handed.unread.len);
    try testing.expectEqualStrings("src/t.ts", handed.unread[0].place);
}

test "audit: who writes a column, through a trigger and a CASCADE too" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const facts = try test_facts(arena_state.allocator(), test_actions, test_tables);
    const expected = [_]struct { []const u8, []const u8, bool, bool }{
        .{ "orders", "id", true, false },
        .{ "orders", "state", true, true },
        .{ "changes", "n", false, true },
        .{ "stock", "id", true, false },
        .{ "stock", "n", true, true },
    };
    try testing.expectEqual(expected.len, facts.writes.len);
    for (expected, facts.writes) |wanted, *found| {
        const column = &facts.columns[found.column];
        errdefer std.debug.print("{s}.{s}\n", .{ column.table, column.name });
        try testing.expectEqualStrings(wanted[0], column.table);
        try testing.expectEqualStrings(wanted[1], column.name);
        try testing.expectEqualStrings("buy", found.action);
        try testing.expectEqualStrings("src/t.ts", found.file);
        try testing.expectEqual(wanted[2], found.makes);
        try testing.expectEqual(wanted[3], found.changes);
    }
    try testing.expectEqual(@as(usize, 2), facts.deletes.len);
    for ([_][]const u8{ "orders", "lines" }, facts.deletes) |table, *found| {
        try testing.expectEqualStrings(table, found.table);
        try testing.expectEqualStrings("charge_failed", found.action);
    }
}

/// `orders.id buy`, and after it ` through ...` for what the SQL does not
/// read itself.
fn test_reads(arena: std.mem.Allocator, facts: *const Facts) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    const writer = text.writer(arena);
    for (facts.reads) |*found| {
        try writer.print("{s}.{s} {s}", .{ found.table, found.column orelse "-", found.action });
        for (found.through) |name| try writer.print(" through {s}", .{name});
        try writer.writeByte('\n');
    }
    return text.items;
}

test "audit: who reads a column, and what reads it where the SQL does not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const facts = try test_facts(arena,
        \\// [route] .show
        \\// match GET /show/:id
        \\export function route(req) { return { id: req.params.id }; }
        \\// [prefetch] .show
        \\export function prefetch(ctx, db) {
        \\  return {
        \\    all: db.query("SELECT count(*) AS n FROM ORDERS", []),
        \\    one: db.query("SELECT Id FROM open_orders WHERE id = ?1", [ctx.id]),
        \\    late: db.query("WITH late AS (SELECT n FROM lines) SELECT max(n) FROM late", []),
        \\    ids: db.query("SELECT value FROM json_each(?1)", [ctx.id]),
        \\    last: db.query("SELECT 1 FROM changes ORDER BY rowid", []),
        \\  };
        \\}
        \\// [handle] .show
        \\export function handle() { return "ok"; }
        \\// [render] .show
        \\export function render(ctx, page) { page.html("", {}); }
        \\// [worker] .send
        \\// timeout 5s
        \\// failed .forget
        \\export async function send(ctx, db) {
        \\  await db.query("SELECT * FROM lines WHERE n > ?1", [1]);
        \\}
        \\// [prefetch] .forget
        \\export function prefetch_forget() { return {}; }
        \\// [handle] .forget
        \\export function forget(ctx, db) {
        \\  db.execute("DELETE FROM orders WHERE state = ?1", [ctx.id], { rows: 1 });
        \\  return "ok";
        \\}
        \\// [prefetch] .add
        \\export function prefetch_add() { return {}; }
        \\// [handle] .add
        \\export function add(ctx, db) {
        \\  db.execute("INSERT INTO lines (order_id, n) VALUES (?1, 1)", [ctx.id], { rows: 1 });
        \\  db.execute("UPDATE orders SET state = 'x' WHERE rowid = ?1", [1], { rows: 1 });
        \\  return "ok";
        \\}
        \\
    , test_tables ++
        \\CREATE VIEW open_orders AS SELECT id, state FROM orders WHERE state = 'open';
    );
    try testing.expectEqualStrings(
        \\orders.- show
        \\orders.id show through view open_orders
        \\orders.state show through view open_orders
        \\lines.n show
        \\changes.rowid show
        \\changes.- show
        \\lines.order_id send
        \\lines.n send
        \\orders.state forget
        \\lines.order_id forget through a foreign key
        \\orders.id forget through a foreign key
        \\orders.id add through a foreign key
        \\orders.rowid add
        \\changes.n add through trigger counted
        \\
    , try test_reads(arena, &facts));
    try testing.expectEqual(@as(usize, 0), facts.unread.len);
}

test "audit: a status that every return of it keeps the writes of" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const path = "./src/t.ts";
    // `odd` is kept wherever it is returned; `late` is kept in one place
    // and not in the other, where it saves nothing.
    const content =
        \\// [route] .paid
        \\// match POST /paid/:id
        \\export function route(req) { return { id: req.params.id }; }
        \\// [prefetch] .paid
        \\export function prefetch() { return {}; }
        \\// [handle] .paid
        \\export function handle(ctx, db) {
        \\  if (/[{"'`]/.test(ctx.data.name)) return "late";
        \\  db.execute("UPDATE orders SET state = 'seen' WHERE id = ?1", [ctx.id], { rows: 1 });
        \\  if (ctx.data.n === 1) return { status: "odd", keep: true };
        \\  if (ctx.data.n === 2) return ctx.data.m ? { status: "odd", keep: true } : "ok";
        \\  if (ctx.data.n === 3) return { status: "late", keep: true };
        \\  return "ok";
        \\}
        \\// [render] .paid
        \\export function render(ctx, page) { page.html("", {}); }
        \\
    ;
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: diagnostic.List = .{};
    const files = [_]FileRecord{.{ .path = path, .content = content }};
    const codes = [_]scanner.CodeRecord{try annotation_code.code_read(arena, path, content)};
    const code = codes[0].code;
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, code, "//", path, &annotations);
    try diagnostic.expect_errors(&files, &diagnostics, &.{});
    const statuses = [_]scanner.OperationStatuses{.{
        .operation = "paid",
        .statuses = &.{ "late", "odd", "ok" },
    }};
    const facts = try facts_of(arena, annotations.items, &codes, &files, &statuses, null, &.{});
    try testing.expectEqual(@as(usize, 3), facts.statuses.len);
    for (facts.statuses, [_]bool{ false, true, false }) |*status, keeps| {
        try testing.expectEqual(keeps, status.keeps);
    }
}

test "audit: an action that deletes packed files is listed once, and a helper is said" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const files = [_]FileRecord{
        .{ .path = "./src/a.ts", .content = "" },
        .{ .path = "./src/helper.ts", .content = "" },
    };
    const facts = try facts_of(arena_state.allocator(), &.{}, &.{}, &files, &.{}, null, &.{
        .{ .file_index = 0, .operation = "remove" },
        .{ .file_index = 0, .operation = "remove" },
        .{ .file_index = 1, .operation = null },
        .{ .file_index = 0, .operation = "forget" },
        .{ .file_index = 1, .operation = null },
    });
    try testing.expectEqualDeep(@as([]const audit_facts.PackDelete, &.{
        .{ .action = "remove", .file = "src/a.ts" },
        .{ .action = "forget", .file = "src/a.ts" },
    }), facts.pack_deletes);
    try testing.expectEqual(@as(usize, 1), facts.unread.len);
    try testing.expectEqualStrings("src/helper.ts", facts.unread[0].place);
}
