//! What an action's prefetch and handle are given: `storage`, which takes
//! the reads a prefetch asks for, and `db`, which takes a handle's
//! writes. Neither touches a database. The server runs the reads and
//! sends the rows; it applies the writes when the answer is whole.

const std = @import("std");
const assert = std.debug.assert;
const protocol = @import("protocol");

const branches = @import("branches.zig");
const encode = @import("encode.zig");
const memory = @import("memory.zig");
const statement = @import("statement.zig");

const wire = protocol.wire;
const Blob = statement.Blob;
const Statement = statement.Statement;

/// One read a prefetch asked for: its number, and in its type the row it
/// gives. A prefetch returns it in the field the row is for.
pub fn QueryType(comptime Row: type) type {
    return struct {
        number: u8,

        pub const row = Row;
        pub const mode: wire.QueryMode = .query;
    };
}

/// One read of a list: its number, in its type the row, and the most rows
/// it may give.
pub fn QueryAllType(comptime Row: type) type {
    return struct {
        number: u8,
        max: u32,

        pub const row = Row;
        pub const mode: wire.QueryMode = .query_all;
    };
}

/// What fills a field of a prefetch's struct: one row, `?Row`, or a list
/// of them, `[]const Row`. Null for a field of any other type.
pub const Read = struct {
    row: type,
    list: bool,

    pub fn of(comptime Field: type) ?Read {
        const Child, const list = switch (@typeInfo(Field)) {
            .optional => |info| .{ info.child, false },
            // Not a slice that a phase could write on: what it wrote, a
            // later one would read.
            .pointer => |info| if (info.size == .slice and info.is_const)
                .{ info.child, true }
            else
                return null,
            else => return null,
        };
        return if (@typeInfo(Child) == .@"struct") .{ .row = Child, .list = list } else null;
    }
};

/// What a prefetch returns: the fields of `Prefetch`, each the read that
/// fills it. A field `?Row` is filled by a `query` of `Row`, a field
/// `[]const Row` by a `query_all`; another row does not compile.
pub fn QueriesType(comptime Prefetch: type) type {
    const fields = comptime prefetch_fields(Prefetch);
    var made: [fields.len]std.builtin.Type.StructField = undefined;
    for (fields, &made) |field, *out| {
        const read = Read.of(field.type).?;
        const Marker = if (read.list) QueryAllType(read.row) else QueryType(read.row);
        out.* = .{
            .name = field.name,
            .type = Marker,
            .default_value_ptr = null,
            .is_comptime = false,
            .alignment = @alignOf(Marker),
        };
    }
    return @Type(.{ .@"struct" = .{
        .layout = .auto,
        .fields = &made,
        .decls = &.{},
        .is_tuple = false,
    } });
}

/// The fields of a prefetch's struct, each a read: refused in words when
/// one is not.
pub fn prefetch_fields(comptime Prefetch: type) []const std.builtin.Type.StructField {
    @setEvalBranchQuota(branches.action_max);
    if (@typeInfo(Prefetch) != .@"struct") {
        @compileError("a prefetch's rows are a struct, a field for each read, " ++
            "`pub const Prefetch = struct { item: ?ItemRow };`; this is " ++ @typeName(Prefetch));
    }
    const fields = @typeInfo(Prefetch).@"struct".fields;
    if (fields.len > wire.queries_max) {
        @compileError(std.fmt.comptimePrint("{s} has {d} reads; a prefetch makes at most {d} " ++
            "(queries_max)", .{ @typeName(Prefetch), fields.len, wire.queries_max }));
    }
    for (fields) |field| {
        if (field.name.len > wire.prefetch_key_max) {
            @compileError(std.fmt.comptimePrint("a field of {s} has a name of {d} bytes; the " ++
                "most is {d} (prefetch_key_max)", .{
                @typeName(Prefetch), field.name.len, wire.prefetch_key_max,
            }));
        }
        const read = Read.of(field.type) orelse @compileError("the field `" ++ field.name ++
            "` of " ++ @typeName(Prefetch) ++ " is a " ++ @typeName(field.type) ++ ", which no " ++
            "read gives: write `?Row` for one row, or `[]const Row` for a list. A value that " ++
            "is no row belongs in the route's data");
        row_check(read.row);
    }
    return fields;
}

/// Refuse a row whose fields no column can fill.
pub fn row_check(comptime Row: type) void {
    if (@typeInfo(Row) != .@"struct" or @typeInfo(Row).@"struct".is_tuple) {
        @compileError("a row is a struct, a field for each column; this is " ++ @typeName(Row));
    }
    const fields = @typeInfo(Row).@"struct".fields;
    if (fields.len == 0 or fields.len > wire.columns_max) {
        @compileError(std.fmt.comptimePrint("the row {s} has {d} fields; a row has 1 to {d} " ++
            "columns (columns_max)", .{ @typeName(Row), fields.len, wire.columns_max }));
    }
    for (fields) |field| {
        if (!column_type_is(field.type)) @compileError("the field `" ++ field.name ++
            "` of the row " ++ @typeName(Row) ++ " is a " ++ @typeName(field.type) ++
            ", which no column gives. It is a bool, a whole number of at most 64 bits, a " ++
            "float, text ([]const u8), an id (u128), t.Blob, or one of them optional, for a " ++
            "column that may be NULL");
    }
}

fn column_type_is(comptime Column: type) bool {
    if (Column == u128 or Column == Blob or Column == []const u8) return true;
    return switch (@typeInfo(Column)) {
        .bool => true,
        .int => |int| int.bits >= 1 and int.bits <= 64,
        .float => |float| float.bits == 32 or float.bits == 64,
        .optional => |optional| @typeInfo(optional.child) != .optional and
            column_type_is(optional.child),
        else => false,
    };
}

/// The reads of one prefetch, in the order it asked for them.
pub const Storage = struct {
    asked: [wire.queries_max]Statement = undefined,
    count: u8 = 0,

    /// One row, or null when there is none. The SQL is known when the
    /// project is compiled, here and in every call that takes it.
    pub inline fn query(
        storage: *Storage,
        comptime Row: type,
        sql: []const u8,
        parameters: anytype,
    ) QueryType(Row) {
        statement.sql_known("storage.query", sql);
        return row_ask(storage, Row, sql, parameters);
    }

    /// Every row, at most `max` of them: one more fails the request, so
    /// the SQL has a LIMIT of no more than `max`.
    pub inline fn query_all(
        storage: *Storage,
        comptime Row: type,
        comptime max: u32,
        sql: []const u8,
        parameters: anytype,
    ) QueryAllType(Row) {
        statement.sql_known("storage.query_all", sql);
        return list_ask(storage, Row, max, sql, parameters);
    }

    /// The read's number, from 0. Of one that was refused it means
    /// nothing: the request fails when the prefetch returns.
    fn ask(storage: *Storage, call: []const u8, sql: []const u8, parameters: anytype) u8 {
        assert(storage.count <= wire.queries_max);
        if (storage.count == wire.queries_max) {
            memory.refuse(.limit, "{s}: a prefetch makes at most {d} reads (queries_max)", .{
                call, wire.queries_max,
            });
            return 0;
        }
        const encoded = statement.encode(call, sql, parameters) orelse return 0;
        const number = storage.count;
        storage.asked[number] = encoded;
        storage.count += 1;
        return number;
    }
};

/// The writes of one handle, in the order it made them.
pub const Db = struct {
    writes: [wire.writes_max]Write = undefined,
    count: u8 = 0,

    const Write = struct { statement: Statement, rows: encode.RowsExpected };

    /// Write when the answer is saved. `options` says the rows the
    /// statement changes: `.{ .rows = 1 }`, or `.{ .rows = .any }` for a
    /// write that may rightly change any number. It is `.{}` for an
    /// INSERT of one row, which makes that row or fails; for any other the
    /// build asks for the rows.
    pub inline fn execute(
        db: *Db,
        sql: []const u8,
        parameters: anytype,
        options: anytype,
    ) void {
        statement.sql_known("db.execute", sql);
        write_add(db, sql, parameters, options);
    }
};

// What a call does with SQL it was given: the adapter's own, and its tests',
// whose SQL is read from the shared vectors. An action cannot name these: it
// gives its SQL to a call above, which refuses what is not known.

pub fn row_ask(
    storage: *Storage,
    comptime Row: type,
    sql: []const u8,
    parameters: anytype,
) QueryType(Row) {
    comptime row_check(Row);
    return .{ .number = storage.ask("storage.query", sql, parameters) };
}

pub fn list_ask(
    storage: *Storage,
    comptime Row: type,
    comptime max: u32,
    sql: []const u8,
    parameters: anytype,
) QueryAllType(Row) {
    comptime row_check(Row);
    if (max == 0) @compileError("storage.query_all: a list of at most 0 rows holds none");
    return .{ .number = storage.ask("storage.query_all", sql, parameters), .max = max };
}

pub fn write_add(
    db: *Db,
    sql: []const u8,
    parameters: anytype,
    options: anytype,
) void {
    assert(db.count <= wire.writes_max);
    if (db.count == wire.writes_max) {
        return memory.refuse(.limit, "db.execute: a handle makes at most {d} writes " ++
            "(writes_max)", .{wire.writes_max});
    }
    const rows = rows_expected(options) orelse return;
    const encoded = statement.encode("db.execute", sql, parameters) orelse return;
    db.writes[db.count] = .{ .statement = encoded, .rows = rows };
    db.count += 1;
}

/// The rows a write's options say. Null when they were refused.
fn rows_expected(options: anytype) ?encode.RowsExpected {
    const Options = @TypeOf(options);
    const info = @typeInfo(Options);
    if (info != .@"struct") @compileError(rows_words ++ ". This is " ++ @typeName(Options));
    const fields = info.@"struct".fields;
    if (fields.len == 0) return .{};
    if (fields.len > 1 or comptime !std.mem.eql(u8, fields[0].name, "rows")) {
        @compileError(rows_words ++ ". This has `" ++ fields[0].name ++ "`");
    }
    const Rows = @TypeOf(options.rows);
    switch (@typeInfo(Rows)) {
        .enum_literal => {
            if (options.rows != .any) @compileError(rows_words ++ ". This is `." ++
                @tagName(options.rows) ++ "`");
            return .{ .kind = .any };
        },
        .comptime_int => {
            if (options.rows < 0 or options.rows > std.math.maxInt(u32)) {
                @compileError(std.fmt.comptimePrint("{s}. This is {d}", .{
                    rows_words, options.rows,
                }));
            }
            return .{ .kind = .exactly, .count = options.rows };
        },
        .int => {
            const count = std.math.cast(u32, options.rows) orelse {
                memory.refuse(.limit, "db.execute: it says it changes {d} rows; a write " ++
                    "says 0 to {d}, or .any", .{ options.rows, std.math.maxInt(u32) });
                return null;
            };
            return .{ .kind = .exactly, .count = count };
        },
        else => @compileError(rows_words ++ ". This is " ++ @typeName(Rows)),
    }
}

const rows_words = "a write's third argument says the rows it changes: `.{ .rows = 1 }`, a " ++
    "whole number of at most 32 bits, `.{ .rows = .any }`, or `.{}` for an INSERT of one row";
