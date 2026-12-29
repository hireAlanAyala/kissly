import type { WorkerContext } from "kissly";
import { action } from "kissly";
import { card } from "./card.js";

// [worker] .refund_card
// timeout 30s
// failed .refund_unknown
export async function refund_card(ctx: WorkerContext) {
  await card.refund(ctx.data.amount);
  action.refund_done(ctx.id, {});
}
