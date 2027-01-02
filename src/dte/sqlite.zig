//! SQLite's C interface, for every file that calls it: `storage.zig`
//! (the server's connection), `migrations.zig` (what may change the
//! database's tables) and the build's check of a project's migrations.
//! One `@cImport`, so that a `*c.sqlite3` is one type in all of them.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;

const protocol = @import("protocol.zig");

pub const c = @cImport({
    @cInclude("sqlite3.h");
    // Zig shim: wraps SQLITE_TRANSIENT calls in C inline functions.
    // Zig's c_translation can't cast -1 to a function pointer on macOS
    // (alignment enforced). See vendor/sqlite3/sqlite3_zig.h.
    @cInclude("sqlite3_zig.h");
});

/// The first SQLite without the fault of a -wal begun again while another
/// connection checkpoints it, which damages the database (the "WAL-reset
/// bug", https://sqlite.org/wal.html: 3.7.0 through 3.51.2). A server with
/// another program writing or checkpointing beside it can meet it.
const version_number_min = 3_051_003;

comptime {
    assert(c.SQLITE_VERSION_NUMBER >= version_number_min);
}

/// Stop where SQLite's code is not the one its header describes: from
/// 2026 to 2027 the code here was 3.49.2 under the header of 3.53.0. Each
/// is compiled by itself, so no compiler sees it. Called as a server's
/// database is opened.
pub fn version_check() void {
    if (!version_same(
        c.sqlite3_libversion_number(),
        std.mem.span(c.sqlite3_sourceid()),
    )) @panic("sqlite: sqlite3.c and sqlite3.h are of two versions");
}

/// Both words: the number is the release, and the source's name tells two
/// builds of one release apart.
fn version_same(code_number: c_int, code_source: []const u8) bool {
    if (code_number != c.SQLITE_VERSION_NUMBER) return false;
    return std.mem.eql(u8, code_source, c.SQLITE_SOURCE_ID);
}

/// What only a test does to the database's code (a death at COMMIT,
/// `test_die_at_commit` in `storage.zig`; a copy of the files between
/// two steps of a migration, `test_stop` in `migrations.zig`): on in
/// test builds, and in an executable whose root file asks for it (`pub
/// const storage_test_hooks = true;`, `fuzz_tests.zig`), as
/// `marks.enabled` is: its fuzzers drive a server through it. Off in
/// every server a user runs.
pub const test_hooks = builtin.is_test or
    (if (@hasDecl(@import("root"), "storage_test_hooks"))
        @import("root").storage_test_hooks
    else
        false);

/// The text SQLite has for the connection's last error, until the next
/// call on it.
pub fn error_message(db: *c.sqlite3) []const u8 {
    return std.mem.span(c.sqlite3_errmsg(db));
}

/// What is wrong with the database's file or its disk, by what SQLite
/// says of a call that failed: causes that need cures of their own, and
/// none of them a mistake in the SQL.
pub const Fault = enum {
    /// No room, or a quota spent.
    disk_full,
    /// Another program holds the database.
    locked,
    /// This user may not write it, or the disk is mounted read-only.
    not_writable,
    /// What the file holds is not what SQLite wrote.
    damaged,
    /// The file does not begin as an SQLite database does.
    not_a_database,
    /// Any other fault of the disk or the system.
    disk_error,
};

/// The fault of the connection's last call, which failed. Called before
/// anything else is asked of the connection.
pub fn sql_fault_of(db: *c.sqlite3) protocol.SqlFault {
    if (fault_of(db)) |fault| return switch (fault) {
        .locked => .locked,
        .disk_full => .disk_full,
        .not_writable, .damaged, .not_a_database, .disk_error => .database,
    };
    return switch (c.sqlite3_extended_errcode(db) & 0xff) {
        c.SQLITE_CONSTRAINT, c.SQLITE_MISMATCH => .constraint,
        c.SQLITE_NOMEM => .database,
        else => .sql,
    };
}

/// The fault of the connection's last call, or null when it failed for
/// something else (the SQL, a constraint, memory) or did not fail.
/// Called before anything else is asked of the connection.
pub fn fault_of(db: *c.sqlite3) ?Fault {
    const errno = system_errno(db);
    return fault_of_code(c.sqlite3_extended_errcode(db), errno);
}

/// The system's error under the last call: SQLite keeps it only for a
/// file that cannot be opened, read or written.
pub fn system_errno(db: *c.sqlite3) std.posix.E {
    return switch (c.sqlite3_extended_errcode(db) & 0xff) {
        c.SQLITE_CANTOPEN, c.SQLITE_IOERR => std.meta.intToEnum(
            std.posix.E,
            c.sqlite3_system_errno(db),
        ) catch .SUCCESS,
        else => .SUCCESS,
    };
}

fn fault_of_code(code: c_int, errno: std.posix.E) ?Fault {
    switch (code) {
        // Less was there to read than SQLite wrote: the file was cut.
        c.SQLITE_IOERR_SHORT_READ, c.SQLITE_IOERR_DATA, c.SQLITE_IOERR_CORRUPTFS => return .damaged,
        // The file was renamed or deleted under the connection.
        c.SQLITE_READONLY_DBMOVED => return .disk_error,
        else => {},
    }
    return switch (code & 0xff) {
        c.SQLITE_FULL => .disk_full,
        c.SQLITE_BUSY, c.SQLITE_LOCKED, c.SQLITE_PROTOCOL => .locked,
        c.SQLITE_READONLY, c.SQLITE_PERM => .not_writable,
        c.SQLITE_CORRUPT => .damaged,
        c.SQLITE_NOTADB => .not_a_database,
        c.SQLITE_CANTOPEN, c.SQLITE_IOERR => switch (errno) {
            .NOSPC, .DQUOT => .disk_full,
            .ACCES, .PERM, .ROFS => .not_writable,
            else => .disk_error,
        },
        else => null,
    };
}

test "sqlite: each fault of the disk is told apart, and none is made of the SQL's" {
    const Case = struct { c_int, std.posix.E, ?Fault };
    const cases = [_]Case{
        .{ c.SQLITE_FULL, .SUCCESS, .disk_full },
        .{ c.SQLITE_IOERR_SHMSIZE, .NOSPC, .disk_full },
        .{ c.SQLITE_IOERR_WRITE, .DQUOT, .disk_full },
        .{ c.SQLITE_BUSY, .SUCCESS, .locked },
        .{ c.SQLITE_BUSY_SNAPSHOT, .SUCCESS, .locked },
        .{ c.SQLITE_LOCKED, .SUCCESS, .locked },
        .{ c.SQLITE_READONLY, .SUCCESS, .not_writable },
        .{ c.SQLITE_READONLY_DIRECTORY, .SUCCESS, .not_writable },
        .{ c.SQLITE_CANTOPEN, .ACCES, .not_writable },
        .{ c.SQLITE_IOERR_WRITE, .ROFS, .not_writable },
        .{ c.SQLITE_CORRUPT, .SUCCESS, .damaged },
        .{ c.SQLITE_CORRUPT_INDEX, .SUCCESS, .damaged },
        .{ c.SQLITE_IOERR_SHORT_READ, .SUCCESS, .damaged },
        .{ c.SQLITE_NOTADB, .SUCCESS, .not_a_database },
        .{ c.SQLITE_IOERR_READ, .IO, .disk_error },
        .{ c.SQLITE_IOERR_FSYNC, .IO, .disk_error },
        .{ c.SQLITE_CANTOPEN, .MFILE, .disk_error },
        .{ c.SQLITE_READONLY_DBMOVED, .SUCCESS, .disk_error },
        .{ c.SQLITE_OK, .NOSPC, null },
        .{ c.SQLITE_ERROR, .NOSPC, null },
        .{ c.SQLITE_CONSTRAINT_CHECK, .SUCCESS, null },
        .{ c.SQLITE_NOMEM, .SUCCESS, null },
        .{ c.SQLITE_AUTH, .SUCCESS, null },
    };
    var seen = std.EnumSet(Fault).initEmpty();
    for (cases) |case| {
        try std.testing.expectEqual(case[2], fault_of_code(case[0], case[1]));
        if (case[2]) |fault| seen.insert(fault);
    }
    assert(seen.count() == std.meta.fields(Fault).len);
}

test "sqlite: the code is the one its header describes" {
    version_check();
    const source = c.SQLITE_SOURCE_ID;
    try std.testing.expectEqualStrings(
        c.SQLITE_VERSION,
        std.mem.span(c.sqlite3_libversion()),
    );
    try std.testing.expect(version_same(c.SQLITE_VERSION_NUMBER, source));

    // What was here: 3.49.2's code. Then another build of one release.
    const source_old = "2025-05-07 10:39:52 " ++
        "17144570b0d96ae63cd6f3edca39e27ebd74925252bbaf6723bcb2f6b4861fb1";
    try std.testing.expect(!version_same(3_049_002, source_old));
    try std.testing.expect(!version_same(c.SQLITE_VERSION_NUMBER, source_old));
    try std.testing.expect(!version_same(c.SQLITE_VERSION_NUMBER - 1, source));
    try std.testing.expect(!version_same(
        c.SQLITE_VERSION_NUMBER,
        source[0 .. source.len - 4] ++ "alt1",
    ));
}
