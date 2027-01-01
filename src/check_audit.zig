//! What the tests of `kissly check` reached, for the list an auditor
//! reads (`check_audit_list.zig`): collected from each test that passed
//! (`test_passed`), out of what its server left, before its files go.
//!
//! - A status: the answer on record of an operation the test ran.
//! - A packed file deleted: by the same answer.
//! - An `assert`: the handlers' processes write the place of each that ran
//!   to a file of their own (`packages/ts/src/assert.ts`).
//! - A worker's `given`: the test's own text. And which fields of it no
//!   test tells from another column (`given_look`): the worker's row is
//!   read in the replayed database as it was when the worker ended.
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
const check_failure = @import("check_failure.zig");
const check_folders = @import("check_folders.zig");
const check_made = @import("check_made.zig");
const check_notes = @import("check_notes.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const project_shapes = @import("dte/project.zig");
const protocol = @import("dte/protocol.zig");
const sim_records = @import("sim_records.zig");
const sqlite = @import("dte/sqlite.zig");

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
    /// Every field of a worker's data that a test stated, with the columns
    /// of the worker's row that held its value each time.
    fields: std.ArrayListUnmanaged(Field) = .empty,
    /// What the database of the test being taken began as. Set before
    /// `test_passed`.
    made: *const check_made.Made,

    /// A field of a worker's data, in the tests that state it.
    const Field = struct {
        worker: []const u8,
        name: []const u8,
        /// The pairs of columns that held its value in one row, every time
        /// so far: none when a test has told each from the others.
        alike: []const Pair,
    };

    /// Two columns of a table, in the order the table has them.
    const Pair = struct {
        table: []const u8,
        a: []const u8,
        b: []const u8,

        fn eql(pair: Pair, other: Pair) bool {
            return std.mem.eql(u8, pair.table, other.table) and
                std.mem.eql(u8, pair.a, other.a) and std.mem.eql(u8, pair.b, other.b);
        }
    };

    pub fn init(
        arena: std.mem.Allocator,
        facts: *const Facts,
        made: *const check_made.Made,
    ) !Audit {
        const asserts = try arena.alloc(Tests, facts.asserts.len);
        @memset(asserts, .{});
        var named: std.ArrayListUnmanaged(check_audit_list.Named) = .empty;
        for (App.worker_failures, App.worker_operations, 0..) |failure_maybe, actions, value| {
            // Only a worker has a failure action.
            const failure = failure_maybe orelse continue;
            const worker: App.Operation = @enumFromInt(value);
            for (actions) |action| try named.append(arena, .{
                .worker = @tagName(worker),
                .action = @tagName(action),
                .failure = @tagName(failure),
            });
        }
        return .{
            .arena = arena,
            .facts = facts,
            .made = made,
            .seen = .{ .asserts = asserts, .named = named.items },
        };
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
        assert((file.written.from != null) == audit.made.kept);
        for (file.written.steps, result.steps) |*step, *played| {
            const name = try audit.name_of(file, step);
            for (played.operations) |*operation| {
                if (operation.answer != .status) continue;
                try audit.reached(&audit.seen.statuses, name, step, &.{
                    operation.action, " ", operation.answer.status,
                });
                if (operation.deletes.len == 0) continue;
                try audit.reached(&audit.seen.pack_deletes, name, step, &.{operation.action});
            }
            if (step.action != .worker_end) continue;
            const end = &step.action.worker_end;
            // Pair: a test that passed says what each worker was given
            // (`check_run.zig`, `given_missing`), and the runner kept it.
            assert(end.given != null);
            assert(played.given != null);
            try audit.reached(&audit.seen.given, name, step, &.{end.worker.text});
        }
        for (result.left) |worker| {
            const entry = try audit.seen.left.getOrPut(audit.arena, worker);
            if (!entry.found_existing) entry.value_ptr.* = .{};
            // The end of the test is no step.
            entry.value_ptr.add(try check_folders.name_short(audit.arena, file.path), null);
        }
        try audit.steps_replay(scratch, file, db, result);
    }

    /// Who is named for what a step reached: its test, or the list it is
    /// a step of. A rule that every test passes on its way in is then
    /// said to be reached by the list, once, beside the tests that wrote
    /// its steps out; and one that only a list reaches is seen to be.
    fn name_of(
        audit: *const Audit,
        file: *const check_notes.File,
        step: *const check_steps.Step,
    ) ![]const u8 {
        const path = if (step.played) |played| played.path else file.path;
        return check_folders.name_short(audit.arena, path);
    }

    fn reached(
        audit: *Audit,
        map: *std.StringHashMapUnmanaged(Tests),
        name: []const u8,
        step: *const check_steps.Step,
        key: []const []const u8,
    ) !void {
        const entry = try map.getOrPut(audit.arena, try std.mem.concat(audit.arena, u8, key));
        if (!entry.found_existing) entry.value_ptr.* = .{};
        entry.value_ptr.add(name, step.line.at);
        // A rule that only tests of kept rows reach is there for old rows.
        if (audit.made.kept) {
            entry.value_ptr.from_kept = true;
        } else {
            entry.value_ptr.from_new = true;
        }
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
        // Which step it ran in is not known, nor how often.
        audit.seen.asserts[index].add(name, null);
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

        // Begun as the test's own was: with its kept rows, when it has any.
        var storage = try audit.made.storage(App.Storage);
        defer storage.deinit();

        const tables = try tables_open(scratch, queries, storage.db);
        defer for (tables) |*table| table.deinit();

        for (tables) |*table| _ = try table.read();
        const stated = for (result.steps) |*played_step| {
            if (played_step.given != null) break true;
        } else false;
        const keys: []const Key = if (stated) try keys_of(scratch, audit.facts, own.?) else &.{};
        // The step whose entry is replayed, which only goes on; and how
        // many steps the replayed database has come to, each as it began.
        var step: usize = 0;
        var begun: usize = 0;
        var entries: sim_records.Entries = .{ .bytes = log[result.log_start..] };
        while (entries.next()) |entry| {
            if (entry.header.write_count == 0) continue;
            const shown = result.log_start + entries.at <= played;
            if (shown) while (result.steps[step].log_end < result.log_start + entries.at) {
                step += 1;
            };
            // Before the entry: the rows as they were when its step began,
            // and when every step before it that wrote nothing did.
            const steps_begun = if (shown) step + 1 else result.steps.len;
            while (begun < steps_begun) : (begun += 1) {
                try audit.given_look(scratch, file, result, begun, keys, storage.db);
            }
            const commits = storage.commits.counter;
            try entry_replay(&storage, &entry);
            const name = try audit.name_of(file, &file.written.steps[step]);
            const action = action_name(entry.header.operation) orelse return error.LogNotReplayed;
            for (tables) |*table| {
                // Only what the commit wrote is read again.
                const bit = @ctz(storage.table_names.bit(table.query.table));
                if (storage.commits.written_at[bit] <= commits) continue;
                const before = try table.read();
                if (!shown) continue;
                try audit.steps_add(table, &before, name, file.written.steps[step].line.at, action);
            }
        }
        while (begun < result.steps.len) : (begun += 1) {
            try audit.given_look(scratch, file, result, begun, keys, storage.db);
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
        step_at: u32,
        action: []const u8,
    ) !void {
        for (table.rows.keys(), table.rows.values()) |key, values| {
            const values_before = before.get(key);
            for (table.query.columns, values, 0..) |column, to, index| {
                const from = if (values_before) |found| found[index] else .absent;
                if (!from.eql(to)) try audit.step_add(column, from, to, name, step_at, action);
            }
        }
        for (before.keys(), before.values()) |key, values| {
            if (table.rows.contains(key)) continue;
            for (table.query.columns, values) |column, from| {
                try audit.step_add(column, from, .absent, name, step_at, action);
            }
        }
    }

    fn step_add(
        audit: *Audit,
        column: u32,
        from: Value,
        to: Value,
        name: []const u8,
        step_at: u32,
        action: []const u8,
    ) !void {
        assert(!from.eql(to));
        for (audit.seen.steps.items) |*step| {
            if (step.column != column or !std.mem.eql(u8, step.action, action)) continue;
            if (step.from.eql(from) and step.to.eql(to)) return step.tests.add(name, step_at);
        }
        var step: Step = .{
            .column = column,
            .from = try value_keep(audit.arena, from),
            .to = try value_keep(audit.arena, to),
            // A name of the program's own.
            .action = action,
        };
        step.tests.add(name, step_at);
        try audit.seen.steps.append(audit.arena, step);
    }

    // =================================================================
    // What a worker was given, and the columns it may have come from
    // =================================================================

    /// The step `index` begins, and `db` holds what the test's database
    /// held then. When the step ends a worker and states what it was
    /// given: each field's value is looked for in the worker's row, the
    /// one whose key is the id the worker was asked for with. A field is
    /// left with the pairs of columns that held its value this time and
    /// every time before.
    fn given_look(
        audit: *Audit,
        scratch: std.mem.Allocator,
        file: *const check_notes.File,
        result: *const check_run.Result,
        index: usize,
        keys: []const Key,
        db: *c.sqlite3,
    ) !void {
        const given = result.steps[index].given orelse return;
        const worker = file.written.steps[index].action.worker_end.worker.text;
        try audit.data_look(scratch, keys, db, worker, &given);
    }

    fn data_look(
        audit: *Audit,
        scratch: std.mem.Allocator,
        keys: []const Key,
        db: *c.sqlite3,
        worker: []const u8,
        given: *const check_failure.Given,
    ) !void {
        // The runner compared it with the test's, which is an object.
        const data = try std.json.parseFromSliceLeaky(std.json.Value, scratch, given.data, .{});
        var id_buffer: [32]u8 = undefined;
        const id = try std.fmt.bufPrint(&id_buffer, "{x:0>32}", .{given.id});
        var fields = data.object.iterator();
        while (fields.next()) |field| {
            const value: Value = switch (field.value_ptr.*) {
                .integer => |integer| .{
                    .text = try std.fmt.allocPrint(scratch, "{d}", .{integer}),
                },
                .string => |text| .{ .text = text },
                // A list, an object, a truth and a number that is no whole
                // one are no column's value as they are.
                else => continue,
            };
            const text = field.value_ptr.* == .string;
            var alike: std.ArrayListUnmanaged(Pair) = .empty;
            for (keys) |*key| {
                try row_alike(audit.arena, scratch, db, key, id, value.text, text, &alike);
            }
            try audit.field_seen(worker, field.key_ptr.*, alike.items);
        }
    }

    fn field_seen(audit: *Audit, worker: []const u8, name: []const u8, alike: []const Pair) !void {
        for (audit.fields.items) |*field| {
            if (!std.mem.eql(u8, field.worker, worker)) continue;
            if (!std.mem.eql(u8, field.name, name)) continue;
            var kept: std.ArrayListUnmanaged(Pair) = .empty;
            for (field.alike) |pair| {
                for (alike) |other| {
                    if (pair.eql(other)) break try kept.append(audit.arena, pair);
                }
            }
            field.alike = kept.items;
            return;
        }
        try audit.fields.append(audit.arena, .{
            .worker = try audit.arena.dupe(u8, worker),
            .name = try audit.arena.dupe(u8, name),
            .alike = try audit.arena.dupe(Pair, alike),
        });
    }

    /// Every test has passed: what is said of all of them together.
    pub fn finish(audit: *Audit) !void {
        var alike: std.ArrayListUnmanaged(check_audit_list.Alike) = .empty;
        for (audit.fields.items) |*field| {
            if (field.alike.len == 0) continue;
            // Each column once, by its table.
            var columns: std.ArrayListUnmanaged(u8) = .empty;
            const writer = columns.writer(audit.arena);
            for (field.alike, 0..) |pair, index| {
                for ([_][]const u8{ pair.a, pair.b }) |column| {
                    const said = for (field.alike[0..index]) |before| {
                        if (!std.mem.eql(u8, before.table, pair.table)) continue;
                        if (std.mem.eql(u8, before.a, column)) break true;
                        if (std.mem.eql(u8, before.b, column)) break true;
                    } else std.mem.eql(u8, column, pair.b) and std.mem.eql(u8, pair.a, pair.b);
                    if (said) continue;
                    if (columns.items.len > 0) try writer.writeAll(", ");
                    try writer.print("{s}.{s}", .{ pair.table, column });
                }
            }
            try alike.append(audit.arena, .{
                .worker = field.worker,
                .field = field.name,
                .columns = columns.items,
            });
        }
        std.mem.sort(check_audit_list.Alike, alike.items, {}, struct {
            fn before(_: void, a: check_audit_list.Alike, b: check_audit_list.Alike) bool {
                return std.mem.lessThan(u8, a.field, b.field);
            }
        }.before);
        audit.seen.alike = alike.items;
    }
};

/// A table whose rows one column names, and that column.
const Key = struct { table: []const u8, sql: [:0]const u8 };

/// The tables of `facts` with a key of one column, each with the query of
/// the row a key names. Asked of a plain connection: `rows_sql`.
fn keys_of(arena: std.mem.Allocator, facts: *const Facts, db: *c.sqlite3) ![]const Key {
    var keys: std.ArrayListUnmanaged(Key) = .empty;
    const stmt = try prepare(db, "SELECT i.name FROM pragma_table_info(?1) AS i WHERE i.pk > 0");
    defer _ = c.sqlite3_finalize(stmt);

    for (facts.columns, 0..) |*column, index| {
        // The columns of a table follow each other.
        if (index > 0 and std.mem.eql(u8, facts.columns[index - 1].table, column.table)) continue;
        if (c.sqlite3_reset(stmt) != c.SQLITE_OK) return error.TableNotRead;
        const table = column.table;
        if (c.sqlite3_bind_text(stmt, 1, table.ptr, @intCast(table.len), null) != c.SQLITE_OK) {
            return error.TableNotRead;
        }
        var name: ?[]const u8 = null;
        var count: u32 = 0;
        while (true) switch (c.sqlite3_step(stmt)) {
            c.SQLITE_ROW => {
                name = try name_quoted(arena, (try text_of(arena, stmt, 0)).?);
                count += 1;
            },
            c.SQLITE_DONE => break,
            else => return error.TableNotRead,
        };
        if (count != 1) continue;
        var sql: std.ArrayListUnmanaged(u8) = .empty;
        try sql.writer(arena).print("SELECT * FROM {s} WHERE {s} = ?1", .{
            try name_quoted(arena, table), name.?,
        });
        try keys.append(arena, .{ .table = table, .sql = try sql.toOwnedSliceSentinel(arena, 0) });
    }
    return keys.items;
}

/// The pairs of columns of the row `id` names in `key`'s table that both
/// hold `value`, added to `alike`: a text when `text`, else a whole number.
fn row_alike(
    arena: std.mem.Allocator,
    scratch: std.mem.Allocator,
    db: *c.sqlite3,
    key: *const Key,
    id: []const u8,
    value: []const u8,
    text: bool,
    alike: *std.ArrayListUnmanaged(Audit.Pair),
) !void {
    const stmt = try prepare(db, key.sql);
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_bind_text(stmt, 1, id.ptr, @intCast(id.len), null) != c.SQLITE_OK) {
        return error.TableNotRead;
    }
    switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {},
        c.SQLITE_DONE => return,
        else => return error.TableNotRead,
    }
    var same: std.ArrayListUnmanaged([]const u8) = .empty;
    for (0..@intCast(c.sqlite3_column_count(stmt))) |column| {
        const wanted: c_int = if (text) c.SQLITE_TEXT else c.SQLITE_INTEGER;
        if (c.sqlite3_column_type(stmt, @intCast(column)) != wanted) continue;
        const held = (try text_of(scratch, stmt, @intCast(column))).?;
        if (!std.mem.eql(u8, held, value)) continue;
        try same.append(scratch, try arena.dupe(u8, std.mem.span(
            c.sqlite3_column_name(stmt, @intCast(column)),
        )));
    }
    for (same.items, 0..) |a, index| {
        for (same.items[index + 1 ..]) |b| {
            try alike.append(scratch, .{ .table = key.table, .a = a, .b = b });
        }
    }
}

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
        try audit.steps_add(table, &before, name, 0, "act");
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
    var made = try check_made.Made.init(App.Storage);
    defer made.deinit();

    var audit = try Audit.init(arena, &facts, &made);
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
    var made = try check_made.Made.init(App.Storage);
    defer made.deinit();

    var audit = try Audit.init(arena, &facts, &made);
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

test "audit: a field of a worker's data that its row holds in two columns, every time" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var db_maybe: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db_maybe));
    defer _ = c.sqlite3_close(db_maybe);

    const db = db_maybe.?;
    // The first refund is whole, the second is half. A text that holds
    // the number is no number; `pairs` has no one key, so no row of it is
    // a worker's.
    try test_execute(db,
        \\CREATE TABLE refunds (id TEXT PRIMARY KEY, amount INTEGER, paid INTEGER, note TEXT,
        \\    card TEXT, card_before TEXT, fee INTEGER);
        \\CREATE TABLE pairs (id TEXT, other INTEGER, amount, paid, PRIMARY KEY (id, other));
        \\INSERT INTO refunds VALUES
        \\    ('00000000000000000000000000000001', 1225, 1225, '1225', 'visa', 'visa', 5),
        \\    ('00000000000000000000000000000002', 612, 1225, '', 'visa', 'amex', 5),
        \\    ('00000000000000000000000000000003', 700, 1225, '', 'visa', 'amex', 700);
        \\INSERT INTO pairs VALUES ('00000000000000000000000000000001', 1, 1225, 1225);
    );
    comptime var columns: []const audit_facts.Column = &.{};
    inline for (.{ "id", "amount", "paid", "note", "card", "card_before", "fee" }) |name| {
        columns = columns ++ &[_]audit_facts.Column{
            .{ .table = "refunds", .name = name, .values = null },
        };
    }
    inline for (.{ "id", "other", "amount", "paid" }) |name| {
        columns = columns ++ &[_]audit_facts.Column{
            .{ .table = "pairs", .name = name, .values = null },
        };
    }
    const facts: Facts = .{ .columns = columns };
    const keys = try keys_of(arena, &facts, db);
    try testing.expectEqual(@as(usize, 1), keys.len);
    try testing.expectEqualStrings("refunds", keys[0].table);

    var made = try check_made.Made.init(App.Storage);
    defer made.deinit();

    var audit = try Audit.init(arena, &facts, &made);
    const whole: check_failure.Given = .{
        .id = 1,
        .run = .{ .op = 1, .index = 0 },
        .data = "{\"amount\": 1225, \"card\": \"visa\", \"key\": \"k\", \"list\": [1225]}",
        .text = "",
    };
    try audit.data_look(arena, keys, db, "refund_card", &whole);
    try audit.data_look(arena, keys, db, "refund_card", &whole);
    try audit.finish();
    try testing.expectEqual(@as(usize, 2), audit.seen.alike.len);
    try testing.expectEqualStrings("amount", audit.seen.alike[0].field);
    try testing.expectEqualStrings("refunds.amount, refunds.paid", audit.seen.alike[0].columns);
    try testing.expectEqualStrings("card", audit.seen.alike[1].field);
    const cards = "refunds.card, refunds.card_before";
    try testing.expectEqualStrings(cards, audit.seen.alike[1].columns);

    // A test that states a half refund tells the two amounts apart, and
    // the cards with them. Another worker's field is its own.
    const half: check_failure.Given = .{
        .id = 2,
        .run = .{ .op = 2, .index = 0 },
        .data = "{\"amount\": 612, \"card\": \"visa\"}",
        .text = "",
    };
    try audit.data_look(arena, keys, db, "other", &whole);
    try audit.data_look(arena, keys, db, "refund_card", &half);
    try audit.finish();
    try testing.expectEqual(@as(usize, 2), audit.seen.alike.len);
    for (audit.seen.alike) |*alike| try testing.expectEqualStrings("other", alike.worker);
    // Two columns that agree in one test and two others in the next: no
    // pair agreed in both.
    const fee: check_failure.Given = .{
        .id = 3,
        .run = .{ .op = 3, .index = 0 },
        .data = "{\"amount\": 700}",
        .text = "",
    };
    try audit.data_look(arena, keys, db, "third", &whole);
    try audit.data_look(arena, keys, db, "third", &fee);
    try audit.finish();
    for (audit.seen.alike) |*alike| {
        if (!std.mem.eql(u8, alike.worker, "third")) continue;
        try testing.expectEqualStrings("card", alike.field);
    }
    // And one stated again as the whole does not bring them back.
    try audit.data_look(arena, keys, db, "refund_card", &whole);
    // A row that is not there says nothing, and ends what was said.
    try audit.data_look(arena, keys, db, "other", &.{
        .id = 9,
        .run = .{ .op = 9, .index = 0 },
        .data = "{\"amount\": 1225}",
        .text = "",
    });
    try audit.finish();
    try testing.expectEqual(@as(usize, 2), audit.seen.alike.len);
    for (audit.seen.alike) |*alike| try testing.expectEqualStrings("card", alike.field);
}
