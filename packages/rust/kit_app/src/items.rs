//! One item, read by its id.

use kissly::prelude::*;

struct ItemRow {
    #[allow(dead_code)]
    name: String,
    #[allow(dead_code)]
    price_cents: u32,
    #[allow(dead_code)]
    weight: Option<f64>,
    sold_out: i64,
}

pub struct Prefetched {
    item: Option<ItemRow>,
}

pub enum Status {
    Ok,
    NotFound,
}

// [route] .get_item
// match GET /items/:id
pub fn route(req: &Request) -> Option<Routed<NoData>> {
    Some(Routed::new(NoData).id(req.param("id")?))
}

// [prefetch] .get_item
pub fn prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        item: db.query(
            "SELECT name, price_cents, weight, sold_out FROM items WHERE id = ?1",
            params![ctx.id],
        ),
    }
}

// [handle] .get_item
pub fn handle(ctx: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    if ctx.prefetched.item.is_none() {
        return Status::NotFound;
    }
    Status::Ok
}

// [render] .get_item
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let markup = match (&ctx.status, &ctx.prefetched.item) {
        (Status::Ok, Some(item)) if item.sold_out != 0 => html!["<p>Sold out</p>"],
        (Status::Ok, _) => html!["<p>For sale</p>"],
        (Status::NotFound, _) => html!["<p>That item is not there.</p>"],
    };
    page.html(markup, Place::default());
}
