# The gaps an application meets: what was tried, the verdicts, and what to do

Owner, 2027-01-02: "Have our design agent try and figure out the gaps, but ask them first to
extensively try to solve this with our existing primitives and report back." Then: "Write the
verdicts of the report down and make a to-do to address them".

Two designers built and ran small TypeScript applications, and counted. **No gap needs a new
primitive.** Most are mended by a page of the guide and by `kissly history`. One cannot be solved
by an application at all: more than one process for actions.

**Nothing here starts before the owner has recalibrated, after the speed loop** (`roadmap.md`,
"The order").

## The verdicts: the framework

| Gap | Verdict | What was seen |
|---|---|---|
| A person uploads a large file, and it becomes rows | **Solved with what exists.** A page of the guide | The page cuts the file into parts: 10 requests for 10,000 rows, 47 for 60,000. Nobody is a customer until one last save. The same file again changes nothing. After a kill the person chooses the file again, and the parts that are there are skipped |
| The server has the file already (a worker fetched or made it) | **Works, and is awkward.** One option on `unpack` | A worker hands on 4 KiB a run: 662 runs for a file of 2.6 MB, and each fetched the whole file again |
| More than one process for actions | **An application cannot solve it.** A number on the start line | Six requests that only compute ran one after another. One that took too long was killed at 5 seconds, and the requests that waited behind it failed too |
| Several writes in one trip | **No syntax.** Grouping is the server's work | One statement already writes about 1,100 rows a save. One action of a group that runs too long must fail alone |

## The verdicts: testing

Four faults were planted in a small shop.

| Gap | Verdict | What was seen |
|---|---|---|
| A test uses an earlier answer, or a value that must be worked out | **Possible, and awkward.** A page of the guide now, a saved history file later | `let` and SQL reach most values; a hash is pasted in by hand. The tests found 4 of 4 |
| The random requests use an earlier value | **Mostly the gap above.** One line in their design | They follow a value read with `let`. An id the server made is never picked up |
| Two calls at the same moment, or a kill | **No mend.** A page of the guide | One change runs at a time, so "at the same moment" is both orders, written as two tests. 8 refunds at once gave 1 refund and 7 refusals |
| Would the test fail if its rule were broken? | **Five lines of shell today.** Worth an option on `check` | Tests of the happy path alone noticed none of the 4. Doing it by hand changes the real source |

## To do

### No ruling needed

- [ ] **Guide, `files.md`: "A file becomes rows".** Parts from the page, and its three rules: the
  import's id is the file's hash; a part sent twice is `known`; one last save makes it real. A
  worker's way is for a file nobody is at a page for, and it holds its rows back until the end too:
  without that, half a file was to be seen after a kill.
- [ ] **The worker's limit says what to do instead** (`reference-limits.md`, `workers.md`): more than
  this is a file, so `pack` it and hand on its name, or hand it on in pieces, a run each.
- [ ] **Guide, testing: "A value the test does not know".** In this order: the page makes the id,
  `let`, SQL, a saved history file once `history` exists, a pasted literal.
- [ ] **Guide, testing: "Break it and see".** A break is a patch named after its rule, in
  `tests/breaks/`, and a short loop plants each.
- [ ] **Guide, testing: a paragraph on two calls at once and on a kill**, with the `dev` and `curl`
  lines.
- [ ] **Random requests take the id from the write**, not only from the request. One line in their
  accepted design.
- [ ] **`kissly reset` clears the record of calls.** Before `history`: old calls whose rows are gone
  would be printed among the new ones. Also in `todo.md`, "For our server".
- [ ] **Why did four processes for actions once make orders slower?** Measured on a rented machine,
  before `--actions` is ruled on.
- [ ] **The server groups small writes**, once it is planned: see the last line of the first table.
- [ ] **Try what was not tried**: files in a real bucket, quoted fields with a line break, two
  imports at once, who may see an import, the file's hash on plain http, a worker at work when the
  server is killed, and Zig and Rust projects.

### Ruled, and waits for its turn

- [ ] **`kissly history`, and a test that starts from a saved history file** (owner, 2027-01-02:
  "Yes we are doing" it). The guide and the hints name the saved file first and steps second
  (owner, the same day). `tools-missed.md` has the order of its parts.

### OWNER: to rule on at the recalibration

- [ ] OWNER: may a worker read a part of a packed file, `unpack(name, { from, bytes })`? Advised:
  yes. The 662 runs would fetch the file once between them.
- [ ] OWNER: the number of processes for actions on the start line, `kissly start --actions=4`?
  Advised: yes, once it is known why four were slower. Writes still go to one at a time.
- [ ] OWNER: `kissly check --breaks`, which plants each patch in a copy and says which no test
  notices? Advised: yes, after `history`.
- [ ] OWNER: `sha256()` and `base64()` in a test's SQL? Advised: wait. `history` covers every such
  function; add them only if people still write scripts that write tests.
- [ ] OWNER: does the build refuse a worker that posts to its own site? Advised: no, and the guide
  does not teach it. It needs a secret, and `check` never runs that code.
