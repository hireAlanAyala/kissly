# Plan: a worker's places, and work whose answer was lost

One slow service must not stop the others, and an application must not
have to guess what became of work it asked for. The places are built
(2026-12-27); lost work is not. Both came from
the booking application (`mvp-2.md`). Designed on 2026-12-27; TigerBeetle's
reader and the architecture chat were given the same brief, without the
design's answer.

## Places: built

The owner, 2026-12-27: as recommended.

- **Each worker has 16 places of its own**, counted at build. An action
  that asks for one more than its worker has is refused whole, as today,
  and the log line names the worker. Nothing is written in the
  application. All three agreed.
- **A place belongs to the worker first asked for.** The action it names
  may ask for one more worker, of any kind, which stays in that place. So
  such an action is never refused for room, as today. The architecture
  chat objects that this goes round the second worker's count; counting
  it there has no bound, since it could not be refused. The guide says
  what it costs: a chain shares its first worker's fate, and slow work
  that follows belongs in a row that a cron reads.
- **A worker uses the processes no other needs, and leaves some free.**
  Its first run takes any free one; its second leaves one free, and each
  after that two. The processes are 6 by default, so one busy worker runs
  in 4, as before. The design had kept one process free, and both advisers
  showed that a second slow service takes it; a cap of (processes - 1) / 2
  was built next, and halved what one busy worker does, which the owner
  did not accept. Two silent services cannot hold every process, three
  can: a stated limit.
- **A cron may ask for two kinds**, and is refused when either is full.
  TigerBeetle's reader would have the build refuse it. Not now: one
  decision may need both, and a refusal can be added later. The guide
  says one cron for each kind of owed work.

Built on 2026-12-27 (`../internal/decision-worker-architecture.md`, "One
worker does not stop the others"). Measured on a rented machine with
four cores and nothing else on it, before against now in turn (4 processes
before, 6 now); each figure is a median and each change the median
pair's, with the least and the most:

| | Before | Now | Change |
|---|---|---|---|
| One busy worker, a service of 10 ms: runs a second | 340.5 | 339.3 | -0.4% (-1.3 to +0.7) |
| Two such workers together | 348.6 | 348.9 | 0.0% (-1.1 to +1.0) |
| One busy worker, runs of 200 ms | 20.0 | 20.0 | 0.0% (-0.3 to 0.0) |
| Two such workers together | 19.9 | 20.2 | +1.5% (+0.7 to +2.8) |
| Page reads a second, no worker busy | 43,594 (42,310 to 44,745) | 44,448 (43,217 to 45,771) | +2.3% |
| Transfers a second, no worker busy | 17,180 (16,808 to 17,454) | 17,756 (17,404 to 17,887) | +3.5% |
| Page reads while one worker's service is silent | 8,782 (8,409 to 8,857) | 41,019 (39,154 to 42,441) | 4.7 times |
| Transfers while one worker's service is silent | 3,231 (3,219 to 3,369) | 15,883 (15,594 to 16,095) | 4.9 times |

- **Two busy workers now share equally**: 174 runs each, where one had 151
  and the other 199.
- **The last two lines are not the rule**: a worker process looked for work
  without a pause while its run waited, a core for each
  (`../internal/concurrency-findings.md`, 2026-12-28).
- **A process**: 55 to 60 MB idle, 80 to 85 MB at work. The dispatches kept
  in the server's memory: 270 KB a worker, 270 KB in all before; so 0.27 MB
  with one worker, 1.35 with five, 69 with the 256 a project may have.

## Lost work: decided, 2026-12-27

An order and the asking for its payment are in two files, the database
and the server's log. A power cut can keep the first and lose the second.
The application then guesses from a row's age.

**Each asked-for worker is a row in the database until it ends, in place
of the marker.** The row is written with the action that asks and deleted
with the action that ends it. This reverses the ruling of 2026-12-04
(`../internal/decision-wal-dispatch-crash.md`); its reasons were the cost
and that a table can be edited, and a log is as easily deleted. Decided by
Claude with both advisers, on the owner's word to do so.

Measured on a rented machine, whole worker cycles a second against main:
rows beside the marker -12% (200 bytes of data) and -23% (4,096); rows in
place of it 0% and -18%; the answer stored as well, -24% and -30%. Plain
reads and writes do not change. Accepted if 200 bytes stays in the noise
when the real design is measured.

- **No retries**, and no delay on a worker. What to ask again, how often
  and with which question is business.
- **The row**: a number, the token of the asking action (128 random bits)
  and the index among its asks, the worker, its failure action, whose
  place it counts against, the time, and the data whole.
- **The answer is in memory until its action commits**, and is written to
  the row only when that action does not. The log goes
  (`one-durable-thing.md`), so a process killed in that moment ends the
  worker with "no answer". The architecture chat, asked again, agrees.
- **The disk has the asking commit before its worker starts.** Today
  neither SQLite's setting nor the log promises that, so a power cut can
  take the order after the card was charged and leave no trace. Many asks
  share one sync, off the server's loop; a page does not wait for it. A
  sync that fails stops the server. It is the framework's and not a
  setting. To be measured: the delay before a worker starts, and the
  slowest 1% of plain writes.

What TigerBeetle's reader found in the first design, each to be a rule, a
test, and a fault planted in the recovery fuzzer:

1. A copy of the database for testing would run the original's failure
   actions with real keys. A start can clear the rows, and the advice in
   `build-dev-deploy.md` changes.
2. After a power cut a named action runs again and asks again: closed by
   the sync. After an older backup it can still happen; the guide says so.
3. Up to four asks share a token: match token and index, everywhere.
4. A run that named nothing has its row deleted at once. (Since 2027-01-01
   it has failed: its row is its failure action's to end.)
5. An answer is matched against every row, not only those with a place.
6. A full disk is not the application's fault: the ending action is tried
   again when there is room. Built 2026-12-27, in memory
   (`decision-database.md`, "A server that takes no saves"): what is left
   is a server that is stopped before there is room.
7. A worker renamed by a deploy: its row has the failure action's name,
   and that runs. Today it is left for good.
8. A row deleted by hand while its worker runs is a cancelled ask: it is
   dropped, not held for ever.
9. A row added by hand with the next number: the number is read again.
10. (Was: an ask in the log without a row. There is no log to disagree.)

Either way in `check`: a worker's code run twice for one request, what it
sends compared, which finds a key made anew at each try (fault 42). In the
guide: the failure action may itself ask for a worker that looks up what
happened. No cron and no guess.

### What a power cut does to the example shop today

Made to happen on 2026-12-31, on the real server: the server was killed, and
its log cut to where it stood some moments before, as when the machine loses
the log's end and keeps the database. Nobody has seen either on a real site.

1. **An order without its charge.** The order is `charging` and no worker is
   left. Nobody could cancel, complete or retry it. The shop has a cron for it
   now (`mark_lost_charges.ts`): after an hour the order is `unknown`, and a
   person's retry sends the same key. A test can stand there, as rows kept in a
   file have no worker (`tests/charge_lost.test`).
2. **Two charges for one order.** The shop refuses it now (below):
   - A charge is declined. The order is `declined`.
   - The customer tries again: `charging`, with a new key. The card is charged.
   - Before that answer is saved, the power goes. The database has both
     saves. The log has how the first run ended, and nothing after it.
   - The start sends the first ending again. `payment_declined` finds the
     order `charging`, as it was the first time, and writes `declined`.
   - The next retry makes another key, and the card is charged again.

   The guard looked at the order's state and not at which attempt was ending.
   The worker now gives `payment_declined` the attempt's key, and the action
   ignores a decline of another attempt than the order's. The order stays
   `charging`, is `unknown` an hour later as in 1, and a retry sends the same
   key (`tests/late_decline.test`). The other two endings need no such guard:
   an order that was paid has no later attempt, and one left `unknown` keeps
   its key. The rows end it for every application: the retry's save and the
   end of the first run are then in one place.

The shop's two other workers can be lost in the same way: an email stays
`sending`, an image `processing`. The page then says something untrue, and
nobody is stopped: another image can be given, and an order has no way to
send its email again in any case. They have no cron.

## Order of building

After `server.zig`'s split, and backup and restore (both done). Each
a commit or a few, and each measured:
places per worker; the table beside the marker, held equal to the log's
index by the start and the fuzzer; the switch; the marker and its recovery
deleted; the sync; the guide.

## Seen, not traced

On a server with nothing else to do one whole worker cycle takes 10 ms,
the request that begins it 0.16 ms. The tick, it seems.
