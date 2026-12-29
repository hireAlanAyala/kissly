# Input limits (`// input`): dropped

The owner, 2026-12-29: "I think the validator doesn't fit cleanly into our syntax
and responsibilities and even if we build it, it won't have moved the needle on
stress testing the user space any more than just brute fuzzing." And: "It made me
uncomfortable trying to encode them in a comment DSL."

It was designed in full and read by both advisers before it was dropped. The design
stands below, so that nobody has to do it again. **Read this first part before
taking it up.**

## What it was

Lines under an action's route that say what data it takes, read by the build:

```
// input name: text 1..60
// input capacity: 1..100 | null
// input meal: meat | fish | plants
```

A wrong shape would be refused before the application's code runs; `check` would send
each edge and just past it; the build would refuse a page that sends a field the
action does not take.

## Why it was dropped

1. **It is a schema language inside comments.** Our comment lines name plain facts
   about an action: its address, how often it runs, that its page is live. These
   lines are a language: kinds, ranges, choices, "may be null", and by the design's
   own list still to come: lists, objects in lists, days, files, raw text. Each is
   syntax to learn, to parse, to explain and to keep. No editor or type checker of
   the developer's language understands any of it.
2. **What is valid is the application's business.** A room holds 100 people
   because of the business. The framework would refuse shapes and the handler limits,
   so the handler repeated each limit and `check` held the two together: one rule in
   two places, and a boundary that took a table to explain.
3. **It would not have found the mistakes we make.** Of the 49 real mistakes in the
   booking applications it would have caught almost none. Measured earlier, random
   requests with worked-out inputs found 8 of 8 planted faults and with declared
   ones 7. What holds random requests back is who sends them and in which state,
   not the values.
4. **It failed our own bar for primitives.** The design says so: it passes the first
   half for what the tools would know, not for the checking, and the second half
   "weakly".

## What we give up, plainly

- **A page that sends a field its action does not take** stays unseen by the build.
  A test that presses the button finds it.
- **Shape checks stay written by hand**: about 100 lines in the booking application,
  most of them in shared helpers.
- **An unchecked input can reach a visitor.** One did: `choose_time?from=1e16` showed
  the failure page. Nothing was saved wrong. About 20 more places check nothing, most
  in our own examples.

## What does the work instead

- **Plain code**: the action checks its data and answers with a status, and an
  `assert` holds what must be true. The table's `CHECK` stops a wrong save.
- **Random requests**, as today, for whoever does not use the buttons.
- **A crawl that acts like a person** (being designed): it takes what to type from the
  form itself, its choices, `min`, `max` and `required`, which the developer has
  written already. That is where better inputs come from without new syntax.

## When to take it up again

Any one of these, seen in real applications and not supposed:

- wrong or missing input checks become a common cause of real mistakes;
- the crawl and the random requests are shown to miss faults because they do not
  know the limits;
- developers who are not us ask for it, having written the checks by hand.

**Then do not begin from the comment lines.** They were the part that felt wrong. Ask
first whether it can be ordinary code in the developer's own language that the tools
learn from by running it. And begin with what the tools need, not with refusing
requests: the refusal was the dearest part and the least needed.

## What the advisers said

Neither rejected it, and each changed it: every field always sent, with `| null` for
one that may be empty, in place of `?`; an old page told to reload when a field is not
known; duplicate keys refused; text counted in code points; an "ok" outside the limits
fails the save. They disagreed on one thing, whether the server should refuse a value
outside the limits before the handler runs. That was never settled.

## The design, as it stood

2026-12-29. Nothing was built. The census and the measurements behind the
numbers are not in the repository.

### The conclusion

**An action says what it takes in comment lines under its route: `// input
people: 1..100`. The build reads them, in every language, without running
code.** One line per field: its name, its kind, its limits.

- **The kind is checked at the door**, in the Zig server, before the
  application's code runs. A wrong kind, a missing field, a field nobody
  declared: the request is refused whole.
- **The limits refuse nothing at the door.** A person can type 101 people, and
  the handler tells them why, as today. The handler repeats the check, and
  `check` holds the two together: it sends the edges and just past them, and
  fails when the action saves outside its own limits.
- `route` is given the fields as values (`req.data`), and is left out when it
  would only copy them.

It passes the bar for new primitives, weakly on the second half: see "The bar".

### The census (145 actions, every one read)

| | booking | two shops, 6 small apps |
|---|---|---|
| Actions | 53 | 92 |
| Requests: body, path only, query, nothing | 11, 8, 4, 5 | 25, 26, 5, 15 |
| Actions a worker's answer goes to | 11 | 13 |
| Lines that only check shape and range | 103 | 219 |

The 79 body fields, by what the code checks them as:

| Kind | Uses | In the design |
|---|---|---|
| Text (9 emails, 3 tokens) | 33 | `text 1..60`; a pattern stays in the handler |
| Whole number (8 are cents) | 24 | `1..99` |
| Id | 9 | `id` |
| Day, `2027-01-05` | 4, one app | `day`, a later step |
| One of a few words | 3 | `meat \| fish \| plants` |
| Yes or no | 2 | `bool` |
| List of objects | 2, both `create_order` | `1..10 of`, a later step |
| File | 2 | `file`, a later step |
| Object in an object, fraction, date with time | 0 | not built |

16 of the 79 may be absent.

**Unchecked today**: 4 places in the booking application, about 15 in the examples,
4 workers' answers. One fails for a visitor: `choose_time?from=1e16` shows the
failure page. In our examples: a note's 1,000 limit exists only in the page; a
bank's event without a charge is looked up as `"undefined"`; the Zig shop
reads a price of `12.5` as 12.

### 1. Where it is written, and what it looks like

```
// input name: text 1..60        characters, as SQLite's length() counts
// input hour_cents?: 1..100000  whole; `?`: may be null or left out
// input room: id
// input meal: meat | fish | plants
// input child: bool
// query from?: 0..23            `// query` exists; it gains a kind
// path item: id                 a path value other than :id
```

- **Numbers** are whole, within ±9007199254740991: what JSON and every
  language hold alike. Larger ones travel as text, as the guide says now.
  Money is a whole number of cents; there is no money kind.
- **A number says both ends. Left out is null.** No default values.
- **Lists**, when built: `// input items: 1..10 of`, then `// input
  items.quantity: 1..99`. Flat lines, one level.

Rejected:

- **Checks in `route`'s code, read by the build.** 57 of the booking
  application's 103 lines are in shared helpers: a build that follows them
  guesses, and each language needs a reader.
- **The language's types.** Parked, one per language, and needs a type checker.
- **A file of its own.** Away from the action it guards.
- **`id products`.** It refuses nothing, and `check` already learns the table
  from tests and rows.
- **Email and pattern kinds.** Nobody agrees what an email is, and the Zig
  core has no pattern engine. `text 3..200`, and the handler's own test.

### 2. What is refused, what the handler keeps

| Refused at the door | Left to the handler |
|---|---|
| Not an object; a field twice, undeclared or missing | A number or length outside its limits |
| Text for a number, a fraction, null without `?` | A word that is not a choice; a pattern |
| An id or a day that is not one | Rows, time, two fields together |

TigerBeetle splits the same way: `input_valid` refuses a message of the wrong
size, and a zero amount gets a result code from the state machine.

**A fraction is refused, though a person can cause one**: the booking page
turns pounds into pence in the browser. Send what was typed as text and work
it out in `handle`; "pounds sent for pence" happened in such a page sum.

**The client gets** what a `route` returning null gives today: "This could not
be done. Nothing was changed." Under `dev` the page adds the reason.
**Kept**: a count per action and field, shown by `status`, and a log line. No
failure record on a live site (a stranger could fill the ring); one under `dev`.

### 3. A field nobody declared, and what else is in

- **Refused.** Dropped hides a misspelt optional field; passed on gives the
  handler what nobody checked. The cost: a page open across a deployment that
  removes a field is refused until loaded again.
- **Path and query values: in.** The shop's second path value is unchecked today.
- **A worker's answer: in**, the same lines on the action it goes to, checked
  at `action.charge_paid(...)` in the worker. A bank's odd answer ends the run,
  and its `// failed` action follows.
- **What a handle gives a worker: out.** Both ends are the developer's code.
- **Another service's call** (a bank's event): `// input raw` gives `req.body`
  as text, to that action only.

### 4. A limit the table's CHECK states too

**Repeated, and compared by running.** Not taken: the limit would no longer
stand at the action, and a CHECK can only be partly read. Not compared by the
build: only a shared name ties a field to a column (`hour_cents` is 1..100000
in `rooms`, 1 or more in `bookings`), which is a guess. `check` sends the
edges; a value inside the limits that a CHECK refuses fails, naming both.

### 5. What the build can refuse in a page

Every page call found in the applications (35) writes the object out:
`action.edit_room(id, { name, hour_cents, capacity, version })`.

- Written out: a field the action does not take, and a required one left
  out, are build errors. No guessing.
- Built some other way (a spread, a variable): a `note:`, nothing checked.
- A value's kind is judged only for a literal: `Number(x)` says nothing certain.
- The same for `action.<name>(...)` in a worker.

### 6. How `check` uses it

Today `check` varies what tests sent, and knows a CHECK's numbers. With the lines:

| Value | What it can say |
|---|---|
| Inside, from tests and rows (most) | as today |
| At each edge | `never saved at its limit: edit_room capacity 100` (a note) |
| Just past each edge | **"said ok to capacity 101; the action says 1..100"** (fails) |
| Inside, refused by a CHECK | "inside the limits, and the table refused it" (fails) |
| Wrong shape (1 in 100) | nothing new: the door is ours, and our fuzzer tests it |

- An action no test sends can be sent, and a worker's answer made up within
  its lines: today `check` only repeats what tests gave.

TigerBeetle's workload decides whether each transfer is valid before sending
it, and its auditor knows what must come back. `check` has no model of an
application. The lines are the one piece it can have: inside or outside is
known beforehand, and "outside is never saved" is checked.

**It will not reach much further.** Measured before: inferred inputs found 8
of 8 planted bugs, declared ones 7; in the booking application the sender
holds requests back, not the values.

### 7. Required or optional

**Required, once every step is built.** An action with no `// input` line takes
no body, and one sent is refused. The cost in the booking application: 27 lines
in 11 actions and 5 kinds on `// query` lines; 38 actions untouched; about 100
lines of checks go. Until then an action without lines works as today.

### 8. What it costs a request

In the Zig server: bytes in, a verdict out, once for every language. One pass,
no allocation, the project's body limit, 32 fields an object, one level of list.

Measured (`bench/`, ReleaseSafe, not tuned): `book`'s body of 7 fields and
147 bytes, 269 ns; an order of 20 lines, 1,386 bytes, 2,098 ns. Today the
server finds one text field in `book`'s body in 81 ns, three in 387 ns.

- A read has no body: nothing.
- A create takes about 19 µs (52k a second): 269 ns is 1.4% if nothing pays
  for it. Two things can. The pass gives each field's place, replacing today's
  search per field. And an action with no `route` function reads its rows in
  one trip; 9 of the booking application's 11 body actions take two.
- **Not measured in the server.** The door lands only when the create and
  transfer benchmarks show no loss.

### 9. The REPL

`repl .edit_room name=Loft capacity=12`: the lines say `12` is a number and
`Loft` text. A missing field is answered with the lines. Made-up data is a
value inside each line.

### 10. The steps, each landable alone

1. **The build reads the lines** into the manifest; `check` sends edges and
   past them, and says the two failures above. No server change.
2. The build checks page and worker calls against them.
3. The door, and `req.data`; a `route` may be left out. A fuzzer of the door
   against a reference parser, in CFO. Gated on the benchmarks.
4. A worker's answer; `check` makes answers up.
5. The REPL.
6. `day`, lists, `file`, `raw`. Then required.
7. Undecided: the live server fails a save outside the limits, as an `assert`
   does. Decide from how often step 1's report is a false alarm.

### The bar

| | With what exists | With the lines |
|---|---|---|
| Refuse a wrong shape | Done well by hand, in 103 lines | The same, in 27 |
| A page sends a field the action lacks | Nothing sees it | A build error |
| `check` knows a limit | Only a CHECK's number | "said ok to 101" |
| An action without a test; the REPL's `capacity=12` | Not sent; not known to be a number | Sent; known |

**First half: passes**, for what the build, `check` and the REPL can know; not
for the checking itself. **Second half: weakly.** One mistake a visitor can
meet reached a finished application (`from=1e16`). The other unchecked values
are mostly in our own examples, and none is known to have hurt anyone. Read
strictly, the bar allows step 1 only.

### One action, before and after: `edit_room`

Before: these lines, then the rest exactly as it stands in After.

```ts
import { body_of, line, whole } from "./lib/input.ts";

// [route] .edit_room
// match POST /staff/rooms/:id
export function route(req: RouteRequest): RouteResult | null {
  const body = body_of(req.body);
  return {
    id: req.params.id,
    data: { name: line(body.name), hour_cents: whole(body.hour_cents), capacity: whole(body.capacity), version: whole(body.version) },
  };
}
```

After, in full:

```ts
import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";
import { capacity_max, hour_cents_max, room_name_max } from "./lib/limits.ts";
import { words } from "./lib/words.ts";

// [route] .edit_room
// match POST /staff/rooms/:id
// input name: text 1..60
// input hour_cents?: 1..100000
// input capacity?: 1..100
// input version: 1..4294967295

// [prefetch] .edit_room
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    me: db.query("SELECT users.email, staff.role FROM users LEFT JOIN staff ON staff.email = users.email WHERE user_id = ?1", [ctx.user]),
    room: db.query("SELECT version FROM rooms WHERE id = ?1", [ctx.id]),
    namesake: db.query("SELECT id FROM rooms WHERE name = ?1", [ctx.data.name]),
  };
}

// [handle] .edit_room
export function handle(ctx: HandleContext, db: WriteDb): string {
  const { me, room, namesake } = ctx.prefetched;
  const { name, hour_cents, capacity } = ctx.data;
  if (me?.role !== "owner") return "not_owner";
  if (!room) return "no_room";
  if (name.length < 1 || name.length > room_name_max) return "invalid";
  if (hour_cents === null || hour_cents < 1 || hour_cents > hour_cents_max) return "invalid";
  if (capacity === null || capacity < 1 || capacity > capacity_max) return "invalid";
  if (namesake && namesake.id !== ctx.id) return "name_taken";
  if (ctx.data.version !== room.version) return "changed_meanwhile";
  db.execute("UPDATE rooms SET name = ?2, hour_cents = ?3, capacity = ?4, version = version + 1 WHERE id = ?1",
    [ctx.id, name, hour_cents, capacity]).expectRows(1);
  db.execute(`UPDATE mails SET state = 'dropped' WHERE state IN ('due', 'sending') AND wait_id IN
    (SELECT id FROM waits WHERE room_id = ?1 AND people > ?2 AND state = 'offered' AND offer_until > ?3)`,
    [ctx.id, capacity, ctx.now]).expectRows("any");
  db.execute(`UPDATE waits SET state = 'waiting', offer_until = 0
    WHERE room_id = ?1 AND people > ?2 AND state = 'offered' AND offer_until > ?3`, [ctx.id, capacity, ctx.now]).expectRows("any");
  return "ok";
}

// [render] .edit_room
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.sig({ message: "Saved. Bookings there are keep their price." }); return;
    case "not_owner": page.sig({ message: words.not_owner }); return;
    case "no_room": page.sig({ message: words.no_room }); return;
    case "invalid": page.sig({ message: "A name has 1 to 60 characters, an hour costs £0.01 to £1000.00, and 1 to 100 people fit." }); return;
    case "name_taken": page.sig({ message: "Another room has that name." }); return;
    case "changed_meanwhile": page.sig({ message: "Somebody changed this room meanwhile. Load the page again." }); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
```

From `[prefetch]` down nothing changed: the handler still answers for its
limits. The `route` function and three helpers go, and the action takes one
trip, not two. One behaviour changes: the page trims the name, not the server.

### What a developer and a page see

The build, for a page:

```
error[input_field_unknown]: this call sends `capasity`, and .edit_room takes no such field
  --> src/show_studio.ts:62:5
   |
62 |     capasity: amount(field(form, "capacity")), version: Number(form.dataset.version),
   |     ^^^^^^^^ .edit_room takes: name, hour_cents?, capacity?, version
   = help: write `capacity`. The fields are the `// input` lines of src/edit_room.ts
```

The door, on the page under `dev` and in the log; a visitor on a live site
sees the first two lines only:

```
This could not be done
Nothing was changed.
.edit_room was not run: `capacity` is text ("12"), and the action takes a whole number
  input: src/edit_room.ts:9  // input capacity?: 1..100
  help: send a number from the page, or declare `text` and read it in handle
```

`check`:

```
failed: edit_room: it saved a value outside its input
7 | zoe POST /staff/rooms/$room_1 {"name": "Loft", "hour_cents": 1225, "capacity": 101, "version": 1}
8 |     -> edit_room ok
  |                  ^^ said ok to capacity 101; the action says 1..100 (src/edit_room.ts:9)
  = help: refuse it in handle before the first write, or change the line
```
