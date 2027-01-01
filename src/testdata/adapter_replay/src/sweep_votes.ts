import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";

// The tally's own votes (count_failed.ts) are taken out again, two at
// each run.

// [cron] .sweep_votes
// every 1s

// [prefetch] .sweep_votes
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    votes: db.queryAll("SELECT item_id FROM votes WHERE visitor = 'tally' ORDER BY item_id LIMIT 2", []),
  };
}

// [handle] .sweep_votes
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const vote of ctx.prefetched.votes) {
    db.execute("DELETE FROM votes WHERE item_id = ?1 AND visitor = 'tally'", [vote.item_id], { rows: 1 });
  }
  return "ok";
}
