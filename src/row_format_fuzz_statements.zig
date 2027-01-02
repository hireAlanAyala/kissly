//! The statements event of the row format fuzzer: the storage that fills
//! row sets, run twice. One keeps its prepared statements
//! (`dte/statement_cache.zig`), the other prepares each at every
//! run (`test_keep_none`), and both are given the same random SQL,
//! parameters, transactions and changes of the tables. What they answer
//! must be the same: whether a statement was found or prepared is a
//! matter of time only.
//!
//! What is compared after every call: whether it was carried out, the
//! rows byte for byte, why it was not (the words the failure's record
//! holds), the rows it changed, whether a transaction is open, and which
//! commit last wrote each table. A kept statement's tables may be more
//! than a new one's after the tables changed (`Capture` in
//! `storage.zig`), so there the kept one is held to be no less. At the
//! end of each transaction the two databases hold the same rows.

const std = @import("std");
const assert = std.debug.assert;
const PRNG = @import("stdx").PRNG;
const protocol = @import("dte/protocol.zig");
const statement_cache = @import("dte/statement_cache.zig");
const Storage = @import("dte/storage.zig").SqliteStorage;
const c = @import("dte/sqlite.zig").c;

const ratio = PRNG.ratio;

pub const Stats = struct {
    reads: u64 = 0,
    reads_failed: u64 = 0,
    writes: u64 = 0,
    writes_failed: u64 = 0,
    transactions_ended: u64 = 0,
    schema_changes: u64 = 0,
    found: u64 = 0,
};

const tables: [:0]const u8 =
    \\CREATE TABLE a (x INTEGER PRIMARY KEY, n INTEGER CHECK (n < 60), t TEXT UNIQUE);
    \\CREATE TABLE b (x INTEGER PRIMARY KEY, a INTEGER REFERENCES a (x) ON DELETE CASCADE);
    \\CREATE TABLE stamped (x INTEGER PRIMARY KEY, at TEXT DEFAULT CURRENT_TIMESTAMP);
    \\CREATE TABLE audit (x INTEGER);
    \\CREATE VIEW v AS SELECT x, n FROM a;
    \\INSERT INTO a VALUES (1, 1, 'one'), (2, 2, 'two'), (3, 3, 'three');
    \\INSERT INTO b VALUES (1, 1), (2, 2);
;

/// Changes a table's columns, a view's meaning, what a write sets off,
/// or a plan; each may be made in any order, any number of times.
const schema_changes = [_][:0]const u8{
    "DROP VIEW v; CREATE VIEW v AS SELECT x, a AS n FROM b;",
    "DROP VIEW v; CREATE VIEW v AS SELECT x, n FROM a;",
    "DROP VIEW v; CREATE VIEW v AS SELECT n FROM a;",
    "DROP TRIGGER IF EXISTS made; " ++
        "CREATE TRIGGER made AFTER INSERT ON a BEGIN INSERT INTO audit VALUES (new.x); END;",
    "DROP TRIGGER IF EXISTS made;",
    "DROP TABLE audit; CREATE TABLE audit (x INTEGER, y DEFAULT 7);",
    "DROP TABLE audit; CREATE TABLE audit (x INTEGER);",
    "DROP TABLE audit; CREATE TABLE audit (z INTEGER);",
    "CREATE INDEX IF NOT EXISTS a_n ON a (n);",
    "DROP INDEX IF EXISTS a_n;",
};

/// `#` in a text is a number, so that one text is many: more than the
/// cache holds.
const Text = struct { sql: []const u8, parameters: u8 };

const reads = [_]Text{
    .{ .sql = "SELECT x, n, t FROM a WHERE x = ?1", .parameters = 1 },
    .{ .sql = "SELECT x, n, t FROM a WHERE x = ?1 -- #", .parameters = 1 },
    .{ .sql = "SELECT x, t FROM a WHERE t = ?1 OR n > ?2 ORDER BY x", .parameters = 2 },
    .{ .sql = "SELECT x FROM a ORDER BY n, x LIMIT ?1", .parameters = 1 },
    .{ .sql = "SELECT * FROM a ORDER BY x", .parameters = 0 },
    .{ .sql = "SELECT * FROM audit ORDER BY 1", .parameters = 0 },
    .{ .sql = "SELECT x FROM audit ORDER BY 1", .parameters = 0 },
    .{ .sql = "SELECT * FROM v ORDER BY 1", .parameters = 0 },
    .{ .sql = "SELECT x, n FROM v ORDER BY 1", .parameters = 0 },
    .{ .sql = "SELECT ?1 AS given, # AS made", .parameters = 1 },
    .{ .sql = "SELECT count(*) AS n# FROM a, b", .parameters = 0 },
    .{ .sql = "SELECT changes(), last_insert_rowid()", .parameters = 0 },
    .{ .sql = "SELECT datetime(?1)", .parameters = 1 },
    .{ .sql = "SELECT random()", .parameters = 0 },
    .{ .sql = "SELECT abs(-9223372036854775807 - n) FROM a ORDER BY x", .parameters = 0 },
    .{ .sql = "SELECT marker_op FROM framework_log", .parameters = 0 },
    .{ .sql = "SELECT #; SELECT 1", .parameters = 0 },
    .{ .sql = "SELECT x FROM missing WHERE x = #", .parameters = 0 },
    .{ .sql = "BEGIN", .parameters = 0 },
};

const writes = [_]Text{
    .{ .sql = "INSERT INTO a VALUES (?1, ?2, ?3)", .parameters = 3 },
    .{ .sql = "INSERT INTO a (n, t) VALUES (?1, 'made #')", .parameters = 1 },
    .{ .sql = "INSERT OR IGNORE INTO a VALUES (?1, ?2, ?3)", .parameters = 3 },
    .{ .sql = "INSERT OR ROLLBACK INTO a VALUES (?1, ?2, ?3)", .parameters = 3 },
    .{ .sql = "REPLACE INTO a VALUES (?1, ?2, ?3)", .parameters = 3 },
    .{ .sql = "UPDATE a SET n = n + 1 WHERE x <= ?1", .parameters = 1 },
    .{ .sql = "UPDATE a SET n = n - # WHERE n > ?1", .parameters = 1 },
    .{ .sql = "UPDATE a SET n = 1 WHERE x = ?1 RETURNING x", .parameters = 1 },
    .{ .sql = "DELETE FROM a WHERE x = ?1", .parameters = 1 },
    .{ .sql = "DELETE FROM a WHERE x > 40", .parameters = 0 },
    .{ .sql = "INSERT INTO b SELECT x + 100 * ?1, x FROM a WHERE x < 5", .parameters = 1 },
    .{ .sql = "INSERT INTO b VALUES (?1, ?2)", .parameters = 2 },
    .{ .sql = "DELETE FROM b", .parameters = 0 },
    .{ .sql = "INSERT INTO stamped (x) VALUES (?1)", .parameters = 1 },
    .{ .sql = "INSERT INTO stamped VALUES (?1, datetime(?2))", .parameters = 2 },
    .{ .sql = "INSERT INTO audit VALUES (?1)", .parameters = 1 },
    .{ .sql = "DELETE FROM audit; DELETE FROM a", .parameters = 0 },
    .{ .sql = "UPDATE framework_log SET marker_op = #", .parameters = 0 },
    .{ .sql = "SELECT x FROM a", .parameters = 0 },
};

const numbers = 100;

pub const Pair = struct {
    /// The one that keeps its statements, and the one that keeps none.
    kept: Storage,
    fresh: Storage,
    view_kept: Storage.WriteView = undefined,
    view_fresh: Storage.WriteView = undefined,
    in_transaction: bool = false,
    stats: Stats = .{},

    /// In place: a write's view holds the storage's address.
    pub fn init(pair: *Pair) !void {
        pair.* = .{
            .kept = try Storage.init(":memory:", null),
            .fresh = try Storage.init(":memory:", null),
        };
        pair.fresh.statements.test_keep_none = true;
        for ([_]*Storage{ &pair.kept, &pair.fresh }) |storage| {
            storage.log_identity_create(7);
            storage.script_execute(tables);
            storage.changes_check();
            // The tables are numbered in the order they are named: here,
            // and the same in both.
            for ([_][]const u8{ "a", "b", "stamped", "audit", "v" }) |name| {
                _ = storage.table_names.bit(name);
            }
        }
    }

    pub fn deinit(pair: *Pair) void {
        if (pair.in_transaction) pair.transaction_end(false);
        pair.kept.deinit();
        pair.fresh.deinit();
    }

    pub fn step(pair: *Pair, prng: *PRNG) void {
        switch (prng.chances(.{ .read = 8, .write = 8, .transaction = 4, .schema = 1 })) {
            .read => pair.read(prng),
            .write => pair.write(prng),
            .transaction => if (pair.in_transaction) {
                pair.transaction_end(prng.chance(ratio(3, 4)));
            } else {
                pair.transaction_begin();
            },
            .schema => if (!pair.in_transaction) {
                const change = schema_changes[prng.index(&schema_changes)];
                pair.kept.script_execute(change);
                pair.fresh.script_execute(change);
                pair.kept.changes_check();
                pair.fresh.changes_check();
                pair.stats.schema_changes += 1;
            },
        }
        pair.compare();
        pair.stats.found = pair.kept.statements.kept.metrics.hits;
        assert(pair.fresh.statements.kept.metrics.hits == 0);
    }

    fn read(pair: *Pair, prng: *PRNG) void {
        const text = &reads[prng.index(&reads)];
        var sql_buffer: [128]u8 = undefined;
        const sql = sql_write(prng, &sql_buffer, text.sql);
        var params_buffer: [128]u8 = undefined;
        const params = Params.write(prng, &params_buffer, text.parameters);
        const mode: protocol.QueryMode = if (prng.boolean()) .query else .query_all;
        var out_kept: [4096]u8 = undefined;
        var out_fresh: [4096]u8 = undefined;
        const room = if (prng.chance(ratio(1, 16))) prng.index(&out_kept) else out_kept.len;

        const by_worker = prng.chance(ratio(1, 4));
        const run = if (by_worker) &Storage.query_raw_worker else &Storage.query_raw;
        const kept = run(&pair.kept, sql, params.bytes, params.count, mode, out_kept[0..room]);
        const fresh = run(&pair.fresh, sql, params.bytes, params.count, mode, out_fresh[0..room]);
        pair.stats.reads += 1;
        assert((kept == null) == (fresh == null));
        if (kept == null) pair.stats.reads_failed += 1;
        // A worker's clock and its randomness are its own at each run.
        const own = by_worker and (std.mem.indexOf(u8, sql, "datetime") != null or
            std.mem.indexOf(u8, sql, "random") != null);
        if (kept != null and !own) assert(std.mem.eql(u8, kept.?, fresh.?));
        // Too few or too many: one is refused before SQLite is asked
        // about tables that changed, the other after.
        if (params.count != text.parameters) return;
        assert(std.meta.eql(pair.kept.raw_refused, pair.fresh.raw_refused));
        if (kept == null) assert(pair.kept.raw_fault == pair.fresh.raw_fault);
    }

    fn write(pair: *Pair, prng: *PRNG) void {
        if (!pair.in_transaction) pair.transaction_begin();
        const text = &writes[prng.index(&writes)];
        var sql_buffer: [128]u8 = undefined;
        const sql = sql_write(prng, &sql_buffer, text.sql);
        var params_buffer: [128]u8 = undefined;
        const params = Params.write(prng, &params_buffer, text.parameters);
        const expected: ?u32 = if (prng.boolean()) null else prng.int_inclusive(u32, 2);

        const kept = pair.view_kept.execute_raw(sql, params.bytes, params.count, expected);
        const fresh = pair.view_fresh.execute_raw(sql, params.bytes, params.count, expected);
        pair.stats.writes += 1;
        assert(kept == fresh);
        assert(pair.kept.raw_rolled_back == pair.fresh.raw_rolled_back);
        if (kept) {
            assert(c.sqlite3_changes64(pair.kept.db) == c.sqlite3_changes64(pair.fresh.db));
            // The most writes of one handle.
            if (pair.view_kept.record_count == protocol.writes_max) pair.transaction_end(true);
        } else {
            pair.stats.writes_failed += 1;
            assert(pair.kept.raw_fault == pair.fresh.raw_fault);
            if (params.count == text.parameters) {
                const said = pair.kept.write_failure();
                assert(std.mem.eql(u8, said, pair.fresh.write_failure()));
            }
            // As the server does: nothing of the handle is kept.
            pair.transaction_end(false);
        }
    }

    fn transaction_begin(pair: *Pair) void {
        assert(!pair.in_transaction);
        pair.kept.begin();
        pair.fresh.begin();
        pair.view_kept = Storage.WriteView.init(&pair.kept);
        pair.view_fresh = Storage.WriteView.init(&pair.fresh);
        pair.in_transaction = true;
    }

    /// A statement left mid-run would fail the COMMIT, which stops the
    /// process.
    fn transaction_end(pair: *Pair, commit: bool) void {
        assert(pair.in_transaction);
        for ([_]*Storage{ &pair.kept, &pair.fresh }) |storage| {
            if (commit) storage.commit() else storage.rollback();
            storage.changes_check();
        }
        pair.in_transaction = false;
        pair.stats.transactions_ended += 1;
        inline for (.{ "a", "b", "stamped", "audit" }) |table| {
            const sql = "SELECT * FROM " ++ table ++ " ORDER BY 1";
            var out_kept: [32 * 1024]u8 = undefined;
            var out_fresh: [32 * 1024]u8 = undefined;
            const kept = pair.kept.query_raw(sql, "", 0, .query_all, &out_kept);
            const fresh = pair.fresh.query_raw(sql, "", 0, .query_all, &out_fresh);
            assert((kept == null) == (fresh == null));
            if (kept) |rows| assert(std.mem.eql(u8, rows, fresh.?));
        }
    }

    /// What the two connections are after a call.
    fn compare(pair: *Pair) void {
        assert(pair.kept.in_transaction() == pair.fresh.in_transaction());
        assert(pair.kept.in_transaction() == pair.in_transaction);
        for ([_]*Storage{ &pair.kept, &pair.fresh }) |storage| {
            assert(storage.statements.running == null);
            var next = c.sqlite3_next_stmt(storage.db, null);
            while (next) |stmt| : (next = c.sqlite3_next_stmt(storage.db, stmt)) {
                // None is left at a row but the one that holds the reads
                // (`Storage.reads_hold`).
                const holds = storage.reads_held and stmt == storage.reads_hold_stmt;
                assert((c.sqlite3_stmt_busy(stmt) != 0) == holds);
            }
        }
        const read_kept = pair.kept.tables_read_take();
        const read_fresh = pair.fresh.tables_read_take();
        assert(read_fresh & ~read_kept == 0);
        if (pair.stats.schema_changes == 0) assert(read_fresh == read_kept);
        assert(pair.kept.commits.counter == pair.fresh.commits.counter);
        const written_kept = &pair.kept.commits.written_at;
        for (written_kept, &pair.fresh.commits.written_at) |kept, fresh| {
            assert(kept >= fresh);
            if (pair.stats.schema_changes == 0) assert(kept == fresh);
        }
    }
};

/// The text with its number, and now and then white space after it, as a
/// template literal has it.
fn sql_write(prng: *PRNG, buffer: []u8, text: []const u8) []const u8 {
    var stream = std.io.fixedBufferStream(buffer);
    const writer = stream.writer();
    for (text) |character| {
        if (character == '#') {
            writer.print("{d}", .{prng.int_inclusive(u32, numbers - 1)}) catch unreachable;
        } else {
            writer.writeByte(character) catch unreachable;
        }
    }
    if (prng.chance(ratio(1, 8))) writer.writeAll(";\n  ") catch unreachable;
    return stream.getWritten();
}

const Params = struct {
    bytes: []const u8,
    count: u8,

    /// As many as the text names, but for one time in 32.
    fn write(prng: *PRNG, buffer: []u8, named: u8) Params {
        const wrong = prng.chance(ratio(1, 32));
        const count = if (wrong) prng.int_inclusive(u8, 4) else named;
        var pos: usize = 0;
        for (0..count) |_| {
            const value: protocol.Value = switch (prng.chances(.{
                .integer = 8,
                .word = 4,
                .null = 1,
                .float = 1,
            })) {
                .integer => .{ .integer = prng.int_inclusive(u32, 50) },
                .word => .{ .text = words[prng.index(&words)] },
                .null => .null,
                .float => .{ .float = 1.5 },
            };
            pos = protocol.write_value(buffer, pos, value).?;
        }
        return .{ .bytes = buffer[0..pos], .count = count };
    }

    const words = [_][]const u8{ "one", "two", "now", "2026-12-26", "" };
};

comptime {
    @setEvalBranchQuota(20_000);
    // The texts one template makes are more than its share of the cache:
    // places are taken from others all the time.
    var made: u64 = 0;
    for (reads ++ writes) |text| {
        made += if (std.mem.indexOfScalar(u8, text.sql, '#') != null) numbers else 1;
    }
    assert(made > 2 * statement_cache.statements_max);
}
