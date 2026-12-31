# The DOTS Architecture

DOTS is the server under Kissly: Deterministic, Ordered, Transactional Server. It makes one change
at a time, saves it whole or not at all, and keeps what it needs to show you afterwards what
happened. This paper says how, what it costs, and what DOTS will never do. Where each promise ends
is in [What Kissly promises](promises.md).

## Problem Statement

Most web applications are people looking at pages and changing shared data: shops, bookings, back
offices. Take a shop with one mug left.

Two people press Buy in the same second. The server reads the stock for the first: 1. It reads it
for the second, before the first is saved: still 1. Both are told yes. One of them has bought a mug
that does not exist.

A third person buys something else. The card is charged, and the server dies before it saves the
order. They have paid, and the shop has no record of it.

The rule was never wrong. "Do not sell what you do not have" was written down, and tested. What
failed was the code around it: what is read when, who goes first, what survives a crash. Every
application writes that code again, and its tests rarely catch it, because they never press twice in
the same second.

DOTS takes that code away. The application says what to read and what should follow. The server
decides when it runs, in what order, and whether it is saved.

## Overview

DOTS is one program on one machine. Below it is one SQLite database. Beside it run the processes
that hold the application's code, called sidecars. A sidecar has no connection to the database and
answers no visitor.

An application is a set of actions. An action is one thing a person does, or one page, written as up
to four functions:

- `route` takes the request apart
- `prefetch` names the rows the decision needs
- `handle` decides: it is given the rows, and returns a status and a list of writes
- `render` makes the page for that status.

When someone presses a button, the server:

- finds the action, and who is asking by a signed cookie
- gives it its place in the order, one time and one random seed
- waits until every change before it has been saved or refused
- reads the rows, and sends them to a sidecar
- receives the status, the writes and the page, and checks them against its limits
- saves the writes in one transaction
- sends the page.

A page that only reads takes the same path without a place in the order. Several can be under way at
once.

The page is sent after the commit, never before it. Kill the server a moment later and the change is
still there. Cut the power, and the last seconds of changes can be lost: DOTS does not yet wait for
the disk before it answers.

When a sidecar crashes, or does not answer in five seconds, nothing was changed, and the page says
so. The server ends the process and starts another.

Slow work, such as charging a card or sending a mail, is done by a worker, outside every
transaction. When it ends it can name an action, which goes through the same steps as any other. A
schedule and an open page whose data has changed go through them too. There are four ways for
something to begin, and one path.

## Design Decisions

### Decide It Once

Architecture usually grows from many small choices, made by whoever is there: where this check goes,
what is retried, who holds the lock. Each is easy to get right and hard to get right two hundred
times.

DOTS makes these choices once. Forget the page for a status, or read the clock in a decision, and
the project does not build. A page of advice would not do the same: advice is followed until the
week it matters.

The cost is freedom. An application that needs another shape of server should use another server.

### As Simple as a Function

An application on DOTS is a function:

    (request, rows, time, seed, visitor) -> (status, writes, page)

Everything the decision depends on goes in on the left, and everything it causes comes out on the
right. That function is easy to read, to test and to run again. The rest of this paper is about what
it takes to keep it true on a real machine, where processes die, disks fill and two people press the
button in the same millisecond.

### Bring the Data to the Decision

In the usual design the application holds a transaction open and talks to the database inside it.
The locks are held while the application thinks.

DOTS does the opposite. The rows are named first, read by the server, and handed over whole. The
decision runs on what it was given and cannot ask for more. The writes come back as a list, and run
in one transaction with nothing between them.

TigerBeetle goes further and moves the decision into the database, which it can because it knows its
one kind of business. We do not know yours. So the code stays yours, in your language, and only the
data moves.

### One Change at a Time

We once ran several changes at the same time, and counted. 2,000 transfers, one item each. All 2,000
were answered "Transferred". 500 had been. Every handler was correct.

So changes now go one at a time. From the moment one reads its rows until it is saved, no other
change comes between. This is the "ordered" in DOTS: the stock that `handle` checked is still the
stock when it saves.

It costs speed. The same transfers went from 41,000 a second, wrong, to 30,000, right. And one slow
change holds up those behind it, which is why slow work belongs in a worker.

Why not lock the rows? Locks work, when the author takes the right ones, in the right order, every
time. "Everything before me is finished" is one sentence, and nobody can forget it.

### Work Outside the Transaction

A card cannot be charged inside a transaction. The other company has no part in our commit: if we
roll back, the charge stays.

So an action never calls the outside. It saves the order as "waiting for payment" and asks for a
worker, both in one transaction. If the order is not saved, the card is never charged.

Now the server dies while the worker is talking to the bank. Nobody can know whether the charge went
through. At the next start DOTS does not guess and does not charge again. It ends the work as "no
answer" and runs the action the application named for that, which can ask the bank. The order is
there, still waiting, and so is the customer's name.

Trying again until it works is the obvious alternative, and we removed it. A retry hides a failure
from the only person who knows whether a second attempt is safe.

### Determinism

The same input gives the same result. An action is given its rows, its time, its random values and
who is asking. The clock, chance and the network are refused: a `handle` that reaches for one is
stopped, and told the line and what to use instead.

Four things follow from it:

- **A failure can be run again.** With recording on, the call holds the rows, the time and the seed,
  so the failure happens again on your own computer, a week later, under a debugger.
- **A change can be compared.** Run the recorded calls through the new code, and see which answers
  moved.
- **An open page can be drawn again** at any moment, because drawing it changes nothing.
- **A test cannot be lucky.** What it needs from the clock and from chance, it says.

Two ways out remain: a variable kept between calls, and a file read from the disk. For those,
`kissly replay` runs every recorded call again in a fresh process and compares the answers byte for
byte.

### Time and Chance

Each action has one time, fixed before any of its code runs. All four functions see the same one.

For changes the server guarantees more. Each has a later time than the one saved before it, to the
microsecond, even when the machine's clock is set back. So the row with the latest time is the row
that was saved last.

Random values come the same way. `ctx.random.id("order")` gives this action the same id each time it
runs, and nobody outside can guess it.

### Everything Has a Limit

There are 128 connections. A decision has five seconds. Every queue, list and buffer the server
holds has a size, and beside each in the code stands why it is that number and what happens to the
one who is over it.

Visitor number 129 waits or is told, and the first 128 do not notice. One thing has no limit yet: a
slow query. Nothing stops it, and everybody waits for it.

### Every Failure Has an Answer

A person who pressed a button has one question: did it happen? DOTS answers it in one of three ways.
It was not saved. It was saved. Or it was saved, but the page could not be shown. When the server
cannot know, it does not guess: it stops without answering.

The developer has another question: why? When an action fails, the page also shows a reference.
Under it the server keeps how far the action came, what the code threw and how long it took, in a
file beside the database. It is not in the database, because the database may be what failed.

Where recording is turned on, `kissly replay` gives the call to the code as it is now, and says
whether the answer changed. A bug report becomes something you can step through.

### An Open Page Stays Current

Someone at the counter leaves the order list open. A new order comes in, and it is on their screen.

The application wrote no event and named no channel. It wrote `// live`. The server knows which
tables the page read, and when a commit writes one of them, the page is drawn again by the same code
that drew it first. If the result is the same, nothing is sent.

This is sometimes more work than needed: a page about one order is drawn again when another order
changes. We prefer that. Too much drawing costs a little processor time. Too little shows somebody
old data as if it were new, and nothing would say so.

### Your Code Can Crash

The application's code runs in another process. It can loop, leak or crash, and the server goes on
answering. It can be written in another language, since what passes between them is bytes. And it can
be replaced after each save during development, while the server keeps its database open.

A process that sent a damaged answer is ended, not asked again. It has broken one rule and may have
broken others. A new one starts from a state we know.

A sidecar is kept small on purpose. The server reads the rows, runs the writes, keeps the order and
knows who is asking. What is written once in the server does not have to be right again in every
language.

### Stop, Do Not Guess

When the server finds itself in a state it holds to be impossible, it stops. In production too. One
that goes on writes its confusion into the database, where it outlives every restart.

A server that stops loses the requests it holds, and starts again from its files. There is one
start, used after an update and after a crash. So the start that matters most is not the one that
runs least.

### Simulation Testing

Most of the faults that matter need bad luck: two events in the wrong order, a process that dies
between two lines. Waiting for luck is not a test.

So the network, the clock and the sidecar can each be replaced by one that a test controls, and the
server cannot tell. A run draws everything that happens from one number, the seed: who connects,
what is cut off halfway, which answer comes late, damaged or never. Beside the server runs a simple
model that does one thing at a time, and what the server saved must be what the model has. When a
run fails, its seed is enough to see it again.

The test of a test is whether it can fail. For what matters most we break the rule in the server on
purpose, and see that the test says so.

### Pay for What You Use

A request should cost what it uses. For three weeks ours did not. Each one wrote over about 400 KB
of memory whatever it needed, because the space for the largest possible request was part of a
structure that was written whole. Every test passed. When it was mended, pages were served about
twice as fast.

Since then a tool reads the compiler's output, and every large write whose size the compiler knows
is on a list, with a reason. A new one fails our tests. Speed is lost in small, reasonable steps, so
it is guarded like correctness: by something that fails.

### What It Is Made Of

DOTS depends on the Linux kernel, the Zig compiler and its standard library, and SQLite. Nothing
else.

SQLite is compiled into the server, so the database is a function call away. That is what makes it
reasonable to read every row before the decision and to run changes one at a time: each is short.
All the rows of an application are in one file, which can be opened with ordinary tools.

Zig says plainly where memory comes from. It is also TigerBeetle's language, so parts of DOTS are
TigerBeetle's own code, taken over file by file, with each difference explained.

Your application is compiled into its own server, with its actions, limits and queries inside. A
query for a column that is gone is found on your computer, not by a visitor.

## What DOTS Will Never Do

You will ask for some of these. The answer is no, in every version. Each makes one application
easier to write today, and every application harder to trust.

**Act behind your back.** No middleware, no hooks, no listeners. The server runs nothing of yours
before, after or around an action that the action does not name. Work that reaches the outside is
never tried again by itself: a second attempt nobody asked for can charge a card twice. You write
one more line. In return, what you read is what happens.

**Leave a side effect uncontrolled.** A decision cannot send a mail, charge a card or write a row.
It returns a list of what it wants. The server saves that list, and only then does a worker reach
the outside. There is no third way.

**Use two databases.** Save the order in one and the payment in the other, and one day only one of
them is saved. No order of steps prevents it. One application has one database.

**Share the database with another writer.** The server is the only program that may write to it. A
script that changes a price while an action is deciding has changed it behind the decision's back.
Others may read.

**Take memory after the start.** The server takes all of its own memory when it starts. A busy hour
cannot make it grow until the machine kills it.

**Give a person an HTTP status.** Nobody should meet a 404 or a 500. The page says what happened, in
words, to the person it happened to.

**Migrate down.** Code that undoes a change to your tables is written for the worst day and first
run on it. You go forward with the next migration, or back to a backup.

## Conclusion

DOTS makes one trade. You give up deciding when things happen and in what order. You get back a
program that can be read from top to bottom and believed. The parts are old: decide on data, one at
a time, write it down, limit everything. Together, under an ordinary shop or booking site, they mean
that two people cannot buy the last mug.

## References

None of these ideas is ours alone. The ones that DOTS is made from:

- [TigerBeetle's
  Architecture](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/ARCHITECTURE.md) and
  [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md) - The
  closest relative, and the model for this document too. Reading before deciding, memory set
  aside at the start, time given from outside and assertions in production are all there. So is
  the order: a time and a place first, then the commit.

- [The End of an Architectural
  Era](https://www.vldb.org/conf/2007/papers/industrial/p1150-stonebraker.pdf) - Stonebraker and
  others, 2007. Why a database for short transactions can run them one after the other, with no
  locks and no waiting for a user inside them.

- [The Case for Determinism in Database Systems](https://www.vldb.org/pvldb/vldb2010/papers/R06.pdf)
  - Thomson and Abadi, 2010. Setting the order first and executing after it.

- [The LMAX Architecture](https://martinfowler.com/articles/lmax.html) - Martin Fowler on a
  financial exchange whose business logic is one thread that is handed everything it needs.

- [Functional Core, Imperative
  Shell](https://www.destroyallsoftware.com/screencasts/catalog/functional-core-imperative-shell) -
  Gary Bernhardt. Decisions as functions of data, with everything that touches the world around the
  outside.

- [Crash-Only Software](https://www.usenix.org/conference/hotos-ix/crash-only-software) - Candea and
  Fox, 2003. If a program must be able to start after a crash, let that be the only way it starts.

- [Testing Distributed Systems with Deterministic
  Simulation](https://www.youtube.com/watch?v=OJb8A6h9jQQ) - Will Wilson on how FoundationDB was
  developed inside a simulator.

- [The Power of 10](https://spinroot.com/gerard/pdf/P10.pdf) - Gerard Holzmann's rules for
  safety-critical code at NASA. Limits on loops and memory, and at least two assertions a function.

- [How SQLite Is Tested](https://sqlite.org/testing.html) and [Appropriate Uses For
  SQLite](https://sqlite.org/whentouse.html) - What we lean on, and when one should not.

- [Datastar](https://data-star.dev) - The server sends HTML and the page follows it, with no second
  application in the browser.
