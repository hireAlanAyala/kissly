//! The storage's tables of packed files that are no longer kept, and of
//! those a worker holds (`docs/guide/files.md`, "Deleting a file"), with
//! their statements. Functions that take the storage: its own file because
//! `storage.zig` is near the blob limit. Every statement here is the
//! framework's own (`storage.zig`, `framework_statement_begin`).
//!
//! `framework_packs_deleted`: every file that was kept or held and is not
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
//! `framework_pack_holds`: the files that stand in the data of a worker
//! that has not ended, each with the dispatch that holds it: the log's
//! entry (`op`) and which of its workers (`dispatch`). Written in the
//! transaction of the handle that dispatches, taken away by whatever ends
//! the dispatch.
//!
//! A file is in `framework_packs` (kept), in `framework_packs_deleted`, or
//! in neither (an upload nobody saved yet, which a hold keeps from ending).
//!
//! `framework_pack_restored`: one row at most, of a database that was put
//! back from a copy (`restore`): when (`at_ms`), and what the operator said
//! it is (`put_back_as`). None in a database that never was. A copy does
//! not know whether it is alone: the site it was made of may run still, on
//! the same bucket. Only the operator knows, so `restore` asks, with no
//! default (`RestoredAs`), and the eraser goes by the answer
//! (`server_packs_erase.zig`, `waits`). The word is in the database and
//! nowhere else, so it goes where the database goes: through every start,
//! into every copy and backup of it, until the next restore writes its own
//! over it. A row with no word is of a restore by a build that did not ask.
//! The word counts only with the restore that wrote it: its time stands
//! beside it (`put_back_as_at_ms`), and a restore by a build that did not
//! ask writes a new time and leaves the old word, which then is no word.
//!
//! The time of a restore is never before the time in any name the copy
//! holds (`put_back`): the clock of the machine that restores may be
//! behind, and every file the copy names is to be "not newer than the
//! restore" all the same.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");

const pack_name = @import("pack_name.zig");
const sqlite = @import("sqlite.zig");
const storage_file = @import("storage.zig");
const c = sqlite.c;

pub const create_sql =
    "CREATE TABLE IF NOT EXISTS framework_packs_deleted (" ++
    "file TEXT PRIMARY KEY NOT NULL, at_ms INTEGER NOT NULL, " ++
    "state INTEGER NOT NULL CHECK (state IN (0, 1, 2))) WITHOUT ROWID;" ++
    "CREATE INDEX IF NOT EXISTS framework_packs_deleted_state " ++
    "ON framework_packs_deleted (state, at_ms) WHERE state < 2;" ++
    "CREATE TABLE IF NOT EXISTS framework_pack_holds (" ++
    "op INTEGER NOT NULL, dispatch INTEGER NOT NULL, file TEXT NOT NULL, " ++
    "PRIMARY KEY (op, dispatch, file)) WITHOUT ROWID;" ++
    "CREATE INDEX IF NOT EXISTS framework_pack_holds_file ON framework_pack_holds (file);";

// Made apart (`restored_table`): at a start with the tables above, and by
// `restore` in a copy that may be older than they are.
const restored_create_sql =
    "CREATE TABLE IF NOT EXISTS framework_pack_restored (" ++
    "id INTEGER PRIMARY KEY CHECK (id = 1), at_ms INTEGER NOT NULL CHECK (at_ms > 0), " ++
    restored_as_column ++ ", " ++ restored_as_at_column ++ ");";
const restored_as_column = "put_back_as TEXT CHECK (put_back_as IN ('site', 'trial'))";
const restored_as_at_column = "put_back_as_at_ms INTEGER";
// The table of a build that did not ask what the copy is has no such
// column. It is given one, and its row has no word.
const restored_as_there_sql =
    "SELECT 1 FROM pragma_table_info('framework_pack_restored') WHERE name = 'put_back_as';";
const restored_as_add_sql =
    "ALTER TABLE framework_pack_restored ADD COLUMN " ++ restored_as_column ++ ";" ++
    "ALTER TABLE framework_pack_restored ADD COLUMN " ++ restored_as_at_column ++ ";";

/// What the operator said a database that was put back is (`restore
/// --as=`). Its names are the flag's values and the column's.
pub const RestoredAs = enum {
    /// This database is the site from now on.
    site,
    /// A copy to look at: the site it was made of runs on, or may.
    trial,
};

/// A database that was put back: when, and as what. No word: it was put
/// back by a build that did not ask.
pub const Restored = struct {
    at_ms: i64,
    as: ?RestoredAs,
};

/// The time of a file that left and is never erased: no round's time
/// reaches it (`erase_next`). Its row stays, so its name is never saved
/// again.
pub const never_ms = std.math.maxInt(i64);

/// How a file left: `framework_packs_deleted.state`.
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

const unkeep_sql = "DELETE FROM framework_packs WHERE file = ?1;";
// A file that a worker's end let go, and an action then deletes, waits the
// owner's days no longer than it would have: its state stays.
const deleted_write_sql =
    "INSERT INTO framework_packs_deleted (file, at_ms, state) VALUES (?1, ?2, ?3) " ++
    "ON CONFLICT (file) DO NOTHING;";
const deleted_read_sql = "SELECT state FROM framework_packs_deleted WHERE file = ?1;";
const deleted_any_sql = "SELECT 1 FROM framework_packs_deleted LIMIT 1;";
const hold_sql =
    "INSERT OR IGNORE INTO framework_pack_holds (op, dispatch, file) VALUES (?1, ?2, ?3);";
const held_sql = "SELECT 1 FROM framework_pack_holds WHERE file = ?1 LIMIT 1;";
// The files of a dispatch that nothing else keeps: no row named them, and
// no other worker has them.
const holds_unheld_sql =
    "INSERT INTO framework_packs_deleted (file, at_ms, state) " ++
    "SELECT h.file, ?3, 1 FROM framework_pack_holds h " ++
    "WHERE h.op = ?1 AND h.dispatch = ?2 " ++
    "AND NOT EXISTS (SELECT 1 FROM framework_packs p WHERE p.file = h.file) " ++
    "AND NOT EXISTS (SELECT 1 FROM framework_pack_holds o WHERE o.file = h.file " ++
    "AND (o.op != h.op OR o.dispatch != h.dispatch)) " ++
    "ON CONFLICT (file) DO NOTHING;";
const holds_end_sql = "DELETE FROM framework_pack_holds WHERE op = ?1 AND dispatch = ?2;";
const holds_next_sql =
    "SELECT op, dispatch FROM framework_pack_holds " ++
    "WHERE (op, dispatch) > (?1, ?2) ORDER BY op, dispatch LIMIT 1;";
const erase_next_sql =
    "SELECT file, state, at_ms FROM framework_packs_deleted WHERE file > ?1 AND " ++
    "((state = 0 AND at_ms <= ?2) OR (state = 1 AND at_ms <= ?3)) " ++
    "AND NOT EXISTS (SELECT 1 FROM framework_pack_holds h " ++
    "WHERE h.file = framework_packs_deleted.file) " ++
    "ORDER BY file LIMIT 1;";
const erased_sql = "UPDATE framework_packs_deleted SET state = 2 WHERE file = ?1;";
// The word of another restore than the row's is no word.
pub const restored_read_sql =
    "SELECT at_ms, CASE WHEN put_back_as_at_ms = at_ms THEN put_back_as END " ++
    "FROM framework_pack_restored WHERE id = 1;";
const restored_write_sql =
    "INSERT INTO framework_pack_restored (id, at_ms, put_back_as, put_back_as_at_ms) " ++
    "VALUES (1, ?1, ?2, ?1) ON CONFLICT (id) DO UPDATE SET at_ms = excluded.at_ms, " ++
    "put_back_as = excluded.put_back_as, put_back_as_at_ms = excluded.put_back_as_at_ms;";
// Every name the copy holds: kept, left, and held by a worker. A copy has
// the tables that the build it was made by had, and that only when its
// application packed files then.
const names_sql = [_][*:0]const u8{
    "SELECT file FROM framework_packs;",
    "SELECT file FROM framework_packs_deleted;",
    "SELECT file FROM framework_pack_holds;",
};
const names_tables = [names_sql.len][*:0]const u8{
    "framework_packs", "framework_packs_deleted", "framework_pack_holds",
};
const table_there_sql = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1;";
const left_next_sql =
    "SELECT file FROM framework_packs_deleted WHERE file > ?1 AND state < 2 AND at_ms < ?2 " ++
    "ORDER BY file LIMIT 1;";
const left_never_sql = "UPDATE framework_packs_deleted SET at_ms = ?2 WHERE file = ?1;";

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

/// A write of ours, in the transaction under way or with none
/// (`holds_end`). False when SQLite refused it (another program's lock, a
/// full disk). In a transaction the caller rolls back, as for any write
/// that fails. With none there is nothing to roll back, and nothing is
/// left that says there is: the write is still owed, and its caller sees
/// to it.
fn written(storage: anytype, stmt: *c.sqlite3_stmt) bool {
    const in_transaction_before = storage.in_transaction();
    if (c.sqlite3_step(stmt) == c.SQLITE_DONE) return true;
    const what = "a file that is deleted or held";
    storage.own_write_failed("pack: write refused", what, in_transaction_before);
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
        else => @panic("storage: cannot read framework_packs_deleted"),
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
        else => @panic("storage: cannot read framework_packs_deleted"),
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
        else => @panic("storage: cannot read framework_pack_holds"),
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
    // With no transaction it is a write by itself.
    storage.reads_release();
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
        else => @panic("storage: cannot read framework_pack_holds"),
    };
}

/// A file whose bytes are to be erased: its name, how it left and when.
pub const Due = struct {
    file: []const u8,
    state: State,
    at_ms: i64,
};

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
) ?Due {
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
        else => @panic("storage: cannot read framework_packs_deleted"),
    }
    const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    assert(size > 0);
    assert(size <= buffer.len);
    const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_text(stmt, 0).?);
    // Copied before the statement ends, which owns the bytes.
    stdx.copy_disjoint(.exact, u8, buffer[0..size], bytes[0..size]);
    // Its table's CHECK, and the statement's own condition.
    const state: State = @enumFromInt(c.sqlite3_column_int(stmt, 1));
    assert(state != .erased);
    const at_ms = c.sqlite3_column_int64(stmt, 2);
    assert(at_ms <= @max(deleted_max_ms, unheld_max_ms));
    return .{ .file = buffer[0..size], .state = state, .at_ms = at_ms };
}

/// The store has the file's bytes no more. Outside any transaction. False
/// when SQLite refused the write: it is erased again later, which changes
/// nothing.
pub fn erased(storage: anytype, file: []const u8) bool {
    assert(!storage.in_transaction());
    storage.reads_release();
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
    // This connection's own reads, held at an older state, would be the
    // reader that keeps it from finishing.
    storage.reads_release();
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    // SQLITE_BUSY when a reader kept it from finishing. A database that
    // has no journal of this kind (in memory) has nothing to give.
    const rc = c.sqlite3_wal_checkpoint_v2(storage.db, null, c.SQLITE_CHECKPOINT_FULL, null, null);
    return rc == c.SQLITE_OK;
}

/// The restore's table as this build has it, in a database that may have
/// that of a build before the word, or none. Among the framework's own
/// statements, which the caller has begun. False when SQLite refused.
/// Twice changes nothing.
pub fn restored_table(storage: anytype) bool {
    assert(!storage.in_transaction());
    if (c.sqlite3_exec(storage.db, restored_create_sql, null, null, null) != c.SQLITE_OK) {
        return false;
    }
    const there = storage.pack_statement(restored_as_there_sql);
    defer _ = c.sqlite3_finalize(there);

    switch (c.sqlite3_step(there)) {
        c.SQLITE_ROW => return true,
        c.SQLITE_DONE => {},
        else => return false,
    }
    return c.sqlite3_exec(storage.db, restored_as_add_sql, null, null, null) == c.SQLITE_OK;
}

/// What `put_back` did.
pub const PutBack = struct {
    /// The restore's time: the clock's, or the newest name's when the
    /// clock is behind it.
    at_ms: i64,
    /// What the copy said it was before: null for one that never was put
    /// back.
    before: ?Restored,
    /// The files that left on a trial and are now never erased.
    never: u32,
};

/// For a copy of the database that is put in a site's place (`restore`),
/// before it has the database's name: it is put back now, as what the
/// operator said. `clock_ms` is this machine's clock.
///
/// Its time is the later of the clock and the newest time in a name the
/// copy holds, so that no file the copy names is newer than its restore,
/// whatever the clock says.
///
/// A copy that was a trial, or that has no word, and is put back as the
/// site: what left on it, of the files that were there before it was put
/// back, is never erased. Testers deleted those, and the site whose
/// backup this should have been showed them. The rows stay and their
/// time is `never_ms`.
///
/// Of a build that had the table or not: it is made, or given its
/// columns, when they are not there. Null when SQLite refused, or a name
/// in the copy is not one of ours; the copy is then not used.
pub fn put_back(storage: anytype, clock_ms: i64, as: RestoredAs) ?PutBack {
    assert(!storage.in_transaction());
    storage.reads_release();
    assert(clock_ms > 0);
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    if (!restored_table(storage)) return null;
    const read = storage.pack_statement(restored_read_sql);
    defer _ = c.sqlite3_finalize(read);

    const before = restored_row(read) catch return null;
    const newest_ms = names_newest_ms(storage) orelse return null;
    const at_ms = @max(clock_ms, newest_ms);
    var never: u32 = 0;
    const left_there = table_there(storage, names_tables[1]) orelse return null;
    if (left_there and as == .site) {
        if (before) |old| switch (old.as orelse .trial) {
            .site => {},
            // With no word, nothing says that the old time was not before
            // a name it held (a clock behind): everything that left stays.
            .trial => never = left_never(
                storage,
                if (old.as == null) never_ms else old.at_ms,
            ) orelse return null,
        };
    }
    const stmt = storage.pack_statement(restored_write_sql);
    defer _ = c.sqlite3_finalize(stmt);

    const word = @tagName(as);
    bind_ok(c.sqlite3_bind_int64(stmt, 1, at_ms));
    bind_ok(c.sqlite3_bind_text(stmt, 2, word.ptr, @intCast(word.len), null));
    if (c.sqlite3_step(stmt) != c.SQLITE_DONE) return null;
    assert(at_ms >= clock_ms);
    assert(at_ms >= newest_ms);
    return .{ .at_ms = at_ms, .before = before, .never = never };
}

/// The newest time in a name the copy holds; 0 when it holds none. Null
/// when the names cannot be read, or one is not a name of ours.
fn names_newest_ms(storage: anytype) ?i64 {
    var newest_ms: i64 = 0;
    for (names_sql, names_tables) |sql, table| {
        if (!(table_there(storage, table) orelse return null)) continue;
        const stmt = storage.pack_statement(sql);
        defer _ = c.sqlite3_finalize(stmt);

        while (true) {
            switch (c.sqlite3_step(stmt)) {
                c.SQLITE_ROW => {},
                c.SQLITE_DONE => break,
                else => return null,
            }
            const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_text(stmt, 0) orelse return null);
            const object = pack_name.Object.key_read(bytes[0..size]) orelse return null;
            assert(object.time_ms > 0);
            newest_ms = @max(newest_ms, object.time_ms);
        }
    }
    return newest_ms;
}

/// Null when SQLite could not say.
fn table_there(storage: anytype, table: [*:0]const u8) ?bool {
    const stmt = storage.pack_statement(table_there_sql);
    defer _ = c.sqlite3_finalize(stmt);

    bind_ok(c.sqlite3_bind_text(stmt, 1, table, -1, null));
    return switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => true,
        c.SQLITE_DONE => false,
        else => null,
    };
}

/// Every file that left, is not erased, and was added at or before
/// `added_max_ms`, is never erased. How many; null when SQLite refused.
fn left_never(storage: anytype, added_max_ms: i64) ?u32 {
    const next = storage.pack_statement(left_next_sql);
    defer _ = c.sqlite3_finalize(next);

    const write = storage.pack_statement(left_never_sql);
    defer _ = c.sqlite3_finalize(write);

    var count: u32 = 0;
    var after_buffer: [pack_name.key_size_max]u8 = undefined;
    var after: []const u8 = "";
    while (true) {
        defer _ = c.sqlite3_reset(next);

        bind_ok(c.sqlite3_bind_text(next, 1, after.ptr, @intCast(after.len), null));
        bind_ok(c.sqlite3_bind_int64(next, 2, never_ms));
        switch (c.sqlite3_step(next)) {
            c.SQLITE_ROW => {},
            c.SQLITE_DONE => return count,
            else => return null,
        }
        const size: usize = @intCast(c.sqlite3_column_bytes(next, 0));
        if (size == 0 or size > after_buffer.len) return null;
        const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_text(next, 0).?);
        stdx.copy_disjoint(.exact, u8, after_buffer[0..size], bytes[0..size]);
        after = after_buffer[0..size];
        const object = pack_name.Object.key_read(after) orelse return null;
        if (object.time_ms > added_max_ms) continue;

        defer _ = c.sqlite3_reset(write);

        bind_file(write, 1, after);
        bind_ok(c.sqlite3_bind_int64(write, 2, never_ms));
        if (c.sqlite3_step(write) != c.SQLITE_DONE) return null;
        count += 1;
    }
}

/// When this database was put back from a copy, and as what; null for one
/// that never was. Stops the server when it cannot be read: without it,
/// files that another database names could be erased.
pub fn restored_read(storage: anytype) ?Restored {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const stmt = storage.pack_kept.restored_read.?;
    defer _ = c.sqlite3_reset(stmt);

    return restored_row(stmt) catch @panic("storage: cannot read framework_pack_restored");
}

const restored_there_sql =
    "SELECT count(*) FROM sqlite_master WHERE name = 'framework_pack_restored';";
// The table of a build before the word: when, and no word.
const restored_read_wordless_sql =
    "SELECT at_ms, NULL FROM framework_pack_restored WHERE id = 1;";

/// What a start reads before it decides which crons and workers it runs
/// (`runs.zig`): when this database was put back, and as what; null for
/// one that never was. Also for an application that packs no file, and
/// so has none of the statements above. It decides whether a card is
/// charged, so nothing is taken for granted: whether the table is
/// there is asked first, of any build's shape, and an error in any step
/// is `Unread`, which refuses the start (SQLite's words:
/// `sqlite3_errmsg`). A table of a build before the
/// word, and a word whose time is not its restore's, are a row with no
/// word. Reads only: no table is made and none changed.
pub fn restored_strict(storage: anytype) error{Unread}!?Restored {
    storage_file.framework_statement_begin();
    defer storage_file.framework_statement_end();

    const db = storage.db;
    var there: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, restored_there_sql, -1, &there, null) != c.SQLITE_OK) {
        return error.Unread;
    }
    defer _ = c.sqlite3_finalize(there);

    if (c.sqlite3_step(there.?) != c.SQLITE_ROW) return error.Unread;
    switch (c.sqlite3_column_int64(there.?, 0)) {
        0 => return null,
        1 => {},
        else => return error.Unread,
    }

    var worded: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, restored_as_there_sql, -1, &worded, null) != c.SQLITE_OK) {
        return error.Unread;
    }
    defer _ = c.sqlite3_finalize(worded);

    const read_sql: [*:0]const u8 = switch (c.sqlite3_step(worded.?)) {
        c.SQLITE_ROW => restored_read_sql,
        c.SQLITE_DONE => restored_read_wordless_sql,
        else => return error.Unread,
    };
    var read: ?*c.sqlite3_stmt = null;
    if (c.sqlite3_prepare_v2(db, read_sql, -1, &read, null) != c.SQLITE_OK) {
        return error.Unread;
    }
    defer _ = c.sqlite3_finalize(read);

    return restored_row(read.?);
}

fn restored_row(stmt: *c.sqlite3_stmt) error{Unread}!?Restored {
    switch (c.sqlite3_step(stmt)) {
        c.SQLITE_ROW => {},
        c.SQLITE_DONE => return null,
        else => return error.Unread,
    }
    const at_ms = c.sqlite3_column_int64(stmt, 0);
    assert(at_ms > 0); // Its table's CHECK.
    if (c.sqlite3_column_type(stmt, 1) == c.SQLITE_NULL) return .{ .at_ms = at_ms, .as = null };
    const size: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
    const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_text(stmt, 1).?);
    // Its table's CHECK: a word that is neither is a damaged row.
    const as = std.meta.stringToEnum(RestoredAs, bytes[0..size]) orelse
        @panic("storage: framework_pack_restored says neither site nor trial");
    return .{ .at_ms = at_ms, .as = as };
}
