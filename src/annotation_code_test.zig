//! What a regular expression does to the checks that read a handler as
//! text: nothing. Each case is a file as a developer writes it, its code
//! made as the scan makes it (`annotation_code.zig`) and given to the
//! checks the scan gives it to.

const std = @import("std");
const annotation_binding = @import("annotation_binding.zig");
const annotation_code = @import("annotation_code.zig");
const body_checks = @import("annotation_body_checks.zig");
const build_diagnostic = @import("build_diagnostic.zig");
const handle_checks = @import("annotation_handle_checks.zig");
const scanner = @import("annotation_scanner.zig");
const sql_calls = @import("annotation_sql.zig");

const Annotation = scanner.Annotation;
const testing = std.testing;

const test_path = "src/t.ts";

/// `content` read as the scan reads a file, and what is refused of it.
/// Each refusal is `<kind> <the text it is at>`, one a line.
fn test_refusals(arena: std.mem.Allocator, content: []const u8) ![]const u8 {
    const record = try annotation_code.code_read(arena, test_path, content);
    try testing.expectEqual(content.len, record.code.len);
    const code = record.code;
    var diagnostics: build_diagnostic.List = .{};
    var annotations = std.ArrayList(Annotation).init(arena);
    _ = try scanner.file_scan(arena, &diagnostics, 0, code, test_path, &annotations);
    for (annotations.items) |ann| {
        const function = switch (ann.binding) {
            .function => |function| function,
            .none, .skipped, .refused => continue,
        };
        switch (ann.phase) {
            .prefetch => {
                sql_calls.calls_check(&diagnostics, ann, code, "//");
                const reading = annotation_binding.prefetch_reading(function, code);
                var refused: body_checks.PrefetchRefused = .{};
                _ = try body_checks.prefetch_declared(
                    reading.header,
                    reading.body,
                    "//",
                    &refused,
                );
            },
            .execute => {
                sql_calls.calls_check(&diagnostics, ann, code, "//");
                const read = try handle_checks.handle_read(arena, code, function, "//");
                try handle_checks.return_missing_check(&diagnostics, arena, ann, code, &read);
                handle_checks.refusal_after_write_check(&diagnostics, ann, code, &read);
                _ = handle_checks.handle_statuses(&diagnostics, ann, code, &read);
            },
            .worker => body_checks.worker_reads_check(&diagnostics, ann, code, "//"),
            .translate, .render, .cron => {},
        }
    }
    body_checks.nondeterminism_check(&diagnostics, 0, record, annotations.items);
    body_checks.operation_uses_check(&diagnostics, 0, record, annotations.items);
    body_checks.worker_uses_check(&diagnostics, 0, record, annotations.items);

    var refusals = std.ArrayList(u8).init(arena);
    for (diagnostics.errors_slice()) |*said| {
        // The place is the same in the file as it was written.
        try refusals.writer().print("{s} {s}\n", .{
            @tagName(said.kind), said.span.text(content),
        });
    }
    return refusals.items;
}

/// What each regular expression below holds, which a reader of text
/// takes for the beginning of something else.
const regexes = [_][]const u8{
    "/\"/",        "/'/g",   "/`/g",    "/{/",         "/}/",      "/\\(/",     "/\\)/",
    "/[(\\[{]/",   "/[)}]/", "/\\]/",   "/[/]/",       "/[/][/]/", "/\\/\\//",  "/[/*]/",
    "/a\\/*b/",    "/;/",    "/[\"']/", "/[{\"'`]/u",  "/\\\\/",   "/[\\]'/]/", "/return/",
    "/db.query(/", "/=>/iu", "/${/",    "/\\p{Cc}/gu",
};

fn test_each_phase(comptime regex: []const u8, comptime after: []const u8) []const u8 {
    const line = "  const r = " ++ regex ++ ".test(ctx.s); " ++ after ++ "\n";
    return "import { action } from \"kissly\";\n" ++
        "// [route] .t\n// match POST /t\nexport function route(ctx) {\n" ++ line ++
        "  return { id: ctx.params.id, data: {} };\n}\n" ++
        "// [prefetch] .t\nexport function prefetch(ctx, db) {\n" ++ line ++
        "  return { row: db.query(\"SELECT 1\", []) };\n}\n" ++
        "// [handle] .t\nexport function handle(ctx, db) {\n" ++ line ++
        "  if (" ++ regex ++ ".test(ctx.s)) return \"name_missing\";\n" ++
        "  return \"ok\";\n}\n" ++
        "// [render] .t\nexport function render(ctx, page) {\n" ++ line ++
        "  page.html(`<p>${ctx.s.replace(" ++ regex ++ ", \"\")}</p>`, {});\n}\n" ++
        "// [worker] .w\n// timeout 5s\n// failed .t\n" ++
        "export async function w(ctx, db) {\n" ++ line ++
        "  action.t(ctx.id, {});\n}\n";
}

test "code: a regular expression in every phase refuses nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    inline for (regexes) |regex| {
        errdefer std.debug.print("{s}\n", .{regex});
        const content = comptime test_each_phase(regex, "");
        try testing.expectEqualStrings("", try test_refusals(arena.allocator(), content));
    }
}

test "code: what follows a regular expression on its line is read, in every phase" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    // Route, prefetch, handle, render; a worker may read the clock.
    inline for (regexes) |regex| {
        errdefer std.debug.print("{s}\n", .{regex});
        const content = comptime test_each_phase(regex, "const t = Date.now();");
        try testing.expectEqualStrings(
            "clock_read Date.now()\n" ** 4,
            try test_refusals(arena.allocator(), content),
        );
    }
    // A worker's read, its SQL not written out.
    inline for (regexes) |regex| {
        errdefer std.debug.print("{s}\n", .{regex});
        const refusals = try test_refusals(arena.allocator(), "// [worker] .w\n// timeout 5s\n" ++
            "// failed .t\nexport async function w(ctx, db) {\n  if (" ++ regex ++
            ".test(ctx.s)) await db.query(ctx.sql, []);\n}\n");
        try testing.expectEqualStrings("worker_sql_not_literal ctx.sql\n", refusals);
    }
}

test "code: a worker's files beside a regular expression" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    // Its calls of `pack` and `unpack` refuse nothing, and what follows
    // one, with a regular expression in it, is read.
    inline for (regexes) |regex| {
        errdefer std.debug.print("{s}\n", .{regex});
        const refusals = try test_refusals(arena.allocator(), "import { pack, unpack } from " ++
            "\"kissly\";\n// [worker] .w\n// timeout 5s\n// failed .t\n" ++
            "export async function w(ctx, db) {\n" ++
            "  const photo = await unpack(ctx.data.url.replace(" ++ regex ++ ", \"\"), {});\n" ++
            "  await pack(photo, { type: ctx.s.replace(" ++ regex ++ ", \"\"), public: true }); " ++
            "await db.query(ctx.sql, []);\n}\n");
        try testing.expectEqualStrings("worker_sql_not_literal ctx.sql\n", refusals);
    }
}

/// `line` in a handle, whose `Date.now()` after it must be seen, and
/// nothing else refused.
fn test_line(comptime line: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    errdefer std.debug.print("{s}\n", .{line});
    const content = "// [handle] .t\nexport function handle(ctx, db) {\n  " ++ line ++
        " Date.now();\n  return \"ok\";\n}\n";
    try testing.expectEqualStrings(
        "clock_read Date.now()\n",
        try test_refusals(arena.allocator(), content),
    );
}

test "code: a division is one wherever it stands" {
    // Taken for a regular expression, the first `/` would run to the
    // next, over a quote, and the string would begin where it ends.
    try test_line("x = a / b / c + 'd / e';");
    try test_line("x = (a) / 2 + 'd' / 3;");
    try test_line("x = a[0] / 2 + 'd' / 3;");
    try test_line("x = i++ / 2 + 'd' / 3;");
    try test_line("x = i-- / 2 + 'd' / 3;");
    try test_line("x = a! / 2 + 'd' / 3;");
    try test_line("x = f() / 2 + 'd' / 3;");
    try test_line("x = `${a}` / 2 + 'd' / 3;");
    try test_line("x = { a: 1 }.a / 2 + 'd' / 3;");
    try test_line("x = a.return / 2 + 'd' / 3;");
    try test_line("x = a\n    / 2 + 'd' / 3;");
    try test_line("x /= 2 + 'd' / 3;");
    try test_line("x = a /* ' */ / 2 + 'd' / 3;");
}

test "code: a regular expression is one wherever it stands" {
    try test_line("f = () => { return /'/; };");
    try test_line("x = s.split(/'/);");
    try test_line("x = s.replace(\"a\", /'/);");
    try test_line("x = /'/;");
    try test_line("f = () => /'/;");
    try test_line("x = !/'/.test(s);");
    try test_line("x = a && /'/.test(s);");
    try test_line("x = { a: /'/ };");
    try test_line("x = [/'/, /\"/];");
    try test_line("x = a ? /'/ : /`/;");
    try test_line("x = typeof /'/;");
    // After a bracket that closes no value, where no rule of the token
    // before it tells it from a division.
    try test_line("if (a) /'/.test(s);");
    try test_line("while (a) /`/.test(s);");
    try test_line("if (a) { b(); } /'/.test(s);");
    try test_line("x = a\n    ? /'/ // the '\n    : /\"/;");
    // In a template's `${}`, in one inside it, and beside its text.
    try test_line("x = `${s.replace(/`/g, \"\")}`;");
    try test_line("x = `/'/ ${/}/.test(s)} /'/`;");
}

test "code: a comment beside a regular expression, and a slash after one" {
    try test_line("x = /'/; // it's\n ");
    try test_line("x = /'/ /* it's */;");
    try test_line("x = /* it's */ /'/;");
    // Its closing slash and the comment's are three in a row, or two.
    try test_line("x = [/'/// it's\n  ];");
    try test_line("x = f(/'//* it's */);");
    try test_line("x = /'// 2;");
    // What looks like one in a comment or a string is not one.
    try test_line("// x = /'/\n ");
    try test_line("x = \"/'/\" + '/\"/';");
}

test "code: what is blanked, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const cases = [_][2][]const u8{
        .{ "f(/a'b/gu, 1);", "f(/   /gu, 1);" },
        .{ "x = /é/;\n", "x = /  /;\n" },
        .{ "x = `${/'/.y} /'/`;", "x = `${/ /.y} /'/`;" },
        .{ "f(/a//* b */);", "f(/  /* b */);" },
        .{ "x = a / b / c;", "x = a / b / c;" },
        // A page's own script is the template's text.
        .{
            "p = `<script type=\"kissly\">x = /'/;</script>`;",
            "p = `<script type=\"kissly\">x = /'/;</script>`;",
        },
    };
    for ([_][]const u8{ "a.ts", "a.js" }) |path| {
        for (cases) |case| {
            const read = try annotation_code.code_read(arena.allocator(), path, case[0]);
            try testing.expectEqualStrings(path, read.path);
            try testing.expectEqualStrings(case[1], read.code);
        }
    }
    // Zig has none: its code is the file.
    const zig = "const half = a / b / c;";
    const read = try annotation_code.code_read(arena.allocator(), "a.zig", zig);
    try testing.expectEqual(@as([]const u8, zig).ptr, read.code.ptr);
}

test "code: an arrow that is a regular expression ends with its line" {
    // Its closing slash is no operator that the next line goes on with.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const content = "// [render] .t\nexport function render(ctx, page) {\n" ++
        "  const pattern = () => /'/\n  if (ctx.status === \"gone\") return;\n}\n";
    const code = (try annotation_code.code_read(arena.allocator(), test_path, content)).code;
    var diagnostics: build_diagnostic.List = .{};
    var annotations = std.ArrayList(Annotation).init(arena.allocator());
    _ = try scanner.file_scan(
        arena.allocator(),
        &diagnostics,
        0,
        code,
        test_path,
        &annotations,
    );
    const function = annotations.items[0].binding.function;
    const read = try handle_checks.render_read(arena.allocator(), code, function, "//", "ctx");
    try testing.expectEqual(@as(usize, 1), read.status_tests.items.len);
}

test "code: a call of `db` is put together where its method stands" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const cases = [_][2][]const u8{
        .{ "db.query<Item>(a);", "db.query(      a);" },
        .{ "db.query<A<\nB>> (a);", "db.query(  \n     a);" },
        .{ "return db\n    .queryAll(a);", "return   \n  db.queryAll(a);" },
        .{ "db.\n   execute(a);", "   \ndb.execute(a);" },
        // Too near the line's start, a comment between, another's.
        .{ "db\n.query(a);", "db\n.query(a);" },
        .{ "db /* a */ .query(a);", "db /* a */ .query(a);" },
        .{ "db?.query(a);", "db?.query(a);" },
        .{ "my\n    .query<Item>(a);", "my\n    .query<Item>(a);" },
        .{ "db\n    .close(a);", "db\n    .close(a);" },
    };
    for (cases) |case| {
        const read = try annotation_code.code_read(arena.allocator(), "a.ts", case[0]);
        try testing.expectEqualStrings(case[1], read.code);
    }
}

test "code: a name of the file's own is marked, and called is no call of ours" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const Case = struct { []const u8, []const u8, usize };
    const cases = [_]Case{
        // A parameter, taken apart or not; a `const`, a loop, a `catch`.
        .{ "a.map((worker) => worker.label());", "a.map((worker) => _orker.label());", 2 },
        .{ "a.map(worker => worker.name);", "a.map(worker => worker.name);", 2 },
        .{ "a.map(({ action }) => f({ action }));", "a.map(({ action }) => f({ action }));", 2 },
        .{ "{ const fetch = f; fetch(a); }", "{ const fetch = f; _etch(a); }", 2 },
        .{ "for (const worker of a) worker.b();", "for (const worker of a) _orker.b();", 2 },
        // The file's own function, before it is declared and after.
        .{ "fetch(a); function fetch(a) {}", "_etch(a); function fetch(a) {}", 2 },
        .{ "export const fetch = a => a; fetch();", "export const fetch = a => a; _etch();", 2 },
        // A method's name, and a private one's call.
        .{ "a = { fetch(a) { } };", "a = { _etch(a) { } };", 1 },
        .{
            "class A { #fetch() { } b() { this.#fetch(); } }",
            "class A { #_etch() { } b() { this.#_etch(); } }",
            2,
        },
        // Inside a template's `${}`.
        .{ "`${a.map((worker) => worker.b())}`;", "`${a.map((worker) => _orker.b())}`;", 2 },

        // Not the file's: nothing declares it there.
        .{ "worker.charge(a); fetch(a);", "worker.charge(a); fetch(a);", 0 },
        .{ "{ const worker = a; } worker.b();", "{ const worker = a; } worker.b();", 1 },
        .{ "a.map((worker) => a); worker.b();", "a.map((worker) => a); worker.b();", 1 },
        .{ "import { fetch } from \"u\"; fetch(a);", "import { fetch } from \"u\"; fetch(a);", 0 },
        .{ "a.fetch(b); f({ fetch: b });", "a.fetch(b); f({ fetch: b });", 0 },
        .{ "a.map((w = worker.b()) => w);", "a.map((w = worker.b()) => w);", 0 },
        // What a phase is given holds none of them.
        .{
            "// [handle] .t\nexport function h(ctx, db, worker) { worker.b(); }",
            "// [handle] .t\nexport function h(ctx, db, worker) { worker.b(); }",
            0,
        },
        .{
            "// [handle] .t\n/** It. */\nexport const h = ({ fetch }) => fetch(a);",
            "// [handle] .t\n/** It. */\nexport const h = ({ fetch }) => fetch(a);",
            0,
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const read = try annotation_code.code_read(arena.allocator(), "a.ts", case[0]);
        try testing.expectEqualStrings(case[1], read.code);
        try testing.expectEqual(case[2], read.own.len);
        for (read.own) |at| try testing.expect(read.is_own(at));
    }
}

test "code: a module named in a type is marked, and one imported when it runs is not" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const types = [_][]const u8{
        "let a: import(\"kissly\").Page;",
        "type A = import('kissly').Page;",
        "let a: import(\"kissly\").Page[] | null;",
        "let a: Map<string, import(\"kissly\").a.Page>;",
        "function f(a: import(\"kissly\").Page): void {}",
        "let a: typeof import(\"kissly\");",
        "b(a as import(\"kissly\").Page);",
    };
    for (types) |content| {
        errdefer std.debug.print("{s}\n", .{content});
        const read = try annotation_code.code_read(arena.allocator(), "a.ts", content);
        try testing.expectEqualStrings(content, read.code);
        try testing.expectEqual(1, read.own.len);
        try testing.expect(read.is_own(std.mem.indexOfAny(u8, content, "\"'").?));
    }
    const values = [_][]const u8{
        "const a = import(\"kissly\");",
        "const a = import(\"kissly\").worker;",
        "const a = (await import(\"kissly\")).worker;",
        "import(\"kissly\").then(a);",
        "const a = import(\"kissly\") as Page;",
        "const a = typeof import(\"kissly\");",
        "const a = [import(\"kissly\").a];",
        "const a = require(\"kissly\").Page;",
    };
    for (values) |content| {
        errdefer std.debug.print("{s}\n", .{content});
        const read = try annotation_code.code_read(arena.allocator(), "a.ts", content);
        try testing.expectEqual(0, read.own.len);
    }
}

/// A handle of `body` and a render of it, in a file that imports `worker`.
fn test_own(comptime body: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const content = "import { worker } from \"kissly\";\n// [handle] .t\n" ++
        "export function handle(ctx, db) {\n  " ++ body ++ "\n  return \"ok\";\n}\n";
    errdefer std.debug.print("{s}", .{content});
    try testing.expectEqualStrings(expected, try test_refusals(arena.allocator(), content));
}

test "code: a name of the file's own is refused nothing, and ours stays ours beside it" {
    try test_own("ctx.data.a.map((worker) => worker.name);", "");
    try test_own("ctx.data.a.map(({ worker }) => ({ worker, a: worker.label() }));", "");
    try test_own("const s = `${ctx.data.a.map((worker) => worker.label())}`;", "");
    try test_own("for (const worker of ctx.data.a) { f(worker); worker.label(); }", "");
    try test_own("const fetch = (a) => a; fetch(ctx.id);", "");
    try test_own("const f = { fetch(a) { return a; } }; f.fetch(ctx.id);", "");
    try test_own("const Math = ctx.data.sums; Math.random();", "");
    // Given ours under that name, each is refused where it is given.
    const passed = "worker_not_called worker\n";
    try test_own("((worker) => worker.charge(ctx.id, {}))(worker);", passed);
    try test_own("[worker].map((worker) => worker.charge(ctx.id, {}));", passed);
    try test_own("const f = (w = worker) => w;", passed);
    try test_own("{ const worker = 1; } f(worker);", passed);
    try test_own(
        "const s = `${ctx.data.a.map((worker) => worker.b())}${worker.charge(ctx.id, {})}`;",
        "worker_call_in_template `${ctx.data.a.map((worker) => worker.b())}" ++
            "${worker.charge(ctx.id, {})}`\n",
    );
    try test_own("{ const fetch = f; } fetch(ctx.id);", "outside_reached fetch(ctx.id)\n");
    try test_own("f.map((fetch) => 1); fetch(ctx.id);", "outside_reached fetch(ctx.id)\n");
    try test_own("const Date = 1; Math.random();", "randomness_unseeded Math.random()\n");
}
