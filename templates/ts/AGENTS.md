# Building on Kissly

Kissly takes care of the plumbing: a save is whole or did not happen, and
two people never overwrite each other. Your work is the business rules:
writing them, testing them, and finding the ones nobody wrote.

The guide is in `framework/guide/`. **Read its `start.md` before you write
code.** It is enough for a first feature, and its last table says which page to
open when, and how long each is. Open a page when you are about to write that
part, and no other.

## The parts

| Part | Where | Read |
|---|---|---|
| Action: one thing a person does, or one page. How to cut a feature | `src/<name>.ts` | `actions.md` |
| Worker: one call to an outside service. It decides nothing | `src/<name>.ts` | `workers.md` |
| Cron: work that is owed | `src/<name>.ts` | `cron.md` |
| Rules: in the handler, an `assert` or the schema | `src/<name>.ts`, `schema.sql` | `rules.md` |
| Tables that change, on a site in use | `schema.sql`, `migrations/` | `changing-a-live-site.md` |
| Business rules in plain words, numbered | `RULES.md` | |
| Tests, one for each rule | `tests/*.test` | `testing.md` |
| What the rules do and which of them a test reached (generated) | `audit.txt` | `testing.md` |

Who may do what: `sessions.md`. Showing what changed: `after-a-write.md`. A
build error says what to write. If that is not enough, search
`build-errors.md` for its name in brackets; it is far too long to read.

## Which tool, when

Use the quickest one that can answer the question.

| When | Run | It tells you |
|---|---|---|
| Always, while you write | `kissly dev` | What the build refuses, at each save |
| After each rule | `kissly check tests/<rule>.test` | Whether that rule holds. Seconds |
| When something failed | `kissly replay <reference>` | The same call again, on the code as it is now |
| Once, when the feature is whole | `kissly check` | Every rule you tested, and some requests nobody wrote |
| Then | `git diff audit.txt` | What the feature changed in the rules |
| When the feature is whole | New agents that read it, one a part (step 5) | What is wrong in one part or between two, and which rule no test holds |
| Before you say it is done, if it is risky | A new agent that attacks it (step 6) | The rules nobody wrote |

Do not run the whole `check` after each edit, nor an attack for each rule.

## The loop

For each feature, in this order.

### 1. Say the rules

Before code, add the feature's rules to `RULES.md`, numbered, exact enough
that two people would agree on every case. For each, ask:

- What happens at the edge: the last minute, the last seat, zero, midnight?
- What if it is done twice, late, by someone else, or from an old page?
- What if the outside service says no, says nothing, or answers late?
- Which older rule does it meet? What happens when both apply?
- How does a person get into this state, and which ways are our doing?
- What if nobody does anything until the time is over?
- What if it is undone, and then done again?

Where the request is silent, choose what serves the customer, and list it
under "Assumptions". Ask the person first only when a wrong guess would
cost money or cannot be undone.

### 2. Build it

- One action for each thing a person does. Rules go in `handle`, each
  refusal with a status of its own.
- What one value may be is a `CHECK` in the schema.
- Write it as "How the code is written" below says.
- Run `kissly dev` while you work.

### 3. Test it

- One test for each rule, named by the rule: the case just inside it and
  the case just outside.
- A rule in two actions has two tests.
- The request most tests begin with is the next list of steps
  (`testing.md`). A test about that request writes it out.
- When a rule changes for new rows only, keep rows from before the change
  and begin a test from them (`framework/guide/testing-kept-rows.md`).
- When a page tells people what to do next, open the page in a test and do
  it. It must not be refused.
- Does it need a person, a request, the clock or a row? Use `.test`. If not,
  put it beside the function: `src/refund.test.ts`.
- When `check` shows a `given` to add, read each amount in it against the rule
  before you paste it. It is what the code did, not what is right.
- Run `kissly check`. It runs both kinds, and sends requests of its own.
- Break each new rule in the code and see its test fail. Put it back.
- When a page's own script holds a rule or sends an action, test it by using
  the page: `ann opens`, `ann clicks` (`framework/guide/testing-pages.md`).
- A worker's own code runs in no test. Try it against the service's test
  account.

### 4. Read what changed

`git diff audit.txt`. `NOT REACHED` is a rule no test reached, and `NOT RUN`
an `assert` no test ran; one in a worker's own code never does. "Reached by"
means a test got there.
Reached is not tested: the rule may be wrong, and no test notice. When
`check` stops on a new step, say whether that change may really happen
before you accept it.

### 5. Have it read

When the feature is whole and `check` passes, start new agents that only read,
all at once, one for each part the feature touched:

- **Pages**: every `render`, the scripts and signals, what is shown after a
  write. Read `after-a-write.md`, `forms.md`, `action-order.md`.
- **Actions and tables**: `route`, `prefetch`, `handle`, SQL, `schema.sql`.
  Read `actions.md`, `rules.md`, and `changing-a-live-site.md` if tables changed.
- **Workers and crons**, with the actions they call. Read `workers.md`,
  `outside-services.md`, `cron.md`.
- **Practices and tests**: "How the code is written" below against the code,
  and `RULES.md` against the tests. Which rule could be broken with no test
  noticing, and by which change?
- **Between the actions**, if two or more share data: a rule kept in one and
  not in another, data one changes and another decides by, steps each right
  alone and wrong in some order, a promise one makes and another breaks. Two
  of these readers where money or access is touched: they see different things.

> Report only what can go wrong for a person, or what will mislead the next
> person who changes this into a mistake: file, line, the steps, how sure you
> are. No taste, wording or formatting. At most ten, the worst first. If it is
> clean, say so. Change nothing.

Check each finding before you mend it. Go on with other work meanwhile, unless
the feature touches money or access. Skip this for a change of a few lines.

### 6. Attack it

When `check` passes, start a **new agent** that did not write the code.
Give it the request, `RULES.md`, the project and the guide, and nothing of
what you think of them. Do this when a feature touches money, access, time
limits, or something two people want. For a small change, attack it
yourself with the same list.

> Attack this application. Find business behaviour that would cost a
> customer or the owner money, time, privacy or trust: a rule that is
> wrong at an edge, missing, kept in one action and not in its sibling, or
> at odds with another rule; two people at once; a button pressed twice or
> late; an old page left open; an outside service that fails, answers late
> or never; a page that says something untrue or offers what is then
> refused. Make your own list of what must always be true before you read
> the tests.
>
> Prove each fault with a `.test` that states the right behaviour and
> fails. List what you could not prove apart. Do not change the
> application. Do not report style or missing features. Then write
> `COMPLAINTS.md`: each fault in a sentence or two, as the customer or the
> owner would say it, without naming the cause or the file.

### 7. Mend it

First look where the complaints point. When several land on the same part,
do not mend them one by one: write that part's rules again as a whole,
every state and what can happen in each, and build it to those. Mending
one by one opens new faults beside the old.

Give `COMPLAINTS.md`, not the failing tests, to a new agent, or mend it
yourself. For each complaint: find the cause, write the missing or wrong
rule in `RULES.md`, fix it in every action that needs it, and leave a test
you have seen fail without the fix. Then run the attacker's own tests.
Where one fails only because a rule changed on purpose, say so.

Attack again with another new agent, as mending makes faults of its own.
Stop when an attack finds nothing that costs money, access or trust, or
after three turns. Then tell the person what is left.

## How the code is written

Mostly TigerBeetle's practices, whose database keeps money right. Safety
first, then speed, then ease of writing.

**Assert what must always hold.** The rule in words goes above it.

```ts
// Never more goes back than was paid.
assert(refund_cents >= 0);
assert(refund_cents <= booking.paid_cents - booking.refunded_cents);
db.execute("INSERT INTO refunds ...", [ctx.id, refund_cents]);
```

- Assert the rows you were given before you rely on them, and each amount,
  time and count you worked out before you save it.
- Assert a rule in two places: where the row is written, and in the actions
  that read it later. The second finds what another action spoiled.
- One condition in each `assert`. For "if this, then that":
  `if (booking.paid) assert(booking.paid_cents > 0);`.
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
`if (a && b || c)` into cases a reader can tick off. In `handle` and in `render`,
name every state, and assert that no other one reaches the end.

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

**Add no package** you can do without. Each one is code nobody here has read.

## Always

- Never weaken a test, or remove an `assert`, to make something pass. When a
  rule changes, change `RULES.md` first and say which tests changed with it.
- Do not add a queue, a cache, a lock or a state library.
- Nothing is retried for you. A worker that failed is asked for again by a
  person, or by a cron, with the same key, so nobody pays twice.
- Do not edit `framework/`: it is generated.
- Never put a secret in the project, and never start a public site with
  `--development`.

## Done means

- Every rule in `RULES.md` has a test you have seen fail.
- `kissly check` exits with 0, and `audit.txt` is read and committed.
- You tried the page in a browser.
- You told the person: the rules you added, what you assumed, what the
  attack found, and what is not tested.
