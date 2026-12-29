# The guide in sections

Accepted 2026-12-28. Counts are from the runs of the trial applications.

## What is done

- [x] Step 1: `start.md`, `AGENTS.md` pointing at it, rules 2, 3 and 9.
- [x] Step 2: `actions.md` and `rules.md`. `prefetch.md`,
  `where-a-rule-goes.md`, `an-application-in-parts.md` and
  `what-is-taken-care-of.md` are gone.
- [x] Step 3: `workers.md`, and `cron.md` with "when no answer came".
- [x] Step 4: `changing-a-live-site.md`.
- [ ] Step 5: `build-dev-deploy` taken apart. It holds two parts of the old
  `workers.md` until then, for `operating.md`: "Worker processes" and "When it
  cannot write its log".
- [ ] Step 6: `failures.md` and `replay.md`.
- [ ] Step 7: `after-a-write`, `forms`, `live`; `action-order` in. `forms.md`
  has its message beside each field already, and `after-a-write.md` begins with
  the default below.
- [ ] Step 8: rules 4 and 5 as checks, every page in `word_budgets`.
- [x] The scaffold's page follows the default: not live, and `create_item`'s own
  `render` sends back the list. `your-first-app.md` follows it, and makes the
  page live where people watch each other's votes.
- [ ] Try `start.md` with a new agent that builds a first feature from it.

What differs from the design below:

- **The default is that an action's own `render` sends back what it changed**
  (owner). `// live` is for other people's changes. The design's first page
  taught live.
- `start.md` gives its feature a page of its own (`examples/first-feature`).
- `time.md`, 500 words, is a page the design does not have: `now`, `now_us`,
  local time. "Which came first?" and "what time is it there?" had no page, and
  within `actions.md` they took a third of its budget.
- Rule 3 is checked for every page already, not for the first alone.
- Five pages the design does not have, `level-*.md` (2026-12-29): the steps of
  `AGENTS.md` that only a higher level needs, moved out of it, the floor, the
  question and going up. "Step 5" below is now step 1 of `level-serious.md`.
  With them rule 5's count of 26 pages is passed; the count is not checked yet.

## 1. What the runs show

Seven distinct runs (`river` 01 and 03, `try02`, `c02`, `try04`, `c04`, `f`;
`river/02` and `river/04` are the same sessions as `try02` and `try04`), 32
agents with their sub-agents. Every run changed an existing application.
**None built a first feature**, so the runs say what a maintainer opens, and
say nothing direct about the first page.

- **Words of the guide taken per run:** 3,500 / 13,300 / 16,200 / 26,100 /
  27,000 / 27,100 / 33,700. In the four largest, 69% to 100% came as whole
  pages, and 49% to 100% was taken by sub-agents, not the main agent.
- **`AGENTS.md` is the index, and nothing else is.** Sub-agents opened the
  pages step 5 names for them, in its order, in every run: `after-a-write >
  forms > action-order`, `where-a-rule-goes > prefetch`, `testing >
  testing-workers-and-time > testing-pages`, `workers > cron`. No agent listed
  the guide to choose a page.
- **Repeats come from many agents, not from forgetting.** `testing.md` was
  read whole 13 times, by 13 agents. One agent read a page whole twice
  (two pages, one run).
- **Long pages are not read; a part is cut out of them.**

  | Page | Words | Opened | Whole | What was wanted |
  |---|---|---|---|---|
  | `build-dev-deploy` | 7,416 | 16 | 1 | "Run the built server" 5 times, for what a start does to the database |
  | `on-the-internet` | 2,963 | 15 | 0 | "7. Update it" 13 times |
  | `live-partial-updates` | 2,305 | 22 | 4 | the three headings round the line "This page is out of date", 8 or 9 times each |
  | `where-a-rule-goes` | 5,686 | 18 | 3 | "Changing the tables" 6 times, `assert` 4 |
  | `prefetch` | 4,203 | 10 | 3 | its top and "Rules" |

- **One question has no page.** "I changed the tables or actions of a site in
  use: what happens to its rows, its open pages, and its start?" was asked in
  5 of 7 runs. `migrat` was searched 9 times and matches 64 lines on 13
  pages; `out of date` 6 times, 3 lines on 2 pages; `SECRET_KEY` 16 lines on
  8 pages. Each agent then cut the same four ranges out of four pages.
- **Searched and not in the guide:** a signal that holds a list (`sig ... =
  [`, 0 lines); which headers the page's script sends (5 lines on 2 pages,
  none the answer); `csrf`, `origin`, `sec-fetch` (0 in `failures`, 3 in
  `sessions`, none on what the server checks).
- **Short pages are read whole and together:** `testing` 13 whole of 19,
  `testing-pages` 8 of 17, `testing-workers-and-time` 7 of 11, `forms` 6 of
  12, `after-a-write` 6 of 11.
- **Never opened:** `your-first-app`, `assets`, `files`, `pagination`,
  `scaling`, `sign-in-with-a-code`, `testing-errors`. Searched only:
  `sessions`, `failures`, `what-is-taken-care-of`, `build-errors` (twice,
  never read: the line in `AGENTS.md` works). `workers` and `cron`: one run.

## 2. The first page

`start.md`, 1,200 words at most, code included. `AGENTS.md` names it as the one page to read before
writing code. Outline, in order:

1. What you need (3 facts).
2. Start it (3 commands, what `dev` does at a save).
3. The parts (5 files).
4. An action is four functions: one whole action, a table of what each does
   and may not do, five rules that the build would otherwise teach by refusal.
5. A table, and its rule: `schema.sql` and a migration, both.
6. The page calls it: `action.<name>`, `// live`.
7. Test the rule: one `.test`, the two forms of `check`, see it fail.
8. When it goes wrong: a build error (search, never read), a failure (`replay`).
9. What you do not write, and the three things nothing does for you.
10. Open next, only when: each page, the moment to open it, its words.

It leaves out: workers and crons, signing in, every flag, deployment, live
pages beyond one sentence, `page` beyond `sig` and `html`, `assert`, replay
beyond one command, limits, why (the site says why). It repeats on purpose
what is in `actions.md`, `rules.md` and `testing.md`: a first feature must not
need a second page. Until steps 2 to 6 of part 5 land, its last table points
at today's pages (`actions` = `prefetch.md`, `rules` = `where-a-rule-goes.md`,
`changing-a-live-site` = `where-a-rule-goes.md#changing-the-tables`).

## 3. The sections and their pages

Sections are the kinds of agent of `specialist-agents.md`, so that one agent
reads one section and no other. Hand-written pages: 24 (25 today), about
33,000 words (58,500 today). Budget is words of prose and code together.

**Start** (everybody, once)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `start.md` | How do I build a first feature? | 1,200 | new; `your-first-app` "The parts", "Add an action", "Write the rule as a test"; `what-is-taken-care-of` in 6 lines | `what-is-taken-care-of.md` goes: the site's chapter 07 says it |
| `your-first-app.md` | The same, step by step, for a person | 2,500 | itself; "Where to go next" becomes one link to `start.md` | its 14 links |

**Actions** (main agent, when it writes one)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `actions.md` | What may each of the four functions do? | 1,500 | `prefetch` top, "Rules", "A value a query or a write is given", `now` and `random` in 300 words; `where-a-rule-goes` "A status, and the render that shows it"; `an-application-in-parts` whole, cut to 300 | "One round trip or two" (788) to `docs/internal`, 3 lines stay; "The clock and randomness in SQL" to the build errors that say it |
| `rules.md` | Where is this rule kept? | 1,500 | `where-a-rule-goes`: the table, schema, `assert`, relative write, the id a page chose, two calls that cross, a rule over time | "What a person typed" to `forms`; "Changing the tables" to `changing-a-live-site`; "Who may see what" to `sessions` |
| `sessions.md` | Who is asking, and what may they do? | 1,300 | itself, "Who may see what", what the server checks of a request's origin (asked in the runs, not written today) | |

**The page** (page agent)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `after-a-write.md` | What does the person see after a save? | 1,500 | itself, `action-order.md` whole (298), a signal that holds a list | "When a call fails" to 150 words and a link |
| `forms.md` | How is a form written and refused politely? | 1,400 | itself, `where-a-rule-goes` "What a person typed" | |
| `live.md` | What keeps an open page current? | 1,400 | `live-partial-updates` first five headings | "For the operator" to `operating`; "out of date" to `changing-a-live-site` |

**Outside a request** (worker and cron agent)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `workers.md` | How do I call an outside service? | 1,500 | "The parts", "What each part is given", "How a run ends", "Naming the action", timeout, "No automatic retries", the key | processes and waiting, the log, the checks at start, limits: `operating` and `reference-limits`; the rest to `docs/internal` |
| `cron.md` | How is owed work done on time? | 1,500 | itself, `workers` "When no answer came" cut to 300 | |

**Is it right?** (correctness agent, debugger)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `testing.md`, `testing-pages.md`, `testing-workers-and-time.md`, `testing-check.md`, `testing-kept-rows.md` | as today | 1,350 / 1,000 / 850 / 800 / 850 | unchanged | nothing: they are read whole, and already have budgets |
| `failures.md` | Why did this request fail? | 1,500 | "The reference", the page in development, `kissly failures`, replay of one record | "The server's log" (1,638) to `operating`; what is kept to `reference-limits` |
| `replay.md` | How do I run a recorded call again, changed? | 1,500 | "Replay" of `failures` (3,490): a call as text, `--call`, `--all`, the exits | the worked transcripts, to one each |

**A site in use** (whoever deploys; the main agent in every measured run)

| Page | Its question | Budget | Made from | Cut or moved |
|---|---|---|---|---|
| `changing-a-live-site.md` | What happens to rows, open pages and the start when I change it? | 1,200 | `where-a-rule-goes` "Changing the tables", `on-the-internet` "7. Update it", the "out of date" lines of `live`, `build-dev-deploy` "Move to a newer Kissly", a pointer to `testing-kept-rows` | |
| `on-the-internet.md` | How do I put it online the first time? | 1,500 | its steps 1 to 6; `build-dev-deploy` "Deploy", "Build", "Node.js" | |
| `operating.md` | The site is slow, full or wrong: what now? | 1,500 | `on-the-internet` "When something is wrong", "When the disk fills up", "What one server can do"; `scaling` whole; `failures` "The server's log"; `live` "For the operator"; `build-dev-deploy` "When a page is slow" | the 55,000 a second of `scaling`, until measured again |

**When the feature needs it** (opened by name, from `start.md`): `pagination`
(510), `sign-in-with-a-code` (1,500), `files` (1,500, from 1,853), `assets`
(1,400). Unchanged but for the budget. They are not called recipes.

**Look it up** (generated, searched, never read; no budget): `build-errors`,
`testing-errors`, `reference-cli`, `reference-limits`. `build-dev-deploy`
"Run the built server" (4,204 words of flags) goes here: `reference-cli` is
written from the code and already has each flag. `build-dev-deploy.md` is
then empty and goes.

`AGENTS.md` changes with it: its table of parts names the new pages with
their words, and `level-serious.md`, step 1, gives each reader its section.

How it meets `site/docs`: the site says why, and what Kissly is meant to be;
the guide says what to type today. The guide links to a chapter for a reason
and never copies one; no chapter is edited. Recipes stay on the site, three
of them; the guide adds none.

## 4. The rules that keep it so

| Rule | Held by |
|---|---|
| 1. A page answers one question, written as its first line, and the answer comes before the reasons | a reader |
| 2. A hand-written page has at most 1,500 words, `start.md` 1,200. A longer one is divided where its question changes | check: `word_budgets` in `src/docs_check.zig` holds three pages today; give it every page, each number with its reason |
| 3. Every page is named in `start.md` with the moment to open it and its words, and the words written there are the page's | check: a page no line of `start.md` names fails; a size off by more than 100 fails |
| 4. A link names a page and a heading that exist | check: pages are checked today; add headings |
| 5. At most 26 hand-written pages. A new one says which question had no page, and what was widened first | check: a count, with the reason beside it |
| 6. Three lines are repeated; more is a link | a reader |
| 7. A choice left to the developer is stated with the recommendation, its reason and the other way. No value is used that the page does not say | a reader; `reference-limits` is written from the code, so every default is there |
| 8. A look-up page is searched. No page and no line of `AGENTS.md` says to read one | check: `agents_words` already knows the pages `AGENTS.md` names |
| 9. Code on `start.md` is code a test runs | check: add it to `code_pages` |

## 5. The order of the work

Each step lands alone. Savings are words of the guide for one agent doing
the task named, from the counts in part 1.

| Step | What lands | Saves |
|---|---|---|
| 1, done | `start.md`, `AGENTS.md` pointing at it, rules 2, 3 and 9 for this one page | a first feature: 10,000 words (`your-first-app`, `where-a-rule-goes`, `testing`) become 2,550. Not measured in the runs: try it with a new agent first |
| 2, done | `actions.md` and `rules.md` out of `prefetch` and `where-a-rule-goes` | the reader of actions and tables: 9,900 become 3,000. Read whole 6 times in 7 runs |
| 3, done | `workers.md` to 1,500 (the open item "one set of worker pages out of three") | the worker reader: 7,400 become 1,500 |
| 4, done | `changing-a-live-site.md` | about 4,000 words and three or four searches for each agent that asked; 5 of 7 runs asked |
| 5 | `build-dev-deploy` taken apart; `on-the-internet`, `operating` | few words (it was read whole once in 16); ends 64-line search results |
| 6 | `failures.md` and `replay.md` | the debugger: 6,700 become 1,500. No run read it yet, so it is late |
| 7 | `after-a-write`, `forms`, `live` to their budgets; `action-order` in | the page reader: 5,800 become 4,300 |
| 8 | rules 4 and 5 as checks, every page in `word_budgets` | nothing now; keeps the rest |

## 6. What I would not do

- **Merge the testing pages.** Five short pages, read whole and in the order
  needed. One page would be 4,900 words that 13 agents read.
- **Write a copy of the guide for each kind of agent.** One guide; `AGENTS.md`
  says which section a reader gets.
- **Cut `build-errors.md` into a page an error.** It is searched by name, twice
  in seven runs, and the build's own message is read first.
- **Add a command that searches the guide.** `grep` did it 31 times. The
  failures were answers spread over 13 pages, which a page mends and a
  command does not.
- **Put a summary on top of a long page.** Two versions drift apart. The
  budget makes the page short.
- **Move to `docs/internal` anything a developer acts on.** A limit, a default
  or what happens at an excess stays in the guide, in the look-up pages.
- **Call the first page proved.** The runs did not build a first feature. It
  is done when a new agent builds one from it and what it links, as
  `mvp-2.md` says.
- **Shorten the site's chapters, or copy them.** They are the ideal, on purpose.
