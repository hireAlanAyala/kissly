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
