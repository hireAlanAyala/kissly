# Time: what time is it, and which came first?

`ctx.now` is the time of the action (`req.now` in `route`): milliseconds since
1970, in UTC, as `Date.now()` gives. It is the same in all four functions, so
an expiry that `handle` checks and `render` shows agree. Keep times in rows
this way, in a column named for it: `expires_at_ms`.

An action a worker names, and a cron's run, have a `now` of their own: when
they run.

## A moment, or an order

- **What a clock says** (an expiry, a date on a page): `ctx.now`.
- **Which write came first** (the newest row, what changed since): `ctx.now_us`.

`now_us` is the same time in microseconds. No two actions that write have the
same one, and the later has the larger. Two may share `now`, and a query
`changed_at > ?1` on it can then miss a row for good.

```ts
db.queryAll("SELECT id, text, changed_us FROM notes WHERE changed_us > ?1 ORDER BY changed_us LIMIT 100",
  [ctx.data.seen_us])
```

Rows that one action writes share both. For a key, use `ctx.random.id`.

## An end

Say on which side the last moment is, and test both. `ctx.now >= ends_at` means
over: at the very moment, it is.

A status that a cron writes comes seconds late. Compare the row's time with
`ctx.now` in the action, and do not trust the status
([what comes free](cron.md#what-comes-free-and-is-owed-to-somebody)).

## Local time

Your code runs in UTC and in American English on every machine. Name what you
want: `toLocaleString("de-DE", { timeZone: "Europe/Berlin" })`.

A rule in local time ("open from 9", "until the end of the day") starts from a
date and an hour there. Two days a year are an hour shorter or longer. So count
in dates, and turn the date into a moment last:

```ts
const clock = new Intl.DateTimeFormat("sv-SE",
  { timeZone: "Europe/Berlin", dateStyle: "short", timeStyle: "medium" });

/** What a clock there shows at a moment: "2026-12-24 18:00:00". */
export function local(ms: number): string {
  return clock.format(ms);
}

/** The moment a clock there shows a day and a time: "2026-12-24", "18:00". */
export function moment(day: string, time: string): number {
  const wanted = Date.parse(`${day}T${time}Z`);
  const ahead = (ms: number) => Date.parse(local(ms).replace(" ", "T") + "Z") - ms;
  return wanted - ahead(wanted - ahead(wanted));
}
```

Of an hour that comes twice, it gives one of the two. One that is skipped
becomes the hour after.

## In SQL

SQL may not read the clock either. Give it the time, in seconds for its date
functions:

```ts
db.queryAll("SELECT id FROM reminders WHERE send_at <= datetime(?1 / 1000, 'unixepoch') LIMIT 50", [ctx.now])
```

A date that a person sends may be the word `now`: check it in `route`, or
SQL refuses it and the action fails.

## A clock that was wrong

The times of writes never go back, also when the machine's clock is set back.
An action that only reads gets the clock as it is, which can then be earlier
than a row's time. So a page that says how long ago something was takes a
negative answer as "just now".
