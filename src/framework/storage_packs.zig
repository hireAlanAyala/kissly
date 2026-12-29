//! The storage's tables of packed files that are no longer kept, and of
//! those a worker holds (`docs/guide/files.md`, "Deleting a file"), with
//! their statements. Functions that take the storage: its own file because
//! `storage.zig` is near the blob limit. Every statement here is the
//! framework's own (`storage.zig`, `framework_statement_begin`).
//!
//! `tiger_web_packs_deleted`: every file that was kept or held and is not
//! any more, by the name its store keeps it under, with the time it stopped
//! (`at_ms`, the operation's) and where it is on its way out (`state`):
//!
//!   0  an action deleted it (`pack.delete`). Its bytes are erased once
//!      the days the site's owner gave have passed.
//!   1  a worker was given it and has ended, and no row named it. Its
//!      bytes are erased at once.
//!   2  its bytes are erased.
//!
//! A row is never taken away: a name that was deleted is never saved again
//! (`server_packs.zig`, `claim`), whatever became of its bytes. So the table
//! grows by one small row for each file a site deletes.
//!
//! `tiger_web_pack_holds`: the files that stand in the data of a worker
//! that has not ended, each with the dispatch that holds it: the log's
//! entry (`op`) and which of its workers (`dispatch`). Written in the
//! transaction of the handle that dispatches, taken away by whatever ends
//! the dispatch.
//!
//! A file is in `tiger_web_packs` (kept), in `tiger_web_packs_deleted`, or
//! in neither (an upload nobody saved yet, which a hold keeps from ending).
//!
//! `tiger_web_pack_restored`: one row at most, the time at which this
//! database was put back from a copy (`restore`); none in a database that
//! never was. A copy does not know whether it is alone: the site it was
//! made of may run still, on the same bucket, and the database that it
//! replaced is kept and can be put back. So for a while after that time it
//! erases no file that is older than it (`server_packs_erase.zig`,
//! `restored_wait_ms`). The row is never taken away: the next restore
//! writes its own time over it.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const sqlite = @import("sqlite.zig");
const storage_file = @import("storage.zig");
const c = sqlite.c;

pub const create_sql =
    "CREATE TABLE IF NOT EXISTS tiger_web_packs_deleted (" ++
    "file TEXT PRIMARY KEY NOT NULL, at_ms INTEGER NOT NULL, " ++
    "state INTEGER NOT NULL CHECK (state IN (0, 1, 2))) WITHOUT ROWID;" ++
    "CREATE INDEX IF NOT EXISTS tiger_web_packs_deleted_state " ++
    "ON tiger_web_packs_deleted (state, at_ms) WHERE state < 2;" ++
    "CREATE TABLE IF NOT EXISTS tiger_web_pack_holds (" ++
    "op INTEGER NOT NULL, dispatch INTEGER NOT NULL, file TEXT NOT NULL, " ++
    "PRIMARY KEY (op, dispatch, file)) WITHOUT ROWID;" ++
    "CREATE INDEX IF NOT EXISTS tiger_web_pack_holds_file ON tiger_web_pack_holds (file);" ++
    restored_create_sql;

// On its own too: a copy that `restore` settles may be older than the
// table, and is given it there.
const restored_create_sql =
    "CREATE TABLE IF NOT EXISTS tiger_web_pack_restored (" ++
    "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0));";

/// How a file left: `tiger_web_packs_deleted.state`.
pub const State = enum(u8) { deleted = 0, unheld = 1, erased = 2 };

pub const Statements = struct {
    unkeep: ?*c.sqlite3_stmt = null,
    deleted_write: ?*c.sqlite3_stmt = null,
    deleted_read: ?*c.sqlite3_stmt = null,
    deleted_any: ?*c.sqlite3_stmt = null,
    hold: ?*c.sqlite3_stmt = null,
    held: ?*c.sqlite3_stmt = null,
    holds_unheld: ?*c.sqlite3_stmt = null,
    holds_end: ?*c.sqlite3_stmt = null,
    holds_next: ?*c.sqlite3_stmt = null,
    erase_next: ?*c.sqlite3_stmt = null,
    erased: ?*c.sqlite3_stmt = null,
    restored_read: ?*c.sqlite3_stmt = null,
};

const unkeep_sql = "DELETE FROM tiger_web_packs WHERE file = ?1;";
// A file that a worker's end let go, and an action then deletes, waits the
// owner's days no longer than it would have: its state stays.
const deleted_write_sql =
    "INSERT INTO tiger_web_packs_deleted (file, at_ms, state) VALUES (?1, ?2, ?3) " ++
    "ON CONFLICT (file) DO NOTHING;";
const deleted_read_sql = "SELECT state FROM tiger_web_packs_deleted WHERE file = ?1;";
const deleted_any_sql = "SELECT 1 FROM tiger_web_packs_deleted LIMIT 1;";
const hold_sql =
    "INSERT OR IGNORE INTO tiger_web_pack_holds (op, dispatch, file) VALUES (?1, ?2, ?3);";
const held_sql = "SELECT 1 FROM tiger_web_pack_holds WHERE file = ?1 LIMIT 1;";
// The files of a dispatch that nothing else keeps: no row named them, and
// no other worker has them.
const holds_unheld_sql =
    "INSERT INTO tiger_web_packs_deleted (file, at_ms, state) " ++
    "SELECT h.file, ?3, 1 FROM tiger_web_pack_holds h " ++
    "WHERE h.op = ?1 AND h.dispatch = ?2 " ++
    "AND NOT EXISTS (SELECT 1 FROM tiger_web_packs p WHERE p.file = h.file) " ++
    "AND NOT EXISTS (SELECT 1 FROM tiger_web_pack_holds o WHERE o.file = h.file " ++
    "AND (o.op != h.op OR o.dispatch != h.dispatch)) " ++
    "ON CONFLICT (file) DO NOTHING;";
const holds_end_sql = "DELETE FROM tiger_web_pack_holds WHERE op = ?1 AND dispatch = ?2;";
const holds_next_sql =
    "SELECT op, dispatch FROM tiger_web_pack_holds " ++
    "WHERE (op, dispatch) > (?1, ?2) ORDER BY op, dispatch LIMIT 1;";
const erase_next_sql =
    "SELECT file FROM tiger_web_packs_deleted WHERE file > ?1 AND " ++
    "((state = 0 AND at_ms <= ?2) OR (state = 1 AND at_ms <= ?3)) " ++
    "AND NOT EXISTS (SELECT 1 FROM tiger_web_pack_holds h " ++
    "WHERE h.file = tiger_web_packs_deleted.file) " ++
    "ORDER BY file LIMIT 1;";
const erased_sql = "UPDATE tiger_web_packs_deleted SET state = 2 WHERE file = ?1;";
const restored_read_sql = "SELECT at_ms FROM tiger_web_pack_restored WHERE id = 1;";
const restored_write_sql =
    "INSERT INTO tiger_web_pack_restored (id, at_ms) VALUES (1, ?1) " ++
    "ON CONFLICT (id) DO UPDATE SET at_ms = excluded.at_ms;";

/// After the tables are there (`Storage.packs_create`), with the storage's
/// other statements of packed files (`Storage.packs_begin`).
pub fn prepare(storage: anytype) void {
    const statements: *Statements = &storage.pack_kept;
    assert(statements.unkeep == null);
    statements.* = .{
        .unkeep = storage.pack_statement(unkeep_sql),
        .deleted_write = storage.pack_statement(deleted_write_sql),
        .deleted_read = storage.pack_statement(deleted_read_sql),
        .deleted_any = storage.pack_statement(deleted_any_sql),
        .hold = storage.pack_statement(hold_sql),
        .held = storage.pack_statement(held_sql),
        .holds_unheld = storage.pack_statement(holds_unheld_sql),
        .holds_end = storage.pack_statement(holds_end_sql),
        .holds_next = storage.pack_statement(holds_next_sql),
        .erase_next = storage.pack_statement(erase_next_sql),
        .erased = storage.pack_statement(erased_sql),
        .restored_read = storage.pack_statement(restored_read_sql),
    };
}

/// Null is nothing to finalize.
pub fn finalize(storage: anytype) void {
    const statements: *Statements = &storage.pack_kept;
    inline for (@typeInfo(Statements).@"struct".fields) |field| {
        _ = c.sqlite3_finalize(@field(statements, field.name));
    }
    statements.* = .{};
}

fn bind_ok(rc: c_int) void {
    assert(rc == c.SQLITE_OK);
}

fn bind_file(stmt: *c.sqlite3_stmt, index: c_int, file: []const u8) void {
    assert(file.len > 0);
    bind_ok(c.sqlite3_bind_text(stmt, index, file.ptr, @intCast(file.len), null));
}

/// A write of ours in the transaction under way. False when SQLite refused
/// it (a full disk): the caller rolls back, as for any write that fails.
fn written(storage: anytype, stmt: *c.sqlite3_stmt) bool {
    if (c.sqlite3_step(stmt) == c.SQLITE_DONE) return true;
    storage.own_write_failed("pack: write refused", "a file that is deleted or held");
    return false;
}

pub const Deleted = enum { deleted, not_kept, refused };

/// In the transaction of the action that deletes it: the file under `file`
/// is kept no more, from `at_ms`. `.not_kept`: no save has named it, or it
/// was deleted before, and nothing is changed.
pub fn delete(storage: anytype, file: []const u8, at_ms: i64) Deleted {
    assert(storage.in_transaction());
    assert(at_ms > 0);
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const unkeep = storage.pack_kept.unkeep.?;
    defer _ = c.sqlite3_reset(unkeep);

    bind_file(unkeep, 1, file);
    if (!written(storage, unkeep)) return .refused;
    if (c.sqlite3_changes(storage.db) == 0) return .not_kept;
    assert(c.sqlite3_changes(storage.db) == 1);

    const write = storage.pack_kept.deleted_write.?;
    defer _ = c.sqlite3_reset(write);

    bind_file(write, 1, file);
    bind_ok(c.sqlite3_bind_int64(write, 2, at_ms));
    bind_ok(c.sqlite3_bind_int(write, 3, @intFromEnum(State.deleted)));
    return if (written(storage, write)) .deleted else .refused;
}

/// How the file left, when it did: a save that committed, or the one under
/// way, deleted it, or a worker's end let it go. Stops the server when it
/// cannot be read, as `Storage.pack_claimed` does.
pub fn deleted(storage: anytype, file: []const u8) ?State {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.deleted_read.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_file(stmt, 1, file);
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => @enumFromInt(c.sqlite3_column_int(stmt, 0)),
        c.SQLITE_DONE => null,
        else => @panic("storage: cannot read tiger_web_packs_deleted"),
    };
}

/// Whether any file ever left: the table has a row. For who asks of every
/// file shown whether it is deleted, and need not on a site that deletes
/// none (`server_packs.zig`, `gone`).
pub fn deleted_any(storage: anytype) bool {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.deleted_any.?;
    defer _ = c.sqlite3_reset(stmt);

    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => @panic("storage: cannot read tiger_web_packs_deleted"),
    };
}

/// In the transaction of the handle that dispatches: worker `dispatch` of
/// the log's entry `op` holds the file. Again changes nothing.
pub fn hold(storage: anytype, file: []const u8, op: u64, dispatch: u8) bool {
    assert(storage.in_transaction());
    assert(op > 0);
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.hold.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_ok(c.sqlite3_bind_int64(stmt, 1, @intCast(op)));
    bind_ok(c.sqlite3_bind_int(stmt, 2, dispatch));
    bind_file(stmt, 3, file);
    return written(storage, stmt);
}

/// Whether a worker that has not ended holds the file.
pub fn held(storage: anytype, file: []const u8) bool {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.held.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_file(stmt, 1, file);
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => @panic("storage: cannot read tiger_web_pack_holds"),
    };
}

/// The dispatch has ended: it holds nothing any more, and what it held
/// that no row named and no other worker has is let go, from `at_ms`. In
/// the transaction that ends the dispatch, after its own claims; or with
/// no transaction, for an end the server records itself. A dispatch that
/// held nothing costs two statements that find nothing.
pub fn holds_end(storage: anytype, op: u64, dispatch: u8, at_ms: i64) Ended {
    assert(op > 0);
    assert(at_ms > 0);
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const unheld = storage.pack_kept.holds_unheld.?;
    defer _ = c.sqlite3_reset(unheld);

    bind_ok(c.sqlite3_bind_int64(unheld, 1, @intCast(op)));
    bind_ok(c.sqlite3_bind_int(unheld, 2, dispatch));
    bind_ok(c.sqlite3_bind_int64(unheld, 3, at_ms));
    if (!written(storage, unheld)) return .refused;
    const let_go = c.sqlite3_changes(storage.db) > 0;

    const end = storage.pack_kept.holds_end.?;
    defer _ = c.sqlite3_reset(end);

    bind_ok(c.sqlite3_bind_int64(end, 1, @intCast(op)));
    bind_ok(c.sqlite3_bind_int(end, 2, dispatch));
    if (!written(storage, end)) return .refused;
    return if (let_go) .let_go else .kept;
}

/// What the end of a dispatch did to the files it held: a file was let go
/// (the table of files that left has a new row), none was, or SQLite
/// refused a write (a full disk).
pub const Ended = enum { let_go, kept, refused };

pub const Dispatch = struct { op: u64, dispatch: u8 };

/// The first dispatch after `after` that holds a file: for a start, which
/// ends the holds of dispatches that the log no longer has.
pub fn holds_next(storage: anytype, after: ?Dispatch) ?Dispatch {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.holds_next.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_ok(c.sqlite3_bind_int64(stmt, 1, if (after) |each| @intCast(each.op) else 0));
    bind_ok(c.sqlite3_bind_int(stmt, 2, if (after) |each| each.dispatch else -1));
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => .{
            .op = @intCast(c.sqlite3_column_int64(stmt, 0)),
            .dispatch = @intCast(c.sqlite3_column_int(stmt, 1)),
        },
        c.SQLITE_DONE => null,
        else => @panic("storage: cannot read tiger_web_pack_holds"),
    };
}

/// The first file after `after` whose bytes are to be erased: deleted at
/// or before `deleted_max_ms`, or let go by a worker's end at or before
/// `unheld_max_ms`, and that no worker holds now (an action may delete a
/// file that a worker is still at). Its name is written into `buffer`.
pub fn erase_next(
    storage: anytype,
    after: []const u8,
    deleted_max_ms: i64,
    unheld_max_ms: i64,
    buffer: []u8,
) ?[]const u8 {
    assert(!storage.in_transaction());
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.erase_next.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_ok(c.sqlite3_bind_text(stmt, 1, after.ptr, @intCast(after.len), null));
    bind_ok(c.sqlite3_bind_int64(stmt, 2, deleted_max_ms));
    bind_ok(c.sqlite3_bind_int64(stmt, 3, unheld_max_ms));
    switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {},
        c.SQLITE_DONE => return null,
        else => @panic("storage: cannot read tiger_web_packs_deleted"),
    }
    const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    assert(size > 0);
    assert(size <= buffer.len);
    const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_text(stmt, 0).?);
    // Copied before the statement ends, which owns the bytes.
    stdx.copy_disjoint(.exact, u8, buffer[0..size], bytes[0..size]);
    return buffer[0..size];
}

/// The store has the file's bytes no more. Outside any transaction. False
/// when SQLite refused the write: it is erased again later, which changes
/// nothing.
pub fn erased(storage: anytype, file: []const u8) bool {
    assert(!storage.in_transaction());
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.erased.?;
    defer _ = c.sqlite3_reset(stmt);

    bind_file(stmt, 1, file);
    return c.sqlite3_step(stmt) == c.SQLITE_DONE;
}

/// Everything committed is in the database's file and synced, and no longer
/// depends on SQLite's journal surviving: asked before bytes are erased, so
/// that no row which a lost journal brings back names a file that is gone.
/// False when it could not be done now (a reader holds the journal).
pub fn sync(storage: anytype) bool {
    assert(!storage.in_transaction());
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    // SQLITE_BUSY when a reader kept it from finishing. A database that
    // has no journal of this kind (in memory) has nothing to give.
    const rc = c.sqlite3_wal_checkpoint_v2(storage.db, null, c.SQLITE_CHECKPOINT_FULL, null, null);
    return rc == c.SQLITE_OK;
}

/// For a copy of the database that becomes a site's (`restore`), before it
/// has the database's name: it was put back at `at_ms`. Of an application
/// that packs files or not, of a build that had the table or not: the
/// table is made when it is not there. False when SQLite refused a write;
/// the copy is then not used.
pub fn restored_write(storage: anytype, at_ms: i64) bool {
    assert(!storage.in_transaction());
    assert(at_ms > 0);
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    if (c.sqlite3_exec(storage.db, restored_create_sql, null, null, null) != c.SQLITE_OK) {
        return false;
    }
    const stmt = storage.pack_statement(restored_write_sql);
    defer _ = c.sqlite3_finalize(stmt);

    bind_ok(c.sqlite3_bind_int64(stmt, 1, at_ms));
    return c.sqlite3_step(stmt) == c.SQLITE_DONE;
}

/// When this database was put back from a copy; null for one that never
/// was. Stops the server when it cannot be read: without it, files that
/// another database names could be erased.
pub fn restored_read(storage: anytype) ?i64 {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.restored_read.?;
    defer _ = c.sqlite3_reset(stmt);

    switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {},
        c.SQLITE_DONE => return null,
        else => @panic("storage: cannot read tiger_web_pack_restored"),
    }
    const at_ms = c.sqlite3_column_int64(stmt, 0);
    assert(at_ms > 0); // Its table's CHECK.
    return at_ms;
}
