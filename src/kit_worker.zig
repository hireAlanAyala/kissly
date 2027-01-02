//! The kit asks an adapter's worker how its runs end (`says-worker`).
//!
//! The adapter's worker command, as `kissly check` runs a project's own
//! (`check_worker_standin.zig`): one command a line to its standard input, one
//! answer a line from the descriptor in `FRAMEWORK_WORKER_RUN_FD`. The worker
//! is the kit's, `.end_run`, in the folder `worker` of the adapter's copy of
//! the kit's app: told `named` it names `.run_ended` with the text it was
//! given, and told `unsaid` it returns and names nothing. It waits for
//! nothing and reads nothing, so whatever else its process says is an error.

const std = @import("std");
const assert = std.debug.assert;
const forms = @import("kit_forms.zig");

/// The folder of the worker and its actions, in the copy of the kit's app.
pub const folder = "worker";

const worker_name = "end_run";
const action_name = "run_ended";

/// What a run that named none is told its reason is: the server's words
/// (`protocol.worker_named_none_text`), written again here, since the kit
/// imports nothing of the server's rules and holds each language to these.
const named_none_text = "returned without naming an action";

const fd_variable = "FRAMEWORK_WORKER_RUN_FD";
const now_variable = "FRAMEWORK_WORKER_RUN_NOW";

/// The time the worker is told: any, and the same in every run.
const now_ms = 1_800_000_000_000;
/// The worker's own `// timeout` in the kit's app.
const timeout_ms = 30_000;
/// The id a run is given: not zero, which is no id.
const id_text = "0123456789abcdef0123456789abcdef";

/// An answer is waited for this long: a process that loads a compiler for
/// its language takes seconds on a busy machine, and a run none.
const line_limit_ms = 60_000;
/// A line is a run's end with the kit's short text, or a word of the
/// protocol. A longer one is not of this worker.
const line_size_max = 16 * 1024;
/// The lines one run may say. A process asks `idle` until it is told twice
/// that nothing is on its way; a run that does nothing says a handful.
const lines_max = 1_000;

pub const Options = struct {
    arena: std.mem.Allocator,
    /// The adapter's command (`App.worker`).
    command: []const u8,
    /// The folder it is run in: the built copy of `folder`.
    cwd: []const u8,
    env: *std.process.EnvMap,
};

/// The three runs, in one process: one that names, one that returns and
/// names none, and one that names again. Null, or what was not as the rule
/// says.
pub fn ask(options: *const Options) !?[]const u8 {
    assert(options.command.len > 0);
    const arena = options.arena;
    var process = Process.start(options) catch |err| {
        return print(arena, "the worker command could not be started: {s}", .{@errorName(err)});
    };
    defer process.kill();

    process.ready() catch |err| return process.why("it was started", err);
    for ([_]bool{ true, false, true }, 0..) |names, turn| {
        const text = print(arena, "said by run {d}", .{turn});
        const what = if (names) "a run that names an action" else "a run that returned and " ++
            "named no action";
        const end = process.run(if (names) "named" else "unsaid", text) catch |err| {
            return process.why(what, err);
        };
        if (names) {
            if (!std.mem.eql(u8, end.kind, "named")) {
                return print(arena, "{s} ended as `{s}`: {s}", .{ what, end.kind, end.text });
            }
            if (!std.mem.eql(u8, end.action, action_name) or
                std.mem.indexOf(u8, end.data, text) == null)
            {
                return print(arena, "{s} was carried as `{s}` with {s}", .{
                    what, end.action, end.data,
                });
            }
        } else {
            if (!std.mem.eql(u8, end.kind, "threw")) {
                return print(arena, "{s} ended as `{s}`, and not as one that failed", .{
                    what, end.kind,
                });
            }
            if (std.mem.indexOf(u8, end.text, named_none_text) == null) {
                return print(arena, "{s} failed, and its reason is not `{s}`: {s}", .{
                    what, named_none_text, end.text,
                });
            }
        }
    }
    return null;
}

/// What the process says: one of these fields a line. Any other is not of
/// a worker that only ends.
const Said = struct {
    ready: ?bool = null,
    load_failed: ?[]const u8 = null,
    idle: ?u64 = null,
    settled: ?bool = null,
    end: ?End = null,
};

const End = struct {
    kind: []const u8,
    action: []const u8 = "",
    data: []const u8 = "",
    text: []const u8 = "",
};

const Process = struct {
    arena: std.mem.Allocator,
    child: std.process.Child,
    answers: std.posix.fd_t,
    /// What came and is not read: the start of the next line.
    buffer: std.ArrayListUnmanaged(u8) = .{},
    /// The line that could not be taken for what was asked.
    unread: []const u8 = "",

    fn start(options: *const Options) !Process {
        // Both ends close on exec but the one the child writes to.
        const fds = try std.posix.pipe2(.{ .CLOEXEC = true });
        errdefer std.posix.close(fds[0]);
        defer std.posix.close(fds[1]);

        _ = try std.posix.fcntl(fds[1], std.posix.F.SETFD, 0);
        const arena = options.arena;
        try options.env.put(fd_variable, print(arena, "{d}", .{fds[1]}));
        try options.env.put(now_variable, print(arena, "{d}", .{now_ms}));
        const script = print(arena, "exec >\"$KIT_LOG\" 2>&1\n{s}", .{options.command});
        var child = std.process.Child.init(&.{ "sh", "-c", script }, arena);
        child.cwd = options.cwd;
        child.env_map = options.env;
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        child.pgid = 0;
        try child.spawn();
        return .{ .arena = arena, .child = child, .answers = fds[0] };
    }

    fn ready(process: *Process) !void {
        const said = try process.line();
        if (said.ready == null) return error.Unasked;
    }

    fn run(process: *Process, at: []const u8, text: []const u8) !End {
        const arena = process.arena;
        const data = try std.json.stringifyAlloc(arena, .{ .at = at, .text = text }, .{});
        try process.say(.{ .run = .{
            .worker = worker_name,
            .id = id_text,
            .data = data,
            .now = @as(u64, now_ms),
            .timeout = @as(u32, timeout_ms),
        } });
        var end: ?End = null;
        for (0..lines_max) |_| {
            const said = try process.line();
            if (said.idle) |question| {
                // Nothing outside is on its way to it, now as before.
                try process.say(.{ .quiet = .{ .question = question, .activity = @as(u32, 0) } });
            } else if (said.end) |ended| {
                if (end != null) return error.Unasked;
                end = ended;
            } else if (said.settled != null) {
                return end orelse error.Unasked;
            } else return error.Unasked;
        }
        return error.Endless;
    }

    fn say(process: *Process, command: anytype) !void {
        const text = try std.json.stringifyAlloc(process.arena, command, .{});
        const stdin = process.child.stdin.?;
        stdin.writeAll(text) catch return error.Ended;
        stdin.writeAll("\n") catch return error.Ended;
    }

    fn line(process: *Process) !Said {
        const started = std.time.milliTimestamp();
        // Each turn reads at least a byte of a line that has a most, or
        // waits a part of a wait that has one.
        while (true) {
            if (std.mem.indexOfScalar(u8, process.buffer.items, '\n')) |at| {
                const text = try process.arena.dupe(u8, process.buffer.items[0..at]);
                process.buffer.replaceRangeAssumeCapacity(0, at + 1, "");
                process.unread = text;
                return std.json.parseFromSliceLeaky(Said, process.arena, text, .{}) catch {
                    return error.Unasked;
                };
            }
            if (process.buffer.items.len > line_size_max) return error.Endless;
            const waited = std.time.milliTimestamp() - started;
            if (waited > line_limit_ms) return error.Late;
            var fds = [_]std.posix.pollfd{.{
                .fd = process.answers,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            if (try std.posix.poll(&fds, 100) == 0) continue;
            var chunk: [1024]u8 = undefined;
            const count = try std.posix.read(process.answers, &chunk);
            if (count == 0) return error.Ended;
            try process.buffer.appendSlice(process.arena, chunk[0..count]);
        }
    }

    fn why(process: *const Process, what: []const u8, err: anyerror) []const u8 {
        return print(process.arena, "{s}: {s}", .{ what, switch (err) {
            error.Ended => "the worker's process ended",
            error.Late => "the worker's process said nothing for a minute",
            error.Endless => "the worker's process did not say how the run ended",
            error.Unasked => print(process.arena, "the worker's process said {s}", .{
                process.unread,
            }),
            else => @errorName(err),
        } });
    }

    fn kill(process: *Process) void {
        if (process.child.stdin) |stdin| stdin.close();
        process.child.stdin = null;
        std.posix.close(process.answers);
        std.posix.kill(-process.child.id, std.posix.SIG.KILL) catch {};
        _ = std.posix.waitpid(process.child.id, 0);
    }
};

/// The finding of an adapter with no worker at all: why is its author's
/// word, and no evidence.
pub fn absent(arena: std.mem.Allocator, reason: []const u8) forms.Finding {
    assert(reason.len > 0);
    return .{ .verdict = .declared, .words = print(
        arena,
        "not asked: the adapter runs no workers, and its author says why: {s}",
        .{reason},
    ) };
}

fn print(arena: std.mem.Allocator, comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(arena, format, args) catch @panic("out of memory");
}

/// A worker command made of `sh`: `says` is what it writes after each run.
fn test_ask(says_named: []const u8, says_unsaid: []const u8) !?[]const u8 {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var env = try std.process.getEnvMap(arena);
    try env.put("KIT_LOG", "/dev/null");
    const command = print(arena,
        \\say() {{ printf '%s\n' "$1" >&"$FRAMEWORK_WORKER_RUN_FD"; }}
        \\say '{{"ready":true}}'
        \\turn=0
        \\while read -r line; do
        \\  case "$line" in
        \\    *unsaid*) say '{s}' ;;
        \\    *) say '{s}'"said by run $turn"'"}}}}' ;;
        \\  esac
        \\  say '{{"settled":true}}'
        \\  turn=$((turn + 1))
        \\done
    , .{ says_unsaid, says_named });
    const found = try ask(&.{
        .arena = arena,
        .command = command,
        .cwd = try tmp.dir.realpathAlloc(arena, "."),
        .env = &env,
    }) orelse return null;
    return try std.testing.allocator.dupe(u8, found);
}

test "kit: a worker's run that named none has failed in the server's words, or is not met" {
    const named = "{\"end\":{\"kind\":\"named\",\"action\":\"run_ended\",\"data\":\"";
    const other = "{\"end\":{\"kind\":\"named\",\"action\":\"run_failed\",\"data\":\"";
    const threw = "{\"end\":{\"kind\":\"threw\",\"text\":\"" ++ named_none_text ++ "\"}}";
    try std.testing.expectEqual(null, try test_ask(named, threw));
    const cases = [_][3][]const u8{
        .{ named, "{\"end\":{\"kind\":\"none\"}}", "ended as `none`, and not as one that failed" },
        .{ named, "{\"end\":{\"kind\":\"threw\",\"text\":\"no\"}}", "its reason is not" },
        .{ other, threw, "was carried as `run_failed`" },
        .{ named, "{\"settled\":true}", "the worker's process said" },
        .{ named, "{\"query\":1}", "the worker's process said" },
    };
    for (cases) |case| {
        const words = (try test_ask(case[0], case[1])).?;
        defer std.testing.allocator.free(words);

        if (std.mem.indexOf(u8, words, case[2]) == null) {
            std.debug.print("found: {s}\nwanted: {s}\n", .{ words, case[2] });
            return error.TestUnexpectedResult;
        }
    }
}
