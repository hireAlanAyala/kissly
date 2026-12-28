import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { card } from "./card.js";

// A yes and a no are passed on. Any other answer is not a no: the worker
// fails, and the payment is unknown until somebody asks again.

// [worker] .charge_card
// timeout 30s
// failed .charge_unknown
export async function charge_card(ctx: WorkerContext) {
  const answer = await card.charge(ctx.data.card);
  if (answer.status === "succeeded") {
    action.charge_answered(ctx.id, { state: "paid" });
  } else if (answer.status === "declined") {
    action.charge_answered(ctx.id, { state: "refused" });
  } else {
    throw new Error("the card company said neither yes nor no: " + answer.status);
  }
}
