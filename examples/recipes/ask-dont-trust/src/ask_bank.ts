import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { bank } from "./bank.js";

// [worker] .ask_bank
// timeout 30s
// failed .bank_silent
export async function ask_bank(ctx: WorkerContext) {
  const answer = await bank.get(ctx.data.charge);
  action.payment_answered(ctx.id, answer);
}
