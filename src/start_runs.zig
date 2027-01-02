//! Which crons and workers a start runs, in words: what a start reads of
//! its database and of `--run=<names>`, why it refuses, and what it says
//! of a trial (`dte/runs.zig`).
//!
//! | The database                                   | It runs                |
//! |------------------------------------------------|------------------------|
//! | Never put back (no table, or no row)           | everything             |
//! | Put back as `site`                             | everything             |
//! | Put back as `trial`                            | only what `--run` names |
//! | Put back, no word, or a word of another restore | only what `--run` names |
//! | The row or its table cannot be read            | the start is refused   |
//!
//! `--run` takes names and has no word for all of them: each name is one
//! thing that reaches outside, and whoever types it has thought of that
//! service. It is of one start: nothing of it is written, so a start line
//! that is copied without it, a backup of a trial and a trial moved to
//! another machine each run nothing. On a database that is not a trial it
//! is refused: a flag that did nothing there would be read as a
//! protection.

const std = @import("std");
const assert = std.debug.assert;

const App = @import("app.zig");
const start_error = @import("dte/start_error.zig");
const storage_packs = @import("dte/storage_packs.zig");

pub const Runs = @import("dte/runs.zig").RunsType(App);

/// What the database says it is, to a start.
pub const Word = enum {
    /// Never put back: a site, or development data.
    never,
    site,
    trial,
    /// Put back by a build that did not ask, or its word is of another
    /// restore than its last: taken for a trial, as the eraser takes it.
    wordless,

    pub fn of(restored: ?storage_packs.Restored) Word {
        const found = restored orelse return .never;
        assert(found.at_ms > 0);
        const as = found.as orelse return .wordless;
        return switch (as) {
            .site => .site,
            .trial => .trial,
        };
    }

    /// Whether a database of this word runs only what its start names.
    pub fn holds(word: Word) bool {
        return switch (word) {
            .never, .site => false,
            .trial, .wordless => true,
        };
    }
};

pub const Refusal = union(enum) {
    /// A name that is no cron and no worker of the project.
    unknown: []const u8,
    twice: []const u8,
    /// Nothing between two commas, or before the first, or after the last.
    empty,
    /// The database is not a trial.
    on_site,
};

pub const Read = union(enum) { runs: Runs, refused: Refusal };

/// The names of `--run`, whatever the database is: null when each is a
/// cron or a worker of the project, once. Asked before anything is
/// opened, so that a mistyped name changes nothing.
///
/// Bounded by the text, which a command line bounds; a list with no
/// mistake has at most as many names as the project has crons and
/// workers, since none comes twice.
pub fn names_refused(text: []const u8) ?Refusal {
    assert(text.len > 0); // The flags' own refusal (`--run=`).
    var runs = Runs.nothing;
    var names = std.mem.splitScalar(u8, text, ',');
    while (names.next()) |name| {
        if (name.len == 0) return .empty;
        const operation = runnable(name) orelse return .{ .unknown = name };
        if (runs.has(operation)) return .{ .twice = name };
        runs.name(operation);
    }
    return null;
}

/// What this start runs. The answer begins as nothing, and is everything
/// only for a database that was never put back or was put back as the
/// site.
pub fn read(text: ?[]const u8, word: Word) Read {
    var runs = Runs.nothing;
    if (!word.holds()) {
        if (text != null) return .{ .refused = .on_site };
        runs = Runs.everything;
        return .{ .runs = runs };
    }
    assert(runs.trial);
    const given = text orelse return .{ .runs = runs };
    if (names_refused(given)) |refusal| return .{ .refused = refusal };
    var names = std.mem.splitScalar(u8, given, ',');
    while (names.next()) |name| runs.name(runnable(name).?);
    return .{ .runs = runs };
}

/// The cron or worker of that name.
fn runnable(name: []const u8) ?App.Operation {
    const operation = App.operation_from_name(name) orelse return null;
    if (operation.is_worker() or App.is_cron(operation)) return operation;
    return null;
}

const Kind = enum { cron, worker };

fn is_kind(operation: App.Operation, kind: Kind) bool {
    return switch (kind) {
        .cron => App.is_cron(operation),
        .worker => operation.is_worker(),
    };
}

/// How many crons, or workers, the project has; of a trial, how many of
/// them its start runs (`named`) or does not.
fn count(kind: Kind, runs: ?*const Runs, named: bool) u32 {
    var total: u32 = 0;
    var operations = Runs.operations();
    while (operations.next()) |operation| {
        if (!is_kind(operation, kind)) continue;
        if (runs) |given| {
            if (given.has(operation) != named) continue;
        }
        total += 1;
    }
    return total;
}

/// Their names, in the operations' order, with commas; `none` for none.
fn list_write(writer: anytype, kind: Kind, runs: ?*const Runs, named: bool) !void {
    var written: u32 = 0;
    var operations = Runs.operations();
    while (operations.next()) |operation| {
        if (!is_kind(operation, kind)) continue;
        if (runs) |given| {
            if (given.has(operation) != named) continue;
        }
        if (written > 0) try writer.writeAll(", ");
        try writer.writeAll(App.operation_name(operation));
        written += 1;
    }
    if (written == 0) try writer.writeAll("none");
}

/// The project's crons, and its workers, by name: what a refusal offers.
const names_all: NamesAll = .{};

const NamesAll = struct {
    pub fn format(
        _: NamesAll,
        comptime _: []const u8,
        _: std.fmt.FormatOptions,
        writer: anytype,
    ) !void {
        try writer.writeAll("its crons: ");
        try list_write(writer, .cron, null, false);
        try writer.writeAll(". Its workers: ");
        try list_write(writer, .worker, null, false);
    }
};

/// A worker to name in an example: the project's first, or a cron, or a
/// word.
fn example() []const u8 {
    for ([_]Kind{ .worker, .cron }) |kind| {
        var operations = Runs.operations();
        while (operations.next()) |operation| {
            if (is_kind(operation, kind)) return App.operation_name(operation);
        }
    }
    return "<name>";
}

pub const Context = struct {
    /// The folder of the data, and the database in it.
    data: []const u8,
    db: []const u8,
    development: bool,
};

pub fn refusal_write(writer: anytype, refusal: Refusal, context: *const Context) !void {
    switch (refusal) {
        .unknown => |name| try start_error.write(writer, .run_unknown, "--run names " ++
            "`{s}`, which is no cron and no worker of this project\n" ++
            "  = saved: nothing was changed, and nothing ran\n" ++
            "  = help: {s}{}\n", .{
            name,
            if (std.mem.eql(u8, name, "all") or std.mem.eql(u8, name, "*"))
                "there is no word for all of them: name each one that you have given a " ++
                    "test key. Of this project, "
            else
                "",
            names_all,
        }),
        .twice => |name| try start_error.write(writer, .run_twice, "--run names `{s}` " ++
            "twice\n" ++
            "  = saved: nothing was changed, and nothing ran\n" ++
            "  = help: name each cron and worker once, with one comma between two\n", .{name}),
        .empty => try start_error.write(writer, .run_empty, "--run has a comma with no " ++
            "name before or after it\n" ++
            "  = saved: nothing was changed, and nothing ran\n" ++
            "  = help: write the names with one comma between two, and nothing else: " ++
            "--run={s}. Of this project, {}\n", .{ example(), names_all }),
        .on_site => if (context.development) {
            try start_error.write(writer, .run_on_site, "--run was given, and this " ++
                "database is not a trial: it runs every cron and worker\n" ++
                "  --> {s}\n" ++
                "  = saved: nothing was changed, and nothing ran\n" ++
                "  = help: take --run away. Development data runs every cron and worker; " ++
                "only a database that `kissly restore --as=trial` put back runs none but " ++
                "the ones --run names\n", .{context.data});
        } else {
            // Its own database, put back into its own place.
            try start_error.write(writer, .run_on_site, "--run was given, and this " ++
                "database is not a trial: it runs every cron and worker\n" ++
                "  --> {s}\n" ++
                "  = saved: nothing was changed, and nothing ran\n" ++
                "  = help: take --run away. If this is a copy to look at, say so: `kissly " ++
                "restore --as=trial --data={s} {s}`\n", .{
                context.data, context.data, context.db,
            });
        },
    }
}

/// The database's word about itself could not be read: the start is
/// refused, since a trial that was taken for a site would send.
pub fn unread_write(writer: anytype, db: []const u8, cause: []const u8) !void {
    try start_error.write(writer, .trial_unread, "{s}: whether this database is a trial " ++
        "could not be read\n" ++
        "  = saved: nothing was changed, and nothing ran\n" ++
        "  = cause: {s}\n" ++
        "  = why: a trial runs no cron and no worker, and a server that did not know would " ++
        "run them all\n" ++
        "  = help: if the disk is sound, the database is damaged: put your last backup in " ++
        "its place, `kissly restore --as=<site|trial> --data=<folder> <your backup>`\n", .{
        db, cause,
    });
}

/// An interval as a person says it: hours, minutes or seconds, whole.
fn every_write(writer: anytype, interval_ms: u32) !void {
    assert(interval_ms > 0);
    if (interval_ms % std.time.ms_per_hour == 0) {
        return writer.print("{d} h", .{interval_ms / std.time.ms_per_hour});
    }
    if (interval_ms % std.time.ms_per_min == 0) {
        return writer.print("{d} min", .{interval_ms / std.time.ms_per_min});
    }
    // Whole ticks, of 10 ms (`project.cron_intervals_check`).
    if (interval_ms % std.time.ms_per_s == 0) {
        return writer.print("{d} s", .{interval_ms / std.time.ms_per_s});
    }
    return writer.print("{d} ms", .{interval_ms});
}

/// What every start of a trial says, once, as lines of its log, each a
/// warning: that it is one, what this start runs and with whose keys,
/// what it does not, and for each cron named that it runs now, on rows as
/// old as the backup. Nothing for a database that is not a trial.
pub fn said_write(writer: anytype, runs: *const Runs, word: Word, context: *const Context) !void {
    if (!word.holds()) {
        assert(!runs.trial);
        return;
    }
    assert(runs.trial);
    const crons_run = count(.cron, runs, true);
    const workers_run = count(.worker, runs, true);
    const crons_not = count(.cron, runs, false);
    const workers_not = count(.worker, runs, false);
    switch (word) {
        .trial => try writer.writeAll("this database is a trial (restore --as=trial)"),
        .wordless => try writer.print("this database was put back from a backup by a " ++
            "version that did not ask whether it is the site or a trial of it. It is taken " ++
            "for a trial. To say which it is: stop it, then `kissly restore " ++
            "--as=<site|trial> --data={s} {s}`. Until then", .{ context.data, context.db }),
        .never, .site => unreachable,
    }
    if (crons_run + workers_run + crons_not + workers_not == 0) {
        // Nothing to hold back, and no name to give: still said, so that
        // a trial is never taken for the site.
        try writer.writeAll(": a trial runs no cron and no worker, and this project has " ++
            "none\n");
        return;
    }
    if (crons_run + workers_run == 0) {
        try writer.print(": it runs no cron ({d}) and no worker ({d}), and an action that " ++
            "asks for a worker has its failure action told \"no_answer\" at once. To run " ++
            "one, name it at the start: --run=<names>\n", .{ crons_not, workers_not });
        return;
    }
    try writer.writeAll(if (word == .trial) ". This start runs" else " this start runs");
    if (workers_run > 0) {
        try writer.writeAll(if (workers_run == 1) " the worker " else " the workers ");
        try list_write(writer, .worker, runs, true);
    }
    if (workers_run > 0 and crons_run > 0) try writer.writeAll(" and");
    if (crons_run > 0) {
        try writer.writeAll(if (crons_run == 1) " the cron " else " the crons ");
        try list_write(writer, .cron, runs, true);
    }
    if (workers_run > 0) try writer.writeAll(", with the keys in its environment: what a " ++
        "worker sends is real, a charge or a mail");
    try writer.writeAll(". Not run: crons ");
    try list_write(writer, .cron, runs, false);
    try writer.writeAll("; workers ");
    try list_write(writer, .worker, runs, false);
    try writer.writeAll("\n");
    var operations = Runs.operations();
    while (operations.next()) |operation| {
        if (!App.is_cron(operation) or !runs.has(operation)) continue;
        try writer.print("this start runs the cron {s}: now, and every ", .{
            App.operation_name(operation),
        });
        try every_write(writer, App.cron_intervals_ms[@intFromEnum(operation)].?);
        try writer.writeAll(". It reads rows as old as the backup: what was due then is " ++
            "due now, though the site may have done it since\n");
    }
}

/// The lines `restore --as=trial` ends with: what a trial does not run,
/// by name, what an action that asks for a worker gets, and how to run
/// one.
pub fn restore_said_write(out: anytype) !void {
    const crons = count(.cron, null, false);
    const workers = count(.worker, null, false);
    try out.writeAll("It runs no cron and no worker, so nothing it does reaches your " ++
        "payment or mail service:\n");
    try out.print("  crons ({d}): ", .{crons});
    try list_write(out, .cron, null, false);
    try out.print("\n  workers ({d}): ", .{workers});
    try list_write(out, .worker, null, false);
    try out.writeAll("\n");
    if (workers > 0) try out.writeAll("An action that asks for a worker is saved. The worker " ++
        "is not run, and its failure action is told so at once (\"no_answer\").\n");
    if (crons + workers == 0) return;
    try out.print("To run one, name it at the start, for that start only: --run={s}" ++
        ". A worker that is named runs with the keys the start is given: name " ++
        "none that has your payment or mail service's real key.\n", .{example()});
}

const testing = std.testing;

/// A cron and a worker of the project the tests are compiled with, when
/// it has them.
fn first(kind: Kind) ?App.Operation {
    var operations = Runs.operations();
    while (operations.next()) |operation| {
        if (is_kind(operation, kind)) return operation;
    }
    return null;
}

test "start runs: a database never put back, or put back as the site, runs everything" {
    for ([_]Word{ .never, .site }) |word| {
        try testing.expect(!word.holds());
        const found = read(null, word);
        try testing.expect(!found.runs.trial);
        var operations = Runs.operations();
        while (operations.next()) |operation| {
            try testing.expect(found.runs.has(operation));
        }
        // And refuses names: a flag that did nothing would look like a wall.
        try testing.expect(read("anything", word).refused == .on_site);
    }
}

test "start runs: a trial, and a database with no word, run nothing but what is named" {
    for ([_]Word{ .trial, .wordless }) |word| {
        try testing.expect(word.holds());
        const found = read(null, word);
        try testing.expect(found.runs.trial);
        var operations = Runs.operations();
        while (operations.next()) |operation| {
            try testing.expect(!found.runs.has(operation));
        }
        const worker = first(.worker) orelse continue;
        const named = read(@tagName(worker), word);
        operations = Runs.operations();
        while (operations.next()) |operation| {
            try testing.expectEqual(operation == worker, named.runs.has(operation));
        }
    }
}

test "start runs: the word a database has, from its row" {
    try testing.expectEqual(Word.never, Word.of(null));
    try testing.expectEqual(Word.site, Word.of(.{ .at_ms = 5, .as = .site }));
    try testing.expectEqual(Word.trial, Word.of(.{ .at_ms = 5, .as = .trial }));
    try testing.expectEqual(Word.wordless, Word.of(.{ .at_ms = 5, .as = null }));
}

test "start runs: a name that is none, twice, an empty one; there is no word for all" {
    try testing.expectEqualStrings("send_mial", names_refused("send_mial").?.unknown);
    try testing.expectEqualStrings("all", names_refused("all").?.unknown);
    try testing.expectEqualStrings("*", names_refused("*").?.unknown);
    // An action is no cron and no worker.
    try testing.expectEqualStrings("root", names_refused("root").?.unknown);
    try testing.expect(names_refused(",").? == .empty);
    const worker = first(.worker) orelse return;
    const name = @tagName(worker);
    var buffer: [4 * 64]u8 = undefined;
    try testing.expect(names_refused(name) == null);
    const twice = try std.fmt.bufPrint(&buffer, "{s},{s}", .{ name, name });
    try testing.expectEqualStrings(name, names_refused(twice).?.twice);
    const trailing = try std.fmt.bufPrint(&buffer, "{s},", .{name});
    try testing.expect(names_refused(trailing).? == .empty);
    const leading = try std.fmt.bufPrint(&buffer, ",{s}", .{name});
    try testing.expect(names_refused(leading).? == .empty);
    // A space is part of a name, and no name has one.
    const spaced = try std.fmt.bufPrint(&buffer, "{s}, {s}", .{ name, name });
    try testing.expect(names_refused(spaced).? == .unknown);
    // Refused for a trial as for anything, with the same answer.
    try testing.expect(read(twice, .trial).refused == .twice);
    try testing.expect(read(twice, .site).refused == .on_site);
}
