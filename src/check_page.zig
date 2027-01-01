//! The text a person reads on a page, from the bytes the server sent:
//! what `shows` and `hides` of a written test look at
//! (`docs/internal/decision-test-format.md`).
//!
//! Not the bytes themselves. `shows "Tom & Jerry"` would not find
//! `Tom &amp; Jerry` in them, and a `hides` of it would pass on the page
//! that says it: a test that proves the opposite of what it reads.
//!
//! What is read, of an answer of the browser's engine (`kissly.zig`) or
//! of a whole document:
//!
//!   - the text between the tags, its character references decoded. A
//!     tag inside a sentence (`<b>`, `<a>`, `<span>`: `tags_inline`) is
//!     nothing; every other begins a new line;
//!   - the attributes a browser shows or a screen reader says: `alt`,
//!     `title`, `placeholder`, `aria-label`, and an `<input>`'s `value`;
//!   - the markup an answer places on the page (`page.append` and its
//!     like), as a page's own;
//!   - what a script call and a signal are given, their texts unquoted: a
//!     page often says a thing through them.
//!
//! What is not: scripts, styles, templates, comments and every other
//! attribute. Nothing here knows what CSS or a script hides: a text in
//! an element that is not displayed is read, so a `hides` errs to a
//! failure a developer sees, never to a pass.
//!
//! It is not a browser's parser, and refuses nothing: any bytes give
//! some text. A project's page may be broken markup, and what a test
//! then sees is close to what a person would.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const parse_bytes = @import("dte/parse.zig");
const sim_project = @import("sim_project.zig");

/// The text of the page `response` holds, head and body: its lines, each
/// with one space between its words and none empty. A response with no
/// body has none.
pub fn text_of(arena: std.mem.Allocator, response: []const u8) error{OutOfMemory}![]const u8 {
    const end = std.mem.indexOf(u8, response, "\r\n\r\n") orelse return "";
    const head = response[0 .. end + "\r\n".len];
    const body = response[end + "\r\n\r\n".len ..];
    var page: Page = .{ .arena = arena };
    const content_type = sim_project.header_value(head, "Content-Type") orelse "";
    if (std.mem.startsWith(u8, content_type, "text/event-stream")) {
        try page.event_read(body);
    } else {
        try page.markup_read(body);
    }
    page.line_end();
    return page.text.items;
}

/// The markup `response` holds, for a selector to be asked of it
/// (`check_pages_has.zig`): a document whole, or each item of markup of
/// an answer of the browser's engine by itself, as `text_of` reads them.
pub const Markup = union(enum) {
    document: []const u8,
    pieces: []const []const u8,
};

pub fn markup_of(arena: std.mem.Allocator, response: []const u8) error{OutOfMemory}!Markup {
    const end = std.mem.indexOf(u8, response, "\r\n\r\n") orelse return .{ .document = "" };
    const head = response[0 .. end + "\r\n".len];
    const body = response[end + "\r\n\r\n".len ..];
    const content_type = sim_project.header_value(head, "Content-Type") orelse "";
    if (!std.mem.startsWith(u8, content_type, "text/event-stream")) return .{ .document = body };

    // As `event_read`: an `html` line and a placement's begin an item of
    // markup, a `+` line goes on with it, and any other line ends it.
    var pieces: std.ArrayListUnmanaged([]const u8) = .empty;
    var markup: std.ArrayListUnmanaged(u8) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        const data_prefix = "data: ";
        if (!std.mem.startsWith(u8, line, data_prefix)) continue;
        const data = line[data_prefix.len..];
        const kind_end = std.mem.indexOfScalar(u8, data, ' ') orelse data.len;
        const kind = data[0..kind_end];
        const rest = data[@min(kind_end + 1, data.len)..];
        if (std.mem.eql(u8, kind, "+")) {
            if (markup.items.len > 0) try markup.append(arena, '\n');
            try markup.appendSlice(arena, rest);
            continue;
        }
        if (markup.items.len > 0) try pieces.append(arena, try markup.toOwnedSlice(arena));
        if (std.mem.eql(u8, kind, "html")) try markup.appendSlice(arena, rest);
    }
    if (markup.items.len > 0) try pieces.append(arena, try markup.toOwnedSlice(arena));
    return .{ .pieces = pieces.items };
}

/// Whether the page's text says `words`: anywhere in it, with one space
/// for each run of spaces and line breaks in both.
pub fn says(arena: std.mem.Allocator, text: []const u8, words: []const u8) error{OutOfMemory}!bool {
    const sought = try spaces_one(arena, words);
    assert(sought.len > 0);
    return find(text, sought) != null;
}

/// `words` with one space for each run of white space, and none at its
/// ends.
pub fn spaces_one(arena: std.mem.Allocator, words: []const u8) error{OutOfMemory}![]const u8 {
    var parts = std.mem.tokenizeAny(u8, words, " \t\r\n");
    var list: std.ArrayListUnmanaged(u8) = .empty;
    while (parts.next()) |part| {
        if (list.items.len > 0) try list.append(arena, ' ');
        try list.appendSlice(arena, part);
    }
    return list.items;
}

/// Where a page's text says `sought` (`spaces_one`): a line's end is a
/// space.
pub fn find(text: []const u8, sought: []const u8) ?usize {
    assert(sought.len > 0);
    if (text.len < sought.len) return null;
    for (0..text.len - sought.len + 1) |at| {
        for (text[at..][0..sought.len], sought) |byte, expected| {
            const read = if (byte == '\n') ' ' else byte;
            if (read != expected) break;
        } else return at;
    }
    return null;
}

/// The tags that stand inside a sentence: `<b>Lamp</b>s` is read
/// `Lamps`. The HTML standard's text-level elements, but `br`, which
/// ends a line.
const tags_inline = [_][]const u8{
    "a",    "abbr", "b",   "bdi",  "bdo", "cite", "code", "data",  "del",  "dfn",    "em",  "font",
    "i",    "ins",  "kbd", "mark", "q",   "s",    "samp", "small", "span", "strong", "sub", "sup",
    "time", "u",    "var", "wbr",
};

/// The elements whose content no person reads.
const tags_unread = [_][]const u8{ "script", "style", "template" };

const attributes_read = [_][]const u8{ "alt", "title", "placeholder", "aria-label" };

/// The kinds of `<input>` whose value is not shown.
const inputs_unread = [_][]const u8{ "hidden", "password", "checkbox", "radio" };

const Page = struct {
    arena: std.mem.Allocator,
    text: std.ArrayListUnmanaged(u8) = .empty,
    /// White space was read since the last character: one space before
    /// the next, on a line that has begun.
    space: bool = false,

    const Error = error{OutOfMemory};

    // --- Text ---

    fn line_end(page: *Page) void {
        page.space = false;
    }

    /// The next character begins a new line, unless one is empty now.
    fn line_begin(page: *Page) Error!void {
        page.space = false;
        const text = page.text.items;
        if (text.len == 0 or text[text.len - 1] == '\n') return;
        try page.text.append(page.arena, '\n');
    }

    fn byte_add(page: *Page, byte: u8) Error!void {
        switch (byte) {
            ' ', '\t', '\r', '\n' => page.space = true,
            else => {
                const text = page.text.items;
                const begun = text.len > 0 and text[text.len - 1] != '\n';
                if (page.space and begun) try page.text.append(page.arena, ' ');
                page.space = false;
                try page.text.append(page.arena, byte);
            },
        }
    }

    /// Text as HTML writes it: its character references decoded.
    fn html_text_add(page: *Page, text: []const u8) Error!void {
        var pos: usize = 0;
        while (pos < text.len) {
            if (text[pos] == '&') {
                if (reference_read(text[pos..])) |reference| {
                    if (reference.character == nbsp) {
                        page.space = true;
                    } else {
                        var bytes: [4]u8 = undefined;
                        const len = std.unicode.utf8Encode(reference.character, &bytes) catch 0;
                        for (bytes[0..len]) |byte| try page.byte_add(byte);
                    }
                    pos += reference.size;
                    continue;
                }
            }
            if (std.mem.startsWith(u8, text[pos..], "\u{a0}")) {
                page.space = true;
                pos += "\u{a0}".len;
                continue;
            }
            try page.byte_add(text[pos]);
            pos += 1;
        }
    }

    // --- Markup ---

    fn markup_read(page: *Page, markup: []const u8) Error!void {
        var pos: usize = 0;
        while (std.mem.indexOfScalarPos(u8, markup, pos, '<')) |at| {
            assert(at >= pos);
            if (std.mem.startsWith(u8, markup[at..], "<!--")) {
                try page.html_text_add(markup[pos..at]);
                const end = std.mem.indexOfPos(u8, markup, at + "<!--".len, "-->") orelse return;
                pos = end + "-->".len;
                continue;
            }
            const tag = Tag.read(markup, at) orelse {
                // A `<` that begins no tag is text.
                try page.html_text_add(markup[pos .. at + 1]);
                pos = at + 1;
                continue;
            };
            try page.html_text_add(markup[pos..at]);
            pos = tag.end;
            if (!one_of(tag.name, &tags_inline)) try page.line_begin();
            if (tag.closes) continue;
            try page.attributes_add(&tag);
            if (one_of(tag.name, &tags_unread)) pos = content_end(markup, pos, tag.name);
        }
        try page.html_text_add(markup[pos..]);
    }

    fn attributes_add(page: *Page, tag: *const Tag) Error!void {
        const is_input = std.ascii.eqlIgnoreCase(tag.name, "input");
        const kind = if (is_input) tag.attribute("type") orelse "text" else "";
        var attributes = tag.attributes();
        while (attributes.next()) |attribute| {
            const value_shown = is_input and std.ascii.eqlIgnoreCase(attribute.name, "value") and
                !one_of(kind, &inputs_unread);
            if (!value_shown and !one_of(attribute.name, &attributes_read)) continue;
            if (std.mem.trim(u8, attribute.value, " \t\r\n").len == 0) continue;
            // Not part of the sentence it stands in: a line of its own.
            try page.line_begin();
            try page.html_text_add(attribute.value);
            try page.line_begin();
        }
    }

    // --- The engine's answers (`kissly.zig`, `event_write`) ---

    /// The items of an event, one after the other: each `data:` line
    /// begins one or, with `+`, goes on with its markup.
    fn event_read(page: *Page, event: []const u8) Error!void {
        var markup: std.ArrayListUnmanaged(u8) = .empty;
        var lines = std.mem.splitScalar(u8, event, '\n');
        while (lines.next()) |line| {
            const data_prefix = "data: ";
            if (!std.mem.startsWith(u8, line, data_prefix)) continue;
            const data = line[data_prefix.len..];
            const kind_end = std.mem.indexOfScalar(u8, data, ' ') orelse data.len;
            const kind = data[0..kind_end];
            const rest = data[@min(kind_end + 1, data.len)..];
            if (std.mem.eql(u8, kind, "+")) {
                if (markup.items.len > 0) try markup.append(page.arena, '\n');
                try markup.appendSlice(page.arena, rest);
                continue;
            }
            try page.markup_item_add(&markup);
            if (std.mem.eql(u8, kind, "html")) {
                try markup.appendSlice(page.arena, rest);
            } else if (std.mem.eql(u8, kind, "js") or std.mem.eql(u8, kind, "signals")) {
                try page.line_begin();
                try page.script_item_add(rest);
                try page.line_begin();
            }
            // `at` is the stamp. A placement's or a removal's line is a
            // selector, which is not on the page.
        }
        try page.markup_item_add(&markup);
    }

    fn markup_item_add(page: *Page, markup: *std.ArrayListUnmanaged(u8)) Error!void {
        if (markup.items.len == 0) return;
        try page.line_begin();
        try page.markup_read(markup.items);
        try page.line_begin();
        markup.clearRetainingCapacity();
    }

    /// A script call or signals: one line of JSON, or a name and its
    /// arguments. Its texts are read without their quotes, each a word
    /// or more; what is around them is as it was written.
    fn script_item_add(page: *Page, item: []const u8) Error!void {
        var pos: usize = 0;
        while (std.mem.indexOfScalarPos(u8, item, pos, '"')) |quote| {
            const string = parse_bytes.json_string_bounds(item, quote) orelse break;
            for (item[pos..quote]) |byte| try page.byte_add(byte);
            page.space = true;
            const quoted = item[quote .. string.end + 1];
            const parsed = std.json.parseFromSliceLeaky([]const u8, page.arena, quoted, .{});
            const text = parsed catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => quoted,
            };
            for (text) |byte| try page.byte_add(byte);
            page.space = true;
            pos = string.end + 1;
        }
        for (item[pos..]) |byte| try page.byte_add(byte);
    }
};

const Tag = struct {
    name: []const u8,
    closes: bool,
    /// What stands between its name and its `>`.
    rest: []const u8,
    /// Past its `>`, or the markup's end when it has none.
    end: usize,

    /// The tag that begins at `at`, a `<`; null when it is text.
    fn read(markup: []const u8, at: usize) ?Tag {
        assert(markup[at] == '<');
        var pos = at + 1;
        if (pos == markup.len) return null;
        const closes = markup[pos] == '/';
        if (closes) pos += 1;
        const declares = !closes and (markup[pos] == '!' or markup[pos] == '?');
        if (declares) pos += 1;
        const name_start = pos;
        while (pos < markup.len and !name_ends(markup[pos])) pos += 1;
        const name = markup[name_start..pos];
        if (!declares and (name.len == 0 or !std.ascii.isAlphabetic(name[0]))) return null;
        const rest_start = pos;
        // A `>` inside a quoted value ends nothing.
        var quote: ?u8 = null;
        while (pos < markup.len) : (pos += 1) {
            const byte = markup[pos];
            if (quote) |open| {
                if (byte == open) quote = null;
            } else switch (byte) {
                '>' => break,
                '"', '\'' => if (!declares) {
                    quote = byte;
                },
                else => {},
            }
        }
        return .{
            .name = name,
            .closes = closes,
            .rest = markup[rest_start..pos],
            .end = @min(pos + 1, markup.len),
        };
    }

    fn name_ends(byte: u8) bool {
        return switch (byte) {
            ' ', '\t', '\r', '\n', '/', '>' => true,
            else => false,
        };
    }

    fn attributes(tag: *const Tag) Attributes {
        return .{ .bytes = tag.rest };
    }

    fn attribute(tag: *const Tag, name: []const u8) ?[]const u8 {
        var all = tag.attributes();
        while (all.next()) |found| {
            if (std.ascii.eqlIgnoreCase(found.name, name)) return found.value;
        }
        return null;
    }
};

const Attributes = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn next(attributes: *Attributes) ?struct { name: []const u8, value: []const u8 } {
        const bytes = attributes.bytes;
        const start = std.mem.indexOfNonePos(u8, bytes, attributes.pos, " \t\r\n/") orelse
            return null;
        const name_end = std.mem.indexOfAnyPos(u8, bytes, start + 1, " \t\r\n/=") orelse bytes.len;
        const name = bytes[start..name_end];
        const equals = std.mem.indexOfNonePos(u8, bytes, name_end, " \t\r\n") orelse bytes.len;
        attributes.pos = name_end;
        if (equals == bytes.len or bytes[equals] != '=') return .{ .name = name, .value = "" };
        const value = std.mem.indexOfNonePos(u8, bytes, equals + 1, " \t\r\n") orelse {
            attributes.pos = bytes.len;
            return .{ .name = name, .value = "" };
        };
        if (bytes[value] == '"' or bytes[value] == '\'') {
            const end = std.mem.indexOfScalarPos(u8, bytes, value + 1, bytes[value]) orelse
                bytes.len;
            attributes.pos = @min(end + 1, bytes.len);
            return .{ .name = name, .value = bytes[value + 1 .. end] };
        }
        const end = std.mem.indexOfAnyPos(u8, bytes, value, " \t\r\n") orelse bytes.len;
        attributes.pos = end;
        return .{ .name = name, .value = bytes[value..end] };
    }
};

fn one_of(name: []const u8, names: []const []const u8) bool {
    for (names) |known| if (std.ascii.eqlIgnoreCase(known, name)) return true;
    return false;
}

/// Where the content of `<name>` that begins at `start` ends: at its
/// closing tag, or the markup's end.
fn content_end(markup: []const u8, start: usize, name: []const u8) usize {
    var pos = start;
    while (std.mem.indexOfPos(u8, markup, pos, "</")) |at| {
        const tag = Tag.read(markup, at);
        if (tag != null and std.ascii.eqlIgnoreCase(tag.?.name, name)) return at;
        pos = at + "</".len;
    }
    return markup.len;
}

const nbsp = 0xa0;

/// The references a person writes by name. Another name is left as it is
/// written: a test then shows it.
const references = [_]struct { []const u8, u21 }{
    .{ "amp", '&' },      .{ "lt", '<' },        .{ "gt", '>' },       .{ "quot", '"' },
    .{ "apos", '\'' },    .{ "nbsp", nbsp },     .{ "copy", 0xa9 },    .{ "reg", 0xae },
    .{ "deg", 0xb0 },     .{ "middot", 0xb7 },   .{ "times", 0xd7 },   .{ "laquo", 0xab },
    .{ "raquo", 0xbb },   .{ "pound", 0xa3 },    .{ "yen", 0xa5 },     .{ "cent", 0xa2 },
    .{ "euro", 0x20ac },  .{ "hellip", 0x2026 }, .{ "ndash", 0x2013 }, .{ "mdash", 0x2014 },
    .{ "lsquo", 0x2018 }, .{ "rsquo", 0x2019 },  .{ "ldquo", 0x201c }, .{ "rdquo", 0x201d },
    .{ "bull", 0x2022 },  .{ "trade", 0x2122 },  .{ "larr", 0x2190 },  .{ "rarr", 0x2192 },
};

/// The most bytes of a reference, `&` to `;`: `&#x10ffff;`, and some
/// zeros.
const reference_size_max = 16;

fn reference_read(text: []const u8) ?struct { character: u21, size: usize } {
    assert(text[0] == '&');
    const shown = text[0..@min(text.len, reference_size_max)];
    const end = std.mem.indexOfScalar(u8, shown, ';') orelse return null;
    const name = text[1..end];
    const size = end + 1;
    if (name.len < 2) return null;
    if (name[0] != '#') {
        for (references) |known| {
            if (std.mem.eql(u8, known[0], name)) return .{ .character = known[1], .size = size };
        }
        return null;
    }
    const hex = name[1] == 'x' or name[1] == 'X';
    const digits = name[if (hex) 2 else 1..];
    const character = std.fmt.parseInt(u21, digits, if (hex) 16 else 10) catch return null;
    if (character == 0 or !std.unicode.utf8ValidCodepoint(character)) return null;
    return .{ .character = character, .size = size };
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const document_head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n";
const event_head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n" ++
    "event: answer\ndata: at 00 00\n";

fn text_expect(expected: []const u8, response: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    try testing.expectEqualStrings(expected, try text_of(arena.allocator(), response));
}

test "page text: what a person reads of a document" {
    const cases = [_][2][]const u8{
        .{ "<div class=\"error\">Order not found</div>", "Order not found\n" },
        .{ "<p>Two <b>lamp</b>s\n   left</p>", "Two lamps left\n" },
        .{ "<ul><li>Lamp<li>Desk</ul>", "Lamp\nDesk\n" },
        .{ "<td>Lamp</td><td>19.99</td>", "Lamp\n19.99\n" },
        .{ "Tom &amp; Jerry&#39;s &#x20ac;5&nbsp;&nbsp;off", "Tom & Jerry's €5 off" },
        .{ "a &unknown; &amp b & c", "a &unknown; &amp b & c" },
        .{ "1 < 2 and 3 <4", "1 < 2 and 3 <4" },
        .{ "a<br>b<br/>c", "a\nb\nc" },
        .{ "<!DOCTYPE html><title>Shop</title><!-- <p>no</p> -->Hi", "Shop\nHi" },
        .{ "<script>say(\"<p>no</p>\")</script><style>p{}</style>yes", "yes" },
        .{ "<template><p>no</p></template>yes", "yes" },
        .{ "<script>never closed", "" },
        .{ "", "" },
    };
    for (cases) |case| {
        var buffer: [512]u8 = undefined;
        const response = try std.fmt.bufPrint(&buffer, "{s}{s}", .{ document_head, case[0] });
        try text_expect(case[1], response);
    }
    try text_expect("", "HTTP/1.1 200 OK\r\n");
}

test "page markup: a document whole, an answer's items of markup each by itself" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const document = try markup_of(arena, document_head ++ "<ul id=a>\n<li>b</ul>");
    try testing.expectEqualStrings("<ul id=a>\n<li>b</ul>", document.document);
    try testing.expectEqualStrings("", (try markup_of(arena, "HTTP/1.1 204 No")).document);

    const event = try markup_of(arena, event_head ++
        "data: html <p id=a>\ndata: + one</p>\ndata: html <p>two</p>\n" ++
        "data: signals {\"a\": \"<p>no</p>\"}\ndata: append #list\ndata: + <li>three\n" ++
        "data: + </li>\ndata: remove #row-7\ndata: js say(\"<b>\")\n\n");
    try testing.expectEqual(@as(usize, 3), event.pieces.len);
    try testing.expectEqualStrings("<p id=a>\none</p>", event.pieces[0]);
    try testing.expectEqualStrings("<p>two</p>", event.pieces[1]);
    try testing.expectEqualStrings("<li>three\n</li>", event.pieces[2]);
    // Every text the pieces hold is one `text_of` reads.
    const text = try text_of(arena, event_head ++ "data: html <p id=a>\ndata: + one</p>\n\n");
    try testing.expect(try says(arena, text, "one"));
    try testing.expectEqual(@as(usize, 0), (try markup_of(arena, event_head ++ "\n")).pieces.len);
}

test "page text: the attributes a browser shows, and no other" {
    try text_expect("Name\nLamp\nA lamp\nBuy\n", document_head ++
        "<input placeholder='Name' value=Lamp class=\"no\" data-to=no>" ++
        "<img alt=\"A lamp\" src=\"no.png\"><button aria-label=\"Buy\" title=\"\"></button>");
    try text_expect("", document_head ++
        "<input type=\"hidden\" value=\"no\"><input value=no type=checkbox>");
    // A `>` in a value ends no tag.
    try text_expect("a > b\nc", document_head ++ "<i title=\"a > b\">c</i>");
}

test "page text: the engine's answer, its items one after the other" {
    try text_expect("Lamp\n5\nleft\nToast( Added \" to cart , 3);\n{ total :12}\n", event_head ++
        "data: html <p>Lamp</p>\ndata: +\n" ++
        "data: append #cart li\ndata: + <li>5<br>\ndata: + left</li>\n" ++
        "data: remove #empty\ndata: js Toast(\"Added \\\" to cart\", 3);\n" ++
        "data: signals {\"total\":12}\n\n");
}

test "page text: a text is sought with one space for each run" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const text = "Lamp\n19.99 each\n";
    for ([_][]const u8{ "Lamp", "Lamp 19.99", " 19.99  each ", "each" }) |words| {
        try testing.expect(try says(arena.allocator(), text, words));
    }
    for ([_][]const u8{ "lamp", "Lamp19.99", "each lamp", "each x" }) |words| {
        try testing.expect(!try says(arena.allocator(), text, words));
    }
}

test "page text: any bytes give a text, its spaces single" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    var prng = stdx.PRNG.from_seed_testing();
    const pieces = [_][]const u8{
        "<",   ">",     "</",     "<!--",         "-->",    "\"",       "'",
        "&",   "&#",    ";",      "=",            "<p>",    "<script>", "x",
        " ",   "\n",    "/",      "\\",           "\u{a0}", "\xff",     "+ ",
        "js ", "html ", "data: ", "<input value",
    };
    for (0..2_000) |_| {
        _ = arena.reset(.retain_capacity);
        var bytes: std.ArrayListUnmanaged(u8) = .empty;
        try bytes.appendSlice(arena.allocator(), if (prng.boolean()) document_head else event_head);
        for (0..prng.int_inclusive(u32, 24)) |_| {
            try bytes.appendSlice(arena.allocator(), pieces[prng.index(pieces)]);
        }
        const text = try text_of(arena.allocator(), bytes.items);
        try testing.expect(text.len <= bytes.items.len * 2);
        for ([_][]const u8{ "  ", "\n\n", "\n ", "\t", "\r" }) |never| {
            try testing.expect(std.mem.indexOf(u8, text, never) == null);
        }
    }
}
