// [route] .add_todo
// match POST /todos
export function route(req) {
  const { title } = JSON.parse(req.body);
  if (typeof title !== "string") return null;
  return { data: { title } };
}

// [prefetch] .add_todo
export function prefetch(ctx, db) {
  return {
    same: db.query("SELECT id FROM todos WHERE title = ?1",
      [ctx.data.title]),
  };
}

// [handle] .add_todo
export function handle(ctx, db) {
  if (ctx.prefetched.same) return "taken";
  db.execute("INSERT INTO todos (title) VALUES (?1)",
    [ctx.data.title], {});
  return "ok";
}

// [render] .add_todo
export function render(ctx, page) {
  switch (ctx.status) {
    case "ok":
      page.html(`<p id="answer">Added.</p>`, {});
      return;
    case "taken":
      page.html(`<p id="answer">
        That todo is already on your list.</p>`, {});
      return;
  }
}
