//! The rows of a CALL, read into the fields of an action's prefetch.
//!
//! A row set is the columns' names and then the rows. Each column goes to
//! the field of its name: a column with no field, a field with no column,
//! a value that is not of its field's type and more rows than its
//! `query_all` says are refused, naming the read and the column. What is wrong then
//! is the SQL or the row's type, and the process goes on.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const memory = @import("memory.zig");
const statement = @import("statement.zig");
const storage = @import("storage.zig");

const wire = protocol.wire;

/// The largest whole number a float holds exactly, with every one below.
const float_integer_max = 1 << 53;

/// The rows of a CALL's args, and how far they are read.
pub const Rows = struct {
    bytes: []const u8,
    pos: usize,
    /// What asked for a list, for the words of one that is too long.
    asked: []const u8 = "storage.query_all",

    /// One row set, of a read of one row: a worker's. `name` is what the
    /// read is called in a refusal.
    pub fn one(rows: *Rows, comptime Row: type, name: []const u8) ?Row {
        var row: ?Row = null;
        rows.row_read(Row, &row, name);
        return row;
    }

    /// One row set, of a read of a list of at most `max` rows.
    pub fn list(rows: *Rows, comptime Row: type, name: []const u8, max: u32) []const Row {
        var all: []const Row = &.{};
        rows.list_read(Row, &all, name, max);
        return all;
    }

    /// Refuse bytes after the last row set.
    pub fn end(rows: *const Rows, name: []const u8) void {
        if (memory.refused() != null or rows.pos == rows.bytes.len) return;
        memory.refuse(.call_unreadable, "`{s}`: {d} bytes are left after its rows", .{
            name, rows.bytes.len - rows.pos,
        });
    }

    /// Read every row set into `prefetched`, in the order of its fields:
    /// the order the first trip gave the reads in. `rows_max` is the most
    /// rows of each. A list's rows are in the CALL's memory, as their
    /// texts are.
    pub fn read_all(
        rows: *Rows,
        comptime Prefetch: type,
        rows_max: *const [@typeInfo(Prefetch).@"struct".fields.len]u32,
        prefetched: *Prefetch,
    ) void {
        const fields = @typeInfo(Prefetch).@"struct".fields;
        const count = if (rows.pos < rows.bytes.len) rows.bytes[rows.pos] else {
            return memory.refuse(.call_unreadable, "the CALL ends before its row sets", .{});
        };
        rows.pos += 1;
        if (count != fields.len) {
            return memory.refuse(.call_unreadable, "the server sent {d} row sets for the {d} " ++
                "reads of the prefetch", .{ count, fields.len });
        }
        inline for (fields, rows_max) |field, max| {
            const read = comptime storage.Read.of(field.type).?;
            const into = &@field(prefetched, field.name);
            if (read.list) {
                rows.list_read(read.row, into, field.name, max);
            } else {
                assert(max == 1);
                rows.row_read(read.row, into, field.name);
            }
            if (memory.refused() != null) return;
        }
        if (rows.pos != rows.bytes.len) {
            memory.refuse(.call_unreadable, "the CALL has {d} bytes after its rows", .{
                rows.bytes.len - rows.pos,
            });
        }
    }

    fn row_read(rows: *Rows, comptime Row: type, into: *?Row, name: []const u8) void {
        into.* = null;
        const header = rows.header_read(Row, name) orelse return;
        if (header.rows == 0) return;
        if (header.rows > 1) {
            return memory.refuse(.call_unreadable, "`{s}`: {d} rows for a read of one", .{
                name, header.rows,
            });
        }
        into.* = rows.cells_read(Row, &header.columns, name, 0);
    }

    fn list_read(
        rows: *Rows,
        comptime Row: type,
        into: *[]const Row,
        name: []const u8,
        max: u32,
    ) void {
        into.* = &.{};
        const header = rows.header_read(Row, name) orelse return;
        if (header.rows > max) {
            return memory.refuse(.limit, "`{s}`: {d} rows, and its {s} gives at most {d}: " ++
                "give the SQL a LIMIT of no more", .{ name, header.rows, rows.asked, max });
        }
        // A cell is a byte at least: more rows than there are bytes for is
        // a CALL that ends early, and not one that is too large.
        assert(rows.pos <= rows.bytes.len);
        if (header.rows > (rows.bytes.len - rows.pos) / header.columns.len) {
            return rows.unreadable(name);
        }
        const made = memory.allocator().alloc(Row, header.rows) catch
            return memory.refuse_full();
        for (made, 0..) |*row, index| {
            row.* = rows.cells_read(Row, &header.columns, name, index) orelse return;
        }
        into.* = made;
    }

    fn HeaderType(comptime Row: type) type {
        return struct {
            /// The field each column goes to.
            columns: [@typeInfo(Row).@"struct".fields.len]u8,
            rows: u32,
        };
    }

    fn header_read(rows: *Rows, comptime Row: type, name: []const u8) ?HeaderType(Row) {
        const fields = @typeInfo(Row).@"struct".fields;
        const header = wire.read_row_set_header(rows.bytes, rows.pos) orelse {
            rows.unreadable(name);
            return null;
        };
        var made: HeaderType(Row) = .{ .columns = undefined, .rows = 0 };
        var filled: [fields.len]bool = @splat(false);
        for (header.columns[0..header.count], 0..) |column, column_index| {
            const field_index: u8 = inline for (fields, 0..) |field, index| {
                if (std.mem.eql(u8, field.name, column.name)) break index;
            } else {
                memory.refuse(.threw, "`{s}`: the read gives a column `{s}`, and the row's " ++
                    "type has no such field", .{ name, column.name });
                return null;
            };
            if (filled[field_index]) {
                memory.refuse(.threw, "`{s}`: the read gives the column `{s}` twice", .{
                    name, column.name,
                });
                return null;
            }
            filled[field_index] = true;
            made.columns[column_index] = field_index;
        }
        inline for (fields, 0..) |field, index| {
            if (!filled[index]) {
                memory.refuse(.threw, "`{s}`: the row's type has a field `{s}`, and the read " ++
                    "gives no such column", .{ name, field.name });
                return null;
            }
        }
        // Each column a field of its own, and each field filled.
        assert(header.count == fields.len);
        const count = wire.read_row_count(rows.bytes, header.pos) orelse {
            rows.unreadable(name);
            return null;
        };
        rows.pos = count.pos;
        made.rows = count.count;
        return made;
    }

    fn cells_read(
        rows: *Rows,
        comptime Row: type,
        columns: []const u8,
        name: []const u8,
        row_index: usize,
    ) ?Row {
        const fields = @typeInfo(Row).@"struct".fields;
        assert(columns.len == fields.len);
        var row: Row = undefined;
        for (columns) |field_index| {
            const read = wire.read_value(rows.bytes, rows.pos) orelse {
                rows.unreadable(name);
                return null;
            };
            rows.pos = read.pos;
            inline for (fields, 0..) |field, index| {
                if (index == field_index) {
                    if (cell_fit(field.type, read.value)) |fit| {
                        @field(row, field.name) = fit;
                    } else {
                        cell_refuse(field.type, read.value, name, field.name, row_index);
                        return null;
                    }
                }
            }
        }
        return row;
    }

    fn unreadable(rows: *const Rows, name: []const u8) void {
        memory.refuse(.call_unreadable, "`{s}`: its rows cannot be read, at byte {d} of the " ++
            "CALL's args", .{ name, rows.pos });
    }
};

/// `value` as a `Column`, or null when it is not one.
fn cell_fit(comptime Column: type, value: wire.Value) ?Column {
    if (@typeInfo(Column) == .optional) {
        if (value == .null) return @as(Column, null);
        return cell_fit(@typeInfo(Column).optional.child, value) orelse return null;
    }
    switch (Column) {
        u128 => {
            if (value != .text) return null;
            const id = stdx.parse_uuid(value.text) orelse return null;
            return if (id == 0) null else id;
        },
        []const u8 => return if (value == .text) value.text else null,
        statement.Blob => return if (value == .blob) .{ .bytes = value.blob } else null,
        // SQLite has no booleans: they are kept as 0 and 1.
        bool => return if (value == .integer) switch (value.integer) {
            0 => false,
            1 => true,
            else => null,
        } else null,
        else => {},
    }
    switch (@typeInfo(Column)) {
        .int => return if (value == .integer) std.math.cast(Column, value.integer) else null,
        // `COALESCE(weight, 0)` gives a whole number for some rows: the
        // same number, as long as a float holds it.
        .float => return switch (value) {
            .float => |float| @floatCast(float),
            .integer => |integer| if (@abs(integer) <= float_integer_max)
                @floatFromInt(integer)
            else
                null,
            else => null,
        },
        // `storage.row_check` had every field of the row.
        else => comptime unreachable,
    }
}

fn cell_refuse(
    comptime Column: type,
    value: wire.Value,
    name: []const u8,
    column: []const u8,
    row_index: usize,
) void {
    const row_number = row_index + 1;
    switch (value) {
        .integer => |integer| memory.refuse(.threw, "`{s}`: the column `{s}` of row {d} is {d}, " ++
            "which is no {s}", .{ name, column, row_number, integer, @typeName(Column) }),
        .null => memory.refuse(.threw, "`{s}`: the column `{s}` of row {d} is NULL, and its " ++
            "field is a {s}: make it optional", .{ name, column, row_number, @typeName(Column) }),
        // Not what it holds: that may be a visitor's, and this is a log.
        .text, .blob => |bytes| memory.refuse(.threw, "`{s}`: the column `{s}` of row {d} is a " ++
            "{s} of {d} bytes, which is no {s}", .{
            name, column, row_number, @tagName(value), bytes.len, column_words(Column),
        }),
        .float => memory.refuse(.threw, "`{s}`: the column `{s}` of row {d} is a float, which " ++
            "is no {s}", .{ name, column, row_number, @typeName(Column) }),
    }
}

fn column_words(comptime Column: type) []const u8 {
    return switch (Column) {
        u128, ?u128 => "id of 32 lowercase hex digits (u128)",
        else => @typeName(Column),
    };
}
