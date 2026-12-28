import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { card } from "./card.js";

// [worker] .charge_card
// timeout 30s
// failed .charge_unknown
export async function charge_card(ctx: WorkerContext) {
  await card.charge(ctx.data.amount);
  action.charge_paid(ctx.id, {});
}
