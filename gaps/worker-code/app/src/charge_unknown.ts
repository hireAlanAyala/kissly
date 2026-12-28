import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .charge_unknown
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { payment: db.query("SELECT state FROM payments WHERE id = ?1", [ctx.id]) };
}

// [handle] .charge_unknown
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.payment?.state !== "asking") return "ok";
  db.execute("UPDATE payments SET state = 'unknown' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
