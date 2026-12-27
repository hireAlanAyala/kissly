import type { RouteRequest, PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// [route] .note_summary
// match GET /notes/:id/summary
// live
export function route(req: RouteRequest) {
  return { id: req.params.id };
}

// [prefetch] .note_summary
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    note: db.query(`SELECT status, summary FROM notes
      WHERE id = ?1`, [ctx.id]),
  };
}

// [handle] .note_summary
export function handle() {
  return "ok";
}

// [render] .note_summary
export function render(ctx: RenderContext, page: Page) {
  const { note } = ctx.prefetched;
  const show: Record<string, string> = {
    summarizing: `<progress></progress>`,
    ready: note?.summary,
    failed: `Couldn't summarize.`,
  };
  page.html(`<p id="summary">${show[note?.status] ?? ""}</p>`, {});
}
