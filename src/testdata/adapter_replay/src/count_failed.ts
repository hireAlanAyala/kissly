import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";
import { worker } from "kissly";

// A count_votes run failed: nobody had voted. The tally votes once
// itself, and the count is started again.

// [prefetch] .count_failed
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    tallied: db.query("SELECT item_id FROM votes WHERE item_id = ?1 AND visitor = 'tally'", [ctx.id]),
  };
}

// [handle] .count_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.tallied) {
    db.execute("INSERT INTO votes (item_id, visitor) VALUES (?1, 'tally')", [ctx.id], { rows: 1 });
  }
  worker.count_votes(ctx.id, ctx.data.data);
  return "ok";
}
