import type { HandleContext, WriteDb } from "kissly";

// [prefetch] .photo_failed
export function prefetch() {
  return {};
}

// [handle] .photo_failed
export function handle(ctx: HandleContext, db: WriteDb) {
  db.execute("UPDATE photos SET status = 'failed' WHERE id = ?1", [ctx.id], { rows: 1 });
  return "ok";
}
