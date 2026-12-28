# Tests are written in `.test`, and calculations in code

Owner, 2026-12-28: the test format stays, and its faults are mended. This page
says what keeping it costs, what dropping it would cost, and what would make us
ask again.

## The decision

- **One rule for where a test goes.** Does it need a person, a request, the
  clock or a row? Write a `.test`. If not, test the function in the project's
  own language, beside the function.
- **One command.** `check` runs both and gives one result. Today it does not
  run the second kind.
- **Nothing may be left out to save typing.** Writing is cheap now. What a test
  does not check, it must not pass over in silence.

## Why it stays: reading is what costs

An agent writes a hundred tests for almost nothing. Someone then has to believe
them. A `.test` has no loop, no condition and no helper made of code, so a test
cannot pass for a reason hidden in one. Test code has to be read with that in
mind, every file.

This is the reason that carries the decision. The others are smaller than they
look once code is cheap to write; the tables say so.

## Keeping it

| For | How strong |
|---|---|
| It is read as what people did and saw | Strong. The deciding one |
| `check` reads the steps: it learns from them what to send, takes out the steps a failure does not need, and fills `audit.txt` | Strong. Code could be recorded as it runs, but a recording is not the test a person keeps |
| The same tests for a TypeScript and a Python application | Middle. Agents could write the calls for each language; keeping them the same for years is the work |
| A mistake `check` finds is kept as a test of the same form | Middle. It could be written out as code |

| Against | What we do about it |
|---|---|
| It will always lack something: eight words were added in two days | The rule for new words, below |
| It has no loops and no arithmetic | Calculations are tested in code |
| Two places to write a test. A reader new to it was sure of 6 places in 12 | The one rule above, and one command |
| Nobody knows it before they come to Kissly, and editors do not help | The guide, and errors that show the right line |
| We keep a parser, a printer, fuzzers and their pages | Accepted |

## Dropping it for code

| For | Against |
|---|---|
| One way to write a test, in a language the developer knows | Every test must be read for what its code hides |
| Loops, helpers and arithmetic are there | About 12 calls to build and keep alike in every language |
| Editors and debuggers work | `check` can read a run, and not a test: found tests, shorter failures and `audit.txt` need another way |
| No words to design | Every test written so far is rewritten |

It would be the better choice if Kissly were for TypeScript alone and people
wrote each test by hand.

## A new word

A word is added only when both hold, beside `decision-new-primitives.md`:

1. It names something that happens in the world, or that a person can see.
2. No test can say it with today's words.

Never to make a test shorter. Loops, conditions and arithmetic are never added.

## What was too quiet

| Fault | Mended by |
|---|---|
| `given` may be left out: a wrong amount is told to a worker, and the test passes | It is required. `check` fails and shows the line to add |
| `hides "39.98"` passes when the text is misspelled | It fails unless a test shows the same text |
| A calculation's test can fail while `check` passes | `check` runs both |
| A row from before a rule changed cannot be tested | A test begins from kept rows (`from`) |

## What it does not do

`check` sends its own requests in other orders, twice, as someone else and with
other amounts. It does not send two at the same moment, or stop the server half
way through a test's steps. The framework's own tests do that for the framework.

## When to ask again

Each test that someone could not write is noted here, with what they wanted to
say. If several need an answer to decide the next step, or need the same thing
said by a program, the choice is opened again.

| When | What could not be written | What was done |
|---|---|---|
| 2026-12-28, the booking application | Thousands of ways to split a refund | Tested in code, on the function. Right by the rule |
| 2026-12-28, the same | A booking made under the old terms | `from`, to be built |
