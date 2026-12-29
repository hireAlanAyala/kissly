# The REPL and `status`: which question each answers

The split was asked for and documented on the owner's word, 2026-12-27.
Nothing here is built, and no syntax is ruled: the names, options and
output below are sketches to be shown to the owner first.

## The line

- **`repl` answers "what would this action do?"** It runs one action by
  hand and saves nothing.
- **`status` answers "what is the server doing now?"** Only the live server
  knows.
- **The records answer "what happened?"** The server writes them as it runs:
  `failures`, `replay`, and the times below.
- **The database's own tools answer everything about the database**: its
  rows, and why a query is slow. Most databases have theirs (the owner).

A new job goes to the one whose question it is. A new command needs a
question none of them answers.

## Two designs, 2026-12-29: the owner to choose

- **One action, once.** The command shows the values between the phases, saves
  nothing, runs no worker (it shows what the worker would be asked), and
  exits. Both advisers agree with it, with three mends: the time can be given
  and is always printed; the command for what follows a worker is printed
  ready to copy; a missing row says that the last run saved nothing. They
  would name it `run`, as it does not stay open.
- **A session that stays open and remembers**, on a throwaway copy of the
  development database. What is typed are the steps of a `.test` file: a
  request, `after 16m`, `charge_card $a ends charge_paid {...}`. The session can be
  saved as a test. It needs no second language, which was the advisers'
  reason against remembering. **They have not seen it.** Dearer to build; after
  an edit of the code the steps are played again.

Either way, no worker's code runs in it. That is a test's
(`worker-code-tests.md`).

## What the REPL owns

One command with three ways to start: an action's name, an address, or a
record's reference.

| Job | How |
|---|---|
| Run an action on the developer's data | its name and values |
| Run it on made-up data | the inputs `check` works out for its random requests; declared limits would sharpen them |
| Run it on a recorded request | the reference; replaces exporting a file to edit it |
| Run one phase alone | a render for a given status, for example |
| Which action answers this address | start from the address; when none does, the nearest |
| Print it as a raw HTTP request | the same action and data as a `curl` line, not run (asked for by the owner) |
| Try a cron without waiting | runs its action, saves nothing |
| Try what follows a worker | the developer gives the worker's answer; the action it names is run |

A sketch:

    repl .create_order product=lamp quantity=2

    prefetch  product   1 row: lamp, stock 8
    handle    ok
      would save   UPDATE products SET stock = 6
      would send   .email_receipt
    render    <p>Order placed</p>
    nothing was saved

Its rules, as proposed:

- It runs once and exits. A prompt that stays open would keep old code
  loaded after an edit.
- It reads the development database, read only, or rows it is given.
- It saves nothing and starts no worker. A worker is shown with what it
  would be given, never run: it may send a mail or charge a card.
- It gives the handlers the message the server gives them, so a new
  language needs nothing of its own for it.

## What `status` owns

The one new primitive. Requests in flight; workers running and waiting, and
since when; each cron's last and next run; live pages open; the processes,
and whether each is ready. Plain text, and it only reads. The health address
is built from the same facts.

## What stays where it is

- **Why a past request was slow.** The REPL times an action run by hand; it
  cannot recreate a busy server. The server notes the time of each phase and
  each query in the records it keeps. More detail in them, no new command.
- **`replay --all`** checks that recorded answers still match. It is a test,
  not exploring.

## Open

- Whether the REPL may ever save. To start: never, so that it is always safe
  to run. Firing a cron for real under `dev` could later be an explicit
  option, sent through the running server, the only one that writes.
- What another service calling an action meets (an HTML answer, a failure
  that says 200, who the caller is): `mvp-2.md`, the raw HTTP request.
- Whether `replay <reference>` stays beside `repl <reference>`: the first
  compares with the recorded answer, the second explores.

## Order

`status` first: it is small, and the server guide and the health address need
it. Then `repl`, once `check`'s random requests are in. The times in the
records can come with either.
