// How a worker's run ends: by the action it names, or, when it names
// none, as a run that failed.

import type {
  HandleContext, PrefetchContext, PrefetchDb, WorkerContext, WriteDb,
} from "kissly";
import { action } from "kissly";

// [worker] .end_run
// timeout 30s
// failed .run_failed
export async function end_run(ctx: WorkerContext<{ at: string; text: string }>) {
  if (ctx.data.at === "unsaid") return;
  action.run_ended(ctx.id, { text: ctx.data.text });
}

// [prefetch] .run_ended
export function ended_prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {};
}

// [handle] .run_ended
export function ended_handle(ctx: HandleContext, db: WriteDb) {
  return "ok";
}

// [prefetch] .run_failed
export function failed_prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {};
}

// [handle] .run_failed
export function failed_handle(ctx: HandleContext, db: WriteDb) {
  return "ok";
}
