// [handle] .add_todo
export function handle(ctx, db) {  // ← saves
  if (ctx.prefetched.same) return "taken";
  db.execute("INSERT INTO todos (title) VALUES (?1)",
    [ctx.data.title], {});
  return "ok";
}
