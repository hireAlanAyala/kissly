// [handle] .add_todo
export function handle(ctx, db) {
  if (ctx.prefetched.same) return "taken";
  db.execute("INSERT INTO todos (title) VALUES (?1)",
    [ctx.data.title], {});
  return "ok";
}
