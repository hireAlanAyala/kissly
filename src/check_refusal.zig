//! What `kissly check` says of a written test it does not run: the
//! mistakes in its text (`check_steps.zig`) and in what it asks of the
//! project (`check_before.zig`). They look as the build's errors do
//! (`build_diagnostic.zig`):
//!
//!     error[status_never]: the action never answers this status
//!       --> tests/cancel.test:12:21
//!        |
//!     11 | ann POST /orders/$order/cancel
//!     12 |     -> cancel_order cancelled
//!        |                     ^^^^^^^^^ `cancel_order` does not answer `cancelled`
//!        |
//!        = why: a test that expects what cannot be answered can only fail
//!        = help: its statuses: ok, not_found, order_not_pending
//!
//! A kind has a title and the reason for the rule. The label and the
//! help are written where the mistake is found: they name this
//! project's actions, statuses and paths.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const build_diagnostic = @import("build_diagnostic.zig");
const check_names = @import("check_names.zig");
const check_steps = @import("check_steps.zig");

/// The most mistakes of one file that are kept: the build's own number
/// for a whole project (`build_diagnostic.errors_max`). The rest are
/// counted.
pub const refusals_max = build_diagnostic.errors_max;

pub const Kind = enum {
    // The text.
    character,
    limit,
    name_missing,
    name_repeated,
    steps_missing,
    step_unknown,
    name_form,
    method_unknown,
    path_form,
    body_form,
    ending_form,
    given_form,
    sql_form,
    let_form,
    time_form,
    expectation_place,
    answer_missing,
    answer_form,
    page_text_form,
    page_has_form,
    page_selector_refused,
    page_step_form,
    value_form,
    packs_form,
    packs_access,
    from_form,
    from_place,
    from_at,

    // A list of steps, and the line that plays one.
    list_name_missing,
    list_steps_missing,
    list_person,
    list_plays,
    they_unknown,
    plays_form,
    list_unknown,
    list_value_missing,
    list_value_unused,

    // What it asks of the project.
    packs_unused,
    path_unknown,
    action_unreached,
    status_never,
    worker_unknown,
    ending_never,
    cron_unknown,
    late_range,
    value_unknown,
    value_known,
    value_inside_text,
    value_in_page_text,
    sql_refused,
    sql_parameter,
    row_columns,
    rows_unordered,
    time_backwards,
    page_closed,
    hides_unshown,
    hides_unmatched,

    // The kept rows a test begins from.
    from_unknown,
    from_migration,
    kept_statement,
    kept_row,
};

const Text = struct { title: []const u8, why: []const u8 };

fn text_of(kind: Kind) Text {
    return switch (kind) {
        .character => .{
            .title = "a test's file is text",
            .why = "a byte that is not shown would make two tests that look the same differ",
        },
        .limit => .{
            .title = "a test is over a limit",
            .why = "every run is bounded, so that a mistake cannot make one run for ever",
        },
        .name_missing => .{
            .title = "a test has no name",
            .why = "the name says what must hold, and is what a failure is shown under",
        },
        .name_repeated => .{
            .title = "a file holds two tests",
            .why = "each test starts from an empty database, and is run by its file's name",
        },
        .steps_missing => .{
            .title = "a test has no steps",
            .why = "a test that does nothing passes whatever the application does",
        },
        .step_unknown => .{
            .title = "a line is not a step",
            .why = "a line passed over would be a test that says less than it reads",
        },
        .name_form => .{
            .title = "a name is not one",
            .why = "names are told from the format's words and from text by their form",
        },
        .method_unknown => .{
            .title = "a request's method is not one",
            .why = "the server refuses every other method before it reaches an action",
        },
        .path_form => .{
            .title = "a request's path is not one",
            .why = "the path is sent as it is written: a browser would send another",
        },
        .body_form => .{
            .title = "a step's data is not a JSON object",
            .why = "the server refuses such a body before the action is run",
        },
        .ending_form => .{
            .title = "a step does not say how a worker ended",
            .why = "a worker names one of its actions, throws, runs out of time, or its " ++
                "process is lost",
        },
        .given_form => .{
            .title = "a step does not say what a worker was given",
            .why = "a worker is given one JSON object, and it is compared whole: anything else " ++
                "could only fail",
        },
        .sql_form => .{
            .title = "a step's SQL is not a SELECT",
            .why = "a test reads the database and never writes to it: rows are made as the " ++
                "application makes them",
        },
        .let_form => .{
            .title = "a `let` is not written as one",
            .why = "it gives a name to the one value of a query",
        },
        .time_form => .{
            .title = "a step's time is not one",
            .why = "the clock stands still but for these steps, so their time is exact",
        },
        .expectation_place => .{
            .title = "an expectation is out of place",
            .why = "what is expected belongs to the step above it",
        },
        .answer_missing => .{
            .title = "a step does not say what is expected",
            .why = "a step that fails without a word would leave the next ones to explain it",
        },
        .answer_form => .{
            .title = "a step's `->` is not an answer",
            .why = "it is compared whole with what the application answers",
        },
        .page_text_form => .{
            .title = "a page's text is not in quotes",
            .why = "the quotes say where the text ends, spaces included",
        },
        .page_has_form => .{
            .title = "a line that looks for an element is not written as one",
            .why = "the selector is read up to the text its element holds, and a line that " ++
                "can be read two ways would be compared with a page one way",
        },
        .page_selector_refused => .{
            .title = "a selector is not one a test's page answers",
            .why = "an element that cannot be looked for is never found: `hides` would pass, " ++
                "whatever the page has",
        },
        .page_step_form => .{
            .title = "a step on a page is not one",
            .why = "it names one button, link or field by the words a person reads on it",
        },
        .value_form => .{
            .title = "a row's value is not one",
            .why = "a number and a text are different values to SQLite, so a row says which",
        },
        .packs_form => .{
            .title = "a step does not say what file is added",
            .why = "a file has a name in the test, a kind and a size, as one that a page sends",
        },
        .packs_access => .{
            .title = "a step adds a file and does not say who may see it",
            .why = "a page says it of each file, `{ public: false }` or `{ public: true }`, and " ++
                "nothing is taken for you: a file shown to too many people cannot be taken back",
        },
        .from_form => .{
            .title = "a `from` does not name a file of kept rows",
            .why = "the file's name says which migration its rows are of: they are put in " ++
                "after it, and every later migration then runs on them",
        },
        .from_place => .{
            .title = "a `from` is not the line under the test's name",
            .why = "it is where the test begins, and no step: a row is never put in half way",
        },
        .from_at => .{
            .title = "a test from kept rows does not say when it begins",
            .why = "the rows hold times of the day they were kept, and a test that began " ++
                "before them would read a row made in its future",
        },
        .from_unknown => .{
            .title = "a test begins from kept rows there are not",
            .why = "a test that began from nothing instead would pass for another reason",
        },
        .from_migration => .{
            .title = "kept rows are of a migration the project does not have",
            .why = "the rows are put in after the migration their file is numbered by, and " ++
                "the later ones then run on them, as on your real database",
        },
        .kept_statement => .{
            .title = "a file of kept rows holds what is no row",
            .why = "it holds rows as they were, each an INSERT of values written out, so " ++
                "that the same file gives the same rows on every run",
        },
        .kept_row => .{
            .title = "a kept row is not one the tables of its day take",
            .why = "the rows are put into the tables as the file's migration left them, " ++
                "under the rules of that day: a row those refuse was never there",
        },
        .packs_unused => .{
            .title = "a step adds a file, and the project takes none",
            .why = "no page, worker or render of it calls `pack`, so its server keeps no files " ++
                "and nobody can add one",
        },
        .list_name_missing => .{
            .title = "a list of steps does not say what it does",
            .why = "a test that plays it shows its name alone, and this line is where a reader " ++
                "looks what it means",
        },
        .list_steps_missing => .{
            .title = "a list of steps has none",
            .why = "a test that plays it would do less than it reads",
        },
        .list_person => .{
            .title = "a step in a list is another person's",
            .why = "a list is played by one person, whom the test names: whoever else acts " ++
                "would do so unseen by the test's reader",
        },
        .list_plays => .{
            .title = "a list of steps plays another",
            .why = "what a test does is found in one place beside it, and not in a chain of them",
        },
        .they_unknown => .{
            .title = "a step in a test is done by `they`",
            .why = "`they` is whoever plays a list, and a test is played by nobody",
        },
        .plays_form => .{
            .title = "a step does not say which list is played, and with what",
            .why = "a list is found by its file's name, and each value it uses is given by name",
        },
        .list_unknown => .{
            .title = "a test plays a list of steps there is not",
            .why = "a list is a file of its own in tests/, played by its file's name",
        },
        .list_value_missing => .{
            .title = "a list of steps is not given a value it uses",
            .why = "nothing of the test is seen in a list but what the line gives it",
        },
        .list_value_unused => .{
            .title = "a list of steps is given a value it does not take",
            .why = "a value passed over would be a test that says more than it does",
        },
        .path_unknown => .{
            .title = "a request asks for a path no action has",
            .why = "the server answers it before any handler, so it tests nothing of the " ++
                "application",
        },
        .action_unreached => .{
            .title = "a request does not reach the action it expects",
            .why = "the build gives each path to one action: this step can only fail",
        },
        .status_never => .{
            .title = "a step expects a status the action never answers",
            .why = "a test that expects what cannot be answered can only fail",
        },
        .worker_unknown => .{
            .title = "a step ends a worker the project does not have",
            .why = "a worker is ended by its action's name",
        },
        .ending_never => .{
            .title = "a step ends a worker as it never ends",
            .why = "a run can only name an action its own code names, or fail and be given " ++
                "to its `// failed` action",
        },
        .cron_unknown => .{
            .title = "a step makes a cron late that the project does not have",
            .why = "a cron is named as its `// [cron]` line names it",
        },
        .late_range => .{
            .title = "a step makes a cron later than a server does",
            .why = "a server holds a cron back by its interval at most, or by five minutes " ++
                "after a run that failed: a test of more shows what no server does",
        },
        .value_unknown => .{
            .title = "a `$name` has no value here",
            .why = "a new id is made by the request that first sends it: before that, no row " ++
                "and no worker can have it",
        },
        .value_known => .{
            .title = "a step gives a value to a `$name` that has one",
            .why = "a name means one value from its first use to the end of the test",
        },
        .value_inside_text => .{
            .title = "a `$name` is inside a text",
            .why = "in data and in SQL a name is a whole value: here it would be sent as it " ++
                "is written",
        },
        .value_in_page_text => .{
            .title = "a page's text holds a `$name`",
            .why = "the text is looked for as it is written: `hides` would pass, whatever the " ++
                "page shows",
        },
        .sql_refused => .{
            .title = "a step's SQL does not run on the project's database",
            .why = "it is prepared against the project's migrations, by a handler's rules",
        },
        .sql_parameter => .{
            .title = "a step's SQL has a parameter that is not a `$name`",
            .why = "a parameter with no value is NULL to SQLite, and compares with nothing",
        },
        .row_columns => .{
            .title = "a row has more or fewer values than its SELECT",
            .why = "a row is compared whole",
        },
        .rows_unordered => .{
            .title = "several rows are expected in no order",
            .why = "SQLite may return the rows of a query with no ORDER BY in any order",
        },
        .page_closed => .{
            .title = "a step is on a page nobody opened",
            .why = "a press, a text typed and a look are a person's on the page they have open",
        },
        .hides_unshown => .{
            .title = "a `hides` looks for a text no test shows",
            .why = "misspelt, the text is on no page, and the test would pass whatever the page " ++
                "says",
        },
        .hides_unmatched => .{
            .title = "a `hides` looks for an element no test shows",
            .why = "misspelt, the selector matches nothing on any page, and the test would " ++
                "pass whatever the page has",
        },
        .time_backwards => .{
            .title = "a step sets the clock back",
            .why = "time only passes, as for the server: only a test's first step sets where " ++
                "it begins",
        },
    };
}

/// One mistake, by its place in the file.
pub const Refusal = struct {
    kind: Kind,
    span: build_diagnostic.Underlined,
    label: []const u8,
    help: []const u8,
};

/// A file's mistakes, in the order they were found: that of its lines,
/// but for a step's own that show once its expectations are read. The
/// labels and the helps are the caller's memory.
pub const Refusals = struct {
    items: stdx.BoundedArrayType(Refusal, refusals_max) = .{},
    total: u32 = 0,
    /// The project's, for the help. Null where a text is read of none.
    names: ?*const check_names.Names = null,

    pub fn add(
        refusals: *Refusals,
        kind: Kind,
        word: check_steps.Word,
        label: []const u8,
        help: []const u8,
    ) void {
        assert(label.len > 0);
        assert(help.len > 0);
        refusals.total += 1;
        // Counted, and not kept.
        if (refusals.items.full()) return;
        refusals.items.push(.{
            .kind = kind,
            .span = .{ .start = word.at, .end = word.end() },
            .label = label,
            .help = help,
        });
    }

    /// Every mistake kept, by place, and how many more there were.
    pub fn write(
        refusals: *const Refusals,
        writer: anytype,
        file: build_diagnostic.File,
    ) !void {
        var sorted = refusals.items;
        std.sort.insertion(Refusal, sorted.slice(), {}, struct {
            fn less(_: void, a: Refusal, b: Refusal) bool {
                return a.span.start < b.span.start;
            }
        }.less);
        for (sorted.const_slice()) |*refusal| {
            try refusal_write(writer, file, refusal);
            try writer.writeAll("\n");
        }
        assert(refusals.total >= sorted.count());
        const more = refusals.total - sorted.count();
        if (more > 0) try writer.print("{s}: {d} more not shown\n\n", .{ file.path, more });
    }
};

fn refusal_write(writer: anytype, file: build_diagnostic.File, refusal: *const Refusal) !void {
    assert(refusal.span.end <= file.content.len);
    const text = text_of(refusal.kind);
    const line = build_diagnostic.location(file.content, refusal.span.start).line;
    const gutter = build_diagnostic.line_number_width(line);
    try writer.print("error[{s}]: {s}\n", .{ @tagName(refusal.kind), text.title });
    try build_diagnostic.place_caret_write(writer, gutter, file, refusal.span);
    // They name the project's actions and SQLite's words, and may quote
    // the file: written as source text is.
    try build_diagnostic.printable_write(writer, refusal.label, words_size_max);
    try writer.writeAll("\n");
    try build_diagnostic.gutter_write(writer, gutter);
    try writer.writeAll("\n");
    try build_diagnostic.gutter_note(writer, gutter, "why");
    try writer.print("{s}\n", .{text.why});
    try build_diagnostic.gutter_note(writer, gutter, "help");
    try build_diagnostic.printable_write(writer, refusal.help, words_size_max);
    try writer.writeAll("\n");
}

/// The most characters of a label or a help shown: a list of a large
/// action's statuses is under 1,000.
const words_size_max = 2000;
