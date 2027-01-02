//! The limits of a build, each with its reason, and how the values that
//! come in are written. A helper of the actions: it works values out and
//! changes nothing.

const std = @import("std");
const assert = std.debug.assert;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// Of every piece of a text but its last. Sent as base64 it is exactly
/// `piece_text_bytes`, which a request's body of 16,384 (`body_max` in
/// .framework) has room for with what is beside it, whatever the bytes
/// are. As it is, a text has no such bound: its line ends and quotes are
/// escaped, and a cut can fall inside a character.
pub const piece_bytes = 12_000;
pub const piece_text_bytes = std.base64.standard.Encoder.calcSize(piece_bytes);

/// A file's two texts, its source and its facts', when they are short enough
/// to be sent within the request that saves the file (`save_file`): both as
/// base64, together. The rest of a body of 16,384 is for the path, three
/// hashes and the numbers. Either is then a text of one piece.
pub const save_text_bytes_max = 15_000;

/// A source file, and with it any text: the scanner reads no longer one
/// (`file_size_max` in src/build_diagnostic.zig, held to this number in
/// src/annotation_emit.zig).
pub const source_bytes_max = 1024 * 1024;

/// The pieces that one action hashes of a text. Their 192,000 bytes fit
/// what it is given (235,544 at our `body_max`), and are whole blocks of
/// SHA-256, so nothing is left over between two steps but its eight words.
pub const hash_step_parts = 16;

/// The text of one file's facts: what one action is given at once holds
/// this and little more (235,544 bytes at our `body_max`).
pub const facts_bytes_max = 200_000;
pub const facts_parts_max = parts_of(facts_bytes_max);

/// The files one request names: with paths of an ordinary length they fit
/// its body.
pub const names_max = 150;

/// A path: what a file system holds in one name.
pub const path_bytes_max = 255;

/// The files of a build: as many as the scanner reads (`files_max` in
/// src/build_diagnostic.zig).
pub const files_max = 65_536;

/// What the server holds a project to, and the text of its files with it.
/// Its own are `operations_max`, `statuses_max` and `worker_operations_max`
/// (`src/dte/protocol.zig`) and `body_max_floor` and `body_max_ceiling`
/// (`src/dte/http.zig`), with the reason of each; Kissly's build is not
/// made when one here is another number (`src/annotation_emit.zig`).
pub const operations_max = 1_000;
pub const statuses_max = 1_000;
pub const worker_operations_max = 32;
pub const body_max_floor = 1024;
pub const body_max_ceiling = 65_535;

/// What `seal_build` is given at once: every fact of a build and its other
/// inputs, as the rows that hold them. One action's rows have room for
/// 235,544 bytes at our `body_max`; the rest is for what the sums leave out.
/// The scanner takes a project with more.
pub const seal_bytes_max = 150_000;

/// A generated file is kept in parts of at most this: one value of a write
/// holds 65,535 bytes, and a page a part as base64 (`output_text_bytes`).
pub const output_part_bytes = 60_000;
pub const output_text_bytes = std.base64.standard.Encoder.calcSize(output_part_bytes);

/// Both generated files together: an action's writes have room for 262,144
/// bytes, with their SQL.
pub const outputs_bytes_max = 200_000;

/// The parts of one generated file, each at least as long as
/// `output_part_bytes` less a character cut in two.
pub const output_parts_max = 4;

comptime {
    assert(output_parts_max * (output_part_bytes - 3) >= outputs_bytes_max);
    assert(output_text_bytes == 80_000);
    assert(piece_text_bytes == 16_000);
    assert(save_text_bytes_max <= piece_text_bytes);
    assert(parts_of(source_bytes_max) == 88);
    assert(hash_steps_of(parts_of(source_bytes_max)) == 6);
    assert(hash_step_parts * piece_bytes % Sha256.block_length == 0);
    assert((hash_step_parts + 1) * piece_bytes < 235_544);
    assert(facts_parts_max == 17);
}

/// How many pieces a text of `bytes` is cut in: one at least, so that an
/// empty text is there too.
pub fn parts_of(bytes: u32) u32 {
    return @max(1, std.math.divCeil(u32, bytes, piece_bytes) catch unreachable);
}

/// The bytes of one piece of a text of `bytes`: rule 3, from which every
/// action that writes or joins pieces takes it.
pub fn piece_bytes_of(bytes: u32, part: u32) u32 {
    assert(part < parts_of(bytes));
    const size = @min(bytes - part * piece_bytes, piece_bytes);
    // Every piece but the last is whole, and only an empty text has an
    // empty one.
    if (part + 1 < parts_of(bytes)) assert(size == piece_bytes);
    if (size == 0) assert(bytes == 0);
    return size;
}

/// The actions that hash a text of so many pieces, one at least.
pub fn hash_steps_of(parts: u32) u32 {
    assert(parts > 0);
    return std.math.divCeil(u32, parts, hash_step_parts) catch unreachable;
}

/// What SHA-256 has come to after whole blocks: its eight words.
pub fn hash_state(hasher: *const Sha256) [32]u8 {
    assert(hasher.buf_len == 0);
    assert(hasher.total_len > 0);
    var state: [32]u8 = undefined;
    for (hasher.s, 0..) |word, index| {
        std.mem.writeInt(u32, state[index * 4 ..][0..4], word, .big);
    }
    return state;
}

/// The hash that `hash_state` was taken of, after so many bytes.
pub fn hash_resume(state: *const [32]u8, bytes: u64) Sha256 {
    assert(bytes > 0);
    assert(bytes % Sha256.block_length == 0);
    var hasher = Sha256.init(.{});
    for (&hasher.s, 0..) |*word, index| {
        word.* = std.mem.readInt(u32, state[index * 4 ..][0..4], .big);
    }
    hasher.total_len = bytes;
    assert(hasher.buf_len == 0);
    return hasher;
}

/// A hash as it is sent and kept: 32 lowercase hex digits.
pub fn hash_valid(text: []const u8) bool {
    if (text.len != 32) return false;
    for (text) |char| switch (char) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

/// The hash of a text: SHA-256, its first 16 bytes.
pub fn hash_of(text: []const u8) [32]u8 {
    var hasher = Sha256.init(.{});
    hasher.update(text);
    return hash_end(&hasher);
}

/// The hash of a text given to `hasher` piece by piece.
pub fn hash_end(hasher: *Sha256) [32]u8 {
    const digest = hasher.finalResult();
    return std.fmt.bytesToHex(digest[0..16], .lower);
}

/// A file's path from the project's folder, and never out of it. Nor does
/// it hold a character that means something in a page.
pub fn path_valid(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path.len > path_bytes_max) return false;
    // `:operations` and the like are a build's other inputs.
    if (path[0] == '/' or path[0] == ':') return false;
    for (path) |char| switch (char) {
        0...31, 127, '<', '>', '&', '"', '\'', '\\' => return false,
        else => {},
    };
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |name| {
        if (name.len == 0) return false;
        if (std.mem.eql(u8, name, ".")) return false;
        if (std.mem.eql(u8, name, "..")) return false;
    }
    return true;
}

test "paths: of the project, and no way out of it" {
    for ([_][]const u8{ "src/a.zig", "a", "plugins/p/src/..b.ts", "src/é.ts" }) |path| {
        try std.testing.expect(path_valid(path));
    }
    for ([_][]const u8{
        "",         "/a", "../a", "a/../b", "a/..", "./a", "a//b", "a/", ":options", "a\nb", "a>b",
        "a" ** 256,
    }) |path| try std.testing.expect(!path_valid(path));
}

test "parts: a text has one way of being cut" {
    for ([_][2]u32{
        .{ 0, 1 },      .{ 1, 1 },      .{ 11_999, 1 },   .{ 12_000, 1 },            .{ 12_001, 2 },
        .{ 24_000, 2 }, .{ 24_001, 3 }, .{ 200_000, 17 }, .{ source_bytes_max, 88 },
    }) |case| try std.testing.expectEqual(case[1], parts_of(case[0]));
}

test "pieces: their bytes add to the text's" {
    for ([_]u32{ 0, 1, 11_999, 12_000, 12_001, 24_000, 24_001, 200_000 }) |bytes| {
        var sum: u32 = 0;
        for (0..parts_of(bytes)) |part| sum += piece_bytes_of(bytes, @intCast(part));
        try std.testing.expectEqual(bytes, sum);
    }
    try std.testing.expectEqual(1, piece_bytes_of(12_001, 1));
}

test "hash: a text hashed in steps has the hash it has at once" {
    const step = hash_step_parts * piece_bytes;
    const gpa = std.testing.allocator;
    const text = try gpa.alloc(u8, source_bytes_max);
    defer gpa.free(text);

    var random = std.Random.DefaultPrng.init(std.testing.random_seed);
    random.random().bytes(text);
    // From one step to the six of the longest text, and around each end.
    for ([_]usize{
        1,        step - 1, step,         step + 1,         2 * step - 1,
        2 * step, 800_000,  5 * step + 1, source_bytes_max,
    }) |bytes| {
        var hasher = Sha256.init(.{});
        var done: usize = 0;
        var steps: u32 = 1;
        while (bytes - done > step) : (steps += 1) {
            hasher.update(text[done..][0..step]);
            done += step;
            // All that is kept of it.
            const state = hash_state(&hasher);
            hasher = hash_resume(&state, done);
        }
        hasher.update(text[done..bytes]);
        try std.testing.expectEqualStrings(&hash_of(text[0..bytes]), &hash_end(&hasher));
        try std.testing.expectEqual(hash_steps_of(parts_of(@intCast(bytes))), steps);
    }
}

test "hash: 32 lowercase hex digits" {
    try std.testing.expect(hash_valid(&hash_of("")));
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb924", &hash_of(""));
    for ([_][]const u8{ "", "E3b0c44298fc1c149afbf4c8996fb924", "e3b0" }) |text| {
        try std.testing.expect(!hash_valid(text));
    }
}
