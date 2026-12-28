import type { PrefetchContext, PrefetchDb, RenderContext, Page } from "tigerweb-node";

// [route] .list_notes
// match GET /notes
export function route() {
  return {};
}

// [prefetch] .list_notes
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    notes: db.queryAll(`SELECT text FROM notes
      ORDER BY rowid DESC LIMIT 20`, []),
  };
}

// [handle] .list_notes
export function handle() {
  return "ok";
}

// [render] .list_notes
export function render(ctx: RenderContext, page: Page) {
  const items = ctx.prefetched.notes
    .map((note: any) => `<li>${note.text}</li>`);
  page.html(`<ul id="notes">${items.join("")}</ul>`, {});
}
