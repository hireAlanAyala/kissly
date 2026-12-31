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

The owner's recipe (2026-12-30), for every new essay on the site. Where the files live and which essays there are: `site/docs/STRUCTURE.md`, "Essays".

We are not trying to convince anyone. We are looking for the person who already thinks like us, and we want to set off a part of their mind they hadn't noticed yet.

1. **Name the one idea.** The title is a claim.
2. **Brainstorm the points together.** Use what the owner has said before and what he says now, in his words.
3. **Write one raw draft in a single go.** Take the points we missed, then set it aside.
4. **Write down the points that hit.** One line each, in the order they land.
5. **Cut the rest.** If a point explains more than it hits, it goes.
6. **Connect them gently.** One short paragraph for each point, and no headings.
7. **Say it with authority.** State it and move on.
8. **Admit our own cost once.** One sentence.
9. **End on the line they'll repeat.** Then stop.

Two things we never do (owner, 2026-12-31):

- **Never write in a cryptic or technical way.** Use words anyone would say out loud. If a line sounds clever but has to be worked out, say it plainly.
- **Never leave the reader to arrive at their own conclusion.** Say what each point means for them, in the same paragraph. Don't hint, and don't put two facts side by side and hope.

Leave out examples, code, named tools, Kissly and proof.

Before it goes out, read only the first line of each paragraph. It should still make the argument, and every line should be true.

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
./zig/zig build test-client  # the browser engine: its arrival model, then headless Chromium, then headless Firefox, then built pages in parse5
./zig/zig build test-rust    # the Rust SDK on the pinned toolchain: cargo fmt --check, clippy -D warnings, cargo test,
                             # cargo doc -D warnings (offline, locked); refuses another rustc.
                             # Once: (cd packages/rust && rustup toolchain install)
node packages/client/test/browser_test.js --browser=webkit  # the same checks in WebKitGTK (MiniBrowser under a headless sway; not a gate)
node packages/client/test/deployment_measure.js  # a live page through caddy, and seven tabs: measured, not a gate
node packages/client/test/model_test.js 12345 3000  # the arrival model from a seed, 3000 runs
node packages/client/test/pages_test.js zig-out/bin/fuzz 12345  # the pages test from a seed (after zig build)
./zig/zig build check -Dproject=examples/ecommerce-ts/framework/project.generated.zig  # the server for another project
./zig/zig build test         # simulation tests (27 full-stack scenarios + PRNG fuzz, seeded)
./zig/zig build fuzz -- state_machine              # random seed
./zig/zig build fuzz -- state_machine 12345        # specific seed
./zig/zig build fuzz -- --events-max=1000 state_machine  # with options
./zig/zig build fuzz -- smoke                      # all fuzzers in both fuzz binaries, small event counts
#
# scan — validate handler annotations against the database schema
./zig/zig build scan -- examples/ecommerce-ts/src/  # validate annotations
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
# -Dtest-project-part=2/3: one part, as each of CI's three machines).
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

### Sidecar files

| File | Role |
|---|---|
| `src/annotation_scanner.zig` | Scans annotations (`[route]`, `[prefetch]`, `[handle]`, `[render]`, `[worker]`, `[cron]`), reads the function under each annotation once (`file_scan`, `annotation_binding.zig`), checks each operation's phases (a request: route, prefetch, handle, render; a worker: `[worker]` alone, with its `// timeout` and `// failed .operation`; an operation a worker submits and that has no route: prefetch and handle; a cron: `[cron]`, prefetch and handle: `phases_check`; a cron's file and language, `cron_check`), validates status exhaustiveness + SQL read/write, reads a worker's `// timeout`, a cron's `// every` and a route's `// live` (`live_check`: a GET match and a render); that a GET only reads is `annotation_get_writes.zig`'s |
| `src/dte/sidecar_dispatch.zig` | Wire-format helpers — `HandleRenderType(body_max)` (`build_args`, `build_frame`, given an `Args`), `build_route_prefetch_frame`, `build_submitted_prefetch_frame`: each writes its CALL where it is sent, in the slot's request area of the shared memory. State machine moved to `dte/server.zig` (`PipelineSlot.sidecar` + `commit_dispatch`) in substep 2.3b. |
| `src/dte/protocol.zig` | Self-describing binary row format, frame IO, type tags, the operation's context that begins a CALL's args (its time, visitor, user, random seed and order of dispatch: `operation_context_size`, 92 bytes, protocol 20), READY (version, registry checksum, process (the id its supervisor started it with, protocol 22), the handlers' fingerprint, the build's digest and the role: `ready_frame_size`, 48 bytes, protocol 16), the session byte of a handle answer (`SessionByte`: none, sign in, sign out, revoke, revoke and sign in), the items a render's list ends the handle answer with (`ItemKind`: html, js, signals, protocol 19; append, prepend, before, after, remove, protocol 23; `items_max`, 16; `selector_max`, 256), and the limits a sidecar's answers are held to (`docs/plans/limits.md`) |
| `packages/ts/src/codegen.ts` | Reads manifest, generates handler dispatch + workerFunctions: the `phases` table imports exactly the function under each annotation, with exactly the phases of the operation's kind (`phasesRequired`, a skipped handle `handle: null`), the `statuses` of each operation's handle, every operation-keyed table with no prototype |
| `packages/ts/src/sidecar.ts` | SHM sidecar runtime for requests — the transport (SHM client, READY with role `requests`, polling), worker proxy; answers each CALL with `dispatch.ts` |
| `packages/ts/src/shm_client.ts`, `packages/ts/native/shm.c` | The request loop (`ShmClient.poll`: take a CALL, run its handler, finish it, with nothing at once when the handler throws; at most one CALL a slot in a poll) and JavaScript's way to the core: the addon's calls, one of the core each, by ticket, for both roles (`take`, `finish`, `stopped`, `query`, `reply`, `collected`, `waitMs`). An open compares the protocol, the frame size and the version of those calls (`nativeAbout`); `test/shm_poll_test.ts`, `test/worker_slot_test.ts` |
| `packages/ts/src/worker_host.ts` | A worker process (`FRAMEWORK_ROLE=worker`): opens the workers' region, READY with role `worker`, runs one worker's run at a time with its `ctx.signal`, finishes it with the operation the run named, its failure with its class (protocol 26), or with nothing for a run the server stopped (`cancel = g`); a run that failed, of any class, costs the process nothing and it takes the next run; after a run the server stopped it runs nothing more and exits once the server has taken its slot back, so the next run starts in a fresh process. It reaches the region only through `worker_slot.ts`: a run is taken, queried, finished and collected by its ticket, each one call of the core (`src/sidecar_core.zig`), which also says how long to wait between looks (`waitMs`) |
| `packages/ts/src/action.ts` | `action.<name>(id, data)`: the one action a worker's run names, checked against the build's table and `worker_result_max`, recorded and submitted when the function returns (`runWorker`, `RunScope`) |
| `packages/ts/src/packs.ts` | `ctx.packs` of a handle: the names the server vouched for read from the CALL (`packNamesRead`), and the frozen object of the data's top-level fields that equal one (`packsOf`): `{ name, size, kind, public }`, read from the name; `test/packs_test.ts` |
| `packages/ts/src/pack.ts` | A worker's `unpack(name, {})` and `pack(bytes, { type, public })`: an address asked of the server over the run's QUERY (`RunFiles`, `action.ts`), then the bytes sent to the store or fetched from it, at most three tries; the name given only once the store has the file; `test/worker_host_test.ts` |
| `packages/ts/src/dispatch.ts` | The function that turns a CALL into a RESULT (`sidecarDispatch`): 1-RT/2-RT, route, prefetch, handle, render, a submitted operation's prefetch (`submitted_prefetch`), under the run-time guard. A handle that returns no status fails (`statusRead`, `answer.ts`), and one whose status is not in the `statuses` table has its status sent alone, with no render, for the server to refuse. The live sidecar and replay both answer with it; a failure goes to the report each gives. Loads the generated module (`generatedLoad`: not found, a handler file gone, a function no longer exported) and checks the whole registry once (`registryCheck`) |
| `packages/ts/src/failure.ts` | A failure's class (protocol 26: threw, assertion, limit, call_unreadable), the first byte of a failure's data, then its place and its text with their sizes (protocol 28): `limitError` and `unreadableError` mark the SDK's own errors where it throws them, `assert` (assert.ts) marks its own (`assertionError`); anything else a phase or a run throws is `threw` (`failureClassOf`); `failureDataWrite` writes them, the text cut on a character, the place to its end. A failure of any class costs the process nothing |
| `packages/ts/src/fingerprint.ts` | The handlers' fingerprint the sidecar and replay state in READY: SHA-256 (first 16 bytes) of the registry and the project files its relative imports reach, the lockfiles and the SDK's own source, framed and sorted; bounded (`fingerprint_files_max`, `fingerprint_bytes_max`); `test/fingerprint_test.ts` |
| `packages/ts/src/load_failure.ts` | Why the handlers did not load, in the build's words: the developer's file and line for a syntax error, an import that finds nothing, a throw at load (`loadFailureText`); left with the server, which says it once (`startFailureSay`); `test/load_failure_test.ts` |
| `packages/ts/src/replay.ts` | Replay's side in node: a CALL frame read, the READY, the loop that answers frames from a pipe (`[len: u32 LE][frame]`, answers on `FRAMEWORK_REPLAY_FD`), a failure's whole stack printed |
| `packages/ts/src/bin/framework-sidecar.ts` | Sidecar entry point — started by the project's server, as `node --import tsx framework/node/src/bin/framework-sidecar.ts <shm> <socket>`: the process the server started, nothing around it (contract clause P9) |
| `packages/ts/src/bin/framework-replay.ts` | Replay's entry: installs the guard, loads the project's handlers, answers the CALLs the server's `replay` sends. Run by `node --import tsx`, so `NODE_OPTIONS` reaches it |
| `packages/ts/src/worker_run.ts` | A worker run for `check` and not for a server: commands as lines of JSON on standard input, answers on `FRAMEWORK_WORKER_RUN_FD`; the worker run with the server's own scope (`runWorker`), its queries asked of `check`, files refused; given its `// timeout` on the run's clock, which jumps to its next timer while the worker only waits (`idleNow`, `Jumps`: asked twice of the stand-in that nothing is on its way), then `ctx.signal` and the machine's clock; after its end, says when nothing more of the run is on its way (`settled`); `test/worker_run_test.ts` |
| `packages/ts/src/worker_clock.ts` | The clock of a worker run under `check`: `Date`, `performance.now`, `process.hrtime` and every timer (`setTimeout`, `setInterval`, `node:timers`, `node:timers/promises`, `scheduler.wait`, `AbortSignal.timeout`) on one clock that moves only when a timer fires; a timer fires at its real time at the latest, or at once when told (`clockJump`) |
| `packages/ts/src/bin/framework-worker-run.ts` | Its entry: loads the project's handlers and answers the stand-in's commands. Started by `check` in the held process |
| `packages/ts/src/prefetch_capture.ts` | What a `prefetch` declares, learned by running it (two round trips): queries matched to their names by identity; promises and anything that is not a query refused |
| `packages/ts/src/synchronous.ts` | route, prefetch, handle and render are synchronous: the checks the sidecar makes at load (`async`) and at the call (a returned promise) |
| `packages/ts/src/ambient.ts` | What a phase is not given: wrappers (`Proxy`) over the clock, randomness (`Math`, Web Crypto, `node:crypto`), `fetch` and the timers, installed before the handler modules load (`ambientInstall`), that throw in the build's words while a phase runs (`phaseRun`), from a helper or a reference taken at load too, and even when the handler catches it; sets the process to UTC; `docs/internal/decision-handler-determinism.md` |
| `packages/ts/src/locale.ts` | The locale a handler sees, `en-US` on every machine: `localeInstall`, called by `ambientInstall`, wraps each function of JavaScript's that falls back to the machine's (`Intl`'s constructors, the `toLocale...` methods, `localeCompare`, `navigator.language`); a locale the code names is kept; `test/locale_test.ts` runs each form in a process whose environment is Turkish |
| `packages/ts/src/assert.ts` | `assert(condition: boolean)`, with no message: a failure names its line, and fails its phase (`phaseFail`, `ambient.ts`) or its worker's run (`runFail`, `action.ts`) even when caught; marked class `assertion` (`failure.ts`); `test/assert_test.ts` |
| `packages/ts/src/rows.ts` | What a handler and a worker read rows from: a row, and `ctx.prefetched`, throw for a name they do not have (their prototype is a Proxy, which the language asks only for that); `test/rows_test.ts` |
| `packages/ts/src/serde.ts` | TS binary row reader and the one parameter and text writer (`writeParams`, `writeText16`) |
| `packages/ts/src/random.ts` | The handlers' `random` (`id`, `int`, `bytes` by name, `node:crypto` HMAC): the derivation of `handler_random.zig`, one object given each CALL's seed; passes `packages/vectors/random_vectors.json` (`test/random_test.ts`) |
| `packages/ts/src/items.ts` | What a render writes on: `page` (`pageMake`, `pageSeal`), whose `html(markup)`, `html(markup, { append | prepend | before | after: selector })`, `remove(selector)`, `run(code, values)` and `sig(values)` each push one piece onto one ordered list, sealed when the render returns (a later call throws, an empty page fails); each piece checked at its call as the server will check it: markup with no control character but tab, line feed and carriage return; js and signals as one line of JSON, `<`, U+2028, U+2029 and DEL escaped, at most `json_depth_max` deep, no lone surrogate; at most `items_max` pieces and `page_max` bytes of markup, the call that passes one throwing; a whole document the only markup of its page, never placed; a selector a string of 1 to `selector_max` bytes with no control character. `test/items_test.ts` |
| `packages/ts/src/answer.ts` | Encodes what the sidecar answers (route result, declarations, handle answer with its items) and reads the context (time, visitor, user, seed, order of dispatch) and rows of a CALL; asserts the limits the calls checked, refuses a page or answer that does not fit. Limits from the generated vectors |
| `examples/ecommerce-ts/src/*.ts` | Developer's annotated handler functions |

### Browser engine (`packages/client/`)

Plain JavaScript a browser runs as written; no npm dependency, no
bundler. Its design: `docs/plans/client-travel.md` and
`client-light-state.md`. The build (step 2 of that plan) generates a
project's table and embeds the single file; until then the tests use
the stand-in's.

| File | Role |
|---|---|
| `packages/client/src/engine.js` | The engine: signals and `{{ }}` from the build's markers and compiled functions (the table's shape at its top), handlers, `action.<name>(id, data)` with `Engine-Request` and `Engine-Build`, NotConfirmed, live streams (instances, reopening, the back/forward cache), the failure notice's place, and each answer applied in one step as `arrival.js` decides |
| `packages/client/src/arrival.js` | The arrival rules as one pure function (`arrive`, with `opened` and `closed`): rule 1 (a replaced or closed instance's events ignored), rule 2 (what a stream drew, nothing else touches), rule 3 (an older read's answer ignored, by operation), rule 4, the order within an answer, the check of each top-level element, the sum-skip, another build |
| `packages/client/src/wire.js` | Server-sent events (bounded by `eventSizeMax`), the `answer` event's lines, the document's answer script |
| `packages/client/src/pack.js` | A page's `pack(file, options)`: the files in a call's data sent before it (the pass, the PUT, "done"), and their names put in their place; a file that cannot be sent rejects the call, which was never sent (`PackFailed`, told as `NotConfirmed` with `nothingChanged`) |
| `packages/client/src/repaint.js` | `kissly dev` draws the open pages again after each save: the question one tab holds for the whole browser (Web Locks, BroadcastChannel), one GET of the page's own address and never anything else, the document put in place as a live update is (`documentDraw`), the stylesheets of `<head>` (the old one stays until the new has loaded), and when a page is loaded again instead or says that it is out of date; what was typed matched with its own field in the new document, or nothing drawn (`keep`, `sameOf`); where a piece of the page's code is written, asked for when it has something to say (`placeSaid`). In development's engine file only (`client_engine.zig`, `bundle.js`) |
| `packages/client/src/vendor/morph.js` | Datastar 1.0.5's morph, copied (licence: `LICENSE.txt` beside it) |
| `packages/client/bundle.js` | The engine and a project's table as one classic script, deterministic; prints its size raw and gzipped |
| `packages/client/test/model_test.js` | `arrive` against a model with random interleavings from a seed (`[seed] [runs]`) |
| `packages/client/test/browser_test.js` | The engine in a headless browser (`--browser=chromium`, the default, `firefox` or `webkit`; no npm), against `test/stand_in/` (the server's answers of sections 3, 5 and 6 in node, its pages and table); fails where the browser asked for is not found. Where the browsers differ in what the design names (`differs`: resends of a request with no reply, the back/forward cache with a stream open), each one's behaviour is checked |
| `packages/client/test/socket.js` | The launchers' connection to a browser: a WebSocket of its own (Node 22's masks every frame after the 4,096th with zeros, at which Firefox hangs up) and its commands, each of which ends: after one that is not answered in 30 s, or a connection that is gone, every other fails at once and says so. `socket_test.js` tests it with no browser |
| `packages/client/test/chromium.js`, `firefox.js`, `webkit.js` | The launchers, one small interface (`js`, `navigate`, `back`, `type`, `preload`, `logs`, `newPage`, `close`): Chromium over the DevTools protocol, Firefox over WebDriver BiDi, WebKitGTK's MiniBrowser over its inspector's socket under a headless sway of its own. Each in a new profile, stopped and removed at `close`. A browser that does not say where it listens within 60 s (`CLIENT_BROWSER_START_MS`) is stopped and started again, 3 times in all; the failure names the binary and gives each attempt's stderr. Chrome is looked for before Chromium |
| `packages/client/test/deployment_measure.js` | A person's measurement, not a gate: a live page through caddy (defaults, `flush_interval`, `encode gzip`, `response_buffers`, HTTP/2 with its own certificate), the time from the server's write to the engine's apply; seven tabs of one profile on one live page. Findings: `docs/plans/client-travel.md`, "Open" 5 and 6 |
| `packages/client/test/dev_repaint_page.js` | The repaint against a real `dev`: it saves a project's files and looks at the page (`src/project_tests_dev_repaint.zig` runs it); prints the time from the save to the screen |
| `packages/client/test/pages_test.js` | The pages the client's build accepts, read by parse5 (a pinned devDependency, this test's alone): `src/client_page_fuzz.zig` (fuzzer `client_page`) writes pages as bytes, cut into literals among regular expressions, and writes out each the build accepted; the test fills every server value with one that would be an attribute in a tag and fails when an element carries it, when it is a script's text, when the tree holds a marker the build did not write, or when a marker the build wrote is text (`<fuzz> [seed]`) |

### The Rust SDK (`packages/rust/sdk/`)

The crate a Rust project's handlers are compiled with: `kissly`, version
0.0.0, not published (the CLI is to carry it into each project), edition
2024, std only, no dependency. What is here is the Rust adapter's first
five pieces: the constants, the primitives, their vectors; JSON, read
and written by the server's rules for each place it goes; the data of
the wire: values, rows, every CALL decoded, every answer encoded, routes,
items and `html!`, each limit a developer's call can pass refused at that
call; what a developer writes against: a typed context per phase, the
three `db` types, `Routed`, `Outcome`, `Submitted`, `Worker<D>`,
`Action<D>`, `Named`, a phase's `Draws`, the prelude, and the SDK's half
of the glue the build writes (`__sdk_glue`); and the loop that runs
the phases (R4b): a request process's CALLs answered from frames in
memory (`Process`: the capture and its check, the one-trip check, handle
and render, through the table the build writes, `Table`), a worker's
runs (`WorkerProcess`, its queries through `Turns`), replay's loop, each
phase inside the failure boundary. The transport that hands them frames
is R6.

Owed by the PRs after R4b, each where it lands:

- R5: the rest of the table's start checks (4.7, check 4: the registry,
  a worker's actions, the self-tests and the overflow probes) beside
  `table_check`'s (each entry's function hands over the action the table
  names, of its kind); the worker table's `registry` and each worker's
  actions from the build.
- R6: `Turns` over a worker slot (rule H's turns), and the request loop
  that hands `Process::answer` each CALL taken from a slot.
- R8b: `main` opens the descriptor `FRAMEWORK_REPLAY_FD` names and calls
  `replay` with standard input, its READY naming `process: 1` as
  `replay.ts`'s does (`replay` asserts the role, not the number); the
  build writes the tables' `assertions` (every `assert!` outside
  `#[cfg(test)]`, by the file as rustc names it in a panic's place) and
  the request table's `dependencies`. The worker table has no
  `dependencies`: the workers crate has none of pass 1's lints, so its
  boundary probes the hook after every run (`Boundary::worker`).
- R8b, considered and not done in R4b: a panic of a payload other than
  `Refused` placed in the SDK's own source (an SDK `assert!` or
  `expect` in a phase) is the SDK not vouching for itself, which 4.9
  says aborts, where R4b classes it `threw`. A panic's place names a
  file only as rustc was given it, and the SDK's `src/db.rs` and a
  project's `src/db.rs` read the same when both are workspace members,
  so the SDK cannot tell its own files from `file!()`. Once the build
  fixes how the SDK is compiled (its path known to the generated
  table), the boundary can abort on them.
- R12: the one log line when a one-trip CALL falls back to two (the
  loop keeps no state between CALLs, so it says nothing yet).
- R7b/R8b: a request action on a GET route is refused writes,
  dispatches and session changes by the server (`get_refusal`,
  `sidecar_answer.zig`) and by TypeScript's build (`get_writes`), but
  the glue's `request` is not told the method, so its handle still gets
  a `WriteDb` and may return an `Outcome`. Either the scanner refuses it
  as `get_writes` does, or the emitter hands a `// match GET` action to
  an entry of its own whose handle has no `db` and returns `S`, as
  `live` does.
- R7a/R8a: pass 1 refuses a project crate of an edition below 2021, or
  compiles it with `-F non_fmt_panics`: in edition 2018 `panic!(value)`
  with one non-literal argument panics with that value as its payload,
  a typed payload the lint list's `panic_any` rule does not see.
- A gap, named: the record and `armed` are the boundary's thread's. A
  request process is one thread by contract (4.10), and the project's
  crate cannot spawn one, but a listed dependency can: a panic on a
  thread it spawns during a phase is that thread's, not the phase's,
  and the phase sees it only as the dependency reports it. Making the
  record process-wide would class it; left until a dependency needs
  threads.
- R8a: `disallowed-methods` lists `String::leak` and `Vec::leak` beside
  `Box::leak`: a `&'static str` of SQL can be leaked from a `String`
  (`db.rs`), and only the build's literal rule and this list keep SQL
  the build's.
- The TypeScript SDK owes piece 8.3's two rules of a phase's draws (a
  name once, `DRAWS_MAX`), which `Draws` holds: its `random` keeps no
  state.
- `ctx.call` says which call of which page started the action (the
  owner, 2026-12-27; it was `ctx.dispatch`), beside
  `db.dispatch(worker::name, ..)`, a worker to run. (The workspace of
three crates that `docs/plans/multi-language-adapters.md`'s phase 5
names is not the shape taken: the adapter is this one crate.)

| File | Role |
|---|---|
| `packages/rust/rust-toolchain.toml` | The one toolchain (1.97.0, clippy and rustfmt), read by rustup in the crate; `test_rust.sh` refuses any other rustc and CI installs exactly it |
| `packages/rust/sdk/Cargo.toml`, `Cargo.lock`, `clippy.toml` | The crate; its lockfile, which names the crate alone (builds offline, `--locked`); clippy's `too_many_lines` at tidy's 70 |
| `packages/rust/sdk/src/lib.rs` | The root: `deny(unsafe_code)` (lifted only in the files tidy's `rust_unsafe_files` names, none yet), `undocumented_unsafe_blocks`, `too_many_lines`; `protocol_generated` under `rustfmt::skip`; `compile_error!` under `cfg(panic = "abort")` (the boundary needs unwinding: an aborting build would end at the start probe) |
| `packages/rust/sdk/src/protocol_generated.rs` | Written by `src/dte/rust_constants.zig`, never by hand: the tags (`TypeTag`, `CallTag`, `ResultFlag`, `FailureClass`, `QueryMode`, `WorkerEnded`, `ProcessRole`, `ItemKind`, `RandomKind`, each with `ALL`, `from_value`, `name`), the constants of `primitives.json` (`PROTOCOL_VERSION`, `FRAME_MAX`, ...), the randomness' limits and label, the region's header and rule H's slot header (`region_header`, `handoff`: each word's `Field`) |
| `packages/rust/sdk/src/crc.rs` | CRC-32 ISO-HDLC, its table computed by a `const fn` and checked at compile time against the catalogue's check value; `frame` is the shared memory's (the length, u32 LE, then the bytes) |
| `packages/rust/sdk/src/sha256.rs` | SHA-256 and HMAC-SHA256, `const fn`; the round constants and initial words computed from the primes as FIPS 180-4 defines them, and the digest of "abc" checked at compile time |
| `packages/rust/sdk/src/random.rs` | `Draws` (`ctx.random`): a phase's own, made by the SDK from the CALL's seed (neither `Copy` nor `Clone`); `id`, `int` (`u32`), `bytes::<N>` (N from 1 to 256 by a `const` assertion, an error at the developer's line under `--emit=obj`); a name once a phase and at most `DRAWS_MAX` (64) draws (piece 8.3, the adapter's alone), each limit refused at the draw as `limit`; `Random`, the crate's own, the math underneath, drawn by name as `handler_random.zig` and `random.ts` draw, checked against every draw of `random_vectors.json` and the seed |
| `packages/rust/sdk/src/id.rs` | `Id`: 128 bits, never zero (`NonZeroU128`), written as 32 lowercase hex digits |
| `packages/rust/sdk/tests/vectors.rs` | Against `packages/vectors/`: every constant and tag against `primitives.json`, `shm_layout.json`, `random_vectors.json`; the CRC of every frame (`frames.json`), every area of rule H's steps (`transport_vectors.json`, the bad-CRC fault the one that differs), `crc_vectors.json`, the registry's checksum; SHA-256 (FIPS 180-4, a million "a") and HMAC (RFC 4231) |
| `packages/rust/sdk/src/json.rs` | JSON (`kissly::json`): `Place` (a render's `js` or `signals` item of its `Shape`; a request's body; a dispatch's body, a worker's named data, a route's data) and its rules, the server's for that place: an item as `item_check` and `json_validate.zig` read it (no control byte, DEL or `<` anywhere, so no TAB, LF or CR between tokens; paired surrogates; `JSON_DEPTH_MAX`), data as `json_check.zig` (a lone surrogate's escape taken; `DATA_DEPTH_MAX`, 4,096), a body as data but `JSON_DEPTH_MAX` deep; a BOM refused everywhere; input at most a frame. `Document`, flat (no recursion: read, compared, written and dropped in loops), and `Value` (`get` the last of a repeated name, as `JSON.parse`; `str` nothing for a string with a lone surrogate); `Number` kept as written (`i64`, `u64` exact on integer syntax, `-0` neither; `f64` correctly rounded, `1e400` an infinity) |
| `packages/rust/sdk/src/json/read.rs` | `read(bytes, place)`: one pass, `json_check.zig`'s states, `json_validate.zig`'s strings, numbers and shapes; a refusal says why (`Refused`) and at which byte |
| `packages/rust/sdk/src/json/write.rs` | `Writer::new(place)`: no white space; strings as the vectors' canonical group (`JSON.stringify`'s escapes, then `<`, DEL, U+2028, U+2029 as `\uXXXX`); `f64` the shortest that reads back, never of integer syntax (`1.0`, `1e16`), NaN and infinities refused; the place's depth; `value` writes a read `Value` back (numbers as written, a lone surrogate as its escape, refused in an item), checked before a byte is written. A misuse panics |
| `packages/rust/sdk/src/failure.rs` | `Refusal` (`class`, `text`, and the `place` of the project's source it happened at, or empty): `limit` (a limit of the wire's, its text naming the constant), `threw`, `unreadable` (`call_unreadable`); `within` puts the phase before the text; `text_cut` on a character, `place_cut` that keeps a place's end |
| `packages/rust/sdk/src/value.rs` | A statement's parameters: `Value` (`Null`, `Integer` i64, `Float`, `Text`, `Blob`; borrowed, `into_owned` for a recorded one), encoded as `write_value`; `ToValue`, sealed, the SDK's types alone (i64 and narrower, f64, str, String, bytes, `Id` as 32 lowercase hex, `Option`, `&T`; no `bool`, `u64`, `usize`: E0277 with the list); `params![..]`; `list` (one JSON text for `json_each`); `statement_check` (SQL 1 to 4,096 bytes, 255 parameters, 65,535 bytes a value: `limit`; NaN: `threw`) |
| `packages/rust/sdk/src/rows.rs` | `RowSet::read` as `read_row_set_header` and `read_value` read (32 columns, names of at most 128 bytes of UTF-8, a row count the bytes left can hold, no row with no column); `Cell` borrowed; `Cells`, a row read by column name, each column once and every one (`finish`); `one` refuses a second row; `CellType`, sealed (`i64`, `i32`, `u32`, `u16`, `u8` exact; `f64` a float alone; `String` UTF-8; `Vec<u8>` a blob; `Id` 32 lowercase hex, not zero; `Option` for NULL) |
| `packages/rust/sdk/src/call.rs` | `Method` (`method_vectors.json`); `call_read` (`route_prefetch`, `handle_render`, `submitted_prefetch`), `worker_call_read`, `query_result_read` (`QueryAnswered`: the rows, or what stopped the query and why, protocol 28): every byte accounted for, or `Unreadable` (`call_unreadable`, with the request id when the header has one); `Context` with every refusal of `operation_context_read`; a target ASCII from `/`, a body UTF-8 (a BOM kept); a route section with parameters, walked; root refused; a route_prefetch has a visitor, a submitted_prefetch none |
| `packages/rust/sdk/src/answer.rs` | Every answer of `frames.json`, byte for byte: a route result (`success` or `rerouted`), `route_declined` (how, and whose route, protocol 28), the declarations alone, a handle answer, a failure of a request or a run (`[class][place][text]` with their sizes, the text cut on a character to 1,024 bytes, the place to its last 512), a worker's none and named, a worker's QUERY, READY. Refused at the call: `Declarations::push` (16 queries, the statement, a name of 1 to 255 bytes, 131,072 bytes), `Writes::push` (21), `Dispatches::push` (4, or 1 in a submitted action; a name of 64; data of 4,080); at the encode, a frame over `FRAME_MAX` and route data over the project's `body_max` |
| `packages/rust/sdk/src/route.rs` | `Route` (method, pattern, the `// query` names) gives a `Request` (method, target, path, body, `param`, `json`: a `Body` read as `Place::Body`); `route_match` as `parse.zig`'s (a segment as sent, not decoded); `query_value` as `URLSearchParams` after `TextDecoder` |
| `packages/rust/sdk/src/items.rs` | `Page`: `html`, `html_at(Place, selector, ..)`, `remove`, `signals(Signals)`, `run(Js)`, each item as `item_check` takes it (markup with no control byte but TAB, LF, CR; a selector of 1 to 256 bytes, no control byte; JSON by `kissly::json`'s writer for the item's place); 16 items and `PAGE_MAX` bytes of markup refused at the call (`limit`) and the page refused after it; a whole document its page's only markup; a page with nothing refused |
| `packages/rust/sdk/src/html.rs` | `Html` (`trusted`) and `html![..]`: a string literal is markup, an `Html` markup, anything else text escaped (`& < > " '`). The build's context rule (`rust_html_context`) held as it runs too, over the markup so far, an `Html`'s included: text only in text content or a double-quoted value, not in a `style`, `on..`, `srcdoc` or a `meta`'s `content`, in a URL attribute only after a prefix that fixes where it points (not `javascript:` or `vbscript:`); otherwise a panic at the `html!`'s line. A guardrail, as the build's |
| `packages/rust/sdk/tests/json/mod.rs` | The vector files read with `kissly::json` (`Place::Data`), with accessors that fail the test on a missing value or another kind |
| `packages/rust/sdk/tests/json_vectors.rs` | Against `json_vectors.json`: every document, and the 512 the server's PRNG made near its readers' edges, read in each field with the server's verdict (items as `Place::Item` of their shape, the dispatch body, worker data and `json_check` as `Place::Data`); a body as data within 16; the depths at 16, 17, 4,096 and 4,097; the canonical strings byte for byte in every place; every document taken written, read as the same, and written the same again |
| `packages/rust/sdk/tests/json_fuzz.rs` | Seeded (`SDK_JSON_FUZZ_SEED`, `SDK_JSON_FUZZ_RUNS`, 1,000 by default): model trees written for every place and read back as the model (or refused for depth, or as not of an item's shape, where the model says so); documents changed a few bytes at a time, each place's verdict against a reference reader of the test's own (recursive descent), an item taking nothing data refuses, and every document taken round-tripping |
| `packages/rust/sdk/tests/frame_vectors.rs` | Every frame of `frames.json`: the server's decoded with each field the vector's and built again to the same bytes; the process's encoded from the vector's fields byte for byte (a `js` item, written in the SDK's one canonical form, equal as JSON) and read back by the server's rules; every cell of `row_sets.bin`, and read into fields of each type |
| `packages/rust/sdk/tests/value_vectors.rs` | `param_vectors.json`: every value's bytes, each source taken from the request as a prefetch takes it, every list; `method_vectors.json`; `route_match_vectors.json`; all 1,088 of `query_param_vectors.json` (the 195 not ASCII refused as a CALL's target) |
| `packages/rust/sdk/src/context.rs` | What each phase is given beside its `db` (piece 8, design 4.5), each `non_exhaustive` so only the SDK makes one: `PrefetchCtx<D>`, `HandleCtx<D, P>` (`prefetched`, behind `&`: rows are not changed), `RenderCtx<D, P, S>` (`status`), each with `action`, `id`, `data`, `now`, `visitor`, `user`, `random` (a `Draws` of the phase's own), `dispatch`, the same in every phase; a live action's `LivePrefetchCtx`, `LiveHandleCtx` (its handle has no `db`), `LiveRenderCtx`, with no `now` and no `random` (piece 12.2); `NoData` (`{}`). A route has none: `&Request` alone |
| `packages/rust/sdk/src/db.rs` | `PrefetchDb` (`query` gives `None`, `query_all` an empty `Vec`, each `must_use` and `track_caller`; each checked at its call against the build's plan for its position, the capture's check: the mode, the SQL, the parameter count and the line of the call, a difference `threw` at that line; then declared, so a 17th query, a statement and the 131,072 bytes of the declarations are refused at the call as `limit`; `finish` refuses a plan not made whole; no `execute`, no `dispatch`), `WriteDb` (`execute` gives an `Execute` with `.expect_rows(n)` and `.expect_any_rows()`; `dispatch(worker::name, id, &data)`; no `query`), neither with a constructor a project can call. SQL is `&'static str`, which a leaked `String` also is: the build's literal rule and R8a's list hold it. A limit passed at a call panics at the developer's line with the refusal as payload (`Refused`, crate-private, the one payload the boundary takes) |
| `packages/rust/sdk/src/outcome.rs` | `Routed<D>` (`Routed::new(d).id(id)`), `Outcome<S>` (`.keep()`, `.sign_in`, `.sign_out`, `.revoke`, a second change refused but `revoke` and `sign_in` of one user), `Submitted<S>` (a cron's or a submitted action's: `.keep()` and `.revoke` alone, no browser to sign in), what each phase may return as sealed traits with their own errors (`RouteReturn<D>`: `D` or `Routed<D>`; `HandleReturn<S>`: `S` or `Outcome<S>`; `SubmittedReturn<S>`: `S` or `Submitted<S>`), `Worker<D>`, a worker's name that carries its data's type, made only by the build |
| `packages/rust/sdk/src/worker.rs` | A worker's: `WorkerCtx<D>` (`id`, `data`, `signal`, `timeout_ms`; no `now`, no `random`), `Signal` (`Send` and `Sync`), `WorkerDb` (`query::<R>` and `query_all::<R>` for `R: Row`, which the build implements; each a trip through the loop's `Queries`, which refuses at the query's line what it cannot send or read (`Unanswered`); at most `worker_queries_max`; rows that are not `R`'s, or a second row for `query`, fail the run at the call as `threw`), `QueryError` (`Stopped`, `Failed`: the server refused the query), `Named` (`none`, `action(action::name, id, data)`, at most `worker_result_max`), `Action<D>`. Its glue (`WorkerGlue`, `worker`, `action_name`) is `__sdk_glue`'s alone |
| `packages/rust/sdk/src/data.rs` | An action's data as JSON, read into and written from the developer's structs by the functions the build composes (`field`, `field_with`, `object`, `option`, `vec`, `map` and their writers, into `Out`): each field once by name, an unknown, missing or repeated one refused with its path, an integer of integer syntax only, an `Option` `null` and never absent; `Field`, sealed, on the SDK's types (`i64` and narrower, `f64`, `bool`, `String`, `Id`, `Option`, `Vec`, `BTreeMap<String, _>`; not `HashMap`, nor an `Option` of an `Option`). Bytes that are not JSON are `call_unreadable`, JSON that is not the struct `threw` |
| `packages/rust/sdk/src/glue.rs` | The SDK's half of the glue (`kissly::__sdk_glue`, not for a project's own source): `Glue<D, P, S>` (the action, data reader and writer, `Key`s of the plan, row reader, statuses; the assertions' lines are the table's, by file), `Row` (a row's struct read by column, which the build implements beside the struct, for a prefetch's rows and a worker's), `cell`, `one`, `many` over `Sets`, `Rendered` (`Html` or `Page`), `worker_name`, `action_name`, and `request`, `live`, `submitted`, `worker` (with `WorkerGlue`), which take the phases at their own types (one `D`, `P`, `S`; a render with a `db`, an `async` handle, another action's types do not build; a live handle has no `db` and returns `S`; a cron's or a submitted action's returns `S` or `Submitted<S>`) and hand them to the loop with their types put away (`RequestPhases`, through a `Call`'s `Runner`). Right after the handle, before the render: `keep()` beside `ok`, a status that is not `ok` after writes and not kept, and a sign-in or sign-out with no browser are refused (`threw`); `handle_answer` asserts them |
| `packages/rust/sdk/src/boundary.rs` | The failure boundary (4.9): each phase in `catch_unwind`, the SDK's panic hook (installed once, the hook before it told of any panic outside a phase) recording a phase's first failure when the panic starts, so a phase that catches its own still fails: a payload of the crate-private `Refused` its refusal's class (never the public `Refusal`), a place in the table's `Assertions` (file and line) `assertion` with no message, any other `threw` with its message and place; `[phase] .action` before the text, a render's named as one (`phase_now`). The record is two fixed buffers on the phases' thread, the text (`FAILURE_TEXT_MAX` bytes, cut on a character) and the place beside it (`FAILURE_PLACE_MAX`), written by the hook with no allocation; the CALL's `Refusal` is then a `String` made from it, as every refusal of the SDK is (4.9's "1,024 bytes" is the request's limit; a worker's text may be 4,096, and a whole failure path with no allocation would change `Refusal` crate-wide). A caught payload dropped under a guard that aborts; an unwind with no record probed (a panic only the SDK's hook sees): the hook the SDK's, `threw` (`resume_unwind`), else the process aborts. The hook put back before every phase; probed after every phase too where code the lints do not reach runs (`Boundary::requests` with `dependencies`, `Boundary::worker` always): one that replaces it and puts it back within a phase is the known gap |
| `packages/rust/sdk/src/dispatch.rs` | `Process` (`new`: the table checked, the boundary made; `answer(frame)`: every CALL answered, a failure when not, the next as if it had not been: what a CALL uses is made at its start) over `Table` (`Operation`: name, number, `Kind`, `named` by a worker, the function that hands its phases over; `TableRoute`s in order; `body_max`; `assertions`; `dependencies`): `route_prefetch` (the one route the address is for, `route_find`, its prefetch captured when it accepts, else `route_declined` naming it), `handle_render` on one trip (the same route, its capture, the parameters it calls for compared byte for byte with the server's: equal, handle and render on its rows; else `rerouted`) and on two, `submitted_prefetch`; the CALLs its table says cannot be (a cron with a visitor, a request with none) `call_unreadable` |
| `packages/rust/sdk/src/worker_host.rs` | `WorkerProcess` over `WorkerTable` (its workers, the registry an action a run names is sent by, `assertions`): a run in the boundary (`Boundary::worker`: the hook probed after every run, the workers crate having no lints), its queries over `Turns` (the transport's: the signal, and a QUERY handed over for its QUERY_RESULT, its ids checked; no row set the server's `Failed`), its RESULT (none, named, failure); a run the server stopped `Ended::Stopped`, nothing sent and the process to exit, `run` asserting no run after it (`spent`, as `worker_host.ts`); a failed run fails that run alone |
| `packages/rust/sdk/src/replay.rs` | `replay`: READY first, then each `[len: u32 LE][frame]` from the input answered by `Process::answer` on the output, as `replay.ts`, the output flushed after the READY and after each answer (the server is lockstep: a buffered output would deadlock); a frame past `FRAME_MAX` or input ending inside one is an error; a failed CALL's reason to standard error, a closed one ignored |
| `packages/rust/sdk/tests/project/mod.rs` | A project as the build writes it, for the loop's tests: `place_order`, the action of `frames.json`'s request (its route result and declarations the vector's), its handle failing in each way a phase can by the first line's quantity (`case`), a route that declines, a cron, an action a worker names, an action whose plan is off by a line, `charge_payment` (the vectors' worker run), and the tables; each plan's line and each `assert!`'s taken by `line!()` beside them |
| `packages/rust/sdk/tests/dispatch.rs` | `Process` on the server's CALLs: `frames.json`'s request answered as its route result, rerouted and declined vectors byte for byte; two trips and one alike, one trip of other parameters or another count of queries rerouted; a failed CALL of each class and way (threw, assertion, limit, call_unreadable, unkept, caught, caught then a panic again (still assertion), forged, a panicking drop, the render's, a long message, `resume_unwind`, the capture's line) each followed by a second trip, a one-trip CALL, a route_prefetch and a submitted_prefetch each answered byte for byte as in a fresh process, in this process and in a child against a fresh child; a panic on a line another file asserts on is threw; a long message cut on a character with its place kept; keep rules, crons and submitted actions, `body_max`, the table's checks; replay's loop, and its flushes against a lockstep server over a `BufWriter`; in children (this binary again, `child_process`), the aborts: a payload's drop, a drop while unwinding, a hook replaced in a phase that panics, the hook probed with dependencies, a hook replaced quietly or outside a phase put back before the next, the start probe |
| `packages/rust/sdk/tests/worker_host.rs` | `WorkerProcess` against a server of the test's own: `frames.json`'s worker CALL, QUERY and RESULTs byte for byte; 64 queries and the 65th refused; a failed run of each class then one answered as the first; the server's failed query and an answer not the query's; a run stopped, and no run after it; a long message cut before its place; in children (`worker_child`), a run that replaces the hook (with a caught panic, or alone before an assertion) ending the process, and an assertion in a fresh one |
| `packages/rust/sdk/tests/compile_fail.rs`, `tests/compile/` | What each phase may not touch, held by rustc: the SDK compiled as an rlib by the pinned `rustc`, and each fixture to an object file (`--emit=obj`, so a constant's assertion that fails only as code is generated is found, placed at the fixture's line by rustc's instantiation note) fails with the errors its `// expect:` lines name at their lines, and no other, in its file or any other (a write or a dispatch from a prefetch, a query from a handle, a db in a route or a render, `now` and `random` in a route, a live phase and a worker, a live handle with a `db` or a session change, a cron's sign-in or sign-out, any context, db, `Signal`, `Draws`, `Worker`, `Outcome`, `Submitted`, `Routed`, `Named` or `Action` made by hand, the glue's makers named from `kissly::worker`, another worker's data, SQL made at run time, a dropped query, a `HashMap` or `Option<Option<_>>` field, a `bool` cell, `Field`, `CellType` or `ToValue` implemented outside, a worker's row the build has no reader for, a wrong route or handle return type, `bytes::<0>` and `::<257>`); `project.rs`, a crate root as the build writes it (4.3's file and the glue of 4.7, a live page, a cron, a worker and the action it names), builds to an object with every warning an error |
| `packages/rust/sdk/tests/html.rs` | `html!`: escaping, the places allowed and refused, an `Html`'s markup moving the reader |
| `packages/rust/sdk/tests/boundary_fuzz.rs` | Seeded (`SDK_BOUNDARY_FUZZ_SEED`, `SDK_BOUNDARY_FUZZ_RUNS`, 1,000 by default): the server's CALLs and the model's, changed a few bytes at a time, refused without a panic (unreadable, the header's request id) or read as a CALL the server builds (the same bytes again, a valid context); answers of every kind from a model read back by the server's rules as the model; an item the SDK refuses is one the server refuses or reads otherwise |
| `packages/rust/sdk/tests/wire/mod.rs` | The server's side, apart from the SDK: CALLs built from what was decoded, answers read by `parse_route_result`'s, `parse_handle_answer`'s, `item_check`'s, `parse_worker_result`'s and `parse_failure`'s rules |

### Framework (`src/dte/`) — domain-free, parameterized on App

No framework file imports from the app root except via comptime generics (e.g. `ServerType(App, IO, Storage)`) or `../trace.zig` (the tracer names the project's operations and statuses, as TB's `trace/event.zig` imports `tigerbeetle.zig`, so it sits beside the binding in `src/`). `zig build tidy` enforces it (`tidy_framework_imports`); the two exceptions are named there.

| File | Role |
|---|---|
| `src/dte/server.zig` | `ServerType(App, IO, Storage)` — tick loop, connection pool, accepts, prefetch→execute orchestration |
| `src/dte/server_workers.zig` | `ServerWorkersType(App, Server)` — the server's workers and crons, as functions that take the server (`Server.Workers`). It checks that a handle's dispatches can be taken (each worker has places of its own: `place_refusal`, whose words name the worker) and recorded, adds them to the pending index, sends their CALLs to idle worker processes (the more a worker runs, the more processes its next run leaves free: `run_has_room`), ends each run (`run_end`), records the end (entry 5), submits the operation it named or its failure operation (`submitted_start`), and decides by the cause what a submission let go without its commit comes to (`submitted_let_go`: sent again after a loss, at most `submitted_lost_max`; a named operation refused ends `operation_failed`; a failure operation refused is held until a request process with other code pairs, `held_release`, or a restart); nothing while the log is off (`log_off`), stops a run past its deadline and asks for its process's kill after the grace (`stop_overdue`), and ends a worker that is dead. It also starts and ends the crons' runs. A worker's run takes its own reference when its CALL is sent, and one that did not return is logged and recorded once. What a trial runs (`runs_set`, once, before the server is wired; `Server.runs`): the crons not named are off in the schedule, a worker not named is never sent (`pending_next` passes it) and is ended once a tick with `no_answer` and the reason (`not_run_end`), counted for the metrics (`not_run_report`); asserted where a worker's or cron's CALL is written and in `runs_check`. Its own file because `server.zig` is near the blob limit |
| `src/dte/server_prefetch.zig` | `ServerPrefetchType(App, Server)` — a sidecar operation's prefetch, run by the server (`Server.Prefetch`): the build's queries on one trip (`execute_prefetch_queries`), the sidecar's declarations on two, one at a time (`execute_prefetch_query`), and what a failed one is told as (`Failure`): `query_failed`, or, when a query for one row (`db.query`) found a second, `query_several_rows` with a text naming the query's key and its SQL. When they run, and what a failure ends, is `server.zig`'s. Its own file because `server.zig` is near the blob limit |
| `src/dte/server_mutations.zig` | `ServerMutationsType(App, Server)` — the mutations' order (`Server.Mutations`): what a request needs of it (`request_kind`: a read, two trips, or a barrier; from the route table), its time and place in the queue before any phase runs (`join`, `join_first`), the turn, only the first one's (`turn_take`), the place given back however an operation ends (`leave`), the connections that wait (`wait`) and when the first of them may start (`waiting_may_start`), a barrier that waits in its slot (`turn_wait`, `turn_given`), and who goes next (`resume_waiting`: the first in the queue, an operation a worker's run submitted, a due cron, then the connections). `MutationQueueType`, the queue itself. Its own file because `server.zig` is near the blob limit |
| `src/dte/server_failures.zig` | `ServerFailuresType(App, Server)` — the server's side of the failure record (`Server.Failures`): the reference a slot takes with its time, and the random seed derived from it (`slot_reference_take`), the one line every failure gets (`slot_failed`), a failure the sidecar answered read by its class, its place and text joined (`answered_failure`, protocols 26 and 28), a route that turned the request away (`route_null`, `route_nothing`, `route_id_malformed`; the first and last recorded only with `--failures=calls`: `Cause.of_visitor`), an assertion's stop of a development server once its record is written and its page sent (`AssertionStop`, `assertion_stop_check`, piece 9.5), and the record it leaves: a request, a stream's re-render, an operation a worker's run submitted and a cron's run given up on (not one refused for room, `record_wanted`), a cron whose CALL never went out (`cron_unsent`), a worker's run that did not return (`worker_run_failed`). With `--failures=calls`, a record of every CALL answered (`call_sent` numbers each CALL; `call_done` records it just before the next CALL is written over it, or at the commit; `call_abandoned` when its client goes). How long each CALL took (`call_answered`, `time_limit_pass`). The failure page, with the record under its message when `Server.failure_development` is set (`page_write`). Its own file because `server.zig` is near the blob limit |
| `src/dte/server_processes.zig` | `ServerProcessesType(Server)` — the server's side of its sidecar processes, as functions that take the server (`Server.Processes`): who may pair and whose kill it asks. Its owner tells it of each process its supervisor starts and reaps (`supervised_started`, `supervised_reaped`: an id, a role and a process group, `SupervisedTableType`); a READY pairs only if its id is one of those, in its role, from a connection whose peer the kernel puts in that group (`sidecar_ready_attested`), and the peer is that child itself (`sidecar_ready_child`, P9; otherwise the server stops: `stop_ask`); a server that supervises none pairs no worker process and kills none. A request process gone (closed, or its kill asked) has its request slots held until its reap (`sidecar_process_gone`, `supervised_reaped`), and so has the slot of a RESULT that broke the protocol (`sidecar_answer_violated`); a server that supervises none quarantines them, and stops when every slot is. A connection given up on (`terminate_sidecar_connection`), a worker process that did not stop its run within the grace (`sidecar_kill_ask`), one whose run's answer broke the protocol (`worker_process_replace`; a run that failed, of any class, keeps its process) and any process whose connection closed with no word of the server's (`sidecar_process_closed`) have their kill recorded, by the process's id, once a connection (`sidecar_kill_record`); so has every one at a restart of them all (`sidecars_restart`, the admin socket's `sidecars-restart`: each given up on at once, what it held ending as at any process's end); the server makes no kill syscall and names no pid, and its owner takes each kill (`Server.sidecar_kill_take`, in `server.zig`). Its own file because `server.zig` is near the blob limit. `start_tick`: the tick of a server that was started and has no tables yet, which pairs processes and does nothing else (`docs/internal/decision-start-order.md`) |
| `src/dte/pack_name.zig` | The name of an uploaded file (`docs/plans/pack.md`): `/engine-pack/<p\|v><time>-<random>-<size>-<mac>.<ext>`, its key in a store, and `Finder`, which finds the names of ours in a text or in JSON (escaped slashes too). The mac alone decides what is a name. Writes `packages/vectors/pack_name_vectors.json` |
| `src/dte/pack_store.zig` | The contract of a store of uploaded files: put, stat, get, list, delete, link, each of which may end in "cannot tell" (`Doubt`), and every limit with its reasoning. `pack_contract.zig` is the one test every store runs. The stores: `pack_memory.zig` (the simulator's, seeded, slow and unsure by default; a file that a test's `packs` adds is there without its bytes), `pack_folder.zig` (`dev` and tests; `pack_link.zig` signs the links of these two), `pack_cloud.zig` (a bucket) |
| `src/dte/server_packs.zig` | `ServerPacksType(App, Server)` — the server's side of packed files (`Server.Packing`, state `Packs`), for an application that uses them (`App.uses_pack`; otherwise nothing of it is compiled in). The claim: the names found in what a handle writes and gives its workers, each kept in the save's transaction, or the save refused whole (`pack_expired`, `pack_not_read`). `vouch`: what a handle's CALL is vouched for with |
| `src/dte/pack_fields.zig` | The files among the fields of a call's data: `write` finds the top-level fields of a JSON body whose whole value is a name of ours (at most `fields_max`, 8, with its reasoning) and writes their names as a handle_render CALL's `packs` section (protocol 30); `Names` reads one. What `ctx.packs` is made from |
| `src/dte/pack_pass.zig` | What a page and the server say about an upload: the ask (size, type, public), the pass bound to its visitor, a development server's own upload address, and every answer with its words. Five labels keep one key's signatures apart |
| `src/dte/server_packs_files.zig` | `ServerPacksFilesType(App, Server)` (`Server.PackFiles`): a public file's name asked for by a browser, answered with the address its store has it at; and the files a development server serves itself, from the folder's mapped file |
| `src/dte/server_packs_workers.zig` | `ServerPacksWorkersType(App, Server)` (`Server.PackWorkers`): what a worker's `pack` and `unpack` are answered, an address of the store's (`protocol.WorkerQueryMode`) |
| `src/dte/server_packs_expiry.zig` | `ServerPacksExpiryType(App, Server)` (`Server.PackExpiry`, state `Expiry`): the files nobody saved are deleted, two hours after theirs and once more a day later. Each hour's files begin with a random number that the database keeps (`framework_pack_hours`), so a server deletes only what it let in itself, one call of the store at a time |
| `src/dte/server_packs_erase.zig` | `ServerPacksEraseType(App, Server)` (state `Erase`): the bytes of packed files that are kept no more are erased. Every 10 minutes the database is synced, then what was due before the sync goes, one call of the store a tick: files an action deleted (`pack.delete`) after the owner's days (`--pack-delete-days`, at most `days_max`), files only a worker was given at once after its end. Of a database that was put back (`restore --as=`), what it does with a file not newer than the restore (`waits`): a trial, or one with no word, erases none; the site keeps only what a worker was given the owner's days. Every start of a trial warns that it is one. Called from `Packing.tick` |
| `src/dte/storage_packs.zig` | The storage's tables of packed files that are kept no more (`framework_packs_deleted`: deleted, let go by a worker's end, erased; a row is never taken away, so a deleted name is never saved again) and of those a worker holds (`framework_pack_holds`, by the log entry and the dispatch), with their statements, as functions that take the storage: `delete`, `deleted`, `hold`, `held`, `holds_end`, `holds_next`, `erase_next`, `erased`, `sync`. The row of a database that was put back (`framework_pack_restored`: when, and as what the operator said, `RestoredAs`; `restored_table`, `restored_read`, and `restored_strict`, which a start reads before it decides what it runs and which refuses where it cannot read). What `restore` writes into a copy (`put_back`): a time that is never before a name the copy holds, the word with its time beside it (a restore by a build that did not ask leaves no word), and, for a trial put back as the site, what left on the trial never erased (`never_ms`). Its own file because `storage.zig` is near the blob limit |
| `src/dte/storage_own_writes_test.zig` | The framework's own writes that say a refusal with `Storage.own_write_failed` (the log's place, a sign-out everywhere, a file's name, a file deleted, held, and the end of a worker's holds with and without a transaction), each under another program's lock and in a database that cannot grow: refused, nothing left behind, and made when it is over. The server's side: `sim_sidecar_packs.zig`, "at a worker's end" |
| `src/dte/pack_link.zig` | The address a store of the server's own (the folder, the simulator's) shows a file at: signed, and good for a time |
| `src/dte/pack_admission.zig` | How much may be added in an hour: the bytes are the owner's to say at the start (`Limits`: the site's, one person's, and those of everyone who is not signed in together; `--pack-hour-site`, `-person`, `-strangers`, read and refused by `pack_start.hour_limits_read`), the files fixed (4,096 a site, 128 a person, and for strangers the part their bytes are of the site's). A signed-in person is counted by the user, anyone else by the visitor (`Who`). Counted by the ticks, in memory, and begun again with the server |
| `src/dte/connection_upload.zig` | A packed file taken in by a development server (`Connection` state `.uploading`): read from its connection straight into the folder's file, whatever its size; at most 16 at once, each bounded in time. `conn.bounds.uploads` is null on every other server |
| `src/dte/pack_cloud.zig` | The store of a real site, over S3's interface: a few threads make the calls, and `tick` gives their answers. `pack_sign.zig`: the signature, held to AWS's published examples. `pack_call.zig`: one HTTPS call that ends in time whatever the provider does (`Watch` shuts the socket, `Lookup` is given up on), tried again once on a new connection. Tested against `testing/bucket_server.zig`, a provider that misbehaves, over `testing/tls_server.zig`; a real bucket by `zig build scripts -- pack-bucket` |
| `src/dte/failure_record.zig` | The failure record, `<db>.failures`: a file header and a ring of slots (a 4 KiB header, room for a CALL and its answer), its size reserved on the disk at start without call records (`space_reserve`, TigerBeetle's `fs_allocate`), sparse with them; one positioned write per record with no sync, at most 8 a tick (measured), the rest counted; a checksum per header and per frames, so a torn write spoils only its slot; the newest found by one scan at start; a file of another shape moved aside. `Cause` and `kind_of` (application, infrastructure, limit, protocol); a failure the sidecar answered has the cause of its class (`Cause.of_class`, protocol 26: `sidecar_failed` or `worker_failed`, `sidecar_assertion`, `sidecar_limit`, `sidecar_call_unreadable`); a route that turned a request away has the cause of how (`Cause.of_decline`, protocol 28), and an older record's protocol version says it had none; `assertion_stop_exit_code`, a development server's exit at an assertion (piece 9.5). Call records (`Options.calls`, `Outcome.answered`, no cause, `call_number`; format 2). The fingerprint of the handlers that answered the CALL (`handlers_fingerprint`, 0 unknown; format 3). How long the CALL took (`Duration`: `call_ticks`, `call_tick_ms`; format 4). Readers for tools and tests (`slot_header_read`, `slot_frames_read`, `find`, `find_all`, `newest_of_cause`) |
| `src/dte/server_stream_renders.zig` | `ServerStreamRendersType(App, Server)` — the server's side of a live page's renders, as functions that take the server (`Server.StreamRenders`): a stream's place taken at a request's first dispatch or the request refused with a retry (`stream_open`), its render started when its CALL is sent (`stream_render_start`), its page checked against a stream's event (`stream_page_refused`), and its end sent, unchanged, or told to ask again (`stream_first_render_end`, `stream_rerender_end`, `stream_release`, `stream_first_render_failed`); a stream due again dispatched from its connection (`stream_rerender_try`). Its own file because `server.zig` is near the blob limit |
| `src/dte/server_answers.zig` | `ServerAnswersType(App, Server)` — the engine's answers (`Server.Answers`, `docs/plans/client-travel.md` sections 3 to 5): which form a request is answered in (`form`: a page, the engine's call event or the engine's document), whether its list is kept whole (`items_kept`), its size measured and refused before any write (`refused`, `stream_refused`, `fits_connection`), the answer written (`write`, `stream_event_write`), a native handler's page as an event of one item (`native_write`), and the notices that answer before a route (`notice_respond`: another build, no route). Which client a request is is decided in one place, `client_of`: `Engine-Request` with the server's build is the engine's, whatever else it says; any other request is a navigation. Its own file because `server.zig` is near the blob limit |
| `src/dte/server_streams.zig` | `ServerStreamsType(Connection)` — the server's side of live updates (`Server.live`): the streams' bookkeeping bound to the connections that carry them. It opens or refuses a stream, ends its first render and its re-renders (`rerender_end`), and ends a stream when its client goes, its visitor's session changes or it has lived its time. A stream is keyed by its visitor and page: a request of the same key replaces it when its first page is sent (`replaced_end`), the old one drawing until then, and it is ended with the terminating chunk (`ending_hold`). Each tick it sends heartbeats. The glue that needs the pipeline is `server_stream_renders.zig`'s: a re-render is a slot of kind `.stream`, its stream's request dispatched again from the connection's receive buffer (`stream_rerender_try`, after workers and crons) |
| `src/dte/live.zig` | `Streams` — the streams of live updates as a pure state machine, as `cron.zig`'s schedule is. It decides which places are taken, which stream is re-rendered next and when, which needs a heartbeat, which has lived its time, and the retry a refused request is told. Whether an open would be taken beside a stream of the same key (`open_admits`): an engine stream's request replaces the one of its key only then, else the old is kept. Taken, the two are a pair (`replaces`, `replaced_by`): the old keeps its place, uncounted for its visitor, until the new one's first page (`replace_take`), and is left as it was when the new one ends without it (`pair_release`). The server gives it its tick, the storage's commit counters and a random value; `docs/internal/decision-live-updates.md` |
| `src/dte/connection.zig` | `ConnectionType(IO, request_body_max)` — per-connection state machine (receiving → ready → sending, or → streaming → closing for a stream); its receive buffer is sized by the project's body limit, and it holds a large response buffer while sending one. A stream (`stream_open`, `stream_event`, `stream_heartbeat`, `stream_end`, `stream_refuse`) keeps its request in the receive buffer, a receive armed into a byte of its own, and one send at a time from its own send buffer; it ends by a shutdown and is free when the kernel has given back its receive and send. A stream ends cleanly: `stream_finish` sends the terminating chunk after the send in progress (`.ending`, held by the server, cut when its hold ends), and its refusal carries the retry and the terminating chunk at once |
| `src/dte/connection_bounds.zig` | A connection's bounds in time: how long it may be idle, how long a request may take to arrive whole, how much of an answer a client must take in a window; and the idle connection that gives its place up when all 128 are taken and a client waits |
| `src/dte/connection_refusal.zig` | A connection's refusal of a request over a limit (`.refusing`): the failure page that names the limit, sent so that it arrives though the client is still sending (nginx's `lingering_close`), within bounds |
| `src/dte/control_bytes.zig` | The first control byte of some bytes, a block at a time: every page and every request header's value is checked for one, and markup at the `page.html` that writes it (`packages/ts/native/markup.zig`, in the native addon) |
| `src/dte/files.zig` | The files a server serves, the ones compiled into it and no others (`docs/plans/client-travel.md`, section 4): the browser engine's one file at `/engine-<digest>.js` and a project's `assets/` files at `/assets/<path>.<digest>.<extension>`. The table's type (`File`) and its limits, each with its reasoning (`file_size_max` 4 MiB, `files_size_max` 16 MiB, `files_max` 1,024, `path_size_max`), the content types by extension, the comptime check of a project's table (`check`), the lookup of a request's whole path (`find`), the response's headers (`header_write`: exact length, `Cache-Control: public, max-age=31536000, immutable`, no cookie), and `verify`, which `main.zig` runs at start: every file's bytes are the ones its address was made from. Pure |
| `src/dte/connection_files.zig` | `Connection.file` — the send of a file (`.sending_file`): the headers from the connection's send buffer, then the body from the binary's own memory, never copied, in pieces of at most 64 KiB (`piece_max`), each continued where a partial send stopped; then what any response's end does (`send_complete`: closed, or receiving again). As for any response the server is never called back from inside its own call: a file all sent within `respond` is that call's result (`Responded`). A failed send closes the connection |
| `src/dte/server_files.zig` | `ServerFilesType(App, Server)` — the server's side of the files (`Server.Files.respond`, asked first of every request by `Server.request_take`, where the request is read and before it is admitted): a GET or HEAD whose whole path is a file's address is answered from the binary before the request is anyone's (no cross-site check, no visitor, no cookie, no slot, no CALL, never queued), and the requests written behind it in the same buffer are taken in the same loop, at most `http.requests_per_buffer_max` passes, none of them the drain's; any other HEAD gets the unmapped answer's headers; a plain `/assets/...` path is left to the routes (unmapped) and said in the log in development |
| `src/dte/server_changes.zig` | `ServerChangesType(App, Server)` — how an open page learns of a save under `kissly dev` (`Server.Changes`): the version pages are drawn with (the server's start, the changes of handlers since; with no process, the last that ran), said in every document (`word_insert`) and on the failure page (`failure_page_watch`); the question `GET /engine-dev?seen=<version>`, held until a save or 25 s, at most 8. Compiled only in dev's build (`App.development_assets`), run only with `--development` |
| `src/dte/server_dev_files.zig` | A project's `assets/` files under `kissly dev`, from the directory the build writes them to: the address held to the build's shape, each name opened with no link followed, and the bytes hashed and sent only when they give the address's digest; the files of the build that serves, kept beside while the next is made (`served_keep`, called by `dev`); and the list of places of the pages' code (`GET /engine-places`, `framework/run/page_places.json`) |
| `src/dte/sse.zig` | Server-sent events' parts (a call's headers, the lines a page is cut into, `Lines`) and a stream's: its headers (chunked, `X-Accel-Buffering: no`), an event or heartbeat as one chunk, the refusal with `retry: N`, the terminating chunk. A page of one line in one event: `http_response.stream_page_max` |
| `src/dte/client_wire.zig` | The browser engine's answers on the wire (`docs/plans/client-travel.md`, section 3), pure: a render's items (`items_of`), their sum (`sum`, the checksum of the list as the sidecar encoded it), a call's or a live event's one `event: answer` (`event_write`), a navigation's document and its appended answer script (`document_write`, `script_write`; a fragment put inside a document that loads the engine), the policy header, and the size of each before it is written. Its test compares the cross-language vectors (`packages/vectors/answer_vectors.json`: each answer's event, script, document and HTTP head, a stream's chunks and end, the notices) with the committed file, and writes them only with `FRAMEWORK_VECTORS_WRITE` set; the engine's reader and the stand-in pass them (`packages/client/test/vectors_test.js`) |
| `src/dte/route_table.zig` | Which route a request is for, by its address alone: the first that matches of a table the build writes winner first (`find`, `before`; fixed text wins over a parameter), the route a request misses by its `:id` alone, to say so (`find_id_malformed`), and how two patterns stand to each other for the build's refusals (`overlap`). The server, `kissly check` and every SDK agree on `packages/vectors/route_table_vectors.json`; `docs/internal/decision-annotation-routing.md` |
| `src/dte/http.zig` | HTTP/1.0+1.1 request parser, given the project's `request_body_max`; the order of dispatch a call states in its `Engine-Request` header (`Dispatch`, `dispatch_parse`: `<page> <order>` exactly, or the request is invalid; order `0`, the engine's stream, is none), and the engine's request (`EngineRequest`: its page, order, `Engine-Build` and `Engine-Stream`; either sent twice is invalid) (pure parser, no response encoding — see decisions/always-200.md); the send and large response buffer sizes. Reads the identity cookie by its exact name (`cookie_pairs_scan`: our name twice is none) and keeps `Sec-Fetch-Site`, `Origin` and `Host`, a repeat as repeated (`HeaderValue`, `CrossSiteHeaders`) |
| `src/dte/declines.zig` | The log lines of requests a route turned away for what a visitor sent (null, an id that is none, an address no route takes, or one that is an action's but for its `:id`), those the server itself finds unmapped among them (`Failures.request_unmapped`): in a minute, one for the first of each action and way, and one with the count of the rest (`DeclinesType`, `Server.declines`). Not used where every CALL is kept |
| `src/dte/cross_site.zig` | The cross-site refusal: `decide` (method and the three headers to pass or why refused; pure, unit-tested row by row and checked in the codec fuzzer), the bounds of `Origin` and `Host`, and `Refusals` (one warning a refusal, at most 8 a tick). The server refuses before a request is anyone's: `Failures.cross_site_refuse`, the failure page, outcome `failed`, no cookie, no slot, no record |
| `src/dte/io.zig` | The IO layer: wraps TigerBeetle's IO (`io/linux.zig` io_uring, `io/darwin.zig` kqueue), `try_accept` for synchronous non-blocking accept, `peer_group` (the process group of the process on the other end of a Unix socket: the pid the kernel recorded at its connect, and that pid's group, read at accept), `run_once_for_ns` (ours) |
| `src/dte/wal.zig` | `WalType(Operation)` — SQL-write WAL: entries, the order of a transaction (`commit_prepared`), and the start that reads the log against the database's lineage and marker (`open`, `recover`, `set_aside`) and rebuilds the pending index, with each run's end the log holds (entry 5, `run_ended`, `RunEnded`; format 5; why a failed run failed, its `reason`, since format 7; entry 2 `dead_dispatch` is read, never written). A worker entry the log cannot take is refused, its transaction rolled back (`CommitPrepared.log_off`). A disk with no room refuses any entry and leaves the file as it was (`no_room`), and a COMMIT that found none has its entry cut again (`transaction_commit_failed`). `clock_is_right`: a person's word about the last save's time. An entry whose handle revoked ends with the revoke's record (`EntryHeader.revoke`, `revocation`, `body_sections`; format 3); the packed files a handle deleted are named before it (`pack_deletes_set`, `EntryHeader.pack_deletes`; format 8). Each entry says the last migration of its tables (`EntryHeader.migration`; format 6), where `wal-replay` stops |
| `src/dte/protocol.zig` | Sidecar wire protocol — self-describing binary rows, frame IO, type tags, registry checksum, and the limits (`sql_max`, `writes_max`, `queries_max`, `declarations_max`, `cell_value_max`, …), each with its reasoning. Also the time limits the build names: a request CALL's (`sidecar_response_timeout_ms`, 5 s), a worker's timeout range (`worker_timeout_min_ms`, `worker_timeout_max_ms`; every worker says its own), `worker_places_max` (each worker's), `worker_processes_max`, `worker_run_may` (whether a worker may run in one more process), `worker_stop_grace_ms`, the failure operation's body (`worker_failure_body_max`), and the crons' (`cron_interval_min_ms`, `cron_interval_max_ms`, `crons_max`, `cron_backoff_max_ms`); `constants.zig` gives them on. Knows no project: its limits are framework limits, and a project asserts its own needs fit (`examples/ecommerce-zig/project.zig`) |
| `src/dte/sidecar_dispatch.zig` | handle_render CALL layout — `HandleRenderType(body_max)` (`build_args`, `build_frame`): the operation's context (time, visitor, user, seed, order of dispatch) first, then the operation as its wire value; the room for rows shrinks as the project's body limit grows. The submitted_prefetch CALL (`build_submitted_prefetch_frame`): a submitted operation's first trip |
| `src/dte/json_validate.zig` | Whether bytes are one JSON document of a shape (`any`, `signals`, `js`): the check of a render's js and signals items. One pass, no allocation, no recursion; strict RFC 8259 as `std.json`'s scanner reads it, stricter only in its depth (`depth_max`, 16) and the shapes |
| `src/dte/sidecar_answer.zig` | `SidecarAnswerType(App)` — reads what a sidecar answered (the handle answer, a two-trip route result and its declarations) from bytes into a slot's sidecar state (`Slot`), refusing an answer whole; owns `handle_answer_max`. A status the build did not read in the handle (`status_read`, `App.operation_statuses`) and a GET that writes, dispatches or changes the session (`get_refusal`) fail, each with a cause and a text of its own (`refusal_told`). The render's items (`items_read`, `item_check`): count, kinds, lengths, nothing after the last; UTF-8; no control byte but tab, line feed and carriage return in html, none and no `<` in js and signals, which are JSON of their shape (`json_validate.zig`); the html items together held to the SDK's `page_max` (`http_response.answer_page_max`, 130,320: over it a violation, whatever the form), joined in place as the page, and the list's checksum the one a stream compares. A list with a js or signals item to a request the engine did not send (a navigation of a page that is not the engine's) fails before the commit, nothing applied (`items_undeliverable`); a navigation's page says it needs its script (`failure_page.Words`). What needs the server (stages, the pending index, the large response buffers) stays in `server.zig` |
| `src/dte/prefetch_params.zig` | Builds the parameters of a native prefetch's queries from the request (id, path parameters, `// query` parameters, JSON body fields, the operation's time, visitor and user) in the wire format, with the small bounded JSON readers it uses. Running the queries is `server_prefetch.zig`'s |
| `src/dte/query_string.zig` | A `// query` parameter read from the request's query as the sidecar's `route` is given it (`URLSearchParams`: `+`, `%XX`, a `%` that is none, the first of a name, UTF-8 with U+FFFD), for a one-trip prefetch whose `route` passes it on as `req.params.name`, or with `??` or `||` and a string (`param_read`). A query that is not ASCII, or a value too long, is not read: two trips. No allocation. Tested against `packages/vectors/query_param_vectors.json`, which `packages/ts/test/query_param_vectors_test.ts` writes with the sidecar's own `queryValues` |
| `src/dte/failure_page.zig` | The framework's own page for a request it could not carry out — HTTP 200, a whole document for a navigation, saying only what is known (`Outcome`: nothing applied, failed, saved but not shown) and, when the request held a slot, its reference (the record's and the log's), with the cookie the server gives it (a new visitor's; the session change only when saved but not shown); `outcome_of` reads the marker back for tests and tools. In development (`--development`, `Development`), `write_development` puts the failure's record under the message, escaped onto one line, with the commands that read and replay it; bounded by `development_response_size_max`. The engine's notices (`Notice`: failed, saved but not shown, out of date, "This could not be done"), one `answer` event of the element `engine-failure` (`write_engine`, `notice_of`), the record in it in development |
| `src/dte/failure_words.zig` | What each cause of a failed request is called and what to do about it (`of(cause)`), what was saved (`saved`), and a record's text split from its place (`Said`). The one table of them: the log's line, the development page, `failures`, `check` and the guide's "Every cause" are written from it |
| `src/dte/start_error.zig` | The names a refused start can have (`Name`) and the one function that prints one (`write`), `error[name]: ...`; the parts and their order are checked as it is compiled (`stdx/error_shape.zig`); `docs/internal/decision-error-messages.md` |
| `src/dte/response_pool.zig` | `ResponsePool` — the large (128 KiB) response buffers a sidecar's page over a connection's 64 KiB borrows, allocated at startup; one holder at a time: slot → connection → free |
| `src/dte/scratch_memory.zig` | `ScratchMemory`: one working buffer for components that run one at a time; `acquire` asserts nobody else holds it. TigerBeetle's file, and ours the fill at `release` in a build that checks. The server's is `call_rows`: the rows of the CALL being built |
| `src/dte/worker_dispatch.zig` | `WorkerDispatchType(max_entries)` — concurrent CALL/RESULT over separate SHM region for workers; each in-flight entry carries its worker's timeout in ticks, given by the server with the CALL (`expire_past_deadline`), its run's reference, and why a failed run failed (`RunFailure`); the worker region under rule H, the hand-off (`shm_layout.zig`): a run published under `assignment = g` (`dispatch`), its queries answered (rows, or `QueryFailure`: SQLite's code and words, protocol 28) on the server's turn (`turn = g + k`, then `reply = g + k`: `query_take`), read when its process stores `done = g` and the slot reclaimed (`poll_completions`); an entry past its deadline, or cut short (a query past the most, or a turn with no QUERY), is `stopping`: `cancel = g`, one store, and the slot is the process's until its `done` (`settled`) or its kill (`stop_overdue`); one whose process closed before its `done` is `gone`, held until that process is reaped (`end_lost`, `process_reaped`) |
| `src/dte/shm_process.zig` | The core: the process side of the shared-memory protocol, the one Zig copy, and the only code of a process that touches the memory shared with the server (`Core`). A process is given no address there: it takes a CALL as a copy in its own buffer with a ticket (`take`: per slot `assignment`, `owner` and `assignment` again, then the CALL copied and checked, a guard against running one request twice, and the `cancel` check; one thread at a time, from the slot after the one served last), and hands its answer back from its own memory with the ticket (`finish`; no bytes is finished with nothing). A ticket is a number that no core of the process gives twice, with the slot's index in it (`Ticket`, `ticket_numbers`): one of the process's other region, or kept across a server's restart, is refused and changes nothing. One function copies into a slot and stores the word that hands it over (`publish`: `done`, or a run's `turn`), under the slot's lock with the check of the ticket, so a ticket finished twice is finished once and a handler given up on reaches nothing. A worker's run the same way, with its turns: its next QUERY (`query`: `cancel`, then the QUERY, `turn = g + k` last) and the answer looked for (`reply`: `cancel` first, then `reply = g + k`, the QUERY_RESULT copied and checked). Every wrong order has a status and stores nothing (`docs/internal/sidecar-protocol.md`, "The core's calls"). Whether the server took a finished slot back (`collected`). The region mapped with its request areas read-only, between two pages with no access, and not passed to a `fork`'s child (`RegionMap`). `CoreType(Plant)`: the transfer test's library plants faults through it, and `Core` is the one with none. The benchmark's sidecar, the simulator's and the fuzzers use it and write no header word themselves; what a test stores that no core would is written by `src/dte/testing/process_fault.zig`. No file of the server's imports it. The TypeScript process runs it too, in both regions: the native addon links the library (`src/sidecar_core.zig`) and `packages/ts/native/shm.c` calls it (`shm_client.ts`, `worker_slot.ts`). Rule H's models and checks: `docs/internal/models/handoff/`, `src/scripts/handoff_checks.sh`, and the real server and process sides of both regions on threads under ThreadSanitizer, `src/handoff_tsan_test.zig` (its two controls, one load made relaxed in each, must show a race: `handoff_checks.sh tsan`) |
| `src/dte/saves.zig` | `Saves` — whether a running server takes saves, as a pure state machine: not under 64 MB free until 128, not for a while after a save found no room, not while the last save is more than an hour ahead of the clock (`clock_ahead_max_ms`) or another program holds the lock; and which refusals are said and which counted. `Moment` and `Day`: a time and `--clock-is-right`'s day as text. `docs/internal/decision-database.md`, "A server that takes no saves" |
| `src/dte/server_saves.zig` | `ServerSavingType(Server)` — the server's side of it (`Server.Saving`): what it tells `saves.zig` on the tick, once a second (the disk, the clock) and after a save that failed; the question before each save (`refused`); whether what a failure ended is only put off (`waits`: a worker's submitted action, a cron's run); every line and record text about it |
| `src/dte/runs.zig` | `RunsType(Operation)` — which crons and workers this start runs: all of them, or, for a trial, the ones named (`trial`, `named`, `has`); `nothing` is the server's default until it is told. The reason a worker not run ends with (`reason_not_run`), and the server's state of it (`State`: what it was told, and the count of workers not run, by name). `docs/internal/decision-database.md`, "A trial runs nothing" |
| `src/dte/cron.zig` | `Schedule` — the crons' schedule, a pure state machine in ticks: which cron runs next (due longest, ties by table order, one at a time), the wait after a run (the interval from its end; backoff after failures; a refusal for room is not one; none when its save was not taken, `unsaved`: due at once). A cron that is `off` (a trial's that its start did not name) is never due and never changes. The server asks and tells it (`cron_try_start`, `cron_run_end`); `docs/internal/decision-cron.md` |
| `src/dte/worker.zig` | `WorkerType(Operation)` — `worker.<name>(id, body)` in a native handle: records the dispatch, in the bytes the log entry holds, in the scope of the handle that is running. The server commits it as it commits a sidecar's |
| `src/dte/pending_dispatch.zig` | `PendingIndexType(max)` — in-memory pending dispatch index, rebuilt from WAL on recovery: each dispatch's state, end (`End`: none, named, failed with what was named), losses and held; sized at build for each of the project's workers' dispatches in flight and held (`entries_max`), and allocated once. A dispatch counts at its `place`, the worker its chain began with (`placed`). An operation submitted for a dispatch takes its place and dispatches at most one (`submitted_dispatches_max`), so none waits for room; runs start oldest first (`DispatchId.older`). The failure operation's body (`failure_body_build`: worker, ended, reason, data, named). Each entry holds the operation that asked for it (`asker`, for the log), and `end_not_run` ends one that a trial does not run |
| `src/dte/json_check.zig` | `valid(bytes)`: RFC 8259 JSON and UTF-8, nesting bounded, no allocation. Where JSON enters the server and is copied into a body later: a worker's named data, a handle's dispatched body |
| `src/dte/message_bus.zig` | `MessageBusType(IO, options)` — sidecar Unix socket transport, connection pool, direct `accept()` per tick |
| `src/dte/auth.zig` | The `__Host-visit_id` cookie (`Secure`, `HttpOnly`, `SameSite=Lax`): a visitor, a user and the time it was issued, 147 bytes, signed with HMAC-SHA256 (`sign_cookie`, `verify_cookie`, `format_set_cookie_header`); no session is kept on the server (`docs/internal/decision-sessions.md`). `Key` is the secret key made ready for HMAC once, at the start: as secret as the key, passed by pointer, never copied into a slot, a record or a log line |
| `src/dte/revocations.zig` | `Revocations` — the revoked users' cutoffs as the server keeps them: the newest `revocations_cache_max` and a floor, exact because the server is the table's one writer (`check`: valid, revoked, or unknown and read); the cutoff a revoke writes and the stamp a sign-in gets, both kept monotone across a clock that steps back; the log record (`record_write`, `record_read`) and the prune bound (`prune_below_ms`) |
| `src/dte/marks.zig` | Coverage marks — links log sites to test assertions |
| `src/dte/stdx.zig` | Ported from TB's stdx — `no_padding`, `equal_bytes`, `maybe`, `format_u32`, `parse_uuid` |
| `src/dte/checksum.zig` | Aegis128L checksum — zero-key MAC, matches TB's vsr/checksum.zig |
| `src/dte/vectors.zig` | The cross-language vector files (`packages/vectors/`), and the SDK sources generated the same way (`generated_sources`: the Rust SDK's `protocol_generated.rs`): one `check` that compares a test's generated bytes with the committed file and fails on a difference; the file is written only when asked (`FRAMEWORK_VECTORS_WRITE=1`). Tidy refuses the variable's name elsewhere |
| `src/dte/rust_constants.zig` | Writes `packages/rust/sdk/src/protocol_generated.rs` from the declarations themselves (`protocol.zig`'s tags, version and limits, `shm_layout.zig`'s headers, `handler_random.zig`'s limits, label and kinds), as TigerBeetle's Rust client gets its bindings; `zig build vectors` writes it, `ci -- scan` fails on a stale one, and the crate's tests compare it with the JSON vectors |
| `src/dte/testing/paths.zig` | Where tests, fuzzers and scripts put what they make outside the repository, and where they look for a server's shared memory: `temporary` and `temporary_seeded` (the process's id in the name), `shared_memory` (one port's region). The one file that names `/tmp` and `/dev/shm` (`tidy_shared_paths`), so two checkouts' gates on one machine do not meet |
| `src/dte/testing/bridge_log.zig` | The lines the server logs when a process's answer was not whole (`mismatch_lines`, by their stems, each checked to be in the server's source), and the check the end-to-end tests make of a real server's log at its end (`check_file`): a line no test planted fails the test |
| `src/dte/testing/power_cut.zig` | A machine that loses its power, for tests: records what a program writes, syncs, makes, renames and deletes in one folder (SQLite's through its VFS, ours through `database_copy.sync`), and makes every state a cut after each step can leave, with what was not synced there, gone or half written |
| `src/dte/prng.zig` | Xoshiro256++ PRNG with Ratio, Combination, Reservoir — matches TigerBeetle's stdx.PRNG |
| `src/dte/time.zig` | Wall-clock time (real + simulated) |
| `src/dte/constants.zig` | Cross-module constants — pipeline_slots_max, max_connections, frame limits, timeouts (the worker timeouts' range in ms and ticks, from `protocol.zig`), the worker processes (`worker_processes_default`, 6; `worker_processes_max`; `worker_run_may`, whether a worker may run in one more of them), the dispatches of one worker (`worker_places_max`, `held_max`, `worker_dispatches_max`; `worker_stop_grace_ticks`), and the streams' limits (`live_*`: places, the gap between renders, backoff, lifetime, heartbeat, the refusal's retry), and `request_deadline_ms` (10 s: the most a request waits for a slot, a handshake or the mutation turn before its last CALL; past it nothing applied, cause `request_deadline`, `Server.request_deadline_check`), each with its reasoning |
| `src/dte/limits.zig` | The limits a developer can meet, as one table: each takes its value from its constant and says what it bounds and why in a sentence. The reference page of the limits is this table printed. The files' limits (`files.zig`) are a section of it. A public number of `protocol.zig`, `constants.zig` or `http.zig` that is in neither it nor its list of the rest (`not_met`) does not compile |
| `src/limits_build.zig` | The same table for the limits outside the framework: what the build reads of a project, and what `kissly check` runs. Both are printed on `docs/guide/reference-limits.md` |
| `src/dte/stdx/flags.zig` | CLI argument parser — struct-driven `--key=value` parsing, ported from TigerBeetle's stdx/flags.zig; what it refuses is said with the line to type |
| `src/dte/stdx/near.zig` | The one name that what was typed is a slip of (`near.find`): of a command, a flag, a setting of `.framework` |
| `src/dte/message.zig` | `MessageType(Operation, body_max, handlers)` — the request as the pipeline carries it; a body's type is the one its native handler declares (the `BodyType` of the Context its bound render takes). Also `SessionChange` (none, sign in as a user, sign out), `Identity` (visitor, user, whether the visitor is new), `PipelineResponseType` |
| `src/dte/handler.zig` | `HandlerContextType` (what a native handler's phases receive: `ctx.fw` holds identity, `now` and `random`), what an entry of the `handlers` table gives (`PrefetchType` from the bound prefetch's return type, `ContextType` from the bound render's first parameter, `handle_skipped`), and `ValidateHandlerType` (comptime check of an entry's four phases, each "the function under [phase] .op", run by dispatch for every native handler) |
| `src/dte/handler_random.zig` | The handlers' randomness, and its specification: the operation's seed (`seed_derive`: HMAC-SHA256 of the reference under the server's key) and `HandlerRandom` (`id`, `int`, `bytes`, drawn by name: `block(kind, name, counter)`), with the limits (`name_max`, `bytes_max`, `int_bound_max`) and their reasoning. Writes the cross-language vectors (`packages/vectors/random_vectors.json`) that every SDK passes; `docs/internal/decision-handler-random.md` |
| `src/dte/handler_dispatch.zig` | `HandlerDispatchType(Operation, Message, Status, HandleResult, handlers)` — PrefetchCache and comptime dispatch to a project's native handlers, derived from the scanner's table of them (`handlers` in the project file: per native operation, its four phases, each the function under its annotation in any file and under any name, a skipped `[handle]` `null`); `examples/ecommerce-zig/project.zig` binds it for the reference app |
| `src/dte/handler_dispatch_test.zig` | `HandlerDispatchType` over a `handlers` table as the scanner writes it (`testdata/binding/`): functions named otherwise than their phases, one operation across four files, two in one file, a skipped `[handle]`; what runs is what the table binds |
| `src/dte/testdata/binding/` | The fixture those tests and the scanner's test of the table read: handler files written as a developer writes them (`split_*.zig`, `pair.zig`), their project (`prelude.zig`), and the table the scanner writes over them (`handlers.zig`) |
| `src/dte/project.zig` | The types of a project's generated tables: `RouteType(Operation)`, `PrefetchSpec`/`QuerySpec`/`ParamSpec`, `routes_check`, `worker_timeouts_check` (each worker's timeout, `worker_timeouts_ms`, in range and whole ticks), `worker_failures_check` and `worker_operations_check` (each worker's failure operation and the operations its body names: operations of the project, mutations, not a worker, not a cron) and `cron_intervals_check` (each cron's interval, `cron_intervals_ms`: in range, whole ticks, at most `crons_max`, no route, a prefetch the server runs), and `operation_statuses_check` (each operation's statuses, `operation_statuses`: `ok` once, none twice, none for a worker). The project file imports nothing from the framework; its tables are functions that take these types |
| `src/dte/bench.zig` | Micro benchmarking harness — smoke/benchmark dual mode, matches TB's testing/bench.zig |
| `src/dte/migrations.zig` | The project's tables against the database's record: the limits, `Schema` (what the project file gives), what a database is to this server (`state_read`, `check`), every refusal in words (`refusal_write`), a migration as one transaction with its record (`transact`), its authorizer, and `script_apply`, which the build runs too (`Purpose.build` also refuses what SQLite does only on an empty table). Given a connection: does not know the storage |
| `src/dte/database_lock.zig` | One server per database: `flock` on the database's own file, opened before SQLite opens it and closed after, close-on-exec, tried for a second; a second hard link refused; `refusal_write` names the server that has it |
| `src/dte/database_files.zig` | `Watch` — once a tick, whether the names of the database, `-wal` and `-shm` still lead to the files the server has open, and whether one became smaller than what was saved needs (`Trouble`: gone, replaced, smaller): three `stat` calls and one read of 32 bytes, the rest from SQLite's own memory |
| `src/dte/database_copy.zig` | The database written into one new file: SQLite's backup in one step, checked and synced under another name (`Unfinished`), then named and never over a file (but a copy that waits, over the one it is made again of: `finish_over`); what a copy that waits says it is, read with nothing written (`put_back_as_read`); the table of workers that had not finished (`Workers`), written by a backup and a rescue and taken out by a restore |
| `src/dte/stdx/part.zig` | `Part`: one part of a list divided over machines (`2/3`), by the item's place in the list. For test-project in CI: the runner takes its part, `SharedCheck` (`build.zig`) checks it ran, `tidy.zig` that the workflow starts every part |
| `src/dte/stdx/panic.zig` | A panic or a fault stops the program within 5 s (`write_max_s`): a trace of the frame pointers, bounded, and alarm(2) behind it. In place of Zig 0.14.1's handler, whose trace on aarch64 Linux may never end. A root file takes it with `pub const panic` and `faults_install`: the server, the CLI, the fuzzers, `wal-replay`; test binaries have Zig's. `docs/internal/decision-panic-stops.md` |
| `src/dte/panic_test.zig` | It, in child processes: a panic, a fault, a panic in a panic, a broken stack, a full pipe, a lock held; on aarch64 the first fails with Zig's own handler |
| `src/dte/sqlite.zig` | The one import of SQLite's header, its error message, and `fault_of`: which of six causes a fault of the file or its disk is (full, locked, not writable, damaged, not a database, the disk), told from the extended result code and the system's error |
| `src/dte/disk.zig` | The disk under the database: the room that has to stay free (`free_min`, 64 MB) and the room at which a server that ran short saves again (`free_resume`, 128 MB), with their reasoning, the room there is, and who holds a file's lock (`holder_find`, from /proc/locks) |
| `src/dte/authorizer.zig` | What a handler's SQL may not do: `denied`, one function for the server's authorizer (`authorize` in `storage.zig`) and the build's (`annotation_queries.zig`), and what shows only when it runs, that it asked for the time or for randomness (`open`: the connection's watched clock; `functions_replace`; `refused`). A worker's SQL may ask |
| `src/dte/authorizer_test.zig` | Its tests on the server's storage: every form of `'now'`, each function by name, defaults and triggers, and SQLite's own list of functions that are not deterministic |
| `src/dte/storage.zig` | `SqliteStorageType(schema)` — SQLite backend with ReadView (prefetch) and WriteView (handle), prepared statements, WAL mode. Holds no tables of a project: a project's schema is a parameter (`examples/ecommerce-zig/project.zig` gives the shop's; null, for tests, makes no table and refuses nothing). A start opens it in steps (`open`, `check`, `settings_begin`, `migrate`, `ready`; `init` does all), with the log opened between them. Its tables of its own are the log's row (`LogIdentity`: lineage and marker), `framework_revoked` (`revoke_write`, `revoked_read`, `revoked_load`), and the packed files' two, `framework_pack_key` (the random key their names are signed with, made once) and `framework_packs` (each file a save has named) (`packs_create`, `packs_begin`, `pack_claim`, `pack_claimed`). For live updates: the tables each statement reads and writes, from SQLite's authorizer (`TableSet`, `TableNames`, 63 names and a shared bit), the commit that last wrote each table (`Commits`, moved after COMMIT returns), and `changes_check` once a tick (writes outside a transaction, and `PRAGMA data_version` for writes from another program). The reads of a tick are held at one state of the database (`reads_hold`: a statement of its own stopped at its row, so that a query takes no lock of its own), let go before every transaction and write, at the mutation turn, at the tick and before the server waits (`reads_release`, `docs/internal/decision-reads-hold.md`) |
| `src/dte/statement_cache.zig` | The prepared statements of the SQL a sidecar sends, kept by their text and by whose SQL they were prepared as. One runs at a time; however it ended it is reset and its parameters cleared. Whether a statement was found or prepared may only be a matter of time (tests: `statement_cache_test.zig`) |
| `src/dte/set_associative_cache.zig` | TigerBeetle's set-associative cache (`src/lsm/set_associative_cache.zig`), which holds the statements; what differs from it is said at its top |
| `src/dte/processor.zig` | Whether the server has one processor and no more (`one`, read once at the start), and giving it up (`yield`): with one, `main.zig`'s loop yields after a look that found nothing, as the handlers' process does (`src/sidecar_core.zig`, `look_empty`); with more, one branch |
| `src/dte/sqlite_memory.zig` | Memory SQLite frees is kept by the C library for the next statement, not given to the system and fetched again |
| `src/dte/html.zig` | HTML rendering primitives — `raw`, `escaped`, `uuid` building blocks used by handler render functions |
| `src/dte/supervisor.zig` | Sidecar process supervisor — spawn, monitor, restart. Each command is the server's child itself, its group's leader, so that its reap proves the death of the process that maps the shared memory; beside it the server forks a watcher, its second child, which joins the group, and only then lets the command execute (a byte on a pipe), and kills the group when its socket to the server closes (the server's death, however it dies) or the command exits (`OS.spawn`); the server reaps both, so a server that is PID 1 is left no zombie, and kills the group when the watcher ends alone (`reap_try`); the reap tells how the command ended (`Exit`: a start that failed is logged with its command, and its exec's errno). Each process is started with an id of its own (`FRAMEWORK_PROCESS`, random); `kill_process(id)` kills the group of the process the server gave up on, and its leader by its pid, while that leader, the supervisor's child, is not reaped, and signals nothing for one reaped; the reap looks at an exit without reaping it (`OS.exit_peek`, waitid `WNOWAIT`), kills the group while the zombie pins its number, then reaps. `restart` replaces every process (`sidecars-restart`: kills each not killed yet, starts each at the tick after its reap, no backoff); `shutdown` kills each group and reaps it (SIGKILL, as Vortex's `LoggedProcess.terminate`). A process that exits before it paired (`notify_paired(id)`, from main.zig) and was not killed failed to start: the next start backs off, doubling up to 5 s. `SupervisorType(OS)`: its process calls (spawn, exit_peek, watcher_exit_peek, reap, signal_group, id_draw, SIGCHLD to its default) are the OS's, `OS` in a server, a table of processes in a test (`OSTest`; the simulation's `sim_os.zig`) |
| `src/dte/first_start.zig` | `FirstStart` — when a server that was just started accepts its first connection: at the first ready process; stopped at 30 s, or, in development, accepting at the first failure or 10 s. A pure state machine main.zig asks once a tick of the start's wait (`start_wait`), before the migrations (`docs/internal/decision-first-start.md`, `decision-start-order.md`) |
| `src/dte/stop_wait.zig` | `StopWait` and `ServerStopWaitType(Server)` — a stop that answers what the server holds (`docs/internal/decision-stop.md`): the limit (`stop_wait_max_ms`, 5 s, the time of a CALL) and the pure machine main.zig steps once a tick (`step`: wait, or stop when no connection is left, at the limit or at a second signal). The server's side: `begin` (no caller accepted, `Server.stopping`: no worker's run, no operation a run named and no cron starts) and `tick` (live pages ended; connections with no byte of a request let go once their grace is over, `stop_idle_grace_ms`, 100 ms, `Bounds.stop_let_go`); every answer during the wait ends its connection (`Bounds.stopping`). Writes nothing; a kill during it is a crash |
| `src/dte/supervision.zig` | `SupervisionType(Server, Supervisor)` — the wiring between a server and its supervisor, run by main.zig and by the sidecar simulation's harness: the server told of each process started and reaped before it runs again, the pairings told to the supervisor, the server's kills carried out by id (`kills_carry_out`), `sidecars-restart` (`restart`) |
| `src/dte/admin.zig` | The admin socket, `/tmp/framework_admin_<port>.sock`: its commands (`start_trace <bytes>`, `stop_trace`, `sidecars-restart`, `sidecars-status`, for `dev`; three more for `kissly benchmark`; `command_parse`), the server's side (`Socket`: up to 4 clients at once, each answered on its own) and a client's (`request`) |
| `src/dte/reference_given.zig` | The header `Benchmark-Reference` that `kissly benchmark` adds to a request, and how a server reads it (`read`). Taken only by a development server with the published key that was told so (`ServerFailuresType.references_give`) |
| `src/dte/start_failure.zig` | The file a sidecar process that cannot start says why in (`FRAMEWORK_START_FAILURE`, beside the socket): made at each start, read at its reap; the supervisor says one reason once (`failure_say`), and in one line a minute |
| `src/dte/write_places.zig` | Where each `db.execute` of a sidecar's [handle] is written, for a save that failed: the list the build leaves in `framework/run/` (`line_write`), a line for each SQL text of each action, looked in only after a failure (`find`); what is not found has no place |
| `src/dte/trace_writer.zig` | Size-limited trace writer — wraps a file writer, stops at byte budget |

### Application: the binding (`src/`) and the shop (`examples/ecommerce-zig/`)

The shop (`examples/ecommerce-zig/`) is the **native Zig reference implementation**. `examples/ecommerce-zig/handlers/*.zig` is its handler set, scanned into `examples/ecommerce-zig/generated/manifest.json` + `examples/ecommerce-zig/generated/project.generated.zig` (operations, statuses, routes, server-side queries, native handler table) by the canonical CI scan. `examples/ecommerce-zig/project.zig` is the shop's root file; `src/app.zig` gives its generated names the framework's types. The shop is compiled as a module of its own, `project` (`project_add` in `build.zig`). Its files name the framework only as `@import("host").dte` (the root file of whichever binary it is compiled into, which declares `dte`), and everything else names the shop only as `@import("project")`. No file of one side imports a file of the other by path: a file cannot be in two modules. The shop's own tests run in a binary of their own (`shop-test`, part of `zig build unit-test`), where the shop is the root module and the server (`src/main.zig`) is the module it is compiled against. It doubles as the reference for benchmarks and simulation tests.

`examples/first-app/` is the app `docs/guide/your-first-app.md` and `pagination.md` build from the scaffold (`templates/ts`): the code in those guides is taken from it, which `docs_check.zig` checks, and `test-project` runs it. The scaffold and it are what people copy: keep them small. The scaffold's page is not live: its action's `render` sends back the list. A test that needs a live page adds one (`project_tests_check_pages.zig`, `watch_page`). `examples/first-app` makes its page live, as people watch each other's votes.

`examples/first-feature/` is the feature `docs/guide/start.md` adds to the scaffold, held and run in the same two ways. Its page is not live, and its action's `render` sends back the piece it changed: that is the default the guide teaches (owner, 2026-12-28), and `// live` is for other people's changes. `docs/guide/start.md` is the guide's index too: it names every page, with its words, and `docs_check.zig` holds it to that (`start_check`) and the short pages to their budgets (`word_budgets`). The plan of the guide's sections: `docs/plans/guide-sections.md`.

`examples/recipes/<name>/` is the app of one recipe of the website (`site/docs/recipes/`): the page's code is taken from it (`docs_check.zig`, `recipes`), and `test-project` uses it in a browser.

`examples/ecommerce-ts/` is **the example**: the shop as a user of the framework writes it, in TypeScript over the sidecar. It grows with each feature (every lifecycle lands in the TypeScript SDK first; its three workers exist only there), and it is the end-to-end test of the SDK: `zig build test-project` runs it with the real sidecar, and the sidecar simulation (`test-sidecar`) is compiled from its generated project file. It scans via `kissly build` into its own `framework/` directory — it does not touch `examples/ecommerce-zig/generated/` — and `kissly build` compiles its own server there (`framework/bin/server`, not committed).

The two shops are not kept in sync (owner, 2026-12-10). Each owns its schema, handlers, routes and HTML; the Zig shop holds only what its tests and benchmarks use, so a feature added to the example is not written again in Zig. What must be the same between native and sidecar is the framework's behaviour, and framework tests prove it. See `docs/internal/decision-two-shops.md`.

A user of the framework sees "action" (`action.<name>(id, data)`, `ctx.action`, build errors, the guide); the source, the wire, the log, the manifest and the failure record say "operation", the same thing: `docs/internal/decision-action-at-the-edge.md`.

An application's own business rules go in its schema (CHECK, UNIQUE: a write that breaks one rolls its operation back, recorded with the constraint's name) and in `assert`s in its handlers; commit-time invariants, triggers and the rest were explored and not built. See `docs/internal/decision-application-rules.md`; for users, `docs/guide/rules.md`.

**Entry & module roots**

| File | Role |
|---|---|
| `src/main.zig` | Entry point, GPA for init, CLI commands (create/start/trace/reset/backup/restore/failures/replay), RunState event loop, the admin socket's commands (`dte/admin.zig`: the trace toggle, `sidecars-restart`), the supervisor's wiring (`dte/supervision.zig`: starts and reaps told to the server, kills by id, pairings; SIGTERM and SIGINT), runtime log level filtering |
| `src/pack_start.zig` | What a start does about packed files, when the application has any: the bucket of `--pack` with its key from the environment, or the folder `<db>.packs` in development, or a refusal; the bucket asked one question before the site opens (address, key, and how far the clock is off); no core dump once a bucket's secret is held |
| `src/commands.zig` | The main help of both programs, made from one table: each command, the form of what is typed and what it does, in the order of what a person is doing. A command that is parsed and has no line does not compile |
| `src/server_arguments.zig` | The server's commands and flags: the structs `stdx.flags` parses, and the hand-written `--help`. Apart from `main.zig` so the reference page is written from them |
| `src/cli_arguments.zig` | The same for the CLI (`cli.zig`): `new`, `build`, `dev`, their help, and the names of the server's commands it passes on |
| `src/arguments_gone.zig` | The commands' arguments that are gone, each with what is written instead: asked by both programs before the flags are parsed, so that an old command line is refused with the new one. No old spelling is read |
| `src/project_guide.zig` | The guide in a project, `framework/guide/`: `docs/guide/`'s pages, which the CLI carries (`guide_pages` in `cli.zig`; tidy refuses a page that is not listed), written by `new` and every build, only where they differ, and a page of an older version deleted. `templates/ts/AGENTS.md` is written by `new` alone; `docs_check.zig` holds each word it puts between backticks to the code, and each word of the pages it opens for a level (`docs/guide/level-*.md`, `agents_pages`). A message to a developer names a page as `framework/guide/<page>` |
| `src/project_root.zig` | Where a project is: the nearest folder upward with a `.framework` file. Both programs go there before a command runs (`enter`), so every path counts from it |
| `src/dte.zig` | kissly public module root — re-export hub, vsr-style |
| `src/app.zig` | The binding for any project: derives `Operation`, `Status`, `Message`, `Storage`, the route table, the workers' timeouts (`worker_timeout_ticks`), their failure operations and named operations (`worker_failures`, `worker_operations`, `is_submitted`, `has_workers`; the project's limit is `route_body_max`, and a project with a worker's `body_max` is sized for its failure operation's data, `worker_failure_body_max`), the crons (`crons`, `cron_intervals_ticks`, `is_cron`), the live operations (`is_live`; one with a Zig handler is refused at compile time), the browser engine's build and pages (`engine_build`, `engine_page`: the seam the build fills, from the project file; a page of the engine is a sidecar's GET) and handler dispatch from the project's generated names, and wires them to the framework's comptime interface. Knows no particular project |
| `examples/ecommerce-zig/project.zig` | The shop: root of the reference app's project. Passes the scanner's generated names on, gives the shop's body limit and schema, and exports what the reference tests name (`message`, `sql`, `fuzz_messages`) |
| `examples/ecommerce-zig/prelude.zig` | Handler prelude — single import for everything a handler needs |

**Domain types & data**

| File | Role |
|---|---|
| `examples/ecommerce-zig/message.zig` | The shop's types: Product, ProductCollection, OrderRequest, …; binds the framework's `Message` to the app's operations and body limit; MessageResponse |
| `src/state_machine.zig` | `StateMachineType(Storage, Handlers)` — prefetch/commit pipeline, HandleResult, transaction boundaries; `resolve_identity` (a request's cookie to its visitor and user, or a new visitor; a session past 30 days, stamped ahead of the clock or revoked names nobody), the revocations' cache and the revoke's write, commit and sign-in stamp (`revoke_cutoff`, `revoke_write`, `revoke_committed`, `sign_in_stamp`); `now_us` and `now_ms`, the server's clock as of the last tick (an operation's time is its slot's, not this), and the mutations' times: the next one's (`mutation_issue`), the last committed one's (`mutation_committed`), the lead over the clock (`mutation_ahead_us`), and where a start takes it up from the log (`mutations_resume`) |
| `examples/ecommerce-zig/sql.zig` | Shared SQL constants — single source of truth for write statements (INSERT/UPDATE per table) |
| `examples/ecommerce-zig/handlers/*.zig` | Per-operation handlers (23 of them) — `route`, `prefetch`, `handle`, `render` annotations scanned into `examples/ecommerce-zig/generated/project.generated.zig`, whose `handlers` table binds each phase to the function under its annotation |

**Sidecar & process lifecycle**

| File | Role |
|---|---|
| `src/zig_sidecar.zig` | Zig sidecar benchmark — measures pure IPC overhead (separate build target) |
| `src/sidecar_core.zig` | The core as a library, what a sidecar in any language links (`libsidecar_core.a`, `packages/core/sidecar_core.h`): `shm_process.zig`'s `Core` behind a C boundary, with what a process needs around it: opening by the server's environment (`open`, `ready`) or by a region's name (`open_region`), at most `cores_max` (48) cores in a process, an adapter's own buffers as frames (`frame_open`), the sleep in the core or in the adapter's loop (`wait`, `wait_arm`, `wait_descriptor`), the idle rule. An argument that cannot be right is `invalid`; always built ReleaseSafe; no C library linked, and no name shown but `sidecar_*`. The header says each call's rules; it is written from these types (`header_write`) and checked against the committed file. `docs/internal/sidecar-protocol.md`, "The core as a library" |
| `src/archive_names.zig` | Reads the symbols of `libsidecar_core.a` (`zig build test-transfer`) and, with `--addon`, of each `shm.node` (`zig build native-addon`), and fails on a name shown or needed that is not expected |
| `src/sidecar_core_planted.zig` | The same library with one fault planted at a time (`sidecar_planted_set`, `shm_process.Planted`), linked only into the transfer test's second client |
| `src/transfer_driver.zig` | The transfer test, `zig build test-transfer` (`test-transfer-full`: five million messages): the server's bus and worker dispatch against processes in C over the header (`packages/core/test/transfer_client.c`), every byte computed from the request id on both sides and compared; then every fault, one at a time, each caught the way its scenario names (`scenarios`), and `open`'s refusals |
| `src/data_folder.zig` | A site's data folder: the names of the files in it, and why a start or a `create` refuses it, asked before SQLite is opened: not there, no database, what is left of a deleted one, inside the project, in memory or on a network, another user's, an empty file, not writable, under 64 MB free. `files_private`: 0600 |
| `src/start_command.zig` | The command that runs a site, whole, as `create` and `restore` say it: the program by the name it was run by, the folder as one word of a shell's; a trial's on a port and with a bucket of its own |
| `src/start_address.zig` | `start --address`: read (an IPv4 or IPv6 address; none only with `--development`, which is then 127.0.0.1), refused in words, and the start's line that says where the server listens and who reaches it (`docs/internal/decision-start-address.md`) |
| `src/start_refusal.zig` | Why a start is refused, or ended because the handlers were not ready in its time (`handlers_late_write`): refused for its `SECRET_KEY` (none, the development key, another size; `--development` needs none), for the folder it is run in (the SDK's program is not there, and the command is certain to run it from there), or for its port |
| `src/trace_file.zig` | A trace's file, made in the server's working directory, and why there is none: the folder, the system's words, what to do |
| `src/create_command.zig` | `kissly create --data=<folder>`: the database made whole under another name, synced, then named, never in the place of a file. `create_development`, for `dev` |
| `src/reset_command.zig` | `kissly reset`: under the lock, a database that says it is development's (`dte/data_mark.zig`) is marked "resetting", then the log, SQLite's two files, the packed files of names of ours and, last, the database are deleted, each printed by its full path. A site's, an unmarked and an unreadable one are refused; one that was stopped is finished |
| `src/reset_power_test.zig` | A power cut after each step of a reset, and of the database `dev` or `create` makes next: a whole database that says what it is, or none of it |
| `src/rescue.zig` | A running server whose files were taken away: the database written out of what it holds open to `site.db.rescued-<time>`, tried every two seconds for as long as it fails; for a file cut in place, no copy but the note `.overwritten`. `docs/internal/decision-database.md`, "A server that lost its files" |
| `src/backup_command.zig` | `kissly backup --data=<folder> <file>`: one moment of the database, while the site runs or not, with the workers its log says had not finished |
| `src/restore_command.zig` | `kissly restore --as=<site\|trial> --data=<folder> <file>`: under the lock, the copy made whole and told what the operator said it is (the site, or a trial that never erases a file older than its restore; no default), what was there moved aside together, then the copy given the name and a lineage of its own; its note (`.restore-from`) lets it be stopped at any step. The folder's lock keeps two restores apart. A copy that waits (`.restored`) is ended with its own word, or made again of itself with the other |
| `src/start_runs.zig` | What `--run=<names>` and the database's word make of a start (`read`): a site and development data run everything and refuse `--run`; a trial, and a database put back with no word, run the names. The refusals (`run_unknown`, `run_twice`, `run_empty`, `run_on_site`, `trial_unread`), what a trial's start says (`said_write`) and what `restore --as=trial` says (`restore_said_write`), with the project's crons and workers by name. Its own file because `main.zig` holds no texts of a rule |
| `src/annotation_scanner.zig` | Annotation scanner — emits `project.generated.zig` (with `worker_timeouts_ms`, `worker_failures`, `worker_operations`, `cron_intervals_ms`, `live_operations`, `prefetch_keys`: each operation's prefetch keys in order, the names of a CALL's row sets, `operation_statuses`: the statuses of each handle) + `manifest.json` (with a worker's `timeout_ms`, `failed` and `operations`, a cron's `every_ms`, a route's `live`) from handler annotations |
| `src/annotation_code.zig` | A handler file's two texts, and who reads which: its `content`, as it was read (`FileRecord`: diagnostics, tree readers, the copy that runs), and its `code` (`CodeRecord`: every check that reads text), as long and with the same line breaks, with what each regular expression holds blanked (`code_read`, by tree-sitter's grammar, once, when the scan reads the file) |
| `src/annotation_binding.zig` | The function under an annotation, read once by the scanner's walk (`declaration_parse`): its name and its header and body as spans of the file (`Binding`), which every check of a phase's code reads; why a declaration is refused (`Refusal`: not a function, not exported, type parameters, no body, a value not a function, an arrow with no `;`, an arrow that returns one, a return type in braces), the one comment rule (`comment_refused`: under an annotation only its directives, `phase_directives`), and the phases each kind of operation has (`operation_kind`, `phase_need`, `phases_check`). Its own file because the scanner is near the blob limit |
| `src/annotation_body_checks.zig` | The scanner's checks that read a handler's body as code (the body and header spans of its binding), and the token reader they share (`CodeTokenIterator`): every use of `worker` (`worker_uses_check`) and of `action` (`operation_uses_check`: only `action.<name>(` in a worker's body; the old name `operation` imported from the SDK is `operation_renamed`), a worker's SQL one literal and a SELECT (`worker_reads_check`), `handle_may_write`, what a sidecar handler may not be or call (`declaration_async`, `nondeterminism_check`), what a sidecar's `prefetch` may be (`prefetch_declared`). Its own file because the scanner was near the blob limit |
| `src/annotation_size.zig` | A project held to the limits of its size (`protocol.zig`, "A project's size") at the developer's own line, before any Zig is compiled |
| `src/annotation_handle_checks.zig` | A sidecar's `[handle]` read as statements, in one walk (`handle_read`): its own returns and the literal status of each, no refusal after a write, each write's rows, and that it ends by returning (`return_missing_check`). A render is read by the same walk (`render_read`): its own tests of `ctx.status` |
| `src/annotation_render_checks.zig` | A render held to its handle's statuses both ways: it covers each one returned (`render_status_missing`) and tests for no other (`render_status_unreturned`). A Zig render's arms are read by patterns, for the first alone |
| `src/annotation_handle_end.zig` | Whether a handle's body returns on every path (`body_ends`), read from its own words with a stack of open statements, no recursion: `if` needs its `else`, `switch` its `default`, `try` its `catch`; a loop never counts |
| `src/annotation_get_writes.zig` | A GET only reads: a route matched as a GET whose handle writes, dispatches or returns a `session` is refused where it does, the `// match` beside (`get_writes`); live routes too |
| `src/annotation_database_use.zig` | A `db` stays in the function it is given to: in a TypeScript or JavaScript [prefetch] and [handle], read as a syntax tree, the second parameter is named `db` (a handle's `db_not_named`, a prefetch's `prefetch_parameters`) and is only the receiver of a call made there (`db_not_called`), one that `annotation_sql.zig` has read (`db_call_not_read`); what only follows from the mistake is taken out of the errors. A worker's `db` is held to it by `worker_reads_check` |
| `src/annotation_row_as_list.zig` | A `db.query`'s one row used as a list, `ctx.prefetched.<name>.map(...)`: refused where it is sure (`query_used_as_list`) |
| `src/annotation_statuses.zig` | The project file's table of each operation's statuses (`operation_statuses`) |
| `src/annotation_audit.zig` | What the code says for the list an auditor reads (`facts_of`): statuses, workers, every `assert` by file and condition (syntax tree, by its imported name; one handed on as a value is said as unread), the schema's constraints, the columns with the values their `CHECK` lists, the statuses every return of which keeps its writes (`statuses_kept`), and who writes, deletes or reads what, asked of SQLite's authorizer on the project's own schema, so triggers, cascades and views are in it. A statement is asked about twice, without foreign keys and with them (`statement_record`): what only the second reads is read through one. Handed to `check`'s program as a file (`src/audit_facts.zig`) |
| `src/annotation_plans.zig` | How each query finds its rows, for the list's `query` lines (`read`): each statement of a sidecar's [prefetch], [handle] and [worker], by the name the code gives its answer (`name_given`), planned by SQLite (`EXPLAIN QUERY PLAN`) in two databases made of `schema.sql`'s objects alone (`copy_open`: no rows, no ANALYZE; the second with its indexes made the other way round) and with values for the parameters SQLite plans by (`dependents_of`, `trials_same`). A step of a plan is read whole or the statement is `NOT KNOWN` (`step_read`); SQLite's words are pinned in `annotation_plans_test.zig` |
| `src/annotation_write_places.zig` | The text of the list of `dte/write_places.zig`: each `db.execute`'s SQL as the SDK sends it, its line and column in the developer's file, one text's places in a handle said together |
| `src/check_audit.zig` | What the tests of `check` reached: statuses and `given` from each test that passed, the asserts that ran (each handlers' process writes their places to a file of its own, `FRAMEWORK_ASSERTS_SEEN`, `packages/ts/src/assert.ts`), and the steps of the columns with listed values, by replaying the test's log into a database in memory and comparing the rows after each entry; at the end it must hold what the test's own does. Of a worker's `given`, the fields whose value the worker's row held in two columns each time a test stated it (`given_look`, `finish`) |
| `src/check_audit_list.zig` | The list as text, `audit.txt`: its lines (`lines_make`), and what of it waits for a person (`compare`): a step the accepted list lacks (`step_new`), and what it has as reached that no test reaches (`reach_lost`). While either waits the list is written all the same, with those lines marked `NOT ACCEPTED` (`text_waiting`), and read so by the next run. A line says how little was seen: `reached by` (a list written as `tested by` is still read, `marks`), `, once`, an `assert` that `ran in`, a field `NOT TOLD APART`, a worker's end that nothing follows (`ends_silent_make`), and a worker the clock asked for that tests `left running` (`Seen.left`, from `check_run.zig`'s `workers_left`). `check_main.zig` (`audit_keep`) writes it, after a run of all the tests that passed |
| `src/check_packs.zig` | What `check` says of packed files at the end of every written test and random run (`look`): a row that still names a deleted file, and a kept file that no row names and no worker holds; read from the run's own database, every text of every table of the project's |
| `src/check_random.zig` | The requests `check` makes up once every test has passed (`Random.check`): 32 runs in eight forked processes (`lanes_run`), what counts as a mistake (`mistake_of`: the application's causes, a process that ended, an answer that differs), each shortened (`Shorter`), written to `framework/check/found/` and shown as a test that failed; those found before played first (`found_files_play`); the report of what was never sent or reached, and of the endings no run gave a worker (`report_endings`). `docs/plans/check.md`, "What the first version does". A test in `framework/check/found/` is deleted or written over only when it is the copy of what `check` wrote (`found_own`, `framework/check/found_written/`); one a person changed is kept, and refused with its line when it cannot be read (`found_refused`) |
| `src/check_random_inputs.zig` | What the written tests teach: each action's requests as templates, and which key of which table each place of them names, learned from the rows before and after each request. The one place inputs come from |
| `src/check_random_steps.zig` | One run's steps from one seed (`Generator`): weights of its own, ids of rows there are, gone or another table's, rows made first for what needs them, numbers near the rows' and the `CHECK`s', a `let` for what the server made, a `packs` for a place that names a file in a test; a worker's end (`worker_end`): the first of its kind as the run was dealt, each after it the next of its endings; a worker followed on its row (`Pursuit`): requests about it while it runs and then its end (`late`), requests about it after its end and, asked for again, a second end (`twice`); a request sent again (`request_next`, `sent_overtaken`): the last one, one whose row a later request wrote to, the one that asked for a worker after its end; a run's quiet end (`quiet`): what still runs is ended, then the crons' time passes once, a named one with a test's data and the run's ids; each cron made late in the second half of a check's runs (`late_dealt`, `crons_late`: a `runs late` step each, within the wait a server's schedule has) |
| `src/check_random_endings.zig` | How the runs end the workers their requests ask for: each worker's endings (`threw`, `no answer`, `timed out`, and each named action a test ends it with), made once before the runs (`Endings.make`), and the one each run gives first (`planned`), dealt in turn so that every ending is planned and not left to chance. Pure |
| `src/check_random_tables.zig` | What it reads of the run's database: the keys, the numbers and lists of the `CHECK`s, the rows |
| `src/check_random_less.zig` | What is left of a run when parts are taken out, pure: the steps that still stand (`steps_standing`), a request with one part less (`json_less`) |
| `src/check_random_fuzz.zig` | Fuzzer of the steps, against a stand-in for a project: every run is a written test the parser and `check_before.zig` accept, the same seed gives the same, and played again with other ids and codes of the server's each step does what it did |
| `src/check_names.zig` | The names a refusal's help may give: the project's own actions, statuses, workers and pages, never the shop's (`Names`, `of`) |
| `src/check_data.zig` | Data of a test that is not JSON, pure: the first character that is wrong, and in words why (text without quotes, single quotes, a comma too many) (`wrong`) |
| `src/check_printed.zig` | What a handler printed in the step a test failed at: its CALLs given again to one process whose output is kept, bounded, shown as `= printed:` (`Printed`) |
| `src/check_again.zig` | Each CALL of a run given again, the last first, to another handlers' process: its answer must be the same bytes. Written tests too |
| `src/check_shown.zig` | A `hides` whose text no test shows, pure: the texts of `shows` and `hides` read line by line from every file of `tests/`, played or not (`test_add`, `list_add`), and the refusal (`refuse`, `error[hides_unshown]`). A shown text that contains the hidden one counts, white space as on a page |
| `src/check_units.zig` | The project's own tests of functions, run by `check` (`unit_tests` in `.framework`, read by `project_settings.zig`; no test tool is known here): run after the written tests, whatever they came to, in a process group of its own that is killed at the end, at five minutes and when `check` is stopped; the end of its output kept; how many tests ran read from what it prints, since a tool that finds no file ends well; the summary's line (`Units.write`) |
| `src/check_lists.zig` | Lists of steps (`tests/<name>.steps`, `ann plays sign_in {...}`), pure: found by name (`find`, `nearest`), the values their steps use (`values_used`), and `expand`: a test with each list's steps in the place of the line that plays it, `they` made the person, the values written as JSON, SQL and a path write them, its `let`s under names of their own. Whatever comes after has only steps, each with the line that played it (`Step.played`) |
| `src/check_kept.zig` | Rows kept from before a rule changed, which a test begins from (`from kept/0001_january.sql`, the file `tests/kept/0001_january.sql`): what is refused of a `from` and of its file before any test runs (`Files`, `from_check`, `rows_check`: bounded, checked as text, tried on a database in memory), what is said of a later migration that fails on the rows (`failed_write`), the database of a test's replay (`storage_init`), and the writer of such a file from the database a test left (`rows_write`, `keep_refused`; `kissly check --keep=<file>`). The loader is `dte/migrations.zig`'s `migrate_kept`: migrations up to the file's number, the rows under an authorizer that lets through INSERTs of written values into the project's tables (`authorize_rows`), then every later migration; `dte/migrations_kept_test.zig` |
| `src/project_tests_check_kept.zig` | End to end, in `test-project`'s binary: `--keep` writes a scaffolded project's rows, a migration is added and a test begins from them; each refusal of the file, of a `from` and of `--keep`; a later migration that does not run on the rows. And the application of `gaps/old-rows`, which the guide's page shows: right it passes, wrong it fails in the one test that begins from January's rows |
| `src/check_pages.zig` | The pages of a written test (`ann opens /orders`, then `clicks`, `types`, `sees`): a person's open page runs its own code and the engine's in another process (`packages/pages`), started by the first test that opens one. Here is that process's network and clock: each request a page makes is given to the simulated server with the person's cookie (`request_serve`), a live page's stream is a connection of its own whose pages are delivered at the end of the step that caused them (`rest`, `sim_project.streams_turn`), a navigation opens the answer (`navigate`), a timer fires when the test lets its time pass (`timer_ticks`, `time_told`). What a press sent against the step's `->` lines (`sent_check`); a script that threw or a page that used what jsdom has not fails the step (`step_failure`: "not tested here"); a failure's `sent` and `reports`. A script that never ends (30 s), a program that ends or answers what it cannot, and time that stops too often for open pages (`time_stops_max`) fail the step in words (`error_words`); the process is then ended and the next test starts another (`Process.ended`) |
| `src/check_pages_install.zig` | Whether a test this command plays opens a page (`wanted`, by their text: the tests named, or all, and every list of steps), and what the CLI then writes to `framework/pages/`: the program of the pages and, by `npm ci` from the committed lockfile, jsdom. Installed again only when the lockfile the CLI carries is another |
| `packages/pages/src/pages.mjs` | The page process of `check`, node on jsdom (pinned 31.3.0; `check` alone, never a running site): one JSON command a line, one answer. It moves nothing by itself: requests, navigations, timers and what is random are `check`'s. Holds a page to its response's Content-Security-Policy (no script written in the markup, no `eval`). `page_code.mjs`: what a press, a typed text and a look are, run inside the page. `lacks.mjs`, `lacks_names.json`: what jsdom has not, said when a page uses it (a page that only has it is tested). A thread ends the process when the one that started it is gone. `test/pages_test.mjs` (`zig build test-client`) |
| `src/check_worker_code.zig` | A worker's own code under `check` (`--workers`, given by the CLI): the first step of the tests that ends a worker gives its id, data, time and database (`Runs.step`, from `check_run.zig`'s `worker_end_play`); a forked process (the stand-in, `check_worker_standin.zig`) runs it against each way a service fails, its queries relayed to the test's database (`worker_ask`); a run is kept in `framework/check/workers/` and not made again while its key (`key_of`: every file of the project within bounds (`Project`), node, the project's build, the test's path and what it gave, the timeout) and its queries' answers are the same (`Kept`); `finish` writes `workers.txt` and the one line, and fails `check` only for a section's failures. A machine that cannot hold a process: one note, nothing run (`refusal`) |
| `src/check_worker_sandbox.zig` | The process a worker is held in, Linux only: a user, network, mount and process namespace of its own with loopback up (`enter`); every file read-only but a temporary folder in memory, the project's `.env` files empty, names asked of the stand-in (`files_hold`); every process of it killed with the run (`processes_kill`); a seccomp filter on the worker that hands each `connect` to the stand-in (`filter_install`), which reads where it was meant for and connects the socket itself to its own listener (`Notifications`: no address is checked and then used by another); Unix sockets refused, `io_uring` unavailable. `Refusal`: why a machine cannot, in words |
| `src/check_worker_standin.zig` | The stand-in for every outside service, in the forked process: one loop over the listeners, the name questions (every name one address), the notifications and the worker's process; reads each request (`head_read`, `BodyReader`: HTTP with a length or in chunks, a long body counted and its first bytes kept, `Expect: 100-continue` answered; or the name a secret connection asks for) and answers by the case (`Case`: cut, no answer, 500, 400, 402, empty 200), each try in a process of its own (`play`, the second a second later); tells the process when nothing is on its way, so that its clock jumps (`quiet_say`); a run whose timeout passed is `hung` when still running `stop_grace_ms` later by the machine's clock, one that takes `run_limit_ms` of real time before that is stopped and not judged. The worker's standard error, bounded. Its limits, each with its reasoning. Gives the outcome to `check` as frames |
| `src/check_worker_said.zig` | What is said of a worker's runs, pure: the lines of its section of `workers.txt` (`section_make`: what it read and sent, how each case ended, the requests of all cases in one fixed order, the two tries' matched as sets (`pairs_make`), what they sent differently as `<varies>` inside a text, the id as `<id>`, what may be a secret as `<kept out>` (`kept_out`), the project's and home's paths as `<project>` and `<home>`), the two failures (a worker that does not stop; an idempotency key new at each try), and the notes |
| `src/project_tests_check_workers.zig` | End to end, in `test-project`'s binary: a scaffolded project whose worker asks a payment service by name: its list, that no key of the environment reaches it, a kept run not made again and made again when code or data change, the two failures, a field that varies shown and not failed, a plain address and `https`, a key made when the code is loaded, a file no code imports changed, a worker that waits 20 seconds, removes a file, reads `.env` and leaves a process behind, and a machine that cannot hold a process (made with a user namespace that may make no other) |
| `src/project_tests_check_units.zig` | End to end, in `test-project`'s binary: the tests of functions run by `check`: passed, failed, none found, a tool that says no count, no command named (one past its time, with a child of its own: a unit test of `check_units.zig`), and beside written tests that fail or are refused |
| `src/project_tests_check_pages.zig` | End to end, in `test-project`'s binary: a scaffolded project's page opened, typed in and pressed with a second person's live page beside it, a page's own script, timer and link, a page of hard things (what jsdom lacks and the page only has, a live page left open for a day, more streams than the server has places, a press that never ends, a program that ends), and every way a step on a page fails, with its exact output (two of them the guide's, `src/testdata/check_page_*.txt`); nothing installed for a project with no such test, nor for a test that opens no page run by its name |
| `src/check_play.zig` | What playing a test takes, shared: a test read, checked and its lists put in (`test_read`), handlers' processes started ahead (`Ahead`), a failure shown with its log (`failure_write`) |
| `src/repl.zig` | `kissly repl empty` and `kissly repl tests/<name>.test`, in the program that plays tests (`server-check repl`): `repl`'s steps played one at a time by `check`'s own parser, checks and player. The text (the test's file, then standard input) is read whole by `check`'s path (`check_steps.parse_repl`, where a step may leave out what it expects), cut before the first step that is refused (`text_read`), and its steps given to `Play.step` one by one (`Repl.step_play`). `Start` is the one place that says what `repl` begins from. What is refused before a step: one on a page, the end of a worker that does not run, an end whose filled data is over the server's limit (`end_refusal`). A failure whose step was played whole (`Failure.step_whole`) does not end the run; a wrong `given` is one (`check_run.Setup.repl`). When every step held, the end says each thing `check` would still fail the steps for (`Play.end_failures`), and how many steps have no `->`. Exit 0, 1, 2. `docs/plans/repl.md`, "Delivery 1, as built" |
| `src/repl_shown.zig` | What `repl` prints under each step, bounded (`Lines`: columns in a line, lines in a step and in `repl`, each with its reason): the action and status, the rows each prefetch query read (from the step's CALLs, `call_text.zig`), what `handle` returned or the phase that failed (`phase_failed`), the writes and workers of the step's log entries, each under the action whose entry it is (`owners_find`), the page's first line, what else ran, the workers that run. A worker's end is shown its own run's action (`Given.run`), and an action its own CALL's rows (by the CALL's seed). Three kinds of line (`Lines.Kind`): a line of the test language (`->`, `given`) is whole and holds when typed back (`copy_write`); rows an `expect` cannot hold are `row`. A write is not a row changed: `Shown.changed`, the framework's own rows taken off (`Runner.rows_changed_watch`) |
| `src/repl_command.zig` | What the CLI needs of `repl` and no project: what `repl` may begin from (`start_known`), the refusal of a terminal, and the most bytes of its text (the CLI reads a pipe whole before the lock: `cli.zig`, `repl_input_take`) |
| `src/project_tests_repl.zig` | End to end, in `test-project`'s binary: one scenario through `check` and through `repl` leaves the same database, log and record byte for byte, with and without what is expected; the same input prints the same bytes; `repl`'s whole output (`src/testdata/repl_shown*.txt`); each refusal and exit code; every line of the test language it prints typed back under its step, where it holds (`lines_typed_back`, `rows_not_typed`); what the end says `check` still asks; `check`'s failure for a worker's data over the size; a pipe read before the lock; a reader that goes; a link not followed; two workers with one failure action that end in one step (`ends_own`); a step whose records a full disk dropped (`unrecorded_fails`); standard input closed or a folder; rows with an infinite number or over 32 values; standard output closed. `first_app` holds the guide's run (`src/testdata/repl_first_app*.txt`) |
| `src/client_engine.zig` | The engine's file, the one file a browser loads: the engine's modules (`packages/client/src/`, compiled into the build tool through `packages/client/client_sources.zig`) joined with a project's table into one classic script, with no node, in the form and order of `packages/client/bundle.js`, byte for byte (`test-project` compares the two); an import is read from its module's own directory (`name_from`). `Joined.table_start` is where the table's text is in the file. Its digest is the build's stamp |
| `src/client_selector.zig` | A selector written as a literal in a render (`page.remove("...")`, `page.html(m, { append: "..." })`, read by `client_literals.zig`), checked at the build (`client_selector_invalid`): conservative, it refuses only what Chromium, Firefox and WebKit all refuse (empty, over `selector_max`, a control byte, a `)` or `]` that closes nothing, a string outside brackets, a character no selector holds, a combinator first, last or twice, an empty selector in a list, `#`, `.` or `:` with no name), and nothing inside brackets and parentheses, which CSS Syntax closes at the end; its cases written to `packages/vectors/selector_vectors.json`, which the browser tests run in all three |
| `src/client_engine_check.zig` | The engine's file parsed as a browser parses it, in the build, before it is served: the joined bytes, whole, given to node on its standard input twice at once: as the classic script it is served as, and as a module, whose grammar has no HTML comment and reserves `await` as the build's reader does; refused when either refuses. Node's words read into a line, a column and a message (`refusal_read`). The one check of client code by a real parser: `client_build.module_check` places a refusal at the piece it is in (`client_code_refused_by_browser`) or, outside every piece, against `framework/client.generated.js` (`engine_file_refused`) |
| `src/client_unknown.zig` | What a page names that nobody has: an event no browser has (`onclik`), a function nothing defines (`svae()`, in a handler, a script or a `{{ }}`). A signal no page has is `client_build.zig`'s own (`signals_check`). Gathers what client code says (`Unknowns`), the browser's events and functions (`events`, `functions`), and why each is refused only where the build has read all that could make it right; the check is `client_build.zig`'s (`unknowns_check`), after every other and only when nothing else is refused |
| `src/client_assets.zig` | A project's own files (`assets/`), pure: each file's address (`/assets/<path>.<digest>.<extension>`), what a URL names as a browser resolves it (`target_of`), the paths of every literal of a handler file that name a file (`literal_read`: an attribute's value or each URL of a `srcset`, the CSS of a `<style>` or a `style` attribute, a string that is a whole path), and a stylesheet's references. Each is rewritten or refused: none that names `/assets/` at a path's root is left (`asset_path_built`, `asset_path_in_code`, `asset_path_left`, `asset_path_escaped`); an element's text and comments are exempt. Digests leaves first, a circle refused; the size in all is of the bytes served |
| `src/client_assets_css.zig` | Where CSS names a file, pure: every `<url>` and the string of `@import`, `image-set()` and `src()` (a reference), every other place that names `/assets/` (left), and the comments; names compared as CSS compares them |
| `src/css_tokenizer.zig` | The tokenizer of CSS Syntax Level 3, written from the standard's state machine: tokens with their places in the text and their values with escapes decoded. Held to css-parsing-tests' `component_value_list.json` (`src/testdata/css_component_value_list.json`, pinned by commit and SHA-256), any bytes read to the end |
| `src/annotation_migrations.zig` | The build's side of the project's tables: `schema.sql` and `migrations/` read, each run in a database in memory by the function a start runs (`migrations.script_apply`), the two compared by the tokens of each object's SQL and by every row's values, the REFERENCES checked for a parent, the one migration the build writes for the developer (a new column, only when it ran, its default passes its own CHECK and the two then agreed), what differs shown from both sides (`words_differ`, `rows_shown`, both bounded), the copies under `framework/schema/` and the project file's text for them. Its words: `src/build_diagnostic_schema.zig` |
| `src/annotation_files.zig` | The build's side of the files a server serves: the project's `assets/` read without following a link (`assets_read`; an `assets` that is not a directory and a file that cannot be read are refusals, not errors), what is refused of them said against each file (`assets_report`), their served copies written under `framework/assets/`, the engine's file written beside the project file (`framework/client.generated.js`), and the project file's text for them: `engine_build` (the digest of that file), `engine_pages` (every operation with a GET route that a sidecar renders) and `files` (the table, each file embedded) |
| `src/annotation_queries.zig` | Every handler's SQL prepared by SQLite, never run, on the tables `schema.sql` makes (`annotation_migrations.Tables`), with foreign keys on and the server's refusals (`authorizer.zig`): `sql_column_unknown` and `sql_table_unknown` (a near name only when SQLite prepares the statement with it, the columns the table has and the migration that last changed it, the place in the newest migration that took a name away), `sql_not_prepared` (SQLite's words; a view or a trigger that is itself wrong is said), `sql_values_count` (a sidecar's call, when its text says how many values it gives: `annotation_sql.values_count`). A Zig handler's SQL is read where it is written at the call, not where a constant names it |
| `src/annotation_sql.zig` | A sidecar's SQL as the run time runs it: the literal at each call of `db.query`, `db.queryAll` and `db.execute` read in any quote, escapes and a template's line breaks decoded (`literal_read`, `CallIterator`), checked against its phase (`calls_check`: `sql_not_literal`, `sql_too_long`, `write_replace`, a read or a write), and a statement by its words (`statement_read`: the verb past `WITH`, an INSERT's conflict clause and rows). Every check that needs a sidecar's SQL reads it here: the one-trip queries, the rows a write says, a worker's reads |

**Tracing & observability**

| File | Role |
|---|---|
| `src/trace.zig` | Trace engine — start/stop/cancel spans, gauge/count metrics, Chrome Tracing JSON output. Copied from TB's `src/trace.zig` with surgical edits |
| `src/trace_event.zig` | Trace event definitions — 7 boundary events, EventTracing/EventTiming/EventMetric. Imports domain types directly |

**Tests, sim, fuzz**

| File | Role |
|---|---|
| `src/sim.zig` | Simulation tests (addTest) — `SimIO` + `SqliteStorage(:memory:)` with PRNG-driven fault injection, seeded via `from_seed_testing()` |
| `src/sim_io.zig` | Simulated IO — deterministic replacement for the real IO, shared with sim_sidecar |
| `src/sim_connection_streams.zig` | The connection's side of a stream, driven with `SimIO` and no server: its chunked events and heartbeats, the receive it keeps armed, its end from either side, and a refusal. After every stream the connection is free, told closed once, and holds no completion |
| `src/sim_connection_bounds.zig` | The bounds in time of a connection, through the whole server with `SimIO`: 128 clients that hold every place in each way a client can, beside one that behaves and is served |
| `src/sim_connection_answers.zig` | An answer's send through the ring (`decision-answers-together.md`), no server: in flight when the client goes or reads slowly |
| `src/sim_connection_refusal.zig` | The refusal of a request over a limit, driven with `SimIO` and no server: the client reads the whole answer, no request reaches the server, the connection always ends |
| `src/sim_sidecar.zig` | Sidecar simulation's test root — imports the subject files below. Its project is the TypeScript example's (`examples/ecommerce-ts/framework/project.generated.zig`), not the shop: every request goes to the simulated sidecar, but for one operation |
| `src/sim_sidecar_harness.zig` | The simulated sidecar (builds CALL/RESULT frames in Zig), `TestHarness`, and the helpers more than one subject's tests use. The request and worker processes are the children of a real supervisor (`SupervisorType(SimOS)`), wired to the server as main.zig wires it (`supervision.zig`): the server's kills are carried out against the simulated OS, a process killed ends and its socket closes, a place started again is a new process with a new id (`actors_follow`); `supervised = false` for a server whose sidecars someone else runs |
| `src/sim_os.zig` | `SimOS` — a simulated OS for the supervisor: a table of processes that gives a freed pid to the next process at once (lowest first), reaps what is not the supervisor's child as it exits, and keeps a pid and a group's number while POSIX does; every signal checked as sent (the leader an unreaped child of the supervisor, nothing reached outside its instance); descendants, strangers, exits and a process that leaves its group, for the tests and the fuzzer |
| `src/sim_sidecar_lifecycle.zig` | Sidecar sim tests: the sidecar's connection and processes — READY, disconnects, restarts, timeouts, pacing |
| `src/sim_sidecar_round_trips.zig` | Sidecar sim tests: 1-RT predictions and reroutes, 2-RT declarations, body limits, prefetch queries that fail |
| `src/sim_sidecar_concurrency.zig` | Sidecar sim tests: requests in flight at once — slots, the mutation turn, the queue's deadline, requests written together on one connection answered in order |
| `src/sim_sidecar_answers.zig` | Sidecar sim tests: the handle answer — writes, its limits, pages and the large-response pool |
| `src/sim_sidecar_workers.zig` | Sidecar sim tests: workers a sidecar's handle dispatches — lifecycle, recovery from the log, timeouts (each worker's own), processes |
| `src/sim_sidecar_places.zig` | Sidecar sim tests: one worker does not stop the others — each worker's own 16 places, what gives a place back (every end, a dead process, a restart), a chain that stays in its first worker's place, a handle that asks for two workers, and the processes a worker takes and leaves: alone in four of six, beside others, with one to three processes, a stopped run's and a dead one's |
| `src/sim_sidecar_cron.zig` | Sidecar sim tests: crons — when a run starts and what it is given, what it commits, the mutation turn and slots, the order after submitted operations, failures and backoff, refusals for room |
| `src/sim_sidecar_trial.zig` | Sidecar sim tests: a trial — an action's worker is saved, never sent, and its failure action told `no_answer` with the reason; more dispatches than a tick's places; no cron runs in minutes of ticks, none fails; one named and one not; a named cron that asks for a worker not named; a failure action that asks for a worker, once and without end (one turn a tick); a failure action that throws; a start that names the worker; a restart before the run was ended; the metrics' line; a site runs all. The harness panics at any CALL of a worker or cron not named |
| `src/sim_sidecar_sessions.zig` | Sidecar sim tests: sessions — the visitor and user each CALL names, new visitors and forged cookies, sign-in and sign-out set after the commit and not on failure, refusals (user zero, a submitted operation's or cron's), the identity kept across a wait for the mutation turn |
| `src/sim_sidecar_native.zig` | Sidecar sim tests: the one operation with a Zig handle — its worker dispatches and writes, held to a sidecar's rules |
| `src/memory_snapshot_test.zig` | What a slot, a connection and the example's production server hold in memory, in bytes, each with the limits it follows from, and the total at 4, 8 and 32 slots. A test binary of its own under `test-sidecar`; `SNAP_UPDATE=1 ./zig/zig build test-sidecar` writes it again; `docs/internal/decision-bounded-work.md` |
| `src/sim_sidecar_sql_values.zig` | Sidecar sim tests: SQL a sidecar sends that cannot be run as given, values over the row format's limits |
| `src/sim_sidecar_random.zig` | Sidecar sim tests: the handlers' randomness — every CALL of an operation (one trip, two, a reroute) carries one seed and two operations two; the seed is the HMAC of the failure page's reference under the key; a native handle and render draw from it; a completion and a cron's run have their own; a request that waits for the mutation turn before its slot takes a new seed |
| `src/sim_sidecar_references.zig` | Sidecar sim tests: which servers take a reference given from outside (`dte/reference_given.zig`), and what is drawn from it |
| `src/sim_sidecar_slots.zig` | Sidecar sim tests at four slots, the project default, in a binary of their own (the other sims have two, where a barrier never waits in a slot): a one-trip write waits for the turn in a slot and the first trip behind it runs beside; it never takes the last free slot; the one behind goes on however the wait ends; reads, one-trip and two-trip writes under load, none starves; a live page is rendered again under them; a cron and a submitted operation go in under a mixed load; with no sidecar ready at its turn it runs later at a new time |
| `src/sim_sidecar_saves.zig` | Sidecar sim tests: whether saves are taken — the disk almost full, full under a save's log entry or its COMMIT, another program's lock, the clock behind or ahead: saves refused whole, reads answered, one line and one record, a worker's end and a cron's run kept and saved once, saves taken again by themselves; damage, a file that is no database and a failing disk told apart; and all of it in random order with restarts, the database and the log one history |
| `src/sim_sidecar_mutation_time.zig` | Sidecar sim tests: a mutation's time only goes forward — the clock set back under one and two trips, a Zig handle, a submitted operation and a cron, in flight, waiting and between the trips; a read keeps the clock; one that fails leaves a gap; a restart goes on from the log; sign-ins while it is ahead; the warning, once; a route result that names a write no route of the request does |
| `src/sim_sidecar_guarantees.zig` | Sidecar sim tests: a COMMIT the database refuses, for a request, an operation a worker's run named and a cron's run: the server, run in a child process, stops with nothing answered; and the same three when it commits |
| `src/sim_sidecar_failures.zig` | Sidecar sim tests: the failure record — the reference on the page, in the log lines and in the record; a record per failed request with its cause, stage and outcome, and its frames with inputs kept; a success, and a failure answered before a slot is taken, leave none; a worker's run that threw, returned too much, asked too many queries, passed its deadline or lost its process (one record per run), and an operation a worker's run submitted that does not commit |
| `src/sim_sidecar_calls.zig` | Sidecar sim tests: call records (`--failures=calls`) — one per CALL answered, its frames byte for byte: one trip, two trips and a reroute (two records under one reference), a submitted operation, a cron's run, a stream's re-render; none without the flag; a failed CALL in its failure's record only; the per-tick bound; each record names the fingerprint of the process that answered it |
| `src/sim_sidecar_engine.zig` | Sidecar sim tests: the browser engine's answers. A call is one `answer` event, its items apart and in order, its js and signals delivered (the same list to a navigation without the engine refused); a navigation of an engine's page is its document with the answer script (`live` for a live page) and the policy; an answer too large is refused before any write; the notices (another build or none, no route, a failure); an engine stream's events, its unchanged render sending nothing, its end with the terminating chunk, its key's replacement, the refusal for room with retry and terminating chunk; a replacement that fails (a throw, no sidecar, the time limit, a second request of the key) leaving the old stream drawing; a live call (an order) that fails answered with the notice and the terminating chunk, the page's own stream still told to ask again |
| `src/sim_sidecar_streams.zig` | Sidecar sim tests: streams of live updates. The engine's stream request to a live operation takes a place or is refused with a retry, and its request is the first render. The stream is kept with heartbeats until it lives its time, its client goes away or its visitor's session changes. A write to a table its page read renders it again (one and two trips; an unchanged page is not sent; a failure sends nothing and backs off; round robin, the gap, waiting behind a connection unless overdue, never during a send; a write during a re-render). Its clients are `SimIO`'s small ones |
| `src/sim_sidecar_changes.zig` | Sidecar sim tests: `kissly dev`'s question — a version in the document closes the race with the first question, a save answers those held, the ninth ends the oldest, the time limit, no handlers, a page that answered a form, the failure page that waits, and what is no question of this site's |
| `src/sim_sidecar_stop.zig` | Sidecar sim tests: the stop — asked at every tick of a save (answered, nothing left, the next server serves), the server killed at every tick of the wait, a handler that never answers (the limit), a connection with no request let go after its grace and no caller taken, a request within the grace answered, a part of a request waited for, an operation a run named not begun, a live page ended, no cron begun, a worker dispatched in the wait not run and read from the log by the next server |
| `src/sim_sidecar_packs.zig` | Sidecar sim tests: packed files — which names a save may hold (new, old, claimed, private and in its rows), in writes, workers' data, a cron's, a completion's and a Zig handle's; look-alikes stored as text; a refused save leaves nothing |
| `src/sim_sidecar_files.zig` | Sidecar sim tests: the files the server serves from its binary (the simulation's project declares eight, from no bytes to 4 MiB, three at one send's size and a byte to either side). Each whole, byte for byte, at every split the socket makes; a slow reader; a client that leaves in the middle; requests pipelined behind a file and behind a handler's page; HEAD; a request that closes; with no sidecar and with requests waiting for one; what is not a file (another digest, a query, the plain path, a POST); a turn of the loop sends a file's pieces, never the file |
| `src/sim_sidecar_project.zig` | That project's root: the example's generated names, with one operation (`cancel_order`) given a native handler that dispatches a worker, for the "native worker" tests, a second cron (`list_items`, every 2 minutes) beside the example's, for the cron tests, a read-modify-write mode of the native handler for `mutation_turn_fuzz.zig`, and three reads made live (`get_order`, `get_collection` for the stream tests, `get_product_inventory` for that fuzzer's streams) |
| `src/annotation_scanner_test.zig` | The annotation scanner's tests (and its body checks'), apart from the scanner (`state_machine_test.zig`'s shape): together they passed the 256 KiB blob limit |
| `src/annotation_binding_test.zig` | The binding's tests: what each declaration under an annotation is bound as (its spans) or why it is refused, what the walk refuses between an annotation and its function, and the phases each kind of operation must have |
| `src/project_tests_binding.zig` | End to end, in `test-project`'s binary: under `dev` with the real sidecar, phases named otherwise than `route`, `prefetch`, `handle`, `render`, two operations in one file and one across two files each answer with their own page and write; `build` refuses, saying why, what it cannot bind |
| `src/project_tests_build_digest.zig` | End to end, in `test-project`'s binary: a built server refuses a sidecar whose `handlers.generated.ts` is from another build of the same operations (the log says `sidecar: build mismatch`, requests are answered that nothing was applied), and pairs once the table of its own build is back |
| `src/state_machine_test.zig` | Hand-written state-machine scenario tests (TB-shape, ~34 tests) |
| `src/wal_test.zig` | WAL integration tests — instantiates WalType with domain types |
| `src/wal_recovery_test.zig` | What a start does with a log and the database's word about it: lineage, marker, entries set aside (stopped after each step), refusals. Real files, and SQLite for `Wal.open` |
| `src/wal_testing.zig` | For tests, fuzzers and benchmarks that write a log without a database: the marker held in memory, appends in a server's order |
| `src/worker_integration_test.zig` | Worker integration — exercises the full lifecycle: dispatch, run, the submitted operation's commit |
| `src/project_tests_call_text.zig` | End to end, in `test-project`'s binary: a recorded CALL exported as text, run unchanged (`same`), its body edited (`different`), its answer taken out (the decoded one the recorded one; another status with another body), a row edited (another page), told to throw (exit 1, the stack), each refusal, a folder of texts, a text under a record's name and a record under a text's, the handlers changed since, and every CALL of the session exported |
| `src/project_tests_trial.zig` | End to end, in `test-project`'s binary, with the real sidecar: the example's database put back as a trial runs no cron and no worker, says so at `restore` and at the start, and tells the failure action; `--run` with a name runs that one; each refusal of `--run` in its words |
| `src/project_tests_accounts.zig` | End to end, in `test-project`'s binary: two emails sign up on one browser, each an account with an id of its own, and each signs in again as itself |
| `src/project_tests_assert.zig` | End to end, in `test-project`'s binary: a failed `assert`, caught by the handler and by a worker, names its line on the page, in the log and in the record, and replays the same; the server started with another `TZ`, dates are UTC's in a handler, a worker and replay |
| `src/project_tests_handle_answers.zig` | End to end, in `test-project`'s binary: the build refuses a handle that can end without a status and a GET that dispatches; behind it, under `dev`, an answer with no status, one the build did not read, and a GET that signs out each fail, nothing saved, the page saying why |
| `src/dte/migrations_test.zig` | The migrations' tests: every refusal word for word with the database's bytes unchanged, what a migration may not run, tables made again, a start stopped at each step (`Stop`), the disk full, the settings a migration runs under |
| `src/annotation_queries_test.zig` | The build's check of handlers' SQL: a project with each mistake and the exact place and words, SQL the server runs that must not be refused, what another check refuses said once, several mistakes in one build |
| `src/annotation_migrations_test.zig` | The build's side: a case for every refusal of `schema.sql` and `migrations/`, the statement offered only when it was run and the two then agreed, what is shown of two that differ, the token comparison's pairs, both shops |
| `src/dte/storage_reads_hold_test.zig` | The reads the storage holds (`Storage.reads_hold`), with a second connection as the other program: where the hold begins, every place that ends it, what a read sees meanwhile, another program's checkpoint kept back and let through, the -wal under pages and saves, a query that fails while held, a hold that cannot be taken |
| `src/database_guarantees_test.zig` | The promises about the database that are no other file's subject: a process killed between two writes, values at their extremes, the order of mixed rows, statements that write in a query or end the save. Some assert what is wrong today, and are named as such by `src/database_guarantees.zig` |
| `src/project_tests_migrations.zig` | End to end, in `test-project`'s binary: a column added under `dev` as the guide says (the build's refusal, the migration applied when saved, a changed one refused while `dev` waits); a second server on a database refused, and a killed one leaves it free; a server killed in a migration; a worker pending across one; the Dockerfile's command |
| `src/project_tests_dev_refusal.zig` | End to end, in `test-project`'s binary: a build refused during `dev` is said, the server `dev` started still answers, the next edit is built, and when `dev` ends no process of the project is left; a file renamed into `assets/`, a directory made after `dev` started, is built for. The scanner returns `error.BuildRefused`; nothing below a program's entry file ends the process (`tidy_process_exit`) |
| `src/project_tests_dev_end.zig` | End to end, in `test-project`'s binary: the server stopped under `dev` (SIGTERM, SIGINT) ends `dev` as a stop does; one that died ends it with that said, exit code 1; no trace of ours is printed for either |
| `src/project_tests_dev_repaint.zig` | End to end, in `test-project`'s binary: pages open under `dev` drawn again after a handler and a stylesheet are saved, by a server that stays one process; and a built site that holds none of it, in its files and in what its server answers |
| `src/project_tests_stop.zig` | End to end, in `test-project`'s binary: three updates (SIGTERM, the next server on the port and data) under eight people saving, every save then looked up: answered and there, or not answered and not there; the stop's limit with a handler that hangs, the port refusing during the wait, a second signal, SIGINT |
| `src/project_tests_handoff.zig` | In `test-project`'s binary: the server's real bus (`shm_bus.zig`) on a real region, and Node's real native code in a process of its own (`packages/ts/test/handoff_process.ts`). A handler given up on that goes on writing changes nobody's answer; a write into a finished answer is refused; no byte past a CALL's end reaches a handler after a longer one. What the hand-off holds today, before the core replaces it (`docs/plans/sidecar-core.md`) |
| `src/project_tests_start.zig` | End to end, in `test-project`'s binary: the command `create` says, run as it is said, serves the project's page; in another folder, and without the framework's package, it is refused once and ends |
| `src/project_tests_reasons.zig` | End to end, in `test-project`'s binary: a worker's query that did not run gives the database's words to the worker, the log's line, the record and the failure action (`ctx.data.reason`); the three ways a route turns a request away, each on `dev`'s page, in the log and in the record. An SDK with the frames of an older protocol fails here |
| `src/project_tests_said_once.zig` | End to end, in `test-project`'s binary: under `dev` a failure is one line of the log, and `check` shows what a handler printed only where a test fails |
| `src/project_tests_places.zig` | End to end, in `test-project`'s binary, under the built server: a bank that never answers takes every place of the worker that asks it and 4 of the 6 processes; the next request for it is refused and the log names it; another worker still ends, twice as often as it has places |
| `src/project_tests_sign_out.zig` | End to end, in `test-project`'s binary: Back after a sign-out does not show the private page, in Chromium and Firefox (`packages/client/test/sign_out_page.js`; WebKitGTK by hand); `docs/internal/decision-sessions.md` |
| `src/project_tests_write_places.zig` | End to end, in `test-project`'s binary, under `dev`: a save that breaks a rule names its `db.execute`, written over several lines, with a `$name`, twice in one action, in two actions, on the page, in the log, by `failures`, `replay` and `check`; a line added above moves it, and the server is the same process |
| `src/project_tests_one_processor.zig` | End to end, in `test-project`'s binary: a built site held to one processor (affinity) answers 100 pages in a row in 1 ms each at most, once in a minute; a side that keeps the processor while it waits, the server or the handlers' process, takes 3 ms |
| `src/project_tests_assets.zig` | End to end, in `test-project`'s binary: a scaffolded project with a stylesheet that names a font and a page with none of the client's syntax. The page names the stylesheet at its address and the stylesheet the font at its, each address the digest of the bytes served, the plain paths unmapped; a byte of the font changed gives all three new addresses; a file of an unknown extension stops the build by name, and so do an `assets` that is a link and a file that cannot be read, with no stack trace; every file answer says `nosniff` and `Content-Security-Policy: sandbox`; a server whose embedded file was changed does not start |
| `src/project_tests_client.zig` | End to end, in `test-project`'s binary: a page that writes the client's syntax runs from the rewritten copy and replays; and one page with a signals script, a handler, bindings and a call of a write operation, on the built server with the real sidecar, by plain HTTP (the document, the engine's file at the address the page names, the engine's call and its event) and then in a real browser (`packages/client/test/project_page.js`, headless Chromium; no browser is a failure) |
| `src/project_tests_first_app.zig` | A developer's first hour, in `test-project`'s binary: what `kissly new` writes, untouched, then `examples/first-app` on the same database, each in a browser (`packages/client/test/first_app_page.js`); the feature of the guide's first page (`examples/first-feature`) written while `dev` runs, tested, broken and used in a browser; and that `dev` says it runs, or that a file was reloaded, only when a page can be served, and says when the handlers failed to start or are slow |
| `src/project_tests_files.zig` | The guide's app of files (`examples/files`, `docs/guide/files.md`), in `test-project`'s binary, under `dev` in two browsers (`packages/client/test/files_page.js`): a photo packed by the page and again by a worker, a contract shown to its own browser alone; `start` without a bucket refused; `reset` deletes the folder |
| `src/project_tests_one_part.zig` | The guide's page one part of which follows the database (`examples/one-part`, `docs/guide/update-one-part.md`), in `test-project`'s binary: its tests under `check`, then under `dev` in a browser (`packages/client/test/one_part_page.js`): the part in the first load, two people on one list, a hidden tab, a fifth tab with no place, a first call that fails; then with the guide's code that asks again (`src/testdata/one_part_follow.js`), a built server stopped and started under two open pages |
| `src/project_tests_recipe_chaining_actions.zig` | The recipe "Chaining actions", in `test-project`'s binary: `examples/recipes/chaining-actions` in a scaffolded project under `dev`, in a browser (`packages/client/test/recipe_chaining_actions.js`): a note in the list while a worker summarizes it, the bar and then the summary on two open pages and on one loaded again, a second save that the row stops, so that one worker runs, and a worker that throws, twice |
| `src/project_tests_recipe_one_source_of_truth.zig` | The recipe "One source of truth", in `test-project`'s binary: `examples/recipes/one-source-of-truth` in a scaffolded project under `dev`, in a browser (`packages/client/test/recipe_one_source_of_truth.js`): a board the server draws, a card moved before the answer, a move refused and drawn back, and a move with no answer |
| `src/project_tests_recipe_ask_dont_trust.zig` | The recipe "Ask, don't trust", in `test-project`'s binary: `examples/recipes/ask-dont-trust` in a scaffolded project under `dev`: another service's message that is true, false, repeated, and lost |
| `src/project_tests_recipe_keep_old_promises.zig` | The recipe "Keep old promises", in `test-project`'s binary: `examples/recipes/keep-old-promises` in a scaffolded project under `dev`, first as it was before its terms changed, then as it is on the same database, in a browser (`packages/client/test/recipe_keep_old_promises.js`): a booking of before is refunded by its own terms; its kept rows are written again by `check --keep`; and which test sees each mistake in the terms, the save, the page and the migration |
| `src/project_tests_items.zig` | The two actions and the table the tests' project (`project_scaffold`) has in place of the scaffold's, which only a browser can use |
| `src/project_tests_sql_effects.zig` | End to end, in `test-project`'s binary: a TypeScript handler that gives a request's text to SQLite's `date` and `unixepoch`; the text `now` fails the action in its query and in its write, nothing changed, and the failure page says what to write |
| `src/project_tests_query_param.zig` | End to end, in `test-project`'s binary: a `// query` parameter `route` passes on (as it is, `??`, `||`) takes one trip (one CALL a request, in the call records), and its page is byte for byte the one a copy taking two trips gives, for `+`, escapes, a bare `%`, a repeated name, a value not UTF-8; the example's `list_products` the same; a query not ASCII or too long takes two |
| `src/project_tests_size.zig` | End to end, in `test-project`'s binary: a project at every limit of its size at once is built, started and asked, and its tests run. The longest compile of the suite |
| `src/integration_tests.zig` | TB-shape binary smoke — spawns `./kissly`, asserts boots/listens/serves. Wired as `zig build test-integration` |
| `src/integration_tests_errors.zig` | What the server's commands refuse with, whole: one list of command lines and the golden `src/testdata/command_errors.txt`. `SNAP_UPDATE=1` writes it again |
| `src/error_texts_test.zig` | The words of every error a start or a command can write, read from the code: the golden `src/testdata/error_texts.txt`, for the many that need a broken machine. `SNAP_UPDATE=1` writes it again. And that no text of the code says `--as=site` or `--as=trial` where nothing says which the database is (`as_known`: the files that may): such a text writes `--as=<site\|trial>` |
| `src/integration_packs_tests.zig` | Packed files against a real server and its folder: 16 MiB sent, saved, and saved again after a restart; what a start refuses; the secret kept from the handlers and from core dumps. The server is `src/integration_packs_project.zig`'s, a project of one action in Zig |
| `src/integration_tests_saves.zig` | What a real server keeps of what it answered as saved (in `test-integration`): killed with SIGKILL right after its answers and on its way through others, and a COMMIT the disk refuses (a limit on the size of its files); each save is three writes, so half of one is seen |
| `src/integration_tests_address.zig` | In its binary: a start that lacks the folder, the address or the key says all of them at once; an `--address` that is no IP address or not the machine's; a server reached on its address and no other, and alone on its port |
| `src/integration_tests_data.zig` | In its binary: a start and the files of its database, the harm done to a real server (its disk filled, on a tmpfs in a user's own mount namespace; its files damaged, locked). After each: every answered save is there, and a refused start changed no file. Also a start refused for its key, and a trace in a folder that is read-only |
| `src/integration_tests_room.zig` | In its binary too: a running server that cannot save for a while: its disk filled slowly and at once, its database locked by another program, its clock set ahead and back (libfaketime, skipped where there is none) and `--clock-is-right`. It never ends, answers pages, saves again, and has every answered save |
| `src/integration_tests_keep.zig` | In its binary too: the files of a running server deleted, renamed, replaced and cut, the rescue killed and out of room, a backup under saves, a restore stopped at each step. After each, every answered save is in the file the text or the next start names |
| `src/unit_tests.zig` | Aggregated unit-test binary — single executable with every test block, kcov-attachable. Run by `zig build unit-test`: it is where every file that reaches a project is tested |
| `src/fuzz_tests.zig` | Fuzz test dispatcher, matches TB's fuzz_tests.zig. Built twice: `fuzz` with the shop, `fuzz-sidecar` with the sidecar simulation's project; `zig build fuzz -- <fuzzer>` runs the binary that holds it |
| `src/fuzz_lib.zig` | Shared fuzz utilities — `FuzzArgs` struct, `random_enum_weights`, matches TB's testing/fuzz.zig |
| `src/fuzz_io.zig` | FuzzIO — synthetic IO for deterministic fuzzing |
| `src/fuzzers.zig` | Single source of truth for the real fuzzer set, comptime-validated against `fuzz_tests.zig` and `cfo.zig` |
| `examples/ecommerce-zig/fuzz_messages.zig` | The shop's message generators for fuzzing — random and invalid bodies of its request types, id pools — and `fuzz_hooks`: per native operation, its handler's `gen_fuzz_message` (`gen`) and, for a struct body, its `input_valid`, which `fuzz.zig` and `state_machine.input_valid` read (`fuzz.zig` refuses at compile time a native operation without an entry) |
| `src/fuzz.zig` | State machine fuzzer — bypasses HTTP, calls prefetch/commit directly |
| `src/codec_fuzz.zig` | HTTP parser + route translator boundary fuzzer — random/mostly-valid/boundary input modes |
| `src/render_fuzz.zig` | `encode_response` boundary fuzzer, a navigation's answers — wire-layout invariants, header injection check |
| `src/json_validate_fuzz.zig` | JSON check fuzzer — `json_validate.zig` against `std.json` on random bytes, built documents (damaged or not) and documents at the depth limit and one past it: `any` agrees with `std.json.validate` within the depth, a shape it takes `std.json` parses to that shape, and an undamaged built document's verdict is exact |
| `src/row_format_fuzz.zig` | Row format fuzzer — random row sets through serialize/deserialize round-trip |
| `src/row_format_fuzz_statements.zig` | Its statements event: the same random SQL run by a storage that keeps its prepared statements and by one that prepares each; the answers must be the same |
| `src/message_bus_fuzz.zig` | Message bus transport fuzzer |
| `src/cron_fuzz.zig` | Cron schedule fuzzer — `cron.zig`'s schedule against a model in absolute 64-bit time, random ticks and outcomes, starting near the tick counter's wrap; in one run of four some crons are off, and must never start |
| `src/migrations_fuzz.zig` | Migrations fuzzer — a project's history of random migrations and starts of its builds on one database (newer, older, edited, renamed; migrations that fail; tables, rows and the record changed by hand; a process death at every step, by a copy of the files), against a second database that is given the same SQL and nothing else |
| `src/pack_name_fuzz.zig` | Names of uploaded files in texts, whole, cut and glued, against the rule written the plain way |
| `src/pack_store_fuzz.zig` | The memory store of uploaded files against what its answers prove: doubts, late effects, puts at once on one name, a server that dies |
| `src/failure_record_fuzz.zig` | Failure record fuzzer — random records written (with and without frames, round the ring, past a tick's most), the file damaged (torn writes, slot headers zeroed, random or copied, cut short, its header damaged), then read and opened: nothing crashes, no record the writer did not write is returned, every undamaged record is returned exactly with its frames when they are whole, and `open` finds the newest (or moves a damaged file aside) |
| `src/call_text_fuzz.zig` | CALL text fuzzer (in `fuzz`, on `call_text.TestProject`: the shop sends no CALL) — random CALLs of every kind and cell type written as text and read back to the same bytes; damaged frames refused or written exactly; damaged texts refused or encoded to a frame that is written exactly |
| `src/live_fuzz.zig` | Live streams fuzzer — `live.zig`'s bookkeeping against a model of its rules in absolute 64-bit time, starting near the tick counter's wrap. Each step opens, closes, commits, renders, sends or ends streams, and the machine's state must equal the model's after it |
| `src/files_fuzz.zig` | Files fuzzer (in `fuzz-sidecar`) — a few clients ask for files, HEADs, addresses that name no file and a handler's page, pipelined or one by one, while sends are partial or fail and clients stall or leave. Every byte a client reads is the next byte of the answers it is owed; the server closes only after an answer that says so or a failed send; at the end no answer on a kept connection is missing. Its expected headers are written out in the fuzzer, not taken from the server's; requests carry queries and bodies, files sit at one send's size and a byte to either side, and tables of no file and one file are checked |
| `src/packs_fuzz.zig` | Packed files through the whole server (in `fuzz-sidecar`): passes, uploads to the unsure store, "done", and saves of new, old, claimed and forged names, with clock jumps and restarts, against a model that says which saves commit, with which cause the others fail, and which files are claimed; no file that a save named, or still could, is deleted, and days later the store holds the claimed files alone. Now and then the database is put back as a trial or the site by a machine whose clock is right, behind or ahead: no file that the copy names, or that the site named when a trial was made of it, is ever erased |
| `src/prefetch_params_fuzz.zig` | Fuzzer of the parameters a native prefetch's queries are given (`dte/prefetch_params.zig`): bodies, query strings and path parameters made of JSON's pieces, cut anywhere; nothing panics, a result is within the buffer and well formed, a text read from the body is a slice of it, a string field written is read back exactly |
| `src/worker_dispatch_fuzz.zig` | Worker dispatch boundary fuzzer — malformed RESULTs, bad CRC, wrong request_ids |
| `src/replay.zig` | WAL replay tool — verify, inspect, query, replay operations |
| `src/trace_command.zig` | `kissly trace <file>.json`, and the end of `trace --port=<n> --seconds=<n>`: reads a trace the tracer wrote, once and in bounded memory, and prints as text where the time went (each kind of span: count, total, median, p99, longest; the slowest single ones). A file that is anything else is refused whole, at its line |
| `src/benchmark_command.zig` | `kissly benchmark`, a developer's benchmark of their own application: the arguments, the earlier commit, the rounds of two versions in turn, what is said. Run by `cli.zig` (`cmd_benchmark`); `docs/internal/decision-user-benchmark.md`, as for the rows below |
| `src/benchmark_round.zig` | One round of one version: a copy of the rows, the project's server on it, the program, and the failures counted from the log. Its folder is deleted at the end, a killed run's by the next (`leftovers_remove`) |
| `src/benchmark_requests.zig` | Reads the server's file of answered requests (`trace.zig`'s `request_stop`) into a `Round`: times, queries and statuses by action |
| `src/benchmark_verdict.zig` | An action's verdict over the rounds (`judge`), its limits with the draws that chose them, and how the command ends (`exit_of`) |
| `src/benchmark_forward.zig` | The forwarder `ADDRESS` names, between the program and the round's server: keeps each request (`Keeper`) and gives it its reference; `Upstream.pump` is the pure part |
| `src/benchmark_sender.zig` | Plays kept requests closed-loop over a number of connections: `repeated` (reads) or `once` (writes, the mix). From `examples/ecommerce-zig/benchmark_load.zig` |
| `src/benchmark_counts.zig` | The server's count of its answers by action and status (`trace.zig`'s `answers_write`), read, and two counts compared (`differ`) |
| `src/benchmark_played.zig` | A round's passes of reads, writes and the mix, their counts checked, the rise of the connections (`Rise`), and what makes a rate `at least` (`limit_of`) |
| `src/benchmark_rates.zig` | A rate's `Figure`, the verdict of a kind of request over the rounds of two versions (`judge`), and its words |
| `src/failures_command.zig` | `kissly failures [--data=<folder>] [<file>] [<reference>] [--calls] [--call=<n>]` — the failures listed newest first (`--calls`: the call records too), or every record of a reference in full by it or a prefix of 8 or more digits, its CALL and answer decoded, the handlers' fingerprint short; `--export=<file>` copies a reference's records to a new file of the same format (`export_records`); `--export-text=<file>` writes one record's CALL and answer as text (`call_text.zig`). The answers' decoding and comparison replay uses (`answer_decode`, `answers_compare`). Only reads; needs no project (an operation's name when the registry is the binary's) |
| `src/command_error.zig` | As `start_error.zig`, for what a command refuses with. The flags' own are in `stdx/flags.zig` |
| `src/call_text.zig` | A CALL as text: one CALL frame as JSON a developer reads, edits and runs (`CallTextType(Project)`, `ProjectType(App)`). `call_decode` (frame to `Call`, every byte accounted for), `call_check` (the server's limits on its own CALLs, and the kinds each operation's role is given), `text_write` / `text_read` (strict: unknown, missing or repeated fields refused, naming the field), `call_encode` (the server's builders: `HandleRenderType.build_frame`, `build_submitted_prefetch_args`, `build_route_prefetch_args`). `Answer`: what was recorded of it, its bytes, their protocol and the handlers' fingerprint, no part of the frame. `export_text` asserts the text encodes back to the frame; `import_frame` reads outside input, at most `text_size_max`. Row sets named by `App.prefetch_keys` |
| `src/replay_command.zig` | `kissly replay [--call=<n>] [--data=<folder>] [<file>] [<reference>]` — checks each record (refusals: worker run, protocol, registry, native Zig, no frames, damaged), starts the handlers' command (`--handlers`, `sh -c`) with two pipes, checks its READY, sends each CALL, and compares the answer with the recorded one: same, or the difference decoded, said with whether the handlers are the ones recorded (`Code`: the record's fingerprint against the READY's). Exit 0 same, 1 different, 2 refused. Opens no database. `replay <text>` (`run_text`; told from a record by its contents, `replay_contents` in `main.zig`): a CALL as text, encoded by `call_text.zig`, given to the handlers and compared with the answer it holds, as a record is; with none, its answer decoded and nothing compared (0 answered, 1 refused by the handlers, 2 the file refused). `replay <folder>` (`TextsRun`): every text in it, in the order of their names, each in a process of its own, a line for each and the counts (1 any differs; 2 none does and one was refused, or there was none). `--all` (`run_all`): every record, oldest first, each CALL in a process of its own (`all_processes_max` started at once), output held back, given `all_call_timeout_ms` (10 s) to answer or its process group is killed and it is said as a difference; each process's group is killed at its end and waited for whole, replay the reaper of its orphans (`group_reap`, Linux); a record that cannot be replayed is skipped and counted by reason (`Unreplayable`); a line and the decoded difference for each of the first `all_differences_shown_max` that differ, then the counts, the differences split by the same code and changed code |
| `src/sidecar_answer_fuzz.zig` | A sidecar's answers, any bytes, through the whole server (in `fuzz-sidecar`): each is refused whole, changing nothing, or applied exactly, a render's items too (a page split into html items, their limits, kinds, bytes and JSON; a valid js or signals item fails, nothing applied; now and then a request's RESULT sent on the process's control socket instead, which ends its connection, nothing applied); each request sends a valid, forged or no cookie, and the CALLs' visitor and user and the response's cookie are checked |
| `src/mutation_turn_fuzz.zig` | The mutation turn (in `fuzz-sidecar`): many read-modify-write mutations in flight on one trip, two trips and the native path, beside reads, answered in random order, with faults; the log's entries replayed in order into a serial model and compared with the database after each commit; exactly once for requests told they applied, never for those told nothing changed; the clock steps back and ahead, and each commit's time is after the last's; reads that share a mutation's path leave the queue; the steps with two first trips out at once are counted. Watchers keep streams open on one account each, with a visitor of their own: every event is that account's page in a state the model had, for that visitor, never older than the last nor equal to it, and when nothing more commits each watcher's last event is the last state's page. Every run ends with a stop asked under load and faults (`stop_under_load`): no caller taken, no cron started, and a request left unanswered when the server stops with no connection committed nothing |
| `src/worker_lifecycle_fuzz.zig` | Workers' lives through the whole server (in `fuzz-sidecar`, on the sidecar simulation's harness, which calls it after every tick): requests that dispatch workers, worker processes that query, name an operation or none, throw, answer bytes no host writes, fall silent past their deadline or die, and answer a stop; submitted operations that commit or fail; request-process deaths, deploys (a request process with other code), restarts from the log, deaths at a COMMIT and right after an entry 5, and a log that stops taking writes. A model of every dispatch, checked after every tick: one terminal entry each, of the kind its end calls for (I1), one run (I2), its end as answered and as the log holds it (I3), one slot at a time and a cause behind every submission let go (I4), its failure recorded in the database exactly once, by entry 4 (I5), the failure operation's body byte for byte with what was named (I6), one run per process and none freed while its function may run (I7, I8) |
| `src/supervisor_fuzz.zig` | The sidecar processes' lives against a machine that reuses pids at once (in `fuzz-sidecar`, on the harness): worker processes that connect from the supervisor's child or what it started, lie in READY (another's id, one reaped, one never given, the other role, from outside their group), exit with a stranger taking their pid before the close is read, leaders that exit while what they started runs on, broken sockets, request process deaths, `sidecars-restart`, failed spawns, restarts. Checked: no signal reaches a group whose leader is not the supervisor's unreaped child nor a process outside it (K1, in `SimOS`); each kill asked is one signal, or none for a process reaped (K2); no worker slot freed while a process of its instance runs (K3); no process pairs outside its group, no lie pairs (K4); no member outlives its leader's reap (K5) |
| `src/json_check_fuzz.zig` | JSON check fuzzer — random JSON (deep nesting, escapes, numbers, UTF-8) and damaged copies of it, `json_check.valid` against `std.json` as the oracle |
| `src/replay_fuzz.zig` | Replay round-trip fuzzer — WAL serialization boundary verification |
| `src/wal_recovery_fuzz.zig` | Recovery fuzzer — transactions on SQLite and the log file under process deaths, a log that stops (a worker entry it cannot take is not committed), machine failures, restored copies, foreign logs and interrupted recovery, with runs' ends (entry 5) read back and the clock stepped either way (the last mutation's time a start takes from the log); the database is the oracle |

**Benchmarks**

| File | Role |
|---|---|
| `src/state_machine_benchmark.zig` | Pipeline-tier — per-operation prefetch/commit throughput, regression detector |
| `src/aegis_checksum_benchmark.zig` | Primitive-tier — Aegis-128L MAC (WAL hash chain) throughput |
| `src/bridge_benchmark.zig` | The sidecar bridge's parts, each with the functions the server and a process call: publish, take, answer, collect, the checksum and the copies by themselves, the hand-off with next to no bytes (processor time), and the round trip between two processes (calls a second). `zig build bench-bridge` runs it alone; as a program (`zig build bridge-count`) it runs the parts at a fixed load for an instruction counter. Node's half: `packages/ts/test/bridge_benchmark.ts` |
| `src/crc_frame_benchmark.zig` | Primitive-tier — SHM frame CRC32 across canonical payload sizes, cross-language pair-assertion |
| `src/hmac_session_benchmark.zig` | Primitive-tier — session cookie HMAC-SHA256 verify throughput |
| `src/wal_parse_benchmark.zig` | Primitive-tier — WAL body parse (skip_writes_section + parse_one_dispatch) throughput |
| `src/pack_name_benchmark.zig` | Primitive-tier — the search for names of uploaded files in an ordinary answer and in the dearest one |
| `src/route_match_benchmark.zig` | Primitive-tier — `route_table.find`, as a request is routed, over a fixed set of paths |
| `src/benchmark_driver.zig` | Closed-loop HTTP load generator (SLA-tier), and the arguments it takes (`BenchmarkArgs`) |
| `src/benchmark_main.zig` | `zig-out/bin/benchmark` — the framework's own measurement (devhub, perf), a program of its own: no server a user is given holds it, since its requests are the shop's |
| `examples/ecommerce-zig/benchmark_load.zig` | SLA-tier HTTP load generator (closed-loop) for the shop's requests — part of the shop's project; `benchmark_driver.zig` takes it from the project |

**Tooling**

| File | Role |
|---|---|
| `src/shell.zig` | In-process sh+coreutils combo — exec, exec_stdout, spawn_server_read_port |
| `cli.zig` | The `kissly` CLI, the program that is handed out (repository root, because it embeds packages/ and templates/): `new`, `build` (scan, generate, compile the project's server to `framework/bin/server`), `dev` (Debug server as a child process, which starts and kills the sidecar and the worker processes; watch; reload: `sidecars-restart` on its admin socket for a handler's body, the server rebuilt and started again otherwise, a save of `schema.sql` or a migration included; a server that refuses to start is waited out until the next save; what the server and its processes write to stdout forwarded). Holds no server of its own: `start`, `trace`, `schema`, `failures`, `replay`, `benchmark` are passed on (`exec`) to the server the project built (`replay` with the SDK's command as `--handlers`). Installed as `zig-out/dist/kissly`; `zig-out/bin/server` is the reference app's server |
| `build_project.zig` | Builds one project's server. Imported by `build.zig` for every server build, and run as the build file on a user's machine by the CLI |
| `src/toolchain.zig` | What the CLI needs on a user's machine: the pinned compiler (downloaded, hash-checked) and the framework source, in the user's cache directory; runs the server build |
| `src/dev_machine.zig` | Whether `dev` can work here, asked before it builds: a project in a folder shared with Windows or macOS (the file system's name in mountinfo), WSL 1, a kernel with no io_uring, io_uring turned off or blocked. The words of each refusal |
| `src/source_archive.zig` | Build-time tool: packs the files the server imports into the archive the CLI carries. No list to maintain |
| `src/reference.zig` | `zig build reference`: writes `docs/guide/reference-cli.md` (every command and flag, from the argument structs and the help as printed; each command of the CLI with its own `--help` under it, so what `kissly check --help` says of a run's order, exit codes and CI is on the page) and `docs/guide/reference-limits.md` (`dte/limits.zig`). When compiled it checks every flag is named in its program's help and the help names no flag that is not parsed. `ci -- scan` fails when a page is stale; `site/build.py` includes both in the website |
| `src/docs_check.zig` | `zig build docs-check`, run by `tidy`: every `--flag`, `error[name]` and number with a unit in `docs/guide` and `site/docs` exists in the code (flags, `build_diagnostic.Kind`, the limits' table), or an error names the file and line. What is not the framework's (another program's flag, a measurement) is listed there with what it is, and a list entry no page meets is an error too. A recipe's blocks of code are in its app. The pages about `kissly check` (`docs/guide/testing*.md`) are held further: what a page shows `check` printing (a block of `output`) is a file a test compares (`output_files`, `src/testdata/check_first_app*.txt`, `project_tests_first_app.zig`), a line of `audit.txt` (a block of `audit`) is one of the shop's, a block of no language is commands; the table of every step in `testing.md` has each word of `check_steps.words_reserved` and each method, and each row's example is one the parser takes (`steps_table_check`); a page has at most the words of its budget (`word_budgets`: 1,300, the two pages beside `testing.md` 800) |
| `src/check_refusal_examples.zig` | `zig build check-errors`: an example of every kind of mistake `check` refuses a test for (`check_refusal.Kind`), a test or list of a small shop given to the parser and held to that shop as `check` does it; what they refuse is `docs/guide/testing-errors.md` and the golden file `src/testdata/check_refusals.txt`. Nothing in it says where a mistake is: an example not refused once for its kind fails its test. `ci -- scan` checks both files are fresh |
| `src/copyhound.zig` | TigerBeetle's reader of LLVM IR: large copies, and the size of functions. Ours: `writes`, the fills (`memset`) and moves too. `zig build -Demit-llvm-ir` installs a server's IR |
| `src/write_ledger.zig` | The write ledger's gate (`zig build ledger`): what `copyhound writes` found in the example's production server against `src/write_ledger.txt`, each line with a reason that begins with when it runs (`startup`, `command`, `failure`, `crash`, `worker`, `request`); `docs/internal/decision-bounded-work.md` |
| `src/scripts.zig` | Automation scripts dispatcher root — invoked via `zig build scripts` |
| `src/tidy.zig` | Sole mechanical-discipline checker — banned patterns, line length, dead code, defer newlines, benchmark discipline. For `.rs`: 100 columns, no trailing whitespace, the reminders (and `dbg!`, `todo!`, `unimplemented!`), and `deny(unsafe_code)` lifted only by a file in `rust_unsafe_files` (rustc and clippy hold the rest: `unsafe` itself, its `// SAFETY:`, rustfmt, 70 lines). Wired to `zig build tidy`, run from `ci -- smoke` |

### Scripts (`src/scripts/`) — CI gates, devhub uploader, perf

| File | Role |
|---|---|
| `src/scripts/cfo.zig` | Continuous Fuzzing Orchestrator — picks fuzzers from `Fuzzer` enum (cross-checked against `src/fuzzers.zig` at comptime), runs continuously, reports seeds |
| `src/scripts/devhub.zig` | Per-commit metrics uploader to `kissly-devhubdb` |
| `src/scripts/coverage.zig` | `zig build scripts -- coverage`: the unit tests and every fuzzer of `src/fuzzers.zig` under kcov, side by side, merged into one report (`coverage/`; CI's `coverage` job). Each fuzzer's events (`events_max`) and the one seed are here. `--skip-kcov`: the fuzzers alone, unmeasured (a gate) |
| `src/scripts/seeds.zig` | The seeded tests (`test`, `test-sidecar`, `unit-test`) from many seeds: `zig build scripts -- seeds [--budget=30m] [--runs=<n>] [--only=sim]`. Prints each seed that failed with the command that runs it again. Run every night by `.github/workflows/seeds.yml`, which is what finds a failure one seed in a thousand meets; a gate run draws one seed |
| `src/scripts/guarantees.zig` | `zig build scripts -- guarantees`: makes each break of `src/database_guarantees.zig` in a copy of the tree (`.zig-cache/guarantees`), and holds that the named test passes before it and fails after it by its own check, not by a compile error or a crash. `--page` writes the page |
| `src/scripts/ci.zig` | CI driver — the examples' part of `zig build ci -- clients`; the modes, and the halves CI's jobs run, are `CIMode` in `build.zig` |
| `src/scripts/release.zig` | Makes a release: `kissly` for both processors, built for release, checked and packed, with hashes and the install script, into zig-out/release (`--build`, with `--trial` for a commit that is none); `--publish`, run by release.yml (`docs/internal/decision-install.md`) |
| `src/scripts/install.sh` | What `curl -fsSL https://kissly.dev/install \| sh` runs. A release writes its version and hashes into it. `install_test.ts` holds it to every machine and download it refuses (`zig build test-install`); `install_try.sh` installs a release's files as a person does, and uses them |
| `src/scripts/bench_calibrate.zig` | Recalibrate budgets in `*_benchmark.zig` from a fresh measurement |
| `src/scripts/bridge_compare.zig` | `zig build scripts -- bridge-compare --base=<commit>`: the bridge's benchmark at the base and at the head, run in turn on one machine; each part judged by its medians, no verdict where the base differs from itself; and the instructions of a call counted under valgrind (`bridge-count`). CI's devhub job runs it and it reports only; `--refuse` exits 1 on a slower part. Also reads the benchmarks' `bridge_` lines for `devhub.zig` |
| `src/scripts/compare.zig` | `zig build scripts -- compare`: the example's server at the last commit measured and in the working tree, run in turn through the real sidecar on pinned cores, medians of five; the verdict and the line in `docs/internal/throughput-log.md` |
| `src/scripts/pack_bucket.zig` | The contract test of uploaded files against a real bucket; needs an account, so no gate runs it |
| `src/scripts/perf.zig` | `perf record` driver for hot-path profiling |
| `src/scripts/ci_suite.sh` | Which jobs a run of CI starts, for a pull request, a push to `landing` and one to main; any doubt is everything. On main it asks `ci_proven.sh` whether the whole suite passed on that very commit. `ci_suite_test.sh` tests both, `land.sh` and `retry.sh` (CI's downloads, up to three times; never a test) |
| `src/scripts/land.sh` | For the one session that lands: `prepare <PR>...` makes a commit of each finished pull request on top of main and pushes them to `landing`; `finish` pushes that commit to main when CI passed on it, and closes them |
| `src/scripts/gaps.sh` | Kissly's own gaps tried again (`docs/internal/gap-loop.md`): each case in `gaps/` is a small application, right and wrong, given to `kissly check`; a closed gap that is missed, or an open one that is found, fails it. By hand, not in the gates |
| `src/scripts/test_rust.sh` | `zig build test-rust` and CI's rust job (x86-64 and arm64): the pinned rustc or a failure, then `cargo fmt --check`, `cargo clippy --all-targets -D warnings` and `cargo test`, offline and locked, with RUSTFLAGS and compiler wrappers shut out, output under `.zig-cache/engine-target` |

### Source-level discipline files (`src/`) — TB-style mechanical lints

| File | Role |
|---|---|
| `src/tidy.zig` | Sole mechanical-discipline checker (subsumes prior style_check/bench_check/metrics/coverage scripts). Run via `zig build tidy`. Includes benchmark discipline (every `*_benchmark.zig` references budgets doc + calls `assert_budget`) |
| `src/fuzzers.zig` | Single source of truth for the real-fuzzer name list. Comptime-validated against `fuzz_tests.zig:Fuzzers` and `cfo.zig:Fuzzer` |
| `src/database_guarantees.zig` | The one list of what the framework promises about its database: 35 promises, each in claims; a claim has tests of the mistake, tests of correct code and breaks (an edit that must make a test fail), or what is missing and what a user does until then. Held is computed. Tidy checks that each test and each break's text is there once; `docs/internal/database-guarantees.md` is written from it and compared by a test |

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
