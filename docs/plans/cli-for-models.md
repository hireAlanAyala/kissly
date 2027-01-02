# Kissly's command line, if a model in a loop is its main user

2027-01-02. Design only: nothing built, nothing changed. "Read" means I read it at that place on
main (e871146c) or on the named branch. "Measured" means I counted it today from transcripts we
kept. "Inferred" means I reasoned it and nobody has tried it. Everything here saves tokens or
turns. None of it is correctness, and it is not called that.

## In short

- **What Kissly's commands print is a small part of what an agent pays for.** In eight sessions of
  agents building on Kissly, its commands gave 9% of what the tools returned. Reading the
  project's files gave 65%, the guide and `RULES.md` 21%. Halving every command's output would
  save one or two parts in a hundred of the bill (inferred from those counts).
- **The turn is the unit of cost, not the line.** Each turn reads the whole conversation again.
  One more turn costs as much as five to ten ordinary command outputs. So a probe of the size, a
  page and a cursor, or a question asked of a kept result all lose: each buys a shorter answer with
  another turn.
- **The shape to build: every command answers in one turn, whole enough to act on, under a fixed
  size, with its verdict on the last line.** The first problem of each kind is printed whole, every
  other one is a line of its own, and whatever is not printed is counted and told where it is.
  `check` already does this for its random requests. It becomes the rule for every command, held
  by a test.
- **One text for people and models.** No JSON, no protocol, no option for a budget, no guessing at
  what the caller has seen.
- **The larger saving is outside the output**: fewer turns (the guide says that `check` builds, so
  `build` is not run before it) and less read early (files pointed at with their size, facts
  found with `grep` in `audit.txt` and not by reading every action).

## 1. Where the tokens go

**Measured**, from eight sessions of 28 December (agents that built or changed the booking
application; the transcripts are under `~/.claude/projects/-mnt-ssd-replaceable-studio-*-project`;
counted by the `usage` of each answer and the size of each tool result). For planning, not to be
quoted.

| | |
|---|---|
| Turns | 325 |
| Read again from the cache, all turns together | 58.0 million tokens |
| Written into the cache (everything new: outputs, files, the agent's own words) | 2.27 million |
| Written by the model | 0.56 million |
| The conversation's size at a typical turn | about 190,000 tokens (120,000 to 315,000 by session) |

At Anthropic's published prices (a cache read 0.05 to 0.1 of an input token, a cache write 1.25,
output 5 times) the bill is: reading the conversation again 34 to 51%, new text entering 25 to
33%, the model's writing 24 to 33%.

What the tools returned, 3.55 million characters:

| What it was | Calls | Share | Over 25,000 characters |
|---|---|---|---|
| The project's own files, shown | 175 | 65% | 23 |
| The guide, `AGENTS.md`, `RULES.md` | 90 | 21% | 5 |
| `check` | 49 | 3.7% | 0 |
| `build` | 25 | 2.6% | 0 |
| Other Kissly commands (`start`, `create`, `new`, `--help`) | 31 | 2.8% | 0 |
| The rest (writing files, searching) | 64 | 5% | 0 |

- Of 297 times a project file was shown, about 115 showed a file the agent had seen already.
- Agents took `build` and `check` whole: 111 of 117 runs had no `tail`, `head` or `grep` after them.
- **Read:** the two agents that built the booking application took in over 100,000 tokens of the
  guide each (`docs/plans/specialist-agents.md`, "The split"). Another agent costs another reading
  of the project, 72,000 to 94,000 tokens (`docs/plans/agent-loop.md`, stage 6).
- **From outside**, the same: in a study of 600 agent runs the number of turns explained 84% of the
  cost and the size of outputs 4% [1]. Three independent tests of tools that shrink command output
  found the tokens fell and the bill did not: +7.6%, about 0, +6.8% [2][3][4].

**So, in order:** turns taken; what is read early and carried to the end (the guide, then the
project's files); the model's writing; and last, what commands print.

**Not known:** what mistakes for lack of a fact cost. The one record says looking did not help:
agents with `repl` found no more faults than those without (`decision-repl-paused.md`). Not known
either: the share in our own long session (2,962 commands, 13.3 million characters), which is of
building Kissly, not of building with it; and whether the guide's new first page, with a size
beside each page, has cut the 100,000.

## 2. What a model needs that a person does not

| A model needs | A person needs |
|---|---|
| The verdict on the last line: its tool may cut the middle | To see that something is happening |
| An output under the size its tool cuts at. One tool cuts a failed command at about 10,000 characters, to its beginning and end, and keeps no file [5] | Colour, and marks |
| Each line whole by itself, since it searches | How long it took |
| The next command written out: it pastes | |
| The size of a file before it opens it | |
| The same words for the same input | |

Both need the first error whole, its place, and its cure.

**One text.** The open pull requests already make the only split that is needed: at a terminal,
colours and a line that moves; in a pipe, the plain words (`cli-terminal`, `terminal.zig:364-431`,
and its rule "The words are the same everywhere"). An agent reads the pipe. No option for agents,
and no looking for an agent in the environment: that would be a hidden default, and a second text
to keep true (`decision-plain-text.md`).

## 3. The ideas, judged

The price of one more turn, about 190,000 tokens read again, is what most of them fail on.

| Idea | Saves | Invites | Used untaught? | Verdict |
|---|---|---|---|---|
| Probe the size first | Only when the answer is over some 20,000 to 40,000 characters. No command should be | A turn spent to learn "small", nearly always | No | No. Say the size where a file is pointed at, in the turn already taken |
| Pages, a cursor | The same | The error is on page 3 and page 1 looked clean | Rarely. `gh` in a pipe gives 30 rows and does not say there are more [6] | No |
| A budget the caller gives | Little | Another number on every command, and the cut falls where the number says, not where the meaning does | No | No |
| **A limit, the rest said and kept** | The few large outputs: a build of 40 errors goes from about 31,000 characters to 5,000 | A limit that cuts the one line that mattered. So: cut by kind, never by position; every problem keeps a line; the count is always said | Yes, nothing to learn | **Yes: the shape** |
| Ask questions of a kept result | Much, if it replaces reading files | A command to learn, a turn for each question, an old result taken for a new one | `grep` in a file: yes. A new command: no | As files and `grep`, which is ruled already (`kissly touches` was refused for this, `code-map.md`) |
| **Answers that name the next command** | Turns: no `--help`, no search of the guide. With the way on written out, 77% of next steps narrowed, against 44% [1] | A command pasted without thought (`mv` of a found test). Only `help` may guess | Yes | **Yes. Mostly there** (`= again:`, `= keep:`) |
| Only what changed since the caller looked | Little, once the others of a kind are a line each | The caller forgot, or is another agent, and the old error is now "as before" | Yes, and that is the danger | No. By the code's hash it is sound, and that is `skipped` (`check-what-changed.md`) |
| An output for models (JSON) | Nothing: JSON took 2.6 times the tokens of a table of lines for the same rows, and was read no better [7] | A second form to keep true | Yes | No |
| A protocol in place of the command line | Nothing now: its clients cut at 25,000 tokens too [5], and its descriptions are read at every turn | A second surface | Only if installed | No. If ever, a thin cover over the same text |
| The tool decides by what the caller saw | | It cannot know: contexts are cut and handed on | | No |

## 4. Three sessions, today and new

Inside each block, today's words are kept; only what is printed changes.

### (a) A build with 40 errors of 3 kinds

**Today** (read: `build_diagnostic.zig:434`, at most 64 errors, none grouped): forty blocks like
the one below, 22 + 12 + 6, then one line. About 31,000 characters. I show one block, not forty.
The agent's tool keeps about 10,000 of them, the beginning and the end (inferred from [5]).

```
$ kissly build
error[sql_not_literal]: SQL is not written out where it is run
 --> src/add_room.ts:14:14
   |
13 | export function handle(ctx, db) {
14 |   db.execute(statements.add, [ctx.id], {});
   |              ^^^^^^^^^^^^^^ not written out here
   |
   = in: [handle] .add_room
   = why: the build checks a phase's SQL, and the server runs a prefetch's queries itself, only by reading the SQL at the call; a constant, strings joined with `+` or a template with `${}` hide it from both
   = help: write the SQL at the call, as one string in any quotes, in backticks when it spans lines; a value is a parameter: `db.execute("UPDATE orders SET paid = 1 WHERE id = ?1", [ctx.id], { rows: 1 })`
(39 more blocks)
error: the build stopped: 40 errors in 9 files
```

**New**, about 5,000 characters, one turn. Each kind's first error is whole, as above; I write
`(whole, as today)` for the three blocks and leave lines 3 to 20 of the first run out of this page.
The output itself leaves nothing out.

```
$ kissly build
error[sql_not_literal]: SQL is not written out where it is run
(whole, as today: src/add_room.ts:14:14)
error[sql_not_literal]: src/add_time.ts:31:14: not written out here
error[sql_not_literal]: src/add_time.ts:44:14: not written out here
(18 more such lines)
error[sql_not_literal]: src/waiting_list.ts:52:14: not written out here
error[write_rows_unstated]: a write that can miss does not say how many rows it changes
(whole, as today: src/cancel_booking.ts:27:3)
error[write_rows_unstated]: src/charge_failed.ts:19:3: an UPDATE: how many rows?
(10 more such lines)
error[handle_async]: a [handle] is async
(whole, as today: src/close_room.ts:2:8)
error[handle_async]: src/open_room.ts:2:8: async
(4 more such lines)
error: the build stopped: 40 errors of 3 kinds in 9 files: 22 sql_not_literal, 12 write_rows_unstated, 6 handle_async
```

A name is one cure (`decision-error-messages.md`, "Names, not numbers"), so the place and the
words under the caret are enough for the second of a kind.

### (b) A check with one failure

**Today** (read: `src/testdata/check_first_app_rule_broken.txt`), after a `kissly build` that said
two lines: two turns.

```
$ kissly check
failed: a person votes for an item once
  --> tests/one_vote.test:13:17
   |
12 | bob POST /items/$milk/votes
13 |     -> add_vote ok
   |                 ^^ it answered `already_voted`
   |
   = page: { message : You have already voted for Milk. }

1 of 1 test failed
no unit test ran: `node --import tsx --test --test-reporter=spec "src/**/*.test.ts"` found none
```

**New:** the same words, which are short already, in one turn, since the guide says `check` builds.
The last line is the verdict with its counts (today's branch says `check failed: what went wrong is
said above`, `cli-check-steps`, `check_units.zig:180`):

```
$ kissly check
(the failure, as above)
no unit test ran: `node --import tsx --test --test-reporter=spec "src/**/*.test.ts"` found none
check failed: 1 of 1 test
```

With thirty failures: the first five whole, then `failed: tests/<name>.test:13:17: it answered
...` for each of the others, as the random requests have it today (`check_random.zig:108`, `:777`).

### (c) One failure of the live site

**Today** (read: `failures_command.zig:77`, `docs/guide/failures.md:346`): the list has no limit.
A record of 16,384 failures prints 16,384 lines, about 2.8 million characters. It is the one
command with no bound.

```
$ kissly failures --data=/var/lib/myapp
time (UTC)                reference                         kind  cause  action  work  what was told  call took
2026-12-12T09:14:03.512Z  3f9a0c51d27e4b8890a1c6d2e5f70b13  application  sidecar_failed  .create_order(4)  request  failed  under 10 ms
(a line for every other failure kept)
$ kissly failures --data=/var/lib/myapp 3f9a0c51
(the error, then 24 lines of the record: read, command_errors.txt:80-110)
$ kissly replay --data=/var/lib/myapp 3f9a0c51
(...)
different: the answer is not the recorded one.
```

**New:** the newest 20 lines as today, then what was not printed, by kind, and the command for it.
The one record ends with the command that runs it again, as the development page's does.

```
$ kissly failures --data=/var/lib/myapp
time (UTC)                reference                         kind  cause  action  work  what was told  call took
2026-12-12T09:14:03.512Z  3f9a0c51d27e4b8890a1c6d2e5f70b13  application  sidecar_failed  .create_order(4)  request  failed  under 10 ms
(19 more lines)
412 failures, the newest 20 shown: 390 sidecar_failed .create_order, 22 write_constraint .add_time
all of them: kissly failures --all --data=/var/lib/myapp
$ kissly failures --data=/var/lib/myapp 3f9a0c51
(as today)
again: kissly replay --data=/var/lib/myapp 3f9a0c51
```

## 5. What to build now, and what to leave

Each step is a few hours, and worth having alone.

1. **The test that holds every command to its shape.** Three broken projects kept for it: 40
   errors of 3 kinds, 30 failing tests, a record of 500 failures. For each command it asserts: the
   output is under the command's limit in characters (8,000 proposed, under the 10,000 of [5]); the
   last line is the verdict; the counts said equal the counts there; run twice, the same bytes. It
   fails today for `build` and `failures`, and so names the work. Built first, as plan step 3 says.
2. **`build`: the second error of a kind is one line**, and the last line counts by kind. At most
   three kinds whole and 40 lines proposed; the 64 stays.
3. **The verdict is the last line of every command**, with its counts. Today `check` prints none
   when the build refused the project (read, `cli-check-steps`).
4. **`check`: failed tests after the fifth are a line each.**
5. **`failures`: the newest 20, the rest counted by kind.** The option `--all` (owner, 2027-01-02: yes). Its reason:
   the list is the one output with no bound. Without it: the list stays whole, the count line is
   printed first, and the guide says `| head`, which agents did 6 times in 117.
6. **Two lines of the guide and the template.** "`check` builds: do not run `build` before it."
   "Before you read the actions to learn who writes a column, `grep` it in `audit.txt`."
7. **A size wherever output names a file to open**: `audit.txt (412 lines: grep it)`. In lines or
   characters, which are exact; a token count is not, and is not printed.

The limit is a default nobody chose, and it is open: it is said in the output each time it cuts
(owner, 2027-01-02: yes).

**Left, and why:** the probe, pages, a budget, JSON, a protocol and "since you last looked" (section
3). A file of the last build's errors: with a line for each, none is needed. Later, and worth it:
the compiler's database has a table for diagnostics that nothing writes yet (`packages/compiler/
schema.sql:77`, `audit.txt:185-194`). When it is written, the build's facts become lines to
`grep`, as `audit.txt` is, and that is the only "query" to build.

## 6. How we would know

After Wednesday 6 January, 1 PM. One application, one commit, three tasks: the build of section
4 (a), with one error of a fourth kind hidden among the forty; a changed rule that fails six tests;
one planted failure, given by its reference. Two ways: today's text, and the new. The same model
and brief, three runs of each, since one run says little (`specialist-agents.md`). 18 short runs,
about 350,000 output tokens, a guess.

Counted: turns; tokens read from the cache, written to it, and written by the model; the bill at
one price; and whether the work was right (the build passes, the sealed tests pass, the cause
named is the planted one, the odd error mended on the first pass).

- **Kept** if the work is as right and the turns are no more.
- **Called a saving** only if the bill's median falls by more than the runs of one way differ among
  themselves. The outside tests say to expect little from output alone [2][3][4].
- **Dropped**, each part alone: the one-line form, if agents build again to see the others whole
  or miss the odd error; the limit on `failures`, if the cause named is wrong more often; the
  guide's line, if `build` is still run before `check`.

## Sources

Read by a helper agent on 2027-01-02; I did not open the pages myself.

1. TurnCost, 600 agent runs: arxiv.org/html/2610.15093
2. JetBrains on an output-shrinking tool: blog.jetbrains.com/ai/2026/07/rtk-claude-code-token-savings/
3. Quesma, the same question: quesma.com/blog/does-rtk-make-ai-coding-cheaper/
4. arxiv.org/abs/2607.12161
5. Claude Code's tools and limits: code.claude.com/docs/en/tools-reference, code.claude.com/docs/en/mcp;
   prices: platform.claude.com/docs/en/about-claude/pricing; advice:
   anthropic.com/engineering/writing-tools-for-agents
6. cli.github.com/manual/gh_pr_list, and tried in a pipe by the helper
7. improvingagents.com/blog/best-input-data-format-for-llms
