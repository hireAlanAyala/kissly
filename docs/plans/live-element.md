# Live: a word on an element, not on a page

**We compete on control, not on syntax** (owner, 2026-12-30). Our live features
are not as implicit, as clean or as low in code as those of something like
Convex, and the guide says so (`../guide/update-one-part.md`).

**Parked.** To be settled, or said to be unsettled, before the first outside person
starts (`roadmap.md`).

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

## For and against

The word says what stays current, and what an update may touch in the
browser. It does not make the queries fewer: the page's whole read and
render run each time a table it reads was written. Making that cheap is
the framework's work, out of the developer's sight.

**For**

- One word in place of a second action, its route, `// live` and a script
  that calls it when the page loads.
- The element is right in the first document. Today's piece is empty until
  its first answer.
- What an action may draw is seen in the markup: anywhere but the live
  element. A message is written once, not once as markup and again as a
  signal.
- The easy form is the good form. A whole live page is still possible, by
  the word on its outer element, and is seen to be a choice.
- One stream for a page, however many live elements it has.
- An open page costs almost nothing while no table it read is written.
- The application's code does not say how updates travel, so that can
  change later.

**Against**

- It can cost more than today's piece, whose small action runs its own
  small query. Twenty slow queries and one live number run all twenty. The
  way out is that small action, with the live element in its answer.
- A write to any table the page reads runs it again, a table that only the
  rest of the page uses too.
- The rest of the page grows old beside the live element: a total outside
  it, or "Someone took that one first".
- An action still cannot draw inside a live element. It is easier to see,
  and not gone.
- It shows state and not events, and says nothing of a change that is not
  in the database.
- `live` looks like plain HTML and starts something. That it does so is
  the framework's to teach.
- The 64 streams of a server and the two updates a second stay, as long as
  updates travel by streams.

**Not measured:** what the whole page's run costs on a real page beside the
small action's. The shop's order page is to be measured both ways. The
first saving to try: run the queries, and when the rows are the last ones,
skip the render and send nothing.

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
