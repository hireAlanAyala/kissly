//! How each query of a project finds its rows, for the list an auditor
//! reads (`audit_facts.Query`): the plan SQLite makes for it, as facts of
//! one line: `finds by orders.user_id`, `reads one row of orders`, `reads
//! all of orders`, `sorts for ORDER BY`.
//!
//! Every statement is here, reached by a test or not: a sidecar's SQL is
//! written out in the phase that runs it (`sql_not_literal`,
//! `annotation_database_use.zig`), so the build has read all of it. Of a Zig
//! action the build reads what is written out in its file
//! (`annotation_zig_phases.statements_read`); that there is more is said
//! with its reads and writes (`Facts.unread`).
//!
//! The plan is made on the tables, indexes, views and triggers of
//! `schema.sql` alone, made again in databases of this file's own: no row
//! is in them and no ANALYZE has run, whatever `schema.sql` does. So it is
//! the same on every machine and from run to run. SQLite plans by three
//! other things, and each is tried here:
//!
//! - The order the indexes were made in: of two that serve a query alike
//!   it takes the last. A site that came to its tables by migrations may
//!   have made them in another order than `schema.sql`, so each plan is
//!   made in two databases, the second with its indexes made the other
//!   way round.
//! - The value of a parameter, for `LIKE ?1`, `LIMIT ?1` and one compared
//!   as an index's own SQL compares it. SQLite says which (`dependents`),
//!   and the plan is made with values of each kind (`values_of`).
//! - What ANALYZE counted. Somebody who runs it in a site's database may
//!   get other plans there: the list says that it speaks of none.
//!
//! The text of EXPLAIN QUERY PLAN is for people, and SQLite may change it
//! in any version. What is read of it was read in the source of the
//! version this repository builds, and is held to it by tests ("plans:
//! SQLite's words"). Each step has to be one known here whole: its table
//! one the SQL names, its index one of that table's, its columns that
//! index's, in their order. With one step that is not, nothing is claimed
//! of the statement but `NOT KNOWN`.

const std = @import("std");
const assert = std.debug.assert;

const annotation_audit = @import("annotation_audit.zig");
const annotation_migrations = @import("annotation_migrations.zig");
const annotation_zig_phases = @import("annotation_zig_phases.zig");
const audit_facts = @import("audit_facts.zig");
const client_closure = @import("client_closure.zig");
const migrations = @import("dte/migrations.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");
const sqlite = @import("dte/sqlite.zig");
const ts = @import("tree_sitter.zig");
const c = sqlite.c;

const Annotation = scanner.Annotation;
const Database = annotation_migrations.Database;
const FileRecord = scanner.FileRecord;
const Query = audit_facts.Query;
const Token = annotation_migrations.Token;

/// The plans made of one statement with values, in one database. What it
/// bounds: the build's time, at some tens of microseconds a plan. Why this
/// number: three parameters the plan may depend on, each with one of eight
/// values, which are the four every one is tried with and four of the
/// project's own. A statement that needs more is `NOT KNOWN`.
const trials_max = 512;

const unknown_prefix = "NOT KNOWN: ";
const unknown_values = unknown_prefix ++ "it is planned by the values it is given";
const unknown_refused = unknown_prefix ++ "SQLite did not plan it";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn eql_name(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// The queries of every phase that has a database, in the order of the
/// code. `schema` is a database `schema.sql` was run in. `codes` and
/// `files` are the scan's, of one order.
pub fn read(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    codes: []const scanner.CodeRecord,
    files: []const FileRecord,
    schema: Database,
) ![]const Query {
    var planner = try Planner.init(arena, schema);
    defer planner.deinit();

    var queries: std.ArrayListUnmanaged(Query) = .empty;
    // The annotations of a file follow one another: it is parsed once.
    var tree: ?ts.Tree = null;
    defer if (tree) |parsed| parsed.deinit();

    var tree_index: usize = 0;
    for (annotations) |*ann| {
        if (ann.binding != .function) continue;
        const adapter = scanner.find_adapter(ann.file).?;
        if (adapter.runtime != .sidecar) {
            // What is not read there is said of its reads and writes
            // (`annotation_audit.zig`).
            if (ann.phase != .prefetch and ann.phase != .execute) continue;
            const content = codes[ann.file_index].code;
            const statements = try annotation_zig_phases.statements_read(arena, ann, content);
            const file = try std.fs.path.resolve(arena, &.{ann.file});
            var names: std.ArrayListUnmanaged([]const u8) = .empty;
            for (statements.found) |*statement| {
                try query_add(&planner, &queries, &names, ann, file, .{
                    .sql = statement.sql,
                    .name = statement.name,
                });
            }
            continue;
        }
        switch (ann.phase) {
            .prefetch, .execute, .worker => {},
            .translate, .render, .cron => continue,
        }
        if (tree == null or tree_index != ann.file_index) {
            if (tree) |parsed| parsed.deinit();
            tree = try file_parse(&files[ann.file_index]);
            tree_index = ann.file_index;
        }
        try phase_read(&planner, ann, codes[ann.file_index].code, tree, &queries);
    }
    return queries.items;
}

fn file_parse(file: *const FileRecord) !?ts.Tree {
    const language = client_closure.grammar_of(file.path) orelse return null;
    return ts.parse(switch (language) {
        .typescript => ts.typescript(),
        .javascript => ts.javascript(),
        // `grammar_of` names none for a Zig file, nor for a Rust one.
        .zig, .rust => unreachable,
    }, file.content) orelse error.OutOfMemory;
}

fn phase_read(
    planner: *Planner,
    ann: *const Annotation,
    content: []const u8,
    tree: ?ts.Tree,
    queries: *std.ArrayListUnmanaged(Query),
) !void {
    const arena = planner.arena;
    const prefix = scanner.find_adapter(ann.file).?.comment_prefix;
    const file = try std.fs.path.resolve(arena, &.{ann.file});
    var names: std.ArrayListUnmanaged([]const u8) = .empty;
    var calls = sql_calls.CallIterator.init(content, ann.binding.function.body, prefix);
    while (calls.next()) |call| {
        var buffer: [sql_calls.text_max]u8 = undefined;
        // Refused by the build when it is no literal.
        const literal = try sql_calls.argument_sql(content, call.argument, prefix, &buffer);
        try query_add(planner, queries, &names, ann, file, .{
            .sql = try arena.dupe(u8, literal.text),
            .name = if (tree) |parsed|
                name_given(parsed.root(), content, call.name.start)
            else
                null,
        });
    }
}

/// One statement of a lifecycle, whose names so far are `names`.
fn query_add(
    planner: *Planner,
    queries: *std.ArrayListUnmanaged(Query),
    names: *std.ArrayListUnmanaged([]const u8),
    ann: *const Annotation,
    file: []const u8,
    statement: struct { sql: []const u8, name: ?[]const u8 },
) !void {
    const arena = planner.arena;
    const tokens = try annotation_migrations.tokens_of(arena, statement.sql);
    var name = statement.name orelse try name_made(arena, statement.sql, tokens);
    var number: u32 = 1;
    for (names.items) |other| {
        if (eql(other, name)) number += 1;
    }
    try names.append(arena, name);
    if (number > 1) name = try std.fmt.allocPrint(arena, "{s} #{d}", .{ name, number });
    for (try planner.lines_of(statement.sql, tokens)) |line| {
        // A line break in a text of the schema's would make two lines.
        const how = try arena.dupe(u8, line);
        for (how) |*byte| {
            if (std.ascii.isControl(byte.*)) byte.* = ' ';
        }
        try queries.append(arena, .{
            .action = ann.operation,
            .name = name,
            .file = file,
            .how = how,
        });
    }
}

// =====================================================================
// What a query is called
// =====================================================================

/// The name the code gives what a call returns: its key in the object a
/// prefetch answers (`orders: db.queryAll(...)`), or the constant it is
/// kept in. Null when it has none. `at` is where the call is named.
fn name_given(root: ts.Node, content: []const u8, at: u32) ?[]const u8 {
    var cursor = ts.Cursor.init(root);
    defer cursor.deinit();

    // Down to the `db` of the call, and the named node nearest above it
    // that is more than the call's value handed on.
    var holder: ?ts.Node = null;
    while (cursor.child_first()) {
        while (cursor.current().end() <= at) {
            if (!cursor.sibling_next()) return null;
        }
        const node = cursor.current();
        if (node.start() > at) return null;
        if (!hands_on(node, at)) holder = node;
    }
    const node = holder orelse return null;
    const kind = node.kind();
    const name = if (eql(kind, "pair"))
        node.child_by_field("key") orelse return null
    else if (eql(kind, "variable_declarator"))
        node.child_by_field("name") orelse return null
    else
        return null;
    var text = content[name.start()..name.end()];
    if (eql(name.kind(), "string") and text.len > 2) text = text[1 .. text.len - 1];
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '$') return null;
    }
    return text;
}

/// The node is the call at `at`, or passes on what the call returns.
fn hands_on(node: ts.Node, at: u32) bool {
    if (!node.named()) return true;
    const kind = node.kind();
    if (eql(kind, "call_expression")) {
        // `f(db.query(...))` is `f`'s value.
        const function = node.child_by_field("function") orelse return false;
        return function.start() <= at and at < function.end();
    }
    for ([_][]const u8{
        "identifier",               "property_identifier", "member_expression",
        "await_expression",         "as_expression",       "satisfies_expression",
        "parenthesized_expression", "non_null_expression", "ternary_expression",
    }) |known| {
        if (eql(kind, known)) return true;
    }
    return false;
}

/// What a statement without a name is called: what it does to which
/// table, `UPDATE orders`, or `SELECT`.
fn name_made(arena: std.mem.Allocator, sql: []const u8, tokens: []const Token) ![]const u8 {
    var depth: u32 = 0;
    for (tokens, 0..) |token, index| {
        if (symbol_is(token, sql, '(')) depth += 1;
        if (symbol_is(token, sql, ')')) depth -|= 1;
        if (depth > 0 or token.kind != .word) continue;
        for ([_][]const u8{ "INSERT", "UPDATE", "DELETE" }) |verb| {
            if (!token.is(sql, verb)) continue;
            // `INSERT INTO`, `DELETE FROM`, `UPDATE`, each perhaps with `OR
            // IGNORE` first, and `main.` before the table.
            var at = index + 1;
            if (at < tokens.len and tokens[at].is(sql, "OR")) at += 2;
            if (at < tokens.len and !eql(verb, "UPDATE")) at += 1;
            if (at + 2 < tokens.len and symbol_is(tokens[at + 1], sql, '.')) at += 2;
            if (at >= tokens.len) return verb;
            return std.fmt.allocPrint(arena, "{s} {s}", .{ verb, tokens[at].named(sql) });
        }
    }
    return "SELECT";
}

fn symbol_is(token: Token, sql: []const u8, symbol: u8) bool {
    return token.kind == .symbol and token.slice(sql)[0] == symbol;
}

// =====================================================================
// The databases the plans are made in
// =====================================================================

const Column = struct {
    /// As a plan says it.
    said: []const u8,
    /// As the table has it, `rowid`, or `<expr>`.
    name: []const u8,
    /// Not of the index's own SQL: what SQLite adds to find the row.
    added: bool,
};

const Index = struct {
    name: []const u8,
    columns: []const Column,
    /// What a partial index holds rows of, as its SQL says it.
    where: ?[]const u8,
    primary_key: bool,
};

const Table = struct {
    name: []const u8,
    /// Its INTEGER PRIMARY KEY, which is the rowid by a name; else `rowid`.
    rowid: []const u8,
    columns: []const []const u8,
    indexes: []const Index,
};

/// A text with names in it: a statement's, a view's or a trigger's.
const Text = struct {
    sql: []const u8,
    tokens: []const Token,

    fn names(text: *const Text, name: []const u8) bool {
        for (text.tokens) |token| {
            if (token.is(text.sql, name)) return true;
        }
        return false;
    }

    fn orders(text: *const Text) bool {
        for (text.tokens, 0..) |token, index| {
            if (index == 0 or !token.is(text.sql, "BY")) continue;
            if (text.tokens[index - 1].is(text.sql, "ORDER")) return true;
        }
        return false;
    }
};

/// The SQL that made something, by the name a statement has for it.
const Made = struct { name: []const u8, text: Text };

/// A value a parameter is tried with.
const Value = union(enum) { null, integer: i64, real: f64, text: []const u8 };

pub const Planner = struct {
    arena: std.mem.Allocator,
    databases: [2]Database,
    tables: []const Table,
    views: []const Made,
    triggers: []const Text,
    /// Each index's own SQL, and the table it is of.
    indexes: []const Made,

    pub fn init(arena: std.mem.Allocator, schema: Database) !Planner {
        const forward = try copy_open(arena, schema, .as_made);
        errdefer forward.close();
        const backward = try copy_open(arena, schema, .indexes_reversed);
        errdefer backward.close();

        const views = try annotation_migrations.query(arena, schema, "SELECT name, sql FROM " ++
            "sqlite_schema WHERE type = 'view' ORDER BY rowid", &.{});
        const views_read = try arena.alloc(Made, views.len);
        for (views, views_read) |row, *view| {
            view.* = .{ .name = row[0], .text = try text_of(arena, row[1]) };
        }
        const triggers = try annotation_migrations.query(arena, schema, "SELECT sql FROM " ++
            "sqlite_schema WHERE type = 'trigger' ORDER BY rowid", &.{});
        const triggers_read = try arena.alloc(Text, triggers.len);
        for (triggers, triggers_read) |row, *text| text.* = try text_of(arena, row[0]);

        const indexes = try annotation_migrations.query(arena, schema, "SELECT tbl_name, sql " ++
            "FROM sqlite_schema WHERE type = 'index' AND sql IS NOT NULL ORDER BY rowid", &.{});
        const indexes_made = try arena.alloc(Made, indexes.len);
        for (indexes, indexes_made) |row, *index| {
            index.* = .{ .name = row[0], .text = try text_of(arena, row[1]) };
        }

        return .{
            .arena = arena,
            .databases = .{ forward, backward },
            .tables = try tables_read(arena, schema),
            .views = views_read,
            .triggers = triggers_read,
            .indexes = indexes_made,
        };
    }

    pub fn deinit(planner: *Planner) void {
        for (planner.databases) |database| database.close();
        planner.* = undefined;
    }

    // =================================================================
    // A statement's lines
    // =================================================================

    /// What there is to say of how the statement finds its rows, a line
    /// each. None for one that reads no table: an INSERT of VALUES.
    pub fn lines_of(planner: *Planner, sql: []const u8, tokens: []const Token) ![]const []const u8 {
        const arena = planner.arena;
        const explain = try std.mem.concat(arena, u8, &.{ "EXPLAIN QUERY PLAN ", sql });
        var texts: std.ArrayListUnmanaged(Text) = .empty;
        try planner.texts_add(&texts, .{ .sql = sql, .tokens = tokens });

        var plans: [2][]const []const u8 = undefined;
        for (planner.databases, &plans) |database, *plan| {
            const steps = steps_of(arena, database, explain, &.{}, &.{}) catch |err| switch (err) {
                error.PlanRefused => return one_line(arena, unknown_refused),
                else => return err,
            };
            plan.* = try planner.lines_read(texts.items, steps);
            const dependents = try dependents_of(arena, database, explain);
            if (!try planner.trials_same(database, explain, texts.items, dependents, plan.*)) {
                return one_line(arena, unknown_values);
            }
        }
        if (lines_same(plans[0], plans[1])) return plans[0];
        return planner.either(plans[0], plans[1]);
    }

    /// Two indexes serve it alike: what it does with the one and with the
    /// other, in an order that is not that of the indexes in `schema.sql`.
    fn either(planner: *Planner, a: []const []const u8, b: []const []const u8) ![]const []const u8 {
        const arena = planner.arena;
        var ways: [2][]const u8 = undefined;
        for ([_][]const []const u8{ a, b }, &ways) |lines, *way| {
            way.* = try std.mem.join(arena, ", ", lines);
        }
        if (std.mem.lessThan(u8, ways[1], ways[0])) std.mem.swap([]const u8, &ways[0], &ways[1]);
        return one_line(arena, try std.fmt.allocPrint(
            arena,
            unknown_prefix ++ "{s}; or {s}: two indexes serve it alike",
            .{ ways[0], ways[1] },
        ));
    }

    /// Whether the statement is planned as `expected` with every value a
    /// parameter in `dependents` is tried with.
    fn trials_same(
        planner: *Planner,
        database: Database,
        explain: []const u8,
        texts: []const Text,
        dependents: []const u32,
        expected: []const []const u8,
    ) !bool {
        if (dependents.len == 0) return true;
        const arena = planner.arena;
        const values = try planner.values_of(texts);
        var trials: usize = 1;
        for (dependents) |_| {
            trials *= values.len;
            if (trials > trials_max) return false;
        }
        const given = try arena.alloc(Value, dependents.len);
        for (0..trials) |trial| {
            var rest = trial;
            for (given) |*value| {
                value.* = values[rest % values.len];
                rest /= values.len;
            }
            assert(rest == 0);
            const steps = steps_of(arena, database, explain, dependents, given) catch |err|
                switch (err) {
                    error.PlanRefused => return false,
                    else => return err,
                };
            if (!lines_same(expected, try planner.lines_read(texts, steps))) return false;
        }
        return true;
    }

    /// A value of each kind that SQLite may plan otherwise by.
    fn values_of(planner: *const Planner, texts: []const Text) ![]const Value {
        const arena = planner.arena;
        var values: std.ArrayListUnmanaged(Value) = .empty;
        // Nothing given. A pattern that begins with a letter. The least and
        // the most rows a LIMIT can ask for: a sort costs more with more,
        // and a plan that is the best at both ends is between them.
        try values.appendSlice(arena, &.{
            .null, .{ .text = "a%" }, .{ .integer = 1 }, .{ .integer = std.math.maxInt(i32) },
        });
        for (texts) |text| try values_add(arena, &values, text);
        for (planner.indexes) |*index| {
            const table_read = for (texts) |*text| {
                if (text.names(index.name)) break true;
            } else false;
            if (table_read) try values_add(arena, &values, index.text);
        }
        return values.items;
    }

    /// The plan's steps as lines, each fact once; or the one line that
    /// says what is not known.
    pub fn lines_read(
        planner: *Planner,
        texts: []const Text,
        steps: []const []const u8,
    ) ![]const []const u8 {
        const arena = planner.arena;
        var lines: std.ArrayListUnmanaged([]const u8) = .empty;
        // `UNION`, `EXCEPT` and `INTERSECT` sort the rows of each side, and
        // SQLite calls that an ORDER BY where nobody wrote one.
        const ordered = for (texts) |*text| {
            if (text.orders()) break true;
        } else false;
        var merged: ?[]const u8 = null;
        for (steps) |step| {
            if (merge_operator(step)) |operator| merged = operator;
            const line_said = planner.step_read(texts, step) catch |err| switch (err) {
                error.StepUnknown => return one_line(arena, try std.fmt.allocPrint(
                    arena,
                    unknown_prefix ++ "SQLite says `{s}` of it, which is not read here",
                    .{step},
                )),
                else => return err,
            } orelse continue;
            const sorts_side = merged != null and !ordered and eql(line_said, sorts_order_by);
            const line = if (sorts_side)
                try line_make(arena, "sorts for {s}", .{merged.?})
            else
                line_said;
            const said = for (lines.items) |other| {
                if (eql(other, line)) break true;
            } else false;
            if (!said) try lines.append(arena, line);
        }
        return lines.items;
    }

    // =================================================================
    // A step of a plan
    // =================================================================

    /// What a step says of the project's tables; null when it is about
    /// none: a heading, or rows the query made itself.
    fn step_read(planner: *Planner, texts: []const Text, step: []const u8) !?[]const u8 {
        const arena = planner.arena;
        if (step_heading(step)) return null;
        if (try sort_read(arena, step)) |line| return line;

        const rowid_search = "USING ROWID SEARCH ON TABLE ";
        const in_operator = " FOR IN-OPERATOR";
        if (std.mem.endsWith(u8, step, in_operator)) {
            const inside = step[0 .. step.len - in_operator.len];
            if (std.mem.startsWith(u8, inside, rowid_search)) {
                const table = planner.table_named(inside[rowid_search.len..]) orelse
                    return error.StepUnknown;
                return try line_make(arena, "finds by {s}.{s}", .{ table.name, table.rowid });
            }
            const index_search = "USING INDEX ";
            if (!std.mem.startsWith(u8, inside, index_search)) return error.StepUnknown;
            for (planner.tables) |*table| for (table.indexes) |*index| {
                if (!eql(index.name, inside[index_search.len..])) continue;
                // With more than one column before the IN, they are the
                // index's first, in some order: the first is always one.
                return try found_line(arena, table, index, index.columns[0..1], &.{});
            };
            return error.StepUnknown;
        }

        const search = std.mem.startsWith(u8, step, "SEARCH ");
        if (!search and !std.mem.startsWith(u8, step, "SCAN ")) return error.StepUnknown;
        var rest = step[if (search) "SEARCH ".len else "SCAN ".len..];
        const left_join = " LEFT-JOIN";
        if (std.mem.endsWith(u8, rest, left_join)) rest = rest[0 .. rest.len - left_join.len];

        const virtual = " VIRTUAL TABLE INDEX ";
        if (std.mem.indexOf(u8, rest, virtual)) |at| {
            // The members of a JSON text the query is given.
            if (try planner.resolve(texts, rest[0..at]) != .json) return error.StepUnknown;
            return null;
        }
        const using = " USING ";
        const name_end = std.mem.indexOf(u8, rest, using) orelse rest.len;
        const table = switch (try planner.resolve(texts, rest[0..name_end])) {
            // Made by the query from tables that have steps of their own.
            .derived => return null,
            .json => return error.StepUnknown,
            .table => |table| table,
        };
        const way = if (name_end == rest.len) "" else rest[name_end + using.len ..];
        if (search and try planner.reads_one_row(texts, table, way)) {
            return try line_make(arena, "reads one row of {s}", .{table.name});
        }
        return try way_read(arena, table, way, search);
    }

    /// Whether the step is a `max` or a `min` that the first row read
    /// answers: the table is read from an end, in the order of that column.
    ///
    /// SQLite says `SEARCH` without a condition of every such call it reads
    /// in some order, so also of one it reads all rows for: `SEARCH notes`
    /// is the plan of `max(rowid)` and of `max(words)`. What tells them
    /// apart is the SQL, and SQLite's own word on the order. A step does
    /// not say which call it is of, so every call of the texts is looked
    /// at, and one that is not plain leaves the step to `way_read`.
    fn reads_one_row(
        planner: *const Planner,
        texts: []const Text,
        table: *const Table,
        way: []const u8,
    ) !bool {
        if (std.mem.endsWith(u8, way, ")")) return false;
        var calls: u32 = 0;
        for (texts) |*text| {
            for (text.tokens, 0..) |token, index| {
                const call: ExtremeCall = switch (ExtremeCall.at(text, token, index)) {
                    .none => continue,
                    .not_plain => return false,
                    .plain => |call| call,
                };
                const of = planner.resolve(texts, call.table) catch return false;
                if (of != .table) return false;
                if (of.table != table) continue;
                if (!try planner.way_orders(table, way, &call)) return false;
                calls += 1;
            }
        }
        return calls > 0;
    }

    /// Whether the table is in the order of the call's column when it is
    /// read this way. SQLite is asked, of the query that is sorted by it:
    /// a collation that differs, or a column that is not the index's
    /// first, leaves it something to sort.
    fn way_orders(
        planner: *const Planner,
        table: *const Table,
        way: []const u8,
        call: *const ExtremeCall,
    ) !bool {
        const arena = planner.arena;
        // In quotes, a name that is no column would be a text.
        const column = for (table.columns) |column| {
            if (eql_name(column, call.column)) break try quoted(arena, column);
        } else for ([_][]const u8{ "rowid", "_rowid_", "oid" }) |rowid| {
            if (eql_name(rowid, call.column)) break rowid;
        } else return false;

        const named_index = "INDEX ";
        const by = if (std.mem.indexOf(u8, way, named_index)) |at| by: {
            const index = try quoted(arena, way[at + named_index.len ..]);
            break :by try std.mem.concat(arena, u8, &.{ "INDEXED BY ", index });
        } else "NOT INDEXED";
        const sql = try line_make(arena, "EXPLAIN QUERY PLAN SELECT 1 FROM main.{s} {s} " ++
            "ORDER BY {s}", .{ try quoted(arena, table.name), by, column });
        const steps = steps_of(arena, planner.databases[0], sql, &.{}, &.{}) catch |err|
            switch (err) {
                error.PlanRefused => return false,
                else => return err,
            };
        return steps.len == 1 and std.mem.startsWith(u8, steps[0], "SCAN ");
    }

    const Named = union(enum) { table: *const Table, derived, json };

    /// What a plan's name is: a table, by its name or the one the SQL gives
    /// it, or what the query made. SQLite says an alias as it is written
    /// and not whose it is, so the SQL is searched for it, the views' and
    /// the triggers' too. A name that two things have is not known.
    fn resolve(planner: *const Planner, texts: []const Text, name_whole: []const u8) !Named {
        const own = "main.";
        const qualified = std.mem.startsWith(u8, name_whole, own);
        const name = if (qualified) name_whole[own.len..] else name_whole;
        if (name.len == 0) return error.StepUnknown;
        // `(subquery-2)`, and `3-ROW VALUES CLAUSE`.
        if (name[0] == '(' or std.mem.endsWith(u8, name, "-ROW VALUES CLAUSE")) return .derived;

        var found: ?Named = null;
        if (planner.named(name)) |thing| found = thing;
        for (texts) |*text| {
            for (text.tokens, 0..) |token, index| {
                if (!token.is(text.sql, name)) continue;
                const thing = planner.named_at(text, index) orelse continue;
                if (found) |other| {
                    if (!std.meta.eql(other, thing)) return error.StepUnknown;
                }
                found = thing;
            }
        }
        return found orelse error.StepUnknown;
    }

    fn table_named(planner: *const Planner, name: []const u8) ?*const Table {
        for (planner.tables) |*table| {
            if (eql_name(table.name, name)) return table;
        }
        return null;
    }

    /// What has this name in the schema, or in SQLite.
    fn named(planner: *const Planner, name: []const u8) ?Named {
        if (planner.table_named(name)) |table| return .{ .table = table };
        for (planner.views) |*view| if (eql_name(view.name, name)) return .derived;
        if (eql_name(name, "json_each") or eql_name(name, "json_tree")) return .json;
        return null;
    }

    /// What the SQL gives the name at `index` to, when it does there:
    /// `orders AS o`, `orders o`, `(SELECT ...) o`, `json_each(?1) o`, or
    /// `o AS (SELECT ...)`.
    fn named_at(planner: *const Planner, text: *const Text, index: usize) ?Named {
        const sql = text.sql;
        const tokens = text.tokens;
        if (table_expression_at(text, index)) return .derived;
        if (index == 0) return null;
        const as = tokens[index - 1].is(sql, "AS");
        if (as and index == 1) return null;
        const of = index - @as(usize, if (as) 2 else 1);
        if (symbol_is(tokens[of], sql, ')')) {
            const open = group_begin(text, of) orelse return null;
            // A column may have a table's name: `(SELECT count(*) ...) AS lines`.
            if (column_at(text, open)) return null;
            if (open + 1 < of) {
                for ([_][]const u8{ "SELECT", "VALUES", "WITH" }) |word| {
                    if (tokens[open + 1].is(sql, word)) return .derived;
                }
            }
            if (open == 0) return null;
            const called = planner.named(tokens[open - 1].named(sql)) orelse return null;
            return if (called == .json) called else null;
        }
        const name = tokens[of].named(sql);
        if (name.len == 0 or of == 0) return null;
        // A column by that name, in a SELECT's list, is not one: it does
        // not follow one of these. After a `,` it may, and then the name is
        // taken for the table's too, and not known when it is another's.
        const before = tokens[of - 1];
        const reads = for ([_][]const u8{ "FROM", "JOIN", "INTO", "UPDATE" }) |word| {
            if (before.is(sql, word)) break true;
        } else for ([_]u8{ ',', '(', '.' }) |symbol| {
            if (symbol_is(before, sql, symbol)) break true;
        } else of > 1 and tokens[of - 2].is(sql, "OR");
        if (!reads) return null;
        for (tokens, 0..) |token, at| {
            if (token.is(sql, name) and table_expression_at(text, at)) return .derived;
        }
        return planner.named(name);
    }

    /// The texts whose names a statement's plan may have: its own, those of
    /// the views it names, and theirs; and every trigger's, when it writes.
    fn texts_add(planner: *const Planner, texts: *std.ArrayListUnmanaged(Text), own: Text) !void {
        try texts.append(planner.arena, own);
        for ([_][]const u8{ "INSERT", "UPDATE", "DELETE" }) |verb| {
            for (own.tokens) |token| {
                if (token.kind == .word and token.is(own.sql, verb)) break;
            } else continue;
            try texts.appendSlice(planner.arena, planner.triggers);
            break;
        }
        const taken = try planner.arena.alloc(bool, planner.views.len);
        @memset(taken, false);
        var index: usize = 0;
        while (index < texts.items.len) : (index += 1) {
            const text = texts.items[index];
            for (planner.views, taken) |*view, *view_taken| {
                if (view_taken.*) continue;
                if (!text.names(view.name)) continue;
                view_taken.* = true;
                try texts.append(planner.arena, view.text);
            }
        }
        assert(texts.items.len <= 1 + planner.triggers.len + planner.views.len);
    }
};

/// `"orders"`, whatever is in the name.
fn quoted(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    const inside = try std.mem.replaceOwned(u8, arena, name, "\"", "\"\"");
    return std.mem.concat(arena, u8, &.{ "\"", inside, "\"" });
}

/// A `max` or a `min` of one column of one whole table. Of one with a
/// FILTER or an OVER SQLite says `SCAN`, so none is looked for here.
const ExtremeCall = struct {
    column: []const u8,
    table: []const u8,

    const Read = union(enum) {
        none,
        /// One with a condition, a join, an expression: it may read on.
        not_plain,
        plain: ExtremeCall,
    };

    /// `max([t.]column) ... FROM [main.]table [[AS] t]`, and then the end
    /// of that SELECT: no row is passed over, so the first is the answer.
    fn at(text: *const Text, token: Token, index: usize) Read {
        const sql = text.sql;
        const tokens = text.tokens;
        if (!token.is(sql, "max") and !token.is(sql, "min")) return .none;
        if (index + 1 >= tokens.len or !symbol_is(tokens[index + 1], sql, '(')) return .none;

        if (arguments_many(text, index + 2)) return .none;

        var next = index + 2;
        const qualifier = name_before(text, &next, '.');
        const column = name_before(text, &next, ')') orelse return .not_plain;
        next = from_after(text, next) orelse return .not_plain;
        const schema = name_before(text, &next, '.');
        if (schema != null and !eql_name(schema.?, "main")) return .not_plain;
        if (next >= tokens.len) return .not_plain;
        const table = tokens[next].named(sql);
        if (table.len == 0) return .not_plain;
        next += 1;
        var called = table;
        if (!select_ends(text, next)) {
            if (tokens[next].is(sql, "AS")) next += 1;
            if (next >= tokens.len) return .not_plain;
            called = tokens[next].named(sql);
            if (called.len == 0 or !select_ends(text, next + 1)) return .not_plain;
        }
        // `max(u.id)` inside a query of `users u` is not of this table.
        if (qualifier != null and !eql_name(qualifier.?, called)) return .not_plain;
        return .{ .plain = .{ .column = column, .table = table } };
    }

    /// `max(a, b)` is the greater of two values, and reads no rows.
    fn arguments_many(text: *const Text, start: usize) bool {
        var depth: u32 = 0;
        for (text.tokens[start..]) |token| {
            if (symbol_is(token, text.sql, '(')) depth += 1;
            if (symbol_is(token, text.sql, ')')) {
                if (depth == 0) return false;
                depth -= 1;
            }
            if (depth == 0 and symbol_is(token, text.sql, ',')) return true;
        }
        return false;
    }

    /// The name at `next` when `symbol` is after it; `next` is then past
    /// both.
    fn name_before(text: *const Text, next: *usize, symbol: u8) ?[]const u8 {
        if (next.* + 1 >= text.tokens.len) return null;
        const name = text.tokens[next.*].named(text.sql);
        if (name.len == 0 or !symbol_is(text.tokens[next.* + 1], text.sql, symbol)) return null;
        next.* += 2;
        return name;
    }

    /// Past the FROM of the SELECT that the call ending at `start` is in
    /// the list of, perhaps inside another call: `coalesce(max(id), 0)`.
    fn from_after(text: *const Text, start: usize) ?usize {
        var depth: i32 = 0;
        for (text.tokens[start..], start..) |token, index| {
            if (symbol_is(token, text.sql, '(')) depth += 1;
            if (symbol_is(token, text.sql, ')')) depth -= 1;
            // Of a SELECT inside the list, which is in brackets.
            if (depth > 0) continue;
            if (token.kind != .word) continue;
            // The call was in an ORDER BY, or a HAVING.
            if (token.is(text.sql, "SELECT")) return null;
            if (token.is(text.sql, "FROM")) return index + 1;
        }
        return null;
    }

    fn select_ends(text: *const Text, index: usize) bool {
        if (index >= text.tokens.len) return true;
        const token = text.tokens[index];
        return symbol_is(token, text.sql, ')') or symbol_is(token, text.sql, ';');
    }
};

/// `name [(columns)] AS [NOT] [MATERIALIZED] (`: a WITH's own table.
fn table_expression_at(text: *const Text, index: usize) bool {
    const sql = text.sql;
    const tokens = text.tokens;
    if (index == 0) return false;
    const before = tokens[index - 1];
    if (!before.is(sql, "WITH") and !before.is(sql, "RECURSIVE") and
        !symbol_is(before, sql, ',')) return false;
    var at = index + 1;
    if (at < tokens.len and symbol_is(tokens[at], sql, '(')) {
        while (at < tokens.len and !symbol_is(tokens[at], sql, ')')) at += 1;
        at += 1;
    }
    if (at >= tokens.len or !tokens[at].is(sql, "AS")) return false;
    at += 1;
    if (at < tokens.len and tokens[at].is(sql, "NOT")) at += 1;
    if (at < tokens.len and tokens[at].is(sql, "MATERIALIZED")) at += 1;
    return at < tokens.len and symbol_is(tokens[at], sql, '(');
}

/// Whether what begins at `index` is a column a SELECT or a RETURNING
/// lists, and no table: no FROM is between them.
fn column_at(text: *const Text, index: usize) bool {
    var depth: u32 = 0;
    var at = index;
    while (at > 0) {
        at -= 1;
        const token = text.tokens[at];
        if (symbol_is(token, text.sql, ')')) depth += 1;
        if (symbol_is(token, text.sql, '(')) {
            // Inside a bracket of its own: a join's, or a call's.
            if (depth == 0) return false;
            depth -= 1;
        }
        if (depth > 0 or token.kind != .word) continue;
        if (token.is(text.sql, "FROM")) return false;
        for ([_][]const u8{ "SELECT", "RETURNING" }) |word| {
            if (token.is(text.sql, word)) return true;
        }
    }
    return false;
}

/// The bracket that the one at `close` closes.
fn group_begin(text: *const Text, close: usize) ?usize {
    assert(symbol_is(text.tokens[close], text.sql, ')'));
    var depth: u32 = 0;
    var index = close + 1;
    while (index > 0) {
        index -= 1;
        if (symbol_is(text.tokens[index], text.sql, ')')) depth += 1;
        if (symbol_is(text.tokens[index], text.sql, '(')) {
            depth -= 1;
            if (depth == 0) return index;
        }
    }
    return null;
}

fn text_of(arena: std.mem.Allocator, sql: []const u8) !Text {
    return .{ .sql = sql, .tokens = try annotation_migrations.tokens_of(arena, sql) };
}

/// Each number and text written in the SQL, once: what a parameter may be
/// found to be the same as (`exprCompareVariable` in SQLite).
fn values_add(
    arena: std.mem.Allocator,
    values: *std.ArrayListUnmanaged(Value),
    text: Text,
) !void {
    for (text.tokens, 0..) |token, index| {
        const written = token.slice(text.sql);
        const minus = index > 0 and symbol_is(text.tokens[index - 1], text.sql, '-');
        const value: Value = switch (token.kind) {
            .text => .{ .text = try std.mem.replaceOwned(
                u8,
                arena,
                written[1..@max(1, written.len - 1)],
                "''",
                "'",
            ) },
            .word => value: {
                if (token.is(text.sql, "TRUE")) break :value .{ .integer = 1 };
                if (token.is(text.sql, "FALSE")) break :value .{ .integer = 0 };
                if (!std.ascii.isDigit(written[0])) continue;
                // `?1` is a parameter.
                if (index > 0 and symbol_is(text.tokens[index - 1], text.sql, '?')) continue;
                if (std.fmt.parseInt(i64, written, 0)) |integer| {
                    break :value .{ .integer = if (minus) -integer else integer };
                } else |_| {}
                const real = std.fmt.parseFloat(f64, written) catch continue;
                break :value .{ .real = if (minus) -real else real };
            },
            .name, .symbol => continue,
        };
        const known = for (values.items) |other| {
            if (std.meta.activeTag(other) != std.meta.activeTag(value)) continue;
            const same = switch (value) {
                .null => unreachable,
                .integer => |integer| other.integer == integer,
                .real => |real| other.real == real,
                .text => |bytes| eql(other.text, bytes),
            };
            if (same) break true;
        } else false;
        if (!known) try values.append(arena, value);
    }
}

/// The schema's objects made again, without a row and with no ANALYZE.
fn copy_open(
    arena: std.mem.Allocator,
    schema: Database,
    order: enum { as_made, indexes_reversed },
) !Database {
    const database = try Database.open(.early);
    errdefer database.close();

    // As the server has it: a foreign key's child is searched for its rows.
    migrations.foreign_keys_set(database.db, true);
    // The plan of a trigger, and of a foreign key's `CASCADE`, too.
    const set = c.sqlite3_db_config(
        database.db,
        c.SQLITE_DBCONFIG_TRIGGER_EQP,
        @as(c_int, 1),
        @as(?*c_int, null),
    );
    assert(set == c.SQLITE_OK);

    const objects = "SELECT sql FROM sqlite_schema WHERE sql IS NOT NULL " ++
        "AND name NOT LIKE 'sqlite!_%' ESCAPE '!' ";
    const queries: [3][]const u8 = .{
        objects ++ "AND type = 'table' ORDER BY rowid",
        switch (order) {
            .as_made => objects ++ "AND type = 'index' ORDER BY rowid",
            .indexes_reversed => objects ++ "AND type = 'index' ORDER BY rowid DESC",
        },
        objects ++ "AND type IN ('view', 'trigger') ORDER BY rowid",
    };
    for (queries) |sql| {
        for (try annotation_migrations.query(arena, schema, sql, &.{})) |row| {
            const statement = try arena.dupeZ(u8, row[0]);
            const code = c.sqlite3_exec(database.db, statement.ptr, null, null, null);
            // SQLite wrote it out itself, of an object it had made.
            if (code != c.SQLITE_OK) return error.AuditSchemaRefused;
        }
    }
    return database;
}

fn tables_read(arena: std.mem.Allocator, schema: Database) ![]const Table {
    const rows = try annotation_migrations.query(arena, schema, "SELECT l.name, " ++
        "coalesce((SELECT max(i.name) FROM pragma_table_info(l.name) AS i WHERE i.pk > 0 " ++
        "HAVING count(*) = 1 AND NOT l.wr AND NOT EXISTS (SELECT 1 FROM " ++
        "pragma_index_list(l.name) AS x WHERE x.origin = 'pk')), 'rowid') " ++
        "FROM pragma_table_list AS l WHERE l.schema = 'main' AND l.type = 'table' " ++
        "AND l.name NOT LIKE 'sqlite!_%' ESCAPE '!' ORDER BY l.name", &.{});
    const tables = try arena.alloc(Table, rows.len);
    for (rows, tables) |row, *table| {
        const columns = try annotation_migrations.query(arena, schema, "SELECT name FROM " ++
            "pragma_table_xinfo(?1) ORDER BY cid", &.{row[0]});
        const names = try arena.alloc([]const u8, columns.len);
        for (columns, names) |column, *name| name.* = column[0];
        table.* = .{
            .name = row[0],
            .rowid = row[1],
            .columns = names,
            .indexes = try indexes_read(arena, schema, row[0], row[1]),
        };
    }
    return tables;
}

fn indexes_read(
    arena: std.mem.Allocator,
    schema: Database,
    table: []const u8,
    rowid: []const u8,
) ![]const Index {
    const rows = try annotation_migrations.query(arena, schema, "SELECT l.name, l.origin, " ++
        "CASE WHEN l.partial THEN m.sql ELSE '' END FROM pragma_index_list(?1) AS l " ++
        "JOIN sqlite_schema AS m ON m.type = 'index' AND m.name = l.name " ++
        // A table WITHOUT ROWID is its primary key: that has no row here.
        "UNION ALL SELECT l.name, l.origin, '' FROM pragma_index_list(?1) AS l WHERE NOT " ++
        "EXISTS (SELECT 1 FROM sqlite_schema AS m WHERE m.type = 'index' AND m.name = l.name) " ++
        "ORDER BY 1", &.{table});
    const indexes = try arena.alloc(Index, rows.len);
    for (rows, indexes) |row, *index| {
        const columns = try annotation_migrations.query(arena, schema, "SELECT CASE cid " ++
            "WHEN -1 THEN 'rowid' WHEN -2 THEN '<expr>' ELSE name END, key, cid = -1 " ++
            "FROM pragma_index_xinfo(?1) ORDER BY seqno", &.{row[0]});
        const columns_read = try arena.alloc(Column, columns.len);
        for (columns, columns_read) |column, *found| {
            found.* = .{
                .said = column[0],
                .name = if (eql(column[2], "1")) rowid else column[0],
                .added = eql(column[1], "0"),
            };
        }
        index.* = .{
            .name = row[0],
            .columns = columns_read,
            .where = if (row[2].len == 0) null else try where_of(arena, row[2]),
            .primary_key = eql(row[1], "pk"),
        };
    }
    return indexes;
}

/// The condition of a partial index: past the `WHERE` after its columns.
fn where_of(arena: std.mem.Allocator, sql: []const u8) ![]const u8 {
    const text = try text_of(arena, sql);
    var depth: u32 = 0;
    for (text.tokens, 0..) |token, index| {
        if (symbol_is(token, sql, '(')) depth += 1;
        if (symbol_is(token, sql, ')')) depth -= 1;
        if (depth == 0 and token.kind == .word and token.is(sql, "WHERE")) {
            return annotation_audit.tokens_text(arena, sql, text.tokens[index + 1 ..]);
        }
    }
    unreachable; // SQLite says it is partial.
}

// =====================================================================
// SQLite's plan
// =====================================================================

const PlanError = error{ PlanRefused, OutOfMemory };

/// The steps of the plan, in SQLite's words and order, with `values` given
/// to the parameters `numbers`.
pub fn steps_of(
    arena: std.mem.Allocator,
    database: Database,
    explain: []const u8,
    numbers: []const u32,
    values: []const Value,
) PlanError![]const []const u8 {
    assert(numbers.len == values.len);
    const stmt = try prepare(database, explain);
    defer _ = c.sqlite3_finalize(stmt);

    for (numbers, values) |number, value| {
        const at: c_int = @intCast(number);
        const code = switch (value) {
            .null => c.sqlite3_bind_null(stmt, at),
            .integer => |integer| c.sqlite3_bind_int64(stmt, at, integer),
            .real => |real| c.sqlite3_bind_double(stmt, at, real),
            // It outlives the statement.
            .text => |text| c.sqlite3_bind_text(stmt, at, text.ptr, @intCast(text.len), null),
        };
        assert(code == c.SQLITE_OK);
    }
    var steps: std.ArrayListUnmanaged([]const u8) = .empty;
    while (true) switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {
            const text: [*]const u8 = c.sqlite3_column_text(stmt, 3) orelse {
                // Where the program of a foreign key's `CASCADE` begins,
                // which has no name as a trigger's has. A step is at 1 or
                // past it.
                if (c.sqlite3_column_int(stmt, 0) != 0) return error.PlanRefused;
                continue;
            };
            const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            try steps.append(arena, try arena.dupe(u8, text[0..size]));
        },
        c.SQLITE_DONE => return steps.items,
        else => return error.PlanRefused,
    };
}

fn prepare(database: Database, explain: []const u8) PlanError!*c.sqlite3_stmt {
    var stmt: ?*c.sqlite3_stmt = null;
    const size: c_int = @intCast(explain.len);
    const code = c.sqlite3_prepare_v2(database.db, explain.ptr, size, &stmt, null);
    if (code != c.SQLITE_OK) return error.PlanRefused;
    return stmt orelse error.PlanRefused;
}

/// The parameters whose values SQLite plans by. It plans such a statement
/// again when one is given, and says so before: the statement is expired.
/// It keeps one mark for every parameter from the 32nd on, so of those it
/// may say one too many.
fn dependents_of(
    arena: std.mem.Allocator,
    database: Database,
    explain: []const u8,
) PlanError![]const u32 {
    var found: std.ArrayListUnmanaged(u32) = .empty;
    var number: u32 = 1;
    while (true) : (number += 1) {
        const stmt = try prepare(database, explain);
        defer _ = c.sqlite3_finalize(stmt);

        if (number > c.sqlite3_bind_parameter_count(stmt)) return found.items;
        assert(c.sqlite3_expired(stmt) == 0);
        assert(c.sqlite3_bind_null(stmt, @intCast(number)) == c.SQLITE_OK);
        if (c.sqlite3_expired(stmt) != 0) try found.append(arena, number);
    }
}

// =====================================================================
// SQLite's words
// =====================================================================

/// A step that says how others belong together, or that names what the
/// query made: what they read is said by steps of their own.
fn step_heading(step: []const u8) bool {
    for ([_][]const u8{
        "COMPOUND QUERY",    "LEFT-MOST SUBQUERY", "UNION ALL",           "LEFT",
        "RIGHT",             "SETUP",              "MULTI-INDEX OR",      "RECURSIVE STEP",
        "SCAN CONSTANT ROW", "MERGE (UNION)",      "CREATE BLOOM FILTER", "MERGE (UNION ALL)",
        "MERGE (EXCEPT)",    "MERGE (INTERSECT)",
    }) |whole| {
        if (eql(step, whole)) return true;
    }
    // Then a number, and `SCAN 3 CONSTANT ROWS`.
    for ([_][2][]const u8{
        .{ "INDEX ", "" },
        .{ "SCALAR SUBQUERY ", "" },
        .{ "CORRELATED SCALAR SUBQUERY ", "" },
        .{ "LIST SUBQUERY ", "" },
        .{ "CORRELATED LIST SUBQUERY ", "" },
        .{ "REUSE SUBQUERY ", "" },
        .{ "REUSE LIST SUBQUERY ", "" },
        .{ "SCAN ", " CONSTANT ROWS" },
        .{ "SCAN ", " CONSTANT ROW" },
    }) |around| {
        if (!std.mem.startsWith(u8, step, around[0])) continue;
        if (!std.mem.endsWith(u8, step, around[1])) continue;
        const number = step[around[0].len..@max(around[0].len, step.len - around[1].len)];
        if (number.len == 0) continue;
        for (number) |byte| {
            if (!std.ascii.isDigit(byte)) break;
        } else return true;
    }
    // Then a name. A `RIGHT-JOIN` reads its table again, which is a step.
    // A Bloom filter is of rows another step reads.
    for ([_][]const u8{
        "CO-ROUTINE ", "MATERIALIZE ", "RIGHT-JOIN ", "BLOOM FILTER ON ", "-- ",
    }) |start| {
        if (std.mem.startsWith(u8, step, start)) return true;
    }
    return false;
}

const sorts_order_by = "sorts for ORDER BY";

/// The operator of `MERGE (UNION)`: two sorted sides read as one.
fn merge_operator(step: []const u8) ?[]const u8 {
    for ([_][]const u8{ "UNION", "EXCEPT", "INTERSECT" }) |operator| {
        if (std.mem.startsWith(u8, step, "MERGE (") and
            std.mem.endsWith(u8, step, ")") and
            eql(step["MERGE (".len .. step.len - 1], operator)) return operator;
    }
    return null;
}

/// `USE TEMP B-TREE FOR ORDER BY`: the rows found are kept and sorted
/// before the first is answered. Null for a step that sorts nothing.
fn sort_read(arena: std.mem.Allocator, step: []const u8) !?[]const u8 {
    const start = "USE TEMP B-TREE FOR ";
    if (!std.mem.startsWith(u8, step, start)) return null;
    const what = step[start.len..];
    for ([_][]const u8{ "ORDER BY", "GROUP BY", "DISTINCT" }) |known| {
        if (eql(what, known)) return try line_make(arena, "sorts for {s}", .{known});
    }
    if (eql(what, "LAST TERM OF ORDER BY")) return "sorts for the last term of ORDER BY";
    const last = "LAST ";
    const terms = " TERMS OF ORDER BY";
    if (std.mem.startsWith(u8, what, last) and std.mem.endsWith(u8, what, terms)) {
        const number = std.fmt.parseInt(u32, what[last.len .. what.len - terms.len], 10) catch
            return error.StepUnknown;
        return try line_make(arena, "sorts for the last {d} terms of ORDER BY", .{number});
    }
    // `count(DISTINCT)`, `group_concat(ORDER BY)`: a function's name first.
    if (std.mem.endsWith(u8, what, "(DISTINCT)") or std.mem.endsWith(u8, what, "(ORDER BY)")) {
        return try line_make(arena, "sorts for {s}", .{what});
    }
    return error.StepUnknown;
}

/// What a step does with a table. `way` is what it says after `USING`.
fn way_read(
    arena: std.mem.Allocator,
    table: *const Table,
    way: []const u8,
    search: bool,
) ![]const u8 {
    // `SEARCH` without a way is a `max` or a `min` that has none
    // (`reads_one_row` has taken those the first row answers).
    if (way.len == 0) return line_make(arena, "reads all of {s}", .{table.name});

    for ([_][]const u8{
        "AUTOMATIC COVERING INDEX ", "AUTOMATIC PARTIAL COVERING INDEX ",
    }) |start| {
        if (!std.mem.startsWith(u8, way, start)) continue;
        const terms = try terms_split(arena, way[start.len..]);
        var columns: std.ArrayListUnmanaged(Column) = .empty;
        for (terms) |term| {
            if (term.columns.len != 1 or term.operator != '=') return error.StepUnknown;
            const known = for (table.columns) |column| {
                if (eql(column, term.columns[0])) break true;
            } else false;
            if (!known) return error.StepUnknown;
            try columns.append(arena, .{
                .said = term.columns[0],
                .name = term.columns[0],
                .added = false,
            });
        }
        return line_make(arena, "reads all of {s}, to make an index by {s} for this query alone", .{
            table.name, try columns_text(arena, table, columns.items),
        });
    }

    const rowid = "INTEGER PRIMARY KEY ";
    if (std.mem.startsWith(u8, way, rowid)) {
        const key: Index = .{
            .name = "",
            .columns = &.{.{ .said = "rowid", .name = table.rowid, .added = false }},
            .where = null,
            .primary_key = true,
        };
        return terms_line(arena, table, &key, way[rowid.len..]);
    }
    const own_key = "PRIMARY KEY";
    if (std.mem.startsWith(u8, way, own_key)) {
        for (table.indexes) |*index| {
            if (!index.primary_key) continue;
            return index_line(arena, table, index, way[own_key.len..], search);
        }
        return error.StepUnknown;
    }
    const covering = "COVERING ";
    var rest = way;
    if (std.mem.startsWith(u8, rest, covering)) rest = rest[covering.len..];
    const named = "INDEX ";
    if (!std.mem.startsWith(u8, rest, named)) return error.StepUnknown;
    rest = rest[named.len..];
    for (table.indexes) |*index| {
        if (!std.mem.startsWith(u8, rest, index.name)) continue;
        const terms = rest[index.name.len..];
        if (terms.len > 0 and !std.mem.startsWith(u8, terms, " (")) continue;
        return index_line(arena, table, index, terms, search);
    }
    return error.StepUnknown;
}

fn index_line(
    arena: std.mem.Allocator,
    table: *const Table,
    index: *const Index,
    terms: []const u8,
    search: bool,
) ![]const u8 {
    if (terms.len > 0) {
        if (terms[0] != ' ') return error.StepUnknown;
        return terms_line(arena, table, index, terms[1..]);
    }
    const where = try where_text(arena, index);
    if (!search) return line_make(arena, "reads all of {s}{s}", .{ table.name, where });
    // A `max` or a `min` that `reads_one_row` did not take: read from an
    // end of the index, until a row fits or to the other end.
    var own: usize = 0;
    while (own < index.columns.len and !index.columns[own].added) own += 1;
    return line_make(arena, "reads all of {s}{s}, in the order of {s}", .{
        table.name, where, try columns_text(arena, table, index.columns[0..own]),
    });
}

/// A condition as a plan says it: `a=?`, or `(a,b)>(?,?)`.
const Term = struct { columns: []const []const u8, operator: u8 };

/// `(a=? AND b>?)` in its terms.
fn terms_split(arena: std.mem.Allocator, text: []const u8) ![]const Term {
    if (text.len < 2 or text[0] != '(' or text[text.len - 1] != ')') return error.StepUnknown;
    var terms: std.ArrayListUnmanaged(Term) = .empty;
    var parts = std.mem.splitSequence(u8, text[1 .. text.len - 1], " AND ");
    while (parts.next()) |part| {
        const at = std.mem.lastIndexOfAny(u8, part, "=<>") orelse return error.StepUnknown;
        const operator = part[at];
        var left = part[0..at];
        var right = part[at + 1 ..];
        if (!eql(right, "?")) {
            // `ANY(a)`, which only ANALYZE's counts lead to, ends here too.
            for ([_]*[]const u8{ &left, &right }) |side| {
                if (side.len < 2 or side.*[0] != '(' or side.*[side.len - 1] != ')') {
                    return error.StepUnknown;
                }
                side.* = side.*[1 .. side.len - 1];
            }
        }
        var columns: std.ArrayListUnmanaged([]const u8) = .empty;
        var names = std.mem.splitScalar(u8, left, ',');
        while (names.next()) |name| try columns.append(arena, name);
        var values = std.mem.splitScalar(u8, right, ',');
        var count: usize = 0;
        while (values.next()) |value| : (count += 1) {
            if (!eql(value, "?")) return error.StepUnknown;
        }
        if (count != columns.items.len) return error.StepUnknown;
        try terms.append(arena, .{ .columns = columns.items, .operator = operator });
    }
    return terms.items;
}

/// The terms of a search are the index's first columns, in order: those
/// that are to be equal, and then what the next are to be between.
fn terms_line(
    arena: std.mem.Allocator,
    table: *const Table,
    index: *const Index,
    text: []const u8,
) ![]const u8 {
    const terms = try terms_split(arena, text);
    var equal: usize = 0;
    var range: usize = 0;
    for (terms) |term| {
        if (term.operator == '=') {
            if (range > 0 or term.columns.len != 1) return error.StepUnknown;
        }
        if (equal + term.columns.len > index.columns.len) return error.StepUnknown;
        for (term.columns, index.columns[equal..][0..term.columns.len]) |name, column| {
            if (!eql(name, column.said)) return error.StepUnknown;
        }
        // The two ends of a range may be of a different length.
        if (term.operator == '=') equal += 1 else range = @max(range, term.columns.len);
    }
    if (equal + range == 0) return error.StepUnknown;
    const between = index.columns[equal..][0..range];
    return found_line(arena, table, index, index.columns[0..equal], between);
}

fn found_line(
    arena: std.mem.Allocator,
    table: *const Table,
    index: *const Index,
    equal: []const Column,
    range: []const Column,
) ![]const u8 {
    assert(equal.len + range.len > 0);
    return line_make(arena, "finds by {s}{s}{s}{s}", .{
        try columns_text(arena, table, equal),
        if (range.len == 0) "" else if (equal.len == 0) "a range of " else ", and a range of ",
        try columns_text(arena, table, range),
        try where_text(arena, index),
    });
}

fn where_text(arena: std.mem.Allocator, index: *const Index) ![]const u8 {
    const where = index.where orelse return "";
    return std.mem.concat(arena, u8, &.{ " where ", where });
}

/// `orders.user_id, orders.at`.
fn columns_text(
    arena: std.mem.Allocator,
    table: *const Table,
    columns: []const Column,
) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    for (columns, 0..) |column, index| {
        if (index > 0) try text.appendSlice(arena, ", ");
        try text.writer(arena).print("{s}.{s}", .{ table.name, column.name });
    }
    return text.items;
}

fn line_make(
    arena: std.mem.Allocator,
    comptime format: []const u8,
    arguments: anytype,
) ![]const u8 {
    return std.fmt.allocPrint(arena, format, arguments);
}

fn one_line(arena: std.mem.Allocator, line: []const u8) ![]const []const u8 {
    return arena.dupe([]const u8, &.{line});
}

/// The same facts. Which of two tables is read first may differ. Each
/// list has a fact once.
fn lines_same(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a) |line| {
        for (b) |other| {
            if (eql(line, other)) break;
        } else return false;
    }
    return true;
}
