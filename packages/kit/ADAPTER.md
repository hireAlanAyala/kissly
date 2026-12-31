# Writing an adapter: the rules

An adapter runs a developer's actions, written in one language, beside the
Kissly server. These are the rules it is held to. How to build one is not
written yet.

`zig build test-kit -Dadapter=<folder>` runs an adapter against them and
prints, for each rule: met, NOT MET, not checked yet, or declared by the
author. It runs the adapter's code, with your rights.

## 1. Every phase says what happens next

Kissly makes it happen. Saying nothing is illegal.

| Phase | How it says it |
|---|---|
| `route` | returns whom the request is for, or that it is not its own |
| `prefetch` | returns what to read |
| `handle` | returns a status, and lists its saves with `db` |
| `render` | writes what the person sees with `page` |

So a phase never passes an error up. A function it calls may; the phase
settles the result. When a phase says nothing all the same, your adapter
does not guess:

- **An error comes up out of a phase.** Answer the call with a failure that
  names the phase and the action (`[handle] .add_note: why`). Nothing is
  saved. The process answers the next request as if this one had not been.
- **A catch that says nothing**, or a `throw` in a phase: your build refuses
  it where it can see it.
- **A render writes nothing.** Fail the request, in the render's name.

```ts
export function render(ctx, page) {
  if (ctx.status === "ok") page.html("<p>Saved</p>", {});
  // wrong: any other status writes nothing
}
```

Checked by the kit: a request that fails in each phase is answered with a
failure, and the requests after it are answered as before (`after-throw`).
Not in the kit yet: a phase that settles a helper's failure, and a render
that writes nothing (`phase-says`). What a build refuses, we read.

## 2. Everything Kissly offers, and nothing of its own

What your adapter does not have yet, it refuses in words. What a developer
can write in a few lines is theirs to write: you add no helper of your own.

Checked by the kit's app, which uses each thing Kissly offers (`everything`;
the app does not reach everything yet). That you added nothing is declared
in `adapter.json`, and we read the code (`nothing-added`).

## 3. One list holds every name

Every name a developer can use is a row of `packages/vectors/surface.json`.
A new name goes to all languages or to none. Each language keeps its own
way of writing it: the case of a name, how options, "nothing" and lists are
written, a type's name, who holds the bytes of a result.

Not checked by the kit yet (`one-list`): the list does not cover every name.

## 4. We do not stop a dishonest author

An adapter is code a person chooses to run, like any open source package.
The kit helps an honest author find mistakes and shows a user which rules
an adapter does not meet. A report that arrives with an adapter does not
count. "Official" is our word: we read the code and ran the checks
ourselves.

## Every other rule

Made from `packages/kit/rules.json`, the list the kit runs. A test fails
when the two differ.

<!-- rules: made from packages/kit/rules.json -->
| Rule | What it says | Who checks |
|---|---|---|
| `bytes` | it decodes every case of every required vector file, with the command it names for each | the kit checks it |
| `same-answer` | the same CALL gets the same answer whatever CALLs came before it, and in a fresh process | the kit checks it |
| `no-leak` | no byte of an earlier visitor's CALL shows up in a later answer | the kit checks it |
| `after-throw` | a request asked after one that failed, in any phase, is answered as it was before, in whatever way the language has for a phase to fail | the kit checks it |
| `nothing-left` | nothing a phase leaves behind reaches another request by way of what the framework gives it | the kit checks it |
| `phase-says` | every phase says what happens next, by its return or through db and page; a phase that says nothing, or passes an error up, fails its request and nothing is saved | the kit will check it; not yet: the kit's app has no action whose helper fails and whose phase settles it yet |
| `after-bug` | where a bug ends the process, only the request it was answering fails: no half answer is written, and the process that takes its place answers the next as before | the kit will check it; not yet: it is built with the share through a real server |
| `limits` | a value exactly at each limit is carried, and one past it is refused | the kit will check it; not yet: the requests at each limit, and one past it, are not written yet |
| `malformed` | malformed input is refused, and never answered as if it were good | the kit will check it; not yet: the damaged CALLs are not sent over the pipe yet |
| `memory` | its memory stays flat over a long run of CALLs | the kit will check it; not yet: the long run that measures memory is not written yet |
| `behaviour` | the kit's app, written in it, passes the shared tests | the kit will check it; not yet: the shared tests of the kit's app are not written yet |
| `failure` | READY only when it can answer; it ends when its socket closes; it leaves nothing behind; killed, the next one starts | the kit will check it; not yet: the failure kinds are not built yet |
| `hand-off` | every byte that passes through its own loop arrives whole | the kit will check it; not yet: the transfer test does not take an adapter's loop yet |
| `served` | a share of the same CALLs, sent through a real server, gets the same answers as over the pipe | the kit will check it; not yet: the share through a real server is not built yet |
| `tree` | the build's output for the kit's app equals every other adapter's | the kit will check it; not yet: no second language has built the kit's app yet, and nothing compares two builds |
| `everything` | it gives a developer everything the framework offers, in their own language: the kit's app uses each thing, and what an adapter lacks is refused in words | the kit will check it; not yet: the kit's app has requests, reads, saves, random and a sign-in; no worker, cron, live page or packed file yet |
| `one-list` | every name a developer can use is on the one list of all languages (packages/vectors/surface.json); a name on no row is not met | the kit will check it; not yet: the list does not cover every name yet, and no adapter prints its names |
| `benchmark` | it has its benchmark, which runs and prints its figures | the kit checks it |
| `messages` | its message for each situation names the developer's file and line | the kit will check it; not yet: the message rules wait until a second language has been through the kit |
| `clock` | an action cannot read the machine's clock in a phase | the author declares it; we read the code |
| `randomness` | an action cannot draw randomness other than the operation's | the author declares it; we read the code |
| `outside` | an action cannot reach the network, files, timers or another process in a phase | the author declares it; we read the code |
| `state` | nothing an action keeps in memory reaches a later CALL | the author declares it; we read the code |
| `one-core` | the shared core is linked once in a process, and the adapter has no hand-off of its own | the author declares it; we read the code |
| `nothing-added` | it adds nothing of its own to what the framework offers a developer | the author declares it; we read the code |
<!-- rules: end -->

A row of the vectors is passed over only when the vectors mark it (`skip`).
No speed is judged: a figure names its machine, or says "not measured".
