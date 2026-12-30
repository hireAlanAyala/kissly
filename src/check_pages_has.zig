//! The elements a `shows` or a `hides` of a written test looks for
//! (`check_has.zig` reads the line), asked of the pages' program and
//! held to what the line says.
//!
//!     shows button:disabled "Pay"
//!     hides #cancel
//!     shows 3 #rooms li
//!
//! One rule of what matches, wherever the line stands: what the page
//! hides never matches (`unseen` in `page_code.mjs`).
//!
//!   - Under `opens`, `clicks`, `types` and `sees`: the open page as it
//!     stands when the step has ended, its script run and every answer
//!     in it.
//!   - Under a request: what the answer holds, which nobody has open. A
//!     document whole; of an update, each piece of markup by itself, as
//!     nothing says here where a page would put it. No script of it runs.
//!     A selector that asks what stands around its element
//!     (`check_has.around`) cannot be answered by a piece: a `hides` or a
//!     count with one fails and says to open the page, and so does a
//!     `shows` that no piece answers.
//!
//! A question the program does not answer (too slow, the page too deep,
//! the program ended) is the step's failure, said once at its first such
//! line; the error goes no further, as the step is recorded by then.
//!
//! The engine is the pages' program's (`querySelectorAll` of jsdom), in
//! both. A second engine here, for the answers alone, would be a second
//! opinion of what matches. So a project whose tests open no page starts
//! that program for its first such line, once a run: 0.4 s measured, and
//! about a millisecond a question after it.
//!
//! The text an element holds is compared here, by the code that compares
//! a text alone (`check_page.zig`): the program gives each match as
//! markup, with what is hidden in it taken out and each field holding
//! what it holds now.
//!
//! What a line says:
//!
//!   - `shows S`: at least one element matches; with a text, at least one
//!     that matches says it.
//!   - `shows 3 S`: exactly so many match; with a text, exactly so many
//!     of them say it.
//!   - `hides S`: none matches; with a text, none that matches says it.

const std = @import("std");
const assert = std.debug.assert;

const check_failure = @import("check_failure.zig");
const check_has = @import("check_has.zig");
const check_page = @import("check_page.zig");
const check_pages = @import("check_pages.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");

const Failure = check_failure.Failure;
const PageLine = check_steps.PageLine;
const Runner = check_run.Runner;
const Word = check_steps.Word;

/// The most bytes of markup the matches of one step's lines hold
/// together. What it bounds: one answer of the pages' program, and the
/// text read from it. Why 4 MiB: a page is 128 KiB, and a selector that
/// matches an element and each thing around it gives the page once for
/// every level, so this is thirty of them. What an excess gets: the step
/// fails and says to name fewer. Who checks: the program, as it writes
/// (`find` in `page_code.mjs`).
const found_size_max = 4 * 1024 * 1024;

/// The most of what an element says that a failure shows, in bytes: a
/// line of a screen.
const said_shown_max = 80;

/// The most elements whose text a failure shows.
const said_elements_max = 3;

/// An id that begins with a digit, as an id may: the value a `$name`
/// has when a selector is asked before any test runs, written as every
/// value is (`check_has.value_write`).
const id_sample = "0123456789abcdef0123456789abcdef";

/// What the pages' program found for one selector (`find`).
const Found = struct {
    /// `invalid`: the engine does not read it. `too_much`: over
    /// `found_size_max`. `too_deep`: the page is nested deeper than the
    /// program follows.
    why: ?[]const u8 = null,
    /// The elements that match, and those among them a person does not
    /// see, which are not counted.
    count: u32 = 0,
    hidden: u32 = 0,
    /// How many pieces of markup an update holds; null for a page.
    pieces: ?u32 = null,
    /// Each match, when the line has a text.
    markup: []const []const u8 = &.{},
    /// The first matches, each at a glance.
    brief: []const []const u8 = &.{},
    near: ?Near = null,
    /// The ids the selector names that the page has not.
    ids: []const []const u8 = &.{},

    /// The selector without one of its parts, which matches.
    const Near = struct { without: []const u8, count: u32, brief: []const u8 };
};

/// Where a step's lines look.
pub const Where = union(enum) {
    /// The page this person has open.
    open: []const u8,
    /// A response nobody has open, head and body.
    answer: []const u8,
};

/// What was found for each line of a step that looks for an element.
pub const Asked = struct {
    /// One for each line of the step; of a text alone, unused.
    found: []const Found = &.{},
    /// Each line's selector with its values in the place of its `$names`.
    filled: []const []const u8 = &.{},
    /// Whether there is a program to ask.
    given: bool = true,
    /// Why the program gave no answer, when it gave none.
    unanswered: ?anyerror = null,
    lines: []const PageLine = &.{},

    /// Whether what the line at `at` says of its element holds; the
    /// failure when it does not. `page` is the step's page as a person
    /// reads it.
    pub fn failure(
        asked: *const Asked,
        runner: *Runner,
        at: usize,
        page: []const u8,
        index: u32,
    ) !?Failure {
        if (asked.unanswered) |err| return try unanswered_failure(runner, asked, at, err, index);
        return line_failure(runner, asked, at, page, index) catch |err| switch (err) {
            // An answer the program cannot have given.
            error.PagesFault => {
                runner.stopped = err;
                return try unanswered_failure(runner, asked, at, err, index);
            },
            else => return err,
        };
    }
};

/// Ask the pages' program for the elements of every line of `lines` that
/// looks for one: one question for them all. A step with no such line
/// asks nothing and starts nothing.
pub fn ask(runner: *Runner, where: Where, lines: []const PageLine) !Asked {
    return answered(runner, where, lines) catch |err| {
        // The step is recorded: an error from here would end the run
        // and not the test (`Runner.error_fail`).
        if (check_pages.error_words(err) == null) return err;
        runner.stopped = err;
        return .{ .unanswered = err, .lines = lines };
    };
}

fn answered(runner: *Runner, where: Where, lines: []const PageLine) !Asked {
    assert(lines.len <= check_steps.page_lines_max);
    const arena = runner.arena;
    var selectors: std.ArrayListUnmanaged([]const u8) = .empty;
    var texts: std.ArrayListUnmanaged(?[]const u8) = .empty;
    const filled = try arena.alloc([]const u8, lines.len);
    for (lines, filled) |*line, *selector| {
        selector.* = "";
        const has = line.has orelse continue;
        selector.* = try filled_of(runner, has.selector.text);
        try selectors.append(arena, selector.*);
        try texts.append(arena, if (line.text.len > 0) line.text else null);
    }
    if (selectors.items.len == 0) return .{};
    const session = if (runner.pages) |*session| session else {
        return .{ .given = false, .lines = lines };
    };
    const answer = switch (where) {
        .open => |person| try session.ask(runner, .{
            .do = "find",
            .person = person,
            .selectors = selectors.items,
            .texts = texts.items,
            .foundSizeMax = found_size_max,
        }),
        .answer => |response| answer: {
            const markup = try check_page.markup_of(arena, response);
            break :answer try session.ask(runner, .{
                .do = "find",
                .person = null,
                .document = if (markup == .document) try base64(arena, markup.document) else null,
                .pieces = if (markup == .pieces) try pieces_encoded(arena, markup.pieces) else null,
                .selectors = selectors.items,
                .texts = texts.items,
                .foundSizeMax = found_size_max,
            });
        },
    };
    const given = try found_read(arena, answer.result, selectors.items.len);
    const found = try arena.alloc(Found, lines.len);
    var next: usize = 0;
    for (lines, found) |*line, *one| {
        one.* = .{};
        if (line.has == null) continue;
        one.* = given[next];
        next += 1;
    }
    assert(next == given.len);
    return .{ .found = found, .filled = filled, .lines = lines };
}

/// A selector with each value in the place of its `$name`, written as
/// a value of where it stands (`check_has.value_write`).
fn filled_of(runner: *Runner, selector: []const u8) ![]const u8 {
    const arena = runner.arena;
    var filled: std.ArrayListUnmanaged(u8) = .empty;
    var pos: usize = 0;
    while (check_steps.name_next(selector, pos)) |name| {
        try filled.appendSlice(arena, selector[pos..name.start]);
        pos = name.end;
        // Refused when the line was read, where no value stands.
        const use = check_has.name_use(selector, name.start).?;
        const value = try runner.values.text_filled(selector[name.start..name.end]);
        try check_has.value_write(arena, &filled, use, value);
    }
    try filled.appendSlice(arena, selector[pos..]);
    return filled.items;
}

fn pieces_encoded(arena: std.mem.Allocator, pieces: []const []const u8) ![]const []const u8 {
    const encoded = try arena.alloc([]const u8, pieces.len);
    for (pieces, encoded) |piece, *text| text.* = try base64(arena, piece);
    return encoded;
}

fn base64(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const encoder = std.base64.standard.Encoder;
    const text = try arena.alloc(u8, encoder.calcSize(bytes.len));
    return encoder.encode(text, bytes);
}

/// The program's answer to `find`: one `Found` for each selector asked.
fn found_read(arena: std.mem.Allocator, result: ?std.json.Value, count: usize) ![]const Found {
    const Result = struct { found: []const Found = &.{} };
    const what = "no answer to a selector";
    const value = result orelse return check_pages.answer_fault(what);
    const read = std.json.parseFromValueLeaky(Result, arena, value, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return check_pages.answer_fault(what),
    };
    if (read.found.len != count) return check_pages.answer_fault(what);
    return read.found;
}

fn line_failure(
    runner: *Runner,
    asked: *const Asked,
    at: usize,
    page: []const u8,
    index: u32,
) !?Failure {
    const line = &asked.lines[at];
    const has = line.has.?;
    if (!asked.given) {
        const failure = try runner.fail(index, has.selector, "nothing here looks for an " ++
            "element", .{});
        return failure.noted("the program that answers a selector is started by `kissly " ++
            "check`, and this run was given none");
    }
    const found = &asked.found[at];
    if (found.why) |why| return try refused_failure(runner, asked, at, why, index);
    const arena = runner.arena;
    if (found.pieces) |pieces| {
        // A piece of a page cannot say what is around an element.
        const denies = line.kind == .hides or has.count != null or found.count == 0;
        if (denies and check_has.around(has.selector.text)) {
            var failure = try runner.fail(index, has.selector, "an update does not say " ++
                "what is around an element", .{});
            failure.page = page;
            return failure.noted(try std.fmt.allocPrint(arena, "its {d} {s} asked alone, " ++
                "with nothing around {s}. Open the page to ask of it", .{
                pieces,
                if (pieces == 1) "piece is" else "pieces are each",
                if (pieces == 1) "it" else "them",
            }));
        }
    }
    const texts = try arena.alloc([]const u8, found.markup.len);
    var saying: u32 = found.count;
    var said_first: ?usize = null;
    if (line.text.len > 0) {
        if (found.markup.len != found.count) {
            return check_pages.answer_fault("fewer elements than it counted");
        }
        saying = 0;
        for (found.markup, texts, 0..) |markup, *text, element| {
            text.* = try check_page.text_of(arena, try std.mem.concat(arena, u8, &.{
                "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n",
                markup,
            }));
            if (!try check_page.says(arena, text.*, line.text)) continue;
            saying += 1;
            if (said_first == null) said_first = element;
        }
    }
    const holds = switch (line.kind) {
        .shows => if (has.count) |count| saying == count else saying > 0,
        .hides => saying == 0,
    };
    if (holds) return null;
    const words = try words_of(arena, line, found, .{
        .saying = saying,
        .said_first = said_first,
        .texts = texts,
    });
    var failure = try runner.fail(index, words.at, "{s}", .{words.label});
    failure.note = words.note;
    failure.page = page;
    return failure;
}

/// A selector the program could not answer, at the step: one of a list,
/// or one that a value made no selector.
fn refused_failure(
    runner: *Runner,
    asked: *const Asked,
    at: usize,
    why: []const u8,
    index: u32,
) !Failure {
    const selector = asked.lines[at].has.?.selector;
    const filled = asked.filled[at];
    if (std.mem.eql(u8, why, "too_much")) {
        const failure = try runner.fail(index, selector, "the elements that match hold more " ++
            "than {d} MiB of markup together", .{found_size_max / (1024 * 1024)});
        return failure.noted("name fewer: the element by its `id`, or the innermost one that " ++
            "holds the text");
    }
    if (std.mem.eql(u8, why, "too_deep")) {
        const failure = try runner.fail(index, selector, "the page is nested too deep to " ++
            "look for an element in it", .{});
        return failure.noted("it is thousands of elements deep, one inside the other: more " ++
            "than a selector is followed");
    }
    if (!std.mem.eql(u8, why, "invalid")) {
        return check_pages.answer_fault("an answer to a selector that is none");
    }
    if (std.mem.eql(u8, filled, selector.text)) {
        const failure = try runner.fail(index, selector, "not a selector", .{});
        return failure.noted(help_selector);
    }
    // Written as a value, a `$name` breaks no selector but as nothing.
    const failure = try runner.fail(index, selector, "not a selector, with the values of " ++
        "its `$names`", .{});
    return failure.noted(try std.fmt.allocPrint(runner.arena, "it is then `{s}`: a value " ++
        "that is empty names nothing", .{filled}));
}

/// The step's failure when the program gave no answer: at the first
/// line that asked, in the words of what happened.
fn unanswered_failure(
    runner: *Runner,
    asked: *const Asked,
    at: usize,
    err: anyerror,
    index: u32,
) !Failure {
    const selector = asked.lines[at].has.?.selector;
    switch (err) {
        error.PageNeverAnswered => {
            const failure = try runner.fail(index, selector, "the page did not answer this " ++
                "selector in 30 seconds", .{});
            return failure.noted("it looks through everything inside everything on a deep " ++
                "page: name the element by its `id`");
        },
        error.PagesEnded => {
            const failure = try runner.fail(index, selector, "the program that runs the " ++
                "pages ended as it looked for this", .{});
            return failure.noted("what it said as it ended, if anything, is above. The " ++
                "next test starts it anew");
        },
        else => {
            const words = check_pages.error_words(err).?;
            const failure = try runner.fail(index, selector, "{s}", .{words.label});
            return failure.noted(words.note);
        },
    }
}

const help_selector = "write it as CSS takes it, as `document.querySelector` does: `#booking`, " ++
    "`button:disabled`, `a[href=\"/orders\"]`, `#rooms li`. A text the page says is in " ++
    "double quotes: `shows \"Lamp\"`";

const Said = struct {
    /// How many matches say the line's text; all of them when it has none.
    saying: u32,
    /// The first that says it.
    said_first: ?usize,
    /// What each match says, when the line has a text.
    texts: []const []const u8,
};

const Words = struct { at: Word, label: []const u8, note: ?[]const u8 };

/// The words of a `shows` whose selector matches nothing a person sees:
/// what matches is hidden, or nothing matches and the nearest thing is
/// said.
fn words_of_none(arena: std.mem.Allocator, at: Word, counted: bool, found: *const Found) !Words {
    assert(found.count == 0);
    if (found.hidden > 0) return .{
        .at = at,
        .label = if (found.hidden == 1)
            "the element that matches is hidden"
        else
            try std.fmt.allocPrint(arena, "the {d} elements that match are hidden", .{
                found.hidden,
            }),
        .note = try elements_note(arena, found.brief, 0, found.hidden),
    };
    return .{
        .at = at,
        .label = if (counted) "there is none" else "no element of the page matches",
        .note = try near_note(arena, found),
    };
}

/// A line that does not hold, in words: what was looked for is under the
/// caret, and what was there instead is said.
fn words_of(
    arena: std.mem.Allocator,
    line: *const PageLine,
    found: *const Found,
    said: Said,
) !Words {
    const has = line.has.?;
    const text_at = has.text_source orelse line.source;
    if (line.kind == .hides) {
        assert(said.saying > 0);
        if (line.text.len == 0) return .{
            .at = has.selector,
            .label = "the page has it",
            .note = try elements_note(arena, found.brief, 0, found.count),
        };
        return .{
            .at = text_at,
            .label = "an element that matches says it",
            .note = try elements_note(arena, found.brief, said.said_first.?, said.saying),
        };
    }
    // A count is what the line says, when it has one.
    const at = if (has.count != null) has.count_source orelse line.source else has.selector;
    if (found.count == 0) return words_of_none(arena, at, has.count != null, found);
    if (line.text.len == 0) {
        assert(has.count != null);
        return .{
            .at = at,
            .label = if (found.count == 1)
                "there is 1"
            else
                try std.fmt.allocPrint(arena, "there are {d}", .{found.count}),
            .note = null,
        };
    }
    if (said.saying > 0) {
        assert(has.count != null);
        return .{
            .at = at,
            .label = try std.fmt.allocPrint(arena, "{d} of the {d} that match say it", .{
                said.saying,
                found.count,
            }),
            .note = null,
        };
    }
    return .{
        .at = text_at,
        .label = if (found.count == 1)
            "the element that matches does not say it"
        else
            try std.fmt.allocPrint(arena, "none of the {d} elements that match says it", .{
                found.count,
            }),
        .note = try said_note(arena, said.texts),
    };
}

/// One element at a glance, and how many more there are.
fn elements_note(
    arena: std.mem.Allocator,
    brief: []const []const u8,
    first: usize,
    count: u32,
) !?[]const u8 {
    assert(count > 0);
    if (first >= brief.len) return null;
    if (count == 1) return brief[first];
    return try std.fmt.allocPrint(arena, "{s}, and {d} more", .{ brief[first], count - 1 });
}

/// What the matches say instead, the first few.
fn said_note(arena: std.mem.Allocator, texts: []const []const u8) ![]const u8 {
    assert(texts.len > 0);
    var note: std.ArrayListUnmanaged(u8) = .empty;
    const writer = note.writer(arena);
    try writer.writeAll(if (texts.len == 1) "it says: " else "they say:");
    for (texts[0..@min(texts.len, said_elements_max)]) |text| {
        if (texts.len > 1) try writer.writeAll("\n");
        const words = try check_page.spaces_one(arena, text);
        if (words.len == 0) {
            try writer.writeAll("(nothing)");
            continue;
        }
        // Cut between two characters.
        var end = @min(words.len, said_shown_max);
        while (end > 0 and end < words.len and words[end] & 0xc0 == 0x80) end -= 1;
        try writer.print("{s}{s}", .{ words[0..end], if (end < words.len) "..." else "" });
    }
    if (texts.len > said_elements_max) {
        try writer.print("\nand {d} more", .{texts.len - said_elements_max});
    }
    return note.items;
}

/// Nothing matches: the nearest thing that does, or what the selector
/// names that is not there.
fn near_note(arena: std.mem.Allocator, found: *const Found) !?[]const u8 {
    assert(found.count == 0);
    if (found.near) |near| {
        assert(near.count > 0);
        const more = if (near.count == 1) "" else try std.fmt.allocPrint(arena, ", and {d} " ++
            "more", .{near.count - 1});
        return try std.fmt.allocPrint(arena, "without `{s}` it matches {s}{s}", .{
            near.without, near.brief, more,
        });
    }
    if (found.pieces) |pieces| {
        return try std.fmt.allocPrint(arena, "the answer is an update: its {d} {s} asked " ++
            "alone. Open the page to ask of it", .{
            pieces, if (pieces == 1) "piece is" else "pieces are each",
        });
    }
    if (found.ids.len > 0) {
        return try std.fmt.allocPrint(arena, "the page has no `{s}`", .{found.ids[0]});
    }
    return null;
}

/// Before any test is played: refuse each selector of `steps` that the
/// engine of the pages' program does not read, its `$names` given an id
/// (`id_sample`). A list's lines are asked where they are played.
///
/// A program that cannot be asked refuses nothing here: the step that
/// needs it then fails, and says why.
pub fn refuse(
    arena: std.mem.Allocator,
    process: *check_pages.Process,
    steps: []const check_steps.Step,
    refusals: *check_refusal.Refusals,
) error{OutOfMemory}!void {
    var selectors: std.ArrayListUnmanaged([]const u8) = .empty;
    var places: std.ArrayListUnmanaged(Word) = .empty;
    for (steps) |*step| {
        if (step.played != null) continue;
        const page = switch (step.action) {
            .request => |*request| request.page,
            .page => |*on_page| on_page.page,
            else => continue,
        };
        for (page) |*line| {
            const has = line.has orelse continue;
            try selectors.append(arena, try sample_filled(arena, has.selector.text));
            try places.append(arena, has.selector);
        }
    }
    if (selectors.items.len == 0) return;
    const answer = process.ask(arena, .{ .do = "valid", .selectors = selectors.items }) catch |err|
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return,
        };
    const Result = struct { valid: []const bool = &.{} };
    const value = answer.result orelse return;
    const read = std.json.parseFromValueLeaky(Result, arena, value, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
    if (read.valid.len != places.items.len) return;
    for (read.valid, places.items) |valid, place| {
        if (valid) continue;
        refusals.add(.page_selector_refused, place, "not a selector", help_selector);
    }
}

fn sample_filled(arena: std.mem.Allocator, selector: []const u8) error{OutOfMemory}![]const u8 {
    var filled: std.ArrayListUnmanaged(u8) = .empty;
    var pos: usize = 0;
    while (check_steps.name_next(selector, pos)) |name| {
        try filled.appendSlice(arena, selector[pos..name.start]);
        const use = check_has.name_use(selector, name.start).?;
        try check_has.value_write(arena, &filled, use, id_sample);
        pos = name.end;
    }
    try filled.appendSlice(arena, selector[pos..]);
    return filled.items;
}

const testing = std.testing;

fn words_expect(
    label: []const u8,
    under: []const u8,
    note: ?[]const u8,
    text: []const u8,
    found: Found,
) !void {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    errdefer std.debug.print("for: {s}\n", .{text});
    var refusals: check_refusal.Refusals = .{};
    const read = (try check_steps.parse(arena, try std.mem.concat(arena, u8, &.{
        "test: a\nann GET /\n    -> a ok\n    shows li \"x\"\n    ", text, "\n",
    }), &refusals)).?;
    const line = &read.steps[0].action.request.page[1];
    const texts = try arena.alloc([]const u8, found.markup.len);
    var saying: u32 = found.count;
    var said_first: ?usize = null;
    if (line.text.len > 0) {
        saying = 0;
        for (found.markup, texts, 0..) |markup, *said, element| {
            said.* = markup;
            if (!try check_page.says(arena, markup, line.text)) continue;
            saying += 1;
            if (said_first == null) said_first = element;
        }
    }
    const words = try words_of(arena, line, &found, .{
        .saying = saying,
        .said_first = said_first,
        .texts = texts,
    });
    try testing.expectEqualStrings(label, words.label);
    try testing.expectEqualStrings(under, words.at.text);
    if (note) |expected| {
        try testing.expectEqualStrings(expected, words.note.?);
    } else {
        try testing.expect(words.note == null);
    }
}

test "has: a line that does not hold says what was there instead" {
    const pay = "<button id=\"pay\">Pay</button>";
    try words_expect("no element of the page matches", "button:disabled", "without " ++
        "`:disabled` it matches " ++ pay, "shows button:disabled \"Pay\"", .{
        .near = .{ .without = ":disabled", .count = 1, .brief = pay },
    });
    try words_expect("no element of the page matches", "#rooms li", "the page has no `#rooms`", //
        "shows #rooms li", .{ .ids = &.{"#rooms"} });
    try words_expect("no element of the page matches", "#a", null, "shows #a", .{});
    try words_expect("the element that matches is hidden", "#a", "<p id=\"a\" hidden>x</p>", //
        "shows #a \"x\"", .{ .hidden = 1, .brief = &.{"<p id=\"a\" hidden>x</p>"} });
    try words_expect("the 2 elements that match are hidden", "li", "<li hidden>, and 1 more", //
        "shows li", .{ .hidden = 2, .brief = &.{ "<li hidden>", "<li hidden>" } });
    try words_expect("the element that matches does not say it", "\"Cancelled\"", "it says: " ++
        "Status: Open", "shows #booking \"Cancelled\"", .{
        .count = 1,
        .markup = &.{"Status:\nOpen"},
    });
    try words_expect("none of the 4 elements that match says it", "\"Blue\"", "they say:\n" ++
        "Red\n(nothing)\n" ++ "a" ** said_shown_max ++ "...\nand 1 more", "shows li \"Blue\"", .{
        .count = 4,
        .markup = &.{ "Red", "", "a" ** (said_shown_max + 1), "Green" },
    });
    try words_expect("there are 2", "3", null, "shows 3 #rooms li", .{ .count = 2 });
    try words_expect("there is 1", "3", null, "shows 3 #rooms li", .{ .count = 1 });
    try words_expect("there is none", "3", "the page has no `#rooms`", "shows 3 #rooms li", .{
        .ids = &.{"#rooms"},
    });
    try words_expect("1 of the 3 that match say it", "2", null, "shows 2 li \"free\"", .{
        .count = 3,
        .markup = &.{ "free", "taken", "taken" },
    });
    try words_expect("none of the 2 elements that match says it", "\"free\"", "they say:\n" ++
        "taken\ntaken", "shows 2 li \"free\"", .{ .count = 2, .markup = &.{ "taken", "taken" } });
    try words_expect("the page has it", "#cancel", "<button id=\"cancel\">Cancel</button>", //
        "hides #cancel", .{ .count = 1, .brief = &.{"<button id=\"cancel\">Cancel</button>"} });
    try words_expect("the page has it", "li", "<li>a</li>, and 4 more", "hides li", .{
        .count = 5,
        .brief = &.{ "<li>a</li>", "<li>b</li>", "<li>c</li>" },
    });
    try words_expect("an element that matches says it", "\"b\"", "<li>b</li>", "hides li \"b\"", .{
        .count = 2,
        .markup = &.{ "a", "b" },
        .brief = &.{ "<li>a</li>", "<li>b</li>" },
    });
    try words_expect("no element of the page matches", "#rooms li", "the answer is an update: " ++
        "its 1 piece is asked alone. Open the page to ask of it", "shows #rooms li", .{
        .pieces = 1,
        .ids = &.{"#rooms"},
    });
}

test "has: a `$name` of a selector asked before a test runs is an id that begins with a digit" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    try testing.expectEqualStrings("#\\30 " ++ id_sample[1..], try sample_filled(arena, "#$a"));
    try testing.expectEqualStrings(
        "a[href$=\"/" ++ id_sample ++ "/" ++ id_sample ++ "\"]",
        try sample_filled(arena, "a[href$=\"/$a/$b_2\"]"),
    );
    try testing.expect(std.ascii.isDigit(id_sample[0]));
    try testing.expectEqual(@as(usize, 32), id_sample.len);
}
