//! How the runs of `tiger-web check` end the workers their requests ask
//! for (`check_random.zig`, `check_random_steps.zig`): the list of each
//! worker's endings, made once before the runs, and which of them each
//! run gives first.
//!
//! A worker's own code does not run in `check`. What the application
//! meets of it is how it ended, so each ending is a place its mistakes
//! are looked for:
//!
//!   - `threw`, `no answer` and `timed out`, which run its failure
//!     action. They need no data, so every worker is ended in each of
//!     the three, whether a test ends it so or not.
//!   - Each action it names, with the data of a test that ends it so. An
//!     action no test ends it with is not played, and is named in the
//!     report: what a bank answers is not made up.
//!
//! The endings are dealt to the runs in turn. A run gives the one it was
//! dealt to the first of that worker it ends, and the next of them to
//! each it ends after. So every ending of every worker is planned in
//! some run, and a run that ends a worker as often as it has endings has
//! given it every one: nothing of it is left to chance. A check's runs
//! are more than twice a worker's endings, or its last ones are planned
//! once (`planned_twice`).

const std = @import("std");
const assert = std.debug.assert;
const check_random_inputs = @import("check_random_inputs.zig");

/// One way a worker's run ends.
pub const How = union(enum) {
    threw,
    no_answer,
    timed_out,
    /// An action the worker names, as a test that ends it so writes it.
    named: []const u8,

    /// As a step says it after `ends`.
    pub fn words(how: How) []const u8 {
        return switch (how) {
            .threw => "threw",
            .no_answer => "no answer",
            .timed_out => "timed out",
            .named => |action| action,
        };
    }
};

/// The three that run the failure action, in the order they are dealt.
const failed = [_]How{ .threw, .no_answer, .timed_out };

/// A worker as the build has it.
pub const Built = struct {
    name: []const u8,
    /// Its failure action.
    failure: []const u8,
    /// The actions it names.
    named: []const []const u8,
};

pub const Worker = struct {
    name: []const u8,
    failure: []const u8,
    /// The three failed ones, then each named action a test ends it with,
    /// in the build's order.
    endings: []const How,
    /// The named actions no test ends it with: not played.
    unshown: []const []const u8,
};

pub const Endings = struct {
    workers: []const Worker,

    /// `shown` are the ends of the written tests.
    pub fn make(
        arena: std.mem.Allocator,
        built: []const Built,
        shown: []const check_random_inputs.WorkerEnd,
    ) !Endings {
        const workers = try arena.alloc(Worker, built.len);
        for (workers, built) |*worker, *source| {
            assert(source.name.len > 0);
            assert(source.failure.len > 0);
            var endings: std.ArrayListUnmanaged(How) = .empty;
            var unshown: std.ArrayListUnmanaged([]const u8) = .empty;
            try endings.appendSlice(arena, &failed);
            for (source.named) |action| {
                if (shown_by_a_test(shown, source.name, action)) {
                    try endings.append(arena, .{ .named = action });
                } else {
                    try unshown.append(arena, action);
                }
            }
            assert(endings.items.len + unshown.items.len == failed.len + source.named.len);
            worker.* = .{
                .name = source.name,
                .failure = source.failure,
                .endings = endings.items,
                .unshown = unshown.items,
            };
        }
        return .{ .workers = workers };
    }

    fn shown_by_a_test(
        shown: []const check_random_inputs.WorkerEnd,
        worker: []const u8,
        action: []const u8,
    ) bool {
        for (shown) |*end| {
            if (end.ending != .named) continue;
            if (!std.mem.eql(u8, end.worker, worker)) continue;
            if (std.mem.eql(u8, end.ending.named.action.text, action)) return true;
        }
        return false;
    }

    /// Null for a name that is no worker's.
    pub fn index_of(endings: *const Endings, name: []const u8) ?u32 {
        for (endings.workers, 0..) |*worker, index| {
            if (std.mem.eql(u8, worker.name, name)) return @intCast(index);
        }
        return null;
    }

    /// Which of a worker's endings a run gives first: each in turn, run
    /// after run. Two workers begin at different places, so that the
    /// runs do not end them all alike.
    pub fn planned(endings: *const Endings, worker: u32, run: u32) u32 {
        const count: u32 = @intCast(endings.workers[worker].endings.len);
        assert(count >= failed.len);
        return (run +% worker) % count;
    }

    /// Whether every ending of every worker is planned in two of
    /// `runs_count` runs at least.
    pub fn planned_twice(endings: *const Endings, runs_count: u32) bool {
        for (endings.workers) |*worker| {
            if (worker.endings.len * 2 > runs_count) return false;
        }
        return true;
    }
};

const testing = std.testing;

fn test_shown(worker: []const u8, action: []const u8) check_random_inputs.WorkerEnd {
    return .{
        .worker = worker,
        .id = "order",
        .ending = .{ .named = .{ .action = .{ .text = action }, .data = null } },
        .data = null,
    };
}

const test_built = [_]Built{
    .{ .name = "charge", .failure = "charge_failed", .named = &.{ "charged", "declined" } },
    .{ .name = "mail", .failure = "mail_failed", .named = &.{"mailed"} },
};

test "random endings: every worker fails in three ways, and is named as a test shows" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const shown = [_]check_random_inputs.WorkerEnd{
        test_shown("charge", "declined"),
        // Another worker's: it shows nothing of `mail`.
        test_shown("charge", "mailed"),
        .{
            .worker = "mail",
            .id = "order",
            .ending = .{ .threw = .{ .text = "mail_failed" } },
            .data = null,
        },
    };
    const endings = try Endings.make(arena, &test_built, &shown);
    try testing.expectEqual(@as(usize, 2), endings.workers.len);

    const charge = &endings.workers[endings.index_of("charge").?];
    try testing.expectEqual(@as(usize, 4), charge.endings.len);
    try testing.expectEqualStrings("threw", charge.endings[0].words());
    try testing.expectEqualStrings("no answer", charge.endings[1].words());
    try testing.expectEqualStrings("timed out", charge.endings[2].words());
    try testing.expectEqualStrings("declined", charge.endings[3].words());
    try testing.expectEqual(@as(usize, 1), charge.unshown.len);
    try testing.expectEqualStrings("charged", charge.unshown[0]);

    // No test ends it by a name: the three failed ones all the same.
    const mail = &endings.workers[endings.index_of("mail").?];
    try testing.expectEqual(@as(usize, 3), mail.endings.len);
    try testing.expectEqualStrings("mailed", mail.unshown[0]);
    try testing.expectEqual(@as(?u32, null), endings.index_of("charged"));
}

test "random endings: each is dealt to two runs at least" {
    var arena_instance = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_instance.deinit();

    const arena = arena_instance.allocator();
    const shown = [_]check_random_inputs.WorkerEnd{
        test_shown("charge", "charged"),
        test_shown("charge", "declined"),
    };
    const endings = try Endings.make(arena, &test_built, &shown);
    const runs_count = 32;
    try testing.expect(endings.planned_twice(runs_count));
    try testing.expect(!endings.planned_twice(9));
    var alike: u32 = 0;
    for (endings.workers, 0..) |*worker, index| {
        const counts = try arena.alloc(u32, worker.endings.len);
        @memset(counts, 0);
        for (0..runs_count) |run| counts[endings.planned(@intCast(index), @intCast(run))] += 1;
        for (counts) |count| try testing.expect(count >= 2);
    }
    for (0..runs_count) |run| {
        if (endings.planned(0, @intCast(run)) == endings.planned(1, @intCast(run))) alike += 1;
    }
    // The two are not ended alike run after run.
    try testing.expect(alike < runs_count / 2);
}
