//! Every item. The test gives this file the line ends Windows writes: its
//! SQL is written over several lines, in a plain text and in a raw one.

use kissly::prelude::*;

struct ItemRow {
    cents: i64,
}

struct TotalRow {
    cents: i64,
}

pub struct Prefetched {
    items: Vec<ItemRow>,
    total: Option<TotalRow>,
}

pub enum Status {
    Ok,
}

// [route] .list_items
// match GET /items
pub fn route(_: &Request) -> Option<NoData> {
    Some(NoData)
}

// [prefetch] .list_items
pub fn prefetch(_: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        items: db.query_all(
            "SELECT cents
             FROM items
             ORDER BY cents, id LIMIT 9",
            params![],
        ),
        total: db.query(
            r#"SELECT COALESCE(SUM(cents), 0) AS "cents"
             FROM items"#,
            params![],
        ),
    }
}

// [handle] .list_items
pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}

// [render] .list_items
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let items: Vec<Html> = ctx.prefetched.items.iter().map(|row| html![row.cents, " "]).collect();
    let total = ctx.prefetched.total.as_ref().map_or(0, |row| row.cents);
    page.html(html!["<p id=\"items\">", items, "total=", total, "</p>"], Place::Ids);
}
