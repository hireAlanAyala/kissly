import type { HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .summary_ready
export function prefetch() {
  return {};
}

// [handle] .summary_ready
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute(`UPDATE notes SET status = 'ready', summary = ?2
    WHERE id = ?1`, [ctx.id, ctx.data.summary]).expectRows(1);
  return "ok";
}
