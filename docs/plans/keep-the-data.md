# Keep the data

Decided 2026-12-27, after a trial of running an application on a clean
machine lost saves in five ways (`mvp-2.md`). A design, and two reviewers
who had only the question. What is built is ticked under "Order".

## What every rule rests on

1. A request that succeeds pays nothing. The checks run on the tick, once
   a second, at a start, or when something has failed.
2. Nobody needs to know which files there are. No message says to delete,
   move or copy one of the database's files. Our own advice lost rows.
3. A server that cannot keep its word stops giving it.
4. After trouble a start refuses, says why, and names one command.

## The rules

**A start never makes a database.** `kissly create <folder>` makes one,
once, and refuses a folder that holds one. `start` only opens. So a
deleted database, a volume that was not mounted and a path typed wrong are
all a refusal, and not a new empty shop. TigerBeetle has the same two
steps, `format` and `start`. `dev` makes its own: it is there to be thrown
away.

**The framework names the files; the person names the place.**
`start --data=<folder>` takes the place of `--db=<file>`. It is required
and has no default: which disk, and what is backed up, is a question a
business has, and a default is silently wrong in a container. Refused: a
folder inside the project (a deployment replaces it), a network or memory
file system, a folder or file that belongs to another user. Files are
readable by their owner alone.

**One server for one database, by any name.** The lock is on the
database's own file, taken before SQLite opens it and never closed, since
closing it would drop SQLite's locks. Links, mounts and two containers on
one volume reach the same file. A file with a second hard link is refused:
each name would have its own `-wal`.

**The server checks that its files are still where it opened them**, once
a tick. When the database, its `-wal` or its `-shm` is gone or is another
file, the server answers nothing more and sends no worker, writes the
database out of what it still holds open into a new file, syncs it, and
only then exits. Exiting before would destroy the only copy. If it cannot
write the copy it stays up, refuses, says why, and tries again. The next
start refuses and names `restore` with that file. A database that became
smaller was written over in place: there is no true copy to save; the
server exits, and the start names the last backup.

**Two commands.** `kissly backup --data=<folder> <file>`: one file, whether the server
runs or not, one moment, checked and synced before it has its name, never
over another file. `kissly restore --as=<site|trial> --data=<folder> <file>`:
takes the lock, checks the file, moves what is there aside together, deletes nothing. It refuses a
file that is damaged or not ours, migrations newer than the build, and too
little room. Stopped half way, the next start says so and names it again.
With unfinished workers in the backup it refuses until told
`--workers=run` or `--workers=drop`, and says how many: work done since
the backup looks unfinished in it, and running it again could charge a
card twice. A copy for testing is a restore with `drop`. (That option
comes with the workers' rows, `workers-places-and-lost-work.md`; before
them a restore runs none.)

**A disk that is nearly full.** Under 64 MB free a start is refused, and a
running server refuses saves and answers reads; it takes saves again at
128 MB. The failure record is kept only if that much is left after it, and
a reservation that fails gives back what it took.

**The clock.** When the last save is more than an hour ahead of the clock,
at a start or while running, saves stop, with both times shown. Either the
clock is set, or a person says it is right:
`start --clock-is-right=<today>`, which holds for that day only, so that
it cannot stay in a service file.

**What SQLite says.** Full, locked by another program (named), not
writable, damaged, not a database, and any other fault of the disk are six
causes with six texts. None is put down to the handler's SQL. The wait for
another program's lock stays one second, and only the first save waits it:
two ticks refused honest saves (below).

## Where the reviewers differed, and what was chosen

- **After the files are gone, go on answering reads?** The design said
  yes, both reviewers no. No: it is one state less, and a site that is
  down is noticed.
- **A default place under `/var/lib`?** Both reviewers wanted one. It
  needs root, and in a container it is lost with the container. Required
  instead; the guide and the examples use `/var/lib/<name>`.
- **The backup as a rewrite (`VACUUM INTO`) or SQLite's own backup?** Its
  own, in one step: one moment, and saves go on beside it.
- **Hold the old time when the clock jumps ahead?** One reviewer: yes. No:
  a machine that was paused jumps ahead and is right, and is the common
  case. The jump is written to the log.
- **The last save's time in the database?** Decided the same day: as a
  bound that few saves move, when the server's log goes
  (`one-durable-thing.md`). Until then it is read from the log.

## What stays possible

A process killed before the copy is written. A database written over by a
file as large, between two ticks. Two machines on one shared disk that we
do not know as one. Rows already saved with a wrong time. Everything since
the last backup, when the disk itself is lost.

## Order

- [x] 1. Our own harm: no advice to delete a file, the causes told apart
  at a start, a failed reservation gives back what it took.
- [x] 2. `create`, `start --data`, the places refused.
- [x] 3. The lock on the database's file; hard links refused.
- [x] 4. The check each tick, and the copy; with it `backup` and
  `restore`.
- [x] 5. The floor of free space, and the causes, while running.
- [x] 6. The clock.

Each is tested by doing the harm to a real server: delete, rename, write
over, fill, lock, and kill at every step of the copy and of a restore.
Then every save that was answered "saved" is in a file the next start
names.

To be tried before it is relied on: `flock` beside SQLite's locks on
btrfs, xfs and overlayfs.

Tried with step 4 (2026-12-27):

- **How surely an overwrite in place is seen**: always when the new file
  is smaller; else by luck (`decision-database.md`, "A server that lost
  its files").
- **A start cannot tell a database copied beside an old `-wal`.** The
  cure is that nobody copies: `restore`.
- **Two ticks for another program's lock do refuse saves during an honest
  short write.** With the sqlite3 tool writing beside a server on an SSD:
  1 row, 100 times: 7 of 52 saves refused; 200,000 rows, 5 times: 12 of
  95. With one second none was refused, and the
  longest save took 179 to 504 ms. Weighed in step 5: one second, waited
  once (`decision-database.md`, "A server that takes no saves").
- **A backup in one step under saves without pause** refuses none and
  slows none; the `-wal` grew to 29 MB while 864 MB were read.
