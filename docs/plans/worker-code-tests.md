# Put off: finding mistakes in a worker's own code

**Not next (owner, 2026-12-27).** Workers are to be small enough that
there is little in them to test: a worker carries, an action decides
(`../internal/decision-workers-carry.md`). To be built if real applications
show that such workers still go wrong. What follows is the design as it
was.

**Back on the map** (owner, 2026-12-29, stage 3): of 49 real mistakes in the
booking applications, 11 came from a service that was slow, late or failed
(`ideas-kept-and-dropped.md`).

**Begun 2026-12-29**: the parts below that need no new words. The same day four
agents of four that mended an application wanted to run a worker's own code, and
could not (`repl-trial.md`).

A worker is the one place an application talks to the outside: it charges
the card. Our tests never run that code; a step only says how it ended. So
nothing of ours finds a wrong amount, a card charged twice, a refusal read
as "no answer", an empty answer taken as paid, or a worker that hangs. Not
built.

Designed 2026-12-27 in a short session; both advisers were given the same
brief. Decided by Claude where they agreed. The words of the syntax are
the owner's to see first.

## Decided

- **The worker's real code runs, and the outside is ours.** Its process
  has no network but our stand-in, by the kernel and not by its good
  behaviour. Where the machine cannot do that, the run is refused.
- **Two kinds of finding, both built.** First what needs no test: each
  worker is run with data that a test really gave it, twice, against a cut
  connection, no answer, 500, 400, 402 and an empty 200. Then steps
  written by the developer, which say what is sent and what is answered.
- **It fails by itself on**: a worker that does not stop, and one that
  goes somewhere it did not name.
- **It writes down for a person to read**, in a file that is committed:
  what each worker sent, and how each case ended. "Empty 200, then
  payment_charged" stands out there, and so does every later change.
- **Two tries that send different things are shown by field**, with both
  values. A new `key` at each try is a card charged twice. A time stamp is
  honest. One field at one address can be let through, never a whole
  worker, and it stays in sight in the file.
- **Time and random numbers in a worker are not held still.** It would
  have to be built in every language and in libraries that are not ours,
  and it would hide the new key. What differs between the tries is written
  as `<varies>`, so the file stays the same.
- **Answers may be saved from the service's own test account**, by a
  command apart from the tests. A written answer is what the developer
  believes; this is what closes the gap.

It changes a line of `check.md` ("Kept out: running the real workers").
Its reason was that a run would not repeat. With the outside ours, it does.

## The advisers differed

The architecture chat would build the written steps first: without them the
tool cannot tell right from wrong. TigerBeetle's reader and the design
would build the other first: it finds the double charge and the hang with
nothing to learn. Taken: the second. And whether two different tries fail
or are only shown: they fail, field by field, until let through.

## Not found, and to be said in the guide

A service that answers otherwise than the test says. Mail sent without
HTTP, and libraries that insist on their own address. A worker that sends
nothing where it should have asked.

## Order

- [ ] The five mistakes planted in the shop's worker, as the measure.
- [ ] The process with no network but ours, and the limit for one that
  hangs.
- [ ] The broken answers, the two tries, the file.
- [ ] The syntax for where a worker may go, and for the written steps:
  shown to the owner first.
- [ ] The written steps.
- [ ] The command that saves real answers.
