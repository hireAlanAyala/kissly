import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";

// An offer lasts two minutes. The cron ends it, and may run a moment
// late: so this asks the clock too.

// [route] .accept
// match POST /waits/:id/accept
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .accept
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { wait: db.query("SELECT state, ends_at FROM waits WHERE id = ?1", [ctx.id]) };
}

// [handle] .accept
export function handle(ctx: HandleContext, db: WriteDb): string {
  const wait = ctx.prefetched.wait;
  if (!wait) return "not_found";
  if (wait.state !== "offered") return "not_offered";
  if (ctx.now >= wait.ends_at) return "offer_over";
  db.execute("UPDATE waits SET state = 'accepted' WHERE id = ?1", [ctx.id]).expectRows(1);
  return "ok";
}

// [render] .accept
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok": page.html(`<p id="wait">The time is yours.</p>`, {}); return;
    case "not_found": page.html(`<p id="wait">You did not ask for this time.</p>`, {}); return;
    case "not_offered": page.html(`<p id="wait">The time is not on offer to you.</p>`, {}); return;
    case "offer_over": page.html(`<p id="wait">The offer is over.</p>`, {}); return;
  }
  throw new Error("unreachable: " + ctx.status);
}
