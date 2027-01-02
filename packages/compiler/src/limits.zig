//! The limits of a build, each with its reason, and how the values that
//! come in are written. A helper of the actions: it works values out and
//! changes nothing.

const std = @import("std");
const assert = std.debug.assert;
const Sha256 = std.crypto.hash.sha2.Sha256;

const parts = @import("parts.zig");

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

/// The text of a file's facts that one action is given: this and little more
/// is what it holds (235,544 bytes at our `body_max`). A file with more sends
/// them in parts of whole trees (`facts.parts_cut`).
pub const facts_bytes_max = 200_000;

/// The lists a part's text is cut in, each one value of a write: with the
/// file's own row, its source's piece and text, they stay under the writes of
/// one action (21). Facts of 200,000 bytes are four, and more only when
/// single facts are thousands of bytes long.
pub const facts_lists_max = 16;

/// What `parts_cut` is given: each list takes two brackets and a line end
/// where a fact's comma is counted once.
pub const facts_part_bytes_max = facts_bytes_max - 2 * facts_lists_max;

/// The parts of one file's facts. The longest source is 1 MiB, and a fact of
/// it some 100 bytes: one for every eight bytes of source would be 66 parts.
pub const facts_file_parts_max = 128;
pub const facts_parts_max = pieces(facts_bytes_max).count();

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

/// The rows that `make_part` is given of actions: all that the lines of those
/// it makes follow from, and a row of each whose lines are there. An action's
/// rows have room for 235,544 bytes at our `body_max`; the statuses and the
/// options are beside these. What of one action alone is more is the
/// scanner's: 16 queries of 255 parameters are.
pub const part_bytes_max = 150_000;
/// The statuses it is given beside them: of 255 bytes each, 52,800.
pub const part_statuses_max = 200;
/// How many actions one part looks at, of which some or all are made. Of each
/// its facts are added up, also when its lines are there: were there no end to
/// it, every part of a large project would read all of the project. What an
/// excess gets is another part.
pub const part_actions_max = 100;
/// What an action's lines were made of (`compile_lines.MadeOf`): a file of its
/// takes 358 bytes of its room or more, and 41 of this; what it names 108, and
/// 6 of this.
pub const made_of_bytes_max = 30_000;
/// The text of `:options`: how long a body may be, and a folder's path.
pub const options_bytes_max = 4_096;
/// The lines of a generated file that one page gives, as base64
/// (`output_text_bytes`): one value of a row holds 65,535 bytes.
pub const output_part_bytes = 60_000;
pub const output_text_bytes = std.base64.standard.Encoder.calcSize(output_part_bytes);

/// Of the lines in one place of a generated file, what one row keeps. As JSON
/// it is at most six times as long, with every byte escaped, and then still
/// fits one value of a write (`written_list_bytes`).
pub const line_bytes_max = 10_000;

/// A list of rows, as JSON, is one value of a write: at most 65,535 bytes.
pub const written_list_bytes = 65_000;

/// Every list that one action writes, together: its writes have room for
/// 262,144 bytes, with their SQL.
pub const written_bytes_max = 240_000;

/// Those lists, of three tables. No two of one that follow each other would
/// fit one.
pub const written_lists_max = 2 * written_bytes_max / written_list_bytes + 3;

comptime {
    // Any row of lines is in one page, and with its numbers in one list.
    assert(line_bytes_max <= output_part_bytes);
    assert(6 * line_bytes_max + 2 * path_bytes_max + 200 <= written_list_bytes);
    // Beside them a part writes one row, and the seal two.
    assert(written_lists_max + 2 <= 21);
    assert(part_bytes_max / 358 * 41 < made_of_bytes_max);
    assert(part_bytes_max / 108 * 6 < made_of_bytes_max);
    assert(2 * made_of_bytes_max + 1000 < written_list_bytes);
    // Two numbers and a name, as a row: a name is at most 255 bytes.
    assert(part_bytes_max + part_statuses_max * (255 + 9) + options_bytes_max < 220_000);
    assert(output_text_bytes == 80_000);
    assert(piece_text_bytes == 16_000);
    assert(save_text_bytes_max <= piece_text_bytes);
    assert(pieces(source_bytes_max).count() == 88);
    assert(hash_steps_of(pieces(source_bytes_max).count()) == 6);
    assert(hash_step_parts * piece_bytes % Sha256.block_length == 0);
    assert((hash_step_parts + 1) * piece_bytes < 235_544);
    assert(facts_parts_max == 17);
}

/// Rule 3: a text has one way of being cut in pieces. `bytes` comes from a
/// request, so an action holds it to its limit first, and answers what is
/// longer.
pub fn pieces(bytes: u32) parts.Cut {
    // The longest of any text, which the other limits are below.
    assert(bytes <= source_bytes_max);
    return .{ .bytes = bytes, .part_bytes = piece_bytes };
}

/// The actions that hash a text of so many pieces, one at least.
pub fn hash_steps_of(count: u32) u32 {
    assert(count > 0);
    return std.math.divCeil(u32, count, hash_step_parts) catch unreachable;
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

/// The most bytes of a request's body, and of the data its route gives on:
/// Kissly's own, when a project says no `body_max`.
pub const body_bytes_max = 16_384;

/// Whether the action can be given `data`. What a request left out is written
/// in its data, and a list given on as text has a stroke before each quote, so
/// a body just short enough can be data that is too long. Nobody who says all
/// there is to say sends one (`compile_orchestrator.zig`), and a route that
/// gives on none of it says so: no action takes the request.
pub fn data_fits(data: anytype) bool {
    var counting = std.io.countingWriter(std.io.null_writer);
    std.json.stringify(data, .{}, counting.writer()) catch unreachable; // It only counts.
    return counting.bytes_written <= body_bytes_max;
}

/// What a build names. Its files, and what is of none: which number each action
/// has, and of each file that has any, what follows from more than it
/// (`facts.plan_apart`). These are read; the options are a text, and no fact.
pub const Reading = enum { file, operations, plan, options };

pub const operations_name = ":operations";
pub const options_name = ":options";
pub const plan_prefix = ":plan/";

/// Null for a name that none has.
pub fn reading_of(name: []const u8) ?Reading {
    if (std.mem.eql(u8, name, operations_name)) return .operations;
    if (std.mem.eql(u8, name, options_name)) return .options;
    if (std.mem.startsWith(u8, name, plan_prefix)) {
        return if (path_valid(name[plan_prefix.len..])) .plan else null;
    }
    return if (path_valid(name)) .file else null;
}

/// The most bytes of a text `reading_text` gives.
pub const reading_text_max = 32 + 1 + 32;

/// The text of a reading that is of no file. It is not its facts again, but
/// what they are known by: their hash, and for a plan before it the hash of
/// the source it is of. Other facts, or another source, have another name.
pub fn reading_text(
    buffer: *[reading_text_max]u8,
    source_hash: ?[]const u8,
    facts_hash: []const u8,
) []const u8 {
    assert(hash_valid(facts_hash));
    const source = source_hash orelse {
        return std.fmt.bufPrint(buffer, "{s}", .{facts_hash}) catch unreachable;
    };
    assert(hash_valid(source));
    return std.fmt.bufPrint(buffer, "{s}\n{s}", .{ source, facts_hash }) catch unreachable;
}

/// Whether `text` is one that `reading_text` gives for these facts.
pub fn reading_text_valid(reading: Reading, text: []const u8, facts_hash: []const u8) bool {
    var buffer: [reading_text_max]u8 = undefined;
    const source_hash: ?[]const u8 = switch (reading) {
        .file, .options => unreachable,
        .operations => null,
        .plan => source: {
            if (text.len != reading_text_max) return false;
            if (!hash_valid(text[0..32])) return false;
            break :source text[0..32];
        },
    };
    return std.mem.eql(u8, text, reading_text(&buffer, source_hash, facts_hash));
}

/// A file's path from the project's folder, and never out of it. Nor does
/// it hold a character that means something in a page.
pub fn path_valid(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path.len > path_bytes_max) return false;
    // `:operations` and the like are no file's (`reading_of`).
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
    }) |case| try std.testing.expectEqual(case[1], pieces(case[0]).count());
    // And an action hashes so many of them.
    for ([_][2]u32{ .{ 1, 1 }, .{ 16, 1 }, .{ 17, 2 }, .{ 32, 2 }, .{ 33, 3 } }) |case| {
        try std.testing.expectEqual(case[1], hash_steps_of(case[0]));
    }
}

test "data: as long as a body may be, with what a request left out" {
    const Data = struct { files: []const u8, last: bool = true };
    const around = "{\"files\":\"\",\"last\":true}".len;
    const text: [body_bytes_max]u8 = @splat('a');
    try std.testing.expect(data_fits(Data{ .files = text[around..] }));
    try std.testing.expect(!data_fits(Data{ .files = text[around - 1 ..] }));
    // A quote is two bytes of it.
    const quotes: [body_bytes_max / 2]u8 = @splat('"');
    try std.testing.expect(data_fits(Data{ .files = quotes[around..] }));
    try std.testing.expect(!data_fits(Data{ .files = &quotes }));
}

test "reading: its name says what it is of, and its text which" {
    const a = "0123456789abcdef" ** 2;
    const b = "fedcba9876543210" ** 2;
    var buffer: [reading_text_max]u8 = undefined;
    try std.testing.expectEqual(.operations, reading_of(":operations"));
    try std.testing.expectEqual(.options, reading_of(":options"));
    try std.testing.expectEqual(.plan, reading_of(":plan/src/a.zig"));
    try std.testing.expectEqual(.file, reading_of("plan/src/a.zig"));
    for ([_][]const u8{
        "",       ":",        ":option",           ":operation",
        ":plan/", ":plan//a", ":plan/:operations", ":plan/../a",
    }) |name| try std.testing.expectEqual(null, reading_of(name));
    try std.testing.expectEqualStrings(b, reading_text(&buffer, null, b));
    try std.testing.expect(reading_text_valid(.operations, b, b));
    try std.testing.expect(!reading_text_valid(.operations, a, b));
    try std.testing.expect(reading_text_valid(.plan, a ++ "\n" ++ b, b));
    try std.testing.expect(!reading_text_valid(.plan, a ++ "\n" ++ b, a));
    try std.testing.expect(!reading_text_valid(.plan, b, b));
    try std.testing.expect(!reading_text_valid(.plan, "x" ** 32 ++ "\n" ++ b, b));
    try std.testing.expect(!reading_text_valid(.operations, a ++ "\n" ++ b, b));
}

test "hash: 32 lowercase hex digits" {
    try std.testing.expect(hash_valid(&hash_of("")));
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb924", &hash_of(""));
    for ([_][]const u8{ "", "E3b0c44298fc1c149afbf4c8996fb924", "e3b0" }) |text| {
        try std.testing.expect(!hash_valid(text));
    }
}
