# `dev` repaints the open page

On the map before the first outside person (owner, 2026-12-30). Built.
A web developer expects a save to show in the browser by itself. For users:
`../guide/build-dev-deploy.md`, "Develop".

## Before it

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

- [x] **Open pages are repainted after each save.** Typed text, focus and
  scroll positions are kept, as a live update keeps them.
- [x] **A changed stylesheet is swapped in place**, on every open page, and the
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

Built since. A repaint sends one GET of the page's own address and nothing
else, so no save is ever sent twice. How it works: the tops of
`packages/client/src/repaint.js`, `src/dte/server_changes.zig` and
`src/dte/server_dev_files.zig`.

## Open

- [ ] A page opened before `rebuilt` is the failure page, which loads the page
  by itself after it. Better, and left out: in `dev` the request waits for the
  process being started, as it does for one that is connecting already (one
  condition in `src/dte/server.zig`).
- [ ] The answer of a form sent without an action has no script of the
  engine's, so it is neither drawn again nor says that it is not.
- [ ] Attributes of `<html>` that a save changed are not drawn: a page's own
  code often sets them (a theme), and drawing would undo it. The guide says to
  reload.
- [ ] A stylesheet moved to the other side of a `<style>` is put beside the
  other stylesheets. It is looks only, and a reload shows it.
- [ ] Handlers started again with the same bytes are no news. A page
  that became the failure page because another request ended the process stays
  it until the next change, or a reload.
- [ ] A live page's body is its stream's to draw, which keeps neither an open
  dialog nor what was typed into an element edited in place, on a shipped site
  as well. Found by reading; to be tried and mended in the engine.
