import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// [prefetch] .mail_sent
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { mail: db.query("SELECT state FROM mails WHERE id = ?1", [ctx.id]) };
}

// [handle] .mail_sent
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.mail?.state !== "sending") return "ok";
  db.execute("UPDATE mails SET state = 'sent' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
