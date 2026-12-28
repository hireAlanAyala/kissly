# What you do not have to think about

With Kissly you do not design around races, crashes or architecture. They
are settled, in the same way for every action, so that your work is the
business: what a customer may do, when, and what it costs.

This page says what that covers, and where it ends.

## Races

**One change runs at a time**, from reading its rows to saving its writes.
What your handler checked is still true when it saves.

```ts
// [handle] .create_order
if (ctx.prefetched.product.inventory < ctx.data.quantity) return "insufficient_inventory";
```

Two people order the last lamp at the same moment. One gets it, the other
is told. There is no lock to take, no transaction to open and no isolation
level to choose.

Still yours: **what a person saw may be old.** Someone opens a page, goes to
lunch and presses the button. When that matters, send what the page showed,
such as the price or a version, and compare it in the handler.

## Crashes

**A change is saved whole, or not at all.** A handler that throws, a process
that dies or a server that is killed leaves nothing half done. The server
starts your handlers again by itself, and the failure is kept so that you can
play it back.

A worker ends in an action: the one it names, or the one you named for when
it fails. If its process or the server dies, that second one runs, so a
payment does not stay "waiting" in silence.

Still yours: **what already happened outside.** A card may have been charged
although no answer came. Send the same key each time you ask, and the
company charges once
([naming what the worker does](workers.md#naming-what-the-worker-does-for-the-service-it-calls)).

And one crash we do not cover: when the machine itself loses its power, the
last seconds can be lost, a save or a worker's end among them
([what a restart does](workers.md#no-automatic-retries-and-what-a-restart-does)).

## Architecture

There is one place for each thing, and the build refuses another:

| Question | Answer |
|---|---|
| Where is a request read? | `route` |
| Where is data loaded? | `prefetch` |
| Where is it decided and saved? | `handle` |
| What does the person see? | `render` |
| Where is another service called? | a worker |
| What runs on a schedule? | a cron |

No layers to choose, no queue to run, no cache to keep right, no state
library. A whole application cut this way:
[an application in parts](an-application-in-parts.md).

Still yours: your tables, and what each action is allowed to do.

## What is left

The rules themselves. Kissly cannot know that a refund should be half, or
that you forgot to say so. [Testing](testing.md) is about finding out, and
[where a rule goes](where-a-rule-goes.md) about where each one lives.
