# Files kept for years: what Kissly needs

2026-12-28. Reviewed by both advisers; the words `ctx.packs` and `pack.delete` (now `packDelete`)
seen by the owner. Not built. What is decided and in which order:
`files-for-good.md`. Worked out from profile images (A),
private documents (B) and a large payload used once (C), against
the files as they were built (#179).

## The recommendation

1. **The claim rule is mended first, alone** (its own section below): a name
   already saved is saved again only from a row the handle read.
2. **`ctx.packs.<field>`, in a handle**: `{ name, size, kind, public }` for each
   field of the action's data that is a real file sent with this call.
3. **`pack.delete(name, {})`, in a handle**: the file stops being shown with
   the commit, and its bytes are erased later.
4. **`--pack-delete-days=<N>`**, said at every start of a site that deletes:
   how long the bytes stay. Advised: at least the age of the oldest backup.
5. **`kissly pack verify`**: rows, saved names and the bucket compared. It
   only reports.
6. **`check` fails** when a row names a deleted file, or a kept file is named by
   no row.
7. **A rule, no word: a row keeps a file; a worker's data holds it only until
   that worker has ended** (C, below).

`pack`, `unpack` and `page.pack` do not change.

**`pack` is one idea**: a large thing that travels beside a call and not
through it, and a row decides whether it stays. Today that is not true (C), and
rule 7 makes it true.

| | page | handle | worker | render |
|---|---|---|---|---|
| may | `pack` | `ctx.packs`, write a name, `pack.delete` | `pack`, `unpack` | `page.pack` |

A route and a prefetch have none. `ctx.packs` in the handle alone is right: a
worker's names come from its handle, which is the application's own code.

`pack.delete` costs two small things: Go writes `PackDelete`, an exception,
and the build must refuse it outside a handle, as it does `worker`.

## What the present syntax could not do

Deleting anything: the row goes and the file stays. Replacing: the old file
stays, unlisted. Knowing a file: a regular expression by hand, which a forged
text passes, and a size that only the server can vouch for. Another person's
public photo can be saved as one's own (the mend). A file used once by a worker
is kept for good (C).

## A. Profile images

```ts
// [prefetch] .set_photo
  return { user: db.query("SELECT photo, small FROM users WHERE id = ?1", [ctx.user]) };
// [handle] .set_photo
  const { user } = ctx.prefetched;
  const photo = ctx.packs.photo;
  if (!photo || !photo.public || !["jpg", "png", "webp"].includes(photo.kind)) return "not_a_photo";
  if (user.photo === photo.name) return "ok";              // the same call, twice
  db.execute("UPDATE users SET photo = ?2, small = NULL WHERE id = ?1", [ctx.user, photo.name]).expectRows(1);
  if (user.photo) pack.delete(user.photo, {});
  if (user.small) pack.delete(user.small, {});
  worker.shrink_photo(ctx.user, { photo: photo.name });
// [handle] .photo_ready
  if (ctx.prefetched.user?.photo !== ctx.data.of) return "stale";   // replaced meanwhile
  db.execute("UPDATE users SET small = ?2 WHERE id = ?1", [ctx.id, ctx.packs.small.name]).expectRows(1);
// [handle] .delete_account
  db.execute("DELETE FROM users WHERE id = ?1", [ctx.user]).expectRows(1);
  if (user.photo) pack.delete(user.photo, {});
  if (user.small) pack.delete(user.small, {});
  return { status: "ok", session: { revoke: ctx.user } };
```

A stale small copy was never saved, so it goes after two hours. A worker never
deletes; its action does. Keeping the old photo in a row is the other choice.

## B. Documents

```sql
CREATE TABLE documents (id TEXT PRIMARY KEY, owner TEXT NOT NULL, name TEXT NOT NULL,
  kind TEXT NOT NULL, size INTEGER NOT NULL, file TEXT NOT NULL UNIQUE) STRICT;
CREATE TABLE shares (document TEXT NOT NULL, person TEXT NOT NULL, PRIMARY KEY (document, person)) STRICT;
CREATE TABLE versions (document TEXT NOT NULL, file TEXT NOT NULL UNIQUE, size INTEGER NOT NULL) STRICT;
CREATE TABLE forgotten (person TEXT PRIMARY KEY, done INTEGER NOT NULL) STRICT;
```

```ts
// page: await action.add_document(genId(), { file: pack(f, { public: false }), name: f.name });
// [handle] .add_document    (prefetch: `before`, and `used`: sum(size), count(*) of the owner's)
  const file = ctx.packs.file;
  if (!file || file.public) return "not_a_file";
  const name = clean(ctx.data.name);                       // yours: 120 characters, no control characters
  if (ctx.prefetched.before) return "ok";
  if (used.files >= 1000 || used.bytes + file.size > 1024 ** 3) return "over_limit";
  db.execute("INSERT INTO documents (id, owner, name, kind, size, file) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
    [ctx.id, ctx.user, name, file.kind, file.size, file.name]).expectRows(1);
// [handle] .replace_document     (kept: the old file gets a row of its own)
  db.execute("INSERT INTO versions (document, file, size) VALUES (?1, ?2, ?3)", [ctx.id, doc.file, doc.size]).expectRows(1);
  db.execute("UPDATE documents SET file = ?2, kind = ?3, size = ?4 WHERE id = ?1", [ctx.id, file.name, file.kind, file.size]).expectRows(1);
// [handle] .delete_document
  db.execute("DELETE FROM shares WHERE document = ?1", [ctx.id]).expectRows("any");
  db.execute("DELETE FROM documents WHERE id = ?1", [ctx.id]).expectRows(1);
  pack.delete(doc.file, {});
// [render] .get_document    (handle: the owner, or a row of `shares`)
  page.pack(doc.file, { download: doc.name });
// [handle] .forget_me
  db.execute("INSERT OR IGNORE INTO forgotten (person, done) VALUES (?1, 0)", [ctx.user]).expectRows("any");
  return { status: "ok", session: { revoke: ctx.user } };
// [cron] .forget_step, every 1m    (prefetch: 8 documents of people with done = 0)
  for (const doc of ctx.prefetched.due) { /* the three lines of delete_document */ }
  // none left: delete their shares and their row of `users`, set done = 1
```

`delete_document` and the cron also delete a document's `versions` and their
files; the handler holds them to 15, as a handle deletes at most 16 files.

**Keep by default.** The guide recommends moving an old name to a row of its
own over deleting it, and deleting when a person asks for it. With neither
line, `check` fails the test: "`$old` is kept and no row names it. After step
4, `replace_document`; last held by `documents.file`, row `$doc`. Name it in a
row, or `pack.delete` it."

- The original name is a visitor's text: bounded by the handler, escaped by
  the page. The limit is true: the size is the server's, and one mutation runs
  at a time.
- `forgotten` holds ids only and is kept. After a restore the operator copies
  its rows out of the replaced database (`site.db.replaced-<time>/`, which
  `restore` keeps) into the restored one, and the cron forgets them again.

## C. A payload used once

```ts
// [handle] .import_sheet
  const sheet = ctx.packs.sheet;
  if (!sheet || sheet.public || sheet.kind !== "csv") return "not_a_sheet";
  if (ctx.prefetched.before) return "ok";
  db.execute("INSERT INTO imports (id, owner, status) VALUES (?1, ?2, 'reading')", [ctx.id, ctx.user]).expectRows(1);
  worker.import_rows(ctx.id, { sheet: sheet.name });
```

**Today, from the code.** `claim` searches `done.dispatches` as it does
`done.writes`, so the name is put in `framework_packs` and kept for good. No
row names it, so `pack.delete` can never reach it, and `check`'s new fact would
fail every such test. What a worker packs and nobody saves is right already: it
is not claimed, and goes after two hours.

**The rule.** A name in a write is kept, as today. A name that stands only in a
worker's data is held: a row in a table of holds, with the dispatch's entry of
the log, written in the handle's transaction. The commit that ends the dispatch
(its action, its `failed` action, or `no_answer`; a worker runs once) takes its
holds away, after that commit's own claims. A file then neither kept nor held
goes to the names to erase, due at once.

- **Cost:** an insert for each name dispatched and a delete at the worker's
  end, in transactions that write already. Expiry asks the holds too.
- **The worker's action** saves the name in a row: kept. It dispatches the
  next worker with it: held again.
- **A worker that timed out and still reads:** its `unpack` is told there is
  no such file.
- **The same call again, after the worker ended:** refused whole; the person
  adds the file again. An action that may arrive twice reads its row first.
- **A restart** takes away a hold whose dispatch the log no longer has; **a
  restore** takes all away, as it runs no unfinished worker. Their bytes stay
  the owner's days after a restore as the site, and for good in a trial ("A
  database that was put back", below).
- **`check`:** a held file is not "kept", so C passes.

An import worth looking at later is named in its row, and is kept. The claim
rule being built does not change; later a held name counts as claimed in it.

## The claim rule, built first

**The fault.** `claim_one` (`server_packs.zig`) lets any request write a
claimed public name, and a claimed private one in its first hour. A visitor
saves the address of another person's public photo as their own, replaces it,
and the other's file is deleted.

**The rule.** A name some save has already named may be written by a request
only when a row this handle was given holds it: public or private, at any age.

**The change.** `claim` goes through the names twice, as one handle may name a
new file twice (`add_photo`: a row and a worker's data). First each name is
judged against what was there before: not claimed, it is allowed within
`claim_ms`, else `pack_expired`; claimed, a worker's end and a cron are allowed
and a request needs `packs.rows_hold(object)`, else `pack_not_read`. Then
`storage.pack_claim` for each that was not claimed.

`pack_private` becomes `pack_not_read` and keeps its number in the record; its
words no longer say "private". The check of `object.kind` goes.

**Tests** (`sim_sidecar_packs.zig`, the model of `packs_fuzz.zig`): a claimed
public name written by another visitor's request that read no row with it is
refused whole, at 10 minutes and at two days; with the row read it is saved; a
claimed private name in its first hour, no row read, is refused; a new name in
a row and in a worker's data of one handle is saved once; a worker's end and a
cron are as before.

**For applications.** `examples/files/src/add_contract.ts` writes its name
with `INSERT OR IGNORE` and reads nothing, so its second arrival is refused: it
reads its row first. A handle in Zig is sent no rows and can save no claimed
name again: the known gap, now for public files too.

## Settled

**`ctx.packs`.** The server searches what the action was sent for real names
(built: 31 ns without one) and puts those of this call in the CALL. The SDK
gives each top-level field of `ctx.data` whose whole value is one of them, in
the data's order.

- **Fields only, no lists.** Several files are numbered fields of one call:

  ```js
  await action.add_photos(albumId, { title, ...Object.fromEntries(
    files.map((f, i) => ["photo_" + i, pack(f, { public: true })])) });
  ```
  ```ts
  for (const photo of Object.values(ctx.packs)) { /* one row each */ }
  ```
  This works today. The engine's `pack` is a value that writes itself wherever
  it stands in the data (`toJSON`, `packages/client/src/pack.js`). The build
  (`pack_check`, `client_build.zig`) reads every `pack(...)` of a page's code,
  wherever it stands, for `public` alone; that is also how it knows the project
  packs. It does not read where the value ends up, and cannot: data is built in
  variables. So the build stays as it is, and **the engine refuses the nested
  one at the call**: `packsTake` takes the packs that are fields of the data
  first, and any other met while writing throws, naming the numbered form. A
  worker's `action.x(id, data)` throws the same.
- **Order.** The fields' order in the body. JavaScript moves a field named by
  a whole number first, so the fields are `photo_0`, not `0`. Go and Rust get
  an ordered map.
- **At most 8 in a call** (4 today, from `visitor_calls_max`: the uploads of
  one visitor that the store is asked about at once). Each file costs 125
  bytes of the 4 KiB body and a row of the 21 writes, and one failed upload
  sends the whole call again. At 8: 1 KiB, 13 writes left, at most 128 MiB, so
  a second try fits a visitor's 256 MiB an hour. At 12 a second try of
  full-size files is refused; at 16 one call is the hour. The engine sends 4
  at a time.
- **A worker's action** has the files its worker packed; prefetch, route and
  render have none. A forged text and no field are both absent.

**Deleting.** At the commit, in the handle's transaction:

- The text must be a real name, and a row the handle read must hold it, for
  every kind of action. `pack.delete(ctx.data.photo, {})` is refused whole.
- A name the same handle also writes is refused whole.
- At most 16 in a handle, fewer than `writes_max` (21).
- The name moves from `framework_packs` to a table of names to erase, with the
  time, and the log's entry records it, as it does a revoke.
- **Shown no more:** `page.pack` and a public name's redirect answer only for a
  name in `framework_packs`, one read by key, to be measured. Addresses given
  out live on, 5 minutes private and 7 days public, and the guide says so.
- **Erasing:** every 10 minutes the server syncs the database (the full sync
  `storage.zig` has), then erases what was due before the sync, one call a
  tick, each safe to repeat. The table grows on disk; bounded are the
  deletions in a handle and the one erasure in flight.
- **Twice:** nothing more happens. **Saved again:** refused whole. **Still in
  another row:** not known at the commit; `check` and `pack verify` find the
  row, and `page.pack` for it answers the failure page (`pack_not_shown`).

**Backups.** With `--pack-delete-days` at the oldest backup's age, a restore
finds every file its rows name. Without the flag the start refuses. A page may
honestly say "no longer shown; erased within N days", and "deleted" only with
`0`. No command puts a file back. `restore` names the rows whose files are gone.
After a restore as the site the promise is the same; a trial erases no file
older than its restore ("A database that was put back").

## A database that was put back

Found by an attack on the built feature, 2026-12-28. Two faults, one cause.

- **The files of unfinished workers.** A copy has holds whose dispatches its
  new log never had. The start let them go, and the eraser took their bytes
  seconds later, at any `--pack-delete-days`. The worker may have saved the
  name in a row after the copy was made: put the replaced database back, and
  its row names a file that is gone. And `restore` says to look at what each
  worker was for.
- **A trial on the site's bucket.** A copy started with the site's own start
  line deletes a file, or its cron does, and the eraser takes the bytes out
  of the bucket the site shows them from.

**The cause.** A copy does not know whether it is alone. The site it was made
of may run still; the database it replaced is kept, to be put back. Either may
name a file that the copy has decided to erase. The expiry of unsaved uploads
knew this already: a restore forgets the hours, so a copy ends only uploads it
let in itself. The eraser had no such rule.

**The rule** (owner, 2026-12-29; built). Only the operator knows which it
is, so `restore` requires one of two words, with no default, and refuses
without one, saying what each means:

```
kissly restore --as=site  --data=/var/lib/shop     /mnt/backups/shop.db
kissly restore --as=trial --data=/var/lib/shop-try /mnt/backups/shop.db
```

`restore` writes the word and the time into the copy
(`framework_pack_restored`, one row). The time is the later of the
machine's clock and the newest time in a name the copy holds (kept,
deleted, held), so no file the copy names is newer than its restore,
whatever the clock says. Of a file whose name is not newer than that time,
the eraser (`server_packs_erase.zig`, `waits`):

- **as a trial**, erases none, for as long as the trial lives;
- **as the site**, erases what was deleted on the owner's days, from the
  first start, as before the restore. What only a worker was given, and no
  row named, waits the owner's days from when it was let go (the first
  start, for the workers that had not finished). With no days (an
  application that deletes none), it is kept.

A file added after the restore is the copy's alone and is erased as always.

A copy that was a trial (or has no word) and is put back as the site: what
left on it, of the files from before it was a trial, is never erased. The
rows stay, so the names are never saved again, and their time is one that
no round reaches (`storage_packs.never_ms`). `restore` says that the backup
is a trial's, and how many files that is.

What it weighs:

- **No file of the site's lost to a trial**, at any days, `0` too, however
  long the trial runs.
- **The days are a promise to people**, and for the site they hold from
  its first start: no wait that the owner did not state.
- **One word, little machinery.** One row, one read each round, a
  comparison with the time in the file's name. Nothing is written while a
  file waits.
- **The word goes where the database goes.** It is in the database and
  nowhere else: through every start and every update of the program, into
  every copy and backup, so a backup of a trial is a trial's. The next
  restore writes its own, since only the operator knows what the new copy
  is.
- **Crash safety.** The row is written into the copy before it has any
  name a start reads. What a copy that waits is, it says itself: a start
  reads the word there, and the note's word counts only while there is no
  copy. The command that ends a stopped restore with the copy's word
  writes nothing. With the other word, or for a copy with none, it makes
  the copy again of itself, tells it, and puts it in the first one's place
  in one rename. So every command a text gives works, and the word typed
  is the word the database has. Two restores into one folder never meet:
  each holds the folder's lock from its first step to its last.
- **The word counts only with the restore that wrote it.** Its time
  stands beside it. A restore by a version that did not ask writes its own
  time and leaves the old word, which then is no word.
- **A database that was put back before the word** has the time and no
  word. It is taken for a trial: no file is lost, the owner's days do not
  hold for the old files, and every start says so, with the way to say
  which it is (a backup, and a restore of it with the word).

**Where the proposal was wrong, and what was built in its place.**

- *"Only the files of its unfinished workers wait, the owner's days."* An
  application that deletes no file has no days, and its start would have
  erased them at once, which is the first fault again. Built: with no
  days, they are kept. They are few (the workers under way when the backup
  was made), and `pack verify` will list them.
- *"Both of the first two gaps go."* The first goes. The second narrows: a
  name that the site gives out after the trial's restore, and that somebody
  saves on the trial, is newer than the restore, and the trial may erase
  it. Names from before the restore are safe.
- The files of the site's unfinished workers are told from others by their
  names' time, not by the worker: so a file from before the restore that a
  new worker of the site is given, and no row names, waits the days too.
  It keeps more, and needs no new row.

**The word does not stop a trial from acting.** It decides what is erased
and nothing else. No worker that had not finished in the copy is run,
whatever the word. A trial's crons are due at its first start, as at any
start, and its actions start their workers: with the site's keys in its
environment it charges cards and sends mail. The guide says to give it
none. Whether a trial should run them is the owner's, not asked yet.

**Turned down.**

- *A wait of 7 days after every restore, with no word* (built first,
  2026-12-28, and taken out). A trial that still ran on the site's bucket
  after the week erased the site's files; and a site kept deleted files a
  week past its owner's days.
- *The owner's days for the workers' files, and nothing else.* It mends
  the first fault where the days are large, and neither where they are `0`
  or where nothing is deleted.
- *Tell a trial from the site by where it was restored* (an empty folder is a
  trial). A site brought back on a new machine after its disk died is restored
  into an empty folder too, and it is the case backups are for.
- *A mark in the bucket of who owns it.* The bucket of a site that died and
  the bucket of a site that runs look the same to a copy, unless the site
  writes there every few minutes that it lives: a new kind of call, and a site
  stopped for an evening would lose its bucket to its trial.
- *Refuse the start.* It cannot know which case it is either.
- *A default*, or a word that an error's command chooses. Where an error
  names the command and nothing says what the database is, it is written
  with `--as=<site|trial>` and what each word is for beside it. A shell
  refuses that when it is pasted as it is, and so does the command: a
  text that named one of the two would choose for the operator. A test
  reads every text for it (`error_texts_test.zig`).

**Not covered** (an attack on the built rule, 2026-12-29, found most of
these; what it found and was mended is above).

- **A copy made or placed by hand** (`cp backup.db folder/site.db`, a copy
  of the data's folder). It has no row of a restore, so it is taken for
  the site. It still has the hours of the site's uploads, so with the
  site's bucket it erases what the site added in those hours and the copy
  never saved, and whatever is deleted on the copy. No start notices.
  `kissly restore` is the only way to make a copy that is safe to start;
  the guide says so. A start that notices is an open box in
  `files-for-good.md`.
- A site's backup that is put back as the site by mistake (the wrong
  one), and then undone: files that it had as deleted, with their days
  over, are erased at its first start, and the database that is put back
  after it may name them. The 7 days covered this; the word says "this is
  the site", and is taken at it. (A trial's backup is told apart, above.)
- A name that the site gave out after the trial's backup, and that
  somebody saves on the trial (above): the trial may delete and erase it.
  Both have the same key for names. It needs a request made by hand, or
  one address that leads to both.
- **The site put back as a trial by mistake** keeps every file of before
  that is deleted on it, and what is deleted until the word is set right
  is never erased. Every start warns of it; nothing else does.
- **Files added after the backup, on a site that is put back**: one that
  was added and deleted in between is in no row, and its bytes stay for
  good. So do uploads of before the restore that nobody saved (a restore
  forgets the hours). A file deleted after the backup is shown again.
- **A file deleted while the clock was far ahead** has that time as its
  deletion's, and is erased the owner's days after it, not after the day
  it was really deleted.
- **One start with another store** than the site's (the wrong `--pack`):
  the store answers a delete of a file it does not have as done, the row
  says "erased", and the bytes in the right store stay for good. Open box
  in `files-for-good.md`.
- A file that is added while the clock is behind the restore's time is
  taken for one of before: a trial keeps it.
- What the trial adds to the site's bucket stays there when the trial ends.
- A version from before the word, started on a trial of this one, knows
  nothing of the word: it erases after its 7 days. And one that restores a
  backup of this version leaves no word, which is taken for a trial (the
  word's time, above). Going back a version is not a thing a site does.
- A machine whose clock is behind at the restore and stays behind: what
  it adds is "of before" for as long, and a trial keeps it.

**`pack verify`** reads a copy of the database (every text cell), the log's
waiting worker data and the bucket's list. It reports rows whose file is gone
or deleted, kept files no row names, files no saved name has, and the totals
kept, held and waiting. It cannot see inside a blob.

**Files whose rows were deleted before `pack.delete`** stay kept, and no
action can reach them. `pack verify` lists them; the operator erases them by
hand.

**16 MiB** matters only for B: scans of 20 to 100 MB, and no `pptx`.

**Audit.** `audit.txt` gets a line for each action: `files set_photo takes
photo, deletes tested by ...`, or `NOT TESTED`. Tests get no new word.

**Replay.** Failure records, `replay` and `--all` are untouched beyond the
protocol's number. `src/replay.zig` must apply deletions and holds; it makes no
claims today, a gap that is there now.

## Order

| Step | Size |
|---|---|
| 1. The claim rule | small |
| 2. `ctx.packs` | medium |
| 3. `pack.delete`: answer, commit, table, log, eraser, flag, audit, guide; the holds of C; then `check`'s two facts | large |
| 4. `pack verify`, and `restore`'s report | medium |
| 5. Recipes: replace, forget, the stale worker | small |

## For the owner

1. Go's `PackDelete`, and one name as function and object in `surface.json`.
2. 8 files in a call, or 12.
3. An upload limit above `unpack`'s 16 MiB, and more kinds.
4. An operator's command to erase the old files that nothing names, or by hand.
