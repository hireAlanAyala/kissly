import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .charge_unknown
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT payment FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .charge_unknown
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking?.payment !== "charging") return "ok";
  db.execute("UPDATE bookings SET payment = 'unknown' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
