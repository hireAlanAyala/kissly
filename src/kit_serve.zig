//! The kit as a server: the app served over shared memory.
//!
//! Over the pipe (`kit_pipe.zig`) an adapter is asked by its replay
//! command, which never touches its own loop: how it waits for a CALL,
//! takes it from the shared memory and stores its answer. Here it is
//! started as a server starts it, by its serve command, and this file is
//! the server's side, its real code (`dte/shm_bus.zig`), as in the
//! transfer test (`transfer_driver.zig`): a region of shared memory, a
//! control socket, the READY read from it, a CALL published in a slot and
//! its answer taken from it.
//!
//! The process is given what a server gives it: `SHM` and `SOCK`, its
//! role in `FRAMEWORK_ROLE` and its id in `FRAMEWORK_PROCESS`. A CALL is
//! asked alone, in slot 0 (`publish`, `answered`), or as one of several
//! that are out at once, one to a slot (`publish_in`, `event`). Its
//! processor time is read from `/proc`, of every process of its group,
//! for the rule that an adapter with nothing to do sleeps.
//!
//! Linux only, as the shared memory's library is.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;
const stdx = @import("stdx");
const protocol = @import("dte/protocol.zig");
const shm_layout = @import("dte/shm_layout.zig");
const testing_paths = @import("dte/testing/paths.zig");

/// As many slots as a server's request region has by default: an adapter
/// reads the count from the region and must not assume one.
pub const bus_slots = 8;
const Bus = @import("dte/shm_bus.zig").SharedMemoryBusType(.{ .slot_count = bus_slots });

/// The slot of a CALL that is asked alone.
const slot: u8 = 0;

/// How long a process has to connect and say READY. A language's runtime
/// starts and loads the app in it, on a machine that does other things.
const ready_limit_ms = 60_000;

/// How long a process has to end after its socket closed.
const end_limit_ms = 10_000;

/// How long the other processes of its group have to be gone once it has
/// ended: a helper that ends when its parent's pipe closes takes a moment.
const group_limit_ms = 3_000;

/// Between two looks at the slot. The server's own loop does not wait;
/// the kit's does, so that what it measures is the adapter's time.
const look_ns = 200 * std.time.ns_per_us;

/// The kernel counts a process's time in these, whatever its own tick
/// (`USER_HZ`, in `/proc/<pid>/stat`).
const proc_ticks_per_s = 100;

comptime {
    assert(@intFromEnum(protocol.CallTag.result) == 0x11);
    assert(protocol.ready_frame_size == 48);
}

/// Regions and sockets of one kit run are numbered: two are never open
/// at once, and a name is not used again while its last is going away.
var serial_next = std.atomic.Value(u64).init(0);

pub const Options = struct {
    arena: std.mem.Allocator,
    /// The app's serve command, run by `sh -c` in `folder`.
    command: []const u8,
    folder: []const u8,
    /// The kit's names for the command; the server's are added here.
    env: *std.process.EnvMap,
};

pub const Served = struct {
    arena: std.mem.Allocator,
    bus: *Bus,
    child: std.process.Child,
    listener: posix.socket_t,
    socket: posix.socket_t = -1,
    sock: [:0]const u8,
    /// The id the process was started with, which its READY must say.
    process: u64,
    /// A CALL is published in the slot and neither answered nor given up.
    out: [bus_slots]bool = @splat(false),
    answers: [bus_slots]?[]const u8 = @splat(null),
    /// Why the process's finish of the slot's CALL is not an answer.
    broken: [bus_slots]?[]const u8 = @splat(null),
    /// It was waited for: its status.
    exited: ?u32 = null,
    closed: bool = false,

    pub fn start(options: *const Options) !*Served {
        const arena = options.arena;
        // Two long controls are served at once (`kit_runner.zig`, `LongRun`).
        const serial = serial_next.fetchAdd(1, .monotonic) + 1;
        const pid: u64 = @intCast(std.os.linux.getpid());
        const shm = try std.fmt.allocPrint(arena, "kit-{d}-{d}", .{ pid, serial });
        var sock_buffer: [testing_paths.path_max]u8 = undefined;
        const sock = try arena.dupeZ(
            u8,
            testing_paths.temporary_seeded(&sock_buffer, "kit", serial, ".sock"),
        );
        const process = 0x4b49_0000_0000 + (pid << 8) + (serial & 0xff);

        const served = try arena.create(Served);
        const bus = try arena.create(Bus);
        bus.* = .{};
        try bus.create(shm, on_frame, on_broken, served);
        errdefer bus.deinit();

        bus.set_ready();

        var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = undefined };
        assert(sock.len < address.path.len);
        @memset(&address.path, 0);
        stdx.copy_disjoint(.exact, u8, address.path[0..sock.len], sock);
        const listener = try posix.socket(
            posix.AF.UNIX,
            posix.SOCK.STREAM | posix.SOCK.CLOEXEC,
            0,
        );
        errdefer posix.close(listener);

        posix.unlink(sock) catch {};
        try posix.bind(listener, @ptrCast(&address), @sizeOf(posix.sockaddr.un));
        errdefer posix.unlink(sock) catch {};

        try posix.listen(listener, 1);

        try options.env.put("SHM", shm);
        try options.env.put("SOCK", sock);
        try options.env.put("FRAMEWORK_ROLE", "requests");
        try options.env.put(
            "FRAMEWORK_PROCESS",
            try std.fmt.allocPrint(arena, "{d}", .{process}),
        );
        const script = try std.fmt.allocPrint(arena, "exec >\"$KIT_LOG\" 2>&1\n{s}", .{
            options.command,
        });
        var child = std.process.Child.init(&.{ "sh", "-c", script }, arena);
        child.cwd = options.folder;
        child.env_map = options.env;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        child.pgid = 0;
        try child.spawn();
        served.* = .{
            .arena = arena,
            .bus = bus,
            .child = child,
            .listener = listener,
            .sock = sock,
            .process = process,
        };
        return served;
    }

    fn on_frame(context: *anyopaque, slot_index: u8, frame: []const u8) void {
        const served: *Served = @ptrCast(@alignCast(context));
        assert(served.out[slot_index]);
        // The bus's copy is written over by the slot's next answer.
        served.answers[slot_index] = served.arena.dupe(u8, frame) catch @panic("out of memory");
    }

    fn on_broken(context: *anyopaque, slot_index: u8, why: []const u8) void {
        const served: *Served = @ptrCast(@alignCast(context));
        assert(served.out[slot_index]);
        served.broken[slot_index] = why;
    }

    /// The process connects and says READY: the frame, whole and with
    /// the checksum the socket's framing gives it. What it says is the
    /// caller's to judge, but for the process's id, which is known here.
    pub fn ready(served: *Served) ![]const u8 {
        assert(served.socket == -1);
        try served.readable_wait(served.listener, ready_limit_ms);
        served.socket = try posix.accept(served.listener, null, null, posix.SOCK.CLOEXEC);
        var frame: [8 + protocol.ready_frame_size]u8 = undefined;
        var have: usize = 0;
        while (have < frame.len) {
            try served.readable_wait(served.socket, ready_limit_ms);
            const len = posix.read(served.socket, frame[have..]) catch return error.Ended;
            if (len == 0) return error.Ended;
            have += len;
        }
        const payload = frame[8..];
        if (std.mem.readInt(u32, frame[0..4], .big) != payload.len) return error.ReadyFraming;
        const crc = shm_layout.crc_frame(@intCast(payload.len), payload);
        if (std.mem.readInt(u32, frame[4..8], .little) != crc) return error.ReadyFraming;
        if (std.mem.readInt(u64, payload[7..15], .big) != served.process) {
            return error.ReadyProcess;
        }
        return try served.arena.dupe(u8, payload);
    }

    fn readable_wait(served: *Served, fd: posix.fd_t, limit_ms: u32) !void {
        var fds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
        var waited_ms: u32 = 0;
        while (try posix.poll(&fds, 20) == 0) : (waited_ms += 20) {
            if (served.reaped()) return error.Ended;
            if (waited_ms >= limit_ms) return error.Late;
        }
    }

    /// Whether the process has ended; its status is kept.
    fn reaped(served: *Served) bool {
        if (served.exited != null) return true;
        const result = posix.waitpid(served.child.id, posix.W.NOHANG);
        if (result.pid != served.child.id) return false;
        served.exited = result.status;
        return true;
    }

    /// A CALL, as the kit made it, given to the process, alone.
    pub fn publish(served: *Served, frame: []const u8) !void {
        for (served.out) |out| assert(!out);
        return served.publish_in(slot, frame);
    }

    /// A CALL given to the process in a slot that has none out.
    pub fn publish_in(served: *Served, slot_index: u8, frame: []const u8) !void {
        assert(served.socket != -1);
        assert(!served.out[slot_index]);
        // The bus reads the request's id from the frame.
        assert(frame.len >= 9);
        if (served.reaped()) return error.Ended;
        const area = served.bus.get_slot_request_buf(slot_index).?;
        assert(frame.len <= area.len);
        stdx.copy_disjoint(.inexact, u8, area, frame);
        served.answers[slot_index] = null;
        served.broken[slot_index] = null;
        served.out[slot_index] = true;
        served.bus.finalize_slot_send(slot_index, @intCast(frame.len), served.process);
    }

    /// A slot whose CALL the process finished: with its answer, or with
    /// what is not one (`answer` null, `served.broken` of the slot says
    /// what). The slot has none out after it.
    pub const Event = struct { slot: u8, answer: ?[]const u8 };

    /// The next slot the process finishes, of those with a CALL out.
    pub fn event(served: *Served, limit_ms: u32) !Event {
        var timer = std.time.Timer.start() catch unreachable;
        var ended = false;
        while (true) {
            served.bus.poll_responses();
            for (0..bus_slots) |index| {
                if (!served.out[index]) continue;
                if (served.answers[index] == null and served.broken[index] == null) continue;
                served.out[index] = false;
                return .{ .slot = @intCast(index), .answer = served.answers[index] };
            }
            // What it stored before it ended was read by the look above.
            if (ended) return error.Ended;
            ended = served.reaped();
            if (ended) continue;
            if (timer.read() > @as(u64, limit_ms) * std.time.ns_per_ms) return error.Late;
            std.time.sleep(look_ns);
        }
    }

    /// The answer to the CALL that is out: a RESULT of its request id,
    /// checked by the bus as a server's is. `error.Broken`: the process
    /// finished the CALL with what is not one (`served.broken` says what).
    /// After any error the process is of no more use, and is killed.
    pub fn answered(served: *Served, limit_ms: u32) ![]const u8 {
        assert(served.out[slot]);
        const finished = try served.event(limit_ms);
        assert(finished.slot == slot);
        return finished.answer orelse error.Broken;
    }

    /// The processor time, in milliseconds, that the processes of its
    /// group have used so far, as the kernel counts it: in user code and
    /// in the kernel for them. Null when `/proc` cannot be read.
    pub fn processor_ms(served: *const Served) ?u64 {
        var proc = std.fs.openDirAbsolute("/proc", .{ .iterate = true }) catch return null;
        defer proc.close();

        var ticks: u64 = 0;
        var found = false;
        var entries = proc.iterate();
        while (entries.next() catch return null) |entry| {
            _ = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buffer: [32]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buffer, "{s}/stat", .{entry.name}) catch
                unreachable;
            var stat_buffer: [1024]u8 = undefined;
            // A process that ended between the listing and now.
            const stat = proc.readFile(path, &stat_buffer) catch continue;
            const times = stat_times(stat) orelse continue;
            if (times.group != served.child.id) continue;
            ticks += times.ticks;
            found = true;
        }
        if (!found) return null;
        return ticks * std.time.ms_per_s / proc_ticks_per_s;
    }

    /// The memory of its group's processes that is their own: anonymous
    /// memory and what of it is swapped out (`RssAnon` and `VmSwap` in
    /// `/proc/<pid>/status`), in KiB. Not the pages of files nor of the
    /// shared region: those come and go with the machine's memory
    /// pressure. And which processes they are, so that one that ended or
    /// was replaced between two readings is seen. Null when none is there.
    pub const Memory = struct { kib: u64, processes: u32, pids: u64 };

    pub fn memory(served: *const Served) ?Memory {
        var proc = std.fs.openDirAbsolute("/proc", .{ .iterate = true }) catch return null;
        defer proc.close();

        var found: Memory = .{ .kib = 0, .processes = 0, .pids = 0 };
        var entries = proc.iterate();
        while (entries.next() catch return null) |entry| {
            const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buffer: [32]u8 = undefined;
            const stat_path = std.fmt.bufPrint(&path_buffer, "{s}/stat", .{entry.name}) catch
                unreachable;
            var buffer: [4096]u8 = undefined;
            const stat = proc.readFile(stat_path, &buffer) catch continue;
            const times = stat_times(stat) orelse continue;
            if (times.group != served.child.id) continue;
            const status_path = std.fmt.bufPrint(&path_buffer, "{s}/status", .{entry.name}) catch
                unreachable;
            const status = proc.readFile(status_path, &buffer) catch continue;
            // A process that is ending has neither line, and is no memory.
            const anonymous = status_kib(status, "RssAnon:") orelse continue;
            const swapped = status_kib(status, "VmSwap:") orelse continue;
            found.kib += anonymous + swapped;
            found.processes += 1;
            found.pids +%= @as(u64, pid) *% 0x9e37_79b9_7f4a_7c15;
        }
        if (found.processes == 0) return null;
        return found;
    }

    /// How many processes of its group are there, itself not counted once
    /// it was waited for.
    fn group_count(served: *const Served) u32 {
        var proc = std.fs.openDirAbsolute("/proc", .{ .iterate = true }) catch return 0;
        defer proc.close();

        var count: u32 = 0;
        var entries = proc.iterate();
        while (entries.next() catch return count) |entry| {
            _ = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buffer: [32]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buffer, "{s}/stat", .{entry.name}) catch
                unreachable;
            var stat_buffer: [1024]u8 = undefined;
            const stat = proc.readFile(path, &stat_buffer) catch continue;
            const times = stat_times(stat) orelse continue;
            count += @intFromBool(times.group == served.child.id);
        }
        return count;
    }

    /// Its socket closes, and it ends: by itself, with whatever code (the
    /// protocol's page asks that it exits, and names none). Null, or how
    /// it ended instead, in words.
    pub fn end(served: *Served) ?[]const u8 {
        assert(!served.closed);
        if (served.socket != -1) posix.close(served.socket);
        served.socket = -1;
        var timer = std.time.Timer.start() catch unreachable;
        while (!served.reaped()) {
            if (timer.read() > end_limit_ms * std.time.ns_per_ms) {
                served.kill();
                return std.fmt.allocPrint(
                    served.arena,
                    "the process was still there {d} s after its socket closed",
                    .{end_limit_ms / std.time.ms_per_s},
                ) catch @panic("out of memory");
            }
            std.time.sleep(std.time.ns_per_ms);
        }
        const status = served.exited.?;
        var left = served.group_count();
        while (left > 0 and timer.read() < (end_limit_ms + group_limit_ms) * std.time.ns_per_ms) {
            std.time.sleep(20 * std.time.ns_per_ms);
            left = served.group_count();
        }
        served.kill();
        if (!posix.W.IFEXITED(status)) {
            return "when its socket closed the process did not end by itself: a signal ended it";
        }
        if (left == 0) return null;
        return std.fmt.allocPrint(
            served.arena,
            "it ended when its socket closed and left {d} of its processes running",
            .{left},
        ) catch @panic("out of memory");
    }

    /// The group is killed, and the region and the socket are gone.
    pub fn kill(served: *Served) void {
        if (served.closed) return;
        served.closed = true;
        posix.kill(-served.child.id, posix.SIG.KILL) catch {};
        if (served.exited == null) served.exited = posix.waitpid(served.child.id, 0).status;
        if (served.socket != -1) posix.close(served.socket);
        served.socket = -1;
        posix.close(served.listener);
        posix.unlink(served.sock) catch {};
        served.bus.deinit();
    }
};

const Times = struct { group: i32, ticks: u64 };

/// A process's group and the time it has used, from its line in
/// `/proc/<pid>/stat`. The fields are counted from after the name, which
/// is in brackets and may hold any byte: state, parent, group, then the
/// eleventh and twelfth after the state are the two times.
fn stat_times(stat: []const u8) ?Times {
    const close = std.mem.lastIndexOfScalar(u8, stat, ')') orelse return null;
    var fields = std.mem.tokenizeScalar(u8, stat[close + 1 ..], ' ');
    var group: i32 = 0;
    var ticks: u64 = 0;
    var index: u32 = 0;
    while (fields.next()) |field| : (index += 1) {
        switch (index) {
            2 => group = std.fmt.parseInt(i32, field, 10) catch return null,
            11 => ticks = std.fmt.parseInt(u64, field, 10) catch return null,
            12 => {
                ticks += std.fmt.parseInt(u64, field, 10) catch return null;
                return .{ .group = group, .ticks = ticks };
            },
            else => {},
        }
    }
    return null;
}

/// The number of a line of `/proc/<pid>/status`, which is in kB.
fn status_kib(status: []const u8, comptime name: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, status, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, name)) continue;
        var fields = std.mem.tokenizeAny(u8, line[name.len..], " \t");
        const number = fields.next() orelse return null;
        return std.fmt.parseInt(u64, number, 10) catch null;
    }
    return null;
}

test "kit: a process's own memory is read from its status" {
    const status = "Name:\tnode\nVmRSS:\t   90000 kB\nRssAnon:\t   41234 kB\n" ++
        "RssFile:\t   40000 kB\nVmSwap:\t     100 kB\n";
    try std.testing.expectEqual(@as(?u64, 41234), status_kib(status, "RssAnon:"));
    try std.testing.expectEqual(@as(?u64, 100), status_kib(status, "VmSwap:"));
    try std.testing.expectEqual(@as(?u64, null), status_kib(status, "RssShmem:"));
    try std.testing.expectEqual(@as(?u64, null), status_kib("RssAnon:\n", "RssAnon:"));
}

test "kit: a process's group and time are read from its line of /proc, whatever its name" {
    const line = "4242 (a b) c) S 1 4200 4200 0 -1 4194304 100 0 0 0 31 9 5 6 20 0 1 0 77 1 2\n";
    const times = stat_times(line).?;
    try std.testing.expectEqual(@as(i32, 4200), times.group);
    try std.testing.expectEqual(@as(u64, 40), times.ticks);
    try std.testing.expect(stat_times("4242 (cut) S 1 4200") == null);
    try std.testing.expect(stat_times("no bracket") == null);
}
