# How the Kissly docs are split (internal, not built into the site)

The docs have four families written by hand, and a fifth written from the code. `site/build.py`'s GROUPS list sets which page goes where.

## Fast track
High level. Hooks the reader and gives them enough value to stay. Short pages, read in order, the why and a gist of the how.
Pages: Why Kissly, Actions, The page, Constraints, Any language, Replay, Speed, Promises.
No Get started yet: these are public docs for a private alpha.

## Deep dive
The real docs. Keeps the reader long term: the full API, rules, limits and tools.
Pages: Don't fail, Testing, Workers, Crons, Limits, Dev tools, Credits.
Later: a page on what goes back to the user (live pages, sessions), under a less web-centric name.

## Recipes
One pattern a page: a shape a reader will build again and again, said first in plain words, then shown once in code. The example is only an example: say what changes when it is something else. A small handful of recipes, not many: before a new one, see whether it belongs in one that is here. Read in a minute, only the lines that matter. Files live in recipes/.
Pages: Chaining actions.
The code is from a whole app, `examples/recipes/<name>`, that a test runs in a browser (`src/project_tests_recipe_<name>.zig`). A new recipe is the page, its app, its test, a line in `recipes` of `src/docs_check.zig` and a name in GROUPS.

## Essays
Beliefs and concepts that don't fit into the docs: the ideas behind Kissly, written out at length. Files live in essays/.
Pages: Determinism (philosophy, not SDK detail).

## Reference
Looked up, not read: every command and flag, every limit. Nobody writes these pages. `./zig/zig build reference` writes them into `docs/guide/` from the code (the argument structs and their help, the limits' table beside the constants), CI fails when they are stale, and the site's build includes them.
Pages: Every command and flag, Every limit.

## How the site is built
`python3 site/build.py` builds the whole of `site/out`: the home page from `site/landing/`, the docs page from the chapters here, and the reference pages. It needs the two packages of `site/requirements.txt`. `site/out` is not committed: the deploy (`.github/workflows/site.yml`) builds it on every push to main that changes a source, and a pull request builds it without deploying.

What a chapter says is checked against the code by `./zig/zig build tidy` (`src/docs_check.zig`): a flag of the command line, a build error's name in square brackets after `error`, and a number with its unit (`5 seconds`, `64 KB`) must exist in the reference, or the check names the file and line. A number that is not a limit (a measurement, an example) is listed there with what it is.

The code of a recipe is held to its app by the same check: a block that is not in the app, word for word, is refused. The code in the chapters and in `snippets/` is not compiled or run by anything: it shows SDKs that do not exist yet (Rust in the chapters, five languages in `snippets/`), and its TypeScript is not today's SDK either (`PrefetchCtx`, `req.param`). When a chapter shows code of an SDK that exists, take it from a file the tests build.

## Where new content goes
- Would it hook a new reader in a few minutes? Fast track.
- Does someone need it to build with Kissly? Deep dive.
- Is it one task someone wants done now, that code of a page's length shows? Recipes.
- Is it a belief or an argument, not something to look up? Essays.
