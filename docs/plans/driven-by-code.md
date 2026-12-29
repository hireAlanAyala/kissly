# A site that code can drive

The owner's goal from the start, said on 2026-12-29: sites and services are
more and more driven by an agent over MCP, and "I wanted the entire website to
be scriptable in code easily from the cli if necessary". **A goal, not a design.
Nothing is built.**

## What is there already

- Everything a person does is a named action at one address, sent as JSON.
  There is no second way in that only a browser knows.
- The rules are in the action and not in the page, so code meets the same ones.
- Who sends a request makes up its id, so to send it again after a cut
  connection does not do it twice.
- An action ends with a named status (`sold_out`).
- The tests hold a real example of nearly every request.

## What is missing

Tried on the example shop with `curl`, 2026-12-29: a product was created, and the
answer was 200 with an empty body.

1. **The answer is a page.** Its status is not in it. Code has to read HTML to
   learn whether the order was placed.
2. **Nothing lists the actions for a caller**, with what each takes. MCP asks for a
   description of the inputs. The owner turned down schemas in comments
   (`input-limits.md`), so the first thing to try is what is already written:
   the action's name, its statuses, and the requests of its tests as examples.
3. **Code has no way to sign in.** There is the browser's cookie and nothing
   else. A key for a program needs its own rules: whose it is, what it may do,
   how it is taken back.

## The shape to begin from

One door, and two that use it: an answer for code (the status, and the data the
page was drawn from), then a command line and an MCP server that both read the
same list of actions. The developer writes nothing twice. Which actions an agent
may call is the developer's to say, and none by default.

## Hard, and to settle before any syntax

- What data code is given: the rows a page's read returned may hold more than
  the page shows. To give them all would leak.
- Charging a card or deleting something: who asks the person first.
- A page is free to change; what code reads becomes a promise.
