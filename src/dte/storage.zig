//! SqliteStorage — production storage backend backed by SQLite.
//!
//! Responsibilities:
//!   1. Translate domain operations into SQL. Prepared statements, parameter
//!      binding (never interpolation), WAL mode for concurrent reads.
//!   2. Map SQL results back to Zig structs. Column-to-field mapping by
//!      declaration order, with assert_column_count as a boundary check.
//!   3. Report availability honestly. Returns busy/err/corruption so the
//!      framework can retry or degrade — never panics on transient failures.
//!
//! NOT responsibilities:
//!   - Verifying SQL correctness against a reference model. We trust SQLite
//!     to execute SQL correctly. See docs/internal/decision-storage-ownership.md.
//!   - Domain logic. This file knows table schemas, not business rules.
//!     Whether an inventory transfer preserves totals is the handler's
//!     concern, not storage's.
//!
//! The typed SQL interface (query/execute/query_all) is the forward path —
//! new handlers use it exclusively. The legacy prepared-statement methods
//! (get/put/list/etc.) exist for the old state_machine dispatch and will
//! be removed as handlers migrate to the new API.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const constants = @import("constants.zig");
const proto = @import("protocol.zig");
const wal = @import("wal.zig");
const revocations = @import("revocations.zig");
const marks = @import("marks.zig");
const migrations = @import("migrations.zig");
const authorizer = @import("authorizer.zig");
const data_mark = @import("data_mark.zig");
const database_files = @import("database_files.zig");
const disk = @import("disk.zig");
const statement_cache = @import("statement_cache.zig");
const sqlite = @import("sqlite.zig");
const storage_packs = @import("storage_packs.zig");
const sqlite_memory = @import("sqlite_memory.zig");
const log = marks.wrap_log(std.log.scoped(.storage));

const c = sqlite.c;
const test_hooks = sqlite.test_hooks;

/// Statement cache size — must be large enough to avoid FNV-1a
/// collisions across all SQL strings. 256 slots for ~35 strings.
const stmt_cache_size = 256;

/// Comptime slot assignment for prepared statement caching.
/// FNV-1a hash of the SQL string content, masked to cache size.
fn stmt_cache_slot(comptime sql: [*:0]const u8) comptime_int {
    comptime {
        var hash: u64 = 0xcbf29ce484222325;
        var i: usize = 0;
        while (sql[i] != 0) : (i += 1) {
            hash ^= sql[i];
            hash *%= 0x100000001b3;
        }
        return @intCast(hash & (stmt_cache_size - 1));
    }
}

/// The names the framework keeps for its own tables: every table,
/// index, trigger and view whose name begins with this, in any case
/// (SQLite's names are not case-sensitive). Four tables are the
/// framework's in this file, `framework_log`, `framework_revoked` and,
/// for an application that packs files, `framework_pack_key` and
/// `framework_packs`; two are in `migrations.zig`, the record of the
/// migrations, and one in `data_mark.zig`, whose data it is. The whole
/// prefix is reserved so that a later one cannot meet a project's table
/// of the same name.
///
/// What it protects: the log's lineage and marker (`LogIdentity`), the
/// cutoffs of revoked sessions (`revoke_write`), and the key that
/// decides what is a packed file's name (`packs_begin`). A handler that
/// read the log's row could act on it, and one that wrote it would make
/// the next start misread the log against the database (`wal.zig`,
/// recovery); one that wrote a cutoff would revoke a user, or bring a
/// revoked one back, without the framework knowing. What SQL naming it
/// gets: the statement is not prepared (`authorize`), and fails as any
/// SQL that cannot be run does: a request's prefetch query or write fails the request with
/// nothing applied, a worker's query is answered as a failed query, a
/// migration is refused by the build. Who checks: SQLite, through
/// the authorizer the framework installs on every connection it opens
/// (`Storage.ready`; a migration has its own, `migrations.authorize`);
/// the build names it first in the SQL it can read
/// (`annotation_scanner`).
pub const reserved_prefix = proto.table_name_reserved_prefix;

/// Set while the framework prepares or runs one of its own statements (the
/// log's row: `log_identity_read`, `log_identity_create`,
/// `log_marker_prepare`, `log_marker_advance`; the revocations:
/// `revoked_prepare`, `revoke_write`, `revoked_read`, `revoked_load`; the
/// packed files: `packs_create`, `packs_begin`, `pack_claim`,
/// `pack_claimed`), and only then: every other statement on the connection
/// is a project's, and is held to `authorize`. SQLite asks the authorizer
/// while it prepares a statement, and again when it prepares one anew
/// inside a step (after the schema changed), so the flag covers the step of
/// the framework's statements too. Per thread, not per connection: the
/// authorizer is installed once, when the connection is opened (installing
/// one expires every prepared statement of the connection), with no pointer
/// to a `Storage`, which is moved after `init`; and SQLite calls it on the
/// thread that prepares.
threadlocal var framework_statement: bool = false;

pub fn framework_statement_begin() void {
    assert(!framework_statement);
    framework_statement = true;
}

pub fn framework_statement_end() void {
    assert(framework_statement);
    framework_statement = false;
}

/// SQLite's authorizer (`sqlite3_set_authorizer`), called for every
/// action of a statement while it is prepared. A statement that is not
/// the framework's own (`framework_statement`) is held to
/// `authorizer.denied`, which says what a handler's SQL may not do and
/// why, and which the build asks too; a denied action fails the prepare
/// with `SQLITE_AUTH`. What it allows it also records: the tables the
/// statement reads and writes (`capture_action`).
pub fn authorize(
    user_data: ?*anyopaque,
    action: c_int,
    argument_first: [*c]const u8,
    argument_second: [*c]const u8,
    database: [*c]const u8,
    trigger_or_view: [*c]const u8,
) callconv(.c) c_int {
    assert(user_data == null);
    _ = database;
    _ = trigger_or_view;
    if (framework_statement) {
        // Pair: `prepare_captured` asserts it is never the framework's.
        assert(capture == null);
        return c.SQLITE_OK;
    }
    // By nobody: BEGIN and COMMIT (`exec`), which it allows.
    const by = authorizer.statement_by() orelse .handler;
    if (authorizer.denied(by, action, argument_first, argument_second)) return c.SQLITE_DENY;
    capture_action(action, argument_first, argument_second);
    return c.SQLITE_OK;
}

/// Prepare one of the framework's statements that the connection keeps
/// for its life (data_version, the log's marker, the revocations'),
/// with `SQLITE_PREPARE_PERSISTENT`: SQLite then builds it outside its
/// lookaside, the connection's small store (30 slots of 1200 bytes, 93
/// of 128) that makes a statement's preparation cheap. Prepared without
/// it, the three revocations' statements took enough of that store that
/// a project statement SQLite prepares again in its runs (`LIMIT ?1`:
/// `Capture`) went to malloc for its parse: `list_products` in the
/// pipeline benchmark cost 2.5% more. A project's own statements are
/// not prepared this way: a statement prepared persistent is prepared
/// again without lookaside too.
fn prepare_persistent(
    db: *c.sqlite3,
    sql: [*:0]const u8,
    stmt: *?*c.sqlite3_stmt,
) c_int {
    assert(framework_statement);
    assert(stmt.* == null);
    return c.sqlite3_prepare_v3(db, sql, -1, c.SQLITE_PREPARE_PERSISTENT, stmt, null);
}

// =====================================================================
// The tables a statement reads and writes (`docs/internal/decision-live-updates.md`)
// =====================================================================

/// Tables, one bit each (`TableNames`): what a statement reads or
/// writes, what an operation read, what a commit wrote.
pub const TableSet = u64;

/// Every table: the set when it cannot be known table by table (a
/// statement SQLite prepared again by itself, a write from outside the
/// server, a table read or written by no name).
pub const tables_all: TableSet = std.math.maxInt(TableSet);

/// The tables that get a bit of their own, numbered by name in the
/// order the connection first sees them. What it bounds: the names
/// `TableNames` keeps, in static storage. Why 63: a set is one u64,
/// and its last bit is shared by every other table. What the 64th
/// table and later get: that bit, so a write to one of them is taken
/// as a write to each: a page that read one is sent again when another
/// changes. More is sent, never less. Who checks: `TableNames.bit`.
pub const tables_numbered_max = @bitSizeOf(TableSet) - 1;
pub const table_overflow: TableSet = 1 << tables_numbered_max;

/// The longest table name that gets a number of its own, in bytes.
/// What it bounds: each name `TableNames` keeps (63 of them, 8 KiB).
/// Why this number: SQLite has no limit of its own short of a
/// statement's length (`protocol.sql_max`, which would make the names
/// 252 KiB a connection); the one name the framework already carries,
/// a column's, is held to `protocol.column_name_max`, and a table's is
/// the same kind of name. What a longer name gets: the shared bit,
/// every time it is seen, so it is never taken for another table and
/// never missed. Who checks: `TableNames.bit`.
pub const table_name_max = proto.column_name_max;

comptime {
    assert(table_name_max <= std.math.maxInt(u8));
    assert(tables_numbered_max == 63);
    assert(table_overflow == 0x8000_0000_0000_0000);
}

/// The tables one statement reads and writes, as SQLite told the
/// authorizer each time it prepared it (`Capture`).
pub const TableSets = struct {
    reads: TableSet = 0,
    writes: TableSet = 0,
};

/// The numbers of a connection's tables. A name keeps its number for
/// the connection's life, also after its table is dropped: no number
/// is ever given to two names. Names are compared as SQLite compares
/// them: ASCII letters in either case are one. The framework's own
/// tables (`reserved_prefix`) never get one: SQL of the project's that
/// names them is denied before anything is recorded, and the
/// framework's own statements are not captured.
pub const TableNames = struct {
    names: [tables_numbered_max][table_name_max]u8 = undefined,
    lengths: [tables_numbered_max]u8 = .{0} ** tables_numbered_max,
    count: u8 = 0,

    /// The bit of the table of this name, numbering it when it is new.
    pub fn bit(names: *TableNames, name: []const u8) TableSet {
        assert(names.count <= tables_numbered_max);
        // A walk of the name, on every statement a cached statement
        // reads or writes: paranoia, not a cheap assert.
        if (constants.verify) assert(!(name.len >= reserved_prefix.len and
            std.ascii.eqlIgnoreCase(name[0..reserved_prefix.len], reserved_prefix)));
        if (name.len > table_name_max) return table_overflow;
        for (0..names.count) |number| {
            const known = names.names[number][0..names.lengths[number]];
            if (std.ascii.eqlIgnoreCase(known, name)) return @as(TableSet, 1) << @intCast(number);
        }
        if (names.count == tables_numbered_max) return table_overflow;
        const number = names.count;
        stdx.copy_disjoint(.exact, u8, names.names[number][0..name.len], name);
        names.lengths[number] = @intCast(name.len);
        names.count += 1;
        return @as(TableSet, 1) << @intCast(number);
    }
};

/// When each table was last written by a committed transaction, for
/// the streams of live updates: one is due when a table it read was
/// written after it was rendered. Kept by the storage
/// (`Storage.commits`), which alone knows that a transaction has
/// committed (its COMMIT returned), what its statements wrote (their
/// sets), and what changed from outside (`changes_check`); the server
/// reads it.
pub const Commits = struct {
    /// The commits that wrote a table, counted from the connection's
    /// opening; a write from outside counts as one. Never wraps: at a
    /// million commits a second, a u64 lasts 584,000 years.
    counter: u64 = 0,
    /// Per bit of a `TableSet`, the counter at the last commit that
    /// wrote the table; zero while none has since the opening.
    written_at: [@bitSizeOf(TableSet)]u64 = .{0} ** @bitSizeOf(TableSet),

    /// A transaction that wrote `tables` has committed.
    pub fn commit(commits: *Commits, tables: TableSet) void {
        assert(tables != 0);
        assert(commits.counter < std.math.maxInt(u64));
        commits.counter += 1;
        var rest = tables;
        while (rest != 0) : (rest &= rest - 1) {
            const number = @ctz(rest);
            assert(commits.written_at[number] < commits.counter);
            commits.written_at[number] = commits.counter;
        }
    }
};

/// Where the authorizer records what the statement SQLite is preparing
/// reads and writes: the statement's own sets, while it is prepared
/// (`prepare_captured`) and while it runs, from its binding to its
/// last step (`run_begin`, `run_end`). SQLite prepares a statement
/// again inside a step when the schema changed since it was prepared,
/// and also when a value bound to it may change its plan: another
/// number in LIMIT than at the run before, a number compared with `=`
/// that was 0 or 1 and is not now, or the other way (from 3.54), any
/// text given to LIKE. A value that is cleared counts as another, so
/// `StatementCache.end` leaves the numbers. What it reads and writes
/// after is joined to its sets, so they only grow: a table it read
/// before a schema change stays in them (more is sent, never less).
const Capture = struct {
    names: *TableNames,
    sets: *TableSets,
};

/// Per thread, as `framework_statement`, for the same reasons: the
/// authorizer has no pointer to a `Storage`.
threadlocal var capture: ?*Capture = null;

/// Record what an action the authorizer allowed reads or writes. A
/// read: `SQLITE_READ`, once per column, and once with an empty column
/// for a table read for no column (`count(*)`). A write: a row
/// inserted, updated or deleted, a table dropped or altered. SQLite
/// asks about the actions of the views, trigger bodies and foreign
/// keys' actions a statement runs while it prepares that statement:
/// each is tested below. A column of a view is reported as a read of
/// the view's name too, which takes a number: nothing writes it, so
/// only a write to every table marks it. A table SQLite names by no
/// name is every table.
fn capture_action(action: c_int, first: [*c]const u8, second: [*c]const u8) void {
    const Touch = struct { table: [*c]const u8, write: bool };
    const touch: Touch = switch (action) {
        c.SQLITE_READ => .{ .table = first, .write = false },
        c.SQLITE_INSERT,
        c.SQLITE_UPDATE,
        c.SQLITE_DELETE,
        c.SQLITE_DROP_TABLE,
        c.SQLITE_DROP_TEMP_TABLE,
        => .{ .table = first, .write = true },
        // The database's name first, the table's next.
        c.SQLITE_ALTER_TABLE => .{ .table = second, .write = true },
        else => return,
    };
    // No statement is captured: a script runs (`exec`: BEGIN, COMMIT;
    // `script_execute` marks every table written). Every statement of
    // the project's this connection prepares or runs is captured
    // (`prepare_captured`, `run_begin`).
    const target = capture orelse return;
    const bit = if (touch.table == null)
        tables_all
    else
        target.names.bit(std.mem.span(touch.table));
    if (touch.write) {
        target.sets.writes |= bit;
    } else {
        target.sets.reads |= bit;
    }
}

/// What a project's database must hold before the server uses it.
/// The framework has no tables of its own: these are the project's.
/// What the database holds about the server's log (`wal.zig`), in one
/// row of a table that is the framework's own, `framework_log`:
///
/// - `lineage`: given once, when the database and its log begin
///   together, and never changed. The log's first entry carries the
///   same value. Two files with different values are not one history.
/// - the marker (`marker_op`, `marker_checksum`): the place and checksum
///   of the last log entry that dispatched or completed a worker and
///   whose transaction committed. It is written in that transaction
///   and in no other, so a mutation that touches no worker pays
///   nothing for it. Zero: no such transaction has committed.
///
/// Nothing else about workers is in the database: what a dispatch is
/// stays in the log (`decision-wal-dispatch-crash.md`).
/// Why a native handle's write was not run (`WriteView.refused`).
/// The first is the request's: that write and every later write of
/// the handle are not run, and the server fails the request with
/// nothing of it kept (`commit_handle` in `server.zig`).
pub const WriteRefusal = enum {
    /// One write past `protocol.writes_max`.
    writes_too_many,
    /// A text or blob parameter past `protocol.cell_value_max`.
    value_too_large,
    /// The writes, as the log records them, past
    /// `WriteView.writes_size_max`.
    writes_too_large,
};

pub const LogIdentity = struct {
    lineage: u128,
    marker_op: u64,
    marker_checksum: u128,
};

/// `project_schema`: the project's tables, which the database is brought
/// to before anything is served (`migrations.zig`). Null in tests only:
/// a storage that makes its own tables (`script_execute`) and keeps no
/// record of them.
pub fn SqliteStorageType(comptime project_schema: ?migrations.Schema) type {
    return struct {
        const Storage = @This();
        pub const QueryMode = proto.QueryMode;

        // No query result cache. Benchmarked (2026-04-04) and found no benefit:
        //
        // SQLite's page cache already serves in-memory reads in microseconds.
        // Adding a cache in front of it (keyed by sql_slot + param_hash,
        // invalidated on any write) added hash+compare+memcpy overhead that
        // matched or exceeded the SQLite query cost:
        //
        //   1KB cache (point reads):  ~0% change — list queries skip cache at
        //                             comptime, point reads too fast to benefit
        //   32KB cache (list results): -7% to -16% SLOWER — memcpy of 32KB
        //                             cached result exceeded SQLite's ~10µs
        //                             in-memory query for 10 products
        //
        // Disk-backed SQLite showed identical read performance (OS page cache).
        // The cache would only help with a storage backend where reads are
        // significantly slower than memcpy (network database, >100µs per query).
        // For SQLite, the database IS the cache.

        /// Read-only view of Storage for the prefetch phase.
        /// Exposes query/query_all.
        /// Write methods (execute, put, update, delete, begin, commit) are absent.
        /// The framework uses this type — handlers receive it as `storage: anytype`.
        pub const ReadView = struct {
            storage: *Storage,

            pub fn init(storage: *Storage) ReadView {
                return .{ .storage = storage };
            }

            // Typed SQL reads
            pub fn query(
                self: ReadView,
                comptime T: type,
                comptime sql_str: [*:0]const u8,
                args: anytype,
            ) ?T {
                return self.storage.query(T, sql_str, args);
            }

            pub fn query_all(
                self: ReadView,
                comptime T: type,
                comptime max: usize,
                comptime sql_str: [*:0]const u8,
                args: anytype,
            ) ?BoundedListType(
                T,
                max,
            ) {
                return self.storage.query_all(T, max, sql_str, args);
            }

            // Raw SQL read — sidecar path. Runtime SQL, binary row format.
            pub fn query_raw(
                self: ReadView,
                sql: []const u8,
                params_buf: []const u8,
                params_count: u8,
                mode: proto.QueryMode,
                out_buf: []u8,
            ) ?[]const u8 {
                return self.storage.query_raw(sql, params_buf, params_count, mode, out_buf);
            }
        };

        /// Write-only view of Storage for the handle phase.
        /// Exposes execute() only — no reads. Handle writes SQL, the
        /// framework wraps handle in begin_batch/commit_batch.
        /// The `storage` field is structurally public (Zig has no private
        /// fields), but handlers receive this as `db: anytype` — only the
        /// methods on WriteView are part of the contract.
        ///
        /// A handle's writes are held to the limits a sidecar's handle
        /// answer is held to, whether or not they are recorded for the
        /// log: a write over one is not run, nor is any later write of
        /// the handle, and the server fails the request with nothing of
        /// it kept (`refused`; `commit_handle` in `server.zig`). The
        /// handler's call stays `void`, as `worker.<name>(...)` does.
        /// A text or blob parameter is held to `protocol.cell_value_max`,
        /// the one limit of a value, read or written: what it stores,
        /// a read returns.
        pub const WriteView = struct {
            /// The most bytes a handle's writes take as the log records
            /// them (`[sql_len u16 BE][sql][param_count u8][params]`
            /// each). What it bounds: the writes section of the
            /// handle's one log entry, whose body (writes and
            /// dispatches together) is at most `wal.body_max`, as a
            /// sidecar's is. Why this number: the writes alone cannot
            /// be more than the body; the server checks them with the
            /// dispatches after the handle has returned
            /// (`native_handle_refused` in `server.zig`). It is checked
            /// here as well so that a write the log could never hold is
            /// not run, and so the record buffer (`init_recording`, of
            /// this size) is never overrun. What a write over it gets:
            /// it is not run, and the request fails. Who checks:
            /// `execute`; `execute_raw` asserts it, the server's parser
            /// having refused a sidecar's answer past the budget.
            pub const writes_size_max: usize = wal.body_max;

            pub const Refusal = WriteRefusal;

            storage: *Storage,
            /// Where the writes are recorded for the log: null when the
            /// handle's writes are not logged (a read, no log, tests).
            record_buf: ?[]u8 = null,
            /// The bytes and the number of the writes that ran, as the
            /// log records them. Counted whether or not they are
            /// recorded: the limits hold either way.
            record_pos: usize = 0,
            record_count: u8 = 0,
            /// The first write over a limit; null while there was none.
            refused: ?WriteRefusal = null,
            /// For the server's warning: which write was refused,
            /// counted from 1, and its number that is over the limit:
            /// its place, its parameter's bytes, or the bytes of the
            /// writes with it.
            refused_write: u8 = 0,
            refused_size: usize = 0,
            /// A write met a fault of the database or its disk, or was
            /// given a whole number past SQLite's (`whole_past`)
            /// (`Storage.write_failure` says which): no write after it is
            /// run, and nothing of the handle is kept.
            failed: bool = false,

            pub fn init(storage: *Storage) WriteView {
                return .{ .storage = storage };
            }

            pub fn init_recording(storage: *Storage, buf: []u8) WriteView {
                assert(buf.len == writes_size_max);
                return .{ .storage = storage, .record_buf = buf };
            }

            /// The writes that ran, as the log holds them: empty when
            /// they are not recorded.
            pub fn recorded(self: *const WriteView) []const u8 {
                const buf = self.record_buf orelse return "";
                return buf[0..self.record_pos];
            }

            /// Execute a write statement. Asserts success — if prefetch
            /// validated the data, the write must succeed. A failure here
            /// means the handler's precondition check was wrong, unless it
            /// is the disk's, or another program's lock (`failed`).
            /// If recording is enabled, also records SQL + params for the WAL.
            /// A write over a limit, or after one, is not run (`refused`).
            pub fn execute(self: *WriteView, comptime sql_str: [*:0]const u8, args: anytype) void {
                const sql = comptime sql_checked(sql_str, @TypeOf(args));
                if (self.refused != null or self.failed) return;
                const size = self.write_admit(sql.len, args) orelse return;
                assert(size > 2 + sql.len);
                if (whole_past(args)) |number| {
                    self.storage.whole_past_say(args, number);
                    self.storage.write_failure_set(self.record_count + 1, sql);
                    self.failed = true;
                    return;
                }

                const in_transaction_before = self.storage.in_transaction();
                if (!self.storage.execute(sql_str, args)) {
                    assert(sqlite.fault_of(self.storage.db) != null);
                    self.storage.raw_failed_sqlite("execute: step failed");
                    self.storage.write_failure_set(self.record_count + 1, sql);
                    // A full disk can end the transaction itself.
                    if (in_transaction_before and !self.storage.in_transaction()) {
                        self.storage.raw_rolled_back = true;
                    }
                    self.failed = true;
                    return;
                }

                if (self.record_buf) |buf| {
                    record_write(buf[self.record_pos..][0..size], sql, args);
                }
                self.record_pos += size;
                self.record_count += 1;
                assert(self.record_pos <= writes_size_max);
                assert(self.record_count <= proto.writes_max);
            }

            /// What the build can check of a write: a compile error at
            /// the handler's call. The SQL, 1 to `protocol.sql_max`
            /// bytes, as a sidecar's (`write_end` in `sidecar_answer.zig`), and
            /// at most `protocol.parameters_max` parameters.
            fn sql_checked(comptime sql_str: [*:0]const u8, comptime Args: type) []const u8 {
                @setEvalBranchQuota(16 * proto.sql_max);
                const sql = std.mem.sliceTo(sql_str, 0);
                const parameters = @typeInfo(Args).@"struct".fields.len;
                if (sql.len == 0) @compileError("db.execute: the SQL is empty");
                if (sql.len > proto.sql_max) {
                    @compileError(std.fmt.comptimePrint(
                        "db.execute: the SQL is {d} bytes, the limit is {d}: {s}...",
                        .{ sql.len, proto.sql_max, sql[0..64] },
                    ));
                }
                if (parameters > proto.parameters_max) {
                    @compileError(std.fmt.comptimePrint(
                        "db.execute: {d} parameters, the limit is {d}: {s}",
                        .{ parameters, proto.parameters_max, sql },
                    ));
                }
                return sql;
            }

            /// The bytes the write takes as the log records it, when it
            /// is within every limit; null, with `refused` set, when it
            /// is not. The checks are in the order a sidecar's answer
            /// is read: the count, each value, then the budget.
            fn write_admit(self: *WriteView, comptime sql_len: usize, args: anytype) ?usize {
                assert(self.refused == null);
                assert(self.record_count <= proto.writes_max);
                const write: u8 = self.record_count + 1;
                if (self.record_count == proto.writes_max) {
                    return self.refuse(.writes_too_many, write, write);
                }
                var size: usize = 2 + sql_len + 1;
                inline for (@typeInfo(@TypeOf(args)).@"struct".fields) |field| {
                    const value = @field(args, field.name);
                    if (comptime is_text(@TypeOf(value))) {
                        const text: []const u8 = value;
                        if (text.len > proto.cell_value_max) {
                            return self.refuse(.value_too_large, write, text.len);
                        }
                    }
                    size += param_size(value);
                }
                if (self.record_pos + size > writes_size_max) {
                    return self.refuse(.writes_too_large, write, self.record_pos + size);
                }
                return size;
            }

            fn refuse(self: *WriteView, refusal: WriteRefusal, write: u8, size: usize) ?usize {
                assert(self.refused == null);
                assert(write >= 1);
                assert(write <= proto.writes_max + 1);
                self.refused = refusal;
                self.refused_write = write;
                self.refused_size = size;
                return null;
            }

            /// Execute a write statement from raw binary wire format (sidecar writes).
            /// Same as execute() but takes runtime SQL + binary params instead of
            /// comptime SQL + typed args. WAL recording is a memcpy — the wire
            /// format IS the recording format.
            ///
            /// Its one caller runs the writes of a sidecar's answer the
            /// server's parser let through (`writes_execute`), so the
            /// limits are asserted, not checked.
            ///
            /// `expected_rows`, when the write said it (its `rows`),
            /// is compared with SQLite's count of the rows the statement
            /// changed (`sqlite3_changes64`: rows a trigger changes are
            /// not counted; an upsert that updates counts its row). A
            /// difference fails the write as SQLite's refusal does.
            pub fn execute_raw(
                self: *WriteView,
                sql: []const u8,
                params_buf: []const u8,
                param_count: u8,
                expected_rows: ?u32,
            ) bool {
                // Pair: `parse_writes_section_into_slot` refused an
                // answer of more writes, of SQL empty or too long, or
                // of more bytes than a handle answer, which a log
                // entry's body holds (`handle_answer_max`).
                assert(self.refused == null);
                assert(self.record_count < proto.writes_max);
                assert(sql.len > 0);
                assert(sql.len <= proto.sql_max);
                const size = 2 + sql.len + 1 + params_buf.len;
                assert(self.record_pos + size <= writes_size_max);

                if (!self.storage.execute_raw(sql, params_buf, param_count)) {
                    // Said in the failure's record and the server's log.
                    self.storage.write_failure_set(self.record_count + 1, sql);
                    return false;
                }
                if (expected_rows) |expected| {
                    const changed = c.sqlite3_changes64(self.storage.db);
                    assert(changed >= 0);
                    if (changed != expected) {
                        self.storage.raw_failed(.rows_unexpected, "execute_raw", "expected " ++
                            "{d} rows (its `rows` option) and changed {d}", .{ expected, changed });
                        self.storage.write_failure_set(self.record_count + 1, sql);
                        return false;
                    }
                }

                // The sidecar's binary format matches the WAL recording
                // format exactly — just memcpy.
                if (self.record_buf) |buf| {
                    const record = buf[self.record_pos..][0..size];
                    std.mem.writeInt(u16, record[0..2], @intCast(sql.len), .big);
                    stdx.copy_disjoint(.exact, u8, record[2..][0..sql.len], sql);
                    record[2 + sql.len] = param_count;
                    stdx.copy_disjoint(.exact, u8, record[3 + sql.len ..], params_buf);
                }
                self.record_pos += size;
                self.record_count += 1;
                return true;
            }
        };

        /// Record one write into `record`, which is exactly the size
        /// `write_admit` gave it: `[sql_len u16 BE][sql][param_count
        /// u8][params]`, each parameter in the binary protocol format.
        fn record_write(record: []u8, sql: []const u8, args: anytype) void {
            const fields = @typeInfo(@TypeOf(args)).@"struct".fields;
            comptime assert(fields.len <= proto.parameters_max);
            assert(sql.len > 0);
            assert(sql.len <= proto.sql_max);
            std.mem.writeInt(u16, record[0..2], @intCast(sql.len), .big);
            var pos: usize = 2;
            stdx.copy_disjoint(.exact, u8, record[pos..][0..sql.len], sql);
            pos += sql.len;
            record[pos] = fields.len;
            pos += 1;
            inline for (fields) |field| {
                pos = record_param(record, pos, @field(args, field.name));
            }
            assert(pos == record.len);
        }

        /// The bytes a parameter takes as the log records it. Pair:
        /// `record_param` writes exactly these.
        fn param_size(value: anytype) usize {
            const T = @TypeOf(value);
            if (T == u128) {
                return 1 + 2 + 16;
            } else if (T == bool) {
                return 1 + 8;
            } else if (comptime is_text(T)) {
                const text: []const u8 = value;
                return 1 + 2 + text.len;
            } else if (@typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
                return 1 + 8;
            } else {
                @compileError("unsupported parameter type: " ++ @typeName(T));
            }
        }

        /// Serialize a single param value into the WAL recording buffer.
        /// Same binary format as the sidecar protocol (protocol.zig TypeTag).
        /// The room for it was counted (`param_size`), and a text's
        /// length checked against `protocol.cell_value_max`.
        fn record_param(buf: []u8, pos_in: usize, val: anytype) usize {
            const T = @TypeOf(val);
            var pos = pos_in;
            if (T == u128) {
                buf[pos] = 0x04; // blob
                pos += 1;
                std.mem.writeInt(u16, buf[pos..][0..2], 16, .big);
                pos += 2;
                std.mem.writeInt(u128, buf[pos..][0..16], val, .big);
                pos += 16;
            } else if (T == bool) {
                buf[pos] = 0x01; // integer
                pos += 1;
                std.mem.writeInt(i64, buf[pos..][0..8], if (val) 1 else 0, .little);
                pos += 8;
            } else if (comptime is_text(T)) {
                buf[pos] = 0x03; // text
                pos += 1;
                const slice: []const u8 = val;
                std.mem.writeInt(u16, buf[pos..][0..2], @intCast(slice.len), .big);
                pos += 2;
                stdx.copy_disjoint(.exact, u8, buf[pos..][0..slice.len], slice);
                pos += slice.len;
            } else if (@typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
                buf[pos] = 0x01; // integer
                pos += 1;
                std.mem.writeInt(i64, buf[pos..][0..8], @intCast(val), .little);
                pos += 8;
            } else {
                @compileError("unsupported parameter type: " ++ @typeName(T));
            }
            return pos;
        }

        db: *c.sqlite3,

        /// The database is the project's, and its statements may run
        /// (`ready`). Until then the connection only checks and changes
        /// the tables.
        is_ready: bool = false,

        /// Prepared statement cache for the typed SQL API (query/execute).
        /// Indexed by comptime slot — each unique SQL string gets a unique
        /// index resolved at compile time. Eliminates sqlite3_prepare_v2
        /// on the hot path (was 22% of CPU before caching).
        stmt_cache: [stmt_cache_size]?*c.sqlite3_stmt,

        /// The tables each reads and writes, captured when it was
        /// prepared and whenever SQLite prepares it again in a step
        /// (`Capture`), per slot.
        stmt_sets: [stmt_cache_size]TableSets = .{TableSets{}} ** stmt_cache_size,
        /// The prepared statements of SQL known at run time only
        /// (`query_raw`, `execute_raw`), by their text.
        statements: statement_cache.StatementCache = .{},
        /// The numbers of the tables the connection's statements name.
        table_names: TableNames = .{},
        /// The sets of every statement run, as it ends (`run_end`):
        /// two ORs a statement, nothing a row. The writes are taken by the
        /// commit, a rollback, or a tick for writes run outside a
        /// transaction (`tables_written_take`). The reads are for a
        /// slot to keep what its prefetch read (live updates, step 5).
        collected: TableSets = .{},
        /// When each table was last written (`Commits`).
        commits: Commits = .{},
        /// The capture of the statement running (`run_begin`), here
        /// so that the authorizer's pointer to it outlives the call.
        run_capture: Capture = undefined,
        /// `PRAGMA data_version`, prepared at `ready` as the framework's
        /// own statement, and its value at the last `changes_check`.
        data_version_stmt: *c.sqlite3_stmt = undefined,
        data_version: i64 = 0,
        /// `reads_hold_sql`, prepared at `ready`, and whether it is
        /// stopped at its row: the reads are held (`reads_hold`).
        reads_hold_stmt: *c.sqlite3_stmt = undefined,
        reads_held: bool = false,
        /// The `changes_check` calls in a row that could not read
        /// `data_version`, saturating: its warning is logged when they
        /// start and when they end, not at every tick.
        data_version_unread: u32 = 0,
        /// How often another program was seen to commit, wrapping, and what
        /// it was at the last look at the files (`files_trouble`).
        commits_others: u32 = 0,
        commits_others_looked: u32 = 0,

        /// The names of the database's files, and what they led to
        /// (`files_watch`). Null for a database in memory, and until a
        /// server watches it.
        files: ?database_files.Watch = null,
        /// Test only: what `files_trouble` finds, without a file.
        test_files_trouble: ?database_files.Trouble = null,
        /// Test only: the next COMMIT finds the disk full, as SQLite then
        /// leaves it: rolled back.
        test_commit_full: bool = false,
        /// Test only: what `free_bytes` finds, without a disk.
        test_free_bytes: ?u64 = null,
        /// Test only, for simulations and fuzzers: the tick's check ends
        /// with the reads held, as a page read just after it leaves them
        /// on a busy server. A test's own pages leave them held at few
        /// of the places that write or take the turn, so one that forgot
        /// its `reads_release` met no held read, and `reads_held_check`
        /// had nothing to find.
        test_reads_held_after_check: bool = false,

        /// The statement that moves the marker (`log_marker_advance`),
        /// prepared when the row is first read or created.
        log_marker_stmt: ?*c.sqlite3_stmt = null,
        /// The marker as the database holds it, to assert that it only
        /// ever moves forward.
        log_marker_op: u64 = 0,
        /// What it was before the open transaction moved it, for one that
        /// is rolled back; null when that one has not.
        log_marker_op_before: ?u64 = null,

        /// The revocations' statements (`revoke_write`, `revoked_read`),
        /// prepared at `ready`, when the table is made.
        revoke_upsert_stmt: *c.sqlite3_stmt = undefined,
        revoke_prune_stmt: *c.sqlite3_stmt = undefined,
        revoked_read_stmt: *c.sqlite3_stmt = undefined,

        /// The packed files' statements, prepared by `packs_begin`; null
        /// for an application that packs none.
        pack_claim_stmt: ?*c.sqlite3_stmt = null,
        pack_kept: storage_packs.Statements = .{},
        pack_claimed_stmt: ?*c.sqlite3_stmt = null,
        pack_hour_begin_stmt: ?*c.sqlite3_stmt = null,
        pack_hour_next_stmt: ?*c.sqlite3_stmt = null,
        pack_hour_looked_stmt: ?*c.sqlite3_stmt = null,
        pack_hour_end_stmt: ?*c.sqlite3_stmt = null,

        /// Why the last `query_raw` or `execute_raw` that failed did not
        /// run: what it is (`raw_fault`), and SQLite's message, read
        /// before its statement is let go ("CHECK constraint failed:
        /// inventory_not_negative"), or the framework's own reason
        /// (`raw_error`). Cut to its buffer. The storage does not know
        /// what the statement was run for, so it says nothing in the log
        /// but at debug: its caller says it, with the reference and the
        /// action (`server_prefetch.zig`, `sidecar_answer.zig`,
        /// `worker_dispatch.zig`).
        raw_error_buf: [raw_error_max]u8 = undefined,
        raw_error_len: u16 = 0,
        raw_fault: proto.SqlFault = .sql,
        /// Which fault of the database's file or its disk it was, when it
        /// was one: `raw_fault` has one word for four of the six, since
        /// that is the wire's (`protocol.SqlFault`).
        raw_disk: ?sqlite.Fault = null,
        /// A handler's write that failed, as its failure record and the
        /// server's log say it (`write_failure`): the reason above,
        /// which write it was, and its SQL. Set by `WriteView.execute_raw`,
        /// and for a write of the framework's own by `own_write_failed`.
        write_failure_buf: [proto.failure_text_max]u8 = undefined,
        write_failure_len: u16 = 0,
        /// The SQL of the first read of a Zig handler that failed since it
        /// was last asked (`native_read_failed_take`); `raw_error` says
        /// why. The handler is given null, as for a row that is not there:
        /// it has no way to be told, so the server asks after the handler
        /// has returned, and fails the request.
        native_read_failed: ?[:0]const u8 = null,
        /// The last `query_raw` failed because its SQL asked for the clock
        /// or for randomness.
        raw_refused: ?authorizer.SideEffect = null,
        /// A write that failed ended the transaction itself: its conflict
        /// clause was ROLLBACK (`UPDATE OR ROLLBACK`, or `ON CONFLICT
        /// ROLLBACK` in the schema), and SQLite rolled back every write
        /// before it. `rollback` then has nothing left to roll back.
        raw_rolled_back: bool = false,

        /// Test only: the next `commit` is where the process dies. The
        /// transaction is rolled back, as SQLite does for one that was
        /// open when its process ended, and `test_died` is set: the
        /// test then lets go of the server and starts another on the
        /// same database and log.
        test_die_at_commit: bool = false,
        test_died: bool = false,
        /// Test only: the log's descriptor, given by a test that runs a
        /// server on it. A process that died writes nothing more: at
        /// the death its descriptor is made to name `/dev/full`, and
        /// every later COMMIT rolls back too, so that what the code
        /// after the death does reaches neither file.
        test_log_fd: ?std.posix.fd_t = null,

        /// The database opened, checked, brought to the project's schema
        /// and ready: what a start does in steps, with the log opened
        /// between them (`server_run` in `main.zig`), in one call for a
        /// test, a benchmark or a tool. One that a server refuses stops
        /// the process, with the refusal said.
        pub fn init(path: [*:0]const u8) !Storage {
            var storage = try open(path);
            if (storage.check()) |refusal| refused(&refusal, path);
            if (storage.settings_begin()) |refusal| refused(&refusal, path);
            if (storage.migrate(&.{})) |refusal| refused(&refusal, path);
            storage.ready();
            return storage;
        }

        fn refused(refusal: *const migrations.Refusal, path: [*:0]const u8) noreturn {
            const schema = if (project_schema) |*schema| schema else &migrations.Schema.empty;
            var buffer: [4096]u8 = undefined;
            var stream = std.io.fixedBufferStream(&buffer);
            migrations.refusal_write(
                stream.writer(),
                refusal,
                schema,
                std.mem.span(path),
            ) catch {};
            std.debug.panic("{s}", .{stream.getWritten()});
        }

        /// Open the connection, and change nothing in the file: whether
        /// it is this server's to change is not known yet (`check`).
        pub fn open(path: [*:0]const u8) error{SqliteOpenFailed}!Storage {
            return open_file(path, .create);
        }

        /// `open`, of a file that is there: a server's start never makes
        /// a database.
        pub fn open_existing(path: [*:0]const u8) error{SqliteOpenFailed}!Storage {
            return open_file(path, .existing);
        }

        fn open_file(
            path: [*:0]const u8,
            file: authorizer.OpenFile,
        ) error{SqliteOpenFailed}!Storage {
            sqlite.version_check();
            sqlite_memory.keep_freed();
            var db: ?*c.sqlite3 = null;
            const rc = authorizer.open(path, &db, file);
            if (rc != c.SQLITE_OK) {
                if (db) |d| _ = c.sqlite3_close(d);
                return error.SqliteOpenFailed;
            }
            const real_db = db.?;
            // Closing the last connection moves SQLite's -wal file into
            // the database, which changes both: not for a database this
            // server refuses. `ready` takes it back.
            checkpoint_on_close_set(real_db, false);

            const timeout_code = c.sqlite3_busy_timeout(real_db, busy_timeout_ms);
            assert(timeout_code == c.SQLITE_OK);
            return .{ .db = real_db, .stmt_cache = .{null} ** stmt_cache_size };
        }

        /// How long a statement waits for another program's lock. What it
        /// bounds: how long the site stands still, since one thread
        /// serves everybody. Why this number: the sqlite3 tool, writing
        /// 1 to 200,000 rows beside a server without pause, held no save
        /// back longer than 504 ms (2026-12-27, an SSD); with two ticks,
        /// 19 of 147 honest saves were refused. What is over it is
        /// refused, and until the lock is free the saves after it are
        /// refused without a wait (`server_saves.zig`): so a program that
        /// keeps the lock stops the site for this long once, and not at
        /// each save. Who checks: SQLite.
        pub const busy_timeout_ms = 1000;

        /// Whether no other program holds the database's lock for
        /// writing now. Waits for nothing. Once a tick, while saves are
        /// refused for that lock.
        pub fn write_lock_free(self: *Storage) bool {
            // Held at an older state, BEGIN IMMEDIATE is refused for the
            // state and not for a lock.
            self.reads_release();
            assert(!self.in_transaction());
            const none_code = c.sqlite3_busy_timeout(self.db, 0);
            assert(none_code == c.SQLITE_OK);
            defer {
                const code = c.sqlite3_busy_timeout(self.db, busy_timeout_ms);
                assert(code == c.SQLITE_OK);
            }

            const code = c.sqlite3_exec(self.db, "BEGIN IMMEDIATE;", null, null, null);
            if (code == c.SQLITE_OK) {
                exec(self.db, "ROLLBACK;");
                return true;
            }
            assert(!self.in_transaction());
            // Any other fault is for the next save to meet, and to say.
            return sqlite.fault_of(self.db) != .locked;
        }

        /// The bytes left on the disk the database is on; null for one in
        /// memory, and where the system does not say.
        pub fn free_bytes(self: *const Storage) ?u64 {
            if (test_hooks) if (self.test_free_bytes) |bytes| return bytes;
            const files = if (self.files) |*files| files else return null;
            return disk.free_bytes(files.wal_fd);
        }

        fn checkpoint_on_close_set(db: *c.sqlite3, on: bool) void {
            const code = c.sqlite3_db_config(
                db,
                c.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
                @as(c_int, @intFromBool(!on)),
                @as(?*c_int, null),
            );
            assert(code == c.SQLITE_OK);
        }

        /// Whether the server may use the database: null, or why not.
        /// Reads only.
        pub fn check(self: *Storage) ?migrations.Refusal {
            assert(!self.is_ready);
            return migrations.check(self.db, if (project_schema) |*schema| schema else return null);
        }

        /// What the last call on the connection met, when it was a fault
        /// of the file or its disk: for a start that could not read what
        /// is the framework's own (`log_identity_read`).
        pub fn disk_fault(self: *Storage) ?migrations.Refusal {
            assert(!self.is_ready);
            return .{ .reason = migrations.disk_reason(self.db) orelse return null };
        }

        /// The database is the server's to change: the settings its
        /// safety rests on (`migrations.settings`), before the first
        /// write. Null when SQLite took them all; else which it did not,
        /// with the database as it was.
        pub fn settings_begin(self: *Storage) ?migrations.Refusal {
            assert(!self.is_ready);
            return migrations.settings_set(self.db);
        }

        /// Bring the database to the project's schema; null when it is.
        pub fn migrate(self: *Storage, report: *const migrations.Report) ?migrations.Refusal {
            assert(!self.is_ready);
            const schema = if (project_schema) |*schema| schema else return null;
            return migrations.migrate(self.db, schema, report);
        }

        /// Whose data the database says it is (`data_mark.zig`).
        pub fn mark_read(self: *Storage) data_mark.Found {
            assert(!self.is_ready);
            return data_mark.read(self.db);
        }

        /// Null when it is written; else why not.
        pub fn mark_write(self: *Storage, mark: data_mark.Mark) ?migrations.Refusal {
            assert(!self.is_ready);
            return data_mark.write(self.db, mark);
        }

        /// The tables are the project's: from here the connection runs
        /// its statements.
        pub fn ready(self: *Storage) void {
            assert(!self.is_ready);
            assert(!self.in_transaction());
            migrations.foreign_keys_set(self.db, true);
            // Pair: `settings_begin` set them, and a migration between
            // the two had `synchronous` and `foreign_keys` changed.
            migrations.settings_assert(self.db);
            checkpoint_on_close_set(self.db, true);
            authorizer.functions_replace(self.db);

            // Before any statement of the project's: once, because
            // installing an authorizer expires every statement prepared
            // on the connection.
            const authorizer_rc = c.sqlite3_set_authorizer(self.db, authorize, null);
            assert(authorizer_rc == c.SQLITE_OK);

            framework_statement_begin();
            var data_version_stmt: ?*c.sqlite3_stmt = null;
            const data_version_rc =
                prepare_persistent(self.db, "PRAGMA data_version;", &data_version_stmt);
            framework_statement_end();
            if (data_version_rc != c.SQLITE_OK) @panic("storage: cannot prepare data_version");

            self.data_version_stmt = data_version_stmt.?;
            self.revoked_prepare();
            self.reads_hold_prepare();
            self.data_version = self.data_version_read() orelse
                @panic("storage: cannot read data_version");
            self.is_ready = true;
        }

        /// Once a tick (`tick` in `server.zig`), outside any
        /// transaction: mark written what changed other than by a
        /// transaction of this connection committing: writes run
        /// outside a transaction (each committed as it ran; a script's
        /// are every table), and every table when another connection
        /// committed (`PRAGMA data_version`: the `sqlite3` tool),
        /// which this connection's own commits do not change.
        pub fn changes_check(self: *Storage) void {
            // Held, `data_version` is the one of the state held, and what
            // another program committed since is never seen.
            self.reads_release();
            assert(!self.in_transaction());
            defer if (test_hooks and self.test_reads_held_after_check) self.reads_hold_begin();

            self.writes_outside_transaction_mark();
            const version = self.data_version_read() orelse {
                // Not known: taken as changed. More is sent, never less.
                if (self.data_version_unread == 0) {
                    log.mark.warn("changes_check: data_version cannot be read: {s}", .{
                        c.sqlite3_errmsg(self.db),
                    });
                }
                self.data_version_unread +|= 1;
                self.commits.commit(tables_all);
                return;
            };
            if (self.data_version_unread > 0) {
                log.mark.info("changes_check: data_version read again, after {d} checks", .{
                    self.data_version_unread,
                });
                self.data_version_unread = 0;
            }
            if (version != self.data_version) {
                self.data_version = version;
                self.commits_others +%= 1;
                self.commits.commit(tables_all);
            }
        }

        /// Watch the database's files from here on (`files_trouble`), each
        /// by its name. The names are kept.
        pub fn files_watch(
            self: *Storage,
            path: [:0]const u8,
            wal_path: [:0]const u8,
            shm_path: [:0]const u8,
        ) error{Unwatchable}!void {
            assert(self.is_ready);
            assert(self.files == null);
            framework_statement_begin();
            defer framework_statement_end();

            self.files = try database_files.Watch.init(self.db, path, wal_path, shm_path);
        }

        /// Once a tick, outside any transaction: whether the names still
        /// lead to the files this connection has open, whole; null when
        /// they do (`database_files.zig`).
        pub fn files_trouble(self: *Storage) ?database_files.Trouble {
            assert(!self.in_transaction());
            if (test_hooks) if (self.test_files_trouble) |trouble| return trouble;
            const watch = if (self.files) |*files| files else return null;
            const wrote = self.others_committed();
            const found = watch.look(wrote) orelse return null;
            if (found.what != .smaller) return found;
            // SQLite reads it here, and it is not there to be read.
            if (found.file == .shm) return found;
            // Another program's checkpoint may have cut the file since the
            // last tick, rightly: its commit is seen by now.
            self.changes_check();
            return watch.look(self.others_committed() or wrote);
        }

        fn others_committed(self: *Storage) bool {
            defer self.commits_others_looked = self.commits_others;

            return self.commits_others != self.commits_others_looked;
        }

        /// One row whatever the database holds, read from the first page
        /// that every read transaction reads anyway.
        const reads_hold_sql = "PRAGMA user_version;";

        fn reads_hold_prepare(self: *Storage) void {
            assert(!self.is_ready);
            assert(!self.reads_held);
            framework_statement_begin();
            defer framework_statement_end();

            var stmt: ?*c.sqlite3_stmt = null;
            const rc = prepare_persistent(self.db, reads_hold_sql, &stmt);
            if (rc != c.SQLITE_OK) @panic("storage: cannot prepare the reads' hold");
            self.reads_hold_stmt = stmt.?;
            if (constants.verify) {
                const mask = c.SQLITE_TRACE_STMT;
                const code = c.sqlite3_trace_v2(self.db, mask, reads_held_check, stmt.?);
                assert(code == c.SQLITE_OK);
            }
        }

        /// Under `constants.verify`, as each statement of the connection
        /// starts, whoever runs it: none that writes starts while the
        /// reads are held. Pair: the `reads_release` of each function
        /// that writes outside a transaction.
        fn reads_held_check(
            event: c_uint,
            hold: ?*anyopaque,
            starting: ?*anyopaque,
            sql: ?*anyopaque,
        ) callconv(.c) c_int {
            assert(event == c.SQLITE_TRACE_STMT);
            _ = sql;
            const stmt: *c.sqlite3_stmt = @ptrCast(starting.?);
            if (c.sqlite3_stmt_readonly(stmt) != 0) return 0;
            assert(c.sqlite3_stmt_busy(@ptrCast(hold.?)) == 0);
            return 0;
        }

        /// The reads from here to `reads_release` are of one state of the
        /// database, and take SQLite's lock on its files once and not
        /// once each. A query alone begins and ends a read transaction:
        /// two `fcntl` and an `fstat`, two fifths of the server's time for
        /// a page (2026-12-30). One statement of the framework's, stopped
        /// at its row, keeps that transaction open for the queries after
        /// it.
        ///
        /// What it bounds: how old the state is that a read sees, and how
        /// long another program's checkpoint is kept from passing it. That
        /// state has every commit of this connection, since each begins
        /// after a release; it lacks what another program committed
        /// since. The bound is the caller's: a tick (`changes_check`), and
        /// no wait of the server's (`docs/internal/decision-reads-hold.md`).
        ///
        /// Not taken (a lock, a fault of the disk): the queries run as
        /// they did, each by itself, and the one that follows meets the
        /// fault and says it. It waits for a lock as that query does
        /// (`busy_timeout_ms`): a read waits for no writer, only for a
        /// program that has locked the whole database, and a wait of its
        /// own would be one more thing to keep right.
        fn reads_hold(self: *Storage) void {
            assert(self.is_ready);
            assert(!self.reads_held);
            assert(!self.in_transaction());
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.reads_hold_stmt;
            assert(c.sqlite3_stmt_busy(stmt) == 0);
            const rc = c.sqlite3_step(stmt);
            // The statement has a row whatever the database holds.
            assert(rc != c.SQLITE_DONE);
            if (rc == c.SQLITE_ROW) {
                self.reads_held = true;
            } else {
                _ = c.sqlite3_reset(stmt);
            }
            assert(self.reads_held == (c.sqlite3_stmt_busy(stmt) != 0));
        }

        /// A query of a handler's or a worker's is about to run: it
        /// begins the hold when none is. Never in a transaction, whose
        /// reads are its own.
        inline fn reads_hold_begin(self: *Storage) void {
            if (self.reads_held) return;
            if (self.in_transaction()) return;
            self.reads_hold();
        }

        /// Let the reads go: the next one sees the database as it is
        /// then. For whoever writes, begins or checkpoints outside a
        /// transaction, reads what another program did, or waits. After
        /// it, outside a transaction, the connection has no read
        /// transaction: a statement left at a row would keep one, which
        /// is a fault of whoever ran it (`query_raw_by`).
        pub fn reads_release(self: *Storage) void {
            if (self.reads_held) {
                // Pair: `reads_hold_begin` takes none in a transaction,
                // and `begin` is one of the callers.
                assert(!self.in_transaction());
                assert(c.sqlite3_stmt_busy(self.reads_hold_stmt) != 0);
                _ = c.sqlite3_reset(self.reads_hold_stmt);
                self.reads_held = false;
            }
            if (self.is_ready) assert(c.sqlite3_stmt_busy(self.reads_hold_stmt) == 0);
            if (self.in_transaction()) return;
            assert(c.sqlite3_txn_state(self.db, null) == c.SQLITE_TXN_NONE);
        }

        /// The database's `data_version`, or null when SQLite could not
        /// read it (busy). A framework statement: it reads no table.
        fn data_version_read(self: *Storage) ?i64 {
            assert(!self.reads_held);
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.data_version_stmt;
            const rc = c.sqlite3_step(stmt);
            const version: ?i64 = if (rc == c.SQLITE_ROW) c.sqlite3_column_int64(stmt, 0) else null;
            // Ends the read transaction the step began: one left open
            // would hold every later checkpoint back.
            _ = c.sqlite3_reset(stmt);
            return version;
        }

        /// Writes run outside a transaction committed as they ran:
        /// their tables are marked written before the next transaction
        /// begins, or at the tick.
        fn writes_outside_transaction_mark(self: *Storage) void {
            assert(!self.in_transaction());
            const written = self.tables_written_take();
            if (written != 0) self.commits.commit(written);
        }

        /// The tables written since the last take, and none after it.
        fn tables_written_take(self: *Storage) TableSet {
            const written = self.collected.writes;
            self.collected.writes = 0;
            return written;
        }

        /// The tables read since the last take, and none after it. The
        /// server takes them before and after the statements it runs
        /// for one slot (`server.zig`, `slot_reads_begin`,
        /// `slot_reads_end`): statements run synchronously, so what is
        /// taken after is exactly that slot's, and nothing of another
        /// slot's leaks in.
        pub fn tables_read_take(self: *Storage) TableSet {
            assert(capture == null);
            const read = self.collected.reads;
            self.collected.reads = 0;
            return read;
        }

        /// Prepare a statement of the project's, recording the tables
        /// it reads and writes into `sets`, which start empty. SQLite
        /// prepares the first statement of a text and no more: where that
        /// ended is put in `rest`, for a caller that does not know its
        /// text to be one (`statement_cache.text_goes_on`).
        pub fn prepare_captured(
            self: *Storage,
            sql: [*]const u8,
            sql_len: c_int,
            stmt: *?*c.sqlite3_stmt,
            rest: ?*[*c]const u8,
            sets: *TableSets,
            by: authorizer.By,
        ) c_int {
            assert(!framework_statement);
            assert(capture == null);
            authorizer.statement_begin(by);
            defer authorizer.statement_end();

            sets.* = .{};
            var target: Capture = .{ .names = &self.table_names, .sets = sets };
            capture = &target;
            defer capture = null;

            return c.sqlite3_prepare_v2(self.db, sql, sql_len, stmt, rest);
        }

        /// A statement of the project's is about to be bound and
        /// stepped: what SQLite prepares again in its steps is joined
        /// to `sets` (`Capture`), and what it asks for that a statement
        /// `by` this may not is kept (`authorizer.refused`). Five stores;
        /// `run_end` ends it.
        inline fn run_begin(self: *Storage, sets: *TableSets, by: authorizer.By) void {
            assert(capture == null);
            authorizer.statement_begin(by);
            self.run_capture = .{ .names = &self.table_names, .sets = sets };
            capture = &self.run_capture;
        }

        /// The statement has run, its last step taken or failed: its
        /// sets join the collected (`collected`), two ORs.
        inline fn run_end(self: *Storage) void {
            assert(capture == &self.run_capture);
            capture = null;
            authorizer.statement_end();
            self.collected.reads |= self.run_capture.sets.reads;
            self.collected.writes |= self.run_capture.sets.writes;
        }

        /// Run a script of statements, which may make tables: for the
        /// tests and tools that bring their own (a null
        /// `project_schema`), and the seeding of a benchmark's rows.
        /// A server changes its tables in migrations only.
        pub fn script_execute(self: *Storage, script: [*:0]const u8) void {
            assert(self.is_ready);
            self.reads_release();
            authorizer.statement_begin(.script);
            defer authorizer.statement_end();

            exec(self.db, script);
            if (authorizer.refused()) |effect| {
                std.debug.panic("script_execute: {s}: {s}", .{ effect.words(), script });
            }
            // What a script writes is not captured (`capture_action`):
            // taken as every table, when its transaction is taken.
            self.collected.writes = tables_all;
        }

        /// Test only: run a script as the framework, allowed to touch its
        /// own table. It stands for what the server cannot prevent from
        /// outside its process (someone with the database file: a
        /// trigger that refuses the marker's write, a row changed by
        /// hand), which the tests give the server to meet.
        pub fn script_execute_framework(self: *Storage, script: [*:0]const u8) void {
            comptime assert(test_hooks);
            self.reads_release();
            framework_statement_begin();
            defer framework_statement_end();

            exec(self.db, script);
        }

        pub fn begin(self: *Storage) void {
            // A transaction begins from the database as it is now: one
            // begun at the state held would be refused its first write
            // when another program had committed since.
            self.reads_release();
            assert(!self.in_transaction());
            // Pair: `rollback` clears it, and only a write in a
            // transaction sets it.
            assert(!self.raw_rolled_back);
            self.writes_outside_transaction_mark();
            exec(self.db, "BEGIN;");
        }

        /// `commit_or_full`, where a full disk stops the process too: a
        /// test, a tool, a benchmark.
        pub fn commit(self: *Storage) void {
            if (self.commit_or_full() == .saved) return;
            std.debug.panic("sqlite3_exec failed: {s}", .{self.raw_error()});
        }

        pub const Commit = enum {
            saved,
            /// The disk had no room, and nothing of the transaction is
            /// saved: it is the caller's to roll back.
            full,
        };

        /// End the transaction with its writes in the database.
        ///
        /// A full disk is told, since nothing is saved then for certain:
        /// SQLite says it of a write to its -wal, and the last write there
        /// is of the frame that ends the transaction. Nothing after that
        /// one is written to a disk that says so but the -shm, whose
        /// failure has a code of its own and stops the process.
        ///
        /// A COMMIT that fails in any other way stops the process
        /// (`exec`): whether it saved is not known, and nobody is told
        /// that it did or did not. Recovery rests on both: an entry that
        /// is in the log while its transaction is not in the database is
        /// the last thing that process logged, or is taken out of it
        /// (`wal.zig`, "What recovery rests on").
        ///
        /// The tables the transaction wrote are marked after the COMMIT
        /// returned, so only once they are in the database.
        pub fn commit_or_full(self: *Storage) Commit {
            assert(self.in_transaction());
            const written = self.tables_written_take();
            if (test_hooks and (self.test_die_at_commit or self.test_died)) {
                self.test_die_at_commit = false;
                if (!self.test_died) {
                    self.test_died = true;
                    if (self.test_log_fd) |fd| test_log_end(fd);
                }
                exec(self.db, "ROLLBACK;");
                self.log_marker_op_before = null;
                return .saved;
            }
            if (test_hooks and self.test_commit_full) {
                self.test_commit_full = false;
                exec(self.db, "ROLLBACK;");
                self.raw_rolled_back = true;
                self.write_failure_say("the test's disk is full", .{});
                return .full;
            }
            const code = c.sqlite3_exec(self.db, "COMMIT;", null, null, null);
            if (code != c.SQLITE_OK) {
                if (commit_found_full(self.db)) {
                    self.own_write_failed("commit: no room", "the end of the save", true);
                    return .full;
                }
                std.debug.panic("sqlite3_exec failed: {s}", .{c.sqlite3_errmsg(self.db)});
            }
            assert(!self.in_transaction());
            self.log_marker_op_before = null;
            if (written != 0) self.commits.commit(written);
            return .saved;
        }

        fn commit_found_full(db: *c.sqlite3) bool {
            return switch (c.sqlite3_extended_errcode(db)) {
                c.SQLITE_FULL => true,
                // A quota spent is told as a failed write.
                c.SQLITE_IOERR_WRITE => sqlite.fault_of(db) == .disk_full,
                else => false,
            };
        }

        fn test_log_end(fd: std.posix.fd_t) void {
            comptime assert(test_hooks);
            const full = std.posix.open("/dev/full", .{ .ACCMODE = .WRONLY }, 0) catch
                @panic("test_log_end: /dev/full");
            defer std.posix.close(full);

            std.posix.dup2(full, fd) catch @panic("test_log_end: dup2");
        }

        /// A transaction is open on this connection.
        pub fn in_transaction(self: *const Storage) bool {
            return c.sqlite3_get_autocommit(self.db) == 0;
        }

        // =================================================================
        // The log's identity and marker (`LogIdentity`)
        // =================================================================

        const log_table_exists_sql =
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'framework_log';";
        const log_identity_read_sql =
            "SELECT lineage, marker_op, marker_checksum FROM framework_log WHERE id = 1;";
        const log_marker_advance_sql =
            "UPDATE framework_log SET marker_op = ?1, marker_checksum = ?2 " ++
            "WHERE id = 1 AND marker_op < ?1;";

        /// The row, or null when the database has none: it has never
        /// been a server's database. `error.LogIdentityUnreadable`: the
        /// table is there and its row is not what this server writes.
        /// The row can be changed by anyone who can open the file, so
        /// this is checked and not asserted.
        pub fn log_identity_read(self: *Storage) error{LogIdentityUnreadable}!?LogIdentity {
            assert(!self.in_transaction());
            if (!self.log_table_exists()) return null;

            framework_statement_begin();
            defer framework_statement_end();

            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, log_identity_read_sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.LogIdentityUnreadable;
            defer _ = c.sqlite3_finalize(stmt.?);

            if (c.sqlite3_step(stmt.?) != c.SQLITE_ROW) return error.LogIdentityUnreadable;
            const lineage = column_u128(stmt.?, 0) orelse return error.LogIdentityUnreadable;
            const marker_op = c.sqlite3_column_int64(stmt.?, 1);
            const marker_checksum = column_u128(stmt.?, 2) orelse
                return error.LogIdentityUnreadable;
            if (lineage == 0) return error.LogIdentityUnreadable;
            if (marker_op < 0) return error.LogIdentityUnreadable;
            if (marker_op == 0 and marker_checksum != 0) return error.LogIdentityUnreadable;

            self.log_marker_prepare();
            self.log_marker_op = @intCast(marker_op);
            return .{
                .lineage = lineage,
                .marker_op = @intCast(marker_op),
                .marker_checksum = marker_checksum,
            };
        }

        /// Give a database that has no row its lineage. Called once in
        /// a database's life, before its log is created, and synced to
        /// disk before it returns: a log must never be older on disk
        /// than the row that names it, or the next start would find a
        /// log beside a database that knows of none, and refuse.
        pub fn log_identity_create(self: *Storage, lineage: u128) void {
            assert(lineage != 0);
            assert(!self.in_transaction());
            assert(!self.log_table_exists());
            assert(self.log_marker_stmt == null);
            // A test's storage is ready by now, and may have read.
            self.reads_release();

            framework_statement_begin();
            defer framework_statement_end();

            exec(self.db, "PRAGMA synchronous=FULL;");
            exec(self.db, "BEGIN IMMEDIATE;" ++
                "CREATE TABLE framework_log (" ++
                "id INTEGER PRIMARY KEY CHECK (id = 1), " ++
                "lineage BLOB NOT NULL, " ++
                "marker_op INTEGER NOT NULL, " ++
                "marker_checksum BLOB NOT NULL);");

            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(
                self.db,
                "INSERT INTO framework_log VALUES (1, ?1, 0, ?2);",
                -1,
                &stmt,
                null,
            );
            if (rc != c.SQLITE_OK) @panic("storage: cannot prepare the log identity row");
            const lineage_bytes = std.mem.toBytes(lineage);
            const zero_bytes = std.mem.toBytes(@as(u128, 0));
            bind_ok(c.sqlite3_bind_blob(stmt.?, 1, &lineage_bytes, 16, null));
            bind_ok(c.sqlite3_bind_blob(stmt.?, 2, &zero_bytes, 16, null));
            if (c.sqlite3_step(stmt.?) != c.SQLITE_DONE) {
                @panic("storage: cannot write the log identity row");
            }
            _ = c.sqlite3_finalize(stmt.?);

            exec(self.db, "COMMIT;");
            // The commit above is synced to SQLite's journal. Moving
            // it into the database file as well leaves nothing of it
            // that depends on the journal surviving.
            exec(self.db, "PRAGMA wal_checkpoint(FULL);");
            exec(self.db, "PRAGMA synchronous=NORMAL;");

            self.log_marker_prepare();
            self.log_marker_op = 0;
        }

        /// Give a database another lineage, and take its marker back to
        /// the beginning: one that was put back from a copy goes on by
        /// itself, and the log of the one it was copied from is not its
        /// own. False when SQLite did not do it.
        pub fn log_identity_renew(self: *Storage, lineage: u128) bool {
            assert(lineage != 0);
            assert(!self.is_ready);
            assert(!self.in_transaction());
            framework_statement_begin();
            defer framework_statement_end();

            const sql = "UPDATE framework_log SET lineage = ?1, marker_op = 0, " ++
                "marker_checksum = zeroblob(16) WHERE id = 1;";
            var stmt: ?*c.sqlite3_stmt = null;
            const code = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (code != c.SQLITE_OK) return false;
            defer _ = c.sqlite3_finalize(stmt);

            const lineage_bytes = std.mem.toBytes(lineage);
            bind_ok(c.sqlite3_bind_blob(stmt.?, 1, &lineage_bytes, 16, null));
            if (c.sqlite3_step(stmt) != c.SQLITE_DONE) return false;
            self.log_marker_op = 0;
            return c.sqlite3_changes(self.db) == 1;
        }

        /// Move the marker to the log entry at `op`, inside the
        /// transaction that entry records. False when SQLite refused
        /// the write (a full disk): the caller rolls back, as for any
        /// write that fails. `checksum` is zero for an entry the log
        /// could not take (`Wal.disabled`): the marker then names a
        /// place the log does not hold, which is how the next start
        /// knows.
        pub fn log_marker_advance(self: *Storage, op: u64, checksum: u128) bool {
            assert(self.in_transaction());
            assert(op > self.log_marker_op);
            assert(op <= std.math.maxInt(i64));
            const stmt = self.log_marker_stmt.?;

            // The step may prepare the statement anew (the schema
            // changed since it was prepared): the framework's own.
            framework_statement_begin();
            defer framework_statement_end();

            _ = c.sqlite3_reset(stmt);
            const checksum_bytes = std.mem.toBytes(checksum);
            bind_ok(c.sqlite3_bind_int64(stmt, 1, @intCast(op)));
            bind_ok(c.sqlite3_bind_blob(stmt, 2, &checksum_bytes, 16, null));
            defer _ = c.sqlite3_reset(stmt);

            if (c.sqlite3_step(stmt) != c.SQLITE_DONE) {
                self.own_write_failed("log marker: write refused", "the log's place", true);
                return false;
            }
            // The row was read at startup and only this function
            // changes it. If it took no update it is gone, or names a
            // later place than this process gave out: the database is
            // no longer the one this server started on.
            if (c.sqlite3_changes(self.db) != 1) {
                @panic("storage: the log marker row is missing or was changed from outside");
            }
            assert(self.log_marker_op_before == null);
            self.log_marker_op_before = self.log_marker_op;
            self.log_marker_op = op;
            return true;
        }

        // =================================================================
        // The revocations of sessions (`revocations.zig`)
        // =================================================================
        //
        // `framework_revoked`: a row per revoked user, its cutoff in
        // milliseconds. A cookie of the user issued at or before it
        // names nobody (`StateMachine.resolve_identity`). Written only
        // in the transaction of the handle that revoked, with the rows
        // whose cutoff is past every cookie's lifetime deleted, so the
        // table holds the revocations of the last
        // `constants.session_lifetime_ms` before the newest. Made at
        // `ready` in every database the server opens: it is the
        // framework's, as `framework_log` is.

        const revoked_create_sql =
            "CREATE TABLE IF NOT EXISTS framework_revoked (" ++
            "user BLOB PRIMARY KEY NOT NULL, " ++
            "before_ms INTEGER NOT NULL) WITHOUT ROWID;";
        const revoke_upsert_sql =
            "INSERT INTO framework_revoked (user, before_ms) VALUES (?1, ?2) " ++
            "ON CONFLICT (user) DO UPDATE SET before_ms = max(before_ms, excluded.before_ms);";
        const revoke_prune_sql = "DELETE FROM framework_revoked WHERE before_ms < ?1;";
        const revoked_read_sql = "SELECT before_ms FROM framework_revoked WHERE user = ?1;";
        const revoked_load_sql =
            "SELECT user, before_ms FROM framework_revoked ORDER BY before_ms DESC LIMIT ?1;";

        fn revoked_prepare(self: *Storage) void {
            framework_statement_begin();
            defer framework_statement_end();

            exec(self.db, revoked_create_sql);
            const statements = [_]struct { sql: [*:0]const u8, stmt: **c.sqlite3_stmt }{
                .{ .sql = revoke_upsert_sql, .stmt = &self.revoke_upsert_stmt },
                .{ .sql = revoke_prune_sql, .stmt = &self.revoke_prune_stmt },
                .{ .sql = revoked_read_sql, .stmt = &self.revoked_read_stmt },
            };
            for (statements) |statement| {
                var stmt: ?*c.sqlite3_stmt = null;
                const rc = prepare_persistent(self.db, statement.sql, &stmt);
                if (rc != c.SQLITE_OK) {
                    @panic("storage: cannot prepare the revocations' statements");
                }
                statement.stmt.* = stmt.?;
            }
        }

        /// In the transaction of the handle that revokes: `user`'s
        /// cutoff is at least `before_ms`, and every cutoff older than
        /// `prune_below_ms` is deleted. False when SQLite refused a
        /// write (a full disk): the caller rolls back, as for any write
        /// that fails.
        pub fn revoke_write(self: *Storage, user: u128, before_ms: i64, prune_below_ms: i64) bool {
            assert(self.in_transaction());
            assert(user != 0);
            assert(before_ms > 0);
            assert(prune_below_ms <= before_ms);

            framework_statement_begin();
            defer framework_statement_end();

            const user_bytes = std.mem.toBytes(user);
            const upsert = self.revoke_upsert_stmt;
            _ = c.sqlite3_reset(upsert);
            bind_ok(c.sqlite3_bind_blob(upsert, 1, &user_bytes, 16, null));
            bind_ok(c.sqlite3_bind_int64(upsert, 2, before_ms));
            defer _ = c.sqlite3_reset(upsert);

            if (c.sqlite3_step(upsert) != c.SQLITE_DONE) {
                const what = "a user's sign-out everywhere";
                self.own_write_failed("revoke: write refused", what, true);
                return false;
            }

            const prune = self.revoke_prune_stmt;
            _ = c.sqlite3_reset(prune);
            bind_ok(c.sqlite3_bind_int64(prune, 1, prune_below_ms));
            defer _ = c.sqlite3_reset(prune);

            if (c.sqlite3_step(prune) != c.SQLITE_DONE) {
                self.own_write_failed("revoke: write refused", "the end of old sign-outs", true);
                return false;
            }
            return true;
        }

        /// One of the framework's own writes, `what`, was refused at its
        /// step, which was the last call on the connection: kept as a
        /// handler's write that failed is (`write_failure`), for the
        /// caller to say with its reference.
        ///
        /// `in_transaction_before`: whether the caller had a transaction
        /// open as the write began. Only such a one can have been ended
        /// by SQLite, and only it has a `rollback` to come that clears
        /// the word of it. A write with none round it (the end of a
        /// worker's holds, `storage_packs.holds_end`) was asked here as
        /// "is none open now", so a lock or a full disk left the word
        /// standing, and the next `begin` stopped the server (found
        /// 2026-12-31).
        pub fn own_write_failed(
            self: *Storage,
            comptime site: []const u8,
            comptime what: []const u8,
            in_transaction_before: bool,
        ) void {
            assert(!self.raw_rolled_back);
            if (!in_transaction_before) assert(!self.in_transaction());
            self.raw_failed_sqlite(site);
            // A full disk can end the transaction itself.
            if (in_transaction_before and !self.in_transaction()) self.raw_rolled_back = true;
            const words = ", in the server's own write of " ++ what;
            comptime assert(raw_error_max + words.len <= proto.failure_text_max);
            const said = std.fmt.bufPrint(&self.write_failure_buf, "{s}" ++ words, .{
                self.raw_error(),
            }) catch unreachable;
            self.write_failure_len = @intCast(said.len);
        }

        /// `user`'s cutoff, or null when it has none: one point read,
        /// for a cookie the cache cannot answer for
        /// (`Revocations.Check.unknown`), and under `constants.verify`
        /// for every check. Stops the server when it cannot be read:
        /// in WAL mode a read waits for no writer, so a failure is a
        /// database that is no longer the one it opened.
        pub fn revoked_read(self: *Storage, user: u128) ?i64 {
            assert(user != 0);
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.revoked_read_stmt;
            _ = c.sqlite3_reset(stmt);
            const user_bytes = std.mem.toBytes(user);
            bind_ok(c.sqlite3_bind_blob(stmt, 1, &user_bytes, 16, null));
            const rc = c.sqlite3_step(stmt);
            const before_ms: ?i64 = switch (rc) {
                c.SQLITE_ROW => c.sqlite3_column_int64(stmt, 0),
                c.SQLITE_DONE => null,
                else => @panic("storage: cannot read framework_revoked"),
            };
            // Ends the read transaction the step began, if any.
            _ = c.sqlite3_reset(stmt);
            if (before_ms) |value| assert(value > 0);
            return before_ms;
        }

        /// The newest cutoffs, newest first, into `out`, and the newest
        /// of those that did not fit (zero when none): what a server
        /// starting caches (`Revocations.init`). The table is the
        /// framework's alone: a row that is not what `revoke_write`
        /// writes stops the server.
        pub fn revoked_load(self: *Storage, out: []revocations.Cutoff) struct {
            count: u32,
            floor_ms: i64,
        } {
            assert(!self.in_transaction());
            assert(out.len > 0);
            framework_statement_begin();
            defer framework_statement_end();

            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, revoked_load_sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) @panic("storage: cannot read framework_revoked");
            defer _ = c.sqlite3_finalize(stmt.?);

            bind_ok(c.sqlite3_bind_int64(stmt.?, 1, @intCast(out.len + 1)));

            var count: u32 = 0;
            var floor_ms: i64 = 0;
            while (true) {
                const step = c.sqlite3_step(stmt.?);
                if (step == c.SQLITE_DONE) break;
                if (step != c.SQLITE_ROW) @panic("storage: cannot read framework_revoked");
                const user = column_u128(stmt.?, 0) orelse
                    @panic("storage: framework_revoked holds a user that is not 16 bytes");
                const before_ms = c.sqlite3_column_int64(stmt.?, 1);
                if (user == 0 or before_ms <= 0) {
                    @panic("storage: framework_revoked holds a row the server does not write");
                }
                if (count == out.len) {
                    floor_ms = before_ms;
                    break;
                }
                out[count] = .{ .user = user, .before_ms = before_ms };
                count += 1;
            }
            return .{ .count = count, .floor_ms = floor_ms };
        }

        // =================================================================
        // The packed files' key and names (`server_packs.zig`)
        // =================================================================
        //
        // `framework_pack_key`: one row, the key that names, passes and
        // upload addresses are signed with. Random, made once, and the
        // database's own: a name stands in people's rows for years, so
        // what it is checked with lives and is copied with them, and not
        // with a setting that is changed (`SECRET_KEY`).
        //
        // `framework_packs`: every file that a save has named, by the
        // name its store keeps it under. Written in the transaction of
        // that save, so a file is here exactly when a row named it. The
        // rest are uploads nobody saved, and end.
        //
        // `framework_pack_hours`: the hours in which this server let files
        // be uploaded, each with the random number that the names of its
        // files begin with. It is what expiry has yet to go through
        // (`server_packs_expiry.zig`), and how it tells its own files from
        // those of another server in the same bucket. `looked` is one once
        // it has been gone through a first time.
        //
        // All are made by the first start of an application that packs.

        const packs_create_sql =
            "CREATE TABLE IF NOT EXISTS framework_pack_key (" ++
            "id INTEGER PRIMARY KEY CHECK (id = 1), " ++
            "key BLOB NOT NULL CHECK (length(key) = 32));" ++
            "CREATE TABLE IF NOT EXISTS framework_packs (" ++
            "file TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID;" ++
            "CREATE TABLE IF NOT EXISTS framework_pack_hours (" ++
            "hour INTEGER NOT NULL, tag INTEGER NOT NULL, " ++
            "looked INTEGER NOT NULL DEFAULT 0 CHECK (looked IN (0, 1)), " ++
            "PRIMARY KEY (hour, tag)) WITHOUT ROWID;" ++ storage_packs.create_sql;
        // No key beside files that were named with one: whoever took it
        // away is not helped by another, under which no name in any row
        // is one.
        const pack_key_create_sql =
            "INSERT OR IGNORE INTO framework_pack_key (id, key) " ++
            "SELECT 1, ?1 WHERE NOT EXISTS (SELECT 1 FROM framework_packs);";
        const pack_key_read_sql = "SELECT key FROM framework_pack_key WHERE id = 1;";
        const pack_claim_sql = "INSERT OR IGNORE INTO framework_packs (file) VALUES (?1);";
        const pack_claimed_sql = "SELECT 1 FROM framework_packs WHERE file = ?1;";

        const pack_hour_begin_sql =
            "INSERT INTO framework_pack_hours (hour, tag) VALUES (?1, ?2);";
        const pack_hour_next_sql =
            "SELECT hour, tag, looked FROM framework_pack_hours " ++
            "WHERE (hour, tag) > (?1, ?2) AND hour <= CASE looked WHEN 0 THEN ?3 ELSE ?4 END " ++
            "ORDER BY hour, tag LIMIT 1;";
        const pack_hour_looked_sql =
            "UPDATE framework_pack_hours SET looked = 1 WHERE hour = ?1 AND tag = ?2;";
        const pack_hour_end_sql =
            "DELETE FROM framework_pack_hours WHERE hour = ?1 AND tag = ?2;";
        const pack_hours_forget_sql = "DELETE FROM framework_pack_hours;";

        pub const pack_key_size = 32;

        /// One hour of uploads, as `framework_pack_hours` has it.
        pub const PackHour = struct { hour: u32, tag: u64, looked: bool };

        /// The three tables, and in the first a key, `random`, when it has
        /// none: once, at the start of an application that packs, after
        /// `ready` and before `packs_begin`. Null when all are there; else
        /// what of the database's file or its disk kept them from being
        /// made, with nothing done that the next start does not do again.
        /// A start that has them writes nothing: it starts on a full disk.
        pub fn packs_create(
            self: *Storage,
            random: *const [pack_key_size]u8,
        ) ?migrations.Refusal {
            assert(self.is_ready);
            assert(!self.in_transaction());
            assert(self.pack_claim_stmt == null);
            assert(!stdx.zeroed(random));
            self.reads_release();
            framework_statement_begin();
            defer framework_statement_end();

            const rc = c.sqlite3_exec(self.db, packs_create_sql, null, null, null);
            if (rc != c.SQLITE_OK) return self.packs_refusal();
            // A database that was put back by a build before `restore`
            // asked what it is has the table without the word's column.
            if (!storage_packs.restored_table(self)) return self.packs_refusal();
            const create = self.pack_statement(pack_key_create_sql);
            defer _ = c.sqlite3_finalize(create);

            bind_ok(c.sqlite3_bind_blob(create, 1, random, pack_key_size, null));
            if (c.sqlite3_step(create) != c.SQLITE_DONE) return self.packs_refusal();
            return null;
        }

        fn packs_refusal(self: *Storage) migrations.Refusal {
            return .{ .reason = migrations.disk_reason(self.db) orelse {
                std.debug.panic("storage: cannot make the packed files' tables: {s}", .{
                    c.sqlite3_errmsg(self.db),
                });
            } };
        }

        /// The key of the application's packed files, and from here
        /// `pack_claim` and `pack_claimed`. After `packs_create`.
        pub fn packs_begin(self: *Storage) error{PackKeyMissing}![pack_key_size]u8 {
            assert(self.is_ready);
            assert(!self.in_transaction());
            assert(self.pack_claim_stmt == null);
            framework_statement_begin();
            defer framework_statement_end();

            const read = self.pack_statement(pack_key_read_sql);
            defer _ = c.sqlite3_finalize(read);

            switch (c.sqlite3_step(read)) {
                c.SQLITE_ROW => {},
                c.SQLITE_DONE => return error.PackKeyMissing,
                else => @panic("storage: cannot read framework_pack_key"),
            }
            // Its table's CHECK.
            assert(c.sqlite3_column_bytes(read, 0) == pack_key_size);
            const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_blob(read, 0).?);
            // Copied before the statement ends, which owns the bytes: as an
            // expression, the compiler may load them after it.
            var key: [pack_key_size]u8 = undefined;
            stdx.copy_disjoint(.exact, u8, &key, bytes[0..pack_key_size]);
            self.pack_claim_stmt = self.pack_statement(pack_claim_sql);
            self.pack_claimed_stmt = self.pack_statement(pack_claimed_sql);
            self.pack_hour_begin_stmt = self.pack_statement(pack_hour_begin_sql);
            self.pack_hour_next_stmt = self.pack_statement(pack_hour_next_sql);
            self.pack_hour_looked_stmt = self.pack_statement(pack_hour_looked_sql);
            self.pack_hour_end_stmt = self.pack_statement(pack_hour_end_sql);
            storage_packs.prepare(self);
            return key;
        }

        pub fn pack_statement(self: *Storage, sql: [*:0]const u8) *c.sqlite3_stmt {
            var stmt: ?*c.sqlite3_stmt = null;
            if (prepare_persistent(self.db, sql, &stmt) != c.SQLITE_OK) {
                @panic("storage: cannot prepare the packed files' statements");
            }
            return stmt.?;
        }

        /// In the transaction of the save that names it: the file under
        /// `file` is kept from now on. Again changes nothing. False when
        /// SQLite refused the write (a full disk): the caller rolls back,
        /// as for any write that fails.
        pub fn pack_claim(self: *Storage, file: []const u8) bool {
            assert(self.in_transaction());
            assert(file.len > 0);
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.pack_claim_stmt.?;
            defer _ = c.sqlite3_reset(stmt);

            bind_ok(c.sqlite3_bind_text(stmt, 1, file.ptr, @intCast(file.len), null));
            if (c.sqlite3_step(stmt) != c.SQLITE_DONE) {
                self.own_write_failed("pack: write refused", "a file's name", true);
                return false;
            }
            return true;
        }

        /// Whether a save that committed, or the one under way, named the
        /// file. Stops the server when it cannot be read, as
        /// `revoked_read` does.
        pub fn pack_claimed(self: *Storage, file: []const u8) bool {
            assert(file.len > 0);
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.pack_claimed_stmt.?;
            defer _ = c.sqlite3_reset(stmt);

            bind_ok(c.sqlite3_bind_text(stmt, 1, file.ptr, @intCast(file.len), null));
            return switch (c.sqlite3_step(stmt)) {
                c.SQLITE_ROW => true,
                c.SQLITE_DONE => false,
                else => @panic("storage: cannot read framework_packs"),
            };
        }

        /// From now on files are uploaded whose names begin with `tag`.
        /// Outside any transaction, as the two below. False when SQLite
        /// refused the write (a full disk).
        pub fn pack_hour_begin(self: *Storage, hour: u32, tag: u64) bool {
            return self.pack_hour_write(self.pack_hour_begin_stmt.?, hour, tag);
        }

        /// It was gone through a first time.
        pub fn pack_hour_looked(self: *Storage, hour: u32, tag: u64) bool {
            return self.pack_hour_write(self.pack_hour_looked_stmt.?, hour, tag);
        }

        /// It was gone through a last time.
        pub fn pack_hour_end(self: *Storage, hour: u32, tag: u64) bool {
            return self.pack_hour_write(self.pack_hour_end_stmt.?, hour, tag);
        }

        fn pack_hour_write(self: *Storage, stmt: *c.sqlite3_stmt, hour: u32, tag: u64) bool {
            assert(!self.in_transaction());
            self.reads_release();
            framework_statement_begin();
            defer framework_statement_end();
            defer _ = c.sqlite3_reset(stmt);

            bind_ok(c.sqlite3_bind_int64(stmt, 1, hour));
            bind_ok(c.sqlite3_bind_int64(stmt, 2, @bitCast(tag)));
            return c.sqlite3_step(stmt) == c.SQLITE_DONE;
        }

        /// The first hour after `after` that is to be gone through: a first
        /// time when it is no later than `first_max`, a second when no later
        /// than `last_max`. Null when there is none.
        pub fn pack_hour_next(
            self: *Storage,
            after: ?PackHour,
            first_max: i64,
            last_max: i64,
        ) ?PackHour {
            assert(last_max < first_max);
            assert(!self.in_transaction());
            framework_statement_begin();
            defer framework_statement_end();

            const stmt = self.pack_hour_next_stmt.?;
            defer _ = c.sqlite3_reset(stmt);

            const tag: i64 = if (after) |row| @bitCast(row.tag) else 0;
            bind_ok(c.sqlite3_bind_int64(stmt, 1, if (after) |row| row.hour else -1));
            bind_ok(c.sqlite3_bind_int64(stmt, 2, tag));
            bind_ok(c.sqlite3_bind_int64(stmt, 3, first_max));
            bind_ok(c.sqlite3_bind_int64(stmt, 4, last_max));
            return switch (c.sqlite3_step(stmt)) {
                c.SQLITE_ROW => .{
                    .hour = @intCast(c.sqlite3_column_int64(stmt, 0)),
                    .tag = @bitCast(c.sqlite3_column_int64(stmt, 1)),
                    .looked = c.sqlite3_column_int(stmt, 2) == 1,
                },
                c.SQLITE_DONE => null,
                else => @panic("storage: cannot read framework_pack_hours"),
            };
        }

        /// For a copy of the database that becomes a site's again
        /// (`restore`): what its server may delete is only what it lets in
        /// from now on. The files of the hours that were being counted when
        /// the copy was made may since have been saved, by a server that
        /// went on. False when SQLite refused the write.
        pub fn pack_hours_forget(self: *Storage) bool {
            assert(!self.in_transaction());
            self.reads_release();
            framework_statement_begin();
            defer framework_statement_end();

            const exists_sql = "SELECT 1 FROM sqlite_master WHERE name = 'framework_pack_hours';";
            const exists = self.pack_statement(exists_sql);
            defer _ = c.sqlite3_finalize(exists);

            switch (c.sqlite3_step(exists)) {
                c.SQLITE_ROW => {},
                c.SQLITE_DONE => return true, // Of an application that packs nothing.
                else => return false,
            }
            _ = c.sqlite3_reset(exists);
            return c.sqlite3_exec(self.db, pack_hours_forget_sql, null, null, null) ==
                c.SQLITE_OK;
        }

        pub fn log_table_exists(self: *Storage) bool {
            framework_statement_begin();
            defer framework_statement_end();

            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, log_table_exists_sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) @panic("storage: cannot read sqlite_master");
            defer _ = c.sqlite3_finalize(stmt.?);

            if (c.sqlite3_step(stmt.?) != c.SQLITE_ROW) @panic("storage: sqlite_master: no row");
            return c.sqlite3_column_int(stmt.?, 0) == 1;
        }

        fn log_marker_prepare(self: *Storage) void {
            // Pair: its callers, which read or create the row, are the
            // framework's statements.
            assert(framework_statement);
            if (self.log_marker_stmt != null) return;
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = prepare_persistent(self.db, log_marker_advance_sql, &stmt);
            if (rc != c.SQLITE_OK) @panic("storage: cannot prepare the log marker statement");
            self.log_marker_stmt = stmt.?;
        }

        /// A 16-byte blob column as the integer it holds, or null when
        /// it is anything else.
        fn column_u128(stmt: *c.sqlite3_stmt, column: c_int) ?u128 {
            if (c.sqlite3_column_type(stmt, column) != c.SQLITE_BLOB) return null;
            if (c.sqlite3_column_bytes(stmt, column) != 16) return null;
            const bytes: [*]const u8 = @ptrCast(c.sqlite3_column_blob(stmt, column) orelse
                return null);
            return std.mem.bytesToValue(u128, bytes[0..16]);
        }

        /// Nothing of the transaction is in the database: no table it
        /// wrote is marked, and the log's marker is where it was.
        pub fn rollback(self: *Storage) void {
            if (self.log_marker_op_before) |op| {
                assert(op < self.log_marker_op);
                self.log_marker_op = op;
                self.log_marker_op_before = null;
            }
            if (self.raw_rolled_back) {
                // A failed write's ROLLBACK conflict clause ended the
                // transaction already: a ROLLBACK now would fail, as
                // there is none to end. Nothing of it remains.
                assert(!self.in_transaction());
                self.raw_rolled_back = false;
            } else {
                assert(self.in_transaction());
                exec(self.db, "ROLLBACK;");
            }
            _ = self.tables_written_take();
        }

        /// Finalize every statement of both caches, and forget their
        /// sets: each is prepared again at its next use.
        fn statements_finalize(self: *Storage) void {
            self.reads_release();
            for (&self.stmt_cache, &self.stmt_sets) |*slot, *sets| {
                if (slot.*) |cached| {
                    _ = c.sqlite3_finalize(cached);
                    slot.* = null;
                }
                sets.* = .{};
            }
            self.statements.finalize_all();
        }

        pub fn deinit(self: *Storage) void {
            if (self.files) |*files| files.deinit();
            self.files = null;
            self.statements_finalize();
            if (self.is_ready) _ = c.sqlite3_finalize(self.data_version_stmt);
            if (self.is_ready) _ = c.sqlite3_finalize(self.reads_hold_stmt);
            if (self.log_marker_stmt) |stmt| {
                _ = c.sqlite3_finalize(stmt);
                self.log_marker_stmt = null;
            }
            if (self.is_ready) {
                _ = c.sqlite3_finalize(self.revoke_upsert_stmt);
                _ = c.sqlite3_finalize(self.revoke_prune_stmt);
                _ = c.sqlite3_finalize(self.revoked_read_stmt);
                // Null is nothing to finalize.
                _ = c.sqlite3_finalize(self.pack_claim_stmt);
                _ = c.sqlite3_finalize(self.pack_claimed_stmt);
                _ = c.sqlite3_finalize(self.pack_hour_begin_stmt);
                _ = c.sqlite3_finalize(self.pack_hour_next_stmt);
                _ = c.sqlite3_finalize(self.pack_hour_looked_stmt);
                _ = c.sqlite3_finalize(self.pack_hour_end_stmt);
                storage_packs.finalize(self);
            }

            // Closing with a statement still open is refused, and the
            // connection would stay open with its file: every
            // statement is one of the two caches' or was finalized by
            // whoever prepared it.
            const closed = c.sqlite3_close(self.db);
            assert(closed == c.SQLITE_OK);
        }

        // --- Typed SQL interface ---
        //
        // The production-path API. Handlers call db.query() / db.execute()
        // with raw SQL and typed params. This is the boundary we own and test:
        //
        // 1. Params are bound, never interpolated (injection is structurally
        //    impossible — there is no string concatenation path).
        // 2. Zig types map correctly to SQLite bind/column calls.
        // 3. Column count matches struct field count (assert_column_count).
        // 4. Statement lifecycle is correct (prepare, bind, step, finalize).
        //
        // We do NOT test that SQLite executes SQL correctly — it has its own
        // fuzz suite (billions of test cases, 100% branch coverage). Our
        // round-trip tests verify the translation boundary, not the database.
        //
        // Statements are prepared per-call (not cached). Caching can be added
        // later as an optimization without changing the interface.

        /// Query a single row, mapped to struct T. Returns null if not found,
        /// and when the read failed, which the server finds and fails the
        /// request for (`native_read_failed`). Prepare failure is an assert — the
        /// SQL is comptime, so if it doesn't prepare, the schema and code disagree.
        pub fn query(
            self: *Storage,
            comptime T: type,
            comptime sql_str: [*:0]const u8,
            args: anytype,
        ) ?T {
            if (!self.native_read_admit(sql_str, args)) return null;
            self.reads_hold_begin();
            const stmt = self.prepare_and_bind(sql_str, args);
            defer self.run_end();
            // Stopped at its row: reset as the call ends, or its read
            // transaction stays open (`query_raw`). The row is copied
            // out by then.
            defer _ = c.sqlite3_reset(stmt);

            assert(c.sqlite3_stmt_readonly(stmt) != 0);

            switch (step_native(stmt)) {
                .row => {},
                .done => return null,
                .busy, .err, .corruption => {
                    self.native_read_fail(sql_str);
                    return null;
                },
                .refused => unreachable, // `step_native` stops the server.
            }
            const mapping = build_column_mapping(T, stmt);
            return read_row_mapped(T, stmt, mapping);
        }

        /// Query multiple rows into a bounded array. Returns null when the
        /// read failed, as `query` does: never the rows before the failure,
        /// which are not the answer.
        /// Column→field name mapping is built once on the first row, then reused
        /// for all subsequent rows — no per-row string comparisons.
        pub fn query_all(
            self: *Storage,
            comptime T: type,
            comptime max: usize,
            comptime sql_str: [*:0]const u8,
            args: anytype,
        ) ?BoundedListType(
            T,
            max,
        ) {
            comptime {
                const sql: []const u8 = std.mem.span(sql_str);
                var upper: [sql.len]u8 = undefined;
                for (sql, 0..) |ch, i| {
                    upper[i] = std.ascii.toUpper(ch);
                }
                if (std.mem.indexOf(u8, &upper, "LIMIT") == null) {
                    @compileError(
                        "query_all requires LIMIT in SQL — " ++
                            "unbounded SELECT is not allowed: " ++ sql,
                    );
                }
            }
            if (!self.native_read_admit(sql_str, args)) return null;
            self.reads_hold_begin();
            const stmt = self.prepare_and_bind(sql_str, args);
            defer self.run_end();

            assert(c.sqlite3_stmt_readonly(stmt) != 0);

            var result = BoundedListType(T, max){};
            var mapping_built = false;
            var mapping: ColumnMappingType(T) = undefined;
            var step = step_native(stmt);
            while (step == .row) : (step = step_native(stmt)) {
                if (!mapping_built) {
                    mapping = build_column_mapping(T, stmt);
                    mapping_built = true;
                }
                assert(result.len < max);
                // Write directly into the bounded list's slot — no stack
                // temporary, no value-copy. TB analog: scan_lookup.zig:189
                // (`object_buffer[i] = object.*`).
                read_row_mapped_into(T, stmt, mapping, &result.items[result.len]);
                result.len += 1;
            }
            if (step != .done) {
                self.native_read_fail(sql_str);
                // As a write that failed (`execute`).
                _ = c.sqlite3_reset(stmt);
                return null;
            }
            return result;
        }

        /// The SQL of the read of a Zig handler that failed since this was
        /// last called, and `raw_error` with it: null when none did.
        pub fn native_read_failed_take(self: *Storage) ?[]const u8 {
            defer self.native_read_failed = null;

            return self.native_read_failed;
        }

        /// A read just failed in a step: why is kept now, as the code and
        /// the message are the step's until the next call on the connection.
        fn native_read_fail(self: *Storage, sql_str: [*:0]const u8) void {
            // The first is said: the next were run on what it gave.
            if (self.native_read_failed != null) return;
            self.raw_failed_sqlite("query: step failed");
            self.native_read_failed = std.mem.span(sql_str);
        }

        /// Whether a read's values can be given to SQLite. One that cannot
        /// is not run, and has failed.
        fn native_read_admit(self: *Storage, sql_str: [*:0]const u8, args: anytype) bool {
            const number = whole_past(args) orelse return true;
            if (self.native_read_failed != null) return false;
            self.whole_past_say(args, number);
            self.native_read_failed = std.mem.span(sql_str);
            return false;
        }

        /// The first value, from 1, that is a whole number past the
        /// greatest SQLite holds (2^63 - 1): a `u64` can be one.
        fn whole_past(args: anytype) ?u8 {
            inline for (@typeInfo(@TypeOf(args)).@"struct".fields, 1..) |field, number| {
                if (whole_as_u64(@field(args, field.name))) |whole| {
                    if (whole > std.math.maxInt(i64)) return number;
                }
            }
            return null;
        }

        /// A value whose type holds more than SQLite's integers do.
        inline fn whole_as_u64(value: anytype) ?u64 {
            const info = @typeInfo(@TypeOf(value));
            if (info != .int or info.int.bits > 64) return null;
            if (std.math.maxInt(@TypeOf(value)) <= std.math.maxInt(i64)) return null;
            return value;
        }

        fn whole_past_say(self: *Storage, args: anytype, number: u8) void {
            inline for (@typeInfo(@TypeOf(args)).@"struct".fields, 1..) |field, place| {
                if (whole_as_u64(@field(args, field.name))) |whole| {
                    if (place == number) self.raw_failed(.limit, "bind: whole number", "value " ++
                        "{d} is {d}, past the greatest whole number SQLite holds", .{
                        number, whole,
                    });
                }
            }
        }

        /// Execute a SQL statement (INSERT, UPDATE, DELETE). Returns false on
        /// step error (busy/constraint). Prepare failure is an assert.
        pub fn execute(self: *Storage, comptime sql_str: [*:0]const u8, args: anytype) bool {
            // Outside a transaction it is one by itself (`begin`).
            self.reads_release();
            const stmt = self.prepare_and_bind(sql_str, args);
            defer self.run_end();

            assert(c.sqlite3_stmt_readonly(stmt) == 0);
            if (step_native(stmt) == .done) return true;
            // Now, and not at its next use: one that met a lock is not
            // over, and would hold the connection to the rows of this
            // moment. The lock would never be seen free
            // (`write_lock_free`). What SQLite says of it stays said.
            _ = c.sqlite3_reset(stmt);
            return false;
        }

        // =================================================================
        // Raw query — sidecar path. Reads SQLite results into binary row
        // format without knowing domain types. Runtime SQL (validated by
        // scanner at build time, but untrusted at the wire level).
        //
        // Every way one fails is said by `raw_failed`: kept for the caller,
        // which knows the request or the worker it was run for and says it
        // with its reference, and a mark for the tests.
        // =================================================================

        /// Execute a runtime SQL query and write results into the binary
        /// row format. Returns the used portion of buf, or null when
        /// the query failed: bad SQL, prepare failure, step error, or
        /// rows the row format or `out_buf` cannot hold whole (more
        /// than `protocol.columns_max` columns, a column's name over
        /// `protocol.column_name_max`, a value over
        /// `protocol.cell_value_max`, rows past the end of `out_buf`).
        /// Never a part of the rows: a cut value, or a row set without
        /// its last rows, would reach a handler as the answer.
        ///
        /// SQL is `[]const u8` (length-prefixed from wire), not null-terminated.
        /// `mode`: `.query` is for one row, or none: a second row fails
        /// the query (`protocol.SqlFault.several_rows`); `.query_all`
        /// takes every row.
        /// `params_buf`: binary params from the sidecar wire format.
        /// `params_count`: number of params in params_buf.
        ///
        /// Each value carries its own type (SQLite's types belong to
        /// values, not columns); a column carries only its name.
        pub fn query_raw(
            self: *Storage,
            sql: []const u8,
            params_buf: []const u8,
            params_count: u8,
            mode: proto.QueryMode,
            out_buf: []u8,
        ) ?[]const u8 {
            return self.query_raw_by(.handler, sql, params_buf, params_count, mode, out_buf);
        }

        /// `query_raw` for SQL that is no handler's: a worker's
        /// `db.query`, or the one a person gives `wal-replay`. It may
        /// read the clock and draw randomness (`authorizer.By.worker`).
        pub fn query_raw_worker(
            self: *Storage,
            sql: []const u8,
            params_buf: []const u8,
            params_count: u8,
            mode: proto.QueryMode,
            out_buf: []u8,
        ) ?[]const u8 {
            return self.query_raw_by(.worker, sql, params_buf, params_count, mode, out_buf);
        }

        fn query_raw_by(
            self: *Storage,
            by: authorizer.By,
            sql: []const u8,
            params_buf: []const u8,
            params_count: u8,
            mode: proto.QueryMode,
            out_buf: []u8,
        ) ?[]const u8 {
            assert(by != .script);
            self.raw_refused = null;
            self.reads_hold_begin();
            const statement = self.raw_begin(sql, by) orelse {
                self.raw_refused = authorizer.refused();
                return null;
            };
            // Whatever it returns: a statement stopped at a row (`.query`
            // takes one, a failure stops anywhere) holds its read
            // transaction open until reset, and with it the connection's
            // snapshot, past every `reads_release`: `PRAGMA data_version`
            // then never changes, so a commit from outside is never seen
            // (`changes_check`), and no checkpoint passes it. The rows are
            // copied out by then. Pair: `reads_release` asserts that no
            // read transaction is left.
            defer self.statements.end(statement);

            const real_stmt = statement.stmt;
            // Belt-and-suspenders: scanner validates SELECT at build time,
            // runtime validates here. Catches sidecar bugs.
            if (c.sqlite3_stmt_readonly(real_stmt) == 0) {
                self.raw_failed(.sql, "query_raw", "statement is not read-only: it writes", .{});
                return null;
            }

            if (!self.bind_raw_params(real_stmt, params_buf, params_count)) return null;
            // Before a step: a statement that reads and has no column is
            // no query (BEGIN, COMMIT), and is not to run.
            if (c.sqlite3_column_count(real_stmt) == 0) {
                self.raw_failed(.sql, "query_raw", "the statement returns no columns", .{});
                return null;
            }
            self.statements.given_assert();
            self.run_begin(&statement.sets, by);
            defer self.run_end();

            // Its columns after its first step: when the tables changed
            // since it was prepared, SQLite prepares it again in that
            // step, and `SELECT *` has the new ones.
            const step_first = step_result(real_stmt);
            var columns: [proto.columns_max]proto.Column = undefined;
            const col_count = self.query_raw_columns(real_stmt, &columns) orelse return null;

            // Write header + placeholder row count.
            // A header that does not fit leaves no room for the count.
            const row_count_pos =
                proto.write_row_set_header(out_buf, columns[0..col_count]) orelse out_buf.len;
            var pos = proto.write_row_count(out_buf, row_count_pos, 0) orelse {
                self.raw_failed(.limit, "query_raw", "rows do not fit in {d} bytes: the " ++
                    "columns alone", .{out_buf.len});
                return null;
            };

            const row_count = self.query_raw_rows(
                real_stmt,
                step_first,
                columns[0..col_count],
                mode,
                out_buf,
                &pos,
            ) orelse return null;

            // Backfill row count.
            std.mem.writeInt(u32, out_buf[row_count_pos..][0..4], row_count, .big);
            return out_buf[0..pos];
        }

        /// The statement's columns, by name, into `columns`, and their
        /// count; null, with the reason kept, when the row format cannot
        /// carry them: more than `protocol.columns_max`, or a name over
        /// `protocol.column_name_max`. The SQL is the sidecar's: both
        /// are what it asked for, checked, never asserted
        /// (`write_row_set_header` asserts them, behind this).
        fn query_raw_columns(
            self: *Storage,
            stmt: *c.sqlite3_stmt,
            columns: *[proto.columns_max]proto.Column,
        ) ?u16 {
            const col_count_raw = c.sqlite3_column_count(stmt);
            // Pair: `query_raw_by` stepped no statement without one, and
            // the same text prepared again is a query again.
            assert(col_count_raw > 0);
            if (col_count_raw > proto.columns_max) {
                self.raw_failed(.limit, "query_raw", "{d} columns, the limit is {d}", .{
                    col_count_raw,
                    proto.columns_max,
                });
                return null;
            }
            const col_count: u16 = @intCast(col_count_raw);
            for (columns[0..col_count], 0..) |*column, i| {
                const name_ptr = c.sqlite3_column_name(stmt, @intCast(i));
                if (name_ptr == null) {
                    // Only when SQLite has no memory for the name.
                    self.raw_failed(.database, "query_raw", "column {d} has no name", .{i});
                    return null;
                }
                const name = std.mem.sliceTo(name_ptr, 0);
                if (name.len > proto.column_name_max) {
                    self.raw_failed(.limit, "query_raw", "a column's name of {d} bytes, the " ++
                        "limit is {d}: \"{s}...\"", .{
                        name.len,
                        proto.column_name_max,
                        name[0..32],
                    });
                    return null;
                }
                column.* = .{ .name = name };
            }
            assert(col_count >= 1);
            assert(col_count <= proto.columns_max);
            return col_count;
        }

        /// Write each row's values at `pos`, stepping the statement after
        /// its first step, which was taken (`step_first`):
        /// the number of rows, or null, with the reason kept, when a step
        /// fails, a value is over `protocol.cell_value_max`, or a value
        /// does not fit `out_buf`. `query` is for one row: the statement
        /// is stepped once more after it, and a second row fails the
        /// query, since keeping the first of several would hide a
        /// question that has more than one answer. The SQL is run as
        /// written, no limit added to it.
        /// `query_all` takes every row the statement yields: the buffer
        /// is the bound (each row writes at least one byte), and how
        /// many rows a list holds is the query's own LIMIT, not a
        /// number the framework picks.
        fn query_raw_rows(
            self: *Storage,
            stmt: *c.sqlite3_stmt,
            step_first: StepResult,
            columns: []const proto.Column,
            mode: proto.QueryMode,
            out_buf: []u8,
            pos: *usize,
        ) ?u32 {
            assert(columns.len >= 1);
            assert(pos.* <= out_buf.len);
            var row_count: u32 = 0;
            var step = step_first;
            while (row_count < std.math.maxInt(u32)) : (step = step_result(stmt)) {
                switch (step) {
                    .row => if (mode == .query and row_count == 1) {
                        self.raw_failed(.several_rows, "query_raw", "a query for one row, " ++
                            "found a second (read a list with the query for all rows)", .{});
                        return null;
                    },
                    .done => break,
                    // Its rows are made of a clock that told no time.
                    .refused => |effect| {
                        self.raw_refused = effect;
                        self.raw_failed(.sql, "query_raw: refused", "{s}", .{effect.words()});
                        return null;
                    },
                    // Not the end of the rows: the rows so far are
                    // not the query's answer.
                    .busy, .err, .corruption => {
                        self.raw_failed_sqlite("query_raw: step failed");
                        return null;
                    },
                }
                for (columns, 0..) |column, i| {
                    const ci: c_int = @intCast(i);
                    const value = read_sqlite_value(stmt, ci, c.sqlite3_column_type(stmt, ci));
                    pos.* = self.query_raw_value(out_buf, pos.*, column, value) orelse return null;
                }
                row_count += 1;
            }
            if (mode == .query) assert(row_count <= 1);
            return row_count;
        }

        /// Write one value read from the database at `pos`: the
        /// position after it, or null, with the reason kept, when it is over
        /// `protocol.cell_value_max` (the query fails: a value is never
        /// cut) or does not fit `out_buf`.
        fn query_raw_value(
            self: *Storage,
            out_buf: []u8,
            pos: usize,
            column: proto.Column,
            value: proto.Value,
        ) ?usize {
            const size: usize = switch (value) {
                .integer, .float => 1 + 8,
                .text, .blob => |bytes| blk: {
                    if (bytes.len > proto.cell_value_max) {
                        // The name is last: cut, the sizes are still there.
                        self.raw_failed(.limit, "query_raw", "a value of {d} bytes, the limit " ++
                            "is {d}: column \"{s}\"", .{
                            bytes.len,
                            proto.cell_value_max,
                            column.name,
                        });
                        return null;
                    }
                    break :blk 1 + 2 + bytes.len;
                },
                .null => 1,
            };
            const end = proto.write_value(out_buf, pos, value) orelse {
                self.raw_failed(.limit, "query_raw", "rows do not fit in {d} bytes: {d} at " ++
                    "least", .{
                    out_buf.len,
                    pos + size,
                });
                return null;
            };
            assert(end == pos + size);
            return end;
        }

        /// Execute a runtime SQL write statement with binary params.
        /// Returns true on success, false on error.
        pub fn execute_raw(
            self: *Storage,
            sql: []const u8,
            params_buf: []const u8,
            params_count: u8,
        ) bool {
            assert(!self.raw_rolled_back);
            const in_transaction_before = self.in_transaction();
            // Outside a transaction it is one by itself (`begin`).
            self.reads_release();
            const statement = self.raw_begin(sql, .handler) orelse return false;
            // However it ends: a write stopped by a constraint, or at a
            // row, would hold the transaction open.
            defer self.statements.end(statement);

            const real_stmt = statement.stmt;
            // Belt-and-suspenders: scanner validates write-only at build time.
            if (c.sqlite3_stmt_readonly(real_stmt) != 0) {
                self.raw_failed(.sql, "execute_raw", "statement is read-only: it writes " ++
                    "nothing", .{});
                return false;
            }

            if (!self.bind_raw_params(real_stmt, params_buf, params_count)) return false;
            self.statements.given_assert();
            self.run_begin(&statement.sets, .handler);
            defer self.run_end();

            const result = step_result(real_stmt);
            switch (result) {
                .done => return true,
                .row => {
                    self.raw_failed(.sql, "execute_raw", "the statement returned rows", .{});
                    return false;
                },
                .refused, .busy, .err, .corruption => {
                    // Kept now: the code and the message are the step's
                    // until the next call on the connection.
                    switch (result) {
                        .refused => |effect| self.raw_failed(
                            .sql,
                            "execute_raw: refused",
                            "{s}",
                            .{effect.words()},
                        ),
                        else => self.raw_failed_sqlite("execute_raw: step failed"),
                    }
                    // A statement refused may have written, with no time in
                    // the place of the time: the transaction is the
                    // caller's to roll back, and outside one it is too late.
                    if (result == .refused) assert(in_transaction_before);
                    if (in_transaction_before and !self.in_transaction()) {
                        self.raw_rolled_back = true;
                    }
                    return false;
                },
            }
        }

        /// The most bytes of the reason kept for a statement that
        /// failed: a constraint's is its kind and name ("CHECK
        /// constraint failed: " and the name, or the table and column
        /// of a UNIQUE one), well under this. A longer one is cut.
        const raw_error_max = 256;

        /// Keep why a statement failed, for its caller to say with what it
        /// was run for. `site` is where in the storage, for the marks of
        /// the tests and the debug log, and no part of the reason.
        fn raw_failed(
            self: *Storage,
            fault: proto.SqlFault,
            comptime site: []const u8,
            comptime reason: []const u8,
            args: anytype,
        ) void {
            log.mark.debug(site ++ ": " ++ reason, args);
            var stream = std.io.fixedBufferStream(&self.raw_error_buf);
            // A full buffer cuts the reason: the rest is not written.
            stream.writer().print(reason, args) catch {};
            self.raw_error_len = @intCast(stream.pos);
            self.raw_fault = fault;
            self.raw_disk = null;
            assert(self.raw_error_len > 0);
        }

        /// As `raw_failed`, for a call SQLite refused: its own code and
        /// its own words, read before anything else is asked of the
        /// connection.
        fn raw_failed_sqlite(self: *Storage, comptime site: []const u8) void {
            assert(c.sqlite3_errcode(self.db) != c.SQLITE_OK);
            const fault = sqlite.sql_fault_of(self.db);
            self.raw_failed(fault, site, "{s}", .{c.sqlite3_errmsg(self.db)});
            // After it: whatever the framework itself says has none.
            self.raw_disk = sqlite.fault_of(self.db);
        }

        /// Why the last statement that failed did (`raw_fault` says which
        /// kind): SQLite's words or the framework's.
        pub fn raw_error(self: *const Storage) []const u8 {
            assert(self.raw_error_len > 0);
            assert(self.raw_error_len <= raw_error_max);
            return self.raw_error_buf[0..self.raw_error_len];
        }

        /// The last handler write that failed, as `WriteView.execute_raw`
        /// put it: what SQLite said, which write, and its SQL. At most
        /// `protocol.failure_text_max` bytes, the failure text a record
        /// keeps.
        pub fn write_failure(self: *const Storage) []const u8 {
            assert(self.write_failure_len > 0);
            assert(self.write_failure_len <= proto.failure_text_max);
            return self.write_failure_buf[0..self.write_failure_len];
        }

        /// Set `write_failure` for a save that was not tried, or to say
        /// more than SQLite does of one that was.
        pub fn write_failure_say(self: *Storage, comptime words: []const u8, args: anytype) void {
            var stream = std.io.fixedBufferStream(&self.write_failure_buf);
            // A full buffer cuts the text: the rest is not written.
            stream.writer().print(words, args) catch {};
            self.write_failure_len = @intCast(stream.pos);
            assert(self.write_failure_len > 0);
        }

        /// Set `write_failure` for write `write_number` (from 1), whose
        /// `execute_raw` just failed: the reason first, so that a cut
        /// never loses it, then the write and its SQL. Its parameters
        /// are left out: they are the request's data.
        fn write_failure_set(self: *Storage, write_number: u32, sql: []const u8) void {
            assert(write_number > 0);
            assert(self.raw_error_len > 0);
            var stream = std.io.fixedBufferStream(&self.write_failure_buf);
            // A full buffer cuts the text: the rest is not written.
            stream.writer().print("{s}, in write {d}: {s}", .{
                self.raw_error(),
                write_number,
                sql,
            }) catch {};
            self.write_failure_len = @intCast(stream.pos);
            assert(self.write_failure_len > 0);
        }

        /// Say where the write is written that `write_failure` is of, at
        /// its end. A long SQL is cut before it, and the place never.
        pub fn write_failure_place_set(self: *Storage, place: []const u8) void {
            assert(place.len > 0);
            var buffer: [proto.failure_text_max]u8 = undefined;
            const failure: proto.Failure = .{
                .class = .threw, // Of no matter to the words.
                .place = place,
                .text = self.write_failure(),
            };
            const said = failure.said(&buffer);
            stdx.copy_disjoint(.inexact, u8, &self.write_failure_buf, said);
            self.write_failure_len = @intCast(said.len);
        }

        /// Prepare a runtime SQL statement. Returns null on failure:
        /// SQL SQLite refuses, or SQL that holds no statement.
        /// SQL is []const u8 (length-prefixed from wire), not null-terminated.
        ///
        /// Its length is asserted, not checked: every caller is behind a
        /// check of it (`protocol.sql_max` says where). What is in the
        /// text is the sidecar's, so it is checked, never asserted.
        fn prepare_raw(
            self: *Storage,
            sql: []const u8,
            sets: *TableSets,
            by: authorizer.By,
        ) ?*c.sqlite3_stmt {
            assert(sql.len > 0);
            assert(sql.len <= proto.sql_max);
            var stmt: ?*c.sqlite3_stmt = null;
            // Pair: the framework's own statements never come this way.
            assert(!framework_statement);
            var rest: [*c]const u8 = null;
            const size: c_int = @intCast(sql.len);
            const rc = self.prepare_captured(sql.ptr, size, &stmt, &rest, sets, by);
            if (rc != c.SQLITE_OK) {
                if (stmt) |s| _ = c.sqlite3_finalize(s);
                if (authorizer.refused()) |effect| {
                    self.raw_failed(.sql, "prepare_raw: refused", "{s}", .{effect.words()});
                    return null;
                }
                if (rc == c.SQLITE_AUTH) {
                    // Nothing is cached: the caller has no statement.
                    self.raw_failed(.sql, "prepare_raw: refused", "the SQL makes, changes or " ++
                        "drops a table (a migration does), names one of the framework's own " ++
                        "(" ++ reserved_prefix ++ "), attaches a database, or runs a PRAGMA: " ++
                        "{s}", .{c.sqlite3_errmsg(self.db)});
                    return null;
                }
                self.raw_failed_sqlite("prepare_raw: failed");
                return null;
            }
            // Text of only spaces, comments or semicolons is SQL SQLite
            // takes, and prepares no statement from: OK with null.
            const first = stmt orelse {
                self.raw_failed(.sql, "prepare_raw", "the SQL holds no statement", .{});
                return null;
            };
            const first_size = @intFromPtr(rest) - @intFromPtr(sql.ptr);
            assert(first_size > 0);
            assert(first_size <= sql.len);
            if (statement_cache.text_goes_on(sql[first_size..])) {
                _ = c.sqlite3_finalize(first);
                self.raw_failed(.sql, "prepare_raw: goes on", "one call is one statement, and " ++
                    "this SQL goes on after its first, which would never run", .{});
                return null;
            }
            return first;
        }

        /// The statement of this SQL, found or prepared, its run begun:
        /// the caller ends it, however it goes (`statements.end`). Null
        /// when it cannot be prepared: `prepare_raw` just said why.
        fn raw_begin(
            self: *Storage,
            sql: []const u8,
            by: authorizer.By,
        ) ?*statement_cache.Statement {
            assert(sql.len > 0);
            assert(sql.len <= proto.sql_max);
            const text = statement_cache.text_trimmed(sql);
            if (self.statements.begin(text, by)) |statement| return statement;

            var sets: TableSets = .{};
            const stmt = self.prepare_raw(text, &sets, by) orelse return null;
            return self.statements.begin_prepared(text, by, stmt, sets);
        }

        /// The parameters the statement's SQL names, or null, with the
        /// reason kept, when that is more than `protocol.parameters_max`:
        /// SQLite counts up to the highest placeholder (`?300` is 300),
        /// which the wire's one byte could not send. Checked before the
        /// count is narrowed to that byte.
        fn placeholder_count(self: *Storage, stmt: *c.sqlite3_stmt) ?u8 {
            const count = c.sqlite3_bind_parameter_count(stmt);
            assert(count >= 0);
            if (count > proto.parameters_max) {
                self.raw_failed(.limit, "bind_raw_params", "the SQL names {d} parameters, " ++
                    "the limit is {d}", .{ count, proto.parameters_max });
                return null;
            }
            return @intCast(count);
        }

        /// Bind parameters from the binary wire format to a prepared statement.
        /// Validates param count against SQL placeholder count (pair assertion).
        fn bind_raw_params(
            self: *Storage,
            stmt: *c.sqlite3_stmt,
            params_buf: []const u8,
            params_count: u8,
        ) bool {
            // Pair: param count from wire must match SQL placeholder count.
            const sql_param_count = self.placeholder_count(stmt) orelse return false;
            if (params_count != sql_param_count) {
                self.raw_failed(.sql, "bind_raw_params: count mismatch", "the SQL has {d} " ++
                    "placeholders and was given {d} parameters", .{
                    sql_param_count,
                    params_count,
                });
                return false;
            }
            if (self.bind_raw_values(stmt, params_buf, params_count)) return true;
            self.raw_failed(.sql, "bind_raw_params", "its parameters cannot be read", .{});
            return false;
        }

        /// The values of `bind_raw_params`; false when the bytes are not
        /// `params_count` whole ones. The cache is told of each, which it
        /// clears or leaves when the run ends (`StatementCache.end`).
        fn bind_raw_values(
            self: *Storage,
            stmt: *c.sqlite3_stmt,
            params_buf: []const u8,
            params_count: u8,
        ) bool {
            assert(self.statements.running.?.stmt == stmt);
            var buf_pos: usize = 0;
            for (0..params_count) |i| {
                const col: c_int = @intCast(i + 1);
                if (buf_pos >= params_buf.len) return false;
                const tag_byte = params_buf[buf_pos];
                buf_pos += 1;
                const tag = std.meta.intToEnum(proto.TypeTag, tag_byte) catch return false;

                switch (tag) {
                    .integer => {
                        if (buf_pos + 8 > params_buf.len) return false;
                        const val = std.mem.readInt(i64, params_buf[buf_pos..][0..8], .little);
                        buf_pos += 8;
                        bind_ok(c.sqlite3_bind_int64(stmt, col, val));
                    },
                    .float => {
                        if (buf_pos + 8 > params_buf.len) return false;
                        const bits = std.mem.readInt(u64, params_buf[buf_pos..][0..8], .little);
                        const val: f64 = @bitCast(bits);
                        buf_pos += 8;
                        bind_ok(c.sqlite3_bind_double(stmt, col, val));
                    },
                    .text => {
                        if (buf_pos + 2 > params_buf.len) return false;
                        const len = std.mem.readInt(u16, params_buf[buf_pos..][0..2], .big);
                        buf_pos += 2;
                        if (buf_pos + len > params_buf.len) return false;
                        const val = params_buf[buf_pos..][0..len];
                        buf_pos += len;
                        bind_ok(c.sqlite3_bind_text_transient(stmt, col, val.ptr, @intCast(len)));
                    },
                    .blob => {
                        if (buf_pos + 2 > params_buf.len) return false;
                        const len = std.mem.readInt(u16, params_buf[buf_pos..][0..2], .big);
                        buf_pos += 2;
                        if (buf_pos + len > params_buf.len) return false;
                        const val = params_buf[buf_pos..][0..len];
                        buf_pos += len;
                        bind_ok(c.sqlite3_bind_blob_transient(stmt, col, val.ptr, @intCast(len)));
                    },
                    .null => {
                        bind_ok(c.sqlite3_bind_null(stmt, col));
                    },
                }
                self.statements.bound(tag);
            }
            return true;
        }

        /// Read a single SQLite column value as a protocol Value.
        fn read_sqlite_value(stmt: *c.sqlite3_stmt, col: c_int, sqlite_type: c_int) proto.Value {
            return switch (sqlite_type) {
                c.SQLITE_INTEGER => .{ .integer = c.sqlite3_column_int64(stmt, col) },
                c.SQLITE_FLOAT => .{ .float = c.sqlite3_column_double(stmt, col) },
                c.SQLITE_TEXT => blk: {
                    const ptr = c.sqlite3_column_text(stmt, col);
                    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, col));
                    if (ptr == null) break :blk .{ .null = {} };
                    break :blk .{ .text = ptr[0..len] };
                },
                c.SQLITE_BLOB => blk: {
                    const ptr = c.sqlite3_column_blob(stmt, col);
                    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, col));
                    // A blob of no bytes has no pointer
                    // (sqlite3_column_blob): it is still a blob, not NULL.
                    if (len == 0) break :blk .{ .blob = &.{} };
                    const byte_ptr: [*]const u8 = @ptrCast(ptr.?);
                    break :blk .{ .blob = byte_ptr[0..len] };
                },
                c.SQLITE_NULL => .{ .null = {} },
                else => .{ .null = {} },
            };
        }

        /// Re-export framework's BoundedListType so existing callers of
        /// Storage.BoundedListType continue to work during migration.
        pub const BoundedListType = stdx.BoundedListType;

        /// Prepare, cache, and bind a SQL statement. The SQL string is comptime —
        /// each unique string gets prepared once and cached for the lifetime of
        /// the database connection. Subsequent calls reset and rebind.
        ///
        /// Measured impact: 37,099 → 54,960 req/s (+48%) at 128 connections.
        /// sqlite3_prepare_v2 was 22% of CPU (parsing the same SQL on every
        /// request). Caching eliminates this — reset+bind is ~100x cheaper.
        ///
        /// The statement's run begins here (`run_begin`); the caller
        /// ends it after its last step (`run_end`).
        fn prepare_and_bind(
            self: *Storage,
            comptime sql_str: [*:0]const u8,
            args: anytype,
        ) *c.sqlite3_stmt {
            const slot = comptime stmt_cache_slot(sql_str);
            const real_stmt = if (self.stmt_cache[slot]) |cached| blk: {
                // Cache hit — verify identity via sqlite3_sql(), then reset.
                // Pair assertion: prepare stores the SQL, cache hit verifies it
                // matches. Catches hash collisions — two different SQL strings
                // mapping to the same slot would fail this comparison.
                const cached_sql: [*:0]const u8 = @ptrCast(c.sqlite3_sql(cached));
                assert(std.mem.orderZ(u8, cached_sql, sql_str) == .eq);
                // Pair assertion: param count still matches (same SQL, same params).
                const sql_param_count: usize = @intCast(c.sqlite3_bind_parameter_count(cached));
                const args_count = @typeInfo(@TypeOf(args)).@"struct".fields.len;
                assert(sql_param_count == args_count);
                // A reset gives back the error of the statement's last
                // step when that step failed (a constraint, busy): the
                // step's caller was told then (`execute` returned
                // false). The statement is reset all the same.
                _ = c.sqlite3_reset(cached);
                // No sqlite3_clear_bindings — bind_params overwrites every
                // parameter (param count assertion guarantees it). Clearing
                // first would be redundant work.
                break :blk cached;
            } else blk: {
                // First call — prepare and cache.
                var stmt: ?*c.sqlite3_stmt = null;
                const sets = &self.stmt_sets[slot];
                var rest: [*c]const u8 = null;
                const rc = self.prepare_captured(sql_str, -1, &stmt, &rest, sets, .handler);
                if (authorizer.refused()) |effect| native_refused(effect, sql_str);
                // prepare failed — schema/code mismatch, or SQL naming a
                // table reserved for the framework (`authorize`), which
                // the build refuses first (`annotation_scanner`).
                assert(rc == c.SQLITE_OK);
                const s = stmt.?;
                // One call is one statement: the build says so first.
                if (statement_cache.text_goes_on(std.mem.span(rest))) {
                    std.debug.panic("storage: two statements in one call: {s}", .{sql_str});
                }
                // Pair: what SQLite says of the statement, and what it
                // told the authorizer. The SQL is the framework's
                // caller's own, trusted.
                if (c.sqlite3_stmt_readonly(s) != 0) assert(self.stmt_sets[slot].writes == 0);
                // Pair assertion: SQL placeholder count must match args tuple length.
                const sql_param_count: usize = @intCast(c.sqlite3_bind_parameter_count(s));
                const args_count = @typeInfo(@TypeOf(args)).@"struct".fields.len;
                assert(sql_param_count == args_count);
                self.stmt_cache[slot] = s;
                break :blk s;
            };

            // The caller steps it, then ends the run (`run_end`).
            self.run_begin(&self.stmt_sets[slot], .handler);
            bind_params(real_stmt, args);
            return real_stmt;
        }

        /// Column-to-field mapping array. Built once per query from column
        /// names, then reused for every row. Avoids O(rows × fields) string
        /// comparisons in query_all.
        fn ColumnMappingType(comptime T: type) type {
            return [max_fields(T)]usize;
        }

        fn max_fields(comptime T: type) usize {
            return @typeInfo(T).@"struct".fields.len;
        }

        /// Build the column→field name mapping on the first row of a query.
        /// Asserts column count matches field count, and every column name
        /// matches exactly one struct field name. Called once per query, not
        /// per row.
        ///
        /// Column order in the SELECT does not need to match field declaration
        /// order. Use AS aliases when the column name differs from the field
        /// name (e.g., "SELECT active AS active FROM ...").
        ///
        /// This design exists because:
        /// - Position-based mapping silently corrupts data when columns are
        ///   reordered. Name-based matching crashes immediately.
        /// - Handlers define flat row types shaped by their query (not by the
        ///   wire format). The SQL and the struct are the contract — the
        ///   framework matches them. See docs/internal/decision-storage-ownership.md.
        /// - This is sidecar-language-agnostic: every language maps query
        ///   results to structs by column name. The Zig framework does the same.
        fn build_column_mapping(comptime T: type, stmt: *c.sqlite3_stmt) ColumnMappingType(T) {
            const fields = @typeInfo(T).@"struct".fields;
            const col_count: usize = @intCast(c.sqlite3_column_count(stmt));
            assert(col_count == fields.len); // SELECT column count != struct field count

            var mapping: ColumnMappingType(T) = undefined;
            for (0..col_count) |col_idx| {
                const col: c_int = @intCast(col_idx);
                const sql_name_ptr: [*c]const u8 = c.sqlite3_column_name(stmt, col);
                assert(sql_name_ptr != null);
                const sql_name = sql_name_ptr[0..std.mem.len(sql_name_ptr)];

                var matched = false;
                inline for (fields, 0..) |field, field_idx| {
                    if (std.mem.eql(u8, sql_name, field.name)) {
                        mapping[col_idx] = field_idx;
                        matched = true;
                    }
                }
                assert(matched); // SQL column has no matching struct field
            }

            // Pigeonhole: col_count == fields.len + every column matched a
            // unique field → every field is covered. No separate check needed.
            return mapping;
        }

        /// Read a single row using a precomputed column→field mapping.
        /// Returns by value — `query`'s callers (e.g.,
        /// `prefetched.product = storage.query(...)`) let the compiler apply
        /// NRVO, constructing T directly in the caller's slot. Switching this
        /// path to write-through-pointer measured 20% slower at native
        /// ReleaseFast point-read on 2026-05-05 — the explicit stack temp
        /// defeated NRVO. For struct-field destinations (the `query_all`
        /// hot path), use `read_row_mapped_into` instead.
        fn read_row_mapped(
            comptime T: type,
            stmt: *c.sqlite3_stmt,
            mapping: ColumnMappingType(T),
        ) T {
            // undefined, not zeroes — enum fields may not have a zero value.
            // build_column_mapping's pigeonhole check guarantees every field
            // is overwritten exactly once.
            var result: T = undefined;
            read_row_mapped_into(T, stmt, mapping, &result);
            return result;
        }

        /// Write a single row directly into a caller-owned slot — mirrors TB's
        /// `lsm/scan_lookup.zig:189` (`object_buffer[i] = object.*`). Used by
        /// `query_all` so each row goes straight into `result.items[i]` with
        /// no stack temporary; NRVO doesn't reach struct-field destinations,
        /// so the explicit destination pointer is the only way to avoid the
        /// per-row copy at the SQLite→bounded-list boundary.
        inline fn read_row_mapped_into(
            comptime T: type,
            stmt: *c.sqlite3_stmt,
            mapping: ColumnMappingType(T),
            dest: *T,
        ) void {
            const fields = @typeInfo(T).@"struct".fields;
            for (0..fields.len) |col_idx| {
                const col: c_int = @intCast(col_idx);
                const field_idx = mapping[col_idx];
                inline for (fields, 0..) |_, fi| {
                    if (fi == field_idx) {
                        @field(dest, fields[fi].name) = read_column(fields[fi].type, stmt, col);
                    }
                }
            }
        }

        /// Read a single column value, dispatching on Zig type.
        ///
        /// Pair assertions: each branch asserts the SQLite column type matches
        /// what bind_param would have written. bind_param writes u128 as BLOB,
        /// integers as INTEGER, text as TEXT. read_column asserts the storage
        /// type agrees — catches schema changes, wrong column order, or a
        /// bind_param/read_column type mismatch introduced by a code change.
        fn read_column(comptime T: type, stmt: *c.sqlite3_stmt, col: c_int) T {
            if (T == u128) {
                // Pair: bind_param writes u128 as 16-byte BLOB (big-endian).
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_BLOB);
                const blob_ptr = c.sqlite3_column_blob(stmt, col);
                assert(blob_ptr != null); // NULL UUID — query or schema bug
                assert(c.sqlite3_column_bytes(stmt, col) == 16);
                const blob: [*]const u8 = @ptrCast(blob_ptr);
                return std.mem.readInt(u128, blob[0..16], .big);
            } else if (T == []const u8) {
                @compileError(
                    "cannot read []const u8 — slice lifetime unclear. " ++
                        "Use a fixed [N]u8 field.",
                );
            } else if (T == bool) {
                // Pair: bind_param writes bool as INTEGER (0 or 1).
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_INTEGER);
                return c.sqlite3_column_int(stmt, col) != 0;
            } else if (T == i64) {
                // Pair: bind_param writes i64 as INTEGER.
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_INTEGER);
                return c.sqlite3_column_int64(stmt, col);
            } else if (@typeInfo(T) == .int) {
                // Pair: bind_param writes unsigned ints as INTEGER via int64.
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_INTEGER);
                const val = c.sqlite3_column_int64(stmt, col);
                // bind_param sent unsigned; negative means corruption or schema mismatch.
                assert(val >= 0);
                assert(val <= std.math.maxInt(T));
                return @intCast(val);
            } else if (@typeInfo(T) == .array and @typeInfo(T).array.child == u8) {
                // Pair: bind_param writes []const u8 / string literals as TEXT.
                // SQLite returns SQLITE_NULL for empty strings in some contexts,
                // so allow both TEXT and NULL here.
                const col_type = c.sqlite3_column_type(stmt, col);
                assert(col_type == c.SQLITE_TEXT or col_type == c.SQLITE_NULL);
                const ptr_raw = c.sqlite3_column_text(stmt, col);
                const raw_len: usize = @intCast(c.sqlite3_column_bytes(stmt, col));
                const field_max = @typeInfo(T).array.len;
                var arr: T = .{0} ** field_max;
                if (ptr_raw) |ptr| {
                    const p: [*]const u8 = @ptrCast(ptr);
                    if (raw_len > field_max) {
                        // Data exceeds field size — database was modified directly
                        // (sqlite3 CLI, migration script) bypassing domain validation.
                        // Truncate and warn instead of crashing the server.
                        // The handler's INSERT/UPDATE path validates lengths — this
                        // path only fires for externally corrupted data.
                        log.warn("column {d}: text length {d} exceeds field max {d}, truncating", .{
                            col, raw_len, field_max,
                        });
                        stdx.copy_disjoint(.exact, u8, arr[0..field_max], p[0..field_max]);
                    } else {
                        stdx.copy_disjoint(.exact, u8, arr[0..raw_len], p[0..raw_len]);
                    }
                }
                return arr;
            } else if (@typeInfo(T) == .@"enum") {
                // Pair: bind_param writes enums as INTEGER via their tag value.
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_INTEGER);
                const val = c.sqlite3_column_int64(stmt, col);
                assert(val >= 0);
                return @enumFromInt(@as(@typeInfo(T).@"enum".tag_type, @intCast(val)));
            } else if (@typeInfo(T) == .@"struct" and
                @typeInfo(T).@"struct".backing_integer != null)
            {
                // Pair: bind_param writes the backing integer as INTEGER.
                assert(c.sqlite3_column_type(stmt, col) == c.SQLITE_INTEGER);
                const BackingInt = @typeInfo(T).@"struct".backing_integer.?;
                const val = c.sqlite3_column_int64(stmt, col);
                assert(val >= 0);
                assert(val <= std.math.maxInt(BackingInt));
                return @bitCast(@as(BackingInt, @intCast(val)));
            } else {
                @compileError("unsupported column type: " ++ @typeName(T));
            }
        }

        /// Bind a tuple of parameters to a prepared statement.
        fn bind_params(stmt: *c.sqlite3_stmt, args: anytype) void {
            const fields = @typeInfo(@TypeOf(args)).@"struct".fields;
            inline for (fields, 0..) |field, i| {
                const col: c_int = @intCast(i + 1); // SQLite params are 1-indexed
                const val = @field(args, field.name);
                bind_param(stmt, col, val);
            }
        }

        fn bind_param(stmt: *c.sqlite3_stmt, col: c_int, val: anytype) void {
            const T = @TypeOf(val);

            // Coerce aligned slices to []const u8 — extern struct fields
            // produce slices like []align(16) const u8 which don't match
            // []const u8. The alignment is irrelevant for SQLite binding.
            if (comptime is_byte_slice(T)) {
                const slice: []const u8 = val;
                const rc = c.sqlite3_bind_text_transient(stmt, col, slice.ptr, @intCast(slice.len));
                assert(rc == c.SQLITE_OK);
                return;
            }

            // Note: []const u8 (unaligned) is handled by is_byte_slice above.
            // Only u128, string literals, and integer/bool types reach here.
            const rc = rc: {
                if (T == u128) {
                    var buf: [16]u8 = undefined;
                    std.mem.writeInt(u128, &buf, val, .big);
                    break :rc c.sqlite3_bind_blob_transient(stmt, col, &buf, 16);
                } else if (comptime is_string_literal(T)) {
                    const slice: []const u8 = val;
                    const len: c_int = @intCast(slice.len);
                    break :rc c.sqlite3_bind_text_transient(stmt, col, slice.ptr, len);
                } else if (T == bool) {
                    const bit: c_int = if (val) 1 else 0;
                    break :rc c.sqlite3_bind_int(stmt, col, bit);
                } else if (T == i64) {
                    break :rc c.sqlite3_bind_int64(stmt, col, val);
                } else if (@typeInfo(T) == .comptime_int) {
                    break :rc c.sqlite3_bind_int64(stmt, col, @intCast(val));
                } else if (@typeInfo(T) == .int) {
                    assert(@bitSizeOf(T) <= 64);
                    break :rc c.sqlite3_bind_int64(stmt, col, @intCast(val));
                } else {
                    @compileError("unsupported parameter type: " ++ @typeName(T));
                }
            };
            assert(rc == c.SQLITE_OK); // bind failed — type mismatch or invalid column index
        }

        fn is_string_literal(comptime T: type) bool {
            const info = @typeInfo(T);
            if (info != .pointer) return false;
            const child = info.pointer.child;
            const child_info = @typeInfo(child);
            if (child_info != .array) return false;
            return child_info.array.child == u8;
        }

        /// Matches any slice of u8 regardless of alignment or constness.
        /// Extern struct fields produce []align(N) const u8 when sliced —
        /// these are semantically []const u8 for binding purposes.
        fn is_byte_slice(comptime T: type) bool {
            const info = @typeInfo(T);
            if (info != .pointer) return false;
            if (info.pointer.size != .slice) return false;
            return info.pointer.child == u8;
        }

        /// A text parameter: a byte slice or a string literal.
        fn is_text(comptime T: type) bool {
            return is_byte_slice(T) or is_string_literal(T);
        }

        // Type universe note: read_column's @compileError catch-all already
        // guarantees that any unsupported field type in a query(T, ...) result
        // struct fails at the call site. No separate comptime type list needed.

        // --- Internal helpers ---

        const StepResult = union(enum) {
            row,
            done,
            busy,
            err,
            corruption,
            /// It asked for the clock or for randomness (`authorizer.
            /// refused`): whatever SQLite says of the step, a row or a
            /// constraint broken by the NULL it was given for the time,
            /// is not its answer.
            refused: authorizer.SideEffect,
        };

        /// Step a statement of the project's, between `run_begin` and
        /// `run_end`: every step of one is taken here.
        fn step_result(stmt: *c.sqlite3_stmt) StepResult {
            assert(authorizer.statement_by() != null);
            const rc = c.sqlite3_step(stmt);
            if (authorizer.refused()) |effect| return .{ .refused = effect };
            return switch (rc) {
                c.SQLITE_ROW => .row,
                c.SQLITE_DONE => .done,
                c.SQLITE_BUSY, c.SQLITE_LOCKED => .busy,
                c.SQLITE_CORRUPT, c.SQLITE_NOTADB => .corruption,
                c.SQLITE_CONSTRAINT => .err,
                c.SQLITE_FULL, c.SQLITE_IOERR => .err,
                else => .err,
            };
        }

        /// A step for a Zig handler. Its reads answer null for a row that
        /// is not there, and it has no way to be told that a query was
        /// refused, so the server stops, as it does for a write that
        /// fails (`WriteView.execute`), with nothing committed.
        fn step_native(stmt: *c.sqlite3_stmt) StepResult {
            const result = step_result(stmt);
            if (result == .refused) native_refused(result.refused, c.sqlite3_sql(stmt));
            return result;
        }

        fn native_refused(effect: authorizer.SideEffect, sql: [*:0]const u8) noreturn {
            std.debug.panic("storage: a handler's SQL was refused: {s}: {s}", .{
                effect.words(),
                sql,
            });
        }

        fn bind_ok(rc: c_int) void {
            assert(rc == c.SQLITE_OK);
        }

        fn exec(db: *c.sqlite3, stmt_sql: [*:0]const u8) void {
            assert(capture == null);
            const rc = c.sqlite3_exec(db, stmt_sql, null, null, null);
            if (rc == c.SQLITE_FULL) {
                @panic("the disk has no room left for the database, so the server stops. " ++
                    "Free space and start it again: what was answered as saved is saved");
            }
            if (rc != c.SQLITE_OK) {
                std.debug.panic("sqlite3_exec failed: {s}", .{c.sqlite3_errmsg(db)});
            }
        }
    };
}

// =====================================================================
// Tests
// =====================================================================

// The tests bring their own table. This file holds none, and it is
// compiled into the test binaries of more than one project.
const SqliteStorage = SqliteStorageType(migrations.test_schema(
    \\CREATE TABLE products (
    \\    id BLOB(16) PRIMARY KEY,
    \\    name TEXT NOT NULL,
    \\    description TEXT NOT NULL DEFAULT '',
    \\    price_cents INTEGER NOT NULL DEFAULT 0,
    \\    inventory INTEGER NOT NULL DEFAULT 0,
    \\    version INTEGER NOT NULL DEFAULT 1,
    \\    active INTEGER NOT NULL DEFAULT 1,
    \\    weight_grams INTEGER NOT NULL DEFAULT 0
    \\);
));

const ProductRow = struct {
    id: u128,
    name: [128]u8,
    price_cents: u32,
    inventory: u32,
    version: u32,
    active: bool,
};

test "query: round-trip insert and select" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const id: u128 = 0xaabbccdd11223344aabbccdd11223344;
    try std.testing.expect(s.execute(
        "INSERT INTO products (id, name, description, price_cents, inventory, version, active) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);",
        .{ id, @as(
            []const u8,
            "Test Widget",
        ), @as(
            []const u8,
            "",
        ), @as(
            u32,
            999,
        ), @as(
            u32,
            42,
        ), @as(
            u32,
            1,
        ), true },
    ));

    const row = s.query(
        ProductRow,
        "SELECT id, name, price_cents, inventory, version, active FROM products WHERE id = ?1;",
        .{id},
    ) orelse unreachable;

    try std.testing.expectEqual(id, row.id);
    try std.testing.expect(std.mem.startsWith(u8, &row.name, "Test Widget"));
    try std.testing.expectEqual(@as(u32, 999), row.price_cents);
    try std.testing.expectEqual(@as(u32, 42), row.inventory);
    try std.testing.expectEqual(@as(u32, 1), row.version);
    try std.testing.expect(row.active);
}

test "query: not found returns null" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const row = s.query(
        ProductRow,
        "SELECT id, name, price_cents, inventory, version, active FROM products WHERE id = ?1;",
        .{@as(u128, 0xdead)},
    );
    try std.testing.expect(row == null);
}

test "query_all: multiple rows" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    try std.testing.expect(s.execute("INSERT INTO products (id, name, description, price_cents, inventory, version, active) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);", .{ @as(u128, 1), @as([]const u8, "A"), @as([]const u8, ""), @as(u32, 100), @as(u32, 0), @as(u32, 1), true }));
    try std.testing.expect(s.execute("INSERT INTO products (id, name, description, price_cents, inventory, version, active) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);", .{ @as(u128, 2), @as([]const u8, "B"), @as([]const u8, ""), @as(u32, 200), @as(u32, 0), @as(u32, 1), true }));
    try std.testing.expect(s.execute("INSERT INTO products (id, name, description, price_cents, inventory, version, active) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);", .{ @as(u128, 3), @as([]const u8, "C"), @as([]const u8, ""), @as(u32, 300), @as(u32, 0), @as(u32, 1), true }));

    const PriceRow = struct { price_cents: u32 };
    const result = s.query_all(
        PriceRow,
        10,
        "SELECT price_cents FROM products ORDER BY price_cents LIMIT 10;",
        .{},
    ) orelse unreachable;

    try std.testing.expectEqual(@as(usize, 3), result.len);
    try std.testing.expectEqual(@as(u32, 100), result.items[0].price_cents);
    try std.testing.expectEqual(@as(u32, 200), result.items[1].price_cents);
    try std.testing.expectEqual(@as(u32, 300), result.items[2].price_cents);
}

test "query_all: empty result" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const PriceRow = struct { price_cents: u32 };
    const result = s.query_all(
        PriceRow,
        10,
        "SELECT price_cents FROM products LIMIT 10;",
        .{},
    ) orelse unreachable;

    try std.testing.expectEqual(@as(usize, 0), result.len);
}

// Note: invalid SQL now asserts (crashes) rather than returning false.
// Prepare failure means the schema and code disagree — that's a programming
// error, not a runtime condition. No test for it; the assert IS the test.

// --- Typed interface boundary tests ---
//
// These test the bind_param → SQLite → read_column translation for every
// supported type. The point is NOT to test SQLite — it's to verify that
// our type mapping round-trips correctly at the boundary.

test "typed: u128 round-trip edge values" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (id BLOB(16) NOT NULL);");

    const IdRow = struct { id: u128 };
    const edges = [_]u128{
        0,
        1,
        std.math.maxInt(u128),
        0x80000000000000000000000000000000,
        0xaabbccdd11223344aabbccdd11223344,
    };
    for (edges) |id| {
        try std.testing.expect(s.execute("DELETE FROM t;", .{}));
        try std.testing.expect(s.execute("INSERT INTO t (id) VALUES (?1);", .{id}));
        const row = s.query(IdRow, "SELECT id FROM t;", .{}) orelse unreachable;
        try std.testing.expectEqual(id, row.id);
    }
}

test "typed: bool round-trip" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (flag INTEGER NOT NULL);");
    const FlagRow = struct { flag: bool };

    try std.testing.expect(s.execute("INSERT INTO t (flag) VALUES (?1);", .{true}));
    try std.testing.expect(s.execute("INSERT INTO t (flag) VALUES (?1);", .{false}));

    const rows = s.query_all(
        FlagRow,
        10,
        "SELECT flag FROM t ORDER BY rowid LIMIT 10;",
        .{},
    ) orelse unreachable;
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expect(rows.items[0].flag == true);
    try std.testing.expect(rows.items[1].flag == false);
}

test "typed: packed struct round-trip" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (flags INTEGER NOT NULL);");
    const Flags = packed struct(u8) { active: bool, featured: bool, padding: u6 = 0 };
    const FlagsRow = struct { flags: Flags };

    const vals = [_]Flags{
        .{ .active = true, .featured = false },
        .{ .active = false, .featured = true },
        .{ .active = true, .featured = true },
        .{ .active = false, .featured = false },
    };
    for (vals) |f| {
        try std.testing.expect(s.execute("DELETE FROM t;", .{}));
        const backing: u8 = @bitCast(f);
        try std.testing.expect(s.execute("INSERT INTO t (flags) VALUES (?1);", .{backing}));
        const row = s.query(FlagsRow, "SELECT flags FROM t;", .{}) orelse unreachable;
        try std.testing.expectEqual(f, row.flags);
    }
}

test "typed: text field max length" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (name TEXT NOT NULL);");
    const NameRow = struct { name: [64]u8 };

    // Fill to exact capacity.
    var full_name: [64]u8 = undefined;
    for (&full_name, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast(i % 26));
    const full_slice: []const u8 = &full_name;

    try std.testing.expect(s.execute("INSERT INTO t (name) VALUES (?1);", .{full_slice}));
    const row = s.query(NameRow, "SELECT name FROM t;", .{}) orelse unreachable;
    try std.testing.expectEqualSlices(u8, &full_name, &row.name);
}

test "typed: text field empty string" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (name TEXT NOT NULL);");
    const NameRow = struct { name: [64]u8 };

    try std.testing.expect(s.execute("INSERT INTO t (name) VALUES (?1);", .{@as([]const u8, "")}));
    const row = s.query(NameRow, "SELECT name FROM t;", .{}) orelse unreachable;
    // All bytes should be zero — empty text copied into zeroed array.
    const zeros: [64]u8 = .{0} ** 64;
    try std.testing.expectEqualSlices(u8, &zeros, &row.name);
}

test "typed: i64 round-trip" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t (val INTEGER NOT NULL);");
    const ValRow = struct { val: i64 };

    const edges = [_]i64{ 0, 1, -1, std.math.maxInt(i64), std.math.minInt(i64) };
    for (edges) |v| {
        try std.testing.expect(s.execute("DELETE FROM t;", .{}));
        try std.testing.expect(s.execute("INSERT INTO t (val) VALUES (?1);", .{v}));
        const row = s.query(ValRow, "SELECT val FROM t;", .{}) orelse unreachable;
        try std.testing.expectEqual(v, row.val);
    }
}

// --- Seeded round-trip fuzzer ---
//
// Generates random structs, inserts via execute(), reads back via query(),
// asserts field equality. Tests the bind_param ↔ read_column translation
// boundary with random data. Not testing SQLite — testing our type mapping.

const PRNG = @import("stdx").PRNG;

test "seeded: typed interface round-trip" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute(
        "CREATE TABLE fuzz_t (" ++
            "id BLOB(16) NOT NULL," ++
            "name TEXT NOT NULL," ++
            "price_cents INTEGER NOT NULL," ++
            "inventory INTEGER NOT NULL," ++
            "version INTEGER NOT NULL," ++
            "active INTEGER NOT NULL," ++
            "score INTEGER NOT NULL" ++
            ");",
    );

    const FuzzRow = struct {
        id: u128,
        name: [32]u8,
        price_cents: u32,
        inventory: u32,
        version: u32,
        active: bool,
        score: i64,
    };

    var prng = PRNG.from_seed(42);
    const iterations = 500;

    for (0..iterations) |_| {
        try std.testing.expect(s.execute("DELETE FROM fuzz_t;", .{}));

        // Generate random field values.
        const id = prng.int(u128) | 1;
        var name: [32]u8 = .{0} ** 32;
        const name_len = prng.range_inclusive(u8, 0, 32);
        for (name[0..name_len]) |*byte| byte.* = 'a' + @as(u8, @intCast(prng.int(u8) % 26));
        const name_slice: []const u8 = name[0..name_len];
        const price_cents = prng.int(u32);
        const inventory = prng.int(u32);
        const version = prng.int(u32);
        const active = prng.boolean();
        const score: i64 = @bitCast(prng.int(u64));

        try std.testing.expect(s.execute(
            "INSERT INTO fuzz_t (id, name, price_cents, inventory, version, active, score) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);",
            .{ id, name_slice, price_cents, inventory, version, active, score },
        ));

        const row = s.query(
            FuzzRow,
            "SELECT id, name, price_cents, inventory, version, active, score FROM fuzz_t WHERE id = ?1;",
            .{id},
        ) orelse {
            std.debug.panic("seeded round-trip: query returned null for id={}", .{id});
        };

        try std.testing.expectEqual(id, row.id);
        try std.testing.expectEqualSlices(u8, name_slice, row.name[0..name_len]);
        // Trailing bytes must be zero (zeroed struct + memcpy of name_len).
        for (row.name[name_len..]) |b| try std.testing.expectEqual(@as(u8, 0), b);
        try std.testing.expectEqual(price_cents, row.price_cents);
        try std.testing.expectEqual(inventory, row.inventory);
        try std.testing.expectEqual(version, row.version);
        try std.testing.expectEqual(active, row.active);
        try std.testing.expectEqual(score, row.score);
    }
}

test "query_raw: single row round trip" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute(
        "CREATE TABLE raw_t (id INTEGER, name TEXT, price INTEGER);",
    );
    try std.testing.expect(s.execute(
        "INSERT INTO raw_t VALUES (?1, ?2, ?3);",
        .{ @as(i64, 42), "Widget", @as(i64, 999) },
    ));

    var out_buf: [4096]u8 = undefined;
    const result = s.query_raw(
        "SELECT id, name, price FROM raw_t WHERE id = ?1;",
        // Binary params: 1 param, type integer(0x01), value 42 as i64 LE.
        &[_]u8{ 0x01, 42, 0, 0, 0, 0, 0, 0, 0 },
        1,
        .query,
        &out_buf,
    );
    try std.testing.expect(result != null);

    const buf = result.?;

    // Parse header.
    const hdr = proto.read_row_set_header(buf, 0) orelse unreachable;
    try std.testing.expectEqual(@as(u16, 3), hdr.count);
    try std.testing.expectEqualStrings("id", hdr.columns[0].name);
    try std.testing.expectEqualStrings("name", hdr.columns[1].name);
    try std.testing.expectEqualStrings("price", hdr.columns[2].name);

    // Parse row count.
    const rc = proto.read_row_count(buf, hdr.pos) orelse unreachable;
    try std.testing.expectEqual(@as(u32, 1), rc.count);

    // Parse row values.
    var pos = rc.pos;
    const id_val = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqual(@as(i64, 42), id_val.value.integer);
    pos = id_val.pos;

    const name_val = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqualStrings("Widget", name_val.value.text);
    pos = name_val.pos;

    const price_val = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqual(@as(i64, 999), price_val.value.integer);
}

test "query_raw: empty result returns 0 rows" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute(
        "CREATE TABLE raw_empty (id INTEGER);",
    );

    var out_buf: [4096]u8 = undefined;
    const result = s.query_raw(
        "SELECT id FROM raw_empty;",
        &[_]u8{},
        0,
        .query_all,
        &out_buf,
    );
    try std.testing.expect(result != null);

    const buf = result.?;
    const hdr = proto.read_row_set_header(buf, 0) orelse unreachable;
    try std.testing.expectEqual(@as(u16, 1), hdr.count);
    const rc = proto.read_row_count(buf, hdr.pos) orelse unreachable;
    try std.testing.expectEqual(@as(u32, 0), rc.count);
}

test "query_raw: bad SQL returns null" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const mark = marks.check("prepare_raw: failed");
    var out_buf: [4096]u8 = undefined;
    const result = s.query_raw("NOT VALID SQL;", &[_]u8{}, 0, .query, &out_buf);
    try std.testing.expect(result == null);
    try mark.expect_hit();
}

test "query_raw: a statement that fails while running returns null" {
    // The statement prepares, and fails when stepped (integer overflow).
    // That is a failure, not the end of the rows.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const mark = marks.check("query_raw: step failed");
    var out_buf: [4096]u8 = undefined;
    const sql = "SELECT abs(-9223372036854775807 - 1);";
    try std.testing.expect(s.query_raw(sql, &[_]u8{}, 0, .query_all, &out_buf) == null);
    try mark.expect_hit();
}

test "query_raw: each value has its own type" {
    // In SQLite a type belongs to a value, not a column: one column
    // holds NULL in one row and text in the next. Each value is read
    // back as what it is, and an empty blob is a blob.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE raw_mixed (id INTEGER, v);");
    try std.testing.expect(s.execute(
        "INSERT INTO raw_mixed VALUES " ++
            "(1, NULL), (2, 'ab'), (3, x''), (4, 2.5), (5, ''), (6, 7), (7, x'0102');",
        .{},
    ));
    const expected = [_]proto.Value{
        .{ .null = {} },
        .{ .text = "ab" },
        .{ .blob = "" },
        .{ .float = 2.5 },
        .{ .text = "" },
        .{ .integer = 7 },
        .{ .blob = &[_]u8{ 1, 2 } },
    };

    var out_buf: [4096]u8 = undefined;
    const buf = s.query_raw(
        "SELECT v FROM raw_mixed ORDER BY id;",
        &[_]u8{},
        0,
        .query_all,
        &out_buf,
    ).?;
    const hdr = proto.read_row_set_header(buf, 0).?;
    try std.testing.expectEqual(@as(u16, 1), hdr.count);
    const rc = proto.read_row_count(buf, hdr.pos).?;
    try std.testing.expectEqual(@as(u32, expected.len), rc.count);
    var pos = rc.pos;
    for (expected) |value| {
        const read = proto.read_value(buf, pos).?;
        try std.testing.expectEqual(std.meta.activeTag(value), std.meta.activeTag(read.value));
        switch (value) {
            .integer => |v| try std.testing.expectEqual(v, read.value.integer),
            .float => |v| try std.testing.expectEqual(v, read.value.float),
            .text => |v| try std.testing.expectEqualStrings(v, read.value.text),
            .blob => |v| try std.testing.expectEqualSlices(u8, v, read.value.blob),
            .null => {},
        }
        pos = read.pos;
    }
    try std.testing.expectEqual(buf.len, pos);

    // An aggregate over no rows is one row, holding NULL.
    const sum = s.query_raw(
        "SELECT SUM(id) AS total FROM raw_mixed WHERE id > 100;",
        &[_]u8{},
        0,
        .query,
        &out_buf,
    ).?;
    const sum_hdr = proto.read_row_set_header(sum, 0).?;
    try std.testing.expectEqualStrings("total", sum_hdr.columns[0].name);
    const sum_rc = proto.read_row_count(sum, sum_hdr.pos).?;
    try std.testing.expectEqual(@as(u32, 1), sum_rc.count);
    const total = proto.read_value(sum, sum_rc.pos).?;
    try std.testing.expect(total.value == .null);
    try std.testing.expectEqual(sum.len, total.pos);
}

test "query_raw: multiple rows (mode all)" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE raw_multi (id INTEGER, val TEXT);");
    try std.testing.expect(s.execute("INSERT INTO raw_multi VALUES (?1, ?2);", .{ @as(i64, 1), "alpha" }));
    try std.testing.expect(s.execute("INSERT INTO raw_multi VALUES (?1, ?2);", .{ @as(i64, 2), "beta" }));
    try std.testing.expect(s.execute("INSERT INTO raw_multi VALUES (?1, ?2);", .{ @as(i64, 3), "gamma" }));

    var out_buf: [4096]u8 = undefined;
    const result = s.query_raw(
        "SELECT id, val FROM raw_multi ORDER BY id;",
        &[_]u8{},
        0,
        .query_all,
        &out_buf,
    );
    try std.testing.expect(result != null);

    const buf = result.?;
    const hdr = proto.read_row_set_header(buf, 0) orelse unreachable;
    try std.testing.expectEqual(@as(u16, 2), hdr.count);

    const rc = proto.read_row_count(buf, hdr.pos) orelse unreachable;
    try std.testing.expectEqual(@as(u32, 3), rc.count);

    // Row 1: id=1, val="alpha"
    var pos = rc.pos;
    const r1c1 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqual(@as(i64, 1), r1c1.value.integer);
    pos = r1c1.pos;
    const r1c2 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqualStrings("alpha", r1c2.value.text);
    pos = r1c2.pos;

    // Row 2: id=2, val="beta"
    const r2c1 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqual(@as(i64, 2), r2c1.value.integer);
    pos = r2c1.pos;
    const r2c2 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqualStrings("beta", r2c2.value.text);
    pos = r2c2.pos;

    // Row 3: id=3, val="gamma"
    const r3c1 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqual(@as(i64, 3), r3c1.value.integer);
    pos = r3c1.pos;
    const r3c2 = proto.read_value(buf, pos) orelse unreachable;
    try std.testing.expectEqualStrings("gamma", r3c2.value.text);
}

test "query_raw: rejects write statement" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE raw_ro (id INTEGER);");

    const mark = marks.check("query_raw: statement is not read-only");
    var out_buf: [4096]u8 = undefined;
    const result = s.query_raw("INSERT INTO raw_ro VALUES (1);", &[_]u8{}, 0, .query, &out_buf);
    try std.testing.expect(result == null);
    try mark.expect_hit();
}

test "execute_raw: rejects read statement" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE raw_wo (id INTEGER);");

    const mark = marks.check("execute_raw: statement is read-only");
    const result = s.execute_raw("SELECT id FROM raw_wo;", &[_]u8{}, 0);
    try std.testing.expect(!result);
    try mark.expect_hit();
}

test "execute_raw: insert and verify" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute(
        "CREATE TABLE raw_w (id INTEGER, name TEXT);",
    );

    // Binary params: 2 params
    // Param 1: integer(0x01), value 7
    // Param 2: text(0x03), len=5, "Hello"
    const params = [_]u8{
        0x01, 7, 0, 0, 0, 0, 0, 0, 0, // integer 7
        0x03, 0, 5, 'H', 'e', 'l', 'l', 'o', // text "Hello"
    };
    try std.testing.expect(s.execute_raw(
        "INSERT INTO raw_w VALUES (?1, ?2);",
        &params,
        2,
    ));

    // Verify via typed query.
    const Row = struct { id: i64, name: [32]u8 };
    const row = s.query(Row, "SELECT id, name FROM raw_w;", .{});
    try std.testing.expect(row != null);
    try std.testing.expectEqual(@as(i64, 7), row.?.id);
    try std.testing.expectEqualStrings("Hello", std.mem.sliceTo(&row.?.name, 0));
}

test "query_raw: cache distinguishes different SQL at same buffer address" {
    // Regression: the 2-RT dispatch reuses SHM entry buffers. Two different
    // SQL strings at the same memory address must not return a stale cached
    // prepared statement. Before the fix, pointer-identity caching returned
    // the wrong statement, causing param count mismatches or wrong results.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE t1 (id TEXT, name TEXT);");
    try std.testing.expect(s.execute("INSERT INTO t1 VALUES ('a', 'Alice');", .{}));

    // Two different SQL strings that we'll write to the SAME buffer.
    const sql_a = "SELECT id, name FROM t1 WHERE id = ?1";
    const sql_b = "SELECT id FROM t1 WHERE name = ?1";

    var buf: [128]u8 = undefined;

    // First query: SELECT id, name WHERE id = ?1
    stdx.copy_disjoint(.exact, u8, buf[0..sql_a.len], sql_a);
    const sql_slice_a = buf[0..sql_a.len];
    const param_a = [_]u8{ 0x03, 0, 1, 'a' }; // text "a"
    var out_a: [4096]u8 = undefined;
    const result_a = s.query_raw(sql_slice_a, &param_a, 1, .query, &out_a);
    try std.testing.expect(result_a != null);

    // Second query: DIFFERENT SQL at the SAME buffer address.
    stdx.copy_disjoint(.exact, u8, buf[0..sql_b.len], sql_b);
    const sql_slice_b = buf[0..sql_b.len];
    const param_b = [_]u8{ 0x03, 0, 5, 'A', 'l', 'i', 'c', 'e' }; // text "Alice"
    var out_b: [4096]u8 = undefined;
    const result_b = s.query_raw(sql_slice_b, &param_b, 1, .query, &out_b);
    // Must succeed — before the fix, the cache returned sql_a's statement
    // for sql_b, causing a wrong query or param mismatch.
    try std.testing.expect(result_b != null);
}

test "query_raw: a query is never answered by another query's statement" {
    // Sidecar SQL arrives in a buffer that the next query reuses: a
    // frame, a slot of shared memory. The cache kept the address of
    // the text it was given, so its key changed under it, and two
    // queries of one length in one buffer that fell in the same cache
    // slot were one query: the second ran the first's statement.
    //
    // Ninety queries of one length in one buffer, sixteen groups of the
    // cache: some share a group, whatever the hash.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    var sql_buf: [32]u8 = undefined;
    var out_buf: [256]u8 = undefined;
    for (0..2) |_| {
        var value: i64 = 10;
        while (value < 100) : (value += 1) {
            const sql = std.fmt.bufPrint(&sql_buf, "SELECT {d} AS v", .{value}) catch unreachable;
            assert(sql.ptr == &sql_buf);
            assert(sql.len == 14);

            const result = s.query_raw(sql, "", 0, .query, &out_buf).?;
            const header = proto.read_row_set_header(result, 0).?;
            const rows = proto.read_row_count(result, header.pos).?;
            try std.testing.expectEqual(@as(u32, 1), rows.count);
            const cell = proto.read_value(result, rows.pos).?;
            try std.testing.expectEqual(value, cell.value.integer);
        }
    }
}

test "WriteView recording captures SQL and params" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE rec_t (id INTEGER, name TEXT);");

    const record_buf = try std.testing.allocator.alloc(u8, SqliteStorage.WriteView.writes_size_max);
    defer std.testing.allocator.free(record_buf);

    var wv = SqliteStorage.WriteView.init_recording(&s, record_buf);

    s.begin();
    wv.execute("INSERT INTO rec_t VALUES (?1, ?2);", .{ @as(i64, 99), "TestName" });
    s.commit();

    // Verify recording captured the write.
    try std.testing.expectEqual(@as(u8, 1), wv.record_count);
    try std.testing.expect(wv.record_pos > 0);

    // Parse the recorded data — same format as sidecar protocol.
    const data = record_buf[0..wv.record_pos];
    var pos: usize = 0;

    // sql: [u16 BE sql_len][sql_bytes]
    const sql_len = std.mem.readInt(u16, data[pos..][0..2], .big);
    pos += 2;
    const sql = data[pos..][0..sql_len];
    pos += sql_len;
    try std.testing.expectEqualStrings("INSERT INTO rec_t VALUES (?1, ?2);", sql);

    // params: [u8 param_count][params...]
    const param_count = data[pos];
    pos += 1;
    try std.testing.expectEqual(@as(u8, 2), param_count);

    // Param 1: integer 99
    try std.testing.expectEqual(@as(u8, 0x01), data[pos]); // integer tag
    pos += 1;
    const val = std.mem.readInt(i64, data[pos..][0..8], .little);
    try std.testing.expectEqual(@as(i64, 99), val);
    pos += 8;

    // Param 2: text "TestName"
    try std.testing.expectEqual(@as(u8, 0x03), data[pos]); // text tag
    pos += 1;
    const text_len = std.mem.readInt(u16, data[pos..][0..2], .big);
    pos += 2;
    try std.testing.expectEqualStrings("TestName", data[pos..][0..text_len]);
    pos += text_len;

    // Consumed all recorded bytes.
    try std.testing.expectEqual(wv.record_pos, pos);

    // Verify the write actually executed.
    const Row = struct { id: i64, name: [32]u8 };
    const row = s.query(Row, "SELECT id, name FROM rec_t;", .{});
    try std.testing.expect(row != null);
    try std.testing.expectEqual(@as(i64, 99), row.?.id);
    try std.testing.expectEqualStrings("TestName", std.mem.sliceTo(&row.?.name, 0));
}

test "WriteView recording multiple writes" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE rec2_t (id INTEGER);");

    const record_buf = try std.testing.allocator.alloc(u8, SqliteStorage.WriteView.writes_size_max);
    defer std.testing.allocator.free(record_buf);

    var wv = SqliteStorage.WriteView.init_recording(&s, record_buf);

    s.begin();
    wv.execute("INSERT INTO rec2_t VALUES (?1);", .{@as(i64, 1)});
    wv.execute("INSERT INTO rec2_t VALUES (?1);", .{@as(i64, 2)});
    wv.execute("INSERT INTO rec2_t VALUES (?1);", .{@as(i64, 3)});
    s.commit();

    try std.testing.expectEqual(@as(u8, 3), wv.record_count);
    try std.testing.expect(wv.record_pos > 0);
}

test "WriteView without recording works normally" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE norec_t (id INTEGER);");

    var wv = SqliteStorage.WriteView.init(&s);

    s.begin();
    wv.execute("INSERT INTO norec_t VALUES (?1);", .{@as(i64, 42)});
    s.commit();

    // No recording, but the write is counted as the log would hold
    // it: the limits hold either way.
    try std.testing.expect(wv.record_buf == null);
    try std.testing.expectEqual(@as(u8, 1), wv.record_count);
    try std.testing.expectEqual(@as(usize, 2 + 32 + 1 + 9), wv.record_pos);

    // Write still executed.
    const Row = struct { id: i64 };
    const row = s.query(Row, "SELECT id FROM norec_t;", .{});
    try std.testing.expect(row != null);
    try std.testing.expectEqual(@as(i64, 42), row.?.id);
}

test "WriteView: limits hold without recording; the first refusal stops every later write" {
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE lim_t (id INTEGER, name TEXT);");
    const Count = struct { n: i64 };
    const count_sql = "SELECT count(*) AS n FROM lim_t;";
    const WriteView = SqliteStorage.WriteView;
    const text = try std.testing.allocator.alloc(u8, proto.cell_value_max + 1);
    defer std.testing.allocator.free(text);

    @memset(text, 'a');

    // The 22nd write.
    {
        var wv = WriteView.init(&s);
        s.begin();
        for (0..proto.writes_max) |i| {
            wv.execute("INSERT INTO lim_t VALUES (?1, ?2);", .{ @as(i64, @intCast(i)), "x" });
        }
        try std.testing.expect(wv.refused == null);
        wv.execute("INSERT INTO lim_t VALUES (?1, ?2);", .{ @as(i64, 99), "x" });
        try std.testing.expectEqual(WriteRefusal.writes_too_many, wv.refused.?);
        try std.testing.expectEqual(@as(u8, proto.writes_max + 1), wv.refused_write);
        try std.testing.expectEqual(@as(u8, proto.writes_max), wv.record_count);
        try std.testing.expectEqual(@as(i64, proto.writes_max), s.query(Count, count_sql, .{}).?.n);
        s.rollback();
    }
    // A text parameter one byte past the limit, then a write that fits:
    // neither runs.
    {
        var wv = WriteView.init(&s);
        s.begin();
        wv.execute("INSERT INTO lim_t VALUES (?1, ?2);", .{ @as(i64, 1), @as([]const u8, text) });
        try std.testing.expectEqual(WriteRefusal.value_too_large, wv.refused.?);
        try std.testing.expectEqual(@as(u8, 1), wv.refused_write);
        try std.testing.expectEqual(proto.cell_value_max + 1, wv.refused_size);
        wv.execute("INSERT INTO lim_t VALUES (?1, ?2);", .{ @as(i64, 2), "x" });
        try std.testing.expectEqual(@as(u8, 0), wv.record_count);
        try std.testing.expectEqual(@as(i64, 0), s.query(Count, count_sql, .{}).?.n);
        s.rollback();
    }
    // Values at the limit, until the writes are past the budget.
    {
        var wv = WriteView.init(&s);
        const value = text[0..proto.cell_value_max];
        const sql = "INSERT INTO lim_t VALUES (?1, ?2);";
        const write_size = 2 + sql.len + 1 + 9 + 3 + value.len;
        const writes_fit = WriteView.writes_size_max / write_size;
        s.begin();
        for (0..writes_fit + 1) |i| {
            wv.execute(sql, .{ @as(i64, @intCast(i)), @as([]const u8, value) });
        }
        try std.testing.expectEqual(WriteRefusal.writes_too_large, wv.refused.?);
        try std.testing.expectEqual(@as(u8, @intCast(writes_fit + 1)), wv.refused_write);
        try std.testing.expectEqual((writes_fit + 1) * write_size, wv.refused_size);
        try std.testing.expectEqual(writes_fit * write_size, wv.record_pos);
        try std.testing.expectEqual(
            @as(i64, @intCast(writes_fit)),
            s.query(Count, count_sql, .{}).?.n,
        );
        s.rollback();
    }
}

test "query_raw: mode all returns every row, bounded by the buffer" {
    // The cap was once the reference app's page size (18), applied to
    // every project's queries: a `LIMIT 50` query lost 32 rows without
    // a word.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    s.script_execute("CREATE TABLE raw_many (id INTEGER);");
    for (0..50) |_| {
        try std.testing.expect(s.execute("INSERT INTO raw_many VALUES (1);", .{}));
    }

    var out_buf: [4096]u8 = undefined;
    const sql = "SELECT id FROM raw_many LIMIT 50;";
    const result = s.query_raw(sql, &[_]u8{}, 0, .query_all, &out_buf) orelse unreachable;
    const header = proto.read_row_set_header(result, 0) orelse unreachable;
    const count = proto.read_row_count(result, header.pos) orelse unreachable;
    try std.testing.expectEqual(@as(u32, 50), count.count);

    // Rows that do not fit the buffer fail the query; they are never
    // cut short.
    const mark = marks.check("query_raw: rows do not fit");
    var small_buf: [64]u8 = undefined;
    try std.testing.expect(s.query_raw(sql, &[_]u8{}, 0, .query_all, &small_buf) == null);
    try mark.expect_hit();
}

test "query_raw: a value of cell_value_max is read whole; one byte more fails the query" {
    // Once the limit was 4,096 and a longer value was asserted against:
    // a `group_concat`, or a description a write stored, stopped the
    // server.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    const out_buf = try std.testing.allocator.alloc(u8, proto.frame_max);
    defer std.testing.allocator.free(out_buf);

    const at = "SELECT printf('%.*c', 65535, 'x') AS v, zeroblob(65535) AS b;";
    comptime assert(proto.cell_value_max == 65535);
    const result = s.query_raw(at, &[_]u8{}, 0, .query, out_buf) orelse unreachable;
    const header = proto.read_row_set_header(result, 0) orelse unreachable;
    const count = proto.read_row_count(result, header.pos) orelse unreachable;
    try std.testing.expectEqual(@as(u32, 1), count.count);
    const text = proto.read_value(result, count.pos) orelse unreachable;
    try std.testing.expectEqual(@as(usize, proto.cell_value_max), text.value.text.len);
    try std.testing.expectEqual(@as(u8, 'x'), text.value.text[proto.cell_value_max - 1]);
    const blob = proto.read_value(result, text.pos) orelse unreachable;
    try std.testing.expectEqual(@as(usize, proto.cell_value_max), blob.value.blob.len);
    try std.testing.expectEqual(result.len, blob.pos);

    const over = [_][]const u8{
        "SELECT printf('%.*c', 65536, 'x') AS v;",
        "SELECT zeroblob(65536) AS v;",
    };
    for (over) |sql| {
        const mark = marks.check("query_raw: a value of {d} bytes");
        try std.testing.expect(s.query_raw(sql, &[_]u8{}, 0, .query, out_buf) == null);
        try mark.expect_hit();
    }
}

test "query_raw: columns the row format cannot carry fail the query" {
    // Once a name over the limit was asserted against: an alias a
    // sidecar's SQL gave stopped the server.
    var s = try SqliteStorage.init(":memory:");
    defer s.deinit();

    var out_buf: [4096]u8 = undefined;
    const columns_at = "SELECT " ++ ("1," ** (proto.columns_max - 1)) ++ "1;";
    const columns_over = "SELECT " ++ ("1," ** proto.columns_max) ++ "1;";
    const at = s.query_raw(columns_at, &[_]u8{}, 0, .query, &out_buf) orelse unreachable;
    const header = proto.read_row_set_header(at, 0) orelse unreachable;
    try std.testing.expectEqual(@as(u16, proto.columns_max), header.count);
    const mark_columns = marks.check("query_raw: {d} columns, the limit is {d}");
    try std.testing.expect(s.query_raw(columns_over, &[_]u8{}, 0, .query, &out_buf) == null);
    try mark_columns.expect_hit();

    const name_at = "SELECT 1 AS " ++ ("n" ** proto.column_name_max) ++ ";";
    const name_over = "SELECT 1 AS " ++ ("n" ** (proto.column_name_max + 1)) ++ ";";
    _ = s.query_raw(name_at, &[_]u8{}, 0, .query, &out_buf) orelse unreachable;
    const mark_name = marks.check("query_raw: a column's name of {d} bytes");
    try std.testing.expect(s.query_raw(name_over, &[_]u8{}, 0, .query, &out_buf) == null);
    try mark_name.expect_hit();
}

fn test_count(storage: anytype, comptime sql: []const u8) i64 {
    var out_buf: [256]u8 = undefined;
    const result = storage.query_raw(sql, &[_]u8{}, 0, .query, &out_buf) orelse unreachable;
    const header = proto.read_row_set_header(result, 0) orelse unreachable;
    const count = proto.read_row_count(result, header.pos) orelse unreachable;
    assert(count.count == 1);
    const cell = proto.read_value(result, count.pos) orelse unreachable;
    return cell.value.integer;
}

test "schema: a project with none gets an empty database" {
    // The reference app's tables were once created in every database
    // the server opened, beside the project's own.
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    // The one table is the framework's own, of revoked sessions.
    try std.testing.expectEqual(@as(i64, 1), test_count(&s, "SELECT count(*) FROM sqlite_master"));
    try std.testing.expectEqual(@as(i64, 1), test_count(&s, "SELECT count(*) FROM sqlite_master " ++
        "WHERE name = 'framework_revoked'"));
}

test "lookaside: the framework's statements kept for the connection's life take none of it" {
    // Two of its 93 slots of 128 bytes are the connection's own `random`
    // and `randomblob` (`authorizer.functions_replace`), as SQLite keeps
    // any function a connection is given.
    const functions = 2;
    // data_version and the revocations' statements are prepared at
    // `init`, the log's marker when its row is made. Each prepared
    // without `SQLITE_PREPARE_PERSISTENT` keeps slots of the
    // connection's lookaside for its life (`prepare_persistent`).
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    s.log_identity_create(7);
    try std.testing.expect(s.log_marker_stmt != null);

    var used: c_int = -1;
    var highwater: c_int = -1;
    const rc = c.sqlite3_db_status(s.db, c.SQLITE_DBSTATUS_LOOKASIDE_USED, &used, &highwater, 0);
    try std.testing.expectEqual(c.SQLITE_OK, rc);
    try std.testing.expectEqual(@as(c_int, functions), used);
}

test "packs: one key for a database's life, and a file is claimed once" {
    const TestStorage = SqliteStorageType(null);
    const first: [32]u8 = @splat(1);
    const second: [32]u8 = @splat(2);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const directory = try tmp.dir.realpath(".", &path_buffer);
    const path = try std.fmt.allocPrintZ(std.testing.allocator, "{s}/packs.db", .{directory});
    defer std.testing.allocator.free(path);

    {
        var s = try TestStorage.init(path);
        defer s.deinit();

        try std.testing.expectEqual(null, s.packs_create(&first));
        try std.testing.expectEqual(first, try s.packs_begin());
    }
    {
        // Kept before any file is: names were given with it.
        var s = try TestStorage.init(path);
        defer s.deinit();

        try std.testing.expectEqual(null, s.packs_create(&second));
        try std.testing.expectEqual(first, try s.packs_begin());
        s.begin();
        try std.testing.expect(!s.pack_claimed("a"));
        try std.testing.expect(s.pack_claim("a"));
        try std.testing.expect(s.pack_claimed("a"));
        s.rollback();
        try std.testing.expect(!s.pack_claimed("a"));
        s.begin();
        try std.testing.expect(s.pack_claim("a"));
        try std.testing.expect(s.pack_claim("a"));
        s.commit();
        // The framework's tables are no handler's.
        var buffer: [256]u8 = undefined;
        try std.testing.expectEqual(null, s.query_raw(
            "SELECT key FROM framework_pack_key",
            "",
            0,
            .query_all,
            &buffer,
        ));
    }
    {
        var s = try TestStorage.init(path);
        defer s.deinit();

        try std.testing.expectEqual(null, s.packs_create(&second));
        try std.testing.expectEqual(first, try s.packs_begin());
        try std.testing.expect(s.pack_claimed("a"));
        try std.testing.expect(!s.pack_claimed("b"));
        framework_statement_begin();
        defer framework_statement_end();

        TestStorage.exec(s.db, "DELETE FROM framework_pack_key;");
    }
    // Its files' names are no names under another key: refused.
    var s = try TestStorage.init(path);
    defer s.deinit();

    try std.testing.expectEqual(null, s.packs_create(&second));
    try std.testing.expectError(error.PackKeyMissing, s.packs_begin());
}

test "packs: the hours to go through, a first time and a last" {
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    // A database of an application that packs nothing.
    try std.testing.expect(s.pack_hours_forget());
    const key: [32]u8 = @splat(1);
    try std.testing.expectEqual(null, s.packs_create(&key));
    _ = try s.packs_begin();
    try std.testing.expectEqual(null, s.pack_hour_next(null, 100, 50));
    // The second tag is below zero as SQLite has it.
    const tags = [_]u64{ 7, std.math.maxInt(u64) };
    for (tags) |tag| try std.testing.expect(s.pack_hour_begin(10, tag));
    try std.testing.expect(s.pack_hour_begin(11, 7));
    try std.testing.expect(!s.pack_hour_begin(11, 7));

    try std.testing.expectEqual(null, s.pack_hour_next(null, 9, 0));
    const first = s.pack_hour_next(null, 10, 0).?;
    try std.testing.expectEqual(tags[1], first.tag);
    try std.testing.expect(!first.looked);
    const second = s.pack_hour_next(first, 10, 0).?;
    try std.testing.expectEqual(tags[0], second.tag);
    try std.testing.expectEqual(null, s.pack_hour_next(second, 10, 0));
    try std.testing.expectEqual(11, s.pack_hour_next(second, 11, 0).?.hour);

    // Gone through once: not again before its second time.
    try std.testing.expect(s.pack_hour_looked(10, tags[1]));
    try std.testing.expectEqual(tags[0], s.pack_hour_next(null, 10, 9).?.tag);
    const again = s.pack_hour_next(null, 11, 10).?;
    try std.testing.expectEqual(tags[1], again.tag);
    try std.testing.expect(again.looked);
    try std.testing.expect(s.pack_hour_end(10, tags[1]));
    try std.testing.expectEqual(tags[0], s.pack_hour_next(null, 11, 10).?.tag);

    try std.testing.expect(s.pack_hours_forget());
    try std.testing.expectEqual(null, s.pack_hour_next(null, 100, 50));
}

test "packs: a start with no room for the key is refused, and one that has it needs none" {
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    const key: [32]u8 = @splat(1);
    s.script_execute_framework("PRAGMA max_page_count = 1;");
    const refusal = s.packs_create(&key).?;
    try std.testing.expectEqual(sqlite.Fault.disk_full, refusal.reason.disk.fault);
    s.script_execute_framework("PRAGMA max_page_count = 1000000;");
    try std.testing.expectEqual(null, s.packs_create(&key));
    s.script_execute_framework("PRAGMA max_page_count = 1;");
    try std.testing.expectEqual(null, s.packs_create(&key));
    try std.testing.expectEqual(key, try s.packs_begin());
}

test "revoked: a cutoff only grows, older ones are pruned, the newest loaded with a floor" {
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    try std.testing.expectEqual(@as(?i64, null), s.revoked_read(1));

    s.begin();
    try std.testing.expect(s.revoke_write(1, 1_000, 0));
    try std.testing.expect(s.revoke_write(2, 2_000, 0));
    // A cutoff below the one kept does not lower it.
    try std.testing.expect(s.revoke_write(1, 500, 0));
    s.commit();
    try std.testing.expectEqual(@as(?i64, 1_000), s.revoked_read(1));

    // A write rolled back leaves nothing.
    s.begin();
    try std.testing.expect(s.revoke_write(3, 3_000, 0));
    s.rollback();
    try std.testing.expectEqual(@as(?i64, null), s.revoked_read(3));

    // Pruning deletes the cutoffs below its bound, not at it.
    s.begin();
    try std.testing.expect(s.revoke_write(4, 4_000, 1_000));
    try std.testing.expect(s.revoke_write(5, 5_000, 1_000));
    s.commit();
    try std.testing.expectEqual(@as(?i64, 1_000), s.revoked_read(1));
    s.begin();
    try std.testing.expect(s.revoke_write(6, 6_000, 1_001));
    s.commit();
    try std.testing.expectEqual(@as(?i64, null), s.revoked_read(1));
    try std.testing.expectEqual(@as(?i64, 2_000), s.revoked_read(2));

    // Rows 2, 4, 5, 6: the newest two, and the newest of those left
    // out as the floor.
    var out: [2]revocations.Cutoff = undefined;
    const loaded = s.revoked_load(&out);
    try std.testing.expectEqual(@as(u32, 2), loaded.count);
    try std.testing.expectEqual(revocations.Cutoff{ .user = 6, .before_ms = 6_000 }, out[0]);
    try std.testing.expectEqual(revocations.Cutoff{ .user = 5, .before_ms = 5_000 }, out[1]);
    try std.testing.expectEqual(@as(i64, 4_000), loaded.floor_ms);
    var out_all: [8]revocations.Cutoff = undefined;
    const all = s.revoked_load(&out_all);
    try std.testing.expectEqual(@as(u32, 4), all.count);
    try std.testing.expectEqual(@as(i64, 0), all.floor_ms);
}

test "ready: foreign keys are checked, whatever a handler asks" {
    // Never on before migrations were numbered: a REFERENCES refused
    // nothing.
    var s = try SqliteStorageType(migrations.test_schema(
        "CREATE TABLE parents (id INTEGER PRIMARY KEY);" ++
            "CREATE TABLE children (parent INTEGER NOT NULL REFERENCES parents (id));",
    )).init(":memory:");
    defer s.deinit();

    try std.testing.expect(!s.execute_raw("INSERT INTO children VALUES (7);", &.{}, 0));
    try std.testing.expectEqualStrings(
        "FOREIGN KEY constraint failed",
        s.raw_error_buf[0..s.raw_error_len],
    );
    try std.testing.expect(s.execute_raw("INSERT INTO parents VALUES (7);", &.{}, 0));
    try std.testing.expect(s.execute_raw("INSERT INTO children VALUES (7);", &.{}, 0));
    try std.testing.expect(!s.execute_raw("DELETE FROM parents;", &.{}, 0));
}

test "authorizer: a handler's SQL runs no PRAGMA, one that reads or one read as a table" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tmp.dir.realpath(".", &dir_buf);
    var path_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buf, "{s}/db.sqlite", .{dir});
    var s = try SqliteStorageType(null).init(path);
    defer s.deinit();

    s.script_execute("CREATE TABLE things (id INTEGER);");
    const pragmas = [_][]const u8{
        "PRAGMA foreign_keys = OFF;",
        "PRAGMA defer_foreign_keys = ON;",
        "PRAGMA ignore_check_constraints = ON;",
        "PRAGMA journal_mode = DELETE;",
        "pragma main.JOURNAL_MODE = off;",
        "PRAGMA synchronous = OFF;",
        "PRAGMA synchronous(0);",
        "PRAGMA locking_mode = EXCLUSIVE;",
        "PRAGMA wal_checkpoint(TRUNCATE);",
        "PRAGMA user_version = 7;",
        "PRAGMA table_info(things);",
        "PRAGMA quick_check;",
        "PRAGMA journal_mode;",
        "EXPLAIN PRAGMA journal_mode = DELETE;",
        // No PRAGMA SQLite knows: refused all the same, and not run as
        // nothing.
        "PRAGMA no_such_pragma = 1;",
    };
    var out_buf: [4096]u8 = undefined;
    for (pragmas) |sql| {
        const mark = marks.check("prepare_raw: refused");
        try std.testing.expect(!s.execute_raw(sql, &.{}, 0));
        try mark.expect_hit();
        const mark_read = marks.check("prepare_raw: refused");
        try std.testing.expect(s.query_raw(sql, &.{}, 0, .query_all, &out_buf) == null);
        try mark_read.expect_hit();
    }
    // As a table: its read is refused, before the PRAGMA behind it.
    const tables = [_][]const u8{
        "SELECT * FROM pragma_journal_mode;",
        "SELECT * FROM pragma_table_info('things');",
        "SELECT name FROM pragma_table_xinfo('framework_revoked');",
        "SELECT * FROM pragma_user_version;",
        "SELECT * FROM pragma_optimize;",
    };
    for (tables) |sql| {
        try std.testing.expect(s.query_raw(sql, &.{}, 0, .query_all, &out_buf) == null);
        try std.testing.expect(!s.execute_raw(
            "INSERT INTO things SELECT 1 WHERE EXISTS (SELECT 1 FROM pragma_user_version);",
            &.{},
            0,
        ));
    }
    try std.testing.expectEqual(@as(i64, 0), test_count(&s, "SELECT count(*) FROM things"));
    // Nothing was set, and the framework's own still run.
    s.changes_check();
    framework_statement_begin();
    migrations.settings_assert(s.db);
    framework_statement_end();
    try std.testing.expectEqual(@as(u32, 0), s.data_version_unread);
}

test "authorizer: a handler's SQL makes, changes and drops no table" {
    var s = try test_storage(
        "CREATE TABLE things (id INTEGER); CREATE INDEX by_id ON things (id);",
    );
    defer s.deinit();

    const ddl = [_][]const u8{
        "CREATE TABLE more (id INTEGER);",
        "CREATE TEMP TABLE more (id INTEGER);",
        "CREATE INDEX again ON things (id);",
        "CREATE VIEW seen AS SELECT id FROM things;",
        "CREATE TRIGGER told AFTER INSERT ON things BEGIN SELECT 1; END;",
        "ALTER TABLE things ADD COLUMN name TEXT;",
        "ALTER TABLE things RENAME TO others;",
        "DROP INDEX by_id;",
        "DROP TABLE things;",
    };
    for (ddl) |sql| {
        const mark = marks.check("prepare_raw: refused");
        try std.testing.expect(!s.execute_raw(sql, &.{}, 0));
        try mark.expect_hit();
    }
    try std.testing.expect(s.execute_raw("INSERT INTO things VALUES (1);", &.{}, 0));
}

test "log identity: a database has none until it is given one, and keeps it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = try tmp.dir.realpath(".", &path_buf);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&file_buf, "{s}/identity.db", .{dir_path});

    const lineage: u128 = 0x0123456789abcdef_fedcba9876543210;
    {
        var s = try SqliteStorageType(null).init(path);
        defer s.deinit();

        try std.testing.expectEqual(@as(?LogIdentity, null), try s.log_identity_read());
        s.log_identity_create(lineage);
        const identity = (try s.log_identity_read()).?;
        try std.testing.expectEqual(lineage, identity.lineage);
        try std.testing.expectEqual(@as(u64, 0), identity.marker_op);
        try std.testing.expectEqual(@as(u128, 0), identity.marker_checksum);
    }
    {
        var s = try SqliteStorageType(null).init(path);
        defer s.deinit();

        const identity = (try s.log_identity_read()).?;
        try std.testing.expectEqual(lineage, identity.lineage);
    }
}

test "log marker: moves with the transaction that moves it, and not without" {
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    s.log_identity_create(7);

    // Committed: the marker is where the transaction put it.
    s.begin();
    try std.testing.expect(s.log_marker_advance(5, 0xaa));
    s.commit();
    var identity = (try s.log_identity_read()).?;
    try std.testing.expectEqual(@as(u64, 5), identity.marker_op);
    try std.testing.expectEqual(@as(u128, 0xaa), identity.marker_checksum);
    try std.testing.expectEqual(@as(u128, 7), identity.lineage);

    // Rolled back: it stays where the last commit left it.
    s.begin();
    try std.testing.expect(s.log_marker_advance(9, 0xbb));
    s.rollback();
    identity = (try s.log_identity_read()).?;
    try std.testing.expectEqual(@as(u64, 5), identity.marker_op);
    try std.testing.expectEqual(@as(u128, 0xaa), identity.marker_checksum);

    // The process dies at COMMIT: the same.
    s.begin();
    try std.testing.expect(s.log_marker_advance(9, 0xbb));
    s.test_die_at_commit = true;
    s.commit();
    try std.testing.expect(s.test_died);
    // The next process: a dead one commits nothing more.
    s.test_died = false;
    identity = (try s.log_identity_read()).?;
    try std.testing.expectEqual(@as(u64, 5), identity.marker_op);

    // An entry the log could not take has no checksum.
    s.begin();
    try std.testing.expect(s.log_marker_advance(12, 0));
    s.commit();
    identity = (try s.log_identity_read()).?;
    try std.testing.expectEqual(@as(u64, 12), identity.marker_op);
    try std.testing.expectEqual(@as(u128, 0), identity.marker_checksum);
}

test "lock: a write another program held back leaves nothing open, and its commit is seen" {
    const Storage = SqliteStorageType(null);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try tmp.dir.realpath(".", &buffer);
    const path = try std.fmt.allocPrintZ(std.testing.allocator, "{s}/app.db", .{folder});
    defer std.testing.allocator.free(path);

    var s = try Storage.init(path);
    defer s.deinit();

    s.script_execute("CREATE TABLE a (n INTEGER); CREATE TABLE b (n INTEGER);");
    var other = try Storage.init(path);
    defer other.deinit();

    assert(c.sqlite3_busy_timeout(s.db, 1) == c.SQLITE_OK);
    other.begin();
    try std.testing.expect(other.execute("INSERT INTO b (n) VALUES (1);", .{}));
    s.begin();
    var view = Storage.WriteView.init(&s);
    view.execute("INSERT INTO a (n) VALUES (1);", .{});
    try std.testing.expect(view.failed);
    try std.testing.expectStringStartsWith(s.write_failure(), "database is locked, in write 1");
    s.rollback();
    try std.testing.expect(!s.write_lock_free());
    other.commit();
    try std.testing.expect(s.write_lock_free());
    s.begin();
    try std.testing.expect(s.execute("INSERT INTO a (n) SELECT n + 41 FROM b;", .{}));
    s.commit();
}

test "log identity: a row this server did not write is refused, not read" {
    const rows = [_][*:0]const u8{
        // No row.
        "DELETE FROM framework_log;",
        // A lineage of the wrong size, and of zero.
        "UPDATE framework_log SET lineage = x'0102';",
        "UPDATE framework_log SET lineage = zeroblob(16);",
        // A marker before the beginning, and a checksum for no entry.
        "UPDATE framework_log SET marker_op = -1;",
        "UPDATE framework_log SET marker_checksum = x'01000000000000000000000000000000';",
        "UPDATE framework_log SET marker_checksum = 'text';",
    };
    for (rows) |change| {
        var s = try SqliteStorageType(null).init(":memory:");
        defer s.deinit();

        s.log_identity_create(7);
        _ = try s.log_identity_read();
        s.script_execute_framework(change);
        try std.testing.expectError(error.LogIdentityUnreadable, s.log_identity_read());
    }
}

/// The log's row as the framework reads it, for the authorizer's tests:
/// it is what a handler's SQL must not change.
fn test_identity(s: anytype) !LogIdentity {
    return (try s.log_identity_read()).?;
}

test "authorizer: a project's SQL cannot reach the framework's table, nor its file" {
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    s.log_identity_create(7);
    s.begin();
    try std.testing.expect(s.log_marker_advance(3, 0xaa));
    s.commit();
    const identity = try test_identity(&s);

    // Each is refused when it is prepared: nothing of it runs.
    const writes = [_][]const u8{
        "UPDATE framework_log SET marker_op = 99;",
        "update FRAMEWORK_LOG set marker_op = 99;",
        "DELETE FROM main.framework_log;",
        "INSERT INTO framework_log VALUES (2, x'01', 0, x'01');",
        "DROP TABLE framework_log;",
        "ALTER TABLE framework_log RENAME TO log_mine;",
        "CREATE INDEX mine ON framework_log (marker_op);",
        "CREATE TRIGGER mine AFTER UPDATE ON framework_log BEGIN SELECT 1; END;",
        "CREATE TABLE framework_other (id INTEGER);",
        "CREATE TEMP TABLE framework_log (id INTEGER);",
        "CREATE VIEW framework_view AS SELECT 1;",
        "ATTACH DATABASE ':memory:' AS other;",
        "PRAGMA writable_schema = ON;",
    };
    for (writes) |sql| {
        const mark = marks.check("prepare_raw: refused");
        try std.testing.expect(!s.execute_raw(sql, &.{}, 0));
        try mark.expect_hit();
    }
    const reads = [_][]const u8{
        "SELECT marker_op FROM framework_log;",
        "SELECT count(*) FROM framework_log;",
        "SELECT (SELECT marker_op FROM framework_log) AS marker;",
        "PRAGMA table_info(framework_log);",
    };
    var out_buf: [4096]u8 = undefined;
    for (reads) |sql| {
        const mark = marks.check("prepare_raw: refused");
        try std.testing.expect(s.query_raw(sql, &.{}, 0, .query_all, &out_buf) == null);
        try mark.expect_hit();
        // A statement refused is not kept: the next asking is refused
        // again, and never answered by a statement prepared before.
        try std.testing.expect(s.statements.begin(sql, .handler) == null);
    }
    try std.testing.expectEqual(identity, try test_identity(&s));

    // Its own tables, of any other name, are the project's to use.
    s.script_execute("CREATE TABLE things (id INTEGER);");
    try std.testing.expect(s.execute_raw("INSERT INTO things VALUES (1);", &.{}, 0));
    s.script_execute("CREATE TABLE my_framework_log (id INTEGER);");
    const rows = s.query_raw("SELECT id FROM things;", &.{}, 0, .query_all, &out_buf);
    try std.testing.expect(rows != null);

    // The framework's statements still run, also one prepared before
    // the schema changed above, which SQLite prepares anew in its step.
    s.begin();
    try std.testing.expect(s.log_marker_advance(4, 0xbb));
    s.commit();
    const moved = try test_identity(&s);
    try std.testing.expectEqual(@as(u64, 4), moved.marker_op);
    try std.testing.expectEqual(identity.lineage, moved.lineage);
}

test "authorizer: a view or a trigger of the project's that reaches the table is refused" {
    // Made from outside the server (the test stands for someone with the
    // file): what a handler's statement would run through them is asked
    // about when that statement is prepared.
    var s = try SqliteStorageType(null).init(":memory:");
    defer s.deinit();

    s.log_identity_create(7);
    s.script_execute_framework(
        "CREATE TABLE things (id INTEGER);" ++
            "CREATE VIEW markers AS SELECT marker_op FROM framework_log;" ++
            "CREATE TRIGGER reach AFTER INSERT ON things " ++
            "BEGIN UPDATE framework_log SET marker_op = 99; END;",
    );
    const identity = try test_identity(&s);

    var out_buf: [4096]u8 = undefined;
    const through_view = marks.check("prepare_raw: refused");
    const sql_view = "SELECT marker_op FROM markers;";
    try std.testing.expect(s.query_raw(sql_view, &.{}, 0, .query, &out_buf) == null);
    try through_view.expect_hit();

    const through_trigger = marks.check("prepare_raw: refused");
    try std.testing.expect(!s.execute_raw("INSERT INTO things VALUES (1);", &.{}, 0));
    try through_trigger.expect_hit();
    try std.testing.expectEqual(identity, try test_identity(&s));
}

// =====================================================================
// The tables a statement reads and writes, and when each was written
// =====================================================================

/// The tables one statement read and wrote, as running it collected
/// them. A write runs in a transaction that is rolled back: nothing of
/// it stays, and nothing is marked written.
fn test_tables(s: anytype, sql: []const u8) TableSets {
    var out_buf: [4096]u8 = undefined;
    s.collected = .{};
    if (s.query_raw(sql, &.{}, 0, .query_all, &out_buf) != null) {
        assert(s.collected.writes == 0);
        return s.collected;
    }
    const counter = s.commits.counter;
    s.begin();
    s.collected = .{};
    assert(s.execute_raw(sql, &.{}, 0));
    const sets = s.collected;
    s.rollback();
    assert(s.commits.counter == counter);
    return sets;
}

/// A database of the test's own tables, made by a script; what the
/// script did to the schema is taken (`changes_check`) before the test
/// begins.
fn test_storage(script: [*:0]const u8) !SqliteStorageType(null) {
    var s = try SqliteStorageType(null).init(":memory:");
    s.script_execute(script);
    s.changes_check();
    return s;
}

test "execute_raw: a refused write says what SQLite said, which write, and its SQL" {
    var s = try test_storage(
        \\CREATE TABLE stock (id INTEGER PRIMARY KEY,
        \\    n INTEGER NOT NULL CONSTRAINT stock_not_negative CHECK (n >= 0));
        \\INSERT INTO stock VALUES (1, 1);
    );
    defer s.deinit();

    const WriteView = SqliteStorageType(null).WriteView;
    const Stock = struct { n: i64 };
    const stock_sql = "SELECT n FROM stock WHERE id = 1;";
    const taken = "UPDATE stock SET n = n - 1 WHERE id = 1;";
    const oversold = "UPDATE stock SET n = n - 5 WHERE id = 1;";

    // The second write breaks the CHECK: the reason first, then which
    // write and its SQL.
    {
        var view = WriteView.init(&s);
        s.begin();
        try std.testing.expect(view.execute_raw(taken, &.{}, 0, null));
        try std.testing.expect(!view.execute_raw(oversold, &.{}, 0, null));
        try std.testing.expectEqualStrings(
            "CHECK constraint failed: stock_not_negative, in write 2: " ++ oversold,
            s.write_failure(),
        );
        s.write_failure_place_set("src/oversell.ts:9:3");
        try std.testing.expectEqualStrings(
            "CHECK constraint failed: stock_not_negative, in write 2: " ++ oversold ++
                " (at src/oversell.ts:9:3)",
            s.write_failure(),
        );
        try std.testing.expect(s.in_transaction());
        s.rollback();
        try std.testing.expectEqual(@as(i64, 1), s.query(Stock, stock_sql, .{}).?.n);
    }
    // SQL SQLite cannot prepare says so too; text past the record's
    // failure text is cut, never past it.
    {
        var view = WriteView.init(&s);
        s.begin();
        const unknown = "UPDATE stock SET missing = 1 WHERE id = 1 " ++ ("AND 1 = 1 " ** 200);
        comptime assert(unknown.len <= proto.sql_max);
        try std.testing.expect(!view.execute_raw(unknown, &.{}, 0, null));
        const failure = s.write_failure();
        try std.testing.expectEqual(@as(usize, proto.failure_text_max), failure.len);
        try std.testing.expect(std.mem.startsWith(
            u8,
            failure,
            "no such column: missing, in write 1: UPDATE stock SET missing = 1",
        ));
        // Its place takes the room of the SQL's end, and is whole.
        const place = " (at src/pay.ts:31:3)";
        s.write_failure_place_set("src/pay.ts:31:3");
        const placed = s.write_failure();
        try std.testing.expectEqual(@as(usize, proto.failure_text_max), placed.len);
        try std.testing.expect(std.mem.endsWith(u8, placed, place));
        s.rollback();
    }
    // A conflict clause of ROLLBACK ends the transaction in SQLite, with
    // every write before it: the rollback that follows has none to end.
    {
        var view = WriteView.init(&s);
        s.begin();
        try std.testing.expect(view.execute_raw(taken, &.{}, 0, null));
        const rolling_back = "UPDATE OR ROLLBACK stock SET n = n - 5 WHERE id = 1;";
        try std.testing.expect(!view.execute_raw(rolling_back, &.{}, 0, null));
        try std.testing.expect(!s.in_transaction());
        try std.testing.expect(s.raw_rolled_back);
        s.rollback();
        try std.testing.expect(!s.raw_rolled_back);
        try std.testing.expectEqual(@as(i64, 1), s.query(Stock, stock_sql, .{}).?.n);
    }
    // The next transaction runs as any other.
    {
        var view = WriteView.init(&s);
        s.begin();
        try std.testing.expect(view.execute_raw(taken, &.{}, 0, null));
        s.commit();
        try std.testing.expectEqual(@as(i64, 0), s.query(Stock, stock_sql, .{}).?.n);
    }
}

test "tables: numbered by name as first seen, 63 names, then one bit shared" {
    var names: TableNames = .{};
    try std.testing.expectEqual(@as(TableSet, 1 << 0), names.bit("products"));
    try std.testing.expectEqual(@as(TableSet, 1 << 1), names.bit("orders"));
    // One name in any case of its letters, as SQLite has it.
    try std.testing.expectEqual(@as(TableSet, 1 << 0), names.bit("PRODUCTS"));
    // A name over the limit never gets a number, even with numbers left.
    try std.testing.expectEqual(table_overflow, names.bit("n" ** (table_name_max + 1)));
    try std.testing.expectEqual(@as(u8, 2), names.count);
    try std.testing.expectEqual(@as(TableSet, 1 << 2), names.bit("n" ** table_name_max));

    var name_buf: [16]u8 = undefined;
    for (3..80) |number| {
        const name = try std.fmt.bufPrint(&name_buf, "table_{d}", .{number});
        const expected: TableSet = if (number < tables_numbered_max)
            @as(TableSet, 1) << @intCast(number)
        else
            table_overflow;
        try std.testing.expectEqual(expected, names.bit(name));
    }
    try std.testing.expectEqual(@as(u8, tables_numbered_max), names.count);
    // Every number is taken: a name seen before keeps its own.
    try std.testing.expectEqual(@as(TableSet, 1 << 1), names.bit("Orders"));
    try std.testing.expectEqual(@as(TableSet, 1 << 62), names.bit("table_62"));
    try std.testing.expectEqual(table_overflow, names.bit("table_63"));
}

test "tables: a join reads both tables; a read of no column reads its table" {
    var s = try test_storage(
        \\CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT);
        \\CREATE TABLE orders (id INTEGER PRIMARY KEY, product INTEGER);
        \\CREATE TABLE others (id INTEGER);
        \\INSERT INTO products VALUES (1, 'a');
        \\INSERT INTO orders VALUES (1, 1);
    );
    defer s.deinit();

    const join = test_tables(&s, "SELECT p.name FROM orders o " ++
        "JOIN products p ON p.id = o.product;");
    const products = s.table_names.bit("products");
    const orders = s.table_names.bit("orders");
    try std.testing.expectEqual(products | orders, join.reads);
    try std.testing.expectEqual(@as(TableSet, 0), join.writes);

    try std.testing.expectEqual(orders, test_tables(&s, "SELECT count(*) FROM orders;").reads);
    const exists = test_tables(&s, "SELECT EXISTS (SELECT 1 FROM products) AS e;");
    try std.testing.expectEqual(products, exists.reads);

    // A write writes its table, and reads what it reads.
    const update = test_tables(&s, "UPDATE products SET name = 'b' " ++
        "WHERE id = (SELECT product FROM orders LIMIT 1);");
    try std.testing.expectEqual(products, update.writes);
    try std.testing.expectEqual(products | orders, update.reads);
    const others = test_tables(&s, "INSERT INTO others VALUES (1);");
    try std.testing.expectEqual(s.table_names.bit("others"), others.writes);

    // The typed statements are captured as the raw ones are.
    s.collected = .{};
    const Count = struct { n: i64 };
    const count = s.query(Count, "SELECT count(*) AS n FROM orders " ++
        "JOIN products ON products.id = orders.product;", .{});
    try std.testing.expectEqual(@as(i64, 1), count.?.n);
    try std.testing.expectEqual(products | orders, s.collected.reads);
}

test "tables: a view reads the tables beneath it" {
    var s = try test_storage(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE b (y INTEGER);
        \\CREATE TABLE c (z INTEGER);
        \\CREATE VIEW v AS SELECT x FROM a JOIN b ON a.x = b.y;
    );
    defer s.deinit();

    const count = test_tables(&s, "SELECT count(*) FROM v;");
    const beneath = s.table_names.bit("a") | s.table_names.bit("b");
    try std.testing.expectEqual(beneath, count.reads);
    try std.testing.expectEqual(@as(TableSet, 0), count.reads & s.table_names.bit("c"));
    // A column of the view is a read of the view's name as well: it
    // takes a number, which no write marks but a write to every table.
    const column = test_tables(&s, "SELECT x FROM v;");
    try std.testing.expectEqual(beneath | s.table_names.bit("v"), column.reads);
}

test "tables: a trigger's writes are its statement's" {
    var s = try test_storage(
        \\CREATE TABLE items (id INTEGER);
        \\CREATE TABLE audit (id INTEGER);
        \\CREATE TABLE totals (n INTEGER);
        \\CREATE TRIGGER audited AFTER INSERT ON items BEGIN
        \\    INSERT INTO audit VALUES (new.id);
        \\    UPDATE totals SET n = n + 1;
        \\END;
    );
    defer s.deinit();

    const sets = test_tables(&s, "INSERT INTO items VALUES (1);");
    const expected = s.table_names.bit("items") | s.table_names.bit("audit") |
        s.table_names.bit("totals");
    try std.testing.expectEqual(expected, sets.writes);
}

test "tables: ON DELETE CASCADE writes the child table" {
    var s = try test_storage(
        \\CREATE TABLE parent (id INTEGER PRIMARY KEY);
        \\CREATE TABLE child (id INTEGER, parent INTEGER
        \\    REFERENCES parent (id) ON DELETE CASCADE);
        \\INSERT INTO parent VALUES (1);
        \\INSERT INTO child VALUES (1, 1);
    );
    defer s.deinit();

    s.begin();
    s.collected = .{};
    try std.testing.expect(s.execute_raw("DELETE FROM parent WHERE id = 1;", &.{}, 0));
    const child = s.table_names.bit("child");
    try std.testing.expectEqual(s.table_names.bit("parent") | child, s.collected.writes);
    s.commit();
    // The cascade ran, and its table is marked with the commit.
    try std.testing.expectEqual(@as(i64, 0), test_count(&s, "SELECT count(*) FROM child"));
    try std.testing.expectEqual(s.commits.counter, s.commits.written_at[@ctz(child)]);
}

test "tables: a statement SQLite prepares again after a schema change is captured again" {
    var s = try test_storage(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE b (y INTEGER);
        \\CREATE VIEW v AS SELECT x AS z FROM a;
        \\INSERT INTO a VALUES (1);
        \\INSERT INTO b VALUES (2);
    );
    defer s.deinit();

    const Row = struct { z: i64 };
    const sql = "SELECT z FROM v;";
    const typed_slot = comptime stmt_cache_slot(sql);

    try std.testing.expectEqual(@as(i64, 1), s.query(Row, sql, .{}).?.z);
    const a = s.table_names.bit("a");
    const b = s.table_names.bit("b");
    const view = s.table_names.bit("v");
    try std.testing.expectEqual(a | view, test_tables(&s, sql).reads);

    // The server's own statements change the view.
    s.script_execute("DROP VIEW v;");
    s.script_execute("CREATE VIEW v AS SELECT y AS z FROM b;");
    s.changes_check();

    // Both cached statements run again: SQLite prepares each anew in
    // its step, and what it reads then is joined to its sets. The
    // table it no longer reads stays: more is sent, never less.
    try std.testing.expectEqual(a | b | view, test_tables(&s, sql).reads);
    s.collected = .{};
    try std.testing.expectEqual(@as(i64, 2), s.query(Row, sql, .{}).?.z);
    try std.testing.expectEqual(a | b | view, s.collected.reads);
    const reprepare = c.SQLITE_STMTSTATUS_REPREPARE;
    const raw_statement = s.statements.begin(sql, .handler).?;
    defer s.statements.end(raw_statement);

    const raw_stmt = raw_statement.stmt;
    const typed_stmt = s.stmt_cache[typed_slot].?;
    try std.testing.expectEqual(1, c.sqlite3_stmt_status(raw_stmt, reprepare, 0));
    try std.testing.expectEqual(1, c.sqlite3_stmt_status(typed_stmt, reprepare, 0));
}

test "tables: a statement SQLite prepares again for the value it is given keeps its sets" {
    // A value bound to LIMIT may change the plan: SQLite prepares the
    // statement again at each run that binds another than the last, with
    // no schema change.
    var s = try test_storage(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE b (y INTEGER);
        \\INSERT INTO a VALUES (1);
    );
    defer s.deinit();

    const Row = struct { x: i64 };
    const sql = "SELECT x FROM a ORDER BY x LIMIT ?1;";
    const a = s.table_names.bit("a");
    for (1..4) |run| {
        s.collected = .{};
        const limit: u32 = @intCast(run);
        try std.testing.expectEqual(@as(i64, 1), s.query(Row, sql, .{limit}).?.x);
        try std.testing.expectEqual(a, s.collected.reads);
        const stmt = s.stmt_cache[comptime stmt_cache_slot(sql)].?;
        const reprepares = c.sqlite3_stmt_status(stmt, c.SQLITE_STMTSTATUS_REPREPARE, 0);
        try std.testing.expectEqual(@as(c_int, @intCast(run)), reprepares);
    }
    try std.testing.expectEqual(@as(TableSet, 0), s.collected.writes);
}

test "tables: the 64th table and later share the last bit" {
    var script_buf: [4096]u8 = undefined;
    var script = std.io.fixedBufferStream(&script_buf);
    for (0..70) |number| try script.writer().print("CREATE TABLE t{d} (x INTEGER);", .{number});
    try script.writer().writeByte(0);
    var s = try test_storage(script_buf[0 .. script.pos - 1 :0]);
    defer s.deinit();

    var sql_buf: [64]u8 = undefined;
    for (0..70) |number| {
        const sql = try std.fmt.bufPrint(&sql_buf, "SELECT count(*) FROM t{d};", .{number});
        const expected: TableSet = if (number < tables_numbered_max)
            @as(TableSet, 1) << @intCast(number)
        else
            table_overflow;
        try std.testing.expectEqual(expected, test_tables(&s, sql).reads);
    }

    // A write to any of them is a write to each: more is sent, not less.
    s.begin();
    try std.testing.expect(s.execute_raw("INSERT INTO t69 VALUES (1);", &.{}, 0));
    try std.testing.expectEqual(table_overflow, s.collected.writes);
    s.commit();
    try std.testing.expectEqual(s.commits.counter, s.commits.written_at[63]);
    try std.testing.expect(s.commits.written_at[62] < s.commits.counter);
}

test "commits: marked after COMMIT only; a rollback, or a death at COMMIT, marks nothing" {
    var s = try test_storage(
        \\CREATE TABLE a (x INTEGER);
        \\CREATE TABLE b (y INTEGER);
    );
    defer s.deinit();

    _ = test_tables(&s, "SELECT x FROM a JOIN b ON a.x = b.y;");
    const a = @ctz(s.table_names.bit("a"));
    const b = @ctz(s.table_names.bit("b"));
    const start = s.commits;

    s.begin();
    try std.testing.expect(s.execute_raw("INSERT INTO a VALUES (1);", &.{}, 0));
    s.rollback();
    s.begin();
    try std.testing.expect(s.execute_raw("INSERT INTO a VALUES (1);", &.{}, 0));
    s.test_die_at_commit = true;
    s.commit();
    try std.testing.expect(s.test_died);
    // The next process: a dead one commits nothing more.
    s.test_died = false;
    // A transaction that wrote nothing marks nothing.
    s.begin();
    try std.testing.expectEqual(@as(i64, 0), test_count(&s, "SELECT count(*) FROM a"));
    s.commit();
    s.changes_check();
    try std.testing.expectEqual(start, s.commits);

    s.begin();
    try std.testing.expect(s.execute_raw("INSERT INTO a VALUES (1);", &.{}, 0));
    try std.testing.expect(s.execute_raw("INSERT INTO b VALUES (1);", &.{}, 0));
    // Not before the COMMIT.
    try std.testing.expectEqual(start, s.commits);
    s.commit();
    try std.testing.expectEqual(start.counter + 1, s.commits.counter);
    try std.testing.expectEqual(start.counter + 1, s.commits.written_at[a]);
    try std.testing.expectEqual(start.counter + 1, s.commits.written_at[b]);

    // A write outside a transaction commits as it runs: marked at the
    // next transaction's beginning, or at the tick.
    try std.testing.expect(s.execute_raw("INSERT INTO b VALUES (2);", &.{}, 0));
    s.changes_check();
    try std.testing.expectEqual(start.counter + 2, s.commits.counter);
    try std.testing.expectEqual(start.counter + 1, s.commits.written_at[a]);
    try std.testing.expectEqual(start.counter + 2, s.commits.written_at[b]);
    try std.testing.expect(s.execute_raw("INSERT INTO a VALUES (2);", &.{}, 0));
    s.begin();
    s.rollback();
    try std.testing.expectEqual(start.counter + 3, s.commits.written_at[a]);
}

test "commits: data_version marks every table when another connection commits" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = try tmp.dir.realpath(".", &path_buf);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&file_buf, "{s}/versions.db", .{dir_path});

    var s = try SqliteStorageType(null).init(path);
    defer s.deinit();

    s.script_execute("CREATE TABLE a (x INTEGER); CREATE TABLE b (y INTEGER);");
    s.changes_check();
    _ = test_tables(&s, "SELECT x FROM a JOIN b ON a.x = b.y;");
    const a = @ctz(s.table_names.bit("a"));
    const b = @ctz(s.table_names.bit("b"));
    const counter = s.commits.counter;

    // The server's own commit marks its own table, and leaves
    // data_version as it was.
    s.begin();
    try std.testing.expect(s.execute_raw("INSERT INTO a VALUES (1);", &.{}, 0));
    s.commit();
    const version = s.data_version;
    s.changes_check();
    try std.testing.expectEqual(version, s.data_version);
    try std.testing.expectEqual(counter + 1, s.commits.counter);
    try std.testing.expectEqual(counter, s.commits.written_at[b]);

    // Another connection's (the `sqlite3` tool's): every table.
    var other: ?*c.sqlite3 = null;
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path, &other));
    try std.testing.expectEqual(
        c.SQLITE_OK,
        c.sqlite3_exec(other.?, "INSERT INTO b VALUES (2);", null, null, null),
    );
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_close(other.?));
    s.changes_check();
    try std.testing.expect(s.data_version != version);
    try std.testing.expectEqual(counter + 2, s.commits.counter);
    try std.testing.expectEqual(counter + 2, s.commits.written_at[a]);
    try std.testing.expectEqual(counter + 2, s.commits.written_at[b]);
    try std.testing.expectEqual(counter + 2, s.commits.written_at[63]);

    // Once.
    s.changes_check();
    try std.testing.expectEqual(counter + 2, s.commits.counter);
}

test "commits: data_version that cannot be read marks every table, logged as it starts and ends" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = try tmp.dir.realpath(".", &path_buf);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&file_buf, "{s}/unread.db", .{dir_path});

    var s = try SqliteStorageType(null).init(path);
    defer s.deinit();

    s.script_execute("CREATE TABLE a (x INTEGER);");
    s.changes_check();

    // The read gives no row, as a busy database does: its statement is
    // swapped for one that never has one, and put back after.
    const data_version_stmt = s.data_version_stmt;
    var no_row: ?*c.sqlite3_stmt = null;
    try std.testing.expectEqual(
        c.SQLITE_OK,
        c.sqlite3_prepare_v2(s.db, "SELECT 1 WHERE 0;", -1, &no_row, null),
    );
    s.data_version_stmt = no_row.?;
    const counter = s.commits.counter;
    {
        const mark = marks.check("changes_check: data_version cannot be read");
        s.changes_check();
        try mark.expect_hit();
    }
    {
        const mark = marks.check("changes_check: data_version cannot be read");
        s.changes_check();
        s.changes_check();
        try mark.expect_not_hit();
    }
    try std.testing.expectEqual(@as(u32, 3), s.data_version_unread);
    // Each unread check marks every table.
    try std.testing.expectEqual(counter + 3, s.commits.counter);

    s.data_version_stmt = data_version_stmt;
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_finalize(no_row.?));
    {
        const mark = marks.check("changes_check: data_version read again");
        s.changes_check();
        try mark.expect_hit();
    }
    try std.testing.expectEqual(@as(u32, 0), s.data_version_unread);
    {
        const mark = marks.check("changes_check: data_version read again");
        s.changes_check();
        try mark.expect_not_hit();
    }
}

test "commits: data_version sees another connection's commit after a query of one row" {
    // A query of one row, the sidecar's (`query_raw`, `.query`), that
    // finds one and that stops at a second, a native handler's
    // (`query`), and one that fails between rows (a value over its limit), each followed by another
    // connection's commit: every table is marked. A statement left at a
    // row kept its snapshot, and with it the old data_version, until
    // its next run: a stream was not sent a write from outside.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = try tmp.dir.realpath(".", &path_buf);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&file_buf, "{s}/snapshots.db", .{dir_path});

    var s = try SqliteStorageType(null).init(path);
    defer s.deinit();

    s.script_execute(
        \\CREATE TABLE a (x INTEGER, v TEXT);
        \\INSERT INTO a VALUES (1, 'short'), (2, 'short'), (3, printf('%.*c', 70000, 'v'));
    );
    s.changes_check();

    var other: ?*c.sqlite3 = null;
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(path, &other));
    defer _ = c.sqlite3_close(other.?);

    const Row = struct { x: i64 };
    var out_buf: [1024]u8 = undefined;
    for (0..4) |run| {
        switch (run) {
            0 => try std.testing.expect(
                s.query_raw("SELECT min(x) FROM a;", &.{}, 0, .query, &out_buf) != null,
            ),
            1 => try std.testing.expect(s.query(Row, "SELECT x FROM a ORDER BY x;", .{}) != null),
            // The third row's value is over `protocol.cell_value_max`.
            2 => try std.testing.expect(
                s.query_raw("SELECT v FROM a ORDER BY x;", &.{}, 0, .query_all, &out_buf) == null,
            ),
            3 => {
                const sql = "SELECT x FROM a ORDER BY x;";
                try std.testing.expect(s.query_raw(sql, &.{}, 0, .query, &out_buf) == null);
                try std.testing.expect(s.raw_fault == .several_rows);
            },
            else => unreachable,
        }
        // No statement of the connection is left mid-run, but the one
        // that holds the reads, which the tick lets go.
        try std.testing.expect(s.reads_held);
        var stmt = c.sqlite3_next_stmt(s.db, null);
        while (stmt) |running| : (stmt = c.sqlite3_next_stmt(s.db, running)) {
            const held = running == s.reads_hold_stmt;
            try std.testing.expectEqual(held, c.sqlite3_stmt_busy(running) != 0);
        }

        const counter = s.commits.counter;
        try std.testing.expectEqual(
            c.SQLITE_OK,
            c.sqlite3_exec(other.?, "UPDATE a SET x = x + 10;", null, null, null),
        );
        s.changes_check();
        try std.testing.expectEqual(counter + 1, s.commits.counter);
        try std.testing.expectEqual(counter + 1, s.commits.written_at[0]);
    }
}

// What SQLite counts as a write's rows (`sqlite3_changes64`), the
// number its `rows` option is compared with (`WriteView.execute_raw`), for
// each form of write the build reads (`write_rows_check`, in
// `annotation_handle_checks.zig`, says why each form needs a count or
// not, from these). Rows a trigger changes, rows a foreign key's
// action changes and the rows REPLACE deletes are not counted.
test "execute_raw: the rows SQLite counts, for each form of write" {
    var s = try test_storage(
        \\CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT UNIQUE, n INTEGER);
        \\CREATE TABLE audit (id INTEGER);
        \\CREATE TABLE child (id INTEGER, item INTEGER
        \\    REFERENCES items (id) ON DELETE CASCADE);
        \\CREATE TRIGGER audited AFTER INSERT ON items BEGIN
        \\    INSERT INTO audit VALUES (new.id);
        \\    INSERT INTO audit VALUES (new.id);
        \\END;
        \\INSERT INTO items VALUES (1, 'a', 0), (2, 'b', 0);
        \\INSERT INTO child VALUES (1, 1), (2, 1);
    );
    defer s.deinit();

    const cases = [_]struct { sql: []const u8, changed: i64 }{
        // A plain INSERT of one row: 1, the trigger's two rows not counted.
        .{ .sql = "INSERT INTO items VALUES (3, 'c', 0);", .changed = 1 },
        // One that a constraint ignores: 0.
        .{ .sql = "INSERT OR IGNORE INTO items VALUES (3, 'x', 0);", .changed = 0 },
        // REPLACE of a row that collides with two (id 1, name 'b'): both
        // deleted, one inserted, and SQLite counts 1. The cascade's two
        // child rows are not counted either.
        .{ .sql = "REPLACE INTO items VALUES (1, 'b', 0);", .changed = 1 },
        .{ .sql = "INSERT OR REPLACE INTO items VALUES (1, 'z', 0);", .changed = 1 },
        // An upsert that updates: 1; that does nothing: 0.
        .{
            .sql = "INSERT INTO items VALUES (1, 'y', 0) ON CONFLICT (id) DO UPDATE SET n = 5;",
            .changed = 1,
        },
        .{ .sql = "INSERT INTO items VALUES (1, 'y', 0) ON CONFLICT DO NOTHING;", .changed = 0 },
        // INSERT ... SELECT of no row: 0; of two: 2.
        .{ .sql = "INSERT INTO audit SELECT id FROM items WHERE id > 100;", .changed = 0 },
        .{ .sql = "INSERT INTO audit SELECT id FROM items WHERE id <= 3;", .changed = 2 },
        // Several rows in one VALUES: each counted.
        .{ .sql = "INSERT INTO audit VALUES (7), (8), (9);", .changed = 3 },
        // DEFAULT VALUES: one row.
        .{ .sql = "INSERT INTO audit DEFAULT VALUES;", .changed = 1 },
        // A write that begins with WITH: its statement's rows.
        .{
            .sql = "WITH gone AS (SELECT 7 AS id) DELETE FROM audit " ++
                "WHERE id IN (SELECT id FROM gone);",
            .changed = 1,
        },
    };
    for (cases) |case| {
        try std.testing.expect(s.execute_raw(case.sql, &.{}, 0));
        try std.testing.expectEqual(case.changed, c.sqlite3_changes64(s.db));
    }
    // The REPLACE deleted the row named 'b' as well as replacing id 1,
    // and the cascade took id 1's children: none of it was counted.
    try std.testing.expectEqual(@as(i64, 0), test_count(&s, "SELECT count(*) FROM child"));
    try std.testing.expectEqual(@as(i64, 2), test_count(&s, "SELECT count(*) FROM items"));

    // A conflict clause in the schema changes what a plain INSERT does:
    // ignored, 0 rows; replaced, 1 row counted and the row it replaced
    // deleted without a word.
    s.script_execute(
        "CREATE TABLE tags (name TEXT UNIQUE ON CONFLICT IGNORE, " ++
            "code TEXT UNIQUE ON CONFLICT REPLACE);",
    );
    try std.testing.expect(s.execute_raw("INSERT INTO tags VALUES ('a', '1');", &.{}, 0));
    try std.testing.expect(s.execute_raw("INSERT INTO tags VALUES ('a', '2');", &.{}, 0));
    try std.testing.expectEqual(@as(i64, 0), c.sqlite3_changes64(s.db));
    try std.testing.expect(s.execute_raw("INSERT INTO tags VALUES ('b', '1');", &.{}, 0));
    try std.testing.expectEqual(@as(i64, 1), c.sqlite3_changes64(s.db));
    try std.testing.expectEqual(@as(i64, 1), test_count(&s, "SELECT count(*) FROM tags"));
}
