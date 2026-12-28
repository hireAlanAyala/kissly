//! What `tiger-web check` needs around the play of a test, a written one
//! (`check_main.zig`) or one it made (`check_random.zig`): handlers'
//! processes started ahead of it, and what is said of one that failed.

const std = @import("std");
const assert = std.debug.assert;
const App = @import("app.zig");
const check_before = @import("check_before.zig");
const check_failure = @import("check_failure.zig");
const check_lists = @import("check_lists.zig");
const check_notes = @import("check_notes.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_steps = @import("check_steps.zig");
const data_folder = @import("data_folder.zig");
const replay = @import("replay_command.zig");

/// The most handlers' processes started before their test is played:
/// each takes the tenths of a second of a Node start, on a core of its
/// own. More than the cores would start no sooner, and past 8 they are
/// ready sooner than the tests before them are played.
const processes_ahead_max = 8;

/// The handlers' processes started before they are needed: a test is
/// given one that has loaded the project, and no test waits for the one
/// of the test before it.
pub const Ahead = struct {
    /// The tests with no process yet.
    tests_left: u32,
    /// A ring: the oldest is the next taken.
    processes: [processes_ahead_max]replay.HandlersProcess = undefined,
    first: u32 = 0,
    count: u32 = 0,

    pub fn take(ahead: *Ahead, allocator: std.mem.Allocator, handlers: []const u8) !replay
        .HandlersProcess {
        const cores: u32 = @intCast(@min(std.Thread.getCpuCount() catch 1, processes_ahead_max));
        // One more than are kept: the one this test takes.
        while (ahead.count < cores and ahead.tests_left > 0) {
            const place = (ahead.first + ahead.count) % processes_ahead_max;
            ahead.processes[place] =
                try replay.HandlersProcess.start(allocator, handlers, .held_back);
            ahead.count += 1;
            ahead.tests_left -= 1;
        }
        assert(ahead.count > 0);
        const process = ahead.processes[ahead.first];
        ahead.first = (ahead.first + 1) % processes_ahead_max;
        ahead.count -= 1;
        return process;
    }

    /// The numbers of those kept.
    pub fn numbers(ahead: *const Ahead, arena: std.mem.Allocator) ![]const std.posix.pid_t {
        const found = try arena.alloc(std.posix.pid_t, ahead.count);
        for (found, ahead.first..) |*number, place| {
            number.* = ahead.processes[place % processes_ahead_max].child.id;
        }
        return found;
    }

    /// Those no test took: the run stopped before it.
    pub fn deinit(ahead: *Ahead) void {
        while (ahead.count > 0) : (ahead.count -= 1) {
            _ = ahead.processes[ahead.first].end() catch {};
            ahead.first = (ahead.first + 1) % processes_ahead_max;
        }
    }
};

pub const TestRead = struct {
    /// The lists it plays, one for each line that does.
    plays: []const *const check_lists.List,
    /// Null when it was refused, or plays a list that was: it has no
    /// refusal of its own then, as the list's are said.
    written: ?check_steps.Test,
};

/// The test `content` holds, checked against the project, whose tables
/// `storage` has, and with the steps of the lists it plays in their
/// place.
pub fn test_read(
    arena: std.mem.Allocator,
    storage: *App.Storage,
    lists: []const check_lists.List,
    content: []const u8,
    refusals: *check_refusal.Refusals,
) !TestRead {
    const written = try check_steps.parse(arena, content, refusals) orelse {
        return .{ .plays = &.{}, .written = null };
    };
    try check_before.BeforeType(App).check(arena, storage.db, lists, &written, refusals);
    var plays: std.ArrayListUnmanaged(*const check_lists.List) = .empty;
    for (written.steps) |*step| {
        if (step.action != .plays) continue;
        const list = check_lists.find(lists, step.action.plays.list.text) orelse continue;
        try plays.append(arena, list);
    }
    const sound = refusals.total == 0 and for (plays.items) |list| {
        if (list.refusals.total > 0) break false;
    } else true;
    return .{
        .plays = plays.items,
        .written = if (sound) try check_lists.expand(arena, lists, &written, refusals) else null,
    };
}

/// Write why a test failed, from what its run left in `data`.
pub fn failure_write(
    arena: std.mem.Allocator,
    file: *const check_notes.File,
    data: []const u8,
    result: *const check_run.Result,
    failure: *const check_failure.Failure,
    keep: ?[]const u8,
) !void {
    const db = try data_folder.database_path(arena, data);
    const log_path = try std.mem.concat(arena, u8, &.{ db, ".wal" });
    const log_size = result.steps[result.steps.len - 1].log_end;
    // To where the last step left it: a server that stops writes what
    // its workers came to.
    const log = try arena.alloc(u8, log_size);
    const log_file = try std.fs.cwd().openFile(log_path, .{});
    defer log_file.close();

    if (try log_file.readAll(log) != log_size) return error.LogCutShort;
    // Written at once: seen as its test ends, whatever comes after.
    var stdout = std.io.bufferedWriter(std.io.getStdOut().writer());
    try check_failure.write(stdout.writer(), &.{
        .file = .{ .path = file.path, .content = file.content },
        .written = &file.written,
        .steps = result.steps,
        .log_start = result.log_start,
        .log = log,
        .data = data,
        .keep = keep,
    }, failure);
    try stdout.flush();
}
