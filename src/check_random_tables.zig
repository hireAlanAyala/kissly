//! What `tiger-web check` reads of a project's database to make requests
//! of its own (`check_random_steps.zig`): which columns are keys, what
//! the `CHECK`s compare a column with and which values they list, and
//! the rows as they are between two steps.
//!
//! Read from the run's database, on a connection of its own that only
//! reads: nothing is declared by the project, and the server, which is
//! at rest between two steps, is not asked. The framework's own tables
//! are left out: no request is about them.

const std = @import("std");
const assert = std.debug.assert;
const sqlite = @import("framework/sqlite.zig");
const stdx = @import("stdx");
const c = sqlite.c;

/// The most keys looked at. What it bounds: the queries that ask which
/// keys hold a value, one for each. Why this number: a table has one or
/// two, and the largest application met has 20 tables. Those past it are
/// left out, in the tables' own order: requests then name their rows by
/// chance only.
pub const keys_max = 128;

/// The most bytes of a text that is taken from a row to be sent again:
/// longer than an email, a code or a name. A longer one is passed over.
pub const text_size_max = 200;

/// The keys that hold a value, by their place in `Tables.keys`.
pub const KeySet = stdx.BitSetType(keys_max);

/// A column whose value names one row: a primary key of one column, or
/// one of a unique index, also an index of some of the rows only.
pub const Key = struct { table: []const u8, column: []const u8 };

/// A number a `CHECK` compares a column with, by the column's name.
pub const Limit = struct { column: []const u8, number: i64 };

/// A value of a row. A blob is not read: no request holds one.
pub const Cell = union(enum) { integer: i64, real: f64, text: []const u8 };

pub const Field = struct { column: []const u8, cell: Cell };

pub const Row = struct {
    /// How it was found: the row's name in a request.
    key: u32,
    value: []const u8,
    fields: []const Field,

    pub fn get(row: *const Row, column: []const u8) ?Cell {
        for (row.fields) |*field| {
            if (std.mem.eql(u8, field.column, column)) return field.cell;
        }
        return null;
    }
};

pub const Tables = struct {
    /// Of the whole run: what is known of the schema, and its statements.
    arena: std.mem.Allocator,
    db: *c.sqlite3,
    keys: []const Key,
    limits: []const Limit,
    /// The lists of texts the `CHECK`s allow (`IN ('a', 'b')`).
    choices: []const []const []const u8,
    statements: std.StringHashMapUnmanaged(*c.sqlite3_stmt) = .empty,

    pub fn open(arena: std.mem.Allocator, path: [:0]const u8) !Tables {
        var db: ?*c.sqlite3 = null;
        errdefer _ = c.sqlite3_close(db);

        if (c.sqlite3_open_v2(path.ptr, &db, c.SQLITE_OPEN_READONLY, null) != c.SQLITE_OK) {
            return error.TableNotRead;
        }
        var tables: Tables = .{
            .arena = arena,
            .db = db.?,
            .keys = &.{},
            .limits = &.{},
            .choices = &.{},
        };
        errdefer tables.statements_end();

        try tables.schema_read();
        return tables;
    }

    pub fn close(tables: *Tables) void {
        tables.statements_end();
        assert(c.sqlite3_close(tables.db) == c.SQLITE_OK);
        tables.* = undefined;
    }

    fn statements_end(tables: *Tables) void {
        var statements = tables.statements.valueIterator();
        while (statements.next()) |statement| _ = c.sqlite3_finalize(statement.*);
        tables.statements = .empty;
    }

    fn schema_read(tables: *Tables) !void {
        const arena = tables.arena;
        var keys: std.ArrayListUnmanaged(Key) = .empty;
        const keys_stmt = try tables.prepare(
            \\SELECT t.name, i.name FROM sqlite_schema t, pragma_table_info(t.name) i
            \\WHERE t.type = 'table' AND t.name NOT LIKE 'sqlite\_%' ESCAPE '\'
            \\AND t.name NOT LIKE 'tiger\_web\_%' ESCAPE '\'
            \\AND i.pk = 1 AND 1 = (SELECT max(pk) FROM pragma_table_info(t.name))
            \\UNION SELECT t.name, (SELECT name FROM pragma_index_info(x.name))
            \\FROM sqlite_schema t, pragma_index_list(t.name) x
            \\WHERE t.type = 'table' AND t.name NOT LIKE 'sqlite\_%' ESCAPE '\'
            \\AND t.name NOT LIKE 'tiger\_web\_%' ESCAPE '\'
            \\AND x."unique" = 1 AND 1 = (SELECT count(*) FROM pragma_index_info(x.name))
            \\ORDER BY 1, 2
        );
        defer _ = c.sqlite3_reset(keys_stmt);

        while (try step(keys_stmt)) {
            if (keys.items.len == keys_max) break;
            const table = try text_copy(arena, keys_stmt, 0) orelse continue;
            // An index of an expression has no column.
            const column = try text_copy(arena, keys_stmt, 1) orelse continue;
            try keys.append(arena, .{ .table = table, .column = column });
        }
        tables.keys = keys.items;

        var limits: std.ArrayListUnmanaged(Limit) = .empty;
        var choices: std.ArrayListUnmanaged([]const []const u8) = .empty;
        const checks = try tables.prepare(
            \\SELECT sql FROM sqlite_schema WHERE type = 'table'
            \\AND name NOT LIKE 'sqlite\_%' ESCAPE '\'
            \\AND name NOT LIKE 'tiger\_web\_%' ESCAPE '\' ORDER BY name
        );
        defer _ = c.sqlite3_reset(checks);

        while (try step(checks)) {
            const sql = try text_copy(arena, checks, 0) orelse continue;
            try limits_read(arena, sql, &limits);
            try choices_read(arena, sql, &choices);
        }
        tables.limits = limits.items;
        tables.choices = choices.items;
    }

    /// The keys that hold `value` now.
    pub fn holders(tables: *Tables, value: []const u8) !KeySet {
        var found: KeySet = .{};
        for (tables.keys, 0..) |*key, index| {
            const stmt = try tables.prepare_key(key, "SELECT 1 FROM {s} WHERE {s} = ?1 LIMIT 1");
            defer _ = c.sqlite3_reset(stmt);

            try bind_text(stmt, 1, value);
            if (try step(stmt)) found.set(index);
        }
        return found;
    }

    pub fn count(tables: *Tables, key: u32) !u32 {
        const sql = "SELECT count(*) FROM {s} WHERE {s} IS NOT NULL";
        const stmt = try tables.prepare_key(&tables.keys[key], sql);
        defer _ = c.sqlite3_reset(stmt);

        if (!try step(stmt)) return error.TableNotRead;
        return std.math.lossyCast(u32, c.sqlite3_column_int64(stmt, 0));
    }

    /// The value of a key at a place in the key's own order; null when
    /// it is no text a request holds.
    pub fn at(tables: *Tables, arena: std.mem.Allocator, key: u32, place: u32) !?[]const u8 {
        const sql = "SELECT {1s} FROM {0s} WHERE {1s} IS NOT NULL ORDER BY {1s} LIMIT 1 OFFSET ?1";
        const stmt = try tables.prepare_key(&tables.keys[key], sql);
        defer _ = c.sqlite3_reset(stmt);

        if (c.sqlite3_bind_int64(stmt, 1, place) != c.SQLITE_OK) return error.TableNotRead;
        if (!try step(stmt)) return null;
        if (c.sqlite3_column_type(stmt, 0) != c.SQLITE_TEXT) return null;
        const text = (try text_copy(arena, stmt, 0)).?;
        return if (text_fits(text)) text else null;
    }

    pub fn row(tables: *Tables, arena: std.mem.Allocator, key: u32, value: []const u8) !?Row {
        const sql = "SELECT * FROM {s} WHERE {s} = ?1 LIMIT 1";
        const stmt = try tables.prepare_key(&tables.keys[key], sql);
        defer _ = c.sqlite3_reset(stmt);

        try bind_text(stmt, 1, value);
        if (!try step(stmt)) return null;
        var fields: std.ArrayListUnmanaged(Field) = .empty;
        for (0..@intCast(c.sqlite3_column_count(stmt))) |index| {
            const column: c_int = @intCast(index);
            const cell: Cell = switch (c.sqlite3_column_type(stmt, column)) {
                c.SQLITE_INTEGER => .{ .integer = c.sqlite3_column_int64(stmt, column) },
                c.SQLITE_FLOAT => .{ .real = c.sqlite3_column_double(stmt, column) },
                c.SQLITE_TEXT => .{ .text = (try text_copy(arena, stmt, column)).? },
                else => continue,
            };
            if (cell == .text and !text_fits(cell.text)) continue;
            const name = std.mem.span(c.sqlite3_column_name(stmt, column));
            try fields.append(arena, .{ .column = try arena.dupe(u8, name), .cell = cell });
        }
        return .{ .key = key, .value = value, .fields = fields.items };
    }

    /// How many rows of the key's table hold `value` in `column`: 0, 1,
    /// or 2 for more.
    pub fn rows_with(tables: *Tables, key: u32, column: []const u8, value: Cell) !u32 {
        const stmt = try tables.prepare_key(
            &.{ .table = tables.keys[key].table, .column = column },
            "SELECT count(*) FROM (SELECT 1 FROM {s} WHERE {s} = ?1 LIMIT 2)",
        );
        defer _ = c.sqlite3_reset(stmt);

        switch (value) {
            .integer => |integer| if (c.sqlite3_bind_int64(stmt, 1, integer) != c.SQLITE_OK) {
                return error.TableNotRead;
            },
            .real => |real| if (c.sqlite3_bind_double(stmt, 1, real) != c.SQLITE_OK) {
                return error.TableNotRead;
            },
            .text => |text| try bind_text(stmt, 1, text),
        }
        if (!try step(stmt)) return error.TableNotRead;
        return @intCast(c.sqlite3_column_int(stmt, 0));
    }

    /// Prepared once for each table and column. `sql` takes both, quoted.
    fn prepare_key(tables: *Tables, key: *const Key, comptime sql: []const u8) !*c.sqlite3_stmt {
        var buffer: [1024]u8 = undefined;
        var table_buffer: [256]u8 = undefined;
        var column_buffer: [256]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, sql, .{
            try quoted(&table_buffer, key.table),
            try quoted(&column_buffer, key.column),
        }) catch return error.TableNotRead;
        return tables.prepare(text);
    }

    fn prepare(tables: *Tables, sql: []const u8) !*c.sqlite3_stmt {
        const entry = try tables.statements.getOrPut(tables.arena, sql);
        if (entry.found_existing) return entry.value_ptr.*;
        var stmt: ?*c.sqlite3_stmt = null;
        const code = c.sqlite3_prepare_v2(tables.db, sql.ptr, @intCast(sql.len), &stmt, null);
        if (code != c.SQLITE_OK) {
            assert(tables.statements.remove(sql));
            return error.TableNotRead;
        }
        entry.key_ptr.* = try tables.arena.dupe(u8, sql);
        entry.value_ptr.* = stmt.?;
        return stmt.?;
    }
};

/// A name as SQL holds any: in quotes, one in it written twice.
pub fn quoted(buffer: []u8, name: []const u8) ![]const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    writer.writeByte('"') catch return error.TableNotRead;
    for (name) |byte| {
        if (byte == '"') writer.writeByte('"') catch return error.TableNotRead;
        writer.writeByte(byte) catch return error.TableNotRead;
    }
    writer.writeByte('"') catch return error.TableNotRead;
    return stream.getWritten();
}

/// A text that one line of a test can hold as it is: none that is long,
/// is not UTF-8, or has a control character or a `$name` in it.
fn text_fits(text: []const u8) bool {
    if (text.len > text_size_max) return false;
    if (!std.unicode.utf8ValidateSlice(text)) return false;
    for (text) |byte| if (byte < ' ' or byte == '$') return false;
    return true;
}

fn step(stmt: *c.sqlite3_stmt) !bool {
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => error.TableNotRead,
    };
}

/// `value` outlives the statement's run: every caller resets it.
fn bind_text(stmt: *c.sqlite3_stmt, parameter: c_int, value: []const u8) !void {
    const size: c_int = @intCast(value.len);
    const code = c.sqlite3_bind_text(stmt, parameter, value.ptr, size, null);
    if (code != c.SQLITE_OK) return error.TableNotRead;
}

fn text_copy(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt, column: c_int) !?[]const u8 {
    if (c.sqlite3_column_type(stmt, column) == c.SQLITE_NULL) return null;
    const text = c.sqlite3_column_text(stmt, column) orelse return error.OutOfMemory;
    return try arena.dupe(u8, text[0..@intCast(c.sqlite3_column_bytes(stmt, column))]);
}

// =====================================================================
// What the CHECKs say
// =====================================================================

/// `total >= 0`, `hours BETWEEN 1 AND 4`: a word, a comparison and a
/// number. Read as text: what is misread is a number a request tries.
fn limits_read(
    arena: std.mem.Allocator,
    sql: []const u8,
    limits: *std.ArrayListUnmanaged(Limit),
) !void {
    var words = std.mem.tokenizeAny(u8, sql, " \t\r\n(),");
    var column: []const u8 = "";
    while (words.next()) |word| {
        const compares = for ([_][]const u8{ ">=", "<=", ">", "<", "=", "!=" }) |sign| {
            if (std.mem.eql(u8, word, sign)) break true;
        } else false;
        if (compares) {
            const text = words.peek() orelse return;
            const number = std.fmt.parseInt(i64, text, 10) catch continue;
            try limits.append(arena, .{ .column = column, .number = number });
        } else if (std.ascii.eqlIgnoreCase(word, "BETWEEN")) {
            for (0..2) |_| {
                const text = words.next() orelse return;
                if (std.fmt.parseInt(i64, text, 10)) |number| {
                    try limits.append(arena, .{ .column = column, .number = number });
                } else |_| {}
                // Past `AND`.
                if (std.ascii.eqlIgnoreCase(words.peek() orelse return, "AND")) _ = words.next();
            }
        } else {
            column = word;
        }
    }
}

/// `IN ('pending', 'paid')`, with two texts or more.
fn choices_read(
    arena: std.mem.Allocator,
    sql: []const u8,
    choices: *std.ArrayListUnmanaged([]const []const u8),
) !void {
    var pos: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(sql, pos, "IN")) |found| {
        pos = found + "IN".len;
        const open = std.mem.indexOfNonePos(u8, sql, pos, " \t\r\n") orelse return;
        if (sql[open] != '(') continue;
        const close = std.mem.indexOfScalarPos(u8, sql, open, ')') orelse return;
        var texts: std.ArrayListUnmanaged([]const u8) = .empty;
        var parts = std.mem.splitScalar(u8, sql[open + 1 .. close], ',');
        while (parts.next()) |part| {
            const text = std.mem.trim(u8, part, " \t\r\n");
            if (text.len < 3 or text[0] != '\'' or text[text.len - 1] != '\'') continue;
            const inner = text[1 .. text.len - 1];
            if (text_fits(inner)) try texts.append(arena, inner);
        }
        if (texts.items.len > 1) try choices.append(arena, texts.items);
        pos = close;
    }
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// For tests: a database in a file, as a server has one.
pub const TestDatabase = struct {
    path: [:0]const u8,
    db: *c.sqlite3,

    pub fn init(arena: std.mem.Allocator, dir: std.fs.Dir, sql: [:0]const u8) !TestDatabase {
        const folder = try dir.realpathAlloc(arena, ".");
        const path = try std.fmt.allocPrintZ(arena, "{s}/app.db", .{folder});
        var db: ?*c.sqlite3 = null;
        try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path.ptr, &db));
        const database: TestDatabase = .{ .path = path, .db = db.? };
        try database.execute(sql);
        return database;
    }

    pub fn deinit(database: *TestDatabase) void {
        assert(c.sqlite3_close(database.db) == c.SQLITE_OK);
        database.* = undefined;
    }

    pub fn execute(database: *const TestDatabase, sql: [:0]const u8) !void {
        const code = c.sqlite3_exec(database.db, sql.ptr, null, null, null);
        try testing.expectEqual(c.SQLITE_OK, code);
    }
};

test "random tables: the keys, the limits and the lists of a schema" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try TestDatabase.init(arena, tmp.dir,
        \\CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT NOT NULL UNIQUE);
        \\CREATE TABLE pairs (a TEXT, b TEXT, PRIMARY KEY (a, b));
        \\CREATE TABLE orders (id PRIMARY KEY, total INTEGER CHECK (total >= 0),
        \\  hours INTEGER CHECK (hours BETWEEN 1 AND 4),
        \\  state TEXT CHECK (state IN ('', 'open', 'paid')), charge TEXT);
        \\CREATE UNIQUE INDEX charge_once ON orders (charge) WHERE charge != '';
        \\CREATE TABLE tiger_web_log (id TEXT PRIMARY KEY);
        \\CREATE TABLE tigers (id TEXT PRIMARY KEY);
    );
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const keys = [_][2][]const u8{
        .{ "orders", "charge" }, .{ "orders", "id" }, .{ "tigers", "id" },
        .{ "users", "email" },   .{ "users", "id" },
    };
    try testing.expectEqual(keys.len, tables.keys.len);
    for (keys, tables.keys) |expected, key| {
        try testing.expectEqualStrings(expected[0], key.table);
        try testing.expectEqualStrings(expected[1], key.column);
    }
    const limits = [_]Limit{
        .{ .column = "total", .number = 0 },
        .{ .column = "hours", .number = 1 },
        .{ .column = "hours", .number = 4 },
    };
    try testing.expectEqual(limits.len, tables.limits.len);
    for (limits, tables.limits) |expected, limit| {
        try testing.expectEqualStrings(expected.column, limit.column);
        try testing.expectEqual(expected.number, limit.number);
    }
    // The empty text is one a list allows and no person sends.
    try testing.expectEqual(@as(usize, 1), tables.choices.len);
    try testing.expectEqual(@as(usize, 2), tables.choices[0].len);
    try testing.expectEqualStrings("open", tables.choices[0][0]);
}

test "random tables: the rows a request may name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try TestDatabase.init(arena, tmp.dir,
        \\CREATE TABLE a (id TEXT PRIMARY KEY, n INTEGER, r REAL, t TEXT, b BLOB);
        \\CREATE TABLE b (id TEXT PRIMARY KEY, a TEXT);
        \\INSERT INTO a VALUES ('one', 1, 0.5, 'x', x'00'), ('two', 1, NULL, 'a$b', NULL);
        \\INSERT INTO b VALUES ('one', 'one'), ('co' || char(10) || 'st', 'one');
    );
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    try testing.expectEqual(@as(usize, 2), (try tables.holders("one")).count());
    try testing.expect((try tables.holders("two")).is_set(0));
    try testing.expectEqual(@as(usize, 0), (try tables.holders("three")).count());

    try testing.expectEqual(@as(u32, 2), try tables.count(1));
    // A text no line of a test holds is not named.
    try testing.expectEqual(@as(?[]const u8, null), try tables.at(arena, 1, 0));
    try testing.expectEqualStrings("one", (try tables.at(arena, 1, 1)).?);
    try testing.expectEqual(@as(?[]const u8, null), try tables.at(arena, 1, 2));

    const row = (try tables.row(arena, 0, "one")).?;
    try testing.expectEqual(@as(usize, 4), row.fields.len);
    try testing.expectEqual(@as(i64, 1), row.get("n").?.integer);
    try testing.expectEqual(@as(?Cell, null), row.get("b"));
    try testing.expectEqual(@as(?Cell, null), (try tables.row(arena, 0, "two")).?.get("t"));
    try testing.expectEqual(@as(?Row, null), try tables.row(arena, 0, "three"));

    try testing.expectEqual(@as(u32, 2), try tables.rows_with(0, "n", .{ .integer = 1 }));
    try testing.expectEqual(@as(u32, 1), try tables.rows_with(0, "t", .{ .text = "x" }));
    try testing.expectEqual(@as(u32, 0), try tables.rows_with(0, "t", .{ .text = "y" }));
}
