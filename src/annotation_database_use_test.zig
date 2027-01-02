//! The build's tests of what a phase does with its `db`
//! (`annotation_database_use.zig`). A case is a [prefetch] or a [handle]
//! and every refusal in it: each way out of the function the parameter
//! is given to, and beside them the code that is no way out.

const std = @import("std");
const annotation_code = @import("annotation_code.zig");
const database_use = @import("annotation_database_use.zig");
const diagnostic = @import("build_diagnostic.zig");
const get_writes = @import("annotation_get_writes.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const Diagnostics = diagnostic.List;
const Kind = diagnostic.Kind;

const path = "src/t.ts";

/// A refusal: its kind, what it says of the place, and the text from
/// that place on.
const Refusal = struct { kind: Kind, name: []const u8 = "", at: []const u8 };

/// `content` with its SQL, its GET and its `db` checked, as the scan
/// checks them, after the errors in `before` were said of its first
/// phase.
fn test_check(source: []const u8, before: []const Kind, expected: []const Refusal) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var annotations = std.ArrayList(Annotation).init(arena);
    var diagnostics: Diagnostics = .{};
    const files = [_]scanner.FileRecord{.{ .path = path, .content = source }};
    const code = try annotation_code.code_read(arena, path, source);
    const content = code.code;
    _ = try scanner.scan_file_content(arena, &diagnostics, 0, content, "//", path, &annotations);
    try diagnostic.expect_errors(&files, &diagnostics, &.{});
    for (before) |kind| diagnostics.add(diagnostic.make(kind, 0, annotations.items[0].span, .{
        .annotation = annotations.items[0].span,
    }));
    for (annotations.items) |ann| {
        if (ann.phase != .prefetch and ann.phase != .execute) continue;
        sql_calls.calls_check(&diagnostics, ann, content, "//");
        if (ann.phase != .execute) continue;
        const read = try handle_checks.handle_read(arena, content, ann.binding.function, "//");
        get_writes.check(&diagnostics, annotations.items, ann, content, &read, "//");
    }
    try database_use.check(arena, &diagnostics, annotations.items, &.{code}, &files);
    errdefer {
        std.debug.print("{s}\n", .{content});
        for (diagnostics.errors_slice()) |*said| std.debug.print("said: {s} ({s}) at {s}\n", .{
            @tagName(said.kind), said.name.slice(), content[said.span.start..],
        });
    }
    try std.testing.expectEqual(expected.len, diagnostics.errors_total);
    for (expected, diagnostics.errors_slice()) |refusal, *said| {
        try std.testing.expectEqual(refusal.kind, said.kind);
        try std.testing.expectEqualStrings(refusal.name, said.name.slice());
        try std.testing.expect(std.mem.startsWith(u8, content[said.span.start..], refusal.at));
        try std.testing.expectEqual(refusal.kind == .db_not_called, said.help_code != null);
    }
}

/// A handle and a prefetch of one body: the same refusals in each.
fn test_body(comptime body: []const u8, expected: []const Refusal) !void {
    try test_check(
        "// [handle] .t\nexport function handle(ctx, db) {\n  " ++ body ++ "\n}\n",
        &.{},
        expected,
    );
    try test_check(
        "// [prefetch] .t\nexport const prefetch = (ctx, db) => {\n  " ++ body ++ "\n};\n",
        &.{},
        expected,
    );
}

test "db use: each way `db` leaves the function it is given to" {
    const cases = .{
        .{ "save(db, ctx);", "given to a function", "db, ctx" },
        .{ "save(ctx, db);", "given to a function", "db);" },
        .{ "new Store(db);", "given to a function", "db);" },
        .{ "ctx.ids.map((id) => load(id, db));", "given to a function", "db));" },
        .{ "function f(id) { return load(id, db); }", "given to a function", "db); }" },
        .{ "const d = db;", "given another name", "db;" },
        .{ "let d; d = db;", "given another name", "db;" },
        .{ "const { execute } = db;", "given another name", "db;" },
        .{ "var db = other;", "given another name", "db = " },
        .{ "save({ db });", "put into a value", "db });" },
        .{ "save({ store: db });", "put into a value", "db });" },
        .{ "save([ctx, db]);", "put into a value", "db]);" },
        .{ "return db;", "returned", "db;" },
        .{ "const get = () => db;", "returned", "db;" },
        .{ "const run = db.execute;", "not called here", "db.execute;" },
        .{ "db.execute.call(db, ctx.sql, [], {});", "not called here", "db.execute.call" },
        .{ "db.execute.bind(db)(ctx.sql, [], {});", "not called here", "db.execute.bind" },
        .{ "ctx.sql.map(db.execute);", "not called here", "db.execute);" },
        .{ "db[\"execute\"](ctx.sql, [], {});", "not a call", "db[" },
        .{ "(db).execute(ctx.sql, [], {});", "not a call", "db)." },
        .{ "db!.execute(ctx.sql, [], {});", "not a call", "db!." },
        .{ "(db as any).run(ctx.sql);", "not a call", "db as" },
        .{ "save(...[...db]);", "not a call", "db]);" },
        .{ "const f = (d = db) => d;", "not a call", "db) => d" },
        .{ "const f = (d = /* or */ db) => d;", "not a call", "db) => d" },
        .{ "{ const a = db, b = 1; }", "given another name", "db, b" },
        .{ "const f = ({ d = db }) => d;", "not a call", "db }) => d" },
        .{ "const f = ({ [db]: d }) => d;", "not a call", "db]: d" },
        .{ "`${db}`;", "not a call", "db}`" },
    };
    inline for (cases) |case| {
        try test_body(case[0], &.{
            .{ .kind = .db_not_called, .name = case[1], .at = case[2] },
        });
    }
}

test "db use: `arguments` holds it too" {
    const refused: []const Refusal = &.{
        .{ .kind = .db_not_called, .name = "holds `db`", .at = "arguments[1]" },
    };
    const head = "// [handle] .t\nexport function handle(ctx) {\n  ";
    try test_check(head ++ "arguments[1].execute(ctx.sql, [], {});\n}\n", &.{}, refused);
    try test_check(head ++ "const f = () => arguments[1];\n}\n", &.{}, refused);
    try test_check(head ++ "try { f(); } catch (e) { arguments[1]; }\n}\n", &.{}, refused);
    try test_check(head ++ "function f() { return arguments[1]; }\n}\n", &.{}, &.{});
}

test "db use: a call whose SQL is not found" {
    const cases = .{
        "db?.execute(ctx.sql, [], {});",
        "db.execute?.(ctx.sql, [], {});",
        "db\n.execute(ctx.sql, [], {});",
        "db /* it */ .execute(ctx.sql, [], {});",
        "db.execute`${ctx.sql}`;",
    };
    inline for (cases) |case| {
        try test_body(case, &.{.{ .kind = .db_call_not_read, .at = "db" }});
    }
    // Broken before its method, as a formatter writes a chain, or with its
    // type arguments: the call is read.
    const read = .{
        "db\n    .execute(ctx.sql, [], {});",
        "db.\n    execute(ctx.sql, [], {});",
        "db. execute(ctx.sql, [], {});",
        "db.execute<Item>(ctx.sql, [], {});",
        "db.execute<{\n  a: () => string;\n}>(ctx.sql, [], {});",
        "db\n    .execute<A<B>> (ctx.sql, [], {});",
    };
    inline for (read) |case| {
        try test_body(case, &.{.{ .kind = .sql_not_literal, .at = "ctx.sql" }});
    }
    // A quote in a regular expression hides nothing: the call is read.
    try test_body(
        "const a = ctx.s.replace(/'/g, \"\"); db.execute(ctx.sql, [], {});",
        &.{.{ .kind = .sql_not_literal, .at = "ctx.sql" }},
    );
    try test_check(
        "// [handle] .t\nexport function handle(ctx, db, n = db.query(ctx.sql, [])) {}\n",
        &.{},
        &.{.{ .kind = .db_call_not_read, .at = "db.query(" }},
    );
}

test "db use: the parameter is the one name `db`" {
    const handles = .{
        .{ "function handle(ctx, store) { store.execute(ctx.sql, [], {}); }", "store) {" },
        .{ "function handle(ctx, store: WriteDb) { save(store); }", "store: " },
        .{ "function handle(this: void, ctx, store) { save(store); }", "store) {" },
        .{ "function handle(ctx, store = 1) { save(store); }", "store = 1" },
        .{ "function handle(ctx, { execute }) { execute(ctx.sql, [], {}); }", "{ execute })" },
        .{ "function handle(ctx, { execute }: WriteDb) {}", "{ execute }: " },
        .{ "function handle(ctx, [run]) {}", "[run])" },
        .{ "function handle(ctx, ...rest) {}", "...rest" },
        .{ "function handle(...all) {}", "...all" },
        .{ "const handle = (ctx, store) => { store.execute(ctx.sql, [], {}); };", "store) =>" },
        .{ "const handle = (ctx, store) => store.execute(ctx.sql, [], {});", "store) =>" },
    };
    inline for (handles) |case| {
        try test_check("// [handle] .t\nexport " ++ case[0] ++ "\n", &.{}, &.{
            .{ .kind = .db_not_named, .at = case[1] },
        });
    }
    // A [prefetch]'s names are the scanner's to refuse
    // (`prefetch_parameters`): not said a second time.
    try test_check(
        "// [prefetch] .t\nexport function prefetch(ctx, store) { return load(store); }\n",
        &.{},
        &.{},
    );
    // Taken and not used, or not taken.
    inline for (.{
        "function handle(ctx, _db) { return \"ok\"; }",
        "function handle(ctx, _db) { const f = (_db) => _db; return ctx._db; }",
        "function handle(ctx /* and no db */) { return \"ok\"; }",
        "function handle(this: void, ctx, db) { db.execute(\"DELETE FROM t\", [], { rows: 1 }); }",
        "const handle = ctx => \"ok\";",
        "function handle() { return \"ok\"; }",
        "function handle({ id }, db) { db.execute(\"DELETE FROM t WHERE id = ?1\", [id], " ++
            "{ rows: 1 }); }",
    }) |case| try test_check("// [handle] .t\nexport " ++ case ++ "\n", &.{}, &.{});
}

test "db use: what is no use of the parameter" {
    try test_check(
        \\import { note_of } from "./notes";
        \\const db = open();
        \\db.exec("PRAGMA user_version"); save(db);
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  // save(db) is refused; so is { db }.
        \\  const id = note_of(ctx.data.db, { db: 1 }, ctx.db, "save(db)", `db ${ctx.id} db`);
        \\  return {
        \\    db: db.query("SELECT 1 FROM t WHERE id = ?1", [id]),
        \\    rows: db.queryAll(
        \\      "SELECT id FROM t LIMIT 5",
        \\      [],
        \\    ),
        \\  };
        \\}
        \\// [handle] .t
        \\export function handle(ctx: HandleContext, db: WriteDb): string {
        \\  type Writes = typeof db;
        \\  type Run = typeof db.execute;
        \\  const put = (id: string) => db.execute("INSERT INTO t VALUES (?1)", [id], {});
        \\  const note = note_of(ctx.prefetched.db);
        \\  for (const id of ctx.data.ids) db.execute(`INSERT INTO t VALUES (?1)`, [id, note], {});
        \\  ctx.data.ids.forEach((db) => use(db));
        \\  ctx.data.ids.forEach(function ({ db }, [id]) { use(db); });
        \\  ctx.data.ids.forEach(({ a: db = 1, ...rest }) => use(db));
        \\  for (const db of ctx.data.ids) use(db);
        \\  for (let db = 0; db < 5; db += 1) use(db);
        \\  { const a = 1, db = 2; use(db); }
        \\  try { put("a"); } catch (db) { use(db); }
        \\  if (note) { const { db } = ctx.data; use(db); }
        \\  if (note) { function db() {} use(db); }
        \\  switch (note) { case "a": let db = 1; use(db); }
        \\  return "ok";
        \\}
        \\function use(db) { return db; }
        \\
    , &.{}, &.{});
}

test "db use: another `db` ends where its scope does" {
    const cases = .{
        .{ "{ const db = 1; use(db); } save(db);", "db);" },
        .{ "for (const db of ids) use(db); save(db);", "db);" },
        .{ "ids.map((db) => use(db)); save(db);", "db);" },
        .{ "ids.map(({ db: id }) => id); save(db);", "db);" },
        .{ "try { f(); } catch (db) { use(db); } save(db);", "db);" },
    };
    inline for (cases) |case| {
        try test_body(case[0], &.{
            .{ .kind = .db_not_called, .name = "given to a function", .at = case[1] },
        });
    }
    // `var` in a loop is the parameter itself.
    try test_body("for (var db of ids) { use(db); }", &.{
        .{ .kind = .db_not_called, .name = "not a call", .at = "db of" },
        .{ .kind = .db_not_called, .name = "given to a function", .at = "db); }" },
    });
    // What a loop goes through is read before its own name is there.
    try test_body("for (const db of rows(db)) use(db);", &.{
        .{ .kind = .db_not_called, .name = "given to a function", .at = "db)) use" },
    });
}

test "db use: a function inside the phase that calls `db` itself is read" {
    try test_check(
        \\// [handle] .t
        \\export function handle(ctx, db) {
        \\  const put = (name) => db.execute(`INSERT INTO t VALUES ('${name}')`, [], {});
        \\  function clear() { db.execute("REPLACE INTO t VALUES (1)", [], {}); }
        \\  return "ok";
        \\}
        \\// [prefetch] .t
        \\export function prefetch(ctx, db) {
        \\  const rows = (name) => db.queryAll("SELECT id FROM t LIMIT " + name, []);
        \\  return { rows: rows(ctx.id) };
        \\}
        \\
    , &.{}, &.{
        .{ .kind = .sql_not_literal, .at = "`INSERT" },
        .{ .kind = .write_replace, .at = "REPLACE" },
        .{ .kind = .sql_not_literal, .at = "\"SELECT" },
    });
}

test "db use: a call of no such name is refused by that name alone" {
    try test_body("db.all(\"SELECT 1\", []);", &.{});
}

test "db use: two mistakes are two errors" {
    try test_body("save(db); const d = db;", &.{
        .{ .kind = .db_not_called, .name = "given to a function", .at = "db); const" },
        .{ .kind = .db_not_called, .name = "given another name", .at = "db;" },
    });
}

test "db use: what follows from the mistake is not said beside it" {
    try test_check(
        "// [prefetch] .t\nexport function prefetch(ctx, db) { return { a: rows(db) }; }\n",
        &.{ .prefetch_value_not_query, .prefetch_returns_no_object },
        &.{.{ .kind = .db_not_called, .name = "given to a function", .at = "db)" }},
    );
    // Said of a prefetch with no such mistake, it stays.
    try test_check(
        "// [prefetch] .t\nexport function prefetch(ctx, db) { return { a: rows() }; }\n",
        &.{.prefetch_value_not_query},
        &.{.{ .kind = .prefetch_value_not_query, .at = "[prefetch]" }},
    );
    // A GET's handle given `db` away was taken to write; one that writes
    // elsewhere does.
    const get = "// [route] .t\n// match GET /t\nexport function route() {}\n" ++
        "// [handle] .t\nexport function handle(ctx, db) {\n";
    try test_check(get ++ "  save(db, ctx);\n}\n", &.{}, &.{
        .{ .kind = .db_not_called, .name = "given to a function", .at = "db, ctx" },
    });
    const writes = get ++ "  db.execute(\"DELETE FROM t\", [], { rows: 1 });\n  save(db);\n}\n";
    try test_check(writes, &.{}, &.{
        .{ .kind = .get_writes, .name = "db.execute", .at = "db.execute(" },
        .{ .kind = .db_not_called, .name = "given to a function", .at = "db);" },
    });
    // One whose `db` has another name: its name first, and then the write.
    const renamed = "// [route] .t\n// match GET /t\nexport function route() {}\n" ++
        "// [handle] .t\nexport function handle(ctx, store) {\n" ++
        "  store.execute(\"DELETE\");\n}\n";
    try test_check(renamed, &.{}, &.{.{ .kind = .db_not_named, .at = "store) {" }});
}
