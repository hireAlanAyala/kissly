# MVP 2.0: what is in progress, next, loose and put off

**What is open and in which order: `roadmap.md`.** This page is the detail
behind it, as of 26 to 28 December 2026.

What was left then before someone else runs Kissly on their own computer,
with tools that show their application is right.
What it is all for: `../internal/mission.md`.
Each line points to where the thing is worked out. A line that says
"found" was seen and not acted on: it is here so that it is not lost.

## In progress (2026-12-26)

- [x] Writes commit in the order of their times, and `ctx.now_us`: #108,
  merged 2026-12-26.
- [x] The example shop says what is wrong beside the field: #130,
  merged 2026-12-26.
- [x] Nobody holds a connection without making progress: #131, merged
  2026-12-26. No speed lost.
- [x] Written tests, `tests/*.test` (`../internal/decision-test-format.md`): #135, merged
  2026-12-26.
- [x] Every call takes the same arguments, in every language
  (`../internal/decision-one-call-shape.md`): #143, merged 2026-12-27.
- [x] TypeScript refuses a whole number it cannot hold
  (`../internal/decision-adapter-core.md`): #137, merged 2026-12-26.
- [x] Handlers and workers are not given `SECRET_KEY`, which signs the
  login cookies: #132, merged 2026-12-26.
- [x] A test program that never ends names its seed and fails within
  minutes (the owner, 2026-12-26). #131 hung once on GitHub's ARM
  machine: a flaky test of its own failed, and on ARM a failing test
  program can loop for ever while it prints its trace. Not the server.
  Merged: #134.
- [x] What belongs in `server.zig` (`../internal/decision-what-belongs-in-server.md`): all five steps,
  #138 and #147, merged 2026-12-27. No speed lost in TypeScript, 0.8% in
  Zig, which SQLite without its locks for threads is to give back.
- [x] A written test says what a worker was told, `given {...}`: #150,
  merged 2026-12-27.
- [x] `kissly trace` says in the terminal where the time went: #149,
  merged 2026-12-27.
- [x] The errors that leave a developer stuck: #155.
- [x] Recipes in the docs, and the first: #157, made "Chaining actions"
  in #161.
- [x] Every SQL statement checked, and the database's promises listed: #158.
- [x] A site's data in a folder, one server on it by any name: #159.
- [x] The list an auditor reads, `audit.txt` (`check.md`): #162.
- [x] Backup, restore, and saves rescued when the database's file is
  replaced or deleted (`../internal/decision-database.md`): #163.
- [ ] What one request costs, measured 2026-12-26
  (`../internal/request-cost-findings.md`). Merged 2026-12-27 in #141: the
  frame checksum, reading a browser's headers, the check of a page for
  control characters, the signing key prepared again each time. On a
  rented machine: a page of 130 KB 70% more a second, a small page as a
  browser asks for it 11%.
  Still to do, in the TypeScript process: column names decoded again on
  every CALL. Real but too small to do alone: the route table searched
  again, SQLite's locks for threads it does not have.
- [x] A text that begins with a byte order mark (U+FEFF) reached a
  TypeScript handler without it, so writing it back changed the data:
  found 2026-12-26, fixed in #141, merged 2026-12-27.
- [x] The two measurements before `pack` is built, made 2026-12-26
  (`../internal/decision-pack.md`), and the limited loop after them. They led to the
  owner's choice: a bucket for a real site, a folder for development only.
- [x] The server looks only at the places for live pages that are in
  use: #136, merged 2026-12-26.
- [x] The server remembers prepared SQL for writes too, and keeps the
  memory SQLite frees: #139, merged 2026-12-27. On a rented machine
  accepted orders went from 5,054 to 11,082 a second, refused ones from
  19,291 to 25,957, stock transfers from 13,696 to 16,543; reads the same.

## The order after that (owner, 2026-12-26; `roadmap.md` has the newer one)

1. `kissly check`'s own random requests, its report (with the page an
   auditor reads: the rules, the steps, who changes what), a failing run
   made short and kept; then workers' ends; then `maybe` (`check.md`,
   all ruled).
2. A crash, the same request sent again. Runs that keep going until
   stopped: how a developer asks for one is not ruled.
3. The syntax that is ruled and not built (below), beside 1 and 2.
4. The shared core for the language adapters, then Rust on it
   (`multi-language-adapters.md`, "The shared core"). After SQL has one
   reader, the database's (the same plan, "First"). It does not hold
   up the rest. The owner stopped the Rust work on 2026-12-26 and
   took it up again since; on 2027-01-01 it is the first in the order.
5. Proof: an agent builds a small application from the documents alone,
   in isolation. The owner, 2026-12-26: a booking application, begun
   when the written tests, their guide page and the one call shape are
   merged. Rules first: before any code it lists each business rule,
   where the rule lives and the test that proves it. Then a second agent
   plants faults and tries to break the rules, and what gets through is
   counted against a list neither was shown. After that the owner builds
   a real one, and someone else runs it.

## The booking application, what it showed (2026-12-27)

An agent with the user guide, the tool and one page of what a studio's
owner wants wrote 62 rules before any code, then the application: 38
action and worker files, 71 written tests that pass in 24 seconds. A
second agent, shown neither the first one's notes nor the list both are
scored against, attacked it.

- **14 faults in the application**, each shown by a test that fails. None
  books a room twice, refunds twice or gets the month's sums wrong. The
  worst: a customer can make a booking that staff cannot cancel, because
  the id the page chose for it was already a key in the table of mails.
- **88 faults planted, 24 got through `check`.** The build stopped 10,
  the tests 54. Sixteen had no test, mostly a rule tested in one action
  and not in its sibling. Five `check` cannot see at all: three in what
  a worker is given or does, two in what puts things right after a crash.
  Two change nothing that lasts, and one was caught by `node --test`
  alone.

What it asks of Kissly, most important first:

1. [ ] **What a worker is told is invisible to a test.** An action that
   charged for one hour instead of four passed all 71 tests; so did a
   worker that used a new key for each try of a refund, which pays twice.
   Ruled by the owner, 2026-12-27: `given {...}` under the worker's end
   (`../internal/decision-test-format.md`). Merged: #150.
   - [ ] **The worker's own code runs in no test**, so the second of the
     two is still unseen. No design yet; it needs one of its own.
     `given` states what a worker was asked for, `check`'s workers' ends
     state how it ended, and neither runs what is between. To settle:
     what stands in for the outside service, and how a test says that a
     second try must not do the thing twice.
2. [ ] **Nothing says which rules have no test that would notice.** This
   is what pays for repeating checks (`decision-repeat-checks.md`). The
   auditor's page names a refusal no test reached. `check`, left running,
   breaks each rule in turn and names those no test noticed (the owner,
   2026-12-27: `check.md`, "What belongs in it").
3. [ ] **One slow service stops the others.** All workers share 16
   places, so sign-in mails waiting on a slow mail service stopped
   bookings and refunds. The developer cannot know this and should not
   have to: a design of ours.
4. [ ] **A mistake in the page itself goes unseen**: saving a room twice
   said that somebody else had changed it. Page tests, below.
5. [ ] **The same id in two tables.** The guide warns of nothing.
   `check`'s random requests are to use ids again, which would find it.
6. [x] The guide on roles (staff, customers, the first owner), on local
   dates and hours, and on where a setting a handler needs lives.
7. [ ] Small: one refused test stops the whole run; `at` takes no
   seconds; `check` does not say that it leaves `.test.ts` files out; the
   guide does not mention the most actions a step may run; the
   `tsconfig.json` of `new` refuses an import that `testing.md` shows;
   the guide points to files that somebody with only the tool lacks.

The guide says, since 2026-12-27: a rule in two actions needs two tests;
an id the page chose is the id of one row in one table; all workers share
the places, and what to do meanwhile; crash recovery is not tested. The
last two are to be taken out again when 3 and `check`'s crashes are done.

**The order from here** (the owner, 2026-12-27):

1. The fixes under way: `given`, the project's size, the errors that leave
   a developer stuck, and with them one refused test no longer stopping
   the others. `schema reset` refusing a file that is no database first.
2. The list an auditor reads (`check.md`), its rules and writers first.
   It names the refusals that no test reached, which needs no breaking,
   and the other actions that write what one action writes, which is what
   somebody who has just fixed a rule has to know.
3. The server remembers a request's headers once read (below), after the
   split of `server.zig`.
4. Workers: places for each, and work whose answer was lost
   (`workers-places-and-lost-work.md`).
5. Counting, on the booking application, how many conditions of its SQL no
   test depends on. Only then the tool that breaks each rule: designed,
   and it stands for 32 of the 88 planted faults and 7 of the 16 without a
   test, since no tool knows what a refund should be.
6. The remeasurement. The loop's first three turns come before 5.

**The first run, counted** (2026-12-27) from the session's record, by a
written method: 23% of the effort went to Kissly, not the 30% its agent
guessed (learning 7%, fighting 12%, architecture 5%), and 9, 13 and 6% in
the three turns of mending. A third of the 23% was two faults mended since
(an application that stopped compiling at 47 actions, a crash at 17
statuses). Labelled twice, 92% of the steps agreed: under five points
between two runs means nothing. The costliest left, in this order:

- [x] Signing a person in, written out in every test: all four agents wrote
  a script to write it. Asked again of the TigerBeetle adviser: not actions
  that live in `tests/` (they drift from what production does), but a named
  list of steps that runs the real actions, `ann plays sign_in {...}`. No
  writes, conditions or lists within lists; every step says its status;
  only the person's cookie and the database carry over; a failure shows the
  step and the line that played it. Approved by the owner, 2026-12-27, and
  built (`../internal/decision-test-format.md`). In the booking application the lines of the
  tests went from 6,552 to 4,995.
- [x] The 16 places all workers shared: each has its own now, fair workers.
- [x] What the guide did not say, found by experiment: how an application
  of some size is cut into actions, crons and workers
  (`../guide/actions.md`); `at` takes no seconds (`after 5s`
  does); `expectRows` takes a written number only.
- [x] The first build's refusals: `ctx` and `db` must have those names also
  when unused (the guide says so now); a new project refused an import that
  ends in `.ts` (mended).

**The remeasurement.** What it asks: does the agent spend its effort on
the business? The first run, by the agent's own estimate: rules and tests
35%, business code 20%, pages 15%, how Kissly wants things done 30%, over
half of it on the size limit and the crash of the build. An estimate is
not a measurement, so the second run is counted from the session's record,
and the first is counted again in the same way, by the same reader.

- The same brief to a new agent, with the documents and tool of that day.
  Only this can be compared with the first run.
- **Then another application, heavy on its interface, on Kissly and on
  Next.js.** The owner, 2026-12-27: interface-heavy full-stack
  applications on Next.js were a bad time, "which is what inspired
  Kissly". Bookings do not test that claim: their pages are plain. A
  dispatcher's board does: jobs dragged between people and hours, several
  dispatchers on one board at once, filters, editing in place, a form of
  several steps, a refused move put back with its reason.
  The same brief, model and time for both, each with its own current
  guide. What counts as better is written down before the first run.
  Counted beside the list below: screens that show something the database
  does not say (after a refused change, after somebody else's change,
  after going back, after a lost connection); what is lost while someone
  is typing; the time from a click to its result on a slow connection;
  code for state and for keeping copies equal. And how many of the
  agent's decisions were about the framework. Where Kissly's page is the
  worse of the two, that is written down as it is.
- Counted: the share of effort on Kissly itself (aim: under 10%); designs
  changed to suit Kissly (first run: 5 failure actions made one, 3 crons
  one, 2 staff actions one, some 20 refusals folded; aim: none); questions
  the guide did not answer; decisions about architecture the agent still
  took; rules on the hidden list; faults an attacker finds (14); planted
  faults that get through (24 of 88).
- One run is one run: differences of a few points say nothing.

**The loop is the real test** (the owner, 2026-12-27): nobody, person or
AI, writes every business rule right the first time, so Kissly is judged
by how the rules get better, not by the first try. In the booking
application roughly ten of the 14 faults were in rules that had been
written down and were wrong in a corner: "a day before" on the day the
clocks change, a refund the company refuses for good.

- One turn: somebody attacks the application and says what is wrong as a
  customer or the studio would, in a sentence, not as a test. An agent
  with the documents alone finds it, says the rule, fixes it and leaves
  a test that holds it. Then the next attack, by a new attacker.
- Counted each turn: faults the attacker finds (it should fall: 14, and
  then?); fixes that broke another rule, and whether `check` said so;
  faults fixed in one action and left in its sibling; faults that came
  back; time from the sentence to the fix; the share spent on Kissly.
- Three turns on the booking application, begun when a project of its
  size compiles without being bent, before the tool that breaks rules is
  built. The same again after it: the difference is what the tool is
  worth.

**Turn 1** (2026-12-27): 14 complaints in customers' words, 14 fixed, each
with a test seen to fail without its fix, in 31 minutes. One fix broke
another rule, and `check` said so. By the agent's own estimate 15% of the
effort went to Kissly (30% in the first run); to be counted from the
records. What it asks of Kissly:

- [x] An apostrophe in the text of a template inside a template stops the
  build with "render has no body here": a wrong reason, and a wrong refusal.
- [x] Sign-in mails took every worker's place, and refunds waited behind
  them: fair workers (`workers-places-and-lost-work.md`), two complaints.
  Built 2026-12-27: each worker has its own 16 places, and leaves two of
  the 6 processes to the others.
- [ ] `check` passed the application with all 14 faults in it, and
  `audit.txt` pointed to none.
- [ ] A test cannot take a value out of a page and send it back.
- [ ] When a cron runs within a test has to be worked out by hand; it caused
  most first failures of new tests.
- [x] The guide has no page about moving to a newer Kissly, and nothing says
  that a Dockerfile still starts the server with an option that is gone.
- [ ] Notes that say nothing is wrong bury the lines that matter in what
  `check` prints.

**Turn 2** (2026-12-27): 9 complaints, all fixed by the agent's word; by the
attacker's own tests 8 are, and the ninth rule is kept in two of the three
actions it holds for. `check` passed with that. Framework: 13% of the
effort, by the agent's estimate. What it asks of Kissly beside turn 1's:

- [ ] **A rule kept in some of the actions that write the same thing.**
  `audit.txt` names every action that ends a hold, and nothing points at
  the one a new rule left out. Both turns had one.
- [x] Fair workers again, the worst find of the turn: one person whose bank
  is silent takes all 16 places, and nobody can book or sign in. The
  application now counts for itself, which it should not have to. Built
  2026-12-27. One person can still take all of the bank's own places; a
  limit for each person is still the application's.
- [x] The step of a test that ends in `no_room` does not say what that is.
  It names the worker, what holds its places and what to do.
- [ ] A test that names a new status is refused by the build on the code
  before the fix, so it cannot be seen to fail there.
- [x] The note "written once, a letter from" was shown 18 times and was
  never right.

**The interface trial** (asked for by the owner, 2026-12-27, done): the
browser's side was tried with drag and drop once, before its engine was
built, and never with a table or a drawing. Three pages in a real browser,
on the default primitives and without live pages, which are for later.
The owner's rules for them:

- What the browser holds is signals.
- What signals cannot carry is broken into smaller pieces, or makes a trip
  to the server: that is the way out.
- For quick feedback, or a loading state while the server answers, the
  browser sets a signal and the server's answer resets it.

It goes before the comparison with Next.js.

What came of it: all three pages work with the primitives as they are, and
no new one is needed. A key or a pointer reached the screen in 4 to 17 ms
(median), 38 ms at worst, on a busy machine. A signal carried what was
typed, dragged and drawn. Plain JavaScript did the rest: focus, measuring,
and putting a dropped card in its new column. What the pages had to find
out for themselves, worst first (how it felt, and what we do about
each: `../internal/client-heavy-pages.md`):

- [ ] A write that failed looks saved. The call's promise resolves on the
  framework's failure page too, so a page that shows a change at once and
  clears its mark after the `await` keeps showing what the database does
  not have. It was designed so (`client-light-state.md`). Both advisers
  say to change it: such a call rejects. Being built.
- [ ] A call can reject, after 30 s with no answer, and the guide does not
  say so. Without a `catch` the page says "Saving" for good.
- [ ] Two answers that cross, each drawing the whole table, leave the
  older value on the page. The guide is to teach the two ways out: answer
  with only what was written, or keep one call away at a time.
  A line for a page's saves was designed, tried and parked
  (`../internal/decision-order-and-repeats.md`): the guide teaches it.
- [x] Write the three pages again, and count the lines and the mistakes:
  `../internal/client-heavy-pages.md`, "Written again".
- [ ] A handler written in a file that does not declare the signal it sets
  builds, and throws in the browser: `held is not defined`. Part built: the build
  refuses a *call* of a function that nothing in the file defines
  (`client_function_unknown`) and a `page.sig` of a signal nobody declares
  (`client_signal_unknown`). A name that is only read or set still passes
  (read in `src/client_unknown.zig`).
  Found writing the recipe "One source of truth".
- [ ] A value typed again while its first save is away is lost, with no
  word, when every cell holds an input the answer draws.
- [ ] One `saving` signal is right for one save. For several, a signal
  holds the list of those not answered.
- [ ] A card that changes list keeps the focus only when the answer sends
  the element round both lists.
- [ ] The build's help says a list "is one parameter"; an array throws,
  and `JSON.stringify` is meant.

**The planted faults are the measure of `check`.** The 88 edits are kept,
with the application, its tests and the 14 failing ones. After each new
tool (`given`, the auditor's page, random requests, breaking each rule,
crashes) they are planted again and what gets through is counted: 24 of
88 today. The application's own 14 faults stay in it: random requests are
to find what they can of them.

**Errors after the build that leave a developer stuck**: 67 found on
2026-12-27, each made to happen. To fix first: `schema reset` deletes
whatever file it is given; a worker or a handler that throws is not placed
in the developer's own file; a worker's failed `fetch` does not say why; a
promise left to fail is called our fault, and `check` passes it; a loop
without end has no place. Two repairs close many: use at run time the
paths back to `src/` that a failed load has already, and print the place
that a page's script carries. The build's own errors are still being
looked through; both lists are then fixed in one branch.

Being fixed: a project of 47 actions did not compile, and one action with
about 18 statuses crashed the build; and the errors that leave a developer
stuck, of which a list is being made.

Settled by the owner, 2026-12-27: checks and the steps of tests are
repeated, not shared, but for the way to where a test begins, such as
signing in, and tests are not written before the code
(`../internal/decision-repeat-checks.md`).

## Pages tested without a browser

Approved by the owner on 2026-12-26, with its trial: `page-tests.md`.
After the written tests of actions.

## Files: `pack` and `unpack`

In MVP 2.0 (the owner, 2026-12-26). How a page sends something too large
for a request, a photo: the bytes go to a store, the action carries a
reference, a worker reads them. What the owner decided and what was never
settled before: `client-light-state.md`, "Large data".

Approved by the owner on 2026-12-26 and written out in `pack.md`: the
same application code whatever the store, one flow shaped by the cloud,
and a real cloud account tried first. A real site keeps its files in a
bucket; a folder is for `dev` and tests only (the owner, the same day).

- [x] The trial on a real Cloudflare bucket, 2026-12-26 (`../internal/decision-pack.md`): it
  carries the design. AWS, Safari and a real outage were not tried.
- [ ] Next: the store's contract and the faulty memory store.

## Ruled, not built

From `syntax-audit.md` unless said otherwise.

- [ ] The shop's `charge_payment` decides: it compares the amount and picks
  between charged and declined. It is to carry the answer to one action,
  `payment_answered`, and `docs/guide/workers.md` with it
  (`../internal/decision-workers-carry.md`).
- [ ] One set of worker pages out of three: the site's Workers (Rust, what a
  worker is) and Small workers (TypeScript, how to write one), and the
  guide's `workers.md` (693 lines, everything). One short page to start
  with, one to look things up in. The guide's is 1,200 words since
  2026-12-28; the site's two are left.
- [x] `ctx.dispatch` becomes `ctx.call` (owner, 2026-12-27): which call of
  which page this action is. "Dispatch" is our word, and in React it is
  something one does, not something one reads. Breaking: the SDK, the guide,
  `docs/guide/action-order.md`, the examples, the name in a kept call.
- [x] Webhooks: the recipe "Ask, don't trust" (owner, 2026-12-27). The
  message only names the charge; a worker asks the bank, an action decides,
  and a cron asks about what no message came for. So a false message, a
  repeated one and a lost one all do no harm, with what Kissly has now.
- [ ] Later, when an application needs it: `// signed`, for a service that
  cannot be asked, and `// http`, an HTTP code chosen now and then. The
  design stays approved (`webhooks.md`); neither is needed for MVP 2.0.
- [ ] **A command that prints an action as a raw HTTP request** (the owner,
  2026-12-27), for a caller that is not a browser, such as another service.
  The build knows the method, the address and its parameters; a call kept
  by `dev` can give a real body. Printed as a `curl` line, plain text. The
  command's name is not ruled. To settle with it, since such a caller meets
  each of them:
  - the answer is HTML or page events, made for a page, not data;
  - a request that failed is answered 200 with a page, so the caller cannot
    tell (`webhooks.md`, `// http`, is part of an answer);
  - who the caller is: only the cookie names a user (`// signed` covers a
    service that signs);
  - the names of the body's fields are only as sure as the calls seen, until
    an action's input is declared (`developer-primitives.md`).
- [ ] **`status`: what the server is doing now** (proposed). Requests,
  workers, crons, live pages, processes; the health address uses the same
  facts. First of the three: the server guide needs it. The split between
  these and the records: `repl-and-status.md`.
- [ ] **`repl`: what an action would do** (the owner's goal of April 2026).
  The first part is built (#196). The rest is paused by the owner
  (`../internal/decision-repl-paused.md`).
  Run by name, address or reference, on given, made-up or recorded data, one
  phase or all, nothing saved. The raw HTTP request above is one of its
  options. After `check`'s random requests.
- [ ] **Each phase's and query's time in the records the server keeps**, so
  that a slow request can be explained afterwards. No new command.
- [x] Every `db.queryAll` has a `LIMIT` with a fixed number, or the
  build refuses it.
- [x] Two routes that match one address: fixed text wins over a
  parameter; where that does not decide, a build error.
- [x] `ctx.id` is `null` when there is none.
- [x] The locale handlers see is `en_US`.
- [ ] The shop follows "the handler decides, the database is thin"
  (`../internal/decision-application-rules.md`): the few constraints that
  are decisions (a paid order names its charge, a line's total, an order
  has items) become `assert`s in the handlers that write them.
- [x] A cron's prefetch may use a computed parameter.
- [x] The command line and the project's files (pieces 14 and 15), and a
  CALL as text (piece 16).
- [ ] A route's `null` only for a request no page sends: the shop does
  so with #130.
- [ ] `// writes:` on a handle (`draft_handle-write-ownership.md`): when is
  not ruled (`roadmap.md`).

## Errors, and the untried parts of running an application

The owner, 2026-12-27. What an error owes its reader:
`../internal/decision-error-messages.md`.

- [ ] **The system that keeps errors clear** (`errors.md`): decided
  2026-12-27. One shape everywhere, a name for each, a test that causes
  each. Begun.
- [ ] The 114 bad errors of the build and of everyday development: being
  fixed.
- [ ] **What running an application does to its data.** Tried on a clean
  machine with the guide alone, 2026-12-27: 38 stages, 16 never tried
  before; 28 finds. Eight kills and stops and a reboot under load lost
  nothing, and a migration of 400,000 rows went well. What loses saves
  comes before new features:
  1. A deployment that replaces the project's folder took the database
     with it: 150 of 150 saves, without a word. The guide's own command
     led there. The guide is corrected; the server does not notice yet.
  2. With less than 130 MB free the failure record fills the disk; the
     next start calls a sound database damaged, and following its advice
     loses saves.
  3. A backup copied over a running database, or beside the old `-wal`,
     damages it, sometimes in silence.
  4. A database under a second name (a link) gets a second server.
  5. One save while the clock is years ahead dates every later one so.
  Mended, all five: `../internal/decision-database.md`, "What was weighed for
  a site's data".
- [ ] **The server's own log goes**: one durable thing, the database.
  Decided: `one-durable-thing.md`. After the first four steps above, with
  the workers' rows.
- [ ] **The database's guarantees, each with its proof**: 8 of 35 are
  proved today and none of the floor's nine whole. Decided:
  `database-guarantees.md`.
- [ ] MVP 3.0 (the owner, 2026-12-27): the page's side in the same form,
  what an answer on the page promises, each with its test. Why, and what a
  runner that is not a browser would need:
  `../internal/decision-page-runner.md`.
- [ ] Three things nobody holds with SQLite, found by listing what a
  database's adapter owes (`../internal/decision-database-adapter.md`):
  another program can write to the database of a running server; a query
  that does not end stops everyone; nothing tells a developer that rows
  without ORDER BY have no order.
- [ ] An audit trail: who changed what, on the tables a developer names.
  To be designed.
- [ ] The rest of that trial: every failure is answered 200, so a monitor
  sees a working site, and there is no address that says ready; a build,
  or `npm ci`, in the folder of a running server; a service without a
  working folder; the first start as root; Docker's option for io_uring;
  a build with 512 MB of memory; Node 18 let through; the log grows for
  ever; no page of the guide for a server on the internet (a unit file, a
  proxy, and that five node processes take about 380 MB). The database
  file can be read by every user of the machine; the site listens on every
  address, with no option; `scaling.md` has a command and a proxy
  configuration that do not work; a proxy that rewrites `Host` has every
  button refused, and the log does not name it; log lines carry no time,
  and nothing says which request was slow; a network folder is accepted
  though the guide says it is refused.
- [ ] Not tried yet: WSL, ARM, companies that run containers, months of
  uptime, a database of many GB, a deployment in the middle of a cron.
- [ ] Every text that can reach a developer from the running server, the
  commands, the browser and `check` is caused by a test and committed, as
  the build's are. After the 114, which change the same texts.
- [ ] `kissly dev` says how long it has been compiling. A large
  project takes half a minute, and "building..." alone looks stuck.
- [ ] A query that the server runs ahead of a one-trip call does not
  appear in a trace, so a slow one cannot be seen there.

## The guide, in sections that are read one at a time

Asked for by the owner, 2026-12-28: "Add the guide as a todo and let's also
add a break up into sections that can be consumed at the time".

The guide is about 58,000 words, before 30,000 more of build errors. Its
longest pages are read whole by nobody: `sidecar-protocol.md` 10,700,
`build-dev-deploy.md` 6,800, `failures.md` 6,300, `workers.md` 5,900. An
agent pays for each page it opens, needed or not.

Measured, 2026-12-28, after the owner worried about giving an agent what it
does not need. The guide is now 100,900 words in 24 pages, and two pages
are 40% of it: `build-errors.md` (30,000) and `sidecar-protocol.md`
(10,800). The two agents that built the booking application took in about
118,000 and 166,000 tokens from commands that read the guide, repeats
included, and about 57,000 and 46,000 of those in their first 13 commands.
Two cuts need no experiment and go with the project's agent file: the
protocol leaves the guide, and `AGENTS.md` says to search the build errors,
not read them. The rest waits for what experiment 1 shows.

- [x] **One page to begin with** (`start.md`, 2026-12-28): enough to build a first feature, and
  nothing else. It names the page to open for each thing that comes after.
- [ ] **Sections** (steps 1 to 4 of eight are done: `guide-sections.md`), in the order a developer meets them:

  | Section | What it answers | Pages today |
  |---|---|---|
  | Start | how do I build my first feature? | your-first-app, what-is-taken-care-of |
  | Actions | how do I read, decide and save? | prefetch, where-a-rule-goes, pagination, sessions |
  | The page | what does the person see, and when? | after-a-write, action-order, live-partial-updates, assets |
  | Outside a request | how do I call a service, or run on a schedule? | workers, cron |
  | Is it right? | how do I test it, and find a fault? | testing, testing-workers-and-time, testing-check, failures |
  | Running a site | how do I put it online and keep it there? | build-dev-deploy, on-the-internet, scaling |
  | Look it up | reference, never read through | build-errors, reference-cli, reference-limits |

- [ ] **Each page is read alone, in one sitting**: about 1,500 words at
  most, one question, the answer first. A longer one is split where its
  question changes. A side subject is a link, not a paragraph.
- [x] **The list of pages says when to open each one**, and how long it is
  (the last table of `start.md`).
- [x] `sidecar-protocol.md` is for whoever writes a language adapter, not
  for an application's developer: it moves out of the guide.
- [ ] The three pages about workers become one ("One set of worker pages
  out of three", above).

When: after experiment 1. It shows which pages an agent opens, and in what
order; the first page is written from that and not from a guess. Done when
a new agent builds a first feature from the first page and what it links.

## The build's structure

Asked by the owner, 2026-12-28: can the build grow safely and correctly? A
design session and the TigerBeetle adviser: its checks are sound and rules
can be added. A second language or database cannot be yet: the order the
checks run in decides results, nothing holds the build's whole output, and
one source is read by several readers.

- [ ] **A small set of projects with planted mistakes** through the real
  build, correct code beside each, the whole output kept in golden files.
  Proof: take each check's call away in turn; a golden file must change.
- [ ] **Ordinary code, and a planted mistake behind it** (2026-12-28), in the
  same set. Each form of JavaScript that text readers get wrong (a regular
  expression with a quote, a brace or a backtick, a template in a template, a
  comment in a template's hole, division) stands twice: alone, where the
  build must accept it, and before a forbidden call on the same line, where
  the build must still refuse the call. The regular expression failed both
  ways, and `todo.md` had said so without either being tried. A language
  adapter brings the same two lists for its own language.
- [ ] **Two holes**: a file that does not parse is passed over by one check
  (`annotation_database_use.zig`), and two readers can disagree on where a
  function ends. Both become errors.
- [ ] **Pure moves**: what writes the generated files, and the types of the
  facts, leave `annotation_scanner.zig` (249,760 of 262,144 bytes). Then
  tidy refuses a check that imports the scanner.
- [ ] Only then is `scan` cut into its stages, in today's order.

Left as it is: no `Check` type, no table of checks, no layer for databases
before there is a second. When: after the branches that change these files
(names, shared steps, files).

## Found, not acted on

In the server and the build:

- [ ] The server reads a request's headers again from their start each
  time more of the request arrives. Ordinary requests do not notice. A
  client that sends a large body one byte at a time could cost some
  seconds of the server's time a request (estimated, not measured), many
  times what it costs the client. Remembering the headers once read ends
  it. Old; found by a review on 2026-12-26.
- [ ] Under a mix of reads and writes the TypeScript process runs at one
  of two speeds, about 13,100 or 15,700 requests a second for the whole,
  and keeps it for the run. On main as well; the server's work is the
  same in both. Why is not known. Seen on the rented machine, 2026-12-26.
- [ ] Three checks of the browser test fail in WebKit (two in section E,
  one in P), on main as well. WebKit is not in the gates.
- [ ] `guide/scaling.md` says about 55,000 requests a second on one core,
  which is older than every number in `internal/`. Measure again once the
  open pull requests are merged.
- [ ] Section T of the browser test failed once in Firefox: a broken
  image's own handler never showed its result. Not seen again in 660
  loads, so not known whether the browser or the engine lost the event.
- An aborted live stream may keep its place for up to 5 seconds: Chromium
  sometimes keeps the connection to use it again. A page that opens the
  stream again replaces it sooner.
- [ ] `integration_tests.zig` picks a free port, closes it and starts a
  server on it, so another test can take it first: the likely cause of
  one failed run on 2026-12-26, whose log did not show the server's error.
- [x] `<button id="insert">` in a render is refused by the build, which
  takes the word for SQL (seen in the trial of `page-tests.md`).
- [ ] SQL's `'localtime'` and `'utc'`, and `total_changes()`, are not
  refused, though their answers do not come from what the handler was
  given (`syntax-audit.md`, `decision-database.md`).
- [ ] Adding `?? {}` after a `JSON.parse` in the shop made five actions
  take two round trips. Only the build's trip report shows it.
- [x] `server.zig` was within 1 KB of the 256 KiB limit on a file. It
  is exempt by name now, and says at its top what belongs in it: a part
  leaves it for the state it owns, not for room.
- [ ] Several older `decision-*.md` files contradict later rulings
  (`../internal/lifecycles.md`, its end).

In the example shop:

- [ ] A login code can be asked for without limit, with five guesses at
  each.
- [ ] Editing a product, moving stock, placing an order and completing
  one answer with messages, but no page has a form for them.
- [ ] The limits on what a person types are in the handlers and not in
  the schema, and a row written before them can still break the lists of
  an old database.
- [ ] Stock lost to orders cancelled before #124 is not given back.

In the tests and measurements:

- [ ] `test-production`, the comparison of the simulated server with the
  real one, is not one of the gates: it is run by hand.
- [ ] A test run leaves its shared memory in `/dev/shm`: about 4 GB had
  gathered. A test should remove its own.
- [ ] `compare` takes one read, and fails only below 0.93, so it cannot
  show a loss of 3%, which is more than the owner accepts. The
  throughput log has no writes.
- [ ] Two tests fail now and then: Rust's
  `a_worker_reads_rows_into_its_struct` (it swaps the process's panic
  hook), and "a sidecar socket that cannot be made stops the server",
  when its random port has shared memory left over.
- [ ] The nightly run of seeds has not been seen to start by itself yet.
  First one due: 2026-12-27, 08:17 UTC.

## The whole toolbox, and what it does not cover

2026-12-26, counted for the owner and put to the architecture chat.
Eighteen tools in the finished state, behind six commands (`build`,
`check`, `failures`, `replay`, `trace`, `benchmark`) and four things a
developer writes (`assert`, constraints, `.expectRows`, `maybe`).

- Built: the build's refusals, `assert`, constraints, `.expectRows`,
  `failures`, `replay`, `replay --all`, a CALL as text, `trace`.
- Being built: written tests.
- Planned: `maybe`, random requests, simulated trouble, shortening, the
  report of what was reached, runs until stopped (`check.md`).
- Built since: `kissly benchmark`, for any project. It runs an earlier version
  and this one side by side, which is also the guard against an application
  getting slower (`../internal/decision-user-benchmark.md`).

Not covered by any of them. Proposed, none ruled; each is an ability of
a command there is, not a new one:

- **Slow as tables grow.** SQLite can count the rows a query walks
  through. That is the same on every machine, so `check` could compare
  it where a time could not be compared.
- **Load from the project's own tests and recorded requests**, for
  `benchmark`. Times are reported, never a failure.
- **A migration against real rows.** The build proves the tables, on
  empty ones. Run on a copy of the real database, then the tests.
- **Links and forms that lead nowhere.** `check` follows those of each
  page it is answered (the owner's note of March 2026: crawl first, a
  browser second).
- **The page in a real browser**: a button that clears the wrong thing.
- **The code of a worker itself.** `check` decides how a worker ends and
  never runs it, so one that charges the wrong amount passes.
- **An upgrade with work in flight**: a page opened before it, a worker
  dispatched before it.

## Everyday features an application lacks

Counted 2026-12-26 for the owner; not ruled unless said.

- A person sent to another page: JavaScript, `page.run("location.assign(url)",
  { url })`, no primitive (the owner, 2026-12-22, and again 2026-12-26).
  The guide does not show it, nor the page a signed-out person opens.
- An address no action has is answered with the bare text "invalid
  request".
- An answer is HTML and nothing else: no CSV, no PDF. Asked in the
  design of `pack`.
- A call from another service (a payment's webhook) cannot be checked, and
  one the server failed to carry out is answered 200, so it is not sent
  again. For a service that can be asked, the recipe "Ask, don't trust"
  makes both harmless; for one that cannot, the design is approved and
  waits (`webhooks.md`).
- Text search is `LIKE`: SQLite's search index is not built in.

## Decided against, or as it is

- A half-sent request keeps its place for its 20 seconds even when every
  place is taken: giving it up sooner would cut a person on a slow link.
  Asked of the owner, who asked what TigerBeetle would say: most likely
  that one limit is enough. Left so.
- No limit by address in the server: behind a proxy every client has the
  same one. The guide says to set it in the proxy.
- `rules.sql`, `before.` and a table of the step just run: not in the
  first version, or refused (`check.md`).
- `unreachable`: `assert(false)` says it.
- Under a load of 60% reads, #108 makes writes 12 to 16% fewer and
  reads more, 7.6% more in all. The owner keeps that split
  (`../internal/decision-mutation-turn.md`).

## Put off by the owner

Not to be brought up again until the owner does: escaping of text in
TypeScript, live pages' open problems, types, forms that work without
JavaScript, a license, macOS, the first release and its install, the
README, the framework's own fuzzing around the clock, a database without
SQL.

- #38, a worker's work through a machine failure, stays open and held:
  its cost is too high until writing to the disk is made cheaper (owner,
  2026-12-23).

## Ideas for later

- Break a handler on purpose and say whether any `assert` or constraint
  noticed (`check.md`, "Looked at elsewhere").
- A machine kept for measuring, so that a benchmark does not share one
  with builds.
- Design sessions of their own: what a database's adapter must state for
  the build to hold SQL to it, and live pages.
- Try it on a Windows computer with WSL 2 and on a Mac with Apple
  Silicon (`HANDOFF.md`). Nobody has yet.

**From the fourth attack on the booking application** (2026-12-28). All its
faults were business rules. What could have pointed at them:

- [ ] `audit.txt`: for each column, the actions that write it beside those
      that decide by it. A tick that once only said "they came" began to
      decide about money, and nobody went back to the actions that write it.
- [ ] `audit.txt`: which side of an `OR` in SQL, or of a `?:` in a handle, no
      test reached. Two faults sat on such a side.
- [ ] A check that repeated texts marked as kept the same are the same.
      One condition stood in eight places. We repeat on purpose, so a slip
      between copies is worth showing.
- [ ] Guide, workers: a mail sent is not a mail in time; and decide by the
      other service's clock where it gives one.
- [ ] Guide, crons: when a cron leaves people until midnight, ask which other
      actions can end the same row sooner.
- [ ] **A list cut off at its `LIMIT` says nothing** (TigerBeetle's adviser,
      2026-12-28). The booking action decides "taken" from a list with
      `LIMIT 25`; a 26th row would be left out in silence. Only the server
      sees that a list came back full, so part of this is ours. `dev` and
      `check` could say it: "`live` came back with 25 of 25 rows; were there
      more?" A page of a long list is full on purpose, so first count on the
      example applications how often it would speak for nothing. Until then
      the guide and `AGENTS.md` ask for an `assert`.
- [x] **Speed, measured again** (owner, 2026-12-28). Requests a second on a
      rented machine, the same pages, data and save settings; medians of five,
      every save counted, a second machine within 3%:

      | | Kissly | Fastify | Express |
      |---|---|---|---|
      | Two cores, nine pages to one save | 31,500 | 32,800 | 25,200 |
      | Two cores, pages | 32,200 | 44,100 | 30,900 |
      | Two cores, saves | 17,600 | 13,500 | 10,900 |
      | One core, nine pages to one save | 656 | 20,100 | 14,300 |

      May be said: level with Fastify and ahead of Express on two cores, with
      one request in ten a save. May not be said: faster than Fastify; sparing
      of the processor (3 to 4 times theirs at light load); anything of one
      core; that saves survive a power cut.
- [ ] The docs' April numbers are replaced by these, and the scripts published.
- [ ] **One core.** The two processes of a server take turns badly on it, and
      the cheapest servers have one. Put off until after the first outside
      people (owner, 2026-12-28); the guide asks for two cores until then. The
      speed on two cores may not fall.
- [x] **Agents that read a feature when it is whole**, one for each part
      (owner's idea, 2026-12-28), are a step of the level Serious
      (`../guide/level-serious.md`). Tried on the
      booking application: four of them took under four minutes side by side;
      one agent for everything took longer, found 3 things, and called the
      pages clean where 6 were found. Six rules they said no test holds were
      broken together, and all 127 tests passed. They name two of the fourth
      attack's eight finds, so an attack stays. One application, one run each.
- [ ] **Prove, or drop, that Kissly's parts suit specialist agents** (owner,
      2026-12-28). The claim: every action has the same steps, the deciding
      step gets all it needs handed to it, and outside calls are in workers
      only, so an agent can judge one part by itself. With the Next.js
      comparison: the same readers on both applications, the same
      faults planted in both, three runs each. Count the real findings, the
      false alarms, the time and the tokens. Count apart the rules that span
      several actions, where the split may work against us. Nothing is said
      of it on the site before that. Convex, Elm and Redux split in part the
      same way: look at them before claiming to be the only one.
- [ ] **Speed under real use, in the Next.js comparison** (owner,
      2026-12-28). The same application on both, on one rented machine, in turn,
      with the same rows: many of them, as after a year, not a test's ten.
      What counts as better is written down before the first run.
  - **Who learns of a slow page before a visitor does?** The same faults
    planted in both: an index dropped, a list without an end, a query for
    each row where the framework allows one, 50 ms of work in the middle of
    a request. Which does each framework's own tools name, when, and how many
    lines were read to find it? A tool that must be added is counted as added.
  - **What does it take to load the application safely?** Lines of script
    written, whether signed-in paths and saves are in it, and whether a card
    could be charged or a live site written to by mistake.
  - **Does it hold as rows grow?** The waits (half, 99 of 100, longest) at the
    same visits a second, on few rows and on many. Counted from when a visit was
    due, so that a server that falls behind cannot hide it.
  - **What does one slow action do to the others?** Our handlers answer one
    request at a time and saves take turns, so this may go against us: it is
    written down as it is.
  - **After each change of a rule**: did a page get slower, and did anything say
    so?
  - Kissly's half uses its own benchmark and the query lines of `check`, both
    designed and not built (the owner has the design). The same outside load
    tool measures both sides, so that neither is judged by its own.
- [ ] **A list of where actions meet**: for each column, which actions change
      it, which decide by it, which pages show it, and who calls whom. All of
      it can be read from the SQL (a script did, 198 of 198 statements).
      Tried on six readers of the booking application who looked only between
      actions: 4, 4 and 2 of eight known faults with it, 1, 2 and 3 without.
      Not shown to help, so not built. Its better use may be before a change:
      who depends on this column? Try that in the year of changes.
- [ ] **A comparison gives both sides the same help** (2026-12-28): the other
      framework gets an `AGENTS.md` as good as ours, the same loop with its
      own parts, and the version each run used is written down. Else we
      measure our instructions and not our framework.
