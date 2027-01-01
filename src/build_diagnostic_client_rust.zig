//! What the build says of a page in a Rust file where the words of the
//! `client_` and `asset` kinds (`build_diagnostic_client.zig`,
//! `build_diagnostic_assets.zig`) name what only TypeScript has: a
//! template literal and its `${}`, `npx tsc`. A kind that is not here says
//! the same in both languages. A prefetch's and a worker's kinds whose help
//! shows a declaration or a call are here too, in Rust's. Every kind a Rust file can come to says
//! nothing of TypeScript (the test in `client_rust_test.zig`).
//!
//! Working, not official.

const diagnostic = @import("build_diagnostic.zig");

const Text = diagnostic.Text;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

const server_value_help = "put it in a quoted `data-` attribute and read `this.dataset`";

const encoder_why = "HTML escaping leaves a space, `=` and letters as they are, so a " ++
    "visitor's text there becomes attributes or a tag of its own, a `data-k-` marker " ++
    "among them, and the build cannot know what the browser will read";

const compiled_once = "a piece is compiled once for every request and found in the page " ++
    "by its text; with a server value in it, its text changes per request and no " ++
    "compiled function has it";

pub const texts = .{
    .client_literal_starts_in_tag = error_text(
        "a string starts inside a tag the build cannot see",
        "after a `>` and before any `<`",
        "an `html!`, or a string outside one, is read as starting in text; this one has " ++
            "a `>` before any `<`, so it starts inside a tag written before it, and the " ++
            "build cannot tell whether this is in text or in an attribute",
        "write the whole tag in one `html!`; join pages between elements, not inside a tag",
    ),
    .client_literal_ends_in_tag = error_text(
        "a string ends inside a tag",
        "ends {name}",
        "what is written after it is read by the browser inside the tag, where HTML " ++
            "escaping leaves a space, `=` and letters as they are: a value there can add " ++
            "attributes of its own, a `data-k-` marker among them",
        "write the tag whole in one `html!`, and put a server value in a quoted " ++
            "attribute: `html![\"<p title=\\\"\", title, \"\\\">\"]`",
    ),
    .client_literal_ends_open = error_text(
        "a string ends inside a value or an element it leaves open",
        "ends {name}",
        "the build reads every `html!`, and every string outside one, as starting in " ++
            "text; what is written after this one is read by the browser where this one " ++
            "ends, so a server value there lands where the build did not check it: past " ++
            "the value's quote, or as markup where the build reads text",
        "write the value, the element or the svg whole in one `html!`, with the server's " ++
            "value a part of it",
    ),
    .client_text_lt_starts_tag = error_text(
        "a `<` in a string the build cannot tell is not part of a page",
        "{name}",
        "the build reads every string as a piece of a page unless the code shows it is " ++
            "not (compared with `==`, a `match`'s pattern, given to `contains`, `split` or " ++
            "another method that only looks for it, or to a macro that writes to the log): " ++
            "written before more text, a `<` here is the start of a tag to the browser, and " ++
            "the letters, spaces and `=` after it, a server value's among them, which HTML " ++
            "escaping leaves as they are, are its name and attributes",
        "if it is text on the page, write `&lt;` (`a &lt; b`); if it is data, compare or " ++
            "search with it where you write it (`sign == \"<\"`), however the character is " ++
            "written (`\"\\x3c\"` is the same `<`); a server value never goes right after a " ++
            "`<`: put it in text or a quoted attribute",
    ),
    .client_nested_literal_changes_context = error_text(
        "a page put into another leaves that one in another state",
        "ends {name}",
        "the outer `html!` goes on after it as if it ended where it began, so the build " ++
            "would read the rest of the page wrong",
        "close in this one what it opens (a quote, a tag, a comment), or move the whole " ++
            "element into it",
    ),
    .client_hole_in_script_attribute = error_text(
        "a server value in an attribute of a `<script>`",
        "a server value here",
        "a script's type and address decide what runs; the build reads them, so they " ++
            "are written in the string",
        "write the attribute whole in the string",
    ),
    .client_hole_in_plain_script = error_text(
        "a server value in a script that is not a signals script",
        "a server value here",
        "a script's text is code, or data its reader parses, and HTML escaping makes " ++
            "a value safe in neither: in a plain script the value runs as code, and in a data " ++
            "script (`application/json`) a quote in it ends the string",
        "put it in a quoted `data-` attribute, which the code reads",
    ),
    .client_hole_unquoted = error_text(
        "a server value in an unquoted attribute value",
        "not in quotes",
        encoder_why,
        "quote the value: `html![\"<p title=\\\"\", title, \"\\\">\"]`",
    ),
    .client_hole_in_tag = error_text(
        "a server value inside a tag",
        "a server value {name}",
        encoder_why,
        "write the tag and its attributes in the string and put the value in a quoted " ++
            "attribute; to choose attributes, choose between whole strings in the tag: " ++
            "`if hidden { html![\" hidden\"] } else { html![] }`",
    ),
    .client_answer_script = error_text(
        "a script of type engine-answer",
        "the server's own",
        "the server appends the one answer script of a document",
        "remove it; call `page.run` and `page.sig` from the render",
    ),
    .client_inline_script = error_text(
        "an inline <script> the page's policy refuses",
        "runs nowhere",
        "this project writes the client's syntax (a handler, a `{{ }}`, a signals " ++
            "script or `page.run`), so its pages load the engine and are sent with a strict " ++
            "content security policy (no inline script): the browser will not run this " ++
            "and logs an error at every load",
        "move it to a file of `assets/` and load it with `<script src=\"/assets/...\">`, " ++
            "or write it as a signals script, `<script type=\"kissly\">`",
    ),
    .client_script_not_closed = error_text(
        "a signals script is not closed in its string",
        "ends before `</script>`",
        "the build compiles a signals script from one `html!`, or one string outside one; " ++
            "the rest is written by another, so the build cannot take the script out of " ++
            "the page",
        "open and close the script in one `html!`; join the page around it, not through it",
    ),
    .client_attribute_duplicate = error_text(
        "an attribute twice on one tag",
        "`{name}` again",
        "the browser keeps the first and drops the rest; the build would mark both. " ++
            "Across strings too: an attribute of an `html!` put into a tag is on that tag",
        "write `{name}` once; choose between two values inside the one attribute, or " ++
            "between two `html!` in one place",
    ),
    .client_hole_in_handler = error_text(
        "a server value inside a handler",
        "in `{name}`",
        compiled_once,
        server_value_help ++ "; write `{name}` with fixed text",
    ),
    .client_hole_in_binding = error_text(
        "a server value inside `{{ }}`",
        "a server value here",
        compiled_once,
        server_value_help,
    ),
    .client_hole_in_script = error_text(
        "a server value inside a signals script's code",
        "a server value here",
        compiled_once,
        server_value_help ++ ", or make it a signal's first value: " ++
            "`html![\"<script type=\\\"kissly\\\">sig name = \", name, \";</script>\"]`",
    ),
    .client_hole_beside_binding = error_text(
        "a server value beside `{{ }}` in one value",
        "a server value in a bound value",
        "the engine works a bound value out whole from what the build read; the " ++
            "server's part changes per request and is not in it, so the engine would write " ++
            "over it",
        "make the whole value one `{{ }}` and give it the server's part through a " ++
            "`data-` attribute: `title=\"{{greeting + this.dataset.name}}\" " ++
            "data-name=\"...\"`",
    ),
    .client_print_name_left = error_text(
        "a name in braces that a format leaves as text",
        "`{{name}}` on the page",
        "a format writes `{{` as one `{`, so the browser is given one pair of braces, " ++
            "which binds nothing, and a visitor reads the name",
        "write the page with `html![..]`, where a brace is a brace and a binding is " ++
            "`{{ }}`; braces that are meant to be read go in by a value",
    ),
    .client_binding_reads_no_signal = error_text(
        "a `{{ }}` that reads no signal",
        "no `sig` or script's function is read here",
        "a `{{ }}` is worked out again when a signal it reads changes, and the build " ++
            "replaces it with a marker for the engine: one that reads no signal and no " ++
            "function of a signals script never changes, and braces meant for another " ++
            "program (a mail merge, a template shown as text) would be erased",
        "declare the signal in this file (`sig name = ...;` in a " ++
            "`<script type=\"kissly\">`). For braces a browser is to show as text, write " ++
            "`&#123;&#123;` and `&#125;&#125;`. Braces another program must find as they " ++
            "are (a mail's merge tag) cannot be written that way: keep them in a string of " ++
            "their own with no tag in it, which the build leaves as it is, and put it in " ++
            "the page as a value (`const MERGE: &str = \"{{first_name}}\"`)",
    ),
    .client_sig_not_a_value = error_text(
        "a signal's first value is neither a literal nor the server's",
        "`{name}` is worked out",
        "a first value travels in the page as data and no code is run to make it; a " ++
            "signal holds a boolean, a number or a string",
        "write a literal, or the server's value as a part of the `html!`, " ++
            "`\"sig {name} = \", value, \";\"`, and work the rest out in a function",
    ),
    .client_sig_value_unfollowed = error_text(
        "a signal's first value the build cannot encode",
        "{name}",
        "the build writes the encoder round the one value that stands there, in the copy " ++
            "that runs, so it has to see it as one part of an `html!`",
        "write the page with `html![..]` and the value as one part: " ++
            "`html![\"<script type=\\\"kissly\\\">sig name = \", name, \";</script>\"]`; a " ++
            "value with a comma outside brackets goes in a `let` first",
    ),
    .client_literals_too_deep = error_text(
        "pages nest too deep",
        "too deep",
        "the build reads an `html!` in a value of another, one in the next, to a bounded " ++
            "depth",
        "build the inner part in a function of its own",
    ),
    .client_file_not_parsed = error_text(
        "the build cannot read this file",
        "nothing closes or opens this",
        "a bracket or a quote without its other half stops the build there, which may be " ++
            "a little away from the mistake",
        "look here for a `)`, `]`, `}` or quote that is missing or too many",
    ),
    .client_literals_unreadable = error_text(
        "the build cannot read this string",
        "this escape",
        "Rust refuses the escape (`\\q`, `\\x80`), so the string's value is not known to " ++
            "the build",
        "fix the escape, or write the string as it is between `r#\"` and `\"#`",
    ),
    .client_js_code_not_literal = error_text(
        "the code of `page.run(code, values)` is not written out",
        "not fixed text",
        "the build compiles the code of every `page.run` a render writes; a server " ++
            "value goes in `values`",
        "write the code as one string: " ++
            "`page.run(\"location.assign(url)\", &[(\"url\", url.into())])`",
    ),
    .client_js_values_not_object = error_text(
        "the values of `page.run(code, values)` are not written in place",
        "not `&[(\"name\", ...)]`",
        "the build compiles the code with the names of the values as its parameters",
        "write the values in place, each with a name the code can read: " ++
            "`&[(\"url\", next.into())]`",
    ),
    .client_string_cut = error_text(
        "a `\\n` cuts a string of the page's script in two",
        "a line break in the browser's string",
        "the browser runs what the string's text holds: Rust turned `\\n` into a line break " ++
            "first, and a string in quotes cannot hold one",
        "write the script in a raw string, `r#\"...\"#`, where `\\n` reaches the browser as it " ++
            "is written, or `\\\\n` here",
    ),
    .asset_path_built = error_text(
        "a path under /assets/ put together when the page is made",
        "`{name}` is a path only once its parts are joined",
        "the build gives each file of `assets/` an address that holds the digest of its " ++
            "bytes, and writes it where the page names the file by its whole path; a path " ++
            "with a value in it or beside it, or a string that is a part of one, names no " ++
            "file the build can find, and the server serves nothing at the plain path it " ++
            "becomes",
        "write each file's path whole, as a string of its own, and choose among the " ++
            "strings: `if dark { \"/assets/dark.css\" } else { \"/assets/light.css\" }`; a " ++
            "string that is a whole path is rewritten wherever it is used",
    ),
    // A prefetch's, a worker's and what it names, in Rust's words.
    .prefetch_struct_unread = error_text(
        "a [prefetch] returns no struct that the build can read",
        "its return type names no `struct Name { ... }` of this file",
        "the fields of that struct are the names of the prefetch's reads, and the " ++
            "build writes them down for the server, which names a CALL's rows by them",
        "declare the struct in the action's file, with a named field for each read",
    ),
    .prefetch_field_unread = error_text(
        "a field of a [prefetch]'s struct is no read",
        "no read gives `{name}` this type",
        "each field of that struct is filled by a read of its own: one row, or a list of them",
        "write `Option<Row>` for one row, or `Vec<Row>` for a list, `Row` a struct with a " ++
            "field for each column; a value that is no row belongs in the route's data",
    ),
    .worker_sql_not_literal = error_text(
        "a worker reads with SQL that is not written out",
        "not one string literal",
        "the build reads every statement a worker can run, so its SQL is one string " ++
            "literal",
        "write the SQL out and pass values as parameters: " ++
            "`db.query::<Row>(\"SELECT ... WHERE id = ?1\", params![ctx.id])`",
    ),
    .worker_used_outside_handle = error_text(
        "`worker::` is used outside the body of a [handle]",
        "outside a [handle]",
        "a dispatch is committed with its handle's writes, so only a [handle] dispatches, " ++
            "itself",
        "dispatch from the [handle]'s own body: " ++
            "`db.dispatch(worker::charge_payment, id, &data);`",
    ),
    .worker_not_called = error_text(
        "a worker's name is taken out of `worker`, or `worker` is given another name",
        "not `worker::<name>`",
        "the build reads every dispatch as `worker::<name>` written out in a [handle]",
        "bring the module in, `use crate::worker;`, and write the two names where you " ++
            "dispatch: `db.dispatch(worker::charge_payment, id, &data);`",
    ),
    .action_used_outside_worker = error_text(
        "`action::` is used outside the body of a [worker]",
        "outside a [worker]",
        "only a worker names the action that records its run, and it does so itself",
        "name it in the [worker]'s own body: `Named::action(action::payment_done, ctx.id, data)`",
    ),
    .action_not_called = error_text(
        "an action's name is taken out of `action`, or `action` is given another name",
        "not `action::<name>`",
        "the build reads every action a worker names as `action::<name>` written out in the " ++
            "[worker]",
        "bring the module in, `use crate::action;`, and write the two names in the worker: " ++
            "`Named::action(action::payment_done, ctx.id, data)`",
    ),
    .worker_calls_failure_action = Text{
        .title = "a worker calls an action that runs when a worker fails",
        .label = "`.{name}` runs when a worker fails",
        .related = "named here, by a worker's `// failed`",
        .why = "the framework submits a worker's failure action itself, when a run of that " ++
            "worker fails",
        .help = "to fail, panic: the framework then submits the action this worker's " ++
            "`// failed` names",
    },
    .worker_names_worker = error_text(
        "a worker names another worker as the action that records its run",
        "`.{name}` is a worker",
        "the action that records a run has a [prefetch] and a [handle], and a worker " ++
            "has neither",
        "name an action with a [prefetch] and a [handle]; to start `.{name}`, " ++
            "dispatch it from a [handle] with `db.dispatch(worker::{name}, id, &data)`",
    ),
    .worker_has_phase = error_text(
        "a worker has a lifecycle a worker cannot have",
        "a worker has no [{name}]",
        "a worker is one function, run for a dispatch: the action it names has the " ++
            "[prefetch] and [handle] that record its run",
        "remove the [{name}], or give it to an action of its own that the worker " ++
            "names with `Named::action(action::<name>, id, data)`",
    ),
    .action_without_route = error_text(
        "an action that nothing calls",
        "`.{name}` has no [route] and no [render], and no worker names it",
        "an action is called by a page, a form or a link, which its [route] says, or by a " ++
            "worker, which names it",
        "for a page, write its `// [route]` and `// [render]`; for a worker, name it in the " ++
            "worker: `Named::action(action::{name}, ctx.id, data)`",
    ),
};
