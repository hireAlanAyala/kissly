import type { RouteRequest, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .add_contract
// match POST /contracts/:id
export function route(req: RouteRequest) {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  return { id: req.params.id, data: sent };
}

// [prefetch] .add_contract
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return { before: db.query("SELECT id FROM contracts WHERE id = ?1", [ctx.id]) };
}

// [handle] .add_contract
export function handle(ctx: HandleContext, db: WriteDb) {
  const file = ctx.packs.file;
  if (!file || file.public || file.kind !== "pdf") return "not_a_pdf";
  if (ctx.prefetched.before) return "ok"; // The same call, arriving twice.
  db.execute("INSERT INTO contracts (id, visitor, file) VALUES (?1, ?2, ?3)", [ctx.id, ctx.visitor, file.name]).expectRows(1);
  return "ok";
}

// [render] .add_contract
export function render(ctx: RenderContext, page: Page) {
  switch (ctx.status) {
    case "ok":
      page.sig({ message: "Contract added." });
      return;
    case "not_a_pdf":
      page.sig({ message: "Choose a PDF." });
      return;
  }
}
