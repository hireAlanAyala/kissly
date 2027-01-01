// [handle] .share_todo
pub fn handle(ctx: &HandleCtx, db: &mut WriteDb) -> Status {
    db.execute("INSERT INTO shares (todo, email) VALUES (?1, ?2)", (ctx.id, &ctx.data.email));
    worker::send_share_email(ctx.id, ShareEmail { to: ctx.data.email.clone() });
    Status::Ok
}
