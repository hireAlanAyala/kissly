# It seems Kissly cannot do this: what now?

If it seems impossible, you have not said it yet. Say it like this:

**A row says where things stand. An action moves it on. A page
shows it.**

That is every feature there is. Only who starts the action differs:

| Who starts it | You write |
|---|---|
| A person | An [action](actions.md) with a route |
| The time | A [cron](cron.md) that looks for rows that are due |
| An outside service | A [worker](workers.md), which names an action when it is done |

## Say it

1. **What is the row?** What waits, is owed, or is half done is a row too,
   with a status.
2. **Who moves it on?** One of the three above.
3. **Which status is the last?** Then it is finished.

Now you have the tables and the names of the files.

## What you called it, what it is

| You called it | It is |
|---|---|
| A queue, a timer, a retry, a workflow, a job that takes an hour | Rows that are due. A cron takes a few at each run, and moves them on |
| A cache, a history, a count, a limit on how often | Rows, written by the action that changes the facts |
| A chat, a progress bar, a page that follows along | Rows, and a page with [`// live`](live-partial-updates.md) |
| A library, a payment service, a picture to shrink | A worker that calls it |
| A lock, a transaction | Nothing to write: one action writes at a time, and its save is whole |

## One, worked through

"When an order is not paid in an hour, remind the person. After a day, give
the goods back."

1. The row is the order, with a `status` and `next_at`, the time something
   is due.
2. Time moves it on: a cron reads the orders whose `next_at` has passed.
   After an hour it asks for the worker that sends the mail, and sets
   `next_at` to the next day. After a day it gives the goods back.
3. It ends as `paid` or `given_back`.

One table, one cron, one worker, and a test that
[moves the clock](testing-workers-and-time.md).

## What no action can change

How the server meets the world is fixed. It answers with pages and not with
JSON, [one server has one database](scaling.md), and every size and count has
[a limit](reference-limits.md).
