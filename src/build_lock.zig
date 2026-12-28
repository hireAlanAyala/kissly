//! One command at a time builds a project.
//!
//! `build`, `dev` and `check` write the same generated files in
//! `tigerweb/`, and what they start reads them after: the compiler, and
//! each process that loads the handlers. Two at once take each other's
//! half: the copy of the handlers `check` was making was put in place, or
//! removed, by `dev`, and both then said that a handler file "was moved
//! or deleted". So a command takes this lock before it writes, and holds
//! it until nothing it started reads them again: `dev` and `build` until
//! the server is compiled, `check` until its last test has run.
//!
//! An fcntl(2) lock, for three things it does: `check` becomes the
//! program that plays the tests (`exec`) and still holds it; the
//! processes a command starts do not, whatever they inherit; and it is
//! gone with the process that held it, however that ended. It is also
//! dropped when that process closes any descriptor of the file, so
//! nothing else opens it.

const std = @import("std");
const assert = std.debug.assert;

pub const path = "tigerweb/build.lock";

/// How often a command that waits asks again: what a person does not
/// notice.
const poll_ms = 50;

/// How long it waits before it says so: two saves apart, a build of the
/// other's is over sooner, and a line of it would tell nobody anything.
const silent_ms = 1000;

pub const BuildLock = struct {
    file: std.fs.File,

    /// Waits for the command that has it. Null when `stop` is set first.
    pub fn take(stop: ?*const std.atomic.Value(bool)) !?BuildLock {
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
            if (waited_ms == silent_ms) try holder_say(file);
            std.time.sleep(poll_ms * std.time.ns_per_ms);
        }
        return .{ .file = file };
    }

    comptime {
        assert(silent_ms % poll_ms == 0);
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

    fn holder_say(file: std.fs.File) !void {
        var held = whole_file();
        _ = try std.posix.fcntl(file.handle, std.posix.F.GETLK, @intFromPtr(&held));
        if (held.type == std.posix.F.UNLCK) return; // It ended just now.
        std.io.getStdErr().writer().print("note: another tiger-web command is at work in this " ++
            "project (process {d}): waiting for it to end\n", .{held.pid}) catch {};
    }

    fn whole_file() std.posix.Flock {
        return std.mem.zeroInit(std.posix.Flock, .{
            .type = std.posix.F.WRLCK,
            .whence = std.posix.SEEK.SET,
        });
    }
};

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
