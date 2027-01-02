# What agents spend their tokens on

A report the owner asked for, 2027-01-02. **Nothing here is ruled, and nothing is built.**
The owner's question: is there a command that gives an agent the gist of something, with a
count of its tokens, and lets it ask for more? Is overspending a real problem for us?

**The answer.** It is real, and the cause is reading files whole or in large pieces, not what
Kissly's own commands print. Trying the cheap changes first is recommended, and a new command
only if they are not enough.

## What was measured

The five sessions on record that worked on Kissly: 14,852 tool calls, about 11.8 million
tokens of results. A token is counted as four characters, so each figure is an estimate. The
sub-agents' own calls are not in it. These are sessions that **build Kissly**; people who
build with Kissly may differ.

| What the shell command did | Calls | Share of the shell's tokens | Middle result | 1 in 20 is over |
|---|---|---|---|---|
| Read files (`sed`, `cat`, `head`, `tail`) | 5,487 | 57% | 640 | 4,120 |
| `git diff`, `show`, `log` | 2,846 | 26% | 400 | 4,410 |
| `zig build`, the gates | 2,151 | 8% | 144 | 1,433 |
| GitHub | 726 | 4% | 201 | 2,399 |
| **Kissly's own commands** | 426 | **2%** | 259 | 1,871 |
| Everything else | 782 | 3% | | |

A command that did two of these is counted once, in the first that fits. Many of the `git`
ones print a file, so reading is more than 57%.

- **A few large results are most of it.** Those over 3,000 tokens are 6% of the calls and
  38% of the tokens.
- **The same result twice is not the problem:** 10 times in 14,852 calls.
- **The conversation is larger than any result.** The middle step carried 235,000 tokens, and
  one in ten carried over 340,000. Each step reads all of it again, at a lower price.

`guide-sections.md` found the same from the other side, in people's applications: long pages
are not read, a part is cut out of them, and agents cut the same parts again and again.

Our largest texts, in tokens: `server.zig` 64,000, `storage.zig` 63,000, `build-errors.md`
60,000, `docs/internal/files.md` 60,000, `todo.md` 57,000. The whole guide is 177,000.

## Why the gist is not always cheaper

Asking for more is one more step, and a step reads the whole conversation again. Assumed
here, and to be checked against today's prices: text read again costs a tenth of new text,
and keeping new text costs twice its price, once.

With a conversation of 235,000 tokens, one more step costs as much as 23,500 new ones. A gist
followed by one more question pays only when it keeps out more than about:

| Steps still to come | Tokens it must keep out |
|---|---|
| 20 | 5,900 |
| 100 | 2,000 |

So a small result is printed whole. The gist is for large ones, and **it must be good enough
that the agent asks for the right part the first time**, or needs nothing more. A short
session, or a new sub-agent, carries less, and there the gist pays sooner.

## What exists

Read about, not tried.

- [RTK](https://github.com/rtk-ai/rtk) shortens what common commands print. It claims 60-90%
  less; that is its own figure. Build and test output is 8% of ours, so it would reach little
  of the problem.
- [token-optimizer](https://github.com/alexgreensh/token-optimizer) is the nearest to the
  owner's idea: a long result goes to the disk, and the agent can `expand` it.
- [Anthropic's advice on tools for agents](https://www.anthropic.com/research/writing-tools-for-agents):
  pages, filters and limits by default, and a result that was cut says how to get the rest.

No command was found that prints the gist, a token count for each part, and the way to ask
for one. The search was short.

## Proposed, in this order

- [ ] **1. A list of parts at the top of our longest pages**, each with its size, so an agent
  cuts out the right one the first time. `todo.md`, `files.md` and `build-errors.md` first.
  Made by a program and checked by `tidy`, or it goes stale.
- [ ] **2. Kissly's own commands keep to a limit.** They are small today, 1 in 20 over 1,900
  tokens. Keep it so: the first problem in full, the others one line each, and a last line
  that says how many were left out and the command that shows them. Look first at what
  `check` prints on a large application, which was not measured.
- [ ] **3. Measure it in people's applications.** The same count over the trial runs, with
  their sub-agents. If reading the guide is most of it there too, go to 4.
- [ ] **4. Only then, a command that reads the guide by parts.** The idea, not a syntax:

  ```
  <command> on-the-internet
  3,900 tokens, 9 parts
  7. Update it    420
  More: <command> on-the-internet 7
  ```

  (The figures are made up.) It waits because 1 may be enough, and because a new command is
  one more thing every agent must be told about.

**How we would know it worked:** the same job done with and without the change, several times
each, counting the tokens of the whole run and whether the result was right. Fewer tokens
with a worse result is a loss.

## Questions

- OWNER: is a separate command for any file, outside Kissly, worth making? Proposed: not now.
  1 and 2 cost little and reach the same problem.
