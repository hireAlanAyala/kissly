//! An action that says nothing in the lifecycle its request names: the kit
//! asks what an adapter answers when a route, a handle or a render does
//! not say what happens next. Asked of anything else, it says everything.

use kissly::prelude::*;

const SILENCES: [&str; 5] = ["route", "handle", "status", "render", "none"];

pub struct Silence {
    at: String,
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

// [route] .say_nothing
// match POST /silent
pub fn route(req: &Request) -> Option<Silence> {
    let body = req.json()?;
    let at = body.text("at")?;
    let text = body.text("text")?;
    if !SILENCES.contains(&at) {
        return None;
    }
    // A route says something on every path through it, which the compiler
    // holds it to: the kit sees that by leaving one out (`refused` in
    // adapter.json). Here it turns the request away.
    if at == "route" {
        return None;
    }
    Some(Silence { at: at.to_owned(), text: text.to_owned() })
}

// [prefetch] .say_nothing
pub fn prefetch(_: &PrefetchCtx<Silence>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched { first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", params![]) }
}

// [handle] .say_nothing
pub fn handle(ctx: &HandleCtx<Silence, Prefetched>, db: &mut WriteDb) -> Status {
    // Asked to save before it says nothing: nothing of it may be saved.
    db.execute(
        "INSERT INTO notes (id, visitor, name, pinned, parent, added_at) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![ctx.random.id("note"), ctx.visitor, ctx.data.text, false, None::<Id>, ctx.now],
        Written::default(),
    );
    // No path through this handle ends with no status, and none gives back
    // a status of no characters: the compiler refuses both, which the kit
    // sees by writing them here (`refused` in adapter.json).
    Status::Ok
}

// [render] .say_nothing
pub fn render(ctx: &RenderCtx<Silence, Prefetched, Status>, page: &mut Page) {
    match ctx.status {
        Status::Ok => {
            // A branch of a render that writes nothing on its page.
            if ctx.data.at == "render" {
                return;
            }
            page.html(html!["<p>", ctx.data.text, "</p>"], Place::default());
        }
    }
}
