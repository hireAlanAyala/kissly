# What `check` finds on its own

When your tests pass, `kissly check` sends requests of its own, keeps
each mistake they find as a test, and writes `audit.txt`.

## Requests you did not write

`check` sends 6,400 requests, in up to a minute. It learns from your
tests what a page sends, and sends that in other orders, twice, as
someone else, with other amounts, and with ids of rows that are gone. It
ends each worker in every way it can end, with the data your tests gave.
In half the runs, crons are late.

[The shop](https://github.com/hireAlanAyala/kissly/tree/main/examples/ecommerce-ts), with one rule forgotten:

```output
failed: complete_order: an `assert` in it did not hold
 --> framework/check/found/complete_order_assert.test:8:23
  |
3 | zoe POST /products {"id": "$product_1", "name": "Lamp", "price_cents": 1999, "inventory": 5}
4 |     -> create_product ok
5 | zoe POST /orders {"id": "$order_4", "items": [{"product_id": "$product_1", "quantity": 2}]}
6 |     -> create_order ok
7 | ann POST /orders/$order_4/complete {"result": "confirmed"}
8 |     -> complete_order ok
  |                       ^^ `complete_order` gave no status: an `assert` in it did not hold
  |
  = complete_order: [handle] .complete_order: assertion failed (at src/complete_order.ts:45:3)
  = again: kissly replay --data=framework/check/runs/complete_order_assert 10ea073de9aa
  = keep: mv framework/check/found/complete_order_assert.test tests/
```

**It can find** what your code says is wrong:

- an error thrown, or an `assert` that did not hold
- a `route` that ends without a `return`
- a write the database refused: a `CHECK`, a `UNIQUE`, its `rows`
- a limit passed: [too many writes](reference-limits.md)
- a handler that ended its process, never answered, or answers otherwise
  when asked the same again

**It cannot find** a wrong price, somebody else's order on a page, or a
request that saves twice. Nothing in the code says these are wrong. An
[`assert` or a constraint](rules.md) does.

Lines that begin `never sent`, `never reached`, `never ended` or `note:`
fail nothing.

## Keep a test it found

`check` takes out every step the mistake does not need. It writes the
rest to `framework/check/found/`.

1. Mend your code, and run `check`.
2. Read the test's last `->`: what your action answers now. Is it right?
3. Run the `mv` of the `keep:` line, and make the first line the rule.

A found test you edit is yours. One left as it was goes with its action.

## `audit.txt`

`audit.txt` lists the rules in your code, what the tests reached of
each, who writes and reads each column, and how each query finds its
rows. Commit it. Its first lines explain its words. Each line is one
fact:

```audit
rule  cancel_order order_paid  src/cancel_order.ts  reached by cancel_charged.test, once
rule  create_order invalid  src/create_order.ts  NOT REACHED
reads  orders.status retry_payment  src/retry_payment.ts  in its SQL
query  list_orders orders  src/list_orders.ts  reads all of orders
step  orders.status pending -> failed complete_order  seen in fail_returns_stock.test, once
```

| Question | Command |
|---|---|
| Which rules did no test reach? | `grep "NOT REACHED" audit.txt` |
| Which did one request reach? | `grep ", once" audit.txt` |
| Where would a wrong amount, told to a worker, pass? | `grep "NOT TOLD APART" audit.txt` |
| Where does a worker end in silence? | `grep " ends " audit.txt` |
| Which actions change an order's status? | `grep "^writes.*orders.status" audit.txt` |
| Who reads it? | `grep "^reads.*orders.status" audit.txt` |
| Which queries read whole tables? | `grep "reads all of" audit.txt` |
| What did my change do? | `git diff audit.txt` |

- **"Reached" is not "tested".** `reached by` says that a test got
  there, not that it would fail if the rule were wrong. Only breaking
  the rule shows it.
- **An `ends` line:** decide who notices: a cron that looks for rows left
  waiting, or [`keep: true`](workers.md#how-a-run-ends).
- **A `writes` line:** after you fix a rule in one action, others that
  write the column may need it too.
- **A `reads` line:** before a column means something else, open each
  action and worker that reads it. What they do with it is not said.
- **A `query` line** is no fault: a small table may be read whole. Drop
  an index, and the diff says `reads all of`.

It does not know rules you never wrote, or what migrations do. Of a
worker's own code it has the queries: the rest is in `workers.txt`.

## `workers.txt`

`check` runs each worker's own code, with the data of the first test
that ends it. The worker has no network: what it sends comes to a
stand-in that fails in six ways, each tried twice. Read the file and
commit it:

```text
charge  sent  POST http://pay.example.test/charges
charge  sent    {"cents": 1250}
charge  402  -> refused {}
charge  empty 200  -> threw "Unexpected end of JSON input": `charge_failed` runs, told "threw"
charge  two tries  sent the same
```

Is each `->` right? An empty 200 that ends in `charged` is a mistake
only you see. `<varies>` is what the two tries sent differently,
`<kept out>` what may be a secret.

The worker gets its whole `// timeout`, on a clock nobody waits for.
`check` fails for a worker still running 5 seconds after it, and for an
idempotency key that is new at each try. The stand-in cannot answer
`https`: the file says so, and how the worker ended. Where the machine
lets no program hold a network and files of its own, a note says so and
no worker is run. What the worker prints is in a file that a note names.
[What the worker is given](workers.md#under-kissly-check).

## Two errors that stop `check`

Both fail though every test passes.

**`error[step_new]`.** A row went where `audit.txt` has no `step` line.
A change let a customer who had paid be charged again: a row went from
`paid` to `charging`. If rows may go there, run the `mv` the error
gives. If not, it is a mistake.

**`error[reach_lost]`.** No test reaches what one used to. Write a test
that gets there or, if none should, run its `mv`.

Running `check` again accepts nothing.
