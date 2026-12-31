# A map of an application's code

The owner, 2026-12-29: "would it be useful to come up with a visualizer of the
code tree of user space. And show us hitting it with the many tools we have?
Also compare the intertwines between us and a React app".

**Where it stands** (owner, 2026-12-31): the first part is answered by `audit.txt`,
and its command is not built. The second is drawn, as a one-off page for one
application, and is to become a plugin once the plugin system is done.

## 1. What touches what, as text

Name an action or a table, and read what it reads, what it
writes, which pages and workers call it, and which other actions meet it in
the same tables. It answers "if I change this, what else can move?", one of
our promises (`../internal/promises.md`). Text first: an agent reads it too.

**No command** (owner, 2026-12-31). One was on the roadmap for a day, sketched as
`kissly touches`. A trial found that `grep` does as well, and four reviewers would
not build it (`copies-that-must-agree.md`, "What the trial said"). In its place
`audit.txt` says who reads a column, the one part of the answer that no file had:

- what writes a column, and what reads it: `writes` and `reads` lines;
- what no test reached, and what reads a whole table: `NOT REACHED`, `reads all of`;
- which page leads to an action: in no file of the project yet.

## 2. The map drawn

With the Next.js comparison, which builds one application twice.

- What each tool reached is lit: the actions `check` ran, the rules no test
  reached, the path a failure took, what a change can affect.
- The two applications side by side, and one number under them: **change one
  rule; how many other pieces can it affect?**

### As a plugin

The owner, 2026-12-31: the map is to be "accessible to each project", as a plugin,
"once that system is done". It stays a one-off page until then, and nothing is built
for it now.

What it needs from a project, and where that is today:

| The map draws | From | Today |
|---|---|---|
| What each action writes and reads, what a test reached, how each query finds its rows | `audit.txt` | there, and committed |
| Which page leads to which action, and which action asks for which worker | the build | the build knows it, and writes it in no file that is promised to stay as it is |
| A run moving through the code: each step that `check` or the simulator plays, with what it did | a line for each step | not there. The one-off page was made with a patched `check` |

So two things are Kissly's to give before a plugin can draw this for any project, and
both are to be designed: the build's facts, and a line for each step.

**Which kind it would be: a proposal, not ruled.** `plugins.md` has actions copied
into the application, and those run in the site that visitors use. The map is for the
developer, and reads the project's files, which no action does. The nearer form is a
program beside `kissly` (`mvp-map.md`, "The order now", item 6): `kissly NAME` starts
`kissly-NAME`, with releases of its own. Its name and its place in the order beyond
"once that system is done" are open too.

## Held to

- **Our actions meet in the database.** Two that use one table affect each
  other, and the map shows it. Functions that actions share, too.
- **The same count for both applications**, written down before either is
  drawn, by a rule a React developer would call fair.
- **Never the whole graph.** It starts at one action or one table and shows what
  that touches.
