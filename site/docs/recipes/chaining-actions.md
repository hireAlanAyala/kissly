# Chaining actions

**Sometimes a feature is too big for one action.** It has to read what it just wrote, call an API, or do heavy work.

**So: save where the job is, and let the next step pick it up.** Here is a note, summarized by AI.

## The chain

The page calls two actions, one after the other:

```js
await action.save_note(id, { text });
await action.list_notes(null, {});
```

The first saves the note and starts a worker:

```ts
// [route] .save_note
// match POST /notes/:id
export function route(req) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { text } = sent ?? {};
  if (typeof text !== "string") return null;
  // Pasted text can hold control characters, which no page may.
  const clean = text.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, " ");
  return { id: req.params.id, data: { text: clean } };
}

// [prefetch] .save_note
export function prefetch(ctx, db) {
  return {
    note: db.query("SELECT id FROM notes WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .save_note
export function handle(ctx, db) {
  if (ctx.prefetched.note) return "ok"; // saved already
  const { text } = ctx.data;
  db.execute(`INSERT INTO notes (id, text, status)
    VALUES (?1, ?2, 'summarizing')`, [ctx.id, text], { rows: 1 });
  worker.summarize(ctx.id, { text });
  return "ok";
}

// [render] .save_note
export function render(ctx, page) {
  page.sig({ message: "Saved." });
}
```

The second shows the new list:

```ts
// [route] .list_notes
// match GET /notes
export function route() {
  return {};
}

// [prefetch] .list_notes
export function prefetch(ctx, db) {
  return {
    notes: db.queryAll(`SELECT text FROM notes
      ORDER BY rowid DESC LIMIT 20`, []),
  };
}

// [handle] .list_notes
export function handle() {
  return "ok";
}

// [render] .list_notes
export function render(ctx, page) {
  const items = ctx.prefetched.notes
    .map((note) => `<li>${note.text}</li>`);
  page.html(`<ul id="notes">${items.join("")}</ul>`, {});
}
```

The worker waits for the AI, then calls an action:

```ts
// [worker] .summarize
// timeout 30s
// failed .summary_failed
export async function summarize(ctx) {
  const summary = await ai.summarize(ctx.data.text);
  action.summary_ready(ctx.id, { summary });
}
```

That action saves the summary:

```ts
// [prefetch] .summary_ready
export function prefetch() {
  return {};
}

// [handle] .summary_ready
export function handle(ctx, db) {
  db.execute(`UPDATE notes SET status = 'ready', summary = ?2
    WHERE id = ?1`, [ctx.id, ctx.data.summary], { rows: 1 });
  return "ok";
}
```

And a live piece of the page shows it:

```ts
// [route] .note_summary
// match GET /notes/:id/summary
// live
export function route(req) {
  return { id: req.params.id };
}

// [prefetch] .note_summary
export function prefetch(ctx, db) {
  return {
    note: db.query(`SELECT status, summary FROM notes
      WHERE id = ?1`, [ctx.id]),
  };
}

// [handle] .note_summary
export function handle() {
  return "ok";
}

// [render] .note_summary
export function render(ctx, page) {
  const { note } = ctx.prefetched;
  const show = {
    summarizing: `<progress></progress>`,
    ready: note?.summary,
    failed: `Couldn't summarize.`,
  };
  page.html(`<p id="summary">${show[note?.status] ?? ""}</p>`, {});
}
```

## Why each link is there

- **Two calls from the page.** An action reads before it writes, so `save_note` can't see its own note. `list_notes` can.
- **A worker.** An action can't wait: `await` is refused there.
- **An action after the worker.** A worker can't write.
- **A live piece.** `save_note` answered long ago, so the page shows the row, and is sent again when the row changes.

If the worker throws or runs out of time, Kissly calls `summary_failed`. The chain always has an end.

Don't split writes that must be saved together. Keep those in one action.

## Use it anywhere

| Feature | Save first | Worker | Save last |
|:---|:---|:---|:---|
| Payment | `charging` | charges the card | `paid` |
| Invite | `sending` | sends the email | `sent` |
| Export | `building` | builds the file | `ready` |

[See the whole app](https://github.com/hireAlanAyala/kissly/tree/main/examples/recipes/chaining-actions)
