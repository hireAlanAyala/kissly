# Action order

The network can reorder what a person did. Kissly tells you the real
order.

You drag a card to Review, and at once to Done. That is two saves. If
the first is held up on the way, it arrives last, and the card ends in
Review.

Most actions do not care. When yours does, ask for the order.

## The order the person acted in

Every call a page makes says which one it is:

```ts
ctx.dispatch // { page: "3f9a…", order: 7 }
```

`page` is new each time the page loads. `order` counts that page's
calls. It is `null` when no page's call started the action.

## Drop the older one

Keep the last call beside the row, and refuse one from before it:

```ts
// [handle] .move_card
export function handle(ctx, db) {
  const { card } = ctx.prefetched;
  const call = ctx.dispatch;
  if (call && call.page === card.moved_page && call.order < card.moved_order) return "outdated";
  db.execute(
    "UPDATE cards SET col = ?2, moved_page = ?3, moved_order = ?4 WHERE id = ?1",
    [ctx.id, ctx.data.to, call?.page ?? null, call?.order ?? null],
  ).expectRows(1);
  return "ok";
}
```

The card stays in Done, and nobody waited. In `render`, `"outdated"`
needs no message: the newer save is already on the page.

## Or let only one through

Disable the card, or the button, until its save is answered. Then there
is no second save to arrive early.

## What it does not do

The order is of one page. Two people who move the same card are two
pages: keep a version on the row, and refuse a change to one that has
moved on. And it is what the browser
says: drop a stale save with it, never decide with it what someone may
do.
