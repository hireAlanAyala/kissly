//! The page: a form that adds an item, and the items.

use kissly::prelude::*;

struct ItemRow {
    id: Id,
    name: String,
}

pub struct Prefetched {
    items: Vec<ItemRow>,
}

pub enum Status {
    Ok,
}

// [route] .list_items
// match GET /
pub fn route(_: &Request) -> Option<NoData> {
    Some(NoData)
}

// [prefetch] .list_items
pub fn prefetch(_: &PrefetchCtx<NoData>, db: &mut PrefetchDb) -> Prefetched {
    Prefetched {
        items: db.query_all(
            "SELECT id, name FROM items ORDER BY created_at DESC, id LIMIT 50",
            params![],
        ),
    }
}

// [handle] .list_items
pub fn handle(_: &HandleCtx<NoData, Prefetched>, _: &mut WriteDb) -> Status {
    Status::Ok
}

/// One item as the list shows it. `create_item` writes its list with it too.
pub fn item(id: &Id, name: &str) -> Html {
    html!["<li id=\"item-", id, "\">", name, "</li>"]
}

/// The list around its items. Without one it says so.
pub fn item_list(items: &[Html]) -> Html {
    let mut list = String::from("<ul id=\"items\">");
    if items.is_empty() {
        list.push_str("<li id=\"empty\">No items yet.</li>");
    }
    for item in items {
        list.push_str(item.as_str());
    }
    list.push_str("</ul>");
    // Markup from markup: every part was made by `html!`.
    Html::trusted(list)
}

// [render] .list_items
pub fn render(ctx: &RenderCtx<NoData, Prefetched, Status>, page: &mut Page) {
    let rows = ctx.prefetched.items.iter();
    let items: Vec<Html> = rows.map(|row| item(&row.id, &row.name)).collect();
    let document = html![
        r#"<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Items</title>
<style>
body { font: 1rem/1.5 system-ui, sans-serif; max-width: 36rem; margin: 2rem auto; padding: 0 1rem; }
input, button { font: inherit; padding: 0.3rem 0.6rem; }
</style>
</head>
<body>
<script type="kissly">
sig name = "";
sig message = "";
async function add() {
  await action.create_item(genId(), { name });
}
</script>
<h1>Items</h1>
<form onsubmit="add()">
  <label for="name">Name</label>
  <input id="name" autocomplete="off" value="{{name}}" oninput="name = this.value">
  <button>Add</button>
</form>
<p id="message" role="status">{{message}}</p>
"#,
        item_list(&items),
        "\n</body>\n</html>"
    ];
    page.html(document, Place::default());
}
