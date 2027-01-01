import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";

// What count_votes names when it has counted. No visitor asked for it.

// [prefetch] .votes_counted
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { item: db.query("SELECT name FROM items WHERE id = ?1", [ctx.id]) };
}

// [handle] .votes_counted
export function handle(ctx: HandleContext, db: WriteDb): string {
  // There is no column for a count: the write says only that the item
  // was there when its votes were counted.
  db.execute("UPDATE items SET name = ?2 WHERE id = ?1", [ctx.id, ctx.prefetched.item.name], { rows: 1 });
  return "ok";
}
