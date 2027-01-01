// [prefetch] .add_todo
pub fn prefetch(ctx: &PrefetchCtx, db: &PrefetchDb) -> Prefetched {
    Prefetched { same: db.query("SELECT id FROM todos WHERE title = ?1", &ctx.data.title) }
}
