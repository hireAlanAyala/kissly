//! The prepared statements of the SQL a sidecar sends, reads and writes,
//! kept by their text: preparing one costs more than running it (an
//! order's three writes were prepared again each time, half of the
//! server's work for it). The SQL of a Zig handler is known when the
//! server is compiled and has a cache of its own (`stmt_cache` in
//! `storage.zig`).
//!
//! It is TigerBeetle's set-associative cache
//! (`set_associative_cache.zig`): a hash of the text picks a group of 16
//! places, any of them will do, and when all are taken the CLOCK hand
//! takes one that was not run lately. This file holds what a statement
//! needs besides:
//!
//! - It is SQLite's memory: one that loses its place is finalized.
//! - One runs at a time (`running`). The storage is the server's one
//!   thread's, a run begins and ends inside one call of it (`query_raw`,
//!   `execute_raw`), and SQLite calls nothing back that runs another. So
//!   no place is taken from a statement in use: every function that
//!   finalizes asserts that none is.
//! - However its run ended, it is reset, or it would hold a transaction
//!   open, and the texts and blobs it was given are cleared, or a
//!   request's bytes would outlive it (`end`, which says why numbers are
//!   left). That is the one way out of a run.
//! - No run sees a value of the run before: every parameter is given
//!   anew before the first step, or the run is refused (`bound`,
//!   `given_assert`).
//! - The tables it reads and writes are kept with it: a run told of none
//!   would leave a live page unsent.
//! - Whose SQL it was prepared as is part of what is looked for: a
//!   worker's may read the clock, which a handler's of the same text may
//!   not, and SQLite asks the authorizer when it prepares and not when a
//!   statement is found here.
//!
//! What it decides can only be a matter of time: a text gives the same
//! rows, writes and refusals whether its statement was found or
//! prepared. `row_format_fuzz.zig` compares the two.

const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const proto = @import("protocol.zig");
const authorizer = @import("authorizer.zig");
const sqlite = @import("sqlite.zig");
const TableSets = @import("storage.zig").TableSets;
const SetAssociativeCacheType = @import("set_associative_cache.zig").SetAssociativeCacheType;

const c = sqlite.c;

/// The statements kept, in 16 groups of 16.
///
/// What it bounds: with `statement_size_max`, what they hold. Why this
/// number: a project's texts are to fit with none pushed out, and what
/// decides that is the fullest group. The TypeScript example has 52. At
/// 128 texts a group is given 8 on average, and more than its 16 in 1
/// of 250; at 192, 12 on average and 1 in 10. It is also the least
/// TigerBeetle's layout takes (`value_count_max_multiple`: the counts
/// of one cache line). What a text past it gets: the place of one that
/// ran less, in its own group and no other, so texts made at run time
/// cannot push out the rest.
pub const statements_max = 256;

/// The most memory of a statement that is kept, as SQLite counts it.
///
/// What it bounds: `statements_max` of them, 32 MiB. An ordinary one
/// takes 3 to 7 KiB, so 256 take about 1.3 MiB. Why there is one at
/// all: a text does not bound its statement. A WITH whose every table
/// reads the one before it twice doubles at each: 705 bytes of SQL took
/// 2.6 MB. Why this number: over every text of `protocol.sql_max` bytes
/// that says each thing once (the largest found, an INSERT of 450 rows,
/// takes 81 KiB), so only one that multiplies is over it. What it gets:
/// prepared at each run, as every write was before this cache: slower,
/// not refused. Who checks: `begin_prepared`. A statement SQLite
/// prepares again by itself, after its tables changed, is not measured
/// again.
pub const statement_size_max = 128 * 1024;

/// One prepared statement, and what is kept with it.
pub const Statement = struct {
    stmt: *c.sqlite3_stmt,
    /// The tables it reads and writes, as SQLite told the authorizer
    /// when it prepared it, and whenever it does again in a step
    /// (`Capture` in `storage.zig`), which adds and never takes away.
    sets: TableSets,
    /// The length of the text SQLite keeps with the statement
    /// (`sqlite3_sql`), which is the key: the caller's is in a buffer
    /// the next query reuses.
    text_len: u32,
    by: authorizer.By,
};

/// What the run that goes on was given, parameter by parameter in order.
const Given = struct {
    /// How many, from the first.
    count: u8 = 0,
    /// Which of them are a text or a blob, whose bytes SQLite copied:
    /// the parameter's number less one.
    bytes: stdx.BitSetType(proto.parameters_max) = .{},
};

const Key = struct {
    text: []const u8,
    by: authorizer.By,
};

/// The whole text is compared, never a hash alone: two texts of one hash
/// are two statements.
inline fn key_equal(statement: *const Statement, key: Key) bool {
    if (statement.by != key.by) return false;
    if (statement.text_len != key.text.len) return false;
    const kept: [*]const u8 = c.sqlite3_sql(statement.stmt);
    return std.mem.eql(u8, kept[0..key.text.len], key.text);
}

/// Of the text alone: one text of a handler's and a worker's share a
/// group. The seed is fixed, so what is kept follows from the requests.
inline fn key_hash(key: Key) u64 {
    return std.hash.Wyhash.hash(0, key.text);
}

const Kept = SetAssociativeCacheType(Key, Statement, key_equal, key_hash, statements_max, .{});

comptime {
    // What a server's memory grows by when it starts, before any
    // statement: a tag, a count and a `Statement` of 32 bytes each.
    assert(@sizeOf(Statement) == 32);
    assert(@sizeOf(StatementCache) <= 9 * 1024);
    assert(statements_max == Kept.value_count_max_multiple);
}

/// The SQL as it is prepared and looked for: without the white space
/// after it. SQLite keeps a statement's text up to its semicolon, so a
/// text with a line's end after that would never be found again, and a
/// statement in a template literal often has one. White space alone is
/// left as it is: SQL that holds no statement.
pub fn text_trimmed(sql: []const u8) []const u8 {
    assert(sql.len > 0);
    const trimmed = std.mem.trimRight(u8, sql, " \t\n\r\x0c");
    return if (trimmed.len == 0) sql else trimmed;
}

/// Whether `rest`, what SQLite left of a text after its first statement,
/// holds anything but white space, semicolons and comments. SQLite runs
/// none of it and says nothing, so a caller that does not ask loses a
/// statement in silence. A comment with no end runs to the end of the
/// text, as SQLite reads it.
pub fn text_goes_on(rest: []const u8) bool {
    assert(rest.len <= proto.sql_max);
    var at: usize = 0;
    while (at < rest.len) {
        const after = rest[at..];
        if (std.mem.indexOfScalar(u8, " \t\n\r\x0c;", after[0]) != null) {
            at += 1;
        } else if (std.mem.startsWith(u8, after, "--")) {
            at += (std.mem.indexOfScalar(u8, after, '\n') orelse return false) + 1;
        } else if (std.mem.startsWith(u8, after, "/*")) {
            at += 2 + (std.mem.indexOf(u8, after[2..], "*/") orelse return false) + 2;
        } else return true;
    }
    assert(at == rest.len);
    return false;
}

pub const StatementCache = struct {
    kept: Kept = .{},
    /// A statement that is not kept, while it runs.
    unkept: Statement = undefined,
    /// The statement in use, of `kept` or `unkept`: one at most. Null
    /// whenever the storage is moved.
    running: ?*Statement = null,
    /// What its run was given (`bound`). Nothing between runs.
    given: Given = .{},
    /// Test only: keep nothing, so that every text is prepared at every
    /// run: what a fuzzer compares the cache with.
    test_keep_none: bool = false,

    /// The kept statement of exactly this text, prepared as SQL held to
    /// the same refusals; its run has begun (`end`). Null: the caller
    /// prepares it (`begin_prepared`).
    pub fn begin(cache: *StatementCache, text: []const u8, by: authorizer.By) ?*Statement {
        assert(cache.running == null);
        assert(text.len > 0);
        assert(text.len <= proto.sql_max);
        assert(cache.given.count == 0);
        const statement = cache.kept.get(.{ .text = text, .by = by }) orelse return null;
        // Pair: `end` reset it.
        assert(c.sqlite3_stmt_busy(statement.stmt) == 0);
        cache.running = statement;
        return statement;
    }

    /// `stmt` was just prepared from `text`, which `begin` did not find,
    /// and reads and writes `sets`. The cache's from here: kept when it
    /// can be, and its run has begun (`end`).
    pub fn begin_prepared(
        cache: *StatementCache,
        text: []const u8,
        by: authorizer.By,
        stmt: *c.sqlite3_stmt,
        sets: TableSets,
    ) *Statement {
        assert(cache.running == null);
        assert(cache.given.count == 0);
        assert(by != .script);
        const text_kept = std.mem.span(@as([*:0]const u8, c.sqlite3_sql(stmt)));
        assert(text_kept.len <= text.len);
        const statement: Statement = .{
            .stmt = stmt,
            .sets = sets,
            .text_len = @intCast(text_kept.len),
            .by = by,
        };
        cache.running = if (cache.keeps(text, &statement)) running: {
            const place = cache.kept.upsert(.{ .text = text, .by = by }, &statement);
            // Pair: `begin` did not find it.
            assert(place.updated == .insert);
            if (place.evicted) |*evicted| finalize(evicted);
            break :running &cache.kept.values[place.index];
        } else running: {
            cache.unkept = statement;
            break :running &cache.unkept;
        };
        return cache.running.?;
    }

    /// Whether the statement may be kept. Not one SQLite prepared from a
    /// part of the text (the first statement of several, or what is
    /// before a comment that follows its semicolon): it keeps that part,
    /// so the text could not be compared whole.
    fn keeps(cache: *const StatementCache, text: []const u8, statement: *const Statement) bool {
        if (sqlite.test_hooks and cache.test_keep_none) return false;
        if (statement.text_len != text.len) return false;
        const size = c.sqlite3_stmt_status(statement.stmt, c.SQLITE_STMTSTATUS_MEMUSED, 0);
        assert(size > 0);
        return size <= statement_size_max;
    }

    /// The running statement's next parameter was just given a value of
    /// this type: every one, in order, before its first step.
    pub fn bound(cache: *StatementCache, tag: proto.TypeTag) void {
        assert(cache.running != null);
        assert(cache.given.count < proto.parameters_max);
        switch (tag) {
            .text, .blob => cache.given.bytes.set(cache.given.count),
            .integer, .float, .null => {},
        }
        cache.given.count += 1;
    }

    /// Before the first step: this run gave the statement every parameter
    /// it has. One left out would be the number the run before it was
    /// given. Pair: `bind_raw_params` refused any other count.
    pub fn given_assert(cache: *const StatementCache) void {
        const statement = cache.running.?;
        assert(cache.given.count == c.sqlite3_bind_parameter_count(statement.stmt));
    }

    /// The statement's run is over, however it ended, its last row read:
    /// it holds no transaction open and no text or blob of the request's.
    ///
    /// The texts and blobs are cleared because their bytes are the
    /// request's: a kept statement would hold them, as large as they
    /// were, until the next run of its text.
    ///
    /// Numbers are left. Since SQLite 3.54 the plan of a join, or of a
    /// query with an order, may depend on whether a number compared with
    /// `=` is 0 or 1, and clearing such a one has the statement prepared
    /// again at its next run, as it always was for a number in LIMIT.
    /// With all of them cleared (3.55.0, 1 January 2027, on a rented
    /// machine), `WHERE flag = ?1 ORDER BY id LIMIT 10` given 1 was
    /// answered 22% fewer times a second than with 3.49.2. A number
    /// takes no memory of its own, and no run sees it (`given_assert`).
    ///
    /// A NULL stays the NULL that clearing made of every value.
    pub fn end(cache: *StatementCache, statement: *Statement) void {
        assert(cache.running == statement);
        cache.running = null;
        // Gives back the error of the last step, when that failed: the
        // step's caller was told then. It is reset all the same.
        _ = c.sqlite3_reset(statement.stmt);
        var bytes = cache.given.bytes.iterate();
        while (bytes.next()) |index| {
            const cleared = c.sqlite3_bind_null(statement.stmt, @intCast(index + 1));
            assert(cleared == c.SQLITE_OK);
        }
        cache.given = .{};
        assert(c.sqlite3_stmt_busy(statement.stmt) == 0);
        if (statement == &cache.unkept) {
            finalize(statement);
            statement.* = undefined;
        }
    }

    /// Finalize every statement kept, and forget them.
    pub fn finalize_all(cache: *StatementCache) void {
        assert(cache.running == null);
        for (&cache.kept.values, 0..) |*statement, index| {
            if (cache.kept.counts.get(index) > 0) finalize(statement);
        }
        cache.kept.reset();
    }

    fn finalize(statement: *const Statement) void {
        // Pair: its last run was ended, so SQLite has no error to give back.
        const code = c.sqlite3_finalize(statement.stmt);
        assert(code == c.SQLITE_OK);
    }
};
