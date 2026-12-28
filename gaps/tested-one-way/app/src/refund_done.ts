import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .refund_done
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { booking: db.query("SELECT refund FROM bookings WHERE id = ?1", [ctx.id]) };
}

// [handle] .refund_done
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.booking?.refund !== "asking") return "ok";
  db.execute("UPDATE bookings SET refund = 'done' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
