# A map of an application's code

The owner, 2026-12-29: "would it be useful to come up with a visualizer of the
code tree of user space. And show us hitting it with the many tools we have?
Also compare the intertwines between us and a React app".

**Where it stands** (owner, 2026-12-31): the first part is answered by `audit.txt`,
and its command is not built. The second is drawn, as a one-off page for one
application, and is to become a plugin once the plugin system is done. It is to work
in every language an adapter is made for.

## 1. What touches what, as text

Name an action or a table, and read what it reads, what it
writes, which pages and workers call it, and which other actions meet it in
the same tables. It answers "if I change this, what else can move?", one of
our promises (`../internal/promises.md`). Text first: an agent reads it too.

**No command** (owner, 2026-12-31). One was on the roadmap for a day, sketched as
`kissly touches`. A trial found that `grep` does as well, and four reviewers would
not build it (`../internal/decision-rejected-checks.md`, "Copies that must agree"). In its place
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
program beside `kissly` (`roadmap.md`, "A program beside `kissly`"): `kissly NAME` starts
`kissly-NAME`, with releases of its own. Its name and its place in the order beyond
"once that system is done" are open too.

### The same for every language

The owner, 2026-12-31: "We need this tree on all adapters". So the tree may
understand no language: it draws from what the build and `check` write, and those
files are the same whatever the application is written in. An adapter is not official
until its tree is drawn (`adapter-kit.md`).

**What the one-off page reads that is already the same everywhere:** the actions, their
routes, phases and statuses, the workers with their endings, and the crons
(`framework/manifest.json`); what each action saves and queries, the asserts and the
rules of the tables (`framework/check/facts.json`); `audit.txt`; the `.test` files.
None of these files is promised yet to stay as it is.

**What it still reads from TypeScript**, and what would write it instead. The right
column is proposed, not ruled: the shape of these facts is not designed.

| The tree draws | Read today from the source | To be written by |
|---|---|---|
| The code beside the light, and the phase a mistake happened in | `export function route`, and so on, up to its closing brace | the build: the first and last line of each phase |
| The line that ended the action | `return "status"` | the build: each line that returns a status |
| Which workers an action asks for | `worker.name(` | the build |
| Which actions a page calls | `action.name(` in the page's functions | the build |
| Which actions are pages | `<!DOCTYPE html` in the file | `check`: a reply that was a whole page |
| What a page holds: its title, forms, buttons and links, and where a link leads | tags in the markup, `onsubmit`, `onclick`, `href` | `check`: from the reply it was given, with the routes |
| A page that asks again on a timer, or sends the browser on | `setTimeout`, `location.assign` | the build, with the page's calls |
| The plain words for a status | `case "status":` in Render | `check`: the first words the page showed |
| How many functions ran | a count put into TypeScript's adapter | `check`: the phases it had called |
| That a status cannot happen here, because no action deletes the row | `if (!row) return "status"`, and the query's text | the build: which query a status answers for, when it finds no row. Until then those leaves are drawn as not reached |

With the line for each step above, that is all the tree needs. The source is then only
shown, never understood: a file and its line numbers are enough.

## Held to

- **Our actions meet in the database.** Two that use one table affect each
  other, and the map shows it. Functions that actions share, too.
- **The same count for both applications**, written down before either is
  drawn, by a rule a React developer would call fair.
- **Never the whole graph.** It starts at one action or one table and shows what
  that touches.
