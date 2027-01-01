# Plan: one person is deleted from the past, and the rest can still be replayed

**State, 2027-01-01: the owner's idea, saved and put far ahead in the roadmap. Thought and
not designed, and nothing is built.** It waits for `requests-in-a-bucket.md`: until a server
keeps its past in files, there is no past to rewrite.

Asked by the owner: "if we delete by rewriting history can we replay? And can this be done
while writing more history?" Yes to both, with what is said below.

## First: the simple way

- [ ] The person is deleted from the live database by an ordinary action.
- [ ] A new copy of the database is made.
- [ ] Every older copy and file is ended.

Nothing is rewritten, and no old file is missed. It costs the past before that day. For
many applications this is enough, so it is built and tried before the other.

## Then: rewriting

For a developer who must delete a person and must keep the past of everybody else.

While the site runs:

- [ ] The live database first, so that no later file holds the person again.
- [ ] Each copy of the database is given the same deletion. It is ordinary SQL.
- [ ] Each finished file is written again beside the old one, and takes its place once it
  stands whole. Saves go on into the newest file. Stopped half way, it goes on from
  there: which files are done is known.
- [ ] The old files are really gone, from the bucket's own earlier versions too.

What can be replayed after it:

- [ ] **Values are replaced, and no record is taken out.** Taken out, later saves no longer
  fit: an order without its customer, a stock that is wrong. The same value is replaced
  by the same everywhere, or two rows that belonged together no longer do.
- [ ] **The saves still apply**, so any past moment can be brought back.
- [ ] **A request may answer something else**, when it looked at a value that was replaced.
  Each rewritten record says that it is one, and `replay` says so and not only "different".

Whose it is:

- The developer's code says what belongs to a person. The server cannot know whose data a
  record holds.
- Kissly finds the files, rewrites them, and says which are done and which could not be.

## Not solved by it

- A name in somebody else's notes, and a copy on a laptop.
- A developer who must be able to prove that the past was never altered cannot also
  rewrite it. They keep what the law asks for as rows, and end the rest.

## Open

- [ ] How the developer says what to replace, with no new primitive if it can be had.
- [ ] What a replaced value is: it has to pass the table's own rules (`CHECK`, `UNIQUE`).
- [ ] How long a rewrite of a year takes, and what it costs the bucket.
