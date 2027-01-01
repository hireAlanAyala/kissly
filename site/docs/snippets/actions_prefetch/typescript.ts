// [prefetch] .add_todo
export function prefetch(ctx, db) {
  return {
    same: db.query("SELECT id FROM todos WHERE title = ?1",
      [ctx.data.title]),
  };
}
