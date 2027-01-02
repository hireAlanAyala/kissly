//! The examples of the kinds of `build_diagnostic_mistakes.zig`, for
//! `build_diagnostic_examples.zig`. `project_tests_mistakes.zig` gives
//! each of them to the scan itself: an example is never only words.

const diagnostic = @import("build_diagnostic.zig");
const Example = @import("build_diagnostic_examples.zig").Example;
const Kind = diagnostic.Kind;
const client = @import("build_diagnostic_examples_client.zig");
const database_use = @import("annotation_database_use.zig");

const path = "src/orders.ts";
const route = "// [route] .get_order\n";
const prefetch = "// [prefetch] .get_order\n" ++
    "export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {\n";
const handle = "// [handle] .add_order\n" ++
    "export function handle(ctx: HandleContext, db: WriteDb): string {\n";
const worker = "// [worker] .send_mail\n// timeout 30s\n// failed .mail_failed\n";

pub fn example_annotation(kind: Kind) ?Example {
    return switch (kind) {
        .annotation_not_read => .{
            .path = path,
            .source = "// [prefecth] .get_order\nexport function prefetch(ctx, db) {\n",
            .at = "// [prefecth] .get_order",
            .name = "// [prefetch] .get_order",
        },
        .action_name_spelling => .{
            .path = path,
            .source = "// [route] .get-order\n",
            .at = "-order",
            .in = "[route] .get",
            .name = "get_order",
        },
        .action_name_near => .{
            .path = path,
            .source = route ++ "// match GET /orders/:id\nexport function route() {\n}\n" ++
                "// [prefetch] .get_oredr\n",
            .at = "[prefetch] .get_oredr",
            .in = "[prefetch] .get_oredr",
            .name = "get_order",
            .related = .{ .at = "[route] .get_order" },
        },
        .action_without_route => .{
            .path = path,
            .source = "// [prefetch] .mail_sent\n",
            .at = "[prefetch] .mail_sent",
            .in = "[prefetch] .mail_sent",
            .name = "mail_sent",
        },
        .action_in_two_files => .{
            .path = path,
            .source = route ++ "// match GET /orders/:id\n",
            .at = "[route] .get_order",
            .in = "[route] .get_order",
            .name = "get_order",
            .related = .{
                .path = "src/orders.old.ts",
                .source = route ++ "// match GET /orders/:id\n",
                .at = "[route] .get_order",
            },
        },
        .code_under_annotation => .{
            .path = path,
            .source = "// [handle] .get_order\nconst LIMIT = 5;\n",
            .at = "LIMIT",
            .in = "[handle] .get_order",
            .name = "LIMIT",
        },
        .function_default_export => .{
            .path = path,
            .source = "// [handle] .get_order\n" ++
                "export default function handle(ctx: HandleContext): string {\n",
            .at = "default",
            .in = "[handle] .get_order",
        },
        .function_name_repeated => .{
            .path = path,
            .source = route ++ "export function route(req) {\n" ++
                "  return { id: req.params.id };\n}\n\n// [route] .add_order\n" ++
                "export function route(req) {\n",
            .at = "route(req)",
            .after = ".add_order\n",
            .in = "[route] .add_order",
            .name = "route",
            .related = .{ .at = "route(req)" },
        },
        else => null,
    };
}

pub fn example_route(kind: Kind) ?Example {
    return switch (kind) {
        .route_without_match => .{
            .path = path,
            .source = route ++ "export function route(req) {\n",
            .at = "[route] .get_order",
            .in = "[route] .get_order",
        },
        .route_method_unknown => .{
            .path = path,
            .source = route ++ "// match PATCH /orders/:id\n",
            .at = "PATCH",
            .in = "[route] .get_order",
            .name = "PATCH",
        },
        .match_words_after => .{
            .path = path,
            .source = route ++ "// match GET /orders/:id shows one order\n",
            .at = "shows one order",
            .in = "[route] .get_order",
        },
        .route_path_character => .{
            .path = path,
            .source = route ++ "// match GET /orders/{id}\n",
            .at = "{id}",
            .in = "[route] .get_order",
            .name = "{id}",
        },
        .route_return_key_unknown => .{
            .path = path,
            .source = route ++ "// match POST /orders/:id\nexport function route(req) {\n" ++
                "  return { id: req.params.id, name: \"x\" };\n",
            .at = "name",
            .in = "[route] .get_order",
            .name = "name",
        },
        else => null,
    };
}

pub fn example_sdk(kind: Kind) ?Example {
    return switch (kind) {
        .sdk_name_not_imported => .{
            .path = path,
            .source = handle ++ "  worker.send_mail(ctx.id, {});\n",
            .at = "worker",
            .in = "[handle] .add_order",
            .name = "worker",
        },
        .db_method_unknown => .{
            .path = path,
            .source = prefetch ++ "  return { orders: db.all(\"SELECT id FROM orders\", []) };\n",
            .at = "all",
            .in = "[prefetch] .get_order",
            .name = "all",
        },
        .db_not_called => .{
            .path = path,
            .source = handle ++ "  note_save(db, ctx);\n",
            .at = "db",
            .after = "note_save(",
            .in = "[handle] .add_order",
            .name = "given to a function",
            .help_code = database_use.shape_handle,
        },
        .db_not_named => .{
            .path = path,
            .source = "// [handle] .add_order\nexport function handle(ctx, database) {\n",
            .at = "database",
            .in = "[handle] .add_order",
        },
        .db_call_not_read => .{
            .path = path,
            .source = handle ++ "  db?.execute(\"DELETE FROM orders WHERE id = ?1\", " ++
                "[ctx.id], { rows: 1 });\n",
            .at = "db",
            .after = "{\n  ",
            .in = "[handle] .add_order",
        },
        .render_reads_database => .{
            .path = path,
            .source = "// [render] .get_order\nexport function render(ctx, page) {\n" ++
                "  const n = db.query(\"SELECT 1\", []);\n",
            .at = "db",
            .in = "[render] .get_order",
        },
        .await_not_needed => .{
            .path = path,
            .source = handle ++ "  await worker.send_mail(ctx.id, {});\n",
            .at = "await",
            .in = "[handle] .add_order",
            .name = "worker.send_mail(...)",
        },
        .request_body_is_text => .{
            .path = path,
            .source = route ++ "// match POST /orders/:id\nexport function route(req) {\n" ++
                "  const { name } = await req.json();\n",
            .at = "await",
            .in = "[route] .get_order",
        },
        .worker_not_async => .{
            .path = path,
            .source = worker ++ "export function send_mail(ctx: WorkerContext, db: ReadDb) {\n",
            .at = "send_mail",
            .after = "function ",
            .in = "[worker] .send_mail",
            .name = "send_mail",
        },
        .worker_read_not_awaited => .{
            .path = path,
            .source = worker ++
                "export async function send_mail(ctx: WorkerContext, db: ReadDb) {\n" ++
                "  const mail = db.query(\"SELECT id FROM mails WHERE id = ?1\", [ctx.id]);\n",
            .at = "mail",
            .after = "const ",
            .in = "[worker] .send_mail",
            .name = "mail",
        },
        else => null,
    };
}

pub fn example_sql(kind: Kind) ?Example {
    return switch (kind) {
        .prefetch_key_not_name => .{
            .path = path,
            .source = prefetch ++
                "  return { \"the-order\": db.query(\"SELECT id FROM orders\", []) };\n",
            .at = "\"the-order\"",
            .in = "[prefetch] .get_order",
        },
        .sql_two_statements => .{
            .path = path,
            .source = handle ++ "  db.execute(\"INSERT INTO orders (id) VALUES (?1); " ++
                "DELETE FROM drafts\", [ctx.id], {});\n",
            .at = "DELETE FROM drafts",
            .in = "[handle] .add_order",
        },
        .handle_sql_returns_rows => .{
            .path = path,
            .source = handle ++ "  db.execute(\"INSERT INTO orders (id) VALUES (?1) " ++
                "RETURNING id\", [ctx.id], {});\n",
            .at = "RETURNING id",
            .in = "[handle] .add_order",
        },
        .sql_column_required => .{
            .path = path,
            .source = handle ++
                "  db.execute(\"INSERT INTO orders (id) VALUES (?1)\", [ctx.id], {});\n",
            .at = "orders",
            .after = "INSERT ",
            .in = "[handle] .add_order",
            .name = "`orders.created_at`",
        },
        else => null,
    };
}

pub fn example_client(kind: Kind) ?Example {
    return switch (kind) {
        .client_action_without_id => .{
            .path = path,
            .source = client.script("\n  function add() { action.add_order({ name: 1 }); }\n"),
            .at = "action.add_order",
            .name = "action.add_order",
        },
        .client_binding_half_closed => .{
            .path = path,
            .source = client.page("<p id=\"message\" role=\"status\">{{message}</p>"),
            .at = "{{message}",
        },
        .client_string_cut => .{
            .path = path,
            .source = client.script("\n  function show() { alert(\"a\\nb\"); }\n"),
            .at = "\\n",
        },
        .file_holds_jsx => .{
            .path = path,
            .source = "    page.html(<p>No such order.</p>, {});\n",
            .at = "<p>",
        },
        .file_not_closed => .{
            .path = path,
            .source = "export function handle(ctx: HandleContext): string {\n" ++
                "  if (!ctx.prefetched.order) {\n    return \"not_found\";\n  return \"ok\";\n}\n",
            .at = "}",
        },
        .file_not_utf8 => .{
            .path = path,
            .source = "export const place = \"caf\xe9\";\n",
            .at = "\xe9",
        },
        .sql_not_utf8 => .{
            .path = "src/orders.zig",
            .source = "// [prefetch] .get_mark\n" ++
                "pub fn prefetch(ctx: Request, storage: *t.Storage) t.Queries(Rows) {\n" ++
                "    return .{\n        .mark = storage.query(MarkRow, " ++
                "\"SELECT id FROM marks WHERE mark = '\\xff'\", .{}),\n    };\n}\n",
            .at = "\"SELECT id FROM marks WHERE mark = '\\xff'\"",
            .in = "[prefetch] .get_mark",
        },
        else => null,
    };
}
