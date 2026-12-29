# Kissly on machines that never saw it

The owner, 2026-12-28: before anyone else runs it, Kissly runs on brand new
machines and is put live on a production server without obvious problems.

**Round 1, 2026-12-28**, five rented machines, the guide followed word for word.
A stranger who has the program does reach a live site with a certificate. No
answered save was lost by four kills under load, a reboot, a full disk, an update
with a changed table, or a restore on a new machine. A simulated power cut
lost the last second, as the guide says.

| Found | How bad | State |
|---|---|---|
| Nothing says where to get the program | stops you | built, waits for the first release (`../internal/decision-install.md`) |
| The first build on 1 GB without swap is killed, or hangs the machine, without a word | stops you | being mended |
| Ubuntu's own Caddy is old and loses saves it held while a crashed server restarts | loses a request | being mended, in the guide |
| A version whose handlers do not load: the reason comes 30 seconds late | costs time | being mended |
| The first run takes 4 to 5 minutes on a cheap machine, in silence; the guide says about one | costs time | being mended |
| The system's own Node is too old, and a deployed server does not say so | costs time | being mended |
| Restoring on a new machine, and going back after a failed migration: the guide misleads | costs time | being mended |
| The program holds its builder's folder and user name | small, but not to be handed out | being mended |
| Smaller ones in the guide and in words | small | being mended |

**Round 2** goes through the same list once the mends are in, with nothing
asked, and must have no finding that stops, loses or misleads. Not tried yet: ARM;
other systems on their own kernel; files in a bucket.

## What lies behind them

The owner, 2026-12-28: is there a fix from first principles, or are these
separate problems? Are we missing primitives? A design session's answer, its
main claim checked in the code: **no single fault, and no missing primitive.**
Four causes hold thirteen of the sixteen findings.

| Cause | What removes it | State |
|---|---|---|
| The guide was true only on the machine it was written on | The deployment page is a test: its commands are taken out of the page and run on a new 1 GB machine while people save. It types nothing that is not in a command of the page, and its times are the ones the guide quotes | next |
| **A start changes the database before it knows that the rest will work.** The migrations run before the handlers are loaded, so a new version with a new table and a missing key leaves a site down that only a restored backup brings back. Nobody has met it yet | Another order inside `start`: everything that can refuse comes first, then the migration, then the first visitor. Then one sentence is true: a start that failed changed nothing, point the link back | building |
| What a command needs is found out by something else failing: the kernel, node, 47 seconds of compiling | One rule: a command checks what it needs before it downloads, compiles or changes anything, and refuses in its own words. Machines that each lack one thing hold it, in the same test | designed, `start-checks.md`; built after the start's order |
| There is no release yet: no address, no version, the builder's folder inside | A release script, and one that installs what it makes | built; the owner says when |

**Before anyone else runs it** (owner, 2026-12-28, open to all of these): the first
three above, and **a stop that finishes the requests it holds**, for at most five
seconds. An update cut off four saves; they may have been saved, and nobody was told.
The rule, from the TigerBeetle adviser: *a stop may give answers, never safety.*
It writes nothing a crash would not, leaves no mark, and waits for no worker; a
crash stays what is tested. Building, after the start's order.

**An open gap: nothing says which keys a project needs** (owner, 2026-12-28).
A worker reads a service's key from `process.env`. Where the key is missing, the
site starts, takes visitors, and fails at the first payment or mail. Only a
developer who thought of it, and wrote a check that runs when the file is loaded,
learns it at the start, one key at a time.

- [ ] The guide shows three lines for the top of a handler file, which name
  every missing key at once. They are enough once the handlers are loaded before a
  table is changed (the start's order, being built): a start that lacks a key then
  changes nothing. `start-checks.md`, delivery 5.

A declared list, `needs = CARD_KEY, MAIL_KEY` in `.framework`, would be a little
better and waits: no application has met the mistake
(`../internal/decision-new-primitives.md`). The design: `start-checks.md`.

It needs no new primitive for settings. `.framework` is the one for the whole
project, and there are four places in all:

| What is set | Where |
|---|---|
| True of the whole project | `.framework`: `version`, `data`, `body_max`, `failures_max` |
| True of one action | beside the action: `// timeout 30s`, `// every 1m` |
| Other on each server | the start command: address, port, folder of the data |
| Secret | the environment |

A rule of the business is not a setting: how many tries a card has is a constant
in the code, or a row, where tests and asserts reach it. The upload limits of
files kept for good, which a site's owner may change, still need a place.

**Weighed, and waiting:**

- `kissly try --data=<folder>`: a new version's migrations tried on a copy of the
  site's own rows, before anything is stopped. It would find the one thing the
  new order cannot: a migration that fails on real rows, or takes minutes. A new
  word, for a mistake no application has met yet: after experiment 4, with
  the owner.

**Not to be built:** a new version started beside the old one that then takes over.
It sounds like the answer and is not: one server holds a database, the
migration has to run again on the real rows with the old one stopped, and the
handlers' keys are only in the system's service. Nor a proxy of our own, nor files for
systemd written by a command: those the guide has worked as written.
