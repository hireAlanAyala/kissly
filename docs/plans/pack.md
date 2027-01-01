# `pack` and `unpack`: files too large for a request

**Approved by the owner, 2026-12-26**: the five choices below, each as
recommended. Files are private unless `{ public: true }` (changed, below:
it is always said); a commit that
names an unfinished upload is refused whole; only uploads no commit named
are deleted, after two hours; one address; both stores in MVP 2.0, the
folder first and the cloud last (the last two changed: 4, 6 and 7 below).

**Changed by the owner, 2026-12-28: who may see a file is always said.**
There is no default, in a page, a worker or a test:

- In a page the build refuses `pack(file)` and `pack(file, {})`, and a
  value that it cannot read as one of the two words, until the call says
  `{ public: true }` or `{ public: false }`. It recommends private, unless
  anybody with the address may see the file.
- In a test the step says it too: `ann packs $photo jpg 48213 private`, or
  `public`. A line without it is refused.
- In a worker, the same ruling applied to its own `pack`, the same day:
  `pack(bytes, { type: "image/jpeg", public: false })`. Without `public`
  it is a type error, the build refuses it where the options are written
  in the call (`worker_pack_access_missing`), and the call throws before
  the server or the store is asked. A value that is worked out is allowed,
  as a worker may be told by its data. No worker's own code runs in
  `check`, so nothing there reaches the call.

The reason: no hidden defaults. A choice with consequences is said, and
the recommendation is documented. Where the text below has `pack(file, {})` in a page, this holds.

**Changed by the owner, later on 2026-12-26** (why:
`../internal/decision-pack.md`; where the design below says otherwise, this holds):

1. **The mac decides what is a file's name.** Text whose mac does not
   hold is text: stored as written, nothing refused, one log line under
   `dev`. An unfinished upload never has a mac, so it cannot be named.
   Refused is only a real name whose upload is over an hour old and that
   no commit named: the person is told to add the file again.
2. **Names are signed with a random key kept in the server's own table**,
   not one derived from `SECRET_KEY`. Without it a changed `SECRET_KEY`
   would turn fresh uploads into text and delete their files. Rule 1 does
   not ship without this.
3. **A private name works for an hour after its upload began, and after
   that only when the rows given to this handle already held it.** As
   first designed, anyone who saw another person's private name could put
   it in a file field of their own and be shown the file. The price: an
   old private address pasted into a comment is refused, and the page
   says why. Workers' ends and crons are exempt.

4. **One flow for every store, shaped by the cloud** (from the owner's
   picture: the browser sends to the store, the worker fetches from it,
   and the server keeps the hot path). Permission, upload, "done", then
   the action; the server makes the finished name at "done", after asking
   the store for the size. The folder is a local backend of that same
   flow, for development only (7). A worker is given a short-lived
   address and fetches from it, as a browser does. So there is no store
   process and no socket for workers (sections 1, 2, 4 and 6 below), only
   a small helper for the cloud's few calls, which holds nothing.
5. **The contract is ours and small, not S3's protocol**, and as weak as
   the weakest store: any call can be slow and can end in "cannot tell".
   The simulator's memory store does all of that by default.
6. **The order**, in place of section 10's: a real cloud account first
   (Cloudflare R2; AWS later), asking what MinIO has answered; the
   contract and the faulty memory store; one picture through a real
   bucket; the development folder; then workers, private files, expiry, the
   tools and the rest of the cloud. Why: `../internal/decision-pack.md`.

7. **A real site keeps its files in a bucket; the folder is for `dev` and
   tests only.** Why: nearly every hard part found by measuring belonged
   to a folder in production (a limit on upload work, a loop that stalls
   for 15 ms, a queue, slow senders, small servers), while with a bucket
   the bytes never pass the server. The folder stays for development, or
   nobody could try `pack` without a cloud account and the tests would
   need a network.
   - The same flow, the same rules and the same handlers' code. The
     contract test runs on both.
   - The folder promises no speed and no durability: no limit on upload
     work, no separate process, no handover, no backup, no `verify`.
   - A server not started by `dev` or a test refuses to start when its
     application uses `pack` and no bucket is set, and says what to set.
   - Someone who wants no cloud can probably run MinIO: it held the signed
     uploads (`../internal/decision-pack.md`), but was not tried as a whole store.
   - A folder for production can be added later and changes no
     application's code. `../internal/decision-pack.md` keeps what was learned.

**What the trial on Cloudflare R2 changed** (2026-12-26, `../internal/decision-pack.md`; it
carries the design, and where the design below says otherwise this
holds):

- `put` answers "saved", "a file has this name" or "cannot tell", and
  `stat` answers "there, with its size", "not there yet" or "cannot
  tell". A failed or cut upload may still have saved the file, and may
  appear seconds later.
- The page says "done" after any end of its upload, for a browser cannot
  tell a refusal from a broken network. Only the server can say.
- The pass's ten minutes are to begin an upload, not to finish it, so
  expiry looks at an old hour more than once.
- Every call to the store is retried once on a new connection, and is
  ended by a thread that shuts its socket: Zig's client alone can wait
  for ever. The name lookup cannot be ended, only given up on.
- HEAD asks for `Accept-Encoding: identity`, or some files have no size.
- The start checks the clock against the store's: 15 minutes fast and
  every upload is refused.
- The server switches its core dumps off: a crash writes the bucket's
  secret, and `SECRET_KEY`, to disk.

4 to 6 were put to the owner, who agreed by going on to set up the cloud
account; 7 is the owner's own doubt, agreed the same evening. From the measurements (`../internal/decision-pack.md`): the checksum is
Aegis-128L; in development the server's own loop takes in and serves the folder's
files; an upload also signs `content-encoding: identity`; Backblaze B2 is
not offered.

To build with it: find a name written with escaped slashes in JSON (PHP's
default); measure the search at its worst, an answer full of look-alikes.
Said in the guide: a name the developer's code damages is stored as text,
and its file is deleted after two hours; a name built into the SQL text
is not seen.

**Built, first part** (2026-12-27; nothing of it is reached by a server yet):

- [x] The name, its finder, and vectors for other languages
  (`dte/pack_name.zig`, `packages/vectors/pack_name_vectors.json`). The
  search costs 11 microseconds for an ordinary 60 KiB, and 0.9 ms for 256 KiB
  of forged names, the dearest text there is.
- [x] The contract and its limits (`pack_store.zig`), one test of it for
  every store (`pack_contract.zig`), and two fuzzers.
- [x] Three stores: memory, slow and unsure by default (`pack_memory.zig`);
  the folder (`pack_folder.zig`); the cloud (`pack_cloud.zig`, `pack_call.zig`,
  `pack_sign.zig`), tried against a server of ours that misbehaves in every
  way of the table in `../internal/decision-pack.md`.
- [x] The cloud store against a real bucket, on Cloudflare R2, 2026-12-27:
  66 calls in 16 s, every case held, among them a list from a given name
  on. The one refusal was the upload that begins too late, refused as it
  should be. `./zig/zig build scripts -- pack-bucket` does it again, with
  `PACK_ADDRESS`, `PACK_KEY_ID` and `PACK_SECRET` set.
- [x] AWS's five examples of a signature, compared with AWS's own pages the
  same day: all are as printed there.
- [ ] Still silent here: a worker's `pack` makes "a name of its own kind"
  (section 2), and the ruled form has two letters, `p` and `v`. Another
  letter is text today, so one can be added.
- [x] What the server's start owes: the clock's check, core dumps off, the
  random key's table, and a refusal without a bucket (second part).

**Built, second part** (2026-12-27):

- [x] The key, random and once, in the database (`framework_pack_key`).
- [x] The claim (`dte/server_packs.zig`), in the save's transaction and
  before the log's entry. By ruling 1 it asks the mac and the table, never the
  store: an upload that is not finished has no name to save. A save without a
  name pays 31 nanoseconds; an application without `pack` has no search at all.
- [x] Two causes, `pack_expired` and `pack_private` (`pack_not_read` since
  2026-12-28), each with its record, its line and its words for the person.
- [x] The pass, "done", and the limits of an hour (`pack_pass.zig`,
  `pack_admission.zig`). "Done" is where the store is asked: a store that
  cannot tell gets the page told to ask again, and the server waits for none.
- [x] The folder takes the files in itself, in development
  (`connection_upload.zig`), whatever their size.
- [x] The start (`pack_start.zig`): the bucket is asked one question first. A
  provider that cannot be reached is a warning, not a refusal.

**Built, third part** (2026-12-28): an application takes a file end to end.

- [x] The build writes `uses_pack` when a page's `pack`, a worker's `pack` or
  `unpack`, or a render's `page.pack` is there, and an application without
  them is compiled without any of this. A route under `/engine-` was refused
  already.
- [x] The engine's `pack` (`packages/client/src/pack.js`): the files first,
  then the action. A file that cannot be sent is the one error of any call,
  `NotConfirmed` with `nothingChanged`, and a notice of its own words.
- [x] A worker's `unpack` and `pack` (`packages/ts/src/pack.ts`,
  `server_packs_workers.zig`), by a short-lived address.
- [x] `page.pack`, and public files by their names (`server_packs_files.zig`).
- [x] `dev` with the folder; `schema reset` deletes it with the database,
  whose key its names were signed with.
- [x] Expiry (`server_packs_expiry.zig`). Found while building it: a bucket
  shared by two databases, or a site restored from a backup, would have had
  files deleted that somebody's rows name. So each hour's files begin with a
  random number that the database keeps, a server deletes only files that
  begin with one of its own, and `restore` forgets those of the backup.
- [x] The start asks the bucket to take a small file and to delete it: a key
  that may only read is refused there, and not at a visitor's first upload.
- [x] The hour's limits begin again with the server, and it is safe: nobody
  outside can start one, and what was let in before is still deleted
  (`pack_admission.zig` says it).
- [x] The guide (`docs/guide/files.md`), whose app a test runs in a browser
  (`examples/files`, `project_tests_files.zig`).

- [x] `packs` in the tests of `check`, and in its own requests
  (`check_steps.zig`, `check_run.zig`, `check_random_steps.zig`). The file
  is in the memory store, of any size, without its bytes. An action that
  answers with `page.pack` is asked for as a navigation.
- [x] The build refuses a page's `pack` that does not say who may see the
  file (`pack_check` in `client_build.zig`). It reads the page's markup and
  signals scripts; a `.js` file of the project's assets is not read for its
  calls, and there the engine's `pack` throws.

**Changed, 2026-12-28.** The claim's rule holds for public files too, and
from the first save on, not after an hour: a visitor could save the address of
another person's public photo as their own, and once a save can delete a file,
have it deleted. A name that a save has named is written by a request only when a
row its handle was given holds it, a public one as the whole of a column: a
person can paste an address into a row of their own. A public name inside a longer text, as an
address pasted into a comment, is let through and changes nothing about the file.

Not built, and known:

- [ ] A handle written in Zig cannot save a kept name again, unless its SQL
  copies it (`INSERT INTO ... SELECT`): it is sent no CALL whose rows could
  show it.
- [ ] `check` says nothing of an action that refuses its own second arrival
  (`pack_not_read`): it cannot tell it from a visitor's stolen name yet.
- [ ] `kissly pack list`, `copy` and `test`, to move a site between
  buckets and to look at one.
- [ ] The three words in Rust (`multi-language-adapters.md`).
- [ ] A bucket's CORS rule is the operator's to set, from the guide, and
  nothing checks it before a visitor's first upload fails.

What follows is the design as approved. Two reviews of its first version,
one in TigerBeetle's manner and one by GPT, are answered in section 9.

2026-12-26. Replaces `pack-design.md` (left as it was) after the owner's direction ("make the backend for this configurable") and
two reviews. Design only: nothing built, nothing run. **Read** is in the repository or a review; **supposed** is my reasoning.

## The page for the owner

## The developer's code: the same whatever the store

```ts
// In the page. A photo anyone may see:
await action.set_product_photo(productId, { image: pack(input.files[0], { public: true }) });
// A document only some may see:
await action.add_payslip(id, { file: pack(input.files[0], { public: false }) });
```

```ts
// [handle] .set_product_photo      (route and prefetch as for any action; the route checks the name's shape)
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.product) return "not_found";
  if (!/\.(jpg|png|webp)$/.test(ctx.data.image)) return "not_a_photo";
  db.execute("UPDATE products SET image_url = ?2, image_status = 'processing' WHERE id = ?1", [ctx.id, ctx.data.image]).expectRows(1);
  worker.process_image(ctx.id, { url: ctx.data.image });
  return "ok";
}

// [worker] .process_image
// timeout 2m
// failed .image_failed
export async function process_image(ctx: WorkerContext<{ url: string }>, db: ReadDb) {
  const photo = await unpack(ctx.data.url, {});
  const small = await resize(photo, 320, ctx.signal);                       // the developer's own library
  const thumbnail_url = await pack(small, { type: "image/jpeg", public: true });
  action.image_processed(ctx.id, { thumbnail_url, full_url: ctx.data.url });
}

// A public file is shown by its name:   <img src="${product.thumbnail_url}">
// A private one by an action that decides who may read it, as any read does:
// [render] .get_payslip
export function render(ctx: RenderContext, page: Page): void {
  if (ctx.status !== "ok") { page.html(`<p>Not found</p>`, {}); return; }
  page.pack(ctx.prefetched.payslip.file, { download: "payslip.pdf" });
}
```

Three words: `pack` (page and worker), `unpack` (worker only), `page.pack` (a render answers with a file). The value a handler sees
is one string, `/engine-pack/<name>`, about 110 bytes, the same in a row whichever store holds the bytes.

## The setting

- **Nothing set**: a folder beside the database, `app.db.packs/`. This is `dev`, and a small production.
- **Cloud storage**: `kissly start --pack=https://<endpoint>/<bucket>`, with `PACK_KEY_ID` and `PACK_SECRET` in the environment,
  where `SECRET_KEY` already is. Any store that speaks S3's protocol and can refuse to replace a file.
- **Moving later**: `kissly pack copy` to the bucket, then start with `--pack`. No row changes.

## Promised, by both stores

- A name reaches a handler only after its upload finished and was durable. A commit never names an unfinished upload: it is refused
  whole, nothing applied.
- A name means the same bytes for ever. Nothing is replaced.
- Nothing a commit has named is ever deleted by Kissly on its own. Only uploads no commit named are, two hours after they began.
- The server's loop carries no file, waits on no disk and no network for one, and no handler phase reads one: replay and `check` hold.
- A private file is read only through an action of the application's.

## Not promised

- That a file is what its type says: the type is what the browser stated. The size is true.
- That a row and its file stand or fall together. After a power cut an answered commit can be lost (read: SQLite runs `NORMAL`);
  the file is then kept and, unnamed, expires. A backup of the folder is the operator's; a bucket's durability is its provider's.
- With cloud storage: that Kissly checked the bytes against a checksum (the folder does at every `unpack`), and any limit on how
  fast or how many at once bytes move. With the folder: ranges, so video.
- Automatic freeing of space for named files. A full store refuses uploads in words until the operator acts.
- Progress, resuming, and a link that works without the application.

## Five choices that are the owner's

1. (Changed by the owner, 2026-12-28: `pack` always says `{ public: true }` or `{ public: false }`, and `{}` is refused.)
   **`pack(file, {})` is private, `{ public: true }` is not; a private file is shown by `page.pack(name, {})` in a render.**
   Recommended. It makes "who may see it" an ordinary action, needs no key in a handler, and is also how an application sends a CSV
   or a PDF. Otherwise: public files only in MVP 2.0, and the guide's first line says so.
2. **A handle that writes or dispatches a name whose upload did not finish is refused whole**, found by the server looking for
   names in what the handle wrote. Recommended. The cost on a request is a measurement below.
3. **Deletion: only what no commit named, after two hours. No word to release a named file in the first version**; a command lists
   what the store holds. Recommended: a leak costs disk, a wrong deletion cannot be undone.
4. **One address.** With the folder the server admits a request and hands the connection to the store process; there is no second
   port. Recommended, if the measurement holds; otherwise eight bounded upload states in the server's own loop.
5. **Both stores in MVP 2.0, the folder first.** Recommended: the contract, the name and the pass are built for both from the first
   commit, and the cloud side lands last because it rests on a measurement (below). One test word, `packs`, is also the owner's (approved, 2026-12-28).

## The detail

## 1. The contract

One piece of Zig, three implementers: the folder, a bucket, and memory (the simulator's). A store decides nothing: the server owns
admission, the counters and what may be deleted (TigerBeetle's review).

| Operation | Promises |
|---|---|
| `put(name, bytes, size, type)` | Answers only when the bytes are durable. A name that exists is never replaced: the same bytes answer "exists", other bytes are refused. More or fewer bytes than `size`: nothing is kept |
| `stat(name)` | "Exists" means whole, of the stated size, and still there after the machine dies |
| `get(name)` | The bytes of a name that exists, as a stream |
| `list(hour)`, `delete(name)` | The names begun in an hour; a name removed. Called only for expiry, only on the server's word |
| `link(name, until)` | Cloud only, arithmetic: an address the bytes can be read at until a time |

What differs, and who could notice:

| | Folder | Cloud |
|---|---|---|
| Durable means | file synced, renamed without replacing, directory synced; a name found at start is synced before it is answered "exists"; a failed sync refuses the upload and stops the store process (TigerBeetle) | the provider answered 200 |
| Bytes checked on read | yes: a SHA-256 kept after the bytes, checked by every `unpack` and by `kissly pack verify` | no: the size only |
| The browser fetches a picture from | the application's own address | the provider's address, after a redirect (a page's content policy must allow it) |
| A full store | refused at admission, space reserved from the stated size first, so the database's disk is never the one that fills | no such limit but the count of bytes named |
| Slow senders | a minimum rate, 8 at once | the provider's concern |
| Backups | copy the database, then the folder | the bucket is not in the backup |
| Ranges | no | yes |

## 2. The path, and claiming

1. **Pass.** The engine draws 128 random bits once for each `pack` value and asks the server: `POST /engine-pack` with size, type
   and public or not. The server checks the cookie, the cross-site rule and the limits, counts the bytes against the hour, and
   answers a pass. Arithmetic only. A refusal here is the server's answer, so it is the framework's failure page with its own notice
   ("too large", "the store is full": nothing applied) and the promise rejects, nothing changed (read: `client-light-state.md`).
2. **Bytes.** Folder: a PUT to the same address; the server admits it and hands the connection to the store process. Cloud: a PUT
   straight to the bucket, at the address the pass holds.
3. **Finished.** The store process answers the finished name. Folder: after its syncs, as the PUT's answer. Cloud: the engine asks
   `POST /engine-pack/<id>/done`; the store process asks the bucket for the object's size (one HEAD, outside the server) and, when
   it is the stated size, answers the name. A wrong size is deleted at once.
4. **The action**, as today, with the name in its data.

**The finished name is its own receipt.** `/engine-pack/<p|v><time>-<random>-<size>-<mac>.<ext>`: the mac is an HMAC over the rest,
under a key derived from `SECRET_KEY`, made only by the store process and only at step 3. So "this upload finished" is something the
server checks by arithmetic wherever a name appears, with nothing else to carry: no header, no change to a worker's answer, and a
test can make one. This is how the server knows a cloud upload finished without asking the network.

**The claim.** When a handle's writes and dispatches come back, the server looks in their text parameters and data for the prefix.
For each name: its mac must hold, and a browser's upload must have begun under an hour ago by the server's clock, or the name is
already in the table `framework_packs`. Otherwise the handle is refused whole and recorded. Each name is inserted into that table in
the handle's own transaction, as a revoke is (read: `framework_revoked`). A power cut that undoes the commit undoes the claim.
A project that never calls `pack` is compiled without the search.

A worker's `pack` makes a name of its own kind: the developer's code made it, no attacker did, so it has no hour and never expires,
because its name can wait in the log for days behind a held dispatch (TigerBeetle, 3.1).

If the upload fails or is cut, the action was certainly not sent: the promise rejects with the engine's one error, `NotConfirmed`,
its `nothingChanged` true (false means nobody knows). Several packs in one call: any failure, no action.

## 3. What is deleted, and by whom

| What | When | Who decides | Who does it |
|---|---|---|---|
| A temporary file (folder) | at the store process's start, under the folder's lock | - | the store process |
| A cloud upload of the wrong size | at step 3 | - | the store process |
| A browser's upload no commit named | two hours after its pass | the server: the store process lists an old hour and asks, name by name, over its socket; the server looks in `framework_packs`, a few a tick | the store process |
| Anything a commit named; anything a worker packed | never by itself | the operator | by hand |

No name can be claimed after an hour and none is deleted before two, both by the server's clock (kept from stepping back as the
revocations' is), so no commit races a deletion. The server answers from the database it is running on, so a reset, a restored copy
or a second copy beside the folder cannot make every file look unused. With credentials that may not delete, nothing is deleted and
the start says so. `kissly pack list` gives the totals; `pack verify` checks every claimed name against its file.

An attacker who completes an action that names a file has claimed it for good. That is bounded by the application's own rules
(who may do the action, how often), not by the store: said in the guide.

## 4. Names, passes, links

| Thing | Signed with | Over | Good for |
|---|---|---|---|
| Pass, folder | HMAC, a key derived from `SECRET_KEY` | the id, size, type, an end time | 10 minutes |
| Pass, cloud | S3's signature (four HMACs), the bucket's secret | the object's key, exact length, type, "only if absent", an end time | 10 minutes |
| Finished name | HMAC, another derived key | time, random, size, kind, extension | for ever (after a key change, a name already claimed stays good by the table) |
| Link to a public file, cloud | S3's signature | the key; the time rounded to the day, so every visitor gets one address | 7 days; the redirect is cached a day |
| Link to a private file, cloud | S3's signature | the key, and a download's file name | 5 minutes |

A render never holds a link. It holds the name, or says `page.pack(name, {...})`; the server makes the link when it answers the
browser. So a recorded CALL and its answer hold nothing that ends, and a replay gives the same bytes. With the folder there is no
link at all: the server hands the connection over with the name. A GET for a private name at `/engine-pack/` is answered as an
address nobody has. A public file is cached for good; a private one is `no-store`. The name is random, not a hash of the content: a
payslip's hash can be guessed from its template (both reviews), and two uploads never share a file.

## 5. Limits, and who can hold them

| Limit (proposed) | Server, at the pass | Folder | Cloud |
|---|---|---|---|
| One file: 16 MiB, `pack_max` | the stated size | cuts a body past it | the signed exact length; if a provider ignores it, step 3 finds the size wrong and deletes |
| Types: a fixed table | yes | - | the signed type |
| Packs in a call: 4 | the engine | - | - |
| Bytes begun in an hour: 1 GiB | yes; counted again at start from the names, which hold time and size (folder), from memory only (cloud) | - | - |
| Unnamed bytes at once: follows, 2 GiB | - | - | - |
| The store's size; free disk kept | yes, reserved from the stated size | `fallocate` | bytes named, from the table, if set |
| Uploads at once: 8; a minimum rate; 10 minutes | admission | yes | cannot be held: not our connections |
| Downloads at once, minimum rate | admission | yes | cannot be held |
| Never replace | - | rename that refuses | "only if absent"; a store that does not refuse fails the start's test |
| `unpack` holds a file whole | 16 MiB until streaming is the usual way | | |

## 6. Workers, and the credentials

A worker process is given one more local socket in its environment, as it is given `SHM` and `SOCK`. `unpack` and `pack` speak a
small fixed protocol over it to the store process, which reads the folder or the bucket and streams. An SDK in any language writes
that one client; none learns S3. The worker's `pack` gets its finished name from the same process.

The bucket's secret is held by the server (it signs passes and links, arithmetic) and by the store process (it asks the bucket).
It is given in the environment and taken out of the environment handed to the start hook's processes; whether `SECRET_KEY` is
taken out today I did not establish, and it should be. It is never in `.framework`. A CALL, a failure record and the log hold names
only. A page holds names only. The one place a signature shows is the address a browser is redirected to, which ends; the server
logs the name it redirected, never the address.

## 7. Tests

- **The contract test**: one set of cases every store runs. The folder runs it on a simulated disk that tears writes, loses what
  was not synced and fails syncs (TigerBeetle's storage simulator is the model). `kissly pack test` runs it against the
  operator's own bucket, and prints the CORS rule the bucket needs: a correctness tool handed to the user.
- **The simulator**: the server with the memory store. Three properties: an answered upload survives a crash; nothing claimed is
  ever deleted; no commit names an upload that did not finish.
- **Written tests**: one step, `ann packs $photo jpg 48213 private` (or `public`, always said), makes a finished upload in the memory store; `$photo` is then its
  name in a body or a worker's end. A name written out by hand never finished, so its commit is refused: that case needs no word.
  The format "does not grow" (read: `../internal/decision-test-format.md`), so this word was the owner's to approve, and was (2026-12-28).
- **`check`**: where a recorded body holds a name, it sometimes packs one first and sometimes does not. Workers are still not run.
- **Replay**: unchanged. The claim is the server's act after the handle answered; a CALL and its answer hold strings.

## 8. Configuration and moving

Nothing to set for the folder. For a bucket: the address, two secrets, and a CORS rule the tool prints. At start the server runs
the contract's refusals against the bucket (put twice, wrong size) and stops with words if one fails. To move: `kissly pack
copy` reads the claimed names from the table, puts each (never replacing, so it can be run again), verifies, and reports; then
start with `--pack`. Names hold no host and no store, so no row changes. Moving back is the same command the other way.

## 9. The reviews: taken and refused

Taken from TigerBeetle's: no search of the database; the claim in the handle's transaction; expiry by the time in the name with a
gap; nothing named or worker-packed deleted; one address and one authority; one folder, no move between two; the folder's lock; the
sync rules; random names; "not sent" apart from "unknown"; limits reserved at admission with a minimum rate; a simulator with those
properties; the restore check; 16 MiB. Taken from GPT's: upload permission, the reference checked before the commit, size that can
be trusted, private files through the application's decision, a process apart from the server.

Refused:

- **TigerBeetle: 24 and 48 hours.** One and two: at 1 GiB an hour, 48 hours of unnamed bytes is 48 GiB. The gap is what matters.
- **TigerBeetle: a link signed in the render over the visitor and the operation's time.** It puts a key in handler processes and an
  ending link in a recorded page. `page.pack` gives the same privacy with neither.
- **TigerBeetle: hold back `pdf` and `csv`.** Not needed once files are private unless said otherwise.
- **TigerBeetle: keep uploads unsigned.** Right for a folder alone; a bucket needs a pass, and one flow for both is simpler.
- **TigerBeetle: progress or cancel now.** The pass's 10 minutes bound it and the page shows its own "Uploading". Later.
- **TigerBeetle: a checksum beside every name.** Kept for the folder; a bucket would need the browser to hash the whole file first.
- **GPT: never delete a finished file.** For named files, yes. For unnamed ones no: an attacker would fill the store for good.
- **GPT: the second port is only an inconvenience.** `cross_site.zig` refuses a page on one port writing to another (TigerBeetle, read).
- **GPT: drop permanent caching.** A public name never changes and is never deleted by itself; private files are not cached.
- **GPT: content addressing inside.** It brings back the race where a re-upload is answered "have it" and then deleted.

Where they disagreed: **who serves the bytes** is the store process behind the server's one address (folder), the bucket itself
(cloud). **Whether anything expires**: only what no commit named.

## 10. Build order, with rough sizes (lines with tests, supposed)

| | What | Size | Touches |
|---|---|---|---|
| 0 | The two measurements | 2 days | nothing merged |
| 1 | The name and its vectors; the contract; the memory store; the folder on a simulated disk; the contract test | 1,500 | new files |
| 2 | The claim: the table, names found in writes and dispatches, the refusal's cause, simulator tests | 600 | `storage.zig`, the commit path (not `server.zig`: its move to `server_processes.zig` comes first), `failure_record.zig` |
| 3 | The store process; the handover; the pass, admission and counters; public GET | 1,200 | `server_files.zig`, `connection*.zig`, `supervisor.zig`, `main.zig`, `limits.zig` |
| 4 | The engine: `pack`, the pass, the PUT, `NotSent`, the notices | 400 | `engine.js` |
| 5 | TypeScript: `unpack` and `pack` over the socket; the build's refusals; `surface.json` | 400 | SDK, `annotation_body_checks.zig` |
| 6 | `page.pack` and private files | 300 | `protocol.zig`, `sidecar_answer.zig`, SDK |
| 7 | Expiry; `kissly pack list`, `verify`, `copy`, `test` | 500 | the store process, `cli.zig` |
| 8 | Cloud: S3's signature held to the provider's published vectors, the HTTPS client, step 3, the links, the start's test | 1,200 | new files |
| 9 | `packs` in tests, `check`, the shop's photo, the guide, the limits' reference | 600 | |

About 6,700 lines: the largest single item of MVP 2.0. Steps 1 to 7 are a whole product with the folder.

## 11. What could sink it

1. **The handover.** Passing an accepted connection, with the bytes already read, to another process; behind a proxy's kept
   connections; for every picture as well as every upload. Measure, against the same thing done in the server's loop: pictures a
   second, and `compare`'s throughput while eight slow uploads run. If the handover is awkward the folder moves into the loop
   (TigerBeetle's own shape) and steps 3 and 7 change; nothing a developer writes does. With it, measure what the search for names
   costs a write: it must be near nothing before step 2 merges.
2. **A pass made by arithmetic, honoured by real buckets.** Whether AWS S3, R2, MinIO and B2 each hold a browser's PUT to the signed
   exact length and to "only if absent", and whether Zig's own HTTPS client reaches each for the store process's four calls. If the
   length is not held, step 3 still catches it. If "only if absent" is not, that provider is refused. If the HTTPS client is not
   good enough, the cloud side waits or links a library, and choice 5 becomes "the folder in MVP 2.0, cloud after".
