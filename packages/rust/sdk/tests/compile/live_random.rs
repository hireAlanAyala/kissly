// expect: 8: error[E0609]: no field `random` on type `&kissly::LiveHandleCtx<kissly::NoData, ()>`
// expect: 12: error[E0609]: no field `now` on type `&kissly::LivePrefetchCtx<kissly::NoData>`
// Nor random.
use kissly::prelude::*;

pub fn handle(ctx: &LiveHandleCtx<NoData, ()>, db: &mut WriteDb) {
    let sql = "INSERT INTO seen (id) VALUES (?1)";
    db.execute(sql, params![ctx.random.id("seen")], Written::default());
}

pub fn prefetch(ctx: &LivePrefetchCtx<NoData>, _: &mut PrefetchDb) -> i64 {
    ctx.now
}
