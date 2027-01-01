// [handle] .add_todo
pub fn handle(ctx: &HandleCtx, db: &mut WriteDb) -> Status {  // ← saves
    if ctx.prefetched.same.is_some() { return Status::Taken; }
    db.execute("INSERT INTO todos (title) VALUES (?1)", &ctx.data.title);
    Status::Ok
}
