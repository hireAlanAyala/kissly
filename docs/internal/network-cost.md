# Most of the server's processor goes to Linux's network work, and that is normal

Measured 2026-12-31. At full load on a small page, 58% of the processor that
the server runs on is spent by Linux on the network, and 37% on our code.
This is no fault of ours, and nothing is wrong with a profile that shows it.

## Why it is normal

A small page is cheap to make: about 17 µs of our code. To take a request
from the network card and send the answer costs Linux 27 µs, whatever
program answers. The less work a page is, the larger Linux's share. Any
server that sends small pages fast has the same: the cost is the packet's,
not the server's.

It was checked against a bare program of 300 lines that parses nothing and
sends the same number of fixed bytes. Held to the shop's rate, it took the
same 2.5 interrupts a page, and 17 to 24 µs of Linux. So neither our loop
nor its design causes the cost.

Other servers pay the same. Measured the same day on the same kind of
machine, one Node process, 64 connections kept open, the load from another
machine, three rounds each:

| Server | Page | Own code, µs a page | Linux, µs a page | Linux's share | Interrupts a page |
|---|---|---|---|---|---|
| Plain Node | fixed, 3.6 KB | 12 to 16 | 28 to 31 | 66 to 71% | 2.5 to 2.6 |
| Fastify 5 | one query, 3.2 KB | 38 to 39 | 34 to 37 | 46 to 48% | 2.8 to 2.9 |
| Express 5 | one query, 3.2 KB | 100 to 101 | 42 to 45 | 30 to 31% | 2.8 to 2.9 |
| Kissly's server | one query, 3.6 KB | 17 | 27 | 58% | 2.5 |

Linux's share is smaller only where the server's own code costs more. The
table compares Linux's cost and nothing else: Kissly's handlers run on the
second processor and are not in its line, and its line is from another
machine of the same plan.

Two things make it larger than it must be:

- **A rented machine is a virtual one.** An interrupt there costs several
  times what it does on real hardware.
- **Requests arrive one at a time,** and nearly every packet has an interrupt
  of its own. The bare program at its own limit gets them in bunches, and
  then needs only 12 µs of Linux a page.

The share is of this page (3.6 KB, one query). A page with more queries or
more HTML spends more in our code and in the handlers, and Linux's share
falls.

## Where a page's time goes

The example shop's first page, on a rented virtual machine with two
processors and Linux 6.8, 64 connections kept open, the load from another
machine beside it. The server's thread has one processor and Node the other;
both are full. A page has 46.6 µs of each.

| On the server's processor | µs a page | Share |
|---|---|---|
| Linux: interrupts, packets, the send call, entering the ring | 27.0 | 58% |
| Our code: HTTP, routing, the CALL, checksums, SQLite, copies, looking for Node's answer | 17.0 | 37% |
| Other work on that processor | 2.6 | 5% |

This is with the held read (#235, not merged on that day), at about 21,500
pages a second. Without it the shop serves about 17,900 on the same kind of
machine.

## What lowers it

Requests and answers that travel in groups: one interrupt, and one trip into
Linux, then serve several.

**Answers that are ready together leave together** (built,
`decision-answers-together.md`): an answer's send is queued on the ring and
the answers one look found are given to Linux in one entry. Pages went from
about 21,500 to about 26,300 a second (+22%), saves from 14,200 to 15,900,
and interrupts from 56,400 to 39,800 a second. One connection alone is the
same.

**8 requests in flight in place of 4** (built, on top of it,
`decision-runtime-topology.md`): about 28,200 pages (+7%), saves the same.
16 adds little more (2% among nine pages to a save), and with every
connection busy a save then waits 15 ms, not 2: not taken.

After these the limit moves towards Node.

## How to read a profile

- Linux's share of half or more on small pages is expected. It is no reason
  to look for a fault in our loop.
- What would be a fault: many more than 2.5 interrupts a page, a send call
  for each page (answers leave through the ring, with no call of their
  own), or a share like this on a page that is slow by itself.
- Compare with a bare program at the **same rate**. At its own limit it is
  sent requests in bunches, and looks far cheaper than it is.

Not measured: real hardware, and new visitors, each of whom needs a new
https connection.
