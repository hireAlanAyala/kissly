# The Zig sidecar's adapter

Working, not official. It runs a project's actions written in Zig in a program of
their own, beside the server, as `packages/ts` runs those written in TypeScript. An
action imports one thing, `const t = @import("kissly");`, and is compiled into the
program: a phase of another shape does not compile, and the error names the action
and the phase.

What it does today: beside a running server and over a pipe, it answers both CALLs of a
request of two trips (`route_prefetch`, then `handle_render`), and the one CALL of a
request of one trip, with `rerouted` when the rows it was sent were read for other
parameters.

Every command of `kissly` works for a project of Zig, which `kissly new --zig` makes
(`docs/guide/zig.md`).

What is missing, each answered with a failure that says so, or not offered by the
types:

- in `audit.txt`, the list `kissly check` writes: the asserts of an action, and whether a test
  ran them. They are the language's own, and nobody is told when one runs. SQL that is in a
  helper, or made of more than texts of the file, is not in it either, which it says;
- for a worker: `db` given on to a helper is not refused as TypeScript's is. `kissly
  check` runs its own code
  (`src/worker_run.zig`), on the machine's clock: a Zig worker is given no clock and no
  signal, so a request it sends with no limit of its own is waited for until `check`
  stops the run, ten seconds, and a worker that does not stop at its timeout is not found;
- the place of a failure, the line to open: it is always empty.

## Workers

A handle starts a worker with `t.worker.<name>(ctx.id, data)`, and a worker is a function
under `// [worker] .<name>`, `pub fn <name>(ctx: t.WorkerContext(Data), db: *t.ReadDb) !void`.
It reads with `db.query(Row, sql, parameters)`, which gives `?Row`, null for no row and for
nothing else, and `db.query_all(Row, max, sql, parameters)`, and ends by naming one action,
`t.action.<name>(ctx.id, data)`. `t.worker` and `t.action` have a function for each worker
and each action of the project, so a name that is none and data of another type do not
compile. An error the worker returns is a failed run, and its `// failed` action runs.

- The server starts the same program again for workers, and a worker runs there, one at a
  time in a process: it blocks while the server answers a query.
- A worker may allocate, with Zig's own allocators. The rows of its queries are in memory
  the adapter takes for the run and gives back when it ends, 128 MiB at most
  (`run_size_max`). A request's lifecycles still allocate nothing.
- What a worker calls returns no error to it. A read that failed, a query the server
  refused or a file the store did not give, ends the run there as failed, and so does the
  server's stop of the run when a read sees it: the worker's code does not go on, so null
  is only ever "no row". The run's process ends with it, as a function cannot be left from
  outside, and the server starts another (`worker.zig`, `read_settle`; `serve.zig`,
  `Asking.end`). It says it is leaving before it gives the failure over (`sidecar_leave`),
  so the server gives it no run that would be lost with it. A second action named and an action the worker's body does not name are
  kept, what follows does nothing, and the run has failed when the function returns.
- A run that returns and has named no action has failed, `returned without naming an
  action`, as in TypeScript: every path of a worker names one.
- The action a worker names, and its failed action, have a prefetch and a handle. No
  visitor asks for them, so their `ctx.visitor` is `?u128`; a request's stays `u128`. The
  build finds such a context by a public name in the action's file, `pub const Context =
  t.HandlerContext(Prefetch, Data, Status);`, and the project does not compile without it.
  Two actions that share one such type share its visitor's type.
- The data of a failed action is what the server says of the run (`worker`, `ended`,
  `reason`, `data`, and `named` when the run had named an action). Fields its struct does
  not have are passed over.

A cron is `// [cron] .<name>` with `// every`, and a prefetch and a handle under their own
annotations, as in TypeScript. Its `ctx.visitor` is `?u128` too, and null; its id is null
and its data a struct of no fields. Its handle dispatches as a request's does.

## Packed files

The three names after `t.` are in one place, `src/sdk.zig`.

- `ctx.packs` has a field for each text of the action's data, `?[]const u8` too: the file
  it names, with `name`, `size`, `kind` and `public`, or null when the server does not
  know the text as a file of its own. `const photo = ctx.packs.photo orelse return .{
  .status = .not_a_photo };`. A field the data does not have does not compile.
- `page.pack(name, .{})` answers with the file, and `page.pack(name, .{ .download =
  "contract.pdf" })` has it saved under that name. It is the whole answer: a piece before
  it or after it fails the render.
- `t.pack_delete(name, .{})` in a handle deletes the file with the handle's save.
- In a worker, `t.pack(bytes, .{ .type = "image/jpeg", .public = false })` keeps the bytes
  in the store and gives the name to save in a row, and `t.unpack(name, .{})` gives a
  file's bytes, in the run's memory. Who may see the file is always said: without
  `.public` the worker does not compile. Each asks the server for an address, as one of
  the run's queries, and sends or fetches the bytes itself (`src/store.zig`); a store that
  could not answer is asked twice more. Refused, each ends the run
  there, as failed: nothing of the worker runs after it.
- The build reads each use in a Zig file, as it reads TypeScript's, so the server of a
  project that takes, shows, packs or deletes files has its store.
- Not as TypeScript yet: a request to the store has no time limit of its own (the
  worker's `// timeout` ends a run that hangs there), and a packed file's name inside a
  list of the action's data is not refused by the adapter.

A route is given at most four parameters, its path's and its query's together. That is
the framework's limit and not this adapter's (`max_route_params` in
`src/dte/parse.zig`): a route with more is a build error in every project.

What a CALL holds, or an action gives a function of `kissly`, fails that request by
name and the process answers the next. A CALL is exactly as long as its fields say: one
that is shorter, has bytes left over, or holds a value of no type is refused as one that
cannot be read (`test/cut_test.zig` cuts each kind at every byte). Only a panic in an
action's own code ends it: an index past its end, an `unreachable`, an `assert` of its own.

## How an action is written

The four functions of an action, in the order they run, are in `app/src/notes.zig`. What
an action may write after `t.` is a closed list (`src/sdk.zig`, held by
`test/names_test.zig`), the same things every language has. What is not on it is the
language's own: `std.json` for a body, a buffer on the stack for text that is put
together, `std.debug.assert`.

- **A route gives an id as text**, `params.get("id")`, or `null` for none: 32 lowercase
  hex digits, with or without dashes, and not all zeros. Text that is no id turns the
  request away, as returning null does, and the server's record shows the text. Text of
  no bytes fails the request, by name. This is the TypeScript adapter's rule.
- **`params.get` takes a name of the route's match line**, its path's or a `// query`'s, and
  gives `null` for a `// query` one that the request does not have. Any other name is a
  mistake and never "no id": the build refuses it where it can read it, and a name made at
  run time fails the request. TypeScript finds only the one that was to be the id.
- **No id is null.** `ctx.id` is `?u128`. Bound to a statement, null is NULL.
- **A read gives one row or a list**, and the field of `Prefetch` says which: `?Row`, or
  `[]const Row`, never optional: no rows is an empty slice. Anything else there is refused
  by the build. The most rows is said once, at the read: `storage.query_all(Row, 50, sql,
  .{})`. One more fails the request, by name, so the SQL has a `LIMIT` of no more.
- **Rows live as long as the CALL.** They and their text are in the adapter's memory,
  which is written over with zeros when the request is answered: a slice kept past it, in
  a `var` outside the functions, is a fault.
- **A prefetch may run twice for one request**: once to say what it reads, and again when
  the rows arrive, to say how many each list may hold. It is never given a row. Both runs
  are given the same time, randomness, id, visitor, user and data, so they ask for the same.
  A second run that asks for other reads than the rows that came fails the request, as far
  as the rows show it: their number, their columns, more than one row for a `?Row`, more
  rows than a list may hold. The SQL and its parameters do not come back with the rows, so
  a prefetch that reads something else, a clock of its own or a `var`, is not found out.
- **An action writes all four phases.** A handle that decides nothing says so, and the
  build refuses an action without one: `pub fn handle(_: Context, _: *t.Db)
  t.HandleResult { return .{ .status = .ok }; }`.
- **A handle always writes its status**, `return .{ .status = .ok };` too: `.{}` does not
  compile.
- **A refusal loses its writes**, as in every language: a status that is not `.ok` after a
  write is refused by the build where it reads both, unless the answer says `.keep = true`.
- **The session is the server's own**: `.session = .{ .sign_in = user }`, `.sign_out`,
  `.{ .revoke = user }` (out of every browser), `.{ .revoke_sign_in = user }` (that, and in
  again on this one).
- **`ctx.call`** is null, or the page that called and the number of its call:
  `ctx.call.?.page`, `ctx.call.?.order`. **`ctx.action`** is the action's name, as text.
- **A write says the rows it changes** in its third argument: `.{ .rows = 1 }`, or
  `.{ .rows = .any }` for a write that may rightly change any number. The server saves
  nothing when another number changed. It is `.{}` for an INSERT of one row, which makes
  it or fails; for any other write the handle makes on its own `db`, the build asks for
  the rows. It does not see a write that a helper function makes.
- **A signal's first value is the value itself**: `sig title = {s};` in a print that is
  given `.{note.title}`, whatever the placeholder. The build encodes it, in the copy it
  compiles. It has to see the values, so they are written at the print, `.{ ... }`, in order.
- **An id on the page**: `page.sig(.{ .id = ctx.id })` gives the browser its 32 lowercase
  hex digits as text, as TypeScript's does. The adapter knows it by its type: a `u128` is an
  id and nothing else here is one, so a count is given as another whole number. An id that is
  null fails the request, as null is no signal's value.
- **A render writes on its page** and returns nothing. The page's most bytes of markup
  are `t.page_max`, so that is the size of a buffer it is put together in:
  `var buffer: [t.page_max]u8 = undefined;`. The stack holds several at once.
- **A lifecycle leaves nothing for a later one**, nor for another request
  (`test/leave_test.zig`). The context is the request, the rows and the
  handle's status; a phase cannot write on it, nor on text in it, and what the handle
  returns has a status and a session and no field of the action's own. What the types do
  not stop: a `var` outside the functions, and `@constCast`. The build does not refuse
  either yet.
- **Each lifecycle says what happens next, by what it gives back**: a route returns a
  message or null, a handle a status, a render puts something on the page. None returns an
  error. A function it calls may, and the lifecycle settles it; a `try` in one does not
  compile. What says nothing is found when it runs, as in every language: a route that
  returns null has declined, and a render that writes nothing fails its request. A handle
  with no status does not compile. No build check looks for an error caught in silence.

## The two commands

Serving a running server, which starts the program itself:

    <program> serve

It reads where the server is from its environment (`SHM`, `SOCK`, `FRAMEWORK_ROLE`,
`FRAMEWORK_PROCESS`), as the TypeScript adapter does, and everything about the shared
memory and the socket is the core's (`packages/core/sidecar_core.h`). It is one process and
answers one CALL at a time. With nothing to do it sleeps, as long as the core says. It ends
with 1 when the server closes its socket. A CALL cut inside
its header gets no answer and the process goes on, as in TypeScript: that one request fails.
A failure's reason goes to the server, which logs it, and is not printed here.

Replay over the pipe. The program is given CALLs on standard input and writes its
READY and its answers to the descriptor named by `FRAMEWORK_REPLAY_FD`, 3 or above:

    FRAMEWORK_REPLAY_FD=3 <program> replay <calls 3>answers

It ends with 0 when its input ends, 1 when the input is no CALL or a pipe is broken,
and 2 when it was started another way. A failure's reason is on standard error too.

Every build of a project leaves the program beside that build's server: `kissly build` as
`framework/bin/actions`, `kissly dev` as `framework/dev/bin/actions`. `kissly replay`
compiles it from the source as it is now and runs a copy of it, as a `dev` beside it may
put another in its place. In this repository `build_zig_adapter` in `build.zig` compiles
it from `src/main.zig`, the scanner's project file and its table of actions
(`--zig=process --project-zig=<file> --actions-zig=<file>`).

The adapter's own tests, over the project in `app/`:

    ./zig/zig build test-zig-adapter

Those of them that read `packages/vectors/` run alone in seconds, and the kit runs them
for each file of vectors `adapter.json` names:

    ./zig/zig build test-zig-vectors

## The kit's app

`kit_app/` is the kit's app written in Zig, answered as the TypeScript copy of it is. The
kit copies the folder, scans it, and runs the two commands of `app` in `adapter.json`: a
build step of this repository that compiles what the scan wrote (`zig-adapter-app`), and the
program over the pipe. `test/kit_app_test.zig` asks it what the kit asks.

- **`throw_at`** fails in the lifecycle its request names. An error cannot escape a
  lifecycle in Zig; `throw_at` fails by a call the adapter refuses, one in each lifecycle,
  which leaves the process alive, as a panic would not:

  | Lifecycle | The call | The failure's class |
  |---|---|---|
  | route | `t.Message.init` with an id of no text | threw (1) |
  | prefetch | `ctx.random.id("")` | over a limit (3) |
  | handle | `ctx.random.id("")` | over a limit (3) |
  | render | `page.html` with a control character | threw (1) |

- **`leave_behind` is not run, because** it would put its request's text on what a
  lifecycle is given, for the next request to find, and that cannot be written: a Zig
  struct takes no field at run time, every pointer in what a lifecycle is given is const,
  and `storage`, `db` and `page` are made for each CALL. What is left is the file's own
  `var`, which is not something it was given.

## The same answers as TypeScript

`examples/first-app-zig` is `examples/first-app` with its actions written in Zig: the
same names, routes, SQL, statuses, markup, schema and tests.

    ./zig/zig build test-adapter-replay

runs the TypeScript application on a real server, sends it its own tests and random
requests, and gives each CALL it answered to this adapter, whose answer has to be the
recorded one, the same bytes, for every CALL. Two actions more
are in both (`src/testdata/adapter_replay/src` and `test/replay/src`): one reads by the
visitor, one by the user and the time. The tool, `src/adapter_replay.zig`, is given an
adapter's folder with its `adapter.json`, and the application's folder as it was built
for that adapter; it knows no language.

The pages are in that. Kissly's build compiles the client code in a page
(`<script type="kissly">`, `{{name}}`) and adds the engine to it, in a copy of the actions,
`framework/run/`, each line where it was; the program is compiled from the copy, and its
fingerprint is the copy's. The files you edit are never written. The compiler and a panic's
stack name your file, and the same line: `kissly` and the program write its path in place
of the copy's (`src/dte/stdx/copied_path.zig`).

Three things of Zig's own are not in that copy, or not read:

- an `@import` of a `.zon` file, which the build refuses. A text in it could reach a page
  unchecked; the build would have to read it as it reads a `.zig` file's strings;
- an `@embedFile` of a file outside `src/`, which the compiler says is not there. The build
  would have to follow it as it follows an import. One inside `src/` is there;
- a page's first value, `sig title = {s};`, in a print whose text is a `const` of another
  file. The build refuses it. It would have to follow the name there, and two prints of one
  text may give it values of two kinds.

Where the two are not one application: a body `create_item` cannot read makes the
TypeScript route throw, and the Zig route answer null; a name that is no text is made
text there and is no request here; and the spaces trimmed off a name are here a space
alone. The replay sends none of these, nor a request that fails: why one failed is said
in each language's own words.

## What no document said

What was learned from another adapter's source, or the server's, because
`docs/internal/sidecar-protocol.md`, the vectors in `packages/vectors/` and
`packages/core/sidecar_core.h` do not say it.

The pipe (since written down in `docs/internal/sidecar-protocol.md`, "Replay's pipe"):

- Each frame, both ways, is `[len: u32 LE][frame]`, with no checksum: `packages/ts/src/replay.ts`.
- Answers go to the descriptor in `FRAMEWORK_REPLAY_FD`, and one below 3 is refused: `packages/ts/src/bin/framework-replay.ts`.
- The first frame written is a READY, before any CALL is read: `packages/ts/src/replay.ts`.
- That READY's fingerprint of the actions' code is the first 16 bytes of a SHA-256, read big-endian, and a hash of 0 is said as 1; which files are hashed, and in what form, is each adapter's (`fingerprint.zig` here): `packages/ts/src/fingerprint.ts`.
- That READY names the process 1, never a live one's, and the role of requests: `packages/ts/src/replay.ts`.
- The process ends when its input does; an input that ends inside a frame is an error: `packages/ts/src/replay.ts`.
- Standard output and standard error are the developer's terminal: `src/replay_command.zig`.

Reading a CALL:

- Bytes of a path or a body that are not UTF-8 become U+FFFD, and a byte order mark is kept: `packages/ts/src/dispatch.ts`.
- `route` is given a path's parameters as they were sent, not percent-decoded: `packages/ts/src/routing.ts`.
- A query is read in two steps. Its raw bytes are read as UTF-8 first; then `+` and `%XX` are read in each name and value, and the bytes that gives are read as UTF-8 again. So a raw C3 beside `%a9` is two U+FFFD and not `é`. The server's own reader takes a query of ASCII alone: `packages/ts/test/query_param_vectors_test.ts`.
- A `// query` parameter with the name of a path's takes its place: `packages/ts/src/route_request.ts`.
- A second trip whose body is empty has the data `{}`: `packages/ts/src/dispatch.ts`.
- The second trip's CALL carries the first one's context whole (its time, visitor, user, seed and order), the id and the data the route gave, and the rows; of what the prefetch declared it carries the number of the reads and the columns each gave, and not their keys, modes, SQL or parameters: `src/dte/server.zig`, `src/dte/sidecar_dispatch.zig`.
- A CALL cut inside its header (its tag, request id or name) never reaches the actions of a running TypeScript process: the core finishes it with no answer and looks at the next slot, the process lives, and the server fails that request (`it finished with no answer`). So does a CALL whose checksum does not match. Over replay's pipe the same bytes end the process: `src/dte/shm_process.zig` (`slot_claim`, `call_parse`), `packages/ts/src/shm_client.ts` (`poll`), `packages/ts/src/replay.ts`.
- The row sets are in the order of the action's prefetch keys, and a set with no row still has its columns' names: `src/dte/protocol.zig`.

Answering:

- A failure's text begins with the phase and the action, `[handle] .add_note: `: `packages/ts/src/failure.ts`.
- `declarations_max` is counted from the number of queries to the end of the keys: `packages/ts/src/answer.ts`.
- An id in a signal is a string of 32 lowercase hex digits, and null is no signal's value: `packages/ts/src/answer.ts`, `idRead`; `packages/ts/src/items.ts`, `sig`.
- An infinite float may be bound, only NaN is refused: `packages/ts/src/serde.ts`.
- `page_max` counts the bytes of markup alone; selectors are not in it: `packages/ts/src/items.ts`.
- A route's data over the project's `body_max` is refused by the adapter, in the route's name: `packages/ts/src/answer.ts`.
