# Errors that stay clear: the order of work

The rules, the shape and the reasons: `../internal/decision-error-messages.md`.
Counted on 2026-12-27: 1,409 texts can reach a developer. The build's 319
are named and their words are kept. Of the other 1,090, a test reads 200
whole, 288 in part and 602 not at all.

Each step is worth having alone. The false ones first, then the lost, then
what keeps the rest from growing. The old texts are changed as their code
is worked on, not in one sweep.

- [x] 1. **Nothing false, nothing lost.**
  - A save that fails is told by SQLite's own code: a rule of the table, a
    wrong name, a locked database, a full disk.
  - A worker's failed query carries its reason to the worker, the record
    and the failure action.
  - A route that gives nothing usable is said, its three causes apart. What
    a visitor can cause at will (null, an id that is none) is recorded only
    where every CALL is, and its log lines are bounded.
  - A log line about a request or a worker begins with its reference and
    names its action.
  - It is one change of the protocol: the class of a failure, its place
    and its text, with sizes, and the shared test vectors.
- [x] 2. **The one shape**, printed by one function for each kind:
  - A start's names are in `src/dte/start_error.zig`, a command's in
    `src/command_error.zig`, the flags' in `stdx/flags.zig`. The words stay
    where the error is raised; their order, and that there is a `help`, is
    checked as they are compiled (`stdx/error_shape.zig`).
  - A failed request's causes have their table,
    `src/dte/failure_words.zig`: the log's line, the development
    page, `failures`, `check` and the guide's list ("Every cause") are
    written from it, and `docs-check` holds the guide to it.
  - What the commands refuse with, whole, is one file to read:
    `src/testdata/command_errors.txt`.
  - The words of every one, those that need a broken machine too, are in
    `src/testdata/error_texts.txt`: a changed wording is a changed line of
    it. That such an error is written when it should be has no test for
    each: step 5.
  - Not in the shape yet, each seldom seen: `benchmark`, the log's own
    tool (`replay.zig`), what a process of the handlers says when its
    environment was cleared, and a promise left behind (`left.ts`).
- [x] 3. **The line of a failed save**, from the build's list
  (`src/dte/write_places.zig`):
  - The text the SDK sends is byte for byte the one the build read: SQL
    that is not one whole literal in the handle is refused
    (`sql_not_literal`, `db_not_called`), and a template over several
    lines, an escape and a `$name` are read as the language reads them.
  - The list lies in the copy of the handlers that runs, and not in the
    project file as first planned: that is compiled into the server, so a
    line added to a handler would have compiled the server again, where
    `dev` replaces the handlers' process in a second.
  - It is looked in by the action and the SQL. The same SQL twice in one
    handle is two places, and both are said; in two actions each has its
    own.
  - Every rule is checked at its own write: the build refuses a foreign
    key checked at the commit (`foreign_key_deferred`).
- [ ] 4. **The names raised in tests**, the gate, and the count of texts
  without a name that may only fall. It finds the examples written by hand
  that no check produces.
  - Done, 2026-12-30: the build's names that no test caused have each a
    project, or a file, that makes them (`project_tests_mistakes.zig`,
    `annotation_scanner_test.zig`). The six reasons a `prefetch` is refused
    (`prefetch_*`) are tested by the check's own error, not by their name.
  - Done, 2027-01-01: the count, file by file, in
    `src/testdata/error_texts_unnamed.txt`. A text more is refused, and
    one fewer is written down. It began at 574, log lines and every text a
    TypeScript error is made with among them.
  - Left: the count itself, which falls as the code is worked on.
- [ ] 5. **Outside failures**: the list, then the loop that fails the first
  operation, the second, and so on, for storage and for the handlers'
  processes. With the disk: `../internal/decision-database.md`, "A server that takes no saves".
- [ ] 6. **Somebody with the guide alone runs a site** and breaks it.

Needing no test of their own words: assertions and panics (ours, and they
say so), answers no correct SDK can give and hand-edited recorded calls (a
name for each class, held by the fuzzers), compile errors of Zig handlers.
About 250 of the 602.

Later, if it is asked for: a page's failing script reported in production.

## Known, and still unclear

What is left of the 114, 2026-12-27. A line goes when its test is there.

Step 1 is done, and these are left of what it met:
- A route that turned a request away: no line of the `return`.
- A save that breaks a rule of a table: not the values.
- A handler that loops for ever is recorded as the surroundings' fault.
- A worker past its `// timeout`: how long it waited is said, not its
  line. Node does not say which `await` a function stands at, and the
  error that the signal gives has no line of the worker's. The line of its
  last `db.query` could be kept, at the cost of a stack taken at each.

In the build: a `db.query` given to a function that uses it as a list
fails at its first run, which names the cure.

Under `dev`: a failed `assert` is said by the server that stops, and by
`dev`, which says that it stopped.

Met by making a newcomer's mistakes in a new project of each language,
2027-01-01:
- A brace that is not closed: the error is at the end of the file, and
  does not name the brace that was opened.
- A misspelt variable or a missing import in TypeScript builds, and is
  said at the first visit. `npx tsc --noEmit` says it before.

What the build still lets through, every check that reads TypeScript alone
looked at, 2027-01-01. The others of them are held by Zig's compiler, by
the adapter's types, or now by the build (`annotation_native_sql.zig`,
`annotation_zig_outside.zig`):
- In every language: a `let` or a `var` at the top of a file, which a
  lifecycle reads and another wrote. Room for a page's text is one too, and
  right, so it is not refused
  (`../internal/decision-handler-determinism.md`, "Not caught").
- In Zig and Rust: SQL that is a constant of another file is not held to the
  tables. TypeScript's `sql_not_literal` refuses it.
- In Rust: a call that a helper makes is not read. In Zig it is
  (`annotation_zig_helpers.zig`), but for SQL the helper is given
  (`todo.md`, "Zig: SQL that no one file writes out").
- In Zig and Rust: the line of a write that failed is not said
  (`annotation_write_places.zig` reads TypeScript), and the audit does not
  list a status that saves (`statuses_kept`).
- In Rust: how many values a call gives, and the clock, randomness, a wait
  and the disk in a handler's own code.

Left as they are, being rare or the language's: a misspelt field of
`data` (types), `undefined` written into a page, a script from another
site, an `await` at the top of a file that never ends, a byte order mark
in a test.
