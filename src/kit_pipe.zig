//! The kit's questions over the pipe: an adapter's copy of the kit's app is
//! built, started as replay starts a project's handlers, and asked requests
//! the kit makes up by seed. The kit plays the server: it sends the two
//! CALLs of a request (`route_prefetch`, then `handle_render` with rows it
//! invents) and judges the answers' bytes. It opens no database, and it
//! knows no language (`docs/internal/sidecar-protocol.md`, "Replay's pipe").
//!
//! What is judged here:
//!
//!   same-answer   a request's answers are the same bytes whatever the
//!                 process answered before, and in a process that has
//!                 answered nothing
//!   no-leak       no answer holds a text that only another visitor's
//!                 earlier request held
//!   after-throw   a request asked after one that failed, in each phase, is
//!                 answered as it was before it
//!
//! The app's folder is copied first, and the commands run in the copy: so
//! nothing is written in the adapter's folder, and a planted fault (the
//! kit's own controls) is a change to the copy. A command reaches the
//! adapter by `KIT_ORIGIN`.
//!
//! The frames are written and read here from the protocol's page, a field at
//! a time, and not with the server's code: an adapter is held to the page.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const forms = @import("kit_forms.zig");
const serve = @import("kit_serve.zig");
const worker = @import("kit_worker.zig");

/// Time is counted in polls, each a short wait apart: no clock is read.
const polls_per_s = 200;
/// The app's build: a compiler's first run on a loaded machine.
const build_limit_s = 240;
/// A READY or an answer. A process starts in under a second and answers in
/// under a millisecond; this is for a machine that is busy with other work.
const answer_limit_s = 60;

/// The rule that an adapter with nothing to do sleeps. After its last
/// answer it is left alone `settle_ms`, in which it may still look for
/// work: how long it looks before it rests is its own matter. Then, over
/// `rest_ms`, the processor time its processes use is at most a fifth of
/// one processor. It is their own time, as the kernel counts it, so a
/// busy machine adds little to it.
///
/// The number, as processor time at rest on a desktop with other work
/// (2026-12-31), a lower bound for nobody's speed: a
/// loop that waits by looking used 3000 ms of the 3000, all of a
/// processor; TypeScript's, which looks once a millisecond while it has
/// nothing to do, used 60 to 120 ms in twelve runs, and 160 ms once with
/// a wrapper around its addon. A twentieth (150 ms) was the first bound
/// and is too near that: a fifth is five times what the one does and a
/// fifth of what the other does. What the rule holds is that the waiting
/// is not a loop of looks; what a millisecond's look costs is not judged.
const settle_ms = 1000;
const rest_ms = 3000;
const rest_processor_ms_max = rest_ms / 5;
/// The CALL after the rest: a process that sleeps wakes in milliseconds.
const wake_limit_ms = 10_000;

/// The rule `hand-off`: how many requests pass through the adapter's own
/// loop with a CALL out in every slot. Enough that each slot carries
/// hundreds, each action is asked beside each other one, and the largest
/// frames are among them; a language that answers one in a millisecond is
/// done in a few seconds.
const hand_off_requests = 2000;

/// The rule `memory`: a served process is given `memory_requests`, and its
/// own memory (`kit_serve.zig`, `memory`) is read after every
/// `memory_reading_every`. Nothing here is a time: a slow machine makes
/// the run longer and changes no number.
///
/// The first half is warm-up and is not judged: a runtime grows until its
/// caches and its compiler settle. Then the lowest reading of the first
/// sixth after it against the lowest of the last sixth. Lowest, because
/// the memory of a language that collects is a saw: its peaks depend on
/// when the collector ran, its floor does not.
///
/// The length is from TypeScript (two runs on a desktop, 2026-12-31). Its
/// own memory rose by about 145 bytes a request for its first 115,000 to
/// 150,000 requests, from 55 MiB to 76 and 82 MiB, and was flat from there
/// to 360,000 (within 0.6 MiB). A run of 60,000 with a third to warm up,
/// the first shape tried, read that rise as a leak in three runs of three.
/// So the run is 360,000 and the first half is not judged.
const memory_requests = 360_000;
const memory_reading_every = 6_000;
const memory_readings = memory_requests / memory_reading_every;
const memory_window = memory_readings / 6;
const memory_warm_up = memory_readings / 2;
/// The most the floor may grow between the two windows, which begin
/// `memory_judged_requests` apart: 64 bytes a request, 7,500 KiB. In the
/// run whose readings were kept TypeScript's floor grew by 32 KiB. The
/// kit's two controls keep 8 KiB and 2 KiB for every request of one action
/// in about eight: their floors grew by about 310,000 and 88,000 KiB, the
/// smaller eleven times the bound.
const memory_judged_requests = (memory_readings - memory_warm_up - memory_window) *
    memory_reading_every;
const memory_growth_kib_max = memory_judged_requests * 64 / 1024;

comptime {
    assert(memory_requests % memory_reading_every == 0);
    assert(memory_readings % 6 == 0);
    assert(memory_warm_up + 2 * memory_window <= memory_readings);
}

/// The rule `after-bug`. How long the process has to be gone once its
/// handle with the bug was given its CALL: a process that ends does so at
/// once, and one that is still there after this is taken as staying.
const bug_limit_ms = 10_000;
/// How many requests the process started after it is asked: enough that
/// every action of the app is among them, whatever the seed.
const bug_after_requests = 120;

const tag_call = 0x10;
const tag_result = 0x11;
const tag_ready = 0x20;
const flag_success = 0;
const flag_failure = 1;
const request_id = 0x1122334455667788;
const context_size = 92;

/// The phases of a request, as the action that throws is told one.
const phases = [_][]const u8{ "route", "prefetch", "handle", "render" };
/// What the action that leaves a text behind is told to leave it on: the
/// context of its handle, the context of its render, `random`. Not `db`
/// or `page`: one is made for each request, and the build has the other
/// used for nothing but its calls.
const places = [_][]const u8{ "handle", "render", "random" };

/// The folder a project's actions are in, in every language.
const actions_folder = "src";
/// Where the build's files go, beside the copy's `src/`: the name the
/// commands are given as `KIT_BUILD`.
const build_folder = "kit_build";

/// Which of the two apps in the adapter's folder a copy is of: the one
/// whose actions are requests, or the one with the worker, in its folder
/// `worker`.
const CopyOf = enum { requests, worker };

pub const Rule = enum {
    same_answer,
    no_leak,
    after_throw,
    nothing_left,
    limits,
    malformed,
    route_id,
    says_route,
    says_handle,
    says_status,
    says_render,
    says_error,
    says_worker,
    served,
    sleeps,
    wakes,
    hand_off,
    after_bug,
    failure,
    memory,
    behaviour,
    tree,
};

pub const rule_ids = std.EnumArray(Rule, []const u8).init(.{
    .same_answer = "same-answer",
    .no_leak = "no-leak",
    .after_throw = "after-throw",
    .nothing_left = "nothing-left",
    .limits = "limits",
    .malformed = "malformed",
    .route_id = "route-id",
    .says_route = "says-route",
    .says_handle = "says-handle",
    .says_status = "says-status",
    .says_render = "says-render",
    .says_error = "says-error",
    .says_worker = "says-worker",
    .served = "served",
    .sleeps = "sleeps",
    .wakes = "wakes",
    .hand_off = "hand-off",
    .after_bug = "after-bug",
    .failure = "failure",
    .memory = "memory",
    .behaviour = "behaviour",
    .tree = "tree",
});

pub const Options = struct {
    arena: std.mem.Allocator,
    /// The kit's folder: its `app/` holds what every language's copy shares.
    kit: []const u8,
    adapter: *const forms.Adapter,
    /// The adapter's folder.
    folder: []const u8,
    /// An empty folder of this run's.
    tmp: []const u8,
    /// Where all that a failed command wrote is kept, past this run.
    kept: []const u8,
    /// The build's scanner, the program.
    scanner: []const u8,
    seed: u64,
    protocol: u32,
    frame_max: u32,
    limits: Limits,
    /// Whether the app is served over shared memory too: one of the rules
    /// asked that way is in this run. It takes some seconds of waiting.
    serve: bool,
    /// Whether the app's worker is built and run: the rule is in this run.
    /// It is a build of its own.
    worker: bool,
    /// Whether the long run that reads the served app's memory is made:
    /// the rule is in this run, and the run is a long one.
    memory: bool,
    /// Whether what the kit keeps of its app (`kept_answers`, `kept_project`)
    /// is written from this run, in place of compared with it.
    keep_write: bool = false,
    /// A control's planted fault: changes to the copy of the app.
    fault: []const forms.Replace = &.{},
    /// How many requests the long-lived process is asked.
    requests: u32 = 240,
    /// How many of them are asked again, of that process and of ones that
    /// have answered nothing. Enough that a fault which shows in one answer
    /// in ten is met in every run: the kit's controls are such faults.
    probes: u32 = 60,
};

pub const Findings = std.EnumArray(Rule, forms.Finding);

/// The three rules of one adapter. Whatever stops the questions being asked
/// (no app, a build that fails, a READY that is not the build's) is each
/// rule NOT MET, in those words: a rule is met only by answers.
pub fn run(options: *const Options) !Findings {
    // A process that ended is found by the write that fails, not by a signal.
    std.posix.sigaction(std.posix.SIG.PIPE, &.{
        .handler = .{ .handler = std.posix.SIG.IGN },
        .mask = std.posix.empty_sigset,
        .flags = 0,
    }, null);
    var pipe: Pipe = .{ .options = options, .arena = options.arena };
    const stopped = try pipe.questions_ask();
    if (stopped) |words| {
        return Findings.initFill(.{ .verdict = .not_met, .words = words });
    }
    return pipe.findings;
}

/// An action of the kit's app, as `packages/kit/app/app.json` says it: what
/// the kit sends it and the rows it gives its prefetch.
const Action = struct {
    name: []const u8,
    method: enum { get, put, post, delete },
    path: []const u8,
    query: []const []const u8,
    body: std.json.ArrayHashMap(BodyKind),
    rows: []const RowSet,

    /// Every one is sent as a JSON string, a count too: a typed language
    /// that reads a number there turns the request away.
    const BodyKind = enum { text, code, phase, place, limit, count_text, id, silence };
    const CellKind = enum { text, integer, float_or_null, boolean, id };
    const RowSet = struct {
        key: []const u8,
        /// 0: at most one row (`query`). Otherwise the most rows of a list.
        all: u32,
        columns: []const struct { name: []const u8, kind: CellKind },
    };
};

const App = struct {
    /// For its reader, the author of an adapter: the kit does nothing with it.
    about: []const u8,
    throws: []const u8,
    leaves: []const u8,
    limits: []const u8,
    ids: []const u8,
    silent: []const u8,
    /// The action whose handle has a bug that ends the process.
    ends: []const u8,
    actions: []const Action,
};

/// Which request `question_make` makes: of any action asked of every
/// process, of the one that throws (in that phase), of the one that leaves
/// its text behind.
const Ask = union(enum) {
    any,
    throws: usize,
    leaves,
    limit: struct { what: usize, n: u32 },
    /// The text the route returns as its id.
    id: []const u8,
    /// Of the action that says nothing: where, an index of `silences`.
    silent: usize,
    ends,
};
const flag_route_declined = 2;
const decline_returned_nothing = 2;
const failure_class_threw = 1;

/// Where the action that says nothing is asked to say nothing, as its
/// request names it: a route with no return, a handle with no return, a
/// handle that returns a status of no characters, a render that writes
/// nothing on its page. The last is none of them: it says everything, and
/// is the good request beside the four.
const silences = [_][]const u8{ "route", "handle", "status", "render", "none" };
const silence_none = silences.len - 1;
const silence_rules = [silence_none]Rule{ .says_route, .says_handle, .says_status, .says_render };
const silence_words = [silence_none][]const u8{
    "a route that gives back nothing",
    "a handle that gives back nothing",
    "a handle that gives back a status of no characters",
    "a render that writes nothing",
};
const decline_id_malformed = 3;
const declined_id_max = 64;

/// Texts a route may return as its id that are not one, each with what is
/// wrong with it. An id is 32 lowercase hex digits once its dashes are
/// removed, and not all zeros (docs/internal/sidecar-protocol.md). A text
/// of no characters is not among them: an id written with a value that is
/// nothing fails the CALL (the same page), and is asked apart.
const ids_bad = [_]struct { what: []const u8, text: []const u8 }{
    .{ .what = "31 digits", .text = "0123456789abcdef0123456789abcde" },
    .{ .what = "33 digits", .text = "0123456789abcdef0123456789abcdef0" },
    .{ .what = "upper case", .text = "0123456789ABCDEF0123456789ABCDEF" },
    .{ .what = "a letter that is no hex digit", .text = "0123456789abcdeg0123456789abcdef" },
    .{ .what = "an underscore", .text = "0123456789abcde_0123456789abcdef" },
    .{ .what = "a sign", .text = "+123456789abcdef0123456789abcdef" },
    .{ .what = "32 zeros", .text = "00000000000000000000000000000000" },
    .{ .what = "100 digits", .text = "0123456789abcdef" ** 6 ++ "0123" },
};
/// One that is, and the same with a UUID's dashes.
const ids_good = [_][]const u8{
    "0123456789abcdef0123456789abcdef",
    "01234567-89ab-cdef-0123-456789abcdef",
};

/// What the action at the limits makes, as its request names it, and how
/// the kit finds it in the answer: the request's text once for each, or
/// one run of one letter.
const limit_whats = [_][]const u8{ "writes", "value", "page", "items" };
const LimitFound = union(enum) { texts, run: u8 };
const limit_found = [limit_whats.len]LimitFound{ .texts, .{ .run = 'v' }, .{ .run = 'p' }, .texts };

/// The limits an action can meet at a call, from the vectors' constants
/// (`primitives.json`), in the order of `limit_whats`.
pub const Limits = struct {
    writes_max: u32,
    cell_value_max: u32,
    page_max: u32,
    items_max: u32,

    fn of(limits: *const Limits, what: usize) u32 {
        return switch (what) {
            0 => limits.writes_max,
            1 => limits.cell_value_max,
            2 => limits.page_max,
            3 => limits.items_max,
            else => unreachable,
        };
    }
};
const failure_class_limit = 3;
const failure_class_unreadable = 4;

/// A CALL made unreadable, in a way the protocol's page says it is: bytes
/// missing from the first CALL or from the second, bytes left over after
/// either, or a value of the rows whose type tag is none of the five.
const Damage = enum { first_cut, second_cut, first_more, second_more, tag };

/// One request the kit asks: its first CALL, and what its second is made
/// of once the first is answered.
const Question = struct {
    action: u32,
    visitor: u32,
    context: [context_size]u8,
    first: []const u8,
    /// `[row_set_count][row sets]`, the end of the second CALL's args.
    rows: []const u8,
    /// The texts only this request holds: the visitor's own are in
    /// `Pipe.visitors`.
    marks: []const []const u8,
    /// Where in `rows` the first value's type tag is, when there is a value.
    tag_offset: ?usize = null,
};

const Visitor = struct {
    id: u128,
    /// The id as a CALL carries it and as an action is given it.
    id_bytes: [16]u8,
    id_text: [32]u8,
};

/// A request's answers: the first trip's, and the second's when the first
/// went on to one.
const Answered = struct {
    first: []const u8,
    second: ?[]const u8,

    fn same(a: *const Answered, b: *const Answered) bool {
        if (!std.mem.eql(u8, a.first, b.first)) return false;
        if ((a.second == null) != (b.second == null)) return false;
        if (a.second == null) return true;
        return std.mem.eql(u8, a.second.?, b.second.?);
    }

    fn holds(answered: *const Answered, text: []const u8) bool {
        if (std.mem.indexOf(u8, answered.first, text) != null) return true;
        const second = answered.second orelse return false;
        return std.mem.indexOf(u8, second, text) != null;
    }

    /// The failure a request ended in, when it did: its class.
    fn failure_class(answered: *const Answered) ?u8 {
        const last = answered.second orelse answered.first;
        if (last.len < 2 or last[0] != flag_failure) return null;
        return last[1];
    }
};

const Pipe = struct {
    options: *const Options,
    arena: std.mem.Allocator,
    app: App = undefined,
    numbers: []u16 = &.{},
    copy: []const u8 = "",
    build_digest: [16]u8 = @splat(0),
    registry_checksum: u32 = 0,
    visitors: []Visitor = &.{},
    processes: u32 = 0,
    findings: Findings = Findings.initUndefined(),
    /// Why the last build of a copy failed (`copy_build`).
    build_words: []const u8 = "",

    /// Null when every rule has its finding; else why no question was asked.
    fn questions_ask(pipe: *Pipe) !?[]const u8 {
        const options = pipe.options;
        const adapter = options.adapter;
        if (adapter.app.replay.len == 0) {
            return print(pipe.arena, "the adapter has no copy of the kit's app: {s}", .{
                adapter.absent.map.get("app").?,
            });
        }
        if (try pipe.app_build()) |words| return words;

        var prng = stdx.PRNG.from_seed(options.seed);
        try pipe.visitors_make(&prng);
        const questions = try pipe.arena.alloc(Question, options.requests);
        for (questions) |*question| question.* = try pipe.question_make(&prng, .any);
        assert(pipe.action_throws() < pipe.app.actions.len);

        // The long-lived process: every question, in order.
        var long = Process.start(pipe) catch |err| return pipe.start_words(err);
        if (try long.ready_refusal()) |words| return pipe.stopped(&long, words);
        const answers = try pipe.arena.alloc(Answered, questions.len);
        for (questions, answers, 0..) |*question, *answer, index| {
            answer.* = long.ask(question) catch |err| {
                return pipe.stopped(&long, print(
                    pipe.arena,
                    "request {d} of {d} (.{s}) had no answer: {s}",
                    .{
                        index + 1,
                        questions.len,
                        pipe.app.actions[question.action].name,
                        long.why(err),
                    },
                ));
            };
        }

        try pipe.same_answer(&prng, &long, questions, answers);
        pipe.no_leak(questions, answers);
        try pipe.after_throw(&prng, questions);
        try pipe.nothing_left(&prng);
        try pipe.limits(&prng);
        try pipe.malformed(&prng, questions, answers);
        try pipe.route_id(&prng);
        try pipe.says(&prng);
        if (options.worker) pipe.findings.set(.says_worker, try pipe.says_worker());
        pipe.findings.set(.behaviour, try pipe.behaviour());
        if (options.serve) try pipe.served(&prng, &long, questions, answers);
        if (options.memory) pipe.findings.set(.memory, try pipe.memory(questions));
        if (try long.end()) |words| return words;
        return null;
    }

    /// The rule `tree`: what the build reads out of the adapter's copy of
    /// the app is what it reads out of every other language's. The build's
    /// scanner writes `project.generated.zig` for any language: the
    /// operations, their statuses and routes, the queries the server runs
    /// itself. It names no file and no language, so two copies that are
    /// the same app give the same bytes, but for the last line
    /// (`tree_text`); the kit keeps them once (`kept_project`) and every
    /// adapter is held to them.
    ///
    /// An adapter whose language cannot write the action that leaves a text
    /// behind is held to what the build reads of the same app without it
    /// (`kept_project_without`), byte for byte too. That file is made from a
    /// copy that has the action, by taking its file away, and never from one
    /// that lacks it: so it is another language's word, not its own.
    fn tree(pipe: *Pipe) !forms.Finding {
        if (pipe.leaves_absent() != null) {
            return pipe.tree_compare(kept_project_without, .compare);
        }
        const whole = try pipe.tree_compare(kept_project, .keep);
        if (whole.verdict != .met) return whole;
        const less = try pipe.tree_without_leaves();
        return if (less.verdict == .met) whole else less;
    }

    /// The copy once more, with no file of the action that leaves a text
    /// behind, and read by the build's scanner; nothing of it is built.
    fn tree_without_leaves(pipe: *Pipe) !forms.Finding {
        const arena = pipe.arena;
        const Manifest = struct {
            annotations: []const struct { operation: []const u8, file: []const u8 },
        };
        const manifest = try json_file(Manifest, arena, try std.fs.path.join(arena, &.{
            pipe.copy, build_folder, "manifest.json",
        }));
        const whole_copy = pipe.copy;
        defer pipe.copy = whole_copy;

        pipe.copy = try std.fs.path.join(arena, &.{ pipe.options.tmp, "app-without-leaves" });
        try tree_copy(
            arena,
            try std.fs.path.join(arena, &.{ whole_copy, actions_folder }),
            try std.fs.path.join(arena, &.{ pipe.copy, actions_folder }),
        );
        var taken: u32 = 0;
        for (manifest.annotations) |annotation| {
            if (!std.mem.eql(u8, annotation.operation, pipe.app.leaves)) continue;
            // Once for each of its lifecycles, and the file goes once.
            const path = try std.fs.path.join(arena, &.{ pipe.copy, annotation.file });
            std.fs.cwd().deleteFile(path) catch |err| switch (err) {
                error.FileNotFound => if (taken == 0) return err,
                else => return err,
            };
            taken += 1;
        }
        // `manifest_refusal` had the action in the copy.
        assert(taken > 0);
        if (try pipe.copy_scan(.requests, "without-leaves-") != null) {
            return .{ .verdict = .not_met, .words = pipe.build_words };
        }
        return pipe.tree_compare(kept_project_without, .keep);
    }

    /// What the scanner wrote of `pipe.copy`, held to a file the kit keeps.
    fn tree_compare(
        pipe: *Pipe,
        comptime kept_name: []const u8,
        write: KeptWrite,
    ) !forms.Finding {
        const arena = pipe.arena;
        const made = try std.fs.cwd().readFileAlloc(arena, try std.fs.path.join(arena, &.{
            pipe.copy, build_folder, "project.generated.zig",
        }), forms.file_size_max);
        // A build that wrote nothing would equal nothing.
        assert(made.len > 0);
        const kept = try pipe.kept_read(kept_name, made, write);
        const line = line_differs(tree_text(made), tree_text(kept)) orelse return .{
            .verdict = .met,
            .words = "what the build reads out of its copy of the app (operations, statuses, " ++
                "routes, the server's queries) is what the kit keeps, app/" ++ kept_name,
        };
        return .{ .verdict = .not_met, .words = print(
            arena,
            "what the build reads out of its copy of the app is not what the kit keeps: line " ++
                "{d} of app/{s} is `{s}`, and its own `{s}`",
            .{ line.number, kept_name, line.b, line.a },
        ) };
    }

    /// The rule `behaviour`: the shared tests of the kit's app. Requests of
    /// a seed of the kit's own, the same in every run, are asked of a fresh
    /// process, and each answer is the one the kit keeps (`kept_answers`),
    /// byte for byte: the status, what is saved and the page. The kept
    /// answers are text a person reads, and are the same for every
    /// language. Of a request that failed only its class is kept: the rest
    /// is the language's own words. Of the action that throws not even that:
    /// what a lifecycle that fails is differs by language (one that returns
    /// no error fails by a call that is refused), and `says_error` alone
    /// judges the class of an error that escapes.
    fn behaviour(pipe: *Pipe) !forms.Finding {
        const arena = pipe.arena;
        var prng = stdx.PRNG.from_seed(behaviour_seed);
        const visitors = pipe.visitors;
        defer pipe.visitors = visitors;

        try pipe.visitors_make(&prng);
        var process = Process.start(pipe) catch |err| {
            return .{ .verdict = .not_met, .words = pipe.start_words(err) };
        };
        if (try process.ready_refusal()) |words| {
            return .{ .verdict = .not_met, .words = pipe.stopped(&process, words) };
        }
        var text = std.ArrayList(u8).init(arena);
        const asked = try arena.alloc(bool, pipe.app.actions.len);
        @memset(asked, false);
        for (0..behaviour_requests) |index| {
            const question = try pipe.question_make(&prng, .any);
            const name = pipe.app.actions[question.action].name;
            asked[question.action] = true;
            const answered = process.ask(&question) catch |err| {
                return .{ .verdict = .not_met, .words = pipe.stopped(&process, print(
                    arena,
                    "request {d} of the shared tests (.{s}) had no answer: {s}",
                    .{ index + 1, name, process.why(err) },
                )) };
            };
            try text.writer().print("request {d} .{s}\n", .{ index + 1, name });
            const class: FailureKept =
                if (std.mem.eql(u8, name, pipe.app.throws)) .unsaid else .said;
            try answer_text(&text, "first", answered.first, class);
            if (answered.second) |second| try answer_text(&text, "second", second, class);
        }
        if (try process.end()) |words| return .{ .verdict = .not_met, .words = words };
        // Tests that left an action out would pass whatever it did.
        for (asked, 0..) |was, index| assert(was == pipe.action_drawn(index));

        const kept = try pipe.kept_read(kept_answers, text.items, .keep);
        const line = line_differs(text.items, kept) orelse return .{
            .verdict = .met,
            .words = print(arena, "{d} requests of the kit's own seed get the answers the kit " ++
                "keeps, app/{s}, byte for byte", .{ behaviour_requests, kept_answers }),
        };
        var request: []const u8 = "";
        var lines = std.mem.splitScalar(u8, text.items, '\n');
        var number: u32 = 0;
        while (lines.next()) |one| {
            number += 1;
            if (std.mem.startsWith(u8, one, "request ")) request = one;
            if (number == line.number) break;
        }
        return .{ .verdict = .not_met, .words = print(
            arena,
            "{s}: its answer is not the one the kit keeps (app/{s}, line {d}): from byte {d} " ++
                "it says `{s}`, and the kept one `{s}`",
            .{ request, kept_answers, line.number, line.at, line.a, line.b },
        ) };
    }

    /// A file the kit keeps of its app, in `app/`: written from this run
    /// when the run is one that keeps (`keep_write`), then read. A kit that
    /// keeps none has nothing to hold an adapter to, and is the kit's fault.
    fn kept_read(
        pipe: *Pipe,
        name: []const u8,
        made: []const u8,
        write: KeptWrite,
    ) ![]const u8 {
        const path = try std.fs.path.join(pipe.arena, &.{ pipe.options.kit, "app", name });
        if (pipe.options.keep_write and write == .keep) {
            try std.fs.cwd().writeFile(.{ .sub_path = path, .data = made });
        }
        const kept = std.fs.cwd().readFileAlloc(pipe.arena, path, forms.file_size_max) catch |err| {
            std.debug.panic("kit: {s}: {s}; it is written by -Dkit-report=write", .{
                path, @errorName(err),
            });
        };
        assert(kept.len > 0);
        return kept;
    }

    /// The rules asked of the adapter's own loop: the app started by its
    /// serve command, the kit its server over shared memory. A share of
    /// the requests the pipe answered get the same bytes; left alone, its
    /// processes use next to no processor; the request after that rest is
    /// answered as before; and it ends when its socket closes.
    fn served(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        long: *Process,
        questions: []const Question,
        answers: []const Answered,
    ) !void {
        const arena = pipe.arena;
        const rules = [_]Rule{ .served, .sleeps, .wakes, .hand_off, .after_bug, .failure };
        if (pipe.options.adapter.app.serve.len == 0) {
            for (rules) |rule| pipe.findings.set(rule, .{
                .verdict = .not_met,
                .words = "the adapter has no serve command for the kit's app",
            });
            return;
        }
        var process = Process.start_served(pipe) catch |err| {
            for (rules) |rule| pipe.findings.set(rule, .{
                .verdict = .not_met,
                .words = print(arena, "the app's serve command could not be started: {s}", .{
                    @errorName(err),
                }),
            });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            for (rules) |rule| pipe.findings.set(rule, .{
                .verdict = .not_met,
                .words = print(arena, "served over shared memory: {s}", .{words}),
            });
            return;
        }

        const probes = @min(pipe.options.probes, questions.len);
        assert(probes > 0);
        var differing: u32 = 0;
        var first_words: []const u8 = "";
        for (0..probes) |_| {
            const index = prng.index(questions);
            const what: ?[]const u8 = if (process.ask(&questions[index])) |answered|
                (if (answered.same(&answers[index])) null else "had another answer")
            else |err|
                print(arena, "had no answer: {s}", .{process.why(err)});
            if (what) |words| {
                if (differing == 0) first_words = print(arena, "request {d} (.{s}) {s}", .{
                    index + 1, pipe.app.actions[questions[index].action].name, words,
                });
                differing += 1;
            }
            if (process.ended) break;
        }
        const rested = !process.ended;
        if (rested) try pipe.rests(prng, &process, questions, answers);
        if (process.ended) {
            pipe.findings.set(.hand_off, .{
                .verdict = .not_met,
                .words = "the served process stopped answering before the hand-off was asked",
            });
        } else {
            try pipe.hand_off(prng, long, &process, questions, answers);
        }
        if (try process.end()) |words| {
            if (differing == 0) first_words = words;
            differing += 1;
        }
        pipe.findings.set(.after_bug, try pipe.after_bug(prng, questions, answers));
        pipe.findings.set(.failure, try pipe.failure_kinds(prng, questions, answers));
        pipe.findings.set(.served, if (differing > 0) .{
            .verdict = .not_met,
            .words = print(arena, "served over shared memory: {s} ({d} of {d}; seed {d})", .{
                first_words, differing, probes, pipe.options.seed,
            }),
        } else .{
            .verdict = .met,
            .words = print(arena, "{d} of the requests, asked over shared memory of the app " ++
                "as its serve command starts it: the same bytes as over the pipe, and it " ++
                "ended when its socket closed", .{probes}),
        });
        if (!rested) {
            for ([_]Rule{ .sleeps, .wakes }) |rule| pipe.findings.set(rule, .{
                .verdict = .not_met,
                .words = "the served process stopped answering before it could be left alone",
            });
        }
    }

    /// The served app's own memory over a long run of requests: flat, once
    /// it has warmed up (`memory_requests`, above).
    fn memory(pipe: *Pipe, questions: []const Question) !forms.Finding {
        const arena = pipe.arena;
        var process = Process.start_served(pipe) catch |err| return .{
            .verdict = .not_met,
            .words = print(arena, "the app's serve command could not be started: {s}", .{
                @errorName(err),
            }),
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            return .{ .verdict = .not_met, .words = words };
        }
        const served_process = process.served.?;
        var readings: [memory_readings]u64 = undefined;
        var first: ?serve.Served.Memory = null;
        for (0..memory_requests) |request| {
            const question = &questions[request % questions.len];
            _ = process.ask(question) catch |err| {
                const why = process.why(err);
                process.kill();
                return .{ .verdict = .not_met, .words = print(arena, "request {d} of the " ++
                    "long run (.{s}) had no answer: {s}", .{
                    request + 1, pipe.app.actions[question.action].name, why,
                }) };
            };
            if ((request + 1) % memory_reading_every != 0) continue;
            const reading = served_process.memory();
            if (first == null) first = reading;
            const same = reading != null and first != null and
                reading.?.processes == first.?.processes and reading.?.pids == first.?.pids;
            if (!same) {
                process.kill();
                return .{ .verdict = .not_met, .words = print(arena, "after {d} requests " ++
                    "the processes of its group were not the ones it began with: one ended " ++
                    "or was replaced during the run", .{request + 1}) };
            }
            readings[request / memory_reading_every] = reading.?.kib;
        }
        const ended = try process.end();
        if (ended) |words| return .{ .verdict = .not_met, .words = words };

        const early = std.mem.min(u64, readings[memory_warm_up..][0..memory_window]);
        const late = std.mem.min(u64, readings[memory_readings - memory_window ..]);
        const grown_kib = late -| early;
        if (grown_kib > memory_growth_kib_max) return .{
            .verdict = .not_met,
            .words = print(arena, "over {d} requests, after {d} to warm up, the floor of its " ++
                "own memory grew by {d} KiB, {d} bytes a request: the most is {d} KiB", .{
                memory_judged_requests,
                memory_warm_up * memory_reading_every,
                grown_kib,
                grown_kib * 1024 / memory_judged_requests,
                memory_growth_kib_max,
            }),
        };
        return .{
            .verdict = .met,
            .words = print(arena, "{d} requests over shared memory: after {d} to warm up, " ++
                "the floor of its processes' own memory grew by under {d} KiB", .{
                memory_requests, memory_warm_up * memory_reading_every, memory_growth_kib_max,
            }),
        };
    }

    /// A CALL in every slot, given at once, and each answered with the
    /// first answer the pipe gave. Null, or what happened instead.
    fn burst(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        process: *Process,
        questions: []const Question,
        answers: []const Answered,
    ) !?[]const u8 {
        const arena = pipe.arena;
        const served_process = process.served.?;
        var given: [serve.bus_slots]usize = undefined;
        for (&given, 0..) |*index, slot| {
            index.* = prng.index(questions);
            process.numbered_publish(@intCast(slot), questions[index.*].first) catch |err| {
                return process.why(err);
            };
        }
        for (0..serve.bus_slots) |_| {
            const finished = served_process.event(wake_limit_ms) catch |err| {
                const why = process.why(err);
                process.kill();
                return switch (err) {
                    error.Late => print(arena, "had no answer in {d} s", .{
                        wake_limit_ms / std.time.ms_per_s,
                    }),
                    else => print(arena, "had no answer: {s}", .{why}),
                };
            };
            const frame = finished.answer orelse return print(
                arena,
                "was finished with what is not an answer: {s}",
                .{served_process.broken[finished.slot].?},
            );
            const expected = answers[given[finished.slot]].first;
            if (frame.len < 10 or !std.mem.eql(u8, frame[9..], expected)) {
                return "had another answer than over the pipe";
            }
        }
        return null;
    }

    /// How a process fails and is replaced. The CALLs a server gives it
    /// the moment it says READY are answered: it is ready when it says
    /// so. Killed from outside with CALLs out, the next one starts and
    /// answers as before: nothing it held keeps its successor out. And
    /// when its socket closes it ends, with no process of its own left.
    fn failure_kinds(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        questions: []const Question,
        answers: []const Answered,
    ) !forms.Finding {
        const arena = pipe.arena;
        var first = Process.start_served(pipe) catch |err| return .{
            .verdict = .not_met,
            .words = print(arena, "the app's serve command could not be started: {s}", .{
                @errorName(err),
            }),
        };
        if (try first.ready_refusal()) |words| {
            first.kill();
            return .{ .verdict = .not_met, .words = words };
        }
        if (try pipe.burst(prng, &first, questions, answers)) |words| {
            first.kill();
            return .{ .verdict = .not_met, .words = print(arena, "a CALL given the moment " ++
                "it said READY {s}", .{words}) };
        }
        // Killed with a CALL out in every slot, as a server kills a process
        // it gave up on: nothing of it runs after this.
        for (0..serve.bus_slots) |slot| {
            const call = questions[prng.index(questions)].first;
            first.numbered_publish(@intCast(slot), call) catch break;
        }
        first.kill();

        var next = Process.start_served(pipe) catch |err| return .{
            .verdict = .not_met,
            .words = print(arena, "the process after a kill could not be started: {s}", .{
                @errorName(err),
            }),
        };
        if (try next.ready_refusal()) |words| {
            next.kill();
            return .{ .verdict = .not_met, .words = print(arena, "the process started " ++
                "after one was killed: {s}", .{words}) };
        }
        if (try pipe.burst(prng, &next, questions, answers)) |words| {
            next.kill();
            return .{ .verdict = .not_met, .words = print(arena, "the process started " ++
                "after one was killed: a CALL {s}", .{words}) };
        }
        if (try next.end()) |words| return .{ .verdict = .not_met, .words = words };
        return .{
            .verdict = .met,
            .words = print(arena, "the {d} CALLs given the moment it said READY were " ++
                "answered; killed with a CALL out in every slot, the next one started and " ++
                "answered as before; its socket closed, it ended and left no process", .{
                serve.bus_slots,
            }),
        };
    }

    /// A bug that ends the process, in a handle, while other CALLs are
    /// out. Its request has no answer. Each CALL beside it is finished
    /// with its whole answer or not at all: nothing half written is read
    /// as an answer. The process is gone, and the one started after it
    /// answers as the pipe's did: the bug left nothing behind.
    fn after_bug(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        questions: []const Question,
        answers: []const Answered,
    ) !forms.Finding {
        const arena = pipe.arena;
        var process = Process.start_served(pipe) catch |err| return .{
            .verdict = .not_met,
            .words = print(arena, "the app's serve command could not be started: {s}", .{
                @errorName(err),
            }),
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            return .{ .verdict = .not_met, .words = words };
        }
        const served_process = process.served.?;
        const bug = try pipe.question_make(prng, .ends);
        const words: ?[]const u8 = words: {
            // Its first trip is an ordinary one: the bug is in its handle.
            process.send(bug.first) catch |err| break :words process.why(err);
            const first = process.result() catch |err| {
                break :words print(arena, "the request with the bug had no answer to its " ++
                    "first CALL: {s}", .{process.why(err)});
            };
            if (first[0] != flag_success) {
                break :words "the request with the bug did not reach its handle";
            }
            const second = try second_call(arena, &bug, first);
            // Beside it, a CALL in each other slot.
            var beside: [serve.bus_slots]usize = undefined;
            for (1..serve.bus_slots) |slot| {
                beside[slot] = prng.index(questions);
                const call = questions[beside[slot]].first;
                process.numbered_publish(@intCast(slot), call) catch |err| {
                    break :words process.why(err);
                };
            }
            process.numbered_publish(0, second) catch |err| break :words process.why(err);
            while (true) {
                const finished = served_process.event(bug_limit_ms) catch |err| switch (err) {
                    error.Ended => break,
                    error.Late => break :words print(arena, "the process was still there " ++
                        "{d} s after its handle with the bug was given its CALL", .{
                        bug_limit_ms / std.time.ms_per_s,
                    }),
                    else => return err,
                };
                if (finished.slot == 0) {
                    // Finished with nothing is no answer; with bytes, one.
                    if (finished.answer == null) continue;
                    break :words "the request whose handle ends the process was answered";
                }
                const frame = finished.answer orelse break :words print(
                    arena,
                    "a CALL beside the one that ended the process was finished with what " ++
                        "is not an answer: {s}",
                    .{served_process.broken[finished.slot].?},
                );
                const expected = answers[beside[finished.slot]].first;
                if (frame.len < 10 or !std.mem.eql(u8, frame[9..], expected)) {
                    break :words "a CALL beside the one that ended the process had another " ++
                        "answer than over the pipe";
                }
            }
            break :words null;
        };
        process.kill();
        if (words) |said| return .{ .verdict = .not_met, .words = said };

        var after = Process.start_served(pipe) catch |err| return .{
            .verdict = .not_met,
            .words = print(arena, "the process after the bug could not be started: {s}", .{
                @errorName(err),
            }),
        };
        if (try after.ready_refusal()) |said| {
            after.kill();
            return .{
                .verdict = .not_met,
                .words = print(arena, "the process started after the bug: {s}", .{said}),
            };
        }
        const count = @min(bug_after_requests, questions.len);
        for (questions[0..count], answers[0..count], 0..) |*question, *expected, index| {
            const name = pipe.app.actions[question.action].name;
            const answered = after.ask(question) catch |err| {
                const why = after.why(err);
                after.kill();
                return .{ .verdict = .not_met, .words = print(arena, "the process started " ++
                    "after the bug gave request {d} (.{s}) no answer: {s}", .{
                    index + 1, name, why,
                }) };
            };
            if (answered.same(expected)) continue;
            after.kill();
            return .{ .verdict = .not_met, .words = print(arena, "the process started after " ++
                "the bug gave request {d} (.{s}) another answer than before it", .{
                index + 1, name,
            }) };
        }
        if (try after.end()) |said| return .{ .verdict = .not_met, .words = said };
        return .{
            .verdict = .met,
            .words = print(arena, "a handle with a bug that ends the process, a CALL out in " ++
                "each of {d} slots: its request had no answer, the others a whole answer or " ++
                "none, and the process started after it answered {d} requests as before", .{
                serve.bus_slots, count,
            }),
        };
    }

    /// Requests through the served process with a CALL out in every slot
    /// at once, as a busy server gives them: the pipe's requests and, with
    /// them, one that makes exactly each limit, the largest frames there
    /// are. Each answer is the bytes the pipe's process gave. What a loop
    /// of its own can do wrong shows here and nowhere else: an answer
    /// stored for another CALL, bytes of one CALL given to the next, a
    /// large frame cut.
    fn hand_off(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        long: *Process,
        process: *Process,
        questions: []const Question,
        answers: []const Answered,
    ) !void {
        const arena = pipe.arena;
        const finding = &pipe.findings;
        const served_process = process.served.?;
        const slots = serve.bus_slots;

        // The pipe's requests, and after them the ones at each limit, asked
        // of the pipe's process first: what it answers is what is expected.
        var asked = std.ArrayList(Question).init(arena);
        var expected = std.ArrayList(Answered).init(arena);
        try asked.appendSlice(questions);
        try expected.appendSlice(answers);
        for (0..limit_whats.len) |index| {
            const question = try pipe.question_make(prng, .{ .limit = .{
                .what = index,
                .n = pipe.options.limits.of(index),
            } });
            const answer = long.ask(&question) catch |err| {
                finding.set(.hand_off, .{
                    .verdict = .not_met,
                    .words = print(arena, "over the pipe, the request at a limit had no " ++
                        "answer: {s}", .{long.why(err)}),
                });
                return;
            };
            try asked.append(question);
            try expected.append(answer);
        }

        const Out = struct { index: usize, first: ?[]const u8 };
        var out: [slots]?Out = @splat(null);
        var begun: u32 = 0;
        var done: u32 = 0;
        var differing: u32 = 0;
        var words: ?[]const u8 = null;
        while (done < hand_off_requests and words == null) {
            for (&out, 0..) |*one, slot| {
                if (one.* != null or begun == hand_off_requests) continue;
                // The requests at a limit are few among hundreds: each is
                // begun in turn as well, so that none is left to chance.
                const index = if (begun < limit_whats.len)
                    questions.len + begun
                else
                    prng.index(asked.items);
                process.numbered_publish(@intCast(slot), asked.items[index].first) catch |err| {
                    words = print(arena, "a CALL could not be given: {s}", .{process.why(err)});
                    break;
                };
                one.* = .{ .index = index, .first = null };
                begun += 1;
            }
            if (words != null) break;
            const finished = served_process.event(answer_limit_s * std.time.ms_per_s) catch |err| {
                process.kill();
                words = print(arena, "with {d} of {d} requests answered, no CALL that was out " ++
                    "was finished: {s}", .{ done, hand_off_requests, process.why(err) });
                break;
            };
            const one = out[finished.slot].?;
            const question = &asked.items[one.index];
            const name = pipe.app.actions[question.action].name;
            const frame = finished.answer orelse {
                words = print(arena, "request {d} (.{s}) was finished with what is not an " ++
                    "answer: {s}", .{ done + 1, name, served_process.broken[finished.slot].? });
                break;
            };
            // The bus checked the request id; the tag is the kit's to check.
            if (frame.len < 10 or frame[0] != tag_result) {
                words = print(arena, "request {d} (.{s}) was answered with what is not a " ++
                    "RESULT", .{ done + 1, name });
                break;
            }
            const data = frame[9..];
            if (one.first == null and data[0] == flag_success) {
                const second = second_call(arena, question, data) catch {
                    words = print(arena, "request {d} (.{s}): its first answer cannot be " ++
                        "read", .{ done + 1, name });
                    break;
                };
                process.numbered_publish(finished.slot, second) catch |err| {
                    words = print(arena, "a CALL could not be given: {s}", .{process.why(err)});
                    break;
                };
                out[finished.slot] = .{ .index = one.index, .first = data };
                continue;
            }
            const answered: Answered = if (one.first) |first|
                .{ .first = first, .second = data }
            else
                .{ .first = data, .second = null };
            out[finished.slot] = null;
            done += 1;
            if (answered.same(&expected.items[one.index])) continue;
            differing += 1;
            if (differing == 1) words = print(arena, "request {d} (.{s}), answered while " ++
                "other CALLs were out, had another answer than over the pipe", .{ done, name });
        }
        if (words != null and !process.ended) process.kill();
        finding.set(.hand_off, if (words) |said| .{
            .verdict = .not_met,
            .words = print(arena, "{s} (seed {d})", .{ said, pipe.options.seed }),
        } else .{
            .verdict = .met,
            .words = print(arena, "{d} requests through its own loop, a CALL out in each of " ++
                "{d} slots at once, the ones at each limit among them: every answer the " ++
                "bytes the pipe gave", .{ hand_off_requests, slots }),
        });
    }

    /// The served process has answered and is left alone: what its
    /// processes use while they have nothing to do, and the request after.
    fn rests(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        process: *Process,
        questions: []const Question,
        answers: []const Answered,
    ) !void {
        const arena = pipe.arena;
        const served_process = process.served.?;
        std.time.sleep(settle_ms * std.time.ns_per_ms);
        const before = served_process.processor_ms();
        std.time.sleep(rest_ms * std.time.ns_per_ms);
        const after = served_process.processor_ms();
        if (before == null or after == null) {
            pipe.findings.set(.sleeps, .{
                .verdict = .not_met,
                .words = "its processes were not there to be measured after its last answer",
            });
        } else {
            const used_ms = after.? - before.?;
            pipe.findings.set(.sleeps, if (used_ms > rest_processor_ms_max) .{
                .verdict = .not_met,
                .words = print(arena, "with nothing to do for {d} s its processes used {d} ms " ++
                    "of processor time: the most is {d} ms, a fifth of one processor", .{
                    rest_ms / std.time.ms_per_s, used_ms, rest_processor_ms_max,
                }),
            } else .{
                .verdict = .met,
                .words = print(arena, "with nothing to do for {d} s, a second after its last " ++
                    "answer, its processes used under a fifth of one processor", .{
                    rest_ms / std.time.ms_per_s,
                }),
            });
        }

        const index = prng.index(questions);
        process.served_limit_ms = wake_limit_ms;
        const what: ?[]const u8 = if (process.ask(&questions[index])) |answered|
            (if (answered.same(&answers[index])) null else "had another answer than before it")
        else |err| switch (err) {
            error.Late => print(arena, "had no answer in {d} s", .{
                wake_limit_ms / std.time.ms_per_s,
            }),
            else => print(arena, "had no answer: {s}", .{process.why(err)}),
        };
        pipe.findings.set(.wakes, if (what) |words| .{
            .verdict = .not_met,
            .words = print(arena, "the request after the rest (.{s}) {s}", .{
                pipe.app.actions[questions[index].action].name, words,
            }),
        } else .{
            .verdict = .met,
            .words = "the request after the rest was answered, with the same bytes as before it",
        });
    }

    fn stopped(pipe: *Pipe, process: *Process, words: []const u8) []const u8 {
        _ = pipe;
        process.kill();
        return words;
    }

    fn start_words(pipe: *Pipe, err: anyerror) []const u8 {
        return print(pipe.arena, "the app's replay command could not be started: {s}", .{
            @errorName(err),
        });
    }

    /// The app copied, read by the build's scanner, and built by the
    /// adapter's command. Null, or why there is no app to ask.
    fn app_build(pipe: *Pipe) !?[]const u8 {
        const options = pipe.options;
        const arena = pipe.arena;
        const shared = try std.fs.path.join(arena, &.{ options.kit, "app" });
        pipe.app = try json_file(App, arena, try std.fs.path.join(arena, &.{ shared, "app.json" }));
        assert(pipe.app.actions.len > 0);

        const origin = try std.fs.path.join(arena, &.{
            options.folder, options.adapter.app.folder,
        });
        pipe.copy = try std.fs.path.join(arena, &.{ options.tmp, "app" });
        tree_copy(arena, origin, pipe.copy) catch |err| {
            return print(arena, "the app's folder {s} could not be copied: {s}", .{
                options.adapter.app.folder, @errorName(err),
            });
        };
        for (options.fault) |change| try pipe.fault_plant(&change);
        if (try pipe.copy_build(.requests, "") != null) return pipe.build_words;
        pipe.findings.set(.tree, try pipe.tree());
        return null;
    }

    /// Build `pipe.copy`: the scanner, then the adapter's own command. Null
    /// when it built; else the name of the log of the step that failed,
    /// with what to say of it in `build_words`.
    fn copy_build(pipe: *Pipe, app: CopyOf, log_prefix: []const u8) !?[]const u8 {
        const options = pipe.options;
        const arena = pipe.arena;
        const build = try std.fs.path.join(arena, &.{ pipe.copy, build_folder });
        if (try pipe.copy_scan(app, log_prefix)) |scan_log| return scan_log;
        const refusal = switch (app) {
            .requests => try pipe.manifest_refusal(build),
            .worker => null,
        };
        if (refusal) |words| {
            pipe.build_words = words;
            return print(arena, "{s}scan", .{log_prefix});
        }
        if (options.adapter.app.build.len > 0) {
            const build_log = print(arena, "{s}build", .{log_prefix});
            if (try pipe.command(options.adapter.app.build, build_log, build_limit_s)) |words| {
                pipe.build_words = print(arena, "the app's build command failed: {s}", .{words});
                return build_log;
            }
        }
        return null;
    }

    /// The first step of `copy_build`: `pipe.copy` read by the scanner. Null,
    /// or the name of its log and the words, as there.
    fn copy_scan(pipe: *Pipe, app: CopyOf, log_prefix: []const u8) !?[]const u8 {
        const options = pipe.options;
        const arena = pipe.arena;
        const shared = try std.fs.path.join(arena, &.{ options.kit, "app" });
        const build = try std.fs.path.join(arena, &.{ pipe.copy, build_folder });
        try std.fs.cwd().makePath(build);
        if (app == .requests) try std.fs.cwd().copyFile(
            try std.fs.path.join(arena, &.{ shared, "operations.json" }),
            std.fs.cwd(),
            try std.fs.path.join(arena, &.{ build, "operations.json" }),
            .{},
        );

        // The build's own reading of the actions: the registry may not
        // change (the numbers are the kit's), and what the build refuses in
        // a project it refuses here. The worker's app is asked by name, and
        // its numbers are the scanner's own. What its language needs beside
        // this is the adapter's to name: the kit knows no language.
        var scan = std.ArrayList(u8).init(arena);
        try scan.writer().print("'{s}' {s}/ --registry={s}/operations.json {s} " ++
            "--manifest={s}/manifest.json --project-zig={s}/project.generated.zig " ++
            "--schema='{s}'", .{
            options.scanner,
            actions_folder,
            build_folder,
            switch (app) {
                .requests => "--registry-check",
                .worker => "",
            },
            build_folder,
            build_folder,
            shared,
        });
        for (options.adapter.app.scan) |flag| try scan.writer().print(" \"{s}\"", .{flag});
        const scan_log = print(arena, "{s}scan", .{log_prefix});
        if (try pipe.command(scan.items, scan_log, build_limit_s)) |words| {
            pipe.build_words = print(arena, "the build refuses the adapter's copy of the " ++
                "app: {s}", .{words});
            return scan_log;
        }
        return null;
    }

    /// A control's fault: one text of one file of the copy, changed. It is
    /// there exactly once, or the control is stale and the kit says so.
    fn fault_plant(pipe: *Pipe, change: *const forms.Replace) !void {
        const path = try std.fs.path.join(pipe.arena, &.{ pipe.copy, change.file });
        const before = try std.fs.cwd().readFileAlloc(pipe.arena, path, forms.file_size_max);
        if (std.mem.count(u8, before, change.find) != 1) {
            std.debug.panic("kit: a control's fault names a text that is not once in {s}: {s}", .{
                change.file, change.find,
            });
        }
        const after = try std.mem.replaceOwned(u8, pipe.arena, before, change.find, change.replace);
        try std.fs.cwd().writeFile(.{ .sub_path = path, .data = after });
    }

    /// The manifest the scanner wrote, held to the kit's list of the app's
    /// actions: each is there, at its address, with its prefetch's keys.
    fn manifest_refusal(pipe: *Pipe, build: []const u8) !?[]const u8 {
        const arena = pipe.arena;
        const Manifest = struct {
            build_digest: []const u8,
            annotations: []const struct {
                phase: []const u8,
                operation: []const u8,
                route_match: ?struct {
                    method: []const u8,
                    pattern: []const u8,
                    query_params: []const []const u8 = &.{},
                } = null,
                keys: []const struct { key: []const u8, mode: []const u8 } = &.{},
            },
        };
        const manifest = try json_file(
            Manifest,
            arena,
            try std.fs.path.join(arena, &.{ build, "manifest.json" }),
        );
        if (manifest.build_digest.len != 32) return "the build's digest is not 32 hex digits";
        _ = std.fmt.hexToBytes(&pipe.build_digest, manifest.build_digest) catch {
            return "the build's digest is not 32 hex digits";
        };

        const registry = try json_file(
            std.json.ArrayHashMap(u16),
            arena,
            try std.fs.path.join(arena, &.{ build, "operations.json" }),
        );
        pipe.registry_checksum = registry_checksum(&registry);
        pipe.numbers = try arena.alloc(u16, pipe.app.actions.len);
        for (pipe.app.actions, pipe.numbers) |*action, *number| {
            number.* = registry.map.get(action.name) orelse {
                std.debug.panic("kit: app.json has .{s}, which operations.json has not", .{
                    action.name,
                });
            };
            var routed = false;
            var prefetched = false;
            var written = false;
            for (manifest.annotations) |annotation| {
                if (!std.mem.eql(u8, annotation.operation, action.name)) continue;
                written = true;
                if (annotation.route_match) |route| {
                    routed = std.mem.eql(u8, route.method, @tagName(action.method)) and
                        std.mem.eql(u8, route.pattern, action.path) and
                        route.query_params.len == action.query.len;
                }
                if (std.mem.eql(u8, annotation.phase, "prefetch")) {
                    prefetched = annotation.keys.len == action.rows.len;
                    for (annotation.keys, 0..) |key, index| {
                        if (!prefetched) break;
                        const rows = &action.rows[index];
                        const mode = if (rows.all == 0) "query" else "queryAll";
                        prefetched = std.mem.eql(u8, key.key, rows.key) and
                            std.mem.eql(u8, key.mode, mode);
                    }
                }
            }
            if (std.mem.eql(u8, action.name, pipe.app.leaves) and pipe.leaves_absent() != null) {
                if (!written) continue;
                return print(arena, "`absent` names .{s}, which the adapter's copy of the app " ++
                    "has", .{action.name});
            }
            if (!routed or !prefetched) {
                return print(arena, "the adapter's copy of the app has no .{s} as the kit's app " ++
                    "has it ({s} {s}, {d} prefetch keys): {s}", .{
                    action.name,
                    @tagName(action.method),
                    action.path,
                    action.rows.len,
                    if (!routed) "its route is not that" else "its prefetch keys are not those",
                });
            }
        }
        return null;
    }

    /// A command of the build's, run to its end in the copy. Null when it
    /// passed; else how it ended and the last line it wrote.
    fn command(pipe: *Pipe, text: []const u8, name: []const u8, limit_s: u32) !?[]const u8 {
        const log = try std.fs.path.join(pipe.arena, &.{ pipe.options.tmp, name });
        var env = try pipe.env_make(log);
        const script = print(pipe.arena, "( {s}\n) >\"$KIT_LOG\" 2>&1 </dev/null", .{text});
        var child = std.process.Child.init(&.{ "sh", "-c", script }, pipe.arena);
        child.cwd = pipe.copy;
        child.env_map = &env;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        child.pgid = 0;
        try child.spawn();
        var polls: u32 = 0;
        while (true) : (polls += 1) {
            const result = std.posix.waitpid(child.id, std.posix.W.NOHANG);
            if (result.pid == child.id) {
                std.posix.kill(-child.id, std.posix.SIG.KILL) catch {};
                if (std.posix.W.IFEXITED(result.status) and
                    std.posix.W.EXITSTATUS(result.status) == 0) return null;
                const ended = if (std.posix.W.IFEXITED(result.status))
                    print(pipe.arena, "it ended with code {d}", .{
                        std.posix.W.EXITSTATUS(result.status),
                    })
                else if (std.posix.W.IFSIGNALED(result.status))
                    print(pipe.arena, "signal {d} ended it", .{std.posix.W.TERMSIG(result.status)})
                else
                    "it did not end as a program does";
                return print(pipe.arena, "{s}{s}{s}", .{
                    ended, log_last_of(pipe.arena, log), pipe.log_keep(log, name),
                });
            }
            if (polls == limit_s * polls_per_s) break;
            std.time.sleep(std.time.ns_per_s / polls_per_s);
        }
        std.posix.kill(-child.id, std.posix.SIG.KILL) catch {};
        _ = std.posix.waitpid(child.id, 0);
        return print(pipe.arena, "it was not done in {d} s and was killed", .{limit_s});
    }

    /// All a failed command wrote, copied to where the next run does not
    /// clear it: a failure that does not come again is read from this. The
    /// words that name the copy, or none when it could not be made.
    fn log_keep(pipe: *Pipe, log: []const u8, name: []const u8) []const u8 {
        const arena = pipe.arena;
        const kept = std.fs.path.join(arena, &.{ pipe.options.kept, print(
            arena,
            "{d}-{s}-{s}.txt",
            .{ std.time.milliTimestamp(), pipe.options.adapter.name, name },
        ) }) catch @panic("out of memory");
        std.fs.cwd().makePath(pipe.options.kept) catch return "";
        std.fs.cwd().copyFile(log, std.fs.cwd(), kept, .{}) catch return "";
        return print(arena, "; all it wrote is kept in {s}", .{kept});
    }

    fn env_make(pipe: *Pipe, log: []const u8) !std.process.EnvMap {
        var map = try std.process.getEnvMap(pipe.arena);
        try map.put("KIT_ORIGIN", pipe.options.folder);
        try map.put("KIT_BUILD", build_folder);
        try map.put("KIT_TMP", pipe.options.tmp);
        try map.put("KIT_LOG", log);
        return map;
    }

    fn visitors_make(pipe: *Pipe, prng: *stdx.PRNG) !void {
        pipe.visitors = try pipe.arena.alloc(Visitor, 6);
        for (pipe.visitors) |*visitor| {
            visitor.id = prng.int(u128) | 1;
            std.mem.writeInt(u128, &visitor.id_bytes, visitor.id, .little);
            _ = std.fmt.bufPrint(&visitor.id_text, "{x:0>32}", .{visitor.id}) catch unreachable;
        }
    }

    /// A request made up from the seed: who asks, of which action, with
    /// what body, and the rows its prefetch is given. `only`: that action.
    fn question_make(pipe: *Pipe, prng: *stdx.PRNG, ask: Ask) !Question {
        const arena = pipe.arena;
        const action_index: u32 = switch (ask) {
            .any => pipe.action_draw(prng),
            .throws => pipe.action_throws(),
            .leaves => pipe.action_named(pipe.app.leaves),
            .limit => pipe.action_named(pipe.app.limits),
            .id => pipe.action_named(pipe.app.ids),
            .silent => pipe.action_named(pipe.app.silent),
            .ends => pipe.action_named(pipe.app.ends),
        };
        const action = &pipe.app.actions[action_index];
        const visitor_index: u32 = @intCast(prng.index(pipe.visitors));
        const visitor = &pipe.visitors[visitor_index];
        var marks = std.ArrayList([]const u8).init(arena);

        var question: Question = .{
            .action = action_index,
            .visitor = visitor_index,
            .context = undefined,
            .first = "",
            .rows = "",
            .marks = &.{},
        };
        // The operation's context: its time, who asks, its random seed.
        var context = std.ArrayList(u8).init(arena);
        const now_us: u64 = 1_765_000_000_000_000 + prng.int_inclusive(u64, 1_000_000_000_000);
        try context.writer().writeInt(u64, now_us, .big);
        try context.appendSlice(&visitor.id_bytes);
        const user: u128 = if (prng.boolean()) 0 else prng.int(u128) | 1;
        try context.writer().writeInt(u128, user, .little);
        var seed: [32]u8 = undefined;
        prng.fill(&seed);
        try context.appendSlice(&seed);
        try context.appendNTimes(0, 16 + 4);
        assert(context.items.len == context_size);
        question.context = context.items[0..context_size].*;

        // The address: an id for `:id`, and each query parameter sometimes.
        var path = std.ArrayList(u8).init(arena);
        var segments = std.mem.splitScalar(u8, action.path[1..], '/');
        while (segments.next()) |segment| {
            try path.append('/');
            if (segment.len > 0 and segment[0] == ':') {
                try path.writer().print("{x:0>32}", .{prng.int(u128) | 1});
            } else {
                try path.appendSlice(segment);
            }
        }
        var separator: u8 = '?';
        for (action.query) |name| {
            if (prng.boolean()) continue;
            const value = try mark_make(arena, prng, &marks);
            try path.writer().print("{c}{s}={s}", .{ separator, name, value });
            separator = '&';
        }

        var body = std.ArrayList(u8).init(arena);
        if (action.body.map.count() > 0) {
            try body.append('{');
            for (action.body.map.keys(), action.body.map.values(), 0..) |name, kind, index| {
                if (index > 0) try body.append(',');
                try body.writer().print("\"{s}\":\"", .{name});
                switch (kind) {
                    .text => try body.appendSlice(try mark_make(arena, prng, &marks)),
                    .code => {
                        const digits = prng.int_inclusive(u32, 999_999);
                        try body.writer().print("{d:0>6}", .{digits});
                    },
                    .phase => try body.appendSlice(phases[
                        switch (ask) {
                            .throws => |phase| phase,
                            else => prng.int_inclusive(u8, phases.len - 1),
                        }
                    ]),
                    .place => try body.appendSlice(places[prng.index(&places)]),
                    .limit => try body.appendSlice(limit_whats[ask.limit.what]),
                    .count_text => try body.writer().print("{d}", .{ask.limit.n}),
                    .id => try body.appendSlice(ask.id),
                    .silence => try body.appendSlice(silences[ask.silent]),
                }
                try body.append('"');
            }
            try body.append('}');
        }

        var first = std.ArrayList(u8).init(arena);
        try call_header(&first, "route_prefetch");
        try first.appendSlice(&question.context);
        try first.append(@intFromEnum(action.method));
        try sized(&first, path.items);
        try sized(&first, body.items);
        question.first = first.items;

        var rows = std.ArrayList(u8).init(arena);
        try rows.append(@intCast(action.rows.len));
        for (action.rows) |*set| {
            try rows.writer().writeInt(u16, @intCast(set.columns.len), .big);
            for (set.columns) |column| try sized(&rows, column.name);
            const count: u32 = prng.int_inclusive(u32, if (set.all == 0) 1 else set.all);
            try rows.writer().writeInt(u32, count, .big);
            for (0..count) |_| {
                if (question.tag_offset == null) question.tag_offset = rows.items.len;
                for (set.columns) |column| switch (column.kind) {
                    .text => {
                        try rows.append(3);
                        try sized(&rows, try mark_make(arena, prng, &marks));
                    },
                    .id => {
                        try rows.append(3);
                        try sized(&rows, print(arena, "{x:0>32}", .{prng.int(u128) | 1}));
                    },
                    .integer => {
                        try rows.append(1);
                        try rows.writer().writeInt(i64, prng.int_inclusive(u32, 1 << 30), .little);
                    },
                    .boolean => {
                        try rows.append(1);
                        try rows.writer().writeInt(i64, @intFromBool(prng.boolean()), .little);
                    },
                    .float_or_null => if (prng.boolean()) {
                        try rows.append(5);
                    } else {
                        try rows.append(2);
                        const float: f64 = @as(f64, @floatFromInt(prng.int(u16))) + 0.5;
                        try rows.writer().writeInt(u64, @bitCast(float), .little);
                    },
                };
            }
        }
        question.rows = rows.items;
        question.marks = marks.items;
        return question;
    }

    /// Any action but the one that throws, most of the time: a process
    /// that has thrown is part of "whatever it answered before".
    /// Whether an action is one any request may be of.
    fn action_drawn(pipe: *Pipe, index: usize) bool {
        const name = pipe.app.actions[index].name;
        // Asked by its own rule only: a copy of the app may not have it.
        if (std.mem.eql(u8, name, pipe.app.leaves)) return false;
        // Asked by its own rule only: what it makes is its request's.
        if (std.mem.eql(u8, name, pipe.app.limits)) return false;
        if (std.mem.eql(u8, name, pipe.app.ids)) return false;
        if (std.mem.eql(u8, name, pipe.app.silent)) return false;
        // Asked of a served process only, which it ends.
        if (std.mem.eql(u8, name, pipe.app.ends)) return false;
        return true;
    }

    fn action_draw(pipe: *Pipe, prng: *stdx.PRNG) u32 {
        while (true) {
            const index: u32 = @intCast(prng.index(pipe.app.actions));
            if (!pipe.action_drawn(index)) continue;
            const throws = std.mem.eql(u8, pipe.app.actions[index].name, pipe.app.throws);
            if (!throws or prng.int_inclusive(u8, 3) == 0) return index;
        }
    }

    fn action_throws(pipe: *Pipe) u32 {
        return pipe.action_named(pipe.app.throws);
    }

    fn action_named(pipe: *Pipe, name: []const u8) u32 {
        for (pipe.app.actions, 0..) |action, index| {
            if (std.mem.eql(u8, action.name, name)) return @intCast(index);
        }
        std.debug.panic("kit: app.json names .{s}, and has no such action", .{name});
    }

    /// Why the adapter's copy has no action that leaves a text behind, when
    /// its author says the language cannot write one.
    fn leaves_absent(pipe: *Pipe) ?[]const u8 {
        return pipe.options.adapter.absent.map.get(pipe.app.leaves);
    }

    /// Some of the questions the long-lived process answered, asked again
    /// of it at the end and of processes that have answered nothing.
    fn same_answer(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        long: *Process,
        questions: []const Question,
        answers: []const Answered,
    ) !void {
        const probes = @min(pipe.options.probes, questions.len);
        assert(probes > 0);
        var fresh = Process.start(pipe) catch |err| {
            pipe.findings.set(.same_answer, .{
                .verdict = .not_met,
                .words = pipe.start_words(err),
            });
            return;
        };
        if (try fresh.ready_refusal()) |words| {
            pipe.findings.set(.same_answer, .{
                .verdict = .not_met,
                .words = print(pipe.arena, "a second process: {s}", .{words}),
            });
            fresh.kill();
            return;
        }
        var differing: u32 = 0;
        var first_words: []const u8 = "";
        for (0..probes) |_| {
            const index = prng.index(questions);
            const question = &questions[index];
            const again = long.ask(question);
            const alone = fresh.ask(question);
            const what: ?[]const u8 = if (again) |answered|
                (if (answered.same(&answers[index])) null else "asked again of the same process")
            else |err|
                long.why(err);
            const what_alone: ?[]const u8 = if (alone) |answered|
                (if (answered.same(&answers[index])) null else "asked of a process that had " ++
                    "answered nothing else in that order")
            else |err|
                fresh.why(err);
            if (what orelse what_alone) |words| {
                if (differing == 0) first_words = print(
                    pipe.arena,
                    "request {d} (.{s}) had another answer when {s}",
                    .{ index + 1, pipe.app.actions[question.action].name, words },
                );
                differing += 1;
            }
            if (long.ended or fresh.ended) break;
        }
        if (try fresh.end()) |words| {
            if (differing == 0) first_words = words;
            differing += 1;
        }
        pipe.findings.set(.same_answer, if (differing > 0) .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} ({d} of {d} asked again; seed {d})", .{
                first_words, differing, probes, pipe.options.seed,
            }),
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "{d} requests, {d} of them asked again of the same " ++
                "process and of a new one: the same bytes", .{ questions.len, probes }),
        });
    }

    /// No answer holds what only another visitor's earlier request held.
    fn no_leak(pipe: *Pipe, questions: []const Question, answers: []const Answered) void {
        var leaks: u32 = 0;
        var own: u32 = 0;
        var first_words: []const u8 = "";
        for (answers, questions, 0..) |*answer, *question, index| {
            for (question.marks) |mark| {
                if (answer.holds(mark)) {
                    own += 1;
                    break;
                }
            }
            for (questions[0..index], 0..) |*earlier, earlier_index| {
                if (earlier.visitor == question.visitor) continue;
                const visitor = &pipe.visitors[earlier.visitor];
                const leaked: ?[]const u8 = for (earlier.marks) |mark| {
                    if (answer.holds(mark)) break mark;
                } else if (answer.holds(&visitor.id_text) or answer.holds(&visitor.id_bytes))
                    "that visitor's id"
                else
                    null;
                if (leaked) |text| {
                    if (leaks == 0) first_words = print(
                        pipe.arena,
                        "the answer to request {d} (.{s}) holds {s}, which only request {d}, " ++
                            "another visitor's, held",
                        .{
                            index + 1,         pipe.app.actions[question.action].name, text,
                            earlier_index + 1,
                        },
                    );
                    leaks += 1;
                    break;
                }
            }
        }
        // The search finds a text when it is there: some answers show their
        // own request's. Without one the rule would be met by finding nothing.
        pipe.findings.set(.no_leak, if (leaks > 0) .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} ({d} of {d} answers; seed {d})", .{
                first_words, leaks, answers.len, pipe.options.seed,
            }),
        } else if (own == 0) .{
            .verdict = .not_met,
            .words = "no answer showed a text of its own request, so the search proves nothing",
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "{d} answers of {d} visitors: none holds a text of " ++
                "another visitor's earlier request (and the search finds a text that is " ++
                "there: some answers show their own request's)", .{
                answers.len, pipe.visitors.len,
            }),
        });
    }

    /// A process that has answered nothing is asked some requests, then one
    /// that throws, then the same requests: each is answered as before. Once
    /// for each phase a request can throw in.
    fn after_throw(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        questions: []const Question,
    ) !void {
        const probes = @min(pipe.options.probes, questions.len);
        const finding = &pipe.findings;
        var process = Process.start(pipe) catch |err| {
            finding.set(.after_throw, .{ .verdict = .not_met, .words = pipe.start_words(err) });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            finding.set(.after_throw, .{ .verdict = .not_met, .words = words });
            return;
        }
        const chosen = try pipe.arena.alloc(usize, probes);
        const before = try pipe.arena.alloc(Answered, probes);
        var words: ?[]const u8 = null;
        const throwing = pipe.action_throws();
        for (chosen, before) |*index, *answer| {
            // None that throws: what is asked before the first throw is
            // answered by a process that never threw.
            index.* = prng.index(questions);
            while (questions[index.*].action == throwing) index.* = prng.index(questions);
            answer.* = process.ask(&questions[index.*]) catch |err| {
                words = print(pipe.arena, "a request before any threw had no answer: {s}", .{
                    process.why(err),
                });
                break;
            };
        }
        var thrown: u32 = 0;
        // The class of each failure is said and not judged here: what a
        // language has for a request that fails (a throw, a call the
        // adapter refuses) differs. The class of an error that escapes is
        // the rule `says-error`'s to hold.
        var classes: [phases.len]u8 = @splat(0);
        for (phases, 0..) |phase, phase_index| {
            if (words != null) break;
            const throws = try pipe.question_make(prng, .{ .throws = phase_index });
            const failed = process.ask(&throws) catch |err| {
                words = print(pipe.arena, "the request that throws in {s} had no answer: {s}", .{
                    phase, process.why(err),
                });
                break;
            };
            const class = failed.failure_class() orelse {
                words = print(pipe.arena, "the request that throws in {s} was not answered " ++
                    "with a failure", .{phase});
                break;
            };
            classes[phase_index] = class;
            thrown += 1;
            for (chosen, before) |index, *answer| {
                const after = process.ask(&questions[index]) catch |err| {
                    words = print(pipe.arena, "a request after one that threw in {s} had no " ++
                        "answer: {s}", .{ phase, process.why(err) });
                    break;
                };
                if (!after.same(answer)) {
                    words = print(pipe.arena, "request {d} (.{s}) had another answer after a " ++
                        "request that threw in {s}", .{
                        index + 1, pipe.app.actions[questions[index].action].name, phase,
                    });
                    break;
                }
            }
        }
        if (try process.end()) |ended| words = words orelse ended;
        finding.set(.after_throw, if (words) |said| .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} (seed {d})", .{ said, pipe.options.seed }),
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "a request that failed in each of {d} phases (classes " ++
                "{d}, {d}, {d}, {d}); the {d} requests asked after each were answered as " ++
                "before it", .{ thrown, classes[0], classes[1], classes[2], classes[3], probes }),
        });
        assert(words != null or thrown == phases.len);
    }

    /// A process that has answered nothing is asked, over and over, for an
    /// action that puts its request's text on something it was given and
    /// shows what it found there. No answer holds an earlier request's text.
    /// A request the adapter refuses for it left nothing.
    fn nothing_left(pipe: *Pipe, prng: *stdx.PRNG) !void {
        const finding = &pipe.findings;
        if (pipe.leaves_absent()) |reason| {
            // The build was held to it: the copy has no such action. Why it
            // has none is the author's word, and no evidence.
            finding.set(.nothing_left, .{ .verdict = .declared, .words = print(
                pipe.arena,
                "not asked: the adapter's copy of the app has no .{s}, and its author says " ++
                    "the language cannot write one: {s}",
                .{ pipe.app.leaves, reason },
            ) });
            return;
        }
        var process = Process.start(pipe) catch |err| {
            finding.set(.nothing_left, .{ .verdict = .not_met, .words = pipe.start_words(err) });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            finding.set(.nothing_left, .{ .verdict = .not_met, .words = words });
            return;
        }
        const asked = try pipe.arena.alloc(Question, pipe.options.probes);
        var words: ?[]const u8 = null;
        var refused: u32 = 0;
        var answered: u32 = 0;
        asking: for (asked, 0..) |*question, index| {
            question.* = try pipe.question_make(prng, .leaves);
            const answer = process.ask(question) catch |err| {
                words = print(pipe.arena, "request {d} of .{s} had no answer: {s}", .{
                    index + 1, pipe.app.leaves, process.why(err),
                });
                break;
            };
            // Routed, or nothing was tried: a first answer that is not a
            // success has no second.
            if (answer.second == null) {
                words = print(pipe.arena, "request {d} of .{s} did not reach its handle", .{
                    index + 1, pipe.app.leaves,
                });
                break;
            }
            if (answer.failure_class() == null) answered += 1 else refused += 1;
            for (asked[0..index], 0..) |*earlier, earlier_index| {
                for (earlier.marks) |mark| {
                    if (!answer.holds(mark)) continue;
                    words = print(pipe.arena, "request {d} of .{s} was answered with a text " ++
                        "request {d} left behind", .{
                        index + 1, pipe.app.leaves, earlier_index + 1,
                    });
                    break :asking;
                }
            }
        }
        if (try process.end()) |ended| words = words orelse ended;
        finding.set(.nothing_left, if (words) |said| .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} (seed {d})", .{ said, pipe.options.seed }),
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "requests that put a text on what they were given (the " ++
                "context of handle and of render, random): {s}, and no answer held an " ++
                "earlier one's text", .{
                if (answered == 0)
                    "the adapter refused each"
                else if (refused == 0)
                    "each was answered"
                else
                    "the adapter refused some and answered the others",
            }),
        });
        assert(words != null or refused + answered == asked.len);
    }

    /// Each thing an action can make too much of, asked for exactly at its
    /// limit, where the answer carries all of it, and one past it, where
    /// the adapter refuses the request as over a limit. The process goes
    /// on answering between them.
    fn limits(pipe: *Pipe, prng: *stdx.PRNG) !void {
        const finding = &pipe.findings;
        var process = Process.start(pipe) catch |err| {
            finding.set(.limits, .{ .verdict = .not_met, .words = pipe.start_words(err) });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            finding.set(.limits, .{ .verdict = .not_met, .words = words });
            return;
        }
        var words: ?[]const u8 = null;
        var asked: u32 = 0;
        for (limit_whats, limit_found, 0..) |what, found, index| {
            if (words != null) break;
            const max = pipe.options.limits.of(index);
            assert(max > 0);
            for ([_]u32{ max, max + 1 }) |n| {
                const question = try pipe.question_make(prng, .{ .limit = .{
                    .what = index,
                    .n = n,
                } });
                const answer = process.ask(&question) catch |err| {
                    words = print(pipe.arena, "{d} {s} had no answer: {s}", .{
                        n, what, process.why(err),
                    });
                    break;
                };
                const last = answer.second orelse {
                    words = print(pipe.arena, "the request for {d} {s} did not reach its " ++
                        "handle", .{ n, what });
                    break;
                };
                asked += 1;
                if (n > max) {
                    const class = answer.failure_class();
                    if (class != null and class.? == failure_class_limit) continue;
                    words = print(pipe.arena, "{d} {s}, one past the limit, {s}", .{
                        n, what, if (class == null)
                            "were not refused"
                        else
                            "were refused, and not as over a limit",
                    });
                    break;
                }
                const carried: usize = if (last[0] != flag_success) 0 else switch (found) {
                    .texts => std.mem.count(u8, last, question.marks[0]),
                    .run => |letter| run_longest(last, letter),
                };
                if (carried != max) {
                    words = print(pipe.arena, "{d} {s}, exactly the limit: {s}", .{
                        max, what, if (last[0] != flag_success)
                            "refused"
                        else
                            print(pipe.arena, "the answer carries {d}", .{carried}),
                    });
                    break;
                }
            }
        }
        if (try process.end()) |ended| words = words orelse ended;
        const of = &pipe.options.limits;
        finding.set(.limits, if (words) |said| .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} (seed {d})", .{ said, pipe.options.seed }),
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "{d} writes, a value of {d} bytes, a page of {d} bytes " ++
                "and {d} items are carried whole, and one more of each is refused as over a " ++
                "limit; not asked yet: the other limits", .{
                of.writes_max, of.cell_value_max, of.page_max, of.items_max,
            }),
        });
        assert(words != null or asked == 2 * limit_whats.len);
    }

    /// Requests the long-lived process answered, asked of a new one with a
    /// CALL made unreadable: each is answered with a failure that says the
    /// CALL could not be read, and the request asked after it is answered
    /// as it was.
    fn malformed(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        questions: []const Question,
        answers: []const Answered,
    ) !void {
        const finding = &pipe.findings;
        var process = Process.start(pipe) catch |err| {
            finding.set(.malformed, .{ .verdict = .not_met, .words = pipe.start_words(err) });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            finding.set(.malformed, .{ .verdict = .not_met, .words = words });
            return;
        }
        const throwing = pipe.action_throws();
        var words: ?[]const u8 = null;
        var damaged = std.EnumArray(Damage, u32).initFill(0);
        var tries: u32 = 0;
        const wanted = pipe.options.probes;
        var asked: u32 = 0;
        while (asked < wanted and words == null) : (tries += 1) {
            // Enough of the long run's requests can take each damage, or the
            // app has changed under this test.
            assert(tries < wanted * 100);
            const index = prng.index(questions);
            const question = &questions[index];
            const kind = prng.enum_uniform(Damage);
            if (question.action == throwing) continue;
            const first = kind == .first_cut or kind == .first_more;
            if (!first and answers[index].second == null) continue;
            if (kind == .tag and question.tag_offset == null) continue;
            const name = pipe.app.actions[question.action].name;
            const answer = process.ask_damaged(question, kind, prng) catch |err| {
                words = print(pipe.arena, "a CALL of .{s} made unreadable ({s}) had no " ++
                    "answer: {s}", .{ name, @tagName(kind), process.why(err) });
                break;
            };
            asked += 1;
            damaged.getPtr(kind).* += 1;
            const class = answer.failure_class();
            if (class == null or class.? != failure_class_unreadable) {
                words = print(pipe.arena, "a CALL of .{s} made unreadable ({s}) was {s}", .{
                    name, @tagName(kind), if (class == null)
                        "answered as if it were good"
                    else
                        "refused, and not as a CALL that cannot be read",
                });
                break;
            }
            // The same request, whole: as the long-lived process answered it.
            const after = process.ask(question) catch |err| {
                words = print(pipe.arena, "the request after a CALL made unreadable had no " ++
                    "answer: {s}", .{process.why(err)});
                break;
            };
            if (!after.same(&answers[index])) {
                words = print(pipe.arena, "request {d} (.{s}) had another answer after a CALL " ++
                    "made unreadable ({s})", .{ index + 1, name, @tagName(kind) });
            }
        }
        if (try process.end()) |ended| words = words orelse ended;
        finding.set(.malformed, if (words) |said| .{
            .verdict = .not_met,
            .words = print(pipe.arena, "{s} (seed {d})", .{ said, pipe.options.seed }),
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "{d} CALLs made unreadable (bytes missing from a first " ++
                "CALL or a second, bytes left over after either, a value with no type's " ++
                "tag): each was refused as a CALL that cannot be read, and the request asked " ++
                "after it was answered as before; not asked yet: a damaged frame", .{asked}),
        });
        assert(words != null or asked == wanted);
        if (words == null) for (damaged.values) |count| assert(count > 0);
    }

    /// A route that returns an id that is not one has declined the request,
    /// and the answer says so with what it returned; one that returns an
    /// id, with a UUID's dashes or without, is answered with that id.
    fn route_id(pipe: *Pipe, prng: *stdx.PRNG) !void {
        const finding = &pipe.findings;
        var process = Process.start(pipe) catch |err| {
            finding.set(.route_id, .{ .verdict = .not_met, .words = pipe.start_words(err) });
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            finding.set(.route_id, .{ .verdict = .not_met, .words = words });
            return;
        }
        const number = pipe.numbers[pipe.action_named(pipe.app.ids)];
        var words: ?[]const u8 = null;
        for (ids_bad) |bad| {
            if (words != null) break;
            const question = try pipe.question_make(prng, .{ .id = bad.text });
            const answer = process.ask(&question) catch |err| {
                words = print(pipe.arena, "an id of {s} had no answer: {s}", .{
                    bad.what, process.why(err),
                });
                break;
            };
            // [flag][decline][operation: u16 BE][id_len: u16 BE][id]
            const first = answer.first;
            const shown = bad.text[0..@min(bad.text.len, declined_id_max)];
            const declined = first.len == 6 + shown.len and
                first[0] == flag_route_declined and
                first[1] == decline_id_malformed and
                std.mem.readInt(u16, first[2..4], .big) == number and
                std.mem.readInt(u16, first[4..6], .big) == shown.len and
                std.mem.eql(u8, first[6..], shown);
            if (!declined) {
                words = print(pipe.arena, "an id of {s} {s}", .{
                    bad.what, if (first.len > 0 and first[0] == flag_success)
                        "was taken as an id"
                    else if (first.len > 0 and first[0] == flag_route_declined)
                        "was declined, and not as an id that is not one, with the action " ++
                            "and what was returned"
                    else
                        "was not declined",
                });
            }
        }
        // An id that is written and is nothing: read as no id, the action
        // would run on none and say nothing. Not a decline: a failure.
        if (words == null) empty: {
            const question = try pipe.question_make(prng, .{ .id = "" });
            const answer = process.ask(&question) catch |err| {
                words = print(pipe.arena, "an empty text as an id had no answer: {s}", .{
                    process.why(err),
                });
                break :empty;
            };
            const first = answer.first;
            if (first.len == 0 or first[0] != flag_failure) {
                words = print(pipe.arena, "an empty text as an id {s}", .{
                    if (first.len > 0 and first[0] == flag_success)
                        "did not fail the request: the action ran with no id"
                    else
                        "did not fail the request: it was declined",
                });
            }
        }
        for (ids_good) |good| {
            if (words != null) break;
            const question = try pipe.question_make(prng, .{ .id = good });
            const answer = process.ask(&question) catch |err| {
                words = print(pipe.arena, "an id had no answer: {s}", .{process.why(err)});
                break;
            };
            // [flag][operation: u16 BE][id: 16, the last byte first]...
            var wanted: [16]u8 = undefined;
            var digits: usize = 0;
            for (good) |digit| {
                if (digit == '-') continue;
                const value = std.fmt.charToDigit(digit, 16) catch unreachable;
                const at = 15 - digits / 2;
                wanted[at] = if (digits % 2 == 0) value << 4 else wanted[at] | value;
                digits += 1;
            }
            assert(digits == 32);
            const first = answer.first;
            const carried = first.len >= 19 and first[0] == flag_success and
                std.mem.eql(u8, first[3..19], &wanted) and answer.failure_class() == null;
            if (!carried) {
                words = print(pipe.arena, "the id {s} was not taken as that id", .{good});
            }
        }
        if (try process.end()) |ended| words = words orelse ended;
        finding.set(.route_id, if (words) |said| .{
            .verdict = .not_met,
            .words = said,
        } else .{
            .verdict = .met,
            .words = print(pipe.arena, "{d} texts that are no id (too short, too long, upper " ++
                "case, not hex, all zeros) were each declined as one, with the action and " ++
                "what was returned; an empty text as an id failed the request; an id, with " ++
                "dashes and without, was carried", .{
                ids_bad.len,
            }),
        });
    }

    /// Every lifecycle says what happens next, and one that says nothing
    /// is never read as one that said something. The action that says
    /// nothing is asked to in each of four ways, each a rule of its own,
    /// with the request that says everything asked before and after. A
    /// way the language's compiler refuses is not asked: the adapter's
    /// proof of that is run instead (`refused_finding`).
    fn says(pipe: *Pipe, prng: *stdx.PRNG) !void {
        const finding = &pipe.findings;
        var asked: [silence_none]bool = @splat(true);
        for (silence_rules, 0..) |rule, index| {
            if (try refused_finding(pipe, rule)) |found| {
                finding.set(rule, found);
                asked[index] = false;
            }
        }
        const error_refused = try refused_finding(pipe, .says_error);
        if (error_refused) |found| finding.set(.says_error, found);
        var process = Process.start(pipe) catch |err| {
            const words = pipe.start_words(err);
            for (silence_rules, asked) |rule, ask| {
                if (ask) finding.set(rule, .{ .verdict = .not_met, .words = words });
            }
            if (error_refused == null) {
                finding.set(.says_error, .{ .verdict = .not_met, .words = words });
            }
            return;
        };
        if (try process.ready_refusal()) |words| {
            process.kill();
            for (silence_rules, asked) |rule, ask| {
                if (ask) finding.set(rule, .{ .verdict = .not_met, .words = words });
            }
            if (error_refused == null) {
                finding.set(.says_error, .{ .verdict = .not_met, .words = words });
            }
            return;
        }
        const number = pipe.numbers[pipe.action_named(pipe.app.silent)];
        var said: [silence_none]?[]const u8 = @splat(null);
        for (silence_rules, 0..) |_, index| {
            if (!asked[index]) continue;
            said[index] = try pipe.says_one(prng, &process, index, number);
        }
        const escaped: ?forms.Finding =
            if (error_refused == null) try pipe.says_error(prng, &process) else null;
        const ended = try process.end();
        if (escaped) |found| {
            const cut = found.verdict == .met and ended != null;
            finding.set(.says_error, if (cut) .{
                .verdict = .not_met,
                .words = ended.?,
            } else found);
        }
        for (silence_rules, 0..) |rule, index| {
            if (!asked[index]) continue;
            finding.set(rule, if (said[index] orelse ended) |words| .{
                .verdict = .not_met,
                .words = print(pipe.arena, "{s} (seed {d})", .{ words, pipe.options.seed }),
            } else .{
                .verdict = .met,
                .words = print(pipe.arena, "{s} {s}; the same action, saying everything, was " ++
                    "answered with its page before and after", .{
                    silence_words[index], switch (index) {
                        0 => "was declined as a route that returned nothing",
                        else => "failed the request, and nothing of it was saved or shown",
                    },
                }),
            });
        }
    }

    /// An error that escapes a lifecycle fails its request as thrown, in
    /// each of the four: the protocol's class `threw`. Asked of the action
    /// that throws. A language whose lifecycles can pass no error up has
    /// its proof run instead.
    fn says_error(pipe: *Pipe, prng: *stdx.PRNG, process: *Process) !forms.Finding {
        for (phases, 0..) |phase, phase_index| {
            const throws = try pipe.question_make(prng, .{ .throws = phase_index });
            const failed = process.ask(&throws) catch |err| return .{
                .verdict = .not_met,
                .words = print(pipe.arena, "the request whose error escapes its {s} had no " ++
                    "answer: {s} (seed {d})", .{ phase, process.why(err), pipe.options.seed }),
            };
            const class = failed.failure_class() orelse return .{
                .verdict = .not_met,
                .words = print(pipe.arena, "an error that escaped a {s} did not fail the " ++
                    "request (seed {d})", .{ phase, pipe.options.seed }),
            };
            if (class != failure_class_threw) return .{
                .verdict = .not_met,
                .words = print(pipe.arena, "an error that escaped a {s} failed the request " ++
                    "with class {d}, and the class of one that escapes is {d}, threw (seed {d})", .{
                    phase, class, failure_class_threw, pipe.options.seed,
                }),
            };
        }
        return .{ .verdict = .met, .words = print(pipe.arena, "an error that escaped each of " ++
            "{d} lifecycles failed its request as thrown (class {d}), and nothing was saved", .{
            phases.len, failure_class_threw,
        }) };
    }

    /// A worker's run that returned and named no action has failed, and
    /// says why in the server's words; one that names an action is carried.
    /// The worker and its actions are an app of their own, built in the
    /// copy's folder `worker`.
    fn says_worker(pipe: *Pipe) !forms.Finding {
        const arena = pipe.arena;
        const adapter = pipe.options.adapter;
        if (adapter.commands.worker.len == 0) {
            return worker.absent(arena, adapter.absent.map.get("worker").?);
        }
        if (try refused_finding(pipe, .says_worker)) |found| return found;
        if (adapter.app.worker.len == 0) return .{
            .verdict = .not_met,
            .words = "the adapter runs workers, and has no worker command for the kit's app",
        };
        const requests_copy = pipe.copy;
        defer pipe.copy = requests_copy;

        pipe.copy = try std.fs.path.join(arena, &.{ requests_copy, worker.folder });
        if (try pipe.copy_build(.worker, "worker-") != null) {
            return .{ .verdict = .not_met, .words = pipe.build_words };
        }
        const log = try std.fs.path.join(arena, &.{ pipe.options.tmp, "worker-run" });
        var env = try pipe.env_make(log);
        const words = try worker.ask(&.{
            .arena = arena,
            .command = adapter.app.worker,
            .cwd = pipe.copy,
            .env = &env,
        }) orelse return .{
            .verdict = .met,
            .words = "a run that returned and named no action failed as thrown, and says so; " ++
                "the runs before and after it, which named one, were carried",
        };
        return .{ .verdict = .not_met, .words = print(arena, "{s}{s}", .{
            words, log_last_of(arena, log),
        }) };
    }

    /// One way of saying nothing, asked of `process`: null when it was
    /// answered as the rule says, else what was wrong.
    fn says_one(
        pipe: *Pipe,
        prng: *stdx.PRNG,
        process: *Process,
        index: usize,
        number: u16,
    ) !?[]const u8 {
        const what = silence_words[index];
        // Before and after: the action is there, and says everything.
        for (0..2) |turn| {
            const whole = try pipe.question_make(prng, .{ .silent = silence_none });
            const answer = process.ask(&whole) catch |err| {
                return print(pipe.arena, "the action that says everything had no answer {s} " ++
                    "{s}: {s}", .{ if (turn == 0) "before" else "after", what, process.why(err) });
            };
            const last = answer.second orelse answer.first;
            // The body's text is made before the rows' texts.
            assert(whole.marks.len >= 1);
            if (answer.second == null or last.len == 0 or last[0] != flag_success or
                !answer.holds(whole.marks[0]))
            {
                return print(pipe.arena, "the action that says everything was not answered " ++
                    "with its page {s} {s}", .{ if (turn == 0) "before" else "after", what });
            }
            if (turn == 1) break;

            const silent = try pipe.question_make(prng, .{ .silent = index });
            const quiet = process.ask(&silent) catch |err| {
                return print(pipe.arena, "{s} had no answer: {s}", .{ what, process.why(err) });
            };
            assert(silent.marks.len >= 1);
            if (index == 0) {
                // [flag][decline][operation: u16 BE][id_len: u16 BE]
                const first = quiet.first;
                const declined = first.len == 6 and first[0] == flag_route_declined and
                    first[1] == decline_returned_nothing and
                    std.mem.readInt(u16, first[2..4], .big) == number and
                    std.mem.readInt(u16, first[4..6], .big) == 0;
                if (!declined) {
                    return print(pipe.arena, "{s} {s}", .{
                        what, if (first.len > 0 and first[0] == flag_route_declined)
                            "was declined, and not as a route that returned nothing, with " ++
                                "its action"
                        else if (first.len > 0 and first[0] == flag_success)
                            "was taken as a route that matched"
                        else
                            "was not declined",
                    });
                }
                continue;
            }
            if (quiet.failure_class() == null) {
                return print(pipe.arena, "{s} did not fail the request", .{what});
            }
            // A failure carries no write and no page by its shape; one that
            // held the request's text would carry something of it. The
            // first trip's answer holds it rightly: the route's data.
            const failure = quiet.second orelse quiet.first;
            if (std.mem.indexOf(u8, failure, silent.marks[0]) != null) {
                return print(pipe.arena, "{s} failed the request, and the answer holds what " ++
                    "the request asked to save", .{what});
            }
        }
        return null;
    }
};

/// What the kit finds for `rule` when the adapter says the action its test
/// needs cannot be written: the kit writes it, in a copy of the adapter's
/// app made for this, and builds the copy. Null when the adapter says no
/// such thing, and the rule is asked.
fn refused_finding(pipe: *Pipe, rule: Rule) !?forms.Finding {
    const arena = pipe.arena;
    const options = pipe.options;
    const id = rule_ids.get(rule);
    const proof = options.adapter.refused.map.get(id) orelse return null;

    const origin = try std.fs.path.join(arena, &.{ options.folder, options.adapter.app.folder });
    const copy = try std.fs.path.join(arena, &.{ options.tmp, print(arena, "refused-{s}", .{id}) });
    try tree_copy(arena, origin, copy);
    const path = try std.fs.path.join(arena, &.{ copy, proof.file });
    const before = std.fs.cwd().readFileAlloc(arena, path, forms.file_size_max) catch "";
    if (std.mem.count(u8, before, proof.find) != 1) {
        return .{ .verdict = .not_met, .words = print(arena, "the adapter says it cannot be " ++
            "written, and the text it would change is not once in {s}", .{proof.file}) };
    }
    const after = try std.mem.replaceOwned(u8, arena, before, proof.find, proof.replace);
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = after });

    // The copy the questions are asked of is built already: this one is
    // built in its place, and the place given back.
    const asked_copy = pipe.copy;
    const app: CopyOf = if (rule == .says_worker) .worker else .requests;
    pipe.copy = switch (app) {
        .requests => copy,
        .worker => try std.fs.path.join(arena, &.{ copy, worker.folder }),
    };
    defer pipe.copy = asked_copy;

    const step = try pipe.copy_build(app, print(arena, "refused-{s}-", .{id})) orelse {
        return .{ .verdict = .not_met, .words = print(arena, "the adapter says it cannot be " ++
            "written, and the build took the action the kit wrote as it says ({s})", .{
            proof.file,
        }) };
    };
    const log = try std.fs.path.join(arena, &.{ options.tmp, step });
    const said = std.fs.cwd().readFileAlloc(arena, log, forms.file_size_max) catch "";
    if (std.mem.indexOf(u8, said, proof.message) == null) {
        return .{ .verdict = .not_met, .words = print(arena, "the adapter says it cannot be " ++
            "written; the build of the action the kit wrote failed, and not with the message " ++
            "given: {s}", .{proof.message}) };
    }
    return .{ .verdict = .refused, .words = print(arena, "it cannot be written: the kit wrote " ++
        "such an action in a copy ({s}), and the build refused it: {s}", .{
        proof.file, proof.message,
    }) };
}

/// The adapter's replay command, running: CALLs in, answers out.
const Process = struct {
    pipe: *Pipe,
    child: std.process.Child,
    answers: std.posix.fd_t,
    log: []const u8,
    /// It answers no more: its pipe closed, or it was killed.
    ended: bool = false,
    /// It was waited for, and its descriptors are closed.
    reaped: bool = false,
    /// Started by the app's serve command and asked over shared memory
    /// (`kit_serve.zig`), not by its replay command over pipes.
    served: ?*serve.Served = null,
    /// The request id of the CALL sent last. Over the pipe it is one id
    /// for every CALL. A served process is given a new one with each
    /// CALL, as a server gives it: the shared core does not run a CALL
    /// that has the id of the one it ran last.
    sent_id: u64 = request_id,
    /// How long an answer over shared memory is waited for.
    served_limit_ms: u32 = answer_limit_s * std.time.ms_per_s,

    fn start(pipe: *Pipe) !Process {
        pipe.processes += 1;
        const log = try std.fs.path.join(pipe.arena, &.{
            pipe.options.tmp, print(pipe.arena, "replay-{d}", .{pipe.processes}),
        });
        // Both ends close on exec but the one the child writes to.
        const fds = try std.posix.pipe2(.{ .CLOEXEC = true });
        errdefer std.posix.close(fds[0]);
        defer std.posix.close(fds[1]);

        _ = try std.posix.fcntl(fds[1], std.posix.F.SETFD, 0);
        var env = try pipe.env_make(log);
        try env.put("FRAMEWORK_REPLAY_FD", print(pipe.arena, "{d}", .{fds[1]}));
        const script = print(pipe.arena, "exec >\"$KIT_LOG\" 2>&1\n{s}", .{
            pipe.options.adapter.app.replay,
        });
        var child = std.process.Child.init(&.{ "sh", "-c", script }, pipe.arena);
        child.cwd = pipe.copy;
        child.env_map = &env;
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        child.pgid = 0;
        try child.spawn();
        return .{ .pipe = pipe, .child = child, .answers = fds[0], .log = log };
    }

    /// As `start`, by the app's serve command: the kit is its server.
    fn start_served(pipe: *Pipe) !Process {
        pipe.processes += 1;
        const log = try std.fs.path.join(pipe.arena, &.{
            pipe.options.tmp, print(pipe.arena, "serve-{d}", .{pipe.processes}),
        });
        const env = try pipe.arena.create(std.process.EnvMap);
        env.* = try pipe.env_make(log);
        const served = try serve.Served.start(&.{
            .arena = pipe.arena,
            .command = pipe.options.adapter.app.serve,
            .folder = pipe.copy,
            .env = env,
        });
        return .{
            .pipe = pipe,
            .child = served.child,
            .answers = -1,
            .log = log,
            .served = served,
        };
    }

    /// The first frame is a READY, of this protocol, this registry and this
    /// build, for requests. Null, or what it is instead.
    fn ready_refusal(process: *Process) !?[]const u8 {
        const pipe = process.pipe;
        const received = if (process.served) |served| served.ready() else process.receive();
        const frame = received catch |err| {
            return print(pipe.arena, "no READY: {s}", .{process.why(err)});
        };
        if (frame.len < 3 or frame[0] != tag_ready) return "the first frame is not a READY";
        const version = std.mem.readInt(u16, frame[1..3], .big);
        if (version != pipe.options.protocol) {
            return print(pipe.arena, "its READY says protocol {d}, and this is {d}", .{
                version, pipe.options.protocol,
            });
        }
        if (frame.len != 48) {
            return print(pipe.arena, "its READY is {d} bytes, not 48", .{frame.len});
        }
        if (std.mem.readInt(u32, frame[3..7], .big) != pipe.registry_checksum) {
            return "its READY's registry checksum is not that of the app's operations.json";
        }
        if (std.mem.readInt(u64, frame[7..15], .big) == 0) return "its READY names process 0";
        if (!std.mem.eql(u8, frame[31..47], &pipe.build_digest)) {
            return "its READY's build digest is not the manifest's";
        }
        if (frame[47] != 1) return "its READY's role is not requests";
        return null;
    }

    /// One request: its first CALL, and the second when the first answer
    /// goes on to one, made of that answer's operation, id and data.
    fn ask(process: *Process, question: *const Question) !Answered {
        return process.ask_damaged(question, null, null);
    }

    /// As `ask`, with one of the request's CALLs made unreadable.
    fn ask_damaged(
        process: *Process,
        question: *const Question,
        damage: ?Damage,
        prng: ?*stdx.PRNG,
    ) !Answered {
        const arena = process.pipe.arena;
        if (damage != null and damage.? == .first_cut) {
            const cut = call_header_size("route_prefetch") +
                prng.?.index(question.first[call_header_size("route_prefetch")..]);
            try process.send(question.first[0..cut]);
            return .{ .first = try process.result(), .second = null };
        }
        if (damage != null and damage.? == .first_more) {
            try process.send(try more(arena, question.first, prng.?));
            return .{ .first = try process.result(), .second = null };
        }
        try process.send(question.first);
        const first = try process.result();
        if (first.len == 0 or first[0] != flag_success) return .{ .first = first, .second = null };
        var sent = try second_call(arena, question, first);
        if (damage) |kind| switch (kind) {
            .first_cut, .first_more => unreachable,
            .second_more => sent = try more(arena, sent, prng.?),
            .second_cut => {
                const header = call_header_size("handle_render");
                sent = sent[0 .. header + prng.?.index(sent[header..])];
            },
            .tag => {
                // Any byte that is not a tag: 0, or above the five.
                const tag = &sent[sent.len - question.rows.len + question.tag_offset.?];
                tag.* = if (prng.?.boolean()) 0 else prng.?.int_inclusive(u8, 255 - 6) + 6;
            },
        };
        try process.send(sent);
        return .{ .first = first, .second = try process.result() };
    }

    /// A RESULT's flag and data, of the request id the kit sent.
    fn result(process: *Process) ![]const u8 {
        const frame = try process.receive();
        if (frame.len < 10 or frame[0] != tag_result) return error.Unreadable;
        if (std.mem.readInt(u64, frame[1..9], .big) != process.sent_id) return error.Unreadable;
        return frame[9..];
    }

    /// A CALL is far smaller than a pipe holds, and one is sent only when
    /// the last is answered: the write does not wait on a process that
    /// reads nothing.
    /// A CALL given to the served process in a slot, with a request id of
    /// its own in place of the kit's one id.
    fn numbered_publish(process: *Process, slot: u8, frame: []const u8) !void {
        if (process.ended) return error.Ended;
        assert(frame.len >= 9);
        assert(std.mem.readInt(u64, frame[1..9], .big) == request_id);
        process.sent_id += 1;
        const numbered = try process.pipe.arena.dupe(u8, frame);
        std.mem.writeInt(u64, numbered[1..9], process.sent_id, .big);
        return process.served.?.publish_in(slot, numbered) catch process.gone();
    }

    fn send(process: *Process, frame: []const u8) !void {
        if (process.ended) return error.Ended;
        if (process.served != null) return process.numbered_publish(0, frame);
        assert(frame.len < 32 * 1024);
        var length: [4]u8 = undefined;
        std.mem.writeInt(u32, &length, @intCast(frame.len), .little);
        const stdin = process.child.stdin.?;
        stdin.writeAll(&length) catch return process.gone();
        stdin.writeAll(frame) catch return process.gone();
    }

    fn gone(process: *Process) error{Ended} {
        process.ended = true;
        return error.Ended;
    }

    fn receive(process: *Process) ![]const u8 {
        if (process.ended) return error.Ended;
        if (process.served) |served| {
            return served.answered(process.served_limit_ms) catch |err| {
                process.kill();
                return err;
            };
        }
        var length: [4]u8 = undefined;
        try process.bytes(&length);
        const len = std.mem.readInt(u32, &length, .little);
        if (len > process.pipe.options.frame_max) return error.Unreadable;
        const frame = try process.pipe.arena.alloc(u8, len);
        try process.bytes(frame);
        return frame;
    }

    fn bytes(process: *Process, buffer: []u8) !void {
        var read: usize = 0;
        var polls: u32 = 0;
        while (read < buffer.len) {
            var fds = [_]std.posix.pollfd{.{
                .fd = process.answers,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            const ready = try std.posix.poll(&fds, 1000 / polls_per_s);
            if (ready == 0) {
                polls += 1;
                if (polls < answer_limit_s * polls_per_s) continue;
                process.kill();
                return error.Late;
            }
            const count = try std.posix.read(process.answers, buffer[read..]);
            if (count == 0) return process.gone();
            read += count;
        }
    }

    fn why(process: *Process, err: anyerror) []const u8 {
        const arena = process.pipe.arena;
        return switch (err) {
            error.Ended => print(arena, "the process ended{s}", .{process.log_last()}),
            error.Late => print(arena, "nothing came in {d} s, and the process was killed", .{
                answer_limit_s,
            }),
            error.Unreadable => "what it wrote is not a RESULT of the CALL it was sent",
            error.Broken => print(arena, "it finished the CALL with what is not an answer: {s}", .{
                process.served.?.broken[0].?,
            }),
            error.ReadyFraming => "its READY is not framed as the socket's frames are: a " ++
                "length, a checksum, 48 bytes",
            error.ReadyProcess => "its READY does not name the process id it was started with " ++
                "(FRAMEWORK_PROCESS)",
            else => @errorName(err),
        };
    }

    fn log_last(process: *Process) []const u8 {
        return log_last_of(process.pipe.arena, process.log);
    }

    fn kill(process: *Process) void {
        process.ended = true;
        if (process.reaped) return;
        process.reaped = true;
        if (process.served) |served| return served.kill();
        if (process.child.stdin) |stdin| stdin.close();
        process.child.stdin = null;
        std.posix.close(process.answers);
        std.posix.kill(-process.child.id, std.posix.SIG.KILL) catch {};
        _ = std.posix.waitpid(process.child.id, 0);
    }

    /// Its input ends, and it ends with 0. Null, or how it ended instead.
    fn end(process: *Process) !?[]const u8 {
        const arena = process.pipe.arena;
        if (process.ended) {
            process.kill();
            return null;
        }
        if (process.served) |served| {
            process.reaped = true;
            process.ended = true;
            const words = served.end() orelse return null;
            return print(arena, "{s}{s}", .{ words, process.log_last() });
        }
        process.reaped = true;
        process.child.stdin.?.close();
        process.child.stdin = null;
        defer std.posix.close(process.answers);

        const pid = process.child.id;
        var polls: u32 = 0;
        while (polls < answer_limit_s * polls_per_s) : (polls += 1) {
            const waited = std.posix.waitpid(pid, std.posix.W.NOHANG);
            if (waited.pid == pid) {
                std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
                process.ended = true;
                if (std.posix.W.IFEXITED(waited.status) and
                    std.posix.W.EXITSTATUS(waited.status) == 0) return null;
                return print(arena, "when its input ended the process did not end with 0{s}", .{
                    process.log_last(),
                });
            }
            std.time.sleep(std.time.ns_per_s / polls_per_s);
        }
        std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
        _ = std.posix.waitpid(pid, 0);
        process.ended = true;
        return print(arena, "the process was still there {d} s after its input ended", .{
            answer_limit_s,
        });
    }
};

/// `[tag][request id: u64 BE][name_len: u16 BE][name]`: a CALL up to its args.
/// `frame` with 1 to 8 bytes after it that no field of it counts.
/// The shared tests' seed: the kit's own, and the same in every run, so
/// that the answers can be kept. Another seed is other requests, and the
/// kept answers are then written again and read again by a person.
const behaviour_seed = 0x6b69_7473;
/// Enough that each action any request may be of is asked several times
/// (asserted: at least once), and few enough that a person reads them all.
const behaviour_requests = 64;
const kept_answers = "answers.txt";
const kept_project = "project.txt";
const kept_project_without = "project_without_leave_behind.txt";

/// What is compared of a project file: all but the digest it ends with,
/// which is of the manifest too. The manifest names the app's files, which
/// end differently in each language.
fn tree_text(project: []const u8) []const u8 {
    const digest = "pub const build_digest: u128 = ";
    const end = std.mem.lastIndexOf(u8, project, digest) orelse project.len;
    return project[0..end];
}

/// Whether a run that keeps (`Options.keep_write`) writes this file too.
const KeptWrite = enum { keep, compare };

/// Whether a failure is kept with its class.
const FailureKept = enum { said, unsaid };

/// One answer as the kit keeps it: a line of text, each byte that is not
/// a printable character written `\xNN`, and a backslash doubled.
fn answer_text(
    text: *std.ArrayList(u8),
    which: []const u8,
    answer: []const u8,
    class: FailureKept,
) !void {
    try text.writer().print("  {s}: ", .{which});
    if (answer.len >= 2 and answer[0] == flag_failure) {
        switch (class) {
            .said => try text.writer().print("failed, class {d}\n", .{answer[1]}),
            .unsaid => try text.appendSlice("failed\n"),
        }
        return;
    }
    for (answer) |byte| {
        if (byte == '\\') {
            try text.appendSlice("\\\\");
        } else if (byte >= 0x20 and byte < 0x7f) {
            try text.append(byte);
        } else {
            try text.writer().print("\\x{x:0>2}", .{byte});
        }
    }
    try text.append('\n');
}

/// Where two texts first differ: the line's number, the byte in it, and
/// some of each from there. Null when they are the same.
fn line_differs(a: []const u8, b: []const u8) ?struct {
    number: u32,
    at: usize,
    a: []const u8,
    b: []const u8,
} {
    if (std.mem.eql(u8, a, b)) return null;
    var a_lines = std.mem.splitScalar(u8, a, '\n');
    var b_lines = std.mem.splitScalar(u8, b, '\n');
    var number: u32 = 0;
    while (true) {
        number += 1;
        const a_line = a_lines.next();
        const b_line = b_lines.next();
        if (a_line == null and b_line == null) unreachable;
        const one = a_line orelse "(nothing)";
        const other = b_line orelse "(nothing)";
        if (a_line != null and b_line != null and std.mem.eql(u8, one, other)) continue;
        const at = std.mem.indexOfDiff(u8, one, other) orelse 0;
        return .{
            .number = number,
            .at = at,
            .a = one[at..@min(one.len, at + differs_shown_max)],
            .b = other[at..@min(other.len, at + differs_shown_max)],
        };
    }
}

/// How much of each text a difference shows: a line of a report.
const differs_shown_max = 48;

test "kit: an answer is kept as text, and a difference names its line" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    var text = std.ArrayList(u8).init(arena_state.allocator());
    try answer_text(&text, "first", "\x00ok\\<p>\xff", .unsaid);
    try answer_text(&text, "second", &.{ flag_failure, 2, 'w', 'h', 'y' }, .said);
    try answer_text(&text, "second", &.{ flag_failure, 2, 'w', 'h', 'y' }, .unsaid);
    try std.testing.expectEqualStrings(
        "  first: \\x00ok\\\\<p>\\xff\n  second: failed, class 2\n" ++
            "  second: failed\n",
        text.items,
    );

    try std.testing.expect(line_differs("a\nb\n", "a\nb\n") == null);
    const differs = line_differs("a\nbcd\n", "a\nbxd\n").?;
    try std.testing.expectEqual(2, differs.number);
    try std.testing.expectEqual(1, differs.at);
    try std.testing.expectEqualStrings("cd", differs.a);
    try std.testing.expectEqualStrings("xd", differs.b);
    // One that ends early differs where it ends.
    try std.testing.expectEqual(3, line_differs("a\nb", "a\nb\nc").?.number);
}

fn more(arena: std.mem.Allocator, frame: []const u8, prng: *stdx.PRNG) ![]u8 {
    const longer = try arena.alloc(u8, frame.len + 1 + prng.int_inclusive(u8, 7));
    stdx.copy_disjoint(.inexact, u8, longer, frame);
    prng.fill(longer[frame.len..]);
    return longer;
}

/// `[tag][request id: 8][name's length: 2][name]`.
fn call_header_size(name: []const u8) usize {
    return 1 + 8 + 2 + name.len;
}

fn call_header(frame: *std.ArrayList(u8), name: []const u8) !void {
    try frame.append(tag_call);
    try frame.writer().writeInt(u64, request_id, .big);
    try sized(frame, name);
}

/// `[len: u16 BE][bytes]`.
fn sized(frame: *std.ArrayList(u8), given: []const u8) !void {
    try frame.writer().writeInt(u16, @intCast(given.len), .big);
    try frame.appendSlice(given);
}

/// A text no other request has: letters that are no hex digit, so that it
/// is never part of an id.
/// The longest run of `letter` in `bytes`.
fn run_longest(bytes: []const u8, letter: u8) usize {
    var longest: usize = 0;
    var length: usize = 0;
    for (bytes) |byte| {
        length = if (byte == letter) length + 1 else 0;
        longest = @max(longest, length);
    }
    return longest;
}

fn mark_make(
    arena: std.mem.Allocator,
    prng: *stdx.PRNG,
    marks: *std.ArrayList([]const u8),
) ![]const u8 {
    const letters = "ghijklmnopqrstuvwxyz";
    const mark = try arena.alloc(u8, 16);
    for (mark) |*letter| letter.* = letters[prng.index(letters)];
    try marks.append(mark);
    return mark;
}

/// CRC-32 over each operation, in the order of its number: the number
/// (u16 BE), the name's length (u8), the name.
fn registry_checksum(registry: *const std.json.ArrayHashMap(u16)) u32 {
    var crc = std.hash.Crc32.init();
    var last: ?u16 = null;
    for (0..registry.map.count()) |_| {
        var next: ?usize = null;
        for (registry.map.values(), 0..) |value, index| {
            if (last != null and value <= last.?) continue;
            if (next == null or value < registry.map.values()[next.?]) next = index;
        }
        const name = registry.map.keys()[next.?];
        const value = registry.map.values()[next.?];
        var value_bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &value_bytes, value, .big);
        crc.update(&value_bytes);
        crc.update(&.{@intCast(name.len)});
        crc.update(name);
        last = value;
    }
    return crc.final();
}

fn json_file(comptime T: type, arena: std.mem.Allocator, path: []const u8) !T {
    const text = try std.fs.cwd().readFileAlloc(arena, path, forms.file_size_max);
    const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
    return std.json.parseFromSliceLeaky(T, arena, text, options) catch |err| {
        std.debug.panic("kit: {s}: {s}", .{ path, @errorName(err) });
    };
}

/// The second CALL of a request whose first answer, `first`, goes on to
/// one: made of that answer's operation, id and data, and the rows the
/// question gives its prefetch.
fn second_call(arena: std.mem.Allocator, question: *const Question, first: []const u8) ![]u8 {
    assert(first.len > 0);
    assert(first[0] == flag_success);
    // [flag][operation u16][id 16][body_len u16][body]...
    if (first.len < 1 + 2 + 16 + 2) return error.Unreadable;
    const body_len = std.mem.readInt(u16, first[19..21], .big);
    if (first.len < 21 + body_len) return error.Unreadable;
    var second = std.ArrayList(u8).init(arena);
    try call_header(&second, "handle_render");
    try second.appendSlice(&question.context);
    try second.appendSlice(first[1..19]);
    try second.writer().writeInt(u16, 0, .big); // No route section.
    try second.writer().writeInt(u16, 0, .big); // No parameters.
    try sized(&second, first[21..][0..body_len]);
    try second.writer().writeInt(u16, 0, .big); // No packed files.
    try second.appendSlice(question.rows);
    return second.items;
}

/// A folder's plain files and folders copied; a link is refused.
fn tree_copy(arena: std.mem.Allocator, from: []const u8, to: []const u8) !void {
    var source = try std.fs.cwd().openDir(from, .{ .iterate = true });
    defer source.close();

    try std.fs.cwd().makePath(to);
    var target = try std.fs.cwd().openDir(to, .{});
    defer target.close();

    var walker = try source.walk(arena);
    while (try walker.next()) |entry| {
        switch (entry.kind) {
            .directory => try target.makePath(entry.path),
            .file => try source.copyFile(entry.path, target, entry.path, .{}),
            else => return error.NotAPlainFile,
        }
    }
}

/// What a command wrote, for the words of a failure: its first line that
/// holds `error` and the two after it, which is where a compiler, the
/// build's scanner and a stack say what went wrong; without such a line,
/// its last line that holds words. The last line alone can be the caret
/// under a line of code, which says nothing.
fn log_last_of(arena: std.mem.Allocator, log: []const u8) []const u8 {
    const all = std.fs.cwd().readFileAlloc(arena, log, 1024 * 1024) catch return "";
    return log_words(arena, all);
}

const log_line_shown_max = 160;
const log_lines_shown_max = 3;

fn log_words(arena: std.mem.Allocator, all: []const u8) []const u8 {
    var shown: [log_lines_shown_max][]const u8 = undefined;
    var shown_count: usize = 0;
    var last: []const u8 = "";
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |whole| {
        const line = std.mem.trim(u8, whole, " \t\r");
        if (std.mem.indexOfNone(u8, line, " ^~|") == null) continue;
        last = line;
        if (shown_count == 0 and std.ascii.indexOfIgnoreCase(line, "error") == null) continue;
        if (shown_count == shown.len) continue;
        shown[shown_count] = line[0..@min(line.len, log_line_shown_max)];
        shown_count += 1;
    }
    if (last.len == 0) return "; it wrote nothing";
    if (shown_count == 0) {
        return print(arena, "; it wrote last: {s}", .{last[0..@min(last.len, log_line_shown_max)]});
    }
    const joined = std.mem.join(arena, " / ", shown[0..shown_count]) catch @panic("out of memory");
    return print(arena, "; it wrote: {s}", .{joined});
}

test "kit: a failed command's words are its first error and what follows, never a caret" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    try std.testing.expectEqualStrings("; it wrote nothing", log_words(arena, " \n\t\n"));
    try std.testing.expectEqualStrings("; it wrote nothing", log_words(arena, "    ^\n"));
    try std.testing.expectEqualStrings(
        "; it wrote last: two",
        log_words(arena, "one\ntwo\n      ^~~\n\n"),
    );
    try std.testing.expectEqualStrings(
        "; it wrote: error: FileNotFound / a.zig:7:17: 0x1 in scan (scanner) / try open();",
        log_words(arena, "OK: 3\nerror: FileNotFound\na.zig:7:17: 0x1 in scan (scanner)\n" ++
            "    try open();\n                ^\nb.zig:9:5: 0x2 in main (scanner)\n    ^\n"),
    );
    try std.testing.expectEqualStrings(
        "; it wrote: Error: no such module / at load",
        log_words(arena, "starting\nError: no such module\n\n  at load\n"),
    );
}

fn print(arena: std.mem.Allocator, comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(arena, format, args) catch @panic("out of memory");
}

test "kit: the registry's checksum is the one a READY of the app's operations carries" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const registry = try std.json.parseFromSliceLeaky(
        std.json.ArrayHashMap(u16),
        arena_state.allocator(),
        "{\"sign_in\": 3, \"root\": 0, \"add_note\": 2, \"get_item\": 1}",
        .{},
    );
    // As the TypeScript adapter's READY said it for these four.
    try std.testing.expectEqual(@as(u32, 0x46ef960e), registry_checksum(&registry));
}
