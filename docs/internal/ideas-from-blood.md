# Ideas from Blood, and what we do with each

Read 2026-12-29, at commit `73ee570c`. Nothing here is decided or built:
each idea says which plan of ours it belongs to.

[Blood](https://github.com/anomalyco/blood) is a general-purpose language
from Anomaly, who make OpenCode ([its site](https://blood-lang.org)). It is
early pre-alpha. It matters to us because it wants what we want, code that
an agent can write, check and mend quickly, and gets there as a language
where we do it as a framework. We read its documents. We did not run it, so
what it does is what it says it does.

**Most worth taking: a test whose result cannot have changed is not run
again.** The rest is smaller, or confirms what we have.

## Worth taking

### 1. Do not run a test whose result cannot have changed

`blood test` remembers the result of a test that uses nothing from outside.
The key is the compiler, the target, the settings, and all the code the
test can reach
([source](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/pkg/verify/README.md#allocation-contract--caching)).

- **Why it fits.** Our handlers are given their time, randomness and rows,
  so the same test on the same code gives the same result
  (`decision-handler-determinism.md`). Few frameworks can say that.
- **What it would give.** The loop of refinement is change, `check`, change.
  An edit to one action would play the tests that can reach it. We have not
  measured how much that saves.
- **What is hard.** The key must hold everything a test depends on: the
  handlers and what they import, the schema and migrations, the lockfile,
  the test, and Kissly's version. One thing left out is a wrong green,
  which is worse than a slow one. `audit.txt` is written only by a run of
  all the tests, so what each test reached must be remembered with its
  result.
- **Where it belongs.** `../plans/check.md`. First measure where the time
  of a `check` goes: if it is the random requests, this saves little.

### 2. Different words for proved, tried, and never tried

Its checking library, `verify`, never answers only "passed"
([source](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/pkg/verify/README.md#core-vocabulary-modelblood)):

| Its word | Meaning |
|---|---|
| `Proved` | every reachable state was looked at |
| `Bounded` | it stopped early, "never a proof" |
| `Sampled` | random trials passed, "evidence, never a proof" |
| `Violated` | broken, with the steps that lead there |
| `Unknown` | nothing can be said, for one because every trial was thrown away |

`check` already says `never sent` and `NOT REACHED`, and our mission says
that a pass only means nothing broke in what was tried. **The one to take is
the last**: a run that tried nothing is not a pass. To look at: whether
any part of `check` can end green having tried nothing, and say so.

### 3. A broken rule must be caught for the right reason

When a fault is planted, `verify` can be told which failure must catch it.
Any other result counts as survived.

This is for our rule breaker (`../plans/mvp-map.md`, stage 3) and for the
faults we plant in our own code. A test that fails because the broken
handler crashed says nothing about the rule. The report should name what
failed, and not only that something did.

### 4. Look at every state of a small model, not at random ones

`verify` walks every reachable state of a small model and gives the steps
to a broken one.

This is for the framework, not for applications: a model of their rules
would be the handler written twice, which the owner refused
(`../plans/check.md`, "Whose the business rules are"). Our fuzzers compare
small state machines with a model at random (`src/live_fuzz.zig`,
`src/cron_fuzz.zig`). With two or three streams or crons, every order may
be few enough to try. Worth it only where a fuzzer missed something.

## Kept for a plan that waits

| Idea in Blood | Our plan | What it adds |
|---|---|---|
| A type with a condition: `type Month = u8 where self >= 1 && self <= 12` | Input limits (`../plans/mvp-map.md`, stage 3; the owner is refining it) | One line that refuses bad input and tells random requests where the edges are |
| A downloaded package that needs files or the network is refused until the project grants it | Plugins, after the MVP | An installed action would list the workers and tables it needs, and the build would refuse the rest |
| A function lists the outside services it `needs`, and a test gives it others | `../plans/worker-code-tests.md`, put off by the owner | A second way to stand in for the outside. Ours, a process with no network but our own, works in every language; this one needs the language's help |

## We have it already

- **Random input, cut down to the smallest failure, and run again.** Theirs
  gives a token to type; ours writes a test that can be kept
  (`../guide/testing-check.md`).
- **`requires` and `ensures`**, which are checked while the program runs and
  are not proofs, as they say themselves. That is our `assert`.
- **Instructions for agents that come with the tool.** Ours are the agent
  file and the guide in each new project.

## Not for us

- **Effects in every signature.** We get the same by having one place for
  the outside: a worker. An action has nothing to declare.
  Why a worker does not list what it `needs` either:
  `decision-workers-carry.md`, "Considered".
- **A command that rewrites a project for each new version.** It suits a
  language that promises to change. We mean to change as little as SQLite
  does (`../plans/versions.md`).
- **Building on it now.** Its ownership checker accepts some unsafe
  programs, and its encryption has had no audit
  ([its security page](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/.github/SECURITY.md)).

## Where it was read

At that commit: the
[README](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/README.md),
the guides on
[testing](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/docs/guide/testing.md),
[effects](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/docs/guide/effects.md)
and
[packages](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/docs/guide/packages.md),
and the page of
[`verify`](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/pkg/verify/README.md).
