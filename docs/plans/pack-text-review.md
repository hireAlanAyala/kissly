# Text that looks like a file's address: a TigerBeetle reader's answer

2026-12-26. **Read** is in the clone; **supposed** is my reasoning. Nothing was built or run.

## The recommendation

**The mac decides what is a name. Text whose mac does not hold is text: it is stored as written and nobody is told. A name whose
mac holds is ours, and only then may the commit be refused, with its reason.**

An unfinished upload has no name, because the mac is made only at the end (read: pack.md, section 2). So refusing a bad mac does
not protect an unfinished file. It refuses text. The approved rule "a commit that names an unfinished upload is refused whole"
becomes "an unfinished upload cannot be named". That changes the approved wording and one test rule (section 7: "a name written
out by hand ... its commit is refused"), so it is the owner's to approve.

Why refusing text is worse than unhelpful:

- The project's own guide says a handler answers what a user can cause, and refusals underneath are for what only a bug can cause
  (read: `where-a-rule-goes.md`). TigerBeetle draws the same line: operating errors are handled, programmer errors stop (TIGER_STYLE).
- **It can lose a worker's result.** A worker charges a card and names an action with a note in its data. The note holds such text,
  so the completion is refused. The failure action is given the same data (`named.data`, read: `protocol.zig`). If it stores the
  note it is refused too, and the dispatch ends there (read: `failures.md`, `where-a-rule-goes.md`). No person did anything wrong.
- Such text already in a row fails every later action that copies it, and each refusal takes one of the record's 256 slots.

## 1. Each case

| Case | What happens | Who is told |
|---|---|---|
| Typed by hand, cut short, another site's | Stored as text. No claim | Nobody in production. Under `dev`, one log line: "write 1 of .add_comment holds text shaped like a file's address that no upload here made; stored as text" |
| Expired: the mac holds, over an hour old, no commit named it | Refused whole | The person: "A file was added too long ago. Nothing was changed. Please add the file again." The record: a cause of its own (`pack_expired`, application), the write's number, never the name |
| Somebody's public file | Stored; the claim is already there or is made. The link works, as public means | Nobody |
| Somebody's private file | See below | |

The page can say it: `Words.needs_script` already gives one cause its own sentence (read: `failure_page.zig`).

**A private name is the case that matters most, and the approved design lets it through.** Pasted in a comment it is harmless: it
shows as text, and its address answers nothing. Put in the *file's own field* it is not: "already claimed" is accepted, the row is
now the attacker's, and `page.pack` serves the file to them. The name is random, so they must have seen it: someone who once had
access, or a page or log that showed it. The handler cannot catch this, since it sees one string and no sign of its age.

A second rule, which can be approved apart from the first: **in a person's action, a private name is good for an hour after its
upload began; after that only if the rows given to this handle already held it.** Otherwise refused: "This is the address of a
private file. Nothing was changed. Add the file itself." A form that sends back the row's own name passes, and so does a call sent
again within the hour. The price: a private address pasted in a comment is refused too, as the server cannot tell the two apart.
Workers' ends and crons are exempt: their data is the developer's code's. Look in the rows, not the request's body: JSON can
write any letter as an escape, so searching the raw body is easily evaded. The search runs only when an old private name appears.

## 2. How the server tells, and what I rejected

By the mac, wherever the name stands in the text, so names inside Markdown or JSON are claimed too. Claiming too much costs disk
only. Rejected:

- **Refuse all look-alikes** (as approved), or only whole values that look like one: a comment that is just a pasted link fails.
- **The page marks which values came from `pack`**: exact, but a second channel that every client, test and worker must speak. For
  a name whose mac holds it adds nothing.
- **The handler says which value is a file**: a new word, and forgetting it deletes a file two hours later.
**The strongest objection to mine:** a real name damaged by the developer's code (cut to 100 letters, say) is stored without a
word, and its file is deleted two hours later. The approved design catches that one. It never caught a name with its beginning cut,
or `"hello"` in an image column. The `dev` line and a picture that fails at once are what is left.

## 3. Does it weaken "a row never points at a file that is not there"?

For a whole name this server made: no, given the first repair below. For anything else: yes, in one place, the damaged name above.
The promise should read: "a name this server made is never stored unless its file is finished and kept".

Holes in either design:
- **Changed `SECRET_KEY`.** A fresh upload's mac stops holding. Today's rule refuses it; mine would store it as text, and its file
  would be deleted. Repair: sign names with a random key kept in the server's own table, not one derived from `SECRET_KEY`. This
  also stops two sites on the development default key from accepting each other's names. **My rule should not ship without it.**
- **Escaped slashes.** PHP's `json_encode` writes `/` as `\/` by default. A search for `/engine-pack/` in a dispatch's JSON then
  misses a real name: unclaimed, deleted, no word. Search for `engine-pack` and accept both forms, with a vector for every SDK.
- **A name built into the SQL text** is not in the parameters, so it is not found. Say so in the guide, or search the SQL too.
- **No mac can close this one**: it proves the upload finished, not that the file is in *this* folder (a restore without it).

## 4. What a developer must know or write

Nothing for ordinary text: comments and notes work. For files: store the name whole, as given. Check in `route` or `handle` that a
file field holds what you expect and answer a status, as for any field; a check of the ending, as in the design's example, also
passes `"x.jpg"`. Forget it, and a crafted request puts a broken picture in that person's own row, as it could with any text.
Without the second rule they must also know that a private name works like a key; `UNIQUE` on the column stops most reuse. If they
forget, somebody reads another person's payslip. That is why I would have the framework hold it.

## 5. What I am least sure of

- The private rule's false refusals: a handle that takes an old private name from the request without having read its row. I think
  that is the attack itself, but I have not tried it on real applications. I suppose the rows are still at hand at the commit.
- An expired name inside a worker's end: refused, and only the failure action hears. It takes someone planting their own unused
  upload in text a worker reads from outside. Rare, but the lost-result problem above in miniature.
- The cost at the worst: an answer of 256 KiB (read) has room for some 2,300 look-alikes, each perhaps an HMAC. Check the exact
  shape and the time first, and measure that case, not only the usual one.
