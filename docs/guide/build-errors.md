# What the build says when it refuses a project

<!-- Written by `./zig/zig build build-errors` from
src/build_diagnostic.zig and src/build_diagnostic_examples.zig. Do
not edit: change the words there, and build this page again. -->

`kissly build` reads every handler before it compiles anything. When
a handler breaks one of the framework's rules, the build stops and says
so, once for each mistake, sorted by file and place:

- `error[kind]: title`: what is wrong. The kind is the rule's name,
  the heading of its section below.
- `--> path:line:column`: where, as an editor opens it. The column
  counts characters.
- The line, the line above it, and a caret under the exact text, with
  what is wrong with it. A second `-->` block, when there is one, is
  the other place the rule involves (where a phase was first written,
  the return of a status a render does not show).
- `= in:` the annotation the mistake is under.
- `= why:` why the rule exists.
- `= help:` what to write instead.

The last line says how many errors there are, in how many files. The
build shows the first 64 and counts the rest. Every kind is an error:
the build has no warnings.

## The browser's JavaScript: what the build catches and what it does not

All of a project's client code (signals scripts, handlers, `{{ }}` and
the code of `js`) is compiled into one JavaScript module. A browser
refuses a module with an error of syntax in it as a whole: then no code
of any page runs. So every build gives the whole module to node's
parser, which is a browser's, and what it refuses is a build error at
the handler, the `{{ }}`, the signals script or the `js` it is in, in
the parser's own words (`client_code_refused_by_browser`): a name
declared twice in one scope, `await` outside an async function, `yield`
outside a generator, a regular expression that does not compile, what
strict mode refuses (`delete` of a bare name, an octal literal, a
reserved name as a variable).

The build does not catch what fails while the code runs: a name that
is not defined, a call of what is not a function, a property of `null`
or `undefined`, an error thrown, a loop that does not end. Those fail
in the browser one handler or `{{ }}` at a time, and the console shows
them; a handler is an async function, so its error is an unhandled
rejection.

## TypeScript: the build does not check types

The build reads the handlers for the framework's own rules. It does not
check types, so a name that is defined nowhere, a method that does not
exist or a field spelt wrong builds, and throws when the action runs:
`kissly check` and the page then show it at its line. The TypeScript
compiler, which a new project has, finds those before: `npx tsc --noEmit`.

Each section below is one kind, with an example as the build prints it.

## `annotation_without_function`

an annotation has no function under it.

```
error[annotation_without_function]: an annotation has no function under it
 --> src/orders.ts:1:4
  |
1 | // [render] .get_order
  |    ^^^^^^^^^^^^^^^^^^^ nothing under it to bind
  |
  = in: [render] .get_order
  = why: the build checks and imports the function an annotation is written above
  = help: write an exported function on the first line under the annotation and its directives: `export function name(` or `export const name = (`
In a Zig file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
In a Rust file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
```

## `annotation_inside_function`

an annotation is inside another annotation's function.

```
error[annotation_inside_function]: an annotation is inside another annotation's function
 --> src/orders.ts:3:6
  |
2 | export function handle(ctx: HandleContext) {
3 |   // [render] .place_order
  |      ^^^^^^^^^^^^^^^^^^^^^ inside the function `handle`
 --> src/orders.ts:1:4
  |
1 | // [handle] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ that function begins here
  |
  = in: [render] .place_order
  = why: an annotation binds the function at the top level of its file under it, so one inside a function binds nothing
  = help: move the annotation and its function out, above a function of their own at the top level of the file
```

## `comment_under_annotation`

a comment under an annotation reads as a directive and is none of this annotation's.

```
error[comment_under_annotation]: a comment under an annotation reads as a directive and is none of this annotation's
 --> src/orders.ts:2:1
  |
1 | // [worker] .charge_payment
2 | // tiemout 30s
  | ^^^^^^^^^^^^^^ not a directive of this annotation
  |
  = in: [worker] .charge_payment
  = why: a directive that is mistyped, or under an annotation that does not take it, would be lost with no word of it
  = help: check its spelling and its place: `// match`, `// query`, `// live` (a [route]), `// timeout`, `// failed` (a [worker]), `// every` (a [cron]), `// @param` (a [prefetch]), each in a `//` comment; if it is a comment, begin it with another word
```

## `declaration_not_a_function`

the code under an annotation is not a function the build can name.

```
error[declaration_not_a_function]: the code under an annotation is not a function the build can name
 --> src/orders.ts:2:1
  |
1 | // [handle] .place_order
2 | export let handle = (ctx) => {
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not a named function
  |
  = in: [handle] .place_order
  = why: the build imports the function by the name on its first line
  = help: write an exported function on the first line under the annotation and its directives: `export function name(` or `export const name = (`
In a Zig file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
In a Rust file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`; an attribute, such as `#[allow(unused)]`, goes above the annotation
```

## `function_not_exported`

the function under an annotation is not exported.

```
error[function_not_exported]: the function under an annotation is not exported
 --> src/orders.ts:2:10
  |
1 | // [handle] .place_order
2 | function handle(ctx: HandleContext) {
  |          ^^^^^^ `handle` is not exported
  |
  = in: [handle] .place_order
  = why: the framework imports the function by its name from its file
  = help: export it: `export function handle(`
In a Zig file the help is: write `pub fn handle(`
In a Rust file the help is: write `pub fn handle(`
```

## `function_type_parameters`

the function under an annotation takes type parameters.

```
error[function_type_parameters]: the function under an annotation takes type parameters
 --> src/orders.ts:2:17
  |
1 | // [handle] .place_order
2 | export function handle<T extends () => string>(ctx: T) {
  |                 ^^^^^^ `handle` takes type parameters
  |
  = in: [handle] .place_order
  = why: the build finds a function's parameters at the first `(` after its name, and these type parameters hold one or do not end
  = help: give the type that holds the `(` a name of its own above, or remove the type parameters: `export function handle(ctx: HandleContext)`
```

## `function_without_body`

the declaration under an annotation has no body.

```
error[function_without_body]: the declaration under an annotation has no body
 --> src/orders.ts:2:17
  |
1 | // [handle] .place_order
2 | export function handle(ctx: Ctx): string;
  |                 ^^^^^^ `handle` has no body here
  |
  = in: [handle] .place_order
  = why: the build checks a phase's body, so it binds the declaration that has one, not an overload signature
  = help: write the annotation above the declaration of `handle` that has the body
In a Zig file the help is: write its body, `pub fn handle(...) ... {`, under the annotation
In a Rust file the help is: write its body under the annotation, in `{` and `}` after `pub fn handle(...)`
```

## `constant_not_a_function`

the constant under an annotation is not a function written there.

```
error[constant_not_a_function]: the constant under an annotation is not a function written there
 --> src/orders.ts:2:14
  |
1 | // [handle] .place_order
2 | export const handle = wrap(save);
  |              ^^^^^^ `handle` is not a function written here
  |
  = in: [handle] .place_order
  = why: the build checks the function's body, so the body must be in the declaration
  = help: write it as a function: `export function handle(...) { ... }` or `export const handle = (...) => { ... };`
In a Zig file the help is: move `handle` above the annotation, so that the `pub fn` comes first
In a Rust file the help is: move `handle` above the annotation, so that the `pub fn` comes first
```

## `arrow_without_semicolon`

an arrow function under an annotation does not end with `;`.

```
error[arrow_without_semicolon]: an arrow function under an annotation does not end with `;`
 --> src/orders.ts:2:14
  |
1 | // [render] .get_order
2 | export const render = (ctx, page) => page.html(view(ctx), {})
  |              ^^^^^^ `render` has no `;` at its end
  |
  = in: [render] .get_order
  = why: an arrow's expression body ends at its `;`, and without one the build cannot tell where the function stops
  = help: end the arrow function with `;` after its body: `export const render = (...) => ...;`
```

## `arrow_returns_function`

an arrow function under an annotation returns a function.

```
error[arrow_returns_function]: an arrow function under an annotation returns a function
 --> src/orders.ts:2:14
  |
1 | // [render] .get_order
2 | export const render = (a) => (b) => a;
  |              ^^^^^^ `render` returns an arrow function
  |
  = in: [render] .get_order
  = why: the build reads the body of the function it binds, and an arrow that returns an arrow has two
  = help: write it as a function declaration: `export function render(ctx) { ... }`
```

## `return_type_in_braces`

the function under an annotation writes its return type in braces.

```
error[return_type_in_braces]: the function under an annotation writes its return type in braces
 --> handlers/orders.zig:2:8
  |
1 | // [route] .get_order
2 | pub fn route(ctx: Context) error{Bad}!void {
  |        ^^^^^ `route` returns a type written in braces
  |
  = in: [route] .get_order
  = why: the build finds the body as the first brace after the parameters, so a type in braces there reads as the body
  = help: name the type in a constant and return that: `const Result = error{Bad};` then `pub fn route(...) Result!void {`
```

## `phase_repeated`

a phase of an action is written twice.

```
error[phase_repeated]: a phase of an action is written twice
 --> src/orders.ts:4:4
  |
3 |
4 | // [handle] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ a second [handle]
 --> src/orders.ts:1:4
  |
1 | // [handle] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ first written here
  |
  = in: [handle] .place_order
  = why: each phase of an action runs one function, and of two the build could not say which runs
  = help: remove one of the two, or give one of them the name of another action
```

## `action_in_two_languages`

an action's phases are written in two languages.

```
error[action_in_two_languages]: an action's phases are written in two languages
 --> handlers/orders.zig:1:4
  |
1 | // [render] .get_order
  |    ^^^^^^^^^^^^^^^^^^^ written in Zig
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ another phase is written here, in the other language
  |
  = in: [render] .get_order
  = why: an action runs in one place, the server for Zig or the sidecar for TypeScript, from its route to its render
  = help: write every phase of the action in one language
In a Rust file the help is: write every lifecycle of the action in one language
```

## `zig_beside_typescript`

a project's actions are written in Zig and in TypeScript.

```
error[zig_beside_typescript]: a project's actions are written in Zig and in TypeScript
 --> handlers/orders.zig:1:4
  |
1 | // [route] .get_stock
  |    ^^^^^^^^^^^^^^^^^^ written in Zig
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ an action is written here, in TypeScript
  |
  = in: [route] .get_stock
  = why: Zig actions run in a program of their own beside the server, and a project has one such program: two are not started yet
  = help: write the project's actions in one language
```

## `plugin_action_name`

an action of a plugin does not begin with the plugin's name.

```
error[plugin_action_name]: an action of a plugin does not begin with the plugin's name
 --> plugins/login/ask.zig:1:4
  |
1 | // [route] .ask
  |    ^^^^^^^^^^^^ does not begin with `login_`
  |
  = in: [route] .ask
  = why: the names of a plugin's actions begin with its folder's, so that a plugin copied in takes no name of yours, or of another plugin
  = help: begin the name with `login_`, here and wherever the action is called; an action that is no part of the plugin goes in src/
```

## `plugin_folder_name`

the folder of a plugin has a name that no action can begin with.

```
error[plugin_folder_name]: the folder of a plugin has a name that no action can begin with
 --> plugins/sign-in/ask.zig:1:4
  |
1 | // [route] .sign_in_ask
  |    ^^^^^^^^^^^^^^^^^^^^ in the folder `sign-in`
  |
  = in: [route] .sign_in_ask
  = why: the names of a plugin's actions begin with its folder's, and an action's name is small letters, digits and `_`, with no digit first
  = help: rename the folder, as `sign_in` for `sign-in`
```

## `plugin_apart`

an action is in plugins/ itself, and in no plugin.

```
error[plugin_apart]: an action is in plugins/ itself, and in no plugin
 --> plugins/ask.zig:1:4
  |
1 | // [route] .login_ask
  |    ^^^^^^^^^^^^^^^^^^ of no plugin
  |
  = in: [route] .login_ask
  = why: each plugin is a folder in plugins/, which the names of its actions begin with
  = help: move the file into its plugin's folder, as plugins/login/ask.zig; an action of your own goes in src/
```

## `prefetch_struct_unread`

a Zig [prefetch] returns no struct that the build can read.

```
error[prefetch_struct_unread]: a Zig [prefetch] returns no struct that the build can read
 --> handlers/orders.zig:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ its return type names no `pub const ... = struct { ... };` of this file
  |
  = in: [prefetch] .get_order
  = why: the fields of that struct are the names of the prefetch's reads, and the build writes them down for the server, which names a CALL's rows by them
  = help: declare the struct in the action's file, public, with a field for each read
In a Rust file the help is: declare the struct in the action's file, with a named field for each read: `pub struct Prefetched { order: Option<Row> }`
```

## `prefetch_field_unread`

a field of a Zig [prefetch]'s struct is no read.

```
error[prefetch_field_unread]: a field of a Zig [prefetch]'s struct is no read
 --> handlers/orders.zig:2:56
  |
1 | // [prefetch] .get_order
2 | pub const Prefetch = struct { order: ?OrderRow, total: u32 };
  |                                                        ^^^ no read gives `total` this type
  |
  = in: [prefetch] .get_order
  = why: each field of that struct is filled by a read of its own: one row, or a list of them that no phase can write on
  = help: write `?Row` for one row, or `[]const Row` for a list, `Row` a struct with a field for each column; a value that is no row belongs in the route's data
In a Rust file the help is: write `Option<Row>` for one row, or `Vec<Row>` for a list, `Row` a struct with a field for each column; a value that is no row belongs in the route's data
```

## `zig_handle_left_out`

a Zig action leaves its [handle] out.

```
error[zig_handle_left_out]: a Zig action leaves its [handle] out
 --> handlers/orders.zig:1:4
  |
1 | // [handle] .get_order
  |    ^^^^^^^^^^^^^^^^^^^ no function says what this action answers
  |
  = in: [handle] .get_order
  = why: every phase says what happens next, and Kissly makes it happen; saying nothing is illegal
  = help: a [handle] that decides nothing says so: `pub fn handle(_: Context, _: *t.Db) t.HandleResult { return .{ .status = .ok }; }`
In a Rust file the help is: a [handle] that decides nothing says so: `pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status { Status::Ok }`
```

## `action_name_uppercase`

an action's name has an uppercase letter.

```
error[action_name_uppercase]: an action's name has an uppercase letter
 --> src/orders.ts:1:4
  |
1 | // [route] .PlaceOrder
  |    ^^^^^^^^^^^^^^^^^^^ `PlaceOrder` has an uppercase letter
  |
  = in: [route] .PlaceOrder
  = why: an action's name is the same in every language and file the build writes, which take lowercase letters, digits and `_`
  = help: rename the action in every annotation that names it, in snake_case: `.place_order`
```

## `action_name_starts_with_digit`

an action's name begins with a digit.

```
error[action_name_starts_with_digit]: an action's name begins with a digit
 --> src/orders.ts:1:4
  |
1 | // [route] .1st_order
  |    ^^^^^^^^^^^^^^^^^^ `1st_order` begins with a digit
  |
  = in: [route] .1st_order
  = why: an action's name is an identifier in every language the build writes, and an identifier does not begin with a digit
  = help: rename the action in every annotation that names it, beginning with a letter: `.first_order`
```

## `action_name_too_long`

an action's name is longer than 255 characters.

```
error[action_name_too_long]: an action's name is longer than 255 characters
 --> src/orders.ts:1:4
  |
1 | // [route] .place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_plac...
  |    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_or...` is longer than 255 characters
  |
  = in: [route] .place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_order_place_o...
  = why: a server checks that its sidecar was built with the same actions by a checksum of their names, which holds each name's length in one byte
  = help: give the action a shorter name, in every annotation that names it
```

## `action_name_reserved`

an action has a name that is taken.

```
error[action_name_reserved]: an action has a name that is taken
 --> src/orders.ts:1:4
  |
1 | // [route] .__proto__
  |    ^^^^^^^^^^^^^^^^^^ `__proto__` is not free
  |
  = in: [route] .__proto__
  = why: the names of a project's actions are kept in an object in JavaScript, where `__proto__` is the object's prototype, and in an enum in Zig, where `from_string`, `is_worker` and `is_mutation` are what the server asks of an action; a project is held to both, whichever language it is in
  = help: give the action another name in every annotation that names it
```

## `actions_too_many`

a project has more than 1000 actions.

```
error[actions_too_many]: a project has more than 1000 actions
 --> src/orders.ts:1:4
  |
1 | // [route] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^ there is no room for `place_order`
  |
  = in: [route] .place_order
  = why: every action has a number of its own in `operations.json`, kept for good because saved work names it, so an action that was deleted or renamed counts too; the server matches a request against every route, and is compiled with all of them
  = help: let one action serve several cases, told apart by what the request holds, or move a part of the project to a server of its own
```

## `rust_beside_language`

a project's actions are written in Rust and in another language.

```
error[rust_beside_language]: a project's actions are written in Rust and in another language
 --> src/orders.rs:1:4
  |
1 | // [route] .get_stock
  |    ^^^^^^^^^^^^^^^^^^ written in Rust
 --> src/list.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ an action is written here, in the other language
  |
  = in: [route] .get_stock
  = why: Rust actions run in a program of their own beside the server, and a project has one such program: two are not started yet
  = help: write the project's actions in one language
```

## `rust_file_name`

a file's name cannot be the name of a Rust module.

```
error[rust_file_name]: a file's name cannot be the name of a Rust module
 --> src/charge-card.rs:1:1
  |
1 | use kissly::prelude::*;
  | ^^^^^^^^^^^^^^^^^^^^^^^ its module would be `charge-card`
  |
  = why: each file is a module of one program, by the file's name: a word in small letters, digits and `_`, no word of Rust's own, and not one that is taken at the top of that program (`main`, `std`, the SDK's, a folder's beside it, and `worker` and `action` in a project that has workers)
  = help: rename the file or its folder, as `charge_card.rs` for `charge-card.rs`
```

## `rust_lifecycles_apart`

an action's lifecycles are in two files.

```
error[rust_lifecycles_apart]: an action's lifecycles are in two files
 --> src/order_page.rs:1:4
  |
1 | // [render] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ not in the file of its [handle]
 --> src/orders.rs:1:4
  |
1 | // [handle] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ its [handle] is here
  |
  = in: [render] .place_order
  = why: the build reads an action whole in one file: its lifecycles, its statuses and the names of its reads; only its rows and its data may be another file's
  = help: move this lifecycle into the file of the action's [handle]
```

## `rust_context_unread`

a function does not name its context's types as the build reads them.

```
error[rust_context_unread]: a function does not name its context's types as the build reads them
 --> src/orders.rs:2:20
  |
1 | // [handle] .place_order
2 | pub fn handle(ctx: &Ctx, db: &mut WriteDb) -> Status {
  |                    ^^^^ takes no `ctx: &HandleCtx<Data, Prefetched>`
  |
  = in: [handle] .place_order
  = why: the build reads from that type what the action's data is, and what its prefetch gives, and writes their readers from it
  = help: write its first parameter so, `Data` the struct the route gives (`NoData` for none) and `Prefetched` the one the [prefetch] returns: `ctx: &HandleCtx<Data, Prefetched>`
```

## `rust_data_unread`

an action's data is no struct that the build can read.

```
error[rust_data_unread]: an action's data is no struct that the build can read
 --> src/orders.rs:2:31
  |
1 | // [handle] .place_order
2 | pub fn handle(ctx: &HandleCtx<(String, i64), Prefetched>, db: &mut WriteDb) -> Status {
  |                               ^^^^^^^^^^^^^ no struct with named fields that this file declares or brings in
  |
  = in: [handle] .place_order
  = why: the data crosses between the server and this program by its fields' names, which the build reads where the struct is declared
  = help: declare it in this file, `pub struct NewOrder { name: String }`, or bring in another file's, `use crate::orders::NewOrder;`, and so each struct its fields hold; an action with no data has `NoData`
```

## `rust_cron_data`

a cron's context names data.

```
error[rust_cron_data]: a cron's context names data
 --> src/orders.rs:5:31
  |
4 | // [handle] .send_reminders
5 | pub fn handle(ctx: &HandleCtx<Due, Prefetched>, db: &mut WriteDb) -> Status {
  |                               ^^^ a cron has no data
  |
  = in: [handle] .send_reminders
  = why: the server runs a cron at its interval: nobody asks for it, so nothing is given to it
  = help: write `NoData`: `ctx: &HandleCtx<NoData, Prefetched>`
```

## `rust_prefetched_other`

a [handle]'s context names another struct than its [prefetch] returns.

```
error[rust_prefetched_other]: a [handle]'s context names another struct than its [prefetch] returns
 --> src/orders.rs:6:41
  |
5 | // [handle] .place_order
6 | pub fn handle(ctx: &HandleCtx<NewOrder, Rows>, db: &mut WriteDb) -> Status {
  |                                         ^^^^ not what the [prefetch] returns
 --> src/orders.rs:1:4
  |
1 | // [prefetch] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^^^ the [prefetch]
  |
  = in: [handle] .place_order
  = why: what the [handle] is given in `ctx.prefetched` is what the [prefetch] returned
  = help: name the struct the [prefetch] returns: `ctx: &HandleCtx<Data, Prefetched>`
```

## `rust_status_unread`

a [handle] returns no statuses that the build can read.

```
error[rust_status_unread]: a [handle] returns no statuses that the build can read
 --> src/orders.rs:4:75
  |
3 | // [handle] .place_order
4 | pub fn handle(ctx: &HandleCtx<NewOrder, Prefetched>, db: &mut WriteDb) -> Status {
  |                                                                           ^^^^^^ not an enum of this file whose variants are names alone
  |
  = in: [handle] .place_order
  = why: the variants are the action's statuses, which the build and the server know by their names, so a variant holds no value
  = help: declare them in this file, `pub enum Status { Ok, SoldOut }`, and return it, or an `Outcome<Status>`; what the page shows, its render reads from `ctx.data` and `ctx.prefetched`
```

## `rust_prefetch_body`

a [prefetch] is written so that the build cannot read its reads.

```
error[rust_prefetch_body]: a [prefetch] is written so that the build cannot read its reads
 --> src/orders.rs:3:5
  |
2 | pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Prefetched {
3 |     orders_read(ctx, db)
  |     ^^^^^^^^^^^^^^^^^^^^ does not end with its struct, each field one read
  |
  = in: [prefetch] .place_order
  = why: the server makes an action's reads itself, and knows them by what is written: nothing is read or returned before the struct, and nothing is done to a read there
  = help: end with the struct written out, each field one `db.query("SELECT ... WHERE id = ?1", params![ctx.id])` or `db.query_all("SELECT ... LIMIT 50", params![])`: `Prefetched { order: db.query("SELECT ... WHERE id = ?1", params![ctx.id]) }`; what is worked out from the rows goes in the [handle] or the [render]
```

## `rust_row_unread`

a read gives rows of no struct that the build can read.

```
error[rust_row_unread]: a read gives rows of no struct that the build can read
 --> src/orders.rs:3:32
  |
2 |
3 | pub struct Prefetched { order: Option<Row> }
  |                                ^^^^^^^^^^^ no struct with named fields that this file declares or brings in
  |
  = in: [prefetch] .place_order
  = why: a row is read into its struct by the names of its fields, which the build reads where the struct is declared
  = help: declare the row in this file, with a field for each column of the SELECT, `struct Row { id: Id, name: String }`, or bring in another file's, `use crate::list_items::ItemRow;`; a worker names it in the call: `db.query::<Row>("SELECT ... WHERE id = ?1", params![ctx.id])`
```

## `rust_parameters_unread`

a read's parameters are not written out in its call.

```
error[rust_parameters_unread]: a read's parameters are not written out in its call
 --> src/orders.rs:3:73
  |
2 | pub fn prefetch(ctx: &PrefetchCtx<NewOrder>, db: &mut PrefetchDb) -> Prefetched {
3 |     Prefetched { order: db.query("SELECT id FROM orders WHERE id = ?1", &given) }
  |                                                                         ^^^^^^ not a `params![..]`
  |
  = in: [prefetch] .place_order
  = why: the build counts them, and the server gives the ones it has itself
  = help: write them in the call: `db.query("SELECT ... WHERE id = ?1", params![ctx.id])`
```

## `rust_struct_use_form`

a struct of another file is not named as the build reads it.

```
error[rust_struct_use_form]: a struct of another file is not named as the build reads it
 --> src/orders.rs:1:5
  |
1 | use crate::list_items::ItemRow as Row;
  |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `as` gives it another name
 --> src/orders.rs:3:39
  |
2 |
3 | pub struct Prefetched { order: Option<Row> }
  |                                       ^^^ the build reads this type here
  |
  = in: [prefetch] .place_order
  = why: a row's struct and the data's are read in the file that declares them, which the build finds by one written form: a `use` from `crate` that keeps the struct's own name
  = help: bring it in at the top of this file, alone or in braces, `use crate::list_items::ItemRow;`, and write its name alone where the type is used
```

## `rust_struct_use_unread`

a `use` brings in no struct that the build can read.

```
error[rust_struct_use_unread]: a `use` brings in no struct that the build can read
 --> src/orders.rs:1:5
  |
1 | use crate::list_items::ItemRow;
  |     ^^^^^^^^^^^^^^^^^^^^^^^^^^ there is no `src/list_items.rs`
 --> src/orders.rs:3:39
  |
2 |
3 | pub struct Prefetched { order: Option<ItemRow> }
  |                                       ^^^^^^^ the build reads this type here
  |
  = in: [prefetch] .place_order
  = why: a row's struct and the data's are read by their fields' names, in the file that declares them
  = help: name the file that declares it, `src/list_items.rs` for `use crate::list_items::ItemRow;`, where it has named fields: `pub struct ItemRow { pub id: Id, pub name: String }`
```

## `match_without_route`

a `// match` is not under a [route].

```
error[match_without_route]: a `// match` is not under a [route]
 --> src/orders.ts:3:1
  |
2 |
3 | // match GET /orders/:id
  | ^^^^^^^^^^^^^^^^^^^^^^^^ no [route] above it
  |
  = why: a match says which requests a route takes, so it is written in the route's block
  = help: write it under its route's annotation: `// [route] .get_order` then `// match GET /orders/:id`
```

## `match_malformed`

a `// match` is not written as the build reads it.

```
error[match_malformed]: a `// match` is not written as the build reads it
 --> src/orders.ts:2:1
  |
1 | // [route] .get_order
2 | // match /orders/:id
  | ^^^^^^^^^^^^^^^^^^^^ not a method and a path
  |
  = in: [route] .get_order
  = why: the server matches a request by its method and its path, both written out
  = help: write a method and a path that begins with `/`: `// match GET /orders/:id`
```

## `match_repeated`

a [route] has a second `// match`.

```
error[match_repeated]: a [route] has a second `// match`
 --> src/orders.ts:3:1
  |
2 | // match GET /orders/:id
3 | // match GET /order/:id
  | ^^^^^^^^^^^^^^^^^^^^^^^ a second match
  |
  = in: [route] .get_order
  = why: a route has one method and one path; two routes that share a path are two actions
  = help: keep one `// match`, and write the other as a route of its own action
```

## `route_pattern_trailing_slash`

a route's path ends with `/`.

```
error[route_pattern_trailing_slash]: a route's path ends with `/`
 --> src/orders.ts:2:14
  |
1 | // [route] .get_order
2 | // match GET /orders/
  |              ^^^^^^^^ ends with `/`
  |
  = in: [route] .get_order
  = why: the server ignores a trailing `/` in a route's path, so this route would match `/orders` and never `/orders/` as written
  = help: remove the trailing slash: `// match GET /orders`
```

## `route_pattern_empty_segment`

a route's path has an empty segment, `//`.

```
error[route_pattern_empty_segment]: a route's path has an empty segment, `//`
 --> src/orders.ts:2:14
  |
1 | // [route] .get_order
2 | // match GET /orders//items
  |              ^^^^^^^^^^^^^^ an empty segment
  |
  = in: [route] .get_order
  = why: a path is matched segment by segment, and an empty one matches only a request whose path has `//`, which links and forms do not make
  = help: write one `/` between segments: `// match GET /orders/:id`
```

## `route_pattern_reserved`

a route's path is one of the server's own files'.

```
error[route_pattern_reserved]: a route's path is one of the server's own files'
 --> src/orders.ts:2:14
  |
1 | // [route] .get_order
2 | // match GET /assets/:name
  |              ^^^^^^^^^^^^^ under `/assets/`, or beginning `/engine-`
  |
  = in: [route] .get_order
  = why: the server answers every request under `/assets/` and every path that begins `/engine-` from the files compiled into it, before it matches any route: this route would never be reached
  = help: give the route another path: `// match GET /files/:name`
```

## `route_parameter_name_empty`

a route's path has a `:` with no name after it.

```
error[route_parameter_name_empty]: a route's path has a `:` with no name after it
 --> src/orders.ts:2:14
  |
1 | // [route] .get_order
2 | // match GET /orders/:
  |              ^^^^^^^^^ a parameter with no name
  |
  = in: [route] .get_order
  = why: a parameter is read by its name (`req.params.id`)
  = help: name the parameter after its `:`: `// match GET /orders/:id`
```

## `route_parameter_name_invalid`

a route parameter's name has a character that is not a letter, a digit or `_`.

```
error[route_parameter_name_invalid]: a route parameter's name has a character that is not a letter, a digit or `_`
 --> src/orders.ts:2:14
  |
1 | // [route] .get_order
2 | // match GET /orders/:order-id
  |              ^^^^^^^^^^^^^^^^^ not a parameter name
  |
  = in: [route] .get_order
  = why: a parameter is read by its name (`req.params.order_id`), which is an identifier
  = help: a parameter is a whole part of the path, from `/` to `/`, in letters, digits and `_`: `// match GET /orders/:order_id`
```

## `route_shared`

two actions match the same method and path.

```
error[route_shared]: two actions match the same method and path
 --> src/search.ts:2:1
  |
1 | // [route] .search_orders
2 | // match GET /orders
  | ^^^^^^^^^^^^^^^^^^^^ matched by `.list_orders` too
 --> src/list.ts:2:1
  |
1 | // [route] .list_orders
2 | // match GET /orders
  | ^^^^^^^^^^^^^^^^^^^^ the other route
  |
  = in: [route] .search_orders
  = why: a method and a path are one action: which of two a request is for would be decided by the order their routes are tried in
  = help: make them one action whose [route] reads the difference (a query parameter or the body), or give one of them another path
```

## `route_ambiguous`

two actions' paths match one address, and neither is the closer.

```
error[route_ambiguous]: two actions' paths match one address, and neither is the closer
 --> src/yearly.ts:2:1
  |
1 | // [route] .yearly_report
2 | // match GET /reports/yearly/:page
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `/reports/yearly/print` is matched by `.print_report` too
 --> src/print.ts:2:1
  |
1 | // [route] .print_report
2 | // match GET /reports/:year/print
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ the other route
  |
  = in: [route] .yearly_report
  = why: where two paths match one address, the one with fixed text where the other has a parameter gets the request; here each has fixed text where the other has not
  = help: give one of them another path, or fixed text where the other has it: `/reports/yearly/:page` is closer than `/reports/:year/:page` everywhere
```

## `query_before_match`

a `// query` comes before its route's `// match`.

```
error[query_before_match]: a `// query` comes before its route's `// match`
 --> src/orders.ts:2:1
  |
1 | // [route] .search_orders
2 | // query q
  | ^^^^^^^^^^ no `// match` above it
  |
  = in: [route] .search_orders
  = why: a query parameter belongs to the path a match names, so it follows the match
  = help: move the line under the route's `// match`: `// match GET /products` then `// query q`
```

## `query_malformed`

a `// query` is not written as the build reads it.

```
error[query_malformed]: a `// query` is not written as the build reads it
 --> src/orders.ts:3:1
  |
2 | // match GET /orders
3 | // query q, sort
  | ^^^^^^^^^^^^^^^^ not one parameter name
  |
  = in: [route] .search_orders
  = why: the server reads a query parameter by its one name
  = help: write one name of letters, digits and `_`: `// query q`
```

## `query_too_many`

a route has more parameters than a route may.

```
error[query_too_many]: a route has more parameters than a route may
 --> src/orders.ts:5:1
  |
4 | // query c
5 | // query d
  | ^^^^^^^^^^ more than 4, with those of the path
  |
  = why: a request's path and query parameters are held in a fixed table of 4
  = help: read the rest from the request body, or split the route
```

## `route_pattern_too_long`

a route's path is longer than 256 characters.

```
error[route_pattern_too_long]: a route's path is longer than 256 characters
 --> src/orders.ts:2:15
  |
1 | // [route] .place_order
2 | // match POST /orders/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa...
  |               ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ longer than 256 characters
  |
  = in: [route] .place_order
  = why: a path is taken apart when the server is compiled, and read by people
  = help: shorten the path; what a request says beyond where it goes belongs in its query or its body
```

## `route_parameters_too_many`

a route's path has more than 4 parameters.

```
error[route_parameters_too_many]: a route's path has more than 4 parameters
 --> src/orders.ts:2:15
  |
1 | // [route] .move_item
2 | // match POST /:shop/:list/:id/:from/:to
  |               ^^^^^^^^^^^^^^^^^^^^^^^^^^ more than 4 parameters
  |
  = in: [route] .move_item
  = why: a request's path and query parameters are held in a fixed table of 4
  = help: identify the thing by fewer of them, or read the rest from the request body
```

## `param_malformed`

a `// @param` is not written as the build reads it.

```
error[param_malformed]: a `// @param` is not written as the build reads it
 --> src/orders.ts:2:1
  |
1 | // [prefetch] .place_order
2 | // @param items.product_id
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^ not `json_array field.subfield`
  |
  = in: [prefetch] .place_order
  = why: it tells the server which field of the request body a prefetch's query reads
  = help: write the array and the field of its items: `// @param json_array items.product_id`
```

## `live_repeated`

a [route] has a second `// live`.

```
error[live_repeated]: a [route] has a second `// live`
 --> src/orders.ts:4:1
  |
3 | // live
4 | // live
  | ^^^^^^^ a second `// live`
  |
  = in: [route] .order_page
  = why: a route is live or it is not
  = help: keep one `// live`
```

## `live_takes_nothing`

a `// live` has words after it.

```
error[live_takes_nothing]: a `// live` has words after it
 --> src/orders.ts:3:9
  |
2 | // match GET /orders/:id
3 | // live 5s
  |         ^^ nothing goes here
  |
  = in: [route] .order_page
  = why: `// live` is the word alone: the page is sent again whenever a table it read is written, with no interval to give
  = help: write `// live` alone on its line
```

## `live_route_is_cron`

a cron's [route] is live.

```
error[live_route_is_cron]: a cron's [route] is live
 --> src/orders.ts:1:4
  |
1 | // [route] .order_page
  |    ^^^^^^^^^^^^^^^^^^^ a cron has no page
  |
  = in: [route] .order_page
  = why: a cron runs on its schedule, with no request and no page to send again
  = help: remove `// live`, or make the page a read of its own: a [route] with `// match GET /path` and a [render]
```

## `live_route_is_worker`

a worker's [route] is live.

```
error[live_route_is_worker]: a worker's [route] is live
 --> src/orders.ts:1:4
  |
1 | // [route] .order_page
  |    ^^^^^^^^^^^^^^^^^^^ a worker has no page
  |
  = in: [route] .order_page
  = why: a worker runs for a dispatch, and has no page a browser holds open
  = help: remove `// live`, or make the page a read of its own: a [route] with `// match GET /path` and a [render]
```

## `live_route_without_match`

a live [route] has no `// match`.

```
error[live_route_without_match]: a live [route] has no `// match`
 --> src/orders.ts:1:4
  |
1 | // [route] .order_page
  |    ^^^^^^^^^^^^^^^^^^^ no `// match` in this route
  |
  = in: [route] .order_page
  = why: the server must know from its route table that the request is a GET
  = help: write the route's match: `// match GET /orders/:id`
```

## `live_route_not_get`

a live [route] does not match a GET.

```
error[live_route_not_get]: a live [route] does not match a GET
 --> src/orders.ts:1:4
  |
1 | // [route] .order_page
  |    ^^^^^^^^^^^^^^^^^^^ not a GET
  |
  = in: [route] .order_page
  = why: a stream is opened by a GET, and sent again as one
  = help: make the live page a read with `// match GET /path`, and keep the write a route of its own
```

## `live_route_without_render`

a live [route]'s action has no [render].

```
error[live_route_without_render]: a live [route]'s action has no [render]
 --> src/orders.ts:1:4
  |
1 | // [route] .order_page
  |    ^^^^^^^^^^^^^^^^^^^ nothing to send again
  |
  = in: [route] .order_page
  = why: what is sent again when a table changes is the page the [render] writes
  = help: write the action's `// [render]`
```

## `request_phase_missing`

a request is missing a phase.

```
error[request_phase_missing]: a request is missing a phase
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ this request has no [render]
  |
  = in: [route] .get_order
  = why: a request is routed, read, written and rendered: it has a [route], a [prefetch], a [handle] and a [render]
  = help: write the action's `// [render]` above an exported function that does it
In a Zig file the help is: write the action's `// [render]` above a `pub fn` that does it
In a Rust file the help is: write the action's `// [render]` above a `pub fn` that does it
```

## `worker_in_zig`

a [worker] is written in Zig.

```
error[worker_in_zig]: a [worker] is written in Zig
 --> handlers/orders.zig:1:4
  |
1 | // [worker] .charge_payment
  |    ^^^^^^^^^^^^^^^^^^^^^^^^ a worker in a Zig file
  |
  = in: [worker] .charge_payment
  = why: workers run in the TypeScript sidecar's worker processes; Zig workers are not built yet
  = help: write the worker in a `.ts` file
```

## `worker_has_phase`

a worker has a phase a worker cannot have.

```
error[worker_has_phase]: a worker has a phase a worker cannot have
 --> src/orders.ts:3:4
  |
2 |
3 | // [render] .charge_payment
  |    ^^^^^^^^^^^^^^^^^^^^^^^^ a worker has no [render]
  |
  = in: [render] .charge_payment
  = why: a worker is one function, run for a dispatch: the action it names has the [prefetch] and [handle] that record its run
  = help: remove the [render], or give it to an action of its own that the worker names with `action.<name>(id, data)`
In a Zig file the help is: remove the [render], or give it to an action of its own that the worker names with `t.action.<name>(id, data)`
In a Rust file the help is: remove the [render], or give it to an action of its own that the worker names: `Named::action(action::payment_done, ctx.id, data)`
```

## `cron_in_zig`

a [cron] is written in Zig.

```
error[cron_in_zig]: a [cron] is written in Zig
 --> handlers/orders.zig:1:4
  |
1 | // [cron] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^ a cron in a Zig file
  |
  = in: [cron] .purge_carts
  = why: a cron's [handle] runs in the TypeScript sidecar; Zig crons are not built yet
  = help: write the cron and its [prefetch] and [handle] in a `.ts` file
```

## `cron_has_phase`

a cron has a phase a cron cannot have.

```
error[cron_has_phase]: a cron has a phase a cron cannot have
 --> src/orders.ts:3:4
  |
2 |
3 | // [route] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^^ a cron has no [route]
  |
  = in: [route] .purge_carts
  = why: a cron runs on its schedule, with no request and no page: it has a [prefetch] and a [handle]
  = help: remove the [route]
```

## `cron_phase_missing`

a cron is missing a phase.

```
error[cron_phase_missing]: a cron is missing a phase
 --> src/orders.ts:1:4
  |
1 | // [cron] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^ this cron has no [handle]
  |
  = in: [cron] .purge_carts
  = why: a cron reads what is due in its [prefetch] and does it in its [handle]
  = help: write the cron's `// [handle]` in its file, under the `// [cron]` and its `// every`
```

## `cron_phase_in_other_file`

a cron's phase is not in the file of its [cron].

```
error[cron_phase_in_other_file]: a cron's phase is not in the file of its [cron]
 --> src/purge_handle.ts:1:4
  |
1 | // [handle] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^^^ not in the [cron]'s file
 --> src/purge.ts:1:4
  |
1 | // [cron] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^ the cron is declared here
  |
  = in: [handle] .purge_carts
  = why: a cron and its phases are written in one file, read as one
  = help: move this phase into the file of its `// [cron]`
```

## `cron_handle_without_function`

a cron's [handle] has no function under it.

```
error[cron_handle_without_function]: a cron's [handle] has no function under it
 --> src/orders.ts:3:4
  |
2 |
3 | // [handle] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^^^ no function under it
  |
  = in: [handle] .purge_carts
  = why: a cron's [handle] is what the cron does, so it cannot be left out
  = help: write an exported function on the first line under the annotation and its directives: `export function name(` or `export const name = (`
In a Zig file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
In a Rust file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
```

## `handle_left_out`

an action's [handle] has no function under it.

```
error[handle_left_out]: an action's [handle] has no function under it
 --> src/list_items.ts:3:4
  |
2 |
3 | // [handle] .list_items
  |    ^^^^^^^^^^^^^^^^^^^^ no function under it
  |
  = in: [handle] .list_items
  = why: every action writes its handle, so what it answers is read in its file: one with nothing to write answers "ok"
  = help: write it under the annotation: `export function handle(): string { return "ok"; }`
```

## `crons_too_many`

a project has more than 16 crons.

```
error[crons_too_many]: a project has more than 16 crons
 --> src/crons.ts:1:4
  |
1 | // [cron] .crons_seventeenth
  |    ^^^^^^^^^^^^^^^^^^^^^^^^^ cron 17 and on
  |
  = in: [cron] .crons_seventeenth
  = why: the server runs one cron at a time, and the last of 16 due together waits for the other 15
  = help: let one cron serve several kinds of work, each its own query for what is due
```

## `workers_too_many`

a project has more than 256 workers.

```
error[workers_too_many]: a project has more than 256 workers
 --> src/orders.ts:1:4
  |
1 | // [worker] .send_receipt
  |    ^^^^^^^^^^^^^^^^^^^^^^ worker 257 and on
  |
  = in: [worker] .send_receipt
  = why: the server keeps room for 16 dispatches of every worker from its start, and is compiled with a table of what each may name
  = help: let one worker serve several kinds of work, told apart by the body it is given
```

## `worker_name_too_long`

a worker's name is longer than 64 characters.

```
error[worker_name_too_long]: a worker's name is longer than 64 characters
 --> src/orders.ts:1:4
  |
1 | // [worker] .send_cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
  |    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ longer than 64 characters
  |
  = in: [worker] .send_cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
  = why: a handler's answer names the worker it dispatches, and its room for all of them is counted with this length
  = help: give the worker a shorter name, in every handler that dispatches it
```

## `worker_actions_too_many`

a worker names more than 32 actions.

```
error[worker_actions_too_many]: a worker names more than 32 actions
 --> src/orders.ts:3:10
  |
2 | export async function run(ctx, db) {
3 |   action.payment_disputed(ctx.id, {});
  |          ^^^^^^^^^^^^^^^^ `payment_disputed` is one past the limit
  |
  = in: [worker] .charge_payment
  = why: a run ends by naming one action, which is looked for in the list of those the worker may name
  = help: name one action for the outcomes it can record the same way, and tell them apart in its body
```

## `cron_prefetch_needs_request`

a cron's [prefetch] reads something only a request has.

```
error[cron_prefetch_needs_request]: a cron's [prefetch] reads something only a request has
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^^^^^ a cron has no id, no data, no visitor and no user
  |
  = in: [prefetch] .purge_carts
  = why: the server runs a cron at its interval: nobody asked for it, so `ctx.id`, `ctx.visitor` and `ctx.user` are null and `ctx.data` is empty
  = help: find the rows by what they hold, and by the time: `WHERE status = 'due' AND send_at <= ?1`, given `ctx.now`
```

## `submitted_has_render`

an action a worker submits has a [render].

```
error[submitted_has_render]: an action a worker submits has a [render]
 --> src/orders.ts:3:4
  |
2 |
3 | // [render] .payment_done
  |    ^^^^^^^^^^^^^^^^^^^^^^ nothing renders it
  |
  = in: [render] .payment_done
  = why: an action a worker submits has no address and no request, so it has no page
  = help: remove the [render]: it has a [prefetch] and a [handle]
```

## `submitted_phase_missing`

an action a worker submits is missing a phase.

```
error[submitted_phase_missing]: an action a worker submits is missing a phase
 --> src/orders.ts:1:4
  |
1 | // [handle] .payment_done
  |    ^^^^^^^^^^^^^^^^^^^^^^ no [prefetch], and a worker submits it
  |
  = in: [handle] .payment_done
  = why: the framework records a worker's run by running the action it names, which reads in its [prefetch] and writes in its [handle]
  = help: write the action's `// [prefetch]` above an exported function that does it
In a Zig file the help is: write the action's `// [prefetch]` above a `pub fn` that does it
In a Rust file the help is: write the action's `// [prefetch]` above a `pub fn` that does it
```

## `submitted_handle_without_function`

the [handle] of an action a worker submits has no function under it.

```
error[submitted_handle_without_function]: the [handle] of an action a worker submits has no function under it
 --> src/orders.ts:3:4
  |
2 |
3 | // [handle] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^^^ no function under it
  |
  = in: [handle] .purge_carts
  = why: the framework records a worker's run with what that [handle] writes
  = help: write an exported function on the first line under the annotation and its directives: `export function name(` or `export const name = (`
In a Zig file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
In a Rust file the help is: write the function on the first line under the annotation and its directives, with its `pub`: `pub fn name(`
```

## `worker_timeout_missing`

a [worker] has no `// timeout`.

```
error[worker_timeout_missing]: a [worker] has no `// timeout`
 --> src/orders.ts:1:4
  |
1 | // [worker] .charge_payment
  |    ^^^^^^^^^^^^^^^^^^^^^^^^ no timeout
  |
  = in: [worker] .charge_payment
  = why: a running worker holds one of the server's places for workers until it ends, so how long it may run is said, with no default
  = help: write its timeout on the line after the annotation, from 1s to 10m: `// timeout 30s`
```

## `worker_timeout_repeated`

a [worker] has a second `// timeout`.

```
error[worker_timeout_repeated]: a [worker] has a second `// timeout`
 --> src/orders.ts:3:1
  |
2 | // timeout 30s
3 | // timeout 1m
  | ^^^^^^^^^^^^^ a second timeout
  |
  = in: [worker] .charge_payment
  = why: a worker has one timeout, and of two the build could not say which holds
  = help: keep one `// timeout`
```

## `worker_timeout_not_a_duration`

a worker's timeout is not a duration.

```
error[worker_timeout_not_a_duration]: a worker's timeout is not a duration
 --> src/orders.ts:2:12
  |
1 | // [worker] .charge_payment
2 | // timeout 30
  |            ^^ not a number and a unit
  |
  = in: [worker] .charge_payment
  = why: a timeout is a whole number and its unit with no space, so that it reads one way
  = help: write a whole number and `s` or `m`, from 1s to 10m: `// timeout 30s`, `// timeout 2m`
```

## `worker_timeout_unit`

a worker's timeout has a unit that is not `s` or `m`.

```
error[worker_timeout_unit]: a worker's timeout has a unit that is not `s` or `m`
 --> src/orders.ts:2:12
  |
1 | // [worker] .charge_payment
2 | // timeout 1h
  |            ^^ not s (seconds) or m (minutes)
  |
  = in: [worker] .charge_payment
  = why: a timeout is from 1s to 10m, in seconds or minutes
  = help: write it in seconds or minutes: `// timeout 30s`, `// timeout 2m`
```

## `worker_timeout_zero`

a worker's timeout is zero.

```
error[worker_timeout_zero]: a worker's timeout is zero
 --> src/orders.ts:2:12
  |
1 | // [worker] .charge_payment
2 | // timeout 0s
  |            ^^ zero
  |
  = in: [worker] .charge_payment
  = why: a run with no time is ended before it starts
  = help: give it time, from 1s to 10m: `// timeout 30s`
```

## `worker_timeout_too_long`

a worker's timeout is over 10 minutes.

```
error[worker_timeout_too_long]: a worker's timeout is over 10 minutes
 --> src/orders.ts:2:12
  |
1 | // [worker] .charge_payment
2 | // timeout 20m
  |            ^^^ too long
  |
  = in: [worker] .charge_payment
  = why: a running worker holds one of its 16 places, and a process every worker of the project shares, for as long as it runs
  = help: split the job into workers that each name an action that dispatches the next, each from 1s to 10m
```

## `worker_failed_missing`

a [worker] does not say what runs when it fails.

```
error[worker_failed_missing]: a [worker] does not say what runs when it fails
 --> src/orders.ts:1:4
  |
1 | // [worker] .charge_payment
  |    ^^^^^^^^^^^^^^^^^^^^^^^^ no `// failed`
  |
  = in: [worker] .charge_payment
  = why: a run that throws or passes its timeout is recorded by an action, and the worker names which, with no default
  = help: name the action that records a failed run: `// failed .payment_failed`
```

## `worker_failed_repeated`

a [worker] has a second `// failed`.

```
error[worker_failed_repeated]: a [worker] has a second `// failed`
 --> src/orders.ts:3:1
  |
2 | // failed .payment_failed
3 | // failed .refund
  | ^^^^^^^^^^^^^^^^^ a second `// failed`
  |
  = in: [worker] .charge_payment
  = why: a worker has one action that runs when it fails
  = help: keep one `// failed .action`
```

## `worker_failed_names_nothing`

a worker's `// failed` names no action.

```
error[worker_failed_names_nothing]: a worker's `// failed` names no action
 --> src/orders.ts:2:11
  |
1 | // [worker] .charge_payment
2 | // failed payment_failed
  |           ^^^^^^^^^^^^^^ no action named
  |
  = in: [worker] .charge_payment
  = why: the framework submits the named action when a run of the worker fails
  = help: write the action's name with its dot: `// failed .payment_failed`
```

## `worker_failed_not_one_name`

a worker's `// failed` is not one action's name.

```
error[worker_failed_not_one_name]: a worker's `// failed` is not one action's name
 --> src/orders.ts:2:11
  |
1 | // [worker] .charge_payment
2 | // failed .payment_failed .refund
  |           ^^^^^^^^^^^^^^^^^^^^^^^ not one name
  |
  = in: [worker] .charge_payment
  = why: a worker has one action that runs when it fails
  = help: write one name with its dot and nothing after it: `// failed .payment_failed`
```

## `cron_every_missing`

a [cron] has no `// every`.

```
error[cron_every_missing]: a [cron] has no `// every`
 --> src/orders.ts:1:4
  |
1 | // [cron] .purge_carts
  |    ^^^^^^^^^^^^^^^^^^^ no interval
  |
  = in: [cron] .purge_carts
  = why: a cron runs on its interval, which has no default
  = help: write its interval on the line after the annotation, from 1s to 24h: `// every 1m`
```

## `cron_every_repeated`

a [cron] has a second `// every`.

```
error[cron_every_repeated]: a [cron] has a second `// every`
 --> src/orders.ts:3:1
  |
2 | // every 1h
3 | // every 2h
  | ^^^^^^^^^^^ a second `// every`
  |
  = in: [cron] .purge_carts
  = why: a cron has one interval, and of two the build could not say which holds
  = help: keep one `// every`
```

## `cron_every_not_a_duration`

a cron's interval is not a duration.

```
error[cron_every_not_a_duration]: a cron's interval is not a duration
 --> src/orders.ts:2:10
  |
1 | // [cron] .purge_carts
2 | // every 1 h
  |          ^^^ not a number and a unit
  |
  = in: [cron] .purge_carts
  = why: an interval is a whole number and its unit with no space, so that it reads one way
  = help: write a whole number and `s`, `m` or `h`, from 1s to 24h: `// every 30s`, `// every 5m`, `// every 1h`
```

## `cron_every_unit`

a cron's interval has a unit that is not `s`, `m` or `h`.

```
error[cron_every_unit]: a cron's interval has a unit that is not `s`, `m` or `h`
 --> src/orders.ts:2:10
  |
1 | // [cron] .purge_carts
2 | // every 2d
  |          ^^ not s (seconds), m (minutes) or h (hours)
  |
  = in: [cron] .purge_carts
  = why: an interval is from 1s to 24h, in seconds, minutes or hours
  = help: write it in seconds, minutes or hours: `// every 30s`, `// every 5m`, `// every 1h`
```

## `cron_every_zero`

a cron's interval is zero.

```
error[cron_every_zero]: a cron's interval is zero
 --> src/orders.ts:2:10
  |
1 | // [cron] .purge_carts
2 | // every 0m
  |          ^^ zero
  |
  = in: [cron] .purge_carts
  = why: a cron with no interval would run without pause
  = help: give it an interval, from 1s to 24h: `// every 1m`
```

## `cron_every_too_long`

a cron's interval is over 24 hours.

```
error[cron_every_too_long]: a cron's interval is over 24 hours
 --> src/orders.ts:2:10
  |
1 | // [cron] .purge_carts
2 | // every 48h
  |          ^^^ too long
  |
  = in: [cron] .purge_carts
  = why: the schedule is not kept across a restart, so a longer interval would promise a period the server does not keep
  = help: keep what is due at a time of day in a table with a time column, read by a cron that runs more often: `// every 1h`
```

## `render_status_missing`

a [render] does not show a status its [handle] returns.

```
error[render_status_missing]: a [render] does not show a status its [handle] returns
 --> src/orders.ts:6:4
  |
5 |
6 | // [render] .place_order
  |    ^^^^^^^^^^^^^^^^^^^^^ no branch for `sold_out`
 --> src/orders.ts:2:38
  |
1 | export function handle(ctx, db) {
2 |   if (!ctx.prefetched.stock) return "sold_out";
  |                                      ^^^^^^^^ returned here
  |
  = in: [render] .place_order
  = why: the build checks that every outcome of a handle has a branch, by the render's own tests of `ctx.status`; a copy of it, a `default` and another function's tests are not read
  = help: add a branch for it: `case "sold_out":` in a `switch (ctx.status)`, or `if (ctx.status === "sold_out")`
In a Zig file the help is: add a branch for it, `.sold_out => ...,` in a `switch (ctx.status)`
```

## `render_status_unreturned`

a [render] tests for a status its [handle] does not return.

```
error[render_status_unreturned]: a [render] tests for a status its [handle] does not return
  --> src/orders.ts:10:10
   |
 9 |   switch (ctx.status) {
10 |     case "soldout": page.html("Sold out", {}); return;
   |          ^^^^^^^^^ never the status here
  --> src/orders.ts:1:4
   |
 1 | // [handle] .place_order
   |    ^^^^^^^^^^^^^^^^^^^^^ the handle, which returns no such status
   |
   = in: [render] .place_order
   = why: a render is given only a status its handle returns (`ok` alone when no function is under the [handle]), so this test always comes out the same: a typo, or what is left of a status that is gone
   = help: write `sold_out`, which the handle returns, or remove the test
```

## `status_not_literal`

a [handle] returns a status the build cannot read.

```
error[status_not_literal]: a [handle] returns a status the build cannot read
 --> src/orders.ts:4:10
  |
3 |   const status = pick(ctx.prefetched.stock);
4 |   return status;
  |          ^^^^^^ not a status written out
  |
  = in: [handle] .place_order
  = why: an action's statuses are collected from its handle's own returns, and its render is checked against each, so every return writes its status out
  = help: return the status itself: `return "sold_out";`, `return full ? "sold_out" : "ok";` or `return { status: "ok", session: "signOut" };`
In a Zig file the help is: write the status itself: `return .{ .status = .sold_out };`, or choose between statuses written out: `return .{ .status = if (full) .sold_out else .ok };`
```

## `status_spelling`

a [handle] returns a status that is not lowercase letters, digits and `_`.

```
error[status_spelling]: a [handle] returns a status that is not lowercase letters, digits and `_`
 --> src/orders.ts:3:37
  |
2 | export function handle(ctx, db) {
3 |   if (!ctx.prefetched.stock) return "sold-out";
  |                                     ^^^^^^^^^^ not lowercase letters, digits and `_`
  |
  = in: [handle] .place_order
  = why: a status crosses to every language by its name, which each writes as an identifier, and an empty status names none
  = help: write the status in lowercase letters, digits and `_`: `return "sold_out";`
```

## `handle_return_missing`

a [handle] can end without returning a status.

```
error[handle_return_missing]: a [handle] can end without returning a status
 --> src/orders.ts:5:1
  |
4 |   db.execute("INSERT INTO orders (id) VALUES (?1)", [ctx.id], {});
5 | }
  | ^ reached with no status returned
  |
  = in: [handle] .place_order
  = why: the status a handle returns is its answer; without one the action fails and nothing it wrote is saved
  = help: end it with a return: `return "ok";`; or return in every branch: an `if` and its `else`, a `switch` with a `default`, a `try` and its `catch` (a return inside a loop does not count, as the loop may not run, unless it is a `while (true)` with no `break`)
```

## `get_writes`

a GET's [handle] writes.

```
error[get_writes]: a GET's [handle] writes
 --> src/orders.ts:6:26
  |
5 | export function handle() {
6 |   return { status: "ok", session: "signOut" };
  |                          ^^^^^^^ `session` in a handle that a GET runs
 --> src/orders.ts:2:1
  |
1 | // [route] .sign_out
2 | // match GET /sign-out
  | ^^^^^^^^^^^^^^^^^^^^^^ matched as a GET here
  |
  = in: [handle] .sign_out
  = why: a GET only reads: a browser sends one by itself (a link, a restored tab, a preview), another site can make it send one as the signed-in user, and a live page's runs again on every change; writing, dispatching a worker and changing the session are all writes
  = help: match POST: `// match POST /...`, sent by a form or a button; when the GET is a page, give the write an action of its own
```

## `write_before_refusal`

a [handle] writes, then answers with a status that is not `ok`.

```
error[write_before_refusal]: a [handle] writes, then answers with a status that is not `ok`
 --> src/orders.ts:4:30
  |
3 |   db.execute("UPDATE stock SET held = 1 WHERE id = ?1", [ctx.id], { rows: 1 });
4 |   if (!ctx.data.paid) return "unpaid";
  |                              ^^^^^^^^ `unpaid` is a refusal, so the write is not saved
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   db.execute("UPDATE stock SET held = 1 WHERE id = ?1", [ctx.id], { rows: 1 });
  |   ^^^^^^^^^^ the write it follows
  |
  = in: [handle] .place_order
  = why: `ok` is the one status that says an action was done: every other refuses, and a refusal changes nothing, neither a write nor a dispatch
  = help: if this is the success, `return "ok";` and say the rest on the page; if it is a refusal, decide it above the write; if it is one whose writes are to stay, `return { status: "unpaid", keep: true };`
In a Zig file the help is: if this is the success, answer `.ok` and say the rest on the page; if it is a refusal, decide it above the write; if it is one whose writes are to stay, `return .{ .status = .unpaid, .keep = true };`
In a Rust file the help is: if this is the success, answer `Status::Ok` and say the rest on the page; if it is a refusal, decide it above the write; if it is one whose writes are to stay, answer `Outcome::new(Status::SoldOut).keep()`
```

## `keep_without_write`

a [handle] returns `keep: true` that keeps nothing.

```
error[keep_without_write]: a [handle] returns `keep: true` that keeps nothing
 --> src/orders.ts:3:50
  |
2 | export function handle(ctx, db) {
3 |   if (!ctx.data.paid) return { status: "unpaid", keep: true };
  |                                                  ^^^^ nothing to keep
  |
  = in: [handle] .place_order
  = why: `keep: true` says that a refusal's writes stay, so it is written only on a status that is not `ok` and that a write comes before
  = help: remove it: `return { status: "invalid_password" };`, or `return "ok";`
In a Zig file the help is: remove it: `return .{ .status = .ok };`
In a Rust file the help is: remove it: `Status::Ok`
```

## `handle_answer_field_unknown`

a [handle] returns a field that is not part of its answer.

```
error[handle_answer_field_unknown]: a [handle] returns a field that is not part of its answer
 --> src/orders.ts:3:26
  |
2 | export function handle(ctx, db) {
3 |   return { status: "ok", order_id: ctx.id };
  |                          ^^^^^^^^ `order_id` is not read
  |
  = in: [handle] .place_order
  = why: a handle's answer is its status and, beside it, `keep` and `session`; any other field would be dropped without a word, and a `session` or `keep` spelled wrong would sign nobody in and keep nothing
  = help: remove it: `return { status: "ok" };`, or `return "ok";`; what the page shows, its render reads from `ctx.data` and `ctx.prefetched`
```

## `write_rows_unstated`

a write that can miss does not say how many rows it changes.

```
error[write_rows_unstated]: a write that can miss does not say how many rows it changes
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id]);
  |   ^^^^^^^^^^ an UPDATE: how many rows?
  |
  = in: [handle] .pay_order
  = why: only an INSERT of one row with no conflict clause makes exactly one row or fails; any other write can change no row, or more than one; the server compares the rows the write says with the rows SQLite changed (not those a trigger or a foreign key's action changed), and fails the action, nothing saved, when they differ; the count is a whole number, or "any"
  = help: end the call with `{ rows: 1 }`, or with `{ rows: "any" }` when it may rightly change any number:
          db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id], { rows: 1 })
In a Zig file the help is: end the call with `.{ .rows = 1 }`, or with `.{ .rows = .any }` when it may rightly change any number
In a Rust file the help is: an UPDATE says its rows in its last argument: `db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", params![ctx.id], Written { rows: Rows::Count(1) });`, or `Written { rows: Rows::Any }` for a write that may rightly change any number
```

## `write_rows_after_call`

a write says its rows after the call.

```
error[write_rows_after_call]: a write says its rows after the call
 --> src/orders.ts:3:68
  |
2 | export function handle(ctx, db) {
3 |   db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id]).expectRows(1);
  |                                                                    ^^^^^^^^^^ `.expectRows` is no call of the SDK's
  |
  = in: [handle] .pay_order
  = why: the rows a write changes are an option of the write, as in every language: `db.execute` returns nothing to call
  = help: say them in the options:
          db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id], { rows: 1 })
```

## `status_name_invalid`

a [handle] returns a status whose name is not snake_case.

```
error[status_name_invalid]: a [handle] returns a status whose name is not snake_case
 --> src/orders.ts:3:11
  |
2 | export function handle(ctx, db) {
3 |   return "1st_try";
  |           ^^^^^^^ `1st_try` is not snake_case (at most 255 characters)
  |
  = in: [handle] .place_order
  = why: a status crosses to every language by its name, which each writes as an identifier
  = help: rename the status in snake_case, lowercase letters, digits and `_`, beginning with a letter: `return "sold_out";`
In a Zig file the help is: rename the status in snake_case, lowercase letters, digits and `_`, beginning with a letter: `return .{ .status = .sold_out };`
In a Rust file the help is: name the variant in letters and digits, each word beginning with a capital: `Status::SoldOut`
```

## `statuses_too_many`

a project's handlers return more than 1000 statuses.

```
error[statuses_too_many]: a project's handlers return more than 1000 statuses
 --> src/orders.ts:3:11
  |
2 | export function handle(ctx, db) {
3 |   return "gift_wrap_unavailable";
  |           ^^^^^^^^^^^^^^^^^^^^^ `gift_wrap_unavailable` is one past the limit
  |
  = in: [handle] .place_order
  = why: the server is compiled with every status its handlers return and counts the answers of each; `ok`, which every project has, is one of them
  = help: let actions share statuses (`not_found`, `invalid`) rather than each its own
```

## `action_statuses_too_many`

an action returns more than 64 statuses.

```
error[action_statuses_too_many]: an action returns more than 64 statuses
 --> src/orders.ts:3:11
  |
2 | export function handle(ctx, db) {
3 |   return "gift_wrap_unavailable";
  |           ^^^^^^^^^^^^^^^^^^^^^ one status too many
  |
  = in: [handle] .place_order
  = why: each status is an outcome the action's [render] has to put in words; `ok`, which every action has, is one of them
  = help: return one status for the refusals a person is told the same way, or split the action
```

## `worker_not_declared`

a [handle] dispatches a worker that does not exist.

```
error[worker_not_declared]: a [handle] dispatches a worker that does not exist
 --> src/orders.ts:3:10
  |
2 | export function handle(ctx, db) {
3 |   worker.charge_payment(ctx.id, { cents: 500 });
  |          ^^^^^^^^^^^^^^ no `[worker] .charge_payment`
  |
  = in: [handle] .place_order
  = why: a dispatch is committed with the handle's writes, so its worker must be one the build knows
  = help: declare the worker: `// [worker] .charge_payment` above its function, with its `// timeout` and `// failed`
```

## `worker_names_missing_action`

a worker names an action that does not exist.

```
error[worker_names_missing_action]: a worker names an action that does not exist
 --> src/orders.ts:3:10
  |
2 | export async function charge(ctx, db) {
3 |   action.payment_done(ctx.id, {});
  |          ^^^^^^^^^^^^ no action `.payment_done`
  |
  = in: [worker] .charge_payment
  = why: the framework records a worker's run by submitting the action it names
  = help: write the action `.payment_done` with a `// [prefetch]` and a `// [handle]`, or fix the name
```

## `worker_names_worker`

a worker names another worker as the action that records its run.

```
error[worker_names_worker]: a worker names another worker as the action that records its run
 --> src/orders.ts:3:10
  |
2 | export async function charge(ctx, db) {
3 |   action.send_receipt(ctx.id, {});
  |          ^^^^^^^^^^^^ `.send_receipt` is a worker
  |
  = in: [worker] .charge_payment
  = why: the action that records a run has a [prefetch] and a [handle], and a worker has neither
  = help: name an action with a [prefetch] and a [handle]; to start `.send_receipt`, dispatch it from a [handle] with `worker.send_receipt(id, data)`
In a Zig file the help is: name an action with a [prefetch] and a [handle]; to start `.send_receipt`, dispatch it from a [handle] with `t.worker.send_receipt(id, data)`
In a Rust file the help is: name an action with a [prefetch] and a [handle]; to start `.send_receipt`, dispatch it from a [handle]: `db.dispatch(worker::send_receipt, id, &data);`
```

## `worker_names_cron`

a worker names a cron as the action that records its run.

```
error[worker_names_cron]: a worker names a cron as the action that records its run
 --> src/orders.ts:3:11
  |
2 | // timeout 30s
3 | // failed .purge_carts
  |           ^^^^^^^^^^^^ `.purge_carts` is a cron
  |
  = in: [worker] .charge_payment
  = why: a cron runs on its own schedule, and is not submitted for a run
  = help: name an action of its own, with a [prefetch] and a [handle]
```

## `worker_names_live_route`

a worker names a live page's action.

```
error[worker_names_live_route]: a worker names a live page's action
 --> src/orders.ts:3:10
  |
2 | export async function charge(ctx, db) {
3 |   action.order_page(ctx.id, {});
  |          ^^^^^^^^^^ `.order_page` is live
  |
  = in: [worker] .charge_payment
  = why: an action a worker names writes, and a live page is a read that is rendered again on every change
  = help: name an action of its own that writes, and keep `.order_page` a read
```

## `worker_names_handle_without_function`

a worker names an action whose [handle] has no function.

```
error[worker_names_handle_without_function]: a worker names an action whose [handle] has no function
 --> src/orders.ts:3:10
  |
2 | export async function charge(ctx, db) {
3 |   action.list_orders(ctx.id, {});
  |          ^^^^^^^^^^^ `.list_orders` has no [handle] function
  |
  = in: [worker] .charge_payment
  = why: the framework records a worker's run with what the action's [handle] writes
  = help: write the [handle] of `.list_orders` as a function
```

## `worker_names_zig_action`

a worker names an action written in Zig.

```
error[worker_names_zig_action]: a worker names an action written in Zig
 --> src/orders.ts:3:11
  |
2 | // timeout 30s
3 | // failed .payment_failed
  |           ^^^^^^^^^^^^^^^ `.payment_failed` is written in Zig
  |
  = in: [worker] .charge_payment
  = why: a worker's actions run in the TypeScript sidecar, as workers do; Zig ones are not built yet
  = help: write `.payment_failed` in a `.ts` file
```

## `worker_calls_failure_action`

a worker calls an action that runs when a worker fails.

```
error[worker_calls_failure_action]: a worker calls an action that runs when a worker fails
 --> src/orders.ts:5:10
  |
4 | export async function charge(ctx, db) {
5 |   action.refund_failed(ctx.id, {});
  |          ^^^^^^^^^^^^^ `.refund_failed` runs when a worker fails
 --> src/refunds.ts:3:11
  |
2 | // timeout 30s
3 | // failed .refund_failed
  |           ^^^^^^^^^^^^^^ named here, by a worker's `// failed`
  |
  = in: [worker] .charge_payment
  = why: the framework submits a worker's failure action itself, when a run of that worker fails
  = help: to fail, throw: the framework then submits the action this worker's `// failed` names
In a Zig file the help is: to fail, return an error: the framework then submits the action this worker's `// failed` names
In a Rust file the help is: to fail, return an error or panic: the framework then submits the action this worker's `// failed` names
```

## `worker_names_no_action`

a worker names no action.

```
error[worker_names_no_action]: a worker names no action
 --> src/orders.ts:1:4
  |
1 | // [worker] .send_mail
  |    ^^^^^^^^^^^^^^^^^^^ a run of `.send_mail` can only end without one
  |
  = in: [worker] .send_mail
  = why: every run of a worker ends by naming one action, on every path: the action tells the person how it went and writes down that it finished; a run that returns without naming one has failed
  = help: name one where the work is done, `action.send_mail_done(ctx.id, {});`, and one for each other way it can end, such as nothing to do; each is an action of yours, with a `// [prefetch]` and a `// [handle]`
In a Zig file the help is: name one where the work is done, `t.action.send_mail_done(ctx.id, .{});`, and one for each other way it can end, such as nothing to do; each is an action of yours, with a `// [prefetch]` and a `// [handle]`
In a Rust file the help is: name one where the work is done, `Named::action(action::payment_done, ctx.id, data)`, and one for each other way it can end, such as nothing to do; each is an action of yours, with a `// [prefetch]` and a `// [handle]`
```

## `sdk_imported_as_namespace`

the SDK is imported as a namespace.

```
error[sdk_imported_as_namespace]: the SDK is imported as a namespace
 --> src/orders.ts:1:22
  |
1 | import * as sdk from "kissly";
  |                      ^^^^^^^^ `import * as`
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `sdk_imported_by_default`

the SDK is imported by default.

```
error[sdk_imported_by_default]: the SDK is imported by default
 --> src/orders.ts:1:17
  |
1 | import sdk from "kissly";
  |                 ^^^^^^^^ a default import
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `sdk_required`

the SDK is loaded with `require`.

```
error[sdk_required]: the SDK is loaded with `require`
 --> src/orders.ts:1:21
  |
1 | const sdk = require("kissly");
  |                     ^^^^^^^^ required
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `sdk_imported_at_run_time`

the SDK is imported at run time.

```
error[sdk_imported_at_run_time]: the SDK is imported at run time
 --> src/orders.ts:1:26
  |
1 | const sdk = await import("kissly");
  |                          ^^^^^^^^ `import(...)`
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `sdk_exported_again`

the SDK is exported again from a handler file.

```
error[sdk_exported_again]: the SDK is exported again from a handler file
 --> src/orders.ts:1:24
  |
1 | export { worker } from "kissly";
  |                        ^^^^^^^^ `export ... from`
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name, in each file that uses it
  = help: import from the SDK in each file itself: `import { worker } from "kissly";`
```

## `sdk_path_imported`

a path into the SDK is imported.

```
error[sdk_path_imported]: a path into the SDK is imported
 --> src/orders.ts:1:24
  |
1 | import { worker } from "kissly/src/worker";
  |                        ^^^^^^^^^^^^^^^^^^^ a path into the SDK
  |
  = why: the SDK exports only its root, which is what the build reads
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `sdk_named_outside_import`

the SDK's name is written other than as the source of an import.

```
error[sdk_named_outside_import]: the SDK's name is written other than as the source of an import
 --> src/orders.ts:1:14
  |
1 | const name = "kissly";
  |              ^^^^^^^^ not an import
  |
  = why: the build reads every use of `worker` and `action` only when the SDK is imported by name
  = help: import the SDK by name, in one statement: `import { worker } from "kissly";`
```

## `name_imported_from_other_module`

`worker` or `action` is imported from a module that is not the SDK.

```
error[name_imported_from_other_module]: `worker` or `action` is imported from a module that is not the SDK
 --> src/orders.ts:1:10
  |
1 | import { worker } from "./jobs";
  |          ^^^^^^ `worker` from another module
  |
  = why: in handler files `worker` and `action` are the SDK's names, so the build can read every dispatch and every action a worker names
  = help: import it from the SDK, or give the other module's export another name: `import { jobs } from "./jobs";`
```

## `worker_used_outside_handle`

`worker` is used outside the body of a [handle].

```
error[worker_used_outside_handle]: `worker` is used outside the body of a [handle]
 --> src/orders.ts:2:3
  |
1 | function charge(id: string) {
2 |   worker.charge_payment(id, {});
  |   ^^^^^^ outside a [handle]
  |
  = why: a dispatch is committed with its handle's writes, so only a [handle] dispatches, itself
  = help: dispatch from the [handle]'s own body: `worker.charge_payment(ctx.id, data);`
In a Zig file the help is: dispatch from the [handle]'s own body: `t.worker.charge_payment(ctx.id, data);`
In a Rust file the help is: dispatch from the [handle]'s own body: `db.dispatch(worker::charge_payment, id, &data);`
```

## `worker_not_called`

`worker` is used other than as a call.

```
error[worker_not_called]: `worker` is used other than as a call
 --> src/orders.ts:3:20
  |
2 | export function handle(ctx, db) {
3 |   const dispatch = worker;
  |                    ^^^^^^ not a call
  |
  = in: [handle] .place_order
  = why: the build reads every dispatch as `worker.<name>(...)` with the name written out
  = help: call it where you dispatch: `worker.charge_payment(ctx.id, data);`; it cannot be renamed, passed on, stored or indexed
In a Zig file the help is: call it where you dispatch: `t.worker.charge_payment(ctx.id, data);`; it cannot be renamed, passed on or stored
In a Rust file the help is: bring the module in, `use crate::worker;`, and write the two names where you dispatch: `db.dispatch(worker::charge_payment, id, &data);`
```

## `worker_call_in_template`

`worker` is called inside a template literal.

```
error[worker_call_in_template]: `worker` is called inside a template literal
 --> src/orders.ts:3:16
  |
2 | export function handle(ctx, db) {
3 |   const note = `${worker.charge_payment(ctx.id, {})}`;
  |                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ inside a template
  |
  = in: [handle] .place_order
  = why: the build does not read calls inside a template literal
  = help: make the call a statement of its own: `worker.charge_payment(ctx.id, data);`
```

## `action_used_outside_worker`

`action` is used outside the body of a [worker].

```
error[action_used_outside_worker]: `action` is used outside the body of a [worker]
 --> src/orders.ts:2:3
  |
1 | function done(id: string) {
2 |   action.payment_done(id, {});
  |   ^^^^^^ outside a [worker]
  |
  = why: only a worker names the action that records its run, and it does so itself
  = help: name it in the [worker]'s own body: `action.payment_done(ctx.id, data);`
In a Zig file the help is: name it in the [worker]'s own body: `t.action.payment_done(ctx.id, data);`
In a Rust file the help is: name it in the [worker]'s own body: `Named::action(action::payment_done, ctx.id, data)`
```

## `action_not_called`

`action` is used other than as a call.

```
error[action_not_called]: `action` is used other than as a call
 --> src/orders.ts:3:18
  |
2 | export async function charge(ctx, db) {
3 |   const record = action;
  |                  ^^^^^^ not a call
  |
  = in: [worker] .charge_payment
  = why: the build reads every action a worker names as `action.<name>(...)`
  = help: call it: `action.payment_done(ctx.id, data);`; it cannot be renamed, passed on or stored
In a Zig file the help is: call it: `t.action.payment_done(ctx.id, data);`; it cannot be renamed, passed on or stored
In a Rust file the help is: bring the module in, `use crate::action;`, and write the two names in the worker: `Named::action(action::payment_done, ctx.id, data)`
```

## `action_indexed`

`action` is indexed rather than called by name.

```
error[action_indexed]: `action` is indexed rather than called by name
 --> src/orders.ts:3:3
  |
2 | export async function charge(ctx, db) {
3 |   action[ctx.data.next](ctx.id, {});
  |   ^^^^^^ a computed name
  |
  = in: [worker] .charge_payment
  = why: the build reads every action a worker names, so each is written out
  = help: write the name out: `action.payment_done(ctx.id, data);`
```

## `action_call_in_template`

`action` is called inside a template literal.

```
error[action_call_in_template]: `action` is called inside a template literal
 --> src/orders.ts:3:7
  |
2 | export async function charge(ctx, db) {
3 |   log(`${action.payment_done(ctx.id, {})}`);
  |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ inside a template
  |
  = in: [worker] .charge_payment
  = why: the build does not read calls inside a template literal
  = help: make the call a statement of its own: `action.payment_done(ctx.id, data);`
```

## `operation_renamed`

`operation` is now called `action`.

```
error[operation_renamed]: `operation` is now called `action`
 --> src/orders.ts:1:10
  |
1 | import { operation } from "kissly";
  |          ^^^^^^^^^ the old name of `action`
  |
  = why: the SDK exports `action`, the name a worker names what records its run with; `operation` was its name before, and the SDK has no export of that name now
  = help: import `action` instead, and write `action.payment_done(ctx.id, data);` where the worker wrote `operation.payment_done(ctx.id, data);`
```

## `render_list_renamed`

`html`, `js` and `signals` are now methods of `page`.

```
error[render_list_renamed]: `html`, `js` and `signals` are now methods of `page`
 --> src/orders.ts:1:18
  |
1 | import { assert, signals } from "kissly";
  |                  ^^^^^^^ `signals` is no export now
  |
  = why: a render writes its answer on its second parameter, `page`, one piece per call, and the browser applies them in the order written; the SDK has no export `html`, `js` or `signals` now, and a render returns nothing
  = help: remove the import, and write `page.html(markup, {})` for `html(markup)`, `page.sig({ ... })` for `signals({ ... })`, `page.run(code, { ... })` for `js(code, { ... })`, in the order the list had them
```

## `context_dispatch_renamed`

`ctx.dispatch` is now called `ctx.call`.

```
error[context_dispatch_renamed]: `ctx.dispatch` is now called `ctx.call`
 --> src/orders.ts:3:7
  |
2 | export function render(ctx, page) {
3 |   if (ctx.dispatch === null) {
  |       ^^^^^^^^^^^^ the old name of `ctx.call`
  |
  = in: [render] .place_order
  = why: which call of which page an action is, is `call`: `dispatch` is the word for starting a worker
  = help: write `ctx.call`; what is in it is the same, `page` and `order`, or null
```

## `call_argument_left_out`

a call leaves its last argument out.

```
error[call_argument_left_out]: a call leaves its last argument out
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   worker.charge_payment(ctx.id);
  |   ^^^^^^^^^^^^^^^^^^^^^ `data` is left out
  |
  = in: [handle] .place_order
  = why: a call takes the same arguments every time, in every language: none is optional, and what there is nothing to say about is given empty
  = help: give `data`, as `{}` when there is none:
          worker.charge_payment(ctx.id, {})
```

## `call_argument_extra`

a call is given an argument it does not take.

```
error[call_argument_extra]: a call is given an argument it does not take
 --> src/orders.ts:3:44
  |
2 | export function handle(ctx, db) {
3 |   worker.charge_payment(ctx.id, { total }, 3);
  |                                            ^ `worker.charge_payment` takes two arguments
  |
  = in: [handle] .place_order
  = why: a call takes the same arguments every time, and one it does not take is read by nothing
  = help: give it these, in this order:
          worker.charge_payment(id, data)
```

## `sql_parameters_not_list`

a statement's parameters are not one list.

```
error[sql_parameters_not_list]: a statement's parameters are not one list
 --> src/orders.ts:3:66
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("SELECT * FROM orders WHERE id = ?1", ctx.id) };
  |                                                                  ^^^^^^ not a list
  |
  = in: [prefetch] .get_order
  = why: a statement's parameters are one list, always given, `?1` its first value. The build reads it where it is written: a name on its own may be a list or one value, and the one taken for the other would run another statement
  = help: write the list in the call, `[]` when there is none, and spread one made before, `[...ids]`:
          db.query("SELECT * FROM orders WHERE id = ?1", [ctx.id])
```

## `worker_pack_access_missing`

a worker packs a file and does not say who may see it.

```
error[worker_pack_access_missing]: a worker packs a file and does not say who may see it
 --> src/orders.ts:3:23
  |
2 | export async function shrink_photo(ctx, db) {
3 |   const small = await pack(photo, { type: "image/jpeg" });
  |                       ^^^^ neither `public: true` nor `public: false`
  |
  = in: [worker] .shrink_photo
  = why: a public file is shown to anybody who has its address, with nothing asked. A private one is shown only by an action of yours (`page.pack`), which decides who sees it. A file kept as one never becomes the other, so there is no default
  = help: write `public: false`. Write `public: true` only where anybody with the address may see the file, as for a product's photo:
          pack(photo, { type: "image/jpeg", public: false })
```

## `pack_delete_outside_handle`

`packDelete` is called outside a [handle].

```
error[pack_delete_outside_handle]: `packDelete` is called outside a [handle]
 --> src/orders.ts:3:3
  |
2 | export async function forget_photo(ctx, db) {
3 |   packDelete(ctx.data.photo, {});
  |   ^^^^^^^^^^ outside a [handle]
  |
  = in: [worker] .forget_photo
  = why: a file is deleted in one commit with the write that takes its name out of a row, or not at all, and only a [handle] writes
  = help: delete it in the [handle] that deletes the row, beside its `db.execute(...)`; a worker names an action whose [handle] does:
          packDelete(row.file, {})
In a Zig file the help is: delete it in the [handle] that deletes the row, beside its `db.execute(...)`; a worker names an action whose [handle] does
```

## `pack_delete_renamed`

`pack.delete` is `packDelete` now.

```
error[pack_delete_renamed]: `pack.delete` is `packDelete` now
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   pack.delete(ctx.prefetched.user.photo, {});
  |   ^^^^^^^^^^^ no call of the SDK's any more
  |
  = in: [handle] .forget_photo
  = why: `packDelete` is a function of its own: what it does, and its arguments, are as they were
  = help: import it, `import { packDelete } from "kissly";`, and write:
          packDelete(ctx.prefetched.user.photo, {})
```

## `worker_db_not_named`

a worker's second parameter is not named `db`.

```
error[worker_db_not_named]: a worker's second parameter is not named `db`
 --> src/orders.ts:2:1
  |
1 | // [worker] .charge_payment
2 | export async function charge(ctx, reads) {
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ the second parameter
  |
  = in: [worker] .charge_payment
  = why: a worker reads through `db`, so that the build reads every query it makes
  = help: name it `db`: `export async function charge(ctx, db) {`
```

## `worker_db_not_called`

a worker uses `db` other than as `db.query(...)` or `db.queryAll(...)`.

```
error[worker_db_not_called]: a worker uses `db` other than as `db.query(...)` or `db.queryAll(...)`
 --> src/orders.ts:3:21
  |
2 | export async function charge(ctx, db) {
3 |   const rows = load(db, ctx.id);
  |                     ^^ not a query
  |
  = in: [worker] .charge_payment
  = why: the build reads every query a worker makes, so `db` is only called
  = help: read with `db.query("SELECT ...", [ctx.id])`; `db` cannot be renamed, passed on or stored
```

## `worker_sql_not_literal`

a worker reads with SQL that is not written out.

```
error[worker_sql_not_literal]: a worker reads with SQL that is not written out
 --> src/orders.ts:3:32
  |
2 | export async function charge(ctx, db) {
3 |   const order = await db.query(`SELECT * FROM orders WHERE id = ${ctx.id}`, []);
  |                                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not one string literal
  |
  = in: [worker] .charge_payment
  = why: the build reads every statement a worker can run, so its SQL is one string literal
  = help: write the SQL out and pass values as parameters: `db.query("SELECT ... WHERE id = ?1", [ctx.id])`
In a Zig file the help is: write the SQL out and pass values as parameters: `db.query(Row, "SELECT ... WHERE id = ?1", .{ctx.id})`
In a Rust file the help is: write the SQL out and pass values as parameters: `db.query::<Row>("SELECT ... WHERE id = ?1", params![ctx.id])`
```

## `worker_sql_not_select`

a worker's SQL is not a SELECT.

```
error[worker_sql_not_select]: a worker's SQL is not a SELECT
 --> src/orders.ts:3:18
  |
2 | export async function charge(ctx, db) {
3 |   await db.query("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id]);
  |                  ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not a SELECT
  |
  = in: [worker] .charge_payment
  = why: a worker reads, and what it does is recorded by the action it names
  = help: read with SELECT, and write in the [handle] of the action the worker names
```

## `route_async`

a [route] is async.

```
error[route_async]: a [route] is async
 --> src/orders.ts:2:8
  |
1 | // [route] .get_order
2 | export async function route(req) {
  |        ^^^^^ async
  |
  = in: [route] .get_order
  = why: a route reads the request and returns the id and data at once
  = help: remove `async`; work that waits belongs in a [worker]
```

## `route_returns_body`

a [route] returns `body`.

```
error[route_returns_body]: a [route] returns `body`
 --> src/orders.ts:3:31
  |
2 | export function route(req) {
3 |   return { id: req.params.id, body: { tab: req.params.tab } };
  |                               ^^^^ `data`, not `body`
  |
  = in: [route] .get_order
  = why: the later phases are given what a route returns as `data`, and a key named otherwise is read by nothing
  = help: return `{ id, data: { ... } }`: `req.body` is the request's own
```

## `route_id_zeros`

a [route] writes an id of 32 zeros.

```
error[route_id_zeros]: a [route] writes an id of 32 zeros
 --> src/orders.ts:3:12
  |
2 | export function route(req) {
3 |   return { id: "0".repeat(32), data: { q: req.params.q } };
  |            ^^ 32 zeros are no id
  |
  = in: [route] .search_orders
  = why: `ctx.id` is null when there is none, and 32 zeros name nothing
  = help: leave `id` out, `return { data: { ... } };`, or give `null` where the request may have none: `id: parsed.id ?? null`
```

## `route_params_returned`

a [route] returns `params`.

```
error[route_params_returned]: a [route] returns `params`
 --> src/orders.ts:3:31
  |
2 | export function route(req) {
3 |   return { id: req.params.id, params: { tab: req.params.tab } };
  |                               ^^^^^^ `params` is read by nothing
  |
  = in: [route] .get_order
  = why: a route passes on an id and `data`, and nothing else: path and query parameters reach only `route`, as `req.params`, so a later phase is given what it needs in `data`
  = help: pass what a later phase needs in `data`: `return { id: req.params.id, data: { tab: req.params.tab } };`
```

## `route_parameter_unknown`

a route asks for a parameter that its match line does not have.

```
error[route_parameter_unknown]: a route asks for a parameter that its match line does not have
 --> handlers/orders.zig:4:50
  |
3 | pub fn route(params: t.RouteParams, _: []const u8) ?t.Message {
4 |     return t.Message.init(.get_order, params.get("order_id"), Data{});
  |                                                  ^^^^^^^^^^ no `order_id` in the path or a `// query`
  |
  = in: [route] .get_order
  = why: no request would ever give it a value, and the route would take that for a visitor who sent none
  = help: write the name as the path has it (`// match GET /orders/:id` is `params.get("id")`), or, for one after the `?`, add a `// query` line under the match
```

## `handle_async`

a [handle] is async.

```
error[handle_async]: a [handle] is async
 --> src/orders.ts:2:8
  |
1 | // [handle] .place_order
2 | export async function handle(ctx, db) {
  |        ^^^^^ async
  |
  = in: [handle] .place_order
  = why: a handle's writes and status are taken when it returns, and what it does after an `await` is lost
  = help: remove `async`; work that waits belongs in a [worker], dispatched with `worker.<name>(id, data)`
```

## `render_async`

a [render] is async.

```
error[render_async]: a [render] is async
 --> src/orders.ts:2:8
  |
1 | // [render] .get_order
2 | export async function render(ctx, page) {
  |        ^^^^^ async
  |
  = in: [render] .get_order
  = why: a render's answer is what it writes on `page` before it returns; the page is sealed then
  = help: remove `async`; read what the page needs in the [prefetch]
```

## `render_page_not_named`

a [render]'s second parameter is not named `page`.

```
error[render_page_not_named]: a [render]'s second parameter is not named `page`
 --> src/orders.ts:2:1
  |
1 | // [render] .get_order
2 | export function render(ctx: RenderContext, out: Page) {
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ the second parameter
  |
  = in: [render] .get_order
  = why: a render writes its answer on `page`, and the build reads what it writes by that name: the code of `page.run` is compiled into the page's script
  = help: name it `page`: `export function render(ctx: RenderContext, page: Page) {`
```

## `clock_read`

a handler reads the machine's clock.

```
error[clock_read]: a handler reads the machine's clock
 --> src/orders.ts:3:17
  |
2 | export function render(ctx, page) {
3 |   const today = Date.now();
  |                 ^^^^^^^^^^ `Date.now()` reads the clock
  |
  = in: [render] .get_order
  = why: a handler run again on the same action (a live page, a replay, a test) must give the same answer
  = help: use the action's time: `req.now` in a [route], `ctx.now` in a [prefetch], [handle] or [render]
In a Zig file the help is: use the action's time, `ctx.now`, in milliseconds: a [prefetch], a [handle] and a [render] have it
```

## `randomness_unseeded`

a handler draws randomness that is not the action's.

```
error[randomness_unseeded]: a handler draws randomness that is not the action's
 --> src/orders.ts:3:16
  |
2 | export function handle(ctx, db) {
3 |   const code = Math.random();
  |                ^^^^^^^^^^^^^ `Math.random()` is not the action's randomness
  |
  = in: [handle] .place_order
  = why: a handler run again on the same action (a live page, a replay, a test) must give the same answer
  = help: use the action's randomness: `req.random` in a [route], `ctx.random` in a [prefetch], [handle] or [render]
In a Zig file the help is: use the action's randomness, `ctx.random`: `ctx.random.int("code", 1000000)`; a [prefetch], a [handle] and a [render] have it
```

## `outside_reached`

a handler reaches outside the server.

```
error[outside_reached]: a handler reaches outside the server
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   fetch("https://example.com/charge");
  |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `fetch()` reaches outside
  |
  = in: [handle] .place_order
  = why: a handler run again on the same action must give the same answer, and the outside may answer differently
  = help: do it in a [worker], dispatched from the [handle] with `worker.<name>(id, data)`
In a Zig file the help is: do it in a [worker], dispatched from the [handle] with `t.worker.<name>(id, data)`
```

## `handler_waits`

a handler waits.

```
error[handler_waits]: a handler waits
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx, db) {
3 |   setTimeout(() => notify(ctx.id), 1000);
  |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `setTimeout()` waits
  |
  = in: [handle] .place_order
  = why: a handler's answer is taken when it returns, and what runs after is lost
  = help: do the work that waits in a [worker], dispatched from the [handle]
```

## `templates_too_deep`

template literals are nested deeper than the build reads.

```
error[templates_too_deep]: template literals are nested deeper than the build reads
 --> src/orders.ts:3:34
  |
2 | export function render(ctx, page) {
3 |   page.html(`${a ? `${b ? `${c ? `${d}` : ""}` : ""}` : ""}`, {});
  |                                  ^^^^^^ nested too deep
  |
  = in: [render] .get_order
  = why: the build reads the code inside template literals, to a fixed depth
  = help: nest them less: build the inner part in a variable first
```

## `prefetch_parameters`

a [prefetch]'s parameters are not named `ctx` and `db`.

```
error[prefetch_parameters]: a [prefetch]'s parameters are not named `ctx` and `db`
 --> src/orders.ts:2:26
  |
1 | // [prefetch] .get_order
2 | export function prefetch(msg, db) {
  |                          ^^^ the build reads `ctx`, then `db`
  |
  = in: [prefetch] .get_order
  = why: the build reads a prefetch's queries by these names (`db.query`, `ctx.id`), and under other names reads none of them
  = help: name them `ctx` and `db`: `export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {`
```

## `prefetch_async`

a [prefetch] is async.

```
error[prefetch_async]: a [prefetch] is async
 --> src/orders.ts:2:8
  |
1 | // [prefetch] .get_order
2 | export async function prefetch(ctx, db) {
  |        ^^^^^ async
  |
  = in: [prefetch] .get_order
  = why: a prefetch declares what to read and the server reads it: it runs no query itself
  = help: remove `async` and return the queries: `return { order: db.query(...) };`
```

## `prefetch_waits`

a [prefetch] waits.

```
error[prefetch_waits]: a [prefetch] waits
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ waits
  |
  = in: [prefetch] .get_order
  = why: `db.query` returns no rows in a prefetch: it declares a query, and the rows are in `ctx.prefetched` when the [handle] runs
  = help: remove `await`, `.then` and promises: `return { order: db.query(...) };`
```

## `prefetch_returns_no_object`

a [prefetch] does not return its queries in an object literal.

```
error[prefetch_returns_no_object]: a [prefetch] does not return its queries in an object literal
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ not an object literal
  |
  = in: [prefetch] .get_order
  = why: the name each query is returned under is the name its rows have in `ctx.prefetched`
  = help: return an object literal: `return { order: db.query(...) };`
```

## `prefetch_name_too_long`

a prefetch names a query with more than 255 characters.

```
error[prefetch_name_too_long]: a prefetch names a query with more than 255 characters
 --> src/orders.ts:3:5
  |
2 |   return {
3 |     bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb...
  |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ longer than 255 characters
  |
  = why: the length of the name is sent to the server in one byte
  = help: give the query a shorter name, here and where the handler reads its rows
```

## `prefetch_name_twice`

a prefetch gives two queries the same name.

```
error[prefetch_name_twice]: a prefetch gives two queries the same name
 --> src/orders.ts:4:5
  |
3 |     order: db.query("SELECT id FROM orders WHERE id = ?1", [ctx.id]),
4 |     order: db.queryAll("SELECT id FROM lines LIMIT 50"),
  |     ^^^^^^^^^^^^^^^^^^ this name is taken
  |
  = why: the handler reads a query's rows by its name, so the rows of one would be lost
  = help: give this query a name of its own
```

## `prefetch_returns_twice`

a [prefetch] has more than one `return`.

```
error[prefetch_returns_twice]: a [prefetch] has more than one `return`
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ more than one return
  |
  = in: [prefetch] .get_order
  = why: a prefetch's queries are read from its one return
  = help: build the queries first and return them once: `return { order, lines };`
```

## `prefetch_value_not_query`

a [prefetch] returns something that is not one of its queries.

```
error[prefetch_value_not_query]: a [prefetch] returns something that is not one of its queries
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ not a query
  |
  = in: [prefetch] .get_order
  = why: each name a prefetch returns is a query whose rows the [handle] reads
  = help: return only queries: `db.query(...)`, `db.queryAll(...)` or a name assigned one
```

## `prefetch_query_not_returned`

a [prefetch] makes a query it does not return.

```
error[prefetch_query_not_returned]: a [prefetch] makes a query it does not return
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ a query not returned
  |
  = in: [prefetch] .get_order
  = why: the rows of a query are given to the [handle] under the name it is returned by
  = help: return every query under a name, or remove the one not needed
```

## `prefetch_query_twice`

a [prefetch] returns one query under two names.

```
error[prefetch_query_twice]: a [prefetch] returns one query under two names
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ returned already
  |
  = in: [prefetch] .get_order
  = why: a query's rows are given to the [handle] once, under the one name it is returned by
  = help: return it under one name; to read the rows under another, name them in the [handle]: `const other = ctx.prefetched.order;`
```

## `prefetch_too_many_queries`

a [prefetch] declares more than 16 queries.

```
error[prefetch_too_many_queries]: a [prefetch] declares more than 16 queries
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ too many queries
  |
  = in: [prefetch] .get_order
  = why: a page reads a few things, so a prefetch is held to 16 queries: one that needs more is better joined in SQL
  = help: join the reads in SQL, or read the rest in a worker
```

## `prefetch_sql_not_select`

a [prefetch]'s SQL is not a SELECT.

```
error[prefetch_sql_not_select]: a [prefetch]'s SQL is not a SELECT
 --> src/orders.ts:3:29
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("DELETE FROM carts", []) };
  |                             ^^^^^^^^^^^^^^^^^ not a SELECT
  |
  = in: [prefetch] .get_order
  = why: the build holds each phase to its side of the database: a prefetch reads, a handle writes
  = help: read with SELECT here, and write in the [handle]
```

## `render_sql_not_select`

a [render]'s SQL is not a SELECT.

```
error[render_sql_not_select]: a [render]'s SQL is not a SELECT
 --> src/orders.ts:3:16
  |
2 | export function render(ctx, page) {
3 |   const sql = "UPDATE orders SET seen = 1";
  |                ^^^^^^^^^^^^^^^^^^^^^^^^^^ not a SELECT
  |
  = in: [render] .get_order
  = why: a render only shows the page: what it needs is read in the [prefetch], and writes are the [handle]'s
  = help: read what the page needs in the [prefetch], and write in the [handle]
```

## `handle_sql_not_write`

a [handle]'s SQL is not an INSERT, UPDATE or DELETE.

```
error[handle_sql_not_write]: a [handle]'s SQL is not an INSERT, UPDATE or DELETE
 --> src/orders.ts:3:15
  |
2 | export function handle(ctx, db) {
3 |   db.execute("SELECT * FROM orders WHERE id = ?1", [ctx.id], {});
  |               ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not a write
  |
  = in: [handle] .place_order
  = why: the build holds each phase to its side of the database: a prefetch reads, a handle writes
  = help: read in the [prefetch]: the rows are in `ctx.prefetched` when the [handle] runs
```

## `sql_names_reserved_table`

SQL names a table whose name begins with `framework_`.

```
error[sql_names_reserved_table]: SQL names a table whose name begins with `framework_`
 --> src/orders.ts:3:27
  |
2 | export function prefetch(ctx, db) {
3 |   return { log: db.query("SELECT * FROM framework_log", []) };
  |                           ^^^^^^^^^^^^^^^^^^^^^^^^^^^ a name of the framework's own
  |
  = in: [prefetch] .get_order
  = why: tables named `framework_...` are the framework's, and the server refuses a handler's SQL that names one
  = help: give the table another name
```

## `sql_not_literal`

SQL is not written out where it is run.

```
error[sql_not_literal]: SQL is not written out where it is run
 --> src/orders.ts:3:14
  |
2 | export function handle(ctx, db) {
3 |   db.execute(statements.paid, [ctx.id], {});
  |              ^^^^^^^^^^^^^^^ not written out here
  |
  = in: [handle] .place_order
  = why: the build checks a phase's SQL, and the server runs a prefetch's queries itself, only by reading the SQL at the call; a constant, strings joined with `+` or a template with `${}` hide it from both
  = help: write the SQL at the call, as one string in any quotes, in backticks when it spans lines; a value is a parameter: `db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id], { rows: 1 })`
In a Rust file the help is: write the SQL at the call, as one string, and pass values as parameters: `db.query("SELECT ... WHERE id = ?1", params![ctx.id])`
```

## `sql_too_long`

SQL is longer than the server runs.

```
error[sql_too_long]: SQL is longer than the server runs
 --> src/orders.ts:3:28
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query(`SELECT * FROM orders WHERE id IN (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14 ...`, []) };
  |                            ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ over 4096 bytes
  |
  = in: [prefetch] .get_order
  = why: the server runs a statement of at most 4096 bytes, and refuses a longer one when it is run
  = help: write a shorter statement: a list of values is given as one parameter, its JSON text (`JSON.stringify(list)`), and read with `WHERE id IN (SELECT value FROM json_each(?1))`
In a Zig file the help is: write a shorter statement: a list of values is given as one parameter, its JSON text, and read with `WHERE id IN (SELECT value FROM json_each(?1))`
```

## `sql_not_utf8`

a [prefetch]'s SQL holds bytes that are not UTF-8 text.

```
error[sql_not_utf8]: a [prefetch]'s SQL holds bytes that are not UTF-8 text
 --> src/orders.zig:4:40
  |
3 |     return .{
4 |         .mark = storage.query(MarkRow, "SELECT id FROM marks WHERE mark = '\xff'", .{}),
  |                                        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ an escape in it, such as `\xff`, makes them
  |
  = in: [prefetch] .get_mark
  = why: SQL is text, and SQLite takes text as UTF-8: what it does with other bytes is not defined
  = help: write the bytes in the SQL as `x'ff'`, or give them as a parameter, `t.Blob{ .bytes = "\xff" }`
```

## `write_replace`

a write replaces rows (REPLACE).

```
error[write_replace]: a write replaces rows (REPLACE)
 --> src/orders.ts:3:15
  |
2 | export function handle(ctx, db) {
3 |   db.execute("REPLACE INTO stock (id, n) VALUES (?1, ?2)", [ctx.id, 5], {});
  |               ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ deletes the rows it collides with
  |
  = in: [handle] .place_order
  = why: REPLACE, INSERT OR REPLACE and UPDATE OR REPLACE delete every row the new one collides with, and SQLite counts none of the rows they delete, so neither `{ rows }` nor the server can see them
  = help: write an upsert, which changes the one row it names, and say its row: `db.execute("INSERT INTO stock (id, n) VALUES (?1, ?2) ON CONFLICT (id) DO UPDATE SET n = excluded.n", [ctx.id, n], { rows: 1 });`
In a Zig file the help is: write an upsert, which changes the one row it names, and say its row: `db.execute("INSERT INTO stock (id, n) VALUES (?1, ?2) ON CONFLICT (id) DO UPDATE SET n = excluded.n", .{ ctx.id, n }, .{ .rows = 1 });`
```

## `query_all_without_limit`

a `db.queryAll` has no `LIMIT`.

```
error[query_all_without_limit]: a `db.queryAll` has no `LIMIT`
 --> src/orders.ts:3:19
  |
2 | export function prefetch(ctx, db) {
3 |   return { lines: db.queryAll("SELECT id FROM lines WHERE order_id = ?1", [ctx.id]) };
  |                   ^^^^^^^^^^^ nothing says how long this list may be
  |
  = in: [prefetch] .get_order
  = why: a table grows, and a list with no fixed length grows with it until its rows are more than an action may read: it works for a year, and then fails for everybody
  = help: end the SQL with the most rows it may give, as a number: `ORDER BY id LIMIT 50`. Rows past it are not read, so where they are to be seen the page asks for the next ones: `framework/guide/pagination.md`. An action that acts on every row asks for one more than it takes, and refuses when it comes. One row, a COUNT among them, is `db.query`
In a Zig file the help is: end the SQL with the most rows it may give, as a number: `ORDER BY id LIMIT 50`, the number `query_all` is given before it. Rows past it are not read, so where they are to be seen the page asks for the next ones: `framework/guide/pagination.md`. One row, a COUNT among them, is `query`
```

## `query_all_limit_not_number`

a `LIMIT` is not a number written out.

```
error[query_all_limit_not_number]: a `LIMIT` is not a number written out
 --> src/orders.ts:3:71
  |
2 | export function prefetch(ctx, db) {
3 |   return { lines: db.queryAll("SELECT id FROM lines ORDER BY id LIMIT ?1", [50]) };
  |                                                                       ^^ worked out when it runs
  |
  = in: [prefetch] .get_order
  = why: a table grows, and a list with no fixed length grows with it until its rows are more than an action may read: it works for a year, and then fails for everybody
  = help: write the number in the SQL: `LIMIT 50`. When a page asks for more or fewer, write the most it may ask for, and leave out in the [handle] or the [render] what it did not
```

## `query_used_as_list`

one row is used as a list.

```
error[query_used_as_list]: one row is used as a list
 --> src/orders.ts:8:34
  |
7 | export function render(ctx, page) {
8 |   page.html(ctx.prefetched.lines.map(line).join(""), {});
  |                                  ^^^ a list's method, and `lines` is one row
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .get_order
  |    ^^^^^^^^^^^^^^^^^^^^^ its queries are here
  |
  = in: [render] .get_order
  = why: `db.query` gives one row, or null when it finds none, and neither has this method: the call would throw each time
  = help: read a list with `db.queryAll` in the [prefetch], its SQL ending with the most rows it may give: `lines: db.queryAll("SELECT ... LIMIT 50", [])`
```

## `sql_column_unknown`

SQL names a column that is not there.

```
error[sql_column_unknown]: SQL names a column that is not there
 --> src/orders.ts:3:40
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("SELECT id, totl FROM orders WHERE id = ?1", [ctx.id]) };
  |                                        ^^^^ no column `totl`; there is `orders.total`
  |
  = in: [prefetch] .get_order
  = why: the server runs this SQL on the tables `schema.sql` makes, where SQLite refuses it: whatever runs it would fail, each time
  = help: name a column the table has. A new column is made in `schema.sql` and in a migration: `framework/guide/changing-a-live-site.md`, "Change a table"
          `orders`, last changed by 0001_initial.sql, has: id, total, state
```

## `sql_table_unknown`

SQL names a table that is not there.

```
error[sql_table_unknown]: SQL names a table that is not there
 --> src/orders.ts:3:44
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("SELECT id FROM receipts WHERE id = ?1", [ctx.id]) };
  |                                            ^^^^^^^^ no table `receipts`
  |
  = in: [prefetch] .get_order
  = why: the server runs this SQL on the tables `schema.sql` makes, where SQLite refuses it: whatever runs it would fail, each time
  = help: name a table the project has. A new table is made in `schema.sql` and in a migration: `framework/guide/changing-a-live-site.md`, "Change a table"
          The tables are: orders, stock
```

## `sql_not_prepared`

SQL that SQLite cannot run on the project's tables.

```
error[sql_not_prepared]: SQL that SQLite cannot run on the project's tables
 --> src/orders.ts:3:44
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("SELECT id FORM orders WHERE id = ?1", [ctx.id]) };
  |                                            ^^^^^^ SQLite's words: near "orders": syntax error
  |
  = in: [prefetch] .get_order
  = why: the server runs this SQL on the tables `schema.sql` makes, where SQLite refuses it: whatever runs it would fail, each time
  = help: correct the statement; or, when SQLite's words are about a view or a trigger the statement uses, correct that in `schema.sql` and in a migration
          `orders`, last changed by 0001_initial.sql, has: id, total, state
```

## `sql_clock_read`

a handler's SQL reads the clock.

```
error[sql_clock_read]: a handler's SQL reads the clock
 --> src/orders.ts:3:67
  |
2 | export function prefetch(ctx, db) {
3 |   return { late: db.queryAll("SELECT id FROM orders WHERE state < CURRENT_TIMESTAMP LIMIT 5", []) };
  |                                                                   ^^^^^^^^^^^^^^^^^ `CURRENT_TIMESTAMP` reads the clock
  |
  = in: [prefetch] .get_order
  = why: a handler run again on the same action (a live page, a replay, a test) must give the same answer, and a write run again from the log must write the same row; the server refuses this SQL too
  = help: pass the action's time, `ctx.now`, as a parameter: `db.query("SELECT id FROM orders WHERE due_at < ?1", [ctx.now])`. It is in milliseconds; as SQLite writes a time it is `datetime(?1 / 1000, 'unixepoch')`
In a Zig file the help is: pass the action's time, `ctx.now`, as a parameter: `"SELECT id FROM orders WHERE due_at < ?1 LIMIT 50", .{ctx.now}`. It is in milliseconds; as SQLite writes a time it is `datetime(?1 / 1000, 'unixepoch')`
In a Rust file the help is: pass the action's time, `ctx.now`, as a parameter: `db.query_all("SELECT id FROM orders WHERE due_at < ?1 LIMIT 50", params![ctx.now])`. It is in milliseconds; as SQLite writes a time it is `datetime(?1 / 1000, 'unixepoch')`
```

## `sql_randomness_drawn`

a handler's SQL draws randomness.

```
error[sql_randomness_drawn]: a handler's SQL draws randomness
 --> src/orders.ts:3:62
  |
2 | export function prefetch(ctx, db) {
3 |   return { some: db.queryAll("SELECT id FROM orders ORDER BY random() LIMIT 5", []) };
  |                                                              ^^^^^^ `random` draws randomness
  |
  = in: [prefetch] .get_order
  = why: a handler run again on the same action (a live page, a replay, a test) must give the same answer, and a write run again from the log must write the same row; the server refuses this SQL too
  = help: draw it with `ctx.random` and pass it as a parameter: `db.execute("INSERT INTO codes (code) VALUES (?1)", [ctx.random.int("code", 1000000)], {})`. For rows in a random order, read them and choose with `ctx.random` in the [handle]
In a Zig file the help is: draw it with `ctx.random` and pass it as a parameter: `db.execute("INSERT INTO codes (code) VALUES (?1)", .{ctx.random.int("code", 1000000)}, .{})`. For rows in a random order, read them and choose with `ctx.random` in the [handle]
In a Rust file the help is: draw it with `ctx.random` and pass it as a parameter: `db.execute("INSERT INTO codes (code) VALUES (?1)", params![ctx.random.int("code", 1000000)], Written::default());` For rows in a random order, read them and choose with `ctx.random` in the [handle]
```

## `sql_values_count`

a call gives its SQL more or fewer values than the SQL has parameters.

```
error[sql_values_count]: a call gives its SQL more or fewer values than the SQL has parameters
 --> src/orders.ts:3:19
  |
2 | export function prefetch(ctx, db) {
3 |   return { order: db.query("SELECT total FROM orders WHERE id = ?1", []) };
  |                   ^^^^^^^^ its SQL has 1 parameter and it gives 0 values
  |
  = in: [prefetch] .get_order
  = why: the server binds one value to each parameter, `?1` to the first value of the list, and refuses a statement that is given another number
  = help: a statement has as many parameters as the highest number in it: `?3` alone makes three. Give a value for each, and none more
```

## `client_tagged_template`

a handler, a signals script or `{{ }}` in a tagged template.

```
error[client_tagged_template]: a handler, a signals script or `{{ }}` in a tagged template
 --> src/notes.ts:1:34
  |
1 | export const page = html`<button onclick="save()">Save</button>`;
  |                                  ^^^^^^^ a tagged template's markup is not read
  |
  = why: the tag function is given the template's parts and returns what it likes, so the build cannot compile or rewrite what is in them: it checks only where the template's server values go
  = help: write the page in an untagged template literal (`String.raw` is read as one)
```

## `client_literal_starts_in_tag`

a literal starts inside a tag the build cannot see.

```
error[client_literal_starts_in_tag]: a literal starts inside a tag the build cannot see
 --> src/notes.ts:1:16
  |
1 | const rest = ' onclick="save()">Save</button>';
  |                ^^^^^^^^^ after a `>` and before any `<`
  |
  = why: a literal that is not inside another's `${}` is read as starting in text; this one has a `>` before any `<`, so it starts inside a tag glued on from outside, and the build cannot tell whether this is in text or in an attribute
  = help: write the whole tag in one literal; glue pages between elements, not inside a tag
In a Zig file the help is: write the whole tag in one string; join pages between elements, not inside a tag
In a Rust file the help is: write the whole tag in one `html!`; join pages between elements, not inside a tag
```

## `client_literal_ends_in_tag`

a literal ends inside a tag.

```
error[client_literal_ends_in_tag]: a literal ends inside a tag
 --> src/notes.ts:1:35
  |
1 | const open = '<button class="save" ' + more;
  |                                   ^^ ends between attributes
  |
  = why: what follows it (glued on with `+` or by a function) is read by the browser inside the tag, where HTML escaping leaves a space, `=` and letters as they are: a value there can add attributes of its own, a `data-k-` marker among them
  = help: end the literal after the tag's `>` and write the tag whole; put a server value in a quoted attribute with `${}`
In a Zig file the help is: end the string after the tag's `>` and write the tag whole; print a server value into a quoted attribute, `title="{s}"`
In a Rust file the help is: write the tag whole in one `html!`, and put a server value in a quoted attribute: `html!["<p title=\"", title, "\">"]`
```

## `client_literal_ends_open`

a literal ends inside a value or an element it leaves open.

```
error[client_literal_ends_open]: a literal ends inside a value or an element it leaves open
 --> src/notes.ts:1:24
  |
1 | const open = '<p title="' + title + '">x</p>';
  |                        ^^^^ ends in a "..." value
  |
  = why: the build reads every literal that is not inside another's `${}` as starting in text; what follows this one (glued on with `+` or by a function) is read by the browser where this one ends, so a server value glued on there, or a hole of the next literal, lands where the build did not check it: past the value's quote, or as markup where the build reads text
  = help: write the value, the element or the svg whole in one literal, and put the server's value in it with a `${}` hole
In a Zig file the help is: write the value, the element or the svg whole in one string, and print the server's value into it with `{s}`
In a Rust file the help is: write the value, the element or the svg whole in one `html!`, with the server's value a part of it
```

## `client_text_lt_starts_tag`

a `<` in a string the build cannot tell is not part of a page.

```
error[client_text_lt_starts_tag]: a `<` in a string the build cannot tell is not part of a page
 --> src/notes.ts:1:17
  |
1 | const less = "a <";
  |                 ^^^ ends right after `<`
  |
  = why: the build reads every string as a piece of a page unless the code shows it is not (compared with `===`, a `case`, searched or split by): glued before more text (with `+`, by a function, in an array that is joined), a `<` here is the start of a tag to the browser, and the letters, spaces and `=` after it, a server value's among them, which HTML escaping leaves as they are, are its name and attributes
  = help: if it is text on the page, write `&lt;` (`a &lt; b`); if it is data, compare or search with it where you write it (`c === "<"`, `s.split("<")`), however the character is written (`"\x3c"` is the same `<`); a server value never goes right after a `<`: put it in text or a quoted attribute
In a Zig file the help is: if it is text on the page, write `&lt;` (`a &lt; b`); if it is data, compare or search with it where you write it (`std.mem.eql(u8, sign, "<")`), however the character is written (`"\x3c"` is the same `<`); a server value never goes right after a `<`: put it in text or a quoted attribute
In a Rust file the help is: if it is text on the page, write `&lt;` (`a &lt; b`); if it is data, compare or search with it where you write it (`sign == "<"`), however the character is written (`"\x3c"` is the same `<`); a server value never goes right after a `<`: put it in text or a quoted attribute
```

## `client_nested_literal_changes_context`

a literal in a `${}` leaves the outer literal in another state.

```
error[client_nested_literal_changes_context]: a literal in a `${}` leaves the outer literal in another state
 --> src/notes.ts:2:25
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>${ok ? `<b title="` : ""}x</p>`, {});
  |                         ^^^^^^^^ ends in a "..." value
  |
  = why: the outer literal goes on after the `${}` as if this one ended where it began, so the build would read the rest of the page wrong
  = help: close in this literal what it opens (a quote, a tag, a comment), or move the whole element into it
In a Zig file the help is: close in this string what it opens (a quote, a tag, a comment), or move the whole element into it
In a Rust file the help is: close in this one what it opens (a quote, a tag, a comment), or move the whole element into it
```

## `client_hole_in_script_attribute`

a server value in an attribute of a `<script>`.

```
error[client_hole_in_script_attribute]: a server value in an attribute of a `<script>`
 --> src/notes.ts:2:27
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script src="${url}"></script>`, {});
  |                           ^^^^^^ a server value here
  |
  = why: a script's type and address decide what runs; the build reads them, so they are written in the literal
  = help: write the attribute without `${}`
In a Zig file the help is: write the attribute without a placeholder
In a Rust file the help is: write the attribute whole in the string
```

## `client_hole_in_plain_script`

a server value in a script that is not a signals script.

```
error[client_hole_in_plain_script]: a server value in a script that is not a signals script
 --> src/notes.ts:2:54
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="application/json">{"who":"${customer}"}</script>`, {});
  |                                                      ^^^^^^^^^^^ a server value here
  |
  = why: a script's text is code, or data its reader parses, and HTML escaping makes a value safe in neither: in a plain script the value runs as code, and in a data script (`application/json`) a quote in it ends the string
  = help: send it as a signal's first value, `sig name = ${...};` in a `<script type="kissly">`, or in a quoted `data-` attribute
In a Zig file the help is: print it into a quoted `data-` attribute, which the code reads
In a Rust file the help is: put it in a quoted `data-` attribute, which the code reads
```

## `client_hole_unquoted`

a server value in an unquoted attribute value.

```
error[client_hole_unquoted]: a server value in an unquoted attribute value
 --> src/notes.ts:2:27
  |
1 | export function render(ctx, page) {
2 |   page.html(`<input value=${draft}>`, {});
  |                           ^^^^^^^^ not in quotes
  |
  = why: HTML escaping leaves a space, `=` and letters as they are, so a visitor's text there becomes attributes or a tag of its own, a `data-k-` marker among them, and the build cannot know what the browser will read
  = help: quote the value: `name="${...}"`
In a Zig file the help is: quote the value: `name="{s}"`
In a Rust file the help is: quote the value: `html!["<p title=\"", title, "\">"]`
```

## `client_hole_in_tag`

a server value inside a tag.

```
error[client_hole_in_tag]: a server value inside a tag
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p ${attributes}>x</p>`, {});
  |                 ^^^^^^^^^^^^^ a server value between attributes
  |
  = why: HTML escaping leaves a space, `=` and letters as they are, so a visitor's text there becomes attributes or a tag of its own, a `data-k-` marker among them, and the build cannot know what the browser will read
  = help: write the tag and its attributes in the literal and put the value in a quoted attribute; to choose attributes, choose between whole literals: `${cond ? ` hidden` : ""}`
In a Zig file the help is: write the tag and its attributes in the string and put the value in a quoted attribute; to choose attributes, choose between whole strings at the print: `.{if (hidden) " hidden" else ""}`
In a Rust file the help is: write the tag and its attributes in the string and put the value in a quoted attribute; to choose attributes, choose between whole strings in the tag: `if hidden { html![" hidden"] } else { html![] }`
```

## `client_hole_in_comment`

a server value in a comment.

```
error[client_hole_in_comment]: a server value in a comment
 --> src/notes.ts:2:19
  |
1 | export function render(ctx, page) {
2 |   page.html(`<!-- ${note} -->`, {});
  |                   ^^^^^^^ a server value in a comment
  |
  = why: HTML escaping leaves `-` and letters as they are: text at a comment's start can make the engine's own `<!--k:...-->` marker, or end the comment
  = help: leave the value out of the comment
```

## `client_marker_comment`

a comment in the engine's own form.

```
error[client_marker_comment]: a comment in the engine's own form
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p><!--k:1-->x</p>`, {});
  |                 ^^^^^^ `<!--k:` or `<!--/k`
  |
  = why: `<!--k:...-->` and `<!--/k-->` are the markers the build writes for `{{ }}`
  = help: write the comment another way
```

## `client_markup_declaration`

a `<!...>`, `<?...>` or `</...>` that is neither a comment, the doctype nor a tag.

```
error[client_markup_declaration]: a `<!...>`, `<?...>` or `</...>` that is neither a comment, the doctype nor a tag
 --> src/notes.ts:2:19
  |
1 | export function render(ctx, page) {
2 |   page.html(`<svg><![CDATA[ a < b ]]></svg>`, {});
  |                   ^^^^^^^^^ a CDATA section
  |
  = why: a browser reads `<![CDATA[` as a section that runs to `]]>` inside <svg> and <math> and as a comment that ends at the first `>` everywhere else, so what follows it, a server value among it, is markup in one reading and text in the other; the other forms are comments to today's browsers and may be more to the next. The build does not guess which reading a browser takes
  = help: in an svg pasted from a file, delete the first line (`<?xml ... ?>`) and every `<![CDATA[` and `]]>` (keep what is between them, with `<` as `&lt;` and `&` as `&amp;`): a browser needs none of them in a page. Elsewhere, write a comment as `<!-- ... -->`, and a `<` that is text as `&lt;`
```

## `client_plaintext`

a <plaintext> element.

```
error[client_plaintext]: a <plaintext> element
 --> src/notes.ts:2:29
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>The log:</p><plaintext>`, {});
  |                             ^^^^^^^^^^ nothing after it is markup
  |
  = why: after <plaintext> a browser reads the rest of the page as text, or as markup inside <svg> and <math>: the build cannot place anything that follows it
  = help: show text in a <pre>, with `<` written `&lt;`
```

## `client_raw_text_read_two_ways`

an element whose content is read two ways.

```
error[client_raw_text_read_two_ways]: an element whose content is read two ways
 --> src/notes.ts:2:22
  |
1 | export function render(ctx, page) {
2 |   page.html(`<select><xmp><option title="</xmp>${label}</option></select>`, {});
  |                      ^^^^^ the content of <xmp>
  |
  = why: a browser reads the content of <style>, <script>, <textarea>, <title>, <xmp>, <iframe>, <noembed>, <noframes> and <noscript> as text in most places and as markup in others (inside <svg> and <math>, in a <select>, a <noscript> read without scripts). The build does not guess where this one stands: its content must be safe read both ways, and read as markup this one holds a handler, a script or a marker, does not end where its text ends, or puts a server value where markup's rules do not allow one
  = help: keep handlers, scripts and markers out of it, close every tag, comment and quote in it, put server values in its text or in quoted values, and write a `<` that is text as `&lt;` (in <textarea> and <title>) or leave it out
```

## `client_live_in_noscript`

a handler, `{{ }}`, script or marker inside <noscript>.

```
error[client_live_in_noscript]: a handler, `{{ }}`, script or marker inside <noscript>
 --> src/notes.ts:2:24
  |
1 | export function render(ctx, page) {
2 |   page.html(`<noscript><button onclick="go()">x</button></noscript>`, {});
  |                        ^^^^^^^ inside <noscript>
  |
  = why: its content shows only where no script runs, and the engine reads it as markup in an arriving page but the browser as text in the document
  = help: put the live part outside the <noscript>
```

## `client_framework_attribute`

an attribute in the framework's names.

```
error[client_framework_attribute]: an attribute in the framework's names
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p data-k-a-1>x</p>`, {});
  |                 ^^^^^^^^^^ `data-k-a-1`
  |
  = why: `data-k-` attributes are the markers the build writes, and the engine binds every one it finds; `data-engine` is the framework's too
  = help: name `data-k-a-1` another way
```

## `client_script_type_encoded`

a character reference in a script's type.

```
error[client_script_type_encoded]: a character reference in a script's type
 --> src/notes.ts:2:28
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="&#107;issly">sig n = 1;</script>`, {});
  |                            ^^^^^^ encoded
  |
  = why: the browser decodes it (`&#107;issly` is `kissly`); the build takes a signals script by its type as written, and would leave this one in the page unread
  = help: write the type as plain text
```

## `client_answer_script`

a script of type engine-answer.

```
error[client_answer_script]: a script of type engine-answer
 --> src/notes.ts:2:14
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="engine-answer">x</script>`, {});
  |              ^^^^^^^ the server's own
  |
  = why: the server appends the one answer script of a document
  = help: remove it; send `js` and `signals` items from the render
In a Zig file the help is: remove it; call `page.run` and `page.sig` from the render
In a Rust file the help is: remove it; call `page.run` and `page.sig` from the render
```

## `client_engine_script`

the engine's script element, written by hand.

```
error[client_engine_script]: the engine's script element, written by hand
 --> src/notes.ts:2:20
  |
1 | export function render(ctx, page) {
2 |   page.html(`<head><script src="/engine-1f.js"></script></head>`, {});
  |                    ^^^^^^^ the build's own
  |
  = why: the build writes the engine's script element after <head>, with the digest of the engine it built
  = help: remove it
```

## `client_failure_element`

a handler or `{{ }}` on the element of id engine-failure.

```
error[client_failure_element]: a handler or `{{ }}` on the element of id engine-failure
 --> src/notes.ts:2:39
  |
1 | export function render(ctx, page) {
2 |   page.html(`<div id="engine-failure" onclick="go()"></div>`, {});
  |                                       ^^^^^^^ the failure notice's element
  |
  = why: the framework swaps its failure notice into that element
  = help: put the handler or `{{ }}` on an element inside or beside it
```

## `client_inline_script`

an inline <script> the page's policy refuses.

```
error[client_inline_script]: an inline <script> the page's policy refuses
 --> src/notes.ts:2:54
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="start()">Start</button><script>function start() {}</script>`, {});
  |                                                      ^^^^^^^^ runs nowhere
  |
  = why: this project writes the client's syntax (a handler, a `{{ }}`, a signals script or `js`), so its pages load the engine and are sent with a strict content security policy (no inline script): the browser will not run this and logs an error at every load
  = help: move it to a file of `assets/` and load it with `<script src="/assets/...">`, or write it as a signals script, `<script type="kissly">`
```

## `client_sig_in_plain_script`

a `sig` in a plain <script>.

```
error[client_sig_in_plain_script]: a `sig` in a plain <script>
 --> src/notes.ts:2:14
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script>sig n = 1;</script>`, {});
  |              ^^^^^^^^ not a signals script
  |
  = why: the page's policy refuses an inline script; a signals script carries a type the browser does not run, and the build compiles it
  = help: write `<script type="kissly">`
```

## `client_script_not_closed`

a signals script is not closed in its literal.

```
error[client_script_not_closed]: a signals script is not closed in its literal
 --> src/notes.ts:2:14
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n = 1;`, {});
  |              ^^^^^^^ ends before `</script>`
  |
  = why: the build compiles a signals script from one literal; the rest is glued on with `+` or comes from another function, so the build cannot take the script out of the page
  = help: open and close the script in one string or template literal; glue the page around it, not through it
In a Zig file the help is: open and close the script in one string; join the page around it, not through it
In a Rust file the help is: open and close the script in one `html!`; join the page around it, not through it
```

## `client_value_outside_sig`

`value(...)` in an attribute.

```
error[client_value_outside_sig]: `value(...)` in an attribute
 --> src/notes.ts:2:24
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p title="${value(title)}">x</p>`, {});
  |                        ^^^^^^^^^^^^^^^ the SDK has no `value`
  |
  = why: `value` was the SDK's encoder of a signal's first value, which the build now writes itself; what it returned was JSON, whose own `"` ends an attribute
  = help: write the server value itself in the attribute, `title="${x}"`, and take `value` out of the file's import
```

## `client_srcdoc`

a server value or `{{ }}` in `srcdoc`.

```
error[client_srcdoc]: a server value or `{{ }}` in `srcdoc`
 --> src/notes.ts:2:30
  |
1 | export function render(ctx, page) {
2 |   page.html(`<iframe srcdoc="${preview}"></iframe>`, {});
  |                              ^^^^^^^^^^ a server value in a page of its own
  |
  = why: `srcdoc` is a whole page of the same origin: the browser decodes the attribute and reads its text as markup again, so a visitor's text there is tags and scripts the build never read
  = help: write `srcdoc` as fixed text, or serve the page from a route and name it in `src`
```

## `client_script_type_not_exact`

a signals script whose type is not exactly `kissly`.

```
error[client_script_type_not_exact]: a signals script whose type is not exactly `kissly`
 --> src/notes.ts:2:28
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="Kissly">sig n = 1;</script>`, {});
  |                            ^^^^^^ not `type="kissly"`
  |
  = why: the build takes a signals script by its type as written, lower case and without spaces; this one it would leave in the page, and its signals would not exist
  = help: write `<script type="kissly">`
```

## `client_script_comment_open`

`<!--` inside a script.

```
error[client_script_comment_open]: `<!--` inside a script
 --> src/notes.ts:2:46
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="application/json"><!-- {"a": 1} --></script>`, {});
  |                                              ^^^^ `<!--` in a script's content
  |
  = why: after `<!--` a browser reads a script otherwise than the build does: a later `<script` there makes the next `</script>` part of the script's text, so the script goes on past where the build read its end, and the markup after it, a server value's place among it, is read as something else. The build does not follow that reading; it refuses what begins it, in a script of any type, with or without `src`
  = help: delete the `<!--` (and its `-->`): no browser needs a script's content hidden in a comment; in a string or in JSON, write the `<` as `\u003c`
```

## `client_print_name_left`

an expression in one pair of braces, where a print writes the page's text.

```
error[client_print_name_left]: an expression in one pair of braces, where a print writes the page's text
 --> src/notes.zig:2:69
  |
1 | pub fn render(ctx: Context, page: *t.Page) !void {
2 |     try page.html(try std.fmt.allocPrint(ctx.arena, "<h1>{s}</h1><p>{{count}}</p>", .{t.escape(ctx.title)}), .{});
  |                                                                     ^^^^^^^^^ a visitor reads `{count}`
  |
  = why: a print writes `{{` as one `{`, and `}}` as one `}`: a `{{ }}` in its text is one pair of braces on the page, which shows no signal
  = help: to show a signal in a print, write each brace twice, `{{{{count}}}}`, or write this part of the page in a plain string, where `{{count}}` is as it is. If the braces are meant to be seen, print them as a value: `{s}` here, and `"{count}"` among the print's values
In a Rust file the help is: write the page with `html![..]`, where a brace is a brace and a binding is `{{ }}`; braces that are meant to be read go in by a value
```

## `client_placeholder_not_printed`

a print's braces, in a page's text that no print is seen to take.

```
error[client_placeholder_not_printed]: a print's braces, in a page's text that no print is seen to take
 --> src/notes.zig:1:18
  |
1 | const row = "<li>{s}</li>";
  |                  ^^^ `{s}` is only text here
  |
  = why: the build checks where a print puts each value in a page. It sees that a text is a print's when the text is written at the call, in a `const` of this file or of one it imports, or as a `++` of those; here it sees no print, so either the page shows these braces or a value goes where nothing checked its place
  = help: put the text at the print: `writer.print("<p>{s}</p>", .{text})`. In a text that is not printed, a signal is shown with two braces, `{{count}}`; in the text of a print, every brace of these is written twice
```

## `client_import_leaves_project`

an import of a file that is not the project's own.

```
error[client_import_leaves_project]: an import of a file that is not the project's own
 --> src/notes.ts:1:24
  |
1 | import { layout } from "../../shared/layout.ts";
  |                        ^^^^^^^^^^^^^ outside the project
  |
  = why: the build reads every file the handlers import, and the handlers that run are a copy under `framework/run/` of exactly the files it read; a file outside the project's directory, in `node_modules/` or in `framework/` is not one of them, and the import would fail when the server starts
  = help: import it by a package's name (`node_modules` is found from the copy), or keep the file inside the project's directory
In a Zig file the help is: keep the file inside the project's directory
```

## `client_import_alias`

an import the build cannot follow.

```
error[client_import_alias]: an import the build cannot follow
 --> src/notes.ts:1:24
  |
1 | import { layout } from "#lib/layout";
  |                        ^^^^^ a `#` import
  |
  = why: the build follows each import to the file and reads it, so that every page's code is code it checked; this name is resolved from configuration (a `package.json`'s `imports`, a URL, the file system's root), which the build does not read
  = help: import the project's own file by its relative path (`./lib/layout.ts`), and a package by its name
In a Zig file the help is: import the project's own file by its path from this one, `@import("layout.zig")`
```

## `client_import_not_found`

an import of a file that is not there.

```
error[client_import_not_found]: an import of a file that is not there
 --> src/notes.ts:1:24
  |
1 | import { layout } from "./layuot.ts";
  |                        ^^^^^^^^^ no file for `src/layuot.ts`
  |
  = why: the build tried the names the loader tries (the path as written, `x.ts` for `x.js`, `.ts` and `.js` added to a path without one, a directory's `index`) and none is a file
  = help: check the path against the file's name; an import is relative to the file it is written in
In a Zig file the help is: write that file, or check the path against the file's name; a file that a plugin asks for and does not bring, its `yours.zig`, is yours to write, and the plugin's `PLUGIN.md` says what goes in it
```

## `client_import_no_grammar`

an import of a file the build does not read.

```
error[client_import_no_grammar]: an import of a file the build does not read
 --> src/notes.ts:1:23
  |
1 | import { chart } from "./chart.tsx";
  |                       ^^^^^^^^ `src/chart.tsx`
  |
  = why: the build reads TypeScript and JavaScript (`.ts`, `.mts`, `.cts`, `.js`, `.mjs`, `.cjs`) and copies what it read to where the handlers run; a `.tsx`, a `.jsx`, a `.json` or any other file it does not read, and code or text from it would reach a page unchecked
  = help: write the file as `.ts` (markup is written in template literals, not JSX); data goes in a `.ts` file as `export const`, or is read from the database
In a Zig file the help is: write what it holds as a `pub const` of a `.zig` file, or read it from the database
```

## `client_import_not_literal`

an `import()` or `require()` of a path worked out when the code runs.

```
error[client_import_not_literal]: an `import()` or `require()` of a path worked out when the code runs
 --> src/notes.ts:2:22
  |
1 | export async function report(name: string) {
2 |   return await import("./reports/" + name + ".ts");
  |                      ^^^^^^^^^^^^ not one plain string
  |
  = why: the build follows each import to the file and reads it; a path made when the code runs can name a file the build never read
  = help: write the path as one string (`await import("./report.ts")`); to choose between files, write one `import()` for each and choose between those
```

## `client_tsconfig_paths`

`paths` or `baseUrl` in a `tsconfig.json`.

```
error[client_tsconfig_paths]: `paths` or `baseUrl` in a `tsconfig.json`
 --> tsconfig.json:3:5
  |
2 |   "compilerOptions": {
3 |     "paths": { "@lib/*": ["./src/lib/*"] }
  |     ^^^^^^^ `paths` gives imports other meanings
  |
  = why: with it the loader finds a project file under a name that reads as a package's (`@lib/layout`), and the build, which follows relative paths only, would never read that file
  = help: delete `paths` and import the project's files by their relative paths
```

## `client_attribute_duplicate`

an attribute twice on one tag.

```
error[client_attribute_duplicate]: an attribute twice on one tag
 --> src/notes.ts:2:22
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="a()" onclick="b()">x</button>`, {});
  |                      ^^^^^^^ `onclick` again
  |
  = why: the browser keeps the first and drops the rest; the build would mark both. Across literals too: an attribute in a `${...}` of a tag is on that tag
  = help: write `onclick` once; choose between two values inside the one attribute, or between two literals in one `${...}`
In a Zig file the help is: write `onclick` once; choose between two values inside the one attribute, or between two strings for one placeholder
In a Rust file the help is: write `onclick` once; choose between two values inside the one attribute, or between two `html!` in one place
```

## `client_handler_unquoted`

a handler's value is not quoted.

```
error[client_handler_unquoted]: a handler's value is not quoted
 --> src/notes.ts:2:22
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick=go()>x</button>`, {});
  |                      ^^^^^^^ `onclick` unquoted
  |
  = why: the build reads a handler's value from its quotes to its quotes
  = help: write `onclick="..."`
```

## `client_handler_not_closed`

a handler is not closed in its literal.

```
error[client_handler_not_closed]: a handler is not closed in its literal
 --> src/notes.ts:1:25
  |
1 | const button = '<button onclick="save(' + id + ')">Save</button>';
  |                         ^^^^^^^ `onclick` goes on in another literal
  |
  = why: the build compiles a handler from the text of one literal, and this one ends inside the handler's quotes: the browser would hand the engine a text the build never saw
  = help: write the whole `onclick` handler in one literal
```

## `client_hole_in_handler`

a server value inside a handler.

```
error[client_hole_in_handler]: a server value inside a handler
 --> src/notes.ts:2:36
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="save(${id})">x</button>`, {});
  |                                    ^^^^^ in `onclick`
  |
  = why: a piece is compiled once for every request and found in the page by its text; with a server value in it, its text changes per request and no compiled function has it. In TypeScript a `${` of the client code's own opens such a value in the string
  = help: put it in a `sig` (`sig x = ${x};`) or in a `data-` attribute and read `this.dataset`; for the client code's own `${` write `\${`, and use `onclick` with fixed text
In a Zig file the help is: print it into a quoted `data-` attribute and read `this.dataset`; the client code's own braces are written twice in a print. Use `onclick` with fixed text
In a Rust file the help is: put it in a quoted `data-` attribute and read `this.dataset`; write `onclick` with fixed text
```

## `client_hole_in_binding`

a server value inside `{{ }}`.

```
error[client_hole_in_binding]: a server value inside `{{ }}`
 --> src/notes.ts:2:27
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{count + ${base}}}</p>`, {});
  |                           ^^^^^^^ a server value here
  |
  = why: a piece is compiled once for every request and found in the page by its text; with a server value in it, its text changes per request and no compiled function has it
  = help: put it in a `sig` (`sig x = ${x};`) or in a `data-` attribute and read `this.dataset`
In a Zig file the help is: print it into a quoted `data-` attribute and read `this.dataset`
In a Rust file the help is: put it in a quoted `data-` attribute and read `this.dataset`
```

## `client_hole_in_script`

a server value inside a signals script's code.

```
error[client_hole_in_script]: a server value inside a signals script's code
 --> src/notes.ts:3:23
  |
2 |   page.html(`<script type="kissly">sig n = 1;
3 | function f() { return ${limit}; }</script>`, {});
  |                       ^^^^^^^^ a server value here
  |
  = why: a piece is compiled once for every request and found in the page by its text; with a server value in it, its text changes per request and no compiled function has it. In TypeScript a backtick or `${` of the client code's own ends the string or opens such a value
  = help: put it in a `sig` (`sig x = ${x};`) or in a `data-` attribute and read `this.dataset`; for the client code's own write \` and `\${`, or build that string with `+`
In a Zig file the help is: print it into a quoted `data-` attribute and read `this.dataset`; the client code's own braces are written twice in a print
In a Rust file the help is: put it in a quoted `data-` attribute and read `this.dataset`, or make it a signal's first value: `html!["<script type=\"kissly\">sig name = ", name, ";</script>"]`
```

## `client_hole_beside_binding`

a server value beside `{{ }}` in one value.

```
error[client_hole_beside_binding]: a server value beside `{{ }}` in one value
 --> src/notes.ts:2:37
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p title="{{greeting}} ${who}">x</p>`, {});
  |                                     ^^^^^^ a server value in a bound value
  |
  = why: the engine works a bound value out whole from what the build read; the server's part changes per request and is not in it, so the engine would write over it
  = help: make the whole value one `{{ }}` and give it the server's part through a `data-` attribute: `title="{{greeting + this.dataset.name}}" data-name="${person}"`
In a Zig file the help is: make the whole value one `{{ }}` and give it the server's part through a `data-` attribute: `title="{{greeting + this.dataset.name}}" data-name="..."`
In a Rust file the help is: make the whole value one `{{ }}` and give it the server's part through a `data-` attribute: `title="{{greeting + this.dataset.name}}" data-name="..."`
```

## `client_binding_not_closed`

`{{` is not closed in its literal.

```
error[client_binding_not_closed]: `{{` is not closed in its literal
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{count + 1</p>`, {});
  |                 ^^ no `}}` after it
  |
  = why: the build compiles a `{{ }}` from one literal, and this one has no `}}` after it
  = help: close it with `}}` in the same literal
```

## `client_binding_in_tag`

`{{ }}` in a tag, outside an attribute's value.

```
error[client_binding_in_tag]: `{{ }}` in a tag, outside an attribute's value
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p {{shown}}>x</p>`, {});
  |                 ^^^^^^^^^ read as an attribute's name
  |
  = why: the browser reads it as an attribute's name
  = help: put it in a quoted value: `name="{{...}}"`
```

## `client_binding_unquoted`

`{{ }}` in an unquoted value.

```
error[client_binding_unquoted]: `{{ }}` in an unquoted value
 --> src/notes.ts:2:23
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p title={{t}}>x</p>`, {});
  |                       ^^^^^ `title` unquoted
  |
  = why: the build reads an attribute's value from its quotes to its quotes; unquoted, the browser ends it at the first space
  = help: write `title="{{...}}"`
```

## `client_binding_quote_ends`

an attribute's quote ends inside `{{ }}`.

```
error[client_binding_quote_ends]: an attribute's quote ends inside `{{ }}`
 --> src/notes.ts:2:30
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p title="{{a ? "x" : "y"}}">z</p>`, {});
  |                              ^^^ `title` ends here
  |
  = why: the browser ends the value at its closing quote, in the middle of the expression
  = help: use the other quote inside the expression, or write it as `&quot;`
```

## `client_binding_attribute_not_closed`

a bound value is not closed in its literal.

```
error[client_binding_attribute_not_closed]: a bound value is not closed in its literal
 --> src/notes.ts:1:15
  |
1 | const p = '<p title="{{t}}' + more + '">x</p>';
  |               ^^^^^ `title` goes on in another literal
  |
  = why: the engine works a bound value out whole from what the build read, and this one goes on in another literal
  = help: write the whole `title` in one literal
```

## `client_binding_in_title`

`{{ }}` in <title>.

```
error[client_binding_in_title]: `{{ }}` in <title>
 --> src/notes.ts:2:21
  |
1 | export function render(ctx, page) {
2 |   page.html(`<title>{{heading}}</title>`, {});
  |                     ^^^^^^^^^^^ in <title>
  |
  = why: the engine fills the body only, and an arriving page's body only is read
  = help: set `document.title` from a handler or a function
```

## `client_binding_breaks_markup`

a `<` inside `{{ }}` starts a tag.

```
error[client_binding_breaks_markup]: a `<` inside `{{ }}` starts a tag
 --> src/notes.ts:2:21
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{a <b}}</p>`, {});
  |                     ^^^^ a tag starts here
  |
  = why: the browser reads `<` followed by a letter, `/` or `!` in text as markup, so the `{{ }}` it hands the engine is cut there
  = help: write the comparison with a space after `<`, or as `&lt;`
```

## `client_binding_not_whole`

a property is shown from one `{{ }}` and something more.

```
error[client_binding_not_whole]: a property is shown from one `{{ }}` and something more
 --> src/notes.ts:2:28
  |
1 | export function render(ctx, page) {
2 |   page.html(`<input value="n: {{n}}">`, {});
  |                            ^^^^^^^^ `value` is not one `{{ }}`
  |
  = why: the attribute is a property of the element, not text: the engine sets it from one value
  = help: write `value="{{expression}}"`
```

## `client_binding_not_one_expression`

`{{ }}` holds more than one expression.

```
error[client_binding_not_one_expression]: `{{ }}` holds more than one expression
 --> src/notes.ts:2:17
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{a); (b}}</p>`, {});
  |                 ^^^^ not one expression
  |
  = why: a `{{ }}` is worked out to one value
  = help: write one expression; a statement goes in a function of the signals script
```

## `client_character_reference`

a character reference the build does not decode.

```
error[client_character_reference]: a character reference the build does not decode
 --> src/notes.ts:2:37
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="go('a &copy; b')">x</button>`, {});
  |                                     ^^^^^^ unknown here
  |
  = why: the engine finds a piece by the text the browser decodes; the build decodes `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;` and numeric references only
  = help: write the character itself, or one of those
```

## `client_backslash`

a backslash in client code inside a string.

```
error[client_backslash]: a backslash in client code inside a string
 --> src/notes.ts:2:35
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="go(/\d+/)">x</button>`, {});
  |                                   ^^ read as an escape
  |
  = why: the server's language reads a backslash in a string as an escape and drops it in silence (`\S` is `S`), so the browser would run other code than the page shows
  = help: write the client code without a backslash (`new RegExp` from a `data-` attribute, a character class), or move it to a file of `assets/`
```

## `client_mirror_not_bound`

a control sets a signal from its value and does not show it.

```
error[client_mirror_not_bound]: a control sets a signal from its value and does not show it
 --> src/notes.ts:2:67
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig draft = "";</script><input oninput="draft = this.value">`, {});
  |                                                                   ^^^^^^^ sets `draft`
  |
  = why: the control and the signal must have one owner: when the server's page arrives the engine writes the control from the signal, and a control that shows something else can show one value and send another
  = help: write `value="{{draft}}"` on this control (`<textarea>{{draft}}</textarea>`, or `checked="{{draft}}"` for `this.checked`)
```

## `client_mirror_unchecked`

a control that sets a signal is not whole in its literal.

```
error[client_mirror_unchecked]: a control that sets a signal is not whole in its literal
 --> src/notes.ts:1:62
  |
1 | const input = '<script type="kissly">sig draft = "";</script><input oninput="draft = this.value"' + rest;
  |                                                              ^^^^^^ sets `draft`
  |
  = why: the build checks that a control that sets a signal from its value shows it, and this control goes on in another literal
  = help: write the whole control, with `value="{{draft}}"`, in one literal
```

## `client_binding_reads_no_signal`

a `{{ }}` that reads no signal.

```
error[client_binding_reads_no_signal]: a `{{ }}` that reads no signal
 --> src/notes.ts:2:23
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>Hello {{first_name}}</p>`, {});
  |                       ^^^^^^^^^^^^^^ no `sig` or script's function is read here
  |
  = why: a `{{ }}` is worked out again when a signal it reads changes, and the build replaces it with a marker for the engine: one that reads no signal and no function of a signals script never changes, and braces meant for another program (a mail merge, a template shown as text) would be erased
  = help: declare the signal in this file (`sig name = ...;` in a `<script type="kissly">`). A page that is not for a browser (a mail a worker sends) belongs in a file no render imports, which the build does not read as a page. For braces a browser is to show as text, write `&#123;&#123;` and `&#125;&#125;`. Braces another program must find as they are (a mail's merge tag) cannot be written that way: keep them in a string of their own with no tag in it, which the build leaves as it is, and join it to the markup (`${merge}` where `const merge = "{{first_name}}"`)
In a Zig file the help is: declare the signal in this file (`sig name = ...;` in a `<script type="kissly">`). For braces a browser is to show as text, write `&#123;&#123;` and `&#125;&#125;`. Braces another program must find as they are (a mail's merge tag) cannot be written that way: keep them in a string of their own with no tag in it, which the build leaves as it is, and print it into the markup (`const merge = "{{first_name}}"`)
In a Rust file the help is: declare the signal in this file (`sig name = ...;` in a `<script type="kissly">`). For braces a browser is to show as text, write `&#123;&#123;` and `&#125;&#125;`. Braces another program must find as they are (a mail's merge tag) cannot be written that way: keep them in a string of their own with no tag in it, which the build leaves as it is, and put it in the page as a value (`const MERGE: &str = "{{first_name}}"`)
```

## `client_binding_text_moved`

a `{{ }}` in text where a browser keeps no text.

```
error[client_binding_text_moved]: a `{{ }}` in text where a browser keeps no text
 --> src/notes.ts:2:66
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig total = 0;</script><table>{{total}}<tr><td>x</td></tr></table>`, {});
  |                                                                  ^^^^^^^^^ a browser moves text out of <table>
  |
  = why: text is not allowed directly inside this element: the browser moves it elsewhere and leaves the build's markers behind, so the engine would find no text to change
  = help: put the `{{ }}` in an element that holds text: a cell (`<td>`), an `<option>`, or after the element
```

## `client_binding_in_template`

a `{{ }}` inside a <template>.

```
error[client_binding_in_template]: a `{{ }}` inside a <template>
 --> src/notes.ts:2:68
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n = 0;</script><template><p>{{n}}</p></template>`, {});
  |                                                                    ^^^^^ in a template's content
  |
  = why: a template's content is no part of the page: a browser shows none of it and the engine fills nothing there, so the `{{ }}` would never change, there or in a copy of the content
  = help: write the markup where it is shown; to show it only at times, bind `hidden`: `<div hidden="{{!open}}">`
```

## `client_handler_async_returns_false`

`return false` in a handler that awaits.

```
error[client_handler_async_returns_false]: `return false` in a handler that awaits
 --> src/notes.ts:2:64
  |
1 | export function render(ctx, page) {
2 |   page.html(`<form onsubmit="await action.save_note(null, {}); return false">x</form>`, {});
  |                                                                ^^^^^^^^^^^^ returned after the event is over
  |
  = why: a handler that uses `await` is an async function: what it returns is a promise, and by the time it settles the browser has already done the event's default
  = help: call `event.preventDefault()` before the first `await`
```

## `client_sig_not_first`

a `sig` after the script's code, or inside it.

```
error[client_sig_not_first]: a `sig` after the script's code, or inside it
 --> src/notes.ts:3:1
  |
2 |   page.html(`<script type="kissly">function f() {}
3 | sig n = 1;</script>`, {});
  | ^^^^^ not in the first values
  |
  = why: a script declares its signals, then its code: the build takes the `sig`s out of the page and every signal has its first value before any of the code runs
  = help: move the `sig` to the top of the script; use `let` for a function's own variable
```

## `client_sig_not_one_name`

a `sig` declares something other than one name.

```
error[client_sig_not_one_name]: a `sig` declares something other than one name
 --> src/notes.ts:2:36
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig a = 1, b = 2;</script>`, {});
  |                                    ^^^^^ one name, one value
  |
  = why: a signal is a name and a primitive value
  = help: write one `sig name = value;` per signal
```

## `client_sig_declared_twice`

a signal is declared twice in one script.

```
error[client_sig_declared_twice]: a signal is declared twice in one script
 --> src/notes.ts:2:51
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n = 1; sig n = 2;</script>`, {});
  |                                                   ^^^^^ `n` again
  |
  = why: a page has one signal of a name
  = help: remove one declaration of `n`
```

## `client_sig_without_value`

a signal has no first value.

```
error[client_sig_without_value]: a signal has no first value
 --> src/notes.ts:2:40
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n;</script>`, {});
  |                                        ^^ `n` has none
  |
  = why: a signal starts with a value the page carries
  = help: write `sig n = value;`
```

## `client_sig_value_call`

a signal's first value is written with `value(...)`.

```
error[client_sig_value_call]: a signal's first value is written with `value(...)`
 --> src/notes.ts:2:47
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig body = ${value(note.body)};</script>`, {});
  |                                               ^^^^^^^^^^^^^^^^^^^ `body` is given a call of `value`, which the SDK no longer has
  |
  = why: the build encodes a signal's first value itself: it writes the value as JSON a script element can hold, so nothing is called for it. `value` was the SDK's function for that, and a function of your own named `value` is taken for it here
  = help: write the value itself, and take `value` out of the file's import:
          sig body = ${note.body};
```

## `client_sig_value_type`

a signal's first value is not a string, a boolean or a number.

```
error[client_sig_value_type]: a signal's first value is not a string, a boolean or a number
 --> src/notes.ts:2:50
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig title = ${null};</script>`, {});
  |                                                  ^^^^ `title` cannot hold this
  |
  = why: a signal holds a string, a boolean or a finite number, and its first value travels in the page as one of those
  = help: give `title` one of those: `""` for no text, or a boolean for whether there is one
```

## `client_sig_value_unfollowed`

the build does not see which value is a signal's first.

```
error[client_sig_value_unfollowed]: the build does not see which value is a signal's first
 --> src/notes.zig:3:54
  |
2 |     var buffer: [t.page_max]u8 = undefined;
3 |     const format = "<script type='kissly'>sig body = {s};</script>";
  |                                                      ^^^ its values are not written at the call, `.{ ... }`
  |
  = why: the build writes the encoding of a signal's first value round the value itself, so that no text of the server's ends the script it travels in; it has to see the value where the print is
  = help: give the print its values in place and in order, one for each placeholder: `print("... sig title = {s}; ...", .{note.title})`
In a Rust file the help is: write the page with `html![..]` and the value as one part: `html!["<script type=\"kissly\">sig name = ", name, ";</script>"]`; a value with a comma outside brackets goes in a `let` first
```

## `client_sig_not_a_value`

a signal's first value is neither a literal nor the server's.

```
error[client_sig_not_a_value]: a signal's first value is neither a literal nor the server's
 --> src/notes.ts:2:44
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig t = Date.now();</script>`, {});
  |                                            ^^^^^^^^^^ `t` is worked out
  |
  = why: a first value travels in the page as data and no code is run to make it; a signal holds a boolean, a number or a string
  = help: write a literal, or the server's value: `sig t = ${...};`, and work the rest out in a function
In a Zig file the help is: write a literal, or the server's value in a print, `sig t = {s};`, and work the rest out in a function
In a Rust file the help is: write a literal, or the server's value as a part of the `html!`, `"sig t = ", value, ";"`, and work the rest out in a function
```

## `client_sig_not_json`

a signal's first value is not written as JSON.

```
error[client_sig_not_json]: a signal's first value is not written as JSON
 --> src/notes.ts:2:44
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig s = 'hi';</script>`, {});
  |                                            ^^^^ `s` is not JSON
  |
  = why: a first value is data, written one way whether it is a literal or the server's: single quotes, a leading `.`, `+`, `_` separators, hex and JavaScript's own escapes are not JSON
  = help: write the first value of `s` as JSON: `"text"`, `12`, `true`
```

## `client_sig_not_finite`

a `sig`'s first value is a number a signal cannot hold.

```
error[client_sig_not_finite]: a `sig`'s first value is a number a signal cannot hold
 --> src/notes.ts:2:46
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig big = 1e999;</script>`, {});
  |                                              ^^^^^ `big` would be Infinity
  |
  = why: a signal holds a boolean, a finite number or a string; this number is past what JavaScript's numbers hold, and the engine would refuse the page
  = help: write a number below 1.8e308, or a string
```

## `client_script_return`

`return` at the top of a signals script.

```
error[client_script_return]: `return` at the top of a signals script
 --> src/notes.ts:3:12
  |
2 |   page.html(`<script type="kissly">sig n = 1;
3 | if (n > 1) return;
  |            ^^^^^^ ends the script
  |
  = why: a signals script's code is compiled as the body of a function that gives the engine the script's functions at its end: a `return` before it would leave the page without them
  = help: write the rest in an `if`, or in a function
```

## `client_sig_reads_signal`

a signal's first value reads a signal.

```
error[client_sig_reads_signal]: a signal's first value reads a signal
 --> src/notes.ts:2:55
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig a = 1; sig b = a;</script>`, {});
  |                                                       ^^ reads `a`
  |
  = why: a `sig` is a value, set once: not a formula, and not a copy taken once in silence
  = help: show the formula with `{{...}}`, or write a function and show `{{f()}}`; `a` itself is shown with `{{a}}`
```

## `client_name_collides`

a name is a signal and a script's top-level name in one file.

```
error[client_name_collides]: a name is a signal and a script's top-level name in one file
 --> src/notes.ts:2:40
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig total = 0;
  |                                        ^^^^^^^^^ `total` is both
  |
  = why: a name in a file means one thing
  = help: rename `total` in one of them
```

## `client_script_name_not_function`

a script's variable is read outside its script.

```
error[client_script_name_not_function]: a script's variable is read outside its script
 --> src/notes.ts:2:77
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n = 1; const limit = 5;</script><p>{{limit}}</p>`, {});
  |                                                                             ^^^^^^^ `limit` is no function
  |
  = why: handlers and `{{ }}` reach a signals script's functions only; its other top-level names stay inside the script
  = help: make `limit` a `sig`, or read it through a function
```

## `client_signal_redeclared`

a signal is declared again in client code.

```
error[client_signal_redeclared]: a signal is declared again in client code
 --> src/notes.ts:2:76
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig n = 1;</script><button onclick="let n = 2; go(n)">x</button>`, {});
  |                                                                            ^^^^^ `n` again
  |
  = why: a local of a signal's name would make each use mean one or the other, and the build reads each use of the name as the signal
  = help: rename the local, such as `nValue`
```

## `client_script_syntax`

a signals script does not parse.

```
error[client_script_syntax]: a signals script does not parse
 --> src/notes.ts:3:1
  |
2 |   page.html(`<script type="kissly">sig n = 1;
3 | function f( {}</script>`, {});
  | ^^^^^^^^^^^ not JavaScript here
  |
  = why: a browser runs the script as it is written, and the build reads it as JavaScript
  = help: fix the syntax; a script in a page has no types: `(button)`, not `(button: HTMLElement)`
```

## `client_handler_syntax`

a handler does not parse.

```
error[client_handler_syntax]: a handler does not parse
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="save(">x</button>`, {});
  |                               ^^^^^ in `onclick`
  |
  = why: a handler is the body of a function the engine calls with `event`
  = help: fix the syntax of `onclick`
```

## `client_binding_syntax`

the expression in `{{ }}` does not parse.

```
error[client_binding_syntax]: the expression in `{{ }}` does not parse
 --> src/notes.ts:2:21
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{a +}}</p>`, {});
  |                     ^^^ not JavaScript here
  |
  = why: a `{{ }}` holds one JavaScript expression and ends at the first `}}`
  = help: fix the expression (an object literal ending in `}}` needs a space between the braces)
```

## `client_code_too_deep`

client code nests too deep.

```
error[client_code_too_deep]: client code nests too deep
 --> src/notes.ts:2:271
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[...
  |                                                                                                                                                                 ^^^ too deep
  |
  = why: the build walks client code to a bounded depth, never in part
  = help: move the inner part to a function of its own
```

## `client_literals_too_deep`

templates nest too deep.

```
error[client_literals_too_deep]: templates nest too deep
 --> src/notes.ts:1:59
  |
1 | const a = `${`${`${`${`${`${`${`${`${`${`${`${`${`${`${`${`${1}`}`}`}`}`}`}`}`}`}`}`}`}`}`}`}`}`;
  |                                                           ^ too deep
  |
  = why: the build reads templates inside one another's `${}` to a bounded depth
  = help: build the inner part in a function of its own
```

## `client_file_not_parsed`

the build cannot read this file.

```
error[client_file_not_parsed]: the build cannot read this file
 --> src/notes.ts:2:1
  |
1 | const a = `<p>hello</p>`;
2 | const b = "unclosed;
  | ^^^^^^^ not read as TypeScript from here
  |
  = why: a syntax error stops the build at the first place that makes no sense, which may be a little after the mistake
  = help: look here and just above for a `)`, `]`, `}` or quote that is missing or too many, or a backtick inside a text in backticks; `npx tsc --noEmit` says more; if it finds nothing, write this in older syntax
In a Zig file the help is: look here and just above for a `;`, `)`, `}` or quote that is missing or too many
In a Rust file the help is: look here for a `)`, `]`, `}` or quote that is missing or too many
```

## `client_literals_unreadable`

the build cannot read this literal.

```
error[client_literals_unreadable]: the build cannot read this literal
 --> src/notes.ts:2:11
  |
1 | const a = `<p>{{1}}</p>`;
2 | const b = "\u{110000}";
  |           ^^^^^^^^^^^ this string or template
  |
  = why: it has an escape the language refuses (`\u{110000}`, `\x4`), so its value is not known to the build
  = help: fix the escape; the TypeScript compiler says what is wrong with it
In a Zig file the help is: correct the escape: `\n`, `\"`, `\x41` and `\u{e9}` are some Zig knows, and a backslash that is to be one is written twice
In a Rust file the help is: fix the escape, or write the string as it is between `r#"` and `"#`
```

## `client_action_computed`

`action[...]`: the build cannot tell which action this sends.

```
error[client_action_computed]: `action[...]`: the build cannot tell which action this sends
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="action[name](null, {})">x</button>`, {});
  |                               ^^^^^^^^^^^^ computed
  |
  = why: the build checks each action a page calls against the server's
  = help: call it by name: `action.save_note(id, data)`
```

## `client_action_unknown`

the server has no action of this name.

```
error[client_action_unknown]: the server has no action of this name
 --> src/notes.ts:2:38
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="action.save_nte(null, {})">x</button>`, {});
  |                                      ^^^^^^^^ `save_nte` is not an action
  |
  = why: a page calls the actions that have a [route]; one that only a worker names, and a [cron], which runs by itself, have none
  = help: write the name as in the action's annotations
```

## `client_function_unknown`

a page calls a function that nothing defines.

```
error[client_function_unknown]: a page calls a function that nothing defines
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="save_note()">x</button>`, {});
  |                               ^^^^^^^^^ nothing is named `save_note`
  |
  = why: no signals script of this file has a function of this name, no file of `assets/` says it and no browser has it: the call would throw, and what follows it not run
  = help: write it in a signals script of this file, `function save_note() {}`. A method of the element is `this.save_note()`; what the build cannot see is `window.save_note()`
```

## `client_signal_unknown`

a value is given to a signal that no page has.

```
error[client_signal_unknown]: a value is given to a signal that no page has
 --> src/notes.ts:5:14
  |
4 | export function render(_ctx: RenderContext, page: Page) {
5 |   page.sig({ mesage: "Saved" });
  |              ^^^^^^^ nothing declares `mesage`
  |
  = why: no signals script of the project declares a signal of this name, and nothing else reads it: the page would not change
  = help: write the signal's name as in its `sig`, or declare it in the page's signals script, `sig mesage = "";`
          did you mean `message`?
```

## `client_event_unknown`

a handler of an event that no browser has.

```
error[client_event_unknown]: a handler of an event that no browser has
 --> src/notes.ts:2:22
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclik="action.save_note(null, {})">x</button>`, {});
  |                      ^^^^^^ `clik` is no event
  |
  = why: no browser sends an event of this name, and no script of the project sends events of its own: the handler would never run
  = help: write the event's name after `on`
          did you mean `onclick`?
```

## `client_action_in_binding`

an action called inside `{{ }}`.

```
error[client_action_in_binding]: an action called inside `{{ }}`
 --> src/notes.ts:2:19
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{action.save_note(null, {})}}</p>`, {});
  |                   ^^^^^^^^^^^^^^^^ sent at every redraw
  |
  = why: a `{{ }}` is worked out again whenever any signal changes
  = help: call it from a handler, or a function a handler calls
```

## `client_operation_renamed`

`operation` is now called `action`.

```
error[client_operation_renamed]: `operation` is now called `action`
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="operation.save_note(null, {})">x</button>`, {});
  |                               ^^^^^^^^^ the old name of `action`
  |
  = why: a page calls the server's actions through `action`; `operation` was its name before, and a page has no global of that name now
  = help: write `action.save_note(...)` instead of `operation.save_note(...)`
```

## `client_pack_access_missing`

a page packs a file and does not say who may see it.

```
error[client_pack_access_missing]: a page packs a file and does not say who may see it
 --> src/notes.ts:2:74
  |
1 | export function render(ctx, page) {
2 |   page.html(`<input type="file" onchange="action.save_note(null, { file: pack(this.files[0], {}) })">`, {});
  |                                                                          ^^^^ neither `public: true` nor `public: false`
  |
  = why: a public file is shown to anybody who has its address, with nothing asked. A private one is shown only by an action of yours (`page.pack`), which decides who sees it. A file sent as one never becomes the other, so there is no default
  = help: write `{ public: false }`. Write `{ public: true }` only where anybody with the address may see the file, as for a product's photo:
          pack(this.files[0], { public: false })
```

## `client_pack_access_unread`

the build cannot read who may see a packed file.

```
error[client_pack_access_unread]: the build cannot read who may see a packed file
 --> src/notes.ts:2:104
  |
1 | export function render(ctx, page) {
2 |   page.html(`<input type="file" onchange="action.save_note(null, { file: pack(this.files[0], { public: shared }) })">`, {});
  |                                                                                                        ^^^^^^ not the word `true` or `false`
  |
  = why: a public file is shown to anybody who has its address, so the build reads at each `pack` which it is, and what is made elsewhere can be either
  = help: write the word in the call, `{ public: true }` or `{ public: false }`. For a page with both, ask first and write two calls. Unless anybody with the address may see the file, it is private:
          pack(this.files[0], { public: false })
```

## `client_document_write`

`document.write` in client code.

```
error[client_document_write]: `document.write` in client code
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="document.write('x')">x</button>`, {});
  |                               ^^^^^^^^^^^^^^ replaces the page
  |
  = why: the engine keeps a page's state in its elements and signals; writing the document replaces it
  = help: change the page through a signal and `{{ }}`, or an element's properties
```

## `client_document_current_script`

`document.currentScript` in client code.

```
error[client_document_current_script]: `document.currentScript` in client code
 --> src/notes.ts:2:19
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p>{{document.currentScript.id}}</p>`, {});
  |                   ^^^^^^^^^^^^^^^^^^^^^^ never the page's script
  |
  = why: the engine runs a page's compiled code from its own file, so the script that runs is never the page's
  = help: give the code what it needs through a `sig` or a `data-` attribute
```

## `client_with`

`with` in client code.

```
error[client_with]: `with` in client code
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="with (o) { go(x); }">x</button>`, {});
  |                               ^^^^ names the build cannot read
  |
  = why: inside `with` a name may be the object's property or a signal, and the build cannot tell which
  = help: name the object: `o.x` for `with (o) x`
```

## `client_same_text_two_ways`

the same text compiled two ways.

```
error[client_same_text_two_ways]: the same text compiled two ways
 --> src/orders.ts:2:62
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig count = 0;</script><p>{{label + count}}</p>`, {});
  |                                                              ^^^^^^^ `label` is another kind of name here
 --> src/notes.ts:2:83
  |
1 | export function render(ctx, page) {
2 |   page.html(`<script type="kissly">sig label = "Notes"; sig count = 0;</script><p>{{label + count}}</p>`, {});
  |                                                                                   ^^^^^^^ here it is another
  |
  = why: the engine finds a piece's function by its text: in one file this name is a signal or a script's function, in the other something else, so one text would need two functions
  = help: rename `label` in one of the two files, or make it the same kind of name in both
```

## `client_signal_sent_by_read`

a read's render sets a signal the browser's code assigns.

```
error[client_signal_sent_by_read]: a read's render sets a signal the browser's code assigns
 --> src/notes.ts:6:14
  |
5 |   page.html(note, {});
6 |   page.sig({ draft: ctx.prefetched.note.body });
  |              ^^^^^^ `draft` is the browser's
  |
  = why: a read's answer arrives again on its own (a live page, a newer read), and it would write over what the visitor's code set
  = help: send `draft` from a write's render, or show the server's value through `{{ }}` of a signal of its own
```

## `client_render_returns_value`

a [render] returns a value.

```
error[client_render_returns_value]: a [render] returns a value
 --> src/notes.ts:3:3
  |
2 | export function render(ctx: RenderContext, page: Page) {
3 |   return `<p id="note">${ctx.prefetched.note.body}</p>`;
  |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ returned, never sent
  |
  = why: a render writes its answer on its second parameter, `page`, and returns nothing: the browser applies what it wrote, in the order written, and what it returns would be lost
  = help: write it on the page: `page.html(markup, {})` for markup, `page.sig({ ... })` for signals, `page.run(code, { ... })` for code; a list of `html(...)`, `signals(...)` and `js(...)` is those calls, in its order
In a Zig file the help is: write it on the page: `page.html(markup, .{})` for markup, `page.sig(.{ ... })` for signals, `page.run(code, .{ ... })` for code
```

## `client_js_code_not_literal`

the code of `page.run(code, values)` is not written out.

```
error[client_js_code_not_literal]: the code of `page.run(code, values)` is not written out
 --> src/notes.ts:1:9
  |
1 | page.run(code, { url });
  |         ^^^^^ not fixed text
  |
  = why: the build compiles the code of every `page.run` a render writes; a server value goes in `values`
  = help: write the code as one string literal: `page.run("location.assign(url)", { url })`
In a Zig file the help is: write the code as one string: `page.run("location.assign(url)", .{ .url = url })`
In a Rust file the help is: write the code as one string: `page.run("location.assign(url)", &[("url", &url)])`
```

## `client_js_values_not_object`

the values of `page.run(code, values)` are not an object written in place.

```
error[client_js_values_not_object]: the values of `page.run(code, values)` are not an object written in place
 --> src/notes.ts:1:32
  |
1 | page.run("location.assign(url)", values);
  |                                ^^^^^^^^ not `{ name, ... }`
  |
  = why: the build compiles the code with the names of the values as its parameters
  = help: write the values in place, with bare names for keys: `{ url }` or `{ url: next }`
In a Zig file the help is: write the values in place, each with its name: `.{ .url = next }`
In a Rust file the help is: write the values in place, each with a name the code can read: `&[("url", &next)]`
```

## `client_js_code_syntax`

the code of `page.run(code, values)` does not parse.

```
error[client_js_code_syntax]: the code of `page.run(code, values)` does not parse
 --> src/notes.ts:1:11
  |
1 | page.run("location.assign(", { url });
  |           ^^^^^^^^ not JavaScript here
  |
  = why: the build compiles the code as the body of a function of the values
  = help: fix the syntax
```

## `client_js_code_two_ways`

the same code of `page.run` with other values.

```
error[client_js_code_two_ways]: the same code of `page.run` with other values
 --> src/notes.ts:2:11
  |
1 | page.run("go(a)", { a });
2 | page.run("go(a)", { a, b });
  |           ^^^^^ other names here
 --> src/notes.ts:1:11
  |
1 | page.run("go(a)", { a });
  |           ^^^^^ first with these
  |
  = why: the engine finds a code's function by its text, and its values' names are its parameters
  = help: give both the same names, or write the two codes apart
```

## `client_selector_invalid`

a selector of a placement or a removal is not one a browser reads.

```
error[client_selector_invalid]: a selector of a placement or a removal is not one a browser reads
 --> src/notes.ts:1:46
  |
1 | page.html(`<li>${item.name}</li>`, { append: "#list >" });
  |                                              ^^^^^^^^^ a `>`, `+` or `~` has nothing after it
  |
  = why: the browser finds the element to place beside, or to remove, with `document.querySelectorAll`, which refuses this selector: the answer would stop at this piece
  = help: name one element the page marked: `"#list"`, `".cart > li:last-child"`, `"[data-row='7']"`
```

## `client_code_refused_by_browser`

client code a browser refuses to load.

```
error[client_code_refused_by_browser]: client code a browser refuses to load
 --> src/notes.ts:2:31
  |
1 | export function render(ctx, page) {
2 |   page.html(`<button onclick="x = a ?? b || c">x</button>`, {});
  |                               ^^^^^ Unexpected token '||'
  |
  = why: the client file is one JavaScript file, and a browser that finds one error of syntax in it runs none of it: no page would have a handler, a signal or a `{{ }}`. The build reads client code with a parser that lets many such errors through (a name declared twice, `await` outside an async function, an octal literal), so it gives the whole file to node's, which is a browser's
  = help: fix the code here; the words are the JavaScript parser's own
```

## `asset_not_found`

a path under /assets/ that names no file.

```
error[asset_not_found]: a path under /assets/ that names no file
 --> src/page.ts:2:43
  |
1 | export function render(ctx, page) {
2 |   page.html(`<link rel="stylesheet" href="/assets/ap.css">`, {});
  |                                           ^^^^^^^^^^^^^^ `/assets/ap.css` is not a file of `assets/`
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it; a file that is not there has no address, and the server serves nothing at the plain path
  = help: put the file in the project's `assets/` directory under this path, or correct the path: it is taken as written, capitals included (`/Assets/` names nothing)
```

## `asset_path_query`

a query on a path under /assets/.

```
error[asset_path_query]: a query on a path under /assets/
 --> src/page.ts:2:24
  |
1 | export function render(ctx, page) {
2 |   page.html(`<img src="/assets/logo.png?v=3" alt="">`, {});
  |                        ^^^^^^^^^^^^^^^^^^^^ `/assets/logo.png?v=3` has a `?`
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it; a query that told one version of a file from another has nothing left to do, and the server serves a file at its whole address only
  = help: write the path without the `?` and what follows it; a `#fragment` is kept
```

## `asset_url_outside`

a stylesheet names a file outside assets/.

```
error[asset_url_outside]: a stylesheet names a file outside assets/
 --> assets/css/site.css:3:12
  |
2 |   font-family: Inter;
3 |   src: url(../../fonts/inter.woff2);
  |            ^^^^^^^^^^^^^^^^^^^^^^^ `../../fonts/inter.woff2` leaves `assets/`
  |
  = why: the server serves the files of the project's `assets/` directory and no other; a relative path is read from the stylesheet's own place, and this one climbs out of the directory
  = help: move the file under `assets/` and name it from there, by a relative path or by `/assets/...`
```

## `asset_path_escaped`

a path under /assets/ that is not written as it is read.

```
error[asset_path_escaped]: a path under /assets/ that is not written as it is read
 --> assets/css/site.css:2:15
  |
1 | .hero {
2 |   background: url(\2e\2e/logo.png);
  |               ^^^^^^^^^^^^^^^^^^^^ a browser reads `../logo.png` as a path of `assets/`
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it, replacing the path's bytes where they are written; so it takes a path written as a browser asks for it, with no escape or character reference, no `\`, no `.` or `..` part past the first of a relative path, and no white space in or round it
  = help: write the path plainly, from `/assets/` to the file's extension (in a stylesheet a relative path does too), in quotes where CSS would want an escape
```

## `asset_path_built`

a path under /assets/ put together when the page is made.

```
error[asset_path_built]: a path under /assets/ put together when the page is made
 --> src/page.ts:2:24
  |
1 | export function render(ctx, page) {
2 |   page.html(`<img src="/assets/${ctx.theme}.png" alt="">`, {});
  |                        ^^^^^^^^^^^^^^^^^^^^^^^^ `/assets/${ctx.theme}.png` is a path only once its parts are joined
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it; a path with a `${}` in it or beside it, or a string that is a part of one, names no file the build can find, and the server serves nothing at the plain path it becomes
  = help: write each file's path whole, as a string of its own, and choose among the strings: `${dark ? "/assets/dark.css" : "/assets/light.css"}`; a string that is a whole path is rewritten wherever it is used
In a Zig file the help is: write each file's path whole, as a string of its own, and choose among the strings: `if (dark) "/assets/dark.css" else "/assets/light.css"`; a string that is a whole path is rewritten wherever it is used
In a Rust file the help is: write each file's path whole, as a string of its own, and choose among the strings: `if dark { "/assets/dark.css" } else { "/assets/light.css" }`; a string that is a whole path is rewritten wherever it is used
```

## `asset_path_in_code`

a path under /assets/ in code.

```
error[asset_path_in_code]: a path under /assets/ in code
 --> src/page.ts:2:57
  |
1 | export function render(ctx, page) {
2 |   page.html(`<img id="logo" alt="" onclick="logo.src = '/assets/logo.png'">`, {});
  |                                                         ^^^^^^^^^^^^^^^^ `/assets/logo.png` is in code, where the build rewrites no path
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it; the code of a handler attribute, a `{{ }}`, a `<script>` or `page.run()` reaches the browser as it is written, and the server serves nothing at the plain path
  = help: name the file in the markup, in an attribute the code reads (`data-src="/assets/..."` is rewritten), or give the code the path as a value: a string that is the whole path and nothing else is rewritten
```

## `asset_path_left`

a path under /assets/ where the build rewrites none.

```
error[asset_path_left]: a path under /assets/ where the build rewrites none
 --> assets/css/site.css:2:12
  |
1 | .hero::after {
2 |   content: "/assets/logo.png";
  |            ^^^^^^^^^^^^^^^^^^ `"/assets/logo.png"` is not rewritten here
  |
  = why: the build gives each file of `assets/` an address that holds the digest of its bytes, which a browser keeps for good, and rewrites the plain path to it, where the path stands whole and a browser takes a URL; here it is a part of something else (a string of other text, a CSS value outside `url()`, a word after a `=` or a `(`), and would reach the browser as written
  = help: write the path where it is read as one: alone in an attribute's value or as one of a `srcset`'s; in CSS in `url("...")`, `@import "..."` or `image-set("...")`; or as a string that holds the path and nothing else. Text a visitor reads, between tags, may name any path
```

## `asset_cycle`

stylesheets that name each other in a circle.

```
error[asset_cycle]: stylesheets that name each other in a circle
 --> assets/theme.css:1:10
  |
1 | @import "base.css";
  |          ^^^^^^^^ base.css -> theme.css -> base.css
  |
  = why: a stylesheet's address holds the digest of its bytes, and its bytes hold the addresses of the files it names; in a circle each address would have to hold the other's
  = help: move what the stylesheets share into one that both import and that imports neither
```

## `asset_extension_unknown`

a file of assets/ the server has no content type for.

```
error[asset_extension_unknown]: a file of assets/ the server has no content type for
 --> assets/logo.bmp:1:1
  |
1 |
  | ^ its extension is .bmp
  |
  = why: the content type tells a browser what to do with a file, so the server never guesses it: it has a fixed table of extensions, and the build takes no file outside it
  = help: the extensions are avif, css, gif, ico, jpeg, jpg, js, json, map, mjs, otf, png, svg, ttf, txt, webp, woff, woff2, in lowercase; a file that is not for a browser does not belong in `assets/`, and a name that begins with a dot is passed over
```

## `asset_too_large`

a file of assets/ is too large.

```
error[asset_too_large]: a file of assets/ is too large
 --> assets/hero.png:1:1
  |
1 |
  | ^ 5242880 bytes; the most is 4194304 (4 MiB)
  |
  = why: a file is compiled into the server and sent whole from its memory; a larger one wants ranges and downloads that resume, which a server made for files gives
  = help: make the file smaller, or serve it from a store made for files and name it by its whole URL, which the build leaves as written
```

## `assets_too_large`

the files of assets/ are too large together.

```
error[assets_too_large]: the files of assets/ are too large together
 --> assets/photos/4.jpg:1:1
  |
1 |
  | ^ with this file they pass 16777216 bytes (16 MiB): 20971547 in all
  |
  = why: every file is compiled into the server: together they are what the files add to its binary, to its memory, and to every build
  = help: take out what no page loads, or serve the largest files from a store made for files and name them by their whole URLs
```

## `assets_too_many`

too many files in assets/.

```
error[assets_too_many]: too many files in assets/
 --> assets/tiles/1021.png:1:1
  |
1 |
  | ^ the project has more than 1023 files
  |
  = why: the server finds a file by its address in a table compiled into it; a project with more files than this is serving a tree, which a server made for files does
  = help: keep in `assets/` what the project's pages load
```

## `asset_name_refused`

a file of assets/ whose name an address cannot hold as written.

```
error[asset_name_refused]: a file of assets/ whose name an address cannot hold as written
 --> assets/hero image.png:1:1
  |
1 |
  | ^ a name holds letters, digits, `.`, `_` and `-`
  |
  = why: the file's name is part of its address, which markup and stylesheets hold as written; a space or any other character is written differently in a URL, in an attribute and in a stylesheet, and the build would have to guess which
  = help: rename the file, and name it by its new path
```

## `asset_name_too_long`

a file of assets/ whose address is too long.

```
error[asset_name_too_long]: a file of assets/ whose address is too long
 --> assets/icons/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.svg:1:1
  |
1 |
  | ^ its address would be 257 bytes; the most is 256
  |
  = why: the address is the path under `assets/` and the digest; the server holds a request's address and its answer's headers in fixed room
  = help: shorten the file's name or the directories above it
```

## `asset_not_file`

something in assets/ that is not a file.

```
error[asset_not_file]: something in assets/ that is not a file
 --> assets/shared.css:1:1
  |
1 |
  | ^ a link, or something else that is not a file
  |
  = why: the build compiles the bytes of each file of `assets/` into the server; it follows no link, which may lead outside the project or back into it
  = help: put the file itself in `assets/`
```

## `asset_unreadable`

a file of assets/ the build cannot read.

```
error[asset_unreadable]: a file of assets/ the build cannot read
 --> assets/private.css:1:1
  |
1 |
  | ^ the system refused: AccessDenied
  |
  = why: the build compiles the bytes of every file of `assets/` into the server, so it reads each; a file it left out would be missing from the server with no word
  = help: let the build read the file and the directories above it (their permissions), or take it out of `assets/`
```

## `assets_not_directory`

`assets` is not a directory.

```
error[assets_not_directory]: `assets` is not a directory
 --> assets:1:1
  |
1 |
  | ^ a file or a link, where the project's directory of files goes
  |
  = why: the build compiles the files of the project's `assets/` directory into the server; it follows no link, which may lead outside the project
  = help: make `assets` a directory of the project and put the files in it, or remove it
```

## `asset_directory_too_deep`

a directory of assets/ too deep for a file in it to be served.

```
error[asset_directory_too_deep]: a directory of assets/ too deep for a file in it to be served
 --> assets/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/b:1:1
  |
1 |
  | ^ its path is longer than 210 bytes, so no file in it can have an address of 256 bytes or fewer
  |
  = why: a file's address is `/assets/`, its path, the digest and its extension; the build lists no directory that could hold no file it would serve, so a tree nested without end cannot hold it up
  = help: move the files it holds nearer `assets/`, or take the directory out of `assets/`
```

## `assets_too_many_directories`

too many directories in assets/.

```
error[assets_too_many_directories]: too many directories in assets/
 --> assets/node_modules/lodash:1:1
  |
1 |
  | ^ listing this directory, the build found more than 4096 directories under `assets/`
  |
  = why: the build lists every directory of `assets/` to find the files it compiles into the server, and stops at a bound so that a tree no page loads cannot hold it up; a page's files sit in a few directories
  = help: keep in `assets/` what the project's pages load; a tree of anything else (a build's output, a package's files) goes beside it, not in it
```

## `assets_too_many_entries`

too many entries in assets/.

```
error[assets_too_many_entries]: too many entries in assets/
 --> assets/cache:1:1
  |
1 |
  | ^ listing this directory, the build was given more than 16384 entries of `assets/`: files, directories, links and hidden files alike
  |
  = why: the build is given every entry of each directory it lists, hidden ones too, which it skips; it stops at a bound so that a directory of things no page loads cannot hold it up
  = help: take out of `assets/` what no page loads: a hidden directory is never listed, but each hidden file is an entry
```

## `annotation_not_read`

a comment looks like an annotation and is not one.

```
error[annotation_not_read]: a comment looks like an annotation and is not one
 --> src/orders.ts:1:1
  |
1 | // [prefecth] .get_order
  | ^^^^^^^^^^^^^^^^^^^^^^^^ not read as `// [prefetch] .get_order`
  |
  = why: the build reads an annotation written exactly so, `// [phase] .name`, and takes any other comment for the developer's own: the action would be without this phase
  = help: write `// [prefetch] .get_order`
```

## `action_name_spelling`

an action's name has a character that is not a letter, a digit or `_`.

```
error[action_name_spelling]: an action's name has a character that is not a letter, a digit or `_`
 --> src/orders.ts:1:16
  |
1 | // [route] .get-order
  |                ^^^^^^ the name ends before this
  |
  = in: [route] .get
  = why: an action is called by its name, `action.place_order(...)`, so the name is a word
  = help: write `.get_order`, in each of its annotations
```

## `action_in_two_files`

an action is written in two files.

```
error[action_in_two_files]: an action is written in two files
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ `.get_order` here, whole
 --> src/orders.old.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ and here
  |
  = in: [route] .get_order
  = why: the build reads every handler file under the folder it is given, whatever the file's name, and of two actions of one name it could not say which runs
  = help: move the copy out of the folder, or give it the name of another action
```

## `action_name_near`

an action has only a part of what it needs, under a name like another's.

```
error[action_name_near]: an action has only a part of what it needs, under a name like another's
 --> src/orders.ts:5:4
  |
4 | }
5 | // [prefetch] .get_oredr
  |    ^^^^^^^^^^^^^^^^^^^^^ `.get_order` is written nearly so
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ the action with that name
  |
  = in: [prefetch] .get_oredr
  = why: an action's parts are found by its name, which is the same in each annotation
  = help: if they are one action, write `.get_order` here too
```

## `action_without_route`

an action that nothing calls.

```
error[action_without_route]: an action that nothing calls
 --> src/orders.ts:1:4
  |
1 | // [prefetch] .mail_sent
  |    ^^^^^^^^^^^^^^^^^^^^^ `.mail_sent` has no [route] and no [render], and no worker names it
  |
  = in: [prefetch] .mail_sent
  = why: an action is called by a page, a form or a link, which its [route] says, or by a worker, which names it
  = help: for a page, write its `// [route]` and `// [render]`; for a worker, name it in the worker: `action.mail_sent(ctx.id, {});`
In a Zig file the help is: for a page, write its `// [route]` and `// [render]`; for a worker, name it in the worker: `t.action.mail_sent(ctx.id, .{});`
In a Rust file the help is: for a page, write its `// [route]` and `// [render]`; for a worker, name it in the worker: `Named::action(action::mail_sent, ctx.id, data)`
```

## `code_under_annotation`

a constant stands between an annotation and its function.

```
error[code_under_annotation]: a constant stands between an annotation and its function
 --> src/orders.ts:2:7
  |
1 | // [handle] .get_order
2 | const LIMIT = 5;
  |       ^^^^^ `LIMIT` is not the annotation's function
  |
  = in: [handle] .get_order
  = why: an annotation is for the declaration on the first line of code under it
  = help: move `LIMIT` above the annotation
```

## `function_default_export`

the function under an annotation is a default export.

```
error[function_default_export]: the function under an annotation is a default export
 --> src/orders.ts:2:8
  |
1 | // [handle] .get_order
2 | export default function handle(ctx: HandleContext): string {
  |        ^^^^^^^ exported as the file's default
  |
  = in: [handle] .get_order
  = why: the build imports the function by its name, and a default export has none outside its file
  = help: take out `default`: `export function name(`
```

## `function_name_repeated`

two functions of one file have the same name.

```
error[function_name_repeated]: two functions of one file have the same name
 --> src/orders.ts:7:17
  |
6 | // [route] .add_order
7 | export function route(req) {
  |                 ^^^^^^^^^^ `route` again
 --> src/orders.ts:2:17
  |
1 | // [route] .get_order
2 | export function route(req) {
  |                 ^^^^^^^^^^ the first
  |
  = in: [route] .add_order
  = why: a file exports a name once: with two, the file does not load and none of its actions run
  = help: put each action in a file of its own, or tell the functions apart by name: the annotation binds the function, whatever it is called
```

## `route_without_match`

a [route] does not say which requests it is for.

```
error[route_without_match]: a [route] does not say which requests it is for
 --> src/orders.ts:1:4
  |
1 | // [route] .get_order
  |    ^^^^^^^^^^^^^^^^^^ no `// match` under it
  |
  = in: [route] .get_order
  = why: without one no request reaches the action
  = help: write the method and the path on the next line: `// match GET /orders/:id`
```

## `route_method_unknown`

a route is for a method the server does not take.

```
error[route_method_unknown]: a route is for a method the server does not take
 --> src/orders.ts:2:10
  |
1 | // [route] .get_order
2 | // match PATCH /orders/:id
  |          ^^^^^ `PATCH` is not GET, POST, PUT or DELETE
  |
  = in: [route] .get_order
  = why: the server reads those four methods, and refuses any other before it looks for an action
  = help: for a change, `// match PUT /orders/:id`, or a path of its own: `// match POST /orders/:id/edit`
```

## `match_words_after`

a `// match` has something after its path.

```
error[match_words_after]: a `// match` has something after its path
 --> src/orders.ts:2:26
  |
1 | // [route] .get_order
2 | // match GET /orders/:id shows one order
  |                          ^^^^^^^^^^^^^^^ not a part of the path
  |
  = in: [route] .get_order
  = why: a path has no space in it, so the line ends with the path
  = help: end the line after the path, and write the note above the annotation
```

## `route_path_character`

a route's path has a character that would be matched as it is written.

```
error[route_path_character]: a route's path has a character that would be matched as it is written
 --> src/orders.ts:2:22
  |
1 | // [route] .get_order
2 | // match GET /orders/{id}
  |                      ^^^^ `{id}` stands for nothing but itself
  |
  = in: [route] .get_order
  = why: the one part of a path that varies is a parameter, a colon and a name. There are no patterns: braces, brackets and `*` are those very characters
  = help: a part that varies is `:id`: `// match GET /orders/:id`. What follows a `?` is a `// query tab` on a line of its own, and the path is without it
```

## `route_return_key_unknown`

a [route] returns something nothing reads.

```
error[route_return_key_unknown]: a [route] returns something nothing reads
 --> src/orders.ts:4:31
  |
3 | export function route(req) {
4 |   return { id: req.params.id, name: "x" };
  |                               ^^^^ `name` is not `id` or `data`
  |
  = in: [route] .get_order
  = why: the action's later phases are given what the route returns as `ctx.id` and `ctx.data`, and nothing else of it: the server refuses the request
  = help: put it in `data`: `return { id: req.params.id, data: { name } };`
```

## `sdk_name_not_imported`

a name of the SDK's is used and not imported.

```
error[sdk_name_not_imported]: a name of the SDK's is used and not imported
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   worker.send_mail(ctx.id, {});
  |   ^^^^^^ `worker` is not defined in this file
  |
  = in: [handle] .add_order
  = why: the action would throw the first time it reached this line
  = help: import it at the top of the file: `import { worker } from "kissly";`
```

## `db_method_unknown`

`db` has no call of this name here.

```
error[db_method_unknown]: `db` has no call of this name here
 --> src/orders.ts:3:23
  |
2 | export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
3 |   return { orders: db.all("SELECT id FROM orders", []) };
  |                       ^^^ no `db.all` in this phase
  |
  = in: [prefetch] .get_order
  = why: the action would throw the first time it reached this line
  = help: a [prefetch] and a [worker] read, `db.query(sql, values)` for one row and `db.queryAll(sql, values)` for a list; a [handle] writes, `db.execute(sql, values, options)`
```

## `db_not_called`

`db` is used for something other than running SQL here.

```
error[db_not_called]: `db` is used for something other than running SQL here
 --> src/orders.ts:3:13
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   note_save(db, ctx);
  |             ^^ given to a function
  |
  = in: [handle] .add_order
  = why: the build checks SQL only where this function itself calls `db`: a function given `db` could paste a visitor's text into SQL, and nothing would say so
  = help: have the other function return values, and run the SQL here with them:
          db.execute("INSERT INTO orders (id, note) VALUES (?1, ?2)", [ctx.id, note_of(ctx)], {});
```

## `db_not_named`

a [handle]'s second parameter is not named `db`.

```
error[db_not_named]: a [handle]'s second parameter is not named `db`
 --> src/orders.ts:2:29
  |
1 | // [handle] .add_order
2 | export function handle(ctx, database) {
  |                             ^^^^^^^^ not `db`
  |
  = in: [handle] .add_order
  = why: the build finds an action's SQL by that name: under another, none of it is checked
  = help: name it `db`: `export function handle(ctx, db) {`
```

## `db_call_not_read`

a call of `db` is written so that the build cannot read its SQL.

```
error[db_call_not_read]: a call of `db` is written so that the build cannot read its SQL
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   db?.execute("DELETE FROM orders WHERE id = ?1", [ctx.id], { rows: 1 });
  |   ^^ its SQL is not found
  |
  = in: [handle] .add_order
  = why: the build checks every statement an action runs, and this one would run unchecked
  = help: write `db.query(`, `db.queryAll(` or `db.execute(` in one piece, in the body of the function
```

## `render_reads_database`

a [render] uses `db`, which it is not given.

```
error[render_reads_database]: a [render] uses `db`, which it is not given
 --> src/orders.ts:3:13
  |
2 | export function render(ctx, page) {
3 |   const n = db.query("SELECT 1", []);
  |             ^^ `db` is not defined here
  |
  = in: [render] .get_order
  = why: a render only shows the page: its rows were read by the action's [prefetch], and are in `ctx.prefetched`
  = help: read what the page needs in the [prefetch]
```

## `await_not_needed`

a handler waits for a call that returns at once.

```
error[await_not_needed]: a handler waits for a call that returns at once
 --> src/orders.ts:3:3
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   await worker.send_mail(ctx.id, {});
  |   ^^^^^ `worker.send_mail(...)` is not a promise
  |
  = in: [handle] .add_order
  = why: a write and a dispatch are only noted when they are called; the server carries them out after the handler has returned
  = help: take out `await`
```

## `request_body_is_text`

a [route] waits for the request's body, which is there already.

```
error[request_body_is_text]: a [route] waits for the request's body, which is there already
 --> src/orders.ts:4:20
  |
3 | export function route(req) {
4 |   const { name } = await req.json();
  |                    ^^^^^ the body is text, in `req.body`
  |
  = in: [route] .get_order
  = why: a route is called once the whole request has come
  = help: write `JSON.parse(req.body)`
```

## `worker_not_async`

a [worker]'s function is not `async`.

```
error[worker_not_async]: a [worker]'s function is not `async`
 --> src/orders.ts:4:17
  |
3 | // failed .mail_failed
4 | export function send_mail(ctx: WorkerContext, db: ReadDb) {
  |                 ^^^^^^^^^ `send_mail` is not `async`
  |
  = in: [worker] .send_mail
  = why: a worker's run is over when its promise is settled, and its reads are waited for
  = help: write `export async function send_mail(`
```

## `worker_read_not_awaited`

a [worker]'s read is not waited for.

```
error[worker_read_not_awaited]: a [worker]'s read is not waited for
 --> src/orders.ts:5:9
  |
4 | export async function send_mail(ctx: WorkerContext, db: ReadDb) {
5 |   const mail = db.query("SELECT id FROM mails WHERE id = ?1", [ctx.id]);
  |         ^^^^ `mail` is a promise, not what was read
  |
  = in: [worker] .send_mail
  = why: a promise is never null and has none of the row's fields, so what is asked of it is always wrong and never fails
  = help: write `const mail = await db.query(...)`
```

## `prefetch_key_not_name`

a [prefetch] gives a query a name that is not a plain word.

```
error[prefetch_key_not_name]: a [prefetch] gives a query a name that is not a plain word
 --> src/orders.ts:3:12
  |
2 | export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
3 |   return { "the-order": db.query("SELECT id FROM orders", []) };
  |            ^^^^^^^^^^^ not a plain word
  |
  = in: [prefetch] .get_order
  = why: the rows are read by the name, `ctx.prefetched.order`, and the build reads the names as they are written
  = help: letters, digits and `_`, with no quotes: `return { the_item: db.query(...) };`
```

## `sql_two_statements`

one call holds two SQL statements.

```
error[sql_two_statements]: one call holds two SQL statements
 --> src/orders.ts:3:52
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   db.execute("INSERT INTO orders (id) VALUES (?1); DELETE FROM drafts", [ctx.id], {});
  |                                                    ^^^^^^^^^^^^^^^^^^ this one would never run
  |
  = in: [handle] .add_order
  = why: a call runs the first statement of its text and nothing after it
  = help: write a call for each: they are saved together, or not at all
```

## `handle_sql_returns_rows`

a [handle]'s write returns rows.

```
error[handle_sql_returns_rows]: a [handle]'s write returns rows
 --> src/orders.ts:3:51
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   db.execute("INSERT INTO orders (id) VALUES (?1) RETURNING id", [ctx.id], {});
  |                                                   ^^^^^^^^^^^^ there is nobody to give the rows to
  |
  = in: [handle] .add_order
  = why: a handle's writes run after it has returned, so a write gives nothing back, and the server refuses one that would
  = help: take out `RETURNING`. An action's id is known before the write: it is `ctx.id`
```

## `sql_column_required`

an INSERT leaves out a column that must have a value.

```
error[sql_column_required]: an INSERT leaves out a column that must have a value
 --> src/orders.ts:3:27
  |
2 | export function handle(ctx: HandleContext, db: WriteDb): string {
3 |   db.execute("INSERT INTO orders (id) VALUES (?1)", [ctx.id], {});
  |                           ^^^^^^ no value for `orders.created_at`
  |
  = in: [handle] .add_order
  = why: the column is NOT NULL and has no default, so the database refuses the row each time (and `INSERT OR IGNORE` leaves it out in silence)
  = help: name the column and give it a value, or give it a DEFAULT in the tables
```

## `client_action_without_id`

a page calls an action without its id.

```
error[client_action_without_id]: a page calls an action without its id
 --> src/orders.ts:3:20
  |
2 |   page.html(`<script type="kissly">
3 |   function add() { action.add_order({ name: 1 }); }
  |                    ^^^^^^^^^^^^^^^^ `id` is left out: the first argument is data
  |
  = why: an action is about one thing, and its id comes first: with data in its place the request names nothing
  = help: for a new thing, `action.add_order(genId(), { ... })`; for one that is there, its id: `action.add_order(this.dataset.id, { ... })`
```

## `client_binding_half_closed`

a `{{` is not closed.

```
error[client_binding_half_closed]: a `{{` is not closed
 --> src/orders.ts:2:44
  |
1 | export function render(ctx, page) {
2 |   page.html(`<p id="message" role="status">{{message}</p>`, {});
  |                                            ^^^^^^^^^^ no `}}` before the end of the line
  |
  = why: the page's text up to the next `}}` would be read as code
  = help: close it with two braces: `{{message}}`
```

## `client_string_cut`

a string in a page's script is cut in two by a new line.

```
error[client_string_cut]: a string in a page's script is cut in two by a new line
 --> src/orders.ts:3:29
  |
2 |   page.html(`<script type="kissly">
3 |   function show() { alert("a\nb"); }
  |                             ^^ `\n` makes a new line here, before a browser reads the script
  |
  = why: the page is a text in backticks, in which `\n` is a new line, and a string in quotes may not have one in it
  = help: write two backslashes, `\\n`
In a Zig file the help is: write the page in `\\` lines, where `\n` reaches the browser as it is written, or `\\n` here
In a Rust file the help is: write the script in a raw string, `r#"..."#`, where `\n` reaches the browser as it is written, or `\\n` here
```

## `file_holds_jsx`

a file has JSX in it.

```
error[file_holds_jsx]: a file has JSX in it
 --> src/orders.ts:1:15
  |
1 |     page.html(<p>No such order.</p>, {});
  |               ^^^ markup outside a string
  |
  = why: the build does not take JSX: a page is text, which the server sends as it is
  = help: write the page in backticks: `page.html(`<p>No such item.</p>`, {});`
```

## `file_not_closed`

a file ends inside something that was never closed.

```
error[file_not_closed]: a file ends inside something that was never closed
 --> src/orders.ts:5:1
  |
4 |   return "ok";
5 | }
  | ^ the file ends here, and a brace, a bracket or a backtick is still open
  |
  = why: nothing after the one that is open is read as it was meant
  = help: look at the last function that was changed; `npx tsc --noEmit` says which it is
```

## `file_not_utf8`

a file is not UTF-8 text.

```
error[file_not_utf8]: a file is not UTF-8 text
 --> src/orders.ts:1:26
  |
1 | export const place = "caf?";
  |                          ^ from here
  |
  = why: the build, the server and the browser read UTF-8
  = help: save the file again as UTF-8
```

## `schema_not_migrated`

schema.sql has what no migration makes.

```
error[schema_not_migrated]: schema.sql has what no migration makes
 --> schema.sql:4:3
  |
3 |   name TEXT NOT NULL,
4 |   weight INTEGER NOT NULL DEFAULT 0
  |   ^^^^^^ `items.weight` is in schema.sql, and no migration makes it
  |
  = why: `schema.sql` makes a new database, and a database that exists is changed by the migrations only: after all of them it must be what `schema.sql` makes, or a new database and an old one would differ
  = help: write the change as the next migration too, and leave the ones before it as they are. A new column goes last among its table's columns, where ALTER TABLE puts it. Anything else: `framework/guide/changing-a-live-site.md`, "Change a table"
          -- migrations/0002_add_items_weight.sql
          ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;
```

## `migration_not_in_schema`

a migration makes what schema.sql does not have.

```
error[migration_not_in_schema]: a migration makes what schema.sql does not have
 --> migrations/0002_add_weight.sql:1:30
  |
1 | ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL DEFAULT 0;
  |                              ^^^^^^ `items.weight` is made here, and schema.sql does not have it
  |
  = why: `schema.sql` makes a new database, and a database that exists is changed by the migrations only: after all of them it must be what `schema.sql` makes, or a new database and an old one would differ
  = help: write it in `schema.sql` too; or, if it is not wanted any more, write a new migration that drops it
```

## `schema_object_differs`

schema.sql and the migrations make two different things of one name.

```
error[schema_object_differs]: schema.sql and the migrations make two different things of one name
 --> schema.sql:3:22
  |
2 |   id TEXT PRIMARY KEY,
3 |   name TEXT NOT NULL CHECK (name != '')
  |                      ^^^^^ `CHECK` here, `)` after the migrations
  |
  = why: `schema.sql` makes a new database, and a database that exists is changed by the migrations only: after all of them it must be what `schema.sql` makes, or a new database and an old one would differ. They are compared word by word: the order of the columns, every default and every constraint; not the comments, the white space or the case of a word
  = help: write the change as the next migration, or copy the words from one to the other if they mean the same. A constraint on a table that exists needs the table made again: `framework/guide/changing-a-live-site.md`, "Change a table"
          `items` as the migrations leave it, last changed by 0001_initial.sql:
          CREATE TABLE items (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL
          )
          ^
```

## `schema_rows_differ`

schema.sql and the migrations put different rows in a table.

```
error[schema_rows_differ]: schema.sql and the migrations put different rows in a table
 --> schema.sql:1:14
  |
1 | CREATE TABLE plans (name TEXT PRIMARY KEY, seats INTEGER);
  |              ^^^^^ the rows of `plans` are not the same
  |
  = why: `schema.sql` makes a new database, and a database that exists is changed by the migrations only: after all of them it must be what `schema.sql` makes, or a new database and an old one would differ, rows included
  = help: write the same INSERT, value for value, in `schema.sql` and in a migration; a value that is random is written as a literal
          schema.sql makes:     name = 'free', seats = 3
          the migrations make: name = 'free', seats = 2
```

## `schema_row_from_clock`

a row takes a value from the clock.

```
error[schema_row_from_clock]: a row takes a value from the clock
 --> schema.sql:1:14
  |
1 | CREATE TABLE plans (name TEXT, since TEXT);
  |              ^^^^^ a row of `plans` holds the time it was inserted
  |
  = why: the row would hold one time in a new database and another in a migrated one, and the build could not tell a row that was forgotten from one that was late
  = help: write the value in the INSERT, as a literal, in `schema.sql` and in the migration
```

## `schema_default_changes`

a column's default is another value each time.

```
error[schema_default_changes]: a column's default is another value each time
 --> schema.sql:3:3
  |
2 |   name TEXT PRIMARY KEY,
3 |   since TEXT DEFAULT CURRENT_TIMESTAMP
  |   ^^^^^ the default of `plans.since` reads the clock
  |
  = why: a handler's INSERT that leaves the column out would write a value no replay writes again, so the server refuses the INSERT when it runs
  = help: take the default out, in `schema.sql` and in a migration, and give the value in the INSERT: `ctx.now` or `ctx.random`, as a parameter. SQLite changes no default in place: the table is made again, `framework/guide/changing-a-live-site.md`, "Change a table"
```

## `schema_missing`

migrations/ without a schema.sql.

```
error[schema_missing]: migrations/ without a schema.sql
 --> schema.sql:1:1
  |
1 |
  | ^ there is no `schema.sql`
  |
  = why: a new database is made from `schema.sql`, which holds the tables as they are after every migration; it is also the one place to read them
  = help: write `schema.sql` with the tables the migrations make, beside `migrations/`
```

## `migrations_missing`

schema.sql without a migration.

```
error[migrations_missing]: schema.sql without a migration
 --> migrations:1:1
  |
1 |
  | ^ there is no migration
  |
  = why: the database records its tables by the migrations applied to it, the first of which makes the first tables; without one, the next change to `schema.sql` would have nothing to follow
  = help: copy `schema.sql` to `migrations/0001_initial.sql`
```

## `migration_name`

a file of migrations/ that is not named as a migration.

```
error[migration_name]: a file of migrations/ that is not named as a migration
 --> migrations/add_weight.sql:1:1
  |
1 |
  | ^ not a number of four digits, `_`, a name and `.sql`
  |
  = why: the number is the order the migrations are applied in; a file the build passed over for its name would be a change that never reaches a database
  = help: name it `0002_add_weight.sql`: from 0001, lowercase letters, digits and `_`, at most 64 characters between the number and `.sql`. What is not a migration goes beside `migrations/`, not in it
```

## `migration_number_twice`

two migrations have one number.

```
error[migration_number_twice]: two migrations have one number
 --> migrations/0002_add_weight.sql:1:1
  |
1 |
  | ^ `0002_add_color.sql` has this number too
  |
  = why: the number is a migration's place in the order they are applied in, and what the database records; two branches that each add a migration often take the same
  = help: give the one that has not been deployed the next free number. A development database that has it already is made again: `kissly reset`, then `kissly dev`
```

## `migration_number_missing`

a migration's number leaves a gap.

```
error[migration_number_missing]: a migration's number leaves a gap
 --> migrations/0003_add_weight.sql:1:1
  |
1 |
  | ^ 0002 is missing before it
  |
  = why: a database is behind or ahead by a count, so the numbers run from 0001 with none missing; a gap is most often a file that was deleted or not committed
  = help: bring the missing file back, or, if this one was never deployed, give it the missing number
```

## `migration_empty`

a file of the project's tables with no statement in it.

```
error[migration_empty]: a file of the project's tables with no statement in it
 --> migrations/0002_add_weight.sql:1:1
  |
1 |
  | ^ nothing but comments and white space
  |
  = why: a migration is recorded as applied and never run again: one saved before it was written would be recorded empty
  = help: write its SQL, or delete the file until it is written
```

## `migration_refused_sql`

a statement a migration may not hold.

```
error[migration_refused_sql]: a statement a migration may not hold
 --> migrations/0002_add_weight.sql:1:1
  |
1 | BEGIN;
  | ^^^^^ SQLite: not authorized
  |
  = why: each migration is one transaction with its record in the database, so it may not begin, commit or roll back one, nor ATTACH a file; it may not run a PRAGMA, which would outlive it, make a temporary table, or touch a name that begins with `framework_`, which are the framework's
  = help: take the statement out. The framework begins and commits the transaction, and turns the check of foreign keys off for a migration and on after it
```

## `migration_needs_empty_table`

a column SQLite adds only to an empty table.

```
error[migration_needs_empty_table]: a column SQLite adds only to an empty table
 --> migrations/0002_add_weight.sql:1:1
  |
1 | ALTER TABLE items ADD COLUMN weight INTEGER NOT NULL;
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ SQLite's words: Cannot add a NOT NULL column with default value NULL
  |
  = why: the statement works here, where the tables have no rows, and fails on a database that has some: every row there needs a value for the new column, and SQLite takes only a constant for it
  = help: give the column a constant DEFAULT (`DEFAULT 0`, `DEFAULT ''`), leave NOT NULL out, or make the table again with the rows' values written by the migration: `framework/guide/changing-a-live-site.md`, "Change a table"
```

## `migration_failed`

SQLite cannot run a statement of the project's tables.

```
error[migration_failed]: SQLite cannot run a statement of the project's tables
 --> migrations/0002_add_weight.sql:1:1
  |
1 | ALTER TABLE itens ADD COLUMN weight INTEGER;
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ SQLite: no such table: itens
  |
  = why: the build runs `schema.sql`, and the migrations one after the other, on empty databases in memory, as a server does when it starts; this one stopped there
  = help: correct the statement. A table that is made again is made under a new name, filled, and renamed last, and a view that reads it is dropped first and made again after: `framework/guide/changing-a-live-site.md`, "Change a table"
```

## `foreign_key_no_parent`

a REFERENCES names a table that is not there.

```
error[foreign_key_no_parent]: a REFERENCES names a table that is not there
 --> schema.sql:2:27
  |
1 | CREATE TABLE lines (
2 |   item_id TEXT REFERENCES itens (id)
  |                           ^^^^^ schema.sql makes no table `itens`
  |
  = why: the server checks foreign keys: every write to this table would fail
  = help: correct the table's name, or make the table
```

## `foreign_key_deferred`

a foreign key checked only at the end of the transaction.

```
error[foreign_key_deferred]: a foreign key checked only at the end of the transaction
 --> schema.sql:6:38
  |
5 | CREATE TABLE lines (
6 |   item_id TEXT REFERENCES items (id) DEFERRABLE INITIALLY DEFERRED
  |                                      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ checked at the COMMIT, not at the write
  |
  = why: a row that breaks it would fail the COMMIT and not its own statement, after the operation is in the server's log, and a COMMIT that fails stops the server: one bad request would take it down
  = help: leave `DEFERRABLE INITIALLY DEFERRED` out, and write the parent's row before the child's
```

## `schema_file_too_large`

a file of the project's tables is too large.

```
error[schema_file_too_large]: a file of the project's tables is too large
 --> migrations/0002_add_weight.sql:1:1
  |
1 |
  | ^ more than 1048576 bytes
  |
  = why: the files are compiled into the server, and each migration is one transaction that a start waits for
  = help: keep the tables and the changes to their rows here; load data with a worker
```

## `migrations_too_large`

the migrations are too large together.

```
error[migrations_too_large]: the migrations are too large together
 --> migrations/0009_load_cities.sql:1:1
  |
1 |
  | ^ with this one they and schema.sql pass 4194304 bytes
  |
  = why: every one of them is compiled into the server
  = help: load data with a worker, not with a migration
```

## `migrations_too_many`

too many files in migrations/.

```
error[migrations_too_many]: too many files in migrations/
 --> migrations:1:1
  |
1 |
  | ^ more than 1000 migrations, or a directory of something else
  |
  = why: every migration is compiled into the server and run by every build, and the build stops at a bound
  = help: keep nothing but the migrations in `migrations/`
```

## `migrations_not_directory`

`migrations` cannot be read as a directory.

```
error[migrations_not_directory]: `migrations` cannot be read as a directory
 --> migrations:1:1
  |
1 |
  | ^ the system refused: NotDir
  |
  = why: the build reads the project's migrations from it; it follows no link, which may lead outside the project
  = help: make `migrations` a directory of the project and put the migrations in it
```

## `schema_file_unreadable`

a file of the project's tables the build cannot read.

```
error[schema_file_unreadable]: a file of the project's tables the build cannot read
 --> migrations/0002_add_weight.sql:1:1
  |
1 |
  | ^ the system refused: AccessDenied
  |
  = why: a migration the build left out would be a change that never reaches a database
  = help: let the build read the file (its permissions), or put the file itself where a link leads nowhere
```

## `engine_file_refused`

the browser's file does not parse.

```
error[engine_file_refused]: the browser's file does not parse
 --> framework/client.generated.js:3:25
  |
2 |   // src/page.ts:3:27
3 |   1: function (event) { /assets/a.txt },
  |                         ^ a browser stops here: Invalid regular expression flags
  |
  = why: every page of the project loads one file, the engine and the project's handlers, bindings and scripts in it, and a browser that cannot parse it runs none of it; the build parses the file as it is served, whole, before it serves it
  = help: the place is in no piece of the project's code that the build can name (an error in a piece is said at its handler file): read the line in `framework/client.generated.js`; a comment above it, if there is one, names the handler file, line and column it came from
```
