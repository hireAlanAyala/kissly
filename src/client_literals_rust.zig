//! A Rust action's file, as the client build reads it: what
//! `client_literals.zig` finds in a TypeScript file, found in a Rust one.
//! The compiler of a page's client code (`client_markup.zig`,
//! `client_build.zig`) is one for all. Working, not official.
//!
//! The file is read by its tokens (`annotation_rust.zig`), as the rest of
//! the build reads Rust: no macro is expanded and no type is resolved. What
//! that leaves to the Rust compiler is its own to refuse.
//!
//! A page is written with `html![..]`, where a string is markup and every
//! other part a value put in the page. So one `html!` is one literal: its
//! strings one after the other (`Literal.parts`), with a hole where
//! something else stands between two of them. Neighbours that are no
//! strings are one hole, as they stand in one place. Any other string,
//! plain or raw, is a literal of its own. Bytes and C strings are none, nor
//! is what stands in an attribute (`#[..]`) or in a `#[cfg(test)]` module:
//! none of it is in the program.
//!
//! Rust also prints a value into text by a format (`format!`, `write!`,
//! `writeln!`, `format_args!`). Such a string is read as the text the
//! macro writes: `{{` is one `{`, and a placeholder is a hole. It becomes
//! markup only where the action says so (`Html::trusted`), and it is held
//! to the same rules of place.
//!
//! What a string is not here: its `tagged` is false and its function
//! returns no value to refuse (`Literals.returns`), as a render's type is
//! `()`. `Literals.imports` is empty: a file names another as a module
//! (`Literals.modules`).

const std = @import("std");
const assert = std.debug.assert;

const diagnostic = @import("build_diagnostic.zig");
const literals = @import("client_literals.zig");
const product = @import("product.zig");
const rust = @import("annotation_rust.zig");
const Span = diagnostic.Span;
const Hole = literals.Hole;
const Literal = literals.Literal;
const Literals = literals.Literals;
const Range = rust.Range;

/// `Literal.encoder` of every string: the SDK's encoder
/// (`packages/rust/sdk/src/signal.rs`), by its whole path, so nothing is
/// brought into the file first.
const encoder: literals.Encoder = .{
    .before = "::" ++ product.package ++ "::__sdk_glue::signal_value(&(",
    .between = "), \"",
    .after = "\")",
};

const words_format = "the value is put in by a format; write the page with `html![..]`";
const words_several = "more than one value stands here";

/// The macros whose text is a format, and where it stands among what they
/// are given.
const formats = [_]struct { name: []const u8, place: u32 }{
    .{ .name = "format", .place = 0 },
    .{ .name = "format_args", .place = 0 },
    .{ .name = "write", .place = 1 },
    .{ .name = "writeln", .place = 1 },
};

/// The macros whose strings never reach a page (`Literal.lone`): they
/// compare, stop the program or write to its log.
const macros_apart = [_][]const u8{
    "assert",        "assert_eq",       "assert_ne", "debug_assert",
    "eprint",        "debug_assert_eq", "eprintln",  "debug_assert_ne",
    "matches",       "panic",           "print",     "println",
    "unimplemented", "unreachable",     "todo",
};

/// The methods of a text whose first argument is only looked for.
const methods_reading = [_][]const u8{
    "contains",           "ends_with",     "eq_ignore_ascii_case", "find",
    "matches",            "match_indices", "replace",              "rfind",
    "rsplit",             "rsplit_once",   "split",                "split_once",
    "split_terminator",   "starts_with",   "strip_prefix",         "strip_suffix",
    "trim_start_matches", "trim_matches",  "trim_end_matches",     "split_inclusive",
};

/// Every string of `content`, a literal whose hole holds another before
/// that one, in the order they begin. Allocates in `arena`, which owns the
/// result.
pub fn read(arena: std.mem.Allocator, content: []const u8) error{OutOfMemory}!Literals {
    var reader: Reader = .{
        .arena = arena,
        .file = .{
            .source = content,
            .tokens = try rust.tokens_read(arena, content),
            .structs = &.{},
            .enums = &.{},
            .uses = &.{},
        },
    };
    return reader.file_read() catch |err| switch (err) {
        error.Stop => .{ .items = &.{}, .calls = &.{}, .failure = reader.failure.? },
        error.OutOfMemory => error.OutOfMemory,
    };
}

/// A hole's expression, for the literals in it.
const Given = struct { span: Span, parent: literals.Parent };

const Reader = struct {
    arena: std.mem.Allocator,
    file: rust.File,
    failure: ?literals.Failure = null,
    /// For each token that opens a bracket, the one that closes it.
    closes: []u32 = &.{},
    /// The tokens that are not the program's.
    skipped: []bool = &.{},
    /// Of a token that is a string: its literal.
    of_token: std.AutoHashMapUnmanaged(u32, u32) = .{},
    /// In the order they begin.
    items: std.ArrayListUnmanaged(Literal) = .{},
    calls: std.ArrayListUnmanaged(literals.Call) = .{},
    selectors: std.ArrayListUnmanaged(literals.Selector) = .{},
    given: std.ArrayListUnmanaged(Given) = .{},
    /// The calls that run SQL.
    sql: std.ArrayListUnmanaged(Span) = .{},
    holes_named: u32 = 0,

    const Error = error{ Stop, OutOfMemory };

    fn stop(
        reader: *Reader,
        reason: @FieldType(literals.Failure, "reason"),
        offset: u32,
    ) Error {
        reader.failure = .{ .reason = reason, .offset = offset };
        return error.Stop;
    }

    fn file_read(reader: *Reader) Error!Literals {
        try reader.brackets_read();
        try reader.skipped_read();
        try reader.strings_read();
        const count: u32 = @intCast(reader.file.tokens.len);
        for (0..count) |index| {
            const at: u32 = @intCast(index);
            if (reader.skipped[at]) continue;
            if (reader.file.is(at, "!")) try reader.macro_read(at);
            if (reader.file.is(at, ".")) try reader.method_read(at);
            if (reader.file.tokens[at].tag == .text) reader.compared_read(at);
        }
        try reader.places_read();
        for (reader.items.items) |*literal| {
            // The compiler reads a line break of any kind as one `\n`.
            literal.* = try literals.normalise_line_breaks(reader.arena, literal.*);
        }
        return .{
            .items = reader.items.items,
            .calls = reader.calls.items,
            .selectors = reader.selectors.items,
            .modules = try reader.modules_read(),
            .function_word = "fn ",
            .failure = null,
        };
    }

    fn token_start(reader: *const Reader, at: u32) u32 {
        return reader.file.tokens[at].start;
    }

    fn token_end(reader: *const Reader, at: u32) u32 {
        return reader.file.tokens[at].end;
    }

    fn span_of(reader: *const Reader, range: Range) Span {
        assert(range.len() > 0);
        return .{
            .start = reader.token_start(range.start),
            .end = reader.token_end(range.end - 1),
        };
    }

    /// What is between the brackets at `open`, cut at its commas.
    fn arguments_of(reader: *const Reader, open: u32) Error![]const Range {
        return reader.file.parts(
            reader.arena,
            .{ .start = open + 1, .end = reader.closes[open] },
            false,
        );
    }

    fn word_in(reader: *const Reader, at: u32, words: []const []const u8) bool {
        for (words) |word| if (reader.file.is(at, word)) return true;
        return false;
    }

    // -----------------------------------------------------------------
    // The file's tokens
    // -----------------------------------------------------------------

    /// Every bracket and its other half. A file where one has none does not
    /// parse, and is not read.
    fn brackets_read(reader: *Reader) Error!void {
        const file = &reader.file;
        // A string that nothing closes holds the rest of the file, brackets
        // and all: that is what is wrong.
        if (file.tokens.len > 0) {
            const last: u32 = @intCast(file.tokens.len - 1);
            if (file.tokens[last].tag == .text) _ = try reader.text_read(last);
        }
        reader.closes = try reader.arena.alloc(u32, file.tokens.len);
        @memset(reader.closes, 0);
        var open: std.ArrayListUnmanaged(u32) = .{};
        for (file.tokens, 0..) |token, index| {
            if (token.tag != .punctuation or token.end - token.start != 1) continue;
            const expected: u8 = switch (file.source[token.start]) {
                '(', '[', '{' => {
                    try open.append(reader.arena, @intCast(index));
                    continue;
                },
                ')' => '(',
                ']' => '[',
                '}' => '{',
                else => continue,
            };
            const last = open.pop() orelse return reader.stop(.syntax, token.start);
            if (file.source[file.tokens[last].start] != expected) {
                return reader.stop(.syntax, token.start);
            }
            reader.closes[last] = @intCast(index);
        }
        if (open.pop()) |last| return reader.stop(.syntax, reader.token_start(last));
    }

    /// Attributes, and the modules of the file's own tests.
    fn skipped_read(reader: *Reader) Error!void {
        const file = &reader.file;
        reader.skipped = try reader.arena.alloc(bool, file.tokens.len);
        @memset(reader.skipped, false);
        var tests = false;
        var at: u32 = 0;
        while (at < file.tokens.len) {
            const bracket = at + @as(u32, if (file.is(at + 1, "!")) 2 else 1);
            if (file.is(at, "#") and file.is(bracket, "[")) {
                const close = reader.closes[bracket];
                const cfg = close - bracket == 5 and file.is(bracket + 1, "cfg") and
                    file.is(bracket + 3, "test");
                tests = tests or cfg;
                @memset(reader.skipped[at .. close + 1], true);
                at = close + 1;
                continue;
            }
            if (tests and file.is(at, "mod") and file.is(at + 2, "{")) {
                const close = reader.closes[at + 2];
                @memset(reader.skipped[at .. close + 1], true);
                at = close;
            }
            tests = false;
            at += 1;
        }
    }

    /// The literals: each `html!` at its bracket, and every string that is
    /// not a part of one.
    fn strings_read(reader: *Reader) Error!void {
        const file = &reader.file;
        for (file.tokens, 0..) |token, index| {
            const at: u32 = @intCast(index);
            if (reader.skipped[at]) continue;
            if (reader.page_opens(at)) {
                try reader.page_read(at);
            } else if (token.tag == .text and !reader.of_token.contains(at)) {
                const text = try reader.text_read(at) orelse continue;
                const offsets = try reader.arena.alloc(u32, text.offsets.len);
                for (text.offsets, offsets) |from, *offset| offset.* = token.start + from;
                const parts = try reader.arena.alloc(literals.Part, 1);
                parts[0] = part_of(token, text);
                try reader.of_token.put(reader.arena, at, @intCast(reader.items.items.len));
                try reader.items.append(reader.arena, literal_of(
                    .{ .start = token.start, .end = token.end },
                    text.value,
                    offsets,
                    parts,
                ));
            }
        }
    }

    /// The string at the token `at`, or null for bytes and a C string.
    fn text_read(reader: *Reader, at: u32) Error!?rust.Text {
        const token = reader.file.tokens[at];
        assert(token.tag == .text);
        const written = token.text(reader.file.source);
        switch (try rust.text_read(reader.arena, written)) {
            .text => |text| return text,
            .escape_refused => |from| return reader.stop(.unreadable, token.start + from),
            .other => {
                const text = written[0] == 'r' or written[0] == '"';
                // One that nothing closes runs to the end of the file.
                return if (text) reader.stop(.syntax, token.start) else null;
            },
        }
    }

    // -----------------------------------------------------------------
    // `html![..]`
    // -----------------------------------------------------------------

    /// The bracket `at` opens what an `html!` is given.
    fn page_opens(reader: *const Reader, at: u32) bool {
        const bracket = reader.word_in(at, &.{ "[", "(", "{" });
        return bracket and at >= 2 and reader.file.is(at - 1, "!") and
            reader.file.is(at - 2, "html");
    }

    fn part_string(reader: *const Reader, part: Range) bool {
        return part.len() == 1 and reader.file.tokens[part.start].tag == .text;
    }

    fn page_read(reader: *Reader, open: u32) Error!void {
        const arena = reader.arena;
        const close = reader.closes[open];
        const given = try reader.arguments_of(open);
        const literal_index: u32 = @intCast(reader.items.items.len);
        var text: std.ArrayListUnmanaged(u8) = .{};
        var offsets: std.ArrayListUnmanaged(u32) = .{};
        var parts: std.ArrayListUnmanaged(literals.Part) = .{};
        var holes: std.ArrayListUnmanaged(Hole) = .{};
        var hole_last: ?usize = null;
        var index: usize = 0;
        while (index < given.len) {
            if (reader.part_string(given[index])) {
                const at = given[index].start;
                const token = reader.file.tokens[at];
                index += 1;
                // Bytes: the macro takes none.
                const string = try reader.text_read(at) orelse continue;
                // A hole ends where the string after it begins.
                if (hole_last) |hole| holes.items[hole].span.end = token.start + string.start;
                hole_last = null;
                try text.appendSlice(arena, string.value);
                for (string.offsets) |from| try offsets.append(arena, token.start + from);
                try parts.append(arena, part_of(token, string));
                try reader.of_token.put(arena, at, literal_index);
                continue;
            }
            const first = index;
            while (index < given.len and !reader.part_string(given[index])) index += 1;
            const range: Range = .{ .start = given[first].start, .end = given[index - 1].end };
            // `a,,b`, which does not compile.
            if (range.len() == 0) continue;
            const hole = try reader.page_hole(range, index - first, .{
                // From quote to quote; at an end, the macro's own bracket.
                .start = if (parts.getLastOrNull()) |part|
                    part.text.end
                else
                    reader.token_start(open),
                .end = reader.token_end(close),
            }, @intCast(text.items.len));
            try text.appendSlice(arena, hole.name);
            try offsets.appendNTimes(arena, hole.span.start, hole.name.len);
            try reader.given.append(arena, .{ .span = hole.expression, .parent = .{
                .literal = literal_index,
                .hole = @intCast(holes.items.len),
            } });
            hole_last = holes.items.len;
            try holes.append(arena, hole);
        }
        // Nothing here is written in the file: what the values are is.
        if (parts.items.len == 0) {
            reader.given.items.len -= holes.items.len;
            return;
        }
        var literal = literal_of(
            .{ .start = reader.token_start(open), .end = reader.token_end(close) },
            text.items,
            offsets.items,
            parts.items,
        );
        literal.holes = holes.items;
        try reader.items.append(arena, literal);
    }

    fn page_hole(
        reader: *Reader,
        range: Range,
        count: usize,
        span: Span,
        start: u32,
    ) Error!Hole {
        const expression = reader.span_of(range);
        const arguments = try reader.arena.alloc(literals.Argument, 1);
        arguments[0] = if (count > 1) .{ .call = words_several } else .{ .expression = .{
            .span = expression,
            .refused = reader.no_signal(range),
        } };
        const name = try reader.hole_name();
        return .{
            .start = start,
            .end = start + @as(u32, @intCast(name.len)),
            .span = span,
            .said = expression,
            .expression = expression,
            .name = name,
            .choice = count == 1 and try reader.choice(range),
            .arguments = arguments,
        };
    }

    fn hole_name(reader: *Reader) Error![]const u8 {
        defer reader.holes_named += 1;

        return std.fmt.allocPrint(reader.arena, "__kh{d}__", .{reader.holes_named});
    }

    /// A value written in place that is no text, bool or number, so no
    /// signal's first value. Of every other the Rust compiler alone knows
    /// the type.
    fn no_signal(reader: *const Reader, range: Range) bool {
        const file = &reader.file;
        if (range.len() == 1) return file.is(range.start, "None");
        if (file.is(range.start, "[")) return reader.closes[range.start] + 1 == range.end;
        return file.is(range.start + 1, "!") and reader.word_in(range.start, &.{ "html", "vec" });
    }

    /// `if c { html![..] } else { html![..] }`, or a chain of them
    /// (`Hole.choice`).
    fn choice(reader: *const Reader, range: Range) Error!bool {
        const file = &reader.file;
        var at = range.start;
        while (file.is(at, "if")) {
            while (at < range.end and !file.is(at, "{")) {
                at = @max(at, reader.closes[at]) + 1;
            }
            if (at >= range.end or !try reader.page_alone(at)) return false;
            at = reader.closes[at] + 1;
            if (at >= range.end or !file.is(at, "else")) return false;
            at += 1;
        }
        if (at == range.start or !file.is(at, "{")) return false;
        return reader.closes[at] + 1 == range.end and try reader.page_alone(at);
    }

    /// The block at `open` is one `html!`, which is a literal, its values'
    /// places checked from where the block stands: it has a string, or
    /// nothing at all.
    fn page_alone(reader: *const Reader, open: u32) Error!bool {
        assert(reader.file.is(open, "{"));
        const bracket = open + 3;
        if (!reader.page_opens(bracket)) return false;
        if (reader.closes[bracket] + 1 != reader.closes[open]) return false;
        const given = try reader.arguments_of(bracket);
        for (given) |part| if (reader.part_string(part)) return true;
        return given.len == 0;
    }

    // -----------------------------------------------------------------
    // The macros and the calls
    // -----------------------------------------------------------------

    /// The macro whose `!` is at `at`.
    fn macro_read(reader: *Reader, at: u32) Error!void {
        const file = &reader.file;
        if (at == 0 or file.tokens[at - 1].tag != .name) return;
        const open = at + 1;
        if (!reader.word_in(open, &.{ "(", "[", "{" })) return;
        if (reader.word_in(at - 1, &macros_apart)) {
            var inside = open + 1;
            while (inside < reader.closes[open]) : (inside += 1) reader.lone_set(inside);
            return;
        }
        for (formats) |format| {
            if (!file.is(at - 1, format.name)) continue;
            const given = try reader.arguments_of(open);
            if (given.len <= format.place or !reader.part_string(given[format.place])) return;
            const index = reader.of_token.get(given[format.place].start) orelse return;
            return reader.format_read(index);
        }
    }

    /// The method after the `.` at `at`, when it is called.
    fn method_read(reader: *Reader, at: u32) Error!void {
        const file = &reader.file;
        const open = at + 2;
        if (at == 0 or !file.is(open, "(") or file.tokens[at + 1].tag != .name) return;
        const name = file.word(at + 1);
        if (reader.word_in(at + 1, &methods_reading)) reader.lone_set(open + 1);
        if (reader.word_in(at + 1, &.{ "query", "query_all", "execute" })) {
            if (reader.database(at - 1)) try reader.sql.append(reader.arena, .{
                .start = reader.token_start(open),
                .end = reader.token_end(reader.closes[open]),
            });
            return;
        }
        const field = at >= 2 and file.is(at - 2, ".");
        if (field or !file.is(at - 1, literals.page_name)) return;
        const given = try reader.arguments_of(open);
        if (std.mem.eql(u8, name, "html") and given.len == 2) {
            return reader.place_read(given[1]);
        }
        if (std.mem.eql(u8, name, "remove") and given.len == 1) {
            return reader.selector_read(given[0]);
        }
        const call = std.meta.stringToEnum(literals.CallName, name) orelse return;
        const literal = if (call == .run and given.len > 0) reader.code_of(given[0]) else null;
        if (literal) |index| reader.items.items[index].js_code = true;
        const values: ?Range = switch (call) {
            .run => if (given.len == 2) given[1] else null,
            .sig => if (given.len == 1) given[0] else null,
        };
        try reader.calls.append(reader.arena, .{
            .name = call,
            .open = reader.token_start(open),
            .literal = literal,
            .object = if (values) |range| try reader.object_of(range) else .other,
        });
    }

    /// The name at `at` is what a lifecycle runs SQL on: `db`, or a
    /// parameter of one of the SDK's types for it.
    fn database(reader: *const Reader, at: u32) bool {
        const file = &reader.file;
        if (file.tokens[at].tag != .name) return false;
        if (file.is(at, "db")) return true;
        for (0..file.tokens.len) |index| {
            if (!file.is(index, file.word(at)) or !file.is(index + 1, ":")) continue;
            // `&mut crate::PrefetchDb`: the type's last name.
            var last = index + 2;
            while (last < file.tokens.len) : (last += 1) {
                const token = file.tokens[last];
                const before = token.tag == .lifetime or file.is(last, "&") or
                    file.is(last, "mut") or file.is(last, "::") or file.is(last + 1, "::");
                if (!before) break;
            }
            for ([_][]const u8{ "PrefetchDb", "WriteDb", "WorkerDb" }) |name| {
                if (file.is(last, name)) return true;
            }
        }
        return false;
    }

    /// The code of a `page.run`: written at the call, or a `const` of the
    /// file, as fixed as that.
    fn code_of(reader: *const Reader, range: Range) ?u32 {
        const file = &reader.file;
        if (range.len() != 1) return null;
        if (reader.part_string(range)) return reader.of_token.get(range.start);
        const name = file.word(range.start);
        for (0..file.tokens.len) |index| {
            if (!file.is(index, "const") or !file.is(index + 1, name)) continue;
            if (!file.is(index + 2, ":")) continue;
            var at: u32 = @intCast(index + 3);
            while (at < file.tokens.len and !reader.word_in(at, &.{ "=", ";" })) at += 1;
            if (!file.is(at, "=") or !file.is(at + 2, ";")) return null;
            return reader.of_token.get(at + 1);
        }
        return null;
    }

    /// `&[("name", value), ..]`, by its names.
    fn object_of(reader: *Reader, range: Range) Error!literals.Object {
        const file = &reader.file;
        const open = range.start + 1;
        if (!file.is(range.start, "&") or !file.is(open, "[")) return .other;
        if (reader.closes[open] + 1 != range.end) return .other;
        const members = try reader.arguments_of(open);
        const keys = try reader.arena.alloc(literals.Key, members.len);
        for (members, keys) |member, *key| {
            if (member.len() == 0 or !file.is(member.start, "(")) return .other;
            if (reader.closes[member.start] + 1 != member.end) return .other;
            const pair = try reader.arguments_of(member.start);
            if (pair.len != 2 or !reader.part_string(pair[0])) return .other;
            const index = reader.of_token.get(pair[0].start) orelse return .other;
            const literal = &reader.items.items[index];
            key.* = .{
                .name = literal.text,
                .span = literal.span,
                .bare = name_bare(literal.text),
            };
        }
        return .{ .keys = keys };
    }

    /// `Place::Append("#list")`, however the type is named.
    fn place_read(reader: *Reader, range: Range) Error!void {
        if (range.len() < 4) return;
        const name = range.end - 4;
        if (!reader.word_in(name, &.{ "Append", "Prepend", "Before", "After" })) return;
        if (!reader.file.is(name + 1, "(")) return;
        return reader.selector_read(.{ .start = name + 2, .end = name + 3 });
    }

    fn selector_read(reader: *Reader, range: Range) Error!void {
        if (!reader.part_string(range)) return;
        const index = reader.of_token.get(range.start) orelse return;
        const literal = &reader.items.items[index];
        const found: literals.Selector = .{ .span = literal.span, .text = literal.text };
        try reader.selectors.append(reader.arena, found);
    }

    /// The string at `at` is an operand of `==` or `!=`, or a pattern of a
    /// `match`.
    fn compared_read(reader: *Reader, at: u32) void {
        const file = &reader.file;
        const before = at >= 2 and file.is(at - 1, "=") and
            (file.is(at - 2, "=") or file.is(at - 2, "!")) and
            reader.token_end(at - 2) == reader.token_start(at - 1);
        const after = file.is(at + 2, "=") and
            (file.is(at + 1, "=") or file.is(at + 1, "!")) and
            reader.token_end(at + 1) == reader.token_start(at + 2);
        const pattern = file.is(at + 1, "=>") or file.is(at + 1, "|");
        if (before or after or pattern) reader.lone_set(at);
    }

    fn lone_set(reader: *Reader, at: u32) void {
        const index = reader.of_token.get(at) orelse return;
        reader.items.items[index].lone = true;
    }

    // -----------------------------------------------------------------
    // The formats
    // -----------------------------------------------------------------

    /// A format as the text the macro writes. A brace that is neither
    /// doubled nor a placeholder's does not compile: kept as text.
    fn format_read(reader: *Reader, index: u32) Error!void {
        const arena = reader.arena;
        const from = &reader.items.items[index];
        // A format in a format's argument is a string of its own.
        assert(from.format == .none);
        var text: std.ArrayListUnmanaged(u8) = .{};
        var offsets: std.ArrayListUnmanaged(u32) = .{};
        var holes: std.ArrayListUnmanaged(Hole) = .{};
        var at: usize = 0;
        while (at < from.text.len) {
            const char = from.text[at];
            const brace = char == '{' or char == '}';
            const doubled = brace and at + 1 < from.text.len and from.text[at + 1] == char;
            const close = if (char == '{' and !doubled)
                std.mem.indexOfScalarPos(u8, from.text, at, '}')
            else
                null;
            if (close) |end| {
                const name = try reader.hole_name();
                const start: u32 = @intCast(text.items.len);
                try text.appendSlice(arena, name);
                try offsets.appendNTimes(arena, from.offset_of(at), name.len);
                try holes.append(arena, .{
                    .start = start,
                    .end = start + @as(u32, @intCast(name.len)),
                    .span = .{ .start = from.offset_of(at), .end = from.offset_of(end + 1) },
                    .expression = .{
                        .start = from.offset_of(at + 1),
                        .end = from.offset_of(end),
                    },
                    .name = name,
                    .arguments = &.{.{ .call = words_format }},
                });
                at = end + 1;
                continue;
            }
            try text.append(arena, char);
            try offsets.append(arena, from.offsets[at]);
            at += if (doubled) 2 else 1;
        }
        from.text = text.items;
        from.offsets = offsets.items;
        from.holes = holes.items;
        from.format = .print;
    }

    // -----------------------------------------------------------------
    // The places
    // -----------------------------------------------------------------

    /// The hole each literal is in, and whether it is SQL's: by the
    /// innermost of the holes and the calls that run SQL it is in, as code
    /// in a hole of SQL is code again.
    fn places_read(reader: *Reader) Error!void {
        for (reader.items.items, 0..) |*literal, index| {
            var value: ?Given = null;
            for (reader.given.items) |given| {
                if (!within(literal.span, given.span)) continue;
                if (value == null or within(given.span, value.?.span)) value = given;
            }
            if (value) |given| {
                // A literal begins at its bracket, before what is in it.
                assert(given.parent.literal < index);
                literal.parent = given.parent;
            }
            for (reader.sql.items) |call| {
                if (!within(literal.span, call)) continue;
                if (value == null or within(call, value.?.span)) literal.sql = true;
            }
            var depth: u32 = 0;
            var parent = literal.parent;
            while (parent) |outer| : (depth += 1) {
                if (depth == literals.nesting_max) {
                    return reader.stop(.nesting, literal.span.start);
                }
                parent = reader.items.items[outer.literal].parent;
            }
        }
    }

    fn within(inner: Span, outer: Span) bool {
        return inner.start >= outer.start and inner.end <= outer.end;
    }

    /// Every name beside a `::` or in a `use`.
    fn modules_read(reader: *Reader) Error![]const []const u8 {
        const file = &reader.file;
        var names: std.StringArrayHashMapUnmanaged(void) = .{};
        var used = false;
        for (file.tokens, 0..) |token, index| {
            if (reader.skipped[index]) continue;
            if (file.is(index, "use")) used = true;
            if (file.is(index, ";")) used = false;
            if (token.tag != .name) continue;
            const path = file.is(index + 1, "::") or (index > 0 and file.is(index - 1, "::"));
            if (path or used) try names.put(reader.arena, file.word(index), {});
        }
        return names.keys();
    }
};

/// A name the code of a `page.run` reads its value by.
fn name_bare(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |char| {
        if (!std.ascii.isAlphanumeric(char) and char != '_' and char != '$') return false;
    }
    return true;
}

fn part_of(token: rust.Token, text: rust.Text) literals.Part {
    return .{
        .text = .{ .start = token.start + text.start, .end = token.start + text.end },
        .after = token.end,
    };
}

fn literal_of(
    span: Span,
    text: []const u8,
    offsets: []const u32,
    parts: []const literals.Part,
) Literal {
    assert(text.len == offsets.len);
    assert(parts.len > 0);
    return .{
        .span = span,
        .template = false,
        .text = text,
        .offsets = offsets,
        .end_offset = parts[parts.len - 1].text.end,
        .holes = &.{},
        .tagged = false,
        .line_break = "\n",
        .parts = parts,
        // The Rust compiler refuses an escape it does not know, so none is
        // dropped in silence: the browser is given what is written.
        .backslash_before = null,
        .encoder = encoder,
        .js_code = false,
        .parent = null,
    };
}
