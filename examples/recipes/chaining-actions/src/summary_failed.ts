import type { HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .summary_failed
export function prefetch() {
  return {};
}

// [handle] .summary_failed
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute("UPDATE notes SET status = 'failed' WHERE id = ?1",
    [ctx.id]).expectRows(1);
  return "ok";
}
