# Pack: the two measurements that decide the design

2026-12-26. Against `pack-design-2.md`, on main at 52b42a4c. Nothing here is merged. The owner's choices are marked as such.

**Since then the owner decided that a real site keeps its files in a bucket, and the folder is for development only** (`pack.md`, change 7).
So who moves an upload's bytes no longer needs an answer. Measurement 1 is kept for the day a folder in production is wanted; measurement 2
and the search for names still count.

## The answer

**Against the design, first**

1. **Backblaze B2 cannot be offered today.** It is reported not to support "only if absent", and the design itself refuses such a store.
   (Read, not tried.)
2. **SHA-256 is the wrong checksum for the folder.** It costs more than the choice of process does. Eight uploads that fill a 1 Gbit/s
   line halve the server's pages when SHA-256 runs in its loop (-53%), and on a two-core server they nearly halve them after a handover
   too (-44%). With Aegis-128L, which the framework already has, both are about -18% there.
3. **The handover gives nothing on a small server.** With two cores shared by everything, handover and loop are equal once both use
   Aegis. The gain comes only from a core of its own.
4. **Pictures should not be handed over and closed.** That caps them at 6,400 a second with 10 ms each, since the server accepts new
   connections once per tick. Handing connections back works but needs a place kept for each; without it, healthy connections are
   dropped once the 128 places are full.
5. **A signed address lets the sender add `Content-Encoding`.** A 32 KB file then became 32 MiB when Zig's client read it. The fix was
   tried and works: sign `content-encoding: identity` too.
6. **Zig's HTTPS client has no timeouts.** A provider that goes silent holds the call for ever. The cloud side needs a way round this,
   and none has been built or tried.
7. **An ordinary comment that contains `/kissly-pack/` is refused whole**, as designed, and the visitor's words are not saved.

**What holds**

- **The handover meets the bar.** With a core of its own, ordinary pages and their slowest 1% do not move while eight uploads run: slow
  ones, a full 1 Gbit/s, or as fast as the machine can send (only then does the slowest 0.1% rise, from 2 to 9 ms).
- **The server's own loop meets it for slow uploads only**: -2% with SHA-256, nothing measurable with Aegis. It does not for fast ones,
  and behind nginx uploads always arrive fast.
- **The search for names in a write cannot be measured**: within the difference between the same build and itself.
- **Signed addresses do what the design needs** on MinIO: exact length, type, "only if absent" and expiry were all held, from Zig and
  from real browsers.

**What I would build** (the measurer's opinion; the owner has not ruled): hand over **uploads only**, closing the connection after each, and serve **pictures from the
server's loop**. An upload that closes never has to come back, so the hard parts of the handover fall away; the loop serves 37,000
pictures of 20 KB a second, as many as "hand over and give back" (of 200 KB a third as many, but still 9 Gbit/s). The store process exists anyway for the cloud's calls. It changes the design's
promise "the server's loop carries no file" to "carries no upload". Each half was measured; the two together were not.
The alternative is everything in the loop with Aegis and a limit on upload work per tick: one process, and in the simulator's reach, for
about 5% of the pages while uploads run at 52 MB/s in all. That limit was not built; I paced the senders instead.
**The limit was built and measured afterwards, and it holds: "Measurement 1 D" below.**

## How it was measured

On a rented virtual machine used by nothing else: AMD EPYC Genoa, 4 cores of two threads, 16 GB, Ubuntu 24.04, kernel 6.8, a virtual
disk with ext4 (2.5 GB/s in order, 0.23 ms for a small synced write). Steal time 0 throughout. No governor is visible to the guest. The server, the node
handlers, the store process and the load generator each had a core; the server's other thread was left idle. The build is the one every
project gets (x86_64_v3 with AES). 64 connections; 4 seconds a run after 4 seconds thrown away; variants alternate within a round.

**Is it steady?** The same binary against itself, six rounds: pages 40,239 and 40,000 a second, writes 12,668 and 12,700. Every round lay within 1.3% of its median. So a difference under about 1.5% means nothing here.

In the tables: the median of five rounds (eight for the search), then lowest to highest. No request failed or was refused in any run, no upload
failed, and after every write run the database held every write that was answered. One run was thrown away and taken again, because
servers of mine from the run before were still alive beside it.

## Measurement 1: who moves the bytes

### Ordinary pages while eight uploads of 16 MiB run

Pages a second. The base is unmodified main without uploads: **40,186** (39,559 to 40,384), slowest 1% at 2.09 ms.

| | No uploads | Slow: 1 MB/s each | Paced: 52 MB/s in all | 1 Gbit/s in all | Full speed |
|---|---|---|---|---|---|
| **Handover**, SHA-256 | 40,021 | 41,005 (40,158 to 41,169) | 40,817 (40,633 to 42,660) | 41,080 (40,172 to 41,274) | 39,940 (39,277 to 42,506) |
| **Loop**, SHA-256 | 39,931 | 39,222 (39,198 to 39,466) | 30,896 (30,428 to 31,196) | **18,763** (18,697 to 19,128) | **3,127** (3,012 to 3,366) |
| **Loop**, Aegis | 40,121 | 40,187 (39,617 to 40,263) | 37,702 (37,406 to 38,099) | 33,187 (32,656 to 34,741) | 11,297 (9,665 to 11,414) |
| **Loop**, no checksum | 39,901 | 40,275 (40,126 to 40,415) | - | 34,098 (33,384 to 34,886) | 12,996 (12,824 to 13,398) |
| Loop, Aegis, both threads of its core* | 42,739 | 42,798 (42,712 to 43,048) | 41,616 (41,085 to 41,638) | 39,435 (38,556 to 39,936) | 16,626 (16,336 to 20,393) |

The slowest 1%, in ms:

| | No uploads | Slow | Paced | 1 Gbit/s | Full speed |
|---|---|---|---|---|---|
| Handover, SHA-256 | 2.09 | 2.06 | 2.07 | 2.06 | 2.11 (2.07 to 2.29) |
| Loop, SHA-256 | 2.11 | 2.17 | 2.91 | **7.5** (7.4 to 8.0) | **37** (33 to 41) |
| Loop, Aegis | 2.09 | 2.10 | 2.40 | 4.0 (3.7 to 4.8) | 12.3 (11.4 to 13.3) |
| Loop, no checksum | 2.10 | 2.09 | - | 3.7 (3.5 to 4.3) | 9.8 (9.2 to 12.6) |
| Loop, Aegis, both threads* | 1.99 | 1.98 | 2.04 | 2.10 (2.09 to 2.22) | 6.9 (6.9 to 8.2) |

*Linux does the loop's file writes in helper threads of the server. In the other rows they share the server's one thread; in this one they
have the core's second. Read this row against its own first column.

### The same with two cores for everything (a small server)

| Pages a second; slowest 1% | No uploads | Slow | 1 Gbit/s | Full speed |
|---|---|---|---|---|
| Handover, SHA-256 | 41,133; 2.1 ms | 40,350; 2.8 ms | 22,972 (21,484 to 24,799); 9.5 ms | 2,227 (1,979 to 2,929); 94 ms |
| Handover, Aegis | 40,963; 2.1 ms | 41,390; 2.1 ms | 34,327 (33,160 to 34,667); 5.1 ms | 6,341 (6,066 to 7,349); 59 ms |
| Loop, SHA-256 | 41,364; 2.1 ms | 40,106; 2.2 ms | 19,132 (18,695 to 19,755); 10.3 ms | 3,113 (3,061 to 3,342); 27 ms |
| Loop, Aegis | 40,979; 2.1 ms | 40,569; 2.1 ms | 33,146 (32,454 to 34,643); 5.7 ms | 12,584 (12,190 to 13,054); 10.7 ms |

At full speed the handover is the worse one here: it takes in twice the uploads and starves the pages. A real one would need a lower priority
for the store process, or a limit on its speed. (The loop's SHA-256 row was taken in an earlier set of rounds that evening.)

### Writes while uploads run (the database and the folder on one disk)

| | No uploads | Slow | 1 Gbit/s | Full speed |
|---|---|---|---|---|
| Main | 12,507 (12,265 to 12,681); 8.4 ms | | | |
| Handover | 12,549; 8.4 ms | 12,672; 8.2 ms | 12,336 (12,016 to 12,548); **11.3 ms** | 11,874 (11,745 to 12,024); **18.2 ms** |
| Loop, SHA-256 | 12,677; 8.3 ms | 12,129 (11,841 to 12,285); 8.6 ms | 5,680 (5,410 to 5,742); 28.6 ms | 634 (608 to 656); 136 ms |

**The handover does not protect writes from the disk they share**: fast uploads slow the slowest 1% to twice the time.

### Pictures a second

| | 20 KB | 200 KB | As a proxy keeps connections: 1 page, 4 pictures of 20 KB | As browsers keep them: 1 page, 24 pictures |
|---|---|---|---|---|
| Loop | 37,221 (34,987 to 37,829) | 5,482 (5,447 to 5,565) | 7,242 pages and 28,742 pictures | 37,068 pictures |
| Handover, close | **6,384** | 6,385 | 1,589 and 6,384 | 9,576 |
| Handover, return | 37,023 (36,482 to 39,339) | 16,546 (16,410 to 16,605) | 9,780 and 38,907 | 37,587 |
| Handover, stay | 52,644 (51,792 to 52,828) | 18,744 (18,635 to 18,835) | 11,820 and 47,109 | 51,378 |

The loop copies a file's bytes; the store process tells the kernel to send them (`sendfile`), which is why 200 KB goes three times as fast
there. The loop's 5,482 is still 9 Gbit/s. The load generator had one core, so the fastest rows may be its limit and not the server's.

### Uploads of 16 MiB, nothing else running

| MiB a second | One at a time, disk | Eight, disk | One, memory | Eight, memory | Server's own thread, each |
|---|---|---|---|---|---|
| Handover, SHA-256, one core | 214 (210 to 219) | 235 (229 to 238) | 250 | 259 | 0.3 ms |
| Loop, SHA-256 | 91 (89 to 97) | 161 (159 to 162) | 96 | 175 | **56 ms** |
| Loop, Aegis | 137 (135 to 145) | 356 (352 to 363) | 164 | 421 | 7 ms |
| Loop, Aegis, both threads | 356 (324 to 399) | 683 (674 to 698) | 420 | 897 | 10 ms |

The 56 ms is the checksum. It comes in pieces of 64 KB, so it slows everybody and does not stop them.

### Can the connection come back after a handover?

Yes. Three ways were built, and all three gave right bytes with pages, pictures and uploads mixed on one connection, directly and
behind Caddy:

- **close**: the store process answers and closes. The simplest, and **unusable for pictures**: every picture then needs a new
  connection, and this server accepts new connections once per 10 ms tick. A proxy that keeps connections open meets the same thing,
  because its kept connections are used up by pictures, and its page requests wait with them.
- **return**: the store process answers, then sends the connection back with any bytes it read too far. Works, two requests sent
  at once included. **But the server has given the place away meanwhile**: with 200 connections on the 128 places, about a thousand
  returning connections found none and were dropped, in two seconds. A proxy sees a reset on a healthy connection. So a place must be
  kept for each connection that is away, and then the handover no longer frees any.
- **stay**: the store process keeps the connection while pictures are asked for on it, and gives it back at the first other request.
  Fastest, and the most to build: a second HTTP parser, in a process that now sees ordinary requests with their cookies; its own
  idle limits and count of connections. The same drops as "return" when the table is full.

Behind a proxy one kept connection carries pages, pictures and uploads of many visitors in any order, so "return" or "stay" is needed;
"close" is only good enough for uploads. nginx reads a whole upload to its disk first and then sends it at full speed, so behind it
**uploads are never slow, they are bursts**: the row "full speed" in the first table is the usual case there, not the extreme. Caddy
passes the bytes on as they come.

### The difficulties met

**Handover (504 lines in the server with B's, 337 in the store process; a real one is several times that)**
- It works at all only because the kernel holds no read on the connection at the moment the headers are whole. A change in the
  connection's reading would break it silently; it needs an assert.
- Receiving a connection back needs a new operation in TigerBeetle's IO layer (`recvmsg`).
- The store process must take a connection off its own waiting list by hand before sending it away; closing its copy is not enough,
  since the server's copy keeps it alive there.
- If the server dies, connections that are away live on; if the store process dies, they are cut. Someone must start it again, and a
  second process has a second set of logs, limits and crash cases. None of it can run in the simulator as it is.
- `std.posix.errno` reads raw system calls wrongly once libc is linked, so a refused rename looked like a success until I found it.

**In the loop**
- Two new operations in the IO layer: reserve space, and rename without replacing.
- The checksum is the harm, not the files. SHA-256, as the framework is compiled today, runs at about 450 MB/s here (the processor's
  own SHA instructions are not switched on; with them 2,300 MB/s). 16 MiB takes 37 ms of the one thread that serves everybody.
  Aegis-128L, which the framework already has for its log, runs at about 9,800 MB/s.
- Writes and syncs do not run in the loop's thread: Linux gives them to helper threads of the same process.
- It stays in one process, and in the simulator's reach: the operations are ordinary completions.

### What both leave out that would cost something

The pass and its signature (one HMAC a request, 1 to 2 µs), the minimum rate and the 10-minute limit, a limit on downloads, the counts of
bytes and space, HEAD, refusals as pages, logs, the start's cleanup, and tests in the simulator. The handover also leaves out the
place kept for a connection that is away, and starting and watching the second process. The loop also leaves out a limit on how much
upload work one tick may do. Pictures were all in memory already; a cold disk was not measured.

## Measurement 1 D: the server's own loop, with a limit on upload work

2026-12-26, the same machine, builds and method; Aegis-128L. A turn is one receive of at most 64 KiB, its checksum and its write. The
loop gives out 8, or 4, turns in a tick of 10 ms. The bar was set before the run: nothing lost with no uploads; with uploads at the
limit, pages lose at most 10% and their slowest 1% stays under 3 ms.

**Both meet the bar by the median of five rounds. 4 turns has room; 8 turns passed it in single rounds.** The handover has no limit on
its speed here, so its two-core row says what happens without one, not what a limited one would do.

Pages against main without uploads in the same round, then the slowest 1%; the worst round in brackets.

| | 8 turns | 4 turns | Handover, no limit |
|---|---|---|---|
| Four cores, no uploads | -0.1%; 2.1 ms | -0.1%; 2.1 ms | -0.1%; 2.1 ms |
| 8 uploads at full speed | -6.6% (-7.3); 2.7 ms | -3.2% (-4.4); 2.3 ms | -0.6%; 2.1 ms |
| 32 at full speed | -7.9% (-10.6); 2.7 ms | -4.8% (-6.0); 2.4 ms | -0.6%; 2.1 ms |
| Two cores, no uploads | -1.6% (-2.0); 2.1 ms | -0.3% (-3.2); 2.2 ms | -0.7%; 2.3 ms |
| 8 at full speed | -6.2% (-8.4); 2.7 ms | -3.8% (-4.5); 2.3 ms | **-84%; 52 ms** |
| 32 at full speed | -9.4% (-11.7); 2.9 ms (3.2) | -6.1% (-9.6); 2.6 ms (3.5) | **-90%; 125 ms** |
| Writes, four cores, 8 at full speed | -7.3%; 8.8 ms | -3.9%; 8.3 ms | -14%; 23 ms |

With no upload both limits run the same code, so the -1.6% beside the -0.3% is the measurement's own spread. Writes on main: 12,576 a
second, slowest 1% at 8.0 ms.

How long a file of 16 MiB takes behind nginx with its default buffering, two rounds, none failed:

| | 8 turns (about 50 MB/s in all) | 4 turns (about 25 MB/s) | Handover |
|---|---|---|---|
| One person sending 2 MB/s | 8.7 s | 9.0 s | 8.4 s |
| One at full speed | 0.35 s | 0.7 s | 0.05 s |
| The slowest of 8 at once | 2.6 s | 5.2 s | 0.3 s |
| The slowest of 32 at once | 10.3 s | 20.6 s | 1.3 s |

What a real one has to settle:

- **The loop stalls now and then.** With 32 uploads one pass held the server's thread for 14 to 15 ms (23 ms at worst; about 1 ms is
  the usual gap with no uploads), and the slowest 0.1% rises to 9 to 12 ms. Which file operation does it was not found.
- **Count bytes, not turns.** Eight slow senders halved what eight fast ones got at 8 turns, since each small receive costs a turn.
- **An upload whose client has gone keeps its place** until its turn comes. The place must be freed at once.
- Not built: the queue past 32 uploads, a lowest rate, a limit on downloads, the simulator's tests.

## Measurement 1 C: looking for names in what a write returns

**No measurable loss; the bar of 1% is met.** Eight rounds, database in memory so that the disk hides nothing, all builds from one tree.
"The same build again" shows what chance alone does.

| Writes a second, against no search | The same build again | Each text parameter | The whole answer at once |
|---|---|---|---|
| Transfer (13,764/s) | +0.2% (-1.1 to +2.3) | +0.3% (-1.2 to +3.9) | +0.5% (-1.8 to +3.8) |
| Edit, 100 bytes of text (15,696/s) | +0.3% (-0.5 to +1.9) | +1.2% (-0.5 to +5.1) | +1.2% (-0.5 to +3.8) |
| Edit, 60 KB of text, near the largest body (785/s) | +0.9% (-4.2 to +6.4) | -0.1% (-5.3 to +2.3) | +0.1% (-3.5 to +1.3) |

The slowest 1% did not move either (2.79 ms without, 2.77 ms with both, for the transfer). The 60 KB row is noisier than 1%, so there
the instructions decide:

| The search alone | Instructions | Time | Of the whole request in the server |
|---|---|---|---|
| Transfer, 260 bytes: by parameter / at once | 730 / 523 | 24 / 16 ns | 0.2% of about 295,000 |
| Edit, 100 bytes | 884 / 509 | 28 / 16 ns | 0.4% / 0.2% of 204,000 |
| Edit, 60 KB | 41,490 / 40,657 | 1.4 / 1.3 µs | 1.0% of 4,300,000, and 0.1% of its time |
| The largest answer allowed, 250 KB | 169,000 / 167,000 | 7.0 / 5.5 µs | - |
| Worst case, 60 KB of slashes | 1,120,000 | 46 µs | bounded; another pair of bytes to look for avoids it |

(The search alone was timed on homebase.) It compares two bytes of the prefix at a time over 32 places at once; `std.mem.indexOf` takes 3 to 14 times
as long. **Not included**: checking a found name's signature and writing it to the table, which only a write that names a file pays.

### When a visitor types that text into an ordinary field

Tried, as designed, on the example shop: a description "I like /kissly-pack/ a lot", and one with a pasted address of a picture from
another shop. Both times **the whole action is refused**: the row does not change, and the visitor reads "This could not be done.
Nothing was changed. Trying again will not help." The same words are saved without trouble on main. The log calls it an
infrastructure failure. So anyone who pastes the address of a public picture from another Kissly site, or half an address of this
one, meets a page that blames the site.

The choice is the owner's. What each costs:

| | A visitor's text | What is lost |
|---|---|---|
| **1. As designed**: any text with the prefix must be a good name | An ordinary comment can be refused, with a page that cannot say why | Nothing else; the strictest |
| **2. Text whose signature does not hold is just text**; only a genuine name that is too old and never claimed is refused | Saved as typed | A developer who builds or cuts a name wrongly is not told; the page shows a broken picture. An unfinished upload is still impossible to write, since it has no signed name |
| **3. Only a value that is a name and nothing else** counts | Saved as typed, whatever is around it | **Files are lost**: a name inside JSON or HTML text is not claimed, and its file is deleted after two hours |
| **4. Only names the engine sent as a file of this action** count | Saved as typed | The request must carry which values are files; names a worker passes on need their own rule |

2 keeps every promise on the design's first page but one ("refused whole" becomes "refused whole when the name is genuine"), and costs
no more to run than 1. A genuine name pasted late by a visitor is still refused under 1 and 2, unless it was claimed.

Two gaps in the search itself, under every choice but 4: JSON written by another language may hold the name as `\/kissly-pack\/` (PHP
does this by default) or with `\u002f`, and is then missed, so **its file would be deleted while a row still names it**; and a
dispatch's id is 16 random bytes, which must be left out of the search.
## Measurement 2: S3's signed address

Tried against MinIO RELEASE.2025-09-07T16-13-09Z on 127.0.0.1, from Zig 0.14.1: signed with `std.crypto`, called with
`std.http.Client`, over TLS with a certificate made here; and from real browsers (Chromium over TLS and over HTTP/1.1, Firefox over
HTTP/1.1). The signing code gives the signature of AWS's own published example. Signing one address: about 6 µs, unoptimized.

### What was held

| The PUT | MinIO's answer |
|---|---|
| Exactly as signed (type, exact length, `If-None-Match: *`) | 200 |
| The same again | 412, the first file kept |
| Two at once, 200 pairs | always one 200 and one 412 |
| One byte short, one byte long | 403 |
| No stated length (chunked) | 411 |
| Another type | 403 |
| `If-None-Match` left out, or another value | 400 / 403 |
| Expired; signed an hour ahead; another name | 403 |
| The address used again after the file was deleted, still in time | **200: it works again** |
| **An unsigned `Content-Encoding`, `Cache-Control` or `x-amz-tagging` added by the sender** | **200, and stored with the file** |
| The length not among the signed headers | any length taken (so it must be signed) |

HEAD, GET, a range (206), a bad range (416), LIST in pages (205 names in 3), DELETE, HEAD of an absent file (404), a signed link with
a download name, an ended link (403) and a call with no signature (403) all behaved. 16 MiB up: 129 ms, down: 65 ms, bytes right.
1,000 HEADs: none failed, 0.24 ms each.

**From a browser.** Both browsers held to the same answers. `fetch` ignores a `Content-Length` set by hand, so a page cannot lie
about it. But when a 16 MiB PUT is refused early (412 or 403), Firefox reports only "NetworkError": the engine cannot tell "already
there" from "refused" from "no network". The "done" step must decide, by asking the bucket, and not the PUT's answer.

### Zig's own HTTPS client: usable only with five things around it

| Seen | Consequence | What it takes |
|---|---|---|
| **No timeouts of any kind.** A server that accepts and says nothing holds the call for ever (20 s seen, then stopped by me), before and after TLS | One silent provider stops the store process | A thread per call that can be given up on, or a socket opened by us with `SO_RCVTIMEO` and `SO_SNDTIMEO`; not tried |
| A file stored with `Content-Encoding: gzip` is unpacked without a word: **32 KB became 32 MiB** in memory | A visitor sends a file that passes the size check and fills the memory of whoever unpacks it | **Sign `content-encoding: identity` as well.** Tried: gzip then 403, absent 400, identity 200, reads right |
| A file stored with `Content-Encoding: br` cannot even be asked about (HEAD fails) | "done" fails for ever | The same signature |
| A kept connection the provider has closed gives `EndOfStream` on the next call; one DELETE did not happen | Calls fail after a quiet spell | One retry on a new connection (safe: all four calls may be repeated) |
| A refusal that comes before the body is sent is lost in a reset: 25 of 50 refusals of a 48 KB PUT | A worker's `pack` cannot tell "exists" | A HEAD after any failed PUT |
| TLS 1.2 with an ECDSA certificate fails. TLS 1.2 with RSA, and TLS 1.3 with either, work | A provider or proxy with only the first cannot be reached | Nothing for us; the start's test says so |

An `https` address that is a bare IP is refused as well, whatever the certificate says; and an untrusted certificate is refused, as it
should be.

### MinIO itself

`dl.min.io` answers 410 Gone: the open-source MinIO is archived and gets no security updates. I took the binary from the project's
GitHub release; its SHA-256 matches the published file and GitHub's own digest (the signature was not checked, no tool here). It is
good enough as a test store kept at a fixed version. It should not be named to users as a store to run.

### Real providers: read, not tried

| | "Only if absent" on a PUT | Signed address for PUT | Exact length held |
|---|---|---|---|
| **AWS S3** | Yes, 412. "First write to finish succeeds". 409 is possible beside a delete, then retry ([1]) | Yes, at most 7 days ([2]) | Not stated in what I read. Third parties report it held when signed |
| **Cloudflare R2** | Yes, said to be atomic ([3]) | Yes, 1 s to 7 days; not on a custom domain; a wrong signed type gives 403; needs a CORS rule ([4]) | Its documentation is silent. One outside project reports it held ([5]) |
| **Backblaze B2** | **No. Third parties report 501 Not Implemented, one of them this month ([6], [7]);** B2's own page for the call does not list it ([8]) | Yes, version 4 only ([9]) | Not stated in what I read |

By the design's own rule ("a store that does not refuse fails the start's test"), **B2 is refused today**.

Unknown until somebody with an account tries: whether each holds the exact length; whether each lets an unsigned `Content-Encoding`
through, and takes a signed `identity`; which TLS versions and certificates they present to Zig's client; whether R2's and AWS's early
refusals reach a browser; how far a clock may be wrong.

[1]: https://docs.aws.amazon.com/AmazonS3/latest/userguide/conditional-writes.html
[2]: https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sigv4-query-string-auth.html
[3]: https://developers.cloudflare.com/r2/api/s3/api/
[4]: https://developers.cloudflare.com/r2/api/s3/presigned-urls/
[5]: https://github.com/SunkenInTime/icarus/pull/423
[6]: https://github.com/wal-g/wal-g/issues/2874
[7]: https://github.com/ClickHouse/ClickHouse/issues/127483
[8]: https://www.backblaze.com/apidocs/s3-put-object
[9]: https://www.backblaze.com/apidocs/introduction-to-the-s3-compatible-api
