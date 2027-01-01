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

### A crawl that presses the buttons of pages

**Tried, and not to be built** (2026-12-29; the owner asked for the trial
alone, with the bar set before any result). `check` would have followed links,
filled forms and pressed buttons at random, as several people.

Sixteen mistakes were planted in two applications, each one that an `assert` or
a constraint notices when somebody gets there. Five seeds for each, the same
processor time on both sides; a find is two seeds of five.

| | Random requests | The same, most moves made on pages |
|---|---|---|
| Found, of the 8 kept aside | 1 | 0 |
| Found, of all 16 | 4 | 0 |
| Pairs of action and status reached, two applications | 147 and 178 | 98 and 108 |
| Moves in the same time | 6,766 and 6,905 | 829 and 988 |

The bar was two more finds than the random requests, or a tenth more pairs.

- **A move on a page costs about five requests.** Choosing the next move more
  cleverly was not run: it cannot give back a factor of eight.
- **Cost is not all of it.** On two mistakes the crawl was given as many moves,
  at over five times the time, and found one, which the random requests find in
  more seeds.
- **Pages do not lead there.** A page offers what is allowed now. These
  mistakes need a rare meeting of people, workers and time, which a request sent
  directly reaches sooner.
- **Of the 49 mistakes attackers had really found, it could stop 2 to 4**, by
  reading. What limits it is the number of `assert`s, not the pressing: most of
  the 49 were rules nobody wrote.
- **An offer that the action refuses can only be a note.** On right
  applications two of two such notes were false alarms: a page may offer what is
  then refused, on purpose.
- An earlier, smaller try ("press every button once", 2026-12-28) found none of
  the planted mistakes either.

What the trial does not say: no planted mistake was a fault of a page alone, a
link to nowhere or a script that throws. A plain look at each page the tests
are answered with sees those, and is planned (`../plans/page-tests.md`, part 5).
Checkboxes, radio buttons, files and the back button were not in the prototype.

**What would open it again:** an application whose faults lie in its pages and
not in its rules, or a press that costs what a request does.

### The build names the places that lack a state's new value

**Not built; a rule in the guide in its place** (2026-12-29). The owner: "the
build time idea seems risky. Too much implicitness in too messy of an area."
The counts agreed. A value was added to a state five times in three
applications, and five real mistakes were known.

| What a tool could name | Places | Known mistakes among them |
|---|---|---|
| Each place on the column without the new value | 38 | 1 |
| Only lists of two or more values without it | 5 | 1 |
| A write from fewer values than the others make | 5 | 1, and its comment says it was meant |
| Every short list, at any time | 57 to 148 in one application | the other 3, unseen among them |

Three of the five mistakes were in a first build, where no value had been
added. Three are in SQL, where a short list is nearly always right.

Refused with it: a refusal as for a render's statuses (a render must answer
each status; a query leaves values out on purpose); a refusal only when the
values change (the same code would pass or fail by a file's history); reading
handler code (it named three places, all right); a line in `audit.txt` (38 lines
for one mistake).

The rule is `../guide/rules.md`, "Every value of a state gets its own line". Of
the five mistakes it stops one for certain and one perhaps.

**What would open it again:** a second case for the narrow form, the lists of
two or more values that lack one.

### Copies that must agree, and `kissly touches`

**No mark for repeated text, and no command that lists what uses a thing**
(owner, 2026-12-31). `audit.txt` got `reads` lines instead, as an exception
(`decision-new-primitives.md`).

*The mark.* A rule is repeated on purpose (`decision-repeat-checks.md`), so a
mark on the copies was to say when one differs. Sixteen real mistakes of the
booking application were opened in the code, before and after their mending.
The mark would have caught none of the 11 it was proposed for, and one of the
16 at best, whose comment shows that the difference was meant. **Copies that
were alike stayed alike.** What went wrong was a place that never held the rule,
a page that said more than its action accepts, or a state's value nobody
thought of there. One named SQL view does no better. A wider mark, a name on
every place a rule is held, is forgotten exactly where the rule is.

*The command.* Asked about a column, an action or a page, it would have said
what changes it, decides by it, asks for it and shows it. Tried against `grep`
on a shop of 158 files and 7,800 lines: eight known mistakes, three runs for
each way, the bar written down before (two more tasks found than `grep` alone,
and not by listing twice as much).

| | `grep` alone | With the command too |
|---|---|---|
| Known mistakes found, of 8 | 8 | at most 8 |
| Places listed for a task | 10.4 | 11.0 |
| Uses of a tool | 8.0 | 8.6 |
| Text read, tokens | 56,000 | 56,000 |

It was stopped after 31 of 60 runs, by a rule written before the first. `grep`
is enough because an action is one small file with its SQL written out in it:
searching for the table also finds the place that never names the rule. Four
reviewers (simulated, so advice and no evidence) were then shown a working model,
and all four said: the `reads` lines alone.

What the trial does not show: a much larger application; the finished change,
as only the list of places was judged; a weaker model. And the agent that
searched had also written the code round the shop.

If it is ever taken up: one fact on each line, whole by itself, with a name for
each value (owner, 2026-12-30), and "reads", never "checks", as reading a table
does not prove deciding by it.

What does help with the three mistakes where a page promises more than its
action accepts is a page test, when it first makes the state in which the action
refuses. Asking an action what it would answer, saving nothing, would end those
three and no other; a shared function with a page test does it today, so that
waits.

**What would open it again:** an application too large for `grep`, with that
application to try it on.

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
