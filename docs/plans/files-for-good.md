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

## What is missing, in order

- [ ] **1. A file can be deleted.** Today nothing deletes a named file, also
  when its row is deleted, and only the site's owner can, by hand, in the bucket.
  A person who asks to be forgotten leaves their documents behind. Built first.

  It has to hold:
  - The application says so, in the action that decides it. Deleting a row
    never deletes a file by itself: another row may name it, and a file deleted
    by mistake does not come back.
  - It goes with the commit. An action that fails deletes nothing; one that
    committed has its file gone in the end, also when the server dies or the
    bucket does not answer in between. So it is written with the rows and
    tried again until it is done.
  - A name still in a row the action read is refused, or said: to be settled,
    with what can really be known. Kissly does not know every column that
    holds a name.
  - After it, the file is not shown, also not by an address given out before.
    A public file may stay in a browser's or a proxy's cache: the guide says
    how long.
  - A test can say it, and `audit.txt` lists which actions delete files.

  The form is new syntax: one proposal goes to the owner before any code.

- [ ] **2. The rows and the files can be compared.** `tiger-web pack list` and
  `pack verify` were designed and are not built: which names have no file, which
  files no name, how much is stored. Only reads.

- [ ] **3. A backup that means both.** A backup holds the database. Files
  deleted after it are missing when it is restored. To settle: a deleted file
  stays in the bucket for as long as backups are kept (against being forgotten,
  so the time is said by the site's owner, with no default assumed), and
  `restore` runs the comparison of step 2 and says what is missing.

- [ ] **4. Files over 16 MiB**, video first. A worker that reads a file in
  pieces, an upload that goes on where it broke off, playing from the middle.
  Only when an application asks for it.

## When

Steps 1 and 2 before the owner's own application is on a real server
(experiment 4); step 3 with them if it stays small. Step 4 waits.

Not planned: folders, renaming, a file changed in place, a search of files.
A name in a row does all of it. Moving a site from one bucket to another is a
copy with the provider's own tools, as names do not hold the bucket's.
