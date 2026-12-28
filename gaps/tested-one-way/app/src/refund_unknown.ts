import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .refund_unknown
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT refund FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .refund_unknown
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking?.refund !== "asking") return "ok";
  db.execute("UPDATE bookings SET refund = 'unknown' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
