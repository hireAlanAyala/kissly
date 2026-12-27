//! The words of the build's errors for a slip of the hand: something
//! written almost as the build reads it, or as another framework writes
//! it, which would otherwise be passed over in silence, or refused by
//! the compiler in a file the developer did not write
//! (`annotation_mistakes.zig` finds most of them).
//!
//! In a file of its own because each group's is: `build_diagnostic.zig`
//! gathers them by name.

const std = @import("std");
const diagnostic = @import("build_diagnostic.zig");
const Text = diagnostic.Text;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

fn related_text(
    title: []const u8,
    label: []const u8,
    related: []const u8,
    why: []const u8,
    help: []const u8,
) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = related };
}

/// An annotation, its name, and the function under it.
pub const texts_annotation = .{
    .annotation_not_read = error_text(
        "a comment looks like an annotation and is not one",
        "not read as `{name}`",
        "the build reads an annotation written exactly so, `// [phase] .name`, and takes any " ++
            "other comment for the developer's own: the action would be without this phase",
        "write `{name}`",
    ),
    .action_name_spelling = error_text(
        "an action's name has a character that is not a letter, a digit or `_`",
        "the name ends before this",
        "an action is called by its name, `action.place_order(...)`, so the name is a word",
        "write `.{name}`, in each of its annotations",
    ),
    .action_name_near = related_text(
        "an action has only a part of what it needs, under a name like another's",
        "`.{name}` is written nearly so",
        "the action with that name",
        "an action's parts are found by its name, which is the same in each annotation",
        "if they are one action, write `.{name}` here too",
    ),
    .action_without_route = error_text(
        "an action that nothing calls",
        "`.{name}` has no [route] and no [render], and no worker names it",
        "an action is called by a page, a form or a link, which its [route] says, or by a " ++
            "worker, which names it",
        "for a page, write its `// [route]` and `// [render]`; for a worker, name it in the " ++
            "worker: `action.{name}(ctx.id, {});`",
    ),
    .action_in_two_files = related_text(
        "an action is written in two files",
        "`.{name}` here, whole",
        "and here",
        "the build reads every handler file under the folder it is given, whatever the " ++
            "file's name, and of two actions of one name it could not say which runs",
        "move the copy out of the folder, or give it the name of another action",
    ),
    .code_under_annotation = error_text(
        "a constant stands between an annotation and its function",
        "`{name}` is not the annotation's function",
        "an annotation is for the declaration on the first line of code under it",
        "move `{name}` above the annotation",
    ),
    .function_default_export = error_text(
        "the function under an annotation is a default export",
        "exported as the file's default",
        "the build imports the function by its name, and a default export has none outside " ++
            "its file",
        "take out `default`: `export function name(`",
    ),
    .function_name_repeated = related_text(
        "two functions of one file have the same name",
        "`{name}` again",
        "the first",
        "a file exports a name once: with two, the file does not load and none of its " ++
            "actions run",
        "put each action in a file of its own, or tell the functions apart by name: the " ++
            "annotation binds the function, whatever it is called",
    ),
};

/// A route's `// match`, and what a `[route]` returns.
pub const texts_route = .{
    .route_without_match = error_text(
        "a [route] does not say which requests it is for",
        "no `// match` under it",
        "without one no request reaches the action",
        "write the method and the path on the next line: `// match GET /orders/:id`",
    ),
    .route_method_unknown = error_text(
        "a route is for a method the server does not take",
        "`{name}` is not GET, POST, PUT or DELETE",
        "the server reads those four methods, and refuses any other before it looks for an " ++
            "action",
        "for a change, `// match PUT /orders/:id`, or a path of its own: " ++
            "`// match POST /orders/:id/edit`",
    ),
    .match_words_after = error_text(
        "a `// match` has something after its path",
        "not a part of the path",
        "a path has no space in it, so the line ends with the path",
        "end the line after the path, and write the note above the annotation",
    ),
    .route_path_character = error_text(
        "a route's path has a character that would be matched as it is written",
        "`{name}` stands for nothing but itself",
        "the one part of a path that varies is a parameter, a colon and a name. There are no " ++
            "patterns: braces, brackets and `*` are those very characters",
        "a part that varies is `:id`: `// match GET /orders/:id`. What follows a `?` is a " ++
            "`// query tab` on a line of its own, and the path is without it",
    ),
    .route_path_too_long = error_text(
        "a route's path is too long",
        std.fmt.comptimePrint("over {d} characters", .{diagnostic.route_pattern_max}),
        std.fmt.comptimePrint(
            "every request is compared with each route's path, so a path is held to {d} characters",
            .{diagnostic.route_pattern_max},
        ),
        "shorten the path",
    ),
    .route_parameters_too_many = error_text(
        "a route has more parameters than a route may",
        "it has {name}",
        "a request's parameters, those of the path and the `// query` ones together, are held " ++
            "in a fixed table",
        "take one out: put two filters in one parameter (`?filter=open,today`), or read the " ++
            "rest from the request's body",
    ),
    .route_return_key_unknown = error_text(
        "a [route] returns something nothing reads",
        "`{name}` is not `id` or `data`",
        "the action's later phases are given what the route returns as `ctx.id` and " ++
            "`ctx.data`, and nothing else of it: the server refuses the request",
        "put it in `data`: `return { id: req.params.id, data: { {name} } };`",
    ),
};

/// The SDK's names and calls.
pub const texts_sdk = .{
    .sdk_name_not_imported = error_text(
        "a name of the SDK's is used and not imported",
        "`{name}` is not defined in this file",
        "the action would throw the first time it reached this line",
        "import it at the top of the file: `import { {name} } from \"tigerweb-node\";`",
    ),
    .db_method_unknown = error_text(
        "`db` has no call of this name here",
        "no `db.{name}` in this phase",
        "the action would throw the first time it reached this line",
        "a [prefetch] and a [worker] read, `db.query(sql, values)` for one row and " ++
            "`db.queryAll(sql, values)` for a list; a [handle] writes, `db.execute(sql, values)`",
    ),
    .render_reads_database = error_text(
        "a [render] uses `db`, which it is not given",
        "`db` is not defined here",
        "a render only shows the page: its rows were read by the action's [prefetch], and " ++
            "are in `ctx.prefetched`",
        "read what the page needs in the [prefetch]",
    ),
    .await_not_needed = error_text(
        "a handler waits for a call that returns at once",
        "`{name}` is not a promise",
        "a write and a dispatch are only noted when they are called; the server carries them " ++
            "out after the handler has returned",
        "take out `await`",
    ),
    .request_body_is_text = error_text(
        "a [route] waits for the request's body, which is there already",
        "the body is text, in `req.body`",
        "a route is called once the whole request has come",
        "write `JSON.parse(req.body)`",
    ),
    .worker_not_async = error_text(
        "a [worker]'s function is not `async`",
        "`{name}` is not `async`",
        "a worker's run is over when its promise is settled, and its reads are waited for",
        "write `export async function {name}(`",
    ),
    .worker_read_not_awaited = error_text(
        "a [worker]'s read is not waited for",
        "`{name}` is a promise, not what was read",
        "a promise is never null and has none of the row's fields, so what is asked of it is " ++
            "always wrong and never fails",
        "write `const {name} = await db.query(...)`",
    ),
};

/// What a `[prefetch]` returns, and SQL.
pub const texts_sql = .{
    .prefetch_key_not_name = error_text(
        "a [prefetch] gives a query a name that is not a plain word",
        "not a plain word",
        "the rows are read by the name, `ctx.prefetched.order`, and the build reads the names " ++
            "as they are written",
        "letters, digits and `_`, with no quotes: `return { the_item: db.query(...) };`",
    ),
    .prefetch_key_repeated = related_text(
        "a [prefetch] gives two queries one name",
        "`{name}` again",
        "the first",
        "the rows of the second would hide those of the first",
        "give each query a name of its own",
    ),
    .prefetch_key_too_long = error_text(
        "a [prefetch] gives a query a name that is too long",
        std.fmt.comptimePrint("over {d} characters", .{diagnostic.prefetch_key_max}),
        "the name goes with the rows to the handlers, its length in one byte",
        "shorten it",
    ),
    .sql_two_statements = error_text(
        "one call holds two SQL statements",
        "this one would never run",
        "a call runs the first statement of its text and nothing after it",
        "write a call for each: they are saved together, or not at all",
    ),
    .handle_sql_returns_rows = error_text(
        "a [handle]'s write returns rows",
        "there is nobody to give the rows to",
        "a handle's writes run after it has returned, so a write gives nothing back, and the " ++
            "server refuses one that would",
        "take out `RETURNING`. An action's id is known before the write: it is `ctx.id`",
    ),
    .sql_column_required = error_text(
        "an INSERT leaves out a column that must have a value",
        "no value for {name}",
        "the column is NOT NULL and has no default, so the database refuses the row each time " ++
            "(and `INSERT OR IGNORE` leaves it out in silence)",
        "name the column and give it a value, or give it a DEFAULT in the tables",
    ),
};

/// A page's code, and a file the build cannot read.
pub const texts_client = .{
    .client_action_without_id = error_text(
        "a page calls an action without its id",
        "`id` is left out: the first argument is data",
        "an action is about one thing, and its id comes first: with data in its place the " ++
            "request names nothing",
        "for a new thing, `{name}(genId(), { ... })`; for one that is there, its id: " ++
            "`{name}(this.dataset.id, { ... })`",
    ),
    .client_binding_half_closed = error_text(
        "a `{{` is not closed",
        "no `}}` before the end of the line",
        "the page's text up to the next `}}` would be read as code",
        "close it with two braces: `{{message}}`",
    ),
    .client_string_cut = error_text(
        "a string in a page's script is cut in two by a new line",
        "`\\n` makes a new line here, before a browser reads the script",
        "the page is a text in backticks, in which `\\n` is a new line, and a string in quotes " ++
            "may not have one in it",
        "write two backslashes, `\\\\n`",
    ),
    .file_holds_jsx = error_text(
        "a file has JSX in it",
        "markup outside a string",
        "the build does not take JSX: a page is text, which the server sends as it is",
        "write the page in backticks: `page.html(`<p>No such item.</p>`, {});`",
    ),
    .file_not_closed = error_text(
        "a file ends inside something that was never closed",
        "the file ends here, and a brace, a bracket or a backtick is still open",
        "nothing after the one that is open is read as it was meant",
        "look at the last function that was changed; `npx tsc --noEmit` says which it is",
    ),
    .file_not_utf8 = error_text(
        "a file is not UTF-8 text",
        "from here",
        "the build, the server and the browser read UTF-8",
        "save the file again as UTF-8",
    ),
};
