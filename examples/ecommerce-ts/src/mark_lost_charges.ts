import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";

// An order whose charge was lost: a machine that loses its power can keep
// the order and lose the server's record of the worker it asked for
// (docs/internal/decision-wal-dispatch-crash.md). No worker runs then and
// no action is told, so the order would stay `charging`, and nobody could
// cancel, complete or retry it.
//
// It is marked `unknown`, as when the worker gives no answer
// (payment_failed.ts): the card may have been charged. Nothing is charged
// from here. The order's page offers to try again, and a person's retry
// sends the same key, so a charge that went through is not made twice.
//
// Why an hour: a charge still on its way must not be taken for lost. Each
// worker has 16 places, and runs to its timeout at most: 30 seconds for a
// charge and for an email, two minutes for an image. One process that ran
// all 48 one after another would need 48 minutes. Should a charge answer
// later all the same, payment_charged still takes it.
//
// A run marks at most 16, the oldest first, and the next a minute later
// takes the rest: what one handle may write is bounded (21 writes).
const lost_after_ms = 60 * 60 * 1000;

// [cron] .mark_lost_charges
// every 1m

// [prefetch] .mark_lost_charges
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    lost: db.queryAll(
      `SELECT id FROM orders
       WHERE payment_status = 'charging' AND charge_asked_at_ms <= ?1
       ORDER BY charge_asked_at_ms, id
       LIMIT 16`,
      [ctx.now - lost_after_ms],
    ),
  };
}

// [handle] .mark_lost_charges
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const order of ctx.prefetched.lost) {
    db.execute("UPDATE orders SET payment_status = 'unknown' WHERE id = ?1", [order.id]).expectRows(1);
  }
  return "ok";
}
