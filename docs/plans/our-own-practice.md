# What we ask of applications, asked of Kissly itself

From the owner's questions, 2026-12-28: which processes can be used inwards,
to make the work on the framework itself more correct; and what of Ghostty's
way of working we would take.

**Not all of it now, on purpose.** While the ideas still move fast, each habit
here costs more than it gives. The time for most of it is just before the
first outside person. A habit that finds nothing real in its first few tries is
dropped.

## The habits

An application is built by a loop: write the rule, test it, break it on
purpose, let a stranger attack it. Kissly's own code gets that in places only.

| | Habit | What it mends | When |
|---|---|---|---|
| 1 | **No lucky tests.** A new test runs about twenty times on a machine made slow before it lands. One that passes only when it is run again is mended, not run again | Two such tests held up three landings on 2026-12-28 | now, from the next landing |
| 2 | **A stranger attacks each large change** before it lands: an agent that did not build it, given the promises and nothing else | A builder tests what it thought of | begun, with files kept for good (#188) |
| 3 | **One page of promises.** Each guarantee, the test that proves it, and the change that breaks it: `RULES.md` and `audit.txt`, for ourselves | Nobody can say today which promise has no test. The database's part is designed (`database-guarantees.md`) | begun 2026-12-28: `../internal/promises.md`, 23 promises. Next, the edit that breaks each |
| 4 | **The changed lines are broken by a script**, which names the conditions no test noticed | Done by hand now, so it hangs on an agent that remembers | once the promises have their page |
| 5 | **Old applications are tests.** One of each version with its data, built and upgraded with every change | How "like SQLite on API churn" is kept | before the first outside person |
| 6 | **A newcomer for each release.** A new agent builds a small feature from the guide's first page alone | Faults of the guide and the errors, before a person meets them | before the first outside person |

## How far we follow TigerBeetle

The owner, 2026-12-30: a sensible balance, that follows their philosophy and
considers that LLMs write most of this code. TigerBeetle refuses commits written by
one, as each line is understood by a second engineer. We have no such reader.
Both advisers were asked, apart; where they agree it is written here.

- **Kept as theirs**: limits, assertions, simulation, fuzzing, few
  dependencies. They hold whoever typed the code.
- **Replaced**: the reader of every line. By rules written before the code, a
  checker that shares nothing with what it checks, faults planted that the tests
  must notice, and real power cuts and restores. Two agents agreeing is weak: they
  may share one misunderstanding.
- **Not replaced by anything**: somebody who understands. The owner is asked to
  understand the few promises whose failure loses data or lets a stranger in, and
  what keeps each, and not every line.
- **Dropped**: that each line is written by hand.
- Copied code is looked at hardest where we changed what it assumed.

First before the outside person, by both: the promises with their proof
(habit 3), and the edit that breaks each, run by a script (habit 4), for data,
sign-in and what one person may see of another's.

## The agent file

`CLAUDE.md` is 34,311 words, and every agent that starts pays for all of it.
Ghostty's main file is 225 words, with nine small ones in the folders they are
about: 2,791 in all. Ours is the user guide's old fault once more: what always
matters is lost among what seldom does.

- [ ] One short main file: what Kissly is, the few rules that always hold, the
  commands, and where to look.
- [ ] A small file in a folder for what matters only there.
- [ ] The tables that describe each file go. A file says what it is at its top.
- [ ] Each lesson from a past mistake: kept where it applies, or held by a check
  in place of words, or dropped.
- [ ] The owner sees it before it replaces anything. After the rename, as that
  touches every line.

Measured before and after: the tokens an agent has read before its first
edit, and whether it still keeps the rules that were moved.

## Briefs that are kept

The briefs for a builder, an attacker and a joiner of branches are written by
hand each time. `../internal/gap-loop.md` has those for the experiments.

- [ ] The three used most are kept in the repository, each under a page.
- [ ] A command that reviews a branch, and a page on commit messages, as Ghostty has.

## Inputs worth keeping

Ghostty keeps what its fuzzers found interesting in the repository, beside
them: about 4,000 files, 11 MB, thinned by a tool to those that reach something
new. Our fuzzers are played again from one number, the seed, which is kept in a
repository of its own (`src/scripts/cfo.zig`). That is smaller, and has one
fault: a seed means another input once its generator changes.

**The rule** (owner, 2026-12-30): an input that found a real fault is kept
itself, in the repository, as a test that always runs. The others stay seeds.

Not to be mixed up with the speed history, which is TigerBeetle's habit: a few
numbers for each change on main, kept in `kissly-devhubdb` and drawn by the
dashboard. That one says which change made something slower; an input says
whether an old fault came back.

What is to be done, in order:

- [ ] A place: a folder beside the fuzzers with one file for each input, and
  beside it a line that says what it broke, the day, and the change that mended it.
- [ ] A test in `unit-test` that gives each file to the code it broke. It needs
  no generator, so it holds when the generator changes.
- [ ] A fuzzer that fails writes the input it failed on to a file, ready to be
  moved there. Today it prints its seed only.
- [ ] The first to bring in: the faults of the past whose seed still shows them,
  and any damaged message that passes the bridge's new checksum
  (TigerBeetle's, in place of the CRC-32 in shared memory).
- [ ] No tool that thins them until there are hundreds: only real faults come in.

## What Ghostty has and we do not

- A check of its public interface on each change (`test/abi`). Ours comes with
  the promise on API churn, before the first outside person.
- A rule that a person fully understands each change. We work otherwise:
  tests, advisers and experiments carry that weight. An outside engineer will
  ask about it first, so the answer is to be written down before they do.
