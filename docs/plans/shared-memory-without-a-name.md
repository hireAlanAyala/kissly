# Shared memory with no name left behind

Status: designed 2027-01-02, not built. It waits until the linked tables
have landed: it changes `src/dte/`. Reviewed the same day from
TigerBeetle's side; its four changes are in the text.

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

1. The server makes the region under a name of random bytes, opens it
   once more for reading only, and removes the name. Only then does it
   give it a size. A server killed between the first of these and the
   third leaves an empty file, which takes no memory. When a name is
   there already it takes another, a fixed number of times, and never
   removes one it did not make. Not the process id: in a container it is
   often the same at every start, and one name left would then refuse
   them all.
2. It keeps both descriptors, close-on-exec, as long as it runs.
3. When it starts a handler process (`command_run` in `supervisor.zig`),
   it puts the two at 5 and 6, beside the link (3) and the start pipe (4),
   and closes everything above as it does now. A process gets the region
   of its own role only.
4. `SHM` says `fd:5:6` in place of `framework-3000`. Only the core reads
   it (`RegionMap.open`): it maps the two as it maps today's two opens.
   First it checks that the second is open for reading only (`F_GETFL`):
   were it the writable one, the request area would be unprotected and
   nothing would say so. Once both are mapped it closes them, as it
   closes today's. A second open of `fd:5:6` in the same process is
   refused in words: the core remembers that it took them, and another
   file may have the numbers by then.

**Why closed, and not kept for a second open.** Nothing that is shipped
opens twice. A process has one core for each region it is a process of,
and is a process of one (`cores_max` in `sidecar_core.zig`): the Zig and
Rust adapters open once at their start, the TypeScript one once by
`sidecar_open_region`. Only the transfer test opens again after a close,
and it makes its region by name. Kept open, 5 would let any code of the
handlers shorten the region, and the server would die at its next touch of
it.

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

## Beside it

A full `/dev/shm` kills the server as it writes its zeros, today as well:
giving the file a size reserves nothing. On Linux the room is to be
reserved first, and a start without it refused in words.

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
| `memfd_create`, with no name at any time | Linux alone, so a second way for macOS, and its read-only descriptor needs `/proc`. It gives two things more: the region's size can be sealed, which matters less once the handlers hold no descriptor, and a container's 64 MB limit on `/dev/shm` does not count it. Looked at again if one process ever needs two opens |
| `/proc/<server>/fd/N` as the name | The kernel refuses it when the server has a privilege its handlers have not, such as the right to port 80 (reasoned, not tried) |
| The descriptors sent over the control socket | Would serve `--sidecar` too, but each adapter must receive them, which JavaScript cannot without native code |

## What changes

- `src/dte/shm_bus.zig`, `src/dte/worker_dispatch.zig`: `create`. Both
  hold the same lines; one function for the two.
- `src/dte/server.zig`: `wire_sidecar` is told whether to keep names.
- `src/dte/supervisor.zig`: two more places in `command_run`. `fd_place`
  takes two descriptors below 5 today; its limits move to four below 7,
  and everything from 7 up is closed. The watcher is a fork of the server
  and holds its map, as now: harmless, since it ends with it.
- `src/kit_serve.zig`: the kit starts adapters with descriptors, as the
  server does, so that the form that ships is the one every adapter is
  tested with. It starts them by name today.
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
- `SHM` naming descriptors that are not there, are another file, or are
  both writable, and a second open: the core's words for each.
- A name that is there already: another is taken, and that one stays.
- Tests that read a server's region by name (`sim_production_real.zig`)
  or count the files (`project_tests.zig`, `integration_tests.zig`)
  change: the first reads `/proc/<server>/fd`, the others expect none.

## What a test run leaves today

Measured 2027-01-02, each run with a `/dev/shm` of its own, one after the
other. A pair is the two regions of one server. Before, and after the
tests that leave the most remove what their servers made:

| Run | Pairs left before | After |
|---|---|---|
| `test-compiler-app` | 59, 804 MB | 6, 82 MB |
| `test-project` | 25, 341 MB | 11, 150 MB |
| `test-compile -- --second=app --quick` | 16, 218 MB | 0 |
| `test-integration` | 0 (12 small files of `faketime`) | the same |
| `test-kit`, `test-rust`, `test-zig-adapter`, `test-client`, `test-production`, `test-transfer`, `test-adapter`, `unit-test` | 0 | 0 |

So these runs left 1.4 GB, and leave about 230 MB. The 6 are
servers killed right after their start, before their port is in the log
the test reads it from. Which tests leave the 11 was not looked for.

**Should the tests clear what they make?** Not each by its own code. That
is today's way, and every new way to start a server has to remember it:
the three above did not. With the design there is nothing to clear, and
the removals go. One check in `gates.sh` takes their place: a run leaves
no `framework-*` file in `/dev/shm` that no process holds.
