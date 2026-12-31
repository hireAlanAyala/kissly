# Level Growing: the rules written down, and a test for each

For a project whose level in `AGENTS.md` is `growing` or `serious`. At
`sketch`, read this only for a part that takes money, signs people in or
decides who may do what (`level-floor.md`).

What it is worth: in a booking application, 76 written rules that had a
test were broken on purpose, one at a time, and every one was noticed. Of
the 61 breaks that got through in two such applications, 39 were of rules
with no test. And a test nobody saw fail may hold nothing: six rules were
once broken together, and 127 tests still passed.

What it leaves out: nobody else reads the feature, and nobody attacks it. A
rule nobody thought of is not found. The first attack on each of two
booking applications found 14 and 10 such faults.

## Which tool, when

Use the quickest one that can answer the question.

| When | Run | It tells you |
|---|---|---|
| Always, while you write | `kissly dev` | What the build refuses, at each save |
| After each rule | `kissly check tests/<rule>.test` | Whether that rule holds. Seconds |
| When something failed | `kissly replay <reference>` | The same call again, on the code as it is now |
| Once, when the feature is whole | `kissly check` | Every rule you tested, and some requests nobody wrote |
| Then | `git diff audit.txt` | What the feature changed in the rules |

Do not run the whole `check` after each edit.

For each feature, in this order.

## 1. Say the rules

Before code, add the feature's rules to `RULES.md`, numbered, exact enough
that two people would agree on every case. For each, ask:

- What happens at the edge: the last minute, the last seat, zero, midnight?
- What if it is done twice, late, by someone else, or from an old page?
- What if the outside service says no, says nothing, or answers late?
- Which older rule does it meet? What happens when both apply?
- How does a person get into this state, and which ways are our doing?
- What if nobody does anything until the time is over?
- What if it is undone, and then done again?

Where the request is silent, choose what serves the customer, and list it
under "Assumptions". Ask the person first only when a wrong guess would
cost money or cannot be undone.

## 2. Build it

- One action for each thing a person does. Rules go in `handle`, each
  refusal with a status of its own.
- What one value may be is a `CHECK` in the schema.
- Write it as "How the code is written" in `AGENTS.md` says.
- Run `kissly dev` while you work.

## 3. Test it

- One test for each rule, named by the rule: the case just inside it and
  the case just outside.
- A rule in two actions has two tests.
- The request most tests begin with is the next list of steps
  (`testing.md`). A test about that request writes it out.
- When a rule changes for new rows only, keep rows from before the change
  and begin a test from them (`framework/guide/testing-kept-rows.md`).
- When a page tells people what to do next, open the page in a test and do
  it. It must not be refused.
- Does it need a person, a request, the clock or a row? Use `.test`. If not,
  put it beside the function: `src/refund.test.ts`.
- When `check` shows a `given` to add, read each amount in it against the rule
  before you paste it. It is what the code did, not what is right.
- Run `kissly check`. It runs both kinds, and sends requests of its own.
- Break each new rule in the code and see its test fail. Put it back.
- When a page's own script holds a rule or sends an action, test it by using
  the page: `ann opens`, `ann clicks` (`framework/guide/testing-pages.md`).
- A worker's own code runs in no test. `check` runs it against a service that
  fails: read `workers.txt`. Try it against the service's test account too.

## 4. Read what changed

`git diff audit.txt`. `NOT REACHED` is a rule no test reached. Close each one
you added:

- **It can happen:** write its test, and see it fail.
- **It cannot:** make it an `assert`, if you can name the code that
  excludes it.
- **It can, but no test gets there**, as after a power cut: keep it, say
  above it when it happens, tell the person.

Never merge or delete a status to clear its line.

`NOT RUN` is an `assert` no test ran; one in a worker's code never does.
"Reached by" is not tested: the rule may still be wrong. Accept a new step only
if a row may go there.

## Done means

- Every rule in `RULES.md` has a test you have seen fail.
- `kissly check` exits with 0, and `audit.txt` is read and committed.
- No new line says `NOT REACHED`, or the person knows why.
- You tried the page in a browser.
- You told the person: the rules you added, what you assumed, what is not
  tested, and which parts nobody attacked.
