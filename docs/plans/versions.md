# Version numbers, and what each promises

From the owner's question, 2026-12-28. A number before the first outside
person promises something to nobody, so there is none until then.

**The aim is an API that does not churn** (owner, the same day: "I do plan to be like
SQLite on API churn"). Until the first outside person the experiments may still change
words. From then on an application, its database, its tests and its start command go on
working with every later version. What holds it: applications of each earlier version are
kept, built and checked with every new one.

| Moment | Version | What it promises |
|---|---|---|
| Now, during the experiments | none | Anything can change |
| The first outside person | **0.1.0** | A small step (0.1.1) breaks no application. A larger one (0.2.0) may, and the changelog says what to change |
| Some real applications have run for months, and few breaking changes are left | **1.0.0** | As SQLite: an application, its data and its tests go on working with every later 1.x |
| After that | 1.1, 1.2 | We try never to need a 2.0 |

## Before 0.1.0

- [ ] **What the promise covers**, written down: actions, a page's code, tests,
  the commands, the settings file, the files on disk. Not the inside, nor the
  words of the log.
- [x] **One number for everything**: command, server and language adapters go
  together (`../internal/decision-package-naming.md`).
- [ ] **Each breaking change says how to move**, with the code before and after.
- [ ] **Old applications are built and tested with every change**
  (`our-own-practice.md`, habit 5).
- [ ] **Data is held more strictly than code.** From 0.1.0 on a new version opens
  an older database, or refuses it and leaves it as it was.

The changelog marks breaking changes already, and goes on doing so. The
release job exists (`src/scripts/release.zig`); when the first is made is the
owner's to say.

## Before 1.0.0

- [ ] A last review of the syntax and the names. SQLite removes hardly
  anything, the bad ideas too: before 1.0 is the cheapest time to mend one.

## Not planned

Versions that are supported for years, beta channels, and a number of its own
for each adapter. They are work for us and help nobody until many people use
Kissly.
