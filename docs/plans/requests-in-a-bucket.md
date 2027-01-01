# Plan: every request kept in a bucket, with copies of the database

**State, 2027-01-01: the owner's idea, saved and put far ahead in the roadmap. Nothing is
built, and nothing waits for it.** Keeping requests at all comes first, and is off until the
developer turns it on.

Asked: move the inputs to a bucket so that the live server stays clean, and when one is
needed download the copy of the database from before it, with the inputs since.

It fits the plan to keep requests (`recent-requests.md`): each hour's file is finished and never changed, so it can be sent
and then deleted on the server, and the server has a client for a bucket already
(`src/dte/pack_cloud.zig`). Recommended, for when it is built:

- **The moment before a request is the copy, then what was saved since.** The saves are
  SQL in the log, in order. Applied to the copy they give the database of that moment
  without running any handler, so a deployment in between does not matter. Then the one
  request is run, by the code that answered it or by today's.
- **Running all the inputs again is a check, and not how a database is got back.** It
  needs the code of each moment, and begins from the oldest copy, not the newest.
- **The log of writes cannot go before this is settled** (`one-durable-thing.md` means to
  remove it): it is half of it.
- [ ] How often a copy is made, against how long the saves since take to apply.
- [ ] A file goes from the server only once the bucket says it holds it; a bucket that
  does not answer fills no disk.
- [ ] The files are encrypted before they are sent, and the bucket deletes them by the
  same time limit.
- [ ] A copy of the database and the saves since are also a backup for a server that is
  lost: one design for both.

## Open: a person's data (owner, the same day)

- [ ] If a user asks for their data to be deleted, what can we do? It is in the database,
  its copies, the saves since and the requests.
- [ ] What when an industry requires that data is private, as medicine and government do?

Being thought about by an adviser. What it says that is costly to change later is decided
before the format of these files is.
