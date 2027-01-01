# The Zig sidecar's adapter

Working, not official. It runs a project's actions written in Zig in a program of
their own, beside the server, as `packages/ts` runs those written in TypeScript. An
action imports one thing, `const t = @import("kissly");`, and is compiled into the
program: a phase of another shape does not compile, and the error names the action
and the phase.

What it does today: over a pipe, it answers both CALLs of a request of two trips
(`route_prefetch`, then `handle_render`), and the one CALL of a request of one trip,
with `rerouted` when the rows it was sent were read for other parameters.

What is missing, each answered with a failure that says so, or not offered by the
types:

- serving a running server (shared memory, the core, the control socket), so no
  project can be run with it, and `kissly new`, `build` and `dev` do not know it;
- workers, crons, and the actions a worker submits (`submitted_prefetch`);
- packed files, `ctx.call`, `ctx.action`, `keep` beside a refusal, and revoking a user;
- the visitor of a cron's run, which has none: `ctx.visitor` will be `?u128` there, and
  stays `u128` for a request;
- the build's page step: client code in a page is not compiled (below);
- the place of a failure, the line to open: it is always empty.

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
  no bytes fails the request, by name. This is the TypeScript adapter's rule. One
  difference: a name the request does not have is `null` in Zig, which is no id, where
  TypeScript's `undefined` fails the request.
- **No id is null.** `ctx.id` is `?u128`. Bound to a statement, null is NULL.
- **A read gives one row or a list**, and the field of `Prefetch` says which: `?Row`, or
  `[]const Row`, never optional: no rows is an empty slice. Anything else there is refused
  by the build. The most rows is said once, at the read: `storage.query_all(Row, 50, sql,
  .{})`. One more fails the request, by name, so the SQL has a `LIMIT` of no more.
- **Rows live as long as the CALL.** They and their text are in the adapter's memory,
  which is written over with zeros when the request is answered: a slice kept past it, in
  a `var` outside the functions, is a fault.
- **A prefetch may run twice for one request**: once to say what it reads, and again when
  the rows arrive, to say how many each list may hold. It is never given a row.
- **An action writes all four phases.** A handle that decides nothing says so, and the
  build refuses an action without one: `pub fn handle(_: Context, _: *t.Db)
  t.HandleResult { return .{ .status = .ok }; }`.
- **A handle always writes its status**, `return .{ .status = .ok };` too: `.{}` does not
  compile.
- **A write says the rows it changes** in its third argument: `.{ .rows = 1 }`, or
  `.{ .rows = .any }` for a write that may rightly change any number. The server saves
  nothing when another number changed. It is `.{}` for an INSERT of one row, which makes
  it or fails; for any other write the handle makes on its own `db`, the build asks for
  the rows. It does not see a write that a helper function makes.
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

Replay over the pipe. The program is given CALLs on standard input and writes its
READY and its answers to the descriptor named by `FRAMEWORK_REPLAY_FD`, 3 or above:

    FRAMEWORK_REPLAY_FD=3 <program> replay <calls 3>answers

It ends with 0 when its input ends, 1 when the input is no CALL or a pipe is broken,
and 2 when it was started another way. A failure's reason is on standard error too.
No command installs the program yet: `build_zig_adapter` in `build.zig` compiles it
from `src/main.zig`, the scanner's project file and its table of actions
(`--zig=process --project-zig=<file> --actions-zig=<file>`).

The adapter's own tests, over the project in `app/`:

    ./zig/zig build test-zig-adapter

## The kit's app

`kit_app/` is the kit's app written in Zig, answered as the TypeScript copy of it is. The
kit copies the folder, scans it, and runs the two commands of `app` in `adapter.json`: a
build step of this repository that compiles what the scan wrote (`zig-adapter-app`), and the
program over the pipe. `test/kit_app_test.zig` asks it what the kit asks.

- **`throw_at`** fails in the lifecycle its request names. A lifecycle in Zig returns no
  error, so there is none to throw, and a panic is the end of the process. What fails a
  request and leaves the process alive is a call that is given what it cannot take, one in
  each lifecycle:

  | Lifecycle | The call | The failure's class |
  |---|---|---|
  | route | `t.Message.init` with an id of no text | threw (1) |
  | prefetch | `ctx.random.id("")` | over a limit (3) |
  | handle | `ctx.random.id("")` | over a limit (3) |
  | render | `page.html` with a control character | threw (1) |

- **`leave_behind` is not written.** It would put its request's text on what a lifecycle is
  given, for the next request to find. A Zig struct takes no field at run time, every
  pointer in what a lifecycle is given is const, and `storage`, `db` and `page` are made for
  each CALL. What is left is the file's own `var`, which is not something it was given.

## The same answers as TypeScript

`examples/first-app-zig` is `examples/first-app` with its actions written in Zig: the
same names, routes, SQL, statuses, markup, schema and tests.

    ./zig/zig build test-adapter-replay

runs the TypeScript application on a real server, sends it its own tests and random
requests, and gives each CALL it answered to both adapters. This one's answers have to
be the TypeScript adapter's, the same bytes, with the actions as they are written; and
those have to be the recorded ones, but for the pages the build rewrote. Two actions more
are in both (`src/testdata/adapter_replay/src` and `test/replay/src`): one reads by the
visitor, one by the user and the time. The tool, `src/adapter_replay.zig`, is given an
adapter's folder with its `adapter.json`, and the application's folder as it was built
for that adapter; it knows no language.

**A page in Zig does not work in a browser yet when it has client code.** Kissly's build
compiles the client code in a TypeScript page (`<script type="kissly">`, `{{name}}`) and
adds the engine to it. It has no such step for a page in Zig, which is sent as it is
written: in `examples/first-app-zig` the list is shown, and its form and its buttons do
nothing. The adapter's answers are held; the build's page step for Zig is owed.

Where the two are not one application: a body `create_item` cannot read makes the
TypeScript route throw, and the Zig route answer null; a name that is no text is made
text there and is no request here; and the spaces trimmed off a name are here a space
alone. The replay sends none of these, nor a request that fails: why one failed is said
in each language's own words.

## What no document said

What was learned from another adapter's source, or the server's, because
`docs/internal/sidecar-protocol.md`, the vectors in `packages/vectors/` and
`packages/core/sidecar_core.h` do not say it.

The pipe:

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
- The row sets are in the order of the action's prefetch keys, and a set with no row still has its columns' names: `src/dte/protocol.zig`.

Answering:

- A failure's text begins with the phase and the action, `[handle] .add_note: `: `packages/ts/src/failure.ts`.
- `declarations_max` is counted from the number of queries to the end of the keys: `packages/ts/src/answer.ts`.
- An infinite float may be bound, only NaN is refused: `packages/ts/src/serde.ts`.
- `page_max` counts the bytes of markup alone; selectors are not in it: `packages/ts/src/items.ts`.
- A route's data over the project's `body_max` is refused by the adapter, in the route's name: `packages/ts/src/answer.ts`.

Where the document is behind the code:

- It writes the context as 72 bytes in the args of `route_prefetch` and `handle_render`; it is 92: `src/dte/protocol.zig`, `operation_context_size`.
- Its table of a handle's answer has the session bytes 0 to 2; there are two more, a revoke (3) and a revoke with a sign-in (4): `src/dte/protocol.zig`, `SessionByte`.
