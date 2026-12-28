import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";

// A mail that did not go out is due again, and the cron tries it again.

// [prefetch] .mail_failed
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { mail: db.query("SELECT state FROM mails WHERE id = ?1", [ctx.id]) };
}

// [handle] .mail_failed
export function handle(ctx: HandleContext, db: WriteDb): string {
  if (ctx.prefetched.mail?.state !== "sending") return "ok";
  db.execute("UPDATE mails SET state = 'due' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}
