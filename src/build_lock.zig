//! One command at a time writes a project's build, and what plays long
//! plays a copy of it.
//!
//! `build`, `dev`, `check` and `replay` write the same generated files in
//! `framework/`, and what they start reads them after: the compiler, and
//! each process that loads the handlers. Two at once take each other's
//! half: the copy of the handlers `check` was making was put in place, or
//! removed, by `dev`, and both then said that a handler file "was moved
//! or deleted". So a command takes `build_path` before it writes, and
//! holds it until its server is compiled.
//!
//! No longer than that: a saved file is built at once, however long a
//! `check` or a `replay` goes on. Each of the two starts processes that
//! load the handlers to its end, and is of one version of them: it runs
//! a copy (`copy`), made while it holds the lock, in a folder it has a
//! lock of its own on for as long as it runs. A second `check` waits for
//! the first, whose folder it needs. A second `replay` takes another
//! folder (`replay_take`), as the first may be stopped in a debugger.
//!
//! An fcntl(2) lock, for three things it does: a command that becomes
//! another program (`exec`) still holds it; the processes it starts do
//! not, whatever they inherit; and it is gone with the process that held
//! it, however that ended. It is also dropped when that process closes
//! any descriptor of the file, so nothing else opens one.

const std = @import("std");
const assert = std.debug.assert;

const product = @import("product.zig");

pub const build_path = "framework/build.lock";
pub const check_path = "framework/check.lock";

/// Where `check` runs its copy.
pub const check_copy_path = "framework/check/build";

/// The variable that names a copy to the processes that load it
/// (`build_directory`, packages/ts/src/place.ts).
pub const copy_variable = "FRAMEWORK_BUILD";

/// The module the processes load, and the handlers it imports.
const module_name = "handlers.generated.ts";
const handlers_name = "run";

/// There when a project has an action, and was built.
pub const run_path = "framework/" ++ handlers_name;

/// The same of `check`'s copy.
pub const check_run_path = check_copy_path ++ "/" ++ handlers_name;

/// How many `replay`s run at once in a project; one more waits for the
/// last folder. What it bounds: the copies left there, which the next
/// replays write over. Why this number: each is a person's or an agent's,
/// and more than a few were left in a debugger and forgotten.
const replays_max = 8;

/// How many `benchmark`s run at once in a project; one more waits for the
/// last folder. What it bounds: the builds there, about 60 MB each, which
/// each run deletes at its end. Why this number: two at once disturb each
/// other's times, so more than a few were started by mistake.
const benchmarks_max = 4;

/// How often a command that waits asks again: what a person does not
/// notice.
const poll_ms = 50;

/// How long it waits before it says so: two saves apart, a build of the
/// other's is over sooner, and a line of it would tell nobody anything.
const silent_ms = 1000;

comptime {
    assert(silent_ms % poll_ms == 0);
}

pub const BuildLock = struct {
    file: std.fs.File,

    /// Waits for the command that has it. Null when `stop` is set first.
    pub fn take(path: []const u8, stop: ?*const std.atomic.Value(bool)) !?BuildLock {
        const file = try std.fs.cwd().createFile(path, .{ .truncate = false });
        errdefer file.close();

        var waited_ms: u64 = 0;
        while (!try taken(file)) : (waited_ms += poll_ms) {
            if (stop) |flag| {
                if (flag.load(.acquire)) {
                    file.close();
                    return null;
                }
            }
            if (waited_ms == silent_ms) try holder_say(file, path);
            std.time.sleep(poll_ms * std.time.ns_per_ms);
        }
        return .{ .file = file };
    }

    /// Null: another process has it, and it is not waited for.
    pub fn take_now(path: []const u8) !?BuildLock {
        const file = try std.fs.cwd().createFile(path, .{ .truncate = false });
        errdefer file.close();

        if (try taken(file)) return .{ .file = file };
        file.close();
        return null;
    }

    pub fn release(lock: BuildLock) void {
        lock.file.close();
    }

    /// Hold it through this process's `exec`, to its end.
    pub fn keep(lock: BuildLock) !void {
        _ = try std.posix.fcntl(lock.file.handle, std.posix.F.SETFD, 0);
    }

    fn taken(file: std.fs.File) !bool {
        const whole = whole_file();
        _ = std.posix.fcntl(
            file.handle,
            std.posix.F.SETLK,
            @intFromPtr(&whole),
        ) catch |err| switch (err) {
            error.Locked => return false,
            else => return err,
        };
        return true;
    }

    fn holder_say(file: std.fs.File, path: []const u8) !void {
        var held = whole_file();
        _ = try std.posix.fcntl(file.handle, std.posix.F.GETLK, @intFromPtr(&held));
        if (held.type == std.posix.F.UNLCK) return; // It ended just now.
        const what = if (std.mem.eql(u8, path, build_path))
            "another kissly command is building this project"
        else if (std.mem.eql(u8, path, check_path))
            "another `kissly check` or `kissly repl` is running in this project"
        else if (std.mem.startsWith(u8, path, benchmark_dir))
            std.fmt.comptimePrint("{d} `kissly benchmark` are running in this project, the " ++
                "last of them", .{benchmarks_max})
        else
            std.fmt.comptimePrint("{d} `kissly replay` are running in this project, the " ++
                "last of them", .{replays_max});
        std.io.getStdErr().writer().print("note: {s} (process {d}): waiting for it to end\n", .{
            what, held.pid,
        }) catch {};
    }

    fn whole_file() std.posix.Flock {
        return std.mem.zeroInit(std.posix.Flock, .{
            .type = std.posix.F.WRLCK,
            .whence = std.posix.SEEK.SET,
        });
    }
};

/// Makes `to` a copy of what loads as the handlers, from the build in
/// `framework/`, whose lock the caller holds. False when there is none: the
/// project's handlers are not this SDK's, or were never built.
pub fn copy(gpa: std.mem.Allocator, to: []const u8) !bool {
    const cwd = std.fs.cwd();
    try cwd.deleteTree(to);
    var from_dir = try cwd.openDir("framework", .{});
    defer from_dir.close();

    var handlers = from_dir.openDir(handlers_name, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer handlers.close();

    var to_dir = try cwd.makeOpenPath(to, .{});
    defer to_dir.close();

    from_dir.copyFile(module_name, to_dir, module_name, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    var to_handlers = try to_dir.makeOpenPath(handlers_name, .{});
    defer to_handlers.close();

    var walker = try handlers.walk(gpa);
    defer walker.deinit();

    // A folder comes before what is in it.
    while (try walker.next()) |entry| switch (entry.kind) {
        .directory => try to_handlers.makePath(entry.path),
        .file => try handlers.copyFile(entry.path, to_handlers, entry.path, .{}),
        // The build writes nothing else there.
        else => return error.BuildCopyUnknown,
    };
    return true;
}

/// The program of a project's Zig actions, in a build's `bin/` and in a
/// copy.
pub const actions_name = "actions";

/// `copy`, of a project of Zig: what runs its actions is one program,
/// built into `bin`. The compiler puts another in its place by renaming,
/// so the copy is whole.
pub fn copy_actions(bin: []const u8, to: []const u8) !void {
    const cwd = std.fs.cwd();
    try cwd.deleteTree(to);
    var to_dir = try cwd.makeOpenPath(to, .{});
    defer to_dir.close();

    var from_dir = try cwd.openDir(bin, .{});
    defer from_dir.close();

    try from_dir.copyFile(actions_name, to_dir, actions_name, .{});
}

/// A folder one command has for as long as it runs.
pub const Folder = struct {
    lock: BuildLock,
    path: [:0]const u8,
};

const replay_dir = "framework/replay";
pub const benchmark_dir = "framework/benchmark";
/// In a benchmark's folder: written when it is made. No other is deleted.
const benchmark_mark = "made-by-" ++ product.command ++ "-benchmark";

/// A folder no other `replay` that runs has, for `copy`.
pub fn replay_take() !Folder {
    return (try folder_take(replay_dir, replays_max, null)).?;
}

/// A folder no other `benchmark` that runs has: its whole build goes
/// there, so that `dev`, which serves from `framework/`, keeps its own.
/// Made empty, after what killed runs left is deleted. Null when `stop` is
/// set first; `PathAlreadyExists` when a folder is there that no run made.
pub fn benchmark_take(stop: *const std.atomic.Value(bool)) !?Folder {
    try benchmarks_left_delete();
    const folder = try folder_take(benchmark_dir, benchmarks_max, stop) orelse return null;
    errdefer folder.lock.release();

    // One killed while this waited for its folder.
    benchmark_delete(folder.path);
    try std.fs.cwd().makeDir(folder.path);
    var dir = try std.fs.cwd().openDir(folder.path, .{});
    defer dir.close();

    try dir.writeFile(.{ .sub_path = benchmark_mark, .data = "" });
    return folder;
}

/// The run ended: its build is deleted, and another may have the folder.
pub fn benchmark_give(folder: *const Folder) void {
    assert(std.mem.startsWith(u8, folder.path, benchmark_dir));
    benchmark_delete(folder.path);
    folder.lock.release();
}

/// Delete the builds of runs that were killed: marked, and locked by
/// nobody.
fn benchmarks_left_delete() !void {
    inline for (0..benchmarks_max) |index| {
        const path = std.fmt.comptimePrint(benchmark_dir ++ "/{d}", .{index});
        const opened = std.fs.cwd().openFile(path ++ ".lock", .{ .mode = .read_write });
        if (opened) |file| {
            defer file.close();

            if (try BuildLock.taken(file)) benchmark_delete(path);
        } else |_| {}
    }
}

/// Delete the folder when its mark says that a run made it. The lock is
/// held by the caller.
fn benchmark_delete(path: []const u8) void {
    var dir = std.fs.cwd().openDir(path, .{}) catch return;
    const ours = if (dir.access(benchmark_mark, .{})) |_| true else |_| false;
    dir.close();
    if (ours) std.fs.cwd().deleteTree(path) catch {};
}

fn folder_take(
    comptime dir: []const u8,
    comptime folders_max: u32,
    stop: ?*const std.atomic.Value(bool),
) !?Folder {
    comptime assert(folders_max >= 1);
    try std.fs.cwd().makePath(dir);
    inline for (0..folders_max) |index| {
        const path = std.fmt.comptimePrint(dir ++ "/{d}", .{index});
        const lock_path = path ++ ".lock";
        if (index == folders_max - 1) {
            const lock = try BuildLock.take(lock_path, stop) orelse return null;
            return .{ .lock = lock, .path = path };
        }
        const file = try std.fs.cwd().createFile(lock_path, .{ .truncate = false });
        errdefer file.close();

        if (try BuildLock.taken(file)) return .{ .lock = .{ .file = file }, .path = path };
        file.close();
    }
    comptime unreachable;
}

test "build lock: a benchmark's folder is its own, and a person's is not deleted" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const before = try std.fs.cwd().openDir(".", .{});
    try tmp.dir.setAsCwd();
    defer before.setAsCwd() catch unreachable;

    var stop = std.atomic.Value(bool).init(false);
    const first = (try benchmark_take(&stop)).?;
    try std.testing.expectEqualStrings(benchmark_dir ++ "/0", first.path);
    try tmp.dir.access(benchmark_dir ++ "/0/" ++ benchmark_mark, .{});
    benchmark_give(&first);
    const gone = tmp.dir.access(benchmark_dir ++ "/0", .{});
    try std.testing.expectError(error.FileNotFound, gone);

    // Two killed runs: the next deletes what both left.
    inline for (.{ "/0", "/2" }) |name| {
        try tmp.dir.makePath(benchmark_dir ++ name);
        const mark = benchmark_dir ++ name ++ "/" ++ benchmark_mark;
        try tmp.dir.writeFile(.{ .sub_path = mark, .data = "" });
        try tmp.dir.writeFile(.{ .sub_path = benchmark_dir ++ name ++ "/old", .data = "" });
        try tmp.dir.writeFile(.{ .sub_path = benchmark_dir ++ name ++ ".lock", .data = "" });
    }
    const second = (try benchmark_take(&stop)).?;
    const old = tmp.dir.access(benchmark_dir ++ "/0/old", .{});
    try std.testing.expectError(error.FileNotFound, old);
    const left = tmp.dir.access(benchmark_dir ++ "/2", .{});
    try std.testing.expectError(error.FileNotFound, left);
    benchmark_give(&second);

    // One with no mark is a person's.
    try tmp.dir.makePath(benchmark_dir ++ "/0");
    try tmp.dir.writeFile(.{ .sub_path = benchmark_dir ++ "/0/mine.txt", .data = "" });
    try std.testing.expectError(error.PathAlreadyExists, benchmark_take(&stop));
    try tmp.dir.access(benchmark_dir ++ "/0/mine.txt", .{});
}

test "build lock: another process is not given it too" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const file = try tmp.dir.createFile("build.lock", .{ .read = true });
    defer file.close();

    // A process's own lock is no other's: a child asks.
    try std.testing.expect(try BuildLock.taken(file));
    const pid = try std.posix.fork();
    if (pid == 0) {
        const other = tmp.dir.openFile("build.lock", .{ .mode = .read_write }) catch
            std.posix.exit(3);
        const got = BuildLock.taken(other) catch std.posix.exit(4);
        std.posix.exit(@intFromBool(got));
    }
    const status = std.posix.waitpid(pid, 0).status;
    try std.testing.expectEqual(0, std.posix.W.EXITSTATUS(status));
}
