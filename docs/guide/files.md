# Files: a photo, a contract

A photo is larger than any request may be. So the page sends it first,
with `pack`, to where your files are kept, and your action is given its
**name**: a text of about 110 characters that begins with
`/engine-pack/`, which you save in a row as any other text.

There are three words, `pack`, `unpack` and `page.pack`, and what a
handle is told of a file, `ctx.packs`:

| Where | Write | It gives |
|---|---|---|
| in a page | `pack(input.files[0], { public: false })` | the file's name, in your action's data |
| in a handle | `ctx.packs.photo` | what is known of the file in that field: `{ name, size, kind, public }` |
| in a worker | `await unpack(name, {})` | the file's bytes |
| in a worker | `await pack(bytes, { type: "image/jpeg", public: false })` | a new file's name |
| in a render | `page.pack(name, {})` | the file, as the answer |

Where a page or a worker packs a file it always says who may see it:

- `{ public: false }`: a **private** file is shown by an action of
  yours, which decides who may see it.
- `{ public: true }`: a **public** file is shown by its name alone,
  `<img src="${row.photo}">`, to anybody who has that address.

Write `{ public: false }` unless anybody with the address may see the
file, as a product's photo. There is no default, because a file sent as
one can never become the other. The build refuses a `pack` that leaves
it out, and in a page one whose value is not `true` or `false` in the
call itself. In a worker the value may be worked out, and the call throws
when it is neither. The build does not read the calls in a `.js` file of
your assets: there too, the call itself throws.

The code on this page is one app, `examples/files`.

## A photo that anyone may see

The table keeps the name:

```sql
CREATE TABLE photos (
  id TEXT PRIMARY KEY,
  photo TEXT NOT NULL,
  small TEXT,
  status TEXT NOT NULL CHECK (status IN ('shrinking', 'ready', 'failed'))
) STRICT;
```

The page calls the action with the file in its data:

```html
<label>A photo <input id="photo" type="file" accept="image/*" onchange="add_photo(this)"></label>
```

```js
async function add_photo(input) {
  if (input.files.length === 0) return;
  message = "Uploading…";
  await action.add_photo(genId(), { photo: pack(input.files[0], { public: true }) });
}
```

`action.add_photo` sends the file, waits until it is there whole, and
only then calls your action. When the file cannot be sent, the action is
not called, nothing changed, and the page says why ("The file was not
added."). A page that wants its own words catches the error, as for
[any call that fails](after-a-write.md#when-a-call-fails).

The action asks what the file is and saves its name:

```ts
// [prefetch] .add_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { before: db.query("SELECT id FROM photos WHERE id = ?1", [ctx.id]) };
}

// [handle] .add_photo
export function handle(ctx: HandleContext, db: WriteDb) {
  const photo = ctx.packs.photo;
  if (!photo || !photo.public || !["jpg", "png", "webp"].includes(photo.kind)) return "not_a_photo";
  if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
  db.execute("INSERT INTO photos (id, photo, status) VALUES (?1, ?2, 'shrinking')", [ctx.id, photo.name], { rows: 1 });
  worker.shrink_photo(ctx.id, { photo: photo.name });
  return "ok";
}
```

**Save `ctx.packs.photo.name`, never `ctx.data.photo`.** A visitor can
send any text to an action, and a text put into a page unchecked can
carry code into it. `ctx.packs` has a field only where the data's field
is the name of a file this server gave out, so a text that only looks
like a name is not there, and `!photo` refuses it. Of each file it says:

| | |
|---|---|
| `name` | the name to save, and to give a worker |
| `size` | its bytes |
| `kind` | its ending: `"jpg"`, `"pdf"`, … what the browser said the file is. Nobody has looked inside |
| `public` | whether its name alone shows it |

It does not say whose the file is, or that it is new: a name that is
already in a row is in `ctx.packs` too, and the rule under
[When a file is kept](#when-a-file-is-kept-and-when-it-ends) is what
keeps one person's file out of another's row.

### Several files in one call

A file is a field of the call's data, and a call has at most 8. Give
several files numbered fields,
`{ photo_0: pack(a, { public: true }), photo_1: pack(b, { public: true }) }`,
and the handle reads them all as `Object.values(ctx.packs)`, in that
order. Not `0`, `1`: JavaScript puts a field named by a whole number
before the others.

`pack(...)` inside a list or an object of the data is refused where the
page calls, with these words, because `ctx.packs` has fields only. More
than 8 files are several calls. The page sends four files at a time.
A worker's `action` is held the same way for the files its run packed.

### A worker makes a smaller one

```ts
// [worker] .shrink_photo
// timeout 2m
// failed .photo_failed
export async function shrink_photo(ctx: WorkerContext) {
  const photo = await unpack(ctx.data.photo, {});
  const small = await resize(photo, 320);
  const name = await pack(small, { type: "image/jpeg", public: true });
  action.photo_ready(ctx.id, { small: name });
}
```

`photo_ready` saves `ctx.packs.small.name`.

`unpack` gives the bytes as a `Uint8Array`, and `pack` takes one. The
action the worker names saves the new name, as any
[worker's action](workers.md) does. A picture library is yours to choose.

## A contract only its owner may see

The page packs it as private:

```js
await action.add_contract(genId(), { file: pack(input.files[0], { public: false }) });
```

The action takes a private PDF only, and the row says whose it is:

```ts
const file = ctx.packs.file;
if (!file || file.public || file.kind !== "pdf") return "not_a_pdf";
if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
db.execute("INSERT INTO contracts (id, visitor, file) VALUES (?1, ?2, ?3)", [ctx.id, ctx.visitor, file.name], { rows: 1 });
```

And an action answers with the file, to those you say:

```ts
// [handle] .get_contract
export function handle(ctx: HandleContext) {
  const { contract } = ctx.prefetched;
  if (!contract || contract.visitor !== ctx.visitor) return "not_found";
  return "ok";
}

// [render] .get_contract
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.pack(ctx.prefetched.contract.file, { download: "contract.pdf" });
      return;
    case "not_found":
      page.html(`<!DOCTYPE html><title>Not found</title><p>There is no such contract.</p>`, {});
      return;
  }
}
```

- `download` is the name the browser saves the file under. Leave it out
  and the browser shows the file: `page.pack(name, {})`, which is also
  how a private picture is shown, `<img src="/pictures/${id}">`.
- Link to the action (`<a href="/contracts/${id}">`). A call of the
  page's script, `action.get_contract(...)`, cannot be given a file.
- `page.pack` is the whole answer: no `page.html` beside it.
- The browser is sent on to the file by an address that works for five
  minutes. Whoever is sent that address in those minutes can open it.

## When a file is kept, and when it ends

A file is kept from the moment an action saves its name, for good.
Nothing deletes it for you, also when you delete the row: an action
[deletes it](#deleting-a-file), or it stays.

- **Save the name within an hour** of the upload. After that the action
  is refused, and the visitor is told to add the file again. A file that
  no action saved is deleted a few hours after its upload.
- **A saved name is saved again only from a row.** Once an action has
  saved a file's name, an action may write that name only when one of the
  rows its `prefetch` read holds it, whether the file is public or
  private. So nobody who has seen another person's photo can put it into
  a row of their own.
  - An action that may arrive twice reads its row first, as `add_photo`
    does.
  - An action that moves a file from one row to another, or whose form
    sends the photo's name back with the rest, reads the first row and
    the column the name is in.
  - A public file's name must be the whole of a column of that row. Give
    each photo a column or a row of its own: a name read out of JSON in a
    column cannot be saved again by itself. A name that your own SQL or a
    worker cuts out of a longer text is not checked, so do not cut one
    out of what a person wrote.
  - Look for that row by its id and its owner, never by the name that was
    sent: a search for the name finds anybody's row.
  - The address of a public photo, pasted into a comment, is only text:
    the comment is saved. The rule is for a value that is the name and
    nothing else. A private file's name is refused inside a text too.
- A name means the same bytes for ever. To change a file, pack the new
  one and save its name.

One file has at most 16 MiB, and a visitor adds at most 128 an hour. How
many bytes may be added in an hour is the owner's to say, [when the
server starts](#how-much-may-be-added-in-an-hour). All the numbers are
in [limits](reference-limits.md#files-that-people-add).
What is taken: pictures (`jpg`, `png`, `webp`, `gif`, `avif`, `heic`),
`pdf`, `txt`, `csv`, `json`, `zip`, `docx` and `xlsx`.

## Deleting a file

Keep by default. When a person replaces their photo, the old name can
move to a row of its own (`old_photos`), and nothing is lost: an order
of last year still shows the picture it was made with, and a mistake is
put right by a write. Delete a file when it must go: a person asks you
to forget them, or a contract may not be kept.

The action reads the row, deletes it, and deletes the file the row
named:

```ts
// [handle] .remove_contract
export function handle(ctx: HandleContext, db: WriteDb) {
  const { contract } = ctx.prefetched;
  if (!contract || contract.visitor !== ctx.visitor) return "not_found";
  db.execute("DELETE FROM contracts WHERE id = ?1", [ctx.id], { rows: 1 });
  packDelete(contract.file, {});
  return "ok";
}
```

`packDelete` is imported from `kissly`. The file goes with the action's
writes or not at all: an action that fails, or refuses, deletes nothing.

- **Delete what a row names, never what the request sent.** The name must
  be the whole of a column of a row that this action's `prefetch` read,
  as `contract.file` is. `packDelete(ctx.data.file, {})` is refused:
  anybody can send a name.
- **Delete the row with it**, or change its column. An action that
  deletes a file and writes nothing is refused, and so is one that saves
  the name it deletes.
- **It is shown no more from the commit on.** `page.pack` with its name
  fails, and a public file's address leads nowhere. An address that was
  given out before lives on for a while: a private file's for five
  minutes, a public one's for up to a week where a browser or a network
  kept it.
- **Its name is never kept again.** A save that names a deleted file is
  refused. To bring a file back, the person adds it again.
- **Twice changes nothing**, and at most 16 files are deleted by one
  action.
- When another row still names the file, that row now names a file that
  is gone: [`check`](testing.md) fails on it, and says which row.

**The bytes stay for the days you say.** A deleted file is not shown,
and its bytes are still in the bucket for a while, so that a database
put back from a backup finds the files its rows name. How long is said
when the server starts, by an application that deletes:

```
kissly start ... --pack-delete-days=30
```

Give at least the age of the oldest backup you would put back. `0`
erases them within ten minutes. There is no number the server takes when
none is given: a start without it is refused, and says so. So a page may
say "no longer shown, and erased within 30 days", and "deleted" only
with `0`. `kissly dev` needs no days: its files are there to be
thrown away.

**After a backup is put back, you say what the database is.** A
database that `restore` put in place names the files of the site it was
copied from, and does not know whether that site runs still. Only you
know, so `restore` asks, and there is no default:

- `--as=site`: this database is the site from now on. It erases deleted
  files on your days, from its first start, as it did before. Only the
  files that a worker which had not finished was given are kept longer:
  your days from that start, since the database that was replaced may
  name them, and you may put it back. An application that deletes no
  file has no days, and keeps them.
- `--as=trial`: a copy to look at, while the site runs on. It never
  erases a file that the backup names, nor one that was added before
  the restore, for as long as it lives: not one that it deletes, and not
  one that a worker which had not finished was given. So a trial that
  was given the site's bucket by mistake does not erase what the site
  had when the backup was made. A file that the site adds later is not
  safe from a trial in its bucket. A file added to the trial is the
  trial's, and is erased on the days of its start.

The word is kept in the database, so a backup of a trial is a trial's,
until a `restore` says otherwise. Every start of a trial warns that it is
one, and that the files of before that are deleted on it are not erased.
A trial runs no cron and no worker either
([what a trial does not run](build-dev-deploy.md#what-a-trial-does-not-run)).
A trial's backup that is put back as the site never erases what was
deleted on the trial, of the files from before it. A database that was
put back before `restore` asked is taken for a trial, and every start
says how to say which it is.

A copy of the database that was put in place by hand (`cp`), and not by
`restore`, is taken for the site: started with the site's bucket, it
erases files that the site shows. Only `restore` makes a copy that is
safe to start ([Build, dev, deploy](build-dev-deploy.md), "A copy placed
by hand").

**What only a worker was given ends with the worker.** A name in a
worker's data, as the photo `shrink_photo` is given, is held while that
worker runs. A name that a row has is kept, as always. One that no row
ever had is let go when the worker has ended, and its bytes are erased:
so a worker's own files, as the steps of a conversion, need no deleting.

## Test it

In a [test](testing.md), a file is a step of its own, before the
request that names it:

```test
ann packs $contract_file pdf 48213 private
ann POST /contracts/$contract {"file": "$contract_file"}
    -> add_contract ok
    shows "Contract added."
ann GET /contracts/$contract
    -> get_contract ok
bob GET /contracts/$contract
    -> get_contract not_found
    shows "There is no such contract."
```

The step says the name that the file has in this test, what kind it is
(its ending, one of those above), how many bytes, and who may see it:
`private` or `public`, always. Write the one that the page's `pack` says,
and leave the photo of a product `public` and the rest `private`. A line
without the word is refused, as it is in a page.

`$contract_file` is then the file's real name wherever a step writes it.
What a worker makes is added the same way, before the step that ends the
worker:

```test
ann packs $cat_photo jpg 482130 public
ann POST /photos/$cat {"photo": "$cat_photo"}
    -> add_photo ok
    shows "Photo added."
ann packs $cat_small jpg 8213 public
shrink_photo $cat ends photo_ready {"small": "$cat_small"}
    given {"photo": "$cat_photo"}
    -> ok
```

A file in a test is a name, a kind and a size. It has no bytes, so what
your worker makes of a picture is yours to test on its own.

An action whose answer is `page.pack` is asked for as a browser asks for
a link. Its step says the status, and has no `shows`: the answer is the
file.

`check`'s own requests add files too, by the steps your tests have.

## Where files are kept

Under `kissly dev`, in a folder beside your database. There is
nothing to set, and `kissly reset` deletes it with the database.

A real site keeps its files in a bucket of a cloud provider, and
`kissly start` refuses to begin without one when your project uses
files. Your code is the same. You need:

1. **A bucket**, of any provider that speaks S3's protocol and can
   refuse to replace a file: Cloudflare R2 and AWS S3 do. It stays
   private; public files are shown through your site. Use one bucket for
   one site, and another for a trial of it: what a trial adds goes into
   the bucket it was started with. A trial put back with `restore
   --as=trial` erases none of the files its backup names even there:
   [Deleting a file](#deleting-a-file).
2. **A key** that may read, write, list and delete in that bucket, and
   nothing else.
3. **A rule that lets your pages send files to it** (its CORS policy),
   with your site's address:

   ```
   [{
     "AllowedOrigins": ["https://www.example.com"],
     "AllowedMethods": ["PUT"],
     "AllowedHeaders": ["content-type", "content-encoding", "if-none-match"]
   }]
   ```

   Without it every upload fails, and the browser's console names CORS.

Then give the start the bucket. The rest of the line is as
[on any server](on-the-internet.md#4-run-it-with-systemd):

```
kissly start --address=127.0.0.1 --port=3000 --data=/var/lib/shop --pack=https://<endpoint>/<bucket> --pack-hour-site=1GiB --pack-hour-person=256MiB --pack-hour-strangers=512MiB
```

`kissly create` prints this line for your project, with the blanks
that only you can fill.

The key's id and its secret go in the environment, as `PACK_KEY_ID` and
`PACK_SECRET`: two lines beside `SECRET_KEY`, in the same file.

Before it opens, the server tries the bucket: it asks for a list, puts a
small file there and deletes it. When one is refused, it says which, and
what is wrong with the address or the key. Your handlers and workers are given
neither the id nor the secret.

### How much may be added in an hour

A bucket takes whatever it is sent, and you pay for it. So the start
says how much the site takes in an hour, in three numbers:

| | who | recommended |
|---|---|---|
| `--pack-hour-site` | everyone together | `1GiB` |
| `--pack-hour-person` | one visitor, or one signed-in person | `256MiB` |
| `--pack-hour-strangers` | everyone who is not signed in, together | `512MiB` |

There is no number the server takes when none is given: a start without
the three is refused, and says the recommended ones. They are a place to
begin. A site for a wedding's photos wants more for a day; one where
only staff add files wants little for strangers. They are changed by
starting again, with no build. `kissly dev` takes the recommended ones.

Why three. A visitor who is not signed in is a cookie, and a new cookie
costs one request. Somebody who wants to can take a new one for every
file, so one visitor's limit does not hold them: only what all strangers
may add together does. Give that less than the site's, and what is left
can only be used by people who are signed in, each counted by who they
are and not by their cookie. Strangers can fill their part and refuse
each other. They cannot refuse a person who is signed in. Their part of
the hour's files (4,096 for a site) is the same as their part of its
bytes.

- **Where nobody signs in**, give strangers the same as the site.
- **Where anyone can make an account**, an account costs little more
  than a cookie, and the signed-in part can be filled too. Who may sign
  up is your application's rule: a confirmed address, an invitation.
- A refused upload tells the page whose limit it was (`visitor_limit`,
  `strangers_limit`, `site_limit`), in words for the person, and how
  many seconds are left of the hour. For `strangers_limit` the words say
  to sign in.
- A start refuses numbers that cannot work: a person's under 16 MiB (one
  file of the largest size), strangers' under a person's or over the
  site's, the site's over 64 GiB.
- The hour is counted in memory: a server started again begins an empty
  one.

If your site sends a `Content-Security-Policy`, let pictures come from
the bucket's address too (`img-src`), and uploads go to it
(`connect-src`): a public file's name leads the browser there.

A backup of your database holds the names, not the files. The bucket
keeps those: look at what your provider offers for keeping deleted ones.
