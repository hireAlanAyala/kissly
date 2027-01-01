# Decision: `kissly benchmark`, a developer's benchmark of their own application

The design and the owner's rulings are `DESIGN-3.md` and `RULINGS.md`
(the designs' folder, `user-benchmark/`). This page says what was built of it,
what was decided while building, and why.

**A benchmark is a program of the developer's, in the language they write already**
(owner, 2026-12-28). The first design had a file format of ours for it; that was turned
down. Kissly runs the program against an earlier version of the application and this one,
in turn on the same machine, and compares.

## What is built

All five steps of the design: one version's table by action
(`--against=none`), an earlier commit beside it with rounds, verdicts
and exits, and the three rates (the program's requests kept by a
forwarder and played back: reads, writes, the mix).

| File | What it holds |
|---|---|
| `src/benchmark_command.zig` | The arguments, the earlier commit (read, exported, its build's first error), the rounds in turn, what is said |
| `src/benchmark_round.zig` | One round of one version: the copy as a trial, the server, the program, the server's line file, the copy deleted |
| `src/benchmark_requests.zig` | The server's line file read into a round: by action, the time half and 99 of 100 stayed under, the queries' share, the statuses |
| `src/benchmark_verdict.zig` | The verdict of an action over the rounds, its words, how the command ends |
| `src/benchmark_forward.zig` | The forwarder between the program and the round's server: every request kept, with its visitor, and given its reference |
| `src/benchmark_sender.zig` | The sender: the kept requests played to a server over a number of connections, as fast as it answers |
| `src/benchmark_counts.zig` | The server's count of its answers by action and status, read, and two counts held against each other |
| `src/benchmark_played.zig` | A round's passes: reads, writes, the mix; the rise of the connections; what makes a figure `at least` |
| `src/benchmark_rates.zig` | A rate's figure, its verdict over the rounds, its words |
| `src/dte/reference_given.zig` | The header that gives a request its reference and its new visitor, and how a server reads it |

## A request's time is the server's own

The time of a request is from its slot being taken to its answer being
written, read by the server's tracer (`trace.zig`: `request_start`,
`request_queries_start`, `request_queries_stop`, `request_stop`). The
wait for a slot, the network and the program are not in it, so a slow
program does not make an action slow. Two kinds are not timed: an action
with a native Zig handler, and a stream's re-render.

The server writes one line for each request it answered, to a file the
benchmark names over the admin socket (`requests_trace`, `dte/admin.zig`).
Only a development server takes that command (`main.zig`,
`requests_trace_start`). It is not `--trace`: the Chrome trace costs a
clock read for each stage and a far larger file.

**What a site pays.** Each of the four calls begins with one question,
whether a line file is open, and returns. No clock is read and nothing is
written when none is. On a request's path that is one branch at the
start, one at the answer, and two around each set of queries.

## A request that failed is counted, not timed

A request the server gave up on has no time. Its action and cause are
counted from the server's log, and the table's last lines say them
(`failed: 201 create_order (no_room) in a round, in no time above`). When
requests failed in a round of either version, no action is judged: they
are in no time, and others may have waited behind them.

A request that reached no action (a path that is no route's, an id that
is none) is in no line and no count of the server's. The forwarder saw
it: what it passed on, less what an action answered and what failed, is
said (`reached no action: 30 requests in a round`), and a program whose
every request is one is told so.

Found with the example, and fixed in the server: a trial ended the
dispatches it does not run once a tick, so each held one of the 16
places for up to 10 ms, and a trial took at most 16 actions that ask for
a worker in 10 ms (1,600 a second, evenly spaced). Four visitors ordering
were refused 31 times in 1,200 (`no_room`). The dispatches are now ended
at every poll (`server_workers.zig`, `not_run_end`): none refused, with 4
and with 20 visitors. A site is untouched but for one question a poll,
the pending list has the same bound, and the log has the same entries.

## The forwarder

`ADDRESS` names a forwarder in the benchmark's own process, not the
server (`benchmark_forward.zig`). Each connection of the program is one
connection to the server. On the way in, each request is read as far as
its head and its body's length, and kept: its bytes, which visitor sent
it (the identity cookie, verified with the published key; a request with
none is a new visitor), and its place in the order of arrival. Its head
gets one line more, the reference and the visitor the server is to use.
The way back is not read: an answer in chunks and a live page's stream
pass as bytes.

It does not change the table's times: those are the server's own, from
taking a request up to writing its answer, and the forwarder is in
neither. What it costs is a thread while the program runs, counted as the
benchmark's own when a round is judged disturbed. Measured on the
example (20 visitors, 12,060 requests a round, five rounds a run, the
forwarder taken out and put back in turn, 2026-12-30, on a computer
where other work ran and the rounds of one run were 7% to 55% apart):

| half under, ms | without (two runs) | with (three runs) |
|---|---|---|
| `create_order` | 0.18, 0.18 | 0.19, 0.20, 0.20 |
| `list_orders` | 0.28, 0.33 | 0.32, 0.32, 0.33 |
| `get_product` | 0.05, 0.05 | 0.05, 0.06, 0.06 |
| `verify_login_code` | 0.09, 0.09 | 0.08, 0.09, 0.14 |

No difference beyond what the runs of one kind differ by. (A fourth run
with it, in a busier minute, had every action a third higher.) The
program itself is slower through it: 4,200 to 5,300 requests a second
against 5,900 to 7,300, with a CLI built for debugging. Not measured on a
quiet machine: open.

A request whose end cannot be told (a body in chunks, two lengths) is one
the server refuses: it is passed on, and the round gives no rate. Over
1,000,000 requests or 256 MiB in a round the requests still pass and the
table is still given, without rates.

The forwarder is not fuzzed by the continuous fuzzer: its reading of
requests is a pure function of bytes (`Upstream.pump`), and a seeded unit
test gives it 200 rounds of random requests, split, joined and one behind
another, and compares what the server would get byte for byte.

## The counts of the answers

The server counts every answer it writes by action and status: how many,
and their bytes together (`Tracer.answer_count`). The admin command
`answers_counted <file>` writes the table to a new file and clears it; a
development server alone takes it. After each pass the benchmark holds
the count against what the server counted while the program ran
(`benchmark_counts.zig`, `differ`): a rate is given only when every
action was answered with each status as often.

**Bytes** (ruling 4: `ok` with an empty list is not `ok` with 500 rows).
The same request on the same rows gives the same page but for what the
page shows of the clock. So two counts are the same when an action's
bytes of one status are within one part in a hundred. Reads are played
on the rows as the program left them, where a list read before the
program's writes is longer: their bytes are not held against the
round's, but one pass against the next, and one version against the
other.

**What a site pays.** The design counted on two counts a request already
made (by action, by status) being replaced by one. Those two were made on
the path of a native Zig handler alone. So: a native handler's request
makes one add where it made two, and a sidecar's request makes one add it
did not make before (an index from two small numbers, two additions to
one place of a table of 16 bytes). The metric lines
`requests_by_operation` and `requests_by_status` are no longer written.
Measured with `scripts -- compare` against the commit before (the shop's
native requests, five pairs, on a machine other programs also used):
medians 115,707 requests a second before and 117,463 after, a ratio of
1.015, where the commit against itself gave 0.987. No loss is seen; the
sidecar's path was not measured apart.

## The door

A played write must draw what it drew before: the code of a sign-in, an
id from `random`. Both follow from the request's reference, so the
forwarder and the sender give each request its reference and its new
visitor's id in a header, `Benchmark-Reference` (`dte/reference_given.zig`).

With the door open, whoever sends a request chooses its random values.
So a server takes the header only when it was started with
`--development`, its key is the published development key (with which
anyone signs a cookie as anyone already; a site refuses to start with
it), and it was told to over the admin socket since it started
(`references_given`). No flag, no variable and nothing in the database
turns it on. The three are checked when it is told (`references_give`)
and asserted where each value is taken (`reference_given_read`). A server
that was not told never looks for the header.

Tests: the simulation (`sim_sidecar_references.zig`: a site's server, a
server with a key of its own and a development server with its own key
cannot be told and take nothing; with the published key the given
reference draws the same seed and visitor) and the real binary
(`integration_tests.zig`: a site and a trial with the site's own key
refuse the command and draw two visitors for the same header sent twice;
the published key's server draws the given one both times).

What a site pays: one branch where a reference is drawn, and one where a
new visitor is.

## The sender, and what a pass is

The sender (`benchmark_sender.zig`, from the shop's load generator, which
is TigerBeetle's) plays requests closed-loop: a connection waits for its
answer and for nothing else.

- **Reads** are the round's GETs (and HEADs), with the cookies they had,
  on the round's own server. Once at one connection, to see that the
  answers are the program's; then in whole passes for a second, each
  request given a fresh reference.
- **Writes** are the other requests, **the mix** all of them: each once,
  on a fresh copy and a fresh server, warmed for half a second with the
  reads. A visitor's requests go in their order, one at a time; visitors
  go side by side, the request that arrived first going first. The
  sender keeps a cookie for each visitor, as a browser does, and sends
  what this server set.

**The rise** (`benchmark_played.zig`, `Rise`), once for a version, in its
first round: 1, 2, 4 and on, to 128 or the number of visitors. It ends
when two levels in a row gain nothing on the best (ruling 6). A gain is
over 3% and over what two passes at one connection were apart, which is
why the first level is played twice. Later rounds play at the level
found. When a later round's answers are wrong at that level (who comes
first is not the same twice), the version is played at one connection
from then on, as `at least`.

**Two versions, two levels.** Each version finds its own level (ruling
2), and the same code may find two: where a level gains about what a gain
is, one rise takes it and the next does not. Held each at its own, the
same code would differ by that gain in every round and be `SLOWER` than
itself. Five runs of one version on one machine gave writes from 2,644
to 3,905 a second, most of it the level. So, with an earlier commit:

- each version first runs once, not counted, and finds its levels there
  (in a counted round the version that went first would be played at its
  own level alone);
- in every counted round each version is played at its own level and at
  the other's, and its figure is the better of the two (`across`). The
  same code then draws from the same two levels, and a version that
  peaks elsewhere still has its own.

This costs a run of the program for each version, and a pass more for
each kind whose levels differ.

**`at least`**: the sender's thread used over 80% of a processor; the
machine has under three processors, or had less than one idle during the
pass; the rise ended at its last level with that level a gain; or the
level above gave wrong answers or a pass under a second.

**The length of a pass.** One second, the design's guess, stays. It was
measured (the example, 20 visitors, 24,060 requests, five runs of one
round at each length, 2026-12-30) and the measurement could not tell the
lengths apart on the computer at hand, where other work ran:

| a pass of | reads, five runs | writes, the runs that gave a rate |
|---|---|---|
| 0.25 s | 5,529 to 5,780 | 3,122 to 3,874 |
| 1 s | 5,327 to 5,828, and one of 3,085 | 2,644 to 3,905 |
| 2 s | 5,478 to 5,736 | 2,699 to 2,929 |

Reads are as close at a quarter second as at two. Writes are a fifth
apart at every length: a write's pass is as long as the program made it,
so the length only decides which programs are too short, and what moved
the figure was the level each run found (above). On a quiet machine:
open.

## The verdict of a rate

The table's (`verdict.judge`), on the time one request took, a second
over the rate, with the requests of a pass as its count. `--slower` is
therefore held against how much longer a request took: a rate that fell
from 10,000 to 9,000 is 11% slower.

Departures from the design, each the smaller claim:

- Two `at least` figures are never compared, as designed. One is, where
  the verdict cannot lean on it: at least 21,400 against 3,000 before is
  `faster`, and 3,000 against at least 21,400 before is `SLOWER`. The
  design's example line `the same ... at least` is not said: the same as
  a figure that may be anything above it is not known.
- Two versions are compared only when the passes were answered the same,
  by action, status and bytes (rulings 3 and 4).
- A program whose visitors are the limit is `at least` with `the program
  had no more visitors`; the design's `still rising` is said of the
  server's 128 alone, as one visitor cannot rise.

## The verdict

By action, on the time half of its requests stayed under, the middle of
the rounds. The rounds of the two versions are run in turn, and which
goes first alternates, so a machine that is busy for a while slows both.

- `SLOWER` or `faster`: every round of one version is beyond every round
  of the other, and the nearest two are further apart than the rounds of
  one version, times a factor that falls with the rounds (12 for three,
  5, 3, 2, and 1 from seven; `separation_min`, with the draws that chose
  them). Three rounds also ask for 80%. One and two rounds never say it.
- `the same`: the difference is under how far the version's own rounds
  are apart, or under 3%.
- `cannot say` otherwise, with the reason: under 1,000 requests, absent
  in one version, the answers or their statuses or their bytes differ,
  the rounds over a fifth apart, too close for the rounds there were,
  and the reasons of the next section.

A version far slower is said on a busy machine too: the separation is
asked before the rounds' spread is refused. A rate is never shown beside
answers that differ.

Exits: 1 when an action or a rate is `SLOWER` by more than `--slower`; 2
when the command was refused, when an action was not judged, or when
`--slower` is under what the machine varied by for an action; otherwise
0. `--against=none` gives no verdict and ends with 0.

## What a verdict that names an action rests on

After the first attack (`MEND-1.md`; F numbers are its). The table said
`SLOWER` of actions nobody touched, and `faster` of worse ones.

**Time that is the action's own (F9, F5).** A request's time is from its
slot taken to its answer written. A project's handlers run in one
process, one request at a time, so with four connections that time holds
the wait behind three other requests: a slower `work` made `list_items`
`SLOWER`. The lines the server writes already say when each request
began and how long it took, so the reader knows which requests had the
server to themselves (`benchmark_requests.zig`, `alone_collect`). An
action's times are of those when a round had 1,000 of them; with fewer
it is not judged (`N of its requests in a round were alone with the
server`), and the version is judged as a whole: what a request cost the
server (the time it had any request, over the requests), which counts no
wait twice and names no action (`all together`). Nothing changed in the
server. Considered and not taken: the handler's own time from the
sidecar (a CALL waits in the same line, and a tick is too coarse), and
taking the wait out by arithmetic (the wait behind a request that failed
or reached no action is not in the lines).

**The same requests, for the round (F3, F3b, ruling 3).** One action
sent 0 times against 1,000 made the round five times slower to send, and
a server asked seldom answered the others slower: two untouched actions
were `SLOWER`. When any action's requests, or those that reached none,
are not as many in a round of both versions, no action is judged, and
each row says which action differed. An action only the earlier version
answered has a row.

**The same answers, by bytes (F4, ruling 4).** `LIMIT 0` was `faster`.
The server counts each action's answers by status with their bytes
(`answers_counted`, read after the program's run); they are held to the
rates' rule, one part in a hundred. A page that grew is so `cannot say`,
not `SLOWER`: it is another answer.

**The slow end (F23).** One request in ten made thirty times slower was
`faster` by the half. The time 99 of 100 stay under is held to the same
rule as the half, in one direction: where it is `SLOWER` the action is
never `faster` or `the same`, and both versions' are always shown. It
does not make the row `SLOWER`: `--slower` is a share of the half.

**The exit (F25, F24, F13).** 0 only when every action was judged and
none is slower; else the last line names the ones not judged. An action
with under 1,000 requests is one of them: a program that signs in twenty
times ends with 2 against a commit, and 1 still says slower. A rate that
was not judged does not make it 2: writes and the mix are `at least`
whenever the program's visitors are the limit, on any machine, and the
exit would never be 0. How far the machine varies is said and held by
action (`--slower` under an action's own spread holds nothing of it);
of all requests in one heap the middle jumped between a slow action and
a fast one. One round gives no verdict.

**No cause that was not seen (F6).** Rounds far apart are said so; "this
machine is at work for others" is said only by the lines that measured
it (`disturbed:`).

**The rates' rise is not reached by F9.** A rate is requests answered a
second over whole passes, with visitors side by side on purpose, and
names no action: a wait behind another request is part of what it
measures. What reaches it is ruling 3 and 4, which it held already.

**A rate was never `SLOWER`.** Found by the end-to-end test of a planted
slowdown. Reads are played for a second, so a slower version answers
fewer whole passes, and the table's rule took the requests answered for
the requests given: "they did not do the same work". The rates give the
rule one count for both now; that both were sent the same is held by the
answers of a pass. And `at least 6,719 a second, was 6,719` was two
versions' figures that fell on one number: printed round by round in a
later run, the two versions' rates were apart in every round.

**A test that was lucky.** The rates' test of "a version against itself
is never slower" drew its seed at each run, and failed one run in
sixteen on a draw of four rounds (`faster`). The rule does not say
never (`separation_min`); the test now has one seed, as the table's.

## After the second attack

`MEND-2.md`; A numbers are its. The rule over all of it: a verdict says
only what was measured, and what could not be judged is said.

**An action is named only when it is slower by itself (A1).** With one
connection, as the guide tells, an action nobody touched was `SLOWER`
when it was always sent right after the changed one: the handlers'
process and the processor's caches are cold after a longer request, and
garbage one action leaves is collected in another's time. "Alone with
the server" does not make a time the action's own. So an action the
rounds call slower is timed again: its own requests of the last round,
sent by themselves on one connection, each with the reference it had,
to a server on a fresh copy, a round of each version in turn, as many
rounds as were counted, held to the same rule (`round.itself`,
`verdict.by_itself`). It stays `SLOWER` when half of them, or all of
them counted, are slower there too. Else the row is `cannot say: slower
among the others (...), not sent by itself (...)`. Which request was
which action's is told by their order (`requests.sequence`): the
forwarder kept them in the order they came and the server's lines say
when each was taken up. That holds only when no two were with the
server at once and each reached an action; the pass then checks that
only this action answered, as often, with the same statuses. Where the
order does not tell, or the action is answered otherwise without the
others (a page only a signed-in visitor gets), the row says it could
not be timed by itself and is `cannot say`: the claim is dropped, not
guessed. The cost is the slower action's requests again, twice a round,
and the last round's requests of both versions held to the end (the
forwarder's bound, 256 MiB each). Considered and not taken: naming only
the action with the most added time (two changed actions lose one, and
a victim alone is still named), and the reference in the server's line
(a new argument on every request of a site).

**The slow end is of every request, and the mean is held too (A2).** The
times of the requests alone left out exactly the slow ones: a request
of 27 ms is never alone when others come every 2 ms. `99 of 100 under`
is now of all of an action's requests, and beside it what one request
took with all counted (`sum_us`). Both are held to the rule beside the
half. They hold waits, so neither makes an action `SLOWER`; an action
is not `the same` or `faster` when either is `SLOWER` by the rule, or,
with four rounds or more, was slower in every round (one request in
200 at 26 ms moves only the mean). First built by the ruling's letter,
"a slow end that could not be judged is `cannot say`": on a quiet
machine of production's plan (2026-12-31) two equal versions then had
every row `cannot say`, as 99 of 100 of 1,100 requests moves by half
between rounds of one version. So what takes the word away is evidence
that the slow end got worse, not the lack of proof that it did not;
both versions' figures are on the row whatever the word. When the half is slower,
how much slower is the most of the three, so a version worse at both
ends is held to `--slower` by its worse one. `all together` is given
whenever a request was not alone.

**A rate of rounds that were not disturbed (A3).** One round `at least`
made the line `at least`. Rounds where both figures are exact are
judged by themselves and the line says of how many; rounds where only
this version's is exact may say `SLOWER`, the earlier one's `faster`.
Two `at least` are still not compared (ruling 1); the line gives the
reason, and a fall to under half under the same reason is worded as
something to look at.

**A build of its own (A5).** The benchmark built this folder into
`framework/`, the files a running `kissly dev` serves: dev's server went
on until its handlers' process next started, and then every page failed
with `build mismatch`. The run now builds into `framework/benchmark/<n>/`
(`build_lock.benchmark_take`), marked as its own and swept by the next
run when one was killed. So the version timed is fixed at the start: a
file saved while it runs is in no time, the message for it is gone, and
the header says when the folder or its commit changed meanwhile.
`Later:` names the commit read before the build (A4e).

**Reasons that are what was seen (A4).** No git, no repository and git
refusing the folder (its own words kept) are three messages, none of
them "no commit". A full disk is said as that, with the folder and what
is free, and no help names the backup as the fault. When the server
gives another answer than asked for, the answer is shown, and its log's
last lines are said to be perhaps of something else; the wait for the
counts is 30 seconds, not 5. Why two runs got no answer was not found.
A hangup ends the run as Ctrl-C does; a `TMPDIR` that cannot be written
and a kernel that refuses io_uring are refused before anything starts.

**The exit, again (A6).** An action with under 1,000 requests no longer
makes it 2 while another was judged: a program that signs in as the
guide tells could never end with 0. A `cannot say` row shows its times.

## A computer that is not quiet

Owner: "benchmark should warn if a computer isnt quiet"
(`benchmark_quiet.zig`). Before the first round it watches `/proc/stat`
for a second, with no process of its own started, and warns when others
use over an eighth of the processors (and over one), naming at most
three programs by the kernel's name, never their arguments. Over each
round the same measure is taken, less what the benchmark's own processes
used, and the rounds that were disturbed are named beside the results.
A battery in use, processors held under their speed and a virtual
machine's stolen time are said too. Thermal throttling is not said yet.

The limit comes from the busy side only: with others using 8 to 20 of
28 processors every verdict of a commit against itself was `cannot
say`. The machine was never quiet while this was built, so the use at
which verdicts begin to go is not measured. Open.

## The copies, and what is left behind

Every round runs on a copy of the rows, restored as a trial
(`restore --as=trial`): no cron and no worker runs, so nothing outside is
reached. The server's log must say it is a trial, or the round is refused
(`benchmark_trial_ran`). The servers are not given `SECRET_KEY`: a
development server uses the published key.

All of a run is in one folder under `TMPDIR` (or `/tmp`), named by the
process's id, deleted at the end and at Ctrl-C. A run that was killed
(`kill -9`) cannot delete it: the folder and its server stay until the
next `kissly benchmark`, which stops the server it recorded and deletes
the folder. Only a folder that holds the file the command wrote in it
when it made it is deleted: the attack's folder, a person's, named as
the command names its own with a date for the number, was deleted by its
name (F11).

`/tmp` is in memory on most Linux machines, and a container has no
volume there, so the benchmark could not run where no `TMPDIR` on a disk
was given (F17: the builders were all given one). The rule that data is
on a disk is for a site's data. The benchmark's own `create` and
`restore --as=trial` are let into such a place, by a variable in their
environment the benchmark sets (`data_folder.zig`, `thrown_away`);
`--as=site` is refused there whoever asks, and a network's file system
for all. Where the copies were in memory the writes' line says so.

The earlier commit is written out through a temporary index (not `git
archive`, which leaves out `export-ignore` files, and writes nothing for
a tree named from a subfolder: F20, F21) and built once, in the cache
folder (`benchmark/<commit>-...`), and kept for the next run. A build is
about 60 MB, so four are kept (`earlier_builds_max`): at each run the
ones used longest ago are deleted, and only folders the benchmark made,
in its own folder of the cache. Each build has a lock file beside it,
held by every run that uses it: one in use is neither built again nor
deleted, and a second run that wants the same commit waits for the
first (F15, F16).

Ctrl-C is `stopped` at any moment: once it is pressed no error is
written, as the terminal sends it to the compiler and to `node` too,
and their ends were said as refusals (F7, F10). The program runs in a
group of its own and is killed, with what it started, five seconds after
it was asked to end (F22).

## Words beyond the design

Reported to the owner, as the design's words were accepted and no other
was to be added without saying: the `failed:` line; `Later:
--against=<commit>` in the header; `cannot say: no action could be
compared. Exit 2.`; the reasons' wording; the error names
`argument_missing`, `folder_unmade`, `server_ended` and `command_failed`
beside the design's six.

With the rates: the header's name `Benchmark-Reference`; the admin
commands `answers_counted` and `references_given`; `(round N)` after a
reason that is one round's; the reasons `the program sent no GET`, `...
nothing but GETs`, `<action> is reached by GET and by another method`,
`the program opened a live page's stream, which is not played`, `N
requests failed when played`, `N writes in a round: too few, it takes
1,000`, `too much to keep`, `a request's end could not be told`; `the
program had no more visitors`, `with N, the pass was under 1.0 s`, `this
machine has under three processors`, `no processor of this machine was
idle`; `a figure that is at least is not held against another`; and
under the mix, `workers were not run, and their failure actions were`
(ruling 8).

After the first attack: the line `all together` and the two lines under
it; `reached no action: N requests in a round, in no time above`; `This
folder has changes that are not committed.`; `This machine varies by X to
Y, by action.`; `cannot say: <actions> were not judged. Exit 2.`; a
row's `99 of 100 ..., was ...` for every verdict; the reasons `<commit>
answered it N times a round, and this version never`, `the versions were
not given the same requests: ...`, `requests failed, and are in no time:
the others may have waited behind them`, `the answers differ: ... bytes`,
`N of its requests in a round were alone with the server: too few`, `one
round gives no verdict: it takes --rounds=3 or more`, `its slow end is
slower: ...`, and `its rounds are X apart: too far to say` in place of
the machine being at work for others; `the copy's data was in memory
(...)`; the refusals of an empty `--against` or `--rows`, of a folder
that was not there at the commit, of a backup with a migration a version
has not; `another kissly benchmark is building ...: waiting for it`;
`<file> was saved while the benchmark ran` (gone after the second
attack: the build is the run's own); `TMPDIR is not used, as its
path ...`; `the program did not end in the 5 seconds it was given: it is
killed, with what it started`.

After the second attack: `<action> is slower in your program: its
requests are timed by themselves` and `about N minutes more, by the
first run` (both on standard error); the reasons `slower among the
others (...), not sent by itself (...)`, `...; not timed by itself:
requests came at once, or reached no action`, `...: it is answered
otherwise there`, `a few of its requests are far slower: a request X ms,
was Y`, `half are not slower, and the rest were in every round: ...`; `too
little for N rounds to say` in place of `too close for N rounds`; the
second line of a `cannot say` row, its times; `It changed while the
benchmark ran: the times are of what it was at the start.`; on a rate's
line `(N of M rounds; in the others ...)`, and under it `both are at
least, as ...; this version's is N times lower: look at it` and
`<commit>'s was at least in N of M rounds, as ...`.
