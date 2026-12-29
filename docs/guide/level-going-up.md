# Going up a level: when to say so, and the catch-up

## When to say that a higher level may be due

Say it once for each reason, in two sentences, with what the catch-up
costs. Write the answer in the history in `AGENTS.md`. Do not ask again for
the same reason. The person decides.

| From | When you see |
|---|---|
| Sketch | The site is about to go online for people the person does not know (`on-the-internet.md`). A table has to change while real people's rows are in it (`changing-a-live-site.md`). A user complained. A change broke an older feature |
| Growing | Real payments are turned on, in place of the service's test account. A mistake cost somebody money, or showed one person another's details. The same part was mended twice. The person says that a day of it being wrong would hurt somebody |

## What the catch-up is

When the level went up, the code from before was built with less care than
is now asked. The rules nobody wrote are written from the code and tested.
For Serious, the whole application is then read and attacked.

Do it before the next feature. If the person wants the feature first, write
"catch-up owed" in the history, build the feature at the new level, and say
at the end of each task that the catch-up is owed.

## What it costs: tell the person first

- **To Growing.** The nearest number: for a booking application of 74 rules
  that were written already, an agent that only wrote tests took just under
  two hours, and found three rules the code broke. Writing the rules from
  the code comes on top, and was not measured. Say: "some hours for an
  application of that size, less for a small one, and you will have a list
  of questions to answer."
- **To Serious.** Not measured. The first attack on each of two whole
  booking applications found 14 and 10 faults, and each later one 8 to 10.
  Say: "up to five rounds of attack and mending, likely more work than the
  catch-up to Growing, and at the end a list of what is left."

It may be done part by part, over several tasks: the parts with money,
signing in and private details first, then the parts people use most.

## To Growing

1. **List what the code does.** Run `kissly check`. With `audit.txt`, go
   through each action: every status, `assert`, `CHECK`, limit, cron and
   ending of a worker is a rule somebody meant.
2. **Write `RULES.md` from it**, numbered, in plain words, as
   `level-growing.md` step 1 says. Mend nothing yet. Mark each rule:
   - **as built**: the code does this, and it looks meant;
   - **doubt**: the code does this, and it looks wrong;
   - **silent**: the questions of step 1 show a case the code does not
     decide.
3. **Ask the person** about each doubt and each silent case, in plain
   words, the ones about money and access first, the worst first. Their
   answers are the rules. Where they have no answer and no money is
   touched, choose what serves the customer, and list it under
   "Assumptions".
4. **Test each rule**, and see each test fail, as `level-growing.md` step 3
   says. Where the code breaks a rule, mend it, and the test stays.
5. **Run `kissly check`**, read `audit.txt` and commit it.
6. **Write the history line**: "caught up to growing", the day. If only
   some parts are done, name them, and name them at the top of `RULES.md`.

## To Serious

1. Catch up to Growing first, if the project came from Sketch.
2. `level-serious.md`, steps 1 to 3, for the whole application and not for
   one feature: every kind of reader, then the attack, then the mending,
   until an attack finds nothing costly, or five attacks.
3. Tell the person what is left and what it could cost.
4. Write the history line: "caught up to serious", the day.

## Going down

No step. Nothing is deleted: `RULES.md` and the tests stay, and the tests
are kept passing. New features get what the lower level asks.
