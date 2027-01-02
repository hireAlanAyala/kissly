//! What `kissly repl` prints under a step (`repl.zig`): the values that
//! pass between the phases of the actions it ran, in plain text.
//!
//!     00:00:05 > ann POST /bookings/$a {"room_id": "$room", "hours": 1}
//!         -> book ok
//!         prefetch  room  1 row  hour_cents 1225, capacity 4
//!                   no row  same, closure
//!         handle    ok
//!           write   INSERT INTO bookings (id, room_id) VALUES ($a, $room)
//!           asked   charge_card $a {"amount": 1225}
//!         render    The time is yours for fifteen minutes.
//!         running   charge_card $a, times out at 00:00:35
//!
//! Nothing here plays, compares or decides anything: every value is read
//! from what the player left (`check_run.Runner`), by the readers `check`
//! and `failures` have. The answer is the step's own record
//! (`check_failure.StepRun`); the rows are those of the CALL the server
//! sent the handlers (`call_text.call_decode`); the writes and the
//! workers asked for are the entries the step added to the server's log
//! (`sim_records.zig`), so they are what committed, each under the action
//! whose entry it is, written as a failed test writes them
//! (`check_failure.sql_write`); the page is the text a person reads
//! (`check_page.zig`).
//!
//! **A write is not a row changed.** The log holds each statement that
//! committed and not how many rows it met, and counting them would be the
//! server's work (`storage.zig`, `execute_raw`), which `repl` does not
//! touch. So the word is `write`, and when the whole step changed no row
//! of the database (`Shown.changed`, SQLite's own count) that is said.
//!
//! **Three kinds of line** (`Lines.Kind`). A line that begins `->` or
//! `given` is the test language's own, and can be typed back under its
//! step, where it holds: it is whole, however long, and a character that
//! is not shown is written as JSON writes it (`\u202e`). The step's own
//! line and every other line are for reading: cut to the width, with `?`
//! for what is not shown. What is said beside them is in parentheses.
//! Rows that an `expect` cannot hold (over 64, several in no order, a
//! blob, an infinite number, bytes that are no characters, over 32 values
//! in a row, rows the limit of lines would cut)
//! are printed as `row` and not as `->`, with why (`rows_write`).
//!
//! Everything is bounded, and what is left out is counted and said
//! (`Lines`, and the limits below).

const std = @import("std");
const assert = std.debug.assert;

const App = @import("app.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const call_text = @import("call_text.zig");
const check_before = @import("check_before.zig");
const check_failure = @import("check_failure.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const constants = @import("dte/constants.zig");
const failure_record = @import("dte/failure_record.zig");
const handler_random = @import("dte/handler_random.zig");
const pending_dispatch = @import("dte/pending_dispatch.zig");
const protocol = @import("dte/protocol.zig");
const sim_records = @import("sim_records.zig");

const CallText = call_text.CallTextType(call_text.ProjectType(App));
const Operation = check_failure.Operation;
const Step = check_steps.Step;
const StepRun = check_failure.StepRun;

/// The most characters of a line printed. What it bounds: the width of
/// everything `repl` prints, a row of a table and a request's body
/// too. Why this number: the build's own for a line of source it shows
/// (`build_diagnostic.line_columns_max`), which a terminal of today
/// holds. A longer line is cut, and ends `...`.
pub const line_columns_max = build_diagnostic.line_columns_max;

/// The most lines printed under one step. What it bounds: what one step
/// can put on the screen, whatever it ran. Why this number: an `expect`
/// lists at most 64 rows (`check_steps.rows_max`), and they are shown
/// whole with the lines around them; a request's phases take a dozen.
/// The rest are counted, and the count is the step's last line.
pub const step_lines_max = 80;

/// The most lines `repl` prints under its steps, in all. What it
/// bounds: the output of `repl`, which an agent reads whole. Why this
/// number: 1,000 steps (`repl.steps_max`) of 20 lines each, which is more
/// than a request's phases take. Past it a step prints its own line and
/// its answer and no more; the last line of the run says how many
/// were left out. What a step that failed says is not counted: it is
/// always shown.
pub const repl_lines_max = 20_000;

/// The most writes shown of the step's own action, and the most workers
/// it asked for; and as many again of all the other actions the step ran
/// together, counted apart, so that crons of an `after` cannot push the
/// action's own out. A handle makes at most 21 writes, and asks for a few
/// workers. The first are shown, in the order they committed, and the
/// rest counted.
const writes_shown_max = 8;
const asked_shown_max = 8;

/// The most ids of an `expect`'s rows whose `$name` is said under them.
const ids_named_max = 8;

/// The most characters shown of one value of a row: a name, an email, an
/// id. A longer one is cut, and ends `...`.
const value_columns_max = 40;

/// The most actions named of those a step ran beside its own, those alike
/// that follow each other once with their number: the crons of an
/// `after`. The rest are counted.
const ran_shown_max = 8;

comptime {
    assert(ran_shown_max < check_run.operations_kept_max);
}

/// The lines of `repl`, counted as they are written: under a step at
/// most `step_lines_max`, in all at most `repl_lines_max`.
pub const Lines = struct {
    arena: std.mem.Allocator,
    /// What is printed, in order: written out by the run.
    text: std.ArrayListUnmanaged(u8) = .empty,
    /// The lines of the step being written, and how many were left out.
    step: u32 = 0,
    step_left_out: u32 = 0,
    total: u32 = 0,
    total_left_out: u32 = 0,

    pub const Kind = enum {
        /// The step's own line, and the status it answered: printed past
        /// the run's limit too. Cut to the width.
        step,
        /// A line of the test language, to be typed back: `given {...}`,
        /// a row of an `expect`. Whole.
        copy,
        /// Anything else. Cut to the width.
        value,
    };

    /// How many lines can still be printed under the step.
    pub fn room(lines: *const Lines) u32 {
        const step = step_lines_max - @min(lines.step, step_lines_max);
        return @min(step, repl_lines_max - @min(lines.total, repl_lines_max));
    }

    /// One line.
    pub fn print(
        lines: *Lines,
        kind: Kind,
        comptime format: []const u8,
        args: anytype,
    ) !void {
        comptime assert(std.mem.indexOfScalar(u8, format, '\n') == null);
        const over_step = lines.step >= step_lines_max;
        const over_repl = lines.total >= repl_lines_max and kind != .step;
        if (over_step or over_repl) {
            if (over_step) lines.step_left_out += 1 else lines.total_left_out += 1;
            return;
        }
        const line = try std.fmt.allocPrint(lines.arena, format, args);
        const writer = lines.text.writer(lines.arena);
        switch (kind) {
            .step, .value => try build_diagnostic.printable_write(writer, line, line_columns_max),
            .copy => try copy_write(writer, line),
        }
        try lines.text.append(lines.arena, '\n');
        lines.step += 1;
        lines.total += 1;
    }

    pub fn step_end(lines: *Lines) !void {
        assert(lines.step <= step_lines_max);
        if (lines.step_left_out > 0) {
            try lines.text.writer(lines.arena).print("    ({d} more {s}: a step prints at most " ++
                "{d})\n", .{
                lines.step_left_out,
                build_diagnostic.plural(lines.step_left_out, "line", "lines"),
                step_lines_max,
            });
        }
        lines.step = 0;
        lines.step_left_out = 0;
    }
};

/// A line of the test language as it is typed back: whole, and each
/// character that a terminal does not show as itself written as JSON
/// writes it, `\u202e`. Such a character is only ever inside a text in
/// double quotes, which the language reads as JSON: a row's value that is
/// not a plain word (`check_steps.value_write`), a text of a `given`.
/// Bytes that are no character are written `\ufffd`; a row that holds
/// such a text is not printed as a line to type back (`rows_write`).
pub fn copy_write(writer: anytype, line: []const u8) !void {
    var pos: usize = 0;
    while (pos < line.len) {
        const character = build_diagnostic.character_at(line[pos..]);
        const bytes = line[pos..][0..character.size];
        pos += character.size;
        if (character.printable and bytes[0] != '\t') {
            try writer.writeAll(bytes);
            continue;
        }
        // A lone byte decodes as itself: asked first whether it is one.
        const valid = std.unicode.utf8ValidateSlice(bytes);
        const point: u21 = if (valid) std.unicode.utf8Decode(bytes) catch 0xfffd else 0xfffd;
        if (point < 0x10000) {
            try writer.print("\\u{x:0>4}", .{point});
        } else {
            const high = 0xd800 + ((point - 0x10000) >> 10);
            const low = 0xdc00 + ((point - 0x10000) & 0x3ff);
            try writer.print("\\u{x:0>4}\\u{x:0>4}", .{ high, low });
        }
    }
    assert(pos == line.len);
}

/// Where in `operations` the one at `operation` is.
fn place_of(operations: []const Operation, operation: *const Operation) usize {
    const offset = @intFromPtr(operation) - @intFromPtr(operations.ptr);
    const place = @divExact(offset, @sizeOf(Operation));
    assert(place < operations.len);
    return place;
}

/// The phase an action failed in, when what failed it says: a handler
/// that threw is named with its phase by the SDK, `[render] .name: ...`,
/// and a query that failed is the prefetch's. Any other cause is of no
/// one phase: a process that ended, an answer that never came.
const Phase = enum { route, prefetch, handle, render, failed };

fn phase_failed(cause: failure_record.Cause, text: []const u8) Phase {
    if (cause == .query_failed) return .prefetch;
    inline for (.{ Phase.route, Phase.prefetch, Phase.handle, Phase.render }) |phase| {
        if (std.mem.startsWith(u8, text, "[" ++ @tagName(phase) ++ "]")) return phase;
    }
    return .failed;
}

/// The time of the run's clock, as its steps are printed with it: the
/// time of day, and the date before it once the day is no longer the one
/// the run began on.
pub fn time_write(writer: anytype, now_us: i64, start_us: i64) !void {
    assert(now_us >= start_us);
    assert(start_us >= 0);
    const seconds: u64 = @intCast(@divFloor(now_us, std.time.us_per_s));
    const start_seconds: u64 = @intCast(@divFloor(start_us, std.time.us_per_s));
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const day_seconds = epoch.getDaySeconds();
    if (seconds / std.time.s_per_day != start_seconds / std.time.s_per_day) {
        const year_day = epoch.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        try writer.print("{d:0>4}-{d:0>2}-{d:0>2} ", .{
            year_day.year,
            month_day.month.numeric(),
            @as(u32, month_day.day_index) + 1,
        });
    }
    try writer.print("{d:0>2}:{d:0>2}:{d:0>2}", .{
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
    });
}

/// What a step left to be shown.
pub const Shown = struct {
    arena: std.mem.Allocator,
    lines: *Lines,
    runner: *check_run.Runner,
    /// When the run began: `time_write`.
    start_us: i64,
    /// The CALLs the step sent, each with its answer.
    calls: []const check_run.Calls.Call,
    /// The entries the step added to the server's log.
    log: []const u8,
    /// How many rows of the project's tables the step changed, as SQLite
    /// counts them on the server's connection; the framework's own rows
    /// are not counted (`check_run.Runner.rows_changed_total`). Zero says
    /// that no write of the step met a row.
    changed: u64,

    /// Everything under the step's own line.
    pub fn step_write(shown: *Shown, step: *const Step, run: *const StepRun) !void {
        const owners = try shown.owners_find(run.operations);
        switch (step.action) {
            .request => try shown.request_write(run, owners),
            .worker_end => |*end| try shown.worker_end_write(end, run, owners),
            .expect => |*expect| try shown.rows_write(expect),
            .let => |*let| try shown.name_write(let.name.text),
            .packs => |*packs| try shown.name_write(packs.name.text),
            .at, .after, .runs_late => try shown.ran_write(run, null, owners),
            // A list's steps are in its place, and no page is opened in a
            // run of `repl` (`repl.zig`).
            .plays, .page => unreachable,
        }
        if (shown.changed == 0 and shown.writes_count() > 0) {
            try shown.lines.print(.value, "    (no row changed: no write of this step met a " ++
                "row)", .{});
        }
        try shown.running_write();
    }

    // --- A request, and a worker's end ---

    fn request_write(shown: *Shown, run: *const StepRun, owners: []const ?usize) !void {
        const answer: *const Operation = for (run.operations) |*operation| {
            if (operation.kind == .request) break operation;
            // No action began: the step's failure says why.
        } else return shown.ran_write(run, null, owners);
        const declined = answer.answer == .failed and answer.answer.failed.cause.declined();
        if (declined) {
            try shown.lines.print(.value, "    (no action took it)", .{});
        } else {
            try shown.answer_write(answer, "    -> {s} {s}", .{answer.action});
            try shown.phases_write(run.operations, answer, owners);
        }
        // The action's own page when it gave a status; the framework's,
        // of a request that failed or that nothing took, otherwise.
        const rendered = answer.answer == .status;
        if (run.page) |page| try shown.page_write(page, if (rendered) "render" else "page");
        try shown.ran_write(run, answer, owners);
    }

    fn worker_end_write(
        shown: *Shown,
        end: *const check_steps.WorkerEnd,
        run: *const StepRun,
        owners: []const ?usize,
    ) !void {
        // What the worker was told, beside the end that is typed for it.
        if (run.given) |given| try shown.lines.print(.copy, "    given {s}", .{given.text});
        const worker = App.operation_from_name(end.worker.text).?;
        const action: []const u8 = switch (end.ending) {
            .named => |named| named.action.text,
            .threw, .timed_out, .no_answer => App.operation_name(
                App.worker_failures()[@intFromEnum(worker)].?,
            ),
        };
        // The action of the run that ended, by the run and not by its
        // name: another worker whose time ends in the same step may have
        // the same failure action. No run ended: the step's failure says
        // why.
        const ended = if (run.given) |*given| &given.run else return;
        const found = for (run.operations) |*operation| {
            if (!operation.dispatch.eql(ended.*)) continue;
            if (std.mem.eql(u8, operation.action, action)) break operation;
        } else {
            try shown.lines.print(.value, "    (`{s}` did not run)", .{action});
            return shown.ran_write(run, null, owners);
        };
        // As the language has it: the status alone after an action the
        // step's own line names, and with the failure action otherwise.
        if (end.ending == .named) {
            try shown.answer_write(found, "    -> {s}", .{});
        } else {
            try shown.answer_write(found, "    -> {s} {s}", .{action});
        }
        try shown.phases_write(run.operations, found, owners);
        try shown.ran_write(run, found, owners);
    }

    /// The line a step's `->` is: the status its action answered, with
    /// what `before` holds before it. Of an action that gave none, a line
    /// that is not one to type back.
    fn answer_write(
        shown: *Shown,
        answer: *const Operation,
        comptime format: []const u8,
        before: anytype,
    ) !void {
        switch (answer.answer) {
            .status => |status| try shown.lines.print(.step, format, before ++ .{status}),
            .none, .failed => try shown.lines.print(.step, "    (`{s}` gave no status)", .{
                answer.action,
            }),
        }
    }

    /// The phases of the step's own action: the rows it was given, what
    /// its `handle` answered, and what it wrote and asked for. Of an
    /// action that gave no status: the phase that failed, and how. It
    /// wrote nothing, and what the step's log holds is other actions'.
    fn phases_write(
        shown: *Shown,
        operations: []const Operation,
        answer: *const Operation,
        owners: []const ?usize,
    ) !void {
        const failed = switch (answer.answer) {
            .status => |status| {
                try shown.prefetch_write(answer);
                try shown.lines.print(.value, "    handle    {s}", .{status});
                return shown.log_write(owners, place_of(operations, answer), .own);
            },
            .none => return shown.lines.print(.value, "    failed    nothing is on record", .{}),
            .failed => |failed| failed,
        };
        const phase = phase_failed(failed.cause, failed.text);
        // The rows its `handle` or its `render` was given.
        if (phase == .handle or phase == .render) try shown.prefetch_write(answer);
        try shown.lines.print(.value, "    {s: <8}  {s}", .{
            @tagName(phase),
            check_failure.cause_words(failed.cause),
        });
    }

    /// Which entry of the step's log is which operation's: for each entry,
    /// in order, the place in `operations` of the one that committed it,
    /// or null. Only an operation that gave a status has an entry, and one
    /// that wrote nothing and asked for no worker has none. The entry of
    /// a worker's action names the run it ends, as the operation does. Any
    /// other entry names its action, and the operations began in the order
    /// their entries were written: it is the next of that name. Operations
    /// that could be taken for each other so are runs of one cron, which
    /// are printed under the one name.
    fn owners_find(shown: *Shown, operations: []const Operation) ![]const ?usize {
        var owners: std.ArrayListUnmanaged(?usize) = .empty;
        var entries: sim_records.Entries = .{ .bytes = shown.log };
        var from: usize = 0;
        while (entries.next()) |entry| {
            const action = App.operation_from_value(entry.header.operation).?;
            const completes = entry.header.completes_op;
            const owner: ?usize = for (operations, 0..) |*operation, place| {
                if (operation.answer != .status) continue;
                if (!std.mem.eql(u8, operation.action, App.operation_name(action))) continue;
                if (operation.dispatch.op != completes) continue;
                if (completes == 0) {
                    if (place >= from) break place;
                } else if (operation.dispatch.index == entry.header.completes_index) {
                    break place;
                }
            } else null;
            if (owner) |place| {
                if (completes == 0) from = place + 1;
            }
            try owners.append(shown.arena, owner);
        }
        return owners.items;
    }

    fn writes_count(shown: *Shown) u32 {
        var count: u32 = 0;
        var entries: sim_records.Entries = .{ .bytes = shown.log };
        while (entries.next()) |entry| count += entry.header.write_count;
        return count;
    }

    /// The rows of each name of the action's prefetch, from the CALL its
    /// `handle` was given. The CALL is the operation's own, and not the
    /// last the step sent for an action of that name: the seed each CALL
    /// carries is made from its operation's reference alone
    /// (`handler_random.seed_derive`), so the two are matched by it. An
    /// action in Zig is sent no CALL, and nothing is shown of its rows.
    fn prefetch_write(shown: *Shown, answer: *const Operation) !void {
        const seed = handler_random.seed_derive(
            shown.runner.sim.options.secret_key,
            answer.reference,
        );
        var sets: []const CallText.RowSet = &.{};
        for (shown.calls) |*sent| {
            var diagnostic: call_text.Diagnostic = .{};
            const call = CallText.call_decode(shown.arena, sent.call, &diagnostic) catch |err| {
                switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // Not a CALL the text says: nothing of it is shown.
                    error.Refused => continue,
                }
            };
            if (call.kind != .handle_render) continue;
            if (!std.mem.eql(u8, &call.context.seed, &seed)) continue;
            // An operation whose route sent it on to another action has
            // a CALL for each: the one its `handle` answered is shown.
            const operation = call.operation orelse continue;
            if (std.mem.eql(u8, App.operation_name(operation), answer.action)) sets = call.rows;
        }
        var label: []const u8 = "prefetch";
        var empty: std.ArrayListUnmanaged(u8) = .empty;
        var empty_count: u32 = 0;
        for (sets) |*set| {
            if (set.rows.len == 0) {
                if (empty_count > 0) try empty.appendSlice(shown.arena, ", ");
                try empty.appendSlice(shown.arena, set.key);
                empty_count += 1;
                continue;
            }
            var row: std.ArrayListUnmanaged(u8) = .empty;
            const writer = row.writer(shown.arena);
            assert(set.rows[0].len == set.columns.len);
            for (set.columns, set.rows[0], 0..) |column, value, number| {
                if (number > 0) try writer.writeAll(", ");
                try writer.print("{s} ", .{column});
                try shown.value_write(writer, value);
            }
            try shown.lines.print(.value, "    {s: <8}  {s}  {d} {s}  {s}{s}", .{
                label,
                set.key,
                set.rows.len,
                build_diagnostic.plural(@intCast(set.rows.len), "row", "rows"),
                row.items,
                if (set.rows.len > 1) "  (the first)" else "",
            });
            label = "";
        }
        if (empty_count > 0) try shown.lines.print(.value, "    {s: <8}  no row  {s}", .{
            label,
            empty.items,
        });
    }

    /// A value of a row, as a row of an `expect` writes one: a text that
    /// is not a plain word in double quotes, so that the text `null` is
    /// not NULL, nor `5` a number, nor a text with a comma two values. A
    /// known id by its `$name`. Cut when it is long.
    fn value_write(shown: *Shown, writer: anytype, value: protocol.Value) !void {
        const text = switch (value) {
            .null => return writer.writeAll("null"),
            .integer => |integer| return writer.print("{d}", .{integer}),
            .float => |float| return writer.print("{d}", .{float}),
            .blob => |blob| return writer.print("(a blob of {d} bytes)", .{blob.len}),
            .text => |text| text,
        };
        if (shown.id_name(text)) |name| return writer.print("${s}", .{name});
        var written: std.ArrayListUnmanaged(u8) = .empty;
        try check_steps.value_write(written.writer(shown.arena), .{ .text = text });
        try build_diagnostic.printable_write(writer, written.items, value_columns_max);
    }

    /// What the step's entries of the log hold: the writes that
    /// committed and the workers asked for. `part`: those of the step's
    /// own action, the operation at `own`, which go under its `handle`;
    /// or those of every other, each with its action's name, under `ran`.
    fn log_write(
        shown: *Shown,
        owners: []const ?usize,
        own: ?usize,
        part: enum { own, others },
    ) !void {
        if (part == .own) assert(own != null);
        const names = shown.runner.values.names.const_slice();
        var writes: u32 = 0;
        var asked: u32 = 0;
        var entries: sim_records.Entries = .{ .bytes = shown.log };
        var number: usize = 0;
        while (entries.next()) |entry| : (number += 1) {
            const owned = own != null and owners[number] != null and owners[number].? == own.?;
            if (owned != (part == .own)) continue;
            const action = App.operation_from_value(entry.header.operation).?;
            var prefix: std.ArrayListUnmanaged(u8) = .empty;
            if (part == .others) {
                try prefix.writer(shown.arena).print("{s}: ", .{App.operation_name(action)});
            }
            var found_writes = sim_records.Writes.of(&entry);
            while (found_writes.next()) |found| : (writes += 1) {
                if (writes >= writes_shown_max) continue;
                var text: std.ArrayListUnmanaged(u8) = .empty;
                try check_failure.sql_write(text.writer(shown.arena), &found, names);
                try shown.lines.print(.value, "      {s}write   {s}", .{
                    prefix.items, text.items,
                });
            }
            if (entry.header.dispatch_count == 0) continue;
            const body = entry.header.body_sections(entry.bytes) orelse entry.body;
            // Pair: the server wrote the entry whole, and this reads it so.
            var pos = App.Wal.skip_writes_section(body, entry.header.write_count).?;
            for (0..entry.header.dispatch_count) |_| {
                const dispatch = pending_dispatch.parse_one_dispatch(body, &pos).?;
                asked += 1;
                if (asked > asked_shown_max) continue;
                const data = dispatch.args[@sizeOf(u128)..];
                try shown.lines.print(.value, "      {s}asked   {s} {s} {s}", .{
                    prefix.items,
                    dispatch.name,
                    try shown.runner.id_words(dispatch.entity_id()),
                    try check_failure.given_text(shown.arena, data, names),
                });
            }
        }
        const of = if (part == .others) " of these actions" else "";
        if (writes > writes_shown_max) try shown.lines.print(.value, "      ({d} more {s}{s})", .{
            writes - writes_shown_max,
            build_diagnostic.plural(writes - writes_shown_max, "write", "writes"),
            of,
        });
        if (asked > asked_shown_max) try shown.lines.print(.value, "      ({d} more asked{s})", .{
            asked - asked_shown_max,
            of,
        });
    }

    /// The page's first line, as a person reads it.
    fn page_write(shown: *Shown, page: []const u8, label: []const u8) !void {
        var lines = std.mem.splitScalar(u8, std.mem.trimRight(u8, page, "\n"), '\n');
        const first = lines.first();
        if (first.len == 0) return;
        const more = std.mem.count(u8, lines.rest(), "\n") + @intFromBool(lines.rest().len > 0);
        if (more == 0) return shown.lines.print(.value, "    {s: <8}  {s}", .{ label, first });
        try shown.lines.print(.value, "    {s: <8}  {s}  ({d} more {s})", .{
            label,
            first,
            more,
            build_diagnostic.plural(@intCast(more), "line", "lines"),
        });
    }

    // --- What else ran, and what runs ---

    /// The actions the step ran beside its own (`own`): crons at their
    /// times, and the failure actions of workers that timed out. In the
    /// order they ran, those alike that follow each other once.
    fn ran_write(
        shown: *Shown,
        run: *const StepRun,
        own: ?*const Operation,
        owners: []const ?usize,
    ) !void {
        const operations = run.operations;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        const writer = text.writer(shown.arena);
        var index: usize = 0;
        var named: u32 = 0;
        // Those not kept are past the ones named.
        var left: u32 = run.ran - @intFromBool(own != null);
        while (index < operations.len) {
            const operation = &operations[index];
            if (operation == own) {
                index += 1;
                continue;
            }
            if (named == ran_shown_max) break;
            var alike: u32 = 0;
            while (index < operations.len) : (index += 1) {
                const next = &operations[index];
                if (next == own) break;
                if (!std.mem.eql(u8, next.action, operation.action)) break;
                if (!std.mem.eql(u8, next.answer_words(), operation.answer_words())) break;
                alike += next.times;
            }
            left -= alike;
            if (named > 0) try writer.writeAll(", then ");
            named += 1;
            try writer.print("{s} ({s})", .{ operation.action, operation.answer_words() });
            if (alike > 1) try writer.print(" {d} times", .{alike});
        }
        if (named == 0) return assert(left == 0);
        if (left > 0) try writer.print(", and {d} more", .{left});
        try shown.lines.print(.value, "    ran       {s}", .{text.items});
        // What they wrote and asked for, each by its action.
        const own_place: ?usize = if (own) |found| place_of(operations, found) else null;
        try shown.log_write(owners, own_place, .others);
    }

    /// The workers that run now, each with the time the server gives it
    /// up at, and those that wait for a process.
    fn running_write(shown: *Shown) !void {
        const sim = shown.runner.sim;
        const server = &sim.server;
        var label: []const u8 = "running";
        for (&server.worker_dispatch.entries, 0..) |*entry, place| {
            if (entry.state != .in_flight) continue;
            const dispatch = server.pending_index.find(entry.dispatch_id()).?;
            const ticks: i64 = sim.worker_ticks_left(place).?;
            var time: std.ArrayListUnmanaged(u8) = .empty;
            const at_us = sim.clock.now_us + ticks * constants.tick_ms * std.time.us_per_ms;
            try time_write(time.writer(shown.arena), at_us, shown.start_us);
            try shown.lines.print(.value, "    {s: <8}  {s} {s}, times out at {s}", .{
                label,
                dispatch.name_slice(),
                try shown.runner.id_words(dispatch.entity_id()),
                time.items,
            });
            label = "";
        }
        const pending = server.pending_index;
        for (pending.entries[0..pending.len]) |*dispatch| {
            if (dispatch.state != .pending) continue;
            try shown.lines.print(.value, "    {s: <8}  {s} {s}, waits for a process", .{
                label,
                dispatch.name_slice(),
                try shown.runner.id_words(dispatch.entity_id()),
            });
            label = "";
        }
    }

    // --- Rows and names ---

    /// The rows of an `expect`, each as a test writes one under it, to be
    /// typed back: as many as an `expect` takes. Read again by the
    /// player's own function, on a server at rest: the same rows it
    /// compared. An id is its digits there, as the language has it; the
    /// `$name` of each is said under the rows.
    fn rows_write(shown: *Shown, expect: *const check_steps.Expect) !void {
        const rows = switch (try shown.runner.select(expect.sql)) {
            .rows => |rows| rows,
            // Said as the step's failure.
            .refused => return,
        };
        if (rows.total == 0) return shown.lines.print(.value, "    (no row)", .{});
        const kept = rows.kept[0..@min(rows.kept.len, check_steps.rows_max)];
        var blob_size: ?usize = null;
        var characters = true;
        var finite = true;
        for (kept) |row| for (row) |cell| switch (cell) {
            .value => |value| if (value == .text and !std.unicode.utf8ValidateSlice(value.text)) {
                characters = false;
            },
            .blob => |blob| blob_size = blob.len,
            .infinite => finite = false,
        };
        // Every row of a SELECT has as many values as the first.
        const wide = kept[0].len > check_steps.columns_max;
        // Rows that an `expect` cannot hold are not printed as lines of
        // one: every `->` line printed is one that holds when typed back.
        // Nor rows of which the run's limit of lines would print a part.
        const whole = rows.total == kept.len and shown.lines.room() >= kept.len;
        const ordered = kept.len == 1 or check_before.sql_ordered(expect.sql.text);
        const copied = whole and ordered and blob_size == null and characters and finite and
            !wide;
        var ids: std.ArrayListUnmanaged([]const u8) = .empty;
        for (kept) |row| {
            var text: std.ArrayListUnmanaged(u8) = .empty;
            const writer = text.writer(shown.arena);
            for (row, 0..) |cell, number| {
                if (number > 0) try writer.writeAll(", ");
                switch (cell) {
                    .value => |value| {
                        try check_steps.value_write(writer, value);
                        if (value != .text or shown.id_name(value.text) == null) continue;
                        const said = for (ids.items) |id| {
                            if (std.mem.eql(u8, id, value.text)) break true;
                        } else false;
                        if (!said) try ids.append(shown.arena, value.text);
                    },
                    .blob => |blob| try writer.print("(a blob of {d} bytes)", .{blob.len}),
                    .infinite => |real| try writer.print("({s})", .{
                        check_run.Runner.infinite_words(real),
                    }),
                }
            }
            if (copied) {
                try shown.lines.print(.copy, "    -> {s}", .{text.items});
            } else {
                try shown.lines.print(.value, "    row       {s}", .{text.items});
            }
        }
        if (rows.total > kept.len) try shown.lines.print(.value, "    ({s}{d} more {s}: an " ++
            "`expect` holds at most {d} rows, so these are not lines of one. Select fewer)", .{
            if (rows.total == check_run.rows_counted_max) "at least " else "",
            rows.total - kept.len,
            build_diagnostic.plural(@intCast(rows.total - kept.len), "row", "rows"),
            check_steps.rows_max,
        });
        if (whole and !ordered) try shown.lines.print(.value, "    (several rows in no order " ++
            "are not lines of an `expect`. Add `ORDER BY` with a column that tells them " ++
            "apart)", .{});
        if (!characters) try shown.lines.print(.value, "    (a text here holds bytes that are " ++
            "no characters, which no line of an `expect` can say)", .{});
        if (blob_size) |size| try shown.lines.print(.value, "    (a blob of {d} bytes is no " ++
            "value of an `expect`, so these are not lines of one. Select `hex(...)` of it)", .{
            size,
        });
        if (!finite) try shown.lines.print(.value, "    (an infinite number is no value of an " ++
            "`expect`, so these are not lines of one)", .{});
        if (wide) try shown.lines.print(.value, "    (a row of an `expect` is at most {d} " ++
            "values, and these have {d}, so they are not lines of one. Select fewer columns)", .{
            check_steps.columns_max,
            kept[0].len,
        });
        for (ids.items, 0..) |id, number| {
            if (number == ids_named_max) {
                try shown.lines.print(.value, "    (and {d} more ids with a `$name`)", .{
                    ids.items.len - ids_named_max,
                });
                break;
            }
            try shown.lines.print(.value, "    (${s} is {s})", .{ shown.id_name(id).?, id });
        }
    }

    /// The `$name` of an id. Only of an id: a `let` may name any text,
    /// `Milk` say, and a row that holds that text is clearer with it.
    fn id_name(shown: *Shown, text: []const u8) ?[]const u8 {
        if (text.len != 32) return null;
        for (text) |char| switch (char) {
            '0'...'9', 'a'...'f' => {},
            else => return null,
        };
        return check_failure.name_of(shown.runner.values.names.const_slice(), text);
    }

    /// The value a step gave a `$name`.
    fn name_write(shown: *Shown, name: []const u8) !void {
        // None: the step failed, and says so.
        const value = shown.runner.values.get(name) orelse return;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        try check_steps.value_write(text.writer(shown.arena), value);
        try shown.lines.print(.value, "    (${s} is {s})", .{ name, text.items });
    }
};

const testing = std.testing;

test "repl shown: a line is cut to the width, a step to its lines, `repl` to its own" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    var lines: Lines = .{ .arena = arena_instance.allocator() };
    try lines.print(.value, "{s}", .{"x" ** (line_columns_max + 5)});
    try testing.expectEqualStrings("x" ** line_columns_max ++ "...\n", lines.text.items);
    // A value that holds a line's end is one line all the same.
    lines.text.items.len = 0;
    try lines.print(.value, "a{s}b", .{"\n"});
    try testing.expectEqualStrings("a?b\n", lines.text.items);

    lines.text.items.len = 0;
    lines.step = 0;
    for (0..step_lines_max + 3) |_| try lines.print(.value, "v", .{});
    try lines.step_end();
    try testing.expectEqual(@as(u32, 0), lines.step);
    try testing.expect(std.mem.endsWith(u8, lines.text.items, "v\n    (3 more lines: a step " ++
        "prints at most 80)\n"));
    try testing.expectEqual(step_lines_max + 1, std.mem.count(u8, lines.text.items, "\n"));

    // Past the run's limit a step's answer is printed, and no value.
    lines.text.items.len = 0;
    lines.total = repl_lines_max;
    try lines.print(.value, "v", .{});
    try lines.print(.step, "-> ok", .{});
    try lines.step_end();
    try testing.expectEqualStrings("-> ok\n", lines.text.items);
    try testing.expectEqual(@as(u32, 1), lines.total_left_out);
    // Nor a line to type back: an `expect`'s rows are no answer, and a
    // run of 1,000 of them prints no more than its limit.
    try lines.print(.copy, "-> 1", .{});
    try testing.expectEqualStrings("-> ok\n", lines.text.items);
    try testing.expectEqual(@as(u32, 2), lines.total_left_out);
    try testing.expectEqual(@as(u32, 0), lines.room());
}

test "repl shown: a line to type back is whole, its hidden characters as JSON writes them" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    var lines: Lines = .{ .arena = arena_instance.allocator() };
    try testing.expectEqual(step_lines_max, lines.room());
    // Longer than the width, and not cut.
    const long = "y" ** (line_columns_max * 3);
    try lines.print(.copy, "    given {{\"text\": \"{s}\"}}", .{long});
    try testing.expectEqualStrings("    given {\"text\": \"" ++ long ++ "\"}\n", lines.text.items);
    try testing.expectEqual(step_lines_max - 1, lines.room());

    const cases = [_][2][]const u8{
        // What is shown as itself stays: letters of any script, a pair.
        .{ "-> \"caf\u{e9} \u{1f600}\"", "-> \"caf\u{e9} \u{1f600}\"" },
        // A right-to-left override, a zero-width space, a bell, a tab.
        .{ "-> \"a\u{202e}b\u{200b}\x07\t\"", "-> \"a\\u202eb\\u200b\\u0007\\u0009\"" },
        // A line's end in a value makes no line.
        .{ "-> \"a\nb\r\"", "-> \"a\\u000ab\\u000d\"" },
        // Bytes that are no character.
        .{ "a\xffb", "a\\ufffdb" },
    };
    for (cases) |case| {
        var written: std.ArrayListUnmanaged(u8) = .empty;
        try copy_write(written.writer(arena_instance.allocator()), case[0]);
        try testing.expectEqualStrings(case[1], written.items);
        // What a terminal is sent is plain.
        for (written.items) |byte| try testing.expect(byte >= 0x20 and byte != 0x7f);
    }
}

test "repl shown: the phase that failed is the one the failure names" {
    const Cause = failure_record.Cause;
    try testing.expectEqual(Phase.render, phase_failed(Cause.sidecar_failed, "[render] .a: x"));
    try testing.expectEqual(Phase.handle, phase_failed(Cause.sidecar_failed, "[handle] .a: x"));
    try testing.expectEqual(Phase.route, phase_failed(Cause.sidecar_failed, "[route] .a: x"));
    try testing.expectEqual(Phase.prefetch, phase_failed(Cause.query_failed, ""));
    // No phase is named: none is claimed.
    try testing.expectEqual(Phase.failed, phase_failed(Cause.sidecar_failed, "handle broke"));
    try testing.expectEqual(Phase.failed, phase_failed(Cause.sidecar_failed, ""));
}

test "repl shown: the time of day, and the date once the day is another" {
    const start_us = @as(i64, check_steps.start_minutes) * std.time.us_per_min;
    const cases = [_]struct { seconds: i64, text: []const u8 }{
        .{ .seconds = 0, .text = "00:00:00" },
        .{ .seconds = 5, .text = "00:00:05" },
        .{ .seconds = 23 * 3600 + 59 * 60 + 59, .text = "23:59:59" },
        .{ .seconds = 24 * 3600, .text = "2026-01-02 00:00:00" },
        .{ .seconds = 59 * 24 * 3600 + 61, .text = "2026-03-01 00:01:01" },
    };
    for (cases) |case| {
        var buffer: [32]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buffer);
        try time_write(stream.writer(), start_us + case.seconds * std.time.us_per_s, start_us);
        try testing.expectEqualStrings(case.text, stream.getWritten());
    }
}
