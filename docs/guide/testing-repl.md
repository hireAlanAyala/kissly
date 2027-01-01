# See what each step does: `repl`

`kissly repl` plays the steps of a test one at a time. Under each
step it prints what the action was given and what it answered. Use it
when a test fails and you cannot see why, or to learn what a step answers
before you write its `->`.

It plays steps the way `kissly check` does: the same clock, the same
workers, the same database rules. A step that holds here holds in a test.
A test is also held to its end, which `repl` does not have: see
"What a test still asks".

## A run

Put steps in a file, `steps.txt` here. They are a test's steps, without
its first line:

```test
ann POST /items/$milk {"name": "Milk"}
ann POST /items/$milk/votes
ann POST /items/$milk/votes
    -> add_vote already_voted
expect SELECT count(*) FROM votes
```

```
kissly repl empty < steps.txt
```

```output
empty database, made by the project's 3 migrations. Nothing here is kept.
00:00:00 > ann POST /items/$milk {"name": "Milk"}
    -> create_item ok
    handle    ok
      write   INSERT OR IGNORE INTO items (id, name, created_at) VALUES ($milk, 'Milk', 1767225600000)
    render    { name : , message : Added Milk. }
00:00:00 > ann POST /items/$milk/votes
    -> add_vote ok
    prefetch  item  1 row  name Milk
              no row  vote
    handle    ok
      write   INSERT INTO votes (item_id, visitor) VALUES ($milk, '61da6f3dc380d50753175d61490b23df')
    render    { message : You voted for Milk. }
00:00:00 > ann POST /items/$milk/votes
    -> add_vote already_voted
    prefetch  item  1 row  name Milk
              vote  1 row  item_id $milk
    handle    already_voted
    render    { message : You have already voted for Milk. }
00:00:00 > expect SELECT count(*) FROM votes
    -> 1
4 steps played
```

Each step has the time of the clock before it. Under it:

| Line | What it is |
|---|---|
| `->` | The action that took the request, and its status |
| `given` | Under a worker's end: the data the worker was asked with |
| `prefetch` | The rows `prefetch` read, by their names: how many, and the first |
| `handle` | The status `handle` returned |
| `write` | Each write the action made, with its values |
| `asked` | Each worker the action asked for, with its data |
| `render` | The first line of the page, as a person reads it |
| `page` | The same of the framework's own page, after a request that failed |
| `failed` | Why an action gave no status, when no one phase failed |
| `running` | The workers that run now, and when each times out |
| `ran` | The other actions the step ran: crons, and the failure actions of workers |

A `write` is a statement the action ran, not a row it changed: an
`UPDATE` that meets no row is a write. When no write of a step changed
any row, the step says `(no row changed)`. To know what changed
otherwise, read the rows with an `expect`.

Writes and workers under `handle` are that action's own. Those of the
actions under `ran` stand under `ran`, each with its action's name.

When an action fails, the line of the phase that failed says how:
`render    it stopped with an error`. When no one phase failed, the line is `failed`: a
write the table refused, a process that ended. An action that failed made
no write. `(no action took it)` is a request that its route declined: it
returned null.

Lines in parentheses are notes. A long line is cut, and a long list says
how many it left out.

## What you may leave out

Everything a step expects. With no `->`, the answer is printed and nothing
is compared. An `expect` with no row under it prints the rows.

The lines that begin `->` or `given` are lines of a test. Copy them under
the step as they are, and they hold. They are printed whole, never cut.
A control character, or one that reorders the text or has no width, is
written as JSON writes it: `\u202e`. Others you may not see, a no-break
space or a soft hyphen, are printed as they are. An id is printed as its
digits, as a row takes it, with its `$name` in a note below.

Rows that an `expect` cannot hold are printed as `row`, not `->`, with
the reason: more than 64 rows, several rows with no `ORDER BY`, a blob,
an infinite number, more than 32 values in a row.

What you do write is held exactly as in a test. The third step above says
`already_voted`. Had the action answered `ok`, `repl` would show the
failure `check` shows, go on, and end with exit code 1.

## Begin from a test

```
kissly repl tests/one_vote.test < steps.txt
kissly repl tests/one_vote.test < /dev/null
```

The test's steps are played first, then yours. Lines are counted through
the test's file and on into yours.

## What stops it

- **A line that is not a step**, or a step the project cannot play: a
  path no action has, a `$name` with no value. It is shown as `check`
  shows it. No step after it is played. Exit code 2.
- **The end of a worker that does not run.** Play the step that asks for
  it first.
- **A step that could not be played whole**: a `let` that finds no row,
  an end for a worker that runs twice under one id, a handler that ends
  its process or does not answer, a disk with no room left. Later steps
  would stand on it.
- **A link or a file** where a folder would be, on the way to
  `framework/check/runs/repl`, where `repl` keeps its files.

A status, a row or a `given` that is not the one you wrote stops nothing.

## What a test still asks

`kissly check` holds a test to two things at its end, and `repl` has
no end:

- Every worker's end has a `given` under it.
- No worker still runs.

When every step held, the last lines say each of the two that
`check` would still fail the steps for, as `check` says it, and how many
steps have no `->`, which a test needs under each. The exit code stays 0.
After a step that failed, nothing is said of the end.

## What it does not do yet

- There is no prompt. Steps come from a file or a pipe, which is read to
  its end before anything is played.
- It opens no page: `opens`, `clicks`, `types` and `sees` are refused.
  Send the request the page sends.
- Nothing is kept. Each run begins again, and the same steps print
  the same lines.
- It runs no worker's code. You say how each ended, as in a test.

Exit codes and limits: `kissly repl --help`.
