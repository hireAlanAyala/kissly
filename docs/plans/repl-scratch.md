# `repl` driven as Lisp is driven: scratch files

A design, 2026-12-29. **Accepted by the owner, with `new` and `scratch/`.
Not begun, and paused by the owner the same day**: why, and what opens it again,
is in `../internal/decision-repl-paused.md`.
Still to be shown to the owner: how an adder says which line it follows (1 below). Asked for by the
owner: "implement the repl server to be driven like clojure or lisp", and
"different agents to drive it without stepping on each other". It stands on
`repl.md`. Nothing is built.

## What the advisers changed

Both, asked apart with the same brief, would build this and not a server that
owns the scratch files. These stand over the design below where the two differ.

1. **An adder says which line it follows**, and is refused, with the new lines
   shown, when the file has moved on. A lock alone stops mixed text, not a
   step that lands after one its author never saw.
2. **One holds the file from reading to writing**; a second is refused at
   once and does not wait. The lock is one the system drops with the process.
3. **All or nothing**: the steps sent are added together after all were
   played. Stopped half way, or refused: the file is as it was.
4. **A code of one moment for each play.** A file that changes while the code
   is read stops the play, and it says so.
5. **When the code changed, the old steps are played first** and what differs is
   said. When one can no longer be played, nothing is added.
6. **What failed is a result, and is kept**: a failed expectation, a handler
   that threw. (One adviser would refuse to go on until it is mended. But a
   found fault is what one wants to keep, as `save` has it.)
7. **The 1.7 s start is shortened before anything is kept open.**
8. **`what changed after an edit` comes with the scratch files**, in one
   delivery (A and B below): it is their main worth.
9. **One driver for a scratch file.** To build on another's, copy its file.
10. **No new kind of file**: the test language and its ending, in `scratch/`,
    where `check` does not look.

**The word** (owner, 2026-12-29): the design said "session". It sounds like an AI
feature, and in the guide a session is who is signed in. So the files are
scratch files: `tests/` holds what must stay true, `scratch/` what is being
tried.

What both say it lacks beside Lisp: an answer in 10 ms, and evaluating any
expression. The first is measured (the experiments at the end) before a cache
is built; a cache that dies must lose no step. The second is refused (part 5;
`../internal/decision-repl-steps-only.md`). How `repl` is meant to be used is begun in
`repl-idiom.md`.

Before any of it: the first part of `repl` lands, and an agent uses it on a
real task.

## The decision

**Take Lisp's way of driving. Do not take Lisp's image.**

What Lisp's users value is how they drive: from the editor, the form under the
cursor is sent, the answer comes back beside it in well under a second, and
many clients reach one running thing. What they complain about is the image:
state the code on disk could never make, and "restart to be sure". Kissly's
accepted rule (a scratch file is the start, then its steps) is the cure for that
complaint, so it stays whole.

1. **A scratch file is a file of steps**, `scratch/<name>.test`, named by whoever
   begins it. The file is all there is: its steps, and so its database, clock
   and workers. Nothing else is the truth.
2. **Every drive is one command that ends**: play this file, and the steps on
   standard input after it, which are then added to the file. A person at a
   prompt, an editor and an agent all run that command. No client speaks a
   protocol.
3. **A process that stays is only a cache** of "this file's first N steps on
   this code". It is built last, held by `kissly dev`, and may die at any
   moment: the next command is slower, never different.
4. **Each scratch file is alone by construction**: its own file, its own folder of
   data, no process between commands. Sharing is naming another's file.

Measured here (first-app, 4 cores, a busy machine): a play of 3 steps takes
0.36 s in all, 90 steps 0.42 s, 768 steps 1.0 s (0.8 ms a step). The booking
application's 1.7 s to begin is the worst known. So "play the whole file
again" is the form under the cursor at 0.4 to 2 s, with no server.

## What was read, and what was only recalled

Read for this design (through a fetch tool that summarises, so quotes are second
hand): nREPL's operations, design overview and server pages; clojure.org's
REPL reference and `clojure.core.server`'s source; the tools.namespace README;
Sierra's "My Clojure Workflow, Reloaded"; Practical Common Lisp's chapter on
conditions and restarts; the SLIME manual (debugger, restarts, remote setup);
Conjure's help file; CIDER's evaluation page; the READMEs of clojure-mcp and
clojure-mcp-light. Complaints: search summaries of Hacker News and
ClojureVerse threads, not the threads.

Recalled only: SWANK's wire (length, then an s-expression; `:emacs-rex` and
`:return` with a number), its secret file, nREPL's bencode and that a session
evaluates one thing at a time, prepl's exact keys.

What it showed:

- **nREPL** is messages with an id and a session; `eval` takes the code and
  optionally its file, line and column; answers stream until `done`;
  `interrupt` stops one. It binds to 127.0.0.1 on a random port written to
  `.nrepl-port`, with "no authentication", and its own page calls a public
  address "an epic security hole". A Unix socket is offered as "as secure as
  the access to the socket's parent directories".
- **SWANK** listens on port 4005; without an ssh tunnel it gives "the entire
  world access to your lisp image".
- **tools.namespace** exists because plain reloading leaves removed
  definitions in memory and old protocol instances alive: "often the only
  surefire way to reload Clojure code is to restart the JVM". **Reloaded**
  answers by throwing the whole system away and building it again from the
  code on each `reset`. That is Kissly's rule, reached from the other side.
  Its author's own costs: discipline, and a compile error that leaves no
  `reset` to call.
- **Restarts**: the stack is kept at the failure and a person picks a named
  way on (`a`, `c`, `0`-`9` in SLIME).
- **Editors**: Conjure sends the innermost or outermost form at the cursor
  and shows the answer as virtual text at the end of the line and in a log
  buffer; CIDER does the same with overlays.
- **Agents today** mostly use a command per evaluation
  (`clj-nrepl-eval -p <port> "<code>"`), the session living on in the server
  between calls. Advice in those READMEs: let the agent kill the server when
  an evaluation hangs.

## 1. What of Lisp's way fits

**Worth having:** the answer beside the step in the editor; one command per
drive, which is all an agent has; several clients on one scratch file; going on
after a failure. A failed step already leaves the scratch file standing, because a
handle that fails saves nothing: mend the code, play again. That is "retry
this frame" at the size of a step, and it is all of restarts that fits.

**Does not fit:**

- *State kept while code is swapped under it.* What goes wrong for people is
  not slowness, it is believing an answer. A kept world holds rows written by
  code that no longer exists; a mending "works" on them and fails from a cold
  start. 15 of our 49 real mistakes came from a mending; replay names every
  step whose answer moved, and a kept world cannot. Lisp users rebuilt replay
  by hand to escape this.
- *Is there a place for both?* Yes, one: the kept world as a cache whose key
  is the code's fingerprint and the steps played, checked against a cold play.
  It may never be the truth.
- *Restarts chosen by hand*, and *evaluating an expression in the running
  process* (5 below): both make state no list of steps makes again.
- *A public protocol.* nREPL needs a plugin per editor and a server per
  language. Here an editor needs to run a command and read text.

## 2. Who owns a scratch file

Its file. No process owns it, so there is nothing to start, end or leave
behind. It lives until the file is deleted. Its data is
`framework/scratch/<name>/`, removed by the next `repl` command once the
file is gone.

- **Named by the one who begins it, in every command.** No current scratch file,
  no default name. `new` makes the file and refuses one that exists, saying
  when it began and how many steps it has: two agents cannot take one name.
  An agent whose context was cut finds its own by the name of its task
  (`ls scratch/`) and reads its steps.
- **Several per project**: at most 32 files (8 MB of data each, measured,
  256 MB). The 33rd `new` is refused with the three longest unused.
- **Plays at once**: at most 8, as `replay`'s folders. Each is 190 MB (70 MB
  the player, 105 to 120 MB node) and one core for 0.4 to 2 s. Four at once
  in four copies of a project each took 1.84 s where one alone took 1.0 s.
  The ninth waits, says so after 1 s, and is refused after 60 s.
- **An idle scratch file costs** its files and nothing else.
- **Beside `check`.** Today a run of `repl` holds `check`'s lock to its end:
  `check` printed "another kissly check is running: waiting" behind my
  run, and two runs went one after the other. That is right for one
  second and wrong for anything that stays. A play takes the build's lock
  only for the build, then a folder of its own, as `replay` does. `check`
  and scratch files then never wait for each other.
- **`dev` holds the cache, later, and nothing else.** It already lives as
  long as the work, watches the files, and is ended by a person. Without
  `dev` every play is cold. Rejected: a daemon of its own (who ends it?);
  the scratch file inside `dev`'s server (that process has the server's key and
  the real rows).

**The code is shared when scratch files are not.** Each play builds first, and is
of that build to its end (a copy, as `check`'s). Its first line names the
code's fingerprint, and the files that changed since this scratch file's last
play. When the tree does not build, measured: refused in 0.18 s with the
build's error, exit 2. It adds that the scratch file is unchanged and where
its last answers are. Another agent's half-written file therefore stops every
scratch file's next play, and damages none.

Rejected: holding a scratch file to the code it began with. Its answers would come
from code in no file, and an agent would act on them. Agents that edit at
once belong in separate git worktrees: there `framework/`, `scratch/`, the
locks and `dev` are each tree's own (the four copies above shared nothing).

## 3. A person, an editor, an agent

All run `kissly repl scratch/<name>.test`. They see each other's steps
because the steps are in the file; a play prints who it cannot account for:
"steps 9 and 10 were not in this file at its last play".

- **Watching** is playing another's file with nothing on standard input. It
  plays in a folder of its own and cannot disturb the other.
- **Joining** is adding a step to that file. It is asked for by naming the
  file; it cannot happen by accident.
- **An editor** pipes the buffer from its top through the step under the
  cursor to `kissly repl empty`, which exists today, and shows what is under
  the last step as virtual text, the whole output in a split. It needs one
  thing of Kissly: each step's line number in the output. `back` is moving
  the cursor up. About 60 lines of Lua, no plugin protocol.
- **An agent** needs, from one call to the next: the name it chose; one call
  that adds a step and prints only what is new (earlier steps as one line,
  "1 to 11 as before", or named when they differ); an exit code.
- **A person at a prompt** is the same command in a loop: read a line, add
  it, play. `back` removes the file's last step.

## 4. The wire

**Stage one has none.** Files and exit codes. Two commands on one scratch file at
once: the second waits for the first's lock on the scratch file's folder, at most
60 s. A client that dies kills its play (its process group); a step is added
to the file only after it was played, in one write, so half a step is never
kept. The limits are `check`'s: 1,000 steps, 256 names, the file's size.

**The cache's wire, when built**, is private between two `kissly` programs:

- A Unix socket, `framework/run/repl.sock`, in a folder only the owner can
  enter; the server also asks the kernel who is on the other end and refuses
  another user. No TCP port, so nobody on the network. Another program of
  the same user may connect; it can also run `kissly repl`, so it gains
  nothing. The cache holds a test's key, never the server's.
- One request a connection: a line (`play`, the file, the length), then the
  whole text. Nothing is played before all of it has come; 5 s to send it;
  at most the test file's size. The answer is the text, then the exit code.
- A client that goes away: its play is killed and that scratch file's cached
  world dropped. Two for one scratch file: one plays, at most 4 wait, the next is
  told it is busy. At most 4 worlds kept (760 MB), the longest unused
  dropped; one unused for 10 minutes is dropped; all end with `dev`.
- Any refusal or a dead cache: the command plays cold and says so in a line.
- One request in 16 is also played cold and compared. A difference is a
  fault, shown, as the accepted rule 4 says.

## 5. What may be evaluated

**Steps only.**

| Wish | Today | A new way would |
|---|---|---|
| A query | `expect SELECT` with nothing under it | add nothing |
| One phase on given rows | a call as text, `replay bug.json` | be a second way to write rows |
| An expression in TypeScript | the project's unit tests | need an evaluator in every adapter, run outside a phase's guard on clock and randomness, and leave state in node that no step makes again. It would find mistakes in plain functions, which unit tests find, and cause the Lisp complaint. Zig handlers could not have it |

Steps reach handlers through the engine's calls, so every adapter has them
with no work. Known gap, unchanged: Zig handlers send no call, so nothing is
shown between their phases.

## 6. Order, what survives, what to decide first

Delivery 1 survives whole. So do the accepted words `back`, `more`, `save`.
The prompt becomes thin and moves last; playing again moves up, because every
drive is now a play again.

| Delivery | Lines, with tests |
|---|---|
| A. Scratch files: `new`, a folder each, the lock for the build only, steps added from standard input, line numbers, the limits | 900 |
| B. Played again: "as before" or what differs, the code named, a fault when no code changed (accepted delivery 3) | 800 |
| C. `save` | 500 |
| D. The prompt on a scratch file, `back`, `more` (was 900) | 500 |
| E. The editor's file for Neovim, and the guide | 200 |
| F. The cache in `dev`, only if 7 says so | 1,400 |
| then `repl dev`, `repl <reference>` | 700 + 700 |

About 4,300 before the copy and the reference; with our overrun, 5,500.

**Decide before the prompt is built:** that the steps are kept in a file (else the
prompt holds history of its own); the words below; that a play no longer
holds `check`'s lock; where `scratch/` is and that git ignores it; how a
`dev` start is written in a scratch file.

**Words for the owner to accept**, the fewest I found:

- `scratch/<name>.test`: the folder and the ending.
- `kissly repl scratch/pay.test`: play it; steps on standard input are
  played after it and added.
- `kissly repl empty new scratch/pay.test`, and
  `kissly repl tests/hold.test new scratch/hold.test`: begin one. `new` is
  the one new word.
- `12 |` before each step in the output: its line.

Rejected: `attach`, `list`, `close`, an id, an option `--session`, a
current scratch file.

## The worked example

Agents A and B and a person, Ann, in one project. Lines marked `*` are
proposed; the rest is what the staged `repl` prints today.

    A$ kissly repl empty new scratch/one-vote.test                        *
    A$ echo 'ann POST /items/$milk {"name": "Milk"}
    ann POST /items/$milk/votes' | kissly repl scratch/one-vote.test
    scratch/one-vote.test, code 3f9a0c51, empty database, 3 migrations    *
     1 | 00:00:00 > ann POST /items/$milk {"name": "Milk"}
        -> create_item ok
     2 | 00:00:00 > ann POST /items/$milk/votes
        -> add_vote ok
        prefetch  item  1 row  name Milk
                  no row  vote
        handle    ok
          saved   INSERT INTO votes (item_id, visitor) VALUES ($milk, '61da…')
    2 steps played, 2 added                                                 *

    B$ kissly repl empty new scratch/one-vote.test                        *
    error[scratch_exists]: scratch/one-vote.test began 14:02, 2 steps     *
      = help: another name begins your own; this name joins that one
    B$ kissly repl empty new scratch/browse.test                          *

B edits `src/add_vote.ts` and is half way. A goes on:

    A$ echo 'ann POST /items/$milk/votes' | kissly repl scratch/one-vote.test
    error[client_file_not_parsed]: the build cannot read this file
      --> src/add_vote.ts:40:1
    scratch/one-vote.test is unchanged: 2 steps, last played on code      *
      3f9a0c51; its answers then: framework/scratch/one-vote/last.txt      *
      = why: src/add_vote.ts changed 14:06, after that play                 *
    exit 2

Ann opens `scratch/one-vote.test` in Neovim to see what A is doing, types
a third line and presses the key on it. Lines 1 to 3 go to `kissly repl
empty`; B has saved a file that builds:

    ann POST /items/$milk/votes          => add_vote ok                     *
                                            (was to be already_voted?)

The split shows step 3's `prefetch  vote  no row`: B's edit reads the vote by
the wrong id. Ann saves the buffer. A's next call:

    A$ kissly repl scratch/one-vote.test < /dev/null
    scratch/one-vote.test, code 81c2e07a: src/add_vote.ts changed         *
     1 to 2  as before                                                      *
     3 | 00:00:00 > ann POST /items/$milk/votes     not in this file at     *
        -> add_vote ok                              its last play           *
        prefetch  item  1 row  name Milk
                  no row  vote
    3 steps played, 0 added                                                 *

Nobody's `back` or edit touched another's rows: there are no rows between
commands. A saw Ann's step because it is in the file, and was told.

## 7. The smallest thing first, and what could end it

**First, with no product code:** the 60 lines of Lua and a page for agents
("your steps are a file; add a line, send it"), on the staged `repl empty <
file`. Then delivery A.

**The experiment that could show it is not worth it.** Give the booking
application with its known mistakes to two agents and a person for a day:
half the tasks with this, half with a scratch `.test` under `check` (2 s a
try, which the accepted design already calls nearly all of it for an agent).
If the faults found and the turns taken are the same, scratch files add only
names, and the prompt alone is enough.

**The experiment for the cache:** time 200 real plays on the booking
application. If nine in ten end under 1 s, do not build F.

## The strongest argument against

The owner asked for a server, and this gives files and a cache put last. If
what he wants of Lisp is the 10 ms answer, then 0.4 to 2 s a play is not it,
and F is the product, not an extra.

## Least sure of

- Where the booking application's 1.7 s goes. If it is the scan before each
  play, the cache does not remove it and F buys little.
- That a play can leave `check`'s lock as `replay` does: read in
  `build_lock.zig`, not tried.
- An idle cached world's processor use: not measurable, the staged `repl`
  reads its whole input and ends.
- Refusing every scratch file while another agent's file does not build. It is
  honest, and it will annoy.
