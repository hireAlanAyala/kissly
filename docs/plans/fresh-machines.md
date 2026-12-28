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
| Nothing says where to get the program | stops you | with the first release, put off by the owner |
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

## What may lie behind them

The owner, 2026-12-28: is there a fix from first principles, or are these
separate problems? Are we missing primitives? A design session is on it. The
first reading, not yet tested:

| Cause | What it would explain |
|---|---|
| The old version is stopped before the new one is proven | handlers that do not load, a failed migration, part of an update's wait |
| What is known is said late, or not at all | the 30 seconds, the silent first build, the build that is killed |
| The guide has a person put together parts that nobody checks | Node, the proxy, the firewall, permissions |
| Nobody runs the guide's own commands, as its code examples are run | the commands that simply fail |

If a word is missing it is the first: a new version proven beside the running
one before it takes over, so that a bad one is an update refused and not a site
that is down. Held to `../internal/decision-new-primitives.md`. A new word goes to
the owner first. The mends above do not wait for this.
