import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .charge_answered
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { payment: db.query("SELECT state FROM payments WHERE id = ?1", [ctx.id]) };
}

// [handle] .charge_answered
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.payment?.state !== "asking") return "ok";
  const state = ctx.data.state === "paid" ? "paid" : "refused";
  db.execute("UPDATE payments SET state = ?2 WHERE id = ?1", [ctx.id, state]).expectRows(1);
  return "ok";
}
