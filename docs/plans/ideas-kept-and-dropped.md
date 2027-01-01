# Ideas, kept and dropped

2026-12-29. The owner asked for every feature and piece of syntax ever
talked about: in the long architecture chat, in their notes of March to May, and in our
documents. This is the list, sorted, "document both the keeps and drops". A
dropped idea comes back only with a new reason; the reason it went is here.

## Kept

| Idea | From | What it does | Where it stands |
|---|---|---|---|
| Copies that must agree | the report on mistakes, below | Names a repeated rule that differs from its copies | looked into on 2026-12-29 and dropped: it would have caught 1 of 16. A state's values, looked into in its place, was not built either (`../internal/decision-rejected-checks.md`) |
| A worker's own code in a test | the chat; ours, put off | Checks what is sent to a service, and what happens when it is slow, fails or never answers | part built (`worker-code-tests.md`) |
| REPL, and "stop at any request by its id" | the owner's notes | Shows the values between the phases of an action, run by hand or from a record | its first part is built, the rest paused by the owner (`../internal/decision-repl-paused.md`) |
| Input limits | the owner, December | An action states what data it takes | designed, reviewed, and dropped by the owner on 2026-12-29: a language in comments, and little gained (`../internal/decision-new-primitives.md`) |
| `// writes:` | the owner, April | Which action owns a column | not built, and when is not ruled (`draft_handle-write-ownership.md`) |
| Break each rule on purpose | the owner's notes, "mutation testing" | Names the rules no test would miss | open, its cheapest part only (`roadmap.md`) |
| Crawl every page | the owner's notes | Finds dead links and broken pages | open (`page-tests.md`, part 5). A crawl that acts like a person was tried on 2026-12-29 and is not to be built: it found 0 of 16 planted mistakes, where random requests found 4 (`../internal/decision-rejected-checks.md`) |
| Compare files with rows | the chat | Finds files that are gone, and files no row names | open (`files-for-good.md`, step 4) |
| `pack.info` | the chat | A stored file's size and kind | when an application needs it |
| "Don't touch this" | the owner's notes | Marks a part of a page that an update leaves alone | when a page shows the need |
| Teams own tables | the owner's notes | `// writes:` for a team | after `// writes:` itself |
| Plugins, copied into the project | the owner's notes | Pinned, and read like one's own code | next after Rust (`plugins.md`) |
| The code map, for any project | the owner, 2026-12-31 | Draws an application's actions, tables and pages, and a run moving through them | a one-off page today; a plugin once that system is done (`code-map.md`) |

## Dropped

| Idea | From | Why |
|---|---|---|
| Objects in place of SQL, the tables made by the engine | the owner's notes | It hides what happens |
| `[component]`, which is given all of `ctx` | the owner's notes | A plain function does it |
| `.tiger` files: code, SQL and HTML in one | the chat, April | Every editor would need support for it |
| A language server of our own | the chat, April | Help in the editor is not a cost worth designing for (owner, 2026-12-23). Since 2026-12-30 the owner means to give that help some day, with no date; errors on save need no server (`editor-help.md`) |
| Middleware, and "proxy" actions that pass a request on | the owner's notes | Control flow that no line shows |
| A copy of the rules in the browser (WASM) that shows a save early | the owner's notes | A second copy of the truth |
| React, Vue and Svelte as renderers | the owner's notes | They bring back what Kissly was a reaction to |
| An action that runs because a row is ready | ours, 2026-12-29 | Tried on paper: the hard part of a cron is its query, and that stays (`../internal/decision-new-primitives.md`) |
| Tests written as code, `await play(...)` | the chat | The `.test` language stays (owner, 2026-12-28) |
| `kissly touches`: what changes, reads and asks for a thing, on the command line | ours, 2026-12-29 | An agent with `grep` found as much (owner, 2026-12-31). `reads` lines in `audit.txt` in its place (`../internal/decision-rejected-checks.md`) |
| `create` renamed `init-data` | the chat | The commands' names are settled |

## Built already

`reset`, `build --locked`, `--version`, `start --address` required, how long
the bytes of a deleted file are kept. From the notes: signals, a guard on what an
action may reach while it decides, and every input and output recorded in
development.

## What the real mistakes say

A fresh reader sorted the 49 mistakes that attackers found in the two booking
applications by their cause in the code, without being told of an earlier
sorting. It is one kind of application, written, attacked and read by
agents; another reader would move perhaps five of them.

| Cause | Of 49 |
|---|---|
| One rule in several places, and one was missed | 11 |
| A mail or card service that was slow, late or failed, taken for a plain yes or no | 11 |
| A limit, key or check that rests on what somebody typed or a page sent | 6 |
| The row keeps only "now", so that an undo or a repeat goes wrong | 5 |
| Two rules, each right, that are wrong together | 5 |
| A way round a limit, by repeating | 4 |
| Time, Kissly's own (mended), plain slips | 7 |

- **By what people met**, wrong or missing words come first: 21.
- **15 of the 49 were made by a mending**, and all six of the last round.
- The 6,400 random requests of `check` found none of them.
- We repeat rules on purpose, and do not share them. The first line is what that
  costs until something names the copy that differs.
- A guide page is owed for the second line: a mail or a card that fails, is
  late, or never answers.
