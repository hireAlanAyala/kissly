//! The name of a packed file (`docs/plans/pack.md`): written, read,
//! checked, and found inside text. This file is the specification; the
//! vectors it writes (`packages/vectors/pack_name_vectors.json`) hold
//! every other language to it.
//!
//!     /kissly-pack/<p|v><time>-<random>-<size>-<mac>.<extension>
//!
//!   p | v       public, or private
//!   time        when its upload was allowed to begin, by the server's
//!               clock: milliseconds since 1970, 12 hex digits
//!   random      128 bits, 32 hex digits, never zero
//!   size        its bytes, 8 hex digits
//!   mac         32 hex digits, below
//!   extension   one of `Extension`
//!
//! Lowercase hex of a fixed width only, so that a name has one spelling
//! and names sort by kind and then by time. At most 106 bytes.
//!
//! The mac is made only when the upload has finished and the store has
//! said its size, so a name whose mac holds is a file that is there. That
//! makes the mac the one thing that decides what is a name: text of the
//! same shape whose mac does not hold is text. It is the first 16 bytes of
//!
//!   HMAC-SHA256(key, "kissly-pack.name.v1" ++ [0] ++ kind (1 byte, the
//!     letter) ++ time (6 bytes) ++ random (16) ++ size (4) ++ extension
//!     (4, its letters, then zeros))
//!
//! with the integers big-endian. Raw bytes and not the name's text, so
//! that the message fits one block of SHA-256: a third less work, and the
//! work of `Finder` at its worst is this HMAC.
//!
//! The key is a random one the server keeps in a table of its own, given
//! here by the caller. Never `SECRET_KEY` nor a key derived from it: with
//! that key changed every fresh upload would turn into text, and its file
//! be deleted.
//!
//! The name in a store (`Object.key_write`) is the same without the mac
//! and without the first slash. Whoever uploads knows it before the upload
//! has finished, and it is no name: nothing accepts it as one.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const auth = @import("auth.zig");

/// What a name begins with: where the browser asks for it.
pub const prefix = "/kissly-pack/";

/// What a store's name of it begins with, so that a bucket may hold other
/// things beside ours.
pub const key_prefix = prefix[1..];

/// What `Finder` looks for: the prefix without its slashes, which JSON
/// may have written in another way.
const word = "kissly-pack";

/// The label the mac's message begins with, and its version, ended by one
/// zero byte.
pub const mac_label = "kissly-pack.name.v1";

pub const Kind = enum(u8) {
    /// Anyone who has the name may see the file.
    public = 'p',
    /// Shown only by an action of the application's.
    private = 'v',
};

/// The kinds of file that can be packed. What it bounds: what the store
/// ever answers with as a `Content-Type`. Why a fixed list: the type
/// decides what a browser does with a file that a visitor sent, so the
/// types that run (`html`, `svg`, `xml`, `js`) are not here, and are not
/// to be added. Others may be; none may be taken away, for names in
/// people's rows hold them. None is the beginning of another: `Finder`
/// has to know where a name ends.
pub const Extension = enum {
    avif,
    csv,
    docx,
    gif,
    heic,
    jpg,
    json,
    pdf,
    png,
    txt,
    webp,
    xlsx,
    zip,

    pub fn content_type(extension: Extension) []const u8 {
        const office = "application/vnd.openxmlformats-officedocument.";
        return switch (extension) {
            .avif => "image/avif",
            .csv => "text/csv",
            .docx => office ++ "wordprocessingml.document",
            .gif => "image/gif",
            .heic => "image/heic",
            .jpg => "image/jpeg",
            .json => "application/json",
            .pdf => "application/pdf",
            .png => "image/png",
            .txt => "text/plain",
            .webp => "image/webp",
            .xlsx => office ++ "spreadsheetml.sheet",
            .zip => "application/zip",
        };
    }

    /// The extension `text` begins with.
    fn begins(text: []const u8) ?Extension {
        inline for (comptime std.enums.values(Extension)) |extension| {
            if (std.mem.startsWith(u8, text, @tagName(extension))) return extension;
        }
        return null;
    }
};

pub const extension_size_max = 4;
const extension_size_min = 3;

const mac_size = 16;
const time_digits = 12;
const random_digits = 32;
const size_digits = 8;
const mac_digits = mac_size * 2;

/// The letter, the time, the random part and the size: what a name and a
/// store's key have in common before the extension.
const stem_size = 1 + time_digits + 1 + random_digits + 1 + size_digits;

pub const name_size_max = prefix.len + stem_size + 1 + mac_digits + 1 + extension_size_max;
/// No text shorter than this has a name in it, whatever it was made of.
pub const name_size_min = word.len + 1 + stem_size + 1 + mac_digits + 1 + extension_size_min;
pub const key_size_max = key_prefix.len + stem_size + 1 + extension_size_max;

/// The latest time the digits hold: the year 10889.
pub const time_ms_max: i64 = (1 << (4 * time_digits)) - 1;

pub const hour_ms = 60 * 60 * 1000;

comptime {
    @setEvalBranchQuota(10_000);
    assert(name_size_max == 106);
    assert(key_size_max == 72);
    assert(name_size_min == 104);
    assert(std.mem.indexOfScalar(u8, mac_label, 0) == null);
    // The mac's message is one block of SHA-256: with its end (one byte)
    // and its length (eight).
    assert(mac_label.len + 1 + 1 + 6 + 16 + 4 + extension_size_max + 1 + 8 <= 64);
    for (std.enums.values(Extension)) |a| {
        assert(@tagName(a).len <= extension_size_max);
        assert(@tagName(a).len >= extension_size_min);
        for (std.enums.values(Extension)) |b| {
            if (a != b) assert(!std.mem.startsWith(u8, @tagName(a), @tagName(b)));
        }
    }
}

/// A file, as its name says it.
pub const Object = struct {
    kind: Kind,
    /// When its upload was allowed to begin.
    time_ms: i64,
    random: u128,
    size: u32,
    extension: Extension,

    /// What a name can say. Asserted of an object of ours; an object read
    /// from text passes it by construction, or is not read.
    fn check(object: *const Object) void {
        assert(object.time_ms > 0);
        assert(object.time_ms <= time_ms_max);
        assert(object.random != 0);
    }

    pub fn hour(object: *const Object) u32 {
        return @intCast(@divFloor(object.time_ms, hour_ms));
    }

    pub fn equal(a: *const Object, b: *const Object) bool {
        return a.kind == b.kind and a.time_ms == b.time_ms and a.random == b.random and
            a.size == b.size and a.extension == b.extension;
    }

    /// The name a store keeps the file under.
    pub fn key_write(object: *const Object, buffer: *[key_size_max]u8) []const u8 {
        object.check();
        stdx.copy_disjoint(.exact, u8, buffer[0..key_prefix.len], key_prefix);
        stem_write(buffer[key_prefix.len..][0..stem_size], object);
        return extension_write(buffer, key_prefix.len + stem_size, object.extension);
    }

    /// Null for what is not the name of one of ours: a bucket holds what
    /// its owner puts in it.
    pub fn key_read(text: []const u8) ?Object {
        if (!std.mem.startsWith(u8, text, key_prefix)) return null;
        const rest = text[key_prefix.len..];
        if (rest.len < stem_size + 1) return null;
        const stem = stem_read(rest[0..stem_size]) orelse return null;
        if (rest[stem_size] != '.') return null;
        const extension = std.meta.stringToEnum(Extension, rest[stem_size + 1 ..]) orelse
            return null;
        return stem.object(extension);
    }
};

/// The name of a finished file. Called once the store has said that the
/// file is there and has the size the name says; asked again, the same
/// name.
pub fn write(
    buffer: *[name_size_max]u8,
    object: *const Object,
    key: *const auth.Key,
) []const u8 {
    object.check();
    stdx.copy_disjoint(.exact, u8, buffer[0..prefix.len], prefix);
    stem_write(buffer[prefix.len..][0..stem_size], object);
    buffer[prefix.len + stem_size] = '-';
    const mac = mac_of(object, key);
    for (mac, 0..) |byte, index| {
        hex_write(buffer[prefix.len + stem_size + 1 + index * 2 ..][0..2], byte);
    }
    return extension_write(buffer, prefix.len + stem_size + 1 + mac_digits, object.extension);
}

/// The file that `text`, whole, is the name of. Null when it is anything
/// else: another shape, or a mac this key did not make.
pub fn read(text: []const u8, key: *const auth.Key) ?Object {
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    const signed = signed_read(text[prefix.len..]) orelse return null;
    if (prefix.len + signed.size != text.len) return null;
    if (!mac_holds(&signed, key)) return null;
    return signed.object;
}

/// The file that `text`, whole, has the shape of a name of, whether or
/// not its mac holds. Only for a name out of the server's own log, whose
/// mac was judged before it was written there: `tiger-replay` has no key.
pub fn read_mac_unjudged(text: []const u8) ?Object {
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    const signed = signed_read(text[prefix.len..]) orelse return null;
    if (prefix.len + signed.size != text.len) return null;
    return signed.object;
}

/// The names in a text, in their order: what a handler saves, or the JSON
/// it gives a worker. A name is found wherever it stands, inside Markdown,
/// HTML, an address with a host before it, or JSON whose writer escaped
/// the slashes (`\/`, as PHP does, or `\u002f`), also when that JSON is
/// itself a string in JSON.
///
/// Its cost at its worst, a text full of names whose mac does not hold,
/// is one HMAC for each `name_size_max` bytes: `pack_name_benchmark.zig`.
pub const Finder = struct {
    text: []const u8,
    at: usize = 0,
    /// Where the last name found stands, its first slash left out.
    from: usize = 0,
    /// Times the prefix stood there and no name of ours did: text that is
    /// stored as it is. For the line `dev` prints.
    lookalikes: u32 = 0,

    pub fn next(finder: *Finder, key: *const auth.Key) ?Object {
        while (word_find(finder.text, finder.at)) |found| {
            const word_end = found + word.len;
            // Before anything else, so that each turn goes on.
            finder.at = word_end;
            const start = slash_skip(finder.text, word_end) orelse continue;
            if (signed_read(finder.text[start..])) |signed| {
                if (mac_holds(&signed, key)) {
                    finder.from = found;
                    finder.at = start + signed.size;
                    return signed.object;
                }
            }
            finder.lookalikes += 1;
        }
        finder.at = finder.text.len;
        return null;
    }
};

/// Whether the name that `finder` found last, in JSON, is the whole of a
/// string there. A string inside a string is a part of the outer one.
pub fn whole_in_json(finder: *const Finder) bool {
    const text = finder.text;
    assert(finder.from < finder.at);
    if (finder.at == text.len or text[finder.at] != '"') return false;
    const before = text[0..finder.from];
    const slash = for ([_][]const u8{ "\\u002f", "\\u002F", "\\/", "/" }) |slash| {
        if (std.mem.endsWith(u8, before, slash)) break slash;
    } else return false;
    const quoted = before[0 .. before.len - slash.len];
    // An escaped quote is a letter of the string it is in.
    return std.mem.endsWith(u8, quoted, "\"") and !std.mem.endsWith(u8, quoted, "\\\"");
}

test "whole_in_json: a string that is the name, and nothing longer" {
    const key = auth.Key.init(&@as([32]u8, @splat(7)));
    var buffer: [name_size_max]u8 = undefined;
    const name = write(&buffer, &.{
        .kind = .public,
        .time_ms = 1,
        .random = 1,
        .size = 1,
        .extension = .jpg,
    }, &key);
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "{\"a\":\"/", "\"}", true },
        .{ "{\"a\":\"\\/", "\"}", true },
        .{ "[1,\"\\u002F", "\"]", true },
        .{ "\"/", "\"", true },
        .{ "{\"a\":\" /", "\"}", false },
        .{ "{\"a\":\"/", " \"}", false },
        .{ "{\"a\":\"/", "?w=1\"}", false },
        .{ "{\"a\":\"https://site/", "\"}", false },
        .{ "{\"a\":\"see \\\"/", "\\\"\"}", false },
        .{ "{\"a\":\"see \\\"/", "\"}", false },
        .{ "{\"a\":\"\\\\/", "\"}", false },
        .{ "\"", "\"", false },
        .{ "/", "", false },
    }) |case| {
        var text: stdx.BoundedArrayType(u8, 256) = .{};
        text.push_slice(case[0]);
        text.push_slice(name[1..]);
        text.push_slice(case[1]);
        var finder: Finder = .{ .text = text.const_slice() };
        try std.testing.expect(finder.next(&key) != null);
        try std.testing.expectEqual(case[2], whole_in_json(&finder));
    }
}

/// The most backslashes before a slash. JSON in a string in JSON doubles
/// them and adds one: 1, 3, 7, 15, so four deep. More is no JSON anybody
/// writes, and would let a text of backslashes be read again and again.
const backslashes_max = 15;

/// Where the text goes on after a slash, however it is written.
fn slash_skip(text: []const u8, from: usize) ?usize {
    var at = from;
    while (at < text.len and text[at] == '\\') at += 1;
    if (at - from > backslashes_max) return null;
    if (at == text.len) return null;
    if (text[at] == '/') return at + 1;
    if (at == from) return null;
    const escape = "u002f";
    if (text.len - at < escape.len) return null;
    if (!std.ascii.eqlIgnoreCase(text[at..][0..escape.len], escape)) return null;
    return at + escape.len;
}

/// Whether `text` can hold a name at all: the word every name has stands
/// in it. What a caller asks before it reads the text any closer
/// (`pack_fields.zig`): a text without files costs this one search.
pub fn word_in(text: []const u8) bool {
    return word_find(text, 0) != null;
}

/// The next place `word` stands at or after `from`. Two of its letters are
/// compared at 32 places at once, and the rest only where both fit:
/// `std.mem.indexOf` takes several times as long.
fn word_find(text: []const u8, from: usize) ?usize {
    const lanes = 32;
    const Lanes = @Vector(lanes, u8);
    // Two letters far apart and different, so that no run of one letter
    // fits everywhere.
    const near = 0;
    const far = 6;
    comptime assert(word[near] == 'k');
    comptime assert(word[far] == '-');

    var at = from;
    while (at + lanes + word.len <= text.len) : (at += lanes) {
        const near_lanes: Lanes = text[at + near ..][0..lanes].*;
        const far_lanes: Lanes = text[at + far ..][0..lanes].*;
        const near_fits = near_lanes == @as(Lanes, @splat(word[near]));
        const far_fits = far_lanes == @as(Lanes, @splat(word[far]));
        var fits = @as(u32, @bitCast(near_fits)) & @as(u32, @bitCast(far_fits));
        while (fits != 0) : (fits &= fits - 1) {
            const place = at + @ctz(fits);
            if (std.mem.eql(u8, text[place..][0..word.len], word)) return place;
        }
    }
    while (at + word.len <= text.len) : (at += 1) {
        if (std.mem.eql(u8, text[at..][0..word.len], word)) return at;
    }
    return null;
}

/// What stands between the prefix and the end of a name, its mac not
/// checked yet. `size`: its bytes in the text.
const Signed = struct {
    object: Object,
    mac: [mac_size]u8,
    size: usize,
};

/// The name `text` begins with, if it has the shape of one.
fn signed_read(text: []const u8) ?Signed {
    if (text.len < stem_size + 1 + mac_digits + 1) return null;
    if (text[stem_size] != '-') return null;
    if (text[stem_size + 1 + mac_digits] != '.') return null;
    const stem = stem_read(text[0..stem_size]) orelse return null;
    const mac = hex_read(u128, text[stem_size + 1 ..][0..mac_digits]) orelse return null;
    const extension_start = stem_size + 1 + mac_digits + 1;
    const extension = Extension.begins(text[extension_start..]) orelse return null;
    return .{
        .object = stem.object(extension) orelse return null,
        .mac = @bitCast(std.mem.nativeToBig(u128, mac)),
        .size = extension_start + @tagName(extension).len,
    };
}

const Stem = struct {
    kind: Kind,
    time_ms: i64,
    random: u128,
    size: u32,

    fn object(stem: *const Stem, extension: Extension) ?Object {
        // Never written: `Object.check` asserts both.
        if (stem.time_ms == 0) return null;
        if (stem.random == 0) return null;
        return .{
            .kind = stem.kind,
            .time_ms = stem.time_ms,
            .random = stem.random,
            .size = stem.size,
            .extension = extension,
        };
    }
};

fn stem_read(text: *const [stem_size]u8) ?Stem {
    const random_start = 1 + time_digits + 1;
    const size_start = random_start + random_digits + 1;
    if (text[random_start - 1] != '-') return null;
    if (text[size_start - 1] != '-') return null;
    const kind: Kind = switch (text[0]) {
        'p' => .public,
        'v' => .private,
        else => return null,
    };
    const time = hex_read(u48, text[1..][0..time_digits]) orelse return null;
    const random = hex_read(u128, text[random_start..][0..random_digits]) orelse return null;
    const size = hex_read(u32, text[size_start..][0..size_digits]) orelse return null;
    return .{ .kind = kind, .time_ms = time, .random = random, .size = size };
}

/// By hand: every address of a file, and every question about one, writes
/// it, and `std.fmt` took thousands of instructions for it (measured: the
/// redirect of a public file).
fn stem_write(target: *[stem_size]u8, object: *const Object) void {
    target[0] = @intFromEnum(object.kind);
    const time = target[1..][0..time_digits];
    digits_write(time, @as(u64, @intCast(object.time_ms)));
    target[1 + time_digits] = '-';
    const random = target[1 + time_digits + 1 ..][0..random_digits];
    digits_write(random, object.random);
    target[1 + time_digits + 1 + random_digits] = '-';
    digits_write(target[stem_size - size_digits ..][0..size_digits], object.size);
}

/// `value` in small hexadecimal digits, with zeros before it, filling
/// `target`, which has room for every digit of it.
fn digits_write(target: []u8, value: u128) void {
    assert(target.len > 0);
    assert(target.len <= 32);
    if (target.len < 32) assert(value >> @intCast(4 * target.len) == 0);
    var rest = value;
    var index = target.len;
    while (index > 0) {
        index -= 1;
        target[index] = "0123456789abcdef"[@as(u4, @truncate(rest))];
        rest >>= 4;
    }
    assert(rest == 0);
}

/// The dot and the extension at `at`; the whole written so far.
fn extension_write(buffer: []u8, at: usize, extension: Extension) []const u8 {
    const letters = @tagName(extension);
    assert(at + 1 + letters.len <= buffer.len);
    buffer[at] = '.';
    stdx.copy_disjoint(.exact, u8, buffer[at + 1 ..][0..letters.len], letters);
    return buffer[0 .. at + 1 + letters.len];
}

fn mac_of(object: *const Object, key: *const auth.Key) [mac_size]u8 {
    const letters = @tagName(object.extension);
    var message: [mac_label.len + 1 + 1 + 6 + 16 + 4 + extension_size_max]u8 = @splat(0);
    stdx.copy_disjoint(.exact, u8, message[0..mac_label.len], mac_label);
    const fields = message[mac_label.len + 1 ..];
    fields[0] = @intFromEnum(object.kind);
    std.mem.writeInt(u48, fields[1..7], @intCast(object.time_ms), .big);
    std.mem.writeInt(u128, fields[7..23], object.random, .big);
    std.mem.writeInt(u32, fields[23..27], object.size, .big);
    stdx.copy_disjoint(.exact, u8, fields[27..][0..letters.len], letters);
    return key.sign(&message)[0..mac_size].*;
}

fn mac_holds(signed: *const Signed, key: *const auth.Key) bool {
    const expected = mac_of(&signed.object, key);
    return std.crypto.utils.timingSafeEql([mac_size]u8, expected, signed.mac);
}

/// Lowercase only, every digit: one number, one spelling.
fn hex_read(comptime Int: type, text: *const [@divExact(@bitSizeOf(Int), 4)]u8) ?Int {
    var value: Int = 0;
    for (text) |character| {
        const digit: Int = switch (character) {
            '0'...'9' => character - '0',
            'a'...'f' => character - 'a' + 10,
            else => return null,
        };
        value = (value << 4) | digit;
    }
    return value;
}

fn hex_write(target: *[2]u8, byte: u8) void {
    const digits = "0123456789abcdef";
    target[0] = digits[byte >> 4];
    target[1] = digits[byte & 15];
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// Of the tests and the vectors. Not a secret.
const test_secret = "kissly-pack-test-key-0123456789!";
const test_key: *const auth.Key = &auth.Key.init(test_secret);

const test_objects = [_]Object{
    .{
        .kind = .public,
        .time_ms = 1_798_300_800_123,
        .random = 0x0123456789abcdef0011223344556677,
        .size = 48_213,
        .extension = .jpg,
    },
    .{
        .kind = .private,
        .time_ms = 1_798_300_800_123,
        .random = 0xffeeddccbbaa99887766554433221100,
        .size = 16 * 1024 * 1024,
        .extension = .docx,
    },
    // The least and the most that the digits hold.
    .{ .kind = .public, .time_ms = 1, .random = 1, .size = 0, .extension = .txt },
    .{
        .kind = .private,
        .time_ms = time_ms_max,
        .random = std.math.maxInt(u128),
        .size = std.math.maxInt(u32),
        .extension = .pdf,
    },
};

test "pack name: known answers, computed apart from this file" {
    // With Python's hmac and hashlib, from the formula at the top of this
    // file and not from this code:
    //   hmac.new(key, b"kissly-pack.name.v1\0" + b"p" + time.to_bytes(6, "big")
    //       + random.to_bytes(16, "big") + size.to_bytes(4, "big") + b"jpg\0",
    //       hashlib.sha256).hexdigest()[:32]
    var buffer: [name_size_max]u8 = undefined;
    try testing.expectEqualStrings(
        "/kissly-pack/p01a2b314947b-0123456789abcdef0011223344556677-0000bc55-" ++
            "633830715a50b9bfa32cb41efab48379.jpg",
        write(&buffer, &test_objects[0], test_key),
    );
    try testing.expectEqualStrings(
        "/kissly-pack/v01a2b314947b-ffeeddccbbaa99887766554433221100-01000000-" ++
            "435f9c20cc7de6ee7df3e369753ee756.docx",
        write(&buffer, &test_objects[1], test_key),
    );
}

test "pack name: written, read, and refused with any one byte changed" {
    for (&test_objects) |*object| {
        var buffer: [name_size_max]u8 = undefined;
        const name = write(&buffer, object, test_key);
        try testing.expect(object.equal(&read(name, test_key).?));

        // Another key's: a name of another site.
        const other_key: *const auth.Key = &auth.Key.init("kissly-pack-test-key-9876543210!");
        try testing.expectEqual(null, read(name, other_key));

        var changed: [name_size_max + 1]u8 = undefined;
        for (0..name.len) |index| {
            for ([_]u8{ 0, '0', 'a', 'F', '-', '.', '/', 'p', 'v' }) |byte| {
                if (name[index] == byte) continue;
                stdx.copy_disjoint(.exact, u8, changed[0..name.len], name);
                changed[index] = byte;
                try testing.expectEqual(null, read(changed[0..name.len], test_key));
            }
            // Cut short.
            try testing.expectEqual(null, read(name[0..index], test_key));
        }
        // Longer than a name.
        stdx.copy_disjoint(.exact, u8, changed[0..name.len], name);
        changed[name.len] = 'x';
        try testing.expectEqual(null, read(changed[0 .. name.len + 1], test_key));
    }
}

test "pack name: the stem written by hand is the one the formatter wrote" {
    // As it was written before: `std.fmt`, which a request's path may not
    // call. Every kind and ending, the ends of each number, and any.
    var prng = stdx.PRNG.from_seed_testing();
    const times = [_]i64{ 1, 0xf, 0x10, 1_798_300_800_123, time_ms_max - 1, time_ms_max };
    const randoms = [_]u128{ 1, 0xa, 1 << 64, 1 << 127, std.math.maxInt(u128) };
    const sizes = [_]u32{ 0, 1, 9, 0xabcdef, std.math.maxInt(u32) };
    for (0..4000) |round| {
        const object: Object = .{
            .kind = prng.enum_uniform(Kind),
            .time_ms = if (round % 2 == 0)
                times[prng.index(&times)]
            else
                @intCast(prng.range_inclusive(u64, 1, time_ms_max)),
            .random = if (round % 3 == 0)
                randoms[prng.index(&randoms)]
            else
                prng.range_inclusive(u128, 1, std.math.maxInt(u128)),
            .size = if (round % 5 == 0) sizes[prng.index(&sizes)] else prng.int(u32),
            .extension = prng.enum_uniform(Extension),
        };
        var expected_buffer: [name_size_max]u8 = undefined;
        const stem = try std.fmt.bufPrint(&expected_buffer, "{c}{x:0>12}-{x:0>32}-{x:0>8}", .{
            @intFromEnum(object.kind),
            @as(u64, @intCast(object.time_ms)),
            object.random,
            object.size,
        });
        try testing.expectEqual(stem_size, stem.len);

        var key_buffer: [key_size_max]u8 = undefined;
        const key = object.key_write(&key_buffer);
        try testing.expectEqualStrings(key_prefix, key[0..key_prefix.len]);
        try testing.expectEqualStrings(stem, key[key_prefix.len..][0..stem_size]);
        try testing.expectEqual('.', key[key_prefix.len + stem_size]);
        try testing.expectEqualStrings(
            @tagName(object.extension),
            key[key_prefix.len + stem_size + 1 ..],
        );

        var name_buffer: [name_size_max]u8 = undefined;
        const name = write(&name_buffer, &object, test_key);
        try testing.expectEqualStrings(stem, name[prefix.len..][0..stem_size]);
        try testing.expect(object.equal(&read(name, test_key).?));
    }
    // Every kind with every ending, once at least.
    for (std.enums.values(Kind)) |kind| {
        for (std.enums.values(Extension)) |extension| {
            const object: Object = .{
                .kind = kind,
                .time_ms = 0xabc,
                .random = 0xdef0,
                .size = 0x12,
                .extension = extension,
            };
            var expected_buffer: [key_size_max]u8 = undefined;
            const expected = try std.fmt.bufPrint(
                &expected_buffer,
                key_prefix ++ "{c}000000000abc-0000000000000000000000000000def0-00000012.{s}",
                .{ @intFromEnum(kind), @tagName(extension) },
            );
            var key_buffer: [key_size_max]u8 = undefined;
            try testing.expectEqualStrings(expected, object.key_write(&key_buffer));
        }
    }
}

test "pack name: a store's key, which is no name" {
    for (&test_objects) |*object| {
        var key_buffer: [key_size_max]u8 = undefined;
        const key = object.key_write(&key_buffer);
        try testing.expect(object.equal(&Object.key_read(key).?));
        try testing.expectEqual(null, read(key, test_key));

        var name_buffer: [name_size_max]u8 = undefined;
        const name = write(&name_buffer, object, test_key);
        try testing.expectEqual(null, Object.key_read(name));
        try testing.expectEqual(null, Object.key_read(name[1..]));
        for (0..key.len) |index| {
            try testing.expectEqual(null, Object.key_read(key[0..index]));
        }
    }
    // What a bucket's owner may have put there.
    for ([_][]const u8{
        "",
        "kissly-pack/",
        "kissly-pack/readme.txt",
        "backups/kissly-pack/p000000000001-00000000000000000000000000000001-00000000.txt",
        "kissly-pack/x000000000001-00000000000000000000000000000001-00000000.txt",
        "kissly-pack/p000000000000-00000000000000000000000000000001-00000000.txt",
        "kissly-pack/p000000000001-00000000000000000000000000000000-00000000.txt",
        "kissly-pack/p000000000001-00000000000000000000000000000001-00000000.svg",
        "kissly-pack/p000000000001-0000000000000000000000000000000A-00000000.txt",
    }) |text| {
        try testing.expectEqual(null, Object.key_read(text));
    }
}

/// The texts a name is looked for in: `{0}` is the first test object's
/// name, `{1}` the second's, `{j}` the first's with its slashes escaped.
/// `names`: which are found, in order. `lookalikes`: the rest.
const FindCase = struct {
    text: []const u8,
    names: []const u8,
    lookalikes: u32 = 0,
};

const find_cases = [_]FindCase{
    .{ .text = "", .names = "" },
    .{ .text = "a comment", .names = "" },
    .{ .text = "{0}", .names = "0" },
    .{ .text = "{0}{1}", .names = "01" },
    .{ .text = "![me]({0}) and <a href=\"https://shop.example{1}\">it</a>", .names = "01" },
    .{ .text = "{\"url\":\"{0}\",\"other\":\"{1}\"}", .names = "01" },
    // PHP's json_encode, and that inside a string of JSON, three deep.
    .{ .text = "{\"url\":\"\\/kissly-pack\\/{0-}\"}", .names = "0" },
    .{ .text = "\"{\\\"url\\\":\\\"\\\\\\/kissly-pack\\\\\\/{0-}\\\"}\"", .names = "0" },
    .{ .text = "\\\\\\\\\\\\\\/kissly-pack\\\\\\\\\\\\\\/{0-}", .names = "0" },
    .{ .text = "\\u002fkissly-pack\\u002f{0-}", .names = "0" },
    .{ .text = "\\u002Fkissly-pack\\u002F{0-}", .names = "0" },
    // Its beginning lost: still ours, and claiming it costs a file kept.
    .{ .text = "kissly-pack/{0-}", .names = "0" },
    // Right behind text that looks like one, and before more text.
    .{ .text = "/kissly-pack/{0}", .names = "0", .lookalikes = 1 },
    .{ .text = "/kissly-pack/p01a2b314947b-{0}x", .names = "0", .lookalikes = 1 },
    .{ .text = "{0}kissly-pack{1}", .names = "01", .lookalikes = 1 },
    // Text.
    .{ .text = "I like /kissly-pack/ a lot", .names = "", .lookalikes = 1 },
    .{ .text = "I like kissly-pack a lot, and \\kissly-pack\\", .names = "" },
    .{ .text = "/kissly-pack\\\\\\\\\\\\\\\\\\\\\\\\\\\\\\\\/{0-}", .names = "" },
    .{ .text = "/KISSLY-PACK/{0-}", .names = "" },
    .{ .text = "{0<}", .names = "", .lookalikes = 1 },
};

/// `case.text` with its names in place.
fn find_case_text(buffer: *[1024]u8, case: *const FindCase) []const u8 {
    var names: [2][name_size_max]u8 = undefined;
    const first = write(&names[0], &test_objects[0], test_key);
    const second = write(&names[1], &test_objects[1], test_key);
    const places = [_]struct { mark: []const u8, name: []const u8 }{
        .{ .mark = "{0}", .name = first },
        .{ .mark = "{1}", .name = second },
        .{ .mark = "{0-}", .name = first[prefix.len..] },
        .{ .mark = "{0<}", .name = first[0 .. first.len - 1] },
    };
    var stream = std.io.fixedBufferStream(buffer);
    var at: usize = 0;
    next: while (at < case.text.len) {
        for (places) |place| {
            if (std.mem.startsWith(u8, case.text[at..], place.mark)) {
                stream.writer().writeAll(place.name) catch unreachable;
                at += place.mark.len;
                continue :next;
            }
        }
        stream.writer().writeByte(case.text[at]) catch unreachable;
        at += 1;
    }
    return stream.getWritten();
}

test "pack name: found in text and in JSON, and what only looks like one is not" {
    for (&find_cases) |*case| {
        // At every place against the 32 compared at once.
        for (0..65) |shift| {
            var case_buffer: [1024]u8 = undefined;
            const case_text = find_case_text(&case_buffer, case);
            var buffer: [1024 + 65]u8 = @splat('k');
            stdx.copy_disjoint(.exact, u8, buffer[shift..][0..case_text.len], case_text);
            var finder: Finder = .{ .text = buffer[0 .. shift + case_text.len] };
            for (case.names) |digit| {
                const object = finder.next(test_key) orelse {
                    std.debug.print("not found in: {s}\n", .{case_text});
                    return error.TestUnexpectedResult;
                };
                try testing.expect(object.equal(&test_objects[digit - '0']));
            }
            try testing.expectEqual(null, finder.next(test_key));
            try testing.expectEqual(null, finder.next(test_key));
            try testing.expectEqual(case.lookalikes, finder.lookalikes);
        }
    }
}

// Generated from this file, never written by hand; an implementation in
// another language must give every value.
test "pack name: the cross-language vectors are the committed ones" {
    var buffer: [32 * 1024]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buffer);
    var json = std.json.writeStream(stream.writer(), .{ .whitespace = .indent_2 });
    defer json.deinit();

    try json.beginObject();
    try json.objectField("label");
    try json.write(mac_label);
    try json.objectField("key");
    try json.print("\"{s}\"", .{std.fmt.fmtSliceHexLower(test_secret)});

    try json.objectField("types");
    try json.beginObject();
    for (std.enums.values(Extension)) |extension| {
        try json.objectField(@tagName(extension));
        try json.write(extension.content_type());
    }
    try json.endObject();

    try json.objectField("names");
    try json.beginArray();
    for (&test_objects) |*object| {
        var name_buffer: [name_size_max]u8 = undefined;
        var key_buffer: [key_size_max]u8 = undefined;
        try json.beginObject();
        try json.objectField("name");
        try json.write(write(&name_buffer, object, test_key));
        try json.objectField("store_key");
        try json.write(object.key_write(&key_buffer));
        try json.objectField("public");
        try json.write(object.kind == .public);
        try json.objectField("time_ms");
        try json.write(object.time_ms);
        try json.objectField("random");
        try json.print("\"{x:0>32}\"", .{object.random});
        try json.objectField("size");
        try json.write(object.size);
        try json.objectField("extension");
        try json.write(@tagName(object.extension));
        try json.endObject();
    }
    try json.endArray();

    // Each text, the names that are found in it by their place above, and
    // how often the prefix stood there without a name.
    try json.objectField("texts");
    try json.beginArray();
    for (&find_cases) |*case| {
        var case_buffer: [1024]u8 = undefined;
        try json.beginObject();
        try json.objectField("text");
        try json.write(find_case_text(&case_buffer, case));
        try json.objectField("names");
        try json.beginArray();
        for (case.names) |digit| try json.write(digit - '0');
        try json.endArray();
        try json.objectField("lookalikes");
        try json.write(case.lookalikes);
        try json.endObject();
    }
    try json.endArray();
    try json.endObject();
    try stream.writer().writeByte('\n');

    const vectors = @import("vectors.zig");
    try vectors.check("packages/vectors/pack_name_vectors.json", .text, stream.getWritten());
}
