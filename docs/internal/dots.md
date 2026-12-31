# The DOTS Architecture

DOTS is the server under Kissly: Deterministic, Ordered, Transactional Server. This document is a
technical overview of how it works inside. It includes a problem statement, an overview, the reasons
for the design decisions, what DOTS will never do, and the work of others that it is made from.

## Problem Statement

DOTS is a server for applications that:

- are mostly people looking at pages and changing shared data
- have rules about that data that must hold when two people act at once
- call other companies' services, which are slow and sometimes fail
- are changed for years, often by someone who did not write them
- have to say what happened when something went wrong.

Most web applications are like this: shops, bookings, back offices. Take the sale of the last item
in stock. The usual server opens a transaction, asks the database how many are left, compares in the
application, writes the new number and commits. Every step is right, and it is still wrong when two
people do it at once and both read "1". The same code has a second fault when the payment is taken
and the process dies before the commit, and a third when nobody can say afterwards which of the two
it was.

None of these is a fault in the rule "do not sell what you do not have". They are faults in the
machinery around the rule, and each application writes that machinery again. Tests rarely find them,
because they hang on an order of events that a test does not control.

DOTS takes the machinery away from the application. The application says what to read, and what
should follow from it. When that happens, in what order, whether it is saved and what is remembered
of it is the server's.

## Overview

DOTS is one program on one machine. Beside it run the processes that hold the application's code,
called sidecars, and below it is one SQLite database. The browser talks to DOTS alone. A sidecar has
no connection to the database and answers no visitor.

An application is a set of actions. An action is one thing a person does, or one page, and is
written as up to four functions:

- `route` takes the request apart
- `prefetch` names the rows the decision needs
- `handle` decides: it is given the rows and returns a status and a list of writes
- `render` makes the page for that status.

When someone presses a button, the server:

- finds the action by its address, and who is asking by a signed cookie
- gives the action its place in the order, and with it one time and one random seed
- waits until every change before it has been saved or refused
- reads the rows
- sends the rows, the time, the seed and the visitor to a sidecar as one message, the CALL
- receives one message back: the status, the writes and the page
- checks the whole answer against its limits
- begins a transaction, runs the writes, appends them to the log, and commits
- sends the page.

The page is sent after the commit and never before it, so a page that says "saved" is true. If
anything fails before the commit, nothing was changed, and the page says that instead.

A page that only reads takes the same path without a place in the order. Several can be under way at
once.

The log is an append-only, hash-chained file beside the database. Each entry holds the writes of one
change and the background work that change asked for. A worker is a function that does such work: it
charges a card or sends a mail. It runs outside every transaction, in processes of its own, and when
it is done it names an ordinary action, which goes through the steps above like any other. If it
fails, the server runs the action that was named for its failure.

So there are four ways for something to begin: a person's request, the end of a worker, a schedule,
and an open page whose data has changed. All four go through one pipeline and are held to the same
rules.

When a sidecar crashes, or does not answer in five seconds, the server answers its requests with
"nothing was changed", ends the process, and starts another. Because writes come back as data and
are run by the server, a sidecar that dies in the middle of a decision has changed nothing.

When the server itself crashes, it reads its log against the database at the next start. A
transaction that did not commit is not in the database. Background work asked for by such a
transaction is set aside and never run. Work that had been running is not run again, since nobody
can know how far it came. It ends as "no answer", and its failure action decides what that means.

## Design Decisions

### Decide It Once

Architecture usually grows from many small choices, made by whoever is there: where this check goes,
what is retried, who holds the lock. Each is easy to get right and hard to get right two hundred
times.

DOTS makes these choices once. There is one place for each kind of code, and the build refuses it
anywhere else. A page of advice would not do the same: advice is followed until the week it matters.

The cost is freedom. An application that needs another shape of server should use another server.

### As Simple as a Function

Here is a mental model for an application on DOTS. It is a function:

    (request, rows, time, seed, visitor) -> (status, writes, page)

Everything the decision depends on goes in on the left, and everything it causes comes out on the
right. That function is easy to read, to test and to run again. The rest of this document is about
what it takes for the model to be true on a real machine, where processes die, disks fill and two
people press the button in the same millisecond.

### Bring the Data to the Decision

In the usual design the application holds a transaction open and talks to the database inside it.
The locks are held while the application thinks. The set of rows it will touch is known only when it
has touched them.

DOTS turns this round. The rows are named first, read by the server, and handed over whole. The
decision runs on what it was given and cannot ask for more. The writes come back as a list, at most
21 of them, and run in one transaction with nothing between them.

TigerBeetle goes further and moves the decision into the database, which it can because it knows its
one kind of business. We do not know yours. So the code stays yours, in your language, and what
moves is only the data: out once and back once.

A `prefetch` that depends on what the request says takes a second message: one to learn which rows
are needed, and one to decide.

### One Change at a Time

At most one change is between reading its rows and saving them. This is the "ordered" in DOTS, and
it is what makes the check in `handle` worth writing: the stock it saw is still the stock when the
write lands.

We did not begin with it. The first version ran several changes at once, and we measured what that
did: 2,000 transfers of one item were all answered "Transferred", and the target gained 500. No
error was logged. Every handler was correct.

There are two reasons to order changes instead of locking rows. The negative one is that SQLite
takes one writer at a time, so much of the parallel work would end in a queue anyway. The positive
one is that an order can be reasoned about. "Everything before me is finished" is one sentence. The
rules of row locks fill a chapter, and the application's author has to know it.

The order is set before a change begins, not by which one is ready first. Changes commit in the
order of the times they were given.

This puts a ceiling on changes per second, and one slow change holds up those behind it. That is why
slow work does not belong in one, and why workers exist.

### Work Outside the Transaction

A card cannot be charged inside a transaction. The other company has no part in our commit: if we
roll back, the charge stays.

So an action never calls the outside. It asks for a worker, and that request is saved with the
change that made it. If the change is not saved, the work is never begun. The worker's result comes
back as a new action, in its own place in the order, reading rows that are true then and not when
the work began.

A worker runs at most once for each request. The obvious alternative is to try again until it
succeeds, and we removed it. A retry hides a failure from the only person who knows whether a second
attempt is safe. The application can ask again, in the action that handles the failure, where a
reader can see it.

### Determinism

Determinism means that the same input gives the same result. An action on DOTS is given everything
it may depend on, and refused everything else. A `handle` that asks for the clock, for a random
number or for the network does not get it: it is told, with the line, what to use instead.

There is no single reason to want this, but it keeps paying:

- **A failure can be run again.** The recorded call holds all there was to know, so the same code
  gives the same answer on another computer, a week later, under a debugger.
- **A change can be compared.** Run the recorded calls through the new code, and see which answers
  moved.
- **An open page can be drawn again** at any moment, because drawing it has no side effect.
- **A test cannot be lucky.** What a test needs from the clock and from chance, it says.
- **The server can be tested by the million.** Any failure is a seed, and the seed is the bug
  report.

A worker is the exception, on purpose. It exists to touch the world, and the world does not repeat
itself.

### Time

Each action has one time, fixed before any of its code runs. All four functions see the same one,
and so does the log.

For changes, the server guarantees more. Their times always increase, also when the machine's clock
is set back, and they commit in that order. "The newest row" is then the row that was saved last. In
most systems those are two different things, and this is found out during a change of the clock.

### Chance

Each action also has a seed of its own, made from its reference with the server's secret key. A
random value is drawn by name: `ctx.random` gives the same action the same value for the same name,
however many times it runs and in whatever order its lines come. Nobody outside can guess it, and a
replay does not have to record it.

### Everything Has a Limit

DOTS sets the size of everything it holds itself when it starts, and allocates none of it
afterwards. There are 128 connections. There are 4 requests under way unless it is built with more.
A change makes at most 21 writes and asks for at most 4 workers. A statement is at most 4,096 bytes.
A decision has 5 seconds.

The numbers matter less than the fact that each one exists. Behind each stands a sentence, kept
beside it in the code: what it bounds, why this number, what happens to the one who is over it, and
who checks.

A limit turns the worst day into an ordinary one. A server without them behaves in a way nobody has
seen before when it is overloaded, and that is a poor time to learn it. With them, the visitor who
does not fit waits or is told, and the others do not notice.

### Every Failure Has an Answer

A person who pressed a button has one question: did it happen? DOTS answers it in one of three ways.
It was not saved. It was saved. Or it was saved, but the page could not be shown. When the server
cannot know, it does not guess: if the commit itself returns an error, the server stops without
answering.

The answer is written in the page. The HTTP status is always 200, for a refusal and a failure too. A
status code and a page are two signals for one fact, and people see only the page.

For the failures an application plans for, the build checks that nobody forgot one. Every status
that `handle` can return must have a page in `render`, or the project does not build.

### The Failure Record

Every failure shows the visitor a short reference and nothing more. Under the same reference the
server keeps, in a file beside the database, how far it came, what the code threw and how long it
took, and what was asked where that is turned on. The file has a fixed number of places and the
newest failure takes the oldest one's.

The record is not in the database, because the database may be what failed. It is not in the log
either, because the log is kept, and what people typed should not be.

Where recording the calls is turned on, `kissly replay` gives a recorded call to the code as it is
now, and says whether the answer changed. This is determinism being spent: a bug report becomes
something that can be stepped through.

### An Open Page Is a Query

A page that says `// live` is kept up to date while it is open. The application writes no events and
names no channels. SQLite tells the server which tables each statement reads and which it writes.
The server remembers what an open page read, and when a commit writes one of those tables, the page
is drawn again by the same code that drew it first. If the result is the same, nothing is sent.

This is sometimes more work than needed: a page about one order is drawn again when another order
changes. We prefer that. Too much drawing costs a little processor time. Too little shows somebody
old data as if it were new, and nothing would say so.

It is bounded like everything else: 64 open live pages, 4 for one visitor, each drawn at most twice
a second.

### The Code Runs Next Door

The application's code runs in another process, not in the server. It can loop, leak or crash, and
the server goes on answering. It can be written in another language, since what passes between them
is bytes. And it can be replaced after each save during development, while the server keeps its
database open.

A sidecar has two states: it works or it is ended. The server does not nurse a process that sent a
damaged answer. A process that has broken one rule may have broken others, and a new one starts from
a state we know.

What a sidecar must do is kept small on purpose. The server reads the rows, runs the writes, keeps
the order and knows who is asking. Whatever is written once in the server does not have to be
written again, and be right again, for each language.

### Shared Memory

The server and its sidecars exchange calls through shared memory, and look for the next one instead
of sleeping until they are woken. This is fast: a call crosses without a copy through the kernel and
without two processes being put to sleep and woken.

It is also the part of the design we question most. The ordering that a socket would give for free
is ours to get right, and a mistake there can hand one request's answer to another. Looking costs
processor time that no request asked for, and on a machine with a single core the two sides get in
each other's way. The choice was made when a request took several messages. It takes one now, or
two, so it has to be measured again against a plain socket.

### SQLite

A database on the same machine is a function call away. That is what makes it reasonable to read all
rows before the decision, and to run changes one at a time: each is short.

SQLite is a library that is compiled into the server. There is no second server to run, to secure or
to lose the connection to. The whole state of an application is a few files, which can be copied,
opened with ordinary tools and kept for longer than the application. SQLite is also one of the most
tested programs there is, and we rely on it for what it promises: that a transaction is saved whole
or not at all.

### No Dependencies

DOTS depends on the Linux kernel, on the Zig compiler and its standard library, and on SQLite, whose
source is in the repository. Parts of it are TigerBeetle's own code, taken over file by file, with
each difference explained.

A server that should run for years should not be made of parts that change every month. It is also a
matter of reading: when a failure leads into the server, the reader never arrives in a package that
nobody here has opened.

### Zig

Memory that is set aside at the start needs no garbage collector and no hidden allocation, and that
leaves few languages. Zig says plainly where memory comes from. It can check a table of limits
against another while compiling, and it links C, which SQLite is. It is also TigerBeetle's language,
so we can begin from code that has been attacked for years.

The build uses the same strength for the application. Each project compiles its own server, with its
actions, its limits and its queries inside. A query for a column that is gone, or a status without a
page, is found on the developer's computer.

### Stop, Do Not Guess

When the server finds itself in a state it holds to be impossible, it stops. The assertions run in
production too.

It sounds harsh, and it is the kind choice. A server that goes on after such a moment writes its
confusion into the database, where it outlives every restart. One that stops loses the requests in
its hands, each of which is saved whole or not at all, and starts again from its files. That is why
the ordinary way to end this server and the way it dies lead through the same start.

### Simulation Testing

Most of the faults that matter need bad luck: two events in the wrong order, a process that dies
between two lines. Waiting for luck is not a test.

So the network, the clock and the sidecar can each be replaced by one that a test controls, and the
server cannot tell. A run draws everything that happens from one number, the seed: who connects,
what is cut off halfway, which answer comes late or never or is damaged. Beside the server runs a
simple model of what must be true, and the two are compared after each step. For the order of
changes the model is a few lines that do one thing at a time. What the server saved must be what the
model has.

About thirty fuzzers attack parts of the server or the whole of it. When one fails, its seed is
enough to see it again.

The test of a test is whether it can fail. For what matters most we break the rule in the server on
purpose, and see that the test says so.

### Pay for What You Use

A request should cost what it uses. That sounds obvious, and we broke it for three weeks. Each
request cleared about 400 KB of memory whatever it needed, because the space for the largest
possible request was part of a structure that was written whole. The server did half the work it
could have. Every test passed.

Since then the compiler's output is read by a tool, and each large write of memory in the server has
to be listed with a reason. A new one stops the build. Speed is lost in small, reasonable steps, so
it is guarded in the same way as correctness: by something that fails.

## What DOTS Will Never Do

Most of these are ordinary in a web server, and people ask for them. They are left out on purpose,
and no version will add them. Each would make one application easier to write today and every
application harder to trust.

**Act behind your back.** No implicit behaviour, because each piece of it opens a space of
situations that nobody can predict or test. No middleware, no hooks and no listeners: nothing runs
before, after or around an action that the action does not show. No automatic retries either: a
second attempt nobody asked for can charge a card twice, or hide for a month that a service is down.
The price is a line you write yourself. What it buys is that reading the action is reading what
happens.

**Leave a side effect uncontrolled.** Deciding changes nothing. It is given no clock, no chance and
no network, and its writes come back as a list that the server runs. What must reach the outside
goes through a worker, is recorded before it begins, and ends in an action of yours. There is no
third way for the world to be touched.

**Let a decision ask a question.** No query from inside `handle`, no lazy loading, no transaction
held open while your code thinks. A decision that can fetch one more row can fetch it at another
moment than the first.

**Use two databases.** One application has one database. With two, a change can be saved in one and
lost in the other, and no order covers both. "Whole or not at all" is a promise only one database
can keep.

**Share the pen.** The database has one writer, and it is the server. A second program that writes
is a change with no place in the order, whose rows no decision knew of. Others may read.

**Take memory after the start.** The server takes all the memory it will hold when it starts, and
none later. A busy hour cannot make it grow until something is killed. SQLite, the one part we did
not write, takes and returns its own while a statement runs.

**Give a person an HTTP status.** There is no 404 and no 500 in the browser. The page says what
happened, to the person it happened to, and there is no second signal to disagree with it. Another
company's machine, which reads no pages, is the one exception the design allows.

**Remove your duplicates.** Two calls that look the same both run. A second comment is a comment,
and a second order is a mistake, and only the application knows which one it is looking at. It says
so in its tables, with a key that may exist once.

**Hide your SQL.** There are no objects that load and save themselves. What is read and what is
written is there as SQL, in the action that does it, and the build checks each statement against
your tables. A layer that writes the queries also hides which rows a decision rests on.

**Say "probably saved".** When the server does not know, it stops without answering. A comforting
page about an unknown result is the one answer that cannot be taken back.

**Warn you.** The build refuses, or it says nothing. A warning that is sometimes wrong teaches
people to pass over the ones that are right.

**Migrate down.** There is no "down" for a migration. Code that undoes a change to the tables is written
for the worst day and first run on it. A mistake is mended by the next step forward, or by a backup.

**Sell you a way out.** A convention can be left, with a marker and a reason beside it. A guarantee
has no switch. If one application could turn off "whole or not at all", the word "guarantee" would
mean nothing in any of them.

What DOTS does not do *yet* is another list, and a shorter-lived one. It is kept with the promises,
each with what to do until then: [What Kissly promises](promises.md).

## Conclusion

DOTS makes one trade. It takes from the application the choice of when and in what order things
happen, and gives back a program that can be read from top to bottom and believed. The parts are old
and well understood: decide on data, one at a time, write it down, give everything a limit. What is
ours is to have put them together for ordinary web applications, and to refuse the ways around them.

## References

None of these ideas is ours alone. The ones that DOTS is made from:

- [TigerBeetle's
  Architecture](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/ARCHITECTURE.md) and
  [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md) - The
  closest relative, and the model for this document too. Reading before deciding, one thread, memory
  set aside at the start, time given from outside and assertions in production are all there. So is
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
