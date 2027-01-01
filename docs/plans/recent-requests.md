# Plan: a wrong answer on a live site can be played back

**State, 2027-01-01: the gap is written down (the owner: "Document the request
saving gap"). Nothing is designed in full, and nothing is built.**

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

TigerBeetle writes each request in its log before it runs it, whether it goes well or
not. The newest 1,024 are always there, and `--aof-file` keeps every one. It must: its
other machines run the same requests to come to the same data, by code that is
TigerBeetle's own.

We keep what was saved and not what was asked, because an application's code changes
with each deploy: old requests given to new code could come to other data. That
stays. This plan is about being able to ask why, and never about getting data back.

## What it should be

- **Off, until the developer turns it on.** It is a choice about their customers' data.
- **For a time the developer writes**, in hours or days, and the time is kept: a record
  past it is gone from the disk, and not only left out of a list.
- **Apart from the failures**, so that neither pushes the other out.
- **It has a limit in size too**, and says so when that comes before the time.
- **It is found from what the customer knows**: who, which action, about when. A
  failure has a reference on its page; an answer that looked right has none.
- **Saving is not slower** by more than a figure that is measured first.

## To settle, with both advisers, before the owner sees one proposal

- [ ] What must never be kept: a password or a card's number in a body. Does the
  developer name the fields, and what happens to one they forgot? A record
  without a field cannot be replayed exactly: what does `replay` say then?
- [ ] The random seed: kept, so that replay is exact, or left out, so that a sign-in
  code cannot be worked out from the file.
- [ ] Deleting one customer's data when they ask for it.
- [ ] Pages too, or only actions that save or refuse? Pages are most of the requests.
- [ ] After a deploy, an old request meets new code. `replay` says so for a failure
  today; is that enough here?
- [ ] The cost: requests a second, disk for a day of a real site, and a full disk.

## Until then

The guide says it (`../guide/failures.md`, "A wrong answer that did not fail"). What
helps today: an `assert` on what must be true, which makes a wrong answer a failure
with a record; and a row that says why, saved with the change.
