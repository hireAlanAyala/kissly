# Outside services: what if it says no, fails, answers late, or never?

**Say only what you know.** A card company or a mail service does not answer
yes or no. It says yes, no, something new, or nothing, and sometimes too late.
Give each its own value in the row, its own words on the page, and its own test.

[Workers](workers.md) has the parts used here. The example is a place in a
class. It is held for a quarter of an hour while the card is charged.

| The row says | You know | The person is told | Then |
|---|---|---|---|
| `asking` | You asked | "Your card is being charged." | Wait |
| `unknown` | Nothing: it failed, or the answer made no sense | "We do not know yet whether your card was charged. We are asking." | A cron asks |
| `not_charged` | It said no | "Your card was not charged." | They may pay again |
| `paid` | It said yes | "You have paid." | They have the place, or you owe the money back |

A refund is one more such call, with its own row, key, values and
[words](rules.md#what-may-follow-what). It can be refused for good: then you still
owe the money, and staff must see it.

## It says no

The worker hands the answer on, and one action reads it. **Only the word for no
is a no.** Every other answer ends as `unknown`:

```ts
// [handle] .payment_answered
export function handle(ctx: HandleContext, db: WriteDb) {
  const { booking } = ctx.prefetched;
  const { status, charge_id } = ctx.data;
  if (!booking || booking.payment === "paid") return "ignored";

  if (status === "succeeded" && charge_id) {
    db.execute("UPDATE bookings SET payment = 'paid', charge_id = ?2 WHERE id = ?1", [ctx.id, charge_id]).expectRows(1);
    if (!booking.cancelled && ctx.now < booking.held_until) return "ok";
    // The money came, and what it was for has gone: all of it is owed back.
    db.execute("INSERT INTO refunds (booking_id, state, refund_key, asked_at) VALUES (?1, 'due', ?2, ?3)",
      [ctx.id, ctx.random.id("refund_key"), ctx.now]);
    return { status: "owed_back", keep: true };
  }

  const not_there = status === "not_found" && ctx.now >= booking.sent_at + not_found_after_ms;
  if (status === "declined" || not_there) {
    db.execute("UPDATE bookings SET payment = 'not_charged' WHERE id = ?1", [ctx.id]).expectRows(1);
    return "ok";
  }

  // Every other answer. It is not a no.
  db.execute("UPDATE bookings SET payment = 'unknown' WHERE id = ?1", [ctx.id]).expectRows(1);
  return { status: "not_known", keep: true };
}
```

```test
charge_card $b ends payment_answered {"status": "under_review", "charge_id": null}
    given {"amount_cents": 2000, "key": "$key"}
    -> not_known
ann GET /bookings/$b
    -> show_booking ok
    shows "We do not know yet whether your card was charged."
    hides "Your card was not charged."
```

## It fails, and is tried again

The failure action writes `unknown`, and [a cron](cron.md#ask-again-when-no-answer-came)
asks again with the same key. The test reads the key first, and expects it twice.
The timeout takes half a minute of its clock, and the cron comes at the full one:

```test
let key = SELECT charge_key FROM bookings WHERE id = $b
charge_card $b ends timed out
    given {"amount_cents": 2000, "key": "$key"}
    -> payment_failed ok
ann GET /bookings/$b
    -> show_booking ok
    shows "We do not know yet whether your card was charged. We are asking."
after 30s
charge_card $b ends payment_answered {"status": "succeeded", "charge_id": "ch_1"}
    given {"amount_cents": 2000, "key": "$key"}
    -> ok
```

**Try a mail until it is of no more use, not a number of times.** Five tries can
be over in three minutes, and the service is down for ten. Its row is `due`,
`sending`, `sent`, `refused` or `dropped`. A failure makes it `due` again, later
each time. After the third, or a no for good, staff see whom to ring:

```test
send_mail $mail ends threw
    given {"email": "ann@example.com"}
    -> mail_failed ok
sue GET /staff
    -> show_staff ok
    shows "ann@example.com"
```

## The answer comes after the reason has gone

Ann cancels while her card is being charged. Neither "nothing was paid" nor "you
get it back" is known to be true. So say both sides. The handler above writes
what you owe when the late yes comes:

```test
ann POST /bookings/$b/cancel
    -> cancel_booking ok
    shows "We do not know yet whether your card was charged. If it was, you get all of it back."
charge_card $b ends payment_answered {"status": "succeeded", "charge_id": "ch_1"}
    given {"amount_cents": 2000, "key": "$key"}
    -> owed_back
ann GET /bookings/$b
    -> show_booking ok
    shows "€20.00 is being paid back to your card."
```

Test the end of the quarter of an hour as well: a yes that comes at that very
moment is too late.

**What takes a mail's reason away drops the mail, also while it is being sent.**
Else it fails, and is tried again:

```ts
db.execute("UPDATE mails SET state = 'dropped' WHERE wait_id = ?1 AND state IN ('due', 'sending')", [ctx.id]).expectRows("any");
```

```test
ann POST /waits/$w/leave
    -> leave_wait ok
    shows "A mail about a place may still reach you: forget it."
send_mail $mail ends threw
    given {"email": "ann@example.com"}
    -> mail_failed ignored
after 1h
expect SELECT state, tries FROM mails WHERE wait_id = $w
    -> dropped, 1
```

A mail that was tried may have arrived, even when it failed. If what it said is
no longer true, write another that says what is.

## No answer ever comes

While the place is held, ask for the same charge again. **Once nobody wants it,
never charge: only look.** A second cron asks for a worker that finds the charge
by its key:

```ts
open: db.queryAll(`SELECT id, charge_key FROM bookings
  WHERE (payment = 'unknown' OR (payment = 'asking' AND asked_at <= ?2))
    AND (cancelled = 1 OR held_until <= ?1)
  ORDER BY asked_at, id LIMIT 4`, [ctx.now, ctx.now - lost_after_ms]),
```

`lost_after_ms` is five minutes, far longer than the worker's timeout: a run that
was lost with the machine is found so.

"Not found" soon after the charge may mean "not arrived yet". Believe it an hour
after the charge was last sent:

```test
find_charge $b ends payment_answered {"status": "not_found", "charge_id": null}
    given {"key": "$key"}
    -> not_known
ann GET /bookings/$b
    -> show_booking ok
    shows "We do not know yet whether your card was charged."
after 1h
find_charge $b ends payment_answered {"status": "not_found", "charge_id": null}
    given {"key": "$key"}
    -> ok
ann GET /bookings/$b
    -> show_booking ok
    shows "Your card was not charged."
```

Go on asking, and after that hour show the charge to staff with its key. They can
ask the company. Never let time alone turn `unknown` into a no.

## A second one, while the first is still going

**A charge: refuse the second** until the first is settled. Only after a no is it
a new charge, with a new key:

```ts
if (booking.payment === "asking") return "payment_asking";
if (booking.payment === "unknown") return "payment_unknown";
```

```test
ann POST /bookings/$b/pay
    -> pay_again payment_asking
    shows "Your card is being charged already."
charge_card $b ends timed out
    given {"amount_cents": 2000, "key": "$key"}
    -> payment_failed ok
ann POST /bookings/$b/pay
    -> pay_again payment_unknown
    shows "please do not pay again"
```

**A mail: the newest counts.** A new code, or a corrected address, drops the older
mail as above. That one may still go out, so its answer must change nothing:

```test
send_mail $old ends mail_answered {"status": "accepted"}
    given {"email": "anne@example.com"}
    -> ignored
```

## "Sent" is not "in time"

A place is kept for Ann for an hour, and mail is down for most of it. Her mail is
"sent", and she has ten minutes left. So **start the hour when the mail went
out**, not when you decided to write it:

```ts
db.execute("UPDATE waits SET kept_until = ?2 WHERE id = ?1 AND state = 'offered'",
  [mail.wait_id, ctx.now + offer_ms]).expectRows(1);
```

```test
after 1m
send_mail $mail ends mail_answered {"status": "accepted"}
    given {"email": "ann@example.com"}
    -> ok
after 59m
ann POST /waits/$w/take
    -> take_place ok
```

- The mail says "for an hour from this mail", and no time of day.
- If none goes out in three hours, the offer ends, and Ann waits on where she
  was in the line: she never had a turn.
- "Sent" means that the service took it. Nobody knows that it was read.

## See each test fail

| Break this | The test that fails |
|---|---|
| Every answer but yes is a no | The strange answer |
| The cron makes a new key | Tried again |
| A late yes does not ask who cancelled | The late yes |
| "Not found" is believed at once | No answer ever |
| Only `due` mails are dropped | Ann leaves the list |
| The hour starts at the offer | The hour |
