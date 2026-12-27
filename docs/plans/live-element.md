# Live: a word on an element, not on a page

Proposed 2026-12-27, the owner's to overrule: it is syntax. The owner: "The
live primitive really does get awkward or loaded with cognitive overhead. We
need to find the version of this primitive that is powerful and simple." One
neutral question went to three designers apart from each other: a fresh
session, the TigerBeetle adviser and the GPT architecture chat. All three
chose the same form. Nothing is built.

> An action tells you what happened. A live element shows what is true now.

```ts
page.html(`<button onclick="action.make_report(id, {})">Make the report</button>
<p id="note"></p>
<p id="report" live>${show[status]}</p>`, {});
```

## The rules

- `live` on an element with an `id`. The page's own read keeps it current.
  Everything else on the page changes only when an action answers.
- No `// live` on a route, no second action, no call when the page loads.
  The element is filled in the first document. (The fresh session kept
  `// live` beside the element, so that the server knows which reads may be
  streamed. Left out: every GET is already refused a write, and two words
  for one thing is what made this heavy.)
- What an action draws inside a live element is not applied, and `dev` says
  so on the page, with what to write.
- It shows state, not events. If each time matters, each time is a row, or a
  count in one.
- Refused: a live element with no `id`, one inside another, one in the answer
  of an action that writes. An element that is missing from a later render is
  an error in `dev`.
- A page that is heavy and has a small live part calls a small read action,
  whose answer holds the live element. `live="action.order_count(id, {})"`
  would say that in one place. Not added until a real page needs it.

## The cost

The page's whole read and render run for each change of a table it reads,
for one small element too. Twenty slow queries and one live number is the
case against, and the small action above is its answer.

## How it is carried is another decision

The application's code is the same whether the server pushes or the page
asks. The TigerBeetle adviser would delete the streams: a visible page asks
every two seconds whether a table it read was written since, and the usual
"no" runs no handler. The 64 and 4 places go, with about 2,500 lines. The
price is a delay and requests from every open page. The other two keep the
streams.

## The order

- [ ] The browser takes only the live elements from an update; the streams
  stay as they are. This is correct by itself.
- [ ] The build and `dev` refuse what the rules refuse. `// live` goes.
- [ ] The guide, the recipe and the shop's order page are written again.
  An agent is given the docs and three tasks (a report, a payment declined
  twice, an order queue): what does it get wrong?
- [ ] Asking is measured against streams: 1,000 open pages on one rented
  machine, ordinary requests beside them, and a phone. The loser is
  deleted.
- [ ] If the streams stay: the server compares and sends the live elements
  only.
