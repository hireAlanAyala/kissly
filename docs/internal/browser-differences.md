# Where the browsers differ

Every place where Firefox, Chromium and WebKit behave differently in a
way that touched Kissly, and what we did about it. The open ones come
first. **The two that hurt people today: a save can be sent several times
by the browser itself, and nobody can stay signed in on
`http://localhost` in WebKitGTK.**

Measured on 2026-12-31, headless on Linux, with Chromium 159, Firefox
162.0.2 and WebKitGTK 2.54.6, unless an entry says "not measured again".
Chromium and Firefox run in the gates (`zig build test-client`). WebKitGTK
is run by hand (`browser_test.js --browser=webkit`). **Safari and phones
were never tried**, and Safari's network code is not WebKitGTK's.

"Section E" and the like are sections of
`packages/client/test/browser_test.js`.

## Open

**A save is sent again by the browser itself.** When a connection closes
before any byte of the answer, the browser may send the request again,
without telling the page. If the server had saved the first, the action
runs once more each time.

- Firefox: until it has been sent 10 times, on a new connection too, by a
  form and by `fetch`. Now and then it stops earlier.
- Chromium: once more for each connection it has open and idle, then once
  on a new one. With one idle connection that is 2, with six we saw 7. A
  request whose first connection is new is sent once, unless Chromium
  had opened a spare.
- WebKitGTK: a GET is sent again, a POST is not.

It happens only when the server, or a proxy in front of it, dies with the
request in hand: the server answers every request it has read. The
application protects itself with an id the page makes
([rules](../guide/rules.md#the-browser-may-send-it-again-by-itself)); that
Kissly adds nothing of its own is
[decided](decision-order-and-repeats.md). Section E checks one idle
connection (`differs.sends`). It fails in WebKitGTK, because it expects
the GET to be sent once.

**WebKitGTK drops our cookie on `http://localhost`.** It keeps no `Secure`
cookie over plain HTTP; Chromium and Firefox make an exception for
`localhost`. Whoever develops with it is a new visitor at every request,
and cannot sign in. Over HTTPS all is well. The guide says so
([sessions](../guide/sessions.md)). No test.

**WebKitGTK shows a live update late over plain HTTP/1.1.** It holds the
end of each piece of a response until more bytes arrive, so an update
appears with the next one or with the heartbeat, up to 30 seconds later.
Over HTTP/2, which a proxy speaks over HTTPS, it does not (not measured
again). The guide says so
([a proxy in front](../guide/build-dev-deploy.md#a-proxy-in-front)). A
heartbeat right after each update would mend it; that is not built. It is
also why sections P and Z fail in WebKitGTK: with bytes sent after each
update, both pass.

**A tab too many.** A browser opens six connections to a site over
HTTP/1.1, and each live page holds one. Our limit of four live pages for
one visitor is reached first, in every browser, and the fifth tab says
that it is not live. Without that limit, Chromium and WebKitGTK leave the
seventh tab blank, and Firefox loads it without its updates. Whether a tab
nobody looks at should keep its place is open. Not measured again; the
numbers are in [client-travel.md](../plans/client-travel.md), Open 5.

**A closed live page may keep its place for 5 seconds in Chromium**, which
sometimes keeps the connection to use it again. A page that asks again
takes the place over sooner. Not measured again; section P accepts both.

## Unexplained

**An image's `load` or `error` did not arrive, in Firefox, a few times.**
The page's handler for it then does not run. Whether the browser never
sent the event or the engine lost it is not known, and 660 further loads
did not show it. Sections R and T. Pull request 232, open today, makes the
tests say which of the two it was the next time; the first case is in
[todo.md](../plans/todo.md), "An image's own error".

## Mended

**A second tab of a live page got no updates in Firefox**, which holds a
second request for an address until the first has ended, and a live page's
never ends. The engine's requests say `cache: 'no-store'`
(`requestOf`, `engine.js`). Section A, "a second tab".

**An event could reach an element before its handler was there**, such as
a frame's `load`, in all three, each at a moment of its own. The engine
listens on the document from before the first element (`arriving`,
`engine.js`). Section U.

## Worked around

**When a response counts as begun.** Firefox tells the page of a response
only when the first byte of its body arrives, also with `no-store`;
Chromium and WebKitGTK at its headers. So the engine starts from the first
byte, and its 30 seconds mean the same in all three (`engine.js`). Section
M, "headers and no byte of a body".

**Forgetting pages at a sign-out.** Told `Clear-Site-Data: "cache"`,
Chromium and Firefox forget every page they kept; WebKitGTK forgets those
of its back/forward cache and shows the copy on the disk. So every page also
says `Vary: Cookie`
([decision-sessions.md](decision-sessions.md#back-after-signing-out)).
`sign_out_page.js`, run by hand for WebKitGTK.

**A refused upload.** When a store refuses a large file before it has all
arrived, Chromium gives the page the answer (403), Firefox and WebKitGTK
only a network error. So the engine never trusts the upload's own answer:
it asks our server whether the file is there (`nameOf`, `pack.js`).
Section Y checks the question, not an early refusal.

**Which events of `<body>` belong to the window.** The browsers declare
them in different places. The engine asks the browser instead of keeping a
list (`windowEventsFind`, `engine.js`). Section R.

**Removing the element that has the focus.** Chromium sends it a `blur` at
once, in the middle of an update; Firefox and WebKitGTK send none. A
handler written in the page does not run during an update, so it behaves
the same in all. A listener added with `addEventListener` runs in Chromium
only. No test.

**Selectors.** Chromium and WebKitGTK take an unclosed one such as
`:is(a]`, Firefox refuses it. The build refuses only what all three refuse
(`src/client_selector.zig`); for the rest the browser says so when the
answer is applied. Section W runs the build's cases in each.

## A test accepts both

- **Going back to a live page.** Chromium and WebKitGTK show it as it was
  left. Firefox loads it again, so what was typed in it may be gone: it
  does not keep a page that has a request open. Section H
  (`differs.cachedWithStream`), section Z.
- **A response that is cut** is an error in the console of Chromium and
  WebKitGTK, and nothing in Firefox's. The page is told the same in each
  (`networkError`, section I).
- **A call replaced by a newer one at once** may never reach the server in
  Firefox. Section C waits for the last one only.
- **Driving Firefox in a test.** It types into an element edited in place
  only where a caret is, and scrolls to the caret a moment after a key
  (section AA). It also answers a test while the page waits for a
  synchronous request (pull request 232). No user sees these.
