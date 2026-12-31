# When a page is slow

`kissly benchmark` runs a program of yours against your application and
says, for each action, how long the server took. Given an earlier commit,
it runs both and says which actions got slower.

## The program

Write what a person does, as a program that sends HTTP. It is given two
names in its environment: `ADDRESS` (`127.0.0.1:<port>`) and `DATABASE`,
the path of the rows it runs on. Sign in as a person does: ask for the
code, read it from `DATABASE`, send it.

```ts
const at = "http://" + process.env.ADDRESS;
await fetch(at + "/login/request", { method: "POST", body: ... });
```

Send each action you care about 1,000 times or more: under that, nothing
is said of it. Send one request after the other, on one connection: a
request's time holds its wait behind the others your program sent beside
it. So `half under` is of an action's requests that were alone with the
server, and it is judged only when 1,000 were; `99 of 100 under` is of
all of them. The three rates below are found with many connections
whatever your program does.

A program is not the page's script. An action whose render writes
`page.sig`, `page.run`, a placement or a removal answers the script
alone, so its requests from a program fail (`failed: ... (items_undeliverable)`)
and are in no time. To time it, let it write its markup alone when
`ctx.call` is null ([after a write](after-a-write.md)).

## One version

```
kissly benchmark --against=none --rows=none --rounds=3 -- npx tsx benchmarks/afternoon.ts
```

```
list_orders   half under 0.18 ms    99 of 100 under 0.57 ms    queries 0.08 ms
```

Half of the requests took under the first time, 99 of 100 under the
second, and `queries` is the part of the first that was SQL. The time is
the server's own, from taking the request up to writing its answer: the
network and your program are not in it.

`--rows=<backup>` runs on a copy of a backup (`kissly backup`) in place
of empty tables. Your database is never written, and the copy is deleted
after. The copy is a trial: no cron and no worker runs, so no card is
charged and no mail is sent, and the last lines say how many were not
run. A line `failed:` counts the requests the server gave up on, and
`reached no action:` those whose path is no route's. They are in no time
of the table, so read them first.

When requests were with the server side by side, a line `all together`
says what a request cost the server whichever action it was, and that no
action is named. The copies are made in `TMPDIR`, or `/tmp`.

## Against an earlier commit

```
kissly benchmark --against=3f228b72 --rows=shop.backup --rounds=5 --slower=10% -- npx tsx benchmarks/afternoon.ts
```

The application as it was at that commit is built beside yours, once, and
each round runs your program on both. Each action then gets one word:

- `SLOWER` or `faster`: every round of one version was beyond every round
  of the other, by more than the rounds of one version differ. An action
  that is slower is then timed again, its own requests sent by
  themselves, and named `SLOWER` only when it is slower there too: an
  action nobody changed is answered slower after a slow one. Else its
  row says `slower among the others`.
- `the same`: the half is within what this machine varies by, and
  neither 99 of 100 nor what one request took with all counted was
  slower in every round. The slow end moves much between rounds of one
  version, so read both figures on the row.
- `cannot say`, with its reason and its times: too few requests, or too
  few alone with the server; the two versions were not sent the same
  requests, or did not answer the same (each status as often, in pages
  of the same size); requests failed; its rounds were too far apart, or
  the difference too little for the rounds there were; half of its
  requests are no slower, and its slow end or a few requests are (with
  four rounds or more). More rounds say more: one says nothing, three say only
  what is near twice as slow, seven say a tenth.

When one action was not sent the same in both versions, no action is
judged: a server asked for less answers the rest in another time. An
action the earlier commit answered and yours never has a line that says
so. After the first run it says about how long the rest takes.

Your folder is built once, at the start, beside the files `kissly dev`
serves: dev goes on serving, and a file saved while the benchmark runs
is in no time.

Under a `SLOWER` action is the time its queries took in both. That is
where to look first: a query that reads a whole table. `audit.txt`, when
`kissly check` has written it, says how each query finds its rows.

With `--slower=10%` the command ends with 1 when an action is `SLOWER` by
more than that, so a script can refuse the change. It ends with 0 only
when every action with 1,000 requests was judged and none is slower than
that. It ends with 2 when it was refused, or when such an action was not
judged, or its rounds were further apart than the share you gave: the
last line names it, as it may be the slower one.

## The most it serves

After the table come three lines: the most requests a second this machine
served when your program's requests were played back as fast as the
server answered.

```
The most this machine served, your program's requests played back by Kissly:
reads     14,800 a second
writes    3,950 a second
the mix   6,100 a second
```

`reads` are your program's GETs, played over and over for a second.
`writes` are its other requests and `the mix` is all of them, each played
once on a fresh copy of the rows. A visitor's requests go in their order,
visitors side by side. A figure is given only when the server answered as
it answered your program: each action with the same statuses, as often,
in pages of the same size.

`at least` means the server may do more, and the line says why: Kissly's
sender or this machine was the slow part, your program had no more
visitors to play side by side, or more connections changed the answers
(one visitor needs what another made: put it in `--rows`). When only some
rounds were `at least`, the figure is of the others, and says of how many.

`cannot say` gives no figure, and its reason. A write is played once, so
writes and the mix need 1,000 of them and enough to last a second: the
line says how many times more to send. Or the answers were not your
program's, with the first action that differed. A value the server made
and your program sent back is played right when it came from `random` (a
sign-in code, an id), not when it came from the clock.

Against an earlier commit each line gets its word, and `--slower` holds
the three too. Your program then runs once more for each version, before
the first round and not counted. They are this machine's figures: your
server has its own.

Run it on a quiet machine. A busy one makes the answer `cannot say`. A
wrong `SLOWER` takes every round of one version disturbed and none of the
other, and the versions run in turn: rare, and no rule makes it never. It
warns before the first round when other programs use the processors, and
names them; a line `disturbed:` at the end names the rounds that others
disturbed. A warning changes no exit code.
