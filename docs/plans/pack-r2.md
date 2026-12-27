# What Cloudflare R2 does: the trial before `pack`

2026-12-26. On a private R2 bucket made for this, from Zig 0.14.1's `std.http.Client`, Chromium and Firefox (headless), all on
one desktop machine. **Seen** unless marked *read*. The code is not in the repository. The bucket is empty again.

## The answer

**R2 can carry the production path. It holds every rule the design signs: exact length, type, "only if absent", start before the end
time, and `content-encoding: identity`. What it does not give is certainty after anything but 200 or 412.**

### What R2 does not hold, and the design needs
1. **A failed PUT may have saved the file.** Twice, with eight PUTs at once on one name, nobody got a 200 (500s and 412s only), yet the
   file was there. A 500 is "cannot tell".
2. **"Not there" is not final after a lost answer.** I cut the connection after sending everything: in 8 of 56 tries a HEAD said 404 and
   1.5 s later the file was there. I did not find the longest delay.
3. **The pass's end stops only the start of an upload.** With a pass of 3 s, a body that ended after 8 s was accepted. So a file can
   appear after its pass ended, and a DELETE during an upload does not stop it (204, then the PUT's 200). Expiry must list an old
   hour more than once.
4. **A browser cannot read a 403.** R2 sends it without the CORS header, so both browsers report the same error as for a broken network,
   at every size. **412 is readable** in both (38 of 38), up to 8 MiB.
5. **"The same bytes answer exists, other bytes are refused" is not there**: 412 for both. The ETag was the bytes' MD5 where I checked.
6. **The address works again after a delete** until it ends, as on MinIO.
7. **The sender can still add** `Cache-Control`, `Content-Disposition`, `Content-Language` and `Expires`; they are stored and served.

### The server's calls when the provider is slow or silent

**Solved, with code that works** (`bounded.zig`). As it is, Zig's client waits for ever. Tried against a local server with ten ways to
misbehave, limit 3 s for the call and 1 s for one wait:

| The provider | `ops`: socket timeouts only | `watch`: and a thread that shuts the socket | `poll`: our own stream under Zig's TLS |
|---|---|---|---|
| Takes no connection | 1.0 s | 1.0 s | 3.0 s |
| Accepts, says nothing; stops in the handshake, headers or body; no answer after TLS | 1.0 to 1.1 s | 1.0 to 1.1 s | 3.0 s |
| **Sends a byte every half second** (handshake or body) | **never ends** | 3.0 s | 3.0 s |
| Never reads a 16 MiB PUT | 3.1 to 4.1 s | 3.0 s | 3.0 s |
| Refuses a 16 MiB PUT early | reset, answer lost | reset, answer lost | **403 read** |

- **`SO_RCVTIMEO` and `SO_SNDTIMEO` alone are not enough**: they bound each wait, not the sum. They do bound `connect`.
- **On R2**: 80 rounds of PUT, HEAD, GET, PUT again and DELETE with `watch` and `poll`: none wrong. Given 5, 30, 60 or 100 ms on a new
  connection, both gave up on time (at most 7 ms late). A PUT whose body we never sent ended at our 4.0 s.
- **I would use `watch`** for HEAD, LIST and DELETE: about 130 lines, and Zig's client stays. `poll` needs no second thread and hears early
  refusals, but its HTTP reading is ours (about 260 lines); my first version hung on TLS 1.3's session tickets, now fixed.
- **Not bounded: the name lookup itself.** It cannot be interrupted, so it runs in a thread that is given up on. The call returned at 2.0 s;
  against a silent name server that thread ended after 5 s with Zig's resolver and 10 s with libc's. Cap those threads and remember the
  last addresses.
- **Nor what happened at the provider.** A call that ran out of time is always "cannot tell".

### Left unproven
- The longest delay in point 2, and how long a slow but moving upload may take. A body that stopped was cut by R2 after 15 s (once).
- R2 itself going silent or failing for minutes: I could only cut from our side. The only 500s came from eight writers on one name.
- Everything from one place, one evening, one bucket. No other region, no phone networks, no Safari, no uploads by many visitors at once.
- Lifecycle deletion after a day: the header announces it; I did not wait. A key without delete rights was not tried.

## What the contract in `pack.md` must change

| Now | Should say |
|---|---|
| `put`: the same bytes "exists", other bytes refused | `put` answers "saved", "a file has this name", or "cannot tell". Only 200 and 412 are certain; 500, a reset and a time-out are not |
| `stat`: there or not | There (certain, with size), not there **yet**, or cannot tell. After a doubtful PUT ask again for some seconds, or repeat the PUT: 412 then means there |
| Step 3: a wrong size is deleted | Keep it as a guard; R2 never let one in |
| "done" after the PUT's answer | After **any** end of the PUT, a readable 412 included. The engine cannot tell "refused" from "no network"; only the server can say |
| The pass: 10 minutes | 10 minutes to **begin**. The hour for claiming counts from the pass, as designed; expiry looks at an hour again later |
| The signed address | Also signs `content-encoding: identity`, **and the engine must send it** (both browsers do). Consider signing a fixed `Cache-Control` and `Content-Disposition` too (not tried); a signed link can override both |
| `stat` by HEAD | Must send `Accept-Encoding: identity`. Otherwise an HTML or SVG file stored without an encoding has **no size** in the answer. With the signed encoding the size was always there |
| Nothing on clocks | The start's test compares our clock with the provider's `Date`: over 15 minutes fast, every pass is refused; slow by more than the pass lasts, every pass has ended |
| Nothing on retries | One retry on a new connection for every call. Never several PUTs at once on one name |
| A secret in memory | **A crash writes it to disk**: a core dump of my test program held it. The server must switch core dumps off, for `SECRET_KEY` as well |

The visitor sees the provider's account number and the key's id in every address; that is how signed addresses work.

## 1. The signed PUT

| | R2 | MinIO |
|---|---|---|
| As signed; then again | 200; 412, the first kept | same |
| 2, 3, 4, 8 at once (120, 40, 20, 70 rounds) | never two winners; what is kept is always the winner's (*read* [1]: atomic) | 2 at once: same |
| ... the losers | 412; with 8 at once **42 of 560 PUTs got 500** after about 1 s | 412 |
| A slow PUT overtaken by a fast one (5 times) | the slow one gets 412 at its end | not tried |
| One byte short, one long, another type | 403 | 403 |
| No stated length | **403** | 411 |
| `If-None-Match` left out | **403** | 400 |
| Another value; another name; a query added; used for GET | 403 | 403 |
| Expired | 403 `ExpiredRequest` | 403 |
| Clock ahead 1, 5, 14 min / 16, 60 min, a day | 200 / 403 `RequestTimeTooSkewed` | an hour: 403 |
| Clock behind 9 min, pass of 10 | 200 | not tried |
| Length not signed | any length taken: it must be signed | same |

Calls signed in their headers: 14 minutes off works, 16 does not, either way.

## 2. Headers the sender adds, unsigned

| Added | R2 | MinIO |
|---|---|---|
| `Content-Encoding`, `Cache-Control` (and the three in point 7) | 200, stored | 200, stored |
| `x-amz-meta-*`, `x-amz-tagging` | **403** | tagging: 200, stored |
| Storage class, ACL, redirect, checksum, copying another file, a key of the sender's own | 403 | not tried |

**With `content-encoding: identity` signed**: gzip, br, absent and `Identity` get 403, sending it twice 403, `identity` 200. The file reads
back right and is never compressed on the way.
**Without it**: a gzip of 16 KB became 16 MiB in Zig's client; a file marked `br` lost its size in HEAD or could not be asked about at all; an
invented encoding made every HEAD and GET by Zig's client fail. LIST always gave the true size.

## 3. Reading, listing, deleting
- HEAD at once after the PUT, on another connection, half of them asked about before: 120 of 120 right, with the right size. LIST and
  DELETE were also visible at once (30 of 30). *Read* [1]: strongly consistent.
- GET; range 206; past the end 416; absent 404; no signature 400 (MinIO 403); ended link 403. LIST in pages works.
- DELETE of an absent name 204. **One call deletes up to 1,000 names** (501 in 0.46 s): good for expiry; not tried on MinIO.
- A signed link with a download name, also with letters outside ASCII, works; changing the name gives 403. A link may also set
  `Cache-Control`; without it R2 sends none.

## 4. From a browser
- Chromium and Firefox gave the same status in every R2 case. `fetch` says only "Failed to fetch" or "NetworkError" for a 403, a reset, a
  lost answer or a missing CORS header. `XMLHttpRequest` adds nothing useful: both report 412, and on a lost answer Firefox said "0 bytes sent".
- A time-out set by the page is recognizable (`TimeoutError`), so the engine should set one.
- **Preflight: every PUT has one** (12 for 12 in both), even for the same address and though R2 allows an hour. It costs one round trip,
  30 ms here. A 20 KB file took about 400 ms from a page.
- A picture through our redirect to a signed link was shown: 170 to 270 ms. An ended or absent one gives only an `error` event.
- R2 offers **HTTP/1.1 only** here, so a browser opens few connections at once: a page of many pictures waits in line.

## 5. Connections
- TLS 1.3, and 1.2 with either ECDSA or RSA (1.1 too); certificates of Google Trust Services. Zig took TLS 1.3 **300 times of 300**.
- A kept connection worked after 10 s to 5 minutes idle and was closed at 7 and 10 minutes. 500 HEADs on one connection: none failed.
- **After a refused PUT R2 may close the connection without saying so**: the next call failed 34 of 48 times after a 403, 10 of 48 after a 412.
- The refusal itself was read 96 of 96 times up to 1 MiB; at 16 MiB two of four 412s were lost. (MinIO lost 25 of 50 at 48 KB.)

## 6. Times from that machine (median, lowest to highest, ms; 12 each, 0 wrong)

| | 20 KB | 1 MiB | 16 MiB |
|---|---|---|---|
| PUT | 338 (284 to 411) | 391 (292 to 507) | 814 (597 to 1,202) |
| GET | 182 (136 to 254) | 239 (158 to 395) | 520 (382 to 687) |

HEAD on a kept connection: 77 (47 to 201; 500 calls). Lookup, connect, TLS and HEAD: 214 (157 to 396; 300 calls). So "done" costs a visitor
about 0.1 s, and 5 s is a generous limit for a call.

## To try on AWS later
Every row of sections 1 and 2 (AWS documents a 409 beside a delete, *read* earlier); whether its 403 carries the CORS header; HEAD's size with
and without `Accept-Encoding`; how late a cut PUT can appear; many writers on one name; TLS from Zig; idle time; a clock 15 minutes off; the
same `bounded.zig` runs.

## Notes on the run
- About 5,200 calls, slightly over the 5,000 set, and about 0.85 GB; the last test (point 2's longest delay) was stopped for that.
- No key, account number or address is in the folder, the logs or here (searched for).
- *Read* [1]: developers.cloudflare.com/r2/reference/consistency. Its limits page gives one write a second for one name, answered by 429;
  I saw 500 instead.
