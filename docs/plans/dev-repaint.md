# `dev` repaints the open page

On the map before the first outside person (owner, 2026-12-30). Nothing is
built. A web developer expects a save to show in the browser by itself, and
today it does not.

## Today

- **Markup.** The body of a handler is served again about a second after the
  save, and `dev` says `rebuilt`. An open page changes only when it is reloaded
  by hand. A `// live` page is sent the new version by itself
  (`../guide/live-partial-updates.md`).
- **A stylesheet.** The files of `assets/` are compiled into the server
  (`../guide/assets.md`), so a changed colour compiles it again: a few seconds.
- **A live page keeps its old stylesheet**: an update changes the body and the
  title, and leaves the rest of `<head>` (`documentApply`,
  `packages/client/src/engine.js`).
- Between the save and `rebuilt`, a page opened is the failure page.

## What it gives

- [ ] **Open pages are repainted after each save.** Typed text, focus and
  scroll positions are kept, as a live update keeps them.
- [ ] **A changed stylesheet is swapped in place**, on every open page, and the
  server is not compiled for it.

Nothing new to write: no word in a handler, no setting. A site that is shipped
does none of this, and serves its files from the server as before.

## Decided (owner, 2026-12-30)

- A page whose own scripts changed waits, and says so, when something is typed in
  it. With nothing typed it loads again.
- Build errors stay in the terminal: on the page they would show code to whoever
  can open it.
- A page with no code for the browser is not repainted, and `dev` says so once at
  its start.

It is being built. A repaint sends one GET of the page's own address and nothing
else, so no save is ever sent twice.
