# The map to MVP 2.0

The goal: someone else runs Kissly on their own computer, with tools that
show their application is right.

This page is the whole of it, in order, under simple names. The detail,
and every small thing found on the way, is in `mvp-2.md` and the page
named beside each line. Update the state here when something lands.

Built, building, next (decided, not begun), open (not decided).

## 1. Building now

| Name | What it gives | State |
|---|---|---|
| Chaining actions | The first recipe | built, published |
| Clear errors | An error says what, where and why (`errors.md`) | step 1 of 6 built |
| Random requests | `check` invents requests and finds what tests miss (`check.md`) | building |
| Syntax fixes | Five small rules already decided (`mvp-2.md`) | building |
| Files | A page sends a photo, a worker reads it (`pack.md`) | part 1 of 5 built, and tried on a real bucket |

## 2. Safe to run

| Name | What it gives | State |
|---|---|---|
| Saves kept | Folder, lock, backup, restore (`keep-the-data.md`) | built |
| Full disk | No save lost, no false alarm, when the disk fills | building |
| Clock jumps | One wrong clock does not spoil later dates | building |
| Status | What the server is doing now, and a health address (`repl-and-status.md`) | later (owner, 2026-12-27): files first |
| Server guide | How to put a site on the internet | next |
| Fair workers | One slow service does not stop the others (`workers-places-and-lost-work.md`) | next |
| Lost answers | Work that was sent and never heard of again | next |
| One durable thing | The database is all there is to keep; the server's own log goes (`one-durable-thing.md`) | next, with the two above |

## 3. The loop, beside everything from here

| Name | What it gives | State |
|---|---|---|
| Attack and fix | Three turns on the booking application: what still gets through | turn 1: 14 of 14 fixed; turn 2: 8 of 9, and a ninth kept in two places of three; turn 3: 9 of 9, none left |
| Interface trial | A table edited in place, a board dragged about, a drawing, on the default primitives: how far signals carry them (`mvp-2.md`) | done: no new primitive needed; seven things to teach or mend |
| Failed saves | A save that was not done goes to `catch`; no answer is said (`../internal/client-heavy-pages.md`) | building |
| Saves in order | A page's saves happen in the order they were made (`saves-in-order.md`) | parked: it cost more than it gave on the trial pages |

What it finds may change the order of 4 and 5.

## 4. What an application still lacks

| Name | What it gives | State |
|---|---|---|
| Files, the rest | Parts 2 to 5, until an application can take a file end to end | building, the first thing now (owner, 2026-12-27) |
| Webhooks | Another service's message is a reason to ask that service: a recipe, "Ask, don't trust", with what Kissly already has. Checking a signature (`webhooks.md`) waits for a service that cannot be asked | the recipe is being written (owner, 2026-12-27) |
| Input limits | An action states what data it takes; random requests use it (`developer-primitives.md`) | open, the owner is refining it |
| REPL | Run one action by hand; print it as a raw HTTP request (`repl-and-status.md`) | proposed |
| Commands and files | The names of the commands, the shape of a project (`syntax-audit.md`, 14 to 16) | next |

## 5. Stronger `check`

| Name | What it gives | State |
|---|---|---|
| Written tests, auditor's list | Built (`action-tests.md`, `check.md`) | built |
| Worker endings | `check` tries each way a worker can end | next |
| A worker's own code | Put off: a worker carries, an action decides, so the decisions are where `check` sees them (`../internal/decision-workers-carry.md`) | off, until real applications ask for it |
| Maybe | The developer names what must be tried | next |
| Crashes | A crash, and the same request sent again | next |
| Page tests | A page is tried without a browser (`page-tests.md`) | next |
| Rule breaker | Breaks each rule and names those no test noticed | next, after the loop |
| Keep running | `check` goes on until it is stopped | open, how to ask for it |

## 6. More than one database, more than one language

| Name | What it gives | State |
|---|---|---|
| Database promises | What any database must keep, each with its proof (`database-guarantees.md`) | begun |
| Database adapter | SQLite's part set apart, so that another can take its place (`../internal/decision-database-adapter.md`) | next, before a language |
| Shared core | One core under every language (`multi-language-adapters.md`) | next |
| Rust | The second language | stopped, until the owner says |

## 7. Proof

| Name | What it gives | State |
|---|---|---|
| Second measurement | The booking application again: under 10% of the effort on Kissly? | next |
| Next.js comparison | A dispatcher's board, built on both | next |
| The owner's application | A real one | after those |
| Someone else | Runs it on their own computer | the end |

## Without a place in the order

- Three more recipes: where to keep state, forms, lists.
- Audit trail: who changed what. To be designed.
- Live on an element in place of a whole page (`live-element.md`): parked;
  to be settled before anyone outside starts.
- A promise for speed: each merge that touches the server is measured.

## MVP 3.0

| Name | What it gives | State |
|---|---|---|
| Client adapters | The page's side set apart from the server, as the database's and the languages' are, so that a client other than our browser engine can be driven by what the server sends; which one is not decided (`../internal/decision-page-runner.md`) | moved here by the owner, 2026-12-27 |
| Page promises | What any client must keep, each with its test: the list such an adapter is held to | with it |

Until then the rule that keeps it possible stands: the server sends what
the page is to do, and the client decides nothing about the application.

## After the MVP, or put off by the owner

`// writes:` on a handle. A database without SQL. Types. Escaping in
TypeScript. Forms without JavaScript. macOS. A license, the README, the
first release and its install. The framework's own fuzzing round the clock.
