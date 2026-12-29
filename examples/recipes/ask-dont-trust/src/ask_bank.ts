import type { WorkerContext } from "kissly";
import { action } from "kissly";
import { bank } from "./bank.js";

// [worker] .ask_bank
// timeout 30s
// failed .bank_silent
export async function ask_bank(ctx: WorkerContext) {
  const answer = await bank.get(ctx.data.charge);
  action.payment_answered(ctx.id, answer);
}
