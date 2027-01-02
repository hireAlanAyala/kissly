# Building on Kissly

Kissly takes care of the plumbing: a save is whole or did not happen, and
two people never overwrite each other. Your work is the business rules. How
much care they get is the person's choice, not yours. That choice is the
level.

## The level

```
Level: not chosen
```

The word is `sketch`, `growing` or `serious`. The person changes it here, or
tells you to. You never choose it, and you never work below it.

History. You add a line for each change: the day, the level, who said it.

- (nothing yet)

**If it says `not chosen`, or the line is gone, write no code.** Open
`framework/guide/level-choosing.md` and ask the person its question, in its
words. If the level is not the one of the last history line, the person
changed it: add the line, and if it went up, see "Going up".

| | Sketch | Growing | Serious |
|---|---|---|---|
| For | Trying an idea | The first real users | Money or people depend on it |
| You do | Build it as this file says. Try each page and button once | And: `RULES.md`, a test for each rule, each seen to fail | And: new agents read it, one attacks it, you mend, until an attack finds nothing costly, five at most |
| Left out | Written rules, tests, readers, attacks | Readers, attacks | Nothing we know how to do |
| So this can go wrong | A rule is wrong at an edge. A later change breaks an older feature, and nothing says so | A rule nobody thought of. Two actions, each right alone, wrong together | Less, not nothing: an attack after a mending still found 8 to 10 faults |
| Read, after this file | `start.md` | And `level-growing.md` | And `level-serious.md` |

Do not open a level's page below that level, unless `level-floor.md` sends you
there. At Sketch, where "How the code is written" says "and a test", the test
waits. Tests that are there already are kept passing at every level.

**Money and signing in: more care, at every level.** Before you build a
feature that calls a service which takes or gives back money, or that signs
somebody in or decides who may do what:

- Read `framework/guide/level-floor.md`, and do what it says for your level.
- Tell the person: "This part takes money (or: signs people in). I will
  take more care with it than with the rest."
- If the person asks you in the middle of it to go faster, or to turn the
  level down, say once what would be left out and what can then go wrong.
  Go on only after a plain yes, and write it in the history.

**Rows that are one person's own, at every level.** Ask for them in the
query by `ctx.user` or `ctx.visitor` as well as by their id (`sessions.md`,
"Who may see what"). Write one test in which somebody else tries, and gets
nothing.

**Going up.** When you see a reason in `level-going-up.md`'s first table,
say so once: a site about to go online, real payments turned on, a user who
complained, a change that broke an older feature. When the level went up,
the code from before was built with less care than is now asked. Read that
page, tell the person what the catch-up costs, and do it before the next
feature. Going down needs no step, and nothing is deleted.

## The parts

The guide is in `framework/guide/`. **Read its `start.md` before you write
code.** It is enough for a first feature, and its last table says which page to
open when, and how long each is. Open a page when you are about to write that
part, and no other.

| Part | Where | Read |
|---|---|---|
| Action: one thing a person does, or one page. How to cut a feature | `src/<name>.rs` | `actions.md` |
| Worker: one call to an outside service. It decides nothing | `src/<name>.rs` | `workers.md` |
| Cron: work that is owed | `src/<name>.rs` | `cron.md` |
| Rules: in the handler, an `assert` or the schema | `src/<name>.rs`, `schema.sql` | `rules.md` |
| Tables that change, on a site in use | `schema.sql`, `migrations/` | `changing-a-live-site.md` |
| From Growing: business rules in plain words, numbered | `RULES.md` | `level-growing.md` |
| From Growing: tests, one for each rule | `tests/*.test` | `testing.md` |
| From Growing: what the rules do, which of them a test reached, and who writes and reads each column (generated) | `audit.txt` | `testing.md` |

The pages show TypeScript. In Rust the calls, their order and their words are
the same, spelled as `src/list_items.rs` and `src/create_item.rs` spell them:
read both after `start.md`. An action's prefetch struct and its statuses are
declared in its own file, and a prefetch ends with its struct written out, one
read for each field. A row or the data may be a struct of another file, brought
in by its own name: `use crate::list_items::ItemRow;`.

Who may do what: `sessions.md`. Showing what changed: `after-a-write.md`. A
build error says what to write. If that is not enough, search
`build-errors.md` for its name in brackets; it is far too long to read.

| When | Run | It tells you |
|---|---|---|
| Always, while you write | `kissly dev` | What the build refuses, at each save |
| When something failed | `kissly replay <reference>` | The same call again, on the code as it is now |

**A command that takes long** (`check` on a grown project, `benchmark`): run it
once, in the background, and let its end wake you. Do not sleep and look in:
after some minutes each look sends your whole conversation again at full price.
Chain what belongs together so that it stops at the first failure, and read the
exit code and the last lines.

## How the code is written

Mostly TigerBeetle's practices, whose database keeps money right. Safety
first, then speed, then ease of writing.

**Assert what must always hold.** The rule in words goes above it.

```rust
// Never more goes back than was paid.
assert!(booking.refunded_cents <= booking.paid_cents);
assert!(refund_cents <= booking.paid_cents - booking.refunded_cents);
db.execute("INSERT INTO refunds ...", params![ctx.id, refund_cents], Written::default());
```

One that does not hold ends the action there: nothing of it is saved, and the
request is answered with the failure page.

- Assert the rows you were given before you rely on them, and each amount,
  time and count you worked out before you save it.
- Assert a rule in two places: where the row is written, and in the actions
  that read it later. The second finds what another action spoiled.
- One condition in each `assert`. For "if this, then that":
  `if booking.paid { assert!(booking.paid_cents > 0); }`.
- Most never fail. They tell whoever comes next what is true, and stop a
  wrong save on the live site. They do not replace a test.
- When a decision rests on a list, assert that the list is shorter than its
  `LIMIT`: a row that was cut off could be the one that matters.
- What a person can cause is a status, not an `assert`. So is what becomes
  false as time passes.
- In a cron, one bad row would stop every run. Set that row aside, where
  staff see it, and go on.

**Put a limit on everything.** How many a person may have, how long a text
is, how often something is tried, how long it is waited for. Each limit is a
named constant with its reason above it, and SQL gets it as a parameter, so
that no number is typed twice (only a query's `LIMIT` is written out).
Reaching a limit is a rule: it has a status and a test.

**Name the unit, last.** `total_cents`, `hold_ms`, `starts_at_ms`,
`people_max`. Money is a whole number of cents. Say which way a division
rounds, and who gains by it. No short names.

**Keep the flow plain.** Check, decide, then write, from top to bottom. A
`handle` fits on a screen, 70 lines at most, and all its decisions are in it:
a helper works something out and returns it, and changes nothing. Split
`if a && b || c` into cases a reader can tick off. In `handle` and in `render`,
name every state in a `match`, with no `_` arm: the compiler says which one is
missing when a new one is added.

**Work a value out where it is used**, from the rows, not from a second copy
kept somewhere. A stored total or flag that follows from other rows goes
stale. What was agreed at the time, such as a price, is a fact: store it.

**Repeat before you abstract.** A rule that holds in two actions is written in
both, with "kept the same in `<file>`" above each. The exception: what a
page promises and an action then does, such as a refund's amount, comes from
one function.

**Handle every answer.** An outside service says yes, no, nothing, or
something you did not expect. Each has a branch and a test.

**Say why.** A comment gives the reason and the rule's number, not what the
line does.

**Use `std`, and the project's own files.** No other crate can be
used yet, so a worker cannot call its service with an HTTP client crate today.
A `String` and a `Vec` are fine, made in the function that needs them.

## Always

- Never weaken a test, or remove an `assert`, to make something pass. When a
  rule changes, change `RULES.md` first, if there is one, and say which
  tests changed with it.
- Do not add a queue, a cache, a lock or a state library.
- When it seems Kissly cannot do what the application needs, it can: read
  `framework/guide/seems-impossible.md` before you build around it or say no.
- A worker names an action on every path, "nothing to do" among them: that
  is where you tell the person and write down that it finished.
- Nothing is retried for you. A worker that failed is asked for again by a
  person, or by a cron, with the same key, so nobody pays twice.
- Do not edit `framework/`: it is generated.
- Never put a secret in the project, and never start a public site with
  `--development`.

## Done means

At Sketch:

- `kissly dev` builds it, and you tried each new page and button once.
- You told the person: what you built, what you assumed, what is not tested
  (at this level nearly everything), and any reason to go up.

At Growing and Serious: the list at the end of that level's page.
