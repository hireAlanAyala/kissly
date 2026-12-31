// The provider declined the charge: named by the charge_payment worker,
// action.payment_declined(order_id, { key, reason }). A decline is the
// worker's answer, not a failure: the outcome is known, and the order's
// page offers to try again, as a new attempt (retry_payment.ts).
//
// It is the answer to one attempt, the one of its `key`, and is `ignored`
// when the order has gone on to another. A machine that loses its power can
// keep a retry's writes and lose the log's word of them; the next start then
// runs the attempt before it to its end again. Taken for the new attempt's
// answer, that old decline would say that nothing was charged, and the next
// retry would be a third attempt, with a new key: a second charge
// (tests/late_decline.test).

import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "kissly";
import { assert } from "kissly";

// [prefetch] .payment_declined
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { order: db.query("SELECT payment_status, charge_key FROM orders WHERE id = ?1", [ctx.id]) };
}

// [handle] .payment_declined
export function handle(ctx: HandleContext, db: WriteDb): string {
  const order = ctx.prefetched.order;
  // An order is never deleted.
  assert(order !== null);
  if (order.payment_status !== "charging") return "ignored";
  if (order.charge_key !== ctx.data.key) return "ignored";
  db.execute("UPDATE orders SET payment_status = 'declined' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
