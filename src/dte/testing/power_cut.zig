//! A disk whose machine loses its power, for tests: what a program does
//! to the files of one folder is recorded while it runs, and afterwards
//! every state the disk can be in is made from the record, for a cut
//! after each step.
//!
//! What a program may count on is what was synced, and nothing else:
//!
//! - A name made, or deleted, or given to another file is on the disk
//!   when its folder is synced. Before that each is there or not, whatever
//!   the others are. One rename is one change, which a file system does
//!   whole.
//! - Bytes written are on the disk when their file is synced. Before that
//!   each write is there, or gone, or there in some of its sectors.
//!
//! A real file system loses fewer of them, in an order of its own; what
//! holds here holds on each. Two sources are recorded: SQLite's writes and
//! syncs, where it asks the system for them (its VFS), and ours
//! (`database_copy.sync`). What was made and deleted is seen by looking at
//! the folder at each of those steps, so no deletion has to report itself.
//! Between two steps nothing is synced, so a cut there leaves what a cut
//! at the next step can leave too.

const std = @import("std");
const assert = std.debug.assert;
const posix = std.posix;

const stdx = @import("stdx");
const PRNG = stdx.PRNG;

const authorizer = @import("../authorizer.zig");
const database_copy = @import("../database_copy.zig");
const c = @import("../sqlite.zig").c;

/// What a disk writes whole or not at all.
const sector_size = 512;

/// The largest file of a test's folder.
const file_size_max = 4 << 20;

const File = u32;

/// `null` for the file: a folder.
const Name = struct { path: []const u8, file: ?File };

const Event = union(enum) {
    made: Name,
    gone: []const u8,
    renamed: struct { from: []const u8, to: []const u8 },
    written: struct { file: File, write: Write },
    file_synced: File,
    folder_synced: []const u8,
};

const Write = union(enum) {
    bytes: struct { offset: usize, bytes: []const u8 },
    size: usize,
};

/// The folder as a cut left it: every file by its path in it, and folders,
/// whose content is null, before what is in them.
pub const State = []const Entry;
pub const Entry = struct { path: []const u8, content: ?[]const u8 };

/// SQLite syncs a folder with the first sync of a journal it made there, so
/// that the journal's name is on the disk (`UNIXFILE_DIRSYNC` in its
/// source). Our own names go with it, by luck: a test of ours alone leaves
/// it out.
pub const Journals = enum { sync_folder, alone };

pub const Recorder = struct {
    arena: std.mem.Allocator,
    /// The folder's own path, with no link in it: SQLite names files so.
    root: []const u8,
    /// Each file's bytes when it was first seen.
    files: std.ArrayListUnmanaged([]const u8) = .empty,
    names_first: []const Name = &.{},
    events: std.ArrayListUnmanaged(Event) = .empty,
    seen: std.ArrayListUnmanaged(Seen) = .empty,
    opened: std.ArrayListUnmanaged(Opened) = .empty,
    journals: Journals,

    const Seen = struct { name: Name, inode: posix.ino_t };
    /// `names_folder`: a sync of the file is one of its folder too.
    const Opened = struct {
        handle: *c.sqlite3_file,
        file: File,
        names_folder: bool,
        usual: *const c.sqlite3_io_methods,
    };

    /// Record until `end`. What is in the folder now is on the disk.
    pub fn begin(
        recorder: *Recorder,
        arena: std.mem.Allocator,
        root: []const u8,
        journals: Journals,
    ) !void {
        assert(active == null);
        recorder.* = .{ .arena = arena, .root = root, .journals = journals };
        recorder.look();
        const names = try arena.alloc(Name, recorder.seen.items.len);
        for (names, recorder.seen.items) |*name, seen| name.* = seen.name;
        recorder.names_first = names;
        recorder.events = .empty;
        active = recorder;
        database_copy.test_synced = synced;
        shims_install();
    }

    pub fn end(recorder: *Recorder) void {
        assert(active == recorder);
        recorder.look();
        shims_remove();
        database_copy.test_synced = null;
        active = null;
        recorder.complete_check();
    }

    /// Nothing the program did is open to a power cut any more.
    pub fn settled(recorder: *const Recorder) bool {
        var disk = Disk.init(recorder);
        for (recorder.events.items) |*event| disk.apply(event);
        for (disk.names_pending.items) |change| {
            // The names in a folder that is gone are gone with it.
            const folder = folder_of(&change);
            if (folder.len == 0 or name_find(disk.names.items, folder) != null) return false;
        }
        for (disk.writes_pending.items) |pending| {
            for (disk.names.items) |name| if (name.file == pending.file) return false;
        }
        return true;
    }

    /// What the folder has now, against what it had.
    fn look(recorder: *Recorder) void {
        const found = recorder.folder_read() catch |err| std.debug.panic("{}", .{err});
        // Backwards: a folder is deleted after what is in it.
        var index = recorder.seen.items.len;
        while (index > 0) {
            index -= 1;
            const seen = recorder.seen.items[index];
            if (find(found, seen.name.path, seen.inode) != null) continue;
            _ = recorder.seen.orderedRemove(index);
            const moved: ?*Found = for (found) |*entry| {
                if (entry.inode == seen.inode and !recorder.has(entry)) break entry;
            } else null;
            if (moved) |entry| {
                recorder.add(.{ .renamed = .{ .from = seen.name.path, .to = entry.path } });
                recorder.see(.{ .path = entry.path, .file = seen.name.file }, entry.inode);
            } else {
                recorder.add(.{ .gone = seen.name.path });
            }
        }
        for (found) |*entry| {
            if (recorder.has(entry)) continue;
            const name: Name = .{ .path = entry.path, .file = if (entry.content) |content| file: {
                recorder.files.append(recorder.arena, content) catch @panic("OOM");
                break :file @intCast(recorder.files.items.len - 1);
            } else null };
            recorder.add(.{ .made = name });
            recorder.see(name, entry.inode);
        }
        assert(recorder.seen.items.len == found.len);
    }

    fn add(recorder: *Recorder, event: Event) void {
        recorder.events.append(recorder.arena, event) catch @panic("OOM");
    }

    fn see(recorder: *Recorder, name: Name, inode: posix.ino_t) void {
        recorder.seen.append(recorder.arena, .{ .name = name, .inode = inode }) catch
            @panic("OOM");
    }

    fn has(recorder: *const Recorder, entry: *const Found) bool {
        for (recorder.seen.items) |seen| {
            if (seen.inode == entry.inode and std.mem.eql(u8, seen.name.path, entry.path)) {
                return true;
            }
        }
        return false;
    }

    const Found = struct { path: []const u8, inode: posix.ino_t, content: ?[]const u8 };

    fn find(found: []const Found, path: []const u8, inode: posix.ino_t) ?*const Found {
        for (found) |*entry| {
            if (entry.inode == inode and std.mem.eql(u8, entry.path, path)) return entry;
        }
        return null;
    }

    fn folder_read(recorder: *Recorder) ![]Found {
        const arena = recorder.arena;
        var found: std.ArrayListUnmanaged(Found) = .empty;
        var root = try std.fs.openDirAbsolute(recorder.root, .{ .iterate = true });
        defer root.close();

        var walker = try root.walk(arena);
        while (try walker.next()) |entry| {
            const path = try arena.dupe(u8, entry.path);
            const stat = try posix.fstatat(root.fd, path, posix.AT.SYMLINK_NOFOLLOW);
            const folder = entry.kind == .directory;
            assert(folder or entry.kind == .file);
            // Read only when it is new: a close of the database's file
            // drops the locks SQLite has on it, and a new one has none.
            const known = recorder.has(&.{ .path = path, .inode = stat.ino, .content = null });
            const content: ?[]const u8 = if (folder)
                null
            else if (known) "" else try root.readFileAlloc(arena, path, file_size_max);
            try found.append(arena, .{ .path = path, .inode = stat.ino, .content = content });
        }
        return found.items;
    }

    /// The record tells the whole of what is in the folder now, or a write
    /// went past it.
    fn complete_check(recorder: *Recorder) void {
        var disk = Disk.init(recorder);
        for (recorder.events.items) |*event| disk.apply(event);
        const state = disk.state_make(recorder.arena, .all, null);
        var count: usize = 0;
        for (state) |entry| {
            // Shared memory, which SQLite writes with no call.
            if (std.mem.endsWith(u8, entry.path, "-shm")) continue;
            const content = entry.content orelse continue;
            const path = std.fs.path.join(recorder.arena, &.{ recorder.root, entry.path }) catch
                @panic("OOM");
            const now = std.fs.cwd().readFileAlloc(recorder.arena, path, file_size_max) catch |err|
                std.debug.panic("{s}: {}", .{ path, err });
            if (!std.mem.eql(u8, now, content)) std.debug.panic("{s}: not as recorded", .{path});
            count += 1;
        }
        assert(state.len == recorder.seen.items.len);
        assert(count <= state.len);
    }

    fn file_of(recorder: *const Recorder, path: []const u8) ?File {
        for (recorder.seen.items) |seen| {
            if (std.mem.eql(u8, seen.name.path, path)) return seen.name.file;
        }
        return null;
    }

    /// The path in the folder; null when it is not under it.
    fn path_in(recorder: *const Recorder, path: []const u8) ?[]const u8 {
        if (!std.mem.startsWith(u8, path, recorder.root)) return null;
        if (path.len <= recorder.root.len + 1) return null;
        return if (path[recorder.root.len] == '/') path[recorder.root.len + 1 ..] else null;
    }
};

/// What is on the disk for sure, and what may be.
const Disk = struct {
    arena: std.mem.Allocator,
    names: std.ArrayListUnmanaged(Name),
    names_pending: std.ArrayListUnmanaged(Event) = .empty,
    contents: [][]const u8,
    writes_pending: std.ArrayListUnmanaged(Pending) = .empty,

    const Pending = struct { file: File, write: Write };

    fn init(recorder: *const Recorder) Disk {
        const arena = recorder.arena;
        var names: std.ArrayListUnmanaged(Name) = .empty;
        names.appendSlice(arena, recorder.names_first) catch @panic("OOM");
        return .{
            .arena = arena,
            .names = names,
            .contents = arena.dupe([]const u8, recorder.files.items) catch @panic("OOM"),
        };
    }

    fn apply(disk: *Disk, event: *const Event) void {
        switch (event.*) {
            .made, .gone, .renamed => {
                disk.names_pending.append(disk.arena, event.*) catch @panic("OOM");
            },
            .written => |written| disk.writes_pending.append(disk.arena, .{
                .file = written.file,
                .write = written.write,
            }) catch @panic("OOM"),
            .file_synced => |file| {
                var kept: usize = 0;
                for (disk.writes_pending.items) |pending| {
                    if (pending.file == file) {
                        disk.contents[file] = written_content(
                            disk.arena,
                            disk.contents[file],
                            &pending.write,
                            null,
                        );
                    } else {
                        disk.writes_pending.items[kept] = pending;
                        kept += 1;
                    }
                }
                disk.writes_pending.shrinkRetainingCapacity(kept);
            },
            .folder_synced => |folder| {
                var kept: usize = 0;
                for (disk.names_pending.items) |change| {
                    if (std.mem.eql(u8, folder_of(&change), folder)) {
                        name_change(disk.arena, &disk.names, &change);
                    } else {
                        disk.names_pending.items[kept] = change;
                        kept += 1;
                    }
                }
                disk.names_pending.shrinkRetainingCapacity(kept);
            },
        }
    }

    fn pending_count(disk: *const Disk) usize {
        return disk.names_pending.items.len + disk.writes_pending.items.len;
    }

    const Choice = union(enum) { none, all, only: usize, without: usize, torn: usize, random };
    const Fate = enum { there, gone, torn };

    fn fate(choice: Choice, index: usize, prng: ?*PRNG) Fate {
        return switch (choice) {
            .none => .gone,
            .all => .there,
            .only => |only| if (index == only) .there else .gone,
            .without => |without| if (index == without) .gone else .there,
            .torn => |torn| if (index == torn) .torn else .there,
            .random => prng.?.enum_uniform(Fate),
        };
    }

    /// The disk after a cut, when `choice` says what of the pending is on it.
    fn state_make(
        disk: *const Disk,
        arena: std.mem.Allocator,
        choice: Choice,
        prng: ?*PRNG,
    ) State {
        var names: std.ArrayListUnmanaged(Name) = .empty;
        names.appendSlice(arena, disk.names.items) catch @panic("OOM");
        for (disk.names_pending.items, 0..) |*change, index| {
            // A name is there or not: none is half there.
            const there = fate(choice, index, prng) != .gone;
            if (there) name_change(arena, &names, change);
        }
        const contents = arena.dupe([]const u8, disk.contents) catch @panic("OOM");
        for (disk.writes_pending.items, disk.names_pending.items.len..) |*pending, index| {
            const content = &contents[pending.file];
            switch (fate(choice, index, prng)) {
                .gone => {},
                .there => content.* = written_content(arena, content.*, &pending.write, null),
                .torn => content.* = written_content(arena, content.*, &pending.write, prng.?),
            }
        }
        var state: std.ArrayListUnmanaged(Entry) = .empty;
        for (names.items) |name| {
            // What is in a folder that is gone is gone with it.
            const folder = std.fs.path.dirname(name.path) orelse "";
            if (folder.len > 0 and name_find(names.items, folder) == null) continue;
            state.append(arena, .{
                .path = name.path,
                .content = if (name.file) |file| contents[file] else null,
            }) catch @panic("OOM");
        }
        std.mem.sort(Entry, state.items, {}, entry_before);
        return state.items;
    }

    fn entry_before(_: void, a: Entry, b: Entry) bool {
        return std.mem.lessThan(u8, a.path, b.path);
    }
};

fn folder_of(change: *const Event) []const u8 {
    const path = switch (change.*) {
        .made => |name| name.path,
        .gone => |path| path,
        .renamed => |renamed| renamed.to,
        else => unreachable,
    };
    return std.fs.path.dirname(path) orelse "";
}

fn name_find(names: []const Name, path: []const u8) ?usize {
    for (names, 0..) |name, index| if (std.mem.eql(u8, name.path, path)) return index;
    return null;
}

fn name_change(
    arena: std.mem.Allocator,
    names: *std.ArrayListUnmanaged(Name),
    change: *const Event,
) void {
    switch (change.*) {
        .made => |name| {
            if (name_find(names.items, name.path)) |index| _ = names.orderedRemove(index);
            names.append(arena, name) catch @panic("OOM");
        },
        .gone => |path| if (name_find(names.items, path)) |index| {
            _ = names.orderedRemove(index);
        },
        .renamed => |renamed| {
            // Its own name was not on the disk: neither is this one.
            const index = name_find(names.items, renamed.from) orelse return;
            names.items[index].path = renamed.to;
        },
        else => unreachable,
    }
}

/// `content` after `write`; with `torn`, after some of its sectors.
fn written_content(
    arena: std.mem.Allocator,
    content: []const u8,
    write: *const Write,
    torn: ?*PRNG,
) []const u8 {
    switch (write.*) {
        // A file's size is one number: there or not.
        .size => |size| {
            if (torn) |prng| if (prng.boolean()) return content;
            const cut = arena.alloc(u8, size) catch @panic("OOM");
            @memset(cut, 0);
            const kept = @min(size, content.len);
            stdx.copy_disjoint(.exact, u8, cut[0..kept], content[0..kept]);
            return cut;
        },
        .bytes => |bytes| {
            const end = bytes.offset + bytes.bytes.len;
            const whole = arena.alloc(u8, @max(end, content.len)) catch @panic("OOM");
            @memset(whole, 0);
            stdx.copy_disjoint(.exact, u8, whole[0..content.len], content);
            var offset = bytes.offset;
            while (offset < end) {
                const next = @min(end, (offset / sector_size + 1) * sector_size);
                defer offset = next;

                if (torn) |prng| if (prng.boolean()) continue;
                const from = bytes.bytes[offset - bytes.offset ..][0 .. next - offset];
                stdx.copy_disjoint(.exact, u8, whole[offset..next], from);
            }
            return whole;
        },
    }
}

/// The pending changes that are tried alone, left out and torn at each
/// step; of more, that many by chance. And the mixes by chance alone. What
/// they bound: a test's time, which goes by the states. An excess: another
/// seed meets it, or a step before or after.
const changes_tried_max = 16;
const mixes_random = 8;

/// Every different state a cut can leave, given to `check` once. How many
/// there were.
pub fn cuts(
    recorder: *const Recorder,
    prng: *PRNG,
    context: anytype,
    comptime check: fn (@TypeOf(context), State) anyerror!void,
) !u32 {
    var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer scratch.deinit();

    var tried: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var disk = Disk.init(recorder);
    for (0..recorder.events.items.len + 1) |step| {
        if (step > 0) disk.apply(&recorder.events.items[step - 1]);
        for (0..2 + 3 * changes_tried_max + mixes_random) |mix| {
            const choice = choice_of(mix, disk.pending_count(), prng) orelse continue;
            _ = scratch.reset(.retain_capacity);
            const state = disk.state_make(scratch.allocator(), choice, prng);
            const entry = try tried.getOrPut(recorder.arena, state_hash(state));
            if (entry.found_existing) continue;
            check(context, state) catch |err| {
                recorder_print(recorder, step);
                std.debug.print("power cut there, with {} of what was not synced:\n", .{choice});
                for (state) |file| std.debug.print("  there: {s} ({?d} bytes)\n", .{
                    file.path, if (file.content) |content| content.len else null,
                });
                return err;
            };
        }
    }
    return tried.count();
}

/// Null when there is not so much pending.
fn choice_of(mix: usize, pending: usize, prng: *PRNG) ?Disk.Choice {
    switch (mix) {
        0 => return .none,
        1 => return .all,
        else => {},
    }
    if (pending == 0) return null;
    if (mix >= 2 + 3 * changes_tried_max) return .random;
    const slot = (mix - 2) / 3;
    if (slot >= pending) return null;
    const index = if (pending <= changes_tried_max)
        slot
    else
        prng.int_inclusive(usize, pending - 1);
    return switch ((mix - 2) % 3) {
        0 => .{ .only = index },
        1 => .{ .without = index },
        2 => .{ .torn = index },
        else => unreachable,
    };
}

fn state_hash(state: State) u64 {
    var hash = std.hash.Wyhash.init(0);
    for (state) |entry| {
        hash.update(entry.path);
        hash.update(&.{ 0, @intFromBool(entry.content != null) });
        if (entry.content) |content| {
            hash.update(std.mem.asBytes(&content.len));
            hash.update(content);
        }
    }
    return hash.final();
}

fn recorder_print(recorder: *const Recorder, steps: usize) void {
    for (recorder.events.items[0..steps]) |event| switch (event) {
        .made => |name| std.debug.print("  made {s}\n", .{name.path}),
        .gone => |path| std.debug.print("  deleted {s}\n", .{path}),
        .renamed => |names| std.debug.print("  {s} is now {s}\n", .{ names.from, names.to }),
        .written => |written| std.debug.print("  file {d}: {s}\n", .{
            written.file, if (written.write == .size) "cut" else "written",
        }),
        .file_synced => |file| std.debug.print("  file {d}: synced\n", .{file}),
        .folder_synced => |path| std.debug.print("  folder '{s}': synced\n", .{path}),
    };
}

// ---------------------------------------------------------------------
// Where the steps are seen
// ---------------------------------------------------------------------

/// One at a time: SQLite's calls name no test.
var active: ?*Recorder = null;

fn synced(fd: posix.fd_t) void {
    const recorder = active.?;
    recorder.look();
    const inode = (posix.fstat(fd) catch |err| std.debug.panic("{}", .{err})).ino;
    for (recorder.seen.items) |seen| {
        if (seen.inode != inode) continue;
        if (seen.name.file) |file| return recorder.add(.{ .file_synced = file });
        return recorder.add(.{ .folder_synced = seen.name.path });
    }
    const root = posix.fstatat(posix.AT.FDCWD, recorder.root, 0) catch |err|
        std.debug.panic("{}", .{err});
    if (root.ino == inode) recorder.add(.{ .folder_synced = "" });
}

/// SQLite's own, and the one the server's connections are opened on, a
/// copy of it (`authorizer.zig`).
const Shim = struct { vfs: *c.sqlite3_vfs, usual: c.sqlite3_vfs };
var shims: [2]Shim = undefined;

/// SQLite's calls on an open file, ours in the place of three. It has a
/// set for a file it locks and one for a file it does not.
const Methods = struct { usual: *const c.sqlite3_io_methods, ours: c.sqlite3_io_methods };
var methods: stdx.BoundedArrayType(Methods, 4) = .{};

fn methods_ours(usual: *const c.sqlite3_io_methods) *const c.sqlite3_io_methods {
    for (methods.slice()) |*known| if (known.usual == usual) return &known.ours;
    var ours = usual.*;
    ours.xWrite = write_shim;
    ours.xTruncate = truncate;
    ours.xSync = sync;
    methods.push(.{ .usual = usual, .ours = ours });
    const slice = methods.slice();
    return &slice[slice.len - 1].ours;
}

fn shims_install() void {
    // The server's is made by the first connection.
    var first: ?*c.sqlite3 = null;
    assert(authorizer.open(":memory:", &first, .create) == c.SQLITE_OK);
    assert(c.sqlite3_close(first) == c.SQLITE_OK);
    shims = .{
        .{ .vfs = c.sqlite3_vfs_find(null), .usual = undefined },
        .{ .vfs = c.sqlite3_vfs_find(authorizer.vfs_name), .usual = undefined },
    };
    assert(shims[0].vfs != shims[1].vfs);
    for (&shims) |*shim| {
        shim.usual = shim.vfs.*;
        shim.vfs.xOpen = open;
        shim.vfs.xDelete = delete;
    }
}

fn shims_remove() void {
    for (&shims) |*shim| shim.vfs.* = shim.usual;
}

fn open(
    vfs: [*c]c.sqlite3_vfs,
    name: [*c]const u8,
    handle: [*c]c.sqlite3_file,
    flags: c_int,
    flags_out: [*c]c_int,
) callconv(.c) c_int {
    const code = shims[0].usual.xOpen.?(vfs, name, handle, flags, flags_out);
    if (code != c.SQLITE_OK or name == null) return code;
    const recorder = active.?;
    const path = recorder.path_in(std.mem.span(name)) orelse return code;
    recorder.look();
    recorder.opened.append(recorder.arena, .{
        .handle = handle,
        .file = recorder.file_of(path).?,
        .names_folder = recorder.journals == .sync_folder and
            flags & c.SQLITE_OPEN_CREATE != 0 and flags & (c.SQLITE_OPEN_WAL |
            c.SQLITE_OPEN_MAIN_JOURNAL | c.SQLITE_OPEN_SUPER_JOURNAL) != 0,
        .usual = handle.*.pMethods,
    }) catch @panic("OOM");
    handle.*.pMethods = methods_ours(handle.*.pMethods);
    return code;
}

fn opened_find(recorder: *Recorder, handle: *c.sqlite3_file) *Recorder.Opened {
    // The last: a place in memory is used again.
    var index = recorder.opened.items.len;
    while (index > 0) {
        index -= 1;
        if (recorder.opened.items[index].handle == handle) return &recorder.opened.items[index];
    }
    unreachable;
}

fn write_shim(
    handle: [*c]c.sqlite3_file,
    bytes: ?*const anyopaque,
    size: c_int,
    offset: c.sqlite3_int64,
) callconv(.c) c_int {
    const recorder = active.?;
    const opened = opened_find(recorder, handle);
    const code = opened.usual.xWrite.?(handle, bytes, size, offset);
    if (code != c.SQLITE_OK) return code;
    const from = @as([*]const u8, @ptrCast(bytes.?))[0..@intCast(size)];
    recorder.look();
    recorder.add(.{ .written = .{ .file = opened.file, .write = .{ .bytes = .{
        .offset = @intCast(offset),
        .bytes = recorder.arena.dupe(u8, from) catch @panic("OOM"),
    } } } });
    return code;
}

fn truncate(handle: [*c]c.sqlite3_file, size: c.sqlite3_int64) callconv(.c) c_int {
    const recorder = active.?;
    const opened = opened_find(recorder, handle);
    const code = opened.usual.xTruncate.?(handle, size);
    if (code != c.SQLITE_OK) return code;
    recorder.look();
    recorder.add(.{ .written = .{ .file = opened.file, .write = .{ .size = @intCast(size) } } });
    return code;
}

fn sync(handle: [*c]c.sqlite3_file, flags: c_int) callconv(.c) c_int {
    const recorder = active.?;
    const opened = opened_find(recorder, handle);
    const code = opened.usual.xSync.?(handle, flags);
    if (code != c.SQLITE_OK) return code;
    recorder.look();
    recorder.add(.{ .file_synced = opened.file });
    if (opened.names_folder) recorder.add(.{ .folder_synced = "" });
    opened.names_folder = false;
    return code;
}

fn delete(vfs: [*c]c.sqlite3_vfs, name: [*c]const u8, folder_too: c_int) callconv(.c) c_int {
    const code = shims[0].usual.xDelete.?(vfs, name, folder_too);
    const recorder = active.?;
    if (recorder.path_in(std.mem.span(name)) == null) return code;
    recorder.look();
    if (code == c.SQLITE_OK and folder_too != 0) recorder.add(.{ .folder_synced = "" });
    return code;
}
