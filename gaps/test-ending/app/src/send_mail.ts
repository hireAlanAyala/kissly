import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { mailer } from "./mailer.js";

// [worker] .send_mail
// timeout 20s
// failed .mail_failed
export async function send_mail(ctx: WorkerContext) {
  await mailer.send(ctx.data.about);
  action.mail_sent(ctx.id, {});
}
