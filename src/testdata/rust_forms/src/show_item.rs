//! An item and those that cost more: its reads are written in another order
//! than their struct's, in one trip, and none of its statuses is `Ok`. The
//! file holds a second action, whose name is the first's and a word more.

use kissly::prelude::*;

struct ItemRow {
    r#type: String,
    cents: i64,
}

pub struct Prefetched {
    item: Option<ItemRow>,
    dear: Vec<ItemRow>,
}

pub enum Status {
    Found,
    Missing,
}

// [route] .show_item
// match GET /items/:id
pub fn route(req: &Request) -> Option<Routed<NoData>> {
    Some(Routed::new(NoData).id(req.param("id")?))
}

// [prefetch] .show_item
pub fn prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        dear: db.query_all(
            "SELECT type, cents FROM items WHERE cents > 100 ORDER BY cents LIMIT 9",
            params![],
        ),
        item: db.query("SELECT type, cents FROM items WHERE id = ?1", params![ctx.id]),
    }
}

// [handle] .show_item
pub fn handle(ctx: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    if ctx.prefetched.item.is_some() { Status::Found } else { Status::Missing }
}

// [render] .show_item
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let Some(item) = &ctx.prefetched.item else {
        assert!(matches!(ctx.status, Status::Missing));
        return page.html(html!["<p id=\"item\">none</p>"], Place::Ids);
    };
    // Two on one line: their line is in the table of assertions once.
    assert!(item.cents >= 0); assert!(!item.r#type.is_empty());
    let dear: Vec<Html> = ctx.prefetched.dear.iter().map(|row| html![" ", row.r#type]).collect();
    page.html(html!["<p id=\"item\">", item.r#type, " dear:", dear, "</p>"], Place::Ids);
}

// [route] .show_item_status
// match GET /items/:id/status
pub fn status_route(req: &Request) -> Option<Routed<NoData>> {
    route(req)
}

// [prefetch] .show_item_status
pub fn status_prefetch(ctx: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        dear: db.query_all("SELECT type, cents FROM items LIMIT 9", params![]),
        item: db.query("SELECT type, cents FROM items WHERE id = ?1", params![ctx.id]),
    }
}

// [handle] .show_item_status
pub fn status_handle(ctx: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    if ctx.prefetched.item.is_some() { Status::Found } else { Status::Missing }
}

// [render] .show_item_status
pub fn status_render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let said = match ctx.status {
        Status::Found => "found",
        Status::Missing => "missing",
    };
    page.html(html!["<p id=\"status\">", said, "</p>"], Place::Ids);
}
