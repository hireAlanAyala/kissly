# Files kept for good

The owner, 2026-12-28: "storage of files is as important as a db for most
modern apps"; `pack` and `unpack` are to manage files that are permanent.

**The split.** The bytes are kept by a bucket the site's owner chooses: storing
them for years is a trade of its own. Kissly owns what ties a file to a row, as
that is where applications go wrong: files no row names, a private address that
leaks, a row whose file is gone, a file that outlives the person it is about.

It holds already (`pack.md`): a file is kept for good from the moment an action
saves its name; an upload that nobody saved is cleaned up; a name means the same
bytes for ever; private or public is always said.

**One idea** (the owner's worry was that `pack` becomes two): a pack is a large
thing that travels beside a call and not through it, and **a row decides whether
it stays**. A row keeps it; a worker only holds it until it is done; anything
else is thrown away.

**Keep by default** (owner): "if teams can afford it they should delete as little
as possible"; old data is worth its storage, to derive from and to debug with.
The guide advises a row of its own for the old name before a deletion, and
`check` offers both when a file is left with no row.

## What is built, in order

The choices and what was turned down: `../internal/decision-pack.md`.

- [x] **1. A saved name is saved again only from a row the action read.** Today a
  visitor can save the address of another person's public photo as their own.
  Nothing is lost by it yet, as nothing can be deleted; with step 3 the other
  person's photo would be.
- [x] **2. `ctx.packs`**, in the handle alone: what the server knows of a pack
  that came with this call, `{ name, size, kind, public }`, by its field. No
  lists: several are numbered fields (`photo_0`), 8 in a call at most. A pile
  of things (an album) is a call for each.
- [x] **3. `packDelete(name, {})`**, in the handle alone, with the save or not at
  all; the days the bytes are kept, said by the site's owner at the start. And
  what only a worker was given ends with the worker.
- [ ] **4. `kissly pack verify`**, and what `restore` says of files that are gone.
  It reads a copy of the database (every text cell), what waiting workers were
  given, and the bucket's list. It reports rows whose file is gone or deleted,
  files that are kept and no row names, files no saved name has, and the totals.
  It only reports, and cannot see inside a blob. Files whose rows were deleted
  before there was `packDelete` show up here and nowhere else; whether the operator
  gets a command to erase them is the owner's to say.
- [x] **5. How much may be added.** The hour's limits (256 MiB a visitor, 1 GiB a
  site) can be set by the site's owner. Today ten guests of a wedding fill the
  site's hour, and one stranger with new cookies can take it from everybody:
  people who are signed in get a share of their own that strangers cannot use up.
- [ ] **6. Recipes:** replacing a file, forgetting a person.
  For the second, as designed: the action writes the person's id in a table
  `forgotten` and ends their sessions; a cron deletes eight of their files a
  minute until none is left. The table is kept, since a restored backup brings the
  person back: its rows are copied from the replaced database, and the cron
  forgets them again. For the first: the old file gets a row of its own, unless
  somebody asked for it to go.
- [ ] **7. Files over 16 MiB**, video first. Only when an application asks for it.

## Attacked before it landed

An agent that had not built it ran it as a real site (2026-12-28). In its two
kill tests, with a failing store, no saved row lost its file. It found three
faults, all mended with a test each: strangers could stop signed-in people from
adding files for an hour; and a restored database erased files that the site, or
the database it replaced, still named.

- [x] **`restore --as=site` or `--as=trial`, always given** (owner,
  2026-12-29). A trial never erases a file older than its restore; the site
  erases on its days from the first start, and keeps only the files of its
  unfinished workers the owner's days. The 7 days are gone
  (`../internal/decision-pack.md`, "A database that was put back"). The word
  changes what is erased and nothing else: whether a trial runs its crons and
  workers is a question of its own, not asked yet.
  An attack on it (2026-12-29) was mended the same day: the restore's time
  is never before a name the copy holds, a trial's deletions are never
  erased by the site it is put back as, the word counts only with its own
  restore, two restores never meet, and every command a text gives works.
- [ ] **A start that notices it runs on a copy.** A backup put in place
  with `cp`, not `restore`, is taken for the site and erases the site's
  files (owner, 2026-12-29: no detection now; the guide says that only
  `restore` makes a copy safe). The attacker's steps: `kissly backup`; the
  site saves one more file; `mkdir h; cp backup.db h/site.db`; start `h`
  on the same store 3 hours later with 30 days. Its log: "1 file(s)
  deleted that were added 3 hours ago and that nobody saved", and the
  site's page is broken. With 0 days, what the copy deletes goes too. A
  way in: a file `kissly backup` made still has the table
  `framework_unfinished`, which only `restore` takes out.
- [ ] **A delete that the store answers "not there" to.** One start with
  the wrong store (`--pack`) marks every due file as erased, and with the
  right store again their bytes stay for good. The attacker's steps:
  delete a file; start once with another folder as the store, days 0; log:
  "1 file(s) erased", state 2; start with the right store: the bytes are
  there at any age. Not small: S3 answers a delete of a missing file as
  done (204), so telling them apart is one more call for each file, and
  a file that is truly gone would then be asked for at every round.

## When

Step 1 now. Steps 2, 3 and 5 before experiment 2, whose application is about
photos that people send. Step 4 before the owner's own application is on a real
server (experiment 4). Step 7 waits.

Not planned: folders, renaming, a file changed in place, a search of files.
A name in a row does all of it. Moving a site from one bucket to another is a
copy with the provider's own tools, as names do not hold the bucket's.
