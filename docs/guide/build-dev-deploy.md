# Build, develop and deploy a project

New here? Start with [Your first app](your-first-app.md).

You are handed one program, `tiger-web`. Everything on this page is a
subcommand of it.

Every project has its own server. `tiger-web` does not contain a
server: it compiles one for your project, from your handlers. That is
why a mistake in a handler (a status no `render` covers, a route that
names no action, a write in a read) is a build error and not
something a request finds later.

## Start a project

```
tiger-web new --ts myapp
cd myapp
npm install
tiger-web dev src/
```

`new` writes:

| File | What it is |
|---|---|
| `src/*.ts` | Your handlers: `route`, `prefetch`, `handle`, `render` per action |
| `schema.sql` | Your tables, as they are now. It makes a new database |
| `migrations/0001_initial.sql` | How a database gets there: the same first tables. Every later change is a new file ([Changing the tables](where-a-rule-goes.md#changing-the-tables)) |
| `.tigerweb` | Four settings: the `build` hook, the `start` hook that launches the sidecar, `db` (the database file, `tiger_web.db` if absent), and `body_max`: the most bytes of a request's body, and of the data a `route` returns, from 1,024 to 65,535 (4,096 if absent). A longer request body is answered with a page that says it is too large and names the limit, before any of your code runs (`failures.md`, "A request that is too large"); a longer route's data fails the request at the `route` that returned it. Each byte more costs memory per connection and per request in flight; it takes effect when the server is next built (`build`, or `dev` started again). A value that is not a number in the range stops the build. So does any other key, a key given twice, or a line that is neither `key = value`, blank, nor a `#` comment, with the line it is on |
| `Dockerfile`, `.dockerignore` | A container image for the built project (see Deploy) |
| `package.json`, `tsconfig.json`, `.gitignore` | The usual |
| `package-lock.json` | The exact packages the project runs on (tsx 4.22.5, TypeScript 5.9.3, Node's types, and what they need, down to esbuild), the ones the framework's own tests passed with. `npm install` installs those and no newer ones; it writes your project's name into the file the first time. Commit it. To move to newer packages, change the versions in `package.json` and run `npm install` |

`npx tsc --noEmit` checks your project's types, once `tiger-web dev` or
`build` has run in it: the first of either puts the framework's package
in `node_modules/`. The build itself does not check types. A project
made before `@types/node` was in the scaffold's `package.json` needs it:
`npm install -D @types/node@22.19.17`.

## On Windows or a Mac

Kissly runs on Linux. On Windows use WSL 2; on a Mac, a Linux virtual
machine ([OrbStack](https://orbstack.dev) or
[Lima](https://lima-vm.io)). Everything on this page is then typed in
Linux. This is expected to work and has not been tried on every such
machine yet. Five rules:

- **Keep the project in Linux's own file system**: `~/myapp`, not
  `/mnt/c/...` or your Mac's home folder. Linux is not told of a file
  saved in a shared folder from the other side, so `dev` would not see
  your change, and a database there is not safe. `dev` stops with a
  message when the project is in one. Your editor opens the project from
  the other side: `code .` in WSL, `\\wsl$` in Explorer. A network folder
  (NFS, SMB) has the same two faults, and `dev` does not refuse it.
- **WSL 2, not WSL 1.** `wsl -l -v` says which you have.
- **Not in a Docker container with Docker's defaults**: they block
  io_uring, which the server cannot do without. `dev` says so and stops.
  [In a container](#in-a-container) has the option that allows it.
- **Open `http://localhost:3000`**, not the machine's address. A browser
  does not keep the visitor's cookie over plain HTTP from any other
  address, so nobody stays signed in.
- **Ubuntu or Debian, not Alpine**, which does not have the C library
  (glibc) that `tiger-web` needs.

## Develop: `tiger-web dev`

```
tiger-web dev [--port=N]
```

`dev`, `build` and `check` find your actions in `src/`, or in
`handlers/`. If they are in another folder, name it last:
`tiger-web dev actions/`.

Builds the server, starts it, and watches `src/`, `assets/`,
`schema.sql` and `migrations/`. The server makes the database's tables
when it starts. The server is started as a deployed one is (below,
with your `.tigerweb` start hook as the command after `--`): it starts
the sidecar that runs your TypeScript and, in a project with workers,
2 worker processes, and starts each again when it dies.

It prints its address, `Tiger Web running on http://localhost:3000`,
once a page can be served. After a saved file it says what was
restarted, once that serves. Between the save and that line a page
opened is the failure page. If the handlers do not start, or are not
ready after 10 seconds, it says so and goes on watching: save a fix.

What a saved file causes depends on what changed:

| You changed | What happens | How long |
|---|---|---|
| The body of a handler | The server replaces the sidecar and the worker processes: it kills each, and starts it again at once with the new code. The server keeps running. A request waiting on the sidecar at that moment gets the failure page (nothing was changed); a worker that was running ends `"no_answer"` and its failure action runs ([workers](workers.md)); nothing is run again | about a second |
| An action, a route, a status, or the SQL of a `prefetch` | The server is compiled again; server and sidecar are restarted on the same port | a few seconds |
| Something that does not scan or compile | The error is printed. What was running keeps running | |
| A handler file that does not load (a package that is not installed, code outside its functions that throws, a syntax error the scan does not see) | The error is printed once, with your file and line ("When the sidecar cannot load your handlers", below), and `dev` says that your handlers did not start. The server starts the sidecar again, waiting a little longer each time, up to 5 seconds; saving the fix starts it at once | |
| `schema.sql` or a file of `migrations/`, and the two agree | The server is compiled again and restarted, and applies the new migration as it starts | a few seconds |
| One of them only | The error says what the other lacks. What was running keeps running, and the database is not touched | |
| A migration that was applied already | The server refuses to start and says why. `dev` waits for the next save: put the file back, or reset the database | |

Across a server restart the database and its write-ahead log are kept,
and logged-in sessions survive if `SECRET_KEY` is set. Requests in
flight are lost.

The server `dev` runs is a Debug build with every check on, kept in
`tigerweb/dev/`. It is never the one you ship.

## Build: `tiger-web build`

```
tiger-web build src/
```

Scans the handlers, writes the generated files, and compiles the server
you ship to `tigerweb/bin/tiger-web` (optimized, assertions on). When a
handler breaks one of the framework's rules, the build stops before it
compiles anything and says where, why and what to write instead, once
for each mistake: [What the build says when it refuses a
project](build-errors.md).

A stylesheet, a font or an image goes in the project's `assets/`
directory and is compiled into the server too: [A project's own
files](assets.md).

In `tigerweb/`:

| File | Commit it? |
|---|---|
| `operations.json` | **Yes.** It gives each action the number that is stored in the write-ahead log. It only grows; a number is never reused, and a renamed action is a new one |
| Everything else | No. It is generated again by every build |

`tiger-web build --check src/` fails if the build would add to
`operations.json`. Run it in CI, so that a change to the numbers always
arrives as a diff someone reviewed.

### The first build on a machine

The first build downloads the Zig compiler (49 MB, 340 MB unpacked,
checked against a known hash before it is unpacked) and takes about a
minute. It comes from a mirror, or from ziglang.org when the mirror
cannot be reached; the hash is the same either way. After that nothing needs the network, a build takes seconds,
and a build with nothing changed takes none.

| | |
|---|---|
| Where it is kept | `$XDG_CACHE_HOME/tigerweb`, or `~/.cache/tigerweb` |
| `TIGERWEB_CACHE=<dir>` | Keep it somewhere else |
| `TIGERWEB_ZIG=<path>` | Use a Zig you already have instead of downloading. It has to be the exact version the build expects, and the build says so if it is not |

## Run the built server

In the project directory:

```
tiger-web start --port=3000 --db=/var/lib/myapp/app.db -- sh -c 'exec node --import tsx node_modules/tigerweb-node/src/bin/tigerweb-sidecar.ts "$SHM" "$SOCK"'
```

**Keep the database in a folder of its own, outside the project.** Make
`/var/lib/myapp` once, owned by the user the server runs as. A
deployment replaces the project's folder, and a database inside it goes
with it. The running server does not notice: it still holds the old
file open, answers every request as saved, and loses all of it when it
stops. Below, `app.db` is that file.

A new database is made from `schema.sql`; an older one is given the
migrations it lacks, each said as it is applied
([Changing the tables](where-a-rule-goes.md#changing-the-tables)). Both
are compiled into the server.

`start`, `schema` and `trace` are commands of your project's server.
`tiger-web` passes them on to `tigerweb/bin/tiger-web`, so on a machine
that has only the built project you run that file with the same
arguments.

Build again after `tiger-web dev` and before `tiger-web start`: `dev`
writes the same generated files for its own server, and `start` refuses
a server that is not of the files beside it.

- Options come before the other arguments, in every command:
  `failures --calls app.db`, not the other way round.
- One server runs on a database. A second is refused while the first
  runs, so stop the old one before you start the new one.
- What follows `--` is the command that runs your sidecar. The server
  starts it, starts it again if it dies, and tells it where to attach
  through two environment variables, `SHM` and `SOCK`: the same two
  your `.tigerweb` start hook is given under `dev`, where the server
  runs the hook with `sh -c`. `SOCK` is
  `/tmp/tiger_web_sidecar_<port>.sock` unless you give `--sidecar=<path>`,
  so two servers on one machine never share it. A third,
  `TIGERWEB_ROLE`, says what the process is: `requests`, or `worker`.
  A fourth, `TIGERWEB_PROCESS`, is the process's id, which it gives
  the server when it connects. The sidecar refuses to start without the
  role (a worker process without its id too), so a wrapper that clears
  the environment has to pass all four on. A fifth,
  `TIGERWEB_START_FAILURE`, names a file beside the socket where a
  sidecar that cannot start leaves why, for the server to say once;
  without it the sidecar prints it, at each start.
- The command must become the process that runs your handlers: the
  server pairs only the process it started itself, so that when that
  process ends it knows nothing of the handlers runs any more. Start
  it with `exec`, and run `node` with no `npx` around it, as above. A
  shell that runs `node` without `exec` forks where `sh` is dash
  (Debian, Ubuntu, the template's Docker image) and not where it is
  bash (macOS, Fedora), so such a line can work on one machine and not
  on the server; `npx` always starts other processes. A sidecar
  that is not the process the server started is refused, and the
  server stops, saying the line to use.
- Keep what the command starts in its process group: the server pairs
  only a sidecar that runs in the group of the process it started, so
  that when it stops one it stops everything that process started. A
  start hook that daemonizes, or moves a process into a group or
  session of its own (`setsid`), or runs it in another container, has
  that process refused.
- In a project with workers the server also starts worker processes,
  4 unless `--workers=N` (1 to 16) says otherwise, each the same
  command with `TIGERWEB_ROLE=worker`; 2 under `dev`. A worker process runs one
  worker at a time and no request handler ([workers](workers.md),
  "Worker processes, and what waits when they are busy").
- A handler that never returns (a loop that does not end) is given 5
  seconds. Then the server kills that sidecar, with everything the
  command started, and starts another. The request, and any other
  waiting on that sidecar, gets the failure page saying nothing was
  changed. Under `dev` the same happens.
- A sidecar that exits before it has connected (a start command that
  does not run, handlers that do not load) is started again after a
  wait that doubles each time, up to 5 seconds.
- Set `SECRET_KEY` to 32 bytes. Without it the server signs session
  cookies with a development key and says so.
- Your handlers and workers do not get `SECRET_KEY`: in them
  `process.env.SECRET_KEY` is `undefined`, under `dev` and `replay`
  too, and the build hook is not given it either. It is the server's
  alone, because any code that has it, a package you install included,
  can sign in as anyone. They get every other variable the server was
  started with. When your application needs a key of its own, to sign a
  link or call a payment service, give it another name (`LINK_KEY`,
  say) and another value.

What the server keeps, and where:

| | |
|---|---|
| `app.db` | The database (with SQLite's own `app.db-wal`, `app.db-shm`) |
| `app.db.wal` | The server's write-ahead log, beside its database. Move them together, back them up together, restore them together |
| `app.db.wal.aside-...` | Entries the server took out of its log at a start: the database did not hold what they record (the server had died in the middle of a request, or the database was restored from an older copy), or the end of the log could not be read. Kept for you to read. The server never reads them. Delete them when you have no use for them |
| The table `tiger_web_log`, in `app.db` | One row, the server's own: which log belongs to this database, and how far the work of workers is saved. Your handlers cannot read or change it: every name that begins with `tiger_web_` (in any case) is the framework's. SQL of a handler, a worker or a prefetch that names one fails as SQL that cannot be run (the request gets the failure page, a worker's query fails), and the build stops at SQL it can read that names one. The build refuses a `schema.sql` or a migration that does |
| The tables `tiger_web_migrations` and `tiger_web_schema`, in `app.db` | The server's own as well: which migrations were applied, and the tables as the last one left them |
| `app.db.failures` | The newest 256 failures, each under the reference its failure page shows: why it failed and, with `--failures-inputs`, what the handler was given. Its whole size (132 MiB at 256) is reserved on the disk at start; under `dev` it takes disk only as records are written. `--failures=<N>` sets how many, 0 none. `dev` keeps every call, not only failures, in 4,096 (`--failures-calls`). Read it with `tiger-web failures app.db`: [When something fails](failures.md) |
| `/dev/shm/tiger-<port>`, `tiger-<port>-workers` | Memory shared with the sidecar, about 11 MB. One pair per port: the next server on the port replaces them |

**Stopping it.** The server has no shutdown procedure. Kill it. What it
had answered is on disk, and the next start picks up from the log.
Stopped with SIGTERM or SIGINT (Ctrl-C), it first kills the processes
it started, each with everything its command started. Killed with
SIGKILL it cannot: they notice their socket close and exit, all but
one stuck in a handler that never returns.

**A new version, and going back.** Keep a folder for each version, and
none of them holds the database:

1. Copy the project to a new folder. There run `npm ci`, and after it
   `tiger-web build src/`: the build puts the framework's own package
   into `node_modules`, and `npm ci` takes it out again.
2. If the version has a new migration, make a backup (below).
3. Stop the old server and start the new one from the new folder, on the
   same database.

To go back, start the old version from its own folder. The old program
in the new folder does not do: it and the handlers beside it are from
different builds, and every page fails. If the new version changed the
tables, put the backup back first.

Do not build in the folder a running server was started from. It goes on
until one of its processes has to be replaced, and then every page fails
until you restart it.

**Room on the disk.** With its failure record the server needs about 130
MB free the first time it starts. If a start says that the database
cannot be read (`disk I/O error`), look at the free space before
anything else (`df -h`). A full disk alone does no harm to the
database. Make room and start again, and delete no file beside it:
`app.db-wal` holds what was saved last.

**Backups.** The database and the log are one thing in two files.

- Copy both, and put both back. Never put back one of them beside
  the other as it is now: the server may refuse to start, or may run
  a worker for an order the database no longer holds.
- The simple way: stop the server, copy `app.db`, `app.db-wal` (if it
  is there) and `app.db.wal`, start it again. A snapshot of the file
  system that takes them at one instant is as good.
- While it runs: copy the database first, with SQLite
  (`sqlite3 app.db ".backup copy.db"`, not `cp`: a running database
  is two files that change together), then copy `app.db.wal`. In that
  order the log holds everything the database copy does. If the
  machine went down between the two, make the pair again.
- **To put a copy back:** first stop the server: a copy put over the
  database of one that runs damages it. Then delete `app.db-wal` and
  `app.db-shm`, then put back everything that was copied together:
  `app.db`, `app.db.wal` and, when they were copied, their own `-wal`
  and `-shm`. SQLite reads whatever `-wal` it finds beside a database: one
  left from the database that was there would be read into the copy.
- Make a copy before you start a build that has a new migration. The
  build before it does not start on the changed database, so the copy
  is the way back.
- After putting a pair back, the first start may move entries to
  `app.db.wal.aside-...`: work the log recorded after the database
  was copied.
- A copy you run somewhere else (to test against real data) must not
  give a file back to the original. Start it without the log file: it
  begins a log of its own, and does nothing for the workers the
  original had not finished. With the log it would end each of them
  `"no_answer"` and run its failure action, in the copy's database,
  and whatever that action dispatches.

**When it refuses to start.** The server starts only on a database that
has the tables it was built for ([Changing the
tables](where-a-rule-goes.md#when-the-server-refuses-a-database)), and
on a database and a log it can show to belong together. It refuses, and
changes nothing, when:

- the file at the log's path is not a log;
- it is a log that another version of the server wrote, in a format
  this one does not read (the message gives both version numbers):
  start the version that wrote it, or move the log away;
- the log is another database's, or the database has never had a log
  and one is there (you copied a database, or a log, from another
  deployment);
- the database and the log began together and went separate ways (one
  of them was put back from a copy and used, then the other was put
  back).

The message names which. The way out is the same each time: put back
the file that belongs, or move the log away. Without a log the server
begins a new one, and says what the database had saved for workers
that is no longer recorded. Those workers do not run again, and no
failure action runs for them.

It does start, and says so in its log output, when the log is only
short: missing its end after a machine failure, or missing what it
could not write while the disk was full
([workers](workers.md), "What the server checks when it starts").

### When the sidecar cannot load your handlers

The sidecar runs the functions the last build bound to your
annotations, from `tigerweb/handlers.generated.ts`. It loads that file
when it starts, before it answers anything, and exits saying what is
wrong when it cannot:

| The sidecar says | Because |
|---|---|
| `error: <project>/tigerweb/handlers.generated.ts not found. Run 'tiger-web build' first` | The project has not been built here |
| `error: <project>/tigerweb/handlers.generated.ts imports a module that was not found (...). A handler file was moved or deleted since the last build: run 'tiger-web build'` | A file the last build bound a function in is gone |
| `error: <project>/tigerweb/handlers.generated.ts names a function its file no longer exports (...). Run 'tiger-web build'` | A function the last build bound was renamed, or is no longer exported |

Building again binds the functions as the files are now, or says what
it cannot bind.

A handler file that does not load is said as the build says what it
refuses ([build errors](build-errors.md)): what went wrong, your file and
line, why, and what to do.

```
error: a handler file threw as it loaded: Error: DATABASE_KEY is not set
  --> src/mail.ts:12:30
   |
12 | if (key === undefined) throw new Error("DATABASE_KEY is not set");
   |                              ^ thrown here
   |
   = why: code outside a file's functions runs once, as the file loads, before any request is answered; what it throws stops all your handlers
   = help: give it what it needs (an environment variable, a file), or move it into the function that uses it
```

What is thrown and is no `Error` (`throw "no key"`) carries no line: the
file is named.

Any other failure to load is `error: failed to load handlers: ...`, with
the reason; that includes a generated table that is not as `tiger-web
build` writes it. `tigerweb-replay` loads the same file, and stops with
the same lines.

The server starts the sidecar again for as long as it does not start. It
says why once, not at each start: again whole when the reason changes,
and otherwise in one line a minute, with the file and line and how many
starts failed. So the end of a log tells why no page is served.

## Deploy

What has to be on the machine that runs it: the project directory after
`npm install` and `tiger-web build` (the server in `tigerweb/bin/`, the
generated files in `tigerweb/`, your `src/`, `node_modules/`), and Node
22. Not `tiger-web`, and not the compiler.

Two rules today:

- **The server runs on any 64-bit machine of its architecture from
  the last ten years.** It is built for a baseline CPU (x86-64 with
  AVX2 and AES, 2013 and later; or 64-bit ARM), not for the machine
  that builds it, and on Linux it needs glibc 2.28 (2018) or newer. So
  it can be built on a laptop or in CI and copied to the server.
  Alpine is the exception: it has no glibc.
- **`tiger-web build --cpu=native src/`** builds for the CPU of the
  machine doing the build instead. Checking a session cookie gets
  faster (0.6 µs to 0.2 µs per request where the CPU has SHA
  instructions); nothing else changes measurably. Such a server may
  stop with an illegal instruction on any other machine: use it only
  when you build where you run.
- **The server needs io_uring.** Linux 5.5 or newer, and not blocked by
  the container runtime.
- **Serve it over HTTPS, with a proxy that passes `Host` on.** The
  session cookie is `Secure`: over plain HTTP a browser keeps it only
  for `localhost`. A write from another site is refused, and for a
  browser that does not send `Sec-Fetch-Site` the server compares the
  request's `Origin` with its `Host`, port included: a proxy that
  rewrites `Host` to its upstream (nginx's default; `proxy_set_header
  Host $http_host;` keeps it, port and all) makes those browsers'
  writes refused. `X-Forwarded-Host` is never
  read.

### A proxy in front

A live page is one response that stays open, and each update is
written to it when it happens. What the proxy has to do, measured with
Caddy 2.11 in Chromium, Firefox and WebKitGTK:

- **Pass the response on as it is written.** Caddy does, with its
  defaults, with compression (`encode gzip`) and over HTTP/2: an update
  was on the page a few milliseconds after the server wrote it. Caddy's
  `response_buffers` holds the whole response: the page then shows
  nothing new until the response ends, after ten minutes. nginx
  needs `proxy_http_version 1.1;` (see "Behind a proxy" in
  `live-partial-updates.md`).
- **Speak HTTP/2 to browsers**, which Caddy does over HTTPS without
  being told. Over plain HTTP/1.1 a WebKitGTK browser (GNOME Web)
  shows an update only when the next bytes arrive: the next update
  or the stream's next heartbeat.
- **Let it hold the slow and the idle clients.** The server has 128
  connections, and ends one that makes no progress: a request that has
  not arrived whole in 20 seconds, an answer read at less than 16 KiB
  in 30 seconds, a connection with nothing on it for 620 seconds.
  When all are taken and somebody waits, the one idle longest is closed
  for them, never a live page or a request being answered. A proxy keeps
  thousands of clients at little cost and passes on whole requests, and
  only it can tell them apart: count connections by address there.
- **Its idle connections need no setting.** Caddy keeps one for 2
  minutes and nginx (with `keepalive` in the `upstream`) for 60
  seconds, both less than the server does, so the proxy ends it and no
  request meets a connection that is closing. If yours keeps them for
  over 10 minutes, shorten that.
- **Nothing is needed for many tabs.** A visitor has four live pages
  at a time, whatever the protocol: a fifth tab loads, shows the page
  as it was, and asks again until another is closed.

### In a container

The scaffolded `Dockerfile` packages a built project:

```
npm install
tiger-web build src/
docker build -t myapp .
docker run -p 3000:3000 -v myapp-data:/data -e SECRET_KEY=<32 bytes> \
    --security-opt seccomp=unconfined myapp
```

- `--security-opt seccomp=unconfined` is needed because Docker's and
  Podman's default profile does not let a container use io_uring.
  Without it the server says so and exits. A profile that allows
  `io_uring_setup`, `io_uring_enter` and `io_uring_register` is the
  narrower way to do the same.
- The database and its log are in `/data`. Keep that on a volume.
- The server makes the tables of a new database, and applies the
  migrations an older one lacks, when the container starts.

## Other commands of the server

| | |
|---|---|
| `tiger-web failures app.db [<reference>]` | The failures the server kept, newest first, or one in full by its reference ([When something fails](failures.md)) |
| `tiger-web schema --db=app.db reset` | Delete the database, every row of it, and empty its log. The next start makes a new one. Refused while a server runs on it, and for a file that is not a database or is not there |
| `tiger-web trace --max=50mb :3000` | Trace the running server on port 3000 until Ctrl-C, then say where the time went ([When a page is slow](#when-a-page-is-slow)) |
| `tiger-web trace <file>.json` | Say it again of a trace made before |
| `tiger-web start --log-debug ...` | Debug log output |

## When a page is slow

Trace the server while the page is asked for, and read which part of
the work took the time. In the project directory, with the server
running:

```
tiger-web trace --max=50mb :3000
```

Open the slow page a few times, then press Ctrl-C. The trace also stops
by itself when its file has reached the size `--max` gives. What is
printed looks like this (three lines of it):

```
kind     handle_pending create_product  count     400  total     20.311 ms  median   0.026 ms  p99   0.279 ms  longest   1.113 ms
slowest    1.113 ms  start 13003540 us  handle_pending create_product
bound    not reached: --max was 52428800 bytes
```

A `kind` line is one stage of one action, the most time first. The stage
says where to look:

| Stage | What took the time |
|---|---|
| `handle_pending` | Your handlers, `handle` and `render`, with the way to the sidecar and back. The sidecar runs one request's at a time, so the wait for another's is in it too |
| `route_prefetch_pending` | Your `route` or `prefetch`, when the server has to ask the sidecar for it. It has no action's name: which one it is, is not known yet |
| `execute_route_prefetch` | The queries that `prefetch` asked for: look at their SQL and the table's indexes. For an action that writes, the wait for the write before it too |
| `execute_writes` | The writes of `handle`, and their commit |
| `render` | The server making the answer from your page. It is short |

What a trace does not hold: the queries of a `prefetch` that the server
runs without asking the sidecar, and the time a request waits before the
server takes it up. So when a page is slow and no line here is, time its
queries. A request that failed is counted, with the time until the
server gave up on it.

- **Do not add the totals up.** Requests are served side by side, so
  their times overlap.
- **A `slowest` line's start** is that span's `"ts"` in the file: search
  for the number to see what the server did around it.
- **The lines are text.** `tiger-web trace <file>.json | grep
  create_product` is one action's; the file is the one named in the
  first line, and stays where the server was started.
- The file is in the Chrome Tracing format. To see the spans drawn on a
  line of time, open it in a viewer such as <https://ui.perfetto.dev>.
- A server that `tiger-web dev` started is a Debug build, slower than the
  one you ship. Measure the one `tiger-web build` made.
