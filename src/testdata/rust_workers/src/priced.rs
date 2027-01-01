//! The action `price_item` names when it has a price: the price is kept.

use kissly::prelude::*;

pub struct Priced {
    pub cents: i64,
    pub name: String,
}

struct ExistingRow {
    cents: i64,
}

pub struct Prefetched {
    existing: Option<ExistingRow>,
}

pub enum Status {
    Ok,
    AlreadyPriced,
    ItemGone,
}

// [prefetch] .priced
pub fn prefetch(ctx: &PrefetchCtx<Priced>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        existing: db.query("SELECT cents FROM prices WHERE id = ?1", params![ctx.id]),
    }
}

// [handle] .priced
pub fn handle(ctx: &HandleCtx<Priced, Prefetched>, db: &mut WriteDb) -> Submitted<Status> {
    if ctx.data.name.is_empty() {
        return Submitted::new(Status::ItemGone);
    }
    if let Some(existing) = &ctx.prefetched.existing {
        assert!(existing.cents > 0);
        return Submitted::new(Status::AlreadyPriced);
    }
    let id = ctx.id.expect("the worker names an id");
    db.execute(
        "INSERT INTO prices (id, cents, words) VALUES (?1, ?2, ?3)",
        params![id, ctx.data.cents, ctx.data.name],
        Written::default(),
    );
    Submitted::new(Status::Ok)
}
