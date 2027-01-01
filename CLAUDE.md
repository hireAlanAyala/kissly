# Kissly

Ecommerce HTTP server built in Zig, following TigerBeetle conventions.

**Philosophy:** Build the foundation correctly, then ship confidently. Every layer trusts the one below it because every layer was built to be trusted. Infrastructure isn't overhead — it's the product. Assertions, comptime checks, and round-trip tests are guarantees that compound. Cut corners in the foundation and every layer above inherits the doubt.

When faced with decisions always take the most correct approach never the simplest approach. We are shooting for safety and reliability.

**Porting from TigerBeetle — cp first, trim second.** When adopting any TB primitive or module (trace, time, bench, constants, checksum, scripts), the default is: `cp` the TB file in its entirety, then each deletion or change from the original is a conscious decision that has to be justified. Do **not** write a new version "in the style of" TB's and later realign — that's the anti-pattern this rule exists to prevent.

The cost of writing fresh isn't visible at port time. It shows up later, quietly: TB makes specific decisions we don't recognize as load-bearing, we skip them, then pay for the loss months later when the missing decision would have helped. Concrete example: `dte/bench.zig` was written "in the style of" `src/testing/bench.zig` and swapped `TimeOS` + `stdx.Duration` for raw `std.time.Timer`. TB's choice presumably encoded something (monotonic-clock handling, determinism, type-safety invariant) — we don't currently feel the loss, but we also never paid the cost of understanding it. Writing fresh means we accumulate silent drift.

The discipline:

- Start from TB's file in its entirety
- Every deletion requires a named justification falling into one of three buckets:
  - **Principled** — TB's answer doesn't fit our domain (e.g., VSR client loop → HTTP client loop)
  - **Flaw fix** — TB has a known weakness we can cheaply improve (e.g., adding `assert_budget` where TB prints without enforcement)
  - **Tracked follow-up** — temporary state with a known end condition
- Every deletion that *can't* be justified reverts to TB's code
- Every surgical addition (new function, new field) gets a comment explaining why it's ours and not TB's

The "80% survival" heuristic is a *signal* that trimming is heavy, not a license to write fresh. If trimming would drop more than 80%, that's usually a sign the port is going in the wrong direction — TB's file is shaped for a concern that doesn't apply — and a fresh file is legitimate. But the default is still to start from the cp and ask "what exactly are we keeping vs trimming" before reaching for a fresh buffer.

From-scratch ports accumulate subtle deviations (wrong field order, missing self-tracing, hardcoded values instead of constants, private vs pub). Each deviation is small, but they compound. Surgical edits on the real file produce an auditable diff where every change from TB's original is intentional and documented. Reference repo: `/home/walker/Documents/personal/tigerbeetle`

## Working Habits — Lessons From Past Mistakes

Rules distilled from concrete incidents. Each one cost hours or a commit to revert. Re-read before starting work in the relevant domain.

- **Never rewrite constant tables from memory — generate, then self-test.** Hand-typed CRC/lookup tables get corrupted byte-by-byte and the bug surfaces at runtime under real traffic. Compute the table in code at init and assert a known-good checksum of it, or `comptime`-generate and assert against a fixture. A self-test on the table is non-negotiable.

- **Prebuilt artifacts drift — CI must rebuild from source.** If the repo ships a compiled artifact (native addons, WASM, codegen output) and its source can change, rebuild it every CI run. A stale addon that silently drops responses (→ 503) hides until production load. An integration test that exercises the artifact is the backstop.

- **Bisect before rearchitecting a performance regression.** When throughput drops, `git bisect` or `git log -p` the suspect subsystem and find the commit that regressed it — *before* designing a new mechanism. A regression from a 4-line tick-loop edit is not a reason to add io_uring FUTEX_WAIT. The simplest explanation is almost always a recent unrelated change.

- **For new platforms, diagnose comprehensively in one commit — not iteratively.** Do not push single-flag diagnostic commits (`errno`, `--log-debug`, `O_RDWR` vs `O_RDONLY`) one at a time against CI. In one commit collect: errno at every syscall, environment dump, flag matrix, strace-equivalent, and the timeline of events. One-by-one guessing on CI wastes the feedback loop and pollutes history with 10 diagnostic commits that all get reverted.

- **Don't delete plan files without checking every phase.** "Phase 1 done" ≠ "plan done." Before `rm docs/plans/*.md`, grep for `- [ ]` or Phase markers in the file. Deferred phases are work — deleting the plan loses the roadmap. If a phase was intentionally dropped, move it to `todo.md` with justification.

- **Audit in one deep pass, not in rounds.** If doing a TB/safety audit, produce the full checklist up front — TB's six principles, assertion anatomy, bounded loops, pair assertions, boundary vs inner trust, mark coverage. Walk every file once against the full criteria. Commit messages like "second audit", "deeper audit", "final audit", "remaining audit items" indicate the first pass had no structure — and each round re-reads the same code.

- **Don't ship known-throwaway code.** If a commit message contains "to be replaced by" or "placeholder until", don't commit it — wait for the real implementation in the same session. Shell scripts, Dockerfiles, or CLIs shipped knowing they'll be deleted in hours are pure churn and confuse history.

- **Repeat checks, refuse abstractions.** A decision is written out in every place that takes it; a fact or a constant is kept once. Before adding a helper, wrapper or fixture, ask what the caller's reader can no longer see. See `docs/internal/decision-repeat-checks.md`.

- **Check memory/ before acting in a domain with prior guidance.** The `memory/` directory holds lessons from previous sessions. If you're about to delete plans, write a CRC table, diagnose CI, or trigger anything in `memory/MEMORY.md`, re-read the relevant entry first. Repeating a mistake that's already documented is worse than making a new one.

- **Re-read TIGER_STYLE before starting any TB-port phase.** `/home/walker/Documents/personal/tigerbeetle/docs/TIGER_STYLE.md` — end-to-end, ~20 minutes. The single cheapest upstream intervention that reduces the land-then-retrofit round count. The benchmark-tracking plan's Phase C first pass missed multiple TIGER_STYLE rules (written "in the style of" the template, guessed budgets, positive-only pair-assertions) that were all explicit in the doc — details had just faded between phase 0 and phase C. Sections that bite most often: the golden rule of assertions (positive AND negative space), units-last naming (no abbreviations), 70-line function limit, zero technical debt, back-of-the-envelope sketches for budgets. Treat the re-read as a phase prerequisite in the same category as preflight inspection of the TB file being ported.

- **When adding a new fuzzer, register it in CFO too.** Wiring `foo_fuzz.zig` into `src/fuzz_tests.zig` is half the job — the fuzzer also needs an entry in `src/scripts/cfo.zig`'s `Fuzzer` enum and weights table, or it gets zero continuous-fuzzing coverage and rides on smoke-seed luck alone. CFO calls `fuzz {tag_name}`, so enum tags must match `fuzz_tests.zig` Fuzzers exactly. The 2026-04-30 audit found four boundary fuzzers (`message_bus`, `worker_dispatch`, `codec`, `render`) registered in `fuzz_tests.zig` but missing from CFO entirely, plus a stale `sidecar` entry that referenced a non-existent fuzzer (silently failing every CFO dispatch attempt for an unknown duration). The TB-shape testing-layer model — smoke for sanity, CFO for swarm coverage, VOPR/sim for correctness — only works when each layer is actually running. Verify `cfo.zig`'s roster matches `fuzz_tests.zig` whenever you touch either.

- **Open the pull request and stop: one session lands.** Do not merge unless the owner told this session to. On 2026-12-31 two sessions merged without knowing of each other, and an hour of checks on four finished changes counted for nothing: a merge changes what the others were tested on. A pull request runs a short set of tests. The whole suite runs once, on the branch `landing`, for all that lands with it, and main gets that very commit (`src/scripts/land.sh`).
  - Finished changes land together, at most four.
  - A failed test is never run again before its log and its seed are kept.

## Grading anything made for developers

**Before you measure, or believe a measurement of, a correctness tool, an experiment or a change for users of the framework, read `docs/internal/decision-grading-tools.md`.** A rule the developer did not think of, or a test they did not write, is theirs and never a miss of ours. Sort each fault into ours and theirs first, report the two apart, and count partial help. A total of both points at the wrong thing to build.

## How we write an essay

The owner's recipe (2026-12-30, its stops and rounds 2027-01-01), for every new essay on the site. Where the files live and which essays there are: `site/docs/STRUCTURE.md`, "Essays".

We are not trying to convince anyone. We are looking for the person who already thinks like us, and we want to set off a part of their mind they hadn't noticed yet.

It is made in four rounds (owner, 2027-01-01). **Each ends with a stop: show what there is, ask the one question, and wait.** A round is done again until the owner says it is right. Never go on to the next by yourself, and never show the essay when the points were asked for.

**Round 1: the points**

1. **Name the one idea.**
2. **Write one raw draft in a single go.** It is only there to find points in. It is not shown as the essay, and not one sentence of it has to live.
3. **Write down the points that hit.** One line each. Use what the owner has said before and says now, in their words.
4. **Ask what is underneath each one.** "What are the underlying real points? Not the examples but the philosophies." Two points with the same belief under them are one point.
5. **Cut the rest.** If a point explains more than it hits, or another essay already makes it, it goes. Say which went, and why.

> **Stop.** Show the points, one line each. Ask: *"Which of these are yours, and what is missing?"* The missing one is often the middle of the essay: in "Your software is guessing" it was "learn about your user". Go round again with the answer.

**Round 2: the order**

6. **Put them in a line, so that each makes the next one necessary.** The line carries the argument; it is not told as a story.
7. **Say it for everybody first.** What it means for the thing of the day (agents) is one sentence, at the end.
8. **Write ten titles**, by "The title", below.

> **Stop.** Show the line and the three best titles. Ask: *"Is this the order, and which title would you say out loud?"*

**Round 3: the essay**

9. **Write it from scratch**, from the points and not from the draft.
10. **Dictate, don't narrate.** No "you reach the gap, you fill it, then". State it and move on. Short sentences, one short paragraph for each point, no headings.
11. **Admit our own cost once.** One sentence.
12. **End on the line they'll repeat.** Then stop.
13. **Read only the first line of each paragraph.** They should still make the argument, and every line should be true.

> **Stop.** Show the whole essay. Ask: *"Which line do you like most, and which doesn't sound like you?"* A line they like goes to the front or the end, in their words. One wrong line is mended; a wrong tone or order is written from scratch again. After three rounds that come no closer, the points are wrong: go back to round 1. (The essay on intertwined logic had six drafts and three arguments in it.)

**Round 4: out**

> **Stop.** It goes on the site only when the owner says "publish". Then read the live page, and give its address.

Two things we never do (owner, 2026-12-31):

- **Never write in a cryptic or technical way.** Use words anyone would say out loud. If a line sounds clever but has to be worked out, say it plainly.
- **Never leave the reader to arrive at their own conclusion.** Say what each point means for them, in the same paragraph. Don't hint, and don't put two facts side by side and hope.

Leave out examples, code, named tools, Kissly and proof.

### The title

1. **Say what's wrong, not what it's about.** A subject alone ("Determinism") is a chapter, not a title.
2. **Make it something a person could disagree with, or wants answered.**
3. **Five words or fewer, all of them plain.** Longer only when it's a person talking.
4. **Name the reader's world.** Never Kissly, never a feature.
5. **Give the point, hold back the reason.** The reason is why they read on.

Write ten, and keep the one you'd say out loud. "Safe database, unsafe server" and "Agents should decide less" pass all five.

## Design Principles (from TigerBeetle)

TB's design goals, in order: **Safety > Performance > Developer Experience.**

These six principles are the decision framework for every design
choice. When evaluating options, check all six. If an option violates
any principle, it needs a strong justification or it's rejected.

| Principle | TB's words | What it means in practice |
|---|---|---|
| **Safety** | "It is far better to stop operating than to continue operating in an incorrect state." | Crash, don't corrupt. Assertions over error handling. The system must be provably correct, not hopefully correct. |
| **Determinism** | "Same input, same output, same physical path. Supercharges randomized testing." | Any test failure reproducible by seed. No timing-dependent behavior. No kernel-managed non-determinism in the hot path. If sim tests can't exercise it deterministically, redesign it. |
| **Boundedness** | "Put a limit on everything. All loops, all queues must have fixed upper bounds." | Static allocation. Comptime-known sizes. No unbounded waits, no unbounded queues, no dependencies on external timing. If it doesn't have a limit, it's a bug. |
| **Fuzzable** | "Assertions are a force multiplier for discovering bugs by fuzzing." | Every code path reachable by PRNG-driven tests. If adding an option doubles the state space for marginal gain, reject it. Fewer paths tested thoroughly beats more paths tested shallowly. |
| **Right primitive** | "Zero technical debt. Simplicity is the hardest revision." | Use the actual primitive, not an abstraction over it. Don't wrap futex in eventfd. Don't wrap `extern struct` in self-describing wire format. Don't send a network request for data you already have. The simplest correct implementation is usually the primitive itself. |
| **Explicit** | "Be explicit. Minimize dependence on the compiler to do the right thing for you. Always motivate, always say why." | Typed layouts over dynamic discovery. Known schemas encoded in structs, not rediscovered at runtime. Code should state what it does — `futex_wake(&addr)` not an abstraction that hides the mechanism. |

### Applying the principles

When choosing between options:
1. Check each option against all six principles
2. If an option fails one, document why and what it costs
3. If two options both pass, prefer the one with fewer moving parts
4. Never trade safety or determinism for performance — TB's priority order is explicit
5. "The best time to solve performance is in the design phase" — design for performance by choosing the right primitive, not by optimizing the wrong one

## Quick Reference

```bash
sh zig/download.sh          # one-time: download Zig 0.14.1
npm ci                      # one-time: install TS dependencies (exact, from the committed lockfile)

# --- Sidecar development (TypeScript handlers) ---
cd examples/ecommerce-ts    # its packages are installed by the build
npm run build               # kissly build: scan, generate dispatch, compile the project's server
npm run dev                 # kissly dev: server + sidecar + watch + reload

# --- The CLI (what a user is handed; in this repository it is zig-out/dist/kissly) ---
./zig/zig build cli                                    # build it, nothing run
./zig/zig build cli-run -- new --ts /path/to/project   # build it and run it: scaffold a project

# --- Runtime commands (kissly binary) ---
#
# start — run the server (--development: here, making the database when
# there is none, as `dev` does; without it, on a folder that `create` made, with
# the site's key of 32 bytes in SECRET_KEY)
./zig/zig build run -- start --development --data=.         # default port 3000
./zig/zig build run -- start --development --data=. --log=debug  # warn, info, debug, trace
./zig/zig build run -- start --development --data=. --trace --trace-max=50mb
./zig/zig build run -- create /var/lib/shop                 # a site's data, once
./zig/zig build run -- start --address=127.0.0.1 --data=/var/lib/shop
#
# trace — attach to a running server, capture a Chrome Tracing file
./zig/zig build run -- trace --port=3000 --seconds=60       # toggle tracing via admin socket
#
# failures — read the failure record beside a database (only reads);
# --calls lists the call records too (dev keeps them), --call=<n> shows
# one CALL of a reference
./zig/zig build run -- failures --data=.                    # every (no --data in a project: its own) failure, newest first
./zig/zig build run -- failures --data=. 3f9a0c51           # its records in full, by its reference
./zig/zig build run -- failures --data=. --calls
./zig/zig build run -- failures --data=. --export=bug.failures 3f9a0c51  # a reference's records, a file of their own
./zig/zig build run -- failures --data=. --export-text=bug.json 3f9a0c51  # one CALL and its answer as text (--call=<n> when several)
#
# replay — a record's CALLs given to the project's handlers as they are
# now, from the project's directory, through the CLI (which gives the
# SDK's command as --handlers, and builds the source first, Debug);
# compared byte for byte with the recorded answers. Exit 0 same, 1 different, 2 refused. Debugger:
# NODE_OPTIONS=--inspect-brk kissly replay ...
# --all: every record that can be replayed, each CALL in a fresh
# process, handlers' output held back: the determinism check at the end
# of a test run or a dev session (exit 2 when nothing was replayed)
kissly replay 3f9a0c51
kissly replay --call=2 3f9a0c51
kissly replay bug.failures
kissly replay --all
kissly replay bug.json          # a CALL as text: compared with the answer it holds; with `answer` deleted, run and shown: 0 answered, 1 threw, 2 refused
kissly replay kept/             # every text in a folder, by name; 1 when any differs

# --- Development commands (zig build targets) ---
#
# test — prove the code is correct
./zig/zig build unit-test    # unit tests (message, state_machine, http, marks, codec)
./zig/zig build test-project # scaffold a project with the CLI, compile its server, run it end to end
./zig/zig build test-kit     # the adapter kit: an adapter held to packages/kit/rules.json, its report compared with the kept one
./zig/zig build test-client  # the browser engine: its arrival model, then headless Chromium, then headless Firefox, then built pages in parse5
./zig/zig build test-rust    # the Rust SDK on the pinned toolchain: cargo fmt --check, clippy -D warnings, cargo test,
                             # cargo doc -D warnings (offline, locked); refuses another rustc.
                             # Once: (cd packages/rust && rustup toolchain install)
node packages/client/test/browser_test.js --browser=webkit  # the same checks in WebKitGTK (MiniBrowser under a headless sway; not a gate)
node packages/client/test/deployment_measure.js  # a live page through caddy, and seven tabs: measured, not a gate
node packages/client/test/model_test.js 12345 3000  # the arrival model from a seed, 3000 runs
node packages/client/test/pages_test.js zig-out/bin/fuzz 12345  # the pages test from a seed (after zig build)
./zig/zig build check -Dproject=examples/ecommerce-ts/framework/project.generated.zig  # the server for another project
./zig/zig build test-zig-adapter  # the Zig sidecar (packages/zig/); test-adapter-replay: its answers against TypeScript's; zig-adapter-app -Dadapter-app=<folder> -Dadapter-app-scan=<folder>: an app's program
./zig/zig build test         # simulation tests (27 full-stack scenarios + PRNG fuzz, seeded)
./zig/zig build fuzz -- state_machine              # random seed
./zig/zig build fuzz -- state_machine 12345        # specific seed
./zig/zig build fuzz -- --events-max=1000 state_machine  # with options
./zig/zig build fuzz -- smoke                      # all fuzzers in both fuzz binaries, small event counts
#
# scan — validate handler annotations against the database schema
./zig/zig build scan -- examples/ecommerce-ts/src/  # validate annotations
./zig/zig build scan -- <src>/ --project-zig=<file> --zig=process --actions-zig=<file>  # Zig actions in a program of their own: the table it imports
#
# reference — the guide's reference pages, written from the code, and the
# check of the hand-written pages against it
./zig/zig build reference    # docs/guide/reference-cli.md (the argument structs and their help)
                             # and reference-limits.md (dte/limits.zig); ci -- scan
                             # fails when either is stale
./zig/zig build check-errors # docs/guide/testing-errors.md and src/testdata/check_refusals.txt:
                             # an example of every error `check` refuses a test for, each
                             # refused by the parser; ci -- scan fails when either is stale
./zig/zig build docs-check   # every flag, build error and limit (number with its unit) that
                             # docs/guide and site/docs name exists; the pages about `check`
                             # against the parser of tests, the outputs a test compares and
                             # their word budgets; run by tidy
python3 site/build.py        # the whole of site/out (kissly.dev) from its sources; needs
                             # site/requirements.txt; not committed, site.yml builds and deploys it
python3 site/build_test.py   # every old address and every link of it, and a second language
#
# gates — every gate a commit must pass; records the tree when all pass.
# The pre-commit hook refuses a commit whose files are not that tree
# (install: see the top of src/scripts/gates.sh). --docs: tidy only,
# accepted for a commit of Markdown files only. --quick: the gates of
# minutes (smoke, scan, example, unit-test, ledger), accepted on a
# branch, never on main: GitHub runs the rest before it lands
# (src/scripts/land.sh). Every mode first
# refuses a changed file over tidy's 256 KiB blob limit (a file tidy
# exempts by name passes). A failing
# gate's output is kept in .git/gates/failures/, and the run stops
# there (--keep-going runs the rest). Clones on one machine share a
# queue: two full runs at once, each kept to half the cores. Those that
# write into the tree run first, those that measure time last, the rest
# side by side; test-project's tests are shared over several processes
# (-Dtest-project-processes=1: one; -Dtest-project-filter="...": only the
# tests whose names hold it, which a failed one says for itself;
# -Dtest-project-part=2/3: one part, as each of CI's eight machines).
# The gates: ci -- smoke (fmt,
# check of both projects, tidy with docs-check, scripts --help), ci -- scan (canonical
# scan + freshness of generated/, of the build errors' page, of the reference pages and
# of packages/vectors/ with the Rust SDK's protocol_generated.rs),
# example (the TypeScript example's production build and the freshness of
# its framework/, as CI's clients job; needs `npm ci` in examples/ecommerce-ts
# and says so), unit-test, bench, ledger, test, test-sidecar, fuzz -- smoke,
# scripts -- coverage --skip-kcov (CI's coverage run, its events and seed),
# test-adapter, test-rust, test-integration, test-transfer, test-project, test-client. What CI runs
# beyond them (npm ci, the native addon, the seeded fuzz run): the top of
# gates.sh.
bash src/scripts/gates.sh --quick
bash src/scripts/gates.sh
bash src/scripts/gates.sh --keep-going
bash src/scripts/gates.sh --docs
#
# ledger — every write of a fixed size over 4096 bytes in the example's
# production server, against src/write_ledger.txt, where each has a
# reason. -Dledger-update writes the list again and keeps the reasons of
# the lines that did not change (docs/internal/decision-bounded-work.md)
./zig/zig build ledger
./zig/zig build ledger -Dledger-update
#
# guarantees — for each promise about the database
# (src/database_guarantees.zig), the edits that break it on purpose, each
# made in a copy of the tree: the test named beside it must fail by its
# own check. Minutes: at night and before a release, not a gate.
# --only=<text> takes the promises, files and tests that contain it;
# --page writes docs/internal/database-guarantees.md from the list
./zig/zig build scripts -- guarantees
./zig/zig build scripts -- guarantees --only="COMMIT returns"
./zig/zig build scripts -- guarantees --page
#
# test-transfer — the core as a library (libsidecar_core.a) between
# separate processes: the server's code against clients in C, every byte
# compared, then every fault one at a time. -- --only=<scenario> runs one;
# test-transfer-full sends five million messages (minutes; CI runs it)
./zig/zig build test-transfer
./zig/zig build test-transfer -- --only=torn-copy
./zig/zig build test-transfer-full
#
# -Dtest-filter=<text> runs the tests whose name contains it, in
# unit-test, test, test-sidecar and test-integration
./zig/zig build test-sidecar -Dtest-filter="mutation turn:"
#
# compare — the throughput of the working tree against the last commit
# measured (docs/internal/throughput-log.md), on a quiet machine: under
# 0.93 fails, and no verdict when the base differs from itself by over
# 3%. Before pushing a change to a request's path
./zig/zig build scripts -- compare
./zig/zig build scripts -- compare --base=main
#
# bench — measure how fast the internals are (per-operation ns/µs, budget assertions)
./zig/zig build bench           # all tiers: primitive (5 files) + pipeline (state_machine)
```

(SLA-tier HTTP throughput benchmarking and `perf`-based profiling are
being rebuilt under `docs/plans/benchmark-tracking.md` — Quick
Reference entries return once phase D lands `benchmark`.)

**Benchmarking safety:** Always verify zero orphaned processes before
AND after each benchmark run. `npx tsx` spawns process trees that
survive `pkill` (a sidecar is started as `node --import tsx` itself). Use: `ps aux | grep -E "kissly|call_runtime" | grep -v grep | wc -l`
and kill by PID if non-zero. Orphaned processes inflate throughput
measurements by up to 8×. The supervisor uses process groups
(`pgid=0`) to kill entire trees on shutdown.
A project's server is in that list as `kissly start`, not by its file's path, and the
actions of a Zig or Rust project as `framework/bin/actions`, which the command above does
not count: look for both, and kill the server first, or it starts its actions again.

## Documentation Structure

Three directories, two audiences:

| Directory | Audience | What goes here | Lifespan |
|---|---|---|---|
| `docs/internal/` | Framework developers | Architecture, decisions, findings, checklists, TB patterns. Everything needed to understand, maintain, and improve the framework itself. Decisions prefixed with `decision-`. | Permanent |
| `docs/guide/` | Framework users | How to build apps on the framework. Recipes, patterns, tutorials. Written from the user's perspective, not the implementor's. | Permanent |
| `docs/plans/` | Framework developers | What we're going to build. Checklists, design proposals, roadmap. **Deleted after implementation.** | Temporary |

**Rule:** If you learned it or decided it, put it in `internal/`. If it teaches a user how to do something, put it in `guide/`. If it's work to be done, put it in `plans/`. Plans are disposable. Knowledge is not.

**Before adding a rule to the build, a command or a tool**, read
`docs/internal/decision-build-rules.md`: the build owns what crosses a
line between two languages, a language's own tools own the rest, and
each rule goes in the file of its group (universal, language, database,
browser).

**Correctness tools are built for the framework, then given to its
users** (owner, 2026-12-25). When a tool of ours finds bugs, say in
`docs/internal/decision-correctness-tools.md` how an application gets
it, or why it does not.

## Architecture

Single-threaded event loop on TigerBeetle's IO (io_uring on Linux, kqueue on macOS). No allocations after startup. Request pipeline with prefetch/execute split:

```
http.zig → codec.zig → message.zig → state_machine.zig → storage
(parse HTTP)  (route + JSON → typed)  (types)  (prefetch + execute)  (SQLite or in-memory)
                                                     ↓
                                                render.zig
                                          (HTML page or SSE fragments)
```

With `--sidecar`, the TypeScript sidecar handles routing/handle/render
and the framework owns the prefetch+commit+WAL phases. Data plane is
shared memory (SHM) with busy-poll signalling; the Unix socket is the
control plane for the READY handshake + lifecycle detection only.
Per-slot pipeline state machine drives both transports through
`dte/server.zig`'s `commit_dispatch`:

```
1-RT (handler has native route+prefetch via the manifest):
  HTTP → server.commit_route + commit_prefetch + send combined CALL
       → slot.stage = .handle_pending → sidecar runs handle+render
       → RESULT → .execute_writes (server applies SQL+WAL) → .render
       → HTML → response

2-RT (no native route — sidecar owns route):
  HTTP → send route_prefetch CALL → slot.stage = .route_prefetch_pending
       → sidecar declares queries → .execute_route_prefetch (server runs SQL)
       → send handle_render CALL → .handle_pending
       → ... same tail as 1-RT
```

Native commit handles storage, auth, WAL. Sidecar provides HTML.

**Slot/channel pools (substep 2.4-C).** Two independent fixed-size pools
back the dispatcher:

- `pipeline_slots: []PipelineSlot` — request state machines,
  `pipeline_slots_max` of them in a slice allocated once at startup
  (a slot is about 1 KB and is written whole when it is let go; the
  message, the declarations and the handle answer, about 400 KB, are
  its `Memory`, its own for the server's life and never written whole:
  `docs/internal/decision-slot-buffers.md`). `acquire_idle_slot`
  picks the first `.idle` slot; release is implicit when
  `pipeline_reset` sets the slot back to `.idle`. A slot runs one of
  four kinds (`PipelineSlot.kind`): a request (it has a connection),
  an operation a worker's run submitted (`.submitted`: the operation
  it named or its failure operation, for the dispatch in
  `sidecar.worker_completes_op`), a cron's run
  (`cron_index`; one at a time, `cron.Schedule.running`), or a
  stream's re-render (`stream`, its connection the stream's; one at a
  time); only a request has a client to answer. A slot holds its
  operation's time (`now_us`, microseconds; handlers get it and `now`,
  its whole milliseconds), the server's clock when the slot was taken,
  or for one that may write a microsecond after the last time given to
  such a one when that is later: every CALL, handler phase and log entry of the operation uses
  it (`docs/internal/decision-operation-time.md`). A request's slot
  also holds who is asking (`identity`: the visitor and user of the
  `__Host-visit_id` cookie), resolved once per request onto its connection
  and kept across a wait for the mutation turn; every CALL carries
  both after the time, and a handle's sign-in or sign-out is set in
  the cookie after the commit; a revoke is written in its transaction
  and told to the revocations' cache and the streams after it
  (`docs/internal/decision-sessions.md`). Every slot takes, with its
  reference, its operation's random seed (`random`: the HMAC of the
  reference under the server's secret key), carried by every CALL
  after the user; the handlers' `random` draws from it by name
  (`docs/internal/decision-handler-random.md`).
  A request's slot also holds its order of dispatch (`dispatch`: the
  page and order its `Engine-Request` header states, copied from its
  connection), carried by every CALL after the seed and given to the
  handlers as `ctx.call`; none for a submitted operation, a cron's
  run and a stream's re-render (protocol 20).
- `sidecar_channels: [sidecar_count]SidecarChannel` — per-Unix-socket
  transport state, one channel per sidecar process the supervisor
  spawned. Each carries a `ready` flag (READY-handshake state),
  the `process` id that sidecar gave in READY, and the fingerprint of
  its code it gave there (`handlers_fingerprint`, protocol 14), copied
  into the failure record of each CALL it answers; a request process
  whose fingerprint differs from the one that refused a held failure
  operation releases it (`Workers.held_release`). The build's digest
  READY states (`build_digest`, protocol 15) is compared with the
  server's own and not kept. READY also states the process's role
  (protocol 16): `requests`, or `worker`, a process that runs one
  worker's run at a time and no requests. A CALL, of a request
  or of a worker, names the one process it is for in its slot header;
  a process runs no other. The server decides what happens to work
  whose process ended (`decision-worker-architecture.md`).
  Occupancy is derived by scanning `pipeline_slots` for matching
  `slot.channel` pointers — no parallel busy bitset.

**One mutation at a time.** `Server.mutation_turn` names the slot whose
mutation is between reading its rows and committing its writes. An
operation that may write is given its time and a place in
`Server.mutation_queue` before its first CALL (`Mutations.join`,
`server_mutations.zig`), and only the first in the queue takes the turn,
so mutations commit in the order of their times. Two-trip mutations
overlap on their first trips and wait for the turn in their slots; one
that reads its rows before its first CALL (one trip, a Zig handler, a
cron that writes) is a barrier: its connection waits in
`mutation_waiting` for the queue to empty, and later mutations wait
behind it. When a two-trip mutation is right behind it and two slots are
free, it is given its time and place at once and waits for the turn in a
slot (`.mutation_wait`), so that the first trip behind it can run. Reads
take no turn, and take turns with the waiting mutations for a freed slot
(`suspended_owed`, and `stream_owed` for a re-render); so do these and
the operations submitted for workers (`mutation_waiting_owed`). Without
the turn two
requests in flight overwrite each other's writes. See
`docs/internal/decision-mutation-turn.md` and
`docs/internal/decision-operation-time.md`.

**Live updates.** A read whose route has `// live` is a live page. A
GET to it by the page's engine with `Engine-Stream`, over HTTP/1.1, is a
stream: it takes a place before
any handler runs (64 in all, 4 for one visitor, `Server.live`,
`server_streams.zig`) or is refused with `retry: N`, its answer is the
page as the first event of a chunked response, and its connection stays
open (`.streaming`). The storage keeps, per table, the commit that last
wrote it (`Commits`), and each statement's read and write sets from
SQLite's authorizer; a stream keeps the tables its last render read. A
stream that read a table written since is due, and `live.zig` picks
which is rendered again: one at a time, 500 ms apart for a stream,
round robin, after submitted operations and crons. Its request, kept in the
receive buffer, runs through the pipeline again as a `.stream` slot; an
unchanged page is not sent. Streams end after about ten minutes, when
their client goes, when their visitor's session changes and when
their user is revoked, each with the terminating chunk (`.ending`, held
200 ms, then cut), and the engine opens them again. See
`docs/internal/decision-live-updates.md`.

`try_dispatch` forks by per-op kind (`switch (runtime_for_op(op))`):

- `.native` → `dispatch_native(conn)` acquires only a slot; channel
  stays null.
- `.sidecar` → `dispatch_sidecar(conn)` acquires a slot **and** a
  ready channel, stores the channel on `slot.channel`. On channel
  close (`sidecar_on_close`), slots whose `slot.channel` matches the
  closing channel get cancelled.

The build flag `-Dsidecar` is gone. `App.wire_shm_machinery` is
`true` in every binary because the manifest declares sidecar-runtime
ops (workers) everywhere. Whether a sidecar is actually paired is a
**runtime** fact: `Server.sidecar_bus_wired`, set when `main.zig`
calls `wire_sidecar` (gated on user-passed `--sidecar`). Tick-side
SHM operations short-circuit on `!sidecar_bus_wired`, so pure
`kissly start` runs without ever opening a SHM region.

**Every project compiles its own server**
(`docs/internal/decision-project-compile.md`; for users,
`docs/guide/build-dev-deploy.md`). What a running server keeps:

- Its data is one folder, `--data=<folder>`, and the names in it are the
  framework's (`src/data_folder.zig`): the database `site.db`
  (`<db>` below), its write-ahead log `<db>.wal`, SQLite's two files and
  the failure record. `kissly create --data=<folder>` makes the database,
  once; a start only opens one, and refuses a folder where the data
  would be lost. `dev` passes `--development`: any place, and a new
  database when there is none
  (`docs/internal/decision-database.md`, "A site's data"). A server
  whose files are taken away under it stops answering at its next tick
  and writes the database out of what it holds open before it exits;
  `kissly backup` and `restore` copy it and put a copy back (same
  document, "A server that lost its files" and "Backup and restore").
- One row of the server's own in the database (table `framework_log`):
  the lineage the database shares with its log, and the marker, the
  last log entry that dispatched a worker, or committed the operation
  a worker's run submitted (entry kinds 1 and 4), and whose
  transaction committed. The marker is written in worker transactions
  only. At every start the log is read against it before the server
  accepts work: a worker entry past the marker did not commit and is
  moved, with what follows it, to `<db>.wal.aside-...`; a log of
  another lineage is refused
  (`docs/internal/decision-wal-dispatch-crash.md`).
- Whose data it is (table `framework_data`, one row, `data_mark.zig`):
  development's, a site's, or one whose reset was stopped. Written while
  the database is made; `restore` and a start without `--development` make
  it a site's; `reset` deletes a development's only.
- The cutoffs of revoked sessions (table `framework_revoked`: a user,
  and the time at or before which its cookies name nobody), written in
  the transaction of the handle that revokes and recorded at the end of
  its log entry (WAL format 3); the newest 256 and a floor are cached
  in memory (`revocations.zig`). A signed-in cookie also ends 30 days
  after the stamp it carries (`docs/internal/decision-sessions.md`).
- The packed files a save has named (table `framework_packs`), and the
  random key their names are signed with (`framework_pack_key`), made
  once: with another key every name in the application's rows would be
  text, so a database with files and no key is refused
  (`docs/plans/pack.md`). The files themselves are in a bucket
  (`--pack=https://<endpoint>/<bucket>`, with `PACK_KEY_ID` and
  `PACK_SECRET` in the environment), or, with `--development` alone, in
  the folder `<db>.packs`. Only an application whose generated project
  says `uses_pack` has any of this: the build writes it when a page, a
  worker or a render uses a file. The hours whose uploads expiry has yet
  to go through are in `framework_pack_hours`; `restore` forgets them.
- The prefix
  `framework_` is reserved for the framework's tables: SQLite's
  authorizer (`authorize` in `storage.zig`, installed on every
  connection; what it refuses is `authorizer.zig`'s, which the build asks
  too) denies a handler's SQL any action on such a name, and
  ATTACH, any CREATE, ALTER or DROP, and every PRAGMA; only the framework's own
  statements (`framework_statement`) are let through. A migration has an
  authorizer of its own (`migrations.zig`); the scanner stops at SQL
  literals that name one.
- The record of its migrations, in the database
  (`framework_migrations`, and `framework_schema`, the tables as the
  last one left them). `schema.sql` makes a new database and
  `migrations/NNNN_name.sql` bring an older one to the same; the build
  proves the two agree, both are compiled in, and `start` applies what
  is missing, each in one transaction with its record, or refuses: last,
  after everything else that can refuse, with a process of the handlers
  ready (`docs/internal/decision-start-order.md`: a start that fails has
  changed no table). It
  holds a lock on the database's file: one server per database. Foreign keys are
  checked on every write, and all rows at every start
  (`docs/internal/decision-database.md`).
- The failure record, `<db>.failures` (`failure_record.zig`,
  `docs/internal/decision-failure-record.md`): a ring of fixed slots,
  the newest failures, each under the reference its page and log lines
  show. Made at its full size and, without `--failures=calls`, reserved
  on the disk at start (`fallocate`; one warning and the server runs on
  when it cannot be); sparse in development. `failures_max` in `.framework` is how many (256, at most 16,384; 0 none), read at
  each start (`project_settings.zig`); `--failures=inputs` keeps each failure's CALL and answer;
  `--failures=calls` keeps every CALL the sidecar answered too, with its
  answer, a record per CALL (both trips of a request, under its one
  reference), written when the server is done with the CALL and nothing
  failed it (`dev` passes it, and 4,096 are kept then). Every record
  says how long its CALL took, in ticks, from the CALL sent to its
  answer or the server giving up (format 4). `--development`
  (`dev` passes it; never on a server users reach) also
  makes the failure page show the record: the cause, what the handler
  threw, and the `failures` and `replay` commands. A file of another
  shape is moved aside, never deleted; a path that cannot be opened
  stops the start, a full disk does not. `kissly failures
  [--data=<folder>] [<file>] [<reference>] [--calls] [--call=<n>] [--export=<file> | --export-text=<file>]`
  reads it; `kissly replay [--call=<n>] [--data=<folder>] [<file>] [<reference>]`
  gives its CALLs to the handlers again and compares the answers, and
  `--all` does so for every record, each CALL in a process of its own
  (`decision-failure-record.md`, "Replay" and "Replay of every record").
- Shared memory is named by port: `/dev/shm/framework-<port>` and
  `framework-<port>-workers`. One pair per port; the next server on the
  port replaces it.
- The sidecars' socket, with no `--sidecar`, is in the data's folder, beside the
  database: `<data>/site.db.sock`, its owner's alone (mode 0600 from its bind,
  `open_unix_listener`). A folder whose path leaves no room for it (over 94 bytes)
  is refused at the start. The admin socket is still named by port in `/tmp`, its
  owner's alone as well.
- `start` of a TypeScript project runs and supervises the sidecar
  (`command_typescript`: `node --import tsx
  framework/node/src/bin/framework-sidecar.ts`, in the project's folder; no
  command is given to it), which is given `SHM`, `SOCK`, `FRAMEWORK_ROLE` and `FRAMEWORK_PROCESS` (the id
  the supervisor started it with, which it says in READY: protocol 22)
  in its environment (it refuses to start without the role, and a
  worker process without its id) and exits when its control socket
  closes.
  In a project with workers it also runs the worker processes, the same
  command with `FRAMEWORK_ROLE=worker` (6 by
  default, `--workers`, 1 to 16; 2 under `dev`). `kissly dev` starts
  the server so too. Only a process's parent kills it with no risk of
  a reused pid: the server pairs a process only if it started it, the
  kernel puts the connection's peer in that process's group, and the
  peer is that process itself, the server's child (contract clause P9:
  otherwise the server stops, `Server.stop`), asks a kill by its id
  alone, and the supervisor signals only the group of a child it has
  not reaped, killing the group before each reap. A request slot or a
  worker's entry whose process closed or whose kill was asked is held
  until that child is reaped (`ShmBus.process_gone`,
  `WorkerDispatch.end_lost`, both freed by `supervised_reaped`), and
  every close asks the kill; a server that supervises nothing
  quarantines such a request slot, and stops when none is left
  (`docs/internal/decision-sidecar-fault-model.md`, "Killing a sidecar:
  only its parent signals it"). A server started with `--sidecar`
  kills nothing and pairs no worker process. A
  process that exits before it paired, unasked, is started again after
  a backoff that doubles up to 5 s. The admin socket's
  `sidecars-restart` (`dev`'s reload of a handler) has the server give
  up on every connection and the supervisor replace every process
  (`Server.Processes.sidecars_restart`, `Supervisor.restart`). A stop
  may give answers, never safety: at SIGTERM the server takes no new
  caller and answers what it holds, for at most 5 s (`stop_wait.zig`,
  `stop_check` in main.zig, `docs/internal/decision-stop.md`), writing
  nothing a crash would not; at its end, at a second signal or at
  SIGINT it kills the groups it started (`Supervisor.shutdown`) and
  dies by the signal. A kill at any moment is an ordinary crash.

Why one pipeline serves both runtimes, and where that leaves
TigerBeetle's shape: `docs/internal/decision-runtime-topology.md`.

### What each file is for

`docs/internal/files.md` has a row for each source file. Search it for a
file's name before you open or change that file:
`grep -n server.zig docs/internal/files.md`. A new file gets its row there
in the commit that adds it.

## Conventions

Follow TigerBeetle style. Reference repo: `/home/walker/Documents/personal/tigerbeetle`

- **Assertions over error handling** — use `assert` for invariants, not `if/else` error paths
- **No allocations in hot paths** — all buffers are fixed-size, allocated at init
- **GPA for init, page_allocator only for thread-safe contexts** — `page_allocator` wastes 4KB per small alloc (`dupeZ` on "node" = full page). Use `GeneralPurposeAllocator` for all init-time allocations (Server, Tracer, Supervisor, wire_sidecar). `page_allocator` is only correct when thread safety is required and alloc sizes are page-aligned. One GPA in `main.zig`, passed to everything that allocates at startup
- **No `std.fmt` in hot paths** — use hand-rolled formatters (see `format_u32`, `crc32_hex`)
- **IO callbacks only update state** — they never call into the application; the server tick drives transitions
- **PRNG-driven fuzz tests** — use `splitmix64`, not `std.testing.fuzz`; deterministic seeds for reproducibility
- **Sim tests exercise the full stack** — `sim.zig` uses `SimIO` to inject faults (partial sends, disconnects) through the real connection/server code
- **`comptime` over runtime** — prefer compile-time computation where possible
- **Flat module structure** — no subdirectories, each `.zig` file is a self-contained module

## Assertion Anatomy (TigerBeetle Style)

Three primitives:
- **`assert()`** — programming invariant; if this fails, our code has a bug
- **`@panic(msg)`** — unrecoverable corruption; crash immediately (checksum failures, data corruption)
- **`unreachable`** — code path the type system or control flow guarantees is dead (exhaustive switches, infallible syscalls)

`maybe()` is the dual of `assert`: documents that a condition is non-deterministic (sometimes true, sometimes false) and that's fine. Pure documentation, compiles to a tautology.

### Assertion Placement — Validate at the Boundary, Trust Inside

Three layers, each with a different trust model:

1. **Boundary (public entry)** — assert/validate all inputs. This is the gate. `execute()` asserts `key.len > 0`, `value.len <= value_max`, `prefetched.slot < capacity`.
2. **Inner (private)** — trust the boundary. Only assert **stored data integrity** from a different code path (pair assertions that catch corruption). `execute_get` asserts `entry.key_len > 0` because that checks data written by `execute_put`, not the input it just received.
3. **IO layer** — pure mechanics. No input validation. Trusts the caller owns the fd/buffer. Asserts only completion lifecycle (`operation == .none` before submit).

**Never re-check what the caller or callee just proved.** If `encode_response` asserts `buf.len >= send_buf_max`, the caller doesn't re-assert `send_len <= send_buf.len`. If `execute()` proved `value.len > 0`, `execute_put` doesn't re-assert `entry.value_len > 0` after writing it.

**Pair assertions are the exception** — they check the same property from a *different data path*. `on_accept` asserts `fd > 0` (where fds are born), `close_dead` asserts `fd > 0` (where fds die). `execute_put` writes entries, `execute_get` asserts they're valid. These catch corruption that flows between code paths.

### Practices

- **2+ assertions per function** on average
- **Split compound assertions** — `assert(a); assert(b);` not `assert(a and b);`
- **Assert both positive and negative space** — what should hold AND what shouldn't
- **Single-line implication assertions** — `if (a) assert(b);`
- **Pair assertions** — enforce the same property from two different code paths
- **`comptime { assert(...) }` blocks** for config/constant validation
- **`defer self.invariants()`** in tick loops to cross-check structural invariants after every tick
- **IO callbacks assert expected state** before updating it

### Cost discipline (TB pattern, formalized 2026-05-05)

Assertions divide into two cost classes. Production performance hangs on respecting the split.

**Cheap, unconditional asserts** — scalar comparisons, struct-field reads, enum equality. These run in every build mode. TB's `vsr/replica.zig` (12K lines, 1586 asserts, 1M+ tx/s) is entirely this shape:

```zig
assert(header.command == .prepare);
assert(header.op <= self.op_prepare_max());
assert(self.view > self.log_view);
```

Kissly's hot-path asserts must follow the same pattern. **No `std.mem.eql`, `std.mem.indexOf`, `list.contains`, or function calls inside an unconditional `assert()`.** If the check needs O(N) work, it's not cheap-by-construction.

**Expensive paranoia, gated by `constants.verify`** — invariants that walk state, copy bytes, or call non-trivial functions. These run only when explicitly enabled:

```zig
if (constants.verify) assert(!list.contains(node));
if (constants.verify) pipeline.verify();
defer if (constants.verify) self.invariants();
```

`constants.verify` is build-time:
- Default OFF in ReleaseSafe, ReleaseFast.
- Default ON in Debug.
- `-Dconfig_verify=true` opts in for fuzz, sim, integration tests.

This is the discipline that lets TB ship ReleaseSafe in production at 1M+ tx/s. Cheap asserts catch programming bugs; expensive paranoia catches structural corruption only when CI is paying for it. Earlier kissly tied `verify` to `std.debug.runtime_safety`, which made ReleaseSafe pay 73% throughput cost vs ReleaseFast — that was a port-discipline gap, not a TB pattern.

**`defer self.invariants()` belongs gated.** Even if the body looks cheap, the defer call site doesn't free in optimized builds without effort. TB's `replica.zig` has *one* such site in the entire 12K-line file. If your file has more than a few, audit each — either the body is invariant-shaped (then gate it, since walks must be conditional) or it's defensive-code-shaped (then the asserts inside should move to the actual mutation point, not a centralized walker).

**Per-request budget.** A handler that fires 50 asserts per request at 20K rps evaluates 1M conditions per second. At 5ns per assert, that's 5% of CPU just on asserts. Audit hot paths: if the same invariant is checked at the boundary, by the type system, and again later in the call chain, drop the redundant ones.

## Logging (TigerBeetle Style)

Use `std.log.scoped(.module_name)` per file. Log at **boundaries** (init, shutdown, state transitions, errors), never in hot paths. If a hot path needs visibility, batch and aggregate — log the count after the loop.

Format: `"{}: context: message"` — prefix with an identifier, then function name, then human-readable detail. Free-form strings, not structured key=value.

Levels: ~70% debug (invisible by default), ~20% warn (recoverable operational issues), ~5% info (state transitions), ~5% err (unrecoverable). Compiled at `.debug` so nothing is stripped; filtered at runtime via `log_level_runtime` + custom `logFn` in `main.zig` (TB pattern). `--log=warn|info|debug|trace` picks the level, each with what the one before logs; `trace` adds a line per request.

**Assertions and logs never overlap.** If something is wrong enough to assert, crash — don't log. If it's expected-but-noteworthy, log — don't assert.

**Marks** (`marks.wrap_log`) link production code paths to tests. `log.mark.warn("message", ...)` records a hit; tests call `marks.check("message")` then `mark.expect_hit()`. Compiled away in non-test builds. See Marks section below.

### Scopes

| File | Scope | Notes |
|------|-------|-------|
| `main.zig` | `.main` | Startup, shutdown, signal handling |
| `server.zig` | `.server` | Accept/close/timeout lifecycle |
| `connection.zig` | `.connection` | State transitions, errors |
| `io.zig` | `.io` | Listener bind, IO errors |
| `tracer.zig` | `.tracer` | Gauges, counters, timing metrics, per-request trace logs |
| `state_machine.zig` | `.state_machine` | Storage fault marks |
| `storage.zig` | `.storage` | SQLite init/errors |
| `http.zig` | — | No logging (pure parser, no side effects) |
| `message.zig` | — | No logging (types only) |
| `marks.zig` | — | No logging (test infrastructure) |
| `sim.zig` | — | No logging (test infrastructure, log_level set to .err) |

### Where to log

**`main.zig`** — `log.info` / `log.err`:
- At a start: the data folder and what is kept of failures (info), everything about our own parts (debug). `listening on ...` is no log line: it is printed at every `--log` (`listening_say`), as a deployment waits for it
- The log level, when it is not the default (startup)

**`server.zig`** — `log.debug` / `log.info`:
- `maybe_accept`: new connection accepted (debug)
- `close_dead`: connection closed with fd (debug)
- `timeout_idle`: connection timed out (mark.debug)
- `log_metrics`: pushes connection pool gauges into tracer, calls `tracer.emit()`

**`tracer.zig`** — `log.debug` / `log.info`:
- `emit`: gauges, counters, per-span per-operation timing (info)
- `trace_log`: per-request prefetch/execute/total duration, status, fd (debug, guarded by `log_trace`)

**`connection.zig`** — `log.debug` / `log.warn`:
- `on_accept`: connection fd assigned (debug)
- `recv_callback`: peer closed / recv error (mark.debug)
- `send_callback`: send error (mark.debug)
- `try_parse_request`: invalid HTTP → closing (mark.warn)
- `try_parse_request`: unmapped request → closing (mark.warn)

**`io.zig`** — `log.info`:
- `open_listener`: bound to address (debug)

**`state_machine.zig`** — marks only (test infrastructure):
- `MemoryStorage.fault`: busy/err fault injected (mark.debug)

### Never log (hot paths)

These run every tick or every byte boundary — no logging:
- `tick`, `flush_outbox`, `continue_receives`, `update_activity`
- `process_inbox` (delegates trace logging to tracer, guarded by `log_trace` bool)
- `submit_recv`, `submit_send`, `continue_recv`
- `try_parse_request` (except the error/closing branches)
- `invariants` (both server and connection)
- `recv_callback` / `send_callback` (except error branches)
- All `http.zig` functions (pure parsing)

## Marks (Coverage Marks)

`marks.zig` follows TigerBeetle's `src/testing/marks.zig`. Every file wraps its logger:

```zig
const marks = @import("marks.zig");
const log = marks.wrap_log(std.log.scoped(.module_name));
```

This gives two calling conventions:
- **`log.warn(...)`** — plain log, no mark tracking
- **`log.mark.warn(...)`** — records a hit when a mark is active, then logs normally

In non-test builds, `log.mark` aliases the base logger directly — zero overhead.

### When to use `log.mark.*`

Use `log.mark.*` for **testable decision boundaries** — code paths the sim fuzzer exercises. These are error/edge-case branches where a test should prove the path fires:

| File | Log site | Mark substring |
|------|----------|----------------|
| `connection.zig` | `recv_callback` peer closed | `"recv: peer closed"` |
| `connection.zig` | `send_callback` error | `"send: error"` |
| `connection.zig` | `try_parse_request` invalid HTTP | `"invalid HTTP"` |
| `server.zig` | `process_inbox` unmapped request | `"unmapped request"` |
| `app.zig` | prefetch fault injection busy | `"storage: busy fault injected"` |

### When NOT to use `log.mark.*`

Keep plain `log.*` for one-time events that aren't testable decision boundaries:
- Startup/shutdown messages (`main.zig`)
- Listener bound (`io.zig`)
- Connection accepted/closed (happy path in `server.zig`)

### Test side

```zig
const marks = @import("marks.zig");

// Activate a mark, run the code, assert it fired.
const mark = marks.check("recv: peer closed");
// ... trigger the code path ...
try mark.expect_hit();

// Or assert a path was NOT taken.
const mark2 = marks.check("something");
// ... run code that should NOT hit this path ...
try mark2.expect_not_hit();
```

Rules:
- Only one mark active at a time (`check` asserts no mark is already active)
- Always call `expect_hit()` or `expect_not_hit()` — they reset the global state
- Match is substring: `check("recv: peer closed")` matches `"recv: peer closed or error fd=5 result=-1"`
