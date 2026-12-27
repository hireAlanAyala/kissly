# One flow or two, and which store first: a TigerBeetle reader's answer
2026-12-26. **Read** is in the source, `pack.md` or `pack-measure.md`; the rest is **supposed**. I ran nothing.

**Short answer.** One flow, shaped by the cloud, with the folder as a local backend of it. Not S3's protocol locally: our own small
contract. Order: the contract and a badly behaved memory store, then one picture through a real bucket, then the folder. So I agree
with the start of the planned order, and not with leaving the cloud to the end.

## 1. One flow
Pass, PUT to the address in the pass, done, action. The engine knows an address, the headers to send and what the answer means. The
server makes the finished name at "done", after asking the store for the size. The same for every store.

| Must differ | Why |
|---|---|
| Who receives the bytes | Ours takes loop time and disk, so it needs turns, places, a minimum rate and reserved space |
| What "durable" is | Synced file, rename and directory; or the provider's 200 |
| Origin | A bucket is another site: CORS, no cookies. The folder is our own site, where a hostile file is more dangerous |
| How an address is signed | S3's signature, or one HMAC of ours |

| Only habit | One way |
|---|---|
| The folder's PUT answers the finished name | "Done" does. The engine needs it anyway: Firefox cannot always read a refused PUT's answer (measured) |
| The store process makes the name | The server does, at "done". One key, one place |
| The folder sends a file at its name; the cloud redirects | Always redirect to a short-lived address. The folder checks its signature and nothing else, not the cookie |
| Workers' `pack` and `unpack` go through a store process | The server gives the worker an address; the SDK does a plain GET or PUT, as the browser does |

The last line is the owner's picture exactly: the bytes never pass through the server, except where the folder *is* the server. It
also removes the store process and the extra socket of my last answer. The cloud keeps only a helper that asks for a size, lists and
deletes; it holds nothing, and every call can be repeated. The SDK must stop reading at the size in the name.

**What it costs the folder**: one more small request per upload, and one more per file not in the browser's cache: a first view of
24 pictures asks 48 times. A small site can pay that. If not, answering a public file directly is the one exception I would allow.

**A file synced but never "done"** is safe. It has no finished name, so no row can hold it, and the two-hour rule deletes it. The
cloud has the same case, so the folder gets it tested. Three rules: "done" can be asked again and gives the same name (its time is
the pass's); it answers "not there" until the directory is synced; and after a restart the folder syncs before it says "there".

## 2. Our contract, not S3's protocol
- An S3 server of our own would be our reading of S3, tested by a client with the same reading. Both would pass while a real bucket
  refuses: Backblaze is reported to refuse "only if absent" (read). It would also bring S3's signatures and XML to a folder.
- TigerBeetle's interface is its own and small: read sectors, write sectors. The simulated storage implements it with faults, and
  the real one is run by a fuzzer over a simulated IO (read: `testing/storage.zig`, `storage_fuzz.zig`). Do the same here:
  the simulator with the memory store proves our claims, expiry and crashes right **if** a store keeps the contract; the contract test
  proves the folder keeps it on a simulated disk; scripted replies (late, lost, cut) prove our S3 driver survives a bad network.
- Only the contract test on a real bucket says anything about a provider, and only for that day: not its crashes, not tomorrow.

**The contract must be as weak as the weakest store.** Every call can be slow, and can end in "cannot tell", which is not "absent".
A PUT can succeed with its answer lost. The memory store must do all of this by default. If it behaves like a folder, the simulator
proves nothing about the cloud.

## 3. The order
1. **Two days with real accounts, AWS and R2**, asking what MinIO has already answered. The contract is not final before this.
2. The contract, the names, the faulty memory store; pass, done and claim in the simulator.
3. The engine, and **one picture through a real bucket**: sent, done, claimed, shown.
4. The folder, whole, on the simulated disk. From here `dev` works and the gates need no account.
5. Workers, private files, expiry, then the tools and the rest of the cloud (start test, copy).

**Folder first risks** a contract that is secretly a disk's: calls that always answer, a PUT that proves itself, cookies that happen
to arrive. The four habits above are that already. **Cloud first risks** forgetting what a provider does for you (full disks, syncs,
slow senders, hostile files), and leaves development needing an account. So the folder follows at once.

## 4. What a small folder may leave out
**May**: a second process, ranges and video, high speed (four turns and eight places would do), progress, resuming. The checksum too,
if the format keeps room for it, but it is cheap and nobody else checks a folder.
**May not**: syncing before "there", never replacing, the claim, expiry, signed addresses, private files, the fixed list of types with
`nosniff`, reserved space, a limit on work per tick, refusals in words. A small site's payslips are as real as a large one's. And no
"development mode" that skips the syncs: then what developers run all day is not what is tested.

**The strongest objection**: the folder is what every developer meets first, and it gets extra requests and a caution it does not need.
**What would change my mind**: real buckets differing so much in step 1 that one contract cannot hold them.
