//! A statement as an action gives it, a prefetch's read or a handle's
//! write: its SQL and what is bound to it, in the bytes it crosses the
//! wire in (docs/internal/sidecar-protocol.md, "Type Tags"):
//!
//!     [sql_len: u16 BE][sql][param_count: u8][params: tag, bytes]
//!
//! It is encoded at the call and not kept as given: the text a handler
//! binds may be in a buffer of its own, which is gone when it returns.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const memory = @import("memory.zig");

const wire = protocol.wire;
const TypeTag = wire.TypeTag;

/// Bytes that are no text: as a parameter, and as a column of a row.
pub const Blob = struct { bytes: []const u8 };

/// The place of an encoded statement in `memory.statements`.
pub const Statement = struct {
    start: u32,
    size: u32,

    pub fn bytes(statement: Statement) []const u8 {
        assert(statement.start + statement.size <= memory.statements_used);
        return memory.statements[statement.start..][0..statement.size];
    }

    /// What is bound to it: their number, then each.
    pub fn parameters(statement: Statement) []const u8 {
        const all = statement.bytes();
        return all[2 + std.mem.readInt(u16, all[0..2], .big) ..];
    }

    /// Its SQL, for words about it.
    pub fn sql(statement: Statement) []const u8 {
        const all = statement.bytes();
        const size = std.mem.readInt(u16, all[0..2], .big);
        return sql_shown(all[2..][0..size]);
    }
};

/// The most of a statement said in a refusal: enough to know it by, and
/// little beside `failure_text_max`.
const sql_shown_max = 200;

pub fn sql_shown(sql: []const u8) []const u8 {
    return wire.text_cut(sql, sql_shown_max);
}

/// Refuse SQL the compiler does not know: nothing that a visitor typed, or
/// that an action read, can be in a statement. Each call an action gives SQL
/// is `inline`, which is how it is known here, and nothing else is in it: what
/// it does is a function of its own, compiled once and not for each text.
pub inline fn sql_known(comptime call: []const u8, sql: []const u8) void {
    // A tuple's field is `comptime` when its value is known.
    const known = @typeInfo(@TypeOf(.{sql})).@"struct".fields[0].is_comptime;
    if (!known) @compileError(call ++ ": its SQL is not known when the project is compiled. " ++
        "It has to be, so that nothing a visitor typed can become part of a statement. " ++
        "Write the SQL out, at the call or in a `const`, and give each value as a " ++
        "parameter: `\"... WHERE id = ?1\", .{ctx.id}`. A helper that is given SQL says " ++
        "`comptime sql: []const u8`; for one statement or another, write two calls");
}

/// Encode a statement. Null when it was refused, now or before.
/// `call` is what the action called, for a refusal: `storage.query`.
pub fn encode(call: []const u8, sql: []const u8, parameters: anytype) ?Statement {
    if (memory.refused() != null) return null;
    if (sql.len == 0 or sql.len > wire.sql_max) {
        memory.refuse(.limit, "{s}: the SQL is {d} bytes; it is 1 to {d} (sql_max)", .{
            call, sql.len, wire.sql_max,
        });
        return null;
    }
    return write(call, sql, parameters);
}

/// What a worker asks the server that is no SQL (`worker.zig`, its files):
/// the parameters alone, in a statement's form.
pub fn question(call: []const u8, parameters: anytype) ?Statement {
    if (memory.refused() != null) return null;
    return write(call, "", parameters);
}

fn write(call: []const u8, sql: []const u8, parameters: anytype) ?Statement {
    const fields = comptime parameter_fields(@TypeOf(parameters));
    assert(memory.refused() == null);
    assert(sql.len <= wire.sql_max);
    const start = memory.statements_used;
    var encoder: Encoder = .{ .call = call, .sql = sql };
    encoder.byte(@intCast(sql.len >> 8));
    encoder.byte(@truncate(sql.len));
    encoder.raw(sql);
    encoder.byte(fields.len);
    inline for (fields, 1..) |field, number| {
        encoder.number = number;
        encoder.value(@field(parameters, field.name));
    }
    if (memory.refused() != null) return null;
    assert(memory.statements_used > start);
    return .{ .start = start, .size = memory.statements_used - start };
}

fn parameter_fields(comptime Parameters: type) []const std.builtin.Type.StructField {
    const info = @typeInfo(Parameters);
    if (info != .@"struct" or (!info.@"struct".is_tuple and info.@"struct".fields.len > 0)) {
        @compileError("a statement's parameters are a list, `.{ ctx.id, 20 }`, or `.{}` when " ++
            "it has none; this is " ++ @typeName(Parameters));
    }
    const fields = info.@"struct".fields;
    if (fields.len > wire.parameters_max) {
        @compileError(std.fmt.comptimePrint("a statement takes at most {d} parameters " ++
            "(parameters_max); this has {d}", .{ wire.parameters_max, fields.len }));
    }
    return fields;
}

const Encoder = struct {
    call: []const u8,
    sql: []const u8,
    /// The parameter being written, from 1, as SQL counts them.
    number: u32 = 0,

    fn value(encoder: *Encoder, given: anytype) void {
        const Given = @TypeOf(given);
        if (Given == u128) return encoder.id(given);
        if (Given == Blob) return encoder.sized(.blob, given.bytes);
        switch (@typeInfo(Given)) {
            .null => encoder.tag(.null),
            .optional => if (given) |some| encoder.value(some) else encoder.tag(.null),
            .bool => encoder.integer(@intFromBool(given)),
            .int, .comptime_int => {
                if (@typeInfo(Given) == .int and @typeInfo(Given).int.bits > 64) {
                    @compileError(type_words(Given));
                }
                const fits = std.math.cast(i64, given) orelse
                    return encoder.refuse(.limit, "{d}, past the greatest whole number SQLite " ++
                        "holds", .{given});
                encoder.integer(fits);
            },
            .float, .comptime_float => encoder.float(given),
            .pointer => encoder.text(given),
            else => @compileError(type_words(Given)),
        }
    }

    fn integer(encoder: *Encoder, given: i64) void {
        encoder.tag(.integer);
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(i64, &bytes, given, .little);
        encoder.raw(&bytes);
    }

    fn float(encoder: *Encoder, given: f64) void {
        if (std.math.isNan(given)) {
            return encoder.refuse(.threw, "NaN, which SQLite would store as NULL: give null " ++
                "if that is meant", .{});
        }
        encoder.tag(.float);
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &bytes, @bitCast(given), .little);
        encoder.raw(&bytes);
    }

    fn text(encoder: *Encoder, given: anytype) void {
        const info = @typeInfo(@TypeOf(given)).pointer;
        const text_given = switch (info.size) {
            .slice => info.child == u8,
            .one => @typeInfo(info.child) == .array and
                @typeInfo(info.child).array.child == u8,
            else => false,
        };
        if (!text_given) @compileError(type_words(@TypeOf(given)));
        const bytes: []const u8 = given;
        if (!std.unicode.utf8ValidateSlice(bytes)) {
            return encoder.refuse(.threw, "text that is not UTF-8: bytes are given as " ++
                "`t.Blob{{ .bytes = ... }}`", .{});
        }
        encoder.sized(.text, bytes);
    }

    /// An id is its 32 lowercase hex digits. No id is null, as `ctx.id` is
    /// when the route gave none, and is bound as NULL.
    fn id(encoder: *Encoder, given: u128) void {
        var digits: [32]u8 = undefined;
        stdx.write_uuid_to_buf(&digits, given);
        encoder.sized(.text, &digits);
    }

    fn sized(encoder: *Encoder, kind: TypeTag, bytes: []const u8) void {
        if (bytes.len > wire.cell_value_max) {
            return encoder.refuse(.limit, "{d} bytes; the most is {d} (cell_value_max)", .{
                bytes.len, wire.cell_value_max,
            });
        }
        encoder.tag(kind);
        encoder.byte(@intCast(bytes.len >> 8));
        encoder.byte(@truncate(bytes.len));
        encoder.raw(bytes);
    }

    fn tag(encoder: *Encoder, kind: TypeTag) void {
        encoder.byte(@intFromEnum(kind));
    }

    fn byte(encoder: *Encoder, given: u8) void {
        encoder.raw(&.{given});
    }

    fn raw(encoder: *Encoder, bytes: []const u8) void {
        if (memory.refused() != null) return;
        if (bytes.len > memory.statements_size - memory.statements_used) {
            return memory.refuse(.limit, "{s}: the statements of one request, with their " ++
                "parameters, are more than the {d} bytes an answer holds (frame_max)", .{
                encoder.call, memory.statements_size,
            });
        }
        const target = memory.statements[memory.statements_used..][0..bytes.len];
        stdx.copy_disjoint(.exact, u8, target, bytes);
        memory.statements_used += @intCast(bytes.len);
    }

    fn refuse(
        encoder: *const Encoder,
        class: memory.Class,
        comptime format: []const u8,
        values: anytype,
    ) void {
        assert(encoder.number > 0);
        memory.refuse(class, "{s}: parameter {d} is " ++ format ++ ". The statement: {s}", .{
            encoder.call, encoder.number,
        } ++ values ++ .{sql_shown(encoder.sql)});
    }
};

fn type_words(comptime Given: type) []const u8 {
    return "a statement's parameter cannot be a " ++ @typeName(Given) ++ ". It is null, a bool, " ++
        "a whole number of at most 64 bits, a float, text ([]const u8), an id (u128), " ++
        "t.Blob, or one of them optional";
}
