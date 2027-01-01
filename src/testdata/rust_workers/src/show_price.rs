//! An item's price as its worker left it, and whether the cron has run.

use kissly::prelude::*;

struct PriceRow {
    cents: i64,
    words: String,
}

struct SweepRow {
    #[allow(dead_code)]
    at: i64,
}

pub struct Prefetched {
    price: Option<PriceRow>,
    sweep: Option<SweepRow>,
}

pub enum Status {
    Ok,
}

// [route] .show_price
// match GET /prices/:id
pub fn route(req: &Request) -> Option<Routed<NoData>> {
    Some(Routed::new(NoData).id(req.param("id")?))
}

// [prefetch] .show_price
pub fn prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        price: db.query("SELECT cents, words FROM prices WHERE id = ?1", params![ctx.id]),
        sweep: db.query("SELECT at FROM sweeps ORDER BY at LIMIT 1", params![]),
    }
}

// [handle] .show_price
pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}

// [render] .show_price
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let swept = if ctx.prefetched.sweep.is_some() { "yes" } else { "no" };
    let markup = match &ctx.prefetched.price {
        Some(price) => html![
            "<p id=\"price\">cents=",
            price.cents,
            " swept=",
            swept,
            " words=",
            price.words,
            "</p>"
        ],
        None => html!["<p id=\"price\">none swept=", swept, "</p>"],
    };
    page.html(markup, Place::default());
}
