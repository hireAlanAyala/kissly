//! What the tests of `tiger-web check` reached, for the list an auditor
//! reads (`check_audit_list.zig`): collected from each test that passed
//! (`test_passed`), out of what its server left, before its files go.
//!
//! - A status: the answer on record of an operation the test ran.
//! - An `assert`: the handlers' processes write the place of each that ran
//!   to a file of their own (`packages/ts/src/assert.ts`).
//! - A worker's `given`: the test's own text.
//! - A step: the test's log is replayed, entry by entry, into a database
//!   of this file's own, and the columns whose `CHECK` lists their values
//!   are read before and after each. So a step is the net change of one
//!   commit, whatever SQL made it (an upsert, a trigger, a cascade), and
//!   the action is the entry's. At the end that database must hold what
//!   the test's own does: a replay that went another way is an error of
//!   ours, never a line of the list.

const std = @import("std");
const assert = std.debug.assert;

const App = @import("app.zig");
const audit_facts = @import("audit_facts.zig");
const check_audit_list = @import("check_audit_list.zig");
const check_notes = @import("check_notes.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const project_shapes = @import("framework/project.zig");
const protocol = @import("framework/protocol.zig");
const sim_records = @import("sim_records.zig");
const sqlite = @import("framework/sqlite.zig");

const c = sqlite.c;
const Facts = audit_facts.Facts;
const Seen = check_audit_list.Seen;
const Step = check_audit_list.Step;
const Tests = check_audit_list.Tests;
const Value = check_audit_list.Value;

/// The files the handlers' processes write, in the folder of the runs:
/// this and the process's number.
pub const asserts_seen_prefix = "asserts.";

/// The most bytes of one of them. What it bounds: what is read into
/// memory. Why this number: a place is written once by a process, and has
/// a file's name and two numbers; an application met has tens of them.
/// More is an error: something else writes the file.
const asserts_seen_size_max = 1024 * 1024;

pub const Audit = struct {
    /// The run's: what is collected outlives each test.
    arena: std.mem.Allocator,
    facts: *const Facts,
    seen: Seen,

    pub fn init(arena: std.mem.Allocator, facts: *const Facts) !Audit {
        const asserts = try arena.alloc(Tests, facts.asserts.len);
        @memset(asserts, .{});
        return .{ .arena = arena, .facts = facts, .seen = .{ .asserts = asserts } };
    }

    /// A test that passed, whose database is still at `db`. `scratch` is
    /// the test's own memory.
    pub fn test_passed(
        audit: *Audit,
        scratch: std.mem.Allocator,
        file: *const check_notes.File,
        db: [:0]const u8,
        result: *const check_run.Result,
    ) !void {
        assert(result.failure == null);
        assert(result.steps.len == file.written.steps.len);
        for (file.written.steps, result.steps) |*step, *played| {
            const name = name_of(file, step);
            for (played.operations) |*operation| {
                if (operation.answer != .status) continue;
                try audit.reached(&audit.seen.statuses, name, &.{
                    operation.action, " ", operation.answer.status,
                });
            }
            if (step.action != .worker_end) continue;
            const end = &step.action.worker_end;
            if (end.given != null) try audit.reached(&audit.seen.given, name, &.{end.worker.text});
        }
        try audit.steps_replay(scratch, file, db, result);
    }

    /// Who is named for what a step reached: its test, or the list it is
    /// a step of. A rule that every test passes on its way in is then
    /// said to be tested by the list, once, beside the tests that wrote
    /// its steps out; and one that only a list reaches is seen to be.
    fn name_of(file: *const check_notes.File, step: *const check_steps.Step) []const u8 {
        const played = step.played orelse return std.fs.path.basename(file.path);
        return std.fs.path.basename(played.path);
    }

    fn reached(
        audit: *Audit,
        map: *std.StringHashMapUnmanaged(Tests),
        name: []const u8,
        key: []const []const u8,
    ) !void {
        const entry = try map.getOrPut(audit.arena, try std.mem.concat(audit.arena, u8, key));
        if (!entry.found_existing) entry.value_ptr.* = .{};
        entry.value_ptr.add(name);
    }

    // =================================================================
    // The asserts that ran
    // =================================================================

    /// Take what the handlers' processes of the test `name` wrote in
    /// `runs`: every file there but those of the processes in `ahead`,
    /// started for tests that are to come.
    pub fn asserts_take(
        audit: *Audit,
        scratch: std.mem.Allocator,
        name: []const u8,
        runs: []const u8,
        ahead: []const std.posix.pid_t,
    ) !void {
        var dir = try std.fs.cwd().openDir(runs, .{ .iterate = true });
        defer dir.close();

        var names: std.ArrayListUnmanaged([]const u8) = .empty;
        var entries = dir.iterate();
        next: while (try entries.next()) |entry| {
            if (!std.mem.startsWith(u8, entry.name, asserts_seen_prefix)) continue;
            const number = entry.name[asserts_seen_prefix.len..];
            const process = std.fmt.parseInt(std.posix.pid_t, number, 10) catch continue;
            for (ahead) |other| if (other == process) continue :next;
            try names.append(scratch, try scratch.dupe(u8, entry.name));
        }
        for (names.items) |path| {
            const text = try dir.readFileAlloc(scratch, path, asserts_seen_size_max);
            var lines = std.mem.tokenizeScalar(u8, text, '\n');
            while (lines.next()) |line| try audit.assert_ran(name, line);
            try dir.deleteFile(path);
        }
    }

    /// `line` is `src/buy.ts:14:3`.
    fn assert_ran(audit: *Audit, name: []const u8, line: []const u8) !void {
        const column_at = std.mem.lastIndexOfScalar(u8, line, ':') orelse return error.PlaceNotRead;
        const line_at = std.mem.lastIndexOfScalar(u8, line[0..column_at], ':') orelse
            return error.PlaceNotRead;
        const path = line[0..line_at];
        const row = std.fmt.parseInt(u32, line[line_at + 1 .. column_at], 10) catch
            return error.PlaceNotRead;
        const column = std.fmt.parseInt(u32, line[column_at + 1 ..], 10) catch
            return error.PlaceNotRead;
        const index = assert_at(audit.facts, path, row, column) orelse {
            const entry = try audit.seen.asserts_unlisted.getOrPut(audit.arena, path);
            if (!entry.found_existing) entry.key_ptr.* = try audit.arena.dupe(u8, path);
            return;
        };
        audit.seen.asserts[index].add(name);
    }

    // =================================================================
    // The steps the rows took
    // =================================================================

    fn steps_replay(
        audit: *Audit,
        scratch: std.mem.Allocator,
        file: *const check_notes.File,
        db: [:0]const u8,
        result: *const check_run.Result,
    ) !void {
        const log_path = try std.mem.concat(scratch, u8, &.{ db, ".wal" });
        const log = try std.fs.cwd().readFileAlloc(scratch, log_path, std.math.maxInt(usize));
        // What a server that stops writes, of the workers it ends, is no
        // step of the test's: replayed, and not said.
        const played = result.steps[result.steps.len - 1].log_end;
        if (log.len < played) return error.LogCutShort;

        // A plain connection to the test's own: it may ask for the tables'
        // keys, which a server's storage refuses.
        var own: ?*c.sqlite3 = null;
        defer _ = c.sqlite3_close(own);

        if (c.sqlite3_open_v2(db.ptr, &own, c.SQLITE_OPEN_READWRITE, null) != c.SQLITE_OK) {
            return error.TableNotRead;
        }
        const queries = try queries_of(scratch, audit.facts, own.?);

        var storage = try App.Storage.init(":memory:");
        defer storage.deinit();

        const tables = try tables_open(scratch, queries, storage.db);
        defer for (tables) |*table| table.deinit();

        for (tables) |*table| _ = try table.read();
        // The step whose entry is replayed, which only goes on.
        var step: usize = 0;
        var entries: sim_records.Entries = .{ .bytes = log[result.log_start..] };
        while (entries.next()) |entry| {
            if (entry.header.write_count == 0) continue;
            const commits = storage.commits.counter;
            try entry_replay(&storage, &entry);
            const shown = result.log_start + entries.at <= played;
            if (shown) while (result.steps[step].log_end < result.log_start + entries.at) {
                step += 1;
            };
            const name = name_of(file, &file.written.steps[step]);
            const action = action_name(entry.header.operation) orelse return error.LogNotReplayed;
            for (tables) |*table| {
                // Only what the commit wrote is read again.
                const bit = @ctz(storage.table_names.bit(table.query.table));
                if (storage.commits.written_at[bit] <= commits) continue;
                const before = try table.read();
                if (shown) try audit.steps_add(table, &before, name, action);
            }
        }
        const tables_own = try tables_open(scratch, queries, own.?);
        defer for (tables_own) |*table| table.deinit();

        try same_check(tables_own, tables);
    }

    /// The steps between `before` and what `table` holds now.
    fn steps_add(
        audit: *Audit,
        table: *const Table,
        before: *const Rows,
        name: []const u8,
        action: []const u8,
    ) !void {
        for (table.rows.keys(), table.rows.values()) |key, values| {
            const values_before = before.get(key);
            for (table.query.columns, values, 0..) |column, to, index| {
                const from = if (values_before) |found| found[index] else .absent;
                if (!from.eql(to)) try audit.step_add(column, from, to, name, action);
            }
        }
        for (before.keys(), before.values()) |key, values| {
            if (table.rows.contains(key)) continue;
            for (table.query.columns, values) |column, from| {
                try audit.step_add(column, from, .absent, name, action);
            }
        }
    }

    fn step_add(
        audit: *Audit,
        column: u32,
        from: Value,
        to: Value,
        name: []const u8,
        action: []const u8,
    ) !void {
        assert(!from.eql(to));
        for (audit.seen.steps.items) |*step| {
            if (step.column != column or !std.mem.eql(u8, step.action, action)) continue;
            if (step.from.eql(from) and step.to.eql(to)) return step.tests.add(name);
        }
        var step: Step = .{
            .column = column,
            .from = try value_keep(audit.arena, from),
            .to = try value_keep(audit.arena, to),
            // A name of the program's own.
            .action = action,
        };
        step.tests.add(name);
        try audit.seen.steps.append(audit.arena, step);
    }
};

/// The place in `facts.asserts` of the one at a line, as V8 says it: the
/// column too when the line has several.
fn assert_at(facts: *const Facts, file: []const u8, line: u32, column: u32) ?usize {
    var found: ?usize = null;
    for (facts.asserts, 0..) |*other, index| {
        if (other.line != line or !std.mem.eql(u8, other.file, file)) continue;
        if (other.column == column) return index;
        // The build's copy may have moved it along its line.
        if (found != null) return null;
        found = index;
    }
    return found;
}

fn action_name(value: protocol.OperationValue) ?[]const u8 {
    // A project may have hundreds, each looked at.
    @setEvalBranchQuota(project_shapes.branches_max);
    const operation = std.meta.intToEnum(App.Operation, value) catch return null;
    return @tagName(operation);
}

fn value_keep(arena: std.mem.Allocator, value: Value) !Value {
    return switch (value) {
        .absent, .null => value,
        .text => |text| .{ .text = try arena.dupe(u8, text) },
    };
}

/// The entry's writes, in a transaction of their own, as the server
/// committed them. Not the end of a user's sessions it may hold: that is
/// the server's own table.
fn entry_replay(storage: *App.Storage, entry: *const sim_records.Entries.Entry) !void {
    storage.begin();
    var writes = sim_records.Writes.of(entry);
    while (writes.next()) |found| {
        if (storage.execute_raw(found.sql, found.params, found.params_count)) continue;
        storage.rollback();
        return error.LogNotReplayed;
    }
    storage.commit();
}

/// By the row's key, its values of the watched columns.
const Rows = std.StringArrayHashMapUnmanaged([]const Value);

/// What is read of a table with columns whose steps are looked at.
const Query = struct {
    table: []const u8,
    /// Their places in `Facts.columns`.
    columns: []const u32,
    sql: [:0]const u8,
};

/// Such a table, in one database.
const Table = struct {
    query: *const Query,
    stmt: *c.sqlite3_stmt,
    rows: Rows = .empty,
    /// The memory of `rows`, and of those before it.
    arenas: [2]std.heap.ArenaAllocator,

    fn deinit(table: *Table) void {
        _ = c.sqlite3_finalize(table.stmt);
        for (&table.arenas) |*arena| arena.deinit();
    }

    /// Reads the table again. What it held before is returned, until the
    /// next read.
    fn read(table: *Table) !Rows {
        std.mem.swap(std.heap.ArenaAllocator, &table.arenas[0], &table.arenas[1]);
        _ = table.arenas[0].reset(.retain_capacity);
        const arena = table.arenas[0].allocator();
        const before = table.rows;
        table.rows = .empty;
        while (true) switch (c.sqlite3_step(table.stmt)) {
            c.SQLITE_ROW => {
                const values = try arena.alloc(Value, table.query.columns.len);
                for (values, 1..) |*value, column| {
                    value.* = if (try text_of(arena, table.stmt, @intCast(column))) |text|
                        .{ .text = text }
                    else
                        .null;
                }
                const key = (try text_of(arena, table.stmt, 0)).?;
                const entry = try table.rows.getOrPut(arena, key);
                if (entry.found_existing) return error.RowsAlike;
                entry.value_ptr.* = values;
            },
            c.SQLITE_DONE => break,
            else => return error.TableNotRead,
        };
        if (c.sqlite3_reset(table.stmt) != c.SQLITE_OK) return error.TableNotRead;
        return before;
    }
};

/// The column's text, copied; null for a NULL.
fn text_of(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt, column: c_int) !?[]const u8 {
    if (c.sqlite3_column_type(stmt, column) == c.SQLITE_NULL) return null;
    const text = c.sqlite3_column_text(stmt, column) orelse return error.OutOfMemory;
    return try arena.dupe(u8, text[0..@intCast(c.sqlite3_column_bytes(stmt, column))]);
}

fn queries_of(arena: std.mem.Allocator, facts: *const Facts, db: *c.sqlite3) ![]const Query {
    var queries: std.ArrayListUnmanaged(Query) = .empty;
    // The columns of a table follow each other.
    var index: usize = 0;
    while (index < facts.columns.len) {
        const table = facts.columns[index].table;
        var columns: std.ArrayListUnmanaged(u32) = .empty;
        while (index < facts.columns.len) : (index += 1) {
            if (!std.mem.eql(u8, facts.columns[index].table, table)) break;
            if (facts.columns[index].values == null) continue;
            try columns.append(arena, @intCast(index));
        }
        if (columns.items.len == 0) continue;
        try queries.append(arena, .{
            .table = table,
            .columns = columns.items,
            .sql = try rows_sql(arena, facts, db, table, columns.items),
        });
    }
    return queries.items;
}

fn tables_open(arena: std.mem.Allocator, queries: []const Query, db: *c.sqlite3) ![]Table {
    var tables: std.ArrayListUnmanaged(Table) = .empty;
    errdefer for (tables.items) |*table| table.deinit();

    for (queries) |*query| {
        try tables.ensureUnusedCapacity(arena, 1);
        tables.appendAssumeCapacity(.{
            .query = query,
            .stmt = try prepare(db, query.sql),
            .arenas = .{
                std.heap.ArenaAllocator.init(std.heap.page_allocator),
                std.heap.ArenaAllocator.init(std.heap.page_allocator),
            },
        });
    }
    return tables.items;
}

/// A row's key, then its watched columns. The key is its primary key, so
/// that a row written in place of itself (`INSERT OR REPLACE`) is one row;
/// SQLite's own number for a row of a table with none, or with a NULL in
/// it, which SQLite takes for two rows alike.
fn rows_sql(
    arena: std.mem.Allocator,
    facts: *const Facts,
    db: *c.sqlite3,
    table: []const u8,
    columns: []const u32,
) ![:0]const u8 {
    var quoted: std.ArrayListUnmanaged(u8) = .empty;
    var nulls: std.ArrayListUnmanaged(u8) = .empty;
    const stmt = try prepare(db, "SELECT i.name, l.wr FROM pragma_table_info(?1) AS i " ++
        "JOIN pragma_table_list(?1) AS l WHERE i.pk > 0 AND l.schema = 'main' ORDER BY i.pk");
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_bind_text(stmt, 1, table.ptr, @intCast(table.len), null) != c.SQLITE_OK) {
        return error.TableNotRead;
    }
    var rowid = true;
    while (true) switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {
            const name = try name_quoted(arena, (try text_of(arena, stmt, 0)).?);
            rowid = c.sqlite3_column_int(stmt, 1) == 0;
            const first = quoted.items.len == 0;
            const between = if (first) "" else " || ',' || ";
            try quoted.writer(arena).print("{s}quote({s})", .{ between, name });
            try nulls.writer(arena).print("{s}{s} IS NULL", .{ if (first) "" else " OR ", name });
        },
        c.SQLITE_DONE => break,
        else => return error.TableNotRead,
    };
    var sql: std.ArrayListUnmanaged(u8) = .empty;
    const writer = sql.writer(arena);
    if (quoted.items.len == 0) {
        try writer.writeAll("SELECT rowid");
    } else if (rowid) {
        try writer.print("SELECT CASE WHEN {s} THEN 'rowid ' || rowid ELSE {s} END", .{
            nulls.items, quoted.items,
        });
    } else {
        try writer.print("SELECT {s}", .{quoted.items});
    }
    for (columns) |column| {
        try writer.print(", {s}", .{try name_quoted(arena, facts.columns[column].name)});
    }
    try writer.print(" FROM {s}", .{try name_quoted(arena, table)});
    return try sql.toOwnedSliceSentinel(arena, 0);
}

fn name_quoted(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    const doubled = try std.mem.replaceOwned(u8, arena, name, "\"", "\"\"");
    return std.fmt.allocPrint(arena, "\"{s}\"", .{doubled});
}

fn prepare(db: *c.sqlite3, sql: [:0]const u8) !*c.sqlite3_stmt {
    var stmt: ?*c.sqlite3_stmt = null;
    const code = c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &stmt, null);
    if (code != c.SQLITE_OK) return error.TableNotRead;
    return stmt.?;
}

/// Pair: the test's own database holds what the replayed one does.
fn same_check(own: []Table, replayed: []const Table) !void {
    assert(own.len == replayed.len);
    for (own, replayed) |*table, *other| {
        _ = try table.read();
        if (table.rows.count() != other.rows.count()) return error.LogNotReplayed;
        for (table.rows.keys(), table.rows.values()) |key, values| {
            const values_other = other.rows.get(key) orelse return error.LogNotReplayed;
            for (values, values_other) |a, b| {
                if (!a.eql(b)) return error.LogNotReplayed;
            }
        }
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_execute(db: *c.sqlite3, sql: [:0]const u8) !void {
    if (c.sqlite3_exec(db, sql.ptr, null, null, null) == c.SQLITE_OK) return;
    std.debug.print("{s}\n", .{sqlite.error_message(db)});
    return error.TestSqlRefused;
}

/// Each table's `s` is watched, and no other column.
fn test_facts(comptime tables: []const []const u8) Facts {
    comptime var columns: []const audit_facts.Column = &.{};
    inline for (tables) |table| columns = columns ++ &[_]audit_facts.Column{
        .{ .table = table, .name = "id", .values = null },
        .{ .table = table, .name = "s", .values = &.{ "a", "b" } },
    };
    return .{ .columns = columns };
}

fn test_steps_expect(audit: *const Audit, expected: []const u8) !void {
    var said: std.ArrayListUnmanaged(u8) = .empty;
    for (audit.seen.steps.items) |*step| {
        try said.writer(testing.allocator).print("{d} {s} {s} {s} {d}\n", .{
            step.column, test_word(step.from), test_word(step.to), step.action, step.tests.count,
        });
    }
    defer said.deinit(testing.allocator);

    try testing.expectEqualStrings(expected, said.items);
}

fn test_steps_add(audit: *Audit, tables: []Table, name: []const u8) !void {
    for (tables) |*table| {
        const before = try table.read();
        try audit.steps_add(table, &before, name, "act");
    }
}

fn test_word(value: Value) []const u8 {
    return if (value == .text) value.text else @tagName(value);
}

test "audit: the steps between two commits, by the row's key" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var db_maybe: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db_maybe));
    defer _ = c.sqlite3_close(db_maybe);

    const db = db_maybe.?;
    try test_execute(db,
        \\CREATE TABLE "t ""1" (id TEXT PRIMARY KEY, s TEXT);
        \\CREATE TABLE pairs (id TEXT, other INTEGER, s, PRIMARY KEY (id, other)) WITHOUT ROWID;
        \\CREATE TABLE loose (id TEXT, s TEXT);
        \\INSERT INTO "t ""1" VALUES ('one', 'a'), ('two', 'a'), (NULL, 'a'), (NULL, 'b');
        \\INSERT INTO pairs VALUES ('x', 1, 'a'), ('x', 2, 'a');
        \\INSERT INTO loose VALUES ('x', 'a'), ('x', 'a');
    );
    const facts = test_facts(&.{ "t \"1", "pairs", "loose" });
    const tables = try tables_open(arena, try queries_of(arena, &facts, db), db);
    defer for (tables) |*table| table.deinit();

    for (tables) |*table| _ = try table.read();
    try testing.expectEqual(@as(usize, 4), tables[0].rows.count());
    // A row in place of itself is a change; two that differ in half of the
    // key are two; and one that ends as it was has taken no step.
    try test_execute(db,
        \\INSERT OR REPLACE INTO "t ""1" VALUES ('one', 'b');
        \\DELETE FROM "t ""1" WHERE id = 'two';
        \\INSERT INTO "t ""1" VALUES ('three', NULL);
        \\UPDATE pairs SET s = 'b' WHERE other = 2;
        \\UPDATE pairs SET s = 'b' WHERE other = 1;
        \\UPDATE pairs SET s = 'a' WHERE other = 1;
        \\UPDATE loose SET s = 'b' WHERE rowid = 2;
    );
    var audit = try Audit.init(arena, &facts);
    try test_steps_add(&audit, tables, "x.test");
    // Nothing was written, so nothing is seen.
    try test_steps_add(&audit, tables, "y.test");
    try test_execute(db, "DELETE FROM \"t \"\"1\" WHERE id = 'one'");
    try test_steps_add(&audit, tables, "y.test");
    try test_steps_expect(&audit,
        \\1 a b act 1
        \\1 absent null act 1
        \\1 a absent act 1
        \\3 a b act 1
        \\5 a b act 1
        \\1 b absent act 1
        \\
    );
    // Pair: a database that holds something else is told apart.
    const own = try tables_open(arena, try queries_of(arena, &facts, db), db);
    defer for (own) |*table| table.deinit();

    try same_check(own, tables);
    try test_execute(db, "UPDATE loose SET s = 'a' WHERE rowid = 2");
    try testing.expectError(error.LogNotReplayed, same_check(own, tables));
    try test_execute(db, "DELETE FROM loose WHERE rowid = 2");
    try testing.expectError(error.LogNotReplayed, same_check(own, tables));
}

test "audit: the asserts that ran, from the files of a test's own processes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var asserts: [4]audit_facts.Assert = undefined;
    for (&asserts, [_][2]u32{ .{ 3, 5 }, .{ 9, 3 }, .{ 9, 20 }, .{ 12, 1 } }) |*found, place| {
        found.* = .{
            .file = "src/a.ts",
            .condition = "yes",
            .number = 1,
            .line = place[0],
            .column = place[1],
            .in_worker = false,
        };
    }
    const facts: Facts = .{ .asserts = &asserts };
    var audit = try Audit.init(arena, &facts);
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const runs = try tmp.dir.realpathAlloc(arena, ".");
    // The first moved along its line; the second of two on a line; one the
    // build has not listed. And a process that waits for a later test.
    try tmp.dir.writeFile(.{ .sub_path = "asserts.71", .data = "src/a.ts:3:7\nsrc/a.ts:9:20\n" });
    try tmp.dir.writeFile(.{ .sub_path = "asserts.72", .data = "src/b.ts:3:5\n" });
    try tmp.dir.writeFile(.{ .sub_path = "asserts.73", .data = "src/a.ts:12:1\n" });
    try audit.asserts_take(arena, "one.test", runs, &.{73});
    for (audit.seen.asserts, [_]u32{ 1, 0, 1, 0 }) |tests, count| {
        try testing.expectEqual(count, tests.count);
    }
    try testing.expectEqual(@as(usize, 1), audit.seen.asserts_unlisted.count());
    try testing.expectEqualStrings("src/b.ts", audit.seen.asserts_unlisted.keys()[0]);
    // Taken once, and the other by its own test.
    try audit.asserts_take(arena, "two.test", runs, &.{});
    for (audit.seen.asserts, [_]u32{ 1, 0, 1, 1 }) |tests, count| {
        try testing.expectEqual(count, tests.count);
    }
    try tmp.dir.writeFile(.{ .sub_path = "asserts.74", .data = "src/a.ts\n" });
    try testing.expectError(
        error.PlaceNotRead,
        audit.asserts_take(arena, "three.test", runs, &.{}),
    );
}
