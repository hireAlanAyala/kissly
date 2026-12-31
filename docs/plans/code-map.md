# A map of an application's code

The owner, 2026-12-29: "would it be useful to come up with a visualizer of the
code tree of user space. And show us hitting it with the many tools we have?
Also compare the intertwines between us and a React app". Two parts, in this
order; neither is designed and no words are ruled.

## 1. What touches what, as text

Name an action or a table, and read what it reads, what it
writes, which pages and workers call it, and which other actions meet it in
the same tables. It answers "if I change this, what else can move?", one of
our promises (`../internal/promises.md`). Text first: an agent reads it too.

The owner, 2026-12-30: it is asked on the command line, its output is more
data than prose, so that a language model can understand it, and it is on the
roadmap (`mvp-map.md`). The sketch, `kissly touches`, and what is still open:
`copies-that-must-agree.md`, "As data".

The build and `check` know most of it: the actions, their queries, who writes
which column (`audit.txt`). What no file says yet is who reads a column.

**Tried once, and not shown to help**: six readers looked for known faults, three with
a list of where actions meet (4, 4 and 2 of eight found) and three without (1, 2 and
3; `mvp-2.md`). Its better use may be before a change.

## 2. The map drawn

With the Next.js comparison, which builds one application twice.

- What each tool reached is lit: the actions `check` ran, the rules no test
  reached, the path a failure took, what a change can affect.
- The two applications side by side, and one number under them: **change one
  rule; how many other pieces can it affect?**

## Held to

- **Our actions meet in the database.** Two that use one table affect each
  other, and the map shows it. Functions that actions share, too.
- **The same count for both applications**, written down before either is
  drawn, by a rule a React developer would call fair.
- **Never the whole graph.** It starts at one action or one table and shows what
  that touches.
