//! The disk a database is on: how much room is left, and which program
//! holds a file on it. Asked at a start, before SQLite is opened, by a
//! running server on its tick, once a second, and after a save that
//! failed: never on the way of a request that succeeds.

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
/// it: a start (`data_folder.zig`), the failure record, which would take
/// it (`failure_record.zig`), and every save of a running server, whose
/// reads go on (`saves.zig`). Who checks: those three.
pub const free_min = 64 * stdx.MiB;

/// The room at which a server that refuses saves takes them again. Why
/// more than `free_min`: at the same number a disk that stays about there
/// would have saves refused and taken by turns, each turn some seconds
/// long; twice it is room that somebody made. Who checks: `saves.zig`.
pub const free_resume = 128 * stdx.MiB;

comptime {
    assert(free_resume > free_min);
}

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

/// The program that holds a database, after what it is said of.
pub const HolderSaid = struct {
    holder: ?*const Holder,
    /// Not of a server: what it is said of has said that it is one.
    named: bool = true,

    pub fn format(shown: HolderSaid, comptime _: []const u8, _: anytype, w: anytype) !void {
        const holder = shown.holder orelse return;
        if (!shown.named) return w.print(", process {d}", .{holder.pid});
        const name = if (holder.name().len > 0) holder.name() else "unnamed";
        try w.print(": {s} (process {d})", .{ name, holder.pid });
    }
};

/// The most of /proc/locks that is read: a line is about 60 bytes, and a
/// busy machine has a few thousand locks. A lock past it is not named.
const locks_size_max = 256 * 1024;

/// How many times /proc/locks is read before nobody is named. The kernel
/// gives it a page at a time, and a lock that ends between two pages
/// moves those after it up: one that is held is then in neither page.
/// With four programs that lock and unlock without a pause, one read in
/// sixty missed a given lock. A read is 0.5 ms, and all are made only
/// when no holder is seen, on a refusal.
const locks_reads_max = 16;

/// Whose lock: SQLite's are fcntl(2)'s, and a server's is flock(2)'s
/// (`database_lock.zig`). `sqlite_writer` is the one lock of SQLite's
/// that keeps every other program from writing: each program that has the
/// database open has a lock on its -shm, and only one of them that one.
pub const LockKind = enum { sqlite, sqlite_writer, server };

/// The byte of the -shm that is locked by the one program that writes
/// (https://www.sqlite.org/walformat.html#the_wal_index_header,
/// WAL_WRITE_LOCK).
const writer_lock_byte = 120;

/// A program other than this one that has a lock on one of `files`. Null
/// when none is found, which is not that there is none: a program in
/// another container, or of a kernel that does not say, is not seen.
/// Opens none of the files: closing one would drop SQLite's locks.
pub fn holder_find(files: []const std.posix.Stat, kind: LockKind) ?Holder {
    if (builtin.os.tag != .linux) return null;
    const self: u32 = @intCast(std.os.linux.getpid());
    var locks: LocksFile = .{};
    const pid = holder_pid_retry(&locks, files, kind, self) orelse return null;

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

const LocksFile = struct {
    buffer: [locks_size_max]u8 = undefined,

    fn read(file: *LocksFile) ?[]const u8 {
        return std.fs.cwd().readFile("/proc/locks", &file.buffer) catch null;
    }
};

/// `source` is a `LocksFile`, or a test's.
fn holder_pid_retry(
    source: anytype,
    files: []const std.posix.Stat,
    kind: LockKind,
    self: u32,
) ?u32 {
    for (0..locks_reads_max) |_| {
        const locks = source.read() orelse return null;
        if (holder_pid(locks, files, kind, self)) |pid| return pid;
    }
    return null;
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
        .sqlite, .sqlite_writer => "POSIX",
        .server => "FLOCK",
    };
    var lines = std.mem.splitScalar(u8, locks, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        _ = fields.next() orelse continue;
        const kind = fields.next() orelse continue;
        if (!std.mem.eql(u8, kind, word)) continue;
        _ = fields.next() orelse continue;
        const mode = fields.next() orelse continue;
        const pid = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        if (pid == 0 or pid == self) continue;
        var file = std.mem.splitScalar(u8, fields.next() orelse continue, ':');
        const major = std.fmt.parseInt(u32, file.first(), 16) catch continue;
        const minor = std.fmt.parseInt(u32, file.next() orelse continue, 16) catch continue;
        const inode = std.fmt.parseInt(u64, file.next() orelse continue, 10) catch continue;
        if (kind_wanted == .sqlite_writer) {
            if (!std.mem.eql(u8, mode, "WRITE")) continue;
            const first = std.fmt.parseInt(u64, fields.next() orelse continue, 10) catch continue;
            const last_text = fields.next() orelse continue;
            const last = std.fmt.parseInt(u64, last_text, 10) catch std.math.maxInt(u64);
            if (writer_lock_byte < first or writer_lock_byte > last) continue;
        }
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
        \\6: POSIX  ADVISORY  READ 76 08:02:1313 123 123
        \\7: POSIX  ADVISORY  WRITE 77 08:02:1313 121 121
        \\8: POSIX  ADVISORY  WRITE 78 08:02:1313 120 120
        \\broken
        \\
    ;
    var file = std.mem.zeroes(std.posix.Stat);
    file.dev = 0x802;
    file.ino = 1312;
    try std.testing.expectEqual(@as(?u32, 74), holder_pid(locks, &.{file}, .server, 1));
    try std.testing.expectEqual(@as(?u32, 75), holder_pid(locks, &.{file}, .sqlite, 1));
    // Of three that have the -shm locked, the one that writes.
    file.ino = 1313;
    try std.testing.expectEqual(@as(?u32, 76), holder_pid(locks, &.{file}, .sqlite, 1));
    try std.testing.expectEqual(@as(?u32, 78), holder_pid(locks, &.{file}, .sqlite_writer, 1));
    file.ino = 1312;
    try std.testing.expectEqual(@as(?u32, null), holder_pid(locks, &.{file}, .sqlite_writer, 1));
    // This process's own locks name nobody else.
    try std.testing.expectEqual(@as(?u32, null), holder_pid(locks, &.{file}, .server, 74));
    file.dev = 0x10302;
    try std.testing.expectEqual(@as(?u32, 73), holder_pid(locks, &.{file}, .server, 1));
    file.ino = 1311;
    try std.testing.expectEqual(@as(?u32, null), holder_pid(locks, &.{file}, .server, 1));
    try std.testing.expectEqual(@as(?u32, null), holder_pid("", &.{file}, .server, 1));
}

test "disk: a holder that a read of /proc/locks missed is looked for again" {
    const Source = struct {
        reads: u32 = 0,
        /// How many reads miss the lock.
        misses: u32,

        fn read(source: *@This()) ?[]const u8 {
            source.reads += 1;
            if (source.reads <= source.misses) return "1: FLOCK  ADVISORY  WRITE 73 08:02:9 0 EOF";
            return "1: FLOCK  ADVISORY  WRITE 74 08:02:1312 0 EOF";
        }
    };
    var file = std.mem.zeroes(std.posix.Stat);
    file.dev = 0x802;
    file.ino = 1312;

    var first: Source = .{ .misses = 0 };
    try std.testing.expectEqual(74, holder_pid_retry(&first, &.{file}, .server, 1));
    try std.testing.expectEqual(1, first.reads);
    var last: Source = .{ .misses = locks_reads_max - 1 };
    try std.testing.expectEqual(74, holder_pid_retry(&last, &.{file}, .server, 1));
    // Nobody has it: the reads end.
    var none: Source = .{ .misses = locks_reads_max };
    try std.testing.expectEqual(null, holder_pid_retry(&none, &.{file}, .server, 1));
    try std.testing.expectEqual(locks_reads_max, none.reads);
}
