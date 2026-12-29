//! What `tiger-web check` holds of a project's packed files at the end of
//! a test (`check_run.zig`) and of a run of its own (`check_random.zig`),
//! whatever the test expects (`docs/guide/files.md`, "Deleting a file"):
//!
//!   - no row names a file that is gone: a page that shows the row shows
//!     nothing in its place;
//!   - every file that is kept is named by a row, or a worker that has not
//!     ended was given it. A file is kept for good, so one that no row
//!     names stays in the bucket and nothing leads to it any more.
//!
//! Both are asked at the end and not after each step: one action may take
//! the name out of a row and a later one, a cron's, delete the file.
//!
//! The rows are read on a connection of this file's own, as the tables of
//! a run are (`check_random_tables.zig`): the server's refuses the
//! framework's tables. A name is looked for in every text of every table
//! of the project, as the whole of it or inside it, by the server's key.

const std = @import("std");
const assert = std.debug.assert;

const App = @import("app.zig");
const auth = @import("framework/auth.zig");
const check_failure = @import("check_failure.zig");
const check_run = @import("check_run.zig");
const pack_name = @import("framework/pack_name.zig");
const sim_records = @import("sim_records.zig");
const sqlite = @import("framework/sqlite.zig");

const c = sqlite.c;
const Runner = check_run.Runner;

pub const Kind = enum {
    /// A row names a file that an action deleted, or that was let go when
    /// the worker it was given to ended.
    file_named_deleted,
    /// A file is kept, and no row names it.
    file_kept_unnamed,
};

/// As the name of a test that `check` made, and in its report.
pub fn sentence(kind: Kind) []const u8 {
    return switch (kind) {
        .file_named_deleted => "a row still names a file that it deleted",
        .file_kept_unnamed => "it saved a file that no row names any more",
    };
}

/// What is wrong, and the step it is said at: the one that deleted the
/// file, or the one that saved it.
pub const Found = struct {
    kind: Kind,
    step: u32,
    action: []const u8,
    label: []const u8,
    note: []const u8,
};

/// What the database holds that is wrong; files by the name their store
/// keeps them under.
const Wrong = union(enum) {
    named: Named,
    unnamed: []const u8,

    const Named = struct {
        file: []const u8,
        table: []const u8,
        column: []const u8,
        /// The row's, when its table has a key of one column.
        id: ?[]const u8,
    };
};

const note_deleted = "delete the row, or change its column, in the handle that deletes the file";
const note_let_go = "it was given to a worker, and let go when the worker ended, for no action " ++
    "had saved it:\nsave its name in the handle that asks for the worker";
const note_unnamed = "name it in a row to keep it (a row of its own for an old photo), or " ++
    "delete it:\n`pack.delete(name, {})`, in the handle that removes the row";

/// The first that is wrong in `db`, the database of the run at rest: null
/// when nothing is.
pub fn look(runner: *Runner, db: [:0]const u8) !?Found {
    if (comptime !App.uses_pack) return null;
    const key = &runner.sim.packs.packs.key;
    const wrong = try wrong_find(runner.arena, db, key) orelse return null;
    assert(runner.steps.items.len > 0); // A file is packed by a step.

    const arena = runner.arena;
    switch (wrong) {
        .named => |named| {
            const place = if (named.id) |id|
                try std.fmt.allocPrint(arena, "`{s}.{s}` of `{s}`", .{
                    named.table, named.column, try id_shown(runner, id),
                })
            else
                try std.fmt.allocPrint(arena, "`{s}.{s}` of a row", .{ named.table, named.column });
            const file = try file_shown(runner, named.file);
            if (deleted_by(runner, named.file)) |by| return .{
                .kind = .file_named_deleted,
                .step = by.step,
                .action = by.action,
                .label = try std.fmt.allocPrint(arena, "{s} still names `{s}` at the end of " ++
                    "the test, and `{s}` deleted it", .{ place, file, by.action }),
                .note = note_deleted,
            };
            const by = try saved_by(runner, named.file);
            return .{
                .kind = .file_named_deleted,
                .step = by.step,
                .action = by.action,
                .label = try std.fmt.allocPrint(arena, "{s} names `{s}` at the end of the " ++
                    "test, and that file is gone", .{ place, file }),
                .note = note_let_go,
            };
        },
        .unnamed => |file| {
            const by = try saved_by(runner, file);
            return .{
                .kind = .file_kept_unnamed,
                .step = by.step,
                .action = by.action,
                .label = try std.fmt.allocPrint(arena, "`{s}` saved `{s}`, and no row names it " ++
                    "at the end of the test: it is kept for good", .{
                    by.action, try file_shown(runner, file),
                }),
                .note = note_unnamed,
            };
        },
    }
}

/// An id as the test writes it: its `$name`, or as it is.
fn id_shown(runner: *Runner, id: []const u8) ![]const u8 {
    const names = runner.values.names.const_slice();
    const name = check_failure.name_of(names, id) orelse return id;
    return std.fmt.allocPrint(runner.arena, "${s}", .{name});
}

/// The `$name` whose value is the file's; without one, its store's name.
fn file_shown(runner: *Runner, file: []const u8) ![]const u8 {
    const key = &runner.sim.packs.packs.key;
    for (runner.values.names.const_slice()) |*known| {
        if (known.value != .text) continue;
        const object = pack_name.read(known.value.text, key) orelse continue;
        if (!object_is(&object, file)) continue;
        return std.fmt.allocPrint(runner.arena, "${s}", .{known.shown});
    }
    return file;
}

fn object_is(object: *const pack_name.Object, file: []const u8) bool {
    var buffer: [pack_name.key_size_max]u8 = undefined;
    return std.mem.eql(u8, object.key_write(&buffer), file);
}

const By = struct { step: u32, action: []const u8 };

/// The action that deleted the file, by what its handle answered; null
/// when none did.
fn deleted_by(runner: *const Runner, file: []const u8) ?By {
    const key = &runner.sim.packs.packs.key;
    for (runner.steps.items, 0..) |*step, index| {
        for (step.operations) |*operation| for (operation.deletes) |name| {
            // The server deletes only a name of its own, and an operation
            // that failed has none here.
            const object = pack_name.read(name, key).?;
            if (object_is(&object, file)) return .{
                .step = @intCast(index),
                .action = operation.action,
            };
        };
    }
    return null;
}

/// The action whose writes named the file first, by the log.
fn saved_by(runner: *Runner, file: []const u8) !By {
    const key = &runner.sim.packs.packs.key;
    const path = try runner.sim.path(".wal");
    const log = try std.fs.cwd().readFileAlloc(runner.arena, path, std.math.maxInt(usize));
    var entries: sim_records.Entries = .{ .bytes = log };
    while (entries.next()) |entry| {
        // Its writes, and not the data of the workers it asked for: a file
        // that only a worker was given is not saved.
        var writes = sim_records.Writes.of(&entry);
        const names = names: while (writes.next()) |found| {
            var finder: pack_name.Finder = .{ .text = found.params };
            while (finder.next(key)) |object| {
                if (object_is(&object, file)) break :names true;
            }
        } else false;
        if (!names) continue;
        const step: u32 = for (runner.steps.items, 0..) |*done, index| {
            if (done.log_op_next > entry.header.op) break @intCast(index);
        } else unreachable; // The log is at rest at the last step's end.
        const operation: App.Operation = @enumFromInt(entry.header.operation);
        return .{ .step = step, .action = @tagName(operation) };
    }
    // Its SQL made the name of pieces: said at the end of the test.
    const last: u32 = @intCast(runner.steps.items.len - 1);
    return .{
        .step = last,
        .action = Runner.step_at(&runner.written.steps[last]).text,
    };
}

fn wrong_find(arena: std.mem.Allocator, path: [:0]const u8, key: *const auth.Key) !?Wrong {
    var db: ?*c.sqlite3 = null;
    defer assert(c.sqlite3_close(db) == c.SQLITE_OK);

    if (c.sqlite3_open_v2(path.ptr, &db, c.SQLITE_OPEN_READONLY, null) != c.SQLITE_OK) {
        return error.TableNotRead;
    }
    return wrong_in(arena, db.?, key);
}

fn wrong_in(arena: std.mem.Allocator, db: *c.sqlite3, key: *const auth.Key) !?Wrong {
    const deleted = try files_read(arena, db, "SELECT file FROM tiger_web_packs_deleted");
    // Each, and whether a row names it.
    const kept = try files_read(arena, db, "SELECT file FROM tiger_web_packs WHERE file NOT IN " ++
        "(SELECT file FROM tiger_web_pack_holds) ORDER BY file");
    if (deleted.count() == 0 and kept.count() == 0) return null;

    // Each table of the project's, and the query of its rows: the row's key
    // when it is one column, and then every column.
    const tables = try prepare(db,
        \\SELECT l.name, printf('SELECT %s, * FROM "%w"', coalesce((
        \\  SELECT printf('"%w"', i.name) FROM pragma_table_info(l.name) AS i WHERE i.pk = 1
        \\  AND 1 = (SELECT max(pk) FROM pragma_table_info(l.name))
        \\), 'NULL'), l.name)
        \\FROM pragma_table_list AS l WHERE l.schema = 'main' AND l.type = 'table'
        \\AND l.name NOT LIKE 'sqlite!_%' ESCAPE '!' AND l.name NOT LIKE 'tiger!_web!_%' ESCAPE '!'
        \\ORDER BY l.name
    );
    defer _ = c.sqlite3_finalize(tables);

    while (try row_next(tables)) {
        const table = try arena.dupe(u8, text_of(tables, 0).?);
        const sql = try arena.dupeZ(u8, text_of(tables, 1).?);
        if (try table_look(arena, db, key, table, sql, &deleted, &kept)) |named| {
            return .{ .named = named };
        }
    }
    for (kept.keys(), kept.values()) |file, named| {
        if (!named) return .{ .unnamed = file };
    }
    return null;
}

const Files = std.StringArrayHashMapUnmanaged(bool);

fn table_look(
    arena: std.mem.Allocator,
    db: *c.sqlite3,
    key: *const auth.Key,
    table: []const u8,
    sql: [:0]const u8,
    deleted: *const Files,
    kept: *const Files,
) !?Wrong.Named {
    const rows = try prepare(db, sql);
    defer _ = c.sqlite3_finalize(rows);

    while (try row_next(rows)) {
        for (1..@intCast(c.sqlite3_column_count(rows))) |number| {
            const column: c_int = @intCast(number);
            if (c.sqlite3_column_type(rows, column) != c.SQLITE_TEXT) continue;
            var finder: pack_name.Finder = .{ .text = text_of(rows, column).? };
            while (finder.next(key)) |object| {
                var buffer: [pack_name.key_size_max]u8 = undefined;
                const file = object.key_write(&buffer);
                if (kept.getPtr(file)) |named| named.* = true;
                if (!deleted.contains(file)) continue;
                return .{
                    .file = try arena.dupe(u8, file),
                    .table = table,
                    .column = try arena.dupe(u8, std.mem.span(c.sqlite3_column_name(rows, column))),
                    // Last: a number is made a text in its place.
                    .id = if (text_of(rows, 0)) |id| try arena.dupe(u8, id) else null,
                };
            }
        }
    }
    return null;
}

fn files_read(arena: std.mem.Allocator, db: *c.sqlite3, sql: [:0]const u8) !Files {
    const stmt = try prepare(db, sql);
    defer _ = c.sqlite3_finalize(stmt);

    var files: Files = .empty;
    while (try row_next(stmt)) {
        try files.putNoClobber(arena, try arena.dupe(u8, text_of(stmt, 0).?), false);
    }
    return files;
}

fn prepare(db: *c.sqlite3, sql: [:0]const u8) !*c.sqlite3_stmt {
    var stmt: ?*c.sqlite3_stmt = null;
    const code = c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len + 1), &stmt, null);
    if (code != c.SQLITE_OK) return error.TableNotRead;
    return stmt.?;
}

fn row_next(stmt: *c.sqlite3_stmt) !bool {
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => error.TableNotRead,
    };
}

/// SQLite's memory, until the statement's next step; null for a NULL.
fn text_of(stmt: *c.sqlite3_stmt, column: c_int) ?[]const u8 {
    const pointer: ?[*]const u8 = c.sqlite3_column_text(stmt, column);
    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, column));
    if (c.sqlite3_column_type(stmt, column) == c.SQLITE_NULL) return null;
    return if (len == 0) "" else pointer.?[0..len];
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const test_key = auth.Key.init("0123456789abcdef0123456789abcdef");

/// A database with the framework's tables of files, as far as they are
/// read here, and a project's.
const TestDatabase = struct {
    arena: std.heap.ArenaAllocator,
    db: *c.sqlite3,

    fn open(sql: [:0]const u8) !TestDatabase {
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
        const database: TestDatabase = .{
            .arena = std.heap.ArenaAllocator.init(testing.allocator),
            .db = db.?,
        };
        try database.run("CREATE TABLE tiger_web_packs (file TEXT PRIMARY KEY)");
        try database.run("CREATE TABLE tiger_web_packs_deleted (file TEXT PRIMARY KEY)");
        try database.run("CREATE TABLE tiger_web_pack_holds (file TEXT)");
        // A name in a table of the framework's is no row of the project's.
        try database.run("CREATE TABLE tiger_web_other (file TEXT)");
        try database.run(sql);
        return database;
    }

    fn close(database: *TestDatabase) void {
        assert(c.sqlite3_close(database.db) == c.SQLITE_OK);
        database.arena.deinit();
    }

    fn run(database: *const TestDatabase, sql: [:0]const u8) !void {
        const code = c.sqlite3_exec(database.db, sql.ptr, null, null, null);
        errdefer std.debug.print("{s}\n", .{c.sqlite3_errmsg(database.db)});
        try testing.expectEqual(c.SQLITE_OK, code);
    }

    /// Run `format` with a file's store name for `{file}` and its name for
    /// `{name}`.
    fn run_file(database: *TestDatabase, format: []const u8, number: u8) !void {
        const arena = database.arena.allocator();
        const object = test_object(number);
        var name_buffer: [pack_name.name_size_max]u8 = undefined;
        var key_buffer: [pack_name.key_size_max]u8 = undefined;
        const name = pack_name.write(&name_buffer, &object, &test_key);
        var sql = try std.mem.replaceOwned(u8, arena, format, "{name}", name);
        // Its store's name after a slash is no name: it has no mac.
        sql = try std.mem.replaceOwned(u8, arena, sql, "{file}", object.key_write(&key_buffer));
        try database.run(try arena.dupeZ(u8, sql));
    }

    fn wrong(database: *TestDatabase) !?Wrong {
        return wrong_in(database.arena.allocator(), database.db, &test_key);
    }
};

fn test_object(number: u8) pack_name.Object {
    return .{ .kind = .public, .time_ms = 1000, .random = number, .size = 9, .extension = .jpg };
}

fn test_file(database: *TestDatabase, number: u8) ![]const u8 {
    const buffer = try database.arena.allocator().create([pack_name.key_size_max]u8);
    return test_object(number).key_write(buffer);
}

test "check packs: a row that names a deleted file, whole or inside a text" {
    var database = try TestDatabase.open(
        \\CREATE TABLE photos (id TEXT PRIMARY KEY, note, photo);
        \\CREATE TABLE "old ""photos""" (seen, photo);
        \\CREATE TABLE numbered (number INTEGER PRIMARY KEY, photo);
    );
    defer database.close();

    try testing.expectEqual(@as(?Wrong, null), try database.wrong());
    try database.run_file("INSERT INTO tiger_web_packs_deleted VALUES ('{file}')", 1);
    // No row of the project's; another file's name; what only looks like a
    // name; and a blob.
    try database.run_file("INSERT INTO tiger_web_other VALUES ('{name}')", 1);
    try database.run_file("INSERT INTO photos VALUES ('a', '/{file}', '{name}')", 2);
    try database.run_file("INSERT INTO photos VALUES ('b', '/{file}', CAST('{name}' AS BLOB))", 1);
    try testing.expectEqual(@as(?Wrong, null), try database.wrong());

    const Case = struct { sql: []const u8, table: []const u8, column: []const u8, id: ?[]const u8 };
    for ([_]Case{ .{
        .sql = "INSERT INTO photos VALUES ('c', NULL, '{name}')",
        .table = "photos",
        .column = "photo",
        .id = "c",
    }, .{
        .sql = "INSERT INTO photos VALUES ('c', 'see {name}, please', 5)",
        .table = "photos",
        .column = "note",
        .id = "c",
    }, .{
        .sql = "INSERT INTO \"old \"\"photos\"\"\" VALUES (1, '{name}')",
        .table = "old \"photos\"",
        .column = "photo",
        .id = null,
    }, .{
        .sql = "INSERT INTO numbered VALUES (7, '{name}')",
        .table = "numbered",
        .column = "photo",
        .id = "7",
    } }) |case| {
        try database.run("SAVEPOINT one");
        try database.run_file(case.sql, 1);
        const named = (try database.wrong()).?.named;
        try testing.expectEqualStrings(try test_file(&database, 1), named.file);
        try testing.expectEqualStrings(case.table, named.table);
        try testing.expectEqualStrings(case.column, named.column);
        try testing.expectEqualDeep(case.id, named.id);
        try database.run("ROLLBACK TO one; RELEASE one");
    }
}

test "check packs: a kept file that no row names, unless a worker was given it" {
    var database = try TestDatabase.open("CREATE TABLE photos (id TEXT PRIMARY KEY, photo)");
    defer database.close();

    for ([_]u8{ 1, 2, 3 }) |number| {
        try database.run_file("INSERT INTO tiger_web_packs VALUES ('{file}')", number);
    }
    // The first is named, the second held; the third is neither.
    try database.run_file("INSERT INTO photos VALUES ('a', '[\"{name}\"]')", 1);
    try database.run_file("INSERT INTO tiger_web_pack_holds VALUES ('{file}')", 2);
    const third = (try database.wrong()).?.unnamed;
    try testing.expectEqualStrings(try test_file(&database, 3), third);
    // Its name in a table of the framework's is no row's.
    try database.run_file("INSERT INTO tiger_web_other VALUES ('{name}')", 3);
    try testing.expect(try database.wrong() != null);

    try database.run_file("INSERT INTO photos VALUES ('c', '{name}')", 3);
    try testing.expectEqual(@as(?Wrong, null), try database.wrong());
    // The worker has ended, and nothing names what it was given.
    try database.run("DELETE FROM tiger_web_pack_holds");
    const second = (try database.wrong()).?.unnamed;
    try testing.expectEqualStrings(try test_file(&database, 2), second);
}
