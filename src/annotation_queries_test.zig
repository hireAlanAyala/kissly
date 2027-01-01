//! Tests of `annotation_queries.zig`: a project of handler files and
//! tables, scanned and checked as `kissly build` does, for each
//! statement SQLite cannot prepare on them, and for those it can, which
//! are never refused. The gates scan this repository's own projects with
//! it (`ci -- scan`, the example's build).

const std = @import("std");
const testing = std.testing;

const annotation_migrations = @import("annotation_migrations.zig");
const annotation_queries = @import("annotation_queries.zig");
const diagnostic = @import("build_diagnostic.zig");
const examples = @import("build_diagnostic_examples.zig");
const scanner = @import("annotation_scanner.zig");

const Kind = diagnostic.Kind;
const Source = annotation_migrations.Source;

const Project = struct {
    path: []const u8 = "src/orders.ts",
    source: []const u8,
    schema: ?[]const u8 = schema,
    /// Null: one, `schema.sql` itself.
    migrations: ?[]const Source = null,
    /// A Zig project's, whose actions run beside the server.
    zig_in_process: bool = false,
};

const Built = struct {
    diagnostics: diagnostic.List = .{},
    files: std.ArrayList(diagnostic.File),

    fn text(built: *Built, arena: std.mem.Allocator) ![]const u8 {
        var out = std.ArrayList(u8).init(arena);
        try diagnostic.write(out.writer(), built.files.items, &built.diagnostics, 0);
        return out.items;
    }
};

fn build(arena: std.mem.Allocator, project: Project) !Built {
    var built: Built = .{ .files = std.ArrayList(diagnostic.File).init(arena) };
    var annotations = std.ArrayList(scanner.Annotation).init(arena);
    try built.files.append(.{ .path = project.path, .content = project.source });
    _ = try scanner.scan_file_content(
        arena,
        &built.diagnostics,
        0,
        project.source,
        "//",
        project.path,
        &annotations,
    );
    const input: annotation_migrations.Input = if (project.schema) |sql| .{
        .schema = sql,
        .migrations = project.migrations orelse
            try arena.dupe(Source, &.{.{ .name = "0001_initial.sql", .bytes = sql }}),
    } else .none;
    const tables = try annotation_migrations.check(
        arena,
        &built.diagnostics,
        &built.files,
        input,
        "",
    ) orelse return built;
    defer tables.made.close();

    const items = annotations.items;
    for (items) |*ann| ann.zig_in_process = project.zig_in_process;
    const code: scanner.CodeRecord = .{ .path = project.path, .code = project.source };
    const files = built.files.items;
    try annotation_queries.check(arena, &built.diagnostics, items, &.{code}, files, tables);
    return built;
}

const orders = "CREATE TABLE orders (id TEXT PRIMARY KEY, total INTEGER, state TEXT);\n";
const stock = "CREATE TABLE stock (id TEXT PRIMARY KEY, n INTEGER);\n";
const schema = orders ++ stock;

fn prefetch(comptime call: []const u8) []const u8 {
    return "// [prefetch] .get_order\nexport function prefetch(ctx, db) {\n" ++
        "  return { order: " ++ call ++ " };\n}\n";
}

fn handle(comptime call: []const u8) []const u8 {
    return "// [handle] .place_order\nexport function handle(ctx, db) {\n" ++
        "  " ++ call ++ ";\n  return \"ok\";\n}\n";
}

fn worker(comptime call: []const u8) []const u8 {
    return "// [worker] .send\n// timeout 5s\n// failed .send_failed\n" ++
        "export async function send(ctx, db) {\n  await " ++ call ++ ";\n}\n";
}

fn worker_zig(comptime sql: []const u8) []const u8 {
    return "// [worker] .send\n// timeout 5s\n// failed .send_failed\n" ++
        "pub fn send(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {\n" ++
        "    _ = db.query(Row, \"" ++ sql ++ "\", .{ctx.id});\n}\n";
}

const Case = struct {
    project: Project,
    kind: Kind,
    /// What the refusal says, whole lines or parts of them.
    says: []const []const u8,
    lacks: []const []const u8 = &.{},
};

fn effect_ts(comptime function: []const u8, comptime kind: Kind) Case {
    return effect(function, kind, .{
        .source = prefetch(
            "db.queryAll(\"SELECT id FROM orders WHERE id > " ++ function ++ "\", [])",
        ),
    }, " --> src/orders.ts:3:");
}

fn effect_zig(comptime function: []const u8, comptime kind: Kind) Case {
    return effect(function, kind, .{
        .path = "handlers/orders.zig",
        .source = "// [prefetch] .get_order\n" ++
            "pub fn prefetch(storage: anytype, msg: *const t.Message) ?Prefetch {\n" ++
            "    return .{ .row = storage.query(t.Order, \"SELECT id FROM orders " ++
            "WHERE id > " ++ function ++ ";\", .{}) };\n}\n",
    }, " --> handlers/orders.zig:3:");
}

fn effect(
    comptime function: []const u8,
    comptime kind: Kind,
    comptime project: Project,
    comptime place: []const u8,
) Case {
    const end = comptime std.mem.indexOfScalar(u8, function, '(') orelse function.len;
    return .{
        .kind = kind,
        .project = project,
        .says = &.{
            place,
            " " ++ "^" ** end ++ " `",
            if (kind == .sql_clock_read) "` reads the clock\n" else "` draws randomness\n",
            if (kind == .sql_clock_read) "`ctx.now`" else "`ctx.random`",
        },
    };
}

const cases = [_]Case{
    // The place, through a template's lines and escapes.
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .source = prefetch("db.queryAll(`\n    SELECT id,\n" ++
                "      \\u0074otl FROM orders`, [])"),
        },
        .says = &.{
            " --> src/orders.ts:5:7\n",
            "5 |       \\u0074otl FROM orders`, []) };\n" ++
                "  |       ^^^^^^^^^ no column `totl`; there is `orders.total`\n",
        },
    },
    // A letter of two bytes before it, and an escaped quote.
    .{
        .kind = .sql_column_unknown,
        .project = .{ .source = prefetch("db.query('SELECT \\'\u{e9}\\', totl FROM orders', [])") },
        .says = &.{" --> src/orders.ts:3:43\n"},
    },
    // Each kind of statement, and of name.
    .{
        .kind = .sql_column_unknown,
        .project = .{ .source = handle(
            "db.execute(\"UPDATE orders SET stat = 'x' WHERE id = ?1\", [ctx.id], { rows: 1 })",
        ) },
        .says = &.{ ":3:33\n", "^^^^ no column `stat`; there is `orders.state`" },
    },
    .{
        .kind = .sql_column_unknown,
        .project = .{ .source = handle(
            "db.execute(\"INSERT INTO orders (id, totl) VALUES (?1, 1)\", [ctx.id], {})",
        ) },
        .says = &.{ ":3:39\n", "no column `totl`; there is `orders.total`" },
    },
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .source = worker("db.query(" ++
                "\"SELECT o.totl FROM orders o WHERE \\\"totl\\\" > 1\", [])"),
        },
        .says = &.{ ":5:28\n", "there is `orders.total`", "in: [worker] .send" },
    },
    // No near name: the columns of the statement's tables, and no other's.
    .{
        .kind = .sql_column_unknown,
        .project = .{ .source = prefetch("db.query(\"SELECT weight FROM orders\", [])") },
        .says = &.{
            "^^^^^^ no column `weight`\n",
            "          `orders`, last changed by 0001_initial.sql, has: id, total, state\n",
        },
        .lacks = &.{ "; there is", "`stock`" },
    },
    // Two names as near: neither is offered.
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .source = prefetch("db.query(\"SELECT ab FROM t\", [])"),
            .schema = "CREATE TABLE t (aa, bb);",
        },
        .says = &.{ "no column `ab`\n", "`t`, last changed by 0001_initial.sql, has: aa, bb\n" },
    },
    // A near name that would not make the statement run is not offered.
    .{
        .kind = .sql_column_unknown,
        .project = .{ .source = prefetch("db.query(\"SELECT totl, wieght FROM orders\", [])") },
        .says = &.{
            "no column `totl`\n",
            "`orders`, last changed by 0001_initial.sql, has: id, total, state\n",
        },
    },
    .{
        .kind = .sql_table_unknown,
        .project = .{ .source = prefetch("db.query(\"SELECT id FROM order_s\", [])") },
        .says = &.{"no table `order_s`; there is `orders`"},
    },
    .{
        .kind = .sql_table_unknown,
        .project = .{
            .source = prefetch("db.query(\"SELECT id FROM orders\", [])"),
            .schema = null,
        },
        .says = &.{
            "no table `orders`\n",
            "The project has no tables: there is no `schema.sql`.\n",
        },
    },
    // The migration named is the one that changed the table.
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .source = prefetch("db.query(\"SELECT weight FROM orders\", [])"),
            .migrations = &.{
                .{ .name = "0001_orders.sql", .bytes = orders },
                .{ .name = "0002_stock.sql", .bytes = stock },
            },
        },
        .says = &.{"`orders`, last changed by 0001_orders.sql, has: id, total, state\n"},
    },
    // What the newest migration took away.
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .source = prefetch("db.query(\"SELECT total FROM orders\", [])"),
            .schema = "CREATE TABLE orders (id, cents);",
            .migrations = &.{
                .{ .name = "0001_initial.sql", .bytes = "CREATE TABLE orders (id, total);" },
                .{
                    .name = "0002_cents.sql",
                    .bytes = "ALTER TABLE orders RENAME COLUMN total TO cents;",
                },
            },
        },
        .says = &.{
            "no column `total`\n",
            " --> migrations/0002_cents.sql:1:34\n",
            "^^^^^ the newest migration took it away\n",
            "`orders`, last changed by 0002_cents.sql, has: id, cents\n",
        },
    },
    // A view and a trigger that are themselves wrong.
    .{
        .kind = .sql_not_prepared,
        .project = .{
            .source = prefetch("db.query(\"SELECT total FROM open_orders\", [])"),
            .schema = "CREATE TABLE orders (id); " ++
                "CREATE VIEW open_orders AS SELECT total FROM orders;",
        },
        .says = &.{
            "^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ SQLite's words: no such column: total, " ++
                "in the view `open_orders`\n",
        },
    },
    .{
        .kind = .sql_not_prepared,
        .project = .{
            .source = handle("db.execute(\"INSERT INTO orders (id) VALUES (?1)\", [ctx.id], {})"),
            .schema = "CREATE TABLE orders (id); CREATE TRIGGER counted AFTER INSERT ON orders " ++
                "BEGIN UPDATE counts SET n = n + 1; END;",
        },
        .says = &.{"no such table: main.counts, in a trigger the write runs\n"},
    },
    // SQLite's own words.
    .{
        .kind = .sql_not_prepared,
        .project = .{ .source = prefetch(
            "db.query(\"SELECT id FROM orders WHERE state = \\\"x\\\"\", [])",
        ) },
        .says = &.{"should this be a string literal in single-quotes?"},
    },
    .{
        .kind = .sql_not_prepared,
        .project = .{ .source = prefetch("db.query(\"SELECT totals(id) FROM orders\", [])") },
        .says = &.{"no such function: totals"},
    },
    .{
        .kind = .sql_not_prepared,
        .project = .{ .source = prefetch("db.query(\"SELECT id FROM orders WHERE (\", [])") },
        .says = &.{"SQLite's words: incomplete input"},
    },
    .{
        .kind = .sql_not_prepared,
        .project = .{
            .source = handle("db.execute(\"INSERT INTO stock VALUES (?1)\", [ctx.id], {})"),
        },
        .says = &.{"table stock has 2 columns but 1 values were supplied"},
    },
    // The clock and randomness: each function, by a handler in
    // TypeScript and one in Zig.
    effect_ts("CURRENT_TIMESTAMP", .sql_clock_read),
    effect_ts("current_date", .sql_clock_read),
    effect_ts("Current_Time", .sql_clock_read),
    effect_ts("random()", .sql_randomness_drawn),
    effect_ts("randomblob(16)", .sql_randomness_drawn),
    // A date function asks the clock when it is given no time.
    effect_ts("unixepoch()", .sql_clock_read),
    effect_ts("strftime('%s', 'now')", .sql_clock_read),
    effect_ts("julianday('NOW')", .sql_clock_read),
    effect_ts("strftime('%Y')", .sql_clock_read),
    effect_zig("date()", .sql_clock_read),
    effect_zig("datetime('now', '-1 day')", .sql_clock_read),
    effect_zig("CURRENT_TIMESTAMP", .sql_clock_read),
    effect_zig("current_date", .sql_clock_read),
    effect_zig("Current_Time", .sql_clock_read),
    effect_zig("random()", .sql_randomness_drawn),
    effect_zig("randomblob(16)", .sql_randomness_drawn),
    .{
        .kind = .sql_randomness_drawn,
        .project = .{ .source = handle("db.execute(\"INSERT INTO orders (id) " ++
            "VALUES (lower(hex(randomblob(16))))\", [], {})") },
        .says = &.{ ":3:57\n", " ^^^^^^^^^^ `randomblob` draws randomness\n" },
    },
    // In a view, and in a trigger a write runs: the statement is shown.
    .{
        .kind = .sql_clock_read,
        .project = .{
            .source = prefetch("db.query(\"SELECT day FROM today\", [])"),
            .schema = "CREATE VIEW today AS SELECT CURRENT_DATE AS day;",
        },
        .says = &.{"^^^^^^^^^^^^^^^^^^^^^ `CURRENT_DATE` reads the clock, in the view `today`\n"},
    },
    .{
        .kind = .sql_randomness_drawn,
        .project = .{
            .source = handle("db.execute(\"INSERT INTO orders (id) VALUES (?1)\", [ctx.id], {})"),
            .schema = orders ++ "CREATE TABLE seen (n); CREATE TRIGGER told AFTER INSERT " ++
                "ON orders BEGIN INSERT INTO seen VALUES (random()); END;",
        },
        .says = &.{"^ `random` draws randomness, in a trigger the write runs\n"},
    },
    // The values.
    .{
        .kind = .sql_values_count,
        .project = .{ .source = prefetch(
            "db.query(\"SELECT id FROM orders WHERE id = ?1 AND total > ?3\", [ctx.id, 1])",
        ) },
        .says = &.{ ":3:19\n", "^^^^^^^^ its SQL has 3 parameters and it gives 2 values" },
    },
    .{
        .kind = .sql_values_count,
        .project = .{ .source = handle(
            "db.execute(\"DELETE FROM orders WHERE id = ?1\", [ctx.id, ctx.now], { rows: 1 })",
        ) },
        .says = &.{"its SQL has 1 parameter and it gives 2 values"},
    },
    // A Zig handler's literal.
    .{
        .kind = .sql_column_unknown,
        .project = .{
            .path = "handlers/orders.zig",
            .source = "// [prefetch] .get_order\n" ++
                "pub fn prefetch(storage: anytype, msg: *const t.Message) ?Prefetch {\n" ++
                "    return .{ .rows = storage.query_all(\n" ++
                "        t.Order,\n        max(1, 2),\n" ++
                "        \"SELECT totl FROM orders LIMIT ?1;\",\n        .{50},\n    ) };\n}\n",
        },
        .says = &.{ " --> handlers/orders.zig:6:17\n", "there is `orders.total`" },
    },
    .{
        .kind = .sql_table_unknown,
        .project = .{
            .path = "handlers/orders.zig",
            .source = "// [render] .get_order\n" ++
                "pub fn render(ctx: Context, db: anytype) []const u8 {\n" ++
                "    const row = db.query(t.Order, \"SELECT id FROM baskets;\", .{});\n" ++
                "    return ctx.page(row);\n}\n",
        },
        .says = &.{" --> handlers/orders.zig:3:51\n"},
    },
};

test "queries: each statement SQLite cannot prepare, and what is said of it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    for (&cases, 0..) |*case, index| {
        var built = try build(arena, case.project);
        const text = try built.text(arena);
        errdefer std.debug.print("case {d}:\n{s}", .{ index, text });
        const errors = built.diagnostics.errors_slice();
        try testing.expectEqual(@as(usize, 1), errors.len);
        try testing.expectEqual(case.kind, errors[0].kind);
        for (case.says) |says| {
            errdefer std.debug.print("not said: {s}\n", .{says});
            try testing.expect(std.mem.indexOf(u8, text, says) != null);
        }
        for (case.lacks) |lacks| try testing.expect(std.mem.indexOf(u8, text, lacks) == null);
    }
}

test "queries: SQL the server runs is not refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const tables = schema ++
        "CREATE VIEW large AS SELECT id AS code, total FROM orders WHERE total > 100;\n" ++
        "CREATE TABLE lines (order_id TEXT REFERENCES orders (id), n INTEGER, " ++
        "twice INTEGER AS (n * 2));\n" ++
        "CREATE TABLE seen (id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER);\n" ++
        "CREATE INDEX by_state ON orders (state);\n" ++
        "CREATE TRIGGER counted AFTER INSERT ON orders " ++
        "BEGIN INSERT INTO seen (at) VALUES (new.total); END;\n";
    const right = [_][]const u8{
        prefetch("db.query(" ++
            "\"select ID, \\\"Total\\\", rowid from Orders where id = ?1\", [ctx.id])"),
        prefetch("db.queryAll(\"SELECT code FROM large WHERE total > ?1\", [5])"),
        prefetch("db.queryAll(\"SELECT id FROM orders INDEXED BY by_state " ++
            "WHERE state = ?1\", ['s'])"),
        prefetch("db.queryAll(\"SELECT seq FROM sqlite_sequence\", [])"),
        prefetch("db.queryAll(\"SELECT value ->> '$.a' FROM json_each(?1)\", [ctx.data.a])"),
        prefetch("db.query(\"SELECT abs(-2), format('%d', ?1), unixepoch(?1)\", [1])"),
        prefetch("db.queryAll(`WITH RECURSIVE n (x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n " ++
            "WHERE x < 5) SELECT x, row_number() OVER (ORDER BY x DESC) FROM n`, [])"),
        prefetch("db.queryAll(\"SELECT id FROM orders WHERE id = :id AND total = @t\", [1, 2])"),
        prefetch("db.queryAll(\"SELECT id FROM orders WHERE id IN (?, ?)\", [...ctx.data.ids])"),
        prefetch("db.queryAll(\"SELECT id FROM orders LIMIT ?1\", [ctx.data.n / 2])"),
        // A `;` at the end, and a comment after it, is one statement.
        prefetch("db.query(\"SELECT id FROM orders; -- newest\", [])"),
        handle("db.execute(\"INSERT INTO orders (id, total) VALUES (?1, 1) ON CONFLICT (id) " ++
            "DO UPDATE SET total = excluded.total\", [ctx.id], { rows: 1 })"),
        handle("db.execute(\"UPDATE lines SET n = n + 1 FROM orders " ++
            "WHERE orders.id = order_id\", [], { rows: \"any\" })"),
        worker("db.queryAll(\"SELECT id FROM orders WHERE id = ?1\", [ctx.id])"),
        // A date function given a time.
        prefetch("db.queryAll(\"SELECT id FROM orders WHERE total > " ++
            "strftime('%s', ?1) AND state <> date(?1, 'unixepoch')\", [1])"),
        // A worker's run is not run again.
        worker("db.query(\"SELECT unixepoch() AS at\", [])"),
        worker("db.queryAll(\"SELECT id, CURRENT_DATE FROM orders ORDER BY random()\", [])"),
        // No table in it.
        prefetch("db.query(\"SELECT ?1 AS asked\", [ctx.id])"),
        // Zig: a worker's read, which is not run again either.
        worker_zig("SELECT id, CURRENT_DATE FROM orders WHERE id = ?1"),
        // Zig: a constant, and a string that is no SQL of a call.
        "// [render] .get_order\npub fn render(ctx: Context) []const u8 {\n" ++
            "    ctx.text(\"Select an order\");\n    db.execute(sql.orders.gone, .{});\n}\n",
    };
    for (right, 0..) |source, index| {
        const zig = std.mem.indexOf(u8, source, "pub fn") != null;
        var built = try build(arena, .{
            .path = if (zig) "handlers/a.zig" else "src/a.ts",
            .source = source,
            .schema = tables,
        });
        errdefer std.debug.print("case {d}:\n{s}", .{ index, built.text(arena) catch "" });
        try testing.expectEqual(@as(u32, 0), built.diagnostics.errors_total);
    }
}

test "queries: a Zig worker's read is held to the tables, as a handle's SQL is" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var built = try build(arena, .{
        .path = "src/send.zig",
        .source = worker_zig("SELECT id FROM ordrs WHERE id = ?1"),
    });
    const text = try built.text(arena);
    errdefer std.debug.print("{s}", .{text});
    try testing.expectEqual(@as(u32, 1), built.diagnostics.errors_total);
    try testing.expect(std.mem.indexOf(u8, text, " --> src/send.zig:5:") != null);
    try testing.expect(std.mem.indexOf(u8, text, "orders") != null);
}

test "queries: a Rust worker's read is held to the tables, its row named in the call" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const before = "// [worker] .send\n// timeout 30s\n// failed .gone\n" ++
        "pub fn send(ctx: &WorkerCtx<Order>, db: &mut WorkerDb) -> Named {\n";
    for ([_][]const u8{
        "    db.query::<Order>(\"SELECT id FROM ordrs WHERE id = ?1\", params![ctx.id]);\n",
        "    db.query_all::<Order>(\"SELECT id FROM ordrs\", params![]);\n",
    }) |read| {
        const names = "    Named::action(action::sent, ctx.id, NoData)\n}\n";
        const source = try std.mem.concat(arena, u8, &.{ before, read, names });
        var built = try build(arena, .{ .path = "src/send.rs", .source = source });
        const text = try built.text(arena);
        errdefer std.debug.print("{s}", .{text});
        try testing.expectEqual(@as(u32, 1), built.diagnostics.errors_total);
        try testing.expect(std.mem.indexOf(u8, text, " --> src/send.rs:5:") != null);
    }
}

test "queries: Zig SQL of several pieces, lines or a constant is held to the tables" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const worker_head = "// [worker] .send\n// timeout 5s\n// failed .send_failed\n" ++
        "pub fn send(ctx: t.WorkerContext(Work), db: *t.ReadDb) !void {\n";
    const handle_head = "// [handle] .place_order\n" ++
        "pub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n";
    const joined = [_]struct { source: []const u8, at: []const u8 }{
        .{
            .source = "const by_id = \"SELECT id FROM ordrs WHERE id = ?1\";\n" ++ worker_head ++
                "    _ = db.query(Row, by_id, .{ctx.id});\n}\n",
            .at = " --> src/send.zig:6:23",
        },
        .{
            .source = worker_head ++
                "    _ = db.query(Row, \"SELECT id \" ++ \"FROM ordrs\", .{ctx.id});\n}\n",
            .at = " --> src/send.zig:5:23",
        },
        .{
            .source = worker_head ++ "    _ = db.query_all(Row, 4,\n" ++
                "        \\\\SELECT id\n        \\\\FROM ordrs\n        , .{ctx.id});\n}\n",
            .at = " --> src/send.zig:6:9",
        },
        .{
            .source = "const add = \"INSERT INTO ordrs \" ++ values;\n" ++
                "const values = \"(id) VALUES (?1)\";\n" ++ handle_head ++
                "    db.execute(add, .{ctx.id}, .{});\n    return .{ .status = .ok };\n}\n",
            .at = " --> src/send.zig:5:16",
        },
    };
    for (joined) |case| {
        var built = try build(arena, .{ .path = "src/send.zig", .source = case.source });
        const text = try built.text(arena);
        errdefer std.debug.print("{s}", .{text});
        try testing.expectEqual(@as(u32, 1), built.diagnostics.errors_total);
        try testing.expect(std.mem.indexOf(u8, text, case.at) != null);
        try testing.expect(std.mem.indexOf(u8, text, "orders") != null);
    }
    // One that the tables hold is not refused.
    const built = try build(arena, .{
        .path = "src/send.zig",
        .source = "const by_id = \"SELECT id FROM orders\" ++ \" WHERE id = ?1\";\n" ++
            worker_head ++ "    _ = db.query(Row, by_id, .{ctx.id});\n}\n",
    });
    try testing.expectEqual(@as(u32, 0), built.diagnostics.errors_total);
}

test "queries: the SQL of a Zig helper is held to the tables" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const head = "const t = @" ++ "import(\"kissly\");\n// [handle] .place_order\n" ++
        "pub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n    paid(db, ctx.id);\n" ++
        "    return .{ .status = .ok };\n}\n" ++
        "fn paid(db: *t.Db, id: u128) void {\n    db.execute(";
    const tail = ", .{id}, .{ .rows = 1 });\n}\n";
    const written = [_]struct { sql: []const u8, kind: ?Kind, at: []const u8 = "" }{
        .{ .sql = "\"UPDATE orders SET state = 'paid' WHERE id = ?1\"", .kind = null },
        .{
            .sql = "\"UPDATE ordrs SET state = 'paid' WHERE id = ?1\"",
            .kind = .sql_table_unknown,
            .at = " --> src/orders.zig:8:24\n",
        },
        .{
            .sql = "\"UPDATE orders \" ++ \"SET stat = 'paid' WHERE id = ?1\"",
            .kind = .sql_column_unknown,
            .at = " --> src/orders.zig:8:16\n",
        },
        .{
            .sql = "\"UPDATE orders SET state = 'paid'\"",
            .kind = .sql_values_count,
            .at = " --> src/orders.zig:8:16\n",
        },
    };
    for (written) |case| {
        var built = try build(arena, .{
            .path = "src/orders.zig",
            .source = try std.mem.concat(arena, u8, &.{ head, case.sql, tail }),
            .zig_in_process = true,
        });
        const text = try built.text(arena);
        errdefer std.debug.print("{s}", .{text});
        try testing.expectEqual(@intFromBool(case.kind != null), built.diagnostics.errors_total);
        const kind = case.kind orelse continue;
        try testing.expectEqual(kind, built.diagnostics.errors[0].kind);
        try testing.expect(std.mem.indexOf(u8, text, case.at) != null);
        try testing.expect(std.mem.indexOf(u8, text, "= in: fn paid\n") != null);
    }
}

// A Zig name is followed to a `const` at the top of its file and no
// further. Taken for another's, the wrong statement would be checked.
test "queries: a Zig constant of another function is not taken for the one that runs" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const handle_head = "// [handle] .place_order\n" ++
        "pub fn handle(ctx: C, db: *t.Db) t.HandleResult {\n";
    const handle_tail = "    db.execute(add, .{ctx.id}, .{});\n" ++
        "    return .{ .status = .ok };\n}\n";
    const wrong = "\"INSERT INTO ordrs (id) VALUES (?1)\"";
    // Of another function, and a `var` of the file: neither is what runs.
    for ([_][]const u8{
        "fn other() void {\n    const add = " ++ wrong ++ ";\n    _ = add;\n}\n",
        "var add: []const u8 = " ++ wrong ++ ";\n",
    }) |before| {
        const source = try std.mem.concat(arena, u8, &.{ before, handle_head, handle_tail });
        var built = try build(arena, .{ .path = "src/send.zig", .source = source });
        const text = try built.text(arena);
        errdefer std.debug.print("{s}\n{s}", .{ source, text });
        try testing.expect(std.mem.indexOf(u8, text, "ordrs") == null);
    }
    // The file's own is what runs, so its mistake is said.
    const source = try std.mem.concat(arena, u8, &.{
        "const add = " ++ wrong ++ ";\n", handle_head, handle_tail,
    });
    var built = try build(arena, .{ .path = "src/send.zig", .source = source });
    try testing.expect(std.mem.indexOf(u8, try built.text(arena), "ordrs") != null);
}

test "queries: what another check refuses is said once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const said = [_][]const u8{
        prefetch("db.query(\"DELETE FROM gone\", [])"),
        prefetch("db.query(\"SELECT * FROM framework_log\", [])"),
        prefetch("db.query(gone, [])"),
        prefetch("db.query(`SELECT ${gone}`, [])"),
        handle("db.execute(\"SELECT gone\", [], {})"),
        handle("db.execute(\"REPLACE INTO gone VALUES (1)\", [], {})"),
        handle("db.execute(\"DROP TABLE orders\", [], {})"),
    };
    for (said) |source| {
        const built = try build(arena, .{ .source = source });
        try testing.expectEqual(@as(u32, 0), built.diagnostics.errors_total);
    }
    // Every write to the table would be refused for its schema's mistake.
    const orphan = try build(arena, .{
        .source = handle("db.execute(\"INSERT INTO lines (id) VALUES (1)\", [], {})"),
        .schema = "CREATE TABLE lines (id REFERENCES gone (id));",
    });
    try testing.expectEqual(@as(u32, 1), orphan.diagnostics.errors_total);
    try testing.expectEqual(.foreign_key_no_parent, orphan.diagnostics.errors_slice()[0].kind);
}

test "queries: every mistake of a build is said, those of its tables too" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var built = try build(arena, .{
        .source = comptime prefetch("db.query(\"SELECT totl FROM orders\", []), b: " ++
            "db.query(\"SELECT id FROM stok WHERE id = ?1\", [ctx.id])") ++
            handle("db.execute(\"DELETE FROM orders WHERE id = ?1\", [], { rows: 1 })"),
        .migrations = &.{.{
            .name = "0001_initial.sql",
            .bytes = orders,
        }},
    });
    const text = try built.text(arena);
    errdefer std.debug.print("{s}", .{text});
    try testing.expectEqual(@as(u32, 4), built.diagnostics.errors_total);
    const kinds = [_]Kind{
        .schema_not_migrated, .sql_column_unknown, .sql_table_unknown, .sql_values_count,
    };
    for (kinds, built.diagnostics.errors_slice()) |kind, said| {
        try testing.expectEqual(kind, said.kind);
    }
}

test "queries: the words of the guide are the build's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const kinds = [_]Kind{
        .sql_column_unknown, .sql_table_unknown,    .sql_not_prepared,
        .sql_clock_read,     .sql_randomness_drawn, .sql_values_count,
    };
    for (kinds) |kind| {
        const example = examples.example_of(kind);
        const source = try std.mem.concat(arena, u8, &.{ example.source, "}\n" });
        var built = try build(arena, .{ .path = example.path, .source = source });
        var shown = std.ArrayList(u8).init(arena);
        try examples.example_write(shown.writer(), kind);
        const text = try built.text(arena);
        errdefer std.debug.print("{s}\n{s}", .{ shown.items, text });
        // What the help is in another language is the guide's alone.
        const elsewhere = std.mem.indexOf(u8, shown.items, "\nIn a Zig file the help is:");
        const said = shown.items[0 .. elsewhere orelse shown.items.len];
        try testing.expect(std.mem.startsWith(u8, text, said));
    }
}
