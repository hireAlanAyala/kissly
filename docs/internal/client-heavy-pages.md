# Pages that do a lot in the browser: what we found

On 2026-12-27 three pages were built to strain the browser's side: a
table edited like a spreadsheet, a board whose cards are dragged, and a
drawing. They used only what every page has: signals, `{{ }}`, handlers,
`action.<name>` and plain JavaScript. No live pages, and no new
primitive. This page says where that was good, and where it was not.

Why it matters: the browser's side was made as an answer to React, where
the same data lives in several places, a change draws everything again,
and effects and hooks are written to bring the copies back in line. We
want simple and correct.

## The verdict

**What happens under the hand is simple. What happens while a save is on
its way is not yet.**

Moving, typing, selecting and drawing were ordinary code: an event sets a
signal, the page shows it. All three pages also needed the same thing we
do not give: a list of what is not saved, sent in order, with a mark on
each and a way back when it fails. Each page wrote its own, 15 to 30
lines, and each first got it wrong. That part is a copy of data kept in
line by hand, which is what we set out to remove.

It is one place, with one cause, and not spread through the page.

## What of React's trouble was gone

- **No effects.** None of the three pages has code that runs because
  some data changed, to change other data. There is nowhere to write it.
- **No drawing again to think about.** A drag changes one signal, and the
  text and attributes that read it follow. Nobody had to stop a page from
  drawing too much: 200 rows and 60 cards kept up as they were first
  written, 4 to 17 ms from hand to screen.
- **No stale values.** A handler reads a signal as it is now, also after
  an `await`.
- **One owner for each thing.** The server has what is saved. A signal
  has what is not saved yet, or what only this page knows. The rules (a
  full column, a wrong number, somebody else's change) are in the handler
  only, and the page shows what it answered.

## Where it falls short

Worst first. "Mend" is ours to do; "teach" is for the guide and recipes.

| # | What | What a page has to do today | What we do about it |
|---|---|---|---|
| 1 | A save that failed looks saved: the call ends as if all went well when the framework could not do it | A signal every render sets, emptied before each call and looked at after it | Mend: such a call goes to `catch` (being built) |
| 2 | No answer comes, and the page says "Saving" for good | A `catch`, which the guide does not mention | Mend: a notice of ours when the page does not catch it (being built) |
| 3 | Answers that arrive in another order leave an older value on the page | Send one save at a time from a list of its own: six quick moves took 3.7 s at 300 ms each way | To be designed: a page's saves are done and shown in the order they were made. Until then, teach |
| 4 | A signal holds one text, number or yes/no, and what is not saved is a list | Keep it as JSON text: `JSON.parse` and `JSON.stringify` 9 to 12 times a page. Searching that text for an id marked the wrong card | Look again after 1 and 3, which may take away the need. The rule for signals stays until then |
| 5 | A cell typed in again while its first save is away loses the new text, when the answer draws that cell's input | One editor over the table, outside what any answer draws | Teach |
| 6 | One "saving" signal cannot stand for two saves | A list | Teach; goes with 4 |
| 7 | A signal cannot move a card to another list | Six lines of plain JavaScript | Nothing: that is what plain JavaScript is for |
| 8 | A moved card loses the focus when the answer sends the two lists apart | Send the element round both | Teach |
| 9 | A page's own script grows long, 70 to 150 lines, as one text, and `check` does not run it | Try it in a browser | Page tests, on the map |

About 1 to 3: with a call that fails honestly, and saves kept in order by
the framework, the part each page got wrong would shrink to a mark set
before the call and cleared after it. That is what we expect, not what we
have seen: the three pages are to be written again when both are built,
and the lines and the mistakes counted.

## What a recipe has to teach

One recipe, "Where to keep state", can carry nearly all of it:

1. Saved things are the server's. A signal holds only what is not saved
   yet, or what only this page knows.
2. Show a change at once with a signal, and let the server's answer
   replace it.
3. What to do when it fails: keep what the person typed, say so where
   they look, and offer to send it again.
4. Do not put what is being typed inside what an answer draws.

## What this does not show

- One agent built the pages, reading our design notes and the engine
  where the guide fell short. Nobody new to Kissly has tried.
- They were not built in React beside it. The comparison with Next.js is
  on the map, and it is what would show whether we did better.
- Two people on one page see each other's changes only when they save or
  load again. Live pages were left out on purpose.

The pages, the checks and the pictures:
`/mnt/ssd/replaceable/kissly-ui-trial`. What each finding asks of us is
ticked off in `docs/plans/mvp-2.md`, "The interface trial".
