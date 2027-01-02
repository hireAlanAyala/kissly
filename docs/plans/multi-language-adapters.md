# Plan: Multi-Language Adapter Implementation

**Status:** under way: Rust is the first in the order (owner, 2027-01-01,
`roadmap.md`). Zig is in (#256).
**Goal:** implement the spec in `docs/internal/decision-multi-language-sidecar.md` across the existing TS adapter and prepare for Rust as the next.
**Sequencing principle:** wire-format unification first (smallest, language-agnostic), then TS adapter cleanup, then a second-language adapter to prove the spec under real strict-typing pressure. Don't add languages 3-6 until Rust has shipped — first contact will surface spec gaps that need to be fixed once.

**How each adapter is developed and tested** (one app, one set of tests, what
"official" means), and a known hole in the hand-off: `adapter-kit.md`.

**Blood is to have an adapter** (owner, 2027-01-01; "Blood or Rattle" the day before), and each language its
own address on the site: `languages-and-addresses.md`.

## First: the database's side (owner, 2026-12-27)

Before work on another language starts again, these are done:

1. **SQL is read by one reader, the database's** ("Who reads SQL",
   `../internal/decision-database-adapter.md`). Today one file reads
   TypeScript's strings and SQL's words together. A second language would
   bring a second copy of both.
2. **What a language's adapter answers is written down**: each SQL a
   handler sends, its exact bytes, its line, its values. No more than
   that, and nothing of what the SQL does.
3. **The guarantees that both sides hold have their tests** (numbers 18 to
   20: a value read back as it was written, never rounded, never pasted
   into SQL), so that a new language is tried against them.

This is the separation, not a second database: no interface for one, and
none is waited for.

## Who starts the language's process (owner's question, 2026-12-28)

**The adapter says how; the server does it, and holds it to the rules.** An
adapter that started its own process would bring a second supervisor, and
every rule below would be kept once for each language.

| The adapter gives, as data and small checks | The server owns |
|---|---|
| The program and its arguments: to serve, to replay, to run under `check` | Starting it as its own child, ending it, starting it again and how soon |
| What it needs on the machine: the runtime and its oldest version, packages, a compile step | Refusing to start without it, in the same words for each language |
| How its own errors name a file and a line | Saying them, once |
| | READY: which process, which protocol, which code, and the time it is given |
| | Which request goes to which process, and what becomes of a request whose process died |

The rules for a process of any language, to be tried on each adapter by one
test program and not by its author's word:

- It is the process the server started, with nothing around it (no `npx`, no
  shell that stays).
- It says READY only when its handlers can answer, and never when they did not
  load. It then ends, and says why.
- It ends when the server closes its socket, also in the middle of a call.
- What it leaves behind (a child, a file, a cache) does not outlive it, or is
  named and bounded. A cache of the TypeScript loader grew to 285,000 files
  on the build machine and made each start 2 seconds longer.
- Killed at any moment, it leaves the shared memory such that the next one
  starts.

Which versions of its language an adapter works with, and what is tested:
`../internal/decision-adapter-versions.md`.

Today these are TypeScript's, written into the framework: the command
(`server_processes.zig`, `command_typescript`), the replay command (`cli.zig`),
what must be installed and the check of node's version (`project_tools.zig`,
`start_refusal.zig`). They move behind one table for each language when a
second one is started again, not before.

---

## Phase 1 — Wire-format unification (BE everywhere + UUID type tag)

**Touches:** `src/dte/shm_layout.zig`, `packages/ts/src/shm_layout.ts`, `src/dte/message_bus.zig`, `src/sim_sidecar.zig`, `src/message_bus_fuzz.zig`, message_bus unit tests, `packages/ts/test/protocol_test.ts`'s committed `frames.bin`.

**Steps:**

1. Flip CRC pre-image to BE in `shm_layout.{zig,ts}`. Update both call sites and round-trip tests.
2. Flip CRC pre-image to BE in `message_bus.zig` (undo parts of commit 52acc13's LE convention). Update sim and unit tests that hard-coded the LE pre-image.
3. Regenerate `packages/ts/test/protocol_test.ts`'s `frames.bin` test vector. Verify cross-language CRC round-trip.
4. Add a live-socket Zig↔TS test that exercises every wire frame type. The absence of this test was the c06ccf1 regression's root cause and must not return.
5. Add `TypeTag.uuid = 0x07` to the row-format protocol. Update annotation scanner to emit `uuid` tag for `BLOB(16)` columns marked as UUID in schema. TS `serde.ts` decodes to lowercase hex string. Zig `serde` decodes to `u128`.

**Done when:** `zig build ci -- smoke` is green, the live-socket test passes, and a sidecar-mode HTTP request returns the expected response with the new wire format.

---

## Phase 2 — SQL parameter array binding

**Touches:** `examples/ecommerce-zig/storage.zig`, `packages/ts/src/sidecar.ts`, the protocol's `param` wire format, every handler that does an `IN (...)` query.

**Steps:**

1. Add `TypeTag.array` to the param wire format. Length-prefixed sequence of typed values.
2. Implement array expansion in the SQL emitter (Zig storage layer): a `?` placeholder followed by an array param expands to `?,?,?...` of the right cardinality at bind time.
3. Update TS adapter's `db.query_all` to detect array params and serialize as `array` type.
4. Add native Zig `storage.query_all` overload that accepts a slice and serializes as an array param (existing handlers using N-queries-in-a-loop can stay; new code uses the array form).
5. Update `examples/ecommerce-ts/handlers/create_order.ts` to use the array form. This was the canonical broken handler; it becomes the canonical fixed handler.

**Done when:** create_order handler works end-to-end via the sidecar pipeline; sim tests covering IN-clause queries pass.

---

## Phase 3 — Prefetch capture refactor (drop source-text regex)

**Done 2026-12-05.** A prefetch is sync and returns its queries by
name; the build refuses `async`, `await` and promises, and the adapter
refuses what the build cannot see. Both regexes over handler source
(adapter and codegen) are gone: the names come from the manifest. How
it is held and tested: `decision-multi-language-sidecar.md`, "Prefetch
declaration". For users: `docs/guide/actions.md`.

---

## Binding an annotation to its function

**Done 2026-12-17** for TypeScript and Zig (`todo.md`, mission
critical; `syntax-audit.md`, piece 1). The first primitive every
adapter needs: the function under `// [phase] .operation` is the one
that runs for that phase, whatever it is called and whichever file it
is in. The scanner does the binding for every language; the adapter
gives it the language's grammar and takes back the names.

What an adapter supplies (a `LanguageAdapter` in
`src/annotation_scanner.zig`): its file extensions and comment mark;
the words that export a declaration, declare a function, may stand
between them and declare a constant whose value is the function
(`export_keyword`, `function_keyword`, `modifier_keyword`,
`constant_keyword`); the forms a refusal names (`declaration_forms`);
and how a return type written in braces is told from the body's brace
(`type_braces`: by the punctuation before it, as TypeScript's `): {`,
or by a keyword, as Zig's `error{` and `struct {`).

What it gets back: for each annotation a binding
(`src/annotation_binding.zig`), read once by the scanner's walk with
`declaration_parse`: the function's name, and its header and body as
spans of the file, which every check of the phase's code reads; or
none, for a request's `[handle]` written with no function, and for a
`[cron]`. The manifest carries the name (`"function"`).

What it does with them: generates a table that binds exactly that
name to that phase of that operation, with exactly the phases the
operation's kind has (`phase_need` in the scanner, `phasesRequired` in
the TypeScript SDK), and refuses any other table before it serves a
request. TypeScript: the `phases` table in `handlers.generated.ts`,
checked when the sidecar loads it (`registryCheck`). Zig: the
`handlers` table in the project file, checked at compile time
(`ValidateHandlerType`).

---

## One syntax in every language (owner, 2026-12-26)

Owner: "all languages should be about as similar in syntax to how they
use the framework as possible."

So a difference between two SDKs needs a reason in the language itself
(Rust has no optional arguments, and declares its types). Where a form
cannot be written in every language, look first for one form that can
be, and change the SDK that has the other. Every call
takes the same arguments, its options as one piece of data, last, given
empty when there are none (`docs/internal/decision-one-call-shape.md`,
which also says how no SDK can break it). The rule covers what a
developer writes to the framework: annotations, the names and order of
arguments, what a phase is given and returns. It does not ask a
language to give up its own checks.

Rust against TypeScript, read on main at `ae01978b`:

- [ ] A cron: `// [cron] .sweep` with `// every 1h` under it in
  TypeScript, which is what the scanner reads. The Rust sample
  (`packages/rust/sdk/tests/compile/project.rs`) writes
  `// cron every 1h` under `[prefetch]`. Rust changes.
- [ ] A render is given its page and returns nothing in TypeScript
  (`render(ctx, page)`). In Rust it makes one (`Page::new()`) and
  returns it, or returns `Html`. Rust changes, and a refused call on
  the page fails the render there, as `db`'s calls already do, in place
  of a `Result` the sample discards with `let _ =`.
- [ ] New signal values: `page.sig`, the owner's word
  (`decision-render-writes-to-page.md`), in every language. Rust has
  `page.signals`; Rust changes.
- [ ] Markup put at a place: one method with its options as data,
  `page.html(markup, { append: selector })`, as nvim's API is shaped
  (owner, again 2026-12-26: "we liked the one method and payload data").
  Rust has a second method,
  `page.html_at(Place::Append, selector, markup)`. Rust changes: one
  `html`, its place data always given, last, the four words the same.
  How Rust writes that data, and an empty one, is proposed to the owner
  before it is built.
- [x] The options always given, empty when there are none, in
  TypeScript: `page.html(markup, {})`, `page.run(code, {})`,
  `worker.<name>(id, {})`, `action.<name>(id, {})`, and a list of
  parameters for `db.query`, `db.queryAll` and `db.execute`.
- [x] `packages/vectors/surface.json`, each SDK compared with it, and
  an SDK with no comparison refused. What Rust still does otherwise is
  `packages/vectors/surface_exceptions.json`; an item here that is done
  takes its exceptions out with it.
- [ ] A worker's dispatch: `worker.refund_payment(id, data)` in
  TypeScript, `db.dispatch(worker::refund_payment, id, &data)` in Rust.
  How near Rust can come is the Rust work's to say.
  With it, both calls that carry data take it the same way, by
  reference, as `params!` and `page.sig` do:
  `Named::action(action::priced, ctx.id, &Priced { cents })` beside
  `db.dispatch`. Today `Named::action` takes its data by value. Ruled
  for Rust, to be done with this item so that the call changes once.
- [ ] Files too large for a request (`docs/plans/pack.md`):
  `page.pack(name, { download })` in a render, and a worker's
  `unpack(name, {})` and `pack(bytes, { type, public })`. In TypeScript
  they are there; Rust has none of the three. The server's side is the
  same for every language: a render's item, and two modes of a worker's
  QUERY (`docs/internal/sidecar-protocol.md`).
- Text in markup: written as it is in TypeScript, escaped by `html!` in
  Rust. The owner deferred escaping in TypeScript again (2026-12-26),
  so the two differ until it is built (`todo.md`, "Escaping in a
  render").
- [ ] The clock, the network and files inside a phase: refused in
  TypeScript, at the build and at run time. No such refusal found in
  Rust; `db.rs` names a `disallowed-methods` list still to come. Replay
  and `check` rest on it.

---

## The shared core (owner, 2026-12-26)

`docs/internal/decision-adapter-core.md`, its order:

- [ ] TypeScript refuses an integer past 2^53, naming the column (before
  MVP 2.0).
- [ ] The driver that sends one set of random CALLs to every adapter and
  compares the answers.
- [ ] `shm_process.zig` as a C library; Rust's transport is it.
- [ ] TypeScript on it, if it is measured to lose nothing.
- [ ] Code generation and the fingerprint's files in the Zig build.
- [ ] Only then a third language.

---

## Phase 4 — Documentation extraction

**Touches:** `docs/guide/`.

**Steps:**

1. Write `docs/guide/handlers.md` showing the same handler in Zig and TS side-by-side. This is the docs test from the spec — they should read as the same framework.
2. Write `docs/guide/wire-protocol.md` extracted from spec §1, suitable for someone implementing a new adapter from scratch.
3. Write `docs/guide/adapter-implementer.md` covering the Layer 2 (lifecycle) and adapter contract from the spec, with the contract checklist as a final summary.

**Done when:** a new contributor can read the guide pages and understand both how to write a handler and how to implement a new-language adapter without consulting source code.

---

## Phase 5 — Rust adapter (proof of spec under strict typing)

**Premise:** Rust's type system surfaces the most tensions earliest. If the spec survives Rust, it survives Go/Ruby/PHP/JS-with-types. Build Rust before any other new adapter.

**Steps:**

1. Create `packages/rust/` Cargo workspace with `framework-core` (wire format, lifecycle), `framework-sdk` (handler API surface), and `framework-example-ecommerce` (one ported handler — start with `get_product`, simplest read path).
2. Implement wire-format encode/decode against the spec. Validate against committed test vectors from `packages/ts/test/`.
3. Implement the synchronous capture proxy for prefetch (returns typed sentinel; framework pairs sentinels with captured queries by struct field iteration).
4. Port `create_order.ts` to Rust. This is the spec's hardest test — IN-clause SQL, multi-step prefetch, write batch.
5. Stand up an end-to-end Rust↔Zig integration test analogous to `examples/ecommerce-ts/test.ts` (but TB-shape, not subprocess scenarios — see `src/integration_tests.zig`).
6. **Spec revision pass.** Where Rust pinches, document the pinch and decide: accept (note in spec § "Tensions accepted") or fix (revise spec, propagate to TS adapter). **Rust is the spec's first real implementation challenge; expect revisions.**

**Done when:** a Rust handler running through the SHM sidecar pipeline serves a request end-to-end with parity to the TS handler. Spec is updated with any new tensions discovered.

---

## Phase 6 — Other languages (deferred)

Go, Ruby, PHP follow the Rust template. Each adapter is roughly:

- Give the scanner its declaration grammar (a `LanguageAdapter`), and
  generate and check the table of bound functions ("Binding an
  annotation to its function", above)
- Implement wire encode/decode for the host language
- Implement the synchronous capture proxy
- Provide the four lifecycle entry points
- Port one example handler
- Stand up an end-to-end test

If a given language's adapter discovers a spec gap, **fix the spec and propagate to all earlier adapters before merging the new one.** This is the discipline that prevents per-language drift.

**No language gets to define its own conventions.** If Go developers think they need struct tags for prefetch declarations, they can build a layer on top of the base SDK in their own crate. The base API stays uniform.

---

## Risks and mitigations

| Risk | Mitigation |
|---|---|
| Phase 1 churns committed test vectors | One-time cost; small files, mechanical regen |
| Phase 3 breaks existing TS handlers | Build-time error (not runtime); migration is mechanical (drop `async`) |
| Rust spec revision invalidates earlier work | Acceptable — spec is "active" until Rust ships, not "frozen." Revisions propagate to TS first |
| Six languages turn into six maintenance burdens | Hold the line: don't ship languages 3-6 until language 2 (Rust) has been live for a meaningful period and spec has stabilized |
| Per-language community pressure to add native idioms (macros, ORM, etc.) | Layered convenience — spec base is plain functions; convenience layers can be added per-language without changing the wire or lifecycle |

---

## Done criteria for the whole plan

When all phases complete:

1. Wire format is BE everywhere, has dedicated UUID type tag, supports array param binding.
2. TS adapter passes all current tests and the sidecar pipeline serves requests end-to-end.
3. Rust adapter exists and passes parity tests with TS.
4. Documentation shows the same handler in Zig, TS, and Rust side-by-side as proof the API is uniform.
5. The spec has survived first contact and any revisions are reflected back into all adapters.
6. This plan file gets deleted (per `docs/plans/` lifecycle).
