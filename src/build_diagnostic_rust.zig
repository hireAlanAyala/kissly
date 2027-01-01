//! What the build says of an action in a Rust file, where the words of
//! `build_diagnostic.zig` show TypeScript: a declaration, a call, a list
//! of values. A page's kinds are in `build_diagnostic_client_rust.zig`. A
//! kind that is in neither says the same in every language.
//!
//! - `texts`: kinds another language has too, in Rust's words.
//! - `texts_own`: kinds of a Rust file alone, which `texts` of
//!   `build_diagnostic.zig` gathers like any other group. Most are of a
//!   type or a body the glue is written from (`annotation_rust_glue.zig`),
//!   which the build has to read.
//!
//! The Rust a help shows is written once, in `code`, and stands in a file
//! that is compiled against the SDK
//! (`packages/rust/sdk/tests/compile/build_words.rs`, run by `zig build
//! test-rust`): the test below finds each piece of Rust these words show in
//! that file. To change how something is written, change it in both.
//!
//! Working, not official.

const std = @import("std");
const testing = std.testing;
const client_rust = @import("build_diagnostic_client_rust.zig");
const diagnostic = @import("build_diagnostic.zig");

const Kind = diagnostic.Kind;
const Text = diagnostic.Text;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

/// The Rust the words show, each way of writing something once.
const code = struct {
    const answer = "`Status::SoldOut`";
    const answer_ok = "`Status::Ok`";
    const answer_kept = "`Outcome::new(Status::SoldOut).keep()`";
    const param = "`req.param(\"id\")?`";
    const param_order = "`req.param(\"order_id\")?`";
    const read_one = "`db.query(\"SELECT ... WHERE id = ?1\", params![ctx.id])`";
    const read_many = "`db.query_all(\"SELECT ... LIMIT 50\", params![])`";
    const worker_read = "`db.query::<Row>(\"SELECT ... WHERE id = ?1\", params![ctx.id])`";
    const write_counted = "`db.execute(\"UPDATE orders SET paid = 1 WHERE id = ?1\", " ++
        "params![ctx.id], Written { rows: Rows::Count(1) });`";
    const write_any = "`Written { rows: Rows::Any }`";
    const write_random = "`db.execute(\"INSERT INTO codes (code) VALUES (?1)\", " ++
        "params![ctx.random.int(\"code\", 1000000)], Written::default());`";
    const read_due = "`db.query_all(\"SELECT id FROM orders WHERE due_at < ?1 LIMIT 50\", " ++
        "params![ctx.now])`";
    const dispatch = "`db.dispatch(worker::charge_payment, id, &data);`";
    const dispatch_name = "`db.dispatch(worker::{name}, id, &data);`";
    const named = "`Named::action(action::payment_done, ctx.id, data)`";
    const named_name = "`Named::action(action::{name}, ctx.id, data)`";
    const handle_ok = "`pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> " ++
        "Status { Status::Ok }`";
    const prefetched = "`pub struct Prefetched { order: Option<Row> }`";
    const body = "`Prefetched { order: db.query(\"SELECT ... WHERE id = ?1\", " ++
        "params![ctx.id]) }`";
    const statuses = "`pub enum Status { Ok, SoldOut }`";
    const use_data = "`use crate::orders::NewOrder;`";
    const use_row = "`use crate::list_items::ItemRow;`";
};

/// The types of a first parameter the build reads, as `rust_context_unread`
/// names the one that is wanted.
pub const context_handle = "&HandleCtx<Data, Prefetched>";
pub const context_live = "&LiveHandleCtx<Data, Prefetched>";
pub const context_cron = "&HandleCtx<NoData, Prefetched>";
pub const context_worker = "&WorkerCtx<Data>";

const declare_function = "write the function on the first line under the annotation and its " ++
    "directives, with its `pub`: `pub fn name(`";

const sql_effect_why = diagnostic.sql_effect_why;

pub const texts = .{
    // The function under an annotation.
    .annotation_without_function = error_text(
        "an annotation has no function under it",
        "nothing under it to bind",
        "the build checks the function an annotation is written above, and calls it by its name",
        declare_function,
    ),
    .declaration_not_a_function = error_text(
        "the code under an annotation is not a function the build can name",
        "not a named function",
        "the build calls the function by the name on its first line",
        declare_function ++ "; an attribute, such as `#[allow(unused)]`, goes above the " ++
            "annotation",
    ),
    .function_not_exported = error_text(
        "the function under an annotation is not public",
        "`{name}` has no `pub`",
        "an action's functions are called from outside their file",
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
        "write its body under the annotation, in `{` and `}` after `pub fn {name}(...)`",
    ),
    .function_name_repeated = Text{
        .title = "two functions of one file have the same name",
        .label = "`{name}` again",
        .related = "the first",
        .why = "a file has one function of a name, and the build calls each by its name",
        .help = "put each action in a file of its own, or tell the functions apart by name: the " ++
            "annotation binds the function, whatever it is called",
    },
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
    .zig_handle_left_out = error_text(
        "an action leaves its [handle] out",
        "no function says what this action answers",
        "every lifecycle says what happens next, and the framework makes it happen: saying " ++
            "nothing is refused",
        "a [handle] that decides nothing says so: " ++ code.handle_ok,
    ),

    // The project's languages.
    .action_in_two_languages = Text{
        .title = "an action's lifecycles are written in two languages",
        .label = "written in {name}",
        .related = "another lifecycle is written here, in the other language",
        .why = "an action runs in one program from its route to its render, and a program is of " ++
            "one language",
        .help = "write every lifecycle of the action in one language",
    },
    .action_name_reserved = error_text(
        "an action has a name that is taken",
        "`{name}` is not free",
        "the build writes a function, a constant and a list's entry of each action's name, so " ++
            "it is no word of Rust's own (`type`, `move`, `match`), and none of the few the " ++
            "server keeps (`__proto__`, `from_string`, `is_worker`, `is_mutation`)",
        "give the action another name in every annotation that names it",
    ),

    // A route.
    .route_parameter_name_empty = error_text(
        "a route's path has a `:` with no name after it",
        "a parameter with no name",
        "a parameter is read by its name, " ++ code.param,
        "name the parameter after its `:`: `// match GET /orders/:id`",
    ),
    .route_parameter_name_invalid = error_text(
        "a route parameter's name has a character that is not a letter, a digit or `_`",
        "not a parameter name",
        "a parameter is read by its name, " ++ code.param_order ++ ", which is a word",
        "a parameter is a whole part of the path, from `/` to `/`, in letters, digits and " ++
            "`_`: `// match GET /orders/:order_id`",
    ),

    // What a [prefetch] reads.
    .prefetch_struct_unread = error_text(
        "a [prefetch] returns no struct that the build can read",
        "its return type names no struct of this file with named fields",
        "the fields of that struct are the names of the prefetch's reads, and the " ++
            "build writes them down for the server, which names the rows it sends by them",
        "declare the struct in the action's file, with a named field for each read: " ++
            code.prefetched,
    ),
    .prefetch_field_unread = error_text(
        "a field of a [prefetch]'s struct is no read",
        "no read gives `{name}` this type",
        "each field of that struct is filled by a read of its own: one row, or a list of them",
        "write `Option<Row>` for one row, or `Vec<Row>` for a list, `Row` a struct with a " ++
            "field for each column; a value that is no row belongs in the route's data",
    ),
    .cron_prefetch_needs_request = error_text(
        "a cron's [prefetch] reads something only a request has",
        "a cron has no id, no data, no visitor and no user",
        "the server runs a cron at its interval: nobody asked for it, so `ctx.id`, " ++
            "`ctx.visitor` and `ctx.user` are `None` and its data is `NoData`",
        "find the rows by what they hold, and by the time: " ++
            "`WHERE status = 'due' AND send_at <= ?1`, given `ctx.now`",
    ),

    // What a [handle] answers.
    .status_name_invalid = error_text(
        "a [handle] has a status whose name the build cannot write in every language",
        "`{name}` is not snake_case (at most 255 characters)",
        "a status crosses to every language by its name, which each writes as an identifier: " ++
            "`SoldOut` is `sold_out` there",
        "name the variant in letters and digits, each word beginning with a capital: " ++
            code.answer,
    ),
    .write_before_refusal = Text{
        .title = "a [handle] writes, then answers with a status that is not `Ok`",
        .label = "`{name}` is a refusal, so the write is not saved",
        .related = "the write it follows",
        .why = "`Ok` is the one status that says an action was done: every other refuses, " ++
            "and a refusal changes nothing, neither a write nor a dispatch",
        .help = "if this is the success, answer " ++ code.answer_ok ++ " and say the rest on " ++
            "the page; if it is a refusal, decide it above the write; if it is one whose " ++
            "writes are to stay, answer " ++ code.answer_kept,
    },
    .keep_without_write = error_text(
        "a [handle] says `.keep()` that keeps nothing",
        "nothing to keep",
        "`.keep()` says that a refusal's writes stay; those of `Ok` are saved anyway",
        "remove it: " ++ code.answer_ok,
    ),
    .write_rows_unstated = error_text(
        "a write that can miss does not say how many rows it changes",
        "{name}: how many rows?",
        "only an INSERT of one row with no conflict clause makes exactly one row or fails; any " ++
            "other write can change no row, or more than one; the server compares the rows the " ++
            "write says with the rows SQLite changed (not those a trigger or a foreign key's " ++
            "action changed), and fails the action, nothing saved, when they differ",
        "{name} says its rows in its last argument: " ++ code.write_counted ++ ", or " ++
            code.write_any ++ " for a write that may rightly change any number",
    ),

    // A worker's.
    .worker_failed_missing = error_text(
        "a [worker] does not say what runs when it fails",
        "no `// failed`",
        "a run that panics or passes its timeout is recorded by an action, and the worker " ++
            "names which, with no default",
        "name the action that records a failed run: `// failed .payment_failed`",
    ),
    .worker_sql_not_literal = error_text(
        "a worker reads with SQL that is not written out",
        "not one string literal",
        "the build reads every statement a worker can run, so its SQL is one string " ++
            "literal",
        "write the SQL out and pass values as parameters: " ++ code.worker_read,
    ),
    .worker_used_outside_handle = error_text(
        "`worker::` is used outside the body of a [handle]",
        "outside a [handle]",
        "a dispatch is committed with its handle's writes, so only a [handle] dispatches, " ++
            "itself",
        "dispatch from the [handle]'s own body: " ++ code.dispatch,
    ),
    .worker_not_called = error_text(
        "a worker's name is taken out of `worker`, or `worker` is given another name",
        "not `worker::<name>`",
        "the build reads every dispatch as `worker::<name>` written out in a [handle]",
        "bring the module in, `use crate::worker;`, and write the two names where you " ++
            "dispatch: " ++ code.dispatch,
    ),
    .action_used_outside_worker = error_text(
        "`action::` is used outside the body of a [worker]",
        "outside a [worker]",
        "only a worker names the action that records its run, and it does so itself",
        "name it in the [worker]'s own body: " ++ code.named,
    ),
    .action_not_called = error_text(
        "an action's name is taken out of `action`, or `action` is given another name",
        "not `action::<name>`",
        "the build reads every action a worker names as `action::<name>` written out in the " ++
            "[worker]",
        "bring the module in, `use crate::action;`, and write the two names in the worker: " ++
            code.named,
    ),
    .worker_calls_failure_action = Text{
        .title = "a worker calls an action that runs when a worker fails",
        .label = "`.{name}` runs when a worker fails",
        .related = "named here, by a worker's `// failed`",
        .why = "the framework submits a worker's failure action itself, when a run of that " ++
            "worker fails",
        .help = "to fail, return an error or panic: the framework then submits the action " ++
            "this worker's `// failed` names",
    },
    .worker_names_no_action = error_text(
        "a worker names no action",
        "a run of `.{name}` can only end without one",
        diagnostic.worker_ends_why,
        "name one where the work is done, " ++ code.named ++ ", and one for " ++
            diagnostic.worker_ends_help,
    ),
    .worker_names_worker = error_text(
        "a worker names another worker as the action that records its run",
        "`.{name}` is a worker",
        "the action that records a run has a [prefetch] and a [handle], and a worker " ++
            "has neither",
        "name an action with a [prefetch] and a [handle]; to start `.{name}`, " ++
            "dispatch it from a [handle]: " ++ code.dispatch_name,
    ),
    .worker_has_phase = error_text(
        "a worker has a lifecycle a worker cannot have",
        "a worker has no [{name}]",
        "a worker is one function, run for a dispatch: the action it names has the " ++
            "[prefetch] and [handle] that record its run",
        "remove the [{name}], or give it to an action of its own that the worker names: " ++
            code.named,
    ),
    .action_without_route = error_text(
        "an action that nothing calls",
        "`.{name}` has no [route] and no [render], and no worker names it",
        "an action is called by a page, a form or a link, which its [route] says, or by a " ++
            "worker, which names it",
        "for a page, write its `// [route]` and `// [render]`; for a worker, name it in the " ++
            "worker: " ++ code.named_name,
    ),

    // SQL.
    .sql_not_literal = error_text(
        "SQL is not written out where it is run",
        "not written out here",
        "the build checks an action's SQL, and the server runs a prefetch's reads itself, only " ++
            "by reading the SQL at the call: a constant or a `concat!` hides it from both",
        "write the SQL at the call, as one string, and pass values as parameters: " ++
            code.read_one,
    ),
    .sql_clock_read = error_text(
        "a handler's SQL reads the clock",
        "{name}",
        sql_effect_why,
        "pass the action's time, `ctx.now`, as a parameter: " ++ code.read_due ++ ". It is in " ++
            "milliseconds; as SQLite writes a time it is `datetime(?1 / 1000, 'unixepoch')`",
    ),
    .sql_randomness_drawn = error_text(
        "a handler's SQL draws randomness",
        "{name}",
        sql_effect_why,
        "draw it with `ctx.random` and pass it as a parameter: " ++ code.write_random ++ " For " ++
            "rows in a random order, read them and choose with `ctx.random` in the [handle]",
    ),
};

/// The kinds of a Rust file alone.
pub const texts_own = .{
    .rust_beside_language = Text{
        .title = "a project's actions are written in Rust and in another language",
        .label = "written in Rust",
        .related = "an action is written here, in the other language",
        .why = "Rust actions run in a program of their own beside the server, and a project " ++
            "has one such program: two are not started yet",
        .help = "write the project's actions in one language",
    },
    .rust_file_name = error_text(
        "a file's name cannot be the name of a Rust module",
        "its module would be `{name}`",
        "each file is a module of one program, by the file's name: a word in small letters, " ++
            "digits and `_`, no word of Rust's own, and not one that is taken at the top of " ++
            "that program (`main`, `std`, the SDK's, a folder's beside it, and `worker` and " ++
            "`action` in a project that has workers)",
        "rename the file or its folder, as `charge_card.rs` for `charge-card.rs`",
    ),
    .rust_lifecycles_apart = Text{
        .title = "an action's lifecycles are in two files",
        .label = "not in the file of its [handle]",
        .related = "its [handle] is here",
        .why = "the build reads an action whole in one file: its lifecycles, its statuses and " ++
            "the names of its reads; only its rows and its data may be another file's",
        .help = "move this lifecycle into the file of the action's [handle]",
    },
    .rust_context_unread = error_text(
        "a function does not name its context's types as the build reads them",
        "takes no `ctx: {name}`",
        "the build reads from that type what the action's data is, and what its prefetch " ++
            "gives, and writes their readers from it",
        "write its first parameter so, `Data` the struct the route gives (`NoData` for none) " ++
            "and `Prefetched` the one the [prefetch] returns: `ctx: {name}`",
    ),
    .rust_data_unread = error_text(
        "an action's data is no struct that the build can read",
        "no struct with named fields that this file declares or brings in",
        "the data crosses between the server and this program by its fields' names, which the " ++
            "build reads where the struct is declared",
        "declare it in this file, `pub struct NewOrder { name: String }`, or bring in another " ++
            "file's, " ++ code.use_data ++ ", and so each struct its fields hold; an action " ++
            "with no data has `NoData`",
    ),
    .rust_cron_data = error_text(
        "a cron's context names data",
        "a cron has no data",
        "the server runs a cron at its interval: nobody asks for it, so nothing is given to it",
        "write `NoData`: `ctx: " ++ context_cron ++ "`",
    ),
    .rust_prefetched_other = Text{
        .title = "a [handle]'s context names another struct than its [prefetch] returns",
        .label = "not what the [prefetch] returns",
        .related = "the [prefetch]",
        .why = "what the [handle] is given in `ctx.prefetched` is what the [prefetch] returned",
        .help = "name the struct the [prefetch] returns: `ctx: " ++ context_handle ++ "`",
    },
    .rust_status_unread = error_text(
        "a [handle] returns no statuses that the build can read",
        "not an enum of this file whose variants are names alone",
        "the variants are the action's statuses, which the build and the server know by their " ++
            "names, so a variant holds no value",
        "declare them in this file, " ++ code.statuses ++ ", and return it, or an " ++
            "`Outcome<Status>`; what the page shows, its render reads from `ctx.data` and " ++
            "`ctx.prefetched`",
    ),
    .rust_prefetch_body = error_text(
        "a [prefetch] is written so that the build cannot read its reads",
        "does not end with its struct, each field one read",
        "the server makes an action's reads itself, and knows them by what is written: nothing " ++
            "is read or returned before the struct, and nothing is done to a read there",
        "end with the struct written out, each field one " ++ code.read_one ++ " or " ++
            code.read_many ++ ": " ++ code.body ++ "; what is worked out from the rows goes " ++
            "in the [handle] or the [render]",
    ),
    .rust_row_unread = error_text(
        "a read gives rows of no struct that the build can read",
        "no struct with named fields that this file declares or brings in",
        "a row is read into its struct by the names of its fields, which the build reads " ++
            "where the struct is declared",
        "declare the row in this file, with a field for each column of the SELECT, " ++
            "`struct Row { id: Id, name: String }`, or bring in another file's, " ++
            code.use_row ++ "; a worker names it in the call: " ++ code.worker_read,
    ),
    .rust_parameters_unread = error_text(
        "a read's parameters are not written out in its call",
        "not a `params![..]`",
        "the build counts them, and the server gives the ones it has itself",
        "write them in the call: " ++ code.read_one,
    ),
    // One fault in several forms: the label says which was written, and
    // the same one form takes the place of each.
    .rust_struct_use_form = Text{
        .title = "a struct of another file is not named as the build reads it",
        .label = "{name}",
        .related = "the build reads this type here",
        .why = "a row's struct and the data's are read in the file that declares them, which " ++
            "the build finds by one written form: a `use` from `crate` that keeps the " ++
            "struct's own name",
        .help = "bring it in at the top of this file, alone or in braces, " ++ code.use_row ++
            ", and write its name alone where the type is used",
    },
    .rust_struct_use_unread = Text{
        .title = "a `use` brings in no struct that the build can read",
        .label = "{name}",
        .related = "the build reads this type here",
        .why = "a row's struct and the data's are read by their fields' names, in the file " ++
            "that declares them",
        .help = "name the file that declares it, `src/list_items.rs` for " ++ code.use_row ++
            ", where it has named fields: `pub struct ItemRow { pub id: Id, pub name: String }`",
    },
};

/// The kinds a Rust file cannot come to. Most refuse a form only TypeScript
/// has, or are of a check that reads TypeScript alone.
fn another_language(kind: Kind) bool {
    // An import's path, in a page's file.
    if (std.mem.startsWith(u8, @tagName(kind), "client_import_")) return true;
    return switch (kind) {
        .function_type_parameters,
        .arrow_without_semicolon,
        .arrow_returns_function,
        .code_under_annotation,
        .function_default_export,
        .handle_left_out,
        .file_holds_jsx,
        .file_not_closed,
        .return_type_in_braces,
        // Of a request and what a route returns.
        .route_async,
        .route_returns_body,
        .route_id_zeros,
        .route_params_returned,
        .route_parameter_unknown,
        .route_return_key_unknown,
        .request_body_is_text,
        // What a [handle] returns: in Rust an enum, which its compiler
        // holds the returns and the render's `match` to.
        .status_spelling,
        .status_not_literal,
        .handle_return_missing,
        .handle_answer_field_unknown,
        .render_status_missing,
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
        .pack_delete_outside_handle,
        .pack_delete_renamed,
        .write_rows_after_call,
        .worker_db_not_named,
        .worker_db_not_called,
        .worker_not_async,
        .worker_read_not_awaited,
        .await_not_needed,
        .handler_waits,
        .db_method_unknown,
        .db_not_called,
        .db_not_named,
        .db_call_not_read,
        .render_reads_database,
        .clock_read,
        .randomness_unseeded,
        .outside_reached,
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
        .sql_too_long,
        .sql_values_count,
        .write_replace,
        .query_all_without_limit,
        .query_all_limit_not_number,
        .query_used_as_list,
        // A page's (`client_rust_test.zig`).
        .client_tagged_template,
        .client_value_outside_sig,
        .client_sig_value_call,
        .client_backslash,
        .client_placeholder_not_printed,
        .client_tsconfig_paths,
        // Zig's own, and a plugin's, which is written in Zig.
        .worker_in_zig,
        .cron_in_zig,
        .worker_names_zig_action,
        .zig_beside_typescript,
        .plugin_action_name,
        .plugin_folder_name,
        .plugin_apart,
        => true,
        else => false,
    };
}

/// What only TypeScript or Zig writes. A page's own code is JavaScript in
/// every language, so what it may hold is not here.
const foreign_words = [_][]const u8{
    "TypeScript", ".ts`",             "npx",        "export ",    "exported",
    "import {",   "{ status",         "{ rows:",    "{ data",     "return \"",
    "===",        "queryAll",         " [ctx.",     "`worker.",   "`action.pay",
    "throws",     "`case ",           "JSON.",      "backtick",   "${",
    "`default`",  "template literal", ", []",       "`async`",    "`undefined`",
    "are null",   "req.body",         "req.params", "keep: true", "`(ctx, db)",
    "Zig",        ".zig",             "t.worker",   "t.action",   "= .{",
    ", .{",       "`.ok`",            "= struct",   "`?Row`",     "anytype",
};

test "rust words: a kind a Rust file can come to shows no other language" {
    var found: u32 = 0;
    for (std.enums.values(Kind)) |kind| {
        if (another_language(kind)) continue;
        const text = diagnostic.text_in(.rust, kind);
        for ([_][]const u8{ text.title, text.label, text.related, text.why, text.help }) |words| {
            for (foreign_words) |word| {
                if (std.mem.indexOf(u8, words, word) == null) continue;
                // The words of a write in Rust, which hold the shape of a
                // TypeScript one's.
                if (std.mem.eql(u8, word, "{ rows:") and
                    std.mem.indexOf(u8, words, "Written { rows:") != null) continue;
                std.debug.print("{s} says `{s}`: {s}\n", .{ @tagName(kind), word, words });
                found += 1;
            }
        }
    }
    try testing.expectEqual(0, found);
}

/// A file of every piece of Rust the words show, compiled against the SDK
/// with the other files of its folder (`tests/compile_fail.rs`).
const shown_path = "packages/rust/sdk/tests/compile/build_words.rs";

/// What stands between backticks in these words and is no Rust to compile:
/// an annotation or a directive, a path, a name alone, SQL, or what the
/// words refuse.
fn no_code(shown: []const u8) bool {
    if (std.mem.startsWith(u8, shown, "//")) return true;
    if (std.mem.startsWith(u8, shown, "/")) return true;
    if (std.mem.startsWith(u8, shown, ".")) return true;
    if (std.mem.startsWith(u8, shown, "WHERE ")) return true;
    if (std.mem.startsWith(u8, shown, "datetime(")) return true;
    // Said as a sketch or refused, a page's own code and markup, and a raw
    // string's marks. Each type that fills `ctx: {name}` the test looks for.
    for ([_][]const u8{
        "params![..]",
        "pub fn {name}(...)",
        "worker::<name>",
        "action::<name>",
        "ctx: {name}",
        "<script type=\"kissly\">",
        "<script src=\"/assets/...\">",
        "r#\"...\"#",
        "html![..]",
        "page.run(code, values)",
        "sig name = ...;",
        "r#\"",
        "\"#",
        "{{ }}",
        "title=\"{{greeting + this.dataset.name}}\" data-name=\"...\"",
        "a &lt; b",
        "concat!",
    }) |sketch| if (std.mem.eql(u8, shown, sketch)) return true;
    // A name, or a mark: a statement has more than one word.
    return std.mem.indexOfAny(u8, shown, " (<![\"") == null;
}

fn character_of_name(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or char == '_';
}

/// Whether `shown` stands in `file`, in which `{name}` is any name, `...`
/// in SQL is any text of it, and white space is as it likes.
fn stands_at(shown: []const u8, file: []const u8) bool {
    var at: usize = 0;
    var rest = shown;
    while (rest.len > 0) {
        if (std.mem.startsWith(u8, rest, diagnostic.name_placeholder)) {
            rest = rest[diagnostic.name_placeholder.len..];
            while (at < file.len and std.ascii.isWhitespace(file[at])) at += 1;
            const start = at;
            while (at < file.len and character_of_name(file[at])) at += 1;
            if (at == start) return false;
        } else if (std.mem.startsWith(u8, rest, "...")) {
            rest = rest["...".len..];
            at = std.mem.indexOfPos(u8, file, at, rest[0..@min(rest.len, 5)]) orelse return false;
        } else if (std.ascii.isWhitespace(rest[0])) {
            rest = rest[1..];
        } else if (at < file.len and std.ascii.isWhitespace(file[at])) {
            at += 1;
        } else {
            if (at == file.len or file[at] != rest[0]) return false;
            at += 1;
            rest = rest[1..];
        }
    }
    return true;
}

fn stands_in(shown: []const u8, file: []const u8) bool {
    for (0..file.len) |start| if (stands_at(shown, file[start..])) return true;
    return false;
}

test "rust words: every piece of Rust they show is in the file that is compiled" {
    const file = try std.fs.cwd().readFileAlloc(testing.allocator, shown_path, 1 << 20);
    defer testing.allocator.free(file);

    var missing: u32 = 0;
    var shown_count: u32 = 0;
    inline for (.{ client_rust.texts, texts, texts_own }) |group| {
        inline for (@typeInfo(@TypeOf(group)).@"struct".fields) |field| {
            const text: Text = @field(group, field.name);
            for ([_][]const u8{ text.label, text.related, text.why, text.help }) |words| {
                var parts = std.mem.splitScalar(u8, words, '`');
                _ = parts.next();
                while (parts.next()) |shown| {
                    _ = parts.next();
                    if (no_code(shown)) continue;
                    shown_count += 1;
                    if (stands_in(shown, file)) continue;
                    std.debug.print("{s} shows `{s}`, which is not in {s}\n", .{
                        field.name, shown, shown_path,
                    });
                    missing += 1;
                }
            }
        }
    }
    try testing.expect(shown_count > 30);
    try testing.expectEqual(0, missing);

    for ([_][]const u8{ context_handle, context_live, context_cron, context_worker }) |context| {
        var buffer: [64]u8 = undefined;
        const shown = try std.fmt.bufPrint(&buffer, "ctx: {s}", .{context});
        try testing.expect(stands_in(shown, file));
    }

    // The test itself: what is not there is not found.
    try testing.expect(stands_in("Status::{name}", "return Status :: Ok"));
    try testing.expect(!stands_in("db.query_every(", file));
}
