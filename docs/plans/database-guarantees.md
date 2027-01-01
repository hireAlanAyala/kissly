# The database's guarantees: one list, and what proves each

Asked for by the owner, 2026-12-27: "not for the adapter feature but for
centralizing this requirement and shooting for correctness". A design and
two reviewers who had only the question; all three gave the same answer.

`../internal/decision-database-adapter.md` lists 35 guarantees. Read
against the tests: 8 are proved, 17 in part, 10 not at all, and none of
the nine of the floor is proved whole. The page was wrong in four places a
day after it was written.

## Decided

- **One list in the code**, as the build's errors and the fuzzers are:
  `src/database_guarantees.zig`. The page is written from it, and a test
  compares the two.
- **A guarantee is its claims.** "A save goes in whole" is several things:
  after a statement that fails, a COMMIT that fails, a process that is
  killed. Each claim names the tests that prove it, or what is missing.
- **"Held" is computed and not typed.** A claim is held when it has a test
  of the mistake, a test of correct code beside it, and a break: the edit
  to the framework's own code that the test must catch.
- **A break is data**: the file, the text, the wrong text, the test that
  must fail. Every commit checks that the text is still there once. A
  command makes each break in a copy and sees the test fail, by its own
  check and not by a compiler's error; it runs before a release and at
  night, not in the gates.
- **What does not hold is shown first**: what happens, who is hurt, what
  to do until then. Where it can be, a test asserts the wrong behaviour of
  today, so that whoever repairs it must change the list.
- An open claim does not stop a commit. An open claim of the floor stops
  the release to somebody else's computer.
- **No interface, and no code moves only to be together.** One thing is
  parted because it is wrong today: who reads SQL (5b). Two facts are kept
  twice and will be kept once, after the branches that change those files:
  what an error of SQLite's means, and how a connection is opened.
- Not in the list, since a list holds only what was thought of: a
  simulation that mixes faults and checks the whole floor after every
  step.

## Order

- [x] 1. The list, its checks, the page (`src/database_guarantees.zig`,
  `../internal/database-guarantees.md`).
- [ ] 2. The two that everything rests on: a COMMIT that fails is never
  "saved", and a server killed right after "saved" has the save.
- [ ] 3. The proofs that need no change to the framework.
- [ ] 4. SQL in a helper that is given `db`: tried first, then refused by
  the build or read by it. The owner sees it before it is built.
- [ ] 5. `ON CONFLICT REPLACE` in `schema.sql` refused.
- [ ] 5b. One reader of SQL, the database's, asked by the build, `check`
  and the server ("Who reads SQL", `../internal/decision-database-adapter.md`).
  Reading a handler's strings stays with its language. The same statements,
  good and bad, are given to the build and to the server, and both must
  say the same.
- [ ] 6. A query that does not end is stopped, its cost measured first.
- [ ] 7. With the branches that own them: one server by any name, the
  causes, backup and restore, what the log proved.
- [ ] 8. The breaks run by a command: built (`zig build scripts -- guarantees`).
  The simulation of the whole floor is not.
