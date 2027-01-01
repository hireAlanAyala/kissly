// expect: 6: error[E0308]: mismatched types: expected `Html`, found `String`
// A render's markup is Html: a String becomes markup only by Html::trusted.
use kissly::prelude::*;

pub fn render(_: &RenderCtx<NoData, (), ()>, page: &mut Page) {
    page.html(String::from("<p>x</p>"), Place::default());
}
