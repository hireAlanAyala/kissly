//! What the build says of an action in a Zig file, where the words of
//! `build_diagnostic.zig` show TypeScript: a declaration, a call, a list
//! of values. A page's kinds are in `build_diagnostic_client_zig.zig`. A
//! kind that is in neither says the same in both languages.
//!
//! What another language says otherwise is a file as this one is, and a
//! case of `diagnostic.words_of`. Nobody asks elsewhere which language a
//! mistake is in.
//!
//! The tests hold every kind a Zig file can come to, to words that are not
//! TypeScript's, and make each mistake a person is likely to.

const std = @import("std");
const testing = std.testing;
const diagnostic = @import("build_diagnostic.zig");
const protocol = @import("dte/protocol.zig");

const Kind = diagnostic.Kind;
const Text = diagnostic.Text;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

const declare_function = "write the function on the first line under the annotation and its " ++
    "directives, with its `pub`: `pub fn name(`";

const sql_effect_why = diagnostic.sql_effect_why;
const query_limit_why = diagnostic.query_limit_why;

const handler_again_why = "a handler run again on the same action (a live page, a replay, a " ++
    "test) must give the same answer";

pub const texts = .{
    // The function under an annotation.
    .annotation_without_function = error_text(
        "an annotation has no function under it",
        "nothing under it to bind",
        "the build checks and imports the function an annotation is written above",
        declare_function,
    ),
    .declaration_not_a_function = error_text(
        "the code under an annotation is not a function the build can name",
        "not a named function",
        "the build imports the function by the name on its first line",
        declare_function,
    ),
    .function_not_exported = error_text(
        "the function under an annotation is not public",
        "`{name}` has no `pub`",
        "the framework imports the function by its name from its file",
        "write `pub fn {name}(`",
    ),
    .constant_not_a_function = error_text(
        "the code under an annotation is a constant and no function",
        "`{name}` is no function",
        "an annotation is for the declaration on the first line of code under it",
        "move `{name}` above the annotation, so that the `pub fn` comes first",
    ),
    .function_without_body = error_text(
        "the declaration under an annotation has no body",
        "`{name}` has no body here",
        "the build checks what the function does, so it binds the declaration that has a body",
        "write its body, `pub fn {name}(...) ... {`, under the annotation",
    ),
    .request_phase_missing = error_text(
        "a request is missing a lifecycle",
        "this request has no [{name}]",
        "a request is routed, read, written and rendered: it has a [route], a [prefetch], a " ++
            "[handle] and a [render]",
        "write the action's `// [{name}]` above a `pub fn` that does it",
    ),
    .submitted_phase_missing = error_text(
        "an action a worker submits is missing a lifecycle",
        "no [{name}], and a worker submits it",
        "the framework records a worker's run by running the action it names, which reads in " ++
            "its [prefetch] and writes in its [handle]",
        "write the action's `// [{name}]` above a `pub fn` that does it",
    ),
    .cron_handle_without_function = error_text(
        "a cron's [handle] has no function under it",
        "no function under it",
        "a cron's work is in its [handle]: with none, each run would do nothing",
        declare_function,
    ),
    .submitted_handle_without_function = error_text(
        "the [handle] of an action a worker submits has no function under it",
        "no function under it",
        "the framework records a worker's run with what that [handle] writes",
        declare_function,
    ),

    .route_parameter_name_empty = error_text(
        "a route's path has a `:` with no name after it",
        "a parameter with no name",
        "a parameter is read by its name, `params.get(\"id\")`",
        "name the parameter after its `:`: `// match GET /orders/:id`",
    ),
    .route_parameter_name_invalid = error_text(
        "a route parameter's name has a character that is not a letter, a digit or `_`",
        "not a parameter name",
        "a parameter is read by its name, `params.get(\"order_id\")`, which is a word",
        "a parameter is a whole part of the path, from `/` to `/`, in letters, digits and " ++
            "`_`: `// match GET /orders/:order_id`",
    ),

    // What a [handle] answers, and its [render].
    .render_status_missing = Text{
        .title = "a [render] does not show a status its [handle] returns",
        .label = "no branch for `{name}`",
        .related = "returned here",
        .why = "the build checks that every outcome of a handle is shown, by the branches " ++
            "written in the render itself: an `else`, and another function's, are not read",
        .help = "add a branch for it, `.{name} => ...,` in a `switch (ctx.status)`",
    },
    .status_name_invalid = error_text(
        "a [handle] returns a status whose name is not snake_case",
        "`{name}` is not snake_case (at most 255 characters)",
        "a status crosses to every language by its name, which each writes as an identifier",
        "rename the status in snake_case, lowercase letters, digits and `_`, beginning with a " ++
            "letter: `return .{ .status = .sold_out };`",
    ),
    .write_before_refusal = Text{
        .title = "a [handle] writes, then answers with a status that is not `.ok`",
        .label = "`{name}` is a refusal, so the write is not saved",
        .related = "the write it follows",
        .why = "`.ok` is the one status that says an action was done: every other refuses, " ++
            "and a refusal changes nothing, neither a write nor a dispatch",
        .help = "if this is the success, answer `.ok` and say the rest on the page; if it is a " ++
            "refusal, decide it above the write; if it is one whose writes are to stay, " ++
            "`return .{ .status = .{name}, .keep = true };`",
    },
    .status_not_literal = error_text(
        "a [handle] answers with a status the build cannot read",
        "not a status written out",
        "an action's statuses are collected from its handle's own answers, and its " ++
            "render is held to each, so every answer writes its status out",
        "write the status itself: `return .{ .status = .sold_out };`, or choose between " ++
            "statuses written out: `return .{ .status = if (full) .sold_out else .ok };`",
    ),
    .keep_without_write = error_text(
        "a [handle] says `.keep = true` beside `.ok`",
        "nothing to keep",
        "`.keep = true` says that a refusal's writes stay; those of `.ok` are saved anyway",
        "remove it: `return .{ .status = .ok };`",
    ),
    .write_rows_unstated = error_text(
        "a write that can miss does not say how many rows it changes",
        "{name}: how many rows?",
        "only an INSERT of one row with no conflict clause makes exactly one row or fails; any " ++
            "other write can change no row, or more than one; the server compares the rows the " ++
            "write says with the rows SQLite changed (not those a trigger or a foreign key's " ++
            "action changed), and fails the action, nothing saved, when they differ",
        "end the call with `.{ .rows = 1 }`, or with `.{ .rows = .any }` when it may rightly " ++
            "change any number",
    ),

    // A worker's, in the words a Zig file writes them with.
    .worker_sql_not_literal = error_text(
        "a worker reads with SQL that is not written out",
        "not one string literal",
        "the build reads every statement a worker can run, so its SQL is one string " ++
            "literal",
        "write the SQL out and pass values as parameters: " ++
            "`db.query(Row, \"SELECT ... WHERE id = ?1\", .{ctx.id})`",
    ),
    .worker_used_outside_handle = error_text(
        "`t.worker` is used outside the body of a [handle]",
        "outside a [handle]",
        "a dispatch is committed with its handle's writes, so only a [handle] dispatches, " ++
            "itself",
        "dispatch from the [handle]'s own body: `t.worker.charge_payment(ctx.id, data);`",
    ),
    .action_used_outside_worker = error_text(
        "`t.action` is used outside the body of a [worker]",
        "outside a [worker]",
        "only a worker names the action that records its run, and it does so itself",
        "name it in the [worker]'s own body: `t.action.payment_done(ctx.id, data);`",
    ),
    .worker_calls_failure_action = Text{
        .title = "a worker calls an action that runs when a worker fails",
        .label = "`.{name}` runs when a worker fails",
        .related = "named here, by a worker's `// failed`",
        .why = "the framework submits a worker's failure action itself, when a run of that " ++
            "worker fails",
        .help = "to fail, return an error: the framework then submits the action this " ++
            "worker's `// failed` names",
    },
    .worker_names_no_action = error_text(
        "a worker names no action",
        "a run of `.{name}` can only end without one",
        diagnostic.worker_ends_why,
        "name one where the work is done, `t.action.{name}_done(ctx.id, .{});`, and one for " ++
            diagnostic.worker_ends_help,
    ),
    .worker_names_worker = error_text(
        "a worker names another worker as the action that records its run",
        "`.{name}` is a worker",
        "the action that records a run has a [prefetch] and a [handle], and a worker " ++
            "has neither",
        "name an action with a [prefetch] and a [handle]; to start `.{name}`, " ++
            "dispatch it from a [handle] with `t.worker.{name}(id, data)`",
    ),
    .worker_has_phase = error_text(
        "a worker has a lifecycle a worker cannot have",
        "a worker has no [{name}]",
        "a worker is one function, run for a dispatch: the action it names has the " ++
            "[prefetch] and [handle] that record its run",
        "remove the [{name}], or give it to an action of its own that the worker " ++
            "names with `t.action.<name>(id, data)`",
    ),
    .action_without_route = error_text(
        "an action that nothing calls",
        "`.{name}` has no [route] and no [render], and no worker names it",
        "an action is called by a page, a form or a link, which its [route] says, or by a " ++
            "worker, which names it",
        "for a page, write its `// [route]` and `// [render]`; for a worker, name it in the " ++
            "worker: `t.action.{name}(ctx.id, .{});`",
    ),
    .worker_failed_missing = error_text(
        "a [worker] does not say what runs when it fails",
        "no `// failed`",
        "a run that returns an error or passes its timeout is recorded by an action, and the " ++
            "worker names which, with no default",
        "name the action that records a failed run: `// failed .payment_failed`",
    ),
    .worker_not_called = error_text(
        "`t.worker` is used other than as a call",
        "not a call",
        "the build reads every dispatch as `t.worker.<name>(...)` with the name written out",
        "call it where you dispatch: `t.worker.charge_payment(ctx.id, data);`; it cannot be " ++
            "renamed, passed on or stored",
    ),
    .action_not_called = error_text(
        "`t.action` is used other than as a call",
        "not a call",
        "the build reads every action a worker names as `t.action.<name>(...)`",
        "call it: `t.action.payment_done(ctx.id, data);`; it cannot be renamed, passed on or " ++
            "stored",
    ),

    // What its own code may not call.
    .clock_read = error_text(
        "a handler reads the machine's clock",
        "{name} reads the clock",
        handler_again_why,
        "use the action's time, `ctx.now`, in milliseconds: a [prefetch], a [handle] and a " ++
            "[render] have it",
    ),
    .randomness_unseeded = error_text(
        "a handler draws randomness that is not the action's",
        "{name} is not the action's randomness",
        handler_again_why,
        "use the action's randomness, `ctx.random`: `ctx.random.int(\"code\", 1000000)`; a " ++
            "[prefetch], a [handle] and a [render] have it",
    ),
    .outside_reached = error_text(
        "a handler reaches outside the server",
        "{name} reaches outside",
        "a handler run again on the same action must give the same answer, and the outside may " ++
            "answer differently",
        "do it in a [worker], dispatched from the [handle] with `t.worker.<name>(id, data)`",
    ),
    .pack_delete_outside_handle = error_text(
        "`pack_delete` is called outside a [handle]",
        "outside a [handle]",
        "a file is deleted in one commit with the write that takes its name out of a row, or " ++
            "not at all, and only a [handle] writes",
        "delete it in the [handle] that deletes the row, beside its `db.execute(...)`; a worker " ++
            "names an action whose [handle] does",
    ),

    // SQL.
    .sql_too_long = error_text(
        "SQL is longer than the server runs",
        std.fmt.comptimePrint("over {d} bytes", .{protocol.sql_max}),
        std.fmt.comptimePrint("the server runs a statement of at most {d} bytes, and refuses a " ++
            "longer one when it is run", .{protocol.sql_max}),
        "write a shorter statement: a list of values is given as one parameter, its JSON text, " ++
            "and read with `WHERE id IN (SELECT value FROM json_each(?1))`",
    ),
    .write_replace = error_text(
        "a write replaces rows (REPLACE)",
        "deletes the rows it collides with",
        "REPLACE, INSERT OR REPLACE and UPDATE OR REPLACE delete every row the new one " ++
            "collides with, and SQLite counts none of the rows they delete, so neither " ++
            "`.rows` nor the server can see them",
        "write an upsert, which changes the one row it names, and say its row: " ++
            "`db.execute(\"INSERT INTO stock (id, n) VALUES (?1, ?2) ON CONFLICT (id) " ++
            "DO UPDATE SET n = excluded.n\", .{ ctx.id, n }, .{ .rows = 1 });`",
    ),
    .query_all_without_limit = error_text(
        "a `query_all` has no `LIMIT`",
        "nothing says how long this list may be",
        query_limit_why,
        "end the SQL with the most rows it may give, as a number: `ORDER BY id LIMIT 50`, the " ++
            "number `query_all` is given before it. Rows past it are not read, so where they " ++
            "are to be seen the page asks for the next ones: `framework/guide/pagination.md`. " ++
            "One row, a COUNT among them, is `query`",
    ),
    .sql_clock_read = error_text(
        "a handler's SQL reads the clock",
        "{name}",
        sql_effect_why,
        "pass the action's time, `ctx.now`, as a parameter: `\"SELECT id FROM orders WHERE " ++
            "due_at < ?1 LIMIT 50\", .{ctx.now}`. It is in milliseconds; as SQLite writes a " ++
            "time it is `datetime(?1 / 1000, 'unixepoch')`",
    ),
    .sql_randomness_drawn = error_text(
        "a handler's SQL draws randomness",
        "{name}",
        sql_effect_why,
        "draw it with `ctx.random` and pass it as a parameter: `db.execute(\"INSERT INTO " ++
            "codes (code) VALUES (?1)\", .{ctx.random.int(\"code\", 1000000)}, .{})`. For " ++
            "rows in a random order, read them and choose with `ctx.random` in the [handle]",
    ),
};

/// The kinds a Zig file cannot come to: each refuses a form only TypeScript
/// has (an arrow, an `await`, an import of the SDK by name, an object a
/// route returns), or is of a check that reads TypeScript alone, as Zig's
/// compiler or the adapter holds a Zig file to the same rule.
fn typescript_only(kind: Kind) bool {
    // Of a Rust file alone (`build_diagnostic_rust.zig`).
    if (std.mem.startsWith(u8, @tagName(kind), "rust_")) return true;
    return switch (kind) {
        .function_type_parameters,
        .arrow_without_semicolon,
        .arrow_returns_function,
        .code_under_annotation,
        .function_default_export,
        .handle_left_out,
        .file_holds_jsx,
        .file_not_closed,
        // Of a request and what a route returns.
        .route_async,
        .route_returns_body,
        .route_id_zeros,
        .route_params_returned,
        .route_return_key_unknown,
        .request_body_is_text,
        // What a [handle] returns, read as statements.
        .status_spelling,
        .handle_return_missing,
        .handle_answer_field_unknown,
        .render_status_unreturned,
        .handle_async,
        .render_async,
        .render_page_not_named,
        // The SDK's names, imported one by one.
        .sdk_imported_as_namespace,
        .sdk_imported_by_default,
        .sdk_required,
        .sdk_imported_at_run_time,
        .sdk_exported_again,
        .sdk_path_imported,
        .sdk_named_outside_import,
        .sdk_name_not_imported,
        .name_imported_from_other_module,
        .worker_call_in_template,
        .action_indexed,
        .action_call_in_template,
        .operation_renamed,
        .render_list_renamed,
        .context_dispatch_renamed,
        // How a call is written.
        .call_argument_left_out,
        .call_argument_extra,
        .sql_parameters_not_list,
        .worker_pack_access_missing,
        .pack_delete_renamed,
        .write_rows_after_call,
        .worker_db_not_named,
        .worker_db_not_called,
        .worker_not_async,
        .worker_read_not_awaited,
        .await_not_needed,
        .db_method_unknown,
        .db_not_called,
        .db_not_named,
        .db_call_not_read,
        .render_reads_database,
        .templates_too_deep,
        // What a [prefetch] returns, read as an object.
        .prefetch_parameters,
        .prefetch_async,
        .prefetch_waits,
        .prefetch_returns_no_object,
        .prefetch_returns_twice,
        .prefetch_value_not_query,
        .prefetch_query_not_returned,
        .prefetch_order_differs,
        .prefetch_too_many_queries,
        .prefetch_key_not_name,
        .sql_not_literal,
        .query_used_as_list,
        // A page's (`client_zig_test.zig`).
        .client_tagged_template,
        .client_value_outside_sig,
        .client_sig_value_call,
        .client_backslash,
        .client_import_not_literal,
        .client_tsconfig_paths,
        // Zig that runs in the server, as no project's does: what it names
        // is the TypeScript beside it.
        .worker_in_zig,
        .cron_in_zig,
        .worker_names_zig_action,
        // Two languages in one project: it names both.
        .action_in_two_languages,
        .zig_beside_typescript,
        => true,
        else => false,
    };
}

/// What only TypeScript writes. A page's own code is JavaScript in every
/// language, so what it may hold is not here.
const foreign_words = [_][]const u8{
    "TypeScript", ".ts`",        "npx",        "export ",          "exported",
    "import {",   "{ status",    "{ rows",     "{ data",           "return \"",
    "===",        "queryAll",    "[ctx.",      "`worker.",         "`action.pay",
    "throws",     "`case ",      "JSON.",      "template literal", "backtick",
    "${",         "req.",        "`default`",  "keep: true",       ", []",
    "`async`",    "`undefined`", "`(ctx, db)", "`{ rows: 1 }`",
};

/// Every word of `foreign` the kinds say in `language`, but of those
/// `passed` names: each is printed, as one run is to show them all.
fn words_check(
    language: diagnostic.Language,
    foreign: []const []const u8,
    passed: *const fn (Kind) bool,
) !void {
    var found: u32 = 0;
    for (std.enums.values(Kind)) |kind| {
        if (passed(kind)) continue;
        const text = diagnostic.text_in(language, kind);
        for ([_][]const u8{ text.title, text.label, text.related, text.why, text.help }) |words| {
            for (foreign) |word| {
                if (std.mem.indexOf(u8, words, word) == null) continue;
                std.debug.print("{s} says `{s}`: {s}\n", .{ @tagName(kind), word, words });
                found += 1;
            }
        }
    }
    try testing.expectEqual(0, found);
}

test "zig words: a kind a Zig file can come to shows no TypeScript" {
    try words_check(.zig, &foreign_words, typescript_only);
}

/// The kinds said of a Zig file alone, or that name both languages.
fn zig_named(kind: Kind) bool {
    return switch (kind) {
        .return_type_in_braces,
        .action_in_two_languages,
        .zig_beside_typescript,
        .prefetch_struct_unread,
        .prefetch_field_unread,
        .zig_handle_left_out,
        .worker_in_zig,
        .cron_in_zig,
        .worker_names_zig_action,
        .route_parameter_unknown,
        .action_name_reserved,
        => true,
        else => false,
    };
}

test "zig words: TypeScript's show no Zig" {
    try words_check(.typescript, &.{ "Zig", "pub fn", ".{ ", "t.worker", "t.action" }, zig_named);
}
