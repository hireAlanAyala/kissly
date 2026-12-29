# How to use `repl` well: a draft for the guide

The rest of `repl` is paused (`../internal/decision-repl-paused.md`), and this with
it.

Begun 2026-12-29 (owner). `docs/guide/testing-repl.md`, which comes with the
first part, says what `repl` does. This says how it is meant to be used. **It is a
proposal.** Eight agents tried the first part (`repl-trial.md`): they hardly used it,
so what is below is still not known to be true.

Marks: **[now]** works with the first part, **[later]** waits for a part named in
`repl-scratch.md`.

## In a sentence

**Ask your application a question, watch what it does, and keep the answer as a
test.**

## The way of working

1. **Begin with a question, not with a step.** "What happens to a payment that
   comes after the time ran out?" One question, one scratch file. [now]
2. **Take the shortest way to the moment that matters.** Leave out every `->` on
   the way: `repl` prints what came. [now]
3. **Say what is right before you play the step that matters.** Write its `->`
   first. Reading the answer first makes any answer look right. [now]
4. **Stand on both sides of an edge**: a second before the time ends and a second
   after; the last seat and none; the first press and the second. [now]
5. **Give a worker each of its ends**: what it hopes for, a no, `ends threw`,
   `ends timed out`. Late, too: let time pass first. [now]
6. **Believe the rows, not the page.** End with an `expect` that reads what is
   stored. [now]
7. **Mend the code and play the whole of it again.** Read first what changed
   that you did not mean to change. [by hand now; shown by itself later]
8. **Keep the answer.** The steps become a test, whose first line is the rule in
   a sentence. Leave out the steps the rule does not need. [by hand now;
   `save` later]

## One small question

"Can somebody vote twice?" The steps, in `steps.txt`:

    ann POST /items/$milk {"name": "Milk"}
    ann POST /items/$milk/votes
    ann POST /items/$milk/votes
        -> add_vote already_voted
    bob POST /items/$milk/votes
    expect SELECT count(*) FROM votes

`kissly repl empty < steps.txt` answers, of the second vote:

    00:00:00 > ann POST /items/$milk/votes
        -> add_vote already_voted
        prefetch  item  1 row  name Milk
                  vote  1 row  item_id $milk
        handle    already_voted

The reason is there with the answer: `prefetch` found her vote. Had it said
`no row  vote`, the query would be the fault and not the `if`. The last step says
`-> 2`: one for each person.

## Which tool, for which question

| The question | The tool |
|---|---|
| What would happen if ...? | `repl` |
| Why does this test fail? | `repl tests/<rule>.test`, and read the step before the one that failed |
| I know the rule. Does it hold? | A test, and `check`. Nothing to try first |
| What did a visitor's failure do? | `replay <reference>` |
| Is this sum right? | The function alone, in the language's own REPL, then a unit test |
| Does the button work? | A test that `opens` and `clicks`. `repl` opens no page yet |
| Did I break anything else? | `check`, whole |

## Habits to leave

- **Copying every answer into a test.** That says what the code does, not what is
  right. Copy the lines the rule speaks of.
- **A scratch file that grows all day.** A new question is a new file.
- **Trying in `repl` what `check` should hold.** What is not kept as a test is
  forgotten, and the next edit may undo it.
- **One happy way through.** It is the one that already works.

## For agents

- **Your scratch file is your own**: a name after the question,
  `scratch/late-money.test`, not `scratch/test1.test`. [later; now, a steps file of your own]
- **To build on another's scratch file, copy it.** Do not add to it. [later]
- **Send a step or two at a time**, and read the answer before the next.
- **An attacker begins here.** Write the list of what must always be true, then
  spend a scratch file on each way to break it. What breaks is kept as a failing test.
- **Before you say a mending is done**, play the scratch files of the part you changed
  again.
- When agents edit one project at the same time, give each a working copy of its
  own.

## To find out in the trial

- Is the question asked first, or does the agent begin with steps?
- Does it write the `->` before it plays, or copy it after?
- How often does it want to evaluate code (`../internal/decision-repl-steps-only.md`)?
- What does it do when `repl` cannot: a page, a real row, another worker's code?
- How many scratch files end as a test?
- Does an attacker with `repl` find more, or sooner, than one without?
