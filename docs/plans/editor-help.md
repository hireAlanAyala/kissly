# Help in the editor

Meant to be done some day, and not soon (owner, 2026-12-30): it makes
writing code by hand easier, and writing code by hand is rare. Nothing is
built, and it has no place in the order (`mvp-map.md`).

## Today

- **The build's errors have a place an editor can read**:
  `error[kind]: title`, then `--> path:line:column`
  (`../guide/build-errors.md`).
- **A test that fails in `check` has the same place**, under a first line of
  its own: `failed: <the test's name>` (`../guide/testing-check.md`).
- Both are read in a terminal. No editor is told of them.

## What it gives

The order is proposed; the owner has not ruled on it.

- [ ] 1. **Errors on save, in the editor**: the line underlined, the message
  beside it, and a key that goes to the next. No language server is needed, as
  the place is printed already: a small Lua file for Neovim, a problem matcher
  for VS Code.
- [ ] 2. **A language server, only if it is still wanted after that.** What it
  alone gives: errors while typing, completions (a query's columns, a handle's
  statuses), and what a name is when the cursor is on it.

The first fits how the build works: it reads the whole project each time, so
on save and not at each key.

## Open

- What the editor runs on a save: a `build` of its own, or the `dev` that is
  running and has built already.
- Who keeps the two files: Kissly, or a page of the guide that shows them.

## What was said before

A language server was dropped on 2026-12-23 as "not a cost worth designing for"
(`ideas-kept-and-dropped.md`), and its design of April is in `todo.md`, "Kissly
LSP". Both stand as they were written. What is new is that the owner means to
give this help, with no date.
