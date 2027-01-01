//! A worker that prices an item, and the action it names.

use kissly::prelude::*;

use crate::action;
use crate::priced::Priced;

pub struct Price {
    pub per_letter: i64,
    pub length: i64,
}

struct ItemRow {
    name: String,
}

// [worker] .price_item
// timeout 30s
// failed .price_failed
pub fn price_item(ctx: &WorkerCtx<Price>, db: &mut WorkerDb) -> Result<Named, RunFailed> {
    // What the build read of `// timeout` is what the run is told.
    assert!(ctx.timeout_ms == 30_000);
    // A query that did not run, or a stopped run, fails the run here.
    let found = db.query::<ItemRow>("SELECT name FROM items WHERE id = ?1", params![ctx.id])?;
    let Some(item) = found else {
        // The item is gone: the action is told so, by a price of no name.
        let gone = Priced { cents: 0, name: String::new() };
        return Ok(Named::action(action::priced, ctx.id, gone));
    };
    assert!(item.name.len() as i64 == ctx.data.length);
    if item.name == "broken" {
        return Err(format!("no price for {}", item.name).into());
    }
    if item.name == "loop" {
        for _ in 0..100 {
            _ = db.query_all::<ItemRow>("SELECT name FROM items LIMIT 3", params![]);
        }
    }
    let cents = ctx.data.per_letter * ctx.data.length;
    Ok(Named::action(action::priced, ctx.id, Priced { cents, name: item.name }))
}
