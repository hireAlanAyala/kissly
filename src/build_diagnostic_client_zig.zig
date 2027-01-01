//! What the build says of a page in a Zig file where the words of the
//! `client_` and `asset` kinds (`build_diagnostic_client.zig`,
//! `build_diagnostic_assets.zig`) name what only TypeScript has: a
//! template literal and its `${}`, `value(...)`, `npx tsc`. A kind that is
//! not here says the same in both languages. Every kind a Zig file can
//! come to says nothing of TypeScript (the test in `client_zig_test.zig`).
//! A handle's and a worker's kinds whose help shows a call are here too:
//! a call is written otherwise in Zig.
//!
//! Working, not official: the one project whose pages in Zig are read is
//! the replay's (`adapter_scan.zig`).

const diagnostic = @import("build_diagnostic.zig");

const Text = diagnostic.Text;

fn error_text(title: []const u8, label: []const u8, why: []const u8, help: []const u8) Text {
    return .{ .title = title, .label = label, .why = why, .help = help, .related = "" };
}

/// Said after a help that shows a `{{ }}` (`diagnostic.diagnostic_write`):
/// the help shows it as a plain string holds it.
pub const braces_in_print = "; in the text of a print, every brace of these is written twice";

const server_value_help = "print it into a quoted `data-` attribute and read " ++
    "`this.dataset`";

const encoder_why = "HTML escaping leaves a space, `=` and letters as they are, so a " ++
    "visitor's text there becomes attributes or a tag of its own, a `data-k-` marker " ++
    "among them, and the build cannot know what the browser will read";

const compiled_once = "a piece is compiled once for every request and found in the page " ++
    "by its text; with a server value in it, its text changes per request and no " ++
    "compiled function has it";

const address_why = "the build gives each file of `assets/` an address that holds the " ++
    "digest of its bytes, and writes it where the page names the file by its whole path";

pub const texts = .{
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
    .client_literal_starts_in_tag = error_text(
        "a string starts inside a tag the build cannot see",
        "after a `>` and before any `<`",
        "a string that is not given to a print inside a page's text is read as starting " ++
            "in text; this one has a `>` before any `<`, so it starts inside a tag " ++
            "written before it, and the build cannot tell whether this is in text or in " ++
            "an attribute",
        "write the whole tag in one string; join pages between elements, not inside a tag",
    ),
    .client_literal_ends_in_tag = error_text(
        "a string ends inside a tag",
        "ends {name}",
        "what is written after it is read by the browser inside the tag, where HTML " ++
            "escaping leaves a space, `=` and letters as they are: a value there can add " ++
            "attributes of its own, a `data-k-` marker among them",
        "end the string after the tag's `>` and write the tag whole; print a server " ++
            "value into a quoted attribute, `title=\"{s}\"`",
    ),
    .client_literal_ends_open = error_text(
        "a string ends inside a value or an element it leaves open",
        "ends {name}",
        "the build reads every string that is not given to a print inside a page's text " ++
            "as starting in text; what is written after this one is read by the browser " ++
            "where this one ends, so a server value there lands where the build did not " ++
            "check it: past the value's quote, or as markup where the build reads text",
        "write the value, the element or the svg whole in one string, and print the " ++
            "server's value into it with `{s}`",
    ),
    .client_text_lt_starts_tag = error_text(
        "a `<` in a string the build cannot tell is not part of a page",
        "{name}",
        "the build reads every string as a piece of a page unless the code shows it is " ++
            "not (given to `std.mem.eql`, `std.mem.indexOf` or another function of " ++
            "`std.mem` that compares or searches, or to a log): written before more text, " ++
            "a `<` here is the start of a tag to the browser, and the letters, spaces and " ++
            "`=` after it, a server value's among them, which HTML escaping leaves as " ++
            "they are, are its name and attributes",
        "if it is text on the page, write `&lt;` (`a &lt; b`); if it is data, compare or " ++
            "search with it where you write it (`std.mem.eql(u8, sign, \"<\")`), however " ++
            "the character is written (`\"\\x3c\"` is the same `<`); a server value " ++
            "never goes right after a `<`: put it in text or a quoted attribute",
    ),
    .client_nested_literal_changes_context = error_text(
        "a string printed into another leaves that one in another state",
        "ends {name}",
        "the outer text goes on after its placeholder as if this string ended where it " ++
            "began, so the build would read the rest of the page wrong",
        "close in this string what it opens (a quote, a tag, a comment), or move the " ++
            "whole element into it",
    ),
    .client_hole_in_script_attribute = error_text(
        "a server value in an attribute of a `<script>`",
        "a server value here",
        "a script's type and address decide what runs; the build reads them, so they " ++
            "are written in the string",
        "write the attribute without a placeholder",
    ),
    .client_hole_in_plain_script = error_text(
        "a server value in a script that is not a signals script",
        "a server value here",
        "a script's text is code, or data its reader parses, and HTML escaping makes " ++
            "a value safe in neither: in a plain script the value runs as code, and in a data " ++
            "script (`application/json`) a quote in it ends the string",
        "print it into a quoted `data-` attribute, which the code reads",
    ),
    .client_hole_unquoted = error_text(
        "a server value in an unquoted attribute value",
        "not in quotes",
        encoder_why,
        "quote the value: `name=\"{s}\"`",
    ),
    .client_hole_in_tag = error_text(
        "a server value inside a tag",
        "a server value {name}",
        encoder_why,
        "write the tag and its attributes in the string and put the value in a quoted " ++
            "attribute; to choose attributes, choose between whole strings at the print: " ++
            "`.{if (hidden) \" hidden\" else \"\"}`",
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
        "the build compiles a signals script from one string; the rest is written by " ++
            "another, so the build cannot take the script out of the page",
        "open and close the script in one string; join the page around it, not through it",
    ),
    .client_attribute_duplicate = error_text(
        "an attribute twice on one tag",
        "`{name}` again",
        "the browser keeps the first and drops the rest; the build would mark both. " ++
            "Across strings too: an attribute printed into a tag is on that tag",
        "write `{name}` once; choose between two values inside the one attribute, or " ++
            "between two strings for one placeholder",
    ),
    .client_hole_in_handler = error_text(
        "a server value inside a handler",
        "in `{name}`",
        compiled_once ++ ". In a print a `{` of the client code's own opens such a value",
        server_value_help ++ "; the client code's own braces are written twice in a " ++
            "print. Use `{name}` with fixed text",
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
        compiled_once ++ ". In a print a `{` of the client code's own opens such a value",
        server_value_help ++ "; the client code's own braces are written twice in a print",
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
            "their own with no tag in it, which the build leaves as it is, and print it " ++
            "into the markup (`const merge = \"{{first_name}}\"`)",
    ),
    .client_sig_not_a_value = error_text(
        "a signal's first value is neither a literal nor the server's",
        "`{name}` is worked out",
        "a first value travels in the page as data and no code is run to make it; a " ++
            "signal holds a boolean, a number or a string",
        "write a literal, or the server's value in a print, `sig {name} = {s};`, and work " ++
            "the rest out in a function",
    ),
    .client_literals_too_deep = error_text(
        "strings nest too deep",
        "too deep",
        "the build reads strings printed into one another, call in call, to a bounded depth",
        "build the inner part in a function of its own",
    ),
    .client_file_not_parsed = error_text(
        "the build cannot read this file",
        "not read as Zig from here",
        "a syntax error stops the build at the first place that makes no sense, which may " ++
            "be a little after the mistake",
        "look here and just above for a `;`, `)`, `}` or quote that is missing or too " ++
            "many; `zig ast-check` on the file says more",
    ),
    .client_literals_unreadable = error_text(
        "the build cannot read this string",
        "this string",
        "it has an escape the language refuses (`\\u{110000}`, `\\x4`), so its value " ++
            "is not known to the build",
        "fix the escape; `zig ast-check` on the file says what is wrong with it",
    ),
    .client_render_returns_value = error_text(
        "a [render] returns a value",
        "returned, never sent",
        "a render writes its answer on its parameter `page` and returns nothing: the " ++
            "browser applies what it wrote, in the order written, and what it returns " ++
            "would be lost",
        "write it on the page: `page.html(markup, .{})` for markup, `page.sig(.{ ... })` " ++
            "for signals, `page.run(code, .{ ... })` for code",
    ),
    .client_js_code_not_literal = error_text(
        "the code of `page.run(code, values)` is not written out",
        "not fixed text",
        "the build compiles the code of every `page.run` a render writes; a server " ++
            "value goes in `values`",
        "write the code as one string: `page.run(\"location.assign(url)\", .{ .url = url })`",
    ),
    .client_js_values_not_object = error_text(
        "the values of `page.run(code, values)` are not written in place",
        "not `.{ .name = ... }`",
        "the build compiles the code with the names of the values as its parameters",
        "write the values in place, each with its name: `.{ .url = next }`",
    ),
    .client_string_cut = error_text(
        "a `\\n` cuts a string of the page's script in two",
        "a line break in the browser's string",
        "the browser runs what the string's text holds: Zig turned `\\n` into a line break " ++
            "first, and a string in quotes cannot hold one",
        "write the page in `\\\\` lines, where `\\n` reaches the browser as it is written, " ++
            "or `\\\\n` here",
    ),
    .client_import_leaves_project = error_text(
        "an import of a file that is not the project's own",
        "{name}",
        "the build reads every file the actions import, and their program is compiled from " ++
            "a copy, under `framework/run/`, of exactly the files it read; a file outside " ++
            "the project's directory, in `node_modules/` or in `framework/` is not one of " ++
            "them, and the copy would not compile",
        "keep the file inside the project's directory",
    ),
    .client_import_alias = error_text(
        "an import the build cannot follow",
        "{name}",
        "the build follows each import to the file and reads it, so that every page's code " ++
            "is code it checked, and compiles a copy of the project: a path from the file " ++
            "system's root names a file outside it",
        "import the project's own file by its path from this one, " ++
            "`@import(\"layout.zig\")`",
    ),
    .client_import_not_found = error_text(
        "an import of a file that is not there",
        "no file `{name}`",
        "an `@import` of a name that ends in `.zig` is a path from the folder of the file " ++
            "it is written in, and it is tried as it is written",
        "check the path against the file's name",
    ),
    .client_import_no_grammar = error_text(
        "an import of a file the build does not read",
        "`{name}`",
        "the build reads `.zig` files and compiles a copy of what it read; text from any " ++
            "other file would reach a page unchecked",
        "write what it holds as a `pub const` of a `.zig` file, or read it from the database",
    ),
    .asset_path_built = error_text(
        "a path under /assets/ put together when the page is made",
        "`{name}` is a path only once its parts are joined",
        address_why ++ "; a path with a value printed into it or beside it, or a string " ++
            "that is a part of one, names no file the build can find, and the server " ++
            "serves nothing at the plain path it becomes",
        "write each file's path whole, as a string of its own, and choose among the " ++
            "strings: `if (dark) \"/assets/dark.css\" else \"/assets/light.css\"`; a " ++
            "string that is a whole path is rewritten wherever it is used",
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
};
