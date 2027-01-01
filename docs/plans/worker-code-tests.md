# Finding mistakes in a worker's own code

**Part built** (2026-12-29, "As built" below); the rest waits for the owner's words.
How it came to that:

**Not next (owner, 2026-12-27).** Workers are to be small enough that
there is little in them to test: a worker carries, an action decides
(`../internal/decision-workers-carry.md`). To be built if real applications
show that such workers still go wrong. What follows is the design as it
was.

**Back on the map** (owner, 2026-12-29): of 49 real mistakes in the
booking applications, 11 came from a service that was slow, late or failed
(`ideas-kept-and-dropped.md`).

**Begun 2026-12-29**: the parts below that need no new words. The same day four
agents of four that mended an application wanted to run a worker's own code, and
could not (`repl-trial.md`). Built that day: "As built", below. What is left
needs words that are the owner's.

A worker is the one place an application talks to the outside: it charges
the card. Our tests never run that code; a step only says how it ended. So
nothing of ours finds a wrong amount, a card charged twice, a refusal read
as "no answer", an empty answer taken as paid, or a worker that hangs. Not
built.

Designed 2026-12-27 in a short session; both advisers were given the same
brief. Decided by Claude where they agreed. The words of the syntax are
the owner's to see first.

## Decided

- **The worker's real code runs, and the outside is ours.** Its process
  has no network but our stand-in, by the kernel and not by its good
  behaviour. Where the machine cannot do that, the run is refused.
- **Two kinds of finding, both built.** First what needs no test: each
  worker is run with data that a test really gave it, twice, against a cut
  connection, no answer, 500, 400, 402 and an empty 200. Then steps
  written by the developer, which say what is sent and what is answered.
- **It fails by itself on**: a worker that does not stop, and one that
  goes somewhere it did not name.
- **It writes down for a person to read**, in a file that is committed:
  what each worker sent, and how each case ended. "Empty 200, then
  payment_charged" stands out there, and so does every later change.
- **Two tries that send different things are shown by field**, with both
  values. A new `key` at each try is a card charged twice. A time stamp is
  honest. One field at one address can be let through, never a whole
  worker, and it stays in sight in the file.
- **Time and random numbers in a worker are not held still.** It would
  have to be built in every language and in libraries that are not ours,
  and it would hide the new key. What differs between the tries is written
  as `<varies>`, so the file stays the same.
- **Answers may be saved from the service's own test account**, by a
  command apart from the tests. A written answer is what the developer
  believes; this is what closes the gap.

It changes a line of `check.md` ("Kept out: running the real workers").
Its reason was that a run would not repeat. With the outside ours, it does.

## The advisers differed

The architecture chat would build the written steps first: without them the
tool cannot tell right from wrong. TigerBeetle's reader and the design
would build the other first: it finds the double charge and the hang with
nothing to learn. Taken: the second. And whether two different tries fail
or are only shown: they fail, field by field, until let through.

## Not found, and to be said in the guide

A service that answers otherwise than the test says. Mail sent without
HTTP, and libraries that insist on their own address. A worker that sends
nothing where it should have asked.

## Order

- [x] The mistakes planted in copies of real workers, as the measure
  (below).
- [x] The process with no network but ours, and the limit for one that
  hangs.
- [x] The broken answers, the two tries, the file (`workers.txt`).
- [ ] The syntax for where a worker may go, and for the written steps:
  shown to the owner first.
- [ ] The written steps.
- [ ] The command that saves real answers.

## As built, 2026-12-29

The part that needs no new word. `src/check_worker_code.zig` says how it is
made; the guide's words are in `docs/guide/testing-check.md`.

**Settled, with the reason.**

- **When a worker is run.** At the first step, in the order of the tests'
  names, that ends it, with that step's id and data, on that test's
  database at that moment. One sample for a worker: more would say the
  same of most workers and cost a start of node each. Only in a run of all
  the tests, which passed.
- **Not in every `check`.** A run is kept under a key of the worker's file,
  every file its imports reach, the lockfiles, the project's build, and
  what the step gave it. Each query it made is asked again and its answer
  compared. All the same: what was said before is said again, and no
  process is started. The shop's `check` with nothing changed takes what it
  took (6 to 7 seconds, the same processor time within what two runs
  differ by). A worker that is run costs about half a second, the start of
  node; its twelve runs take 45 ms.
- **What fails.** Two things, each one a fault whatever the application
  means: a worker still running 5 seconds after its time was up when the
  service never answers (a server kills its process then), and two tries
  that send a different value in a field or header whose name holds
  `idempoten`. Everything else is written down. A false alarm on a right
  worker costs more than silence, and the shop and both booking
  applications come out with nothing failed.
- **The clock is the test's**, and runs on. The second try is one second
  later, so that a value made of the time differs between the tries in
  every run and is written `<varies>`.
- **A worker that reads the database** is answered from the test's rows.
  One that reads or writes a file is told there is none, and the file says
  so.
- **https is not answered.** The stand-in has no certificate a worker would
  trust, and making it trust one is a word in the project. A worker that
  asks an `https://` address, as a vendor's library does, is said to have
  asked it, by name, and its cases are not run. Nothing fails for it.
- **The developer's environment does not reach the worker**: `PATH`, `HOME`
  and `TMPDIR` only. A worker that needs a key throws, and that is what
  the file says.
- **Linux, and a kernel that lets a plain user make a network of its
  own.** Elsewhere one note says why, no worker is run, the file is left,
  and `check` is not failed by it.

**Where the design was wrong.**

- "Time in a worker is not held still." With the machine's clock a worker
  that compares the time with a row of the test (the booking application's
  payment: is the hold over?) never reaches the service. The clock has to
  be the test's.
- It did not say that a worker reads the database. Five of the eight real
  workers do before they send anything; without the test's rows they send
  nothing.
- "Two different tries fail, field by field, until let through." Letting a
  field through is a new word, and without it a time stamp fails a right
  worker. So only an idempotency key fails; the rest is shown.
- "It fails on one that goes somewhere it did not name" needs the name:
  not built. Every address a worker asks is in the file.
- The measure was to be the shop's worker. It asks no service: its
  provider is a function in its file. What `check` can say of it is `sent
  nothing`, and how it ended.
- Not in the design: a worker that never ends while nothing is left
  unanswered is stopped after 10 seconds and not judged. Its real time
  limit may be minutes, and nothing says it is not at work.

**The measure.** Each mistake planted in a copy of a real worker, one at a
time. Caught: `check` fails. Shown: the committed file changes, and the
line says it.

| Mistake | Booking application's payment | The shop's payment |
|---|---|---|
| A wrong amount | shown: `"pence": 200000` | shown: ends `payment_declined` |
| A new key at each try, as a header | caught | (asks no service) |
| A new key at each try, as a field `key` | shown, with a note | shown: `"charge_id": "<varies>"` |
| A refusal dropped | shown: `ended, and named no action` (since 2027-01-01 `threw`) | caught by the build |
| An empty 200 taken as paid | shown: `-> payment_taken` | (asks no service) |
| It hangs | caught | shown: `did not end in 10 seconds` |
| A check before sending that is wrong | shown: `sent nothing` | shown: `threw` |

Two caught of seven on the application that asks a service; the other five
are a changed line a person has to read.

## After an attack on it, 2026-12-29

A second reader ran 40 workers of his own making against it. What changed:

- **Time.** "The clock runs on" gave a worker 10 seconds, so one with its
  own limit of 30 failed. Now the run's clock jumps to its next timer while
  the worker only waits (its process says so, the stand-in says nothing is
  on its way, both twice), up to the worker's own `// timeout`. After
  `ctx.signal` the clock is the machine's, and the 5 seconds are real. What
  the clock does not reach (a child process, a socket's own timeout in
  `node:http`) is waited for 10 real seconds and not judged.
- **Two processes.** Each try is a process of its own, the second begun
  after the first has ended: a key made when the code is loaded now fails.
- **Requests are compared as sets**, matched by method, address, key and
  nearest body; a pair that is a guess fails nothing. They are written in
  one order, whatever order they came in. After a run's end its process is
  asked once more whether anything is on its way, so a request the worker
  did not wait for is counted in every run.
- **The machine.** A process namespace (a child cannot outlive the run, nor
  `check`), every file read-only but a temporary folder in memory, `.env`
  files empty.
- **Secrets.** Hidden unless plain: four headers are shown, and no field
  whose name says key, token, secret, password, signature, card.
- **The key of a kept run** is every file of the project (4,096 files, 64
  MiB; past that, run every time), not the files its imports reach: a
  template read at run time, an alias of `tsconfig.json`, a renamed test.
- **Still not the same at every run:** what a child process measures of the
  machine's time (curl's "timed out after 4004 milliseconds"), and the name
  of the machine's user.
