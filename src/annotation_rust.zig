//! A project's Rust actions, as the build reads them.
//!
//! A `.rs` file is read by its tokens: no macro is expanded and no type is
//! resolved, so the build reads only what is written out in the file, and
//! the Rust compiler holds the rest. An action in Rust runs in a program
//! beside the server, as a Zig action placed in a process does
//! (`annotation_placement.zig`): the scan marks it the same way, whatever
//! other languages the project holds.
//!
//! What is read here:
//! - the file's structs and enums (`file_read`), which the glue is written
//!   from (`annotation_rust_glue.zig`);
//! - what its `use`s bring in, by which a row or an action's data may be a
//!   struct of another file (`annotation_rust_project.zig`);
//! - a lifecycle's parameters and what it returns (`header_read`);
//! - the names of a prefetch's reads, the fields of the struct it returns
//!   (`place`);
//! - a handle's statuses, the variants of the enum it returns
//!   (`statuses_chosen`);
//! - whether the server may run a prefetch's reads itself (`plans_set`),
//!   as `annotation_zig_plan.zig` decides it for Zig. It is a prediction:
//!   the adapter checks the rows it is given against what its own prefetch
//!   asks (`packages/rust/sdk/src/dispatch.rs`).

const std = @import("std");
const assert = std.debug.assert;

const diagnostic = @import("build_diagnostic.zig");
const native_sql = @import("annotation_native_sql.zig");
const scanner = @import("annotation_scanner.zig");
const rust_project = @import("annotation_rust_project.zig");
const workers = @import("annotation_rust_workers.zig");

const Annotation = scanner.Annotation;
const ParamSpec = scanner.ParamSpec;
const PrefetchKey = @import("annotation_body_checks.zig").PrefetchKey;
const PrefetchPlan = scanner.PrefetchPlan;
const PrefetchQuery = scanner.PrefetchQuery;
const RouteTrace = scanner.RouteTrace;
const Span = diagnostic.Span;
const Error = error{OutOfMemory};

pub fn rust_file(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".rs");
}

// =====================================================================
// Tokens
// =====================================================================

pub const Token = struct {
    tag: Tag,
    start: u32,
    end: u32,

    pub const Tag = enum { name, lifetime, number, text, character, punctuation };

    /// As the source has it, but for a name: one written `r#name` is the
    /// same name as `name`, and is that here, unless it is a word of the
    /// language, which is a name only with its `r#`. So a name is always
    /// one text, equal to no word of the language, and as Rust takes it.
    pub fn text(token: Token, source: []const u8) []const u8 {
        const written = source[token.start..token.end];
        if (token.tag != .name or !std.mem.startsWith(u8, written, "r#")) return written;
        const plain = name_plain(written);
        return if (keyword(plain)) written else plain;
    }

    pub fn is(token: Token, source: []const u8, word: []const u8) bool {
        return token.tag != .text and std.mem.eql(u8, token.text(source), word);
    }
};

/// A name without the `r#` it may be written with: as the page, a column or
/// a request's JSON has it.
pub fn name_plain(name: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, name, "r#")) name[2..] else name;
}

/// A name as Rust code writes it: `r#type` for `type`.
pub fn name_code(arena: std.mem.Allocator, plain: []const u8) Error![]const u8 {
    if (!keyword(plain)) return plain;
    return std.fmt.allocPrint(arena, "r#{s}", .{plain});
}

/// Rust's own words, which name no module, function or constant, and a
/// field only as `r#word`.
const keywords = [_][]const u8{
    "abstract", "as",    "async",  "await",  "become", "box",     "break",    "const",
    "continue", "crate", "do",     "dyn",    "else",   "enum",    "extern",   "false",
    "final",    "fn",    "for",    "gen",    "if",     "impl",    "in",       "let",
    "loop",     "macro", "match",  "mod",    "move",   "mut",     "override", "priv",
    "pub",      "ref",   "return", "self",   "static", "struct",  "super",    "trait",
    "true",     "try",   "type",   "typeof", "unsafe", "unsized", "use",      "virtual",
    "where",    "while", "yield",
};

pub fn keyword(name: []const u8) bool {
    for (keywords) |word| if (std.mem.eql(u8, word, name)) return true;
    return false;
}

/// The tokens of Rust source, comments left out. `::`, `->` and `=>` are
/// one token each; every other punctuation mark is a token of its own, so
/// that the `>>` that closes two lists of types closes two.
pub fn tokens_read(arena: std.mem.Allocator, source: []const u8) Error![]const Token {
    assert(source.len <= std.math.maxInt(u32));
    var tokens = std.ArrayList(Token).init(arena);
    var at: usize = 0;
    while (at < source.len) {
        const char = source[at];
        const rest = source[at..];
        const end: usize = if (std.ascii.isWhitespace(char)) {
            at += 1;
            continue;
        } else if (std.mem.startsWith(u8, rest, "//")) {
            at = std.mem.indexOfScalarPos(u8, source, at, '\n') orelse source.len;
            continue;
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            at = comment_end(source, at);
            continue;
        } else if (text_end(source, at)) |end| {
            try tokens.append(.{ .tag = .text, .start = @intCast(at), .end = @intCast(end) });
            at = end;
            continue;
        } else if (name_start(char)) name: {
            const raw = rest.len > 2 and std.mem.startsWith(u8, rest, "r#") and
                name_start(rest[2]);
            var end = at + @as(usize, if (raw) 3 else 1);
            while (end < source.len and name_char(source[end])) end += 1;
            try tokens.append(.{ .tag = .name, .start = @intCast(at), .end = @intCast(end) });
            break :name end;
        } else if (std.ascii.isDigit(char)) number: {
            var end = at + 1;
            while (end < source.len and name_char(source[end])) end += 1;
            try tokens.append(.{ .tag = .number, .start = @intCast(at), .end = @intCast(end) });
            break :number end;
        } else if (char == '\'') quote: {
            const end = quote_end(source, at);
            const tag: Token.Tag = if (source[end - 1] == '\'' and end - at > 1)
                .character
            else
                .lifetime;
            try tokens.append(.{ .tag = tag, .start = @intCast(at), .end = @intCast(end) });
            break :quote end;
        } else mark: {
            const two = std.mem.startsWith(u8, rest, "::") or
                std.mem.startsWith(u8, rest, "->") or std.mem.startsWith(u8, rest, "=>");
            const end = at + @as(usize, if (two) 2 else 1);
            try tokens.append(.{
                .tag = .punctuation,
                .start = @intCast(at),
                .end = @intCast(end),
            });
            break :mark end;
        };
        assert(end > at);
        at = end;
    }
    return tokens.items;
}

fn name_start(char: u8) bool {
    return std.ascii.isAlphabetic(char) or char == '_' or char >= 0x80;
}

fn name_char(char: u8) bool {
    return name_start(char) or std.ascii.isDigit(char);
}

/// After a block comment, which may hold others.
fn comment_end(source: []const u8, start: usize) usize {
    assert(std.mem.startsWith(u8, source[start..], "/*"));
    var depth: u32 = 0;
    var at = start;
    while (at < source.len) {
        if (std.mem.startsWith(u8, source[at..], "/*")) {
            depth += 1;
            at += 2;
        } else if (std.mem.startsWith(u8, source[at..], "*/")) {
            depth -= 1;
            at += 2;
            if (depth == 0) return at;
        } else at += 1;
    }
    return source.len;
}

/// After the text literal that begins at `start`, with its prefix (`b`,
/// `c`, `r`, `br`, `cr`) and a raw one's `#`s; null when none begins there.
fn text_end(source: []const u8, start: usize) ?usize {
    var at = start;
    if (at < source.len and (source[at] == 'b' or source[at] == 'c')) at += 1;
    const raw = at < source.len and source[at] == 'r';
    if (raw) at += 1;
    var hashes: usize = 0;
    if (raw) while (at < source.len and source[at] == '#') : (at += 1) {
        hashes += 1;
    };
    if (at >= source.len or source[at] != '"') return null;
    at += 1;
    while (at < source.len) : (at += 1) {
        if (source[at] == '\\' and !raw) {
            at += 1;
            continue;
        }
        if (source[at] != '"') continue;
        const closed = at + 1 + hashes <= source.len and
            std.mem.allEqual(u8, source[at + 1 .. at + 1 + hashes], '#');
        if (closed) return at + 1 + hashes;
    }
    return source.len;
}

/// After a character literal (`'a'`, `'\n'`) or a lifetime (`'a`).
fn quote_end(source: []const u8, start: usize) usize {
    assert(source[start] == '\'');
    var at = start + 1;
    if (at >= source.len) return at;
    if (source[at] == '\\') {
        while (at < source.len and source[at] != '\'' and source[at] != '\n') at += 1;
        return @min(at + 1, source.len);
    }
    const length = std.unicode.utf8ByteSequenceLength(source[at]) catch 1;
    if (at + length < source.len and source[at + length] == '\'') return at + length + 1;
    while (at < source.len and name_char(source[at])) at += 1;
    return at;
}

/// What a text literal says: a plain one with the escapes SQL is written
/// with, or a raw one. Null for any other: a byte or C string, or an escape
/// by number.
pub fn text_value(arena: std.mem.Allocator, literal: []const u8) Error!?[]const u8 {
    return switch (try text_read(arena, literal)) {
        .text => |text| if (text.numbered) null else text.value,
        .other, .escape_refused => null,
    };
}

pub const Text = struct {
    value: []const u8,
    /// For each byte of `value`, where what it is written as begins in the
    /// literal.
    offsets: []const u32,
    /// Where the value is written, between the quotes.
    start: u32,
    end: u32,
    /// It has an escape by number, `\x41` or `\u{41}`.
    numbered: bool,
};

pub const TextRead = union(enum) {
    text: Text,
    /// A byte or C string, or one that nothing closes.
    other,
    /// At this byte of the literal.
    escape_refused: u32,
};

/// A text literal's value, and where each byte of it is written.
pub fn text_read(arena: std.mem.Allocator, literal: []const u8) Error!TextRead {
    assert(literal.len <= std.math.maxInt(u32));
    const raw = literal.len > 0 and literal[0] == 'r';
    if (!raw and (literal.len == 0 or literal[0] != '"')) return .other;
    const open = std.mem.indexOfScalar(u8, literal, '"') orelse return .other;
    const hashes = if (raw) open - 1 else 0;
    if (literal.len < 2 * hashes + @as(usize, if (raw) 3 else 2)) return .other;
    const start = open + 1;
    const end = literal.len - 1 - hashes;
    if (end < start or literal[end] != '"') return .other;

    var value = std.ArrayList(u8).init(arena);
    var offsets = std.ArrayList(u32).init(arena);
    var numbered = false;
    var at = start;
    while (at < end) {
        const from = at;
        // A line end as Windows writes it is `\n` to the Rust compiler, in a
        // raw text too.
        if (std.mem.startsWith(u8, literal[at..end], "\r\n")) {
            try value.append('\n');
            at += 2;
        } else if (raw or literal[at] != '\\') {
            try value.append(literal[at]);
            at += 1;
        } else {
            at = try escape_read(literal[0..end], from, &value) orelse
                return .{ .escape_refused = @intCast(from) };
            numbered = numbered or literal[from + 1] == 'x' or literal[from + 1] == 'u';
        }
        assert(at > from);
        try offsets.appendNTimes(@intCast(from), value.items.len - offsets.items.len);
    }
    assert(at == end);
    return .{ .text = .{
        .value = value.items,
        .offsets = offsets.items,
        .start = @intCast(start),
        .end = @intCast(end),
        .numbered = numbered,
    } };
}

/// The escape at `start`, its value added to `value`: after it. Null: the
/// language has no such escape.
fn escape_read(text: []const u8, start: usize, value: *std.ArrayList(u8)) Error!?usize {
    assert(text[start] == '\\');
    var at = start + 1;
    if (at == text.len) return null;
    switch (text[at]) {
        'n' => try value.append('\n'),
        't' => try value.append('\t'),
        'r' => try value.append('\r'),
        '0' => try value.append(0),
        '\\', '"', '\'' => try value.append(text[at]),
        // The line goes on: the break and the next line's indent are not in
        // the text.
        '\r', '\n' => {
            if (text[at] == '\r' and (at + 1 == text.len or text[at + 1] != '\n')) return null;
            while (at < text.len and std.mem.indexOfScalar(u8, " \t\r\n", text[at]) != null) {
                at += 1;
            }
            return at;
        },
        'x' => {
            if (at + 3 > text.len) return null;
            const byte = std.fmt.parseInt(u8, text[at + 1 ..][0..2], 16) catch return null;
            if (byte > 0x7f) return null;
            try value.append(byte);
            at += 2;
        },
        'u' => {
            const close = std.mem.indexOfScalarPos(u8, text, at, '}') orelse return null;
            if (close < at + 3 or text[at + 1] != '{') return null;
            const point = std.fmt.parseInt(u21, text[at + 2 .. close], 16) catch return null;
            var encoded: [4]u8 = undefined;
            const size = std.unicode.utf8Encode(point, &encoded) catch return null;
            try value.appendSlice(encoded[0..size]);
            at = close;
        },
        else => return null,
    }
    return at + 1;
}

// =====================================================================
// A file's declarations
// =====================================================================

pub const Field = struct {
    /// As Rust code names it: `r#type` for one called `type`.
    name: []const u8,
    /// Its type, as the tokens between.
    type: Range,

    /// Its name as a column's, a key's or a JSON member's: `type`.
    pub fn key(field: Field) []const u8 {
        return name_plain(field.name);
    }
};

/// Tokens, from `start` to before `end`.
pub const Range = struct {
    start: u32,
    end: u32,

    pub fn len(range: Range) u32 {
        return range.end - range.start;
    }
};

pub const Struct = struct {
    name: []const u8,
    /// Null: not `struct Name { field: Type, ... }` (a tuple, a unit, or
    /// one with parameters), whose fields the build does not read.
    fields: ?[]const Field,
    /// `pub`, to the whole program or a part of it.
    public: bool,
};

pub const Enum = struct {
    name: []const u8,
    /// Null: a variant holds a value, which is no status.
    variants: ?[]const []const u8,
};

pub const File = struct {
    source: []const u8,
    tokens: []const Token,
    structs: []const Struct,
    enums: []const Enum,
    /// What the file's `use`s bring in, those inside a block left out.
    uses: []const rust_project.Use,

    pub fn struct_find(file: *const File, name: []const u8) ?*const Struct {
        for (file.structs) |*found| if (std.mem.eql(u8, found.name, name)) return found;
        return null;
    }

    pub fn enum_find(file: *const File, name: []const u8) ?*const Enum {
        for (file.enums) |*found| if (std.mem.eql(u8, found.name, name)) return found;
        return null;
    }

    pub fn word(file: *const File, index: usize) []const u8 {
        return file.tokens[index].text(file.source);
    }

    pub fn is(file: *const File, index: usize, expected: []const u8) bool {
        return index < file.tokens.len and file.tokens[index].is(file.source, expected);
    }

    /// The text of the tokens of `range`, as the file has it.
    pub fn text(file: *const File, range: Range) []const u8 {
        if (range.len() == 0) return "";
        return file.source[file.tokens[range.start].start..file.tokens[range.end - 1].end];
    }

    /// The line a token is on, the first being 1.
    pub fn line_of(file: *const File, index: usize) u32 {
        const before = file.source[0..file.tokens[index].start];
        return @intCast(std.mem.count(u8, before, "\n") + 1);
    }

    /// Where the tokens of `range` are in the source.
    pub fn span_of(file: *const File, range: Range) Span {
        assert(range.start < range.end);
        return .{
            .start = file.tokens[range.start].start,
            .end = file.tokens[range.end - 1].end,
        };
    }

    /// The tokens that lie in a span of the source.
    pub fn range_of(file: *const File, span: Span) Range {
        var start: u32 = 0;
        while (start < file.tokens.len and file.tokens[start].start < span.start) start += 1;
        var end = start;
        while (end < file.tokens.len and file.tokens[end].end <= span.end) end += 1;
        return .{ .start = start, .end = end };
    }

    /// The index after the bracket that closes the one at `open`; the end
    /// of `within` when none does. `<` and `>` count only when `open` is
    /// one: they are brackets in a type, and comparisons in code.
    pub fn close_of(file: *const File, open: u32, within: Range) u32 {
        const angle = file.is(open, "<");
        assert(angle or file.is(open, "(") or file.is(open, "[") or file.is(open, "{"));
        var depth: u32 = 0;
        var at = open;
        while (at < within.end) : (at += 1) {
            if (file.tokens[at].tag != .punctuation) continue;
            const mark = file.word(at);
            if (mark.len != 1) continue;
            switch (mark[0]) {
                '(', '[', '{' => depth += 1,
                ')', ']', '}' => depth -|= 1,
                '<' => if (angle) {
                    depth += 1;
                },
                '>' => if (angle) {
                    depth -|= 1;
                },
                else => continue,
            }
            if (depth == 0) return at + 1;
        }
        return within.end;
    }

    /// `range` cut at each `,` that is in no bracket of it, a last empty
    /// part left out. Of types when `angle`: `<` and `>` are brackets.
    pub fn parts(
        file: *const File,
        arena: std.mem.Allocator,
        range: Range,
        angle: bool,
    ) Error![]const Range {
        var list = std.ArrayList(Range).init(arena);
        var start = range.start;
        var at = range.start;
        while (at < range.end) {
            const opens = file.is(at, "(") or file.is(at, "[") or file.is(at, "{") or
                (angle and file.is(at, "<"));
            if (opens) {
                at = file.close_of(at, range);
                continue;
            }
            if (file.is(at, ",")) {
                try list.append(.{ .start = start, .end = at });
                start = at + 1;
            }
            at += 1;
        }
        if (start < range.end) try list.append(.{ .start = start, .end = range.end });
        return list.items;
    }

    /// What `Outer<...>` holds, when `range` is that and no more.
    pub fn inner_of(file: *const File, range: Range, outer: []const u8) ?Range {
        if (range.len() < 4) return null;
        if (!file.is(range.start, outer) or !file.is(range.start + 1, "<")) return null;
        if (file.close_of(range.start + 1, range) != range.end) return null;
        if (!file.is(range.end - 1, ">")) return null;
        return .{ .start = range.start + 2, .end = range.end - 1 };
    }

    /// A type that is one name: the name.
    pub fn named(file: *const File, range: Range) ?[]const u8 {
        if (range.len() != 1 or file.tokens[range.start].tag != .name) return null;
        return file.word(range.start);
    }
};

/// The structs and enums a file declares at its top, outside every block,
/// and what its `use`s there bring in.
pub fn file_read(arena: std.mem.Allocator, source: []const u8) Error!File {
    var file: File = .{
        .source = source,
        .tokens = try tokens_read(arena, source),
        .structs = &.{},
        .enums = &.{},
        .uses = &.{},
    };
    const whole: Range = .{ .start = 0, .end = @intCast(file.tokens.len) };
    var structs = std.ArrayList(Struct).init(arena);
    var enums = std.ArrayList(Enum).init(arena);
    var uses = std.ArrayList(rust_project.Use).init(arena);
    var at: u32 = 0;
    while (at < whole.end) {
        const declares = file.is(at, "struct") or file.is(at, "enum");
        if (declares and at + 2 < whole.end and file.tokens[at + 1].tag == .name) {
            const name = file.word(at + 1);
            const braced = file.is(at + 2, "{");
            const close = if (braced) file.close_of(at + 2, whole) else at + 2;
            const inner: Range = .{ .start = at + 3, .end = if (braced) close - 1 else at + 3 };
            if (file.is(at, "struct")) {
                try structs.append(.{
                    .name = name,
                    .fields = if (braced) try fields_read(arena, &file, inner) else null,
                    .public = at > 0 and (file.is(at - 1, "pub") or file.is(at - 1, ")")),
                });
            } else {
                try enums.append(.{
                    .name = name,
                    .variants = if (braced) try variants_read(arena, &file, inner) else null,
                });
            }
            at = @max(close, at + 2);
            continue;
        }
        // `use<'a>` is part of a function's type.
        if (file.is(at, "use") and !file.is(at + 1, "<")) {
            const start = at + 1;
            at = start;
            while (at < whole.end and !file.is(at, ";")) at += 1;
            try rust_project.use_read(arena, &file, .{ .start = start, .end = at }, &uses);
            continue;
        }
        // A block's own declarations are not the file's.
        at = if (file.is(at, "{")) file.close_of(at, whole) else at + 1;
    }
    file.structs = structs.items;
    file.enums = enums.items;
    file.uses = uses.items;
    return file;
}

/// After the attributes (`#[...]`) and the visibility (`pub`, `pub(...)`)
/// that begin `range`.
fn qualifiers_skip(file: *const File, range: Range) u32 {
    var at = range.start;
    while (at < range.end) {
        if (file.is(at, "#") and file.is(at + 1, "[")) {
            at = file.close_of(at + 1, range);
        } else if (file.is(at, "pub")) {
            at = if (file.is(at + 1, "(")) file.close_of(at + 1, range) else at + 1;
        } else break;
    }
    return at;
}

fn fields_read(arena: std.mem.Allocator, file: *const File, inner: Range) Error!?[]const Field {
    var fields = std.ArrayList(Field).init(arena);
    for (try file.parts(arena, inner, true)) |part| {
        const at = qualifiers_skip(file, part);
        if (at + 2 >= part.end) return null;
        if (file.tokens[at].tag != .name or !file.is(at + 1, ":")) return null;
        const field_type: Range = .{ .start = at + 2, .end = part.end };
        try fields.append(.{ .name = file.word(at), .type = field_type });
    }
    return fields.items;
}

fn variants_read(
    arena: std.mem.Allocator,
    file: *const File,
    inner: Range,
) Error!?[]const []const u8 {
    var variants = std.ArrayList([]const u8).init(arena);
    for (try file.parts(arena, inner, false)) |part| {
        const at = qualifiers_skip(file, part);
        if (at + 1 != part.end or file.tokens[at].tag != .name) return null;
        try variants.append(file.word(at));
    }
    return variants.items;
}

// =====================================================================
// A lifecycle's declaration
// =====================================================================

pub const Parameter = struct {
    /// The name it is given in the body; `_` when it has none.
    name: []const u8,
    type: Range,
};

pub const Header = struct {
    parameters: []const Parameter,
    /// What follows `->`; empty when the function returns nothing.
    returned: Range,
};

/// `pub fn name(pattern: Type, ...) -> Type`, as `header` spans it.
pub fn header_read(arena: std.mem.Allocator, file: *const File, header: Span) Error!?Header {
    const range = file.range_of(header);
    var open = range.start;
    while (open < range.end and !file.is(open, "(")) open += 1;
    if (open == range.end) return null;
    const close = file.close_of(open, range);
    var parameters = std.ArrayList(Parameter).init(arena);
    for (try file.parts(arena, .{ .start = open + 1, .end = close - 1 }, true)) |part| {
        var colon = part.start;
        while (colon < part.end and !file.is(colon, ":")) colon += 1;
        if (colon == part.start or colon + 1 >= part.end) return null;
        const name = file.tokens[colon - 1];
        try parameters.append(.{
            .name = if (name.tag == .name) name.text(file.source) else "_",
            .type = .{ .start = colon + 1, .end = part.end },
        });
    }
    const arrow = close < range.end and file.is(close, "->");
    var end = range.end;
    // The header may reach the body's brace.
    if (end > close and file.is(end - 1, "{")) end -= 1;
    return .{
        .parameters = parameters.items,
        .returned = .{ .start = if (arrow) close + 1 else end, .end = end },
    };
}

/// The types between the first `<` of a type and its `>`.
pub fn type_arguments(
    arena: std.mem.Allocator,
    file: *const File,
    range: Range,
) Error![]const Range {
    var open = range.start;
    while (open < range.end and !file.is(open, "<")) open += 1;
    if (open == range.end) return &.{};
    const close = file.close_of(open, range);
    return file.parts(arena, .{ .start = open + 1, .end = close - 1 }, true);
}

/// The last name in a type that `found` knows: `Status` of
/// `Outcome<Status>`.
fn name_last(
    file: *const File,
    range: Range,
    context: anytype,
    comptime found: fn (@TypeOf(context), []const u8) bool,
) ?[]const u8 {
    var at = range.end;
    while (at > range.start) {
        at -= 1;
        if (file.tokens[at].tag != .name) continue;
        if (found(context, file.word(at))) return file.word(at);
    }
    return null;
}

fn enum_known(file: *const File, name: []const u8) bool {
    return file.enum_find(name) != null;
}

/// The enum a handle's statuses are of: the last name of what it returns
/// that is an enum of its file.
pub fn status_enum(file: *const File, header: Header) ?*const Enum {
    const name = name_last(file, header.returned, file, enum_known) orelse return null;
    return file.enum_find(name);
}

/// `NotFound` as the status it is to the server: `not_found`.
pub fn status_name(arena: std.mem.Allocator, written: []const u8) Error![]const u8 {
    const variant = name_plain(written);
    var name = std.ArrayList(u8).init(arena);
    for (variant, 0..) |char, at| {
        if (!std.ascii.isUpper(char)) {
            try name.append(char);
            continue;
        }
        const after_lower = at > 0 and !std.ascii.isUpper(variant[at - 1]) and
            variant[at - 1] != '_';
        const before_lower = at > 0 and at + 1 < variant.len and
            std.ascii.isLower(variant[at + 1]) and std.ascii.isUpper(variant[at - 1]);
        if (after_lower or before_lower) try name.append('_');
        try name.append(std.ascii.toLower(char));
    }
    return name.items;
}

fn function_of(ann: *const Annotation) ?@FieldType(@TypeOf(ann.binding), "function") {
    return switch (ann.binding) {
        .function => |function| function,
        .none, .skipped, .refused => null,
    };
}

// =====================================================================
// Placing
// =====================================================================

/// Mark every annotation of a Rust file as one that runs beside the
/// server, hold each file to the rules of workers
/// (`annotation_rust_workers.zig`), and give each prefetch the names of
/// its reads: the fields of the struct it returns, each an `Option` of a
/// row or a `Vec` of rows, in the order the body's struct literal writes
/// them (`keys_ordered`).
pub fn place(
    arena: std.mem.Allocator,
    diagnostics: *diagnostic.List,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) Error!void {
    beside_check(diagnostics, annotations);
    for (annotations) |*ann| {
        if (!rust_file(ann.file)) continue;
        assert(!ann.zig_in_process);
        ann.zig_in_process = true;
        if (ann.phase == .worker) {
            try workers.reads_check(arena, diagnostics, ann, files[ann.file_index].code);
        }
        if (ann.phase != .prefetch) continue;
        assert(ann.prefetch_keys.len == 0);
        const function = function_of(ann) orelse continue;
        const file = try file_read(arena, files[ann.file_index].code);
        const unread = scanner.annotation_diagnostic(.prefetch_struct_unread, ann.*, "");
        const header = try header_read(arena, &file, function.header) orelse {
            diagnostics.add(unread);
            continue;
        };
        const fields = fields: {
            const name = file.named(header.returned) orelse break :fields null;
            const returned = file.struct_find(name) orelse break :fields null;
            break :fields returned.fields;
        } orelse {
            diagnostics.add(unread);
            continue;
        };
        const keys = try arena.alloc(PrefetchKey, fields.len);
        for (fields, keys) |field, *key| {
            const one = try row_named(arena, &file, file.inner_of(field.type, "Option"));
            const many = try row_named(arena, &file, file.inner_of(field.type, "Vec"));
            if (!one and !many) {
                const span = file.span_of(field.type);
                diagnostics.add(diagnostic.make(.prefetch_field_unread, ann.file_index, span, .{
                    .annotation = ann.span,
                    .name = field.key(),
                }));
                break;
            }
            key.* = .{ .key = field.key(), .mode = if (one) .query else .query_all };
        } else ann.prefetch_keys = try keys_ordered(arena, &file, ann, keys) orelse keys;
    }
    // Helpers too: a worker is started in no file but its handle's.
    for (files, 0..) |file, index| {
        if (!rust_file(file.path)) continue;
        try workers.uses_check(arena, diagnostics, @intCast(index), file, annotations);
    }
}

/// `keys`, which are in the struct's order, in the order its literal
/// writes the fields: Rust runs the reads in that one, and it is free. Null
/// when the body ends with no literal of just these fields, which is
/// refused where the reads are read (`prefetch_reads`), or by the Rust
/// compiler.
fn keys_ordered(
    arena: std.mem.Allocator,
    file: *const File,
    prefetch: *const Annotation,
    keys: []const PrefetchKey,
) Error!?[]const PrefetchKey {
    const function = prefetch.binding.function;
    const header = try header_read(arena, file, function.header) orelse return null;
    const fields = try literal_fields(arena, file, prefetch, header) orelse return null;
    if (fields.len != keys.len) return null;
    const ordered = try arena.alloc(PrefetchKey, keys.len);
    for (fields, ordered, 0..) |field, *ordered_key, index| {
        const name = field_name(file, field) orelse return null;
        ordered_key.* = for (keys) |key| {
            if (std.mem.eql(u8, key.key, name)) break key;
        } else return null;
        for (ordered[0..index]) |before| if (std.mem.eql(u8, before.key, name)) return null;
    }
    return ordered;
}

/// The key a field of a struct literal is given a value for, `name: value`.
fn field_name(file: *const File, field: Range) ?[]const u8 {
    if (field.len() < 3 or !file.is(field.start + 1, ":")) return null;
    if (file.tokens[field.start].tag != .name) return null;
    return name_plain(file.word(field.start));
}

/// Whether a field's `Option` or `Vec` holds what may name a row. A path
/// to a struct of the project's own is refused as what it is, where rows
/// are read (`annotation_rust_reads.zig`).
fn row_named(arena: std.mem.Allocator, file: *const File, inner: ?Range) Error!bool {
    const range = inner orelse return false;
    if (file.named(range) != null) return true;
    return rust_project.path_in_place(arena, file, range);
}

/// One program beside the server is started, not two: a project with Rust
/// has nothing in another language. Said once, at the first of each.
fn beside_check(diagnostics: *diagnostic.List, annotations: []const Annotation) void {
    var rust_first: ?Annotation = null;
    var other_first: ?Annotation = null;
    for (annotations) |ann| {
        const first = if (rust_file(ann.file)) &rust_first else &other_first;
        if (first.* == null) first.* = ann;
    }
    const ann = rust_first orelse return;
    const other = other_first orelse return;
    assert(ann.file_index != other.file_index);
    diagnostics.add(diagnostic.make(.rust_beside_language, ann.file_index, ann.span, .{
        .annotation = ann.span,
        .related = scanner.annotation_place(other),
    }));
}

/// The statuses of a Rust handle: the variants of the enum it returns,
/// those its body names first, in the order it names them, then the
/// others, and `ok`. Nothing is changed when the enum cannot be read: the
/// build then refuses it in words (`annotation_rust_reads.zig`).
pub fn statuses_chosen(
    arena: std.mem.Allocator,
    source: []const u8,
    handle: *const Annotation,
    statuses: *scanner.StatusSet,
) Error!void {
    assert(rust_file(handle.file));
    statuses.* = .{};
    defer statuses.add("ok");

    const function = function_of(handle) orelse return;
    const file = try file_read(arena, source);
    const header = try header_read(arena, &file, function.header) orelse return;
    const status = status_enum(&file, header) orelse return;
    const variants = status.variants orelse return;
    const body = file.range_of(function.body);
    var at = body.start;
    while (at + 2 < body.end) : (at += 1) {
        if (!file.is(at, status.name) or !file.is(at + 1, "::")) continue;
        for (variants) |variant| {
            if (file.is(at + 2, variant)) statuses.add(try status_name(arena, variant));
        }
    }
    for (variants) |variant| statuses.add(try status_name(arena, variant));
}

// =====================================================================
// One trip or two
// =====================================================================

/// Decide for every prefetch in Rust. One the build refused for its shape
/// is left as it is.
pub fn plans_set(
    arena: std.mem.Allocator,
    annotations: []Annotation,
    files: []const scanner.CodeRecord,
) Error!void {
    for (annotations) |*prefetch| {
        if (prefetch.phase != .prefetch or !rust_file(prefetch.file)) continue;
        if (prefetch.binding != .function) continue;
        assert(prefetch.zig_in_process);
        assert(prefetch.two_trips == null);
        const file = try file_read(arena, files[prefetch.file_index].code);
        switch (try prefetch_plan(arena, prefetch, &file)) {
            .two_trips => |why| prefetch.two_trips = why,
            .one_trip => |queries| {
                const trace = try route_trace_for(arena, annotations, files, prefetch.operation);
                if (scanner.server_queries(arena, queries, &trace)) |for_server| {
                    prefetch.prefetch_queries = queries;
                    prefetch.prefetch_server_queries = for_server;
                } else {
                    prefetch.two_trips = .route;
                }
            },
        }
    }
}

/// The tokens of a function's body, between its braces: the span is from
/// past its `{` through its `}` (`annotation_binding.zig`, `Function`).
pub fn body_range(file: *const File, body: Span) Range {
    var range = file.range_of(body);
    if (range.len() > 0 and file.is(range.end - 1, "}")) range.end -= 1;
    return range;
}

/// One read of a prefetch, as its struct's field is given it.
pub const Read = struct {
    mode: @FieldType(PrefetchQuery, "mode"),
    /// Null: the SQL is not one text written out in the call.
    sql: ?[]const u8,
    /// Null: the parameters are not a `params![...]` written in the call.
    parameters: ?[]const Range,
    /// The token that names the call, `query` or `query_all`.
    call: u32,
    /// The call's two arguments, as they are written.
    arguments: [2]Range,
};

/// The reads of a prefetch, one for each of its keys, in their order, which
/// is the order Rust runs them in (`keys_ordered`). The SDK holds a
/// prefetch to this shape, and so does the build: the body ends with the
/// struct, written out, each of its fields one `db.query(..)` or
/// `db.query_all(..)`, and nothing before it reads or returns. Null for
/// any other body.
pub fn prefetch_reads(
    arena: std.mem.Allocator,
    file: *const File,
    prefetch: *const Annotation,
) Error!?[]const Read {
    const function = prefetch.binding.function;
    const header = try header_read(arena, file, function.header) orelse return null;
    if (header.parameters.len != 2) return null;
    const db = header.parameters[1].name;
    const keys = prefetch.prefetch_keys;
    const fields = try literal_fields(arena, file, prefetch, header) orelse return null;
    if (fields.len != keys.len) return null;

    const reads = try arena.alloc(Read, keys.len);
    for (fields, keys, reads) |field, key, *read| {
        const name = field_name(file, field) orelse return null;
        if (!std.mem.eql(u8, name, key.key)) return null;
        const value: Range = .{ .start = field.start + 2, .end = field.end };
        read.* = try read_of(arena, file, value, db) orelse return null;
        if ((read.mode == .query) != (key.mode == .query)) return null;
    }
    return reads;
}

/// The fields of the struct literal that a prefetch's body ends with, as
/// they are written; null for a body that ends with none, or that reads or
/// returns before it.
fn literal_fields(
    arena: std.mem.Allocator,
    file: *const File,
    prefetch: *const Annotation,
    header: Header,
) Error!?[]const Range {
    if (header.parameters.len != 2) return null;
    const db = header.parameters[1].name;
    const body = body_range(file, prefetch.binding.function.body);
    const returned = file.named(header.returned) orelse return null;
    // The struct is what the body ends with. What stands before it may
    // fail the request, and neither reads nor returns.
    var tail = body.start;
    var at = body.start;
    while (at < body.end) {
        const literal = at == tail and file.is(at, returned) and file.is(at + 1, "{") and
            file.close_of(at + 1, body) == body.end;
        if (literal) break;
        if (file.is(at, "{")) {
            at = file.close_of(at, body);
            tail = at;
        } else {
            if (file.is(at, ";")) tail = at + 1;
            at += 1;
        }
    } else return null;
    // In a block too: a branch that returns leaves the reads out.
    for (body.start..at) |before| {
        if (file.is(before, db) or file.is(before, "return")) return null;
    }
    const inner: Range = .{ .start = at + 2, .end = body.end - 1 };
    return try file.parts(arena, inner, false);
}

/// `db.query("SELECT ...", params![...])`, and nothing round it.
fn read_of(
    arena: std.mem.Allocator,
    file: *const File,
    value: Range,
    db: []const u8,
) Error!?Read {
    const at = value.start;
    if (value.len() < 6 or !file.is(at, db) or !file.is(at + 1, ".")) return null;
    const mode: @FieldType(PrefetchQuery, "mode") = if (file.is(at + 2, "query"))
        .query
    else if (file.is(at + 2, "query_all"))
        .query_all
    else
        return null;
    if (!file.is(at + 3, "(") or file.close_of(at + 3, value) != value.end) return null;
    const arguments = try file.parts(arena, .{ .start = at + 4, .end = value.end - 1 }, false);
    if (arguments.len != 2) return null;

    const sql_token = file.tokens[arguments[0].start];
    const sql = if (arguments[0].len() == 1 and sql_token.tag == .text)
        try text_value(arena, sql_token.text(file.source))
    else
        null;
    const given = arguments[1];
    const listed = given.len() >= 4 and file.is(given.start, "params") and
        file.is(given.start + 1, "!") and file.is(given.start + 2, "[") and
        file.close_of(given.start + 2, given) == given.end;
    return .{
        .mode = mode,
        .sql = sql,
        .parameters = if (listed)
            try file.parts(arena, .{ .start = given.start + 3, .end = given.end - 1 }, false)
        else
            null,
        .call = at + 2,
        .arguments = .{ arguments[0], given },
    };
}

/// Every call `ann`'s function makes on its database whose SQL is one text
/// written out, in the file `source`.
pub fn calls_read(
    arena: std.mem.Allocator,
    ann: *const Annotation,
    source: []const u8,
) Error![]const native_sql.Call {
    const file = try file_read(arena, source);
    const function = ann.binding.function;
    const header = try header_read(arena, &file, function.header) orelse return &.{};
    if (header.parameters.len < 2) return &.{};
    const db = header.parameters[1].name;
    const body = body_range(&file, function.body);
    var found = std.ArrayList(native_sql.Call).init(arena);
    for (body.start..body.end) |index| {
        const at: u32 = @intCast(index);
        if (at + 4 >= body.end or !file.is(at, db) or !file.is(at + 1, ".")) continue;
        const list = file.is(at + 2, "query_all");
        if (!list and !file.is(at + 2, "query") and !file.is(at + 2, "execute")) continue;
        if (!file.is(at + 3, "(")) continue;
        const inner: Range = .{ .start = at + 4, .end = file.close_of(at + 3, body) - 1 };
        const arguments = try file.parts(arena, inner, false);
        if (arguments.len == 0 or arguments[0].len() != 1) continue;
        const token = file.tokens[arguments[0].start];
        if (token.tag != .text) continue;
        const sql = try text_value(arena, token.text(file.source)) orelse continue;
        try found.append(.{
            .sql = sql,
            .argument = .{ .start = token.start, .end = token.end },
            .plain = true,
            .list = list,
            .values = null,
        });
    }
    return found.items;
}

/// One trip needs each read's SQL written out and its parameters ones the
/// server has. Any other prefetch takes two trips, which is always right.
fn prefetch_plan(
    arena: std.mem.Allocator,
    prefetch: *const Annotation,
    file: *const File,
) Error!PrefetchPlan {
    const header = try header_read(arena, file, prefetch.binding.function.header) orelse
        return .{ .two_trips = .returned_object };
    const reads = try prefetch_reads(arena, file, prefetch) orelse
        return .{ .two_trips = .returned_object };
    if (reads.len > scanner.max_prefetch_queries) return .{ .two_trips = .queries_many };
    const ctx = header.parameters[0].name;

    const queries = try arena.alloc(PrefetchQuery, reads.len);
    for (prefetch.prefetch_keys, reads, queries) |key, read, *query| {
        const sql = read.sql orelse return .{ .two_trips = .sql_built };
        const values = read.parameters orelse return .{ .two_trips = .parameter };
        const params = try arena.alloc(ParamSpec, values.len);
        for (values, params) |parameter, *param| {
            param.* = param_read(file, parameter, ctx) orelse return .{ .two_trips = .parameter };
        }
        query.* = .{ .sql = sql, .mode = read.mode, .params = params, .key = key.key };
    }
    return .{ .one_trip = queries };
}

/// A parameter the server has: `ctx.id`, `ctx.now`, `ctx.visitor`,
/// `ctx.user`, `ctx.data.<field>` or a whole number, as it is.
fn param_read(file: *const File, range: Range, ctx: []const u8) ?ParamSpec {
    const at = range.start;
    if (range.len() == 1 and file.tokens[at].tag == .number) {
        const value = std.fmt.parseInt(i64, file.word(at), 10) catch return null;
        return .{ .source = .literal_int, .field = "", .int_val = value };
    }
    if (range.len() < 3 or !file.is(at, ctx) or !file.is(at + 1, ".")) return null;
    if (range.len() == 3) {
        inline for (.{ "id", "now", "visitor", "user" }) |name| {
            if (file.is(at + 2, name)) return .{
                .source = @field(@FieldType(ParamSpec, "source"), name),
                .field = "",
                .int_val = 0,
            };
        }
        return null;
    }
    if (range.len() != 5 or !file.is(at + 2, "data") or !file.is(at + 3, ".")) return null;
    if (file.tokens[at + 4].tag != .name) return null;
    return .{ .source = .body_field, .field = name_plain(file.word(at + 4)), .int_val = 0 };
}

fn route_trace_for(
    arena: std.mem.Allocator,
    annotations: []const Annotation,
    files: []const scanner.CodeRecord,
    operation: []const u8,
) Error!RouteTrace {
    const route = for (annotations) |*ann| {
        if (ann.phase == .translate and std.mem.eql(u8, ann.operation, operation)) break ann;
    } else return RouteTrace.unknown;
    if (route.binding != .function or !rust_file(route.file)) return RouteTrace.unknown;
    const file = try file_read(arena, files[route.file_index].code);
    return route_trace(arena, route, &file);
}

/// Where a Rust route takes its id from. Followed: no id given at all, or
/// one `.id(req.param("name")?)` whose name is in the address's pattern.
/// Where a field of the data comes from is not followed: a read by one
/// takes two trips.
fn route_trace(
    arena: std.mem.Allocator,
    route: *const Annotation,
    file: *const File,
) Error!RouteTrace {
    const match = route.route_match orelse return RouteTrace.unknown;
    const function = route.binding.function;
    const header = try header_read(arena, file, function.header) orelse return RouteTrace.unknown;
    if (header.parameters.len != 1) return RouteTrace.unknown;
    const request = header.parameters[0].name;
    const body = file.range_of(function.body);

    var given: ?u32 = null;
    var built: u32 = 0;
    for (body.start..body.end) |index| {
        const at: u32 = @intCast(index);
        if (file.is(at, "Routed")) built += 1;
        if (!file.is(at, ".") or !file.is(at + 1, "id") or !file.is(at + 2, "(")) continue;
        if (given != null) return RouteTrace.unknown;
        given = at + 2;
    }
    const open = given orelse {
        // Built elsewhere, by a function the build does not follow.
        const wrapped = for (header.returned.start..header.returned.end) |at| {
            if (file.is(at, "Routed")) break true;
        } else false;
        if (wrapped and built == 0) return RouteTrace.unknown;
        return .{ .id = .no_id, .body = .unknown };
    };
    const close = file.close_of(open, body);
    // `req.param("name")?` between the brackets.
    const read = close - open == 9 and file.is(open + 1, request) and file.is(open + 2, ".") and
        file.is(open + 3, "param") and file.is(open + 4, "(") and
        file.tokens[open + 5].tag == .text and file.is(open + 6, ")") and file.is(open + 7, "?");
    if (!read) return RouteTrace.unknown;
    const name = try text_value(arena, file.word(open + 5)) orelse return RouteTrace.unknown;
    for (scanner.pattern_path_params(arena, match.pattern)) |param| {
        if (!std.mem.eql(u8, param, name)) continue;
        return .{ .id = .{ .path_param = param }, .body = .unknown };
    }
    return RouteTrace.unknown;
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "tokens: texts, lifetimes, characters and comments" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const source =
        \\// a "comment"
        \\fn f<'a>(x: &'a str) -> Vec<Vec<u8>> { /* /* in */ " */ let c = '"'; r#"a "b" c"# }
    ;
    const tokens = try tokens_read(arena, source);
    var texts: u32 = 0;
    var lifetimes: u32 = 0;
    var characters: u32 = 0;
    for (tokens) |token| switch (token.tag) {
        .text => {
            texts += 1;
            try testing.expectEqualStrings("a \"b\" c", (try text_value(
                arena,
                token.text(source),
            )).?);
        },
        .lifetime => lifetimes += 1,
        .character => characters += 1,
        else => {},
    };
    try testing.expectEqual(@as(u32, 1), texts);
    try testing.expectEqual(@as(u32, 2), lifetimes);
    try testing.expectEqual(@as(u32, 1), characters);
    try testing.expectEqualStrings("a\"b\n", (try text_value(arena, "\"a\\\"b\\n\"")).?);
    try testing.expectEqualStrings("a b", (try text_value(arena, "\"a \\\n    b\"")).?);
    try testing.expectEqual(@as(?[]const u8, null), try text_value(arena, "\"\\x41\""));
}

test "text_read: each byte of a text is at its place in the literal" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for ([_]struct { []const u8, []const u8, []const u32 }{
        .{ "\"a\\\"b\"", "a\"b", &.{ 1, 2, 4 } },
        .{ "\"a\\\n   b\"", "ab", &.{ 1, 7 } },
        .{ "\"\\x41\\u{e9}!\"", "A\u{e9}!", &.{ 1, 5, 5, 11 } },
        .{ "r#\"a\"\\n\"#", "a\"\\n", &.{ 3, 4, 5, 6 } },
        .{ "\"\"", "", &.{} },
        // Windows' line end is one `\n`, and a `\r` alone is kept.
        .{ "\"a\r\nb\rc\"", "a\nb\rc", &.{ 1, 2, 4, 5, 6 } },
        .{ "r#\"a\r\nb\"#", "a\nb", &.{ 3, 4, 6 } },
        .{ "\"a\\\r\n  b\\r\\n\"", "ab\r\n", &.{ 1, 7, 8, 10 } },
    }) |case| {
        const literal, const value, const offsets = case;
        const read = (try text_read(arena, literal)).text;
        try testing.expectEqualStrings(value, read.value);
        try testing.expectEqualSlices(u32, offsets, read.offsets);
        try testing.expectEqual('"', literal[read.end]);
        try testing.expectEqual('"', literal[read.start - 1]);
    }
    for ([_][]const u8{ "\"a\\q\"", "\"a\\x80\"", "\"a\\u{d800}\"" }) |literal| {
        try testing.expectEqual(2, (try text_read(arena, literal)).escape_refused);
    }
    for ([_][]const u8{ "b\"a\"", "\"a", "r#\"a\"" }) |literal| {
        try testing.expect(try text_read(arena, literal) == .other);
    }
}

test "file: structs, enums and a header" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const source =
        \\pub struct Data { pub title: String, tags: BTreeMap<String, i64> }
        \\struct Unit;
        \\pub enum Status { Ok, #[allow(dead_code)] NotFound, }
        \\enum Held { One(u8) }
        \\pub fn handle(ctx: &HandleCtx<Data, Prefetched>, mut db: &mut Db) -> Outcome<Status> {
        \\    struct Inner { a: u8 }
        \\}
    ;
    const file = try file_read(arena, source);
    try testing.expectEqual(@as(usize, 2), file.structs.len);
    const data = file.struct_find("Data").?.fields.?;
    try testing.expectEqual(@as(usize, 2), data.len);
    try testing.expectEqualStrings("tags", data[1].name);
    try testing.expectEqualStrings("BTreeMap<String, i64>", file.text(data[1].type));
    try testing.expectEqual(@as(?[]const Field, null), file.struct_find("Unit").?.fields);
    try testing.expectEqual(@as(usize, 2), file.enum_find("Status").?.variants.?.len);
    try testing.expectEqual(@as(?[]const []const u8, null), file.enum_find("Held").?.variants);

    const start = std.mem.indexOf(u8, source, "pub fn").?;
    const end = std.mem.indexOf(u8, source, " {\n    struct").?;
    const header = (try header_read(arena, &file, .{
        .start = @intCast(start),
        .end = @intCast(end),
    })).?;
    try testing.expectEqual(@as(usize, 2), header.parameters.len);
    try testing.expectEqualStrings("ctx", header.parameters[0].name);
    try testing.expectEqualStrings("db", header.parameters[1].name);
    try testing.expectEqualStrings("Outcome<Status>", file.text(header.returned));
    try testing.expectEqualStrings("Status", status_enum(&file, header).?.name);
    const arguments = try type_arguments(arena, &file, header.parameters[0].type);
    try testing.expectEqual(@as(usize, 2), arguments.len);
    try testing.expectEqualStrings("Prefetched", file.text(arguments[1]));
}

test "file: a name written with r#" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source =
        \\pub struct r#Row { pub r#type: String, r#name: String }
        \\fn f(r#in: u8) { let r#struct = Inner { r#type: r#"r#a"# }; }
        \\pub enum Status { Ok }
    ;
    const file = try file_read(arena, source);
    // No name is taken for a word of the language: one struct, one enum.
    try testing.expectEqual(1, file.structs.len);
    try testing.expectEqual(1, file.enums.len);
    const fields = file.struct_find("Row").?.fields.?;
    try testing.expectEqual(2, fields.len);
    // As the code must write it, and as its column is called.
    try testing.expectEqualStrings("r#type", fields[0].name);
    try testing.expectEqualStrings("type", fields[0].key());
    try testing.expectEqualStrings("name", fields[1].name);
    try testing.expectEqualStrings("name", fields[1].key());
    const at = fields[0].type.start - 2;
    try testing.expectEqualStrings("r#type", file.span_of(.{ .start = at, .end = at + 1 })
        .text(source));
    try testing.expect(!file.is(at, "type"));
}

test "status_name: a variant as its status" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    const cases = [_][2][]const u8{
        .{ "Ok", "ok" },
        .{ "NotFound", "not_found" },
        .{ "SignedInAlready", "signed_in_already" },
        .{ "HTTPError", "http_error" },
        .{ "Code2Long", "code2_long" },
    };
    for (cases) |case| try testing.expectEqualStrings(case[1], try status_name(arena, case[0]));
}

const test_file =
    \\use kissly::prelude::*;
    \\pub struct Data { name: String }
    \\struct Row { name: String }
    \\pub struct Prefetched { one: Option<Row>, many: Vec<Row> }
    \\pub enum Status { Ok, NotFound, TooMany }
    \\// [route] .get_a
    \\// match GET /items/:id
    \\pub fn route(req: &Request) -> Option<Routed<Data>> {
    \\    Some(Routed::new(Data { name: String::new() }).id(req.param("id")?))
    \\}
    \\// [handle] .get_a
    \\pub fn handle(ctx: &HandleCtx<Data, Prefetched>, _: &mut WriteDb) -> Outcome<Status> {
    \\    if ctx.prefetched.many.len() > 3 {
    \\        return Outcome::new(Status::TooMany);
    \\    }
    \\    Outcome::new(Status::Ok)
    \\}
    \\// [render] .get_a
    \\pub fn render(ctx: &RenderCtx<Data, Prefetched, Status>, page: &mut Page) {}
    \\// [prefetch] .get_a
    \\pub fn prefetch(ctx: &PrefetchCtx<Data>, db: &mut PrefetchDb) -> Prefetched {
    \\
;

/// The annotations of `test_file` with `body` as its prefetch's, placed
/// and planned as a scan does.
fn planned(arena: std.mem.Allocator, source: []const u8) ![]const Annotation {
    var diagnostics: diagnostic.List = .{};
    var phases = std.ArrayList(Annotation).init(arena);
    const errors = try scanner.file_scan(arena, &diagnostics, 0, source, "src/a.rs", &phases);
    try testing.expectEqual(0, errors);
    const files = [_]scanner.CodeRecord{.{ .path = "src/a.rs", .code = source }};
    try place(arena, &diagnostics, phases.items, &files);
    try testing.expectEqual(0, diagnostics.errors_total);
    try plans_set(arena, phases.items, &files);
    return phases.items;
}

fn prefetch_of(annotations: []const Annotation) Annotation {
    return for (annotations) |ann| {
        if (ann.phase == .prefetch) break ann;
    } else unreachable;
}

test "place and plan: a prefetch's keys, its reads and the server's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const source = test_file ++
        \\    if ctx.data.name.is_empty() {
        \\        panic!("no name");
        \\    }
        \\    Prefetched {
        \\        many: db.query_all("SELECT name FROM a WHERE v = ?1", params![ctx.visitor]),
        \\        one: db.query(
        \\            "SELECT name FROM a WHERE id = ?1 AND at < ?2",
        \\            params![ctx.id, ctx.now],
        \\        ),
        \\    }
        \\}
        \\
    ;
    const annotations = try planned(arena, source);
    const prefetch = prefetch_of(annotations);
    for (annotations) |ann| try testing.expect(ann.zig_in_process);
    try testing.expectEqual(@as(usize, 2), prefetch.prefetch_keys.len);
    try testing.expectEqualStrings("many", prefetch.prefetch_keys[0].key);
    try testing.expect(prefetch.prefetch_keys[0].mode == .query_all);
    try testing.expect(prefetch.prefetch_keys[1].mode == .query);
    try testing.expectEqual(@as(?scanner.TwoTrips, null), prefetch.two_trips);
    // In the order the code asks in, whatever order the struct has.
    const queries = prefetch.prefetch_queries;
    try testing.expectEqual(@as(usize, 2), queries.len);
    try testing.expectEqualStrings("SELECT name FROM a WHERE id = ?1 AND at < ?2", queries[1].sql);
    try testing.expect(queries[1].params[0].source == .id);
    try testing.expect(queries[1].params[1].source == .now);
    try testing.expect(queries[0].params[0].source == .visitor);
    try testing.expect(prefetch.prefetch_server_queries[1][0] == .path_id);

    var statuses: scanner.StatusSet = .{};
    for (annotations) |*ann| {
        if (ann.phase != .execute) continue;
        try statuses_chosen(arena, source, ann, &statuses);
    }
    // Those the handle names, in its order, then the rest.
    try testing.expectEqualStrings("too_many", statuses.get(0));
    try testing.expectEqualStrings("ok", statuses.get(1));
    try testing.expectEqualStrings("not_found", statuses.get(2));
}

test "plan: what takes two trips, and a body the build does not read" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const one = "one: db.query(\"SELECT name FROM a WHERE id = ?1\", params![ctx.id]),";
    const many = "many: db.query_all(\"SELECT name FROM a LIMIT 4\", params![]),";
    const cases = [_]struct { []const u8, ?scanner.TwoTrips }{
        .{ "    Prefetched { " ++ one ++ many ++ " }", null },
        // Arithmetic the server does not do.
        .{ "    Prefetched { one: db.query(\"SELECT name FROM a WHERE id = ?1\", " ++
            "params![ctx.now - 5]), " ++ many ++ " }", .parameter },
        // A field of the data: where the route took it from is not followed.
        .{ "    Prefetched { one: db.query(\"SELECT name FROM a WHERE id = ?1\", " ++
            "params![ctx.data.name]), " ++ many ++ " }", .route },
        .{ "    const SQL: &str = \"SELECT name FROM a LIMIT 4\";\n" ++
            "    Prefetched { " ++ one ++ " many: db.query_all(SQL, params![]) }", .sql_built },
        // Not the struct written out: a read kept in a variable.
        .{ "    let one = db.query(\"SELECT name FROM a\", params![]);\n" ++
            "    Prefetched { one, " ++ many ++ " }", .returned_object },
        .{ "    if ctx.id.is_none() { return Prefetched { one: None, many: vec![] }; }\n" ++
            "    Prefetched { " ++ one ++ many ++ " }", .returned_object },
    };
    inline for (cases) |case| {
        const prefetch = prefetch_of(try planned(arena, test_file ++ case[0] ++ "\n}\n"));
        try testing.expectEqual(case[1], prefetch.two_trips);
    }
}
