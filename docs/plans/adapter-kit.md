# One standard for every language adapter

2026-12-30. On paper; nothing is built. Read at main `6f21ac6d` and
TigerBeetle `5d934474e`. No duration here was measured. What an adapter is made
of is decided in `../internal/decision-adapter-core.md`; this is how each is
developed and tested.

## The page to read alone

**The owner:** "the adapter have a standardized development and testing
requirements. same app, same tests. the adapter repo is in charge of rnning
the checksum."

**Proposed: an adapter kit.** One small application, one set of tests and one
list of planted faults, written once and run from outside against any adapter.
An adapter is official when the kit passes on it, on x86-64 and ARM, on its
language's oldest and newest version, on every change.

**My reading of the last sentence** (a reading, not the owner's words): proving
that bytes arrive whole is the job of the adapter's tests, which compare every
byte, and a running site does not pay for it on each message. No flag and no
mode in the product.

**There is a known hole, not fixed** ("A known hole", below): a finished answer
can be written over, and the wrong value saved. The owner, the same day: "we will
try to fix it later". Until it is, the checksum stays on every message. What
depends on it is marked **[hole]**.

1. **One repository, each adapter in its own folder that owns its checks.** The
   kit is made so that it runs on a folder from anywhere, so a split later is a
   move. The owner's choice.
2. **A small app made for the kit**, about twelve actions, one for each part of
   an adapter. Not the shop: it is 37 operations, has no files, and grows.
3. **Seven levels of tests.** Much exists, tied to TypeScript by name.
   Missing: the transfer test, the random driver, and a way to give any of it
   another adapter.
4. **Each adapter brings its own planted faults**, a fixed list of names; the
   kit applies each and must fail.
5. **An adapter hands over a folder with fixed names** and one file of data.
   The kit prints one line a level.
6. **Built in the order pipe first, shared memory last**, so most of an adapter
   is tested before the dangerous part exists.
7. **A protocol change is one commit** that changes the server, the vectors and
   every official adapter.
8. **About three machines for each adapter** on a change; speed on main only.
9. **Before the outside person: one step.** Node's newest version tested beside
   its oldest. The transfer test comes with the hole's fix, and all else after.

What I found that matters now:

- The promise "the oldest and the newest are tested" does not hold: only Node
  22 runs (`decision-adapter-versions.md`; `ci.yml`, `clients` and
  `test-project`). The outside person may well have a newer Node.
- The example's tests already know no language: `.test` files of requests,
  answers and SQL (`examples/ecommerce-ts/tests/`).
- No test compares two languages, and the driver that would is not built
  (`decision-adapter-core.md`, step 1).
- Six vector files have no writer, two are written by TypeScript, and two
  have no reader.

## A known hole: an answer written over after it was finished

**What can go wrong.** A process writes its answer into memory it shares with the
server, says it is finished, and the server copies the answer. Nothing stops the
process from writing there again. If it does, one value can become another that
still reads as a good answer, and the server saves it. Nobody is told.

Two ways, found by the two advisers when they were asked whether the bridge's
checksum can go (2026-12-30). Neither has been seen to happen:

1. **A handler that was given up on goes on writing.** An adapter with threads
   lets each handler write straight into the shared memory. One is slow, the
   adapter finishes its call without it, and the server gives the place to
   another person's request. The old thread writes into the new answer: a value
   of one request is saved in another's. No path to it was seen in TypeScript's
   adapter, which copies a finished answer over in one step. In a new adapter it
   is an easy mistake.
2. **A native library in the application's process writes through a stale
   pointer** and hits an answer. Both advisers judge it rare. Any language can
   load such a library, so no adapter's tests can rule it out.

**What stands in the way today.** The checksum. It refuses the message when it
was made from bytes the stray write did not reach, as TypeScript's is
(`packages/ts/native/shm_handoff.h`, `handoff_finish`: over the private answer,
before the copy). It is weaker in the Zig process's code (`call_answer`,
`src/dte/shm_process.zig`), which makes it over the shared memory: damage done
before that is stamped as good.

**So the checksum stays, on every message, until this is fixed.** It is nearly
all of what the bridge costs, and both advisers would remove it once the transfer
test passes; the TigerBeetle one only if every adapter uses the shared hand-off.

**The likely fix, not decided:** a handler writes its answer in private memory;
one function of the shared core checks that the place is still held, copies the
answer and finishes; an adapter is never given the shared memory's address. That
closes the first way. It does not close the second, whose risk is then accepted
in words or stopped by something else.

**Fixed when:** the first way, planted on purpose with a handler that goes on
writing, cannot change an answer, in both regions (requests and workers); every
planted fault fails the transfer test; and what is left of the second way is
written in the guide's promises.

## What TigerBeetle shares, exactly

| Shared, once | File |
|---|---|
| One core under every client | `src/clients/c/tb_client.zig`, `tb_client/` |
| One list of languages; CI walks it | `src/scripts/ci.zig`: `LanguageCI`, a struct of imports; the `Language` enum comes from its fields |
| One contract for a client's checks | each `src/clients/<lang>/ci.zig` exports `tests`, `validate_release`, `release_published_latest` |
| A real server for the samples | `src/testing/tmp_tigerbeetle.zig` |
| The same four samples in each language | `samples/basic`, `two-phase`, `two-phase-many`, `walkthrough` |
| One README template each language fills | `docs_types.zig`, `docs_samples.zig`, each `docs.zig`; `src/scripts/client_readmes.zig` fails a stale one |
| Generated types, committed, freshness checked | `<lang>_bindings.zig`; `build.zig` under `CI` |
| A workload that drives a client as a process, over stdin and stdout | `src/testing/vortex/workload.zig`, `rust_driver/`, `java_driver/`, `zig_driver.zig` |

What they do not share: the test code. The sample loop is typed again in all
six `ci.zig`; the integration tests are about 1,500 lines by hand in each
language; nothing compares the samples; there are no shared vectors. Vortex has
drivers for two of six languages and runs one second in a client's CI.

**We copy:** one repository, the list of languages, the fixed names in each
folder, the temporary real server, the driver over a pipe, freshness of what is
generated. **We go further:** our tests are data, so they are written once.

## 1. One repository or one for each adapter

**Recommended: one repository; `packages/<language>/` is "the adapter repo"** and
owns its checks, as TigerBeetle's `ci.zig` does. The owner's choice.

- A protocol change reaches every adapter in one commit, and one number covers
  all (`versions.md`: "one number for everything").
- The protocol still moves, and nothing is released.
- A stranger needs the kit as one program, the vectors and the app beside it,
  and a page of rules, not our repository. The release carries them; their
  adapter lives where they like.

Turned down: a repository each, now. Every protocol change becomes a change in
each, with a version of the core pinned in each. It is right once an adapter
has its own maintainers.

## 2. The same app

**Recommended: a small app made for the kit**, in `packages/kit/app/`.

| Part of an adapter | The app's action |
|---|---|
| A read on one trip; a write | show a note; add a note |
| Two trips (SQL the build cannot know) | search |
| A live page | the list of notes |
| A worker that queries, and its two endings | check a link |
| A cron | remove old notes |
| A file sent up and down (pack) | attach, download |
| Sign-in, sign-out, revoke | three actions |
| The handlers' randomness | a token |
| Failures | one throws, one never returns, one returns a promise |
| Limits | a page, an answer and a value one byte over |
| Every type of value, with a number past 2^53 | one table read and written back |

A plugin is a folder of ordinary actions (`plugins.md`): it asks nothing more
of an adapter and gets no action of its own.

**Written once:** `schema.sql`, `migrations/`, `tests/`, and the markup as
text. **Written by hand in each language:** only `src/`, one file an action,
the same names. **Shown to be the same, by the kit:**

1. the build's output is equal: operations, routes, each SQL text, timeouts,
   the cron, `workers.txt`, `audit.txt`, with file names left out;
2. the shared `tests/` pass;
3. random calls are answered with the same bytes (level 4).

Turned down: the shop as the kit's app. Keeping two shops alike was already
given up (`decision-two-shops.md`), and it has no files. It stays TypeScript's
example and its larger test.

## 3. The same tests

| Level | Exists, usable | Missing |
|---|---|---|
| **1 Bytes** | `packages/vectors/`, written by the server, checked fresh (`zig build vectors`, then `git diff`) | A writer for `crc`, `method`, `route_match`, `worker_result`; one list of the files an adapter must read: each reads its own choice today |
| **2 Hand-off** | `src/scripts/handoff_checks.sh`: models, ThreadSanitizer, herd7, ARM instructions, each with its control | **The transfer test:** separate processes, millions of messages of random sizes both ways, each byte held against what a seed says it must be, worked out apart by the checker. On the core, then through each adapter's loop |
| **3 Behaviour** | `kissly check` plays `.test` files with the real handlers over pipes; `test-project` uses the real server | `test-project` names TypeScript (`new --ts`; `cli.zig:691`). A short list of real-server tests that take the adapter as data |
| **4 Random calls** | Seeded random requests for one adapter (`project_tests_check_random.zig`) | The driver: the same CALLs to every adapter over replay's pipe, answers compared. With one adapter: against answers kept in the repository |
| **5 Failure** | With real node in `project_tests.zig`: killed, stuck, endless loop, restart | The five rules of `multi-language-adapters.md` as one program given a command; an abandoned handler that still writes **[hole]** |
| **6 Speed** | `bridge_benchmark.zig` (branch `bridge-parts`): `bridge_<language>_take_<size>`, `bridge_<language>_answer_<size>`; node's is written | Processor time in place of elapsed time. Recorded, never refusing (`measuring.md`) |
| **7 Messages** | Golden files for the build (`src/testdata/`) | One list of situations; each adapter's run-time message for each, in one file, naming file and line. Today they are inside TypeScript's tests |

The transfer test compares in full, not by a checksum: a comparison says which
byte.

**[hole]** While the checksum stays, level 1 also holds "a wrong checksum is
refused". When it goes, levels 2 and 5 are what replaced it, and passing them is a
condition of "official".

Turned down: test code shared across languages by a layer over them. The tests
are data and a driver; what is in a language is repeated plainly.

## 4. How it is known the tests would notice

Each adapter brings `faults/`: small patches to its own code under fixed names.
The kit applies each to a copy, runs, and must fail; it prints which level
noticed. A fault no level notices fails the kit.

The names every adapter must bring: an integer's byte order turned; two
parameters swapped; a length one short; the last row dropped; a number past
2^53 rounded; the previous call's answer given; READY before the handlers
loaded; the process stays after its socket closed; a promise let through; the
clock read in a phase.

Planted by the kit, needing no patch: each vector file damaged; a CALL cut
short. In a test build of the core **[hole]**: the word stored before the
bytes, a write after it, a wrong offset, a slot used again early, a handler
given up on that goes on writing.

An input that found a real fault is kept in `packages/kit/inputs/` and always
run.

Turned down: a fault switch inside the adapter. It would be a mode in the
product.

## 5. What an adapter hands over

`packages/<language>/`:

| Name | What |
|---|---|
| `adapter.json` | Name; the language's oldest version; file endings; the commands to serve, to replay, to run a worker under `check`, to run its own tests, to run the benchmark. No default for any |
| `app/src/` | The kit's app |
| `faults/` | The named patches |
| `messages.txt` | Its message for each situation |
| Its own tests | Whatever the language needs, run by the command above |

Its calls are already held to `packages/vectors/surface.json`.

One command, `zig build test-kit -Dadapter=packages/ts`, prints:

```
bytes      24 files, every case read
hand-off   5,000,000 messages, 0 differ
behaviour  14 tests, 12 on the real server
random     10,000 calls, 0 differ (seed 81733)
failure    5 rules
faults     10 of 10 noticed
messages   18 of 18
typescript, protocol 31, node 22.11: passed
```

**Official:** in our repository, this passing on both processors and both ends
of its language's versions, on every change, on the shared core. **Unofficial:**
the same program from the release, run by its author, printing the same lines
and "run by you". An adapter with its own hand-off is outside what we proved,
and the page says so **[hole]**.

## 6. Development

The order, each step tested before the next:

1. Bytes: the vectors. No server.
2. The pipe: replay's loop. Levels 3 (under `check`) and 4 run already.
3. The app, action by action, until `tests/` pass.
4. Failures and messages.
5. The core's binding: the hand-off, then the real server.
6. Faults, speed.

**Generated:** the protocol's numbers and limits, the table of actions, the
core's header. **Written:** values in and out, `db`, `page`, `worker`,
`action`, failures, the app, the faults.

For an agent: one page (`packages/kit/ADAPTER.md`, under 800 words), the brief
kept beside it, and failures that name the vector's case and the byte. Where it
has to read TypeScript's adapter, the page is mended.

Turned down: starting from a copy of TypeScript's adapter. Its shape is
Node's.

## 7. A protocol change

One commit: the server, the regenerated vectors, the generated numbers of each
language, every official adapter, and the protocol's number, which READY
states and the server refuses when it differs. The freshness check stops a
commit that forgot the vectors. I found no step that regenerates
`packages/ts/src/protocol_generated.ts`; it gets one.

A stopped adapter is marked so in `adapter.json`, is skipped, and is brought
up to date when restarted. Today the stopped Rust is still built and compared
on every change (`ci.yml`, `rust`).

Turned down: a server that speaks two protocol numbers. Nothing is released.

## 8. What the CI costs

| Where | What | Minutes, estimated |
|---|---|---|
| A person's machine, quick | Levels 1, 3 under `check`, 4 with 1,000 calls | under 1 |
| GitHub, each change, x86-64, oldest and newest version | All but speed | 10 each, limit 15 |
| GitHub, each change, ARM | Levels 1, 2, 4 | 5, limit 10 |
| GitHub, main only | Speed, in the measuring job | inside its 15 |

Three machines for each adapter; 14 of GitHub's 20 are in use at once, so a
third language needs the limit raised or jobs joined. Long random runs go to
the fuzzing machine. Turned down: ARM for every level; only the hand-off
differs there.

## 9. Steps

**Before the first outside person** (TypeScript only):

| | Step | Done when |
|---|---|---|
| 1 | Node's newest version beside 22 | `test-project` and the adapter's tests pass on both in CI |

**After**, in order:

| | Step | Done when |
|---|---|---|
| 2 | The hole's fix and the transfer test **[hole]** | "Fixed when", above; 5 million messages pass on both processors with the checksum off, and each planted fault fails it. Then the checksum can go |
| 3 | Vectors: a writer for each, one list | No file without a writer; TypeScript reports each file read |
| 4 | The kit's app in TypeScript, with its tests | `check` passes; each row of section 2's table is reached |
| 5 | The random driver, TypeScript against kept answers | A planted wrong answer fails it |
| 6 | `faults/` for TypeScript | 10 of 10 noticed |
| 7 | `adapter.json`, and `test-kit` taking it | The kit runs with TypeScript named nowhere in it |
| 8 | Failure and messages as kit levels | The lines of section 5 print |
| 9 | The core as a library (`decision-adapter-core.md`) | Level 2 passes on it |
| 10 | A second language, when the owner says | The kit passes on it |

Steps 3 to 6 are worth doing if no second language ever comes.

## Only the owner can answer

1. **One repository?** Recommended: yes, each adapter a folder.
2. **A small app for the kit, and the shop left as TypeScript's example?**
   Recommended: yes.
3. **Does the stopped Rust go on being built on every change?** Recommended:
   no; marked stopped, brought up to date at its restart.
4. **Is the kit a command a stranger runs** (`kissly adapter check`), or only
   a build step of ours until somebody asks? Recommended: a build step now.
5. **Must the markup be the same bytes in every language?** Recommended: yes
   in the kit's app, or level 4 has to decode before it compares.
6. **An unofficial adapter with its own hand-off, once the checksum goes
   [hole]:** allowed and said to be unproved, or refused? Recommended: allowed
   and said.
7. **Does step 1, Node's newest version, go into the list before the person?**
   Recommended: yes, they may well have it.
