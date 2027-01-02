// expect: 8: error[E0277]: `Vec<std::string::String>` cannot be put in html!
// A list in html! is a list of Html. A list of text is not taken: whether
// each is text to escape or markup is what Html says, and a String says
// neither.
use kissly::prelude::*;

pub fn list(names: Vec<String>) -> Html {
    html!["<ul>", names, "</ul>"]
}
