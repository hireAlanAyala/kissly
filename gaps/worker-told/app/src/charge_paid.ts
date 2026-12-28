import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .charge_paid
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT payment FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .charge_paid
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (!ctx.prefetched.booking) return "ok";
  db.execute("UPDATE bookings SET payment = 'paid' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
