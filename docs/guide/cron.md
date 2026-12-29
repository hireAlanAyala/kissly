# Crons: how is owed work done on time?

A cron is an action that the server runs by itself, every so often. It reads
with `prefetch`, writes with `handle`, and may ask for workers. Nobody asked for
it, so it has no route and no render, and its `id`, `visitor` and `user` are
`null`.

```ts
// purge_login_codes.ts
import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";

// [cron] .purge_login_codes
// every 1m

// [prefetch] .purge_login_codes
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    expired: db.queryAll(
      "SELECT email FROM login_codes WHERE expires_at < ?1 ORDER BY expires_at, email LIMIT 16",
      [ctx.now],
    ),
  };
}

// [handle] .purge_login_codes
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const code of ctx.prefetched.expired) {
    db.execute("DELETE FROM login_codes WHERE email = ?1", [code.email]).expectRows(1);
  }
  return "ok";
}
```

`// every` is a number and `s`, `m` or `h`: from `1s` to `24h`. A project has at
most 16 crons.

## What it promises

- **It looks every so often. It is no timer.** What must happen at a time is a
  row with that time, and the cron asks for rows that are due.
- **A run comes an interval after the last one ended**, or later under load. It
  comes shortly after every start of the server too. Missed runs are not made up.
- **It may do the same work twice.** Mark each row in the same `handle`, so that
  a second run finds nothing.
- **What is due stays as it was until the run.** An action that asks whether a
  hold is over compares its time with `ctx.now`, and does not trust a status the
  cron will write.
- **One cron runs at a time**, the one that waited longest first, and it takes its
  turn with the requests that write.

## What comes free, and is owed to somebody

Bob waits for a bicycle that is held for an hour. When the hour is over a cron
gives it to him, within a minute. A stranger who presses "Take it" in that
minute gets there first, unless the action asks who waits:

```ts
// [prefetch] .take_bike
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    held: db.query("SELECT bike_id FROM holds WHERE bike_id = ?1 AND ends_at > ?2", [ctx.id, ctx.now]),
    first: db.query("SELECT visitor FROM waits WHERE bike_id = ?1 ORDER BY asked_at, visitor LIMIT 1", [ctx.id]),
  };
}

// [handle] .take_bike
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { held, first } = ctx.prefetched;
  if (held) return "taken";
  if (first && first.visitor !== ctx.visitor) return "others_first";
  db.execute(`INSERT INTO holds (bike_id, visitor, ends_at) VALUES (?1, ?2, ?3)
    ON CONFLICT (bike_id) DO UPDATE SET visitor = excluded.visitor, ends_at = excluded.ends_at`,
    [ctx.id, ctx.visitor, ctx.now + 3_600_000]).expectRows(1);
  db.execute("DELETE FROM waits WHERE bike_id = ?1 AND visitor = ?2", [ctx.id, ctx.visitor]).expectRows("any");
  return "ok";
}
```

The action keeps the order of the line, and the cron only tells who is next. A
page that says "free" asks the same question. The test stands in that minute: it
begins five seconds past, a time the cron does not share.

```test
test: who waited for a bicycle has it before a stranger

after 5s
ann POST /bikes/$bike/take
    -> take_bike ok
bob POST /bikes/$bike/wait
    -> wait_for_bike ok
after 1h
zoe POST /bikes/$bike/take
    -> take_bike others_first
bob POST /bikes/$bike/take
    -> take_bike ok
```

For a time that one cron sets and another acts on, make one of them
[late](testing-workers-and-time.md#a-cron-that-comes-late).

## A few rows each run

Take a few, mark them, and ask for their workers, all in one save. A handle has
room for 21 writes and 4 workers, and a run that asks for more is refused whole.
**So take few rows and run often, and write one cron for each kind of work.** One
that asks for two workers does neither while one has no place
([workers](workers.md#when-there-is-no-room)).

```ts
// [cron] .send_mails
// every 15s

// [prefetch] .send_mails
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    due: db.queryAll("SELECT id FROM mails WHERE state = 'due' AND send_at <= ?1 ORDER BY send_at, id LIMIT 4",
      [ctx.now]),
  };
}

// [handle] .send_mails
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const mail of ctx.prefetched.due) {
    db.execute("UPDATE mails SET state = 'sending', tries = tries + 1 WHERE id = ?1", [mail.id]).expectRows(1);
    worker.send_mail(mail.id, {});
  }
  return "ok";
}
```

Four a run is 16 a minute at `15s`, and 48 at `5s`. The rest stay due.

## Ask again when no answer came

A worker that failed leaves its row `unknown` ([workers](workers.md#how-a-run-ends)).
A cron puts it right.

- **Still wanted: ask again with the same key.** If the first charge went through,
  the service answers with that one.
- **Not wanted any more: look, and do not charge.** For an order that was
  cancelled, ask for a worker that only finds the charge by its key. One that is
  found is owed back. "Not found" may mean "not arrived yet": believe it only long
  after the charge was sent, an hour, say.
- **Call work lost only long after its worker's `// timeout`**, or it is asked for
  twice.

```ts
// [cron] .ask_again
// every 1m

// [prefetch] .ask_again
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    unknown: db.queryAll(`SELECT id, total_cents, charge_key FROM orders
      WHERE status = 'pending' AND payment_status = 'unknown' ORDER BY asked_at, id LIMIT 4`, []),
  };
}

// [handle] .ask_again
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const order of ctx.prefetched.unknown) {
    db.execute("UPDATE orders SET payment_status = 'charging', asked_at = ?2 WHERE id = ?1",
      [order.id, ctx.now]).expectRows(1);
    worker.charge_payment(order.id, { amount: order.total_cents, key: order.charge_key });
  }
  return "ok";
}
```

For days, with longer and longer pauses, let each failure move the row's time:

```ts
const minute = 60_000, hour = 60 * minute, day = 24 * hour;

// [handle] .mail_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  const mail = ctx.prefetched.mail;
  if (mail?.state !== "sending") return "ignored";
  // After one minute, then two, four, eight, and from then on every hour.
  const pause = Math.min(minute * 2 ** (mail.tries - 1), hour);
  const state = ctx.now + pause < mail.written_at + 3 * day ? "due" : "given_up";
  db.execute("UPDATE mails SET state = ?2, send_at = ?3 WHERE id = ?1", [ctx.id, state, ctx.now + pause]).expectRows(1);
  return "ok";
}
```

Show what was `given_up` on a page that somebody reads. The action that makes a
mail untrue sets it to `dropped`, also while it is `sending`.

## When a run does not happen

- **It failed**: something threw, or a write was refused. Nothing is saved, the
  log has a warning, and the next run waits twice as long, up to five minutes
  (or its interval, if that is longer).
  One bad row would stop every run: set that row aside, where staff see it, and
  go on.
- **There was no room for its workers, or the server takes no save now** (a full
  disk). Nothing is saved, and it comes again. That is no failure.
- **The database is a trial** (`restore --as=trial`). No cron runs until a start
  names it (`--run`). That is no failure, and nothing is made up later:
  [what a trial does not run](build-dev-deploy.md#what-a-trial-does-not-run).
