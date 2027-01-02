# Routine and one-time tasks: when should this run?

**A draft.** Asked for by the owner, 2027-01-02 ("Yes have a short example per each draft this"). Every
example was run with `kissly check` in a project of its own. Not in the guide yet: the title
waits for the owner, and `cron.md` is to become a part of it. What follows is the page.

---

| When | What you write |
|---|---|
| Every so often | a cron |
| Once, as a new version starts | a migration |
| Once, over everything you have | a migration that makes a list, and a cron that empties it |
| When somebody asks | an action |

One rule holds for all: **take a few, and mark them done in the same save.** A crash then
leaves each one done or still to do, never half.

## Every so often

Old carts are deleted, each minute:

```ts
// src/delete_old_carts.ts
// [cron] .delete_old_carts
// every 1m

// [prefetch] .delete_old_carts
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    old: db.queryAll("SELECT id FROM carts WHERE expires_at < ?1 ORDER BY expires_at, id LIMIT 16", [ctx.now]),
  };
}

// [handle] .delete_old_carts
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const cart of ctx.prefetched.old) {
    db.execute("DELETE FROM carts WHERE id = ?1", [cart.id], { rows: 1 });
  }
  return "ok";
}
```

Deleting the cart is what marks it done. Something to do at nine o'clock is a row with that
time, and the cron asks which rows are due.

## Once, as a new version starts

The first rows of a new site, or a new table:

```sql
-- migrations/0002_shelves.sql
CREATE TABLE shelves (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
INSERT INTO shelves (id, name) VALUES (1, 'Kitchen'), (2, 'Garden');
```

It runs before the server answers anybody, once on each database, whole or not at all.
People wait while it does, so what takes long goes below. Write the same in `schema.sql`.

## Once, over everything you have

Each item gets a new column, and its value needs your code. The migration lists what was
there. Nobody else writes at that moment, so nothing is missed:

```sql
-- migrations/0003_items_slug.sql
ALTER TABLE items ADD COLUMN slug TEXT;
CREATE TABLE slugs_to_fill (item_id TEXT PRIMARY KEY REFERENCES items ON DELETE CASCADE);
INSERT INTO slugs_to_fill (item_id) SELECT id FROM items;
```

A cron empties the list while the site is open:

```ts
// src/fill_slugs.ts
// [cron] .fill_slugs
// every 1s

// [prefetch] .fill_slugs
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    todo: db.queryAll(
      `SELECT items.id, items.name FROM slugs_to_fill JOIN items ON items.id = slugs_to_fill.item_id
       ORDER BY items.id LIMIT 200`, []),
  };
}

// [handle] .fill_slugs
export function handle(ctx: HandleContext, db: WriteDb): string {
  const todo = ctx.prefetched.todo;
  if (todo.length === 0) return "ok";

  // One write for them all: a list of [id, slug], sent as one value.
  const filled = JSON.stringify(todo.map((item) => [item.id, slug(item.name)]));
  db.execute(
    `UPDATE items SET slug = filled.value ->> 1
     FROM json_each(?1) AS filled WHERE items.id = filled.value ->> 0`,
    [filled], { rows: todo.length });
  db.execute(
    "DELETE FROM slugs_to_fill WHERE item_id IN (SELECT value ->> 0 FROM json_each(?1))",
    [filled], { rows: todo.length });
  return "ok";
}
```

- **New items get their slug when they are made**, in the action that makes them.
- **How far is it?** `SELECT count(*) FROM slugs_to_fill`.
- **Is it done?** When that says 0. The next version deletes the cron and drops the list.
- **Did you change `slug` half way?** Nothing tells you that some rows follow the old one. Put
  them all on the list again, as below.
- **A row that cannot be done** stops all that come with it, again and again. Take it off the
  list into a column or table that somebody reads.
- **A mail to every customer** is the same list, with a worker for each, a few a run
  ([a few rows each run](../guide/cron.md#a-few-rows-each-run)). A mail cannot be part of a
  save: mark it `sending`, then `sent`, and keep a word for "not known".

## When somebody asks

The same work, begun by your staff. The action only fills the list:

```ts
// src/fill_slugs_again.ts
// [prefetch] .fill_slugs_again
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { staff: db.query("SELECT user_id FROM staff WHERE user_id = ?1", [ctx.user]) };
}

// [handle] .fill_slugs_again
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.staff) return "not_staff";
  db.execute("INSERT OR IGNORE INTO slugs_to_fill (item_id) SELECT id FROM items", [], { rows: "any" });
  return "ok";
}
```

It answers at once, and the cron does the rest. Pressed twice, nothing is listed twice.

## Test it

```
test: every item from before the update gets its slug, and the list ends empty
from kept/0001_before.sql
at 2026-03-01 12:00
after 5s
expect SELECT count(*) FROM items WHERE slug IS NULL
    -> 0
expect SELECT count(*) FROM slugs_to_fill
    -> 0
```

Then try it on a copy of your live data ([changing a live site](../guide/changing-a-live-site.md)).
