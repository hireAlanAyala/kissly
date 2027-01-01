//! JSON as an action's values cross in it: a route's data, which the
//! server keeps between the two trips of a request, and the values a page
//! gives the browser.
//!
//! What is written is what `JSON.stringify` writes of the same values,
//! byte for byte (`packages/vectors/json_vectors.json`, "canonical", for
//! a page's): the fields in the order they are declared, no space, the
//! escapes it has, and a number as JavaScript writes it. An id (`u128`)
//! is its 32 lowercase hex digits.
//!
//! What is read is read into the type the action declares: a field it
//! has not, a field that is missing, a value of another kind are refused
//! by name.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const protocol = @import("protocol");

const memory = @import("memory.zig");

/// The deepest a value may nest, its outermost object counted: the page's
/// limit, held for a route's data as well. It bounds the calls of
/// `Writer.value` and of `Reader.value`, which call themselves.
pub const depth_max = protocol.json_depth_max;

/// The largest whole number a JavaScript number holds exactly: 2^53 - 1,
/// `Number.MAX_SAFE_INTEGER`.
const browser_integer_max = (1 << 53) - 1;

/// Whom the JSON is for.
pub const Audience = enum {
    /// The server, which gives it back to the handle.
    data,
    /// The browser. In a document an item is in an inert script, which a
    /// `<` could end; the server takes no control byte, and DEL is one;
    /// U+2028 and U+2029 end a line in older engines. A number past what
    /// JavaScript holds exactly would arrive as another.
    browser,
};

/// Why a value was not written, or not read: said already
/// (`memory.refuse`), and the caller has only to stop.
pub const Refused = error{Refused};

pub const Writer = struct {
    audience: Audience,
    buffer: []u8,
    used: u32 = 0,
    /// What is being written, for a refusal: `the route's data`.
    what: []const u8,

    /// `field` is the name of the field `given` is in, for a refusal.
    pub fn value(writer: *Writer, given: anytype, field: []const u8, depth: u8) Refused!void {
        const Given = @TypeOf(given);
        if (Given == u128) return writer.id(given, field);
        switch (@typeInfo(Given)) {
            .bool => try writer.raw(if (given) "true" else "false"),
            .null => try writer.raw("null"),
            .optional => if (given) |some| {
                try writer.value(some, field, depth);
            } else try writer.raw("null"),
            .int, .comptime_int => try writer.integer(given, field),
            .float, .comptime_float => try writer.float(given, field),
            // `.{ 1, 2 }` is a list; `.{}` an object of nothing.
            .@"struct" => |info| if (info.is_tuple and info.fields.len > 0) {
                try writer.tuple(given, field, depth);
            } else try writer.object(given, field, depth),
            .pointer => if (comptime text_is(Given)) {
                try writer.string(given, field);
            } else try writer.list(given, field, depth),
            else => @compileError(type_words(Given)),
        }
    }

    fn object(writer: *Writer, given: anytype, name: []const u8, depth: u8) Refused!void {
        try writer.depth_check(name, depth);
        try writer.raw("{");
        inline for (@typeInfo(@TypeOf(given)).@"struct".fields, 0..) |field, index| {
            if (index > 0) try writer.raw(",");
            try writer.string(field.name, field.name);
            try writer.raw(":");
            try writer.value(@field(given, field.name), field.name, depth + 1);
        }
        try writer.raw("}");
    }

    fn tuple(writer: *Writer, given: anytype, name: []const u8, depth: u8) Refused!void {
        try writer.depth_check(name, depth);
        try writer.raw("[");
        inline for (given, 0..) |each, index| {
            if (index > 0) try writer.raw(",");
            try writer.value(each, name, depth + 1);
        }
        try writer.raw("]");
    }

    fn list(writer: *Writer, given: anytype, name: []const u8, depth: u8) Refused!void {
        try writer.depth_check(name, depth);
        try writer.raw("[");
        for (given, 0..) |each, index| {
            if (index > 0) try writer.raw(",");
            try writer.value(each, name, depth + 1);
        }
        try writer.raw("]");
    }

    fn depth_check(writer: *const Writer, name: []const u8, depth: u8) Refused!void {
        if (depth < depth_max) return;
        memory.refuse(.threw, "{s}: `{s}` nests deeper than {d} levels", .{
            writer.what, name, depth_max,
        });
        return error.Refused;
    }

    fn integer(writer: *Writer, given: anytype, name: []const u8) Refused!void {
        if (@typeInfo(@TypeOf(given)) == .int and @typeInfo(@TypeOf(given)).int.bits > 64) {
            @compileError(type_words(@TypeOf(given)));
        }
        const wide: i128 = given;
        if (writer.audience == .browser and @abs(wide) > browser_integer_max) {
            memory.refuse(.limit, "{s}: `{s}` is {d}, a whole number past 2^53, where " ++
                "JavaScript rounds: give it as text", .{ writer.what, name, wide });
            return error.Refused;
        }
        var digits: [40]u8 = undefined;
        try writer.raw(std.fmt.bufPrint(&digits, "{d}", .{wide}) catch unreachable);
    }

    fn float(writer: *Writer, given: f64, name: []const u8) Refused!void {
        if (!std.math.isFinite(given)) {
            memory.refuse(.threw, "{s}: `{s}` is {d}, which JSON has no way to say", .{
                writer.what, name, given,
            });
            return error.Refused;
        }
        var digits: [float_size_max]u8 = undefined;
        try writer.raw(float_text(&digits, given));
    }

    fn id(writer: *Writer, given: u128, name: []const u8) Refused!void {
        if (given == 0) {
            memory.refuse(.threw, "{s}: `{s}` is an id of zero, which is no id: make the " ++
                "field optional and give null", .{ writer.what, name });
            return error.Refused;
        }
        var digits: [32]u8 = undefined;
        stdx.write_uuid_to_buf(&digits, given);
        try writer.raw("\"");
        try writer.raw(&digits);
        try writer.raw("\"");
    }

    pub fn string(writer: *Writer, text: []const u8, name: []const u8) Refused!void {
        if (!std.unicode.utf8ValidateSlice(text)) {
            memory.refuse(.threw, "{s}: `{s}` is text that is not UTF-8", .{ writer.what, name });
            return error.Refused;
        }
        try writer.raw("\"");
        var start: usize = 0;
        for (text, 0..) |byte, index| {
            const escape = writer.escape_of(byte, text[index..]) orelse continue;
            // U+2028 and U+2029 are three bytes; the rest are one.
            const size: usize = if (byte == 0xe2) 3 else 1;
            assert(index >= start);
            try writer.raw(text[start..index]);
            try writer.raw(escape.slice());
            start = index + size;
        }
        try writer.raw(text[start..]);
        try writer.raw("\"");
    }

    const Escape = struct {
        bytes: [6]u8,
        size: u8,

        fn of(text: []const u8) Escape {
            var escape: Escape = .{ .bytes = @splat(0), .size = @intCast(text.len) };
            stdx.copy_disjoint(.inexact, u8, &escape.bytes, text);
            return escape;
        }

        fn slice(escape: *const Escape) []const u8 {
            return escape.bytes[0..escape.size];
        }
    };

    /// How the character that begins with `byte` is written, when it is
    /// not written as it is. `rest` is the text from `byte` on.
    fn escape_of(writer: *const Writer, byte: u8, rest: []const u8) ?Escape {
        assert(rest[0] == byte);
        switch (byte) {
            '"' => return Escape.of("\\\""),
            '\\' => return Escape.of("\\\\"),
            0x08 => return Escape.of("\\b"),
            0x0c => return Escape.of("\\f"),
            '\n' => return Escape.of("\\n"),
            '\r' => return Escape.of("\\r"),
            '\t' => return Escape.of("\\t"),
            0x00...0x07, 0x0b, 0x0e...0x1f => {
                var escape = Escape.of("\\u0000");
                const hex = "0123456789abcdef";
                escape.bytes[4] = hex[byte >> 4];
                escape.bytes[5] = hex[byte & 0xf];
                return escape;
            },
            else => {},
        }
        if (writer.audience != .browser) return null;
        if (byte == '<') return Escape.of("\\u003c");
        if (byte == 0x7f) return Escape.of("\\u007f");
        if (std.mem.startsWith(u8, rest, "\u{2028}")) return Escape.of("\\u2028");
        if (std.mem.startsWith(u8, rest, "\u{2029}")) return Escape.of("\\u2029");
        return null;
    }

    pub fn raw(writer: *Writer, text: []const u8) Refused!void {
        if (text.len > writer.buffer.len - writer.used) {
            memory.refuse(.limit, "{s}: it is more than {d} bytes of JSON", .{
                writer.what, writer.buffer.len,
            });
            return error.Refused;
        }
        stdx.copy_disjoint(.exact, u8, writer.buffer[writer.used..][0..text.len], text);
        writer.used += @intCast(text.len);
    }
};

fn text_is(comptime Given: type) bool {
    const info = @typeInfo(Given).pointer;
    if (info.size == .slice) return info.child == u8;
    // A string literal: a pointer to an array of bytes.
    return info.size == .one and @typeInfo(info.child) == .array and
        @typeInfo(info.child).array.child == u8;
}

fn type_words(comptime Given: type) []const u8 {
    return "a value of type " ++ @typeName(Given) ++ " has no JSON here. It is a bool, a whole " ++
        "number of at most 64 bits, an id (u128), a float, text ([]const u8), a list or a " ++
        "struct of these, or one of them optional";
}

/// The most bytes of a float as JavaScript writes it: a sign, 17 digits,
/// `0.` and five zeros before them, or 21 digits, or `e-324` after.
pub const float_size_max = 32;

/// A finite float as `Number.prototype.toString` writes it (ECMA-262,
/// "Number::toString"): the fewest digits that read back as the same
/// number, in full from 1e-6 up to 1e21, else with an exponent.
pub fn float_text(buffer: *[float_size_max]u8, given: f64) []const u8 {
    assert(std.math.isFinite(given));
    // Zero, and the zero below it: JSON has one.
    if (given == 0) return "0";
    // `d.ddde-dd`: the same fewest digits, in another form.
    var scientific: [std.fmt.format_float.bufferSize(.scientific, f64)]u8 = undefined;
    const shortest = std.fmt.format_float.formatFloat(&scientific, @abs(given), .{
        .mode = .scientific,
    }) catch unreachable;
    const e_index = std.mem.indexOfScalar(u8, shortest, 'e').?;
    const exponent = std.fmt.parseInt(i32, shortest[e_index + 1 ..], 10) catch unreachable;
    var digits: [17]u8 = undefined;
    var digits_count: u8 = 0;
    for (shortest[0..e_index]) |char| {
        if (char == '.') continue;
        digits[digits_count] = char;
        digits_count += 1;
    }
    assert(digits_count >= 1);

    var stream = std.io.fixedBufferStream(buffer);
    float_write(stream.writer(), given < 0, digits[0..digits_count], exponent) catch unreachable;
    return stream.getWritten();
}

/// `digits` are the number's, its point after the first of them moved
/// `exponent` places to the right.
fn float_write(w: anytype, negative: bool, digits: []const u8, exponent: i32) !void {
    assert(digits.len > 0);
    assert(digits.len <= 17);
    if (negative) try w.writeByte('-');
    // Where the point is: after this many digits.
    const point = exponent + 1;
    if (point > 21 or point < -5) {
        try w.writeByte(digits[0]);
        if (digits.len > 1) try w.print(".{s}", .{digits[1..]});
        const sign: u8 = if (exponent < 0) '-' else '+';
        return w.print("e{c}{d}", .{ sign, @abs(exponent) });
    }
    if (point <= 0) {
        try w.writeAll("0.");
        try w.writeByteNTimes('0', @intCast(-point));
        return w.writeAll(digits);
    }
    const whole: usize = @intCast(point);
    if (digits.len <= whole) {
        try w.writeAll(digits);
        return w.writeByteNTimes('0', whole - digits.len);
    }
    try w.print("{s}.{s}", .{ digits[0..whole], digits[whole..] });
}

/// Read `text` as `Value`, its strings and lists in the CALL's memory.
/// `what` names it in a refusal.
pub fn read(comptime Value: type, text: []const u8, what: []const u8) Refused!Value {
    comptime assert(@typeInfo(Value) == .@"struct");
    var scanner = std.json.Scanner.initCompleteInput(memory.allocator(), text);
    var reader: Reader = .{ .scanner = &scanner, .what = what };
    const value = try reader.value(Value, "", 0);
    if (try reader.next() != .end_of_document) return reader.malformed();
    return value;
}

/// The same, and a field `Value` has no place for is passed over: for
/// what the server writes, and may come to write more of.
pub fn read_lenient(comptime Value: type, text: []const u8, what: []const u8) Refused!Value {
    comptime assert(@typeInfo(Value) == .@"struct");
    var scanner = std.json.Scanner.initCompleteInput(memory.allocator(), text);
    var reader: Reader = .{ .scanner = &scanner, .what = what, .lenient = true };
    const value = try reader.value(Value, "", 0);
    if (try reader.next() != .end_of_document) return reader.malformed();
    return value;
}

const Reader = struct {
    scanner: *std.json.Scanner,
    what: []const u8,
    lenient: bool = false,

    fn value(reader: *Reader, comptime Value: type, name: []const u8, depth: u8) Refused!Value {
        if (Value == u128) return reader.id(name);
        switch (@typeInfo(Value)) {
            .optional => |info| {
                if (try reader.peek() == .null) {
                    assert(try reader.next() == .null);
                    return null;
                }
                return try reader.value(info.child, name, depth);
            },
            .bool => return switch (try reader.next()) {
                .true => true,
                .false => false,
                else => reader.unfit(name, "true or false"),
            },
            .int => |info| {
                if (info.bits > 64) @compileError(type_words(Value));
                const text = switch (try reader.next()) {
                    .number, .allocated_number => |text| text,
                    else => return reader.unfit(name, "a whole number"),
                };
                return std.fmt.parseInt(Value, text, 10) catch
                    reader.unfit(name, "a whole number of type " ++ @typeName(Value));
            },
            .float => {
                const text = switch (try reader.next()) {
                    .number, .allocated_number => |text| text,
                    else => return reader.unfit(name, "a number"),
                };
                return std.fmt.parseFloat(Value, text) catch unreachable;
            },
            .pointer => |info| {
                if (info.size != .slice or !info.is_const) @compileError(type_words(Value));
                if (info.child == u8) return reader.string(name);
                return reader.list(info.child, name, depth);
            },
            .@"struct" => return reader.object(Value, name, depth),
            else => @compileError(type_words(Value)),
        }
    }

    fn object(reader: *Reader, comptime Value: type, name: []const u8, depth: u8) Refused!Value {
        const fields = @typeInfo(Value).@"struct".fields;
        try reader.depth_check(name, depth);
        if (try reader.next() != .object_begin) return reader.unfit(name, "an object");
        var made: Value = undefined;
        var seen: [fields.len]bool = @splat(false);
        // Each turn takes a key and its value out of the text.
        while (true) {
            const key = switch (try reader.next()) {
                .object_end => break,
                .string, .allocated_string => |key| key,
                else => return reader.malformed(),
            };
            inline for (fields, 0..) |field, index| {
                if (std.mem.eql(u8, key, field.name)) {
                    if (seen[index]) return reader.unfit(field.name, "there once");
                    seen[index] = true;
                    @field(made, field.name) =
                        try reader.value(field.type, field.name, depth + 1);
                    break;
                }
            } else {
                if (!reader.lenient) {
                    memory.refuse(.threw, "{s} has `{s}`, and {s} has no such field", .{
                        reader.what, key, short_name(Value),
                    });
                    return error.Refused;
                }
                reader.scanner.skipValue() catch return reader.malformed();
            }
        }
        inline for (fields, 0..) |field, index| {
            if (!seen[index]) {
                if (@typeInfo(field.type) == .optional) {
                    @field(made, field.name) = null;
                } else {
                    memory.refuse(.threw, "{s} has no `{s}`, which {s} has", .{
                        reader.what, field.name, short_name(Value),
                    });
                    return error.Refused;
                }
            }
        }
        return made;
    }

    fn list(
        reader: *Reader,
        comptime Value: type,
        name: []const u8,
        depth: u8,
    ) Refused![]const Value {
        try reader.depth_check(name, depth);
        if (try reader.next() != .array_begin) return reader.unfit(name, "a list");
        var values: std.ArrayListUnmanaged(Value) = .empty;
        // Each turn takes a value out of the text.
        while (try reader.peek() != .array_end) {
            const each = try reader.value(Value, name, depth + 1);
            values.append(memory.allocator(), each) catch return reader.full();
        }
        assert(try reader.next() == .array_end);
        return values.items;
    }

    fn depth_check(reader: *const Reader, name: []const u8, depth: u8) Refused!void {
        if (depth < depth_max) return;
        memory.refuse(.threw, "{s}: `{s}` nests deeper than {d} levels", .{
            reader.what, name, depth_max,
        });
        return error.Refused;
    }

    fn string(reader: *Reader, name: []const u8) Refused![]const u8 {
        return switch (try reader.next()) {
            .string, .allocated_string => |text| text,
            else => reader.unfit(name, "text"),
        };
    }

    fn id(reader: *Reader, name: []const u8) Refused!u128 {
        const digits = try reader.string(name);
        const found = stdx.parse_uuid(digits) orelse 0;
        if (found == 0) return reader.unfit(name, "an id, 32 lowercase hex digits");
        return found;
    }

    fn next(reader: *Reader) Refused!std.json.Token {
        // A string with no escape is where it is in the text; one with an
        // escape is decoded into the CALL's memory.
        return reader.scanner.nextAlloc(memory.allocator(), .alloc_if_needed) catch |err|
            switch (err) {
                error.OutOfMemory => reader.full(),
                else => reader.malformed(),
            };
    }

    fn peek(reader: *Reader) Refused!std.json.TokenType {
        return reader.scanner.peekNextTokenType() catch reader.malformed();
    }

    fn unfit(reader: *const Reader, name: []const u8, wanted: []const u8) Refused {
        if (name.len == 0) {
            memory.refuse(.threw, "{s} is not {s}", .{ reader.what, wanted });
        } else {
            memory.refuse(.threw, "{s}: `{s}` is not {s}", .{ reader.what, name, wanted });
        }
        return error.Refused;
    }

    fn malformed(reader: *const Reader) Refused {
        memory.refuse(.call_unreadable, "{s} is not JSON", .{reader.what});
        return error.Refused;
    }

    fn full(_: *const Reader) Refused {
        memory.refuse_full();
        return error.Refused;
    }
};

/// A type's name without the file it is in: `Data`, of `notes.Data`.
fn short_name(comptime Named: type) []const u8 {
    const full = @typeName(Named);
    // The type of a struct written in place is named by all of it.
    if (std.mem.indexOfAny(u8, full, "({") != null) return "its type";
    const dot = std.mem.lastIndexOfScalar(u8, full, '.') orelse return full;
    return full[dot + 1 ..];
}
