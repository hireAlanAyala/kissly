# Many languages in one project

**Ruled, not started.** The owner approved this design on 2027-01-01 and asked
for it to be kept, not built: "Yes to the language designs. Don't start the
multi language just save the doc". Nothing here is built.

Ruled by the owner:

- A project may hold actions in many languages, each with its own sidecar. All
  parts of one action are in one language.
- `.framework` has one line for each file ending: `.ts = typescript`.
- Data that crosses languages is checked when the run begins, not by the build.

Decided by us: unit tests keep their one line, and a person joins the commands.

Read at `c7bd9915` and the unfinished Rust work beside it. Code moves: read it
again before building. Who read what is at the end. Nothing was measured.

## The page to read alone

**The MVP is one kind of line in `.framework`: a file's ending, and the sidecar that runs it.**

```
version = 0.1.0
body_max = 8192
.ts = typescript
.rs = rust
```

Nothing else is new for a person. An action's language is its file's ending. The line says
which sidecar gets files of that ending. All lifecycles of one action are in one file's
language, as ruled. A Zig plugin needs no line: the build finds `plugins/` by itself, as ruled.

**Each language is one program beside the server.** The build reads every action with the one
scan, writes each language's table of its own actions, and builds each program. The server is
compiled knowing which language has each operation, starts a program for each, and gives every
request, cron and worker's run to a process of the right one. Nothing on the wire changes.

**Languages never talk to each other. The server is the only crossing.** A handle in TypeScript
that starts a worker in Rust writes the worker's name and its data, as JSON, with its own
commit. The server gives that run to a Rust process. What the worker names goes back the same
way. This path is there today: the log holds a worker by name and its data as JSON text.

**A project with one language pays nothing.** The number of languages is known when the server
is compiled. With one, every comparison by language is compiled away and no process more is
started. With several, a request costs one more comparison for each request process when one
is chosen. No round trip, no copy and no byte on the wire is added.

**Versions of a language: Kissly manages none, and checks one number.** The person installs
their language. Each adapter states the oldest version it works with. The build reads the
installed version, refuses an older one and says which is needed. Zig is the exception it
already is: Kissly brings its own. The language's own pin file stays the person's and is
honoured by the language's own tools, because Kissly runs them from the project's folder and
writes no pin of its own. More under "Versions".

**Adapters: only the ones inside Kissly.** `typescript`, `zig` and `rust` are names of adapters
that ship in the `kissly` program, so they have its version and cannot drift from the server.
Somebody else's adapter is later. Two things keep that open and cost nothing now: the right
side of the line is a value that could later be a command, and the server holds each
language's command as data, not as code. The kit is what such an adapter would have to pass.

**The smallest piece that works:** a TypeScript project with one request action in Zig, both
answering from one server. Then a worker that crosses. Steps are at the end.

## The settings file

Three forms for the same project: a TypeScript application, an action in Rust, a worker in
Python, a Zig plugin. There is no Python adapter today, so every form refuses the Python part
until there is one.

**A. Ending to sidecar (ruled; the owner's own wording)**

```
.ts = typescript
.rs = rust
.py = python
```

**B. A list of languages (the form put to the owner before)**

```
languages = typescript, rust, python
```

**C. No line: the build finds the languages from the endings in `src/`**

| | A | B | C |
|---|---|---|---|
| Shows which sidecar a file goes to | Yes, a line for each ending | No: the ending's owner is known only to Kissly | No |
| An action in a file whose ending has no line | Refused, with the line to add | Refused | Cannot happen |
| A name Kissly has no adapter for | Refused, with the names it has | Refused | Cannot happen |
| Can later point an ending at another sidecar (Bun for `.ts`, somebody's own adapter) | Yes, the same line | No, a new setting | No, a new setting |
| What a person can get wrong | An ending the adapter does not read (`.ts = rust`): refused | A language listed with no action, or the reverse | Nothing; a copied `.rs` file adds a toolchain and processes with no line said |

A is best, and fails at nothing I could find. Its honest weak point: in the MVP the right side
can only be the adapter that reads that ending, so the line repeats what Kissly knows. It is
kept because it is where a person sees what the project runs, and because the same line is
what later points somewhere else. B says the same and has no room to grow. C has no rule at
all, and is what is ruled for plugins, but a new language adds a toolchain on the build
machine and processes on the server, and the owner's rule is that such a choice is asked for.

What A refuses, in proposed words (the owner's to change):

```
error: src/report.rs:3: an action in a file ending .rs, and .framework names no sidecar for it
  = help: add the line `.rs = rust` to .framework

error: .framework:5: `.py = python`: this Kissly has no adapter named python
  = help: it has typescript, zig and rust

error: .framework:4: `.ts = rust`: the rust adapter reads files ending .rs
  = help: write `.ts = typescript`

error: .framework:6: `.go = ./adapters/go`: an adapter of your own cannot be named yet
```

Decided by us, small and cheap to change:

- A line whose ending has no action yet is allowed; nothing is built or started for it.
- `.js` needs its own line (`.js = typescript`). One ending, one line.
- A file with no action in it (a helper) needs no line, whatever its ending.
- An action's comment in a file of an ending nobody reads is refused, not passed over. Today
  a `.rs` file in `src/` is skipped without a word.
- `new` takes one language, as today, and writes its one line.
- Today's parser knows five keys by name (`project_settings.zig`); a key that begins with a
  dot is a second kind of line. Given twice is refused, as any key is.

## Pointing an action at its sidecar

The file's ending, and only that. A line inside the action would say a second time what the
ending says, and a `.rs` file cannot be run by Node whatever a line claims. When it is wrong, a
person sees the first refusal above. One action in two languages stays refused
(`action_in_two_languages`); today that check compares "server or sidecar", not the language,
so two sidecar languages would pass it. It must compare the language.

## Versions

| Language | Who installs it | The floor today | Where it is checked today | The person's own pin |
|---|---|---|---|---|
| Zig | Kissly (downloaded, hash checked) | exactly 0.14.1 | `toolchain.zig`, `build_project.zig` | none needed |
| TypeScript | the person | Node 22 | the build (`project_tools.zig`) and each start (`start_refusal.zig`) | `package.json` and the lockfile pick the packages; whatever picks `node` for them (nvm, a Docker image) is theirs |
| Rust | the person | 1.97.0 is what the SDK is tested with (`packages/rust/rust-toolchain.toml`); no floor is stated to a project yet | only a test script | a `rust-toolchain.toml` at the project's top: `cargo` is run from inside the project, so rustup takes it (not run by me) |

- The floor and the command that prints the version are already fields of the kit's form
  (`version_oldest`, `version_command` in `adapter.json`). The build uses them for every
  language, and the refusal has one shape: what was found, what is needed.
- A compiled language (Zig, Rust) is checked at the build only. One that runs from source
  (Node) is checked again at each start, as today: the server's machine may not be the build's.
- Kissly does not read a pin file; it reads the version the pinned tool answers with, so a
  pin below the floor is refused in the same words.
- Not solved, and not ours: two versions above the floor build one project differently. The
  language's pin file is the tool for that.

## Data that crosses languages

**The one who receives declares the type, in its own language, as today.** The one who sends
writes plain data of its own language. On the wire and in the log it is JSON text, at most
4,080 bytes to a worker and 4,096 back, unchanged.

| Check | Where | Today |
|---|---|---|
| The name is a worker, or an action a worker may name | The build, every language | Done by the scan, by name |
| The data's type, sender and receiver in one language | That language's compiler | Zig and Rust: yes, through the generated table. TypeScript: no, and it is not new (`worker.<name>` takes any object) |
| The data's type, across languages | The receiver's adapter, when the run begins, before the person's code | Zig and Rust read strictly already. TypeScript checks only that it is an object |
| Before a deploy | `kissly check` plays the tests against every language's real program | After step 4 |

So across languages a wrong type is found at run, not at the build. It is never silent: the
run fails before the worker's code starts, and its failure action is told, with the data as
it was given. A build check across languages is under "Later".

What changes in each adapter: its generated names cover every worker and action of the
project. A target in its own language keeps its exact type. A target in another language takes
any value that can be written as JSON. Today Zig's names hold Zig's targets only, and
TypeScript's generator refuses a target it has no function for.

One rule of reading for every compiled language, held by a new vector file beside
`json_vectors.json`: a field the type does not have is refused; a field the type needs and the
data lacks is refused; an optional field that is absent is empty. Zig does this today. Rust
refuses the absent optional, and changes: else no field could be added while work waits.

**One crossing in full.** A handle in TypeScript, its worker in Zig, what the worker names
back in TypeScript.

```ts
// src/create_order.ts
// [handle] .create_order
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("INSERT INTO orders (id, total_cents, payment_status) VALUES (?1, ?2, 'charging')",
    [ctx.id, total], {});
  worker.charge_payment(ctx.id, { amount: total, key: ctx.id });
  return "ok";
}
```

```zig
// src/charge_payment.zig
pub const Charge = struct { amount: u64, key: []const u8 };

// [worker] .charge_payment
// timeout 30s
// failed .payment_failed
pub fn charge_payment(ctx: t.WorkerContext(Charge), db: *t.ReadDb) !void {
    const charge = try provider.charge(ctx.data.amount, ctx.data.key);
    t.action.payment_answered(ctx.id, .{ .status = charge.status, .charge_id = charge.id });
}
```

```ts
// src/payment_answered.ts
// [handle] .payment_answered
export function handle(ctx: HandleContext, db: WriteDb) {
  const paid = ctx.data.status === "succeeded";   // what the Zig worker named
  db.execute("UPDATE orders SET payment_status = ?2 WHERE id = ?1",
    [ctx.id, paid ? "paid" : "declined"], { rows: 1 });
  return "ok";
}
```

The failure action, `payment_failed`, may be in either language. Its data is as today:
`{ worker, ended, reason, data: { amount, key } }`.

If the handle had written `amount: "12"`, the log line and the failure action's `reason` would
say (proposed; Zig's words for a missing field are of this shape already):

```
.charge_payment: the worker's data has `amount` as text, and Charge has it as a number.
Started by .create_order (src/create_order.ts). The run did not begin.
```

## The server

| Question | Answer | Today (read) |
|---|---|---|
| Which language has an operation | A table by operation, written by the scan, read at compile time. The manifest says each action's language | The manifest says only "sidecar" for both TypeScript and Zig in a process |
| The command for each language | A table by language, data given by the adapter | One command for all: `if (actions != null) zig else typescript` in `main.zig` |
| Which language a process runs | Told by the supervisor with each start, beside its role. READY stays 48 bytes, protocol 32 | `Supervised` holds id, role and process group |
| Checks at READY | Each program states the project's one registry checksum and build digest, as today | Both are compile-time values of the server |
| Picking a process | `ready_channel` takes the operation's language and passes over the others. The server knows the operation from its own route table before it picks | It takes no operation; five callers |
| A request whose language has no ready process | The failure page, "nothing was changed", before a slot is taken. Other languages serve | The gate asks whether any process is ready |
| Request processes | One for each language that has an action a request process runs | One (`sidecar_count`) |
| Worker processes | `--workers=N` is N for each language that has a worker. Pending work is taken by language, so one language's full processes do not hold back another's | One pool, any worker to any idle process |
| First start | Waits for a request process of every such language; ends the start if one never comes | Waits for any one |
| Shared memory | Unchanged. A slot names its owner's process id, and a process takes only its own. Its size is fixed at compile time and does not grow with languages | Two regions for each port |
| Fingerprints | Kept by language where one is compared: the held failure actions (`held_release`) and the open streams (`live.zig`, `handlers_paired`) | One each. With two programs every READY of the other would release held work and make every open stream due |
| A program dies or panics | Its requests in flight end as today. Its process is started again. The others are untouched | By channel already |
| `--sidecar=<path>` (nothing supervised) | Refused for a project of several languages | Used by tests and the kit with one |

The server also checks that a route's answer names an operation of the program that gave it,
and ends the request otherwise.

**Worker processes past 16.** The most is 16 and the default is 6, so three languages with
workers would ask for 18. Decided by us: with no `--workers` given, each gets 6, or fewer so
that all fit, and the start says the number. A given N that does not fit is refused.

## Each command with several languages

| Command | What it does |
|---|---|
| `build` | One scan. Then for each language that has an action: its version check, its generated table, its program. Today one yes-or-no (`actions_zig`: is there any `.zig` file in `src/`, a helper included) picks everything at nine places in `cli.zig`; each becomes "for each language" |
| `start` | Refuses, before anything is opened, when any language's program cannot run from the folder |
| `dev` | As today it does not know which file changed: it scans again, builds what changed (each language's own cache answers), and starts every process again. A compile error in one language is shown and the old programs serve on |
| `check`, `repl` | The handlers' command stays one line; it starts the program named in `FRAMEWORK_LANGUAGE`, set by whoever starts the process. A process of each language for each test. A CALL goes to its operation's language; the first CALL of two trips names no operation, so its address is matched first, as the server does |
| `replay` | A record's operation says which program answers it, and its fingerprint is compared with that program's. A record with no operation falls back to its address |
| `failures` | Nothing: it only reads |
| `benchmark` | Waits for every language's program, where it waits for any one |
| `new` | One language. No project is born with two |
| Docker | Unchanged for compiled languages: their programs are in `framework/bin/`. A language that runs from source needs its runtime in the image; the start's refusal says so. Kissly does not rewrite a person's Dockerfile |
| `unit_tests` | One command, as today; a person joins several: `unit_tests = npm test && cargo test` |
| The SDK's package | Each language's own way, only when the language has an action: TypeScript's written to `framework/node/`, Zig's from the cache, Rust's copied into `framework/rust/` (planned by the Rust work) |

**What the kit should ask of an adapter for this**

1. Its generated names cover every worker and action of the project: its own by type, others
   as plain data. It passes the new vectors for reading typed data.
2. Its program starts when the project has routes that are not its own (Zig's adapter refuses
   to compile today when a route is missing from its table), and states the project's
   checksum and digest in READY, not its own table's.
3. It has `serve`, `replay` and `worker-run`. Rust's program has no `worker-run` yet.
4. Its floor and version command are in `adapter.json` (there already), with what a serving
   machine needs.
5. One kit run over an app of two adapters, with a worker that crosses each way. The Rust
   work's flaw 3 asks for the same.

## Shared code

Languages share the database and nothing else. When an action in Rust and one in TypeScript
need the same rule:

- **Put it in the schema** when it is a rule about the data (CHECK, UNIQUE): it holds every language.
- **Give it one owner.** One action holds the rule; others reach it through the server.
- **Otherwise write it twice**, held by one test in `tests/`, which is in no language.

Markup is the same: written in each language that renders it. Helpers stay in `src/lib/`.
Not solved, and not planned: calling a function of another language, a template both read.

## Changing the languages of a live project

- **Adding one.** The line, the file, `kissly build`, which says what the machine lacks.
- **Moving one action.** Write it in the new language under the same name and delete the old
  file. The name keeps its number (`operations.json`), so waiting work and old records still
  name it. A waiting run whose data the new type cannot read fails, and its failure action is told.
- **Removing one.** Delete its files. Work still waiting for a worker that is gone is dropped
  at the next start with one warning, and its failure action is not told. That is today's
  behaviour for any deleted worker (read), and it is weak: the guide must say to let the work
  finish first.

## Steps

Each is a commit that passes the gates, and each is seen working.

1. **An action's language is data.** One table by language (name, endings, commands, floor,
   version command). The manifest says each action's language. The CLI asks the scan which
   languages have actions, where it asks `actions_zig`. No behaviour changes. Seen by: every
   generated file written again, all gates.
2. **The server gives each operation to its language.** The tables, the supervisor's commands,
   pairing, picking, the gate, first start, the two fingerprints. Seen by: simulation tests
   with two programs (each CALL reaches its own; one dies and the other serves).
3. **The line in `.framework`, and the first mixed project.** `.ts = typescript`, `.zig = zig`,
   the refusals, mixing allowed in `src/`, each language's table leaves the others out. Seen
   by: a project test, a TypeScript application with one request action in Zig, real Node and
   real `actions` beside one server. **This is the MVP.**
4. **A worker that crosses.** Names for every target, the reading rule and its vectors, worker
   processes by language. Seen by: the crossing above, end to end, and its wrong-type refusal.
5. **`check`, `repl`, `replay`.** Until then `check` of a mixed project refuses, loudly.
6. **`dev`, `benchmark`, the guide's page, the kit's mixed run.**
7. **Rust as a line.** When the Rust adapter passes the kit: `.rs = rust`, its floor, its
   program's name.
8. **Plugins.** What is left of them is the folder, the name rule and their tests.

**Against the Rust work under way.** Its step 2 teaches the scan to read `.rs` and keeps its
answers as a table by language. Step 1 here is that same table: it is done inside the Rust
work or straight after it, never beside it (both touch the scanner, `cli.zig`, `build.zig`,
`tidy.zig`). Step 2 here touches only the server and the simulation, and can start now.

**Size limits.** `annotation_scanner.zig` has 2,477 bytes left; every step must take bytes out
of it. `src/dte/server.zig` (259,650 bytes) is exempt from the limit in `tidy.zig`; step 2
still moves `ready_channel`'s body out to `server_processes.zig`.

## Later

- **Somebody else's adapter, or another runtime** (`.ts = bun`). The same line; it passes the kit.
- **A build check of data across languages.** Each adapter's reader writes a worker's declared
  shape to the manifest, and each sender's generated name takes that shape.
- **Worker processes for each language** (`--workers=python:8`); `dev` starting again only
  the language that changed; `--sidecar` with several languages.
- **The start refusing, or a command listing, work that waits for a worker that is gone.**
- **Python, Go and the rest.** Each is an adapter that passes the kit, then one line.

## Where the plugin design was wrong

Its own "Decided" already overrode three things: two programs (it is one for each language),
`src/` in one language, and a handle starting only workers of its own language. Beyond those:

1. It missed the streams' fingerprint (`live.zig`, `handlers_paired`): one value for the
   server, so each READY of the other program would make every open stream due.
2. It missed that the CLI's `actions_zig` is true for any `.zig` file, a helper included. One
   Zig helper in a TypeScript project turns TypeScript's build off, and no refusal fires.
3. It kept `action_in_two_languages` as it is. That check compares server against sidecar,
   so two sidecar languages pass.
4. "N worker processes for each, the sum held to 16" refuses the default start of a project
   with workers in three languages.
5. It said `server.zig` must shrink to stay under the size limit. That file is exempt; the
   scanner is the one that is held.
6. "A plugin's requests take two round trips" was stale, as its own note says.
7. Its `check` step is larger than it guessed: one handlers' command is assumed in eight
   files, the first CALL of two trips names no operation, a failure record can have no
   operation, and the two copies `check` plays from each delete the folder first.
8. Its "Not checked" items, now read: the copy of a project's files follows imports, not a
   folder walk; `dev` does not know which files changed; the audit works file by file and the
   list of write places leaves Zig out; the Rust package has no `adapter.json`.

## What was read, and what was not

**Read by me:** `ready_channel`, the gate before a slot and the route match before it, the
reroute path, `held_release`'s comparison, `handlers_paired`, the one command in `main.zig`,
the worker limits, TypeScript's `Workers` type, the scanner's two adapters,
`zig_beside_typescript`, the size exemption in `tidy.zig`, both files' sizes.

**Read by helper agents and relied on:** pairing, READY's fields, first start, the shared
memory's owner word, the log's entries and warnings, `.framework`'s parser, the manifest, both
generators, how Zig and Rust read data, the kit's form, every CLI command, `check`'s files.

**Not checked:** nothing was built or run, and:

- Whether two actions can answer one address so that a program's own `route` chooses between
  them. If so, the build must refuse them in two languages.
- That rustup takes the project's `rust-toolchain.toml` when `cargo` runs in `framework/rust/`.
- The words Zig and Rust use today for a field of the wrong type.
- How a second trip of a request finds its channel (the agent did not trace it).
- `src/dte/secrets.zig` (what of the environment a program is given); memory of each program.
