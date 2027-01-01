import type { RouteRequest, RouteResult, PrefetchContext, PrefetchDb, HandleContext, WriteDb, RenderContext, Page } from "kissly";

// [route] .start_list
// match POST /lists/:id
export function route(req: RouteRequest): RouteResult | null {
  let sent;
  try { sent = JSON.parse(req.body); } catch { return null; }
  const { lines } = sent ?? {};
  // Pasted text can carry a control character, which no page may hold.
  const text = String(lines ?? "").replace(/[\x00-\x09\x0b-\x1f\x7f]/g, " ");
  return { id: req.params.id, data: { lines: text } };
}

// [prefetch] .start_list
export function prefetch(ctx: PrefetchContext, db: PrefetchDb) {
  return {
    started: db.query("SELECT id FROM tasks WHERE list_id = ?1 LIMIT 1", [ctx.id]),
  };
}

// [handle] .start_list
export function handle(ctx: HandleContext, db: WriteDb): string {
  const lines: string[] = ctx.data.lines.split("\n");
  const names = lines.map((line) => line.trim()).filter((line) => line !== "");
  if (ctx.prefetched.started) return "ok";
  if (names.length === 0) return "empty";
  if (names.length > 30) return "too_many";
  if (names.some((name) => name.length > 60)) return "name_too_long";
  const tasks = names.map((name, place) => ({ id: ctx.random.id(`task ${place}`), name }));
  db.execute(
    `INSERT INTO tasks (id, list_id, place, name)
     SELECT value ->> 'id', ?1, key, value ->> 'name' FROM json_each(?2)`,
    [ctx.id, JSON.stringify(tasks)],
    { rows: "any" },
  );
  return "ok";
}

// [render] .start_list
export function render(ctx: RenderContext, page: Page): void {
  switch (ctx.status) {
    case "ok":
      page.run("location.assign(url)", { url: `/lists/${ctx.id}` });
      return;
    case "empty":
      page.sig({ message: "Write a task first." });
      return;
    case "too_many":
      page.sig({ message: "A list holds 30 tasks." });
      return;
    case "name_too_long":
      page.sig({ message: "A task is at most 60 characters." });
      return;
  }
}
