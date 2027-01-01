//! A written test (`tests/*.test`): its steps as data, the text's parser
//! and its printer. The format is the owner's (`docs/internal/decision-test-format.md`):
//!
//!     test: the stock is back after a cancel
//!
//!     ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}]}
//!         -> create_order ok
//!     charge_payment $order ends payment_declined {"reason": "card refused"}
//!         given {"amount": 3998, "key": "$order"}
//!         -> ok
//!     ann POST /orders/$order/cancel
//!         -> cancel_order ok
//!         hides "Order not found"
//!     expect SELECT inventory FROM products WHERE id = $lamp
//!         -> 5
//!
//! A file that somebody adds in a page is a step of its own, before the
//! request that names it, and says who may see it:
//!
//!     ann packs $photo jpg 48213 private
//!
//! A list of steps (`tests/sign_in.steps`) is the same text with another
//! first line, `steps: ...`, and `they` for the person: a test plays it in
//! one line, `ann plays sign_in {"email": "ann@example.com"}`, and
//! `check_lists.zig` puts its steps in the place of that line. Nothing
//! that plays, learns from or counts a test's steps sees the line.
//!
//! One type of step for every run: one a person writes, and one `check`
//! finds and keeps as a test. `write` prints what `parse` reads, and
//! `check_steps_fuzz.zig` holds the two to each other.
//!
//! A step begins its line, and what is expected of it is indented under
//! it. A line is one step, or one expectation; empty lines are passed
//! over. Nothing here knows a project: which actions there are, and
//! whether its SQL prepares, is `check_before.zig`'s.
//!
//! `parse` reads outside input: any bytes. It refuses what it does not
//! know, naming the place, and goes on with the next step, so that a
//! developer sees every mistake of a file at once.

const std = @import("std");
const assert = std.debug.assert;
const http = @import("dte/http.zig");
const json_check = @import("dte/json_check.zig");
const pack_name = @import("dte/pack_name.zig");
const pack_store = @import("dte/pack_store.zig");
const parse_bytes = @import("dte/parse.zig");
const protocol = @import("dte/protocol.zig");
const check_has = @import("check_has.zig");
const check_data = @import("check_data.zig");
const check_refusal = @import("check_refusal.zig");

const Refusals = check_refusal.Refusals;

/// The most bytes of a test's file. The whole file is read into memory
/// before it is parsed. A step of a test a person writes is under 200
/// bytes; a run of `check` kept as a test is 200 requests
/// (`docs/plans/check.md`), whose longest bodies are 64 KiB but whose
/// usual ones are under 1 KiB. A longer file is refused.
pub const file_size_max = 1024 * 1024;

/// The most steps of a test: five times the 200 requests of a run of
/// `check`, which may be kept as one, with its workers' ends between
/// them. At a few milliseconds a step, a test at the limit takes
/// seconds. One more is refused.
pub const steps_max = 1000;

/// The most tests of a project. They are listed and read before the
/// first is run; at a file of 2 KiB, 2 MiB. A larger project's are
/// refused, none run: a part run in silence would read as all of them.
pub const tests_max = 1_000;

/// The most lists of steps of a project. Each is read, and checked
/// against the project, before the first test is run. An application of
/// 111 tests had one thing worth a list; past a hundred, tests are read
/// by looking lists up. A larger project's are refused, none run.
pub const lists_max = 100;

/// The most bytes of the values one `plays` gives. It bounds what a test
/// grows to, as a value is written wherever its list uses it. A form a
/// person fills in is under 1 KiB. More is refused.
pub const play_values_size_max = 4 * 1024;

/// The most actions one step runs: crons run at each of their times in
/// an `after`, and it goes on until the time has passed.
///
/// What it bounds: how long one step takes. A run of a cron that finds
/// nothing is 0.14 ms, so a step at the limit is about two minutes, and
/// one with no end in sight (a cron of every second through a year) stops
/// there. Why this number: an application may have three crons of every
/// ten seconds, and a test may need the 30 days a session lives, the
/// longest time a rule of the framework has: 777,600 runs. A limit an
/// application meets makes its author change its crons for its tests, so
/// it is far from what one has. What an excess gets: the step fails and
/// says to pass the time in several. Who checks: `check_run.time_pass`.
///
/// No memory is sized by it. A step keeps 64 operations and what they
/// answered, whatever ran (`check_run.operations_kept_max`), and `check`
/// 64 MiB of the CALLs of a test to give again (`check_run.Calls`): 170
/// MB for the whole program at the limit, as at a tenth of it. `repl`
/// reads the step's log too, 170 bytes for each run that wrote a row.
pub const step_operations_max = 800_000;
/// The most bytes of a test's name: a sentence, shown on one line.
pub const test_name_size_max = 128;

/// The most bytes of a person's or a value's name, and of an action's,
/// a status's or a worker's: the build's own limit for an action's name.
pub const name_size_max = protocol.operation_name_max;

/// The most people of a test. Each is a browser with a cookie of its
/// own; a story with more than a few is not one a person follows.
pub const people_max = 16;

/// The most `$names` of a test, given by first use or by `let`: each is
/// bound to the SQL that uses it, and looked for by name. A run of 200
/// requests that each make a row of their own needs 200.
pub const names_max = 256;

/// The most `shows` and `hides` of one request.
pub const page_lines_max = 32;

/// The most `->` of a step on a page: the requests one press sends. A
/// button's handler calls one action, or a few one after another; a press
/// that sends more is a loop. One more is refused.
pub const page_answers_max = 8;

/// The most bytes of the text a step presses or types, and of the name of
/// what it types in, as written. What a person types in a field is a
/// line; a longer text is a request's body, sent as one. More is refused.
pub const page_text_size_max = 1024;

/// The most rows an `expect` lists. A test that needs more says the
/// same with `count(*)` or `sum(...)`.
pub const rows_max = 64;

/// The most values of a row, the columns of its `SELECT`: a line of 32
/// values is past what a person compares.
pub const columns_max = 32;

/// The most bytes of a `given`: what an action can pass a worker, its
/// dispatch less the id, as the SDK refuses more at the call. A longer
/// one could be equal only by the spaces in it. It bounds the depth of
/// the data too: a level takes two bytes.
pub const given_size_max = protocol.worker_args_max - @sizeOf(u128);

/// The most time one `after` lets pass: a year, longer than anything
/// the framework keeps (a session is 30 days). Crons run at each of
/// their times in it, which the runner bounds.
pub const after_seconds_max = 366 * std.time.s_per_day;

/// The years `at` takes: from 2000, before any application of this
/// framework, to the last a date writes in four digits.
pub const at_year_min = 2000;
pub const at_year_max = 9999;

/// A part of the file's text, and where it begins in it. A step made in
/// memory, not read from a file, has places of zero: nothing that
/// compares or prints steps reads them.
pub const Word = struct {
    text: []const u8,
    at: u32 = 0,
    /// The bytes it has in the file, where they are not the text: a
    /// list's `$email` in a test that plays the list is its value.
    size: ?u32 = null,

    /// Where it ends in the file.
    pub fn end(word: Word) u32 {
        return word.at + (word.size orelse @as(u32, @intCast(word.text.len)));
    }

    fn eql(a: Word, b: Word) bool {
        return std.mem.eql(u8, a.text, b.text);
    }

    fn eql_maybe(a: ?Word, b: ?Word) bool {
        if (a == null or b == null) return a == null and b == null;
        return a.?.eql(b.?);
    }

    /// The part of the word from `start` to `end`.
    pub fn part(word: Word, start: usize, stop: usize) Word {
        assert(start <= stop);
        assert(stop <= word.text.len);
        // Its bytes in the file are others: the whole of it is shown.
        if (word.size) |size| {
            return .{ .text = word.text[start..stop], .at = word.at, .size = size };
        }
        return .{ .text = word.text[start..stop], .at = word.at + @as(u32, @intCast(start)) };
    }
};

pub const Test = struct {
    name: Word,
    /// `from kept/0001_january.sql`, the line under the name: the file of
    /// rows the test begins from, as it is written, from the test's own
    /// folder. Null, and it begins with what the migrations make.
    from: ?Word = null,
    steps: []const Step,
};

pub const Step = struct {
    /// The step's line, whole.
    line: Word,
    action: Action,
    /// The step is a list's, and its places are in the list's file.
    played: ?*const Played = null,
    /// Whether its `->` is written. A test's step always says what it
    /// answers. `repl`'s (`parse_repl`, `repl.zig`) may leave it out:
    /// what it answers is then printed and held to nothing, and the words
    /// of the answer in its action (a request's `expected`, a worker's end's
    /// `status` and failure action, an `expect`'s rows, the requests a press
    /// sends) are empty, and nothing reads them.
    answer: enum { said, unsaid } = .said,
};

/// A list, played by a line of a test.
pub const Played = struct {
    /// The list's file.
    path: []const u8,
    content: []const u8,
    /// The test's line.
    line: Word,
    /// The values that line gives the list.
    values: []const Plays.Field,
};

pub const Action = union(enum) {
    request: Request,
    worker_end: WorkerEnd,
    expect: Expect,
    let: Let,
    at: At,
    after: After,
    packs: Packs,
    runs_late: RunsLate,
    /// Only as a test's text has it: `check_lists.expand` puts the list's
    /// steps in its place before anything is run.
    plays: Plays,
    /// What a person does on the page they have open.
    page: PageStep,

    /// The `$name` this step gives a value itself, without its `$`: a
    /// name that has one already is refused, and a list's is its own.
    pub fn name_given(action: *const Action) ?Word {
        return switch (action.*) {
            .let => |*let| let.name,
            .packs => |*packs| packs.name,
            .request, .worker_end, .expect, .at, .after, .runs_late, .plays, .page => null,
        };
    }
};

/// `ann packs $photo jpg 48213 private`: a file that a page's `pack` has
/// sent, whole, and that nothing has saved yet. `$photo` is its name from
/// here on. Who may see it is always written (owner, 2026-12-28): a test
/// that left it out would say nothing of what the page has to say.
pub const Packs = struct {
    who: Word,
    /// Without its `$`.
    name: Word,
    extension: pack_name.Extension,
    size: u32,
    access: pack_name.Kind,
    /// As a `let`'s.
    shown: ?[]const u8 = null,
};

/// `ann clicks "Try the payment again"`, `ann types "lamp" in "Search"`,
/// `ann sees`: a step on the page a person opened (`ann opens /orders`,
/// a `Request` whose `opens` is set), played by the page's own code
/// (`check_pages.zig`). The words are the owner's
/// (`docs/plans/page-tests.md`).
pub const PageStep = struct {
    who: Word,
    act: Act,
    /// `in #order-$order`: the id of the element the step is narrowed to,
    /// without its `#`, as written, with its `$names`.
    in: ?Word,
    /// Each `-> action status`: a request the step sent, in the order
    /// sent. None under `sees`, and none beside `nothing`.
    expected: []const Answer,
    /// `-> nothing`: the step sends no request.
    nothing: ?Word,
    page: []const PageLine,

    pub const Act = union(enum) {
        /// The one button or link whose text is this.
        clicks: Text,
        /// The one field of this name, given this text. A text that is
        /// one `$name` is that value.
        types: struct { text: Text, control: Text },
        /// Nothing is done: the page as it is now.
        sees,
    };

    pub const Text = struct {
        /// What the quoted text says, its escapes read.
        text: []const u8,
        /// The quoted text, as written.
        source: Word,
    };

    pub const Answer = struct { action: Word, status: Word };

    /// The `$name` a typed text is, whole; null for any other text.
    pub fn name_typed(text: []const u8) ?[]const u8 {
        if (text.len < 2 or text[0] != '$') return null;
        return if (name_valid(text[1..])) text[1..] else null;
    }
};

/// `ann plays sign_in {"email": "ann@example.com"}`.
pub const Plays = struct {
    who: Word,
    /// The list, by its file's name.
    list: Word,
    /// One JSON object, as written; none when the list uses no value.
    data: ?Word,
    /// The fields of it, in the order written, each once.
    values: []const Field,

    /// A value given to a list: a text, a number or a `$name`.
    pub const Field = struct {
        /// Without its quotes.
        name: Word,
        /// As written, with its quotes.
        source: Word,
        value: ListValue,
    };

    pub const ListValue = union(enum) {
        /// What a `$name` of the test stands for.
        name: []const u8,
        /// A text, its escapes read.
        text: []const u8,
        /// A number, as written.
        number: []const u8,
    };
};

/// `ann POST /orders {...}`: who asks, and for what.
pub const Request = struct {
    who: Word,
    method: http.Method,
    /// As written, with its `$names`.
    path: Word,
    /// One JSON object, as written, with its `$names`; none for a GET.
    body: ?Word,
    /// The action the path reaches, and the status it answers.
    expected: struct { action: Word, status: Word },
    page: []const PageLine,
    /// `ann opens /orders`: a GET as a person's browser makes one, whose
    /// page stays open and runs its own code until that person opens
    /// another. `shows` and `hides` then look at the open page.
    opens: bool = false,
};

/// `shows "..."` or `hides "..."`; or, of an element, `shows #booking
/// "Cancelled"` (`check_has.zig`).
pub const PageLine = struct {
    kind: enum { shows, hides },
    /// What the quoted text says, its escapes read. Of an element, the
    /// text it holds, and empty when the line says none.
    text: []const u8,
    /// The quoted text, as written. Of an element, all that follows the
    /// line's first word.
    source: Word,
    has: ?Has = null,

    /// The element a line looks for.
    pub const Has = struct {
        /// A CSS selector, as written, with its `$names`.
        selector: Word,
        /// Exactly so many: `shows 3 #rooms li`.
        count: ?u32 = null,
        /// Where the count and the text are written: a failure points at
        /// the part that does not hold.
        count_source: ?Word = null,
        text_source: ?Word = null,
    };
};

/// `charge_payment $order ends ...`: the worker running for an id ends,
/// and how.
pub const WorkerEnd = struct {
    worker: Word,
    /// The name of the id's value, without its `$`.
    id: Word,
    ending: Ending,
    /// `given {...}`: the whole of the data the action passed when it
    /// asked for the worker. One JSON object, as written, with its
    /// `$names`; `{}` for a worker told nothing but the id. None when the
    /// test does not say: the test is read all the same, and fails with the
    /// line to add (`check_run.zig`, `given_missing`), which only the run
    /// knows.
    given: ?Word,
    /// The status of the action the end gives the app: the one named, or
    /// the worker's failure action.
    status: Word,
};

pub const Ending = union(enum) {
    named: struct {
        action: Word,
        /// One JSON object, as written, with its `$names`.
        data: ?Word,
    },
    /// The worker's failure action, as the test names it after `->`.
    threw: Word,
    timed_out: Word,
    no_answer: Word,
};

/// `expect SELECT ...` and the rows it must return.
pub const Expect = struct {
    sql: Word,
    rows: []const Row,
};

pub const Row = struct {
    /// The row, as written after its `->`.
    source: Word,
    values: []const Value,
};

/// A value as SQLite keeps it. No blob: a page or a count says more.
pub const Value = union(enum) {
    null,
    integer: i64,
    /// Never NaN or an infinity: SQLite keeps no NaN, and neither is
    /// written.
    real: f64,
    text: []const u8,

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .null => true,
            .integer => |integer| integer == b.integer,
            .real => |real| @as(u64, @bitCast(real)) == @as(u64, @bitCast(b.real)),
            .text => |text| std.mem.eql(u8, text, b.text),
        };
    }
};

/// `let code = SELECT ...`: the one value of one row, by a name.
pub const Let = struct {
    name: Word,
    sql: Word,
    /// What a failure calls it, where that is not its name: a list's
    /// `$code`, played a second time, is `$code_2` in the test.
    shown: ?[]const u8 = null,
};

/// `at 2026-12-26 10:00`, in UTC: minutes since 1970.
pub const At = struct { minutes: u32 };

/// `after 10m`.
pub const After = struct {
    count: u32,
    unit: Unit,

    pub const Unit = enum(u8) {
        s = 's',
        m = 'm',
        h = 'h',

        pub fn seconds(unit: Unit) u32 {
            return switch (unit) {
                .s => 1,
                .m => std.time.s_per_min,
                .h => std.time.s_per_hour,
            };
        }
    };

    pub fn seconds(after: After) u32 {
        // Both factors were bounded where the step was read.
        return after.count * after.unit.seconds();
    }
};

/// `end_overdue runs 20s late`: the cron's next run comes so long after it
/// is due. Its runs after that one count from its end, as a server counts
/// them, so the cron stays behind the others.
pub const RunsLate = struct {
    cron: Word,
    /// The time as written, `20s`: where a refusal of it points.
    time: Word,
    late: After,
};

/// The folder of the files of kept rows, in the folder of the tests.
pub const kept_folder = "kept/";

/// The most bytes of a kept file's name between its number and `.sql`,
/// as a migration's (`dte/migrations.zig`, `label_size_max`): a
/// kept file is named as the migration its rows are of is numbered.
pub const kept_label_size_max = 64;

/// A file of kept rows as a test names it: `kept/`, four digits that are
/// a migration's number, `_`, lower case letters, digits and `_`, `.sql`.
pub fn kept_valid(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, kept_folder)) return false;
    const name = text[kept_folder.len..];
    if (!std.mem.endsWith(u8, name, ".sql")) return false;
    const stem = name[0 .. name.len - ".sql".len];
    if (stem.len < "0001_a".len) return false;
    if (stem.len > "0001_".len + kept_label_size_max) return false;
    for (stem[0..4]) |byte| if (!std.ascii.isDigit(byte)) return false;
    if (std.mem.eql(u8, stem[0..4], "0000")) return false;
    if (stem[4] != '_') return false;
    for (stem[5..]) |byte| {
        if (byte == '_' or std.ascii.isDigit(byte) or std.ascii.isLower(byte)) continue;
        return false;
    }
    return true;
}

/// The migration a valid file of kept rows is of, from 1.
pub fn kept_number(text: []const u8) u16 {
    assert(kept_valid(text));
    return std.fmt.parseInt(u16, text[kept_folder.len..][0..4], 10) catch unreachable;
}

/// The most a cron runs late, as a line can be read: the longest interval
/// a cron has. How late one cron may run is said where the project is
/// known (`check_before.zig`).
pub const late_seconds_max = protocol.cron_interval_max_ms / std.time.ms_per_s;

/// When a test begins, unless its first step is `at`: the same minute for
/// every run, tomorrow's too.
pub const start_text = "2026-01-01 00:00";
pub const start_minutes = minutes_parse(start_text).?;

pub const minutes_min = minutes_of(at_year_min, 1, 1, 0, 0).?;
pub const minutes_max = minutes_of(at_year_max, 12, 31, 23, 59).?;

/// The words a step begins with, and those of an expectation: never a
/// person's name.
pub const words_reserved = [_][]const u8{
    "test",  "expect", "let",   "at",    "after",   "shows",
    "hides", "ends",   "given", "plays", "packs",   they,
    "opens", "clicks", "types", "sees",  "nothing", "from",
};

/// The person of a list: whoever plays it.
pub const they = "they";

// =====================================================================
// Names
// =====================================================================

/// A name in a test: a person's, a value's, an action's, a status's or a
/// worker's. Lowercase letters, digits and `_`, no digit first, as the
/// build holds an action's name to.
pub fn name_valid(text: []const u8) bool {
    if (text.len == 0 or text.len > name_size_max) return false;
    if (std.ascii.isDigit(text[0])) return false;
    return name_length(text) == text.len;
}

/// How many of the first bytes of `text` a name may hold.
fn name_length(text: []const u8) usize {
    for (text, 0..) |byte, index| {
        switch (byte) {
            'a'...'z', '0'...'9', '_' => {},
            else => return index,
        }
    }
    return text.len;
}

pub fn person_valid(text: []const u8) bool {
    if (!name_valid(text)) return false;
    for (words_reserved) |word| {
        if (std.mem.eql(u8, text, word)) return false;
    }
    return true;
}

/// The next `$name` of `text` from `start` on: from its `$` to the end
/// of the name, which is as long as a name's characters go. A `$` with
/// no name after it is text.
pub fn name_next(text: []const u8, start: usize) ?struct { start: usize, end: usize } {
    assert(start <= text.len);
    var pos = start;
    while (std.mem.indexOfScalarPos(u8, text, pos, '$')) |dollar| {
        const length = name_length(text[dollar + 1 ..]);
        const end = dollar + 1 + length;
        if (length > 0 and name_valid(text[dollar + 1 .. end])) {
            return .{ .start = dollar, .end = end };
        }
        pos = end;
    }
    return null;
}

/// A text of a JSON object: a key, or a value of any depth.
pub const DataText = struct {
    /// From its opening quote to past its closing one.
    start: usize,
    end: usize,
    /// Between them, its escapes as written.
    text: []const u8,
    is_key: bool,

    /// The name it stands for, when it is a value that is a `$name` and
    /// nothing else.
    pub fn name(found: *const DataText) ?[]const u8 {
        if (found.is_key or found.text.len < 2 or found.text[0] != '$') return null;
        return if (name_valid(found.text[1..])) found.text[1..] else null;
    }
};

/// The texts of a JSON object, in the order they are written.
pub const DataTexts = struct {
    /// Known to be an object (`json_check`): every text in it ends.
    data: []const u8,
    pos: usize = 0,

    pub fn next(texts: *DataTexts) ?DataText {
        const data = texts.data;
        const quote = std.mem.indexOfScalarPos(u8, data, texts.pos, '"') orelse return null;
        const bounds = parse_bytes.json_string_bounds(data, quote).?;
        assert(bounds.first == quote + 1);
        texts.pos = bounds.end + 1;
        const after = std.mem.indexOfNonePos(u8, data, texts.pos, " \t\r").?;
        return .{
            .start = quote,
            .end = texts.pos,
            .text = data[bounds.first..bounds.end],
            .is_key = data[after] == ':',
        };
    }
};

// =====================================================================
// The parser
// =====================================================================

/// The test `content` holds, or null when it holds none: what is wrong
/// with it is then in `refusals`, every step's. What is returned points
/// into `content`, and into `arena`.
pub fn parse(
    arena: std.mem.Allocator,
    content: []const u8,
    refusals: *Refusals,
) error{OutOfMemory}!?Test {
    return parse_file(arena, content, .written, refusals);
}

/// The list of steps `content` holds, as `parse` reads a test. Its name
/// is what the list does.
pub fn parse_list(
    arena: std.mem.Allocator,
    content: []const u8,
    refusals: *Refusals,
) error{OutOfMemory}!?Test {
    const list = try parse_file(arena, content, .list, refusals) orelse return null;
    for (list.steps) |*step| assert(step.action != .plays);
    return list;
}

/// The steps of `repl` (`repl.zig`), as `parse` reads a test's, but
/// that the `->` of a step may be left out (`Step.answer`), and that it
/// may hold no step at all. `named`: the text begins with a test's own
/// first line, `test: ...`, as a test's file does; otherwise it has none,
/// and its name is empty. Every other rule is a test's, by the same code.
pub fn parse_repl(
    arena: std.mem.Allocator,
    content: []const u8,
    named: bool,
    refusals: *Refusals,
) error{OutOfMemory}!?Test {
    const kind: FileKind = if (named) .repl else .repl_unnamed;
    const read = try parse_file(arena, content, kind, refusals) orelse return null;
    if (!named) assert(read.name.text.len == 0);
    return read;
}

const FileKind = enum {
    written,
    list,
    /// `repl` that began from a test's file, and one that did not.
    repl,
    repl_unnamed,

    fn of_repl(kind: FileKind) bool {
        return switch (kind) {
            .written, .list => false,
            .repl, .repl_unnamed => true,
        };
    }
};

fn parse_file(
    arena: std.mem.Allocator,
    content: []const u8,
    kind: FileKind,
    refusals: *Refusals,
) error{OutOfMemory}!?Test {
    assert(refusals.total == 0);
    if (content.len > file_size_max) {
        // The place is the first byte: the file is not read further.
        refusals.add(.limit, .{ .text = "", .at = 0 }, "a file over the limit", try std.fmt
            .allocPrint(arena, "a test's file is at most {d} bytes", .{file_size_max}));
        return null;
    }
    if (character_refused(content)) |at| {
        refusals.add(.character, .{ .text = content[at..][0..1], .at = @intCast(at) }, "this " ++
            "byte", "save the file as UTF-8; in quotes, JSON writes a control character as " ++
            "\\u0007");
        return null;
    }
    var parser: Parser = .{ .arena = arena, .refusals = refusals, .kind = kind };
    // Its lines are steps from the first on.
    if (kind == .repl_unnamed) parser.name = .{ .text = "", .at = 0 };
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const at: u32 = @intCast(@intFromPtr(line.ptr) - @intFromPtr(content.ptr));
        try parser.line_read(.{ .text = std.mem.trimRight(u8, line, " \t\r"), .at = at });
    }
    try parser.step_close();
    if (parser.from) |from| {
        // The rows hold times, and no start is taken for them.
        const begins = parser.steps.items.len > 0 and parser.steps.items[0].action == .at;
        if (!begins and parser.stepped and refusals.total == 0) {
            refusals.add(.from_at, from, "no `at` under it", help_from_at);
        }
    }
    if (parser.name == null and refusals.total == 0) {
        const empty: Word = .{ .text = "", .at = 0 };
        switch (kind) {
            .written, .repl => {
                refusals.add(.name_missing, empty, "an empty file", help_name);
            },
            .list => refusals.add(.list_name_missing, empty, "an empty file", help_list_name),
            .repl_unnamed => unreachable,
        }
    }
    // `repl` with no step yet is one: nothing is played.
    if (parser.steps.items.len == 0 and refusals.total == 0 and !kind.of_repl()) {
        refusals.add(switch (kind) {
            .written => .steps_missing,
            .list => .list_steps_missing,
            .repl, .repl_unnamed => unreachable,
        }, parser.name.?, "no step follows", help_steps);
    }
    if (refusals.total > 0) return null;
    assert(parser.steps.items.len <= steps_max);
    if (!kind.of_repl()) for (parser.steps.items) |*step| assert(step.answer == .said);
    return .{ .name = parser.name.?, .from = parser.from, .steps = parser.steps.items };
}

const help_from = "name a file of tests/kept/ by the migration its rows are of: `from " ++
    "kept/0001_january.sql`. `kissly check --keep=tests/kept/0001_january.sql " ++
    "tests/<a test>.test` writes one";
const help_from_place = "a test begins from kept rows or from none: write `from " ++
    "kept/0001_january.sql` once, on the line under `test: ...`";
const help_from_at = "say when the test begins on the line under it, in UTC: `at 2026-02-28 " ++
    "12:00`. The rows hold times of their own, and no time is taken for them";

/// The first byte no test's file holds: one that is not UTF-8, or a
/// control character other than a tab and a line's end.
pub fn character_refused(content: []const u8) ?usize {
    var pos: usize = 0;
    while (pos < content.len) {
        const byte = content[pos];
        if (byte < ' ' and byte != '\n' and byte != '\t' and byte != '\r') return pos;
        const size = std.unicode.utf8ByteSequenceLength(byte) catch return pos;
        if (pos + size > content.len) return pos;
        if (!std.unicode.utf8ValidateSlice(content[pos..][0..size])) return pos;
        pos += size;
    }
    assert(pos == content.len);
    return null;
}

const help_name = "the first line is the test's name: `test: the stock is back after a cancel`";
const help_list_name =
    "the first line says what the steps do: `steps: ask for a code by email, and give it back`";
const help_steps =
    "a step begins its line, and is one of: `ann GET /orders`, `ann POST /orders {...}`, " ++
    "`<worker> $id ends <action> {...}`, `expect SELECT ...`, `let name = SELECT ...`, " ++
    "`at 2026-12-26 10:00`, `after 10m`, `<cron> runs 20s late`, `" ++ packs_example ++
    "`, `ann plays <list> {...}`";
const packs_example = "ann packs $photo jpg 48213 private";
/// Both words and what each means, and which one to take.
const help_packs_access = "end the line with `private`, for a file that only an action of yours " ++
    "shows (`page.pack`), or `public`, for one that anybody who has its name may see: `" ++
    packs_example ++ "`. Write the one that the page's `pack` says. Most files are private; a " ++
    "product's photo is public";

/// What to write in place of a line that is no step: what is missing,
/// when it is seen, and else what the steps are.
fn step_help(parser: *Parser, line: Word) error{OutOfMemory}![]const u8 {
    var words: Words = .{ .line = line };
    const first = words.next().?;
    const second: []const u8 = if (words.next()) |word| word.text else "";
    if (std.mem.startsWith(u8, first.text, "//") or first.text[0] == '#') {
        return "a test has no comments: its name, `test: ...`, says what it is about";
    }
    if (method_parse(first.text) != null) {
        return "who asks? Any name before the method: `ann GET /orders`; in a list of steps, " ++
            "`they GET /orders`";
    }
    if (first.text.len <= 8 and second.len > 0 and second.len <= 8) {
        var upper: [8]u8 = undefined;
        if (method_parse(std.ascii.upperString(&upper, second)) != null) {
            return "a method is in capitals: `ann POST /orders {...}`";
        }
    }
    if (std.mem.eql(u8, second, "ends")) {
        const which = "which run of the worker? The id it was asked with. ";
        return std.mem.concat(parser.arena, u8, &.{ which, try parser.ending_help(first, "id") });
    }
    for ([_][]const u8{ "open", "click", "type", "see", "press", "fill" }) |word| {
        if (!std.mem.eql(u8, second, word)) continue;
        return "on a page a person `opens /orders`, `clicks \"Add\"`, `types \"lamp\" in " ++
            "\"Search\"` and `sees`";
    }
    if (std.mem.eql(u8, first.text, "wait") or std.mem.eql(u8, first.text, "sleep")) {
        return "time goes on with `after 5m`, or to a time of day with `at 2026-12-26 10:00`";
    }
    return help_steps;
}

const Parser = struct {
    arena: std.mem.Allocator,
    refusals: *Refusals,
    kind: FileKind,
    name: ?Word = null,
    steps: std.ArrayListUnmanaged(Step) = .empty,
    /// The kept rows the test begins from, `kept/0001_january.sql`.
    from: ?Word = null,
    /// A line that is a step, or is read as one, was met.
    stepped: bool = false,
    /// The step whose expectations are being read.
    open: Open = .none,
    /// The step being closed has no `->`: `repl`'s (`Step.answer`).
    unsaid: bool = false,

    const Open = union(enum) {
        /// No step was read yet.
        none,
        /// The step was refused: what is under it is passed over, so
        /// that one mistake is one error.
        refused,
        step: struct {
            line: Word,
            begun: Begun,
            /// A worker's end: the data after its `given`.
            given: ?Word = null,
            /// The `->` lines, each without its `->`.
            expected: std.ArrayListUnmanaged(Word) = .empty,
            page: std.ArrayListUnmanaged(PageLine) = .empty,
        },
    };

    /// A step's own line, before what is expected of it is known.
    const Begun = union(enum) {
        request: struct {
            who: Word,
            method: http.Method,
            path: Word,
            body: ?Word,
            opens: bool = false,
        },
        page: struct { who: Word, act: PageStep.Act, in: ?Word },
        worker_end: struct { worker: Word, id: Word, how: How },
        expect: Word,
        let: Let,
        at: At,
        after: After,
        packs: Packs,
        runs_late: RunsLate,
        plays: Plays,
    };

    const How = union(enum) {
        named: struct { action: Word, data: ?Word },
        threw,
        timed_out,
        no_answer,
    };

    const Error = error{ OutOfMemory, Refused };

    /// Refuse the line being read, at `word`.
    fn refuse(
        parser: *Parser,
        kind: check_refusal.Kind,
        word: Word,
        label: []const u8,
        help: []const u8,
    ) error{Refused} {
        parser.refusals.add(kind, word, label, help);
        return error.Refused;
    }

    fn line_read(parser: *Parser, line: Word) error{OutOfMemory}!void {
        if (line.text.len == 0) return;
        const indented = line.text[0] == ' ' or line.text[0] == '\t';
        if (parser.name == null) {
            parser.name_read(line);
            return;
        }
        if (indented) {
            if (parser.open == .refused) return;
            parser.expectation_read(line) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // The rest of the step is not read: an `->` refused here
                // is not also said to be missing.
                error.Refused => if (parser.open == .step) {
                    parser.open = .refused;
                },
            };
            return;
        }
        try parser.step_close();
        assert(parser.open == .none);
        if (from_line(line)) {
            // No step: what is indented under it is of no step.
            parser.from_read(line) catch |err| switch (err) {
                error.Refused => {},
            };
            return;
        }
        parser.stepped = true;
        const begun = parser.step_read(line) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                parser.open = .refused;
                return;
            },
        };
        parser.open = .{ .step = .{ .line = line, .begun = begun } };
    }

    /// The first line that is not empty. Refused, the steps are read all
    /// the same, for their own mistakes.
    fn name_read(parser: *Parser, line: Word) void {
        const prefix = switch (parser.kind) {
            .written, .repl => "test:",
            .list => "steps:",
            // It has a name from the start: no line is read as one.
            .repl_unnamed => unreachable,
        };
        const missing: check_refusal.Kind, const help = switch (parser.kind) {
            .repl_unnamed => unreachable,
            .written, .repl => .{ .name_missing, if (std.mem.startsWith(u8, line.text, "steps:"))
                "a list of steps is a file whose name ends in .steps: tests/sign_in.steps"
            else
                help_name },
            .list => .{ .list_name_missing, if (std.mem.startsWith(u8, line.text, "test:"))
                "a test is a file whose name ends in .test; a list of steps begins `steps: ...`"
            else
                help_list_name },
        };
        const text = std.mem.trimLeft(u8, if (std.mem.startsWith(u8, line.text, prefix))
            line.text[prefix.len..]
        else
            "", " \t");
        parser.name = .{ .text = text, .at = line.at + @as(u32, @intCast(line.text.len -
            text.len)) };
        if (!std.mem.startsWith(u8, line.text, prefix)) {
            parser.refusals.add(missing, line, "not a name", help);
            // It may be a step: what is under it is not blamed for it.
            parser.open = .refused;
        } else if (text.len == 0) {
            parser.refusals.add(missing, line, "no name", help);
        } else if (text.len > test_name_size_max) {
            parser.refusals.add(.limit, parser.name.?, "too long", std.fmt.comptimePrint(
                "a name is at most {d} bytes: one sentence, on one line",
                .{test_name_size_max},
            ));
        }
    }

    // --- Where a test begins ---

    fn from_line(line: Word) bool {
        var words: Words = .{ .line = line };
        return std.mem.eql(u8, words.next().?.text, "from");
    }

    /// `from kept/0001_january.sql`: the line under the name, once.
    fn from_read(parser: *Parser, line: Word) error{Refused}!void {
        var words: Words = .{ .line = line };
        const from = words.next().?;
        if (parser.kind == .list) {
            return parser.refuse(.from_place, from, "in a list of steps", "a list is played " ++
                "in a test that has begun: the test says what it begins from, under its " ++
                "`test: ...`");
        }
        if (parser.from != null) {
            return parser.refuse(.from_place, line, "a second `from`", help_from_place);
        }
        if (parser.stepped) {
            return parser.refuse(.from_place, line, "after a step", help_from_place);
        }
        const file = words.next() orelse {
            return parser.refuse(.from_form, line, "no file", help_from);
        };
        if (words.rest()) |more| {
            return parser.refuse(.from_form, more, "after the file", help_from);
        }
        if (!kept_valid(file.text)) {
            return parser.refuse(.from_form, file, "not a file of kept rows", help_from);
        }
        parser.from = file;
    }

    // --- A step's line ---

    fn step_read(parser: *Parser, line: Word) Error!Begun {
        assert(line.text.len > 0);
        if (parser.steps.items.len == steps_max) {
            return parser.refuse(.limit, line, "one step too many", if (parser.kind.of_repl())
                std.fmt.comptimePrint("`repl` plays at most {d} steps, as a test has, so " ++
                    "that they can be kept as one: send fewer", .{steps_max})
            else
                std.fmt.comptimePrint(
                    "a test is at most {d} steps: say it in two tests",
                    .{steps_max},
                ));
        }
        var words: Words = .{ .line = line };
        const first = words.next().?;
        if (std.mem.startsWith(u8, first.text, "test:") and parser.kind == .repl_unnamed) {
            return parser.refuse(.name_repeated, line, "a test's name", "what is sent to " ++
                "`repl` is steps, from the first line on. To play a test's file and then " ++
                "these steps: `kissly repl tests/<name>.test`");
        }
        if (std.mem.startsWith(u8, first.text, "test:")) {
            return parser.refuse(.name_repeated, line, "a second name", "put this test in a " ++
                "file of its own in tests/");
        }
        for ([_][]const u8{ "->", "shows", "hides", "given" }) |word| {
            if (!std.mem.eql(u8, first.text, word)) continue;
            return parser.refuse(.expectation_place, first, "not indented", "what is expected " ++
                "of a step is indented under it, with spaces");
        }
        if (std.mem.eql(u8, first.text, "expect")) {
            return .{ .expect = try parser.sql_read(line, words.rest()) };
        }
        if (std.mem.eql(u8, first.text, "let")) return parser.let_read(line, &words);
        if (std.mem.eql(u8, first.text, "at")) return parser.at_read(line, words.rest());
        if (std.mem.eql(u8, first.text, "after")) return parser.after_read(line, words.rest());

        const second = words.next() orelse {
            return parser.refuse(.step_unknown, line, "not a step", try step_help(parser, line));
        };
        if (std.mem.startsWith(u8, second.text, "$")) {
            return parser.worker_end_read(first, second, &words);
        }
        if (std.mem.eql(u8, second.text, "plays")) {
            return .{ .plays = try parser.plays_read(first, second, &words) };
        }
        if (std.mem.eql(u8, second.text, "packs")) {
            return .{ .packs = try parser.packs_read(line, first, second, &words) };
        }
        if (std.mem.eql(u8, second.text, "runs")) {
            return parser.runs_late_read(first, second, &words);
        }
        if (std.mem.eql(u8, second.text, "opens")) return parser.opens_read(first, second, &words);
        inline for (.{ "clicks", "types", "sees" }) |word| {
            if (std.mem.eql(u8, second.text, word)) {
                return parser.page_step_read(first, second, &words);
            }
        }
        return parser.request_read(first, second, &words);
    }

    // --- A person's page ---

    /// `ann opens /orders/$order`.
    fn opens_read(parser: *Parser, who: Word, opens: Word, words: *Words) Error!Begun {
        try parser.person_check(who);
        const path = words.next() orelse {
            return parser.refuse(.path_form, opens, "no path", help_path);
        };
        if (path_refused(path.text)) |index| {
            const word = if (index == path.text.len) path else path.part(index, index + 1);
            return parser.refuse(.path_form, word, "not a path's", help_path);
        }
        if (words.rest()) |more| {
            return parser.refuse(.page_step_form, more, "after the address", "`opens` is a " ++
                "person going to an address, as a link does: nothing is sent with it. A " ++
                "request with data is `ann POST /orders {...}`");
        }
        return .{ .request = .{
            .who = who,
            .method = .get,
            .path = path,
            .body = null,
            .opens = true,
        } };
    }

    /// `ann clicks "Add"`, `ann types "lamp" in "Search"`, `ann sees`,
    /// each but the last with `in #id` after it or not.
    fn page_step_read(parser: *Parser, who: Word, word: Word, words: *Words) Error!Begun {
        try parser.person_check(who);
        if (parser.kind == .list) {
            return parser.refuse(.page_step_form, word, "in a list of steps", "a list holds " ++
                "requests, and a page it `opens`; what a person presses and types on a page " ++
                "is written in the test");
        }
        var rest = words.rest();
        const act: PageStep.Act = if (std.mem.eql(u8, word.text, "sees")) sees: {
            if (rest) |more| {
                return parser.refuse(.page_step_form, more, "after `sees`", help_sees);
            }
            break :sees .sees;
        } else if (std.mem.eql(u8, word.text, "clicks"))
            .{ .clicks = try parser.quoted_take(word, &rest, help_clicks) }
        else types: {
            assert(std.mem.eql(u8, word.text, "types"));
            const text = try parser.quoted_take(word, &rest, help_types);
            const after = rest orelse {
                return parser.refuse(.page_step_form, text.source, "in no field", help_types);
            };
            const in = "in";
            const follows = after.text.len > in.len and std.mem.startsWith(u8, after.text, in) and
                (after.text[in.len] == ' ' or after.text[in.len] == '\t');
            if (!follows) {
                return parser.refuse(.page_step_form, after, "not `in \"...\"`", help_types);
            }
            const in_word = after.part(0, in.len);
            const start = std.mem.indexOfNonePos(u8, after.text, in.len, " \t").?;
            rest = after.part(start, after.text.len);
            const control = try parser.quoted_take(in_word, &rest, help_types);
            break :types .{ .types = .{ .text = text, .control = control } };
        };
        return .{ .page = .{
            .who = who,
            .act = act,
            .in = if (rest) |narrowed| try parser.page_in_read(narrowed) else null,
        } };
    }

    /// The quoted text that begins `rest`, which is left what follows it.
    fn quoted_take(
        parser: *Parser,
        after: Word,
        rest: *?Word,
        help: []const u8,
    ) Error!PageStep.Text {
        const all = rest.* orelse {
            return parser.refuse(.page_step_form, after, "no text", help);
        };
        assert(all.text.len > 0);
        const bounds = parse_bytes.json_string_bounds(all.text, 0) orelse {
            return parser.refuse(.page_step_form, all, "not a quoted text", help);
        };
        if (bounds.first != 1) {
            return parser.refuse(.page_step_form, all, "not a quoted text", help);
        }
        const source = all.part(0, bounds.end + 1);
        const text = try string_parse(parser.arena, source.text) orelse {
            return parser.refuse(.page_step_form, source, "not a quoted text", help);
        };
        // A field may be emptied: `types "" in "Title"`. A name is words.
        const names = !std.mem.eql(u8, after.text, "types");
        if (names and std.mem.trim(u8, text, " \t\r\n").len == 0) {
            return parser.refuse(.page_step_form, source, "names nothing", help);
        }
        if (source.text.len > page_text_size_max) {
            return parser.refuse(.limit, source, "too long", std.fmt.comptimePrint(
                "a text pressed or typed is at most {d} bytes as written",
                .{page_text_size_max},
            ));
        }
        const next = std.mem.indexOfNonePos(u8, all.text, bounds.end + 1, " \t");
        if (next) |start| {
            if (start == bounds.end + 1) {
                const word = all.part(start, all.text.len);
                return parser.refuse(.page_step_form, word, "against the quote", help);
            }
            rest.* = all.part(start, all.text.len);
        } else rest.* = null;
        return .{ .text = text, .source = source };
    }

    /// `in #order-$order`, what is left of a step's line: the id.
    fn page_in_read(parser: *Parser, narrowed: Word) Error!Word {
        var words: Words = .{ .line = narrowed };
        const in = words.next().?;
        const id = words.next();
        const whole = std.mem.eql(u8, in.text, "in") and id != null and words.rest() == null and
            id.?.text.len > 1 and id.?.text[0] == '#';
        if (!whole) {
            return parser.refuse(.page_step_form, narrowed, "not `in #id`", "when two match, " ++
                "say which by the id of an element it is in, and nothing else: `ann clicks " ++
                "\"Details\" in #order-$order`");
        }
        return id.?.part(1, id.?.text.len);
    }

    /// The SQL of an `expect` or a `let`.
    fn sql_read(parser: *Parser, line: Word, sql_maybe: ?Word) Error!Word {
        const help = "write a query of your database: `SELECT inventory FROM products WHERE " ++
            "id = $lamp`; a value alone is `SELECT 1999`";
        const sql = sql_maybe orelse return parser.refuse(.sql_form, line, "no SELECT", help);
        const select = "SELECT";
        const starts = std.ascii.startsWithIgnoreCase(sql.text, select);
        // Its next character ends the word: `SELECTED` is another.
        if (!starts or sql.text.len == select.len or
            std.ascii.isAlphanumeric(sql.text[select.len]) or sql.text[select.len] == '_')
        {
            return parser.refuse(.sql_form, sql, "not a SELECT", help);
        }
        if (sql.text.len > protocol.sql_max) {
            return parser.refuse(.limit, sql, "too long", std.fmt.comptimePrint(
                "SQL is at most {d} bytes, as a handler's is",
                .{protocol.sql_max},
            ));
        }
        return sql;
    }

    fn let_read(parser: *Parser, line: Word, words: *Words) Error!Begun {
        const help = "write `let code = SELECT code FROM login_codes`, and `$code` where it " ++
            "is used";
        const name = words.next() orelse return parser.refuse(.let_form, line, "no name", help);
        if (!name_valid(name.text)) {
            return parser.refuse(.name_form, name, "not a name", if (name.text[0] == '$')
                "here the name has no `$`: `let code = SELECT ...`, and `$code` where it is used"
            else
                help_name_form);
        }
        const equals = words.next();
        if (equals == null or !std.mem.eql(u8, equals.?.text, "=")) {
            return parser.refuse(.let_form, equals orelse line, "no `=` after the name", help);
        }
        return .{ .let = .{ .name = name, .sql = try parser.sql_read(line, words.rest()) } };
    }

    fn at_read(parser: *Parser, line: Word, time_maybe: ?Word) Error!Begun {
        const help = "write a date and a time of day, in UTC: `at 2026-12-26 10:00`; seconds " ++
            "are `after 5s`";
        const time = time_maybe orelse return parser.refuse(.time_form, line, "no time", help);
        const minutes = minutes_parse(time.text) orelse {
            return parser.refuse(.time_form, time, "not a time", help);
        };
        assert(minutes >= minutes_min);
        assert(minutes <= minutes_max);
        return .{ .at = .{ .minutes = minutes } };
    }

    fn after_read(parser: *Parser, line: Word, time_maybe: ?Word) Error!Begun {
        const help = "write one number and its unit: `after 30s`, `after 10m` or `after 24h`";
        const time = time_maybe orelse return parser.refuse(.time_form, line, "no time", help);
        const after = after_parse(time.text) orelse {
            return parser.refuse(.time_form, time, "not a length of time", help);
        };
        const seconds = std.math.mul(u32, after.count, after.unit.seconds()) catch
            std.math.maxInt(u32);
        if (seconds > after_seconds_max) {
            return parser.refuse(.limit, time, "more than a year", "one `after` is at most " ++
                "366 days, 8784h");
        }
        return .{ .after = after };
    }

    /// `end_overdue runs 20s late`.
    fn runs_late_read(parser: *Parser, cron: Word, runs: Word, words: *Words) Error!Begun {
        const help = "write how long after it is due the cron's next run comes: " ++
            "`end_overdue runs 20s late`, a number and `s`, `m` or `h`";
        if (!name_valid(cron.text)) {
            return parser.refuse(.name_form, cron, "not a cron's name", help_name_form);
        }
        const time = words.next() orelse {
            return parser.refuse(.time_form, runs, "how late?", help);
        };
        if (std.mem.eql(u8, time.text, "late")) {
            return parser.refuse(.time_form, time, "no time before it", help);
        }
        const late = after_parse(time.text) orelse {
            return parser.refuse(.time_form, time, "not a length of time", help);
        };
        const word = words.next();
        if (word == null or !std.mem.eql(u8, word.?.text, "late")) {
            return parser.refuse(.time_form, word orelse time, "no `late`", help);
        }
        if (words.rest()) |more| {
            return parser.refuse(.time_form, more, "after the `late`", help);
        }
        const seconds = std.math.mul(u32, late.count, late.unit.seconds()) catch
            std.math.maxInt(u32);
        if (seconds > late_seconds_max) {
            return parser.refuse(.limit, time, "more than a day", "a cron runs at most 24h " ++
                "late, the longest `// every` there is");
        }
        return .{ .runs_late = .{ .cron = cron, .time = time, .late = late } };
    }

    fn worker_end_read(parser: *Parser, worker: Word, id: Word, words: *Words) Error!Begun {
        if (!name_valid(worker.text)) {
            return parser.refuse(.name_form, worker, "not a worker's name", help_name_form);
        }
        if (!name_valid(id.text[1..])) {
            return parser.refuse(.name_form, id, "not a `$name`", help_name_form);
        }
        const ends = words.next();
        if (ends == null or !std.mem.eql(u8, ends.?.text, "ends")) {
            return parser.refuse(.ending_form, ends orelse id, "no `ends`", try parser.ending_help(
                worker,
                id.text[1..],
            ));
        }
        const ending = words.rest() orelse {
            return parser.refuse(.ending_form, ends.?, "ends how?", try parser.ending_help(
                worker,
                id.text[1..],
            ));
        };
        var how: Words = .{ .line = ending };
        const action = how.next().?;
        const data = how.rest();
        const end = .{ .worker = worker, .id = id.part(1, id.text.len) };
        // Before an action's name: no action can be named by these words
        // here, so that how a worker ended is never read as an action.
        if (std.mem.eql(u8, ending.text, "threw")) {
            return .{ .worker_end = .{ .worker = end.worker, .id = end.id, .how = .threw } };
        }
        if (how.is_two("timed", "out")) {
            return .{ .worker_end = .{ .worker = end.worker, .id = end.id, .how = .timed_out } };
        }
        if (how.is_two("no", "answer")) {
            return .{ .worker_end = .{ .worker = end.worker, .id = end.id, .how = .no_answer } };
        }
        if (!name_valid(action.text)) {
            const help = try parser.ending_help(worker, id.text[1..]);
            return parser.refuse(.ending_form, action, "not an action's name", help);
        }
        return .{ .worker_end = .{ .worker = end.worker, .id = end.id, .how = .{ .named = .{
            .action = action,
            .data = if (data) |word| try parser.object_read(word, "the worker's data") else null,
        } } } };
    }

    /// In a test, anyone but `they`; in a list, `they` alone.
    fn person_check(parser: *Parser, who: Word) error{Refused}!void {
        const is_they = std.mem.eql(u8, who.text, they);
        switch (parser.kind) {
            .written, .repl, .repl_unnamed => if (is_they) {
                return parser.refuse(.they_unknown, who, "who?", "write the person's name, " ++
                    "`ann GET /orders`; `they` is for a list of steps, tests/<name>.steps");
            },
            .list => {
                if (is_they) return;
                if (person_valid(who.text)) {
                    return parser.refuse(.list_person, who, "not `they`", "write `they`, who " ++
                        "is whoever plays the list; what somebody else does is written in the " ++
                        "test, or in a list that they play");
                }
            },
        }
        if (!person_valid(who.text)) {
            return parser.refuse(.name_form, who, "not a person's name", help_name_form ++
                "; `expect`, `let`, `at`, `after`, `shows`, `hides`, `ends`, `given`, " ++
                "`plays`, `packs` and `test` are the format's own");
        }
    }

    /// `ann packs $photo jpg 48213 private`.
    fn packs_read(
        parser: *Parser,
        line: Word,
        who: Word,
        packs: Word,
        words: *Words,
    ) Error!Packs {
        try parser.person_check(who);
        const help = "write its name here, what kind of file it is, its bytes, and who may see " ++
            "it: `" ++ packs_example ++ "`";
        const name = words.next() orelse {
            return parser.refuse(.packs_form, packs, "packs what?", help);
        };
        if (name.text[0] != '$' or !name_valid(name.text[1..])) {
            return parser.refuse(.packs_form, name, "not a `$name`", help);
        }
        const extension_word = words.next() orelse {
            return parser.refuse(.packs_form, line, "no kind of file, and no size", help);
        };
        const extension = std.meta.stringToEnum(
            pack_name.Extension,
            extension_word.text,
        ) orelse return parser.refuse(.packs_form, extension_word, "not a kind that is " ++
            "taken", "the kinds of file that are taken: " ++ extensions_list);
        const size_word = words.next() orelse {
            return parser.refuse(.packs_form, line, "no size", help);
        };
        const size = try parser.packs_size_read(size_word, help);
        const access_word = words.next() orelse {
            return parser.refuse(.packs_access, line, "private or public?", help_packs_access);
        };
        const access: pack_name.Kind = if (std.mem.eql(u8, access_word.text, "private"))
            .private
        else if (std.mem.eql(u8, access_word.text, "public"))
            .public
        else
            return parser.refuse(.packs_access, access_word, "neither `private` nor " ++
                "`public`", help_packs_access);
        if (words.rest()) |more| {
            return parser.refuse(.packs_form, more, "more than the step takes", help);
        }
        return .{
            .who = who,
            .name = name.part(1, name.text.len),
            .extension = extension,
            .size = size,
            .access = access,
        };
    }

    /// The file's bytes, as a page is held to them: none is a size too.
    fn packs_size_read(parser: *Parser, word: Word, help: []const u8) Error!u32 {
        for (word.text) |byte| {
            if (!std.ascii.isDigit(byte)) {
                return parser.refuse(.packs_form, word, "not a size in bytes", help);
            }
        }
        const size = std.fmt.parseInt(u64, word.text, 10) catch std.math.maxInt(u64);
        if (size > pack_store.size_max) {
            return parser.refuse(.limit, word, "too large", std.fmt.comptimePrint(
                "a file has at most {d} bytes: a page is refused a larger one before it is sent",
                .{pack_store.size_max},
            ));
        }
        return @intCast(size);
    }

    /// `ann plays sign_in {"email": "ann@example.com"}`.
    fn plays_read(parser: *Parser, who: Word, plays: Word, words: *Words) Error!Plays {
        if (parser.kind == .list) {
            return parser.refuse(.list_plays, plays, "a list in a list", "write the other " ++
                "list's steps here, or play both in the test, one line after the other");
        }
        try parser.person_check(who);
        const help = "write the list and the values it uses: `ann plays sign_in {\"email\": " ++
            "\"ann@example.com\"}`, which plays the steps in tests/sign_in.steps";
        const list = words.next() orelse {
            return parser.refuse(.plays_form, plays, "plays what?", help);
        };
        if (!name_valid(list.text)) {
            return parser.refuse(.plays_form, list, "not a list's name", help);
        }
        const data = words.rest() orelse {
            return .{ .who = who, .list = list, .data = null, .values = &.{} };
        };
        if (data.text.len > play_values_size_max) {
            return parser.refuse(.limit, data, "too long", std.fmt.comptimePrint(
                "a list is given at most {d} bytes of values: what is longer goes in the test",
                .{play_values_size_max},
            ));
        }
        if (data.text[0] != '{' or !json_check.valid(data.text)) {
            const wrong = try check_data.wrong(parser.arena, data);
            return parser.refuse(.plays_form, wrong.word, wrong.label, help);
        }
        const values = try parser.plays_values_read(data);
        return .{ .who = who, .list = list, .data = data, .values = values };
    }

    /// The fields of `data`, a valid JSON object of texts and numbers.
    fn plays_values_read(parser: *Parser, data: Word) Error![]const Plays.Field {
        const text = data.text;
        assert(text[0] == '{');
        const space = " \t\r";
        const help = "a list is given texts, numbers and `$names`: `{\"email\": " ++
            "\"ann@example.com\", \"quantity\": 2, \"order\": \"$order\"}`";
        var fields: std.ArrayListUnmanaged(Plays.Field) = .empty;
        var pos: usize = std.mem.indexOfNonePos(u8, text, 1, space).?;
        // Bounded: each turn passes a field, and the object ends.
        while (text[pos] != '}') {
            const key = parse_bytes.json_string_bounds(text, pos).?;
            const name = data.part(key.first, key.end);
            const colon = std.mem.indexOfNonePos(u8, text, key.end + 1, space).?;
            assert(text[colon] == ':');
            const start = std.mem.indexOfNonePos(u8, text, colon + 1, space).?;
            const stop = switch (text[start]) {
                '"' => parse_bytes.json_string_bounds(text, start).?.end + 1,
                '{', '[' => start + 1,
                else => std.mem.indexOfAnyPos(u8, text, start, space ++ ",}").?,
            };
            const source = data.part(start, stop);
            for (fields.items) |*other| if (other.name.eql(name)) {
                return parser.refuse(.plays_form, name, "given twice", "give each value once");
            };
            try fields.append(parser.arena, .{
                .name = name,
                .source = source,
                .value = switch (text[start]) {
                    '"' => value: {
                        const raw = source.text[1 .. source.text.len - 1];
                        if (raw.len > 1 and raw[0] == '$' and name_valid(raw[1..])) {
                            break :value .{ .name = raw[1..] };
                        }
                        const read = try string_parse(parser.arena, source.text) orelse {
                            return parser.refuse(.plays_form, source, "holds half a " ++
                                "character", "an escape from \\ud800 to \\udfff is half of " ++
                                "one: write the character itself");
                        };
                        break :value .{ .text = read };
                    },
                    '-', '0'...'9' => value: {
                        if (number_parse(source.text) == null) {
                            return parser.refuse(.plays_form, source, "over what a number " ++
                                "holds", "a whole number has 64 bits; a longer one is a text");
                        }
                        break :value .{ .number = source.text };
                    },
                    else => {
                        return parser.refuse(.plays_form, source, "not a text or a number", help);
                    },
                },
            });
            pos = std.mem.indexOfNonePos(u8, text, stop, space).?;
            if (text[pos] == ',') pos = std.mem.indexOfNonePos(u8, text, pos + 1, space).?;
        }
        return fields.items;
    }

    fn request_read(parser: *Parser, who: Word, method_word: Word, words: *Words) Error!Begun {
        const method = method_parse(method_word.text) orelse {
            const upper = std.ascii.isUpper(method_word.text[0]);
            if (!upper) {
                const line = words.line;
                const help = try step_help(parser, line);
                return parser.refuse(.step_unknown, line, "not a step", help);
            }
            return parser.refuse(.method_unknown, method_word, "not a method", "a request is " ++
                "GET, POST, PUT or DELETE");
        };
        try parser.person_check(who);
        const path = words.next() orelse {
            return parser.refuse(.path_form, method_word, "no path", help_path);
        };
        if (path_refused(path.text)) |index| {
            // The character it is refused for, or the path's first.
            const word = if (index == path.text.len) path else path.part(index, index + 1);
            return parser.refuse(.path_form, word, "not a path's", help_path);
        }
        const body = words.rest();
        if (body != null and method == .get) {
            return parser.refuse(.body_form, body.?, "a GET's body", "a GET sends no body: put " ++
                "what it asks for in its path, or use POST");
        }
        return .{ .request = .{
            .who = who,
            .method = method,
            .path = path,
            .body = if (body) |word| try parser.object_read(word, "the request's body") else null,
        } };
    }

    /// One JSON object, to the end of its line.
    fn object_read(parser: *Parser, word: Word, what: []const u8) Error!Word {
        assert(word.text.len > 0);
        if (word.text[0] == '{' and json_check.valid(word.text)) return word;
        const wrong = try check_data.wrong(parser.arena, word);
        return parser.refuse(.body_form, wrong.word, wrong.label, try std.fmt.allocPrint(
            parser.arena,
            "{s} is one JSON object on the step's own line, its names in double quotes: " ++
                "{{\"id\": \"$order\", \"quantity\": 2}}. A `\"$name\"` that a `let` " ++
                "read as a number arrives as a number",
            .{what},
        ));
    }

    // --- What is expected of it ---

    fn expectation_read(parser: *Parser, line: Word) Error!void {
        var words: Words = .{ .line = line };
        const first = words.next().?;
        const rest = words.rest();
        const is_answer = std.mem.eql(u8, first.text, "->");
        const is_page = std.mem.eql(u8, first.text, "shows") or
            std.mem.eql(u8, first.text, "hides");
        const is_given = std.mem.eql(u8, first.text, "given");
        if (!is_answer and !is_page and !is_given) {
            return parser.refuse(.expectation_place, first, "neither a step nor an " ++
                "expectation", "a step begins its line, and all of it is on that line, its data " ++
                "and its SQL too; under it, indented, are `-> ...`, `shows \"...\"` and " ++
                "`hides \"...\"`, and under a worker's end `given {...}`");
        }
        const step = switch (parser.open) {
            .none => return parser.refuse(.expectation_place, first, "of no step", help_steps),
            .refused => unreachable,
            .step => |*step| step,
        };
        if (is_answer) {
            switch (step.begun) {
                .request, .worker_end, .expect => {},
                .page => |page| if (page.act == .sees) {
                    return parser.refuse(.expectation_place, first, "of a look", help_sees);
                },
                .let, .at, .after, .packs, .runs_late => return parser.refuse(
                    .expectation_place,
                    first,
                    "of a step that answers nothing",
                    "`let`, `at`, `after`, `packs` and `runs late` have no `->`",
                ),
                .plays => return parser.refuse(.expectation_place, first, "of a list", "each " ++
                    "step in the list says what it answers; what comes after them is a step of " ++
                    "its own"),
            }
            const expected = rest orelse {
                const help = try parser.answer_help(step.begun);
                return parser.refuse(.answer_form, first, "nothing follows", help);
            };
            try parser.answer_read(step, expected);
        } else if (is_given) {
            try parser.given_read(step, first, rest);
        } else {
            assert(is_page);
            try parser.page_read(step, first, rest);
        }
    }

    /// `given {...}`, the data on its own line.
    fn given_read(parser: *Parser, step: anytype, first: Word, data_maybe: ?Word) Error!void {
        const help = "write the whole of the data its action passed, as one JSON object: " ++
            "`given {\"amount\": 3998, \"key\": \"$order\"}`";
        if (step.begun != .worker_end) {
            return parser.refuse(.expectation_place, first, "of a step that ends no worker", "a " ++
                "worker's end says what the worker was given: write it under `charge_payment " ++
                "$order ends ...`");
        }
        if (step.expected.items.len > 0) {
            return parser.refuse(.expectation_place, first, "after the `->`", "`given` comes " ++
                "first, then the `->`: the worker was given it before it ended");
        }
        if (step.given != null) {
            return parser.refuse(.given_form, first, "a second `given`", "a worker is given " ++
                "its data once: one `given`, with every field in it");
        }
        const data = data_maybe orelse {
            return parser.refuse(.given_form, first, "nothing follows", help);
        };
        if (data.text.len > given_size_max) {
            return parser.refuse(.limit, data, "too long", std.fmt.comptimePrint(
                "an action gives a worker at most {d} bytes",
                .{given_size_max},
            ));
        }
        if (data.text[0] != '{' or !json_check.valid(data.text)) {
            const wrong = try check_data.wrong(parser.arena, data);
            return parser.refuse(.given_form, wrong.word, wrong.label, help);
        }
        // Read here as it is read to be compared, so that what is let
        // through can be equal to something.
        _ = std.json.parseFromSliceLeaky(std.json.Value, parser.arena, data.text, .{
            .duplicate_field_behavior = .@"error",
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => return parser.refuse(.given_form, data, "a field is " ++
                "written twice", "a worker is given each field once: write it once"),
            else => return parser.refuse(.given_form, data, "holds half a character", "an " ++
                "escape from \\ud800 to \\udfff is half of one: write the character itself"),
        };
        step.given = data;
    }

    fn answer_read(parser: *Parser, step: anytype, expected: Word) Error!void {
        const rows = step.begun == .expect;
        switch (step.begun) {
            .request, .worker_end, .expect, .page => {},
            // Refused before what follows the `->` was read.
            .let, .at, .after, .packs, .runs_late, .plays => unreachable,
        }
        if (step.begun == .page and step.expected.items.len == page_answers_max) {
            return parser.refuse(.limit, expected, "one request too many", std.fmt.comptimePrint(
                "a step on a page names at most {d} requests it sends",
                .{page_answers_max},
            ));
        }
        if (!rows and step.begun != .page and step.expected.items.len == 1) {
            return parser.refuse(.answer_form, expected, "a second answer", "a step is " ++
                "answered once: one `->`");
        }
        if (rows and step.expected.items.len == rows_max) {
            return parser.refuse(.limit, expected, "one row too many", std.fmt.comptimePrint(
                "an `expect` lists at most {d} rows: say it with count(*) or sum(...)",
                .{rows_max},
            ));
        }
        if (step.page.items.len > 0) {
            const help = "the `->` comes first, then `shows` and `hides`";
            return parser.refuse(.expectation_place, expected, "after what the page shows", help);
        }
        try step.expected.append(parser.arena, expected);
    }

    fn page_read(parser: *Parser, step: anytype, kind: Word, source_maybe: ?Word) Error!void {
        const help = "write the text the page holds in double quotes: `shows \"Order not found\"`";
        if (step.begun != .request and step.begun != .page) {
            return parser.refuse(.expectation_place, kind, "of a step with no page", "what a " ++
                "page shows goes under the request that opened it, `ann GET /orders`, with no " ++
                "other step between; of a page that stays open (`ann opens /orders`), under " ++
                "`ann sees`");
        }
        if (step.page.items.len == page_lines_max) {
            return parser.refuse(.limit, kind, "one line too many", std.fmt.comptimePrint(
                "a request has at most {d} `shows` and `hides`",
                .{page_lines_max},
            ));
        }
        const source = source_maybe orelse {
            return parser.refuse(.page_text_form, kind, "no text", help);
        };
        const shows = std.mem.eql(u8, kind.text, "shows");
        if (check_has.names_element(source.text)) {
            return parser.has_read(step, shows, source);
        }
        const text = try string_parse(parser.arena, source.text) orelse {
            return parser.refuse(.page_text_form, source, "not one quoted text", help);
        };
        if (std.mem.trim(u8, text, " \t\r\n").len == 0) {
            return parser.refuse(.page_text_form, source, "says nothing", "every page holds an " ++
                "empty text: write a word of it");
        }
        try step.page.append(parser.arena, .{
            .kind = if (shows) .shows else .hides,
            .text = text,
            .source = source,
        });
    }

    /// `shows button:disabled "Pay"`: an element, the text it holds and
    /// how many there are (`check_has.zig`).
    fn has_read(parser: *Parser, step: anytype, shows: bool, source: Word) Error!void {
        assert(step.page.items.len < page_lines_max);
        const line = switch (try check_has.read(parser.arena, !shows, source)) {
            .line => |line| line,
            .refused => |refused| {
                return parser.refuse(refused.kind, refused.at, refused.label, refused.help);
            },
        };
        // A list's values are its player's, filled in where a step sends
        // them; a selector is sent nowhere.
        if (parser.kind == .list) {
            if (name_next(line.selector.text, 0)) |name| {
                const at = line.selector.part(name.start, name.end);
                return parser.refuse(.page_has_form, at, "a value in a list's selector", "a " ++
                    "list of steps looks for an element by a selector with no `$name` in it. " ++
                    "Look for this one in the test, under a step after the `plays`");
            }
        }
        try step.page.append(parser.arena, .{
            .kind = if (shows) .shows else .hides,
            .text = line.text,
            .source = source,
            .has = .{
                .selector = line.selector,
                .count = if (line.count) |count| count.value else null,
                .count_source = if (line.count) |count| count.source else null,
                .text_source = line.text_source,
            },
        });
    }

    // --- The step, whole ---

    /// The step's line and what is expected of it are read: keep it, or
    /// refuse it for what it lacks.
    fn step_close(parser: *Parser) error{OutOfMemory}!void {
        const step = switch (parser.open) {
            .none => return,
            .refused => {
                parser.open = .none;
                return;
            },
            .step => |step| step,
        };
        parser.open = .none;
        const action = parser.step_action(&step) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return,
        };
        assert(parser.steps.items.len < steps_max);
        // Pair: only `repl`'s parser leaves an answer out.
        if (parser.unsaid) assert(parser.kind.of_repl());
        try parser.steps.append(parser.arena, .{
            .line = step.line,
            .action = action,
            .answer = if (parser.unsaid) .unsaid else .said,
        });
    }

    fn step_action(parser: *Parser, step: anytype) Error!Action {
        const expected = step.expected.items;
        parser.unsaid = false;
        if (parser.kind.of_repl() and expected.len == 0) {
            if (parser.action_unsaid(step)) |action| {
                parser.unsaid = true;
                return action;
            }
        }
        switch (step.begun) {
            .let => |let| return .{ .let = let },
            .at => |at| return .{ .at = at },
            .after => |after| return .{ .after = after },
            .packs => |packs| return .{ .packs = packs },
            .runs_late => |late| return .{ .runs_late = late },
            .plays => |plays| return .{ .plays = plays },
            .page => |page| return parser.page_step_action(step, page.who, page.act, page.in),
            .request, .worker_end, .expect => if (expected.len == 0) {
                const help = try parser.answer_help(step.begun);
                return parser.refuse(.answer_missing, step.line, "no `->` under it", help);
            },
        }
        switch (step.begun) {
            .let, .at, .after, .packs, .runs_late, .plays, .page => unreachable,
            .request => |request| {
                const answer = try parser.action_status_read(expected[0], step.begun);
                return .{ .request = .{
                    .who = request.who,
                    .method = request.method,
                    .path = request.path,
                    .body = request.body,
                    .expected = .{ .action = answer.action, .status = answer.status },
                    .page = step.page.items,
                    .opens = request.opens,
                } };
            },
            .worker_end => |end| {
                return parser.worker_end_action(end, step.given, expected[0], step.begun);
            },
            .expect => |sql| {
                const rows = try parser.arena.alloc(Row, expected.len);
                for (rows, expected) |*row, source| row.* = try parser.row_read(source);
                return .{ .expect = .{ .sql = sql, .rows = rows } };
            },
        }
    }

    /// `repl`'s step with no `->` under it, of a kind that a test's
    /// must have one under; null for the kinds that answer nothing. What
    /// is typed under it all the same (`given`, `shows`, `hides`) is kept,
    /// and held to the step as a test's is.
    fn action_unsaid(parser: *Parser, step: anytype) ?Action {
        assert(parser.kind.of_repl());
        assert(step.expected.items.len == 0);
        // Where a failure of the step as a whole points: its line.
        const none: Word = .{ .text = "", .at = step.line.at };
        return switch (step.begun) {
            .let, .at, .after, .packs, .runs_late, .plays => null,
            .request => |request| .{ .request = .{
                .who = request.who,
                .method = request.method,
                .path = request.path,
                .body = request.body,
                .expected = .{ .action = none, .status = none },
                .page = step.page.items,
                .opens = request.opens,
            } },
            .worker_end => |end| .{ .worker_end = .{
                .worker = end.worker,
                .id = end.id,
                .ending = switch (end.how) {
                    .named => |named| .{ .named = .{ .action = named.action, .data = named.data } },
                    .threw => .{ .threw = none },
                    .timed_out => .{ .timed_out = none },
                    .no_answer => .{ .no_answer = none },
                },
                .given = step.given,
                .status = none,
            } },
            .expect => |sql| .{ .expect = .{ .sql = sql, .rows = &.{} } },
            // A look and a text typed need none: only a press.
            .page => |page| if (page.act != .clicks) null else .{ .page = .{
                .who = page.who,
                .act = page.act,
                .in = page.in,
                .expected = &.{},
                .nothing = null,
                .page = step.page.items,
            } },
        };
    }

    /// A step on a page, with the requests it is to send: each a `->`,
    /// or `-> nothing` alone. A press says which; a field typed in sends
    /// none unless the step names them.
    fn page_step_action(
        parser: *Parser,
        step: anytype,
        who: Word,
        act: PageStep.Act,
        in: ?Word,
    ) Error!Action {
        const expected = step.expected.items;
        var answers: std.ArrayListUnmanaged(PageStep.Answer) = .empty;
        var nothing: ?Word = null;
        for (expected) |line| {
            if (std.mem.eql(u8, line.text, "nothing")) {
                nothing = line;
                continue;
            }
            const answer = try parser.action_status_read(line, step.begun);
            try answers.append(parser.arena, .{ .action = answer.action, .status = answer.status });
        }
        if (nothing != null and expected.len > 1) {
            return parser.refuse(.answer_form, nothing.?, "beside another `->`", "`-> nothing` " ++
                "says that the step sends no request: it stands alone");
        }
        if (act == .clicks and expected.len == 0) {
            const help = try parser.answer_help(step.begun);
            return parser.refuse(.answer_missing, step.line, "no `->` under it", help);
        }
        return .{ .page = .{
            .who = who,
            .act = act,
            .in = in,
            .expected = answers.items,
            .nothing = nothing,
            .page = step.page.items,
        } };
    }

    fn worker_end_action(
        parser: *Parser,
        end: anytype,
        given: ?Word,
        expected: Word,
        begun: Begun,
    ) Error!Action {
        const ending: Ending, const status = switch (end.how) {
            .named => |named| named: {
                if (!name_valid(expected.text)) {
                    const help = try parser.answer_help(begun);
                    return parser.refuse(.answer_form, expected, "not one status", help);
                }
                break :named .{
                    .{ .named = .{ .action = named.action, .data = named.data } },
                    expected,
                };
            },
            inline .threw, .timed_out, .no_answer => |_, how| failed: {
                const answer = try parser.action_status_read(expected, begun);
                break :failed .{ @unionInit(Ending, @tagName(how), answer.action), answer.status };
            },
        };
        return .{ .worker_end = .{
            .worker = end.worker,
            .id = end.id,
            .ending = ending,
            .given = given,
            .status = status,
        } };
    }

    /// `create_order ok`.
    fn action_status_read(parser: *Parser, expected: Word, begun: Begun) Error!struct {
        action: Word,
        status: Word,
    } {
        var words: Words = .{ .line = expected };
        const action = words.next().?;
        const status = words.rest() orelse {
            return parser.refuse(.answer_form, expected, "one word", try parser.answer_help(begun));
        };
        if (!name_valid(action.text) or !name_valid(status.text)) {
            const label = "not an action and its status";
            return parser.refuse(.answer_form, expected, label, try parser.answer_help(begun));
        }
        return .{ .action = action, .status = status };
    }

    /// `paid, ch_1`: a row's values, with commas between.
    fn row_read(parser: *Parser, source: Word) Error!Row {
        var values: std.ArrayListUnmanaged(Value) = .empty;
        var pos: usize = 0;
        for (0..columns_max + 1) |_| {
            const value = value_end(source.text, pos);
            const text = std.mem.trim(u8, source.text[pos..value], " \t");
            const start = if (text.len == 0)
                pos
            else
                @intFromPtr(text.ptr) - @intFromPtr(source.text.ptr);
            const word = source.part(start, start + text.len);
            if (values.items.len == columns_max) {
                return parser.refuse(.limit, word, "one value too many", std.fmt.comptimePrint(
                    "a row is at most {d} values",
                    .{columns_max},
                ));
            }
            try values.append(parser.arena, try value_parse(parser.arena, text) orelse {
                return parser.refuse(.value_form, word, "not a value", value_help(text));
            });
            if (value == source.text.len) break;
            assert(source.text[value] == ',');
            pos = value + 1;
        } else unreachable;
        assert(values.items.len > 0);
        return .{ .source = source, .values = values.items };
    }

    /// What to write for a step's missing or unreadable `->`: the
    /// project's own action and status, when the project is known.
    fn answer_help(parser: *Parser, begun: Begun) error{OutOfMemory}![]const u8 {
        const names = parser.refusals.names;
        switch (begun) {
            .request => |request| {
                const help = "write the action the path reaches and the status it answers: ";
                const known = names orelse return help ++ "`-> create_order ok`";
                if (try known.reached(parser.arena, request.method, request.path.text)) |answer| {
                    return std.fmt.allocPrint(parser.arena, help ++ "`-> {s} {s}`; its " ++
                        "statuses: {s}", .{ answer.action, answer.status, answer.statuses });
                }
                const answer = try known.any(parser.arena) orelse return help ++ "`-> action ok`";
                return std.fmt.allocPrint(parser.arena, help ++ "`-> {s} {s}`", .{
                    answer.action, answer.status,
                });
            },
            .worker_end => |end| switch (end.how) {
                .named => return "write the status of the action it ended with: `-> ok`. The " ++
                    "word after `ends` is that action, or how the worker failed: `threw`, " ++
                    "`timed out` or `no answer`",
                .threw, .timed_out, .no_answer => {
                    const help = "write the worker's failure action and the status it answers: ";
                    const known = names orelse return help ++ "`-> payment_failed ok`";
                    const worker = try known.worker(parser.arena, end.worker.text) orelse {
                        return parser.ending_help(end.worker, end.id.text);
                    };
                    return std.fmt.allocPrint(parser.arena, help ++ "`-> {s} {s}`; its " ++
                        "statuses: {s}", .{
                        worker.failure.action, worker.failure.status, worker.failure.statuses,
                    });
                },
            },
            .expect => return "write the row it returns, its values with commas between: " ++
                "`-> paid, ch_1`; for no row, count them: `SELECT count(*) ...` and `-> 0`",
            .page => {
                const help = "write the request the press sends, its action and the status it " ++
                    "answers: `-> {s} {s}`; when it sends none, `-> nothing`";
                const answer = if (names) |known| try known.any(parser.arena) else null;
                return std.fmt.allocPrint(parser.arena, help, .{
                    if (answer) |any| any.action else "retry_payment",
                    if (answer) |any| any.status else "ok",
                });
            },
            .let, .at, .after, .packs, .runs_late, .plays => unreachable,
        }
    }

    /// How a worker's end is written, by the project's worker. `id` is
    /// the `$name` written, without its `$`.
    fn ending_help(parser: *Parser, worker: Word, id: []const u8) error{OutOfMemory}![]const u8 {
        const others = "{s} ends {s} {{...}}`, or `ends threw`, `ends timed out`, `ends no answer`";
        const known = parser.refusals.names orelse return "write `charge_payment $" ++
            std.fmt.comptimePrint(others, .{ "order", "payment_charged" });
        const names = try known.workers(parser.arena);
        if (names.len == 0) {
            return "the project has no worker, a function under `// [worker]`: only a worker's " ++
                "run ends";
        }
        const found = try known.worker(parser.arena, worker.text) orelse {
            return std.fmt.allocPrint(parser.arena, "the project's workers: {s}; write one, " ++
                "the id it was asked with and how it ended: `$" ++ others, .{
                names, id, "action",
            });
        };
        return std.fmt.allocPrint(parser.arena, "write `{s} $" ++ others, .{
            found.name, id, found.action orelse found.failure.action,
        });
    }
};

const help_name_form = std.fmt.comptimePrint(
    "a name is lowercase letters, digits and `_`, no digit first, at most {d} characters",
    .{name_size_max},
);
/// `avif, csv, docx`: what a page is let pack.
const extensions_list = list: {
    var text: []const u8 = "";
    for (std.enums.values(pack_name.Extension)) |extension| {
        text = text ++ (if (text.len > 0) ", " else "") ++ @tagName(extension);
    }
    break :list text;
};
const help_clicks =
    "write the words on the button or the link, in double quotes: `ann clicks \"Try the " ++
    "payment again\"`; when two say the same, `in #id` after it";
const help_types =
    "write the text, and what the field is called (its label, its placeholder or its " ++
    "`name`), both in double quotes: `ann types \"lamp\" in \"Search\"`";
const help_sees =
    "`ann sees` looks at the page ann has open, and sends nothing: under it are `shows " ++
    "\"...\"` and `hides \"...\"`";
const help_path =
    "a path begins with `/` and is written as in a browser's address, a space as `%20`; " ++
    "`$order` in it is that value";

/// A line's words, by the spaces between them.
pub const Words = struct {
    line: Word,
    pos: usize = 0,

    pub fn next(words: *Words) ?Word {
        const text = words.line.text;
        const start = std.mem.indexOfNonePos(u8, text, words.pos, " \t") orelse return null;
        const end = std.mem.indexOfAnyPos(u8, text, start, " \t") orelse text.len;
        assert(end > start);
        words.pos = end;
        return words.line.part(start, end);
    }

    /// What is left of the line.
    pub fn rest(words: *const Words) ?Word {
        const text = words.line.text;
        const start = std.mem.indexOfNonePos(u8, text, words.pos, " \t") orelse return null;
        // A line's end was trimmed.
        return words.line.part(start, text.len);
    }

    /// Whether the line is these two words and no more.
    fn is_two(words: *const Words, first: []const u8, second: []const u8) bool {
        var again: Words = .{ .line = words.line };
        const one = again.next() orelse return false;
        const two = again.rest() orelse return false;
        return std.mem.eql(u8, one.text, first) and std.mem.eql(u8, two.text, second);
    }
};

fn method_parse(text: []const u8) ?http.Method {
    inline for (@typeInfo(http.Method).@"enum".fields) |field| {
        if (std.mem.eql(u8, text, method_text(@field(http.Method, field.name)))) {
            return @field(http.Method, field.name);
        }
    }
    return null;
}

pub fn method_text(method: http.Method) []const u8 {
    return switch (method) {
        .get => "GET",
        .put => "PUT",
        .post => "POST",
        .delete => "DELETE",
    };
}

/// Where a path has a character no path has, or its length when it does
/// not begin with `/` or is empty; null for a path. A `%` needs its two
/// digits, and a `$` a name after it.
fn path_refused(text: []const u8) ?usize {
    if (text.len == 0 or text[0] != '/') return text.len;
    for (text, 0..) |byte, index| {
        switch (byte) {
            'a'...'z', 'A'...'Z', '0'...'9' => {},
            '-', '.', '_', '~', '/', '?', '&', '=', '+', ':', '@', '!', '\'', '(', ')' => {},
            '*', ',', ';' => {},
            '%' => {
                if (index + 2 >= text.len) return index;
                if (!std.ascii.isHex(text[index + 1])) return index;
                if (!std.ascii.isHex(text[index + 2])) return index;
            },
            '$' => {
                const name = name_next(text, index) orelse return index;
                if (name.start != index) return index;
            },
            else => return index,
        }
    }
    return null;
}

/// One JSON string, whole, read: null when `text` is anything else.
pub fn string_parse(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!?[]const u8 {
    const bounds = parse_bytes.json_string_bounds(text, 0) orelse return null;
    if (bounds.first != 1 or bounds.end + 1 != text.len) return null;
    return std.json.parseFromSliceLeaky([]const u8, arena, text, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// Where the value that begins at `start` ends: at its comma, or the
/// row's end. A comma in quotes is the text's.
fn value_end(row: []const u8, start: usize) usize {
    assert(start <= row.len);
    const first = std.mem.indexOfNonePos(u8, row, start, " \t") orelse return row.len;
    const from = if (parse_bytes.json_string_bounds(row, first)) |string| string.end else first;
    return std.mem.indexOfScalarPos(u8, row, from, ',') orelse row.len;
}

/// What to write for a row's value that is none, by what it was meant to
/// be.
fn value_help(text: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(text, "null")) return "SQLite's NULL is written `null`, in " ++
        "small letters";
    for ([_][]const u8{ "true", "false" }) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) return "true and false are 1 and 0 in SQLite: " ++
            "write the number";
    }
    const digit = text.len > 0 and std.ascii.isDigit(text[0]);
    const punctuated = std.mem.indexOfAny(u8, text, "-:/") != null;
    if (digit and punctuated) return "a date or a time kept as text is written in double " ++
        "quotes, `\"2026-12-26\"`. One kept from `ctx.now` is a number, in milliseconds: ask " ++
        "for its text in the SQL, `SELECT datetime(paid_at / 1000, 'unixepoch')`, which gives " ++
        "`\"2026-12-26 10:00:00\"`";
    if (money_meant(text)) return "an amount is the number the column holds, without its sign: " ++
        "19.99 kept in cents is `1999`. An amount kept as text is written in double quotes, " ++
        "`\"$19.99\"`";
    return "a value is a number, null, a word, or text in double quotes; an id is compared in " ++
        "the SQL: `WHERE id = $lamp`";
}

/// `$19.99`, `€5`, `19.99€`: digits with a currency's sign beside them. A
/// `$lamp` is a name of the test's.
fn money_meant(text: []const u8) bool {
    if (text.len == 0) return false;
    for ([_][]const u8{ "$", "€", "£", "¥" }) |sign| {
        if (std.mem.startsWith(u8, text, sign)) {
            const rest = std.mem.trimLeft(u8, text[sign.len..], " ");
            return rest.len > 0 and std.ascii.isDigit(rest[0]);
        }
        if (std.ascii.isDigit(text[0]) and std.mem.endsWith(u8, text, sign)) return true;
    }
    return false;
}

fn value_parse(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!?Value {
    if (text.len == 0) return null;
    if (text[0] == '"') {
        const string = try string_parse(arena, text) orelse return null;
        return .{ .text = string };
    }
    if (std.mem.eql(u8, text, "null")) return .null;
    if (text[0] == '-' or std.ascii.isDigit(text[0])) return number_parse(text);
    return if (text_bare(text)) .{ .text = text } else null;
}

/// Whether text is written in a row as it is, without quotes. Not a
/// word that says something else: `true` in a row would be taken for
/// SQLite's 1.
fn text_bare(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return false;
    if (text[text.len - 1] == ' ') return false;
    for (text) |byte| {
        switch (byte) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.', ':', '/', '@', ' ' => {},
            else => return false,
        }
    }
    for ([_][]const u8{ "null", "true", "false" }) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) return false;
    }
    return true;
}

/// A number as JSON writes one: with a `.` or an exponent a real, else
/// an integer.
fn number_parse(text: []const u8) ?Value {
    assert(text.len > 0);
    if (!json_check.valid(text)) return null;
    if (std.mem.indexOfAny(u8, text, ".eE") == null) {
        return .{ .integer = std.fmt.parseInt(i64, text, 10) catch return null };
    }
    const real = std.fmt.parseFloat(f64, text) catch return null;
    return if (std.math.isFinite(real)) .{ .real = real } else null;
}

fn after_parse(text: []const u8) ?After {
    if (text.len < 2) return null;
    const digits = text[0 .. text.len - 1];
    for (digits) |byte| if (!std.ascii.isDigit(byte)) return null;
    if (digits[0] == '0') return null;
    const count = std.fmt.parseInt(u32, digits, 10) catch std.math.maxInt(u32);
    assert(count > 0);
    return .{ .count = count, .unit = switch (text[text.len - 1]) {
        's' => .s,
        'm' => .m,
        'h' => .h,
        else => return null,
    } };
}

/// `2026-12-26 10:00`, exactly.
fn minutes_parse(text: []const u8) ?u32 {
    const shape = "0000-00-00 00:00";
    if (text.len != shape.len) return null;
    for (text, shape) |byte, expected| {
        const fits = if (expected == '0') std.ascii.isDigit(byte) else byte == expected;
        if (!fits) return null;
    }
    // Digits only, of at most four: no parse fails.
    const year = std.fmt.parseInt(u16, text[0..4], 10) catch unreachable;
    const month = std.fmt.parseInt(u8, text[5..7], 10) catch unreachable;
    const day = std.fmt.parseInt(u8, text[8..10], 10) catch unreachable;
    const hour = std.fmt.parseInt(u8, text[11..13], 10) catch unreachable;
    const minute = std.fmt.parseInt(u8, text[14..16], 10) catch unreachable;
    if (year < at_year_min) return null;
    return minutes_of(year, month, day, hour, minute);
}

/// Minutes from 1970 to a minute of the calendar; null for one it does
/// not have. The standard library reads the days of a date, and does
/// not count them.
fn minutes_of(year: u16, month: u8, day: u8, hour: u8, minute: u8) ?u32 {
    assert(year >= 1970);
    assert(year <= at_year_max);
    if (month < 1 or month > 12 or hour > 23 or minute > 59) return null;
    const leap: std.time.epoch.YearLeapKind =
        if (std.time.epoch.isLeapYear(year)) .leap else .not_leap;
    const month_days = std.time.epoch.getDaysInMonth(leap, @enumFromInt(month));
    if (day < 1 or day > month_days) return null;
    const past: u32 = year - 1;
    // Leap days before the year, less those before 1970 (477).
    const leaps = past / 4 - past / 100 + past / 400 - 477;
    var days: u32 = (@as(u32, year) - 1970) * 365 + leaps;
    for (1..month) |before| {
        days += std.time.epoch.getDaysInMonth(leap, @enumFromInt(before));
    }
    days += day - 1;
    return (days * 24 + hour) * 60 + minute;
}

// =====================================================================
// The printer
// =====================================================================

/// Print a test as `parse` reads it: its name, an empty line, and a line
/// for each step and each expectation.
pub fn write(writer: anytype, written: *const Test) !void {
    try writer.writeAll("test: ");
    try steps_write(writer, written);
}

/// Print a list as `parse_list` reads it.
pub fn write_list(writer: anytype, list: *const Test) !void {
    assert(list.from == null);
    try writer.writeAll("steps: ");
    try steps_write(writer, list);
}

fn steps_write(writer: anytype, written: *const Test) !void {
    assert(written.name.text.len > 0);
    assert(written.steps.len > 0);
    assert(written.steps.len <= steps_max);
    try writer.print("{s}\n\n", .{written.name.text});
    if (written.from) |from| {
        assert(kept_valid(from.text));
        assert(written.steps[0].action == .at);
        try writer.print("from {s}\n", .{from.text});
    }
    for (written.steps) |*step| {
        // A step with no `->` is `repl`'s, and no test's text.
        assert(step.answer == .said);
        try step_write(writer, &step.action);
    }
}

pub fn step_write(writer: anytype, action: *const Action) !void {
    switch (action.*) {
        .request => |*request| {
            try writer.print("{s} {s} {s}", .{
                request.who.text,
                if (request.opens) "opens" else method_text(request.method),
                request.path.text,
            });
            if (request.body) |body| try writer.print(" {s}", .{body.text});
            try writer.print("\n" ++ indent ++ "-> {s} {s}\n", .{
                request.expected.action.text,
                request.expected.status.text,
            });
            try page_lines_write(writer, request.page);
        },
        .page => |*page| {
            try writer.print("{s} {s}", .{ page.who.text, @tagName(page.act) });
            switch (page.act) {
                .clicks => |text| {
                    try writer.writeAll(" ");
                    try std.json.stringify(text.text, .{}, writer);
                },
                .types => |types| {
                    try writer.writeAll(" ");
                    try std.json.stringify(types.text.text, .{}, writer);
                    try writer.writeAll(" in ");
                    try std.json.stringify(types.control.text, .{}, writer);
                },
                .sees => {},
            }
            if (page.in) |in| try writer.print(" in #{s}", .{in.text});
            try writer.writeAll("\n");
            for (page.expected) |answer| {
                try writer.print(indent ++ "-> {s} {s}\n", .{
                    answer.action.text,
                    answer.status.text,
                });
            }
            if (page.nothing != null) try writer.writeAll(indent ++ "-> nothing\n");
            try page_lines_write(writer, page.page);
        },
        .worker_end => |*end| try worker_end_write(writer, end),
        .expect => |expect| {
            try writer.print("expect {s}\n", .{expect.sql.text});
            for (expect.rows) |row| {
                try writer.writeAll(indent ++ "-> ");
                for (row.values, 0..) |value, index| {
                    if (index > 0) try writer.writeAll(", ");
                    try value_write(writer, value);
                }
                try writer.writeAll("\n");
            }
        },
        .let => |let| try writer.print("let {s} = {s}\n", .{ let.name.text, let.sql.text }),
        .at => |at| {
            try writer.writeAll("at ");
            try minutes_write(writer, at.minutes);
            try writer.writeAll("\n");
        },
        .after => |after| try writer.print("after {d}{c}\n", .{
            after.count,
            @intFromEnum(after.unit),
        }),
        .packs => |*packs| try writer.print("{s} packs ${s} {s} {d} {s}\n", .{
            packs.who.text,
            packs.name.text,
            @tagName(packs.extension),
            packs.size,
            @tagName(packs.access),
        }),
        .runs_late => |late| try writer.print("{s} runs {d}{c} late\n", .{
            late.cron.text,
            late.late.count,
            @intFromEnum(late.late.unit),
        }),
        .plays => |*plays| {
            try writer.print("{s} plays {s}", .{ plays.who.text, plays.list.text });
            if (plays.data) |data| try writer.print(" {s}", .{data.text});
            try writer.writeAll("\n");
        },
    }
}

const indent = "    ";

fn page_lines_write(writer: anytype, lines: []const PageLine) !void {
    for (lines) |line| {
        try writer.print(indent ++ "{s} ", .{@tagName(line.kind)});
        if (line.has) |has| {
            if (has.count) |count| try writer.print("{d} ", .{count});
            try writer.writeAll(has.selector.text);
            if (line.text.len > 0) try writer.writeAll(" ");
        } else {
            assert(line.text.len > 0);
        }
        if (line.text.len > 0) try std.json.stringify(line.text, .{}, writer);
        try writer.writeAll("\n");
    }
}

fn worker_end_write(writer: anytype, end: *const WorkerEnd) !void {
    try writer.print("{s} ${s} ends ", .{ end.worker.text, end.id.text });
    const failed: ?Word = switch (end.ending) {
        .named => |named| named: {
            try writer.writeAll(named.action.text);
            if (named.data) |data| try writer.print(" {s}", .{data.text});
            break :named null;
        },
        .threw => |action| failed: {
            try writer.writeAll("threw");
            break :failed action;
        },
        .timed_out => |action| failed: {
            try writer.writeAll("timed out");
            break :failed action;
        },
        .no_answer => |action| failed: {
            try writer.writeAll("no answer");
            break :failed action;
        },
    };
    if (end.given) |given| try writer.print("\n" ++ indent ++ "given {s}", .{given.text});
    try writer.writeAll("\n" ++ indent ++ "-> ");
    if (failed) |action| try writer.print("{s} ", .{action.text});
    try writer.print("{s}\n", .{end.status.text});
}

/// A value as a row holds it: also how a row that was found is shown
/// beside the one expected.
pub fn value_write(writer: anytype, value: Value) !void {
    switch (value) {
        .null => try writer.writeAll("null"),
        .integer => |integer| try writer.print("{d}", .{integer}),
        .real => |real| {
            assert(std.math.isFinite(real));
            const size = @abs(real);
            const plain = size == 0 or (size >= 1e-6 and size < 1e15);
            if (!plain) return writer.print("{e}", .{real});
            try writer.print("{d}", .{real});
            // A real that is whole is still a real: `5.0`, not `5`.
            if (@trunc(real) == real) try writer.writeAll(".0");
        },
        .text => |text| if (text_bare(text)) {
            try writer.writeAll(text);
        } else {
            try std.json.stringify(text, .{}, writer);
        },
    }
}

fn minutes_write(writer: anytype, minutes: u32) !void {
    assert(minutes >= minutes_min);
    assert(minutes <= minutes_max);
    const seconds: std.time.epoch.EpochSeconds = .{ .secs = @as(u64, minutes) * 60 };
    const year = seconds.getEpochDay().calculateYearDay();
    const month = year.calculateMonthDay();
    const day = seconds.getDaySeconds();
    try writer.print("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{
        year.year,
        month.month.numeric(),
        month.day_index + 1,
        day.getHoursIntoDay(),
        day.getMinutesIntoHour(),
    });
}

// =====================================================================
// Equality
// =====================================================================

/// Whether two tests say the same, wherever they were read from.
pub fn equal(a: *const Test, b: *const Test) bool {
    if (!a.name.eql(b.name)) return false;
    if (!Word.eql_maybe(a.from, b.from)) return false;
    if (a.steps.len != b.steps.len) return false;
    for (a.steps, b.steps) |*step_a, *step_b| {
        if (step_a.answer != step_b.answer) return false;
        if (!action_equal(&step_a.action, &step_b.action)) return false;
    }
    return true;
}

fn action_equal(a: *const Action, b: *const Action) bool {
    if (std.meta.activeTag(a.*) != std.meta.activeTag(b.*)) return false;
    return switch (a.*) {
        .request => |*request| request_equal(request, &b.request),
        .worker_end => |*end| worker_end_equal(end, &b.worker_end),
        .expect => |expect| expect_equal(expect, b.expect),
        .let => |let| let.name.eql(b.let.name) and let.sql.eql(b.let.sql),
        .at => |at| at.minutes == b.at.minutes,
        .after => |after| after.count == b.after.count and after.unit == b.after.unit,
        .packs => |*packs| packs.who.eql(b.packs.who) and packs.name.eql(b.packs.name) and
            packs.extension == b.packs.extension and packs.size == b.packs.size and
            packs.access == b.packs.access,
        .runs_late => |late| late.cron.eql(b.runs_late.cron) and
            late.late.count == b.runs_late.late.count and
            late.late.unit == b.runs_late.late.unit,
        .plays => |*plays| plays.who.eql(b.plays.who) and plays.list.eql(b.plays.list) and
            Word.eql_maybe(plays.data, b.plays.data),
        .page => |*page| page_step_equal(page, &b.page),
    };
}

fn page_step_equal(a: *const PageStep, b: *const PageStep) bool {
    if (!a.who.eql(b.who) or !Word.eql_maybe(a.in, b.in)) return false;
    if (std.meta.activeTag(a.act) != std.meta.activeTag(b.act)) return false;
    switch (a.act) {
        .clicks => |text| if (!std.mem.eql(u8, text.text, b.act.clicks.text)) return false,
        .types => |types| {
            if (!std.mem.eql(u8, types.text.text, b.act.types.text.text)) return false;
            if (!std.mem.eql(u8, types.control.text, b.act.types.control.text)) return false;
        },
        .sees => {},
    }
    if ((a.nothing == null) != (b.nothing == null)) return false;
    if (a.expected.len != b.expected.len) return false;
    for (a.expected, b.expected) |answer_a, answer_b| {
        if (!answer_a.action.eql(answer_b.action)) return false;
        if (!answer_a.status.eql(answer_b.status)) return false;
    }
    return page_lines_equal(a.page, b.page);
}

fn page_lines_equal(a: []const PageLine, b: []const PageLine) bool {
    if (a.len != b.len) return false;
    for (a, b) |line_a, line_b| {
        if (line_a.kind != line_b.kind) return false;
        if (!std.mem.eql(u8, line_a.text, line_b.text)) return false;
        const has_a = line_a.has orelse {
            if (line_b.has != null) return false;
            continue;
        };
        const has_b = line_b.has orelse return false;
        if (!has_a.selector.eql(has_b.selector)) return false;
        if (has_a.count != has_b.count) return false;
    }
    return true;
}

fn request_equal(a: *const Request, b: *const Request) bool {
    if (!a.who.eql(b.who) or a.method != b.method or !a.path.eql(b.path)) return false;
    if (!Word.eql_maybe(a.body, b.body)) return false;
    if (!a.expected.action.eql(b.expected.action)) return false;
    if (!a.expected.status.eql(b.expected.status)) return false;
    if (a.opens != b.opens) return false;
    return page_lines_equal(a.page, b.page);
}

fn worker_end_equal(a: *const WorkerEnd, b: *const WorkerEnd) bool {
    if (!a.worker.eql(b.worker) or !a.id.eql(b.id) or !a.status.eql(b.status)) return false;
    if (!Word.eql_maybe(a.given, b.given)) return false;
    if (std.meta.activeTag(a.ending) != std.meta.activeTag(b.ending)) return false;
    return switch (a.ending) {
        .named => |named| named.action.eql(b.ending.named.action) and
            Word.eql_maybe(named.data, b.ending.named.data),
        .threw => |action| action.eql(b.ending.threw),
        .timed_out => |action| action.eql(b.ending.timed_out),
        .no_answer => |action| action.eql(b.ending.no_answer),
    };
}

fn expect_equal(a: Expect, b: Expect) bool {
    if (!a.sql.eql(b.sql)) return false;
    if (a.rows.len != b.rows.len) return false;
    for (a.rows, b.rows) |row_a, row_b| {
        if (row_a.values.len != row_b.values.len) return false;
        for (row_a.values, row_b.values) |value_a, value_b| {
            if (!value_a.eql(value_b)) return false;
        }
    }
    return true;
}

// =====================================================================
// What a worker was given
// =====================================================================

/// Where the data a worker was given is not what a test says.
pub const Difference = struct {
    kind: enum {
        /// Both have it, and it is another value.
        value,
        /// The test says it, and the worker was not given it.
        missing,
        /// The worker was given it, and the test does not say it.
        extra,
    },
    /// `items[1].quantity`; empty for the whole.
    path: []const u8,
};

/// The first difference between two JSON objects, those nearest the top
/// before those in them; null when they say the same. The order of
/// fields says nothing, at any depth, and an array's does. Values are
/// compared as a row's are (`Value.eql`): a number with a `.` or an
/// exponent is a real and never equal to a whole one, `5` is not `"5"`,
/// and null is a value, not a field left out. A whole number past 64
/// bits is compared by its digits.
///
/// `expected` is a test's, its `$names` filled in; `found` is the
/// application's own, read as `JSON.parse` reads it for the worker: the
/// last of a field written twice.
pub fn data_difference(
    arena: std.mem.Allocator,
    expected: []const u8,
    found: []const u8,
) error{OutOfMemory}!?Difference {
    const whole: Difference = .{ .kind = .value, .path = "" };
    const Pair = struct { expected: std.json.Value, found: std.json.Value, path: []const u8 };
    var pairs: std.ArrayListUnmanaged(Pair) = .empty;
    try pairs.append(arena, .{
        // What cannot be read is equal to nothing: half a character.
        .expected = try data_parse(arena, expected) orelse return whole,
        .found = try data_parse(arena, found) orelse return whole,
        .path = "",
    });
    // Bounded: a pair for each value of `expected` at most.
    var index: usize = 0;
    while (index < pairs.items.len) : (index += 1) {
        assert(index <= expected.len);
        const pair = pairs.items[index];
        const other: Difference = .{ .kind = .value, .path = pair.path };
        if (std.meta.activeTag(pair.expected) != std.meta.activeTag(pair.found)) return other;
        switch (pair.expected) {
            .null => {},
            .bool => |value| if (value != pair.found.bool) return other,
            .integer => |value| if (value != pair.found.integer) return other,
            .float => |value| {
                const bits: u64 = @bitCast(value);
                if (bits != @as(u64, @bitCast(pair.found.float))) return other;
            },
            .number_string => |value| {
                if (!std.mem.eql(u8, value, pair.found.number_string)) return other;
            },
            .string => |value| if (!std.mem.eql(u8, value, pair.found.string)) return other,
            .array => |values| {
                if (values.items.len != pair.found.array.items.len) return other;
                for (values.items, pair.found.array.items, 0..) |a, b, number| {
                    try pairs.append(arena, .{
                        .expected = a,
                        .found = b,
                        .path = try std.fmt.allocPrint(arena, "{s}[{d}]", .{ pair.path, number }),
                    });
                }
            },
            .object => |fields| {
                for (fields.keys(), fields.values()) |key, value| {
                    const path = try path_field(arena, pair.path, key);
                    try pairs.append(arena, .{
                        .expected = value,
                        .found = pair.found.object.get(key) orelse
                            return .{ .kind = .missing, .path = path },
                        .path = path,
                    });
                }
                for (pair.found.object.keys()) |key| {
                    if (fields.contains(key)) continue;
                    const path = try path_field(arena, pair.path, key);
                    return .{ .kind = .extra, .path = path };
                }
                assert(fields.count() == pair.found.object.count());
            },
        }
    }
    return null;
}

fn path_field(arena: std.mem.Allocator, path: []const u8, key: []const u8) ![]const u8 {
    if (path.len == 0) return key;
    return std.fmt.allocPrint(arena, "{s}.{s}", .{ path, key });
}

fn data_parse(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!?std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{
        .duplicate_field_behavior = .use_last,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

/// The plan's own example, and each word of the format.
const test_text =
    \\test: the stock is back after a cancel
    \\
    \\at 2026-12-26 10:00
    \\ann POST /products {"id": "$lamp", "name": "Lamp", "price_cents": 1999, "inventory": 5}
    \\    -> create_product ok
    \\ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}]}
    \\    -> create_order ok
    \\charge_payment $order ends payment_declined {"reason": "card refused"}
    \\    -> ok
    \\
    \\bob POST /orders/$order/cancel
    \\    -> cancel_order not_found
    \\    shows "Order not found"
    \\    hides "say \"Lamp\""
    \\
    \\charge_payment $order ends threw
    \\    given {"amount": 3998, "key": "$order"}
    \\    -> payment_failed ok
    \\charge_payment $order ends timed out
    \\    given {}
    \\    -> payment_failed ok
    \\charge_payment $order ends no answer
    \\    -> payment_failed ok
    \\let code = SELECT code FROM login_codes WHERE email = 'ann@example.com'
    \\after 10m
    \\ann packs $photo jpg 48213 private
    \\bob packs $sheet xlsx 0 public
    \\expect SELECT status, charge_id, note, total FROM orders ORDER BY status
    \\    -> paid, ch_1, "a, b", 5
    \\    -> pending, null, "", 5.0
    \\end_overdue runs 20s late
    \\
;

fn test_parse(arena: std.mem.Allocator, text: []const u8) !Test {
    var refusals: Refusals = .{};
    const read = try parse(arena, text, &refusals);
    try refusals.write(std.io.getStdErr().writer(), .{ .path = "a.test", .content = text });
    return read orelse error.TestUnexpectedResult;
}

test "parse: each word of the format, and its printing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const read = try test_parse(arena, test_text);
    try testing.expectEqualStrings("the stock is back after a cancel", read.name.text);
    try testing.expectEqual(@as(usize, 14), read.steps.len);

    const order = read.steps[2].action.request;
    try testing.expectEqualStrings("ann", order.who.text);
    try testing.expectEqual(http.Method.post, order.method);
    try testing.expectEqualStrings("create_order", order.expected.action.text);
    try testing.expectEqualStrings("card refused", try string_of(
        arena,
        read.steps[3].action.worker_end.ending.named.data.?,
        "reason",
    ));
    const cancel = read.steps[4].action.request;
    try testing.expect(cancel.body == null);
    try testing.expect(cancel.page[1].kind == .hides);
    try testing.expectEqualStrings("say \"Lamp\"", cancel.page[1].text);
    try testing.expectEqualStrings(
        "payment_failed",
        read.steps[6].action.worker_end.ending.timed_out.text,
    );
    try testing.expect(read.steps[3].action.worker_end.given == null);
    try testing.expectEqualStrings(
        "{\"amount\": 3998, \"key\": \"$order\"}",
        read.steps[5].action.worker_end.given.?.text,
    );
    try testing.expectEqualStrings("{}", read.steps[6].action.worker_end.given.?.text);
    try testing.expectEqual(@as(u32, 600), read.steps[9].action.after.seconds());
    const photo = read.steps[10].action.packs;
    try testing.expectEqualStrings("ann", photo.who.text);
    try testing.expectEqualStrings("photo", photo.name.text);
    try testing.expectEqual(.jpg, photo.extension);
    try testing.expectEqual(@as(u32, 48213), photo.size);
    try testing.expectEqual(.private, photo.access);
    try testing.expectEqual(.public, read.steps[11].action.packs.access);
    const late = read.steps[13].action.runs_late;
    try testing.expectEqualStrings("end_overdue", late.cron.text);
    try testing.expectEqualStrings("20s", late.time.text);
    try testing.expectEqual(@as(u32, 20), late.late.seconds());
    const values = read.steps[12].action.expect.rows[0].values;
    try testing.expectEqualStrings("a, b", values[2].text);
    try testing.expectEqual(@as(i64, 5), values[3].integer);
    const second = read.steps[12].action.expect.rows[1].values;
    try testing.expect(second[1] == .null);
    try testing.expectEqual(@as(f64, 5), second[3].real);

    // Printed as it was written, but for the empty lines between steps.
    var printed: std.ArrayListUnmanaged(u8) = .empty;
    try write(printed.writer(arena), &read);
    const size = std.mem.replacementSize(u8, test_text, "\n\n", "\n");
    const compact = try arena.alloc(u8, size);
    _ = std.mem.replace(u8, test_text, "\n\n", "\n", compact);
    const first = "test: the stock is back after a cancel\n";
    try testing.expectEqualStrings(first, printed.items[0..first.len]);
    try testing.expectEqualStrings(compact[first.len..], printed.items[first.len + 1 ..]);
}

fn string_of(arena: std.mem.Allocator, object: Word, field: []const u8) ![]const u8 {
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, object.text, .{});
    return value.object.get(field).?.string;
}

/// `text`'s first mistake is `kind`, with `under` under its caret, and it
/// is the only one.
fn refused_expect(kind: check_refusal.Kind, under: []const u8, text: []const u8) !void {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    var refusals: Refusals = .{};
    const read = try parse(arena_instance.allocator(), text, &refusals);
    errdefer {
        const stderr = std.io.getStdErr().writer();
        stderr.print("for:\n{s}\n", .{text}) catch {};
        refusals.write(stderr, .{ .path = "a.test", .content = text }) catch {};
    }
    try testing.expect(read == null);
    try testing.expectEqual(@as(u32, 1), refusals.total);
    const refusal = refusals.items.get(0);
    try testing.expectEqual(kind, refusal.kind);
    try testing.expectEqualStrings(under, refusal.span.text(text));
}

const test_page_text =
    \\test: the button tries the payment again
    \\ann opens /orders/$order
    \\    -> get_order ok
    \\    shows "payment: declined"
    \\ann clicks "Try the payment again"
    \\    -> retry_payment ok
    \\    -> get_order ok
    \\    hides "Try the payment again"
    \\ann clicks "Details" in #order-$order
    \\    -> nothing
    \\ann types "say \"lamp\"" in "Search"
    \\ann types "$name" in "Name" in #add
    \\    -> find ok
    \\ann types "" in "Note"
    \\    -> nothing
    \\bob sees
    \\    shows "inv: 3"
    \\
;

test "parse: the steps on a page, and their printing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const read = try test_parse(arena, test_page_text);
    try testing.expectEqual(@as(usize, 7), read.steps.len);
    try testing.expect(read.steps[0].action.request.opens);
    try testing.expectEqual(http.Method.get, read.steps[0].action.request.method);

    const retry = read.steps[1].action.page;
    try testing.expectEqualStrings("ann", retry.who.text);
    try testing.expectEqualStrings("Try the payment again", retry.act.clicks.text);
    try testing.expectEqual(@as(usize, 2), retry.expected.len);
    try testing.expectEqualStrings("get_order", retry.expected[1].action.text);
    try testing.expect(retry.nothing == null);
    try testing.expect(retry.in == null);
    try testing.expect(retry.page[0].kind == .hides);

    const details = read.steps[2].action.page;
    try testing.expectEqualStrings("order-$order", details.in.?.text);
    try testing.expectEqual(@as(usize, 0), details.expected.len);
    try testing.expectEqualStrings("nothing", details.nothing.?.text);

    const search = read.steps[3].action.page;
    try testing.expectEqualStrings("say \"lamp\"", search.act.types.text.text);
    try testing.expectEqualStrings("Search", search.act.types.control.text);
    try testing.expect(PageStep.name_typed(search.act.types.text.text) == null);
    // Nothing under it: a text typed sends nothing, unless the test says.
    try testing.expectEqual(@as(usize, 0), search.expected.len);
    try testing.expect(search.nothing == null);

    const named = read.steps[4].action.page;
    try testing.expectEqualStrings("name", PageStep.name_typed(named.act.types.text.text).?);
    try testing.expectEqualStrings("add", named.in.?.text);
    try testing.expectEqualStrings("", read.steps[5].action.page.act.types.text.text);
    try testing.expect(read.steps[6].action.page.act == .sees);
    try testing.expect(read.steps[6].action.page.in == null);

    var printed: std.ArrayListUnmanaged(u8) = .empty;
    try write(printed.writer(arena), &read);
    const first = "test: the button tries the payment again\n";
    try testing.expectEqualStrings(first, printed.items[0..first.len]);
    try testing.expectEqualStrings(test_page_text[first.len..], printed.items[first.len + 1 ..]);
}

const test_has_text =
    \\test: a paid booking has a receipt
    \\ann opens /bookings/$a
    \\    -> get_booking ok
    \\    shows button:disabled "Pay"
    \\    shows #booking "Cancelled"
    \\    shows a[href="/bookings/$a/receipt"]
    \\    shows #email[aria-invalid="true"]
    \\    hides #cancel
    \\    shows 3 #rooms li
    \\    shows "Cancelled"
    \\ann POST /bookings/$a/pay
    \\    -> pay_booking ok
    \\    hides button:disabled "say \"Pay\""
    \\    shows 2 #rooms li "free"
    \\
;

test "parse: a line that looks for an element, and its printing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const read = try test_parse(arena, test_has_text);
    const opened = read.steps[0].action.request.page;
    try testing.expectEqual(@as(usize, 7), opened.len);
    try testing.expectEqualStrings("button:disabled", opened[0].has.?.selector.text);
    try testing.expectEqualStrings("Pay", opened[0].text);
    try testing.expectEqualStrings("\"Pay\"", opened[0].has.?.text_source.?.text);
    const receipt = "a[href=\"/bookings/$a/receipt\"]";
    try testing.expectEqualStrings(receipt, opened[2].has.?.selector.text);
    try testing.expectEqualStrings("", opened[2].text);
    try testing.expect(opened[2].has.?.text_source == null);
    try testing.expect(opened[4].kind == .hides);
    try testing.expectEqual(@as(?u32, 3), opened[5].has.?.count);
    try testing.expectEqualStrings("3", opened[5].has.?.count_source.?.text);
    try testing.expectEqualStrings("#rooms li", opened[5].has.?.selector.text);
    // A text alone is what it was.
    try testing.expect(opened[6].has == null);
    try testing.expectEqualStrings("\"Cancelled\"", opened[6].source.text);
    for (opened) |line| {
        const at = test_has_text[line.source.at..line.source.end()];
        try testing.expectEqualStrings(line.source.text, at);
    }
    const paid = read.steps[1].action.request.page;
    try testing.expectEqualStrings("say \"Pay\"", paid[0].text);
    try testing.expectEqual(@as(?u32, 2), paid[1].has.?.count);
    try testing.expectEqualStrings("free", paid[1].text);

    var printed: std.ArrayListUnmanaged(u8) = .empty;
    try write(printed.writer(arena), &read);
    const first = "test: a paid booking has a receipt\n";
    try testing.expectEqualStrings(first, printed.items[0..first.len]);
    try testing.expectEqualStrings(test_has_text[first.len..], printed.items[first.len + 1 ..]);

    // Two tests are the same when their lines look for the same: the
    // selector, the count and the text.
    const start = "test: a\nann GET /a\n    -> a ok\n    ";
    const one = try test_parse(arena, start ++ "shows 2 #rooms li \"free\"\n");
    const again = try test_parse(arena, start ++ "shows 2 #rooms li \"free\"\n");
    try testing.expect(equal(&one, &again));
    for ([_][]const u8{
        "shows 2 #room li \"free\"\n", "shows 3 #rooms li \"free\"\n",
        "shows #rooms li \"free\"\n",  "shows 2 #rooms li \"fre\"\n",
        "shows 2 #rooms li\n",         "hides #rooms li \"free\"\n",
        "shows \"free\"\n",
    }) |other| {
        const text = try std.mem.concat(arena, u8, &.{ start, other });
        const read_other = try test_parse(arena, text);
        try testing.expect(!equal(&one, &read_other));
        try testing.expect(!equal(&read_other, &one));
    }

    // A list's values are filled in where a step sends them, and a
    // selector is sent nowhere.
    const list = "steps: a\nthey GET /a/$a\n    -> get ok\n    ";
    var refusals: Refusals = .{};
    try testing.expect(try parse_list(arena, list ++ "shows #row-$a\n", &refusals) == null);
    try testing.expectEqual(check_refusal.Kind.page_has_form, refusals.items.get(0).kind);
    refusals = .{};
    try testing.expect(try parse_list(arena, list ++ "shows #row \"$a\"\n", &refusals) != null);
}

test "parse: a step on a page that is not the format is refused, at its place" {
    const cases = [_]struct { check_refusal.Kind, []const u8, []const u8 }{
        .{ .page_step_form, "{}", "test: a\nann opens /a {}\n    -> a ok" },
        .{ .path_form, "opens", "test: a\nann opens" },
        .{ .answer_missing, "ann opens /a", "test: a\nann opens /a" },
        .{ .page_step_form, "now", "test: a\nann sees now" },
        .{ .page_step_form, "clicks", "test: a\nann clicks\n    -> nothing" },
        .{ .page_step_form, "Pay", "test: a\nann clicks Pay\n    -> nothing" },
        .{ .page_step_form, "\"\"", "test: a\nann clicks \"\"\n    -> nothing" },
        .{ .page_step_form, "\"Pay", "test: a\nann clicks \"Pay\n    -> nothing" },
        .{ .page_step_form, "\"x\"", "test: a\nann types \"x\"" },
        .{ .page_step_form, "on \"Name\"", "test: a\nann types \"x\" on \"Name\"" },
        .{ .page_step_form, "\"\"", "test: a\nann types \"x\" in \"\"" },
        .{ .page_step_form, "in .cart", "test: a\nann clicks \"Pay\" in .cart\n  -> nothing" },
        .{ .page_step_form, "#cart", "test: a\nann clicks \"Pay\" #cart\n  -> nothing" },
        .{ .answer_missing, "ann clicks \"Pay\"", "test: a\nann clicks \"Pay\"" },
        .{ .limit, "\"" ++ "n" ** 1023 ++ "\"", "test: a\nann clicks \"" ++ "n" ** 1023 ++
            "\"\n  -> nothing" },
    };
    for (cases) |case| try refused_expect(case[0], case[1], case[2]);
}

test "parse: a line that is no step is told what is missing" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var refusals: Refusals = .{};
    var parser: Parser = .{
        .arena = arena_state.allocator(),
        .refusals = &refusals,
        .kind = .written,
    };
    for ([_][2][]const u8{
        .{ "// a note", "a test has no comments" },
        .{ "# a note", "a test has no comments" },
        .{ "POST /items {}", "who asks?" },
        .{ "GET /", "who asks?" },
        .{ "ann post /items {}", "a method is in capitals" },
        .{ "send_mail ends mail_sent", "which run of the worker?" },
        .{ "wait 5m", "`after 5m`" },
        .{ "retry", help_steps },
        .{ "tidy up", help_steps },
    }) |case| {
        const help = try step_help(&parser, .{ .text = case[0] });
        try testing.expect(std.mem.startsWith(u8, help, case[1]) or
            std.mem.indexOf(u8, help, case[1]) != null);
    }
}

test "parse: what is not the format is refused, at its place" {
    const cases = [_]struct { check_refusal.Kind, []const u8, []const u8 }{
        // Of the file.
        .{ .name_missing, "", "" },
        .{ .name_missing, "test:", "test:" },
        .{ .name_missing, "ann GET /", "ann GET /\n    -> root ok" },
        .{ .steps_missing, "a", "test: a\n\n" },
        .{ .character, "\x07", "test: a\x07" },
        .{ .character, "\xff", "test: \xff" },
        .{ .limit, "n" ** 129, "test: " ++ "n" ** 129 ++ "\nafter 1s" },
        // Of where it begins.
        .{ .from_form, "from", "test: a\nfrom\nat 2026-02-01 10:00" },
        .{ .from_form, "january.sql", "test: a\nfrom january.sql\nat 2026-02-01 10:00" },
        .{ .from_form, "kept/january.sql", "test: a\nfrom kept/january.sql\nafter 1s" },
        .{ .from_form, "kept/0000_a.sql", "test: a\nfrom kept/0000_a.sql\nafter 1s" },
        .{ .from_form, "kept/0001_A.sql", "test: a\nfrom kept/0001_A.sql\nafter 1s" },
        .{ .from_form, "kept/0001_a.txt", "test: a\nfrom kept/0001_a.txt\nafter 1s" },
        .{ .from_form, "tests/kept/0001_a.sql", "test: a\nfrom tests/kept/0001_a.sql\nafter 1s" },
        .{ .from_form, "kept/../0001_a.sql", "test: a\nfrom kept/../0001_a.sql\nafter 1s" },
        .{ .from_form, "and more", "test: a\nfrom kept/0001_a.sql and more\nafter 1s" },
        .{ .from_place, "from kept/0002_b.sql", "test: a\nfrom kept/0001_a.sql\n" ++
            "from kept/0002_b.sql\nat 2026-02-01 10:00" },
        .{ .from_place, "from kept/0001_a.sql", "test: a\nat 2026-02-01 10:00\n" ++
            "from kept/0001_a.sql" },
        .{ .from_place, "from kept/0001_a.sql", "test: a\nann GET /\n    -> root ok\n" ++
            "from kept/0001_a.sql\nat 2026-02-01 10:00" },
        .{ .from_at, "kept/0001_a.sql", "test: a\nfrom kept/0001_a.sql\nafter 1s" },
        .{ .from_at, "kept/0001_a.sql", "test: a\nfrom kept/0001_a.sql\nann GET /\n" ++
            "    -> root ok\nat 2026-02-01 10:00" },
        .{ .expectation_place, "->", "test: a\nfrom kept/0001_a.sql\n    -> root ok\n" ++
            "at 2026-02-01 10:00" },
        // Of a step.
        .{ .name_repeated, "test: b", "test: a\nafter 1s\ntest: b" },
        .{ .step_unknown, "retry", "test: a\nretry" },
        .{ .step_unknown, "if paid then", "test: a\nif paid then" },
        .{ .step_unknown, "# a note", "test: a\n# a note" },
        .{ .name_form, "Ann", "test: a\nAnn GET /\n    -> root ok" },
        .{ .name_form, "let2$", "test: a\nlet2$ GET /\n    -> root ok" },
        .{ .method_unknown, "PATCH", "test: a\nann PATCH /\n    -> root ok" },
        .{ .path_form, "GET", "test: a\nann GET" },
        .{ .path_form, "orders", "test: a\nann GET orders\n    -> root ok" },
        .{ .path_form, "\"", "test: a\nann GET /a\"b\n    -> root ok" },
        .{ .path_form, "%", "test: a\nann GET /100%\n    -> root ok" },
        .{ .path_form, "$", "test: a\nann GET /$/1\n    -> root ok" },
        .{ .body_form, "1", "test: a\nann POST / {\"a\": 1\n    -> root ok" },
        .{ .body_form, "[1]", "test: a\nann POST / [1]\n    -> root ok" },
        .{ .body_form, "{}", "test: a\nann GET / {}\n    -> root ok" },
        .{ .ending_form, "end", "test: a\npay $o end threw\n    -> root ok" },
        .{ .ending_form, "ends", "test: a\npay $o ends\n    -> root ok" },
        .{ .name_form, "$O", "test: a\npay $O ends threw\n    -> root ok" },
        .{ .sql_form, "expect", "test: a\nexpect\n    -> 1" },
        .{ .sql_form, "DELETE FROM a", "test: a\nexpect DELETE FROM a\n    -> 1" },
        .{ .sql_form, "SELECTED", "test: a\nexpect SELECTED\n    -> 1" },
        .{ .let_form, "SELECT", "test: a\nlet code SELECT 1" },
        .{ .name_form, "$code", "test: a\nlet $code = SELECT 1" },
        .{ .time_form, "10:00", "test: a\nat 10:00" },
        .{ .time_form, "2026-02-29 10:00", "test: a\nat 2026-02-29 10:00" },
        .{ .time_form, "1999-12-31 10:00", "test: a\nat 1999-12-31 10:00" },
        .{ .time_form, "10m 1s", "test: a\nafter 10m 1s" },
        .{ .time_form, "0m", "test: a\nafter 0m" },
        .{ .time_form, "1d", "test: a\nafter 1d" },
        .{ .limit, "8785h", "test: a\nafter 8785h" },
        .{ .limit, "9999999999s", "test: a\nafter 9999999999s" },
        .{ .time_form, "runs", "test: a\ntidy runs" },
        .{ .time_form, "late", "test: a\ntidy runs late" },
        .{ .time_form, "20", "test: a\ntidy runs 20 late" },
        .{ .time_form, "0s", "test: a\ntidy runs 0s late" },
        .{ .time_form, "20s", "test: a\ntidy runs 20s" },
        .{ .time_form, "later", "test: a\ntidy runs 20s later" },
        .{ .time_form, "again", "test: a\ntidy runs 20s late again" },
        .{ .name_form, "Tidy", "test: a\nTidy runs 20s late" },
        .{ .limit, "25h", "test: a\ntidy runs 25h late" },
        .{ .limit, "9999999999s", "test: a\ntidy runs 9999999999s late" },
        .{ .expectation_place, "->", "test: a\ntidy runs 20s late\n    -> ok" },
        // Of what a worker was given.
        .{ .expectation_place, "given", "test: a\ngiven {}" },
        .{ .expectation_place, "given", "test: a\n    given {}" },
        .{ .expectation_place, "given", "test: a\nann GET /\n  given {}\n  -> root ok" },
        .{ .expectation_place, "given", "test: a\nann POST / {}\n  given {}\n  -> root ok" },
        .{ .expectation_place, "given", "test: a\nexpect SELECT 1\n  given {}\n  -> 1" },
        .{ .expectation_place, "given", "test: a\nlet a = SELECT 1\n  given {}" },
        .{ .expectation_place, "given", "test: a\nafter 1s\n  given {}" },
        .{ .expectation_place, "given", "test: a\nat 2026-12-26 10:00\n  given {}" },
        .{ .expectation_place, "given", "test: a\npay $o ends paid\n  -> ok\n  given {}" },
        .{ .given_form, "given", "test: a\npay $o ends paid\n  given {}\n  given {}\n  -> ok" },
        .{ .given_form, "given", "test: a\npay $o ends threw\n  given\n  -> failed ok" },
        .{ .given_form, "[1]", "test: a\npay $o ends paid\n  given [1]\n  -> ok" },
        .{ .given_form, "{}", "test: a\npay $o ends paid\n  given {} {}\n  -> ok" },
        .{ .given_form, "a", "test: a\npay $o ends paid\n  given {a: 1}\n  -> ok" },
        .{
            .given_form,
            "{\"a\": {\"b\": 1, \"\\u0062\": 2}}",
            "test: a\npay $o ends paid\n  given {\"a\": {\"b\": 1, \"\\u0062\": 2}}\n  -> ok",
        },
        .{
            .given_form,
            "{\"a\": \"\\ud800\"}",
            "test: a\npay $o ends paid\n  given {\"a\": \"\\ud800\"}\n  -> ok",
        },
        // Optional, and the `->` is not.
        .{ .answer_missing, "pay $o ends paid", "test: a\npay $o ends paid\n  given {}" },
        // Of what is expected.
        .{ .expectation_place, "->", "test: a\n-> root ok" },
        .{ .expectation_place, "->", "test: a\n    -> root ok" },
        .{ .expectation_place, "->", "test: a\nafter 1s\n    -> 1" },
        // With nothing after it: the fuzzer's find.
        .{ .expectation_place, "->", "test: a\nafter 1s\n    ->" },
        .{ .expectation_place, "->", "test: a\nat 2026-12-26 10:00\n    ->" },
        .{ .expectation_place, "->", "test: a\nlet a = SELECT 1\n    ->" },
        .{ .answer_form, "->", "test: a\nexpect SELECT 1\n    ->" },
        .{ .expectation_place, "ann", "test: a\nafter 1s\n  ann GET /" },
        .{ .expectation_place, "shows", "test: a\nexpect SELECT 1\n  -> 1\n  shows \"1\"" },
        .{ .answer_missing, "ann GET /", "test: a\nann GET /\n    shows \"a\"" },
        .{ .answer_missing, "expect SELECT 1", "test: a\nexpect SELECT 1\n\nafter 1s" },
        .{ .answer_form, "root", "test: a\nann GET /\n    -> root" },
        .{ .answer_form, "root ok ok", "test: a\nann GET /\n    -> root ok ok" },
        .{ .answer_form, "root ok", "test: a\nann GET /\n    -> root ok\n    -> root ok" },
        .{ .answer_form, "paid ok", "test: a\npay $o ends paid\n    -> paid ok" },
        .{ .answer_form, "ok", "test: a\npay $o ends threw\n    -> ok" },
        .{ .page_text_form, "\"Lamp", "test: a\nann GET /\n  -> root ok\n  shows \"Lamp" },
        .{ .page_has_form, "'", "test: a\nann GET /\n  -> root ok\n  shows 'Lamp'" },
        .{ .page_has_form, "2", "test: a\nann GET /\n  -> root ok\n  hides 2 li" },
        .{ .page_selector_refused, ":hover", "test: a\nann GET /\n  -> root ok\n  shows a:hover" },
        .{ .page_text_form, "Lamp", "test: a\nann GET /\n  -> root ok\n  shows Lamp" },
        .{ .page_text_form, "Lamp is", "test: a\nann GET /\n  -> root ok\n  hides Lamp is" },
        .{ .page_selector_refused, "[hidden]", "test: a\nann GET /\n  -> a ok\n  shows [hidden]" },
        .{ .page_selector_refused, "$a", "test: a\nann GET /\n  -> root ok\n  shows p $a" },
        .{ .page_text_form, "\" \"", "test: a\nann GET /\n  -> root ok\n  hides \" \"" },
        .{ .page_text_form, "\"a\" b", "test: a\nann GET /\n  -> root ok\n  hides \"a\" b" },
        .{ .value_form, "$lamp", "test: a\nexpect SELECT 1\n    -> $lamp" },
        .{ .value_form, "true", "test: a\nexpect SELECT 1\n    -> 1, true" },
        .{ .value_form, "", "test: a\nexpect SELECT 1\n    -> 1," },
        .{ .value_form, "2026-12-26", "test: a\nexpect SELECT 1\n    -> 2026-12-26" },
        .{ .value_form, "9223372036854775808", "test: a\nexpect SELECT 1\n" ++
            "    -> 9223372036854775808" },
        .{ .value_form, "1e999", "test: a\nexpect SELECT 1\n    -> 1e999" },
        // Of the line that plays a list.
        .{ .name_missing, "steps: a", "steps: a\nafter 1s" },
        .{ .they_unknown, "they", "test: a\nthey GET /\n    -> root ok" },
        .{ .they_unknown, "they", "test: a\nthey plays sign_in" },
        .{ .name_form, "plays", "test: a\nplays GET /\n    -> root ok" },
        .{ .name_form, "Ann", "test: a\nAnn plays sign_in" },
        .{ .plays_form, "plays", "test: a\nann plays" },
        .{ .plays_form, "sign_in.steps", "test: a\nann plays sign_in.steps" },
        .{ .plays_form, "with", "test: a\nann plays sign_in with" },
        .{ .plays_form, "[1]", "test: a\nann plays sign_in [1]" },
        .{ .plays_form, "a", "test: a\nann plays b {\"a\": 1, \"a\": 2}" },
        .{ .plays_form, "true", "test: a\nann plays b {\"a\": true}" },
        .{ .plays_form, "null", "test: a\nann plays b {\"a\": null}" },
        .{ .plays_form, "{", "test: a\nann plays b {\"a\": {}}" },
        .{ .plays_form, "9223372036854775808", "test: a\n" ++
            "ann plays b {\"a\" : 9223372036854775808 }" },
        .{ .plays_form, "\"\\ud800\"", "test: a\nann plays b {\"a\": \"\\ud800\"}" },
        .{ .expectation_place, "->", "test: a\nann plays b\n    -> root ok" },
        .{ .expectation_place, "shows", "test: a\nann plays b\n    shows \"a\"" },
        .{ .expectation_place, "given", "test: a\nann plays b\n    given {}" },
        // Of a file: who may see it is always said.
        .{ .packs_access, "ann packs $a jpg 1", "test: a\nann packs $a jpg 1" },
        .{ .packs_access, "secret", "test: a\nann packs $a jpg 1 secret" },
        .{ .packs_access, "Private", "test: a\nann packs $a jpg 1 Private" },
        .{ .packs_form, "packs", "test: a\nann packs" },
        .{ .packs_form, "photo", "test: a\nann packs photo jpg 1 public" },
        .{ .packs_form, "$", "test: a\nann packs $ jpg 1 public" },
        .{ .packs_form, "ann packs $a", "test: a\nann packs $a" },
        .{ .packs_form, "ann packs $a jpg", "test: a\nann packs $a jpg" },
        .{ .packs_form, "html", "test: a\nann packs $a html 1 public" },
        .{ .packs_form, "private", "test: a\nann packs $a jpg private" },
        .{ .packs_form, "-1", "test: a\nann packs $a jpg -1 public" },
        .{ .packs_form, "x", "test: a\nann packs $a jpg 1 public x" },
        .{ .limit, "16777217", "test: a\nann packs $a jpg 16777217 public" },
        .{ .limit, "9" ** 30, "test: a\nann packs $a jpg " ++ "9" ** 30 ++ " public" },
        .{ .expectation_place, "->", "test: a\nann packs $a jpg 1 public\n    -> ok" },
        .{ .expectation_place, "shows", "test: a\nann packs $a jpg 1 public\n  shows \"a\"" },
        .{ .they_unknown, "they", "test: a\nthey packs $a jpg 1 public" },
        .{ .name_form, "packs", "test: a\npacks GET /\n    -> root ok" },
    };
    for (cases) |case| try refused_expect(case[0], case[1], case[2]);
}

test "parse: a test that begins from kept rows, and its printing" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const text = "test: a booking made in January keeps January's terms\n\n" ++
        "from kept/0001_january.sql\nat 2026-02-28 12:00\nann GET /bookings/$early\n" ++
        "    -> show_booking ok\n";
    const read = try test_parse(arena, text);
    try testing.expectEqualStrings("kept/0001_january.sql", read.from.?.text);
    const from = read.from.?;
    try testing.expectEqualStrings("kept/0001_january.sql", text[from.at..from.end()]);
    try testing.expectEqual(@as(u16, 1), kept_number(read.from.?.text));
    try testing.expectEqual(@as(usize, 2), read.steps.len);
    try testing.expect(read.steps[0].action == .at);
    var printed: std.ArrayListUnmanaged(u8) = .empty;
    try write(printed.writer(arena), &read);
    try testing.expectEqualStrings(text, printed.items);

    // Empty lines about it, and spaces, are passed over; another file is
    // another test, and none is another.
    const spaced = try test_parse(arena, "test: a booking made in January keeps January's " ++
        "terms\nfrom   kept/0001_january.sql  \n\nat 2026-02-28 12:00\n" ++
        "ann GET /bookings/$early\n    -> show_booking ok\n");
    try testing.expect(equal(&read, &spaced));
    var other = read;
    other.from = .{ .text = "kept/0002_january.sql" };
    try testing.expect(!equal(&read, &other));
    other.from = null;
    try testing.expect(!equal(&read, &other));
    try testing.expect((try test_parse(arena, test_text)).from == null);

    // A list begins from nothing: the test that plays it says.
    var refusals: Refusals = .{};
    const list = "steps: sign in\nfrom kept/0001_january.sql\nthey GET /\n    -> root ok\n";
    try testing.expect(try parse_list(arena, list, &refusals) == null);
    try testing.expectEqual(@as(u32, 1), refusals.total);
    try testing.expectEqual(.from_place, refusals.items.get(0).kind);
}

test "parse_list: a list is a person's steps, and no test" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const text =
        \\steps: ask for a code, and give it back
        \\
        \\they POST /login/request {"email": "$email"}
        \\    -> request_login_code ok
        \\    shows "Look"
        \\send_mail $ask ends mail_sent {}
        \\    -> ok
        \\let code = SELECT code FROM login_codes WHERE email = $email
        \\after 1s
        \\they packs $photo png 7 public
        \\
    ;
    var refusals: Refusals = .{};
    const read = (try parse_list(arena, text, &refusals)).?;
    try testing.expectEqualStrings("ask for a code, and give it back", read.name.text);
    var printed: std.ArrayListUnmanaged(u8) = .empty;
    try write_list(printed.writer(arena), &read);
    try testing.expectEqualStrings(text, printed.items);

    for ([_]struct { check_refusal.Kind, []const u8, []const u8 }{
        .{ .list_name_missing, "", "" },
        .{ .list_name_missing, "test: a", "test: a\nafter 1s" },
        .{ .list_name_missing, "steps:", "steps:\nafter 1s" },
        .{ .list_steps_missing, "a", "steps: a\n" },
        .{ .list_person, "ann", "steps: a\nann GET /\n    -> root ok" },
        .{ .name_form, "They", "steps: a\nThey GET /\n    -> root ok" },
        .{ .list_person, "ann", "steps: a\nann packs $a jpg 1 public" },
        .{ .packs_access, "they packs $a jpg 1", "steps: a\nthey packs $a jpg 1" },
        .{ .list_plays, "plays", "steps: a\nthey plays sign_in" },
        .{ .list_plays, "plays", "steps: a\nann plays sign_in {}" },
        // What it does not say, it is asked for, as a test is.
        .{ .answer_missing, "they GET /", "steps: a\nthey GET /\nafter 1s" },
        .{ .answer_form, "root", "steps: a\nthey GET /\n    -> root" },
        .{ .sql_form, "UPDATE a SET b = 1", "steps: a\nexpect UPDATE a SET b = 1\n    -> 1" },
        .{ .step_unknown, "if paid", "steps: a\nif paid" },
        .{ .step_unknown, "repeat 3 times", "steps: a\nrepeat 3 times" },
    }) |case| {
        var found: Refusals = .{};
        try testing.expect(try parse_list(arena, case[2], &found) == null);
        try testing.expectEqual(@as(u32, 1), found.total);
        try testing.expectEqual(case[0], found.items.get(0).kind);
        try testing.expectEqualStrings(case[1], found.items.get(0).span.text(case[2]));
    }
}

test "parse_repl: a step may leave out what it expects, and all else is a test's" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const steps =
        \\ann POST /items/$lamp {"name": "Lamp"}
        \\ann GET /
        \\    shows "Lamp"
        \\ann GET /
        \\    -> list_items ok
        \\send_mail $lamp ends mail_sent {}
        \\send_mail $lamp ends timed out
        \\    given {}
        \\expect SELECT name FROM items
        \\expect SELECT name FROM items
        \\    -> Lamp
        \\let name = SELECT name FROM items
        \\after 1s
        \\
    ;
    const said = [_]bool{ false, false, true, false, false, false, true, true, true };
    for ([_]bool{ false, true }) |named| {
        const text = if (named) "test: a name\n\n" ++ steps else steps;
        var refusals: Refusals = .{};
        const read = (try parse_repl(arena, text, named, &refusals)).?;
        try testing.expectEqual(@as(u32, 0), refusals.total);
        try testing.expectEqualStrings(if (named) "a name" else "", read.name.text);
        try testing.expectEqual(said.len, read.steps.len);
        for (read.steps, said) |*step, step_said| {
            try testing.expectEqual(step_said, step.answer == .said);
        }
        // What is not written is no word, and what is written under such
        // a step is kept.
        try testing.expectEqualStrings("", read.steps[0].action.request.expected.action.text);
        try testing.expectEqual(@as(usize, 1), read.steps[1].action.request.page.len);
        try testing.expectEqualStrings("list_items", read.steps[2].action.request.expected.action
            .text);
        try testing.expectEqualStrings("", read.steps[3].action.worker_end.status.text);
        try testing.expectEqualStrings("{}", read.steps[4].action.worker_end.given.?.text);
        try testing.expectEqual(@as(usize, 0), read.steps[5].action.expect.rows.len);
        try testing.expectEqual(@as(usize, 1), read.steps[6].action.expect.rows.len);
        // A test's file with a step that says nothing is refused as ever.
        var found: Refusals = .{};
        try testing.expect(try parse(arena, "test: a name\n\n" ++ steps, &found) == null);
        try testing.expectEqual(@as(u32, 5), found.total);
        try testing.expectEqual(check_refusal.Kind.answer_missing, found.items.get(0).kind);
    }

    // No step at all is `repl`, and not a test.
    const empty = [_]struct { bool, []const u8 }{
        .{ false, "" },
        .{ false, "\n\n" },
        .{ true, "test: a\n" },
    };
    for (empty) |case| {
        var refusals: Refusals = .{};
        const read = (try parse_repl(arena, case[1], case[0], &refusals)).?;
        try testing.expectEqual(@as(usize, 0), read.steps.len);
    }

    for ([_]struct { bool, check_refusal.Kind, []const u8, []const u8 }{
        // Steps are sent, and no test's name with them.
        .{ false, .name_repeated, "test: a", "test: a\nann GET /" },
        .{ true, .name_missing, "ann GET /", "ann GET /" },
        .{ true, .name_repeated, "test: b", "test: a\ntest: b" },
        // What is written is held to the format.
        .{ false, .answer_form, "root", "ann GET /\n    -> root" },
        .{ false, .step_unknown, "what is this", "ann GET /\nwhat is this" },
        .{ false, .expectation_place, "1", "expect SELECT 1\n    1" },
        .{ false, .time_form, "2 days", "after 2 days" },
    }) |case| {
        var found: Refusals = .{};
        try testing.expect(try parse_repl(arena, case[3], case[0], &found) == null);
        try testing.expectEqual(@as(u32, 1), found.total);
        try testing.expectEqual(case[1], found.items.get(0).kind);
        try testing.expectEqualStrings(case[2], found.items.get(0).span.text(case[3]));
    }
}

test "parse: a row's value that is none is told how it is written" {
    for ([_][2][]const u8{
        .{ "NULL", "SQLite's NULL is written `null`" },
        .{ "True", "true and false are 1 and 0" },
        .{ "2026-12-26", "a date or a time kept as text" },
        .{ "2026-12-26 10:00", "a date or a time kept as text" },
        .{ "10:30", "a date or a time kept as text" },
        .{ "$19.99", "an amount is the number the column holds" },
        .{ "5 €", "an amount is the number the column holds" },
        .{ "$lamp", "a value is a number, null," },
        .{ "", "a value is a number, null," },
        .{ "1e999", "a value is a number, null," },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_instance.deinit();

        const arena = arena_instance.allocator();
        var refusals: Refusals = .{};
        const text = try std.mem.concat(arena, u8, &.{
            "test: a\nexpect SELECT 1, 2\n    -> 1, ", case[0],
        });
        try testing.expectEqual(null, try parse(arena, text, &refusals));
        const refusal = refusals.items.get(0);
        try testing.expectEqual(.value_form, refusal.kind);
        try testing.expect(std.mem.startsWith(u8, refusal.help, case[1]));
    }
}

test "parse: the values a line gives a list" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const read = try test_parse(arena, "test: a\nann plays b\n" ++
        "bob plays sign_in { \"a\" :\t\"x\\u0041, }\" , \"b\":-1.5e3,\"c\": \"$lamp\", " ++
        "\"d\": \"$5\" }\nann plays b {}");
    try testing.expectEqual(@as(usize, 0), read.steps[0].action.plays.values.len);
    try testing.expect(read.steps[0].action.plays.data == null);
    const plays = &read.steps[1].action.plays;
    try testing.expectEqualStrings("bob", plays.who.text);
    try testing.expectEqualStrings("sign_in", plays.list.text);
    try testing.expectEqual(@as(usize, 4), plays.values.len);
    try testing.expectEqualStrings("a", plays.values[0].name.text);
    try testing.expectEqualStrings("xA, }", plays.values[0].value.text);
    try testing.expectEqualStrings("-1.5e3", plays.values[1].value.number);
    try testing.expectEqualStrings("lamp", plays.values[2].value.name);
    try testing.expectEqualStrings("$5", plays.values[3].value.text);

    // The values at their limit, and one byte over it.
    const line = "test: a\nann plays b ";
    const values = "{\"a\": \"" ++ "x" ** (play_values_size_max - 9) ++ "\"}";
    comptime assert(values.len == play_values_size_max);
    _ = try test_parse(arena, line ++ values);
    const over = values[0 .. values.len - 1] ++ " }";
    try refused_expect(.limit, over, line ++ over);
}

test "parse: a file with nobody said to see it is told both words, and what each means" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const text = "test: a\nann packs $photo jpg 48213";
    var refusals: Refusals = .{};
    try testing.expect(try parse(arena, text, &refusals) == null);
    var written: std.ArrayListUnmanaged(u8) = .empty;
    try refusals.write(written.writer(arena), .{ .path = "tests/a.test", .content = text });
    try testing.expectEqualStrings(
        \\error[packs_access]: a step adds a file and does not say who may see it
        \\ --> tests/a.test:2:1
        \\  |
        \\1 | test: a
        \\2 | ann packs $photo jpg 48213
        \\  | ^^^^^^^^^^^^^^^^^^^^^^^^^^ private or public?
        \\  |
        \\  = why: a page says it of each file, `{ public: false }` or `{ public: true }`, and
    ++ " nothing is taken for you: a file shown to too many people cannot be taken back\n" ++
        \\  = help: end the line with `private`, for a file that only an action of yours shows
    ++ " (`page.pack`), or `public`, for one that anybody who has its name may see: `ann packs " ++
        "$photo jpg 48213 private`. Write the one that the page's `pack` says. Most files are " ++
        "private; a product's photo is public\n\n", written.items);
}

test "parse: every mistake of a file is shown, one for each step" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    // The first step's expectations are not blamed for its method.
    const text =
        \\test: a
        \\ann FETCH /orders
        \\    -> list_orders ok
        \\    shows Lamp
        \\ann GET /orders
        \\after ten minutes
    ;
    var refusals: Refusals = .{};
    try testing.expect(try parse(arena_instance.allocator(), text, &refusals) == null);
    var written: std.ArrayListUnmanaged(u8) = .empty;
    defer written.deinit(testing.allocator);

    const file: @import("build_diagnostic.zig").File = .{ .path = "tests/a.test", .content = text };
    try refusals.write(written.writer(testing.allocator), file);
    try testing.expectEqualStrings(
        \\error[method_unknown]: a request's method is not one
        \\ --> tests/a.test:2:5
        \\  |
        \\1 | test: a
        \\2 | ann FETCH /orders
        \\  |     ^^^^^ not a method
        \\  |
        \\  = why: the server refuses every other method before it reaches an action
        \\  = help: a request is GET, POST, PUT or DELETE
        \\
        \\error[answer_missing]: a step does not say what is expected
        \\ --> tests/a.test:5:1
        \\  |
        \\4 |     shows Lamp
        \\5 | ann GET /orders
        \\  | ^^^^^^^^^^^^^^^ no `->` under it
        \\  |
        \\  = why: a step that fails without a word would leave the next ones to explain it
        \\  = help: write the action the path reaches and the status it answers: `-> create_order ok`
        \\
        \\error[time_form]: a step's time is not one
        \\ --> tests/a.test:6:7
        \\  |
        \\5 | ann GET /orders
        \\6 | after ten minutes
        \\  |       ^^^^^^^^^^^ not a length of time
        \\  |
        \\  = why: the clock stands still but for these steps, so their time is exact
        \\  = help: write one number and its unit: `after 30s`, `after 10m` or `after 24h`
        \\
        \\
    , written.items);
}

test "parse: at a limit, and one over it" {
    const step = "after 1s\n";
    const row = "    -> 1\n";
    const page = "    hides \"a\"\n";
    const get = "test: a\nann GET /\n    -> root ok\n";
    const expect = "test: a\nexpect SELECT 1\n";
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    _ = try test_parse(arena, "test: a\n" ++ step ** steps_max);
    try refused_expect(.limit, "after 1s", "test: a\n" ++ step ** (steps_max + 1));
    _ = try test_parse(arena, expect ++ row ** rows_max);
    try refused_expect(.limit, "1", expect ++ row ** (rows_max + 1));
    _ = try test_parse(arena, expect ++ "    -> 0" ++ ", 0" ** (columns_max - 1));
    try refused_expect(.limit, "0", expect ++ "    -> 0" ++ ", 0" ** columns_max);
    _ = try test_parse(arena, get ++ page ** page_lines_max);
    try refused_expect(.limit, "hides", get ++ page ** (page_lines_max + 1));
    _ = try test_parse(arena, "test: a\nafter 8784h\nafter 31622400s");
    _ = try test_parse(arena, "test: a\nann packs $a pdf 16777216 private");
    const given = "{\"a\": \"" ++ "x" ** (given_size_max - 9) ++ "\"}";
    comptime assert(given.len == given_size_max);
    const end = "test: a\npay $o ends paid\n    given ";
    _ = try test_parse(arena, end ++ given ++ "\n    -> ok");
    const given_over = given[0 .. given.len - 1] ++ " }";
    try refused_expect(.limit, given_over, end ++ given_over ++ "\n    -> ok");

    // More mistakes than are kept are counted.
    const text = "test: a\n" ++ "nothing\n" ** (check_refusal.refusals_max + 3);
    var refusals: Refusals = .{};
    try testing.expect(try parse(arena, text, &refusals) == null);
    try testing.expectEqual(@as(usize, check_refusal.refusals_max), refusals.items.count());
    var written: std.ArrayListUnmanaged(u8) = .empty;
    try refusals.write(written.writer(arena), .{ .path = "a.test", .content = text });
    try testing.expect(std.mem.endsWith(u8, written.items, "a.test: 3 more not shown\n\n"));
}

test "data_difference: the whole of it, each value as it is" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    for ([_][2][]const u8{
        .{ "{}", " { } " },
        // Fields in another order, at every depth.
        .{ "{\"a\": 1, \"b\": {\"c\": 2, \"d\": 3}}", "{\"b\":{\"d\":3,\"c\":2},\"a\":1}" },
        .{ "{\"a\": [{\"b\": 1, \"c\": null}]}", "{\"a\":[{\"c\":null,\"b\":1}]}" },
        // The same text and the same real, written otherwise.
        .{ "{\"a\": \"\u{e9}\", \"b\": 0.1}", "{\"a\":\"\\u00e9\",\"b\":1e-1}" },
        .{ "{\"a\": 1e21}", "{\"a\":1e+21}" },
        .{ "{\"a\": 12345678901234567000}", "{\"a\":12345678901234567000}" },
        // As the worker's JSON.parse reads it.
        .{ "{\"a\": 2}", "{\"a\":1,\"a\":2}" },
    }) |same| {
        try testing.expectEqual(null, try data_difference(arena, same[0], same[1]));
    }

    const Case = struct { []const u8, []const u8, @FieldType(Difference, "kind"), []const u8 };
    for ([_]Case{
        .{ "{\"a\": 1}", "{\"a\":2}", .value, "a" },
        .{ "{\"a\": 1}", "{\"a\":1,\"b\":2}", .extra, "b" },
        .{ "{\"a\": 1, \"b\": 2}", "{\"a\":1}", .missing, "b" },
        .{ "{}", "{\"a\":null}", .extra, "a" },
        .{ "{\"a\": null}", "{}", .missing, "a" },
        // Strictly, by type.
        .{ "{\"a\": 5}", "{\"a\":\"5\"}", .value, "a" },
        .{ "{\"a\": \"5\"}", "{\"a\":5}", .value, "a" },
        .{ "{\"a\": 5.0}", "{\"a\":5}", .value, "a" },
        .{ "{\"a\": 1}", "{\"a\":true}", .value, "a" },
        .{ "{\"a\": null}", "{\"a\":0}", .value, "a" },
        .{ "{\"a\": null}", "{\"a\":\"null\"}", .value, "a" },
        .{ "{\"a\": false}", "{\"a\":true}", .value, "a" },
        .{ "{\"a\": 0.1}", "{\"a\":0.2}", .value, "a" },
        .{ "{\"a\": \"b\"}", "{\"a\":\"B\"}", .value, "a" },
        .{ "{\"a\": 12345678901234567000}", "{\"a\":12345678901234568000}", .value, "a" },
        // An array's order, its length, and what is in it.
        .{ "{\"a\": [1, 2]}", "{\"a\":[2,1]}", .value, "a[0]" },
        .{ "{\"a\": [1]}", "{\"a\":[1,2]}", .value, "a" },
        .{ "{\"a\": [1, {\"b\": 2}]}", "{\"a\":[1,{\"b\":3}]}", .value, "a[1].b" },
        .{ "{\"a\": {\"b\": 2}}", "{\"a\":{\"b\":2,\"c\":3}}", .extra, "a.c" },
        .{ "{\"a\": {\"b\": 2, \"c\": 3}}", "{\"a\":{\"b\":2}}", .missing, "a.c" },
        // The nearest the top is the one said.
        .{ "{\"a\": {\"b\": 1}, \"c\": 1}", "{\"a\":{\"b\":2},\"c\":2}", .value, "c" },
        // Half a character, which a test cannot say.
        .{ "{\"a\": \"b\"}", "{\"a\":\"\\ud800\"}", .value, "" },
    }) |case| {
        errdefer std.debug.print("for: {s} and {s}\n", .{ case[0], case[1] });
        const difference = try data_difference(arena, case[0], case[1]) orelse
            return error.TestExpectedDifference;
        try testing.expectEqual(case[2], difference.kind);
        try testing.expectEqualStrings(case[3], difference.path);
    }

    // As deep as a dispatch can be.
    const deep = "{\"a\":" ++ "[" ** 2037 ++ "]" ** 2037 ++ "}";
    comptime assert(deep.len == given_size_max);
    try testing.expectEqual(null, try data_difference(arena, deep, deep));
}

test "minutes_of: against dates counted elsewhere" {
    // `date -u -d ... +%s`, over 60.
    try testing.expectEqual(@as(u32, 0), minutes_of(1970, 1, 1, 0, 0).?);
    try testing.expectEqual(@as(u32, 15_778_080), minutes_of(2000, 1, 1, 0, 0).?);
    try testing.expectEqual(@as(u32, 15_864_479), minutes_of(2000, 2, 29, 23, 59).?);
    try testing.expectEqual(@as(u32, 29_453_760), start_minutes);
    try testing.expectEqual(@as(u32, 29_971_320), minutes_of(2026, 12, 26, 10, 0).?);
    try testing.expectEqual(@as(u32, 4_223_371_679), minutes_max);
    try testing.expect(minutes_of(2100, 2, 29, 0, 0) == null);
    try testing.expect(minutes_of(2026, 4, 31, 0, 0) == null);
}
