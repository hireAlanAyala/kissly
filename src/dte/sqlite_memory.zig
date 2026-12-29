//! What the C library does with memory SQLite frees: keeps it for the
//! next statement, in place of giving it to the system and fetching it
//! again at every one.
//!
//! SQLite takes 87 KB at once for each temporary table and frees it when
//! the statement ends, and it makes one for each `IN (...)` list, of a
//! CHECK too. glibc gives memory back once more than 128 KB is free at
//! the top of its heap, so a statement with two such tables open at a
//! time gave it back and fetched it at every run. An order of the
//! example (three CHECKs with a list) cost 30 page faults, half of the
//! server's system time for it. A value of 100 KB and a DISTINCT of
//! 1,000 wide rows had the same.
//!
//! Considered, and not taken: SQLite taking its pages one at a time
//! (`SQLITE_CONFIG_PAGECACHE` of none), which ends it for the lists and
//! not for large tables or values; a pool of pages given at startup,
//! which the page cache of the database fills first; a heap of a fixed
//! size (`SQLITE_CONFIG_HEAP`), past which a request fails.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const log = std.log.scoped(.sqlite_memory);

/// The free memory glibc keeps at the top of its heap, and the size from
/// which it takes a block from the system by itself and gives it back
/// when it is freed.
///
/// What they bound: the memory kept with nothing in it. Why this number:
/// SQLite lets a temporary table, and a sort, hold about 2 MB
/// (`cache_size`, its default) before they go to a file, so 4 MB is one
/// of each. With 1 MB a sort of 5,000 rows had 300 faults, where it had
/// none before. What is past them gets: what it got before, memory from
/// the system each time, which is slower and fails nothing. Left alone,
/// glibc raises both by itself when a block over 128 KB is freed, to 64
/// and 32 MB: setting them ends that too.
const heap_top_keep = 4 * 1024 * 1024;
const block_own_min = 4 * 1024 * 1024;

/// The settings are glibc's: another C library has no such function.
const supported = builtin.os.tag == .linux and builtin.abi.isGnu();

/// `malloc.h`.
const M_TRIM_THRESHOLD = -1;
const M_MMAP_THRESHOLD = -3;
extern "c" fn mallopt(parameter: c_int, value: c_int) c_int;

/// Set for the whole process, in which nothing but SQLite takes much
/// from the C library: Zig's allocators ask the system. The storage calls
/// it as it opens, so every program that runs a project's SQL has it;
/// again is the same as once. Refused, the server is slower and as right.
pub fn keep_freed() void {
    if (!supported) return;
    if (!set(heap_top_keep, block_own_min)) {
        log.warn("the C library refused to keep freed memory: some statements will be slower", .{});
    }
}

fn set(trim_threshold: c_int, mmap_threshold: c_int) bool {
    assert(trim_threshold > 0);
    assert(mmap_threshold > 0);
    const trim = mallopt(M_TRIM_THRESHOLD, trim_threshold);
    const mmap = mallopt(M_MMAP_THRESHOLD, mmap_threshold);
    return trim == 1 and mmap == 1;
}

const testing = std.testing;
const Storage = @import("storage.zig").SqliteStorageType(null);

/// The statement runs in a transaction, as a request's does. Its row is
/// deleted, so the database does not grow.
fn test_run(storage: *Storage) !void {
    storage.begin();
    const insert = "INSERT INTO states VALUES (1, 'a', 'b', 'c')";
    try testing.expect(storage.execute_raw(insert, "", 0));
    try testing.expect(storage.execute_raw("DELETE FROM states", "", 0));
    storage.commit();
}

fn test_faults_count() isize {
    return std.posix.getrusage(std.posix.rusage.THREAD).minflt;
}

/// The most page faults 100 runs had, over a few layouts of the heap:
/// where the tables land in it decides whether they are given back. A
/// hole they fit in hides it, so before each the holes are filled.
fn test_faults_max(storage: *Storage) !isize {
    const layouts = 8;
    const fill_blocks = 256;
    var held: [layouts][fill_blocks]?*anyopaque = undefined;
    var faults_max: isize = 0;
    for (&held, 0..) |*blocks, layout| {
        for (0..20) |_| try test_run(storage);
        for (blocks[1..]) |*block| block.* = std.c.malloc(4000);
        blocks[0] = std.c.malloc((layout + 1) * 16 * 1024);
        for (0..20) |_| try test_run(storage);

        const before = test_faults_count();
        for (0..100) |_| try test_run(storage);
        faults_max = @max(faults_max, test_faults_count() - before);
    }
    for (&held) |*blocks| {
        for (blocks) |block| std.c.free(block);
    }
    return faults_max;
}

test "sqlite memory: a statement with three temporary tables fetches none again" {
    if (!supported) return error.SkipZigTest;

    // As a process starts. A large block freed by a test before this one
    // would have raised them, and hidden that `open` does not.
    const glibc_default = 128 * 1024;
    try testing.expect(set(glibc_default, glibc_default));
    defer keep_freed();

    // `open` sets them.
    var storage = try Storage.init(":memory:");
    defer storage.deinit();

    storage.script_execute(
        \\CREATE TABLE states (
        \\    id INTEGER PRIMARY KEY,
        \\    x TEXT CHECK (x IN ('a', 'b', 'c', 'd')),
        \\    y TEXT CHECK (y IN ('a', 'b', 'c', 'd')),
        \\    z TEXT CHECK (z IN ('a', 'b', 'c', 'd'))
        \\);
    );
    storage.changes_check();
    try testing.expect(try test_faults_max(&storage) < 100);

    // And without them there is something to see: ten a run at least.
    try testing.expect(set(glibc_default, glibc_default));
    try testing.expect(try test_faults_max(&storage) > 1000);
}
