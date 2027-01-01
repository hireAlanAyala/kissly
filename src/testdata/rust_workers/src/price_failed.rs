//! The action of a run of `price_item` that failed: why is kept as the price's words.

use kissly::prelude::*;

/// What the server says of a run that failed.
pub struct Failed {
    pub worker: String,
    pub ended: String,
    pub reason: String,
    pub data: Asked,
    pub named: Option<Unsaved>,
}

pub struct Asked {
    pub per_letter: i64,
    pub length: i64,
}

pub struct Unsaved {
    pub operation: String,
    pub id: Id,
    pub data: Priced,
}

pub struct Priced {
    pub cents: i64,
    pub name: String,
}

pub struct Prefetched {}

pub enum Status {
    Ok,
}

// [prefetch] .price_failed
pub fn prefetch(_: &PrefetchCtx<Failed>, _: &mut PrefetchDb) -> Prefetched {
    Prefetched {}
}

// [handle] .price_failed
pub fn handle(ctx: &HandleCtx<Failed, Prefetched>, db: &mut WriteDb) -> Status {
    let id = ctx.id.expect("the worker was given an id");
    db.execute(
        "INSERT INTO prices (id, cents, words) VALUES (?1, 0, ?2)",
        params![id, format!("{}: {}", ctx.data.ended, ctx.data.reason)],
        Written::default(),
    );
    Status::Ok
}
