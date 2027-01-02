//! A cron: the items are counted, every second.

use kissly::prelude::*;

struct CountRow {
    items: i64,
}

pub struct Prefetched {
    count: Option<CountRow>,
}

pub enum Status {
    Ok,
}

// [cron] .count_items
// every 1s

// [prefetch] .count_items
pub fn prefetch(_: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        count: db.query("SELECT COUNT(*) AS items FROM items", params![]),
    }
}

// [handle] .count_items
pub fn handle(ctx: &HandleCtx<NoData, Prefetched>, db: &mut WriteDb) -> Status {
    let items = ctx.prefetched.count.as_ref().map_or(0, |row| row.items);
    db.execute(
        "INSERT INTO sweeps (at, items) VALUES (?1, ?2)",
        params![ctx.now, items],
        Written::default(),
    );
    Status::Ok
}
