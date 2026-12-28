import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";
import { ai } from "./ai.js";

// [worker] .summarize
// timeout 30s
// failed .summary_failed
export async function summarize(ctx: WorkerContext) {
  const summary = await ai.summarize(ctx.data.text);
  action.summary_ready(ctx.id, { summary });
}
