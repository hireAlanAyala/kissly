// expect: 9: error[E0624]: associated function `new` is private
// expect: 11: error[E0599]: no associated function or constant named `default` found for struct
// expect: 12: error[E0624]: method `into_items` is private
// expect: 13: error[E0616]: field `items` of struct `kissly::Page` is private
// Only the SDK makes a page, and reads what a render wrote on it.
use kissly::prelude::*;

pub fn render(_: &RenderCtx<NoData, (), ()>, page: &mut Page) {
    let mut mine = Page::new();
    mine.html(html!["<p>x</p>"], Place::default());
    let _ = Page::default();
    let _ = mine.into_items();
    let _ = page.items.len();
}
