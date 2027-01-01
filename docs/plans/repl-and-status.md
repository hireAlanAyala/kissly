# The REPL and `status`: which question each answers

The split was asked for and documented on the owner's word, 2026-12-27.
Nothing here is built, and no syntax is ruled: the names, options and
output below are sketches to be shown to the owner first.

## The line

- **`repl` answers "what would these actions do?"** It runs them by hand, on a
  throwaway database.
- **`status` answers "what is the server doing now?"** Only the live server
  knows.
- **The records answer "what happened?"** The server writes them as it runs:
  `failures`, `replay`, and the times below.
- **The database's own tools answer everything about the database**: its
  rows, and why a query is slow. Most databases have theirs (the owner).

A new job goes to the one whose question it is. A new command needs a
question none of them answers.

## The REPL: chosen, 2026-12-29

A session that stays open and remembers, on a throwaway database. The owner chose
it over one action run once. What is typed are the steps of a `.test` file; it can
be saved as one; no worker's code runs in it, which is a test's
(`worker-code-tests.md`). The design, and what the advisers changed: `repl.md`.

Asked for earlier and not in its first four deliveries:

- the developer's own development rows, and a recorded request as the first step;
- one phase alone; which action answers an address; a step printed as a `curl`
  line (asked for by the owner).

## What `status` owns

The one new primitive. Requests in flight; workers running and waiting, and
since when; each cron's last and next run; live pages open; the processes,
and whether each is ready. Plain text, and it only reads. The health address
is built from the same facts.

## What stays where it is

- **Why a past request was slow.** The REPL cannot recreate a busy server. The
  server notes the time of each phase and each query in the records it keeps.
  More detail in them, no new command.
- **`replay --all`** checks that recorded answers still match. It is a test,
  not exploring.

## Open

- What another service calling an action meets (an HTML answer, a failure
  that says 200, who the caller is): `mvp-2.md`, the raw HTTP request.
- Whether `replay <reference>` stays beside `repl <reference>`: the first
  compares with the recorded answer, the second explores.

## Order

The first part of `repl` is built and the rest is paused
(`../internal/decision-repl-paused.md`); `status` after the first outside person
(`roadmap.md`). The times in the records can come with either.
