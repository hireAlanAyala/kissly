# Files: a photo, a contract

A photo is larger than any request may be. So the page sends it first,
with `pack`, to where your files are kept, and your action is given its
**name**: a text of about 110 characters that begins with
`/kissly-pack/`, which you save in a row as any other text.

There are three words, `pack`, `unpack` and `page.pack`:

| Where | Write | It gives |
|---|---|---|
| in a page | `pack(input.files[0], { public: false })` | the file's name, in your action's data |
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

The action checks the name and saves it:

```ts
// [prefetch] .add_photo
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { before: db.query("SELECT id FROM photos WHERE id = ?1", [ctx.id]) };
}

// [handle] .add_photo
export function handle(ctx: HandleContext, db: WriteDb) {
  const { photo } = ctx.data;
  if (!/^\/kissly-pack\/p[0-9a-f-]+\.(jpg|png|webp)$/.test(photo)) return "not_a_photo";
  if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
  db.execute("INSERT INTO photos (id, photo, status) VALUES (?1, ?2, 'shrinking')", [ctx.id, photo]).expectRows(1);
  worker.shrink_photo(ctx.id, { photo });
  return "ok";
}
```

**Always check the name before you save it.** A visitor can send any
text to an action, and a text put into a page unchecked can carry code
into it. The check above lets through only a name's own characters. `p`
says the file is public; a private one has `v` there. The ending says
what kind of file the browser said it is. Nobody has looked inside.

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

`unpack` gives the bytes as a `Uint8Array`, and `pack` takes one. The
action the worker names saves the new name, as any
[worker's action](workers.md) does. A picture library is yours to choose.

## A contract only its owner may see

The page packs it as private:

```js
await action.add_contract(genId(), { file: pack(input.files[0], { public: false }) });
```

The row says whose it is:

```ts
if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
db.execute("INSERT INTO contracts (id, visitor, file) VALUES (?1, ?2, ?3)", [ctx.id, ctx.visitor, file]).expectRows(1);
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
Nothing deletes it for you, also when you delete the row.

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

One file has at most 16 MiB, and a visitor adds at most 128 an hour. All
the numbers are in [limits](reference-limits.md#files-that-people-add).
What is taken: pictures (`jpg`, `png`, `webp`, `gif`, `avif`, `heic`),
`pdf`, `txt`, `csv`, `json`, `zip`, `docx` and `xlsx`.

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

Under `tiger-web dev`, in a folder beside your database. There is
nothing to set, and `tiger-web schema reset` deletes it with
the database.

A real site keeps its files in a bucket of a cloud provider, and
`tiger-web start` refuses to begin without one when your project uses
files. Your code is the same. You need:

1. **A bucket**, of any provider that speaks S3's protocol and can
   refuse to replace a file: Cloudflare R2 and AWS S3 do. It stays
   private; public files are shown through your site. Use one bucket for
   one site, and another for a trial of it.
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
tiger-web start --address=127.0.0.1 --port=3000 --data=/var/lib/shop --pack=https://<endpoint>/<bucket>
```

The key's id and its secret go in the environment, as `PACK_KEY_ID` and
`PACK_SECRET`: two lines beside `SECRET_KEY`, in the same file.

Before it opens, the server tries the bucket: it asks for a list, puts a
small file there and deletes it. When one is refused, it says which, and
what is wrong with the address or the key. Your handlers and workers are given
neither the id nor the secret.

If your site sends a `Content-Security-Policy`, let pictures come from
the bucket's address too (`img-src`), and uploads go to it
(`connect-src`): a public file's name leads the browser there.

A backup of your database holds the names, not the files. The bucket
keeps those: look at what your provider offers for keeping deleted ones.
