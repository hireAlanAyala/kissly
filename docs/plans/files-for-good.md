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

The design, with three features written out: `files-for-good-design.md`.

- [x] **1. A saved name is saved again only from a row the action read.** Today a
  visitor can save the address of another person's public photo as their own.
  Nothing is lost by it yet, as nothing can be deleted; with step 3 the other
  person's photo would be.
- [x] **2. `ctx.packs`**, in the handle alone: what the server knows of a pack
  that came with this call, `{ name, size, kind, public }`, by its field. No
  lists: several are numbered fields (`photo_0`), 8 in a call at most. A pile
  of things (an album) is a call for each.
- [x] **3. `pack.delete(name, {})`**, in the handle alone, with the save or not at
  all; the days the bytes are kept, said by the site's owner at the start. And
  what only a worker was given ends with the worker.
- [ ] **4. `tiger-web pack verify`**, and what `restore` says of files that are gone.
- [x] **5. How much may be added.** The hour's limits (256 MiB a visitor, 1 GiB a
  site) can be set by the site's owner. Today ten guests of a wedding fill the
  site's hour, and one stranger with new cookies can take it from everybody:
  people who are signed in get a share of their own that strangers cannot use up.
- [ ] **6. Recipes:** replacing a file, forgetting a person.
- [ ] **7. Files over 16 MiB**, video first. Only when an application asks for it.

## Attacked before it landed

An agent that had not built it ran it as a real site (2026-12-28). In its two
kill tests, with a failing store, no saved row lost its file. It found three
faults, all mended with a test each: strangers could stop signed-in people from
adding files for an hour; and a restored database erased files that the site, or
the database it replaced, still named.

- [ ] **For the owner: `restore --as=site` or `--as=trial`, always given.** A
  trial that still has the site's bucket after 7 days can erase the site's files
  (`files-for-good-design.md`, "A database that was put back"). Before someone
  else runs Kissly.

## When

Step 1 now. Steps 2, 3 and 5 before experiment 2, whose application is about
photos that people send. Step 4 before the owner's own application is on a real
server (experiment 4). Step 7 waits.

Not planned: folders, renaming, a file changed in place, a search of files.
A name in a row does all of it. Moving a site from one bucket to another is a
copy with the provider's own tools, as names do not hold the bucket's.
