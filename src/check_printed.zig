//! What the project's handlers print, of the step of a test that failed.
//! A `console.log` put in a handler is how most look for a mistake, and
//! the processes the tests are played on print into nothing: many tests
//! run beside each other's processes, and a passing test has nothing to
//! say.
//!
//! So the CALLs of that one step are given again to a process whose
//! output is a file, and what it adds to the file is what is shown
//! (`= printed:`). A handler is given the same and answers the same
//! (`check_again.zig`), so it prints the same. The process is one for all
//! the tests that fail, started by the first.
//!
//! What the SDK says of a CALL that failed is left out: it is above, in
//! the failure's own lines (`FRAMEWORK_REPLAY_QUIET`, framework-replay.ts).

const std = @import("std");
const assert = std.debug.assert;
const check_again = @import("check_again.zig");
const check_run = @import("check_run.zig");
const replay = @import("replay_command.zig");

/// The longest a CALL may take, in real time: it has been answered once
/// (`check_again.zig` gives it as long).
const call_timeout_ms = 30_000;

/// The most CALLs of one step that are given again: a request is one or
/// two, and a step of an hour runs a cron sixty times, which print alike.
const calls_max = 64;

/// The most that is read of what they printed: more than is shown of it
/// (`check_failure.lines_shown_max`), so that the count of the rest is
/// right but for a flood.
const size_max = 64 * 1024;

pub const Printed = struct {
    allocator: std.mem.Allocator,
    /// How the handlers are started, their output to `path`.
    handlers: []const u8,
    path: []const u8,
    process: ?replay.HandlersProcess = null,

    /// `runs` is the folder of the tests' runs, and `handlers` the
    /// command that is not told to say which asserts held.
    pub fn init(
        allocator: std.mem.Allocator,
        arena: std.mem.Allocator,
        runs: []const u8,
        handlers: []const u8,
    ) !Printed {
        // No test's own folder: a test's file has a name before its end.
        const path = try std.fs.path.join(arena, &.{ runs, ".printed" });
        return .{
            .allocator = allocator,
            .path = path,
            .handlers = try std.fmt.allocPrint(
                arena,
                "export FRAMEWORK_REPLAY_QUIET=1; exec >'{s}' 2>&1; {s}",
                .{ path, handlers },
            ),
        };
    }

    pub fn deinit(printed: *Printed) void {
        if (printed.process) |*process| _ = process.end() catch {};
        printed.process = null;
        std.fs.cwd().deleteFile(printed.path) catch {};
    }

    /// What the handlers print in `step`; null when nothing.
    pub fn of_step(
        printed: *Printed,
        arena: std.mem.Allocator,
        calls: *const check_run.Calls,
        step: u32,
    ) !?[]const u8 {
        var given: u32 = 0;
        var from: u64 = 0;
        for (calls.items.items) |*call| {
            if (call.step != step) continue;
            if (given == calls_max) break;
            if (given == 0) {
                if (printed.process == null and !try printed.start()) return null;
                // Not what the project's files print as they load.
                from = try printed.size();
            }
            given += 1;
            var deadline = try replay.Deadline.start(call_timeout_ms);
            const process = &printed.process.?;
            if (try check_again.Again.answer_get(process, call.call, &deadline) != null) continue;
            // It ended, or hangs. What it printed until then stands.
            const text = try printed.read(arena, from);
            printed.deinit();
            return text;
        }
        return if (given == 0) null else printed.read(arena, from);
    }

    /// False when the process ends before its READY: it has loaded the
    /// same files before, so that is the computer's doing, and no news of
    /// the test.
    fn start(printed: *Printed) !bool {
        assert(printed.process == null);
        printed.process = try replay.HandlersProcess.start(
            printed.allocator,
            printed.handlers,
            .held_back,
        );
        var deadline = try replay.Deadline.start(call_timeout_ms);
        switch (try printed.process.?.frame_receive(&deadline)) {
            .frame => return true,
            .ended, .late => {
                printed.deinit();
                return false;
            },
        }
    }

    fn size(printed: *const Printed) !u64 {
        return (try std.fs.cwd().statFile(printed.path)).size;
    }

    fn read(printed: *const Printed, arena: std.mem.Allocator, from: u64) !?[]const u8 {
        const file = try std.fs.cwd().openFile(printed.path, .{});
        defer file.close();

        const buffer = try arena.alloc(u8, size_max);
        const text = buffer[0..try file.preadAll(buffer, from)];
        return if (std.mem.trim(u8, text, &std.ascii.whitespace).len == 0) null else text;
    }
};
