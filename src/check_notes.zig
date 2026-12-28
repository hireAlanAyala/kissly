//! What `tiger-web check` says of tests that passed and may prove less
//! than they state. Three slips pass in silence otherwise:
//!
//!   - a `hides` whose text no page of any test says: misspelt, it holds
//!     whatever the page says;
//!   - a field of a request's data that was only ever refused: misspelt,
//!     the action refuses it for being missing, which is what the test
//!     expects of its value;
//!   - a `$name` written once that is a letter from another of its test:
//!     misspelt, it is a new id, and `not_found` is no surprise.
//!
//! Each may be meant, so none fails a run: a note is one line, after the
//! tests, and shown only when all passed. The pages and the requests of
//! every test count for every other: a page that says "Sold out" in one
//! test shows that the `hides` of it in another is spelled right.

const std = @import("std");
const assert = std.debug.assert;
const build_diagnostic = @import("build_diagnostic.zig");
const check_failure = @import("check_failure.zig");
const check_lists = @import("check_lists.zig");
const check_page = @import("check_page.zig");
const check_steps = @import("check_steps.zig");
const check_refusal = @import("check_refusal.zig");
const checksum = @import("framework/checksum.zig").checksum;
const stdx = @import("stdx");

const Word = check_steps.Word;

/// The most notes shown: more is a screen that is not read. The others
/// are counted.
const notes_shown_max = 20;

/// The status an action answers when it did what was asked (`ok`): the
/// one that says each field was read.
const status_ok = "ok";

/// A test's file, read and found right.
pub const File = struct { path: []const u8, content: []const u8, written: check_steps.Test };

/// A part of a file: a test's, or a list's that a test plays.
const Place = struct {
    path: []const u8,
    content: []const u8,
    word: Word,

    fn of(file: *const File, step: *const check_steps.Step, word: Word) Place {
        if (step.played) |played| {
            return .{ .path = played.path, .content = played.content, .word = word };
        }
        return .{ .path = file.path, .content = file.content, .word = word };
    }
};

pub const Notes = struct {
    /// The run's: what is noted outlives each test.
    arena: std.mem.Allocator,
    /// By its text, one single `hides` for each: those no page said yet.
    hides: std.StringArrayHashMapUnmanaged(Place) = .empty,
    /// The pages looked at: tests open the same ones again and again.
    pages: std.AutoHashMapUnmanaged(u128, void) = .empty,
    /// By `<action> <field>`: those sent, at any depth of the data.
    fields: std.StringArrayHashMapUnmanaged(Field) = .empty,

    /// By action, those sent data: where first, and whether one answered
    /// `ok`.
    actions: std.StringArrayHashMapUnmanaged(Sent) = .empty,

    const Sent = struct { place: Place, taken: bool };
    const Field = struct { action: []const u8, name: []const u8, sent: Sent };

    /// Every test's `hides`, before the first is played.
    pub fn file_add(notes: *Notes, file: *const File) !void {
        for (file.written.steps) |*step| {
            if (step.action != .request) continue;
            for (step.action.request.page) |*line| {
                if (line.kind != .hides) continue;
                const entry = try notes.hides.getOrPut(notes.arena, line.text);
                if (!entry.found_existing) {
                    entry.value_ptr.* = Place.of(file, step, line.source);
                }
            }
        }
    }

    /// A test that passed. `scratch` is the test's own memory.
    pub fn test_passed(
        notes: *Notes,
        scratch: std.mem.Allocator,
        file: *const File,
        steps: []const check_failure.StepRun,
    ) !void {
        assert(steps.len == file.written.steps.len);
        for (file.written.steps, steps) |*step, *run| {
            if (step.action == .page) try notes.page_said(scratch, run.page.?);
            if (step.action != .request) continue;
            const request = &step.action.request;
            try notes.page_said(scratch, run.page.?);
            if (request.body) |body| try notes.fields_sent(file, step, body);
        }
    }

    fn page_said(notes: *Notes, scratch: std.mem.Allocator, page: []const u8) !void {
        const seen = try notes.pages.getOrPut(notes.arena, checksum(page));
        if (seen.found_existing) return;
        var index = notes.hides.count();
        while (index > 0) {
            index -= 1;
            if (!try check_page.says(scratch, page, notes.hides.keys()[index])) continue;
            notes.hides.orderedRemoveAt(index);
        }
    }

    fn fields_sent(
        notes: *Notes,
        file: *const File,
        step: *const check_steps.Step,
        body: Word,
    ) !void {
        const request = &step.action.request;
        const action = request.expected.action.text;
        const taken = std.mem.eql(u8, request.expected.status.text, status_ok);
        const sent = try notes.actions.getOrPut(notes.arena, action);
        if (!sent.found_existing) sent.value_ptr.* = .{
            .place = Place.of(file, step, request.expected.action),
            .taken = false,
        };
        if (taken) sent.value_ptr.taken = true;
        var texts: check_steps.DataTexts = .{ .data = body.text };
        while (texts.next()) |found| {
            if (!found.is_key) continue;
            const key = try std.fmt.allocPrint(notes.arena, "{s} {s}", .{ action, found.text });
            const entry = try notes.fields.getOrPut(notes.arena, key);
            if (!entry.found_existing) entry.value_ptr.* = .{
                .action = action,
                .name = found.text,
                .sent = .{
                    .place = Place.of(file, step, body.part(found.start, found.end)),
                    .taken = false,
                },
            };
            if (taken) entry.value_ptr.sent.taken = true;
        }
    }

    /// `lists_unplayed`: those no test plays.
    pub fn write(
        notes: *const Notes,
        writer: anytype,
        files: []const File,
        lists_unplayed: []const *const check_lists.List,
    ) !void {
        var out: OutType(@TypeOf(writer)) = .{ .writer = writer };
        for (notes.hides.values()) |place| {
            if (!try out.begin(place)) continue;
            try writer.writeAll("no page of any test says ");
            try build_diagnostic.printable_write(writer, place.word.text, words_shown_max);
            try writer.writeAll(", so this `hides` would hold with a letter wrong: a test whose " ++
                "page `shows` it settles that\n");
        }
        for (notes.fields.values()) |*field| {
            // One line for the action, and not one for each field.
            if (field.sent.taken or !notes.actions.get(field.action).?.taken) continue;
            if (!try out.begin(field.sent.place)) continue;
            try writer.print("`{s}` never answered `ok` to a request with \"", .{field.action});
            try build_diagnostic.printable_write(writer, field.name, words_shown_max);
            try writer.writeAll("\": misspelt, it would be refused too\n");
        }
        for (notes.actions.keys(), notes.actions.values()) |action, sent| {
            if (sent.taken or !try out.begin(sent.place)) continue;
            try writer.print("`{s}` never answered `ok`: whatever is wrong with its data, it " ++
                "is refused\n", .{action});
        }
        for (files) |*file| try names_note(&out, file);
        for (lists_unplayed) |list| {
            const word = list.written.?.name;
            const place: Place = .{ .path = list.path, .content = list.content, .word = word };
            if (!try out.begin(place)) continue;
            try writer.print("no test plays `{s}`: `ann plays {s}` does, and a list nobody " ++
                "needs is deleted\n", .{ list.name, list.name });
        }
        if (out.count > notes_shown_max) {
            try writer.print("note: {d} more\n", .{out.count - notes_shown_max});
        }
    }
};

const words_shown_max = 80;

fn OutType(comptime Writer: type) type {
    return struct {
        writer: Writer,
        count: u32 = 0,

        /// Whether the note about this place is shown; its beginning is
        /// then written.
        fn begin(out: *@This(), place: Place) !bool {
            out.count += 1;
            if (out.count > notes_shown_max) return false;
            const line = build_diagnostic.location(place.content, place.word.at).line;
            try out.writer.print("note: {s}:{d}: ", .{ place.path, line });
            return true;
        }
    };
}

/// The names of a test that are written once, beside one like it.
fn names_note(out: anytype, file: *const File) !void {
    const Used = struct { text: []const u8, at: u32, slip: bool };
    var names: stdx.BoundedArrayType(Used, check_steps.names_max) = .{};
    for (file.written.steps) |*step| {
        // A list's own are not written in the file read below.
        if (step.played != null) continue;
        const name = step.action.name_given() orelse continue;
        names.push(.{ .text = name.text, .at = name.at, .slip = false });
    }
    var pos: usize = file.written.name.at + file.written.name.text.len;
    while (check_steps.name_next(file.content, pos)) |found| {
        pos = found.end;
        const text = file.content[found.start + 1 .. found.end];
        const known = for (names.slice()) |*name| {
            if (std.mem.eql(u8, name.text, text)) break name;
        } else null;
        if (known) |name| {
            name.slip = false;
        } else if (!names.full()) {
            names.push(.{ .text = text, .at = @intCast(found.start), .slip = true });
        }
    }
    for (names.const_slice(), 0..) |*name, index| {
        if (!name.slip) continue;
        const like = for (names.const_slice(), 0..) |*other, other_index| {
            // Of two written once each, the second is noted.
            if (other.slip and other_index > index) continue;
            if (one_letter_apart(name.text, other.text)) break other.text;
        } else continue;
        const word: Word = .{ .text = name.text, .at = name.at };
        const place: Place = .{ .path = file.path, .content = file.content, .word = word };
        if (!try out.begin(place)) continue;
        try out.writer.print("`${s}` is written once, and is a letter from `${s}`: a name first " ++
            "seen in a request is a new id\n", .{ name.text, like });
    }
}

/// The shortest name taken for another misspelt.
const one_letter_size_min = 3;

/// Whether two names differ by one letter: another, one more or one
/// less, or two that changed places. Not by a digit: `$lamp1` and
/// `$lamp2` are two of a kind. Nor when the shorter has one letter or
/// two: `$a` and `$b` are names somebody chose, and every such pair of a
/// test would be noted.
fn one_letter_apart(a: []const u8, b: []const u8) bool {
    if (a.len > b.len) return one_letter_apart(b, a);
    if (a.len < one_letter_size_min) return false;
    if (b.len - a.len > 1) return false;
    const start = std.mem.indexOfDiff(u8, a, b) orelse return false;
    if (std.ascii.isDigit(b[start])) return false;
    if (a.len < b.len) return std.mem.eql(u8, a[start..], b[start + 1 ..]);
    if (std.ascii.isDigit(a[start])) return false;
    if (std.mem.eql(u8, a[start + 1 ..], b[start + 1 ..])) return true;
    if (start + 1 == a.len) return false;
    return a[start] == b[start + 1] and a[start + 1] == b[start] and
        std.mem.eql(u8, a[start + 2 ..], b[start + 2 ..]);
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "one_letter_apart" {
    const apart = [_][2][]const u8{
        .{ "order", "ordr" },   .{ "order", "odrer" }, .{ "order", "orden" },
        .{ "order", "orders" }, .{ "lamp", "blamp" },  .{ "ann", "ana" },
    };
    for (apart) |pair| {
        try testing.expect(one_letter_apart(pair[0], pair[1]));
        try testing.expect(one_letter_apart(pair[1], pair[0]));
    }
    const other = [_][2][]const u8{
        .{ "lamp1", "lamp2" }, .{ "lamp", "lamp2" }, .{ "order", "order" },
        .{ "order", "odrre" }, .{ "a", "abc" },      .{ "ann", "bob" },
        .{ "a", "b" },         .{ "x", "xy" },       .{ "ab", "ac" },
        .{ "ab", "ba" },       .{ "me", "mea" },
    };
    for (other) |pair| {
        try testing.expect(!one_letter_apart(pair[0], pair[1]));
        try testing.expect(!one_letter_apart(pair[1], pair[0]));
    }
}

fn file_parse(arena: std.mem.Allocator, content: []const u8) !File {
    var refusals: check_refusal.Refusals = .{};
    const written = (try check_steps.parse(arena, content, &refusals)).?;
    return .{ .path = "tests/a.test", .content = content, .written = written };
}

test "notes: what may prove nothing, and what does not" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const files = [_]File{
        try file_parse(arena,
            \\test: one
            \\ann POST /a {"id": "$order", "count": 1}
            \\    -> make ok
            \\    hides "Sold out"
            \\ann POST /a {"id": "$order", "cuont": 0}
            \\    -> make bad_count
            \\    hides "Sld out"
            \\ann POST /b/$ordr {"why": "x", "more": 1}
            \\    -> drop not_found
        ),
        try file_parse(arena,
            \\test: two
            \\ann GET /a
            \\    -> list ok
        ),
    };
    var notes: Notes = .{ .arena = arena };
    for (&files) |*file| try notes.file_add(file);
    const pages = [_][]const u8{ "Made", "No count", "Gone", "Sold out" };
    var page: usize = 0;
    for (&files) |*file| {
        const steps = try arena.alloc(check_failure.StepRun, file.written.steps.len);
        for (steps) |*step| {
            step.* = .{ .page = pages[page], .log_end = 0, .log_op_next = 1, .commits_end = 0 };
            page += 1;
        }
        try notes.test_passed(arena, file, steps);
    }
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try notes.write(text.writer(arena), &files, &.{});
    const expected =
        \\note: tests/a.test:7: no page of any test says "Sld out", so this `hides` would hold with
    ++ " a letter wrong: a test whose page `shows` it settles that\n" ++
        \\note: tests/a.test:5: `make` never answered `ok` to a request with "cuont": misspelt, it
    ++ " would be refused too\n" ++
        \\note: tests/a.test:9: `drop` never answered `ok`: whatever is wrong with its data, it is
    ++ " refused\n" ++
        \\note: tests/a.test:8: `$ordr` is written once, and is a letter from `$order`: a name first
    ++ " seen in a request is a new id\n";
    try testing.expectEqualStrings(expected, text.items);
}

test "notes: of a list's step, said once and at its place in the list" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const lists = [_]check_lists.List{
        try check_lists.test_list(arena, "buy",
            \\steps: a lamp is bought
            \\
            \\let nam = SELECT 1
            \\they POST /a {"id": "$order"}
            \\    -> make ok
            \\    hides "Sld out"
        ),
        try check_lists.test_list(arena, "sell", "\nsteps: a lamp is sold\nafter 1m"),
    };
    var file = try file_parse(arena,
        \\test: one
        \\ann plays buy {"order": "$name"}
        \\ann plays buy {"order": "$name"}
        \\expect SELECT $name
        \\    -> 1
    );
    var refusals: check_refusal.Refusals = .{};
    file.written = (try check_lists.expand(arena, &lists, &file.written, &refusals)).?;

    var notes: Notes = .{ .arena = arena };
    try notes.file_add(&file);
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try notes.write(text.writer(arena), &.{file}, &.{&lists[1]});
    try testing.expectEqualStrings("note: tests/buy.steps:6: no page of any test says \"Sld " ++
        "out\", so this `hides` would hold with a letter wrong: a test whose page `shows` it " ++
        "settles that\n" ++
        "note: tests/sell.steps:2: no test plays `sell`: `ann plays sell` does, and a list " ++
        "nobody needs is deleted\n", text.items);
}
