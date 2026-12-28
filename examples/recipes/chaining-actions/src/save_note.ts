import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "tigerweb-node";
import { worker } from "tigerweb-node";

// [route] .save_note
// match POST /notes/:id
export function route(req: RouteRequest) {
  const { text } = JSON.parse(req.body);
  if (typeof text !== "string") return null;
  // Pasted text can hold control characters, which no page may.
  const clean = text.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f]/g, " ");
  return { id: req.params.id, data: { text: clean } };
}

// [prefetch] .save_note
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    note: db.query("SELECT id FROM notes WHERE id = ?1", [ctx.id]),
  };
}

// [handle] .save_note
export function handle(ctx: HandleContext, db: WriteDb) {
  if (ctx.prefetched.note) return "ok"; // saved already
  const { text } = ctx.data;
  db.execute(`INSERT INTO notes (id, text, status)
    VALUES (?1, ?2, 'summarizing')`, [ctx.id, text]).expectRows(1);
  worker.summarize(ctx.id, { text });
  return "ok";
}

// [render] .save_note
export function render(ctx: RenderContext, page: Page) {
  page.sig({ message: "Saved." });
}
