import type { HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .report_failed
export function prefetch() {
  return {};
}

// [handle] .report_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("UPDATE reports SET status = 'failed' WHERE id = ?1", [ctx.id])
    .expectRows(1);
  return "ok";
}
