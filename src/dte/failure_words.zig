//! What a failed request's record says of each cause, in words for the
//! person who wrote the application: what happened, and what to do about
//! it. One table, because one failure is told in five places: the
//! server's log, the failure page in development (`failure_page.zig`),
//! `kissly failures`, `check` (`src/check_failure.zig`) and the guide
//! (docs/guide/failures.md, whose list is held to it by `docs_check.zig`).
//!
//! `what` is of an action, a worker or a cron, said before it: "it stopped
//! with an error". It is a fact. `help` alone may guess
//! (`docs/internal/decision-error-messages.md`).
//!
//! The words are for a project of any language: they name a thing of
//! Kissly's (`page.html`, `ctx.call`, `keep`) and never how one language
//! writes it. A test below holds them to that.

const std = @import("std");
const assert = std.debug.assert;
const failure_record = @import("failure_record.zig");
const protocol = @import("protocol.zig");
const Cause = failure_record.Cause;

pub const Words = struct {
    what: []const u8,
    help: []const u8,
};

const help_fault = "build the project again, and start it. If it comes again, it is a fault of " ++
    "Kissly, not of your project: report it, with these lines";
const help_backup = "put your last backup in its place, with `kissly restore`";
const help_page = "show less at once: a part of the rows, with a link to the next";
const help_whole_page = "answer with the whole page, `page.html` with no place named, when " ++
    "`ctx.call` holds nothing: no call of the page's script asked";
const help_process = "the server's log has what the process said last: a callback that " ++
    "threw, an exit, a panic, or no memory left";
const help_route = "return the action's id and data in every path that is meant for it; one " ++
    "that " ++
    "is refused on purpose is no mistake";

pub fn of(cause: Cause) Words {
    return switch (cause) {
        .sidecar_failed => .{
            .what = "it stopped with an error",
            .help = "correct your code there",
        },
        .answer_over_limit => .{ .what = "its answer is over a limit", .help = help_page },
        .answer_violation => .{
            .what = "the server cannot read what its handlers answered",
            .help = help_fault,
        },
        .query_failed => .{
            .what = "a query of its prefetch failed",
            .help = "compare the names in it with your migrations",
        },
        .write_failed => .{
            .what = "the database refused a write",
            .help = "compare the write with the rules of its table, in your migrations",
        },
        .handle_refused => .{
            .what = "it wrote or dispatched more than a handle may",
            .help = "save less in one action, or give the rest to a worker",
        },
        .page_too_large => .{ .what = "its page is larger than an answer " ++
            "holds", .help = help_page },
        .commit_failed => .{
            .what = "the server could not write its own part of the save",
            .help = "start the server again. If it comes again, report it, with these lines",
        },
        .no_room => .{
            .what = "there was no room for what it asked for",
            .help = "wait until the work before it is done: a worker that takes long holds its " ++
                "place",
        },
        .no_log => .{
            .what = "it dispatches a worker, and the server keeps no log now",
            .help = "look in the server's log for why it stopped, then start the server again",
        },
        .send_failed => .{
            .what = "it could not be given to its handlers",
            .help = "wait until they run again: the server's log says what stopped them",
        },
        .sidecar_closed => .{
            .what = "the process that runs its handlers ended before it answered",
            .help = help_process,
        },
        .time_limit => .{
            .what = std.fmt.comptimePrint("it gave no answer in {d} s", .{
                @divExact(protocol.sidecar_response_timeout_ms, std.time.ms_per_s),
            }),
            .help = "look for a loop that does not end, or work for a worker. One process runs " ++
                "one action at a time, so it may have been another's",
        },
        .worker_failed => .{
            .what = "it stopped with an error",
            .help = "correct your code there. The run is not made again",
        },
        .worker_result_too_large => .{
            .what = "its result was larger than a worker's may be",
            .help = "name less in it, and save the rest",
        },
        .worker_queries_too_many => .{
            .what = "it asked more queries than a worker may",
            .help = "ask for several rows in one query",
        },
        .worker_deadline => .{
            .what = "it was not done in the time it has",
            .help = "give what it calls a time limit of its own, or the worker longer, with " ++
                "`// timeout`",
        },
        .worker_process_ended => .{
            .what = "the process that runs it ended before it was done",
            .help = help_process,
        },
        .worker_server_restarted => .{
            .what = "the server was started again before it was done",
            .help = "look at what it does outside, as a payment, before it is asked for again: " ++
                "it may have been done",
        },
        .refusal_unkept => .{
            .what = "it wrote, and then refused without `keep`",
            .help = "refuse before the first write, or say `keep` to save what it wrote",
        },
        .items_undeliverable => .{
            .what = "its answer is for the page's script, and no script asked",
            .help = help_whole_page,
        },
        .request_deadline => .{
            .what = "it waited too long for its turn, and was not run",
            .help = "look for the actions that take long: `kissly trace` shows them",
        },
        .items_unplaceable => .{
            .what = "its answer puts an element into a page, or takes one out, and the whole " ++
                "page was asked for",
            .help = help_whole_page,
        },
        .query_several_rows => .{
            .what = "a `db.query` of its prefetch found more than one row",
            .help = "read a list with the query for all rows, or have the WHERE name one row",
        },
        .status_unknown => .{
            .what = "its status is not one the build read in it",
            .help = "name each status where it is returned, as it is written in `render`: the " ++
                "build reads it there",
        },
        .get_writes => .{
            .what = "a GET wrote",
            .help = "read in it, and write in an action that a POST asks for",
        },
        .sidecar_assertion => .{
            .what = "an `assert` in it did not hold",
            .help = "look at what it is given there: either the rows or the assertion are wrong",
        },
        .sidecar_limit => .{
            .what = "it went over a limit",
            .help = "framework/guide/reference-limits.md has each limit, and what to do instead",
        },
        .sidecar_call_unreadable => .{
            .what = "its handlers could not read what the server gave them, and did not run",
            .help = help_fault,
        },
        .write_constraint => .{
            .what = "a rule of the table refused a write",
            .help = "look for the row before the write, and refuse with a status of your own; " ++
                "or " ++
                "change the rule, in a migration",
        },
        .write_refused => .{
            .what = "the database cannot run a write of it",
            .help = "compare the names in it with your migrations",
        },
        .write_rows_unexpected => .{
            .what = "a write changed another number of rows than it said",
            .help = "read the rows first, and refuse when they are not as the write needs them",
        },
        .database_locked => .{
            .what = "another program held the database's lock",
            .help = "end what it does there, and try again",
        },
        .disk_full => .{
            .what = "there is no room for the database",
            .help = "make room on its disk (`df -h` shows what is free), and try again",
        },
        .database_fault => .{
            .what = "the database's disk failed",
            .help = "look at the disk (`dmesg`): your code is not at fault",
        },
        .route_null => .{ .what = "its route returned null", .help = help_route },
        .route_nothing => .{
            .what = "its route returned nothing",
            .help = "a path through it has no `return`: add one, of the id and data or of null",
        },
        .route_id_malformed => .{
            .what = "its route returned an id that is none",
            .help = "an id is 32 hex digits in small letters: give the one in the address, or " ++
                "none for a new one",
        },
        .database_not_writable => .{
            .what = "the server may not write the database",
            .help = "`ls -la` in its folder says whose the files are: run the server as that " ++
                "user. Or its disk is mounted to be read only",
        },
        .database_damaged => .{ .what = "the database's file is damaged", .help = help_backup },
        .not_a_database => .{
            .what = "the database's file is not a database any more",
            .help = help_backup,
        },
        .clock_behind => .{
            .what = "the last save is more than an hour ahead of the clock",
            .help = "set the clock right, or start the server with --clock-is-right=<today> " ++
                "when " ++
                "it is",
        },
        .pack_expired => .{
            .what = "it saved a file that was added over an hour before and never saved",
            .help = "have the file added again, and saved within the hour",
        },
        .pack_not_read => .{
            .what = "it saved the name of a file that was saved before and that none of its " ++
                "rows " ++
                "holds",
            .help = "read the row that holds the file in the prefetch: that shows who may use it",
        },
        .pack_deleted => .{
            .what = "it saved the name of a file that was deleted",
            .help = "have the file added again: a deleted file is not kept a second time",
        },
        .pack_not_deleted => .{
            .what = "it tried to delete a file that it may not delete",
            .help = "give the deletion the name as a row of the prefetch holds it, and delete " ++
                "or change that row in the same handle",
        },
        .pack_not_shown => .{
            .what = "its render answered with a file that cannot be shown",
            .help = "give `page.pack` the name a row holds, and link to it: the page's script " ++
                "can be given no file",
        },
    };
}

/// Whether what the action wrote before it was taken back: worth saying
/// where nothing else says what is saved.
pub fn rolled_back(cause: Cause) bool {
    return switch (cause) {
        .write_failed,
        .write_constraint,
        .write_refused,
        .write_rows_unexpected,
        .pack_expired,
        .pack_not_read,
        .pack_deleted,
        .pack_not_deleted,
        .no_room,
        => true,
        else => false,
    };
}

/// What of the request is in the database. One of the shape's three
/// answers (`stdx/error_shape.zig`): a record is of a request that ended,
/// so "not known" is never the server's.
pub fn saved(outcome: failure_record.Outcome) []const u8 {
    return switch (outcome) {
        .nothing_applied, .failed => "nothing",
        .saved_not_shown => "all of it, and its page was not shown",
        .answered => unreachable,
    };
}

/// A record's text, with the place it names apart: the developer's own
/// file and line, which the server put after the words of a failure its
/// handlers answered or of a write that failed (`protocol.Failure.said`).
pub const Said = struct {
    text: []const u8,
    /// "src/pay.ts:31:11", or empty. Of a write that is in its action
    /// twice, both: "src/pay.ts:31:3 or src/pay.ts:40:3".
    place: []const u8,

    pub fn of(cause: ?Cause, whole: []const u8) Said {
        const none = Said{ .text = whole, .place = "" };
        if (cause) |known| if (!known.names_place()) return none;
        if (!std.mem.endsWith(u8, whole, ")")) return none;
        const words = " (at ";
        const start = std.mem.lastIndexOf(u8, whole, words) orelse return none;
        const place = whole[start + words.len .. whole.len - 1];
        if (std.mem.indexOfScalar(u8, place, ':') == null) return none;
        return .{ .text = whole[0..start], .place = place };
    }
};

/// A failure after its name, on one line, for the log: what happened, the
/// place, what is saved, the cause and what to do, in the order every
/// error has. `text` is the record's: escaped, as it holds what a handler
/// threw.
pub const Line = struct {
    cause: Cause,
    text: []const u8,
    saved: []const u8,

    pub fn format(line: Line, comptime _: []const u8, _: anytype, w: anytype) !void {
        const words = of(line.cause);
        const said = Said.of(line.cause, line.text);
        try w.writeAll(words.what);
        if (said.place.len > 0) try w.print(", at {}", .{std.zig.fmtEscapes(said.place)});
        try w.print("; saved: {s}", .{line.saved});
        if (said.text.len > 0) try w.print("; cause: {}", .{std.zig.fmtEscapes(said.text)});
        try w.print("; help: {s}", .{words.help});
    }
};

test "failure words: every cause says what happened and what to do, on one line" {
    for (std.enums.values(Cause)) |cause| {
        const words = of(cause);
        for ([_][]const u8{ words.what, words.help }) |text| {
            errdefer std.debug.print("{s}: {s}\n", .{ @tagName(cause), text });
            try std.testing.expect(text.len > 0);
            try std.testing.expect(text.len <= words_max);
            try std.testing.expect(!std.mem.endsWith(u8, text, "."));
            try std.testing.expect(std.mem.indexOfAny(u8, text, "\r\n|") == null);
        }
        // It is said after the name of what failed.
        try std.testing.expect(!std.ascii.isUpper(words.what[0]) or
            std.mem.startsWith(u8, words.what, "a GET"));
    }
}

/// Where a text writes something as one language writes it, which a
/// project in another has not: an option's braces, a value of an option, a
/// returned text, "nothing" by one language's word, a name with a capital
/// inside it (`db.queryAll` is `db.query_all` in Zig). Null: nowhere. Of
/// help alone: what happened may be told in the protocol's words, whose
/// "returned null" is one.
pub fn spelling_find(help: []const u8) ?[]const u8 {
    const spellings = [_][]const u8{
        "{}", "({", ", {", ": true", "return \"", "null", "None", "undefined", "process.exit",
    };
    for (spellings) |spelling| {
        if (std.mem.indexOf(u8, help, spelling)) |start| return help[start..][0..spelling.len];
    }
    if (help.len < 2) return null;
    for (help[0 .. help.len - 1], help[1..], 0..) |left, right, index| {
        if (!std.ascii.isLower(left) or !std.ascii.isUpper(right)) continue;
        return help[index..][0..2];
    }
    return null;
}

test "failure words: what to do is written for a project of any language" {
    for (std.enums.values(Cause)) |cause| {
        // A route that returns nothing beside null: of TypeScript alone.
        if (cause == .route_nothing) continue;
        const help = of(cause).help;
        errdefer std.debug.print("{s}: {s}\n", .{ @tagName(cause), help });
        try std.testing.expectEqual(null, spelling_find(help));
    }
    try std.testing.expectEqualStrings("{}", spelling_find("`page.html(markup, {})`").?);
    try std.testing.expectEqualStrings("yA", spelling_find("with `db.queryAll`").?);
}

/// The most bytes of a cause's `what`, and of its `help`: what a page has
/// room for (`failure_page.section_words_max`), and two lines of a
/// terminal.
pub const words_max = 200;

comptime {
    @setEvalBranchQuota(10_000);
    for (std.enums.values(Cause)) |cause| {
        assert(of(cause).what.len <= words_max);
        assert(of(cause).help.len <= words_max);
    }
}

test "failure words: a line of the log has the facts in the order every error has" {
    try std.testing.expectFmt(
        "it stopped with an error, at src/pay.ts:31:11; saved: nothing; " ++
            "cause: [handle] .pay: no\\ncard; help: " ++
            comptime of(.sidecar_failed).help,
        "{}",
        .{Line{
            .cause = .sidecar_failed,
            .text = "[handle] .pay: no\ncard (at src/pay.ts:31:11)",
            .saved = saved(.failed),
        }},
    );
    // The server's own text holds no place, whatever it ends with.
    try std.testing.expectFmt(
        "a GET wrote; saved: nothing; cause: writes (at 1:2); help: " ++
            comptime of(.get_writes).help,
        "{}",
        .{Line{ .cause = .get_writes, .text = "writes (at 1:2)", .saved = saved(.failed) }},
    );
    try std.testing.expectFmt(
        "it gave no answer in 5 s; saved: nothing; help: " ++ comptime of(.time_limit).help,
        "{}",
        .{Line{ .cause = .time_limit, .text = "", .saved = saved(.nothing_applied) }},
    );
}

test "failure words: a place is told from a text that only ends as one" {
    const threw = Cause.sidecar_failed;
    try std.testing.expectEqualStrings("", Said.of(threw, "no (at last)").place);
    try std.testing.expectEqualStrings("", Said.of(threw, "no").place);
    try std.testing.expectEqualStrings("", Said.of(threw, "").place);
    const said = Said.of(threw, "no (at a:1) (at src/b.ts:2:3)");
    try std.testing.expectEqualStrings("no (at a:1)", said.text);
    try std.testing.expectEqualStrings("src/b.ts:2:3", said.place);
}

test "failure words: the place of a write is told of what a handler can put right" {
    const text = "UNIQUE constraint failed: a.b, in write 2: INSERT INTO a (at src/a.ts:3:5)";
    for (std.enums.values(Cause)) |cause| {
        const said = Said.of(cause, text);
        const place = switch (cause) {
            .write_constraint, .write_refused, .write_rows_unexpected => true,
            else => cause.answered_by_sidecar(),
        };
        try std.testing.expectEqualStrings(if (place) "src/a.ts:3:5" else "", said.place);
        if (!place) try std.testing.expectEqualStrings(text, said.text);
    }
}
