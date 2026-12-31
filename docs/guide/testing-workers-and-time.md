# Workers, crons and the clock in a test

In a test a worker does not run: no card is charged, and no mail is sent.
You say how it ended, and your action for that end runs. The clock stands
still until a step moves it.

The examples are
[the shop's](https://github.com/hireAlanAyala/kissly/tree/main/examples/ecommerce-ts/tests).

```test
ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}]}
    -> create_order ok
charge_payment $order ends payment_declined {"key": "$order", "reason": "card refused"}
    given {"amount": 3998, "key": "$order"}
    -> ok
```

- **`charge_payment $order`** is the worker, and the id it was asked for
  with: `worker.charge_payment(ctx.id, ...)`.
- **`ends payment_declined {...}`** is the action it names, and the data
  it gives it.
- **`given {...}`** is [what it was told](#what-it-was-told).
- **`-> ok`** is what that action answers.

## A worker that fails

A worker fails in three ways. Each runs its `// failed` action, so the
`->` names that action too.

| You write | What happened |
|---|---|
| `ends threw` | It threw an error |
| `ends no answer` | The process it ran in was lost |
| `ends timed out` | Its `// timeout` passed, and the clock moves on to that moment. The card may have been charged all the same |

Test these ends first. What your app says to someone who may have paid
is a rule too:

```test
charge_payment $order ends no answer
    given {"amount": 3998, "key": "$order"}
    -> payment_failed ok
ann POST /orders/$order/cancel
    -> cancel_order payment_unknown
    shows "It is not known whether the payment went through"
```

## Which workers you end

**End every worker that a step asked for.** A test that leaves one
running fails, and shows the lines that would end it.

**Until you end it, it is running.** A test can show what a person may
do meanwhile. Here Ann cancels while her card is being charged:

```test
ann POST /orders/$order/cancel
    -> cancel_order payment_charging
    shows "The payment is being taken"
```

**The same worker and id again: end the first run before.** Two runs at
once cannot be told apart.

**A worker that the clock asked for may be left running.** While time
passes, a cron's run may ask for a worker. So may the failure action of
a worker that timed out. To end one a cron asked for, use the id the
cron gave it, after the `after` in which the cron ran.

One worker runs at most 14 times at once ([workers](workers.md)).

## What it was told

Every end has a `given`: what your action told the worker, or `given {}`
for nothing. Without one, a payment for the wrong amount would pass, so
`check` fails and shows the line to add. Read the amount before you paste
it: it is what your code did, right or wrong.

```test
let key_new = SELECT charge_key FROM orders WHERE id = $order
charge_payment $order ends payment_charged {"charge_id": "ch_1"}
    given {"amount": 3998, "key": "$key_new"}
    -> ok
```

It is the whole of the data. A field too many, one missing or another
value fails the step. The order of fields does not matter, and the order
in an array does. `5`, `"5"` and `5.0` are three values, and `null` is
not a field left out.

It proves what your action asked for, and not what the worker's code then
does: one that is told 3998 and charges 39 passes. What it sent is in
[`workers.txt`](testing-check.md#workerstxt).

## The clock

A test begins at midnight of 1 January 2026. Times are in UTC, as in
your handlers. `after` and `at` move the clock:

```test
after 10m
ann POST /login/verify {"email": "ann@example.com", "code": "$code"}
    -> verify_login_code ok
after 1s
bob POST /login/verify {"email": "bob@example.com", "code": "$code_bob"}
    -> verify_login_code code_expired
    shows "Code expired"
```

While time passes:

- **[Crons](cron.md) that fall due run**, each at its time. The first run
  of one is a whole interval after the test begins.
- **A worker you have not ended times out** when its timeout passes.
- **`ends timed out` passes time too:** what is left of that worker's
  timeout. Crons due in it run.

One step runs at most 800,000 actions: with three crons of every ten
seconds a month passes in one step, in about two minutes. Never change a
cron to stay under it: pass the time in several steps, or begin later
with `at` ([every limit](reference-limits.md)).

## A cron that comes late

A test runs your crons on the second each is due. A server does not:
what is due waits some seconds for its cron, and people act meanwhile.
Make it late:

```test
purge_login_codes runs 30s late
ann POST /login/request {"email": "ann@example.com"}
    -> request_login_code ok
let code = SELECT code FROM login_codes
after 10m
after 29s
ann POST /login/verify {"email": "ann@example.com", "code": "$code"}
    -> verify_login_code code_expired
after 1s
ann POST /login/verify {"email": "ann@example.com", "code": "$code"}
    -> verify_login_code invalid_code
```

`runs 30s late` moves the cron's next run, once, and its later runs count
from that one.

For a time that a person's action sets, begin the test with `after 5s`
instead ([crons](cron.md#what-comes-free-and-is-owed-to-somebody)).
