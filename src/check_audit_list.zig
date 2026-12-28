//! The list an auditor reads (`audit.txt`), as text: the project's rules
//! and what tested each, who writes each column, and the steps the rows
//! took. What the code says is given (`audit_facts.zig`), and what the
//! tests reached (`Seen`, collected by `check_audit.zig`).
//!
//! One fact is one line, whole by itself, so that `grep` is the search
//! and `git diff` the review (`docs/internal/decision-plain-text.md`):
//!
//!     rule     cancel_order order_paid  src/cancel_order.ts   tested by paid.test
//!     rule     cancel_order not_found  src/cancel_order.ts    NOT TESTED
//!     writes   orders.status cancel_order  src/cancel_order.ts   a change
//!     step     orders.status pending -> cancelled cancel_order   seen in paid.test
//!
//! It states what is known and no more. `tested by` is that a test got
//! there, a step is one that was seen, and what no test reached is said.
//! The same code and tests give the same bytes: no line number is in it,
//! which would change with every edit, and no time.
//!
//! The list of the last run that was accepted is compared with this one
//! (`compare`): a step it does not have, and anything it has as reached
//! that no test reaches now, wait for a person.

const std = @import("std");
const assert = std.debug.assert;

const audit_facts = @import("audit_facts.zig");
const build_diagnostic = @import("build_diagnostic.zig");

const Facts = audit_facts.Facts;

/// The tests a line names. What it bounds: a line's width; `create_order
/// ok` is reached by most tests of a shop. Why 3: the line is read to find
/// a test to open, and the others are a `grep` in `tests/`. A line with
/// more ends in "and more", with no count, which would change with every
/// test added.
const tests_named_max = 3;

/// Where a line's outcome begins, when what comes before it is shorter:
/// most are. Fixed, and not the longest line's, so that one long name does
/// not change every line.
const outcome_column = 72;

/// The lines shown of each kind of difference. Past a screen of them the
/// file is what is read, and the rest are counted.
const differences_shown_max = 20;

/// The tests that reached something, in the order they were played, which
/// is by name. A step that a test played from a list counts for the list,
/// by its file's name, once however many play it (`check_audit.name_of`).
pub const Tests = struct {
    names: [tests_named_max][]const u8 = undefined,
    count: u32 = 0,
    last: []const u8 = "",

    pub fn add(tests: *Tests, name: []const u8) void {
        assert(name.len > 0);
        if (std.mem.eql(u8, tests.last, name)) return;
        // A list's name comes again and again, between the tests'. Past
        // the names kept there is more in any case, and none is counted.
        for (tests.names[0..@min(tests.count, tests_named_max)]) |known| {
            if (std.mem.eql(u8, known, name)) return;
        }
        if (tests.count < tests_named_max) tests.names[tests.count] = name;
        tests.last = name;
        tests.count += 1;
    }

    fn write(tests: *const Tests, writer: anytype) !void {
        assert(tests.count > 0);
        for (tests.names[0..@min(tests.count, tests_named_max)], 0..) |name, index| {
            if (index > 0) try writer.writeAll(", ");
            try writer.writeAll(name);
        }
        if (tests.count > tests_named_max) try writer.writeAll(" and more");
    }
};

/// What a column held before or after a commit.
pub const Value = union(enum) {
    /// No row: it was made, or deleted.
    absent,
    null,
    text: []const u8,

    pub fn eql(a: Value, b: Value) bool {
        return switch (a) {
            .absent => b == .absent,
            .null => b == .null,
            .text => |text| b == .text and std.mem.eql(u8, text, b.text),
        };
    }

    fn write(value: Value, writer: anytype, absent: []const u8) !void {
        switch (value) {
            .absent => try writer.writeAll(absent),
            .null => try writer.writeAll("null"),
            .text => |text| {
                const plain = text.len > 0 and !std.mem.eql(u8, text, "null") and
                    for (text) |byte| {
                        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') {
                            break false;
                        }
                    } else true;
                if (plain) return writer.writeAll(text);
                try writer.print("\"{}\"", .{std.zig.fmtEscapes(text)});
            },
        }
    }

    /// Its place among a column's values, in the order the schema has them.
    fn rank(value: Value, values: []const []const u8) usize {
        const text = switch (value) {
            .absent => return 0,
            .null => return 1,
            .text => |text| text,
        };
        for (values, 2..) |other, place| {
            if (std.mem.eql(u8, other, text)) return place;
        }
        // Allowed all the same: `OPEN`, where letters in either case are one.
        return values.len + 2;
    }
};

/// A column's change from one commit to the next, and the action whose
/// commit it was.
pub const Step = struct {
    /// Its place in `Facts.columns`.
    column: u32,
    from: Value,
    to: Value,
    action: []const u8,
    tests: Tests = .{},
};

/// What the tests reached.
pub const Seen = struct {
    /// By `<action> <status>`.
    statuses: std.StringHashMapUnmanaged(Tests) = .empty,
    /// The workers whose data a test states (`given`).
    given: std.StringHashMapUnmanaged(Tests) = .empty,
    /// As `Facts.asserts`.
    asserts: []Tests,
    /// The files an assert ran in that the build has not listed.
    asserts_unlisted: std.StringArrayHashMapUnmanaged(void) = .empty,
    steps: std.ArrayListUnmanaged(Step) = .empty,
};

const Kind = enum { note, rule, writes, deletes, step };

const Line = struct {
    kind: Kind,
    subject: []const u8,
    outcome: []const u8 = "",
    /// A test got there, for what one can get to.
    reached: bool = false,
};

const marks = [_][]const u8{ " tested by ", " seen in " };

const Maker = struct {
    arena: std.mem.Allocator,
    facts: *const Facts,
    seen: *const Seen,
    lines: std.ArrayListUnmanaged(Line) = .empty,

    fn print(maker: *Maker, comptime format: []const u8, arguments: anytype) ![]const u8 {
        return std.fmt.allocPrint(maker.arena, format, arguments);
    }

    fn add(maker: *Maker, kind: Kind, subject: []const u8, outcome: []const u8) !void {
        // A line break in a text of the schema's would make two lines.
        const plain = try maker.arena.dupe(u8, subject);
        for (plain) |*byte| {
            if (std.ascii.isControl(byte.*)) byte.* = ' ';
        }
        try maker.lines.append(maker.arena, .{
            .kind = kind,
            .subject = plain,
            .outcome = outcome,
        });
    }

    fn rule_add(maker: *Maker, subject: []const u8, tests: Tests, unreached: []const u8) !void {
        if (tests.count == 0) return maker.add(.rule, subject, unreached);
        try maker.reached_add(.rule, subject, "tested by", &tests);
    }

    fn reached_add(
        maker: *Maker,
        kind: Kind,
        subject: []const u8,
        verb: []const u8,
        tests: *const Tests,
    ) !void {
        var outcome: std.ArrayListUnmanaged(u8) = .empty;
        try outcome.writer(maker.arena).print("{s} ", .{verb});
        try tests.write(outcome.writer(maker.arena));
        try maker.add(kind, subject, outcome.items);
        maker.lines.items[maker.lines.items.len - 1].reached = true;
    }
};

/// Every line, in the order of the file.
pub fn lines_make(arena: std.mem.Allocator, facts: *const Facts, seen: *const Seen) ![]const Line {
    assert(seen.asserts.len == facts.asserts.len);
    var maker: Maker = .{ .arena = arena, .facts = facts, .seen = seen };
    try notes_make(&maker);
    try rules_make(&maker);
    try writers_make(&maker);
    try steps_make(&maker);
    return maker.lines.items;
}

/// What the list does not say, in the list: it is read by people who have
/// not read the guide.
fn notes_make(maker: *Maker) !void {
    for ([_][]const u8{
        "`tiger-web check` writes this file, from the code and from what the tests did",
        "`tested by`: a test got there. Not that the rule is right, or that none is missing",
        "`held by the database`: SQLite refuses every write that breaks it. No test is asked for",
        "`step`: seen in a test, not all that can be. Migrations and other programs are not seen",
        "`step` is about columns whose CHECK lists their values. No other column's are looked at",
    }) |text| try maker.add(.note, text, "");
    for (maker.facts.unread) |*unread| {
        try maker.add(.note, try maker.print("{s} {s}", .{ unread.place, unread.why }), "");
    }
    for (maker.seen.asserts_unlisted.keys()) |file| {
        try maker.add(.note, try maker.print(
            "{s} has an `assert` that ran and that the build did not read: it is not listed",
            .{file},
        ), "");
    }
}

fn rules_make(maker: *Maker) !void {
    const seen = maker.seen;
    for (maker.facts.statuses) |*status| {
        const key = try maker.print("{s} {s}", .{ status.action, status.status });
        const subject = try maker.print("{s}  {s}", .{ key, status.file });
        try maker.rule_add(subject, seen.statuses.get(key) orelse .{}, "NOT TESTED");
    }
    for (maker.facts.workers) |*worker| {
        const subject = try maker.print("{s} given  {s}", .{ worker.name, worker.file });
        try maker.rule_add(subject, seen.given.get(worker.name) orelse .{}, "NOT TESTED");
    }
    for (maker.facts.asserts, seen.asserts) |*found, tests| {
        var subject = try maker.print("{s} assert({s})", .{ found.file, found.condition });
        // Two that say the same are two rules.
        if (found.number > 1) subject = try maker.print("{s} #{d}", .{ subject, found.number });
        try maker.rule_add(subject, tests, if (found.in_worker)
            "NOT TESTED: a worker's code does not run in a test"
        else
            "NOT TESTED");
    }
    for (maker.facts.constraints) |*constraint| {
        const subject = try maker.print("{s} {s}  schema.sql", .{
            constraint.table,
            constraint.text,
        });
        try maker.add(.rule, subject, "held by the database");
    }
}

fn writers_make(maker: *Maker) !void {
    for (maker.facts.columns, 0..) |*column, index| {
        var written = false;
        for (maker.facts.writes) |*found| {
            if (found.column != index) continue;
            written = true;
            const subject = try maker.print("{s}.{s} {s}  {s}", .{
                column.table, column.name, found.action, found.file,
            });
            try maker.add(.writes, subject, if (!found.changes)
                "in a new row"
            else if (!found.makes)
                "in a row there is"
            else
                "in a new row, and in one there is");
        }
        if (written) continue;
        const subject = try maker.print("{s}.{s}", .{ column.table, column.name });
        try maker.add(.writes, subject, "NO ACTION WRITES IT");
    }
    for (maker.facts.deletes) |*found| {
        const subject = try maker.print("{s} {s}  {s}", .{ found.table, found.action, found.file });
        try maker.add(.deletes, subject, "its rows");
    }
}

fn step_before(facts: *const Facts, a: Step, b: Step) bool {
    if (a.column != b.column) return a.column < b.column;
    const values = facts.columns[a.column].values.?;
    const from_a = a.from.rank(values);
    const from_b = b.from.rank(values);
    if (from_a != from_b) return from_a < from_b;
    const to_a = a.to.rank(values);
    const to_b = b.to.rank(values);
    if (to_a != to_b) return to_a < to_b;
    return std.mem.lessThan(u8, a.action, b.action);
}

fn steps_make(maker: *Maker) !void {
    const steps = try maker.arena.dupe(Step, maker.seen.steps.items);
    std.mem.sort(Step, steps, maker.facts, step_before);
    for (maker.facts.columns, 0..) |*column, index| {
        const values = column.values orelse continue;
        for (steps) |*step| {
            if (step.column != index) continue;
            var subject: std.ArrayListUnmanaged(u8) = .empty;
            const writer = subject.writer(maker.arena);
            try writer.print("{s}.{s} ", .{ column.table, column.name });
            try step.from.write(writer, "(new)");
            try writer.writeAll(" -> ");
            try step.to.write(writer, "(deleted)");
            try writer.print(" {s}", .{step.action});
            try maker.reached_add(.step, subject.items, "seen in", &step.tests);
        }
        try steps_unseen_make(maker, column, @intCast(index), values, steps);
    }
}

/// What may change the column and was not seen to, and the values no row
/// was seen to take or to leave: a step that is missing here is not one
/// that cannot be.
fn steps_unseen_make(
    maker: *Maker,
    column: *const audit_facts.Column,
    index: u32,
    values: []const []const u8,
    steps: []const Step,
) !void {
    for (maker.facts.writes) |*found| {
        if (found.column != index or action_seen(steps, index, found.action)) continue;
        try maker.add(.step, try maker.print("{s}.{s} {s}", .{
            column.table, column.name, found.action,
        }), "NOT SEEN: it writes this column, and no test saw it change");
    }
    for (maker.facts.deletes) |*found| {
        if (!std.mem.eql(u8, found.table, column.table)) continue;
        const deleted = for (steps) |*step| {
            if (step.column == index and step.to == .absent and
                std.mem.eql(u8, step.action, found.action)) break true;
        } else false;
        if (deleted) continue;
        try maker.add(.step, try maker.print("{s}.{s} {s}", .{
            column.table, column.name, found.action,
        }), "NOT SEEN: it deletes these rows, and no test saw one go");
    }
    for (values) |text| {
        const value: Value = .{ .text = text };
        var entered = false;
        var left = false;
        for (steps) |*step| {
            if (step.column != index) continue;
            if (step.to.eql(value)) entered = true;
            if (step.from.eql(value)) left = true;
        }
        if (entered and left) continue;
        var subject: std.ArrayListUnmanaged(u8) = .empty;
        const writer = subject.writer(maker.arena);
        try writer.print("{s}.{s} ", .{ column.table, column.name });
        try value.write(writer, "");
        try maker.add(.step, subject.items, if (left)
            "NEVER ENTERED in a test, and left"
        else if (entered)
            "NEVER LEFT in a test"
        else
            "NEVER ENTERED in a test");
    }
}

fn action_seen(steps: []const Step, column: u32, action: []const u8) bool {
    for (steps) |*step| {
        if (step.column == column and std.mem.eql(u8, step.action, action)) return true;
    }
    return false;
}

pub fn text_of(arena: std.mem.Allocator, lines: []const Line) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    for (lines) |*line| {
        try line_write(text.writer(arena), line);
        try text.append(arena, '\n');
    }
    return text.items;
}

fn line_write(writer: anytype, line: *const Line) !void {
    try writer.print("{s:<8} {s}", .{ @tagName(line.kind), line.subject });
    if (line.outcome.len == 0) return;
    const width = 9 + (std.unicode.utf8CountCodepoints(line.subject) catch line.subject.len);
    try writer.writeByteNTimes(' ', if (width + 2 < outcome_column) outcome_column - width else 2);
    try writer.writeAll(line.outcome);
}

// =====================================================================
// This list and the one accepted before
// =====================================================================

pub const Difference = struct {
    /// Steps the accepted list does not have.
    steps_new: []const Line,
    /// What it has as reached, and no test reaches now: lines of it.
    lost: []const []const u8,

    pub fn none(difference: *const Difference) bool {
        return difference.steps_new.len == 0 and difference.lost.len == 0;
    }
};

/// What of `lines` a person has to accept, beside `accepted`, the text of
/// a list written before. What is new and no step is not: a rule that is
/// not tested, a test that reaches more. Nor is what went with its code: a
/// status no action has any more is a changed line, for review.
pub fn compare(
    arena: std.mem.Allocator,
    facts: *const Facts,
    accepted: []const u8,
    lines: []const Line,
) !Difference {
    // By `<kind> <subject>`, its spaces made one.
    var before: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    var texts = std.mem.splitScalar(u8, accepted, '\n');
    while (texts.next()) |text_whole| {
        const text = std.mem.trimRight(u8, text_whole, "\r");
        if (std.mem.startsWith(u8, text, @tagName(Kind.note))) continue;
        const mark = for (marks) |mark| {
            if (std.mem.lastIndexOf(u8, text, mark)) |at| break at;
        } else continue;
        try before.put(arena, try spaces_one(arena, text[0..mark]), text);
    }
    var steps_new: std.ArrayListUnmanaged(Line) = .empty;
    var now: std.StringHashMapUnmanaged(bool) = .empty;
    for (lines) |*line| {
        const key = try spaces_one(arena, try std.mem.concat(arena, u8, &.{
            @tagName(line.kind), " ", line.subject,
        }));
        try now.put(arena, key, line.reached);
        if (line.kind != .step or !line.reached) continue;
        if (!before.contains(key)) try steps_new.append(arena, line.*);
    }
    var lost: std.ArrayListUnmanaged([]const u8) = .empty;
    for (before.keys(), before.values()) |key, text| {
        const still = now.get(key) orelse !step_possible(facts, key);
        if (!still) try lost.append(arena, text);
    }
    return .{ .steps_new = steps_new.items, .lost = lost.items };
}

/// Whether `key` is a step whose action still writes its column: no test
/// took it this time. One whose action or column is gone is gone too.
fn step_possible(facts: *const Facts, key: []const u8) bool {
    if (!std.mem.startsWith(u8, key, "step ")) return false;
    const words = key["step ".len..];
    const column_end = std.mem.indexOfScalar(u8, words, ' ') orelse return false;
    const action = words[std.mem.lastIndexOfScalar(u8, words, ' ').? + 1 ..];
    const point = std.mem.indexOfScalar(u8, words[0..column_end], '.') orelse return false;
    const table = words[0..point];
    const name = words[point + 1 .. column_end];
    for (facts.writes) |*found| {
        const column = &facts.columns[found.column];
        if (std.mem.eql(u8, column.table, table) and std.mem.eql(u8, column.name, name) and
            column.values != null and std.mem.eql(u8, found.action, action)) return true;
    }
    for (facts.deletes) |*found| {
        if (std.mem.eql(u8, found.table, table) and std.mem.eql(u8, found.action, action)) {
            return true;
        }
    }
    return false;
}

fn spaces_one(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var made: std.ArrayListUnmanaged(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (words.next()) |word| {
        if (made.items.len > 0) try made.append(arena, ' ');
        try made.appendSlice(arena, word);
    }
    return made.items;
}

/// `accept` is the command that takes the new list for the old one.
pub fn difference_write(
    writer: anytype,
    difference: *const Difference,
    path: []const u8,
    accept: []const u8,
) !void {
    assert(!difference.none());
    const steps_new = difference.steps_new;
    if (steps_new.len > 0) {
        try writer.print("error[step_new]: the tests took {d} {s} that {s} does not have\n", .{
            steps_new.len, build_diagnostic.plural(@intCast(steps_new.len), "step", "steps"), path,
        });
        for (steps_new[0..@min(steps_new.len, differences_shown_max)]) |*line| {
            try writer.writeAll("  ");
            try line_write(writer, line);
            try writer.writeByte('\n');
        }
        try more_write(writer, steps_new.len);
        try writer.print("  = why: rows now go where none was seen to go: a person says whether " ++
            "they may\n  = help: if they may: `{s}`; if not, correct the action\n", .{accept});
    }
    const lost = difference.lost;
    if (lost.len == 0) return;
    try writer.print("error[reach_lost]: no test reaches {d} {s} of {s} that one reached\n", .{
        lost.len, build_diagnostic.plural(@intCast(lost.len), "line", "lines"), path,
    });
    for (lost[0..@min(lost.len, differences_shown_max)]) |text| {
        try writer.print("  {s}\n", .{text});
    }
    try more_write(writer, lost.len);
    try writer.print("  = why: a test is gone or does something else, or an action changed\n" ++
        "  = help: write a test that gets there, or, if none is to: `{s}`\n", .{accept});
}

fn more_write(writer: anytype, count: usize) !void {
    if (count <= differences_shown_max) return;
    try writer.print("  and {d} more\n", .{count - differences_shown_max});
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_tests(names: []const []const u8) Tests {
    var tests: Tests = .{};
    for (names) |name| tests.add(name);
    return tests;
}

const test_facts: Facts = .{
    .statuses = &.{
        .{ .action = "buy", .status = "ok", .file = "src/buy.ts" },
        .{ .action = "buy", .status = "sold_out", .file = "src/buy.ts" },
    },
    .workers = &.{.{ .name = "charge", .file = "src/charge.ts" }},
    .asserts = &.{
        .{
            .file = "src/buy.ts",
            .condition = "n > 0",
            .number = 1,
            .line = 3,
            .column = 5,
            .in_worker = false,
        },
        .{
            .file = "src/buy.ts",
            .condition = "n > 0",
            .number = 2,
            .line = 9,
            .column = 5,
            .in_worker = false,
        },
        .{
            .file = "src/charge.ts",
            .condition = "paid",
            .number = 1,
            .line = 2,
            .column = 3,
            .in_worker = true,
        },
    },
    .constraints = &.{.{ .table = "orders", .text = "CHECK (state IN ('', 'paid', 'a\nb'))" }},
    .columns = &.{
        .{ .table = "orders", .name = "state", .values = &.{ "", "paid", "a\nb" } },
        .{ .table = "orders", .name = "note", .values = null },
    },
    .writes = &.{
        .{ .column = 0, .action = "buy", .file = "src/buy.ts", .makes = true, .changes = false },
        .{ .column = 0, .action = "pay", .file = "src/pay.ts", .makes = false, .changes = true },
        .{ .column = 0, .action = "fix", .file = "src/fix.ts", .makes = true, .changes = true },
    },
    .deletes = &.{.{ .table = "orders", .action = "purge", .file = "src/purge.ts" }},
    .unread = &.{.{ .place = "search", .why = "is no plain table" }},
};

fn test_seen(arena: std.mem.Allocator, steps: []const Step) !Seen {
    var seen: Seen = .{ .asserts = try arena.alloc(Tests, test_facts.asserts.len) };
    @memset(seen.asserts, .{});
    seen.asserts[1] = test_tests(&.{"b.test"});
    try seen.statuses.put(arena, "buy ok", test_tests(&.{
        "a.test", "a.test", "b.test", "c.test", "d.test",
    }));
    try seen.steps.appendSlice(arena, steps);
    return seen;
}

const test_steps = [_]Step{
    .{
        .column = 0,
        .from = .{ .text = "" },
        .to = .{ .text = "paid" },
        .action = "pay",
        .tests = .{ .names = .{ "b.test", "", "" }, .count = 1 },
    },
    .{
        .column = 0,
        .from = .absent,
        .to = .{ .text = "" },
        .action = "buy",
        .tests = .{ .names = .{ "a.test", "b.test", "" }, .count = 2 },
    },
};

test "audit list: every line there is" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const seen = try test_seen(arena, &test_steps);
    const text = try text_of(arena, try lines_make(arena, &test_facts, &seen));
    const start = std.mem.indexOf(u8, text, "note     search").?;
    // Its lines, each with its spaces made one.
    var found: std.ArrayListUnmanaged(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text[start..], '\n');
    while (lines.next()) |line| {
        try found.appendSlice(arena, try spaces_one(arena, line));
        try found.append(arena, '\n');
    }
    try testing.expectEqualStrings(
        \\note search is no plain table
        \\rule buy ok src/buy.ts tested by a.test, b.test, c.test and more
        \\rule buy sold_out src/buy.ts NOT TESTED
        \\rule charge given src/charge.ts NOT TESTED
        \\rule src/buy.ts assert(n > 0) NOT TESTED
        \\rule src/buy.ts assert(n > 0) #2 tested by b.test
        \\rule src/charge.ts assert(paid) NOT TESTED: a worker's code does not run in a test
        \\rule orders CHECK (state IN ('', 'paid', 'a b')) schema.sql held by the database
        \\writes orders.state buy src/buy.ts in a new row
        \\writes orders.state pay src/pay.ts in a row there is
        \\writes orders.state fix src/fix.ts in a new row, and in one there is
        \\writes orders.note NO ACTION WRITES IT
        \\deletes orders purge src/purge.ts its rows
        \\step orders.state (new) -> "" buy seen in a.test, b.test
        \\step orders.state "" -> paid pay seen in b.test
        \\step orders.state fix NOT SEEN: it writes this column, and no test saw it change
        \\step orders.state purge NOT SEEN: it deletes these rows, and no test saw one go
        \\step orders.state paid NEVER LEFT in a test
        \\step orders.state "a\nb" NEVER ENTERED in a test
        \\
    , found.items);
}

test "audit list: a list of steps is named once, however many tests play it" {
    var tests: Tests = .{};
    for ([_][]const u8{ "sign_in.steps", "a.test", "sign_in.steps", "sign_in.steps" }) |name| {
        tests.add(name);
    }
    var text: std.ArrayListUnmanaged(u8) = .empty;
    defer text.deinit(testing.allocator);

    try tests.write(text.writer(testing.allocator));
    try testing.expectEqualStrings("sign_in.steps, a.test", text.items);

    for ([_][]const u8{ "b.test", "sign_in.steps", "a.test", "c.test" }) |name| tests.add(name);
    text.clearRetainingCapacity();
    try tests.write(text.writer(testing.allocator));
    try testing.expectEqualStrings("sign_in.steps, a.test, b.test and more", text.items);
}

test "audit list: a new step and a lost line wait for a person, and nothing else does" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const seen = try test_seen(arena, &test_steps);
    const lines = try lines_make(arena, &test_facts, &seen);
    const accepted = try text_of(arena, lines);
    const same = try compare(arena, &test_facts, accepted, lines);
    try testing.expect(same.none());

    // Fewer steps accepted, and more reached: only the step.
    const fewer = try test_seen(arena, test_steps[0..1]);
    var fewer_seen = fewer;
    _ = fewer_seen.statuses.remove("buy ok");
    const fewer_text = try text_of(arena, try lines_make(arena, &test_facts, &fewer_seen));
    const new = try compare(arena, &test_facts, fewer_text, lines);
    try testing.expectEqual(@as(usize, 0), new.lost.len);
    try testing.expectEqual(@as(usize, 1), new.steps_new.len);
    try testing.expectEqualStrings("orders.state (new) -> \"\" buy", new.steps_new[0].subject);

    // The other way: the status and the step are lost.
    const fewer_lines = try lines_make(arena, &test_facts, &fewer_seen);
    const lost = try compare(arena, &test_facts, accepted, fewer_lines);
    try testing.expectEqual(@as(usize, 0), lost.steps_new.len);
    try testing.expectEqual(@as(usize, 2), lost.lost.len);
    try testing.expect(std.mem.startsWith(u8, lost.lost[0], "rule     buy ok"));
    try testing.expect(std.mem.startsWith(u8, lost.lost[1], "step     orders.state (new)"));

    // What went with its code is not lost: neither its status, nor a step
    // of an action that writes no more.
    var gone = test_facts;
    gone.statuses = gone.statuses[1..];
    gone.writes = gone.writes[1..];
    const gone_lines = try lines_make(arena, &gone, &fewer_seen);
    const removed = try compare(arena, &gone, accepted, gone_lines);
    try testing.expect(removed.none());
}

test "audit list: what is said of a difference" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const difference: Difference = .{
        .steps_new = &.{.{
            .kind = .step,
            .subject = "orders.state paid -> \"\" fix",
            .outcome = "seen in a.test",
            .reached = true,
        }},
        .lost = &[_][]const u8{"rule buy ok tested by a.test"} ** (differences_shown_max + 1),
    };
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try difference_write(text.writer(arena), &difference, "audit.txt", "mv a b");
    try testing.expectEqualStrings("error[step_new]: the tests took 1 step that audit.txt does " ++
        "not have\n  step     orders.state paid -> \"\" fix" ++ " " ** 36 ++
        \\seen in a.test
        \\  = why: rows now go where none was seen to go: a person says whether they may
        \\  = help: if they may: `mv a b`; if not, correct the action
        \\error[reach_lost]: no test reaches 21 lines of audit.txt that one reached
        \\
    ++ "  rule buy ok tested by a.test\n" ** differences_shown_max ++
        \\  and 1 more
        \\  = why: a test is gone or does something else, or an action changed
        \\  = help: write a test that gets there, or, if none is to: `mv a b`
        \\
    , text.items);
}
