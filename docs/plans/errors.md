# Errors that stay clear: the order of work

The rules, the shape and the reasons: `../internal/decision-error-messages.md`.
Counted on 2026-12-27: 1,409 texts can reach a developer. The build's 319
are named and their words are kept. Of the other 1,090, a test reads 200
whole, 288 in part and 602 not at all.

Each step is worth having alone. The false ones first, then the lost, then
what keeps the rest from growing. The old texts are changed as their code
is worked on, not in one sweep.

- [ ] 1. **Nothing false, nothing lost.**
  - A save that fails is told by SQLite's own code: a rule of the table, a
    wrong name, a locked database, a full disk. Today all four get the
    advice about constraints.
  - A worker's failed query carries its reason to the worker, the record
    and the failure action. Today it is in a log line that names nothing.
  - A route that gives nothing usable is recorded, its three causes apart.
  - A log line about a request or a worker begins with its reference and
    names its action.
  - It is one change of the protocol: the class of a failure, its place
    and its text, with sizes, and the shared test vectors.
- [ ] 2. **The one shape**, printed by one function for each kind: starts,
  commands, `check`, the development page, the log's line. The failed
  request's causes get their table, and the guide its list from it (17 of
  29 are missing).
- [ ] 3. **The line of a failed save**, from the build's map.
- [ ] 4. **The names raised in tests**, the gate, and the count of texts
  without a name that may only fall. It finds the 7 of the build's that no
  test causes, and the examples written by hand that no check produces.
- [ ] 5. **Outside failures**: the list, then the loop that fails the first
  operation, the second, and so on, for storage and for the handlers'
  processes. With the disk's part of `keep-the-data.md`, step 5.
- [ ] 6. **Somebody with the guide alone runs a site** and breaks it.

Needing no test of their own words: assertions and panics (ours, and they
say so), answers no correct SDK can give and hand-edited recorded calls (a
name for each class, held by the fuzzers), compile errors of Zig handlers.
About 250 of the 602.

Later, if it is asked for: a page's failing script reported in production.

## Known, and still unclear

What is left of the 114, 2026-12-27. A line goes when its test is there.

With step 1:
- `schema reset` that cannot delete a file does not say that the log is
  already emptied. It is about data, so it goes first.
- "Its route returned null", one text for three causes, with no line.
- A worker's failed query: the reason is in another line of the log.
- A save that breaks a rule of a table: no line of the `db.execute`
  (step 3), and not the values.
- A handler that loops for ever is recorded as the surroundings' fault.
- A worker past its `// timeout`: not how long it waited, nor its line.
- A refused start does not say that nothing was changed.

In the build: `db.query` for a list passes, and fails at its first run; a
button that calls a function no script has, a misspelt event, a signal no
page has; an action's name with a space is read as a shorter name.

In `check`: what a handler prints is not shown; the place of a wrong
ending or an unquoted value is the line after it or the whole body; the
help names actions the project does not have; no cure for each of `NULL`,
a time, a date and money; a test file with a misspelt ending is passed
over without a word.

Under `dev`: one failure is said two or three times.

Left as they are, being rare or the language's: a misspelt field of
`data` (types), `undefined` written into a page, a script from another
site, an `await` at the top of a file that never ends, a byte order mark
in a test.
