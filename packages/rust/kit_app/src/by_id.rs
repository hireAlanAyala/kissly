//! An action whose route returns, as its id, whatever text its request
//! holds: the kit asks what an adapter does with an id that is not one.

use kissly::prelude::*;

struct ItemRow {
    #[allow(dead_code)]
    name: String,
}

pub struct Prefetched {
    #[allow(dead_code)]
    item: Option<ItemRow>,
}

pub enum Status {
    Ok,
}

// [route] .by_id
// match POST /by-id
pub fn route(req: &Request) -> Option<Routed<NoData>> {
    let body = req.json()?;
    Some(Routed::new(NoData).id(body.text("id")?))
}

// [prefetch] .by_id
pub fn prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched { item: db.query("SELECT name FROM items WHERE id = ?1", params![ctx.id]) }
}

// [handle] .by_id
pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}

// [render] .by_id
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => page.sig(&[("id", ctx.id.into())]),
    }
}
