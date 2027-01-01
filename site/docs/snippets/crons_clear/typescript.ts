// [cron] .clear_done_todos
// every 24h

// [prefetch] .clear_done_todos
export function prefetch(ctx, db) {
  return {
    done: db.queryAll(`SELECT id FROM todos
      WHERE done = 1 LIMIT 100`, []),
  };
}

// [handle] .clear_done_todos
export function handle(ctx, db) {
  for (const todo of ctx.prefetched.done) {
    db.execute("DELETE FROM todos WHERE id = ?1", [todo.id], { rows: 1 });
  }
  return "ok";
}
