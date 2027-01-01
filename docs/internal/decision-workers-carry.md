# Decision: a worker carries, an action decides

Owner, 2026-12-27.

**A worker is as small as it can be. Everything that needs judgement goes
in an action, before the worker or after it.**

```ts
// [worker] .charge_payment
export async function charge_payment(ctx) {
  const answer = await bank.charge(ctx.data.amount, { key: ctx.data.key });
  action.payment_answered(ctx.id, answer);
}
```

The action before it settles the amount and the key, and saves them. The
action after it reads the answer: paid, declined, or nothing it knows.

## Why

An action is pure. `check` plays it with any answer a test can write,
random requests reach it, a failure is played back, and the auditor's list
names its rules. None of that holds for a worker, which waits for the
outside. So a decision in a worker is a decision nobody tests.

| Mistake | Where it is decided now |
|---|---|
| A wrong amount | the action before |
| Charged twice, with a new key | the action before, which saves the key |
| "Declined" read as "no answer" | the action after |
| An empty reply taken as paid | the action after |

## What it leaves

The call itself: its address, and the names of its fields. The first real
call shows those, and a stand-in we wrote would not. A worker that hangs is
stopped by its `// timeout`.

Some work is a worker's own and is not a decision: resizing an image,
making a PDF. It stays there.

## What it puts off

Running a worker's own code in `check` (`../plans/worker-code-tests.md`)
was put off until real applications showed that workers kept this small
still go wrong. They did (11 of 49 mistakes in the booking applications),
and the part that needs no new word was built on 2026-12-29: `check` runs
each worker against a service that fails and writes `workers.txt`.

It is a rule we teach. The build does not hold anyone to it.

## Considered: a worker that says what it `needs`

Owner, 2027-01-01: not in a worker. The idea is Blood's
(`ideas-from-blood.md`): a function lists the outside things it uses, as
`needs { Fetch, Files }`, and so does all that calls it. It is a good answer
where any function may reach the outside and nothing else says so. Here only a
worker may, so the word `worker` already says it.

- **It would say almost nothing.** Nearly every worker would need `fetch`.
- **It stops none of the mistakes in the table above.** A worker that
  charges twice needs the same things as one that charges once.
- **We could not hold a worker to it.** Any package it imports can open a
  connection, in every language we support. A list that may be wrong is worse
  than none.
- **It is one more thing to write and keep right.**

**What we do instead**: `workers.txt` is written by `check` and committed. It
has what each worker sent, and where to, so a new call shows in the diff. Its
limit: it knows only what a test made the worker do.

**Where a list is still wanted**: code that somebody else wrote, where a person
must know before it runs. That is kept for plugins (`ideas-from-blood.md`, "Kept
for a plan that waits").

**What would open it again**: real mistakes in which a worker reached
something nobody expected and `workers.txt` did not show it.
