# Plugins in Zig: how a project holds them

**Next after Rust, for applications in Zig only** (owner, 2027-01-01, the newest word).
The part of this design that puts a Zig plugin beside TypeScript waits with
`many-languages.md`. So every "both programs" below is for later: with one language
there is one program.

Design only, 2027-01-01. Nothing here is built. Read at `plugins-folder`
(`95a783c9`). Rests on `RULED-2027-01-01.md` (points 1, 2 and 4; point 3 is on
hold, so every request's action writes route, prefetch, handle and render) and
on the owner's constraint of the same day: the build finds and wires a plugin's
lifecycles by itself, and a plugin brings no rule a person could get wrong.

Each claim about today's code was read in the code unless it is in "Not
checked" at the end. No speed or memory figure here was measured.

## The page to read alone

**A plugin is a folder the same scan reads.** `kissly build` reads `src/` and
then `plugins/`, with the one reader, into the one list of files, and every
check that holds an action in `src/` holds one in `plugins/`. Nothing is
registered, listed or set. The one rule of the plugins' own is the ruled one:
an action in `plugins/login/` begins with `login_`.

**A project has up to two programs of actions.** TypeScript's (Node, as today)
and Zig's (`framework/bin/actions`, as a Zig project has today), which holds
every Zig action: the application's, if it is in Zig, and every plugin's. The
scan already knows which file is Zig. It writes that into the project file,
the server reads it at compile time, and gives each request, cron and worker's
run to a process of the program that has it.

**Nothing on the wire changes.** Both programs are made by one scan, so both
state the same registry checksum and build digest in READY, and the server's
check of them stays as it is. Which program a process runs is known from who
started it: the supervisor tells the server with each start, as it tells the
role today, and the server already refuses a READY from a process it was not
told of.

**A project with one language pays nothing.** The number of programs is known
when the server is compiled. With one, every comparison by program is compiled
away, no array is larger, and no process more is started.

**For a request:** one read of a table by the operation, and one comparison
more for each paired process when a process is chosen, both only in a server
compiled for two programs. A plugin's own requests take two round trips, as
every Zig action beside the server does today; the TypeScript application's
requests are as they were.

## 1. Which program has an operation, and which process gets it

| Question | Answer | Why |
|---|---|---|
| How is an operation's program known? | The scan marks each Zig annotation already (`zig_in_process`). The project file gets one new table, `operations_zig`: the operations the Zig program runs. `src/app.zig` derives `program_of(operation)` and `programs` (which exist) from it, at compile time | No second list: it is written by the same pass that writes the Zig table of actions. Today the only statement is a build option, `actions_program`, true or false for the whole project; it stays, and is asserted equal to what the table says |
| How does the server know a process's program? | `Supervised` (`server_processes.zig`), what the supervisor tells the server of each start, gets `program` beside `role`. At pairing the channel copies it | The server pairs only a process it was told of, by id and process group. READY stays 48 bytes, protocol 32, and no SDK changes |
| Registry checksum, build digest | One of each for the project, stated by both programs, checked as today | One scan writes both programs' tables. A stale `actions` beside a new server is refused by the digest, as a stale Node is |
| Fingerprint | Each process states its own program's, as today. A record names the one of the process that answered it | Already by channel (`SidecarChannel.handlers_fingerprint`) |
| Picking a process for a request, a cron's run, a submitted action, a stream's render | `ready_channel` takes the operation's program and skips channels of the other. Its five callers pass the slot's operation | The shared memory needs nothing: a slot names its owner's process id, and a process takes only its own (`shm_process.zig`) |
| Worker runs | A worker process is given only runs of its program's workers. `worker_channels_idle` and `pending_next` are asked by program | Each program finds a worker's function in its own table; the other asserts |
| How many processes | Requests: one for each program (`sidecar_count`, 1, for each). Workers: `--workers` for each program that has a worker, none for one that has none; the sum is held to 16, today's most, or the start is refused | A worker process of a program with no worker ends at once in both SDKs |
| Pairing limits | Counted by program and role, not by role | Else a second Node could take the Zig program's place |
| First start | The server waits for a request process of each program that has a route, where it waits for one today | Else it accepts requests it can only fail |
| `--sidecar=<path>` (nothing supervised) | Refused at start for a project of two programs | No supervisor, so nobody says which program paired. Tests and the kit use it with one language |

Also mended there, because two programs make it wrong: `held_release` frees a
held failure action when a request process "with other code" pairs. The other
program always has other code. It compares within the program of the held
action.

Files: `src/annotation_placement.zig` (writes `operations_zig`),
`src/dte/project.zig` (its check), `src/app.zig`, `src/dte/server_processes.zig`
(`Program`, `Supervised.program`, the channel's, the counts, `ready_channel`'s
body moved here), `src/dte/server.zig` (callers only: it must shrink, not
grow), `src/dte/server_workers.zig`, `src/dte/server_stream_renders.zig`,
`src/dte/supervisor.zig` (a command for each program, where it has one `argv`),
`src/supervision.zig`, `src/main.zig`, `src/start_refusal.zig`,
`src/dte/first_start.zig`, the simulation's harness and project.

**Turned down**

- *The program stated in READY.* A byte more, a new protocol version, the core,
  three SDKs and the vectors, to learn what the supervisor knows.
- *A process for each plugin.* Ruled out by the owner: one Zig process for all.
- *Zig plugins compiled into the server.* Ruled out: an action that fails never
  stops the server.
- *One program that answers for both languages.* There is none.

## 2. The build

**One scan, two folders.** `ScanOptions` gets `plugins_dir` (null for the
repository's own scans; the CLI gives `plugins`). The loop that reads `src/`
moves, as it is, to a new file (`src/annotation_folders.zig`) and is called
once for each folder: `annotation_scanner.zig` gets smaller. A `plugins/` that
is not there is a project with no plugin. From there on nothing knows the
difference: registry, routes, SQL against the tables, statuses, the client's
checks, the audit's list.

**The Zig table and its module stay as they are.** The table is written in
registry order with each file's path from `src/`, so a plugin's is
`../plugins/login/ask.zig` (`std.fs.path.relative`, as today). It is compiled
in the copy of the project's files (`framework/run/`), whose top is the
module's root already, so that path is inside it. A TypeScript application's
table holds only its plugins' actions. `build_actions.zig` and
`build_project.zig` change nothing but when they are used: `-Dactions` is
given whenever the project has a Zig file in `src/` or `plugins/`.

**TypeScript's table leaves Zig out.** The manifest says `"sidecar"` of a Zig
action in a process, so `codegen.ts` would import `.zig` files. Each
annotation of a Zig file gets `"program": "zig"` in the manifest, and codegen
skips those, its worker checks included.

**The Zig program stops asking for every route.** `adapter.zig` refuses to
compile when a route of the project is not in its table, and looks each route
up there. Both read only the routes of `operations_zig`.

**What holds only for plugins, and what happens without it**

| Rule | Decision | If left out |
|---|---|---|
| Names begin with the folder's name | Enforced (ruled) | A copy could take a name of the application's; the build would still refuse the second use of a name |
| The folder's name is letters, digits and `_` | Enforced, as part of the rule above | `plugins/sign-in/` could hold no action at all, and the refusal would not say why |
| An action file directly in `plugins/` | Refused | It would belong to no plugin and escape the name rule |
| A plugin's actions are Zig | Enforced (ruled 2026-12-29) | A `.ts` file there would work in a TypeScript application and be refused nowhere: a plugin only some can take |
| A module for each plugin, so it cannot import the application | **Left out** | A plugin that imports `../../src/x.zig` compiles for its author and fails for whoever copies it, in the compiler's words. In a TypeScript application there is no Zig in `src/` to import |
| `yours.zig` | **No mechanism.** It is a file like any other | A plugin that imports a file it does not bring is refused by the compiler until the person writes it. That is all the ruled idea needs |
| Where its tests are | `check` plays `plugins/<name>/tests/` as it plays `tests/` (section 3) | They would run only if the person copied them, and nobody would see that they did not |

**Rules of two programs, not of plugins**

- `src/` stays one language (`zig_beside_typescript`, kept, new words). With
  two programs it could go; that is the owner's (question 1).
- A handle starts only workers of its own program, and a worker names only
  actions of its own. Refused by the build, not silently wrong: Zig's `t.worker`
  and `t.action` are made from the Zig table, and TypeScript's codegen refuses
  a target it has no function for. To lift later.

**The refusals, in proposed words** (the owner's to change)

```
error: plugins/login/ask.zig:14: the action .ask is in the plugin `login`, and its
name does not begin with `login_`
  = why: a plugin's names begin with its folder's, so a copy takes no name of
    yours or of another plugin
  = help: name it .login_ask, or move the file to src/

error: plugins/sign-in/: a plugin's folder is named in small letters, digits and `_`
  = why: its actions begin with that name
  = help: rename it: plugins/sign_in/

error: plugins/ask.zig: an action's file in plugins/ itself
  = help: put it in its plugin's folder, plugins/<name>/ask.zig, or in src/

error: plugins/login/ask.ts: a plugin's actions are written in Zig
  = why: so that an application in any language can take it
  = help: write it in Zig, or move it to src/

error: src/report.zig:3: an action in Zig among actions in TypeScript
  = why: src/ is in one language
  = help: a Zig action beside a TypeScript application goes in plugins/<name>/

error: src/pay.ts:20: worker.login_send is written in Zig, and this handle in TypeScript
  = why: a worker is started by an action of its own language
  = help: start it from an action of the plugin, and call that action from your page

error: --workers=9: this project has workers in TypeScript and in Zig, each is
given 9 processes, and 16 is the most
  = help: --workers=8 or fewer

error: --sidecar is given, and this project's actions are two programs
  = help: leave it out: the server starts both
```

Files: `src/annotation_folders.zig` (new), `src/annotation_plugins.zig` (new:
the name rule and the four refusals), `src/annotation_scanner.zig` (the call,
the manifest's key), `src/annotation_placement.zig`, `src/build_diagnostic*.zig`
and `src/testdata/build_diagnostics.txt`, `docs/guide/build-errors.md`,
`packages/ts/src/codegen.ts`, `packages/zig/src/adapter.zig`, `src/tidy.zig` and `src/source_archive.zig` for
the new files.

## 3. Each command

The CLI asks two things where it asks one (`actions_zig`): which language the
application is (`src/`, as today: templates, Node's packages) and whether
there is a Zig program (a `.zig` file in `src/` or `plugins/`). Each of its
twelve uses is one or the other.

| Command | What changes |
|---|---|
| `build` | Scans both folders. Node's packages and codegen when the application is TypeScript; `framework/bin/actions` when there is a Zig program; both for a TypeScript application with a plugin |
| `start` | The server starts each program it was compiled for. It refuses, before anything is opened, when either cannot run from the folder: today's check, asked for both |
| `dev` | Watches `plugins/` with `src/`. A change scans again. The build digest unchanged: the Zig program is compiled again if there is one (the build's cache answers when no Zig file changed) and every process is started again, as today. A compile error is shown and the old program serves on. Changed: the server is started again, as today |
| `check` | The handlers' command becomes one line that starts the program named in its environment (`FRAMEWORK_PROGRAM`, set by whoever starts the process, as `FRAMEWORK_ROLE` is): no new flag. The simulated server starts a process of each program and gives each CALL to its own. Plays `plugins/*/tests/` after `tests/` |
| `repl` | `check`'s handlers, so the same |
| `replay` | The same one line. A record's operation says which program answers it; `--all` sets it for each CALL's process. The fingerprint is compared with that program's READY |
| `failures` | Nothing: it only reads |
| `new` | Nothing. No empty `plugins/` is made |
| Docker | Nothing. Both templates copy a built project, and `framework/bin/actions` is in it, built by `kissly build` beside the server. No compiler in the image. A TypeScript application keeps Node's image |

Files: `cli.zig`, `src/check_play.zig`, `src/sim_project.zig` and
`src/sim_production_real.zig` (the processes `check` starts),
`src/replay_command.zig`, `src/repl.zig`, `src/build_lock.zig`,
`docs/guide/plugins.md` (it tells people to copy into `src/` and `tests/`),
`docs/guide/build-dev-deploy.md`, both `AGENTS.md` templates.

## 4. One program fails while the other serves

| What happens | The failed program's operations | The other's |
|---|---|---|
| Its process dies after the start | Requests in its slots are ended as today (`sidecar_on_close`, by channel). New ones get the failure page, "nothing was applied", until the supervisor's next start pairs | Served. The gate before a slot is taken asks for a ready process of the operation's program, not of any |
| Its READY is refused (another digest or registry: a stale `actions`, a stale Node) | Never paired; the log says which and why, as today; its requests get the failure page | Served |
| It never starts, at the first start of a server people reach | The start ends, as today when the one program does not start | Not served: a server that can answer half its addresses is not started. After the start it is the first row |
| A worker process dies | Its run ends `no_answer` and its failure action is told, as today | Nothing |
| A panic in a plugin's action | The Zig process ends and is started again; a TypeScript request in flight is untouched | Served |

## 5. A worker still pending when its plugin's folder is deleted

**Today, and kept:** the new server starts. The log names the worker by name;
the name is no worker of the new build, so the start skips the dispatch with
one warning ("which is not a worker of this project. Skipped: it can never
complete"). It is not run and nothing is recorded. Its failure action went with
the folder, so there is nobody to tell. Operation numbers are not moved by a
deletion (`operations.json` keeps the entry).

**Added:** the guide's page says it, in "taking a plugin out": let its work
finish first, and what is lost if not. A test that holds the warning with a
plugin's worker.

**Later:** the build saying, before a deploy, that pending work names a worker
it no longer has. It would need the build to read a live database's log.

## 6. Steps

Each is a commit that passes the gates. Steps 1 to 3 are the smallest piece:
one plugin action, a request, inside a TypeScript application.

1. **The scan reads `plugins/`.** The folder loop moved out, `plugins_dir`, the
   name rule and refusals, `operations_zig`, the manifest's `program`, codegen
   skips Zig, the Zig adapter's routes, the cross-program worker refusal. The CLI does not give
   `plugins_dir` yet. Seen by: the scanner's tests; every committed generated
   file written again.
2. **The server gives each operation to its program.** `Program`, the
   supervised table, channels, counts, first start, `held_release`, the
   supervisor's commands. Seen by: simulation tests with two programs (each
   CALL reaches its own; one dies and the other serves; one's READY refused).
3. **`build` and `start` for a TypeScript application with a plugin.** Seen by:
   `test-project`, the first app with `plugins/hello/` and one request action,
   against the real server, Node and `actions`; and a Zig application with the
   same plugin. Until step 5, `check` of such a project fails loudly (the
   TypeScript program says it has no such action), not silently.
4. **A plugin's workers and crons.** Worker processes by program; the start's
   count and refusal. Seen by: the sign-in example's `login_send` run end to end.
5. **`check`, `repl`, `replay`.** The one-line command, a process for each
   program, `plugins/*/tests/`.
6. **`dev`.** The watch and the reload.
7. **The guide, the templates, the deleted-plugin test,** and the sign-in
   plugin as a project test.

## Left for later

- A handle starting a worker of the other program.
- Starting only one program's processes again in `dev`.
- A module for each plugin.
- `--sidecar` with two programs; the program said in READY, if that is wanted.
- The build's word on pending work of a removed worker.
- One round trip for Zig actions (already owed by the Zig sidecar).
- `check` warning of a plugin's known faults by its first line.

## Risks

- **`src/dte/server.zig` has 2,494 bytes left and `annotation_scanner.zig`
  2,477.** Both steps are planned to take bytes out of them. If the five
  callers of `ready_channel` cost more than its body frees, step 2 stops.
- **`check`'s simulated server starts the handlers itself**, and was not read.
  Step 5 may be larger than the others.
- **A worker's run ended in the log, for a worker that is gone.** The dispatch
  is skipped; what the start does with that run's end entry was not read.
- **The Zig build's errors may name the copy** (`framework/run/plugins/...`),
  not the person's file. Matters for the missing `yours.zig`.
- **Six more worker processes by default** for a project with workers in both
  programs (6 each, where it has 6). Small, and asleep when idle by the Zig sidecar's
  design; not measured.

## Decided

**Ruled by the owner, 2027-01-01:** a project may hold actions in many
languages. Each language is configured with a sidecar of its own, and every
action is pointed at its own. All parts of one action are in one language.
`site/docs/04-any-language.md` promises the same, a worker in another language
included. It overrides what this design says elsewhere:

- **`src/` may mix languages.** `zig_beside_typescript` goes, and the refusal
  for `src/report.zig` in section 2 with it. `action_in_two_languages` stays.
- **Not two programs, but one for each language.** Every "both" or "two
  programs" above is a table by language, its size known when the server is
  compiled. `operations_zig` becomes each operation's language.
- **A handle starts a worker of any language,** and a worker names an action
  of any language. Each language's generated names cover every worker and
  action of the project, not its own table alone. The refusal for
  `src/pay.ts` goes. To design: how the data's type crosses, and who checks it.
- A plugin is then only a folder with a name rule: it needs nothing of its own
  from the server.

How several languages run beside one server is now its own design,
[many-languages.md](many-languages.md), which also lists where this one was
wrong. Where they differ, that one holds.

By us, small and cheap to change; the owner is told:

1. `--workers=N` is N for each language that has a worker; the sum is held to 16.
2. The other refusals' words as proposed in section 2.
3. `check` plays `plugins/<name>/tests/` by itself; one is named by its path.
4. No module for each plugin and nothing special about `yours.zig`: the owner
   wants no new rules.
5. The folder is the prefix: `plugins/login/`.
6. Pending work of a deleted plugin is dropped with the start's warning.

**Changed since:** a Zig action's reads take one round trip when the build can
read what it asks (#256).

**Order:** after the Rust adapter. Several languages in one project came first in
an earlier order of the same day; it is on hold, and plugins do not wait for it
(`roadmap.md`).

## Not checked

- `src/sim_project.zig`, `src/sim_production*.zig`, `src/check_run.zig`: how
  `check` starts and feeds the handlers.
- How the copy in `framework/run/` takes a Zig file outside `src/`: the path
  function was read (`project_path_of` keeps a path that is not under `src/`),
  the walk that builds the list of members for Zig was not.
- The recovery of a `run_ended` entry whose dispatch was skipped.
- Whether `dev_reload` knows which files changed.
- `audit.txt`, the write places' list and the client's checks for a project
  with two folders.
- `packages/rust` and the adapter kit's readers of the manifest.
- The idle memory of each program (0.7 MB and 34 MB are `plugins.md`'s).
- Read by agents, and of those only these lines by me: the log's skip
  (`wal.zig`), the slot's owner (`shm_process.zig`), the Zig adapter's route
  check (`adapter.zig`), codegen's skip of native annotations, `held_release`.
  The rest of what sections 3 and 5 say of `cli.zig`, `codegen.ts`,
  `dispatch.ts`, `worker_host.ts`, `pending_dispatch.zig` and `replay_command.zig`
  is the agents' reading.
