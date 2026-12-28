import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { card } from "./card.js";

// [worker] .refund_card
// timeout 30s
// failed .refund_unknown
export async function refund_card(ctx: WorkerContext) {
  await card.refund(ctx.data.amount);
  action.refund_done(ctx.id, {});
}
