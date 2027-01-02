# One standard for every language adapter

2026-12-30. **Part built since**: what is, and what was ruled after, is the next section.
Read at main `6f21ac6d` and
TigerBeetle `5d934474e`. No duration here was measured. What an adapter is made
of is decided in `../internal/decision-adapter-core.md`; this is how each is
developed and tested.

## As built, and what was ruled after this page (2026-12-31)

The first piece is built: `zig build test-kit` (`src/kit_runner.zig`,
`src/kit_forms.zig`, `packages/kit/`). Where this section and the page below
differ, this section holds.

- **The adapter supplies code; the kit supplies the questions and judges the
  answers.** Nothing an adapter says of itself counts as evidence.
- **One list**, `packages/kit/rules.json`: the rules the kit checks, in two
  classes shown apart (correctness; quality: the benchmark, the messages), and
  the rules an author only declares (the clock, randomness, the outside, state
  kept between CALLs, one core). The server's own rules are not on it: they
  are on the protocol page (`../internal/sidecar-protocol.md`, "What the
  server refuses, whatever an adapter does").
- **Words.** "Checked", never "proved". The report counts apart: met, NOT MET
  (the adapter's fault), NOT CHECKED (the kit has no test yet: ours), not run
  (this run left it out), and declared by the author.
- **Vectors are damaged one case at a time, by seed**: one value of one case
  is changed and the adapter's command for that file must fail. The list
  names, for each file, the values that are a case's.
- **New rules, to be tested over the pipe**: the same CALL gets the same
  answer whatever came before it and in a fresh process; no byte of an earlier
  visitor's CALL in a later answer; a CALL after one that threw is answered as
  if nothing happened; a value at each limit is carried and one past it
  refused; malformed input is refused; memory stays flat. And a share of the
  same CALLs goes through a real server.
- **An author plants only what a pipe cannot show**: READY too early, staying
  after the socket closed, a promise not awaited. A fault file is a text found
  exactly once and its replacement, not a patch.
- **Reports.** The kit keeps the reports it made in its own folder
  (`packages/kit/reports/<name>.txt`), with no digest, so that one changes
  only when what an adapter meets changes. One that arrives with an adapter
  never counts. The digest of the folder, the platform, the language's version
  and the seed are printed after a report and stamped on one that leaves us.
- **The kit is held to its own controls** (`packages/kit/controls/`): broken
  adapters it must refuse or fail in fixed words, and an honest one it must
  pass, before it judges anything.
- **Rows a language may pass over.** A vector row is passed over only
  when the vectors mark it (`skip` in `param_vectors.json`): "one number
  type" for a language whose numbers are of one type (`number_types` in
  `adapter.json`), "not the one writing" for any. The kit changes every
  other row, so an adapter that chooses a skip of its own is NOT MET; the
  report counts the rows left alone.
- **A query's raw high byte** is read in two steps and never refused; the
  rule is on the protocol page, its cases are `query_param_vectors.json`.
  The server's note that Node keeps only the low byte of a raw character
  beside an escape was not seen on Node 22.23.4.
- **CI** runs `test-kit` in the job `clients`, on the oldest and the
  newest Node.
- **Everything, and nothing of its own** (the owner). An adapter gives a
  developer everything the framework offers, in their own language: checked,
  by the kit's app using each thing, and what an adapter lacks is refused in
  words and shown NOT MET. That it adds nothing of its own is declared, and
  read by us before an adapter is called official.
- **The kit's app, and the questions over the pipe** (`src/kit_pipe.zig`,
  `packages/kit/app/`). The app is four actions so far: one item read, a
  note added, a sign-in, and one that throws in the phase its request
  names. What every language's copy shares is in `packages/kit/app/`: the
  tables, the registry (the operations' numbers are the kit's) and
  `app.json`, the kit's list of the actions and of the rows it gives each
  prefetch. An adapter's copy is a folder with a `src/`, named in
  `adapter.json` with the command that builds it and the command that
  answers over replay's pipe. The kit copies the folder, has the build's
  scanner read it, holds the manifest to `app.json`, runs the build
  command, and then plays the server: 240 requests made up by seed, both
  CALLs of each, with rows it invents. It opens no database. Three rules
  are judged by the answers' bytes: the same request has the same answer
  whatever came before and in a process that answered nothing; no answer
  holds a text only another visitor's earlier request held; a request
  asked after one that failed, in each phase, is answered as before it
  (the failure's class is said, not judged: what "a phase fails" is in a
  language whose phases return no error is not ruled yet).
  The READY is held to the protocol's number, the registry and the build.
- **The kit's controls for those rules** are faults planted in the copy
  of TypeScript's app (`controls.json`, `fault`): an answer that counts
  its requests, one that shows the last visitor's text, a process that
  ends at a throw, one that stays changed after a throw, a route that
  declines where it must throw, and an adapter with no app. Each must be
  NOT MET in its own words; the app with no fault must be met. A control
  is run on the rules it names and no other.
- **Nothing left behind** (`nothing-left`). A fifth action,
  `leave_behind`, puts its request's text on what it was given (the
  context of its handle, of its render, or `random`) and shows what it
  found there; the kit asks it 60 times of one process, and no answer may
  hold an earlier request's text. TypeScript failed this before its two
  contexts were sealed (they are one object each for the life of the
  process). `db` is not asked: the build already has it used for nothing
  but its calls. A language that cannot write the action names it in
  `absent` with the reason, its copy is held to having none, and the
  report shows the rule as declared, never as met: an author's word is
  not evidence. The control keeps
  the text in a variable of the file instead. In a TypeScript project
  that is not a module the line that adds a field does nothing and says
  nothing: the field is not kept, and the developer is not told.
- **Left open on purpose: handle and render of one request share its
  body and rows**, so a change made in handle is seen in render. It stays
  inside one request, and closing it would cost every request, so nothing
  is frozen or copied. Rough figures, taken on a busy development
  computer and not a measurement: freezing one row under a microsecond,
  50 rows about 9, 500 rows about 70; a copy for render several times
  that. To be measured on a rented machine if anyone wants it closed.
- **Limits** (`limits`). A sixth action, `at_limit`, makes as much of one
  thing as its request says. The kit asks for each exactly at its limit,
  where the answer must carry all of it, and one past it, where the
  request must be refused as over a limit: writes, a value's bytes, a
  page's bytes, items. The numbers are the vectors' constants. Not asked
  yet: the limits an action meets nowhere in this app (SQL's length, a
  selector, a worker's, a packed file's) and a whole number past what a
  language of one number type holds. Controls: a copy that makes one
  less than asked, and one that never makes more than the limit.
- **Unreadable CALLs** (`malformed`). Requests the long process answered
  are asked of a new one with a CALL damaged in a way the protocol's
  page says cannot be read: bytes missing from the first CALL or the
  second, or a value whose type tag is none of the five. Each must be
  refused as a CALL that cannot be read (class 4), and the same request,
  whole, is then answered as before. This found two faults in
  TypeScript, both mended: a first CALL cut short was read as a shorter
  path or body, and rows cut short were read on into bytes an earlier
  frame had left in the same buffer. Controls: TypeScript's adapter with
  that answer changed on its way out, to another class and to a success.
  Not asked yet: a damaged frame header, and bytes left over after a
  CALL (TypeScript now refuses them after the row sets; the protocol's
  page does not say so for a CALL, which is a question for the page).
- **A route's id** (`route-id`). A seventh action, `by_id`, returns as
  its id whatever text its request holds. Eight texts that are no id (31
  digits, 33, 100, upper case, a letter that is no hex digit, an
  underscore, a sign, 32 zeros) must each be declined as an id that is
  not one, with the action's number and what was returned, cut to 64
  bytes; an id, with a UUID's dashes and without, must be carried.
  An empty text as an id must fail the request, as the protocol's page
  says of an id written with a value that is nothing. Controls: a copy
  that cuts a long id to 32 digits, one that lowers its case, and one
  that reads an empty text as no id. A question for the protocol after
  Zig: a client's empty id gives a failure record, where any other bad
  id gives a decline; should it be declined as they are? That changes
  the wire (a declined route's id text may then be empty).
- **Not built yet**:
  the kept answers (each naming its rule), the failure kinds, an author's
  three faults, the transfer test through an adapter's loop, the share
  through a real server. The app does not yet use everything the
  framework offers, so "everything" stays owed.
- **Later, after a second language has been through it**: the report a user
  is shown, the command, the message rules, the build's warning, the page for
  an author. The rules are not frozen until then.

- **Saying what happens next** (ruled 2026-12-31; built). Five rules, each
  with its own line of the report: `says-route`, `says-handle`,
  `says-status`, `says-render`, `says-error`. They take the place of the
  one rule `phase-says`, which was never built. An eighth action,
  `say_nothing`, says nothing in the lifecycle its request names: a route
  that gives back nothing must be declined as one that returned nothing;
  a handle that gives back nothing, or a status of no characters, and a
  render that writes nothing, must fail the request, and the failure may
  hold nothing of what the request asked to save. The same action, saying
  everything, is asked before and after each. `says-error` asks the
  action that throws: an error that escapes each of the four lifecycles
  fails as thrown, the protocol's class 1. `after-throw` still does not
  judge the class: a language may fail a request there in another way.
  - **What cannot be written.** Under `refused` in `adapter.json` an
    adapter names a rule, one change to its copy of the app that writes
    the action, and the message the build gives. The kit makes the change
    in a copy of its own and builds it. Refused with that message: the
    rule is shown as refused, counted on a line of its own, neither met
    nor not checked. The build takes it, or fails with other words: NOT
    MET. The adapter supplies the code and the kit judges, so no test of
    the adapter's own is taken on its word. This is stronger than the
    ruling asked (a named test and a message), and one form serves a
    compiler and Kissly's own build alike.
  - **TypeScript.** Kissly's build refuses a handle that can end with no
    status and a status that is not written out in letters, so
    `says-handle` and `says-status` are refused for TypeScript, by the
    kit's own two builds. This is against the ruling that an empty status
    is asked of every language: where the build reads a handle's returns
    it cannot be written at all. The adapter's own refusal at run time is
    still there and is tested by its own tests, not by the kit.
  - **Controls.** A copy whose route gives back null there, and one whose
    route matches; a copy whose render writes; copies that do not let the
    error escape; an adapter that says nothing under `refused` and whose
    handle always answers (asked, and NOT MET); an adapter whose change
    the build takes; an adapter whose change fails with other words.
  - **For Zig:** the compiler refuses all four that a build can: a route
    and a handle with a path that says nothing, a lifecycle that returns an
    error, and a status of no characters, which is a name in an enum and
    cannot be written. Its `throw_at` fails by a call the adapter refuses,
    with class 3 in prefetch and handle: the reason `after-throw` and
    `behaviour` do not judge the class.

- **Served over shared memory, and the sleep rule (built).** The kit is
  the app's server (`src/kit_serve.zig`): the server's own bus on a real
  region, a control socket, the READY read from it, one CALL out at a
  time. The app block of `adapter.json` has a `serve` command beside
  `build` and `replay`, given `SHM`, `SOCK`, `FRAMEWORK_ROLE` and
  `FRAMEWORK_PROCESS`. Three rules, judged in one served run: `served`
  (60 of the pipe's requests get the same bytes; the process ends when
  its socket closes, with any code: TypeScript's ends with 1 and the
  protocol's page names none), `sleeps` (a second after its last answer,
  over three seconds, its processes' own processor time from `/proc` is
  at most a fifth of one processor) and `wakes` (the request after
  is answered in ten seconds, with the same bytes). Controls, each a
  change to a copy of the app that acts only when served: answers that
  change, a timer that keeps a processor busy, a process that stops for
  good after 2.5 s with no request.
  - Found while building it: the shared core does not run a CALL whose
    request id is the one it ran last, so a served process is given a new
    id with each CALL, as a server gives it. Over the pipe every CALL
    keeps the one id.
  - `hand-off` (built): 2000 requests with a CALL out in each of the 8
    slots, the ones at each limit among them, every answer the pipe's
    bytes. Its control is a fault of a loop, not of the app
    (`controls/hand-off-reuse`): a wrapper round TypeScript's addon that
    gives a CALL the bytes of the one taken just before, when two wait.
    It shows in `served` too, when the second trip's CALL comes before
    the loop has looked again.
  - `after-bug` (built): the app's action `end_process` (number 9) ends
    the process in its handle, a CALL out in every other slot. Controls:
    a bug that answers instead, one that stays for ever, one that leaves
    a file which changes the next process's answers.
  - The sleep rule's bound was a twentieth of a processor and is a
    fifth: TypeScript at rest used 60 to 120 ms of the 3 s, once 160.
    The rule catches a loop that never rests and does not judge what a
    look every millisecond costs.
  - `failure` (built): the 8 CALLs given the moment it says READY are
    answered; killed with a CALL out in every slot, the next one starts
    and answers as before; its socket closed, it ends and no process of
    its group is left. Controls: a loop that drops the CALLs of its first
    moments (`controls/failure-early`), an app that stays after the
    socket closes, one that leaves a child process, one that keeps a lock
    a killed process never gives back.
  - Not asked yet this way: an unreadable CALL, a worker's process.

### Next (owner, 2026-12-31: finish the kit, each rule as small as it allows)

One honest pass and one or two controls for each, no attacker. Until one
is built it stays in the report as NOT CHECKED.

- **`memory` (built).** A served process is given 360,000 requests over
  shared memory (the pipe's mix) and its own memory is read every 6,000:
  anonymous memory and its swap only (`RssAnon` + `VmSwap` in
  `/proc/<pid>/status`, summed over the group; file pages and the shared
  region move with the machine's memory pressure). The first half is
  warm-up. Then the lowest reading of the last sixth against the lowest
  of the first sixth after warm-up: floors, because a collected
  language's memory is a saw whose peaks depend on when the collector
  ran. Met when the floor grew by less than 64 bytes a request. The shape
  first agreed, 60,000 requests with a third to warm up, was too short:
  TypeScript's memory rises for its first 115,000 to 150,000 requests and
  is flat after, and the short run read that as a leak. The run was
  lengthened, the bound not loosened. Two controls: an app that keeps
  8 KiB for every request of one action, and one that keeps 2 KiB, which
  fails by eleven times the bound. A process of the group that ends or is
  replaced during the run is its own failure. Nothing in it is a time.
  The bound is from TypeScript alone: the core's C client cannot answer
  the kit's app, so its figures are owed with the Zig copy. It runs in CI
  and by hand (`-Dkit-long`), not in the quick gates, and a run that
  leaves it out prints NOT CHECKED with the reason, never met: the kept
  report is then compared with that one line taken from the kept file.
- **`behaviour` (built).** 64 requests of the kit's own seed, asked of a
  fresh process; each answer is the one kept in
  `packages/kit/app/answers.txt`, byte for byte (of a failure, its class
  only; of `throw_at`, only that it failed). Three controls: a page's
  words changed, another value saved, a `throw_at` that does not throw.
  Known to be strict: the order of a JSON object's names is part of the
  bytes, so a second language must write them as the app does.
- **`tree` (built).** The scanner's `project.generated.zig` for the
  adapter's copy is the one kept in `packages/kit/app/project.txt`: it
  names no file and no language. One control: one SQL text changed.
  - An adapter that names `leave_behind` under `absent` is held to
    `app/project_without_leave_behind.txt`, byte for byte too. The kit
    makes that file from a whole copy by taking the action's file out, and
    holds every whole copy to it as well, so no line is passed over and the
    adapter without the action is never the source. Two controls: a copy
    that declares it absent passes, and one that also changes an SQL text
    does not.
  - **NOT MET for Zig, and rightly:** the build does not read the SQL of a
    Zig prefetch in an app whose actions run beside the server, so the kept
    file's one-trip queries are `null` there and every read costs a second
    trip. Open, with the Zig adapter: the build learns that SQL, from the
    text or from the compiled actions.
- **`bytes` for Zig (built).** Its tests read every file the kit asks of
  it (`packages/zig/test/vectors_test.zig`, `tables_test.zig`), each run
  alone by `zig build test-zig-vectors`: `frames.json` with every frame
  held by a test, `pack_name_vectors.json` and
  `worker_result_vectors.json` among them.
- **`everything`.** The kit's app grows a worker, a cron, a live page and
  a packed file, each asked as the requests are.
- **`one-list` (built).** The kit asks the repository's check of the one
  list (`src/scripts/surface_check.ts --kit=<sdk>`), which reads an SDK by
  its language's compiler: nothing is the adapter's word. A kept
  exception is not met like any other difference. TypeScript's one,
  `matchRoute`, is no longer exported (owner, 2026-12-31).
  Controls in the check's own test and the kit's unit tests: a call on
  no row, a kept exception, a reader that read nothing, no reader.
- **`messages`.** Each build message names the developer's file and line;
  it waits for a second language's messages.
- **An unreadable CALL and a worker's process over shared memory**: asked
  over the pipe today, not yet of a served process.
- **A tighter sleep rule**: TypeScript at rest uses 3 to 4% of a
  processor; whether that is acceptable belongs to the work on waiting.

Built: every rule the report does not print as NOT CHECKED.

### From the reading of the whole bridge (2027-01-02, the owner asked what of it can be enforced)

For the next SDK batch. The SDK makes the first two impossible to get wrong; the kit checks the rest.

- [ ] **Only the core opens the connection and says READY.** TypeScript writes its own today; Zig and
  Rust go through the core. Comes with shared memory without a name, where the core opens both.
- [ ] **What an unexpected answer of the core means is one rule**, in `sidecar_core.h` and in
  `ADAPTER.md`. Today each adapter decides for itself.
- [ ] **Kit: ready in the time a server gives.** The kit waits 60 s (`ready_limit_ms`,
  `src/kit_serve.zig`), longer than a server's first start, 30 s: an adapter can pass and then not
  start. One constant for both.
- [ ] **Kit: one READY, and nothing after it on the socket.** The server ends a process that says more.
- [ ] **Kit: a wrong answer to a worker's query ends the process.** So in Zig and Rust; TypeScript fails
  that query alone and goes on. Decided: it ends, since what it reads can no longer be believed.
  `sidecar-protocol.md` says so too.
- [ ] **Kit: a worker that waits for a query's answer sleeps.** `sleeps` measures a process with nothing
  to do; TypeScript's worker looks again and again while it waits.
- [ ] **Kit: killed or frozen at a moment drawn from a seed.** `failure` kills at one chosen moment. The
  next process answers as before, and nothing of the first is left.

Each with an adapter that is wrong on purpose (`packages/kit/controls`), which the rule must refuse.

## Every fault found, and what holds it now

A mended fault is not done until its row is full: a question the kit asks
of every language, a small test in the adapter that had it, and both seen
failing with the fault put back. "Open" says what a row still lacks.

| Fault | The kit's rule | The adapter's test | Seen failing |
|---|---|---|---|
| TypeScript: a field put on `ctx` or `random` stayed for the next request | `nothing-left` | `failure_place_test.ts`, "a field put on the context" | both, seals taken off |
| TypeScript: `db` given to a function that could add to it | the build refuses it (`db_not_called`); the kit does not ask | the build's own | when the kit's action was first written |
| TypeScript: a first CALL cut short read as a shorter path or body | `malformed` | `call_cut_test.ts`, cut at each byte | both |
| TypeScript: a second CALL's fields cut short, refused as a throw | `malformed` | `call_cut_test.ts` | both |
| TypeScript: rows cut inside their last value read on into an earlier frame's bytes | `malformed` | `fuzz_test.ts`, a row set cut at every byte in a buffer that goes on; `call_cut_test.ts`, last value a text and a blob | `fuzz_test.ts` with the reader's check out; `call_cut_test.ts` with both guards out (the reader's check at its end, and each caller's refusal of bytes left over: each alone holds it); the kit by chance of where it cuts |
| TypeScript: bytes left over after a CALL accepted | `malformed` | `call_cut_test.ts`, 1 byte and 64 | both |
| TypeScript: a worker's CALL that ends at its id run with no data | open: the kit has no worker | `worker_host_test.ts` | the test |
| TypeScript: bytes after a query answer's rows accepted, in a worker and under `check` | open: the kit has no worker | `worker_host_test.ts`, `worker_run_test.ts` | both tests |
| TypeScript: the note on "not extensible" blamed `ctx` for the developer's own frozen object | open: `messages` is not built | `failure_place_test.ts`, "own" | the test |
| TypeScript: the same note told to pass `0` after a push onto the empty rows | open: `messages` | `failure_place_test.ts`, "pushes" | the test |
| TypeScript: a project that is not a module drops an added field without a word | `nothing-left` is met; no refusal is built, by ruling | none | not a fault of the rule |
| Zig: one bad value ended the process | `malformed` (a value with no type's tag), `after-throw` | `packages/zig/test/refusals_test.zig`, on its branch | open: not confirmed by its author yet; the kit when Zig is in it |
| Zig: READY's fingerprint was not real | open: the kit holds READY to the protocol, registry and build, not the fingerprint | `packages/zig/fingerprint.zig`, on its branch | open: not confirmed by its author yet |
| Zig: raw bytes of 0x80 and over in a query | `bytes`, by `query_param_vectors.json` | `packages/zig/test/vectors_test.zig`, all 1,088 rows, on its branch | open: not confirmed by its author yet |
| Zig: its test of the parameter vectors passed over 14 of 15 `sources` rows and every `lists` row | `bytes`: a case of each kind is damaged, and only rows the vectors mark may be passed over | `vectors_test.zig`, "each value, source and list a statement binds" | open: not confirmed by its author yet |
| Zig: the build let `catch { return; }` through, a catch that says nothing | closed another way: the owner took that build check out for every language; what a lifecycle says is held when it runs (`says-route` and its four fellows) | none | none |
| Zig: a page gets no client build step | open: no rule yet ("the same markup gives the same bytes after the build in every language") | open: the build's, on its own branch | open |
| Server: a worker's QUERY with bytes after its last parameter was run | not the kit's: the server reads it. `parse_query_payload` in `src/dte/protocol.zig` refuses it | "worker: a QUERY with bytes left over after its last parameter is not run: the run fails" in `src/sim_sidecar_workers.zig`; the unit test beside the reader; `fuzz_query_over` in `src/worker_dispatch_fuzz.zig` | the simulation test before the mend; the fuzzer on seed 167 with the check out |
| Server: a dispatch whose args end at the id, so a worker with no data | not the kit's: the server refuses it where it is dispatched, as a body that is not JSON | "worker: a handle that dispatches no data at all is refused, nothing applied" in `src/sim_sidecar_workers.zig` | open: it passed when written, the refusal was there already |
| Kit: the kept report held a count that changed with the seed | `controls.json`, `kept-stale`; the report is made again on every run | | when found |
| Kit: the control for `after-throw` was missed 1 run in 5 | its three controls; 8 runs on new seeds | | when found |
| Kit: TypeScript's fuzz test gave the row reader a buffer exactly as long as its input, so reading past the end could not show | `call_cut_test.ts` sends a longer CALL before each cut one | | with the guards out |
| Kit: a test's hand-made CALL was one byte too long, and passed | the reader refuses it now | `failure_place_test.ts` | when the reader was mended |
| Kit: the simulation skipped a server CALL it could not write as text, so a CALL of the wrong length passed | `calls_as_text_check` stops on one | | a byte planted after a server CALL |

Relatives looked for, by reading every reader of a frame (TypeScript, the
server, Rust): no other reader goes past its bytes. Rust's readers hold
every length and refuse what is left over; what Rust lacks is a test that
cuts at every byte in order. The server's reader of a worker's QUERY was
the one that did, and is mended. With that mend a QUERY whose parameters
are cut short or carry an unknown type fails the run; before, it was
answered as a query that failed. The server's other readers of a
sidecar's frames refuse what is left over: a handle's answer, a route's
answer and its declarations, a failure, a declined route, a worker's
RESULT, READY. The answer to a submitted operation's prefetch is refused
by the check a route's answer uses; its own test is a case of "worker:
the operation a run named is refused" in `src/sim_sidecar_workers.zig`,
seen failing with that check out. A READY of the wrong length has a unit
test only.

A worker's data is always there, JSON, at the least `null` or `{}`. No
handle can dispatch without it today: a Zig handle gives a struct, which
is written as an object, and a sidecar's dispatch that ends at its id is
refused. A log written before the server took JSON only (log format 5
and older) could hold a dispatch with no data. Such a log does not stop
a start, and no CALL is sent for it: the dispatch is ended as one that
got no answer. What is left is that the body of the operation that
reports its failure is then not JSON (`"data":` with nothing after it).
Read, not run; not mended, since no such log is known to exist.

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

**The owner, 2026-12-31:** "We need this tree on all adapters". The tree is the map
of an application's code (`code-map.md`, "2. The map drawn"). So an adapter is not
official until `kissly check` runs an application in it and the tree draws that
application. The kit's small application is the one to draw.

**There is a known hole** ("A known hole", below): an answer can be changed on its
way to the server, and the wrong value saved. Its first way is closed in the Zig
process code, which is the core (2026-12-31), and the transfer test plants every
fault against it as a library (`zig build test-transfer`). TypeScript runs on the
core. Its second way is open for good, by the owner's word, and the checksum on
every message is gone (protocol 32). What depends on the hole is marked **[hole]**.

**An adapter links the core once in a process.** Which cores are open is the
library's own memory: two copies of it in one process (the adapter's native
library and a plugin that carries its own) both open the same region as the
same process, and both run the same request. The header says so and nothing
checks it; a plugin reaches the core through its adapter, never by linking it.

1. **One repository, each adapter in its own folder that owns its checks.** The
   kit is made so that it runs on a folder from anywhere, so a split later is a
   move. The owner's choice.
2. **A small app made for the kit**, about twelve actions, one for each part of
   an adapter. Not the shop: it is 37 operations, has no files, and grows.
3. **Seven levels of tests.** Much exists, tied to TypeScript by name.
   Missing: the transfer test through an adapter's own loop, the random driver,
   and a way to give any of it another adapter.
4. **Each adapter brings its own planted faults**, a fixed list of names; the
   kit applies each and must fail.
5. **An adapter hands over a folder with fixed names** and one file of data.
   The kit prints one line a level.
6. **Built in the order pipe first, shared memory last**, so most of an adapter
   is tested before the dangerous part exists.
7. **A protocol change is one commit** that changes the server, the vectors and
   every official adapter.
8. **About three machines for each adapter** on a change; speed on main only.
9. **Before the outside person: two steps.** Node's newest version tested beside
   its oldest, and the hole's fix with its transfer test. All else after.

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

## A known hole: an answer changed on its way to the server

**What can go wrong.** A process writes its answer into memory it shares with the
server. If something else in that process writes there too, one value can become
another that still reads as a good answer, and the server saves it. Nobody is
told.

Both ways below were made to happen on purpose, with real separate processes
(2026-12-30). Neither has been seen outside a test.

| | 1. A handler given up on goes on writing | 2. A native library writes through a stale pointer |
|---|---|---|
| How | An adapter with threads lets handlers write straight into shared memory. A slow one is given up on, its place goes to another request, and it writes into that answer | Code that is not ours, in the application's process, hits an answer by accident, between its copy and the server taking it |
| TypeScript's adapter today | Not possible: the answer is built in private memory and copied once | Possible, judged very rare |
| The Zig process code before the core (2026-12-31) | **Possible with threads** | Possible, judged very rare |
| The core (`src/dte/shm_process.zig`) | Not possible: the handler is given no address in shared memory, and a ticket that is finished reaches nothing | Possible, judged very rare |
| Did the checksum stop it? (Gone since protocol 32) | **Not always.** On, one request's value was still saved in another's answer in 10 of 5,000 planted rounds | Yes: 1,000 of 1,000 refused. Off, a stray byte in a create was saved wrong in about 3 of 10 |
| What closes it | Private memory and one copy: 0 of 5,000, with the checksum on or off | Only a check of the bytes |

**Why the checksum missed the first.** The Zig process code made it over the
shared memory, after the handler wrote there. Damage done before that was stamped
as good. This is the code every adapter's core is made from, so it was mended
before anything was built on it: the core copies the answer once, from the
process's own bytes (`Core.publish`, `src/dte/shm_process.zig`).

**The fix:** a handler writes its answer in private memory; one function of the
core checks that the place is still held, copies the answer and finishes; no
adapter is given the shared memory's address. In both regions, requests and
workers. The copy costs 7 to 450 ns for 300 bytes to 32 KB, where one pass of the
checksum costs 140 ns to 14 us.

**The checksum is gone** (2026-12-31, protocol 32). That means living with the
second way, which no test can rule out. The owner accepted that (2026-12-30), over
a cheaper check at about 4% of a 9 KB page's speed.

**No mismatch is unexplained:** 8,159 lines in the logs of 173 CI runs all come
from tests that plant them. The end-to-end tests did not look at the real
server's log then, so one there would have gone by unseen; they do now.

**Fixed when:**

- [x] every answer, worker's result and worker's query goes from private memory
  through that one function (`Core.publish`);
- [x] a handler that goes on writing, planted on purpose, changes no answer, in
  both regions (`shm_process.zig`, the tests named "an abandoned ...");
- [x] every planted fault fails the transfer test (`src/transfer_driver.zig`,
  `scenarios`; the list is in `docs/internal/sidecar-protocol.md`);
- [x] an end-to-end test fails when the server's log says an answer was not whole
  and no test planted it (`src/dte/testing/bridge_log.zig`);
- [x] what is left of the second way is written in what Kissly promises
  (`../internal/database-guarantees.md`, promise 18; `../internal/sidecar-protocol.md`,
  "What nobody is told of").

## Changing the hand-off without breaking it

The core that replaces it, and its order of steps: `sidecar-core.md`.

The owner, 2026-12-30: "When we rewrite the adapter primitive, we need to make sure
that we don't cause any regressions or security issues". So, before the change is
merged:

- [ ] What the hand-off guarantees today is listed, each with its test. One with
  no test gets it first, and it passes on the old code before any code moves.
- [ ] Old and new are given the same calls and compared: answers byte for byte,
  failures, restarts, timeouts, workers' queries, cancelled calls.
- [ ] No throughput is lost, on both processors.
- [ ] It goes in small steps, and each can be undone alone.
- [ ] Who may read and write the shared memory is written down and tested: other
  users of the machine, one process in another's place, and one person's bytes
  left in a buffer that another's request uses next.
- [ ] Lengths and offsets are checked in the core, once, and in no language.
- [ ] A fresh attacker, who did not build it, tries to break it.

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
| **2 Hand-off** | On the core, for every adapter: `src/scripts/handoff_checks.sh` (models, the rule as C threads, herd7, ARM instructions), both sides under ThreadSanitizer (`src/handoff_tsan_test.zig`, its controls run by the script's `tsan`), and **the transfer test** (`src/transfer_driver.zig`): separate processes, millions of messages of random sizes both ways, each byte held against what a seed says it must be, worked out apart by the checker | The transfer test through each adapter's loop |
| **3 Behaviour** | `kissly check` plays `.test` files with the real handlers over pipes; `test-project` uses the real server | `test-project` names TypeScript (`new --ts`; `cli.zig:691`). A short list of real-server tests that take the adapter as data |
| **4 Random calls** | Seeded random requests for one adapter (`project_tests_check_random.zig`) | The driver: the same CALLs to every adapter over replay's pipe, answers compared. With one adapter: against answers kept in the repository |
| **5 Failure** | With real node in `project_tests.zig`: killed, stuck, endless loop, restart | The five rules of `multi-language-adapters.md` as one program given a command; an abandoned handler that still writes **[hole]** |
| **6 Speed** | `bridge_benchmark.zig` (branch `bridge-parts`): `bridge_<language>_take_<size>`, `bridge_<language>_answer_<size>`; node's is written | Processor time in place of elapsed time. Recorded, never refusing (`measuring.md`) |
| **7 Messages** | Golden files for the build (`src/testdata/`) | One list of situations; each adapter's run-time message for each, in one file, naming file and line. Today they are inside TypeScript's tests |

The transfer test compares in full, not by a checksum: a comparison says which
byte.

**[hole]** There is no checksum to refuse a message by, so levels 2 and 5 are what
stands in its place, and passing them is a condition of "official".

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
typescript, protocol 32, node 22.11: passed
```

**Official:** in our repository, this passing on both processors and both ends
of its language's versions, on every change, on the shared core, and the tree
drawn of `app/`: every action a branch, every status a leaf, the kit's tests moving
through it. The build and `check` write what the tree draws from, the same for every
language (`code-map.md`, "The same for every language"). **Unofficial:**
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
on every change (`ci.yml`, `core`).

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
| 2 | The hole's fix, the transfer test and TypeScript on the core **[hole]** | `sidecar-core.md`, steps 1 to 7 |

**After**, in order:

| | Step | Done when |
|---|---|---|
| 3 | Vectors: a writer for each, one list | No file without a writer; TypeScript reports each file read |
| 4 | The kit's app in TypeScript, with its tests | `check` passes; each row of section 2's table is reached |
| 5 | The random driver, TypeScript against kept answers | A planted wrong answer fails it |
| 6 | `faults/` for TypeScript | 10 of 10 noticed |
| 7 | `adapter.json`, and `test-kit` taking it | The kit runs with TypeScript named nowhere in it |
| 8 | Failure and messages as kit levels | The lines of section 5 print |
| 9 | The core as a library (`decision-adapter-core.md`) | Level 2 passes on it |
| 10 | The tree of the kit's app, once the build and `check` write what it draws from | It is drawn with no line of the app's source understood |
| 11 | A second language, when the owner says | The kit passes on it, and its tree is drawn |

Steps 3 to 6 are worth doing if no second language ever comes.

## Decided

By the owner, 2026-12-30:

1. **One repository**, each adapter in a folder of its own that owns its checks.
2. **An adapter somebody writes with a hand-off of its own is allowed**, and said to
   be unproved.
3. **The stopped Rust adapter is no longer built on every change.** It is marked
   stopped, and brought up to date when it is begun again.

By us, on the recommendations above; each is cheap to change:

4. A small app for the kit; the shop stays TypeScript's example.
5. The kit is a build step of ours until somebody outside asks for a command.
6. The markup of the kit's app is the same bytes in every language.
7. Node's newest version is tested before the first outside person.
