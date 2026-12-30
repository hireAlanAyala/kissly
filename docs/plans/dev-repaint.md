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

## Open

- How it is built.
- A save that changes a page's own scripts: today such a page says that it is
  out of date, and has to be loaded again.
- Whether a page opened before `rebuilt` waits for it, in place of failing.
