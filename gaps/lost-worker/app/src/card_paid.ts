import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .card_paid
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { payment: db.query("SELECT state FROM payments WHERE id = ?1", [ctx.id]) };
}

// [handle] .card_paid
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.payment || ctx.prefetched.payment.state === "paid") return "ok";
  db.execute("UPDATE payments SET state = 'paid' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
