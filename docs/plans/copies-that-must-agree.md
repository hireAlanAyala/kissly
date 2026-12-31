# Copies that must agree

2026-12-29. Asked for by the map's line "Copies that must agree"
(`mvp-map.md`, stage 3). **Closed on 2026-12-31**: no marker and no command. `audit.txt`
gained `reads` lines (#223). The trial that decided it is below, "What the trial said".

## The decision

**No marker for repeated text. It would have caught none of the 11 mistakes it
was proposed for, and one of the 16 at best.** The copies that were alike
stayed alike. What went wrong was a place that never held the rule, a page that
said more than its action accepts, or a state with a value nobody thought of
there.

What lies beneath is wider than copies: **the places that do the same thing,
set side by side with what each reads.** Kissly can work that out from the SQL
and the actions, with no mark in the code. It is the first part of
`code-map.md`, widened. It did not pass `decision-new-primitives.md`: an agent
with grep might do as well. The trial of the two, below, says that it does.

## What the advisers said, and what comes first

Both would build no marker and no named view, and both pointed past the question,
at the five mistakes where a place did not think of one of a state's values:

1. **A state's values, place by place**: looked into, and nothing is built. The build
   would have named 38 places for one mistake, or guessed. One rule in the guide in its
   place (`state-values.md`).
2. **The trial of the command is changed**: tasks from another application too, since these mistakes
   shaped the command; an agent with its usual search and the build's list of
   queries, not grep alone; and what counts is the finished change, right or
   wrong under sealed tests, not the list. A lead must hold in most runs of a task.
3. **If it is built**: only what differs, only what was asked, a few lines, and
   "reads", never "checks": reading a table does not prove deciding by it.
4. **To count first**: how many of the six rules that a place never held could have
   stood in the table, as a `CHECK` or `UNIQUE` that every action must pass.
5. **A calculation may be shared, a decision may not**: a small pure function for
   the amount or the date, while each action says for itself what it does about it.

## What the copies were

Each mistake was opened in the code before and after its mending.

| What the places were | First cause (11) | Second cause (5) |
|---|---|---|
| A place that never held the rule: no text to compare | L1.3, L1.8, L2.1, L2.7, L4.3 | a retried code mail |
| A page's words or button against what an action accepts | L1.9, L2.6, L2.8 | |
| A page's own script, one line in the wrong order | L2.5 | |
| A state's value not thought of: a list not lengthened, an `else` that took it, every copy alike and wrong | L3.7 | L1.7, "nothing was paid", the refused refund |
| A condition wider in the writer than its readers suppose; the copied part was intact | L4.5 | |
| The same SQL, one copy differing | | L3.5 |

- L3.5 is the one copy that differed (`state = 'due'` where ten others had
  `IN ('due', 'sending')`), and its comment shows that it was meant.
- "Did they hear that it is open" stands eight times, byte for byte the same,
  and a second condition six times. Neither ever differed. L4.3 is a ninth
  place that never had the first.

## What each idea catches

Counted strictly: a place that never mentioned the thing holds no copy.

| Idea | Of 11 | Of 16 |
|---|---|---|
| Marked blocks of identical text | 0 | 1 at best (L3.5) |
| One named SQL view or condition | 0 | 1 at best (L3.5) |
| A page's offer followed and accepted (page tests, built) | 4: L1.8, L1.9, L2.6, L2.8, each from a state the test must make first | 4 |
| An agent with grep, told of the change | 3 of the 3 a change made; the mender had edited each place in that change and erred all the same | 4 of 4 |
| The same, asked about a rule in a built application | about 4 more; never L1.3, L2.1, L2.7, which do not name the thing | about 5 |
| What touches what, side by side | 5 shown in one line (L2.1, L2.7, L2.8, L3.7, L4.3), 3 in part (L1.8, L1.9, L2.6) | 6 and 6 |

Nothing reaches L1.3 (the rule was nowhere), L2.5, L4.5 or the code mail.
"Shown in a line" is not "noticed": six readers with a list like it found 4, 4
and 2 of eight faults, and 1, 2 and 3 without (`mvp-2.md`). The lines here are
fewer and say what differs. Whether that is enough is the trial's question.

## What it would have looked like

Not built. Kept so that nobody has to think of it again.

Asked about one column, action, worker or page, it answers with what changes
it, decides by it, asks for it and shows it; then the actions that do the same
thing, with what each reads. Shape, not final wording:

```
$ kissly touches charge_card
asked for by   reads
book           bookings closures rooms waits
accept_offer   bookings closures rooms waits
pay_again      bookings                 alone: not closures, rooms, waits

$ kissly touches mails.state
to dropped   from due, sending   accept_offer cancel_booking close_room and 6 more
to dropped   from due            reopen_room                 alone

$ kissly touches pay_again
decides by   bookings.state hold_until charge charge_tries
offered by   show_booking      reads all of these but charge_tries
```

The three answers are L2.1, L3.5 and L2.8.

- **It only says.** Most differences between two such actions are right, and
  the framework knows no rule. A person or an agent reads the line.
- **Every language, and SQL.** Reads and writes are SQLite's own word about
  each statement, as `audit.txt`'s `writes` lines are today. Which worker an
  action asks for and which action a page calls are the build's. A condition
  written in the handler's language is not seen; the columns it needed are.
- **False alarms.** "Reads" is more than "decides by", and a page need not
  repeat every refusal. So it starts at one name, never shows the whole
  graph, and says "alone" only where three or more do the same thing.
- **Cost.** Nothing to write or keep: one command.

### As data

The owner, 2026-12-30: the output is to be more data-driven, so that a language
model can understand it. The answers above are laid out for the eye: a line
needs its heading, and "alone: not closures" is a remark. As data, each line is
one fact, whole by itself, and each value has its name. A sketch, with the facts
of `examples/ecommerce-ts`, and not a ruled form:

```
$ kissly touches orders.status
column=orders.status fact=changes action=create_order from=(new) to=pending file=src/create_order.ts
column=orders.status fact=changes action=complete_order from=pending to=confirmed file=src/complete_order.ts
column=orders.status fact=changes action=complete_order from=pending to=failed file=src/complete_order.ts
column=orders.status fact=changes action=cancel_order from=pending to=cancelled file=src/cancel_order.ts
column=orders.status fact=reads action=cancel_order file=src/cancel_order.ts
column=orders.status fact=reads action=complete_order file=src/complete_order.ts
column=orders.status fact=reads action=get_order file=src/get_order.ts
column=orders.status fact=reads action=list_orders file=src/list_orders.ts
column=orders.status fact=reads action=page_load_dashboard file=src/page_load_dashboard.ts
column=orders.status fact=reads action=retry_payment file=src/retry_payment.ts
```

- **One form for a person, an agent and `grep`**, as
  `../internal/decision-plain-text.md` asks: one fact, one line, in a fixed
  order.
- **It says no more than is known.** `from` and `to` are what the tests saw, as
  the `step` lines of `audit.txt` are, and not all that can be.
- **Some questions need no command.** What no test reached and what reads a
  whole table are lines of `audit.txt` today: `grep "NOT REACHED"`,
  `grep "reads all of"`.

## What the other tools do with it

- **`audit.txt`** has `reads` lines beside `writes`. It is committed, so a
  new reader of an old column is a changed line in review: L4.1, where a tick
  that only said "they came" began to decide about money.
- **Page tests** stay the tool for a page that promises too much: 4 of the 11
  today, when the test first makes the state in which the action refuses.
  The agent file should ask for that test.

## Rivals

- **A name on every place a rule is held**, the marker widened. The mark is
  forgotten exactly where the rule is: in the place that lacks it.
- **Asking an action what it would answer, saving nothing**, so that a page
  cannot promise more. It ends the three page mistakes and no other, and a
  shared function with a page test does it today. Waits.
- **An agent that greps.** Free, and already there. It comes to every place
  that names the thing, and to none that does not. The trial is for this one.

## The trial

As planned on 2026-12-29, for the booking application. The owner said to run it,
2026-12-30. The booking application is in no repository of ours, so it was run on the
example shop as it stood before eight of its own faults were mended, with about 120
actions written round it: the shop alone was read whole in one call.

- **Tasks.** Eight, from the application as it stood before a known fault.
  Six are the request that a mender was given and that led to the fault, in
  the owner's words, with no hint: three where the missed place names the
  thing (L3.5, L3.7, L4.5) and three where it does not (L4.3, L4.1, L3.3).
  Two are faults of the first build, asked as the rule in the owner's words
  (L2.1, L2.7); these two give the question away, and are read apart. Two
  more tasks where nothing is missing.
- **Asked.** Before you edit: list the places that must change or be read
  again.
- **Two ways.** With grep alone; and with the answers above as well, made by a
  script over the SQL. Kissly is not changed.
- **Runs.** Three for each task and way: 60 short ones, a new agent each.
- **Counted.** Whether the faulty place is on the list; how many places are
  listed; output tokens. Sorted by somebody who does not know the way.
- **Do not build** if the second way names the place in fewer than two tasks
  more than grep, taking two runs of three as a find; or if it does so only by
  listing twice as many places.

## What the trial said

2026-12-31. **Not built, by the bar set beforehand.**

| | `grep` alone | With the command too |
|---|---|---|
| Known mistakes found, of 8 (in two runs of three) | **8** | at most 8, so two more was out of reach |
| Places listed for a task | 10.4 | 11.0 |
| Uses of a tool | 8.0 | 8.6 |
| Text read, tokens | 56,000 | 56,000 |

It stopped after 31 of its 60 runs, by a rule for stopping early that was written
before the first. No faulty place was found by the command alone, and the agents who
had it opened the files all the same.

**Why `grep` is enough**: an action is one small file with its SQL written out in it.
To search for the table finds each place that does the same thing, also one that never
names the rule. What was feared above, that a search comes "to none that does not"
name it, did not happen: the table's name was there each time.

**What it does not show:**

- a much larger application: this one had 158 files and 7,800 lines;
- the booking application. The shop's faults were real too, but only one request of
  the eight is one that a mender got wrong;
- the finished change, right or wrong: only the list of places was judged;
- a weaker model, which may need the help more. The one that searched had also
  written the code round the shop.

**Then a working model of the command was shown to four reviewers**, with the case for
it as a demonstration. All four said: the `reads` lines alone, and no command. They
were simulated, each an AI told how to look (one by TigerBeetle's style, one as an
auditor, one as an attacker), so they are advice, and no evidence of what people would do.

**So** (owner, 2026-12-31): `reads` lines, built, as an exception to
`../internal/decision-new-primitives.md` that is written down there. No command.
Ask again when an application is too large for `grep`, with that application.
