import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .payment_answered
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    order: db.query("SELECT payment FROM orders WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .payment_answered
export function handle(ctx: HandleContext, db: WriteDb) {
  if (ctx.prefetched.order?.payment !== "charging") return "settled";
  const known: Record<string, string> = { succeeded: "paid", declined: "declined" };
  const payment = known[ctx.data.status];
  if (!payment) return "still_open";
  db.execute("UPDATE orders SET payment = ?2 WHERE id = ?1",
    [ctx.id, payment]).expectRows(1);
  return "ok";
}
