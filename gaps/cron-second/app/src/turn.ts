import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// Ends the offers whose two minutes are over, and offers the time to
// those who wait.

// [cron] .turn
// every 30s

// [prefetch] .turn
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    over: db.queryAll(`SELECT id FROM waits WHERE state = 'offered' AND ends_at <= ?1
      ORDER BY ends_at, id LIMIT 4`, [ctx.now]),
    next: db.queryAll(`SELECT id FROM waits WHERE state = 'waiting'
      ORDER BY asked_at, id LIMIT 4`, []),
  };
}

// [handle] .turn
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const wait of ctx.prefetched.over) {
    db.execute("UPDATE waits SET state = 'over' WHERE id = ?1", [wait.id]).expectRows(1);
  }
  for (const wait of ctx.prefetched.next) {
    db.execute("UPDATE waits SET state = 'offered', ends_at = ?2 WHERE id = ?1",
      [wait.id, ctx.now + 120000]).expectRows(1);
  }
  return "ok";
}
