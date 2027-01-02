# What was missing or awkward in our tools while the compiler was built (owner, 2027-01-02)

Asked: "Use as many framework tools as fit. Report of any missing tools or awkwardness in all
agents". Seven agents wrote about ninety lines in one night. These would be met by any developer,
the ones more than one agent met first.

## Wrong: mend with the next batch for the SDKs

- [ ] SQL put together of two texts with `++` is refused as no write when the second begins
  with SELECT (`handle_sql_not_write`). Four agents met it.
- [ ] `"a<b"` in a plain Zig `test` block is refused as markup (`client_literal_ends_in_tag`).
- [ ] `kissly dev` with a relative `KISSLY_CACHE` ends with a bare error and a stack.
- [ ] `kissly replay --all` says "skipped 0" when the server had dropped most of the calls (it
  keeps 8 a tick): a busy minute looks whole and is not.
- [ ] `assert`s of a Zig project are in no line of `audit.txt`.

## Missing: a developer has no way to do it

- [ ] **A test cannot use what an earlier step answered, nor a value it works out** (a hash,
  base64, a long text). Five agents wrote a script that writes the tests.
- [ ] **A test cannot send a body that is no JSON object**, which any caller can.
- [ ] **The random requests never use a value that an earlier request got**, so 6,400 of them did
  not reach two faults that a reviewer found by reading.
- [ ] **No test makes two calls at the same moment, or stops the server**: what is saved after a
  kill was shown with programs of our own.
- [ ] **Nothing shows that a test would fail if its rule were broken.** Each agent planted
  breaks with a script of its own. It is the strongest check they had.
- [ ] `kissly check` ends with 0 when it wrote `audit.txt` again, so a gate needs a second
  command to know that the kept one was stale.
- [ ] Nothing says when a cron last ran, or that it waits longer after failures.
- [ ] A page for "nothing was changed" after the actions' process died has no reference, so
  nothing joins it to a line of the log.
- [ ] `kissly dev` never says how long a save took, and the aim is about that.
- [ ] `kissly benchmark` knows actions and not a whole job of many requests, throws away what the
  program printed, and cannot hold two versions whose requests differ against each other.

## Awkward: a server run by something that is not us

- [ ] The server's lines carry no time, it writes no file with its process's number, and a clean stop
  ends with 143, as a kill does. systemd hides all three, and nothing else does.
- [ ] A server started on port 0 leaves two files in `/dev/shm` when it stops.

## Our own gates

- [ ] `gates.sh --quick` says a line too long after minutes: `tidy` is to be first and alone.
  Every agent met it.
- [ ] No step compiles every program without running one: what only `test-project` or a filtered
  run leaves out is found an hour later.
- [ ] A failed test stands under thousands of expected warnings of others. Say the failures again
  at the end.
- [ ] `src/dte/server.zig` and `src/annotation_scanner.zig` are within a few kilobytes of the
  blob limit, so each change first moves code out. Divide them once, on purpose.
