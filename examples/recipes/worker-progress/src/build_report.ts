import type { WorkerContext } from "tigerweb-node";
import { action } from "tigerweb-node";

// [worker] .build_report
// timeout 30s
// failed .report_failed
export async function build_report(ctx: WorkerContext<{}>) {
  await new Promise((done) => setTimeout(done, 3000)); // the slow work
  action.report_ready(ctx.id, {});
}
