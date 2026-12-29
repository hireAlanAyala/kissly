//! The packed files that are fields of a call's data
//! (`docs/plans/files-for-good-design.md`, "`ctx.packs`"): what the server
//! vouches for in a handle's CALL, so that a handle need not judge a name by
//! its letters.
//!
//! A handle is given the data as it was sent, and anybody can send text of
//! a name's shape. Only the server can say which is a file: the mac of a
//! name is made with a key that no process of the application holds
//! (`pack_name.zig`). So the server reads the data's fields, and writes into
//! the CALL the names that are real, after the body:
//!
//!   [packs_len:2 BE] then for each [name_len:1][name]
//!
//! each as `pack_name.write` writes it, in the order of the fields. The
//! SDK gives a handle, as `ctx.packs.<field>`, every field of its data
//! whose whole value is one of them: its name, and the size, the kind and
//! who may see it, which the name says.
//!
//! **Fields only.** A field is a member of the data's own object, and its
//! value a string that is the name and nothing else. A name deeper in the
//! data, or inside a longer text, is not vouched for here: it is saved as
//! before (`server_packs.zig: claim`), and a handle that wants what the
//! server knows of a file asks for it as a field. Several files are
//! numbered fields (`photo_0`, `photo_1`).
//!
//! **What a request without a file pays:** the search for the letters of
//! the prefix in its body (`pack_name_benchmark.zig`: 31 ns in 4 KiB), and
//! nothing when the body is shorter than a name. The fields are read only
//! when the letters are there.
//!
//! Text that is no JSON object holds no field. Nothing is refused here:
//! what the handlers make of such a body is theirs.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");
const pack_name = @import("pack_name.zig");

/// The most files one call's data is vouched for.
/// What it bounds: the room of a CALL that their names take
/// (`section_size_max`), and with it what one press of a button uploads.
/// Why 8: each file costs about 125 bytes of a 4 KiB body and one of a
/// handle's 21 writes, and one upload that fails sends the whole call
/// again. At 8 that is 1 KiB, 13 writes left, and at most 128 MiB, so a
/// second try still fits what one person may add in an hour, where the
/// owner took the recommended 256 MiB (`pack_admission.Limits`).
/// At 12 a second try of files of the full size is refused; at 16 one call
/// is the hour.
/// What an excess gets: the page's engine and a worker's `action` refuse a
/// call with more, where it is made. A request that somebody wrote by hand
/// with more has its first 8 vouched for, and the rest are text to its
/// handle, as a forged name is.
/// Who checks: `packsMax` in `packages/client/src/pack.js` and the SDK's
/// `pack_fields_max`, both held to this number by
/// `packages/vectors/primitives.json`; `write` here.
pub const fields_max = 8;

/// The most files one handle deletes (`pack.delete`).
/// What it bounds: a handle's deletions, and the part of its log entry
/// that names them (`wal.zig`, `EntryHeader.pack_deletes_size`).
/// Why 16: fewer than a handle's 21 writes (`protocol.writes_max`), so a
/// handle that deletes a row's files still has writes for the rows; and
/// twice the files that one call can bring (`fields_max`).
/// What an excess gets: the answer is refused whole, with nothing of it
/// applied.
/// Who checks: the SDK at the call, and the server when it reads the
/// answer. A log's entry with more is not an entry (`wal.zig`).
pub const deletes_max = 16;

/// The most bytes of the names a handle deletes, each after its length,
/// as `Names` reads them.
pub const deletes_size_max = deletes_max * (1 + pack_name.name_size_max);

/// The most bytes of a CALL's section of names, after its length.
pub const section_size_max = fields_max * (1 + pack_name.name_size_max);

comptime {
    assert(pack_name.name_size_max <= std.math.maxInt(u8));
    assert(section_size_max == 856);
    assert(section_size_max <= std.math.maxInt(u16));
    assert(deletes_size_max == 1_712);
    assert(deletes_size_max <= std.math.maxInt(u16));
}

/// Write the names of the files that are fields of `body` into `buffer`,
/// each after its length, and give how many bytes that is.
pub fn write(buffer: *[section_size_max]u8, body: []const u8, key: *const auth.Key) usize {
    // The braces, a field's name in its quotes, the colon, the quotes.
    if (body.len < pack_name.name_size_min + 7) return 0;
    if (!pack_name.word_in(body)) return 0;

    var size: usize = 0;
    var count: u32 = 0;
    var fields: Fields = .{ .text = body };
    while (fields.next()) |value| {
        // A string of a name's length at the least, in its quotes.
        if (value.len < pack_name.name_size_min + 2) continue;
        if (value[0] != '"') continue;
        var finder: pack_name.Finder = .{ .text = value };
        const object = finder.next(key) orelse continue;
        if (!pack_name.whole_in_json(&finder)) continue;
        // The quote after it is no letter of the string (a name ends in
        // no backslash), so it is the one that ends the value.
        assert(finder.at == value.len - 1);

        var name_buffer: [pack_name.name_size_max]u8 = undefined;
        const name = pack_name.write(&name_buffer, &object, key);
        buffer[size] = @intCast(name.len);
        stdx.copy_disjoint(.exact, u8, buffer[size + 1 ..][0..name.len], name);
        size += 1 + name.len;
        count += 1;
        if (count == fields_max) break;
    }
    assert(count <= fields_max);
    assert(size <= section_size_max);
    return size;
}

/// The names of a section, in their order. For who reads a CALL: a
/// section that is not whole ends the names, and `whole` says so.
pub const Names = struct {
    section: []const u8,
    pos: usize = 0,
    whole: bool = true,

    pub fn next(names: *Names) ?[]const u8 {
        if (names.pos == names.section.len) return null;
        const size = names.section[names.pos];
        if (size == 0 or size > names.section.len - names.pos - 1) {
            names.whole = false;
            names.pos = names.section.len;
            return null;
        }
        defer names.pos += 1 + @as(usize, size);

        return names.section[names.pos + 1 ..][0..size];
    }
};

/// The values of the members of the object that `text` is, each as it
/// stands there: a string in its quotes, a number, a whole array. None
/// when the text is no object, and no more from where it stops being one.
const Fields = struct {
    text: []const u8,
    pos: usize = 0,
    begun: bool = false,

    fn next(fields: *Fields) ?[]const u8 {
        const text = fields.text;
        var pos = whitespace_skip(text, fields.pos);
        defer assert(fields.pos <= text.len);

        fields.pos = text.len;
        if (pos == text.len) return null;
        if (!fields.begun) {
            if (text[pos] != '{') return null;
            fields.begun = true;
            pos = whitespace_skip(text, pos + 1);
        } else {
            if (text[pos] != ',') return null;
            pos = whitespace_skip(text, pos + 1);
        }
        if (pos == text.len or text[pos] != '"') return null;
        pos = whitespace_skip(text, string_end(text, pos) orelse return null);
        if (pos == text.len or text[pos] != ':') return null;
        const start = whitespace_skip(text, pos + 1);
        const end = value_end(text, start) orelse return null;
        assert(end > start);
        fields.pos = end;
        return text[start..end];
    }
};

fn whitespace_skip(text: []const u8, start: usize) usize {
    var pos = start;
    while (pos < text.len) : (pos += 1) {
        switch (text[pos]) {
            ' ', '\t', '\n', '\r' => {},
            else => break,
        }
    }
    return pos;
}

/// The position after the string that begins at `start`, or null when it
/// does not end. Its escapes are not judged: a backslash takes the letter
/// after it.
fn string_end(text: []const u8, start: usize) ?usize {
    assert(text[start] == '"');
    var pos = start + 1;
    while (pos < text.len) {
        switch (text[pos]) {
            '"' => return pos + 1,
            '\\' => pos += 2,
            else => pos += 1,
        }
    }
    return null;
}

/// The position after the value that begins at `start`: a string, or
/// what stands before the comma or the brace that ends the member, with
/// the arrays and objects in it closed. Null when there is none.
fn value_end(text: []const u8, start: usize) ?usize {
    if (start == text.len) return null;
    if (text[start] == '"') return string_end(text, start);
    var depth: u32 = 0;
    var pos = start;
    while (pos < text.len) {
        switch (text[pos]) {
            '"' => {
                pos = string_end(text, pos) orelse return null;
                continue;
            },
            '[', '{' => depth += 1,
            ']', '}' => {
                if (depth == 0) break;
                depth -= 1;
            },
            ',' => if (depth == 0) break,
            else => {},
        }
        pos += 1;
    }
    if (depth != 0) return null;
    if (pos == start) return null;
    return pos;
}

const testing = struct {
    const key = auth.Key.init(&@as([32]u8, @splat(7)));

    fn name_of(
        buffer: *[pack_name.name_size_max]u8,
        random: u128,
        kind: pack_name.Kind,
    ) []const u8 {
        return pack_name.write(buffer, &.{
            .kind = kind,
            .time_ms = 1_798_300_800_123,
            .random = random,
            .size = 48_213,
            .extension = .jpg,
        }, &key);
    }

    /// `template` with every `$n` (a digit) replaced by the name of that
    /// number, and `$x` by a name whose mac does not hold.
    fn body_of(buffer: *[4096]u8, template: []const u8) []const u8 {
        var size: usize = 0;
        var pos: usize = 0;
        while (pos < template.len) : (pos += 1) {
            if (template[pos] != '$') {
                buffer[size] = template[pos];
                size += 1;
                continue;
            }
            pos += 1;
            var name_buffer: [pack_name.name_size_max]u8 = undefined;
            const forged = template[pos] == 'x';
            const number: u128 = if (forged) 99 else template[pos] - '0' + 1;
            const name = name_of(&name_buffer, number, if (number % 2 == 0) .private else .public);
            stdx.copy_disjoint(.exact, u8, buffer[size..][0..name.len], name);
            // One digit of its mac.
            if (forged) {
                const digit = &buffer[size + name.len - 6];
                digit.* = if (digit.* == '0') '1' else '0';
            }
            size += name.len;
        }
        return buffer[0..size];
    }

    /// The numbers of the names that `write` gives for `template`.
    fn expect(template: []const u8, numbers: []const u8) !void {
        var body_buffer: [4096]u8 = undefined;
        var section: [section_size_max]u8 = undefined;
        const size = write(&section, body_of(&body_buffer, template), &key);
        var names: Names = .{ .section = section[0..size] };
        var found: stdx.BoundedArrayType(u8, fields_max) = .{};
        while (names.next()) |name| {
            const object = pack_name.read(name, &key).?;
            found.push('0' + @as(u8, @intCast(object.random - 1)));
        }
        try std.testing.expect(names.whole);
        try std.testing.expectEqualStrings(numbers, found.const_slice());
    }
};

test "pack fields: a field whose whole value is a real name, and nothing else" {
    const expect = testing.expect;
    // A field, two, and the order of the data.
    try expect("{\"photo\":\"$0\"}", "0");
    try expect("{\"b\":\"$1\",\"a\":\"$0\"}", "10");
    try expect(" {\n \"photo\" : \"$0\" ,\n \"title\" : \"a cat\" }\n", "0");
    try expect("{\"title\":\"a, } ] \\\" cat\",\"n\":[1,{\"a\":[]}],\"photo\":\"$0\"}", "0");
    // The same file in two fields is given twice: each field is one.
    try expect("{\"a\":\"$0\",\"b\":\"$0\"}", "00");

    // Not a field's whole value: deeper, in a list, in a longer text.
    try expect("{\"album\":{\"photo\":\"$0\"}}", "");
    try expect("{\"photos\":[\"$0\",\"$1\"]}", "");
    try expect("{\"text\":\"see $0\"}", "");
    try expect("{\"text\":\"$0?w=1\"}", "");
    try expect("{\"text\":\"https://site$0\"}", "");
    try expect("{\"text\":\"\\\"$0\"}", "");
    // A field's name is no value.
    try expect("{\"$0\":\"a\"}", "");
    // Text of a name's shape whose mac does not hold.
    try expect("{\"photo\":\"$x\"}", "");
    try expect("{\"forged\":\"$x\",\"photo\":\"$0\"}", "0");

    // No object, and where a text stops being one.
    try expect("\"$0\"", "");
    try expect("[\"$0\"]", "");
    try expect("{\"a\":\"$0\",\"b\":\"$1\"", "01");
    try expect("{\"a\":\"$0\" \"b\":\"$1\"}", "0");
    try expect("{\"a\":[\"x\",\"b\":\"$1\"}", "");
    try expect("{\"a\":\"$0", "");
    try expect("{\"a\":}", "");
    try expect("", "");
}

test "pack fields: a slash written as an escape is the name too" {
    var name_buffer: [pack_name.name_size_max]u8 = undefined;
    const name = testing.name_of(&name_buffer, 1, .public);
    for ([_][]const u8{ "\\/", "\\u002f", "\\u002F" }) |slash| {
        var body: stdx.BoundedArrayType(u8, 256) = .{};
        body.push_slice("{\"photo\":\"");
        body.push_slice(slash);
        body.push_slice(name[1 .. pack_name.prefix.len - 1]);
        body.push_slice(slash);
        body.push_slice(name[pack_name.prefix.len..]);
        body.push_slice("\"}");
        var section: [section_size_max]u8 = undefined;
        const size = write(&section, body.const_slice(), &testing.key);
        var names: Names = .{ .section = section[0..size] };
        try std.testing.expectEqualStrings(name, names.next().?);
        try std.testing.expectEqual(null, names.next());
    }
}

test "pack fields: the first eight, and no more" {
    try testing.expect("{\"a\":\"$0\",\"b\":\"$1\",\"c\":\"$2\",\"d\":\"$3\",\"e\":\"$4\"," ++
        "\"f\":\"$5\",\"g\":\"$6\",\"h\":\"$7\"}", "01234567");
    try testing.expect("{\"a\":\"$0\",\"b\":\"$1\",\"c\":\"$2\",\"d\":\"$3\",\"e\":\"$4\"," ++
        "\"f\":\"$5\",\"g\":\"$6\",\"h\":\"$7\",\"i\":\"$8\"}", "01234567");
}

test "pack fields: a section that is cut names what is whole, and says so" {
    var body_buffer: [4096]u8 = undefined;
    var section: [section_size_max]u8 = undefined;
    const body = testing.body_of(&body_buffer, "{\"a\":\"$0\",\"b\":\"$1\"}");
    const size = write(&section, body, &testing.key);
    for (0..size + 1) |cut| {
        var names: Names = .{ .section = section[0..cut] };
        var count: usize = 0;
        while (names.next()) |name| {
            try std.testing.expect(pack_name.read(name, &testing.key) != null);
            count += 1;
        }
        const whole = cut == 0 or cut == @divExact(size, 2) or cut == size;
        try std.testing.expectEqual(whole, names.whole);
        try std.testing.expectEqual(cut / @divExact(size, 2), count);
    }
}

test "pack fields: random objects, and the same with bytes changed" {
    // Each value with whether it is a file's: `$n` is the member's own name.
    const values = [_]struct { []const u8, bool }{
        .{ "\"$n\"", true },
        .{ "\"\\\"$n\"", false },
        .{ "\"$n \"", false },
        .{ "\" $n\"", false },
        .{ "\"$n$n\"", false },
        .{ "\"$n\\\\\"", false },
        .{ "[\"$n\"]", false },
        .{ "{\"k\":\"$n\"}", false },
        .{ "[[{\"a\":\"$n\"},1]]", false },
        .{ "\"$x\"", false },
        .{ "12", false },
        .{ "null", false },
        .{ "\"a \\\\ b } , ] \\\" c\"", false },
        .{ "{\"$n\":[]}", false },
    };
    const spaces = [_][]const u8{ "", "", " ", "\n", "\t \r" };
    var prng = stdx.PRNG.from_seed_testing();
    for (0..2_000) |_| {
        var template: stdx.BoundedArrayType(u8, 1024) = .{};
        var expected: stdx.BoundedArrayType(u8, fields_max) = .{};
        const members = prng.int_inclusive(u8, 9);
        template.push_slice(spaces[prng.index(&spaces)]);
        template.push('{');
        for (0..members) |member| {
            const digit: u8 = '0' + @as(u8, @intCast(member));
            if (member > 0) template.push(',');
            template.push_slice(spaces[prng.index(&spaces)]);
            // A name as a member's name is no file.
            template.push_slice(if (prng.boolean()) "\"k\"" else "\"$0\"");
            template.push_slice(spaces[prng.index(&spaces)]);
            template.push(':');
            template.push_slice(spaces[prng.index(&spaces)]);
            const value = values[if (prng.boolean()) 0 else prng.index(&values)];
            for (value[0]) |byte| template.push(if (byte == 'n') digit else byte);
            if (value[1] and expected.count() < fields_max) expected.push(digit);
            template.push_slice(spaces[prng.index(&spaces)]);
        }
        template.push('}');
        try testing.expect(template.const_slice(), expected.const_slice());

        // Bytes changed: whatever it is now, nothing is given that is not
        // a name of ours, and no more than a call takes.
        var body_buffer: [4096]u8 = undefined;
        const whole = testing.body_of(&body_buffer, template.const_slice());
        const body = body_buffer[0..whole.len];
        const letters = "\"\\{}[],: /ku002f";
        for (0..prng.range_inclusive(u8, 1, 4)) |_| {
            body[prng.index(body)] = letters[prng.index(letters)];
        }
        var section: [section_size_max]u8 = undefined;
        const cut = body[0..prng.range_inclusive(usize, 0, body.len)];
        var names: Names = .{ .section = section[0..write(&section, cut, &testing.key)] };
        var count: u32 = 0;
        while (names.next()) |name| : (count += 1) {
            try std.testing.expect(pack_name.read(name, &testing.key) != null);
        }
        try std.testing.expect(names.whole);
        try std.testing.expect(count <= fields_max);
    }
}
