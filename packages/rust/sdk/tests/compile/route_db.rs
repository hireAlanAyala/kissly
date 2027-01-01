// expect: 17: error[E0308]: mismatched types: incorrect number of function parameters
// A route has no db: one that takes one does not fit the table.
use kissly::__sdk_glue::{self as glue, Call, Glue};
use kissly::prelude::*;

pub fn route(_: &Request, db: &mut WriteDb) -> Option<NoData> {
    db.execute("DELETE FROM todos", params![], Written::default());
    None
}
pub fn prefetch(_: &PrefetchCtx<NoData>, _: &mut PrefetchDb) {}
pub fn handle(_: &HandleCtx<NoData, ()>, _: &mut WriteDb) {}
pub fn render(_: &RenderCtx<NoData, (), ()>, page: &mut Page) {
    page.html(html!["<p>x</p>"], Place::default());
}

pub fn run(call: &mut Call, glue: &Glue<NoData, (), ()>) {
    glue::request(call, glue, route, prefetch, handle, render)
}
