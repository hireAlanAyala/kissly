//! What a real server's log must not say in an end-to-end test that did
//! not plant it: a line of the bridge that says an answer, a worker's
//! RESULT or its QUERY was not what its process stored (a checksum that
//! does not match, another request's id, a length past the area), or
//! that the region was written before it was given out.
//!
//! The tests that plant such an answer are the simulator's and the
//! fuzzers', which run no real server. In a test with real processes no
//! such line has a cause that is known, so one is a fault of the bridge,
//! or of the memory under it, and the test fails for it though every
//! page it asked for came. Until this, nothing read the real server's
//! log for them, and one would have gone by unseen
//! (`docs/plans/adapter-kit.md`, "A known hole";
//! `docs/plans/sidecar-core.md`, step 2).
//!
//! A harness gives the log of each server it stops to `check`. A line
//! found is printed and counted, and the test fails when it has ended
//! (`after_test`, which `test_runner.zig` asks after every test): a
//! server is stopped in a `defer`, where nothing can be returned.

const std = @import("std");
const assert = std.debug.assert;

/// The beginning of each such line, as the server's code has it: each is
/// in one string of that code, which a test below holds it to.
pub const mismatch_lines = [_]struct { file: []const u8, says: []const u8 }{
    // A request's answer that is not whole, or not its own
    // (`Server.answer_broken`).
    .{ .file = "server.zig", .says = "its answer is not one (" },
    // A worker's RESULT (`WorkerDispatch.result_take`),
    .{ .file = "worker_dispatch.zig", .says = "its run finished with no RESULT" },
    // and its QUERY (`WorkerDispatch.query_copy`).
    .{ .file = "worker_dispatch.zig", .says = "its turn handed over with no QUERY" },
    // Either region, written by another process as it was made.
    .{ .file = "shm_bus.zig", .says = "a word of the region was written between its creation" },
    .{ .file = "worker_dispatch.zig", .says = "a word of the region was written between its" },
};

/// How many logs held a line that nothing planted, since the last test
/// ended.
var unplanted: u32 = 0;

/// The first line of `log` that is one of the bridge's mismatches.
pub fn mismatch_find(log: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        for (mismatch_lines) |mismatch| {
            if (std.mem.indexOf(u8, line, mismatch.says) != null) return line;
        }
    }
    return null;
}

/// `log` is what a real server said, from its start to its stop, in a
/// test that planted no mismatch. `where` names it for the reader.
pub fn check(log: []const u8, where: []const u8) void {
    assert(where.len > 0);
    const line = mismatch_find(log) orelse return;
    std.debug.print("\n{s}: the server said a mismatch of the bridge that no test planted:\n" ++
        "{s}\n", .{ where, line });
    unplanted += 1;
    if (@hasDecl(@import("root"), "after_test")) @import("root").after_test = &after_test;
}

/// The check and the read: the file at `path`, from its byte `from` on.
/// A log that cannot be read holds no line.
pub fn check_file(gpa: std.mem.Allocator, path: []const u8, from: u64) void {
    const file = std.fs.cwd().openFile(path, .{}) catch return;
    defer file.close();

    file.seekTo(from) catch return;
    const log = file.readToEndAlloc(gpa, log_size_max) catch |err| {
        std.debug.print("\n{s}: not read for the bridge's mismatches: {}\n", .{ path, err });
        return;
    };
    defer gpa.free(log);

    check(log, path);
}

/// The most of a log that is read. What it bounds: one allocation, for
/// the time of the check. Why 256 MiB: the longest end-to-end test's log
/// at `debug` is some megabytes; this is far past it. A longer one is
/// said, and not read.
const log_size_max = 256 * 1024 * 1024;

fn after_test() anyerror!void {
    if (unplanted == 0) return;
    unplanted = 0;
    return error.BridgeMismatchInServerLog;
}

test "bridge_log: a mismatch line is found, and no other" {
    const quiet =
        \\info(main): listening on 127.0.0.1:3000
        \\warning(server): ref=00: .get_product: sidecar response timeout
        \\debug(shm): shm transport: framework-3000
    ;
    try std.testing.expectEqual(@as(?[]const u8, null), mismatch_find(quiet));
    try std.testing.expectEqual(@as(?[]const u8, null), mismatch_find(""));
    const said = "warning(server): ref=0a: .create_product: its answer is not one " ++
        "(a CRC that does not match)";
    try std.testing.expectEqualStrings(said, mismatch_find(quiet ++ "\n" ++ said ++ "\nmore").?);
    const worker = "warning(worker_dispatch): ref=0b: worker .charge: its run finished with no " ++
        "RESULT of its own (another request's): taken as a failure";
    try std.testing.expectEqualStrings(worker, mismatch_find(worker).?);

    // A quiet log counts nothing; a count fails the test that ends after
    // it, once.
    try std.testing.expectEqual(@as(u32, 0), unplanted);
    check(quiet, "a quiet log");
    try std.testing.expectEqual(@as(u32, 0), unplanted);
    try after_test();
    unplanted += 1;
    try std.testing.expectError(error.BridgeMismatchInServerLog, after_test());
    try after_test();
}

test "bridge_log: each line is one the server's code says" {
    // A wording changed there and not here would be looked for in vain.
    inline for (mismatch_lines) |mismatch| {
        const source = @embedFile("../" ++ mismatch.file);
        try std.testing.expect(std.mem.indexOf(u8, source, mismatch.says) != null);
    }
}
