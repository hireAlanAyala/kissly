//! Keeps an item. A field of its data has one of Rust's own words for its
//! name, and its reads are written in another order than their struct's.

use kissly::prelude::*;

pub struct NewItem {
    r#type: String,
    cents: i64,
}

struct SameRow {
    id: Id,
}

struct CountRow {
    count: i64,
}

pub struct Prefetched {
    same: Option<SameRow>,
    alike: Option<CountRow>,
}

pub enum Status {
    Ok,
    Taken,
}

// [route] .add_item
// An item is kept at its own address.
// match POST /items/:id
/// The item that the body says.
///
/// # Nothing
/// Of a body with no `type` or no `cents`.
pub fn route(req: &Request) -> Option<Routed<NewItem>> {
    let body = req.json()?;
    let r#type = body.text("type")?.to_owned();
    let cents = body.get("cents")?.i64()?;
    Some(Routed::new(NewItem { r#type, cents }).id(req.param("id")?))
}

// Two trips: the server does not know where `type` is from.

// [prefetch] .add_item
pub fn prefetch(ctx: &PrefetchCtx<NewItem>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        alike: db.query(
            "SELECT COUNT(*) AS count FROM items WHERE type = ?1",
            params![ctx.data.r#type],
        ),
        same: db.query("SELECT id FROM items WHERE id = ?1", params![ctx.id]),
    }
}

// [handle] .add_item
/* Once: the same item
 * sent again is taken. */
pub fn handle(ctx: &HandleCtx<NewItem, Prefetched>, db: &mut WriteDb) -> Status {
    let id = ctx.id.expect("the route gives an id");
    if let Some(same) = &ctx.prefetched.same {
        assert!(same.id == id);
        return Status::Taken;
    }
    db.execute(
        "INSERT INTO items (id, type, cents) VALUES (?1, ?2, ?3)",
        params![id, ctx.data.r#type, ctx.data.cents],
        Written::default(),
    );
    Status::Ok
}

// [render] .add_item
pub fn render(ctx: &RenderCtx<NewItem, Prefetched, Status>, page: &mut Page) {
    let alike = ctx.prefetched.alike.as_ref().map_or(0, |row| row.count);
    let said = match ctx.status {
        Status::Ok => "added",
        Status::Taken => "taken",
    };
    page.html(html!["<p id=\"said\">", said, " alike=", alike, "</p>"], Place::Ids);
}
