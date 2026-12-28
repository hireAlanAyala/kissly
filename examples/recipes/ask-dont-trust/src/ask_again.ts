import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [cron] .ask_again
// every 1m

// [prefetch] .ask_again
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    open: db.queryAll(`SELECT id, charge_id FROM orders
      WHERE payment = 'charging' AND asked_at < ?1 - 60000
      ORDER BY asked_at LIMIT 4`, [ctx.now]),
  };
}

// [handle] .ask_again
export function handle(ctx: HandleContext, db: WriteDb) {
  for (const order of ctx.prefetched.open) {
    db.execute("UPDATE orders SET asked_at = ?2 WHERE id = ?1",
      [order.id, ctx.now]).expectRows(1);
    worker.ask_bank(order.id, { charge: order.charge_id });
  }
  return "ok";
}
