//! An action with a bug that ends the process, in its handle: the kit asks
//! what becomes of its request, of the ones beside it, and of the process
//! that is started after. It is asked only of a served process.

use kissly::prelude::*;

pub struct Ending {
    #[allow(dead_code)]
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

// [route] .end_process
// match POST /end
pub fn route(req: &Request) -> Option<Ending> {
    let body = req.json()?;
    Some(Ending { text: body.text("text")?.to_owned() })
}

// [prefetch] .end_process
pub fn prefetch(_: &PrefetchCtx<Ending>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched { first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", params![]) }
}

// [handle] .end_process
pub fn handle(_: &HandleCtx<Ending, Prefetched>, _: &mut WriteDb) -> Status {
    // A panic would fail this request alone: this ends the process.
    std::process::exit(70)
}

// [render] .end_process
pub fn render(_: &RenderCtx<Ending, Prefetched, Status>, page: &mut Page) {
    page.html(html!["<p>The process did not end.</p>"], Place::default());
}
