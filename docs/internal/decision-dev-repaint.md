# `kissly dev` repaints the open pages

**After each save every open page is drawn again, and what was typed, the focus and the
scroll position stay. A changed stylesheet is swapped in place, and the server is not
compiled for it.** Owner, 2026-12-30: before the first outside person, as a web
developer expects a save to show by itself. Built. For users:
`../guide/build-dev-deploy.md`, "Develop".

Before it, an open page changed only when it was reloaded by hand, a changed colour
compiled the server again, and a live page kept its old stylesheet.

## Decided (owner, 2026-12-30)

- **A page whose own scripts changed waits, and says so, when something is typed in
  it.** With nothing typed it loads again.
- **Build errors stay in the terminal.** On the page they would show code to whoever
  can open it.
- **A page with no code for the browser is not repainted**, and `dev` says so once at
  its start.
- **Nothing to write**: no word in a handler, no setting. A shipped site does none of it.
- **A repaint sends one GET of the page's own address and nothing else**, so no save is
  ever sent twice.

How it works: the tops of `packages/client/src/repaint.js`,
`src/dte/server_changes.zig` and `src/dte/server_dev_files.zig`.

## Left out

- **Attributes of `<html>` that a save changed are not drawn.** A page's own code often
  sets them (a theme), and drawing would undo it. The guide says to reload.
- **A stylesheet moved to the other side of a `<style>`** is put beside the other
  stylesheets. It is looks only, and a reload shows it.
- **Handlers started again with the same bytes are no news.** A page that became the
  failure page because another request ended the process stays it until the next change.

What may still be mended is in `../plans/roadmap.md`, "Small things".
