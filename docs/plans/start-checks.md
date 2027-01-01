# A command checks what it needs first, and says all of it

2026-12-28. A design, accepted; **mostly not built**, read in the
code on 2027-01-01: `start` says the folder, the address, the key and the bucket
together, and the packages and Node in words, as before. Deliveries 1, 2, 3 and 6
are not there; 4 and 5 were not checked. "Today" is main at `c051ee35`
(the clone `/mnt/ssd/replaceable/tiger_web-site-clone`); "-98" and "-99" are the two branches in
flight (`fresh-machines`, `start-order`). Every file:line below was read.

## The answer

**Most of the checks exist. What is missing is small, and no mechanism is
needed.** Three things are wrong today:

1. `start` says its needs in four separate rounds. The folder flag, the
   address, the key and the bucket's settings are said together
   (`needs_check`, `src/main.zig:241`). The project's packages, Node, the
   data folder and `--trace-max` are each said alone, at the first that
   fails. Someone on a new machine corrects one and meets the next.
2. Six needs have no words of ours. The kernel or Zig says them, as
   `server failed: error.X` or a stack trace (table, "no words").
3. Nothing holds a new command to the rule.

**The rule.** A command has one function at its top that asks every need
which can be asked *by reading only*, says every one that is missing, and
ends. After it come the needs that can only be asked *by taking* (the lock,
the port): each is first-failure, and each is given back when the process
ends. Then what changes something.

**Not to be built:** a shared "preflight" layer or register of needs, a
`doctor` command, a probe of the port, a scan of the handlers for
`process.env`. Reasons are in section 2. Each command keeps its own function
in its own words (repeat rather than abstract).

**A project's own keys need no new syntax**, once -99 is in: the handlers
load before the first table changes, so a check at the top of a handler file
is the project's check and a failed one changes nothing. A declared list
would be a little better; by the bar for new primitives it waits. Section 1
ends with it.

## 1. Each command and what it needs

"How" is always without changing anything. M = exists on main, 98/99 = in
that branch, **new** = to build. "Alone" = said, but in a round of its own.

### `start` (`src/main.zig`)

| Needs | How it is asked | Said when missing (first line) | Today |
|---|---|---|---|
| `--data` given | the flag | `start needs --data=<folder>...` | M `main.zig:263` |
| `--address` given, an IP | the flag | `start needs --address=<ip>...` | M `start_address.zig:34` |
| `SECRET_KEY`: set, 32 bytes, not `dev`'s | the environment | `the server has no secret key...` | M `start_refusal.zig:36`; 64 bytes explained in 98 |
| bucket settings, when the build packs files | flag and environment | `--pack names a bucket, and ... is not in the environment` | M `pack_start.zig:71` |
| started in a built project; the packages there | `access()` | `the server was started in ..., which is not in a project` | M `start_refusal.zig:61`, alone (`main.zig:336`) |
| `node` on the server's own PATH, 22 or later | `node --version` | `node v18.19.1 is too old to run your handlers` | 98 (`node_write`), alone |
| `--trace-max`, `failures_max` readable | parsed | in the log's words | M `main.zig:339-341`, alone |
| the build is the files beside it | digests | `build_differs` | M `main.zig:363-369`, alone |
| io_uring usable | kernel release, sysctl | **no words**: `IO.init()` fails (`main.zig:345`), `server failed: error.…` (`main.zig:231`). Docker's default profile causes it | `dev` only: `dev_machine.zig:66`, `cli.zig:1142`. **new** for `start` |
| the data folder: there, a folder, this user's, on a real disk, settled, a database in it, writable, room on the disk | `stat`, `access(read_write)`, `statfs` | `the folder ... is not there`, `this user may not write ...`, `the disk of ... is almost full` | M `data_folder.zig:70` (parts at 190, 433, 375, 216, 605, 652, 674), alone (`main.zig:383`) |
| *by taking:* one server on the database | the lock | `database_lock.refusal_write` | M `main.zig:387` |
| *by taking:* the port | `bind` | `port 3000 is already in use` | M `start_refusal.zig:123`, `main.zig:407` |
| *by taking:* the bucket answers | one call | `the calls to the bucket could not be begun` | M `main.zig:425` |
| shared memory and the socket (`/dev/shm`, `/tmp`) | made (99: before the tables) | **no words**: `try server.wire_sidecar` (`main.zig:545`) | **new**: words at the failure |
| the handlers load | they are loaded | `a handler file threw as it loaded: ...` | M; before the tables in 99 |
| **the project's own keys and programs** | see below | | |

### `build`, `dev`, `check` (`cli.zig`)

| Needs | How | Said | Today |
|---|---|---|---|
| a project here; `.framework` readable, its version this program's; `src/` | read | `there is no .framework file here...` | M `cli.zig:700-706`, before the lock |
| `dev`: a folder and kernel it can work in | mount table, release | `this project is in a folder shared with another system` | M `cli.zig:1069`, first |
| `node` 22+, `npm`, the package named | `--version`, read | `node ... is too old` | M `project_tools.zig:36` |
| `framework/` writable | `access(read_write)` | `cannot write in framework/, or operations.json` | M `cli.zig:754, 784` |
| a cache folder: `HOME` or `XDG_CACHE_HOME`, absolute | the environment | **no words**: `error.NoHomeDirectory` (`toolchain.zig:97`) leaves through `main_result`'s `else` (`cli.zig:176`) as a trace | **new** |
| the cache writable, with room for the compiler and one build | `access`, `statfs` | **no words** | **new** |
| memory to compile | `/proc/meminfo`, control groups | refused under 750 MB | 98 (`build_memory.zig`), but in `server_compile`, after `npm install` ran |
| the compiler: in the cache, or downloaded | the download itself | `could not download the Zig ... compiler from any source` | M `toolchain.zig:172` (not ahead: section 2) |
| `check`: a test to play | `tests/` listed | `nothing played: the project has no .test file` | 98 (`check_none.zig`), before compiling |

### The others

| Command | Needs | Today |
|---|---|---|
| `create` | the folder or its parent there, no database in it, writable, room | M `data_folder.zig:92`, all before anything is made |
| `backup` | the data settled, the file not there, not among the site's files, room for a copy | M `data_folder.zig:121`, `backup_command.zig:156, 210` |
| `restore` | the file readable by this user and a database, the folder writable | M `data_folder.zig:113`, `restore_command.zig:381`; another user's file named in 98 |
| `schema reset` | the data folder | M `main.zig:1570` |
| `failures`, `trace` | a file, a running server: they only read | M; nothing to add |
| `replay` | the handlers' command starts | M `replay_command.zig:140`; changes nothing, so its start is its check |
| `new` | the folder not there, its parent writable | M `cli.zig:547` |

(There is no `schema apply` any more: a start makes the tables.)

### A project's own needs

The build does not know them. Handlers and workers read `process.env`
freely (`decision-handler-determinism.md` lists it under "Not caught"), and
the server passes on every variable but its own key. A scan for
`process.env.NAME` would miss helpers, packages and computed names, and
could not tell a key that is optional from one that is required: it would
refuse wrongly and assure wrongly. So `start` learns them the one way that
is exact: it loads the handlers. With -99 that is before the first table
changes, and what a file throws at its top is printed whole with its line.

The guide gets the form that says all at once (delivery 5):

```ts
const missing = ["STRIPE_KEY", "MAIL_KEY"].filter((name) => !process.env[name]);
if (missing.length > 0) throw new Error("not set: " + missing.join(", "));
```

A program (`ffmpeg`) is checked the same way, in the file that uses it.

**Decided 2026-12-28: no syntax yet.** The smallest declared form would be
one line of `.framework`, `needs = STRIPE_KEY, MAIL_KEY`, said by `start` with
its own needs before Node is started. Against it: a new word, no application
has met the mistake, and the three lines above do nearly the same. By
`../internal/decision-new-primitives.md` it waits until one does.

## 2. What is not checked ahead

A check is made ahead only when it reads, costs under a tenth of a second,
and its failure would be certain. **Every failure below keeps its own
handling and its own words; a check never replaces them.**

| Not checked ahead | Why | What holds instead |
|---|---|---|
| That the port is free, by a probe | It can pass and be false a moment later. | The bind is the check. It is before any change and is given back |
| The lock, the same | | Taking it is the check |
| The network, before a download | A probe says nothing about the next minute | The download fails in its own words; it writes only to the cache |
| A migration on the real rows | Costs a copy of the database, and is a new word (`try`) | It rolls back whole; `try` waits (`fresh-machines.md`) |
| The project's outside services | Down now says nothing about later, and up now neither | The worker's own failure and retry |
| Memory for the server itself | It is taken at once, before the tables (99, step 3) | The allocation failing is the check |
| Room on the disk, beyond the one floor | It changes while the server runs | The floor at start (M); a full disk refuses saves and keeps pages (held in round 1) |
| The clock | Only the bucket or the last save can contradict it | Warned, then refused, with the option (M) |
| A need that hangs on a missing one | "No database" in a folder that is not there is the same fault said twice | The first of its chain is said (`decision-error-messages.md`, "Said once") |

Room, writability and Node *are* checked although they can change after:
they are cheap, and wrong at the start means wrong for certain.

## 3. The order of `start`

It is -99's order (`decision-start-order.md`); this design changes only its
step 1, and names the three kinds of step.

1. **Reads, all said at once.** One function, `needs_check`, grown from
   today's. Four groups, independent of each other: what was given (flags,
   key, bucket settings, `--trace-max`, `.framework`); the project (a built
   one, its packages, Node); the machine (io_uring); the data (the folder's
   chain, which stops at its own first failure). Any missing: all are said,
   exit 1. Nothing was opened.
2. **Takes, first failure.** The lock, the database opened and checked, the
   port, the bucket. Each depends on the one before; each is gone with the
   process.
3. **The server's own files and memory**, then **the handlers loaded**:
   the project's own check. -99's table says what these steps may leave
   (a failure record, a trace file, shared memory) and why it is harmless.
4. **The migrations.** The first change to a table.
5. **The first visitor.**

Two things to keep when -99 and this meet:

- `--development` makes a database when there is none
  (`create_development`, `main.zig:378`). That is a change, so the data
  group runs after the other three have passed, as it does now.
- -99 moves the handlers' wait; step 1 here must stay wholly before
  `IO.init()`. They touch the same forty lines of `server_run`: this is
  built on -99 after it merges, not beside it.

The stop that finishes its requests (-99's second part) is not touched: a
start that ends in step 1 or 2 holds no request.

## 4. The shape when several are missing

Each error is printed whole, exactly as when it is alone, so no existing
text and no kept output changes. In the groups' order, a blank line between.
When there is more than one, a last line counts them, because the last line
is what a service's log shows. Nothing is merged into a list: each need has
its own why and its own cure.

A new machine, the service started before step 3 of the guide was done:

```
error: the server has no secret key: SECRET_KEY is not set
  = why: the server signs with it who is signed in, so whoever knows it can sign in as anyone, and without one it would use a key that is in our source
  = help: `openssl rand -hex 16` makes one, of 32 bytes. Give it to the server as SECRET_KEY, in its environment, and keep it: with another key everyone is signed out. To try the server on data to be thrown away, start it with --development, which needs none. Nothing was changed

error: node v18.19.1 is too old to run your handlers
  = why: the project's handlers run in Node.js, of version 22 or later: no page could be answered
  = help: install a newer one where the server finds it, as /usr/bin/node. A service has a PATH of its own, so the `node` of your terminal can be another. Its PATH is /usr/bin:/bin. framework/guide/on-the-internet.md has the commands. Nothing was changed

error: the folder /var/lib/shop is not there
  = why: a start never makes a database: a disk that is not mounted, or a name typed wrong, would be a new, empty site
  = help: mount the disk, or correct --data. For a new site, once: `kissly create /var/lib/shop`. Nothing was changed

error: start lacks 3 things, each said above. Nothing was changed
```

`kissly start` typed with nothing (the first two are printed together
today; the last line is new):

```
error: start needs --data=<folder>, the folder the site's data is in
  = why: which disk it is on, and what is backed up, is yours to say
  = help: a new site, once: `kissly create /var/lib/shop`, which says the command that runs it

error: start needs --address=<ip>, the address the server listens on
  = why: who can reach the server past your proxy, without https, follows from it, so it is yours to say
  = help: recommended: --address=127.0.0.1, with the proxy on the same machine. In a container: --address=0.0.0.0, with its port published only to the proxy. With the proxy on another machine: this machine's private address, as --address=10.0.0.5. Nothing was changed

error: the server has no secret key: SECRET_KEY is not set
  = why: ...as above
  = help: ...as above

error: start lacks 3 things, each said above. Nothing was changed
```

(The texts are today's, the Node one -98's. `= why: ...as above` stands for
the full lines only in this page.)

## 5. How it stays true

**One table, one test, one compile-time check.**

A table of rows: a command, one thing taken away, and the first words
expected. For example `start` without the key; `start` with a PATH that has
no `node`; `start` on a read-only data folder; `build` with no `HOME`;
`build` with `framework/` of another user; `backup` onto a full disk.

The test (in `test-project`'s binary, on a real scaffolded and built
project) runs every row and asserts four things:

- it ends within 5 seconds, with a non-zero exit;
- its output's last block begins `error:`, with the row's words;
- **nothing changed**: the names, sizes and times of every file in the
  project's folder and the data folder are the same before and after;
- one row per command takes two things away, and both are said.

The compile-time check: the table is reached through a `switch` over the
commands of `server_arguments.zig` and `cli_arguments.zig` with no `else`.
A new command does not compile until its rows are written, or it is named
in the short list of commands that only read (`failures`, `trace`), with
that reason.

The rows a laptop cannot make (1 GB without swap, a kernel without
io_uring) are marked, and the guide test's lacking machines
(`fresh-machines.md`, cause 3) run those rows from the same table. No
second list.

## 6. The deliveries, in order

Each is small and stands alone. 1 to 3 wait for -99 to merge, 4 for -98.

| | What | Files | Tests |
|---|---|---|---|
| 1 | `start` says every read-only need at once: the project, Node, `--trace-max`, `failures_max`, the build's digests and the data folder move into `needs_check`; the counting last line | `src/main.zig`, `src/start_refusal.zig` | unit: two and three missing, the order, the last line, one missing prints no count. `project_tests_start.zig`: the first example above, byte for byte |
| 2 | `start` says a missing io_uring in its own words, from the three kernel checks `dev` has (not the shared-folder one, which is `dev`'s) | `src/main.zig`, `src/dev_machine.zig` | unit on the texts; the marked row for the guide test |
| 3 | Words for the two failures that have none after the checks: shared memory and the socket. `server failed: error.X` stays only for what is ours, and says so | `src/main.zig`, `src/start_refusal.zig` | unit on the texts; sim or project test with `/dev/shm` full where it can be made |
| 4 | `build`, `dev`, `check`: the cache folder (named, writable, room) and memory are asked before the lock and before `npm install`; no error leaves `main_result` as a trace | `cli.zig`, `src/toolchain.zig` (`build_memory.zig` unchanged) | unit: no `HOME`, a relative one, a read-only cache; the room's number is measured in this delivery, not guessed |
| 5 | The guide: the project's own keys, checked at the top of a file, and why a failed start changed nothing | `docs/guide/on-the-internet.md` (section 3), `build-dev-deploy.md` | the guide test runs its code blocks |
| 6 | The table, its test and the `switch` of section 5; `create`, `backup`, `restore` and `new` get their rows without code changes, or show a gap | new `src/project_tests_needs.zig`, `src/unit_tests.zig`, `build.zig` | it is the test. Break each rule once to see it fail: write before a check, drop a row, drop a last line |

Delivery 6 last on purpose: it writes down what 1 to 4 made true, and it
will find what this page missed.

## What was not verified

- `src/dte/secrets.zig` could not be read from this session (a rule
  of the session blocks the path). What it does is taken from the guide and
  from its callers.
- That `access()` passes and the write then fails under systemd's
  `ProtectSystem=full` for the trace file's folder: not tried.
- No command was run; the "no words" rows are read from the code paths, not
  seen on a terminal.
