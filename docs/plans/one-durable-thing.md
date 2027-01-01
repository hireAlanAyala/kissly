# One durable thing: the server's own log goes

Decided 2026-12-27. A design from first principles and two reviewers who
had only the facts and the question; all three gave the same answer.
Nothing here is built yet.

## Why

Every save is written twice: into SQLite, and into the server's own log
beside it. The two can disagree, and most of what was added to the log
since was for that: the marker and lineage, what a start sets aside, what
is refused while the log cannot be written, two fuzzers. With its tool and
tests it is about 7,500 lines. It is never trimmed, a start reads all of
it, and in a trial it was twice the size of the database.

**The storage gap** (put on the roadmap by the owner, 2026-12-29). Counted on
three logs of trials: 184, 303 and 651 bytes a save, so a million saves are
0.2 to 0.65 GB. In all three the log was larger than its database (1.6, 1.9
and 17 times). Saves here are small; larger rows cost more. A site of
ten thousand saves a day adds 0.7 to 2.4 GB a year; one of a million a day,
67 to 240 GB, which fills a small server's disk within months. Nothing else a
server keeps by itself grows without an end. Until this is built, what a full
disk does is in the guide ("When the disk fills up"), and no command shortens
the log. It is built sooner when a site comes near a million saves a day.

It is not the write that costs (0.1% of a request). It is a second place
for the same fact.

TigerBeetle has such a log because its state on disk is updated rarely and
its replicas agree on the log. We have one server, and SQLite has a log of
its own that does the recovery.

Nothing promised to users is in it. The tool that reads it is in no guide.
A database could never be relied on to be made again from it: it may be
off, it loses its end in a power cut, it stops at every migration.

## Where each of its jobs goes

- **Workers asked for**: rows (`workers-places-and-lost-work.md`).
- **A worker's answer**: memory, until the action it leads to commits,
  which is nearly always the same tick. When that action does not commit,
  the answer is written to the worker's row, so that it is there after the
  deployment that repairs the action. Only a failure pays for it.
- **The last save's time**: a bound in the server's own row, a time no
  save may pass. A save that would pass it moves it ahead in its own
  transaction; every other save leaves it alone. A start goes on from the
  later of the clock and the bound. It is in the backup, which the log is
  not.
- **The order of commits, which the fuzzers read**: a hook that only the
  tests set. TigerBeetle's simulator has the same, apart from its log.
- **What failed**: the failure record, as today. It names the request's
  reference, and no longer an entry of the log.

## Another database than SQLite

The owner, 2026-12-27: do not lean on SQLite too much, since an adapter
will let an application use another database; perhaps the framework's own
facts go into a SQLite of its own, apart from the application's.

The rule: **a fact that must be true together with a save is in the
application's database, in that save's transaction. Everything else the
framework keeps is its own, in a file of its own.**

- Together with a save: a worker asked for, a session revoked, the bound
  of time. An order in one database and the asking for its payment in
  another is what the log is today: a crash between the two keeps one.
- Its own: the failure record, which is apart already.

So an adapter owes a transaction that takes the application's writes and a
few small tables of ours, in plain SQL and no feature of SQLite's. The
rescue copy, `backup`, the lock on a file and the floor of free space are
the SQLite adapter's; another database answers those its own way.

## The other way round, which was not taken

An older idea (March 2026) was to make the log the truth and the database
something worked out from it: a server with no disk of its own, its log kept
elsewhere, the state made again by playing it, and a copy of a site made by
branching the log at any point. The plans of May 2026 built on it: a log of
every request, run again through the handlers after a crash.

Not taken, for these reasons:

- **The log that exists holds what was written, not what was asked**, so it
  cannot be played through the handlers. Two rounds of advisers chose the
  database as the one durable thing, above.
- **A handler's answer is the same again only under the same code.** Each
  deployment would need the old program kept, or a snapshot at each.
- **SQLite already recovers from a crash by itself**, and copies a running
  database.

What it was wanted for came another way: a failed request is run again from the
failure record (`replay`), and a site is copied with `backup`.

## What is lost, and accepted

- A server killed between a worker's answer and its action's commit: the
  worker ends with "no answer", where today the answer is kept. The longer
  moment before it, the card charged and the answer still on its way, ends
  so already, and the application must handle it. Keeping every answer was
  measured at 24% to 30% of worker cycles.
- There is no list of every write. It had new values only, no user and no
  request, and could not undo anything. For spoiled rows there are the
  backups.
- A sign that a database was replaced by an older copy of itself.

## Who changed what

This log could not have been the answer: no user, no old values, not in
the backup, and it can be missing without a word. An audit trail is rows,
written in the same transaction as the change, which a handler can read
and not alter, for the tables a developer names, kept as long as they say.
It costs about a row for each such save. It is a design of its own and is
on the list; the log is not kept for it.

## Order

The lock is on the log today, and the log may be the only trace of saves
when a database is destroyed. So backup, restore and the rescue came first
(`../internal/decision-database.md`).

- [x] 1. The lock on the database, the rescue copy, `backup`, `restore`.
- [ ] 2. Measured on a rented machine: saves a second and the slowest 1%
  with and without the log; one save on a quiet site with the bound at 1
  and at 10 seconds. If a quiet save is slower by more than the noise, the
  bound is moved from the tick and not by the save.
- [ ] 3. The time bound and the tests' hook, beside the log and held
  equal to it.
- [ ] 4. Workers as rows, with the rule for the answer above.
- [ ] 5. The failure record without the log's numbers.
- [ ] 6. The log, its tool, its tests and its recovery deleted in one
  change, with a recovery fuzzer on SQLite alone: deaths at each step of
  ask, answer and commit, a lost end, a restored copy. No worker twice,
  none lost without "no answer". There are no outside users: an old log
  is left where it is, and the start says once that it is not read.

Until then nothing new is built on the log.
