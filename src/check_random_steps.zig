//! The steps `kissly check` makes up (`check_random.zig`): one run's,
//! from one seed, one after the other, each made from the database as the
//! steps before it left it. They are steps of a written test
//! (`check_steps.zig`), so that a run that fails can be kept as one.
//!
//! What it knows of the application is what the written tests send
//! (`check_random_inputs.zig`) and what the database holds between two
//! steps (`check_random_tables.zig`). What it does with that was measured
//! on bugs another person planted (`docs/plans/check.md`, "What the test
//! of the inputs found"), and each of these found one that the others
//! did not:
//!
//! - A place of a request that names a row is mostly given the key of
//!   one there is: of the table it was seen to name, and now and then of
//!   another table, of a row that is gone, or of none.
//! - A run leaves some actions out and sends others often, by weights of
//!   its own (swarm testing): what one action undoes, another needs many
//!   of.
//! - It acts again on what it has just touched, and sends the same
//!   request twice.
//! - Numbers are taken near those the rows and the schema's `CHECK`s
//!   hold; lists are made longer than usual, and the rows they lack are
//!   made first.
//!
//! No value is written that another run of the same steps would not
//! have: an id made here is a `$name`, and one the server made is read
//! back by a `let` before it is sent.

const std = @import("std");
const assert = std.debug.assert;
const check_failure = @import("check_failure.zig");
const check_random_endings = @import("check_random_endings.zig");
const check_random_inputs = @import("check_random_inputs.zig");
const check_random_tables = @import("check_random_tables.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const pack_name = @import("dte/pack_name.zig");
const sqlite = @import("dte/sqlite.zig");
const stdx = @import("stdx");

const json = std.json;
const Action = check_random_inputs.Action;
const Endings = check_random_endings.Endings;
const Inputs = check_random_inputs.Inputs;
const KeySet = check_random_tables.KeySet;
const Name = check_failure.Name;
const PRNG = stdx.PRNG;
const protocol = @import("dte/protocol.zig");
const writes_max = protocol.writes_max;
const Request = check_steps.Request;
const Row = check_random_tables.Row;
const Step = check_steps.Step;
const Tables = check_random_tables.Tables;

/// The most `$names` a run makes: below what a test may have
/// (`check_steps.names_max`), by more than one step makes. Past it a run
/// goes on with the rows it has.
const names_max = check_steps.names_max - 56;

/// The most written tests a run begins with, one after the other: a
/// fault that needs what two of them make is reached, and the run's own
/// requests, which follow, are still most of it.
const stories_max = 3;

/// The most steps of them together, of the 200 requests of a run.
const story_steps_max = 60;

/// How many rows are looked at of what a migration made, for each key:
/// their values are the same in every run, and are written as they are.
const rows_fixed_max = 64;

/// The workers that run at once before one is ended for certain: a run
/// that only asked for more would see what their ends do too seldom.
const workers_running_max = 4;

/// The most requests sent about one worker's row before it is ended, or
/// after: one is often refused, and more would be a run about one row.
const pursuit_requests_max = 3;

/// The most runs of crons a run's own time passes give, by their
/// intervals. What it bounds: how long a run takes, a millisecond or two
/// for each.
const cron_runs_max = 500;

/// The most runs of crons the time at a run's quiet end gives, whatever
/// the run has had: with a cron of every minute and one of every day,
/// a day would be 1,440 runs for each of the 32 runs.
const quiet_cron_runs_max = 64;

/// Of a hundred crons that a run makes late: those late by up to the
/// longest wait a server gives one after a run that failed
/// (`protocol.cron_backoff_max_ms`), and not by their interval at most.
/// Now and then: most crons never fail.
const late_long_percent = 12;

const words = [_][]const u8{
    "alder", "birch", "cedar", "elm", "fir", "hazel", "maple", "oak", "pine", "willow",
};

/// Of a hundred requests with a file in them, those whose file is added
/// first. The others say another text in its place, as somebody who writes
/// the request by hand does: the action has to take both.
const packs_first = 80;

/// The ways a value is chosen. Each run weighs them anew.
const Way = enum {
    old_existing,
    old_other,
    old_invented,
    old_deleted,
    new_invented,
    new_existing,
    new_other,
    number_seen,
    number_same,
    number_small,
    number_about,
    number_near,
    number_limit,
    number_extreme,
    string_seen,
    string_choice,
    string_word,
    string_other,
    string_same,
    string_part,
    string_special,
    string_empty,
    string_long,
    array_few,
    array_many,
};

/// A way and how often it is taken beside the others it is given with.
const Option = struct { Way, u32 };

/// What a run multiplies a weight by, in tenths: from a third to three
/// times, as many below one as above.
const weights_tenths = [_]u32{ 3, 4, 5, 6, 8, 10, 13, 16, 20, 25, 33 };

/// A row a request of this run changed, by one of its keys.
const Touched = struct {
    key: u32,
    value: []const u8,
    who: []const u8,
    /// The request that did it, by its place in `sent`, when it is one
    /// of the run's own.
    request: ?u32 = null,
};

/// A row's key as it was sent, which may be gone since.
const Known = struct { key: u32, value: []const u8, text: []const u8 };

const Choice = struct { action: *const Action, weight: u32 };

/// Rows to make first, by `maker`, for `choice` to name.
const Plan = struct {
    choice: *const Choice,
    maker: *const Choice,
    who: []const u8,
    key: u32,
    /// Null when it is the action's usual.
    length: ?u32,
    missing: u32,
    /// Nothing else about these requests is changed: a list of one length
    /// is there for the length.
    plain: bool,
};

/// What the values of one request are chosen by.
const Context = struct {
    action: *const Action,
    /// The keys it has named: an order's lines are of different products.
    used: std.StringHashMapUnmanaged(void) = .empty,
    /// The rows it has named, the last one last: what else it says is
    /// taken near what they hold.
    rows: std.ArrayListUnmanaged(Row) = .empty,
    focus: ?Touched = null,
    /// Named first, each once.
    prefer: []const []const u8 = &.{},
    /// How long its lists are, when that is settled.
    length: ?u32 = null,
    vary: u32,
    junk: u32,
    /// What a worker answers: the tests' own data, with new names for
    /// what it makes. A worker is the project's code, not a stranger's.
    worker: bool = false,
    /// The worker's id, as its step says it.
    worker_id: []const u8 = "",
    /// Who sends it, and so who adds its files.
    who: []const u8,
    /// The files its test adds.
    packs: []const check_steps.Packs = &.{},
    /// A worker would name a file it made, and the run has no name left
    /// to give it (`names_max`): this end is not to be given.
    pack_unnamed: bool = false,
};

/// A worker that runs, as the server has it.
pub const Running = struct { worker: []const u8, id: u128, seconds_left: u64 };

/// How a run ends one of the build's workers.
const WorkerPlan = struct {
    /// The ending this run was dealt (`Endings.planned`): the first it
    /// gives the worker.
    planned: u32,
    /// How many of the worker it has ended. Each gets the ending after
    /// the last one's, round and round: a worker that few requests ask
    /// for is ended a handful of times in a whole check, and chance
    /// would give that handful one ending twice and another never.
    given: u32 = 0,
    /// How many of them were followed to be ended again (`Pursuit`).
    twice_given: u32 = 0,
};

/// A worker seen running, and the request that asked for it: the place
/// in `sent` of the one made just before it began, when there is one.
const Ran = struct { place: u32, id: u128, request: ?u32 };

/// The requests sent next about one worker's row. A worker's end is
/// tried where it matters by them, and not when chance brings a request
/// to that row.
const Pursuit = struct {
    /// The worker, by its place in `endings`, and its id.
    place: u32,
    id: u128,
    row: Touched,
    /// The requests yet to send.
    left: u32,
    kind: Kind,
    /// `twice`: the ending it gets when it is asked for again, and
    /// whether it was.
    second: u32 = 0,
    asked: bool = false,
    /// `twice`: the request that asked for the worker, by its place in
    /// `sent`, until it has been sent again: before any of the requests
    /// left, or between them, or not.
    request: ?u32 = null,

    const Kind = enum {
        /// While the worker runs: what is done to an order while its
        /// bank is asked is done before the bank answers. The worker is
        /// ended after the requests.
        late,
        /// After the worker ended: a request that asks for it again for
        /// the same id (a retry) has it ended a second time.
        twice,
    };
};

/// A cron of the project.
pub const Cron = struct {
    name: []const u8,
    /// Its `// every`.
    interval_ms: u32,
};

/// Whether the crons of this run are late (`Generator.crons_late`): those of
/// the second half of a check's runs. Dealt and not drawn, so that half
/// of every check has the crons together, as written tests have them, and
/// is the half it was before a cron could be late. By halves and not by
/// every other run: a worker's first ending goes round by the run's
/// number (`Endings.planned`), and each half has every ending.
pub fn late_dealt(run: u32, runs_count: u32) bool {
    assert(runs_count >= 2);
    assert(runs_count % 2 == 0);
    return run % runs_count >= runs_count / 2;
}

pub const Generator = struct {
    /// The run's.
    arena: std.mem.Allocator,
    prng: PRNG,
    inputs: *const Inputs,
    tables: *Tables,
    request_body_max: u32,
    /// The project's.
    crons: []const Cron,
    endings: *const Endings,
    /// Which of the check's runs this is, of how many: its workers' first
    /// ends are dealt by it, and whether its crons are late.
    run: u32,
    runs_count: u32,

    choices: []Choice = &.{},
    ways: std.enums.EnumArray(Way, u32) = .initFill(10),
    people: std.ArrayListUnmanaged([]const u8) = .empty,
    /// Of a hundred: requests broken in their structure, values that are
    /// no ids changed, actions on what was just touched, requests sent
    /// again, workers ended.
    junk: u32 = 0,
    vary: u32 = 0,
    follow: u32 = 0,
    again: u32 = 0,
    ends: u32 = 0,
    /// Of a hundred: workers whose row is acted on before they are
    /// ended, and ends whose row is acted on after.
    late: u32 = 0,
    twice: u32 = 0,

    names: std.ArrayListUnmanaged(Name) = .empty,
    names_made: u32 = 0,
    /// The texts made for what a worker makes: each has its number.
    texts_made: u32 = 0,
    /// The texts that are the same in every run of these steps.
    fixed: std.StringHashMapUnmanaged(void) = .empty,
    known: std.ArrayListUnmanaged(Known) = .empty,
    touched: std.ArrayListUnmanaged(Touched) = .empty,
    sent: std.ArrayListUnmanaged(Request) = .empty,
    plan: ?Plan = null,
    /// By the place of each worker in `endings`.
    workers: []WorkerPlan = &.{},
    /// By the same: the actions whose requests asked for it in this run.
    askers: []std.ArrayListUnmanaged(*const Choice) = &.{},
    /// The workers that ran when the last steps were made.
    ran: std.ArrayListUnmanaged(Ran) = .empty,
    /// The last step made, when it is a request: its place in `sent`.
    request_last: ?u32 = null,
    pursuit: ?Pursuit = null,
    /// The quiet end's time has passed.
    quiet_passed: bool = false,
    cron_runs: u64 = 0,
    /// By the place of each cron in `crons`: the seconds this run made it
    /// late. Empty until `crons_late`.
    late_seconds: []const u32 = &.{},
    /// The steps being made: `let`s, then the one that uses them.
    made: std.ArrayListUnmanaged(Step) = .empty,

    /// `tables` are the run's, as its migrations left them.
    pub fn begin(generator: *Generator) !void {
        const arena = generator.arena;
        const prng = &generator.prng;
        assert(generator.choices.len == 0);
        for (&generator.ways.values) |*weight| weight.* = generator.weight_random();
        generator.junk = prng.range_inclusive(u32, 0, 25);
        generator.vary = prng.range_inclusive(u32, 30, 90);
        generator.follow = prng.range_inclusive(u32, 20, 80);
        generator.again = prng.range_inclusive(u32, 1, 10);
        generator.ends = prng.range_inclusive(u32, 5, 40);
        generator.late = prng.range_inclusive(u32, 20, 100);
        generator.twice = prng.range_inclusive(u32, 20, 100);

        const actions = generator.inputs.actions.values();
        assert(actions.len > 0);
        const choices = try arena.alloc(Choice, actions.len);
        const share = prng.range_inclusive(u32, 40, 100);
        var total: u32 = 0;
        for (choices, actions) |*choice, *action| {
            const sent = action.templates.items.len > 0 and generator.chance(share);
            choice.* = .{
                .action = action,
                .weight = if (sent) generator.weight_random() else 0,
            };
            total += choice.weight;
        }
        generator.choices = choices;
        try generator.workers_begin();
        // A story's actions at least: a test sends one.
        if (total == 0) for (choices) |*choice| {
            if (choice.action.templates.items.len > 0) choice.weight = 1;
        };
        for (generator.inputs.texts.keys()) |text| try generator.fixed.put(arena, text, {});
        for (0..generator.tables.keys.len) |key| try generator.rows_fixed_add(@intCast(key));
    }

    fn workers_begin(generator: *Generator) !void {
        const arena = generator.arena;
        assert(generator.workers.len == 0);
        const workers = try arena.alloc(WorkerPlan, generator.endings.workers.len);
        for (workers, generator.endings.workers, 0..) |*plan, *worker, index| {
            plan.* = .{ .planned = generator.endings.planned(@intCast(index), generator.run) };
            assert(plan.planned < worker.endings.len);
        }
        generator.workers = workers;
        generator.askers = try arena.alloc(std.ArrayListUnmanaged(*const Choice), workers.len);
        for (generator.askers) |*askers| askers.* = .empty;
    }

    /// How late this run's crons are: a `runs late` step for each that
    /// is, played before the run's own steps, so that it holds for all of
    /// them. A written test has every cron at the same moments unless it
    /// says otherwise, and a server never has: there each runs when the
    /// one before it has ended, a failed one waits, and they drift apart.
    /// So an action that trusts what another cron will have written by
    /// now meets here the time in which it has not.
    ///
    /// None in half the runs (`late_dealt`). Else, for each cron, whole
    /// seconds up to its interval, none among them; now and then up to
    /// the wait after a failed run. Both are waits a server's schedule
    /// has, and what a written test may say (`check_before.zig`,
    /// `late_range`).
    ///
    /// They are drawn from a stream of their own, begun from the run's
    /// without moving it. So every run draws for its requests what it
    /// drew before crons were made late, and a late run differs from
    /// what it was only from where a late cron changes what a request
    /// meets: what the requests found before, they find.
    pub fn crons_late(generator: *Generator) ![]const Step {
        assert(generator.choices.len > 0);
        assert(generator.late_seconds.len == 0);
        const seconds = try generator.arena.alloc(u32, generator.crons.len);
        @memset(seconds, 0);
        generator.late_seconds = seconds;
        if (!late_dealt(generator.run, generator.runs_count)) return &.{};
        generator.made = .empty;
        var run_stream = generator.prng;
        var prng = PRNG.from_seed(run_stream.int(u64));
        const backoff_seconds = protocol.cron_backoff_max_ms / std.time.ms_per_s;
        for (generator.crons, seconds) |*cron, *late_cron| {
            assert(cron.interval_ms >= protocol.cron_interval_min_ms);
            assert(cron.interval_ms <= protocol.cron_interval_max_ms);
            const interval_seconds = cron.interval_ms / std.time.ms_per_s;
            const most = if (prng.chance(PRNG.ratio(late_long_percent, 100)))
                @max(interval_seconds, backoff_seconds)
            else
                interval_seconds;
            late_cron.* = prng.range_inclusive(u32, 0, most);
            if (late_cron.* == 0) continue;
            try generator.step_add(.{ .runs_late = .{
                .cron = .{ .text = cron.name },
                .time = .{ .text = "" },
                .late = after_of(late_cron.*),
            } });
        }
        return generator.made.items;
    }

    fn rows_fixed_add(generator: *Generator, key: u32) !void {
        const arena = generator.arena;
        const count = try generator.tables.count(key);
        for (0..@min(count, rows_fixed_max)) |place| {
            const value = try generator.tables.at(arena, key, @intCast(place)) orelse continue;
            const row = try generator.tables.row(arena, key, value) orelse continue;
            for (row.fields) |*field| {
                if (field.cell == .text) try generator.fixed.put(arena, field.cell.text, {});
            }
        }
    }

    // =================================================================
    // The tests a run begins with
    // =================================================================

    /// The first steps of a few written tests, one test after the other,
    /// as they are written but for what they expect: what is there to
    /// act on. A `$name` that two of them use is another name in the
    /// second.
    pub fn stories(generator: *Generator) ![]const Step {
        const arena = generator.arena;
        const prng = &generator.prng;
        const all = generator.inputs.stories.items;
        assert(all.len > 0);
        var steps: std.ArrayListUnmanaged(Step) = .empty;
        var taken: std.StringHashMapUnmanaged(void) = .empty;
        const count = prng.range_inclusive(u32, 1, stories_max);
        for (0..count) |number| {
            const story = all[prng.index(all)];
            const length = prng.range_inclusive(usize, 0, story.len);
            var renamed: std.StringHashMapUnmanaged([]const u8) = .empty;
            for (story[0..length], 0..) |*step, index| {
                if (steps.items.len == story_steps_max) break;
                const first = number == 0 and index == 0;
                if (step.action == .at and !first) continue;
                if (step.action == .expect) continue;
                // How late a cron runs is the run's own (`crons_late`).
                if (step.action == .runs_late) continue;
                if (step.action == .after) {
                    if (!generator.time_passes(step.action.after.seconds())) break;
                }
                try generator.names_rename(&step.action, &taken, &renamed);
                if (taken.count() + renamed.count() > names_max) break;
                const who: ?check_steps.Word = switch (step.action) {
                    .request => |*request| request.who,
                    .packs => |*packs| packs.who,
                    else => null,
                };
                if (who) |known| if (!try generator.person_add(known.text)) break;
                try steps.append(arena, .{
                    .line = .{ .text = "" },
                    .action = try story_action(arena, &step.action, &renamed),
                });
            }
            var names = renamed.valueIterator();
            while (names.next()) |name| try taken.put(arena, name.*, {});
        }
        try generator.people_fill();
        return steps.items;
    }

    /// The names a step uses first, each given the one it has in this
    /// run.
    fn names_rename(
        generator: *Generator,
        action: *const check_steps.Action,
        taken: *const std.StringHashMapUnmanaged(void),
        renamed: *std.StringHashMapUnmanaged([]const u8),
    ) !void {
        const arena = generator.arena;
        var texts: stdx.BoundedArrayType([]const u8, 3) = .{};
        switch (action.*) {
            .request => |*request| {
                texts.push(request.path.text);
                if (request.body) |body| texts.push(body.text);
            },
            .let => |*let| {
                texts.push(try std.mem.concat(arena, u8, &.{ "$", let.name.text }));
                texts.push(let.sql.text);
            },
            .worker_end => |*end| if (end.ending == .named) {
                if (end.ending.named.data) |data| texts.push(data.text);
            },
            .packs => |*packs| texts.push(
                try std.mem.concat(arena, u8, &.{ "$", packs.name.text }),
            ),
            .expect, .at, .after, .runs_late => {},
            .plays, .page => unreachable,
        }
        for (texts.const_slice()) |text| {
            var pos: usize = 0;
            while (check_steps.name_next(text, pos)) |found| {
                pos = found.end;
                const name = text[found.start + 1 .. found.end];
                if (renamed.contains(name)) continue;
                var own = name;
                // Bounded: each number is one more than those taken.
                var number: u32 = 2;
                while (name_taken(own, taken, renamed)) : (number += 1) {
                    const base = name[0..@min(name.len, check_steps.name_size_max - 4)];
                    own = try std.fmt.allocPrint(arena, "{s}_{d}", .{ base, number });
                }
                try renamed.put(arena, name, own);
            }
        }
    }

    fn name_taken(
        name: []const u8,
        taken: *const std.StringHashMapUnmanaged(void),
        renamed: *const std.StringHashMapUnmanaged([]const u8),
    ) bool {
        if (taken.contains(name)) return true;
        var names = renamed.valueIterator();
        while (names.next()) |other| if (std.mem.eql(u8, other.*, name)) return true;
        return false;
    }

    /// False when the run has as many people as a test may.
    fn person_add(generator: *Generator, name: []const u8) !bool {
        for (generator.people.items) |known| if (std.mem.eql(u8, known, name)) return true;
        if (generator.people.items.len == check_steps.people_max) return false;
        try generator.people.append(generator.arena, name);
        return true;
    }

    /// Two people of the tests at least, and one who has done nothing.
    fn people_fill(generator: *Generator) !void {
        for (generator.inputs.people.keys()) |known| {
            if (generator.people.items.len >= 2) break;
            assert(try generator.person_add(known));
        }
        const newcomers = [_][]const u8{ "zoe", "newcomer", "stranger" };
        for (newcomers) |name| {
            if (generator.inputs.people.contains(name)) continue;
            _ = try generator.person_add(name);
            break;
        }
        assert(generator.people.items.len > 0);
    }

    // =================================================================
    // The steps of its own
    // =================================================================

    /// The next steps: `let`s it needs, then one request, one worker's
    /// end or one passing of time. `names` are those of the run, with
    /// their values as they are.
    pub fn next(
        generator: *Generator,
        names: []const Name,
        running: []const Running,
    ) ![]const Step {
        generator.made = .empty;
        generator.names = .empty;
        try generator.names.appendSlice(generator.arena, names);
        try generator.running_see(running);
        generator.request_last = null;
        if (generator.plan == null and generator.pursuit != null) {
            if (try generator.pursuit_next(running)) return generator.made.items;
        }
        if (generator.plan == null and running.len > 0) {
            if (running.len >= workers_running_max or generator.chance(generator.ends)) {
                if (try generator.worker_end(running)) return generator.made.items;
            }
        }
        if (generator.plan == null and generator.chance(2)) {
            if (try generator.time_pass()) return generator.made.items;
        }
        // Twice at most: a plan made in the first is begun in the second.
        for (0..2) |_| {
            if (try generator.request_next()) |request| {
                generator.request_last = @intCast(generator.sent.items.len);
                try generator.sent.append(generator.arena, request);
                try generator.step_add(.{ .request = request });
                return generator.made.items;
            }
        }
        unreachable;
    }

    /// The next step of a run's quiet end, when it sends no more
    /// requests: a worker that still runs is ended, with the ending whose
    /// turn it is, so that none is left to an answer nobody sees; when
    /// none runs, time passes once, for the crons to run on what the ends
    /// left. Then nothing.
    pub fn quiet(
        generator: *Generator,
        names: []const Name,
        running: []const Running,
    ) ![]const Step {
        generator.made = .empty;
        generator.names = .empty;
        try generator.names.appendSlice(generator.arena, names);
        generator.pursuit = null;
        for (running) |run| {
            if (try generator.worker_end_last(run)) return generator.made.items;
        }
        if (generator.quiet_passed) return &.{};
        generator.quiet_passed = true;
        const after = generator.quiet_after() orelse return &.{};
        try generator.step_add(.{ .after = after });
        return generator.made.items;
    }

    /// The time after which every cron has run once, however late this
    /// run made it; when that is more runs than the quiet end may have,
    /// the time of the shortest. Null when the project has no cron.
    fn quiet_after(generator: *Generator) ?check_steps.After {
        var longest: u64 = 0;
        var shortest: u64 = std.math.maxInt(u64);
        for (generator.crons, 0..) |*cron, place| {
            const late_ms = if (generator.late_seconds.len == 0)
                0
            else
                @as(u64, generator.late_seconds[place]) * std.time.ms_per_s;
            longest = @max(longest, cron.interval_ms + late_ms);
            shortest = @min(shortest, cron.interval_ms + late_ms);
        }
        if (longest == 0) return null;
        for ([_]u64{ longest, shortest }) |time_ms| {
            const seconds = stdx.div_ceil(time_ms, std.time.ms_per_s);
            var runs: u64 = 0;
            for (generator.crons) |*cron| runs += seconds * std.time.ms_per_s / cron.interval_ms;
            if (runs > quiet_cron_runs_max) continue;
            assert(seconds <= check_steps.after_seconds_max);
            return after_of(@intCast(seconds));
        }
        return null;
    }

    /// What a request did, when it wrote: the rows it named are those to
    /// act on next.
    pub fn observe(
        generator: *Generator,
        who: []const u8,
        action_name: []const u8,
        path: []const u8,
        body: ?[]const u8,
    ) !void {
        const arena = generator.arena;
        const action = generator.inputs.actions.getPtr(action_name) orelse return;
        const value = if (body) |text| try check_random_inputs.json_read(arena, text) else null;
        for (try check_random_inputs.places_of_value(arena, path, value)) |*found| {
            const place = action.names(found.place) orelse continue;
            var keys = (try generator.tables.holders(found.value)).iterate();
            while (keys.next()) |key| {
                if (!place.keys.is_set(key)) continue;
                try generator.touched.append(arena, .{
                    .key = @intCast(key),
                    .value = found.value,
                    .who = who,
                    .request = generator.request_last,
                });
            }
        }
    }

    fn step_add(generator: *Generator, action: check_steps.Action) !void {
        try generator.made.append(generator.arena, .{ .line = .{ .text = "" }, .action = action });
    }

    fn time_pass(generator: *Generator) !bool {
        const afters = generator.inputs.afters.items;
        if (afters.len == 0) return false;
        const after = afters[generator.prng.index(afters)];
        if (!generator.time_passes(after.seconds())) return false;
        try generator.step_add(.{ .after = after });
        return true;
    }

    /// Whether so much time may pass in this run yet: each cron runs at
    /// each of its times in it.
    fn time_passes(generator: *Generator, seconds: u64) bool {
        var runs: u64 = 0;
        for (generator.crons) |*cron| {
            assert(cron.interval_ms > 0);
            runs += seconds * std.time.ms_per_s / cron.interval_ms;
        }
        if (generator.cron_runs + runs > cron_runs_max) return false;
        generator.cron_runs += runs;
        return true;
    }

    /// Which workers began since the last steps were made: the request
    /// made then asked for them. One of them may be pursued (`late`).
    fn running_see(generator: *Generator, running: []const Running) !void {
        const arena = generator.arena;
        var ran: std.ArrayListUnmanaged(Ran) = .empty;
        for (running) |*run| {
            const place = generator.endings.index_of(run.worker).?;
            const before: ?Ran = for (generator.ran.items) |*seen| {
                if (seen.place == place and seen.id == run.id) break seen.*;
            } else null;
            if (before) |seen| {
                try ran.append(arena, seen);
                continue;
            }
            try ran.append(arena, .{
                .place = place,
                .id = run.id,
                .request = generator.request_last,
            });
            if (generator.request_last) |request| try generator.asker_add(place, request);
            if (generator.pursuit) |*pursuit| {
                if (pursuit.kind != .twice) continue;
                if (pursuit.place == place and pursuit.id == run.id) pursuit.asked = true;
                continue;
            }
            if (!generator.chance(generator.late)) continue;
            const row = try generator.row_of(run.id) orelse continue;
            generator.pursuit = .{
                .place = place,
                .id = run.id,
                .row = row,
                .left = generator.prng.range_inclusive(u32, 1, pursuit_requests_max),
                .kind = .late,
            };
        }
        generator.ran = ran;
    }

    fn asker_add(generator: *Generator, place: u32, request: u32) !void {
        const name = generator.sent.items[request].expected.action.text;
        const asker = for (generator.choices) |*choice| {
            if (std.mem.eql(u8, choice.action.name, name)) break choice;
        } else return;
        for (generator.askers[place].items) |known| if (known == asker) return;
        try generator.askers[place].append(generator.arena, asker);
    }

    /// The row a worker's id names, and who wrote to it last; null when
    /// no table has it.
    fn row_of(generator: *Generator, id: u128) !?Touched {
        const digits = try std.fmt.allocPrint(generator.arena, "{x:0>32}", .{id});
        var from = generator.touched.items.len;
        while (from > 0) {
            from -= 1;
            const touched = generator.touched.items[from];
            if (std.mem.eql(u8, touched.value, digits)) return touched;
        }
        const keys = try generator.tables.holders(digits);
        if (keys.count() == 0) return null;
        return .{ .key = generator.key_random(keys), .value = digits, .who = generator.person() };
    }

    /// The next step of what is pursued. False when it is over and no
    /// step was made.
    fn pursuit_next(generator: *Generator, running: []const Running) !bool {
        const pursuit = &generator.pursuit.?;
        const runs: ?Running = for (running) |*run| {
            if (run.id != pursuit.id) continue;
            if (generator.endings.index_of(run.worker).? == pursuit.place) break run.*;
        } else null;
        const kind = pursuit.kind;
        if (kind == .twice and pursuit.asked) {
            const second = pursuit.second;
            generator.pursuit = null;
            // Two alike cannot be told apart by a step: neither is ended.
            const again = runs orelse return false;
            return try generator.worker_end_how(again, second);
        }
        if (kind == .late and runs == null) {
            generator.pursuit = null;
            return false;
        }
        if (pursuit.left == 0) {
            generator.pursuit = null;
            if (kind == .late) return try generator.worker_end_turn(runs.?);
            return false;
        }
        pursuit.left -= 1;
        // The request that asked for the worker, again now that it has
        // ended, as it was sent: straight after the end, or after the
        // other requests about its row, which is a delivery come late.
        if (pursuit.request) |asking| {
            if (generator.chance(50)) {
                pursuit.request = null;
                var request = generator.sent.items[asking];
                generator.again_who(&request);
                generator.request_last = @intCast(generator.sent.items.len);
                try generator.sent.append(generator.arena, request);
                try generator.step_add(.{ .request = request });
                return true;
            }
        }
        const choice = try generator.pursuit_choice(pursuit) orelse {
            generator.pursuit = null;
            return false;
        };
        const who = if (generator.chance(80)) pursuit.row.who else generator.person();
        var context: Context = .{
            .action = choice.action,
            .vary = generator.vary,
            .junk = 0,
            .focus = pursuit.row,
            .who = who,
        };
        const request = try generator.request_make(&context, who);
        generator.request_last = @intCast(generator.sent.items.len);
        try generator.sent.append(generator.arena, request);
        try generator.step_add(.{ .request = request });
        return true;
    }

    /// An action that names the pursued row: after an end, half the time
    /// one that was seen to ask for the worker, whatever this run's
    /// weights are.
    fn pursuit_choice(generator: *Generator, pursuit: *const Pursuit) !?*const Choice {
        const askers = generator.askers[pursuit.place].items;
        if (pursuit.kind == .twice and askers.len > 0 and generator.chance(50)) {
            const from = generator.prng.index(askers);
            for (0..askers.len) |turn| {
                const asker = askers[(from + turn) % askers.len];
                if (place_naming(asker.action, pursuit.row.key, false) != null) return asker;
            }
        }
        return try generator.choice_naming(pursuit.row.key);
    }

    /// End a worker: the first of its kind as this run was dealt, each
    /// after it with the next of its endings. False when it is not known
    /// what its id is called.
    fn worker_end(generator: *Generator, running: []const Running) !bool {
        return try generator.worker_end_turn(generator.running_choose(running));
    }

    /// End this one with the ending whose turn it is. Its row may be
    /// pursued after it (`twice`): with the ending it would get if it is
    /// asked for again, the same one first, then the one after it, so
    /// that the runs come to every pair.
    fn worker_end_turn(generator: *Generator, chosen: Running) !bool {
        const place = generator.endings.index_of(chosen.worker).?;
        const count: u32 = @intCast(generator.endings.workers[place].endings.len);
        const plan = &generator.workers[place];
        const how = (plan.planned + plan.given) % count;
        if (!try generator.worker_end_last(chosen)) return false;
        if (generator.pursuit != null or !generator.chance(generator.twice)) return true;
        const row = try generator.row_of(chosen.id) orelse return true;
        const shift = (generator.run / count + plan.twice_given) % count;
        plan.twice_given += 1;
        generator.pursuit = .{
            .place = place,
            .id = chosen.id,
            .row = row,
            .left = generator.prng.range_inclusive(u32, 1, pursuit_requests_max),
            .kind = .twice,
            .second = (how + shift) % count,
            .request = for (generator.ran.items) |*seen| {
                if (seen.place == place and seen.id == chosen.id) break seen.request;
            } else null,
        };
        return true;
    }

    /// End this one with the ending whose turn it is, and nothing after.
    fn worker_end_last(generator: *Generator, chosen: Running) !bool {
        const place = generator.endings.index_of(chosen.worker).?;
        const count: u32 = @intCast(generator.endings.workers[place].endings.len);
        const plan = &generator.workers[place];
        if (!try generator.worker_end_how(chosen, (plan.planned + plan.given) % count)) {
            return false;
        }
        plan.given += 1;
        return true;
    }

    fn worker_end_how(generator: *Generator, chosen: Running, how_place: u32) !bool {
        const arena = generator.arena;
        const place = generator.endings.index_of(chosen.worker).?;
        const worker = &generator.endings.workers[place];
        const digits = try std.fmt.allocPrint(arena, "{x:0>32}", .{chosen.id});
        const id = check_failure.name_of(generator.names.items, digits) orelse return false;

        var how = worker.endings[how_place];
        // The run has had its time: the application is told the same of
        // one whose process was lost.
        if (how == .timed_out and !generator.time_passes(chosen.seconds_left)) how = .no_answer;
        const failure: check_steps.Word = .{ .text = worker.failure };
        const ending: check_steps.Ending = switch (how) {
            .threw => .{ .threw = failure },
            .no_answer => .{ .no_answer = failure },
            .timed_out => .{ .timed_out = failure },
            // A run that has no name left for a file the worker would make
            // is not given another in its place: no worker does that. It is
            // told what one is whose process was lost.
            .named => |action| try generator.ending_named(worker.name, action, id, digits) orelse
                .{ .no_answer = failure },
        };
        try generator.step_add(.{ .worker_end = .{
            .worker = .{ .text = worker.name },
            .id = .{ .text = id },
            .ending = ending,
            .given = null,
            .status = .{ .text = "ok" },
        } });
        return true;
    }

    /// One whose kind has not had the ending it was dealt, when there is
    /// one: the plan first.
    fn running_choose(generator: *Generator, running: []const Running) Running {
        assert(running.len > 0);
        var first: u32 = 0;
        for (running) |*run| {
            const place = generator.endings.index_of(run.worker).?;
            if (generator.workers[place].given == 0) first += 1;
        }
        if (first == 0) return running[generator.prng.index(running)];
        var nth = generator.prng.int_inclusive(u32, first - 1);
        for (running) |*run| {
            const place = generator.endings.index_of(run.worker).?;
            if (generator.workers[place].given > 0) continue;
            if (nth == 0) return run.*;
            nth -= 1;
        }
        unreachable;
    }

    /// An action the worker names, with the data of one of the tests
    /// that end it so: the ids renamed to this run's, nothing else
    /// changed. Null when its data has a file and the run no name for it.
    fn ending_named(
        generator: *Generator,
        worker: []const u8,
        action_name: []const u8,
        id: []const u8,
        digits: []const u8,
    ) !?check_steps.Ending {
        const arena = generator.arena;
        var fitting: std.ArrayListUnmanaged(*const check_random_inputs.WorkerEnd) = .empty;
        for (generator.inputs.worker_ends.items) |*end| {
            if (end.ending != .named) continue;
            if (!std.mem.eql(u8, end.worker, worker)) continue;
            if (!std.mem.eql(u8, end.ending.named.action.text, action_name)) continue;
            try fitting.append(arena, end);
        }
        // It is among the worker's endings because a test shows it.
        assert(fitting.items.len > 0);
        const template = fitting.items[generator.prng.index(fitting.items)];
        var ending = template.ending;
        const data = template.data orelse return ending;
        // What the test calls the worker's id is this one's.
        const own = try name_replaced(arena, data, template.id, id);
        ending.named.data = .{ .text = try generator.worker_data(
            action_name,
            own,
            id,
            digits,
            template.packs,
        ) orelse return null };
        return ending;
    }

    /// The data a worker gives the action it names, from a test's: the
    /// rows it names are this run's, and what it makes (a charge's id,
    /// which the table lets one order have) is made anew, so that no two
    /// ends of a run say the same. `id` is the worker's, as the data
    /// names it, and `packs` the files that the test it is from adds.
    /// Null when the run has no name left for one of them.
    fn worker_data(
        generator: *Generator,
        action_name: []const u8,
        data: json.Value,
        id: []const u8,
        digits: []const u8,
        packs: []const check_steps.Packs,
    ) !?[]const u8 {
        const arena = generator.arena;
        // Nothing was learned of an action whose data names no row: its
        // ids are then new ones.
        const action = generator.inputs.actions.getPtr(action_name) orelse unlearned: {
            const unlearned = try arena.create(Action);
            unlearned.* = .{ .name = action_name, .fields = .init(arena) };
            break :unlearned unlearned;
        };
        var context: Context = .{
            .action = action,
            .vary = 0,
            .junk = 0,
            .worker = true,
            .worker_id = try std.mem.concat(arena, u8, &.{ "$", id }),
            .who = generator.person(),
            .packs = packs,
        };
        try context.used.put(arena, digits, {});
        const made = try generator.value_make(&context, "body", data);
        if (context.pack_unnamed) return null;
        return try data_text(arena, made);
    }

    /// A written test's end of a worker, as a run that begins with that
    /// test plays it: its data made this run's, as that of an end of the
    /// run's own is, after the `let`s that needs. Written as it is in
    /// two tests, one charge would be two orders' here, and the table's
    /// refusal a mistake of the run's and not of the application's.
    /// `names` are the run's, with their values.
    pub fn story_end(
        generator: *Generator,
        names: []const Name,
        end: *const check_steps.WorkerEnd,
    ) ![]const Step {
        generator.made = .empty;
        generator.names = .empty;
        try generator.names.appendSlice(generator.arena, names);
        var copy = end.*;
        // With no value, no request of the run named it: the step will
        // do nothing, as it is.
        const digits: ?[]const u8 = for (names) |*name| {
            if (!std.mem.eql(u8, name.name, end.id.text)) continue;
            if (name.value == .text) break name.value.text;
        } else null;
        if (digits != null and end.ending == .named) if (end.ending.named.data) |data| {
            copy.ending.named.data = .{
                .text = try generator.worker_data(
                    end.ending.named.action.text,
                    try check_random_inputs.json_read(generator.arena, data.text),
                    end.id.text,
                    digits.?,
                    // The run has added them already, by names of its own.
                    &.{},
                ) orelse data.text,
            };
        };
        try generator.step_add(.{ .worker_end = copy });
        return generator.made.items;
    }

    /// Null when it chose to make rows first (`plan`): ask again.
    fn request_next(generator: *Generator) !?Request {
        const prng = &generator.prng;
        const sent = generator.sent.items;
        if (generator.plan == null and sent.len > 0 and generator.chance(generator.again)) {
            var request = switch (prng.int_inclusive(u32, 2)) {
                // Straight after its answer: a button pressed twice.
                0 => sent[sent.len - 1],
                // After other requests wrote to its row: a service that
                // delivers late.
                1 => generator.sent_overtaken() orelse sent[sent.len - 1],
                else => sent[sent.len - 1 - prng.index(sent[0..@min(sent.len, 4)])],
            };
            generator.again_who(&request);
            return request;
        }
        var who = generator.person();
        var focus: ?Touched = null;
        var choice: ?*const Choice = null;
        if (generator.plan == null and generator.chance(generator.follow)) {
            focus = generator.touched_late(5);
            if (focus) |touched| choice = try generator.choice_naming(touched.key);
            if (choice == null) focus = null;
            if (focus != null and generator.chance(70)) who = focus.?.who;
        }
        var context: Context = .{
            .action = undefined,
            .vary = generator.vary,
            .junk = generator.junk,
            .focus = focus,
            .who = who,
        };
        if (generator.plan) |*plan| {
            who = plan.who;
            if (plan.plain) {
                context.vary = 0;
                context.junk = 0;
            }
            if (plan.missing > 0) {
                plan.missing -= 1;
                choice = plan.maker;
            } else {
                choice = plan.choice;
                context.length = plan.length;
                context.prefer = try generator.touched_values(plan.key, plan.length orelse 1);
                generator.plan = null;
            }
        } else if (generator.chance(15)) {
            const longer = choice orelse generator.choice_random();
            generator.plan = try generator.long_list(longer, who);
            if (generator.plan != null) return null;
        }
        const chosen = choice orelse generator.choice_random();
        if (generator.plan == null and generator.chance(80)) {
            generator.plan = try generator.row_missing(chosen, who);
            if (generator.plan != null) return null;
        }
        context.action = chosen.action;
        context.who = who;
        return try generator.request_make(&context, who);
    }

    /// Who sends a request again: the one who sent it, or now and then
    /// another. A browser that never got its answer sends again with the
    /// cookie it had before, which no step can say; another browser with
    /// the same request stands in for it.
    fn again_who(generator: *Generator, request: *Request) void {
        if (generator.chance(20)) request.who = .{ .text = generator.person() };
    }

    /// A request of this run that wrote to a row which a later request
    /// of it wrote to as well; null when there is none among the last.
    fn sent_overtaken(generator: *Generator) ?Request {
        const touched = generator.touched.items;
        if (touched.len < 2) return null;
        const late = touched[touched.len - @min(touched.len, 16) ..];
        const from = generator.prng.index(late);
        for (0..late.len) |turn| {
            const last = &late[(from + turn) % late.len];
            const after = last.request orelse continue;
            var index = touched.len;
            while (index > 0) {
                index -= 1;
                const first = &touched[index];
                const before = first.request orelse continue;
                if (before >= after or first.key != last.key) continue;
                if (!std.mem.eql(u8, first.value, last.value)) continue;
                return generator.sent.items[before];
            }
        }
        return null;
    }

    fn person(generator: *Generator) []const u8 {
        const people = generator.people.items;
        return people[generator.prng.index(people)];
    }

    /// One of the last `count` rows touched.
    fn touched_late(generator: *Generator, count: usize) ?Touched {
        const touched = generator.touched.items;
        if (touched.len == 0) return null;
        const late = touched[touched.len - @min(touched.len, count) ..];
        return late[generator.prng.index(late)];
    }

    fn touched_values(generator: *Generator, key: u32, count: u32) ![]const []const u8 {
        var values: std.ArrayListUnmanaged([]const u8) = .empty;
        var from = generator.touched.items.len;
        while (from > 0 and values.items.len < count) {
            from -= 1;
            const touched = &generator.touched.items[from];
            if (touched.key == key) try values.append(generator.arena, touched.value);
        }
        return values.items;
    }

    fn choice_random(generator: *Generator) *const Choice {
        var total: u64 = 0;
        for (generator.choices) |*choice| total += choice.weight;
        assert(total > 0);
        var at = generator.prng.int_inclusive(u64, total - 1);
        for (generator.choices) |*choice| {
            if (at < choice.weight) return choice;
            at -= choice.weight;
        }
        unreachable;
    }

    /// An action whose requests name a row by this key; null when this
    /// run sends none.
    fn choice_naming(generator: *Generator, key: u32) !?*const Choice {
        var total: u64 = 0;
        for (generator.choices) |*choice| {
            if (place_naming(choice.action, key, false) != null) total += choice.weight;
        }
        if (total == 0) return null;
        var at = generator.prng.int_inclusive(u64, total - 1);
        for (generator.choices) |*choice| {
            if (place_naming(choice.action, key, false) == null) continue;
            if (at < choice.weight) return choice;
            at -= choice.weight;
        }
        unreachable;
    }

    /// The row an action names made first, when its table has none; null
    /// when none is missing, or nothing makes one.
    fn row_missing(generator: *Generator, choice: *const Choice, who: []const u8) !?Plan {
        for (choice.action.held.keys()) |place| {
            const names = choice.action.names(place) orelse continue;
            if (names.fresh) continue;
            const key = generator.key_random(names.keys);
            if (try generator.tables.count(key) > 0) continue;
            const maker = generator.maker_of(key) orelse continue;
            return .{
                .choice = choice,
                .maker = maker,
                .who = who,
                .key = key,
                .length = null,
                .missing = 1,
                .plain = generator.chance(70),
            };
        }
        return null;
    }

    /// An action whose requests name rows it makes, by this key.
    fn maker_of(generator: *Generator, key: u32) ?*const Choice {
        for (generator.choices) |*choice| {
            if (choice.action.templates.items.len == 0) continue;
            if (place_naming(choice.action, key, true) != null) return choice;
        }
        return null;
    }

    /// A list of rows' keys longer than usual, and the rows it lacks made
    /// first, by an action that makes such rows; null when the action
    /// takes no such list.
    fn long_list(generator: *Generator, choice: *const Choice, who: []const u8) !?Plan {
        const place = for (choice.action.held.keys()) |place| {
            if (std.mem.indexOf(u8, place, "[]") == null) continue;
            const found = choice.action.names(place) orelse continue;
            if (!found.fresh) break place;
        } else return null;
        const key = generator.key_random(choice.action.names(place).?.keys);
        const maker = generator.maker_of(key) orelse return null;
        const length = if (generator.prng.boolean())
            lengths_edge[generator.prng.index(&lengths_edge)]
        else
            generator.prng.range_inclusive(u32, 2, list_length_max);
        return .{
            .choice = choice,
            .maker = maker,
            .who = who,
            .key = key,
            .length = length,
            .missing = length,
            .plain = generator.chance(70),
        };
    }

    fn request_make(generator: *Generator, context: *Context, who: []const u8) !Request {
        const arena = generator.arena;
        const action = context.action;
        const templates = action.templates.items;
        const template = &templates[generator.prng.index(templates)];
        context.packs = template.packs;
        const path = try generator.path_make(context, template.path);
        var body: ?[]const u8 = null;
        if (template.body) |recorded| {
            var fields = try json_copy(arena, recorded);
            // A field this action was sent another time.
            for (action.fields.keys(), action.fields.values()) |name, field| {
                if (fields.object.contains(name) or !generator.chance(30)) continue;
                try fields.object.put(name, field);
            }
            var made = try generator.value_make(context, "body", fields);
            if (generator.chance(context.junk)) try generator.break_structure(&made);
            const text = try data_text(arena, made);
            // A longer one is answered by the server, before any handler.
            body = if (text.len <= generator.request_body_max) text else "{}";
        }
        return .{
            .who = .{ .text = who },
            .method = template.method,
            .path = .{ .text = path },
            .body = if (body) |text| .{ .text = text } else null,
            .expected = .{ .action = .{ .text = action.name }, .status = .{ .text = "ok" } },
            .page = &.{},
        };
    }

    fn path_make(generator: *Generator, context: *Context, recorded: []const u8) ![]const u8 {
        const arena = generator.arena;
        const question = std.mem.indexOfScalar(u8, recorded, '?') orelse recorded.len;
        var path: std.ArrayListUnmanaged(u8) = .empty;
        var parts = std.mem.splitScalar(u8, recorded[0..question], '/');
        var number: u32 = 0;
        while (parts.next()) |part| : (number += 1) {
            if (number > 0) try path.append(arena, '/');
            if (check_random_inputs.id_or_name(part)) {
                const place = try std.fmt.allocPrint(arena, "path.{d}", .{number});
                const text = (try generator.key_text(context, place, part)).?;
                try path_text_write(path.writer(arena), text);
            } else {
                try path.appendSlice(arena, part);
            }
        }
        if (question == recorded.len) return path.items;
        const path_size = path.items.len;
        var fields = std.mem.tokenizeScalar(u8, recorded[question + 1 ..], '&');
        while (fields.next()) |field| {
            try path.append(arena, if (path.items.len == path_size) '?' else '&');
            const equals = std.mem.indexOfScalar(u8, field, '=') orelse {
                try path.appendSlice(arena, field);
                continue;
            };
            const place = try std.mem.concat(arena, u8, &.{ "query.", field[0..equals] });
            const text = std.Uri.percentDecodeInPlace(try arena.dupe(u8, field[equals + 1 ..]));
            try path.appendSlice(arena, field[0 .. equals + 1]);
            const made = try generator.value_make(context, place, .{ .string = text });
            try path_text_write(path.writer(arena), made.string);
        }
        // What the server reads of a request's headers.
        return if (path.items.len <= path_size_max) path.items else path.items[0..path_size];
    }

    // =================================================================
    // Which row a value names
    // =================================================================

    /// The text of a place that names a row, or that holds an id; null
    /// for any other: it is a text (`string_make`).
    fn key_text(
        generator: *Generator,
        context: *Context,
        place: []const u8,
        recorded: []const u8,
    ) !?[]const u8 {
        if (context.worker and std.mem.eql(u8, recorded, context.worker_id)) return recorded;
        if (try generator.pack_text(context, recorded)) |text| return text;
        const found = context.action.names(place) orelse {
            if (!check_random_inputs.id_or_name(recorded)) return null;
            // A code or a token that its test read back: the one of the
            // row this request names.
            if (generator.chance(80)) {
                if (try generator.row_text(context, column_of(place))) |text| return text;
            }
            if (!context.worker and generator.recorded_kept(recorded)) return recorded;
            if (context.worker) return try generator.invented(recorded, null);
            return try generator.any_text(context) orelse
                try generator.invented(recorded, null);
        };
        const key = generator.key_random(found.keys);
        if (context.worker) return if (found.fresh)
            try generator.worker_made(recorded, key)
        else
            try generator.existing_text(context, key) orelse try generator.invented(recorded, key);
        if (context.focus) |focus| if (!found.fresh and found.keys.is_set(focus.key)) {
            if (!context.used.contains(focus.value) and generator.chance(90)) {
                const text = try generator.named(context, focus.key, focus.value);
                if (text) |known| return known;
            }
        };
        const way = if (found.fresh) generator.way_choose(&.{
            .{ .new_invented, 120 }, .{ .new_existing, 15 }, .{ .new_other, 12 },
        }) else generator.way_choose(&.{
            .{ .old_existing, 140 }, .{ .old_other, 7 }, .{ .old_invented, 7 },
            .{ .old_deleted, 5 },
        });
        const text = switch (way) {
            .new_existing, .old_existing => try generator.existing_text(context, key),
            .new_other, .old_other => try generator.other_text(context, recorded),
            .old_deleted => try generator.deleted_text(key),
            .new_invented, .old_invented => null,
            else => unreachable,
        };
        return text orelse try generator.invented(recorded, key);
    }

    /// The name of a file like the one this place names in its test, which
    /// a step before this one adds; null when it names none, or this one is
    /// to have another text.
    fn pack_text(
        generator: *Generator,
        context: *Context,
        recorded: []const u8,
    ) !?[]const u8 {
        const arena = generator.arena;
        if (context.worker and generator.pack_known(recorded)) return recorded;
        const packs = packs_find(context, recorded) orelse return null;
        // What a worker made is there: it is the project's own code.
        if (!context.worker and !generator.chance(packs_first)) return null;
        const name = try generator.name_new(packs.name.text) orelse {
            if (context.worker) context.pack_unnamed = true;
            return null;
        };
        const text = try std.mem.concat(arena, u8, &.{ "$", name });
        var step = packs.*;
        step.who = .{ .text = context.who };
        step.name = .{ .text = name };
        try generator.step_add(.{ .packs = step });
        // What it is called is known once it is there. Until then nothing in
        // a row is equal to it.
        try generator.names.append(arena, .{
            .name = name,
            .shown = name,
            .value = .{ .text = text },
        });
        return text;
    }

    /// Whether this is the `$name` of a file that this run has added: a
    /// story's, whose own steps came before its worker's end.
    fn pack_known(generator: *const Generator, recorded: []const u8) bool {
        if (recorded.len < 2 or recorded[0] != '$') return false;
        for (generator.names.items) |*name| {
            if (!std.mem.eql(u8, name.name, recorded[1..])) continue;
            return name.value == .text and
                std.mem.startsWith(u8, name.value.text, pack_name.prefix);
        }
        return false;
    }

    /// The file a test adds under this `$name`: its own test's first, then
    /// one of another test that sends this action.
    fn packs_find(context: *const Context, recorded: []const u8) ?*const check_steps.Packs {
        if (recorded.len < 2 or recorded[0] != '$') return null;
        for (context.packs) |*packs| {
            if (std.mem.eql(u8, packs.name.text, recorded[1..])) return packs;
        }
        for (context.action.templates.items) |*template| for (template.packs) |*packs| {
            if (std.mem.eql(u8, packs.name.text, recorded[1..])) return packs;
        };
        return null;
    }

    /// Whether an id is sent as its test has it: half the time, when it
    /// is one this run has too.
    fn recorded_kept(generator: *Generator, recorded: []const u8) bool {
        const there = check_random_inputs.id_is(recorded) or for (generator.names.items) |*name| {
            if (std.mem.eql(u8, name.name, recorded[1..])) break true;
        } else false;
        return there and generator.chance(50);
    }

    /// The key of a row of its table, not named in this request yet.
    fn existing_text(generator: *Generator, context: *Context, key: u32) !?[]const u8 {
        for (context.prefer) |value| {
            if (!context.used.contains(value)) return generator.named(context, key, value);
        }
        if (generator.chance(40)) {
            if (generator.touched_late(8)) |touched| {
                if (touched.key == key and !context.used.contains(touched.value)) {
                    const text = try generator.named(context, key, touched.value);
                    if (text) |known| return known;
                }
            }
        }
        const count = try generator.tables.count(key);
        if (count == 0) return null;
        for (0..4) |_| {
            const place = generator.prng.int_inclusive(u32, count - 1);
            const value = try generator.tables.at(generator.arena, key, place) orelse continue;
            if (context.used.contains(value) and !generator.chance(5)) continue;
            return try generator.named(context, key, value) orelse continue;
        }
        return null;
    }

    /// A key of any table: an id that names something, and not what is
    /// asked for. A table's id used for another's row is a mistake
    /// people make, and one that a database may refuse only later.
    fn any_text(generator: *Generator, context: *Context) !?[]const u8 {
        if (generator.tables.keys.len == 0) return null;
        const key = generator.prng.index(generator.tables.keys);
        return generator.existing_text(context, @intCast(key));
    }

    /// The same, and an id where an id is recorded: an e-mail address in
    /// its place is refused before it is looked for.
    fn other_text(generator: *Generator, context: *Context, recorded: []const u8) !?[]const u8 {
        const id = check_random_inputs.id_or_name(recorded);
        for (0..4) |_| {
            const text = try generator.any_text(context) orelse continue;
            if (!id or check_random_inputs.id_or_name(text)) return text;
        }
        return null;
    }

    fn deleted_text(generator: *Generator, key: u32) !?[]const u8 {
        if (generator.known.items.len == 0) return null;
        for (0..8) |_| {
            const known = generator.known.items[generator.prng.index(generator.known.items)];
            if (known.key != key) continue;
            if (try generator.tables.row(generator.arena, key, known.value) == null) {
                return known.text;
            }
        }
        return null;
    }

    /// The row this key names is the request's from here on. Its text:
    /// null when the row is gone, or no step can say its value.
    fn named(
        generator: *Generator,
        context: *Context,
        key: u32,
        value_found: []const u8,
    ) !?[]const u8 {
        const arena = generator.arena;
        const row = try generator.tables.row(arena, key, value_found) orelse return null;
        const column = generator.tables.keys[key].column;
        const text = try generator.text_of(&row, column, value_found) orelse return null;
        try context.used.put(arena, value_found, {});
        try context.rows.append(arena, row);
        try generator.known.append(arena, .{ .key = key, .value = value_found, .text = text });
        return text;
    }

    /// How a step says a value of a row: by its `$name`, as it is when
    /// every run of these steps has it, or by a `let` that reads it.
    fn text_of(
        generator: *Generator,
        row: *const Row,
        column: []const u8,
        value_found: []const u8,
    ) !?[]const u8 {
        const arena = generator.arena;
        if (check_failure.name_of(generator.names.items, value_found)) |name| {
            return try std.mem.concat(arena, u8, &.{ "$", name });
        }
        if (generator.fixed.contains(value_found)) return value_found;
        const where = for (row.fields) |*field| {
            if (field.cell != .text or std.mem.eql(u8, field.column, column)) continue;
            const text = field.cell.text;
            const known = check_failure.name_of(generator.names.items, text);
            if (known == null and !generator.fixed.contains(text)) continue;
            if (try generator.tables.rows_with(row.key, field.column, field.cell) != 1) continue;
            break try std.fmt.allocPrint(arena, "{s} = {s}", .{
                try sql_name(arena, field.column),
                if (known) |name|
                    try std.mem.concat(arena, u8, &.{ "$", name })
                else
                    try sql_text(arena, text),
            });
        } else return null;
        const name = try generator.name_new(column) orelse return null;
        const sql = try std.fmt.allocPrintZ(arena, "SELECT {s} FROM {s} WHERE {s}", .{
            try sql_name(arena, column),
            try sql_name(arena, generator.tables.keys[row.key].table),
            where,
        });
        try generator.step_add(.{ .let = .{ .name = .{ .text = name }, .sql = .{ .text = sql } } });
        try generator.names.append(arena, .{
            .name = name,
            .shown = name,
            .value = .{ .text = value_found },
        });
        return try std.mem.concat(arena, u8, &.{ "$", name });
    }

    /// A value no row has: an id by a new name, or a text like the one a
    /// test sends (`birch12@example.com`).
    fn invented(generator: *Generator, recorded: []const u8, key: ?u32) ![]const u8 {
        const arena = generator.arena;
        if (check_random_inputs.id_or_name(recorded)) {
            const base = if (key) |known| generator.tables.keys[known].table else "id";
            if (try generator.name_new(base)) |name| {
                const number = check_run.Values.id_of(name);
                const id = try std.fmt.allocPrint(arena, "{x:0>32}", .{number});
                try generator.names.append(arena, .{
                    .name = name,
                    .shown = name,
                    .value = .{ .text = id },
                });
                return std.mem.concat(arena, u8, &.{ "$", name });
            }
            // It has as many names as a test may: one it has.
            const name = generator.names.items[generator.prng.index(generator.names.items)].name;
            return std.mem.concat(arena, u8, &.{ "$", name });
        }
        const end = for (recorded, 0..) |byte, index| {
            if (!std.ascii.isAlphanumeric(byte)) break index;
        } else recorded.len;
        return generator.fixed_text("{s}{d}{s}", .{
            generator.word(), generator.prng.int_inclusive(u32, 999), recorded[end..],
        });
    }

    /// A value a worker makes, for a key that takes it once: `ch_1` of a
    /// test is `oak4_1` here, and no other end of this run says it. By
    /// count and not by chance: the same charge given to two orders is a
    /// mistake of the run's, and would be shown as the application's.
    fn worker_made(generator: *Generator, recorded: []const u8, key: u32) ![]const u8 {
        if (check_random_inputs.id_or_name(recorded)) return generator.invented(recorded, key);
        const end = for (recorded, 0..) |byte, index| {
            if (!std.ascii.isAlphanumeric(byte)) break index;
        } else recorded.len;
        // Bounded: each number is new, and a text of the tests may have
        // one of them.
        for (0..generator.fixed.count() + 1) |_| {
            generator.texts_made += 1;
            const text = try std.fmt.allocPrint(generator.arena, "{s}{d}{s}", .{
                generator.word(), generator.texts_made, recorded[end..],
            });
            if (generator.fixed.contains(text)) continue;
            try generator.fixed.put(generator.arena, text, {});
            return text;
        }
        unreachable;
    }

    /// A text made here, of its own: the same in every run.
    fn fixed_text(generator: *Generator, comptime format: []const u8, args: anytype) ![]const u8 {
        const text = try std.fmt.allocPrint(generator.arena, format, args);
        try generator.fixed.put(generator.arena, text, {});
        return text;
    }

    /// A name no value of the run has: `order_3` of the table `orders`.
    fn name_new(generator: *Generator, base: []const u8) !?[]const u8 {
        if (generator.names.items.len >= names_max) return null;
        var size = @min(base.len, 24);
        if (!check_steps.name_valid(base[0..size])) return generator.name_new("value");
        if (size > 3 and base[size - 1] == 's' and base[size - 2] != 's') size -= 1;
        // Bounded: each number is new, and the names are at most
        // `names_max`.
        for (0..names_max + 1) |_| {
            generator.names_made += 1;
            const name = try std.fmt.allocPrint(generator.arena, "{s}_{d}", .{
                base[0..size], generator.names_made,
            });
            for (generator.names.items) |*other| {
                if (std.mem.eql(u8, other.name, name)) break;
            } else return name;
        }
        unreachable;
    }

    // =================================================================
    // The other values
    // =================================================================

    /// A value made anew from a recorded one. Recursion as deep as it,
    /// which JSON's parser read.
    fn value_make(
        generator: *Generator,
        context: *Context,
        place: []const u8,
        recorded: json.Value,
    ) error{ OutOfMemory, TableNotRead }!json.Value {
        const arena = generator.arena;
        switch (recorded) {
            .array => |array| return generator.array_value(context, place, array.items),
            .object => |object| {
                var made: json.ObjectMap = .init(arena);
                const rows_before = context.rows.items.len;
                defer context.rows.shrinkRetainingCapacity(rows_before);

                // Ids first: the rows they name say what the rest may be.
                for (object.keys(), object.values()) |name, field| {
                    try made.put(name, field);
                    if (field != .string) continue;
                    const inner = try std.mem.concat(arena, u8, &.{ place, ".", name });
                    const text = try generator.key_text(context, inner, field.string) orelse
                        continue;
                    try made.put(name, .{ .string = text });
                }
                for (object.keys(), object.values()) |name, field| {
                    const inner = try std.mem.concat(arena, u8, &.{ place, ".", name });
                    if (field == .string) {
                        const known = context.action.names(inner) != null;
                        if (known or check_random_inputs.id_or_name(field.string)) continue;
                    }
                    try made.put(name, try generator.value_make(context, inner, field));
                }
                return .{ .object = made };
            },
            .string => |text| {
                if (try generator.key_text(context, place, text)) |key| return .{ .string = key };
                if (!generator.chance(context.vary)) return recorded;
                return .{ .string = try generator.string_make(context, place, text) };
            },
            .integer, .float => {
                if (!generator.chance(context.vary)) return recorded;
                return generator.number_make(context, place, recorded);
            },
            .bool => |flag| return .{ .bool = flag != generator.chance(context.vary) },
            .null, .number_string => return recorded,
        }
    }

    fn array_value(
        generator: *Generator,
        context: *Context,
        place: []const u8,
        recorded: []const json.Value,
    ) error{ OutOfMemory, TableNotRead }!json.Value {
        const arena = generator.arena;
        const inner = try std.mem.concat(arena, u8, &.{ place, "[]" });
        var length: usize = recorded.len;
        if (context.length) |settled| {
            length = settled;
        } else if (generator.chance(context.vary)) {
            const way = generator.way_choose(&.{ .{ .array_few, 3 }, .{ .array_many, 1 } });
            const most: u32 = if (way == .array_few) 4 else list_length_max;
            length = generator.prng.range_inclusive(u32, 1, most);
        }
        const rows_named = for (context.action.held.keys()) |other| {
            if (!std.mem.startsWith(u8, other, inner)) continue;
            if (context.action.names(other) != null) break true;
        } else false;
        var made: json.Array = .init(arena);
        for (0..length) |index| {
            if (recorded.len == 0) break;
            const from = if (index < recorded.len) index else generator.prng.index(recorded);
            const used_before = context.used.count();
            const item = try generator.value_make(context, inner, recorded[from]);
            // No more rows to name: one that would repeat another is
            // mostly left out.
            const repeats = rows_named and context.used.count() == used_before;
            if (index >= recorded.len and repeats and !generator.chance(10)) break;
            try made.append(item);
        }
        if (made.items.len > 0 and !context.worker and generator.chance(10)) {
            // The same one twice, its numbers its own.
            var twin = try json_copy(arena, made.items[generator.prng.index(made.items)]);
            if (twin == .object) for (twin.object.keys(), twin.object.values()) |name, *field| {
                if (field.* != .integer and field.* != .float) continue;
                const field_place = try std.mem.concat(arena, u8, &.{ inner, ".", name });
                field.* = try generator.number_make(context, field_place, field.*);
            };
            try made.append(twin);
        }
        return .{ .array = made };
    }

    fn number_make(
        generator: *Generator,
        context: *Context,
        place: []const u8,
        recorded: json.Value,
    ) !json.Value {
        const prng = &generator.prng;
        const column = column_of(place);
        const same = row_number(context.rows.items, column);
        var near: std.ArrayListUnmanaged(i64) = .empty;
        if (context.rows.getLastOrNull()) |row| for (row.fields) |*field| {
            if (field.cell == .integer) try near.append(generator.arena, field.cell.integer);
        };
        var limits: std.ArrayListUnmanaged(i64) = .empty;
        for (generator.tables.limits) |*limit| {
            if (std.mem.eql(u8, limit.column, column)) {
                try limits.append(generator.arena, limit.number);
            }
        }
        const seen: []const json.Value = if (context.action.numbers.get(place)) |list|
            list.items
        else
            &.{recorded};
        const step = @as(i64, prng.int_inclusive(u8, 3)) - 1;
        const beside: i64 = if (step == 2) 0 else step;
        switch (generator.way_choose(&.{
            .{ .number_seen, 30 },
            .{ .number_same, if (same != null) 40 else 0 },
            .{ .number_small, 30 },
            .{ .number_about, 10 },
            .{ .number_near, if (near.items.len > 0) 15 else 0 },
            .{ .number_limit, if (limits.items.len > 0) 6 else 0 },
            .{ .number_extreme, 4 },
        })) {
            .number_seen => return seen[prng.index(seen)],
            .number_same => return .{ .integer = same.? },
            .number_small => return .{ .integer = prng.range_inclusive(u8, 1, 10) },
            .number_about => {
                const about = seen[prng.index(seen)];
                if (about != .integer) return about;
                // Its type is said: of a comptime number `@min` gives the
                // fewest bits that hold it, and twice that is past them.
                const half: u64 = @min(@abs(about.integer), number_max / 2);
                const most = half * 2 + 1;
                assert(most <= number_max);
                return .{ .integer = @intCast(prng.int_inclusive(u64, most)) };
            },
            .number_near => return .{ .integer = near.items[prng.index(near.items)] +| beside },
            .number_limit => {
                return .{ .integer = limits.items[prng.index(limits.items)] +| beside };
            },
            .number_extreme => return generator.number_extreme(recorded),
            else => unreachable,
        }
    }

    fn number_extreme(generator: *Generator, recorded: json.Value) json.Value {
        const prng = &generator.prng;
        switch (prng.int_inclusive(u8, 3)) {
            0 => return .{ .integer = 0 },
            1 => return .{ .integer = -1 },
            // One that is not whole.
            2 => return .{ .float = switch (recorded) {
                .integer => |integer| @as(f64, @floatFromInt(@min(@abs(integer), 1 << 40))) + 0.5,
                else => 0.5,
            } },
            // Beside a power of two, up to the last whole number a
            // JavaScript number holds, and one past it.
            else => {
                const power = @as(i64, 1) << prng.range_inclusive(u6, 4, 53);
                return .{ .integer = power - prng.int_inclusive(u8, 1) };
            },
        }
    }

    fn string_make(
        generator: *Generator,
        context: *Context,
        place: []const u8,
        recorded: []const u8,
    ) ![]const u8 {
        const arena = generator.arena;
        const prng = &generator.prng;
        const same = try generator.row_text(context, column_of(place));
        const choices: ?[]const []const u8 = for (generator.tables.choices) |list| {
            if (list_holds(list, recorded)) break list;
        } else null;
        const others = generator.inputs.texts.keys();
        const base = if (recorded.len > 0) recorded else generator.word();
        const made: []const u8 = switch (generator.way_choose(&.{
            .{ .string_seen, 30 },
            .{ .string_choice, if (choices != null) 80 else 0 },
            .{ .string_word, if (choices == null) 20 else 0 },
            .{ .string_other, if (choices == null and others.len > 0) 7 else 0 },
            .{ .string_same, if (same != null) 40 else 0 },
            .{ .string_part, 4 },
            .{ .string_special, 4 },
            .{ .string_empty, 4 },
            .{ .string_long, 2 },
        })) {
            .string_seen => recorded,
            // A `$name` it may be.
            .string_same => return same.?,
            .string_choice => choices.?[prng.index(choices.?)],
            .string_word => try std.fmt.allocPrint(arena, "{s} {d}", .{
                generator.word(), prng.int_inclusive(u8, 99),
            }),
            .string_other => others[prng.index(others)],
            .string_part => part: {
                const start = prng.index(base);
                const end = @min(base.len, start + prng.range_inclusive(u8, 1, 4));
                break :part base[start..end];
            },
            .string_special => try std.mem.concat(arena, u8, &.{
                if (prng.boolean()) base else "", specials[prng.index(&specials)],
            }),
            .string_empty => "",
            .string_long => long: {
                const size = @as(u32, 10) << prng.int_inclusive(u5, 9);
                const text = try arena.alloc(u8, size);
                for (text, 0..) |*byte, index| byte.* = base[index % base.len];
                break :long text;
            },
            else => unreachable,
        };
        // Cut in a character, or a `$name` where none is meant.
        if (!std.unicode.utf8ValidateSlice(made)) return recorded;
        if (std.mem.indexOfScalar(u8, made, '$') != null) return recorded;
        return generator.fixed_text("{s}", .{made});
    }

    /// What a row the request names holds in this column.
    fn row_text(generator: *Generator, context: *Context, column: []const u8) !?[]const u8 {
        var from = context.rows.items.len;
        while (from > 0) {
            from -= 1;
            const row = &context.rows.items[from];
            const cell = row.get(column) orelse continue;
            if (cell == .text) return generator.text_of(row, column, cell.text);
        }
        return null;
    }

    /// The structure broken, which no page of the application does: a
    /// field dropped, a value of another type, a list with none.
    fn break_structure(generator: *Generator, root: *json.Value) !void {
        const prng = &generator.prng;
        var places: std.ArrayListUnmanaged(*json.Value) = .empty;
        try places.append(generator.arena, root);
        // Bounded: each value of the request once.
        var index: usize = 0;
        while (index < places.items.len) : (index += 1) switch (places.items[index].*) {
            .array => |array| for (array.items) |*item| try places.append(generator.arena, item),
            .object => |object| for (object.values()) |*item| {
                try places.append(generator.arena, item);
            },
            else => {},
        };
        const chosen = places.items[prng.index(places.items)];
        if (chosen.* == .object and chosen.object.count() > 0) {
            // What a step sends is an object: of the whole, only a field.
            if (chosen == root or generator.chance(60)) {
                const keys = chosen.object.keys();
                chosen.object.orderedRemoveAt(prng.index(keys));
                return;
            }
        }
        if (chosen == root) return;
        const others = [_]json.Value{
            .null,
            .{ .bool = true },
            .{ .bool = false },
            .{ .integer = 0 },
            .{ .integer = 1 },
            .{ .string = "" },
            .{ .string = "text" },
            .{ .array = .init(generator.arena) },
            .{ .object = .init(generator.arena) },
        };
        chosen.* = others[prng.index(&others)];
    }

    // =================================================================
    // Chance
    // =================================================================

    fn chance(generator: *Generator, percent: u32) bool {
        assert(percent <= 100);
        return generator.prng.chance(PRNG.ratio(percent, 100));
    }

    fn weight_random(generator: *Generator) u32 {
        return weights_tenths[generator.prng.index(&weights_tenths)];
    }

    fn word(generator: *Generator) []const u8 {
        return words[generator.prng.index(&words)];
    }

    fn key_random(generator: *Generator, keys: KeySet) u32 {
        assert(keys.count() > 0);
        const nth = generator.prng.int_inclusive(usize, keys.count() - 1);
        var iterator = keys.iterate();
        for (0..nth) |_| _ = iterator.next().?;
        return @intCast(iterator.next().?);
    }

    fn way_choose(generator: *Generator, options: []const Option) Way {
        var total: u64 = 0;
        for (options) |option| total += option[1] * generator.ways.get(option[0]);
        assert(total > 0);
        var at = generator.prng.int_inclusive(u64, total - 1);
        for (options) |option| {
            const weight = option[1] * generator.ways.get(option[0]);
            if (at < weight) return option[0];
            at -= weight;
        }
        unreachable;
    }
};

/// The longest list made: past what a handle can write a row for each of.
const list_length_max = 30;

/// Lengths a limit is likely at, and one past it: a handle makes at most
/// `writes_max` writes, so that one or two for each element of a list end
/// here.
const lengths_edge = [_]u32{
    writes_max / 2, writes_max / 2 + 1, writes_max - 1, writes_max, writes_max + 1,
};

/// The longest path sent: what `check_run.zig` sends at most, less room
/// for its `$names`' values, which are longer than the names.
const path_size_max = 3_000;

/// The last whole number a JavaScript number holds.
const number_max = (1 << 53) - 1;

/// What is put after a text: what SQL, a search, HTML and JSON treat as
/// more than itself, and characters of two and three bytes.
const specials = [_][]const u8{
    "%", "_", "'", "\"", "<b>", "&", "\n", "\u{e9}", "\u{6f22}", " ", "\\", "\u{1}",
};

/// The place of an action's requests that names rows by this key.
/// A length of time as a step writes it: in the largest unit that holds
/// it whole.
fn after_of(seconds: u32) check_steps.After {
    assert(seconds > 0);
    if (seconds % std.time.s_per_hour == 0) {
        return .{ .count = seconds / std.time.s_per_hour, .unit = .h };
    }
    if (seconds % std.time.s_per_min == 0) {
        return .{ .count = seconds / std.time.s_per_min, .unit = .m };
    }
    return .{ .count = seconds, .unit = .s };
}

fn place_naming(action: *const Action, key: u32, fresh: bool) ?[]const u8 {
    for (action.held.keys()) |place| {
        const names = action.names(place) orelse continue;
        if (names.fresh == fresh and names.keys.is_set(key)) return place;
    }
    return null;
}

/// The field a place ends in: named as its column is, more often than
/// not.
fn column_of(place: []const u8) []const u8 {
    const start = if (std.mem.lastIndexOfScalar(u8, place, '.')) |dot| dot + 1 else 0;
    return std.mem.trimRight(u8, place[start..], "[]");
}

fn row_number(rows: []const Row, column: []const u8) ?i64 {
    var from = rows.len;
    while (from > 0) {
        from -= 1;
        const cell = rows[from].get(column) orelse continue;
        if (cell == .integer) return cell.integer;
    }
    return null;
}

fn list_holds(list: []const []const u8, text: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, text)) return true;
    return false;
}

/// A name as SQL has it: bare when it can be, as a person writes it.
fn sql_name(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    const keyword = sqlite.c.sqlite3_keyword_check(name.ptr, @intCast(name.len)) != 0;
    if (check_steps.name_valid(name) and !keyword) return name;
    const buffer = try arena.alloc(u8, name.len * 2 + 2);
    return check_random_tables.quoted(buffer, name) catch unreachable;
}

fn sql_text(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    const inner = try std.mem.replaceOwned(u8, arena, text, "'", "''");
    return std.mem.concat(arena, u8, &.{ "'", inner, "'" });
}

/// A value in a path: a `$name` as it is, any other text as a path holds
/// one.
fn path_text_write(writer: anytype, text: []const u8) !void {
    if (text.len > 1 and text[0] == '$' and check_random_inputs.id_or_name(text)) {
        return writer.writeAll(text);
    }
    for (text) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~' => try writer.writeByte(byte),
        else => try writer.print("%{X:0>2}", .{byte}),
    };
}

/// JSON on one line, spaced as a person writes it.
pub fn data_text(arena: std.mem.Allocator, value: json.Value) error{OutOfMemory}![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    try data_write(text.writer(arena), value);
    return text.items;
}

/// Recursion as deep as `value`, which JSON's parser read.
fn data_write(writer: anytype, value: json.Value) error{OutOfMemory}!void {
    switch (value) {
        .object => |object| {
            try writer.writeByte('{');
            for (object.keys(), object.values(), 0..) |name, field, index| {
                if (index > 0) try writer.writeAll(", ");
                try json.stringify(name, .{}, writer);
                try writer.writeAll(": ");
                try data_write(writer, field);
            }
            try writer.writeByte('}');
        },
        .array => |array| {
            try writer.writeByte('[');
            for (array.items, 0..) |item, index| {
                if (index > 0) try writer.writeAll(", ");
                try data_write(writer, item);
            }
            try writer.writeByte(']');
        },
        .float => |real| try check_steps.value_write(writer, .{ .real = real }),
        .null, .bool, .integer, .number_string, .string => try json.stringify(value, .{}, writer),
    }
}

/// Recursion as deep as `value`, which JSON's parser read.
fn json_copy(arena: std.mem.Allocator, value: json.Value) error{OutOfMemory}!json.Value {
    switch (value) {
        .object => |object| {
            var copy: json.ObjectMap = .init(arena);
            for (object.keys(), object.values()) |name, field| {
                try copy.put(name, try json_copy(arena, field));
            }
            return .{ .object = copy };
        },
        .array => |array| {
            var copy: json.Array = .init(arena);
            for (array.items) |item| try copy.append(try json_copy(arena, item));
            return .{ .array = copy };
        },
        else => return value,
    }
}

/// A copy with the `$name` `from` made `to`, wherever it stands for a
/// value.
fn name_replaced(
    arena: std.mem.Allocator,
    value: json.Value,
    from: []const u8,
    to: []const u8,
) error{OutOfMemory}!json.Value {
    switch (value) {
        .string => |text| {
            const same = text.len > 1 and text[0] == '$' and std.mem.eql(u8, text[1..], from);
            if (!same) return value;
            return .{ .string = try std.mem.concat(arena, u8, &.{ "$", to }) };
        },
        .object => |object| {
            var copy: json.ObjectMap = .init(arena);
            for (object.keys(), object.values()) |name, field| {
                try copy.put(name, try name_replaced(arena, field, from, to));
            }
            return .{ .object = copy };
        },
        .array => |array| {
            var copy: json.Array = .init(arena);
            for (array.items) |item| try copy.append(try name_replaced(arena, item, from, to));
            return .{ .array = copy };
        },
        else => return value,
    }
}

/// A step of a test with this run's names, and with nothing it expects
/// of a page or of what a worker was given.
fn story_action(
    arena: std.mem.Allocator,
    action: *const check_steps.Action,
    names: *const std.StringHashMapUnmanaged([]const u8),
) !check_steps.Action {
    switch (action.*) {
        .request => |*request| {
            var copy = request.*;
            copy.path = try word_renamed(arena, request.path, names);
            if (request.body) |body| copy.body = try word_renamed(arena, body, names);
            copy.page = &.{};
            return .{ .request = copy };
        },
        .let => |*let| return .{ .let = .{
            .name = .{ .text = names.get(let.name.text).? },
            .sql = try word_renamed(arena, let.sql, names),
        } },
        .worker_end => |*end| {
            var copy = end.*;
            // An earlier step used it: `check_before.zig`.
            copy.id = .{ .text = names.get(end.id.text).? };
            copy.given = null;
            if (end.ending == .named) if (end.ending.named.data) |data| {
                copy.ending.named.data = try word_renamed(arena, data, names);
            };
            return .{ .worker_end = copy };
        },
        .packs => |*packs| {
            var copy = packs.*;
            copy.name = .{ .text = names.get(packs.name.text).? };
            return .{ .packs = copy };
        },
        .at, .after => return action.*,
        .expect, .runs_late, .plays, .page => unreachable,
    }
}

fn word_renamed(
    arena: std.mem.Allocator,
    from: check_steps.Word,
    names: *const std.StringHashMapUnmanaged([]const u8),
) !check_steps.Word {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    var pos: usize = 0;
    while (check_steps.name_next(from.text, pos)) |found| {
        try text.appendSlice(arena, from.text[pos .. found.start + 1]);
        const name = from.text[found.start + 1 .. found.end];
        try text.appendSlice(arena, names.get(name) orelse name);
        pos = found.end;
    }
    try text.appendSlice(arena, from.text[pos..]);
    // A statement is given to SQLite with its end.
    return .{ .text = try text.toOwnedSliceSentinel(arena, 0) };
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

const test_tables =
    \\CREATE TABLE orders (id TEXT PRIMARY KEY, code TEXT UNIQUE, state TEXT);
    \\CREATE TABLE lamps (id TEXT PRIMARY KEY);
    \\INSERT INTO orders VALUES
    \\  ('00000000000000000000000000000001', 'made-1', 'open'),
    \\  ('00000000000000000000000000000002', 'made-2', 'open');
;

fn test_generator(arena: std.mem.Allocator, inputs: *const Inputs, tables: *Tables) Generator {
    return .{
        .arena = arena,
        .prng = PRNG.from_seed(92),
        .inputs = inputs,
        .tables = tables,
        .request_body_max = 4096,
        .crons = &.{},
        .endings = &.{ .workers = &.{} },
        .run = 0,
        .runs_count = 32,
    };
}

test "random steps: a value is said so that another run has it too" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs: Inputs = .{ .arena = arena };
    var generator = test_generator(arena, &inputs, &tables);
    const id = "00000000000000000000000000000001";
    const key: u32 = for (tables.keys, 0..) |*known, index| {
        if (std.mem.eql(u8, known.table, "orders")) {
            if (std.mem.eql(u8, known.column, "id")) break @intCast(index);
        }
    } else unreachable;
    const row = (try tables.row(arena, key, id)).?;

    // Nothing says which row it is: `state` is another's too.
    try generator.fixed.put(arena, "open", {});
    try testing.expectEqual(@as(?[]const u8, null), try generator.text_of(&row, "code", "made-1"));
    try testing.expectEqual(@as(usize, 0), generator.made.items.len);

    // Its id is a `$name`: the code is read by it, and named from then on.
    try generator.names.append(arena, .{
        .name = "mine",
        .shown = "mine",
        .value = .{ .text = id },
    });
    try testing.expectEqualStrings("$mine", (try generator.text_of(&row, "id", id)).?);
    for (0..2) |_| {
        const text = try generator.text_of(&row, "code", "made-1");
        try testing.expectEqualStrings("$code_1", text.?);
    }
    try testing.expectEqual(@as(usize, 1), generator.made.items.len);
    try testing.expectEqualStrings(
        "SELECT code FROM orders WHERE id = $mine",
        generator.made.items[0].action.let.sql.text,
    );
    // What every run has is written as it is.
    try generator.fixed.put(arena, "made-2", {});
    try testing.expectEqualStrings("made-2", (try generator.text_of(&row, "code", "made-2")).?);
}

test "random steps: a number a test holds is any an i64 or an f64 is" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs: Inputs = .{ .arena = arena };
    // Beside every power of two on both sides, and the two ends.
    var integers: std.ArrayListUnmanaged(i64) = .empty;
    try integers.appendSlice(arena, &.{ 0, std.math.minInt(i64), std.math.maxInt(i64) });
    for (0..63) |shift| for ([_]i64{ -1, 0, 1 }) |beside| {
        const power = @as(i64, 1) << @intCast(shift);
        try integers.appendSlice(arena, &.{ power +| beside, -power + beside });
    };
    var numbers: std.ArrayListUnmanaged(json.Value) = .empty;
    for (integers.items) |integer| try numbers.append(arena, .{ .integer = integer });
    for ([_]f64{ 0.5, -0.0, 1e300, -1e300, 5e-324, 9007199254740993.5 }) |real| {
        try numbers.append(arena, .{ .float = real });
    }

    var generator = test_generator(arena, &inputs, &tables);
    const ways = [_]Way{
        .number_seen, .number_same,  .number_small,   .number_about,
        .number_near, .number_limit, .number_extreme,
    };
    for (numbers.items) |number| {
        // The same number everywhere it can come from: the tests, a row the
        // request names, and a `CHECK` of the schema. A row holds an i64.
        const held = if (number == .integer) number.integer else std.math.maxInt(i64);
        const field: check_random_tables.Field =
            .{ .column = "total", .cell = .{ .integer = held } };
        tables.limits = &.{.{ .column = "total", .number = held }};
        var action: Action = .{ .name = "make", .fields = .init(arena) };
        var seen: std.ArrayListUnmanaged(json.Value) = .empty;
        try seen.append(arena, number);
        try action.numbers.put(arena, "body.total", seen);
        var context: Context = .{ .action = &action, .vary = 100, .junk = 0, .who = "ann" };
        try context.rows.append(arena, .{ .key = 0, .value = "a", .fields = &.{field} });
        for (ways) |way| {
            generator.ways = .initFill(0);
            generator.ways.set(way, 1);
            for (0..16) |_| {
                errdefer std.debug.print("{s} of {}\n", .{ @tagName(way), number });
                const made = try generator.number_make(&context, "body.total", number);
                // As a step writes it and the parser of the kept test reads it.
                const text = try json.stringifyAlloc(arena, made, .{});
                const read = try json.parseFromSliceLeaky(json.Value, arena, text, .{});
                switch (made) {
                    .integer => |integer| try testing.expectEqual(integer, read.integer),
                    .float => |real| try testing.expectEqual(real, switch (read) {
                        .float => |same| same,
                        .integer => |same| @as(f64, @floatFromInt(same)),
                        else => return error.NotANumber,
                    }),
                    else => return error.NotANumber,
                }
                if (way != .number_about or number != .integer) continue;
                try testing.expect(made.integer >= 0);
                try testing.expect(made.integer <= number_max);
                try testing.expect(made.integer <= @abs(number.integer) *| 2 +| 1);
            }
        }
    }
}

test "random steps: the row an action needs is made first" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /lamps {"id": "$lamp"}
        \\    -> make_lamp ok
        \\ann POST /lamps/$lamp/light
        \\    -> light_lamp ok
    );
    // As the test, played, taught it.
    const lamp = "0a" ** 16;
    try inputs.run_begin(arena, database.path);
    const made = try inputs.request_before(arena, "/lamps", "{\"id\": \"" ++ lamp ++ "\"}");
    try database.execute("INSERT INTO lamps VALUES ('" ++ lamp ++ "')");
    try inputs.request_after("make_lamp", made);
    const lit = try inputs.request_before(arena, "/lamps/" ++ lamp ++ "/light", null);
    try inputs.request_after("light_lamp", lit);
    inputs.run_end();
    try database.execute("DELETE FROM lamps");

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    var generator = test_generator(arena, &inputs, &tables);
    try generator.begin();
    const light: Choice = .{ .action = inputs.actions.getPtr("light_lamp").?, .weight = 1 };
    const plan = (try generator.row_missing(&light, "ann")).?;
    try testing.expectEqualStrings("make_lamp", plan.maker.action.name);
    try testing.expectEqual(@as(u32, 1), plan.missing);

    // There is one: nothing is to be made.
    try database.execute("INSERT INTO lamps VALUES ('" ++ lamp ++ "')");
    try testing.expectEqual(@as(?Plan, null), try generator.row_missing(&light, "ann"));
}

test "random steps: a worker's first end is the one its run was dealt" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /orders {"id": "$order"}
        \\    -> place_order ok
        \\charge $order ends charged {"order": "$order", "reference": "ch_1"}
        \\    -> ok
    );
    const endings = try Endings.make(arena, &.{.{
        .name = "charge",
        .failure = "charge_failed",
        .named = &.{ "charged", "declined" },
    }}, inputs.worker_ends.items);
    // No test ends it `declined`: it is not among them.
    try testing.expectEqual(@as(usize, 4), endings.workers[0].endings.len);

    const id = "00000000000000000000000000000001";
    const running = [_]Running{
        .{ .worker = "charge", .id = stdx.parse_uuid(id).?, .seconds_left = 30 },
    };
    // A cron of every second: 30 seconds are 30 of the runs a run may
    // have, so that the time of a second `timed out` may not pass.
    const crons = [_]Cron{.{ .name = "tick", .interval_ms = std.time.ms_per_s }};
    const expected = [_][]const u8{ "threw", "no answer", "timed out", "charged" };
    var seen = [_]u32{0} ** expected.len;
    for (0..8) |run| {
        var generator = test_generator(arena, &inputs, &tables);
        generator.endings = &endings;
        generator.run = @intCast(run);
        generator.crons = &crons;
        generator.prng = PRNG.from_seed(run);
        _ = try generator.stories();
        try generator.begin();
        try generator.names.append(arena, .{
            .name = "mine",
            .shown = "mine",
            .value = .{ .text = id },
        });

        // The first is the one the run was dealt.
        try testing.expect(try generator.worker_end(&running));
        const first = &generator.made.items[0].action.worker_end;
        try testing.expectEqualStrings("charge", first.worker.text);
        try testing.expectEqualStrings("mine", first.id.text);
        const how = endings.workers[0].endings[endings.planned(0, @intCast(run))];
        try testing.expectEqualStrings(expected[run % expected.len], how.words());
        switch (first.ending) {
            .threw => |action| {
                try testing.expect(how == .threw);
                try testing.expectEqualStrings("charge_failed", action.text);
            },
            .no_answer => try testing.expect(how == .no_answer),
            .timed_out => try testing.expect(how == .timed_out),
            // The test's data, and its id this run's.
            .named => |named| {
                try testing.expectEqualStrings("charged", named.action.text);
                try testing.expectEqualStrings(
                    "{\"order\": \"$mine\", \"reference\": \"ch_1\"}",
                    named.data.?.text,
                );
            },
        }
        // Those after it: each ending in its turn, so four more ends are
        // every ending once; `timed out` only while the run has the time
        // for it, and `no answer` when it has not.
        generator.cron_runs = cron_runs_max - 45;
        var timed_out: u32 = 0;
        for (1..41) |nth| {
            generator.made = .empty;
            try testing.expect(try generator.worker_end(&running));
            const end = &generator.made.items[0].action.worker_end;
            const tag: u32 = switch (end.ending) {
                .threw => 0,
                .no_answer => 1,
                .timed_out => 2,
                .named => 3,
            };
            seen[tag] += 1;
            const turn: u32 = @intCast((run + nth) % expected.len);
            if (turn != 2) try testing.expectEqual(turn, tag);
            if (turn == 2) try testing.expect(tag == 2 or tag == 1);
            if (tag == 2) timed_out += 1;
        }
        // 45 of a cron's runs are left: one more worker's 30 seconds.
        try testing.expectEqual(@as(u32, 1), timed_out);
        try testing.expect(generator.cron_runs <= cron_runs_max);
    }
    for (seen) |count| try testing.expect(count > 0);

    // An id no step has named cannot be written: nothing is ended.
    var generator = test_generator(arena, &inputs, &tables);
    generator.endings = &endings;
    _ = try generator.stories();
    try generator.begin();
    try testing.expect(!try generator.worker_end(&running));
    try testing.expectEqual(@as(usize, 0), generator.made.items.len);
    try testing.expectEqual(@as(u32, 0), generator.workers[0].given);
}

// `check` reported a mistake of its own once: a run that had used up its
// names had a worker give the id of a row where it gives a file it made.
test "random steps: a worker gives a file it made, and with no name left no answer" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /orders {"id": "$order"}
        \\    -> place_order ok
        \\ann packs $small jpg 8213 public
        \\shrink $order ends shrunk {"small": "$small"}
        \\    -> ok
    );
    const endings = try Endings.make(arena, &.{.{
        .name = "shrink",
        .failure = "shrink_failed",
        .named = &.{"shrunk"},
    }}, inputs.worker_ends.items);
    const id = "00000000000000000000000000000001";
    const running = [_]Running{
        .{ .worker = "shrink", .id = stdx.parse_uuid(id).?, .seconds_left = 30 },
    };
    const named_run = for (0..4) |run| {
        if (endings.workers[0].endings[endings.planned(0, @intCast(run))] == .named) break run;
    } else unreachable;

    for ([_]bool{ true, false }) |has_room| {
        var generator = test_generator(arena, &inputs, &tables);
        generator.endings = &endings;
        generator.run = @intCast(named_run);
        _ = try generator.stories();
        try generator.begin();
        try generator.names.append(arena, .{
            .name = "mine",
            .shown = "mine",
            .value = .{ .text = id },
        });
        const names_wanted: usize = if (has_room) names_max - 1 else names_max;
        while (generator.names.items.len < names_wanted) {
            const name = (try generator.name_new("order")).?;
            const digits = try std.fmt.allocPrint(arena, "{x:0>32}", .{
                check_run.Values.id_of(name),
            });
            try generator.names.append(arena, .{
                .name = name,
                .shown = name,
                .value = .{ .text = digits },
            });
        }
        try testing.expect(try generator.worker_end(&running));
        const steps = generator.made.items;
        if (has_room) {
            try testing.expectEqual(@as(usize, 2), steps.len);
            const wanted = try std.fmt.allocPrint(arena, "{{\"small\": \"${s}\"}}", .{
                steps[0].action.packs.name.text,
            });
            const named = steps[1].action.worker_end.ending.named;
            try testing.expectEqualStrings("shrunk", named.action.text);
            try testing.expectEqualStrings(wanted, named.data.?.text);
        } else {
            try testing.expectEqual(@as(usize, 1), steps.len);
            const ending = steps[0].action.worker_end.ending;
            try testing.expectEqualStrings("shrink_failed", ending.no_answer.text);
        }
    }
}

test "random steps: a worker's row is acted on while it runs, and after it ended" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /lamps {"id": "$lamp"}
        \\    -> make_lamp ok
        \\ann POST /lamps/$lamp/light
        \\    -> light_lamp ok
    );
    // As the test, played, taught it.
    const lamp = "0a" ** 16;
    try inputs.run_begin(arena, database.path);
    const made = try inputs.request_before(arena, "/lamps", "{\"id\": \"" ++ lamp ++ "\"}");
    try database.execute("INSERT INTO lamps VALUES ('" ++ lamp ++ "')");
    try inputs.request_after("make_lamp", made);
    const lit = try inputs.request_before(arena, "/lamps/" ++ lamp ++ "/light", null);
    try inputs.request_after("light_lamp", lit);
    inputs.run_end();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const endings = try Endings.make(arena, &.{.{
        .name = "glow",
        .failure = "glow_failed",
        .named = &.{},
    }}, &.{});
    const names = [_]Name{.{ .name = "mine", .shown = "mine", .value = .{ .text = lamp } }};
    const running = [_]Running{
        .{ .worker = "glow", .id = stdx.parse_uuid(lamp).?, .seconds_left = 30 },
    };
    // Run 0 is dealt `threw`, and gives the same to one asked for again;
    // run 3 is dealt the same, and gives that one the ending after it.
    const seconds = [_]std.meta.Tag(check_steps.Ending){ .threw, .no_answer };
    for ([_]u32{ 0, 3 }, seconds) |run, second| {
        var generator = test_generator(arena, &inputs, &tables);
        generator.endings = &endings;
        generator.run = run;
        _ = try generator.stories();
        try generator.begin();
        for (generator.choices) |*choice| choice.weight = 1;
        generator.late = 100;
        generator.twice = 100;

        // It began: one to three requests about its row, then its end.
        var before: u32 = 0;
        var mine: u32 = 0;
        const first = while (true) {
            const steps = try generator.next(&names, &running);
            const last = &steps[steps.len - 1].action;
            if (last.* == .worker_end) break last.worker_end;
            try testing.expectEqualStrings("light_lamp", last.request.expected.action.text);
            if (std.mem.eql(u8, last.request.path.text, "/lamps/$mine/light")) mine += 1;
            before += 1;
        };
        try testing.expect(before >= 1);
        try testing.expect(before <= pursuit_requests_max);
        try testing.expect(mine >= 1);
        try testing.expect(first.ending == .threw);
        try testing.expectEqual(Pursuit.Kind.twice, generator.pursuit.?.kind);

        // It ended: a request about its row. That asks for it again,
        // and it is ended at once, as the pair says.
        const after = try generator.next(&names, &.{});
        try testing.expect(after[after.len - 1].action == .request);
        const again = try generator.next(&names, &running);
        try testing.expectEqual(@as(usize, 1), again.len);
        try testing.expect(again[0].action.worker_end.ending == second);
        try testing.expectEqual(@as(?Pursuit, null), generator.pursuit);
        // The request before it began is what asked for it.
        try testing.expectEqual(@as(usize, 1), generator.askers[0].items.len);
        try testing.expectEqualStrings("light_lamp", generator.askers[0].items[0].action.name);
    }

    // A run that pursues nothing ends it when its turn comes, and sends
    // what it would.
    var generator = test_generator(arena, &inputs, &tables);
    generator.endings = &endings;
    _ = try generator.stories();
    try generator.begin();
    generator.late = 0;
    generator.twice = 0;
    generator.ends = 100;
    const steps = try generator.next(&names, &running);
    try testing.expect(steps[0].action == .worker_end);
    try testing.expectEqual(@as(?Pursuit, null), generator.pursuit);
}

test "random steps: a request is sent again where a repeat matters" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /lamps {"id": "$lamp"}
        \\    -> make_lamp ok
        \\ann POST /lamps/$lamp/light
        \\    -> light_lamp ok
    );
    const lamp = "0a" ** 16;
    try inputs.run_begin(arena, database.path);
    const made = try inputs.request_before(arena, "/lamps", "{\"id\": \"" ++ lamp ++ "\"}");
    try database.execute("INSERT INTO lamps VALUES ('" ++ lamp ++ "')");
    try inputs.request_after("make_lamp", made);
    const lit = try inputs.request_before(arena, "/lamps/" ++ lamp ++ "/light", null);
    try inputs.request_after("light_lamp", lit);
    inputs.run_end();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const endings = try Endings.make(arena, &.{.{
        .name = "glow",
        .failure = "glow_failed",
        .named = &.{},
    }}, &.{});
    var generator = test_generator(arena, &inputs, &tables);
    generator.endings = &endings;
    _ = try generator.stories();
    try generator.begin();
    for (generator.choices) |*choice| choice.weight = 1;

    // Six requests of the run, each from another person.
    var context: Context = .{
        .action = inputs.actions.getPtr("light_lamp").?,
        .vary = 0,
        .junk = 0,
        .who = "p0",
    };
    var request = try generator.request_make(&context, "p0");
    const people = [_][]const u8{ "p0", "p1", "p2", "p3", "p4", "p5" };
    for (people) |who| {
        request.who = .{ .text = who };
        try generator.sent.append(arena, request);
    }

    // The first wrote to a row. Nothing has written to it since.
    const key = generator.key_random(try tables.holders(lamp));
    try generator.touched.append(arena, .{ .key = key, .value = lamp, .who = "p0", .request = 0 });
    try testing.expectEqual(@as(?Request, null), generator.sent_overtaken());
    // A request of a story has, which is none of the run's to send again.
    try generator.touched.append(arena, .{ .key = key, .value = lamp, .who = "ann" });
    try testing.expectEqual(@as(?Request, null), generator.sent_overtaken());
    // The fifth has: the first is the one a late delivery would be.
    try generator.touched.append(arena, .{ .key = key, .value = lamp, .who = "p4", .request = 4 });
    try testing.expectEqualStrings("p0", generator.sent_overtaken().?.who.text);

    // A repeat is the last request, the overtaken one, or one of the
    // last four; now and then from someone else.
    generator.again = 100;
    var seen = [_]u32{0} ** people.len;
    var others: u32 = 0;
    for (0..300) |_| {
        const again = (try generator.request_next()).?;
        for (people, &seen) |who, *count| {
            if (std.mem.eql(u8, again.who.text, who)) count.* += 1;
        }
        if (again.who.text[0] != 'p') others += 1;
    }
    try testing.expect(seen[0] > 40);
    try testing.expectEqual(@as(u32, 0), seen[1]);
    try testing.expect(seen[2] > 0);
    try testing.expect(seen[3] > 0);
    try testing.expect(seen[4] > 0);
    try testing.expect(seen[5] > 60);
    try testing.expect(others > 20);
    try testing.expect(others < 120);

    // After a worker ended, the request that asked for it is sent again
    // as it was, half the time, before any other about its row.
    var asking: u32 = 0;
    for (0..40) |_| {
        generator.pursuit = .{
            .place = 0,
            .id = stdx.parse_uuid(lamp).?,
            .row = .{ .key = key, .value = lamp, .who = "p3" },
            .left = 2,
            .kind = .twice,
            .request = 1,
        };
        generator.made = .empty;
        try testing.expect(try generator.pursuit_next(&.{}));
        const sent = &generator.made.items[generator.made.items.len - 1].action.request;
        if (std.mem.eql(u8, sent.who.text, "p1")) asking += 1;
        // Not sent yet, it may be before the next of them.
        const again = sent.path.text.ptr == generator.sent.items[1].path.text.ptr and
            sent.who.text[0] == 'p' and sent.who.text[1] == '1';
        if (again) try testing.expectEqual(@as(?u32, null), generator.pursuit.?.request);
        if (!again and sent.who.text[0] == 'p') {
            try testing.expectEqual(@as(?u32, 1), generator.pursuit.?.request);
        }
    }
    try testing.expect(asking > 5);
    try testing.expect(asking < 30);

    // What a request wrote to is known by the request, and a worker
    // that ends by the one that asked for it.
    generator.request_last = 3;
    try generator.observe("p3", "light_lamp", "/lamps/" ++ lamp ++ "/light", null);
    const touched = generator.touched.items;
    try testing.expectEqual(@as(?u32, 3), touched[touched.len - 1].request);
    generator.pursuit = null;
    generator.twice = 100;
    try generator.ran.append(arena, .{ .place = 0, .id = stdx.parse_uuid(lamp).?, .request = 2 });
    try generator.names.append(arena, .{
        .name = "mine",
        .shown = "mine",
        .value = .{ .text = lamp },
    });
    try testing.expect(try generator.worker_end_turn(.{
        .worker = "glow",
        .id = stdx.parse_uuid(lamp).?,
        .seconds_left = 30,
    }));
    try testing.expectEqual(@as(?u32, 2), generator.pursuit.?.request);
}

test "random steps: a run's quiet end ends what runs, and the crons run once more" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs = try check_random_inputs.test_inputs(arena,
        \\ann POST /orders {"id": "$order"}
        \\    -> place_order ok
    );
    const endings = try Endings.make(arena, &.{.{
        .name = "charge",
        .failure = "charge_failed",
        .named = &.{},
    }}, &.{});
    const id = "00000000000000000000000000000001";
    const names = [_]Name{.{ .name = "mine", .shown = "mine", .value = .{ .text = id } }};
    const running = [_]Running{
        .{ .worker = "charge", .id = stdx.parse_uuid(id).?, .seconds_left = 30 },
    };
    const minute = std.time.ms_per_min;
    const Case = struct { crons: []const Cron, after: ?check_steps.After };
    const cases = [_]Case{
        // An hour: 60 runs of the cron of every minute, and the hour's.
        .{ .crons = &.{
            .{ .name = "a", .interval_ms = minute },
            .{ .name = "b", .interval_ms = 60 * minute },
        }, .after = .{ .count = 1, .unit = .h } },
        // A day would be 1,440 of them: a minute, and the day's waits.
        .{ .crons = &.{
            .{ .name = "a", .interval_ms = minute },
            .{ .name = "b", .interval_ms = 24 * 60 * minute },
        }, .after = .{ .count = 1, .unit = .m } },
        .{ .crons = &.{
            .{ .name = "a", .interval_ms = 90 * std.time.ms_per_s },
        }, .after = .{ .count = 90, .unit = .s } },
        .{ .crons = &.{}, .after = null },
    };
    for (cases) |case| {
        var generator = test_generator(arena, &inputs, &tables);
        generator.endings = &endings;
        generator.crons = case.crons;
        _ = try generator.stories();
        try generator.begin();
        generator.twice = 100;
        generator.pursuit = .{
            .place = 0,
            .id = running[0].id,
            .row = .{ .key = 0, .value = id, .who = "ann" },
            .left = 2,
            .kind = .late,
        };

        // What runs is ended as its turn says (run 0 is dealt `threw`),
        // and nothing follows it: what was pursued is let go.
        const ended = try generator.quiet(&names, &running);
        try testing.expectEqual(@as(usize, 1), ended.len);
        try testing.expect(ended[0].action.worker_end.ending == .threw);
        try testing.expectEqual(@as(?Pursuit, null), generator.pursuit);
        const next = try generator.quiet(&names, &running);
        try testing.expect(next[0].action.worker_end.ending == .no_answer);

        // Nothing runs: the crons' time, once.
        const passed = try generator.quiet(&names, &.{});
        if (case.after) |after| {
            try testing.expectEqual(@as(usize, 1), passed.len);
            try testing.expectEqual(after, passed[0].action.after);
        } else try testing.expectEqual(@as(usize, 0), passed.len);
        try testing.expectEqual(@as(usize, 0), (try generator.quiet(&names, &.{})).len);
        // What began in that time is ended too; the time does not pass
        // again.
        try testing.expect((try generator.quiet(&names, &running))[0].action == .worker_end);
        try testing.expectEqual(@as(usize, 0), (try generator.quiet(&names, &.{})).len);
    }

    // A worker whose id no step named cannot be ended by one: it is left.
    var generator = test_generator(arena, &inputs, &tables);
    generator.endings = &endings;
    _ = try generator.stories();
    try generator.begin();
    try testing.expectEqual(@as(usize, 0), (try generator.quiet(&.{}, &running)).len);
}

test "random steps: half of a check's runs make each cron late, by a wait a server has" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const arena = arena_state.allocator();
    var database = try check_random_tables.TestDatabase.init(arena, tmp.dir, test_tables);
    defer database.deinit();

    var tables = try Tables.open(arena, database.path);
    defer tables.close();

    const inputs = try check_random_inputs.test_inputs(arena,
        \\tidy runs 20s late
        \\ann POST /orders {"id": "$order"}
        \\    -> place_order ok
    );
    const crons = [_]Cron{
        .{ .name = "tidy", .interval_ms = 30 * std.time.ms_per_s },
        .{ .name = "count", .interval_ms = std.time.ms_per_hour },
    };
    const runs_count = 32;
    // By cron: the runs that made it late, the most it was, and those
    // past its interval.
    var late_runs = [_]u32{ 0, 0 };
    var late_most = [_]u32{ 0, 0 };
    var late_long = [_]u32{ 0, 0 };
    for (0..runs_count * 8) |number| {
        var generator = test_generator(arena, &inputs, &tables);
        generator.crons = &crons;
        generator.run = @intCast(number % runs_count);
        generator.prng = PRNG.from_seed(number);
        // A test's own `runs late` is not a run's: the run says its own.
        for (try generator.stories()) |*step| try testing.expect(step.action != .runs_late);
        try generator.begin();
        var before = generator.prng;
        const steps = try generator.crons_late();
        try testing.expectEqual(crons.len, generator.late_seconds.len);
        // The run's own stream is where it was: its requests draw what
        // they drew when no cron was late.
        var after = generator.prng;
        try testing.expectEqual(before.int(u64), after.int(u64));
        if (generator.run < runs_count / 2) {
            // The first half: nothing said.
            try testing.expectEqual(@as(usize, 0), steps.len);
            for (generator.late_seconds) |seconds| try testing.expectEqual(@as(u32, 0), seconds);
            continue;
        }
        var said: usize = 0;
        for (&crons, generator.late_seconds, 0..) |*cron, seconds, place| {
            const interval_seconds = cron.interval_ms / std.time.ms_per_s;
            // What a written test may say: `check_before.zig`.
            try testing.expect(seconds <= @max(interval_seconds, 300));
            if (seconds == 0) continue;
            const late = steps[said].action.runs_late;
            said += 1;
            try testing.expectEqualStrings(cron.name, late.cron.text);
            try testing.expectEqual(seconds, late.late.seconds());
            late_runs[place] += 1;
            late_most[place] = @max(late_most[place], seconds);
            late_long[place] += @intFromBool(seconds > interval_seconds);
        }
        try testing.expectEqual(said, steps.len);
        // The quiet end waits for the latest of them.
        const quiet = generator.quiet_after().?;
        try testing.expect(quiet.seconds() >= 30 + generator.late_seconds[0]);
    }
    // Most of the 128 late runs make each cron late; the one of every 30
    // seconds now and then by more, up to five minutes; the one of every
    // hour never by more than its hour.
    for (late_runs) |count| try testing.expect(count > 96);
    try testing.expect(late_long[0] > 4);
    try testing.expect(late_long[0] < 40);
    try testing.expect(late_most[0] > 30);
    try testing.expect(late_most[0] <= 300);
    try testing.expectEqual(@as(u32, 0), late_long[1]);
    try testing.expect(late_most[1] > 3000);

    try testing.expect(!late_dealt(0, 32));
    try testing.expect(!late_dealt(15, 32));
    try testing.expect(late_dealt(16, 32));
    try testing.expect(late_dealt(31, 32));
}

test "random steps: data is written as a person spaces it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const text = "{\"a\": [1, 2.5, null, true], \"b\": {\"c\": \"x\\ny\"}, \"d\": [], \"e\": {}}";
    const value = try check_random_inputs.json_read(arena, text);
    try testing.expectEqualStrings(text, try data_text(arena, value));
}
