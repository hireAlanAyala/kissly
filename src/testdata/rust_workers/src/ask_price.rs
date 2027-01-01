//! A request that keeps an item and asks a worker for its price.

use kissly::prelude::*;

use crate::price_item::Price;
use crate::worker;

pub struct Asked {
    name: String,
}

struct ExistingRow {
    #[allow(dead_code)]
    id: Id,
}

pub struct Prefetched {
    existing: Option<ExistingRow>,
}

pub enum Status {
    Ok,
    NoId,
    NameRefused,
    Already,
}

// [route] .ask_price
// match POST /prices/:id
pub fn route(req: &Request) -> Option<Routed<Asked>> {
    let body = req.json()?;
    // A control character is in no page.
    let name: String = body
        .text("name")?
        .chars()
        .map(|char| if char.is_control() { ' ' } else { char })
        .collect();
    Some(Routed::new(Asked { name: name.trim().to_owned() }).id(req.param("id")?))
}

// [prefetch] .ask_price
pub fn prefetch(ctx: &PrefetchCtx<Asked>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        existing: db.query("SELECT id FROM items WHERE id = ?1", params![ctx.id]),
    }
}

// [handle] .ask_price
pub fn handle(ctx: &HandleCtx<Asked, Prefetched>, db: &mut WriteDb) -> Status {
    let Some(id) = ctx.id else {
        return Status::NoId;
    };
    // The schema's rule counts characters.
    let count = ctx.data.name.chars().count();
    if count == 0 || count > 100 {
        return Status::NameRefused;
    }
    if ctx.prefetched.existing.is_some() {
        return Status::Already;
    }
    db.execute(
        "INSERT INTO items (id, name, created_at) VALUES (?1, ?2, ?3)",
        params![id, ctx.data.name, ctx.now],
        Written::default(),
    );
    let length = ctx.data.name.len() as i64;
    db.dispatch(worker::price_item, id, &Price { per_letter: 3, length });
    Status::Ok
}

// [render] .ask_price
pub fn render(ctx: &RenderCtx<Asked, Prefetched, Status>, page: &mut Page) {
    let markup = match ctx.status {
        Status::Ok => html!["<p id=\"price\">asked</p>"],
        Status::NoId => html!["<p id=\"price\">no id</p>"],
        Status::NameRefused => html!["<p id=\"price\">a name has 1 to 100 characters</p>"],
        Status::Already => html!["<p id=\"price\">asked before</p>"],
    };
    page.html(markup, Place::default());
}
