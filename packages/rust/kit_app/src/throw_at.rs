//! An action that panics in the lifecycle its request names: the kit asks
//! what a process answers after it.

use kissly::prelude::*;

const LIFECYCLES: [&str; 4] = ["route", "prefetch", "handle", "render"];

pub struct ThrowAt {
    at: String,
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

/// A helper that fails, and a lifecycle that does not settle it: the
/// request fails as thrown, which is what the kit asks about.
fn fail(lifecycle: &str) -> ! {
    panic!("thrown on purpose in {lifecycle}");
}

// [route] .throw_at
// match POST /throw
pub fn route(req: &Request) -> Option<ThrowAt> {
    let body = req.json()?;
    let at = body.text("at")?;
    if !LIFECYCLES.contains(&at) {
        return None;
    }
    if at == "route" {
        fail("route");
    }
    Some(ThrowAt { at: at.to_owned() })
}

// [prefetch] .throw_at
pub fn prefetch(ctx: &PrefetchCtx<ThrowAt>, db: &mut PrefetchDb) -> Prefetched {
    if ctx.data.at == "prefetch" {
        fail("prefetch");
    }
    Prefetched { first: db.query("SELECT name FROM items ORDER BY id LIMIT 1", params![]) }
}

// [handle] .throw_at
pub fn handle(ctx: &HandleCtx<ThrowAt, Prefetched>, _: &mut WriteDb) -> Status {
    if ctx.data.at == "handle" {
        fail("handle");
    }
    Status::Ok
}

// [render] .throw_at
pub fn render(ctx: &RenderCtx<ThrowAt, Prefetched, Status>, page: &mut Page) {
    if ctx.data.at == "render" {
        fail("render");
    }
    page.html(html!["<p>Nothing was thrown.</p>"], Place::default());
}
