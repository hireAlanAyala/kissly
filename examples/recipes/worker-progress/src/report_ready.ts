import type { HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .report_ready
export function prefetch() {
  return {};
}

// [handle] .report_ready
export function handle(ctx: HandleContext, db: WriteDb): string {
  db.execute("UPDATE reports SET status = 'ready' WHERE id = ?1", [ctx.id])
    .expectRows(1);
  return "ok";
}
