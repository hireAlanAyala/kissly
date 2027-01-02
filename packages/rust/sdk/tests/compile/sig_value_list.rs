// expect: 8: error[E0277]: `Vec<i64>` cannot be given to the browser by name
// A signal's value is a boolean, a number or a text, lent with `&`: a
// list is none of them, and the page's script would read what the render
// did not say.
use kissly::prelude::*;

pub fn written(page: &mut Page, counts: Vec<i64>) {
    page.sig(&[("counts", &counts)]);
}
