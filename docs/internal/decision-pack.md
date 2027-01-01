# Decision: files, `pack` and `unpack`

Built 2026-12-27 to 2027-01-01. What a developer writes is in `../guide/files.md`; what is
still open is in `../plans/files-for-good.md` and `../plans/pack.md`. This page keeps the
choices, what was measured for them, and what was turned down.

**A pack is a large thing that travels beside a call and not through it, and a row decides
whether it stays.** A row keeps it, a worker holds it until it is done, and anything else is
thrown away after two hours. The bytes are kept by a bucket that the site's owner chooses.

## What was ruled, by the owner

| Ruling | When | Why |
|---|---|---|
| A real site keeps its files in a bucket. A folder is for `dev` and tests only | 26 December | Nearly every hard part that was measured belonged to a folder in production (below); with a bucket the bytes never pass the server |
| One flow for every store, in a contract of our own: permission, upload, "done", then the action | 26 December | The owner's picture: the browser sends to the store, the worker fetches from it, the server keeps the hot path |
| Who may see a file is always said, `public: true` or `false`. No default | 28 December | No hidden defaults. Private is recommended |
| Text that only looks like a file's name is text, and is saved as written | 26 December | Refusing it refused an ordinary comment, and could lose a worker's result after a card was charged |
| A saved name is saved again only from a row the handle was given | 28 December | Anyone who saw another person's address could save it as their own, and then delete it |
| `packDelete` in a handle only, and the days the bytes are kept are said at the start | 28 December; the name 1 January 2027 | A wrong deletion cannot be undone. A function of its own, since not every language can hang one function on another (`pack.delete`) |
| Keep by default: a row for the old name, and deletion when somebody asks | 28 December | "if teams can afford it they should delete as little as possible" |
| `restore --as=site` or `--as=trial`, always given | 29 December | Only the operator knows whether a copy is the site |

## How a name works

`/engine-pack/<p or v><time>-<random>-<size>-<mac>.<ext>`, one string, the same in a row
whichever store has the bytes. **The server makes it only when the store has said that the
file is there, with its size.** So "this upload finished" is checked by arithmetic, and an
unfinished upload has no name that could be saved.

- **The mac is under a random key in the site's own database**, not one worked out from
  `SECRET_KEY`. A changed `SECRET_KEY` would have turned fresh uploads into text, and their
  files would have been deleted.
- **The name is random, not made from the content.** A payslip's could be guessed from its
  template, and a file sent a second time could be answered "have it" and then be deleted.
- **The save keeps the file in its own transaction.** The server looks for names in what the
  handle wrote; 31 nanoseconds for a save that has none.
- Known and said in the guide: a name that the developer's code damages is stored as text,
  and its file goes after two hours; a name built into the SQL's text is not seen.

## Why our contract is as weak as the weakest store

It is not S3's protocol: a server of S3 of our own would be our reading of it, tested by our
reading of it. **Any call may be slow, and may end in "cannot tell", which is not "not
there".** The store in memory that the simulator uses does all of that by default, or it
would prove nothing about a bucket. What the trial on Cloudflare R2 found (26 December, about
5,200 calls, one place, one evening):

| Seen | So |
|---|---|
| With eight uploads at once to one name, nobody was told "saved" in two rounds, and the file was there | A failed upload may have saved the file. Only 200 and 412 are certain |
| A connection cut after the last byte: in 8 of 56 the store said "not there", and 1.5 s later it was | "Not there yet". The longest such delay is not known |
| The ten minutes of a permission stop only the beginning of an upload | The clean-up looks at an old hour more than once |
| A browser cannot read a refusal (403): it looks like a broken network | The page says "done" after any end, and the server finds out |
| Without signing it, a sender adds `Content-Encoding`: 16 KB became 16 MiB when read | `content-encoding: identity` is signed |
| HEAD gives no size for some files | It asks for `Accept-Encoding: identity` |
| A clock 16 minutes fast: every upload refused | The start compares clocks |
| A core dump of the test held the bucket's secret | The server switches its core dumps off |

**Zig's own client waits for ever** when a provider says nothing, and time limits on the
socket bound each wait and not their sum. So a thread shuts the socket when the call's time
is over. Looking up a name cannot be ended, only given up on.

Backblaze B2 is not offered: it was reported not to refuse a second upload to one name (read,
not tried). MinIO held the signed uploads and is a test store only, as its open version is no
longer kept up. AWS's own published examples of a signature are held; an AWS bucket was not
tried.

## The folder in production, which was not built

Kept for the day somebody needs it. It can be added and changes no application's code.
Measured on a rented machine (four cores), pages a second while eight files of 16 MiB arrive:

| | 1 Gbit/s in all | As fast as they can |
|---|---|---|
| The server takes them in, SHA-256 | -53% | -92% |
| The server takes them in, Aegis-128L | -17% | -72% |
| The same, at most 4 pieces of 64 KiB a tick | | -3% (slowest 1%: 2.3 ms) |
| Handed over to a second process with a core of its own | nothing | nothing |
| The same on two cores | -16% with Aegis, -44% with SHA-256 | -84% |

- The checksum does the harm, not the files: SHA-256 as the framework is compiled runs at
  450 MB/s, Aegis at 9,800.
- Handing a connection to another process and closing it after is fine for uploads and not for
  pictures (6,400 a second, since new connections are taken once a tick). Giving it back needs
  a place kept for it.
- Behind nginx an upload is never slow: it arrives at once, at full speed.
- Left open: one pass stalled for 14 to 15 ms with 32 uploads, and which call did it was not
  found.

## Turned down

- **The server refuses any text that looks like a name**: an ordinary comment could not be
  saved. **Only a whole value counts**: a name inside JSON or Markdown would lose its file.
  **The page says which values are files**: one more thing that every client and worker must
  carry.
- **A link signed while a page is drawn.** It puts a key into the handlers and an address that
  ends into a recorded page. `page.pack` gives the same privacy with neither.
- **Waits of 24 and 48 hours** before an unsaved upload goes: 48 GiB of strangers' files at
  1 GiB an hour. One hour to save and two to delete; the gap is what counts.
- **Never delete an unsaved file**: a stranger would fill the store.
- **A second port for files**: a page on one port may not write to another.
- **Lists of files in a call.** Several are numbered fields, `photo_0`, at most 8: at 12 a second
  try of full files passes a visitor's hour, and at 16 one call is the hour.
- **`info` on a stored file**, for now: `ctx.packs` says the name, size, kind and who may see it
  for a file that came with the call. It is built when an application needs it later than that.
- **Folders, renaming, a file changed in place, a search of files.** A name in a row does them.

## A database that was put back

A copy cannot know whether it is alone. The site it was made of may still run, or may be put
back, and either may name a file the copy has decided to erase. An attack on the built feature
did both. So `restore` asks for a word, writes it and the time into the copy, and:

- **a trial** erases no file older than its restore, however long it runs;
- **the site** erases on its days from the first start. What only an unfinished worker was given
  waits those days too; with no days, it is kept.

The word changes what is erased and nothing else. A trial's crons and workers run as any
start's do.

| Turned down | Why |
|---|---|
| A wait of 7 days after every restore, no word (built first, taken out) | After the week a trial erased the site's files, and a site kept deleted files past its promise |
| A trial is a copy put into an empty folder | So is a site brought back on a new machine |
| A mark in the bucket of who owns it | A dead site's bucket and a running one's look the same, unless it writes there every few minutes |
| A default, or an error's text that names one of the two | It would choose for the operator |

**What it does not cover.** A copy made with `cp` is taken for the site (open, in
`../plans/files-for-good.md`). The wrong backup put back as the site and undone: what it erased
at its first start is gone. What was added and deleted between the backup and the restore stays
in the store for good, in no row. A file deleted after the backup is shown again. What a trial
adds stays in the bucket.

## Not tried

Safari, phone networks, another region, many visitors at once, a provider silent for minutes,
AWS.
