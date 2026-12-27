//! The disk a database is on: how much room is left, and which program
//! holds a file on it. Asked at a start, before SQLite is opened, and
//! never on the way of a request.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const stdx = @import("stdx");

/// The room that stays free on the database's disk. What it bounds: what
/// a server writes that it cannot do without, until someone makes room:
/// SQLite's own log between two checkpoints (about 4 MB, more behind a
/// long read), the server's log (200 bytes a save), and later the first
/// pages of a copy that saves the database. Why this number: many times
/// those, and little on any disk a site runs on. What is refused under
/// it: a start (`data_folder.zig`), and the failure record, which would
/// take it (`failure_record.zig`). Who checks: those two.
pub const free_min = 64 * stdx.MiB;

/// The bytes of a mebibyte, for a text: what `df -h` calls M.
pub const mb = stdx.MiB;

/// The bytes a program that is not root may still write to the disk of
/// the open file or folder. Null when the system does not say.
pub fn free_bytes(fd: std.posix.fd_t) ?u64 {
    if (builtin.os.tag != .linux) return null;
    const statfs = statfs_of(fd) orelse return null;
    // Older kernels leave the fragment's size 0, and mean the block's.
    const unit: u64 = @intCast(if (statfs.f_frsize > 0) statfs.f_frsize else statfs.f_bsize);
    return statfs.f_bavail *| unit;
}

fn statfs_of(fd: std.posix.fd_t) ?stdx.StatFs {
    assert(fd >= 0);
    var statfs: stdx.StatFs = undefined;
    while (true) {
        switch (std.os.linux.E.init(stdx.fstatfs(fd, &statfs))) {
            .SUCCESS => return statfs,
            .INTR => continue,
            else => return null,
        }
    }
}

/// `free_bytes` of a folder by its path.
pub fn free_bytes_at(folder: []const u8) ?u64 {
    const fd = std.posix.open(folder, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return null;
    defer std.posix.close(fd);

    return free_bytes(fd);
}

/// The number of a folder's file system (statfs(2), `f_type`). Null when
/// the system does not say.
pub fn file_system_at(folder: []const u8) ?u32 {
    if (builtin.os.tag != .linux) return null;
    const fd = std.posix.open(folder, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return null;
    defer std.posix.close(fd);

    const statfs = statfs_of(fd) orelse return null;
    // 32 bits, in a word whose sign means nothing.
    return @truncate(@as(u64, @bitCast(statfs.f_type)));
}

/// Another program that holds a lock.
pub const Holder = struct {
    pid: u32,
    name_buffer: [64]u8 = undefined,
    name_len: u8 = 0,

    pub fn name(holder: *const Holder) []const u8 {
        return holder.name_buffer[0..holder.name_len];
    }
};

/// The most of /proc/locks that is read: a line is about 60 bytes, and a
/// busy machine has a few thousand locks. A lock past it is not named.
const locks_size_max = 256 * 1024;

/// Whose lock: SQLite's are fcntl(2)'s, and a server's is flock(2)'s
/// (`database_lock.zig`).
pub const LockKind = enum { sqlite, server };

/// A program other than this one that has a lock on one of `files`. Null
/// when none is found, which is not that there is none: a program in
/// another container, or of a kernel that does not say, is not seen.
/// Opens none of the files: closing one would drop SQLite's locks.
pub fn holder_find(files: []const std.posix.Stat, kind: LockKind) ?Holder {
    if (builtin.os.tag != .linux) return null;
    var buffer: [locks_size_max]u8 = undefined;
    const locks = std.fs.cwd().readFile("/proc/locks", &buffer) catch return null;
    const self: u32 = @intCast(std.os.linux.getpid());
    const pid = holder_pid(locks, files, kind, self) orelse return null;

    var holder: Holder = .{ .pid = pid };
    var path_buffer: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/comm", .{pid}) catch unreachable;
    const read = std.fs.cwd().readFile(path, &holder.name_buffer) catch return holder;
    const text = std.mem.trimRight(u8, read, "\n");
    // Another program's own words, on a person's terminal.
    for (holder.name_buffer[0..text.len]) |*byte| {
        if (!std.ascii.isPrint(byte.*)) byte.* = '?';
    }
    holder.name_len = @intCast(text.len);
    return holder;
}

/// A line is `1: POSIX  ADVISORY  WRITE 1234 08:02:1311 0 EOF`
/// (proc_locks(5)): the process, and the file by its device, in
/// hexadecimal, and its inode. One that waits for a lock has `->` second.
fn holder_pid(
    locks: []const u8,
    files: []const std.posix.Stat,
    kind_wanted: LockKind,
    self: u32,
) ?u32 {
    const word = switch (kind_wanted) {
        .sqlite => "POSIX",
        .server => "FLOCK",
    };
    var lines = std.mem.splitScalar(u8, locks, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        _ = fields.next() orelse continue;
        const kind = fields.next() orelse continue;
        if (!std.mem.eql(u8, kind, word)) continue;
        _ = fields.next() orelse continue;
        _ = fields.next() orelse continue;
        const pid = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        if (pid == 0 or pid == self) continue;
        var file = std.mem.splitScalar(u8, fields.next() orelse continue, ':');
        const major = std.fmt.parseInt(u32, file.first(), 16) catch continue;
        const minor = std.fmt.parseInt(u32, file.next() orelse continue, 16) catch continue;
        const inode = std.fmt.parseInt(u64, file.next() orelse continue, 10) catch continue;
        for (files) |*stat| {
            if (stat.ino != inode) continue;
            if (device_major(stat.dev) == major and device_minor(stat.dev) == minor) return pid;
        }
    }
    return null;
}

/// As glibc's `gnu_dev_major` and `gnu_dev_minor` take a number apart.
pub fn device_major(device: u64) u32 {
    return @truncate(((device >> 8) & 0xfff) | ((device >> 32) & 0xffff_f000));
}

pub fn device_minor(device: u64) u32 {
    return @truncate((device & 0xff) | ((device >> 12) & 0xffff_ff00));
}

test "disk: the room left on a disk" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.testing.expect(free_bytes(tmp.dir.fd).? > 0);
    // /proc is a file system with no room at all.
    try std.testing.expectEqual(@as(?u64, 0), free_bytes_at("/proc"));
    try std.testing.expectEqual(@as(?u64, null), free_bytes_at("/no/such/folder"));
}

test "disk: who holds a lock, from /proc/locks" {
    const locks =
        \\1: POSIX  ADVISORY  WRITE 71 08:02:1311 1073741826 1073742335
        \\1: -> POSIX  ADVISORY  WRITE 72 08:02:1312 0 EOF
        \\2: FLOCK  ADVISORY  WRITE 73 103:02:1312 0 EOF
        \\3: OFDLCK ADVISORY  READ -1 08:02:1312 0 0
        \\4: FLOCK  ADVISORY  WRITE 74 08:02:1312 0 EOF
        \\5: POSIX  ADVISORY  READ 75 08:02:1312 1073741826 1073742335
        \\broken
        \\
    ;
    var file = std.mem.zeroes(std.posix.Stat);
    file.dev = 0x802;
    file.ino = 1312;
    try std.testing.expectEqual(@as(?u32, 74), holder_pid(locks, &.{file}, .server, 1));
    try std.testing.expectEqual(@as(?u32, 75), holder_pid(locks, &.{file}, .sqlite, 1));
    // This process's own locks name nobody else.
    try std.testing.expectEqual(@as(?u32, null), holder_pid(locks, &.{file}, .server, 74));
    file.dev = 0x10302;
    try std.testing.expectEqual(@as(?u32, 73), holder_pid(locks, &.{file}, .server, 1));
    file.ino = 1311;
    try std.testing.expectEqual(@as(?u32, null), holder_pid(locks, &.{file}, .server, 1));
    try std.testing.expectEqual(@as(?u32, null), holder_pid("", &.{file}, .server, 1));
}
