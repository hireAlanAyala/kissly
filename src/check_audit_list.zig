//! The list an auditor reads (`audit.txt`), as text: the project's rules
//! and what reached each, who writes and who reads each column, how each
//! query finds its rows, and the steps the rows took. What the code says is
//! given (`audit_facts.zig`), and what the tests reached (`Seen`, collected
//! by `check_audit.zig`).
//!
//! One fact is one line, whole by itself, so that `grep` is the search
//! and `git diff` the review (`docs/internal/decision-plain-text.md`):
//!
//!     rule     cancel_order order_paid  src/cancel_order.ts   reached by paid.test
//!     rule     cancel_order not_found  src/cancel_order.ts    NOT REACHED
//!     rule     forget_me deletes a packed file  src/forget_me.ts   NOT REACHED
//!     writes   orders.status cancel_order  src/cancel_order.ts   a change
//!     reads    orders.status list_orders  src/list_orders.ts     in its SQL
//!     query    list_orders orders  src/list_orders.ts     finds by orders.user_id
//!     step     orders.status pending -> cancelled cancel_order   seen in paid.test
//!
//! It states what is known and no more, in words that cannot be read as
//! more. `reached by` is that a test got there, and `once` that one step of
//! all the tests did. An `assert` `ran`: no test can see one fail. A step
//! is one that was seen, and what no test reached is said. Of a worker's
//! data, the fields whose value no test could tell from another column of
//! its row are named (`NOT TOLD APART`).
//! The same code and tests give the same bytes: no line number is in it,
//! which would change with every edit, no count and no time.
//!
//! The list of the last run that was accepted is compared with this one
//! (`compare`): a step it does not have, and anything it has as reached
//! that no test reaches now, wait for a person. While they wait the file
//! still says what the tests reach now (`text_waiting`), with those lines
//! marked `NOT ACCEPTED`: left as it was accepted, it said `NOT REACHED` of
//! rules whose tests had just passed.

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
    /// How many steps got there, as far as the line says it: one, or more.
    /// A rule that one request ever reached is not one that many did, and
    /// the names alone do not tell them apart.
    steps: enum { unknown, one, several } = .unknown,
    /// With `one`: the step, by where its line begins in its file.
    step_at: u32 = 0,
    /// Of a rule: a test that begins from kept rows (`from`) got there,
    /// and one that begins with what the migrations make did. Only the
    /// first, and the rule is one that old rows alone still reach.
    from_kept: bool = false,
    from_new: bool = false,

    /// `step_at` is where the step that got there begins in the file
    /// `name`; null when it is not known which did (an `assert` says only
    /// that it ran in a process of the test).
    pub fn add(tests: *Tests, name: []const u8, step_at: ?u32) void {
        assert(name.len > 0);
        const first = tests.count == 0;
        if (first) assert(tests.steps == .unknown);
        if (step_at) |at| {
            if (first) {
                tests.steps = .one;
                tests.step_at = at;
            } else if (tests.steps == .one) {
                const same = at == tests.step_at and std.mem.eql(u8, tests.names[0], name);
                if (!same) tests.steps = .several;
            }
        } else {
            tests.steps = .several;
        }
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
        if (tests.steps == .one) {
            assert(tests.count == 1);
            try writer.writeAll(", once");
        }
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
    /// The actions that deleted a packed file.
    pack_deletes: std.StringHashMapUnmanaged(Tests) = .empty,
    /// The fields of that data which no test tells from another column,
    /// in the order they are written.
    alike: []const Alike = &.{},
    /// The workers that still ran when a test ended, which the clock had
    /// asked for, by the worker's name.
    left: std.StringHashMapUnmanaged(Tests) = .empty,
    /// Not seen, and here because the list knows no project: the actions
    /// each worker names, which the program that plays the tests is
    /// compiled with.
    named: []const Named = &.{},
    /// As `Facts.asserts`.
    asserts: []Tests,
    /// The files an assert ran in that the build has not listed.
    asserts_unlisted: std.StringArrayHashMapUnmanaged(void) = .empty,
    steps: std.ArrayListUnmanaged(Step) = .empty,
};

/// A field of a worker's data whose value, each time a test states it,
/// the worker's row held in more than one column. The worker's row is the
/// one whose key is the id the worker was asked for with. Had the action
/// read the wrong one of these columns, every test would have passed: a
/// half refund sent as the whole charge got through tests that only ever
/// refunded in full.
pub const Alike = struct {
    worker: []const u8,
    field: []const u8,
    /// `refunds.amount_cents, refunds.paid_cents`.
    columns: []const u8,
};

/// An action a worker names when it is done, and the worker's failure
/// action.
pub const Named = struct { worker: []const u8, action: []const u8, failure: []const u8 };

const Kind = enum { note, rule, writes, deletes, reads, query, step };

const Line = struct {
    kind: Kind,
    subject: []const u8,
    outcome: []const u8 = "",
    /// A test got there, for what one can get to.
    reached: bool = false,
};

/// The words after which a line names the tests that got there.
/// ` tested by ` is what a list written before 2026-12-28 says for
/// ` reached by `: it is read, so that such a list is compared and not
/// taken for one in which nothing was reached, and never written.
const marks = [_][]const u8{
    " reached by ",
    " " ++ reached_kept ++ " ",
    " tested by ",
    " seen in ",
    " ran in ",
};

/// What a rule's line says when every test that got there began from
/// kept rows: the branch is there for rows of before, and goes with them.
const reached_kept = "reached from kept rows by";

/// What a line that waits for a person says before its tests
/// (`text_waiting`), and by which the next run knows that nobody accepted
/// it (`compare`). One word to search for finds every line that waits.
const waiting_new = "NOT ACCEPTED:";
const waiting_lost = "NOT ACCEPTED: no test gets there now. It was";

const Maker = struct {
    arena: std.mem.Allocator,
    facts: *const Facts,
    seen: *const Seen,
    lines: std.ArrayListUnmanaged(Line) = .empty,
    /// A rule is reached by tests of kept rows alone: the list says what
    /// that means.
    kept_only: bool = false,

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
        const kept_only = tests.from_kept and !tests.from_new;
        if (kept_only) maker.kept_only = true;
        const verb = if (kept_only) reached_kept else "reached by";
        try maker.reached_add(.rule, subject, verb, &tests);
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
    const notes_end = maker.lines.items.len;
    try rules_make(&maker);
    try writers_make(&maker);
    try readers_make(&maker);
    try queries_make(&maker);
    try steps_make(&maker);
    // Among the notes, and only in a list that has the words: every
    // other project's list is as it was.
    if (maker.kept_only) try maker.lines.insert(arena, notes_end, .{
        .kind = .note,
        .subject = "`" ++ reached_kept ++ "`: only tests that begin from kept rows (`from`) got " ++
            "there. A rule for rows of before: when no such row is left, it goes with its " ++
            "tests and their file",
    });
    return maker.lines.items;
}

/// What the list does not say, in the list: it is read by people who have
/// not read the guide.
fn notes_make(maker: *Maker) !void {
    for ([_][]const u8{
        "`kissly check` writes this file, from the code and from what the tests did",
        "`reached by`: a test got there. Not that it would fail if the rule were broken",
        "`once`: one step of all the tests got there, so with one set of values",
        "`NOT REACHED`: no test got that answer, or stated what that worker was told. A rule " ++
            "nobody has seen work, or one that cannot happen",
        "`ran in`: the assert ran, and held. No test met what it refuses; none notices it gone",
        "`NOT RUN`: no test ran the assert. One in a worker's code is never run: a test says " ++
            "how a worker ended, and does not run it",
        "`given`: a test states what the worker was told. Not each time it was asked for",
        "`NOT TOLD APART`: each time a test states it, the worker's row held it in each of " ++
            "these columns. Taken from the wrong one, no test fails",
        "`NOT ACCEPTED`: a new step, or what no test reaches any more. `check` fails until " ++
            "a person accepts it",
        "`left running`: the clock asked for the worker and the test ended first. What it " ++
            "was told there, and what its end does, that test does not say",
        "`ends`: a worker's end after which nothing happens, as the code says it. The work " ++
            "it was asked for is left as it was, in silence",
        "`held by the database`: SQLite refuses every write that breaks it. No test is asked for",
        "`writes` and `deletes`: the actions whose SQL writes a column or deletes rows, tested " ++
            "or not",
        "`reads`: the actions and workers whose SQL reads a column, tested or not, as SQLite " ++
            "says it of each statement. To fetch it, to find rows by it or to change it: " ++
            "what the code then does with it is not said",
        "`through`: no SQL of the action's own reads it. A view, a trigger or a foreign key " ++
            "that its SQL sets off does. A view reads each column it has, asked for or not",
        "`query`: how SQLite finds the rows of each query in the code, tested or not, and of " ++
            "the triggers and foreign keys it sets off. A fact, and no fault: a small table may " ++
            "well be read whole",
        "`query` is planned on the tables of schema.sql. In a database where somebody ran " ++
            "ANALYZE, SQLite may do otherwise. An INSERT of VALUES, and the row an ON CONFLICT " ++
            "finds, have no line",
        "`finds by`: an index leads to the rows with that value. `a range of`: to those from " ++
            "one value to another, which can be most of them",
        "`reads one row of`: a `max` or a `min` of what the table, or an index, is in the order " ++
            "of. It is the row at the end",
        "`reads all of`: no index leads to the rows. The table is read row after row, until " ++
            "the query has enough",
        "`sorts for`: no index has that order. Every row found is taken and sorted before the " ++
            "first is given",
        "`NOT KNOWN`: how the query finds its rows hangs on more than the code, or SQLite " ++
            "said it in words `check` does not read",
        "`step`: seen in a test, not all that can be. Migrations and other programs are not seen",
        "`step` is about columns whose CHECK lists their values. No other column's are looked at",
        "`NOT SEEN`, `NEVER ENTERED`, `NEVER LEFT`: no test saw the action change the column, " ++
            "or a row take or leave the value. It may still be possible",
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
        try maker.rule_add(subject, seen.statuses.get(key) orelse .{}, "NOT REACHED");
    }
    try pack_deletes_make(maker);
    for (maker.facts.workers) |*worker| {
        const subject = try maker.print("{s} given  {s}", .{ worker.name, worker.file });
        try maker.rule_add(subject, seen.given.get(worker.name) orelse .{}, "NOT REACHED");
        for (seen.alike) |*alike| {
            if (!std.mem.eql(u8, alike.worker, worker.name)) continue;
            assert(seen.given.contains(worker.name));
            try maker.add(.rule, try maker.print("{s} given {s}  {s}", .{
                worker.name, alike.field, worker.file,
            }), try maker.print("NOT TOLD APART: {s}", .{alike.columns}));
        }
        if (seen.left.get(worker.name)) |*tests| {
            var outcome: std.ArrayListUnmanaged(u8) = .empty;
            try outcome.appendSlice(maker.arena, "at the end of ");
            try tests.write(outcome.writer(maker.arena));
            try maker.add(.rule, try maker.print("{s} left running  {s}", .{
                worker.name, worker.file,
            }), outcome.items);
        }
        try ends_silent_make(maker, worker);
    }
    for (maker.facts.asserts, seen.asserts) |*found, tests| {
        var subject = try maker.print("{s} assert({s})", .{ found.file, found.condition });
        // Two that say the same are two rules.
        if (found.number > 1) subject = try maker.print("{s} #{d}", .{ subject, found.number });
        if (tests.count > 0) {
            try maker.reached_add(.rule, subject, "ran in", &tests);
        } else {
            try maker.add(.rule, subject, if (found.in_worker)
                "NOT RUN: a worker's code does not run in a test"
            else
                "NOT RUN in a test");
        }
    }
    for (maker.facts.constraints) |*constraint| {
        const subject = try maker.print("{s} {s}  schema.sql", .{
            constraint.table,
            constraint.text,
        });
        try maker.add(.rule, subject, "held by the database");
    }
}

/// The actions that delete a packed file: a file that went by mistake does
/// not come back. Those the code says, and then those that a test saw do it
/// through a helper, by where their statuses are.
fn pack_deletes_make(maker: *Maker) !void {
    const seen = &maker.seen.pack_deletes;
    for (maker.facts.pack_deletes) |*found| {
        const subject = try maker.print("{s} deletes a packed file  {s}", .{
            found.action, found.file,
        });
        try maker.rule_add(subject, seen.get(found.action) orelse .{}, "NOT REACHED");
    }
    for (maker.facts.statuses, 0..) |*status, index| {
        // An action's statuses follow each other: once for each action.
        if (index > 0 and std.mem.eql(u8, maker.facts.statuses[index - 1].action, status.action)) {
            continue;
        }
        const tests = seen.get(status.action) orelse continue;
        const said = for (maker.facts.pack_deletes) |*found| {
            if (std.mem.eql(u8, found.action, status.action)) break true;
        } else false;
        if (said) continue;
        const subject = try maker.print("{s} deletes a packed file  {s}", .{
            status.action, status.file,
        });
        try maker.rule_add(subject, tests, "NOT REACHED");
    }
}

/// A worker's end that nothing follows: the action it names answers a
/// status that is not `ok` and keeps nothing, so nothing is saved, and the
/// worker has not failed, so its failure action does not run. The row it
/// was asked for stays as it was, in silence. From the statuses the code
/// declares: whether a test got there is the status's own line.
fn ends_silent_make(maker: *Maker, worker: *const audit_facts.Worker) !void {
    for (maker.seen.named) |*named| {
        if (!std.mem.eql(u8, named.worker, worker.name)) continue;
        for (maker.facts.statuses) |*status| {
            if (!std.mem.eql(u8, status.action, named.action)) continue;
            if (status.keeps or std.mem.eql(u8, status.status, "ok")) continue;
            try maker.add(.rule, try maker.print("{s} ends {s} {s}  {s}", .{
                worker.name, named.action, status.status, status.file,
            }), try maker.print("nothing saved, and `{s}` did not run", .{named.failure}));
        }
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

/// By column, in the schema's order; then what is read of a table and is no
/// column of it.
fn readers_make(maker: *Maker) !void {
    const facts = maker.facts;
    for (facts.columns, 0..) |*column, index| {
        var read = false;
        for (facts.reads) |*found| {
            const name = found.column orelse continue;
            if (!std.mem.eql(u8, found.table, column.table)) continue;
            if (!std.mem.eql(u8, name, column.name)) continue;
            read = true;
            try reader_make(maker, found);
        }
        if (!read) {
            const subject = try maker.print("{s}.{s}", .{ column.table, column.name });
            try maker.add(.reads, subject, "NO ACTION OR WORKER READS IT");
        }
        const last = index + 1 == facts.columns.len or
            !std.mem.eql(u8, facts.columns[index + 1].table, column.table);
        if (!last) continue;
        for (facts.reads) |*found| {
            if (!std.mem.eql(u8, found.table, column.table)) continue;
            if (found.column) |name| {
                if (column_known(facts, found.table, name)) continue;
            }
            try reader_make(maker, found);
        }
    }
}

fn column_known(facts: *const Facts, table: []const u8, name: []const u8) bool {
    for (facts.columns) |*column| {
        if (!std.mem.eql(u8, column.table, table)) continue;
        if (std.mem.eql(u8, column.name, name)) return true;
    }
    return false;
}

fn reader_make(maker: *Maker, found: *const audit_facts.Read) !void {
    const subject = try maker.print("{s}{s}{s} {s}  {s}", .{
        found.table,  if (found.column == null) "" else ".", found.column orelse "",
        found.action, found.file,
    });
    if (found.through.len > 0) {
        const through = try std.mem.join(maker.arena, ", ", found.through);
        return maker.add(.reads, subject, try maker.print("through {s}", .{through}));
    }
    try maker.add(.reads, subject, if (found.column == null)
        "whether it has rows, or how many"
    else
        "in its SQL");
}

fn queries_make(maker: *Maker) !void {
    for (maker.facts.queries) |*found| {
        const subject = try maker.print("{s} {s}  {s}", .{ found.action, found.name, found.file });
        try maker.add(.query, subject, found.how);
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
    var head_buffer: [16]u8 = undefined;
    const kind = try std.fmt.bufPrint(&head_buffer, "{s:<8} ", .{@tagName(line.kind)});
    try writer.print("{s}{s}", .{ kind, line.subject });
    if (line.outcome.len == 0) return;
    const width = kind.len + (std.unicode.utf8CountCodepoints(line.subject) catch
        line.subject.len);
    try writer.writeByteNTimes(' ', if (width + 2 < outcome_column) outcome_column - width else 2);
    try writer.writeAll(line.outcome);
}

/// The spaces between a line's beginning, `head`, and its outcome.
fn outcome_pad(writer: anytype, head: []const u8) !void {
    const width = std.unicode.utf8CountCodepoints(head) catch head.len;
    try writer.writeByteNTimes(' ', if (width + 2 < outcome_column) outcome_column - width else 2);
}

// =====================================================================
// This list and the one accepted before
// =====================================================================

pub const Difference = struct {
    /// Steps the accepted list does not have.
    steps_new: []const Line,
    /// What it has as reached, and no test reaches now.
    lost: []const Lost,

    pub fn none(difference: *const Difference) bool {
        return difference.steps_new.len == 0 and difference.lost.len == 0;
    }
};

/// A line of the accepted list that says a test got there, where none
/// does now.
pub const Lost = struct {
    /// `<kind> <subject>`, its spaces made one.
    key: []const u8,
    /// The line up to its outcome, as the accepted list has it.
    head: []const u8,
    /// `reached by a.test`.
    outcome: []const u8,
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
    var before: std.StringArrayHashMapUnmanaged(Lost) = .empty;
    var texts = std.mem.splitScalar(u8, accepted, '\n');
    while (texts.next()) |text_whole| {
        const text = std.mem.trimRight(u8, text_whole, "\r");
        if (std.mem.startsWith(u8, text, @tagName(Kind.note))) continue;
        const mark = for (marks) |mark| {
            if (std.mem.lastIndexOf(u8, text, mark)) |at| break at;
        } else continue;
        var head = std.mem.trimRight(u8, text[0..mark], " ");
        // A list that waited: what was lost then was accepted before it,
        // and a step that was new never was.
        if (std.mem.endsWith(u8, head, waiting_lost)) {
            head = std.mem.trimRight(u8, head[0 .. head.len - waiting_lost.len], " ");
        } else if (std.mem.endsWith(u8, head, waiting_new)) {
            continue;
        }
        const key = try spaces_one(arena, head);
        try before.put(arena, key, .{ .key = key, .head = head, .outcome = text[mark + 1 ..] });
    }
    var steps_new: std.ArrayListUnmanaged(Line) = .empty;
    var now: std.StringHashMapUnmanaged(bool) = .empty;
    for (lines) |*line| {
        const key = try line_key(arena, line);
        try now.put(arena, key, line.reached);
        if (line.kind != .step or !line.reached) continue;
        if (!before.contains(key)) try steps_new.append(arena, line.*);
    }
    var lost: std.ArrayListUnmanaged(Lost) = .empty;
    for (before.keys(), before.values()) |key, found| {
        const still = now.get(key) orelse !step_possible(facts, key);
        if (!still) try lost.append(arena, found);
    }
    return .{ .steps_new = steps_new.items, .lost = lost.items };
}

fn line_key(arena: std.mem.Allocator, line: *const Line) ![]const u8 {
    return spaces_one(arena, try std.mem.concat(arena, u8, &.{
        @tagName(line.kind), " ", line.subject,
    }));
}

/// The list while `difference` waits for a person: every line of `lines`,
/// which is what the tests reach now, and each line that waits marked so.
/// The next run reads it as the list accepted before it (`compare`), and
/// finds the same difference. A step no test took this time has no line
/// of its own: it is put with its column's.
pub fn text_waiting(
    arena: std.mem.Allocator,
    lines: []const Line,
    difference: *const Difference,
) ![]const u8 {
    assert(!difference.none());
    var waiting: std.ArrayListUnmanaged(Line) = .empty;
    var lost_written: u32 = 0;
    for (lines) |*line| {
        var marked = line.*;
        const key = try line_key(arena, line);
        const new = line.kind == .step and for (difference.steps_new) |*step| {
            if (std.mem.eql(u8, step.subject, line.subject)) break true;
        } else false;
        if (new) {
            assert(line.reached);
            marked.outcome = try std.mem.concat(arena, u8, &.{ waiting_new, " ", line.outcome });
        } else for (difference.lost) |*lost| {
            if (!std.mem.eql(u8, lost.key, key)) continue;
            assert(!line.reached);
            marked.outcome = try std.mem.concat(arena, u8, &.{ waiting_lost, " ", lost.outcome });
            lost_written += 1;
        }
        try waiting.append(arena, marked);
    }
    for (difference.lost) |*lost| {
        const written = for (lines) |*line| {
            if (std.mem.eql(u8, lost.key, try line_key(arena, line))) break true;
        } else false;
        if (written) continue;
        // A step: only a step that is possible still is lost with no line.
        assert(std.mem.startsWith(u8, lost.key, "step "));
        const subject = std.mem.trimLeft(u8, lost.head[@tagName(Kind.step).len..], " ");
        const column_end = std.mem.indexOfScalar(u8, subject, ' ').?;
        try waiting.insert(arena, step_place(waiting.items, subject[0 .. column_end + 1]), .{
            .kind = .step,
            .subject = subject,
            .outcome = try std.mem.concat(arena, u8, &.{ waiting_lost, " ", lost.outcome }),
        });
        lost_written += 1;
    }
    assert(lost_written == difference.lost.len);
    return text_of(arena, waiting.items);
}

/// Where a step that no test took this time is written: after the steps
/// of its column that were seen, before what is said of those that were
/// not. `column` ends in a space.
fn step_place(lines: []const Line, column: []const u8) usize {
    assert(column[column.len - 1] == ' ');
    var after: usize = lines.len;
    for (lines, 0..) |*line, index| {
        if (line.kind != .step or !std.mem.startsWith(u8, line.subject, column)) continue;
        if (!line.reached and !std.mem.startsWith(u8, line.outcome, waiting_lost)) return index;
        after = index + 1;
    }
    return after;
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
        try more_write(writer, steps_new.len, path);
        try writer.print("  = why: rows now go where none was seen to go: a person says whether " ++
            "they may\n  = help: if they may: `{s}`; if not, correct the action\n", .{accept});
    }
    const lost = difference.lost;
    if (lost.len == 0) return;
    try writer.print("error[reach_lost]: no test reaches {d} {s} of {s} that one reached\n", .{
        lost.len, build_diagnostic.plural(@intCast(lost.len), "line", "lines"), path,
    });
    for (lost[0..@min(lost.len, differences_shown_max)]) |*found| {
        try writer.print("  {s}", .{found.head});
        try outcome_pad(writer, found.head);
        try writer.print("{s}\n", .{found.outcome});
    }
    try more_write(writer, lost.len, path);
    try writer.print("  = why: a test is gone or does something else, or an action changed\n" ++
        "  = help: write a test that gets there, or, if none is to: `{s}`\n", .{accept});
}

/// The rest are not shown, and are not to be looked for by comparing two
/// files: the list has each line that waits, marked.
fn more_write(writer: anytype, count: usize, path: []const u8) !void {
    if (count <= differences_shown_max) return;
    try writer.print("  and {d} more: `grep \"NOT ACCEPTED\" {s}` shows every one\n", .{
        count - differences_shown_max, path,
    });
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

fn test_tests(names: []const []const u8) Tests {
    var tests: Tests = .{};
    for (names, 0..) |name, at| tests.add(name, @intCast(at));
    return tests;
}

const test_facts: Facts = .{
    .statuses = &.{
        .{ .action = "buy", .status = "ok", .file = "src/buy.ts" },
        .{ .action = "buy", .status = "sold_out", .file = "src/buy.ts" },
        .{ .action = "buy", .status = "odd", .file = "src/buy.ts", .keeps = true },
        .{ .action = "forget", .status = "ok", .file = "src/forget.ts" },
    },
    // `forget` does too, through a helper.
    .pack_deletes = &.{
        .{ .action = "purge", .file = "src/purge.ts" },
        .{ .action = "buy", .file = "src/buy.ts" },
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
    .reads = &.{
        .{
            .table = "orders",
            .column = null,
            .action = "count",
            .file = "src/count.ts",
            .through = &.{},
        },
        .{
            .table = "orders",
            .column = "rowid",
            .action = "newest",
            .file = "src/newest.ts",
            .through = &.{},
        },
        .{
            .table = "orders",
            .column = "state",
            .action = "charge",
            .file = "src/charge.ts",
            .through = &.{},
        },
        .{
            .table = "orders",
            .column = "state",
            .action = "purge",
            .file = "src/purge.ts",
            .through = &.{ "trigger kept", "a foreign key" },
        },
    },
    .queries = &.{
        .{ .action = "buy", .name = "stock", .file = "src/buy.ts", .how = "reads all of stock" },
        .{ .action = "buy", .name = "stock", .file = "src/buy.ts", .how = "sorts for ORDER BY" },
    },
    .unread = &.{.{ .place = "search", .why = "is no plain table" }},
};

fn test_seen(arena: std.mem.Allocator, steps: []const Step) !Seen {
    var seen: Seen = .{
        .asserts = try arena.alloc(Tests, test_facts.asserts.len),
        // `charge` names `buy` when it is done: of its statuses, `ok` saves
        // and `odd` keeps what it wrote.
        .named = &.{.{ .worker = "charge", .action = "buy", .failure = "charge_failed" }},
    };
    @memset(seen.asserts, .{});
    seen.asserts[1].add("b.test", null);
    try seen.statuses.put(arena, "buy ok", test_tests(&.{
        "a.test", "a.test", "b.test", "c.test", "d.test",
    }));
    try seen.pack_deletes.put(arena, "buy", test_tests(&.{"a.test"}));
    try seen.pack_deletes.put(arena, "forget", test_tests(&.{ "a.test", "b.test" }));
    try seen.steps.appendSlice(arena, steps);
    var left: Tests = .{};
    for ([_][]const u8{ "a.test", "b.test" }) |name| left.add(name, null);
    try seen.left.put(arena, "charge", left);
    return seen;
}

const test_steps = [_]Step{
    .{
        .column = 0,
        .from = .{ .text = "" },
        .to = .{ .text = "paid" },
        .action = "pay",
        .tests = .{ .names = .{ "b.test", "", "" }, .count = 1, .steps = .one },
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
        \\rule buy ok src/buy.ts reached by a.test, b.test, c.test and more
        \\rule buy sold_out src/buy.ts NOT REACHED
        \\rule buy odd src/buy.ts NOT REACHED
        \\rule forget ok src/forget.ts NOT REACHED
        \\rule purge deletes a packed file src/purge.ts NOT REACHED
        \\rule buy deletes a packed file src/buy.ts reached by a.test, once
        \\rule forget deletes a packed file src/forget.ts reached by a.test, b.test
        \\rule charge given src/charge.ts NOT REACHED
        \\rule charge left running src/charge.ts at the end of a.test, b.test
        \\rule charge ends buy sold_out src/buy.ts nothing saved, and `charge_failed` did not run
        \\rule src/buy.ts assert(n > 0) NOT RUN in a test
        \\rule src/buy.ts assert(n > 0) #2 ran in b.test
        \\rule src/charge.ts assert(paid) NOT RUN: a worker's code does not run in a test
        \\rule orders CHECK (state IN ('', 'paid', 'a b')) schema.sql held by the database
        \\writes orders.state buy src/buy.ts in a new row
        \\writes orders.state pay src/pay.ts in a row there is
        \\writes orders.state fix src/fix.ts in a new row, and in one there is
        \\writes orders.note NO ACTION WRITES IT
        \\deletes orders purge src/purge.ts its rows
        \\reads orders.state charge src/charge.ts in its SQL
        \\reads orders.state purge src/purge.ts through trigger kept, a foreign key
        \\reads orders.note NO ACTION OR WORKER READS IT
        \\reads orders count src/count.ts whether it has rows, or how many
        \\reads orders.rowid newest src/newest.ts in its SQL
        \\query buy stock src/buy.ts reads all of stock
        \\query buy stock src/buy.ts sorts for ORDER BY
        \\step orders.state (new) -> "" buy seen in a.test, b.test
        \\step orders.state "" -> paid pay seen in b.test, once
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
        tests.add(name, 0);
    }
    var text: std.ArrayListUnmanaged(u8) = .empty;
    defer text.deinit(testing.allocator);

    try tests.write(text.writer(testing.allocator));
    try testing.expectEqualStrings("sign_in.steps, a.test", text.items);

    for ([_][]const u8{ "b.test", "sign_in.steps", "a.test", "c.test" }) |name| tests.add(name, 0);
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
    try testing.expect(std.mem.startsWith(u8, lost.lost[0].head, "rule     buy ok"));
    try testing.expect(std.mem.startsWith(u8, lost.lost[1].head, "step     orders.state (new)"));
    try testing.expectEqualStrings("seen in a.test, b.test", lost.lost[1].outcome);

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
        .lost = &[_]Lost{.{
            .key = "rule buy ok",
            .head = "rule buy ok",
            .outcome = "reached by a.test",
        }} ** (differences_shown_max + 1),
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
    ++ ("  rule buy ok" ++ " " ** 61 ++ "reached by a.test\n") ** differences_shown_max ++
        \\  and 1 more: `grep "NOT ACCEPTED" audit.txt` shows every one
        \\  = why: a test is gone or does something else, or an action changed
        \\  = help: write a test that gets there, or, if none is to: `mv a b`
        \\
    , text.items);
}

test "audit list: one step that got there is said, and an assert is not known to be one" {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    defer text.deinit(testing.allocator);

    var tests: Tests = .{};
    tests.add("a.test", 40);
    tests.add("a.test", 40);
    try tests.write(text.writer(testing.allocator));
    try testing.expectEqualStrings("a.test, once", text.items);

    // Another step of the same test, and the same place in another file.
    for ([_]struct { []const u8, u32 }{ .{ "a.test", 90 }, .{ "b.test", 40 } }) |second| {
        var several: Tests = .{};
        several.add("a.test", 40);
        several.add(second[0], second[1]);
        text.clearRetainingCapacity();
        try several.write(text.writer(testing.allocator));
        try testing.expect(std.mem.indexOf(u8, text.items, "once") == null);
    }

    var ran: Tests = .{};
    ran.add("a.test", null);
    text.clearRetainingCapacity();
    try ran.write(text.writer(testing.allocator));
    try testing.expectEqualStrings("a.test", text.items);
}

test "audit list: a rule only tests of kept rows reach says so, and the list says what it means" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const note = "\nnote     `reached from kept rows by`: ";
    // No test of kept rows: the list is as it was, with no word of them.
    const plain = try test_seen(arena, &test_steps);
    const plain_text = try text_of(arena, try lines_make(arena, &test_facts, &plain));
    try testing.expect(std.mem.indexOf(u8, plain_text, "kept rows") == null);

    // A rule a test from nothing reaches too is reached, as any other.
    var both = try test_seen(arena, &test_steps);
    var old: Tests = .{ .from_kept = true };
    old.add("old.test", 40);
    try both.statuses.put(arena, "buy sold_out", old);
    both.statuses.getPtr("buy ok").?.from_kept = true;
    both.statuses.getPtr("buy ok").?.from_new = true;
    const lines = try lines_make(arena, &test_facts, &both);
    const text = try text_of(arena, lines);
    try testing.expect(std.mem.indexOf(u8, text, " reached by a.test, b.test, c.test") != null);
    try testing.expect(std.mem.indexOf(u8, text, "reached from kept rows by old.test, once\n") !=
        null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, note));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, text, "from kept rows by"));
    // Every note stands before the first rule.
    try testing.expect(std.mem.indexOf(u8, text, note).? < std.mem.indexOf(u8, text, "\nrule ").?);

    // Read back, it is the same list: nothing waits, and nothing is lost.
    try testing.expect((try compare(arena, &test_facts, text, lines)).none());
    // The test from nothing that comes to reach it is no loss either.
    both.statuses.getPtr("buy sold_out").?.from_new = true;
    const wider = try lines_make(arena, &test_facts, &both);
    try testing.expect(std.mem.indexOf(u8, try text_of(arena, wider), "kept rows") == null);
    try testing.expect((try compare(arena, &test_facts, text, wider)).none());
    // And the rule no test reaches any more is lost, in these words too.
    _ = both.statuses.remove("buy sold_out");
    const fewer = try lines_make(arena, &test_facts, &both);
    const lost = try compare(arena, &test_facts, text, fewer);
    try testing.expectEqual(@as(usize, 1), lost.lost.len);
    try testing.expectEqualStrings("rule buy sold_out src/buy.ts", lost.lost[0].key);
}

test "audit list: a field of a worker's data that no test tells from another column" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var seen = try test_seen(arena, &test_steps);
    try seen.given.put(arena, "charge", test_tests(&.{"a.test"}));
    seen.alike = &.{.{
        .worker = "charge",
        .field = "amount",
        .columns = "orders.total, orders.paid",
    }};
    const text = try text_of(arena, try lines_make(arena, &test_facts, &seen));
    const start = std.mem.indexOf(u8, text, "rule     charge given").?;
    var lines = std.mem.tokenizeScalar(u8, text[start..], '\n');
    try testing.expectEqualStrings(
        "rule charge given src/charge.ts reached by a.test, once",
        try spaces_one(arena, lines.next().?),
    );
    try testing.expectEqualStrings(
        "rule charge given amount src/charge.ts NOT TOLD APART: orders.total, orders.paid",
        try spaces_one(arena, lines.next().?),
    );
}

test "audit list: a list in the words of before is compared, and not taken for an empty one" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const seen = try test_seen(arena, &test_steps);
    const lines = try lines_make(arena, &test_facts, &seen);
    const now = try text_of(arena, lines);
    const middle = try std.mem.replaceOwned(u8, arena, now, " reached by ", " tested by ");
    const before = try std.mem.replaceOwned(u8, arena, middle, "NOT REACHED", "NOT TESTED");
    try testing.expect(!std.mem.eql(u8, now, before));
    // The same tests: nothing waits, and the file is written anew.
    try testing.expect((try compare(arena, &test_facts, before, lines)).none());
    // And what it had as tested, which no test reaches now, is lost.
    var fewer = try test_seen(arena, &test_steps);
    _ = fewer.statuses.remove("buy ok");
    const fewer_lines = try lines_make(arena, &test_facts, &fewer);
    const lost = try compare(arena, &test_facts, before, fewer_lines);
    try testing.expectEqual(@as(usize, 1), lost.lost.len);
    try testing.expectEqualStrings("rule buy ok src/buy.ts", lost.lost[0].key);
}

test "audit list: a list of before `reads` lines is taken as it is: nothing waits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const seen = try test_seen(arena, &test_steps);
    const lines = try lines_make(arena, &test_facts, &seen);
    var before: std.ArrayListUnmanaged(u8) = .empty;
    var reads: u32 = 0;
    for (lines) |*line| {
        if (line.kind == .reads) reads += 1 else {
            try line_write(before.writer(arena), line);
            try before.append(arena, '\n');
        }
    }
    try testing.expectEqual(@as(u32, 5), reads);
    try testing.expect((try compare(arena, &test_facts, before.items, lines)).none());
}

test "audit list: while it waits it says what is reached now, and waits the same" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    // Accepted: `buy ok` reached and both steps seen. Now: `buy sold_out`
    // is reached, which it was not; `buy ok` and the step of `buy` are lost,
    // as is the step of `pay`, which `fix` now takes in its place.
    const accepted_seen = try test_seen(arena, &test_steps);
    const accepted = try text_of(arena, try lines_make(arena, &test_facts, &accepted_seen));
    var now_seen = try test_seen(arena, &.{.{
        .column = 0,
        .from = .{ .text = "" },
        .to = .{ .text = "paid" },
        .action = "fix",
        .tests = test_tests(&.{"c.test"}),
    }});
    _ = now_seen.statuses.remove("buy ok");
    try now_seen.statuses.put(arena, "buy sold_out", test_tests(&.{"c.test"}));
    const lines = try lines_make(arena, &test_facts, &now_seen);
    const difference = try compare(arena, &test_facts, accepted, lines);
    try testing.expectEqual(@as(usize, 1), difference.steps_new.len);
    try testing.expectEqual(@as(usize, 3), difference.lost.len);

    const waiting = try text_waiting(arena, lines, &difference);
    var found: std.ArrayListUnmanaged(u8) = .empty;
    var texts = std.mem.tokenizeScalar(u8, waiting[std.mem.indexOf(u8, waiting, "rule").?..], '\n');
    while (texts.next()) |line| {
        if (!std.mem.startsWith(u8, line, "rule     buy") and
            !std.mem.startsWith(u8, line, "step")) continue;
        // `LOST` for the words of a line that was lost, which are long.
        const plain = try spaces_one(arena, line);
        const short = try std.mem.replaceOwned(u8, arena, plain, waiting_lost, "LOST");
        try found.appendSlice(arena, short);
        try found.append(arena, '\n');
    }
    try testing.expectEqualStrings(
        \\rule buy ok src/buy.ts LOST reached by a.test, b.test, c.test and more
        \\rule buy sold_out src/buy.ts reached by c.test, once
        \\rule buy odd src/buy.ts NOT REACHED
        \\rule buy deletes a packed file src/buy.ts reached by a.test, once
        \\step orders.state "" -> paid fix NOT ACCEPTED: seen in c.test, once
        \\step orders.state (new) -> "" buy LOST seen in a.test, b.test
        \\step orders.state "" -> paid pay LOST seen in b.test, once
        \\step orders.state buy NOT SEEN: it writes this column, and no test saw it change
        \\step orders.state pay NOT SEEN: it writes this column, and no test saw it change
        \\step orders.state purge NOT SEEN: it deletes these rows, and no test saw one go
        \\step orders.state "" NEVER ENTERED in a test, and left
        \\step orders.state paid NEVER LEFT in a test
        \\step orders.state "a\nb" NEVER ENTERED in a test
        \\
    , found.items);

    // Pair: read as the accepted list, it waits for the same, and what the
    // tests reached before it waited is accepted as it was.
    const again = try compare(arena, &test_facts, waiting, lines);
    try testing.expectEqual(@as(usize, 1), again.steps_new.len);
    try testing.expectEqualStrings(difference.steps_new[0].subject, again.steps_new[0].subject);
    try testing.expectEqual(difference.lost.len, again.lost.len);
    for (difference.lost) |*lost| {
        const kept = for (again.lost) |*other| {
            if (std.mem.eql(u8, lost.key, other.key)) break other;
        } else return error.TestUnexpectedResult;
        try testing.expectEqualStrings(lost.outcome, kept.outcome);
    }
    try testing.expectEqualStrings(waiting, try text_waiting(arena, lines, &again));
    // Accepted, nothing waits.
    const clean = try text_of(arena, lines);
    try testing.expect((try compare(arena, &test_facts, clean, lines)).none());
    try testing.expect(std.mem.indexOf(u8, clean, "NOT ACCEPTED: ") == null);
}
