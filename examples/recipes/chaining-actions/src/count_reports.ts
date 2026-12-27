import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// [route] .count_reports
// match GET /reports
export function route(_req: RouteRequest): RouteResult | null {
  return {};
}

// [prefetch] .count_reports
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { reports: db.query("SELECT count(*) AS count FROM reports", []) };
}

// [handle] .count_reports
export function handle(): string {
  return "ok";
}

// [render] .count_reports
export function render(ctx: RenderContext, page: Page): void {
  page.html(`<p id="count">Reports: ${ctx.prefetched.reports?.count}</p>`, {});
}
