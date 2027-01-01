//! What the form in list_items.rs calls:
//! `action.create_item(genId(), { name })`. The page makes the item's id,
//! so the same call arriving twice adds one item.

use kissly::prelude::*;

use crate::list_items::{item, item_list};

/// The longest name, in the units a browser counts text in. The schema
/// holds the same number, in characters.
const NAME_MAX: usize = 100;

pub struct NewItem {
    name: String,
}

struct ExistingRow {
    #[allow(dead_code)]
    id: Id,
}

struct ItemRow {
    id: Id,
    name: String,
}

pub struct Prefetched {
    existing: Option<ExistingRow>,
    items: Vec<ItemRow>,
}

pub enum Status {
    Ok,
    NameMissing,
    NameTooLong,
}

// [route] .create_item
// match POST /items/:id
pub fn route(req: &Request) -> Option<Routed<NewItem>> {
    let body = req.json()?;
    // Pasted text can carry a control character, which no page may hold.
    let name: String = body
        .text("name")
        .unwrap_or("")
        .chars()
        .map(|char| if char.is_control() { ' ' } else { char })
        .collect();
    Some(Routed::new(NewItem { name: name.trim().to_owned() }).id(req.param("id")?))
}

// [prefetch] .create_item
pub fn prefetch(ctx: &PrefetchCtx<NewItem>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        existing: db.query("SELECT id FROM items WHERE id = ?1", params![ctx.id]),
        items: db.query_all(
            "SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50",
            params![],
        ),
    }
}

// What a person can get wrong is a status of its own, which `render` puts
// in words. The schema holds the same rule for every other write.

// [handle] .create_item
pub fn handle(ctx: &HandleCtx<NewItem, Prefetched>, db: &mut WriteDb) -> Status {
    if ctx.data.name.is_empty() {
        return Status::NameMissing;
    }
    if ctx.data.name.encode_utf16().count() > NAME_MAX {
        return Status::NameTooLong;
    }
    let id = ctx.id.expect("the route gives an id");
    db.execute(
        "INSERT OR IGNORE INTO items (id, name, created_at) VALUES (?1, ?2, ?3)",
        params![id, ctx.data.name, ctx.now],
        Written { rows: Rows::Any },
    );
    Status::Ok
}

// The answer sends back what changed: the list, put in place by its id, and
// the page's signals. The rows were read before the write, so an item that is
// new is added to them here.

// [render] .create_item
pub fn render(ctx: &RenderCtx<NewItem, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => {
            let mut items = Vec::new();
            if ctx.prefetched.existing.is_none() {
                let id = ctx.id.expect("the route gives an id");
                items.push(item(&id, &ctx.data.name));
            }
            items.extend(ctx.prefetched.items.iter().map(|row| item(&row.id, &row.name)));
            page.html(item_list(&items), Place::Ids);
            let message = format!("Added {}.", ctx.data.name);
            page.sig(&[("name", "".into()), ("message", (&message).into())]);
        }
        Status::NameMissing => page.sig(&[("message", "Give the item a name.".into())]),
        Status::NameTooLong => {
            page.sig(&[("message", "A name is at most 100 characters.".into())]);
        }
    }
}
