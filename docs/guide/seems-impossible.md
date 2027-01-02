# It seems Kissly cannot do this: what now?

It can. Whatever you are building, it is this:

**Remember something. Change it when something happens. Show it to whoever
needs to know.**

| You are building | Remember | What changes it | Who sees it |
|---|---|---|---|
| Bookings | A seat, who holds it, and until when | A person books. Time frees what was not paid for | The customer, the front desk |
| Payments | An order, and what is owed | The payment service answers | The customer, your accounts |
| Email and notices | A message, and whether it was sent | Time: what is not sent is sent | The person's inbox, or a live page |
| A help desk | A ticket, its replies, its status | Customers and staff write. Time flags who waits too long | Both sides, live |
| A chat | A message, and who wrote it | A person writes | Everybody in the room, live |
| Sign-in | A code, and when it ends | A person asks for it, and types it | That person |
| Subscriptions | A plan, and the next payment's date | The date comes. The payment service answers | The customer |
| Approvals | A request, and who said yes | A manager presses a button | Who asked |
| Reports | What is there already | Nothing new | Your staff |
| A log of who did what | A line for each thing done | The action that did it, in the same save | Your staff |
| **Yours** | | | |

Fill in the last row, and you have your files:

- **Remember** is a table. What waits, is owed or is half done is a row too,
  with a status.
- **What changes it** is an [action](actions.md) when a person does something,
  a [cron](cron.md) when the time comes, and a [worker](workers.md) when an
  outside service must answer: it names an action when it is done.
- **Who sees it** is a page, with [`// live`](live-partial-updates.md) when it
  must follow along.

## When you arrive with a technical word

| You need | You write |
|---|---|
| A queue, a timer, a retry, a workflow, a job that takes an hour | Rows that are due. A cron takes a few at each run, and moves them on |
| A cache, a history, a count, a limit on how often | Rows, written by the action that changes the facts |
| A library, a picture to shrink | A worker that calls it |
| A lock, a transaction | Nothing: one action writes at a time, and its save is whole |

## What no action can change

How the server meets the world is fixed. It answers with pages and not with
JSON, [one server has one database](scaling.md), and every size and count has
[a limit](reference-limits.md).
