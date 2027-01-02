# `check` runs what a change can reach: the design

2027-01-02. Design only; nothing built, nothing measured here. Every figure is one already
recorded in the repository, with its place. "Read" means I read it at that place on main
(e871146c); "inferred" means I reasoned it and nobody has tried it.

## In short

- **Do not select. Hold.** A test that passed is kept with a hash of everything its run read.
  While that hash is the same, the test is not played again and is said as `skipped`, never as
  passed now. Played again it would give the same bytes: `check` already promises that, and
  already tests it. So this form is as sure as today, and it is the only one of the four that is.
- **What a test read is known from its last run, not guessed from the code.** A test names the
  actions it ran. A change inside one action's own functions reaches the tests that ran that
  action, and no other. Tables do not come into it for written tests: a test that never ran the
  changed action cannot see what it now writes.
- **When it is not certain, everything is played**, and one line says why.
- **The random requests stay whole for now.** Their number does not grow with the application,
  they take the smaller part of the time, and every way to cut them is less sure than today.
- **Selecting is half of the answer.** After a query changes, `check` compiles a server of its
  own for 21 s, as long as all the tests of the largest application we have. Holding does not
  touch that; linked tables do, once they reach `check`'s server.
- **Part of it can be built now**, for TypeScript projects and changes inside an action's
  functions. The finer grain (a query, a helper file, Zig and Rust) waits for the compiler.

## 1. Where the time goes today

Read, in the order `check` does it:

| Part | Recorded | Grows with the application? |
|---|---|---|
| Scan, then compile `check`'s own server, every run (`cli.zig:1495-1535`) | 4 s with nothing changed, 21 s after a query changed (`docs/plans/todo.md:654`); about 4 ms more an action (`decision-project-compile.md`, "Cost, measured") | Hardly |
| The written tests, one after another, each on a new database and a new process of actions (`check_main.zig:361`, `:520`) | 71 tests in 24 s (`mvp-2.md:97`); about 30 of the booking application's 38 s (`random-requests.md:36`); 7.7 s at 100 actions, 36 s at 500, 92 s at 1,000, most of it Node starting for each test (`todo.md:620`, `:661`) | **Yes, with the number of tests** |
| The random requests: always 32 runs of 200, in 8 processes (`check_random.zig:70`, `:94-96`) | 2 to 7 s on the clock, 15 to 23 s of processor (`random-requests.md:78`) | No |
| Each worker's own code | Already kept between runs and said again when nothing it read changed (`check_worker_code.zig:20-32`) | Already held |
| The project's unit tests, by the language's own runner | Not recorded | Theirs |

So the tests are the part that grows, and the part a hold spares. The random part is fixed and
smaller; on a machine with two processors it is nearer its processor time, which is not
recorded as clock time anywhere. The compile is not check's to select away.

## 2. What a change can reach

**Read: the base this stands on.** The same tests and code give the same output
(`check_main.zig:33-34`). Every CALL of a test is given again to a second process and the
answers compared byte for byte (`check_again.zig:1-15`). The clock and randomness are refused
inside an action. So a test's outcome is a function of: the test's text, the database the
migrations make, the server, and the code of the actions it calls.

| A change to | Facts we have today | What happens |
|---|---|---|
| The inside of an action's own functions | Each function's place in its file (the scanner); which actions a test ran (its CALLs, `check_run.zig:107`) | Tests that ran it are played; the rest held |
| A query, route, status, cron's time, worker's timeout, live page, limit | One digest of the whole build (`App.build_digest`, `app.zig:173`) | Everything played. Finer only with the compiler's part for each action |
| Anything else in an action's file (a helper, a constant, a line at the top) | None that says the top of a file only declares. The guide says a counter or cache there is wrong and that nothing stops it (`docs/guide/actions.md:34-38`) | Everything played |
| A shared file, a template, any file that is no action's | Imports resolved by the build for TypeScript (`annotation_imports.zig:1-12`); a file read without an import is in no fact (`fingerprint.ts:26-34`) | Everything played, as the workers' key does (every file of the project, `check_worker_code.zig:22-24`) |
| `schema.sql`, migrations, kept rows | Their bytes | Everything played (kept rows: the tests that begin from that file) |
| A test, a list of steps | Its bytes | That test; and the random requests, which learn from all tests |
| Packages | The lockfiles and Node's own digest (`check_worker_code.zig:693`) | Everything played |
| Kissly itself, `.framework` | The version and commit the CLI carries | Everything played |
| Sessions, crons that run as time passes, a worker's end, a live page rendered again | All are CALLs to actions, so they are in "which actions the test ran" (inferred from the pipeline; to be asserted by the proof) | As the first row |
| Zig and Rust actions | One program for all actions | Everything played, until that program is divided |

**Missing**, in the order of what they would give: the compiler's part of the build for each
action (then a changed query reaches only its action); a fact that a file's top only declares
(then a helper file reaches the actions that import it); nothing at all for the environment and
for `node_modules` changed by hand.

## 3. The four forms

| Form | What it could miss | Verdict |
|---|---|---|
| **Keep results under a hash, say "held"** | Only what the hash does not hold: the environment, a package changed by hand, and whatever we got wrong in the table above | Never less sure than today, as far as the key is whole. The proof below tests exactly that |
| Affected first, then the rest | Nothing | Saves nothing when all pass, and a failing test stops no other today. Under a hold the tests played are the affected ones, so this comes free |
| Fewer random requests for what is untouched | Today every change gives all 6,400 requests a new seed (`check_main.zig:690`), so untouched code gets a new try each time. Fewer requests is fewer tries | Less sure. Not now |
| Run only the affected random runs | The same, and a run does not know which actions it will reach before it is made | Less sure. Not now |

For the random part there is a form that adds and takes nothing away: the same 6,400, with more
weight on the changed action and the actions that read or write its columns (`audit.txt`'s
`writes` and `reads` lines hold them, `audit_facts.zig:56-85`; a run already weighs its actions,
`check_random_steps.zig:16-18`). That is where "actions meet in the tables" belongs. It shortens
nothing, so it is not part of this step.

TigerBeetle, for its spirit: its CI selects nothing by what changed, and its breadth comes from
machines that fuzz round the clock with new seeds (`src/scripts/cfo.zig:1-14`). Its style guide
warns of copies that go out of date (`TIGER_STYLE.md:372`). A hold is such a copy. It earns its
place only with the comparison of section 5 running for good.

## 4. The recommendation

**What the developer sees.** One changed word, one added line:

```output
71 tests, 412 steps: 6 passed, 65 skipped
skipped  65 tests: nothing they ran has changed since they passed
6,400 random requests in 32 runs: no mistake
```

When it is not certain, the reason and no hold:

```output
note: schema.sql changed: every test is played
71 tests passed, 412 steps
```

- A test that failed is never held. A held test gives `audit.txt` and the random requests what
  it gave when it passed, so both are whole.
- A run of tests by name says nothing today of what it left out (`check_main.zig:375`). It gets
  the same kind of line: `not run: the random requests, audit.txt`.

**What is kept, and where.** `framework/check/held/`, beside `framework/check/workers/`:
generated, ignored by git, one small file for each test. In it: the key, the actions it ran, its
steps, what it gave the audit and the random requests, and the Kissly that wrote it. A file of
another Kissly, or one that does not read whole, is not used and the test is played. A clone has
no such folder, so it plays everything.

**A deploy and CI.** `kissly build` runs no test today and was ruled apart from `check`
(`cli.zig:970-985`; `check.md`, ruling 1), so the plan's "`kissly build` for a deploy runs all"
is not what the code does. Recommended: it stays so, and the whole run is `kissly check --all`
in CI, which on a fresh clone plays everything anyway.

- The option `--all`: play everything, hold nothing (owner, 2027-01-02).
- The word a developer reads is `skipped` (owner, 2027-01-02). "Hold" on this page is our own word
  for the mechanism, and is in no output.
- `build` says one line (owner, 2027-01-02) when no whole check of this exact code passed here.

## 5. The proof, and the attacker

**One rule, as the compiler's design has it: the short run says what the whole run says.** After
any change, `check` and `check --all` must end with the same code, the same `audit.txt`,
`workers.txt` and found tests, and the same output once `skipped` lines are set beside `passed`
ones. Any difference is a miss, and a miss is a fault of the design.

- **The generator** makes rows of edits to real applications (the shop, the booking
  application and river; 88 faults planted by hand are on record for booking in `check.md`, and
  8 each for booking and river in `random-requests.md`): an action's body, its query, its
  route, a helper, a line at the top of a file, a shared file, a file read without an import, the
  schema, a test, a package; a file put back as it was; `check` killed while it writes. After
  each edit both runs are made and compared.
- **The planted faults** are each applied as an edit: every one the whole run finds, the short
  run finds, in the same words.
- **It stays.** Kissly's own CI runs both on the examples at every landing, and the edits are a
  fuzzer registered where the others are. No test is held in a user's hands before this is green.

**What an attacker tries first.**

1. A line at the top of an action's file that changes what another action does. Closed by
   playing everything unless the change is inside the action's functions.
2. A file an action reads with no import, or an environment variable. The file is in every key;
   the environment is not. Open, and named in the guide.
3. A package edited in `node_modules`. Open, as it is today for the fingerprint.
4. A new route that takes a held test's request. Closed: routes are in the build's digest.
5. The kept folder carried from another branch, cut short by a kill, or edited by hand. The first
   two are closed by content keys and a checksum. The third is why CI starts without the folder.

## The invariants: each asserted, and each with a test that breaks it

The owner, 2027-01-02: "when we work on this make sure to assert and write tests for all our safety
invariants. Faster not unsafe". For each: an assertion where the code relies on it, a test, and the
rule broken once on purpose to see the test fail. None is left for later.

| # | What always holds | How the test tries to break it |
|---|---|---|
| 1 | A test is skipped only when its whole key is equal; never for a part of it | each part of the key changed alone, one test for each part; a part without a test does not compile |
| 2 | Only a test that passed is ever kept | one that failed, was refused, ran out of time, or whose run was killed |
| 3 | Passed and skipped and failed add up to the tests there are, and none is in two | random sets of tests and edits |
| 4 | Skipped is never counted or printed as passed, in the lines and in the exit code | a run where all are skipped, and one where the only failure is beside skipped ones |
| 5 | Not certain means play: a key that cannot be made whole, a file that cannot be read | each file unreadable, missing, or changed while it is read |
| 6 | A kept record is whole and of this Kissly, or is not used | cut short at every length, one bit changed, another version's, another project's, another test's |
| 7 | A kept record equals what a fresh run gives | the run beside it, always on in CI: any difference fails |
| 8 | `audit.txt`, `workers.txt` and what the random requests learn are the same bytes as with `--all` | every edit of section 5's generator |
| 9 | Every planted fault the whole run finds is found by the short one | the faults on record, each as an edit |
| 10 | The random requests are never fewer | their count asserted at the end of each run |
| 11 | What is kept has a limit, and a full disk or a kill while writing costs only speed | no room, no right to write, killed at each write |

## 6. What can be built now, and what waits

Each is a few hours for one builder, and each passes the gates alone.

1. **Say where the time went.** Each part's time and the actions each test ran, written to a
   file in `framework/check/` (not in the output, which must stay the same on every machine). It
   also says what a hold would have spared, before any hold exists. No behaviour changes.
2. **The key, in one file.** Kissly's version, the build's digest, the schema, the packages,
   every file that is no action's, and for each action's file two hashes: the whole, and the file
   without the inside of its functions. Taken from the workers' key, not written beside it.
3. **Keep what a passed test gave, and use none of it.** Every run plays every test and asserts
   that the kept record equals the fresh one. This is the pair check, and it stays on in CI.
4. **The comparison of section 5**, with `--all`, on the examples.
5. **Hold.** The lines of section 4, and the guide's page.

**Waits for the compiler in users' builds:** a changed query reaching only its action; a helper
file reaching only the actions that import it; Zig and Rust projects. **Waits for linked
tables:** the 21 s. **Waits for a ruling and a measurement:** anything about the random requests.

## Three cases the design misses (read before building, 2027-01-02)

Found by reading the code, and none tried yet. They are settled here before a line is written:

- **State left in the process.** One process answers every test's calls again. What an action
  leaves in a file's variable reaches the tests after it, so a test that never ran the changed
  action can still fail because of it.
- **An action's file that another file imports.** A change inside it changes the other action too.
  Such a file has to count as a shared one.
- **A worker's own code** runs with the first test that ends it, and needs that test's database. So
  a kept record names the workers its test ends, and that test is played.

The safer way, to judge first: before a test is skipped, its kept calls are asked again of today's
code, and it is skipped only when every answer is the same, byte for byte. It closes the first two.
It costs the asking, and saves the database and the process of each test.
