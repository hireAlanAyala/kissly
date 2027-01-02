const std = @import("std");
const paths = @import("dte/testing/paths.zig");
const stdx = @import("stdx");
const testing = std.testing;
const assert = std.debug.assert;
const wal_mod = @import("dte/wal.zig");
const Wal = wal_mod.WalType(Operations);
const pd = @import("dte/pending_dispatch.zig");
const wt = @import("wal_testing.zig");
const checksum = @import("dte/checksum.zig").checksum;
const project_shapes = @import("dte/project.zig");
const protocol = @import("dte/protocol.zig");
const marks = @import("dte/marks.zig");
const pack_fields = @import("dte/pack_fields.zig");
const revocations = @import("dte/revocations.zig");

/// The log and the pending index are the framework's and take any
/// project's operations. These are this file's own: two that dispatch,
/// and the workers they name.
const Operation = enum(u16) {
    root = 0,
    create_product = 1,
    create_order = 2,
    charge_payment = 3,
    process_image = 4,
    slow_worker = 5,
    worker_a = 6,
    /// Past one byte: an operation's number is two.
    worker_b = 300,

    /// Everything here writes: a handler that dispatches, and a
    /// worker's completion.
    pub fn is_mutation(operation: Operation) bool {
        return operation != .root;
    }

    pub fn is_worker(operation: Operation) bool {
        return switch (operation) {
            .charge_payment, .process_image, .slow_worker, .worker_a, .worker_b => true,
            .root, .create_product, .create_order => false,
        };
    }
};
const Operations = project_shapes.EnumOperationsType(Operation);

/// As many dispatches as an index of these workers has room for.
const pending_max = pd.entries_max(Operations);

fn test_path() [:0]const u8 {
    // The process's id in the name: two test binaries, or the gates of
    // two checkouts on one machine, run at once without sharing a log.
    const static = struct {
        var buf: [paths.path_max]u8 = undefined;
    };
    return paths.temporary(&static.buf, "web_wal_test", ".wal");
}

/// The marker a database would hold for the log under test.
var marker = wt.Marker{};

fn cleanup() void {
    wt.remove(test_path());
    marker = .{};
}

// Sample SQL writes for testing — same format as sidecar protocol.
fn sample_writes() struct { data: [128]u8, len: usize } {
    var buf: [128]u8 = undefined;
    var pos: usize = 0;
    // Write 1: "INSERT INTO t VALUES (?1)" with 1 integer param (42).
    const sql = "INSERT INTO t VALUES (?1)";
    std.mem.writeInt(u16, buf[pos..][0..2], sql.len, .big);
    pos += 2;
    stdx.copy_disjoint(.exact, u8, buf[pos..][0..sql.len], sql);
    pos += sql.len;
    buf[pos] = 1; // 1 param
    pos += 1;
    buf[pos] = 0x01; // integer tag
    pos += 1;
    std.mem.writeInt(i64, buf[pos..][0..8], 42, .little);
    pos += 8;
    return .{ .data = buf, .len = pos };
}

test "WAL create and recover" {
    cleanup();
    defer cleanup();

    // Create a new WAL, write some entries.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 1), wal.op);
        try testing.expect(!wal.disabled);
        wal.invariants();

        const writes = sample_writes();
        var scratch: [4096]u8 = undefined;
        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1000,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        wal.invariants();
        try testing.expectEqual(@as(u64, 2), wal.op);

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1001,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        wal.invariants();
        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // Reopen — should recover op=3.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 3), wal.op);
        try testing.expect(!wal.disabled);
        wal.invariants();

        // Can continue appending.
        const writes = sample_writes();
        var scratch: [4096]u8 = undefined;
        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1002,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        try testing.expectEqual(@as(u64, 4), wal.op);
    }
}

test "WAL: a file that is not a log is refused and left as it is" {
    cleanup();
    defer cleanup();

    // As long as a root entry, so it is not mistaken for an unfinished one.
    const contents = "somebody else's file, or a log of another version. " ** 4;
    comptime assert(contents.len >= @sizeOf(Wal.RootEntry));
    try std.fs.cwd().writeFile(.{ .sub_path = test_path(), .data = contents });

    try testing.expectError(error.NotALog, Wal.init(test_path(), null, marker.identity()));

    var buffer: [512]u8 = undefined;
    const kept = try std.fs.cwd().readFile(test_path(), &buffer);
    try testing.expectEqualStrings(contents, kept);

    // Shorter than a root entry and not the beginning of one: refused too.
    try std.fs.cwd().writeFile(.{ .sub_path = test_path(), .data = "short" });
    try testing.expectError(error.NotALog, Wal.init(test_path(), null, marker.identity()));
    try testing.expectEqualStrings("short", try std.fs.cwd().readFile(test_path(), &buffer));
}

test "WAL: a root entry cut short is a log whose creation did not finish" {
    cleanup();
    defer cleanup();

    const root = Wal.root_entry(wt.lineage);
    const root_bytes = std.mem.asBytes(&root);
    for ([_]usize{ 1, 16, root_bytes.len - 1 }) |length| {
        try std.fs.cwd().writeFile(.{ .sub_path = test_path(), .data = root_bytes[0..length] });

        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 1), wal.op);
        const stat = try std.fs.cwd().statFile(test_path());
        try testing.expectEqual(@as(u64, root_bytes.len), stat.size);
    }
}

test "WAL root deterministic" {
    const a = Wal.root_entry(wt.lineage);
    const b = Wal.root_entry(wt.lineage);
    try testing.expectEqual(a.header.checksum, b.header.checksum);
    try testing.expect(a.header.checksum != 0);

    // Another lineage is another root, and so another chain.
    const other = Wal.root_entry(wt.lineage + 1);
    try testing.expect(other.header.checksum != a.header.checksum);
}

test "WAL hash chain" {
    cleanup();
    defer cleanup();

    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    const root_checksum = Wal.root_entry(wt.lineage).header.checksum;
    try testing.expectEqual(wal.parent, root_checksum);

    const writes = sample_writes();
    var scratch: [4096]u8 = undefined;

    // After first entry, parent should have changed.
    const parent_before = wal.parent;
    wt.append_writes(
        &wal,
        &marker,
        .create_product,
        100,
        writes.data[0..writes.len],
        1,
        "",
        0,
        &scratch,
    );
    try testing.expect(wal.parent != parent_before);

    // After second entry, parent should be different again.
    const parent_after_1 = wal.parent;
    wt.append_writes(
        &wal,
        &marker,
        .create_product,
        101,
        writes.data[0..writes.len],
        1,
        "",
        0,
        &scratch,
    );
    try testing.expect(wal.parent != parent_after_1);
}

test "WAL truncation recovery" {
    cleanup();
    defer cleanup();

    var expected_op: u64 = undefined;

    // Write some entries.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        const writes = sample_writes();
        var scratch: [4096]u8 = undefined;
        for (0..5) |i| {
            wt.append_writes(
                &wal,
                &marker,
                .create_product,
                @intCast(i),
                writes.data[0..writes.len],
                1,
                "",
                0,
                &scratch,
            );
        }
        expected_op = wal.op;
    }

    // Append garbage (partial write from a crash).
    {
        const fd = std.posix.open(
            test_path(),
            .{ .ACCMODE = .WRONLY, .APPEND = true },
            0,
        ) catch unreachable;
        defer std.posix.close(fd);

        const garbage = [_]u8{0xDE} ** 100;
        _ = std.posix.write(fd, &garbage) catch unreachable;
    }

    // Recover — should ignore the garbage and resume from the last valid entry.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(wal.op, expected_op);
        wal.invariants();
    }
}

test "WAL: an entry of no writes, as old logs hold" {
    cleanup();
    defer cleanup();

    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    // Until 2026-12-27 a mutation whose Zig handle changed nothing left
    // one. The server writes none now (`HandleDone.logged` in
    // `server.zig`), and a log that holds them is read as ever.
    var scratch: [4096]u8 = undefined;
    wt.append_writes(&wal, &marker, .create_product, 1000, "", 0, "", 0, &scratch);

    try testing.expectEqual(@as(u64, 2), wal.op);
    wal.invariants();
}

test "WAL seeded corruption recovery" {
    // Write entries, corrupt random bytes, verify recovery doesn't crash
    // and resumes from the last valid entry before corruption. A log
    // whose root entry was hit is refused: it is no longer known to be
    // a log, and it is not deleted.
    const PRNG = @import("stdx").PRNG;
    const iterations = 100;
    var prng = PRNG.from_seed(42);
    var recovered: u32 = 0;
    var refused: u32 = 0;

    for (0..iterations) |_| {
        cleanup();

        const writes = sample_writes();
        var scratch: [4096]u8 = undefined;
        const num_entries = prng.range_inclusive(u32, 1, 10);
        var last_op: u64 = 0;

        // Write entries.
        {
            var wal = try Wal.init(test_path(), null, marker.identity());
            for (0..num_entries) |i| {
                wt.append_writes(
                    &wal,
                    &marker,
                    .create_product,
                    @intCast(i),
                    writes.data[0..writes.len],
                    1,
                    "",
                    0,
                    &scratch,
                );
            }
            last_op = wal.op;
            wal.deinit();
        }

        // Corrupt random bytes in the file.
        {
            const fd = std.posix.open(test_path(), .{ .ACCMODE = .WRONLY }, 0) catch continue;
            defer std.posix.close(fd);

            const stat = std.posix.fstat(fd) catch continue;
            const file_size: u64 = @intCast(stat.size);
            if (file_size < 2) continue;

            const num_corruptions = prng.range_inclusive(u32, 1, 5);
            for (0..num_corruptions) |_| {
                const offset = prng.range_inclusive(u64, 0, file_size - 1);
                const bad = [_]u8{prng.int(u8)};
                _ = std.posix.pwrite(fd, &bad, offset) catch {};
            }
        }

        // Recovery must not crash. Op may be anything from 1 (only root
        // survived) to last_op (corruption missed all entries).
        {
            const size_before = (try std.fs.cwd().statFile(test_path())).size;
            var wal = Wal.init(test_path(), null, marker.identity()) catch |err| switch (err) {
                error.NotALog => {
                    const size_after = (try std.fs.cwd().statFile(test_path())).size;
                    try testing.expectEqual(size_before, size_after);
                    refused += 1;
                    continue;
                },
                else => return err,
            };
            defer wal.deinit();

            wal.invariants();
            // Recovery must produce a valid state. Op is at least 1 (root).
            // May differ from last_op — corruption can shorten or (rarely)
            // misalign entries making recovery see different boundaries.
            try testing.expect(wal.op >= 1);
            try testing.expect(wal.op <= last_op);
            recovered += 1;
        }
    }
    cleanup();
    // The seed is fixed: both outcomes are exercised.
    try testing.expect(recovered > 0);
    try testing.expect(refused > 0);
}

// =========================================================================
// Worker dispatch tests
// =========================================================================

// Build a sample dispatch section: [name_len:1][name][args_len:2 BE][args]
test "WAL: a write that fails stops the writing, not the counting" {
    // The server runs on when its log cannot be written. Every entry
    // still takes a place (a dispatch is known by its entry's place),
    // and the file holds exactly what was written before the failure:
    // nothing torn, nothing after.
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    var scratch: [8192]u8 = undefined;
    var size_written: u64 = 0;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1000,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        try testing.expectEqual(@as(u64, 2), wal.op);
        size_written = @intCast((try std.posix.fstat(wal.fd)).size);
        const parent_written = wal.parent;

        // Every write fails from here, as on a full disk.
        const full = try std.posix.open("/dev/full", .{ .ACCMODE = .WRONLY }, 0);
        try std.posix.dup2(full, wal.fd);
        std.posix.close(full);

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1001,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        try testing.expect(wal.disabled);
        try testing.expectEqual(@as(u64, 2), wal.op_unwritten_first);
        // The log is off: its place is taken, and it is not refused.
        try testing.expect(wal.append_run_ended(
            .charge_payment,
            1002,
            .{ .op = 1, .index = 0 },
            .{
                .reference = 7,
                .end = .{ .failed = .{ .ended = .threw } },
                .data = "it threw",
            },
            &scratch,
        ));
        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            1003,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        wal.invariants();

        try testing.expectEqual(@as(u64, 5), wal.op);
        try testing.expectEqual(@as(u64, 3), wal.entries_unwritten);
        // The chain stays where the file ends.
        try testing.expectEqual(parent_written, wal.parent);
    }

    const stat = try std.fs.cwd().statFile(test_path());
    try testing.expectEqual(size_written, stat.size);

    // The next start reads what the file holds. These were plain
    // mutations: no worker's transaction is missing, the marker did
    // not move, and nothing says that three entries are gone
    // (`decision-wal-dispatch-crash.md`, "What it does not do").
    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    try testing.expectEqual(@as(u64, 2), wal.op);
    try testing.expect(!wal.disabled);
}

/// The id every sample dispatch names.
const sample_id: u128 = 0x0123456789abcdef0123456789abcdef;
const sample_id_size = pd.dispatch_args_id_size;

/// One dispatch: its args are `sample_id`, then `body`.
fn sample_dispatch(name: []const u8, body: []const u8) struct { data: [256]u8, len: usize } {
    var buf: [256]u8 = undefined;
    var pos: usize = 0;
    buf[pos] = @intCast(name.len);
    pos += 1;
    stdx.copy_disjoint(.exact, u8, buf[pos..][0..name.len], name);
    pos += name.len;
    std.mem.writeInt(u16, buf[pos..][0..2], @intCast(sample_id_size + body.len), .big);
    pos += 2;
    std.mem.writeInt(u128, buf[pos..][0..sample_id_size], sample_id, .little);
    pos += sample_id_size;
    if (body.len > 0) {
        stdx.copy_disjoint(.exact, u8, buf[pos..][0..body.len], body);
        pos += body.len;
    }
    return .{ .data = buf, .len = pos };
}

test "WAL dispatch entry: writes + dispatches" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const dispatch = sample_dispatch("charge_payment", "test_args_123");
    var scratch: [4096]u8 = undefined;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            2000,
            writes.data[0..writes.len],
            1,
            dispatch.data[0..dispatch.len],
            1,
            &scratch,
        );
        try testing.expectEqual(@as(u64, 2), wal.op);
    }

    // Recover and verify dispatch section is preserved in the hash chain.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 2), wal.op);
    }
}

test "WAL dispatch recovery builds pending index" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const dispatch = sample_dispatch("process_image", "img_data");
    var scratch: [4096]u8 = undefined;

    // Write a dispatch entry.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            3000,
            writes.data[0..writes.len],
            1,
            dispatch.data[0..dispatch.len],
            1,
            &scratch,
        );
        // op=1 was the dispatch entry.
        try testing.expectEqual(@as(u64, 2), wal.op);
    }

    // Recover with pending index — should find the dispatch.
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 1), pending.pending_count());
        const found = pending.find(.{ .op = 1, .index = 0 });
        try testing.expect(found != null);
        try testing.expectEqualSlices(u8, "process_image", found.?.name_slice());
        try testing.expectEqualSlices(u8, "img_data", found.?.args_slice()[sample_id_size..]);
        try testing.expectEqual(sample_id, found.?.entity_id());
        // The operation that completes it is the worker's, not the
        // operation that dispatched it.
        try testing.expectEqual(@intFromEnum(Operation.process_image), found.?.operation);
    }
}

/// Writes in the wire form, each one statement with one blob, that
/// fill `buf` exactly. Returns how many.
fn writes_filling(buf: []u8) u8 {
    const sql = "INSERT INTO t VALUES (?1)";
    const write_overhead = 2 + sql.len + 1 + 1 + 2; // sql_len, sql, param_count, tag, blob_len
    var pos: usize = 0;
    var count: u8 = 0;
    while (pos < buf.len) : (count += 1) {
        assert(buf.len - pos > write_overhead);
        const blob_len: u16 = @intCast(@min(
            std.math.maxInt(u16),
            buf.len - pos - write_overhead,
        ));
        std.mem.writeInt(u16, buf[pos..][0..2], sql.len, .big);
        pos += 2;
        stdx.copy_disjoint(.exact, u8, buf[pos..][0..sql.len], sql);
        pos += sql.len;
        buf[pos] = 1; // one param
        pos += 1;
        buf[pos] = 0x04; // blob
        pos += 1;
        std.mem.writeInt(u16, buf[pos..][0..2], blob_len, .big);
        pos += 2;
        @memset(buf[pos..][0..blob_len], count +% 0xa5);
        pos += blob_len;
    }
    assert(pos == buf.len);
    return count;
}

test "WAL: an entry of the largest body round-trips, and is over the old 256 KiB" {
    cleanup();
    defer cleanup();

    // The bound before it was derived: 256 KiB for the whole entry.
    const entry_max_before = 256 * 1024;
    const header_size = @sizeOf(wal_mod.EntryHeader);
    comptime assert(wal_mod.entry_max > entry_max_before);

    const dispatch = sample_dispatch("charge_payment", "{}");
    // The largest body, writes and a dispatch; then an entry one byte
    // over the old bound, writes only.
    const body_sizes = [_]usize{ wal_mod.body_max, entry_max_before + 1 - header_size };
    const body = try testing.allocator.alloc(u8, wal_mod.body_max);
    defer testing.allocator.free(body);

    const header_align = @alignOf(wal_mod.EntryHeader);
    const scratch = try testing.allocator.alignedAlloc(u8, header_align, wal_mod.entry_max);
    defer testing.allocator.free(scratch);

    const written = try testing.allocator.alloc(u8, wal_mod.entry_max * body_sizes.len);
    defer testing.allocator.free(written);

    var written_len: usize = 0;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        for (body_sizes, 0..) |body_size, index| {
            const dispatches = if (index == 0) dispatch.data[0..dispatch.len] else "";
            const writes_size = body_size - dispatches.len;
            const write_count = writes_filling(body[0..writes_size]);
            wt.append_writes(
                &wal,
                &marker,
                .create_order,
                4000 + @as(i64, @intCast(index)),
                body[0..writes_size],
                write_count,
                dispatches,
                @intFromBool(dispatches.len > 0),
                scratch,
            );
            const entry_len = header_size + body_size;
            const hdr: *const wal_mod.EntryHeader = @ptrCast(@alignCast(scratch.ptr));
            try testing.expectEqual(entry_len, hdr.entry_len);
            try testing.expect(entry_len > entry_max_before);
            stdx.copy_disjoint(
                .exact,
                u8,
                written[written_len..][0..entry_len],
                scratch[0..entry_len],
            );
            written_len += entry_len;
        }
        try testing.expectEqual(wal_mod.entry_max, header_size + body_sizes[0]);
        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // The next start reads both whole: neither is taken for a cut tail.
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 3), wal.op);
        try testing.expectEqual(@as(u8, 1), pending.pending_count());
        const found = pending.find(.{ .op = 1, .index = 0 });
        try testing.expect(found != null);
        try testing.expectEqualSlices(u8, "charge_payment", found.?.name_slice());
    }

    // The file holds the entries byte for byte, after the root.
    const file = try std.fs.cwd().openFile(test_path(), .{});
    defer file.close();

    const root_size = @sizeOf(Wal.RootEntry);
    try testing.expectEqual(root_size + written_len, try file.getEndPos());
    const read_back = try testing.allocator.alloc(u8, written_len);
    defer testing.allocator.free(read_back);

    try testing.expectEqual(written_len, try file.preadAll(read_back, root_size));
    try testing.expectEqualSlices(u8, written[0..written_len], read_back);
}

test "WAL dispatch recovery skips a dispatch that names no worker" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    var scratch: [4096]u8 = undefined;

    // A server refuses these before they are logged. A log can still
    // hold one: written by another project's server, or before a
    // worker was removed from this one.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        inline for (.{ "create_product", "no_such_worker", "charge_payment" }) |name| {
            const dispatch = sample_dispatch(name, "");
            wt.append_writes(
                &wal,
                &marker,
                .create_order,
                3000,
                writes.data[0..writes.len],
                1,
                dispatch.data[0..dispatch.len],
                1,
                &scratch,
            );
        }
    }

    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 1), pending.pending_count());
        const found = pending.find(.{ .op = 3, .index = 0 }).?;
        try testing.expectEqualSlices(u8, "charge_payment", found.name_slice());
    }
}

test "WAL completion resolves dispatch in pending index" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const dispatch = sample_dispatch("charge_payment", "pay_args");
    var scratch: [4096]u8 = undefined;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        // Op 1: dispatch entry.
        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            4000,
            writes.data[0..writes.len],
            1,
            dispatch.data[0..dispatch.len],
            1,
            &scratch,
        );

        // Op 2: completion entry referencing dispatch at op 1.
        wt.append_completion(
            &wal,
            &marker,
            .charge_payment,
            4001,
            writes.data[0..writes.len],
            1,
            "",
            0,
            .{ .op = 1, .index = 0 },
            .completion,
            &scratch,
        );
        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // Recover — dispatch should be resolved, pending index empty.
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 0), pending.pending_count());
        try testing.expect(pending.find(.{ .op = 1, .index = 0 }) == null);
    }
}

test "WAL dead-dispatch resolves dispatch in pending index" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const dispatch = sample_dispatch("slow_worker", "");
    var scratch: [4096]u8 = undefined;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        // Op 1: dispatch entry.
        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            5000,
            writes.data[0..writes.len],
            1,
            dispatch.data[0..dispatch.len],
            1,
            &scratch,
        );

        // Op 2: dead-dispatch entry referencing dispatch at op 1.
        wt.append_dispatch_end(&wal, .dead_dispatch, .slow_worker, 5100, .{ .op = 1, .index = 0 });
        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // Recover — dispatch should be resolved dead, pending index empty.
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 0), pending.pending_count());
    }
}

test "WAL mixed entries: dispatch + complete + dispatch stays pending" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const d1 = sample_dispatch("worker_a", "a1");
    const d2 = sample_dispatch("worker_b", "b1");
    var scratch: [4096]u8 = undefined;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        // Op 1: first dispatch.
        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            6000,
            writes.data[0..writes.len],
            1,
            d1.data[0..d1.len],
            1,
            &scratch,
        );

        // Op 2: second dispatch.
        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            6001,
            writes.data[0..writes.len],
            1,
            d2.data[0..d2.len],
            1,
            &scratch,
        );

        // Op 3: complete first dispatch.
        wt.append_completion(
            &wal,
            &marker,
            .worker_a,
            6002,
            writes.data[0..writes.len],
            1,
            "",
            0,
            .{ .op = 1, .index = 0 },
            .completion,
            &scratch,
        );
    }

    // Recover — only the second dispatch should be pending.
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 1), pending.pending_count());
        try testing.expect(pending.find(.{ .op = 1, .index = 0 }) == null); // resolved
        const found = pending.find(.{ .op = 2, .index = 0 });
        try testing.expect(found != null);
        try testing.expectEqualSlices(u8, "worker_b", found.?.name_slice());
        try testing.expectEqual(@as(u16, 300), found.?.operation);
    }
}

/// Two dispatch sections, one after the other, as one handler's entry
/// carries them.
fn sample_dispatch_pair(
    first: []const u8,
    second: []const u8,
) struct { data: [512]u8, len: usize } {
    const a = sample_dispatch(first, "first");
    const b = sample_dispatch(second, "second");
    var buf: [512]u8 = undefined;
    stdx.copy_disjoint(.exact, u8, buf[0..a.len], a.data[0..a.len]);
    stdx.copy_disjoint(.exact, u8, buf[a.len..][0..b.len], b.data[0..b.len]);
    return .{ .data = buf, .len = a.len + b.len };
}

test "WAL: the dispatches of one entry are recovered and resolved one by one" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const pair = sample_dispatch_pair("charge_payment", "process_image");
    var scratch: [4096]u8 = undefined;

    // Op 1 dispatches two workers.
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            7000,
            writes.data[0..writes.len],
            1,
            pair.data[0..pair.len],
            2,
            &scratch,
        );
    }
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 2), pending.pending_count());
        const first = pending.find(.{ .op = 1, .index = 0 }).?;
        const second = pending.find(.{ .op = 1, .index = 1 }).?;
        try testing.expectEqualSlices(u8, "charge_payment", first.name_slice());
        try testing.expectEqualSlices(u8, "first", first.args_slice()[sample_id_size..]);
        try testing.expectEqualSlices(u8, "process_image", second.name_slice());
        try testing.expectEqualSlices(u8, "second", second.args_slice()[sample_id_size..]);

        // The second one completes. The first is still owed.
        wt.append_completion(
            &wal,
            &marker,
            .process_image,
            7001,
            writes.data[0..writes.len],
            1,
            "",
            0,
            .{ .op = 1, .index = 1 },
            .completion,
            &scratch,
        );
    }
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 1), pending.pending_count());
        try testing.expect(pending.find(.{ .op = 1, .index = 1 }) == null);
        const first = pending.find(.{ .op = 1, .index = 0 }).?;
        try testing.expectEqualSlices(u8, "charge_payment", first.name_slice());

        // The first one is given up on.
        wt.append_dispatch_end(&wal, .dead_dispatch, .charge_payment, 7002, .{
            .op = 1,
            .index = 0,
        });
    }
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 0), pending.pending_count());
    }
}

test "WAL: a dispatch made by a completion is recovered" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const dispatch = sample_dispatch("charge_payment", "pay");
    const pair = sample_dispatch_pair("process_image", "worker_a");
    var scratch: [4096]u8 = undefined;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        // Op 1 dispatches a worker.
        wt.append_writes(
            &wal,
            &marker,
            .create_order,
            8000,
            writes.data[0..writes.len],
            1,
            dispatch.data[0..dispatch.len],
            1,
            &scratch,
        );
        // Op 2 completes it, and its handler dispatches two more.
        wt.append_completion(
            &wal,
            &marker,
            .charge_payment,
            8001,
            writes.data[0..writes.len],
            1,
            pair.data[0..pair.len],
            2,
            .{ .op = 1, .index = 0 },
            .completion,
            &scratch,
        );
    }
    {
        var pending_entries: [pending_max]pd.PendingDispatch = undefined;
        var pending: pd.PendingIndex = .{ .entries = &pending_entries };
        var wal = try Wal.init(test_path(), &pending, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u8, 2), pending.pending_count());
        try testing.expect(pending.find(.{ .op = 1, .index = 0 }) == null);
        const first = pending.find(.{ .op = 2, .index = 0 }).?;
        const second = pending.find(.{ .op = 2, .index = 1 }).?;
        try testing.expectEqualSlices(u8, "process_image", first.name_slice());
        try testing.expectEqual(@intFromEnum(Operation.process_image), first.operation);
        try testing.expectEqualSlices(u8, "worker_a", second.name_slice());
        try testing.expectEqual(@as(i64, 8001), second.dispatched_at);
    }
}

/// An entry that dispatches `name`; or, with `completes`, that of the
/// operation submitted for that dispatch.
fn append_chain_link(wal: *Wal, name: []const u8, completes: ?u64) u64 {
    const dispatch = sample_dispatch(name, "");
    const bytes = dispatch.data[0..dispatch.len];
    var scratch: [4096]u8 = undefined;
    if (completes) |op| {
        const id: pd.DispatchId = .{ .op = op, .index = 0 };
        wt.append_completion(
            wal,
            &marker,
            .create_order,
            8000,
            "",
            0,
            bytes,
            1,
            id,
            .completion,
            &scratch,
        );
    } else {
        wt.append_writes(wal, &marker, .create_order, 8000, "", 0, bytes, 1, &scratch);
    }
    return wal.op - 1;
}

test "WAL: a chain is recovered in the place of the worker first asked for" {
    cleanup();
    defer cleanup();

    var last: u64 = undefined;
    var renamed: u64 = undefined;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        const first = append_chain_link(&wal, "charge_payment", null);
        const second = append_chain_link(&wal, "process_image", first);
        last = append_chain_link(&wal, "worker_a", second);
        // One that began with a worker this project has no more (a deploy
        // gave it another name): in the place of the one it came to.
        const gone = append_chain_link(&wal, "no_such_worker", null);
        renamed = append_chain_link(&wal, "process_image", gone);
    }

    const pending = try Wal.pending_index_create(testing.allocator);
    defer pending.destroy(testing.allocator);

    var wal = try Wal.init(test_path(), pending, marker.identity());
    defer wal.deinit();

    try testing.expectEqual(2, pending.pending_count());
    const chained = pending.find(.{ .op = last, .index = 0 }).?;
    try testing.expectEqual(@intFromEnum(Operation.worker_a), chained.operation);
    try testing.expectEqual(@intFromEnum(Operation.charge_payment), chained.place);
    const own = pending.find(.{ .op = renamed, .index = 0 }).?;
    try testing.expectEqual(@intFromEnum(Operation.process_image), own.operation);
    try testing.expectEqual(@intFromEnum(Operation.process_image), own.place);
}

test "WAL: a log written when all workers shared their places is recovered whole" {
    // Before each worker had its own, a server held at most 32 of any
    // workers, 16 of them held: all may be one worker's.
    cleanup();
    defer cleanup();

    const old_most = 32;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        for (0..old_most) |_| _ = append_chain_link(&wal, "worker_b", null);
    }

    const pending = try Wal.pending_index_create(testing.allocator);
    defer pending.destroy(testing.allocator);

    var wal = try Wal.init(test_path(), pending, marker.identity());
    defer wal.deinit();

    try testing.expectEqual(old_most, pending.pending_count());
    const placed = pending.placed(@intFromEnum(Operation.worker_b));
    try testing.expectEqual(old_most, placed.counted());
    // Fewer places than that of one worker, and never fewer in all.
    comptime assert(pending_max >= old_most);
}

test "WAL: more than this project's workers may hold: what has no room is dropped, and said" {
    // Only a project that lost a worker with work of its own chained on
    // can come to it: the chain counts against the worker it came to,
    // whose own places may be full.
    cleanup();
    defer cleanup();

    const room = pending_max;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        for (0..room + 1) |_| {
            const gone = append_chain_link(&wal, "no_such_worker", null);
            _ = append_chain_link(&wal, "process_image", gone);
        }
    }

    const pending = try Wal.pending_index_create(testing.allocator);
    defer pending.destroy(testing.allocator);

    const dropped = marks.check("there is no room for it");
    var wal = try Wal.init(test_path(), pending, marker.identity());
    defer wal.deinit();

    try dropped.expect_hit();
    try testing.expectEqual(room, pending.pending_count());
}

test "WAL: an entry whose reserved bytes are not zero ends the log" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    var scratch: [4096]u8 = undefined;
    var second_offset: u64 = 0;

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            9000,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        second_offset = @intCast((try std.posix.fstat(wal.fd)).size);
        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            9001,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // Set one reserved byte of the second entry and give the entry a
    // checksum that matches: not damage, but a header this version did
    // not write and cannot read.
    {
        const file = try std.fs.cwd().openFileZ(test_path(), .{ .mode = .read_write });
        defer file.close();

        var entry: [4096]u8 align(@alignOf(wal_mod.EntryHeader)) = undefined;
        const size = try file.pread(&entry, second_offset);
        const hdr: *wal_mod.EntryHeader = @ptrCast(&entry);
        try testing.expectEqual(@as(usize, hdr.entry_len), size);
        try testing.expect(hdr.valid_checksum(entry[0..size]));

        hdr.reserved[hdr.reserved.len - 1] = 1;
        try testing.expect(!hdr.valid_checksum(entry[0..size]));
        const checksum_offset = @offsetOf(wal_mod.EntryHeader, "checksum") + @sizeOf(u128);
        hdr.checksum = checksum(entry[checksum_offset..size]);
        try testing.expect(hdr.valid_checksum(entry[0..size]));
        try file.pwriteAll(entry[0..size], second_offset);
    }

    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 2), wal.op);
    }
}

/// Change one header byte of the entry at `offset` and give the entry
/// a checksum that matches: not damage, but an entry this version did
/// not write.
fn entry_rewrite(offset: u64, field_offset: usize, value: u8) !void {
    const file = try std.fs.cwd().openFileZ(test_path(), .{ .mode = .read_write });
    defer file.close();

    var entry: [4096]u8 align(@alignOf(wal_mod.EntryHeader)) = undefined;
    const size = try file.pread(&entry, offset);
    const hdr: *wal_mod.EntryHeader = @ptrCast(&entry);
    assert(hdr.entry_len <= size);
    const bytes = entry[0..hdr.entry_len];
    assert(hdr.valid_checksum(bytes));

    assert(bytes[field_offset] != value);
    bytes[field_offset] = value;
    const checksum_offset = @offsetOf(wal_mod.EntryHeader, "checksum") + @sizeOf(u128);
    hdr.checksum = checksum(bytes[checksum_offset..]);
    assert(hdr.valid_checksum(bytes));
    try file.pwriteAll(bytes, offset);
}

test "WAL: a log in another format version is refused, not misread" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    var scratch: [4096]u8 = undefined;
    var second_offset: u64 = 0;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            9100,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
        second_offset = @intCast((try std.posix.fstat(wal.fd)).size);
        wt.append_writes(
            &wal,
            &marker,
            .create_product,
            9101,
            writes.data[0..writes.len],
            1,
            "",
            0,
            &scratch,
        );
    }
    const version_offset = @offsetOf(wal_mod.EntryHeader, "version");

    // An entry of another version after this version's root: the log
    // ends before it.
    try entry_rewrite(second_offset, version_offset, wal_mod.format_version + 1);
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 2), wal.op);
    }

    // A root of another version: the whole file is another version's.
    try entry_rewrite(0, version_offset, wal_mod.format_version + 1);
    const size_before = (try std.fs.cwd().statFile(test_path())).size;
    try testing.expectError(
        error.LogVersionUnsupported,
        Wal.init(test_path(), null, marker.identity()),
    );
    try testing.expectEqual(size_before, (try std.fs.cwd().statFile(test_path())).size);
}

test "WAL: an entry says the migration of its tables, from format version 6 on" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    var scratch: [4096]u8 = undefined;
    var offsets: [2]u64 = undefined;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u32, 0), wal.migration);
        wal.migration = 3;
        for (&offsets) |*offset| {
            offset.* = @intCast((try std.posix.fstat(wal.fd)).size);
            const written = writes.data[0..writes.len];
            wt.append_writes(&wal, &marker, .create_product, 9200, written, 1, "", 0, &scratch);
        }
    }
    const file = try std.fs.cwd().openFileZ(test_path(), .{});
    defer file.close();

    // The root is written before the migrations are applied.
    for ([_]u64{ 0, offsets[0], offsets[1] }, [_]u32{ 0, 3, 3 }) |offset, migration| {
        var hdr: wal_mod.EntryHeader = undefined;
        const size = try file.preadAll(std.mem.asBytes(&hdr), offset);
        try testing.expectEqual(@as(usize, @sizeOf(wal_mod.EntryHeader)), size);
        try testing.expectEqual(migration, hdr.migration);
    }
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, 3), wal.op);
    }

    // No server of version 5 wrote these bytes: they were zero.
    const version_offset = @offsetOf(wal_mod.EntryHeader, "version");
    try entry_rewrite(offsets[1], version_offset, wal_mod.format_version_migration - 1);
    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    try testing.expectEqual(@as(u64, 2), wal.op);
}

/// The bytes of the entry at `offset`, whole.
fn entry_bytes(offset: u64, entry: *align(@alignOf(wal_mod.EntryHeader)) [4096]u8) ![]const u8 {
    const file = try std.fs.cwd().openFileZ(test_path(), .{});
    defer file.close();

    const size = try file.preadAll(entry, offset);
    const hdr: *const wal_mod.EntryHeader = @ptrCast(entry);
    assert(hdr.entry_len <= size);
    return entry[0..hdr.entry_len];
}

test "WAL: an entry names the packed files its handle deleted" {
    cleanup();
    defer cleanup();

    const writes = sample_writes();
    const written = writes.data[0..writes.len];
    const dispatch = sample_dispatch("charge_payment", "test_args_123");
    const dispatched = dispatch.data[0..dispatch.len];
    const cutoff: revocations.Cutoff = .{ .user = 0x51, .before_ms = 9_300_000 };
    var numbers: [pack_fields.deletes_max]u8 = undefined;
    for (&numbers, 0..) |*number, index| number.* = @intCast(index);

    const Case = struct { deletes: usize, dispatches: u8, revoke: ?revocations.Cutoff };
    const cases = [_]Case{
        .{ .deletes = 1, .dispatches = 0, .revoke = null },
        .{ .deletes = 2, .dispatches = 1, .revoke = cutoff },
        .{ .deletes = numbers.len, .dispatches = 1, .revoke = null },
        .{ .deletes = numbers.len, .dispatches = 0, .revoke = cutoff },
        .{ .deletes = 0, .dispatches = 1, .revoke = cutoff },
    };
    var offsets: [cases.len]u64 = undefined;
    var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
    {
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        for (cases, &offsets) |case, *offset| {
            offset.* = wal.file_size;
            if (case.deletes > 0) {
                wal.pack_deletes_set(
                    wt.pack_deletes_write(&section_buffer, numbers[0..case.deletes]),
                );
            }
            var scratch: [4096]u8 = undefined;
            const dispatches = if (case.dispatches == 0) "" else dispatched;
            wal.prepare_writes(
                .create_product,
                9300,
                written,
                1,
                dispatches,
                case.dispatches,
                case.revoke,
                &scratch,
            );
            try testing.expectEqual(@as(usize, 0), wal.pack_deletes_next.len);
            try testing.expectEqual(.written, wal.commit_prepared(&marker, &scratch));
            wal.transaction_committed();
        }
    }

    for (cases, offsets) |case, offset| {
        var buffer: [4096]u8 align(@alignOf(wal_mod.EntryHeader)) = undefined;
        const entry = try entry_bytes(offset, &buffer);
        const hdr: *const wal_mod.EntryHeader = @ptrCast(&buffer);
        const sections = hdr.body_sections(entry).?;
        try testing.expectEqualSlices(u8, written, sections[0..written.len]);
        const dispatches = if (case.dispatches == 0) "" else dispatched;
        try testing.expectEqualSlices(u8, dispatches, sections[written.len..]);
        try testing.expectEqual(case.revoke, hdr.revocation(entry));
        const section = wt.pack_deletes_write(&section_buffer, numbers[0..case.deletes]);
        try testing.expectEqualSlices(u8, section, hdr.pack_deletes(entry).?);
        try testing.expect(hdr.pack_deletes_valid(entry));
    }

    // A start reads them all, and the dispatches before the names.
    const pending = try Wal.pending_index_create(testing.allocator);
    defer pending.destroy(testing.allocator);

    var wal = try Wal.init(test_path(), pending, marker.identity());
    defer wal.deinit();

    try testing.expectEqual(@as(u64, 1 + cases.len), wal.op);
    try testing.expectEqual(@as(u8, 3), pending.pending_count());
}

test "WAL: names of deleted files that no server writes end the log" {
    const version_offset = @offsetOf(wal_mod.EntryHeader, "version");
    const size_offset = @offsetOf(wal_mod.EntryHeader, "pack_deletes_size");
    const kind_offset = @offsetOf(wal_mod.EntryHeader, "entry_flags");
    const name_offset = @sizeOf(wal_mod.EntryHeader) + sample_writes().len;

    const Case = struct { offset: usize, value: u8, whole: bool = false };
    for ([_]Case{
        // Before version 8 these bytes were zero.
        .{ .offset = version_offset, .value = wal_mod.format_version_pack_deletes - 1 },
        // One byte short: the last name is cut.
        .{ .offset = size_offset, .value = 2 * 106 - 1 },
        // The size's high byte: more than the body, and than a handle's
        // most (`deletes_size_max`).
        .{ .offset = size_offset + 1, .value = 2 },
        .{ .offset = size_offset + 1, .value = 0xFF },
        // The first name's length: none, and past the section.
        .{ .offset = name_offset, .value = 0 },
        .{ .offset = name_offset, .value = 0xFF },
        // A kind that belongs to no transaction deletes nothing.
        .{ .offset = kind_offset, .value = @intFromEnum(wal_mod.EntryFlags.run_named_none) },
        // A letter of a name is not judged here: the entry is whole.
        .{ .offset = name_offset + 1, .value = 'x', .whole = true },
    }) |case| {
        cleanup();
        defer cleanup();

        const writes = sample_writes();
        var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
        // Two names of 105 bytes, each after its length.
        const section = wt.pack_deletes_write(&section_buffer, &.{ 1, 2 });
        try testing.expectEqual(@as(usize, 2 * 106), section.len);
        var offset: u64 = 0;
        {
            var wal = try Wal.init(test_path(), null, marker.identity());
            defer wal.deinit();

            offset = wal.file_size;
            wal.pack_deletes_set(section);
            const written = writes.data[0..writes.len];
            var scratch: [4096]u8 = undefined;
            wt.append_writes(&wal, &marker, .create_product, 9400, written, 1, "", 0, &scratch);
        }
        try entry_rewrite(offset, case.offset, case.value);
        var wal = try Wal.init(test_path(), null, marker.identity());
        defer wal.deinit();

        try testing.expectEqual(@as(u64, if (case.whole) 2 else 1), wal.op);
    }
}

test "WAL: more names of deleted files than a handle has are not an entry's" {
    // Names of one byte: the bytes fit, and the count does not.
    const Entry = extern struct { hdr: wal_mod.EntryHeader, body: [48]u8 };
    for ([_]struct { usize, bool }{
        .{ pack_fields.deletes_max, true },
        .{ pack_fields.deletes_max + 1, false },
    }) |case| {
        const count, const valid = case;
        var entry: Entry = .{
            .hdr = .{
                .checksum = 0,
                .parent = 1,
                .op = 1,
                .timestamp = 9500,
                .completes_op = 0,
                .entry_len = @intCast(@sizeOf(wal_mod.EntryHeader) + 2 * count),
                .operation = @intFromEnum(Operation.create_product),
                .write_count = 0,
                .pack_deletes_size = @intCast(2 * count),
            },
            .body = [_]u8{ 1, 'n' } ** 24,
        };
        const bytes = std.mem.asBytes(&entry)[0..entry.hdr.entry_len];
        try testing.expectEqual(valid, entry.hdr.pack_deletes_valid(bytes));
    }
}

test "WAL: the deleted files of a transaction rolled back are in no entry" {
    cleanup();
    defer cleanup();

    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
    wal.pack_deletes_set(wt.pack_deletes_write(&section_buffer, &.{1}));
    wal.transaction_rolled_back();

    const writes = sample_writes();
    const offset = wal.file_size;
    const written = writes.data[0..writes.len];
    var scratch: [4096]u8 = undefined;
    wt.append_writes(&wal, &marker, .create_product, 9600, written, 1, "", 0, &scratch);

    var buffer: [4096]u8 align(@alignOf(wal_mod.EntryHeader)) = undefined;
    const entry = try entry_bytes(offset, &buffer);
    const hdr: *const wal_mod.EntryHeader = @ptrCast(&buffer);
    try testing.expectEqual(@as(u16, 0), hdr.pack_deletes_size);
    try testing.expectEqualSlices(u8, written, hdr.body_sections(entry).?);
}

test "WAL: a log that takes no writes takes the deleted files of its entry too" {
    cleanup();
    defer cleanup();

    var wal = try Wal.init(test_path(), null, marker.identity());
    defer wal.deinit();

    const full = try std.posix.open("/dev/full", .{ .ACCMODE = .WRONLY }, 0);
    defer std.posix.close(full);

    try std.posix.dup2(full, wal.fd);
    const writes = sample_writes();
    const written = writes.data[0..writes.len];
    var section_buffer: [pack_fields.deletes_size_max]u8 = undefined;
    const section = wt.pack_deletes_write(&section_buffer, &.{1});
    // The first turns the log off, and the second finds it off.
    for (0..2) |_| {
        wal.pack_deletes_set(section);
        var scratch: [4096]u8 = undefined;
        wt.append_writes(&wal, &marker, .create_product, 9700, written, 1, "", 0, &scratch);
        try testing.expect(wal.disabled);
        try testing.expectEqual(@as(usize, 0), wal.pack_deletes_next.len);
    }
}

test "skip_writes_section: a parameter that runs past the body is refused" {
    // One write: [sql_len: u16 BE][sql][param_count][params]. Each
    // parameter cut short used to give back a position past the body.
    const integer: u8 = 0x01;
    const text: u8 = 0x03;
    const integer_cut = [_]u8{ 0, 1, 'x', 1, integer, 1, 2, 3 };
    try testing.expect(Wal.skip_writes_section(&integer_cut, 1) == null);
    const text_cut = [_]u8{ 0, 1, 'x', 1, text, 0, 9, 'a', 'b' };
    try testing.expect(Wal.skip_writes_section(&text_cut, 1) == null);
    // Whole, the write is read to its end.
    const whole = [_]u8{ 0, 1, 'x', 1, text, 0, 2, 'a', 'b' };
    try testing.expectEqual(@as(?usize, whole.len), Wal.skip_writes_section(&whole, 1));
}

test "RunEnded: why a run failed is read back, and an older entry's is empty" {
    var buf: [wal_mod.RunEnded.size_max]u8 = undefined;
    const reason_longest = "w" ** protocol.failure_text_max;
    for ([_][]const u8{ "card declined (at src/a.ts:1:2)", reason_longest }) |reason| {
        const len = wal_mod.RunEnded.write(.{
            .reference = 7,
            .end = .{ .failed = .{ .ended = .threw } },
            .data = reason,
        }, &buf);
        const version = wal_mod.format_version;
        const read = wal_mod.RunEnded.read(version, buf[0..len]).?;
        try testing.expectEqualStrings(reason, read.data);
        try testing.expectEqual(.threw, read.end.failed.ended);
        // A byte missing, a byte more: not an entry's body.
        try testing.expectEqual(null, wal_mod.RunEnded.read(version, buf[0 .. len - 1]));
        try testing.expectEqual(null, wal_mod.RunEnded.read(version, buf[0 .. len + 1]));
        // One written before the reason ends after how it ended, and is
        // of an older version alone.
        const older = buf[0 .. 1 + 16 + 1];
        const version_older = wal_mod.format_version_reason - 1;
        const read_older = wal_mod.RunEnded.read(version_older, older).?;
        try testing.expectEqualStrings("", read_older.data);
        try testing.expectEqual(null, wal_mod.RunEnded.read(version, older));
        try testing.expectEqual(null, wal_mod.RunEnded.read(version_older, buf[0..len]));
    }
}
