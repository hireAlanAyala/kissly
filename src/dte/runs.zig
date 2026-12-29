//! Which of a project's crons and workers a server runs.
//!
//! A site runs all of them. A database that was put back as a trial
//! (`restore --as=trial`, `storage_packs.zig`) runs none, but the ones its
//! start names (`start --run=`, `start_runs.zig`), for that start only:
//! only a worker reaches the outside (an action is refused the clock,
//! `fetch` and the timers while it runs), so a trial that runs no worker
//! charges no card and sends no mail, with whatever keys it was given.
//!
//! The answer is given to the server once, before its first tick
//! (`Server.Workers.runs_set`), and does not change while it lives: there
//! is no moment between "not run" and "run" with work in flight. A server
//! begins as one that runs nothing (`nothing`), and runs everything only
//! when it was told so. So what is forgotten, or fails on the way, falls
//! on the side of not sending.
//!
//! What "not run" is:
//!
//! - a cron is off in the schedule (`cron.Schedule.off`): never due, and
//!   so never failed, never backed off, with no slot and no record;
//! - a worker that an action asks for is recorded as on a site, and its
//!   run is ended in the next tick in place of its CALL: `no_answer`, with
//!   the truth in the reason (`reason_not_run`). Its failure action runs,
//!   as an action in a request process, and resolves the dispatch. Nothing
//!   is kept to be sent later (`Server.Workers.not_run_end`).
//!
//! `docs/internal/decision-database.md`, "A trial runs nothing".

const std = @import("std");
const assert = std.debug.assert;

const project_shapes = @import("project.zig");

/// What the failure action of a worker that was not run is told, as its
/// `reason`, beside `ended: "no_answer"`: the word every failure action
/// knows, and why in words.
pub const reason_not_run = "not run: this database is a trial, and its start did not name " ++
    "this worker";

pub fn RunsType(comptime Operation: type) type {
    return struct {
        const Runs = @This();

        /// Every operation of the project.
        pub const operations: []const Operation = operations: {
            @setEvalBranchQuota(project_shapes.branches_max);
            break :operations std.enums.values(Operation);
        };

        /// The places of a table that an operation's value is the index
        /// of: one more than the greatest value, and not how many there
        /// are. A project that deleted an action keeps the values of the
        /// others, and so has a gap.
        pub const operations_count = count: {
            @setEvalBranchQuota(project_shapes.branches_max);
            var count: usize = 0;
            for (operations) |operation| count = @max(count, @intFromEnum(operation) + 1);
            assert(count >= operations.len);
            break :count count;
        };

        /// False: a site, or development data. Every cron and worker
        /// runs, and `named` is empty.
        trial: bool,
        /// Of a trial: the crons and workers this start runs, each by its
        /// operation's value. Only crons and workers (the start's check).
        named: [operations_count]bool,

        /// What a server is until it is told: a trial whose start named
        /// none.
        pub const nothing: Runs = .{ .trial = true, .named = @splat(false) };
        /// A site.
        pub const everything: Runs = .{ .trial = false, .named = @splat(false) };

        /// Whether this server runs the cron or worker `operation`.
        pub fn has(runs: *const Runs, operation: Operation) bool {
            if (!runs.trial) return true;
            return runs.named[@intFromEnum(operation)];
        }

        /// One more that a trial's start names.
        pub fn name(runs: *Runs, operation: Operation) void {
            assert(runs.trial);
            assert(!runs.named[@intFromEnum(operation)]);
            runs.named[@intFromEnum(operation)] = true;
        }

        pub fn invariants(runs: *const Runs) void {
            if (runs.trial) return;
            for (runs.named) |named| assert(!named);
        }

        /// The server's own of it: what it runs, and how many workers it
        /// did not run since it started, for its log.
        pub const State = struct {
            runs: Runs = nothing,
            /// `runs` was given (`Server.Workers.runs_set`): once.
            given: bool = false,
            /// Dispatches ended because their worker is not run, by the
            /// worker, since the start. Saturating: they are for a line
            /// of the log.
            not_run: [operations_count]u32 = @splat(0),
            not_run_total: u64 = 0,
            /// `not_run_total` when it was last said: the line is silent
            /// while it does not move.
            not_run_said: u64 = 0,
        };
    };
}

const testing = std.testing;

test "runs: a site runs every one, a trial the ones named, a server not told none" {
    const Operation = enum(u8) { root = 0, pay = 1, charge = 2, purge = 3 };
    const Runs = RunsType(Operation);

    const site = Runs.everything;
    site.invariants();
    try testing.expect(site.has(.charge));
    try testing.expect(site.has(.purge));

    var trial = Runs.nothing;
    try testing.expect(!trial.has(.charge));
    try testing.expect(!trial.has(.purge));
    trial.name(.purge);
    try testing.expect(!trial.has(.charge));
    try testing.expect(trial.has(.purge));
    trial.invariants();

    const state: Runs.State = .{};
    try testing.expect(!state.given);
    try testing.expect(state.runs.trial);
    try testing.expect(!state.runs.has(.charge));
}

test "runs: an action was deleted, and the others kept their values" {
    const Operation = enum(u16) { root = 0, pay = 3, charge = 900 };
    const Runs = RunsType(Operation);
    try testing.expectEqual(@as(usize, 3), Runs.operations.len);
    try testing.expectEqual(@as(usize, 901), Runs.operations_count);

    var trial = Runs.nothing;
    trial.name(.charge);
    try testing.expect(trial.has(.charge));
    try testing.expect(!trial.has(.pay));
    trial.invariants();
}
