import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { card } from "./card.js";

// [worker] .ask_card
// timeout 30s
// failed .card_silent
export async function ask_card(ctx: WorkerContext) {
  await card.charge(ctx.data.key);
  action.card_paid(ctx.id, {});
}
