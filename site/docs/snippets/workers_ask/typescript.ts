// [handle] .share_todo
export function handle(ctx, db) {
  db.execute("INSERT INTO shares (todo, email) VALUES (?1, ?2)",
    [ctx.id, ctx.data.email], {});
  worker.send_share_email(ctx.id, { to: ctx.data.email });
  return "ok";
}
