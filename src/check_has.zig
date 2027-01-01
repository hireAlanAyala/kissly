//! A `shows` or a `hides` that looks for an element of the page
//! (`docs/internal/decision-test-format.md`): how its line is read, and when
//! two tests name the same element.
//!
//!     shows button:disabled "Pay"
//!     shows #booking "Cancelled"
//!     shows a[href="/bookings/$a/receipt"]
//!     hides #cancel
//!     shows 3 #rooms li
//!
//! A CSS selector, then the text its element holds when that matters, in
//! double quotes. A whole number before the selector is exactly so many.
//! A line that begins with a quote is a text alone, and is not read
//! here: no selector begins with one, so the two never meet.
//!
//! Where the selector ends is no guess. CSS has a quoted text only
//! inside `[...]` and `(...)`, so the first `"` outside both begins the
//! text the element holds; and no selector begins with a digit, so a
//! number first is the count.
//!
//! Nothing here knows CSS beyond that: whether a selector is one is the
//! engine's to say, which the pages' program has (`check_pages_has.zig`).
//! What is refused here is what the engine would take and never find: a
//! part of an element that a style sheet makes, a state that no step of
//! a test puts a page in, an element the page hides (`[hidden]`), and an
//! element's name that begins with a capital letter, which is a text
//! whose quotes were forgotten. A `shows` of one could not pass, and a
//! `hides` would pass on every page.
//!
//! A `$name` in a selector is a value and never a part of the selector
//! (`name_use`, `value_write`): it stands in quotes, or in an id, a
//! class or the value of an attribute, and is escaped on the way in.
//! Anywhere else it is refused.
//!
//! `read` reads outside input: any bytes of one line.

const std = @import("std");
const assert = std.debug.assert;
const check_refusal = @import("check_refusal.zig");
const check_steps = @import("check_steps.zig");

const Word = check_steps.Word;

/// The most bytes of a selector, as written. What it bounds: a line of a
/// failure, which shows it whole, and what is sent to the pages' program
/// with every question. Why 256: one a person reads is under 100, and an
/// address with two ids in an attribute is 90. More is refused when the
/// test is read.
pub const selector_size_max = 256;

/// The most a line counts. What it bounds: nothing in memory; it is the
/// place where a count stops being one a person checks on a page. A page
/// is 128 KiB, and a thousand rows of it are 128 bytes each. More is
/// refused when the test is read: say it with `expect SELECT count(*)`.
pub const count_max = 1000;

/// A line read: a selector, and what is said of its elements.
pub const Line = struct {
    /// As written, with its `$names`.
    selector: Word,
    count: ?Count,
    /// The text an element holds, its escapes read; empty for none.
    text: []const u8,
    /// The quoted text, as written.
    text_source: ?Word,
};

pub const Count = struct { value: u32, source: Word };

pub const Refused = struct {
    kind: check_refusal.Kind,
    at: Word,
    label: []const u8,
    help: []const u8,
};

pub const Read = union(enum) { line: Line, refused: Refused };

const help_form = "a selector, then the text its element holds when that matters, in " ++
    "double quotes: `shows #booking \"Cancelled\"`, `hides #cancel`. A whole number before " ++
    "the selector is exactly so many: `shows 3 #rooms li`";

/// What follows `shows` or `hides` on a line, when it does not begin
/// with a quote.
pub fn read(arena: std.mem.Allocator, hides: bool, rest: Word) error{OutOfMemory}!Read {
    assert(rest.text.len > 0);
    assert(rest.text[0] != '"');
    assert(rest.text[0] != ' ');
    var start: usize = 0;
    const count: ?Count = switch (count_read(hides, rest)) {
        .none => null,
        .refused => |refused| return .{ .refused = refused },
        .count => |found| count: {
            start = found.next;
            break :count found.count;
        },
    };
    const scanned = switch (try scan(arena, rest, start)) {
        .refused => |refused| return .{ .refused = refused },
        .ends => |ends| ends,
    };
    const selector_text = std.mem.trimRight(u8, rest.text[start..scanned.selector_end], " \t");
    const selector = rest.part(start, start + selector_text.len);
    if (selector.text.len == 0) {
        return refused_read(.page_has_form, rest, "no selector before the text", help_form);
    }
    if (std.ascii.isDigit(selector.text[0])) {
        return refused_read(.page_has_form, selector, "a selector does not begin with a " ++
            "digit", "a count is a whole number by itself, a space after it: `shows 3 #rooms li`");
    }
    if (selector.text.len > selector_size_max) {
        return refused_read(.limit, selector, "a selector too long", std.fmt.comptimePrint(
            "a selector has at most {d} bytes: give the element an `id` and name it, `#booking`",
            .{selector_size_max},
        ));
    }
    if (capital_refused(rest, selector)) |refused| return .{ .refused = refused };
    if (hidden_refused(selector)) |refused| return .{ .refused = refused };
    if (names_refused(selector)) |refused| return .{ .refused = refused };
    var line: Line = .{ .selector = selector, .count = count, .text = "", .text_source = null };
    const text_start = scanned.text_start orelse return .{ .line = line };
    const source = rest.part(text_start, rest.text.len);
    line.text = try check_steps.string_parse(arena, source.text) orelse {
        return refused_read(.page_has_form, source, "not one quoted text", help_form);
    };
    if (std.mem.trim(u8, line.text, " \t\r\n").len == 0) {
        return refused_read(.page_has_form, source, "says nothing", "every element holds an " ++
            "empty text: write a word of it, or the selector alone");
    }
    line.text_source = source;
    return .{ .line = line };
}

fn refused_read(kind: check_refusal.Kind, at: Word, label: []const u8, help: []const u8) Read {
    return .{ .refused = refusal(kind, at, label, help) };
}

fn refusal(kind: check_refusal.Kind, at: Word, label: []const u8, help: []const u8) Refused {
    assert(label.len > 0);
    assert(help.len > 0);
    return .{ .kind = kind, .at = at, .label = label, .help = help };
}

const CountRead = union(enum) {
    none,
    count: struct { count: Count, next: usize },
    refused: Refused,
};

/// The line's first word, when it is a number.
fn count_read(hides: bool, rest: Word) CountRead {
    const text = rest.text;
    const end = std.mem.indexOfAny(u8, text, " \t") orelse text.len;
    for (text[0..end]) |byte| {
        if (!std.ascii.isDigit(byte)) return .none;
    }
    const source = rest.part(0, end);
    const next = std.mem.indexOfNonePos(u8, text, end, " \t") orelse {
        return .{ .refused = refusal(.page_has_form, source, "a count of nothing", help_form) };
    };
    if (hides) {
        return .{ .refused = refusal(.page_has_form, source, "a count under `hides`", "`hides` " ++
            "says that the page has none. How many it has is `shows`: `shows 2 #rooms li`") };
    }
    if (std.mem.eql(u8, source.text, "0")) {
        return .{ .refused = refusal(.page_has_form, source, "none is `hides`", "write " ++
            "`hides` and the selector: `hides #rooms li`") };
    }
    if (source.text[0] == '0') {
        return .{ .refused = refusal(.page_has_form, source, "a number written with a zero " ++
            "first", "a count is a whole number as it is said: `shows 3 #rooms li`") };
    }
    const value = std.fmt.parseInt(u32, source.text, 10) catch count_max + 1;
    if (value > count_max) {
        return .{ .refused = refusal(.limit, source, "too many to count on a page", std.fmt
            .comptimePrint("a line counts at most {d}: how many rows there are is `expect " ++
            "SELECT count(*) ...`", .{count_max})) };
    }
    assert(value >= 1);
    return .{ .count = .{ .count = .{ .value = value, .source = source }, .next = next } };
}

const Scan = union(enum) {
    ends: struct {
        selector_end: usize,
        /// The `"` that begins the text the element holds.
        text_start: ?usize,
    },
    refused: Refused,
};

/// Where the selector that begins at `start` ends. One pass over the
/// line: what is open at each byte is a quote, or so many `[` and `(`.
fn scan(arena: std.mem.Allocator, rest: Word, start: usize) error{OutOfMemory}!Scan {
    const text = rest.text;
    assert(start <= text.len);
    var quote: ?usize = null;
    var squares: u32 = 0;
    var rounds: u32 = 0;
    // The last `[` or `(` opened: the one named when the line ends in it.
    var opened: usize = start;
    var pos = start;
    while (pos < text.len) : (pos += 1) {
        const byte = text[pos];
        // A `\` takes the next byte, whatever it is: CSS's own rule.
        if (byte == '\\') {
            pos += 1;
            continue;
        }
        if (quote) |open| {
            if (byte == text[open]) quote = null;
            continue;
        }
        const inside = squares > 0 or rounds > 0;
        const one = rest.part(pos, pos + 1);
        switch (byte) {
            '"', '\'' => {
                if (inside) {
                    quote = pos;
                    continue;
                }
                if (byte == '\'') return .{ .refused = refusal(.page_has_form, one, "a text " ++
                    "in single quotes", "the text an element holds is in double quotes: " ++
                    "`shows #booking \"Cancelled\"`") };
                if (pos > start and text[pos - 1] != ' ' and text[pos - 1] != '\t') {
                    return .{ .refused = refusal(.page_has_form, one, "a quote inside a " ++
                        "selector", "a space stands between the selector and the text its " ++
                        "element holds: `shows #booking \"Cancelled\"`") };
                }
                return .{ .ends = .{ .selector_end = pos, .text_start = pos } };
            },
            '[', '(' => {
                if (byte == '[') squares += 1 else rounds += 1;
                opened = pos;
            },
            ']', ')' => {
                const depth = if (byte == ']') &squares else &rounds;
                if (depth.* == 0) return .{ .refused = refusal(.page_has_form, one, "it " ++
                    "closes nothing", help_form) };
                depth.* -= 1;
            },
            // Inside `[...]` a colon is a name's or a value's own.
            ':' => if (squares == 0) {
                if (try pseudo_refused(arena, rest, pos)) |found| return .{ .refused = found };
            },
            else => {},
        }
    }
    if (quote) |open| {
        const at = rest.part(open, text.len);
        return .{ .refused = refusal(.page_has_form, at, "a quote that is not closed", help_form) };
    }
    if (squares > 0 or rounds > 0) {
        return .{ .refused = refusal(.page_has_form, rest.part(opened, text.len), "it is not " ++
            "closed", help_form) };
    }
    return .{ .ends = .{ .selector_end = text.len, .text_start = null } };
}

/// What a selector may ask that no page of `check` answers, and why.
/// Each is taken by the engine and matches nothing there.
const pseudo_unseen = [_]struct { name: []const u8, asks: []const u8 }{
    .{ .name = "hover", .asks = "where the pointer is, and no step moves one" },
    .{ .name = "active", .asks = "for a press that is held, and a step's press is over" },
    .{ .name = "focus-visible", .asks = "how a browser draws the focus" },
    .{ .name = "visited", .asks = "which links a browser remembers" },
    .{ .name = "before", .asks = part_drawn },
    .{ .name = "after", .asks = part_drawn },
    .{ .name = "first-line", .asks = part_drawn },
    .{ .name = "first-letter", .asks = part_drawn },
};

const part_drawn = "for a part of an element that only a style sheet makes";

/// The pseudo-class or pseudo-element whose `:` is at `colon`, when it
/// is one that is not seen here.
fn pseudo_refused(arena: std.mem.Allocator, rest: Word, colon: usize) error{OutOfMemory}!?Refused {
    const text = rest.text;
    assert(text[colon] == ':');
    const element = colon + 1 < text.len and text[colon + 1] == ':';
    const name_start = colon + @as(usize, if (element) 2 else 1);
    var name_end = name_start;
    while (name_end < text.len) : (name_end += 1) {
        const byte = text[name_end];
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') break;
    }
    const name = text[name_start..name_end];
    const asks: []const u8 = if (element) part_drawn else for (pseudo_unseen) |unseen| {
        if (std.ascii.eqlIgnoreCase(unseen.name, name)) break unseen.asks;
    } else return null;
    const at = rest.part(colon, name_end);
    return refusal(.page_selector_refused, at, "not seen by a test", try std.fmt.allocPrint(
        arena,
        "`{s}` asks {s}. The page of `check` draws nothing: name what the page sets, an " ++
            "attribute or a state, as `[aria-current=\"page\"]`, `:disabled`, `:checked`",
        .{ at.text, asks },
    ));
}

/// One byte of a selector, and what is open at it.
const Walk = struct {
    text: []const u8,
    pos: usize = 0,
    quote: ?u8 = null,
    squares: u32 = 0,
    rounds: u32 = 0,

    const At = struct {
        at: usize,
        byte: u8,
        /// In a quoted text, or one of its two quotes.
        quoted: bool,
        /// How many `[` and `(` are open, the byte's own counted.
        squares: u32,
        rounds: u32,
    };

    /// The next byte that no `\` takes: a `\` and the byte after it are
    /// passed over, as CSS reads them.
    fn next(walk: *Walk) ?At {
        while (walk.pos < walk.text.len and walk.text[walk.pos] == '\\') walk.pos += 2;
        if (walk.pos >= walk.text.len) return null;
        const byte = walk.text[walk.pos];
        var at: At = .{
            .at = walk.pos,
            .byte = byte,
            .quoted = walk.quote != null,
            .squares = walk.squares,
            .rounds = walk.rounds,
        };
        walk.pos += 1;
        if (walk.quote) |open| {
            if (byte == open) walk.quote = null;
            return at;
        }
        switch (byte) {
            '"', '\'' => {
                walk.quote = byte;
                at.quoted = true;
            },
            '[' => {
                walk.squares += 1;
                at.squares += 1;
            },
            '(' => {
                walk.rounds += 1;
                at.rounds += 1;
            },
            // One that closes nothing was refused by `scan`.
            ']' => walk.squares -|= 1,
            ')' => walk.rounds -|= 1,
            else => {},
        }
        return at;
    }
};

const help_text = "write the text the page holds in double quotes: `shows \"Order not found\"`";

/// An element's name that begins with a capital letter: a text whose
/// quotes were forgotten, `shows Lamp`, `shows Order cancelled`. No
/// element of HTML, SVG or MathML is written so. Refused in the words
/// of a text that is not in quotes, the line whole under the caret.
fn capital_refused(rest: Word, selector: Word) ?Refused {
    var walk: Walk = .{ .text = selector.text };
    // Whether a name of an element may begin at this byte.
    var begins = true;
    while (walk.next()) |at| {
        if (at.quoted or at.squares > 0 or at.rounds > 0) {
            begins = false;
            continue;
        }
        if (begins and std.ascii.isUpper(at.byte)) {
            return refusal(.page_text_form, rest, "not one quoted text", help_text);
        }
        begins = switch (at.byte) {
            ' ', '\t', '>', '+', '~', ',', '|' => true,
            else => false,
        };
    }
    return null;
}

/// A selector whose own element has `hidden`, or stands inside one that
/// has: what a page hides matches nothing (`unseen` in `page_code.mjs`),
/// so a `shows` of it could not pass and a `hides` would pass on every
/// page. `[hidden] + p` is not refused: what stands after a hidden
/// element may be seen. Nor is `li:not([hidden])`.
fn hidden_refused(selector: Word) ?Refused {
    const text = selector.text;
    var walk: Walk = .{ .text = text };
    var hidden: ?Word = null;
    while (walk.next()) |at| {
        if (at.quoted or at.rounds > 0) continue;
        if (at.squares > 0) {
            if (at.byte == '[' and at.squares == 1 and attribute_hidden(text[at.at..])) {
                const end = std.mem.indexOfScalarPos(u8, text, at.at, ']') orelse text.len - 1;
                hidden = selector.part(at.at, end + 1);
            }
            continue;
        }
        switch (at.byte) {
            '+', '~' => hidden = null,
            ',' => if (hidden != null) break,
            else => {},
        }
    }
    const at = hidden orelse return null;
    return refusal(.page_selector_refused, at, "what is hidden never matches", "a test sees " ++
        "a page as a person does: an element with `hidden`, or inside one, matches no " ++
        "selector. That it is not seen is `hides` and the selector without `[hidden]`: " ++
        "`hides #cancel`");
}

/// Whether `text`, which begins with `[`, asks for the attribute `hidden`.
fn attribute_hidden(text: []const u8) bool {
    assert(text[0] == '[');
    const name = "hidden";
    const start = std.mem.indexOfNonePos(u8, text, 1, " \t") orelse return false;
    if (text.len < start + name.len) return false;
    if (!std.ascii.eqlIgnoreCase(text[start..][0..name.len], name)) return false;
    if (text.len == start + name.len) return true;
    return !name_byte(text[start + name.len]) and text[start + name.len] != '|';
}

/// A byte of a name of CSS: of an id, a class, an attribute.
fn name_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte >= 0x80;
}

/// Where a `$name` stands in a selector, which says how its value is
/// written there.
pub const Use = enum {
    /// In a quoted text: `a[href="/orders/$order"]`.
    text,
    /// In an id, a class, or the value of an attribute that has no
    /// quotes: `#order-$order`, `.row-$n`, `[data-id=$order]`.
    name,
};

/// How the `$name` whose `$` is at `dollar` is used; null when it stands
/// where a selector takes no value: as an element's or an attribute's
/// name, in a `:nth-child(...)`, after a `\`.
pub fn name_use(selector: []const u8, dollar: usize) ?Use {
    assert(selector[dollar] == '$');
    var walk: Walk = .{ .text = selector };
    const at = while (walk.next()) |at| {
        if (at.at >= dollar) break at;
    } else return null;
    // A `\` before it takes the `$`.
    if (at.at != dollar) return null;
    if (at.quoted) return .text;
    // Back over the name it is a part of, to what begins that name.
    var start = dollar;
    while (start > 0 and (name_byte(selector[start - 1]) or selector[start - 1] == '$')) {
        start -= 1;
    }
    if (start == 0) return null;
    return switch (selector[start - 1]) {
        '#', '.' => .name,
        '=' => if (at.squares > 0) .name else null,
        else => null,
    };
}

fn names_refused(selector: Word) ?Refused {
    var pos: usize = 0;
    while (check_steps.name_next(selector.text, pos)) |name| {
        pos = name.end;
        if (name_use(selector.text, name.start) != null) continue;
        return refusal(.page_selector_refused, selector.part(name.start, name.end), "a " ++
            "`$name` where a selector takes no value", "a value stands in an id, in a class " ++
            "or in the value of an attribute, and is never a part of the selector itself: " ++
            "`#order-$order`, `.row-$n`, `a[href=\"/orders/$order\"]`");
    }
    return null;
}

/// A value in the place of its `$name`, so that it is that value and
/// nothing else to CSS, whatever it holds.
///
///   - `.text`: a `"`, a `'` and a `\` have a `\` before them, and what
///     ends a line is written by its number.
///   - `.name`: as `CSS.escape` of a browser writes a name. A digit first
///     is written by its number, as an id may begin with one and `#` does
///     not take it; a `-` first and every sign have a `\` before them.
///
/// The number of a byte is `\` and its hexadecimal digits, then a space
/// that ends them. A zero byte is U+FFFD, as CSS reads one.
pub fn value_write(
    arena: std.mem.Allocator,
    filled: *std.ArrayListUnmanaged(u8),
    use: Use,
    value: []const u8,
) error{OutOfMemory}!void {
    const writer = filled.writer(arena);
    for (value, 0..) |byte, index| {
        const sign = switch (use) {
            .text => byte == '"' or byte == '\'' or byte == '\\',
            .name => !name_byte(byte) or (byte == '-' and index == 0),
        };
        if (byte == 0) {
            try writer.writeAll("\u{fffd}");
        } else if (byte < 0x20 or byte == 0x7f) {
            try writer.print("\\{x} ", .{byte});
        } else if (use == .name and index == 0 and std.ascii.isDigit(byte)) {
            try writer.print("\\{x} ", .{byte});
        } else if (sign) {
            try writer.writeAll(&.{ '\\', byte });
        } else {
            try writer.writeByte(byte);
        }
    }
}

/// Whether a selector asks what stands around its element: above it,
/// beside it, or where among others it is. An update is a piece of a
/// page, asked alone, and cannot say (`check_pages_has.zig`).
///
/// So: one that holds a combinator at any depth (`#rooms li`, `a > b`,
/// `:has(+ p)`), or a pseudo-class that counts or looks up (`:nth-*`,
/// `:first-*`, `:last-*`, `:only-*`, `:root`, `:scope`, `:empty`,
/// `:lang`, `:dir`). One element by its own marks does not: `#cancel`,
/// `button:disabled`, `li:not(.a, .b)`, `#rooms:has(li)`.
pub fn around(selector: []const u8) bool {
    var walk: Walk = .{ .text = selector };
    // The last byte before a run of spaces, and whether one was passed.
    var last: u8 = 0;
    var spaced = false;
    while (walk.next()) |at| {
        const opens = at.byte == '[' and at.squares == 1;
        if (at.quoted or (at.squares > 0 and !opens)) {
            last = at.byte;
            spaced = false;
            continue;
        }
        switch (at.byte) {
            ' ', '\t' => {
                spaced = true;
                continue;
            },
            '>', '+', '~' => return true,
            ':' => if (pseudo_around(selector[at.at..])) return true,
            else => {},
        }
        // A space between two parts is "inside"; one after a comma or
        // within a bracket's edge is only a space.
        const parts = last != 0 and last != ',' and last != '(';
        if (spaced and parts and at.byte != ',' and at.byte != ')') return true;
        spaced = false;
        last = at.byte;
    }
    return false;
}

fn pseudo_around(text: []const u8) bool {
    assert(text[0] == ':');
    var end: usize = 1;
    while (end < text.len and (name_byte(text[end]) and text[end] < 0x80)) end += 1;
    const name = text[1..end];
    for ([_][]const u8{ "nth-", "first-", "last-", "only-" }) |prefix| {
        if (std.ascii.startsWithIgnoreCase(name, prefix)) return true;
    }
    for ([_][]const u8{ "root", "scope", "empty", "lang", "dir" }) |whole| {
        if (std.ascii.eqlIgnoreCase(name, whole)) return true;
    }
    return false;
}

/// A selector as two tests compare it: each run of spaces one space, and
/// each `$name` a `$`, as the same element of another booking is named
/// with another name. What stands in quotes is kept as it is.
///
/// By its text and not by what it means: that `button[disabled]` and
/// `button:disabled` match the same is known of no selector without a
/// page, and a rule that guessed would take a misspelling for a match.
pub fn same(arena: std.mem.Allocator, selector: []const u8) error{OutOfMemory}![]const u8 {
    assert(selector.len > 0);
    var named: std.ArrayListUnmanaged(u8) = .empty;
    var from: usize = 0;
    while (check_steps.name_next(selector, from)) |name| {
        try named.appendSlice(arena, selector[from..name.start]);
        try named.append(arena, '$');
        from = name.end;
    }
    try named.appendSlice(arena, selector[from..]);

    var folded: std.ArrayListUnmanaged(u8) = .empty;
    var quote: ?u8 = null;
    var space = false;
    var escaped = false;
    for (named.items) |byte| {
        if (quote == null and !escaped and (byte == ' ' or byte == '\t')) {
            space = true;
            continue;
        }
        if (space and folded.items.len > 0) try folded.append(arena, ' ');
        space = false;
        try folded.append(arena, byte);
        if (escaped) {
            escaped = false;
        } else if (byte == '\\') {
            escaped = true;
        } else if (quote) |open| {
            if (byte == open) quote = null;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        }
    }
    assert(folded.items.len > 0);
    return folded.items;
}

/// Whether a line of a test's text, after its `shows` or `hides`, looks
/// for an element.
pub fn names_element(rest: []const u8) bool {
    return rest.len > 0 and rest[0] != '"';
}

const testing = std.testing;

fn line_read(arena: std.mem.Allocator, hides: bool, text: []const u8) !Line {
    const result = try read(arena, hides, .{ .text = text });
    errdefer std.debug.print("for: {s}\n", .{text});
    if (result == .refused) {
        std.debug.print("refused: {s}\n", .{result.refused.label});
        return error.TestUnexpectedResult;
    }
    return result.line;
}

test "has: the six lines of the plan, and where each part is" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const Case = struct { []const u8, ?u32, []const u8, []const u8 };
    const titled = "a[title=\"say \\\"hi\\\" (now) ]\"]";
    const odd = "#rooms > li:nth-child(2n + 1)";
    const cases = [_]Case{
        .{ "button:disabled \"Pay\"", null, "button:disabled", "Pay" },
        .{ "#booking \"Cancelled\"", null, "#booking", "Cancelled" },
        .{ "a[href=\"/bookings/$a/receipt\"]", null, "a[href=\"/bookings/$a/receipt\"]", "" },
        .{ "#email[aria-invalid=\"true\"]", null, "#email[aria-invalid=\"true\"]", "" },
        .{ "#cancel", null, "#cancel", "" },
        .{ "3 #rooms li", 3, "#rooms li", "" },
        // Quotes, spaces and brackets inside a selector's own are its own.
        .{ titled ++ "   \"Go \\\"on\\\"\"", null, titled, "Go \"on\"" },
        .{ "li:not([data-a='x \"y\"'], .b) \"c\"", null, "li:not([data-a='x \"y\"'], .b)", "c" },
        .{ "1000  " ++ odd ++ "\t\"free\"", 1000, odd, "free" },
        .{ "a[href$=\"/receipt\"]", null, "a[href$=\"/receipt\"]", "" },
        .{ "#a\\\"b \"c\"", null, "#a\\\"b", "c" },
        .{ "input:focus", null, "input:focus", "" },
        .{ "[data-at=\"12:hover\"]", null, "[data-at=\"12:hover\"]", "" },
        // A capital that begins no element's name, and `hidden` that
        // is not the attribute of the element asked for.
        .{ "#Booking .Row[data-A=B]:not(Li)", null, "#Booking .Row[data-A=B]:not(Li)", "" },
        .{ "[title=\"Lamp [hidden]\"]", null, "[title=\"Lamp [hidden]\"]", "" },
        .{ "li:not([hidden])", null, "li:not([hidden])", "" },
        .{ "[hidden] + p", null, "[hidden] + p", "" },
        .{ "[hidden] ~ p \"x\"", null, "[hidden] ~ p", "x" },
        .{ "[aria-hidden=\"true\"]", null, "[aria-hidden=\"true\"]", "" },
        .{ "[hiddenly]", null, "[hiddenly]", "" },
        // A `$name` where a value stands.
        .{ "#$order", null, "#$order", "" },
        .{ "#row-$a-$b.tag-$c", null, "#row-$a-$b.tag-$c", "" },
        .{ "[data-id=$a][x='$b']:not(.$c)", null, "[data-id=$a][x='$b']:not(.$c)", "" },
        .{ "a[href$=\"/$a\"]", null, "a[href$=\"/$a\"]", "" },
    };
    for (cases) |case| {
        const line = try line_read(arena, false, case[0]);
        try testing.expectEqualStrings(case[2], line.selector.text);
        try testing.expectEqualStrings(case[3], line.text);
        try testing.expectEqual(case[1], if (line.count) |count| count.value else null);
        try testing.expectEqual(case[3].len > 0, line.text_source != null);
        // Each part is where it is written.
        const at = line.selector.at;
        try testing.expectEqualStrings(case[2], case[0][at..][0..case[2].len]);
        if (line.text_source) |source| {
            try testing.expectEqualStrings(source.text, case[0][source.at..]);
            try testing.expectEqual(@as(u8, '"'), source.text[0]);
        }
    }
    const hidden = try line_read(arena, true, "button:disabled \"Pay\"");
    try testing.expectEqualStrings("Pay", hidden.text);
}

test "has: what is not such a line is refused, at its place" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const Kind = check_refusal.Kind;
    const Case = struct { Kind, bool, []const u8, []const u8 };
    const long = "#" ++ "a" ** selector_size_max;
    const cases = [_]Case{
        .{ .page_has_form, false, "3", "3" },
        .{ .page_has_form, false, "3 \"free\"", "3 \"free\"" },
        .{ .page_has_form, false, "0 #rooms li", "0" },
        .{ .page_has_form, false, "03 #rooms li", "03" },
        .{ .page_has_form, true, "3 #rooms li", "3" },
        .{ .limit, false, "1001 #rooms li", "1001" },
        .{ .limit, false, "99999999999999999999 li", "99999999999999999999" },
        .{ .page_has_form, false, "3li", "3li" },
        .{ .page_has_form, false, "#a 'Pay'", "'" },
        .{ .page_has_form, false, "#a\"Pay\"", "\"" },
        .{ .page_has_form, false, "#a \"Pay", "\"Pay" },
        .{ .page_has_form, false, "#a \"Pay\" b", "\"Pay\" b" },
        .{ .page_has_form, false, "#a \" \"", "\" \"" },
        .{ .page_has_form, false, "a[href=\"/x\"", "[href=\"/x\"" },
        .{ .page_has_form, false, "a[href=\"/x] \"Pay\"", "\"" },
        .{ .page_has_form, false, "li:not(.a \"Pay\"", "(.a \"Pay\"" },
        .{ .page_has_form, false, "li:not(.a", "(.a" },
        .{ .page_has_form, false, "a] \"x\"", "]" },
        .{ .page_has_form, false, "a) \"x\"", ")" },
        .{ .limit, false, long, long },
        .{ .page_selector_refused, false, "a:hover", ":hover" },
        .{ .page_selector_refused, true, "li:not(:ACTIVE) \"x\"", ":ACTIVE" },
        .{ .page_selector_refused, false, "p::before", "::before" },
        .{ .page_selector_refused, false, "p::marker \"1\"", "::marker" },
        .{ .page_selector_refused, false, "p:first-line", ":first-line" },
        .{ .page_selector_refused, false, "a:visited", ":visited" },
        .{ .page_selector_refused, false, "a:focus-visible", ":focus-visible" },
        // A text whose quotes were forgotten: the line whole.
        .{ .page_text_form, false, "Lamp", "Lamp" },
        .{ .page_text_form, false, "Details", "Details" },
        .{ .page_text_form, false, "Order cancelled", "Order cancelled" },
        .{ .page_text_form, false, "3 Rooms", "3 Rooms" },
        .{ .page_text_form, false, "#a > B", "#a > B" },
        .{ .page_text_form, false, "p, Li \"x\"", "p, Li \"x\"" },
        // What the page hides.
        .{ .page_selector_refused, false, "#late[hidden]", "[hidden]" },
        .{ .page_selector_refused, true, "#late[ HIDDEN ] \"x\"", "[ HIDDEN ]" },
        .{ .page_selector_refused, true, "[hidden=until-found] p", "[hidden=until-found]" },
        .{ .page_selector_refused, false, "[hidden] > p, b", "[hidden]" },
        .{ .page_selector_refused, false, "p + [hidden]", "[hidden]" },
        // A `$name` where no value stands.
        .{ .page_selector_refused, false, "$a", "$a" },
        .{ .page_selector_refused, false, "#a $b", "$b" },
        .{ .page_selector_refused, false, "li:nth-child($n)", "$n" },
        .{ .page_selector_refused, false, "[data-$a=\"x\"]", "$a" },
        .{ .page_selector_refused, false, "[$a]", "$a" },
        .{ .page_selector_refused, false, "#a\\$b", "$b" },
        .{ .page_selector_refused, false, "[title=\"a\\$b\"]", "$b" },
        .{ .page_selector_refused, false, "a=$b", "$b" },
        .{ .page_selector_refused, false, "p:$a", "$a" },
    };
    for (cases) |case| {
        errdefer std.debug.print("for: {s}\n", .{case[2]});
        const result = try read(arena, case[1], .{ .text = case[2] });
        try testing.expect(result == .refused);
        try testing.expectEqual(case[0], result.refused.kind);
        const at = result.refused.at;
        try testing.expectEqualStrings(case[3], case[2][at.at..at.end()]);
    }
    // A selector of the most bytes is read.
    _ = try line_read(arena, false, long[0..selector_size_max]);
}

test "has: the same selector, whatever its spaces and the names of its values" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const equal = [_][2][]const u8{
        .{ "#rooms   li", "#rooms li" },
        .{ "#rooms\tli", "#rooms li" },
        .{ "a[href=\"/bookings/$a/receipt\"]", "a[href=\"/bookings/$booking_2/receipt\"]" },
        .{ "#row-$a  >  b", "#row-$b > b" },
    };
    for (equal) |pair| {
        try testing.expectEqualStrings(try same(arena, pair[0]), try same(arena, pair[1]));
    }
    const differ = [_][2][]const u8{
        .{ "#cancel", "#cancle" },
        .{ "button:disabled", "button[disabled]" },
        .{ "button:disabled", "button" },
        .{ "a[title=\"a  b\"]", "a[title=\"a b\"]" },
        .{ "#rooms li", "#roomsli" },
        .{ "a[href$=\"/x\"]", "a[href=\"/x\"]" },
        .{ "#a\\ b", "#a\\  b" },
    };
    for (differ) |pair| {
        const one = try same(arena, pair[0]);
        try testing.expect(!std.mem.eql(u8, one, try same(arena, pair[1])));
    }
    try testing.expectEqualStrings("#row-$ > b", try same(arena, " #row-$a  >  b"));
}

test "has: a value in a selector is that value, whatever it holds" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const Case = struct { Use, []const u8, []const u8 };
    const cases = [_]Case{
        .{ .text, "one", "one" },
        .{ .text, "x\"],[y=\"", "x\\\"],[y=\\\"" },
        .{ .text, "C:\\new", "C:\\\\new" },
        .{ .text, "it's", "it\\'s" },
        .{ .text, "a\nb\x7f", "a\\a b\\7f " },
        .{ .text, "Blue Room 5", "Blue Room 5" },
        .{ .text, "a\x00b", "a\u{fffd}b" },
        .{ .name, "one", "one" },
        .{ .name, "Blue Room", "Blue\\ Room" },
        .{ .name, "v1.a", "v1\\.a" },
        .{ .name, "0123abc", "\\30 123abc" },
        .{ .name, "a1", "a1" },
        .{ .name, "-", "\\-" },
        .{ .name, "-a-b_c", "\\-a-b_c" },
        .{ .name, "a,b>c\"d\\", "a\\,b\\>c\\\"d\\\\" },
        .{ .name, "caf\u{e9}", "caf\u{e9}" },
        .{ .name, "a\tb\x00", "a\\9 b\u{fffd}" },
        .{ .name, "", "" },
    };
    for (cases) |case| {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        try value_write(arena, &filled, case[0], case[1]);
        try testing.expectEqualStrings(case[2], filled.items);
    }
    // Where each `$name` stands.
    const selector = "#$a .b-$c[d=$e][f=\"$g\"]:not([h='$i'])";
    const uses = [_]Use{ .name, .name, .name, .text, .text };
    var pos: usize = 0;
    for (uses) |use| {
        const name = check_steps.name_next(selector, pos).?;
        try testing.expectEqual(@as(?Use, use), name_use(selector, name.start));
        pos = name.end;
    }
    try testing.expect(check_steps.name_next(selector, pos) == null);
}

test "has: which selectors ask what stands around their element" {
    const alone = [_][]const u8{
        "#cancel",                   "button:disabled",      "li:not(.a, .b)",
        "#rooms:has(li)",            "a[href=\"/a b > c\"]", "p.a.b[c~=\"d\"]",
        "#a\\ b",                    "#a, .b ,p",            "li:not( .a )",
        "input:checked:not(:focus)", "[data-a=\"x + y\"]",   "a[href$=\"/x\"]",
    };
    for (alone) |selector| {
        errdefer std.debug.print("for: {s}\n", .{selector});
        try testing.expect(!around(selector));
    }
    const looks = [_][]const u8{
        "#rooms li",              "#rooms > li",    "a+b",             "a ~ b",
        "li:nth-child(2)",        "li:first-child", "li:LAST-of-type", "p:only-child",
        ":root.dark",             "ul:empty",       "li:not(.a .b)",   "#a:has(> p)",
        "p:is(:first-child, .b)", "a [b]",          "#a, #b li",       "p:lang(en)",
        "li:not(.a) b",           "p:dir(rtl)",     ":scope",          "a\tb",
    };
    for (looks) |selector| {
        errdefer std.debug.print("for: {s}\n", .{selector});
        try testing.expect(around(selector));
    }
}
