import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";
import { worker } from "tigerweb-node";

// Asks again, with the same key, about a payment whose answer is not
// known. One still `asking` after five minutes has lost its worker with
// the machine it ran on: a worker has 30 seconds.

// [cron] .ask_again
// every 1m

// [prefetch] .ask_again
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    open: db.queryAll(`SELECT id FROM payments
      WHERE state = 'unknown' OR (state = 'asking' AND asked_at <= ?1 - 300000)
      ORDER BY asked_at, id LIMIT 4`, [ctx.now]),
  };
}

// [handle] .ask_again
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const payment of ctx.prefetched.open) {
    db.execute("UPDATE payments SET state = 'asking', asked_at = ?2 WHERE id = ?1",
      [payment.id, ctx.now]).expectRows(1);
    worker.ask_card(payment.id, { key: payment.id });
  }
  return "ok";
}
