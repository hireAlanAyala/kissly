//! Hands the builds a project left (`compile_record.zig`) to the
//! application that keeps them (`packages/compiler`).
//!
//! A process of its own, started after a build that left one and waited for by
//! nobody (`feed_start`). It starts the application on the project's record,
//! gives it each build, the oldest first, and stops it. One at a time in a
//! project: another ends at once, and the one that works looks again before
//! it ends. A build that comes after that look waits for the next build's.
//!
//! It may be killed at any moment. A build's file is deleted once the
//! application has sealed the build, so the next process hands it on again:
//! under the same id, which follows from the file (`record.build_id`), so a
//! build that was cut short is gone on with, and one that was sealed already
//! is not kept twice (`build_sealed`). Nothing reads a build that was cut
//! short. Twice is possible in one case, and harmless: the application lost
//! a file while it was given the build, the orchestrator began a second one
//! under a random id, and the process was killed after that was sealed.
//!
//! The server it starts ends with it, however it ends
//! (`PR_SET_PDEATHSIG`): one left behind would hold the record's database, and
//! every process after it would be refused.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const posix = std.posix;

const build_lock = @import("build_lock.zig");
const compile_way = @import("compile_way.zig");
const emit = @import("compile").emit;
const facts = @import("compile").facts;
const orchestrator = @import("compile_orchestrator.zig");
const place = @import("compile_record_place.zig");
const record = @import("compile_record.zig");
const toolchain = @import("toolchain.zig");
const watch = @import("compile_record_watch.zig");

const BuildLock = build_lock.BuildLock;

/// The argument this program is started with for it: no command of a user's,
/// and in no help.
pub const argument = "__feed";
/// For a test: the process kills itself at this step, from 1.
const argument_stop = "--stop-at=";

/// The program that serves the application, in its folder.
const server_path = "framework/bin/server";

/// What a server needs of its project where it is started: which folder that
/// is, and the program of its actions. The application is served from the
/// record's folder, where these are links to its own. So its data has a
/// short name (a socket's path holds 107 bytes, and a project may lie deep),
/// and it does not take the project around it for its own.
const app_links = [_][]const u8{ ".framework", "framework" };

/// How long the application may take to start, one build to be handed on,
/// and the application to stop, before this process is ended by its alarm.
/// A build of a thousand actions is some seconds. A server that does not
/// answer is then tried again after the next build, `record.tries_max` times.
const step_time_max_s = 5 * std.time.s_per_min;

/// The builds one process hands on. Some are made while it works; were they
/// made faster than it hands them on, it would never end.
const builds_max = 4 * record.spool_files_max;

/// The application's data on the disk. Its log only grows (docs/plans/todo.md,
/// "the write-ahead log"), and a build is some kilobytes: over this the whole
/// record is begun again, which costs what was asked of it and no build.
const data_bytes_max = 256 * 1024 * 1024;

/// The process started last, which is a zombie until it is waited for:
/// `kissly dev` starts one at each save.
var process_last: posix.pid_t = 0;

/// Start the process, and go on.
pub fn feed_start(gpa: std.mem.Allocator) void {
    if (builtin.os.tag != .linux) return;
    if (process_last > 0) {
        const waited = posix.waitpid(process_last, posix.W.NOHANG);
        // It works still, and looks for more before it ends.
        if (waited.pid == 0) return;
        process_last = 0;
    }
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const program = std.fs.selfExePath(&buffer) catch return;
    var child = std.process.Child.init(&.{ program, argument }, gpa);
    child.stdin_behavior = .Ignore;
    // What it says is in its log, which it opens itself: one that held the
    // output of this command would have whoever reads that wait for it.
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    child.spawn() catch return; // The next build starts another.
    process_last = child.id;
}

/// Whether this process was started to do it, and did. In the project's
/// folder.
pub fn feed_asked(gpa: std.mem.Allocator, arguments: []const [*:0]const u8) bool {
    if (arguments.len == 0) return false;
    if (!std.mem.eql(u8, std.mem.span(arguments[0]), argument)) return false;
    if (builtin.os.tag != .linux) return true;
    var steps: Steps = .{};
    if (arguments.len > 1) {
        const given = std.mem.span(arguments[1]);
        if (!std.mem.startsWith(u8, given, argument_stop)) return true;
        steps.stop_at = std.fmt.parseInt(u32, given[argument_stop.len..], 10) catch return true;
    }
    feed(gpa, &steps) catch |err| log("stopped: {s}", .{@errorName(err)});
    return true;
}

/// Where a test has the process killed: each thing it does that is seen from
/// outside is a step, and so is each request.
const Steps = struct {
    done: std.atomic.Value(u32) = .init(0),
    stop_at: ?u32 = null,

    /// By any of the threads that send.
    fn next(steps: *Steps) void {
        const step = steps.done.fetchAdd(1, .monotonic) + 1;
        if (steps.stop_at != step) return;
        // The process, and not this thread alone.
        posix.kill(std.os.linux.getpid(), posix.SIG.KILL) catch unreachable;
    }
};

/// The requests, each a step before it is sent.
const Counted = struct {
    sender: orchestrator.Sender,
    steps: *Steps,

    fn send(
        context: *anyopaque,
        arena: std.mem.Allocator,
        method: orchestrator.Method,
        path: []const u8,
        body: []const u8,
    ) error{ SendFailed, OutOfMemory }![]const u8 {
        const counted: *Counted = @ptrCast(@alignCast(context));
        counted.steps.next();
        return counted.sender.send_fn(counted.sender.context, arena, method, path, body);
    }
};

fn feed(gpa: std.mem.Allocator, steps: *Steps) !void {
    // Of no terminal: one that is closed, or a Ctrl-C there, ends the
    // command, and not this.
    _ = std.os.linux.syscall0(.setsid);

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var cache = try toolchain.cache_open(arena);
    defer cache.dir.close();

    const id = place.pointer_read(cache.dir) orelse return;
    var folder = try record.folder_open(arena, id);
    defer folder.close();

    {
        const file = try record.log_open(folder);
        defer file.close();

        try posix.dup2(file.handle, posix.STDERR_FILENO);
    }
    const lock_path = try std.fs.path.join(arena, &.{ record.folder_all, &id, record.lock_name });
    const lock = try BuildLock.take_now(lock_path) orelse return;
    defer lock.release();

    steps.next();
    toolchain.alarm_own();
    alarm_set();
    var spool = try folder.makeOpenPath(record.spool_name, .{ .iterate = true });
    defer spool.close();

    if ((try record.names_read(arena, spool)).len == 0) return;
    try data_bound(arena, folder);
    try watch.log_bound();

    const app = try std.fs.path.join(arena, &.{ cache.path, place.app_prefix ++ id });
    for (app_links) |name| {
        const target = try std.fs.path.join(arena, &.{ app, name });
        folder.symLink(target, name, .{}) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }
    var server = try Server.start(arena, app, folder);
    defer server.stop();

    steps.next();
    for (0..builds_max) |_| {
        // The oldest, listed again each time: a build may have come, or gone.
        const names = try record.names_read(arena, spool);
        if (names.len == 0) return;
        alarm_set();
        if (!try build_feed(gpa, &id, folder, spool, names[0], server.port, steps)) return;
        steps.next();
    }
}

/// Begun anew for each build: what it bounds is one step.
fn alarm_set() void {
    _ = std.c.alarm(step_time_max_s);
}

/// Hand one build on. False: the application does not answer, and the build
/// waits for the next process.
fn build_feed(
    gpa: std.mem.Allocator,
    app: *const place.Id,
    folder: std.fs.Dir,
    spool: std.fs.Dir,
    name: record.Name,
    port: u16,
    steps: *Steps,
) !bool {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    if (name.tries >= record.tries_max) {
        log("{d}: given up after {d} tries", .{ name.time_ms, name.tries });
        try watch.say(name, app, .failed, "TriesSpent");
        try failed_keep(arena, folder, spool, name);
        return true;
    }
    // Counted before it is tried: a process that dies of it has counted it.
    var tried = name;
    tried.tries += 1;
    spool.rename(name.text().const_slice(), tried.text().const_slice()) catch |err| switch (err) {
        // A build that came left no room for it (`spool_files_max`).
        error.FileNotFound => return true,
        else => return err,
    };
    steps.next();

    const bytes = try spool.readFileAlloc(
        arena,
        tried.text().const_slice(),
        record.file_bytes_max + 1024,
    );
    const build = record.decode(arena, bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BuildOfOther => {
            log("{d}: not kept: it is of another version", .{name.time_ms});
            try watch.say(name, app, .failed, @errorName(err));
            try spool.deleteFile(tried.text().const_slice());
            return true;
        },
        error.BuildDamaged => {
            log("{d}: not kept: its file is damaged", .{name.time_ms});
            try watch.say(name, app, .failed, @errorName(err));
            try failed_keep(arena, folder, spool, tried);
            return true;
        },
    };
    const id = record.build_id(name, bytes);
    var refused: []const u8 = "";
    const sent = build_send(gpa, arena, &build, id, port, steps, &refused) catch |err| {
        log("{d}: {s} {s}", .{ name.time_ms, @errorName(err), refused });
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // It may be there again for the next process.
            error.SendFailed, error.ThreadsExhausted => return false,
            else => |cause| {
                const taken_not = compile_way.taken_not(cause);
                try watch.say(name, app, if (taken_not) .refused else .failed, try std.mem.join(
                    arena,
                    " ",
                    &.{ @errorName(err), refused },
                ));
                if (taken_not) {
                    try spool.deleteFile(tried.text().const_slice());
                } else {
                    try failed_keep(arena, folder, spool, tried);
                }
            },
        }
        return true;
    };
    defer if (sent) |*result| result.deinit(gpa);

    steps.next();
    const outcome: watch.Outcome = if (sent) |*result| outcome: {
        const made: emit.Texts = .{ .project = result.project, .manifest = result.manifest };
        if (watch.same(&build.made, &made)) break :outcome .same;
        try watch.difference_keep(arena, &.{
            .name = name,
            .application = app,
            .id = &result.build,
            .number = try build_number(gpa, arena, &result.build, port, steps),
            .input = bytes,
            .scanner_made = &build.made,
            .application_made = &made,
        });
        steps.next();
        break :outcome .differs;
    } else if (try watch.difference_kept(name)) .differs else .uncompared;
    try watch.say(name, app, outcome, "");
    steps.next();
    try spool.deleteFile(tried.text().const_slice());
    if (sent) |*result| {
        log("{d}: kept as {s}: {d} files, {d} of them sent", .{
            name.time_ms, &result.build, result.named, result.sent,
        });
    } else log("{d}: kept before, as {s}", .{ name.time_ms, &id });
    return true;
}

/// Null: the application has this build already.
fn build_send(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    build: *const record.Build,
    id: [32]u8,
    port: u16,
    steps: *Steps,
    refused: *[]const u8,
) orchestrator.Error!?orchestrator.Result {
    const sources = try arena.alloc(orchestrator.Source, build.files.len);
    for (build.files, build.texts, sources) |*file, text, *source| {
        source.* = .{ .path = file.path, .text = text };
    }
    var reader: Reader = .{ .files = build.files };
    var http = orchestrator.Http.init(gpa, port);
    defer http.deinit();

    var counted: Counted = .{ .sender = http.sender(), .steps = steps };
    const sender: orchestrator.Sender = .{ .context = &counted, .send_fn = Counted.send };
    if (try build_sealed(arena, sender, &id)) return null;
    return try orchestrator.build(gpa, &.{
        .files = sources,
        .id = id,
        .zig = build.options.zig,
        .operations = build.operations,
        .body_max = build.options.body_max,
        .folder = build.folder,
        .reader = .{ .context = &reader, .read = Reader.read },
        .sender = sender,
    }, refused);
}

/// The number a sealed build has in the record, for who reads of it there. Its
/// id is enough when the application says none.
fn build_number(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    id: *const [32]u8,
    port: u16,
    steps: *Steps,
) error{OutOfMemory}![]const u8 {
    var http = orchestrator.Http.init(gpa, port);
    defer http.deinit();

    var counted: Counted = .{ .sender = http.sender(), .steps = steps };
    const path = try std.fmt.allocPrint(arena, "/builds/{s}", .{id});
    const page = Counted.send(&counted, arena, .GET, path, "") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.SendFailed => return "unknown",
    };
    const start = (std.mem.indexOf(u8, page, build_heading) orelse return "unknown") +
        build_heading.len;
    const end = std.mem.indexOfScalarPos(u8, page, start, '<') orelse return "unknown";
    _ = std.fmt.parseInt(u63, page[start..end], 10) catch return "unknown";
    return page[start..end];
}

/// How the page of a build begins (`packages/compiler/src/show_build.zig`).
const build_heading = "<h1>Build ";

/// Whether the application has sealed a build of this id. A page that says
/// neither yes nor no is an error: a guess would lose a build or keep it
/// twice.
fn build_sealed(
    arena: std.mem.Allocator,
    sender: orchestrator.Sender,
    id: *const [32]u8,
) orchestrator.Error!bool {
    const path = try std.fmt.allocPrint(arena, "/builds/{s}", .{id});
    const page = try sender.send_fn(sender.context, arena, .GET, path, "");
    for ([_][]const u8{ "not_found", "not_sealed" }) |answer| {
        const mark = try std.fmt.allocPrint(arena, "<p id=\"answer\">{s}<", .{answer});
        if (std.mem.indexOf(u8, page, mark) != null) return false;
    }
    // Only a sealed build is shown.
    if (std.mem.indexOf(u8, page, build_heading) == null) return error.AnswerUnknown;
    return true;
}

/// The facts were read by the scan, and are in the build's file.
const Reader = struct {
    files: []const facts.File,

    fn read(
        context: *anyopaque,
        _: std.mem.Allocator,
    ) error{ ReadFailed, OutOfMemory }![]const facts.File {
        const reader: *const Reader = @ptrCast(@alignCast(context));
        return reader.files;
    }
};

/// Out of the way of the builds after it, and there for who looks.
fn failed_keep(
    arena: std.mem.Allocator,
    folder: std.fs.Dir,
    spool: std.fs.Dir,
    name: record.Name,
) !void {
    var failed = try folder.makeOpenPath(record.failed_name, .{ .iterate = true });
    defer failed.close();

    const text = name.text();
    try std.fs.rename(spool, text.const_slice(), failed, text.const_slice());
    _ = try record.names_trim(arena, failed, record.failed_files_max);
}

/// Begin the record again when it takes too much of the disk. No server
/// runs on it: this process has the lock, and a server ends with its own.
fn data_bound(arena: std.mem.Allocator, folder: std.fs.Dir) !void {
    const bytes = bytes: {
        var data = folder.openDir(record.data_name, .{ .iterate = true }) catch |err| {
            return switch (err) {
                error.FileNotFound => {},
                else => err,
            };
        };
        defer data.close();

        var walker = try data.walk(arena);
        defer walker.deinit();

        var bytes: u64 = 0;
        while (try walker.next()) |entry| {
            if (entry.kind != .file) continue;
            // What it takes, and not how long it is: the failure record is
            // made at its full length and holds mostly nothing.
            const stat = try posix.fstatat(entry.dir.fd, entry.basename, 0);
            bytes += @as(u64, @intCast(stat.blocks)) * 512;
        }
        break :bytes bytes;
    };
    if (bytes <= data_bytes_max) return;
    log("the record took {d} MiB, over {d}: it is begun again", .{
        bytes / (1024 * 1024), data_bytes_max / (1024 * 1024),
    });
    try folder.deleteTree(record.data_name);
}

/// The application, while this process runs.
const Server = struct {
    process: posix.pid_t,
    port: u16,
    /// What it prints, of which the first line is read. Open as long as it
    /// runs: a write of it where nobody can read would end it.
    output: posix.fd_t,

    fn start(arena: std.mem.Allocator, app: []const u8, folder: std.fs.Dir) !Server {
        const program = try std.fs.path.joinZ(arena, &.{ app, server_path });
        const argv = [_:null]?[*:0]const u8{
            program,
            "start",
            // No secret is set for it, and it listens on this machine alone.
            "--development",
            "--port=0",
            "--data=" ++ record.data_name,
            // Its calls can be given to it again: `kissly replay --all`.
            "--failures=calls",
        };
        const output = try posix.pipe2(.{ .CLOEXEC = true });
        errdefer posix.close(output[0]);

        const process = process: {
            defer posix.close(output[1]);

            const parent = std.os.linux.getpid();
            const process = try posix.fork();
            if (process == 0) server_become(program, folder.fd, &argv, output[1], parent);
            break :process process;
        };
        errdefer {
            posix.kill(process, posix.SIG.KILL) catch {};
            _ = posix.waitpid(process, 0);
        }
        // Its first line is its port. It ends with nothing said, or the alarm
        // ends the wait.
        var buffer: [16]u8 = undefined;
        var size: usize = 0;
        const end = while (std.mem.indexOfScalar(u8, buffer[0..size], '\n') == null) {
            if (size == buffer.len) return error.ServerPortUnread;
            const count = try posix.read(output[0], buffer[size..]);
            if (count == 0) return error.ServerNotStarted;
            size += count;
        } else std.mem.indexOfScalar(u8, buffer[0..size], '\n').?;
        const port = std.fmt.parseInt(u16, buffer[0..end], 10) catch
            return error.ServerPortUnread;
        assert(port > 0);
        return .{ .process = process, .port = port, .output = output[0] };
    }

    fn stop(server: *Server) void {
        alarm_set();
        posix.kill(server.process, posix.SIG.TERM) catch unreachable; // Not waited for yet.
        _ = posix.waitpid(server.process, 0);
        _ = std.c.alarm(0);
        posix.close(server.output);
        // No server removes its shared memory, and this one's port is used
        // once: it would stay until the machine restarts. Goes when it has
        // no name (docs/plans/shared-memory-without-a-name.md).
        var buffer: [48]u8 = undefined;
        inline for (.{ "/framework-{d}", "/framework-{d}-workers" }) |format| {
            const name = std.fmt.bufPrintZ(&buffer, format, .{server.port}) catch unreachable;
            _ = std.c.shm_unlink(name.ptr);
        }
    }

    /// In the process that was made for it, where nothing may be allocated.
    fn server_become(
        program: [*:0]const u8,
        folder: posix.fd_t,
        argv: [*:null]const ?[*:0]const u8,
        output: posix.fd_t,
        parent: posix.pid_t,
    ) noreturn {
        const linux = std.os.linux;
        _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), posix.SIG.KILL, 0, 0, 0);
        // It ended before the line above.
        if (linux.getppid() != parent) std.c._exit(1);
        posix.dup2(output, posix.STDOUT_FILENO) catch std.c._exit(1);
        posix.fchdir(folder) catch std.c._exit(1);
        posix.execveZ(program, argv, std.c.environ) catch {};
        std.c._exit(1);
    }
};

/// A line of the log, which is standard error here.
fn log(comptime format: []const u8, arguments: anytype) void {
    std.io.getStdErr().writer().print("{d} " ++ format ++ "\n", .{
        std.time.timestamp(),
    } ++ arguments) catch {};
}
