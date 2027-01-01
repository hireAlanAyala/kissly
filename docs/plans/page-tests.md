# Testing a page without a browser

**Approved by the owner, 2026-12-26**, after the trial at the end of this
file: jsdom, for tests only and never in a running application; the words
`opens`, `clicks`, `types ... in ...`, `sees` and `-> nothing`; a dead
link is reported and does not fail a test at first.

With two conditions that came out of the trial:

1. **Never a silent pass.** Where a page uses something the runner knows
   jsdom does not have, the test says "not tested here" and does not
   pass.
2. **`--browser` from the first version**: the same test, run in real
   Chromium. **Not in the first version after all** (2026-12-28): it
   was built, reviewed and taken out. "What waits", at the end of this
   file, says why and what brings it back.

Built after the written tests of actions (`../internal/decision-test-format.md`), which it
extends. Where the design below says otherwise, the lines above hold.

**Built, 2026-12-28** (`src/check_pages.zig`, `packages/pages/`; for a
developer, `docs/guide/testing-pages.md`). What
was decided in the building, each where the design left it open:

- A text typed sends nothing unless `->` lines say so; a press must say
  `->` or `-> nothing`; `sees` takes neither.
- `types "$name" in "..."` types the value of the name, when the text is
  one name whole.
- A step on a page is written in a test, not in a list of steps
  (`.steps`); a list may `opens`.
- A stream's request is not a `->` line: only what a press, a typed
  text, a link or the page's script sends for that person.
- A script of any open page that throws fails the step it throws in.
- The page is held to its response's Content-Security-Policy, which
  jsdom does not know: a handler the build did not compile, or `eval`,
  does nothing here as in a browser.
- `check` builds the client in development for a project with a page
  test, so that the engine's reports are there, and leaves the
  project's files as the command before made them.
- A page that only has what jsdom lacks is tested; the step that uses
  it is "not tested here" (a link with `target`, a file field, a
  download link are said when pressed).
- Hidden is HTML's own and the element's own `style`; a style sheet's
  rule is not known.
- A live page is sent the server's heartbeat while a test lets time
  pass: the time stops for it as for a cron.
- A script that never ends, and a program of the pages that ends, fail
  the step and not the run.

**Recommendation.** Yes, use the page, by running the real thing: the engine's own file and the
page's compiled code, in node, on a DOM library (jsdom, pinned, used by `check` alone), with the
runner standing in for the network and the clock. A written test gains three step words (`opens`,
`clicks`, `types`) and one that only looks (`sees`). `shows` and `hides` then mean "on the page
this person has open, after the answer was put in place", not "somewhere in the answer's bytes".
The same file runs in a real Chromium with `--browser`, through the 213-line driver the
repository already has. Nothing is built until a one-day comparison with Chromium (section 7)
shows the node page agrees with the browser; if it does not, the fallback is named there.
Nothing was run. "Read" means read in the code or plans today; "supposed" is my judgement.

## 0. What was read, and what it changes

- Read: the engine is plain JavaScript over 75 platform functions taken from prototypes
  (`dom.js`), plus `fetch` with a streamed body, `AbortController`, `TextDecoder`, `DOMParser`,
  `MutationObserver`, a tree walker, timers, `performance.now`, `crypto` (the page's id, `genId`),
  `location`, `pageshow`/`pagehide`. The copied swap (576 lines) adds a few element classes and
  `moveBefore` where the browser has it.
- Read: `arrival.js` (which answer is applied) and `wire.js` have no DOM and run in node tests.
- Read: a page's own code is the developer's JavaScript, by ruling; the design's examples call
  `this.closest('li').dataset.id`. So a stand-in for the browser is judged by code we do not write.
- Read: the first design's section 6 (one pure core, driven in node) has no pure core left to
  drive. The review found a value with two owners, the swap and the core, and results of the
  swap written by hand. Today "one implementation, in the browser and in the test" can only
  mean the engine file itself, swap included, run on a DOM.
- Read: the engine's browser tests click with `element.click()` run in the page and read
  `kissly.record` (every answer, the decision on it, every report). A node page can do both.

## 1. What it catches that nothing else does

From the example shop as written today:
1. **The test's request is not the page's.** `retry_payment`'s render sends markup when
   `ctx.dispatch === null` and a signal when a page called it. A written test's
   `ann POST /orders/$order/retry_payment` with `shows "Order is not pending"` passes on the
   branch no person takes. A person gets `page.sig({ retryMessage })`, shown only if the open
   page still has `{{retryMessage}}`. Nothing planned runs that branch.
2. **Markup that is sent and never shown.** On `get_order` the stream draws the whole body, so
   a call's markup for it is skipped (arrival rule 2; the handler's comment warns of it). A
   developer who writes `page.html` there has a passing `shows` and an unchanged screen. The
   same for markup whose id is not on the page and for `page.sig` of a name no script on the
   page declares. The engine reports both in development; no test reads the report.
3. **The button sends the wrong thing.** The build checks that `action.x` exists; it does not
   check the id or the data. The wrong signal as the id, a form whose handler leaves a field
   out, `dataset.id` on a row with no `data-id`: a request the server refuses or, worse, accepts
   for another record.
4. **What is seen after the answer**: a button left disabled because `retrying` is never set
   back, or the last attempt's message still there.
5. **A live page under someone else's write**: ann's open order says `paid` after the worker ends.
6. **Dead ends**: a link whose address no route takes (`page_load_dashboard` builds
   `/orders/${o.id}` at run time, which no build check reads), a handler that throws.

Supposed: 1, 2 and 5 earn its place: wrong pages that every planned test calls right, made by
the framework's own rules, which a developer cannot be asked to hold in mind.

| | The node page misses | A real browser, same test, misses |
|---|---|---|
| Truth | layout, CSS, real focus and caret, what the swap keeps of typed text, the policy, autofill, the order of real events | nothing of the page |
| Repeating | nothing: one thread, the runner's clock | the browser's own timers and tasks are not the seed's |
| Cost (supposed) | 5 to 30 ms a page, nothing to install | a browser on every machine and in CI, a second to start, too slow for random runs |

## 2. Where the DOM comes from

| Choice | What it gets wrong | Size, who maintains | Verdict |
|---|---|---|---|
| No DOM: read the HTML and the build's table | Runs no handler, so no click. To say whether markup has a place it must write the engine's apply step a second time: the review's fault again | ours, small | The fallback only: links and text |
| A small DOM of ours | Whatever the developer's code calls that we did not write. Needs HTML's tree builder, selectors, form controls, events | supposed 4,000 to 6,000 lines; ours for ever | No: a browser of ours, judged by others' code |
| **jsdom** 31.3.0 (7 MB, 19 direct dependencies; its parser is parse5, which our tests already trust) | No layout, no navigation, focus approximated, no `moveBefore`, no policy | its maintainers'; pinned; a development dependency of `check`, never sent to a browser or a server | **Chosen**, if section 7 passes |
| happy-dom (9 MB), linkedom (1 MB) | Their own reading of HTML, thinner forms and events | theirs | No: weakest where the swap and forms need it |
| A real headless browser | See the table above | the browser's; our driver, no package | The second player, `--browser` |

Supposed, for section 7 to show: jsdom has all `dom.js` takes and the swap gives the same page.

## 3. The network, the clock, live streams

One more process on pipes beside the handlers' (read: `check.md`). The runner alone moves.
```
handlers (node)  <-pipe->  simulated server + runner (Zig)  <-pipe->  pages (node, jsdom)
```

- **The page process** holds a window for each person's open page. It is given events (a
  document, a click, typing, bytes of a response, the time) and answers each with what the
  page did: the requests it made, what is seen, the engine's reports.
- **The network** is the window's `fetch`, replaced before the engine's file runs: it hands the
  request (with `Engine-Request` and the person's cookie) to the runner and returns a response
  whose body the runner feeds chunk by chunk. The runner gives the request to the simulated
  server as a connection and decides when each chunk returns. A stream is the same with a body
  that does not end: re-renders and heartbeats are chunks.
- **The clock** is the runner's: timers, `performance.now` and `Date` in the window read it, and
  a timer fires only when the runner moves it (`after 10m` moves the server's and every
  page's together). `crypto` draws from the seed.
- **Quiet**: after each event the page runs until no promise is pending, then answers. A written
  test delivers what a step caused, in the order sent; random runs pick the order by the seed.
- **A link**, and `location.assign`, is the runner's: the old window ends, a new one is made.
- With `--browser`, Chromium's request interception hands each request to the same runner
  (supposed: it can feed a streamed body in pieces; if not, live steps are node's alone).

## 4. What the developer writes

**Alternative A, by what the person sees** (recommended). The first example is the shop's:
```
charge_payment $order ends payment_declined {"reason": "card refused"}
    -> ok
ann opens /orders/$order
    -> get_order ok
    shows "payment: declined"
ann clicks "Try the payment again"
    -> retry_payment ok
    shows "payment: charging"
    hides "Try the payment again"
charge_payment $order ends payment_charged {"charge_id": "ch_1"}
    -> ok
ann sees
    shows "payment: paid (ch_1)"
```

Typing, and another person's write (made up: the shop has no search box or live product page):
```
ann types "lamp" in "Search"
ann clicks "Find"
    -> list_products ok
    shows "Lamp"
bob opens /products/$lamp
    -> get_product ok
ann POST /orders {"id": "$order", "items": [{"product_id": "$lamp", "quantity": 2}]}
    -> create_order ok
bob sees
    shows "inv: 3"
```

- `opens`: a navigation whose page stays open, its stream too, until that person opens another.
- `clicks "text"`: the one button or link whose text is exactly that, spaces folded, or whose
  `aria-label` is (since 2026-12-29: a screen reader says it in the text's place). `->` is the
  request the click sent; `-> nothing` when it should send none; two requests, two `->` lines.
- `types "text" in "name"`: the one control whose label, `aria-label`, placeholder or `name` is that. It
  replaces the value and dispatches `input` and `change`.
- `sees`: no request; the page now that everything due has arrived.
- **A name that matches two is refused**, never the first taken. The error lists each match
  with its id, and the test narrows by `in #id`: `ann clicks "Details" in #order-$order`. No
  other selector, no "the second". A name that matches none fails and prints what the page has.
- "Hidden" is HTML's: `hidden` on the element or above it, a closed `<details>` or `<dialog>`.

**Alternative B, by selector**: `ann clicks #retry-payment button`, `ann types "lamp" in #search`.
One way to name an element in the whole framework (`page.html`'s placement uses it), no matching
rules. But the test states markup, not what a person does, and a run `check` keeps reads worse.

## 5. Random runs

Supposed throughout; added in this order.
1. **Every page `check` gets back is loaded** (or a sample, by section 7's timing) and every
   answer applied to an open page. The findings are the engine's development reports, which
   exist: markup not applied, a signal nothing declares, a marker the build never wrote, a
   handler that throws. Nothing for the developer to write.
2. **Links are inputs and findings.** A linked address is a request a person can make, better
   than a recorded one. One that no route takes, or that the failure page answers, is a finding:
   the dead-link crawl the owner asked about, with no new tool.
3. **Clicks and typing**: `check` picks a button and types made-up text; the requests carry the
   bodies real pages send. A failing run is kept as section 4's steps. Last: it costs the most.

## 6. Said plainly as not tested

- How it looks: layout, CSS, anything hidden or shown by a class or a style.
- Focus, the caret, and typed text surviving the swap (ruled 2026-12-22: a browser's).
- The policy, autofill, input methods, touch, drag and drop, the back button, real navigation,
  and browsers that differ: the node page is nobody's browser.
- Listeners for events we never dispatch (scroll, resize, pointer), waits on real time, and the
  project's own images, frames, stylesheets and scripts: none is loaded.

## 7. What would show in one day that this is wrong

Outside the repository, the example shop built once, its real server on a local port.
- **Pages**: `get_order`, `list_products`, `page_load_dashboard`, `page_load_login`, and the
  engine's stand-in pages `form.js`, `items.js`, `board.js` (a form, state per row, two streams).
- **Steps**, about 40: open each; click every button; type in every control and submit; follow
  every link; a second person's write on each live page; an answer rule 2 skips; a `page.sig`
  of an undeclared name; two answers delivered in each order.
- **Compared** after every step, jsdom against Chromium (`chromium.js`): the requests sent
  (method, address, body, the order in `Engine-Request`); `kissly.record`'s decisions and reports;
  the page as text with `hidden` applied, and each control's value, `disabled` and `checked`.
  Timed: making a window, one step.
- **Dropped if** any request or decision differs; or what is seen differs on more than two steps
  outside section 6's list; or the engine's file must change to load; or a window costs over 50 ms.
- **The fallback then**: `opens`, `sees` and links only, the page read with no code run;
  `clicks` and `types` under `--browser` alone. Bug 1 of section 1 is then a browser's to find.

## 8. The smallest first version, and what the owner rules on

After the written-test runner exists: the page process; `opens`, `sees`, `clicks`; `shows` and
`hides` reading the open page; a failed step printing the engine's reports and the requests
sent; the shop's retry and its live change as tests. Then `types`, section 5's first two,
`--browser`, random clicks.
For the owner:
1. **Whether a page is run at all**, after "the client is not held to the server's guarantees".
2. **jsdom as a development dependency of `check`**, against a DOM of ours or none.
3. **The words**: `opens`, `clicks`, `types ... in ...`, `sees`, `-> nothing`.
4. **How an element is named**: by its text, `in #id` when two match (A), or by selector (B).
5. **`shows` on an open page** is the page after the answer; under a plain request, as today.
   **"Hidden"** is HTML's own, never CSS.
6. **A dead link**: fails `check`, or is only reported. **`--browser`**: now, or when asked for.
7. **The drop rule of section 7**, before the day is spent.

## The trial, 2026-12-26

**Verdict: not dropped, with a condition.** Over the 169 steps, no request differed and no engine
decision differed, in five runs of five. What is seen differed on one step outside section 6's list
(two are allowed). The engine's file loaded unchanged. A window with its page costs 6 to 11 ms (limit 50).

**The condition: this holds only because the runner gives the window things jsdom lacks.** With only
what the engine needs, the same steps fail the rule: a dialog, `innerText` and `form.reset()` make 10
steps of the controls page look different, and `this.email.value` in an `onsubmit` throws, so the
request a person's click sends is never sent. I supplied the dialog and `innerText` from the start and
most of the rest after seeing pages fail, and I wrote both those pages and the pieces. So the trial shows that the engine agrees with
Chromium on jsdom. It does not show that any page a developer writes will.

| The rule | Found | |
|---|---|---|
| any request differs | 0 of 96 requests | pass |
| any engine decision differs | 0 of 79 decisions | pass |
| seen differs on more than two steps outside section 6 | 1 step (an `<output>` after a form reset) | pass |
| the engine's file must change to load | no; the server's own bytes in both players | pass |
| a window costs over 50 ms | medians 5.9 to 11.2 ms | pass |

Three things the owner should weigh, because someone could read the rule more strictly:
- **One step's reports differ** (not its decisions). On the stand-in's `markers` page, two development
  reports come from an image's `load` and `error`, and jsdom loads no images. Section 7 compares
  reports, but its drop line names only requests and decisions, so I did not count it.
- **Six more steps look different because of images.** Section 6 lists images as not loaded, so they
  are exempt. Without that exemption the count is 7 and the design is dropped.
- **The first window of a process costs 65 to 100 ms**, after 250 ms to load jsdom. Every later one is under 50.

### Every step

One list of steps drove both players; "same" means the same requests, record (decisions, reports,
errors, effects, answers), text and controls. Steps marked + are on a page I added beyond section 7.

| Page | Result | Steps |
|---|---|---|
| the example shop, real server (home, products, login, live orders) | same (18) | open the home page; home: a call whose signal the page does not declare (retry_payment); home: a call whose markup has no id (cancel_order); home: follow the link to an order; open the products; open the products that match; open the login page; open a declined order; order: press "Try the payment again"; order: press it again, the stream delivered before the answer; order: a call whose markup the stream draws (complete_order); order: an id that is no id (nothing sent); order: another person writes a product and an order (nothing of this page changes); order: cancelled elsewhere, the open page changes; order: the retry of an order cancelled meanwhile (a signal); open a second declined order; order: press the button while the order is cancelled, the answer first; open an order that is not there |
| every kind of control, real server and build | same (43) | open the page of every control; type in Title; type in Email, not an address; type in Password; type in Search; type in Phone; type in Site; type in How many, over its most; type letters in How many (a number keeps none); move Level; move Level past its end; set Day; set Day to no day; set Hour; set When; set Month; set Week; set Paint; type in Notes; type in Fruit; press Save while it is disabled; tick I agree; untick News by its label; choose Blue; choose Large; choose two tags; press Save: the browser refuses (the email is no address); correct the email; correct How many; press Save: the form is sent; empty Title (required); press Save with no title; press the disabled fieldset's button; press Start over (a reset); press Clear (the page's own reset); press Plain (an input button); press Show (hidden taken off); press Hide; open More (a details); press Ask (a dialog); press Yes in the dialog; press Read the heading (innerText); press Break (its handler throws) |
| | **different (1)** | move Level after the resets (an `<output>` shows it) |
| a live list others write, real server | same (11) | open the live wall; type in the box beside the list; type a note; add it: the call's markup is the stream's to draw; bob adds a note: the open page changes; type a note, then it is added, the stream first; add it, the stream delivered before the answer; finish a note by its row (closest, dataset); add an empty note; two notes finished at once, answered last first; follow the link away |
| links, native form, ordering, real server | same (21) | open the links; press a link to a place on the page; press a link whose handler keeps it; press Odd: undeclared signal, missing id, no id; press Place: append, prepend, run; press Twice, answered in order; press Twice, answered last first (rule 3); type in the search, a call a change; press the bold word inside a link; open the links again; press a relative link; open the links a third time; press a link whose handler lets it go; open the links a fourth time; press a link with a query; press Back to the links; press Leave (location.assign); open the links a fifth time; press Go: a form the browser sends itself; open the links a sixth time; press a dead link |
| + what pages commonly call, real server | same (30) | open the page of habits; send a form by this.email.value; send it by its second button; read this.form.email.value; event.submitter and FormData; type, a call after a wait; scrollIntoView in a handler; scrollIntoView in page.run (the guide's example); focus(), activeElement; select(); innerText with a hidden part; localStorage; history.pushState; navigator.clipboard; CSS.escape and :has(); insertAdjacentHTML; Intl; checkVisibility(); popovertarget; togglePopover(); animate(); IntersectionObserver; style, getComputedStyle; requestAnimationFrame; the page's own fetch; crypto.randomUUID; DOMParser; a dispatched key; a delegated click (event.target.closest); a click on an svg shape |
| stand-in `form.js` | same (7) | form: open; form: type in the note; form: save it; form: save with nothing written (disabled); arrivals: open (a frame that loads); arrivals: a handler copies a frame and focuses a field; table: {{ }} where a browser keeps no text |
| | **different (6)** | events: open (load, an image that loads, one that fails); events: a handler that throws; events: a handler that waits, then throws; events: a link whose handler returns false; arrivals: an answer brings a frame and an image; markers: markers where the build did not write them |
| stand-in `items.js` | same (11) | open; the same action called again; two answers in the order sent; two answers, the last first; an answer refused whole (a script twice); an answer refused whole (not JSON); a later item replaces an earlier one; a signal of an undeclared name (save_note); the edges of the wire; the edges in an answer; a document in pieces |
| stand-in `board.js`, `shop.js` (two streams) | same (21) | board: open (live); board: type in the bound box; board: type in the plain box; board: type in the memo; board: open both details; board: another person adds a card; board: add a card, the answer first; board: add a card, the stream first; board: a call that fails (the notice); board: an address no route takes; board: a second stream on the page; shop: open; shop: a call opens a stream; shop: buy, the answer first (markup the stream drew); shop: buy, the stream first; shop: restock; shop: a second live action round the first; shop: the stream asked again with a filter; shop: type in its search; shop: three searches answered last first; shop: another person buys |

### The differences, and whose they are

| Difference | Cause | Whose |
|---|---|---|
| `<output>` shows 20, Chromium 16 (1 step) | A form reset makes jsdom replace the content of an `<output>`, which removes the engine's markers, so later signals no longer reach it. Chromium keeps them. I believe jsdom departs from the standard here; I did not check its text. | jsdom |
| Images (6 steps) | jsdom loads none, so `load` and `error` never fire and what those handlers write is missing. With the canvas package they fire, but in another order, and 4 of the 6 steps still differ. | jsdom |
| Two reports on `markers` | the same images | jsdom |
| The raw tree only, not what is seen (11 steps) | the markers above, and Chromium's `<pre>` round a plain-text answer | jsdom |

**Real defects of the engine found: none.** The harness caused differences in early runs (two calls
sent at once reached the server in either order; my own wall page sorted by a random id). I fixed
both in the harness, not in the comparison.

**Other settings, for the size of the risk:**
- **Real mouse and keys in Chromium** instead of `element.click()`: the same 7 differ, and
  `navigator.clipboard` (a real click may copy; jsdom has no clipboard). That makes two steps outside
  section 6's list: exactly the number allowed.
- **Only what the engine needs supplied:** 45 steps differ, 4 of them in their requests and decisions. Two of the
  four are requests never sent, the other two only their order numbers. All four are on the page I
  added; without it, requests and decisions agree but what is seen still fails the rule.
- **With the canvas package** (30 packages, 57 MB): 6 steps differ.

**The comparison can fail.** Unbroken, 0 of 4 steps were reported. A changed request body, a signal
not shown, and two answers released out of order were each reported.

### What had to be supplied to jsdom

- **For the engine to run:** `fetch` (node's, with the cookie and abort joined up), `ReadableStream`,
  `TextDecoderStream`, `structuredClone`, and a `MathMLElement` class. Without that last one every
  live page failed to apply its changes.
- **For navigation:** jsdom does not follow links. I wrapped an internal function of jsdom to learn the
  address, so a jsdom release can break it. The harness also submits a form the browser would send itself.
- **For pages:** a dialog's `show`, `showModal`, `close`; `innerText` (an approximation); a form's fields
  by name (`this.email`); `scrollIntoView`, `animate`, `checkVisibility`, the popover functions,
  `IntersectionObserver`, `ResizeObserver` (these last do little or nothing).
- **Still missing:** `inert`, `popover` and `contentEditable` as properties, `Element.scrollTo`,
  `requestIdleCallback`, `sendBeacon`, animation and transition events, the clipboard. By name jsdom
  lacks 450 of Chromium's 730 interfaces. A missing function throws and is recorded. **A missing
  property is silent**, so a test can pass on a page that sets `inert`.
- The page's content security policy is not enforced in jsdom.

**Normalised:** random 32-digit names (page ids, sums, `genId` ids, charge ids) by order of first
appearance; the server's address; the random length of retry waits. Requests are sorted by the
engine's order number, and requests for scripts and images are left out. Cookies were not
normalised: both players were given the same one.

### Time and size

The machine was busy (load average 33 in the first run, 7 later). 200 windows per page, three runs.

| | |
|---|---|
| window and page, median | order 11.0, 6.3, 5.9 ms; controls 11.2, 8.4, 9.5; habits 8.1, 8.0, 7.7 |
| the same, 95th percentile and most | 10 to 21 ms; 46 ms |
| a page of 1,030 elements | median 21 ms, 95th percentile 39 |
| loading jsdom; first window of a process | 250 ms; 65 to 100 ms |
| a press with its call and answer; a live page redrawn | 0.22 to 0.32 ms; 0.8 to 1.05 ms |
| memory of an open page | 1.6 to 1.85 MB, given back on closing |
| installed (jsdom 31.3.0, node 22.23.4) | 29 packages, 23 MB on disk; the design says 7 MB and 19 direct dependencies |

The step times leave out the harness's waiting for the server.

### What was not tried

- The design's own simulated server, clock and seeded randomness: I used real development servers.
- The production build of the engine; Firefox and WebKit.
- Two open pages or two people in one player at once (the second person wrote by direct requests).
- A stream event cut in the middle; calls truly simultaneous; the stream's lifetime and retry timers.
- Enter to submit, forms the browser sends by POST, `target=_blank`, `confirm`, `alert`, file choice,
  the browser's back/forward cache, and what a popover hides (section 4's "hidden" does not cover it).

**Found on the way, not part of the trial:** the build refuses `<button id="insert" ...>` in a render,
because it takes markup starting with "insert" for SQL. Renaming the id avoids it.

Everything is in `/mnt/ssd/replaceable/kissly-page-trial`: `harness/` (steps in `steps.mjs`), `results/`.

## What waits, 2026-12-28

Two things were built with the page tests, reviewed, and taken out again before the merge. Each
is kept as a patch with the review's open findings beside it
(`/mnt/ssd/replaceable/page-tests-scratch/later/` on the owner's machine: `browser.patch`,
`offers.patch`, `NOTES.md`). Nothing of either is in the code, the help or the guide.

**The same test in a real browser (`check --browser`).**

- Why it waits: under it a test could pass that should not. A request the page makes without
  `fetch` (`XMLHttpRequest`, `EventSource`, `sendBeacon`) got an invented empty answer and the
  server was never asked; `fetch(new Request(...))` lost its method and body; a `confirm()` box
  stood for 30 seconds and was then called a loop; `window.open` reached the real machine's
  network; sizes were those of a page with no style sheet. A second way to run a test that is less
  honest than the first is worse than none.
- What brings it back: every request of the page, whatever makes it, goes to the simulated
  server or fails the step; dialogs are answered or said; no request leaves the simulation; the
  page is given its style sheets, or sizes are "not tested here" there too; and the node tests of
  `packages/pages` pass in both, as they did.

**Every button pressed with nothing written** (after the tests pass, each page a test got back
is opened and each button it offers is pressed).

- Why it waits: it could say "nothing broke" of a button whose press never ended, and a press
  started from the page the press before it left, so it reported refusals the page as given
  would not make. On the booking application it found none of the planted faults, at 8 seconds a
  run.
- What brings it back: each press in a page freshly opened; every way a press can stop counted
  as broken; and one fault of a real application that it finds and a written page test would not
  have been written for.

## Words that are wanted, none of them built

No word was added to the approved ones (owner, 2026-12-28: none now; each goes to the owner as a
proposal after an experiment shows the need). What asked for each:

| A word for | What wants it |
|---|---|
| what a press sent, the data under `-> action status` | Fault 89 of the first attack: the cancel button sends `refund_cents: 0`. The action answers `ok` either way, so a page test passes on the wrong page; only the failure's `sent` line shows the data. |
| a page that is no longer updated (its stream cut or refused) | `browser/press_again.ts` of the second repair, 130 lines of browser driver: a booking page opened before the payment came, not updated, pressed again. A page of a test is always updated. Fault 5 of the second attack. |
| choosing a file | A page that sends one with `pack(input.files[0], ...)`. Today a press that sends a file is "not tested here", and `ann packs` with the request written out tests the action. |
| answering a `confirm()` box | A delete button that asks first. Today the press is "not tested here". |
| Enter in a field, a key, a checkbox, a radio button | Forms of the booking application sent by Enter; none of its faults needed it. `types` sets the field and sends `input` and `change`, no key. |
| closing a page | A person with a live page open keeps it through the whole test. |
| a page step in a list (`plays`) | Signing in through the page in every test. Lists hold requests only. |

## Written down, not built

- **The requests `check` makes up do not learn from what a page sends.** An action that only a page
  test reaches is reported `never sent`, and no random request is made for it. Seen on
  `gaps/page-script`, whose one test became a page test. A plain test that sends the request keeps
  the action in the random runs.
- **A page's script is not shut in.** It runs in node with the developer's files and environment
  (jsdom is no sandbox). The guide says so. A script nobody read, from a package, is the risk.
- **Time with a page open is bounded by step.** One `after` stops the time at most 10,000 times
  for open pages, about three days of one live page; `after 24h` thirty times passes a month.
