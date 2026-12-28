# Test your rules

A business rule is a sentence: "a person votes for an item once", "a
cancelled order's stock goes back". This page shows how to write such a
sentence as a test, and how to have Kissly play it against your code
each time you change something.

You write what people do, and what they should then see. You write no
code for it, and start no server.

## A rule and its test

The app of [your first app](your-first-app.md) is a list people add to
and vote on. Its rule: a person votes for an item once.

Two of its actions matter here. `create_item` answers
`POST /items/<id>`, and `add_vote` answers `POST /items/<id>/votes`.
Each `handle` returns a status: `add_vote` returns `"ok"`,
`"already_voted"` or `"not_found"`.

Make a folder `tests`, beside `src`, and in it `one_vote.test`:

```test
test: a person votes for an item once

ann POST /items/$milk {"name": "Milk"}
    -> create_item ok
ann POST /items/$milk/votes
    -> add_vote ok
    shows "You voted for Milk."
ann POST /items/$milk/votes
    -> add_vote already_voted
    shows "You have already voted for Milk."

bob POST /items/$milk/votes
    -> add_vote ok
expect SELECT count(*) FROM votes WHERE item_id = $milk
    -> 2
```

Read it aloud. Ann adds milk, and `create_item` answers `ok`. She votes,
and is told so. She votes again, and is told that she has already. Bob
votes for the same item, and may. The database then holds two votes.

Run it, in the project's folder:

```
tiger-web check
```

```
1 test passed, 5 steps
6400 random requests in 32 runs: nothing went wrong
```

The second line is about [requests you did not write](#requests-you-did-not-write).

Your own `route`, `prefetch`, `handle` and `render` ran, with a real
database made from your migrations. The server around them was
simulated, inside one program, and the database was the test's own. The
one `tiger-web dev` uses was not read or changed.

## What a failure looks like

A test is worth something when it fails for a real mistake. Here is one
that is easy to make. The query that looks for an earlier vote forgets
to ask whose:

```
vote: db.query("SELECT item_id FROM votes WHERE item_id = ?1", [ctx.id]),
```

Everything builds, and Ann alone would notice nothing. Run
`tiger-web check`:

```
failed: a person votes for an item once
  --> tests/one_vote.test:13:17
   |
12 | bob POST /items/$milk/votes
13 |     -> add_vote ok
   |                 ^^ it answered `already_voted`
   |
   = page: { message : You have already voted for Milk. }
   = again: tiger-web replay --data=tigerweb/check/runs/one_vote 10ea073de9aa

1 of 1 test failed
```

It names the line, says what happened instead, and shows the page Bob
got. The command after `again` runs that one call once more, so that you
can stop in it with a debugger ([when something fails](failures.md)).

This is also why the test has a Bob. A rule about a person needs a
second person, or it only shows that the first one is served.

## Write one test for each rule

Start from the sentences you would say to someone who works in your
shop, not from the list of your actions. Each sentence is one file, and
the sentence is its name.

Then ask of each: what would a person do to get round it? Do it twice,
do it as someone else, do it too late, do it in the other order. Then
ask what is left when nobody does anything until the time is over, and
when it is undone and done again. Those are the steps to write.

The rest of this page uses a shop
([its tests](https://github.com/hireAlanAyala/tiger_web/tree/main/examples/ecommerce-ts/tests)).
Its orders are placed, charged by a [worker](workers.md), and cancelled or
confirmed.

**Two actions that hold the same rule need a test each.** "At most
three bookings" is checked where a booking is made and again where an
offered one is accepted. A test of the first says nothing of the second,
and that is where a mistake stays: when 88 mistakes were made on purpose
in an application with 71 tests, sixteen had no test to notice them,
most in a second place the rule was written. After writing a test, look
for every other action that makes the same decision. A page that says what
an action will answer ("you can book again") is such a place: open the
page and send the action in one test.

**A refusal that says what to do next needs a test that does it.** "That
code is over. Ask for a new one", and the next answer is "You asked less
than a minute ago": each action is right, and the person is stuck. So the
test does not end at the refusal. It opens the page the person is on, and
sends what the words tell them to send, at that same moment, `-> ok`.

## Who does what

A step begins at the start of its line. What you expect of it is
indented, on the lines under it.

```test
ann POST /products {"id": "$lamp", "name": "Lamp", "price_cents": 1999, "inventory": 5}
    -> create_product ok
```

- **`ann`** is a browser with its own cookie. Any lowercase word will
  do, and the first use of a new one is a new visitor. A person with two
  browsers is two names: `ann`, `phone`. To be signed in, she signs in,
  as people do ("Steps that every test needs", below).
- **`POST /products`** is the method and path that a `// match` line of
  yours answers. A query string may follow the path.
- **`{...}`** is the data the page would send, on the same line. Leave
  it out when there is none.
- **`$lamp`** is an id: 32 hex digits, as `genId()` makes. Its first use
  makes it, and it is the same one after that, in the whole test and in
  every run. In data it stands in quotes, `"$lamp"`, as the text it is;
  in SQL it does not.
- **`-> create_product ok`** is the action that answers and its status:
  what your `handle` returns, or its `status`. Every request has one.

Empty lines are for you. There are no comments: the name says what the
test is for, and a second thing to say is a second test.

## What the person sees

The database can be right and the page wrong. `shows` and `hides` look
at the page:

```test
bob GET /orders/$order
    -> get_order not_found
    shows "Order not found"
    hides "39.98"
```

They look at the text a person reads: tags are taken out, `&amp;` is
`&`, and spaces and line ends count as one space. What a field holds, a
picture's `alt`, a `title` and a `placeholder` count too. So do the
texts an answer sets with `page.sig`.

They do not look at your markup, and do not know what a style sheet
hides: a text that is there and not displayed counts as shown.

Be careful with `hides`. One with a word spelled wrong is always true.
`check` tells you when no page of any test has said the text, and the
surest is to have both: in the shop's test, Ann's own page `shows` the
same "39.98" that Bob's `hides`.

## What the database holds

Prefer what a page shows. Use `expect` for what no page does, such as
the stock that is left:

```test
expect SELECT name, inventory FROM products ORDER BY name
    -> Chair, 5
    -> Lamp, 5
```

Each `->` is a row, its values with commas between them. A value is a
number, `null`, or text. Only a text of one word may stand without double
quotes: `Lamp`, but `"Desk lamp"` and `"2026-07-05 17:00:00"`. The
rows must be all there are, so a `SELECT` that may find several needs an
`ORDER BY`. For no rows, write `SELECT count(*)` and `-> 0`.

A test reads the database and never writes to it. What it needs, it gets
as people do, through your actions. It then cannot begin from a state
your app never gets into.

## A value to use later

A code is sent to Ann by email, and she types it in. The test reads it
from the database, once, with `let`:

```test
ann POST /login/request {"email": "ann@example.com"}
    -> request_login_code ok
let code = SELECT code FROM login_codes
ann POST /login/verify {"email": "ann@example.com", "code": "$code"}
    -> verify_login_code ok
```

`$code` is then a value like any other, in data, paths and SQL. In data
it keeps its quotes, and one that was read as a number arrives as a
number: `{"at": "$when"}`. Ann is signed in from here on, as `ann` has the
cookie she was given.

`let` is also how to have a value that is wrong on purpose:
`let wrong = SELECT printf('%06d', (code + 1) % 1000000) FROM login_codes`.

## A file that somebody adds

```test
ann packs $cat_photo jpg 482130 public
```

`$cat_photo` is then the name of that file, for an action's data. The line
always says who may see it, `private` or `public`. See
[files](files.md#test-it).

## Steps that every test needs

Most tests begin with somebody who signs in. Write those steps once, in a
file of their own that ends in `.steps`. This is `tests/sign_in.steps`:

```test
steps: ask for a code by email, and give it back

they POST /login/request {"email": "$email"}
    -> request_login_code ok
let code = SELECT code FROM login_codes WHERE email = $email
they POST /login/verify {"email": "$email", "code": "$code"}
    -> verify_login_code ok
```

A test plays them with one line, by the file's name:

```test
ann plays sign_in {"email": "ann@example.com"}
phone plays sign_in {"email": "ann@example.com"}
```

- **`they`** is whoever plays the list: here `ann`, then `phone`. Nobody
  else acts in it.
- **`$email`** is the value the line gives by that name: a text, a number,
  or a `$name` of the test. A list sees nothing else of the test, so an id
  that its steps need is given too: `"order": "$order"`.
- **What is left afterwards** is the person's cookie and the rows, as
  after any steps. The values that its
  `let`s and files had are gone, so a test can play it
  as often as it likes.

The rest is as in a test. Each step says what it answers, and a list
writes nothing to the database. A list does not play another list. When a
step in one fails, you see that step and the line of the test that played
it.

**A test of signing in writes its steps out. Play a list only for what the
test is not about.** Someone who reads the test sees one line where six
steps were, so the rule the test is there for must not be among them.

## What a worker comes back with

`create_order` asks a worker to charge the card. In a test your worker
does not run: no card is charged, and no email is sent. You say how it
ends, and your action for that end does run. This is the whole of the
shop's test for its best known rule:

```test
test: a cancelled order's stock goes back, once

ann POST /products {"id": "$lamp", "name": "Lamp", "price_cents": 1999, "inventory": 5}
    -> create_product ok
ann POST /products {"id": "$chair", "name": "Chair", "price_cents": 4500, "inventory": 5}
    -> create_product ok
ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}, {"product_id": "$chair", "quantity": 3}]}
    -> create_order ok
charge_payment $order ends payment_declined {"reason": "card refused"}
    -> ok
expect SELECT name, inventory FROM products ORDER BY name
    -> Chair, 2
    -> Lamp, 3

ann POST /orders/$order/cancel
    -> cancel_order ok
    shows "Cancelled"
ann POST /orders/$order/cancel
    -> cancel_order order_not_pending
expect SELECT name, inventory FROM products ORDER BY name
    -> Chair, 5
    -> Lamp, 5
```

- **`charge_payment $order`** is the worker, and the id it was asked for
  with: `worker.charge_payment(ctx.id, ...)`.
- **`ends payment_declined {...}`** is the action it names, and the data
  it gives it.
- **`-> ok`** is what that action answers.

A worker can also fail, in three ways. Each runs its `// failed` action:

| You write | What happened |
|---|---|
| `charge_payment $order ends threw` | It threw an error |
| `charge_payment $order ends no answer` | The process it ran in was lost |
| `charge_payment $order ends timed out` | Its `// timeout` passed: the clock moves on to that moment. What it asked for may have been done all the same: the card charged, the mail delivered |

These are the ends worth testing most. They are rare while you develop,
and what your app then says to a person who may have paid is a rule too:

```test
charge_payment $order ends no answer
    -> payment_failed ok
ann POST /orders/$order/cancel
    -> cancel_order payment_unknown
    shows "It is not known whether the payment went through"
```

A failed end names the action as well, `-> payment_failed ok`, as the
step itself does not say which runs. A worker that names no action when
all went well can be ended only in these three ways.

A worker that a [cron](cron.md) asked for is ended in the same way, by
the id the cron gave it, after the `after` in which the cron ran.

Until you end it, the worker is running, and you can test what may be
done meanwhile. When the same worker is asked for again with the same id,
end the first run before that step: two at once cannot be told apart in a
test.

**A worker that a step of your test asked for must be ended** before the
test is over: by its request, or by the action that an end you gave a
worker ran. A test that leaves one running fails, and shows the lines
that would end it. So a request that asks for a worker it should not is
found by every test that sends it.

**A worker that the clock asked for need not be.** While time passes, a
cron's run may ask for one, and so may the failure action of a worker
that timed out then. The mail of a paid booking is no part of a test
about cancelling, and the test may end while it runs. You do not end a
test in a wait counted to the second between a timeout and the next cron.

Nothing of such a run is tested there: neither what the worker was told,
nor what its end does. `audit.txt` names each worker that tests left
running, and where:

```
rule  send_order_email left running  src/send_order_email.ts  at the end of late_order.test, paid_twice.test
```

Its `given` line beside it says which tests do state what it was told.

A worker has 16 places here as on a server ([workers](workers.md)): the
action that asks for a seventeenth is refused, and the step that failed
says which worker was full. A test has 16 worker processes, and one worker
alone runs in 14 of them: end one of the first fourteen before the
fifteenth.

## What a worker was told

A payment charged once, and for the wrong amount, passes a test that
only says how the worker ended. `given` says what your action told it:

```test
let key_new = SELECT charge_key FROM orders WHERE id = $order
charge_payment $order ends payment_charged {"charge_id": "ch_1"}
    given {"amount": 3998, "key": "$key_new"}
    -> ok
```

It stands under the worker's end, on one line, before the `->`. You may
write it with every ending, and leave it out where what the worker was
told is not the rule.

It is the whole of the data in `worker.charge_payment(ctx.id, {...})`. A
field too many, one missing or another value fails the step:

```
failed: a payment whose outcome is not known is tried again as the same charge
 --> tests/retry_same_charge.test:8:11
  |
7 | charge_payment $order ends timed out
8 |     given {"amount": 3998, "key": "$order"}
  |           ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ it was given {"amount": 1999, "key": "$order"}
  |
  = note: `amount` is another value
```

The order of fields does not matter; the order in an array does. `5`,
`"5"` and `5.0` are three values, as in a row, and `null` is not a field
left out. TypeScript sends a whole number as `5`. A `$name` is a whole
value, and has one already: an id the test has used, a `let` or a file.

**What it proves** is what your action asked for: this charge, of this
amount, with this key. **What it does not** is what the worker's own
code then does with it, which does not run in a test: one that is told
3998 and charges 39 passes.

## Time

The clock stands still in a test. It begins at midnight of 1 January
2026, and moves when you say so, with one of these or with a worker that
`ends timed out`:

```test
after 10m
ann POST /login/verify {"email": "ann@example.com", "code": "$code"}
    -> verify_login_code ok
after 1s
bob POST /login/verify {"email": "bob@example.com", "code": "$code_bob"}
    -> verify_login_code code_expired
    shows "Code expired"
```

- **`after 10m`** lets time pass: a number and `s`, `m` or `h`.
- **`at 2026-12-24 18:00`** is a moment, in UTC, to the minute. As the
  first step it is when the test begins; later, the time until then
  passes. For seconds, `after 5s` follows it.

[Crons](cron.md) that fall due while time passes run then, each at its
time. The first run of one is a whole interval after the test begins. A
worker you have not ended is timed out when its timeout passes.

`ends timed out` lets time pass too: what is left of that worker's
timeout. A worker of 30 seconds, ended so, moves the clock by up to 30
seconds. Crons that fall due in them run, and any other worker whose
timeout passes in them ends as well.

**A test keeps all your crons together** unless a step says otherwise:
two crons of every 30 seconds both run at 10:00:30, at 10:01:00 and on,
in the same instant. A server does not. There they run one after
another, each counts its interval from the end of its own run, and one
that failed waits up to five minutes. So what one cron ends at 11:00:30
another may tidy twenty seconds later, and people act in between. To
stand there, make a cron late:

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

- **`purge_login_codes runs 30s late`**: the cron's next run comes 30
  seconds after it is due, once. Its later runs count from that run, as
  on a server, so it stays 30 seconds behind the others for the rest of
  the test. The other crons are not moved. The time is a number and
  `s`, `m` or `h`: at most the cron's interval, or five minutes if that
  is longer, which is as late as a server makes it.

Here the cron of every minute runs at 00:01:30, and so at 00:10:30: until
then Ann is told her code expired, and after it the code is gone. Write
the step first in a test of a time that one cron sets and another cron
acts on (an offer one cron makes and another ends), and then stand
where the time is over and the second cron has not come. When one cron
does both, write the step after the run that set the time: the cron
then comes late to the end of what it made on time.

What is due comes a moment before the cron that acts on it, and people act
in that moment too. To stand in it, begin with `after 5s`. With a cron of
every 10 seconds, what Ann then does ends five seconds before a run,
however many whole minutes later that is.

Begin so in every test of a time that people and a cron both set. A hold
for an hour that is given at 10:00:00 ends at 11:00:00, the very second of
another run, so the test never sees it over and not yet handled. One that
begins at 10:00:05 shows what a person sees in between.

One step runs at most 50,000 actions, crons among them, and fails past
that. A cron of every minute runs 43,200 times in 30 days, so a month may
pass in one step, and a year may not. Begin the test later with `at`
instead, or let the time pass in several steps. The other limits of a
test are in [every limit](reference-limits.md).

A cron can explain an answer that surprises you. Had Bob waited until
the next minute, he would have been told `invalid_code` and not
`code_expired`: by then the shop's `purge_login_codes` had deleted his
code.

## What passes and proves nothing

After a run that passed, `check` may add a note. It fails nothing, and
is worth reading:

```
note: tests/price.test:5: no page of any test says "Product aded", so this `hides` would hold with a letter wrong: a test whose page `shows` it settles that
note: tests/price.test:4: `create_product` never answered `ok`: whatever is wrong with its data, it is refused
```

The second is about refusals. A test that a price below zero is refused
also passes when the field's name is misspelt, since a missing price is
refused too. The cure is to have the same request in a test where it is
answered `ok`.

A test you have never seen fail may be wrong. Break the rule in your
handler, run `check`, and put it back. Leave the status where it is,
`if (false && already) return "already_voted";`: with the status gone, the
build stops at the `render` that still has words for it.

## Requests you did not write

You test the mistakes you think of. When all of your tests pass, `check`
sends 6,400 requests of its own, to find some you did not think of. You
declare nothing for it: it learns from your tests what a page sends, and
from the database which row each id names. It then sends that in other
orders, twice, as someone else, with other amounts, longer lists, fields
left out, and ids of rows that are gone or are another table's. A worker
they ask for is ended in each way it can end, whether a test of yours
ends it so or not. Before it ends, requests are sent about its row: a
cancel while the card is charged. After it ended they are sent again, and
a worker that a retry asks for a second time is ended a second time. A
request is repeated straight after its answer, after its worker ended,
and after other requests wrote to its row. A repeat that only saves
twice is not reported: say that it is wrong with a constraint or an
`assert`, and it is. A run ends quietly: the workers that still run are
ended, and your crons run once more on what that left.

In half of the runs each of your crons is late by some seconds of its
own, as on a server, where no two run in the same instant. An action
that trusts what a cron will have done by now is found so, where an
`assert` or a constraint says what it trusts. The test it is kept as
begins with the `runs late` lines that made it fail.

This is the shop, where someone had forgotten that a stranger may send
the id of an order that is not theirs:

```
failed: complete_order: an `assert` in it did not hold
 --> tigerweb/check/found/complete_order_assert.test:8:23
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
  = again: tiger-web replay --data=tigerweb/check/runs/complete_order_assert 10ea073de9aa
  = keep: mv tigerweb/check/found/complete_order_assert.test tests/
```

It came in a run of 200 requests. `check` took out every step it fails
without, and wrote the three that are left as a test.

Mend it, and run `check` again. Those it found are played first: one that
still fails is shown again, and one that does not is said to hold. When
such a test needs a line more before it passes, as how a worker it asked
for ends, that is said too: only you know which end is right.
Then run the `mv`, and it is a test like your own. Read its last `->`
line first: it is what your action answers now, and you know whether that
is right. Change its first line to the rule it now holds.

You may edit one where it lies, before the `mv`. From then on it is
yours: `check` does not delete it and does not write over it. If your
edit cannot be read as a test, `check` fails and shows the line, as it
does for a test in `tests/`, and the file stays as you left it. One you
have not touched is `check`'s own: it fills in the last answer when the
mistake is mended, and removes the file when its action is gone.

**What it can find** is what your code itself says is wrong, in an
action a request runs and in one a worker's end runs:

- an error thrown, or an `assert` that did not hold
- a `route` that ends without a `return`. One that returns `null` has
  refused the request, which is no mistake
- a write the database refused, by a `CHECK`, a `UNIQUE` or a
  `.expectRows`
- a limit passed, such as [too many writes](reference-limits.md) in one
  action
- a handler that ended its process, or never answered
- a handler that answers otherwise when it is asked the same again: it
  keeps something in a variable from one request to the next, and in
  production it would forget it at each restart. Your own tests are held
  to this too

**What it cannot find** is a wrong price or somebody else's order on a
page. Nothing in the code says that these are wrong. An
[`assert` or a constraint](where-a-rule-goes.md) says so, and each one
you write is tried here from then on.

It also says what none of its requests, and none of your tests, came to:

```
never sent     retry_payment: a test that sends it says what its data is
never reached  create_order total_too_large
never ended    send_order_email order_email_sent: a test that ends it so says what its data is
```

- **`never sent`**: no test sends this action, and it needs data. One test
  of it, and it is tried in all of these ways.
- **`never reached`**: a status your action can answer, and never did. It
  is a refusal nobody has seen work, or one that cannot happen.
- **`never ended`**: a way a worker can end that none of its requests'
  workers was ended in. The three failures need nothing from you: every
  worker is ended `threw`, `no answer` and `timed out`, so your failure
  action meets rows you did not think of. An action the worker names is
  played with the data of a test that ends it so, the ids changed to the
  run's own, and with nothing else changed: what a bank answers is not
  made up. With no such test it is not played, and is named here. The
  line also names a worker none of the requests asked for.

Neither fails `check`. A pass means that nothing went wrong in what was
tried, and not that nothing can.

The requests are the same each time for the same code and the same tests,
on any machine. A change to either gives others. They add a few
seconds to the check of the example shop, and most of a minute to that of
a much bigger application. A run of tests you name sends none.

## What you need not test

- **What the build refuses.** A path no action has, a status an action
  never returns, a worker that does not exist, and SQL that does not
  prepare are errors before anything runs, in your code and in your
  tests ([what the build says](build-errors.md)).
- **What the schema makes impossible.** A `CHECK` or a `UNIQUE` holds
  whatever a handler does ([where a rule goes](where-a-rule-goes.md)).
  Test that the person is told in words, and not with the failure page.

## Functions of your own

A function that only computes, such as one that writes an amount as
"$12.50", needs no server and no database. Test it with the tool of the
language it is written in. Node has one built in. This is
`tests/money.test.ts` of the shop:

```ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { price } from "../src/money.ts";

test("an amount is shown in dollars and cents", () => {
  assert.equal(price(5), "$0.05");
  assert.equal(price(1250), "$12.50");
});
```

```
node --import tsx --test "tests/*.test.ts"
```

`tiger-web check` reads only the files whose names end in `.test`.

A rule about what people may do belongs in the other kind of test, even
when one function decides it. Called alone, the function is right. The
mistakes are in what it was given, and in who was asked.

## In CI, and for an AI agent

| Exit code | Meaning |
|---|---|
| 0 | Every test passed, and no request of its own went wrong |
| 1 | A test or a request of its own failed, the build refused the project, or [`audit.txt`](#the-list-of-your-rules) waits for you |
| 2 | A test was refused before it ran, none could be run, or there are none |

A run gives the same output each time for the same code and tests: the
clock and the ids are the test's, and so is `ctx.random`. Each test has
a database and a process for your handlers of its own, so their order
does not matter. One test that fails, or is refused, does not stop the
others. What failed, the notes and the count go to stdout. What is
refused, and what is said of `audit.txt`, goes to stderr.

In CI, follow `tiger-web check` with `git diff --exit-code audit.txt`: it
fails when somebody changed a rule and did not commit the list.

To run one test, or a few, name the files:
`tiger-web check tests/one_vote.test`.

What your handlers print is not shown here; `tiger-web dev` shows it.

## The list of your rules

When all of your tests pass, `check` writes `audit.txt` beside your
`schema.sql`. It is for whoever has to know what your application does:
you in half a year, a colleague, an auditor. You declare nothing for it.
It is taken from your code, and from what the tests did. Commit it.

Each line is one fact, with its action or its column in it, so `grep`
answers questions. These lines are the shop's (`tiger-web check` pads
them into columns):

```
rule  cancel_order order_paid  src/cancel_order.ts  reached by cancel_charged.test, once
rule  complete_order invalid  src/complete_order.ts  NOT REACHED
rule  send_order_email given  src/send_order_email.ts  reached by confirmation_email.test, once
rule  charge_payment ends payment_charged ignored  src/payment_charged.ts  nothing saved, and `payment_failed` did not run
rule  src/money.ts assert(cents >= 0)  ran in confirm_paid.test, confirmation_email.test, ended_not_charged.test and more
rule  orders order_total_not_negative CHECK (total_cents >= 0)  schema.sql  held by the database
writes  orders.status cancel_order  src/cancel_order.ts  in a row there is
step  orders.status pending -> cancelled cancel_order  seen in cancel_returns_stock.test, ended_not_charged.test, order_follows_user.test
step  orders.email_status order_email_sent  NOT SEEN: it writes this column, and no test saw it change
```

| Question | Command |
|---|---|
| Which rules has no test reached? | `grep "NOT REACHED" audit.txt` |
| Which has one request ever reached? | `grep ", once" audit.txt` |
| Where could a worker be told the wrong amount, and no test fail? | `grep "NOT TOLD APART" audit.txt` |
| Where does a worker's answer end in silence? | `grep " ends " audit.txt` |
| Which actions change an order's status? | `grep "^writes.*orders.status" audit.txt` |
| What can happen to a payment, as far as the tests saw? | `grep "^step.*payment_status" audit.txt` |
| What did my change do to the rules? | `git diff audit.txt` |

A line says what was seen, and no more. Read it for what no test would
notice.

- **`rule`**: each status an action answers, each `assert`, each
  constraint of your schema, and for each worker whether a test says what
  it was `given`. What a list of steps reached is "reached by
  sign_in.steps", once, and not by each test that plays it.
- **`reached by`** means that a test got there and expected that answer.
  It does not mean that the rule is tested: that a test would fail if the
  rule were wrong, or that every way to it was tried. In an application
  with 22 mistakes that no test found, the action of 21 had every one of
  its statuses reached. **`, once`** says how little it can be: one step of all your
  tests got there, so the rule has been seen with one set of values. A
  limit reached once has not been tested on both sides.
- **An `assert` `ran in`** a test: it ran there, and held. That is all:
  none of those tests met the case it refuses, however many they are, and
  a test cannot expect one to fail, so no test would notice it gone. It is there for
  what you did not think of, and for the [requests you did not
  write](#requests-you-did-not-write).
- **A constraint** has no test, because SQLite refuses whatever breaks it.
- **`given`** is reached by the tests that state what the worker was told.
  A worker that ends without a `given` in some other test was told
  something there that nobody looked at.
- **`NOT TOLD APART`** names a field of that data, and columns of the
  worker's row, the row whose key is the id the worker was asked for
  with. Each time a test stated the field, the row held the same value in
  each of those columns. So if your action took it from the wrong one,
  every test would still pass:

  ```
  rule  refund_card given amount  src/refund_card.ts  NOT TOLD APART: refunds.amount_cents, refunds.paid_cents
  ```

  Every test here gave the whole charge back. An action that sent what
  was paid, where it should send what is owed back, would have refunded
  every half refund in full, and no test would have failed. The line goes
  when one test states a `given` for a row where the two differ.
- **`ends`**: an action a worker names, and a status of it that is not
  `ok` and keeps nothing. When the worker ends so, nothing is saved, and
  the worker's failure action does not run either: the worker did not
  fail. The row it was asked for stays as it was, with nobody told. These
  lines come from your code, tested or not. For each, decide who notices:
  a cron that looks for rows left waiting, or
  [`keep: true`](where-a-rule-goes.md) with a state somebody sees.
- **`writes`** and **`deletes`**: the actions whose SQL writes a column or
  deletes rows, tested or not. Look here after you fix a rule in one
  action: the others may need it too.
- **`step`**: for a column whose `CHECK` lists its values, each change a
  test made. A change that is missing was not seen; it may still be
  possible. The list names the actions that could make one, and the
  values no row was seen to take or to leave.

**`check` fails when a step is new**, until you have accepted it:

```
error[step_new]: the tests took 1 step that audit.txt does not have
  step     orders.payment_status paid -> charging retry_payment           seen in pay_twice.test, once
  = why: rows now go where none was seen to go: a person says whether they may
  = help: if they may: `mv tigerweb/check/audit.txt audit.txt`; if not, correct the action
```

Here a change let a customer who has paid be charged again. No test
failed, since nobody had thought to write that one down. If it is right, run the `mv`, and the change is
in your next commit for others to see. If it is not, you have found a
mistake.

`check` also fails (`reach_lost`) when nothing reaches what a test used to
reach: a test was deleted, or no longer tests what it did. Anything else
that is new, such as a status nobody has tested yet, changes the file and
fails nothing. A run of tests you name leaves the file alone.

While either waits, `audit.txt` still says what your tests reach now, so
a rule you have just written a test for is not listed as `NOT REACHED`.
The lines that wait are in it, each marked, and you need not compare two
files to find them:

```
grep "NOT ACCEPTED" audit.txt
```

```
step  orders.payment_status paid -> charging retry_payment  NOT ACCEPTED: seen in pay_twice.test, once
rule  image_failed ok  src/image_failed.ts  NOT ACCEPTED: no test gets there now. It was reached by image_lost.test, once
```

Running `check` again accepts nothing. The `mv` does, or a change that
makes the lines untrue.

The list does not know the rules you never wrote, what migrations and
other programs do to your rows, or what a worker's own code does. And it
cannot say that a test would fail if a rule were broken: only breaking
the rule shows that. Where it knows that a test would not, it says so.

## What these tests do not cover

- **The page's own script.** A step sends what a page would send. That
  the button sends it, that a signal is shown, and how the page looks
  are for a browser.
- **What a worker does.** You say how it ends, and with `given` what it
  was told. That it then asks the payment provider in the right words is
  for a test of your own against the provider's test account.
- **What puts things right after a crash.** A test cannot stop the
  server half way. An action that looks for work left unfinished (a
  payment still `asking` after a restart) is tested only as far as a
  worker that ends in `no answer` brings it. Such an action must call
  work lost only at an age longer than the worker's timeout: one that
  calls a worker of `// timeout 30s` lost after 20 seconds asks for
  work a second time that is still running.
- **Pages that are open while something changes**
  ([live pages](live-partial-updates.md)). A step opens a page and reads
  it once.
- **Two people at the same moment.** Steps run one after the other.
  Kissly runs one action that writes at a time, so your handler need not
  expect another in its middle.
- **Your real data.** A test begins with what your migrations make, and
  nothing else.
- **Speed, and the machine.** Many people at once, a full disk and a
  power cut are not here.
