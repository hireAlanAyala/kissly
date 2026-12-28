import type { PrefetchContext, PrefetchDb, HandleContext, WriteDb } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [cron] .send_mails
// every 30s

// [prefetch] .send_mails
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { due: db.queryAll("SELECT id FROM mails WHERE state = 'due' ORDER BY id LIMIT 4", []) };
}

// [handle] .send_mails
export function handle(ctx: HandleContext, db: WriteDb): string {
  for (const mail of ctx.prefetched.due) {
    db.execute("UPDATE mails SET state = 'sending' WHERE id = ?1", [mail.id]).expectRows(1);
    worker.send_mail(mail.id, { about: "held" });
  }
  return "ok";
}
