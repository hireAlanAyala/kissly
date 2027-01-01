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

## A person's data (owner, the same day; thought through by an adviser)

Not legal advice: whoever falls under such a law needs their own counsel.

**If a user asks for their data to be deleted**, the developer deletes it in the database
with an ordinary action. Every other place ends by time, in whole files: copies of the
database, the saves since, the requests, the failure record. With 30 days at most the
developer can say: gone from the site now, and from every copy within 30 days. A laptop,
a mail already sent and a name in somebody else's notes are beyond any software.

**If an industry requires that data is private**, requests are not kept, or are encrypted
before they are sent, with a key the bucket never has. What the law wants kept for years
is rows in the database and never these files.

**What makes most of it never arise**: nothing is ever rebuilt from the requests, and they
are never old. A key for each person, destroyed when they ask, was turned down: the server
cannot know whose data a record holds, and a field may name two people.

Costly to change later, so held to from the first version of these files:

- Each file stands alone. No file needs another to be read, or the oldest cannot go.
- Its header has room for a key's number, for the time it covers and for its version.
- Who did what and when is apart from what they typed: the two are kept for different times.
- The copies of the database and the requests have different keys: losing one loses a
  backup, and destroying the other is how requests end.
- A restored copy brings back whoever was deleted after it was made. With the saves since
  applied they are gone again; `restore` says which span of time it does not have.

Still open:

- [ ] `OWNER:` is 30 days a rule with no exception, for all that is not the database?
- [ ] `OWNER:` is Kissly for medicine and government in its first years? If so, a line for
  who looked at what is ours to build, since a read writes nothing.
