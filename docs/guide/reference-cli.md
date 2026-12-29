# Every command and flag

<!-- Written by `./zig/zig build reference` from src/cli_arguments.zig
and src/server_arguments.zig. Do not edit: change the flags or the
help there, and build this page again. -->

`tiger-web` is one command line over two programs. The CLI is the
program that is handed out: it scaffolds a project, builds it and
runs it in development. Every project gets a server of its own,
compiled by `tiger-web build`; the server's commands are passed on to
it, so they are typed the same way.

Each program's help is below as `--help` prints it, then each
command's flags as the program parses them. A flag is written
`--name` or `--name=value`, before the arguments that have no name.

## The CLI

```text
Usage:
  tiger-web new --ts <name>                      Scaffold a TypeScript project
  tiger-web build [--check] [--cpu=native]
                                                 Scan, generate, compile the server
  tiger-web dev [--address=<ip>] [--port=N] [--timeout=N]
                                                 Build + server + sidecar + watch + reload
  tiger-web check [--keep=<file>] [tests/<name>.test ...]
                                                 Play the project's tests, tests/*.test,
                                                 or the ones named, against its handlers
                                                 and a database, in the simulated server.
                                                 Exit 0: all passed; 1: one failed, or
                                                 audit.txt waits for you; 2: one was
                                                 refused, or there is none

  Each works in the whole project: from the folder that has .tigerweb, found
  from the current one upward. The project's actions are in its src/.

  In a project that has been built, the commands of its server
  (tigerweb/bin/tiger-web), which this program passes on to it:
  tiger-web create | start | trace | schema | backup | restore | failures |
            replay | benchmark                   [their own arguments]
  `failures` only reads: with no build, it goes to the server `dev` runs, and
  that of a failed test's record (tigerweb/check/runs/) to the program that ran
  it. `replay` builds first, so that it runs the source as it is now, and leaves
  tigerweb/bin/tiger-web as it is. It runs the handlers with the TypeScript
  SDK's command unless given --handlers=<command>.

  tiger-web <command> --help says more of one command.
  tiger-web --version says which this is, and the commit it was made from.
```

### `tiger-web new`

```text
Usage:
  tiger-web new --ts <name>                      Scaffold a TypeScript project

  <name> is the folder to make, and the project's name. The files are the
  project's own from then on: nothing writes them again.
```

| Flag | Takes | When not given |
|---|---|---|
| `--ts` | nothing | off |

Arguments, in order: `<name>`.

### `tiger-web build`

```text
Usage:
  tiger-web build [--check] [--cpu=native]
                                                 Scan, generate, compile the server

    --check              Fail if the build would add an action to
                         operations.json, whose numbers are kept in the
                         data: for CI, so that they are reviewed
    --cpu=native         Compile for this machine's processor, for a server
                         that is built where it runs. Otherwise, for
                         every machine of its kind (baseline)

  The server is tigerweb/bin/tiger-web. Exit 0: built; 1: refused, and why
  is said.
```

| Flag | Takes | When not given |
|---|---|---|
| `--check` | nothing | off |
| `--cpu` | `baseline` or `native` | `baseline` |

### `tiger-web dev`

```text
Usage:
  tiger-web dev [--address=<ip>] [--port=N] [--timeout=N]
                                                 Build + server + sidecar + watch + reload

    --address=<ip>       The address to listen on. Otherwise 127.0.0.1, which
                         only this machine reaches. 0.0.0.0: every address,
                         for a phone on your network, or in a container
    --port=N             The port to listen on. Otherwise a free one is
                         picked, and the address is printed
    --timeout=N          Stop after N seconds
```

| Flag | Takes | When not given |
|---|---|---|
| `--address` | text | not set |
| `--port` | a number | 0 |
| `--timeout` | a number | 0 |

### `tiger-web check`

```text
Usage:
  tiger-web check [tests/<name>.test ...]
  tiger-web check --keep=tests/kept/<NNNN>_<name>.sql tests/<name>.test

  Plays the project's tests against its handlers and a database of
  their own, in a simulated server, and runs the tests of its
  functions.

  With no test named, in this order:
    every test of tests/*.test
    audit.txt: the project's rules, and what reached each. Commit it
    the tests it found before, that you have not kept
        (tigerweb/check/found/: keep one with mv to tests/)
    6,400 requests of its own. A mistake is kept as a test
  All but the first only when every test passed.
  Then, whatever came of these:
    the tests of functions: unit_tests in .tigerweb, a command. It
        has 5 minutes; of a failure, the last 16 KiB are shown
  With tests named, only those are played: audit.txt is left alone,
  and the tests of functions are not run, which is said.

  --keep=<file>  With one test named: when it passed, write the rows it
                 left as INSERTs, for a later test to begin from
                 (`from kept/<NNNN>_<name>.sql`). NNNN is the newest
                 migration's number. Never written over a file, nor
                 while a worker still runs

  Results, failures and the notes on tests: standard output. A refused
  test, and what is said of audit.txt: standard error. A refused test
  does not stop the others.
  The same code and tests give the same output. What your handlers
  print is not shown: tiger-web dev shows it.

  Exit 0  every test of both kinds passed, and no request of its own
          went wrong
       1  a test or a request of its own failed, the build refused
          the project, or audit.txt waits for you:
          grep "NOT ACCEPTED" audit.txt
       2  a test was refused (error[...]), or there is none

  In CI:  tiger-web check && git diff --exit-code audit.txt
```

| Flag | Takes | When not given |
|---|---|---|
| `--keep` | text | not set |

Arguments, in order: `<tests>` (optional).

## The project's server

```text
Usage:
  tiger-web create    <folder>
  tiger-web start     --address=<ip> --data=<folder> [options]
  tiger-web trace     --max=<size> :<port>
  tiger-web trace     <file>.json
  tiger-web schema    [--data=<folder>] reset
  tiger-web backup    --data=<folder> <file>
  tiger-web restore   --data=<folder> <file>
  tiger-web failures  [--calls] [--call=<n>]
                      [--export=<file> | --export-text=<file>]
                      [--data=<folder>] [<file>] [<reference>]
  tiger-web replay    --handlers=<command> [--call=<n>]
                      [--data=<folder>] [<file>] [<reference>]
  tiger-web replay    --handlers=<command> --all [--data=<folder>] [<file>]
  tiger-web replay    --handlers=<command> <text or folder of texts>
  tiger-web benchmark --ops=<mix> [options]

  create     Make a new site's database, once, in <folder>: a folder on a
             disk of this machine, outside the project, as /var/lib/shop.
             The folder is made when the one it is in is there. Never
             in the place of a database
  start      Run the server. It starts the processes that run the
             project's handlers, and starts each again when it ends.
             Without --development the server needs a key of 32 bytes
             in SECRET_KEY: openssl rand -hex 16 makes one
    --address=<ip>       The address to listen on. Always given, but with
                         --development, whose own is 127.0.0.1.
                         127.0.0.1: this machine only, for a proxy on
                         it (recommended). 0.0.0.0: every address, in a
                         container. Or one address of the machine
    --port=<n>           The port to listen on (3000)
    --data=<folder>      The folder the site's data is in, made once with
                         create. Always given: a start makes no
                         database
    --development        The data is there to be thrown away: a database
                         is made when there is none, in any folder,
                         a failure's page shows its record, and
                         SECRET_KEY and --address may be left out.
                         dev passes it: never on a server users reach
    --pack=<address>     The bucket that the files people add are kept
                         in, as https://<endpoint>/<bucket>, for an
                         application that packs any. Its key is in
                         the environment: PACK_KEY_ID, PACK_SECRET
    --sidecar=<path>     The processes that run the handlers are
                         started by something else, and connect to
                         this Unix socket
    --workers=<n>        Processes that each run one worker at a time,
                         1 to 16 (6); none for a project with no
                         worker. Of one worker at most 16 runs go
                         on or wait
    --clock-is-right=<YYYY-MM-DD>
                         The clock is right and the last save's time,
                         ahead of it, is not: saves go on from the
                         clock's time. Holds on that day (UTC) only
    --failures=<what>    What is kept of what fails: failures (that it
                         failed, and why), inputs (also the call the
                         action got and its answer, the user's input
                         with them) or calls (also every call that did
                         not fail) (failures). How many are kept is
                         failures_max in .tigerweb
    --log=<level>        What is logged: warn (warnings and errors), info
                         (also what the server does), debug (also each
                         connection) or trace (also how long each
                         request took) (info)
    --trace              Trace from the start until the bound, to a
                         file named as the trace command's is (below)
    --trace-max=<size>   The trace file's bound, needed with --trace
                         and only with it, as the trace command's --max
  trace      Attach to a running server, capture a Chrome Tracing file
             of at most --max=<size> (50mb, 1gb; at least 1kb): the
             server writes trace-YYYY-MM-DD-HHMMSS.json, the time it
             began, in its working directory, never over another,
             and stops at the bound. When it has stopped, and for
             <file>.json, a trace made before: where the time went,
             as text on stdout. Each kind of span (the stage and the
             action) with its count, total, median, p99 and longest,
             the slowest single spans, and whether the trace reached
             its bound. Exit 0: read; 1: refused, or not a trace
  schema     reset: delete the database of the project's data (data in
             .tigerweb), or of --data, every row of it, and what its
             log holds. create makes a new one, and dev its own. Its
             tables are changed by start, from the migrations the
             server was built with
  backup     Write the database of --data, as it is at one moment, to
             <file>: while the server runs or not. The copy is read
             through before it has its name, is its owner's alone to
             read, and never goes over a file that is there
  restore    Put <file>, a backup, in the place of the database of --data,
             with the server stopped. What is there is moved aside
             together, into a folder beside it, and nothing is deleted.
             Stopped half way, a start refuses, and the same command
             ends it. Workers that had not finished in the backup are
             said, by name, and not run
  failures   The failure record of the project's data (data in .tigerweb),
             or of --data=<folder>, the folder a server was started
             on, or a record's own file, one moved aside or exported:
             every failure, newest first, and with --calls every call
             recorded too (start --failures=calls); with a reference
             (8 to 32 of its hex digits; a file of such a name is
             given as ./<file>), its records in full, one per CALL
             (--call=<n>: CALL n's only); --export=<file> copies them
             to a new file of the same format, which failures and
             replay read as given; --export-text=<file> writes one
             record's CALL and its answer as text, to read, edit and
             keep as a test (--call=<n> when there are several): it
             holds the request's data. Only reads: safe beside a
             running server
  replay     The project's handlers, as last built, given a record's
             CALLs again (every CALL of the reference, or --call=<n>):
             what they print, then whether they answer as recorded,
             and what differs. Opens no database, applies nothing,
             runs no worker. Which record is as for failures.
             --handlers is the shell command that runs them
             (tiger-web replay gives the TypeScript SDK's). Exit
             0: every answer the recorded one; 1: one differs; 2:
             refused, or the handlers could not answer. --all: every
             record that can be replayed, oldest first, each CALL in
             a process of its own, the handlers' output held back;
             a line for each CALL that differs or is not answered
             in 10 s (its process killed), then the counts
             (replayed, same, different, skipped and why). Exit 2
             also when nothing could be replayed. A text (failures
             --export-text=<file>, edited or not) is told from a
             record by what is in it, and is run the same way: its
             answer compared, the same exits. One whose `answer` was
             taken out is run and its answer shown; exit 0: they
             answered; 1: they refused it (a handler threw, or the
             SDK's limits). A folder: every text in it, in the order
             of their names, each in a process of its own; a line for
             each, then the counts; exit 1 if any differs
  benchmark  Closed-loop HTTP load test: throughput and latencies. Its requests
             are the framework's own shop's: another project has none.
             It writes, so it loads only a server started with
             --development, whose data is there to be thrown away:
             start --development --data=<a new folder>
    --ops=<mix>          The actions and their weights, as
                         create_product:80,list_products:20
    --port=<n>           The port of the server to load (3000)
    --connections=<n>    Connections held open (128)
    --requests=<n>       Requests sent in all (100000)
```

### `tiger-web create`

No flags.

Arguments, in order: `<data>`.

### `tiger-web start`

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
| `--clock-is-right` | text | not set |
| `--failures` | `failures` or `inputs` or `calls` | `failures` |
| `--workers` | a number | 6 |

### `tiger-web trace`

| Flag | Takes | When not given |
|---|---|---|
| `--max` | text | not set |

Arguments, in order: `<target>`.

### `tiger-web schema`

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | not set |

Arguments, in order: `<action>`.

### `tiger-web backup`

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

Arguments, in order: `<file>`.

### `tiger-web restore`

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

Arguments, in order: `<file>`.

### `tiger-web failures`

| Flag | Takes | When not given |
|---|---|---|
| `--calls` | nothing | off |
| `--call` | a number | not set |
| `--export` | text | not set |
| `--export-text` | text | not set |
| `--data` | text | not set |

Arguments, in order: `<file>` (optional) `<reference>` (optional).

### `tiger-web replay`

| Flag | Takes | When not given |
|---|---|---|
| `--handlers` | text | not set |
| `--call` | a number | not set |
| `--all` | nothing | off |
| `--data` | text | not set |

Arguments, in order: `<file>` (optional) `<reference>` (optional).

### `tiger-web benchmark`

| Flag | Takes | When not given |
|---|---|---|
| `--port` | a number | 3000 |
| `--connections` | a number | 128 |
| `--requests` | a number | 100000 |
| `--ops` | text | required |
