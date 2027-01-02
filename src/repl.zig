//! `kissly repl`: `repl`. Steps of the test language (`check_steps.zig`)
//! are played one after the other on one simulated server, as `kissly
//! check` plays a test's, and after each the values that passed between
//! the phases of its actions are printed (`repl_shown.zig`).
//!
//! This is the first delivery of `docs/plans/repl.md`: the steps come
//! from a test's file, from standard input when that is a pipe or a file,
//! or from both, the file's first. There is no prompt yet, and none of
//! the run's own words (`back`, `more`, `save`).
//!
//! **One engine.** `repl` has no parser, clock, worker or comparer of
//! its own. Its text is read by the test language's parser
//! (`check_steps.parse_repl`), held to the project by
//! `check_before.zig`, its lists put in place by `check_lists.zig`, and
//! each step played by `check_run.Play`, which is what plays a test. The
//! one difference from a test is in the parser: the `->` of a step may be
//! left out, and then nothing is expected of what it answers
//! (`check_steps.Step.answer`). What is typed under a step (`->`, `given`,
//! `shows`, `hides`, the rows of an `expect`) is held to it by the same
//! functions that hold a test to it. `project_tests_repl.zig` plays one
//! scenario through both commands and compares what they leave.
//!
//! **What `repl` does that a test does not.** A test ends at its first
//! step that does not hold. `repl` goes on after one, when the step did
//! all it does and only what was expected of it differs
//! (`check_failure.Failure.step_whole`); it ends at any other failure, as
//! the server or the `$names` are then not what the later steps stand on.
//! A worker's end whose `given` is not what the worker was told is played
//! all the same, where a test stops before it (`check_run.Setup.repl`):
//! only what was expected differs. A test fails when a worker still runs
//! at its end, or when a worker's end has no `given`; `repl` has no
//! end. It says what runs after each step, and when every step held its
//! last lines say which of the two `check` would still fail the steps
//! for, in `check`'s words (`check_run.Play.end_failure`); the exit code
//! is the steps'.
//!
//! **What it refuses**, each before the step is played, and the steps
//! before it are played first: a line the parser or the project refuses;
//! the end of a worker that was not asked for; an end whose data the
//! server would refuse; a step on a page (`opens`, `clicks`, `types`,
//! `sees`), which is not built here yet.
//!
//! No worker's code runs: a worker's end is the line that says it.
//!
//! Exit code: 0 when every step was played and all that was expected of
//! them held; 1 when something expected did not hold or an action gave no
//! status; 2 when something was refused, whatever came before it, and
//! when whoever read the output went before the end, of which nothing is
//! said.
//!
//! A pipe is read whole by the CLI before it takes the project's lock
//! (`cli.zig`, `repl_input_take`): standard input here is a file, or ends
//! at once.
//!
//! The same input and the same code print the same bytes: no time taken
//! is in the output, and no path of the machine.

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const check_before = @import("check_before.zig");
const check_failure = @import("check_failure.zig");
const check_folders = @import("check_folders.zig");
const check_kept = @import("check_kept.zig");
const check_names = @import("check_names.zig");
const check_lists = @import("check_lists.zig");
const check_made = @import("check_made.zig");
const check_play = @import("check_play.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_shown = @import("check_shown.zig");
const check_steps = @import("check_steps.zig");
const check_units = @import("check_units.zig");
const command_error = @import("command_error.zig");
const data_folder = @import("data_folder.zig");
const failure_record = @import("dte/failure_record.zig");
const protocol = @import("dte/protocol.zig");
const repl_command = @import("repl_command.zig");
const repl_shown = @import("repl_shown.zig");
const replay = @import("replay_command.zig");

const Refusals = check_refusal.Refusals;
const Step = check_steps.Step;

/// The most steps of `repl`, the steps of the lists it plays among
/// them. What it bounds: how long `repl` is played, and its memory.
/// Why this number: it is a test's (`check_steps.steps_max`), so that
/// every test can be opened in `repl`, and every run of it can be kept
/// as a test. One more is refused where it stands, by the parser.
pub const steps_max = check_steps.steps_max;

/// The most actions one step runs: the runs of crons at each of their
/// times in an `after`, and the actions of workers that time out in it.
/// What it bounds: how long one step takes, two minutes at the limit.
/// Why this number: it is a test's (`check_steps.step_operations_max`),
/// for the reason `steps_max` is. One more fails the step, as it fails a
/// test's, and ends the run: the player enforces it
/// (`check_run.Runner.time_pass`).
pub const step_runs_max = check_steps.step_operations_max;

/// The most bytes of `repl`'s text, the test's file and standard
/// input together. What it bounds: what is read into memory before the
/// first step is played. Why this number: it is the most of a test's file
/// (`check_steps.file_size_max`), which the parser reads it as. More is
/// refused, and nothing is played.
pub const text_size_max = check_steps.file_size_max;

comptime {
    assert(text_size_max == repl_command.text_size_max);
    assert(steps_max == 1000);
    assert(step_runs_max == 800_000);
    // The lines printed are bounded in `repl_shown.zig`, a step's and a
    // run's: every step can print its own line and its answer.
    assert(repl_shown.repl_lines_max >= 2 * steps_max);
}

/// How the program is started: `server-check repl --handlers=<command>
/// --data=<directory> -- <empty | test>`, by `kissly repl` and by nothing
/// else (`cli.zig`, `cmd_repl`), which has checked what the developer
/// typed.
const Arguments = struct {
    /// How the project's handlers are started, from its directory: the
    /// CLI gives the SDK's command, as it does to `check`.
    handlers: []const u8,
    /// Where the run's files are kept: emptied first.
    data: []const u8,
    /// `empty`, or a test's file.
    start: []const u8,

    const usage = "usage: server-check repl --handlers=<command> --data=<directory> -- " ++
        "<empty | test>\n  Started by `kissly repl`.\n";

    /// Null when they are not as the CLI gives them.
    fn read(args: *std.process.ArgIterator) ?Arguments {
        _ = args.next() orelse return null;
        const name = args.next() orelse return null;
        assert(std.mem.eql(u8, name, "repl"));
        const handlers = flag_value(args.next() orelse return null, "--handlers=") orelse
            return null;
        const data = flag_value(args.next() orelse return null, "--data=") orelse return null;
        const dashes = args.next() orelse return null;
        if (!std.mem.eql(u8, dashes, "--")) return null;
        const start = args.next() orelse return null;
        if (args.next() != null) return null;
        if (handlers.len == 0 or data.len == 0 or start.len == 0) return null;
        return .{ .handlers = handlers, .data = data, .start = start };
    }

    fn flag_value(argument: []const u8, flag: []const u8) ?[]const u8 {
        if (!std.mem.startsWith(u8, argument, flag)) return null;
        return argument[flag.len..];
    }
};

pub const Exit = enum(u8) { held = 0, failed = 1, refused = 2 };

/// Whether the program was started as `repl`: `server-check repl ...`.
pub fn command() bool {
    var args = std.process.args();
    _ = args.next();
    const name = args.next() orelse return false;
    return std.mem.eql(u8, name, "repl");
}

/// `args` is the program's, from its name on.
pub fn main(allocator: std.mem.Allocator, args: *std.process.ArgIterator) u8 {
    assert(command());
    const stderr = std.io.getStdErr().writer();
    const arguments = Arguments.read(args) orelse {
        stderr.writeAll(Arguments.usage) catch {};
        return @intFromEnum(Exit.refused);
    };
    if (std.posix.isatty(std.io.getStdIn().handle)) {
        repl_command.terminal_refuse(stderr) catch {};
        return @intFromEnum(Exit.refused);
    }
    const exit = run(allocator, &arguments) catch |err| exit: {
        // Whoever read it has gone, `kissly repl empty < steps | head -3`:
        // no fault, and nobody to tell. Not every step was played.
        switch (err) {
            error.BrokenPipe => if (check_play.reader_gone()) break :exit Exit.refused,
            else => {},
        }
        command_error.write(stderr, .repl_failed, "the steps could not be played to their " ++
            "end\n" ++
            "  = cause: {s}\n" ++
            "  = help: when the cause is in the project or on the machine, correct it, and " ++
            "send the steps again; when it is neither, report it with these lines\n", .{
            error_text(err),
        }) catch {};
        break :exit Exit.refused;
    };
    return @intFromEnum(exit);
}

fn error_text(err: anyerror) []const u8 {
    return switch (err) {
        error.HandlersNeverReady => "the handlers' process ended or said nothing: a handler " ++
            "file throws as it is loaded, or the SDK is not installed (npm install). " ++
            "`kissly dev` shows what it prints",
        error.ListsTooMany => std.fmt.comptimePrint(
            "tests/ holds more than {d} lists of steps, files that end in .steps",
            .{check_steps.lists_max},
        ),
        error.FolderLinked => "a folder on the way to framework/check/runs/repl, where " ++
            "`repl` keeps its files, is a link, and `repl` empties a folder of the project " ++
            "only. Take the link away",
        error.RecordTorn => "a record of what a step ran is cut short, which a disk with no " ++
            "room left does",
        error.FolderIsFile => "on the way to framework/check/runs/repl, where `repl` keeps " ++
            "its files, a file is where a folder would be. Take the file away",
        error.TestsTooMany => std.fmt.comptimePrint(
            "tests/ holds more than {d} tests",
            .{check_steps.tests_max},
        ),
        else => @errorName(err),
    };
}

// =====================================================================
// What begins `repl`
// =====================================================================

/// What begins `repl`, all of it in this one place: the text its steps
/// are read from, and through it the rows that are there before the first
/// step (`from`, read by `Reader`) and the time on the clock (a first
/// `at`, read by `check_run.Play.open`). Nothing else in this file knows
/// how `repl` begins.
const Start = struct {
    /// The test's file it begins from; null when it begins from nothing.
    path: ?[]const u8,
    /// The run's text: the file's, then standard input's.
    text: []const u8,
    /// How much of `text` is the file's, and its lines.
    file_size: u32,
    file_lines: u32,

    /// Read the file `name` gives, if it gives one, and standard input to
    /// its end. Null when it is refused, which is said.
    fn read(arena: std.mem.Allocator, name: []const u8, stderr: anytype) !?Start {
        const empty = std.mem.eql(u8, name, repl_command.start_empty);
        if (!repl_command.start_known(name)) {
            try command_error.write(stderr, .repl_start, "`repl` does not begin from `{s}`\n" ++
                "  = help: name what to begin from: `kissly repl empty`, the " ++
                "database as the migrations make it, or `kissly repl tests/<name>.test`, a " ++
                "test's start with its steps played\n", .{name});
            return null;
        }
        var text: std.ArrayListUnmanaged(u8) = .empty;
        var path: ?[]const u8 = null;
        if (!empty) {
            // `./tests/a.test` is `tests/a.test`: what a place says.
            path = try std.fs.path.resolve(arena, &.{name});
            const content = check_play.file_read(arena, path.?) catch |err| {
                try command_error.write(stderr, .test_missing, "{s} cannot be read\n" ++
                    "  = cause: {s}\n" ++
                    "  = help: name a test of the project, `kissly repl tests/<name>.test`, " ++
                    "or begin from nothing, `kissly repl empty`\n", .{
                    path.?,
                    switch (err) {
                        error.FileNotFound => "there is no such file here",
                        error.IsDir => "it is a folder",
                        else => @errorName(err),
                    },
                });
                return null;
            };
            try text.appendSlice(arena, content);
            // Standard input's first line is a line of its own.
            if (content.len > 0 and content[content.len - 1] != '\n') try text.append(arena, '\n');
        }
        const file_size: u32 = @intCast(text.items.len);
        const stdin = std.io.getStdIn().reader();
        const room = text_size_max + 1 - @min(text.items.len, text_size_max + 1);
        try text.ensureUnusedCapacity(arena, room);
        const sent = try stdin.readAll(text.unusedCapacitySlice()[0..room]);
        text.items.len += sent;
        if (text.items.len > text_size_max) {
            try command_error.write(stderr, .repl_large, "the steps are over " ++
                "{d} bytes\n" ++
                "  = why: they are read whole before the first is played, as a test's " ++
                "file is, and a test's file is at most so long\n" ++
                "  = help: send fewer steps\n", .{text_size_max});
            return null;
        }
        return .{
            .path = path,
            .text = text.items,
            .file_size = file_size,
            .file_lines = @intCast(std.mem.count(u8, text.items[0..file_size], "\n")),
        };
    }

    /// Whether the text begins with a test's own first line.
    fn named(start: *const Start) bool {
        return start.path != null;
    }

    /// The text, by the name its places are said with. Lines are counted
    /// through the file and on into standard input: one text, one count.
    fn file(start: *const Start, arena: std.mem.Allocator) !build_diagnostic.File {
        const path = start.path orelse return .{ .path = "standard input", .content = start.text };
        if (start.file_size == start.text.len) return .{ .path = path, .content = start.text };
        return .{
            .path = try std.fmt.allocPrint(arena, "{s}, then standard input", .{path}),
            .content = start.text,
        };
    }

    /// The file a `from` is read beside: the test's, or one of `tests/`.
    fn kept_beside(start: *const Start) []const u8 {
        return start.path orelse check_folders.tests_path ++ "/repl";
    }

    /// The first line of what `repl` prints: where it begins.
    fn say(start: *const Start, writer: anytype, kept: ?*const check_kept.File) !void {
        const count = App.schema().migrations.len;
        if (kept) |rows| {
            try writer.print("the rows of {s}, and the {d} {s} that follow them. ", .{
                rows.path,
                count - rows.number,
                build_diagnostic.plural(@intCast(count - rows.number), "migration", "migrations"),
            });
        } else if (count == 0) {
            try writer.writeAll("empty database. ");
        } else {
            try writer.print("empty database, made by the project's {d} {s}. ", .{
                count,
                build_diagnostic.plural(@intCast(count), "migration", "migrations"),
            });
        }
        try writer.writeAll("Nothing here is kept.\n");
        const path = start.path orelse return;
        if (start.file_size == start.text.len) {
            return writer.print("{s}: its steps are played.\n", .{path});
        }
        try writer.print("{s}: its steps are played, then standard input's, which is line " ++
            "{d} on.\n", .{ path, start.file_lines + 1 });
    }
};

// =====================================================================
// The text, read as a test's is
// =====================================================================

/// Where the step that holds the byte `at` of `text` begins: the last
/// line at or before it that begins a step, which is one that is not
/// empty and not indented. Zero when no such line is before it.
fn step_begin(text: []const u8, at: u32) u32 {
    assert(at <= text.len);
    var begin: u32 = 0;
    var line_start: u32 = 0;
    // Bounded: each turn passes a line.
    while (line_start <= at and line_start < text.len) {
        const line_end = std.mem.indexOfScalarPos(u8, text, line_start, '\n') orelse text.len;
        const line = text[line_start..line_end];
        if (line.len > 0 and line[0] != ' ' and line[0] != '\t' and line[0] != '\r') {
            begin = line_start;
        }
        line_start = @intCast(line_end + 1);
    }
    assert(begin <= at);
    return begin;
}

/// Where the step that begins at `begin` ends: where the next begins, or
/// the text's end.
fn step_end(text: []const u8, begin: u32) u32 {
    assert(begin <= text.len);
    var line_start = std.mem.indexOfScalarPos(u8, text, begin, '\n') orelse return @intCast(
        text.len,
    );
    line_start += 1;
    while (line_start < text.len) {
        const line_end = std.mem.indexOfScalarPos(u8, text, line_start, '\n') orelse text.len;
        const line = text[line_start..line_end];
        if (line.len > 0 and line[0] != ' ' and line[0] != '\t' and line[0] != '\r') {
            return @intCast(line_start);
        }
        line_start = line_end + 1;
    }
    return @intCast(text.len);
}

/// How many steps begin in `text` from `from` on.
fn steps_from(text: []const u8, from: u32) u32 {
    var count: u32 = 0;
    var begin = from;
    while (begin < text.len) {
        const line_end = std.mem.indexOfScalarPos(u8, text, begin, '\n') orelse text.len;
        // `from` is where a step begins, or the end of one.
        if (std.mem.trim(u8, text[begin..line_end], " \t\r").len > 0) count += 1;
        begin = step_end(text, begin);
    }
    return count;
}

/// Reads `repl`'s text, or the beginning of it, as `check` reads a
/// test's file (`check_play.test_read`), but for the `->` that may be
/// left out.
const Reader = struct {
    arena: std.mem.Allocator,
    start: *const Start,
    /// The project's tables, and no row.
    storage: *App.Storage,
    lists: []const check_lists.List,
    /// The texts the project's tests show, and the run's whole text.
    shown: *const check_shown.Shown,
    kept_files: check_kept.Files,

    const Read = struct {
        /// With the steps of its lists in place; null when it was refused.
        written: ?check_steps.Test = null,
        refusals: Refusals = .{},
        /// The first step that plays a list that is refused in its own
        /// file: the line, and the list.
        list: ?struct { line: check_steps.Word, list: *const check_lists.List } = null,
        /// The rows it begins from. With refusals of its own, or a
        /// migration that fails on them, nothing is played.
        kept: ?*const check_kept.File = null,

        fn refused(result: *const Read) bool {
            return result.written == null;
        }

        /// The place of the first thing refused.
        fn refused_at(result: *const Read) u32 {
            assert(result.refused());
            var at: u32 = std.math.maxInt(u32);
            for (result.refusals.items.const_slice()) |*refusal| at = @min(at, refusal.span.start);
            if (result.list) |played| at = @min(at, played.line.at);
            assert(at != std.math.maxInt(u32));
            return at;
        }
    };

    fn read(reader: *Reader, text: []const u8) !Read {
        const arena = reader.arena;
        var result: Read = .{ .refusals = .{ .names = check_names.of(App) } };
        const parsed = try check_steps.parse_repl(
            arena,
            text,
            reader.start.named(),
            &result.refusals,
        ) orelse return result;
        assert(result.refusals.total == 0);
        if (parsed.steps.len > 0) {
            const Before = check_before.BeforeType(App);
            try Before.check(arena, reader.storage.db, reader.lists, &parsed, &result.refusals);
            for (parsed.steps) |*step| {
                if (step.action != .plays) continue;
                const name = step.action.plays.list.text;
                const list = check_lists.find(reader.lists, name) orelse continue;
                if (list.refusals.total == 0) continue;
                result.list = .{ .line = step.line, .list = list };
                break;
            }
            try reader.shown.refuse(parsed.steps, &result.refusals);
        }
        if (result.refusals.total > 0 or result.list != null) return result;
        if (parsed.from) |from| {
            const beside = reader.start.kept_beside();
            result.kept = try reader.kept_files.take(beside, from, &result.refusals) orelse {
                assert(result.refusals.total > 0);
                return result;
            };
        }
        result.written = try check_lists.expand(arena, reader.lists, &parsed, &result.refusals);
        if (result.written == null) assert(result.refusals.total > 0);
        return result;
    }
};

/// The steps of the text that can be played, and what stopped the reading
/// when not all of it can.
const Played = struct {
    read: Reader.Read,
    /// The first step that is refused: where it begins and ends in the
    /// text, and the reading that refused it.
    stopped: ?struct { read: Reader.Read, begin: u32, end: u32 } = null,
};

/// The longest beginning of the text that can be played whole: every step
/// before the first that is refused. A step that is refused is refused
/// with the steps before it alone: nothing after it was read for them.
fn text_read(reader: *Reader) !Played {
    const text = reader.start.text;
    var played: Played = .{ .read = try reader.read(text) };
    var size: u32 = @intCast(text.len);
    // Bounded: each turn leaves out a step at least, of which a text has
    // as many as lines at most.
    while (played.read.refused()) {
        const begin = step_begin(text[0..size], played.read.refused_at());
        assert(begin < size or size == 0);
        played.stopped = .{ .read = played.read, .begin = begin, .end = step_end(text, begin) };
        size = begin;
        if (size == 0 and reader.start.named()) {
            // Its first line is refused: there are no steps to read.
            played.read = .{ .written = null };
            return played;
        }
        played.read = try reader.read(text[0..size]);
    }
    return played;
}

// =====================================================================
// The run
// =====================================================================

fn run(allocator: std.mem.Allocator, arguments: *const Arguments) !Exit {
    var arena_instance = std.heap.ArenaAllocator.init(allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const stderr = std.io.getStdErr().writer();
    const stdout = std.io.getStdOut().writer();
    const start = try Start.read(arena, arguments.start, stderr) orelse return .refused;

    var made = try check_made.Made.init(App.schema());
    defer made.deinit();

    var storage = try made.storage(App.schema());
    defer storage.deinit();

    const lists = try check_play.lists_read(arena, &storage) orelse return .refused;
    var shown = try check_play.shown_read(
        arena,
        if (start.path) |path| &.{path} else &.{},
        lists,
    );
    // Its own `shows` too, wherever in it they stand: as a test's own.
    try shown.test_add(start.text);
    var reader: Reader = .{
        .arena = arena,
        .start = &start,
        .storage = &storage,
        .lists = lists,
        .shown = &shown,
        .kept_files = .{ .arena = arena, .schema = App.schema() },
    };
    const text = try text_read(&reader);
    const file = try start.file(arena);
    var repl: Repl = .{
        .allocator = allocator,
        .arena = arena,
        .start = &start,
        .file = file,
        .data = arguments.data,
        .lines = .{ .arena = arena },
        .text_whole = text.stopped == null,
    };
    if (try kept_refused(file, &text.read)) |exit| return exit;
    try start.say(stdout, text.read.kept);
    if (text.read.written) |*parsed| {
        var written = parsed.*;
        // What a failure is shown under.
        if (written.name.text.len == 0) written.name.text = steps_name;
        if (written.steps.len > 0) {
            const handlers = try std.mem.concat(arena, u8, &.{
                check_units.environment, arguments.handlers,
            });
            const begins = if (text.read.kept) |kept| &kept.made.? else &made;
            try repl.play(&written, handlers, begins);
        }
    }
    if (text.stopped) |*stopped| {
        repl.left += steps_from(start.text, stopped.begin);
        // After what the steps before it printed. A run that ended at
        // a step before it has said why, and says no second reason.
        if (!repl.ended) {
            try repl.text_refused(stderr, &stopped.read, stopped.begin, stopped.end);
            repl.exit = .refused;
        }
    }
    try repl.end_say(stdout);
    return repl.exit;
}

/// Whether the kept rows the run begins from cannot be begun from,
/// which is said: the file is refused, or a migration failed on its rows.
fn kept_refused(file: build_diagnostic.File, read: *const Reader.Read) !?Exit {
    const kept = read.kept orelse return null;
    if (kept.refusals.total > 0) {
        const stderr = std.io.getStdErr().writer();
        try kept.refusals.write(stderr, .{ .path = kept.path, .content = kept.content });
        try stderr.print("{s}: nothing played, as the steps begin from it\n", .{kept.path});
        return .refused;
    }
    if (kept.failed == null) return null;
    var written = read.written.?;
    if (written.name.text.len == 0) written.name.text = steps_name;
    try check_kept.failed_write(std.io.getStdOut().writer(), file, &written, kept);
    return .failed;
}

/// The name a failure is shown under when the run began from no test.
const steps_name = "the steps";

const Repl = struct {
    allocator: std.mem.Allocator,
    arena: std.mem.Allocator,
    start: *const Start,
    file: build_diagnostic.File,
    /// The folder of the run's database, log and record.
    data: []const u8,
    lines: repl_shown.Lines,
    exit: Exit = .held,
    /// It ended before the last step it was given to play: at a step it
    /// refused, or at a failure that the later steps stand on.
    ended: bool = false,
    /// The steps played, those of them that failed, and those that were
    /// not played: after a refusal, or after a failure that ends it.
    played: u32 = 0,
    failed: u32 = 0,
    left: u32 = 0,
    /// Every step of the text was read: none was refused.
    text_whole: bool,

    /// Play the steps, each on the server the one before it left, and
    /// print what each came to.
    fn play(
        repl: *Repl,
        written: *const check_steps.Test,
        handlers: []const u8,
        made: *const check_made.Made,
    ) !void {
        assert(written.steps.len > 0);
        assert(written.steps.len <= steps_max);
        const arena = repl.arena;

        try check_play.folder_empty(std.fs.cwd(), repl.data);
        const db = try data_folder.database_path(arena, repl.data);
        // What a step's CALLs take is let go after it.
        var step_arena = std.heap.ArenaAllocator.init(repl.allocator);
        defer step_arena.deinit();

        var calls: check_run.Calls = .{ .arena = step_arena.allocator() };
        const setup: check_run.Setup = .{
            .allocator = repl.allocator,
            .db = db,
            .handlers = handlers,
            .handlers_started = try replay.HandlersProcess.start(
                repl.allocator,
                handlers,
                .held_back,
            ),
            // Megabytes: too large for the stack.
            .sim = try arena.create(check_run.Simulation),
            .frames = try arena.create([failure_record.frames_size]u8),
            .calls = &calls,
            .made = made,
            .repl = true,
        };
        var player: check_run.Play = undefined;
        try player.open(arena, &setup, written);
        defer player.close();

        player.runner.rows_changed_watch();

        var world: World = .{
            .player = &player,
            .calls = &calls,
            .step_arena = &step_arena,
            .start_us = player.runner.sim.clock.now_us,
            .log_end = player.log_start,
        };
        for (0..written.steps.len) |number| {
            assert(repl.played == number);
            try repl.step_play(&world, written, @intCast(number));
            if (repl.ended) return;
        }
        // What a test's end is held to, said and not held to here.
        // Not after a step that is refused: the steps played are not all.
        // Nor after one that failed: `check` ends there, and it is said.
        if (!repl.text_whole or repl.failed > 0) return;
        try repl.end_asked(written, &player, &try player.end_failures());
    }

    /// What `kissly check` would still ask of these steps as a test, when
    /// each of them held: a worker that still runs at the end, a worker's
    /// end with no `given`. Each of them, where `check` stops at the
    /// first: nothing here is mended and played again. With them, the
    /// steps that say no `->`, for which `check` refuses a test's file
    /// before it plays it. `repl` has no end, so it is said and changes
    /// no exit code.
    fn end_asked(
        repl: *Repl,
        written: *const check_steps.Test,
        player: *check_run.Play,
        failures: *const [check_run.Play.end_failures_max]?check_failure.Failure,
    ) !void {
        assert(repl.lines.text.items.len == 0);
        var asked: u32 = 0;
        for (failures) |*failure| asked += @intFromBool(failure.* != null);
        if (asked == 0) return;
        const stdout = std.io.getStdOut().writer();
        try stdout.writeAll("every step held. As a test, `kissly check` would still fail " ++
            "these steps at their end:\n");
        for (failures) |*failure| {
            const found = if (failure.*) |*found| found else continue;
            try repl.failure_say(written, &player.runner, player.log_start, found);
        }
        var unsaid: u32 = 0;
        for (written.steps) |*step| switch (step.action) {
            .request, .worker_end, .expect => unsaid += @intFromBool(step.answer == .unsaid),
            // They answer nothing, and no page is opened here.
            .let, .at, .after, .packs, .runs_late, .plays, .page => {},
        };
        if (unsaid > 0) try repl.lines.text.writer(repl.arena).print("And before it plays " ++
            "a test, `kissly check` refuses one with a step that has no `->` under it: " ++
            "{d} of these steps {s} none.\n", .{ unsaid, if (unsaid == 1) "has" else "have" });
        try repl.flush(stdout);
    }

    /// The world `repl`'s steps are played on, each on what the one
    /// before it left, and what is kept of it from step to step.
    const World = struct {
        player: *check_run.Play,
        /// The CALLs of the step that is being played.
        calls: *check_run.Calls,
        /// What a step's CALLs take is let go after it.
        step_arena: *std.heap.ArenaAllocator,
        /// The time the run began at.
        start_us: i64,
        /// Where the server's log ended before the step.
        log_end: u64,
        /// The line of the list whose steps are being played.
        list_line: ?u32 = null,
    };

    /// Play one step, and print what it came to. `ended` after a step
    /// that is not played, or that was not played whole.
    fn step_play(
        repl: *Repl,
        world: *World,
        written: *const check_steps.Test,
        index: u32,
    ) !void {
        assert(!repl.ended);
        const stdout = std.io.getStdOut().writer();
        const stderr = std.io.getStdErr().writer();
        const runner = &world.player.runner;
        const step = &written.steps[index];
        const left: u32 = @intCast(written.steps.len - index);
        try repl.step_say(step, runner.sim.clock.now_us, world.start_us, &world.list_line);
        if (try repl.step_refused(stderr, stdout, runner, step)) {
            repl.exit = .refused;
            repl.ended = true;
            repl.left = left;
            return;
        }
        const changed_before = runner.rows_changed_total();
        const failure = try world.player.step(index);
        repl.played += 1;
        const step_run = &runner.steps.items[index];
        assert(step_run.log_end >= world.log_end);
        var step_shown: repl_shown.Shown = .{
            .arena = world.step_arena.allocator(),
            .lines = &repl.lines,
            .runner = runner,
            .start_us = world.start_us,
            .calls = world.calls.items.items,
            .log = try repl.log_read(
                world.step_arena.allocator(),
                runner,
                world.log_end,
                step_run.log_end,
            ),
            .changed = runner.rows_changed_total() - changed_before,
        };
        try step_shown.step_write(step, step_run);
        try repl.lines.step_end();
        world.log_end = step_run.log_end;
        if (failure) |*found| {
            assert(found.step == index);
            repl.failed += 1;
            repl.exit = .failed;
            try repl.failure_say(written, runner, world.player.log_start, found);
        }
        try repl.flush(stdout);
        world.calls.* = .{ .arena = world.step_arena.allocator() };
        _ = world.step_arena.reset(.retain_capacity);
        if (failure) |*found| if (!found.step_whole) {
            repl.left = left - 1;
            repl.ended = true;
            try stdout.writeAll("no step after this one is played: it was not played " ++
                "whole, and they stand on it\n");
        };
    }

    /// The step's own line, with the time it is played at. A list's steps
    /// are under the line that plays the list, each by its own line.
    fn step_say(
        repl: *Repl,
        step: *const Step,
        now_us: i64,
        start_us: i64,
        list_line: *?u32,
    ) !void {
        var time: std.ArrayListUnmanaged(u8) = .empty;
        try repl_shown.time_write(time.writer(repl.arena), now_us, start_us);
        const played = step.played orelse {
            list_line.* = null;
            return repl.lines.print(.step, "{s} > {s}", .{ time.items, step.line.text });
        };
        if (list_line.* == null or list_line.*.? != played.line.at) {
            list_line.* = played.line.at;
            try repl.lines.print(.step, "{s} > {s}", .{ time.items, played.line.text });
            try repl.lines.step_end();
        }
        try repl.lines.print(.step, "{s} >   {s}", .{ time.items, step.line.text });
    }

    fn flush(repl: *Repl, stdout: anytype) !void {
        try stdout.writeAll(repl.lines.text.items);
        repl.lines.text.items.len = 0;
    }

    /// The entries the server's log gained from `from` to `to`.
    fn log_read(
        repl: *Repl,
        arena: std.mem.Allocator,
        runner: *check_run.Runner,
        from: u64,
        to: u64,
    ) ![]const u8 {
        _ = repl;
        assert(from <= to);
        const log = try std.fs.cwd().openFile(try runner.sim.path(".wal"), .{});
        defer log.close();

        const bytes = try arena.alloc(u8, to - from);
        if (try log.preadAll(bytes, from) != bytes.len) return error.LogCutShort;
        return bytes;
    }

    /// What `check` says of a test's step that failed, said of this one.
    fn failure_say(
        repl: *Repl,
        written: *const check_steps.Test,
        runner: *check_run.Runner,
        log_start: u64,
        failure: *const check_failure.Failure,
    ) !void {
        const steps = runner.steps.items;
        const log = try repl.log_read(repl.arena, runner, 0, steps[steps.len - 1].log_end);
        try check_failure.write(repl.lines.text.writer(repl.arena), &.{
            .file = repl.file,
            .written = written,
            .steps = steps,
            .log_start = log_start,
            .log = log,
            .data = repl.data,
        }, failure);
    }

    /// Whether the step has a line that looks for an element, which is
    /// said: the program that runs pages answers it, and `repl` starts
    /// none.
    fn element_refused(
        repl: *Repl,
        stderr: anytype,
        stdout: anytype,
        step: *const Step,
        place: u32,
    ) !bool {
        const lines: []const check_steps.PageLine = switch (step.action) {
            .request => |*request| request.page,
            else => &.{},
        };
        for (lines) |*line| {
            const has = line.has orelse continue;
            try repl.flush(stdout);
            try command_error.write(stderr, .repl_page, "`repl` does not look for an " ++
                "element yet\n" ++
                "  --> {s}:{d}\n" ++
                "  = why: `{s}` is a selector, answered by the program that runs pages, " ++
                "which `repl` does not start yet\n" ++
                "  = help: a text in double quotes is read here, `shows \"Cancelled\"`; " ++
                "`kissly check` plays a test that looks for an element\n", .{
                repl.file.path, place, has.selector.text,
            });
            return true;
        }
        return false;
    }

    /// Whether the step is one `repl` does not play, which is said:
    /// a step on a page, the end of a worker that was not asked for, an
    /// end the server would refuse.
    fn step_refused(
        repl: *Repl,
        stderr: anytype,
        stdout: anytype,
        runner: *check_run.Runner,
        step: *const Step,
    ) !bool {
        const place = step_place(repl.file, step);
        const on_page = switch (step.action) {
            .page => true,
            .request => |*request| request.opens,
            else => false,
        };
        if (on_page) {
            try repl.flush(stdout);
            try command_error.write(stderr, .repl_page, "`repl` does not open a page " ++
                "yet\n" ++
                "  --> {s}:{d}\n" ++
                "  = why: `opens`, `clicks`, `types` and `sees` run a page's own code, in a " ++
                "program that `repl` does not start yet\n" ++
                "  = help: send the request the page sends, `ann POST /orders {{...}}`, or " ++
                "read the page once, `ann GET /orders`; `kissly check` plays a test that " ++
                "opens a page\n", .{ repl.file.path, place });
            return true;
        }
        if (try repl.element_refused(stderr, stdout, step, place)) return true;
        if (step.action != .worker_end) return false;
        const refusal = try end_refusal(runner, &step.action.worker_end) orelse return false;
        try repl.flush(stdout);
        const end = &step.action.worker_end;
        switch (refusal) {
            .unasked => |running| try command_error.write(stderr, .worker_unasked, "`{s} " ++
                "${s}` does not run, so it cannot end\n" ++
                "  --> {s}:{d}\n" ++
                "  = cause: {s}\n" ++
                "  = why: an end for a worker that no action asked for is an answer that " ++
                "could never come\n" ++
                "  = help: play the step whose action asks for it first, and end it by the " ++
                "id it was asked with\n", .{
                end.worker.text, end.id.text, repl.file.path, place, running,
            }),
            .shape => |what| try command_error.write(stderr, .worker_end_shape, "the data " ++
                "`{s} ${s}` ends with is not what the server takes of a worker\n" ++
                "  --> {s}:{d}\n" ++
                "  = cause: {s}\n" ++
                "  = help: a worker gives the action it names one JSON object of at most " ++
                "{d} bytes, with the values of its `$names` in it\n", .{
                end.worker.text,            end.id.text, repl.file.path, place, what,
                protocol.worker_result_max,
            }),
        }
        return true;
    }

    /// The lines of a refused step, as `check` says them of a test.
    fn text_refused(
        repl: *Repl,
        stderr: anytype,
        read: *const Reader.Read,
        begin: u32,
        end: u32,
    ) !void {
        assert(read.refused());
        assert(begin <= end);
        // Of the first step refused, and of no step after it: those were
        // read with a step before them that is not played.
        var first: Refusals = .{};
        for (read.refusals.items.const_slice()) |refusal| {
            if (refusal.span.start < begin or refusal.span.start >= @max(end, begin + 1)) continue;
            first.items.push(refusal);
            first.total += 1;
        }
        try first.write(stderr, repl.file);
        const played = read.list orelse {
            // Every reading that is refused says why.
            assert(first.total > 0);
            return;
        };
        if (played.line.at < begin or played.line.at >= @max(end, begin + 1)) return;
        const list = played.list;
        try list.refusals.write(stderr, .{ .path = list.path, .content = list.content });
        try stderr.print("{s}: not played, as {s}:{d} plays it\n\n", .{
            list.path,
            repl.file.path,
            build_diagnostic.location(repl.file.content, played.line.at).line,
        });
    }

    /// The run's last line: how many steps, and what became of them.
    fn end_say(repl: *Repl, stdout: anytype) !void {
        assert(repl.failed <= repl.played);
        assert(repl.lines.text.items.len == 0);
        if (repl.played == 0 and repl.left == 0 and repl.exit == .held) {
            try stdout.writeAll("no step was given: `repl` plays the steps of the test " ++
                "it begins from, then those sent to it\n");
        }
        try stdout.print("{d} {s} played", .{
            repl.played,
            build_diagnostic.plural(repl.played, "step", "steps"),
        });
        if (repl.failed > 0) try stdout.print(", {d} failed", .{repl.failed});
        if (repl.left > 0) try stdout.print(", {d} not played", .{repl.left});
        try stdout.writeAll("\n");
        const left_out = repl.lines.total_left_out;
        if (left_out > 0) try stdout.print("{d} {s} not printed: `repl` prints at most " ++
            "{d}, and past them a step's own line and its answer\n", .{
            left_out,
            build_diagnostic.plural(left_out, "line was", "lines were"),
            repl_shown.repl_lines_max,
        });
        switch (repl.exit) {
            .held => assert(repl.failed == 0 and repl.left == 0),
            .failed => assert(repl.failed > 0),
            .refused => {},
        }
    }
};

/// The line of the run's text a step is on: its own, or the line that
/// plays its list.
fn step_place(file: build_diagnostic.File, step: *const Step) u32 {
    const line = if (step.played) |played| played.line else step.line;
    return build_diagnostic.location(file.content, line.at).line;
}

/// Why a worker's end is not played: no run of the worker is there for
/// the id, or the data it ends with is not what the server takes of a
/// worker. Null when the step can be played.
///
/// The shape is the server's own two checks of a named result:
/// `protocol.parse_worker_result` (data of 2 bytes at least and
/// `protocol.worker_result_max` at most) and `Workers.named_take` (the
/// worker's source names the action, and the data is JSON). The parser
/// and `check_before.zig` hold the written data to them, as they hold a
/// test's; what is left for here is the size once its `$names` have
/// their values, which only a step that is about to be played knows.
fn end_refusal(
    runner: *check_run.Runner,
    end: *const check_steps.WorkerEnd,
) !?union(enum) { unasked: []const u8, shape: []const u8 } {
    // Every name has a value: `check_before.zig`.
    const id = switch (runner.values.get(end.id.text).?) {
        .text => |text| stdx.parse_uuid(text),
        else => null,
        // Not an id: the player says so, as it says it of a test.
    } orelse return null;
    switch (runner.run_of(end.worker.text, id)) {
        // More than one, or one that waits for a process, was asked for:
        // what the player says of it is said.
        .one, .waits, .several => {},
        .none => |count| {
            assert(count == 0);
            return .{ .unasked = try runner.running_words() };
        },
    }
    // The player's own check of it, which a test is held to as well.
    const size = try runner.end_data_over(end) orelse return null;
    return .{ .shape = try std.fmt.allocPrint(
        runner.arena,
        check_run.Runner.end_data_over_words,
        .{ size, protocol.worker_result_max },
    ) };
}

const testing = std.testing;

test "repl: where the step of a place begins and ends, and how many follow" {
    const text = "test: a name\n" ++ // 0
        "\n" ++ // 13
        "ann GET /\n" ++ // 14
        "    -> home ok\n" ++ // 24
        "\n" ++ // 39
        "bob GET /\n" ++ // 40
        "\tshows \"x\"\n" ++ // 50
        "after 5s"; // 61
    try testing.expectEqual(@as(u32, 0), step_begin(text, 0));
    try testing.expectEqual(@as(u32, 0), step_begin(text, 13));
    try testing.expectEqual(@as(u32, 14), step_begin(text, 14));
    try testing.expectEqual(@as(u32, 14), step_begin(text, 30));
    try testing.expectEqual(@as(u32, 14), step_begin(text, 39));
    try testing.expectEqual(@as(u32, 40), step_begin(text, 55));
    try testing.expectEqual(@as(u32, 61), step_begin(text, 61));
    try testing.expectEqual(@as(u32, 61), step_begin(text, @intCast(text.len)));

    try testing.expectEqual(@as(u32, 14), step_end(text, 0));
    try testing.expectEqual(@as(u32, 40), step_end(text, 14));
    try testing.expectEqual(@as(u32, 61), step_end(text, 40));
    try testing.expectEqual(@as(u32, text.len), step_end(text, 61));

    try testing.expectEqual(@as(u32, 3), steps_from(text, 14));
    try testing.expectEqual(@as(u32, 2), steps_from(text, 40));
    try testing.expectEqual(@as(u32, 1), steps_from(text, 61));
    try testing.expectEqual(@as(u32, 0), steps_from(text, @intCast(text.len)));
    try testing.expectEqual(@as(u32, 0), steps_from("", 0));
    // A text of empty lines holds no step.
    try testing.expectEqual(@as(u32, 0), step_begin("\n\n", 2));
    try testing.expectEqual(@as(u32, 0), steps_from("\n\n", 0));
}
