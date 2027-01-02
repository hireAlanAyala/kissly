# Shared memory with no name left behind

Status: designed 2027-01-02, not built. It waits until the linked tables
have landed: it changes `src/dte/`.

## What is wrong

A server with handlers makes two regions of shared memory, 14 MB, as files
in `/dev/shm` named by its port. **It never removes them, not even when it
is told to stop and ends in order** (`stop_now` in `src/main.zig`; run and
seen 2027-01-02). They stay in the machine's memory until a server starts
on the same port, somebody removes them, or the machine restarts.

- On a server with one fixed port that is one pair, replaced at the next
  start: harmless.
- `dev` and the tests take a free port each time, so nothing replaces
  theirs. `dev` removes its server's pair itself, unless `dev` is killed;
  some tests do, and others do not (below). They gathered 24 GB on a
  development machine in a week (2026-12-31).
- Two servers on one port in separate networks of one machine take each
  other's name: the second replaces the first's region, and a handler
  process the first starts later opens the second's.

## The design

**The name is removed as soon as the region is open, and the server hands
its handlers the open region instead of a name.**

1. The server makes the region under a name of its own (its process id
   and the region's role; refused if it exists), opens it once more for
   reading only, and removes the name. Only then does it give it a size.
   A server killed between the first of these and the third leaves an
   empty file, which takes no memory.
2. It keeps both descriptors, close-on-exec, as long as it runs.
3. When it starts a handler process (`command_run` in `supervisor.zig`),
   it puts the two at 5 and 6, beside the link (3) and the start pipe (4),
   and closes everything above as it does now. A process gets the region
   of its own role only.
4. `SHM` says `fd:5:6` in place of `framework-3000`. Only the core reads
   it (`RegionMap.open`): it maps the two as it maps today's two opens.
   It marks both close-on-exec and keeps them open, so that a second open
   in the same process finds the region, and not another file that took
   the number.

The kernel frees the region when the last process that holds it ends. No
cleanup is left to forget, for any kind of death.

**Handlers that start again later** get the same two descriptors, since
the server keeps them. **A second server on the same port** makes a region
of its own: no name is shared, so nothing is replaced. Rule H asks for a
region nobody has written, and its check at the start stays.

Tried in C, outside the repository: the name is gone before the first
child; two children started one after the other read the call and answer;
neither can make the request area writable (`mprotect`: permission
denied), as today. Also tried: a file that Node was started with open can
be read in it, by its number. Not tried: the whole, with a server and the
addon.

## Where a name stays

`--sidecar=<path>`, where somebody else starts the handlers, for a
debugger or an adapter being written. That program is no child of the
server and can inherit nothing. There the region keeps its name by port,
as now, and stays until the port's next server. The core reads both forms.

## What breaks

- **A program between the server and the handlers must pass the
  descriptors on.** The server starts `node`, or the built program,
  itself, so nothing is between them today. Node does not pass them to
  a node it starts. When 5 and 6 are not a region, the core refuses in
  words, as it does for the environment.
- **An adapter with a hand-off of its own** opens by name today. It has to
  read the new form, so the protocol's version goes up.

## Other ways, and why not

| Way | Why not |
|---|---|
| The server removes its regions in `stop_now` | Right for a stop in order, and nothing for a kill. A few lines outside `src/dte/`, if the design has to wait long |
| The guard process removes the name when the server dies | The next server on the port may have made its own by then, and the guard can die too |
| The name is removed once all handlers have opened it | A handler that starts later cannot open it, and a removed file cannot be given its name again |
| `memfd_create`, with no name at any time | Linux alone, so a second way for macOS. It gives two things more: the region's size can be sealed, and a container's 64 MB limit on `/dev/shm` does not count it. Neither is a fault we have met. It can replace step 1 later and change nothing else |
| `/proc/<server>/fd/N` as the name | The kernel refuses it when the server has a privilege its handlers have not, such as the right to port 80 (reasoned, not tried) |
| The descriptors sent over the control socket | Would serve `--sidecar` too, but each adapter must receive them, which JavaScript cannot without native code |

## What changes

- `src/dte/shm_bus.zig`, `src/dte/worker_dispatch.zig`: `create`. Both
  hold the same lines; one function for the two.
- `src/dte/server.zig`: `wire_sidecar` is told whether to keep names.
- `src/dte/supervisor.zig`: two more places in `command_run`. The watcher
  holds neither.
- `src/dte/shm_process.zig`, `src/sidecar_core.zig`: the second form, and
  its refusals. The TypeScript worker adds `-workers` to the name itself;
  that moves to the core.
- `src/main.zig`: `SHM`'s value, by role.
- `cli.zig`, `src/benchmark_round.zig` and the tests: what removes regions
  by name goes.
- Documents: `sidecar-protocol.md` (Startup, and an adapter's own
  hand-off), the guide's table of files, `CLAUDE.md`.

## Tests

- A server that is killed, and one told to stop, leave nothing in
  `/dev/shm`. Planted: the removal left out.
- Handlers killed, started again, and answering. Planted: the descriptors
  closed after the first start.
- Two servers on one port in two networks, both answering.
- A handler process cannot write the request area.
- `SHM` naming descriptors that are not there, or are another file: the
  core's words.
- Tests that read a server's region by name (`sim_production_real.zig`)
  or count the files (`project_tests.zig`, `integration_tests.zig`)
  change: the first reads `/proc/<server>/fd`, the others expect none.

## What a test run leaves today

Measured 2027-01-02, each run with a `/dev/shm` of its own, one after the
other. A pair is the two regions of one server.

| Run | Pairs left | Memory |
|---|---|---|
| `test-compiler-app` | 58 and 59, two runs | 800 MB |
| `test-project` | 25 | 341 MB |
| `test-compile -- --second=app --quick` | 16 | 218 MB |
| `test-integration` | 0 (and 12 small files of `faketime`) | 1 MB |
| `test-kit`, `test-rust`, `test-zig-adapter`, `test-client`, `test-production`, `test-transfer`, `test-adapter`, `unit-test` | 0 | 0 |

So a full run of the gates leaves about 100 pairs, 1.4 GB. The whole of
`test-compile -- --second=app` leaves more than its quick form; it was not
counted.

**Should the tests clear what they make?** Not each by its own code. That
is today's way, and every new way to start a server has to remember it:
the three above did not. With the design there is nothing to clear, and
the removals go. One check in `gates.sh` takes their place: a run leaves
no `framework-*` file in `/dev/shm` that no process holds. Until then, a
removal in `test-compiler-app` and `test-compile` would take away three
quarters of it.
