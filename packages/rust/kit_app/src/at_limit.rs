//! An action that makes as much of one thing as its request says: writes,
//! a value, a page, items. The kit asks for each exactly at its limit,
//! where it is carried, and one past it, where the adapter refuses it.

use kissly::prelude::*;

/// What a request can name.
const WHATS: [&str; 4] = ["writes", "value", "page", "items"];
/// The most a request may ask for: above every limit there is.
const N_MAX: u32 = 1_000_000;

pub struct Asked {
    what: String,
    n: u32,
    text: String,
}

struct FirstRow {
    #[allow(dead_code)]
    name: String,
}

pub struct Prefetched {
    #[allow(dead_code)]
    first: Option<FirstRow>,
}

pub enum Status {
    Ok,
}

// [route] .at_limit
// match POST /limit
pub fn route(req: &Request) -> Option<Asked> {
    let body = req.json()?;
    let what = body.text("what")?;
    let text = body.text("text")?;
    // The count comes as text, as a form sends it.
    let n: u32 = body.text("n")?.parse().ok()?;
    if !WHATS.contains(&what) || n > N_MAX {
        return None;
    }
    Some(Asked { what: what.to_owned(), n, text: text.to_owned() })
}

// [prefetch] .at_limit
pub fn prefetch(_: &PrefetchCtx<Asked>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched { first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", params![]) }
}

// [handle] .at_limit
pub fn handle(ctx: &HandleCtx<Asked, Prefetched>, db: &mut WriteDb) -> Status {
    let writes = match ctx.data.what.as_str() {
        "writes" => ctx.data.n,
        "value" => 1,
        _ => 0,
    };
    // One value of n bytes, or the request's text in each of n writes.
    let name = match ctx.data.what.as_str() {
        "value" => "v".repeat(ctx.data.n as usize),
        _ => ctx.data.text.clone(),
    };
    for index in 0..writes {
        db.execute(
            "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) \
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![
                ctx.random.id(&format!("note {index}")),
                ctx.visitor,
                name,
                false,
                None::<Id>,
                ctx.now
            ],
            Written::default(),
        );
    }
    Status::Ok
}

// [render] .at_limit
pub fn render(ctx: &RenderCtx<Asked, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => match ctx.data.what.as_str() {
            "page" => page.html(Html::trusted("p".repeat(ctx.data.n as usize)), Place::default()),
            "items" => {
                for _ in 0..ctx.data.n {
                    page.html(html!["<li>", ctx.data.text, "</li>"], Place::Append("#list"));
                }
            }
            _ => page.html(html!["<p>Done.</p>"], Place::default()),
        },
    }
}
