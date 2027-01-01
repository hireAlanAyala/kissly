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

## One shape, everywhere

The owner, 2026-12-27: errors are written "in a repeated way". Whoever
has read one knows where to look in every other: the build's, a
command's, a start that is refused, `check`'s, the development page's and
the browser console's.

```
error[write_constraint]: .create_booking: a save broke a rule of the table `bookings`
 --> src/create_booking.ts:41
  = saved: nothing
  = cause: UNIQUE constraint failed: bookings.room_id
  = help: look for the row before the save, or answer with a status of your own
```

```
error[disk_full]: the disk has no room for the database
 --> /var/lib/myapp
  = saved: not this request; everything answered before it is
  = cause: database or disk is full
  = help: make room (`df -h /var/lib/myapp`), then start the server again
```

- The order is fixed: the name and what happened; the place (a file and
  line, or a folder, a port, a service); `saved`; `cause`, in the words
  of SQLite, the system or the language; `why`, a rule of ours where one
  was broken; `help`.
- A line with nothing to say is left out. A mistake in the source saves
  nothing and has no `saved`.
- Only `help` may guess. Every line above it is a fact.
- `saved` is one of: nothing; saved, and not shown; not known. "Not known"
  tells the reader to assume neither, and how to find out.
- The log has the same facts in the same order on one line, begun by the
  request's reference.
- A visitor sees none of it: a plain sentence and the reference.

## The system

Decided 2026-12-27, from how Rust and Zig keep theirs, from PostgreSQL,
SQLite and Stripe for what goes wrong while a program runs, from a count
of ours, and from two reviewers who had only the questions. What is to be
built is in `../plans/errors.md`.

**An error is facts, and words about them.** The facts: a name; whose it
is (the application's, the surroundings', a limit, ours); what became of
the save; the place; the request's reference; the cause underneath,
whole up to a fixed size. Nothing decides anything by reading words.

**Facts travel with the failure** over every boundary, between processes
too. No text sends its reader to a log for the reason.

**Names, not numbers.** One word to search for in the terminal, the log,
the record, the guide and the tests. A name says what went wrong, and is
never given to another meaning. Different names when the cure, the
outcome or what the server does is different; else one. There is no
command that explains a name: the error is whole where it is printed.

**The names of a kind are one list**: the build's, a refused start's, a
command's, a failed request's. Each is an enum in its own file.

**Words stay where the error is raised**, which knows the most. Two kinds
have a table instead: the build's, which works, and a failed request's
causes, which are printed in five places. Rust moved its words to files of
their own and moved them back.

**The build's words are in the language of the file they are about.** What
is the same in every language is in the table of the kinds. What shows
code, or names what only one language has (a thrown error, `export`), has
words for each: `text_in(language, kind)` of `build_diagnostic.zig` takes
the language from the file's ending, and asks no kind. A test holds every
kind that a Zig file can come to against words of TypeScript, and the
other way round. A third language is one more tag of `Language` and one
file of words.

**The case that led to an error is its test**, and there is no register of
cases beside it. The test makes the mistake somebody made and is named for
that mistake, not for a number or a date. Where the test alone does not
show why, one sentence over it says what it cost: "a visitor's name read
other people's rows". Who and when is in the history of the code.

**What the machine refuses:**

| | |
|---|---|
| An error with no name | what prints one takes a name |
| A name no test causes | the tests write down the names they raised, and the names left over fail the gate |
| Changed words | the output is a file in the repository, so a change is read in review |
| A cause of a failed request with no place in the guide | the guide's list is made from the table |
| One more text without a name | the old ones are counted, and the count may only fall |

An assertion is no message and needs none of it. Whatever else is exempt
is named in one list with its reason.

**What no machine sees**: whether the words are clear, whether the help
helps, and whether one name hides two causes. A person does, at three
times: reading a changed text in review, beside the nearest one there is;
before a release, when somebody with the guide alone breaks things; and
when anybody says that an error confused them. Then the name is split or
the words are changed. A note in the guide is no repair.

**Failures from outside are caused on purpose, in two ways.** A list, one
real case for each name (a full disk, a taken port, a service that is
down), proves the words. A loop, which fails the first outside operation,
then the second, until the work ends untouched, finds what nobody thought
of, and the data is checked each time. It is SQLite's way. The loop
cannot judge words and the list cannot be complete.

**The line of a failed save costs a request that succeeds nothing.** The
build reads every SQL text in the handlers, so it writes a list from the
action and the text to its file and line, read only after a failure
(`src/dte/write_places.zig`). A text that is in two places of an action
names both. The list lies in the copy of the handlers that runs and
changes places with it, so it is of the code that answers. It is not
compiled into the server: a saved handler does not compile it again.

**A page's script that fails** is reported in development. In production
it is not, yet: it is anybody's data, and would need a store, a limit and
a rate of its own.

Refused: numbers; a command that explains; one type of error for all
places; words in files of their own; chains of causes; a score for
clarity; a stack taken on every save.

What speaks against it: a name, a test and a printed text for every error
is work, and people save work by putting a new cause under an old name.
Only the readers above find that.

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
