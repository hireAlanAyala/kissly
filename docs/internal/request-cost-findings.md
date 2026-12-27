# What one request costs: findings of 2026-12-26

Measured on main at `bcbfb224` (the page and TypeScript figures) and on
main of the same day (prepared SQL), on the owner's machine, 64
connections, 4 slots, one request process, the database on a RAM disk.

**No requests a second are claimed here.** The machine was busy, so
instructions are firm and cycles are approximate. Speeds are in
`throughput-log.md`, one line per comparison on that machine.

What the numbers say, largest first:

- SQL is prepared again on every write from a sidecar, and two reads can
  push each other out: about half of an accepted order's instructions.
- The headers a browser sends cost 42% of the server's instructions for a
  small read.
- The frame checksum and the check for control characters grow with the
  page, and are most of what a large page costs.
- Signing prepares its key again each time: small, on every request.
- A list of 50 rows is limited by the TypeScript process, not the server.

Fixed since, both merged 2026-12-27: the prepared SQL (#139), and the
checksum, the headers, the control characters and the signing key (#141).
The figures here are from before them. What is left, in the TypeScript
process, is in `../plans/mvp-2.md`.

"i" is user instructions, "c" is user cycles, B is a byte. Work is what a
request costs above idle polling. "Audit" is a reading of the code and one
profile, made before anything was measured.

## Prepared SQL

The server keeps prepared reads in 32 places, one statement a place, the
place picked by a hash of the text. Two reads of one place push each other
out: of the example's 25 distinct reads, 14 share a place, and an action
with four queries has an 18% chance of colliding with itself. Writes from
a sidecar are not kept at all. Instructions a request, with a trial fix:

| | now | reads fixed | reads and writes fixed |
|---|---|---|---|
| refused order | 199,300 | 107,900 | 108,100 |
| accepted order (2 reads, 3 writes) | 631,000 | 557,000 | **314,600 (-50%)** |
| stock transfer (2 writes) | 248,000 | 247,900 | **151,900 (-39%)** |
| read | 74,300 | 74,200 | about 74,200 to 76,900 (noisy run) |

## Claims

| Claim | Audit | Measured | Verdict |
|---|---|---|---|
| 1. Frame checksum, one byte a step | 5 to 7 i/B, about 2 ns/B | server 5.75 i/B, sidecar 6.5 i/B, 8.0 c/B on each side, over CALL and answer | **Fix** |
| 1. Eight bytes a step cuts instructions 4 to 6 times | 4 to 6 times | instructions 5.75 to 3.9 (a third less), cycles 8.0 to 2.05 (4 times less) | True for time, not for instructions: judge this fix by cycles |
| 1. Nothing else in a page's size compares | the checksum only | the control character check: 17 i/B, 3.1 to 4.3 c/B. The largest in instructions, second in time | **Fix** too |
| 2. One HMAC for the seed, one for the cookie | 1 and 1 | exactly 1.000 and 1.000, for a read, a write, a write in two trips, with a cookie (checked) or none (signed) | True |
| 2. The seed's costs 2.6 times the cookie's | unexplained | equal: 11,440 i and 11,424 i | **Not true**, a sampling error (below) |
| 2. Keeping the key's state | about 6% of the server | 11,440 to 5,870 i each; 11,150 i and about 3,400 c a request | **Fix**, small |
| 3. BEGIN and COMMIT parsed | 1.55% the parse | 1.2 to 1.3% of a transfer's profile | True, small. Only with the statement cache work |
| 4. Walk of the workers' places | 5.3% | 8% of a transfer's profile, 3% of a read's; mostly passes spent waiting | Not a request's cost |
| 5. Route table walked again | 2.0% | 6.4% of a read's profile, about 6,000 i for two walks; 1% of a transfer's | True. After the ones above |
| 6. SQLite's locks | 1.5% | 1.9% read, 1.3% transfer, 5.5% for a list of 50 rows | True. Change not tried |
| "Receiving and parsing is sound, 1.6%" | 1.6% | 16.7k i for a bare request, **54.6k i and 12,000 c with Chrome's headers**: 42% of the server's instructions for a small read | **Not true. Fix** |
| 7. TypeScript side | not measured | below | two fixes there |

**The audit's own percentages are not to be trusted.** That profile took a sample every 400,009
instructions, almost exactly two requests, so it kept landing on the same places. The same build and
load sampled at five periods gave the seed 1.9% to 12.1% and the cookie 2.2% to 4.1%. The figures above
come from probes round the code, or agreed at two unrelated sampling rates (rows 3 to 5; row 6's list
figure is one run).

**Is a slot taken twice?** No. A request that waits is dispatched again (2.0 to 2.7 dispatches a
request) but before it has a slot or a reference, so only the route table is walked again.

## What a request costs each side

| Request | Server i | Sidecar i | Which side limits |
|---|---|---|---|
| Small read, bare headers | 90k | 105k | about even |
| Small read, Chrome's headers | 129k | 105k | about even |
| List of 50 rows | 518k | 741k | the sidecar, clearly |
| Transfer, one trip | 250k to 260k (300k with Chrome's headers) | 145k | neither: one write at a time, each side waits for the other |
| Refused order, two trips | 200k | 214k (2 CALLs) | not profiled |
| Order with its worker | 920k to 950k, all its parts: two trips, the worker's CALLs, the completion | about 100k a CALL in the request process | not known: sent at a fixed pace, 300 a second |
| Page of 8 / 32 / 130 KB | 262k / 838k / 3.1M | 252k / 816k / 3.1M | about even |

A page costs 23 i/B on each side. With the checksum and the control character check both changed, the
server's 130 KB page falls from 3.0M to 0.89M instructions.

**Kernel time**, which the audit left out: roughly 5 µs a request at 1 KB and 18 µs at 130 KB on the
server, about 30% of its time for a small read. Rough: taken on a busy machine.

## Page size: where the bytes go on the server

| Per byte of page | i | c |
|---|---|---|
| Checksum | 5.75 | 8.0 |
| Control character check | 17 | 3.1 to 4.3 |
| Is it UTF-8 (plain ASCII) | 0.3 | small |
| Is it UTF-8 (one accented letter near the start) | about 6 | about 1 |
| Checksum of the items | 1.2 | 0.4 |
| Copy of the answer | 0.1 | 0.4 |

## The TypeScript process

Share of its time (V8 profile, sampled by time):

| | Small read | List of 50 | Built page, 32 KB |
|---|---|---|---|
| Native addon (checksum, copies, poll) | 14% | 27% | 46% |
| Reading the rows | 25%, for one row | 31% or more | little |
| Search of the markup for control characters | 3% | 6% | 18% (27% at 130 KB) |
| Garbage collection | 9% | 9% | 14% |
| The handler's render | small | 5% | 12% |
| Guards on clock and randomness | under 0.5% | under 0.5% | under 0.5% |

Repeated or not needed, each timed alone in one process (best of 8, busy machine):

| What | Now | Without it | Decision doc |
|---|---|---|---|
| Column names decoded, and the key for their row check joined, on every CALL | 1,410 ns, one row of 6 columns | 609 ns | none against it |
| The check for unknown names set on each row after it is built | 28.1 µs, 50 rows | 19.1 µs, row made with it from the start | `rows.ts` says why it is set last; the check stays |
| Search of the markup for control characters | 0.82 ns a character | 0.56 with the pattern turned round | the server checks again and must; this one gives the handler's line, so keep it |

Not waste: the guards (decision-handler-determinism.md), the body parsed twice (it makes one trip and two
trips give the same values, `route_request.ts`), the poll (decision-shm-1rt-protocol.md).
