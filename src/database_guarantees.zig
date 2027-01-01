//! What the framework promises about its database, and what proves each
//! promise: one list, for whoever changes the framework, whoever writes
//! an adapter for another database, and whoever builds on it.
//!
//! There are 35 promises (`docs/internal/decision-database-adapter.md`
//! says what each asks of another database). A promise is several things
//! that must each be true, its claims: "a save goes in whole" after a
//! write that fails is one, after a kill another. A claim holds when it
//! has a test of the mistake, a test of correct code beside it, and a
//! break: an edit of the framework's own code that the first test must
//! catch. That is worked out here (`Claim.state`) and never written
//! down, so nobody can say that something holds.
//!
//! What a claim has not yet is said in `missing`, in the words of
//! somebody who builds on the framework: what happens, and what to do
//! until then. Where it can be, `today` names a test that asserts what
//! happens today, though it is wrong: whoever repairs it breaks that
//! test, and must change this list.
//!
//! What holds the list to the code:
//!
//! - here, when it is compiled: all 35, in order, the nine of the floor
//!   the ones ruled, each claim either held or with its `missing`;
//! - `zig build tidy`: each test named is in its file once, and so is
//!   the text of each break;
//! - a test below: `docs/internal/database-guarantees.md` is what
//!   `page_write` writes (`zig build scripts -- guarantees --page`);
//! - `zig build scripts -- guarantees` (`scripts/guarantees.zig`): each
//!   break is made in a copy of the tree, and its test must fail by its
//!   own check. Before a release and at night: it is too slow for a
//!   commit.
//!
//! To change it: a test that is renamed is renamed here; code a break
//! edits that changes gets another `text`; a promise that becomes true
//! gets its tests and a break, and loses its `missing`.

const std = @import("std");
const assert = std.debug.assert;

/// A test, by the file it is in and its name. In a `.ts` file, the name
/// of a `check(...)`.
pub const Test = struct {
    file: []const u8,
    name: []const u8,
};

/// An edit that makes the framework break its promise.
pub const Break = struct {
    file: []const u8,
    /// In `file` once.
    text: []const u8,
    /// What stands in its place. It must compile.
    wrong: []const u8,
    /// One of the claim's `mistakes`: it must fail on the edited code.
    fails: Test,
};

/// Why a claim is not held.
pub const Missing = struct {
    kind: enum {
        /// It is not true today.
        not_so,
        /// It is true as far as the code can be read, and not all of
        /// what would prove it is here.
        not_proved,
    },
    /// What happens today, and to whom.
    happens: []const u8,
    /// What somebody who builds on the framework does until then.
    meanwhile: []const u8,
    /// What it waits for.
    waits: []const u8,
    /// Tests that assert what happens today.
    today: []const Test = &.{},
};

pub const State = enum { held, part, open };

pub const Claim = struct {
    says: []const u8,
    /// Tests of the mistake: what must not happen, made to happen.
    mistakes: []const Test = &.{},
    /// Tests of correct code beside it, which must go on working. One
    /// test may be both.
    correct: []const Test = &.{},
    breaks: []const Break = &.{},
    missing: ?Missing = null,

    pub fn state(claim: *const Claim) State {
        const proofs = [_]usize{ claim.mistakes.len, claim.correct.len, claim.breaks.len };
        if (claim.missing == null) {
            for (proofs) |count| assert(count > 0);
            return .held;
        }
        for (proofs) |count| if (count > 0) return .part;
        return .open;
    }
};

pub const Guarantee = struct {
    number: u8,
    /// Without it nobody can write a correct application, so no
    /// database's adapter may skip it, and one that is not held stops
    /// the release to somebody else's computer.
    floor: bool = false,
    title: []const u8,
    claims: []const Claim,

    pub fn state(guarantee: *const Guarantee) State {
        var held: usize = 0;
        var open: usize = 0;
        for (guarantee.claims) |*claim| switch (claim.state()) {
            .held => held += 1,
            .part => {},
            .open => open += 1,
        };
        if (held == guarantee.claims.len) return .held;
        return if (open == guarantee.claims.len) .open else .part;
    }
};

const guarantees_count = 35;
/// Ruled by the owner, 2026-12-27.
const floor = [_]u8{ 1, 3, 4, 5, 8, 10, 18, 20, 25 };

comptime {
    @setEvalBranchQuota(200_000);
    assert(guarantees.len == guarantees_count);
    for (&guarantees, 1..) |*guarantee, number| {
        assert(guarantee.number == number);
        assert(guarantee.title.len > 0);
        assert(guarantee.floor == (std.mem.indexOfScalar(u8, &floor, number) != null));
        assert(guarantee.claims.len > 0);
        for (guarantee.claims) |*claim| claim_check(claim, number);
    }
}

/// Says which claim, since an assertion in a list this long does not.
fn claim_check(comptime claim: *const Claim, comptime number: u8) void {
    const where = std.fmt.comptimePrint("guarantee {d}, \"{s}\": ", .{ number, claim.says });
    if (claim.says.len == 0) @compileError(where ++ "says nothing");
    for (claim.breaks) |*edit| {
        if (edit.text.len == 0) @compileError(where ++ "a break of no text");
        if (std.mem.eql(u8, edit.text, edit.wrong)) {
            @compileError(where ++ "a break that changes nothing");
        }
        const named = for (claim.mistakes) |mistake| {
            if (std.mem.eql(u8, mistake.name, edit.fails.name)) break true;
        } else false;
        if (!named) @compileError(where ++ "a break's test is not one of its mistakes");
    }
    if (claim.missing) |missing| {
        for ([_][]const u8{ missing.happens, missing.meanwhile, missing.waits }) |words| {
            if (words.len == 0) @compileError(where ++ "what is missing is not said");
        }
        return;
    }
    if (claim.mistakes.len == 0) @compileError(where ++ "no test of the mistake: say `missing`");
    if (claim.correct.len == 0) @compileError(where ++ "no test of correct code: say `missing`");
    if (claim.breaks.len == 0) @compileError(where ++ "no break: say `missing`");
}

// =====================================================================
// The files
// =====================================================================

/// What a COMMIT refused for anything but a full disk does in
/// `Storage.commit_or_full`, and the server that goes on instead.
const commit_refused_stops =
    "std.debug.panic(\"sqlite3_exec failed: {s}\", .{c.sqlite3_errmsg(self.db)});\n" ++
    "            }\n            assert(!self.in_transaction());";
const commit_refused_ignored = "}";

const sim_failures = "src/sim_sidecar_failures.zig";
const sim_answers = "src/sim_sidecar_answers.zig";
const sim_cron = "src/sim_sidecar_cron.zig";
const sim_sessions = "src/sim_sidecar_sessions.zig";
const sim_turn = "src/sim_sidecar_concurrency.zig";
const sim_time = "src/sim_sidecar_mutation_time.zig";
const sim_native = "src/sim_sidecar_native.zig";
const sim_values = "src/sim_sidecar_sql_values.zig";
const sim_streams = "src/sim_sidecar_streams.zig";
const sim_workers = "src/sim_sidecar_workers.zig";
const sim_saves = "src/sim_sidecar_saves.zig";
const sim_guarantees = "src/sim_sidecar_guarantees.zig";
const unit_guarantees = "src/database_guarantees_test.zig";
const server_data = "src/integration_tests_data.zig";
const server_saves = "src/integration_tests_saves.zig";
const server_room = "src/integration_tests_room.zig";
const server_starts = "src/integration_tests.zig";
const project_migrations = "src/project_tests_migrations.zig";
const project_check = "src/project_tests_check.zig";
const project_numbers = "src/project_tests_whole_numbers.zig";
const storage = "src/dte/storage.zig";
const authorizer = "src/dte/authorizer_test.zig";
const migrations = "src/dte/migrations_test.zig";
const statement_cache = "src/dte/statement_cache_test.zig";
const database_lock = "src/dte/database_lock.zig";
const worker_dispatch = "src/dte/worker_dispatch.zig";
const build_handles = "src/annotation_handle_checks_test.zig";
const build_database_use = "src/annotation_database_use_test.zig";
const build_workers = "src/annotation_scanner_worker_test.zig";
const build_queries = "src/annotation_queries_test.zig";
const build_queries_inner = "src/annotation_queries.zig";
const build_limits = "src/annotation_query_limit.zig";
const build_tables = "src/annotation_migrations_test.zig";
const check_before = "src/check_before.zig";
const package_rows = "packages/ts/test/rows_test.ts";

// =====================================================================
// The list
// =====================================================================

pub const guarantees = [_]Guarantee{
    .{
        .number = 1,
        .floor = true,
        .title = "One server for one database, by any name",
        .claims = &.{
            .{
                .says = "While a server runs, a second one started on the same database is " ++
                    "refused. One that was killed leaves the database free.",
                .mistakes = &.{
                    .{
                        .file = database_lock,
                        .name = "database lock: held until its descriptor is closed, and not " ++
                            "inherited",
                    },
                    .{
                        .file = project_migrations,
                        .name = "scaffolded project: one server per database, and one killed " ++
                            "leaves it free",
                    },
                },
                .correct = &.{
                    .{
                        .file = database_lock,
                        .name = "database lock: a start waits for the lock of a server that is " ++
                            "ending",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/database_lock.zig",
                        .text = "posix.LOCK.EX | posix.LOCK.NB",
                        .wrong = "posix.LOCK.SH | posix.LOCK.NB",
                        .fails = .{
                            .file = database_lock,
                            .name = "database lock: held until its descriptor is closed, and " ++
                                "not inherited",
                        },
                    },
                },
            },
            .{
                .says = "A program the server starts does not hold the database after the " ++
                    "server is gone.",
                .mistakes = &.{
                    .{
                        .file = database_lock,
                        .name = "database lock: held until its descriptor is closed, and not " ++
                            "inherited",
                    },
                    .{
                        .file = server_starts,
                        .name = "start: a process the server starts has none of its " ++
                            "descriptors, and dies with it",
                    },
                },
                .correct = &.{
                    .{
                        .file = database_lock,
                        .name = "database lock: a start waits for the lock of a server that is " ++
                            "ending",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/database_lock.zig",
                        .text = ".CREAT = file == .create, .CLOEXEC = true",
                        .wrong = ".CREAT = file == .create, .CLOEXEC = false",
                        .fails = .{
                            .file = database_lock,
                            .name = "database lock: held until its descriptor is closed, and " ++
                                "not inherited",
                        },
                    },
                },
            },
            .{
                .says = "A second server that reaches the database by another name, a link to " ++
                    "its file or its folder or the folder mounted twice, is refused too.",
                .mistakes = &.{
                    .{
                        .file = server_data,
                        .name = "start: one server on a database, by whatever name it is reached",
                    },
                    .{
                        .file = database_lock,
                        .name = "database lock: another name of the file is refused, with a " ++
                            "server on it or not",
                    },
                },
                .correct = &.{
                    .{
                        .file = database_lock,
                        .name = "database lock: a start waits for the lock of a server that is " ++
                            "ending",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/database_lock.zig",
                        .text = "if (held.nlink > 1) return error.DatabaseLinked;",
                        .wrong = "if (held.nlink > 2) return error.DatabaseLinked;",
                        .fails = .{
                            .file = database_lock,
                            .name = "database lock: another name of the file is refused, with " ++
                                "a server on it or not",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 2,
        .title = "No other program writes to the database",
        .claims = &.{
            .{
                .says = "Another program's write is refused while a server runs.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "A write by another program, the `sqlite3` tool or a script, " ++
                        "goes in. An action that is running can then save over it, because the " ++
                        "server reads and saves as if it were alone.",
                    .meanwhile = "Stop the server before you change its database with anything " ++
                        "else. Reading it is safe.",
                    .waits = "a design: it is not decided how another program is refused",
                    .today = &.{
                        .{
                            .file = storage,
                            .name = "commits: data_version marks every table when another " ++
                                "connection commits",
                        },
                    },
                },
            },
            .{
                .says = "When another program has written, every live page is made again, so " ++
                    "none stays stale.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "commits: data_version marks every table when another " ++
                            "connection commits",
                    },
                    .{
                        .file = storage,
                        .name = "commits: data_version that cannot be read marks every table, " ++
                            "logged as it starts and ends",
                    },
                },
                .correct = &.{
                    .{
                        .file = storage,
                        .name = "commits: marked after COMMIT only; a rollback, or a death at " ++
                            "COMMIT, marks nothing",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (version != self.data_version) {",
                        .wrong = "if (false and version != self.data_version) {",
                        .fails = .{
                            .file = storage,
                            .name = "commits: data_version marks every table when another " ++
                                "connection commits",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 3,
        .floor = true,
        .title = "A save goes in whole or not at all",
        .claims = &.{
            .{
                .says = "When one write of an action fails, none of its writes is kept: a " ++
                    "request, an action a worker named, a cron.",
                .mistakes = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a request whose write breaks a CHECK: nothing " ++
                            "applied, the constraint named",
                    },
                    .{
                        .file = sim_answers,
                        .name = "sidecar: a write that fails rolls the request back and fails " ++
                            "it",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a named operation whose write breaks a CHECK: " ++
                            "nothing applied, named",
                    },
                    .{
                        .file = sim_cron,
                        .name = "cron: a run whose write breaks a CHECK applies nothing, its " ++
                            "record names the constraint",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_answers,
                        .name = "handle answer: writes of more than 64 KiB commit whole",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.rollback_batch();",
                        .wrong = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.commit_batch();",
                        .fails = .{
                            .file = sim_answers,
                            .name = "sidecar: a write that fails rolls the request back and " ++
                                "fails it",
                        },
                    },
                },
            },
            .{
                .says = "A server killed between two writes of one save leaves neither.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a process killed between two writes of a save " ++
                            "leaves neither",
                    },
                },
                .correct = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a save that was committed is there when its " ++
                            "process is killed",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "exec(self.db, \"BEGIN;\");",
                        .wrong = "exec(self.db, \"\");",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a process killed between two writes of a save " ++
                                "leaves neither",
                        },
                    },
                },
            },
            .{
                .says = "A sign-in, a sign-out or a revoke goes in with the action's writes, " ++
                    "or not at all.",
                .mistakes = &.{
                    .{
                        .file = sim_sessions,
                        .name = "sessions: a revoke whose transaction fails revokes nobody",
                    },
                    .{
                        .file = sim_sessions,
                        .name = "sessions: a write that fails sets no session; a new visitor " ++
                            "still gets its cookie",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_sessions,
                        .name = "sessions: a revoke ends the user's cookies; the next request " ++
                            "names nobody, rewritten",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.rollback_batch();",
                        .wrong = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.commit_batch();",
                        .fails = .{
                            .file = sim_sessions,
                            .name = "sessions: a revoke whose transaction fails revokes nobody",
                        },
                    },
                },
            },
            .{
                .says = "A worker an action asks for is started when its save went in, and " ++
                    "never when it did not.",
                .mistakes = &.{
                    .{
                        .file = sim_workers,
                        .name = "worker: a handle that fails dispatches nothing, whatever its " ++
                            "RESULT carries",
                    },
                    .{
                        .file = sim_workers,
                        .name = "worker: a marker the database refuses fails the request, and " ++
                            "nothing is dispatched",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_workers,
                        .name = "worker: the operation a run names reads the rows as they are, " ++
                            "and its entry resolves it",
                    },
                },
                .missing = .{
                    .kind = .not_proved,
                    .happens = "After a kill, which workers were asked for is read from the " ++
                        "server's own log, a file beside the database, and the tests of that " ++
                        "go when the log does. A database put back without that file has " ++
                        "forgotten its unfinished workers.",
                    .meanwhile = "Copy a database and put it back with every file beside it, " ++
                        "with the server stopped.",
                    .waits = "the workers' rows in the database itself, which replace the log",
                },
            },
            .{
                .says = "The time of the last save goes in with it, so that after a restart a " ++
                    "new save's time is still later than every one before.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "After a restart the time of the last save is read from the " ++
                        "server's own log. A database without its log, on a machine whose " ++
                        "clock was set back, can give a save a time before an older one's.",
                    .meanwhile = "Keep the files beside the database with it, and leave the " ++
                        "clock to the machine.",
                    .waits = "the time as a row of the database, when the log is removed",
                    .today = &.{
                        .{
                            .file = sim_time,
                            .name = "mutation time: after a restart the first write's is after " ++
                                "every one the log holds",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 4,
        .floor = true,
        .title = "\"Saved\" is said only when it is, and \"nothing was changed\" only when " ++
            "nothing was",
        .claims = &.{
            .{
                .says = "When the database refuses to finish a request's save, and not for " ++
                    "want of room, the server stops. The visitor's connection closes with " ++
                    "no answer: never \"saved\", " ++
                    "and never \"nothing was changed\", which nobody knows then.",
                .mistakes = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a request whose COMMIT returns an error is not " ++
                            "answered, and the server stops",
                    },
                    .{
                        .file = server_saves,
                        .name = "saves: a COMMIT the disk refuses is never answered, and the " ++
                            "next start has what was saved",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a request whose COMMIT succeeds is answered",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = commit_refused_stops,
                        .wrong = commit_refused_ignored,
                        .fails = .{
                            .file = sim_guarantees,
                            .name = "guarantees: a request whose COMMIT returns an error is " ++
                                "not answered, and the server stops",
                        },
                    },
                },
            },
            .{
                .says = "The same for the action a worker's run ends with: the server stops, " ++
                    "and the run is not taken as done.",
                .mistakes = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: an action a worker's run named whose COMMIT " ++
                            "returns an error stops the server",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: an action a worker's run named whose COMMIT " ++
                            "succeeds is resolved",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = commit_refused_stops,
                        .wrong = commit_refused_ignored,
                        .fails = .{
                            .file = sim_guarantees,
                            .name = "guarantees: an action a worker's run named whose COMMIT " ++
                                "returns an error stops the server",
                        },
                    },
                },
            },
            .{
                .says = "The same for a cron's run: the server stops, and the run is not taken " ++
                    "as done.",
                .mistakes = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a cron's run whose COMMIT returns an error stops " ++
                            "the server",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a cron's run whose COMMIT succeeds is saved",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = commit_refused_stops,
                        .wrong = commit_refused_ignored,
                        .fails = .{
                            .file = sim_guarantees,
                            .name = "guarantees: a cron's run whose COMMIT returns an error " ++
                                "stops the server",
                        },
                    },
                },
            },
            .{
                .says = "When the disk has no room for a save, nothing of it is kept, the " ++
                    "answer says that nothing was changed, and the server goes on.",
                .mistakes = &.{
                    .{
                        .file = sim_saves,
                        .name = "saves: no room for a log entry or a COMMIT: nothing is " ++
                            "saved, and the site goes on",
                    },
                    .{
                        .file = server_room,
                        .name = "room: a disk that is full under the saves themselves ends " ++
                            "no server, and loses none",
                    },
                },
                .correct = &.{
                    .{
                        .file = server_room,
                        .name = "room: under 64 MB saves are refused and pages answered; at " ++
                            "128 MB they go on",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = "if (server.wal) |wal| wal.transaction_commit_failed();",
                        .wrong = "if (server.wal) |wal| wal.transaction_committed();",
                        .fails = .{
                            .file = sim_saves,
                            .name = "saves: no room for a log entry or a COMMIT: nothing " ++
                                "is saved, and the site goes on",
                        },
                    },
                },
            },
            .{
                .says = "When a write is refused, the answer says that nothing was changed, " ++
                    "and nothing was.",
                .mistakes = &.{
                    .{
                        .file = sim_answers,
                        .name = "sidecar: a write that fails rolls the request back and fails " ++
                            "it",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a request whose write breaks a CHECK: nothing " ++
                            "applied, the constraint named",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_answers,
                        .name = "handle answer: a write held to its rows: the count said " ++
                            "commits, another fails it all",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.rollback_batch();",
                        .wrong = "if (server.wal) |wal| " ++
                            "wal.transaction_rolled_back();\n            " ++
                            "server.state_machine.commit_batch();",
                        .fails = .{
                            .file = sim_answers,
                            .name = "sidecar: a write that fails rolls the request back and " ++
                                "fails it",
                        },
                    },
                },
            },
            .{
                .says = "When the save went in and its page could not be made, the answer says " ++
                    "that it was saved.",
                .mistakes = &.{
                    .{
                        .file = sim_native,
                        .name = "native page: a page over the limit of the engine's call says " ++
                            "the writes were saved",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_native,
                        .name = "native page: a mutation that changed nothing, its page over " ++
                            "the limit, has failed",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = "if (slot.native_applied) .saved_not_shown else .failed;",
                        .wrong = "if (slot.native_applied) .failed else .failed;",
                        .fails = .{
                            .file = sim_native,
                            .name = "native page: a page over the limit of the engine's call " ++
                                "says the writes were saved",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 5,
        .floor = true,
        .title = "What was saved is there after the server is killed",
        .claims = &.{
            .{
                .says = "Every save that was answered is there when the server is killed right " ++
                    "after the answer and started again.",
                .mistakes = &.{
                    .{
                        .file = server_saves,
                        .name = "saves: a server killed right after its answers has every save " ++
                            "it answered",
                    },
                },
                .correct = &.{
                    .{
                        .file = server_saves,
                        .name = "saves: a server that is not killed has every save it answered",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "const code = c.sqlite3_exec(self.db, \"COMMIT;\", " ++
                            "null, null, null);",
                        .wrong = "const code = c.sqlite3_exec(self.db, \"ROLLBACK;\", " ++
                            "null, null, null);",
                        .fails = .{
                            .file = server_saves,
                            .name = "saves: a server killed right after its answers has every " ++
                                "save it answered",
                        },
                    },
                },
            },
            .{
                .says = "SQLite's settings that this rests on are set at each start and read " ++
                    "back. A database that will not take them is refused.",
                .mistakes = &.{
                    .{
                        .file = migrations,
                        .name = "settings: one SQLite answers otherwise for is refused by its " ++
                            "name",
                    },
                    .{
                        .file = migrations,
                        .name = "settings: refused, a database that cannot have SQLite's " ++
                            "write-ahead log",
                    },
                    .{
                        .file = migrations,
                        .name = "settings: refused, a database another program reads in " ++
                            "another mode",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a new database is made from schema.sql, with " ++
                            "every migration recorded",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/migrations.zig",
                        .text = ".name = \"synchronous\",\n        .value = \"NORMAL\",",
                        .wrong = ".name = \"synchronous\",\n        .value = \"OFF\",",
                        .fails = .{
                            .file = migrations,
                            .name = "settings: one SQLite answers otherwise for is refused by " ++
                                "its name",
                        },
                    },
                },
            },
            .{
                .says = "A power cut leaves the database whole, and takes at most the last " ++
                    "seconds.",
                .missing = .{
                    .kind = .not_proved,
                    .happens = "A save is on the disk some seconds after its answer, not " ++
                        "before it. When the machine loses power, saves that were answered in " ++
                        "the last seconds can be gone. No test cuts the power.",
                    .meanwhile = "If a lost second matters, use storage that keeps what it was " ++
                        "given when the machine stops (block storage of a cloud does), and " ++
                        "take backups.",
                    .waits = "a test that throws away what was not yet on the disk",
                },
            },
        },
    },
    .{
        .number = 6,
        .title = "Saves happen one at a time, in the order of their times",
        .claims = &.{
            .{
                .says = "An action that saves reads its rows after the save before it has " ++
                    "finished, so no save is written over by one that did not see it.",
                .mistakes = &.{
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: a second mutation's rows are not read while " ++
                            "the first is in flight",
                    },
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: on two round trips the second mutation waits " ++
                            "in its slot",
                    },
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: first trips that return in reverse: the turn " ++
                            "goes in the order of the times",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: a read does not wait for a mutation in flight",
                    },
                    .{ .file = sim_turn, .name = "concurrent: two-slot mutations both succeed" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server_mutations.zig",
                        .text = "return kind == .two_trips or server.mutation_queue.count == 0;",
                        .wrong = "return true;",
                        .fails = .{
                            .file = sim_turn,
                            .name = "mutation turn: a second mutation's rows are not read " ++
                                "while the first is in flight",
                        },
                    },
                },
            },
            .{
                .says = "Each save has a later time than the one before it, also when the " ++
                    "clock is set back. Only a person can say otherwise, of a last save " ++
                    "more than an hour ahead of the clock: `start --clock-is-right`.",
                .mistakes = &.{
                    .{
                        .file = sim_time,
                        .name = "mutation time: with the clock set back every write's is after " ++
                            "the last, a read's is not",
                    },
                    .{
                        .file = sim_time,
                        .name = "mutation time: an action a worker's run submitted, and a " ++
                            "cron's run, go forward too",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_time,
                        .name = "mutation time: a mutation that does not commit leaves the " ++
                            "last one's time",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server.zig",
                        .text = ".now_us = slot.now_us,\n                        .visitor = " ++
                            "identity.visitor,",
                        .wrong = ".now_us = @divFloor(slot.now_us, 1000) * " ++
                            "1000,\n                        .visitor = identity.visitor,",
                        .fails = .{
                            .file = sim_time,
                            .name = "mutation time: with the clock set back every write's is " ++
                                "after the last, a read's is not",
                        },
                    },
                },
            },
            .{
                .says = "That holds over a restart.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "The last time is read from the server's own log at a start " ++
                        "(promise 3 says what that means).",
                    .meanwhile = "Keep the files beside the database with it.",
                    .waits = "the time as a row of the database, when the log is removed",
                    .today = &.{
                        .{
                            .file = sim_time,
                            .name = "mutation time: after a restart the first write's is after " ++
                                "every one the log holds",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 7,
        .title = "A failure is given its true cause",
        .claims = &.{
            .{
                .says = "A start that cannot use its database says why: a full disk, a lock, a " ++
                    "file it may not write, a file that is no database, rows a migration does " ++
                    "not allow.",
                .mistakes = &.{
                    .{
                        .file = "src/dte/sqlite.zig",
                        .name = "sqlite: each fault of the disk is told apart, and none is " ++
                            "made of the SQL's",
                    },
                    .{
                        .file = server_data,
                        .name = "data: damaged, not a database and not writable are told " ++
                            "apart, and nothing is changed",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a full disk, which says how much room a " ++
                            "rebuild needs",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a database another program has locked",
                    },
                    .{
                        .file = migrations,
                        .name = "settings: refused, a database the server may not write",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a file that is no database",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a migration the rows do not allow, " ++
                            "rolled back whole",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a new database is made from schema.sql, with " ++
                            "every migration recorded",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/sqlite.zig",
                        .text = "c.SQLITE_FULL => .disk_full,",
                        .wrong = "c.SQLITE_FULL => .damaged,",
                        .fails = .{
                            .file = "src/dte/sqlite.zig",
                            .name = "sqlite: each fault of the disk is told apart, and none " ++
                                "is made of the SQL's",
                        },
                    },
                    .{
                        .file = "src/dte/sqlite.zig",
                        .text = "c.SQLITE_BUSY, c.SQLITE_LOCKED, c.SQLITE_PROTOCOL => .locked,",
                        .wrong = "c.SQLITE_LOCKED, c.SQLITE_PROTOCOL => .locked,",
                        .fails = .{
                            .file = migrations,
                            .name = "migrations: refused, a database another program has locked",
                        },
                    },
                },
            },
            .{
                .says = "While it serves, a write that breaks a rule of your schema is " ++
                    "reported as your application's, with the rule's name and the SQL.",
                .mistakes = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a request whose write breaks a CHECK: nothing " ++
                            "applied, the constraint named",
                    },
                    .{
                        .file = storage,
                        .name = "execute_raw: a refused write says what SQLite said, which " ++
                            "write, and its SQL",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a request that succeeds is not recorded, and has no " ++
                            "reference",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "self.raw_failed(fault, site, \"{s}\", " ++
                            ".{c.sqlite3_errmsg(self.db)});",
                        .wrong = "self.raw_failed(fault, site, \"the write failed\", .{});",
                        .fails = .{
                            .file = sim_failures,
                            .name = "failures: a request whose write breaks a CHECK: nothing " ++
                                "applied, the constraint named",
                        },
                    },
                },
            },
            .{
                .says = "While it serves, a query or a write that met a full disk, another " ++
                    "program's lock, or a damaged file or failing disk is reported as that, " ++
                    "with SQLite's words, and not as your application's mistake.",
                .mistakes = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a save that cannot be made is told by SQLite's own " ++
                            "code, and nothing remains",
                    },
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a write the full disk refuses is the disk's, " ++
                            "not the application's",
                    },
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a damaged file is the database's fault, in a " ++
                            "query and in a write",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a request whose write breaks a CHECK: nothing " ++
                            "applied, the constraint named",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a named operation that meets a locked database is " ++
                            "sent again, and commits",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/sqlite.zig",
                        .text = ".disk_full => .disk_full,\n        .not_writable",
                        .wrong = ".disk_full => .sql,\n        .not_writable",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a write the full disk refuses is the disk's, " ++
                                "not the application's",
                        },
                    },
                    .{
                        .file = "src/dte/sqlite.zig",
                        .text = "if (fault_of(db)) |fault| return switch (fault) {\n        " ++
                            ".locked => .locked,",
                        .wrong = "if (fault_of(db)) |fault| return switch (fault) {\n        " ++
                            ".locked => .sql,",
                        .fails = .{
                            .file = sim_failures,
                            .name = "failures: a save that cannot be made is told by SQLite's " ++
                                "own code, and nothing remains",
                        },
                    },
                    .{
                        .file = "src/dte/sqlite.zig",
                        .text = ".disk_error => .database,",
                        .wrong = ".disk_error => .sql,",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a damaged file is the database's fault, in a " ++
                                "query and in a write",
                        },
                    },
                    .{
                        .file = "src/dte/failure_record.zig",
                        .text = ".locked => .database_locked,\n            " ++
                            ".disk_full => .disk_full,\n            " ++
                            ".database => .database_fault,\n            // A query's.",
                        .wrong = ".locked, .disk_full, .database => .write_refused,\n" ++
                            "            // A query's.",
                        .fails = .{
                            .file = sim_failures,
                            .name = "failures: a save that cannot be made is told by SQLite's " ++
                                "own code, and nothing remains",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 8,
        .floor = true,
        .title = "All the rows given to one handler are of one moment",
        .claims = &.{
            .{
                .says = "No save of this server's falls between two queries of one handler.",
                .missing = .{
                    .kind = .not_proved,
                    .happens = "No test proves it. The server runs the queries of one handler " ++
                        "one after the other, and does nothing else between them.",
                    .meanwhile = "Nothing to do: reading the code finds it right.",
                    .waits = "a comparison of the count of saves before and after a handler's " ++
                        "queries, which goes into the server",
                },
            },
            .{
                .says = "No other program's save falls between them.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: another program's save does not fall between " ++
                            "two queries of one handler",
                    },
                },
                .correct = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: another program's save does not fall between " ++
                            "two queries of one handler",
                    },
                },
                .breaks = &.{
                    .{
                        .file = storage,
                        .text = "            self.reads_hold_begin();\n" ++
                            "            const statement = self.raw_begin(sql, by) orelse {",
                        .wrong = "            const statement = self.raw_begin(sql, by) orelse {",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: another program's save does not fall " ++
                                "between two queries of one handler",
                        },
                    },
                },
                .missing = .{
                    .kind = .not_so,
                    .happens = "Only when SQLite refuses the server the hold on its reads " ++
                        "(another program has locked the whole database, the disk fails): the " ++
                        "queries then read one by one, and another program's save can fall " ++
                        "between two.",
                    .meanwhile = "Do not write to the database with another program while the " ++
                        "server runs.",
                    .waits = "promise 2",
                },
            },
        },
    },
    .{
        .number = 9,
        .title = "What an action read is still true when it saves",
        .claims = &.{
            .{
                .says = "No other action of this server's saves between an action's reads and " ++
                    "its save.",
                .mistakes = &.{
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: a second mutation's rows are not read while " ++
                            "the first is in flight",
                    },
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: on two round trips the second mutation waits " ++
                            "in its slot",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_turn,
                        .name = "mutation turn: a read does not wait for a mutation in flight",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/server_mutations.zig",
                        .text = "return kind == .two_trips or server.mutation_queue.count == 0;",
                        .wrong = "return true;",
                        .fails = .{
                            .file = sim_turn,
                            .name = "mutation turn: a second mutation's rows are not read " ++
                                "while the first is in flight",
                        },
                    },
                },
            },
            .{
                .says = "No other program saves between them either.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "It can, as promise 2 says. The action's save then goes over " ++
                        "the other program's.",
                    .meanwhile = "Do not write to the database with another program while the " ++
                        "server runs.",
                    .waits = "promise 2",
                    .today = &.{
                        .{
                            .file = storage,
                            .name = "commits: data_version marks every table when another " ++
                                "connection commits",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 10,
        .floor = true,
        .title = "A read cannot write",
        .claims = &.{
            .{
                .says = "The build refuses a prefetch whose SQL is not a SELECT, a worker's " ++
                    "too, where the SQL is written in the handler itself.",
                .mistakes = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: read in any quote, escapes decoded, against what its " ++
                            "phase may run",
                    },
                    .{
                        .file = build_workers,
                        .name = "worker reads: each a SELECT written out as one string literal",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: written out where it is run, as a string or a template " ++
                            "with no ${}",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_sql.zig",
                        .text = ".prefetch => if (statement.verb == .select) null else " ++
                            ".prefetch_sql_not_select,",
                        .wrong = ".prefetch => null,",
                        .fails = .{
                            .file = build_handles,
                            .name = "sql: read in any quote, escapes decoded, against what its " ++
                                "phase may run",
                        },
                    },
                },
            },
            .{
                .says = "The server refuses a query that writes, however it got past the " ++
                    "build: a write that returns rows, one behind WITH, one in a helper.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a query that writes is refused by the server, in " ++
                            "every form, a worker's too",
                    },
                    .{ .file = storage, .name = "query_raw: rejects write statement" },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: single row round trip" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (c.sqlite3_stmt_readonly(real_stmt) == 0) " ++
                            "{\n                self.raw_failed",
                        .wrong = "if (c.sqlite3_column_count(real_stmt) == 0) " ++
                            "{\n                self.raw_failed",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a query that writes is refused by the server, " ++
                                "in every form, a worker's too",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 11,
        .title = "A list has a limit, a fixed number in the SQL",
        .claims = &.{
            .{
                .says = "The build refuses a list without a fixed LIMIT.",
                .mistakes = &.{
                    .{
                        .file = build_limits,
                        .name = "limit: a list without one is refused in a prefetch, a cron's " ++
                            "and a worker",
                    },
                    .{ .file = build_limits, .name = "limit: none of the statement's own" },
                    .{ .file = build_limits, .name = "limit: not a number, and which part" },
                },
                .correct = &.{
                    .{ .file = build_limits, .name = "limit: the statement's own, a number" },
                },
                .breaks = &.{
                    .{
                        .file = build_limits,
                        .text = "if (ann.phase != .prefetch and ann.phase != .worker) continue;",
                        .wrong = "if (ann.phase != .prefetch) continue;",
                        .fails = .{
                            .file = build_limits,
                            .name = "limit: a list without one is refused in a prefetch, a " ++
                                "cron's and a worker",
                        },
                    },
                    .{
                        .file = build_limits,
                        .text = "if (token.kind == .open and !tokens.close_skip()) " ++
                            "return .missing;",
                        .wrong = "",
                        .fails = .{
                            .file = build_limits,
                            .name = "limit: none of the statement's own",
                        },
                    },
                },
            },
            .{
                .says = "A list that does not fit fails. It is never cut short in silence.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "query_raw: mode all returns every row, bounded by the buffer",
                    },
                    .{
                        .file = sim_values,
                        .name = "values: rows that do not fit the CALL fail a two-trip " ++
                            "prefetch whole",
                    },
                    .{
                        .file = sim_values,
                        .name = "values: rows that do not fit a one-trip CALL send no rows of " ++
                            "the query",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: multiple rows (mode all)" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "pos.* = self.query_raw_value(out_buf, pos.*, column, value) " ++
                            "orelse return null;",
                        .wrong = "pos.* = self.query_raw_value(out_buf, pos.*, column, value) " ++
                            "orelse return row_count;",
                        .fails = .{
                            .file = storage,
                            .name = "query_raw: mode all returns every row, bounded by the " ++
                                "buffer",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 12,
        .title = "`db.query` that finds a second row fails",
        .claims = &.{
            .{
                .says = "In a request, a cron, a worker and an action a worker named, a " ++
                    "`db.query` that finds two rows fails, and the failure says which query.",
                .mistakes = &.{
                    .{
                        .file = statement_cache,
                        .name = "statement cache: a run is ended however it goes",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a two-trip query for one row that finds two fails " ++
                            "the request, not its handle",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a one-trip query for one row that finds two is not " ++
                            "run again in two trips",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a submitted operation's query for one row that " ++
                            "finds two fails it",
                    },
                    .{
                        .file = sim_cron,
                        .name = "cron: a query for one row that finds two fails the run before " ++
                            "its handle, and backs off",
                    },
                    .{
                        .file = worker_dispatch,
                        .name = "WorkerDispatch: a read of one row that finds two fails; a " ++
                            "list may hold any number",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: single row round trip" },
                    .{ .file = storage, .name = "query_raw: empty result returns 0 rows" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "self.raw_failed(.several_rows, \"query_raw\", " ++
                            "\"a query for one row, \" ++\n                            " ++
                            "\"found a second (read a list with the query for all rows)\", " ++
                            ".{});\n" ++
                            "                        return null;",
                        .wrong = "break;",
                        .fails = .{
                            .file = statement_cache,
                            .name = "statement cache: a run is ended however it goes",
                        },
                    },
                },
            },
            .{
                .says = "The same in a handler written in Zig.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "There `query` gives the first of several rows, and nothing " ++
                        "says that there were more.",
                    .meanwhile = "In a Zig handler, query by a key that is unique.",
                    .waits = "a change to the framework's Zig reads",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: a Zig query for one row gives the first of two",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 13,
        .title = "One statement cannot hold up the server for long",
        .claims = &.{
            .{
                .says = "The server stops a statement that runs too long.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "It does not. One slow query stops every visitor until it ends, " ++
                        "and one that never ends stops the site until the server is killed.",
                    .meanwhile = "Give every column you search by an index, and try your " ++
                        "queries on as many rows as you will have.",
                    .waits = "a way to stop a statement, whose cost for every other statement " ++
                        "is measured first",
                },
            },
        },
    },
    .{
        .number = 14,
        .title = "A handler's SQL reads no clock and draws no randomness",
        .claims = &.{
            .{
                .says = "SQL that asks for the time or for randomness is refused when it runs, " ++
                    "wherever it does so: in the statement, in a value it is given, in a " ++
                    "column's default, a view or a trigger.",
                .mistakes = &.{
                    .{
                        .file = authorizer,
                        .name = "side effects: each function refused by name, in a query and " ++
                            "in a write",
                    },
                    .{
                        .file = authorizer,
                        .name = "side effects: 'now' is an error in every date function, " ++
                            "however it arrives",
                    },
                    .{
                        .file = authorizer,
                        .name = "side effects: a default, a trigger and a foreign key's action " ++
                            "are the statement's",
                    },
                    .{
                        .file = sim_values,
                        .name = "SQL that asks for the time or for randomness fails the " ++
                            "action, nothing committed",
                    },
                    .{
                        .file = authorizer,
                        .name = "side effects: every function SQLite does not call " ++
                            "deterministic has been looked at",
                    },
                },
                .correct = &.{
                    .{
                        .file = authorizer,
                        .name = "side effects: what gives one answer each time is allowed",
                    },
                    .{
                        .file = authorizer,
                        .name = "side effects: the connection's random and randomblob are " ++
                            "SQLite's for a worker",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/authorizer.zig",
                        .text = ".{ .name = \"random\", .effect = .randomness },",
                        .wrong = "",
                        .fails = .{
                            .file = authorizer,
                            .name = "side effects: every function SQLite does not call " ++
                                "deterministic has been looked at",
                        },
                    },
                    .{
                        .file = "src/dte/authorizer.zig",
                        .text = "if (side_effect_refused(.clock)) {",
                        .wrong = "if (false) {",
                        .fails = .{
                            .file = authorizer,
                            .name = "side effects: 'now' is an error in every date function, " ++
                                "however it arrives",
                        },
                    },
                },
            },
            .{
                .says = "The build refuses the ones it can read: `random()` and " ++
                    "`CURRENT_TIMESTAMP` in a handler, and not in a worker.",
                .mistakes = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: each statement SQLite cannot prepare, and what is " ++
                            "said of it",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: SQL the server runs is not refused",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_queries.zig",
                        .text = ".clock => .sql_clock_read,",
                        .wrong = ".clock => .sql_randomness_drawn,",
                        .fails = .{
                            .file = build_queries,
                            .name = "queries: each statement SQLite cannot prepare, and what " ++
                                "is said of it",
                        },
                    },
                },
            },
            .{
                .says = "Two functions whose answer depends on what ran before, " ++
                    "`total_changes()` and `last_insert_rowid()`, and a row number SQLite " ++
                    "draws at random when the numbers run out, are refused.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "They are not refused. A handler that uses them can give " ++
                        "another answer when it is run again.",
                    .meanwhile = "Do not use them in a handler: count with `{ rows: n }`, and " ++
                        "give your rows ids of your own.",
                    .waits = "both on the list of refused functions, and a rule for row numbers",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: total_changes and last_insert_rowid are " ++
                                "answered to a handler",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 15,
        .title = "A handler's SQL does not depend on the machine's time zone or language",
        .claims = &.{
            .{
                .says = "SQL that asks for the machine's time zone is refused.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "`datetime(?1, 'unixepoch', 'localtime')` is allowed. The same " ++
                        "request gives another page on a machine set to another zone.",
                    .meanwhile = "Do not write 'localtime' or 'utc' in SQL: keep times as they " ++
                        "are given, and make them local in the page.",
                    .waits = "a check in the server and in the build of what a date function " ++
                        "is given",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: SQL may ask for the machine's time zone",
                        },
                    },
                },
            },
            .{
                .says = "Upper and lower case, `LIKE` and the order of text do not follow the " ++
                    "machine's language.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: case and order of text are the same in every " ++
                            "language",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: each value has its own type" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "const timeout_code = " ++
                            "c.sqlite3_busy_timeout(real_db, busy_timeout_ms);",
                        .wrong = "_ = c.sqlite3_exec(real_db, \"PRAGMA " ++
                            "case_sensitive_like=ON;\", null, null, null);\n            const " ++
                            "timeout_code = c.sqlite3_busy_timeout(real_db, busy_timeout_ms);",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: case and order of text are the same in every " ++
                                "language",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 16,
        .title = "The same rows sort and compare the same on every machine",
        .claims = &.{
            .{
                .says = "Rows sort in one order everywhere: null, then numbers, then text by " ++
                    "its bytes, then bytes.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: rows of mixed values sort in one order, text by " ++
                            "its bytes",
                    },
                },
                .correct = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a column with NOCASE sorts without case",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "c.sqlite3_bind_text_transient(stmt, col, val.ptr, " ++
                            "@intCast(len))",
                        .wrong = "c.sqlite3_bind_blob_transient(stmt, col, val.ptr, " ++
                            "@intCast(len))",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: rows of mixed values sort in one order, text " ++
                                "by its bytes",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 17,
        .title = "A list without ORDER BY has no promised order, and you are told so",
        .claims = &.{
            .{
                .says = "The build refuses a handler's list that has no ORDER BY.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "Nothing says so. The rows come in an order that looks right, " ++
                        "and may come in another after a new index or a new version of SQLite.",
                    .meanwhile = "Write `ORDER BY` into every `db.queryAll`, with the key " ++
                        "last, so that two equal rows have an order too.",
                    .waits = "the check in the build: what it asks for when two rows are equal " ++
                        "is not decided",
                    .today = &.{
                        .{
                            .file = build_queries,
                            .name = "queries: SQL the server runs is not refused",
                        },
                    },
                },
            },
            .{
                .says = "`check` refuses a test that expects several rows from SQL without " ++
                    "ORDER BY.",
                .mistakes = &.{
                    .{
                        .file = check_before,
                        .name = "check: what the project does not have is refused, at its place",
                    },
                },
                .correct = &.{
                    .{
                        .file = check_before,
                        .name = "check: a test of what the project has is let through",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/check_before.zig",
                        .text = "if (expect.rows.len > 1 and !statement.ordered) {",
                        .wrong = "if (false and !statement.ordered) {",
                        .fails = .{
                            .file = check_before,
                            .name = "check: what the project does not have is refused, at its " ++
                                "place",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 18,
        .floor = true,
        .title = "What was written is what is read",
        .claims = &.{
            .{
                .says = "Whole numbers of 64 bits, numbers with a fraction, text with a zero " ++
                    "byte, empty text, bytes, no bytes and null are read from the database as " ++
                    "they were written.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: every value read is the value written, at its " ++
                            "extremes",
                    },
                    .{ .file = storage, .name = "query_raw: each value has its own type" },
                },
                .correct = &.{
                    .{
                        .file = storage,
                        .name = "query_raw: a value of cell_value_max is read whole; one byte " ++
                            "more fails the query",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (len == 0) break :blk .{ .blob = &.{} };",
                        .wrong = "if (len == 0) break :blk .{ .null = {} };",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: every value read is the value written, at its " ++
                                "extremes",
                        },
                    },
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "c.sqlite3_bind_text_transient(stmt, col, val.ptr, " ++
                            "@intCast(len))",
                        .wrong = "c.sqlite3_bind_text_transient(stmt, col, val.ptr, " ++
                            "@intCast(std.mem.indexOfScalar(u8, val, 0) orelse len))",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: every value read is the value written, at its " ++
                                "extremes",
                        },
                    },
                },
            },
            .{
                .says = "Text that is not good UTF-8, put there by another program, is refused " ++
                    "and not changed.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "A TypeScript handler is given it with each bad byte turned " ++
                        "into the sign U+FFFD, and no word of it. A handler that saves what it " ++
                        "read then saves the changed text.",
                    .meanwhile = "Make sure of the encoding of what you import into the " ++
                        "database.",
                    .waits = "the TypeScript package: it is to refuse such text as it refuses " ++
                        "a number it cannot hold",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: text that is not UTF-8 leaves the server as " ++
                                "it is",
                        },
                    },
                },
            },
            .{
                .says = "Nothing in your own process can change an answer on its way to the " ++
                    "server.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "A native library with a fault, which writes where it may not, " ++
                        "can very rarely hit an answer in the microseconds before the server " ++
                        "reads it. A wrong value is then saved, and nobody is told. " ++
                        "JavaScript itself cannot.",
                    .meanwhile = "Choose the native libraries your handlers load with care.",
                    .waits = "nothing: the owner accepted it (2026-12-30), as the same library " ++
                        "can damage a value before any check sees it",
                    .today = &.{
                        .{
                            .file = "src/dte/shm_process.zig",
                            .name = "not caught: a stray write into the answer's data after the " ++
                                "copy is taken as the answer",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 19,
        .title = "A number the language cannot hold is refused, never rounded",
        .claims = &.{
            .{
                .says = "A whole number past 2^53 given to or by a TypeScript handler fails " ++
                    "the action, and the failure names it.",
                .mistakes = &.{
                    .{
                        .file = package_rows,
                        .name = "the whole number ${value} is refused, exactly named",
                    },
                    .{
                        .file = project_numbers,
                        .name = "scaffolded project: a whole number JavaScript would round is " ++
                            "refused, never rounded",
                    },
                },
                .correct = &.{
                    .{ .file = package_rows, .name = "the whole number ${value} is read" },
                    .{ .file = package_rows, .name = "as text it is read whole" },
                },
                .breaks = &.{
                    .{
                        .file = "packages/ts/src/serde.ts",
                        .text = "if (!Number.isSafeInteger(value)) {\n    throw " ++
                            "wholeUnsafeError(what, column, buf",
                        .wrong = "if (false) {\n    throw wholeUnsafeError(what, column, buf",
                        .fails = .{
                            .file = package_rows,
                            .name = "the whole number ${value} is refused, exactly named",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 20,
        .floor = true,
        .title = "A value is never pasted into SQL",
        .claims = &.{
            .{
                .says = "The build refuses SQL that is not written out as one text at the " ++
                    "call, in a handler and in a worker.",
                .mistakes = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: a constant, a join, a template with ${}, a tag or a call " ++
                            "is refused at it",
                    },
                    .{
                        .file = build_workers,
                        .name = "worker reads: each a SELECT written out as one string literal",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: written out where it is run, as a string or a template " ++
                            "with no ${}",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_sql.zig",
                        .text = "if (part.substitution) return error.Substitution;\n    " ++
                            "assert(content[part.stop] == quote);",
                        .wrong = "if (part.substitution) return .{ .span = .{ .start = " ++
                            "@intCast(start), .end = @intCast(end) }, .text = " ++
                            "buffer[0..part.len] };",
                        .fails = .{
                            .file = build_handles,
                            .name = "sql: a constant, a join, a template with ${}, a tag or a " ++
                                "call is refused at it",
                        },
                    },
                },
            },
            .{
                .says = "A value given as a parameter is never read as SQL, whatever is in it.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a value made to look like SQL is stored as text, " ++
                            "and runs nothing",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: single row round trip" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "c.sqlite3_bind_text_transient(stmt, col, val.ptr, " ++
                            "@intCast(len))",
                        .wrong = "c.sqlite3_bind_text_transient(stmt, col, val.ptr, " ++
                            "@intCast(std.mem.indexOfScalar(u8, val, '\\'') orelse len))",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a value made to look like SQL is stored as " ++
                                "text, and runs nothing",
                        },
                    },
                },
            },
            .{
                .says = "A handler may not give its `db` away, so every SQL it runs is seen: " ++
                    "the build refuses `db` as an argument, under another name or in a value.",
                .mistakes = &.{
                    .{
                        .file = build_database_use,
                        .name = "db use: each way `db` leaves the function it is given to",
                    },
                    .{
                        .file = build_database_use,
                        .name = "db use: the parameter is the one name `db`",
                    },
                    .{
                        .file = build_database_use,
                        .name = "db use: a call whose SQL is not found",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_database_use,
                        .name = "db use: what is no use of the parameter",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_database_use.zig",
                        .text = "if (eql(kind, \"arguments\")) return .{ .other = \"given to a " ++
                            "function\" };",
                        .wrong = "if (eql(kind, \"arguments\")) return .type_only;",
                        .fails = .{
                            .file = build_database_use,
                            .name = "db use: each way `db` leaves the function it is given to",
                        },
                    },
                },
            },
            .{
                .says = "A worker may not give its `db` away, so every read of its is seen.",
                .mistakes = &.{
                    .{
                        .file = build_workers,
                        .name = "worker reads: db is only called, so every read is one the " ++
                            "build sees",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_workers,
                        .name = "worker reads: through a second parameter named db",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_body_checks.zig",
                        .text = "worker_read_report(diagnostics, worker, " ++
                            ".worker_db_not_called, span);",
                        .wrong = "_ = span;",
                        .fails = .{
                            .file = build_workers,
                            .name = "worker reads: db is only called, so every read is one the " ++
                                "build sees",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 21,
        .title = "The limits hold: the SQL, a value, a row, the rows of an answer",
        .claims = &.{
            .{
                .says = "What is over a limit is refused whole, and what is at it goes " ++
                    "through: the SQL of a statement, the writes of an action, a value.",
                .mistakes = &.{
                    .{
                        .file = sim_answers,
                        .name = "handle answer: SQL over the limit is refused; SQL at the " ++
                            "limit is applied",
                    },
                    .{
                        .file = sim_answers,
                        .name = "handle answer: more writes than the limit are refused, the " ++
                            "limit is applied",
                    },
                    .{
                        .file = sim_values,
                        .name = "values: a value at the limit reaches a one-trip CALL whole; " ++
                            "over it, no rows are sent",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_values,
                        .name = "values: one of 65,535 bytes a handle answer wrote reaches a " ++
                            "two-trip prefetch whole",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/sidecar_answer.zig",
                        .text = "if (count > protocol.writes_max) {",
                        .wrong = "if (count >= protocol.writes_max) {",
                        .fails = .{
                            .file = sim_answers,
                            .name = "handle answer: more writes than the limit are refused, " ++
                                "the limit is applied",
                        },
                    },
                },
            },
            .{
                .says = "A row of too many columns, or a column with too long a name, fails " ++
                    "its query.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "query_raw: columns the row format cannot carry fail the query",
                    },
                    .{
                        .file = sim_values,
                        .name = "values: columns the row format cannot carry fail a two-trip " ++
                            "prefetch",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: single row round trip" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "const name = std.mem.sliceTo(name_ptr, 0);",
                        .wrong = "const name_whole = std.mem.sliceTo(name_ptr, " ++
                            "0);\n                const name = " ++
                            "name_whole[0..@min(name_whole.len, proto.column_name_max)];",
                        .fails = .{
                            .file = storage,
                            .name = "query_raw: columns the row format cannot carry fail the " ++
                                "query",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 22,
        .title = "`{ rows: n }` counts the rows the write matched",
        .claims = &.{
            .{
                .says = "A write that says a count and matches another number of rows fails " ++
                    "the action, and nothing is saved.",
                .mistakes = &.{
                    .{
                        .file = sim_answers,
                        .name = "handle answer: a write held to its rows: the count said " ++
                            "commits, another fails it all",
                    },
                },
                .correct = &.{
                    .{
                        .file = statement_cache,
                        .name = "statement cache: a write's rows count a kept write's own rows",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (changed != expected) {",
                        .wrong = "if (changed > expected) {",
                        .fails = .{
                            .file = sim_answers,
                            .name = "handle answer: a write held to its rows: the count said " ++
                                "commits, another fails it all",
                        },
                    },
                },
            },
            .{
                .says = "The build refuses a write that can miss and does not say its rows.",
                .mistakes = &.{
                    .{
                        .file = build_handles,
                        .name = "rows: options that do not say them, refused at the options",
                    },
                    .{
                        .file = build_handles,
                        .name = "rows: a count not written out, refused at the count",
                    },
                    .{
                        .file = "src/annotation_call_shape_test.zig",
                        .name = "call shape: a write takes its options after its list",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_handles,
                        .name = "rows: a write that can miss says its rows, a whole number or " ++
                            "\"any\"",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_handle_checks.zig",
                        .text = "diagnostics.add(diagnostic.make(.write_rows_unstated, " ++
                            "handle.file_index, at, .{",
                        .wrong = "if (false) " ++
                            "diagnostics.add(diagnostic.make(.write_rows_unstated, " ++
                            "handle.file_index, at, .{",
                        .fails = .{
                            .file = build_handles,
                            .name = "rows: options that do not say them, refused at the options",
                        },
                    },
                },
            },
            .{
                .says = "A write that sets the value a row already has counts that row.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a write that sets the value a row has already " ++
                            "counts the row",
                    },
                },
                .correct = &.{
                    .{
                        .file = storage,
                        .name = "execute_raw: the rows SQLite counts, for each form of write",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "const changed = c.sqlite3_changes64(self.storage.db);",
                        .wrong = "const changed = c.sqlite3_changes64(self.storage.db) - 1;",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a write that sets the value a row has already " ++
                                "counts the row",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 23,
        .title = "A write that replaces a row in silence is refused",
        .claims = &.{
            .{
                .says = "The build refuses `REPLACE` and `INSERT OR REPLACE` written in a " ++
                    "handler.",
                .mistakes = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: read in any quote, escapes decoded, against what its " ++
                            "phase may run",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_handles,
                        .name = "sql: written out where it is run, as a string or a template " ++
                            "with no ${}",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_sql.zig",
                        .text = ".replace => .write_replace,\n            .select",
                        .wrong = ".replace => null,\n            .select",
                        .fails = .{
                            .file = build_handles,
                            .name = "sql: read in any quote, escapes decoded, against what its " ++
                                "phase may run",
                        },
                    },
                },
            },
            .{
                .says = "The server refuses it too, for what the build does not read: SQL that " ++
                    "a Zig handler keeps in a constant or in a function.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "It runs. The row it meets is deleted with its other columns, " ++
                        "and `{ rows: 1 }` counts one row, as if nothing had been lost.",
                    .meanwhile = "In a TypeScript handler, nothing: the build reads every SQL. " ++
                        "In a Zig handler, write the SQL at the call.",
                    .waits = "the build and the server asking one reader of SQL (step 5b of " ++
                        "the plan)",
                    .today = &.{
                        .{
                            .file = storage,
                            .name = "execute_raw: the rows SQLite counts, for each form of " ++
                                "write",
                        },
                    },
                },
            },
            .{
                .says = "`ON CONFLICT REPLACE` in `schema.sql` is refused.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "It is accepted, and every INSERT into that table then replaces " ++
                        "a row in silence.",
                    .meanwhile = "Do not write it: use `ON CONFLICT ... DO UPDATE` in the " ++
                        "handler.",
                    .waits = "step 5 of the plan",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: ON CONFLICT REPLACE in the tables replaces a " ++
                                "row, and one row is counted",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 24,
        .title = "`UNIQUE`, `CHECK`, `NOT NULL` and `REFERENCES` are enforced, and the one " ++
            "broken is named",
        .claims = &.{
            .{
                .says = "A write that breaks a `CHECK` or a `UNIQUE` fails, and the failure " ++
                    "names it.",
                .mistakes = &.{
                    .{
                        .file = sim_failures,
                        .name = "failures: a request whose write breaks a CHECK: nothing " ++
                            "applied, the constraint named",
                    },
                    .{
                        .file = storage,
                        .name = "execute_raw: a refused write says what SQLite said, which " ++
                            "write, and its SQL",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_answers,
                        .name = "handle answer: writes of more than 64 KiB commit whole",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "self.raw_failed(fault, site, \"{s}\", " ++
                            ".{c.sqlite3_errmsg(self.db)});",
                        .wrong = "self.raw_failed(fault, site, \"the write failed\", .{});",
                        .fails = .{
                            .file = sim_failures,
                            .name = "failures: a request whose write breaks a CHECK: nothing " ++
                                "applied, the constraint named",
                        },
                    },
                },
            },
            .{
                .says = "The same for a `NOT NULL`.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a NOT NULL broken by a write is refused, and its " ++
                            "column named",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "execute_raw: insert and verify" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "self.raw_failed(fault, site, \"{s}\", " ++
                            ".{c.sqlite3_errmsg(self.db)});",
                        .wrong = "self.raw_failed(fault, site, \"the write failed\", .{});",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a NOT NULL broken by a write is refused, and " ++
                                "its column named",
                        },
                    },
                },
            },
            .{
                .says = "A write that breaks a `REFERENCES` fails.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "ready: foreign keys are checked, whatever a handler asks",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, rows whose foreign key names no row, at " ++
                            "a start and in a migration",
                    },
                },
                .correct = &.{
                    .{
                        .file = storage,
                        .name = "tables: ON DELETE CASCADE writes the child table",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "checkpoint_on_close_set(self.db, true);\n            " ++
                            "authorizer.functions_replace(self.db);",
                        .wrong = "migrations.foreign_keys_set(self.db, false);\n            " ++
                            "checkpoint_on_close_set(self.db, true);\n            " ++
                            "authorizer.functions_replace(self.db);",
                        .fails = .{
                            .file = storage,
                            .name = "ready: foreign keys are checked, whatever a handler asks",
                        },
                    },
                },
            },
            .{
                .says = "Its failure names which.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "SQLite says only `FOREIGN KEY constraint failed`. The failure " ++
                        "has the write's SQL and not the reference.",
                    .meanwhile = "Read the SQL of the failure beside your `REFERENCES`.",
                    .waits = "the server asking SQLite which rows are broken",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: a broken REFERENCES is refused with no name",
                        },
                    },
                },
            },
            .{
                .says = "A `REFERENCES` that is checked only at the end of a save is refused " ++
                    "by the build, since the server could not refuse one write for it.",
                .mistakes = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: what the build refuses, and what it does " ++
                            "not",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: both shops of this repository agree with " ++
                            "their migrations",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_migrations.zig",
                        .text = "checker.say(.foreign_key_deferred, checker.schema_file, .{",
                        .wrong = "if (false) checker.say(.foreign_key_deferred, " ++
                            "checker.schema_file, .{",
                        .fails = .{
                            .file = build_tables,
                            .name = "a project's tables: what the build refuses, and what it " ++
                                "does not",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 25,
        .floor = true,
        .title = "A handler cannot end the save, change a table or a setting, or touch the " ++
            "framework's tables",
        .claims = &.{
            .{
                .says = "SQL that begins, ends or divides a save (`COMMIT`, `ROLLBACK`, " ++
                    "`SAVEPOINT`) is refused, as a write and as a query.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: no statement of a handler begins, ends or divides " ++
                            "its save",
                    },
                    .{
                        .file = sim_failures,
                        .name = "failures: a write whose conflict clause is ROLLBACK ends the " ++
                            "transaction; nothing remains",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "execute_raw: insert and verify" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (c.sqlite3_stmt_readonly(real_stmt) != 0) " ++
                            "{\n                self.raw_failed",
                        .wrong = "if (false) {\n                self.raw_failed",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: no statement of a handler begins, ends or " ++
                                "divides its save",
                        },
                    },
                },
            },
            .{
                .says = "SQL that makes, changes or drops a table, or a setting of SQLite, is " ++
                    "refused.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "authorizer: a handler's SQL makes, changes and drops no table",
                    },
                    .{
                        .file = storage,
                        .name = "authorizer: a handler's SQL runs no PRAGMA, one that reads or " ++
                            "one read as a table",
                    },
                    .{
                        .file = build_queries_inner,
                        .name = "queries: the server's refusals are the build's",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "execute_raw: insert and verify" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/authorizer.zig",
                        .text = "c.SQLITE_ATTACH, c.SQLITE_DETACH, c.SQLITE_PRAGMA => true,",
                        .wrong = "c.SQLITE_ATTACH, c.SQLITE_DETACH => true,",
                        .fails = .{
                            .file = storage,
                            .name = "authorizer: a handler's SQL runs no PRAGMA, one that " ++
                                "reads or one read as a table",
                        },
                    },
                    .{
                        .file = "src/dte/authorizer.zig",
                        .text = "=> by != .script or name_reserved(argument_first) or " ++
                            "name_reserved(argument_second),",
                        .wrong = "=> name_reserved(argument_first) or " ++
                            "name_reserved(argument_second),",
                        .fails = .{
                            .file = storage,
                            .name = "authorizer: a handler's SQL makes, changes and drops no " ++
                                "table",
                        },
                    },
                },
            },
            .{
                .says = "SQL that reads or writes the framework's own tables is refused, " ++
                    "through a view or a trigger too.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "authorizer: a project's SQL cannot reach the framework's " ++
                            "table, nor its file",
                    },
                    .{
                        .file = storage,
                        .name = "authorizer: a view or a trigger of the project's that reaches " ++
                            "the table is refused",
                    },
                    .{
                        .file = sim_values,
                        .name = "SQL that names the framework's table is refused as SQL that " ++
                            "cannot be run; the row stays",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "query_raw: single row round trip" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "argument_second)) return c.SQLITE_DENY;",
                        .wrong = "argument_second)) return c.SQLITE_OK;",
                        .fails = .{
                            .file = storage,
                            .name = "authorizer: a project's SQL cannot reach the framework's " ++
                                "table, nor its file",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 26,
        .title = "Every statement fits the tables, and is given all its values, before the " ++
            "server runs",
        .claims = &.{
            .{
                .says = "The build refuses SQL that names a table or column that is not there, " ++
                    "or gives a statement too few or too many values.",
                .mistakes = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: each statement SQLite cannot prepare, and what is " ++
                            "said of it",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: SQL the server runs is not refused",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_queries.zig",
                        .text = "if (given.count == parameters) return;",
                        .wrong = "if (true) return;",
                        .fails = .{
                            .file = build_queries,
                            .name = "queries: each statement SQLite cannot prepare, and what " ++
                                "is said of it",
                        },
                    },
                },
            },
            .{
                .says = "The server refuses the wrong number of values too, for what the build " ++
                    "cannot count.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a statement given too few or too many values is " ++
                            "refused by the server",
                    },
                },
                .correct = &.{
                    .{ .file = storage, .name = "execute_raw: insert and verify" },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "if (params_count != sql_param_count) {",
                        .wrong = "if (params_count > sql_param_count) {",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a statement given too few or too many values " ++
                                "is refused by the server",
                        },
                    },
                },
            },
            .{
                .says = "The build and the server refuse the same statements.",
                .mistakes = &.{
                    .{
                        .file = build_queries_inner,
                        .name = "queries: the server's refusals are the build's",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: SQL the server runs is not refused",
                    },
                },
                .missing = .{
                    .kind = .not_proved,
                    .happens = "The tests give the two different lists, and one difference is " ++
                        "known: the server runs a `REPLACE` that the build refuses.",
                    .meanwhile = "In a TypeScript handler, nothing: the build reads every SQL.",
                    .waits = "one list of statements given to both, with the one reader of SQL " ++
                        "(step 5b of the plan)",
                },
            },
            .{
                .says = "That holds for SQL that a Zig handler keeps in a constant or in a " ++
                    "function, and for a list of values with a spread in it.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "The build reads neither. A mistake in one is found when a " ++
                        "visitor meets it.",
                    .meanwhile = "In a TypeScript handler, write the SQL and its values at the " ++
                        "call.",
                    .waits = "the build reading them",
                    .today = &.{
                        .{
                            .file = build_queries,
                            .name = "queries: SQL the server runs is not refused",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 27,
        .title = "The migrations make exactly what `schema.sql` makes",
        .claims = &.{
            .{
                .says = "The build refuses migrations whose tables, columns, indexes or rows " ++
                    "differ from those of `schema.sql`.",
                .mistakes = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: what the build refuses, and what it does " ++
                            "not",
                    },
                    .{
                        .file = build_tables,
                        .name = "a project's tables: what differs is shown, from both sides, " ++
                            "and bounded",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: both shops of this repository agree with " ++
                            "their migrations",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_migrations.zig",
                        .text = "checker.say(.schema_not_migrated, checker.schema_file, span, " ++
                            "object.name);",
                        .wrong = "_ = span;",
                        .fails = .{
                            .file = build_tables,
                            .name = "a project's tables: what the build refuses, and what it " ++
                                "does not",
                        },
                    },
                },
            },
            .{
                .says = "The same for a view and a trigger.",
                .mistakes = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: a view or a trigger that differs is " ++
                            "refused, at its difference",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_tables,
                        .name = "a project's tables: a view and a trigger that agree are taken",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_migrations.zig",
                        .text = "if (try objects_same(checker, object, other)) continue;",
                        .wrong = "if (!std.mem.eql(u8, object.type, \"table\") or\n            " ++
                            "try objects_same(checker, object, other)) continue;",
                        .fails = .{
                            .file = build_tables,
                            .name = "a project's tables: a view or a trigger that differs is " ++
                                "refused, at its difference",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 28,
        .title = "An error of the build names your line and shows your tables",
        .claims = &.{
            .{
                .says = "SQL that is wrong is shown at its place in your file, with the " ++
                    "columns or tables there are and the nearest name.",
                .mistakes = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: each statement SQLite cannot prepare, and what is " ++
                            "said of it",
                    },
                    .{
                        .file = build_queries,
                        .name = "queries: the words of the guide are the build's",
                    },
                },
                .correct = &.{
                    .{
                        .file = build_queries,
                        .name = "queries: SQL the server runs is not refused",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/annotation_queries.zig",
                        .text = ".column => try columns_listed(checker, objects),",
                        .wrong = ".column => null,",
                        .fails = .{
                            .file = build_queries,
                            .name = "queries: each statement SQLite cannot prepare, and what " ++
                                "is said of it",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 29,
        .title = "A migration happens whole, with its record, or not at all",
        .claims = &.{
            .{
                .says = "A migration that fails leaves the tables and rows as they were.",
                .mistakes = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a migration the rows do not allow, " ++
                            "rolled back whole",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, schema.sql that fails on a new database, " ++
                            "which stays new",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a migration whose failed statement ended " ++
                            "the transaction itself",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/migrations.zig",
                        .text = "if (transact_body(db, schema, unit, now_ms)) |reason| " ++
                            "{\n        rollback(db);",
                        .wrong = "if (transact_body(db, schema, unit, now_ms)) |reason| " ++
                            "{\n        _ = run(db, \"COMMIT;\");",
                        .fails = .{
                            .file = migrations,
                            .name = "migrations: refused, a migration the rows do not allow, " ++
                                "rolled back whole",
                        },
                    },
                },
            },
            .{
                .says = "So does one that the database refuses to finish.",
                .mistakes = &.{
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a migration whose COMMIT returns an error is " ++
                            "refused, and nothing of it is kept",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/migrations.zig",
                        .text = "const reason = failed_reason(db);\n        rollback(db);",
                        .wrong = "const reason = failed_reason(db);\n        _ = run(db, " ++
                            "\"BEGIN;\");\n        _ = " ++
                            "transact_body(db, schema, unit, now_ms);\n        _ = run(db, " ++
                            "\"COMMIT;\");",
                        .fails = .{
                            .file = unit_guarantees,
                            .name = "guarantees: a migration whose COMMIT returns an error is " ++
                                "refused, and nothing of it is kept",
                        },
                    },
                },
            },
            .{
                .says = "A server killed in the middle of one leaves it to the next start, " ++
                    "which makes it whole.",
                .mistakes = &.{
                    .{
                        .file = project_migrations,
                        .name = "scaffolded project: a server killed in a migration leaves it " ++
                            "to the next, whole",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .missing = .{
                    .kind = .not_proved,
                    .happens = "It holds, and is tested with a built project. Its break is not " ++
                        "written: one run of that test builds a server.",
                    .meanwhile = "Nothing to do.",
                    .waits = "a break",
                },
            },
            .{
                .says = "A start that ends because your handlers do not load has applied " ++
                    "none: the version before it starts on the database as it is.",
                .mistakes = &.{
                    .{
                        .file = project_migrations,
                        .name = "scaffolded project: a new version whose handlers do not load " ++
                            "applies no migration",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .missing = .{
                    .kind = .not_proved,
                    .happens = "It holds, and is tested with a built project: the test failed " ++
                        "on the order a start had before " ++
                        "(docs/internal/decision-start-order.md). Its break is not written: " ++
                        "one run of that test builds a server four times.",
                    .meanwhile = "Nothing to do. Of two new migrations the first stays when " ++
                        "the second fails: ship one you are unsure of alone.",
                    .waits = "a break",
                },
            },
            .{
                .says = "A power cut in the middle of one leaves the old tables or the new " ++
                    "ones.",
                .missing = .{
                    .kind = .not_proved,
                    .happens = "No test cuts the power. A migration is on the disk before the " ++
                        "server goes on.",
                    .meanwhile = "Take a backup before a start that migrates.",
                    .waits = "a test that throws away what was not yet on the disk",
                },
            },
        },
    },
    .{
        .number = 30,
        .title = "A start refuses a database that is newer, changed by hand, or not ours",
        .claims = &.{
            .{
                .says = "A database that a newer server migrated, one whose migrations are " ++
                    "others, one whose tables were changed by hand and one with no record are " ++
                    "refused, and stay as they are.",
                .mistakes = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a database newer than the server",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a migration changed after it was applied",
                    },
                    .{ .file = migrations, .name = "migrations: refused, tables without a record" },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a record that is not what the server " ++
                            "writes",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, tables that something else changed",
                    },
                },
                .correct = &.{
                    .{
                        .file = migrations,
                        .name = "migrations: a database that is behind gets what is missing, " ++
                            "one after the other",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/migrations.zig",
                        .text = "if (migration.digest != row.digest) {",
                        .wrong = "if (false) {",
                        .fails = .{
                            .file = migrations,
                            .name = "migrations: refused, a migration changed after it was " ++
                                "applied",
                        },
                    },
                    .{
                        .file = "src/dte/migrations.zig",
                        .text = "return .{ .refused = objects_changed(db, state.applied) " ++
                            "orelse return state };",
                        .wrong = "_ = &objects_changed;\n    return state;",
                        .fails = .{
                            .file = migrations,
                            .name = "migrations: refused, tables that something else changed",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 31,
        .title = "A start never makes a database by itself",
        .claims = &.{
            .{
                .says = "A server started on a path with no database is refused, unless it was " ++
                    "told to make one.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "It makes a new, empty database and serves it. A path with a " ++
                        "mistake in it looks like all your rows are gone.",
                    .meanwhile = "When a site starts empty, look at the path of its database " ++
                        "first: the old one is still where it was.",
                    .waits = "the work on starts and backups, where it is decided",
                    .today = &.{
                        .{
                            .file = migrations,
                            .name = "migrations: a new database is made from schema.sql, with " ++
                                "every migration recorded",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 32,
        .title = "`backup` and `restore`: one moment, checked, never over a live database",
        .claims = &.{
            .{
                .says = "A command takes a backup of one moment and checks it, and another " ++
                    "puts it back.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "There is neither. A copy of the database's file made while the " ++
                        "server runs can be missing the last saves.",
                    .meanwhile = "Stop the server and copy the database with every file beside " ++
                        "it.",
                    .waits = "the work on starts and backups, where it is decided",
                },
            },
        },
    },
    .{
        .number = 33,
        .title = "For each statement, the tables it reads and writes are known",
        .claims = &.{
            .{
                .says = "Every table a statement reads or writes counts, through a view, a " ++
                    "trigger and a reference that cascades, so a live page is made again when " ++
                    "what it showed was saved.",
                .mistakes = &.{
                    .{
                        .file = storage,
                        .name = "tables: a join reads both tables; a read of no column reads " ++
                            "its table",
                    },
                    .{ .file = storage, .name = "tables: a view reads the tables beneath it" },
                    .{ .file = storage, .name = "tables: a trigger's writes are its statement's" },
                    .{
                        .file = storage,
                        .name = "tables: ON DELETE CASCADE writes the child table",
                    },
                    .{
                        .file = statement_cache,
                        .name = "statement cache: the tables are kept with the statement",
                    },
                    .{
                        .file = storage,
                        .name = "tables: a statement SQLite prepares again after a schema " ++
                            "change is captured again",
                    },
                    .{
                        .file = unit_guarantees,
                        .name = "guarantees: a key that is changed or taken away writes the " ++
                            "tables that name it",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_streams,
                        .name = "streams: a write to a table its page read sends it again, one " ++
                            "to another table does not",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = "c.SQLITE_DELETE,\n        c.SQLITE_DROP_TABLE,\n        " ++
                            "c.SQLITE_DROP_TEMP_TABLE,\n        => .{ .table = first, .write = " ++
                            "true },",
                        .wrong = "c.SQLITE_DROP_TABLE,\n        " ++
                            "c.SQLITE_DROP_TEMP_TABLE,\n        => .{ .table = first, .write = " ++
                            "true },",
                        .fails = .{
                            .file = storage,
                            .name = "tables: ON DELETE CASCADE writes the child table",
                        },
                    },
                },
            },
            .{
                .says = "Also SQLite's own table of counters, `sqlite_sequence`.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "A page that reads it is not made again when a counter moves.",
                    .meanwhile = "Do not read `sqlite_sequence`: use `max(id)`.",
                    .waits = "the counters' table counted as written, or refused",
                    .today = &.{
                        .{
                            .file = unit_guarantees,
                            .name = "guarantees: a counter SQLite keeps moves with no write of " ++
                                "its table",
                        },
                    },
                },
            },
        },
    },
    .{
        .number = 34,
        .title = "`check` runs your tests in seconds, each on a database of its own",
        .claims = &.{
            .{
                .says = "Each test starts with new tables, so what one saved is not seen by " ++
                    "the next, and two runs say the same.",
                .mistakes = &.{
                    .{
                        .file = project_check,
                        .name = "scaffolded project: check runs its handlers in the simulated " ++
                            "server, twice the same",
                    },
                },
                .correct = &.{
                    .{
                        .file = check_before,
                        .name = "check: a test of what the project has is let through",
                    },
                },
                .missing = .{
                    .kind = .not_proved,
                    .happens = "It holds, and is tested with a built project. Its break is not " ++
                        "written.",
                    .meanwhile = "Nothing to do.",
                    .waits = "a break",
                },
            },
            .{
                .says = "They take seconds.",
                .missing = .{
                    .kind = .not_proved,
                    .happens = "No test holds it to a time.",
                    .meanwhile = "Nothing to do. Say so when your tests take longer.",
                    .waits = "a number, and what is measured by it",
                },
            },
        },
    },
    .{
        .number = 35,
        .title = "Every failure above can be made to happen in a test",
        .claims = &.{
            .{
                .says = "In the framework's own tests a save that cannot be finished, a full " ++
                    "disk and a kill are made to happen.",
                .mistakes = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a request whose COMMIT returns an error is not " ++
                            "answered, and the server stops",
                    },
                    .{
                        .file = migrations,
                        .name = "migrations: refused, a full disk, which says how much room a " ++
                            "rebuild needs",
                    },
                    .{
                        .file = server_saves,
                        .name = "saves: a server killed right after its answers has every save " ++
                            "it answered",
                    },
                },
                .correct = &.{
                    .{
                        .file = sim_guarantees,
                        .name = "guarantees: a request whose COMMIT succeeds is answered",
                    },
                },
                .breaks = &.{
                    .{
                        .file = "src/dte/storage.zig",
                        .text = commit_refused_stops,
                        .wrong = commit_refused_ignored,
                        .fails = .{
                            .file = sim_guarantees,
                            .name = "guarantees: a request whose COMMIT returns an error is " ++
                                "not answered, and the server stops",
                        },
                    },
                },
            },
            .{
                .says = "In the tests of your application, `check`, you can make them happen " ++
                    "too.",
                .missing = .{
                    .kind = .not_so,
                    .happens = "You cannot. `check` can make a worker fail, and not the " ++
                        "database.",
                    .meanwhile = "Read what the failure page says of a save that failed: your " ++
                        "handler is not run again.",
                    .waits = "a design of its own",
                },
            },
        },
    },
};

// =====================================================================
// The page
// =====================================================================

pub const page_path = "docs/internal/database-guarantees.md";

/// The most bytes of the page: what a file of the repository may have
/// (tidy, "tidy no large blobs").
const page_size_max = 256 * 1024;

const Counts = std.EnumArray(State, u32);

fn claims_counted(floor_only: bool) Counts {
    var counts = Counts.initFill(0);
    for (&guarantees) |*guarantee| {
        if (floor_only and !guarantee.floor) continue;
        for (guarantee.claims) |*claim| counts.getPtr(claim.state()).* += 1;
    }
    return counts;
}

fn guarantees_counted(floor_only: bool) Counts {
    var counts = Counts.initFill(0);
    for (&guarantees) |*guarantee| {
        if (floor_only and !guarantee.floor) continue;
        counts.getPtr(guarantee.state()).* += 1;
    }
    return counts;
}

/// Write the page: what does not hold, what is not proved, then all.
pub fn page_write(writer: anytype) !void {
    try writer.writeAll(
        \\# What Kissly promises about your database
        \\
        \\Written from `src/database_guarantees.zig` by
        \\`zig build scripts -- guarantees --page`. Change the list, not this page.
        \\
        \\A promise is several claims. A claim holds when a test makes the mistake,
        \\another shows that correct code still works, and an edit that breaks the
        \\framework on purpose was caught by the first. What does not hold comes
        \\first, with what to do until it does.
        \\
        \\
    );
    try writer.writeAll("| | Held | In part | Open |\n|---|---|---|---|\n");
    inline for (.{
        .{ "The 35 promises", guarantees_counted(false) },
        .{ "Their claims", claims_counted(false) },
        .{ "The nine nobody can do without", guarantees_counted(true) },
        .{ "Their claims", claims_counted(true) },
    }) |row| {
        const counts: Counts = row[1];
        try writer.print("| {s} | {d} | {d} | {d} |\n", .{
            row[0], counts.get(.held), counts.get(.part), counts.get(.open),
        });
    }
    try writer.writeAll("\nThe nine are 1");
    for (floor[1..]) |number| try writer.print(", {d}", .{number});
    try writer.writeAll(". They are first in each part below.\n\n## What does not hold today\n\n");
    try missing_write(writer, .not_so);
    try writer.writeAll(
        \\## What is not proved
        \\
        \\The code does it, as far as reading it can say. Something that would show it is
        \\not here yet.
        \\
        \\
    );
    try missing_write(writer, .not_proved);
    try writer.writeAll("## Every promise, and its proof\n");
    for (&guarantees) |*guarantee| try guarantee_write(writer, guarantee);
}

fn missing_write(writer: anytype, kind: @FieldType(Missing, "kind")) !void {
    for ([_]bool{ true, false }) |floor_now| {
        for (&guarantees) |*guarantee| {
            if (guarantee.floor != floor_now) continue;
            for (guarantee.claims) |*claim| {
                const missing = claim.missing orelse continue;
                if (missing.kind != kind) continue;
                try writer.print("### {d}. {s}\n\n**{s}**\n\n", .{
                    guarantee.number, guarantee.title, claim.says,
                });
                try writer.print("- Today: {s}\n- Until then: {s}\n- Waits for: {s}.\n\n", .{
                    missing.happens, missing.meanwhile, missing.waits,
                });
            }
        }
    }
}

fn guarantee_write(writer: anytype, guarantee: *const Guarantee) !void {
    try writer.print("\n### {d}. {s}: {s}{s}\n\n", .{
        guarantee.number,
        guarantee.title,
        state_word(guarantee.state()),
        if (guarantee.floor) " (one of the nine)" else "",
    });
    for (guarantee.claims) |*claim| {
        try writer.print("- **{s}.** {s}\n", .{ state_word(claim.state()), claim.says });
        for (claim.mistakes) |proof| try test_write(writer, "the mistake", proof);
        for (claim.correct) |proof| try test_write(writer, "correct code", proof);
        for (claim.breaks) |*edit| {
            try writer.print("  - break: in `{s}`, caught by \"{s}\"\n", .{
                edit.file, edit.fails.name,
            });
        }
        const missing = claim.missing orelse continue;
        for (missing.today) |proof| try test_write(writer, "as it is today", proof);
    }
}

fn test_write(writer: anytype, what: []const u8, proof: Test) !void {
    try writer.print("  - {s}: \"{s}\" in `{s}`\n", .{ what, proof.name, proof.file });
}

fn state_word(state: State) []const u8 {
    return switch (state) {
        .held => "held",
        .part => "in part",
        .open => "open",
    };
}

test "guarantees: the page is written from the list" {
    const gpa = std.testing.allocator;
    var wanted: std.ArrayListUnmanaged(u8) = .empty;
    defer wanted.deinit(gpa);

    try page_write(wanted.writer(gpa));
    const page = try std.fs.cwd().readFileAlloc(gpa, page_path, page_size_max);
    defer gpa.free(page);

    if (std.mem.eql(u8, wanted.items, page)) return;
    std.debug.print("{s} is not what the list says. Write it again:\n" ++
        "  ./zig/zig build scripts -- guarantees --page\n", .{page_path});
    return error.PageStale;
}
