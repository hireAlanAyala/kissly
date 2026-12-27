import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// [route] .report_status
// match GET /reports/:id/status
// live
export function route(req: RouteRequest): RouteResult | null {
  return { id: req.params.id };
}

// [prefetch] .report_status
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { report: db.query("SELECT status FROM reports WHERE id = ?1", [ctx.id]) };
}

// [handle] .report_status
export function handle(): string {
  return "ok";
}

// [render] .report_status
export function render(ctx: RenderContext, page: Page): void {
  const show: Record<string, string> = {
    none: ``,
    working: `<progress></progress>`,
    ready: `Your report is ready.`,
    failed: `That did not work. Try again.`,
  };
  const status = ctx.prefetched.report?.status ?? "none";
  page.html(`<p id="report">${show[status]}</p>`, {});
}
