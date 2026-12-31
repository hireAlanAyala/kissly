# Checks we did not build, and why

**Kissly speaks only when it is certain. A message that is sometimes wrong
teaches people and agents to pass over all of them, or to bend good code
until it is silent.**

Read this before you propose a new error, warning or report. Asked for by
the owner, 2026-12-28.

## The bar

A check is worth building when all of these hold:

1. **It is ours.** The mistake is one in every application, whatever the
   business (`decision-grading-tools.md`).
2. **It is certain, where it speaks.** The build refuses only what is wrong
   in every case, and has no warnings (`decision-build-rules.md`). What only
   a value can show is said where the value is: by the running page under
   `dev`, by a page test, by the server.
3. **There is something to write instead**, and writing it ends the message.
4. **It happened.** An application, or an attack on one, met it.

## What did not meet it

| The check | Why it looked good | Why not | What we do instead |
|---|---|---|---|
| The build says: this signal copies a server's value | On a live page the copy goes out of date. It happened in two rounds | Not certain: a copied id that never changes does no harm, and the code looks the same | The page says it under `dev` when it sees the server's value change and its own stay (being built). The guide shows how to write it |
| "This action handles fewer cases than its siblings" | `reopen_room` dropped only the mails that wait, its four siblings also those being sent. It would have pointed at two faults | A guess about the business: actions differ for good reasons, and nothing in the code says which reason is missing | `audit.txt` shows each step an action makes, so that the difference can be read |
| "This button can be pressed twice" | A second press can save twice | Whether that is wrong depends on the action: a second comment is fine, a second order is not. The owner ruled that we do not guess (`decision-order-and-repeats.md`) | `check` sends requests twice. A constraint or an `assert` says what must not double |
| "A rule is missing here" | 22 of 36 planted faults had no test | Nothing can know a rule that nobody wrote (`decision-grading-tools.md`) | A new agent attacks the application. The guide says what to ask of each rule |
| Every refusal of an action fails a page's test | A page that offers what is then refused misleads people | An empty form is refused rightly | A page test reports such buttons, and does not fail for them (being built) |
| `check` fails for a new status that no test reached | Every such line is certain, and nothing makes anybody close it. In the example shop 17 stood until a person looked | "Nobody got there" is certain, "this is wrong" is not. See below | `audit.txt` lists it, and `level-growing.md`, step 4, has the agent close each one its change added |
| Advice about style in a page's script | Long scripts are hard to read | Not a mistake, and other tools do it | Nothing |

### A new status that no test reached

Proposed by five reviewers (agents, each asked alone) and settled by the
session that coordinates the work, 2026-12-31. The owner has not ruled on it. It
leaves his ruling as it was: what is new among statuses never fails
(`../plans/check.md`, ruling 4 and the five rules).

- **It would find little.** Of the 22 planted faults that no test found in the
  second booking application, the action of 21 had every status reached. So it
  could have named one at most. The shop's 17 hid no mistake.
- **The ways past it make an application worse**, and `check` sees none of
  them: an `assert` on what can happen, two statuses made one, a status taken
  out, a test that gets there and looks at nothing, one `mv` that accepts the
  whole list, new steps too.
- **Some cannot be closed.** Five of the 17 happen only after a power cut, when a
  worker's end comes again, and `check` does not play that.

**What would open it again:** real mistakes that sat behind a status no test
reached. The first thing to look at is the first booking application: how
many of its 17 faults without a test did? That is not recorded. Or a trial in
which agents given step 4 leave such lines open, and agents given a failing
`check` close them without the harm above.

## Not decided yet

| The check | What is missing |
|---|---|
| The build refuses text put into a name that nothing declares (`nme = this.value`) | Whether it can be certain: a page may mean to make a name for all its scripts. A function that is called and that nothing defines is refused since 2026-12-30, in scripts too (`client_function_unknown`) |

## When to look again

A line here is not closed for good. Open it when the reason in the third
column no longer holds: the code has come to say what was only a guess, or a
place was found where the mistake can be seen for certain. That a mistake
happened once more is not enough: it makes the check more wanted, not more
certain.
