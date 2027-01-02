//! Tests of `annotation_plans.zig`: what is said of each kind of plan, in
//! the words of the SQLite this repository builds, and that the words do
//! not change with rows, with ANALYZE or from run to run.

const std = @import("std");
const testing = std.testing;

const annotation_audit = @import("annotation_audit.zig");
const annotation_code = @import("annotation_code.zig");
const annotation_migrations = @import("annotation_migrations.zig");
const annotation_plans = @import("annotation_plans.zig");
const audit_facts = @import("audit_facts.zig");
const check_audit_list = @import("check_audit_list.zig");
const diagnostic = @import("build_diagnostic.zig");
const scanner = @import("annotation_scanner.zig");
const sqlite = @import("dte/sqlite.zig");
const c = sqlite.c;

const Database = annotation_migrations.Database;
const Planner = annotation_plans.Planner;

const tables =
    \\CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT COLLATE NOCASE UNIQUE);
    \\CREATE TABLE orders (id BLOB PRIMARY KEY, user_id INTEGER REFERENCES users (id),
    \\  state TEXT, at INTEGER, total INTEGER);
    \\CREATE INDEX orders_of_user ON orders (user_id, at);
    \\CREATE INDEX orders_open ON orders (total) WHERE state = 'open';
    \\CREATE INDEX orders_day ON orders (at / 86400);
    \\CREATE TABLE lines (order_id BLOB, place INTEGER, note TEXT,
    \\  PRIMARY KEY (order_id, place)) WITHOUT ROWID;
    \\CREATE TABLE notes (order_id BLOB REFERENCES orders (id) ON DELETE CASCADE, words TEXT);
    \\CREATE VIEW large AS SELECT o.id, o.user_id FROM orders o WHERE o.total > 100;
    \\CREATE VIEW per_user AS SELECT user_id, count(*) AS n FROM orders GROUP BY user_id;
    \\CREATE TRIGGER renamed AFTER UPDATE OF name ON users BEGIN
    \\  UPDATE notes SET words = new.name WHERE words = old.name; END;
;

/// The lines of one statement on the tables of `schema`, joined by `; `.
fn lines_text(arena: std.mem.Allocator, schema: []const u8, sql: []const u8) ![]const u8 {
    const database = try Database.open(.early);
    defer database.close();

    if (database.script_run(schema) != null) return error.TestSchemaRefused;
    var planner = try Planner.init(arena, database);
    defer planner.deinit();

    return statement_text(&planner, sql);
}

fn statement_text(planner: *Planner, sql: []const u8) ![]const u8 {
    const tokens = try annotation_migrations.tokens_of(planner.arena, sql);
    return std.mem.join(planner.arena, "; ", try planner.lines_of(sql, tokens));
}

const Case = struct {
    sql: []const u8,
    lines: []const u8,
    /// SQLite's own steps, where they are read as something else than a
    /// heading: what `annotation_plans.zig` rests on.
    steps: []const []const u8 = &.{},
};

const cases = [_]Case{
    // One table.
    .{
        .sql = "SELECT * FROM orders WHERE state = ?1",
        .steps = &.{"SCAN orders"},
        .lines = "NOT KNOWN: it is planned by the values it is given",
    },
    .{
        .sql = "SELECT * FROM notes WHERE words = ?1",
        .steps = &.{"SCAN notes"},
        .lines = "reads all of notes",
    },
    .{
        .sql = "SELECT * FROM orders WHERE id = ?1",
        .steps = &.{"SEARCH orders USING INDEX sqlite_autoindex_orders_1 (id=?)"},
        .lines = "finds by orders.id",
    },
    .{
        .sql = "SELECT * FROM users WHERE id = ?1",
        .steps = &.{"SEARCH users USING INTEGER PRIMARY KEY (rowid=?)"},
        .lines = "finds by users.id",
    },
    .{
        .sql = "SELECT * FROM users WHERE id > ?1 AND id < ?2",
        .steps = &.{"SEARCH users USING INTEGER PRIMARY KEY (rowid>? AND rowid<?)"},
        .lines = "finds by a range of users.id",
    },
    .{
        .sql = "SELECT * FROM notes WHERE rowid = ?1",
        .steps = &.{"SEARCH notes USING INTEGER PRIMARY KEY (rowid=?)"},
        .lines = "finds by notes.rowid",
    },
    .{
        .sql = "SELECT at FROM orders WHERE user_id = ?1",
        .steps = &.{"SEARCH orders USING COVERING INDEX orders_of_user (user_id=?)"},
        .lines = "finds by orders.user_id",
    },
    .{
        .sql = "SELECT * FROM orders WHERE user_id = ?1 AND at >= ?2 AND at < ?3",
        .steps = &.{"SEARCH orders USING INDEX orders_of_user (user_id=? AND at>? AND at<?)"},
        .lines = "finds by orders.user_id, and a range of orders.at",
    },
    .{
        .sql = "SELECT * FROM orders WHERE (user_id, at) > (?1, ?2)",
        .steps = &.{"SEARCH orders USING INDEX orders_of_user ((user_id,at)>(?,?))"},
        .lines = "finds by a range of orders.user_id, orders.at",
    },
    .{
        .sql = "SELECT * FROM orders WHERE state = 'open' AND total = ?1",
        .steps = &.{"SEARCH orders USING INDEX orders_open (total=?)"},
        .lines = "finds by orders.total where state = 'open'",
    },
    .{
        .sql = "SELECT * FROM orders WHERE at / 86400 = ?1",
        .steps = &.{"SEARCH orders USING INDEX orders_day (<expr>=?)"},
        .lines = "finds by orders.<expr>",
    },
    .{
        .sql = "SELECT * FROM lines WHERE order_id = ?1 AND place > 2",
        .steps = &.{"SEARCH lines USING PRIMARY KEY (order_id=? AND place>?)"},
        .lines = "finds by lines.order_id, and a range of lines.place",
    },
    .{ .sql = "SELECT * FROM lines", .steps = &.{"SCAN lines"}, .lines = "reads all of lines" },
    .{
        .sql = "SELECT id FROM orders ORDER BY id LIMIT 50",
        .steps = &.{"SCAN orders USING COVERING INDEX sqlite_autoindex_orders_1"},
        .lines = "reads all of orders",
    },
    .{
        .sql = "SELECT max(id) FROM orders",
        .steps = &.{"SEARCH orders USING COVERING INDEX sqlite_autoindex_orders_1"},
        .lines = "reads one row of orders",
    },
    .{
        .sql = "SELECT max(at) FROM orders",
        .steps = &.{"SEARCH orders USING COVERING INDEX orders_of_user"},
        .lines = "reads all of orders, in the order of orders.user_id, orders.at",
    },
    .{
        .sql = "SELECT max(order_id) FROM lines",
        .steps = &.{"SEARCH lines USING PRIMARY KEY"},
        .lines = "reads one row of lines",
    },
    // The same step as `max(words)`, which reads every row.
    .{
        .sql = "SELECT coalesce(max(id), 0) + 1 AS next FROM users",
        .steps = &.{"SEARCH users"},
        .lines = "reads one row of users",
    },
    .{
        .sql = "SELECT max(words) FROM notes",
        .steps = &.{"SEARCH notes"},
        .lines = "reads all of notes",
    },
    // An OR of two indexes.
    .{
        .sql = "SELECT * FROM orders WHERE id = ?1 OR user_id = ?2",
        .steps = &.{
            "MULTI-INDEX OR",
            "INDEX 1",
            "SEARCH orders USING INDEX sqlite_autoindex_orders_1 (id=?)",
            "INDEX 2",
            "SEARCH orders USING INDEX orders_of_user (user_id=?)",
        },
        .lines = "finds by orders.id; finds by orders.user_id",
    },
    // Sorting.
    .{
        .sql = "SELECT * FROM notes ORDER BY words",
        .steps = &.{ "SCAN notes", "USE TEMP B-TREE FOR ORDER BY" },
        .lines = "reads all of notes; sorts for ORDER BY",
    },
    .{
        .sql = "SELECT * FROM orders WHERE user_id = ?1 ORDER BY at, total",
        .steps = &.{
            "SEARCH orders USING INDEX orders_of_user (user_id=?)",
            "USE TEMP B-TREE FOR LAST TERM OF ORDER BY",
        },
        .lines = "finds by orders.user_id; sorts for the last term of ORDER BY",
    },
    .{
        .sql = "SELECT * FROM orders WHERE user_id = ?1 ORDER BY at, total, state",
        .steps = &.{
            "SEARCH orders USING INDEX orders_of_user (user_id=?)",
            "USE TEMP B-TREE FOR LAST 2 TERMS OF ORDER BY",
        },
        .lines = "finds by orders.user_id; sorts for the last 2 terms of ORDER BY",
    },
    .{
        .sql = "SELECT words, count(DISTINCT order_id) FROM notes GROUP BY words",
        .steps = &.{
            "SCAN notes", "USE TEMP B-TREE FOR GROUP BY", "USE TEMP B-TREE FOR count(DISTINCT)",
        },
        .lines = "reads all of notes; sorts for GROUP BY; sorts for count(DISTINCT)",
    },
    .{
        .sql = "SELECT DISTINCT words FROM notes",
        .steps = &.{ "SCAN notes", "USE TEMP B-TREE FOR DISTINCT" },
        .lines = "reads all of notes; sorts for DISTINCT",
    },
    .{
        .sql = "SELECT words FROM notes UNION SELECT name FROM users",
        .steps = &.{
            "MERGE (UNION)",                "LEFT",
            "SCAN notes",                   "USE TEMP B-TREE FOR ORDER BY",
            "RIGHT",                        "SCAN users",
            "USE TEMP B-TREE FOR ORDER BY",
        },
        .lines = "reads all of notes; sorts for UNION; reads all of users",
    },
    .{
        .sql = "SELECT words FROM notes EXCEPT SELECT name FROM users ORDER BY 1",
        .lines = "reads all of notes; sorts for ORDER BY; reads all of users",
    },
    // Joins, and what a query makes for itself.
    .{
        .sql = "SELECT * FROM notes AS n LEFT JOIN orders o ON o.id = n.order_id",
        .steps = &.{
            "SCAN n", "SEARCH o USING INDEX sqlite_autoindex_orders_1 (id=?) LEFT-JOIN",
        },
        .lines = "reads all of notes; finds by orders.id",
    },
    .{
        .sql = "SELECT * FROM notes a JOIN notes b ON a.words = b.words",
        .steps = &.{
            "SCAN a",
            "SEARCH b USING AUTOMATIC COVERING INDEX (words=?)",
        },
        .lines = "reads all of notes; " ++
            "reads all of notes, to make an index by notes.words for this query alone",
    },
    .{
        .sql = "SELECT * FROM orders a JOIN orders b ON a.at = b.at",
        .steps = &.{
            "SCAN a",
            "BLOOM FILTER ON b (at=?)",
            "SEARCH b USING AUTOMATIC COVERING INDEX (at=?)",
        },
        .lines = "reads all of orders; " ++
            "reads all of orders, to make an index by orders.at for this query alone",
    },
    .{
        .sql = "SELECT * FROM users WHERE id IN (SELECT value FROM json_each(?1))",
        .steps = &.{
            "SEARCH users USING INTEGER PRIMARY KEY (rowid=?)", "LIST SUBQUERY 1",
            "SCAN json_each VIRTUAL TABLE INDEX 1:",
        },
        .lines = "finds by users.id",
    },
    .{
        .sql = "SELECT * FROM notes WHERE words IN (SELECT value FROM json_each(?1))",
        .steps = &.{
            "SCAN notes",                            "LIST SUBQUERY 1",
            "SCAN json_each VIRTUAL TABLE INDEX 1:", "CREATE BLOOM FILTER",
        },
        .lines = "reads all of notes",
    },
    .{
        .sql = "SELECT * FROM notes, json_each(?1) AS given WHERE words = given.value",
        .lines = "reads all of notes",
    },
    .{
        .sql = "SELECT * FROM notes WHERE order_id IN (SELECT id FROM orders)",
        .steps = &.{
            "SCAN notes", "USING INDEX sqlite_autoindex_orders_1 FOR IN-OPERATOR",
        },
        .lines = "reads all of notes; finds by orders.id",
    },
    .{
        .sql = "SELECT * FROM notes WHERE length(words) IN (SELECT id FROM users)",
        .steps = &.{ "SCAN notes", "USING ROWID SEARCH ON TABLE users FOR IN-OPERATOR" },
        .lines = "reads all of notes; finds by users.id",
    },
    .{
        .sql = "SELECT name, (SELECT count(*) FROM notes WHERE words = u.name) FROM users u",
        .steps = &.{ "SCAN u", "CORRELATED SCALAR SUBQUERY 1", "SCAN notes" },
        .lines = "reads all of users; reads all of notes",
    },
    .{
        .sql = "SELECT * FROM (SELECT words, count(*) AS n FROM notes GROUP BY words) AS t " ++
            "WHERE n > 1",
        .steps = &.{ "CO-ROUTINE t", "SCAN notes", "USE TEMP B-TREE FOR GROUP BY", "SCAN t" },
        .lines = "reads all of notes; sorts for GROUP BY",
    },
    .{
        .sql = "WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 9) " ++
            "SELECT * FROM n AS m",
        .lines = "",
    },
    // A column named as a table is.
    .{
        .sql = "SELECT id, (SELECT count(*) FROM lines WHERE lines.order_id = orders.id) " ++
            "AS lines FROM orders WHERE id = ?1",
        .lines = "finds by orders.id; finds by lines.order_id",
    },
    .{
        .sql = "UPDATE orders SET total = 1 WHERE id = ?1 " ++
            "RETURNING (SELECT count(*) FROM lines WHERE order_id = ?1) AS lines",
        .lines = "finds by orders.id; finds by lines.order_id",
    },
    .{
        .sql = "SELECT * FROM (SELECT words, count(*) AS n FROM notes GROUP BY words) AS lines " ++
            "WHERE n > 1",
        .lines = "NOT KNOWN: SQLite says `SCAN lines` of it, which is not read here",
    },
    .{
        .sql = "SELECT * FROM users JOIN (SELECT words, count(*) AS n FROM notes " ++
            "GROUP BY words) AS lines ON n = users.id",
        .lines = "NOT KNOWN: SQLite says `SCAN lines` of it, which is not read here",
    },
    // Views, by the names their SQL gives.
    .{
        .sql = "SELECT * FROM large WHERE user_id = ?1",
        .steps = &.{"SEARCH o USING INDEX orders_of_user (user_id=?)"},
        .lines = "finds by orders.user_id",
    },
    .{
        .sql = "SELECT * FROM per_user AS p WHERE n > 1",
        .steps = &.{
            "CO-ROUTINE per_user", "SCAN orders USING COVERING INDEX orders_of_user", "SCAN p",
        },
        .lines = "reads all of orders",
    },
    // Writes, with what they set off.
    .{ .sql = "INSERT INTO notes VALUES (?1, ?2)", .lines = "" },
    .{
        .sql = "UPDATE orders SET state = 'paid' WHERE id = ?1",
        .lines = "finds by orders.id",
    },
    .{
        .sql = "UPDATE users SET name = ?2 WHERE id = ?1",
        .steps = &.{
            "SEARCH users USING INTEGER PRIMARY KEY (rowid=?)", "-- TRIGGER renamed", "SCAN notes",
        },
        .lines = "finds by users.id; reads all of notes",
    },
    .{
        .sql = "DELETE FROM orders WHERE id = ?1",
        .lines = "finds by orders.id; reads all of notes",
    },
    // One name, two things.
    .{
        .sql = "WITH notes AS (SELECT * FROM users) SELECT * FROM notes",
        .lines = "reads all of users",
    },
    .{
        .sql = "WITH notes AS (SELECT name, count(*) AS n FROM users GROUP BY name) " ++
            "SELECT * FROM notes WHERE n > 1",
        .lines = "NOT KNOWN: SQLite says `SCAN notes` of it, which is not read here",
    },
    .{
        .sql = "SELECT (SELECT count(*) FROM notes x WHERE x.words = ?1), x.* FROM users x",
        .lines = "NOT KNOWN: SQLite says `SCAN x` of it, which is not read here",
    },
};

test "plans: SQLite's words, and what is said of each" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const database = try Database.open(.early);
    defer database.close();

    try testing.expect(database.script_run(tables) == null);
    var planner = try Planner.init(arena, database);
    defer planner.deinit();

    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.sql});
        if (case.steps.len > 0) {
            const explain = try std.mem.concat(arena, u8, &.{ "EXPLAIN QUERY PLAN ", case.sql });
            const made = planner.databases[0];
            const steps = try annotation_plans.steps_of(arena, made, explain, &.{}, &.{});
            try testing.expectEqualStrings(
                try std.mem.join(arena, "\n", case.steps),
                try std.mem.join(arena, "\n", steps),
            );
        }
        try testing.expectEqualStrings(case.lines, try statement_text(&planner, case.sql));
    }
}

/// What a `max` or a `min` is said to read, and whether it reads more
/// where there are more rows: SQLite is made to run it.
const extremes = [_]struct { sql: []const u8, one_row: bool }{
    .{ .sql = "SELECT max(id) FROM t", .one_row = true },
    .{ .sql = "SELECT min(id) FROM t", .one_row = true },
    .{ .sql = "SELECT max(rowid), name FROM main.t;", .one_row = true },
    .{ .sql = "SELECT max(x.\"id\") FROM t AS x", .one_row = true },
    .{ .sql = "SELECT max(a) FROM t x", .one_row = true },
    .{ .sql = "SELECT min(a) FROM t", .one_row = true },
    .{ .sql = "SELECT max(down) FROM t", .one_row = true },
    .{ .sql = "SELECT min(down) FROM t", .one_row = true },
    .{ .sql = "SELECT max(p) FROM w", .one_row = true },
    .{ .sql = "SELECT min(p) FROM w", .one_row = true },
    .{ .sql = "SELECT max(0, (SELECT coalesce(max(id), 0) FROM t))", .one_row = true },
    .{ .sql = "SELECT 1 AS n WHERE 1 < (SELECT max(id) FROM t) ", .one_row = true },
    .{ .sql = "SELECT (SELECT max(id) FROM t), (SELECT min(p) FROM w)", .one_row = true },
    // A condition, a join: the first row may not be the one.
    .{ .sql = "SELECT max(id) FROM t WHERE c = 'none'", .one_row = false },
    .{ .sql = "SELECT max(t.id) FROM t JOIN w ON w.q = t.c", .one_row = false },
    .{ .sql = "SELECT max(id) FILTER (WHERE c = 'none') FROM t", .one_row = false },
    // No order that helps.
    .{ .sql = "SELECT max(c) FROM t", .one_row = false },
    .{ .sql = "SELECT max(b) FROM t", .one_row = false },
    .{ .sql = "SELECT max(q) FROM w", .one_row = false },
    .{ .sql = "SELECT max(id + 0) FROM t", .one_row = false },
    // The index is in the order of another collation than the column's.
    .{ .sql = "SELECT max(name) FROM t", .one_row = false },
    // One that reads a row and one that reads all, of one table.
    .{ .sql = "SELECT (SELECT max(id) FROM t), (SELECT max(c) FROM t)", .one_row = false },
    .{ .sql = "SELECT max(id), max(a) FROM t", .one_row = false },
};

test "plans: a max said to read one row reads no more of a larger table" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const empty =
        \\CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER, b INTEGER, c TEXT, name TEXT,
        \\  down INTEGER);
        \\CREATE INDEX t_ab ON t (a, b);
        \\CREATE INDEX t_name ON t (name COLLATE NOCASE);
        \\CREATE INDEX t_down ON t (down DESC);
        \\CREATE TABLE w (p INTEGER, q TEXT, PRIMARY KEY (p)) WITHOUT ROWID;
    ;
    const rows =
        \\WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {d})
        \\  INSERT INTO t SELECT i, i, i, 'c' || i, 'n' || i, i FROM n;
        \\WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {d})
        \\  INSERT INTO w SELECT i, 'c' || i FROM n;
    ;
    var databases: [2]Database = undefined;
    for (&databases, [_]u32{ 10, 1_000 }) |*database, count| {
        database.* = try Database.open(.early);
        errdefer database.close();
        const filled = try std.fmt.allocPrint(arena, empty ++ rows, .{ count, count });
        try testing.expect(database.script_run(filled) == null);
    }
    defer for (databases) |database| database.close();

    for (extremes) |extreme| {
        errdefer std.debug.print("{s}\n", .{extreme.sql});
        const few = try work_of(databases[0], extreme.sql);
        const many = try work_of(databases[1], extreme.sql);
        // A row takes some instructions at the least.
        try testing.expectEqual(extreme.one_row, many < few + 990);
        const lines = try lines_text(arena, empty, extreme.sql);
        const all = std.mem.indexOf(u8, lines, "reads all of") != null;
        try testing.expectEqual(!extreme.one_row, all);
        try testing.expectEqual(extreme.one_row, std.mem.startsWith(u8, lines, "reads one row of"));
    }
}

/// The instructions SQLite runs for the statement.
fn work_of(database: Database, sql: []const u8) !i64 {
    var stmt: ?*c.sqlite3_stmt = null;
    const code = c.sqlite3_prepare_v2(database.db, sql.ptr, @intCast(sql.len), &stmt, null);
    if (code != c.SQLITE_OK) return error.TestStatementRefused;
    defer _ = c.sqlite3_finalize(stmt);

    while (c.sqlite3_step(stmt) == c.SQLITE_ROW) {}
    return c.sqlite3_stmt_status(stmt, c.SQLITE_STMTSTATUS_VM_STEP, 0);
}

test "plans: a step that is not one known here whole claims nothing" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const database = try Database.open(.early);
    defer database.close();

    try testing.expect(database.script_run(tables) == null);
    var planner = try Planner.init(arena, database);
    defer planner.deinit();

    const known = "SEARCH orders USING INDEX orders_of_user (user_id=? AND at>?)";
    const line = try planner.lines_read(&.{}, &.{known});
    try testing.expectEqualStrings("finds by orders.user_id, and a range of orders.at", line[0]);
    for ([_][]const u8{
        "",
        "SCAN",
        "SCAN TABLE orders",
        "SCAN orders (~10 rows)",
        "SCAN nothing",
        "SCAN orders BACKWARDS",
        "SCAN orders VIRTUAL TABLE INDEX 1:",
        "SEARCH orders USING INDEX orders_of_use (user_id=?)",
        "SEARCH orders USING INDEX orders_of_user (at=?)",
        "SEARCH orders USING INDEX orders_of_user (at=? AND user_id=?)",
        "SEARCH orders USING INDEX orders_of_user (user_id>? AND at=?)",
        "SEARCH orders USING INDEX orders_of_user (ANY(user_id) AND at=?)",
        "SEARCH orders USING INDEX orders_of_user (user_id=?",
        "SEARCH orders USING INDEX orders_of_user ()",
        "SEARCH orders USING INDEX orders_of_user (user_id~?)",
        "SEARCH orders USING INDEX orders_of_user ((user_id,at)>(?))",
        "SEARCH users USING INDEX orders_of_user (user_id=?)",
        "SEARCH orders USING PRIMARY KEY (id=?)x",
        "SEARCH users USING INTEGER PRIMARY KEY (id=?)",
        "SEARCH notes USING AUTOMATIC COVERING INDEX (wrds=?)",
        "SEARCH orders USING HASH INDEX (id=?)",
        "USING INDEX nothing FOR IN-OPERATOR",
        "USE TEMP B-TREE FOR SOMETHING",
        "USE TEMP B-TREE FOR LAST x TERMS OF ORDER BY",
        "WINDOW USING TEMP B-TREE",
        "UNION USING TEMP B-TREE",
        "SCALAR SUBQUERY one",
        "PARALLEL SCAN",
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step});
        // Nothing is said beside it either, of a step that is known.
        const lines = try planner.lines_read(&.{}, &.{ known, step });
        try testing.expectEqual(@as(usize, 1), lines.len);
        try testing.expect(std.mem.startsWith(u8, lines[0], "NOT KNOWN: SQLite says `"));
    }
}

test "plans: neither rows nor ANALYZE change what is said" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const empty =
        \\CREATE TABLE t (a INTEGER, b INTEGER, c TEXT);
        \\CREATE INDEX t_ab ON t (a, b);
    ;
    // One value of `a` in all of them: with that counted, SQLite looks for
    // `b` under each `a`, or reads the table.
    const full = empty ++
        \\WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
        \\  INSERT INTO t SELECT 1, i, 'x' FROM n;
        \\ANALYZE;
    ;
    const database = try Database.open(.early);
    defer database.close();

    try testing.expect(database.script_run(full) == null);
    const queries = [_][2][]const u8{
        .{ "SELECT * FROM t WHERE b = ?1", "reads all of t" },
        .{ "SELECT * FROM t WHERE a = ?1", "finds by t.a" },
    };
    for (queries, 0..) |query, index| {
        const explain = try std.mem.concat(arena, u8, &.{ "EXPLAIN QUERY PLAN ", query[0] });
        const steps = try annotation_plans.steps_of(arena, database, explain, &.{}, &.{});
        if (index == 0) {
            // The counts do change SQLite's plan: this test sees them.
            const skipping = "SEARCH t USING INDEX t_ab (ANY(a) AND b=?)";
            try testing.expectEqualStrings(skipping, steps[0]);
        }
        try testing.expectEqualStrings(query[1], try lines_text(arena, empty, query[0]));
        try testing.expectEqualStrings(query[1], try lines_text(arena, full, query[0]));
    }
}

test "plans: two indexes that serve a query alike, in whichever order they were made" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const table = "CREATE TABLE t (a INTEGER, b INTEGER, c TEXT);";
    const a = "CREATE INDEX by_a ON t (a);";
    const b = "CREATE INDEX by_b ON t (b);";
    const both = "SELECT * FROM t WHERE a = ?1 AND b = ?2";
    const expected = "NOT KNOWN: finds by t.a; or finds by t.b: two indexes serve it alike";
    try testing.expectEqualStrings(expected, try lines_text(arena, table ++ a ++ b, both));
    try testing.expectEqualStrings(expected, try lines_text(arena, table ++ b ++ a, both));
    // Two that lead to the same rows by the same column are one fact.
    const longer = "CREATE INDEX by_a_c ON t (a, c);";
    const one = "SELECT * FROM t WHERE a = ?1";
    const alike = try lines_text(arena, table ++ a ++ longer, one);
    try testing.expectEqualStrings("finds by t.a", alike);
}

test "plans: a value that changes the plan, and one that cannot" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const unknown = "NOT KNOWN: it is planned by the values it is given";
    for ([_][2][]const u8{
        // `email` has an index a pattern can use; `name` and `words` do not.
        .{ "SELECT * FROM users WHERE email LIKE ?1", unknown },
        .{ "SELECT * FROM users WHERE email LIKE 'a%'", "finds by a range of users.email" },
        .{ "SELECT * FROM users WHERE email LIKE '%a'", "reads all of users" },
        .{ "SELECT * FROM notes WHERE words LIKE ?1 LIMIT ?2 OFFSET ?3", "reads all of notes" },
        .{
            "SELECT * FROM notes WHERE words LIKE ?1 ORDER BY words LIMIT ?2",
            "reads all of notes; sorts for ORDER BY",
        },
        // `open` leads to the index of the open orders.
        .{ "SELECT * FROM orders WHERE state = ?1 AND total = ?2", unknown },
        .{ "SELECT * FROM orders WHERE state = 'paid' AND total = ?1", "reads all of orders" },
        // More parameters than are tried.
        .{
            "SELECT * FROM notes WHERE words LIKE ?1 AND words LIKE ?2 AND words LIKE ?3 " ++
                "AND words LIKE ?4 AND words LIKE ?5",
            unknown,
        },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqualStrings(case[1], try lines_text(arena, tables, case[0]));
    }
}

// =====================================================================
// A handler file's queries
// =====================================================================

const handlers =
    \\// [route] .buy
    \\// match POST /buy/:id
    \\export function route(req) { return { id: req.params.id }; }
    \\// [prefetch] .buy
    \\export function prefetch(ctx, db) {
    \\  return {
    \\    order: db.query("SELECT * FROM orders WHERE id = ?1", [ctx.id]),
    \\    "mine": db.queryAll(`SELECT * FROM orders
    \\      WHERE user_id = ?1 ORDER BY total LIMIT 9`, [ctx.user]),
    \\  };
    \\}
    \\// [handle] .buy
    \\export function handle(ctx, db) {
    \\  db.execute("INSERT INTO notes VALUES (?1, 'bought')", [ctx.id], { rows: 1 });
    \\  if (/"/.test(ctx.id)) {
    \\    db.execute("UPDATE orders SET total = 1 WHERE id = ?1", [ctx.id], { rows: 1 });
    \\    db.execute("UPDATE orders SET total = 2 WHERE user_id = ?1", [ctx.user], { rows: "any" });
    \\  }
    \\  return "ok";
    \\}
    \\// [render] .buy
    \\export function render(ctx, page) { page.html("", {}); }
    \\// [worker] .charge
    \\// timeout 5s
    \\// failed .charge_failed
    \\export async function charge(ctx, db) {
    \\  const total = (await db.query("SELECT total FROM orders WHERE id = ?1", [ctx.id])).total;
    \\  const words = String(await db.query("SELECT words FROM notes LIMIT 1", []));
    \\}
    \\// [prefetch] .charge_failed
    \\export function prefetch_failed() { return {}; }
    \\// [handle] .charge_failed
    \\export function failed(ctx, db) { return "ok"; }
    \\
;

fn facts_of(arena: std.mem.Allocator, schema: []const u8) !audit_facts.Facts {
    const path = "./src/t.ts";
    var annotations = std.ArrayList(scanner.Annotation).init(arena);
    var diagnostics: diagnostic.List = .{};
    const files = [_]scanner.FileRecord{.{ .path = path, .content = handlers }};
    const code = try annotation_code.code_read(arena, path, handlers);
    _ = try scanner.file_scan(arena, &diagnostics, 0, code.code, path, &annotations);
    try diagnostic.expect_errors(&files, &diagnostics, &.{});
    var statuses = std.ArrayList(scanner.OperationStatuses).init(arena);
    for (annotations.items) |*ann| if (ann.phase == .execute) try statuses.append(.{
        .operation = ann.operation,
        .statuses = &.{"ok"},
    });
    return annotation_audit.facts_of(
        arena,
        annotations.items,
        &.{code},
        &files,
        statuses.items,
        schema,
        &.{},
    );
}

fn queries_text(arena: std.mem.Allocator, facts: *const audit_facts.Facts) ![]const u8 {
    var text: std.ArrayListUnmanaged(u8) = .empty;
    for (facts.queries) |*query| {
        try testing.expectEqualStrings("src/t.ts", query.file);
        try text.writer(arena).print("{s} {s}: {s}\n", .{ query.action, query.name, query.how });
    }
    return text.items;
}

test "plans: every query of a file, by the name the code gives it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const expected =
        \\buy order: finds by orders.id
        \\buy mine: finds by orders.user_id
        \\buy mine: sorts for ORDER BY
        \\buy UPDATE orders: finds by orders.id
        \\buy UPDATE orders #2: finds by orders.user_id
        \\charge total: finds by orders.id
        \\charge SELECT: reads all of notes
        \\
    ;
    try testing.expectEqualStrings(expected, try queries_text(arena, &try facts_of(arena, tables)));
    // Again, the same.
    try testing.expectEqualStrings(expected, try queries_text(arena, &try facts_of(arena, tables)));
}

/// `audit.txt` of the file's facts, no test having run.
fn list_text(arena: std.mem.Allocator, schema: []const u8) ![]const u8 {
    const facts = try facts_of(arena, schema);
    const seen: check_audit_list.Seen = .{ .asserts = &.{} };
    try testing.expectEqual(@as(usize, 0), facts.asserts.len);
    const lines = try check_audit_list.lines_make(arena, &facts, &seen);
    const text = try check_audit_list.text_of(arena, lines);
    // A list accepted before there were such lines, or with others, waits
    // for nobody.
    const difference = try check_audit_list.compare(arena, &facts, "", lines);
    try testing.expect(difference.none());
    return text;
}

test "plans: an index dropped is the same line of the list with another end" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const index = "CREATE INDEX orders_of_user ON orders (user_id, at);";
    const dropped = try std.mem.replaceOwned(u8, arena, tables, index, "");
    try testing.expect(dropped.len < tables.len);
    const text = try list_text(arena, tables);
    try testing.expectEqualStrings(text, try list_text(arena, tables));

    // As `git diff` shows it: every other line is as it was.
    var before = std.mem.splitScalar(u8, text, '\n');
    var after = std.mem.splitScalar(u8, try list_text(arena, dropped), '\n');
    var changes: std.ArrayListUnmanaged(u8) = .empty;
    while (before.next()) |was| {
        const is = after.next().?;
        if (std.mem.eql(u8, was, is)) continue;
        try changes.writer(arena).print("-{s}\n+{s}\n", .{ was, is });
    }
    try testing.expect(after.next() == null);
    const mine = "query    buy mine  src/t.ts" ++ " " ** 45;
    const update = "query    buy UPDATE orders #2  src/t.ts" ++ " " ** 33;
    try testing.expectEqualStrings("-" ++ mine ++ "finds by orders.user_id\n" ++
        "+" ++ mine ++ "reads all of orders\n" ++
        "-" ++ update ++ "finds by orders.user_id\n" ++
        "+" ++ update ++ "reads all of orders\n", changes.items);
}
