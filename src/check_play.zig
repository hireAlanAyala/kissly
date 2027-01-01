//! What `kissly check` needs around the play of a test, a written one
//! (`check_main.zig`) or one it made (`check_random.zig`): handlers'
//! processes started ahead of it, and what is said of one that failed.
//! And what `repl` needs of it too (`repl.zig`), so that it reads the
//! project's tests and lists by the code `check` does: where they are
//! (`tests_list`, `lists_read`), a file's text (`file_read`), and the
//! texts the tests show (`shown_read`).

const std = @import("std");
const assert = std.debug.assert;
const App = @import("app.zig");
const check_before = @import("check_before.zig");
const check_failure = @import("check_failure.zig");
const check_folders = @import("check_folders.zig");
const check_lists = @import("check_lists.zig");
const check_names = @import("check_names.zig");
const check_notes = @import("check_notes.zig");
const check_refusal = @import("check_refusal.zig");
const check_run = @import("check_run.zig");
const check_shown = @import("check_shown.zig");
const check_steps = @import("check_steps.zig");
const command_error = @import("command_error.zig");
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
    refusals.names = check_names.of(App);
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

/// The project's written tests, and then each plugin's
/// (`check_folders.zig`), by path.
pub fn tests_list(arena: std.mem.Allocator) ![]const []const u8 {
    return files_list(arena, ".test", check_steps.tests_max) catch |err| switch (err) {
        error.FilesTooMany => error.TestsTooMany,
        else => err,
    };
}

fn files_list(arena: std.mem.Allocator, ending: []const u8, count_max: u32) ![]const []const u8 {
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    for (try check_folders.list(arena)) |folder| {
        try check_folders.files_add(arena, &paths, folder, ending, count_max);
    }
    return paths.items;
}

/// The texts that the project's tests show, and those of `paths`, which
/// may be elsewhere (`check_shown.zig`). A `hides` of a list a test plays
/// whose text is none of them is refused in the list.
pub fn shown_read(
    arena: std.mem.Allocator,
    paths: []const []const u8,
    lists: []check_lists.List,
) !check_shown.Shown {
    var shown: check_shown.Shown = .{ .arena = arena };
    for ([_][]const []const u8{ try tests_list(arena), paths }) |tests| {
        for (tests) |path| try shown.test_add(try file_read(arena, path));
    }
    for (lists) |*list| try shown.list_add(list);
    for (lists) |*list| {
        if (list.refusals.total > 0 or !shown.played.contains(list.name)) continue;
        if (list.written) |*written| try shown.refuse(written.steps, &list.refusals);
    }
    return shown;
}

/// The project's lists of steps, and then each plugin's, by path, each
/// checked against the project. Any test plays any of them, by its name:
/// the application's tests sign in with a plugin's list. Null when two
/// have one name, which is said.
pub fn lists_read(arena: std.mem.Allocator, storage: *App.Storage) !?[]check_lists.List {
    const paths = files_list(arena, lists_suffix, check_steps.lists_max) catch |err| switch (err) {
        error.FilesTooMany => return error.ListsTooMany,
        else => return err,
    };
    if (try list_twice_say(std.io.getStdErr().writer(), paths)) return null;

    const lists = try arena.alloc(check_lists.List, paths.len);
    for (lists, paths) |*list, path| {
        const base = std.fs.path.basename(path);
        list.* = .{
            .name = base[0 .. base.len - lists_suffix.len],
            .path = path,
            .content = try file_read(arena, path),
            .written = null,
            .values = &.{},
            .refusals = .{ .names = check_names.of(App) },
        };
        list.written = try check_steps.parse_list(arena, list.content, &list.refusals);
        if (!check_steps.name_valid(list.name)) list.refusals.add(
            .name_form,
            .{ .text = "" },
            "the file's name",
            "a test plays a list by it, `ann plays sign_in`: name the file with lowercase " ++
                "letters, digits and `_`, no digit first",
        );
        const written = &(list.written orelse continue);
        list.values = try check_lists.values_used(arena, written.steps);
        if (list.refusals.total > 0) continue;
        try check_before.BeforeType(App).check_list(
            arena,
            storage.db,
            written,
            list.values,
            &list.refusals,
        );
    }
    return lists;
}

const lists_suffix = ".steps";

/// Say that two lists have one name, when two have. A folder cannot hold
/// two of a name: one of them at least is a plugin's.
fn list_twice_say(stderr: anytype, paths: []const []const u8) !bool {
    for (paths, 0..) |path, index| {
        for (paths[0..index]) |other| {
            const name = std.fs.path.stem(path);
            if (!std.mem.eql(u8, std.fs.path.stem(other), name)) continue;
            assert(check_folders.plugin_of(path) != null);
            try command_error.write(stderr, .list_twice, "{s} and {s} have one name\n" ++
                "  = why: a test plays a list by its name, `ann plays {s}`, and it would play " ++
                "either\n" ++
                "  = help: name a plugin's list with the plugin's name first, `{s}_{s}.steps`, " ++
                "there and in the tests that play it\n", .{
                other, path, name, check_folders.plugin_of(path).?, name,
            });
            return true;
        }
    }
    return false;
}

test "check play: two lists of one name are refused, whoever's they are" {
    var said: std.ArrayListUnmanaged(u8) = .empty;
    defer said.deinit(std.testing.allocator);

    const writer = said.writer(std.testing.allocator);
    const mine = "tests/sign_in.steps";
    const theirs = "plugins/login/tests/login_sign_in.steps";
    try std.testing.expect(!try list_twice_say(writer, &.{ mine, theirs }));
    try std.testing.expectEqual(0, said.items.len);
    const same = "plugins/login/tests/sign_in.steps";
    try std.testing.expect(try list_twice_say(writer, &.{ mine, theirs, same }));
    try std.testing.expectStringStartsWith(said.items, "error[list_twice]: " ++ mine ++ " and " ++
        same ++ " have one name\n");
    try std.testing.expect(std.mem.indexOf(u8, said.items, "`login_sign_in.steps`") != null);
}

/// A test's file, or as much of a longer one as shows that it is: the
/// parser refuses it, by its size.
pub fn file_read(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const size = @min((try file.stat()).size, check_steps.file_size_max + 1);
    const content = try arena.alloc(u8, size);
    return content[0..try file.readAll(content)];
}

/// Whether whoever read what this program prints has gone: `kissly check
/// | head -1`. A write to standard output then fails with `BrokenPipe`,
/// which is no fault of the project or the machine, and nothing more can
/// be said to anyone. Asked of the descriptor itself, as a pipe to the
/// handlers' process can break too, and that one is a fault.
pub fn reader_gone() bool {
    var polled = [_]std.posix.pollfd{.{
        .fd = std.io.getStdOut().handle,
        .events = 0,
        .revents = 0,
    }};
    const ready = std.posix.poll(&polled, 0) catch return false;
    if (ready == 0) return false;
    return polled[0].revents & std.posix.POLL.ERR != 0;
}

/// Empty the folder `path`, a run's or `repl`'s, and make it when it
/// is not there. No link is followed on the way to it: a folder of the
/// project is emptied, never what a link in its place points to.
/// `error.FolderLinked` when a part of the path is a link, and
/// `error.FolderIsFile` when one is a file.
pub fn folder_empty(project: std.fs.Dir, path: []const u8) !void {
    assert(path.len > 0);
    assert(!std.fs.path.isAbsolute(path));
    var parent = try project.openDir(".", .{});
    defer parent.close();

    var parts = std.mem.tokenizeScalar(u8, path, '/');
    // Bounded: a part of the path each turn.
    while (parts.next()) |part| {
        assert(!std.mem.eql(u8, part, ".."));
        const last = parts.peek() == null;
        // A link in the folder's own place is taken away, not followed.
        if (last) try parent.deleteTree(part);
        parent.makeDir(part) catch |err| switch (err) {
            error.PathAlreadyExists => assert(!last),
            else => return err,
        };
        const next = parent.openDir(part, .{ .no_follow = true }) catch |err| switch (err) {
            // Not a folder: a link, or a file in a folder's place. The
            // link itself is asked, and nothing it points to.
            error.NotDir, error.SymLinkLoop => {
                const stat = try std.posix.fstatat(
                    parent.fd,
                    part,
                    std.posix.AT.SYMLINK_NOFOLLOW,
                );
                const linked = std.posix.S.ISLNK(stat.mode);
                return if (linked) error.FolderLinked else error.FolderIsFile;
            },
            else => return err,
        };
        parent.close();
        parent = next;
    }
}

test "check play: a folder is emptied, and no link on the way to it is followed" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // Made when it is not there, with the folders on the way to it.
    try folder_empty(tmp.dir, "framework/check/runs/repl");
    try tmp.dir.writeFile(.{ .sub_path = "framework/check/runs/repl/site.db", .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = "framework/check/runs/beside", .data = "x" });
    try folder_empty(tmp.dir, "framework/check/runs/repl");
    try std.testing.expectError(
        error.FileNotFound,
        tmp.dir.access("framework/check/runs/repl/site.db", .{}),
    );
    try tmp.dir.access("framework/check/runs/beside", .{});

    // A link in the folder's own place is taken away, and what it points
    // to is left as it is.
    try tmp.dir.makePath("other/repl");
    try tmp.dir.writeFile(.{ .sub_path = "other/repl/kept", .data = "x" });
    try tmp.dir.deleteTree("framework/check/runs/repl");
    try tmp.dir.symLink("../../../other/repl", "framework/check/runs/repl", .{});
    try folder_empty(tmp.dir, "framework/check/runs/repl");
    try tmp.dir.access("other/repl/kept", .{});
    try tmp.dir.writeFile(.{ .sub_path = "framework/check/runs/repl/site.db", .data = "x" });
    try std.testing.expectError(error.FileNotFound, tmp.dir.access("other/repl/site.db", .{}));

    // A link on the way: nothing behind it is touched.
    try tmp.dir.deleteTree("framework/check/runs");
    try tmp.dir.symLink("../../other", "framework/check/runs", .{});
    try std.testing.expectError(
        error.FolderLinked,
        folder_empty(tmp.dir, "framework/check/runs/repl"),
    );
    try tmp.dir.access("other/repl/kept", .{});

    // A file on the way is a file, and is not called a link.
    try tmp.dir.deleteFile("framework/check/runs");
    try tmp.dir.writeFile(.{ .sub_path = "framework/check/runs", .data = "x" });
    try std.testing.expectError(
        error.FolderIsFile,
        folder_empty(tmp.dir, "framework/check/runs/repl"),
    );
    try tmp.dir.access("framework/check/runs", .{});
}
