# What each tool caught: counted for ourselves, then given to users

The owner, 2027-01-01: "I feel like right away mistakes not being in snag is a big problem", and
"make a plan for this and put it in the to-do. Far out. As a tool that we develop for ourselves and
expose it back to the users." **Far out: nothing here is built before the work on the MVP.**

## Why

Our record of what goes wrong (Snag, on the owner's computer) holds what somebody noticed late. A
mistake that the build refuses is mended in a minute and is in no record. So the tools that work
best look as if they did nothing, and we cannot say which of them earn their place.

## The idea

Every refusal of Kissly's has a name (`error[write_before_refusal]`), and it is printed where the
mistake was made. **Plain code counts them. No model is asked, and no tokens are spent.**

Tried on 1 January over a week of our own sessions, in 16 seconds: of 1,766 commands that ran
Kissly, 288 were refused by a name, 182 different names. That is a first count and not clean: it
holds tests that ask for an error, and errors of the tools' own use (a path that is not there).

## Recorded, or only counted

The owner, the same day: "Snag should count stuff in the compiler but also loose items in the
agents. It'll be a mix of what it does today and some new stuff."

| What | How it is kept | By whom |
|---|---|---|
| A trouble that cost something: a wrong result, a false claim, lost work | a record, as today | marks, and the nightly reader |
| A mistake a tool refused at once | a number, by tool and name | plain code (new) |
| An agent's loose mistake: a wrong path or option, a command run again, a step forgotten and then done | a number, by kind | plain code where the output shows it (a command that failed, and its like that then passed); else the nightly reader, which counts slips today without their kind |

A number that grows is what is looked at: the same loose mistake forty times in a week is a missing
line in the agents' instructions, or a tool with a bad option. Then it becomes a record, once.

## What is counted

- **Caught at once:** a named refusal, the tool that said it (the build, the schema, an `assert`, a
  test, `check`, the gates), and that the same refusal was gone at a later run.
- **How many runs it took** until it was gone. A refusal that takes five has a bad text: this is
  the best use of the count for us, as it says which error to write again.
- **Never added to what was caught late**, or to what would have been caught. They are three
  questions.
- **Not proof of harm avoided.** A count says that a mistake was made and refused, not what it would
  have cost.

## The stages

- [ ] **0. Every error has a number of its own, for ever** (owner, 2027-01-01: "Maybe we can log the
  errors by ID and handle this manually", and "I generally like unique [IDs] on everything, just in
  case"). One list in the repository, a line for each error: its number and its name.
  - A new error takes the next number. A renamed one keeps its number. One that is gone keeps its
    line, marked gone, and its number is never given again.
  - A test refuses an error with no number, a number used twice, and a line that was taken out. So
    it costs whoever adds an error one line, and nobody can forget it.
  - People read the name, as today. The number is for programs: Snag's rows, the failure record.
  - Worth doing early, before the first renames: a number given later cannot join what was counted
    under two names.
- [ ] **1. For ourselves, from the transcripts.** Snag counts the names while it collects: a number
  for each day, project, tool and name. No text of the mistake is kept. Left out: what our own tests
  ask for. An agent's loose mistakes are counted apart, by kind.
- [ ] **2. Its place in Snag's report**, beside what was caught late. Then the audit of snags can
  say of a tool both what it stopped and what it let through.
- [ ] **3. The errors that take longest to mend**, listed. We write those again, and the count says
  whether it helped.
- [ ] **4. Kissly counts for itself**, in the project's folder, whoever runs it: a person, or an
  agent that is not Claude. Nothing leaves the computer.
- [ ] **5. For users.** Their own project's count: what Kissly stopped, by which tool, and which
  errors come back. It shows a team where their agent goes wrong again and again, which is a rule
  for their `AGENTS.md` or a `CHECK` in their schema. And it shows what Kissly is worth to them.

**Snag is a plugin** (owner, 2027-01-01: "Say that snag should be a plugin"). What users get in
stage 5 is not built into Kissly: who wants it copies it into their project as any other plugin,
reads its code, and owns its rows. The reason is the owner's: "Because we don't want to promise
compatibility." A copy is the user's from that day on: we may change Snag, its tables and its report
without breaking anybody. The names of refusals are no promise either: Snag counts by the number,
and one it does not know is counted as it is, never an error. Kissly keeps only what a plugin cannot
do for itself: saying each refusal by its number and name, in a shape that code can read. To find out
when it is designed: a plugin is part of an application that runs, and a build's refusal comes before
any application does, so how the count gets from the one to the other.

Each is worth having alone. Stage 4 waits for the first three to show that the numbers say
something.

OWNER, when stage 4 is designed: its command, and whether it is on by default. Sending counts to us
is the opt-in telemetry ("Attack the App", `todo.md`), a decision of its own.
