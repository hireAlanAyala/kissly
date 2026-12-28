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
  tiger-web build [--check] [--cpu=native] [<path>]
                                                 Scan, generate, compile the server
  tiger-web dev [--port=N] [--timeout=N] [<path>]
                                                 Build + server + sidecar + watch + reload
  tiger-web check [<path>] [tests/<name>.test ...]
                                                 Play the project's tests, tests/*.test,
                                                 or the ones named, against its handlers
                                                 and a database, in the simulated server.
                                                 Exit 0: all passed; 1: one failed, or
                                                 audit.txt waits for you; 2: one was
                                                 refused, or there is none
  <path> is the folder of the project's actions: when not given, src/ or
  handlers/, whichever the project has.

  In a project that has been built, the commands of its server
  (tigerweb/bin/tiger-web), which this program passes on to it:
  tiger-web create | start | trace | schema | backup | restore | failures |
            replay | benchmark                   [their own arguments]
  `failures` and `replay` only read: with no build, they go to the server
  `dev` runs, and those of a failed test's record (tigerweb/check/runs/) to
  the program that ran it. `replay` runs the handlers with the TypeScript SDK's
  command unless given --handlers=<command>.

  tiger-web <command> --help says more of one command.
```

### `tiger-web new`

| Flag | Takes | When not given |
|---|---|---|
| `--ts` | nothing | off |

Arguments, in order: `<name>`.

### `tiger-web build`

| Flag | Takes | When not given |
|---|---|---|
| `--check` | nothing | off |
| `--cpu` | `baseline` or `native` | `baseline` |

Arguments, in order: `<path>` (optional).

### `tiger-web dev`

| Flag | Takes | When not given |
|---|---|---|
| `--port` | a number | 0 |
| `--timeout` | a number | 0 |

Arguments, in order: `<path>` (optional).

### `tiger-web check`

No flags.

Arguments, in order: `<path>` (optional) `<tests>` (optional).

## The project's server

```text
Usage:
  tiger-web create    <folder>
  tiger-web start     --address=<ip> --data=<folder> [options] [-- sidecar-command...]
  tiger-web trace     --max=<size> :<port>
  tiger-web trace     <file>.json
  tiger-web schema    --data=<folder> reset
  tiger-web backup    --data=<folder> <file>
  tiger-web restore   --data=<folder> <file>
  tiger-web failures  [--calls] [--call=<n>] [--raw | --export=<file>]
                      <data> [<reference>]
  tiger-web replay    --handlers=<command> [--call=<n>]
                      <data> [<reference>]
  tiger-web replay    --handlers=<command> --all <data>
  tiger-web replay    --handlers=<command> <file>.json
  tiger-web benchmark [options]

  create     Make a new site's database, once, in <folder>: a folder on a
             disk of this machine, outside the project, as /var/lib/shop.
             The folder is made when the one it is in is there. Never
             in the place of a database
  start      Run the server. The command after -- is the sidecar's: the
             server starts it, supervises it and starts it again.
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
                         and SECRET_KEY and --address may be left out.
                         dev passes it: never on a server users reach
    --sidecar=<path>     The Unix socket sidecars connect to, for a
                         sidecar started by something else
    --workers=<n>        Worker processes started with the command
                         after --, 1 to 16 (4); none for a project
                         with no worker
    --clock-is-right=<YYYY-MM-DD>
                         The clock is right and the last save's time,
                         ahead of it, is not: saves go on from the
                         clock's time. Holds on that day (UTC) only
    --failures=<n>       Slots of the failure record, each one
                         failure (256, at most 16384; 0 keeps none)
    --failures-inputs    Keep each failure's CALL and answer, the
                         user's input with them
    --failures-calls     Keep every CALL a sidecar answered, not only
                         failures (implies --failures-inputs)
    --failures-on-page   Show a failure's record on its page. For
                         development: never on a server users reach
    --log-debug          Log debug messages too
    --log-trace          Log each request's timings (needs --log-debug)
    --log-quiet          Log only warnings and errors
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
  schema     reset: delete the database of --data, every row of it, and
             what its log holds. create makes a new one, and dev its
             own. Its tables are changed by start, from the migrations
             the server was built with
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
  failures   The failure record of <data>, the folder a server was started
             on (. for dev's), or a record's own file, one moved aside
             or exported too: every failure, newest first, and with
             --calls every call recorded too (--failures-calls); with a reference (8 to 32
             of its hex digits), its records in full, one per CALL
             (--call=<n>: CALL n's only); --raw writes one record's
             CALL then its answer to stdout (--call=<n> picks it when
             there are several); --export=<file> copies its records to
             a new file of the same format, which failures and replay
             read as given; --export=<file>.json writes one record's
             CALL as text to read and edit (--call=<n> when there are
             several). Only reads: safe beside a running server
  replay     The project's handlers, as they are now, given a record's
             CALLs again (every CALL of the reference, or --call=<n>):
             what they print, then whether they answer as recorded,
             and what differs. Opens no database, applies nothing,
             runs no worker. <data> is as for failures. --handlers is
             the shell command that runs
             them (tiger-web replay gives the TypeScript SDK's). Exit
             0: every answer the recorded one; 1: one differs; 2:
             refused, or the handlers could not answer. --all: every
             record that can be replayed, oldest first, each CALL in
             a process of its own, the handlers' output held back;
             a line for each CALL that differs or is not answered
             in 10 s (its process killed), then the counts
             (replayed, same, different, skipped and why). Exit 2
             also when nothing could be replayed. <file>.json: the
             CALL a text says (failures --export=<file>.json, edited
             or not), checked as outside input, encoded and given to
             the handlers: what they print, then their answer
             decoded. Exit 0: they answered; 1: they refused it (a
             handler threw, or the SDK's limits); 2: the file was
             refused, or the handlers could not answer
  benchmark  Closed-loop HTTP load test: throughput and latencies. Its requests
             are the framework's own shop's: another project has none
    --port=<n>           The port of the server to load (3000)
    --connections=<n>    Connections held open (128)
    --requests=<n>       Requests sent in all (100000)
    --ops=<mix>          The actions and their weights
                         (create_product:80,list_products:20)
```

### `tiger-web create`

No flags.

Arguments, in order: `<data>`.

### `tiger-web start`

| Flag | Takes | When not given |
|---|---|---|
| `--address` | text | not set |
| `--port` | a number | 3000 |
| `--log-debug` | nothing | off |
| `--log-trace` | nothing | off |
| `--log-quiet` | nothing | off |
| `--trace` | nothing | off |
| `--trace-max` | text | not set |
| `--sidecar` | text | not set |
| `--data` | text | not set |
| `--development` | nothing | off |
| `--clock-is-right` | text | not set |
| `--failures` | a number | 256 |
| `--failures-inputs` | nothing | off |
| `--failures-calls` | nothing | off |
| `--failures-on-page` | nothing | off |
| `--workers` | a number | 6 |

Everything after `--` is the command that runs the sidecar.

### `tiger-web trace`

| Flag | Takes | When not given |
|---|---|---|
| `--max` | text | not set |

Arguments, in order: `<target>`.

### `tiger-web schema`

| Flag | Takes | When not given |
|---|---|---|
| `--data` | text | required |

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
| `--raw` | nothing | off |
| `--calls` | nothing | off |
| `--call` | a number | not set |
| `--export` | text | not set |

Arguments, in order: `<data>` `<reference>` (optional).

### `tiger-web replay`

| Flag | Takes | When not given |
|---|---|---|
| `--handlers` | text | not set |
| `--call` | a number | not set |
| `--all` | nothing | off |

Arguments, in order: `<path>` `<reference>` (optional).

### `tiger-web benchmark`

| Flag | Takes | When not given |
|---|---|---|
| `--port` | a number | 3000 |
| `--connections` | a number | 128 |
| `--requests` | a number | 100000 |
| `--ops` | text | `create_product:80,list_products:20` |
