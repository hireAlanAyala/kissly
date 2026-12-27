# Plan: a worker's places, and work whose answer was lost

One slow service must not stop the others, and an application must not
have to guess what became of work it asked for. Not built. Both came from
the booking application (`mvp-2.md`). Designed on 2026-12-27; TigerBeetle's
reader and the architecture chat were given the same brief, without the
design's answer.

## Places: decided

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
- **No worker runs in more than (processes - 1) / 2 at once**, at least
  one, and the processes are 5 by default. The design had kept one
  process free; both advisers showed that a second slow service takes it.
  Two slow services leave one of 5 free. Three still fill them all: a
  stated limit, and `--workers` is the operator's.
- **A cron may ask for two kinds**, and is refused when either is full.
  TigerBeetle's reader would have the build refuse it. Not now: one
  decision may need both, and a refusal can be added later. The guide
  says one cron for each kind of owed work.

What to measure: `compare` unchanged; a tick with every place full; the
memory of a fifth process; runs a second with one busy worker, which goes
from 4 processes to 2 and may not be accepted.

## Lost work: being measured

An order and the asking for its payment are in two files, the database
and the server's log. A power cut can keep the first and lose the second.
The application then guesses from a row's age.

- **No retries**, and no delay on a worker: refused again by all three.
  What to ask again, how often and with which question is business.
- **Proposed by both advisers: each asked-for worker is a row in the
  database**, written with the action that asks and removed with the
  action that ends it. After any crash each gets its answer or its failure
  action, and the guess is gone. It never says that the payment did not
  happen, only that no answer came. Reverses the ruling of 2026-12-04
  (`../internal/decision-wal-dispatch-crash.md`), whose reasons were the
  cost and that a table can be edited; a log is as easily deleted. The
  answer has to be stored too, or a crash of the process loses one that
  is kept today. Only actions that ask for a worker pay for it.
- If it is refused for its cost: a step in the tests, `<worker> <id> is
  lost`, and the pattern whole in the guide.
- Either way: a worker's code run twice for one request, what it sends
  compared, which finds a key made anew at each try (fault 42).
- In the guide now or later: the failure action may itself ask for a
  worker that looks up what happened. No cron and no guess.
