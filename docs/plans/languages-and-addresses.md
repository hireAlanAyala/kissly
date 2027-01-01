# Languages, and the site's addresses

Owner, 2026-12-31: Kissly launches with one language. A second comes after a
few months, and many by the end of the year. Every language has its own home
page and its own docs, under its own address. The addresses are built
(2027-01-01), with TypeScript alone; the adapter is not.

## The addresses

| Address | What is there |
|---|---|
| `/` | sends the reader to one language's home page |
| `/typescript` | that language's home page |
| `/typescript/docs/actions` | its docs, with every example in that language |
| `/docs/deploy` | a page that is the same in every language, kept once |
| `/install` | as now: the install script, for every language |

- **The language comes first from the first day**, also while there is only one.
  A second language adds its pages and moves none.
- **A page has the same name in every language**, so a reader can change
  language and stay on the page.
- **`/` is a temporary redirect (302)**. A browser remembers a permanent one, and
  `/` is the one address that changes: later it lists the languages.
- **Links shared already go on working.** `/docs/` sends to the launch language's
  docs, and its `#` anchors still lead to their text.

Steps:

- [x] `site/build.py` builds a home page and docs for a language from one set of
  chapters, and takes the examples from `site/docs/snippets/`.
- [x] The redirects, in the host's redirect file, with a test that each old
  address still answers (`site/build_test.py`).
- [x] The language `/` sends to is one value in one place:
  `LANGUAGE_OPENING` in `site/build.py`.
- [ ] `/` opens on Rust once the Rust adapter is done (owner, 2027-01-01). First
  its snippets and recipes are written for that adapter, and proved by it.

## An adapter for Blood

**Owner, 2027-01-01: Blood, after Rust and the foundation for plugins**
(`roadmap.md`). The day before it was one of two, both to be tried and one chosen;
that is the text below. Blood was tried the same
day, 0.0.30, and can do it: its program links the real core, and a handle that reads
the clock by `std.sys.Clock.now()` is refused by its compiler. What stands against it:
it is pre-alpha, needs Clang on the machine, has no 128-bit number and no formatter,
and `std.perf.now_ns()` reads the clock unseen.

Owner, 2026-12-31: one of the two, with a home page of its own that `/` can send
to. It comes after Zig in the sidecar, whose adapter kit it has to pass
(`adapter-kit.md`). Where languages
pulled against each other so far, and what to ask of the next one first:
`../internal/language-tensions.md`.

What we know of each, from reading and not from running it:

| | Blood | Rattle |
|---|---|---|
| From | Anomaly, who make OpenCode | Anthropic |
| Why it fits | made for code that an agent writes, checks and mends | the build can prove a rule for every input |
| State | early, "pre-alpha" | a research preview, not maintained |
| What stands against it | its ownership checker accepts some unsafe programs | x86-64 Linux only; its authors say not to use it in production |

More on Blood: `../internal/ideas-from-blood.md`.

- [ ] **Try both before choosing**, with the smallest thing that settles it: a
  program that calls the core (`packages/core/sidecar_core.h`, a C library),
  answers one read and one save, and is run again with the same answers. What
  has to be true: it can call C, it can hold the core's memory safely, a failure
  names its file and line, and the build can read its actions as it reads
  TypeScript's.
- [ ] Choose one, and write why.
- [ ] The adapter, until the kit passes.
- [ ] Its home page and docs, at its own address.

Ruled by the owner, 2027-01-01: `/` sends to Rust once the Rust adapter is done.
Until then it sends to TypeScript. Docs in each language: `todo.md`, "Docs for each
language, with code that is right".
