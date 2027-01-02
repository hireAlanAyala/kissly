# Decision: every project compiles its own server

**Date:** 2026-12-05. Replaces the plan `project-compile.md` and
Phases 3 and 4 of the plan `runtime-topology.md` (both deleted; their
history is in git).

## The decision

A project gets its own server binary, compiled from that project's
handlers. `kissly build` scans the handlers, writes one generated Zig
file, and runs the pinned Zig compiler on the framework source plus that
file.

**Why.** It is the only arrangement under which a mistake in a handler
is a build error and never something a request finds: a status no
`render` covers, a route that names no operation, a write in a read, a
worker with a route. The alternative, one prebuilt server that loads a
project's tables when it starts, gives that up.

**What it replaced.** From 2026-04-20 the CLI carried one prebuilt
server with the ecommerce shop compiled in. For any other project that
server was wrong: it filed writes under the shop's operation numbers,
dropped the write-ahead log entry, mapped the project's statuses to
`storage_error`, and created the shop's tables in the project's
database. The smoke test only checked that files existed, which is how
it went unnoticed. `zig build test-project` is the test that now holds
it: scaffold a project, add a handler with a status of its own, build,
run it with the real sidecar, and read the log.

## What is compiled in, and how the framework reaches it

The scanner writes `framework/project.generated.zig`: `Operation` (with
`is_mutation`, `is_worker`, `from_string`), `Status`, the registry
checksum, the route table, the queries the server runs itself, and the
table of native Zig handlers. It imports only `std` and the project's
own native handlers. Its tables are functions that take the framework's
types (`src/dte/project.zig`), so the text is the same wherever
the project lives.

`src/app.zig` is the binding for any project. It knows no particular
one. The three kinds of project differ only in data:

| Project | Native handler table | Dispatch |
|---|---|---|
| No Zig code (a TypeScript project) | empty | every operation goes to the sidecar: one round trip where the query table has an entry, two where it does not |
| Native only (the shop in `src/`) | every operation | in process |
| Mixed | some | per operation (`try_dispatch`) |

### The module layout, and the five compiler rules behind it

Each rule was run as a small experiment (2026-12-04), not read from
documentation:

1. A module cannot import a file above its root file's directory.
2. A file cannot belong to two modules.
3. Two modules may import each other, and may share a directory as long
   as no file is in both.
4. Rule 2 is checked on every import a module's files mention, used or
   not.
5. Only the root module's tests run, and in a test binary
   `@import("root")` is the test runner.

What follows from them:

- A binary's root module holds the framework's files by path.
- The project is a module, `project`. Its files reach the framework
  through one named import, `host`: the root file of the binary it is
  compiled into, which declares `dte`. The framework reaches the
  project only as `@import("project")`. No file of either side imports a
  file of the other by path.
- A project with no Zig code: the module's root is the generated file.
  A project with Zig code: the root is a hand-written `project.zig` at
  the top of the project (rule 1) that passes the generated names on.
- The shop's own tests need its files in a root module (rule 5), so
  they have a test binary of their own (`shop-test`) whose root is the
  shop's `project.zig` and whose `host` is the server, `src/main.zig`.

**Tried and dropped:** the framework as a module every binary imports by
name (TigerBeetle's `vsr` shape). Rules 4 and 5 make it cost a second
root file for every file that is both a binary's root and named by the
hub, and a rebuild of how the unit-test binaries run.

### What lives where

- `src/dte/`: takes a project only as a parameter. `zig build
  tidy` refuses an import that leaves the directory
  (`tidy_framework_imports`), with two named exceptions.
- `src/app.zig`, `src/state_machine.zig`, `src/trace*.zig`: the binding.
  They name the `project` module, so they are not in `src/dte/`.
- `examples/ecommerce-zig/`: the shop, the reference project
  (`project.zig`, `handlers/`, `message.zig`, `sql.zig`, `prelude.zig`,
  `fuzz_messages.zig`, `benchmark_load.zig`, its schema and what the
  scanner generates for it). Moved out of `src/` on 2026-12-05 (owner):
  nothing under `src/` is a project's.

## Getting a compiler and the source to the user

- **One build file for both builds.** `build_project.zig` builds a
  project's server and nothing else. The repository's `build.zig`
  imports it, and the CLI runs it as the build file on a user's
  machine, so a user's server is put together by the code CI tests.
- **The source the CLI carries is not a list.** `src/source_archive.zig`
  starts from the build file and the server's root and follows every
  import and embedded file, plus the SQLite directory. The proof that
  it is enough is `test-project`, which compiles a server from the
  unpacked archive.
- **On the user's machine** (`src/toolchain.zig`): the compiler, the
  unpacked source and the compiler's caches are under the user's cache
  directory (`KISSLY_CACHE` moves it, `KISSLY_ZIG` names a compiler
  already there). The compiler is downloaded from the first of three
  mirrors that gives it, else from ziglang.org; one that sends nothing for
  30 seconds is left for the next. Its hash is checked before unpacking,
  whichever source gave it. A test holds the sources and the hash table to
  `zig/download.sh` and `zig/download.win.ps1`. Directories are
  unpacked beside their name and renamed, so one that exists is whole.
  The build cache is per machine, so a second project does not compile
  SQLite again.
  Each project has a record of its own in it (`project_name`,
  `build_project.zig`): until 2026-12-27 all of them had the same one,
  so building one project made the next build of another compile its
  whole server, and two builds at once ran one after the other.
- **`build` makes the server that ships, `dev` makes its own.** `build`
  compiles ReleaseSafe to `framework/bin/server`; `dev` compiles Debug
  (every check on) to `framework/dev/` and runs that. A plain `build`
  that left a Debug server to be deployed by mistake would be the wrong
  default, and `dev` must not replace the one that ships.

- **What it needs of the machine is asked before the compile**
  (`src/build_memory.zig`, with the measured numbers): a rented machine with
  1 GB and no swap was ended by the system, or answered nobody for a quarter
  of an hour. It is refused only where it is sure to fail, and warned of
  where it may. The compiler's archive is unpacked through a window of its
  dictionary's size (`src/xz_stream.zig`): the standard library's reader
  holds a block whole, 750 MB of this one, which 66 MB do.
- **What is handed out names nobody's folders** (`src/neutral_paths.zig`, by
  `HandedOut` in `build_project.zig`): the compiler writes the folders of
  whoever builds into the debugging data. They are written over with neutral
  names of the same size, and not stripped with the data: a crash's trace
  keeps its files, lines and functions.

### Cost, measured

On an i7-14700K. Core count is not what limits it: SQLite is one C file
and Zig analyses a module on one thread.

| | Debug | ReleaseSafe |
|---|---|---|
| First build on a machine, empty caches | 11.7 s | 47.1 s |
| Rebuild after the generated file changes | 2.7 s | 16.1 s |
| Rebuild when nothing changed | 0.02 s | 0.02 s |

Everything on a new machine (download, check and unpack the compiler,
unpack the source, first optimized build): 63 s. The compiler is a
49 MB download, 340 MB unpacked. Rebuild time grows by about 4 ms per
TypeScript operation and 10 ms per native one in Debug (10 ms and 45 ms
in ReleaseSafe), measured up to 250 operations.

**Measured again on 2026-12-29, on a loaded machine: a new action compiles for
about 10 s now, not 2.7 s.** The commit of 2026-12-05 still takes 2.75 s. The
server grew from 3,639 functions to 9,980 in between, a little every day, and
the time with it. Reading and checking takes 2 s, making machine code 7 to 8,
linking none. An action costs 3 to 6 ms of it. No flag, linker or smaller cut
is worth having. A release build takes 61 s at 3 actions and 99 s at 402.

What could change it (`compile/DESIGN.md` in the owner's folder of designs):
the newer Zig with its own code generator, which TigerBeetle has and does not
trust yet for this; or a server that takes the project as tables and is
compiled once, for everybody. A project without Zig actions gives the server
tables only, no code, so the second is possible. It is not decided, and what it
does to throughput has to be measured first.

What every save pays, compiled or not (scan, generate, restart to the first
page), with a `kissly` built for release: 0.5 s for 3 actions, 0.6 s for 102,
1.2 s for 402, 6.2 s for 902. That part grew faster than the actions, by one fault,
mended since: the name of every action was compared with every annotation's, also for
actions that lack nothing (`request_said` in `src/annotation_binding.zig`). With the mend
902 actions took 1.2 s in place of 5.9 s in the scan; the whole save was not measured
again.

## The dev loop

`dev` runs the built server as a child process. After every rescan the
digest of what its server is compiled from is compared with the last one's:

| Result | What happens |
|---|---|
| The same (a handler body changed, or a page's own code, a file of `assets/`, the name of a bound function or of a handler's file) | restart the sidecar; the server keeps running |
| Different (operation, route, status, prefetch SQL) | compile; restart server and sidecar on the same port |
| Scan or compile failed | print it; restart nothing |

**What a save changes and the server need not be compiled for is not in the
server of `dev`** (owner, 2027-01-01). Each save of a page's own code makes
another engine's file, at another address. In the project file of every other
build both are compiled in; in the one `dev` compiles they are left out
(`annotation_files.project_text_learned`), and the build leaves beside them
which build it is (`framework/development_build`: the digest of what the server
is compiled from, the digest its handlers state in READY, and the engine's).
The server reads that as it starts, and again before it pairs a process while
none is paired (`Server.Changes.build_learn`). So:

- handlers of another build than that are refused, as in a deployed server, and
  so is a build whose tables are not the server's;
- the answers are stamped with the engine that the paired handlers' pages name,
  and a call of a page of the build before is told that it is out of date;
- a deployed server has none of it: what it serves is fixed when it is compiled.

**Nor is what only the manifest says.** The name of a bound function and a
handler's file are in `manifest.json` and in the handlers' table, and in no
project file of a sidecar's language. The server is compiled from the project
file and reads no manifest, so the digest it is compared by is of that text
alone (`annotation_scanner.server_digest`). The handlers' own digest holds the
manifest as before, and the server learns it: two builds that differ in such a
name still refuse to pair. A handler in Zig that is compiled into the server is
named in the project file, and another name for it compiles the server.

`check`, `replay` and `repl` compile the whole project file, beside a `dev` too.

The scanner is deterministic, so there is no second notion of "did the
annotations change". `dev` stops when the server stops on its own: a
server that exits has found something wrong and is not restarted over.
The server prints its port when it is ready, always; that line is how
`dev` knows the shared memory exists.

## The operation list is a saved format

An operation's number is written into every log entry, where it says
which operation made the entry, and into every frame the server and
the sidecar exchange. If numbers moved, the log would name the wrong
operation for everything written before. So `operations.json`,
at the project's root, is checked in and:

- Only grows. A number is never reused; an operation whose handlers are
  deleted stays in the registry and the enum, with no route and no
  handler, so it can never be dispatched. A rename is a new operation.
- New operations are numbered in name order, up to 1,000
  (`operations_max` in `src/dte/protocol.zig`, which says why). One
  more is refused by the build, at the action.
- A registry that cannot be read or is inconsistent is an error. Only a
  file that does not exist means "new project".
- `kissly build --locked` fails if a build would change it.
- The sidecar's READY carries the registry checksum; a sidecar built
  from another registry is refused at pairing.

`is_mutation` is derived, not declared: an operation is a read only when
its `handle` names neither `db` nor `worker`. The server refuses writes
or dispatches returned for a read operation.

The log does not record which list wrote it, and does not need to.
Nothing the server reads back from the log depends on the number: an
entry holds the SQL that was run, and recovery finds the handler of a
pending worker dispatch by the worker's name. Only the inspection tool
(`replay.zig`) reads the number, as a label.

## One name, two programs

The user is handed one program, `kissly`: `new`, `build`, `dev`, and
the server's `start`, `trace`, `schema`, `benchmark`.

- The CLI holds no server. It carries the source servers are built
  from, so it cannot be folded into `src/main.zig` as first planned.
- The server's commands are passed on: the CLI replaces itself (`exec`)
  with `framework/bin/server`, arguments unchanged. `kissly start
  ...` is then the same command line in a project directory and on the
  machine the built project is copied to.
- So this repository builds two programs of one name:
  `zig-out/bin/server`, the shop's server, which every test and
  benchmark here runs, and `zig-out/dist/kissly` (`zig build cli`),
  the one handed out.
- The config file is `.framework`, the generated directory `framework/`,
  and `operations.json` is beside it.

**One command, and no other way in.** Every job is a word after `kissly`, as
`tigerbeetle`'s are. Before, a person had to know which of three places held it:
the program, `zig build`, or a script. Commands cannot be added to it from outside.
The framework's own jobs (its gates, its fuzzers) stay out of it: they are not a
user's.

## A project's shape (owner, 2026-12-17; built 2026-12-27)

- **Actions are in `src/`**, and no command takes a path to them. A
  project had one of three places, and a wrong one was found by building.
- **Commands find the project.** The nearest folder upward with a
  `.framework` file is the project's root, and every path given to a
  command counts from it (`project_root.zig`).
- **`framework/` is generated and ignored, all of it.** `operations.json`
  is the one file a build writes that a person commits, so it is at the
  root, where a person sees it.
- **`.framework` has no hooks.** `build =` and `start =` were one line
  each, the same in every project; the CLI and the server run them.
- **`.framework` names the version** of `kissly` (`version = 0.1.0`),
  and a build by another one is refused, naming both.
- **The TypeScript package comes from the program alone.** The CLI writes
  it to `framework/node/`; `package.json` names it as a local folder
  (`"kissly": "file:framework/node"`), so npm links to it and never
  asks the registry. The lockfile has it as a link (`node_modules/kissly`,
  `"link": true`) with an entry for the folder, no hash: `npm ci` takes
  it whether or not the folder is there yet. It was written into
  `node_modules/`, where `npm ci` deleted it.
- **`dev` and `build` install**: `npm install`, when `node_modules` is
  missing or older than `package-lock.json` or `package.json`
  (`project_tools.install_needed`). `kissly dev` alone is enough in a
  fresh clone (`project_tests_shape.zig`).
- **A project has the guide of its version** (owner, 2026-12-28), in
  `framework/guide/`: the CLI carries `docs/guide/`, `new` writes it and
  every build brings it up to date (`project_guide.zig`), so an agent
  reads what the version it runs does. Any `.md` file directly in that
  folder is the CLI's to delete; nothing is written when nothing changed.
- **`AGENTS.md` is written by `new` and is then the project's** (owner,
  2026-12-28): no build writes it, or adds it to an older project.
  `docs_check.zig` holds what it names to the code.
- What a project had before is refused with what to write instead
  (`arguments_gone.zig`, and `dot_framework_key_gone`,
  `registry_misplaced`, `actions_dir_there` in `cli.zig`). Nothing old is
  still read.

## Running the built server

Decided while making `start` work for a project (it had only ever run
under `dev`):

- **The server starts and supervises its sidecar**, with no command
  given (owner, 2026-12-17): `node --enable-source-maps
  framework/node/js/bin/framework-sidecar.js`, in the project's folder
  (`command_typescript`, `server_processes.zig`). Until 2026-12-27 it was
  what followed `--`, which every project copied from the scaffold, and
  the `start` hook of `.framework` under `dev`: one line, never to be
  changed, and every wrong copy of it a site whose pages all failed.
- **The handlers run as JavaScript the build made, each file by itself**
  (owner, 2027-01-01: "a wrong page with no error is never worth a faster
  save. One way of loading for dev, build/start, replay, repl and check").
  Every process that runs handlers loaded their TypeScript through tsx,
  which compiled each file at every start: most of what a save under `dev`
  took in a project of 900 actions, after the compiler. Now the build
  writes `src/item.ts.mjs` beside each file of the copy
  (`packages/ts/src/compile.ts`), and takes from the last build each one
  whose source, imports, compiler and settings are the same. The compiler
  is the esbuild that tsx itself uses, with its options; nothing more is
  installed.
  - *Not one file of them all.* It would load in a third of the time. Tried
    on a project: esbuild, putting modules together, makes each `const` a
    `var`, so two modules that import each other and read one too early get
    `undefined` where the language throws; packages run before the
    project's own files; `import.meta.url` is another folder. Each gives a
    wrong page and no error. File by file, Node links and orders the
    modules as they are written.
  - *An import's path is the one thing changed*, from what the build's own
    parser read (`framework/run/imports.json`,
    `src/annotation_imports.zig`), and esbuild's list of what it wrote is
    held against the files that were made. `packages/ts/test/compile_test.ts`
    loads each case by tsx and as the build's, and both must come to the
    same.
  - *How a process knows that what it loads is of the sources its
    fingerprint is of*: `framework/run/compiled.json`, written last, has the
    SHA-256 of each source and of what was made of it. A process reads every
    one of them before it loads any (`compiledCheck`, `compiled.ts`), takes
    the fingerprint from those same bytes, and refuses the build whole
    (`handlers_stale`) when one is another. The folder is made new by each
    build and put in place in one step, so nothing of a file that is gone
    is in it.
  - *What is not as it was under tsx*: a package that is TypeScript alone is
    refused by name; `tsconfig.json`'s options hold for the copy, which an
    `include` of `src/` had kept them from; in a project that is not
    `"type": "module"`, a folder whose `package.json` says it is runs as a
    module, with no `require`; a program a worker starts with `fork` inherits
    no TypeScript loader.
- **Shared memory is named by port** (`framework-<port>`,
  `framework-<port>-workers`), not by process id. One pair per port, and the
  next server on the port replaces it, so a killed server leaves nothing
  that grows.
- **The sidecar exits when its control socket closes.** A killed server
  leaves no process behind.
- **The write-ahead log is `<db>.wal`**, beside its database, both in
  the folder `--data` names (`decision-database.md`, "A site's data").
- **The socket is bound before shared memory is mapped,** a socket path
  that does not fit is refused, and a failed bind is fatal. A second
  server on the same port stops before it touches the first one's
  memory.
- **A stop that promises nothing.** The server is crash-only: a start
  is the same after a stop and after a kill. At SIGTERM it answers the
  requests it holds, for at most 5 seconds, and writes nothing for it
  (`decision-stop.md`, 2026-12-28; until then stopping it was killing
  it).
- The scaffolded `Dockerfile` packages a built project. io_uring is
  required, and the default container seccomp profile blocks it.

The page for users is `docs/guide/build-dev-deploy.md`.

## One round trip, kept

The one-round-trip path for TypeScript handlers had only ever run in the
simulation. Making it real showed that it skipped the handler's `route`
function. It was fixed without giving up the round trip:

- The combined call carries method and path; the sidecar runs `route`
  before `handle`. If the handler declines, the request is refused
  (`route_declined`): the address had already decided the action.
- What the server runs before `route` is a prediction. It sends the
  parameters it used; the sidecar compares them with what `route`
  returned and answers `rerouted` when they differ, which costs a second
  trip and never a wrong row.
- The scanner reads what `route` returns (a path parameter, a body
  field with its fallback, no id), so the server predicts right
  for the common shapes. A shape it does not follow takes two trips and
  the build says so.

Measured with the real TypeScript sidecar, 64 connections, ReleaseSafe:
reads 58k to 71k req/s, a create 52k, a transfer (two writes) 30k. The
write numbers are after the mutation turn
(`decision-mutation-turn.md`); before it they were higher and the
answers were wrong.

Other defects the same work found and fixed are in the commit history
of 2026-12-04 and 2026-12-05: tick pacing (99 req/s on one connection
since April), one request at a time per sidecar, lost updates, a failed
write answered 200, a failed prefetch query read as "no rows", a list
query capped at 18 rows, a sidecar restart crashing the server.

## The sidecar simulation tests a real project's server

`zig build test-sidecar` is compiled with the TypeScript example's
project file, the one `kissly build` writes and CI compares. No
native handlers, so the ordinary per-operation fork sends everything to
the simulated sidecar, and no schema is compiled in. The
`sim_force_sidecar_dispatch` switch is gone; with it went eleven tests
that used a path no server serves.

## Limits and open questions

Open work is in `docs/plans/todo.md` ("After the per-project compile"
and "Worker system"). The ones that are properties of this
design:

- **A server is built for a baseline CPU and an old glibc**, not for
  the machine that builds it (owner, 2026-12-05). TigerBeetle's
  `resolve_target`, copied into `build_project.zig`: `x86_64_v3+aes`
  (2013 and later) or `baseline+aes+neon`, and for Linux glibc 2.28
  (2018) or newer. `kissly build --cpu=native` (`-Dcpu=native`)
  builds for the building machine's CPU instead, for a server built
  where it runs. Measured with `zig build bench --release=safe` on a
  CPU with the SHA extensions:

  | Target | Session cookie check | get | update |
  |---|---|---|---|
  | baseline, glibc 2.28 (the default) | 615 ns | 2.04 µs | 3.27 µs |
  | native, glibc 2.28 | 209 ns | 2.03 µs | 3.26 µs |
  | baseline, static musl | 857 ns | 2.16 µs | 5.84 µs |

  The baseline costs 0.4 µs per request that carries a session cookie
  and nothing else: SHA-256 in software where the native build uses
  the CPU's SHA instructions. (The figures first recorded here, 1.5 µs against 7 to 9 µs, were Debug builds: `zig build bench`
  without `--release`.) musl was measured because it is what the
  compiler picks when no C library is named; its allocator costs a
  write 80 percent, hence the glibc pin.

  Since 2026-12-26 the server keeps the two SHA-256 states that depend
  only on the key (`auth.Key`), of the four blocks an HMAC hashed each
  time. That halves it in either build (569 to 300 ns baseline, 121 to
  79 ns native, the HMAC alone), and the table above is from before.
  What would close the rest, not built: choosing the SHA instructions
  at run time, a second code path that tests on this machine never
  take on the baseline side.
- **`dev` loses requests in flight on a rebuild,** and the port is
  closed for a moment between the two servers.
- **A migration saved under `dev` is applied at once,** as soon as it
  agrees with `schema.sql`: editing it afterwards is refused by the next
  start, and the development database is reset (`decision-database.md`).
- **macOS:** the build and the CLI are written for it; the per-project
  compile has only been run on Linux.
