# Writing an adapter: the rules

An adapter runs a developer's actions, written in one language, beside the
Kissly server. These are the rules it is held to, and before them where to
begin.

`zig build test-kit -Dadapter=<folder>` runs an adapter against them and
prints, for each rule: met, NOT MET, not checked yet, or declared by the
author. It runs the adapter's code, with your rights. Without
`-Dkit-report=print` it also compares the report with the one kept in
`packages/kit/reports/`, and a new adapter has none yet.

## Before the rules: whose code it is

**We don't own a language's syntax. We provide the primitives we are
responsible for, and they have to work with it.** (The owner, 2027-01-01.)

Inside a handler, the code belongs to the developer and their language: its
loops, helpers, libraries, errors, how it builds HTML, and how it is split
into files. We check what goes in and what comes out. We refuse a way of
writing something only when allowing it would break a promise we make, and
the error says which promise.

The right output is not the whole test. Some code answers well today and
still breaks a promise:

- It reads the clock, a random number or the network while it decides: the
  request, replayed later, answers something else.
- Its SQL cannot be read by the build: the query works, and nobody checked
  it before it ran.
- It changes data by another way than `db`: the change is not saved, or
  undone, with the rest.

Ask of every refusal, yours and ours:

1. Which promise breaks without it? If none does, take it out.
2. Can the result be checked instead of the code? Then check that.
3. If the code must be held, is it held as little as can be, and does the
   error say why?

**The rule doesn't mean adding helpers for every language's habits. We
allow more, but we don't provide more.**

## Where to begin

| What | Where |
|---|---|
| Every byte of a CALL and of its answer, and what each answer means | `docs/internal/sidecar-protocol.md` |
| The library that does the hand-off with the server, which you link | `packages/core/sidecar_core.h` |
| A whole loop over it, for requests and for a worker, which a test runs | `packages/core/serve.c` |
| The bytes to test your reader and writer with | `packages/vectors/` |
| Every name you give a developer | `packages/vectors/surface.json` |
| The app to write in your language | `packages/ts/kit_app/src/`, which every other copy follows |
| Two whole adapters | `packages/zig/`, `packages/rust/` |
| What an author had to read out of another adapter's source | `packages/zig/README.md`, "What no document said" |

An order that gives you something to run at each step:

1. **The form.** `adapter.json` in your adapter's folder, with the commands
   you do not have yet empty and why under `absent`. The kit runs, and says
   what is missing.
2. **The vectors.** Read the rows and the CALL, write the RESULT, with no
   server and no process: `bytes` is met file by file.
3. **The pipe.** A command that answers CALLs from standard input
   (the protocol page, "Replay's pipe"). Most rules are asked this way, and
   it needs neither the library nor shared memory.
4. **The loop.** The same code behind `serve.c`'s loop, in your language.
   The rest of the rules are asked this way.

One part is not yours alone: the build has to read your language's files,
to know each action, its statuses and its queries. That reader is in
Kissly's scanner (`src/annotation_scanner.zig`, the table `adapters`), and
adding one is a change to this repository. Until it is there your copy of
the app cannot be built, and step 2 is the one to do.

## adapter.json

The form is strict: a field it does not know, or one missing, is refused
with its line. Copy one of the three there are. What each field is for is
said in `src/kit_forms.zig` (`Adapter`, `App`); these are the ones that are
not plain from their names:

- **`version_oldest`, `version_command`**: the one number your language's
  releases are told apart by. The kit takes the first number the command
  prints, or the second where the first is 0. A language that has stayed at
  1, as Rust has, would be `1` for every release: cut the second number out
  in the command (`packages/rust/adapter.json` does, with `sed`).
- **`number_types`**: 1 where a whole number and a float are one type, as
  in JavaScript, and 2 otherwise. Only a language of 1 may pass over the
  rows of the vectors marked so.
- **`built`**: files your adapter's folder holds that are built and not
  written, which are left out of the report's digest of your source.
- **`vectors`**: for each file the kit requires, the command that reads it
  and fails when a case is not as it should be. A file left out is said to
  be unread; the rule `bytes` is then not met.
- **`commands`**: what a project of your language is run by. `serve` is
  the loop, `replay` the pipe, and `worker` runs one worker's code for
  `kissly check` (the protocol page, "A worker's own code, under `check`").
  The kit runs the app's own `replay` and `serve` and not these; of
  `worker` it only asks that it is there or `absent`.
- **`app.scan`**: the flags the scanner needs to write what your language's
  build reads beside an action, as `--actions-zig=$KIT_BUILD/...`. The kit
  names no language: what is not said here is not written.
- **`app.build`, `app.replay`, `app.serve`**: your copy of the kit's app
  built, then answering CALLs over the pipe, then as a server starts it.

Every command runs under `sh -c`, and the kit gives it:

| Name | What it is | `vectors`, `version_command`, `benchmark` | `app` |
|---|---|---|---|
| | the folder it runs in | your adapter's | a copy of `app.folder`, new for each fault planted |
| `KIT_ORIGIN` | your adapter's own folder | yes | yes: the only way back to it |
| `KIT_TMP` | a folder for what the command writes | yes | yes |
| `KIT_VECTORS` | the vectors to read | yes | no |
| `KIT_BUILD` | the build's files, counted from the folder it runs in | no | yes |

**Read the vectors from `KIT_VECTORS`, when the test runs.** To see that
your tests look at every case, the kit changes one in a copy of the folder
and runs your command again, which must then fail. Tests that compiled the
vectors in, or that read `packages/vectors` whatever they are given, pass
with the change in front of them, and `bytes` is NOT MET. Without the name,
when you run your tests by hand, read `packages/vectors`.

## Values

A statement's parameter and a row's value are one of five: an integer, a
float, a text, bytes, or null (the protocol page, "Type Tags").

**A boolean is not a sixth, and every language has it all the same**, if it
has one at all. Given as a parameter, `true` is the integer 1 and `false`
the integer 0. Read from a row, where your language says what a column is,
0 is false and 1 is true, and anything else is refused like any cell of the
wrong type: 2 is a mistake of the row's, not a `true`. A language that
reads a row with no types gives the integer as it is. The kit's app has
both (`items.sold_out`, `notes.pinned`), and `param_vectors.json` has the
cases: `values`, and `booleans` for a cell.

## 1. Every phase says what happens next

Kissly makes it happen. Saying nothing is illegal.

| Phase | How it says it |
|---|---|
| `route` | returns whom the request is for, or that it is not its own |
| `prefetch` | returns what to read |
| `handle` | returns a status, and lists its saves with `db` |
| `render` | writes what the person sees with `page` |

So a phase never passes an error up. A function it calls may; the phase
settles the result. When a phase says nothing all the same, your adapter
does not guess:

- **An error comes up out of a phase.** Answer the call with a failure that
  names the phase and the action (`[handle] .add_note: why`). Nothing is
  saved. The process answers the next request as if this one had not been.
- **A route gives back nothing.** Answer that it declined the request, as
  a route that returned nothing. Never take it as one that matched.
- **A handle gives back nothing, or a status of no characters.** Fail the
  request. Nothing it asked to save is saved.
- **A render writes nothing.** Fail the request, in the render's name.
- **A worker's run returns and named no action.** It has failed. Answer with
  a failure of the class `threw`, with the words "returned without naming an
  action", and name the worker. Its failure action then runs.

All of this is held when the action runs, the same in every language. No
build check of your own is asked for.

```ts
export function render(ctx, page) {
  if (ctx.status === "ok") page.html("<p>Saved</p>", {});
  // wrong: any other status writes nothing
}
```

Checked by the kit, of every language: a request that fails is answered
with a failure, and the requests after it are answered as before
(`after-throw`). A route that gives back nothing is declined as one that
returned nothing (`says-route`; only a language with two nothings, as
JavaScript's `undefined` beside `null`, can write one: where the one
nothing is how a route declines, the rule is for `refused`, below). A handle that gives back nothing
(`says-handle`) or a status of no characters (`says-status`), and a
render that writes nothing (`says-render`), fail the request, and nothing
is saved. An error that escapes a lifecycle fails its request as thrown
(`says-error`). A worker's run that named no action has failed in the words
above, and one that names an action is carried (`says-worker`).

Where the build or your compiler refuses one of these, so that no such
action can be written, say so under `refused` in `adapter.json`: the
rule, one text of a file of your copy of the kit's app and what to put in
its place so that the action says nothing there, and the message the
build then gives. The kit makes the change in a copy and builds it. When
the build fails with that message, the report says the rule is refused:
neither met nor not checked. When the build takes it, or fails with
other words, the rule is NOT MET. With nothing under `refused` the rule
is asked like any other.

## 2. Everything Kissly offers, and nothing of its own

What your adapter does not have yet, it refuses in words.

Your adapter adds no utility of its own. Beside Kissly's names, a developer
meets only what is standard in their language: its own JSON reader, its own
lists, its own way to write text. What they can write in a few lines is
theirs to write.

An action reads as ordinary code of its language. Someone who knows the
language and not Kissly should find nothing odd in it but Kissly's names.
Where Kissly's shape and the language's habit differ, the language's habit
decides how it is written, and never what it does.

Checked by the kit's app, which uses each thing Kissly offers (`everything`;
the app does not reach everything yet). That you added no utility
(`nothing-added`) and that an action reads as ordinary code (`idiomatic`)
are declared in `adapter.json`. No check judges them: we read the kit's app
as you wrote it in your language.

## 3. One list holds every name

Every name a developer can use is a row of `packages/vectors/surface.json`.
A new name goes to all languages or to none. Each language keeps its own
way of writing it: the case of a name, how options, "nothing" and lists are
written, a type's name, who holds the bytes of a result.

Not checked by the kit yet (`one-list`): the list does not cover every name.

## 4. We do not stop a dishonest author

An adapter is code a person chooses to run, like any open source package.
The kit helps an honest author find mistakes and shows a user which rules
an adapter does not meet. A report that arrives with an adapter does not
count. "Official" is our word: we read the code and ran the checks
ourselves.

## An adapter with nothing to do sleeps

A server gives a process work now and then, and a machine runs other
things beside it. A process that waits for work by looking, again and
again, takes a whole processor for nothing, on every machine it runs on,
and an adapter whose tests all pass would still do it. So the kit asks it
of your own loop, by a run, and not of your word.

The kit starts the app with your `serve` command, as a server starts it:
it gives `SHM`, `SOCK`, `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS`, reads the
READY from the socket, and gives CALLs through the shared memory. Then:

- `served`: a share of the requests it asked over the pipe get the same
  bytes this way, and the process ends when its socket closes.
- `sleeps`: after its last answer the process is left alone. One second is
  its own, to go on looking if it likes: how long it looks before it rests
  is what its speed is made of, and is not asked. Over the three seconds
  after that, the processor time of its processes (their own time, as the
  kernel counts it in `/proc`, so a busy machine adds nothing) is at most
  a fifth of one processor. A loop that only looks uses five times that;
  one that sleeps a millisecond between looks, a fifth of it.
- `wakes`: the request after that rest is answered within ten seconds,
  with the same bytes as before. Nobody passes by sleeping through it.

- `memory`: 360,000 requests, the pipe's mix, and after every 6,000 the
  memory that is the processes' own is read (`RssAnon` and `VmSwap` in
  `/proc/<pid>/status`, summed over the group: file pages and the shared
  region move with the machine, these do not). The first half is warm-up
  and is not judged: a runtime may take a hundred thousand requests to
  settle. Then the lowest reading of the last sixth against the lowest of
  the first sixth after warm-up. Met when that floor grew by less than 64
  bytes a request. A process that ends or is replaced during the run is
  its own failure, not a small reading. Nothing in it is a time. It takes
  minutes, so it is part of a long run only (`zig build test-kit
  -Dkit-long`, which CI runs); a short run prints NOT CHECKED for it with
  that reason, never met.
- `hand-off`: 2000 requests with a CALL out in every slot at once, the
  ones that make exactly each limit among them, so the largest frames
  there are. Every answer is the bytes the pipe gave. A loop that stores
  an answer for another CALL, or gives one CALL the bytes of another,
  shows here and nowhere else.
- `after-bug`: the app's action `end_process` has a bug in its handle
  that ends the process, by whatever ends one in your language: a panic
  where nothing catches it, and an exit where a panic is caught and only
  fails its request (as TypeScript's and Rust's copies do). It is
  given its CALL while a CALL is out in every other slot. Its request has
  no answer; the others have their whole answer or none; the process is
  gone within ten seconds; and the process started after it answers 120
  requests as before.

- `failure`: the CALLs given the moment it says READY are answered, so
  READY is said only when it can answer. Killed from outside with CALLs
  out, the next process starts and answers as before: nothing a killed
  process held (a lock, a file) may keep its successor out. When its
  socket closes it ends, and no process it started is left.

Two things about a served process that an author should know before the
first run:

- **Every CALL has a request id of its own.** A server never gives two
  CALLs in a row the same id, and the shared core does not run a CALL that
  has the id of the one it ran last: it finishes it with no answer. The
  kit gives a new id with each CALL when it serves. Over the replay pipe
  every CALL has the one id, so a replay command must not refuse a
  repeated id.
- **When the socket closes, the process exits by itself.** The protocol
  asks that it exits and names no code: TypeScript's ends with 1, a C
  client of the core with 0, and both are right. What is NOT MET is a
  process still there ten seconds later, or one that a signal ended.

An adapter built on the shared core sleeps and wakes by the core's wait, and is
asked all the same. The app block of `adapter.json` names the command,
`serve`, beside `build` and `replay`; without it every rule of this section
is NOT MET.

## Your copy of the kit's app

Write each file of `packages/ts/kit_app/src/` in your language, with the
same action, address, SQL, statuses and markup. What the kit sends each
action and which rows it gives is in `packages/kit/app/app.json`; the
tables are in `packages/kit/app/schema.sql`.

- **Every field of a body comes as a JSON string**, whatever it holds.
  `.at_limit`'s count arrives as `"n":"21"`, and the action reads the
  number out of the text. A typed reader that expects a JSON number there
  turns every request of `limits` away.
- **Name the statuses in the order the TypeScript copy's handle does.** The
  build writes an action's statuses in the order the handle's text first
  names them, and `tree` compares what it wrote byte for byte: the same
  statuses in another order are NOT MET.

## The worker of the kit's app

`says-worker` is asked of a second, small app: the folder `worker` in your
copy of the kit's app, with one file, `src/end_run`. Its worker `.end_run` is
given `at` and `text`. With `at` of `unsaid` it returns and names nothing;
otherwise it names `.run_ended` with the `text`. Its failure action is
`.run_failed`. Write both with an empty prefetch and a handle that returns
`ok`. The kit builds it with your `build` command and runs it with `worker` of
the app block, the command `kissly check` runs a worker with.

Where your compiler takes no worker that ends without naming an action, give
the proof under `refused`, as for the other rules, with a file of that folder
(`worker/src/end_run.rs`). An adapter with no worker command is not asked, and
the report gives its author's reason.

## What the kit keeps of its app

Three rules hold your copy of the app to something kept in the repository,
the same for every language, which a person can read.

- `behaviour`: 64 requests of a seed of the kit's own, the same in every
  run, are asked of a fresh process over the pipe. Each answer is the one
  kept in `packages/kit/app/answers.txt`, byte for byte: the status, what
  is saved and the page, as the server is given them. Of a request that
  failed only the class is kept, since the rest is your language's own
  words. Of the action that throws (`.throw_at`) only that it failed is
  kept: what a lifecycle that fails is differs by language, and
  `says-error` judges the class of an error that escapes. So what a page
  says and what an action saves are the app's, not your copy's to choose: a
  copy that writes `<p>On sale</p>` where the app writes `<p>For sale</p>`
  is not met. The order of a JSON object's names is part of the bytes:
  write them in the order the app does.
- `tree`: the build's scanner reads your copy and writes what it read
  (`project.generated.zig`: the operations, their statuses and routes,
  the queries the server runs itself). It names no file and no language,
  so two copies of one app give the same bytes, and yours are the ones
  kept in `packages/kit/app/project.txt`. When your language cannot write
  `.leave_behind` (you name it under `absent`), yours are held, as
  strictly, to `packages/kit/app/project_without_leave_behind.txt`: what
  the build reads of a whole copy once that action's file is taken out.
  The kit makes it from a copy that has the action, never from yours.
- `one-list`: every call you give a developer is on the one list,
  `packages/vectors/surface.json`, with the list's arguments. The kit
  does not ask you for your names: the repository's check reads an SDK
  under `packages/` by its language's own compiler
  (`src/scripts/surface_check.ts`; a new language adds its reader there),
  and the kit asks that check. A call on no row, one the list has and you
  do not, and one with other arguments are each not met, and named. An
  exception kept in `surface_exceptions.json` is named like any other:
  the reason it is kept is not the kit's to weigh.

The kept files change only by a commit: `zig build test-kit
-Dkit-report=write` writes them from the adapter it runs, and whoever
commits them reads the difference.

## Every other rule

Made from `packages/kit/rules.json`, the list the kit runs. A test fails
when the two differ.

<!-- rules: made from packages/kit/rules.json -->
| Rule | What it says | Who checks |
|---|---|---|
| `bytes` | it decodes every case of every required vector file, with the command it names for each | the kit checks it |
| `same-answer` | the same CALL gets the same answer whatever CALLs came before it, and in a fresh process | the kit checks it |
| `no-leak` | no byte of an earlier visitor's CALL shows up in a later answer | the kit checks it |
| `after-throw` | a request asked after one that failed, in any phase, is answered as it was before, in whatever way the language has for a phase to fail | the kit checks it |
| `nothing-left` | nothing a phase leaves behind reaches another request by way of what the framework gives it | the kit checks it |
| `says-route` | a route that gives back nothing has declined the request as one that returned nothing, and is never taken as one that matched; asked of a language with a nothing beside the one that declines: one with a single nothing shows under `refused` that its route cannot end without either | the kit checks it |
| `says-handle` | a handle that gives back nothing fails its request, and nothing it asked to save is saved | the kit checks it |
| `says-status` | a handle that gives back a status of no characters fails its request, and nothing it asked to save is saved; asked of every language | the kit checks it |
| `says-render` | a render that writes nothing on its page fails its request, and nothing its handle asked to save is saved | the kit checks it |
| `says-error` | an error that escapes a lifecycle fails its request as thrown, and nothing is saved | the kit checks it |
| `says-worker` | a worker's run that returned and named no action has failed, as one that threw, and its reason says so; a run that names an action is carried | the kit checks it |
| `after-bug` | where a bug ends the process, only the request it was answering fails: no half answer is written, the process is gone, and the one that takes its place answers the next as before | the kit checks it |
| `limits` | what an action makes exactly at a limit is carried whole, and one past it is refused as over a limit | the kit checks it |
| `malformed` | a CALL that cannot be read is refused as one, never answered as if it were good, and the request after it is answered as before | the kit checks it |
| `memory` | its memory stays flat over a long run of CALLs: served 360,000 requests, the floor of its processes' own memory does not grow over the second half, by more than 64 bytes a request | the kit checks it |
| `route-id` | a route that returns an id that is not one (32 lowercase hex digits once its dashes are removed, not all zeros) has declined the request, and the answer names the action and what it returned; an empty text as an id fails the request; an id is carried as it is | the kit checks it |
| `behaviour` | the kit's app, written in it, passes the shared tests: requests of the kit's own seed get the answers the kit keeps (app/answers.txt), byte for byte; of one that failed only its class, and of the action that throws only that it failed | the kit checks it |
| `failure` | READY only when it can answer: the CALLs given the moment it says so are answered; killed with CALLs out, the next one starts and answers as before; when its socket closes it ends, and leaves no process behind | the kit checks it |
| `hand-off` | every byte that passes through its own loop arrives whole: with a CALL out in every slot at once, the largest frames among them, each answer is the bytes the pipe gave | the kit checks it |
| `served` | a share of the same CALLs, given over shared memory to the app as its serve command starts it, gets the same answers as over the pipe, and the process ends when its socket closes | the kit checks it |
| `sleeps` | with nothing to do it sleeps: a second after its last answer, its processes use under a fifth of one processor, by their own processor time; it catches a loop that never rests, and does not judge what a look every millisecond costs | the kit checks it |
| `wakes` | the request that comes after it has rested is answered, with the same bytes as before | the kit checks it |
| `tree` | the build's output for the kit's app equals every other adapter's: what the build reads out of its copy (operations, statuses, routes, the server's queries) is what the kit keeps (app/project.txt), or, of a copy whose language cannot write leave_behind, the same without that action (app/project_without_leave_behind.txt) | the kit checks it |
| `everything` | it gives a developer everything the framework offers, in their own language: the kit's app uses each thing, and what an adapter lacks is refused in words | the kit will check it; not yet: the kit's app has requests, reads, saves, random and a sign-in, and a worker that only ends; no cron, live page or packed file yet |
| `one-list` | every name a developer can use is on the one list of all languages (packages/vectors/surface.json), read by its language's compiler; a name on no row is not met, a kept exception too | the kit checks it |
| `benchmark` | it has its benchmark, which runs and prints its figures | the kit checks it |
| `messages` | its message for each situation names the developer's file and line | the kit will check it; not yet: the message rules wait until a second language has been through the kit |
| `clock` | an action cannot read the machine's clock in a phase | the author declares it; we read the code |
| `randomness` | an action cannot draw randomness other than the operation's | the author declares it; we read the code |
| `outside` | an action cannot reach the network, files, timers or another process in a phase | the author declares it; we read the code |
| `state` | nothing an action keeps in memory reaches a later CALL | the author declares it; we read the code |
| `one-core` | the shared core is linked once in a process, and the adapter has no hand-off of its own | the author declares it; we read the code |
| `nothing-added` | it adds no utility that is not standard in the language | the author declares it; we read the code |
| `idiomatic` | an action reads as ordinary code of its language | the author declares it; we read the code |
<!-- rules: end -->

A row of the vectors is passed over only when the vectors mark it (`skip`).
No speed is judged: a figure names its machine, or says "not measured".
