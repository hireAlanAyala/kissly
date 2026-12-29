import type { HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .photo_ready
export function prefetch() {
  return {};
}

// [handle] .photo_ready
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute("UPDATE photos SET small = ?2, status = 'ready' WHERE id = ?1", [ctx.id, ctx.packs.small.name]).expectRows(1);
  return "ok";
}
