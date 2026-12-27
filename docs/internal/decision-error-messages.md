# Decision: what an error owes the person who reads it

The owner, 2026-12-27: "figure out how to boil out errors and write them
better", and before that, of the build: clear and actionable, as Rust's.

An error is finished when someone who has never seen Kissly's source can
go on without asking. Two searches on 2026-12-27, of the build and of
everyday development, found 114 that were not. They were seldom false.
They were true and of no use: the right words with no place, one text for
two causes, our own names for things, or nothing at all.

## What it says, in this order

1. **What happened**, in the developer's words, beginning with what is
   theirs: their action, worker, file or command. Not the function of
   ours that noticed.
2. **Where**: file, line and column in the file they edit, never in a
   copy the build made. For a request, its reference, which finds the
   record.
3. **What became of it.** Nothing was saved; or it was saved and not
   shown; or it is not known. This is the first question of anyone whose
   application takes money, and the server knows the answer.
4. **What to do now**: a command that can be pasted, or the change to
   make. If there is nothing to do, it says that.

And what goes with these:

- **One cause, one text.** Two causes that need two cures never share
  their words. Three failures of a worker's `fetch` all said
  `fetch failed`.
- **The cause underneath is kept.** An error of the system, SQLite's or
  the language's is given in its own words after ours, whole.
- **It says what was waited for**, how long, and what the thing was doing
  then. "Still compiling after two minutes, on a machine with more work
  than cores", not "never listened": those two words cost two runs of an
  hour, for a fault that was not there.
- **Never silent, and never buried.** The error is the last thing
  printed. What is long before it is cut to its beginning and its end.
- **Said once.** One failure is one error. What follows from it is not
  printed as another.
- **A guess is called one.** "Is another server running on this port?"
  is help. As a statement it sends people the wrong way.
- **No secret and no person's data** in a text that goes to a log.
- **A bug of ours says that it is ours**, and what to send us.

The form is the build's (`../guide/build-errors.md`) wherever there is a
line of code to show, and one line in a log (`decision-plain-text.md`).

## How they are found, and how they stay good

Reading the code does not find a bad error: whoever wrote it knows what
it means. **It is found by causing it and reading only what is printed.**

- **The build has this.** Every refusal has an example that causes it,
  and its exact text is a file in the repository
  (`src/testdata/build_diagnostics.txt`), so that a changed error is a
  changed line in review, and the guide's page is made from it.
- **The rest has to get it**: the running server's log, the commands,
  the browser's console and what `check` says. Every text that can reach
  a developer has a test that causes it, the text is committed, and a
  text that no test causes fails the gates. The list is made from the
  code, so that nobody has to remember to add to it.
- **Somebody who does not know the framework tries each part of its
  life**, with the guide alone, and writes down where they were stuck.
  That was done for writing an application. For running one (deploying,
  going back, restoring, a full disk, another person's machine) it began
  on 2026-12-27.

An assertion that fails in the server is not written for a developer: it
is our bug, and stops the server (`decision-panic-stops.md`).
