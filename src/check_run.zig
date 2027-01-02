//! Plays a written test (`check_steps.zig`): its steps against the
//! project's own handlers and a real database, in the simulated server
//! (`sim_project.zig`), and says whether each came to what it expects.
//!
//! One test is one server: a new database, a new handlers' process, and
//! the same start as every other's. So a test depends on no other, and
//! two runs of it are the same run: its clock stands, its server's
//! random source begins as every run's, and the ids of its `$names` are
//! made of their names (`Values.id_of`).
//!
//! A step is given to the server as a browser or a worker would give
//! it, and the server is left to come to rest. What answered, what was
//! written and what the page says are then read from what the server
//! sent and what it wrote in its own files (`sim_records.zig`). The
//! first step that does not hold ends the test: those after it stand on
//! it, and would fail for its reason and not for theirs.
//!
//! How a request is sent: as the browser's engine sends a page's calls
//! (`Engine-Request`), when the project's pages run it, so that every
//! answer an action gives can be delivered: a navigation is refused a
//! script call. A person has a cookie jar and one page open.
//!
//! The steps `check` makes itself (`check_random.zig`) are played here
//! too, by the same code, one at a time (`Play`) and with nothing
//! expected of them (`Setup.expects`).

const std = @import("std");
const assert = std.debug.assert;

const stdx = @import("stdx");
const App = @import("app.zig");
const auth = @import("dte/auth.zig");
const authorizer = @import("dte/authorizer.zig");
const check_failure = @import("check_failure.zig");
const check_made = @import("check_made.zig");
const check_packs = @import("check_packs.zig");
const check_page = @import("check_page.zig");
const check_pages = @import("check_pages.zig");
const check_pages_has = @import("check_pages_has.zig");
const check_random_inputs = @import("check_random_inputs.zig");
const check_steps = @import("check_steps.zig");
const check_worker_code = @import("check_worker_code.zig");
const checksum = @import("dte/checksum.zig").checksum;
const constants = @import("dte/constants.zig");
const failure_record = @import("dte/failure_record.zig");
const failures_command = @import("failures_command.zig");
const pack_name = @import("dte/pack_name.zig");
const protocol = @import("dte/protocol.zig");
const replay = @import("replay_command.zig");
const sim_io = @import("sim_io.zig");
const sim_project = @import("sim_project.zig");
const sim_records = @import("sim_records.zig");
const wal_format = @import("dte/wal.zig");
const sqlite = @import("dte/sqlite.zig");
const storage_tables = @import("dte/storage.zig");
const c = sqlite.c;

const DispatchId = @import("dte/pending_dispatch.zig").DispatchId;
const PendingDispatch = @import("dte/pending_dispatch.zig").PendingDispatch;
const Failure = check_failure.Failure;
const Operation = check_failure.Operation;
const Step = check_steps.Step;
const StepRun = check_failure.StepRun;
const Test = check_steps.Test;
const Value = check_steps.Value;
const Word = check_steps.Word;

pub const Simulation = sim_project.SimulationType(Driver);

/// The earliest a test begins (`at`).
const start_min_us: i64 = @as(i64, check_steps.minutes_min) * std.time.us_per_min;

/// The slots of a run's failure record, which keeps every CALL for
/// `replay`: more than one step can make between two reads. The file is
/// sparse: a slot costs the disk what is in it.
const record_slots = 4_096;

/// The most rows of a step's SELECT that are counted: a step expects 64
/// at most (`check_steps.rows_max`), and past this many the exact count
/// tells a person no more.
pub const rows_counted_max = 10_000;

/// How many of the operations of one step are kept before one that says
/// nothing new is only counted (`Runner.operations_fold`). What it bounds:
/// the memory a step takes, about 10 KiB, however long it lets pass. Why
/// 64: more than a failure (12) or `repl` (8) shows of what a step ran, so
/// that what is shown is what it would be with all of them kept.
pub const operations_kept_max = 64;

comptime {
    assert(operations_kept_max > check_failure.lines_shown_max);
    // The limit's own reason: three crons of every ten seconds, in the
    // time a session lives.
    assert(check_steps.step_operations_max >=
        3 * constants.session_lifetime_ms / (10 * std.time.ms_per_s));
}

/// The most work of one step's SELECT, in instructions of SQLite's
/// machine, so that a query with no end fails its test and does not
/// hold the run: a few seconds. A query of a test reads tens of rows, a
/// few hundred instructions.
const sql_instructions_max = 200_000_000;
const sql_instructions_between = 1_000_000;

/// The CALLs of a run, each with what the handlers answered: they are
/// given again after it (`check_again.zig`).
pub const Calls = struct {
    arena: std.mem.Allocator,
    items: std.ArrayListUnmanaged(Call) = .empty,
    size: usize = 0,

    pub const Call = struct {
        /// The step that made it.
        step: u32,
        call: []const u8,
        answer: []const u8,
    };

    /// The most bytes kept of one run: its memory. A CALL with its answer
    /// is a page and the rows it shows, tens of KiB; a run of the longest
    /// kind makes a thousand. Those past it are not given again.
    const size_max = 64 * 1024 * 1024;

    fn add(calls: *Calls, step: u32, call: []const u8, answer: []const u8) !void {
        assert(call.len > 0);
        assert(answer.len > 0);
        if (calls.size + call.len + answer.len > size_max) return;
        calls.size += call.len + answer.len;
        try calls.items.append(calls.arena, .{
            .step = step,
            .call = try calls.arena.dupe(u8, call),
            .answer = try calls.arena.dupe(u8, answer),
        });
    }
};

/// What `check` gives the simulation: how a worker's run ends, when a
/// step says so. Until one does, every run goes on.
pub const Driver = struct {
    ending: ?struct { id: DispatchId, end: sim_project.RunEnd } = null,
    calls: ?*Calls = null,
    /// The step being played.
    step: u32 = 0,

    /// The clock stands but between two turns of the server
    /// (`Runner.time_pass`): nothing to give it here.
    pub fn tick_give(_: *Driver, sim: *Simulation) void {
        assert(sim.clock.now_us >= start_min_us);
    }

    /// The crons run as the server's own schedule has them; one that a
    /// step made late is held back where time passes (`Runner.crons_hold`).
    pub fn crons_give(_: *Driver, sim: *Simulation) void {
        assert(sim.options.ticks_stand);
    }

    pub fn answer_given(driver: *Driver, call: []const u8, answer: []u8) !void {
        assert(answer.len > 0);
        if (driver.calls) |calls| try calls.add(driver.step, call, answer);
    }

    pub fn run_end(driver: *Driver, sim: *const Simulation, index: usize) !?sim_project.RunEnd {
        const ending = driver.ending orelse return null;
        if (!sim.server.worker_dispatch.entries[index].dispatch_id().eql(ending.id)) return null;
        driver.ending = null;
        return ending.end;
    }
};

pub const Setup = struct {
    allocator: std.mem.Allocator,
    /// The database of this run: new.
    db: [:0]const u8,
    /// The command that starts the handlers, a process it started that no
    /// run has used, and where one is kept between runs: with both, this
    /// one is kept after it.
    handlers: []const u8,
    handlers_started: ?replay.HandlersProcess = null,
    handlers_kept: ?*?Simulation.HandlersKept = null,
    /// Used by one run after the other: megabytes.
    sim: *Simulation,
    frames: *[failure_record.frames_size]u8,
    /// Where the run's CALLs are kept, when they are wanted.
    calls: ?*Calls = null,
    /// What learns from the run which rows its requests name.
    learn: ?*check_random_inputs.Inputs = null,
    /// Whether what a step expects is held to what it came to. A run that
    /// `check` makes up expects nothing: `StepRun` says what each came to.
    expects: bool = true,
    /// The process of the pages a test opens (`check_pages.zig`); none,
    /// and no test here opens one.
    pages: ?*check_pages.Process = null,
    /// What the database begins as: what the migrations make, or with
    /// the kept rows the test begins from (`from`, `check_kept.zig`).
    made: *const check_made.Made,
    /// `repl` (`repl.zig`), which goes on after a step whose
    /// expectation does not hold: an end of a worker whose `given` is not
    /// what the worker was told is played all the same, so that the step
    /// is whole (`Failure.step_whole`). A test ends at that step, and its
    /// worker is left as it was.
    repl: bool = false,
    /// What runs each worker's own code, with the data of the first step
    /// that ends it (`check_worker_code.zig`); none, and no worker's is.
    workers: ?*check_worker_code.Runs = null,
};

pub const Result = struct {
    /// The steps played, the last of which failed when `failure` is one.
    steps: []const StepRun,
    /// How long the log was before the first.
    log_start: u64,
    /// The run's `$names` and their values.
    names: []const check_failure.Name,
    failure: ?Failure,
    /// The workers that still ran when a test that passed ended, each
    /// once: the clock had asked for them (`Runner.workers_left`).
    left: []const []const u8 = &.{},
};

/// Play `written`. What is returned is `arena`'s memory. An error is one
/// of the run's own (no memory, no disk, a handlers' process that never
/// starts), never the test's.
pub fn run(arena: std.mem.Allocator, setup: *const Setup, written: *const Test) !Result {
    assert(written.steps.len > 0);
    assert(setup.expects);
    // A test says what each step answers: only `repl`'s may not.
    for (written.steps) |*step| assert(step.answer == .said);
    var play: Play = undefined;
    try play.open(arena, setup, written);
    defer play.close();

    const failure: ?Failure = for (0..written.steps.len) |index| {
        if (try play.step(@intCast(index))) |found| break found;
    } else try play.end_failure();
    return play.result(failure);
}

/// A run in the making: opened, each step played in its order, closed.
/// The steps of `written` may be added to between two of them.
pub const Play = struct {
    driver: Driver,
    runner: Runner,
    setup: *const Setup,
    log_start: u64,

    /// Each of the three, for `repl`, which says them all: in the order
    /// `end_failure` asks them.
    pub const end_failures_max = 3;

    pub fn end_failures(play: *Play) ![end_failures_max]?Failure {
        assert(play.setup.repl);
        return .{
            try play.runner.packs_left(play.setup.db),
            try play.runner.workers_left(play.log_start),
            try play.runner.given_missing(),
        };
    }

    /// What a test whose every step held still fails for, at its end; a
    /// run of `repl` says the same of its steps, and fails for none of it.
    pub fn end_failure(play: *Play) !?Failure {
        return try play.runner.packs_left(play.setup.db) orelse
            // After the files: a worker that still runs holds those it was
            // given, and one that `check` left out of a run made shorter
            // would hide what the run is kept for.
            try play.runner.workers_left(play.log_start) orelse
            try play.runner.given_missing();
    }

    /// Where it is: the simulation keeps pointers into it.
    pub fn open(
        play: *Play,
        arena: std.mem.Allocator,
        setup: *const Setup,
        written: *const Test,
    ) !void {
        if (setup.expects) assert(written.steps.len > 0);
        assert(setup.handlers_started != null or setup.handlers_kept != null);
        // Pair: a test's `from` and the rows its run is given.
        assert((written.from != null) == setup.made.kept);
        const sim = setup.sim;
        play.setup = setup;
        play.driver = .{ .calls = setup.calls };
        const start_minutes = if (written.steps.len == 0)
            check_steps.start_minutes
        else switch (written.steps[0].action) {
            .at => |at| at.minutes,
            else => check_steps.start_minutes,
        };
        const start_us = @as(i64, start_minutes) * std.time.us_per_min;
        sim.init(setup.allocator, arena, &play.driver, setup.db, start_us, .{
            .lineage = 1,
            .secret_key = sim_io.test_key,
            .record_slots = record_slots,
            .handlers = setup.handlers,
            .workers = if (App.has_workers()) constants.worker_processes_max else 0,
            .ticks_stand = true,
            .made = setup.made,
        });
        sim.handlers_started = setup.handlers_started;
        sim.handlers_kept = setup.handlers_kept;
        errdefer sim.stop();

        try sim.start();
        try crons_wait(sim);
        play.runner = .{
            .arena = arena,
            .scratch = std.heap.ArenaAllocator.init(setup.allocator),
            .sim = sim,
            .written = written,
            .records = .{
                .path = try sim.path(".failures"),
                .slot_count = record_slots,
                .frames = setup.frames,
            },
            .values = .{ .arena = arena },
            .commits_start = sim.storage.commits.counter,
            .expects = setup.expects,
            .repl = setup.repl,
            .learn = setup.learn,
            .workers = setup.workers,
            .pages = if (setup.pages) |process| .{ .process = process } else null,
        };
        errdefer play.runner.scratch.deinit();

        if (setup.learn) |learn| try learn.run_begin(arena, setup.db);
        play.log_start = try play.runner.log_size();
    }

    /// As if every cron had just run: each is first due a whole interval
    /// after the test begins. A server runs them all as it starts, which
    /// would put them all in every test's first step.
    fn crons_wait(sim: *Simulation) !void {
        for (sim.crons()) |*entry| {
            assert(entry.state == .due);
            entry.state = .waiting;
            entry.wait_ticks = entry.interval_ticks;
        }
        // From this tick, not from the server's first.
        sim.server.cron_schedule.tick_last = sim.server.tick_count;
        try sim.settle();
    }

    /// Play the next step; null when it holds.
    pub fn step(play: *Play, index: u32) !?Failure {
        const runner = &play.runner;
        assert(index < runner.written.steps.len);
        assert(index == runner.steps.items.len);
        play.driver.step = index;
        const failure = try runner.play(&runner.written.steps[index], index);
        assert(runner.steps.items.len == index + 1);
        return failure;
    }

    pub fn result(play: *const Play, failure: ?Failure) !Result {
        const runner = &play.runner;
        return .{
            .steps = runner.steps.items,
            .log_start = play.log_start,
            // A copy: the run is over when they are read.
            .names = try runner.arena.dupe(
                check_failure.Name,
                runner.values.names.const_slice(),
            ),
            .failure = failure,
            .left = if (failure == null) runner.left else &.{},
        };
    }

    pub fn close(play: *Play) void {
        if (play.setup.learn) |learn| learn.run_end();
        if (play.runner.pages) |*pages| pages.close();
        play.runner.scratch.deinit();
        play.runner.sim.stop();
        play.* = undefined;
    }
};

pub const Runner = struct {
    arena: std.mem.Allocator,
    /// What reading the records takes, let go after each read.
    scratch: std.heap.ArenaAllocator,
    sim: *Simulation,
    written: *const Test,
    records: sim_records.Reader,
    values: Values,
    /// How many transactions had committed before the first step: a
    /// migration may write rows.
    commits_start: u64,
    people: stdx.BoundedArrayType(Person, check_steps.people_max) = .{},
    steps: std.ArrayListUnmanaged(StepRun) = .empty,
    /// Those the step being played ran.
    operations: std.ArrayListUnmanaged(Operation) = .empty,
    /// How many it ran, those that were folded with them.
    ran: u32 = 0,
    /// Where in `operations` the clock's last run is, when it says
    /// nothing new: the next such run takes its place.
    clock_last: ?usize = null,
    /// The statuses answered so far, each once.
    statuses: std.StringHashMapUnmanaged(void) = .empty,
    /// By the schedule's index of each cron: the ticks its next run comes
    /// after it is due (`runs late`). Zero when no step said so, and from
    /// when that run was held back.
    late_ticks: [constants.crons_max]u32 = @splat(0),
    expects: bool,
    /// `Setup.repl`.
    repl: bool,
    learn: ?*check_random_inputs.Inputs,
    workers: ?*check_worker_code.Runs = null,
    /// The last request that was sent, its `$names` filled in.
    sent: ?Sent = null,
    /// `rows_changed_watch`.
    framework_rows: u64 = 0,
    /// The records of what ran that could not be kept, as of the last
    /// step (`unrecorded`).
    records_lost: u64 = 0,
    /// The runs a step of the test ended: the action each end ran is that
    /// step's own, and not the clock's (`asked_by_clock`).
    ended: std.ArrayListUnmanaged(DispatchId) = .empty,
    /// The workers the clock asked for that still run at the test's end.
    left: []const []const u8 = &.{},
    /// What the worker of the step being played was given: the list an
    /// auditor reads looks at it, and a test `check` makes states it.
    given: ?check_failure.Given = null,
    /// The workers' ends so far that do not say what the worker was given,
    /// each with the line that would.
    ungiven: std.ArrayListUnmanaged(check_failure.Addition) = .empty,
    /// Why nothing more can be asked of this server: a handler that ended
    /// its process or never answered, or a step too long.
    stopped: ?anyerror = null,
    /// The pages its people have open, when the command has any.
    pages: ?check_pages.Session = null,

    pub const Sent = struct { path: []const u8, body: ?[]const u8 };

    /// A browser: its cookies, and the calls its page made.
    pub const Person = struct {
        name: []const u8,
        cookie: ?[]const u8 = null,
        calls: u32 = 0,
        /// They opened a page (`opens`), which runs its own code.
        page_open: bool = false,
    };

    fn play(runner: *Runner, step: *const Step, index: u32) !?Failure {
        runner.operations = .empty;
        runner.ran = 0;
        runner.clock_last = null;
        if (runner.pages) |*pages| pages.step_begin();
        const played = runner.play_checked(step, index);
        var failure = played catch |err| return runner.error_fail(step, index, err);
        if (failure) |*found| try check_pages.failure_fill(runner, found);
        return failure;
    }

    fn error_fail(runner: *Runner, step: *const Step, index: u32, err: anyerror) !?Failure {
        const Words = struct { label: []const u8, note: []const u8 };
        const words: Words = if (check_pages.error_words(err)) |found|
            .{ .label = found.label, .note = found.note }
        else if (try simulation_error(runner.arena, err, runner.sim.call_operation)) |found|
            .{ .label = found.label, .note = found.note }
        else
            return err;
        runner.stopped = err;
        try runner.step_done(null);
        var failure = try runner.fail(index, step_at(step), "{s}", .{words.label});
        failure.note = words.note;
        failure.held = runner.sim.call_held();
        try check_pages.failure_fill(runner, &failure);
        return failure;
    }

    /// The step, and what holds of every step whatever it expects.
    fn play_checked(runner: *Runner, step: *const Step, index: u32) !?Failure {
        const played = switch (step.action) {
            .request => |*request| runner.request_play(request, index),
            .worker_end => |*end| runner.worker_end_play(end, index),
            .expect => |*expect| runner.expect_play(expect, index),
            .let => |*let| runner.let_play(let, index),
            .at => |at| runner.at_play(at, index),
            .after => |after| runner.after_play(after, index),
            .packs => |*packs| runner.packs_play(packs),
            .runs_late => |*late| runner.runs_late_play(late, index),
            .page => |*page| check_pages.play(runner, page, index),
            // Its list's steps are in its place (`check_lists.expand`).
            .plays => unreachable,
        };
        const failure = try played;
        // Before anything is read from the records: what a step says of
        // its actions is said from them.
        if (runner.expects) if (try runner.unrecorded(step, index)) |lost| return lost;
        if (failure != null or !runner.expects) return failure;
        // A page another person has open may be what this step broke.
        if (try check_pages.step_failure(runner, index, step_at(step))) |found| return found;
        // Whatever the step expects, an operation of it that gave no
        // status is a mistake in the application.
        for (runner.steps.items[index].operations) |*operation| {
            // A request that no action took, of a step that does not say
            // which action takes it (`repl`'s): nothing ran, and that
            // is what is printed.
            if (step.answer == .unsaid and operation.answer == .failed and
                operation.answer.failed.cause.declined()) continue;
            if (operation.failed()) {
                return (try runner.operation_fail(operation, index)).whole();
            }
        }
        return null;
    }

    /// A step whose actions could not all be recorded fails, and is not
    /// played whole: which actions ran, and what each answered, is read
    /// from the records (`operations_take`), and a step that is held to
    /// nothing (`repl`'s, a clock's) would pass with an action of it
    /// unseen. A full disk does this: the server runs on when a record
    /// cannot be written (`failure_record.Writer`, which counts them).
    fn unrecorded(runner: *Runner, step: *const Step, index: u32) !?Failure {
        const writer = &runner.sim.failures;
        const lost = writer.unwritten + writer.dropped;
        assert(lost >= runner.records_lost);
        if (lost == runner.records_lost) return null;
        const count = lost - runner.records_lost;
        runner.records_lost = lost;
        return try runner.fail(index, step.line, "what it ran is not all known: {d} of " ++
            "the records of its actions could not be kept (a disk with no room left does " ++
            "this)", .{count});
    }

    /// Where a step fails as a whole: at the action it expects.
    pub fn step_at(step: *const Step) Word {
        // The words of an answer that is not written are nowhere.
        if (step.answer == .unsaid) return step.line;
        return switch (step.action) {
            .request => |*request| request.expected.action,
            .worker_end => |*end| end.status,
            .page => |*page| page.who,
            else => step.line,
        };
    }

    /// The step's end: what it did is read, and kept. The pages that
    /// are open come to rest first: what they then ask for is the step's.
    pub fn step_done(runner: *Runner, page: ?[]const u8) !void {
        try check_pages.rest(runner);
        try runner.operations_take();
        try runner.steps.append(runner.arena, .{
            .operations = runner.operations.items,
            .ran = runner.ran,
            .page = page,
            .log_end = try runner.log_size(),
            .log_op_next = runner.sim.wal.op,
            .commits_end = runner.sim.storage.commits.counter,
            .given = runner.given,
        });
        runner.given = null;
    }

    fn log_size(runner: *Runner) !u64 {
        const file = try std.fs.cwd().openFile(try runner.sim.path(".wal"), .{});
        defer file.close();

        return (try file.stat()).size;
    }

    pub fn fail(
        runner: *Runner,
        index: u32,
        at: Word,
        comptime label: []const u8,
        label_args: anytype,
    ) !Failure {
        return .{
            .step = index,
            .at = at,
            .label = try std.fmt.allocPrint(runner.arena, label, label_args),
            // A copy: the runner is gone when the failure is read.
            .names = try runner.arena.dupe(
                check_failure.Name,
                runner.values.names.const_slice(),
            ),
        };
    }

    // --- Requests ---

    fn request_play(runner: *Runner, request: *const check_steps.Request, index: u32) !?Failure {
        runner.sent = null;
        const bytes = switch (try runner.request_bytes(request, .script)) {
            .bytes => |bytes| bytes,
            .too_long => |at| {
                try runner.step_done(null);
                return try runner.fail(index, at, "longer than the server reads, with the " ++
                    "values of its `$names`", .{});
            },
        };
        const before = if (runner.learn) |learn|
            try learn.request_before(runner.arena, runner.sent.?.path, runner.sent.?.body)
        else
            null;
        const response = try runner.request_send(request, bytes);
        const person = runner.person_of(request.who.text);
        const cookie_before = person.cookie;
        const set = sim_project.header_value(response.bytes, "Set-Cookie");
        if (set) |cookie| {
            assert(std.mem.startsWith(u8, cookie, auth.cookie_name ++ "="));
            person.cookie = cookie[0 .. std.mem.indexOfScalar(u8, cookie, ';') orelse cookie.len];
        }
        // What the request itself ran, before its page asks for more.
        try runner.operations_take();
        const answer_at: ?usize = for (runner.operations.items, 0..) |*operation, at| {
            if (operation.kind == .request) break at;
        } else null;
        const page = if (request.opens) page: {
            try check_pages.opened(runner, person, runner.sent.?.path, response.bytes);
            break :page try check_pages.text_of(runner, person.name);
        } else try check_page.text_of(runner.arena, response.bytes);
        try runner.step_done(page);
        const answer: ?*const Operation = if (answer_at) |at|
            &runner.operations.items[at]
        else
            null;
        if (!runner.expects) {
            // It is left out of what is kept of the run, so that it must
            // leave nothing.
            if (answer == null or answer.?.refused()) person.cookie = cookie_before;
            return null;
        }
        if (answer != null and before != null) {
            try runner.learn.?.request_after(answer.?.action, before.?);
        }
        // From here on the request was sent and answered: what does not
        // hold is what the step expects, and no more (`Failure.step_whole`).
        const said = runner.written.steps[index].answer == .said;
        if (!said) {
            assert(request.expected.action.text.len == 0);
            // Nothing of it is on record: no action began, and a step
            // that says nothing of its answer says that, and fails.
            if (answer == null) {
                const line = runner.written.steps[index].line;
                return (try runner.fail(index, line, "no action took it", .{})).whole();
            }
            return try runner.page_check(request, page, response.bytes, index);
        }
        if (try runner.answer_check(request, answer, index)) |found| {
            var failure = found.whole();
            // The application's own page, and not the framework's of a
            // request that failed.
            if (answer != null and !answer.?.failed()) failure.page = page;
            return failure;
        }
        return runner.page_check(request, page, response.bytes, index);
    }

    /// Sent as a page's script asks. An action that shows a file
    /// (`page.pack`) cannot be asked so: its address stands in the markup,
    /// and the browser asks for it itself, as it does here a second time.
    fn request_send(
        runner: *Runner,
        request: *const check_steps.Request,
        bytes: []const u8,
    ) !sim_project.Response {
        const response = try runner.sim.request_run(bytes);
        try runner.sim.settle();
        if (comptime !App.uses_pack) return response;
        try runner.operations_take();
        const index = for (runner.operations.items, 0..) |*operation, index| {
            if (operation.kind != .request) continue;
            if (operation.answer != .failed) return response;
            if (operation.answer.failed.cause != .pack_not_shown) return response;
            break index;
        } else return response;
        // It read, and was refused before anything of its answer was used.
        _ = runner.operations.orderedRemove(index);
        runner.ran -= 1;
        const again = try runner.request_bytes(request, .browser);
        const shown = try runner.sim.request_run(again.bytes);
        try runner.sim.settle();
        return shown;
    }

    pub fn person_of(runner: *Runner, name: []const u8) *Person {
        for (runner.people.slice()) |*person| {
            if (std.mem.eql(u8, person.name, name)) return person;
        }
        // No more than the test may have (`check_before.zig`).
        runner.people.push(.{ .name = name });
        return &runner.people.slice()[runner.people.count() - 1];
    }

    fn request_bytes(
        runner: *Runner,
        request: *const check_steps.Request,
        from: enum { script, browser },
    ) !union(enum) { bytes: []const u8, too_long: Word } {
        const person = runner.person_of(request.who.text);
        const path = try runner.values.path_filled(request.path.text);
        const body = if (request.body) |body| try runner.values.data_filled(body.text) else null;
        if (body) |filled| {
            if (filled.len > App.request_body_max()) return .{ .too_long = request.body.? };
        }
        if (path.len > http_path_max) return .{ .too_long = request.path };
        runner.sent = .{ .path = path, .body = body };

        var bytes: std.ArrayListUnmanaged(u8) = .empty;
        const writer = bytes.writer(runner.arena);
        try writer.print("{s} {s} HTTP/1.1\r\nHost: check\r\nConnection: close\r\n" ++
            "Sec-Fetch-Site: same-origin\r\n", .{
            check_steps.method_text(request.method),
            path,
        });
        if (App.engine_build != 0 and from == .script and !request.opens) {
            // Its page is the person's: a number that is never zero.
            person.calls += 1;
            const page = checksum(person.name) | 1;
            try writer.print("Engine-Request: {x:0>32} {d}\r\nEngine-Build: {x:0>32}\r\n", .{
                page,
                person.calls,
                App.engine_build,
            });
        }
        if (person.cookie) |cookie| try writer.print("Cookie: {s}\r\n", .{cookie});
        if (body) |filled| {
            try writer.print("Content-Type: application/json\r\nContent-Length: {d}\r\n", .{
                filled.len,
            });
        }
        try writer.writeAll("\r\n");
        if (body) |filled| try writer.writeAll(filled);
        return .{ .bytes = bytes.items };
    }

    /// Whether the action the step names answered, and its status.
    fn answer_check(
        runner: *Runner,
        request: *const check_steps.Request,
        answer: ?*const Operation,
        index: u32,
    ) !?Failure {
        const expected = &request.expected;
        const operation = answer orelse {
            var failure = try runner.fail(index, expected.action, "no action took it", .{});
            failure.note = try std.fmt.allocPrint(runner.arena, "the `route` of `{s}` refused " ++
                "the request (it returned null, or threw): a field it needs is missing from " ++
                "the data, misspelt, or not what it takes", .{expected.action.text});
            return failure;
        };
        // Its route turned the request away: which way is said below,
        // in the words its record holds.
        if (operation.answer == .failed and operation.answer.failed.cause.declined()) {
            return try runner.fail(index, expected.action, "no action took it", .{});
        }
        const same_action = std.mem.eql(u8, operation.action, expected.action.text);
        if (!same_action) {
            var failure = try runner.fail(index, expected.action, "`{s}` answered: {s}", .{
                operation.action,
                operation.answer_words(),
            });
            // Checked before the run with an id for each `$name`; a text
            // may be another route's fixed text.
            failure.note = try std.fmt.allocPrint(runner.arena, "with the values of its " ++
                "`$names`, this address is `{s}`'s", .{operation.action});
            return failure;
        }
        switch (operation.answer) {
            .status => |status| {
                if (std.mem.eql(u8, status, expected.status.text)) return null;
                return try runner.fail(index, expected.status, "it answered `{s}`", .{status});
            },
            .none, .failed => return try runner.operation_fail(operation, index),
        }
    }

    fn operation_fail(runner: *Runner, operation: *const Operation, index: u32) !Failure {
        assert(operation.failed());
        const step = &runner.written.steps[index];
        const at = if (step.answer == .unsaid) step.line else switch (step.action) {
            .request => |*request| request.expected.status,
            .worker_end => |*end| end.status,
            else => step.line,
        };
        return runner.fail(index, at, "`{s}` gave no status: {s}", .{
            operation.action,
            operation.answer_words(),
        });
    }

    fn page_check(
        runner: *Runner,
        request: *const check_steps.Request,
        page: []const u8,
        response: []const u8,
        index: u32,
    ) !?Failure {
        // Of a line that looks for an element (`shows #id "text"`).
        const where: check_pages_has.Where = if (request.opens)
            .{ .open = request.who.text }
        else
            .{ .answer = response };
        const asked = try check_pages_has.ask(runner, where, request.page);
        for (request.page, 0..) |*line, at| {
            if (line.has != null) {
                if (try asked.failure(runner, at, page, index)) |found| return found.whole();
                continue;
            }
            const said = try check_page.says(runner.arena, page, line.text);
            switch (line.kind) {
                .shows => if (said) continue,
                .hides => if (!said) continue,
            }
            var failure = try runner.fail(index, line.source, "{s}", .{
                if (said) "the page says it" else "the page does not say it",
            });
            failure.page = page;
            return failure.whole();
        }
        return null;
    }

    /// The operations that ran since the last read, each with its last
    /// CALL's answer, are the step's.
    pub fn operations_take(runner: *Runner) !void {
        defer _ = runner.scratch.reset(.retain_capacity);

        const arena = runner.arena;
        // The server was at rest at the last read: every operation of
        // then has ended.
        const read_before = runner.operations.items.len;
        for (try runner.records.read(runner.scratch.allocator())) |*record| {
            // A run's own record says why it failed: its failure action,
            // submitted after it, is what the application did about it.
            if (record.kind() == .worker_run) continue;
            const reference = record.header.reference;
            const known = for (runner.operations.items[read_before..]) |*operation| {
                if (operation.reference == reference) break operation;
            } else known: {
                const added = try runner.operations.addOne(arena);
                runner.ran += 1;
                added.* = .{ .kind = record.kind(), .action = "", .reference = reference };
                break :known added;
            };
            const action = App.operation_from_value(record.header.operation).?;
            known.action = App.operation_name(action);
            known.dispatch = .{
                .op = record.header.dispatch_op,
                .index = @intCast(record.header.dispatch_index),
            };
            if (record.call.len > 0) known.replayable = true;
            // The first of two CALLs has none: the next is the same
            // operation's, and has its answer.
            const answer = try runner.answer_of(record) orelse continue;
            known.answer = answer;
            if (comptime !App.uses_pack) continue;
            if (answer == .status) known.deletes = try deletes_of(
                arena,
                runner.scratch.allocator(),
                record,
            );
        }
    }

    /// What a CALL's record says its operation answered; null when that is
    /// the next CALL's to say.
    fn answer_of(runner: *Runner, record: *const sim_records.Record) !?Operation.Answer {
        const arena = runner.arena;
        if (record.header.cause != 0) {
            // A stack names the project's files whole: from its directory,
            // where this runs, they are the same on every machine.
            const directory = try std.process.getCwdAlloc(arena);
            const prefix = try std.mem.concat(arena, u8, &.{ directory, "/" });
            return .{ .failed = .{
                .cause = @enumFromInt(record.header.cause),
                .text = try std.mem.replaceOwned(u8, arena, record.header.text(), prefix, ""),
            } };
        }
        const answer = record.handle_answer() orelse return null;
        // Kept once: a step can run hundreds of thousands of actions.
        const status = try runner.statuses.getOrPut(arena, answer.status);
        if (!status.found_existing) status.key_ptr.* = try arena.dupe(u8, answer.status);
        return .{ .status = status.key_ptr.* };
    }

    // --- Workers ---

    fn worker_end_play(runner: *Runner, end: *const check_steps.WorkerEnd, index: u32) !?Failure {
        const id = switch (runner.values.get(end.id.text).?) {
            .text => |text| stdx.parse_uuid(text),
            else => null,
        } orelse {
            try runner.step_done(null);
            return try runner.fail(index, end.id, "its value is not an id, which is 32 " ++
                "lowercase hex digits", .{});
        };
        const place = switch (runner.run_of(end.worker.text, id)) {
            .one => |place| place,
            .waits => {
                try runner.step_done(null);
                var busy: u8 = 0;
                for (&runner.sim.server.worker_dispatch.entries) |*entry| {
                    busy += @intFromBool(entry.state != .free);
                }
                const failure = try runner.fail(index, end.worker, "it waits to run: {d} of " ++
                    "the {d} processes here are in a run, and what is free is kept for the " ++
                    "other workers", .{ busy, runner.sim.options.workers });
                return failure.noted(try std.fmt.allocPrint(
                    runner.arena,
                    "say how one asked for before it ends, first\n{s}",
                    .{try runner.running_words()},
                ));
            },
            .none, .several => |count| {
                try runner.step_done(null);
                const failure = try runner.fail(index, end.worker, "{s} for this id", .{
                    if (count == 0) "it does not run" else "it runs more than once",
                });
                return failure.noted(if (count == 0)
                    try runner.running_words()
                else
                    "which of them would end is not said: end the first before the second is " ++
                        "asked for");
            },
        };
        if (try runner.end_data_over(end)) |size| {
            try runner.step_done(null);
            return try runner.fail(index, end.ending.named.data.?, end_data_over_words, .{
                size,
                protocol.worker_result_max,
            });
        }
        const run_id = runner.sim.server.worker_dispatch.entries[place].dispatch_id();
        const id_copy: DispatchId = .{ .op = run_id.op, .index = run_id.index };
        try runner.ended.append(runner.arena, id_copy);
        // Before it ends: what it was given came first. A copy: the dispatch
        // is gone when the worker has ended.
        const dispatch = runner.sim.server.pending_index.find(id_copy).?;
        const told = try runner.arena.dupe(u8, dispatch.body_slice());
        // A run of `check`'s own is held to nothing, one it kept before too.
        // A test ends here when it is not what the step says. `repl`
        // plays the end all the same, and says it then.
        var given_wrong: ?Failure = null;
        if (runner.expects) if (end.given) |given| {
            if (try runner.given_check(given, told, index)) |failure| {
                if (!runner.repl) {
                    try runner.step_done(null);
                    return failure;
                }
                given_wrong = failure.whole();
            }
        };
        runner.given = .{
            .id = id,
            .run = id_copy,
            .data = told,
            .text = try check_failure.given_text(runner.arena, told, try runner.names_at(index)),
        };
        // The worker's own code, with what it was told and the rows as they
        // are now: before its end is played, which changes them.
        if (runner.workers) |workers| try workers.step(&.{
            .worker = end.worker.text,
            .failure_action = App.operation_name(App.worker_failures()[
                @intFromEnum(App.operation_from_name(end.worker.text).?)
            ].?),
            .id = id,
            .data = told,
            .given = runner.given.?.text,
            .now_ms = @intCast(@divFloor(runner.sim.clock.now_us, std.time.us_per_ms)),
            .timeout_ms = App.worker_timeouts_ms()[
                @intFromEnum(App.operation_from_name(end.worker.text).?)
            ].?,
            .context = &runner.sim.storage,
            .ask = worker_ask,
        });
        if (end.given == null and runner.expects) try runner.ungiven.append(runner.arena, .{
            .step = index,
            .text = try std.fmt.allocPrint(runner.arena, "given {s}", .{runner.given.?.text}),
        });
        const before = if (runner.learn) |learn| before: {
            if (end.ending != .named or end.ending.named.data == null) break :before null;
            const data = try runner.values.data_filled(end.ending.named.data.?.text);
            break :before try learn.request_before(runner.arena, "", data);
        } else null;
        try runner.worker_end_give(end, id, place, id_copy);
        if (before) |found| try runner.learn.?.request_after(end.ending.named.action.text, found);
        assert(runner.sim.driver.ending == null);
        try runner.step_done(null);
        // A run of `check`'s own expects nothing: the worker has ended,
        // and what its action came to is read from the step
        // (`check_random.zig`). Held to `ok`, an end that was ignored, or
        // whose action failed, would be left out of the run as a step
        // that did nothing, and its mistake with it.
        if (!runner.expects) return null;
        // The first thing that did not hold is the one said.
        if (given_wrong) |failure| return failure;
        // The worker has ended: what does not hold from here on is what
        // the step expects (`Failure.step_whole`). With no `->` (`repl`'s
        // step) nothing is; an action of it that gave no status
        // fails it all the same (`play_checked`).
        const said = runner.written.steps[index].answer == .said;
        if (!said) assert(end.status.text.len == 0);
        const action: App.Operation = switch (end.ending) {
            .named => |named| App.operation_from_name(named.action.text).?,
            else => App.worker_failures()[
                @intFromEnum(App.operation_from_name(end.worker.text).?)
            ].?,
        };
        const answer = for (runner.operations.items) |*operation| {
            if (!operation.dispatch.eql(id_copy)) continue;
            if (std.mem.eql(u8, operation.action, App.operation_name(action))) break operation;
        } else {
            const at = if (said) end.status else runner.written.steps[index].line;
            const failure = try runner.fail(index, at, "`{s}` did not run", .{
                App.operation_name(action),
            });
            return failure.whole();
        };
        if (!said) return null;
        const status = switch (answer.answer) {
            .status => |status| status,
            .none, .failed => return (try runner.operation_fail(answer, index)).whole(),
        };
        if (std.mem.eql(u8, status, end.status.text)) return null;
        return (try runner.fail(index, end.status, "it answered `{s}`", .{status})).whole();
    }

    /// A worker's query, asked of the run's database as the server asks
    /// it for a worker's process (`check_worker_code.Ask`).
    fn worker_ask(
        context: *anyopaque,
        sql: []const u8,
        parameters: []const u8,
        count: u8,
        all: bool,
        out: []u8,
    ) check_worker_code.Answer {
        const storage: *App.Storage = @ptrCast(@alignCast(context));
        const mode: protocol.QueryMode = if (all) .query_all else .query;
        if (storage.query_raw_worker(sql, parameters, count, mode, out)) |rows| {
            return .{ .rows = rows };
        }
        return .{ .refused = storage.raw_error() };
    }

    /// How many rows of the project's tables the server's connection has
    /// changed since `rows_changed_watch`: what SQLite counts of every row
    /// changed (`sqlite3_total_changes64`, those of a transaction that
    /// was rolled back among them), less the rows of the framework's own
    /// tables: the log's row, which every commit that asks for a worker
    /// or ends one writes, a revoked user's, a packed file's. `repl`
    /// reads it before and after a step to say that a step changed no
    /// row. What is taken off is at most what the framework changed (a
    /// row SQLite does not tell of is not taken off), so a zero is
    /// never said of a step that changed a row of the project's.
    pub fn rows_changed_total(runner: *const Runner) u64 {
        const total = c.sqlite3_total_changes64(runner.sim.storage.db);
        assert(total >= 0);
        return @as(u64, @intCast(total)) - runner.framework_rows;
    }

    /// The size of the data a worker's end names, with the values of its
    /// `$names` in it, when that is more than the server takes of a worker
    /// (`protocol.worker_result_max`); null when it is not, or the end
    /// names none. The parser holds the data as it is written to the same
    /// limit: only here are the values known. The one check of it, for a
    /// test and for `repl`: past it the server's own builder asserts.
    pub fn end_data_over(runner: *Runner, end: *const check_steps.WorkerEnd) !?usize {
        const named = switch (end.ending) {
            .named => |named| named,
            .threw, .timed_out, .no_answer => return null,
        };
        const data = named.data orelse return null;
        const filled = try runner.values.data_filled(data.text);
        return if (filled.len > protocol.worker_result_max) filled.len else null;
    }

    pub const end_data_over_words = "with the values of its `$names` it is {d} bytes, and a " ++
        "worker gives its action at most {d}";

    /// Count, from here on, the rows the server's connection changes in
    /// the framework's own tables (`rows_changed_total`). SQLite tells of
    /// each row an INSERT, an UPDATE or a DELETE changed, with its
    /// table's name (`sqlite3_update_hook`); nothing of the server's is
    /// changed by being told. For `repl`, once, when the run opens.
    pub fn rows_changed_watch(runner: *Runner) void {
        assert(runner.repl);
        assert(runner.framework_rows == 0);
        const before = c.sqlite3_update_hook(runner.sim.storage.db, framework_row_changed, runner);
        assert(before == null);
    }

    fn framework_row_changed(
        context: ?*anyopaque,
        _: c_int,
        _: [*c]const u8,
        table: [*c]const u8,
        _: c.sqlite3_int64,
    ) callconv(.C) void {
        const runner: *Runner = @ptrCast(@alignCast(context.?));
        const name = std.mem.span(table);
        if (std.mem.startsWith(u8, name, protocol.table_name_reserved_prefix)) {
            runner.framework_rows += 1;
        }
    }

    /// The `$names` and their values as the file of the step `index` may
    /// write them: a list knows a value the test's line gives it by the
    /// list's own name for it, and no other of the test's.
    fn names_at(runner: *Runner, index: u32) ![]const check_failure.Name {
        const all = runner.values.names.const_slice();
        const played = runner.written.steps[index].played orelse return all;
        const names = try runner.arena.dupe(check_failure.Name, all);
        for (names) |*known| {
            for (played.values) |*field| {
                if (field.value != .name) continue;
                if (std.mem.eql(u8, field.value.name, known.name)) known.shown = field.name.text;
            }
        }
        return names;
    }

    /// A test all of whose steps hold, and that ends a worker without a
    /// word of what the worker was told: it would pass whatever the
    /// application told it. All of them at once, so that they are written in
    /// one sitting, and after everything else that can fail: what the
    /// application gets wrong is said first.
    ///
    /// The value is shown to be read, not to be trusted: it is what the
    /// application does today.
    fn given_missing(runner: *Runner) !?Failure {
        assert(runner.expects);
        if (runner.ungiven.items.len == 0) return null;
        const first = runner.ungiven.items[0].step;
        var failure = try runner.fail(
            first,
            runner.written.steps[first].line,
            "it does not say what the worker was told: no `given` under it",
            .{},
        );
        failure.begun_here = true;
        failure.additions = runner.ungiven.items;
        const note = "a wrong amount told to a worker would pass here. Below is what it " ++
            "was told: if that is what your rule says, add the line, above the `->`";
        const unnamed = for (runner.ungiven.items) |*addition| {
            if (check_failure.id_unnamed(addition.text)) break true;
        } else false;
        if (!unnamed) return failure.noted(note);
        // The id is another as soon as the test or the code is.
        return failure.noted(note ++ ". An id in it that no `$name` stands for gets one first: " ++
            "`let key = SELECT ...`, then `\"$key\"`");
    }

    /// Whether the data the worker's CALL carried, `found`, is what the
    /// step says it was given.
    fn given_check(runner: *Runner, given: Word, found: []const u8, index: u32) !?Failure {
        const names_count = runner.values.names.count();
        const expected = try runner.values.data_filled(given.text);
        // Every one had a value: `check_before.zig`.
        assert(runner.values.names.count() == names_count);
        const difference = try check_steps.data_difference(runner.arena, expected, found) orelse
            return null;
        const names = try runner.names_at(index);
        const text = try check_failure.given_text(runner.arena, found, names);
        const failure = try runner.fail(index, given, "it was given {s}", .{text});
        // What it was given is no object, or holds half a character.
        if (difference.path.len == 0) return failure;
        return failure.noted(try std.fmt.allocPrint(runner.arena, "`{s}` {s}", .{
            difference.path,
            switch (difference.kind) {
                .value => "is another value",
                .missing => "is in the test, and was not given",
                .extra => "was given, and is not in the test",
            },
        }));
    }

    /// End the run as the step says, and let the server come to rest.
    fn worker_end_give(
        runner: *Runner,
        end: *const check_steps.WorkerEnd,
        id: u128,
        place: usize,
        dispatch: DispatchId,
    ) !void {
        const sim = runner.sim;
        const given: sim_project.RunEnd = switch (end.ending) {
            .named => |named| .{
                .result = .{
                    .named = .{
                        .operation = @intFromEnum(App.operation_from_name(named.action.text).?),
                        // The test says no other: the action's id is the run's.
                        .id = id,
                        .data = if (named.data) |data|
                            try runner.values.data_filled(data.text)
                        else
                            "{}",
                    },
                },
            },
            .threw => .{ .result = .{ .failed = .{
                .class = .threw,
                .text = "the test ended it so",
            } } },
            .no_answer => .{ .process_lost = .{ .now_us = sim.clock.now_us } },
            // The server ends it, when the time comes: what is due
            // before it runs first.
            .timed_out => return runner.time_pass(sim.worker_ticks_left(place).?),
        };
        sim.driver.ending = .{ .id = dispatch, .end = given };
        try sim.settle();
    }

    /// Where the run of this worker for this id is, or how many there
    /// are when not one.
    pub fn run_of(runner: *const Runner, worker: []const u8, id: u128) union(enum) {
        one: usize,
        /// Asked for, and not begun: no process is free, or the worker
        /// has to leave those that are (`Workers.run_has_room`).
        waits,
        none: u32,
        several: u32,
    } {
        const server = &runner.sim.server;
        var count: u32 = 0;
        var place: usize = 0;
        for (&server.worker_dispatch.entries, 0..) |*entry, index| {
            if (entry.state != .in_flight) continue;
            const dispatch = server.pending_index.find(entry.dispatch_id()).?;
            if (dispatch.entity_id() != id) continue;
            if (!std.mem.eql(u8, dispatch.name_slice(), worker)) continue;
            count += 1;
            place = index;
        }
        if (count == 0) {
            const pending = server.pending_index;
            for (pending.entries[0..pending.len]) |*dispatch| {
                if (dispatch.state != .pending) continue;
                if (dispatch.entity_id() != id) continue;
                if (std.mem.eql(u8, dispatch.name_slice(), worker)) return .waits;
            }
        }
        return switch (count) {
            0 => .{ .none = 0 },
            1 => .{ .one = place },
            else => .{ .several = count },
        };
    }

    /// The workers that run, each with its id.
    pub fn running_words(runner: *Runner) ![]const u8 {
        const index = runner.sim.server.pending_index;
        if (index.len == 0) return "no worker runs here: its action asks for one with " ++
            "`worker.<name>(id, data)`, and one that has ended does not end again";
        var text: std.ArrayListUnmanaged(u8) = .empty;
        const writer = text.writer(runner.arena);
        try writer.writeAll("running here: ");
        for (index.entries[0..index.len], 0..) |*dispatch, number| {
            if (number > 0) try writer.writeAll(", ");
            try writer.print("{s} {s}{s}", .{
                dispatch.name_slice(),
                try runner.id_words(dispatch.entity_id()),
                if (dispatch.state == .pending) " (waits)" else "",
            });
        }
        return text.items;
    }

    /// An id as the test writes it: its `$name`, or its digits.
    pub fn id_words(runner: *Runner, id: u128) ![]const u8 {
        const digits = try std.fmt.allocPrint(runner.arena, "{x:0>32}", .{id});
        const name = check_failure.name_of(runner.values.names.const_slice(), digits) orelse
            return digits;
        return std.fmt.allocPrint(runner.arena, "${s}", .{name});
    }

    /// A worker that has not ended by the end of the test, which a step of
    /// the test asked for: it is work the test's own request brought
    /// about, whose outcome the test must say. A request that asks for a
    /// worker it should not is found here, by every test that sends it.
    ///
    /// One the clock asked for fails nothing, and is kept for the list an
    /// auditor reads (`left`): a cron's mail is no part of the rule under
    /// test, and held to this, each test ended in a wait counted by hand to
    /// the second in which every worker had timed out and no cron had yet
    /// asked for the next. Such a wait ended the workers by their timeout,
    /// with nothing said of them: it tested no more than this does.
    ///
    /// The one place that decides which running worker fails a test: a
    /// test `check` made of a random run is played through `run` as well
    /// (`check_random.zig`, `held_write`), and told the same.
    fn workers_left(runner: *Runner, log_start: u64) !?Failure {
        const index = runner.sim.server.pending_index;
        if (index.len == 0) return null;
        const path = try runner.sim.path(".wal");
        const log = try std.fs.cwd().readFileAlloc(runner.arena, path, std.math.maxInt(usize));
        assert(log.len >= log_start);
        var first_found: ?*const PendingDispatch = null;
        var left: std.ArrayListUnmanaged([]const u8) = .empty;
        for (index.entries[0..index.len]) |*dispatch| {
            if (runner.asked_by_clock(log[log_start..], dispatch.id)) {
                const name = App.operation_name(@enumFromInt(dispatch.operation));
                const said = for (left.items) |other| {
                    if (other.ptr == name.ptr) break true;
                } else false;
                if (!said) try left.append(runner.arena, name);
                continue;
            }
            if (first_found) |first| {
                if (!dispatch.id.older(first.id)) continue;
            }
            first_found = dispatch;
        }
        runner.left = left.items;
        const first = first_found orelse return null;
        const step: u32 = for (runner.steps.items, 0..) |*done, number| {
            if (done.log_op_next > first.id.op) break @intCast(number);
        } else unreachable;
        const worker: App.Operation = @enumFromInt(first.operation);
        const failure_action = App.worker_failures()[first.operation].?;
        const id = try runner.id_words(first.entity_id());
        const line = runner.written.steps[step].line;
        // Every one that ended is recorded: an action it names that gave
        // no status fails its step. One that waits has no process yet:
        // those the clock asked for may hold them all.
        assert(first.state == .running or first.state == .pending);
        const words = "`{s} {s}` still {s} at the end of the test";
        var failure = try runner.fail(step, line, words, .{
            App.operation_name(worker),
            id,
            if (first.state == .running) "runs" else "waits to run",
        });
        var note: std.ArrayListUnmanaged(u8) = .empty;
        const writer = note.writer(runner.arena);
        // Not what it was given: written here as what is expected, it
        // would approve whatever the application passes now.
        try writer.writeAll("say how it ends, one of:\n");
        for (App.worker_operations()[first.operation]) |action| {
            try writer.print("{s} {s} ends {s} {{...}}\n", .{
                App.operation_name(worker), id, App.operation_name(action),
            });
        }
        try writer.print("{s} {s} ends threw   (or: timed out, no answer), which runs {s}", .{
            App.operation_name(worker), id, App.operation_name(failure_action),
        });
        try writer.writeAll("\nunder it, `given {...}`: what your rule says the worker was " ++
            "told; then its `->`");
        if (index.len > 1) try writer.print("\n{s}", .{try runner.running_words()});
        failure.begun_here = true;
        return failure.noted(note.items);
    }

    /// A file that ends the test wrong (`check_packs.zig`), said at the
    /// step that deleted it, or saved it.
    fn packs_left(runner: *Runner, db: [:0]const u8) !?Failure {
        const found = try check_packs.look(runner, db) orelse return null;
        assert(found.step < runner.steps.items.len);
        const at = step_at(&runner.written.steps[found.step]);
        const failure = try runner.fail(found.step, at, "{s}", .{found.label});
        return failure.noted(found.note);
    }

    /// Whether the clock asked for the worker of the dispatch `id`, and no
    /// step of the test: a cron's run did, or the action of a worker that
    /// timed out while time passed. A step asks for one by its request, or
    /// by the action that the end it gives a worker runs. `log` is the
    /// test's, from its first step: the entry that recorded the dispatch
    /// says whose commit it was.
    fn asked_by_clock(runner: *const Runner, log: []const u8, id: DispatchId) bool {
        var entries: sim_records.Entries = .{ .bytes = log };
        const header = while (entries.next()) |entry| {
            if (entry.header.op == id.op) break entry.header;
        } else unreachable; // Every dispatch of a test is in its log.
        assert(header.dispatch_count > id.index);
        // Read from disk, so the flag is compared as a number.
        const normal = @intFromEnum(wal_format.EntryFlags.normal);
        if (@intFromEnum(header.entry_flags) == normal) {
            // A commit that ends no worker is a cron's or a request's, and
            // only a step sends a request.
            return App.is_cron(App.operation_from_value(header.operation).?);
        }
        const ended = header.completes();
        for (runner.ended.items) |by_step| {
            if (by_step.eql(ended)) return false;
        }
        return true;
    }

    // --- The clock ---

    fn at_play(runner: *Runner, at: check_steps.At, index: u32) !?Failure {
        const now_us = runner.sim.clock.now_us;
        const at_us = @as(i64, at.minutes) * std.time.us_per_min;
        if (at_us < now_us) {
            try runner.step_done(null);
            const line = runner.written.steps[index].line;
            return try runner.fail(index, line, "before the time it is here: a worker timed " ++
                "out above", .{});
        }
        const tick_us = constants.tick_ms * std.time.us_per_ms;
        try runner.time_pass(@intCast(@divExact(at_us - now_us, tick_us)));
        try runner.step_done(null);
        return null;
    }

    fn after_play(runner: *Runner, after: check_steps.After, index: u32) !?Failure {
        assert(index < runner.written.steps.len);
        try runner.time_pass(@as(u64, after.seconds()) * std.time.ms_per_s / constants.tick_ms);
        try runner.step_done(null);
        return null;
    }

    /// The cron's next run comes so much after it is due: it is held back
    /// as it falls due (`crons_hold`). A second line for the same cron
    /// before that run says it anew.
    fn runs_late_play(runner: *Runner, late: *const check_steps.RunsLate, index: u32) !?Failure {
        assert(index < runner.written.steps.len);
        const place = for (App.crons(), 0..) |operation, place| {
            if (std.mem.eql(u8, App.operation_name(operation), late.cron.text)) break place;
        } else unreachable; // A cron of the project: `check_before.zig`.
        const ticks = late.late.seconds() * std.time.ms_per_s / constants.tick_ms;
        assert(ticks > 0);
        assert(ticks <= @max(App.cron_intervals_ticks()[place], constants.cron_backoff_max_ticks));
        runner.late_ticks[place] = ticks;
        try runner.step_done(null);
        return null;
    }

    /// Before `ticks` pass: a cron that falls due at their end, and that a
    /// step made late, waits that much longer, once. Its runs after that
    /// one count from its end, as the schedule counts every run, so it
    /// stays behind the others.
    ///
    /// What it waits when the ticks have passed is a wait the schedule has
    /// of its own (`cron.Schedule.invariants`): at most the cron's
    /// interval, or the wait after a run that failed. A step may say no
    /// more (`check_before.zig`, `late_range`). The schedule counts the
    /// ticks off in the server's next turn, before anything reads the wait.
    fn crons_hold(runner: *Runner, ticks: u32) void {
        assert(ticks > 0);
        const crons = runner.sim.crons();
        for (crons, runner.late_ticks[0..crons.len]) |*entry, *late| {
            // At rest: none is due, and none runs.
            assert(entry.state == .waiting);
            assert(entry.wait_ticks >= ticks);
            if (late.* == 0) continue;
            if (entry.wait_ticks > ticks) continue;
            assert(late.* <= @max(entry.interval_ticks, constants.cron_backoff_max_ticks));
            entry.wait_ticks += late.*;
            late.* = 0;
        }
    }

    /// Let time pass, and run what falls due in it, each at its time and
    /// before anything later: crons, and workers past their timeout. The
    /// server's own schedule says which.
    fn time_pass(runner: *Runner, ticks: u64) !void {
        const sim = runner.sim;
        var left = ticks;
        // Bounded: each turn passes at least a tick, and either a day or
        // to something due, of which a step has so many at most.
        while (left > 0) {
            const page_ticks = check_pages.timer_ticks(runner) orelse left;
            const passed: u32 = @intCast(@min(left, sim.ticks_until_due(), page_ticks));
            runner.crons_hold(passed);
            sim.time_pass(passed);
            left -= passed;
            try sim.settle();
            const kept_before = runner.operations.items.len;
            try runner.operations_take();
            runner.operations_fold(kept_before);
            try check_pages.time_told(runner);
            if (runner.ran > check_steps.step_operations_max) return error.StepTooLong;
        }
    }

    /// Of the operations taken since `kept_before`, which time's passing
    /// gave, keep those that say something. A cron that runs every ten
    /// seconds for a month is 259,200 runs, nearly all of which answered
    /// as the run before, and all that is read of those is how many there
    /// were and the last one's reference (`check_failure.again_write`):
    ///
    ///   - a run that answered as the one before it is counted with it;
    ///   - past `operations_kept_max`, as when three crons take turns, a
    ///     run whose like is kept already takes the place of the last
    ///     such run. A failure shows the first few and says how many more.
    ///     Only once those it shows are all there (`check_failure.ran_full`):
    ///     it tells as one what is kept apart, a run that deleted a file
    ///     and one that did not.
    ///
    /// An answer that was not given before in the step is always kept, and
    /// one that failed or deleted a file.
    fn operations_fold(runner: *Runner, kept_before: usize) void {
        const items = runner.operations.items;
        assert(kept_before <= items.len);
        var kept = kept_before;
        for (items[kept_before..]) |operation| {
            if (runner.foldable(&operation)) {
                const last = if (kept > 0) &items[kept - 1] else null;
                if (last != null and runner.foldable(last.?) and alike(last.?, &operation)) {
                    const times = last.?.times + 1;
                    last.?.* = operation;
                    last.?.times = times;
                    continue;
                }
                const full = kept >= operations_kept_max and
                    check_failure.ran_full(items[0..kept]);
                const known = full and for (items[0..kept]) |*other| {
                    if (alike(other, &operation)) break true;
                } else false;
                if (known) {
                    if (runner.clock_last != null and runner.clock_last.? + 1 == kept) {
                        last.?.* = operation;
                        continue;
                    }
                    runner.clock_last = kept;
                }
            }
            items[kept] = operation;
            kept += 1;
        }
        runner.operations.items.len = kept;
        assert(runner.ran >= kept);
    }

    /// Whether another run like it can stand for it. Not the action of
    /// the worker that the step itself ends (`timed out`): the step is
    /// held to it.
    fn foldable(runner: *const Runner, operation: *const Operation) bool {
        if (operation.answer != .status or operation.deletes.len > 0) return false;
        return switch (operation.kind) {
            .cron => true,
            .submitted => {
                const ended = runner.ended.getLastOrNull() orelse return true;
                return !ended.eql(operation.dispatch);
            },
            .request, .stream, .worker_run => false,
        };
    }

    /// The same action, with the same status.
    fn alike(a: *const Operation, b: *const Operation) bool {
        if (a.answer != .status or b.answer != .status) return false;
        if (a.kind != b.kind) return false;
        if (!std.mem.eql(u8, a.action, b.action)) return false;
        return std.mem.eql(u8, a.answer.status, b.answer.status);
    }

    // --- The database ---

    fn expect_play(runner: *Runner, expect: *const check_steps.Expect, index: u32) !?Failure {
        try runner.step_done(null);
        const rows = switch (try runner.select(expect.sql)) {
            .rows => |rows| rows,
            .refused => |failure| {
                var refused = failure;
                refused.step = index;
                return refused;
            },
        };
        // With no `->` (`repl`'s step) it expects no row and any: the
        // run prints those there are (`select`).
        if (runner.written.steps[index].answer == .unsaid) {
            assert(expect.rows.len == 0);
            return null;
        }
        const wrong: Word, const label: []const u8 = found: {
            for (expect.rows, 0..) |*row, number| {
                if (number == rows.total) break :found .{
                    row.source,
                    if (rows.total == 0)
                        "no row is found"
                    else
                        try std.fmt.allocPrint(runner.arena, "{d} {s} found, and no more", .{
                            rows.total,
                            if (rows.total == 1) "row is" else "rows are",
                        }),
                };
                const found = rows.kept[number];
                assert(found.len == row.values.len);
                const equal = for (found, row.values) |a, b| {
                    if (a != .value or !a.value.eql(b)) break false;
                } else true;
                if (!equal) break :found .{
                    row.source,
                    try std.fmt.allocPrint(runner.arena, "the row holds {s}", .{
                        try runner.row_text(found),
                    }),
                };
            }
            if (rows.total == expect.rows.len) return null;
            break :found .{ expect.sql, try std.fmt.allocPrint(
                runner.arena,
                "{s}{d} rows are found, {d} expected: the next holds {s}",
                .{
                    if (rows.total == rows_counted_max) "more than " else "",
                    rows.total,
                    expect.rows.len,
                    try runner.row_text(rows.kept[expect.rows.len]),
                },
            ) };
        };
        var failure = try runner.fail(index, wrong, "{s}", .{label});
        failure.wrote = runner.wrote_last(rows.tables);
        failure.wrote_sought = rows.tables != 0;
        // It read, and changed nothing.
        return failure.whole();
    }

    fn let_play(runner: *Runner, let: *const check_steps.Let, index: u32) !?Failure {
        try runner.step_done(null);
        const rows = switch (try runner.select(let.sql)) {
            .rows => |rows| rows,
            .refused => |failure| {
                var refused = failure;
                refused.step = index;
                return refused;
            },
        };
        const label: []const u8 = found: {
            if (rows.total == 0) break :found "no row is found: `let` takes the value of one";
            if (rows.total > 1) break :found "more than one row is found: `let` takes the value " ++
                "of one";
            const cell = rows.kept[0][0];
            if (cell == .blob) break :found "the value is a blob: take `hex(...)` of it";
            if (cell == .infinite) break :found "the value is an infinite number, which no " ++
                "value of a test is";
            if (cell.value == .null) break :found "the value is null, which is equal to nothing";
            runner.values.give(let.name.text, let.shown orelse let.name.text, cell.value);
            return null;
        };
        var failure = try runner.fail(index, let.sql, "{s}", .{label});
        failure.wrote = runner.wrote_last(rows.tables);
        failure.wrote_sought = rows.tables != 0;
        return failure;
    }

    /// A page's `pack` has ended: the file is there, and nothing has saved
    /// it. The server said its name then; here it is `$photo`.
    fn packs_play(runner: *Runner, packs: *const check_steps.Packs) !?Failure {
        // `check_before.zig` refuses it in a project that packs none.
        if (comptime !App.uses_pack) unreachable;
        comptime assert(sim_project.packs_max >= check_steps.names_max);
        _ = runner.person_of(packs.who.text);
        const buffer = try runner.arena.create([pack_name.name_size_max]u8);
        const name = runner.sim.pack_finish(buffer, packs.access, packs.size, packs.extension);
        const shown = packs.shown orelse packs.name.text;
        runner.values.give(packs.name.text, shown, .{ .text = name });
        try runner.step_done(null);
        return null;
    }

    /// A value of a row a SELECT gave. Two kinds are no value of the test
    /// language, and are said in words: a blob, and a number that is not
    /// finite, which SQLite gives of a sum or a product past what a real
    /// holds (`SELECT 1e308 * 10`).
    pub const Cell = union(enum) { value: Value, blob: []const u8, infinite: f64 };

    pub const Rows = struct {
        /// The first of them: one more than a step can expect.
        kept: []const []const Cell,
        /// How many there are, or `rows_counted_max` when more.
        total: u32,
        /// The tables the query read.
        tables: storage_tables.TableSet,
    };

    /// Run a step's SELECT on the server's own connection, which is at
    /// rest, by a handler's rules: no clock, nothing random.
    pub fn select(runner: *Runner, sql: Word) !union(enum) { rows: Rows, refused: Failure } {
        const storage = &runner.sim.storage;
        assert(!storage.in_transaction());
        var sets: storage_tables.TableSets = .{};
        var stmt: ?*c.sqlite3_stmt = null;
        // Prepared before the run on the same tables (`check_before.zig`).
        const code = storage.prepare_captured(
            sql.text.ptr,
            @intCast(sql.text.len),
            &stmt,
            null,
            &sets,
            .handler,
        );
        defer _ = c.sqlite3_finalize(stmt);

        if (code != c.SQLITE_OK) return .{ .refused = try runner.sql_fail(sql) };
        try runner.values_bind(stmt.?);

        authorizer.statement_begin(.handler);
        defer authorizer.statement_end();

        var turns: u32 = sql_instructions_max / sql_instructions_between;
        c.sqlite3_progress_handler(storage.db, sql_instructions_between, turn_count, &turns);
        defer c.sqlite3_progress_handler(storage.db, 0, null, null);

        var kept: std.ArrayListUnmanaged([]const Cell) = .empty;
        var total: u32 = 0;
        while (total < rows_counted_max) {
            switch (c.sqlite3_step(stmt)) {
                c.SQLITE_ROW => {},
                c.SQLITE_DONE => break,
                else => return .{ .refused = try runner.sql_fail(sql) },
            }
            total += 1;
            if (total <= check_steps.rows_max + 1) try kept.append(
                runner.arena,
                try runner.row_read(stmt.?),
            );
        }
        return .{ .rows = .{ .kept = kept.items, .total = total, .tables = sets.reads } };
    }

    /// Each time SQLite has run so many instructions: other than 0, it
    /// stops the statement.
    fn turn_count(context: ?*anyopaque) callconv(.c) c_int {
        const turns: *u32 = @ptrCast(@alignCast(context.?));
        if (turns.* == 0) return 1;
        turns.* -= 1;
        return 0;
    }

    fn sql_fail(runner: *Runner, sql: Word) !Failure {
        if (authorizer.refused()) |effect| {
            return runner.fail(0, sql, "{s}", .{effect.words()});
        }
        const db = runner.sim.storage.db;
        if (c.sqlite3_errcode(db) == c.SQLITE_INTERRUPT) {
            return runner.fail(0, sql, "stopped: it runs on and on", .{});
        }
        return runner.fail(0, sql, "{s}", .{sqlite.error_message(db)});
    }

    fn values_bind(runner: *Runner, stmt: *c.sqlite3_stmt) !void {
        const count: usize = @intCast(c.sqlite3_bind_parameter_count(stmt));
        for (1..count + 1) |number| {
            const parameter: c_int = @intCast(number);
            const name = std.mem.span(c.sqlite3_bind_parameter_name(stmt, parameter));
            assert(name[0] == '$');
            // Every one has a value: `check_before.zig`.
            const code = switch (runner.values.get(name[1..]).?) {
                // `let` refuses it, and nothing else gives it.
                .null => unreachable,
                .integer => |integer| c.sqlite3_bind_int64(stmt, parameter, integer),
                .real => |real| c.sqlite3_bind_double(stmt, parameter, real),
                // Until the statement is let go, which the text outlives.
                .text => |text| c.sqlite3_bind_text(
                    stmt,
                    parameter,
                    text.ptr,
                    @intCast(text.len),
                    null,
                ),
            };
            assert(code == c.SQLITE_OK);
        }
    }

    fn row_read(runner: *Runner, stmt: *c.sqlite3_stmt) ![]const Cell {
        const row = try runner.arena.alloc(Cell, @intCast(c.sqlite3_column_count(stmt)));
        for (row, 0..) |*cell, number| {
            const column: c_int = @intCast(number);
            const kind = c.sqlite3_column_type(stmt, column);
            cell.* = switch (kind) {
                c.SQLITE_NULL => .{ .value = .null },
                c.SQLITE_INTEGER => .{ .value = .{
                    .integer = c.sqlite3_column_int64(stmt, column),
                } },
                c.SQLITE_FLOAT => real: {
                    const real = c.sqlite3_column_double(stmt, column);
                    // SQLite gives null for what is no number at all.
                    assert(!std.math.isNan(real));
                    if (std.math.isInf(real)) break :real .{ .infinite = real };
                    break :real .{ .value = .{ .real = real } };
                },
                c.SQLITE_TEXT, c.SQLITE_BLOB => bytes: {
                    const pointer: ?[*]const u8 = @ptrCast(c.sqlite3_column_blob(stmt, column));
                    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, column));
                    const bytes = if (len == 0) "" else pointer.?[0..len];
                    const copy = try runner.arena.dupe(u8, bytes);
                    if (kind == c.SQLITE_BLOB) break :bytes .{ .blob = copy };
                    break :bytes .{ .value = .{ .text = copy } };
                },
                else => unreachable,
            };
        }
        return row;
    }

    pub fn infinite_words(real: f64) []const u8 {
        assert(std.math.isInf(real));
        return if (real > 0) "an infinite number" else "an infinite number below zero";
    }

    /// A row as a test writes one, a known id by its `$name`.
    pub fn row_text(runner: *Runner, row: []const Cell) ![]const u8 {
        var text: std.ArrayListUnmanaged(u8) = .empty;
        const writer = text.writer(runner.arena);
        for (row, 0..) |cell, index| {
            if (index > 0) try writer.writeAll(", ");
            switch (cell) {
                .value => |value| {
                    try check_steps.value_write(writer, value);
                    if (value != .text) continue;
                    const name = check_failure.name_of(
                        runner.values.names.const_slice(),
                        value.text,
                    ) orelse continue;
                    try writer.print(" (${s})", .{name});
                },
                .blob => |blob| try writer.print("a blob of {d} bytes, which a row cannot say: " ++
                    "select `hex(...)` of it", .{blob.len}),
                .infinite => |real| try writer.print("{s}, which a row cannot say", .{
                    infinite_words(real),
                }),
            }
        }
        return text.items;
    }

    /// The last step that wrote one of these tables; null when none did.
    fn wrote_last(runner: *const Runner, tables: storage_tables.TableSet) ?u32 {
        const written_at = &runner.sim.storage.commits.written_at;
        const steps = runner.steps.items;
        return check_failure.step_wrote_last(tables, written_at, runner.commits_start, steps);
    }
};

/// The longest path that is sent: half of what the server reads of a
/// request's headers (`http.max_header_size`, 8,192 bytes), so that the
/// cookie and the other headers fit beside it. The server refuses a
/// longer one itself, before any handler.
pub const http_path_max = 4_096;

/// What of the simulation's own errors is the project's doing, in a
/// developer's words; null for the others.
fn simulation_error(
    arena: std.mem.Allocator,
    err: anyerror,
    operation: ?App.Operation,
) !?struct { label: []const u8, note: []const u8 } {
    const ran = if (operation) |value|
        try std.fmt.allocPrint(arena, "`{s}` ran: ", .{
            App.operation_name(value),
        })
    else
        "";
    const printed = "what the handlers print is not shown here, and `kissly dev` shows it";
    return switch (err) {
        error.HandlersNeverAnswered => .{
            .label = "a handler gave no answer in 30 seconds",
            .note = try std.fmt.allocPrint(arena, "{s}most often this is a loop that does not " ++
                "end; {s}", .{ ran, printed }),
        },
        error.HandlersEnded, error.EndOfStream, error.BrokenPipe => .{
            .label = "a handler ended the process it runs in",
            .note = if (comptime @import("build_options").actions_program)
                try std.fmt.allocPrint(arena, "{s}its code panicked: an index past its end, an " ++
                    "`unreachable`, an `assert` that did not hold; the command under this says " ++
                    "which, and where", .{ran})
            else
                try std.fmt.allocPrint(arena, "{s}`process.exit`, or a callback of its " ++
                    "own that threw; {s}", .{ ran, printed }),
        },
        error.StepTooLong => .{
            .label = std.fmt.comptimePrint("more than {d} actions ran in this step", .{
                check_steps.step_operations_max,
            }),
            .note = "a cron runs at each of its times, so this is the time that passes and no " ++
                "fault of the crons: pass it in several steps, `after 240h` and `after 240h`, " ++
                "or begin the test later, with `at ...` as its first step",
        },
        else => null,
    };
}

/// The packed files a handle's answer, which was applied, deletes.
fn deletes_of(
    arena: std.mem.Allocator,
    scratch: std.mem.Allocator,
    record: *const sim_records.Record,
) ![]const []const u8 {
    const decoded = try failures_command.answer_decode(
        scratch,
        failures_command.call_function(record.call),
        record.answer,
        record.header.protocol_version,
    );
    var names: std.ArrayListUnmanaged([]const u8) = .empty;
    for (decoded.fields) |field| {
        // `delete 1`, and not the count, `deletes`.
        if (!std.mem.startsWith(u8, field.label, "delete ")) continue;
        try names.append(arena, try arena.dupe(u8, field.value));
    }
    return names.items;
}

/// The values of a test's `$names`.
pub const Values = struct {
    arena: std.mem.Allocator,
    names: stdx.BoundedArrayType(check_failure.Name, check_steps.names_max) = .{},

    pub fn get(values: *const Values, name: []const u8) ?Value {
        for (values.names.const_slice()) |*known| {
            if (std.mem.eql(u8, known.name, name)) return known.value;
        }
        return null;
    }

    /// `shown` is what a failure calls it.
    pub fn give(values: *Values, name: []const u8, shown: []const u8, value: Value) void {
        assert(values.get(name) == null);
        assert(shown.len > 0);
        values.names.push(.{ .name = name, .shown = shown, .value = value });
    }

    /// The value of a name in a request: a new id, the first time.
    fn get_or_new(values: *Values, name: []const u8) !Value {
        if (values.get(name)) |value| return value;
        const id: Value = .{ .text = try std.fmt.allocPrint(values.arena, "{x:0>32}", .{
            id_of(name),
        }) };
        values.give(name, name, id);
        return id;
    }

    /// An id made of the name alone: the same in every run, and in a
    /// test that has more steps or fewer.
    pub fn id_of(name: []const u8) u128 {
        assert(check_steps.name_valid(name));
        const id = checksum(name);
        assert(id != 0);
        return id;
    }

    /// A text with its values in the place of its names, as they are:
    /// the id of an element (`in #order-$order`).
    pub fn text_filled(values: *Values, text: []const u8) ![]const u8 {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        var pos: usize = 0;
        while (check_steps.name_next(text, pos)) |name| {
            try filled.appendSlice(values.arena, text[pos..name.start]);
            pos = name.end;
            try values.plain_write(&filled, text[name.start + 1 .. name.end]);
        }
        try filled.appendSlice(values.arena, text[pos..]);
        return filled.items;
    }

    /// What a step types: the value of a `$name` when the text is one,
    /// whole; else the text.
    pub fn typed(values: *Values, text: []const u8) ![]const u8 {
        const name = check_steps.PageStep.name_typed(text) orelse return text;
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        try values.plain_write(&filled, name);
        return filled.items;
    }

    fn plain_write(values: *Values, filled: *std.ArrayListUnmanaged(u8), name: []const u8) !void {
        switch (try values.get_or_new(name)) {
            .null => unreachable,
            .text => |text| try filled.appendSlice(values.arena, text),
            else => |number| try check_steps.value_write(filled.writer(values.arena), number),
        }
    }

    /// A path with its values in the place of its names, each written as
    /// a path holds any text.
    pub fn path_filled(values: *Values, path: []const u8) ![]const u8 {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        var pos: usize = 0;
        while (check_steps.name_next(path, pos)) |name| {
            try filled.appendSlice(values.arena, path[pos..name.start]);
            pos = name.end;
            const writer = filled.writer(values.arena);
            switch (try values.get_or_new(path[name.start + 1 .. name.end])) {
                .null => unreachable,
                .text => |text| for (text) |byte| switch (byte) {
                    'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~' => {
                        try filled.append(values.arena, byte);
                    },
                    else => try writer.print("%{X:0>2}", .{byte}),
                },
                else => |number| try check_steps.value_write(writer, number),
            }
        }
        try filled.appendSlice(values.arena, path[pos..]);
        return filled.items;
    }

    /// A JSON object with each text that is a `$name` made its value: a
    /// text, or a number as a number.
    pub fn data_filled(values: *Values, data: []const u8) ![]const u8 {
        var filled: std.ArrayListUnmanaged(u8) = .empty;
        var texts: check_steps.DataTexts = .{ .data = data };
        var pos: usize = 0;
        while (texts.next()) |found| {
            const name = found.name() orelse continue;
            try filled.appendSlice(values.arena, data[pos..found.start]);
            pos = found.end;
            const writer = filled.writer(values.arena);
            switch (try values.get_or_new(name)) {
                .null => unreachable,
                .text => |text| try std.json.stringify(text, .{}, writer),
                else => |number| try check_steps.value_write(writer, number),
            }
        }
        try filled.appendSlice(values.arena, data[pos..]);
        return filled.items;
    }
};

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "check run: what time's passing ran is folded, and a failure reads the same of it" {
    const PRNG = stdx.PRNG;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var prng = PRNG.from_seed_testing();
    const actions = [_][]const u8{ "tidy", "send", "charge" };
    const statuses = [_][]const u8{ "ok", "none", "late" };
    for (0..200) |_| {
        const crons = prng.range_inclusive(u32, 1, actions.len);
        const odd = PRNG.ratio(prng.int_inclusive(u32, 4), 100);
        const own: DispatchId = .{ .op = 7, .index = 0 };
        var runner: Runner = undefined;
        runner.operations = .empty;
        runner.ran = 0;
        runner.clock_last = null;
        runner.ended = .empty;
        try runner.ended.append(arena, own);
        var all: std.ArrayListUnmanaged(Operation) = .empty;
        var failed: u32 = 0;
        for (0..prng.range_inclusive(u32, 0, 2_000)) |turn| {
            const before = runner.operations.items.len;
            for (0..crons) |place| {
                var operation: Operation = .{
                    .kind = .cron,
                    .action = actions[place],
                    .reference = all.items.len,
                    .replayable = true,
                    .answer = .{ .status = "ok" },
                };
                if (prng.chance(odd)) switch (prng.int_inclusive(u8, 4)) {
                    0 => operation.answer = .{ .status = statuses[prng.index(&statuses)] },
                    1 => operation.answer = .{
                        .failed = .{ .cause = .sidecar_failed, .text = "" },
                    },
                    2 => operation.deletes = &.{"a file"},
                    3 => operation.kind = .submitted,
                    else => if (turn % 2 == 0) {
                        operation.kind = .submitted;
                        operation.dispatch = own;
                    },
                };
                failed += @intFromBool(operation.failed());
                try all.append(arena, operation);
                try runner.operations.append(arena, operation);
                runner.ran += 1;
            }
            runner.operations_fold(before);
        }
        const kept = runner.operations.items;
        const step: StepRun = .{
            .operations = kept,
            .ran = runner.ran,
            .log_end = 0,
            .log_op_next = 0,
            .commits_end = 0,
        };
        var step_all = step;
        step_all.operations = all.items;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        var text_all: std.ArrayListUnmanaged(u8) = .empty;
        try check_failure.ran_write(text.writer(arena), 1, &step);
        try check_failure.ran_write(text_all.writer(arena), 1, &step_all);
        try testing.expectEqualStrings(text_all.items, text.items);
        if (all.items.len == 0) continue;
        try testing.expectEqual(all.getLast().reference, kept[kept.len - 1].reference);

        // Each that is held to something is there, and each answer once.
        var own_kept: u32 = 0;
        var failed_kept: u32 = 0;
        var deletes_kept: u32 = 0;
        for (kept) |*operation| {
            own_kept += @intFromBool(operation.dispatch.eql(own));
            failed_kept += @intFromBool(operation.failed());
            deletes_kept += @intFromBool(operation.deletes.len > 0);
        }
        try testing.expectEqual(failed, failed_kept);
        var own_all: u32 = 0;
        var deletes_all: u32 = 0;
        var held: usize = 0;
        for (all.items) |*operation| {
            own_all += @intFromBool(operation.dispatch.eql(own));
            deletes_all += @intFromBool(operation.deletes.len > 0);
            const odd_one = operation.failed() or operation.deletes.len > 0 or
                operation.dispatch.eql(own);
            held += @intFromBool(odd_one);
            if (operation.failed()) continue;
            for (kept) |*other| {
                if (Runner.alike(operation, other)) break;
            } else return error.AnswerLost;
        }
        try testing.expectEqual(own_all, own_kept);
        try testing.expectEqual(deletes_all, deletes_kept);
        // One of the clock's last beside each that is held, and each answer.
        try testing.expect(kept.len <= operations_kept_max + 2 * held + 1 +
            2 * actions.len * statuses.len);
    }
}
