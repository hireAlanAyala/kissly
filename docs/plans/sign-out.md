# Plan: a sign-out that ends the sign-in, and how long one lasts

**State, 2027-01-01: settled on 2026-12-31 by a design session and both advisers.
Nothing is built.** Today a cookie that somebody copied works for up to 30 days
after its owner signed out (`../internal/cookie-findings.md`).

"The ruling" holds. The two designs under it are kept for their reasons and
figures, and where they differ from it, they are wrong.

**The length of a sign-in is the application's, and may differ between users**
(owner, 2027-01-01: "sign in should be programmable in the syntax in a way that
can differ between users. Maybe configurable in the db"). So `for` is required and
takes any value, a text written out or one worked out from a row:

```ts
// The same for everybody.
return { status: "ok", session: { signIn: account.id, for: "30d" } };

// Each account its own: a column of the application's, which an admin page changes.
return { status: "ok", session: { signIn: account.id, for: account.signed_in_for } };
```

- The build asks that `for` is there. Its value is checked when it runs, by the SDK
  and again by the server: a whole number with `m`, `h` or `d`, from one minute to
  30 days. Another value fails the action and nothing is saved.
- Kissly keeps no setting of its own for it. The column is the application's, and the
  guide shows it with a `CHECK` that takes only the lengths the application offers.
- It holds from the sign-in on. Changing the column changes the next sign-in, not one
  that stands; to end those, `{ revoke: account.id }`. The guide says so.

**The primitive is the sign-in, and the cookie only carries it** (asked again by the owner,
2027-01-01: "Can we rework the cookie into a better primitive entity?"): this holder is
this user until this time. So a page, a guide and an error speak of a sign-in, a
visitor and a length, and never of a cookie, but where a phone or a proxy has to carry it.

- [ ] The server remembers sign-outs by browser, and looks again at who asks when
  an action takes its turn. With it, the fault where nobody can sign in after a
  revoke and a clock set back.
- [ ] A sign-in says how long it lasts, as above, in every language. Breaking, so
  before the first outside developer.
- [ ] The cookie gets a version: read in one release, written in the next.
- [ ] Pages a second for a signed-in person, before and after: nothing may be lost.
- [ ] The guide's page on sessions: a phone's application carries the same cookie
  (tried on a real phone first), a program's key is a row of the application's and
  gives no `ctx.user`, and a power cut can lose a sign-out as it can any save.

## The ruling

"The first design" as amended here. Both advisers were asked. Where the two files differ, this one holds. Not built.

**Kept:** the signed cookie, unchanged. The server remembers who is no longer signed in. No read and no row for a page, a stranger or an ordinary sign-in. No list of sign-ins: it costs a write for each and a new cookie, and brings only a list of devices.

**Changed, because a copied cookie survived as first drawn:**

1. **A sign-out ends everybody on that browser**, not one user on it: a cutoff for the visitor. Otherwise tab 1 signs in as B while tab 2's sign-out, sent as A, waits: the sign-out ends A, and B's cookie lives. It is written for any cookie that verifies, one that names nobody included.
2. **A row is for a user or for a visitor, exactly one of them set** (a CHECK in the table, an assert in the code). No zero that means "all".
3. **Who asks is looked at again when an action takes the turn for saves.** Today it is settled on arrival, so a copy's request that waits through the sign-out can sign itself in anew. One lookup in memory. This also ends the accepted fault "a request that waited while its user was revoked still runs".
4. **A cutoff covers the stamp of the cookie that asked**, beside the clock and the newest stamp and cutoff known. This closes the hole after a restart with the clock set back, for the browser that signs out. For a revoke of somebody else it stays.
5. **"More than 60 s ahead" is measured from the later of the clock and the newest cutoff.** Read in the code and true today after a revoke: the clock steps back ten minutes, new sign-ins are stamped after the newest cutoff (`revocations.zig`, `stamp`) and refused as from the future (`state_machine.zig`, `session_over`): nobody can sign in for nine minutes. With this change any sign-out would do it.
6. **The ring keeps one place for each key**: a second sign-out of the same browser must not let the older place, when it leaves, take the newer entry with it.
7. **`decision-sessions.md` understates today's hole**: a revoke missed after a clock set back is missed for the cookie's 30 days, not for 60 seconds. To be corrected.

**Tests beside those in "The first design":** two tabs, sign-in and sign-out in every order; a waiting action that signs in again; clock steps of 30 s and 10 min, with and without a restart, and new sign-ins still work; the same browser signing out again and again with a cache of 4; a stream's request that waits across a sign-out; a crash before and after the commit. The fuzzer's model holds who should be signed in, and never the cutoff's arithmetic.

**Not taken:** a new signing key after a restore (one adviser's). It signs everybody out; a line in the guide's restore steps can offer it.

**To settle by measuring:** pages a second for a signed-in person, before and after. Nothing may be lost. And whether a power cut can lose a sign-out that was answered: as any save today, yes (`when-a-save-is-saved.md`); say so in the guide.

### The second round: the sign-in as the primitive, 2026-12-31

"The sign-in as the primitive" as amended here. Both advisers were asked again.

**Corrections to the first round:**

- **Point 4 was wrong as written.** The stamp of the cookie that asked raises **that browser's cutoff only**, never the newest cutoff known. Otherwise one cookie stamped under a clock a year fast would push every later stamp a year ahead.
- **Point 3 is two lookups**, the user and the browser.
- **Added:** a sign-in over a different user writes the browser's cutoff too.

**Kept from "The sign-in as the primitive":** the primitive is the sign-in, one holder, until a time. No option that hands a sign-in over in a body. A program's key is a row of the application's and gives no `ctx.user`; such a request cannot change a session either. It waits until an application asks.

**Changed:**

1. **No cookie is written again by itself**, under another key or in another version. Both advisers found it: an old key's forged and backdated cookie would come back signed by the new one; and a page asked for before a sign-in would answer after it with the old identity. The old form is only read.
2. **How long, and not until when.** The developer writes a length; the server adds it to its own stamp. A time could be in the past or mix two clocks. The stamp and 30 days are checked beside it at every reading. The spelling: above.
3. **Two keys wait.** After a leak, replacing the key already does what is needed. When they are built: both verify, nothing is rewritten, and "before the change" is counted from the later of the clock and the newest stamp.
4. **A stranger's cookie has no end today** (its stamp is not checked), so version 1 is not gone after 30 days: dropping it loses strangers' baskets. Reading it stays until that is decided.
5. **Going back a release** would make everybody a stranger: the release that first reads version 2 comes before the one that writes it.
6. **Phones keep 30 days**: the application signs in again when it is opened, so only a phone unused for a month is signed out. Say that a stolen copy can do the same until a sign-out or a revoke. A year later on is possible: memory stays bounded, the table grows.

**Built together:** sign-out that ends the sign-in; the length, required; reading version 2, then writing it.
**The proof of the interface:** a passkey sign-in as a plugin with nothing changed in Kissly (proposed to the owner, not answered).

## The first design

2026-12-31. A design only; nothing built, nothing measured here.

### Recommendation

**Do not inverse it. Keep the signed cookie, unchanged, and make the server
remember sign-outs the way it already remembers revokes: a cutoff for one
user on one browser.** This is option (c) in its smallest form. The "number
of the sign-in" is already in the cookie: its visitor, its user and its
stamp. A copied cookie has the same three, so a cutoff for (user, visitor)
written at sign-out ends the copy too.

- A page costs no read and no write: two lookups in memory replace
  today's scan. A stranger and a sign-in cost no row.
- A sign-out becomes one row and one log record.
- The cookie stays 147 bytes: the upgrade signs nobody out.
- The developer writes nothing new. `session: "signOut"` ends the sign-in.

The server is already the source of truth for who is *no longer* signed
in. A table of who *is* costs a row per sign-in and a read or a large
memory per page, and ends only the 60-second clock fault beyond (c).

### Comparison

Known faults, from `cookie-findings.md`:

| Fault | (a) today | (b) rows | (c) cutoffs | (d) rows + memory |
|---|---|---|---|---|
| Sign-out leaves a copied cookie alive | stays | ended | **ended** | ended |
| A restored copy forgets later revokes | stays | stays (ended sign-ins come back) | stays (sign-outs forgotten too; today none are kept) | stays |
| Clock set back at restart, 60 s | stays | gone (no stamp) | stays, for sign-outs too | gone |

Back after a session ended elsewhere, the other tab, the waiting request
and `Secure` over plain HTTP stay in all four.

Cost. HMAC is about 5,900 instructions (`request-cost-findings.md`, after
the key fix); today's scan of 256 cutoffs is 0.2 to 0.6 µs
(`decision-sessions.md`). Everything marked "est." is an estimate.

| | (a) | (b) | (c) | (d) |
|---|---|---|---|---|
| Page, signed in | 1 HMAC, 1 scan, 0 reads | 1 point read (est. 1 to 3 µs under the held read, no lock) and still 1 HMAC unless strangers get a second cookie form | 1 HMAC, 2 hash lookups (est. under 0.1 µs), 0 reads | 1 HMAC, 1 lookup; a read when not in memory |
| Page, stranger | 1 HMAC, 0 rows | same, only if the visitor stays signed | same as (a) | same as (b) |
| Sign-in | 0 rows | 1 row, in a transaction | 0 rows (1 only when it replaces a sign-in on that browser) | 1 row |
| Sign-out | 0 writes | 1 delete | 1 upsert, 40-byte log record, takes the mutation turn | 1 delete |
| Cookie | 147 B | new format | 147 B | new format |
| Kept | users revoked in 30 days | every live sign-in | pairs signed out or revoked in 30 days | every live sign-in, twice |

At the upgrade (b) and (d) sign everyone out, or carry two formats for 30
days.

Do the old reasons against a table still hold? Half. The held read
(`decision-reads-hold.md`) took the lock out of "a read a request": it is
now a B-tree seek, not three system calls. It is still a seek on every
signed-in page, against the rule of no loss for pages; (d) removes it only
by holding every live sign-in in memory, bounded by how many people are
signed in, not how many left. "A write a sign-in" holds as before. (b) and
(d) buy one thing more: a list of devices made by the framework.

### The design

**One table replaces `framework_revoked`:**
`framework_ended (user BLOB, visitor BLOB, before_ms INTEGER, PRIMARY KEY (user, visitor))`.
A visitor of 16 zero bytes means every browser: that is today's revoke. A
cookie names nobody when `issued <= before_ms` of its (user, visitor) row
or of its (user, zero) row.

**What writes a row**, in the handle's own transaction, after its writes
and before its log entry, exactly as `revoke_write` does now:

- `signOut` with a user signed in: (that user, this visitor).
- `signIn` on a browser where a user is signed in: (the user before, this
  visitor). The cookie being replaced dies with its copies. This is all the
  rotation worth having, and it is free for an ordinary sign-in.
- `revoke`: (user, zero), as today.
- `signOut` with nobody signed in: nothing.

The cutoff, the stamp and the 30-day prune keep today's rules
(`Revocations.cutoff`, `stamp`).

**The log.** The record grows from 24 to 40 bytes (visitor added): WAL
format 4. A format 3 record is read as visitor zero. A sign-out's RESULT
has one session byte, so the entry's room must be shown by the comptime
check in `wal.zig`, not assumed.

**Memory** (`revocations.zig`, same shape, new index). A ring of the
newest 65,536 cutoffs in commit order (cutoffs only grow, so that is age
order), 40 bytes each, 2.6 MB, and an index of 131,072 places, 0.5 MB,
allocated at start. Why 65,536: a month of sign-outs for a site with
2,000 a day, for the memory of seven request slots. **At the bound** the oldest leaves and the floor rises to it, as
now: a cookie stamped after the floor is answered from memory; one at or
before it costs one point read (one statement, two seeks). The server
warns once when the floor comes inside the last 30 days: from then on old
cookies cost a read. `constants.verify` checks memory against the table,
as now.

**Start.** In one transaction: create the table, copy `framework_revoked`
into it with visitor zero, drop the old. Load the newest 65,536 and the
floor.

**Events.**

- Restart: the table is the truth; memory is rebuilt.
- Crash after the commit, before the answer: the browser still holds the
  old cookie; its next request finds it ended and rewrites it. Signed out,
  which is what was saved.
- Restored copy: sign-outs after the backup are forgotten, like revokes.
- Clock set back: same rules, same 60 s hole after a restart.
- Live pages: a sign-out already ends the visitor's streams, and a copy
  has the same visitor, so its stream ends too and reopens as nobody. A
  sign-in that replaces a user ends them the same way.
- Waiting request: keeps the identity it arrived with. Accepted before.

**The developer.** Nothing changes in a handler. One build change: a
`handle` that answers `signOut` is a write (as one that names `revoke`
is), so the build refuses it in a read operation. The guide says: sign-out ends that sign-in, revoke ends them all.

**People signed in at the upgrade** stay signed in. A cookie copied and
signed out *before* the upgrade stays valid to its 30 days: nothing was
recorded then.

**Tests.**

- Simulator (`sim_sidecar_sessions.zig`): sign in, keep the cookie, sign
  out, send the kept cookie: nobody. Also a replaced sign-in, a second
  browser of the user (still signed in), a failed transaction (still
  signed in), a restart, a stream opened by the copy.
- Fuzzer: a model of cutoffs beside `sidecar_answer_fuzz`. It keeps every
  cookie the server set and sends old ones at random; each must name whom
  the model says. A cache of 4 reaches the floor and the point read; with
  restarts and the clock stepped back.
- `replay_fuzz`: format 3 and 4 records.
- Then break each rule: no row written, visitor ignored in the check, the
  floor not raised, the stamp not past the cutoff. Each must fail a test.

**Deleted.** `framework_revoked` and the linear `find` and `oldest`; the
copied-cookie warning in the guide. Little else: this adds a column, not
a mechanism.

### Possible later, not built

- **End one device.** A project that records (user, visitor) at sign-in
  has its list of devices; `revoke` with a visitor would end one.
- **A list made by the framework** needs (b)'s rows. Not worth it alone.
- **Detecting a copied cookie** needs a write per page, or guesses that
  sign honest people out. No.

### To measure before accepting

On production's own plan, not on this computer:

1. Pages a second for a signed-in read, before and after, with the cache
   empty and full. Accept only no loss.
2. The point read below the floor, and that it runs inside the tick's held
   read (the hold begins at a handler's query today; the framework's own
   read may need to begin it).
3. A sign-out: one more write and the turn. It was free before.
4. How far stamps run ahead of the clock under a burst of sign-outs and
   sign-ins (each pair can add a millisecond); it must stay far under 60 s.

### Open questions, answered

- **Sign-in on a signed-in browser ends the old sign-in?** Yes.
- **One table or two?** One; visitor zero is "all".
- **Is 65,536 a hidden default?** No: a limit with its reasoning and a
  warning at the bound, as 256 is today. No setting.
- **Key by the cookie's MAC instead?** No. (user, visitor) is explicit and
  is what ending a device needs.
- **Sign-out without the mutation turn?** No. It is a save like any
  other; that makes it true after a crash.

## The sign-in as the primitive

2026-12-31. A design only: nothing built, nothing measured, no phone tried.
"The ruling" holds where this differs from it; this file changes none of it.

### Recommendation

**The primitive is the sign-in: the server's signed word that this holder is
this user until this time.** A holder is whatever keeps that word: a
browser or a phone's application. The cookie is only how it travels.

It is today's interface plus two small things, not a new one:

1. **A sign-in says until when**, written by the developer.
2. **The format has a version, and the server reads two keys.**

Three parts of the sketch are attacked and dropped:

- **No `to: "app"`.** A phone's application is a holder exactly as a browser
  is, and takes the sign-in from the same `Set-Cookie` line. That line is the
  one place a page's script can never read, so there is no second way to
  hand a sign-in over, and nothing for a script to ask for.
- **No kinds of holder.** Browser or phone differ only in the lifetime the
  developer wrote.
- **A program's key is not a sign-in.** It is a row of the application's.
  "A handler reads `ctx.user` and does not care which" is right for a
  phone and wrong for a key: a key that may only read would pass every
  handler that checks `ctx.user`. A key's request has no user.

Why better than "the cookie": sign-out, lifetime and key change are said
about the sign-in and its holder, and then hold for a phone with no more
code. "By visitor" in "The ruling" is "by holder"
already: a copy has the same holder id, which is why the cutoff ends it.

### 2. What the developer writes

Website and phone, the same handlers:

```ts
// sign in
return { status: "ok", session: { signIn: user_id, until: ctx.now + 30 * 86_400_000 } };
// who
ctx.user      // or null
ctx.visitor   // the holder: this browser, this phone
// sign out: this holder, and every copy of its cookie
return { status: "ok", session: "signOut" };
// end all of a user's
return { status: "ok", session: { revoke: user_id } };
// end one other holder (waits, section 8)
return { status: "ok", session: { signOut: visitor_id } };
```

- `until` is required; the refusal names the usual answer, 30 days. At most
  30 days after `ctx.now`, and after it; outside that the action fails and
  saves nothing. 30 stays the bound because the cutoffs are kept for it.
- A list of devices is the application's: a row (user, `ctx.visitor`, a
  name) written at sign-in. Ending one passes that row's visitor, after the
  handler has checked the row is the user's.
- Staying signed in past 30 days is an action that signs in again. No row
  when the user is the same one; the old cookie ends by its own `until`.

A program's key (waits, section 8):

```ts
// [prefetch] .list_reports
key: db.query("SELECT user_id, may_write FROM api_keys WHERE hash = ?1 AND ended = 0", [ctx.key]),
```

`ctx.key` is the SHA-256 of what the program sent, or null. `ctx.user` and
`ctx.visitor` are null, as for a worker's action. Ending a key, its
lifetime and what it may do are columns.

**The owner's choices.**

1. Lifetime: `until: ctx.now + ...` (my pick: a time, the same in every
   language, and what the cookie holds) or `days: 30`.
2. Ending one holder: `session: { signOut: visitor_id }` (my pick:
   `"signOut"` is then the same with this holder) or
   `session: { revoke: { visitor: visitor_id } }`.

### 3. The wire

- **Sent**: `Set-Cookie`, as today, and nowhere else: never in a body, a
  page or another header. A phone's client keeps it in its cookie store or
  sends the `Cookie` line itself. Supposed, not tried: the usual clients on
  both phones do.
- **Read**: the `Cookie` line, in `resolve_identity`, as today.
- **A key**: `Authorization: Bearer <secret>`, hashed when the request is
  parsed. The secret goes no further than the parser.
- **Both arrive**: the header decides alone, as `Sec-Fetch-Site` does. The
  cookie is not read and none is set, so a program never becomes a visitor.
  A header that is not `Bearer` and 43 characters is refused before any
  handler; it never falls back to the cookie.
- **The cross-site check does not change** and still runs first. A program
  sends neither `Origin` nor `Sec-Fetch-Site` and passes. One rule more: a
  request with `Authorization` and either of those headers is refused. A
  browser sent it, and a key does not belong in a page. No preflight is
  ever answered, so another site's script cannot send the header at all.
- **A log, a CALL and a failure record may hold** the visitor, the user and
  the key's hash. Never the cookie's value, its MAC or a key's secret.
  Headers are not in a CALL today; that stays.

### 4. The server

**Kept**: "The ruling"'s cutoffs, a row for a user or for a holder, and
nothing else. No list of sign-ins.

**A page**: one HMAC and two lookups in memory, no read, as ruled. `until`
replaces a constant in one comparison. A stranger costs no row.

**Restart, restore, clock**: as ruled. New here: a short sign-in is only as
exact as the clock. Set back ten minutes, a 15-minute sign-in lives 25.
Stated in the guide, not mended.

**Keys of years: the application's rows, not this mechanism.** Four
reasons:

1. A leaked server key would end every customer's key, and a planned
   change would need the old key kept for years.
2. Cutoffs would have to be kept for years; their bound rests on 30 days.
3. The application needs a row anyway (a name, what it may do), so it
   reads one each call whatever we do. Deleting the row ends the key.
4. Only a hash is stored. The secret is 32 random bytes, so a plain hash
   is enough, and a copied database holds nothing that can be sent.

The framework's whole part is the header and `ctx.key`. A wrong key finds
no row and writes none.

### 5. Changing the server's key

No new setting: `SECRET_KEY=<new>,<old>`. The first signs; both verify, at
most two.

- **Planned**: a cookie that verifies under the old key is written again
  under the new one in the same answer, same holder, user, stamp and
  `until`. The server keeps a fingerprint of the signing key and when it
  first saw it. The old key holds only for cookies stamped before then,
  and the server warns at start once it has been listed 30 days.
- **After a leak**: the new key alone. Everybody is signed out and every
  browser is a new visitor, since the old key can forge any holder.
  Programs' keys are untouched.

### 6. A version

`__Host-visit_id=2.<visitor>.<user>.<issued>.<until>.<mac>`, 166 bytes. The
MAC covers the version, so a cookie of one version cannot be shown as
another to lose a field.

**The rule**: a release reads the newest version and the one before, and
writes the newest. An older cookie that verifies is rewritten in the same
answer. Today's 147-byte cookie is version 1, read as `until = issued + 30
days`, and gone in 30 days by its own stamp. Nobody is signed out.

### 7. What a phone or a program gets back

The sign-in can be designed apart: it is one header line in, one out, and
says nothing of the body. Not to be closed off:

- A session change is never carried in the body.
- A client must be able to tell "your sign-in ended" and "your key was
  refused" without reading a page. The failure page's marker and the
  approved `// http` line are where that would go.

### 8. Now, later, never

**Now, with the sign-out work**, before an outside person writes
`signIn`:

- `until` required. It breaks every `signIn` written, which is cheapest
  today.
- Cookie version 2, and version 1 read for 30 days.
- Two keys in `SECRET_KEY`.
- "The ruling"'s table and tests as they are.
- A guide page: a phone's application signs in as a browser does.

**Waits**, each for an application that asks, by the bar for a new
primitive. None changes anything stored:

- `{ signOut: visitor_id }`: one more session byte.
- `ctx.key` and the header: 32 bytes more in a CALL's context. One hard
  part is known: the secret must reach the customer's page without
  entering a record, and `ctx.random` is derived from a seed the record
  holds. The server must make it. Not designed.
- More than 30 days: one number, and the cutoffs' bound with it.

**Never**: a sign-in in a body; kinds of holder; what a holder may do,
inside the sign-in; a list of sign-ins; renewal on use; a second token
that renews the first.

**Webhooks** are the same family and stay apart. A service's signed call
and a program's key are both a call with no visitor and no user, checked
by the server before any handler, whose secret no handler sees. A
`// signed` route reads no key.

### 9. Three applications on paper

**A shop, website and phone.** The same handlers serve both. The basket
kept by `ctx.visitor` works on the phone before sign-in and moves to the
account as on the site. Awkward: the phone gets HTML; a phone unused for
30 days signs in again; ending one lost phone waits, and until then only
`revoke` does it, which ends them all.

**A tool with keys that may only read.** A table of hashes with
`may_write`; every action for programs reads the row and decides. Awkward:
it cannot be built safely today at all, since a key in the address or the
body lands in the records. This is the application that would ask for
`ctx.key`. The answer is still HTML.

**A bank.** `until: ctx.now + 15 * 60_000`. The password again is a row of
its own (user, visitor, when), written when the password is checked and
read by the transfer. Awkward: a bank means 15 minutes since the last use,
and that needs a new sign-in in every action that saves, a cookie each
time; a page that only reads cannot extend it. And the clock, above.

### 10. Tests and attacks

**Simulator**: cookies of both versions; `until` at its edge, past it, and
out of bounds; two keys, the rewrite, and an old-key cookie stamped after
the change.

**Fuzzer**: "The ruling"'s model of who should be signed in, given `until`
and the keys. It keeps every cookie the server ever set, sends old ones,
edits a version or a field, and changes the key at a restart. Each cookie
must name whom the model says. Then each rule is broken to see a test
notice.

**Attacks tried on this design:**

| Attack | What it changed |
|---|---|
| A key that may only read meets a handler that checks `ctx.user` | A key is not a sign-in; its request has no user |
| A page's script asks an action to hand it a sign-in | `to: "app"` dropped; `Set-Cookie` is the only way out |
| The server's key leaks or changes, with keys of years signed by it | Keys are hashed rows |
| A version 2 cookie shown as version 1 to lose its 15 minutes | The MAC covers the version |
| A handler writes an `until` of years, or one in the past | Bounded; the action fails |
| A program's client also holds a visitor's cookie | The header decides alone; no cookie read or set |
| The old key is left listed, then leaks | It holds only for stamps before the change; a warning at 30 days |
