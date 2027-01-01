//! What `kissly check` says of a written test that failed: the step,
//! from its line to the one that does not hold, what was found in its
//! place, and what a developer looks for next: what the page says, what
//! the step wrote, what else ran in it, and how to run its call again.
//!
//!     failed: the stock is back after a cancel
//!       --> tests/cancel.test:14:8
//!        |
//!     13 | expect SELECT inventory FROM products WHERE id = $lamp
//!     14 |     -> 5
//!        |        ^ the row holds 3
//!        |
//!        = wrote: line 11, cancel_order, was the last to write what this reads:
//!            UPDATE orders SET status = 'cancelled' WHERE id = $order
//!        = again: kissly replay --data=framework/check/runs/cancel 3f9a0c51d2aa
//!
//! One that `check` made itself (`check_random.zig`) ends with how it is
//! kept: `= keep: mv ...`.
//!
//! It looks as the build's errors do (`build_diagnostic.zig`), in plain
//! text, and says one thing for each test. The same failure is the same
//! text, whenever and wherever the test runs.

const std = @import("std");
const assert = std.debug.assert;
const build_diagnostic = @import("build_diagnostic.zig");
const check_steps = @import("check_steps.zig");
const failure_record = @import("dte/failure_record.zig");
const failure_words = @import("dte/failure_words.zig");
const pack_name = @import("dte/pack_name.zig");
const parse = @import("dte/parse.zig");
const protocol = @import("dte/protocol.zig");
const sim_records = @import("sim_records.zig");
const stdx = @import("stdx");

const DispatchId = @import("dte/pending_dispatch.zig").DispatchId;
const TableSet = @import("dte/storage.zig").TableSet;
const Word = check_steps.Word;

/// The most characters of a label or a line of a note.
const words_size_max = 2_000;

/// The most lines of a page, or of what a handler threw, that are
/// shown: the first says what kind of page it is, and a list's rows
/// after these would be the developer's to scroll past.
pub const lines_shown_max = 12;
const line_size_max = 400;

/// The lines of a test `check` made that are shown whole: a screen. Of a
/// longer one, the step that failed.
const lines_found_max = 40;

/// The most lines to add that are shown of one test: a screen. The rest
/// are counted, and shown by the next run.
const additions_shown_max = 20;

/// The most writes shown of one step, the last ones: they are what the
/// database holds. A handle makes at most 21, and a cron of every minute
/// 60 in an hour.
const writes_shown_max = 8;

/// The most characters of a write shown, and of a text in it.
const write_size_max = 400;
const write_text_size_max = 60;

/// The digits of a reference shown: enough that no two operations of a
/// test share them (`failures_command.prefix_min` is 8).
const reference_digits = 12;

/// A `$name` and its value.
pub const Name = struct {
    name: []const u8,
    /// What it is where it is written: a list's `$code` is `$code_2` in a
    /// test that plays the list twice.
    shown: []const u8,
    value: check_steps.Value,
};

/// The name whose value this text is, as it is written.
pub fn name_of(names: []const Name, text: []const u8) ?[]const u8 {
    for (names) |*known| {
        if (known.value == .text and std.mem.eql(u8, known.value.text, text)) return known.shown;
    }
    return null;
}

/// An operation the server ran, and what it answered.
pub const Operation = struct {
    kind: failure_record.SlotKind,
    action: []const u8,
    reference: u128,
    /// Its CALL is on record: `replay` can run it.
    replayable: bool = false,
    /// The worker's run it was submitted for; an op of 0 for any other.
    dispatch: DispatchId = .{ .op = 0, .index = 0 },
    answer: Answer = .none,
    /// The names of the packed files it deleted.
    deletes: []const []const u8 = &.{},
    /// How many runs in a row it stands for, itself the last of them:
    /// those of a cron that ran again and again as time passed
    /// (`check_run.Runner.operations_fold`).
    times: u32 = 1,

    pub const Answer = union(enum) {
        /// None is on record.
        none,
        status: []const u8,
        failed: struct { cause: failure_record.Cause, text: []const u8 },
    };

    pub fn failed(operation: *const Operation) bool {
        return operation.answer != .status;
    }

    /// Its `route` turned the request away, for what the request held: no
    /// action ran, and that may be right.
    pub fn refused(operation: *const Operation) bool {
        return operation.answer == .failed and operation.answer.failed.cause.of_visitor();
    }

    /// Its status, or that it gave none and why.
    pub fn answer_words(operation: *const Operation) []const u8 {
        return switch (operation.answer) {
            .none => "nothing",
            .status => |status| status,
            .failed => |found| cause_words(found.cause),
        };
    }
};

/// Why an operation gave no status (`failure_words.zig`), and that what
/// it wrote is gone, where it wrote.
pub fn cause_words(cause: failure_record.Cause) []const u8 {
    return switch (cause) {
        inline else => |known| comptime failure_words.of(known).what ++
            if (failure_words.rolled_back(known)) ", and nothing of it is saved" else "",
    };
}

pub const Failure = struct {
    /// Which step, from 0.
    step: u32,
    /// The part of the test that does not hold.
    at: Word,
    label: []const u8,
    /// One more line, when the label's needs one.
    note: ?[]const u8 = null,
    /// The page the step was answered with, where it says more.
    page: ?[]const u8 = null,
    /// What the handlers printed in the step (`check_printed.zig`).
    printed: ?[]const u8 = null,
    /// The requests the open pages sent in the step, a line each, and
    /// what the browser's engine reported in them (`check_pages.zig`).
    sent: ?[]const u8 = null,
    reports: ?[]const u8 = null,
    /// The step whose writes matter: the last that wrote what a SELECT
    /// read; null when none did. For any other step, itself.
    wrote: ?u32 = null,
    wrote_sought: bool = false,
    /// The step is right, and is where what is wrong began: what it
    /// wrote and ran is not shown.
    begun_here: bool = false,
    /// The operation whose CALL had no answer when the handlers' process
    /// ended. Its record is written when the run's server stops, so no step
    /// has it.
    held: ?u128 = null,
    /// The lines the test lacks, each to be pasted as it is shown.
    additions: []const Addition = &.{},
    /// The test's `$names` and their values, as they were.
    names: []const Name,
    /// The step did all it does, and only what was expected of it does
    /// not hold: the server and the run's `$names` are as after a step
    /// that held. A test ends at its first failure all the same; `repl`
    /// (`repl.zig`) goes on after one of these, and ends at any other.
    step_whole: bool = false,

    pub fn noted(failure: Failure, note: []const u8) Failure {
        assert(failure.note == null);
        var with = failure;
        with.note = note;
        return with;
    }

    pub fn whole(failure: Failure) Failure {
        assert(!failure.step_whole);
        var with = failure;
        with.step_whole = true;
        return with;
    }
};

/// A line a step of the test lacks.
pub const Addition = struct {
    /// From 0.
    step: u32,
    /// Whole: a line cut short is not one to paste.
    text: []const u8,
};

/// What a step came to.
pub const StepRun = struct {
    /// The operations it ran, in the order they began: of the runs that
    /// time's passing gave, those that say something the ones before do
    /// not (`check_run.Runner.operations_fold`).
    operations: []const Operation = &.{},
    /// How many it ran, those that are not kept with them.
    ran: u32,
    /// The text of its page, for a request.
    page: ?[]const u8 = null,
    /// How long the log was after it.
    log_end: u64,
    /// The number of the log's next entry after it: a worker is known
    /// by the entry that dispatched it.
    log_op_next: u64,
    /// How many transactions had committed after it.
    commits_end: u64,
    /// For a worker's end: what the worker was given.
    given: ?Given = null,
};

/// The data a worker was asked for with, and the id.
pub const Given = struct {
    id: u128,
    /// The run that ended: two workers that end in one step, with one
    /// failure action, are told apart by it (`Operation.dispatch`).
    run: DispatchId,
    /// One JSON object.
    data: []const u8,
    /// The same, as a test says it after `given` (`given_text`).
    text: []const u8,
};

/// The step in which one of the tables was last written; null when none
/// was in the test. `written_at` holds, for each table, how many
/// transactions had committed with its last write.
pub fn step_wrote_last(
    tables: TableSet,
    written_at: []const u64,
    commits_start: u64,
    steps: []const StepRun,
) ?u32 {
    var last: u64 = 0;
    var rest = tables;
    while (rest != 0) : (rest &= rest - 1) last = @max(last, written_at[@ctz(rest)]);
    if (last <= commits_start) return null;
    for (steps, 0..) |*step, index| {
        if (step.commits_end >= last) return @intCast(index);
    }
    unreachable;
}

/// What a failure is written from: the test, and what its run left.
pub const Context = struct {
    file: build_diagnostic.File,
    written: *const check_steps.Test,
    /// Those played, the last of which failed.
    steps: []const StepRun,
    /// How long the log was before the first.
    log_start: u64,
    log: []const u8,
    /// The folder of the run's data, as a command names it.
    data: []const u8,
    /// For a test `check` made: the command that keeps it.
    keep: ?[]const u8 = null,
};

pub fn write(writer: anytype, context: *const Context, failure: *const Failure) !void {
    const step = &context.written.steps[failure.step];
    const file = file_of(context, step);
    assert(failure.at.end() <= file.content.len);
    const line = build_diagnostic.location(file.content, failure.at.at).line;
    const gutter = build_diagnostic.line_number_width(line);

    try writer.writeAll("failed: ");
    try build_diagnostic.printable_write(writer, context.written.name.text, words_size_max);
    try writer.writeAll("\n");
    // Of a test that `check` made, every step: nobody has read it. It
    // plays no list.
    if (context.keep != null) assert(step.played == null);
    const whole = context.keep != null and line <= lines_found_max;
    const from = if (whole) context.written.steps[0].line.at else step.line.at;
    try build_diagnostic.place_caret_from_write(writer, gutter, file, from, .{
        .start = failure.at.at,
        .end = failure.at.end(),
    });
    try build_diagnostic.printable_write(writer, failure.label, words_size_max);
    try writer.writeAll("\n");
    try build_diagnostic.gutter_write(writer, gutter);
    try writer.writeAll("\n");
    if (step.played) |played| {
        try build_diagnostic.gutter_note(writer, gutter, "played");
        try writer.print("{s}:{d}: ", .{ context.file.path, line_of(context.file, played.line) });
        try build_diagnostic.printable_write(writer, played.line.text, line_size_max);
        try writer.writeAll("\n");
    }
    if (failure.note) |note| {
        try lines_write(writer, gutter, "note", note);
    }
    const operations = context.steps[failure.step].operations;
    var shown: []const u8 = "";
    for (operations) |*operation| {
        if (operation.answer != .failed) continue;
        const text = operation.answer.failed.text;
        // A cron that throws the same at each of its times: once.
        if (std.mem.eql(u8, text, shown)) continue;
        shown = text;
        if (text.len > 0) try lines_write(writer, gutter, operation.action, text);
    }
    if (failure.printed) |printed| try lines_write(writer, gutter, "printed", printed);
    if (failure.page) |page| {
        try lines_write(writer, gutter, "page", if (page.len == 0) "empty" else page);
    }
    if (failure.sent) |sent| try lines_write(writer, gutter, "sent", sent);
    if (failure.reports) |reports| try lines_write(writer, gutter, "reports", reports);
    try additions_write(writer, gutter, context, failure);
    if (failure.begun_here) return writer.writeAll("\n");
    try wrote_write(writer, gutter, context, failure);
    try ran_write(writer, gutter, &context.steps[failure.wrote orelse failure.step]);
    try again_write(writer, gutter, context, failure);
    if (context.keep) |command| {
        try build_diagnostic.gutter_note(writer, gutter, "keep");
        try writer.print("{s}\n", .{command});
    }
    try writer.writeAll("\n");
}

/// The lines the test lacks, each under the place it goes to, and whole.
/// A list's step that a test plays more than once lacks one line.
fn additions_write(
    writer: anytype,
    gutter: u32,
    context: *const Context,
    failure: *const Failure,
) !void {
    const steps = context.written.steps;
    var shown: u32 = 0;
    var more: u32 = 0;
    for (failure.additions, 0..) |*addition, index| {
        const step = &steps[addition.step];
        const file = file_of(context, step);
        const again = for (failure.additions[0..index]) |*other| {
            const before = &steps[other.step];
            if (before.line.at != step.line.at) continue;
            if (std.mem.eql(u8, file_of(context, before).path, file.path)) break true;
        } else false;
        if (again) continue;
        if (shown == additions_shown_max) {
            more += 1;
            continue;
        }
        shown += 1;
        try build_diagnostic.gutter_note(writer, gutter, "add");
        try writer.print("under {s}:{d}\n", .{ file.path, line_of(file, step.line) });
        try line_begin(writer, gutter);
        try build_diagnostic.printable_write(writer, addition.text, std.math.maxInt(u32));
        try writer.writeAll("\n");
    }
    if (more == 0) return;
    try build_diagnostic.gutter_note(writer, gutter, "add");
    try writer.print("{d} more, which the next `check` shows\n", .{more});
}

/// The file a step is written in: its list's, or the test's.
fn file_of(context: *const Context, step: *const check_steps.Step) build_diagnostic.File {
    const played = step.played orelse return context.file;
    return .{ .path = played.path, .content = played.content };
}

fn line_of(file: build_diagnostic.File, word: Word) u32 {
    return build_diagnostic.location(file.content, word.at).line;
}

/// A step by its line, when the failure `beside` it is in the same file;
/// else by its file too, and by the line that played its list when that
/// is not the one shown.
fn step_place_write(
    writer: anytype,
    context: *const Context,
    step: *const check_steps.Step,
    beside: *const check_steps.Step,
) !void {
    const file = file_of(context, step);
    if (step.played == beside.played) {
        return writer.print("line {d}", .{line_of(file, step.line)});
    }
    try writer.print("{s}:{d}", .{ file.path, line_of(file, step.line) });
    const played = step.played orelse return;
    try writer.print(", played at {s}:{d},", .{
        context.file.path,
        line_of(context.file, played.line),
    });
}

/// A note of a text: of one line, after the note's name; of several,
/// each under it.
fn lines_write(writer: anytype, gutter: u32, note: []const u8, text: []const u8) !void {
    var lines = std.mem.splitScalar(u8, std.mem.trimRight(u8, text, "\n"), '\n');
    if (std.mem.indexOfScalar(u8, lines.buffer, '\n') == null) {
        try build_diagnostic.gutter_note(writer, gutter, note);
        try build_diagnostic.printable_write(writer, lines.buffer, line_size_max);
        return writer.writeAll("\n");
    }
    try writer.writeByteNTimes(' ', gutter + 1);
    try writer.print("= {s}:\n", .{note});
    var shown: u32 = 0;
    while (lines.next()) |line| : (shown += 1) {
        if (shown == lines_shown_max) {
            const more: u32 = @intCast(std.mem.count(u8, lines.rest(), "\n") + 2);
            try line_begin(writer, gutter);
            try writer.print("({d} more {s})\n", .{
                more,
                build_diagnostic.plural(more, "line", "lines"),
            });
            return;
        }
        try line_begin(writer, gutter);
        try build_diagnostic.printable_write(writer, line, line_size_max);
        try writer.writeAll("\n");
    }
}

fn line_begin(writer: anytype, gutter: u32) !void {
    try writer.writeByteNTimes(' ', gutter + "   = ".len);
}

/// What was written: by the step, or by the last one that wrote what
/// the step's SELECT read.
fn wrote_write(
    writer: anytype,
    gutter: u32,
    context: *const Context,
    failure: *const Failure,
) !void {
    if (failure.wrote_sought and failure.wrote == null) {
        try build_diagnostic.gutter_note(writer, gutter, "wrote");
        return writer.writeAll("nothing in this test has written what this reads\n");
    }
    const index = failure.wrote orelse failure.step;
    // Whether anything was: a step that only read needs no words.
    var count: u32 = 0;
    var entries = log_of(context, index);
    while (entries.next()) |entry| count += entry.header.write_count;
    if (count == 0) return;

    if (failure.wrote_sought) {
        const step = &context.written.steps[index];
        try build_diagnostic.gutter_note(writer, gutter, "wrote");
        try step_place_write(writer, context, step, &context.written.steps[failure.step]);
        try writer.writeAll(" was the last to write what this reads:\n");
    } else {
        try writer.writeByteNTimes(' ', gutter + 1);
        try writer.writeAll("= this step wrote:\n");
    }
    const passed_over = count -| writes_shown_max;
    if (passed_over > 0) {
        try line_begin(writer, gutter);
        try writer.print("({d} before these)\n", .{passed_over});
    }
    var number: u32 = 0;
    entries = log_of(context, index);
    while (entries.next()) |entry| {
        var writes = sim_records.Writes.of(&entry);
        while (writes.next()) |found| : (number += 1) {
            if (number < passed_over) continue;
            var buffer: [write_size_max * 2]u8 = undefined;
            var stream = std.io.fixedBufferStream(&buffer);
            // Cut where the buffer ends: longer than is shown.
            sql_write(stream.writer(), &found, failure.names) catch {};
            try line_begin(writer, gutter);
            try build_diagnostic.printable_write(writer, stream.getWritten(), write_size_max);
            try writer.writeAll("\n");
        }
    }
}

fn log_of(context: *const Context, step: u32) sim_records.Entries {
    const start = if (step == 0) context.log_start else context.steps[step - 1].log_end;
    return .{ .bytes = context.log[start..context.steps[step].log_end] };
}

/// Every operation of the step, when there is more than one: crons,
/// actions that workers named, and what failed. In the order they ran,
/// those alike that follow each other once, with their number.
pub fn ran_write(writer: anytype, gutter: u32, step: *const StepRun) !void {
    const operations = step.operations;
    assert(step.ran >= operations.len);
    if (step.ran < 2) return;
    try build_diagnostic.gutter_note(writer, gutter, "ran");
    var index: usize = 0;
    var shown: u32 = 0;
    var told: u32 = 0;
    while (index < operations.len) : (shown += 1) {
        // Those not kept are past the ones shown.
        if (shown == lines_shown_max) {
            try writer.print(", and {d} more", .{step.ran - told});
            break;
        }
        const operation = &operations[index];
        if (index > 0) try writer.writeAll(", then ");
        var alike: u32 = 0;
        while (index < operations.len) : (index += 1) {
            const next = &operations[index];
            if (!ran_same(operation, next)) break;
            alike += next.times;
        }
        told += alike;
        try writer.print("{s} ({s})", .{ operation.action, operation.answer_words() });
        if (alike > 1) try writer.print(" {d} times", .{alike});
    } else assert(told == step.ran);
    try writer.writeAll("\n");
}

/// Whether `ran_write` shows nothing of what comes after these: its
/// lines are full and one more has begun, so that an operation after them
/// changes the count of the rest and nothing else.
pub fn ran_full(operations: []const Operation) bool {
    var begun: u32 = 0;
    for (operations, 0..) |*operation, index| {
        if (index > 0 and ran_same(&operations[index - 1], operation)) continue;
        begun += 1;
        if (begun > lines_shown_max) return true;
    }
    return false;
}

/// Told as one: the same action, answered in the same words. Whether it
/// was a cron's or deleted a file is not told.
fn ran_same(a: *const Operation, b: *const Operation) bool {
    if (!std.mem.eql(u8, a.action, b.action)) return false;
    return std.mem.eql(u8, a.answer_words(), b.answer_words());
}

/// How to run the call again that this is about: the one that gave no
/// status, or the step's last.
fn again_write(
    writer: anytype,
    gutter: u32,
    context: *const Context,
    failure: *const Failure,
) !void {
    const operations = context.steps[failure.wrote orelse failure.step].operations;
    var again: ?*const Operation = null;
    for (operations) |*operation| {
        if (!operation.replayable) continue;
        again = operation;
        if (operation.failed()) break;
    }
    const held = failure.held orelse (again orelse return).reference;
    var digits: [32]u8 = undefined;
    const reference = std.fmt.bufPrint(&digits, "{x:0>32}", .{held}) catch unreachable;
    try build_diagnostic.gutter_note(writer, gutter, "again");
    const prefix = reference[0..reference_digits];
    try writer.print("kissly replay --data={s} {s}\n", .{ context.data, prefix });
}

/// What a test says after `given` for a worker that was given `data`: it
/// can be pasted, and then holds (`check_steps_fuzz.zig` holds the two to
/// each other).
pub fn given_text(
    arena: std.mem.Allocator,
    data: []const u8,
    names: []const Name,
) error{OutOfMemory}![]const u8 {
    assert(data.len <= check_steps.given_size_max);
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try data_write(text.writer(arena), data, names);
    if (text.items.len <= check_steps.given_size_max) return text.items;
    // Its spaces take it over what a `given` may hold. As the application
    // wrote it, it is under: an action can pass no more.
    return arena.dupe(u8, data);
}

/// Whether a line of `given_text` holds an id as its digits, or a file by
/// what the store calls it: the test has no name for it.
pub fn id_unnamed(given: []const u8) bool {
    var texts: check_steps.DataTexts = .{ .data = given };
    while (texts.next()) |found| {
        if (!found.is_key and id_is(found.text)) return true;
    }
    return false;
}

/// An id, or what a file is called: neither says anything to a person.
fn id_is(text: []const u8) bool {
    return stdx.parse_uuid(text) != null or std.mem.startsWith(u8, text, pack_name.prefix);
}

/// The data a worker was given, as a test writes it: a known id as its
/// `$name`, and a space after each comma and colon. Everything else is
/// as the application wrote it: `5` and `5.0` stay apart. `data` is
/// JSON (the server refuses any other).
pub fn data_write(writer: anytype, data: []const u8, names: []const Name) !void {
    var pos: usize = 0;
    while (pos < data.len) {
        switch (data[pos]) {
            ' ', '\t', '\r', '\n' => pos += 1,
            ',', ':' => |byte| {
                try writer.writeAll(&.{ byte, ' ' });
                pos += 1;
            },
            '"' => {
                const bounds = parse.json_string_bounds(data, pos).?;
                assert(bounds.first == pos + 1);
                const text = data[bounds.first..bounds.end];
                // Any other value is shown as it is, and not by a name that
                // has the same one.
                const after = std.mem.indexOfNonePos(u8, data, bounds.end + 1, " \t\r\n");
                // A field's own name is one, whatever it looks like.
                const is_key = after != null and data[after.?] == ':';
                const name = if (!is_key and id_is(text)) name_of(names, text) else null;
                if (name) |known| {
                    try writer.print("\"${s}\"", .{known});
                } else {
                    try writer.writeByte('"');
                    try string_write(writer, text);
                    try writer.writeByte('"');
                }
                pos = bounds.end + 1;
            },
            else => |byte| {
                try writer.writeByte(byte);
                pos += 1;
            },
        }
    }
    assert(pos == data.len);
}

/// What is between the quotes of a JSON string, in the same JSON but for
/// what would read as another here: a `$` that a name follows, which a
/// test would take for a value, and a character no terminal shows.
fn string_write(writer: anytype, text: []const u8) !void {
    var pos: usize = 0;
    while (pos < text.len) {
        const character = build_diagnostic.character_at(text[pos..]);
        const name = if (check_steps.name_next(text, pos)) |found| found.start == pos else false;
        const bytes = text[pos..][0..character.size];
        pos += character.size;
        if (!name and character.printable) {
            try writer.writeAll(bytes);
            continue;
        }
        // Not UTF-8: no JSON the server took holds it.
        const point = std.unicode.utf8Decode(bytes) catch unreachable;
        // Every character that is not shown is in the first plane.
        try writer.print("\\u{x:0>4}", .{@as(u16, @intCast(point))});
    }
    assert(pos == text.len);
}

/// A write as a person would type it: its values in the place of its
/// parameters, a known id as its `$name`, and one space for each run.
pub fn sql_write(
    writer: anytype,
    found: *const sim_records.Writes.Write,
    names: []const Name,
) !void {
    const sql = found.sql;
    var pos: usize = 0;
    // A `?` with no number is one after the last.
    var number_last: u32 = 0;
    var space = false;
    while (pos < sql.len) {
        switch (sql[pos]) {
            ' ', '\t', '\r', '\n' => {
                space = true;
                pos += 1;
                continue;
            },
            else => {},
        }
        if (space) try writer.writeByte(' ');
        space = false;
        const start = pos;
        switch (sql[pos]) {
            '\'', '"' => |quote| {
                // A quote written twice is read as two texts, and
                // written as they were.
                pos = (std.mem.indexOfScalarPos(u8, sql, pos + 1, quote) orelse sql.len - 1) + 1;
                try writer.writeAll(sql[start..pos]);
            },
            '?' => {
                pos += 1;
                while (pos < sql.len and std.ascii.isDigit(sql[pos])) pos += 1;
                const number = std.fmt.parseInt(u32, sql[start + 1 .. pos], 10) catch
                    number_last + 1;
                number_last = @max(number_last, number);
                try param_write(writer, found, number, names);
            },
            else => |byte| {
                try writer.writeByte(byte);
                pos += 1;
            },
        }
        assert(pos > start);
    }
}

fn param_write(
    writer: anytype,
    found: *const sim_records.Writes.Write,
    number: u32,
    names: []const Name,
) !void {
    var pos: usize = 0;
    for (0..found.params_count) |index| {
        const read = protocol.read_value(found.params, pos).?;
        pos = read.pos;
        if (index + 1 != number) continue;
        switch (read.value) {
            .null => try writer.writeAll("NULL"),
            .integer => |integer| try writer.print("{d}", .{integer}),
            .float => |float| try writer.print("{d}", .{float}),
            .blob => |blob| try writer.print("x'{x}'", .{
                std.fmt.fmtSliceHexLower(blob[0..@min(blob.len, 16)]),
            }),
            .text => |text| {
                if (name_of(names, text)) |name| return writer.print("${s}", .{name});
                try writer.writeByte('\'');
                try writer.writeAll(text[0..@min(text.len, write_text_size_max)]);
                try writer.writeAll(if (text.len > write_text_size_max) "...'" else "'");
            },
        }
        return;
    }
    // No such parameter: SQLite takes it as NULL.
    try writer.writeAll("NULL");
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "failure: the step that last wrote what was read" {
    // The first step's commits are 3 and 4, the third's 5.
    var steps: [4]StepRun = undefined;
    for (&steps, [_]u64{ 4, 4, 5, 5 }) |*step, commits_end| {
        step.* = .{ .ran = 0, .log_end = 0, .log_op_next = 1, .commits_end = commits_end };
    }
    // Table 0 was written before the test, and table 4 never.
    const written_at = [_]u64{ 2, 3, 5, 4, 0 };
    const cases = [_]struct { TableSet, ?u32 }{
        .{ 0b00000, null },
        .{ 0b10001, null },
        .{ 0b00010, 0 },
        .{ 0b00100, 2 },
        // The latest of several, wherever it stands among them.
        .{ 0b00110, 2 },
        .{ 0b01100, 2 },
        .{ 0b11011, 0 },
    };
    for (cases) |case| {
        try testing.expectEqual(case[1], step_wrote_last(case[0], &written_at, 2, &steps));
    }
}

test "failure: what a worker was given is shown as a test writes it" {
    const id = "0f" ** 16;
    const names = [_]Name{
        .{ .name = "order", .shown = "order", .value = .{ .text = id } },
        .{ .name = "code_2", .shown = "code", .value = .{ .text = "4000" } },
        .{ .name = "photo", .shown = "photo", .value = .{ .text = "/engine-pack/p0.jpg" } },
    };
    const cases = [_][2][]const u8{
        .{ "{}", "{}" },
        .{
            "{\"key\":\"" ++ id ++ "\",\"a\":[1,5.0,\"4000\",{\"b\":null}]}",
            "{\"key\": \"$order\", \"a\": [1, 5.0, \"4000\", {\"b\": null}]}",
        },
        .{
            "{\"photo\":\"/engine-pack/p0.jpg\",\"other\":\"/engine-pack/p1.jpg\"}",
            "{\"photo\": \"$photo\", \"other\": \"/engine-pack/p1.jpg\"}",
        },
        .{ "{\"" ++ id ++ "\":1}", "{\"" ++ id ++ "\": 1}" },
        .{ "{ \"a\" : \"x, y: \\\" z\" }", "{\"a\": \"x, y: \\\" z\"}" },
        // What a test would take for a value, and what is not seen.
        .{ "{\"a\":\"$order\",\"b\":\"$5\"}", "{\"a\": \"\\u0024order\", \"b\": \"$5\"}" },
        .{ "{\"a\":\"x\u{202e}\u{e9}\"}", "{\"a\": \"x\\u202e\u{e9}\"}" },
    };
    for (cases) |case| {
        var buffer: [256]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buffer);
        try data_write(stream.writer(), case[0], &names);
        try testing.expectEqualStrings(case[1], stream.getWritten());
    }
}

test "failure: a write is shown with its values, a known id as its name" {
    const value_text = @intFromEnum(protocol.TypeTag.text);
    const params = [_]u8{value_text} ++ "\x00\x04abcd".* ++ [_]u8{value_text} ++ "\x00\x02it".*;
    const cases = [_][2][]const u8{
        .{ "UPDATE a\n  SET b = ?2 WHERE id = ?1", "UPDATE a SET b = 'it' WHERE id = $order" },
        .{ "VALUES (?, ?, '?1', ?9)", "VALUES ($order, 'it', '?1', NULL)" },
        .{ "SELECT 'open", "SELECT 'open" },
        .{ "a '' ?1", "a '' $order" },
    };
    const names = [_]Name{.{ .name = "order", .shown = "order", .value = .{ .text = "abcd" } }};
    for (cases) |case| {
        var buffer: [256]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buffer);
        try sql_write(
            stream.writer(),
            &.{ .sql = case[0], .params = &params, .params_count = 2 },
            &names,
        );
        try testing.expectEqualStrings(case[1], stream.getWritten());
    }
}
