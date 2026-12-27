# Decision: a program that panics stops, within five seconds

2026-12-25. Built: `src/framework/stdx/panic.zig`. Test programs,
2026-12-26: `src/test_runner.zig`.

## What goes wrong without it

An assertion that fails must end the server: it is what every other
guarantee here rests on. On aarch64 Linux it often did not. The server
wrote one frame of its stack again and again, about 1.5 MB a second, kept
its port and its database's lock, and answered nobody. Nothing started it
again, because it had not ended, and with sidecars it did not answer
SIGTERM either: the signal is only noted, for a loop that no longer turns.

It was found by a test that waited for such a child, which held CI's
arm64 job for three hours.

## The cause

Zig 0.14.1, `lib/std/debug/SelfInfo.zig:2136`. A function's unwind table
says, for each address, where its frame starts (the CFA) and where the
registers are saved. `DW_CFA_remember_state` and `DW_CFA_restore_state`
put both aside and back around an epilogue. Zig keeps the registers' part
only. So for code laid out after an epilogue, where compilers put
panics, the frame is taken to start where the epilogue left it: at the
stack pointer. When the function saved its return address at the same
place in its frame as the one it called, the unwinder reads the callee's
again, and is where it was.

- 0.15.1 has the same lines. Zig's master, after 0.15.2, saves both
  (`debug/Dwarf/Unwind/VirtualMachine.zig`).
- aarch64 macOS does not use this unwinder. x86-64 cannot loop: a call
  puts the return address on the stack, so each step goes up at least
  eight bytes; and none of the 3,044 functions of our server there uses
  the two instructions.
- Counted in the arm64 production server: of 6,282 places that call a
  panic, 5,511 get the wrong frame, and at 516 of them the first step
  already loops. The others end, with a trace of one or two frames.

Shown by changing that one thing in a copy of Zig's library: nothing
hangs any more.

Zig's handler has a second way not to end, on every machine: it writes
to a standard error that is a full pipe nobody reads.

## Rates

On GitHub's `ubuntu-24.04-arm`. "Hung" is still there after 10 s (a
test) or 15 s (a server). It depends on the place of the panic, not on
chance: each place always hangs or never does.

| | Zig's handler | This one |
|---|---|---|
| Server, Debug: a panic, an assertion, a fault, two refused statements | hung 400 of 400 | stopped 4,000 of 4,000 |
| Server, production: a panic; a statement refused when prepared | hung 160 of 160 | stopped 1,600 of 1,600 |
| Server, production: an assertion, a fault, a statement refused as it ran | hung 0 of 600 | stopped 2,400 of 2,400 |

Zig's library with the one change: 2,000 of 2,000 servers stopped.

## What was decided

Both of these, because each covers what the other cannot.

1. **A trace that cannot go on.** It follows the frame pointers, at most
   64 frames, each above the last. It names what the repaired unwinder
   names, line for line, for the panics compared: every function that
   calls another keeps a frame pointer (the 456 of 3,021 without one in
   the arm64 server call nothing). A fault inside a function that calls
   nothing may lack its direct caller. The addresses are written before
   anything is looked up.
2. **A bound the kernel keeps**, five seconds: alarm(2), whose handler
   aborts. It holds for what no loop bound covers: a write that waits, a
   lock, a file that does not answer. The signal is unblocked first, as a
   program inherits the signals blocked in what started it.

The bound alone would stop the server, but after five seconds of one
repeated line and with no usable trace. The trace alone would wait on a
full pipe.

TigerBeetle has neither, and needs neither: its release is stripped, so
Zig's handler writes the message and walks nothing (`strip_root_module`
in its `build.zig`). A user's server keeps its debug information, because
the trace is how a failure in production is found.

A panic or a fault while one is written says so in a line and aborts.
A trace that could not be written, for one because the program's file
could not be read, says that in a line too: one that ends early without
it was cut by the bound.

## While it is dying

Measured with a full pipe, the longest it can take: the port, the lock
and the sidecars are let go together after 5.1 to 5.2 s. A client
connects and gets no answer. A second start is refused after a second,
"in use by another server". SIGTERM changes nothing before the bound.

## What has it

The server, the CLI, the fuzzers, `tiger-replay`, and since 2026-12-26
every test program ("Test programs", below). A test whose child is to
stop bounds its wait.

`tiger-web dev` reads a server that ended by SIGABRT as exit code 134. The
exit code by which a development server says that it stopped at an
assertion (`failure_record.assertion_stop_exit_code`) is an ordinary exit
and passes nothing here.

## What the tests hold it to

The tests of the bound run with the server's five seconds. The tests of
what a trace says give it 120 (`write_max_tests_s`, which only a test
binary has): the bound is meant to cut a trace on a slow machine, so a
test that wants all of one within it fails on such a machine. The first
to do so was CI's coverage run. kcov writes its report every five seconds
(`--output-interval`), and a process it traces that stops meanwhile waits
until it is written: 4 to 5 s on a workstation, where the trace takes
0.05 s, and longer on CI. The integration test, of a real server with
the real bound, asks for the addresses and not for the functions.

## Test programs

A test program's root file is its runner, and Zig's has Zig's handler. On
2026-12-26 that held CI's arm64 job for 45 minutes a second time: a test
failed for one seed in seven and left its coverage mark set, the next
test asserted that none was, and that panic never ended. The job was
cancelled, and its log had neither the failure nor the seed: `zig build`
gives each run a new seed and holds back what a test program writes until
it ends.

So the runner is ours (`src/test_runner.zig`, Zig's file with marked
edits), and every test program has it (`test_add`, `build.zig`):

- **The seed is said first**, by the build and not by the program
  (`seed_say`): it is in the log of a job that is cancelled. The fuzzers'
  smoke run names each fuzzer before it starts.
- **A panic stops**, by this file's handler, and says the test, its seed
  and the command that runs it again. It is given 60 s and not five: a
  test program holds nothing anybody waits for.
- **A test has a time limit**, five minutes (ten for one that builds a
  project), kept by the same signal as the panic's bound. Past it the program says the same line and where it
  was. It holds for a loop that never comes back and for a wait nothing
  answers. The fuzzers have it too, except one asked for its own number
  of events.
- **A simulation has a limit in ticks** (`ticks_max_default`,
  `src/sim_io.zig`), which ends a wait at the same tick on every machine
  and says what still waits, as TigerBeetle's VOPR does. The time limit
  is for the loop that never counts one.
- **A failed test's mark is cleared**, so that its failure is what is
  read.

TigerBeetle's test programs have Zig's runner, and its CI runs them on
arm64 too. Its VOPR is a program of its own: it prints its seed as it
starts, and counts its ticks.

## When Zig is upgraded

To a version whose `remember_state` keeps the CFA:

- `Stack` in `panic.zig` may go, and Zig's trace be used behind the
  bound. Compare the two first: Zig's still stops being its unwinder and
  follows frame pointers where a register rule is one it does not know.
- **The bound stays.** So do `faults_install`, which arms it, and the
  tests.
- `src/test_runner.zig` is a copy of the runner of the version it was
  taken from: take the new one, and put back what is marked "(ours)".
- `timeout-minutes` of `test-arm64` stays.
