# Plan: a wrong answer on a live site can be played back

**State, 2027-01-01: the gap is written down (the owner: "Document the request
saving gap"). TigerBeetle's adviser was asked the same day; what came of it is below.
Nothing is built.**

## The gap

A live site keeps what went wrong, and little of what went well. But the worst
mistakes go well: a customer is given $40 back where it should have been $60,
nothing stops, and no record is made. Then nobody can see what the action was
looking at when it chose 40.

| | What a live server keeps without a setting |
|---|---|
| An action that failed | That it failed, and why. Its request and rows only with `--failures=inputs` |
| An action that saved | What it saved, as SQL, in the log beside the database. Not the request, and not the rows it decided from |
| An action that refused (`out_of_stock`) | Nothing |
| A page that was shown | Nothing |

`start --failures=calls` keeps every request and its answer, and `kissly replay` runs
them again. It is made for `kissly dev`, and is not fit for a live site:

- **Nothing bounds how long it keeps them.** It holds a number of records, at most
  16,384: minutes on a busy site, months on a quiet one.
- **Requests that went well push out the failures**, since both share one file.
- **It holds customers' data**: bodies, rows, and the random seed from which every
  code the action drew can be worked out again.
- **Its cost on a busy server was not measured.**

The page the site opens with tells of a wrong refund that is played back. On a live
site that is not true without this setting.

## Beside TigerBeetle

TigerBeetle writes each request in its log before it runs it, reads too, whether it goes
well or not. The log holds the newest 1,024 batches, for its other machines and for
recovery, and not for asking why. `--aof-file`, off by default, keeps every one.

Their code changes too: each entry names the release that wrote it, and an upgrade
waits until the old release has run its own. We cannot run every past version of a
developer's code, and SQLite recovers without it. So we keep what was saved, and that
stays. **Not keeping the request costs us no correctness and no recovery.** It costs the
answer to "why", and the check, on a live site, that the same input gives the same
answer.

## What it should be

After TigerBeetle's adviser (2027-01-01); its claims about both sources were looked up.

- **Off, until the developer turns it on** (the owner, 2027-01-01: most of our users are
  "not that serious and can tune up the seriousness"; the adviser says off too), and the
  start says which: `requests kept: none`, or for how long.
- **Saves and refusals, not pages.** Kept: what the action was given, its status, what it
  wrote, the request's reference and the fingerprint of the code that answered. Not the
  page it sent, which is most of the size.
- **Files of its own, one for each hour**, in records of their real size. The time the
  developer writes, 30 days at most, is kept by deleting whole files. A limit in
  bytes beside it: when that comes first the oldest hour goes, and the server says so.
- **Written after the save, not waited for on the disk, and no part of it.** A full disk
  is counted and said, and the site runs on. Nothing is ever recovered from it.
- **An action is kept or not, never part of it.** An action that is given a password says
  that it is not kept: its record has who, when and the status, and `replay` says "not
  kept". Taking a field out would leave a record that looks as if it could be replayed.
- **The random seed is not in it.** The server works it out again from the reference and
  its key.
- **A customer who asks to be deleted** is covered by the time limit. No tool for one
  person.

Turned down: writing requests before they run and waiting for the disk (0.1 ms to
several for each save, and our own log is not waited for either); an index; rebuilding
data from requests.

Cost, worked out and not measured: 1 to 4 microseconds for a usual save, and 1.7 GB a day
at ten saves a second. What to look at is the slowest save, when the disk stalls.

## Still to settle

- [ ] **Replay on the developer's own machine has no key of the live server**, so it cannot
  work the seed out. Either the server gives the seed when a request is taken off it
  by hand, or only actions that draw no random value replay there. Never: the live
  key on a laptop.
- [ ] **The log of writes is to go** (`one-durable-thing.md`), and holds customers' data for
  ever today. The adviser would first put the reference and the fingerprint in each of
  its entries: a wrong row then leads to its request and its deploy, with nothing new
  kept about a customer. Worth it only if the log stays a good while yet.
- [ ] How a developer says "this action is not kept", and what the build says of an action
  that is given a field named `password` and does not.
- [ ] The second adviser, on customers' data.
- [ ] Copies of the files: exports and backups outlive the time limit.
- [ ] The cost, measured by our rules: saves a second and the slowest 1%.

**Far ahead**: the files in a bucket, with copies of the database
(`requests-in-a-bucket.md`).

## Until then

The guide says it (`../guide/failures.md`, "A wrong answer that did not fail"). What
helps today: an `assert` on what must be true, which makes a wrong answer a failure
with a record; and a row that says why, saved with the change.
