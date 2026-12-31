# When a new primitive is worth adding

Owner, 2026-12-28: "If we get more primitives suggested, make sure it's much
better than any existing primitive could do, and leads to more correct."

A primitive here is anything a developer learns by name: a word of the test
language, a call in a handler or on a page, an annotation, a command, a flag.

**A new one is proposed only when both hold:**

1. **What exists cannot do it, or does it much worse.** The proposal shows the
   best version written with what is there, beside the new one. A little
   shorter is not much better.
2. **Applications become more correct by it.** The proposal names a mistake
   that reached an application, and shows that the new primitive prevents,
   stops, finds or says it, where the version with what exists did not.

When only one holds, it is written down with the case that asked for it, and
waits for an experiment to ask again. Convenience alone is never enough: each
word costs every reader, every adapter and every page of the guide.

It is then shown to the owner before it is built, as all syntax is.

## Judged by it

| Suggested | Verdict |
|---|---|
| A test makes a cron late, `runs 20s late` | Built. Nothing could put one cron behind another, and a mistake that needs it was in an application |
| Tests open a page and click | Built. A page's script ran in no test; a price was sent in pence for pounds |
| Delete a stored file | Passes the first: nothing can. To be proposed before files are kept for good |
| `ends returned`, for a worker that names no action | Waits. It saves lines, and no mistake is known that it would show |
| What a press sent, choosing a file, checkboxes, Enter, a stale page, in page tests | Wait, with their cases in `docs/plans/page-tests.md` |
| Steps a developer defines in code | No. A step whose meaning is code can be wrong itself, and `check` cannot send, shorten or read what it does not know |
| What touches what, on the command line (`kissly touches`) | No (owner, 2026-12-31). `grep` alone found all eight mistakes of its trial (`docs/plans/copies-that-must-agree.md`) |
| `reads` lines in `audit.txt` | Built, as **an exception** (owner, 2026-12-31). It passes the first: who reads a column through `SELECT *`, a view or a foreign key, no search for its name shows. It does not pass the second: nobody could name a mistake they would have stopped. Made because the code map needs them, and because they are the missing half of `writes`. No reason for the next one to skip the second |
| Data that a status carries from `handle` to its page (`facts`) | Waits (owner, 2026-12-31). A shared function does it, and no page was found that showed something wrong. The shape is in `decision-escape-hatches.md` |
| Anything a phase puts on `ctx` for a later one | No (owner, 2026-12-31). Nobody could list what is in it |

Words of the test format are held to one rule more: `decision-test-format.md`.
