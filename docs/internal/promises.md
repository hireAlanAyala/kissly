# What Kissly promises

Draft, 2026-12-28. The owner: "We should lay out our promises."

Two layers. The first is what a developer gets, in their words. The second is
the small promises that hold it up, each with a test.

## What a developer gets

**You write the business. Kissly takes care of the rest, and that comes to five things.**

| | Promise | Held up by | Can we say it today? |
|---|---|---|---|
| A | **You never write code for races, crashes or half-finished work** | 1 to 9, 13, 18 to 23 | Nearly. Not yet: a slow query, a power cut, another program that writes |
| B | **You never decide where code goes.** Each kind of work has one place, and the build refuses another | The build's rules (`decision-build-rules.md`) | Yes |
| C | **Anything that went wrong can be run again and watched** | 15, 16 | Yes, when the call was recorded. Not a worker's own code |
| D | **A mistake we can see is refused before your users meet it**, with what to write instead | 17, the build, `check` | In part. Clearer errors are being built |
| E | **You can change a rule years later, and see what else moved** | `check`, replay, tests made from kept rows | Not proved. The experiments are for this |

E matters most and is the one we can prove least, so it says what to build and
measure next.

Promises 10, 11, 12 and 14 are what anybody expects of a serious tool. They are
kept and tested, and are no reason to choose Kissly.

**The site's chapter is the public form** (`site/docs/07-what-kissly-promises.md`,
the owner's words, which say where we are going). This page is the evidence behind
it, and says where we are. B and E are not in that chapter yet.

**The rule for both layers:** if we cannot say how a promise would be broken, it
is a slogan, and stays off. A small promise that holds up nothing belongs in the
reference.

## The small promises

Each with where it ends, and the test that fails when it
breaks. A promise without a test is a hope, and is listed as one below. The
35 about the database are written out in `database-guarantees.md`; the few a
developer leans on most are repeated here.

**The short form: what your action decided is saved whole or not at all, one
change at a time, and you can always find out what happened.**

## Saving

**1. A change is saved whole, or not at all.** A handler that throws, a write
the database refuses or a server that is killed leaves nothing half done.
- Ends: at the database. What a worker did at another company stays done.
- Test: "guarantees: a process killed between two writes of a save leaves neither"

**2. What your handler checked is still true when it saves.** One change runs at
a time, from reading its rows to saving.
- Ends: when another program writes to the database while the server runs, and
  at what a person saw on their screen, which may be old.
- Test: "mutation turn: a second mutation's rows are not read while the first is in flight"

**3. "Saved" is said only when it is, and "nothing was changed" only when nothing
was.** When neither is known, neither is said.
- Test: "guarantees: a request whose COMMIT returns an error is not answered, and the server stops"

**4. What was saved is still there after the server is killed.**
- Ends: when the machine itself loses its power, the last seconds can be lost.
- Test: "guarantees: a save that was committed is there when its process is killed"

**5. Time does not run backwards from one change to the next**, also when the
machine's clock is set back.
- Ends: after a restart, when the files beside the database were not kept with it.
- Test: "mutation time: with the clock set back every write's is after the last, a read's is not"

## Work in the background

**6. Work starts only if the change that asked for it was saved.**
- Test: "worker: the server dies at the COMMIT of a dispatching request; its worker never runs"

**7. Work that was asked for always ends in an action of yours**: the one it
names, or the one you named for when it fails. Kissly never runs the work twice
by itself.
- Ends: a power cut can lose the last seconds, the request for work among them.
  An action for failure that itself fails is kept until your code changes or the
  server restarts.
- Test: "worker: a restart with a dispatch unfinished: not run again, its failure operation commits"

**8. One slow service does not stop the others.** Each worker has places of its own.
- Ends: with the usual six processes, three services that never answer can hold
  them all.
- Test: "places: one worker's are its own; one more is refused whole, and names the worker"

**9. A cron never runs sooner than its interval after its last run**, and runs
after every start.
- Ends: a run can be late, a missed one is not made up, and a restart runs it again.
- Test: "cron: the next run starts an interval after the last one ended"

## Who is asking

**10. Nobody can make up who they are.** `ctx.user` is who your action signed in,
or null.
- Ends: with the server's secret key. A copied cookie works until its 30 days end
  or you revoke the user.
- Test: "sessions: a forged cookie, or one of the old format, is a new visitor"

**11. A revoked user is out at their next request**, on every browser, and their
open live pages close.
- Test: "sessions: a revoke ends the user's cookies; the next request names nobody, rewritten"

**12. Another website cannot change anything in a visitor's name.**
- Ends: a link from another site works, as it only reads.
- Test: "sessions: a cross-site write is refused before it is anyone's; from the site it signs in"

## The page

**13. An older read never replaces a newer one**, and an answer is applied whole.
Where a live page owns a part of the screen, only it changes that part.
- Ends: changes you send twice, or that arrive late, all run. Order and repeats
  are your rule (`decision-order-and-repeats.md`).
- Test: `packages/client/test/explore_test.js`, every order of a small world

**14. A live page is sent again when something it read is saved.**
- Ends: only with `// live`, and only while there is a place for it.
- Test: "streams: a write to a table its page read sends it again, one to another table does not"

## Finding out

**15. A failure that reached your code leaves a record, under the reference the
page shows.**
- Ends: the newest are kept, 256 unless you say more. In a flood some are only
  counted.
- Test: "failures: every failure takes a reference of its own"

**16. A recorded call, run again on the same code, gives the same answer.** So an
action is given its time and its randomness, and takes none of its own.
- Ends: for the code of a worker, which talks to the world. And only when the call
  itself was recorded.
- Test: "scaffolded project: replay --all gives every recorded call again, each alone"

**17. Every status an action can answer has an answer for the person.** The build
refuses one that has none.
- Test: "render: a switch on the status covers its cases"

## Running and updating

**18. An update answers the people who are waiting.** The server answers the
requests it holds, for at most five seconds, then stops.
- Ends: what takes longer is cut off. So is a worker in the middle of its run, and
  its action for failure runs at the next start.
- Test: "scaffolded project: a stop for an update answers every save, or never began it"

**19. A handler that hangs is stopped after five seconds**, nothing of its change
is saved, and its process is started again.
- Ends: requests that wait on the same process wait with it, and can fail with it.
  A slow query is worse: nothing stops one yet, and everybody waits for it.
- Test: "sidecar: response timeout → terminate → nothing applied"

**20. A full disk stops saving, not the site.** Pages are still answered.
- Test: "room: under 64 MB saves are refused and pages answered; at 128 MB they go on"

**21. A change to your tables happens whole, with its record, or not at all.**
- Test: see 29 in `database-guarantees.md`

**22. A backup is of one moment, and holds every save answered before it began**,
with the server running. Putting one back deletes nothing.
- Ends: workers that had not finished are named, and not run.
- Test: "backup: under saves without pause it holds every one answered before it began"

**23. A start never makes an empty database by mistake.** `create` makes it, once.
- Ends: `tiger-web dev`, which makes its own.
- Test: "create: once, and a start opens that database and makes none"

## What we do not promise

- **That your rules are right, or that none is missing.** `check` attacks what you
  wrote down. A pass means that nothing broke in what was tried (`mission.md`).
- **That something happened once at another company.** Send the same key each time.
- **That an action sent twice runs once.**
- **A speed.** We measure each change to the server, and give no number to rely on.
- **That your code works on the next version.** Not before the first outside person
  (`../plans/versions.md`).

## Hopes: what is not yet proved, or not yet true

In the order I would mend them:

| | What | Today |
|---|---|---|
| 1 | One slow query must not stop the site (19) | open: nothing stops a query |
| 2 | A power cut loses seconds and breaks nothing (4, 7) | no test cuts the power under a save. The tool for it exists (`src/framework/testing/power_cut.zig`) and tests `reset` only |
| 3 | Another program cannot write beside the server (2) | open: it can |
| 4 | A file you kept stays as long as a row names it | built, not on main yet (#188) |

`database-guarantees.md` still calls 22 and 23 open (its 32 and 31): they were
built after it was written. Its list is to be brought up to date.

And for all of them but the database's: a test is named, but nobody has written
down the edit that breaks the promise and seen that test catch it. Until then a
test here is a claim too. That is habit 3 of `../plans/our-own-practice.md`.
