# Every command and flag

<!-- Written by `./zig/zig build reference` from src/commands.zig,
src/cli_arguments.zig and src/server_arguments.zig. Do not edit: change
the flags or the help there, and build this page again. -->

`tiger-web` is one command line over two programs. The CLI is the
program that is handed out: it makes a project, builds it and runs it
while you write it. Every project gets a server of its own,
compiled by `tiger-web build`; the server's commands are passed on to
it, so they are typed the same way.

Below is what `tiger-web --help` prints, then each command's own
`--help` and its flags as the program parses them. On the machine a
site runs on there is only the project's server: its `--help` lists the
commands under "The project's server", in the same words. A flag is written
`--name` or `--name=value`, before the arguments that have no name.

```text
tiger-web: a web application from actions you write, on a server built for it.

Usage: tiger-web <command> [--option=value]

Write it
  new --ts <name>       Make a project
  dev                   Run it while you write: it builds at each save
  check [tests/a.test]  Test it: every tests/*.test and requests of its own,
                        or only the tests named
  reset                 Delete the development data, to begin again

When something fails
  failures [<reference>]          List what failed, or show one
  replay <reference>              Run a failed request again on the code as
                                  it is now; it changes no data
  trace --port=<n> --seconds=<n>  Say where a running server's time goes

Run it as a site: `build` on your machine, the rest on the server's
  build                                                Build the server to ship
  create  --data=<folder>                              Make a site's data, once
  start   --data=<folder> --address=<ip> [--port=<n>]  Run the server on it
  backup  --data=<folder> <file>                       Copy it, running or not
  restore --data=<folder> <file>                       Put a copy in its place;
                                                       the old is moved aside

tiger-web <command> --help  its options, an example, what its exit codes mean
tiger-web --version         which release this is, and of which commit
The guide is in every project: tigerweb/guide/your-first-app.md
```

## The CLI

### `tiger-web new`

```text
tiger-web new: make a project

Usage:
  tiger-web new --ts <name>

Example:
  tiger-web new --ts my-app

Always given:
  --ts                The language of its actions: TypeScript
  <name>              The folder to make, and the project's name

The files are the project's own from then on: nothing writes them again.

Exit 0: made. 1: refused, and nothing was made.
Guide: tigerweb/guide/your-first-app.md, in the project
```

| Flag | Takes | When not given |
|---|---|---|
| `--ts` | nothing | off |

Arguments, in order: `<name>`.

### `tiger-web build`

```text
tiger-web build: build the server you ship, tigerweb/bin/tiger-web

Usage:
  tiger-web build [options]

Example:
  tiger-web build

Options:
  --locked            Refuse to build when operations.json would change: it
                      keeps each action's number, which is in the saved data.
                      For CI, so that a new number is read before it is used
  --cpu=<kind>        baseline: runs on every machine of this one's kind.
                      native: made for this machine's processor, for a server
                      built where it runs (baseline)

Exit 0: built. 1: refused, and why is said. The server built before is left.
Guide: tigerweb/guide/build-dev-deploy.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--locked` | nothing | off |
| `--cpu` | `baseline` or `native` | `baseline` |

### `tiger-web dev`

```text
tiger-web dev: run the project while you write it: it builds at each save

Usage:
  tiger-web dev [options]

Example:
  tiger-web dev --port=3000

Options:
  --port=<n>          The port (a free one, which is said)
  --address=<ip>      Where it listens (127.0.0.1, which only this machine
                      reaches). For a phone on your network, or in a
                      container: 0.0.0.0
  --timeout=<n>       Stop after so many seconds (0: never)

Its data is there to be thrown away: `tiger-web reset` deletes it.

Exit 0: it was stopped, or its time was over. 1: refused, or its server ended,
and why is said.
Guide: tigerweb/guide/build-dev-deploy.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--address` | text | not set |
| `--port` | a number | 0 |
| `--timeout` | a number | 0 |

### `tiger-web check`

```text
tiger-web check: test the project: its tests, then requests of its own

Usage:
  tiger-web check [tests/<name>.test ...]
  tiger-web check --keep=tests/kept/<NNNN>_<name>.sql tests/<name>.test

Example:
  tiger-web check

With no test named, in this order:
  every test of tests/*.test
  audit.txt: the project's rules, and what reached each. Commit it
  the tests it found before, that you have not kept
      (tigerweb/check/found/: keep one with mv to tests/)
  6,400 requests of its own. A mistake is kept as a test
  the tests of your functions, by the command unit_tests of .tigerweb: 5 minutes
The three in the middle only when every test passed. With tests named, only
those are played, on data made for them, and audit.txt is left alone.

Options:
  --keep=<file>       With one test named that passed: write the rows it left,
                      for a test to begin from (`from kept/<NNNN>_<name>.sql`).
                      NNNN is the newest migration's number. Never over a
                      file that is there, nor while a worker still runs

Results, failures and the notes on tests: standard output. A refused test, and
what is said of audit.txt: standard error. A refused test does not stop the
others. The same code and tests give the same output. What your actions print
is not shown: tiger-web dev shows it.

In CI:
  tiger-web check && git diff --exit-code audit.txt

Exit 0: every test passed, of both kinds, and no request of its own went wrong.
     1: a test or a request of its own failed, the build refused the project,
        or audit.txt waits for you: grep "NOT ACCEPTED" audit.txt
     2: a test was refused (error[...]), or there is none.
Guide: tigerweb/guide/testing.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--keep` | text | not set |

Arguments, in order: `<tests>` (optional).


## The project's server

### `tiger-web create`

```text
tiger-web create: make a site's data, once

Usage:
  tiger-web create --data=<folder>

Example, on the machine the site runs on:
  tiger-web create --data=/var/lib/shop

Always given:
  --data=<folder>     The folder to make: on a disk of this machine, and
                      outside the project. The folder it is in is there

It never writes in the place of a database that is there.

Exit 0: made. 1: refused, and nothing was changed.
Guide: tigerweb/guide/on-the-internet.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

### `tiger-web start`

```text
tiger-web start: run the server on a site's data

Usage:
  tiger-web start --data=<folder> --address=<ip> [options]

Example, for a site made with `tiger-web create --data=/var/lib/shop`:
  tiger-web start --data=/var/lib/shop --address=127.0.0.1 --port=3000

Always given:
  --data=<folder>     The site's data, made once by `tiger-web create`
  --address=<ip>      Where it listens. Recommended: 127.0.0.1, behind a proxy
                      on this machine. In a container: 0.0.0.0
  SECRET_KEY          In the environment: 32 bytes, kept for the site's life.
                      `openssl rand -hex 16` makes one

Options:
  --port=<n>          The port (3000)
  --log=<level>       What is logged: warn, info, debug or trace (info)
  --failures=<what>   What is kept of a failure: failures, inputs, or calls,
                      which keeps what did not fail too (failures)
  --workers=<n>       Processes that run workers, 1 to 16 (6)
  --development       For data to be thrown away: needs no key and no address,
                      and shows failures on the page. Never where people reach
  --pack=<address>    The bucket for people's files, if the project keeps any:
                      https://<endpoint>/<bucket>
  --pack-hour-site=<size> --pack-hour-person=<size> --pack-hour-strangers=<size>
                      How much may be added in an hour: by everyone, by one
                      person, by all who are not signed in. Always given, all
                      three, if the project keeps files
  --pack-delete-days=<n>  How many days a deleted file's bytes are kept, always
                      given if the project deletes any: at least the age of the
                      oldest backup you would put back
  Seldom: --trace --trace-max=<size>, --sidecar=<path>,
          --clock-is-right=<YYYY-MM-DD> (tigerweb/guide/build-dev-deploy.md)

Exit: it runs until it is stopped. 1: refused, and nothing was changed.
Every missing thing is said at once.
Guide: tigerweb/guide/on-the-internet.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--address` | text | not set |
| `--port` | a number | 3000 |
| `--log` | `warn` or `info` or `debug` or `trace` | `info` |
| `--trace` | nothing | off |
| `--trace-max` | text | not set |
| `--sidecar` | text | not set |
| `--data` | text | not set |
| `--development` | nothing | off |
| `--pack` | text | not set |
| `--pack-delete-days` | a number | not set |
| `--pack-hour-site` | a size, as `256MiB` or `1GiB` | not set |
| `--pack-hour-person` | a size, as `256MiB` or `1GiB` | not set |
| `--pack-hour-strangers` | a size, as `256MiB` or `1GiB` | not set |
| `--clock-is-right` | text | not set |
| `--failures` | `failures` or `inputs` or `calls` | `failures` |
| `--workers` | a number | 6 |

### `tiger-web trace`

```text
tiger-web trace: say where a running server's time goes

Usage:
  tiger-web trace --port=<n> --seconds=<n> [--file-max=<size>]
  tiger-web trace <file>.json

Example, with a server on port 3000 (ask it for the slow page meanwhile):
  tiger-web trace --port=3000 --seconds=30

Always given:
  --port=<n>          The port of the running server
  --seconds=<n>       How long to trace, 1 to 3600. Ctrl-C ends it earlier

Options:
  --file-max=<size>   The most the trace's file may take, as 100kb or 1gb: the
                      trace ends when it is full (50mb)
  <file>.json         A trace made before, to say it again of

The file is made in the server's folder, trace-<time>.json. What is printed:
each stage of each action, with its count, total, median, p99 and longest, then
the slowest single ones.

Exit 0: said. 1: refused, or the file is no trace.
Guide: tigerweb/guide/build-dev-deploy.md, "When a page is slow"
```

| Flag | Takes | When not given |
|---|---|---|
| `--port` | a number | not set |
| `--seconds` | a number | not set |
| `--file-max` | text | not set |

Arguments, in order: `<file>` (optional).

### `tiger-web reset`

```text
tiger-web reset: delete the development data, to begin again

Usage:
  tiger-web reset

Example, in the project:
  tiger-web reset

Deleted: every row, and the files people added. `tiger-web dev` makes a new
database. The folder is the one `data` names in .tigerweb, or the project's.
A site's data is refused, and so is a database that does not say which it is.

Exit 0: deleted, and each file is named. 1: refused, and nothing was deleted.
Guide: tigerweb/guide/build-dev-deploy.md
```

No flags.

### `tiger-web backup`

```text
tiger-web backup: copy a site's data to a file, with the server running or not

Usage:
  tiger-web backup --data=<folder> <file>

Example, for a site made with `tiger-web create --data=/var/lib/shop`:
  tiger-web backup --data=/var/lib/shop /var/backups/shop-monday.db

Always given:
  --data=<folder>     The site's data
  <file>              The file to make: never one that is there

The copy is of one moment, is read through before it has its name, and only its
owner may read it.

Exit 0: made. 1: refused or failed, and there is no such file.
Guide: tigerweb/guide/on-the-internet.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

Arguments, in order: `<file>`.

### `tiger-web restore`

```text
tiger-web restore: put a backup in the data's place, with the server stopped

Usage:
  tiger-web restore --data=<folder> <file>

Example, for a file `tiger-web backup` made:
  tiger-web restore --data=/var/lib/shop /var/backups/shop-monday.db

Always given:
  --data=<folder>     The site's data
  <file>              The backup

What was there is moved aside, into a folder beside it: nothing is deleted.
Workers that had not finished in the backup are named, and not run.

Exit 0: in place. 1: refused, and why is said. One that was stopped half way is
ended by the same command, and a server does not start before.
Guide: tigerweb/guide/on-the-internet.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

Arguments, in order: `<file>`.

### `tiger-web failures`

```text
tiger-web failures: list what failed, or show one by its reference

Usage:
  tiger-web failures [options] [<file>] [<reference>]

Example, in the project:
  tiger-web failures

Options:
  <reference>         The one a failure's page and log line give, or its first
                      8 digits or more: that one, in full
  --data=<folder>     A site's data (the project's own)
  <file>              A record's own file, as --export makes
  --calls             List the requests that did not fail too, when they are
                      kept: under dev, and with start --failures=calls
  --call=<n>          Of the reference, only its call <n>, from 1
  --export-text=<file>  Write one call and its answer as text, to read, edit
                      and give to replay. It holds what the person sent
  --export=<file>     Copy the reference's records to a file, to keep

It only reads: beside a running server too.

Exit 0: said, and none is an answer. 1: refused, and why is said.
Guide: tigerweb/guide/failures.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--calls` | nothing | off |
| `--call` | a number | not set |
| `--export` | text | not set |
| `--export-text` | text | not set |
| `--data` | text | not set |

Arguments, in order: `<file>` (optional) `<reference>` (optional).

### `tiger-web replay`

```text
tiger-web replay: run a failed request again, on the code as it is now

Usage:
  tiger-web replay [options] [<file>] [<reference>]
  tiger-web replay --all [--data=<folder>]

Example, with a reference that `tiger-web failures` gave:
  tiger-web replay 3f9a0c51

It says whether your actions answer as they did, and what differs. It changes
no data: no database is opened and no worker is run.

Options:
  <reference>         The failure's, or its first 8 digits or more
  --data=<folder>     A site's data (the project's own)
  <file>              A record's own file; or a call as text, which
                      `failures --export-text` makes; or a folder of texts
  --all               Every request that is kept, each in a process of its own
  --call=<n>          Of the reference, only its call <n>, from 1
  --handlers=<command>  What runs the handlers. The program gives it itself

Exit 0: every answer is the one recorded. 1: one differs. 2: refused, or
nothing could be replayed. Of a text whose `answer` was taken out: 0, they
answered; 1, they refused it.
Guide: tigerweb/guide/failures.md
```

| Flag | Takes | When not given |
|---|---|---|
| `--handlers` | text | not set |
| `--call` | a number | not set |
| `--all` | nothing | off |
| `--data` | text | not set |

Arguments, in order: `<file>` (optional) `<reference>` (optional).
