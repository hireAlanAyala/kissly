//! Whether the database a server holds open is still the one its name
//! leads to: asked once a tick (`tick` in `server.zig`), before anything
//! is answered.
//!
//! A server that lost its files goes on without noticing: Linux keeps a
//! deleted file for whoever has it open, so every save succeeds, in a
//! file that is gone when the process is. 150 of 150 saves answered were
//! lost so (`docs/internal/decision-database.md`). What is found here ends the
//! server; `src/rescue.zig` says how.
//!
//! What it costs: three stat(2) calls and one read of 32 bytes a tick,
//! and what is read from memory, a few microseconds of 10 ms. A request
//! pays nothing.
//!
//! A tick is soon enough: a save made since the last one is in the open
//! files, and is written out with the others.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;

const sqlite = @import("sqlite.zig");
const c = sqlite.c;

const log = std.log.scoped(.database_files);

/// The files whose names SQLite trusts, by what each adds to the
/// database's name.
pub const File = enum {
    database,
    wal,
    shm,

    pub fn suffix(file: File) []const u8 {
        return switch (file) {
            .database => "",
            .wal => "-wal",
            .shm => "-shm",
        };
    }
};

pub const Trouble = struct {
    file: File,
    what: What,

    pub const What = enum {
        /// No file has the name. The whole database is in the files this
        /// process holds open.
        gone,
        /// Another file has the name. The same holds.
        replaced,
        /// Smaller than what was saved needs: the open file itself was
        /// cut or written over, so nothing whole is left of it anywhere.
        /// Of the -shm nothing is lost: SQLite makes it from the -wal.
        smaller,
    };
};

/// SQLite's -wal file: a header, then frames of a header and a page
/// (https://www.sqlite.org/fileformat2.html#the_write_ahead_log).
const wal_header_size = 32;
const wal_frame_header_size = 24;
/// Where the header has the two numbers that change each time the file is
/// begun again. The -shm has the same bytes.
const wal_salt_offset = 16;

pub const Watch = struct {
    path: [:0]const u8,
    wal_path: [:0]const u8,
    shm_path: [:0]const u8,
    identities: [3]Identity,
    page_size: u32,
    index: WalIndex,
    /// The open -wal, to read its beginning, and to ask how much room its
    /// disk has. SQLite has no lock on it that closing a descriptor would
    /// drop.
    wal_fd: posix.fd_t,
    /// The bytes the database's file has at the least: how large it was
    /// seen, unless another program has made the database smaller since
    /// (`VACUUM` with the sqlite3 tool).
    size_floor: u64,
    /// Its size can fall by our own deletes (`PRAGMA auto_vacuum`, which
    /// only another program can have set): no size is held against it.
    size_free: bool,
    /// A name that could not be looked at was said.
    unseen_logged: bool = false,

    const Identity = struct { device: u64, inode: u64 };

    /// The files as `db` has them open, by their names. Called when the
    /// connection has read, which makes all three. The paths are kept.
    pub fn init(
        db: *c.sqlite3,
        path: [:0]const u8,
        wal_path: [:0]const u8,
        shm_path: [:0]const u8,
    ) error{Unwatchable}!Watch {
        assert(wal_path.len == path.len + File.wal.suffix().len);
        assert(shm_path.len == path.len + File.shm.suffix().len);
        var watch: Watch = .{
            .path = path,
            .wal_path = wal_path,
            .shm_path = shm_path,
            .identities = undefined,
            .page_size = std.math.cast(u32, pragma_read(db, "PRAGMA page_size;") orelse
                return error.Unwatchable) orelse return error.Unwatchable,
            .index = WalIndex.init(db) orelse return error.Unwatchable,
            .wal_fd = posix.open(wal_path, .{ .CLOEXEC = true }, 0) catch
                return error.Unwatchable,
            .size_floor = 0,
            .size_free = (pragma_read(db, "PRAGMA auto_vacuum;") orelse 0) != 0,
        };
        errdefer watch.deinit();
        assert(watch.page_size >= 512);
        for (std.enums.values(File)) |file| {
            const stat = watch.stat_of(file) catch return error.Unwatchable;
            watch.identities[@intFromEnum(file)] = .{ .device = stat.dev, .inode = stat.ino };
        }
        const wal_open = posix.fstat(watch.wal_fd) catch return error.Unwatchable;
        if (wal_open.ino != watch.identities[@intFromEnum(File.wal)].inode) {
            return error.Unwatchable;
        }
        return if (watch.look(false) == null) watch else error.Unwatchable;
    }

    pub fn deinit(watch: *Watch) void {
        posix.close(watch.wal_fd);
        watch.* = undefined;
    }

    /// `another_wrote`: a program other than this server has committed to
    /// the database since the last look. A `smaller` is asked about twice
    /// by the caller, with that asked again in between: another program's
    /// checkpoint can cut a file between two of the reads made here.
    pub fn look(watch: *Watch, another_wrote: bool) ?Trouble {
        var sizes: [3]u64 = undefined;
        // Between the -shm's size and the others': it is read in between,
        // and what it counts was written before it was counted.
        var frames: u64 = 0;
        var pages: u64 = 0;
        var salt: [2]u32 = undefined;
        for ([_]File{ .shm, .wal, .database }) |file| {
            const index = @intFromEnum(file);
            const stat = watch.stat_of(file) catch |err| switch (err) {
                error.FileNotFound => return .{ .file = file, .what = .gone },
                else => {
                    // Not known to be gone: a folder closed to this user
                    // for a moment is no reason to end a site.
                    if (!watch.unseen_logged) {
                        watch.unseen_logged = true;
                        log.warn("{s}{s} cannot be looked at ({s}): whether it is still " ++
                            "there is not known. The site runs on (logged once)", .{
                            watch.path, file.suffix(), @errorName(err),
                        });
                    }
                    return null;
                },
            };
            const identity = watch.identities[index];
            if (stat.ino != identity.inode or stat.dev != identity.device) {
                return .{ .file = file, .what = .replaced };
            }
            sizes[index] = @intCast(@max(0, stat.size));
            if (file == .shm) {
                // Read past its end, the memory it is mapped to would end
                // the process.
                if (sizes[index] < WalIndex.region_size) {
                    return .{ .file = .shm, .what = .smaller };
                }
                frames = watch.index.frames();
                pages = watch.index.pages();
                salt = watch.index.salt();
            }
        }
        const wal_size = sizes[@intFromEnum(File.wal)];
        if (wal_size < wal_size_min(frames, watch.page_size)) {
            return .{ .file = .wal, .what = .smaller };
        }
        if (frames > 0 and !watch.wal_begins(salt)) return .{ .file = .wal, .what = .smaller };
        const size = sizes[@intFromEnum(File.database)];
        if (watch.size_free) {
            return if (size == 0) .{ .file = .database, .what = .smaller } else null;
        }
        watch.size_floor = floor_next(watch.size_floor, .{
            .size = size,
            .page_size = watch.page_size,
            .pages = pages,
            .frames = frames,
            .another_wrote = another_wrote,
        }) orelse return .{ .file = .database, .what = .smaller };
        return null;
    }

    /// Whether the -wal begins as SQLite wrote it, with the `salt` of the
    /// -shm. One that was cut has its size again after the next save, and
    /// nothing before it: seen at saves without pause.
    fn wal_begins(watch: *const Watch, salt: [2]u32) bool {
        var header: [wal_header_size]u8 = undefined;
        // Not read is not known: its size and name were right.
        const size = posix.pread(watch.wal_fd, &header, 0) catch return true;
        if (size < header.len) return false;
        return std.mem.eql(u8, header[wal_salt_offset..][0..8], std.mem.asBytes(&salt));
    }

    /// The file as it was opened, by what tells one file from another:
    /// for whoever looks for its locks (`disk.holder_find`).
    pub fn stat_opened(watch: *const Watch, file: File) posix.Stat {
        var stat = std.mem.zeroes(posix.Stat);
        stat.dev = watch.identities[@intFromEnum(file)].device;
        stat.ino = watch.identities[@intFromEnum(file)].inode;
        return stat;
    }

    fn stat_of(watch: *const Watch, file: File) !posix.Stat {
        return posix.fstatatZ(posix.AT.FDCWD, switch (file) {
            .database => watch.path,
            .wal => watch.wal_path,
            .shm => watch.shm_path,
        }, 0);
    }
};

fn wal_size_min(frames: u64, page_size: u32) u64 {
    if (frames == 0) return 0;
    return wal_header_size + frames * (wal_frame_header_size + page_size);
}

const Sizes = struct {
    /// The database's file.
    size: u64,
    page_size: u32,
    /// The database in pages, those still in the -wal with the others; 0
    /// while nothing was written since the -wal was made.
    pages: u64,
    /// The frames of the -wal.
    frames: u64,
    another_wrote: bool,
};

/// The least the database's file may be from here on, or null when it is
/// under the least it could be: it was cut, or written over.
///
/// The server itself never makes it smaller. Another program can, by a
/// commit (`VACUUM`), and then the pages the file does not have are in
/// the -wal, at most one a frame.
fn floor_next(floor: u64, now: Sizes) ?u64 {
    var least = floor;
    if (now.another_wrote) {
        least = @min(least, (now.pages -| now.frames) * now.page_size);
    }
    if (now.size < least) return null;
    if (now.size == 0) return null;
    const database_size = if (now.pages == 0) now.size else now.pages * now.page_size;
    return @max(least, @min(now.size, database_size));
}

/// The beginning of the -shm, as SQLite has it in memory for as long as
/// the connection is open
/// (https://www.sqlite.org/walformat.html#the_wal_index_header).
const WalIndex = struct {
    header: [*]const volatile u32,

    const frames_offset = 16;
    const pages_offset = 20;
    const salt_offset = 32;
    /// SQLite maps it in regions of this size.
    const region_size = 32 * 1024;

    fn init(db: *c.sqlite3) ?WalIndex {
        var file: ?*c.sqlite3_file = null;
        const code = c.sqlite3_file_control(
            db,
            "main",
            c.SQLITE_FCNTL_FILE_POINTER,
            @ptrCast(&file),
        );
        if (code != c.SQLITE_OK) return null;
        const methods: *const c.sqlite3_io_methods = (file orelse return null).pMethods orelse
            return null;
        if (methods.iVersion < 2) return null;
        // The region is mapped since the first read, and is not extended:
        // SQLite answers where it is.
        var region: ?*volatile anyopaque = null;
        const extend = 0;
        if (methods.xShmMap.?(file, 0, region_size, extend, &region) != c.SQLITE_OK) return null;
        return .{ .header = @ptrCast(@alignCast(region orelse return null)) };
    }

    fn frames(index: WalIndex) u32 {
        return index.header[@divExact(frames_offset, @sizeOf(u32))];
    }

    fn salt(index: WalIndex) [2]u32 {
        const first = @divExact(salt_offset, @sizeOf(u32));
        return .{ index.header[first], index.header[first + 1] };
    }

    fn pages(index: WalIndex) u32 {
        return index.header[@divExact(pages_offset, @sizeOf(u32))];
    }
};

fn pragma_read(db: *c.sqlite3, sql: [*:0]const u8) ?i64 {
    var stmt: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, sql, -1, &stmt, null) != c.SQLITE_OK) return null;
    defer _ = c.sqlite3_finalize(stmt);

    if (c.sqlite3_step(stmt) != c.SQLITE_ROW) return null;
    return c.sqlite3_column_int64(stmt, 0);
}

// =====================================================================
// Tests
// =====================================================================

const testing = std.testing;

test "database files: the least a database's file may be, over what each program does to it" {
    const page = 4096;
    const Step = struct {
        size: u64,
        pages: u64,
        frames: u64,
        another_wrote: bool = false,
        floor: ?u64,
    };
    const cases = [_][]const Step{
        // It grows by checkpoints, and saves wait in the -wal between them.
        &.{
            .{ .size = 10, .pages = 0, .frames = 0, .floor = 10 },
            .{ .size = 10, .pages = 14, .frames = 9, .floor = 10 },
            .{ .size = 14, .pages = 14, .frames = 9, .floor = 14 },
            .{ .size = 14, .pages = 14, .frames = 0, .floor = 14 },
        },
        // Cut, by one page and to nothing, with room in the -wal or not.
        &.{
            .{ .size = 10, .pages = 10, .frames = 900, .floor = 10 },
            .{ .size = 9, .pages = 10, .frames = 900, .floor = null },
        },
        &.{
            .{ .size = 1, .pages = 1, .frames = 0, .floor = 1 },
            .{ .size = 0, .pages = 1, .frames = 0, .floor = null },
        },
        // VACUUM by another program, cut in the same tick, and with four
        // pages saved behind it.
        &.{
            .{ .size = 100, .pages = 100, .frames = 0, .floor = 100 },
            .{ .size = 40, .pages = 44, .frames = 4, .another_wrote = true, .floor = 40 },
            .{ .size = 44, .pages = 44, .frames = 4, .floor = 44 },
            .{ .size = 43, .pages = 44, .frames = 4, .floor = null },
        },
        // VACUUM whose checkpoint comes ticks later.
        &.{
            .{ .size = 100, .pages = 100, .frames = 0, .floor = 100 },
            .{ .size = 100, .pages = 40, .frames = 40, .another_wrote = true, .floor = 40 },
            .{ .size = 100, .pages = 41, .frames = 41, .floor = 41 },
            .{ .size = 41, .pages = 41, .frames = 41, .floor = 41 },
        },
        // Another program wrote, and one cut the file by more than the
        // -wal can hold.
        &.{
            .{ .size = 100, .pages = 100, .frames = 0, .floor = 100 },
            .{ .size = 40, .pages = 100, .frames = 59, .another_wrote = true, .floor = null },
        },
    };
    for (cases) |steps| {
        var floor: u64 = 0;
        for (steps) |step| {
            const next = floor_next(floor, .{
                .size = step.size * page,
                .page_size = page,
                .pages = step.pages,
                .frames = step.frames,
                .another_wrote = step.another_wrote,
            });
            const expected: ?u64 = if (step.floor) |pages| pages * page else null;
            try testing.expectEqual(expected, next);
            floor = next orelse break;
        }
    }
}

test "database files: the least the -wal may be" {
    try testing.expectEqual(@as(u64, 0), wal_size_min(0, 4096));
    try testing.expectEqual(@as(u64, 32 + 24 + 4096), wal_size_min(1, 4096));
    try testing.expectEqual(@as(u64, 32 + 1000 * (24 + 65536)), wal_size_min(1000, 65536));
}

/// A database with rows, watched as a server's is.
const Env = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    paths: [3][:0]const u8,
    db: *c.sqlite3,
    watch: Watch,

    fn init(env: *Env) !void {
        env.arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        env.tmp = testing.tmpDir(.{});
        const arena = env.arena_state.allocator();
        const folder = try env.tmp.dir.realpathAlloc(arena, ".");
        for (&env.paths, std.enums.values(File)) |*path, file| {
            path.* = try std.fmt.allocPrintZ(arena, "{s}/x.db{s}", .{ folder, file.suffix() });
        }
        env.db = connect(env.paths[0]);
        run(env.db, "PRAGMA journal_mode=WAL; CREATE TABLE t (b BLOB);");
        run(env.db, "WITH n AS (VALUES(1) UNION ALL SELECT column1 + 1 FROM n LIMIT 400) " ++
            "INSERT INTO t SELECT randomblob(3000) FROM n;");
        run(env.db, "PRAGMA wal_checkpoint(PASSIVE);");
        env.watch = try Watch.init(env.db, env.paths[0], env.paths[1], env.paths[2]);
        try testing.expectEqual(null, env.watch.look(false));
    }

    fn deinit(env: *Env) void {
        env.watch.deinit();
        _ = c.sqlite3_close(env.db);
        env.tmp.cleanup();
        env.arena_state.deinit();
    }

    fn connect(path: [:0]const u8) *c.sqlite3 {
        var db: ?*c.sqlite3 = null;
        const code = c.sqlite3_open(path, &db);
        assert(code == c.SQLITE_OK);
        return db.?;
    }

    fn run(db: *c.sqlite3, sql: [*:0]const u8) void {
        const code = c.sqlite3_exec(db, sql, null, null, null);
        assert(code == c.SQLITE_OK);
    }

    /// Cut to nothing, and written on where it was.
    fn wal_hole(env: *Env) !void {
        const cut = try std.fs.cwd().openFile(env.paths[1], .{ .mode = .read_write });
        defer cut.close();

        try cut.setEndPos(0);
        run(env.db, "INSERT INTO t VALUES (randomblob(3000));");
    }

    fn expect(env: *Env, file: File, what: Trouble.What) !void {
        const trouble = env.watch.look(false) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(Trouble{ .file = file, .what = what }, trouble);
    }
};

test "database files: each file gone, replaced and cut is seen, and named" {
    const cwd = std.fs.cwd();
    for (std.enums.values(File)) |file| {
        const index = @intFromEnum(file);
        for ([_]Trouble.What{ .gone, .replaced, .smaller }) |what| {
            var env: Env = undefined;
            try env.init();
            defer env.deinit();

            // Saves in the -wal.
            Env.run(env.db, "INSERT INTO t VALUES (randomblob(3000));");
            try testing.expectEqual(null, env.watch.look(false));
            const path = env.paths[index];
            switch (what) {
                .gone => try cwd.rename(path, try std.fs.path.join(
                    env.arena_state.allocator(),
                    &.{ std.fs.path.dirname(path).?, "moved" },
                )),
                .replaced => {
                    const other = try std.fmt.allocPrint(
                        env.arena_state.allocator(),
                        "{s}.other",
                        .{path},
                    );
                    try cwd.copyFile(path, cwd, other, .{});
                    try cwd.rename(other, path);
                },
                .smaller => {
                    const cut = try cwd.openFile(path, .{ .mode = .read_write });
                    defer cut.close();

                    // The -wal is as long as it once was: its end is of
                    // saves that are in the database's file by now.
                    const size = (try cut.stat()).size;
                    try cut.setEndPos(if (file == .wal) 100 else size - 1);
                },
            }
            try env.expect(file, what);
        }
    }
}

test "database files: a -wal that was cut and written on is seen" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    Env.run(env.db, "INSERT INTO t VALUES (randomblob(3000));");
    try testing.expectEqual(null, env.watch.look(false));
    try env.wal_hole();
    try env.expect(.wal, .smaller);
}

test "database files: what another program may do to a database is no trouble" {
    var env: Env = undefined;
    try env.init();
    defer env.deinit();

    const other = Env.connect(env.paths[0]);
    defer _ = c.sqlite3_close(other);

    const size_before = (try std.fs.cwd().statFile(env.paths[0])).size;
    Env.run(other, "DELETE FROM t WHERE rowid > 20; VACUUM; PRAGMA wal_checkpoint(TRUNCATE);");
    const size_after = (try std.fs.cwd().statFile(env.paths[0])).size;
    try testing.expect(size_after < size_before / 2);
    try testing.expectEqual(@as(u64, 0), (try std.fs.cwd().statFile(env.paths[1])).size);
    // Asked without the knowledge that another wrote, it is the first of
    // the two looks; with it, the second.
    try env.expect(.database, .smaller);
    try testing.expectEqual(null, env.watch.look(true));
    Env.run(env.db, "INSERT INTO t VALUES (randomblob(3000));");
    try testing.expectEqual(null, env.watch.look(false));
}
